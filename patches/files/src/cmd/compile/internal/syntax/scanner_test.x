// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/scanner_test.x
module syntax

import bytes
import fmt
import os
import strings
import testing

// errh is a default error handler for basic tests.
function errh(line: uint, col: uint, msg: string) {
    panic(fmt::sprintf("%d:%d: %s", line, col, msg))
}

// Don't bother with other tests if TestSmoke doesn't pass.
export function test_smoke(mutable t: &testing::T) {
    const SRC = "if (+foo\t+=..123/***/0.9_0e-0i'a'`raw`\"string\"..f;//$"
    let tokens: [Token_inner] = [
        IF, LPAREN, OPERATOR, NAME, ASSIGN_OP, DOT, LITERAL, LITERAL, LITERAL, LITERAL, LITERAL,
        DOT, DOT, NAME, SEMI, EOF
    ]
    let mutable got = Scanner {}
    got.init(strings::new_reader(SRC), errh, 0)
    for want in tokens {
        got.next()
        if got.tok != want {
            t.errorf("%d:%d: got %s; want %s", got.line, got.col, got.tok, want)
            continue
        }
    }
}

// Once TestSmoke passes, run TestTokens next.
export function test_tokens(mutable t: &testing::T) {
    let mutable got = Scanner {}
    for want in sample_tokens {
        got.init(strings::new_reader(want.src), function(line: uint, col: uint, msg: string) {
            t.errorf("%s:%d:%d: %s", want.src, line, col, msg)
        }, 0)
        got.next()
        if got.tok != want.tok {
            t.errorf("%s: got %s; want %s", want.src, got.tok, want.tok)
            continue
        }
        if (got.tok == NAME or got.tok == LITERAL) and got.lit != want.src {
            t.errorf("%s: got %q; want %q", want.src, got.lit, want.src)
        }
    }
}

export function test_scanner(mutable t: &testing::T) {
    t.skip("default source parser.x is X source; scanner test requires Go syntax")
    if testing::short() {
        t.skip("skipping test in short mode")
    }
    let filename = *src_
    let (mutable src, err) = os::open(filename)
    if err != nil {
        t.fatal(err)
    }
    defer src.close()
    let mutable s = Scanner {}
    s.init(src, errh, 0)
    loop {
        s.next()
        if s.tok == EOF {
            break
        }
        if not testing::verbose() {
            continue
        }
        when s.tok is {
            NAME | LITERAL => {
                fmt::printf("%s:%d:%d: %s => %s\n", filename, s.line, s.col, s.tok, s.lit)
            }
            OPERATOR => {
                fmt::printf("%s:%d:%d: %s => %s (prec = %d)\n", filename, s.line, s.col, s.tok, s.op, s.prec)
            }
            _ => {
                fmt::printf("%s:%d:%d: %s\n", filename, s.line, s.col, s.tok)
            }
        }
    }
}

export function test_embedded_tokens(mutable t: &testing::T) {
    let mutable buf = bytes::Buffer {}
    for (i, s) in sample_tokens {
        buf.write_string("\t\t\t\t"[..<i & 3])
        buf.write_string(s.src)
        buf.write_string("        "[..<i & 7])
        fmt::fprintf(&buf, "/*line foo:%d */ // bar\n", i)
    }
    let mutable got = Scanner {}
    let mutable src: string = ""
    got.init(&buf, function(line: uint, col: uint, msg: string) {
        t.fatalf("%s:%d:%d: %s", src, line, col, msg)
    }, 0)
    got.next()
    for (i, want) in sample_tokens {
        src = want.src
        let mutable nlsemi = false
        if got.line - LINEBASE != i as uint {
            t.errorf("%s: got line %d; want %d", src, got.line - LINEBASE, i)
        }
        if got.tok != want.tok {
            t.errorf("%s: got tok %s; want %s", src, got.tok, want.tok)
            continue
        }
        when want.tok is {
            SEMI => {
                if got.lit != "semicolon" {
                    t.errorf("%s: got %s; want semicolon", src, got.lit)
                }
            }
            NAME | LITERAL => {
                if got.lit != want.src {
                    t.errorf("%s: got lit %q; want %q", src, got.lit, want.src)
                    continue
                }
                nlsemi = true
            }
            OPERATOR | ASSIGN_OP | INC_OP => {
                if got.op != want.op {
                    t.errorf("%s: got op %s; want %s", src, got.op, want.op)
                    continue
                }
                if got.prec != want.prec {
                    t.errorf("%s: got prec %d; want %d", src, got.prec, want.prec)
                    continue
                }
                nlsemi = want.tok == INC_OP
            }
            RPAREN | RBRACK | RBRACE | BREAK_inner | CONTINUE_inner | FALLTHROUGH_inner | RETURN => {
                nlsemi = true
            }
        }
        if nlsemi {
            got.next()
            if got.tok != SEMI {
                t.errorf("%s: got tok %s; want ;", src, got.tok)
                continue
            }
            if got.lit != "newline" {
                t.errorf("%s: got %s; want newline", src, got.lit)
            }
        }
        got.next()
    }
    if got.tok != EOF {
        t.errorf("got %q; want _EOF", got.tok)
    }
}

let sample_tokens = ([struct { tok: Token_inner, src: string, op: Operator, prec: integer }; 133]) { struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "x", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "X123", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "foo", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "Foo123", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "foo_bar", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "_", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "_foobar", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "a۰۱۸", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "foo६४", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: NAME,
    src: "bar９８７６",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "ŝ", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: NAME, src: "ŝfoo", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "12345", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "123456789012345678890123456789012345678890",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "01234567", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "0_1_234_567",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0X0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "0xcafebabe",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "0x_cafe_babe",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0O0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0o000", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0o_000", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0B1", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "0b01100110",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "0b_0110_0110",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0.", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0.e0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0.e-1", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0.e+123", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: ".0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: ".0E00", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: ".0E-0123", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: ".0E+12345678901234567890",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: ".45e1", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "3.14159265",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e0", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e+100", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e-100", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "2.71828e-1000",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "012345678901234567889i",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "123456789012345678890i",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "0.i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: ".0i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "3.14159265i",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e0i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e+100i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "1e-100i", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "2.71828e-1000i",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "'a'", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "'\\000'", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "'\\xFF'", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "'\\uff16'", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "'\\U0000ff16'",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "`foobar`", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: LITERAL,
    src: "`foo\tbar`",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LITERAL, src: "`\r`", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: OPERATOR, src: "!", op: NOT, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: OPERATOR, src: "~", op: TILDE, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "||",
    op: OR_OR,
    prec: PREC_OR_OR,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "&&",
    op: AND_AND,
    prec: PREC_AND_AND,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "==",
    op: EQL,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "!=",
    op: NEQ,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "<",
    op: LSS,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "<=",
    op: LEQ,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: ">",
    op: GTR,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: ">=",
    op: GEQ,
    prec: PREC_CMP,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "+",
    op: ADD,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "-",
    op: SUB,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "|",
    op: OR,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "^",
    op: XOR,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: STAR, src: "*", op: MUL, prec: PREC_MUL }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "/",
    op: DIV,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "%",
    op: REM,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "&",
    op: AND,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "&^",
    op: AND_NOT,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: "<<",
    op: SHL,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: OPERATOR,
    src: ">>",
    op: SHR,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "+=",
    op: ADD,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "-=",
    op: SUB,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "|=",
    op: OR,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "^=",
    op: XOR,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "*=",
    op: MUL,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "/=",
    op: DIV,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "%=",
    op: REM,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "&=",
    op: AND,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "&^=",
    op: AND_NOT,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: "<<=",
    op: SHL,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: ASSIGN_OP,
    src: ">>=",
    op: SHR,
    prec: PREC_MUL,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: INC_OP,
    src: "++",
    op: ADD,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: INC_OP,
    src: "--",
    op: SUB,
    prec: PREC_ADD,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: ASSIGN, src: "=", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: DEFINE, src: ":=", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: ARROW, src: "<-", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LPAREN, src: "(", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LBRACK, src: "[", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: LBRACE, src: "{", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: RPAREN, src: ")", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: RBRACK, src: "]", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: RBRACE, src: "}", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: COMMA, src: ",", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: SEMI, src: ";", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: COLON, src: ":", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: DOT, src: ".", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: DOT_DOT_DOT, src: "...", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: BREAK_inner, src: "break", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: CASE, src: "case", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: CHAN, src: "chan", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: CONST, src: "const", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: CONTINUE_inner,
    src: "continue",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: DEFAULT, src: "default", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: DEFER_inner, src: "defer", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: ELSE, src: "else", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: FALLTHROUGH_inner,
    src: "fallthrough",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: FOR, src: "for", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: FUNC, src: "func", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: GO_inner, src: "go", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: GOTO_inner, src: "goto", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: IF, src: "if", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: IMPORT, src: "import", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } {
    tok: INTERFACE,
    src: "interface",
    op: 0,
    prec: 0,
}, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: MAP, src: "map", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: PACKAGE, src: "package", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: RANGE, src: "range", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: RETURN, src: "return", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: SELECT, src: "select", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: STRUCT, src: "struct", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: SWITCH, src: "switch", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: TYPE, src: "type", op: 0, prec: 0 }, struct { tok: Token_inner, src: string, op: Operator, prec: integer } { tok: VAR, src: "var", op: 0, prec: 0 } }

export function test_comments(mutable t: &testing::T) {
    struct Comment {
        line: uint,
        col: uint,
        text: string,
    }
    for test in (([struct { src: string, want: Comment }]) { struct { src: string, want: Comment } { src: "no comment here", want: Comment { line: 0, col: 0, text: "" } }, struct { src: string, want: Comment } { src: " /", want: Comment { line: 0, col: 0, text: "" } }, struct { src: string, want: Comment } { src: "\n /*/", want: Comment { line: 0, col: 0, text: "" } }, struct { src: string, want: Comment } { src: "// line comment\n", want: Comment { line: 0, col: 0, text: "// line comment" } }, struct { src: string, want: Comment } { src: "package p // line comment\n", want: Comment { line: 0, col: 10, text: "// line comment" } }, struct { src: string, want: Comment } { src: "//\n//\n\t// want this one\r\n", want: Comment { line: 2, col: 1, text: "// want this one\r" } }, struct { src: string, want: Comment } { src: "\n\n//\n", want: Comment { line: 2, col: 0, text: "//" } }, struct { src: string, want: Comment } { src: "//", want: Comment { line: 0, col: 0, text: "//" } }, struct { src: string, want: Comment } { src: "123/* regular comment */", want: Comment { line: 0, col: 3, text: "/* regular comment */" } }, struct { src: string, want: Comment } { src: "package p /* regular comment", want: Comment { line: 0, col: 0, text: "" } }, struct { src: string, want: Comment } { src: "\n\n\n/*\n*//* want this one */", want: Comment { line: 4, col: 2, text: "/* want this one */" } }, struct { src: string, want: Comment } { src: "\n\n/**/", want: Comment { line: 2, col: 0, text: "/**/" } }, struct { src: string, want: Comment } { src: "/*", want: Comment { line: 0, col: 0, text: "" } } }) {
        let mutable s = Scanner {}
        let mutable got = Comment {}
        s.init(strings::new_reader(test.src), function(line: uint, col: uint, msg: string) {
            if msg[0] != '/' {
                if msg != "comment not terminated" {
                    t.errorf("%q: %s", test.src, msg)
                }
                return
            }
            got = Comment { line: line - LINEBASE, col: col - COLBASE, text: msg }
        }, COMMENTS)
        loop {
            s.next()
            if s.tok == EOF {
                break
            }
        }
        let want = test.want
        if got.line != want.line or got.col != want.col {
            t.errorf("%q: got position %d:%d; want %d:%d", test.src, got.line, got.col, want.line, want.col)
        }
        if got.text != want.text {
            t.errorf("%q: got %q; want %q", test.src, got.text, want.text)
        }
    }
}

export function test_numbers(mutable t: &testing::T) {
    for test in (([struct { kind: LitKind, src: string, tokens: string, err: string }]) { struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "0b0", tokens: "0b0", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b1010",
        tokens: "0b1010",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0B1110",
        tokens: "0B1110",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b",
        tokens: "0b",
        err: "binary literal has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b0190",
        tokens: "0b0190",
        err: "invalid digit '9' in binary literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b01a0",
        tokens: "0b01 a0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0b.",
        tokens: "0b.",
        err: "invalid radix point in binary literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0b.1",
        tokens: "0b.1",
        err: "invalid radix point in binary literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0b1.0",
        tokens: "0b1.0",
        err: "invalid radix point in binary literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0b1e10",
        tokens: "0b1e10",
        err: "'e' exponent requires decimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0b1P-1",
        tokens: "0b1P-1",
        err: "'P' exponent requires hexadecimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0b10i",
        tokens: "0b10i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0b10.0i",
        tokens: "0b10.0i",
        err: "invalid radix point in binary literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "0o0", tokens: "0o0", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o1234",
        tokens: "0o1234",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0O1234",
        tokens: "0O1234",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o",
        tokens: "0o",
        err: "octal literal has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o8123",
        tokens: "0o8123",
        err: "invalid digit '8' in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o1293",
        tokens: "0o1293",
        err: "invalid digit '9' in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o12a3",
        tokens: "0o12 a3",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0o.",
        tokens: "0o.",
        err: "invalid radix point in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0o.2",
        tokens: "0o.2",
        err: "invalid radix point in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0o1.2",
        tokens: "0o1.2",
        err: "invalid radix point in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0o1E+2",
        tokens: "0o1E+2",
        err: "'E' exponent requires decimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0o1p10",
        tokens: "0o1p10",
        err: "'p' exponent requires hexadecimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0o10i",
        tokens: "0o10i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0o10e0i",
        tokens: "0o10e0i",
        err: "'e' exponent requires decimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "0", tokens: "0", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0123",
        tokens: "0123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "08123",
        tokens: "08123",
        err: "invalid digit '8' in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "01293",
        tokens: "01293",
        err: "invalid digit '9' in octal literal",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0F.",
        tokens: "0 F .",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0123F.",
        tokens: "0123 F .",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0123456x",
        tokens: "0123456 x",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "1", tokens: "1", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "1234",
        tokens: "1234",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "1f", tokens: "1 f", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: IMAG_LIT, src: "0i", tokens: "0i", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0678i",
        tokens: "0678i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: FLOAT_LIT, src: "0.", tokens: "0.", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "123.",
        tokens: "123.",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0123.",
        tokens: "0123.",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: FLOAT_LIT, src: ".0", tokens: ".0", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: ".123",
        tokens: ".123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: ".0123",
        tokens: ".0123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0.0",
        tokens: "0.0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "123.123",
        tokens: "123.123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0123.0123",
        tokens: "0123.0123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0e0",
        tokens: "0e0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "123e+0",
        tokens: "123e+0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0123E-1",
        tokens: "0123E-1",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0.e+1",
        tokens: "0.e+1",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "123.E-10",
        tokens: "123.E-10",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0123.e123",
        tokens: "0123.e123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: ".0e-1",
        tokens: ".0e-1",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: ".123E+10",
        tokens: ".123E+10",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: ".0123E123",
        tokens: ".0123E123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0.0e1",
        tokens: "0.0e1",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "123.123E-10",
        tokens: "123.123E-10",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0123.0123e+456",
        tokens: "0123.0123e+456",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0e",
        tokens: "0e",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0E+",
        tokens: "0E+",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "1e+f",
        tokens: "1e+ f",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0p0",
        tokens: "0p0",
        err: "'p' exponent requires hexadecimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "1.0P-1",
        tokens: "1.0P-1",
        err: "'P' exponent requires hexadecimal mantissa",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0.i",
        tokens: "0.i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: ".123i",
        tokens: ".123i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "123.123i",
        tokens: "123.123i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "123e+0i",
        tokens: "123e+0i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "123.E-10i",
        tokens: "123.E-10i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: ".123E+10i",
        tokens: ".123E+10i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } { kind: INT_LIT, src: "0x0", tokens: "0x0", err: "" }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0x1234",
        tokens: "0x1234",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0xcafef00d",
        tokens: "0xcafef00d",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0XCAFEF00D",
        tokens: "0XCAFEF00D",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0x",
        tokens: "0x",
        err: "hexadecimal literal has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0x1g",
        tokens: "0x1 g",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0xf00i",
        tokens: "0xf00i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x0p0",
        tokens: "0x0p0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x12efp-123",
        tokens: "0x12efp-123",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0xABCD.p+0",
        tokens: "0xABCD.p+0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x.0189P-0",
        tokens: "0x.0189P-0",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.ffffp+1023",
        tokens: "0x1.ffffp+1023",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x.",
        tokens: "0x.",
        err: "hexadecimal literal has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x0.",
        tokens: "0x0.",
        err: "hexadecimal mantissa requires a 'p' exponent",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x.0",
        tokens: "0x.0",
        err: "hexadecimal mantissa requires a 'p' exponent",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.1",
        tokens: "0x1.1",
        err: "hexadecimal mantissa requires a 'p' exponent",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.1e0",
        tokens: "0x1.1e0",
        err: "hexadecimal mantissa requires a 'p' exponent",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.2gp1a",
        tokens: "0x1.2 gp1a",
        err: "hexadecimal mantissa requires a 'p' exponent",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x0p",
        tokens: "0x0p",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0xeP-",
        tokens: "0xeP-",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1234PAB",
        tokens: "0x1234P AB",
        err: "exponent has no digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.2p1a",
        tokens: "0x1.2p1 a",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "0xf00.bap+12i",
        tokens: "0xf00.bap+12i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b_1000_0001",
        tokens: "0b_1000_0001",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o_600",
        tokens: "0o_600",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0_466",
        tokens: "0_466",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "1_000",
        tokens: "1_000",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "1_000.000_1",
        tokens: "1_000.000_1",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "10e+1_2_3i",
        tokens: "10e+1_2_3i",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0x_f00d",
        tokens: "0x_f00d",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x_f00d.0p1_2",
        tokens: "0x_f00d.0p1_2",
        err: "",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0b__1000",
        tokens: "0b__1000",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0o60___0",
        tokens: "0o60___0",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0466_",
        tokens: "0466_",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "1_.",
        tokens: "1_.",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0._1",
        tokens: "0._1",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "2.7_e0",
        tokens: "2.7_e0",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: IMAG_LIT,
        src: "10e+12_i",
        tokens: "10e+12_i",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: INT_LIT,
        src: "0x___0",
        tokens: "0x___0",
        err: "'_' must separate successive digits",
    }, struct { kind: LitKind, src: string, tokens: string, err: string } {
        kind: FLOAT_LIT,
        src: "0x1.0_p0",
        tokens: "0x1.0_p0",
        err: "'_' must separate successive digits",
    } }) {
        let mutable s = Scanner {}
        let mutable err: string = ""
        s.init(strings::new_reader(test.src), function(_: uint, _: uint, msg: string) {
            if err == "" {
                err = msg
            }
        }, 0)
        for (i, want) in strings::split(test.tokens, " ") {
            err = ""
            s.next()
            if err != "" and not s.bad {
                t.errorf("%q: got error but bad not set", test.src)
            }
            let mutable lit: string = ""
            when s.tok is {
                NAME | LITERAL => {
                    lit = s.lit
                }
                DOT => {
                    lit = "."
                }
            }
            if i == 0 {
                if s.tok != LITERAL or s.kind != test.kind {
                    t.errorf("%q: got token %s (kind = %d); want literal (kind = %d)", test.src, s.tok, s.kind, test.kind)
                }
                if err != test.err {
                    t.errorf("%q: got error %q; want %q", test.src, err, test.err)
                }
            }
            if lit != want {
                t.errorf("%q: got literal %q (%s); want %s", test.src, lit, s.tok, want)
            }
        }
        s.next()
        if s.tok == SEMI {
            s.next()
        }
        if s.tok != EOF {
            t.errorf("%q: got %s; want EOF", test.src, s.tok)
        }
    }
}

export function test_scan_errors(mutable t: &testing::T) {
    for test in (([struct { src: string, err: string, line: uint, col: uint }]) { struct { src: string, err: string, line: uint, col: uint } {
        src: "fo\x00o",
        err: "invalid NUL character",
        line: 0,
        col: 2,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "foo\n\ufeff bar",
        err: "invalid BOM in the middle of the file",
        line: 1,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "foo\n\n\xff    ",
        err: "invalid UTF-8 encoding",
        line: 2,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\u00BD",
        err: "invalid character U+00BD '½' in identifier",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\U0001d736\U0001d737\U0001d738_½",
        err: "invalid character U+00BD '½' in identifier",
        line: 0,
        col: 13,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\U0001d7d8",
        err: "identifier cannot begin with digit U+1D7D8 '𝟘'",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "foo\U0001d7d8_½",
        err: "invalid character U+00BD '½' in identifier",
        line: 0,
        col: 8,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "x + #y",
        err: "invalid character U+0023 '#'",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "foo$bar = 0",
        err: "invalid character U+0024 '$'",
        line: 0,
        col: 3,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "0123456789",
        err: "invalid digit '8' in octal literal",
        line: 0,
        col: 8,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "0123456789. /* foobar",
        err: "comment not terminated",
        line: 0,
        col: 12,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "0123456789e0 /*\nfoobar",
        err: "comment not terminated",
        line: 0,
        col: 13,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "var a, b = 09, 07\n",
        err: "invalid digit '9' in octal literal",
        line: 0,
        col: 12,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "''",
        err: "empty rune literal or unescaped '",
        line: 0,
        col: 1,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\n",
        err: "newline in rune literal",
        line: 0,
        col: 1,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\",
        err: "rune literal not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\'",
        err: "rune literal not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\x",
        err: "rune literal not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\x'",
        err: "invalid character '\\'' in hexadecimal escape",
        line: 0,
        col: 3,
    }, struct { src: string, err: string, line: uint, col: uint } { src: "'\\y'", err: "unknown escape", line: 0, col: 2 }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\x0'",
        err: "invalid character '\\'' in hexadecimal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\00'",
        err: "invalid character '\\'' in octal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\377' /*",
        err: "comment not terminated",
        line: 0,
        col: 7,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\378",
        err: "invalid character '8' in octal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'\\400'",
        err: "octal escape value 256 > 255",
        line: 0,
        col: 5,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'xx",
        err: "rune literal not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "'xx'",
        err: "more than one character in rune literal",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\n   \"foo\n",
        err: "newline in string",
        line: 1,
        col: 7,
    }, struct { src: string, err: string, line: uint, col: uint } { src: "\"", err: "string not terminated", line: 0, col: 0 }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"foo",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } { src: "`", err: "string not terminated", line: 0, col: 0 }, struct { src: string, err: string, line: uint, col: uint } {
        src: "`foo",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "/*/",
        err: "comment not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "/*\n\nfoo",
        err: "comment not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\\"",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\x",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\x\"",
        err: "invalid character '\"' in hexadecimal escape",
        line: 0,
        col: 3,
    }, struct { src: string, err: string, line: uint, col: uint } { src: "\"\\y\"", err: "unknown escape", line: 0, col: 2 }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\x0\"",
        err: "invalid character '\"' in hexadecimal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\00\"",
        err: "invalid character '\"' in octal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\377\" /*",
        err: "comment not terminated",
        line: 0,
        col: 7,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\378\"",
        err: "invalid character '8' in octal escape",
        line: 0,
        col: 4,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\400\"",
        err: "octal escape value 256 > 255",
        line: 0,
        col: 5,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "s := \"foo\\z\"",
        err: "unknown escape",
        line: 0,
        col: 10,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "s := \"foo\\z00\\nbar\"",
        err: "unknown escape",
        line: 0,
        col: 10,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\x",
        err: "string not terminated",
        line: 0,
        col: 0,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "\"\\x\"",
        err: "invalid character '\"' in hexadecimal escape",
        line: 0,
        col: 3,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "var s string = \"\\x\"",
        err: "invalid character '\"' in hexadecimal escape",
        line: 0,
        col: 18,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "return \"\\Uffffffff\"",
        err: "escape is invalid Unicode code point U+FFFFFFFF",
        line: 0,
        col: 18,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "0b.0",
        err: "invalid radix point in binary literal",
        line: 0,
        col: 2,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "0x.p0\n",
        err: "hexadecimal literal has no digits",
        line: 0,
        col: 3,
    }, struct { src: string, err: string, line: uint, col: uint } {
        src: "package p\n\n\xef",
        err: "invalid UTF-8 encoding",
        line: 2,
        col: 0,
    } }) {
        let mutable s = Scanner {}
        let mutable line: uint = 0
        let mutable col: uint = 0
        let mutable err: string = ""
        s.init(strings::new_reader(test.src), function(l: uint, c: uint, msg: string) {
            if err == "" {
                (line, col) = (l - LINEBASE, c - COLBASE)
                err = msg
            }
        }, 0)
        loop {
            s.next()
            if s.tok == EOF {
                break
            }
        }
        if err != "" {
            if err != test.err {
                t.errorf("%q: got err = %q; want %q", test.src, err, test.err)
            }
            if line != test.line {
                t.errorf("%q: got line = %d; want %d", test.src, line, test.line)
            }
            if col != test.col {
                t.errorf("%q: got col = %d; want %d", test.src, col, test.col)
            }
        } else {
            t.errorf("%q: got no error; want %q", test.src, test.err)
        }
    }
}

export function test_directives(mutable t: &testing::T) {
    for src in (([string]) { "line", "// line", "//line", "//line foo", "//line foo%bar", "go", "// go:", "//go:", "//go :foo", "//go:foo", "//go:foo%bar" }) {
        let mutable got = ""
        let mutable s = Scanner {}
        s.init(strings::new_reader(src), function(_: uint, col: uint, msg: string) {
            if col != COLBASE {
                t.errorf("%s: got col = %d; want %d", src, col, COLBASE)
            }
            if msg == "" {
                t.errorf("%s: handler called with empty msg", src)
            }
            got = msg
        }, DIRECTIVES)
        s.next()
        if strings::has_prefix(src, "//line ") or strings::has_prefix(src, "//go:") {
            if got != src {
                t.errorf("got %s; want %s", got, src)
            }
        } else {
            if got != "" {
                t.errorf("got %s for %s", got, src)
            }
        }
    }
}

export function test_issue21938(mutable t: &testing::T) {
    let s = "/*" + strings::repeat(" ", 4089) + "*/ .5"
    let mutable got = Scanner {}
    got.init(strings::new_reader(s), errh, 0)
    got.next()
    if got.tok != LITERAL or got.lit != ".5" {
        t.errorf("got %s %q; want %s %q", got.tok, got.lit, LITERAL, ".5")
    }
}

export function test_issue33961(mutable t: &testing::T) {
    let literals = "08__ 0b.p 0b_._p 0x.e 0x.p"
    for lit in strings::split(literals, " ") {
        let mutable n = 0
        let mutable got = Scanner {}
        got.init(strings::new_reader(lit), function(_: uint, _: uint, msg: string) {
            n += 1
        }, 0)
        got.next()
        if n != 1 {
            t.errorf("%q: got %d errors; want 1", lit, n)
            continue
        }
        if not got.bad {
            t.errorf("%q: got error but bad not set", lit)
        }
    }
}
