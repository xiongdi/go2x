// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/go/internal/modindex/read.x
module modindex

import bytes
import encoding.binary
import errors
import fmt
import x.build
import x.build.constraint
import x.token
import internal.godebug
import internal.goroot
import path
import path.filepath
import runtime
import runtime.debug
import sort
import strings
import sync
import time
import unsafe
import cmd.x.internal.base
import cmd.x.internal.cache
import cmd.x.internal.cfg
import cmd.x.internal.fsys
import cmd.x.internal.imports
import cmd.x.internal.str
import cmd.internal.par

// enabled is used to flag off the behavior of the module index on tip, for debugging.
let enabled = godebug::new("#goindex").value() != "0"

// Module represents and encoded module index file. It is used to
// do the equivalent of build.Import of packages in the module and answer other
// questions based on the index file's data.
export struct Module {
    modroot: string,
    d: &Decoder,
    n: integer,
}

// module_hash returns an ActionID corresponding to the state of the module
// located at filesystem path modroot.
function module_hash(modroot: string, ismodcache: boolean) -> (cache::ActionID, Error) {
    if not ismodcache {
        return (cache::ActionID::zero(), err_not_indexed)
    }
    let mutable h = cache::new_hash("moduleIndex")
    fmt::fprintf(h, "module index %s %s %v\n", runtime::version(), INDEX_VERSION, modroot)
    return (h.sum(), nil)
}

const MOD_TIME_CUTOFF = 2 * time::SECOND

// dir_hash returns an ActionID corresponding to the state of the package
// located at filesystem path pkgdir.
function dir_hash(modroot: string, pkgdir: string) -> (cache::ActionID, Error) {
    let mutable h = cache::new_hash("moduleIndex")
    fmt::fprintf(h, "modroot %s\n", modroot)
    fmt::fprintf(h, "package %s %s %v\n", runtime::version(), INDEX_VERSION, pkgdir)
    let (dirs, err) = fsys::read_dir(pkgdir)
    if err != nil {
        return (cache::ActionID::zero(), err_not_indexed)
    }
    let cutoff = time::now().add(-MOD_TIME_CUTOFF)
    for d in dirs {
        if d.is_dir() {
            continue
        }
        if not d.type().is_regular() {
            return (cache::ActionID::zero(), err_not_indexed)
        }
        let (info, err) = d.info()
        if err != nil {
            return (cache::ActionID::zero(), err_not_indexed)
        }
        if info.mod_time().after(cutoff) {
            return (cache::ActionID::zero(), err_not_indexed)
        }
        fmt::fprintf(h, "file %v %v %v\n", info.name(), info.mod_time(), info.size())
    }
    return (h.sum(), nil)
}

export let err_not_indexed = errors::new("not in module index")

let err_disabled = fmt::errorf("%w: module indexing disabled", err_not_indexed)

let err_not_from_module_cache = fmt::errorf("%w: not from module cache", err_not_indexed)

let err_fips140 = fmt::errorf("%w: fips140 snapshots not indexed", err_not_indexed)

// get_package returns the IndexPackage for the directory at the given path.
// It will return ErrNotIndexed if the directory should be read without
// using the index, for instance because the index is disabled, or the package
// is not in a module.
export function get_package(mutable modroot: string, mutable pkgdir: string) -> (&IndexPackage, Error) {
    let (mutable mi, err) = get_module(modroot)
    if err == nil {
        return (mi.package(rel_path(pkgdir, modroot)), nil)
    }
    if not errors::is(err, err_not_from_module_cache) {
        return (nil, err)
    }
    if cfg::build_context.compiler == "gccgo" and str::has_file_path_prefix(modroot, cfg::goroo_tsrc) {
        return (nil, err)
    }
    if strings::contains(filepath::to_slash(pkgdir), "internal/fips140/v") {
        return (nil, err_fips140)
    }
    modroot = filepath::clean(modroot)
    pkgdir = filepath::clean(pkgdir)
    return open_index_package(modroot, pkgdir)
}

// get_module returns the Module for the given modroot.
// It will return ErrNotIndexed if the directory should be read without
// using the index, for instance because the index is disabled, or the package
// is not in a module.
export function get_module(mutable modroot: string) -> (&Module, Error) {
    let (dir, _, _) = cache::default_dir()
    if not enabled or dir == "off" {
        return (nil, err_disabled)
    }
    if modroot == "" {
        panic("modindex.GetPackage called with empty modroot")
    }
    if cfg::build_mod == "vendor" {
        return (nil, err_not_from_module_cache)
    }
    modroot = filepath::clean(modroot)
    if str::has_file_path_prefix(modroot, cfg::goroo_tsrc) or not str::has_file_path_prefix(modroot, cfg::gomodcache) {
        return (nil, err_not_from_module_cache)
    }
    return open_index_module(modroot, true)
}

let mutable mcache: par::ErrCache<string, &Module>

// open_index_module returns the module index for modPath.
// It will return ErrNotIndexed if the module can not be read
// using the index because it contains symlinks.
function open_index_module(modroot: string, ismodcache: boolean) -> (&Module, Error) {
    return mcache.do(modroot, function() -> (&Module, Error) {
        fsys::trace("openIndexModule", modroot)
        let (id, mutable err) = module_hash(modroot, ismodcache)
        if err != nil {
            return (nil, err)
        }
        let mutable data: [byte] = nil
        let mutable opened: boolean = false
        (data, _, opened, err) = cache::get_mmap(cache::default(), id)
        if err != nil {
            (data, err) = index_module(modroot)
            if err != nil {
                return (nil, err)
            }
            if runtime::GOOS != "windows" or not opened {
                {
                    err = cache::put_bytes(cache::default(), id, data)
                    if err != nil {
                        return (nil, err)
                    }
                }
            }
        }
        let mutable mi: &Module = nil
        (mi, err) = from_bytes(modroot, data)
        if err != nil {
            return (nil, err)
        }
        return (mi, nil)
    })
}

let mutable pcache: par::ErrCache<[string; 2], &IndexPackage>

function open_index_package(modroot: string, pkgdir: string) -> (&IndexPackage, Error) {
    return pcache.do(([string; 2]) { modroot, pkgdir }, function() -> (&IndexPackage, Error) {
        fsys::trace("openIndexPackage", pkgdir)
        let (id, mutable err) = dir_hash(modroot, pkgdir)
        if err != nil {
            return (nil, err)
        }
        let mutable data: [byte] = nil
        let mutable opened: boolean = false
        (data, _, opened, err) = cache::get_mmap(cache::default(), id)
        if err != nil {
            data = index_package(modroot, pkgdir)
            if runtime::GOOS != "windows" or not opened {
                {
                    err = cache::put_bytes(cache::default(), id, data)
                    if err != nil {
                        return (nil, err)
                    }
                }
            }
        }
        let mutable pkg: &IndexPackage = nil
        (pkg, err) = package_from_bytes(modroot, data)
        if err != nil {
            return (nil, err)
        }
        return (pkg, nil)
    })
}

let err_corrupt = errors::new("corrupt index")

// protect marks the start of a large section of code that accesses the index.
// It should be used as:
// defer unprotect(protect, &err)
// It should not be used for trivial accesses which would be
// dwarfed by the overhead of the defer.
function protect() -> boolean {
    return debug::set_panic_on_fault(true)
}

let is_test = false

// unprotect marks the end of a large section of code that accesses the index.
// It should be used as:
// defer unprotect(protect, &err)
// end looks for panics due to errCorrupt or bad mmap accesses.
// When it finds them, it adds explanatory text, consumes the panic, and sets *errp instead.
// If errp is nil, end adds the explanatory text but then calls base.Fatalf.
function unprotect(old: boolean, mutable errp: &Error) {
    // SetPanicOnFault's errors _may_ satisfy this interface. Even though it's not guaranteed
    // that all its errors satisfy this interface, we'll only check for these errors so that
    // we don't suppress panics that could have been produced from other sources.
    interface Addrer {
        function addr() -> uintptr
    }
    debug::set_panic_on_fault(old)
    {
        let e = recover()
        if e != nil {
            {
                let (_, ok) = try_as<Addrer>(e)
                if ok or e == err_corrupt {
                    let err = fmt::errorf("error reading module index: %v", e)
                    if errp != nil {
                        *errp = err
                        return
                    }
                    if is_test {
                        panic(err)
                    }
                    base::fatalf("%v", err)
                }
            }
            panic(e)
        }
    }
}

// from_bytes returns a *Module given the encoded representation.
function from_bytes(moddir: string, data: [byte]) -> (mutable m: &Module, mutable err: Error) {
    if not enabled {
        panic("use of index")
    }
    defer unprotect(protect(), &err)
    if not bytes::has_prefix(data, (INDEX_VERSION + "\n") as [byte]) {
        return (nil, err_corrupt)
    }
    const HDR = (INDEX_VERSION + "\n").length()
    let mutable d = &Decoder { data: data }
    let str = d.int_at(HDR)
    if str < HDR + 8 or d.data.length() < str {
        return (nil, err_corrupt)
    }
    (d.data, d.str) = (data[..<str], d.data[str..])
    if d.str.length() == 0 or d.str[0] != 0 or d.str[d.str.length() - 1] != 0xFF {
        return (nil, err_corrupt)
    }
    let n = d.int_at(HDR + 4)
    if n < 0 or n > (d.data.length() - 8) / 8 {
        return (nil, err_corrupt)
    }
    m = &Module { modroot: moddir, d: d, n: n }
    return (m, nil)
}

// package_from_bytes returns a *IndexPackage given the encoded representation.
function package_from_bytes(modroot: string, data: [byte]) -> (&IndexPackage, Error) {
    let mutable err: Error = nil
    let mutable m: &Module = nil
    (m, err) = from_bytes(modroot, data)
    if err != nil {
        return (nil, err)
    }
    if m.n != 1 {
        return (nil, fmt::errorf("corrupt single-package index"))
    }
    return (m.pkg(0), nil)
}

// Module.pkg_dir returns the dir string of the i'th package in the index.
function (mutable m: &Module).pkg_dir(i: integer) -> string {
    if i < 0 or i >= m.n {
        panic(err_corrupt)
    }
    return m.d.string_at(12 + 8 + 8 * i)
}

// Module.pkg_off returns the offset of the data for the i'th package in the index.
function (mutable m: &Module).pkg_off(i: integer) -> integer {
    if i < 0 or i >= m.n {
        panic(err_corrupt)
    }
    return m.d.int_at(12 + 8 + 8 * i + 4)
}

// Module.walk calls f for each package in the index, passing the path to that package relative to the module root.
export function (mutable m: &Module).walk(f: (string) -> unit) {
    defer unprotect(protect(), nil)
    {
        let mutable i = 0
        while i < m.n {
            f(m.pkg_dir(i))
            i += 1
        }
    }
}

// rel_path returns the path relative to the module's root.
function rel_path(path: string, modroot: string) -> string {
    return str::trim_file_path_prefix(filepath::clean(path), filepath::clean(modroot))
}

let installgoroot_all = godebug::new("installgoroot").value() == "all"

// IndexPackage.import is the equivalent of build.Import given the information in Module.
export function (rp: &IndexPackage).import(mutable bctxt: build::Context, mode: build::ImportMode) -> (mutable p: &build::Package, mutable err: Error) {
    defer unprotect(protect(), &err)
    let mutable ctxt = ((&bctxt) as unsafe::Pointer) as &Context
    p = &build::Package {}
    p.import_path = "."
    p.dir = filepath::join(rp.modroot, rp.dir)
    let mutable pkgerr: Error = nil
    when ctxt.compiler is {
        "gccgo" | "gc" => {
        }
        _ => {
            pkgerr = fmt::errorf("import %q: unknown compiler %q", p.dir, ctxt.compiler)
        }
    }
    if p.dir == "" {
        return (p, fmt::errorf("import %q: import of unknown directory", p.dir))
    }
    let in_testdata = function(mutable sub: string) -> boolean {
        sub = filepath::to_slash(sub)
        return strings::contains(sub, "/testdata/") or strings::has_suffix(sub, "/testdata") or str::has_path_prefix(sub, "testdata")
    }
    let mutable pkga: string = ""
    if not in_testdata(rp.dir) {
        if ctxt.goroot != "" and str::has_file_path_prefix(p.dir, cfg::goroo_tsrc) and p.dir != cfg::goroo_tsrc {
            p.root = ctxt.goroot
            p.goroot = true
            let modprefix = str::trim_file_path_prefix(rp.modroot, cfg::goroo_tsrc)
            p.import_path = rp.dir
            if modprefix != "" {
                p.import_path = filepath::join(modprefix, p.import_path)
            }
            let mutable pkgtargetroot: string = ""
            let mutable suffix = ""
            if ctxt.install_suffix != "" {
                suffix = "_" + ctxt.install_suffix
            }
            when ctxt.compiler is {
                "gccgo" => {
                    pkgtargetroot = "pkg/gccgo_" + ctxt.goos + "_" + ctxt.goarch + suffix
                    let (dir, elem) = path::split(p.import_path)
                    pkga = pkgtargetroot + "/" + dir + "lib" + elem + ".a"
                }
                "gc" => {
                    pkgtargetroot = "pkg/" + ctxt.goos + "_" + ctxt.goarch + suffix
                    pkga = pkgtargetroot + "/" + p.import_path + ".a"
                }
            }
            p.src_root = ctxt.join_path_inner(p.root, "src")
            p.pkg_root = ctxt.join_path_inner(p.root, "pkg")
            p.bin_dir = ctxt.join_path_inner(p.root, "bin")
            if pkga != "" {
                p.pkg_target_root = ctxt.join_path_inner(p.root, pkgtargetroot)
                if not p.goroot or (installgoroot_all and p.import_path != "unsafe" and p.import_path != "builtin") {
                    p.pkg_obj = ctxt.join_path_inner(p.root, pkga)
                }
            }
        }
    }
    if rp.error != nil {
        if errors::is(rp.error, err_cannot_find_package) and ctxt.compiler == "gccgo" and p.goroot {
            return (p, nil)
        }
        return (p, rp.error)
    }
    if mode & build::FIND_ONLY != 0 {
        return (p, pkgerr)
    }
    let mutable bad_go_error: Error = nil
    let mutable bad_go_files = ({string: boolean})::new()
    let bad_go_file = function(name: string, err: Error) {
        if bad_go_error == nil {
            bad_go_error = err
        }
        if not bad_go_files[name] {
            p.invalid_go_files = p.invalid_go_files.appending(name)
            bad_go_files[name] = true
        }
    }
    let mutable sfiles: [string] = nil
    let mutable first_file: string = ""
    let embed_pos = ({string: [token::Position]})::new()
    let test_embed_pos = ({string: [token::Position]})::new()
    let x_test_embed_pos = ({string: [token::Position]})::new()
    let import_pos = ({string: [token::Position]})::new()
    let test_import_pos = ({string: [token::Position]})::new()
    let x_test_import_pos = ({string: [token::Position]})::new()
    let mutable all_tags = ({string: boolean})::new()
    for tf in rp.source_files {
        let name = tf.name()
        if strings::has_suffix(name, ".go") or strings::has_suffix(name, ".x") {
            {
                let error_val = tf.error()
                if error_val != "" {
                    bad_go_file(name, errors::new(tf.error()))
                    continue
                } else {
                    {
                        let parse_error = tf.parse_error()
                        if parse_error != "" {
                            bad_go_file(name, parse_error_from_string(tf.parse_error()))
                        }
                    }
                }
            }
        }
        let mutable should_build = true
        if not ctxt.good_os_arch_file(name, all_tags) and not ctxt.use_all_files {
            should_build = false
        } else {
            {
                let go_build_constraint = tf.go_build_constraint()
                if go_build_constraint != "" {
                    let (x, err) = constraint::parse(go_build_constraint)
                    if err != nil {
                        return (p, fmt::errorf("%s: parsing //go:build line: %v", name, err))
                    }
                    should_build = ctxt.eval(x, all_tags)
                } else {
                    {
                        let plus_build_constraints = tf.plus_build_constraints()
                        if plus_build_constraints.length() > 0 {
                            for text in plus_build_constraints {
                                {
                                    let (x, err) = constraint::parse(text)
                                    if err == nil {
                                        if not ctxt.eval(x, all_tags) {
                                            should_build = false
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let ext = name_ext(name)
        if not should_build or tf.ignore_file() {
            if ext == ".go" or ext == ".x" {
                p.ignored_go_files = p.ignored_go_files.appending(name)
            } else if file_list_for_ext(p, ext) != nil {
                p.ignored_other_files = p.ignored_other_files.appending(name)
            }
            continue
        }
        when ext is {
            ".go" | ".x" => {
            }
            ".S" | ".sx" => {
                sfiles = sfiles.appending(name)
                continue
            }
            _ => {
                {
                    let mutable list = file_list_for_ext(p, ext)
                    if list != nil {
                        *list = (*list).appending(name)
                    }
                }
                continue
            }
        }
        let mutable pkg = tf.pkg_name()
        if pkg == "documentation" {
            p.ignored_go_files = p.ignored_go_files.appending(name)
            continue
        }
        let is_test = strings::has_suffix(name, "_test.go") or strings::has_suffix(name, "_test.x")
        let mutable is_x_test = false
        if is_test and strings::has_suffix(tf.pkg_name(), "_test") and p.name != tf.pkg_name() {
            is_x_test = true
            pkg = pkg[..<pkg.length() - "_test".length()]
        }
        if not is_test and tf.binary_only() {
            p.binary_only = true
        }
        if p.name == "" {
            p.name = pkg
            first_file = name
        } else if pkg != p.name {
            bad_go_file(name, &MultiplePackageError { dir: p.dir, packages: [p.name, pkg], files: [first_file, name] })
        }
        if p.doc == "" and not is_test and not is_x_test {
            {
                let synopsis = tf.synopsis()
                if synopsis != "" {
                    p.doc = synopsis
                }
            }
        }
        let mutable is_cx = false
        let imports = tf.imports()
        for imp in imports {
            if imp.path == "C" {
                if is_test {
                    bad_go_file(name, fmt::errorf("use of cx in test %s not supported", name))
                    continue
                }
                is_cx = true
            }
        }
        {
            let directives = tf.cx_directives()
            if directives != "" {
                {
                    let err = ctxt.save_cx(name, p, directives)
                    if err != nil {
                        bad_go_file(name, err)
                    }
                }
            }
        }
        let mutable file_list: &[string] = nil
        let mutable import_map: {string: [token::Position]} = nil
        let mutable embed_map: {string: [token::Position]} = nil
        let mutable directives: &[build::Directive] = nil
        when {
            is_cx => {
                all_tags["cx"] = true
                if ctxt.cx_enabled {
                    file_list = &p.cx_files
                    import_map = import_pos
                    embed_map = embed_pos
                    directives = &p.directives
                } else {
                    file_list = &p.ignored_go_files
                }
            }
            is_x_test => {
                file_list = &p.x_test_go_files
                import_map = x_test_import_pos
                embed_map = x_test_embed_pos
                directives = &p.x_test_directives
            }
            is_test => {
                file_list = &p.test_go_files
                import_map = test_import_pos
                embed_map = test_embed_pos
                directives = &p.test_directives
            }
            _ => {
                file_list = &p.go_files
                import_map = import_pos
                embed_map = embed_pos
                directives = &p.directives
            }
        }
        *file_list = (*file_list).appending(name)
        if import_map != nil {
            for imp in imports {
                import_map[imp.path] = import_map[imp.path].appending(imp.position)
            }
        }
        if embed_map != nil {
            for e in tf.embeds() {
                embed_map[e.pattern] = embed_map[e.pattern].appending(e.position)
            }
        }
        if directives != nil {
            *directives = (*directives).extend(tf.directives())
        }
    }
    (p.embed_patterns, p.embed_pattern_pos) = clean_decls(embed_pos)
    (p.test_embed_patterns, p.test_embed_pattern_pos) = clean_decls(test_embed_pos)
    (p.x_test_embed_patterns, p.x_test_embed_pattern_pos) = clean_decls(x_test_embed_pos)
    (p.imports, p.import_pos) = clean_decls(import_pos)
    (p.test_imports, p.test_import_pos) = clean_decls(test_import_pos)
    (p.x_test_imports, p.x_test_import_pos) = clean_decls(x_test_import_pos)
    for tag in all_tags.keys() {
        p.all_tags = p.all_tags.appending(tag)
    }
    sort::strings(p.all_tags)
    if p.cx_files.length() > 0 {
        p.s_files = p.s_files.extend(sfiles)
        sort::strings(p.s_files)
    } else {
        p.ignored_other_files = p.ignored_other_files.extend(sfiles)
        sort::strings(p.ignored_other_files)
    }
    if bad_go_error != nil {
        return (p, bad_go_error)
    }
    if p.go_files.length() + p.cx_files.length() + p.test_go_files.length() + p.x_test_go_files.length() == 0 {
        return (p, &build::NoGoError { dir: p.dir })
    }
    return (p, pkgerr)
}

// is_standard_package reports whether path is a standard package
// for the goroot and compiler using the module index if possible,
// and otherwise falling back to internal/goroot.IsStandardPackage
export function is_standard_package(goroot_: string, compiler: string, path: string) -> boolean {
    if not enabled or compiler != "gc" {
        return goroot::is_standard_package(fsys::read_dir, goroot_, compiler, path)
    }
    let mutable reldir = filepath::from_slash(path)
    let mutable modroot = filepath::join(goroot_, "src")
    if str::has_file_path_prefix(reldir, "cmd") {
        reldir = str::trim_file_path_prefix(reldir, "cmd")
        modroot = filepath::join(modroot, "cmd")
    }
    {
        let (mutable pkg, err) = get_package(modroot, filepath::join(modroot, reldir))
        if err == nil {
            let (has_go, err) = pkg.is_go_dir()
            return err == nil and has_go
        } else if errors::is(err, err_not_indexed) {
            return goroot::is_standard_package(fsys::read_dir, goroot_, compiler, path)
        }
    }
    return false
}

// IndexPackage.is_go_dir is the equivalent of fsys.IsGoDir using the information in the index.
export function (rp: &IndexPackage).is_go_dir() -> (_: boolean, mutable err: Error) {
    defer function() {
        {
            let e = recover()
            if e != nil {
                err = fmt::errorf("error reading module index: %v", e)
            }
        }
    }()
    for sf in rp.source_files {
        if strings::has_suffix(sf.name(), ".go") or strings::has_suffix(sf.name(), ".x") {
            return (true, nil)
        }
    }
    return (false, nil)
}

// IndexPackage.scan_dir implements imports.ScanDir using the information in the index.
export function (rp: &IndexPackage).scan_dir(tags: {string: boolean}) -> (mutable sorted_imports: [string], mutable sorted_test_imports: [string], mutable err: Error) {
    defer function() {
        {
            let e = recover()
            if e != nil {
                err = fmt::errorf("error reading module index: %v", e)
            }
        }
    }()
    let imports_ = ({string: boolean})::new()
    let test_imports = ({string: boolean})::new()
    let mutable num_files = 0
    label 'files:
    for sf in rp.source_files {
        let name = sf.name()
        if strings::has_prefix(name, "_") or strings::has_prefix(name, ".") or (not strings::has_suffix(name, ".go") and not strings::has_suffix(name, ".x")) or not imports::match_file(name, tags) {
            continue
        }
        let imps = sf.imports()
        for imp in imps {
            if imp.path == "C" and not tags["cx"] and not tags["*"] {
                continue 'files
            }
        }
        if not should_build(sf, tags) {
            continue
        }
        num_files += 1
        let mutable m = imports_
        if strings::has_suffix(name, "_test.go") or strings::has_suffix(name, "_test.x") {
            m = test_imports
        }
        for p in imps {
            m[p.path] = true
        }
    }
    if num_files == 0 {
        return (nil, nil, imports::err_no_go)
    }
    return (keys(imports_), keys(test_imports), nil)
}

function keys(m: {string: boolean}) -> [string] {
    let mutable list = ([string])::with_capacity(m.length())
    for k in m.keys() {
        list = list.appending(k)
    }
    sort::strings(list)
    return list
}

// implements imports.ShouldBuild in terms of an index sourcefile.
function should_build(mutable sf: &SourceFile, tags: {string: boolean}) -> boolean {
    {
        let go_build_constraint = sf.go_build_constraint()
        if go_build_constraint != "" {
            let (x, err) = constraint::parse(go_build_constraint)
            if err != nil {
                return false
            }
            return imports::eval(x, tags, true)
        }
    }
    let plus_build_constraints = sf.plus_build_constraints()
    for text in plus_build_constraints {
        {
            let (x, err) = constraint::parse(text)
            if err == nil {
                if not imports::eval(x, tags, true) {
                    return false
                }
            }
        }
    }
    return true
}

// IndexPackage holds the information in the index
// needed to load a package in a specific directory.
export struct IndexPackage {
    error: Error,
    dir: string,
    modroot: string,
    source_files: [&SourceFile],
}

let err_cannot_find_package = errors::new("cannot find package")

// Module.package and returns finds the package with the given path (relative to the module root).
// If the package does not exist, Package returns an IndexPackage that will return an
// appropriate error from its methods.
export function (mutable m: &Module).package(path: string) -> &IndexPackage {
    defer unprotect(protect(), nil)
    let (i, ok) = sort::find(m.n, function(i: integer) -> integer {
        return strings::compare(path, m.pkg_dir(i))
    })
    if not ok {
        return &IndexPackage { error: fmt::errorf("%w %q in:\n\t%s", err_cannot_find_package, path, filepath::join(m.modroot, path)) }
    }
    return m.pkg(i)
}

// Module.pkg returns the i'th IndexPackage in m.
function (mutable m: &Module).pkg(i: integer) -> &IndexPackage {
    let mutable r = m.d.read_at(m.pkg_off(i))
    let mutable p = &IndexPackage {}
    {
        let errstr = r.string()
        if errstr != "" {
            p.error = errors::new(errstr)
        }
    }
    p.dir = r.string()
    p.source_files = ([&SourceFile])::with_length(r.int())
    for i in 0..<p.source_files.length() {
        p.source_files[i] = &SourceFile { d: m.d, pos: r.int() }
    }
    p.modroot = m.modroot
    return p
}

// SourceFile represents the information of a given source file in the module index.
struct SourceFile {
    d: &Decoder,
    pos: integer,
    once_read_imports: sync::Once,
    saved_imports: [RawImport],
}

const SOURCE_FILE_ERROR = 0

const SOURCE_FILE_PARSE_ERROR = 4

const SOURCE_FILE_SYNOPSIS = 8

const SOURCE_FILE_NAME = 12

const SOURCE_FILE_PKG_NAME = 16

const SOURCE_FILE_IGNORE_FILE = 20

const SOURCE_FILE_BINARY_ONLY = 24

const SOURCE_FILE_CX_DIRECTIVES = 28

const SOURCE_FILE_GO_BUILD_CONSTRAINT = 32

const SOURCE_FILE_NUM_PLUS_BUILD_CONSTRAINTS = 36

function (mutable sf: &SourceFile).error() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_ERROR)
}

function (mutable sf: &SourceFile).parse_error() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_PARSE_ERROR)
}

function (mutable sf: &SourceFile).synopsis() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_SYNOPSIS)
}

function (mutable sf: &SourceFile).name() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_NAME)
}

function (mutable sf: &SourceFile).pkg_name() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_PKG_NAME)
}

function (mutable sf: &SourceFile).ignore_file() -> boolean {
    return sf.d.bool_at(sf.pos + SOURCE_FILE_IGNORE_FILE)
}

function (mutable sf: &SourceFile).binary_only() -> boolean {
    return sf.d.bool_at(sf.pos + SOURCE_FILE_BINARY_ONLY)
}

function (mutable sf: &SourceFile).cx_directives() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_CX_DIRECTIVES)
}

function (mutable sf: &SourceFile).go_build_constraint() -> string {
    return sf.d.string_at(sf.pos + SOURCE_FILE_GO_BUILD_CONSTRAINT)
}

function (mutable sf: &SourceFile).plus_build_constraints() -> [string] {
    let mutable pos = sf.pos + SOURCE_FILE_NUM_PLUS_BUILD_CONSTRAINTS
    let n = sf.d.int_at(pos)
    pos += 4
    let mutable ret = ([string])::with_length(n)
    {
        let mutable i = 0
        while i < n {
            ret[i] = sf.d.string_at(pos)
            pos += 4
            i += 1
        }
    }
    return ret
}

function (mutable sf: &SourceFile).imports_offset() -> integer {
    let pos = sf.pos + SOURCE_FILE_NUM_PLUS_BUILD_CONSTRAINTS
    let n = sf.d.int_at(pos)
    return pos + 4 + n * 4
}

function (mutable sf: &SourceFile).embeds_offset() -> integer {
    let pos = sf.imports_offset()
    let n = sf.d.int_at(pos)
    return pos + 4 + n * 4 * 5
}

function (mutable sf: &SourceFile).directives_offset() -> integer {
    let pos = sf.embeds_offset()
    let n = sf.d.int_at(pos)
    return pos + 4 + n * 4 * 5
}

function (mutable sf: &SourceFile).imports() -> [RawImport] {
    sf.once_read_imports.do(function() {
        let imports_offset = sf.imports_offset()
        let mutable r = sf.d.read_at(imports_offset)
        let num_imports = r.int()
        let mutable ret = ([RawImport])::with_length(num_imports)
        {
            let mutable i = 0
            while i < num_imports {
                ret[i] = RawImport { path: r.string(), position: r.tokpos() }
                i += 1
            }
        }
        sf.saved_imports = ret
    })
    return sf.saved_imports
}

function (mutable sf: &SourceFile).embeds() -> [Embed] {
    let embeds_offset = sf.embeds_offset()
    let mutable r = sf.d.read_at(embeds_offset)
    let num_embeds = r.int()
    let mutable ret = ([Embed])::with_length(num_embeds)
    for i in 0..<ret.length() {
        ret[i] = Embed { pattern: r.string(), position: r.tokpos() }
    }
    return ret
}

function (mutable sf: &SourceFile).directives() -> [build::Directive] {
    let directives_offset = sf.directives_offset()
    let mutable r = sf.d.read_at(directives_offset)
    let num_directives = r.int()
    let mutable ret = ([build::Directive])::with_length(num_directives)
    for i in 0..<ret.length() {
        ret[i] = build::Directive { text: r.string(), pos: r.tokpos() }
    }
    return ret
}

function as_string(b: [byte]) -> string {
    return unsafe::string(unsafe::slice_data(b), b.length())
}

// A decoder helps decode the index format.
struct Decoder {
    data: [byte],
    str: [byte],
}

// Decoder.int_at returns the int at the given offset in d.data.
function (d: &Decoder).int_at(off: integer) -> integer {
    if off < 0 or d.data.length() - off < 4 {
        panic(err_corrupt)
    }
    let i = binary::little_endian.uint32(d.data[off..<off + 4])
    if (i as int32) >> 31 != 0 {
        panic(err_corrupt)
    }
    return i as integer
}

// Decoder.bool_at returns the bool at the given offset in d.data.
function (mutable d: &Decoder).bool_at(off: integer) -> boolean {
    return d.int_at(off) != 0
}

// Decoder.string_at returns the string pointed at by the int at the given offset in d.data.
function (mutable d: &Decoder).string_at(off: integer) -> string {
    return d.string_table_at(d.int_at(off))
}

// Decoder.string_table_at returns the string at the given offset in the string table d.str.
function (d: &Decoder).string_table_at(off: integer) -> string {
    if off < 0 or off >= d.str.length() {
        panic(err_corrupt)
    }
    let s = d.str[off..]
    let (v, n) = binary::uvarint(s)
    if n <= 0 or v > s[n..].length() as uint64 {
        panic(err_corrupt)
    }
    return as_string(s[n..<n + (v as integer)])
}

// A reader reads sequential fields from a section of the index format.
struct Reader {
    d: &Decoder,
    pos: integer,
}

// Decoder.read_at returns a reader starting at the given position in d.
function (d: &Decoder).read_at(pos: integer) -> &Reader {
    return &Reader { d: d, pos: pos }
}

// Reader.int reads the next int.
function (mutable r: &Reader).int() -> integer {
    let i = r.d.int_at(r.pos)
    r.pos += 4
    return i
}

// Reader.string reads the next string.
function (mutable r: &Reader).string() -> string {
    return r.d.string_table_at(r.int())
}

// Reader.tokpos reads the next token.Position.
function (mutable r: &Reader).tokpos() -> token::Position {
    return token::Position { filename: r.string(), offset: r.int(), line: r.int(), column: r.int() }
}
