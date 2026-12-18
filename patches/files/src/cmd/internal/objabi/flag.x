// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/internal/objabi/flag.x
module objabi

import flag
import fmt
import internal.bisect
import internal.buildcfg
import io
import log
import os
import reflect
import sort
import strconv
import strings

export function flagcount(name: string, usage: string, val: &integer) {
    flag::var(val as &Count, name, usage)
}

export function flagfn1(name: string, usage: string, f: (string) -> unit) {
    flag::var(f as Fn1, name, usage)
}

export function flagprint(w: io::Writer) {
    flag::command_line.set_output(w)
    flag::print_defaults()
}

export function flagparse(usage: () -> unit) {
    flag::usage = usage
    os::args = expand_args(os::args)
    flag::parse()
}

// expand_args expands "response files" arguments in the provided slice.
// A "response file" argument starts with '@' and the rest of that
// argument is a filename with arguments. Arguments are separated by
// whitespace, and can use single quotes (literal) or double quotes
// (with escape sequences). Each argument in the named files can also
// contain response file arguments. See Issue 77177.
// The returned slice 'out' aliases 'in' if the input did not contain
// any response file arguments.
// TODO: handle relative paths of recursive expansions in different directories?
// Is there a spec for this? Are relative paths allowed?
function expand_args(in: [string]) -> [string] {
    let mutable out: [string] = nil
    for (i, s) in in {
        if strings::has_prefix(s, "@") {
            if out == nil {
                out = ([string])::with_capacity(in.length() * 2)
                out = out.extend(in[..<i])
            }
            let (slurp, err) = os::read_file(s[1..])
            if err != nil {
                log::fatal(err)
            }
            let args = parse_args(slurp)
            out = out.extend(expand_args(args))
        } else if out != nil {
            out = out.appending(s)
        }
    }
    if out == nil {
        return in
    }
    return out
}

// parse_args parses response file content into arguments using GCC-compatible rules.
// Arguments are separated by whitespace. Single quotes preserve content literally.
// Double quotes allow escape sequences: \\, \", \$, \`, and backslash-newline
// for line continuation (both LF and CRLF). Outside quotes, backslash escapes the
// next character, backslash-newline is line continuation (both LF and CRLF).
// We aim to follow GCC's buildargv implementation.
// Source code: https://github.com/gcc-mirror/gcc/blob/releases/gcc-15.2.0/libiberty/argv.c#L167
// Known deviations from GCC:
// - CRLF is treated as line continuation to be Windows-friendly; GCC only recognizes LF.
// - Obsolete \f and \v are not treated as whitespaces
// This function is public to test with cmd/go/internal/work.encodeArg
export function parse_args(s: [byte]) -> [string] {
    let mutable args: [string] = nil
    let mutable arg = strings::Builder {}
    let mutable has_arg = false
    let mutable in_single_quote = false
    let mutable in_double_quote = false
    let mutable i = 0
    while i < s.length() {
        let c = s[i]
        if in_single_quote {
            if c == '\'' {
                in_single_quote = false
            } else {
                arg.write_byte(c)
            }
            i += 1
            continue
        }
        if in_double_quote {
            if c == '\\' and i + 1 < s.length() {
                let next = s[i + 1]
                when next is {
                    '\\' => {
                        arg.write_byte('\\')
                        i += 2
                    }
                    '"' => {
                        arg.write_byte('"')
                        i += 2
                    }
                    '$' => {
                        arg.write_byte('$')
                        i += 2
                    }
                    '`' => {
                        arg.write_byte('`')
                        i += 2
                    }
                    '\n' => {
                        i += 2
                    }
                    '\r' => {
                        if i + 2 < s.length() and s[i + 2] == '\n' {
                            i += 3
                        } else {
                            arg.write_byte(c)
                            i += 1
                        }
                    }
                    _ => {
                        arg.write_byte(c)
                        i += 1
                    }
                }
            } else if c == '"' {
                in_double_quote = false
                i += 1
            } else {
                arg.write_byte(c)
                i += 1
            }
            continue
        }
        when c is {
            ' ', '\t', '\n', '\r' => {
                if arg.len() > 0 or has_arg {
                    args = args.appending(arg.string())
                    arg.reset()
                    has_arg = false
                }
            }
            '\'' => {
                in_single_quote = true
                has_arg = true
            }
            '"' => {
                in_double_quote = true
                has_arg = true
            }
            '\\' => {
                if i + 1 < s.length() {
                    let next = s[i + 1]
                    if next == '\n' {
                        i += 2
                        continue
                    }
                    if next == '\r' and i + 2 < s.length() and s[i + 2] == '\n' {
                        i += 3
                        continue
                    }
                    arg.write_byte(next)
                    has_arg = true
                    i += 2
                    continue
                }
                i += 1
                continue
            }
            _ => {
                arg.write_byte(c)
            }
        }
        i += 1
    }
    if arg.len() > 0 or has_arg {
        args = args.appending(arg.string())
    }
    return args
}

export function add_version_flag() {
    flag::var(VersionFlag {}, "V", "print version and exit")
}

let mutable build_id: string

struct VersionFlag {}

export function (VersionFlag).is_bool_flag() -> boolean {
    return true
}

export function (VersionFlag).get() -> any {
    return nil
}

export function (VersionFlag).string() -> string {
    return ""
}

export function (VersionFlag).set(s: string) -> Error {
    let mutable name = os::args[0]
    name = name[strings::last_index(name, "/") + 1..]
    name = name[strings::last_index(name, "\\") + 1..]
    name = strings::trim_suffix(name, ".exe")
    let mutable p = ""
    {
        let goexperiment = buildcfg::experiment.string()
        if goexperiment != "" {
            p = " X:" + goexperiment
        }
    }
    if s == "full" {
        if strings::contains(buildcfg::version, "devel") {
            p += " buildID=" + build_id
        }
    }
    fmt::printf("%s version %s%s\n", name, buildcfg::version, p)
    os::exit(0)
    return nil
}

// Count is a flag.Value that is like a flag.Bool and a flag.Int.
// If used as -name, it increments the count, but -name=x sets the count.
// Used for verbose flag -v.
newtype Count = integer

export function (c: &Count).string() -> string {
    return fmt::sprint((*c) as integer)
}

export function (mutable c: &Count).set(s: string) -> Error {
    when s is {
        "true" => {
            *c += 1
        }
        "false" => {
            *c = 0
        }
        _ => {
            let (n, err) = strconv::atoi(s)
            if err != nil {
                return fmt::errorf("invalid count %q", s)
            }
            *c = n as Count
        }
    }
    return nil
}

export function (c: &Count).get() -> any {
    return (*c) as integer
}

export function (c: &Count).is_bool_flag() -> boolean {
    return true
}

export function (c: &Count).is_count_flag() -> boolean {
    return true
}

newtype Fn1 = (string) -> unit

export function (f: Fn1).set(s: string) -> Error {
    f(s)
    return nil
}

export function (f: Fn1).string() -> string {
    return ""
}

struct DebugField {
    name: string,
    help: string,
    concurrent_ok: boolean,
    val: any,
}

export struct DebugFlag {
    tab: {string: DebugField},
    concurrent_ok: &boolean,
    debug_ssa: DebugSSA,
}

// A DebugSSA function is called to set a -d ssa/... option.
// If nil, those options are reported as invalid options.
// If DebugSSA returns a non-empty string, that text is reported as a compiler error.
// If phase is "help", it should print usage information and terminate the process.
export newtype DebugSSA = (string, string, integer, string) -> string

// new_debug_flag constructs a DebugFlag for the fields of debug, which
// must be a pointer to a struct.
// Each field of *debug is a different value, named for the lower-case of the field name.
// Each field must be an int or string and must have a `help` struct tag.
// There may be an "Any bool" field, which will be set if any debug flags are set.
// The returned flag takes a comma-separated list of settings.
// Each setting is name=value; for ints, name is short for name=1.
// If debugSSA is non-nil, any debug flags of the form ssa/... will be
// passed to debugSSA for processing.
function debug_field_name(name: string) -> string {
    let mutable b = strings::Builder {}
    for i in 0..<name.length() {
        let c = name[i]
        if c == '_' {
            continue
        }
        if 'A' <= c and c <= 'Z' {
            b.write_byte(c - 'A' + 'a')
        } else {
            b.write_byte(c)
        }
    }
    return b.string()
}

export function new_debug_flag(debug: any, debug_ssa: DebugSSA) -> &DebugFlag {
    let mutable flag = &DebugFlag { tab: ({string: DebugField})::new(), debug_ssa: debug_ssa }
    let v = reflect::value_of(debug).elem()
    let t = v.type()
    {
        let mutable i = 0
        while i < t.num_field() {
            let f = t.field(i)
            let ptr = v.field(i).addr().interface()
            if f.name == "ConcurrentOk" or f.name == "concurrent_ok" {
                when ptr is type {
                    _ => {
                        panic("debug.ConcurrentOk must have type bool")
                    }
                    &boolean as ptr => {
                        flag.concurrent_ok = ptr
                    }
                }
                i += 1
                continue
            }
            let name = debug_field_name(f.name)
            let help = f.tag.get("help")
            if help == "" {
                panic(fmt::sprintf("debug.%s is missing help text", f.name))
            }
            let concurrent = f.tag.get("concurrent")
            when ptr is type {
                _ => {
                    panic(fmt::sprintf("debug.%s has invalid type %v (must be int, string, or *bisect.Matcher)", f.name, f.type))
                }
                &integer, &string, &&bisect::Matcher => {
                }
            }
            flag.tab[name] = DebugField { name: name, help: help, concurrent_ok: concurrent == "ok", val: ptr }
            i += 1
        }
    }
    return flag
}

export function (mutable f: &DebugFlag).set(debugstr: string) -> Error {
    if debugstr == "" {
        return nil
    }
    for name in strings::split_seq(debugstr, ",") {
        if name == "" {
            continue
        }
        if name == "help" {
            fmt::print(DEBUG_HELP_HEADER)
            let mutable max_len = 0
            let mutable names = ([string])::with_length(0)
            if f.debug_ssa != nil {
                max_len = "ssa/help".length()
            }
            for name in f.tab.keys() {
                if name.length() > max_len {
                    max_len = name.length()
                }
                names = names.appending(name)
            }
            sort::strings(names)
            let nl = fmt::sprintf("\n\t%-*s\t", max_len, "")
            for name in names {
                let help = f.tab[name].help
                fmt::printf("\t%-*s\t%s\n", max_len, name, strings::replace_all(help, "\n", nl))
            }
            if f.debug_ssa != nil {
                fmt::printf("\t%-*s\t%s\n", max_len, "ssa/help", "print help about SSA debugging")
            }
            os::exit(0)
        }
        let mutable val = 1
        let mutable valstring = ""
        let mutable have_int = true
        {
            let i = strings::index_any(name, "=:")
            if i >= 0 {
                let mutable err: Error = nil
                (name, valstring) = (name[..<i], name[i + 1..])
                (val, err) = strconv::atoi(valstring)
                if err != nil {
                    (val, have_int) = (1, false)
                }
            }
        }
        {
            let (t, ok) = f.tab[name]
            if ok {
                when t.val is type {
                    nil => {
                    }
                    &string as vp => {
                        *vp = valstring
                    }
                    &integer as vp => {
                        if not have_int {
                            log::fatalf("invalid debug value %v", name)
                        }
                        *vp = val
                    }
                    &&bisect::Matcher as vp => {
                        let mutable err: Error = nil
                        (*vp, err) = bisect::new(valstring)
                        if err != nil {
                            log::fatalf("debug flag %v: %v", name, err)
                        }
                    }
                    _ => {
                        panic("bad debugtab type")
                    }
                }
                if not t.concurrent_ok and f.concurrent_ok != nil {
                    *f.concurrent_ok = false
                }
            } else if f.debug_ssa != nil and strings::has_prefix(name, "ssa/") {
                let mutable phase = name[4..]
                let mutable flag = "debug"
                {
                    let i = strings::index(phase, "/")
                    if i >= 0 {
                        flag = phase[i + 1..]
                        phase = phase[..<i]
                    }
                }
                let err = f.debug_ssa(phase, flag, val, valstring)
                if err != "" {
                    log::fatal(err)
                }
                *f.concurrent_ok = false
            } else {
                return fmt::errorf("unknown debug key %s\n", name)
            }
        }
    }
    return nil
}

const DEBUG_HELP_HEADER = "usage: -d arg[,arg]* and arg is <key>[=<value>]\n\n<key> is one of:\n\n"

export function (f: &DebugFlag).string() -> string {
    return ""
}
