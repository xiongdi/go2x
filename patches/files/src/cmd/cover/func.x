// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements the visitor that computes the (line, column)-(line-column) range for each function.

// X 0.0.3 — src/cmd/cover/func.x
module main

import bufio
import bytes
import encoding.json
import errors
import fmt
import x.ast
import x.parser
import x.token
import io
import os
import os.exec
import path
import path.filepath
import runtime
import strings
import text.tabwriter
import "golang.org/x/tools/cover"

function func_output(profile: string, output_file: string) -> Error {
    let (profiles, mutable err) = cover::parse_profiles(profile)
    if err != nil {
        return err
    }
    let (dirs, _re_0_1) = find_pkgs(profiles)
    err = _re_0_1
    if err != nil {
        return err
    }
    let mutable out: &bufio::Writer = nil
    if output_file == "" {
        out = bufio::new_writer(os::stdout)
    } else {
        let (mutable fd, err) = os::create(output_file)
        if err != nil {
            return err
        }
        defer fd.close()
        out = bufio::new_writer(fd)
    }
    defer out.flush()
    let mutable tabber = tabwriter::new_writer(out, 1, 8, 1, '\t', 0)
    defer tabber.flush()
    let mutable total: int64 = 0
    let mutable covered: int64 = 0
    for profile in profiles {
        let fn = profile.file_name
        let (file, mutable err) = find_file(dirs, fn)
        if err != nil {
            return err
        }
        let (funcs, _re_1_1) = find_funcs(file)
        err = _re_1_1
        if err != nil {
            return err
        }
        for f in funcs {
            let (c, t) = f.coverage(profile)
            fmt::fprintf(tabber, "%s:%d:\t%s\t%.1f%%\n", fn, f.start_line, f.name, percent(c, t))
            total += t
            covered += c
        }
    }
    fmt::fprintf(tabber, "total:\t(statements)\t%.1f%%\n", percent(covered, total))
    return nil
}

// find_funcs parses the file and returns a slice of FuncExtent descriptors.
function find_funcs(name: string) -> ([&FuncExtent], Error) {
    if strings::has_suffix(name, ".x") {
        let (funcs, errmsg) = find_x_funcs(name)
        if errmsg != "" {
            return (nil, errors::new(errmsg))
        }
        return (funcs, nil)
    }
    let fset = token::new_file_set()
    let (parsed_file, err) = parser::parse_file(fset, name, nil, parser::SKIP_OBJECT_RESOLUTION)
    if err != nil {
        return (nil, err)
    }
    let visitor = &FuncVisitor { fset: fset, name: name, ast_file: parsed_file }
    ast::walk(visitor, visitor.ast_file)
    return (visitor.funcs, nil)
}

// FuncExtent describes a function's extent in the source by file and position.
export struct FuncExtent {
    name: string,
    start_line: integer,
    start_col: integer,
    end_line: integer,
    end_col: integer,
}

// FuncVisitor implements the visitor that builds the function position list for a file.
export struct FuncVisitor {
    fset: &token::FileSet,
    name: string,
    ast_file: &ast::File,
    funcs: [&FuncExtent],
}

// FuncVisitor.visit implements the ast.Visitor interface.
export function (mutable v: &FuncVisitor).visit(node: ast::Node) -> ast::Visitor {
    when node is type {
        &ast::FuncDecl as n => {
            if n.body == nil {
                break
            }
            let start = v.fset.position(n.pos())
            let end = v.fset.position(n.end())
            let fe = &FuncExtent {
                name: n.name.name,
                start_line: start.line,
                start_col: start.column,
                end_line: end.line,
                end_col: end.column,
            }
            v.funcs = v.funcs.appending(fe)
        }
    }
    return v
}

// FuncExtent.coverage returns the fraction of the statements in the function that were covered, as a numerator and denominator.
function (f: &FuncExtent).coverage(profile: &cover::Profile) -> (int64, int64) {
    let mutable covered: int64 = 0
    let mutable total: int64 = 0
    for b in profile.blocks {
        if b.start_line > f.end_line or (b.start_line == f.end_line and b.start_col >= f.end_col) {
            break
        }
        if b.end_line < f.start_line or (b.end_line == f.start_line and b.end_col <= f.start_col) {
            continue
        }
        total += b.num_stmt as int64
        if b.count > 0 {
            covered += b.num_stmt as int64
        }
    }
    return (covered, total)
}

// Pkg describes a single package, compatible with the JSON output from 'go list'; see 'go help list'.
export struct Pkg {
    export import_path: string `json:"import_path"`,
    export dir: string `json:"dir"`,
    export error: &struct { export err: string `json:"err"` } `json:"error"`,
}

function find_pkgs(profiles: [&cover::Profile]) -> ({string: &Pkg}, Error) {
    let mutable pkgs = ({string: &Pkg})::new()
    let mutable list: [string] = nil
    for profile in profiles {
        if strings::has_prefix(profile.file_name, ".") or filepath::is_abs(profile.file_name) {
            continue
        }
        let pkg = path::dir(profile.file_name)
        {
            let (_, ok) = pkgs[pkg]
            if not ok {
                pkgs[pkg] = nil
                list = list.appending(pkg)
            }
        }
    }
    if list.length() == 0 {
        return (pkgs, nil)
    }
    let go_tool = filepath::join(runtime::goroot(), "bin/x")
    let mutable cmd = exec::command(go_tool, ([string]) { "list", "-e", "-json" }.extend(list)...)
    let mutable stderr = bytes::Buffer {}
    cmd.stderr = &stderr
    let (stdout, err) = cmd.output()
    if err != nil {
        return (nil, fmt::errorf("cannot run go list: %v\n%s", err, stderr.bytes()))
    }
    let mutable dec = json::new_decoder(bytes::new_reader(stdout))
    loop {
        let mutable pkg = Pkg {}
        let err = dec.decode(&pkg)
        if err == io::eof {
            break
        }
        if err != nil {
            return (nil, fmt::errorf("decoding go list json: %v", err))
        }
        pkgs[pkg.import_path] = &pkg
    }
    return (pkgs, nil)
}

// find_file finds the location of the named file in GOROOT, GOPATH etc.
function find_file(pkgs: {string: &Pkg}, file: string) -> (string, Error) {
    if strings::has_prefix(file, ".") or filepath::is_abs(file) {
        return (file, nil)
    }
    let pkg = pkgs[path::dir(file)]
    if pkg != nil {
        if pkg.dir != "" {
            return (filepath::join(pkg.dir, path::base(file)), nil)
        }
        if pkg.error != nil {
            return ("", errors::new(pkg.error.err))
        }
    }
    return ("", fmt::errorf("did not find package for %s in go list output", file))
}

function percent(covered: int64, mutable total: int64) -> float {
    if total == 0 {
        total = 1
    }
    return 100.0 * (covered as float) / (total as float)
}
