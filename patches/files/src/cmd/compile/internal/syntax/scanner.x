// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements scanner, a lexical tokenizer for
// Go source. After initialization, consecutive calls of
// next advance the scanner one token at a time.
//
// This file, source.go, tokens.go, and token_string.go are self-contained
// (`go tool compile scanner.go source.go tokens.go token_string.go` compiles)
// and thus could be made into their own package.

// X 0.0.3 — src/cmd/compile/internal/syntax/scanner.x
module syntax

import fmt
import io
import unicode
import unicode.utf8
import strings

const COMMENTS: uint = 1

const DIRECTIVES: uint = 2

struct Scanner {
    source: Source,
    mode: uint,
    nlsemi: boolean,
    line: uint,
    col: uint,
    blank: boolean,
    tok: Token_inner,
    lit: string,
    bad: boolean,
    kind: LitKind,
    op: Operator,
    prec: integer,
}

function (self_recv: &Scanner).error(msg: string) {
    self_recv.source.error(msg)
}

function (self_recv: &Scanner).fill() {
    self_recv.source.fill()
}

function (self_recv: &Scanner).nextch() {
    self_recv.source.nextch()
}

function (self_recv: &Scanner).pos() -> (uint, uint) {
    return self_recv.source.pos()
}

function (self_recv: &Scanner).rewind() {
    self_recv.source.rewind()
}

function (self_recv: &Scanner).segment() -> [byte] {
    return self_recv.source.segment()
}

function (self_recv: &Scanner).start() {
    self_recv.source.start()
}

function (self_recv: &Scanner).stop() {
    self_recv.source.stop()
}

function (mutable s: &Scanner).init(src: io::Reader, errh: (uint, uint, string) -> unit, mode: uint) {
    s.source.init(src, errh)
    s.mode = mode
    s.nlsemi = false
}

// Scanner.errorf reports an error at the most recently read character position.
function (mutable s: &Scanner).errorf(format: string, args: [any]...) {
    s.source.error(fmt::sprintf(format, args...))
}

// Scanner.error_atf reports an error at a byte column offset relative to the current token start.
function (s: &Scanner).error_atf(offset: integer, format: string, args: [any]...) {
    s.source.errh(s.line, s.col + (offset as uint), fmt::sprintf(format, args...))
}

// Scanner.set_lit sets the scanner state for a recognized _Literal token.
function (mutable s: &Scanner).set_lit(kind: LitKind, ok: boolean) {
    s.nlsemi = true
    s.tok = LITERAL
    s.lit = s.source.segment() as string
    s.bad = not ok
    s.kind = kind
}

// Scanner.next advances the scanner by reading the next token.
// If a read, source encoding, or lexical error occurs, next calls
// the installed error handler with the respective error position
// and message. The error message is guaranteed to be non-empty and
// never starts with a '/'. The error handler must exist.
// If the scanner mode includes the comments flag and a comment
// (including comments containing directives) is encountered, the
// error handler is also called with each comment position and text
// (including opening /* or // and closing */, but without a newline
// at the end of line comments). Comment text always starts with a /
// which can be used to distinguish these handler calls from errors.
// If the scanner mode includes the directives (but not the comments)
// flag, only comments containing a //line, /*line, or //go: directive
// are reported, in the same way as regular comments.
function (mutable s: &Scanner).next() {
    let nlsemi = s.nlsemi
    s.nlsemi = false
    label redo:
    s.source.stop()
    let (start_line, start_col) = s.source.pos()
    while s.source.ch == ' ' or s.source.ch == '\t' or (s.source.ch == '\n' and not nlsemi) or s.source.ch == '\r' {
        s.source.nextch()
    }
    (s.line, s.col) = s.source.pos()
    s.blank = s.line > start_line or start_col == COLBASE
    s.source.start()
    if is_letter(s.source.ch) or (s.source.ch >= utf8::RUNE_SELF and s.at_ident_char(true)) {
        s.source.nextch()
        s.ident()
        return
    }
    when s.source.ch is {
        -1 => {
            if nlsemi {
                s.lit = "EOF"
                s.tok = SEMI
                break
            }
            s.tok = EOF
        }
        '\n' => {
            s.source.nextch()
            s.lit = "newline"
            s.tok = SEMI
        }
        '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' => {
            s.number(false)
        }
        '"' => {
            s.std_string()
        }
        '`' => {
            s.raw_string()
        }
        '\'' => {
            s.rune()
        }
        '(' => {
            s.source.nextch()
            s.tok = LPAREN
        }
        '[' => {
            s.source.nextch()
            s.tok = LBRACK
        }
        '{' => {
            s.source.nextch()
            s.tok = LBRACE
        }
        ',' => {
            s.source.nextch()
            s.tok = COMMA
        }
        ';' => {
            s.source.nextch()
            s.lit = "semicolon"
            s.tok = SEMI
        }
        ')' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = RPAREN
        }
        ']' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = RBRACK
        }
        '}' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = RBRACE
        }
        ':' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = DEFINE
                break
            }
            s.tok = COLON
        }
        '.' => {
            s.source.nextch()
            if is_decimal(s.source.ch) {
                s.number(true)
                break
            }
            if s.source.ch == '.' {
                s.source.nextch()
                if s.source.ch == '.' {
                    s.source.nextch()
                    s.tok = DOT_DOT_DOT
                    break
                }
                s.source.rewind()
                s.source.nextch()
            }
            s.tok = DOT
        }
        '+' => {
            s.source.nextch()
            (s.op, s.prec) = (ADD, PREC_ADD)
            if s.source.ch != '+' {
                jump assignop
            }
            s.source.nextch()
            s.nlsemi = true
            s.tok = INC_OP
        }
        '-' => {
            s.source.nextch()
            (s.op, s.prec) = (SUB, PREC_ADD)
            if s.source.ch != '-' {
                jump assignop
            }
            s.source.nextch()
            s.nlsemi = true
            s.tok = INC_OP
        }
        '*' => {
            s.source.nextch()
            (s.op, s.prec) = (MUL, PREC_MUL)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = ASSIGN_OP
                break
            }
            s.tok = STAR
        }
        '/' => {
            s.source.nextch()
            if s.source.ch == '/' {
                s.source.nextch()
                s.line_comment()
                jump redo
            }
            if s.source.ch == '*' {
                s.source.nextch()
                s.full_comment()
                {
                    let (line, _) = s.source.pos()
                    if line > s.line and nlsemi {
                        s.lit = "newline"
                        s.tok = SEMI
                        break
                    }
                }
                jump redo
            }
            (s.op, s.prec) = (DIV, PREC_MUL)
            jump assignop
        }
        '%' => {
            s.source.nextch()
            (s.op, s.prec) = (REM, PREC_MUL)
            jump assignop
        }
        '&' => {
            s.source.nextch()
            if s.source.ch == '&' {
                s.source.nextch()
                (s.op, s.prec) = (AND_AND, PREC_AND_AND)
                s.tok = OPERATOR
                break
            }
            (s.op, s.prec) = (AND, PREC_MUL)
            if s.source.ch == '^' {
                s.source.nextch()
                s.op = AND_NOT
            }
            jump assignop
        }
        '|' => {
            s.source.nextch()
            if s.source.ch == '|' {
                s.source.nextch()
                (s.op, s.prec) = (OR_OR, PREC_OR_OR)
                s.tok = OPERATOR
                break
            }
            (s.op, s.prec) = (OR, PREC_ADD)
            jump assignop
        }
        '^' => {
            s.source.nextch()
            (s.op, s.prec) = (XOR, PREC_ADD)
            jump assignop
        }
        '<' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (LEQ, PREC_CMP)
                s.tok = OPERATOR
                break
            }
            if s.source.ch == '<' {
                s.source.nextch()
                (s.op, s.prec) = (SHL, PREC_MUL)
                jump assignop
            }
            if s.source.ch == '-' {
                s.source.nextch()
                s.tok = ARROW
                break
            }
            (s.op, s.prec) = (LSS, PREC_CMP)
            s.tok = OPERATOR
        }
        '>' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (GEQ, PREC_CMP)
                s.tok = OPERATOR
                break
            }
            if s.source.ch == '>' {
                s.source.nextch()
                (s.op, s.prec) = (SHR, PREC_MUL)
                jump assignop
            }
            (s.op, s.prec) = (GTR, PREC_CMP)
            s.tok = OPERATOR
        }
        '=' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (EQL, PREC_CMP)
                s.tok = OPERATOR
                break
            }
            s.tok = ASSIGN
        }
        '!' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (NEQ, PREC_CMP)
                s.tok = OPERATOR
                break
            }
            (s.op, s.prec) = (NOT, 0)
            s.tok = OPERATOR
        }
        '~' => {
            s.source.nextch()
            (s.op, s.prec) = (TILDE, 0)
            s.tok = OPERATOR
        }
        _ => {
            s.errorf("invalid character %#U", s.source.ch)
            s.source.nextch()
            jump redo
        }
    }
    return
    label assignop:
    if s.source.ch == '=' {
        s.source.nextch()
        s.tok = ASSIGN_OP
        return
    }
    s.tok = OPERATOR
}

function (mutable s: &Scanner).ident() {
    while is_letter(s.source.ch) or is_decimal(s.source.ch) {
        s.source.nextch()
    }
    if s.source.ch >= utf8::RUNE_SELF {
        while s.at_ident_char(false) {
            s.source.nextch()
        }
    }
    let lit = s.source.segment()
    if lit.length() >= 2 {
        {
            let tok = keyword_map[hash(lit)]
            if tok != 0 and tok_str_fast(tok) == lit as string {
                s.nlsemi = contains((1 << BREAK_inner) | (1 << CONTINUE_inner) | (1 << FALLTHROUGH_inner) | (1 << RETURN), tok)
                s.tok = tok
                return
            }
        }
    }
    s.nlsemi = true
    s.lit = lit as string
    s.tok = NAME
}

// tok_str_fast is a faster version of token.String, which assumes that tok
// is one of the valid tokens - and can thus skip bounds checks.
function tok_str_fast(tok: Token_inner) -> string {
    return TOKEN_NAME[token_index[tok - 1]..<token_index[tok]]
}

function (mutable s: &Scanner).at_ident_char(first: boolean) -> boolean {
    when {
        unicode::is_letter(s.source.ch) or s.source.ch == '_' => {
        }
        unicode::is_digit(s.source.ch) => {
            if first {
                s.errorf("identifier cannot begin with digit %#U", s.source.ch)
            }
        }
        s.source.ch >= utf8::RUNE_SELF => {
            s.errorf("invalid character %#U in identifier", s.source.ch)
        }
        _ => {
            return false
        }
    }
    return true
}

// hash is a perfect hash function for keywords.
// It assumes that s has at least length 2.
function hash(s: [byte]) -> uint {
    return ((((s[0] as uint) << 4) ^ (s[1] as uint)) + (s.length() as uint)) & ((keyword_map.length() - 1) as uint)
}

let mutable keyword_map: [Token_inner; 1 << 6]

function init() {
    {
        let mutable tok = BREAK_inner
        while tok <= VAR {
            let h = hash(tok.string() as [byte])
            if keyword_map[h] != 0 {
                panic("imperfect hash")
            }
            keyword_map[h] = tok
            tok += 1
        }
    }
}

function lower(ch: character) -> character {
    return ('a' - 'A') | ch
}

function is_letter(ch: character) -> boolean {
    return ('a' <= lower(ch) and lower(ch) <= 'z') or ch == '_'
}

function is_decimal(ch: character) -> boolean {
    return '0' <= ch and ch <= '9'
}

function is_hex(ch: character) -> boolean {
    return ('0' <= ch and ch <= '9') or ('a' <= lower(ch) and lower(ch) <= 'f')
}

// Scanner.digits accepts the sequence { digit | '_' }.
// If base <= 10, digits accepts any decimal digit but records
// the index (relative to the literal start) of a digit >= base
// in *invalid, if *invalid < 0.
// digits returns a bitset describing whether the sequence contained
// digits (bit 0 is set), or separators '_' (bit 1 is set).
function (mutable s: &Scanner).digits(base: integer, mutable invalid: &integer) -> integer {
    let mutable digsep: integer = 0
    if base <= 10 {
        let max = ('0' + base) as character
        while is_decimal(s.source.ch) or s.source.ch == '_' {
            let mutable ds = 1
            if s.source.ch == '_' {
                ds = 2
            } else if s.source.ch >= max and *invalid < 0 {
                let (_, col) = s.source.pos()
                *invalid = (col - s.col) as integer
            }
            digsep |= ds
            s.source.nextch()
        }
    } else {
        while is_hex(s.source.ch) or s.source.ch == '_' {
            let mutable ds = 1
            if s.source.ch == '_' {
                ds = 2
            }
            digsep |= ds
            s.source.nextch()
        }
    }
    return digsep
}

function (mutable s: &Scanner).number(mutable seen_point: boolean) {
    let mutable ok = true
    let mutable kind = INT_LIT
    let mutable base = 10
    let mutable prefix = 0 as character
    let mutable digsep = 0
    let mutable invalid = -1
    if not seen_point {
        if s.source.ch == '0' {
            s.source.nextch()
            when lower(s.source.ch) is {
                'x' => {
                    s.source.nextch()
                    (base, prefix) = (16, 'x')
                }
                'o' => {
                    s.source.nextch()
                    (base, prefix) = (8, 'o')
                }
                'b' => {
                    s.source.nextch()
                    (base, prefix) = (2, 'b')
                }
                _ => {
                    (base, prefix) = (8, '0')
                    digsep = 1
                }
            }
        }
        digsep |= s.digits(base, &invalid)
        if s.source.ch == '.' {
            if prefix == 'o' or prefix == 'b' {
                s.errorf("invalid radix point in %s literal", base_name(base))
                ok = false
            }
            s.source.nextch()
            seen_point = true
        }
    }
    if seen_point {
        kind = FLOAT_LIT
        digsep |= s.digits(base, &invalid)
    }
    if digsep & 1 == 0 and ok {
        s.errorf("%s literal has no digits", base_name(base))
        ok = false
    }
    {
        let e = lower(s.source.ch)
        if e == 'e' or e == 'p' {
            if ok {
                when {
                    e == 'e' and prefix != 0 and prefix != '0' => {
                        s.errorf("%q exponent requires decimal mantissa", s.source.ch)
                        ok = false
                    }
                    e == 'p' and prefix != 'x' => {
                        s.errorf("%q exponent requires hexadecimal mantissa", s.source.ch)
                        ok = false
                    }
                }
            }
            s.source.nextch()
            kind = FLOAT_LIT
            if s.source.ch == '+' or s.source.ch == '-' {
                s.source.nextch()
            }
            digsep = s.digits(10, nil) | (digsep & 2)
            if digsep & 1 == 0 and ok {
                s.errorf("exponent has no digits")
                ok = false
            }
        } else if prefix == 'x' and kind == FLOAT_LIT and ok {
            s.errorf("hexadecimal mantissa requires a 'p' exponent")
            ok = false
        }
    }
    if s.source.ch == 'i' {
        kind = IMAG_LIT
        s.source.nextch()
    }
    s.set_lit(kind, ok)
    if kind == INT_LIT and invalid >= 0 and ok {
        s.error_atf(invalid, "invalid digit %q in %s literal", s.lit[invalid], base_name(base))
        ok = false
    }
    if digsep & 2 != 0 and ok {
        {
            let i = invalid_sep(s.lit)
            if i >= 0 {
                s.error_atf(i, "'_' must separate successive digits")
                ok = false
            }
        }
    }
    s.bad = not ok
}

function base_name(base: integer) -> string {
    when base is {
        2 => {
            return "binary"
        }
        8 => {
            return "octal"
        }
        10 => {
            return "decimal"
        }
        16 => {
            return "hexadecimal"
        }
    }
    panic("invalid base")
}

// invalid_sep returns the index of the first invalid separator in x, or -1.
function invalid_sep(x: string) -> integer {
    let mutable x1 = ' '
    let mutable d = '.'
    let mutable i = 0
    if x.length() >= 2 and x[0] == '0' {
        x1 = lower(x[1] as character)
        if x1 == 'x' or x1 == 'o' or x1 == 'b' {
            d = '0'
            i = 2
        }
    }
    while i < x.length() {
        let p = d
        d = x[i] as character
        when {
            d == '_' => {
                if p != '0' {
                    return i
                }
            }
            is_decimal(d) or (x1 == 'x' and is_hex(d)) => {
                d = '0'
            }
            _ => {
                if p == '_' {
                    return i - 1
                }
                d = '.'
            }
        }
        i += 1
    }
    if d == '_' {
        return x.length() - 1
    }
    return -1
}

function (mutable s: &Scanner).rune() {
    let mutable ok = true
    s.source.nextch()
    let mutable n = 0
    loop {
        if s.source.ch == '\'' {
            if ok {
                if n == 0 {
                    s.errorf("empty rune literal or unescaped '")
                    ok = false
                } else if n != 1 {
                    s.error_atf(0, "more than one character in rune literal")
                    ok = false
                }
            }
            s.source.nextch()
            break
        }
        if s.source.ch == '\\' {
            s.source.nextch()
            if not s.escape('\'') {
                ok = false
            }
            n += 1
            continue
        }
        if s.source.ch == '\n' {
            if ok {
                s.errorf("newline in rune literal")
                ok = false
            }
            break
        }
        if s.source.ch < 0 {
            if ok {
                s.error_atf(0, "rune literal not terminated")
                ok = false
            }
            break
        }
        s.source.nextch()
        n += 1
    }
    s.set_lit(RUNE_LIT, ok)
}

function (mutable s: &Scanner).std_string() {
    let mutable ok = true
    s.source.nextch()
    loop {
        if s.source.ch == '"' {
            s.source.nextch()
            break
        }
        if s.source.ch == '\\' {
            s.source.nextch()
            if not s.escape('"') {
                ok = false
            }
            continue
        }
        if s.source.ch == '\n' {
            s.errorf("newline in string")
            ok = false
            break
        }
        if s.source.ch < 0 {
            s.error_atf(0, "string not terminated")
            ok = false
            break
        }
        s.source.nextch()
    }
    s.set_lit(STRING_LIT, ok)
}

function (mutable s: &Scanner).raw_string() {
    let mutable ok = true
    s.source.nextch()
    loop {
        if s.source.ch == '`' {
            s.source.nextch()
            break
        }
        if s.source.ch < 0 {
            s.error_atf(0, "string not terminated")
            ok = false
            break
        }
        s.source.nextch()
    }
    s.set_lit(STRING_LIT, ok)
}

function (mutable s: &Scanner).comment(text: string) {
    s.error_atf(0, "%s", text)
}

function (mutable s: &Scanner).skip_line() {
    while s.source.ch >= 0 and s.source.ch != '\n' {
        s.source.nextch()
    }
}

function (mutable s: &Scanner).line_comment() {
    if s.mode & COMMENTS != 0 {
        s.skip_line()
        s.comment(s.source.segment() as string)
        return
    }
    if s.mode & DIRECTIVES == 0 or (s.source.ch != 'g' and s.source.ch != 'l') {
        s.source.stop()
        s.skip_line()
        return
    }
    let mutable prefix = "go:"
    if s.source.ch == 'l' {
        prefix = "line "
    }
    for m in prefix {
        if s.source.ch != m {
            s.source.stop()
            s.skip_line()
            return
        }
        s.source.nextch()
    }
    s.skip_line()
    s.comment(s.source.segment() as string)
}

function (mutable s: &Scanner).skip_comment() -> boolean {
    while s.source.ch >= 0 {
        while s.source.ch == '*' {
            s.source.nextch()
            if s.source.ch == '/' {
                s.source.nextch()
                return true
            }
        }
        s.source.nextch()
    }
    s.error_atf(0, "comment not terminated")
    return false
}

function (mutable s: &Scanner).full_comment() {
    if s.mode & COMMENTS != 0 {
        if s.skip_comment() {
            s.comment(s.source.segment() as string)
        }
        return
    }
    if s.mode & DIRECTIVES == 0 or s.source.ch != 'l' {
        s.source.stop()
        s.skip_comment()
        return
    }
    // recognize line directive
    const PREFIX = "line "
    for m in PREFIX {
        if s.source.ch != m {
            s.source.stop()
            s.skip_comment()
            return
        }
        s.source.nextch()
    }
    if s.skip_comment() {
        s.comment(s.source.segment() as string)
    }
}

function (mutable s: &Scanner).escape(quote: character) -> boolean {
    let mutable n: integer = 0
    let mutable base: uint32 = 0
    let mutable max: uint32 = 0
    when s.source.ch is {
        quote, 'a', 'b', 'f', 'n', 'r', 't', 'v', '\\' => {
            s.source.nextch()
            return true
        }
        '0', '1', '2', '3', '4', '5', '6', '7' => {
            (n, base, max) = (3, 8, 255)
        }
        'x' => {
            s.source.nextch()
            (n, base, max) = (2, 16, 255)
        }
        'u' => {
            s.source.nextch()
            (n, base, max) = (4, 16, unicode::MAX_RUNE)
        }
        'U' => {
            s.source.nextch()
            (n, base, max) = (8, 16, unicode::MAX_RUNE)
        }
        _ => {
            if s.source.ch < 0 {
                return true
            }
            s.errorf("unknown escape")
            return false
        }
    }
    let mutable x: uint32 = 0
    {
        let mutable i = n
        while i > 0 {
            if s.source.ch < 0 {
                return true
            }
            let mutable d = base
            if is_decimal(s.source.ch) {
                d = (s.source.ch as uint32) - '0'
            } else if 'a' <= lower(s.source.ch) and lower(s.source.ch) <= 'f' {
                d = (lower(s.source.ch) as uint32) - 'a' + 10
            }
            if d >= base {
                s.errorf("invalid character %q in %s escape", s.source.ch, base_name(base as integer))
                return false
            }
            x = x * base + d
            s.source.nextch()
            i -= 1
        }
    }
    if x > max and base == 8 {
        s.errorf("octal escape value %d > 255", x)
        return false
    }
    if x > max or (0xD800 <= x and x < 0xE000) {
        s.errorf("escape is invalid Unicode code point %#U", x)
        return false
    }
    return true
}

// Copyright 2026 The X Language Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/x_scanner.x

newtype XTok = uint

const XT_EOF: XTok = 0

const XT_NAME: XTok = 1

const XT_LIT: XTok = 2

const XT_LABEL: XTok = 3

const XT_OP: XTok = 4

const XT_ASSIGN_OP: XTok = 5

const XT_ASSIGN: XTok = 6

const XT_STAR: XTok = 7

const XT_TILDE: XTok = 8

const XT_AND: XTok = 9

const XT_AT: XTok = 10

const XT_LPAREN: XTok = 11

const XT_RPAREN: XTok = 12

const XT_LBRACK: XTok = 13

const XT_RBRACK: XTok = 14

const XT_LBRACE: XTok = 15

const XT_RBRACE: XTok = 16

const XT_COMMA: XTok = 17

const XT_SEMI: XTok = 18

const XT_COLON: XTok = 19

const XT_COLON_COLON: XTok = 20

const XT_DOT: XTok = 21

const XT_DOT_DOT: XTok = 22

const XT_RANGE: XTok = 23

const XT_DOTS: XTok = 24

const XT_ARROW: XTok = 25

const XT_FAT_ARROW: XTok = 26

// Keywords
const XT_ALIAS: XTok = 27

const XT_AND_KW: XTok = 28

const XT_AS: XTok = 29

const XT_BREAK: XTok = 30

const XT_CONCURRENTLY: XTok = 31

const XT_CONST: XTok = 32

const XT_CONTINUE: XTok = 33

const XT_DEFER: XTok = 34

const XT_ELSE: XTok = 35

const XT_EXPORT: XTok = 36

const XT_EXTENDS: XTok = 37

const XT_EXTERN: XTok = 38

const XT_FALSE: XTok = 39

const XT_FOR: XTok = 40

const XT_FUNCTION: XTok = 41

const XT_IF: XTok = 42

const XT_IMPORT: XTok = 43

const XT_IN: XTok = 44

const XT_INTERFACE: XTok = 45

const XT_IS: XTok = 46

const XT_JUMP: XTok = 47

const XT_LABEL_KW: XTok = 48

const XT_LET: XTok = 49

const XT_LOOP: XTok = 50

const XT_MODULE: XTok = 51

const XT_MUTABLE: XTok = 52

const XT_NIL: XTok = 53

const XT_NOT_KW: XTok = 54

const XT_OR_KW: XTok = 55

const XT_PRIVATE: XTok = 56

const XT_PUBLIC: XTok = 57

const XT_RACE: XTok = 58

const XT_RETURN: XTok = 59

const XT_STRUCT: XTok = 60

const XT_TRUE: XTok = 61

const XT_TYPE: XTok = 62

const XT_WAIT: XTok = 63

const XT_WHEN: XTok = 64

const XT_WHILE: XTok = 65

const XT_NEWTYPE: XTok = 66

const XT_RANGE_INCL: XTok = 67

let x_keywords: {string: XTok} = {
    "alias": XT_ALIAS,
    "and": XT_AND_KW,
    "as": XT_AS,
    "break": XT_BREAK,
    "concurrently": XT_CONCURRENTLY,
    "const": XT_CONST,
    "continue": XT_CONTINUE,
    "defer": XT_DEFER,
    "else": XT_ELSE,
    "export": XT_EXPORT,
    "extends": XT_EXTENDS,
    "extern": XT_EXTERN,
    "false": XT_FALSE,
    "for": XT_FOR,
    "function": XT_FUNCTION,
    "if": XT_IF,
    "import": XT_IMPORT,
    "in": XT_IN,
    "interface": XT_INTERFACE,
    "is": XT_IS,
    "jump": XT_JUMP,
    "label": XT_LABEL_KW,
    "let": XT_LET,
    "loop": XT_LOOP,
    "module": XT_MODULE,
    "mutable": XT_MUTABLE,
    "newtype": XT_NEWTYPE,
    "nil": XT_NIL,
    "not": XT_NOT_KW,
    "or": XT_OR_KW,
    "private": XT_PRIVATE,
    "race": XT_RACE,
    "return": XT_RETURN,
    "struct": XT_STRUCT,
    "true": XT_TRUE,
    "type": XT_TYPE,
    "wait": XT_WAIT,
    "when": XT_WHEN,
    "while": XT_WHILE,
}

export function (t: XTok).string() -> string {
    when t is {
        XT_EOF => {
            return "EOF"
        }
        XT_NAME => {
            return "identifier"
        }
        XT_LIT => {
            return "literal"
        }
        XT_LABEL => {
            return "label"
        }
        XT_OP => {
            return "operator"
        }
        XT_ASSIGN_OP => {
            return "assign-op"
        }
        XT_ASSIGN => {
            return "="
        }
        XT_STAR => {
            return "*"
        }
        XT_TILDE => {
            return "~"
        }
        XT_AND => {
            return "&"
        }
        XT_AT => {
            return "@"
        }
        XT_LPAREN => {
            return "("
        }
        XT_RPAREN => {
            return ")"
        }
        XT_LBRACK => {
            return "["
        }
        XT_RBRACK => {
            return "]"
        }
        XT_LBRACE => {
            return "{"
        }
        XT_RBRACE => {
            return "}"
        }
        XT_COMMA => {
            return ","
        }
        XT_SEMI => {
            return ";"
        }
        XT_COLON => {
            return ":"
        }
        XT_COLON_COLON => {
            return "::"
        }
        XT_DOT => {
            return "."
        }
        XT_DOT_DOT => {
            return ".."
        }
        XT_RANGE => {
            return "..<"
        }
        XT_RANGE_INCL => {
            return "..="
        }
        XT_DOTS => {
            return "..."
        }
        XT_ARROW => {
            return "->"
        }
        XT_FAT_ARROW => {
            return "=>"
        }
    }
    for (k, v) in x_keywords {
        if v == t {
            return k
        }
    }
    return fmt::sprintf("xTok(%d)", t as integer)
}

struct XScanner {
    source: Source,
    nlsemi: boolean,
    after_dot: boolean,
    dirh: (uint, uint, string, boolean) -> unit,
    line: uint,
    col: uint,
    blank: boolean,
    tok: XTok,
    lit: string,
    bad: boolean,
    kind: LitKind,
    op: Operator,
    prec: integer,
}

function (self_recv: &XScanner).error(msg: string) {
    self_recv.source.error(msg)
}

function (self_recv: &XScanner).fill() {
    self_recv.source.fill()
}

function (self_recv: &XScanner).nextch() {
    self_recv.source.nextch()
}

function (self_recv: &XScanner).pos() -> (uint, uint) {
    return self_recv.source.pos()
}

function (self_recv: &XScanner).rewind() {
    self_recv.source.rewind()
}

function (self_recv: &XScanner).segment() -> [byte] {
    return self_recv.source.segment()
}

function (self_recv: &XScanner).start() {
    self_recv.source.start()
}

function (self_recv: &XScanner).stop() {
    self_recv.source.stop()
}

function (mutable s: &XScanner).init(src: io::Reader, errh: (uint, uint, string) -> unit, dirh: (uint, uint, string, boolean) -> unit) {
    s.source.init(src, errh)
    s.dirh = dirh
    s.nlsemi = false
}

function (mutable s: &XScanner).errorf(format: string, args: [any]...) {
    s.source.error(fmt::sprintf(format, args...))
}

function normalize_octal_zero(lit: string) -> string {
    if not strings::contains(lit, "\\0") {
        return lit
    }
    let mutable b = strings::Builder {}
    b.grow(lit.length() + 4)
    {
        let mutable i = 0
        while i < lit.length() {
            if lit[i] == '\\' and i + 1 < lit.length() {
                if lit[i + 1] == '\\' {
                    b.write_string("\\\\")
                    i += 1
                    i += 1
                    continue
                }
                if lit[i + 1] == '0' {
                    if i + 2 >= lit.length() or lit[i + 2] < '0' or lit[i + 2] > '7' {
                        b.write_string("\\000")
                        i += 1
                        i += 1
                        continue
                    }
                }
            }
            b.write_byte(lit[i])
            i += 1
        }
    }
    return b.string()
}

function (mutable s: &XScanner).set_lit(kind: LitKind, ok: boolean) {
    s.nlsemi = true
    s.tok = XT_LIT
    let mutable lit = s.source.segment() as string
    if kind == RUNE_LIT or kind == STRING_LIT {
        lit = normalize_octal_zero(lit)
    }
    s.lit = lit
    s.bad = not ok
    s.kind = kind
}

// XScanner.peek_byte peeks the next unread byte in the source buffer without advancing,
// filling the buffer if needed. Returns -1 at EOF.
function (mutable s: &XScanner).peek_byte() -> integer {
    if s.source.r >= s.source.e {
        if s.source.ioerr != nil {
            return -1
        }
        s.source.fill()
        if s.source.r >= s.source.e {
            return -1
        }
    }
    return s.source.buf[s.source.r] as integer
}

function (mutable s: &XScanner).next() {
    let nlsemi = s.nlsemi
    let after_dot = s.after_dot
    s.nlsemi = false
    s.after_dot = false
    s.lit = ""
    s.bad = false
    label redo:
    s.source.stop()
    let (start_line, start_col) = s.source.pos()
    while s.source.ch == ' ' or s.source.ch == '\t' or (s.source.ch == '\n' and not nlsemi) or s.source.ch == '\r' {
        s.source.nextch()
    }
    (s.line, s.col) = s.source.pos()
    s.blank = s.line > start_line or start_col == COLBASE
    s.source.start()
    if is_letter(s.source.ch) or (s.source.ch >= utf8::RUNE_SELF and s.at_ident_char(true)) {
        s.source.nextch()
        s.ident(after_dot)
        return
    }
    when s.source.ch is {
        -1 => {
            if nlsemi {
                s.lit = "EOF"
                s.tok = XT_SEMI
                return
            }
            s.tok = XT_EOF
        }
        '\n' => {
            s.source.nextch()
            s.lit = "newline"
            s.tok = XT_SEMI
        }
        '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' => {
            s.number(false)
        }
        '"' => {
            s.std_string()
        }
        '`' => {
            s.raw_string()
        }
        '\'' => {
            s.char_or_label()
        }
        '@' => {
            s.source.nextch()
            s.tok = XT_AT
        }
        '(' => {
            s.source.nextch()
            s.tok = XT_LPAREN
        }
        '[' => {
            s.source.nextch()
            s.tok = XT_LBRACK
        }
        '{' => {
            s.source.nextch()
            s.tok = XT_LBRACE
        }
        ',' => {
            s.source.nextch()
            s.tok = XT_COMMA
        }
        ';' => {
            s.source.nextch()
            s.lit = "semicolon"
            s.tok = XT_SEMI
        }
        ')' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = XT_RPAREN
        }
        ']' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = XT_RBRACK
        }
        '}' => {
            s.source.nextch()
            s.nlsemi = true
            s.tok = XT_RBRACE
        }
        ':' => {
            s.source.nextch()
            if s.source.ch == ':' {
                s.source.nextch()
                s.after_dot = true
                s.tok = XT_COLON_COLON
                return
            }
            s.tok = XT_COLON
        }
        '.' => {
            s.source.nextch()
            if is_decimal(s.source.ch) {
                s.number(true)
                return
            }
            if s.source.ch == '.' {
                s.source.nextch()
                if s.source.ch == '<' {
                    s.source.nextch()
                    s.tok = XT_RANGE
                    return
                }
                if s.source.ch == '=' {
                    s.source.nextch()
                    s.tok = XT_RANGE_INCL
                    return
                }
                if s.source.ch == '.' {
                    s.source.nextch()
                    s.tok = XT_DOTS
                    return
                }
                s.tok = XT_DOT_DOT
                return
            }
            s.after_dot = true
            s.tok = XT_DOT
        }
        '+' => {
            s.source.nextch()
            (s.op, s.prec) = (ADD, PREC_ADD)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        '-' => {
            s.source.nextch()
            if s.source.ch == '>' {
                s.source.nextch()
                s.tok = XT_ARROW
                return
            }
            (s.op, s.prec) = (SUB, PREC_ADD)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        '*' => {
            s.source.nextch()
            (s.op, s.prec) = (MUL, PREC_MUL)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_STAR
        }
        '/' => {
            s.source.nextch()
            if s.source.ch == '/' {
                s.source.nextch()
                s.line_comment()
                jump redo
            }
            if s.source.ch == '*' {
                s.source.nextch()
                s.full_comment()
                {
                    let (line, _) = s.source.pos()
                    if line > s.line and nlsemi {
                        s.lit = "newline"
                        s.tok = XT_SEMI
                        return
                    }
                }
                jump redo
            }
            (s.op, s.prec) = (DIV, PREC_MUL)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        '%' => {
            s.source.nextch()
            (s.op, s.prec) = (REM, PREC_MUL)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        '^' => {
            s.source.nextch()
            (s.op, s.prec) = (XOR, PREC_ADD)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        '<' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (LEQ, PREC_CMP)
                s.tok = XT_OP
                return
            }
            if s.source.ch == '<' {
                s.source.nextch()
                (s.op, s.prec) = (SHL, PREC_MUL)
                if s.source.ch == '=' {
                    s.source.nextch()
                    s.tok = XT_ASSIGN_OP
                    return
                }
                s.tok = XT_OP
                return
            }
            (s.op, s.prec) = (LSS, PREC_CMP)
            s.tok = XT_OP
        }
        '>' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (GEQ, PREC_CMP)
                s.tok = XT_OP
                return
            }
            if s.source.ch == '>' {
                s.source.nextch()
                (s.op, s.prec) = (SHR, PREC_MUL)
                if s.source.ch == '=' {
                    s.source.nextch()
                    s.tok = XT_ASSIGN_OP
                    return
                }
                s.tok = XT_OP
                return
            }
            (s.op, s.prec) = (GTR, PREC_CMP)
            s.tok = XT_OP
        }
        '=' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (EQL, PREC_CMP)
                s.tok = XT_OP
                return
            }
            if s.source.ch == '>' {
                s.source.nextch()
                s.tok = XT_FAT_ARROW
                return
            }
            s.tok = XT_ASSIGN
        }
        '!' => {
            s.source.nextch()
            if s.source.ch == '=' {
                s.source.nextch()
                (s.op, s.prec) = (NEQ, PREC_CMP)
                s.tok = XT_OP
                return
            }
            s.op = NOT
            s.tok = XT_OP
        }
        '~' => {
            s.source.nextch()
            s.op = XOR
            s.tok = XT_TILDE
        }
        '&' => {
            s.source.nextch()
            (s.op, s.prec) = (AND, PREC_MUL)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_AND
        }
        '|' => {
            s.source.nextch()
            (s.op, s.prec) = (OR, PREC_ADD)
            if s.source.ch == '=' {
                s.source.nextch()
                s.tok = XT_ASSIGN_OP
                return
            }
            s.tok = XT_OP
        }
        _ => {
            s.errorf("unexpected character %#U", s.source.ch)
            s.source.nextch()
            jump redo
        }
    }
}

function (mutable s: &XScanner).at_ident_char(first: boolean) -> boolean {
    when {
        unicode::is_letter(s.source.ch) or s.source.ch == '_' => {
        }
        unicode::is_digit(s.source.ch) => {
            if first {
                return false
            }
        }
        s.source.ch >= utf8::RUNE_SELF => {
            if first {
                s.errorf("invalid identifier character %#U", s.source.ch)
            }
            return false
        }
        _ => {
            return false
        }
    }
    return true
}

function (mutable s: &XScanner).ident(after_dot: boolean) {
    while is_letter(s.source.ch) or is_decimal(s.source.ch) {
        s.source.nextch()
    }
    if s.source.ch >= utf8::RUNE_SELF {
        while s.at_ident_char(false) {
            s.source.nextch()
        }
    }
    let lit = s.source.segment() as string
    {
        let (kw, ok) = x_keywords[lit]
        if ok {
            s.tok = kw
            s.lit = lit
            if after_dot {
                s.nlsemi = true
                return
            }
            when kw is {
                XT_BREAK, XT_CONTINUE, XT_RETURN, XT_TRUE, XT_FALSE, XT_NIL, XT_ALIAS, XT_AS, XT_IS, XT_IN, XT_WAIT, XT_LABEL_KW, XT_PRIVATE, XT_TYPE, XT_STRUCT, XT_INTERFACE, XT_EXTENDS, XT_RACE, XT_JUMP, XT_NEWTYPE => {
                    s.nlsemi = true
                }
            }
            return
        }
    }
    s.nlsemi = true
    s.tok = XT_NAME
    s.lit = lit
}

// XScanner.char_or_label scans a character literal `'x'`; quotes are no longer
// used for labels.
function (mutable s: &XScanner).char_or_label() {
    s.source.nextch()
    if (is_letter(s.source.ch) or s.source.ch == '_') and s.peek_byte() != '\'' {
        while is_letter(s.source.ch) or is_decimal(s.source.ch) or s.source.ch == '_' {
            s.source.nextch()
        }
        s.source.error("labels no longer use quotes; write 'label name:' and refer to it as 'name'")
        s.lit = s.source.segment() as string
        s.tok = XT_NAME
        s.nlsemi = true
        return
    }
    let mutable ok = true
    let mutable n = 0
    loop {
        if s.source.ch == '\'' {
            if ok {
                if n == 0 {
                    s.source.error("empty rune literal or unescaped '")
                    ok = false
                } else if n != 1 {
                    s.source.error("more than one character in rune literal")
                    ok = false
                }
            }
            s.source.nextch()
            break
        }
        if s.source.ch == '\\' {
            s.source.nextch()
            if not s.escape('\'') {
                ok = false
            }
            n += 1
            continue
        }
        if s.source.ch == '\n' {
            if ok {
                s.source.error("newline in rune literal")
                ok = false
            }
            break
        }
        if s.source.ch < 0 {
            if ok {
                s.source.error("rune literal not terminated")
                ok = false
            }
            break
        }
        s.source.nextch()
        n += 1
    }
    s.set_lit(RUNE_LIT, ok)
}

function (mutable s: &XScanner).std_string() {
    let mutable ok = true
    s.source.nextch()
    loop {
        if s.source.ch == '"' {
            s.source.nextch()
            break
        }
        if s.source.ch == '\\' {
            s.source.nextch()
            if not s.escape('"') {
                ok = false
            }
            continue
        }
        if s.source.ch == '\n' {
            s.source.error("newline in string")
            ok = false
            break
        }
        if s.source.ch < 0 {
            s.source.error("string not terminated")
            ok = false
            break
        }
        s.source.nextch()
    }
    s.set_lit(STRING_LIT, ok)
}

function (mutable s: &XScanner).raw_string() {
    let mutable ok = true
    s.source.nextch()
    loop {
        if s.source.ch == '`' {
            s.source.nextch()
            break
        }
        if s.source.ch < 0 {
            s.source.error("raw string not terminated")
            ok = false
            break
        }
        s.source.nextch()
    }
    s.set_lit(STRING_LIT, ok)
}

function (mutable s: &XScanner).escape(quote: character) -> boolean {
    let mutable n: integer = 0
    let mutable base: uint32 = 0
    let mutable max: uint32 = 0
    when s.source.ch is {
        quote, 'a', 'b', 'f', 'n', 'r', 't', 'v', '\\' => {
            s.source.nextch()
            return true
        }
        '0', '1', '2', '3', '4', '5', '6', '7' => {
            if s.source.ch == '0' {
                let nb = s.peek_byte()
                if nb < '0' or nb > '7' {
                    s.source.nextch()
                    return true
                }
            }
            (n, base, max) = (3, 8, 255)
        }
        'x' => {
            s.source.nextch()
            (n, base, max) = (2, 16, 255)
        }
        'u' => {
            s.source.nextch()
            (n, base, max) = (4, 16, unicode::MAX_RUNE)
        }
        'U' => {
            s.source.nextch()
            (n, base, max) = (8, 16, unicode::MAX_RUNE)
        }
        _ => {
            if s.source.ch < 0 {
                return true
            }
            s.source.error("unknown escape")
            return false
        }
    }
    let mutable x: uint32 = 0
    {
        let mutable i = n
        while i > 0 {
            if s.source.ch < 0 {
                return true
            }
            let mutable d = base
            if is_decimal(s.source.ch) {
                d = (s.source.ch as uint32) - '0'
            } else if 'a' <= lower(s.source.ch) and lower(s.source.ch) <= 'f' {
                d = (lower(s.source.ch) as uint32) - 'a' + 10
            }
            if d >= base {
                s.errorf("invalid character %q in %s escape", s.source.ch, ({uint32: string}) { 8: "octal", 16: "hexadecimal" }[base])
                return false
            }
            x = x * base + d
            s.source.nextch()
            i -= 1
        }
    }
    if x > max and base == 8 {
        s.errorf("octal escape value %d > 255", x)
        return false
    }
    if x > max or (0xD800 <= x and x < 0xE000) {
        s.source.error("escape is invalid Unicode code point")
        return false
    }
    return true
}

function (mutable s: &XScanner).number(mutable seen_point: boolean) {
    let mutable ok = true
    let mutable kind = INT_LIT
    let mutable base = 10
    let mutable prefix = 0 as character
    let mutable digsep = 0
    let mutable invalid = -1
    if not seen_point {
        if s.source.ch == '0' {
            s.source.nextch()
            when lower(s.source.ch) is {
                'x' => {
                    s.source.nextch()
                    (base, prefix) = (16, 'x')
                }
                'o' => {
                    s.source.nextch()
                    (base, prefix) = (8, 'o')
                }
                'b' => {
                    s.source.nextch()
                    (base, prefix) = (2, 'b')
                }
                _ => {
                    (base, prefix) = (8, '0')
                    digsep = 1
                }
            }
        }
        digsep |= s.digits(base, &invalid)
        if s.source.ch == '.' and s.peek_byte() != '.' {
            if prefix == 'o' or prefix == 'b' {
                s.errorf("invalid radix point in %s literal", prefix_name(prefix))
                ok = false
            }
            s.source.nextch()
            kind = FLOAT_LIT
            seen_point = true
        }
    }
    if seen_point {
        kind = FLOAT_LIT
        digsep |= s.digits(base, &invalid)
    }
    if digsep & 1 == 0 and ok {
        s.errorf("%s literal has no digits", prefix_name(prefix))
        ok = false
    }
    {
        let e = lower(s.source.ch)
        if e == 'e' or e == 'p' {
            if ok {
                when {
                    e == 'e' and prefix != 0 and prefix != '0' => {
                        s.errorf("%q exponent requires decimal mantissa", s.source.ch)
                        ok = false
                    }
                    e == 'p' and prefix != 'x' => {
                        s.errorf("%q exponent requires hexadecimal mantissa", s.source.ch)
                        ok = false
                    }
                }
            }
            s.source.nextch()
            kind = FLOAT_LIT
            if s.source.ch == '+' or s.source.ch == '-' {
                s.source.nextch()
            }
            let ds = s.digits(10, &invalid)
            digsep |= ds
            if ds & 1 == 0 and ok {
                s.source.error("exponent has no digits")
                ok = false
            }
        } else if prefix == 'x' and kind == FLOAT_LIT and ok {
            s.source.error("hexadecimal mantissa requires a 'p' exponent")
            ok = false
        }
    }
    if s.source.ch == 'i' {
        kind = IMAG_LIT
        s.source.nextch()
    }
    if kind == INT_LIT and prefix == '0' and ok and invalid >= 0 {
        s.errorf("invalid digit %q in octal literal", s.source.segment()[invalid])
        ok = false
    }
    if digsep & 2 != 0 and ok {
        {
            let i = invalid_sep(s.source.segment() as string)
            if i >= 0 {
                s.source.error("'_' must separate successive digits")
                ok = false
            }
        }
    }
    s.set_lit(kind, ok)
}

function prefix_name(prefix: character) -> string {
    when prefix is {
        'x' => {
            return "hexadecimal"
        }
        'o', '0' => {
            return "octal"
        }
        'b' => {
            return "binary"
        }
        _ => {
            return "decimal"
        }
    }
}

function (mutable s: &XScanner).digits(base: integer, mutable invalid: &integer) -> integer {
    let mutable digsep: integer = 0
    if base <= 10 {
        let max = ('0' + base) as character
        while is_decimal(s.source.ch) or s.source.ch == '_' {
            let mutable ds = 1
            if s.source.ch == '_' {
                ds = 2
            } else if s.source.ch >= max and *invalid < 0 {
                let (_, col) = s.source.pos()
                *invalid = (col - s.col) as integer
            }
            digsep |= ds
            s.source.nextch()
        }
    } else {
        while is_hex(s.source.ch) or s.source.ch == '_' {
            let mutable ds = 1
            if s.source.ch == '_' {
                ds = 2
            }
            digsep |= ds
            s.source.nextch()
        }
    }
    return digsep
}

function (mutable s: &XScanner).line_comment() {
    s.source.stop()
    s.source.start()
    while s.source.ch >= 0 and s.source.ch != '\n' {
        s.source.nextch()
    }
    if s.dirh == nil {
        return
    }
    let raw = s.source.segment() as string
    let trimmed = strings::trim_space(raw)
    if strings::has_prefix(trimmed, "x:") {
        s.dirh(s.line, s.col + 2, "go:" + trimmed[2..], s.blank)
    } else if strings::has_prefix(trimmed, "go:") {
        s.dirh(s.line, s.col + 2, trimmed, s.blank)
    }
}

function (mutable s: &XScanner).full_comment() {
    while s.source.ch >= 0 {
        while s.source.ch == '*' {
            s.source.nextch()
            if s.source.ch == '/' {
                s.source.nextch()
                return
            }
        }
        s.source.nextch()
    }
    s.source.error("comment not terminated")
}
