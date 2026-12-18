// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/syntax.x
module syntax

import fmt
import io
import os
import strings

// Mode describes the parser mode.
export newtype Mode = uint

// Modes supported by the parser.
export const CHECK_BRANCHES: Mode = 1

// ErrorValue describes a syntax error. Error implements the error interface.
export struct ErrorValue {
    export pos: Pos,
    export msg: string,
}

export function (err: ErrorValue).error() -> string {
    return fmt::sprintf("%s: %s", err.pos, err.msg)
}

// An ErrorHandler is called for each error encountered reading a .go file.
export newtype ErrorHandler = (Error) -> unit

// A Pragma value augments a package, import, const, func, type, or var declaration.
// Its meaning is entirely up to the PragmaHandler,
// except that nil is used to mean “no pragma seen.”
export newtype Pragma = any

// A PragmaHandler is used to process //go: directives while scanning.
// It is passed the current pragma value, which starts out being nil,
// and it returns an updated pragma value.
// The text is the directive, with the "//" prefix stripped.
// The current pragma is saved at each package, import, const, func, type, or var
// declaration, into the File, ImportDecl, ConstDecl, FuncDecl, TypeDecl, or VarDecl node.
// If text is the empty string, the pragma is being returned
// to the handler unused, meaning it appeared before a non-declaration.
// The handler may wish to report an error. In this case, pos is the
// current parser position, not the position of the pragma itself.
// Blank specifies whether the line is blank before the pragma.
export newtype PragmaHandler = (Pos, boolean, string, Pragma) -> Pragma

// parse parses a single Go source file from src and returns the corresponding
// syntax tree. If there are errors, Parse will return the first error found,
// and a possibly partially constructed syntax tree, or nil.
// If errh != nil, it is called with each error encountered, and Parse will
// process as much source as possible. In this case, the returned syntax tree
// is only nil if no correct package clause was found.
// If errh is nil, Parse will terminate immediately upon encountering the first
// error, and the returned syntax tree is nil.
// If pragh != nil, it is called with each pragma encountered.
export function parse(mutable base: &PosBase, src: io::Reader, errh: ErrorHandler, pragh: PragmaHandler, mode: Mode) -> (_: &File, mutable first: Error) {
    defer function() {
        {
            let p = recover()
            if p != nil {
                {
                    let (err, ok) = try_as<ErrorValue>(p)
                    if ok {
                        first = err
                        return
                    }
                }
                panic(p)
            }
        }
    }()
    if base != nil and strings::has_suffix(base.filename(), ".x") {
        return parse_x(base, src, errh, pragh, mode)
    }
    let mutable p = Parser {}
    p.init(base, src, errh, pragh, mode)
    p.scanner.next()
    return (p.file_or_nil(), p.first)
}

// parse_file behaves like Parse but it reads the source from the named file.
export function parse_file(filename: string, errh: ErrorHandler, pragh: PragmaHandler, mode: Mode) -> (&File, Error) {
    let (mutable f, err) = os::open(filename)
    if err != nil {
        if errh != nil {
            errh(err)
        }
        return (nil, err)
    }
    defer f.close()
    return parse(new_file_base(filename), f, errh, pragh, mode)
}
