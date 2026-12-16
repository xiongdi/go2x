// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/asm/internal/lex/input.x
module lex

import fmt
import os
import path.filepath
import slices
import strconv
import strings
import text.scanner
import cmd.asm.internal.flags
import cmd.internal.objabi
import cmd.internal.src

// Input is the main input: a stack of readers and some macro definitions.
// It also handles #include processing (by pushing onto the input stack)
// and parses and instantiates macro definitions.
export struct Input {
    export stack: Stack,
    includes: [string],
    beginning_of_line: boolean,
    ifdef_stack: [boolean],
    macros: {string: &Macro},
    text_field: string,
    peek: boolean,
    peek_token: ScanToken,
    peek_text: string,
}

export function (self_recv: &Input).base() -> &src::PosBase {
    return self_recv.stack.base()
}

export function (self_recv: &Input).col() -> integer {
    return self_recv.stack.col()
}
export function (self_recv: &Input).line() -> integer {
    return self_recv.stack.line()
}


export function (self_recv: &Input).file() -> string {
    return self_recv.stack.file()
}

export function (self_recv: &Input).set_base(base: &src::PosBase) {
    self_recv.stack.set_base(base)
}

// new_input returns an Input from the given path.
export function new_input(name: string) -> &Input {
    return &Input { includes: ([string]) { filepath::dir(name) }.extend(flags::i), beginning_of_line: true, macros: predefine(flags::d) }
}

// predefine installs the macros set by the -D flag on the command line.
function predefine(defines: flags::MultiFlag) -> {string: &Macro} {
    let mutable macros = ({string: &Macro})::new()
    for name in defines {
        let mutable value = "1"
        let i = strings::index_rune(name, '=')
        if i > 0 {
            (name, value) = (name[..<i], name[i + 1..])
        }
        let tokens = tokenize(name)
        if tokens.length() != 1 or tokens[0].scan_token != scanner::IDENT {
            fmt::fprintf(os::stderr, "asm: parsing -D: %q is not a valid identifier name\n", tokens[0])
            flags::usage()
        }
        macros[name] = &Macro { name: name, args: nil, tokens: tokenize(value) }
    }
    return macros
}

let mutable panic_on_error: boolean

export function (mutable in: &Input).error(args: [any]...) {
    if panic_on_error {
        panic(fmt::errorf("%s:%d: %s", in.stack.file(), in.stack.line(), fmt::sprintln(args...)))
    }
    fmt::fprintf(os::stderr, "%s:%d: %s", in.stack.file(), in.stack.line(), fmt::sprintln(args...))
    os::exit(1)
}

// Input.expect_text is like Error but adds "got XXX" where XXX is a quoted representation of the most recent token.
function (mutable in: &Input).expect_text(args: [any]...) {
    in.error(args.appending_all(["; got", strconv::quote(in.stack.text())])...)
}

// Input.enabled reports whether the input is enabled by an ifdef, or is at the top level.
function (in: &Input).enabled() -> boolean {
    return in.ifdef_stack.length() == 0 or in.ifdef_stack[in.ifdef_stack.length() - 1]
}

function (mutable in: &Input).expect_newline(directive: string) {
    let tok = in.stack.next()
    if tok != '\n' {
        in.expect_text("expected newline after", directive)
    }
}

export function (mutable in: &Input).next() -> ScanToken {
    if in.peek {
        in.peek = false
        let tok = in.peek_token
        in.text_field = in.peek_text
        return tok
    }
    {
        let mutable nesting = 0
        while nesting < 100 {
            let tok = in.stack.next()
            when tok is {
                '#' => {
                    if not in.beginning_of_line {
                        in.error("'#' must be first item on line")
                    }
                    in.beginning_of_line = in.hash()
                    in.text_field = "#"
                    return '#'
                }
                scanner::IDENT => {
                    let name = in.stack.text()
                    let macro = in.macros[name]
                    if macro != nil {
                        nesting += 1
                        in.invoke_macro(macro)
                        continue
                    }
                    {
                        if tok == scanner::EOF and in.ifdef_stack.length() > 0 {
                            in.error("unclosed #ifdef or #ifndef")
                        }
                        in.beginning_of_line = tok == '\n'
                        if in.enabled() {
                            in.text_field = in.stack.text()
                            return tok
                        }
                    }
                }
                _ => {
                    if tok == scanner::EOF and in.ifdef_stack.length() > 0 {
                        in.error("unclosed #ifdef or #ifndef")
                    }
                    in.beginning_of_line = tok == '\n'
                    if in.enabled() {
                        in.text_field = in.stack.text()
                        return tok
                    }
                }
            }
        }
    }
    in.error("recursive macro invocation")
    return 0
}

export function (in: &Input).text() -> string {
    return in.text_field
}

// Input.hash processes a # preprocessor directive. It reports whether it completes.
function (mutable in: &Input).hash() -> boolean {
    let tok = in.stack.next()
    if tok != scanner::IDENT {
        in.expect_text("expected identifier after '#'")
    }
    if not in.enabled() {
        when in.stack.text() is {
            "else" | "endif" | "ifdef" | "ifndef" | "line" => {
            }
            _ => {
                return false
            }
        }
    }
    when in.stack.text() is {
        "define" => {
            in.define()
        }
        "else" => {
            in.else_()
        }
        "endif" => {
            in.endif()
        }
        "ifdef" => {
            in.ifdef(true)
        }
        "ifndef" => {
            in.ifdef(false)
        }
        "include" => {
            in.include()
        }
        "line" => {
            in.line_directive()
        }
        "undef" => {
            in.undef()
        }
        _ => {
            in.error("unexpected token after '#':", in.stack.text())
        }
    }
    return true
}

// Input.macro_name returns the name for the macro being referenced.
function (mutable in: &Input).macro_name() -> string {
    let tok = in.stack.next()
    if tok != scanner::IDENT {
        in.expect_text("expected identifier after # directive")
    }
    return in.stack.text()
}

// #define processing.
function (mutable in: &Input).define() {
    let name = in.macro_name()
    let (args, tokens) = in.macro_definition(name)
    in.define_macro(name, args, tokens)
}

// Input.define_macro stores the macro definition in the Input.
function (mutable in: &Input).define_macro(name: string, args: [string], tokens: [Token]) {
    if in.macros[name] != nil {
        in.error("redefinition of macro:", name)
    }
    in.macros[name] = &Macro { name: name, args: args, tokens: tokens }
}

// Input.macro_definition returns the list of formals and the tokens of the definition.
// The argument list is nil for no parens on the definition; otherwise a list of
// formal argument names.
function (mutable in: &Input).macro_definition(name: string) -> ([string], [Token]) {
    let prev_col = in.stack.col()
    let mutable tok = in.stack.next()
    if tok == '\n' or tok == scanner::EOF {
        return (nil, nil)
    }
    let mutable args: [string] = nil
    if tok == '(' and in.stack.col() == prev_col + 1 {
        let mutable accept_arg = true
        args = ([string])::with_length(0)
        label 'loop:
        loop {
            tok = in.stack.next()
            when tok is {
                ')' => {
                    tok = in.stack.next()
                    break 'loop
                }
                ',' => {
                    if accept_arg {
                        in.error("bad syntax in definition for macro:", name)
                    }
                    accept_arg = true
                }
                scanner::IDENT => {
                    if not accept_arg {
                        in.error("bad syntax in definition for macro:", name)
                    }
                    let arg = in.stack.text()
                    if slices::contains(args, arg) {
                        in.error("duplicate argument", arg, "in definition for macro:", name)
                    }
                    args = args.appending(arg)
                    accept_arg = false
                }
                _ => {
                    in.error("bad definition for macro:", name)
                }
            }
        }
    }
    let mutable tokens: [Token] = nil
    while tok != '\n' {
        if tok == scanner::EOF {
            in.error("missing newline in definition for macro:", name)
        }
        if tok == '\\' {
            tok = in.stack.next()
            if tok != '\n' and tok != '\\' {
                in.error("can only escape \\ or \\n in definition for macro:", name)
            }
        }
        tokens = tokens.appending(make(tok, in.stack.text()))
        tok = in.stack.next()
    }
    return (args, tokens)
}

// Input.invoke_macro pushes onto the input Stack a Slice that holds the macro definition with the actual
// parameters substituted for the formals.
// Invoking a macro does not touch the PC/line history.
function (mutable in: &Input).invoke_macro(macro: &Macro) {
    if macro.args == nil {
        in.push(new_slice(in.stack.base(), in.stack.line(), macro.tokens))
        return
    }
    let tok = in.stack.next()
    if tok != '(' {
        in.peek_token = tok
        in.peek_text = in.text_field
        in.peek = true
        in.push(new_slice(in.stack.base(), in.stack.line(), [make(MACRO_NAME, macro.name)]))
        return
    }
    let actuals = in.args_for(macro)
    let mutable tokens: [Token] = nil
    for tok in macro.tokens {
        if tok.scan_token != scanner::IDENT {
            tokens = tokens.appending(tok)
            continue
        }
        let substitution = actuals[tok.text]
        if substitution == nil {
            tokens = tokens.appending(tok)
            continue
        }
        tokens = tokens.extend(substitution)
    }
    in.push(new_slice(in.stack.base(), in.stack.line(), tokens))
}

// Input.args_for returns a map from formal name to actual value for this argumented macro invocation.
// The opening parenthesis has been absorbed.
function (mutable in: &Input).args_for(macro: &Macro) -> {string: [Token]} {
    let mutable args: [[Token]] = nil
    {
        let mutable arg_num = 0
        loop {
            let (tokens, tok) = in.collect_argument(macro)
            args = args.appending(tokens)
            if tok == ')' {
                break
            }
            arg_num += 1
        }
    }
    if macro.args.length() == 0 and args.length() == 1 and args[0] == nil {
        args = nil
    } else if args.length() != macro.args.length() {
        in.error("wrong arg count for macro", macro.name)
    }
    let mutable arg_map = ({string: [Token]})::new()
    for (i, arg) in args {
        arg_map[macro.args[i]] = arg
    }
    return arg_map
}

// Input.collect_argument returns the actual tokens for a single argument of a macro.
// It also returns the token that terminated the argument, which will always
// be either ',' or ')'. The starting '(' has been scanned.
function (mutable in: &Input).collect_argument(macro: &Macro) -> ([Token], ScanToken) {
    let mutable nesting = 0
    let mutable tokens: [Token] = nil
    loop {
        let tok = in.stack.next()
        if tok == scanner::EOF or tok == '\n' {
            in.error("unterminated arg list invoking macro:", macro.name)
        }
        if nesting == 0 and (tok == ')' or tok == ',') {
            return (tokens, tok)
        }
        if tok == '(' {
            nesting += 1
        }
        if tok == ')' {
            nesting -= 1
        }
        tokens = tokens.appending(make(tok, in.stack.text()))
    }
}

// #ifdef and #ifndef processing.
function (mutable in: &Input).ifdef(mutable truth: boolean) {
    let name = in.macro_name()
    in.expect_newline("#if[n]def")
    if not in.enabled() {
        truth = false
    } else {
        {
            let (_, defined) = in.macros[name]
            if not defined {
                truth = not truth
            }
        }
    }
    in.ifdef_stack = in.ifdef_stack.appending(truth)
}

// #else processing
function (mutable in: &Input).else_() {
    in.expect_newline("#else")
    if in.ifdef_stack.length() == 0 {
        in.error("unmatched #else")
    }
    if in.ifdef_stack.length() == 1 or in.ifdef_stack[in.ifdef_stack.length() - 2] {
        in.ifdef_stack[in.ifdef_stack.length() - 1] = not in.ifdef_stack[in.ifdef_stack.length() - 1]
    }
}

// #endif processing.
function (mutable in: &Input).endif() {
    in.expect_newline("#endif")
    if in.ifdef_stack.length() == 0 {
        in.error("unmatched #endif")
    }
    in.ifdef_stack = in.ifdef_stack[..<in.ifdef_stack.length() - 1]
}

// #include processing.
function (mutable in: &Input).include() {
    let tok = in.stack.next()
    if tok != scanner::STRING {
        in.expect_text("expected string after #include")
    }
    let (name, mutable err) = strconv::unquote(in.stack.text())
    if err != nil {
        in.error("unquoting include file name: ", err)
    }
    in.expect_newline("#include")
    let (mutable fd, _re_0_1) = os::open(name)
    err = _re_0_1
    if err != nil {
        for dir in in.includes {
            (fd, err) = os::open(filepath::join(dir, name))
            if err == nil {
                break
            }
        }
        if err != nil {
            in.error("#include:", err)
        }
    }
    in.push(new_tokenizer(name, fd, fd))
}

// #line processing.
function (mutable in: &Input).line_directive() {
    let mutable tok = in.stack.next()
    if tok != scanner::INT {
        in.expect_text("expected line number after #line")
    }
    let (line, mutable err) = strconv::atoi(in.stack.text())
    if err != nil {
        in.error("error parsing #line (cannot happen):", err)
    }
    tok = in.stack.next()
    if tok != scanner::STRING {
        in.expect_text("expected file name in #line")
    }
    let (file, _re_1_1) = strconv::unquote(in.stack.text())
    err = _re_1_1
    if err != nil {
        in.error("unquoting #line file name: ", err)
    }
    tok = in.stack.next()
    if tok != '\n' {
        in.error("unexpected token at end of #line: ", tok)
    }
    let pos = src::make_pos(in.stack.base(), (in.stack.line() as uint) + 1, 1)
    in.stack.set_base(src::new_line_pragma_base(pos, file, objabi::abs_file(objabi::working_dir(), file, *flags::trim_path), line as uint, 1))
}

// #undef processing
function (mutable in: &Input).undef() {
    let name = in.macro_name()
    if in.macros[name] == nil {
        in.error("#undef for undefined macro:", name)
    }
    let tok = in.stack.next()
    if tok != '\n' {
        in.error("syntax error in #undef for macro:", name)
    }
    in.macros.remove(name)
}

export function (mutable in: &Input).push(r: TokenReader) {
    if in.stack.tr.length() > 100 {
        in.error("input recursion")
    }
    in.stack.push(r)
}

export function (in: &Input).close() {
}
