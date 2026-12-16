// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/go/internal/load/test.x
module load

import bytes
import context
import errors
import fmt
import x.ast
import x.build
import x.doc
import x.parser
import x.token
import internal.lazytemplate
import io
import maps
import path.filepath
import slices
import sort
import strings
import unicode
import unicode.utf8
import cmd.x.internal.cfg
import cmd.x.internal.fsys
import cmd.x.internal.modload
import cmd.x.internal.str
import cmd.x.internal.trace

export let test_main_deps = ["os", "reflect", "testing", "testing/internal/testdeps"]

export struct TestCover {
    export mode: string,
    export local: boolean,
    export pkgs: [&Package],
    export paths: [string],
}

// test_packages_for is like TestPackagesAndErrors but it returns
// the package containing an error if the test packages or
// their dependencies have errors.
// Only test packages without errors are returned.
export function test_packages_for(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, p: &Package, cover: &TestCover) -> (&Package, &Package, &Package, &Package) {
    let mutable pmain: &Package = nil
    let mutable ptest: &Package = nil
    let mutable pxtest: &Package = nil
    let mutable perr: &Package = nil
    (pmain, ptest, pxtest) = test_packages_and_errors(ld, ctx, nil, opts, p, cover)
    for p1 in ([&Package]) { ptest, pxtest, pmain } {
        if p1 == nil {
            continue
        }
        if p1.package_public.error != nil {
            perr = p1
            break
        }
        if p1.package_public.incomplete {
            let ps = package_list([p1])
            for p in ps {
                if p.package_public.error != nil {
                    perr = p
                    break
                }
            }
            break
        }
    }
    if pmain.package_public.error != nil or pmain.package_public.incomplete {
        pmain = nil
    }
    if ptest.package_public.error != nil or ptest.package_public.incomplete {
        ptest = nil
    }
    if pxtest != nil and (pxtest.package_public.error != nil or pxtest.package_public.incomplete) {
        pxtest = nil
    }
    return (pmain, ptest, pxtest, perr)
}

// test_packages_and_errors returns three packages:
// - pmain, the package main corresponding to the test binary (running tests in ptest and pxtest).
// - ptest, the package p compiled with added "package p" test files.
// - pxtest, the result of compiling any "package p_test" (external) test files.
// If the package has no "package p_test" test files, pxtest will be nil.
// If the non-test compilation of package p can be reused
// (for example, if there are no "package p" test files and
// package p need not be instrumented for coverage or any other reason),
// then the returned ptest == p.
// If done is non-nil, TestPackagesAndErrors will finish filling out the returned
// package structs in a task and call done once finished. The members of the
// returned packages should not be accessed until done is called.
// The caller is expected to have checked that p.TestGoFiles.length()+p.XTestGoFiles.length() > 0,
// or else there's no point in any of this.
export function test_packages_and_errors(mutable ld: &modload::Loader, mutable ctx: context::Context, done: () -> unit, opts: PackageOpts, mutable p: &Package, cover: &TestCover) -> (&Package, &Package, &Package) {
    let mutable pmain: &Package = nil
    let mutable ptest: &Package = nil
    let mutable pxtest: &Package = nil
    let mutable span: &trace::Span = nil
    (ctx, span) = trace::start_span(ctx, "load.TestPackagesAndErrors")
    defer span.done()
    let mutable pre = new_preload()
    defer pre.flush()
    let mutable all_imports = (nil as [string]).extend(p.package_public.test_imports)
    all_imports = all_imports.extend(p.package_public.x_test_imports)
    pre.preload_imports(ld, ctx, opts, all_imports, p.internal.build)
    let mutable ptest_err: &PackageError = nil
    let mutable pxtest_err: &PackageError = nil
    let mutable imports: [&Package] = nil
    let mutable ximports: [&Package] = nil
    let mutable stk: ImportStack = nil
    let mutable test_embed: {string: [string]} = nil
    let mutable xtest_embed: {string: [string]} = nil
    let mutable incomplete: boolean = false
    stk.push(ImportInfo { pkg: p.package_public.import_path + " (test)" })
    let raw_test_imports = str::string_list(p.package_public.test_imports)
    for (i, path) in p.package_public.test_imports {
        let (p1, err) = load_import(ld, ctx, opts, pre, path, p.package_public.dir, p, &stk, p.internal.build.test_import_pos[path], RESOLVE_IMPORT)
        if err != nil and ptest_err == nil {
            ptest_err = err
            incomplete = true
        }
        if p1.package_public.incomplete {
            incomplete = true
        }
        p.package_public.test_imports[i] = p1.package_public.import_path
        imports = imports.appending(p1)
    }
    let mutable ptest_compiled_imports: [string] = nil
    {
        let has_simd_1 = has_simd(p.package_public.test_imports)
        if has_simd_1 {
            let (p1, err) = load_import(ld, ctx, opts, pre, SIMD_BRIDGE_PKG, p.package_public.dir, p, &stk, nil, RESOLVE_IMPORT | ALLOW_SIMD_INTERNAL_BRIDGE)
            if err != nil and ptest_err == nil {
                ptest_err = err
                incomplete = true
            }
            if p1.package_public.incomplete {
                incomplete = true
            }
            imports = imports.appending(p1)
            ptest_compiled_imports = ptest_compiled_imports.appending(p1.package_public.import_path)
        }
    }
    let mutable err: Error = nil
    (p.package_public.test_embed_files, test_embed, err) = resolve_embed_inner(p.package_public.dir, p.package_public.test_embed_patterns)
    if err != nil {
        ptest_err = &PackageError { import_stack: stk.copy(), err: err }
        incomplete = true
        let embed_err = assert_as<&EmbedError>(err)
        ptest_err.set_pos(p.internal.build.test_embed_pattern_pos[embed_err.pattern])
    }
    stk.pop()
    stk.push(ImportInfo { pkg: p.package_public.import_path + "_test" })
    let mutable pxtest_needs_ptest = false
    let mutable pxtest_incomplete: boolean = false
    let raw_x_test_imports = str::string_list(p.package_public.x_test_imports)
    for (i, path) in p.package_public.x_test_imports {
        let (p1, err) = load_import(ld, ctx, opts, pre, path, p.package_public.dir, p, &stk, p.internal.build.x_test_import_pos[path], RESOLVE_IMPORT)
        if err != nil and pxtest_err == nil {
            pxtest_err = err
        }
        if p1.package_public.incomplete {
            pxtest_incomplete = true
        }
        if p1.package_public.import_path == p.package_public.import_path {
            pxtest_needs_ptest = true
        } else {
            ximports = ximports.appending(p1)
        }
        p.package_public.x_test_imports[i] = p1.package_public.import_path
    }
    let mutable pxtest_compiled_imports: [string] = nil
    {
        let has_simd_1 = has_simd(p.package_public.x_test_imports)
        if has_simd_1 {
            let (p1, err) = load_import(ld, ctx, opts, pre, SIMD_BRIDGE_PKG, p.package_public.dir, p, &stk, nil, RESOLVE_IMPORT | ALLOW_SIMD_INTERNAL_BRIDGE)
            if err != nil and pxtest_err == nil {
                pxtest_err = err
            }
            if p1.package_public.incomplete {
                pxtest_incomplete = true
            }
            ximports = ximports.appending(p1)
            pxtest_compiled_imports = pxtest_compiled_imports.appending(p1.package_public.import_path)
        }
    }
    (p.package_public.x_test_embed_files, xtest_embed, err) = resolve_embed_inner(p.package_public.dir, p.package_public.x_test_embed_patterns)
    if err != nil and pxtest_err == nil {
        pxtest_err = &PackageError { import_stack: stk.copy(), err: err }
        let embed_err = assert_as<&EmbedError>(err)
        pxtest_err.set_pos(p.internal.build.x_test_embed_pattern_pos[embed_err.pattern])
    }
    pxtest_incomplete = pxtest_incomplete or pxtest_err != nil
    stk.pop()
    if p.package_public.test_go_files.length() > 0 or p.package_public.name == "main" or (cover != nil and cover.local) {
        ptest = &Package {}
        *ptest = *p
        if ptest.package_public.error == nil {
            ptest.package_public.error = ptest_err
        }
        ptest.package_public.incomplete = ptest.package_public.incomplete or incomplete
        ptest.package_public.for_test = p.package_public.import_path
        ptest.package_public.go_files = nil
        ptest.package_public.go_files = ptest.package_public.go_files.extend(p.package_public.go_files)
        ptest.package_public.go_files = ptest.package_public.go_files.extend(p.package_public.test_go_files)
        ptest.package_public.target = ""
        ptest.package_public.imports = str::string_list(p.package_public.test_imports, p.package_public.imports)
        ptest.internal.imports = imports.extend(p.internal.imports)
        ptest.internal.raw_imports = str::string_list(raw_test_imports, p.internal.raw_imports)
        ptest.internal.compiled_imports = slices::clone(p.internal.compiled_imports)
        for path in ptest_compiled_imports {
            if not slices::contains(ptest.internal.compiled_imports, path) {
                ptest.internal.compiled_imports = ptest.internal.compiled_imports.appending(path)
            }
        }
        ptest.internal.force_library = true
        ptest.internal.build_info = nil
        ptest.internal.build = &build::Package {}
        *ptest.internal.build = *p.internal.build
        let mutable m = ({string: [token::Position]})::new()
        for (k, v) in p.internal.build.import_pos {
            m[k] = m[k].extend(v)
        }
        for (k, v) in p.internal.build.test_import_pos {
            m[k] = m[k].extend(v)
        }
        ptest.internal.build.import_pos = m
        if test_embed == nil and p.internal.embed.length() > 0 {
            test_embed = ({string: [string]})::new()
        }
        maps::copy(test_embed, p.internal.embed)
        ptest.internal.embed = test_embed
        ptest.package_public.embed_files = str::string_list(p.package_public.embed_files, p.package_public.test_embed_files)
        ptest.internal.orig_import_path = p.internal.orig_import_path
        ptest.internal.pgo_profile = p.internal.pgo_profile
        ptest.internal.build.directives = slices::clip(p.internal.build.directives).extend(p.internal.build.test_directives)
    } else {
        ptest = p
    }
    if p.package_public.x_test_go_files.length() > 0 {
        pxtest = &Package { package_public: PackagePublic {
            name: p.package_public.name + "_test",
            import_path: p.package_public.import_path + "_test",
            root: p.package_public.root,
            dir: p.package_public.dir,
            goroot: p.package_public.goroot,
            go_files: p.package_public.x_test_go_files,
            imports: p.package_public.x_test_imports,
            for_test: p.package_public.import_path,
            module: p.package_public.module,
            error: pxtest_err,
            incomplete: pxtest_incomplete,
            embed_files: p.package_public.x_test_embed_files,
        }, internal: PackageInternal {
            local_prefix: p.internal.local_prefix,
            build: &build::Package { import_pos: p.internal.build.x_test_import_pos, directives: p.internal.build.x_test_directives },
            imports: ximports,
            raw_imports: raw_x_test_imports,
            compiled_imports: pxtest_compiled_imports,
            asmflags: p.internal.asmflags,
            gcflags: p.internal.gcflags,
            ldflags: p.internal.ldflags,
            gccgoflags: p.internal.gccgoflags,
            embed: xtest_embed,
            orig_import_path: p.internal.orig_import_path,
            pgo_profile: p.internal.pgo_profile,
        } }
        if pxtest_needs_ptest {
            pxtest.internal.imports = pxtest.internal.imports.appending(ptest)
        }
    }
    let mutable test_binary_sym = "testing.testBinary=1"
    if is_x_stdlib() {
        test_binary_sym = "testing.test_binary=1"
    }
    let ldflags = p.internal.ldflags.appending_all(["-X", test_binary_sym])
    let gccgoflags = p.internal.gccgoflags.appending("-Wl,--defsym,testing.gccgoTestBinary=1")
    pmain = &Package { package_public: PackagePublic {
        name: "main",
        dir: p.package_public.dir,
        go_files: ["_testmain.go"],
        import_path: p.package_public.import_path + ".test",
        root: p.package_public.root,
        imports: str::string_list(test_main_deps),
        module: p.package_public.module,
    }, internal: PackageInternal {
        build: &build::Package { name: "main" },
        build_info: p.internal.build_info,
        asmflags: p.internal.asmflags,
        gcflags: p.internal.gcflags,
        ldflags: ldflags,
        gccgoflags: gccgoflags,
        orig_import_path: p.internal.orig_import_path,
        pgo_profile: p.internal.pgo_profile,
    } }
    let pb = p.internal.build
    pmain.package_public.default_godebug = default_godebug(ld, pmain, pb.directives, pb.test_directives, pb.x_test_directives)
    stk.push(ImportInfo { pkg: "testmain" })
    let mutable deps = test_main_deps
    if cover != nil {
        deps = deps.appending("internal/coverage/cfile")
    }
    let mutable ld_deps: [string] = nil
    (ld_deps, err) = linker_deps(ld, p)
    if err != nil and pmain.package_public.error == nil {
        pmain.package_public.error = &PackageError { err: err }
    }
    for d in ld_deps {
        deps = deps.appending(d)
    }
    for dep in deps {
        if dep == ptest.package_public.import_path {
            pmain.internal.imports = pmain.internal.imports.appending(ptest)
        } else {
            let (p1, err) = load_import(ld, ctx, opts, pre, dep, "", nil, &stk, nil, 0)
            if err != nil and pmain.package_public.error == nil {
                pmain.package_public.error = err
                pmain.package_public.incomplete = true
            }
            pmain.internal.imports = pmain.internal.imports.appending(p1)
        }
    }
    stk.pop()
    let parallelizable_part = function() {
        let (mutable t, mutable err) = load_test_funcs(p)
        if err != nil and pmain.package_public.error == nil {
            pmain.set_load_package_data_error(err, p.package_public.import_path, &stk, nil)
        }
        t.cover = cover
        if ptest.package_public.go_files.length() + ptest.package_public.cx_files.length() > 0 {
            pmain.internal.imports = pmain.internal.imports.appending(ptest)
            pmain.package_public.imports = pmain.package_public.imports.appending(ptest.package_public.import_path)
            t.import_test = true
        }
        if pxtest != nil {
            pmain.internal.imports = pmain.internal.imports.appending(pxtest)
            pmain.package_public.imports = pmain.package_public.imports.appending(pxtest.package_public.import_path)
            t.import_xtest = true
        }
        sort::strings(pmain.package_public.imports)
        let mutable w = 0
        for path in pmain.package_public.imports {
            if w == 0 or path != pmain.package_public.imports[w - 1] {
                pmain.package_public.imports[w] = path
                w += 1
            }
        }
        pmain.package_public.imports = pmain.package_public.imports[..<w]
        pmain.internal.raw_imports = str::string_list(pmain.package_public.imports)
        let cycle_err = recompile_for_test(pmain, p, ptest, pxtest)
        if cycle_err != nil {
            ptest.package_public.error = cycle_err
            ptest.package_public.incomplete = true
        }
        if not opts.suppress_build_info {
            pmain.set_build_info(ctx, ld.fetcher(), opts.auto_vcs)
        }
        if cover != nil {
            ptest.internal.cover.mode = p.internal.cover.mode
            pmain.internal.cover.mode = "testmain"
            if cover.local {
                ptest.internal.cover.mode = cover.mode
            }
        }
        let mutable data: [byte] = nil
        (data, err) = format_testmain(t)
        if err != nil and pmain.package_public.error == nil {
            pmain.package_public.error = &PackageError { err: err }
            pmain.package_public.incomplete = true
        }
        pmain.internal.testmain_go = &data
    }
    if done != nil {
        concurrently { function() {
            parallelizable_part()
            done()
        }() }
    } else {
        parallelizable_part()
    }
    return (pmain, ptest, pxtest)
}

// recompile_for_test copies and replaces certain packages in pmain's dependency
// graph. This is necessary for two reasons. First, if ptest is different than
// preal, packages that import the package under test should get ptest instead
// of preal. This is particularly important if pxtest depends on functionality
// exposed in test sources in ptest. Second, if there is a main package
// (other than pmain) anywhere, we need to set p.Internal.ForceLibrary and
// clear p.Internal.BuildInfo in the test copy to prevent link conflicts.
// This may happen if both -coverpkg and the command line patterns include
// multiple main packages.
function recompile_for_test(pmain: &Package, preal: &Package, ptest: &Package, pxtest: &Package) -> &PackageError {
    let mutable test_copy: {&Package: &Package} = { preal: ptest }
    for p in package_list([pmain]) {
        if p == preal {
            continue
        }
        let mutable did_split = p == pmain or p == pxtest or p == ptest
        let split = function() {
            if did_split {
                return
            }
            did_split = true
            if test_copy[p] != nil {
                panic("recompileForTest loop")
            }
            let mutable p1 = &Package {}
            test_copy[p] = p1
            *p1 = *p
            p1.package_public.for_test = preal.package_public.import_path
            p1.internal.imports = ([&Package])::with_length(p.internal.imports.length())
            p1.internal.imports.copy_from(p.internal.imports)
            p1.package_public.imports = ([string])::with_length(p.package_public.imports.length())
            p1.package_public.imports.copy_from(p.package_public.imports)
            p = p1
            p.package_public.target = ""
            p.internal.build_info = nil
            p.internal.force_library = true
            p.internal.pgo_profile = preal.internal.pgo_profile
        }
        for (i, imp) in p.internal.imports {
            {
                let p1 = test_copy[imp]
                if p1 != nil and p1 != imp {
                    split()
                    p.internal.imports[i] = p1
                }
            }
        }
        if p.package_public.name == "main" and p != pmain and p != ptest {
            split()
        }
        if preal.internal.pgo_profile != "" and p.internal.pgo_profile == "" {
            split()
        }
    }
    let mutable importer_of = ({&Package: &Package})::new()
    for p in ptest.internal.imports {
        importer_of[p] = nil
    }
    let mutable q = slices::clip(ptest.internal.imports)
    while q.length() > 0 {
        let mutable p = q[0]
        q = q[1..]
        if p == ptest {
            let mutable stk: ImportStack = nil
            while p != nil {
                let (mutable importer, ok) = importer_of[p]
                if importer == nil and ok {
                    importer = ptest
                }
                stk = stk.appending(ImportInfo { pkg: p.package_public.import_path, pos: extract_first_import(importer.internal.build.import_pos[p.package_public.import_path]) })
                p = importer_of[p]
            }
            stk = stk.appending(ImportInfo { pkg: ptest.package_public.import_path })
            slices::reverse(stk)
            return &PackageError { import_stack: stk, err: errors::new("import cycle not allowed in test"), is_import_cycle: true }
        }
        for dep in p.internal.imports {
            {
                let (_, ok) = importer_of[dep]
                if not ok {
                    importer_of[dep] = p
                    q = q.appending(dep)
                }
            }
        }
    }
    return nil
}

// is_test_func tells whether fn has the type of a testing function. arg
// specifies the parameter type we look for: B, F, M or T.
function is_test_func(fn: &ast::FuncDecl, arg: string) -> boolean {
    if (fn.type.results != nil and fn.type.results.list.length() > 0) or fn.type.params.list == nil or fn.type.params.list.length() != 1 or fn.type.params.list[0].names.length() > 1 {
        return false
    }
    let (ptr, ok) = try_as<&ast::StarExpr>(fn.type.params.list[0].type)
    if not ok {
        return false
    }
    {
        let (name, ok) = try_as<&ast::Ident>(ptr.x)
        if ok and name.name == arg {
            return true
        }
    }
    {
        let (sel, ok) = try_as<&ast::SelectorExpr>(ptr.x)
        if ok and sel.sel.name == arg {
            return true
        }
    }
    return false
}

// is_test tells whether name looks like a test (or benchmark, according to prefix).
// It is a Test (say) if there is a character after Test that is not a lower-case letter.
// We don't want TesticularCancer.
function is_test(name: string, prefix: string) -> boolean {
    if not strings::has_prefix(name, prefix) {
        return false
    }
    if name.length() == prefix.length() {
        return true
    }
    let (rune_val, _) = utf8::decode_rune_in_string(name[prefix.length()..])
    return not unicode::is_lower(rune_val)
}

// load_test_funcs returns the testFuncs describing the tests that will be run.
// The returned testFuncs is always non-nil, even if an error occurred while
// processing test files.
function load_test_funcs(ptest: &Package) -> (&TestFuncs, Error) {
    let mutable t = &TestFuncs { package: ptest }
    let mutable err: Error = nil
    for file in ptest.package_public.test_go_files {
        {
            let lerr = t.load(filepath::join(ptest.package_public.dir, file), "_test", &t.import_test, &t.need_test)
            if lerr != nil and err == nil {
                err = lerr
            }
        }
    }
    for file in ptest.package_public.x_test_go_files {
        {
            let lerr = t.load(filepath::join(ptest.package_public.dir, file), "_xtest", &t.import_xtest, &t.need_xtest)
            if lerr != nil and err == nil {
                err = lerr
            }
        }
    }
    return (t, err)
}

function is_x_stdlib() -> boolean {
    let (_, err) = fsys::stat(filepath::join(cfg::goroo_tsrc, "testing", "testing.x"))
    return err == nil
}

// format_testmain returns the content of the _testmain.go file for t.
function format_testmain(t: &TestFuncs) -> ([byte], Error) {
    let mutable buf = bytes::Buffer {}
    let mutable tmpl = testmain_tmpl
    if is_x_stdlib() {
        tmpl = testmain_x_tmpl
    }
    {
        let err = tmpl.execute(&buf, t)
        if err != nil {
            return (nil, err)
        }
    }
    return (buf.bytes(), nil)
}

struct TestFuncs {
    export tests: [TestFunc],
    export benchmarks: [TestFunc],
    export fuzz_targets: [TestFunc],
    export examples: [TestFunc],
    export test_main: &TestFunc,
    export package: &Package,
    export import_test: boolean,
    export need_test: boolean,
    export import_xtest: boolean,
    export need_xtest: boolean,
    export cover: &TestCover,
}

// TestFuncs.import_path returns the import path of the package being tested, if it is within GOPATH.
// This is printed by the testing package when running benchmarks.
export function (t: &TestFuncs).import_path() -> string {
    let pkg = t.package.package_public.import_path
    if strings::has_prefix(pkg, "_/") {
        return ""
    }
    if pkg == "command-line-arguments" {
        return ""
    }
    return pkg
}

export function (t: &TestFuncs).module_path() -> string {
    let m = t.package.package_public.module
    if m == nil {
        return ""
    }
    return m.path
}

// TestFuncs.covered returns a string describing which packages are being tested for coverage.
// If the covered package is the same as the tested package, it returns the empty string.
// Otherwise it is a comma-separated human-readable list of packages beginning with
// " in", ready for use in the coverage message.
export function (t: &TestFuncs).covered() -> string {
    if t.cover == nil or t.cover.paths == nil {
        return ""
    }
    return " in " + strings::join(t.cover.paths, ", ")
}

export function (t: &TestFuncs).cover_selected_packages() -> string {
    if t.cover == nil or t.cover.paths == nil {
        return "[]string{\"" + t.package.package_public.import_path + "\"}"
    }
    let mutable sb = strings::Builder {}
    fmt::fprintf(&sb, "[]string{")
    for (k, p) in t.cover.pkgs {
        if k != 0 {
            sb.write_string(", ")
        }
        fmt::fprintf(&sb, "\"%s\"", p.package_public.import_path)
    }
    sb.write_string("}")
    return sb.string()
}

// TestFuncs.tested returns the name of the package being tested.
export function (t: &TestFuncs).tested() -> string {
    return t.package.package_public.name
}

struct TestFunc {
    export package: string,
    export name: string,
    export output: string,
    export unordered: boolean,
}

let mutable test_file_set = token::new_file_set()

function (mutable t: &TestFuncs).load(filename: string, pkg: string, mutable do_import: &boolean, mutable seen: &boolean) -> Error {
    if strings::has_suffix(filename, ".x") {
        return t.load_x(filename, pkg, do_import, seen)
    }
    let (mutable src, mutable err) = fsys::open(filename)
    if err != nil {
        return err
    }
    defer src.close()
    let mutable f: &ast::File = nil
    (f, err) = parser::parse_file(test_file_set, filename, src, parser::PARSE_COMMENTS | parser::SKIP_OBJECT_RESOLUTION)
    if err != nil {
        return err
    }
    for d in f.decls {
        let (mutable n, ok) = try_as<&ast::FuncDecl>(d)
        if not ok {
            continue
        }
        if n.recv != nil {
            continue
        }
        let name = n.name.string()
        when {
            name == "TestMain" or name == "test_main" => {
                if is_test_func(n, "T") {
                    t.tests = t.tests.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                    (*do_import, *seen) = (true, true)
                    continue
                }
                let err = check_test_func(n, "M")
                if err != nil {
                    return err
                }
                if t.test_main != nil {
                    return errors::new("multiple definitions of TestMain")
                }
                t.test_main = &TestFunc { package: pkg, name: name, output: "", unordered: false }
                (*do_import, *seen) = (true, true)
            }
            is_test(name, "Test") => {
                let err = check_test_func(n, "T")
                if err != nil {
                    return err
                }
                t.tests = t.tests.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
            is_test(name, "Benchmark") => {
                let err = check_test_func(n, "B")
                if err != nil {
                    return err
                }
                t.benchmarks = t.benchmarks.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
            is_test(name, "Fuzz") => {
                let err = check_test_func(n, "F")
                if err != nil {
                    return err
                }
                t.fuzz_targets = t.fuzz_targets.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
        }
    }
    let ex = doc::examples(f)
    sort::slice(ex, function(i: integer, j: integer) -> boolean {
        return ex[i].order < ex[j].order
    })
    for e in ex {
        *do_import = true
        if e.output == "" and not e.empty_output {
            continue
        }
        t.examples = t.examples.appending(TestFunc { package: pkg, name: "Example" + e.name, output: e.output, unordered: e.unordered })
        *seen = true
    }
    return nil
}

function (mutable t: &TestFuncs).load_x(filename: string, pkg: string, mutable do_import: &boolean, mutable seen: &boolean) -> Error {
    let (mutable src, mutable err) = fsys::open(filename)
    if err != nil {
        return err
    }
    defer src.close()
    let mutable data: [byte] = nil
    (data, err) = io::read_all(src)
    if err != nil {
        return err
    }
    let mutable in_block_comment = false
    let lines = strings::split(data as string, "\n")
    for raw in lines {
        let mutable line = strings::trim_space(strings::trim_suffix(raw, "\r"))
        if in_block_comment {
            {
                let idx = strings::index(line, "*/")
                if idx >= 0 {
                    line = strings::trim_space(line[idx + 2..])
                    in_block_comment = false
                } else {
                    continue
                }
            }
        }
        if strings::has_prefix(line, "/*") {
            {
                let idx = strings::index(line[2..], "*/")
                if idx >= 0 {
                    line = strings::trim_space(line[idx + 4..])
                } else {
                    in_block_comment = true
                    continue
                }
            }
        }
        if line == "" or strings::has_prefix(line, "//") {
            continue
        }
        let (mutable rest, mutable ok) = strings::cut_prefix(line, "export function ")
        if not ok {
            (rest, ok) = strings::cut_prefix(line, "export\tfunction\t")
            if not ok {
                continue
            }
        }
        rest = strings::trim_space(rest)
        let paren = strings::index_byte(rest, '(')
        if paren <= 0 {
            continue
        }
        let name = strings::trim_space(rest[..<paren])
        if strings::contains_any(name, ":< \t") {
            continue
        }
        let mutable params = rest[paren + 1..]
        {
            let end = strings::index_byte(params, ')')
            if end >= 0 {
                params = params[..<end]
            }
        }
        when {
            name == "TestMain" or name == "test_main" => {
                if strings::contains(params, "M") {
                    if t.test_main != nil {
                        return errors::new("multiple definitions of TestMain")
                    }
                    t.test_main = &TestFunc { package: pkg, name: name, output: "", unordered: false }
                } else {
                    t.tests = t.tests.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                }
                (*do_import, *seen) = (true, true)
            }
            strings::has_prefix(name, "test_") or is_test(name, "Test") => {
                t.tests = t.tests.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
            strings::has_prefix(name, "benchmark_") or is_test(name, "Benchmark") => {
                t.benchmarks = t.benchmarks.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
            strings::has_prefix(name, "fuzz_") or is_test(name, "Fuzz") => {
                t.fuzz_targets = t.fuzz_targets.appending(TestFunc { package: pkg, name: name, output: "", unordered: false })
                (*do_import, *seen) = (true, true)
            }
        }
    }
    return nil
}

function check_test_func(mutable fn: &ast::FuncDecl, arg: string) -> Error {
    let mutable why: string = ""
    if not is_test_func(fn, arg) {
        why = fmt::sprintf("must be: func %s(%s *testing.%s)", fn.name.string(), strings::to_lower(arg), arg)
    }
    if fn.type.type_params.num_fields() > 0 {
        why = "test functions cannot have type parameters"
    }
    if why != "" {
        let pos = test_file_set.position(fn.pos())
        return fmt::errorf("%s: wrong signature for %s, %s", pos, fn.name.string(), why)
    }
    return nil
}

let testmain_tmpl = lazytemplate::new("main", "\n// Code generated by 'go test'. DO NOT EDIT.\n\npackage main\n\nimport (\n\t\"os\"\n{{if .TestMain}}\n\t\"reflect\"\n{{end}}\n\t\"testing\"\n\t\"testing/internal/testdeps\"\n{{if .Cover}}\n\t\"internal/coverage/cfile\"\n{{end}}\n\n{{if .ImportTest}}\n\t{{if .NeedTest}}_test{{else}}_{{end}} {{.Package.package_public.import_path | printf \"%q\"}}\n{{end}}\n{{if .ImportXtest}}\n\t{{if .NeedXtest}}_xtest{{else}}_{{end}} {{.Package.package_public.import_path | printf \"%s_test\" | printf \"%q\"}}\n{{end}}\n)\n\nvar tests = []testing.InternalTest{\n{{range .Tests}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar benchmarks = []testing.InternalBenchmark{\n{{range .Benchmarks}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar fuzzTargets = []testing.InternalFuzzTarget{\n{{range .FuzzTargets}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar examples = []testing.InternalExample{\n{{range .Examples}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}, {{.Output | printf \"%q\"}}, {{.Unordered}}},\n{{end}}\n}\n\nfunc init() {\n{{if .Cover}}\n\ttestdeps.CoverMode = {{printf \"%q\" .Cover.Mode}}\n\ttestdeps.Covered = {{printf \"%q\" .Covered}}\n\ttestdeps.CoverSelectedPackages = {{printf \"%s\" .CoverSelectedPackages}}\n\ttestdeps.CoverSnapshotFunc = cfile.Snapshot\n\ttestdeps.CoverProcessTestDirFunc = cfile.ProcessCoverTestDir\n\ttestdeps.CoverMarkProfileEmittedFunc = cfile.MarkProfileEmitted\n\n{{end}}\n\ttestdeps.ModulePath = {{.ModulePath | printf \"%q\"}}\n\ttestdeps.ImportPath = {{.ImportPath | printf \"%q\"}}\n}\n\nfunc main() {\n\tm := testing.MainStart(testdeps.TestDeps{}, tests, benchmarks, fuzzTargets, examples)\n{{with .TestMain}}\n\t{{.Package}}.{{.Name}}(m)\n\tos.Exit(int(reflect.ValueOf(m).Elem().FieldByName(\"exitCode\").Int()))\n{{else}}\n\tos.Exit(m.Run())\n{{end}}\n}\n\n")

let testmain_x_tmpl = lazytemplate::new("main_x", "\n// Code generated by 'go test'. DO NOT EDIT.\n\npackage main\n\nimport (\n\t\"os\"\n{{if .TestMain}}\n\t\"reflect\"\n{{end}}\n\t\"testing\"\n\t\"testing/internal/testdeps\"\n{{if .Cover}}\n\t\"internal/coverage/cfile\"\n{{end}}\n\n{{if .ImportTest}}\n\t{{if .NeedTest}}_test{{else}}_{{end}} {{.Package.package_public.import_path | printf \"%q\"}}\n{{end}}\n{{if .ImportXtest}}\n\t{{if .NeedXtest}}_xtest{{else}}_{{end}} {{.Package.package_public.import_path | printf \"%s_test\" | printf \"%q\"}}\n{{end}}\n)\n\nvar tests = []testing.InternalTest{\n{{range .Tests}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar benchmarks = []testing.InternalBenchmark{\n{{range .Benchmarks}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar fuzzTargets = []testing.InternalFuzzTarget{\n{{range .FuzzTargets}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}},\n{{end}}\n}\n\nvar examples = []testing.InternalExample{\n{{range .Examples}}\n\t{\"{{.Name}}\", {{.Package}}.{{.Name}}, {{.Output | printf \"%q\"}}, {{.Unordered}}},\n{{end}}\n}\n\nfunc init() {\n{{if .Cover}}\n\ttestdeps.cover_mode = {{printf \"%q\" .Cover.Mode}}\n\ttestdeps.covered = {{printf \"%q\" .Covered}}\n\ttestdeps.cover_selected_packages = {{printf \"%s\" .CoverSelectedPackages}}\n\ttestdeps.cover_snapshot_func = cfile.snapshot\n\ttestdeps.cover_process_test_dir_func = cfile.process_cover_test_dir\n\ttestdeps.cover_mark_profile_emitted_func = cfile.mark_profile_emitted\n\n{{end}}\n\ttestdeps.module_path = {{.ModulePath | printf \"%q\"}}\n\ttestdeps.import_path = {{.ImportPath | printf \"%q\"}}\n}\n\nfunc main() {\n\tm := testing.main_start(testdeps.TestDeps{}, tests, benchmarks, fuzzTargets, examples)\n{{with .TestMain}}\n\t{{.Package}}.{{.Name}}(m)\n\tos.exit(int(reflect.value_of(m).elem().field_by_name(\"exit_code\").int()))\n{{else}}\n\tos.exit(m.run())\n{{end}}\n}\n\n")
