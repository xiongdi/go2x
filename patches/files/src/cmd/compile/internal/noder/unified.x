// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module noder

import cmp
import fmt
import internal.pkgbits
import internal.types.errors
import io
import runtime
import slices
import strings
import cmd.compile.internal.base
import cmd.compile.internal.inline
import cmd.compile.internal.ir
import cmd.compile.internal.pgoir
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.compile.internal.types2
import cmd.internal.src
import unsafe as _

// uirVersion is the unified IR version to use for encoding/decoding.
// Use V5 for generic method index ordering.
const UIR_VERSION = pkgbits::V6

//x:linkname local_pkg_reader cmd/compile/internal/noder.localPkgReader
// localPkgReader holds the package reader used for reading the local
// package. It exists so the unified IR linker can refer back to it
// later.
let mutable local_pkg_reader: &PkgReader

//x:linkname lookup_func cmd/compile/internal/noder.LookupFunc
// LookupFunc returns the ir.Func for an arbitrary full symbol name if
// that function exists in the set of available export data.
//
// This allows lookup of arbitrary functions and methods that aren't otherwise
// referenced by the local package and thus haven't been read yet.
//
// TODO(prattmic): Does not handle instantiation of generic types. Currently
// profiles don't contain the original type arguments, so we won't be able to
// create the runtime dictionaries.
//
// TODO(prattmic): Hit rate of this function is usually fairly low, and errors
// are only used when debug logging is enabled. Consider constructing cheaper
// errors by default.
export function lookup_func(full_name: string) -> (&ir::Func, Error) {
    let (pkg_path, sym_name, mutable err) = ir::parse_link_func_name(full_name)
    if err != nil {
        return (nil, fmt::errorf("error parsing symbol name %q: %v", full_name, err))
    }
    let (pkg, ok) = types::pkg_map()[pkg_path]
    if not ok {
        return (nil, fmt::errorf("pkg %s doesn't exist in %v", pkg_path, types::pkg_map()))
    }
    let (mutable fn, _tmp) = lookup_function(pkg, sym_name)
    err = _tmp
    if err == nil {
        return (fn, nil)
    }
    let (_tmp_inner, m_err) = lookup_method(pkg, sym_name)
    fn = _tmp_inner
    if m_err == nil {
        return (fn, nil)
    }
    return (nil, fmt::errorf("%s is not a function (%v) or method (%v)", full_name, err, m_err))
}

//x:linkname post_lookup_cleanup cmd/compile/internal/noder.PostLookupCleanup
// PostLookupCleanup performs cleanup operations needed
// after a series of calls to LookupFunc, specifically invoking
// readBodies to post-process any funcs on the "todoBodies" list
// that were added as a result of the lookup operations.
export function post_lookup_cleanup() {
    read_bodies(typecheck::target, false, nil)
}

//x:linkname lookup_function cmd/compile/internal/noder.lookupFunction
function lookup_function(pkg: &types::Pkg, sym_name: string) -> (&ir::Func, Error) {
    let sym = pkg.lookup(sym_name)
    let (pri, ok) = obj_reader[sym]
    if not ok {
        return (nil, fmt::errorf("func sym %v missing objReader", sym))
    }
    let (node, err) = pri.pr.obj_idx_may_fail(pri.idx, nil, nil, false)
    if err != nil {
        return (nil, fmt::errorf("func sym %v lookup error: %w", sym, err))
    }
    let name = assert_as<&ir::Name>(node)
    if (name.op() != ir::ONAME) or (name.class != ir::PFUNC) {
        return (nil, fmt::errorf("func sym %v refers to non-function name: %v", sym, name))
    }
    return (name.func, nil)
}

//x:linkname lookup_method cmd/compile/internal/noder.lookupMethod
function lookup_method(pkg: &types::Pkg, sym_name: string) -> (&ir::Func, Error) {
    let (typ, meth, mutable err) = ir::lookup_method_selector(pkg, sym_name)
    if err != nil {
        return (nil, fmt::errorf("error looking up method symbol %q: %v", sym_name, err))
    }
    let (pri, ok) = obj_reader[typ]
    if not ok {
        return (nil, fmt::errorf("type sym %v missing objReader", typ))
    }
    let (node, _tmp) = pri.pr.obj_idx_may_fail(pri.idx, nil, nil, false)
    err = _tmp
    if err != nil {
        return (nil, fmt::errorf("func sym %v lookup error: %w", typ, err))
    }
    let name = assert_as<&ir::Name>(node)
    if name.op() != ir::OTYPE {
        return (nil, fmt::errorf("type sym %v refers to non-type name: %v", typ, name))
    }
    if name.alias() {
        return (nil, fmt::errorf("type sym %v refers to alias", typ))
    }
    if name.type().is_interface() {
        return (nil, fmt::errorf("type sym %v refers to interface type", typ))
    }
    for m in name.type().methods() {
        if m.sym == meth {
            let fn = assert_as<&ir::Name>(m.nname).func
            return (fn, nil)
        }
    }
    return (nil, fmt::errorf("method %s missing from method set of %v", sym_name, typ))
}

// unified constructs the local package's Internal Representation (IR)
// from its syntax tree (AST).
//
// The pipeline contains 2 steps:
//
//  1. Generate the export data "stub".
//
//  2. Generate the IR from the export data above.
//
// The package data "stub" at step (1) contains everything from the local package,
// but nothing that has been imported. When we're actually writing out export data
// to the output files (see writeNewExport), we run the "linker", which:
//
//   - Updates compiler extensions data (e.g. inlining cost, escape analysis results).
//
//   - Handles re-exporting any transitive dependencies.
//
//   - Prunes out any unnecessary details (e.g. non-inlineable functions, because any
//     downstream importers only care about inlinable functions).
//
// The source files are typechecked twice: once before writing the export data
// using types2, and again after reading the export data using gc/typecheck.
// The duplication of work will go away once we only use the types2 type checker,
// removing the gc/typecheck step. For now, it is kept because:
//
//   - It reduces the engineering costs in maintaining a fork of typecheck
//     (e.g. no need to backport fixes like CL 327651).
//
//   - It makes it easier to pass toolstash -cmp.
//
//   - Historically, we would always re-run the typechecker after importing a package,
//     even though we know the imported data is valid. It's not ideal, but it's
//     not causing any problems either.
//
//   - gc/typecheck is still in charge of some transformations, such as rewriting
//     multi-valued function calls or transforming ir.OINDEX to ir.OINDEXMAP.
//
// Using the syntax tree with types2, which has a complete representation of generics,
// the unified IR has the full typed AST needed for introspection during step (1).
// In other words, we have all the necessary information to build the generic IR form
// (see writer.captureVars for an example).
function unified(m: PosMap, noders: [&Noder]) {
    inline::inline_call = unified_inline_call
    typecheck::have_inline_body = unified_have_inline_body
    pgoir::lookup_func = lookup_func
    pgoir::post_lookup_cleanup = post_lookup_cleanup
    let data = write_pkg_stub(m, noders)
    let target = typecheck::target
    local_pkg_reader = new_pkg_reader(pkgbits::new_pkg_decoder(types::local_pkg.path, data))
    read_package(local_pkg_reader, types::local_pkg, true)
    let r = local_pkg_reader.new_reader(pkgbits::SECTION_META, pkgbits::PRIVATE_ROOT_IDX, pkgbits::SYNC_PRIVATE)
    r.pkg_init(types::local_pkg, target)
    read_bodies(target, false, nil)
    for fn in target.funcs {
        if fn.typecheck() == 0 {
            base::fatalf_at(fn.pos(), "missed typecheck: %v", fn)
        }
        if fn.body.length() != 0 {
            {
                let stmt = fn.body[0]
                if stmt.typecheck() == 0 {
                    base::fatalf_at(stmt.pos(), "missed typecheck: %v", stmt)
                }
            }
        }
    }
    for fn_inner in target.funcs {
        if not base::flag.compiling_runtime and (types::runtime_sym_name(fn_inner.sym()) != "") {
            fn_inner.pragma |= ir::NORACE
        }
    }
    base::exit_if_errors()
}

//x:linkname read_bodies cmd/compile/internal/noder.readBodies
// readBodies iteratively expands all pending dictionaries and
// function bodies.
//
// If duringInlining is true, then the inline.InlineDecls is called as
// necessary on instantiations of imported generic functions, so their
// inlining costs can be computed.
function read_bodies(target: &ir::Package, during_inlining: boolean, profile: &pgoir::Profile) {
    let mutable inl_decls: [&ir::Func] = nil
    loop {
        if todo_dicts.length() > 0 {
            let fn = todo_dicts[todo_dicts.length() - 1]
            todo_dicts = todo_dicts[..<todo_dicts.length() - 1]
            fn()
            continue
        }
        if todo_bodies.length() > 0 {
            let fn_inner = todo_bodies[todo_bodies.length() - 1]
            todo_bodies = todo_bodies[..<todo_bodies.length() - 1]
            let (pri, ok) = body_reader[fn_inner]
            assert(ok)
            pri.func_body(fn_inner)
            if (fn_inner.o_closure == nil) and (pri.dict.targs.length() != 0) {
                let can_skip_non_generic_method = not (base::ctxt.flag_linkshared and ir::is_method(fn_inner))
                if during_inlining and can_skip_non_generic_method {
                    inl_decls = inl_decls.appending(fn_inner)
                } else {
                    target.funcs = target.funcs.appending(fn_inner)
                }
            }
            continue
        }
        break
    }
    todo_dicts = nil
    todo_bodies = nil
    if inl_decls.length() != 0 {
        let old_lower_m = base::flag.lower_m
        base::flag.lower_m = 0
        inline::can_inline_funcs(inl_decls, profile)
        base::flag.lower_m = old_lower_m
        for fn_inner_2 in inl_decls {
            fn_inner_2.body = nil
        }
    }
}

//x:linkname write_pkg_stub cmd/compile/internal/noder.writePkgStub
// writePkgStub type checks the given parsed source files,
// writes an export data package stub representing them,
// and returns the result.
function write_pkg_stub(m: PosMap, noders: [&Noder]) -> string {
    let (pkg, info, other_info) = check_files(m, noders)
    let pw = new_pkg_writer(m, pkg, info, other_info)
    pw.collect_decls(noders)
    let public_root_writer = pw.new_writer(pkgbits::SECTION_META, pkgbits::SYNC_PUBLIC)
    let private_root_writer = pw.new_writer(pkgbits::SECTION_META, pkgbits::SYNC_PRIVATE)
    assert(public_root_writer.encoder.idx == pkgbits::PUBLIC_ROOT_IDX)
    assert(private_root_writer.encoder.idx == pkgbits::PRIVATE_ROOT_IDX)
    {
        let w = public_root_writer
        w.pkg(pkg)
        if w.version().has(pkgbits::HAS_INIT) {
            w.bool(false)
        }
        let scope = pkg.scope()
        let names = scope.names()
        w.len(names.length())
        for name in names {
            w.obj(scope.lookup(name), nil)
        }
        w.sync(pkgbits::SYNC_EOF)
        w.flush()
    }
    {
        let w_inner = private_root_writer
        w_inner.pkg_init(noders)
        w_inner.flush()
    }
    let sb: strings::Builder = strings::Builder {}
    pw.dump_to(&sb)
    free_package(pkg)
    return sb.string()
}

//x:linkname free_package cmd/compile/internal/noder.freePackage
// freePackage ensures the given package is garbage collected.
function free_package(pkg: &types2::Package) {
    if base::COMPILER_BOOTSTRAP or (base::debug.gc_check == 0) {
        *pkg = types2::Package {}
        return
    }
    let done = Channel<struct {}>::new()
    runtime::set_finalizer(pkg, function(_: &types2::Package) {
        close(done)
    })
    *pkg = types2::Package {}
    {
        let mutable i = 0
        while i < 10 {
            wait race {
                done.receive() => {
                    return
                }
                _ => {
                    runtime::gc()
                }
            }
            i += 1
        }
    }
    base::fatalf("package never finalized")
}

//x:linkname read_package cmd/compile/internal/noder.readPackage
// readPackage reads package export data from pr to populate
// importpkg.
//
// localStub indicates whether pr is reading the stub export data for
// the local package, as opposed to relocated export data for an
// import.
function read_package(pr: &PkgReader, importpkg: &types::Pkg, local_stub: boolean) {
    {
        let r = pr.new_reader(pkgbits::SECTION_META, pkgbits::PUBLIC_ROOT_IDX, pkgbits::SYNC_PUBLIC)
        let pkg = r.pkg()
        if pkg != importpkg {
            base::errorf_at(base::autogenerated_pos, errors::BAD_IMPORT_PATH, "mismatched import path, have %q (%p), want %q (%p)", pkg.path, pkg, importpkg.path, importpkg)
            base::error_exit()
        }
        if r.version().has(pkgbits::HAS_INIT) {
            r.bool()
        }
        {
            let (mutable i, n) = (0, r.len())
            while i < n {
                r.sync(pkgbits::SYNC_OBJECT)
                if r.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
                    assert(not r.bool())
                }
                let idx = r.reloc(pkgbits::SECTION_OBJ)
                assert(r.len() == 0)
                let (path, name, code, exported) = r.p.peek_obj_exported(idx)
                if code != pkgbits::OBJ_STUB {
                    let sym = types::new_pkg(path, "").lookup(name)
                    if r.version().has(pkgbits::EXPLICIT_EXPORT) {
                        sym.set_exported(exported)
                    }
                    obj_reader[sym] = PkgReaderIndex { pr: pr, idx: idx, dict: nil, method_sym: nil, synthetic: nil }
                }
                i += 1
            }
        }
        r.sync(pkgbits::SYNC_EOF)
    }
    if not local_stub {
        let r_inner = pr.new_reader(pkgbits::SECTION_META, pkgbits::PRIVATE_ROOT_IDX, pkgbits::SYNC_PRIVATE)
        if r_inner.bool() {
            let sym = importpkg.lookup(".inittask")
            let task = ir::new_name_at(src::no_x_pos, sym, nil)
            task.class = ir::PEXTERN
            sym.def = task
        }
        {
            let (mutable i_inner, n_inner) = (0, r_inner.len())
            while i_inner < n_inner {
                let path_inner = r_inner.string()
                let name_inner = r_inner.string()
                let idx_inner = r_inner.reloc(pkgbits::SECTION_BODY)
                let sym_inner = types::new_pkg(path_inner, "").lookup(name_inner)
                {
                    let (_, ok) = import_body_reader[sym_inner]
                    if not ok {
                        import_body_reader[sym_inner] = PkgReaderIndex { pr: pr, idx: idx_inner, dict: nil, method_sym: nil, synthetic: nil }
                    }
                }
                i_inner += 1
            }
        }
        r_inner.sync(pkgbits::SYNC_EOF)
    }
}

//x:linkname write_unified_export cmd/compile/internal/noder.writeUnifiedExport
// writeUnifiedExport writes to `out` the finalized, self-contained
// Unified IR export data file for the current compilation unit.
function write_unified_export(out: io::Writer) {
    let l = Linker { pw: pkgbits::new_pkg_encoder(UIR_VERSION, base::debug.sync_frames), pkgs: ({string: Index})::new(), decls: ({&types::Sym: Index})::new(), bodies: ({&types::Sym: Index})::new() }
    let public_root_writer = l.pw.new_encoder(pkgbits::SECTION_META, pkgbits::SYNC_PUBLIC)
    let private_root_writer = l.pw.new_encoder(pkgbits::SECTION_META, pkgbits::SYNC_PRIVATE)
    assert(public_root_writer.idx == pkgbits::PUBLIC_ROOT_IDX)
    assert(private_root_writer.idx == pkgbits::PRIVATE_ROOT_IDX)
    let mutable self_pkg_idx: Index = 0
    {
        let pr = local_pkg_reader
        let r = pr.new_decoder(pkgbits::SECTION_META, pkgbits::PUBLIC_ROOT_IDX, pkgbits::SYNC_PUBLIC)
        r.sync(pkgbits::SYNC_PKG)
        self_pkg_idx = l.reloc_idx(pr, pkgbits::SECTION_PKG, r.reloc(pkgbits::SECTION_PKG))
        assert(r.version() == UIR_VERSION)
        if r.version().has(pkgbits::HAS_INIT) {
            r.bool()
        }
        {
            let (mutable i, n) = (0, r.len())
            while i < n {
                r.sync(pkgbits::SYNC_OBJECT)
                if r.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
                    assert(not r.bool())
                }
                let idx = r.reloc(pkgbits::SECTION_OBJ)
                assert(r.len() == 0)
                let (xpath, _, xtag, xexp) = pr.peek_obj_exported(idx)
                assert(xpath == pr.pkg_path())
                assert(xtag != pkgbits::OBJ_STUB)
                if xexp {
                    l.reloc_idx(pr, pkgbits::SECTION_OBJ, idx)
                }
                i += 1
            }
        }
        r.sync(pkgbits::SYNC_EOF)
    }
    {
        let mutable idxs: [Index] = nil
        for idx_inner in l.decls.values() {
            idxs = idxs.appending(idx_inner)
        }
        slices::sort(idxs)
        let w = public_root_writer
        w.sync(pkgbits::SYNC_PKG)
        w.reloc(pkgbits::SECTION_PKG, self_pkg_idx)
        if w.version().has(pkgbits::HAS_INIT) {
            w.bool(false)
        }
        w.len(idxs.length())
        for idx_inner_2 in idxs {
            w.sync(pkgbits::SYNC_OBJECT)
            if w.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
                w.bool(false)
            }
            w.reloc(pkgbits::SECTION_OBJ, idx_inner_2)
            w.len(0)
        }
        w.sync(pkgbits::SYNC_EOF)
        w.flush()
    }
    {
        struct SymIdx {
            sym: &types::Sym,
            idx: Index,
        }
        let mutable bodies: [SymIdx] = nil
        for (sym, idx_inner_3) in l.bodies {
            bodies = bodies.appending(SymIdx { sym: sym, idx: idx_inner_3 })
        }
        slices::sort_func(bodies, function(a: SymIdx, b: SymIdx) -> integer {
            return cmp::compare(a.idx, b.idx)
        })
        let w_inner = private_root_writer
        w_inner.bool(typecheck::lookup(".inittask").def != nil)
        w_inner.len(bodies.length())
        for body in bodies {
            w_inner.string(body.sym.pkg.path)
            w_inner.string(body.sym.name)
            w_inner.reloc(pkgbits::SECTION_BODY, body.idx)
        }
        w_inner.sync(pkgbits::SYNC_EOF)
        w_inner.flush()
    }
    base::ctxt.fingerprint = l.pw.dump_to(out)
}
