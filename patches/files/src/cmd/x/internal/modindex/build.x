// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file is a lightly modified copy go/build/build.go with unused parts
// removed.

// X 0.0.3 — src/cmd/go/internal/modindex/build.x
module modindex

import bytes
import cmd.x.internal.fsys
import errors
import fmt
import x.ast
import x.build
import x.build.constraint
import x.token
import internal.syslist
import io
import io.fs
import path.filepath
import slices
import sort
import strings
import unicode
import unicode.utf8

// A Context specifies the supporting context for a build.
export struct Context {
    export goarch: string,
    export goos: string,
    export goroot: string,
    export gopath: string,
    export dir: string,
    export cx_enabled: boolean,
    export use_all_files: boolean,
    export compiler: string,
    export build_tags: [string],
    export tool_tags: [string],
    export release_tags: [string],
    export install_suffix: string,
    export join_path: ([string]...) -> string,
    export split_path_list: (string) -> [string],
    export is_abs_path: (string) -> boolean,
    export is_dir: (string) -> boolean,
    export has_subdir: (string, string) -> (string, boolean),
    export read_dir: (string) -> ([fs::FileInfo], Error),
    export open_file: (string) -> (io::ReadCloser, Error),
}

// Context.join_path_inner calls ctxt.JoinPath (if not nil) or else filepath.Join.
function (ctxt: &Context).join_path_inner(elem: [string]...) -> string {
    {
        let f = ctxt.join_path
        if f != nil {
            return f(elem...)
        }
    }
    return filepath::join(elem...)
}

// is_dir reports whether path is a directory.
function is_dir(path: string) -> boolean {
    let (fi, err) = fsys::stat(path)
    return err == nil and fi.is_dir()
}

let mutable default_tool_tags: [string]

let mutable default_release_tags: [string]

// NoGoError is the error used by Import to describe a directory
// containing no buildable Go source files. (It may still contain
// test files, files hidden by build tags, and so on.)
export struct NoGoError {
    export dir: string,
}

export function (e: &NoGoError).error() -> string {
    return "no buildable Go source files in " + e.dir
}

// MultiplePackageError describes a directory containing
// multiple buildable Go source files for multiple packages.
export struct MultiplePackageError {
    export dir: string,
    export packages: [string],
    export files: [string],
}

export function (e: &MultiplePackageError).error() -> string {
    return fmt::sprintf("found packages %s (%s) and %s (%s) in %s", e.packages[0], e.files[0], e.packages[1], e.files[1], e.dir)
}

function name_ext(name: string) -> string {
    let i = strings::last_index(name, ".")
    if i < 0 {
        return ""
    }
    return name[i..]
}

function file_list_for_ext(mutable p: &build::Package, ext: string) -> &[string] {
    when ext is {
        ".c" => {
            return &p.c_files
        }
        ".cc" | ".cpp" | ".cxx" => {
            return &p.cxx_files
        }
        ".m" => {
            return &p.m_files
        }
        ".h" | ".hh" | ".hpp" | ".hxx" => {
            return &p.h_files
        }
        ".f" | ".F" | ".for" | ".f90" => {
            return &p.f_files
        }
        ".s" | ".S" | ".sx" => {
            return &p.s_files
        }
        ".swig" => {
            return &p.swig_files
        }
        ".swigcxx" => {
            return &p.swig_cxx_files
        }
        ".syso" => {
            return &p.syso_files
        }
    }
    return nil
}

let b_slash_slash = "//" as [byte]

let b_slash_star = "/*" as [byte]

let b_star_slash = "*/" as [byte]

let b_plus_build = "+build" as [byte]

let mutable dummy_pkg: build::Package

// FileInfo records information learned about a file included in a build.
struct FileInfo {
    name: string,
    header: [byte],
    fset: &token::FileSet,
    parsed: &ast::File,
    parse_err: Error,
    imports: [FileImport],
    embeds: [FileEmbed],
    directives: [build::Directive],
    binary_only: boolean,
    go_build_constraint: string,
    plus_build_constraints: [string],
}

struct FileImport {
    path: string,
    pos: token::Pos,
    doc: &ast::CommentGroup,
}

struct FileEmbed {
    pattern: string,
    pos: token::Position,
}

let err_non_source = errors::new("non source file")

// get_file_info extracts the information needed from each go file for the module
// index.
// If Name denotes a Go program, matchFile reads until the end of the
// Imports and returns that section of the file in the FileInfo's Header field,
// even though it only considers text until the first non-comment
// for +build lines.
// getFileInfo will return errNonSource if the file is not a source or object
// file and shouldn't even be added to IgnoredFiles.
function get_file_info(dir: string, name: string, fset: &token::FileSet) -> (&FileInfo, Error) {
    if strings::has_prefix(name, "_") or strings::has_prefix(name, ".") {
        return (nil, nil)
    }
    let mutable i = strings::last_index(name, ".")
    if i < 0 {
        i = name.length()
    }
    let ext = name[i..]
    if ext != ".go" and ext != ".x" and file_list_for_ext(&dummy_pkg, ext) == nil {
        return (nil, err_non_source)
    }
    let mutable info = &FileInfo { name: filepath::join(dir, name), fset: fset }
    if ext == ".syso" {
        return (info, nil)
    }
    let (mutable f, mutable err) = fsys::open(info.name)
    if err != nil {
        return (nil, err)
    }
    let mutable ignore_binary_only: boolean = false
    if strings::has_suffix(name, ".go") or strings::has_suffix(name, ".x") {
        err = read_go_info(f, info)
        if strings::has_suffix(name, "_test.go") or strings::has_suffix(name, "_test.x") {
            ignore_binary_only = true
        }
    } else {
        (info.header, err) = read_comments(f)
    }
    f.close()
    if err != nil {
        return (nil, fmt::errorf("read %s: %v", info.name, err))
    }
    (info.go_build_constraint, info.plus_build_constraints, info.binary_only, err) = get_constraints(info.header)
    if err != nil {
        return (nil, fmt::errorf("%s: %v", name, err))
    }
    if ignore_binary_only and info.binary_only {
        info.binary_only = false
    }
    return (info, nil)
}

function clean_decls(m: {string: [token::Position]}) -> ([string], {string: [token::Position]}) {
    let mutable all = ([string])::with_capacity(m.length())
    for path in m.keys() {
        all = all.appending(path)
    }
    sort::strings(all)
    return (all, m)
}

let go_build_comment = "//go:build" as [byte]

let x_build_comment = "//x:build" as [byte]

let err_multiple_go_build = errors::new("multiple //go:build comments")

function is_go_build_comment(mutable line: [byte]) -> boolean {
    let mutable prefix: [byte] = nil
    when {
        bytes::has_prefix(line, go_build_comment) => {
            prefix = go_build_comment
        }
        bytes::has_prefix(line, x_build_comment) => {
            prefix = x_build_comment
        }
        _ => {
            return false
        }
    }
    line = bytes::trim_space(line)
    let rest = line[prefix.length()..]
    return rest.length() == 0 or bytes::trim_space(rest).length() < rest.length()
}

let binary_only_comment = "//go:binary-only-package" as [byte]

let x_binary_only_comment = "//x:binary-only-package" as [byte]

function get_constraints(mutable content: [byte]) -> (string, [string], boolean, Error) {
    let mutable plus_build: [string] = nil
    let mutable err: Error = nil
    let mutable go_build_bytes: [byte] = nil
    let mutable saw_binary_only: boolean = false
    (content, go_build_bytes, saw_binary_only, err) = parse_file_header(content)
    if err != nil {
        return ("", nil, false, err)
    }
    if go_build_bytes == nil {
        let mutable p = content
        while p.length() > 0 {
            let mutable line = p
            {
                let i = bytes::index_byte(line, '\n')
                if i >= 0 {
                    (line, p) = (line[..<i], p[i + 1..])
                } else {
                    p = p[p.length()..]
                }
            }
            line = bytes::trim_space(line)
            if not bytes::has_prefix(line, b_slash_slash) or not bytes::contains(line, b_plus_build) {
                continue
            }
            let text = line as string
            if not constraint::is_plus_build(text) {
                continue
            }
            plus_build = plus_build.appending(text)
        }
    }
    return (go_build_bytes as string, plus_build, saw_binary_only, nil)
}

function parse_file_header(content: [byte]) -> ([byte], [byte], boolean, Error) {
    let mutable go_build: [byte] = nil
    let mutable saw_binary_only: boolean = false
    let mutable end = 0
    let mutable p = content
    let mutable ended = false
    let mutable in_slash_star = false
    label 'lines:
    while p.length() > 0 {
        let mutable line = p
        {
            let i = bytes::index_byte(line, '\n')
            if i >= 0 {
                (line, p) = (line[..<i], p[i + 1..])
            } else {
                p = p[p.length()..]
            }
        }
        line = bytes::trim_space(line)
        if line.length() == 0 and not ended {
            end = content.length() - p.length()
            continue 'lines
        }
        if not bytes::has_prefix(line, b_slash_slash) {
            ended = true
        }
        if not in_slash_star and is_go_build_comment(line) {
            if go_build != nil {
                return (nil, nil, false, err_multiple_go_build)
            }
            go_build = line
        }
        if not in_slash_star and (bytes::equal(line, binary_only_comment) or bytes::equal(line, x_binary_only_comment)) {
            saw_binary_only = true
        }
        label 'comments:
        while line.length() > 0 {
            if in_slash_star {
                {
                    let i = bytes::index(line, b_star_slash)
                    if i >= 0 {
                        in_slash_star = false
                        line = bytes::trim_space(line[i + b_star_slash.length()..])
                        continue 'comments
                    }
                }
                continue 'lines
            }
            if bytes::has_prefix(line, b_slash_slash) {
                continue 'lines
            }
            if bytes::has_prefix(line, b_slash_star) {
                in_slash_star = true
                line = bytes::trim_space(line[b_slash_star.length()..])
                continue 'comments
            }
            break 'lines
        }
    }
    return (content[..<end], go_build, saw_binary_only, nil)
}

// Context.save_cx saves the information from the #cx lines in the import "C" comment.
// These lines set CFLAGS, CPPFLAGS, CXXFLAGS and LDFLAGS and pkg-config directives
// that affect the way cx's C code is built.
function (mutable ctxt: &Context).save_cx(filename: string, mutable di: &build::Package, text: string) -> Error {
    for line in strings::split_seq(text, "\n") {
        let orig = line
        line = strings::trim_space(line)
        if line.length() < 5 or line[..<4] != "#cx" or (line[4] != ' ' and line[4] != '\t') {
            continue
        }
        {
            let fields = strings::fields(line)
            if fields.length() == 3 and (fields[1] == "nocallback" or fields[1] == "noescape") {
                continue
            }
        }
        let (line, argstr, mutable ok) = strings::cut(strings::trim_space(line[4..]), ":")
        if not ok {
            return fmt::errorf("%s: invalid #cx line: %s", filename, orig)
        }
        let f = strings::fields(line)
        if f.length() < 1 {
            return fmt::errorf("%s: invalid #cx line: %s", filename, orig)
        }
        let cond = f[..<f.length() - 1]
        let verb = f[f.length() - 1]
        if cond.length() > 0 {
            let mutable ok = false
            for c in cond {
                if ctxt.match_auto(c, nil) {
                    ok = true
                    break
                }
            }
            if not ok {
                continue
            }
        }
        let (mutable args, err) = split_quoted(argstr)
        if err != nil {
            return fmt::errorf("%s: invalid #cx line: %s", filename, orig)
        }
        for (i, arg) in args {
            {
                (arg, ok) = expand_src_dir(arg, di.dir)
                if not ok {
                    return fmt::errorf("%s: malformed #cx argument: %s", filename, arg)
                }
            }
            args[i] = arg
        }
        when verb is {
            "CFLAGS" | "CPPFLAGS" | "CXXFLAGS" | "FFLAGS" | "LDFLAGS" => {
                ctxt.make_paths_absolute(args, di.dir)
            }
        }
        when verb is {
            "CFLAGS" => {
                di.cx_cflags = di.cx_cflags.extend(args)
            }
            "CPPFLAGS" => {
                di.cx_cppflags = di.cx_cppflags.extend(args)
            }
            "CXXFLAGS" => {
                di.cx_cxxflags = di.cx_cxxflags.extend(args)
            }
            "FFLAGS" => {
                di.cx_fflags = di.cx_fflags.extend(args)
            }
            "LDFLAGS" => {
                di.cx_ldflags = di.cx_ldflags.extend(args)
            }
            "pkg-config" => {
                di.cx_pkg_config = di.cx_pkg_config.extend(args)
            }
            _ => {
                return fmt::errorf("%s: invalid #cx verb: %s", filename, orig)
            }
        }
    }
    return nil
}

// expand_src_dir expands any occurrence of ${SRCDIR}, making sure
// the result is safe for the shell.
function expand_src_dir(str: string, mutable srcdir: string) -> (string, boolean) {
    srcdir = filepath::to_slash(srcdir)
    let chunks = strings::split(str, "${SRCDIR}")
    if chunks.length() < 2 {
        return (str, safe_cx_name(str))
    }
    let mutable ok = true
    for chunk in chunks {
        ok = ok and (chunk == "" or safe_cx_name(chunk))
    }
    ok = ok and (srcdir == "" or safe_cx_name(srcdir))
    let res = strings::join(chunks, srcdir)
    return (res, ok and res != "")
}

// Context.make_paths_absolute looks for compiler options that take paths and
// makes them absolute. We do this because through the 1.8 release we
// ran the compiler in the package directory, so any relative -I or -L
// options would be relative to that directory. In 1.9 we changed to
// running the compiler in the build directory, to get consistent
// build results (issue #19964). To keep builds working, we change any
// relative -I or -L options to be absolute.
// Using filepath.IsAbs and filepath.Join here means the results will be
// different on different systems, but that's OK: -I and -L options are
// inherently system-dependent.
function (ctxt: &Context).make_paths_absolute(mutable args: [string], src_dir: string) {
    let mutable next_path = false
    for (i, arg) in args {
        if next_path {
            if not filepath::is_abs(arg) {
                args[i] = filepath::join(src_dir, arg)
            }
            next_path = false
        } else if strings::has_prefix(arg, "-I") or strings::has_prefix(arg, "-L") {
            if arg.length() == 2 {
                next_path = true
            } else {
                if not filepath::is_abs(arg[2..]) {
                    args[i] = arg[..<2] + filepath::join(src_dir, arg[2..])
                }
            }
        }
    }
}

// NOTE: $ is not safe for the shell, but it is allowed here because of linker options like -Wl,$ORIGIN.
// We never pass these arguments to a shell (just to programs we construct argv for), so this should be okay.
// See golang.org/issue/6038.
// The @ is for OS X. See golang.org/issue/13720.
// The % is for Jenkins. See golang.org/issue/16959.
// The ! is because module paths may use them. See golang.org/issue/26716.
// The ~ and ^ are for sr.ht. See golang.org/issue/32260.
const SAFE_STRING = "+-.,/0123456789=ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz:$@%! ~^"

function safe_cx_name(s: string) -> boolean {
    if s == "" {
        return false
    }
    {
        let mutable i = 0
        while i < s.length() {
            {
                let c = s[i]
                if c < utf8::RUNE_SELF and strings::index_byte(SAFE_STRING, c) < 0 {
                    return false
                }
            }
            i += 1
        }
    }
    return true
}

// split_quoted splits the string s around each instance of one or more consecutive
// white space characters while taking into account quotes and escaping, and
// returns an array of substrings of s or an empty list if s contains only white space.
// Single quotes and double quotes are recognized to prevent splitting within the
// quoted region, and are removed from the resulting substrings. If a quote in s
// isn't closed err will be set and r will have the unclosed argument as the
// last element. The backslash is used for escaping.
// For example, the following string:
// a b:"c d" 'e''f'  "g\""
// Would be parsed as:
// []string{"a", "b:c d", "ef", `g"`}
function split_quoted(s: string) -> ([string], Error) {
    let mutable err: Error = nil
    let mutable args: [string] = nil
    let mutable arg = ([character])::with_length(s.length())
    let mutable escaped = false
    let mutable quoted = false
    let mutable quote = '\x00'
    let mutable i = 0
    for rune_val in s {
        when {
            escaped => {
                escaped = false
            }
            rune_val == '\\' => {
                escaped = true
                continue
            }
            quote != '\x00' => {
                if rune_val == quote {
                    quote = '\x00'
                    continue
                }
            }
            rune_val == '"' or rune_val == '\'' => {
                quoted = true
                quote = rune_val
                continue
            }
            unicode::is_space(rune_val) => {
                if quoted or i > 0 {
                    quoted = false
                    args = args.appending(arg[..<i] as string)
                    i = 0
                }
                continue
            }
        }
        arg[i] = rune_val
        i += 1
    }
    if quoted or i > 0 {
        args = args.appending(arg[..<i] as string)
    }
    if quote != 0 {
        err = errors::new("unclosed quote")
    } else if escaped {
        err = errors::new("unfinished escaping")
    }
    return (args, err)
}

// Context.match_auto interprets text as either a +build or //go:build expression (whichever works),
// reporting whether the expression matches the build context.
// matchAuto is only used for testing of tag evaluation
// and in #cx lines, which accept either syntax.
function (mutable ctxt: &Context).match_auto(mutable text: string, all_tags: {string: boolean}) -> boolean {
    if strings::contains_any(text, "&|()") {
        text = "//go:build " + text
    } else {
        text = "// +build " + text
    }
    let (x, err) = constraint::parse(text)
    if err != nil {
        return false
    }
    return ctxt.eval(x, all_tags)
}

function (mutable ctxt: &Context).eval(x: constraint::Expr, all_tags: {string: boolean}) -> boolean {
    return x.eval(function(tag: string) -> boolean {
        return ctxt.match_tag(tag, all_tags)
    })
}

// Context.match_tag reports whether the name is one of:
// cx (if cx is enabled)
// $GOOS
// $GOARCH
// boringcrypto
// ctxt.Compiler
// linux (if GOOS == android)
// solaris (if GOOS == illumos)
// tag (if tag is listed in ctxt.BuildTags or ctxt.ReleaseTags)
// It records all consulted tags in allTags.
function (ctxt: &Context).match_tag(mutable name: string, mutable all_tags: {string: boolean}) -> boolean {
    if all_tags != nil {
        all_tags[name] = true
    }
    if ctxt.cx_enabled and name == "cx" {
        return true
    }
    if name == ctxt.goos or name == ctxt.goarch or name == ctxt.compiler {
        return true
    }
    if ctxt.goos == "android" and name == "linux" {
        return true
    }
    if ctxt.goos == "illumos" and name == "solaris" {
        return true
    }
    if ctxt.goos == "ios" and name == "darwin" {
        return true
    }
    if name == "unix" and syslist::unix_os[ctxt.goos] {
        return true
    }
    if name == "boringcrypto" {
        name = "goexperiment.boringcrypto"
    }
    return slices::contains(ctxt.build_tags, name) or slices::contains(ctxt.tool_tags, name) or slices::contains(ctxt.release_tags, name)
}

// Context.good_os_arch_file returns false if the name contains a $GOOS or $GOARCH
// suffix which does not match the current system.
// The recognized name formats are:
// name_$(GOOS).*
// name_$(GOARCH).*
// name_$(GOOS)_$(GOARCH).*
// name_$(GOOS)_test.*
// name_$(GOARCH)_test.*
// name_$(GOOS)_$(GOARCH)_test.*
// Exceptions:
// if GOOS=android, then files with GOOS=linux are also matched.
// if GOOS=illumos, then files with GOOS=solaris are also matched.
// if GOOS=ios, then files with GOOS=darwin are also matched.
function (mutable ctxt: &Context).good_os_arch_file(mutable name: string, mutable all_tags: {string: boolean}) -> boolean {
    (name, _, _) = strings::cut(name, ".")
    let i = strings::index(name, "_")
    if i < 0 {
        return true
    }
    name = name[i..]
    let mutable l = strings::split(name, "_")
    {
        let n = l.length()
        if n > 0 and l[n - 1] == "test" {
            l = l[..<n - 1]
        }
    }
    let n = l.length()
    if n >= 2 and syslist::known_os[l[n - 2]] and syslist::known_arch[l[n - 1]] {
        if all_tags != nil {
            all_tags[l[n - 2]] = true
        }
        return ctxt.match_tag(l[n - 1], all_tags) and ctxt.match_tag(l[n - 2], all_tags)
    }
    if n >= 1 and (syslist::known_os[l[n - 1]] or syslist::known_arch[l[n - 1]]) {
        return ctxt.match_tag(l[n - 1], all_tags)
    }
    return true
}
