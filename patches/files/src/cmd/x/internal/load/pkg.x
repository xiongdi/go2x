// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package load loads packages.

module load

import bytes
import context
import encoding.json
import errors
import fmt
import x.build
import x.scanner
import x.token
import internal.godebug
import internal.platform
import io.fs
import os
import path as pathpkg
import path.filepath
import runtime
import runtime.debug
import slices
import sort
import strconv
import strings
import time
import unicode
import unicode.utf8
import cmd.internal.objabi
import cmd.x.internal.base
import cmd.x.internal.cfg
import cmd.x.internal.fips140
import cmd.x.internal.fsys
import cmd.x.internal.gover
import cmd.x.internal.imports
import cmd.x.internal.modfetch
import cmd.x.internal.modindex
import cmd.x.internal.modinfo
import cmd.x.internal.modload
import cmd.x.internal.search
import cmd.x.internal.str
import cmd.x.internal.trace
import cmd.x.internal.vcs
import cmd.internal.par
import cmd.internal.pathcache
import cmd.internal.pkgpattern
import "golang.org/x/mod/modfile"
import "golang.org/x/mod/module" as module_val
import unsafe as _

// A Package describes a single package found in a directory.
export struct Package {
    export package_public: PackagePublic,
    export internal: PackageInternal,
}

export struct PackagePublic {
    export dir: string `json:"Dir,omitempty"`,
    export import_path: string `json:"ImportPath,omitempty"`,
    export import_comment: string `json:"ImportComment,omitempty"`,
    export name: string `json:"Name,omitempty"`,
    export doc: string `json:"Doc,omitempty"`,
    export target: string `json:"Target,omitempty"`,
    export shlib: string `json:"Shlib,omitempty"`,
    export root: string `json:"Root,omitempty"`,
    export conflict_dir: string `json:"ConflictDir,omitempty"`,
    export for_test: string `json:"ForTest,omitempty"`,
    export export: string `json:"Export,omitempty"`,
    export build_id: string `json:"BuildID,omitempty"`,
    export module: &modinfo::ModulePublic `json:"Module,omitempty"`,
    export match: [string] `json:"Match,omitempty"`,
    export goroot: boolean `json:"Goroot,omitempty"`,
    export standard: boolean `json:"Standard,omitempty"`,
    export dep_only: boolean `json:"DepOnly,omitempty"`,
    export binary_only: boolean `json:"BinaryOnly,omitempty"`,
    export incomplete: boolean `json:"Incomplete,omitempty"`,
    export default_godebug: string `json:"DefaultGODEBUG,omitempty"`,
    export stale: boolean `json:"Stale,omitempty"`,
    export stale_reason: string `json:"StaleReason,omitempty"`,
    export go_files: [string] `json:"GoFiles,omitempty"`,
    export cx_files: [string] `json:"CgoFiles,omitempty"`,
    export compiled_go_files: [string] `json:"CompiledGoFiles,omitempty"`,
    export ignored_go_files: [string] `json:"IgnoredGoFiles,omitempty"`,
    export invalid_go_files: [string] `json:"InvalidGoFiles,omitempty"`,
    export ignored_other_files: [string] `json:"IgnoredOtherFiles,omitempty"`,
    export c_files: [string] `json:"CFiles,omitempty"`,
    export cxx_files: [string] `json:"CXXFiles,omitempty"`,
    export m_files: [string] `json:"MFiles,omitempty"`,
    export h_files: [string] `json:"HFiles,omitempty"`,
    export f_files: [string] `json:"FFiles,omitempty"`,
    export s_files: [string] `json:"SFiles,omitempty"`,
    export swig_files: [string] `json:"SwigFiles,omitempty"`,
    export swig_cxx_files: [string] `json:"SwigCXXFiles,omitempty"`,
    export syso_files: [string] `json:"SysoFiles,omitempty"`,
    export embed_patterns: [string] `json:"EmbedPatterns,omitempty"`,
    export embed_files: [string] `json:"EmbedFiles,omitempty"`,
    export cx_cflags: [string] `json:"CgoCFLAGS,omitempty"`,
    export cx_cppflags: [string] `json:"CgoCPPFLAGS,omitempty"`,
    export cx_cxxflags: [string] `json:"CgoCXXFLAGS,omitempty"`,
    export cx_fflags: [string] `json:"CgoFFLAGS,omitempty"`,
    export cx_ldflags: [string] `json:"CgoLDFLAGS,omitempty"`,
    export cx_pkg_config: [string] `json:"CgoPkgConfig,omitempty"`,
    export imports: [string] `json:"Imports,omitempty"`,
    export import_map: {string: string} `json:"ImportMap,omitempty"`,
    export deps: [string] `json:"Deps,omitempty"`,
    export error: &PackageError `json:"Error,omitempty"`,
    export deps_errors: [&PackageError] `json:"DepsErrors,omitempty"`,
    export test_go_files: [string] `json:"TestGoFiles,omitempty"`,
    export test_imports: [string] `json:"TestImports,omitempty"`,
    export test_embed_patterns: [string] `json:"TestEmbedPatterns,omitempty"`,
    export test_embed_files: [string] `json:"TestEmbedFiles,omitempty"`,
    export x_test_go_files: [string] `json:"XTestGoFiles,omitempty"`,
    export x_test_imports: [string] `json:"XTestImports,omitempty"`,
    export x_test_embed_patterns: [string] `json:"XTestEmbedPatterns,omitempty"`,
    export x_test_embed_files: [string] `json:"XTestEmbedFiles,omitempty"`,
}

// AllFiles returns the names of all the files considered for the package.
// This is used for sanity and security checks, so we include all files,
// even IgnoredGoFiles, because some subcommands consider them.
// The go/build package filtered others out (like foo_wrongGOARCH.s)
// and that's OK.
export function (p: &Package).all_files() -> [string] {
    let mutable files = str::string_list(p.package_public.go_files, p.package_public.cx_files, p.package_public.ignored_go_files, p.package_public.ignored_other_files, p.package_public.c_files, p.package_public.cxx_files, p.package_public.m_files, p.package_public.h_files, p.package_public.f_files, p.package_public.s_files, p.package_public.swig_files, p.package_public.swig_cxx_files, p.package_public.syso_files, p.package_public.test_go_files, p.package_public.x_test_go_files)
    let mutable have: {string: boolean} = nil
    for file in p.package_public.embed_files {
        if not strings::contains(file, "/") {
            if have == nil {
                have = {string: boolean}::new()
                for file_inner in files {
                    have[file_inner] = true
                }
            }
            if have[file] {
                continue
            }
        }
        files = files.appending(file)
    }
    return files
}

// Desc returns the package "description", for use in b.showOutput.
export function (p: &Package).desc() -> string {
    if p.package_public.for_test != "" {
        return p.package_public.import_path + " [" + p.package_public.for_test + ".test]"
    }
    if p.internal.for_main != "" {
        return p.package_public.import_path + " [" + p.internal.for_main + "]"
    }
    return p.package_public.import_path
}

// IsTestOnly reports whether p is a test-only package.
//
// A “test-only” package is one that:
//   - is a test-only variant of an ordinary package, or
//   - is a synthesized "main" package for a test binary, or
//   - contains only _test.go files.
export function (p: &Package).is_test_only() -> boolean {
    return (p.package_public.for_test != "") or (p.internal.testmain_go != nil) or (((p.package_public.test_go_files.length() + p.package_public.x_test_go_files.length()) > 0) and ((p.package_public.go_files.length() + p.package_public.cx_files.length()) == 0))
}

export struct PackageInternal {
    export build: &build::Package,
    export imports: [&Package],
    export compiled_imports: [string],
    export raw_imports: [string],
    export force_library: boolean,
    export cmdline_files: boolean,
    export cmdline_pkg: boolean,
    export cmdline_pkg_literal: boolean,
    export local: boolean,
    export local_prefix: string,
    export exe_name: string,
    export fuzz_instrument: boolean,
    export cover: CoverSetup,
    export omit_debug: boolean,
    export gobin_subdir: boolean,
    export internal_import_ok: boolean,
    export build_info: &debug::BuildInfo,
    export testmain_go: &[byte],
    export embed: {string: [string]},
    export orig_import_path: string,
    export pgo_profile: string,
    export for_main: string,
    export asmflags: [string],
    export gcflags: [string],
    export ldflags: [string],
    export gccgoflags: [string],
}

// A NoGoError indicates that no Go files for the package were applicable to the
// build for that package.
//
// That may be because there were no files whatsoever, or because all files were
// excluded, or because all non-excluded files were test sources.
export struct NoGoError {
    export package: &Package,
}

export function (e: &NoGoError).error() -> string {
    if e.package.package_public.ignored_go_files.length() > 0 {
        return "build constraints exclude all Go files in " + e.package.package_public.dir
    }
    if (e.package.package_public.test_go_files.length() + e.package.package_public.x_test_go_files.length()) > 0 {
        return "no non-test Go files in " + e.package.package_public.dir
    }
    return "no Go files in " + e.package.package_public.dir
}

// setLoadPackageDataError presents an error found when loading package data
// as a *PackageError. It has special cases for some common errors to improve
// messages shown to users and reduce redundancy.
//
// setLoadPackageDataError returns true if it's safe to load information about
// imported packages, for example, if there was a parse error loading imports
// in one file, but other files are okay.
function (p: &Package).set_load_package_data_error(mutable err: Error, path: string, stk: &ImportStack, import_pos: [token::Position]) {
    let (match_err, is_match_err) = try_as<&search::MatchError>(err)
    if is_match_err and (match_err.match.pattern() == path) {
        if match_err.match.is_literal() {
            err = match_err.err
        }
    }
    let (nogo_err, mutable ok) = errors::as_type<&build::NoGoError>(err)
    if ok {
        if (p.package_public.dir == "") and (nogo_err.dir != "") {
            p.package_public.dir = nogo_err.dir
        }
        err = &NoGoError { package: p }
    }
    let mutable pos: string = ""
    let mutable is_scan_err: boolean = false
    {
        let (scan_err, mutable ok_inner) = try_as<scanner::ErrorList>(err)
        if ok_inner and (scan_err.length() > 0) {
            is_scan_err = true
            let scan_pos = scan_err[0].pos
            scan_pos.filename = base::short_path(scan_pos.filename)
            pos = scan_pos.string()
            err = errors::new(scan_err[0].msg)
        }
    }
    if not is_match_err and ((nogo_err != nil) or is_scan_err) {
        stk.push(ImportInfo { pkg: path, pos: extract_first_import(import_pos) })
        defer stk.pop()
    }
    p.package_public.error = &PackageError { import_stack: stk.copy(), pos: pos, err: err }
    p.package_public.incomplete = true
    let (top, _tmp) = stk.top()
    ok = _tmp
    if ok and (path != top.pkg) {
        p.package_public.error.set_pos(import_pos)
    }
}

// Resolve returns the resolved version of imports,
// which should be p.TestImports or p.XTestImports, NOT p.Imports.
// The imports in p.TestImports and p.XTestImports are not recursively
// loaded during the initial load of p, so they list the imports found in
// the source file, but most processing should be over the vendor-resolved
// import paths. We do this resolution lazily both to avoid file system work
// and because the eventual real load of the test imports (during 'go test')
// can produce better error messages if it starts with the original paths.
// The initial load of p loads all the non-test imports and rewrites
// the vendored paths, so nothing should ever call p.vendored(p.Imports).
export function (p: &Package).resolve(s: &modload::Loader, imports_inner: [string]) -> [string] {
    if (imports_inner.length() > 0) and (p.package_public.imports.length() > 0) and (&imports_inner[0] == &p.package_public.imports[0]) {
        panic("internal error: p.Resolve(p.Imports) called")
    }
    let seen = {string: boolean}::new()
    let mutable all: [string] = nil
    for path in imports_inner {
        path = resolve_import_path(s, p, path)
        if not seen[path] {
            seen[path] = true
            all = all.appending(path)
        }
    }
    sort::strings(all)
    return all
}

// CoverSetup holds parameters related to coverage setup for a given package (covermode, etc).
export struct CoverSetup {
    export mode: string,
    export cfg: string,
    export gen_meta: boolean,
}

function (p: &Package).copy_build(opts: PackageOpts, pp: &build::Package) {
    p.internal.build = pp
    if (pp.pkg_target_root != "") and (cfg::build_pkgdir != "") {
        let old = pp.pkg_target_root
        pp.pkg_root = cfg::build_pkgdir
        pp.pkg_target_root = cfg::build_pkgdir
        if pp.pkg_obj != "" {
            pp.pkg_obj = filepath::join(cfg::build_pkgdir, strings::trim_prefix(pp.pkg_obj, old))
        }
    }
    p.package_public.dir = pp.dir
    p.package_public.import_path = pp.import_path
    p.package_public.import_comment = pp.import_comment
    p.package_public.name = pp.name
    p.package_public.doc = pp.doc
    p.package_public.root = pp.root
    p.package_public.conflict_dir = pp.conflict_dir
    p.package_public.binary_only = pp.binary_only
    p.package_public.goroot = pp.goroot or (fips140::snapshot() and str::has_file_path_prefix(p.package_public.dir, fips140::dir()))
    p.package_public.standard = p.package_public.goroot and (p.package_public.import_path != "") and search::is_standard_import_path(p.package_public.import_path)
    p.package_public.go_files = pp.go_files
    p.package_public.cx_files = pp.cx_files
    p.package_public.ignored_go_files = pp.ignored_go_files
    p.package_public.invalid_go_files = pp.invalid_go_files
    p.package_public.ignored_other_files = pp.ignored_other_files
    p.package_public.c_files = pp.c_files
    p.package_public.cxx_files = pp.cxx_files
    p.package_public.m_files = pp.m_files
    p.package_public.h_files = pp.h_files
    p.package_public.f_files = pp.f_files
    p.package_public.s_files = pp.s_files
    p.package_public.swig_files = pp.swig_files
    p.package_public.swig_cxx_files = pp.swig_cxx_files
    p.package_public.syso_files = pp.syso_files
    if cfg::build_m_san {
        p.package_public.syso_files = nil
    }
    p.package_public.cx_cflags = pp.cx_cflags
    p.package_public.cx_cppflags = pp.cx_cppflags
    p.package_public.cx_cxxflags = pp.cx_cxxflags
    p.package_public.cx_fflags = pp.cx_fflags
    p.package_public.cx_ldflags = pp.cx_ldflags
    p.package_public.cx_pkg_config = pp.cx_pkg_config
    p.package_public.imports = [string]::with_length(pp.imports.length())
    p.package_public.imports.copy_from(pp.imports)
    p.internal.raw_imports = pp.imports
    p.package_public.test_go_files = pp.test_go_files
    p.package_public.test_imports = pp.test_imports
    p.package_public.x_test_go_files = pp.x_test_go_files
    p.package_public.x_test_imports = pp.x_test_imports
    if opts.ignore_imports {
        p.package_public.imports = nil
        p.internal.raw_imports = nil
        p.package_public.test_imports = nil
        p.package_public.x_test_imports = nil
    }
    p.package_public.embed_patterns = pp.embed_patterns
    p.package_public.test_embed_patterns = pp.test_embed_patterns
    p.package_public.x_test_embed_patterns = pp.x_test_embed_patterns
    p.internal.orig_import_path = pp.import_path
}

// A PackageError describes an error loading information about a package.
export struct PackageError {
    export import_stack: ImportStack,
    export pos: string,
    export err: Error,
    export is_import_cycle: boolean,
    always_print_stack: boolean,
}

export function (p: &PackageError).error() -> string {
    if (p.pos != "") and ((p.import_stack.length() == 0) or not p.always_print_stack) {
        return p.pos + ": " + p.err.error()
    }
    if p.import_stack.length() == 0 {
        return p.err.error()
    }
    let mutable optpos: string = ""
    if p.pos != "" {
        optpos = "\n\t" + p.pos
    }
    let mutable imports_inner = p.import_stack.pkgs()
    if p.is_import_cycle {
        imports_inner = p.import_stack.pkgs_with_pos()
    }
    return "package " + strings::join(imports_inner, "\n\timports ") + optpos + ": " + p.err.error()
}

export function (p: &PackageError).unwrap() -> Error {
    return p.err
}

// PackageError implements MarshalJSON so that Err is marshaled as a string
// and non-essential fields are omitted.
export function (p: &PackageError).marshal_json() -> ([byte], Error) {
    let perr = struct { export import_stack: [string], export pos: string, export err: string } { import_stack: p.import_stack.pkgs(), pos: p.pos, err: p.err.error() }
    return json::marshal(perr)
}

function (p: &PackageError).set_pos(pos_list: [token::Position]) {
    if pos_list.length() == 0 {
        return
    }
    let pos = pos_list[0]
    pos.filename = base::short_path(pos.filename)
    p.pos = pos.string()
}

// ImportPathError is a type of error that prevents a package from being loaded
// for a given import path. When such a package is loaded, a *Package is
// returned with Err wrapping an ImportPathError: the error is attached to
// the imported package, not the importing package.
//
// The string returned by ImportPath must appear in the string returned by
// Error. Errors that wrap ImportPathError (such as PackageError) may omit
// the import path.
export interface ImportPathError extends Error {
    function import_path() -> string
}

let _: ImportPathError = (nil as (&ImportError))
let _: ImportPathError = (nil as (&MainPackageError))
let _: ImportPathError = (nil as (&modload::ImportMissingError))
let _: ImportPathError = (nil as (&modload::ImportMissingSumError))
let _: ImportPathError = (nil as (&modload::DirectImportFromImplicitDependencyError))

struct ImportError {
    import_path_field: string,
    err: Error,
}

//x:linkname import_errorf cmd/go/internal/load.ImportErrorf
export function import_errorf(path: string, format: string, args: [any]...) -> ImportPathError {
    let err = &ImportError { import_path_field: path, err: fmt::errorf(format, args...) }
    {
        let err_str = err.error()
        if not strings::contains(err_str, path) and not strings::contains(err_str, strconv::quote(path)) {
            panic(fmt::sprintf("path %q not in error %q", path, err_str))
        }
    }
    return err
}

export function (e: &ImportError).error() -> string {
    return e.err.error()
}

export function (e: &ImportError).unwrap() -> Error {
    return errors::unwrap(e.err)
}

export function (e: &ImportError).import_path() -> string {
    return e.import_path_field
}

export struct ImportInfo {
    export pkg: string,
    export pos: &token::Position,
}

// An ImportStack is a stack of import paths, possibly with the suffix " (test)" appended.
// The import path of a test package is the import path of the corresponding
// non-test package with the suffix "_test" added.
export newtype ImportStack = [ImportInfo]

//x:linkname new_import_info cmd/go/internal/load.NewImportInfo
export function new_import_info(pkg: string, pos: &token::Position) -> ImportInfo {
    return ImportInfo { pkg: pkg, pos: pos }
}

export function (s: &ImportStack).push(p: ImportInfo) {
    *s = (*s).appending(p)
}

export function (s: &ImportStack).pop() {
    *s = (*s)[0..<(*s).length() - 1]
}

export function (s: &ImportStack).copy() -> ImportStack {
    return slices::clone(*s)
}

export function (s: &ImportStack).pkgs() -> [string] {
    let mutable ss = [string]::with_capacity((*s).length())
    for v in *s {
        ss = ss.appending(v.pkg)
    }
    return ss
}

export function (s: &ImportStack).pkgs_with_pos() -> [string] {
    let mutable ss = [string]::with_capacity((*s).length())
    for v in *s {
        if v.pos != nil {
            ss = ss.appending(v.pkg + " from " + filepath::base(v.pos.filename))
        } else {
            ss = ss.appending(v.pkg)
        }
    }
    return ss
}

export function (s: &ImportStack).top() -> (ImportInfo, boolean) {
    if (*s).length() == 0 {
        return (ImportInfo {}, false)
    }
    return ((*s)[(*s).length() - 1], true)
}

// shorterThan reports whether sp is shorter than t.
// We use this to record the shortest import sequence
// that leads to a particular package.
function (sp: &ImportStack).shorter_than(t: [string]) -> boolean {
    let s = *sp
    if s.length() != t.length() {
        return s.length() < t.length()
    }
    for i in 0..<s.length() {
        let si_pkg = s[i].pkg
        if si_pkg != t[i] {
            return si_pkg < t[i]
        }
    }
    return false
}

//x:linkname package_cache cmd/go/internal/load.packageCache
// packageCache is a lookup cache for LoadImport,
// so that if we look up a package multiple times
// we return the same pointer each time.
//
// TODO: associate the packageCache with the module loader state, so that
// different module loaders use different caches.
let mutable package_cache = {string: &Package}::new()

//x:linkname clear_package_cache cmd/go/internal/load.ClearPackageCache
// ClearPackageCache clears the package cache.
// It cannot be used concurrently with calls to LoadImport or other functions
// that use packageCache without synchronization.
export function clear_package_cache() {
    clear(package_cache)
}

//x:linkname dir_to_import_path cmd/go/internal/load.dirToImportPath
// dirToImportPath returns the pseudo-import path we use for a package
// outside the Go path. It begins with _/ and then contains the full path
// to the directory. If the package lives in c:\home\gopher\my\pkg then
// the pseudo-import path is _/c_/home/gopher/my/pkg.
// Using a pseudo-import path like this makes the ./ imports no longer
// a special case, so that all the code to deal with ordinary imports works
// automatically.
function dir_to_import_path(dir: string) -> string {
    return pathpkg::join("_", strings::map(make_import_valid, filepath::to_slash(dir)))
}

//x:linkname make_import_valid cmd/go/internal/load.makeImportValid
function make_import_valid(r: character) -> character {
    const ILLEGAL_CHARS = "!\"#$%&'()*,:;<=>?[\\]^{|}" + "`\uFFFD"
    if not unicode::is_graphic(r) or unicode::is_space(r) or strings::contains_rune(ILLEGAL_CHARS, r) {
        return '_'
    }
    return r
}

// Mode flags for loadImport and download (in get.go).
// ResolveImport means that loadImport should do import path expansion.
// That is, ResolveImport means that the import path came from
// a source file and has not been expanded yet to account for
// vendoring or possible module adjustment.
// Every import path should be loaded initially with ResolveImport,
// and then the expanded version (for example with the /vendor/ in it)
// gets recorded as the canonical import path. At that point, future loads
// of that package must not pass ResolveImport, because
// disallowVendor will reject direct use of paths containing /vendor/.
export const RESOLVE_IMPORT = 1 << 0
// ResolveModule is for download (part of "go get") and indicates
// that the module adjustment should be done, but not vendor adjustment.
export const RESOLVE_MODULE = 1 << 1
// GetTestDeps is for download (part of "go get") and indicates
// that test dependencies should be fetched too.
export const GET_TEST_DEPS = 1 << 2
// cmdlinePkg is for a package mentioned on the command line.
const CMDLINE_PKG = 1 << 3
// cmdlinePkgLiteral is for a package mentioned on the command line
// without using any wildcards or meta-patterns.
const CMDLINE_PKG_LITERAL = 1 << 4
// allow simd/internal/bridge
const ALLOW_SIMD_INTERNAL_BRIDGE = 1 << 5

//x:linkname load_package cmd/go/internal/load.LoadPackage
// LoadPackage does Load import, but without a parent package load context
export function load_package(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, path: string, src_dir: string, stk: &ImportStack, import_pos: [token::Position], mode: integer) -> &Package {
    let (p, err) = load_import(ld, ctx, opts, nil, path, src_dir, nil, stk, import_pos, mode)
    if err != nil {
        base::fatalf("internal error: loadImport of %q with nil parent returned an error", path)
    }
    return p
}

//x:linkname load_import cmd/go/internal/load.loadImport
// loadImport scans the directory named by path, which must be an import path,
// but possibly a local import path (an absolute file system path or one beginning
// with ./ or ../). A local relative path is interpreted relative to srcDir.
// It returns a *Package describing the package found in that directory.
// loadImport does not set tool flags and should only be used by
// this package, as part of a bigger load operation.
// The returned PackageError, if any, describes why parent is not allowed
// to import the named package, with the error referring to importPos.
// The PackageError can only be non-nil when parent is not nil.
function load_import(ld: &modload::Loader, mutable ctx: context::Context, opts: PackageOpts, pre: &Preload, path: string, src_dir: string, parent: &Package, stk: &ImportStack, import_pos: [token::Position], mode: integer) -> (&Package, &PackageError) {
    let (_tmp, span) = trace::start_span(ctx, "modload.loadImport " + path)
    ctx = _tmp
    defer span.done()
    if path == "" {
        panic("LoadImport called with empty package path")
    }
    let mutable parent_path: string = ""
    let mutable parent_root: string = ""
    let mutable parent_is_std = false
    if parent != nil {
        parent_path = parent.package_public.import_path
        parent_root = parent.package_public.root
        parent_is_std = parent.package_public.standard
    }
    let (bp, loaded, mutable err) = load_package_data(ld, ctx, path, parent_path, src_dir, parent_root, parent_is_std, mode)
    if loaded and (pre != nil) and not opts.ignore_imports {
        pre.preload_imports(ld, ctx, opts, bp.imports, bp)
    }
    if bp == nil {
        let mutable p = &Package { package_public: PackagePublic { import_path: path, incomplete: true } }
        {
            let (import_err, ok) = try_as<ImportPathError>(err)
            if not ok or (import_err.import_path() != path) {
                stk.push(ImportInfo { pkg: path, pos: extract_first_import(import_pos) })
                defer stk.pop()
            }
        }
        p.set_load_package_data_error(err, path, stk, nil)
        set_tool_flags(ld, p)
        return (p, nil)
    }
    let set_cmdline = function(p_inner: &Package) {
        if (mode & CMDLINE_PKG) != 0 {
            p_inner.internal.cmdline_pkg = true
        }
        if (mode & CMDLINE_PKG_LITERAL) != 0 {
            p_inner.internal.cmdline_pkg_literal = true
        }
    }
    let import_path = bp.import_path
    let mutable p_inner_2 = package_cache[import_path]
    if p_inner_2 != nil {
        stk.push(ImportInfo { pkg: path, pos: extract_first_import(import_pos) })
        p_inner_2 = reuse_package(p_inner_2, stk)
        stk.pop()
        set_cmdline(p_inner_2)
    } else {
        p_inner_2 = &Package {}
        p_inner_2.internal.local = build::is_local_import(path)
        p_inner_2.package_public.import_path = import_path
        package_cache[import_path] = p_inner_2
        set_cmdline(p_inner_2)
        set_tool_flags(ld, p_inner_2)
        p_inner_2.load(ld, ctx, opts, path, stk, import_pos, bp, err)
        if not cfg::modules_enabled and (path != clean_import(path)) {
            p_inner_2.package_public.error = &PackageError { import_stack: stk.copy(), err: import_errorf(path, "non-canonical import path %q: should be %q", path, pathpkg::clean(path)) }
            p_inner_2.package_public.incomplete = true
            p_inner_2.package_public.error.set_pos(import_pos)
        }
    }
    if ((mode & ALLOW_SIMD_INTERNAL_BRIDGE) == 0) or (path != SIMD_BRIDGE_PKG) {
        {
            let perr = disallow_internal(ld, ctx, src_dir, parent, parent_path, p_inner_2, stk)
            if perr != nil {
                perr.set_pos(import_pos)
                return (p_inner_2, perr)
            }
        }
    }
    if (mode & RESOLVE_IMPORT) != 0 {
        {
            let perr_inner = disallow_vendor(src_dir, path, parent_path, p_inner_2, stk)
            if perr_inner != nil {
                perr_inner.set_pos(import_pos)
                return (p_inner_2, perr_inner)
            }
        }
    }
    if (p_inner_2.package_public.name == "main") and (parent != nil) and (parent.package_public.dir != p_inner_2.package_public.dir) {
        let perr_inner_2 = &PackageError { import_stack: stk.copy(), err: import_errorf(path, "import %q is a program, not an importable package", path) }
        perr_inner_2.set_pos(import_pos)
        return (p_inner_2, perr_inner_2)
    }
    if p_inner_2.internal.local and (parent != nil) and not parent.internal.local {
        let mutable err_inner: Error = nil
        if path == "." {
            err_inner = import_errorf(path, "%s: cannot import current directory", path)
        } else {
            err_inner = import_errorf(path, "local import %q in non-local package", path)
        }
        let perr_inner_3 = &PackageError { import_stack: stk.copy(), err: err_inner }
        perr_inner_3.set_pos(import_pos)
        return (p_inner_2, perr_inner_3)
    }
    return (p_inner_2, nil)
}

//x:linkname extract_first_import cmd/go/internal/load.extractFirstImport
function extract_first_import(import_pos: [token::Position]) -> &token::Position {
    if import_pos.length() == 0 {
        return nil
    }
    return &import_pos[0]
}

//x:linkname load_package_data cmd/go/internal/load.loadPackageData
// loadPackageData loads information needed to construct a *Package. The result
// is cached, and later calls to loadPackageData for the same package will return
// the same data.
//
// loadPackageData returns a non-nil package even if err is non-nil unless
// the package path is malformed (for example, the path contains "mod/" or "@").
//
// loadPackageData returns a boolean, loaded, which is true if this is the
// first time the package was loaded. Callers may preload imports in this case.
function load_package_data(ld: &modload::Loader, mutable ctx: context::Context, path: string, parent_path: string, parent_dir: string, parent_root: string, parent_is_std: boolean, mode: integer) -> (&build::Package, boolean, Error) {
    let mutable bp: &build::Package = nil
    _ = bp
    let mutable loaded: boolean = false
    _ = loaded
    let mutable err: Error = nil
    _ = err
    function() {
        let (_tmp, span) = trace::start_span(ctx, "load.loadPackageData " + path)
        ctx = _tmp
        defer span.done()
        if path == "" {
            panic("loadPackageData called with empty package path")
        }
        if strings::has_prefix(path, "mod/") {
            (bp, loaded, err) = (nil, false, fmt::errorf("disallowed import path %q", path))
            return
        }
        if strings::contains(path, "@") {
            (bp, loaded, err) = (nil, false, errors::new("can only use path@version syntax with 'go get' and 'go install' in module-aware mode"))
            return
        }
        let import_key = ImportSpec { path: path, parent_path: parent_path, parent_dir: parent_dir, parent_root: parent_root, parent_is_std: parent_is_std, mode: mode }
        let r_inner = resolved_import_cache.do(import_key, function() -> ResolvedImport {
            let r: ResolvedImport = ResolvedImport {}
            {
                let (new_path, dir, ok) = fips140::resolve_import(path)
                if ok {
                    r.path = new_path
                    r.dir = dir
                } else if cfg::modules_enabled {
                    (r.dir, r.path, r.err) = modload::lookup(ld, parent_path, parent_is_std, path)
                } else if build::is_local_import(path) {
                    r.dir = filepath::join(parent_dir, path)
                    r.path = dir_to_import_path(r.dir)
                } else if (mode & RESOLVE_IMPORT) != 0 {
                    r.path = resolve_import_path_inner(ld, path, parent_path, parent_dir, parent_root, parent_is_std)
                } else if (mode & RESOLVE_MODULE) != 0 {
                    r.path = module_import_path(path, parent_path, parent_dir, parent_root)
                }
            }
            if r.path == "" {
                r.path = path
            }
            return r
        })
        let (p, _tmp_inner) = package_data_cache.do(r_inner.path, function() -> (&build::Package, Error) {
            loaded = true
            let data: struct { p: &build::Package, err: Error } = struct { p: &build::Package, err: Error } {}
            if r_inner.dir != "" {
                let mutable build_mode: build::ImportMode = 0
                let build_context = cfg::build_context
                if not cfg::modules_enabled {
                    build_mode = build::IMPORT_COMMENT
                } else {
                    build_context.gopath_field = ""
                }
                let mutable modroot = modload::package_mod_root(ld, ctx, r_inner.path)
                if (modroot == "") and str::has_file_path_prefix(r_inner.dir, cfg::goroo_tsrc) {
                    modroot = cfg::goroo_tsrc
                    let goroot_src_cmd = filepath::join(cfg::goroo_tsrc, "cmd")
                    if str::has_file_path_prefix(r_inner.dir, goroot_src_cmd) {
                        modroot = goroot_src_cmd
                    }
                }
                if modroot != "" {
                    {
                        let (rp, err_inner) = modindex::get_package(modroot, r_inner.dir)
                        if err_inner == nil {
                            (data.p, data.err) = rp.import(cfg::build_context, build_mode)
                            jump happy
                        } else if not errors::is_(err_inner, modindex::err_not_indexed) {
                            base::fatal(err_inner)
                        }
                    }
                }
                (data.p, data.err) = build_context.import_dir(r_inner.dir, build_mode)
                label happy:
                if cfg::modules_enabled {
                    {
                        let info = modload::package_module_info(ld, ctx, path)
                        if info != nil {
                            data.p.root = info.dir
                        }
                    }
                }
                if r_inner.err != nil {
                    if data.err != nil {
                    } else if errors::is_(r_inner.err, imports::err_no_go) {
                    } else {
                        data.err = r_inner.err
                    }
                }
            } else if r_inner.err != nil {
                data.p = &build::Package {}
                data.err = r_inner.err
            } else if cfg::modules_enabled and (path != "unsafe") {
                data.p = &build::Package {}
                data.err = fmt::errorf("unknown import path %q: internal error: module loader did not resolve import", r_inner.path)
            } else {
                let mutable build_mode_inner = build::IMPORT_COMMENT
                if ((mode & RESOLVE_IMPORT) == 0) or (r_inner.path != path) {
                    build_mode_inner |= build::IGNORE_VENDOR
                }
                (data.p, data.err) = cfg::build_context.import(r_inner.path, parent_dir, build_mode_inner)
            }
            data.p.import_path = r_inner.path
            if not data.p.goroot {
                if cfg::gobin != "" {
                    data.p.bin_dir = cfg::gobin
                } else if cfg::modules_enabled {
                    data.p.bin_dir = modload::bin_dir(ld)
                }
            }
            if not cfg::modules_enabled and (data.err == nil) and (data.p.import_comment != "") and (data.p.import_comment != path) and not strings::contains(path, "/vendor/") and not strings::has_prefix(path, "vendor/") {
                data.err = fmt::errorf("code in directory %s expects import %q", data.p.dir, data.p.import_comment)
            }
            return (data.p, data.err)
        })
        err = _tmp_inner
        (bp, loaded, err) = (p, loaded, err)
        return
    }()
    return (bp, loaded, err)
}

// importSpec describes an import declaration in source code. It is used as a
// cache key for resolvedImportCache.
struct ImportSpec {
    path: string,
    parent_path: string,
    parent_dir: string,
    parent_root: string,
    parent_is_std: boolean,
    mode: integer,
}

// resolvedImport holds a canonical identifier for a package. It may also contain
// a path to the package's directory and an error if one occurred. resolvedImport
// is the value type in resolvedImportCache.
struct ResolvedImport {
    path: string,
    dir: string,
    err: Error,
}

//x:linkname resolved_import_cache cmd/go/internal/load.resolvedImportCache
// resolvedImportCache maps import strings to canonical package names.
let mutable resolved_import_cache: par::Cache<ImportSpec, ResolvedImport>

//x:linkname package_data_cache cmd/go/internal/load.packageDataCache
// packageDataCache maps canonical package names (string) to package metadata.
let mutable package_data_cache: par::ErrCache<string, &build::Package>

//x:linkname preload_worker_count cmd/go/internal/load.preloadWorkerCount
// preloadWorkerCount is the number of concurrent goroutines that can load
// packages. Experimentally, there are diminishing returns with more than
// 4 workers. This was measured on the following machines.
//
// * MacBookPro with a 4-core Intel Core i7 CPU
// * Linux workstation with 6-core Intel Xeon CPU
// * Linux workstation with 24-core Intel Xeon CPU
//
// It is very likely (though not confirmed) that this workload is limited
// by memory bandwidth. We don't have a good way to determine the number of
// workers that would saturate the bus though, so runtime.GOMAXPROCS
// seems like a reasonable default.
let preload_worker_count = runtime::gomaxprocs(0)

// preload holds state for managing concurrent preloading of package data.
//
// A preload should be created with newPreload before loading a large
// package graph. flush must be called when package loading is complete
// to ensure preload goroutines are no longer active. This is necessary
// because of global mutable state that cannot safely be read and written
// concurrently. In particular, packageDataCache may be cleared by "go get"
// in GOPATH mode, and modload.loaded (accessed via modload.Lookup) may be
// modified by modload.LoadPackages.
struct Preload {
    cancel: Channel<struct {}>,
    sema: Channel<struct {}>,
}

//x:linkname new_preload cmd/go/internal/load.newPreload
// newPreload creates a new preloader. flush must be called later to avoid
// accessing global state while it is being modified.
function new_preload() -> &Preload {
    let pre = &Preload { cancel: Channel<struct {}>::new(), sema: Channel<struct {}>::new(preload_worker_count) }
    return pre
}

// preloadMatches loads data for package paths matched by patterns.
// When preloadMatches returns, some packages may not be loaded yet, but
// loadPackageData and loadImport are always safe to call.
function (pre: &Preload).preload_matches(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, matches: [&search::Match]) {
    for m in matches {
        for pkg in m.pkgs {
            wait race {
                pre.cancel.receive() => {
                    return
                }
                pre.sema.send(struct {} {}) => {
                    concurrently { function(pkg_inner: string) {
                            let mode = 0
                            let (bp, loaded, err) = load_package_data(ld, ctx, pkg_inner, "", base::cwd(), "", false, mode)
                            pre.sema.receive()
                            if (bp != nil) and loaded and (err == nil) and not opts.ignore_imports {
                                pre.preload_imports(ld, ctx, opts, bp.imports, bp)
                            }
                        }(pkg) }
                }
            }
        }
    }
}

// preloadImports queues a list of imports for preloading.
// When preloadImports returns, some packages may not be loaded yet,
// but loadPackageData and loadImport are always safe to call.
function (pre: &Preload).preload_imports(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, imports_inner: [string], parent: &build::Package) {
    let parent_is_std = parent.goroot and (parent.import_path != "") and search::is_standard_import_path(parent.import_path)
    for path in imports_inner {
        if (path == "C") or (path == "unsafe") {
            continue
        }
        wait race {
            pre.cancel.receive() => {
                return
            }
            pre.sema.send(struct {} {}) => {
                concurrently { function(path_inner: string) {
                        let (bp, loaded, err) = load_package_data(ld, ctx, path_inner, parent.import_path, parent.dir, parent.root, parent_is_std, RESOLVE_IMPORT)
                        pre.sema.receive()
                        if (bp != nil) and loaded and (err == nil) and not opts.ignore_imports {
                            pre.preload_imports(ld, ctx, opts, bp.imports, bp)
                        }
                    }(path) }
            }
        }
    }
}

// flush stops pending preload operations. flush blocks until preload calls to
// loadPackageData have completed. The preloader will not make any new calls
// to loadPackageData.
function (pre: &Preload).flush() {
    {
        let v = recover()
        if v != nil {
            panic(v)
        }
    }
    close(pre.cancel)
    {
        let mutable i = 0
        while i < preload_worker_count {
            pre.sema.send(struct {} {})
            i += 1
        }
    }
}

//x:linkname clean_import cmd/go/internal/load.cleanImport
function clean_import(mutable path: string) -> string {
    let orig = path
    path = pathpkg::clean(path)
    if strings::has_prefix(orig, "./") and (path != "..") and not strings::has_prefix(path, "../") {
        path = "./" + path
    }
    return path
}

//x:linkname is_dir_cache cmd/go/internal/load.isDirCache
let mutable is_dir_cache: par::Cache<string, boolean>

//x:linkname is_dir cmd/go/internal/load.isDir
function is_dir(path: string) -> boolean {
    return is_dir_cache.do(path, function() -> boolean {
        let (fi, err) = fsys::stat(path)
        return (err == nil) and fi.is_dir()
    })
}

//x:linkname resolve_import_path cmd/go/internal/load.ResolveImportPath
// ResolveImportPath returns the true meaning of path when it appears in parent.
// There are two different resolutions applied.
// First, there is Go 1.5 vendoring (golang.org/s/go15vendor).
// If vendor expansion doesn't trigger, then the path is also subject to
// Go 1.11 module legacy conversion (golang.org/issue/25069).
export function resolve_import_path(s: &modload::Loader, parent: &Package, path: string) -> string {
    let mutable parent_path: string = ""
    let mutable parent_dir: string = ""
    let mutable parent_root: string = ""
    let mutable parent_is_std = false
    if parent != nil {
        parent_path = parent.package_public.import_path
        parent_dir = parent.package_public.dir
        parent_root = parent.package_public.root
        parent_is_std = parent.package_public.standard
    }
    return resolve_import_path_inner(s, path, parent_path, parent_dir, parent_root, parent_is_std)
}

//x:linkname resolve_import_path_inner cmd/go/internal/load.resolveImportPath
function resolve_import_path_inner(s: &modload::Loader, path: string, parent_path: string, parent_dir: string, parent_root: string, parent_is_std: boolean) -> string {
    let mutable found: string = ""
    if cfg::modules_enabled {
        {
            let (_, p, e) = modload::lookup(s, parent_path, parent_is_std, path)
            if e == nil {
                return p
            }
        }
        return path
    }
    found = vendored_import_path(path, parent_path, parent_dir, parent_root)
    if found != path {
        return found
    }
    return module_import_path(path, parent_path, parent_dir, parent_root)
}

//x:linkname dir_and_root cmd/go/internal/load.dirAndRoot
// dirAndRoot returns the source directory and workspace root
// for the package p, guaranteeing that root is a path prefix of dir.
function dir_and_root(path: string, mutable dir: string, mutable root: string) -> (string, string) {
    let (orig_dir, orig_root) = (dir, root)
    dir = filepath::clean(dir)
    root = filepath::join(root, "src")
    if not str::has_file_path_prefix(dir, root) or ((path != "command-line-arguments") and (filepath::join(root, path) != dir)) {
        dir = expand_path(dir)
        root = expand_path(root)
    }
    if not str::has_file_path_prefix(dir, root) or (dir.length() <= root.length()) or (dir[root.length()] != filepath::SEPARATOR) or ((path != "command-line-arguments") and not build::is_local_import(path) and (filepath::join(root, path) != dir)) {
        debug::print_stack()
        base::fatalf("unexpected directory layout:\n" + "	import path: %s\n" + "	root: %s\n" + "	dir: %s\n" + "	expand root: %s\n" + "	expand dir: %s\n" + "	separator: %s", path, filepath::join(orig_root, "src"), filepath::clean(orig_dir), orig_root, orig_dir, (filepath::SEPARATOR as string))
    }
    return (dir, root)
}

//x:linkname vendored_import_path cmd/go/internal/load.vendoredImportPath
// vendoredImportPath returns the vendor-expansion of path when it appears in parent.
// If parent is x/y/z, then path might expand to x/y/z/vendor/path, x/y/vendor/path,
// x/vendor/path, vendor/path, or else stay path if none of those exist.
// vendoredImportPath returns the expanded path or, if no expansion is found, the original.
function vendored_import_path(path: string, parent_path: string, parent_dir: string, parent_root: string) -> string {
    if parent_root == "" {
        return path
    }
    let (dir, root) = dir_and_root(parent_path, parent_dir, parent_root)
    let vpath = "vendor/" + path
    {
        let mutable i = dir.length()
        while i >= root.length() {
            if (i < dir.length()) and (dir[i] != filepath::SEPARATOR) {
                i -= 1
                continue
            }
            if not is_dir(filepath::join(dir[..<i], "vendor")) {
                i -= 1
                continue
            }
            let targ = filepath::join(dir[..<i], vpath)
            if is_dir(targ) and has_go_files(targ) {
                let mutable import_path = parent_path
                if import_path == "command-line-arguments" {
                    import_path = dir[root.length() + 1..]
                }
                let chopped = dir.length() - i
                if chopped == (import_path.length() + 1) {
                    return vpath
                }
                return import_path[..<import_path.length() - chopped] + "/" + vpath
            }
            i -= 1
        }
    }
    return path
}

//x:linkname module_prefix cmd/go/internal/load.modulePrefix
let module_prefix = ("\nmodule " as [byte])
//x:linkname go_mod_path_cache cmd/go/internal/load.goModPathCache
let mutable go_mod_path_cache: par::Cache<string, string>

//x:linkname go_mod_path cmd/go/internal/load.goModPath
// goModPath returns the module path in the go.mod in dir, if any.
function go_mod_path(dir: string) -> string {
    let mutable path: string = ""
    return go_mod_path_cache.do(dir, function() -> string {
        let (mutable data, mutable err) = os::read_file(filepath::join(dir, "x.mod"))
        if err != nil {
            (data, err) = os::read_file(filepath::join(dir, "go.mod"))
        }
        if err != nil {
            return ""
        }
        let mutable i: integer = 0
        if bytes::has_prefix(data, module_prefix[1..]) {
            i = 0
        } else {
            i = bytes::index(data, module_prefix)
            if i < 0 {
                return ""
            }
            i += 1
        }
        let mutable line = data[i..]
        {
            let j = bytes::index_byte(line, '\n')
            if j >= 0 {
                line = line[..<j]
            }
        }
        if line[line.length() - 1] == '\r' {
            line = line[..<line.length() - 1]
        }
        line = line["module ".length()..]
        path = strings::trim_space((line as string))
        if (path != "") and (path[0] == '"') {
            let (s, err_inner) = strconv::unquote(path)
            if err_inner != nil {
                return ""
            }
            path = s
        }
        return path
    })
}

//x:linkname find_version_element cmd/go/internal/load.findVersionElement
// findVersionElement returns the slice indices of the final version element /vN in path.
// If there is no such element, it returns -1, -1.
function find_version_element(path: string) -> (integer, integer) {
    let mutable i: integer = 0
    let mutable j: integer = 0
    j = path.length()
    {
        i = path.length() - 1
        while i >= 0 {
            if path[i] == '/' {
                if is_version_element(path[i + 1..<j]) {
                    return (i, j)
                }
                j = i
            }
            i -= 1
        }
    }
    return (-1, -1)
}

//x:linkname is_version_element cmd/go/internal/load.isVersionElement
// isVersionElement reports whether s is a well-formed path version element:
// v2, v3, v10, etc, but not v0, v05, v1.
function is_version_element(s: string) -> boolean {
    if (s.length() < 2) or (s[0] != 'v') or (s[1] == '0') or ((s[1] == '1') and (s.length() == 2)) {
        return false
    }
    {
        let mutable i = 1
        while i < s.length() {
            if (s[i] < '0') or ('9' < s[i]) {
                return false
            }
            i += 1
        }
    }
    return true
}

//x:linkname module_import_path cmd/go/internal/load.moduleImportPath
// moduleImportPath translates import paths found in go modules
// back down to paths that can be resolved in ordinary builds.
//
// Define “new” code as code with a go.mod file in the same directory
// or a parent directory. If an import in new code says x/y/v2/z but
// x/y/v2/z does not exist and x/y/go.mod says “module x/y/v2”,
// then go build will read the import as x/y/z instead.
// See golang.org/issue/25069.
function module_import_path(path: string, parent_path: string, parent_dir: string, parent_root: string) -> string {
    if parent_root == "" {
        return path
    }
    {
        let (mutable i, _) = find_version_element(path)
        if i < 0 {
            return path
        }
    }
    let (dir, root) = dir_and_root(parent_path, parent_dir, parent_root)
    {
        let mutable i_inner = dir.length()
        while i_inner >= root.length() {
            if (i_inner < dir.length()) and (dir[i_inner] != filepath::SEPARATOR) {
                i_inner -= 1
                continue
            }
            if go_mod_path(dir[..<i_inner]) != "" {
                jump have_go_mod
            }
            i_inner -= 1
        }
    }
    return path
    label have_go_mod:
    {
        let (bp, _) = cfg::build_context.import(path, "", build::IGNORE_VENDOR)
        if bp.dir != "" {
            return path
        }
    }
    let mutable limit = path.length()
    while limit > 0 {
        let (mutable i_inner_2, j) = find_version_element(path[..<limit])
        if i_inner_2 < 0 {
            return path
        }
        {
            let (bp_inner, _) = cfg::build_context.import(path[..<i_inner_2], "", build::IGNORE_VENDOR)
            if bp_inner.dir != "" {
                {
                    let mpath = go_mod_path(bp_inner.dir)
                    if mpath != "" {
                        if mpath == path[..<j] {
                            return path[..<i_inner_2] + path[j..]
                        }
                        return path
                    }
                }
            }
        }
        limit = i_inner_2
    }
    return path
}

//x:linkname has_go_files cmd/go/internal/load.hasGoFiles
// hasGoFiles reports whether dir contains any files with names ending in .go.
// For a vendor check we must exclude directories that contain no .go files.
// Otherwise it is not possible to vendor just a/b/c and still import the
// non-vendored a/b. See golang.org/issue/13832.
function has_go_files(dir: string) -> boolean {
    let (files, _) = os::read_dir(dir)
    for f in files {
        if not f.is_dir() and (strings::has_suffix(f.name(), ".go") or strings::has_suffix(f.name(), ".x")) {
            return true
        }
    }
    return false
}

//x:linkname reuse_package cmd/go/internal/load.reusePackage
// reusePackage reuses package p to satisfy the import at the top
// of the import stack stk. If this use causes an import loop,
// reusePackage updates p's error information to record the loop.
function reuse_package(p: &Package, stk: &ImportStack) -> &Package {
    if p.internal.imports == nil {
        if p.package_public.error == nil {
            p.package_public.error = &PackageError { import_stack: stk.copy(), err: errors::new("import cycle not allowed"), is_import_cycle: true }
        } else if not p.package_public.error.is_import_cycle {
            p.package_public.error.is_import_cycle = true
        }
        p.package_public.incomplete = true
    }
    if (p.package_public.error != nil) and (p.package_public.error.import_stack != nil) and not p.package_public.error.is_import_cycle and stk.shorter_than(p.package_public.error.import_stack.pkgs()) {
        p.package_public.error.import_stack = stk.copy()
    }
    return p
}

//x:linkname disallow_internal cmd/go/internal/load.disallowInternal
// disallowInternal checks that srcDir (containing package importerPath, if non-empty)
// is allowed to import p.
// If the import is allowed, disallowInternal returns the original package p.
// If not, it returns a new package containing just an appropriate error.
function disallow_internal(ld: &modload::Loader, ctx: context::Context, mutable src_dir: string, importer: &Package, mutable importer_path: string, p: &Package, stk: &ImportStack) -> &PackageError {
    if p.package_public.error != nil {
        return nil
    }
    if str::has_path_prefix(p.package_public.import_path, "testing/internal") and (importer_path == "testmain") {
        return nil
    }
    if (cfg::build_context.compiler == "gccgo") and p.package_public.standard {
        return nil
    }
    if p.package_public.standard and strings::has_prefix(importer_path, "bootstrap/") {
        return nil
    }
    if importer_path == "" {
        return nil
    }
    let (mutable i, ok) = find_internal(p.package_public.import_path)
    if not ok {
        return nil
    }
    if i > 0 {
        i -= 1
    }
    if str::has_path_prefix(importer_path, "crypto") and str::has_path_prefix(p.package_public.import_path, "crypto/internal/fips140") {
        return nil
    }
    if str::has_path_prefix(importer_path, "crypto/internal/fips140") {
        if str::has_path_prefix(p.package_public.import_path, "crypto/internal") {
            return nil
        }
        jump error
    }
    if p.package_public.module == nil {
        let mutable parent = p.package_public.dir[..<(i + p.package_public.dir.length()) - p.package_public.import_path.length()]
        if str::has_file_path_prefix(filepath::clean(src_dir), filepath::clean(parent)) {
            return nil
        }
        src_dir = expand_path(src_dir)
        parent = expand_path(parent)
        if str::has_file_path_prefix(filepath::clean(src_dir), filepath::clean(parent)) {
            return nil
        }
    } else {
        if importer.internal.cmdline_files {
            (importer_path, _) = ld.main_modules.dir_import_path(ld, ctx, importer.package_public.dir)
        }
        let parent_of_internal = p.package_public.import_path[..<i]
        if str::has_path_prefix(importer_path, parent_of_internal) {
            return nil
        }
    }
    label error:
    let perr = &PackageError { always_print_stack: true, import_stack: stk.copy(), err: import_errorf(p.package_public.import_path, "use of internal package %s not allowed", p.package_public.import_path) }
    return perr
}

//x:linkname find_internal cmd/go/internal/load.findInternal
// findInternal looks for the final "internal" path element in the given import path.
// If there isn't one, findInternal returns ok=false.
// Otherwise, findInternal returns ok=true and the index of the "internal".
function find_internal(path: string) -> (integer, boolean) {
    when {
        strings::has_suffix(path, "/internal") => {
            return (path.length() - "internal".length(), true)
        }
        strings::contains(path, "/internal/") => {
            return (strings::last_index(path, "/internal/") + 1, true)
        }
        (path == "internal"), strings::has_prefix(path, "internal/") => {
            return (0, true)
        }
    }
    return (0, false)
}

//x:linkname disallow_vendor cmd/go/internal/load.disallowVendor
// disallowVendor checks that srcDir is allowed to import p as path.
// If the import is allowed, disallowVendor returns the original package p.
// If not, it returns a PackageError.
function disallow_vendor(src_dir: string, path: string, importer_path: string, p: &Package, stk: &ImportStack) -> &PackageError {
    if importer_path == "" {
        return nil
    }
    {
        let perr = disallow_vendor_visibility(src_dir, p, importer_path, stk)
        if perr != nil {
            return perr
        }
    }
    {
        let (i, ok) = find_vendor(path)
        if ok {
            let perr_inner = &PackageError { import_stack: stk.copy(), err: import_errorf(path, "%s must be imported as %s", path, path[i + "vendor/".length()..]) }
            return perr_inner
        }
    }
    return nil
}

//x:linkname disallow_vendor_visibility cmd/go/internal/load.disallowVendorVisibility
// disallowVendorVisibility checks that srcDir is allowed to import p.
// The rules are the same as for /internal/ except that a path ending in /vendor
// is not subject to the rules, only subdirectories of vendor.
// This allows people to have packages and commands named vendor,
// for maximal compatibility with existing source trees.
function disallow_vendor_visibility(mutable src_dir: string, p: &Package, importer_path: string, stk: &ImportStack) -> &PackageError {
    if importer_path == "" {
        return nil
    }
    let (mutable i, ok) = find_vendor(p.package_public.import_path)
    if not ok {
        return nil
    }
    if i > 0 {
        i -= 1
    }
    let truncate_to = (i + p.package_public.dir.length()) - p.package_public.import_path.length()
    if (truncate_to < 0) or (p.package_public.dir.length() < truncate_to) {
        return nil
    }
    let mutable parent = p.package_public.dir[..<truncate_to]
    if str::has_file_path_prefix(filepath::clean(src_dir), filepath::clean(parent)) {
        return nil
    }
    src_dir = expand_path(src_dir)
    parent = expand_path(parent)
    if str::has_file_path_prefix(filepath::clean(src_dir), filepath::clean(parent)) {
        return nil
    }
    let perr = &PackageError { import_stack: stk.copy(), err: errors::new("use of vendored package not allowed") }
    return perr
}

//x:linkname find_vendor cmd/go/internal/load.FindVendor
// FindVendor looks for the last non-terminating "vendor" path element in the given import path.
// If there isn't one, FindVendor returns ok=false.
// Otherwise, FindVendor returns ok=true and the index of the "vendor".
//
// Note that terminating "vendor" elements don't count: "x/vendor" is its own package,
// not the vendored copy of an import "" (the empty import path).
// This will allow people to have packages or commands named vendor.
// This may help reduce breakage, or it may just be confusing. We'll see.
export function find_vendor(path: string) -> (integer, boolean) {
    when {
        strings::contains(path, "/vendor/") => {
            return (strings::last_index(path, "/vendor/") + 1, true)
        }
        strings::has_prefix(path, "vendor/") => {
            return (0, true)
        }
    }
    return (0, false)
}

export newtype TargetDir = integer

export const TO_TOOL: TargetDir = 0
export const TO_BIN: TargetDir = 1
export const STALE_PATH: TargetDir = 2

//x:linkname install_target_dir cmd/go/internal/load.InstallTargetDir
// InstallTargetDir reports the target directory for installing the command p.
export function install_target_dir(p: &Package) -> TargetDir {
    if strings::has_prefix(p.package_public.import_path, "code.google.com/p/go.tools/cmd/") {
        return STALE_PATH
    }
    if p.package_public.goroot and strings::has_prefix(p.package_public.import_path, "cmd/") and (p.package_public.name == "main") {
        when p.package_public.import_path is {
            "cmd/go", "cmd/gofmt" => {
                return TO_BIN
            }
        }
        return TO_TOOL
    }
    return TO_BIN
}

//x:linkname cx_exclude cmd/go/internal/load.cxExclude
let cx_exclude = {string: boolean} { "runtime/cx": true }

//x:linkname cx_syscall_exclude cmd/go/internal/load.cxSyscallExclude
let cx_syscall_exclude = {string: boolean} { "runtime/cx": true, "runtime/race": true, "runtime/msan": true, "runtime/asan": true }

//x:linkname fold_path cmd/go/internal/load.foldPath
let mutable fold_path = {string: string}::new()

// exeFromImportPath returns an executable name
// for a package using the import path.
//
// The executable name is the last element of the import path.
// In module-aware mode, an additional rule is used on import paths
// consisting of two or more path elements. If the last element is
// a vN path element specifying the major version, then the
// second last element of the import path is used instead.
function (p: &Package).exe_from_import_path() -> string {
    let (_, mutable elem) = pathpkg::split(p.package_public.import_path)
    if cfg::modules_enabled {
        if (elem != p.package_public.import_path) and is_version_element(elem) {
            (_, elem) = pathpkg::split(pathpkg::dir(p.package_public.import_path))
        }
    }
    return elem
}

// exeFromFiles returns an executable name for a package
// using the first element in GoFiles or CxFiles collections without the prefix.
//
// Returns empty string in case of empty collection.
function (p: &Package).exe_from_files() -> string {
    let mutable src: string = ""
    if p.package_public.go_files.length() > 0 {
        src = p.package_public.go_files[0]
    } else if p.package_public.cx_files.length() > 0 {
        src = p.package_public.cx_files[0]
    } else {
        return ""
    }
    let (_, elem) = filepath::split(src)
    if strings::has_suffix(elem, ".x") {
        return elem[..<elem.length() - ".x".length()]
    }
    return elem[..<elem.length() - ".go".length()]
}

// DefaultExecName returns the default executable name for a package
export function (p: &Package).default_exec_name() -> string {
    if p.internal.cmdline_files {
        return p.exe_from_files()
    }
    return p.exe_from_import_path()
}

// The package used for rewriting "simd"
export const SIMD_BRIDGE_PKG = "simd/internal/bridge"

//x:linkname has_simd cmd/go/internal/load.hasSimd
// hasSimd encodes the conditions under which the presence/absence of
// imports of "simd" is interesting, i.e., if there is intrinsic
// support, and hence some rewriting of AST to use the intrinsics.
// This is used for both build and test (and perhaps in other contexts to
// be discovered later).
function has_simd(imports_inner: [string]) -> boolean {
    let mutable has_simd_inner: boolean = false
    if (cfg::build_context.goarch == "wasm") or (cfg::build_context.goarch == "amd64") or (cfg::build_context.goarch == "arm64") {
        for imp in imports_inner {
            if imp == "simd" {
                has_simd_inner = true
            }
        }
    }
    return has_simd_inner
}

// load populates p using information from bp, err, which should
// be the result of calling build.Context.Import.
// stk contains the import stack, not including path itself.
function (p: &Package).load(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, mutable path: string, stk: &ImportStack, import_pos: [token::Position], bp: &build::Package, mutable err: Error) {
    p.copy_build(opts, bp)
    if p.internal.local and not cfg::modules_enabled {
        p.internal.local_prefix = dir_to_import_path(p.package_public.dir)
    }
    let set_error = function(err_inner: Error) {
        if p.package_public.error == nil {
            p.package_public.error = &PackageError { import_stack: stk.copy(), err: err_inner }
            p.package_public.incomplete = true
            let (top, ok) = stk.top()
            if ok and (path != top.pkg) and (import_pos.length() > 0) {
                p.package_public.error.set_pos(import_pos)
            }
        }
    }
    if err != nil {
        p.package_public.incomplete = true
        p.set_load_package_data_error(err, path, stk, import_pos)
    }
    let mutable use_bindir = p.package_public.name == "main"
    if not p.package_public.standard {
        when cfg::build_buildmode is {
            "c-archive", "c-shared", "plugin" => {
                use_bindir = false
            }
        }
    }
    if use_bindir {
        if install_target_dir(p) == STALE_PATH {
            let new_path = strings::replace(p.package_public.import_path, "code.google.com/p/go.", "golang.org/x/", 1)
            let e = import_errorf(p.package_public.import_path, "the %v command has moved; use %v instead.", p.package_public.import_path, new_path)
            set_error(e)
            return
        }
        let mutable elem = p.default_exec_name() + cfg::exe_suffix_inner
        let full = filepath::join(cfg::build_context.goos + "_" + cfg::build_context.goarch, elem)
        if (cfg::build_context.goos != runtime::GOOS) or (cfg::build_context.goarch != runtime::GOARCH) {
            elem = full
        }
        if (p.internal.build.bin_dir == "") and cfg::modules_enabled {
            p.internal.build.bin_dir = modload::bin_dir(ld)
        }
        if p.internal.build.bin_dir != "" {
            p.package_public.target = filepath::join(p.internal.build.bin_dir, elem)
            if not p.package_public.goroot and strings::contains(elem, (filepath::SEPARATOR as string)) and (cfg::gobin != "") {
                p.package_public.target = ""
                p.internal.gobin_subdir = true
            }
        }
        if install_target_dir(p) == TO_TOOL {
            if cfg::build_toolchain_name == "gccgo" {
                p.package_public.target = filepath::join(build::tool_dir, elem)
            } else {
                p.package_public.target = filepath::join(cfg::goroo_tpkg, "tool", full)
            }
        }
    } else if p.internal.local {
        p.package_public.target = ""
    } else if p.package_public.standard and (cfg::build_context.compiler == "gccgo") {
        p.package_public.target = ""
    } else {
        p.package_public.target = p.internal.build.pkg_obj
        if (cfg::build_buildmode == "shared") and (p.internal.build.pkg_target_root != "") {
            p.package_public.target = filepath::join(p.internal.build.pkg_target_root, p.package_public.import_path + ".a")
        }
        if cfg::build_linkshared and (p.internal.build.pkg_target_root != "") {
            let target_prefix = filepath::join(p.internal.build.pkg_target_root, p.package_public.import_path)
            p.package_public.target = target_prefix + ".a"
            let shlibnamefile = target_prefix + ".shlibname"
            let (shlib, mutable err_inner_2) = os::read_file(shlibnamefile)
            if (err_inner_2 != nil) and not os::is_not_exist(err_inner_2) {
                base::fatalf("reading shlibname: %v", err_inner_2)
            }
            if err_inner_2 == nil {
                let libname = strings::trim_space((shlib as string))
                if cfg::build_context.compiler == "gccgo" {
                    p.package_public.shlib = filepath::join(p.internal.build.pkg_target_root, "shlibs", libname)
                } else {
                    p.package_public.shlib = filepath::join(p.internal.build.pkg_target_root, libname)
                }
            }
        }
    }
    let mutable import_paths = p.package_public.imports
    let add_import = function(path_inner: string, for_compiler: boolean) {
        for p_inner in import_paths {
            if path_inner == p_inner {
                return
            }
        }
        import_paths = import_paths.appending(path_inner)
        if for_compiler {
            p.internal.compiled_imports = p.internal.compiled_imports.appending(path_inner)
        }
    }
    let mutable allow_internal_simd_import = 0
    {
        let has_simd_inner = has_simd(p.package_public.imports)
        if has_simd_inner {
            add_import(SIMD_BRIDGE_PKG, true)
            allow_internal_simd_import = ALLOW_SIMD_INTERNAL_BRIDGE
        }
    }
    if not opts.ignore_imports {
        if p.uses_cx() {
            add_import("unsafe", true)
        }
        if p.uses_cx() and (not p.package_public.standard or not cx_exclude[p.package_public.import_path]) and (cfg::build_context.compiler != "gccgo") {
            add_import("runtime/cx", true)
        }
        if p.uses_cx() and (not p.package_public.standard or not cx_syscall_exclude[p.package_public.import_path]) {
            add_import("syscall", true)
        }
        if p.uses_swig() {
            add_import("unsafe", true)
            if cfg::build_context.compiler != "gccgo" {
                add_import("runtime/cx", true)
            }
            add_import("syscall", true)
            add_import("sync", true)
        }
        if (p.package_public.name == "main") and not p.internal.force_library {
            let (ld_deps, mutable err_inner_3) = linker_deps(ld, p)
            if err_inner_3 != nil {
                set_error(err_inner_3)
                return
            }
            for dep in ld_deps {
                add_import(dep, false)
            }
        }
    }
    let fold = str::to_fold(p.package_public.import_path)
    {
        let other = fold_path[fold]
        if other == "" {
            fold_path[fold] = p.package_public.import_path
        } else if other != p.package_public.import_path {
            set_error(import_errorf(p.package_public.import_path, "case-insensitive import collision: %q and %q", p.package_public.import_path, other))
            return
        }
    }
    if not safe_arg(p.package_public.import_path) {
        set_error(import_errorf(p.package_public.import_path, "invalid import path %q", p.package_public.import_path))
        return
    }
    stk.push(ImportInfo { pkg: path, pos: extract_first_import(import_pos) })
    defer stk.pop()
    let mutable pkg_path = p.package_public.import_path
    if p.internal.cmdline_files {
        pkg_path = "command-line-arguments"
    }
    if cfg::modules_enabled {
        p.package_public.module = modload::package_module_info(ld, ctx, pkg_path)
    }
    p.package_public.default_godebug = default_godebug(ld, p, nil, nil, nil)
    if not opts.suppress_embed_files {
        (p.package_public.embed_files, p.internal.embed, err) = resolve_embed_inner(p.package_public.dir, p.package_public.embed_patterns)
        if err != nil {
            p.package_public.incomplete = true
            set_error(err)
            let embed_err = assert_as<&EmbedError>(err)
            p.package_public.error.set_pos(p.internal.build.embed_pattern_pos[embed_err.pattern])
        }
    }
    let inputs = p.all_files()
    let (f1, f2) = str::fold_dup(inputs)
    if f1 != "" {
        set_error(fmt::errorf("case-insensitive file name collision: %q and %q", f1, f2))
        return
    }
    for file in inputs {
        if not safe_arg(file) or strings::has_prefix(file, "_cx_") {
            set_error(fmt::errorf("invalid input file name %q", file))
            return
        }
    }
    {
        let name = pathpkg::base(p.package_public.import_path)
        if not safe_arg(name) {
            set_error(fmt::errorf("invalid input directory name %q", name))
            return
        }
    }
    if strings::contains_any(p.package_public.dir, "\r\n") {
        set_error(fmt::errorf("invalid package directory %q", p.package_public.dir))
        return
    }
    let mutable imports_inner = [&Package]::with_capacity(p.package_public.imports.length())
    for (i, path_inner_2) in import_paths {
        if path_inner_2 == "C" {
            continue
        }
        let (p1, mutable err_inner_4) = load_import(ld, ctx, opts, nil, path_inner_2, p.package_public.dir, p, stk, p.internal.build.import_pos[path_inner_2], RESOLVE_IMPORT | allow_internal_simd_import)
        if (err_inner_4 != nil) and (p.package_public.error == nil) {
            p.package_public.error = err_inner_4
            p.package_public.incomplete = true
        }
        path_inner_2 = p1.package_public.import_path
        import_paths[i] = path_inner_2
        if i < p.package_public.imports.length() {
            p.package_public.imports[i] = path_inner_2
        }
        imports_inner = imports_inner.appending(p1)
        if p1.package_public.incomplete {
            p.package_public.incomplete = true
        }
    }
    p.internal.imports = imports_inner
    if (p.package_public.error == nil) and (p.package_public.name == "main") and not p.internal.force_library and not p.package_public.incomplete and not opts.suppress_build_info {
        p.set_build_info(ctx, ld.fetcher(), opts.auto_vcs)
    }
    if not cfg::build_context.cx_enabled {
        p.package_public.c_files = nil
        p.package_public.cxx_files = nil
        p.package_public.m_files = nil
        p.package_public.swig_files = nil
        p.package_public.swig_cxx_files = nil
    }
    if (p.package_public.c_files.length() > 0) and not p.uses_cx() and not p.uses_swig() and (cfg::build_context.compiler == "gc") {
        set_error(fmt::errorf("C source files not allowed when not using cx or SWIG: %s", strings::join(p.package_public.c_files, " ")))
        return
    }
    if (p.package_public.cxx_files.length() > 0) and not p.uses_cx() and not p.uses_swig() {
        set_error(fmt::errorf("C++ source files not allowed when not using cx or SWIG: %s", strings::join(p.package_public.cxx_files, " ")))
        return
    }
    if (p.package_public.m_files.length() > 0) and not p.uses_cx() and not p.uses_swig() {
        set_error(fmt::errorf("Objective-C source files not allowed when not using cx or SWIG: %s", strings::join(p.package_public.m_files, " ")))
        return
    }
    if (p.package_public.f_files.length() > 0) and not p.uses_cx() and not p.uses_swig() {
        set_error(fmt::errorf("Fortran source files not allowed when not using cx or SWIG: %s", strings::join(p.package_public.f_files, " ")))
        return
    }
}

// An EmbedError indicates a problem with a go:embed directive.
export struct EmbedError {
    export pattern: string,
    export err: Error,
}

export function (e: &EmbedError).error() -> string {
    return fmt::sprintf("pattern %s: %v", e.pattern, e.err)
}

export function (e: &EmbedError).unwrap() -> Error {
    return e.err
}

//x:linkname resolve_embed cmd/go/internal/load.ResolveEmbed
// ResolveEmbed resolves //go:embed patterns and returns only the file list.
// For use by go mod vendor to find embedded files it should copy into the
// vendor directory.
// TODO(#42504): Once go mod vendor uses load.PackagesAndErrors, just
// call (*Package).ResolveEmbed
export function resolve_embed(dir: string, patterns: [string]) -> ([string], Error) {
    let (files, _, err) = resolve_embed_inner(dir, patterns)
    return (files, err)
}

let embedfollowsymlinks = godebug::new("embedfollowsymlinks")

//x:linkname resolve_embed_inner cmd/go/internal/load.resolveEmbed
// resolveEmbed resolves //go:embed patterns to precise file lists.
// It sets files to the list of unique files matched (for go list),
// and it sets pmap to the more precise mapping from
// patterns to files.
function resolve_embed_inner(pkgdir: string, patterns: [string]) -> ([string], {string: [string]}, Error) {
    let mutable files: [string] = nil
    _ = files
    let mutable pmap: {string: [string]} = nil
    _ = pmap
    let mutable err: Error = nil
    _ = err
    function() {
        let mutable pattern: string = ""
        defer function() {
            if err != nil {
                err = &EmbedError { pattern: pattern, err: err }
            }
        }()
        pmap = {string: [string]}::new()
        let have = {string: integer}::new()
        let dir_ok = {string: boolean}::new()
        let mutable pid = 0
        for pattern_inner in patterns {
            pattern = pattern_inner
            pid += 1
            let (glob, all) = strings::cut_prefix(pattern, "all:")
            {
                let (_, mutable err_inner) = pathpkg::match(glob, "")
                if (err_inner != nil) or not valid_embed_pattern(glob) {
                    (files, pmap, err) = (nil, nil, fmt::errorf("invalid pattern syntax"))
                    return
                }
            }
            let (match, mutable err_inner_2) = fsys::glob(str::quote_glob(str::with_file_path_separator(pkgdir)) + filepath::from_slash(glob))
            if err_inner_2 != nil {
                (files, pmap, err) = (nil, nil, err_inner_2)
                return
            }
            let mutable list: [string] = nil
            for file in match {
                let rel = filepath::to_slash(str::trim_file_path_prefix(file, pkgdir))
                let mutable what = "file"
                let (info, mutable err_inner_3) = fsys::lstat(file)
                if err_inner_3 != nil {
                    (files, pmap, err) = (nil, nil, err_inner_3)
                    return
                }
                if info.is_dir() {
                    what = "directory"
                }
                {
                    let mutable dir = file
                    while (dir.length() > (pkgdir.length() + 1)) and not dir_ok[dir] {
                        {
                            {
                                let (_, xmod_err) = fsys::stat(filepath::join(dir, "x.mod"))
                                if xmod_err == nil {
                                    (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed %s %s: in different module", what, rel))
                                    return
                                }
                            }
                            let (_, mutable err_inner_4) = fsys::stat(filepath::join(dir, "go.mod"))
                            if err_inner_4 == nil {
                                (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed %s %s: in different module", what, rel))
                                return
                            }
                        }
                        if dir != file {
                            {
                                let (info_inner, mutable err_inner_5) = fsys::lstat(dir)
                                if (err_inner_5 == nil) and not info_inner.is_dir() {
                                    (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed %s %s: in non-directory %s", what, rel, dir[pkgdir.length() + 1..]))
                                    return
                                }
                            }
                        }
                        dir_ok[dir] = true
                        {
                            let elem = filepath::base(dir)
                            if is_bad_embed_name(elem) {
                                if dir == file {
                                    (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed %s %s: invalid name %s", what, rel, elem))
                                    return
                                } else {
                                    (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed %s %s: in invalid directory %s", what, rel, elem))
                                    return
                                }
                            }
                        }
                        dir = filepath::dir(dir)
                    }
                }
                when {
                    _ => {
                        (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed irregular file %s", rel))
                        return
                    }
                    info.mode().is_regular() => {
                        if have[rel] != pid {
                            have[rel] = pid
                            list = list.appending(rel)
                        }
                    }
                    ((embedfollowsymlinks.value() == "1") and ((info.mode() & fs::MODE_TYPE) == fs::MODE_SYMLINK)) => {
                        let (info_inner_2, mutable err_inner_6) = fsys::stat(file)
                        if err_inner_6 != nil {
                            (files, pmap, err) = (nil, nil, err_inner_6)
                            return
                        }
                        if not info_inner_2.mode().is_regular() {
                            (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed irregular file %s", rel))
                            return
                        }
                        if have[rel] != pid {
                            embedfollowsymlinks.inc_non_default()
                            have[rel] = pid
                            list = list.appending(rel)
                        }
                    }
                    info.is_dir() => {
                        let mutable count = 0
                        let mutable err_inner_9 = fsys::walk_dir(file, function(path: string, d: fs::DirEntry, err_inner_7: Error) -> Error {
                            if err_inner_7 != nil {
                                return err_inner_7
                            }
                            let rel_inner = filepath::to_slash(str::trim_file_path_prefix(path, pkgdir))
                            let name = d.name()
                            if (path != file) and (is_bad_embed_name(name) or (((name[0] == '.') or (name[0] == '_')) and not all)) {
                                if d.is_dir() {
                                    return fs::skip_dir
                                }
                                if (name[0] == '.') or (name[0] == '_') {
                                    return nil
                                }
                                if is_bad_embed_name(name) {
                                    return fmt::errorf("cannot embed file %s: invalid name %s", rel_inner, name)
                                }
                                return nil
                            }
                            if d.is_dir() {
                                {
                                    let (_, xmod_err) = fsys::stat(filepath::join(path, "x.mod"))
                                    if xmod_err == nil {
                                        return filepath::skip_dir
                                    }
                                }
                                {
                                    let (_, err_inner_8) = fsys::stat(filepath::join(path, "go.mod"))
                                    if err_inner_8 == nil {
                                        return filepath::skip_dir
                                    }
                                }
                                return nil
                            }
                            if not d.type().is_regular() {
                                return nil
                            }
                            count += 1
                            if have[rel_inner] != pid {
                                have[rel_inner] = pid
                                list = list.appending(rel_inner)
                            }
                            return nil
                        })
                        if err_inner_9 != nil {
                            (files, pmap, err) = (nil, nil, err_inner_9)
                            return
                        }
                        if count == 0 {
                            (files, pmap, err) = (nil, nil, fmt::errorf("cannot embed directory %s: contains no embeddable files", rel))
                            return
                        }
                    }
                }
            }
            if list.length() == 0 {
                (files, pmap, err) = (nil, nil, fmt::errorf("no matching files found"))
                return
            }
            sort::strings(list)
            pmap[pattern] = list
        }
        for file_inner in have.keys() {
            files = files.appending(file_inner)
        }
        sort::strings(files)
        (files, pmap, err) = (files, pmap, nil)
        return
    }()
    return (files, pmap, err)
}

//x:linkname valid_embed_pattern cmd/go/internal/load.validEmbedPattern
function valid_embed_pattern(pattern: string) -> boolean {
    return (pattern != ".") and fs::valid_path(pattern)
}

//x:linkname is_bad_embed_name cmd/go/internal/load.isBadEmbedName
// isBadEmbedName reports whether name is the base name of a file that
// can't or won't be included in modules and therefore shouldn't be treated
// as existing for embedding.
function is_bad_embed_name(name: string) -> boolean {
    {
        let err = module_val::check_file_path(name)
        if err != nil {
            return true
        }
    }
    when name is {
        "" => {
            return true
        }
        ".bzr", ".hg", ".git", ".svn" => {
            return true
        }
    }
    return false
}

//x:linkname vcs_status_cache cmd/go/internal/load.vcsStatusCache
// vcsStatusCache maps repository directories (string)
// to their VCS information.
let mutable vcs_status_cache: par::ErrCache<string, vcs::Status>

//x:linkname append_build_setting cmd/go/internal/load.appendBuildSetting
function append_build_setting(info: &debug::BuildInfo, key: string, mutable value: string) {
    value = strings::replace_all(value, "\n", " ")
    info.settings = info.settings.appending(debug::BuildSetting { key: key, value: value })
}

// setBuildInfo gathers build information and sets it into
// p.Internal.BuildInfo, which will later be formatted as a string and embedded
// in the binary. setBuildInfo should only be called on a main package with no
// errors.
//
// This information can be retrieved using debug.ReadBuildInfo.
//
// Note that the GoVersion field is not set here to avoid encoding it twice.
// It is stored separately in the binary, mostly for historical reasons.
function (p: &Package).set_build_info(ctx: context::Context, f: &modfetch::Fetcher, auto_vcs: boolean) {
    let set_pkg_errorf = function(format: string, args: [any]...) {
        if p.package_public.error == nil {
            p.package_public.error = &PackageError { err: fmt::errorf(format, args...) }
            p.package_public.incomplete = true
        }
    }
    let mutable debug_mod_from_modinfo: (&modinfo::ModulePublic) -> &debug::Module = nil
    debug_mod_from_modinfo = function(mi: &modinfo::ModulePublic) -> &debug::Module {
        let mutable version = mi.version
        if version == "" {
            version = "(devel)"
        }
        let dm = &debug::Module { path: mi.path, version: version }
        if mi.replace != nil {
            dm.replace = debug_mod_from_modinfo(mi.replace)
        } else if (mi.version != "") and (cfg::build_mod != "vendor") {
            dm.sum = modfetch::sum(ctx, module_val::Version { path: mi.path, version: mi.version })
        }
        return dm
    }
    let mutable main: debug::Module = debug::Module {}
    if p.package_public.module != nil {
        main = *debug_mod_from_modinfo(p.package_public.module)
    }
    let visited = {&Package: boolean}::new()
    let mdeps = {module_val::Version: &debug::Module}::new()
    let mutable q: [&Package] = nil
    q = q.extend(p.internal.imports)
    while q.length() > 0 {
        let p1 = q[0]
        q = q[1..]
        if visited[p1] {
            continue
        }
        visited[p1] = true
        if p1.package_public.module != nil {
            let m = module_val::Version { path: p1.package_public.module.path, version: p1.package_public.module.version }
            if (p1.package_public.module.path != main.path) and (mdeps[m] == nil) {
                mdeps[m] = debug_mod_from_modinfo(p1.package_public.module)
            }
        }
        q = q.extend(p1.internal.imports)
    }
    let mutable sorted_mods = [module_val::Version]::with_capacity(mdeps.length())
    for mod in mdeps.keys() {
        sorted_mods = sorted_mods.appending(mod)
    }
    gover::mod_sort(sorted_mods)
    let deps = [&debug::Module]::with_length(sorted_mods.length())
    for (i, mod_inner) in sorted_mods {
        deps[i] = mdeps[mod_inner]
    }
    let mutable pkg_path = p.package_public.import_path
    if p.internal.cmdline_files {
        pkg_path = "command-line-arguments"
    }
    let info = &debug::BuildInfo { path: pkg_path, main: main, deps: deps }
    let append_setting = function(key: string, value: string) {
        append_build_setting(info, key, value)
    }
    if cfg::build_a_san {
        append_setting("-asan", "true")
    }
    if build_asmflags.present_field {
        append_setting("-asmflags", build_asmflags.string())
    }
    let mutable buildmode = cfg::build_buildmode
    if buildmode == "default" {
        if p.package_public.name == "main" {
            buildmode = "exe"
        } else {
            buildmode = "archive"
        }
    }
    append_setting("-buildmode", buildmode)
    append_setting("-compiler", cfg::build_context.compiler)
    {
        let gccgoflags = build_gccgoflags.string()
        if (gccgoflags != "") and (cfg::build_context.compiler == "gccgo") {
            append_setting("-gccgoflags", gccgoflags)
        }
    }
    {
        let gcflags = build_gcflags.string()
        if (gcflags != "") and (cfg::build_context.compiler == "gc") {
            append_setting("-gcflags", gcflags)
        }
    }
    {
        let ldflags = build_ldflags.string()
        if ldflags != "" {
            if not cfg::build_trimpath {
                append_setting("-ldflags", ldflags)
            }
        }
    }
    if cfg::build_cover {
        append_setting("-cover", "true")
    }
    if cfg::build_m_san {
        append_setting("-msan", "true")
    }
    if cfg::build_race {
        append_setting("-race", "true")
    }
    {
        let tags = cfg::build_context.build_tags
        if tags.length() > 0 {
            append_setting("-tags", strings::join(tags, ","))
        }
    }
    if cfg::build_trimpath {
        append_setting("-trimpath", "true")
    }
    if p.package_public.default_godebug != "" {
        append_setting("DefaultGODEBUG", p.package_public.default_godebug)
    }
    let mutable cx = "0"
    if cfg::build_context.cx_enabled {
        cx = "1"
    }
    append_setting("CX_ENABLED", cx)
    if cfg::build_context.cx_enabled and not cfg::build_trimpath {
        for name in [string] { "CX_CFLAGS", "CX_CPPFLAGS", "CX_CXXFLAGS", "CX_LDFLAGS" } {
            append_setting(name, cfg::getenv(name))
        }
    }
    append_setting("GOARCH", cfg::build_context.goarch)
    if cfg::raw_goexperiment != "" {
        append_setting("GOEXPERIMENT", cfg::raw_goexperiment)
    }
    if fips140::enabled() {
        append_setting("GOFIPS140", fips140::version())
    }
    append_setting("GOOS", cfg::build_context.goos)
    {
        let (key_inner, val, _) = cfg::get_arch_env()
        if (key_inner != "") and (val != "") {
            append_setting(key_inner, val)
        }
    }
    let set_vcs_error = function(err: Error) {
        set_pkg_errorf("error obtaining VCS status: %v\n\tUse -buildvcs=false to disable VCS stamping.", err)
    }
    let mutable repo_dir: string = ""
    let mutable vcs_cmd: &vcs::Cmd = nil
    let mutable err_inner: Error = nil
    let mutable want_vcs = false
    when cfg::build_buildvcs is {
        "true" => {
            want_vcs = true
        }
        "auto" => {
            want_vcs = auto_vcs and not p.is_test_only()
        }
        "false" => {
        }
        _ => {
            panic(fmt::sprintf("unexpected value for cfg.BuildBuildvcs: %q", cfg::build_buildvcs))
        }
    }
    if want_vcs and (p.package_public.module != nil) and (p.package_public.module.version == "") and not p.package_public.standard {
        if (p.package_public.module.path == "bootstrap") and (cfg::goroot == os::getenv("GOROOT_BOOTSTRAP")) {
            jump omit_vcs
        }
        (repo_dir, vcs_cmd, err_inner) = vcs::from_dir(base::cwd(), "")
        if (err_inner != nil) and not errors::is_(err_inner, os::err_not_exist) {
            set_vcs_error(err_inner)
            return
        }
        if not str::has_file_path_prefix(p.package_public.module.dir, repo_dir) and not str::has_file_path_prefix(repo_dir, p.package_public.module.dir) {
            jump omit_vcs
        }
        if (cfg::build_buildvcs == "auto") and (vcs_cmd != nil) and (vcs_cmd.cmd != "") {
            {
                let (_, mutable err_inner_2) = pathcache::look_path(vcs_cmd.cmd)
                if err_inner_2 != nil {
                    jump omit_vcs
                }
            }
        }
    }
    if (repo_dir != "") and (vcs_cmd.status != nil) {
        let (pkg_repo_dir, _, mutable err_inner_3) = vcs::from_dir(p.package_public.dir, "")
        if err_inner_3 != nil {
            set_vcs_error(err_inner_3)
            return
        }
        if pkg_repo_dir != repo_dir {
            if cfg::build_buildvcs != "auto" {
                set_vcs_error(fmt::errorf("main package is in repository %q but current directory is in repository %q", pkg_repo_dir, repo_dir))
                return
            }
            jump omit_vcs
        }
        let (mod_repo_dir, _, _tmp) = vcs::from_dir(p.package_public.module.dir, "")
        err_inner_3 = _tmp
        if err_inner_3 != nil {
            set_vcs_error(err_inner_3)
            return
        }
        if mod_repo_dir != repo_dir {
            if cfg::build_buildvcs != "auto" {
                set_vcs_error(fmt::errorf("main module is in repository %q but current directory is in repository %q", mod_repo_dir, repo_dir))
                return
            }
            jump omit_vcs
        }
        let (st, _tmp_inner) = vcs_status_cache.do(repo_dir, function() -> (vcs::Status, Error) {
            return vcs_cmd.status(vcs_cmd, repo_dir)
        })
        err_inner_3 = _tmp_inner
        if err_inner_3 != nil {
            set_vcs_error(err_inner_3)
            return
        }
        append_setting("vcs", vcs_cmd.cmd)
        if st.revision != "" {
            append_setting("vcs.revision", st.revision)
        }
        if not st.commit_time.is_zero() {
            let stamp = st.commit_time.utc().format(time::RFC3339_NANO)
            append_setting("vcs.time", stamp)
        }
        append_setting("vcs.modified", strconv::format_bool(st.uncommitted))
        let root_mod_path = go_mod_path(repo_dir)
        if root_mod_path == "" {
            jump omit_vcs
        }
        let (code_root, _, ok) = module_val::split_path_version(root_mod_path)
        if not ok {
            jump omit_vcs
        }
        let repo = f.lookup_local(ctx, code_root, p.package_public.module.path, repo_dir)
        let (rev_info, _tmp_inner_2) = repo.stat(ctx, st.revision)
        err_inner_3 = _tmp_inner_2
        if err_inner_3 != nil {
            jump omit_vcs
        }
        let mutable vers = rev_info.version
        if vers != "" {
            if st.uncommitted {
                if strings::has_suffix(vers, "+incompatible") {
                    vers += ".dirty"
                } else {
                    vers += "+dirty"
                }
            }
            info.main.version = vers
        }
    }
    label omit_vcs:
    p.internal.build_info = info
}

//x:linkname safe_arg cmd/go/internal/load.SafeArg
// SafeArg reports whether arg is a "safe" command-line argument,
// meaning that when it appears in a command-line, it probably
// doesn't have some special meaning other than its own name.
// Obviously args beginning with - are not safe (they look like flags).
// Less obviously, args beginning with @ are not safe (they look like
// GNU binutils flagfile specifiers, sometimes called "response files").
// To be conservative, we reject almost any arg beginning with non-alphanumeric ASCII.
// We accept leading . _ and / as likely in file system paths.
// There is a copy of this function in cmd/compile/internal/gc/noder.go.
export function safe_arg(name: string) -> boolean {
    if name == "" {
        return false
    }
    let c = name[0]
    return (('0' <= c) and (c <= '9')) or (('A' <= c) and (c <= 'Z')) or (('a' <= c) and (c <= 'z')) or (c == '.') or (c == '_') or (c == '/') or (c >= utf8::RUNE_SELF)
}

//x:linkname linker_deps cmd/go/internal/load.LinkerDeps
// LinkerDeps returns the list of linker-induced dependencies for main package p.
export function linker_deps(s: &modload::Loader, p: &Package) -> ([string], Error) {
    let mutable deps = [string] { "runtime" }
    {
        let what = external_linking_reason(s, p)
        if (what != "") and (cfg::build_context.compiler != "gccgo") {
            if not cfg::build_context.cx_enabled {
                return (nil, fmt::errorf("%s requires external (cx) linking, but cx is not enabled", what))
            }
            deps = deps.appending("runtime/cx")
        }
    }
    if cfg::goarch == "arm" {
        deps = deps.appending("math")
    }
    if cfg::build_race {
        deps = deps.appending("runtime/race")
    }
    if cfg::build_m_san {
        deps = deps.appending("runtime/msan")
    }
    if cfg::build_a_san {
        deps = deps.appending("runtime/asan")
    }
    if cfg::build_cover {
        deps = deps.appending("runtime/coverage")
    }
    return (deps, nil)
}

//x:linkname external_linking_reason cmd/go/internal/load.externalLinkingReason
// externalLinkingReason reports the reason external linking is required
// even for programs that do not use cx, or the empty string if external
// linking is not required.
function external_linking_reason(s: &modload::Loader, p: &Package) -> string {
    if platform::must_link_external(cfg::goos, cfg::goarch, false) {
        return cfg::goos + "/" + cfg::goarch
    }
    when cfg::build_buildmode is {
        "c-shared" => {
            if cfg::build_context.goarch == "wasm" {
                break
            }
            {
                return "-buildmode=" + cfg::build_buildmode
            }
        }
        "plugin" => {
            return "-buildmode=" + cfg::build_buildmode
        }
    }
    if cfg::build_linkshared {
        return "-linkshared"
    }
    let mutable is_pie = false
    if cfg::build_buildmode == "pie" {
        is_pie = true
    } else if (cfg::build_buildmode == "default") and platform::default_pie(cfg::build_context.goos, cfg::build_context.goarch, cfg::build_race) {
        is_pie = true
    }
    if is_pie and not platform::internal_link_pie_supported(cfg::build_context.goos, cfg::build_context.goarch) {
        if cfg::build_buildmode == "pie" {
            return "-buildmode=pie"
        }
        return "default PIE binary"
    }
    if p != nil {
        let ldflags = build_ldflags.for(s, p)
        {
            let mutable i = ldflags.length() - 1
            while i >= 0 {
                let a = ldflags[i]
                if (a == "-linkmode=external") or ((a == "-linkmode") and ((i + 1) < ldflags.length()) and (ldflags[i + 1] == "external")) {
                    return a
                } else if (a == "-linkmode=internal") or ((a == "-linkmode") and ((i + 1) < ldflags.length()) and (ldflags[i + 1] == "internal")) {
                    return ""
                }
                i -= 1
            }
        }
    }
    return ""
}

// mkAbs rewrites list, which must be paths relative to p.Dir,
// into a sorted list of absolute paths. It edits list in place but for
// convenience also returns list back to its caller.
function (p: &Package).mk_abs(list: [string]) -> [string] {
    for (i, f) in list {
        list[i] = filepath::join(p.package_public.dir, f)
    }
    sort::strings(list)
    return list
}

// InternalGoFiles returns the list of Go files being built for the package,
// using absolute paths.
export function (p: &Package).internal_go_files() -> [string] {
    return p.mk_abs(str::string_list(p.package_public.go_files, p.package_public.cx_files, p.package_public.test_go_files))
}

// InternalXGoFiles returns the list of Go files being built for the XTest package,
// using absolute paths.
export function (p: &Package).internal_x_go_files() -> [string] {
    return p.mk_abs(p.package_public.x_test_go_files)
}

// InternalAllGoFiles returns the list of all Go files possibly relevant for the package,
// using absolute paths. "Possibly relevant" means that files are not excluded
// due to build tags, but files with names beginning with . or _ are still excluded.
export function (p: &Package).internal_all_go_files() -> [string] {
    return p.mk_abs(str::string_list(p.package_public.ignored_go_files, p.package_public.go_files, p.package_public.cx_files, p.package_public.test_go_files, p.package_public.x_test_go_files))
}

// UsesSwig reports whether the package needs to run SWIG.
export function (p: &Package).uses_swig() -> boolean {
    return (p.package_public.swig_files.length() > 0) or (p.package_public.swig_cxx_files.length() > 0)
}

// UsesCx reports whether the package needs to run cx
export function (p: &Package).uses_cx() -> boolean {
    return p.package_public.cx_files.length() > 0
}

//x:linkname package_list cmd/go/internal/load.PackageList
// PackageList returns the list of packages in the dag rooted at roots
// as visited in a depth-first post-order traversal.
export function package_list(roots: [&Package]) -> [&Package] {
    let seen = {&Package: boolean}::new()
    let mutable all = [&Package]::with_length(0)
    let mutable walk: (&Package) -> unit = nil
    walk = function(p: &Package) {
        if seen[p] {
            return
        }
        seen[p] = true
        for p1 in p.internal.imports {
            walk(p1)
        }
        all = all.appending(p)
    }
    for root in roots {
        walk(root)
    }
    return all
}

//x:linkname test_package_list cmd/go/internal/load.TestPackageList
// TestPackageList returns the list of packages in the dag rooted at roots
// as visited in a depth-first post-order traversal, including the test
// imports of the roots. This ignores errors in test packages.
export function test_package_list(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, roots: [&Package]) -> [&Package] {
    let seen = {&Package: boolean}::new()
    let mutable all = [&Package]::with_length(0)
    let mutable walk: (&Package) -> unit = nil
    walk = function(p: &Package) {
        if seen[p] {
            return
        }
        seen[p] = true
        for p1 in p.internal.imports {
            walk(p1)
        }
        all = all.appending(p)
    }
    let walk_test = function(root: &Package, path: string) {
        let stk: ImportStack = nil
        let (p1_inner, err) = load_import(ld, ctx, opts, nil, path, root.package_public.dir, root, &stk, root.internal.build.test_import_pos[path], RESOLVE_IMPORT)
        if (err != nil) and (root.package_public.error == nil) {
            root.package_public.error = err
            root.package_public.incomplete = true
        }
        if p1_inner.package_public.error == nil {
            walk(p1_inner)
        }
    }
    for root_inner in roots {
        walk(root_inner)
        for path_inner in root_inner.package_public.test_imports {
            walk_test(root_inner, path_inner)
        }
        for path_inner_2 in root_inner.package_public.x_test_imports {
            walk_test(root_inner, path_inner_2)
        }
    }
    return all
}

//x:linkname load_package_with_flags cmd/go/internal/load.LoadPackageWithFlags
// LoadPackageWithFlags is the same as LoadImportWithFlags but without a parent.
// It's then guaranteed to not return an error
export function load_package_with_flags(ld: &modload::Loader, path: string, src_dir: string, stk: &ImportStack, import_pos: [token::Position], mode: integer) -> &Package {
    let p = load_package(ld, context::todo(), PackageOpts {}, path, src_dir, stk, import_pos, mode)
    set_tool_flags(ld, p)
    return p
}

// PackageOpts control the behavior of PackagesAndErrors and other package
// loading functions.
export struct PackageOpts {
    export ignore_imports: boolean,
    export mod_resolve_tests: boolean,
    export main_only: boolean,
    export auto_vcs: boolean,
    export suppress_build_info: boolean,
    export suppress_embed_files: boolean,
}

//x:linkname packages_and_errors cmd/go/internal/load.PackagesAndErrors
// PackagesAndErrors returns the packages named by the command line arguments
// 'patterns'. If a named package cannot be loaded, PackagesAndErrors returns
// a *Package with the Error field describing the failure. If errors are found
// loading imported packages, the DepsErrors field is set. The Incomplete field
// may be set as well.
//
// To obtain a flat list of packages, use PackageList.
// To report errors loading packages, use ReportPackageErrors.
export function packages_and_errors(ld: &modload::Loader, mutable ctx: context::Context, opts: PackageOpts, patterns: [string]) -> [&Package] {
    let (_tmp, span) = trace::start_span(ctx, "load.PackagesAndErrors")
    ctx = _tmp
    defer span.done()
    for p in patterns {
        if strings::has_suffix(p, ".go") or strings::has_suffix(p, ".x") {
            {
                let (fi, err) = fsys::stat(p)
                if (err == nil) and not fi.is_dir() {
                    let mutable pkgs = [&Package] { go_files_package(ld, ctx, opts, patterns) }
                    set_pgo_profile_path(pkgs)
                    return pkgs
                }
            }
        }
    }
    let mutable matches: [&search::Match] = nil
    {
        modload::init(ld)
        if cfg::modules_enabled {
            let mod_opts = modload::PackageOpts { resolve_missing_imports: true, load_tests: opts.mod_resolve_tests, silence_package_errors: true }
            (matches, _) = modload::load_packages(ld, ctx, mod_opts, patterns...)
        } else {
            matches = search::import_paths(patterns)
        }
    }
    let mutable pkgs_inner: [&Package] = nil
    let stk: ImportStack = nil
    let seen_pkg = {&Package: boolean}::new()
    let pre = new_preload()
    defer pre.flush()
    pre.preload_matches(ld, ctx, opts, matches)
    for m in matches {
        for pkg in m.pkgs {
            if pkg == "" {
                panic(fmt::sprintf("ImportPaths returned empty package for pattern %s", m.pattern()))
            }
            let mutable mode = CMDLINE_PKG
            if m.is_literal() {
                mode |= CMDLINE_PKG_LITERAL
            }
            let (p_inner, perr) = load_import(ld, ctx, opts, pre, pkg, base::cwd(), nil, &stk, nil, mode)
            if perr != nil {
                base::fatalf("internal error: loadImport of %q with nil parent returned an error", pkg)
            }
            p_inner.package_public.match = p_inner.package_public.match.appending(m.pattern())
            if seen_pkg[p_inner] {
                continue
            }
            seen_pkg[p_inner] = true
            pkgs_inner = pkgs_inner.appending(p_inner)
        }
        if m.errs.length() > 0 {
            let p_inner_2 = &Package {}
            p_inner_2.package_public.import_path = m.pattern()
            let stk_inner: ImportStack = nil
            let import_pos: [token::Position] = nil
            p_inner_2.set_load_package_data_error(m.errs[0], m.pattern(), &stk_inner, import_pos)
            p_inner_2.package_public.incomplete = true
            p_inner_2.package_public.match = p_inner_2.package_public.match.appending(m.pattern())
            p_inner_2.internal.cmdline_pkg = true
            if m.is_literal() {
                p_inner_2.internal.cmdline_pkg_literal = true
            }
            pkgs_inner = pkgs_inner.appending(p_inner_2)
        }
    }
    if opts.main_only {
        pkgs_inner = main_packages_only(pkgs_inner, matches)
    }
    set_tool_flags(ld, pkgs_inner...)
    set_pgo_profile_path(pkgs_inner)
    return pkgs_inner
}

//x:linkname set_pgo_profile_path cmd/go/internal/load.setPGOProfilePath
// setPGOProfilePath sets the PGO profile path for pkgs.
// In -pgo=auto mode, it finds the default PGO profile.
function set_pgo_profile_path(pkgs: [&Package]) {
    let update_build_info = function(p: &Package, file: string) {
        if p.internal.build_info == nil {
            return
        }
        if cfg::build_trimpath {
            append_build_setting(p.internal.build_info, "-pgo", filepath::base(file))
        } else {
            append_build_setting(p.internal.build_info, "-pgo", file)
        }
        slices::sort_func(p.internal.build_info.settings, function(x: debug::BuildSetting, y: debug::BuildSetting) -> integer {
            return strings::compare(x.key, y.key)
        })
    }
    when cfg::build_pgo is {
        "off" => {
            return
        }
        "auto" => {
            for p_inner in pkgs {
                if p_inner.package_public.name != "main" {
                    continue
                }
                let pmain = p_inner
                let file_inner = filepath::join(pmain.package_public.dir, "default.pgo")
                {
                    let (_, err) = os::stat(file_inner)
                    if err != nil {
                        continue
                    }
                }
                let visited = {&Package: &Package}::new()
                let mutable split: (p: &Package) -> &Package = nil
                split = function(mutable p_inner_2: &Package) -> &Package {
                    {
                        let p1 = visited[p_inner_2]
                        if p1 != nil {
                            return p1
                        }
                    }
                    if (pkgs.length() > 1) and (p_inner_2 != pmain) {
                        if p_inner_2.internal.pgo_profile != "" {
                            panic("setPGOProfilePath: already have profile")
                        }
                        let p1_inner = &Package {}
                        *p1_inner = *p_inner_2
                        p1_inner.package_public.imports = slices::clone(p_inner_2.package_public.imports)
                        p1_inner.internal.imports = slices::clone(p_inner_2.internal.imports)
                        p1_inner.internal.for_main = pmain.package_public.import_path
                        visited[p_inner_2] = p1_inner
                        p_inner_2 = p1_inner
                    } else {
                        visited[p_inner_2] = p_inner_2
                    }
                    p_inner_2.internal.pgo_profile = file_inner
                    update_build_info(p_inner_2, file_inner)
                    for (i, pp) in p_inner_2.internal.imports {
                        p_inner_2.internal.imports[i] = split(pp)
                    }
                    return p_inner_2
                }
                split(pmain)
            }
        }
        _ => {
            let (file_inner_2, err_inner) = filepath::abs(cfg::build_pgo)
            if err_inner != nil {
                base::fatalf("fail to get absolute path of PGO file %s: %v", cfg::build_pgo, err_inner)
            }
            for p_inner_3 in package_list(pkgs) {
                p_inner_3.internal.pgo_profile = file_inner_2
                update_build_info(p_inner_3, file_inner_2)
            }
        }
    }
}

//x:linkname check_package_errors cmd/go/internal/load.CheckPackageErrors
// CheckPackageErrors prints errors encountered loading pkgs and their
// dependencies, then exits with a non-zero status if any errors were found.
export function check_package_errors(pkgs: [&Package]) {
    package_errors(pkgs, function(p: &Package) {
        default_printer().errorf(p, "%v", p.package_public.error)
    })
    base::exit_if_errors()
}

//x:linkname package_errors cmd/go/internal/load.PackageErrors
// PackageErrors calls report for errors encountered loading pkgs and their dependencies.
export function package_errors(pkgs: [&Package], report: (&Package) -> unit) {
    let mutable any_incomplete: boolean = false
    let mutable any_errors: boolean = false
    for pkg in pkgs {
        if pkg.package_public.incomplete {
            any_incomplete = true
        }
    }
    if any_incomplete {
        let all = package_list(pkgs)
        for p in all {
            if p.package_public.error != nil {
                report(p)
                any_errors = true
            }
        }
    }
    if any_errors {
        return
    }
    let seen = {string: boolean}::new()
    let reported = {string: boolean}::new()
    for pkg_inner in package_list(pkgs) {
        let mutable key = pkg_inner.package_public.import_path
        if pkg_inner.internal.pgo_profile != "" {
            key += " pgo:" + pkg_inner.internal.pgo_profile
        }
        if seen[key] and not reported[key] {
            reported[key] = true
            base::errorf("internal error: duplicate loads of %s", pkg_inner.package_public.import_path)
        }
        seen[key] = true
    }
    if reported.length() > 0 {
        base::exit_if_errors()
    }
}

//x:linkname main_packages_only cmd/go/internal/load.mainPackagesOnly
// mainPackagesOnly filters out non-main packages matched only by arguments
// containing "..." and returns the remaining main packages.
//
// Packages with missing, invalid, or ambiguous names may be treated as
// possibly-main packages.
//
// mainPackagesOnly sets a non-main package's Error field and returns it if it
// is named by a literal argument.
//
// mainPackagesOnly prints warnings for non-literal arguments that only match
// non-main packages.
function main_packages_only(pkgs: [&Package], matches: [&search::Match]) -> [&Package] {
    let treat_as_main = {string: boolean}::new()
    for m in matches {
        if m.is_literal() {
            for path in m.pkgs {
                treat_as_main[path] = true
            }
        }
    }
    let mutable mains: [&Package] = nil
    for pkg in pkgs {
        if (pkg.package_public.name == "main") or ((pkg.package_public.name == "") and (pkg.package_public.error != nil)) {
            treat_as_main[pkg.package_public.import_path] = true
            mains = mains.appending(pkg)
            continue
        }
        if pkg.package_public.invalid_go_files.length() > 0 {
            treat_as_main[pkg.package_public.import_path] = true
        }
        if treat_as_main[pkg.package_public.import_path] {
            if pkg.package_public.error == nil {
                pkg.package_public.error = &PackageError { err: &MainPackageError { import_path_field: pkg.package_public.import_path } }
                pkg.package_public.incomplete = true
            }
            mains = mains.appending(pkg)
        }
    }
    for m_inner in matches {
        if m_inner.is_literal() or (m_inner.pkgs.length() == 0) {
            continue
        }
        let mutable found_main = false
        for path_inner in m_inner.pkgs {
            if treat_as_main[path_inner] {
                found_main = true
                break
            }
        }
        if not found_main {
            fmt::fprintf(os::stderr, "go: warning: %q matched only non-main packages\n", m_inner.pattern())
        }
    }
    return mains
}

struct MainPackageError {
    import_path_field: string,
}

export function (e: &MainPackageError).error() -> string {
    return fmt::sprintf("package %s is not a main package", e.import_path_field)
}

export function (e: &MainPackageError).import_path() -> string {
    return e.import_path_field
}

//x:linkname set_tool_flags cmd/go/internal/load.setToolFlags
function set_tool_flags(ld: &modload::Loader, pkgs: [&Package]...) {
    for p in package_list(pkgs) {
        p.internal.asmflags = build_asmflags.for(ld, p)
        p.internal.gcflags = build_gcflags.for(ld, p)
        p.internal.ldflags = build_ldflags.for(ld, p)
        p.internal.gccgoflags = build_gccgoflags.for(ld, p)
    }
}

//x:linkname go_files_package cmd/go/internal/load.GoFilesPackage
// GoFilesPackage creates a package for building a collection of Go files
// (typically named on the command line). The target is named p.a for
// package p or named after the first Go file for package main.
export function go_files_package(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, gofiles: [string]) -> &Package {
    modload::init(ld)
    for f in gofiles {
        if not strings::has_suffix(f, ".go") and not strings::has_suffix(f, ".x") {
            let pkg = &Package {}
            pkg.internal.local = true
            pkg.internal.cmdline_files = true
            pkg.package_public.name = f
            pkg.package_public.error = &PackageError { err: fmt::errorf("named files must be .go files: %s", pkg.package_public.name) }
            pkg.package_public.incomplete = true
            return pkg
        }
    }
    let stk: ImportStack = nil
    let ctxt = cfg::build_context
    ctxt.use_all_files = true
    let mutable dirent: [fs::FileInfo] = nil
    let mutable dir: string = ""
    for file in gofiles {
        let (fi, mutable err) = fsys::stat(file)
        if err != nil {
            base::fatalf("%s", err)
        }
        if fi.is_dir() {
            base::fatalf("%s is a directory, should be a Go file", file)
        }
        let dir1 = filepath::dir(file)
        if dir == "" {
            dir = dir1
        } else if dir != dir1 {
            base::fatalf("named files must all be in one directory; have %s and %s", dir, dir1)
        }
        dirent = dirent.appending(fi)
    }
    ctxt.read_dir_field = function(_: string) -> ([fs::FileInfo], Error) {
        return (dirent, nil)
    }
    if cfg::modules_enabled {
        modload::import_from_files(ld, ctx, gofiles)
    }
    let mutable err_inner: Error = nil
    if dir == "" {
        dir = base::cwd()
    }
    (dir, err_inner) = filepath::abs(dir)
    if err_inner != nil {
        base::fatalf("%s", err_inner)
    }
    let (bp, _tmp) = ctxt.import_dir(dir, 0)
    err_inner = _tmp
    let pkg_inner = &Package {}
    pkg_inner.internal.local = true
    pkg_inner.internal.cmdline_files = true
    pkg_inner.load(ld, ctx, opts, "command-line-arguments", &stk, nil, bp, err_inner)
    if not cfg::modules_enabled {
        pkg_inner.internal.local_prefix = dir_to_import_path(dir)
    }
    pkg_inner.package_public.import_path = "command-line-arguments"
    pkg_inner.package_public.target = ""
    pkg_inner.package_public.match = gofiles
    if pkg_inner.package_public.name == "main" {
        let exe = pkg_inner.default_exec_name() + cfg::exe_suffix_inner
        if cfg::gobin != "" {
            pkg_inner.package_public.target = filepath::join(cfg::gobin, exe)
        } else if cfg::modules_enabled {
            pkg_inner.package_public.target = filepath::join(modload::bin_dir(ld), exe)
        }
    }
    if opts.main_only and (pkg_inner.package_public.name != "main") and (pkg_inner.package_public.error == nil) {
        pkg_inner.package_public.error = &PackageError { err: &MainPackageError { import_path_field: pkg_inner.package_public.import_path } }
        pkg_inner.package_public.incomplete = true
    }
    set_tool_flags(ld, pkg_inner)
    return pkg_inner
}

//x:linkname packages_and_errors_outside_module cmd/go/internal/load.PackagesAndErrorsOutsideModule
// PackagesAndErrorsOutsideModule is like PackagesAndErrors but runs in
// module-aware mode and ignores the go.mod file in the current directory or any
// parent directory, if there is one. This is used in the implementation of 'go
// install pkg@version' and other commands that support similar forms.
//
// modload.ForceUseModules must be true, and modload.RootMode must be NoRoot
// before calling this function.
//
// PackagesAndErrorsOutsideModule imposes several constraints to avoid
// ambiguity. All arguments must have the same version suffix (not just a suffix
// that resolves to the same version). They must refer to packages in the same
// module, which must not be std or cmd. That module is not considered the main
// module, but its go.mod file (if it has one) must not contain directives that
// would cause it to be interpreted differently if it were the main module
// (replace, exclude).
export function packages_and_errors_outside_module(ld: &modload::Loader, ctx: context::Context, opts: PackageOpts, args: [string]) -> ([&Package], Error) {
    if not ld.force_use_modules {
        panic("modload.ForceUseModules must be true")
    }
    if ld.root_mode != modload::NO_ROOT {
        panic("modload.RootMode must be NoRoot")
    }
    let mutable version: string = ""
    let mutable first_path: string = ""
    for arg in args {
        {
            let i = strings::index(arg, "@")
            if i >= 0 {
                (first_path, version) = (arg[..<i], arg[i + 1..])
                if version == "" {
                    return (nil, fmt::errorf("%s: version must not be empty", arg))
                }
                break
            }
        }
    }
    let mutable patterns = [string]::with_length(args.length())
    for (i_inner, arg_inner) in args {
        let (p, found) = strings::cut_suffix(arg_inner, "@" + version)
        if not found {
            return (nil, fmt::errorf("%s: all arguments must refer to packages in the same module at the same version (@%s)", arg_inner, version))
        }
        when {
            build::is_local_import(p) => {
                return (nil, fmt::errorf("%s: argument must be a package path, not a relative path", arg_inner))
            }
            filepath::is_abs(p) => {
                return (nil, fmt::errorf("%s: argument must be a package path, not an absolute path", arg_inner))
            }
            search::is_meta_package(p) => {
                return (nil, fmt::errorf("%s: argument must be a package path, not a meta-package", arg_inner))
            }
            (pathpkg::clean(p) != p) => {
                return (nil, fmt::errorf("%s: argument must be a clean package path", arg_inner))
            }
            (not strings::contains(p, "...") and search::is_standard_import_path(p) and modindex::is_standard_package(cfg::goroot, cfg::build_context.compiler, p)) => {
                return (nil, fmt::errorf("%s: argument must not be a package in the standard library", arg_inner))
            }
            _ => {
                patterns[i_inner] = p
            }
        }
    }
    patterns = search::clean_patterns(patterns)
    let mutable allowed = ld.check_allowed
    if modload::is_revision_query(first_path, version) {
        allowed = nil
    }
    let none_selected = function(path: string) -> string {
        return "none"
    }
    let (qrs, mutable err) = modload::query_packages(ld, ctx, patterns[0], version, none_selected, allowed)
    if err != nil {
        return (nil, fmt::errorf("%s: %w", args[0], err))
    }
    let root_mod = qrs[0].mod
    let (deprecation, _tmp) = modload::check_deprecation(ld, ctx, root_mod)
    err = _tmp
    if err != nil {
        return (nil, fmt::errorf("%s: %w", args[0], err))
    }
    if deprecation != "" {
        fmt::fprintf(os::stderr, "go: module %s is deprecated: %s\n", root_mod.path, modload::short_message(deprecation, ""))
    }
    let (data, _tmp_inner) = ld.fetcher().go_mod(ctx, root_mod.path, root_mod.version)
    err = _tmp_inner
    if err != nil {
        return (nil, fmt::errorf("%s: %w", args[0], err))
    }
    let (f, _tmp_inner_2) = modfile::parse("go.mod", data, nil)
    err = _tmp_inner_2
    if err != nil {
        return (nil, fmt::errorf("%s (in %s): %w", args[0], root_mod, err))
    }
    let directive_fmt = "%s (in %s):\n" + "\tThe go.mod file for the module providing named packages contains one or\n" + "\tmore %s directives. It must not contain directives that would cause\n" + "\tit to be interpreted differently than if it were the main module."
    if f.replace.length() > 0 {
        return (nil, fmt::errorf(directive_fmt, args[0], root_mod, "replace"))
    }
    if f.exclude.length() > 0 {
        return (nil, fmt::errorf(directive_fmt, args[0], root_mod, "exclude"))
    }
    {
        let (_, mutable err_inner) = modload::edit_build_list(ld, ctx, nil, [module_val::Version] { root_mod })
        if err_inner != nil {
            return (nil, fmt::errorf("%s: %w", args[0], err_inner))
        }
    }
    let pkgs = packages_and_errors(ld, ctx, opts, patterns)
    for pkg in pkgs {
        let mutable pkg_err: Error = nil
        if pkg.package_public.module == nil {
            pkg_err = fmt::errorf("package %s not provided by module %s", pkg.package_public.import_path, root_mod)
        } else if (pkg.package_public.module.path != root_mod.path) or (pkg.package_public.module.version != root_mod.version) {
            pkg_err = fmt::errorf("package %s provided by module %s@%s\n\tAll packages must be provided by the same module (%s).", pkg.package_public.import_path, pkg.package_public.module.path, pkg.package_public.module.version, root_mod)
        }
        if (pkg_err != nil) and (pkg.package_public.error == nil) {
            pkg.package_public.error = &PackageError { err: pkg_err }
            pkg.package_public.incomplete = true
        }
    }
    let matchers = [(string) -> boolean]::with_length(patterns.length())
    for (i_inner_2, p_inner) in patterns {
        if strings::contains(p_inner, "...") {
            matchers[i_inner_2] = pkgpattern::match_pattern(p_inner)
        }
    }
    return (pkgs, nil)
}

//x:linkname ensure_import cmd/go/internal/load.EnsureImport
// EnsureImport ensures that package p imports the named package.
export function ensure_import(s: &modload::Loader, p: &Package, pkg: string) {
    for d in p.internal.imports {
        if d.package_public.name == pkg {
            return
        }
    }
    let (p1, err) = load_import(s, context::todo(), PackageOpts {}, nil, pkg, p.package_public.dir, p, (function() -> &ImportStack { let mutable v = ImportStack::with_length(0); return &v })(), nil, 0)
    if err != nil {
        base::fatalf("load %s: %v", pkg, err)
    }
    if p1.package_public.error != nil {
        base::fatalf("load %s: %v", pkg, p1.package_public.error)
    }
    p.internal.imports = p.internal.imports.appending(p1)
}

//x:linkname prepare_for_coverage_build cmd/go/internal/load.PrepareForCoverageBuild
// PrepareForCoverageBuild is a helper invoked for "go install
// -cover", "go run -cover", and "go build -cover" (but not used by
// "go test -cover"). It walks through the packages being built (and
// dependencies) and marks them for coverage instrumentation when
// appropriate, and possibly adding additional deps where needed.
export function prepare_for_coverage_build(s: &modload::Loader, pkgs: [&Package]) {
    let mutable match: [(&modload::Loader, &Package) -> boolean] = nil
    let match_main_mod_and_command_line = function(_: &modload::Loader, p: &Package) -> boolean {
        return p.internal.cmdline_files or p.internal.cmdline_pkg or ((p.package_public.module != nil) and p.package_public.module.main)
    }
    if cfg::build_cover_pkg.length() != 0 {
        match = [(&modload::Loader, &Package) -> boolean]::with_length(cfg::build_cover_pkg.length())
        for i in 0..<cfg::build_cover_pkg.length() {
            match[i] = match_package(cfg::build_cover_pkg[i], base::cwd())
        }
    } else {
        match = [(&modload::Loader, &Package) -> boolean] { match_main_mod_and_command_line }
    }
    select_cover_packages(s, package_list(pkgs), match, "build")
}

//x:linkname select_cover_packages cmd/go/internal/load.SelectCoverPackages
export function select_cover_packages(s: &modload::Loader, roots: [&Package], match: [(&modload::Loader, &Package) -> boolean], op: string) -> [&Package] {
    let mutable warntag: string = ""
    let mutable include_main: boolean = false
    when op is {
        "build" => {
            warntag = "built"
            include_main = true
        }
        "test" => {
            warntag = "tested"
        }
        _ => {
            panic("internal error, bad mode passed to SelectCoverPackages")
        }
    }
    let mutable covered = [&Package]::with_length(0)
    let matched = [boolean]::with_length(match.length())
    for p in roots {
        let mutable have_match = false
        for i in 0..<match.length() {
            if match[i](s, p) {
                matched[i] = true
                have_match = true
            }
        }
        if not have_match {
            continue
        }
        if p.package_public.import_path == "unsafe" {
            continue
        }
        if (p.package_public.go_files.length() + p.package_public.cx_files.length()) == 0 {
            continue
        }
        if (cfg::build_cover_mode == "atomic") and p.package_public.standard and ((p.package_public.import_path == "sync/atomic") or (p.package_public.import_path == "internal/runtime/atomic")) {
            continue
        }
        let mutable cmode = cfg::build_cover_mode
        if cfg::build_race and p.package_public.standard and objabi::lookup_pkg_special(p.package_public.import_path).runtime {
            cmode = "regonly"
        }
        if include_main and (p.package_public.name == "main") and not have_match {
            have_match = true
            cmode = "regonly"
        }
        p.internal.cover.mode = cmode
        covered = covered.appending(p)
        if cfg::build_cover_mode == "atomic" {
            ensure_import(s, p, "sync/atomic")
        }
    }
    for i_inner in 0..<cfg::build_cover_pkg.length() {
        if not matched[i_inner] {
            fmt::fprintf(os::stderr, "warning: no packages being %s depend on matches for pattern %s\n", warntag, cfg::build_cover_pkg[i_inner])
        }
    }
    return covered
}
