// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file contains the exported entry points for invoking the parser.

// X 0.0.3 — src/x/parser/interface.x
module parser

import bytes
import errors
import x.ast
import x.token
import io
import io.fs
import os
import path.filepath
import strings

// If src != nil, readSource converts src to a [byte] if possible;
// otherwise it returns an error. If src == nil, readSource returns
// the result of reading the file specified by filename.
function read_source(filename: string, src: any) -> ([byte], Error) {
    if src != nil {
        when src is type {
            string as s => {
                return (s as [byte], nil)
            }
            [byte] as s => {
                return (s, nil)
            }
            &bytes::Buffer as s => {
                if s != nil {
                    return (s.bytes(), nil)
                }
            }
            io::Reader as s => {
                return io::read_all(s)
            }
        }
        return (nil, errors::new("invalid source"))
    }
    return os::read_file(filename)
}

// A Mode value is a set of flags (or 0).
// They control the amount of source code parsed and other optional
// parser functionality.
export newtype Mode = uint

export const PACKAGE_CLAUSE_ONLY: Mode = 1

export const IMPORTS_ONLY: Mode = 2

export const PARSE_COMMENTS: Mode = 4

export const TRACE: Mode = 8

export const DECLARATION_ERRORS: Mode = 16

export const SPURIOUS_ERRORS: Mode = 32

export const SKIP_OBJECT_RESOLUTION: Mode = 64

export const ALL_ERRORS = SPURIOUS_ERRORS

// parse_file parses the source code of a single Go source file and returns
// the corresponding `ast::File` node. The source code may be provided via
// the filename of the source file, or via the src parameter.
// If src != nil, ParseFile parses the source from src and the filename is
// only used when recording position information. The type of the argument
// for the src parameter must be string, [byte], or `io::Reader`.
// If src == nil, ParseFile parses the file specified by filename.
// The mode parameter controls the amount of source text parsed and
// other optional parser functionality. If the `SKIP_OBJECT_RESOLUTION`
// mode bit is set (recommended), the object resolution phase of
// parsing will be skipped, causing File.Scope, File.Unresolved, and
// all Ident.Obj fields to be nil. Those fields are deprecated; see
// `ast::Object` for details.
// Position information is recorded in the file set fset, which must not be
// nil.
// If the source couldn't be read, the returned AST is nil and the error
// indicates the specific failure. If the source was read but syntax
// errors were found, the result is a partial AST (with `ast::BAD`* nodes
// representing the fragments of erroneous source code). Multiple errors
// are returned via a scanner.ErrorList which is sorted by source position.
export function parse_file(mutable fset: &token::FileSet, filename: string, src: any, mode: Mode) -> (mutable f: &ast::File, mutable err: Error) {
    if fset == nil {
        panic("parser.ParseFile: no token.FileSet provided (fset == nil)")
    }
    let (text, _re_0_1) = read_source(filename, src)
    err = _re_0_1
    if err != nil {
        return (nil, err)
    }
    let mutable file = fset.add_file(filename, -1, text.length())
    let mutable p = Parser {}
    defer function() {
        {
            let e = recover()
            if e != nil {
                let (bail, ok) = try_as<Bailout>(e)
                if not ok {
                    panic(e)
                } else if bail.msg != "" {
                    p.errors.add(p.file.position(bail.pos), bail.msg)
                }
            }
        }
        if f == nil {
            f = &ast::File { name: &ast::Ident {}, scope: ast::new_scope(nil) }
        }
        f.file_start = file.base() as token::Pos
        f.file_end = file.end()
        p.errors.sort()
        err = p.errors.err()
    }()
    p.init(file, text, mode)
    f = p.parse_file()
    return
}

// parse_dir calls `parse_file` for all files with names ending in ".x" in the
// directory specified by path and returns a map of package name -> package
// AST with all the packages found.
// If filter != nil, only the files with `fs::FileInfo` entries passing through
// the filter (and ending in ".x") are considered. The mode bits are passed
// to `parse_file` unchanged. Position information is recorded in fset, which
// must not be nil.
// If the directory couldn't be read, a nil map and the respective error are
// returned. If a parse error occurred, a non-nil but incomplete map and the
// first error encountered are returned.
// Deprecated: ParseDir does not consider build tags when associating
// files with packages. For precise information about the relationship
// between packages and files, use golang.org/x/tools/go/packages,
// which can also optionally parse and type-check the files too.
export function parse_dir(fset: &token::FileSet, path: string, filter: (fs::FileInfo) -> boolean, mode: Mode) -> ({string: &ast::Package}, Error) {
    let mutable pkgs: {string: &ast::Package} = nil
    let mutable first: Error = nil
    let (list, err) = os::read_dir(path)
    if err != nil {
        return (nil, err)
    }
    pkgs = ({string: &ast::Package})::new()
    for d in list {
        if d.is_dir() or not strings::has_suffix(d.name(), ".x") {
            continue
        }
        if filter != nil {
            let (info, err) = d.info()
            if err != nil {
                return (nil, err)
            }
            if not filter(info) {
                continue
            }
        }
        let filename = filepath::join(path, d.name())
        {
            let (src, err) = parse_file(fset, filename, nil, mode)
            if err == nil {
                let name = src.name.name
                let (mutable pkg, found) = pkgs[name]
                if not found {
                    pkg = &ast::Package { name: name, files: ({string: &ast::File})::new() }
                    pkgs[name] = pkg
                }
                pkg.files[filename] = src
            } else if first == nil {
                first = err
            }
        }
    }
    return (pkgs, first)
}

// parse_expr_from is a convenience function for parsing an expression.
// The arguments have the same meaning as for `parse_file`, but the source must
// be a valid Go (type or value) expression. Specifically, fset must not
// be nil.
// If the source couldn't be read, the returned AST is nil and the error
// indicates the specific failure. If the source was read but syntax
// errors were found, the result is a partial AST (with `ast::BAD`* nodes
// representing the fragments of erroneous source code). Multiple errors
// are returned via a scanner.ErrorList which is sorted by source position.
export function parse_expr_from(mutable fset: &token::FileSet, filename: string, src: any, mode: Mode) -> (mutable expr: ast::Expr, mutable err: Error) {
    if fset == nil {
        panic("parser.ParseExprFrom: no token.FileSet provided (fset == nil)")
    }
    let (text, _re_1_1) = read_source(filename, src)
    err = _re_1_1
    if err != nil {
        return (nil, err)
    }
    let mutable p = Parser {}
    defer function() {
        {
            let e = recover()
            if e != nil {
                let (bail, ok) = try_as<Bailout>(e)
                if not ok {
                    panic(e)
                } else if bail.msg != "" {
                    p.errors.add(p.file.position(bail.pos), bail.msg)
                }
            }
        }
        p.errors.sort()
        err = p.errors.err()
    }()
    let file = fset.add_file(filename, -1, text.length())
    p.init(file, text, mode)
    expr = p.parse_rhs()
    if p.tok == token::SEMICOLON and p.lit == "\n" {
        p.next()
    }
    p.expect(token::EOF)
    return
}

// parse_expr is a convenience function for obtaining the AST of an expression x.
// The position information recorded in the AST is undefined. The filename used
// in error messages is the empty string.
// If syntax errors were found, the result is a partial AST (with `ast::BAD`* nodes
// representing the fragments of erroneous source code). Multiple errors are
// returned via a scanner.ErrorList which is sorted by source position.
export function parse_expr(x: string) -> (ast::Expr, Error) {
    return parse_expr_from(token::new_file_set(), "", x as [byte], 0)
}
