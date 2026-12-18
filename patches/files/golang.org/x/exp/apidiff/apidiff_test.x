module apidiff

import bufio
import errors
import fmt
import x.ast
import x.importer
import x.parser
import x.token
import x.types
import x.version
import os
import os.exec
import path.filepath
import runtime
import sort
import strings
import testing
import "github.com/google/go-cmp/cmp"
import "golang.org/x/tools/go/packages"
import "golang.org/x/tools/go/packages/packagestest"

// The version to write into the go.mod file used to load the packages being tested.
const TEST_GO_VERSION = "1.24"

export function test_module_changes(t: &testing::T) {
    packagestest::test_all(t, test_module_changes_1)
}

function test_module_changes_1(t: &testing::T, x: packagestest::Exporter) {
    let e = packagestest::export_(t, x, ([packagestest::Module]) { packagestest::Module { name: "example.com/moda", files: ({string: any}) { "foo/foo.go": "package foo\n\nconst Version = 1", "foo/baz/baz.go": "package baz" } }, packagestest::Module { name: "example.com/modb", files: ({string: any}) { "foo/foo.go": "package foo\n\nconst Version = 2\nconst Other = 1", "bar/bar.go": "package bar" } } })
    defer e.cleanup()
    let (a, mutable err) = load_module(t, e.config, "example.com/moda")
    if err != nil {
        t.fatal(err)
    }
    let (b, _tmp) = load_module(t, e.config, "example.com/modb")
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let report = module_changes(a, b)
    if report.changes.length() == 0 {
        t.fatal("expected some changes, but got none")
    }
    let wanti = ([string]) { "./foo.Version: value changed from 1 to 2", "package example.com/moda/foo/baz: removed" }
    sort::strings(wanti)
    let mutable got = report.messages(false)
    sort::strings(got)
    {
        let diff = cmp::diff(wanti, got)
        if diff != "" {
            t.errorf("incompatibles: mismatch (-want, +got)\n%s", diff)
        }
    }
    let wantc = ([string]) { "./foo.Other: added", "package example.com/modb/bar: added" }
    sort::strings(wantc)
    got = report.messages(true)
    sort::strings(got)
    {
        let diff_1 = cmp::diff(wantc, got)
        if diff_1 != "" {
            t.errorf("compatibles: mismatch (-want, +got)\n%s", diff_1)
        }
    }
}

export function test_changes(t: &testing::T) {
    let (testfiles, mutable err) = filepath::glob(filepath::join("testdata", "*.go"))
    if err != nil {
        t.fatal(err)
    }
    for testfile in testfiles {
        let name = strings::trim_suffix(filepath::base(testfile), ".go")
        t.run(name, function(t_1: &testing::T) {
            let dir = filepath::join(t_1.temp_dir(), "go")
            let (wanti, wantc) = split_into_packages(t_1, testfile, dir)
            sort::strings(wanti)
            sort::strings(wantc)
            let (oldpkg, mutable err_1) = load_package(t_1, "apidiff/old", dir)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (newpkg, _tmp) = load_package(t_1, "apidiff/new", dir)
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let report = changes(oldpkg.types, newpkg.types)
            let mutable got = report.messages(false)
            {
                let diff = cmp::diff(wanti, got)
                if diff != "" {
                    t_1.errorf("incompatibles: mismatch (-want, +got)\n%s", diff)
                }
            }
            got = report.messages(true)
            {
                let diff_1 = cmp::diff(wantc, got)
                if diff_1 != "" {
                    t_1.errorf("compatibles: mismatch (-want, +got)\n%s", diff_1)
                }
            }
        })
    }
}

function split_into_packages(t: &testing::T, file: string, dir: string) -> ([string], [string]) {
    let mutable incompatibles: [string] = nil
    let mutable compatibles: [string] = nil
    function() {
        let (f, mutable err) = os::open(file)
        if err != nil {
            t.fatal(err)
        }
        defer f.close()
        {
            let mutable err_1 = os::mkdir_all(filepath::join(dir, "src", "apidiff"), 0700)
            if err_1 != nil {
                t.fatal(err_1)
            }
        }
        let mutable go_ver = TEST_GO_VERSION
        if version::compare(runtime::version(), "go1.27") >= 0 {
            go_ver = "1.27"
        }
        let go_mod = fmt::sprintf("module apidiff\ngo %s\n", go_ver)
        {
            let mutable err_2 = os::write_file(filepath::join(dir, "src", "apidiff", "go.mod"), (go_mod as [byte]), 0600)
            if err_2 != nil {
                t.fatal(err_2)
            }
        }
        let oldd = filepath::join(dir, "src/apidiff/old")
        let newd = filepath::join(dir, "src/apidiff/new")
        {
            let mutable err_3 = os::mkdir_all(oldd, 0700)
            if err_3 != nil {
                t.fatal(err_3)
            }
        }
        {
            let mutable err_4 = os::mkdir(newd, 0700)
            if (err_4 != nil) and not os::is_exist(err_4) {
                t.fatal(err_4)
            }
        }
        let (oldf, _tmp) = os::create(filepath::join(oldd, "old.go"))
        err = _tmp
        if err != nil {
            t.fatal(err)
        }
        defer function() {
            {
                let err_5 = oldf.close()
                if err_5 != nil {
                    t.fatal(err_5)
                }
            }
        }()
        let (newf, _tmp_1) = os::create(filepath::join(newd, "new.go"))
        err = _tmp_1
        if err != nil {
            t.fatal(err)
        }
        defer function() {
            {
                let err_6 = newf.close()
                if err_6 != nil {
                    t.fatal(err_6)
                }
            }
        }()
        let wl = function(f_1: &os::File, line: string) {
            {
                let (_, err_7) = fmt::fprintln(f_1, line)
                if err_7 != nil {
                    t.fatal(err_7)
                }
            }
        }
        let write_both = function(line_1: string) {
            wl(oldf, line_1)
            wl(newf, line_1)
        }
        let mutable writeln = write_both
        let s = bufio::new_scanner(f)
        while s.scan() {
            let line_2 = s.text()
            let tl = strings::trim_space(line_2)
            when {
                (tl == "// old") => {
                    writeln = function(line_3: string) {
                        wl(oldf, line_3)
                    }
                }
                (tl == "// new") => {
                    writeln = function(line_4: string) {
                        wl(newf, line_4)
                    }
                }
                (tl == "// both") => {
                    writeln = write_both
                }
                strings::has_prefix(tl, "// i ") => {
                    incompatibles = incompatibles.appending(strings::trim_space(tl[4..]))
                }
                strings::has_prefix(tl, "// c ") => {
                    compatibles = compatibles.appending(strings::trim_space(tl[4..]))
                }
                _ => {
                    writeln(line_2)
                }
            }
        }
        if s.err() != nil {
            t.fatal(s.err())
        }
        return
    }()
    return (incompatibles, compatibles)
}

// Copied from cmd/apidiff/main.go.
function load_module(t: &testing::T, mutable cfg: &packages::Config, module_path: string) -> (&Module, Error) {
    needs_go_packages(t)
    cfg.mode = cfg.mode | packages::LOAD_TYPES
    let (loaded, err) = packages::load(cfg, fmt::sprintf("%s/...", module_path))
    if err != nil {
        return (nil, err)
    }
    if loaded.length() == 0 {
        return (nil, fmt::errorf("found no packages for module %s", module_path))
    }
    let mutable tpkgs: [&types::Package] = nil
    let mutable errs: [Error] = nil
    for p in loaded {
        if p.errors.length() > 0 {
            for e in p.errors {
                errs = errs.appending(e)
            }
            continue
        }
        tpkgs = tpkgs.appending(p.types)
    }
    if errs.length() > 0 {
        return (nil, errors::join(errs...))
    }
    return (&Module { path: module_path, packages: tpkgs }, nil)
}

function load_package(t: &testing::T, import_path: string, go_path: string) -> (&packages::Package, Error) {
    needs_go_packages(t)
    let mutable cfg = &packages::Config { mode: packages::LOAD_TYPES }
    if go_path != "" {
        cfg.env = os::environ().appending("GOPATH=" + go_path)
        cfg.dir = filepath::join(go_path, "src", filepath::from_slash(import_path))
    }
    let (pkgs, err) = packages::load(cfg, import_path)
    if err != nil {
        return (nil, err)
    }
    if pkgs[0].errors.length() > 0 {
        if (version::compare(runtime::version(), "go1.27") < 0) and has_generic_method_syntax_error(pkgs[0].errors) {
            return load_package_with_generic_methods(import_path, cfg.dir)
        }
        return (nil, join_package_errors(pkgs[0].errors))
    }
    return (pkgs[0], nil)
}

function has_generic_method_syntax_error(errs: [packages::ErrorValue]) -> boolean {
    for e in errs {
        if strings::contains(e.msg, "method must have no type parameters") {
            return true
        }
    }
    return false
}

// loadPackageWithGenericMethods parses and type-checks a package containing Go 1.27
// generic methods when running under Go 1.26, whose go/types already supports
// generic methods once TypeParams are attached to the method's ast.FuncDecl.
function load_package_with_generic_methods(import_path: string, dir: string) -> (&packages::Package, Error) {
    let (entries, mutable err) = os::read_dir(dir)
    if err != nil {
        return (nil, err)
    }
    let fset = token::new_file_set()
    let mutable files: [&ast::File] = nil
    for entry in entries {
        if not strings::has_suffix(entry.name(), ".go") {
            continue
        }
        let filename = filepath::join(dir, entry.name())
        let (src, mutable err_1) = os::read_file(filename)
        if err_1 != nil {
            return (nil, err_1)
        }
        let (f1, _) = parser::parse_file(fset, filename, src, parser::ALL_ERRORS)
        if f1 == nil {
            return (nil, fmt::errorf("failed to parse %s", filename))
        }
        let mutable src_no_recv = (nil as [byte]).extend(src)
        let base = fset.file(f1.pos()).base()
        for decl in f1.decls {
            {
                let (mutable fdecl, ok) = try_as<&ast::FuncDecl>(decl)
                if ok and (fdecl.recv != nil) {
                    let start = (fdecl.recv.pos() as integer) - base
                    let end = (fdecl.recv.end() as integer) - base
                    {
                        let mutable i = start
                        while i < end {
                            if src_no_recv[i] != '\n' {
                                src_no_recv[i] = ' '
                            }
                            i += 1
                        }
                    }
                }
            }
        }
        let (f2, _tmp) = parser::parse_file(token::new_file_set(), filename, src_no_recv, 0)
        err_1 = _tmp
        if err_1 != nil {
            return (nil, err_1)
        }
        for (i_1, decl_1) in f1.decls {
            {
                let (mutable fdecl_1, ok_1) = try_as<&ast::FuncDecl>(decl_1)
                if ok_1 and (fdecl_1.recv != nil) {
                    fdecl_1.type.type_params = assert_as<&ast::FuncDecl>(f2.decls[i_1]).type.type_params
                }
            }
        }
        files = files.appending(f1)
    }
    let mutable type_errs: [Error] = nil
    let conf = types::Config { importer: importer::default(), error: function(err_2: Error) {
        if strings::contains(err_2.error(), "methods cannot have type parameters") {
            return
        }
        type_errs = type_errs.appending(err_2)
    } }
    let (tpkg, _) = conf.check(import_path, fset, files, nil)
    if type_errs.length() > 0 {
        return (nil, errors::join(type_errs...))
    }
    return (&packages::Package { types: tpkg }, nil)
}

function join_package_errors(errs: [packages::ErrorValue]) -> Error {
    let mutable list = ([Error])::with_length(errs.length())
    for i in 0..<errs.length() {
        list[i] = errs[i]
    }
    return errors::join(list...)
}

export function test_exported_fields(t: &testing::T) {
    t.skip("requires Go package sources via go list; translated module has x.mod and .x files")
    let (pkg, err) = load_package(t, "golang.org/x/exp/apidiff/testdata/exported_fields", "")
    if err != nil {
        t.fatal(err)
    }
    let typeof = function(name: string) -> types::Type {
        return pkg.types.scope().lookup(name).type()
    }
    let s = typeof("S")
    let su = assert_as<&types::Struct>(assert_as<&types::Named>(s).underlying())
    let ef = exported_selectable_fields(su)
    let wants = ([struct { name: string, typ: types::Type }]) { struct { name: string, typ: types::Type } { name: "A1", typ: typeof("A1") }, struct { name: string, typ: types::Type } { name: "D", typ: types::typ[types::BOOL] }, struct { name: string, typ: types::Type } { name: "E", typ: types::typ[types::INT] }, struct { name: string, typ: types::Type } { name: "F", typ: typeof("F") }, struct { name: string, typ: types::Type } { name: "S", typ: types::new_pointer(s) } }
    {
        let (got, want) = (ef.length(), wants.length())
        if got != want {
            t.errorf("got %d fields, want %d\n%+v", got, want, ef)
        }
    }
    for w in wants {
        {
            let got_1 = ef[w.name]
            if (got_1 != nil) and not types::identical(got_1.type(), w.typ) {
                t.errorf("%s: got %v, want %v", w.name, got_1.type(), w.typ)
            }
        }
    }
}

// needsGoPackages skips t if the go/packages driver (or 'go' tool) implied by
// the current process environment is not present in the path.
//
// Copied and adapted from golang.org/x/tools/internal/testenv.
function needs_go_packages(t: &testing::T) {
    t.helper()
    let mutable tool = os::getenv("GOPACKAGESDRIVER")
    when tool is {
        "off" => {
            tool = "go"
        }
        "" => {
            {
                let (_, err) = exec::look_path("gopackagesdriver")
                if err == nil {
                    tool = "gopackagesdriver"
                } else {
                    tool = "go"
                }
            }
        }
    }
    needs_tool(t, tool)
}

// needsTool skips t if the named tool is not present in the path.
//
// Copied and adapted from golang.org/x/tools/internal/testenv.
function needs_tool(t: &testing::T, tool: string) {
    let (_, err) = exec::look_path(tool)
    if err == nil {
        return
    }
    t.helper()
    if allow_missing_tool(tool) {
        t.skipf("skipping because %s tool not available: %v", tool, err)
    } else {
        t.fatalf("%s tool not available: %v", tool, err)
    }
}

function allow_missing_tool(tool: string) -> boolean {
    if runtime::GOOS == "android" {
        return true
    }
    if (tool == "go") and (os::getenv("GO_BUILDER_NAME") == "illumos-amd64-joyent") {
        return true
    }
    return not package_main_is_devel()
}

// packageMainIsDevel reports whether the module containing package main
// is a development version (if module information is available).
//
// Builds in GOPATH mode and builds that lack module information are assumed to
// be development versions.
let package_main_is_devel = function() -> boolean {
    return true
}
