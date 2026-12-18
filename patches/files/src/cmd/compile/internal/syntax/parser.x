// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/parser.x
module syntax

import fmt
import x.build.constraint
import io
import path.filepath
import strconv
import strings
import path
import internal.buildcfg

const DEBUG = false

const TRACE = false

struct Parser {
    file: &PosBase,
    errh: ErrorHandler,
    mode: Mode,
    pragh: PragmaHandler,
    scanner: Scanner,
    base: &PosBase,
    first: Error,
    errcnt: integer,
    pragma: Pragma,
    go_version: string,
    top: boolean,
    fnest: integer,
    xnest: integer,
    indent: [byte],
}

function (self_recv: &Parser).at_ident_char(first: boolean) -> boolean {
    return self_recv.scanner.at_ident_char(first)
}

function (self_recv: &Parser).comment(text: string) {
    self_recv.scanner.comment(text)
}

function (self_recv: &Parser).digits(base: integer, invalid: &integer) -> integer {
    return self_recv.scanner.digits(base, invalid)
}

function (self_recv: &Parser).error_atf(offset: integer, format: string, args: any...) {
    self_recv.scanner.error_atf(offset, format, args...)
}

function (self_recv: &Parser).errorf(format: string, args: any...) {
    self_recv.scanner.errorf(format, args...)
}

function (self_recv: &Parser).escape(quote: int32) -> boolean {
    return self_recv.scanner.escape(quote)
}

function (self_recv: &Parser).fill() {
    self_recv.scanner.source.fill()
}

function (self_recv: &Parser).full_comment() {
    self_recv.scanner.full_comment()
}

function (self_recv: &Parser).ident() {
    self_recv.scanner.ident()
}

function (self_recv: &Parser).line_comment() {
    self_recv.scanner.line_comment()
}

function (self_recv: &Parser).next() {
    self_recv.scanner.next()
}

function (self_recv: &Parser).nextch() {
    self_recv.scanner.source.nextch()
}

function (self_recv: &Parser).number(seen_point: boolean) {
    self_recv.scanner.number(seen_point)
}

function (self_recv: &Parser).raw_string() {
    self_recv.scanner.raw_string()
}

function (self_recv: &Parser).rewind() {
    self_recv.scanner.source.rewind()
}

function (self_recv: &Parser).rune() {
    self_recv.scanner.rune()
}

function (self_recv: &Parser).segment() -> [byte] {
    return self_recv.scanner.source.segment()
}

function (self_recv: &Parser).set_lit(kind: LitKind, ok: boolean) {
    self_recv.scanner.set_lit(kind, ok)
}

function (self_recv: &Parser).skip_comment() -> boolean {
    return self_recv.scanner.skip_comment()
}

function (self_recv: &Parser).skip_line() {
    self_recv.scanner.skip_line()
}

function (self_recv: &Parser).start() {
    self_recv.scanner.source.start()
}

function (self_recv: &Parser).std_string() {
    self_recv.scanner.std_string()
}

function (self_recv: &Parser).stop() {
    self_recv.scanner.source.stop()
}

function (mutable p: &Parser).init(file: &PosBase, r: io::Reader, errh: ErrorHandler, pragh: PragmaHandler, mode: Mode) {
    p.top = true
    p.file = file
    p.errh = errh
    p.mode = mode
    p.pragh = pragh
    p.scanner.init(r, function(line: uint, col: uint, msg: string) {
        if msg[0] != '/' {
            p.error_at(p.pos_at(line, col), msg)
            return
        }
        let text = comment_text(msg)
        if (col == COLBASE or msg[1] == '*') and strings::has_prefix(text, "line ") {
            let mutable pos = Pos {}
            if msg[1] == '/' {
                pos = make_pos(p.file, line + 1, COLBASE)
            } else {
                pos = make_pos(p.file, line, col + (msg.length() as uint))
            }
            p.update_base(pos, line, col + 2 + 5, text[5..])
            return
        }
        if strings::has_prefix(text, "go:") {
            if p.top and strings::has_prefix(msg, "//go:build") {
                {
                    let (x, err) = constraint::parse(msg)
                    if err == nil {
                        p.go_version = constraint::go_version(x)
                    }
                }
            }
            if pragh != nil {
                p.pragma = pragh(p.pos_at(line, col + 2), p.scanner.blank, text, p.pragma)
            }
        }
    }, DIRECTIVES)
    p.base = file
    p.first = nil
    p.errcnt = 0
    p.pragma = nil
    p.fnest = 0
    p.xnest = 0
    p.indent = nil
}

// Parser.take_pragma returns the current parsed pragmas
// and clears them from the parser state.
function (mutable p: &Parser).take_pragma() -> Pragma {
    let prag = p.pragma
    p.pragma = nil
    return prag
}

// Parser.clear_pragma is called at the end of a statement or
// other Go form that does NOT accept a pragma.
// It sends the pragma back to the pragma handler
// to be reported as unused.
function (mutable p: &Parser).clear_pragma() {
    if p.pragma != nil {
        p.pragh(p.pos(), p.scanner.blank, "", p.pragma)
        p.pragma = nil
    }
}

// Parser.update_base sets the current position base to a new line base at pos.
// The base's filename, line, and column values are extracted from text
// which is positioned at (tline, tcol) (only needed for error messages).
function (mutable p: &Parser).update_base(pos: Pos, tline: uint, tcol: uint, mutable text: string) {
    let (mutable i, n, ok) = trailing_digits(text)
    if i == 0 {
        return
    }
    if not ok {
        p.error_at(p.pos_at(tline, tcol + i), "invalid line number: " + text[i..])
        return
    }
    let mutable line: uint = 0
    let mutable col: uint = 0
    let (mutable i2, n2, ok2) = trailing_digits(text[..<i - 1])
    if ok2 {
        (i, i2) = (i2, i)
        (line, col) = (n2, n)
        if col == 0 or col > POS_MAX {
            p.error_at(p.pos_at(tline, tcol + i2), "invalid column number: " + text[i2..])
            return
        }
        text = text[..<i2 - 1]
    } else {
        line = n
    }
    if line == 0 or line > POS_MAX {
        p.error_at(p.pos_at(tline, tcol + i), "invalid line number: " + text[i..])
        return
    }
    let mutable filename = text[..<i - 1]
    let mutable trimmed = false
    if filename == "" and ok2 {
        filename = p.base.filename()
        trimmed = p.base.trimmed()
    } else if filename != "" {
        filename = filepath::clean(filename)
        if not filepath::is_abs(filename) {
            {
                let dir = filepath::dir(p.file.filename())
                if dir != "." {
                    filename = filepath::join(dir, filename)
                }
            }
        }
    }
    p.base = new_line_base(pos, filename, trimmed, line, col)
}

function comment_text(s: string) -> string {
    if s[..<2] == "/*" {
        return s[2..<s.length() - 2]
    }
    let mutable i = s.length()
    if s[i - 1] == '\r' {
        i -= 1
    }
    return s[2..<i]
}

function trailing_digits(text: string) -> (uint, uint, boolean) {
    let i = strings::last_index_byte(text, ':')
    if i < 0 {
        return (0, 0, false)
    }
    let (n, err) = strconv::parse_uint(text[i + 1..], 10, 0)
    return ((i + 1) as uint, n as uint, err == nil)
}

function (mutable p: &Parser).got(tok: Token_inner) -> boolean {
    if p.scanner.tok == tok {
        p.scanner.next()
        return true
    }
    return false
}

function (mutable p: &Parser).want(tok: Token_inner) {
    if not p.got(tok) {
        p.syntax_error("expected " + tokstring(tok))
        p.advance()
    }
}

// Parser.got_assign is like got(_Assign) but it also accepts ":="
// (and reports an error) for better parser error recovery.
function (mutable p: &Parser).got_assign() -> boolean {
    when p.scanner.tok is {
        DEFINE => {
            p.syntax_error("expected =")
            {
                p.scanner.next()
                return true
            }
        }
        ASSIGN => {
            p.scanner.next()
            return true
        }
    }
    return false
}

// Parser.pos_at returns the Pos value for (line, col) and the current position base.
function (p: &Parser).pos_at(line: uint, col: uint) -> Pos {
    return make_pos(p.base, line, col)
}

// Parser.error_at reports an error at the given position.
function (mutable p: &Parser).error_at(pos: Pos, msg: string) {
    let err = ErrorValue { pos: pos, msg: msg }
    if p.first == nil {
        p.first = err
    }
    p.errcnt += 1
    if p.errh == nil {
        panic(p.first)
    }
    p.errh(err)
}

// Parser.syntax_error_at reports a syntax error at the given position.
function (mutable p: &Parser).syntax_error_at(pos: Pos, mutable msg: string) {
    if TRACE {
        p.print("syntax error: " + msg)
    }
    if p.scanner.tok == EOF and p.first != nil {
        return
    }
    when {
        msg == "" => {
        }
        strings::has_prefix(msg, "in "), strings::has_prefix(msg, "at "), strings::has_prefix(msg, "after ") => {
            msg = " " + msg
        }
        strings::has_prefix(msg, "expected ") => {
            msg = ", " + msg
        }
        _ => {
            p.error_at(pos, "syntax error: " + msg)
            return
        }
    }
    let mutable tok: string = ""
    when p.scanner.tok is {
        NAME => {
            tok = "name " + p.scanner.lit
        }
        SEMI => {
            tok = p.scanner.lit
        }
        LITERAL => {
            tok = "literal " + p.scanner.lit
        }
        OPERATOR => {
            tok = p.scanner.op.string()
        }
        ASSIGN_OP => {
            tok = p.scanner.op.string() + "="
        }
        INC_OP => {
            tok = p.scanner.op.string()
            tok += tok
        }
        _ => {
            tok = tokstring(p.scanner.tok)
        }
    }
    p.error_at(pos, "syntax error: unexpected " + tok + msg)
}

// tokstring returns the English word for selected punctuation tokens
// for more readable error messages. Use tokstring (not tok.String())
// for user-facing (error) messages; use tok.String() for debugging
// output.
function tokstring(tok: Token_inner) -> string {
    when tok is {
        COMMA => {
            return "comma"
        }
        SEMI => {
            return "semicolon or newline"
        }
    }
    let s = tok.string()
    if BREAK_inner <= tok and tok <= VAR {
        return "keyword " + s
    }
    return s
}

// Convenience methods using the current token position.
function (mutable p: &Parser).pos() -> Pos {
    return p.pos_at(p.scanner.line, p.scanner.col)
}

function (mutable p: &Parser).error(msg: string) {
    p.error_at(p.pos(), msg)
}

function (mutable p: &Parser).syntax_error(msg: string) {
    p.syntax_error_at(p.pos(), msg)
}

// The stopset contains keywords that start a statement.
// They are good synchronization points in case of syntax
// errors and (usually) shouldn't be skipped over.
const STOPSET: uint64 = (1 << BREAK_inner) | (1 << CONST) | (1 << CONTINUE_inner) | (1 << DEFER_inner) | (1 << FALLTHROUGH_inner) | (1 << FOR) | (1 << GO_inner) | (1 << GOTO_inner) | (1 << IF) | (1 << RETURN) | (1 << SELECT) | (1 << SWITCH) | (1 << TYPE) | (1 << VAR)

// Parser.advance consumes tokens until it finds a token of the stopset or followlist.
// The stopset is only considered if we are inside a function (p.fnest > 0).
// The followlist is the list of valid tokens that can follow a production;
// if it is empty, exactly one (non-EOF) token is consumed to ensure progress.
function (mutable p: &Parser).advance(followlist: [Token_inner]...) {
    if TRACE {
        p.print(fmt::sprintf("advance %s", followlist))
    }
    let mutable followset: uint64 = 1 << EOF
    if followlist.length() > 0 {
        if p.fnest > 0 {
            followset |= STOPSET
        }
        for tok in followlist {
            followset |= 1 << tok
        }
    }
    while not contains(followset, p.scanner.tok) {
        if TRACE {
            p.print("skip " + p.scanner.tok.string())
        }
        p.scanner.next()
        if followlist.length() == 0 {
            break
        }
    }
    if TRACE {
        p.print("next " + p.scanner.tok.string())
    }
}

// usage: defer p.trace(msg)()
function (mutable p: &Parser).trace(msg: string) -> () -> unit {
    p.print(msg + " (")
    const TAB = ". "
    p.indent = p.indent.extend(TAB)
    return function() {
        p.indent = p.indent[..<p.indent.length() - TAB.length()]
        {
            let x = recover()
            if x != nil {
                panic(x)
            }
        }
        p.print(")")
    }
}

function (p: &Parser).print(msg: string) {
    fmt::printf("%5d: %s%s\n", p.scanner.line, p.indent, msg)
}

// SourceFile = PackageClause ";" { ImportDecl ";" } { TopLevelDecl ";" } .
function (mutable p: &Parser).file_or_nil() -> &File {
    if TRACE {
        defer p.trace("file")()
    }
    let mutable f = &File {}
    f.node.pos_field = p.pos()
    f.go_version = p.go_version
    p.top = false
    if not p.got(PACKAGE) {
        p.syntax_error("package statement must be first")
        return nil
    }
    f.pragma = p.take_pragma()
    f.pkg_name = p.name()
    p.want(SEMI)
    if p.first != nil {
        return nil
    }
    let mutable prev = IMPORT
    while p.scanner.tok != EOF {
        if p.scanner.tok == IMPORT and prev != IMPORT {
            p.syntax_error("imports must appear before other declarations")
        }
        prev = p.scanner.tok
        when p.scanner.tok is {
            IMPORT => {
                p.scanner.next()
                f.decl_list = p.append_group(f.decl_list, p.import_decl)
            }
            CONST => {
                p.scanner.next()
                f.decl_list = p.append_group(f.decl_list, p.const_decl)
            }
            TYPE => {
                p.scanner.next()
                f.decl_list = p.append_group(f.decl_list, p.type_decl)
            }
            VAR => {
                p.scanner.next()
                f.decl_list = p.append_group(f.decl_list, p.var_decl)
            }
            FUNC => {
                p.scanner.next()
                {
                    let d = p.func_decl_or_nil()
                    if d != nil {
                        f.decl_list = f.decl_list.appending(d)
                    }
                }
            }
            _ => {
                if p.scanner.tok == LBRACE and f.decl_list.length() > 0 and is_empty_func_decl(f.decl_list[f.decl_list.length() - 1]) {
                    p.syntax_error("unexpected semicolon or newline before {")
                } else {
                    p.syntax_error("non-declaration statement outside function body")
                }
                p.advance(IMPORT, CONST, TYPE, VAR, FUNC)
                continue
            }
        }
        p.clear_pragma()
        if p.scanner.tok != EOF and not p.got(SEMI) {
            p.syntax_error("after top level declaration")
            p.advance(IMPORT, CONST, TYPE, VAR, FUNC)
        }
    }
    p.clear_pragma()
    f.eof = p.pos()
    return f
}

function is_empty_func_decl(dcl: Decl) -> boolean {
    let (f, ok) = try_as<&FuncDecl>(dcl)
    return ok and f.body == nil
}

// Parser.list parses a possibly empty, sep-separated list of elements, optionally
// followed by sep, and closed by close (or EOF). sep must be one of _Comma
// or _Semi, and close must be one of _Rparen, _Rbrace, or _Rbrack.
// For each list element, f is called. Specifically, unless we're at close
// (or EOF), f is called at least once. After f returns true, no more list
// elements are accepted. list returns the position of the closing token.
// list = [ f { sep f } [sep] ] close .
function (mutable p: &Parser).list(context: string, sep: Token_inner, close: Token_inner, f: () -> boolean) -> Pos {
    if DEBUG and ((sep != COMMA and sep != SEMI) or (close != RPAREN and close != RBRACE and close != RBRACK)) {
        panic("invalid sep or close argument for list")
    }
    let mutable done = false
    while p.scanner.tok != EOF and p.scanner.tok != close and not done {
        done = f()
        if not p.got(sep) and p.scanner.tok != close {
            p.syntax_error(fmt::sprintf("in %s; possibly missing %s or %s", context, tokstring(sep), tokstring(close)))
            p.advance(RPAREN, RBRACK, RBRACE)
            if p.scanner.tok != close {
                return p.pos()
            }
        }
    }
    let pos = p.pos()
    p.want(close)
    return pos
}

// appendGroup(f) = f | "(" { f ";" } ")" . // ";" is optional before ")"
function (mutable p: &Parser).append_group(mutable list: [Decl], f: (&Group) -> Decl) -> [Decl] {
    if p.scanner.tok == LPAREN {
        let g = &Group {}
        p.clear_pragma()
        p.scanner.next()
        p.list("grouped declaration", SEMI, RPAREN, function() -> boolean {
            {
                let x = f(g)
                if x != nil {
                    list = list.appending(x)
                }
            }
            return false
        })
    } else {
        {
            let x = f(nil)
            if x != nil {
                list = list.appending(x)
            }
        }
    }
    return list
}

// ImportSpec = [ "." | PackageName ] ImportPath .
// ImportPath = string_lit .
function (mutable p: &Parser).import_decl(group: &Group) -> Decl {
    if TRACE {
        defer p.trace("importDecl")()
    }
    let mutable d = &ImportDecl {}
    d.decl.node.pos_field = p.pos()
    d.group = group
    d.pragma = p.take_pragma()
    when p.scanner.tok is {
        NAME => {
            d.local_pkg_name = p.name()
        }
        DOT => {
            d.local_pkg_name = new_name(p.pos(), ".")
            p.scanner.next()
        }
    }
    d.path = p.oliteral()
    if d.path == nil {
        p.syntax_error("missing import path")
        p.advance(SEMI, RPAREN)
        return d
    }
    if not d.path.bad and d.path.kind != STRING_LIT {
        p.syntax_error_at(d.path.expr.node.pos(), "import path must be a string")
        d.path.bad = true
    }
    return d
}

// ConstSpec = IdentifierList [ [ Type ] "=" ExpressionList ] .
function (mutable p: &Parser).const_decl(group: &Group) -> Decl {
    if TRACE {
        defer p.trace("constDecl")()
    }
    let mutable d = &ConstDecl {}
    d.decl.node.pos_field = p.pos()
    d.group = group
    d.pragma = p.take_pragma()
    d.name_list = p.name_list(p.name())
    if p.scanner.tok != EOF and p.scanner.tok != SEMI and p.scanner.tok != RPAREN {
        d.type = p.type_or_nil()
        if p.got_assign() {
            d.values = p.expr_list()
        }
    }
    return d
}

// TypeSpec = identifier [ TypeParams ] [ "=" ] Type .
function (mutable p: &Parser).type_decl(group: &Group) -> Decl {
    if TRACE {
        defer p.trace("typeDecl")()
    }
    let mutable d = &TypeDecl {}
    d.decl.node.pos_field = p.pos()
    d.group = group
    d.pragma = p.take_pragma()
    d.name = p.name()
    if p.scanner.tok == LBRACK {
        let pos = p.pos()
        p.scanner.next()
        when p.scanner.tok is {
            NAME => {
                let mutable x: Expr = p.name()
                if p.scanner.tok != LBRACK {
                    p.xnest += 1
                    x = p.binary_expr(p.pexpr(x, false), 0)
                    p.xnest -= 1
                }
                {
                    let (pname, ptype) = extract_name(x, p.scanner.tok == COMMA)
                    if pname != nil and (ptype != nil or p.scanner.tok != RBRACK) {
                        d.t_param_list = p.param_list(pname, ptype, RBRACK, true, false)
                        d.alias = p.got_assign()
                        d.type = p.type_or_nil()
                    } else {
                        d.type = p.array_type(pos, x)
                    }
                }
            }
            RBRACK => {
                p.scanner.next()
                d.type = p.slice_type(pos)
            }
            _ => {
                d.type = p.array_type(pos, nil)
            }
        }
    } else {
        d.alias = p.got_assign()
        d.type = p.type_or_nil()
    }
    if d.type == nil {
        d.type = p.bad_expr()
        p.syntax_error("in type declaration")
        p.advance(SEMI, RPAREN)
    }
    return d
}

// extract_name splits the expression x into (name, expr) if syntactically
// x can be written as name expr. The split only happens if expr is a type
// element (per the isTypeElem predicate) or if force is set.
// If x is just a name, the result is (name, nil). If the split succeeds,
// the result is (name, expr). Otherwise the result is (nil, x).
// Examples:
// x           force    name    expr
// ------------------------------------
// P*[]int     T/F      P       *[]int
// P*E         T        P       *E
// P*E         F        nil     P*E
// P([]int)    T/F      P       []int
// P(E)        T        P       E
// P(E)        F        nil     P(E)
// P*E|F|~G    T/F      P       *E|F|~G
// P*E|F|G     T        P       *E|F|G
// P*E|F|G     F        nil     P*E|F|G
function extract_name(x: Expr, force: boolean) -> (&Name, Expr) {
    when x is type {
        &Name as x => {
            return (x, nil)
        }
        &Operation as x => {
            if x.y == nil {
                break
            }
            when x.op is {
                MUL => {
                    {
                        let (name, _) = try_as<&Name>(x.x)
                        if name != nil and (force or is_type_elem(x.y)) {
                            let mutable op = *x
                            (op.x, op.y) = (op.y, nil)
                            return (name, &op)
                        }
                    }
                }
                OR => {
                    {
                        let (name, lhs) = extract_name(x.x, force or is_type_elem(x.y))
                        if name != nil and lhs != nil {
                            let mutable op = *x
                            op.x = lhs
                            return (name, &op)
                        }
                    }
                }
            }
        }
        &CallExpr as x => {
            {
                let (name, _) = try_as<&Name>(x.fun)
                if name != nil {
                    if x.arg_list.length() == 1 and not x.has_dots and (force or is_type_elem(x.arg_list[0])) {
                        // The parser doesn't keep unnecessary parentheses.
                        // Set the flag below to keep them, for testing
                        // (see go.dev/issues/69206).
                        const KEEP_PARENS = false
                        if KEEP_PARENS {
                            let mutable px = &ParenExpr {}
                            px.expr.node.pos_field = x.expr.node.pos_field
                            px.x = x.arg_list[0]
                            return (name, px)
                        } else {
                            return (name, unparen(x.arg_list[0]))
                        }
                    }
                }
            }
        }
    }
    return (nil, x)
}

// is_type_elem reports whether x is a (possibly parenthesized) type element expression.
// The result is false if x could be a type element OR an ordinary (value) expression.
function is_type_elem(x: Expr) -> boolean {
    when x is type {
        &ArrayType, &StructType, &FuncType, &InterfaceType, &SliceType, &MapType, &ChanType => {
            return true
        }
        &Operation as x => {
            return is_type_elem(x.x) or (x.y != nil and is_type_elem(x.y)) or x.op == TILDE
        }
        &ParenExpr as x => {
            return is_type_elem(x.x)
        }
    }
    return false
}

// VarSpec = IdentifierList ( Type [ "=" ExpressionList ] | "=" ExpressionList ) .
function (mutable p: &Parser).var_decl(group: &Group) -> Decl {
    if TRACE {
        defer p.trace("varDecl")()
    }
    let mutable d = &VarDecl {}
    d.decl.node.pos_field = p.pos()
    d.group = group
    d.pragma = p.take_pragma()
    d.name_list = p.name_list(p.name())
    if p.got_assign() {
        d.values = p.expr_list()
    } else {
        d.type = p.type_()
        if p.got_assign() {
            d.values = p.expr_list()
        }
    }
    return d
}

// FunctionDecl = "func" FunctionName [ TypeParams ] ( Function | Signature ) .
// FunctionName = identifier .
// Function     = Signature FunctionBody .
// MethodDecl   = "func" Receiver MethodName ( Function | Signature ) .
// Receiver     = Parameters .
function (mutable p: &Parser).func_decl_or_nil() -> &FuncDecl {
    if TRACE {
        defer p.trace("funcDecl")()
    }
    let mutable f = &FuncDecl {}
    f.decl.node.pos_field = p.pos()
    f.pragma = p.take_pragma()
    let mutable has_recv = false
    if p.got(LPAREN) {
        has_recv = true
        let rcvr = p.param_list(nil, nil, RPAREN, false, false)
        when rcvr.length() is {
            0 => {
                p.error("method has no receiver")
            }
            1 => {
                f.recv = rcvr[0]
            }
            _ => {
                p.error("method has multiple receivers")
                {
                    f.recv = rcvr[0]
                }
            }
        }
    }
    if p.scanner.tok == NAME {
        f.name = p.name()
        (f.t_param_list, f.type) = p.func_type("")
    } else {
        f.name = new_name(p.pos(), "_")
        f.type = &FuncType {}
        f.type.expr.node.pos_field = p.pos()
        let mutable msg = "expected name or ("
        if has_recv {
            msg = "expected name"
        }
        p.syntax_error(msg)
        p.advance(LBRACE, SEMI)
    }
    if p.scanner.tok == LBRACE {
        f.body = p.func_body()
    }
    return f
}

function (mutable p: &Parser).func_body() -> &BlockStmt {
    p.fnest += 1
    let errcnt = p.errcnt
    let body = p.block_stmt("")
    p.fnest -= 1
    if p.mode & CHECK_BRANCHES != 0 and errcnt == p.errcnt {
        check_branches(body, p.errh)
    }
    return body
}

function (mutable p: &Parser).expr() -> Expr {
    if TRACE {
        defer p.trace("expr")()
    }
    return p.binary_expr(nil, 0)
}

// Expression = UnaryExpr | Expression binary_op Expression .
function (mutable p: &Parser).binary_expr(mutable x: Expr, prec: integer) -> Expr {
    if x == nil {
        x = p.unary_expr()
    }
    while (p.scanner.tok == OPERATOR or p.scanner.tok == STAR) and p.scanner.prec > prec {
        let mutable t = &Operation {}
        t.expr.node.pos_field = p.pos()
        t.op = p.scanner.op
        let tprec = p.scanner.prec
        p.scanner.next()
        t.x = x
        t.y = p.binary_expr(nil, tprec)
        x = t
    }
    return x
}

// UnaryExpr = PrimaryExpr | unary_op UnaryExpr .
function (mutable p: &Parser).unary_expr() -> Expr {
    if TRACE {
        defer p.trace("unaryExpr")()
    }
    when p.scanner.tok is {
        OPERATOR, STAR => {
            when p.scanner.op is {
                MUL, ADD, SUB, NOT, XOR, TILDE => {
                    let mutable x = &Operation {}
                    x.expr.node.pos_field = p.pos()
                    x.op = p.scanner.op
                    p.scanner.next()
                    x.x = p.unary_expr()
                    return x
                }
                AND => {
                    let mutable x = &Operation {}
                    x.expr.node.pos_field = p.pos()
                    x.op = AND
                    p.scanner.next()
                    x.x = unparen(p.unary_expr())
                    return x
                }
            }
        }
        ARROW => {
            let pos = p.pos()
            p.scanner.next()
            let x = p.unary_expr()
            {
                let (_, ok) = try_as<&ChanType>(x)
                if ok {
                    let mutable dir = SEND_ONLY
                    let mutable t = x
                    while dir == SEND_ONLY {
                        let (mutable c, ok) = try_as<&ChanType>(t)
                        if not ok {
                            break
                        }
                        dir = c.dir
                        if dir == RECV_ONLY {
                            p.syntax_error("unexpected <-, expected chan")
                        }
                        c.dir = RECV_ONLY
                        t = c.elem
                    }
                    if dir == SEND_ONLY {
                        p.syntax_error(fmt::sprintf("unexpected %s, expected chan", string_val(t)))
                    }
                    return x
                }
            }
            let mutable o = &Operation {}
            o.expr.node.pos_field = pos
            o.op = RECV
            o.x = x
            return o
        }
    }
    return p.pexpr(nil, true)
}

// Parser.call_stmt parses call-like statements that can be preceded by 'defer' and 'go'.
function (mutable p: &Parser).call_stmt() -> &CallStmt {
    if TRACE {
        defer p.trace("callStmt")()
    }
    let mutable s = &CallStmt {}
    s.stmt.node.pos_field = p.pos()
    s.tok = p.scanner.tok
    p.scanner.next()
    let mutable x = p.pexpr(nil, p.scanner.tok == LPAREN)
    {
        let t = unparen(x)
        if t != x {
            p.error_at(x.pos(), fmt::sprintf("expression in %s must not be parenthesized", s.tok))
            x = t
        }
    }
    s.call = x
    return s
}

// Operand     = Literal | OperandName | MethodExpr | "(" Expression ")" .
// Literal     = BasicLit | CompositeLit | FunctionLit .
// BasicLit    = int_lit | float_lit | imaginary_lit | rune_lit | string_lit .
// OperandName = identifier | QualifiedIdent.
function (mutable p: &Parser).operand(mutable keep_parens: boolean) -> Expr {
    if TRACE {
        defer p.trace("operand " + p.scanner.tok.string())()
    }
    when p.scanner.tok is {
        NAME => {
            return p.name()
        }
        LITERAL => {
            return p.oliteral()
        }
        LPAREN => {
            let pos = p.pos()
            p.scanner.next()
            p.xnest += 1
            let mutable x = p.expr()
            p.xnest -= 1
            p.want(RPAREN)
            if p.scanner.tok == LBRACE {
                keep_parens = true
            }
            if keep_parens {
                let mutable px = &ParenExpr {}
                px.expr.node.pos_field = pos
                px.x = x
                x = px
            }
            return x
        }
        FUNC => {
            let pos = p.pos()
            p.scanner.next()
            let (_, ftyp) = p.func_type("function type")
            if p.scanner.tok == LBRACE {
                p.xnest += 1
                let mutable f = &FuncLit {}
                f.expr.node.pos_field = pos
                f.type = ftyp
                f.body = p.func_body()
                p.xnest -= 1
                return f
            }
            return ftyp
        }
        LBRACK, CHAN, MAP, STRUCT, INTERFACE => {
            return p.type_()
        }
        _ => {
            let x = p.bad_expr()
            p.syntax_error("expected expression")
            p.advance(RPAREN, RBRACK, RBRACE)
            return x
        }
    }
}

// Parser.pexpr parses a PrimaryExpr.
// PrimaryExpr =
// Operand |
// Conversion |
// PrimaryExpr Selector |
// PrimaryExpr Index |
// PrimaryExpr Slice |
// PrimaryExpr TypeAssertion |
// PrimaryExpr Arguments .
// Selector       = "." identifier .
// Index          = "[" Expression "]" .
// Slice          = "[" ( [ Expression ] ":" [ Expression ] ) |
// ( [ Expression ] ":" Expression ":" Expression )
// "]" .
// TypeAssertion  = "." "(" Type ")" .
// Arguments      = "(" [ ( ExpressionList | Type [ "," ExpressionList ] ) [ "..." ] [ "," ] ] ")" .
function (mutable p: &Parser).pexpr(mutable x: Expr, keep_parens: boolean) -> Expr {
    if TRACE {
        defer p.trace("pexpr")()
    }
    if x == nil {
        x = p.operand(keep_parens)
    }
    label loop_:
    loop {
        let pos = p.pos()
        when p.scanner.tok is {
            DOT => {
                p.scanner.next()
                when p.scanner.tok is {
                    NAME => {
                        let mutable t = &SelectorExpr {}
                        t.expr.node.pos_field = pos
                        t.x = x
                        t.sel = p.name()
                        x = t
                    }
                    LPAREN => {
                        p.scanner.next()
                        if p.got(TYPE) {
                            let mutable t = &TypeSwitchGuard {}
                            t.expr.node.pos_field = pos
                            t.x = x
                            x = t
                        } else {
                            let mutable t = &AssertExpr {}
                            t.expr.node.pos_field = pos
                            t.x = x
                            t.type = p.type_()
                            x = t
                        }
                        p.want(RPAREN)
                    }
                    _ => {
                        p.syntax_error("expected name or (")
                        p.advance(SEMI, RPAREN)
                    }
                }
            }
            LBRACK => {
                p.scanner.next()
                let mutable i: Expr = nil
                if p.scanner.tok != COLON {
                    let mutable comma: boolean = false
                    if p.scanner.tok == RBRACK {
                        p.syntax_error("expected operand")
                        i = p.bad_expr()
                    } else {
                        (i, comma) = p.type_list(false)
                    }
                    if comma or p.scanner.tok == RBRACK {
                        p.want(RBRACK)
                        let mutable t = &IndexExpr {}
                        t.expr.node.pos_field = pos
                        t.x = x
                        t.index = i
                        x = t
                        break
                    }
                }
                if not p.got(COLON) {
                    p.syntax_error("expected comma, : or ]")
                    p.advance(COMMA, COLON, RBRACK)
                }
                p.xnest += 1
                let mutable t = &SliceExpr {}
                t.expr.node.pos_field = pos
                t.x = x
                t.index[0] = i
                if p.scanner.tok != COLON and p.scanner.tok != RBRACK {
                    t.index[1] = p.expr()
                }
                if p.scanner.tok == COLON {
                    t.full = true
                    if t.index[1] == nil {
                        p.error("middle index required in 3-index slice")
                        t.index[1] = p.bad_expr()
                    }
                    p.scanner.next()
                    if p.scanner.tok != RBRACK {
                        t.index[2] = p.expr()
                    } else {
                        p.error("final index required in 3-index slice")
                        t.index[2] = p.bad_expr()
                    }
                }
                p.xnest -= 1
                p.want(RBRACK)
                x = t
            }
            LPAREN => {
                let mutable t = &CallExpr {}
                t.expr.node.pos_field = pos
                p.scanner.next()
                t.fun = x
                (t.arg_list, t.has_dots) = p.arg_list()
                x = t
            }
            LBRACE => {
                let t = unparen(x)
                let mutable complit_ok = false
                when t is type {
                    &Name, &SelectorExpr => {
                        if p.xnest >= 0 {
                            complit_ok = true
                        }
                    }
                    &IndexExpr => {
                        if p.xnest >= 0 and not is_value(t) {
                            complit_ok = true
                        }
                    }
                    &ArrayType, &SliceType, &StructType, &MapType => {
                        complit_ok = true
                    }
                }
                if not complit_ok {
                    break loop_
                }
                if t != x {
                    p.syntax_error("cannot parenthesize type in composite literal")
                }
                let mutable n = p.complitexpr()
                n.type = x
                x = n
            }
            _ => {
                break loop_
            }
        }
    }
    return x
}

// is_value reports whether x syntactically must be a value (and not a type) expression.
function is_value(x: Expr) -> boolean {
    when x is type {
        &BasicLit, &CompositeLit, &FuncLit, &SliceExpr, &AssertExpr, &TypeSwitchGuard, &CallExpr => {
            return true
        }
        &Operation as x => {
            return x.op != MUL or x.y != nil
        }
        &ParenExpr as x => {
            return is_value(x.x)
        }
        &IndexExpr as x => {
            return is_value(x.x) or is_value(x.index)
        }
    }
    return false
}

// Element = Expression | LiteralValue .
function (mutable p: &Parser).bare_complitexpr() -> Expr {
    if TRACE {
        defer p.trace("bare_complitexpr")()
    }
    if p.scanner.tok == LBRACE {
        return p.complitexpr()
    }
    return p.expr()
}

// LiteralValue = "{" [ ElementList [ "," ] ] "}" .
function (mutable p: &Parser).complitexpr() -> &CompositeLit {
    if TRACE {
        defer p.trace("complitexpr")()
    }
    let mutable x = &CompositeLit {}
    x.expr.node.pos_field = p.pos()
    p.xnest += 1
    p.want(LBRACE)
    x.rbrace = p.list("composite literal", COMMA, RBRACE, function() -> boolean {
        let mutable e = p.bare_complitexpr()
        if p.scanner.tok == COLON {
            let mutable l = &KeyValueExpr {}
            l.expr.node.pos_field = p.pos()
            p.scanner.next()
            l.key = e
            l.value = p.bare_complitexpr()
            e = l
            x.n_keys += 1
        }
        x.elem_list = x.elem_list.appending(e)
        return false
    })
    p.xnest -= 1
    return x
}

function (mutable p: &Parser).type_() -> Expr {
    if TRACE {
        defer p.trace("type_")()
    }
    let mutable typ = p.type_or_nil()
    if typ == nil {
        typ = p.bad_expr()
        p.syntax_error("expected type")
        p.advance(COMMA, COLON, SEMI, RPAREN, RBRACK, RBRACE)
    }
    return typ
}

function new_indirect(pos: Pos, typ: Expr) -> Expr {
    let mutable o = &Operation {}
    o.expr.node.pos_field = pos
    o.op = MUL
    o.x = typ
    return o
}

// Parser.type_or_nil is like type_ but it returns nil if there was no type
// instead of reporting an error.
// Type     = TypeName | TypeLit | "(" Type ")" .
// TypeName = identifier | QualifiedIdent .
// TypeLit  = ArrayType | StructType | PointerType | FunctionType | InterfaceType |
// SliceType | MapType | Channel_Type .
function (mutable p: &Parser).type_or_nil() -> Expr {
    if TRACE {
        defer p.trace("typeOrNil")()
    }
    let pos = p.pos()
    when p.scanner.tok is {
        STAR => {
            p.scanner.next()
            return new_indirect(pos, p.type_())
        }
        ARROW => {
            p.scanner.next()
            p.want(CHAN)
            let mutable t = &ChanType {}
            t.expr.node.pos_field = pos
            t.dir = RECV_ONLY
            t.elem = p.chan_elem()
            return t
        }
        FUNC => {
            p.scanner.next()
            let (_, t) = p.func_type("function type")
            return t
        }
        LBRACK => {
            p.scanner.next()
            if p.got(RBRACK) {
                return p.slice_type(pos)
            }
            return p.array_type(pos, nil)
        }
        CHAN => {
            p.scanner.next()
            let mutable t = &ChanType {}
            t.expr.node.pos_field = pos
            if p.got(ARROW) {
                t.dir = SEND_ONLY
            }
            t.elem = p.chan_elem()
            return t
        }
        MAP => {
            p.scanner.next()
            p.want(LBRACK)
            let mutable t = &MapType {}
            t.expr.node.pos_field = pos
            t.key = p.type_()
            p.want(RBRACK)
            t.value = p.type_()
            return t
        }
        STRUCT => {
            return p.struct_type()
        }
        INTERFACE => {
            return p.interface_type()
        }
        NAME => {
            return p.qualified_name(nil)
        }
        LPAREN => {
            p.scanner.next()
            let mutable t = p.type_()
            p.want(RPAREN)
            // The parser doesn't keep unnecessary parentheses.
            // Set the flag below to keep them, for testing
            // (see e.g. tests for go.dev/issue/68639).
            const KEEP_PARENS = false
            if KEEP_PARENS {
                let mutable px = &ParenExpr {}
                px.expr.node.pos_field = pos
                px.x = t
                t = px
            }
            return t
        }
    }
    return nil
}

function (mutable p: &Parser).type_instance(typ: Expr) -> Expr {
    if TRACE {
        defer p.trace("typeInstance")()
    }
    let pos = p.pos()
    p.want(LBRACK)
    let mutable x = &IndexExpr {}
    x.expr.node.pos_field = pos
    x.x = typ
    if p.scanner.tok == RBRACK {
        p.syntax_error("expected type argument list")
        x.index = p.bad_expr()
    } else {
        (x.index, _) = p.type_list(true)
    }
    p.want(RBRACK)
    return x
}

// If context != "", type parameters are not permitted.
function (mutable p: &Parser).func_type(context: string) -> ([&Field], &FuncType) {
    if TRACE {
        defer p.trace("funcType")()
    }
    let mutable typ = &FuncType {}
    typ.expr.node.pos_field = p.pos()
    let mutable tparam_list: [&Field] = nil
    if p.got(LBRACK) {
        if context != "" {
            p.syntax_error_at(typ.expr.node.pos_field, context + " must have no type parameters")
        }
        if p.scanner.tok == RBRACK {
            p.syntax_error("empty type parameter list")
            p.scanner.next()
        } else {
            tparam_list = p.param_list(nil, nil, RBRACK, true, false)
        }
    }
    p.want(LPAREN)
    typ.param_list = p.param_list(nil, nil, RPAREN, false, true)
    typ.result_list = p.func_result()
    return (tparam_list, typ)
}

// "[" has already been consumed, and pos is its position.
// If len != nil it is the already consumed array length.
function (mutable p: &Parser).array_type(pos: Pos, mutable len: Expr) -> Expr {
    if TRACE {
        defer p.trace("arrayType")()
    }
    if len == nil and not p.got(DOT_DOT_DOT) {
        p.xnest += 1
        len = p.expr()
        p.xnest -= 1
    }
    if p.scanner.tok == COMMA {
        p.syntax_error("unexpected comma; expected ]")
        p.scanner.next()
    }
    p.want(RBRACK)
    let mutable t = &ArrayType {}
    t.expr.node.pos_field = pos
    t.len = len
    t.elem = p.type_()
    return t
}

// "[" and "]" have already been consumed, and pos is the position of "[".
function (mutable p: &Parser).slice_type(pos: Pos) -> Expr {
    let mutable t = &SliceType {}
    t.expr.node.pos_field = pos
    t.elem = p.type_()
    return t
}

function (mutable p: &Parser).chan_elem() -> Expr {
    if TRACE {
        defer p.trace("chanElem")()
    }
    let mutable typ = p.type_or_nil()
    if typ == nil {
        typ = p.bad_expr()
        p.syntax_error("missing channel element type")
    }
    return typ
}

// StructType = "struct" "{" { FieldDecl ";" } "}" .
function (mutable p: &Parser).struct_type() -> &StructType {
    if TRACE {
        defer p.trace("structType")()
    }
    let mutable typ = &StructType {}
    typ.expr.node.pos_field = p.pos()
    p.want(STRUCT)
    p.want(LBRACE)
    p.list("struct type", SEMI, RBRACE, function() -> boolean {
        p.field_decl(typ)
        return false
    })
    return typ
}

// InterfaceType = "interface" "{" { ( MethodDecl | EmbeddedElem ) ";" } "}" .
function (mutable p: &Parser).interface_type() -> &InterfaceType {
    if TRACE {
        defer p.trace("interfaceType")()
    }
    let mutable typ = &InterfaceType {}
    typ.expr.node.pos_field = p.pos()
    p.want(INTERFACE)
    p.want(LBRACE)
    p.list("interface type", SEMI, RBRACE, function() -> boolean {
        let mutable f: &Field = nil
        if p.scanner.tok == NAME {
            f = p.method_decl()
        }
        if f == nil or f.name == nil {
            f = p.embedded_elem(f)
        }
        typ.method_list = typ.method_list.appending(f)
        return false
    })
    return typ
}

// Result = Parameters | Type .
function (mutable p: &Parser).func_result() -> [&Field] {
    if TRACE {
        defer p.trace("funcResult")()
    }
    if p.got(LPAREN) {
        return p.param_list(nil, nil, RPAREN, false, false)
    }
    let pos = p.pos()
    {
        let typ = p.type_or_nil()
        if typ != nil {
            let mutable f = &Field {}
            f.node.pos_field = pos
            f.type = typ
            return [f]
        }
    }
    return nil
}

function (p: &Parser).add_field(mutable styp: &StructType, pos: Pos, name: &Name, typ: Expr, tag: &BasicLit) {
    if tag != nil {
        {
            let mutable i = styp.field_list.length() - styp.tag_list.length()
            while i > 0 {
                styp.tag_list = styp.tag_list.appending(nil)
                i -= 1
            }
        }
        styp.tag_list = styp.tag_list.appending(tag)
    }
    let mutable f = &Field {}
    f.node.pos_field = pos
    f.name = name
    f.type = typ
    styp.field_list = styp.field_list.appending(f)
    if DEBUG and tag != nil and styp.field_list.length() != styp.tag_list.length() {
        panic("inconsistent struct field list")
    }
}

// FieldDecl      = (IdentifierList Type | AnonymousField) [ Tag ] .
// AnonymousField = [ "*" ] TypeName .
// Tag            = string_lit .
function (mutable p: &Parser).field_decl(styp: &StructType) {
    if TRACE {
        defer p.trace("fieldDecl")()
    }
    let pos = p.pos()
    when p.scanner.tok is {
        NAME => {
            let name = p.name()
            if p.scanner.tok == DOT or p.scanner.tok == LITERAL or p.scanner.tok == SEMI or p.scanner.tok == RBRACE {
                let typ = p.qualified_name(name)
                let tag = p.oliteral()
                p.add_field(styp, pos, nil, typ, tag)
                break
            }
            let names = p.name_list(name)
            let mutable typ: Expr = nil
            if names.length() == 1 and p.scanner.tok == LBRACK {
                typ = p.array_or_t_args()
                {
                    let (mutable typ, ok) = try_as<&IndexExpr>(typ)
                    if ok {
                        typ.x = name
                        let tag = p.oliteral()
                        p.add_field(styp, pos, nil, typ, tag)
                        break
                    }
                }
            } else {
                typ = p.type_()
            }
            let tag = p.oliteral()
            for name in names {
                p.add_field(styp, name.expr.node.pos(), name, typ, tag)
            }
        }
        STAR => {
            p.scanner.next()
            let mutable typ: Expr = nil
            if p.scanner.tok == LPAREN {
                p.syntax_error("cannot parenthesize embedded type")
                p.scanner.next()
                typ = p.qualified_name(nil)
                p.got(RPAREN)
            } else {
                typ = p.qualified_name(nil)
            }
            let tag = p.oliteral()
            p.add_field(styp, pos, nil, new_indirect(pos, typ), tag)
        }
        LPAREN => {
            p.syntax_error("cannot parenthesize embedded type")
            p.scanner.next()
            let mutable typ: Expr = nil
            if p.scanner.tok == STAR {
                let pos = p.pos()
                p.scanner.next()
                typ = new_indirect(pos, p.qualified_name(nil))
            } else {
                typ = p.qualified_name(nil)
            }
            p.got(RPAREN)
            let tag = p.oliteral()
            p.add_field(styp, pos, nil, typ, tag)
        }
        _ => {
            p.syntax_error("expected field name or embedded type")
            p.advance(SEMI, RBRACE)
        }
    }
}

function (mutable p: &Parser).array_or_t_args() -> Expr {
    if TRACE {
        defer p.trace("arrayOrTArgs")()
    }
    let pos = p.pos()
    p.want(LBRACK)
    if p.got(RBRACK) {
        return p.slice_type(pos)
    }
    let (n, comma) = p.type_list(false)
    p.want(RBRACK)
    if not comma {
        {
            let elem = p.type_or_nil()
            if elem != nil {
                let mutable t = &ArrayType {}
                t.expr.node.pos_field = pos
                t.len = n
                t.elem = elem
                return t
            }
        }
    }
    let mutable t = &IndexExpr {}
    t.expr.node.pos_field = pos
    t.index = n
    return t
}

function (mutable p: &Parser).oliteral() -> &BasicLit {
    if p.scanner.tok == LITERAL {
        let mutable b = &BasicLit {}
        b.expr.node.pos_field = p.pos()
        b.value = p.scanner.lit
        b.kind = p.scanner.kind
        b.bad = p.scanner.bad
        p.scanner.next()
        return b
    }
    return nil
}

// MethodSpec        = MethodName Signature | InterfaceTypeName .
// MethodName        = identifier .
// InterfaceTypeName = TypeName .
function (mutable p: &Parser).method_decl() -> &Field {
    if TRACE {
        defer p.trace("methodDecl")()
    }
    let mutable f = &Field {}
    f.node.pos_field = p.pos()
    let name = p.name()
    const CONTEXT = "interface method"
    when p.scanner.tok is {
        LPAREN => {
            f.name = name
            (_, f.type) = p.func_type(CONTEXT)
        }
        LBRACK => {
            let pos = p.pos()
            p.scanner.next()
            if p.scanner.tok == RBRACK {
                let pos = p.pos()
                p.scanner.next()
                if p.scanner.tok == LPAREN {
                    p.error_at(pos, "empty type parameter list")
                    f.name = name
                    (_, f.type) = p.func_type(CONTEXT)
                } else {
                    p.error_at(pos, "empty type argument list")
                    f.type = name
                }
                break
            }
            let mutable list = p.param_list(nil, nil, RBRACK, false, false)
            if list.length() == 0 {
                if p.scanner.tok == LPAREN {
                    f.name = name
                    (_, f.type) = p.func_type(CONTEXT)
                } else {
                    f.type = name
                }
                break
            }
            if list[0].name != nil {
                f.name = name
                (_, f.type) = p.func_type(CONTEXT)
                p.error_at(pos, "interface method must have no type parameters")
                break
            }
            let mutable t = &IndexExpr {}
            t.expr.node.pos_field = pos
            t.x = name
            if list.length() == 1 {
                t.index = list[0].type
            } else {
                let mutable l = &ListExpr {}
                l.expr.node.pos_field = list[0].node.pos()
                l.elem_list = ([Expr])::with_length(list.length())
                for i in 0..<list.length() {
                    l.elem_list[i] = list[i].type
                }
                t.index = l
            }
            f.type = t
        }
        _ => {
            f.type = p.qualified_name(name)
        }
    }
    return f
}

// EmbeddedElem = MethodSpec | EmbeddedTerm { "|" EmbeddedTerm } .
function (mutable p: &Parser).embedded_elem(mutable f: &Field) -> &Field {
    if TRACE {
        defer p.trace("embeddedElem")()
    }
    if f == nil {
        f = &Field {}
        f.node.pos_field = p.pos()
        f.type = p.embedded_term()
    }
    while p.scanner.tok == OPERATOR and p.scanner.op == OR {
        let mutable t = &Operation {}
        t.expr.node.pos_field = p.pos()
        t.op = OR
        p.scanner.next()
        t.x = f.type
        t.y = p.embedded_term()
        f.type = t
    }
    return f
}

// EmbeddedTerm = [ "~" ] Type .
function (mutable p: &Parser).embedded_term() -> Expr {
    if TRACE {
        defer p.trace("embeddedTerm")()
    }
    if p.scanner.tok == OPERATOR and p.scanner.op == TILDE {
        let mutable t = &Operation {}
        t.expr.node.pos_field = p.pos()
        t.op = TILDE
        p.scanner.next()
        t.x = p.type_()
        return t
    }
    let mutable t = p.type_or_nil()
    if t == nil {
        t = p.bad_expr()
        p.syntax_error("expected ~ term or type")
        p.advance(OPERATOR, SEMI, RPAREN, RBRACK, RBRACE)
    }
    return t
}

// ParameterDecl = [ IdentifierList ] [ "..." ] Type .
function (mutable p: &Parser).param_decl_or_nil(mutable name: &Name, follow: Token_inner) -> &Field {
    if TRACE {
        defer p.trace("paramDeclOrNil")()
    }
    let type_sets_ok = follow == RBRACK
    let mutable pos = p.pos()
    if name != nil {
        pos = name.expr.node.pos_field
    } else if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == TILDE {
        return p.embedded_elem(nil)
    }
    let mutable f = &Field {}
    f.node.pos_field = pos
    if p.scanner.tok == NAME or name != nil {
        if name == nil {
            name = p.name()
        }
        if p.scanner.tok == LBRACK {
            f.type = p.array_or_t_args()
            {
                let (mutable typ, ok) = try_as<&IndexExpr>(f.type)
                if ok {
                    typ.x = name
                } else {
                    f.name = name
                }
            }
            if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == OR {
                f = p.embedded_elem(f)
            }
            return f
        }
        if p.scanner.tok == DOT {
            f.type = p.qualified_name(name)
            if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == OR {
                f = p.embedded_elem(f)
            }
            return f
        }
        if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == OR {
            f.type = name
            return p.embedded_elem(f)
        }
        f.name = name
    }
    if p.scanner.tok == DOT_DOT_DOT {
        let mutable t = &DotsType {}
        t.expr.node.pos_field = p.pos()
        p.scanner.next()
        t.elem = p.type_or_nil()
        if t.elem == nil {
            f.type = p.bad_expr()
            p.syntax_error("... is missing type")
        } else {
            f.type = t
        }
        return f
    }
    if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == TILDE {
        f.type = p.embedded_elem(nil).type
        return f
    }
    f.type = p.type_or_nil()
    if type_sets_ok and p.scanner.tok == OPERATOR and p.scanner.op == OR and f.type != nil {
        f = p.embedded_elem(f)
    }
    if f.name != nil or f.type != nil {
        return f
    }
    p.syntax_error("expected " + tokstring(follow))
    p.advance(COMMA, follow)
    return nil
}

// Parameters    = "(" [ ParameterList [ "," ] ] ")" .
// ParameterList = ParameterDecl { "," ParameterDecl } .
// "(" or "[" has already been consumed.
// If name != nil, it is the first name after "(" or "[".
// If typ != nil, name must be != nil, and (name, typ) is the first field in the list.
// In the result list, either all fields have a name, or no field has a name.
function (mutable p: &Parser).param_list(mutable name: &Name, mutable typ: Expr, close: Token_inner, require_names: boolean, dddok: boolean) -> [&Field] {
    let mutable list: [&Field] = nil
    if TRACE {
        defer p.trace("paramList")()
    }
    if name != nil and typ != nil and p.scanner.tok == close {
        p.scanner.next()
        let mutable par = &Field {}
        par.node.pos_field = name.expr.node.pos_field
        par.name = name
        par.type = typ
        return [par]
    }
    let mutable named: integer = 0
    let mutable typed: integer = 0
    let end = p.list("parameter list", COMMA, close, function() -> boolean {
        let mutable par: &Field = nil
        if typ != nil {
            if DEBUG and name == nil {
                panic("initial type provided without name")
            }
            par = &Field {}
            par.node.pos_field = name.expr.node.pos_field
            par.name = name
            par.type = typ
        } else {
            par = p.param_decl_or_nil(name, close)
        }
        name = nil
        typ = nil
        if par != nil {
            if DEBUG and par.name == nil and par.type == nil {
                panic("parameter without name or type")
            }
            if par.name != nil and par.type != nil {
                named += 1
            }
            if par.type != nil {
                typed += 1
            }
            list = list.appending(par)
        }
        return false
    })
    if list.length() == 0 {
        return list
    }
    if named == 0 and not require_names {
        for par in list {
            {
                let typ = par.name
                if typ != nil {
                    par.type = typ
                    par.name = nil
                }
            }
        }
    } else if named != list.length() {
        let mutable err_pos = Pos {}
        let mutable typ: Expr = nil
        {
            let mutable i = list.length() - 1
            while i >= 0 {
                let mutable par = list[i]
                if par.type != nil {
                    typ = par.type
                    if par.name == nil {
                        err_pos = start_pos(typ)
                        par.name = new_name(err_pos, "_")
                    }
                } else if typ != nil {
                    par.type = typ
                } else {
                    err_pos = par.name.expr.node.pos()
                    let mutable t = p.bad_expr()
                    t.expr.node.pos_field = err_pos
                    par.type = t
                }
                i -= 1
            }
        }
        if err_pos.is_known() {
            let mutable msg: string = ""
            if named == typed {
                err_pos = end
                if require_names {
                    msg = "missing type constraint"
                } else {
                    msg = "missing parameter type"
                }
            } else {
                if require_names {
                    msg = "missing type parameter name"
                    if list.length() == 1 {
                        msg += " or invalid array length"
                    }
                } else {
                    msg = "missing parameter name"
                }
            }
            p.syntax_error_at(err_pos, msg)
        }
    }
    let mutable first = true
    for (i, f) in list {
        {
            let (t, _) = try_as<&DotsType>(f.type)
            if t != nil and (not dddok or i + 1 < list.length()) {
                if first {
                    first = false
                    if dddok {
                        p.error_at(t.expr.node.pos_field, "can only use ... with final parameter")
                    } else {
                        p.error_at(t.expr.node.pos_field, "invalid use of ...")
                    }
                }
                f.type = t.elem
            }
        }
    }
    return list
}

function (mutable p: &Parser).bad_expr() -> &BadExpr {
    let mutable b = &BadExpr {}
    b.expr.node.pos_field = p.pos()
    return b
}

// SimpleStmt = EmptyStmt | ExpressionStmt | SendStmt | IncDecStmt | Assignment | ShortVarDecl .
function (mutable p: &Parser).simple_stmt(mutable lhs: Expr, keyword: Token_inner) -> SimpleStmt {
    if TRACE {
        defer p.trace("simpleStmt")()
    }
    if keyword == FOR and p.scanner.tok == RANGE {
        if DEBUG and lhs != nil {
            panic("invalid call of simpleStmt")
        }
        return p.new_range_clause(nil, false)
    }
    if lhs == nil {
        lhs = p.expr_list()
    }
    {
        let (_, ok) = try_as<&ListExpr>(lhs)
        if not ok and p.scanner.tok != ASSIGN and p.scanner.tok != DEFINE {
            let pos = p.pos()
            when p.scanner.tok is {
                ASSIGN_OP => {
                    let op = p.scanner.op
                    p.scanner.next()
                    return p.new_assign_stmt(pos, op, lhs, p.expr())
                }
                INC_OP => {
                    let op = p.scanner.op
                    p.scanner.next()
                    return p.new_assign_stmt(pos, op, lhs, nil)
                }
                ARROW => {
                    let mutable s = &SendStmt {}
                    s.simple_stmt.stmt.node.pos_field = pos
                    p.scanner.next()
                    s.chan = lhs
                    s.value = p.expr()
                    return s
                }
                _ => {
                    let mutable s = &ExprStmt {}
                    s.simple_stmt.stmt.node.pos_field = lhs.pos()
                    s.x = lhs
                    return s
                }
            }
        }
    }
    when p.scanner.tok is {
        ASSIGN, DEFINE => {
            let pos = p.pos()
            let mutable op: Operator = 0
            if p.scanner.tok == DEFINE {
                op = DEF
            }
            p.scanner.next()
            if keyword == FOR and p.scanner.tok == RANGE {
                return p.new_range_clause(lhs, op == DEF)
            }
            let rhs = p.expr_list()
            {
                let (mutable x, ok) = try_as<&TypeSwitchGuard>(rhs)
                if ok and keyword == SWITCH and op == DEF {
                    {
                        let (lhs, ok) = try_as<&Name>(lhs)
                        if ok {
                            x.lhs = lhs
                            let mutable s = &ExprStmt {}
                            s.simple_stmt.stmt.node.pos_field = x.expr.node.pos()
                            s.x = x
                            return s
                        }
                    }
                }
            }
            return p.new_assign_stmt(pos, op, lhs, rhs)
        }
        _ => {
            p.syntax_error("expected := or = or comma")
            p.advance(SEMI, RBRACE)
            {
                let (x, ok) = try_as<&ListExpr>(lhs)
                if ok {
                    lhs = x.elem_list[0]
                }
            }
            let mutable s = &ExprStmt {}
            s.simple_stmt.stmt.node.pos_field = lhs.pos()
            s.x = lhs
            return s
        }
    }
}

function (mutable p: &Parser).new_range_clause(lhs: Expr, def: boolean) -> &RangeClause {
    let mutable r = &RangeClause {}
    r.simple_stmt.stmt.node.pos_field = p.pos()
    p.scanner.next()
    r.lhs = lhs
    r.def = def
    r.x = p.expr()
    return r
}

function (p: &Parser).new_assign_stmt(pos: Pos, op: Operator, lhs: Expr, rhs: Expr) -> &AssignStmt {
    let mutable a = &AssignStmt {}
    a.simple_stmt.stmt.node.pos_field = pos
    a.op = op
    a.lhs = lhs
    a.rhs = rhs
    return a
}

function (mutable p: &Parser).labeled_stmt_or_nil(label: &Name) -> Stmt {
    if TRACE {
        defer p.trace("labeledStmt")()
    }
    let mutable s = &LabeledStmt {}
    s.stmt_2.node.pos_field = p.pos()
    s.label = label
    p.want(COLON)
    if p.scanner.tok == RBRACE {
        let mutable e = &EmptyStmt {}
        e.simple_stmt.stmt.node.pos_field = p.pos()
        s.stmt = e
        return s
    }
    s.stmt = p.stmt_or_nil()
    if s.stmt != nil {
        return s
    }
    p.syntax_error_at(s.stmt_2.node.pos_field, "missing statement after label")
    return nil
}

// context must be a non-empty string unless we know that p.tok == _Lbrace.
function (mutable p: &Parser).block_stmt(context: string) -> &BlockStmt {
    if TRACE {
        defer p.trace("blockStmt")()
    }
    let mutable s = &BlockStmt {}
    s.stmt.node.pos_field = p.pos()
    if not p.got(LBRACE) {
        p.syntax_error("expected { after " + context)
        p.advance(NAME, RBRACE)
        s.rbrace = p.pos()
        if p.got(RBRACE) {
            return s
        }
    }
    s.list = p.stmt_list()
    s.rbrace = p.pos()
    p.want(RBRACE)
    return s
}

function (mutable p: &Parser).decl_stmt(f: (&Group) -> Decl) -> &DeclStmt {
    if TRACE {
        defer p.trace("declStmt")()
    }
    let mutable s = &DeclStmt {}
    s.stmt.node.pos_field = p.pos()
    p.scanner.next()
    s.decl_list = p.append_group(nil, f)
    return s
}

function (mutable p: &Parser).for_stmt() -> Stmt {
    if TRACE {
        defer p.trace("forStmt")()
    }
    let mutable s = &ForStmt {}
    s.stmt.node.pos_field = p.pos()
    (s.init, s.cond, s.post) = p.header(FOR)
    s.body = p.block_stmt("for clause")
    return s
}

function (mutable p: &Parser).header(keyword: Token_inner) -> (SimpleStmt, Expr, SimpleStmt) {
    let mutable init: SimpleStmt = nil
    let mutable cond: Expr = nil
    let mutable post: SimpleStmt = nil
    p.want(keyword)
    if p.scanner.tok == LBRACE {
        if keyword == IF {
            p.syntax_error("missing condition in if statement")
            cond = p.bad_expr()
        }
        return (init, cond, post)
    }
    let outer = p.xnest
    p.xnest = -1
    if p.scanner.tok != SEMI {
        if p.got(VAR) {
            p.syntax_error(fmt::sprintf("var declaration not allowed in %s initializer", keyword.string()))
        }
        init = p.simple_stmt(nil, keyword)
        {
            let (_, ok) = try_as<&RangeClause>(init)
            if ok {
                p.xnest = outer
                return (init, cond, post)
            }
        }
    }
    let mutable cond_stmt: SimpleStmt = nil
    let mutable semi = struct { pos: Pos, lit: string } {}
    if p.scanner.tok != LBRACE {
        if p.scanner.tok == SEMI {
            semi.pos = p.pos()
            semi.lit = p.scanner.lit
            p.scanner.next()
        } else {
            p.want(LBRACE)
            if p.scanner.tok != LBRACE {
                p.advance(LBRACE, RBRACE)
            }
        }
        if keyword == FOR {
            if p.scanner.tok != SEMI {
                if p.scanner.tok == LBRACE {
                    p.syntax_error("expected for loop condition")
                    jump done
                }
                cond_stmt = p.simple_stmt(nil, 0)
            }
            p.want(SEMI)
            if p.scanner.tok != LBRACE {
                post = p.simple_stmt(nil, 0)
                {
                    let (mutable a, _) = try_as<&AssignStmt>(post)
                    if a != nil and a.op == DEF {
                        p.syntax_error_at(a.simple_stmt.stmt.node.pos(), "cannot declare in post statement of for loop")
                    }
                }
            }
        } else if p.scanner.tok != LBRACE {
            cond_stmt = p.simple_stmt(nil, keyword)
        }
    } else {
        cond_stmt = init
        init = nil
    }
    label done:
    {
        let s = cond_stmt
        when s is type {
            nil => {
                if keyword == IF and semi.pos.is_known() {
                    if semi.lit != "semicolon" {
                        p.syntax_error_at(semi.pos, fmt::sprintf("unexpected %s, expected { after if clause", semi.lit))
                    } else {
                        p.syntax_error_at(semi.pos, "missing condition in if statement")
                    }
                    let mutable b = &BadExpr {}
                    b.expr.node.pos_field = semi.pos
                    cond = b
                }
            }
            &ExprStmt as s => {
                cond = s.x
            }
            _ => {
                let mutable str: string = ""
                {
                    let (as, ok) = try_as<&AssignStmt>(s)
                    if ok and as.op == 0 {
                        str = "assignment " + emphasize(as.lhs) + " = " + emphasize(as.rhs)
                    } else {
                        str = string_val(s)
                    }
                }
                p.syntax_error_at(s.pos(), fmt::sprintf("cannot use %s as value", str))
            }
        }
    }
    p.xnest = outer
    return (init, cond, post)
}

// emphasize returns a string representation of x, with (top-level)
// binary expressions emphasized by enclosing them in parentheses.
function emphasize(x: Expr) -> string {
    let s = string_val(x)
    {
        let (op, _) = try_as<&Operation>(x)
        if op != nil and op.y != nil {
            return "(" + s + ")"
        }
    }
    return s
}

function (mutable p: &Parser).if_stmt() -> &IfStmt {
    if TRACE {
        defer p.trace("ifStmt")()
    }
    let mutable s = &IfStmt {}
    s.stmt.node.pos_field = p.pos()
    (s.init, s.cond, _) = p.header(IF)
    s.then = p.block_stmt("if clause")
    if p.got(ELSE) {
        when p.scanner.tok is {
            IF => {
                s.else = p.if_stmt()
            }
            LBRACE => {
                s.else = p.block_stmt("")
            }
            _ => {
                p.syntax_error("else must be followed by if or statement block")
                p.advance(NAME, RBRACE)
            }
        }
    }
    return s
}

function (mutable p: &Parser).switch_stmt() -> &SwitchStmt {
    if TRACE {
        defer p.trace("switchStmt")()
    }
    let mutable s = &SwitchStmt {}
    s.stmt.node.pos_field = p.pos()
    (s.init, s.tag, _) = p.header(SWITCH)
    if not p.got(LBRACE) {
        p.syntax_error("missing { after switch clause")
        p.advance(CASE, DEFAULT, RBRACE)
    }
    while p.scanner.tok != EOF and p.scanner.tok != RBRACE {
        s.body = s.body.appending(p.case_clause())
    }
    s.rbrace = p.pos()
    p.want(RBRACE)
    return s
}

function (mutable p: &Parser).select_stmt() -> &SelectStmt {
    if TRACE {
        defer p.trace("selectStmt")()
    }
    let mutable s = &SelectStmt {}
    s.stmt.node.pos_field = p.pos()
    p.want(SELECT)
    if not p.got(LBRACE) {
        p.syntax_error("missing { after select clause")
        p.advance(CASE, DEFAULT, RBRACE)
    }
    while p.scanner.tok != EOF and p.scanner.tok != RBRACE {
        s.body = s.body.appending(p.comm_clause())
    }
    s.rbrace = p.pos()
    p.want(RBRACE)
    return s
}

function (mutable p: &Parser).case_clause() -> &CaseClause {
    if TRACE {
        defer p.trace("caseClause")()
    }
    let mutable c = &CaseClause {}
    c.node.pos_field = p.pos()
    when p.scanner.tok is {
        CASE => {
            p.scanner.next()
            c.cases = p.expr_list()
        }
        DEFAULT => {
            p.scanner.next()
        }
        _ => {
            p.syntax_error("expected case or default or }")
            p.advance(COLON, CASE, DEFAULT, RBRACE)
        }
    }
    c.colon = p.pos()
    p.want(COLON)
    c.body = p.stmt_list()
    return c
}

function (mutable p: &Parser).comm_clause() -> &CommClause {
    if TRACE {
        defer p.trace("commClause")()
    }
    let mutable c = &CommClause {}
    c.node.pos_field = p.pos()
    when p.scanner.tok is {
        CASE => {
            p.scanner.next()
            c.comm = p.simple_stmt(nil, 0)
        }
        DEFAULT => {
            p.scanner.next()
        }
        _ => {
            p.syntax_error("expected case or default or }")
            p.advance(COLON, CASE, DEFAULT, RBRACE)
        }
    }
    c.colon = p.pos()
    p.want(COLON)
    c.body = p.stmt_list()
    return c
}

// Parser.stmt_or_nil parses a statement if one is present, or else returns nil.
// Statement =
// Declaration | LabeledStmt | SimpleStmt |
// GoStmt | ReturnStmt | BreakStmt | ContinueStmt | GotoStmt |
// FallthroughStmt | Block | IfStmt | SwitchStmt | SelectStmt | ForStmt |
// DeferStmt .
function (mutable p: &Parser).stmt_or_nil() -> Stmt {
    if TRACE {
        defer p.trace("stmt " + p.scanner.tok.string())()
    }
    if p.scanner.tok == NAME {
        p.clear_pragma()
        let lhs = p.expr_list()
        {
            let (label, ok) = try_as<&Name>(lhs)
            if ok and p.scanner.tok == COLON {
                return p.labeled_stmt_or_nil(label)
            }
        }
        return p.simple_stmt(lhs, 0)
    }
    when p.scanner.tok is {
        VAR => {
            return p.decl_stmt(p.var_decl)
        }
        CONST => {
            return p.decl_stmt(p.const_decl)
        }
        TYPE => {
            return p.decl_stmt(p.type_decl)
        }
    }
    p.clear_pragma()
    when p.scanner.tok is {
        LBRACE => {
            return p.block_stmt("")
        }
        OPERATOR, STAR => {
            when p.scanner.op is {
                ADD, SUB, MUL, AND, XOR, NOT => {
                    return p.simple_stmt(nil, 0)
                }
            }
        }
        LITERAL, FUNC, LPAREN, LBRACK, STRUCT, MAP, CHAN, INTERFACE, ARROW => {
            return p.simple_stmt(nil, 0)
        }
        FOR => {
            return p.for_stmt()
        }
        SWITCH => {
            return p.switch_stmt()
        }
        SELECT => {
            return p.select_stmt()
        }
        IF => {
            return p.if_stmt()
        }
        FALLTHROUGH_inner => {
            let mutable s = &BranchStmt {}
            s.stmt.node.pos_field = p.pos()
            p.scanner.next()
            s.tok = FALLTHROUGH_inner
            return s
        }
        BREAK_inner, CONTINUE_inner => {
            let mutable s = &BranchStmt {}
            s.stmt.node.pos_field = p.pos()
            s.tok = p.scanner.tok
            p.scanner.next()
            if p.scanner.tok == NAME {
                s.label = p.name()
            }
            return s
        }
        GO_inner, DEFER_inner => {
            return p.call_stmt()
        }
        GOTO_inner => {
            let mutable s = &BranchStmt {}
            s.stmt.node.pos_field = p.pos()
            s.tok = GOTO_inner
            p.scanner.next()
            s.label = p.name()
            return s
        }
        RETURN => {
            let mutable s = &ReturnStmt {}
            s.stmt.node.pos_field = p.pos()
            p.scanner.next()
            if p.scanner.tok != SEMI and p.scanner.tok != RBRACE {
                s.results = p.expr_list()
            }
            return s
        }
        SEMI => {
            let mutable s = &EmptyStmt {}
            s.simple_stmt.stmt.node.pos_field = p.pos()
            return s
        }
    }
    return nil
}

// StatementList = { Statement ";" } .
function (mutable p: &Parser).stmt_list() -> [Stmt] {
    let mutable l: [Stmt] = nil
    if TRACE {
        defer p.trace("stmtList")()
    }
    while p.scanner.tok != EOF and p.scanner.tok != RBRACE and p.scanner.tok != CASE and p.scanner.tok != DEFAULT {
        let s = p.stmt_or_nil()
        p.clear_pragma()
        if s == nil {
            break
        }
        l = l.appending(s)
        if not p.got(SEMI) and p.scanner.tok != RBRACE {
            p.syntax_error("at end of statement")
            p.advance(SEMI, RBRACE, CASE, DEFAULT)
            p.got(SEMI)
        }
    }
    return l
}

// Parser.arg_list parses a possibly empty, comma-separated list of arguments,
// optionally followed by a comma (if not empty), and closed by ")".
// The last argument may be followed by "...".
// argList = [ arg { "," arg } [ "..." ] [ "," ] ] ")" .
function (mutable p: &Parser).arg_list() -> ([Expr], boolean) {
    let mutable list: [Expr] = nil
    let mutable has_dots: boolean = false
    if TRACE {
        defer p.trace("argList")()
    }
    p.xnest += 1
    p.list("argument list", COMMA, RPAREN, function() -> boolean {
        list = list.appending(p.expr())
        has_dots = p.got(DOT_DOT_DOT)
        return has_dots
    })
    p.xnest -= 1
    return (list, has_dots)
}

function (mutable p: &Parser).name() -> &Name {
    if p.scanner.tok == NAME {
        let n = new_name(p.pos(), p.scanner.lit)
        p.scanner.next()
        return n
    }
    let n = new_name(p.pos(), "_")
    p.syntax_error("expected name")
    p.advance()
    return n
}

// IdentifierList = identifier { "," identifier } .
// The first name must be provided.
function (mutable p: &Parser).name_list(first: &Name) -> [&Name] {
    if TRACE {
        defer p.trace("nameList")()
    }
    if DEBUG and first == nil {
        panic("first name not provided")
    }
    let mutable l: [&Name] = [first]
    while p.got(COMMA) {
        l = l.appending(p.name())
    }
    return l
}

// The first name may be provided, or nil.
function (mutable p: &Parser).qualified_name(name: &Name) -> Expr {
    if TRACE {
        defer p.trace("qualifiedName")()
    }
    let mutable x: Expr = nil
    when {
        name != nil => {
            x = name
        }
        p.scanner.tok == NAME => {
            x = p.name()
        }
        _ => {
            x = new_name(p.pos(), "_")
            p.syntax_error("expected name")
            p.advance(DOT, SEMI, RBRACE)
        }
    }
    if p.scanner.tok == DOT {
        let mutable s = &SelectorExpr {}
        s.expr.node.pos_field = p.pos()
        p.scanner.next()
        s.x = x
        s.sel = p.name()
        x = s
    }
    if p.scanner.tok == LBRACK {
        x = p.type_instance(x)
    }
    return x
}

// ExpressionList = Expression { "," Expression } .
function (mutable p: &Parser).expr_list() -> Expr {
    if TRACE {
        defer p.trace("exprList")()
    }
    let mutable x = p.expr()
    if p.got(COMMA) {
        let mutable list: [Expr] = [x, p.expr()]
        while p.got(COMMA) {
            list = list.appending(p.expr())
        }
        let mutable t = &ListExpr {}
        t.expr.node.pos_field = x.pos()
        t.elem_list = list
        x = t
    }
    return x
}

// Parser.type_list parses a non-empty, comma-separated list of types,
// optionally followed by a comma. If strict is set to false,
// the first element may also be a (non-type) expression.
// If there is more than one argument, the result is a *ListExpr.
// The comma result indicates whether there was a (separating or
// trailing) comma.
// typeList = arg { "," arg } [ "," ] .
function (mutable p: &Parser).type_list(strict: boolean) -> (Expr, boolean) {
    let mutable x: Expr = nil
    let mutable comma: boolean = false
    if TRACE {
        defer p.trace("typeList")()
    }
    p.xnest += 1
    if strict {
        x = p.type_()
    } else {
        x = p.expr()
    }
    if p.got(COMMA) {
        comma = true
        {
            let mutable t = p.type_or_nil()
            if t != nil {
                let mutable list: [Expr] = [x, t]
                while p.got(COMMA) {
                    {
                        t = p.type_or_nil()
                        if t == nil {
                            break
                        }
                    }
                    list = list.appending(t)
                }
                let mutable l = &ListExpr {}
                l.expr.node.pos_field = x.pos()
                l.elem_list = list
                x = l
            }
        }
    }
    p.xnest -= 1
    return (x, comma)
}

// unparen returns e with any enclosing parentheses stripped.
export function unparen(mutable x: Expr) -> Expr {
    loop {
        let (p, ok) = try_as<&ParenExpr>(x)
        if not ok {
            break
        }
        x = p.x
    }
    return x
}

// unpack_list_expr unpacks a *ListExpr into a []Expr.
export function unpack_list_expr(x: Expr) -> [Expr] {
    {
        let x = x
        when x is type {
            nil => {
                return nil
            }
            &ListExpr as x => {
                return x.elem_list
            }
            _ => {
                return [x]
            }
        }
    }
}

// Copyright 2026 The X Language Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/x_parser.x

struct XToken {
    tok: XTok,
    lit: string,
    bad: boolean,
    kind: LitKind,
    op: Operator,
    prec: integer,
    line: uint,
    col: uint,
}

struct XDirective {
    tok_idx: integer,
    line: uint,
    col: uint,
    text: string,
    blank: boolean,
}

struct XParser {
    file: &PosBase,
    base: &PosBase,
    errh: ErrorHandler,
    pragh: PragmaHandler,
    mode: Mode,
    first: Error,
    errcnt: integer,
    tokens: [XToken],
    idx: integer,
    directives: [XDirective],
    dir_idx: integer,
    pragma: Pragma,
    tok: XTok,
    lit: string,
    bad: boolean,
    kind: LitKind,
    op: Operator,
    prec: integer,
    line: uint,
    col: uint,
    fnest: integer,
    xnest: integer,
    speculative: integer,
    pending_gt: integer,
    angle_depth: integer,
    last_line: uint,
    synth_seq: integer,
    stop_at_pattern_or: boolean,
    has_skipped_targets: boolean,
}

function parse_x(base: &PosBase, src: io::Reader, errh: ErrorHandler, pragh: PragmaHandler, mode: Mode) -> (_: &File, mutable first: Error) {
    defer function() {
        {
            let r = recover()
            if r != nil {
                {
                    let (err, ok) = try_as<ErrorValue>(r)
                    if ok {
                        first = err
                        return
                    }
                }
                panic(r)
            }
        }
    }()
    let mutable p = XParser {}
    p.init(base, src, errh, pragh, mode)
    let f = p.parse_file()
    if p.errcnt > 0 and p.first != nil and f != nil and f.pkg_name == nil {
        return (nil, p.first)
    }
    return (f, p.first)
}

function (mutable p: &XParser).init(base: &PosBase, src: io::Reader, errh: ErrorHandler, pragh: PragmaHandler, mode: Mode) {
    p.file = base
    p.base = base
    p.errh = errh
    p.pragh = pragh
    p.mode = mode
    let mutable sc = XScanner {}
    sc.init(src, function(line: uint, col: uint, msg: string) {
        p.error_at(p.pos_at(line, col), msg)
    }, function(line: uint, col: uint, text: string, blank: boolean) {
        p.directives = p.directives.appending(XDirective { tok_idx: p.tokens.length(), line: line, col: col, text: text, blank: blank })
    })
    loop {
        sc.next()
        let tok = XToken { tok: sc.tok, lit: sc.lit, bad: sc.bad, kind: sc.kind, op: sc.op, prec: sc.prec, line: sc.line, col: sc.col }
        p.tokens = p.tokens.appending(tok)
        if sc.tok == XT_EOF {
            break
        }
    }
    p.idx = 0
    p.dir_idx = 0
    p.sync_cur()
}

function (mutable p: &XParser).sync_cur() {
    if p.idx >= p.tokens.length() {
        let last = p.tokens[p.tokens.length() - 1]
        p.tok = XT_EOF
        p.lit = ""
        p.bad = false
        p.kind = 0
        p.op = 0
        p.prec = 0
        p.line = last.line
        p.col = last.col
        return
    }
    let t = p.tokens[p.idx]
    p.tok = t.tok
    p.lit = t.lit
    p.bad = t.bad
    p.kind = t.kind
    p.op = t.op
    p.prec = t.prec
    p.line = t.line
    p.col = t.col
}

function (mutable p: &XParser).consume_directives_up_to(tok_idx: integer) {
    if p.pragh == nil {
        return
    }
    while p.dir_idx < p.directives.length() and p.directives[p.dir_idx].tok_idx <= tok_idx {
        let d = p.directives[p.dir_idx]
        p.dir_idx += 1
        p.pragma = p.pragh(p.pos_at(d.line, d.col), d.blank, d.text, p.pragma)
    }
}

function (mutable p: &XParser).skip_directives_up_to(tok_idx: integer) {
    while p.dir_idx < p.directives.length() and p.directives[p.dir_idx].tok_idx <= tok_idx {
        p.dir_idx += 1
    }
    p.pragma = nil
}

function (mutable p: &XParser).consume_directives_up_to_cur() {
    p.consume_directives_up_to(p.idx)
}

function (mutable p: &XParser).next() {
    if p.idx < p.tokens.length() {
        p.last_line = p.tokens[p.idx].line
    }
    if p.idx < p.tokens.length() - 1 {
        p.idx += 1
    }
    p.sync_cur()
    if p.fnest > 0 or p.xnest > 0 {
        p.consume_directives_up_to_cur()
    }
}

struct XParserState {
    idx: integer,
    dir_idx: integer,
    pragma: Pragma,
    pending_gt: integer,
    angle_depth: integer,
    last_line: uint,
}

function (p: &XParser).save() -> XParserState {
    return XParserState {
        idx: p.idx,
        dir_idx: p.dir_idx,
        pragma: p.pragma,
        pending_gt: p.pending_gt,
        angle_depth: p.angle_depth,
        last_line: p.last_line,
    }
}

function (mutable p: &XParser).restore(st: XParserState) {
    p.idx = st.idx
    p.dir_idx = st.dir_idx
    p.pragma = st.pragma
    p.pending_gt = st.pending_gt
    p.angle_depth = st.angle_depth
    p.last_line = st.last_line
    p.sync_cur()
}

function (p: &XParser).at_closing_angle() -> boolean {
    return p.pending_gt > 0 or (p.tok == XT_OP and (p.op == GTR or p.op == SHR))
}

function (mutable p: &XParser).consume_closing_angle() -> boolean {
    if p.pending_gt > 0 {
        p.pending_gt -= 1
        return true
    }
    if p.tok == XT_OP and p.op == GTR {
        p.next()
        return true
    }
    if p.tok == XT_OP and p.op == SHR {
        p.next()
        p.pending_gt += 1
        return true
    }
    return false
}

function (p: &XParser).peek_tok(offset: integer) -> XToken {
    let mutable i = p.idx + offset
    if i < 0 {
        i = 0
    }
    if i >= p.tokens.length() {
        return p.tokens[p.tokens.length() - 1]
    }
    return p.tokens[i]
}

function (p: &XParser).pos_at(line: uint, col: uint) -> Pos {
    return make_pos(p.base, line, col)
}

function (mutable p: &XParser).pos() -> Pos {
    return p.pos_at(p.line, p.col)
}

function (mutable p: &XParser).error_at(pos: Pos, msg: string) {
    if p.speculative > 0 {
        p.errcnt += 1
        return
    }
    let err = ErrorValue { pos: pos, msg: msg }
    if p.first == nil {
        p.first = err
    }
    p.errcnt += 1
    if p.errh == nil {
        panic(p.first)
    }
    p.errh(err)
}

function (mutable p: &XParser).syntax_error(mutable msg: string) {
    let pos = p.pos()
    if p.tok == XT_EOF {
        msg = "syntax error: unexpected EOF"
    } else {
        let mutable detail = p.tok.string()
        if p.tok == XT_SEMI and p.lit == "newline" {
            detail = "newline"
        } else if p.lit != "" and p.lit != detail and p.tok != XT_SEMI and p.tok != XT_EOF {
            detail += " " + fmt::sprintf("%q", p.lit)
        }
        msg = "syntax error: " + msg + " (got " + detail + ")"
        let mutable hint = ""
        let nxt = p.peek_tok(1)
        if p.tok == XT_SEMI and p.lit == "newline" {
            hint = "; newline not allowed here; join the line or add ';'"
        } else if p.tok == XT_OP and p.op == ADD and nxt.tok == XT_OP and nxt.op == ADD {
            hint = "; X has no '++'; write 'x += 1' instead"
        } else if p.tok == XT_OP and p.op == SUB and nxt.tok == XT_OP and nxt.op == SUB {
            hint = "; X has no '--'; write 'x -= 1' instead"
        } else if p.tok == XT_OP and p.op == LSS and nxt.tok == XT_OP and nxt.op == SUB {
            hint = "; use channel.receive() or channel.send(value) instead of '<-'"
        } else if p.tok == XT_AND and nxt.tok == XT_OP and nxt.op == XOR {
            hint = "; write '& ~' instead of '&^'"
        } else if p.tok == XT_DOT and nxt.tok == XT_LIT {
            hint = "; dot imports are not X syntax; import the package with a name"
        } else if p.tok == XT_NAME {
            when p.lit is {
                "public" => {
                    hint = "; X uses 'export' for exported declarations"
                }
                "func" => {
                    hint = "; write 'function' instead of 'func'"
                }
                "package" => {
                    hint = "; write 'module' instead of 'package'"
                }
                "var" => {
                    hint = "; declare variables with 'let' or 'let mutable'"
                }
                "map" => {
                    hint = "; write '{K: V}' for map types"
                }
                "chan" => {
                    hint = "; write 'Channel<T>' for channel types"
                }
                "go" => {
                    hint = "; write 'concurrently { ... }' instead of 'go'"
                }
                "select" => {
                    hint = "; write 'wait race { ... }' instead of 'select'"
                }
                "switch" => {
                    hint = "; write 'when ... is { ... }' instead of 'switch'"
                }
                "case" => {
                    hint = "; write patterns as 'pattern => { ... }' inside 'when'"
                }
                "default" => {
                    hint = "; write '_' for the default when branch"
                }
                "range" => {
                    hint = "; write 'for value in collection' instead of 'range'"
                }
            }
        } else if p.tok == XT_COLON and p.peek_tok(1).tok == XT_ASSIGN {
            hint = "; ':=' is not X syntax; write 'let name = value' or 'let (a, b) = ...'"
        }
        msg += hint
    }
    p.error_at(pos, msg)
}

function (mutable p: &XParser).got(tok: XTok) -> boolean {
    if p.tok == tok {
        p.next()
        return true
    }
    return false
}

function (mutable p: &XParser).want(tok: XTok) {
    if not p.got(tok) {
        p.syntax_error("expected " + tok.string())
    }
}

function (mutable p: &XParser).got_assign() -> boolean {
    if p.tok == XT_ASSIGN {
        p.next()
        return true
    }
    return false
}

function (mutable p: &XParser).take_pragma() -> Pragma {
    p.consume_directives_up_to_cur()
    let prag = p.pragma
    p.pragma = nil
    return prag
}

function (mutable p: &XParser).clear_pragma() {
    if p.pragma != nil {
        if p.pragh != nil {
            p.pragh(p.pos(), false, "", p.pragma)
        }
        p.pragma = nil
    }
}

function (p: &XParser).new_name(pos: Pos, val: string) -> &Name {
    let mutable n = &Name {}
    n.expr.node.pos_field = pos
    n.value = val
    return n
}

function (mutable p: &XParser).synth_ident(prefix: string) -> string {
    p.synth_seq += 1
    return fmt::sprintf("__x_%s_%d", prefix, p.synth_seq)
}

function (mutable p: &XParser).advance(follow: [XTok]...) {
    while p.tok != XT_EOF {
        for f in follow {
            if p.tok == f {
                return
            }
        }
        p.next()
    }
}

// XParser.is_contextual_ident reports whether current token can be used as an identifier name.
function (p: &XParser).is_contextual_ident() -> boolean {
    when p.tok is {
        XT_NAME, XT_ALIAS, XT_NEWTYPE, XT_AS, XT_IS, XT_IN, XT_WAIT, XT_LABEL_KW, XT_PRIVATE, XT_TYPE, XT_STRUCT, XT_INTERFACE, XT_EXTENDS, XT_RACE, XT_JUMP => {
            return true
        }
    }
    return false
}

function (p: &XParser).is_member_name() -> boolean {
    if p.tok == XT_NAME {
        return true
    }
    when p.tok is {
        XT_ALIAS, XT_AS, XT_IS, XT_IN, XT_WAIT, XT_LABEL_KW, XT_PRIVATE, XT_NEWTYPE, XT_STRUCT, XT_INTERFACE, XT_EXTENDS, XT_RACE, XT_JUMP, XT_TYPE, XT_LOOP, XT_AND_KW, XT_OR_KW, XT_NOT_KW, XT_MODULE, XT_IMPORT, XT_EXPORT, XT_CONST, XT_FUNCTION, XT_DEFER, XT_RETURN, XT_BREAK, XT_CONTINUE, XT_IF, XT_ELSE, XT_WHEN, XT_WHILE, XT_FOR, XT_LET, XT_MUTABLE, XT_TRUE, XT_FALSE, XT_NIL, XT_EXTERN, XT_CONCURRENTLY => {
            return true
        }
    }
    return false
}

function (mutable p: &XParser).parse_ident(allow_ctx: boolean) -> &Name {
    let pos = p.pos()
    if p.tok == XT_NAME or (allow_ctx and p.is_contextual_ident()) {
        let val = p.lit
        p.next()
        return p.new_name(pos, val)
    }
    p.syntax_error("expected identifier")
    return p.new_name(pos, "_")
}

function (mutable p: &XParser).parse_member_ident() -> &Name {
    let pos = p.pos()
    if p.is_member_name() {
        let val = p.lit
        p.next()
        return p.new_name(pos, val)
    }
    p.syntax_error("expected member identifier")
    return p.new_name(pos, "_")
}

function (mutable p: &XParser).skip_semi() {
    while p.tok == XT_SEMI {
        p.next()
    }
}

function (mutable p: &XParser).expect_semi() {
    when p.tok is {
        XT_SEMI => {
            p.next()
        }
        XT_RBRACE, XT_RPAREN, XT_EOF => {
        }
        _ => {
            if p.line > p.last_line and p.last_line > 0 {
                return
            }
            p.syntax_error("expected semicolon or newline")
            p.advance(XT_SEMI, XT_RBRACE, XT_EOF)
            p.got(XT_SEMI)
        }
    }
}

function (mutable p: &XParser).parse_file() -> &File {
    let mutable f = &File {}
    f.is_x_file = true
    f.node.pos_field = p.pos()
    p.consume_directives_up_to_cur()
    p.skip_semi()
    if p.got(XT_MODULE) {
        f.pragma = p.take_pragma()
        let (_, pkg_name) = p.parse_module_path()
        f.pkg_name = p.new_name(p.pos(), pkg_name)
        p.expect_semi()
    } else {
        p.syntax_error("expected module declaration")
        return nil
    }
    p.skip_semi()
    while p.tok != XT_EOF {
        let prev_idx = p.idx
        let decls = p.parse_top_level_decl()
        f.decl_list = f.decl_list.extend(decls)
        p.skip_semi()
        if p.idx == prev_idx {
            p.next()
        }
    }
    p.consume_directives_up_to(p.tokens.length())
    p.clear_pragma()
    f.eof = p.pos()
    f.has_skipped_targets = p.has_skipped_targets
    return f
}

function (mutable p: &XParser).parse_module_path() -> (string, string) {
    let mutable import_path: string = ""
    let mutable segs: [string] = nil
    let read_seg = function() -> string {
        if p.is_member_name() or p.tok == XT_LIT {
            let s = p.lit
            p.next()
            return s
        }
        p.syntax_error("expected module path segment")
        return ""
    }
    segs = segs.appending(read_seg())
    loop {
        if p.got(XT_DOT) {
            segs = segs.appending(read_seg())
            continue
        }
        if p.tok == XT_LIT and strings::has_prefix(p.lit, ".") {
            segs = segs.appending(strings::trim_prefix(p.lit, "."))
            p.next()
            continue
        }
        break
    }
    if segs.length() == 2 and segs[0] == "std" and segs[1] == "unsafe" {
        return ("unsafe", "unsafe")
    }
    let mutable normalized: [string] = nil
    {
        let mutable i = 0
        while i < segs.length() {
            let seg = segs[i]
            if seg == "golang" and i + 1 < segs.length() and segs[i + 1] == "org" {
                normalized = normalized.appending("golang.org")
                i += 1
                i += 1
                continue
            }
            if seg.length() > 0 and seg[0] == 'v' and i + 1 < segs.length() and segs[i + 1].length() > 0 and is_decimal_rune(segs[i + 1][0] as character) {
                let mutable v = seg
                while i + 1 < segs.length() and segs[i + 1].length() > 0 and (is_decimal_rune(segs[i + 1][0] as character) or segs[i + 1][0] == '.') {
                    i += 1
                    if segs[i][0] == '.' {
                        v += segs[i]
                    } else {
                        v += "." + segs[i]
                    }
                }
                normalized = normalized.appending(v)
                i += 1
                continue
            }
            if seg.length() > 0 and seg[0] == '.' and normalized.length() > 0 {
                normalized[normalized.length() - 1] += seg
                i += 1
                continue
            }
            normalized = normalized.appending(seg)
            i += 1
        }
    }
    import_path = path::join(normalized...)
    let mutable last = normalized[normalized.length() - 1]
    last = strings::new_replacer(".", "_", "-", "_").replace(last)
    return (import_path, last)
}

function is_decimal_rune(r: character) -> boolean {
    return '0' <= r and r <= '9'
}

function (mutable p: &XParser).parse_top_level_decl() -> [Decl] {
    if p.tok == XT_IMPORT {
        p.consume_directives_up_to_cur()
        p.next()
        let prag = p.take_pragma()
        let pos = p.pos()
        let mutable imp_path: string = ""
        if p.tok == XT_LIT and p.kind == STRING_LIT {
            {
                let (uq, err) = strconv::unquote(p.lit)
                if err == nil {
                    imp_path = uq
                } else {
                    imp_path = p.lit
                }
            }
            p.next()
        } else {
            (imp_path, _) = p.parse_module_path()
        }
        let mutable local: &Name = nil
        if p.got(XT_AS) {
            if p.tok == XT_DOT {
                local = p.new_name(p.pos(), ".")
                p.next()
            } else {
                local = p.parse_ident(true)
            }
        }
        p.expect_semi()
        let mutable d = &ImportDecl {}
        d.decl.node.pos_field = pos
        d.pragma = prag
        d.local_pkg_name = local
        d.path = &BasicLit { value: strconv::quote(imp_path), kind: STRING_LIT, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        return [d]
    }
    let mutable keep_target = true
    while p.tok == XT_AT {
        if not p.parse_attribute() {
            keep_target = false
        }
        p.skip_semi()
    }
    if keep_target {
        p.consume_directives_up_to_cur()
    } else {
        p.skip_directives_up_to(p.idx)
    }
    let mutable exported = false
    if p.got(XT_EXPORT) {
        exported = true
    }
    if not keep_target {
        p.has_skipped_targets = true
        p.pragma = nil
        _ = p.parse_after_export_decl(exported, true)
        p.skip_directives_up_to(p.idx)
        return nil
    }
    return p.parse_after_export_decl(exported, true)
}

function (mutable p: &XParser).parse_attribute() -> boolean {
    p.want(XT_AT)
    let name = p.parse_ident(true)
    let mutable keep = true
    if p.got(XT_LPAREN) {
        if name.value == "target" {
            keep = p.parse_and_eval_target_attr()
        } else {
            let mutable depth = 1
            while p.tok != XT_EOF and depth > 0 {
                if p.tok == XT_LPAREN {
                    depth += 1
                } else if p.tok == XT_RPAREN {
                    depth -= 1
                }
                p.next()
            }
        }
    }
    return keep
}

function (mutable p: &XParser).parse_after_export_decl(exported: boolean, top_level: boolean) -> [Decl] {
    let mutable flag = EXPORT_PRIVATE
    if not top_level {
        flag = EXPORT_DEFAULT
    } else if exported {
        flag = EXPORT_PUBLIC
    }
    when p.tok is {
        XT_STRUCT => {
            return [p.parse_struct_decl(flag)]
        }
        XT_INTERFACE => {
            return [p.parse_interface_decl(flag)]
        }
        XT_NEWTYPE => {
            return [p.parse_type_decl(flag, false)]
        }
        XT_ALIAS => {
            return [p.parse_type_decl(flag, true)]
        }
        XT_TYPE => {
            p.syntax_error("type declarations use 'newtype Name = Type' (or 'alias Name = Type' for a type alias)")
            return [p.parse_type_decl(flag, false)]
        }
        XT_CONST => {
            return [p.parse_const_decl(flag)]
        }
        XT_LET => {
            return [p.parse_var_decl(flag, top_level)]
        }
        XT_EXTERN => {
            p.next()
            p.want(XT_FUNCTION)
            return [p.parse_func_decl(flag, true)]
        }
        XT_FUNCTION => {
            p.next()
            return [p.parse_func_decl(flag, false)]
        }
        _ => {
            p.syntax_error("expected declaration")
            p.advance(XT_SEMI, XT_RBRACE, XT_EOF)
            p.clear_pragma()
            return nil
        }
    }
}

function (mutable p: &XParser).parse_type_parameters() -> [&Field] {
    if p.tok != XT_OP or p.op != LSS {
        return nil
    }
    p.next()
    p.angle_depth += 1
    defer function() {
        p.angle_depth -= 1
    }()
    let mutable params: [&Field] = nil
    while p.tok != XT_EOF and not p.at_closing_angle() {
        let pos = p.pos()
        let name = p.parse_ident(true)
        let mutable typ: Expr = nil
        if p.got(XT_COLON) {
            typ = p.parse_constraint_type()
        } else {
            typ = p.new_name(pos, "any")
        }
        params = params.appending(&Field { name: name, type: typ, node: Node_inner { pos_field: pos } })
        if p.pending_gt > 0 or not p.got(XT_COMMA) {
            break
        }
    }
    if not p.consume_closing_angle() {
        p.syntax_error("expected '>' after type parameters")
    }
    return params
}

function (mutable p: &XParser).maybe_type_parameters() -> [&Field] {
    if p.tok == XT_OP and p.op == LSS {
        return p.parse_type_parameters()
    }
    return nil
}

// XParser.wrap_constraint_term wraps primitive Go basic types and unnamed composite types
// in `~T` inside union constraints / type parameter constraints so named
// X newtypes (`type MyInt = integer`) satisfy `Ordered` / `<S: [E]>`.
function (mutable p: &XParser).wrap_constraint_term(e: Expr) -> Expr {
    when e is type {
        &Operation as t => {
            if t.op == OR {
                t.x = p.wrap_constraint_term(t.x)
                t.y = p.wrap_constraint_term(t.y)
                return t
            }
            return t
        }
        &SliceType, &ArrayType, &MapType, &ChanType, &FuncType, &StructType => {
            return &Operation { op: TILDE, x: e, expr: Expr_inner { node: Node_inner { pos_field: start_pos(e) } } }
        }
        &Name as t => {
            when t.value is {
                "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr", "float32", "float64", "complex64", "complex128", "bool", "byte", "rune", "string" => {
                    return &Operation { op: TILDE, x: e, expr: Expr_inner { node: Node_inner { pos_field: start_pos(e) } } }
                }
            }
        }
    }
    return e
}

function (mutable p: &XParser).parse_constraint_type() -> Expr {
    let t = p.parse_type()
    return p.wrap_constraint_term(t)
}

function (mutable p: &XParser).parse_struct_decl(flag: uint8) -> &TypeDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    p.want(XT_STRUCT)
    let mutable name = p.parse_ident(true)
    name.export_flag = flag
    let tparams = p.maybe_type_parameters()
    let st = p.parse_struct_body()
    p.expect_semi()
    return &TypeDecl {
        pragma: prag,
        name: name,
        t_param_list: tparams,
        type: st,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function mark_embedded_export(t: Expr, flag: uint8) {
    when t is type {
        &Name as n => {
            n.export_flag = flag
        }
        &Operation as op => {
            mark_embedded_export(op.x, flag)
        }
        &IndexExpr as ix => {
            mark_embedded_export(ix.x, flag)
        }
        &ListExpr as lx => {
            for e in lx.elem_list {
                mark_embedded_export(e, flag)
            }
        }
        &SelectorExpr as se => {
            se.sel.export_flag = flag
        }
    }
}

function (mutable p: &XParser).parse_struct_body() -> &StructType {
    let pos = p.pos()
    p.want(XT_LBRACE)
    let mutable st = &StructType {}
    st.expr.node.pos_field = pos
    p.skip_semi()
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let fpos = p.pos()
        let mutable fflag = EXPORT_PRIVATE
        if p.peek_tok(1).tok != XT_COLON {
            when {
                p.got(XT_EXPORT) => {
                    fflag = EXPORT_PUBLIC
                }
                p.got(XT_PRIVATE) => {
                    fflag = EXPORT_PRIVATE
                }
            }
        }
        let mutable embedded = false
        let mutable fname: &Name = nil
        if not p.is_member_name() or p.peek_tok(1).tok != XT_COLON {
            embedded = true
        } else {
            fname = p.parse_member_ident()
            fname.export_flag = fflag
            p.want(XT_COLON)
        }
        let ftype = p.parse_type()
        if embedded {
            mark_embedded_export(ftype, fflag)
        }
        let mutable tag: &BasicLit = nil
        if p.tok == XT_LIT and p.kind == STRING_LIT {
            tag = &BasicLit { value: p.lit, kind: STRING_LIT, bad: p.bad, expr: Expr_inner { node: Node_inner { pos_field: p.pos() } } }
            p.next()
        }
        st.field_list = st.field_list.appending(&Field { name: fname, type: ftype, node: Node_inner { pos_field: fpos } })
        if tag != nil {
            while st.tag_list.length() < st.field_list.length() - 1 {
                st.tag_list = st.tag_list.appending(nil)
            }
            st.tag_list = st.tag_list.appending(tag)
        }
        if p.tok == XT_COMMA or p.tok == XT_SEMI {
            p.next()
            p.skip_semi()
        } else {
            break
        }
    }
    p.want(XT_RBRACE)
    return st
}

function (mutable p: &XParser).parse_interface_decl(flag: uint8) -> &TypeDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    p.want(XT_INTERFACE)
    let mutable name = p.parse_ident(true)
    name.export_flag = flag
    let tparams = p.maybe_type_parameters()
    let mutable it = &InterfaceType {}
    it.expr.node.pos_field = p.pos()
    if p.got(XT_ASSIGN) {
        let rhs = p.parse_constraint_type()
        it.method_list = it.method_list.appending(&Field { name: nil, type: rhs, node: Node_inner { pos_field: start_pos(rhs) } })
        p.expect_semi()
        return &TypeDecl {
            pragma: prag,
            name: name,
            t_param_list: tparams,
            type: it,
            decl: Decl_inner { node: Node_inner { pos_field: pos } },
        }
    }
    if p.got(XT_EXTENDS) {
        loop {
            let epos = p.pos()
            let etyp = p.parse_constraint_type()
            it.method_list = it.method_list.appending(&Field { name: nil, type: etyp, node: Node_inner { pos_field: epos } })
            if not p.got(XT_COMMA) {
                break
            }
        }
    }
    p.parse_interface_methods_into(it)
    p.expect_semi()
    return &TypeDecl {
        pragma: prag,
        name: name,
        t_param_list: tparams,
        type: it,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_interface_methods_into(mutable it: &InterfaceType) {
    p.want(XT_LBRACE)
    p.skip_semi()
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let prev_idx = p.idx
        let mutable mflag = EXPORT_PUBLIC
        if p.peek_tok(1).tok == XT_FUNCTION {
            when {
                p.got(XT_EXPORT) => {
                    mflag = EXPORT_PUBLIC
                }
                p.got(XT_PRIVATE) => {
                    mflag = EXPORT_PRIVATE
                }
            }
        }
        if p.got(XT_FUNCTION) {
            let mpos = p.pos()
            let mutable mname = p.parse_member_ident()
            mname.export_flag = mflag
            let ft = p.parse_func_signature()
            it.method_list = it.method_list.appending(&Field { name: mname, type: ft, node: Node_inner { pos_field: mpos } })
        } else {
            let epos = p.pos()
            let etyp = p.parse_constraint_type()
            it.method_list = it.method_list.appending(&Field { name: nil, type: etyp, node: Node_inner { pos_field: epos } })
        }
        if p.tok == XT_COMMA or p.tok == XT_SEMI {
            p.next()
            p.skip_semi()
        } else if p.idx == prev_idx {
            p.next()
        }
    }
    p.want(XT_RBRACE)
}

function (mutable p: &XParser).parse_type_decl(flag: uint8, is_alias: boolean) -> &TypeDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    p.next()
    let mutable name = p.parse_ident(true)
    name.export_flag = flag
    let tparams = p.maybe_type_parameters()
    p.want(XT_ASSIGN)
    let typ = p.parse_type()
    p.expect_semi()
    return &TypeDecl {
        pragma: prag,
        name: name,
        t_param_list: tparams,
        alias: is_alias,
        type: typ,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_const_decl(flag: uint8) -> &ConstDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    p.want(XT_CONST)
    if p.tok == XT_LPAREN {
        let open_pos = p.pos()
        p.syntax_error("const groups are not supported in X; write one 'const name = value' per constant")
        p.next()
        let mutable depth = 1
        while depth > 0 and p.tok != XT_EOF {
            if p.tok == XT_LPAREN {
                depth += 1
            } else if p.tok == XT_RPAREN {
                depth -= 1
            }
            p.next()
        }
        p.expect_semi()
        let dummy = p.new_name(open_pos, "_")
        let zero = &BasicLit { value: "0", kind: INT_LIT, expr: Expr_inner { node: Node_inner { pos_field: open_pos } } }
        return &ConstDecl {
            pragma: prag,
            name_list: [dummy],
            type: nil,
            values: zero,
            decl: Decl_inner { node: Node_inner { pos_field: pos } },
        }
    }
    let mutable name = p.parse_ident(true)
    name.export_flag = flag
    let mutable typ: Expr = nil
    if p.got(XT_COLON) {
        typ = p.parse_type()
    }
    p.want(XT_ASSIGN)
    let val = p.parse_expr()
    p.expect_semi()
    return &ConstDecl {
        pragma: prag,
        name_list: [name],
        type: typ,
        values: val,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_var_decl(flag: uint8, top_level: boolean) -> &VarDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    p.want(XT_LET)
    if p.got(XT_LPAREN) {
        let mutable names: [&Name] = nil
        while p.tok != XT_RPAREN and p.tok != XT_EOF {
            let mut = p.got(XT_MUTABLE)
            let mutable nm = p.parse_ident(true)
            nm.export_flag = flag
            nm.mutable = mut
            names = names.appending(nm)
            if not p.got(XT_COMMA) {
                break
            }
        }
        p.want(XT_RPAREN)
        let mutable val: Expr = nil
        if p.got_assign() {
            val = p.parse_expr_list_or_tuple()
        }
        p.expect_semi()
        return &VarDecl { pragma: prag, name_list: names, values: val, decl: Decl_inner { node: Node_inner { pos_field: pos } } }
    }
    let mut = p.got(XT_MUTABLE)
    let mutable name = p.parse_ident(true)
    name.export_flag = flag
    name.mutable = mut
    let mutable typ: Expr = nil
    if p.got(XT_COLON) {
        typ = p.parse_type()
    }
    let mutable val: Expr = nil
    if p.got_assign() {
        val = p.parse_expr()
    }
    if not top_level and typ == nil and val == nil {
        p.syntax_error("local let declaration needs type or initializer")
    }
    p.expect_semi()
    return &VarDecl {
        pragma: prag,
        name_list: [name],
        type: typ,
        values: val,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_func_decl(flag: uint8, is_extern: boolean) -> &FuncDecl {
    let pos = p.pos()
    let prag = p.take_pragma()
    let mutable recv: &Field = nil
    if p.tok == XT_LPAREN {
        recv = p.parse_receiver()
        p.want(XT_DOT)
    }
    let mutable name = p.parse_member_ident()
    if recv == nil {
        name.export_flag = flag
    } else {
        name.export_flag = flag
    }
    let tparams = p.maybe_type_parameters()
    let ft = p.parse_func_signature()
    let mutable body: &BlockStmt = nil
    if is_extern {
        p.expect_semi()
    } else {
        p.fnest += 1
        body = p.parse_block_stmt()
        p.fnest -= 1
        if p.mode & CHECK_BRANCHES != 0 and body != nil and p.errcnt == 0 {
            check_branches(body, p.errh)
        }
        p.expect_semi()
    }
    return &FuncDecl {
        pragma: prag,
        recv: recv,
        name: name,
        t_param_list: tparams,
        type: ft,
        body: body,
        decl: Decl_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_receiver() -> &Field {
    let pos = p.pos()
    p.want(XT_LPAREN)
    let mut = p.got(XT_MUTABLE)
    if p.is_contextual_ident() and p.peek_tok(1).tok == XT_COLON {
        let mutable rname = p.parse_ident(true)
        rname.mutable = mut
        p.want(XT_COLON)
        let rtyp = p.parse_type()
        p.want(XT_RPAREN)
        return &Field { name: rname, type: rtyp, node: Node_inner { pos_field: pos } }
    }
    let rtyp = p.parse_type()
    p.want(XT_RPAREN)
    return &Field { name: nil, type: rtyp, node: Node_inner { pos_field: pos } }
}

function (mutable p: &XParser).parse_func_signature() -> &FuncType {
    let pos = p.pos()
    let params = p.parse_param_list()
    let mutable results: [&Field] = nil
    if p.got(XT_ARROW) {
        results = p.parse_return_types()
    }
    return &FuncType { param_list: params, result_list: results, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_param_list() -> [&Field] {
    p.want(XT_LPAREN)
    let mutable params: [&Field] = nil
    while p.tok != XT_RPAREN and p.tok != XT_EOF {
        let ppos = p.pos()
        let mut = p.got(XT_MUTABLE)
        let mutable pname: &Name = nil
        let mutable ptyp: Expr = nil
        if p.is_contextual_ident() and p.peek_tok(1).tok == XT_COLON {
            pname = p.parse_ident(true)
            pname.mutable = mut
            p.want(XT_COLON)
            ptyp = p.parse_type()
        } else {
            ptyp = p.parse_type()
        }
        if p.got(XT_DOTS) {
            {
                let (sl, ok) = try_as<&SliceType>(ptyp)
                if ok {
                    ptyp = &DotsType { elem: sl.elem, expr: Expr_inner { node: Node_inner { pos_field: sl.expr.node.pos_field } } }
                } else {
                    ptyp = &DotsType { elem: ptyp, expr: Expr_inner { node: Node_inner { pos_field: start_pos(ptyp) } } }
                }
            }
        }
        params = params.appending(&Field { name: pname, type: ptyp, node: Node_inner { pos_field: ppos } })
        if not p.got(XT_COMMA) {
            break
        }
    }
    p.want(XT_RPAREN)
    return params
}

function (mutable p: &XParser).parse_return_types() -> [&Field] {
    if p.tok == XT_LPAREN {
        let st = p.save()
        p.next()
        p.speculative += 1
        let save_err = p.errcnt
        let mutable fields: [&Field] = nil
        while p.tok != XT_RPAREN and p.tok != XT_EOF {
            let fpos = p.pos()
            let mutable fname: &Name = nil
            if p.got(XT_MUTABLE) {
                fname = p.parse_ident(true)
                fname.mutable = true
                p.want(XT_COLON)
            } else if p.is_contextual_ident() and p.peek_tok(1).tok == XT_COLON {
                fname = p.parse_ident(true)
                fname.mutable = true
                p.want(XT_COLON)
            }
            let ftyp = p.parse_type()
            fields = fields.appending(&Field { name: fname, type: ftyp, node: Node_inner { pos_field: fpos } })
            if not p.got(XT_COMMA) {
                break
            }
        }
        let matched = p.errcnt == save_err and p.got(XT_RPAREN) and p.tok != XT_ARROW
        p.speculative -= 1
        if matched {
            return fields
        }
        p.errcnt = save_err
        p.restore(st)
    }
    if p.tok == XT_NAME and p.lit == "unit" and p.peek_tok(1).tok != XT_COLON_COLON {
        p.next()
        return nil
    }
    let tpos = p.pos()
    let rt = p.parse_type()
    return [&Field { type: rt, node: Node_inner { pos_field: tpos } }]
}

let x_builtin_type_map: {string: string} = {
    "integer": "int",
    "boolean": "bool",
    "character": "rune",
    "float": "float64",
    "complex64": "complex64",
    "complex128": "complex128",
    "Comparable": "comparable",
}

function map_unsafe_member(m: string) -> string {
    when m is {
        "sizeof", "size_of" => {
            return "Sizeof"
        }
        "offsetof", "offset_of" => {
            return "Offsetof"
        }
        "alignof", "align_of" => {
            return "Alignof"
        }
        "add" => {
            return "Add"
        }
        "slice" => {
            return "Slice"
        }
        "slice_data" => {
            return "SliceData"
        }
        "string" => {
            return "String"
        }
        "string_data" => {
            return "StringData"
        }
        "Pointer" => {
            return "Pointer"
        }
        _ => {
            return m
        }
    }
}

function (mutable p: &XParser).parse_type() -> Expr {
    let mutable t = p.parse_non_union_type()
    while p.tok == XT_OP and p.op == OR {
        let pos = p.pos()
        p.next()
        let rhs = p.parse_non_union_type()
        t = &Operation { op: OR, x: t, y: rhs, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    return t
}

function (mutable p: &XParser).parse_non_union_type() -> Expr {
    when p.tok is {
        XT_AND => {
            let pos = p.pos()
            p.next()
            _ = p.got(XT_MUTABLE)
            let elem = p.parse_non_union_type()
            return &Operation { op: MUL, x: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_OP => {
            if p.op == MUL {
                let pos = p.pos()
                p.next()
                let elem = p.parse_non_union_type()
                return &Operation { op: MUL, x: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
        }
        XT_STAR => {
            let pos = p.pos()
            p.next()
            let elem = p.parse_non_union_type()
            return &Operation { op: MUL, x: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_TILDE => {
            let pos = p.pos()
            p.next()
            let elem = p.parse_non_union_type()
            return &Operation { op: TILDE, x: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_LBRACK => {
            let pos = p.pos()
            p.next()
            let elem = p.parse_type()
            if p.got(XT_SEMI) {
                let length = p.parse_expr()
                p.want(XT_RBRACK)
                return &ArrayType { len: length, elem: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
            p.want(XT_RBRACK)
            return &SliceType { elem: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_LBRACE => {
            let pos = p.pos()
            p.next()
            let key = p.parse_type()
            p.want(XT_COLON)
            let val = p.parse_type()
            p.want(XT_RBRACE)
            return &MapType { key: key, value: val, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_STRUCT => {
            p.next()
            return p.parse_struct_body()
        }
        XT_INTERFACE => {
            let pos = p.pos()
            p.next()
            let mutable it = &InterfaceType {}
            it.expr.node.pos_field = pos
            p.parse_interface_methods_into(it)
            return it
        }
        XT_FUNCTION => {
            p.next()
            return p.parse_func_signature()
        }
        XT_LPAREN => {
            return p.parse_paren_or_func_type()
        }
    }
    if p.tok == XT_NAME or p.is_contextual_ident() {
        let pos = p.pos()
        let name = p.lit
        p.next()
        if name == "unit" and p.tok != XT_COLON_COLON and not (p.tok == XT_OP and p.op == LSS) {
            return &StructType { expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        if name == "Channel" and p.tok == XT_OP and p.op == LSS {
            p.next()
            p.angle_depth += 1
            let mutable dir = 0 as ChanDir
            if p.tok == XT_IN {
                p.next()
                dir = SEND_ONLY
            } else if p.tok == XT_NAME and p.lit == "out" {
                p.next()
                dir = RECV_ONLY
            }
            let elem = p.parse_type()
            p.angle_depth -= 1
            if not p.consume_closing_angle() {
                p.syntax_error("expected '>' in Channel<T>")
            }
            return &ChanType { dir: dir, elem: elem, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        let mutable base: Expr = nil
        {
            let (mapped, ok) = x_builtin_type_map[name]
            if ok {
                base = p.new_name(pos, mapped)
            } else {
                base = p.new_name(pos, name)
            }
        }
        while p.got(XT_COLON_COLON) {
            let mpos = p.pos()
            let mutable member = p.parse_member_ident()
            {
                let (bn, ok) = try_as<&Name>(base)
                if ok and bn.value == "unsafe" {
                    member.value = map_unsafe_member(member.value)
                }
            }
            base = &SelectorExpr { x: base, sel: member, expr: Expr_inner { node: Node_inner { pos_field: mpos } } }
        }
        if p.tok == XT_OP and p.op == LSS {
            {
                let (targs, ok) = p.try_parse_type_args(p.angle_depth > 0)
                if ok {
                    if targs.length() == 1 {
                        base = &IndexExpr { x: base, index: targs[0], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    } else if targs.length() > 1 {
                        base = &IndexExpr { x: base, index: &ListExpr { elem_list: targs, expr: Expr_inner { node: Node_inner { pos_field: start_pos(targs[0]) } } }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    }
                }
            }
        }
        return base
    }
    p.syntax_error("expected type")
    p.next()
    return &BadExpr { expr: Expr_inner { node: Node_inner { pos_field: p.pos() } } }
}

function (mutable p: &XParser).parse_paren_or_func_type() -> Expr {
    let pos = p.pos()
    let st = p.save()
    p.want(XT_LPAREN)
    if p.got(XT_RPAREN) {
        p.want(XT_ARROW)
        let mutable results: [&Field] = nil
        let rt = p.parse_return_types()
        results = rt
        return &FuncType { result_list: results, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    p.speculative += 1
    let save_err = p.errcnt
    let mutable params: [&Field] = nil
    while p.tok != XT_RPAREN and p.tok != XT_EOF {
        let fpos = p.pos()
        _ = p.got(XT_MUTABLE)
        let mutable pname: &Name = nil
        if p.is_contextual_ident() and p.peek_tok(1).tok == XT_COLON {
            pname = p.parse_ident(true)
            p.want(XT_COLON)
        }
        let mutable ptyp = p.parse_type()
        if p.got(XT_DOTS) {
            {
                let (sl, ok) = try_as<&SliceType>(ptyp)
                if ok {
                    ptyp = &DotsType { elem: sl.elem, expr: Expr_inner { node: Node_inner { pos_field: sl.expr.node.pos_field } } }
                } else {
                    ptyp = &DotsType { elem: ptyp, expr: Expr_inner { node: Node_inner { pos_field: start_pos(ptyp) } } }
                }
            }
        }
        params = params.appending(&Field { name: pname, type: ptyp, node: Node_inner { pos_field: fpos } })
        if not p.got(XT_COMMA) {
            break
        }
    }
    let matched = p.errcnt == save_err and p.got(XT_RPAREN) and p.got(XT_ARROW)
    p.speculative -= 1
    if matched {
        let results = p.parse_return_types()
        return &FuncType { param_list: params, result_list: results, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    p.errcnt = save_err
    p.restore(st)
    p.want(XT_LPAREN)
    let inner = p.parse_type()
    p.want(XT_RPAREN)
    return &ParenExpr { x: inner, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_type_arguments() -> [Expr] {
    p.next()
    let base_gt = p.pending_gt
    p.angle_depth += 1
    defer function() {
        p.angle_depth -= 1
    }()
    let mutable args: [Expr] = nil
    while p.tok != XT_EOF and not p.at_closing_angle() {
        args = args.appending(p.parse_type())
        if p.pending_gt > base_gt or not p.got(XT_COMMA) {
            break
        }
    }
    if not p.consume_closing_angle() {
        p.syntax_error("expected '>' after type arguments")
    }
    return args
}

function (mutable p: &XParser).try_parse_expr_type_args() -> ([Expr], boolean) {
    return p.try_parse_type_args(false)
}

// XParser.try_parse_type_args tries to parse `<T1, T2, ...>` as generic type arguments,
// backtracking cleanly if it's actually a `<` comparison.
// When allowPendingGt is true (inside enclosing `<...>`), closing `>>` may
// leave an extra `>` pending for the outer angle bracket.
function (mutable p: &XParser).try_parse_type_args(allow_pending_gt: boolean) -> ([Expr], boolean) {
    if p.tok != XT_OP or p.op != LSS {
        return (nil, false)
    }
    let st = p.save()
    p.next()
    p.angle_depth += 1
    let mutable args: [Expr] = nil
    p.speculative += 1
    let before_err = p.errcnt
    while p.tok != XT_EOF and not p.at_closing_angle() {
        when p.tok is {
            XT_NAME, XT_AND, XT_LBRACK, XT_LBRACE, XT_LPAREN, XT_STRUCT, XT_INTERFACE, XT_FUNCTION, XT_TILDE, XT_STAR => {
            }
            _ => {
                if not p.is_contextual_ident() {
                    p.speculative -= 1
                    p.restore(st)
                    return (nil, false)
                }
            }
        }
        let t = p.parse_type()
        if p.errcnt != before_err {
            p.errcnt = before_err
            p.speculative -= 1
            p.restore(st)
            return (nil, false)
        }
        args = args.appending(t)
        if p.pending_gt > st.pending_gt or not p.got(XT_COMMA) {
            break
        }
    }
    if args.length() == 0 or not p.consume_closing_angle() or (not allow_pending_gt and p.pending_gt != st.pending_gt) {
        p.errcnt = before_err
        p.speculative -= 1
        p.restore(st)
        return (nil, false)
    }
    p.angle_depth -= 1
    p.speculative -= 1
    if p.pending_gt == st.pending_gt {
        when p.tok is {
            XT_NAME, XT_LIT, XT_TRUE, XT_FALSE, XT_NIL, XT_NOT_KW, XT_TILDE, XT_AND => {
                p.restore(st)
                return (nil, false)
            }
            XT_LBRACE => {
                if not p.can_parse_composite_brace() {
                    p.restore(st)
                    return (nil, false)
                }
            }
        }
    }
    return (args, true)
}

function (mutable p: &XParser).parse_block_stmt() -> &BlockStmt {
    let pos = p.pos()
    p.want(XT_LBRACE)
    let mutable b = &BlockStmt {}
    b.stmt.node.pos_field = pos
    p.skip_semi()
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        {
            let st = p.parse_stmt()
            if st != nil {
                b.list = b.list.appending(st)
            }
        }
        p.skip_semi()
    }
    b.rbrace = p.pos()
    p.want(XT_RBRACE)
    return b
}

function (mutable p: &XParser).parse_stmt() -> Stmt {
    when p.tok is {
        XT_LBRACE => {
            let s = p.parse_block_stmt()
            p.expect_semi()
            return s
        }
        XT_LET => {
            return p.parse_let_stmt()
        }
        XT_STRUCT, XT_INTERFACE, XT_CONST => {
            let decls = p.parse_after_export_decl(false, false)
            return &DeclStmt { decl_list: decls, stmt: Stmt_inner { node: Node_inner { pos_field: decls[0].pos() } } }
        }
        XT_NEWTYPE, XT_ALIAS => {
            let t1 = p.peek_tok(1).tok
            let t2 = p.peek_tok(2).tok
            if t1 == XT_NAME and (t2 == XT_ASSIGN or (t2 == XT_OP and p.peek_tok(2).op == LSS)) {
                let decls = p.parse_after_export_decl(false, false)
                return &DeclStmt { decl_list: decls, stmt: Stmt_inner { node: Node_inner { pos_field: decls[0].pos() } } }
            }
            let s = p.parse_simple_stmt()
            p.expect_semi()
            return s
        }
        XT_TYPE => {
            let t1 = p.peek_tok(1).tok
            let t2 = p.peek_tok(2).tok
            if t1 == XT_NAME and (t2 == XT_ASSIGN or (t2 == XT_OP and p.peek_tok(2).op == LSS)) {
                p.syntax_error("type declarations use 'newtype Name = Type' (or 'alias Name = Type' for a type alias)")
                let decls = p.parse_after_export_decl(false, false)
                return &DeclStmt { decl_list: decls, stmt: Stmt_inner { node: Node_inner { pos_field: decls[0].pos() } } }
            }
            let s = p.parse_simple_stmt()
            p.expect_semi()
            return s
        }
        XT_RETURN => {
            let pos = p.pos()
            p.next()
            let mutable res: Expr = nil
            if p.tok != XT_SEMI and p.tok != XT_RBRACE and p.tok != XT_EOF {
                res = p.parse_return_expr_list()
            }
            p.expect_semi()
            return &ReturnStmt { results: res, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_IF => {
            return p.parse_if_stmt()
        }
        XT_WHEN => {
            return p.parse_when_stmt()
        }
        XT_WHILE => {
            let pos = p.pos()
            p.next()
            let cond = p.parse_header_expr()
            let body = p.parse_block_stmt()
            p.expect_semi()
            return &ForStmt { cond: cond, body: body, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_LOOP => {
            let pos = p.pos()
            p.next()
            let body = p.parse_block_stmt()
            p.expect_semi()
            return &ForStmt { body: body, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_FOR => {
            return p.parse_for_stmt()
        }
        XT_BREAK => {
            let pos = p.pos()
            p.next()
            let mutable lbl: &Name = nil
            if p.tok == XT_NAME or p.is_contextual_ident() {
                lbl = p.parse_ident(true)
            }
            p.expect_semi()
            return &BranchStmt { tok: BREAK, label: lbl, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_CONTINUE => {
            let pos = p.pos()
            p.next()
            let mutable lbl: &Name = nil
            if p.tok == XT_NAME or p.is_contextual_ident() {
                lbl = p.parse_ident(true)
            }
            p.expect_semi()
            return &BranchStmt { tok: CONTINUE, label: lbl, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_LABEL_KW => {
            let t1 = p.peek_tok(1).tok
            if p.peek_tok(2).tok != XT_COLON or (t1 != XT_NAME and t1 != XT_ALIAS and t1 != XT_AS and t1 != XT_IS and t1 != XT_IN and t1 != XT_WAIT and t1 != XT_LABEL_KW and t1 != XT_PRIVATE and t1 != XT_TYPE and t1 != XT_STRUCT and t1 != XT_INTERFACE and t1 != XT_EXTENDS and t1 != XT_RACE and t1 != XT_JUMP) {
                let s = p.parse_simple_stmt()
                p.expect_semi()
                return s
            }
            let pos = p.pos()
            p.next()
            let lbl = p.parse_ident(true)
            p.want(XT_COLON)
            p.skip_semi()
            let mutable target: Stmt = &EmptyStmt { simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: p.pos() } } } }
            if p.tok != XT_RBRACE and p.tok != XT_EOF {
                target = p.parse_stmt()
                if p.tok == XT_WHILE or p.tok == XT_LOOP or p.tok == XT_FOR {
                    let mutable init_stmt: SimpleStmt = nil
                    when target is type {
                        &DeclStmt as t => {
                            if t.decl_list.length() == 1 {
                                {
                                    let (vd, ok) = try_as<&VarDecl>(t.decl_list[0])
                                    if ok and vd.type == nil and vd.values != nil and vd.name_list.length() == 1 {
                                        init_stmt = &AssignStmt {
                                            op: DEF,
                                            lhs: vd.name_list[0],
                                            rhs: vd.values,
                                            simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: vd.decl.node.pos_field } } },
                                        }
                                    }
                                }
                            }
                        }
                        &AssignStmt as t => {
                            init_stmt = t
                        }
                    }
                    if init_stmt != nil {
                        p.skip_semi()
                        {
                            let (mutable fs, ok) = try_as<&ForStmt>(p.parse_stmt())
                            if ok and fs.init == nil {
                                fs.init = init_stmt
                                target = fs
                            }
                        }
                    }
                }
            }
            return &LabeledStmt { label: lbl, stmt: target, stmt_2: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_JUMP => {
            let pos = p.pos()
            p.next()
            let lbl = p.parse_ident(true)
            p.expect_semi()
            return &BranchStmt { tok: GOTO, label: lbl, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_DEFER => {
            let pos = p.pos()
            p.next()
            let e = p.parse_expr()
            p.expect_semi()
            return &CallStmt { tok: DEFER, call: e, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_CONCURRENTLY => {
            let pos = p.pos()
            p.next()
            let body = p.parse_block_stmt()
            p.expect_semi()
            if body.list.length() == 1 {
                {
                    let (es, ok) = try_as<&ExprStmt>(body.list[0])
                    if ok {
                        {
                            let (call, ok_inner) = try_as<&CallExpr>(es.x)
                            if ok_inner {
                                let mutable wrap = false
                                {
                                    let (sel, is_sel) = try_as<&SelectorExpr>(unparen(call.fun))
                                    if is_sel and sel.sel.value == "send" {
                                        wrap = true
                                    }
                                }
                                if not wrap {
                                    return &CallStmt { tok: GO, call: call, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
                                }
                            }
                        }
                    }
                }
            }
            let fn = &FuncLit { type: &FuncType { expr: Expr_inner { node: Node_inner { pos_field: pos } } }, body: body, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            return &CallStmt { tok: GO, call: &CallExpr { fun: fn, expr: Expr_inner { node: Node_inner { pos_field: pos } } }, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_WAIT => {
            if p.peek_tok(1).tok != XT_RACE {
                let s = p.parse_simple_stmt()
                p.expect_semi()
                return s
            }
            return p.parse_wait_race_stmt()
        }
        XT_SEMI => {
            let pos = p.pos()
            p.next()
            return &EmptyStmt { simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } } }
        }
        _ => {
            let s = p.parse_simple_stmt()
            p.expect_semi()
            return s
        }
    }
}

function (mutable p: &XParser).parse_header_expr() -> Expr {
    let saved = p.xnest
    p.xnest = -1
    let e = p.parse_expr()
    p.xnest = saved
    return e
}

function (mutable p: &XParser).parse_let_stmt() -> Stmt {
    let pos = p.pos()
    if p.peek_tok(1).tok == XT_LPAREN {
        p.next()
        p.want(XT_LPAREN)
        let mutable lhs: [Expr] = nil
        while p.tok != XT_RPAREN and p.tok != XT_EOF {
            let mut = p.got(XT_MUTABLE)
            let mutable nm = p.parse_ident(true)
            nm.mutable = mut
            lhs = lhs.appending(nm)
            if not p.got(XT_COMMA) {
                break
            }
        }
        p.want(XT_RPAREN)
        p.want(XT_ASSIGN)
        let rhs = p.parse_expr_list_or_tuple()
        p.expect_semi()
        let mutable lhs_expr: Expr = nil
        if lhs.length() == 1 {
            lhs_expr = lhs[0]
        } else {
            lhs_expr = &ListExpr { elem_list: lhs, expr: Expr_inner { node: Node_inner { pos_field: lhs[0].pos() } } }
        }
        return &AssignStmt {
            op: DEF,
            lhs: lhs_expr,
            rhs: rhs,
            simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } },
        }
    }
    let d = p.parse_var_decl(EXPORT_DEFAULT, false)
    return &DeclStmt { decl_list: [d], stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_simple_stmt() -> SimpleStmt {
    let lhs = p.parse_expr_or_paren_tuple()
    when {
        p.got_assign() => {
            let rhs = p.parse_expr_list_or_tuple()
            return &AssignStmt {
                op: 0,
                lhs: unwrap_paren_tuple(lhs),
                rhs: rhs,
                simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: start_pos(lhs) } } },
            }
        }
        p.tok == XT_ASSIGN_OP => {
            let op = p.op
            p.next()
            let rhs = p.parse_expr()
            return &AssignStmt {
                op: op,
                lhs: lhs,
                rhs: rhs,
                simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: start_pos(lhs) } } },
            }
        }
    }
    return &ExprStmt { x: lhs, simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: start_pos(lhs) } } } }
}

function unwrap_paren_tuple(e: Expr) -> Expr {
    {
        let (le, ok) = try_as<&ListExpr>(e)
        if ok {
            return le
        }
    }
    return e
}

// XParser.parse_expr_or_paren_tuple parses an expression; if it's a parenthesized tuple
// `(a, b, ...)` (top-level), returns *ListExpr directly so assignments can use it.
function (mutable p: &XParser).parse_expr_or_paren_tuple() -> Expr {
    if p.tok == XT_LPAREN {
        let st = p.save()
        p.speculative += 1
        let save_err = p.errcnt
        p.next()
        let first = p.parse_expr()
        if p.errcnt == save_err and p.got(XT_COMMA) {
            let mutable elems: [Expr] = [first]
            while p.tok != XT_RPAREN and p.tok != XT_EOF {
                elems = elems.appending(p.parse_expr())
                if not p.got(XT_COMMA) {
                    break
                }
            }
            if p.errcnt == save_err and p.got(XT_RPAREN) and (p.tok == XT_ASSIGN or p.tok == XT_SEMI or p.tok == XT_RBRACE or p.tok == XT_EOF) {
                p.speculative -= 1
                return &ListExpr { elem_list: elems, expr: Expr_inner { node: Node_inner { pos_field: first.pos() } } }
            }
        }
        p.speculative -= 1
        p.errcnt = save_err
        p.restore(st)
    }
    return p.parse_expr()
}

function (mutable p: &XParser).parse_expr_list_or_tuple() -> Expr {
    let e = p.parse_expr()
    {
        let (le, ok) = try_as<&ListExpr>(e)
        if ok {
            return le
        }
    }
    return e
}

function (mutable p: &XParser).parse_return_expr_list() -> Expr {
    if p.tok == XT_LPAREN {
        let st = p.save()
        p.speculative += 1
        let save_err = p.errcnt
        p.next()
        let first = p.parse_expr()
        if p.errcnt == save_err and p.got(XT_COMMA) {
            let mutable elems: [Expr] = [first]
            while p.tok != XT_RPAREN and p.tok != XT_EOF {
                elems = elems.appending(p.parse_expr())
                if not p.got(XT_COMMA) {
                    break
                }
            }
            if p.errcnt == save_err and p.got(XT_RPAREN) and (p.tok == XT_SEMI or p.tok == XT_RBRACE or p.tok == XT_EOF) {
                p.speculative -= 1
                return &ListExpr { elem_list: elems, expr: Expr_inner { node: Node_inner { pos_field: first.pos() } } }
            }
        }
        p.speculative -= 1
        p.errcnt = save_err
        p.restore(st)
    }
    return p.parse_expr()
}

function (mutable p: &XParser).parse_if_stmt() -> &IfStmt {
    let pos = p.pos()
    p.want(XT_IF)
    let mutable init_stmt: SimpleStmt = nil
    let saved = p.xnest
    p.xnest = -1
    let mutable cond: Expr = nil
    if p.tok == XT_LET {
        p.syntax_error("'if let' is not supported; declare the binding before the 'if' or use a type switch")
        _ = p.parse_let_stmt()
        cond = p.parse_expr()
    } else {
        cond = p.parse_expr()
    }
    p.xnest = saved
    let then_blk = p.parse_block_stmt()
    let mutable els: Stmt = nil
    if p.got(XT_ELSE) {
        if p.tok == XT_IF {
            els = p.parse_if_stmt()
        } else {
            els = p.parse_block_stmt()
            p.expect_semi()
        }
    } else {
        p.expect_semi()
    }
    return &IfStmt {
        init: init_stmt,
        cond: cond,
        then: then_blk,
        else: els,
        stmt: Stmt_inner { node: Node_inner { pos_field: pos } },
    }
}

function (mutable p: &XParser).parse_for_stmt() -> &ForStmt {
    let pos = p.pos()
    p.want(XT_FOR)
    let mutable bindings: [&Name] = nil
    if p.got(XT_LPAREN) {
        while p.tok != XT_RPAREN and p.tok != XT_EOF {
            bindings = bindings.appending(p.parse_ident(true))
            if not p.got(XT_COMMA) {
                break
            }
        }
        p.want(XT_RPAREN)
    } else {
        bindings = bindings.appending(p.parse_ident(true))
    }
    p.want(XT_IN)
    let saved = p.xnest
    p.xnest = -1
    let (mutable start_expr, end_expr, range_kind) = p.parse_for_iterable()
    p.xnest = saved
    let body = p.parse_block_stmt()
    p.expect_semi()
    if range_kind != 0 {
        let mutable start_is_zero = false
        {
            let (lit, is_lit) = try_as<&BasicLit>(start_expr)
            if is_lit and lit.kind == INT_LIT and lit.value == "0" {
                start_is_zero = true
            }
        }
        if range_kind == 1 and start_is_zero {
            start_expr = end_expr
        } else {
            let mutable loop_var = bindings[0]
            if loop_var.value == "_" {
                loop_var = p.new_name(loop_var.expr.node.pos_field, p.synth_ident("for"))
            }
            let loop_var_use1 = p.new_name(loop_var.expr.node.pos_field, loop_var.value)
            let loop_var_use2 = p.new_name(loop_var.expr.node.pos_field, loop_var.value)
            let mutable cmp = LSS
            if range_kind == 2 {
                cmp = LEQ
            }
            return &ForStmt {
                init: &AssignStmt {
                    op: DEF,
                    lhs: loop_var,
                    rhs: start_expr,
                    simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: loop_var.expr.node.pos_field } } },
                },
                cond: &Operation {
                    op: cmp,
                    x: loop_var_use1,
                    y: end_expr,
                    expr: Expr_inner { node: Node_inner { pos_field: end_expr.pos() } },
                },
                post: &AssignStmt {
                    op: ADD,
                    lhs: loop_var_use2,
                    rhs: nil,
                    simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: loop_var.expr.node.pos_field } } },
                },
                body: body,
                stmt: Stmt_inner { node: Node_inner { pos_field: pos } },
            }
        }
    }
    let mutable lhs: Expr = nil
    let mutable def = false
    if bindings.length() == 1 {
        if bindings[0].value != "_" {
            lhs = bindings[0]
            def = true
        }
    } else {
        if bindings[0].value != "_" or bindings[1].value != "_" {
            def = true
        }
        lhs = &ListExpr { elem_list: [bindings[0], bindings[1]], expr: Expr_inner { node: Node_inner { pos_field: bindings[0].expr.node.pos_field } } }
    }
    return &ForStmt { init: &RangeClause {
        lhs: lhs,
        def: def,
        x: start_expr,
        simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } },
    }, body: body, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_for_iterable() -> (Expr, Expr, integer) {
    let mutable start: Expr = nil
    let mutable end: Expr = nil
    start = p.parse_expr()
    if p.got(XT_RANGE) {
        end = p.parse_expr()
        return (start, end, 1)
    }
    if p.got(XT_RANGE_INCL) {
        end = p.parse_expr()
        return (start, end, 2)
    }
    if p.got(XT_DOT_DOT) {
        p.syntax_error("bare '..' is only for open-ended slices; use '..<' for a half-open range or '..=' for an inclusive range")
        end = p.parse_expr()
        return (start, end, 1)
    }
    return (start, nil, 0)
}

struct XWhenArmRaw {
    pos: Pos,
    is_default: boolean,
    bind_var: &Name,
    pat_start: integer,
    pat_end: integer,
    pats_expr: [Expr],
    pats_type: [Expr],
    body: &BlockStmt,
}

function (mutable p: &XParser).parse_when_stmt() -> &SwitchStmt {
    let pos = p.pos()
    p.want(XT_WHEN)
    let mutable tag: Expr = nil
    let mutable is_type_switch = false
    if p.tok != XT_LBRACE {
        let saved = p.xnest
        p.xnest = -1
        tag = p.parse_expr()
        p.xnest = saved
        p.want(XT_IS)
        if p.got(XT_TYPE) {
            is_type_switch = true
        }
    }
    p.want(XT_LBRACE)
    p.skip_semi()
    let mutable arms: [XWhenArmRaw] = nil
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let arm_pos = p.pos()
        let pat_start = p.idx
        let mutable depth = 0
        let mutable arrow_idx = -1
        let mutable as_idx = -1
        let mutable or_idx = -1
        {
            let mutable i = p.idx
            while i < p.tokens.length() {
                let t = p.tokens[i].tok
                if t == XT_EOF {
                    break
                }
                when t is {
                    XT_LPAREN, XT_LBRACK, XT_LBRACE => {
                        depth += 1
                    }
                    XT_RPAREN, XT_RBRACK, XT_RBRACE => {
                        if depth > 0 {
                            depth -= 1
                        }
                    }
                    XT_FAT_ARROW => {
                        if depth == 0 {
                            arrow_idx = i
                            jump found_arrow
                        }
                    }
                    XT_AS => {
                        if depth == 0 {
                            as_idx = i
                        }
                    }
                    XT_OP => {
                        if depth == 0 and p.tokens[i].op == OR and or_idx < 0 {
                            or_idx = i
                        }
                    }
                }
                i += 1
            }
        }
        label found_arrow:
        if arrow_idx < 0 {
            p.syntax_error("expected '=>' in when arm")
            p.advance(XT_RBRACE, XT_EOF)
            break
        }
        if or_idx >= 0 {
            let ot = p.tokens[or_idx]
            if is_type_switch {
                p.error_at(p.pos_at(ot.line, ot.col), "syntax error: type switch patterns are separated by ','; '|' is only for type unions")
            } else {
                p.error_at(p.pos_at(ot.line, ot.col), "syntax error: value patterns are separated by ','; '|' is only for type unions and bitwise operations")
            }
        }
        let mutable bind_var: &Name = nil
        let mutable pat_end = arrow_idx
        if is_type_switch and as_idx >= 0 {
            if as_idx + 2 == arrow_idx and p.tokens[as_idx + 1].tok == XT_NAME {
                bind_var = p.new_name(p.pos_at(p.tokens[as_idx + 1].line, p.tokens[as_idx + 1].col), p.tokens[as_idx + 1].lit)
            } else {
                let st = p.tokens[as_idx]
                p.error_at(p.pos_at(st.line, st.col), "syntax error: type switch bindings use 'Type as name'")
            }
            pat_end = as_idx
        } else if not is_type_switch and as_idx >= 0 and as_idx + 2 == arrow_idx and p.tokens[as_idx + 1].tok == XT_NAME {
            let ast_tok = p.tokens[as_idx]
            p.error_at(p.pos_at(ast_tok.line, ast_tok.col), "syntax error: 'as' bindings belong to a type switch; write 'when <expr> is type {'")
        }
        let mutable arm = XWhenArmRaw {}
        arm.pos = arm_pos
        arm.bind_var = bind_var
        arm.pat_start = pat_start
        arm.pat_end = pat_end
        if pat_end == pat_start + 1 and p.tokens[pat_start].tok == XT_NAME and p.tokens[pat_start].lit == "_" {
            arm.is_default = true
            p.idx = arrow_idx
            p.sync_cur()
        } else {
            p.idx = arrow_idx
            p.sync_cur()
        }
        p.want(XT_FAT_ARROW)
        arm.body = p.parse_block_stmt()
        arms = arms.appending(arm)
        p.skip_semi()
    }
    let rbrace = p.pos()
    p.want(XT_RBRACE)
    p.expect_semi()
    let mutable has_bind_var = false
    for arm in arms {
        if arm.bind_var != nil {
            has_bind_var = true
        }
    }
    let mutable clauses: [&CaseClause] = nil
    let mutable sw_var: &Name = nil
    if is_type_switch {
        if has_bind_var {
            sw_var = p.new_name(pos, p.synth_ident("sw"))
        }
        tag = &TypeSwitchGuard { lhs: sw_var, x: tag, expr: Expr_inner { node: Node_inner { pos_field: start_pos(tag) } } }
    }
    let st = p.save()
    for arm in arms {
        let mutable cases: Expr = nil
        let mutable stmts = arm.body.list
        if not arm.is_default {
            p.idx = arm.pat_start
            p.sync_cur()
            let mutable pats: [Expr] = nil
            while p.idx < arm.pat_end {
                let before = p.idx
                if is_type_switch {
                    if p.tok == XT_NIL {
                        pats = pats.appending(p.new_name(p.pos(), "nil"))
                        p.next()
                    } else {
                        pats = pats.appending(p.parse_non_union_type())
                    }
                } else {
                    let saved_stop = p.stop_at_pattern_or
                    p.stop_at_pattern_or = false
                    pats = pats.appending(p.parse_expr())
                    p.stop_at_pattern_or = saved_stop
                }
                if p.idx >= arm.pat_end {
                    break
                }
                if p.got(XT_COMMA) {
                    continue
                }
                if p.tok == XT_OP and p.op == OR {
                    p.next()
                    continue
                }
                if p.idx == before {
                    p.next()
                } else {
                    break
                }
            }
            if pats.length() == 1 {
                cases = pats[0]
            } else if pats.length() > 1 {
                cases = &ListExpr { elem_list: pats, expr: Expr_inner { node: Node_inner { pos_field: start_pos(pats[0]) } } }
            }
            if is_type_switch and arm.bind_var != nil {
                let bind_decl = &AssignStmt {
                    op: DEF,
                    lhs: arm.bind_var,
                    rhs: p.new_name(arm.bind_var.expr.node.pos_field, sw_var.value),
                    simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: arm.bind_var.expr.node.pos_field } } },
                }
                stmts = ([Stmt]) { bind_decl }.extend(stmts)
            }
        }
        clauses = clauses.appending(&CaseClause { cases: cases, body: stmts, colon: arm.pos, node: Node_inner { pos_field: arm.pos } })
    }
    p.restore(st)
    return &SwitchStmt { tag: tag, body: clauses, rbrace: rbrace, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_wait_race_stmt() -> &SelectStmt {
    let pos = p.pos()
    p.want(XT_WAIT)
    p.want(XT_RACE)
    p.want(XT_LBRACE)
    p.skip_semi()
    let mutable body: [&CommClause] = nil
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let cpos = p.pos()
        let mutable comm: SimpleStmt = nil
        if p.tok == XT_NAME and p.lit == "_" and p.peek_tok(1).tok == XT_FAT_ARROW {
            p.next()
        } else {
            comm = p.parse_select_comm()
        }
        p.want(XT_FAT_ARROW)
        let blk = p.parse_block_stmt()
        body = body.appending(&CommClause { comm: comm, body: blk.list, colon: cpos, node: Node_inner { pos_field: cpos } })
        p.skip_semi()
    }
    let rbrace = p.pos()
    p.want(XT_RBRACE)
    p.expect_semi()
    return &SelectStmt { body: body, rbrace: rbrace, stmt: Stmt_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_select_comm() -> SimpleStmt {
    let pos = p.pos()
    if p.got(XT_LET) {
        let mutable lhs: Expr = nil
        if p.got(XT_LPAREN) {
            let mutable names: [Expr] = nil
            while p.tok != XT_RPAREN and p.tok != XT_EOF {
                _ = p.got(XT_MUTABLE)
                names = names.appending(p.parse_ident(true))
                if not p.got(XT_COMMA) {
                    break
                }
            }
            p.want(XT_RPAREN)
            lhs = &ListExpr { elem_list: names, expr: Expr_inner { node: Node_inner { pos_field: names[0].pos() } } }
        } else {
            _ = p.got(XT_MUTABLE)
            lhs = p.parse_ident(true)
        }
        p.want(XT_ASSIGN)
        let rhs = p.convert_chan_recv(p.parse_header_expr())
        return &AssignStmt {
            op: DEF,
            lhs: lhs,
            rhs: rhs,
            simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } },
        }
    }
    let e = p.parse_expr_or_paren_tuple()
    if p.got_assign() {
        let rhs = p.convert_chan_recv(p.parse_header_expr())
        return &AssignStmt {
            op: 0,
            lhs: e,
            rhs: rhs,
            simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } },
        }
    }
    {
        let send = p.try_convert_chan_send(e)
        if send != nil {
            return send
        }
    }
    return &ExprStmt { x: p.convert_chan_recv(e), simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: pos } } } }
}

function (p: &XParser).convert_chan_recv(e: Expr) -> Expr {
    {
        let (call, ok) = try_as<&CallExpr>(e)
        if ok and call.arg_list.length() == 0 {
            {
                let (sel, ok) = try_as<&SelectorExpr>(call.fun)
                if ok and sel.sel.value == "receive" {
                    return &Operation { op: RECV, x: sel.x, expr: Expr_inner { node: Node_inner { pos_field: call.expr.node.pos_field } } }
                }
            }
        }
    }
    return e
}

function (p: &XParser).try_convert_chan_send(e: Expr) -> &SendStmt {
    {
        let (call, ok) = try_as<&CallExpr>(e)
        if ok and call.arg_list.length() == 1 {
            {
                let (sel, ok) = try_as<&SelectorExpr>(call.fun)
                if ok and sel.sel.value == "send" {
                    return &SendStmt { chan: sel.x, value: call.arg_list[0], simple_stmt: SimpleStmt_inner { stmt: Stmt_inner { node: Node_inner { pos_field: call.expr.node.pos_field } } } }
                }
            }
        }
    }
    return nil
}

function (mutable p: &XParser).parse_expr() -> Expr {
    return p.parse_binary_expr(1)
}

// XParser.parse_expr_precedence stops before binary ops with precedence <= stopPrec.
// Used to avoid consuming `|` pattern separators in `when` value-switch arms!
function (mutable p: &XParser).parse_expr_precedence(stop_prec: integer) -> Expr {
    return p.parse_binary_expr(stop_prec + 1)
}

function (p: &XParser).cur_binary_op() -> (Operator, integer, boolean) {
    when p.tok is {
        XT_OR_KW => {
            return (OR_OR, 1, true)
        }
        XT_AND_KW => {
            return (AND_AND, 2, true)
        }
        XT_AND => {
            return (AND, 6, true)
        }
        XT_STAR => {
            return (MUL, 9, true)
        }
        XT_OP => {
            when p.op is {
                EQL, NEQ, LSS, LEQ, GTR, GEQ => {
                    return (p.op, 3, true)
                }
                OR => {
                    if p.stop_at_pattern_or {
                        return (0, 0, false)
                    }
                    return (OR, 4, true)
                }
                XOR => {
                    return (XOR, 5, true)
                }
                SHL, SHR => {
                    return (p.op, 7, true)
                }
                ADD, SUB => {
                    return (p.op, 8, true)
                }
                DIV, REM => {
                    return (p.op, 9, true)
                }
            }
        }
    }
    return (0, 0, false)
}

function (mutable p: &XParser).parse_binary_expr(min_prec: integer) -> Expr {
    let mutable lhs = p.parse_cast_expr()
    loop {
        let (op, prec, ok) = p.cur_binary_op()
        if not ok or prec < min_prec {
            break
        }
        let pos = p.pos()
        p.next()
        let rhs = p.parse_binary_expr(prec + 1)
        lhs = &Operation { op: op, x: lhs, y: rhs, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    return lhs
}

function (mutable p: &XParser).parse_cast_expr() -> Expr {
    let mutable e = p.parse_unary_expr()
    while p.tok == XT_AS {
        let pos = p.pos()
        p.next()
        let typ = p.parse_type()
        e = &CallExpr { fun: typ, arg_list: [e], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    return e
}

function (mutable p: &XParser).parse_unary_expr() -> Expr {
    when p.tok is {
        XT_OP => {
            if p.op == ADD or p.op == SUB or p.op == NOT {
                let pos = p.pos()
                let op = p.op
                p.next()
                let x = p.parse_unary_expr()
                return &Operation { op: op, x: x, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
        }
        XT_NOT_KW => {
            let pos = p.pos()
            p.next()
            let x = p.parse_unary_expr()
            return &Operation { op: NOT, x: x, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_TILDE => {
            let pos = p.pos()
            p.next()
            let x = p.parse_unary_expr()
            return &Operation { op: XOR, x: x, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_AND => {
            let pos = p.pos()
            p.next()
            _ = p.got(XT_MUTABLE)
            let x = p.parse_unary_expr()
            {
                let (op, ok) = try_as<&Operation>(x)
                if ok and op.op == MUL {
                    {
                        let (call, ok) = try_as<&CallExpr>(op.x)
                        if ok {
                            {
                                let (nm, ok) = try_as<&Name>(call.fun)
                                if ok and (nm.value == "new" or nm.value == "__x_new__") {
                                    return call
                                }
                            }
                        }
                    }
                }
            }
            return &Operation { op: AND, x: x, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_STAR => {
            let pos = p.pos()
            p.next()
            let x = p.parse_unary_expr()
            return &Operation { op: MUL, x: x, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
    }
    return p.parse_postfix_expr()
}

function (mutable p: &XParser).parse_postfix_expr() -> Expr {
    let mutable e = p.parse_atom()
    loop {
        when {
            p.tok == XT_DOT => {
                let pos = p.pos()
                p.next()
                let sel = p.parse_member_ident()
                {
                    let (mutable se, ok) = try_as<&SliceExpr>(e)
                    if ok and p.tok == XT_LPAREN {
                        if sel.value == "clip" {
                            p.next()
                            p.want(XT_RPAREN)
                            se.full = true
                            se.index[2] = se.index[1]
                            e = se
                            continue
                        }
                        if sel.value == "with_max_capacity" {
                            p.next()
                            let max_arg = p.parse_expr()
                            p.want(XT_RPAREN)
                            se.full = true
                            se.index[2] = max_arg
                            e = se
                            continue
                        }
                    }
                }
                e = &SelectorExpr { x: e, sel: sel, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
            p.tok == XT_LPAREN => {
                let pos = p.pos()
                {
                    let (ie, ok) = try_as<&IndexExpr>(e)
                    if ok {
                        {
                            let (nm, ok) = try_as<&Name>(ie.x)
                            if ok and (nm.value == "try_as" or nm.value == "assert_as") {
                                let (args, has_dots) = p.parse_arg_list()
                                if not has_dots and args.length() == 1 {
                                    e = &AssertExpr { x: args[0], type: ie.index, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                                    continue
                                }
                            }
                        }
                    }
                }
                let (args, has_dots) = p.parse_arg_list()
                e = &CallExpr { fun: e, arg_list: args, has_dots: has_dots, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
            p.tok == XT_OP and p.op == LSS => {
                {
                    let (targs, ok) = p.try_parse_expr_type_args()
                    if ok {
                        let pos = e.pos()
                        if targs.length() == 1 {
                            e = &IndexExpr { x: e, index: targs[0], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                        } else {
                            e = &IndexExpr { x: e, index: &ListExpr { elem_list: targs, expr: Expr_inner { node: Node_inner { pos_field: start_pos(targs[0]) } } }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                        }
                        continue
                    }
                }
                return e
            }
            p.tok == XT_LBRACK => {
                e = p.parse_index_or_slice(e)
            }
            p.tok == XT_LBRACE and p.can_parse_composite_brace() => {
                when e is type {
                    &Name, &SelectorExpr, &IndexExpr, &StructType, &SliceType, &ArrayType, &MapType => {
                        e = p.parse_composite_lit(e)
                        continue
                    }
                }
                return e
            }
            _ => {
                return e
            }
        }
    }
}

function (mutable p: &XParser).parse_index_or_slice(base: Expr) -> Expr {
    let pos = p.pos()
    p.want(XT_LBRACK)
    let saved = p.xnest
    if saved < 0 {
        p.xnest = 0
    }
    let saved_stop = p.stop_at_pattern_or
    p.stop_at_pattern_or = false
    defer function() {
        p.xnest = saved
        p.stop_at_pattern_or = saved_stop
    }()
    if p.got(XT_RANGE) {
        let mutable hi: Expr = nil
        if p.tok != XT_RBRACK {
            hi = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { nil, hi, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    if p.got(XT_DOT_DOT) {
        if p.tok != XT_RBRACK {
            p.syntax_error("bounded slices use '..<'; '..' only opens the end of a slice")
            _ = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { nil, nil, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    if p.got(XT_RANGE_INCL) {
        p.syntax_error("inclusive range '..=' is only supported in for ranges")
        let mutable hi: Expr = nil
        if p.tok != XT_RBRACK {
            hi = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { nil, hi, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    let first = p.parse_expr()
    if p.got(XT_RANGE) {
        let mutable hi: Expr = nil
        if p.tok != XT_RBRACK {
            hi = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { first, hi, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    if p.got(XT_DOT_DOT) {
        if p.tok != XT_RBRACK {
            p.syntax_error("bounded slices use '..<'; '..' only opens the end of a slice")
            _ = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { first, nil, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    if p.got(XT_RANGE_INCL) {
        p.syntax_error("inclusive range '..=' is only supported in for ranges")
        let mutable hi: Expr = nil
        if p.tok != XT_RBRACK {
            hi = p.parse_expr()
        }
        p.want(XT_RBRACK)
        return &SliceExpr { x: base, index: ([Expr; 3]) { first, hi, nil }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    p.want(XT_RBRACK)
    return &IndexExpr { x: base, index: first, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).parse_arg_list() -> ([Expr], boolean) {
    p.want(XT_LPAREN)
    let saved = p.xnest
    if saved < 0 {
        p.xnest = 0
    }
    let saved_stop = p.stop_at_pattern_or
    p.stop_at_pattern_or = false
    defer function() {
        p.xnest = saved
        p.stop_at_pattern_or = saved_stop
    }()
    let mutable args: [Expr] = nil
    let mutable has_dots = false
    while p.tok != XT_RPAREN and p.tok != XT_EOF {
        args = args.appending(p.parse_expr())
        if p.got(XT_DOTS) {
            has_dots = true
        }
        if not p.got(XT_COMMA) {
            break
        }
    }
    p.want(XT_RPAREN)
    return (args, has_dots)
}

function (mutable p: &XParser).parse_atom() -> Expr {
    when p.tok is {
        XT_LIT => {
            let pos = p.pos()
            let lit = &BasicLit { value: p.lit, kind: p.kind, bad: p.bad, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            p.next()
            return lit
        }
        XT_TRUE, XT_FALSE, XT_NIL => {
            let pos = p.pos()
            let nm = p.new_name(pos, p.lit)
            p.next()
            return nm
        }
        XT_FUNCTION => {
            let pos = p.pos()
            p.next()
            let ft = p.parse_func_signature()
            p.fnest += 1
            let body = p.parse_block_stmt()
            p.fnest -= 1
            if p.mode & CHECK_BRANCHES != 0 and body != nil and p.errcnt == 0 {
                check_branches(body, p.errh)
            }
            return &FuncLit { type: ft, body: body, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
        XT_STRUCT => {
            p.next()
            let st = p.parse_struct_body()
            if p.tok == XT_LBRACE and p.xnest >= 0 {
                return p.parse_composite_lit(st)
            }
            return &CompositeLit { type: st, rbrace: st.expr.node.pos_field, expr: Expr_inner { node: Node_inner { pos_field: st.expr.node.pos_field } } }
        }
        XT_LBRACK => {
            let pos = p.pos()
            let st = p.save()
            let saved_x = p.xnest
            p.xnest = 0
            p.speculative += 1
            let save_err = p.errcnt
            let ty = p.parse_type()
            let ok = p.errcnt == save_err and (p.tok == XT_COLON_COLON or p.tok == XT_LBRACE)
            p.speculative -= 1
            p.errcnt = save_err
            p.xnest = saved_x
            if ok {
                if p.got(XT_COLON_COLON) {
                    return p.finish_type_method_call(pos, ty)
                }
                return p.parse_composite_lit(ty)
            }
            p.restore(st)
            return p.parse_array_literal()
        }
        XT_LBRACE => {
            let pos = p.pos()
            let st = p.save()
            let saved_x = p.xnest
            p.xnest = 0
            p.speculative += 1
            let save_err = p.errcnt
            let ty = p.parse_type()
            let ok = p.errcnt == save_err and (p.tok == XT_COLON_COLON or p.tok == XT_LBRACE)
            p.speculative -= 1
            p.errcnt = save_err
            p.xnest = saved_x
            if ok {
                if p.got(XT_COLON_COLON) {
                    return p.finish_type_method_call(pos, ty)
                }
                return p.parse_composite_lit(ty)
            }
            p.restore(st)
            return p.parse_map_literal()
        }
        XT_LPAREN => {
            return p.parse_paren_or_type_method_atom()
        }
        _ => {
            if p.tok == XT_NAME or p.is_contextual_ident() {
                return p.parse_ident_or_static_path()
            }
            p.syntax_error("expected expression")
            let pos = p.pos()
            p.next()
            return &BadExpr { expr: Expr_inner { node: Node_inner { pos_field: pos } } }
        }
    }
}

function (mutable p: &XParser).parse_ident_or_static_path() -> Expr {
    let pos = p.pos()
    let name = p.parse_ident(true).value
    if name == "Channel" and p.tok == XT_OP and p.op == LSS {
        let st = p.save()
        p.idx -= 1
        p.sync_cur()
        p.speculative += 1
        let save_err = p.errcnt
        let ct = p.parse_non_union_type()
        if p.errcnt == save_err and p.got(XT_COLON_COLON) {
            p.speculative -= 1
            return p.finish_type_method_call(pos, ct)
        }
        p.speculative -= 1
        p.errcnt = save_err
        p.restore(st)
    }
    let mutable cur: Expr = nil
    {
        let (mapped, ok) = x_builtin_type_map[name]
        if ok {
            cur = p.new_name(pos, mapped)
        } else {
            cur = p.new_name(pos, name)
        }
    }
    if p.tok == XT_COLON_COLON {
        while p.got(XT_COLON_COLON) {
            let mpos = p.pos()
            let mutable member = p.parse_member_ident()
            let mutable is_unsafe = false
            {
                let (bn, ok) = try_as<&Name>(cur)
                if ok and bn.value == "unsafe" {
                    is_unsafe = true
                    member.value = map_unsafe_member(member.value)
                }
            }
            if not is_unsafe and member.value == "zero" and p.tok == XT_LPAREN and p.peek_tok(1).tok == XT_RPAREN {
                p.next()
                p.next()
                return p.lower_zero_call(pos, cur)
            }
            cur = &SelectorExpr { x: cur, sel: member, expr: Expr_inner { node: Node_inner { pos_field: mpos } } }
        }
        if p.tok == XT_OP and p.op == LSS {
            {
                let (targs, ok) = p.try_parse_expr_type_args()
                if ok {
                    if targs.length() == 1 {
                        cur = &IndexExpr { x: cur, index: targs[0], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    } else {
                        cur = &IndexExpr { x: cur, index: &ListExpr { elem_list: targs, expr: Expr_inner { node: Node_inner { pos_field: start_pos(targs[0]) } } }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    }
                    if p.got(XT_COLON_COLON) {
                        return p.finish_type_method_call(pos, cur)
                    }
                }
            }
        }
        return cur
    }
    if p.tok == XT_OP and p.op == LSS {
        {
            let (targs, ok) = p.try_parse_expr_type_args()
            if ok {
                if targs.length() == 1 {
                    cur = &IndexExpr { x: cur, index: targs[0], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                } else {
                    cur = &IndexExpr { x: cur, index: &ListExpr { elem_list: targs, expr: Expr_inner { node: Node_inner { pos_field: start_pos(targs[0]) } } }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                }
                if p.got(XT_COLON_COLON) {
                    return p.finish_type_method_call(pos, cur)
                }
                return cur
            }
        }
    }
    return cur
}

function (mutable p: &XParser).finish_type_method_call(pos: Pos, ty: Expr) -> Expr {
    let method = p.parse_member_ident()
    if method.value == "zero" and p.tok == XT_LPAREN and p.peek_tok(1).tok == XT_RPAREN {
        p.next()
        p.next()
        return p.lower_zero_call(pos, ty)
    }
    if p.tok == XT_LPAREN {
        let (args, has_dots) = p.parse_arg_list()
        {
            let lowered = p.try_lower_type_make_call(pos, ty, method.value, args)
            if lowered != nil {
                return lowered
            }
        }
        return &CallExpr {
            fun: &SelectorExpr { x: ty, sel: method, expr: Expr_inner { node: Node_inner { pos_field: method.expr.node.pos_field } } },
            arg_list: args,
            has_dots: has_dots,
            expr: Expr_inner { node: Node_inner { pos_field: pos } },
        }
    }
    return &SelectorExpr { x: ty, sel: method, expr: Expr_inner { node: Node_inner { pos_field: method.expr.node.pos_field } } }
}

function (mutable p: &XParser).lower_zero_call(pos: Pos, ty: Expr) -> Expr {
    return &Operation { op: MUL, x: &CallExpr { fun: p.new_name(pos, "__x_new__"), arg_list: [ty], expr: Expr_inner { node: Node_inner { pos_field: pos } } }, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).try_lower_type_make_call(pos: Pos, ty: Expr, method: string, args: [Expr]) -> Expr {
    when method is {
        "with_length" => {
            if args.length() == 1 {
                return &CallExpr { fun: p.new_name(pos, "__x_make__"), arg_list: [ty, args[0]], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
        }
        "with_capacity" => {
            when ty is type {
                &SliceType => {
                    if args.length() == 1 {
                        let zero = &BasicLit { value: "0", kind: INT_LIT, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                        return &CallExpr { fun: p.new_name(pos, "__x_make__"), arg_list: [ty, zero, args[0]], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    }
                }
                &MapType => {
                    if args.length() == 1 {
                        return &CallExpr { fun: p.new_name(pos, "__x_make__"), arg_list: [ty, args[0]], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                    }
                }
            }
        }
        "with_length_and_capacity" => {
            if args.length() == 2 {
                return &CallExpr { fun: p.new_name(pos, "__x_make__"), arg_list: [ty, args[0], args[1]], expr: Expr_inner { node: Node_inner { pos_field: pos } } }
            }
        }
        "new" => {
            when ty is type {
                &MapType, &ChanType, &SliceType => {
                    let make_args = ([Expr]) { ty }.extend(args)
                    return &CallExpr { fun: p.new_name(pos, "__x_make__"), arg_list: make_args, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
                }
            }
        }
    }
    return nil
}

function (mutable p: &XParser).parse_paren_or_type_method_atom() -> Expr {
    let pos = p.pos()
    let st = p.save()
    p.next()
    let saved_x = p.xnest
    p.xnest = 0
    p.speculative += 1
    let save_err = p.errcnt
    let ty = p.parse_type()
    if p.errcnt == save_err and p.got(XT_RPAREN) {
        if p.got(XT_COLON_COLON) {
            p.speculative -= 1
            p.xnest = saved_x
            return p.finish_type_method_call(pos, ty)
        }
        if p.tok == XT_LBRACE {
            when ty is type {
                &ArrayType, &SliceType, &MapType => {
                    p.speculative -= 1
                    p.xnest = saved_x
                    return p.parse_composite_lit(ty)
                }
                &StructType => {
                    if p.can_parse_composite_brace() {
                        p.speculative -= 1
                        p.xnest = saved_x
                        return p.parse_composite_lit(ty)
                    }
                }
            }
        }
    }
    p.speculative -= 1
    p.errcnt = save_err
    p.xnest = saved_x
    p.restore(st)
    p.want(XT_LPAREN)
    let saved = p.xnest
    let saved_stop = p.stop_at_pattern_or
    p.xnest = 0
    p.stop_at_pattern_or = false
    let first = p.parse_expr()
    if p.got(XT_COMMA) {
        let mutable elems: [Expr] = [first]
        while p.tok != XT_RPAREN and p.tok != XT_EOF {
            elems = elems.appending(p.parse_expr())
            if not p.got(XT_COMMA) {
                break
            }
        }
        p.xnest = saved
        p.stop_at_pattern_or = saved_stop
        p.want(XT_RPAREN)
        return &ListExpr { elem_list: elems, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
    }
    p.xnest = saved
    p.stop_at_pattern_or = saved_stop
    p.want(XT_RPAREN)
    return &ParenExpr { x: first, expr: Expr_inner { node: Node_inner { pos_field: pos } } }
}

function (mutable p: &XParser).can_parse_composite_brace() -> boolean {
    if p.xnest >= 0 {
        return true
    }
    if p.tok != XT_LBRACE {
        return false
    }
    if p.peek_tok(1).tok == XT_RBRACE {
        when p.peek_tok(2).tok is {
            XT_LBRACE, XT_IS, XT_AND_KW, XT_OR_KW, XT_OP, XT_DOT, XT_RPAREN, XT_RBRACK, XT_COMMA, XT_COLON, XT_ARROW => {
                return true
            }
        }
        return false
    }
    if p.peek_tok(2).tok == XT_COLON {
        return true
    }
    return false
}

function (mutable p: &XParser).parse_composite_lit(typ: Expr) -> &CompositeLit {
    let lpos = p.pos()
    p.want(XT_LBRACE)
    let saved = p.xnest
    p.xnest = 0
    defer function() {
        p.xnest = saved
    }()
    let mutable cl = &CompositeLit {}
    if typ != nil {
        cl.expr.node.pos_field = start_pos(typ)
    } else {
        cl.expr.node.pos_field = lpos
    }
    cl.type = typ
    p.skip_semi()
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let elem = p.parse_composite_elem()
        {
            let (_, is_kv) = try_as<&KeyValueExpr>(elem)
            if is_kv {
                cl.n_keys += 1
            }
        }
        cl.elem_list = cl.elem_list.appending(elem)
        if p.tok == XT_COMMA or p.tok == XT_SEMI {
            p.next()
            p.skip_semi()
        } else {
            break
        }
    }
    cl.rbrace = p.pos()
    p.want(XT_RBRACE)
    return cl
}

function (mutable p: &XParser).parse_composite_elem() -> Expr {
    if p.is_member_name() and p.peek_tok(1).tok == XT_COLON {
        let kpos = p.pos()
        let key = p.parse_member_ident()
        p.want(XT_COLON)
        let val = p.parse_composite_value()
        return &KeyValueExpr { key: key, value: val, expr: Expr_inner { node: Node_inner { pos_field: kpos } } }
    }
    let expr_or_key = p.parse_composite_value()
    if p.got(XT_COLON) {
        let val = p.parse_composite_value()
        return &KeyValueExpr { key: expr_or_key, value: val, expr: Expr_inner { node: Node_inner { pos_field: start_pos(expr_or_key) } } }
    }
    return expr_or_key
}

function (mutable p: &XParser).parse_composite_value() -> Expr {
    if p.tok == XT_LBRACE {
        // A brace here may be an unparenthesized map type prefix followed by
        // `::new()` / `::with_capacity(...)` or a composite literal (`{K: V} { ... }`),
        // or an untyped map literal. Speculatively parse the type prefix first.
        let pos = p.pos()
        let st = p.save()
        let saved_x = p.xnest
        p.xnest = 0
        p.speculative += 1
        let save_err = p.errcnt
        let ty = p.parse_type()
        let ok = p.errcnt == save_err and (p.tok == XT_COLON_COLON or p.tok == XT_LBRACE)
        p.speculative -= 1
        p.errcnt = save_err
        p.xnest = saved_x
        if ok {
            if p.got(XT_COLON_COLON) {
                return p.finish_type_method_call(pos, ty)
            }
            return p.parse_composite_lit(ty)
        }
        p.restore(st)
        return p.parse_composite_lit(nil)
    }
    return p.parse_expr()
}

function (mutable p: &XParser).parse_array_literal() -> &CompositeLit {
    let pos = p.pos()
    p.want(XT_LBRACK)
    let saved = p.xnest
    p.xnest = 0
    defer function() {
        p.xnest = saved
    }()
    let mutable cl = &CompositeLit {}
    cl.expr.node.pos_field = pos
    p.skip_semi()
    while p.tok != XT_RBRACK and p.tok != XT_EOF {
        let elem = p.parse_composite_elem()
        {
            let (_, is_kv) = try_as<&KeyValueExpr>(elem)
            if is_kv {
                cl.n_keys += 1
            }
        }
        cl.elem_list = cl.elem_list.appending(elem)
        if p.tok == XT_COMMA or p.tok == XT_SEMI {
            p.next()
            p.skip_semi()
        } else {
            break
        }
    }
    cl.rbrace = p.pos()
    p.want(XT_RBRACK)
    return cl
}

function (mutable p: &XParser).parse_map_literal() -> &CompositeLit {
    let pos = p.pos()
    p.want(XT_LBRACE)
    let saved = p.xnest
    p.xnest = 0
    defer function() {
        p.xnest = saved
    }()
    let mutable cl = &CompositeLit {}
    cl.expr.node.pos_field = pos
    p.skip_semi()
    while p.tok != XT_RBRACE and p.tok != XT_EOF {
        let k = p.parse_composite_value()
        p.want(XT_COLON)
        let v = p.parse_composite_value()
        cl.n_keys += 1
        cl.elem_list = cl.elem_list.appending(&KeyValueExpr { key: k, value: v, expr: Expr_inner { node: Node_inner { pos_field: start_pos(k) } } })
        if p.tok == XT_COMMA or p.tok == XT_SEMI {
            p.next()
            p.skip_semi()
        } else {
            break
        }
    }
    cl.rbrace = p.pos()
    p.want(XT_RBRACE)
    return cl
}

// Copyright 2026 The X Language Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/x_target.x

let x_unix_os: {string: boolean} = {
    "aix": true,
    "android": true,
    "darwin": true,
    "dragonfly": true,
    "freebsd": true,
    "hurd": true,
    "illumos": true,
    "ios": true,
    "linux": true,
    "netbsd": true,
    "openbsd": true,
    "solaris": true,
}

function eval_x_target_tag(tag: string) -> boolean {
    let goos = buildcfg::goos
    let goarch = buildcfg::goarch
    when tag is {
        "gc" => {
            return true
        }
        "gccgo", "cx", "faketime", "boringcrypto", "race", "msan", "asan", "netgo", "osusergo", "math_big_pure_go", "quicbasicnet" => {
            return false
        }
        "unix" => {
            return x_unix_os[goos]
        }
        "android", "darwin", "ios", "linux", "windows", "freebsd", "openbsd", "netbsd", "dragonfly", "solaris", "illumos", "aix", "plan9", "js", "wasip1", "hurd", "zos", "tamago" => {
            return goos == tag
        }
        "386", "amd64", "amd64p32", "arm", "armbe", "arm64", "arm64be", "loong64", "mips", "mipsle", "mips64", "mips64le", "ppc", "ppc64", "ppc64le", "riscv", "riscv64", "s390", "s390x", "sparc", "sparc64", "wasm" => {
            return goarch == tag
        }
        _ => {
            return false
        }
    }
}

// XParser.parse_and_eval_target_attr parses the interior of `@target( ... )` after `(` is consumed,
// stopping right after consuming the matching `)`.
function (mutable p: &XParser).parse_and_eval_target_attr() -> boolean {
    let res = p.parse_target_or()
    p.want(XT_RPAREN)
    return res
}

function (mutable p: &XParser).parse_target_or() -> boolean {
    let mutable lhs = p.parse_target_and()
    while p.tok == XT_OR_KW {
        p.next()
        let rhs = p.parse_target_and()
        lhs = lhs or rhs
    }
    return lhs
}

function (mutable p: &XParser).parse_target_and() -> boolean {
    let mutable lhs = p.parse_target_unary()
    while p.tok == XT_AND_KW {
        p.next()
        let rhs = p.parse_target_unary()
        lhs = lhs and rhs
    }
    return lhs
}

function (mutable p: &XParser).parse_target_unary() -> boolean {
    if p.tok == XT_NOT_KW or (p.tok == XT_OP and p.op == NOT) {
        p.next()
        return not p.parse_target_unary()
    }
    return p.parse_target_primary()
}

function (mutable p: &XParser).parse_target_primary() -> boolean {
    if p.tok == XT_LPAREN {
        p.next()
        let v = p.parse_target_or()
        p.want(XT_RPAREN)
        return v
    }
    if p.tok == XT_NAME {
        let key = p.lit
        p.next()
        if p.tok == XT_IS {
            p.next()
            let mutable val: string = ""
            if p.tok == XT_NAME or p.tok == XT_LIT {
                val = p.lit
                p.next()
            } else {
                p.syntax_error("expected identifier in @target")
                return false
            }
            when key is {
                "platform" => {
                    if val == "unix" {
                        return x_unix_os[buildcfg::goos]
                    }
                    return buildcfg::goos == val
                }
                "architecture" => {
                    return buildcfg::goarch == val
                }
                _ => {
                    return eval_x_target_tag(val)
                }
            }
        }
        return eval_x_target_tag(key)
    }
    if p.tok == XT_LIT and p.kind == INT_LIT {
        let val = p.lit
        p.next()
        return eval_x_target_tag(val)
    }
    p.syntax_error("unexpected token in @target: " + p.tok.string())
    p.next()
    return false
}
