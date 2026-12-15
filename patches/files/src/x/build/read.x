// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/x/build/read.x
module build

import bufio
import bytes
import errors
import fmt
import x.ast
import x.parser
import x.scanner
import x.token
import io
import path
import strconv
import strings
import unicode
import unicode.utf8
import unsafe as _

struct ImportReader {
    b: &bufio::Reader,
    buf: [byte],
    peek: byte,
    err: Error,
    eof: boolean,
    nerr: integer,
    pos: token::Position,
}

let bom: [byte] = [0xef, 0xbb, 0xbf]

//x:linkname new_import_reader go/build.newImportReader
function new_import_reader(name: string, r: io::Reader) -> &ImportReader {
    let mutable b = bufio::new_reader(r)
    {
        let (leading_bytes, err) = b.peek(3)
        if err == nil and bytes::equal(leading_bytes, bom) {
            b.discard(3)
        }
    }
    return &ImportReader { b: b, pos: token::Position { filename: name, line: 1, column: 1 } }
}

//x:linkname is_ident go/build.isIdent
function is_ident(c: byte) -> boolean {
    return ('A' <= c and c <= 'Z') or ('a' <= c and c <= 'z') or ('0' <= c and c <= '9') or c == '_' or c >= utf8::RUNE_SELF
}

//x:linkname err_syntax go/build.errSyntax
let err_syntax = errors::new("syntax error")

//x:linkname err_nul go/build.errNUL
let err_nul = errors::new("unexpected NUL in input")

// ImportReader.syntax_error records a syntax error, but only if an I/O error has not already been recorded.
function (mutable r: &ImportReader).syntax_error() {
    if r.err == nil {
        r.err = err_syntax
    }
}

// ImportReader.read_byte reads the next byte from the input, saves it in buf, and returns it.
// If an error occurs, readByte records the error in r.err and returns 0.
function (mutable r: &ImportReader).read_byte() -> byte {
    let (mutable c, mutable err) = r.b.read_byte()
    if err == nil {
        r.buf = r.buf.appending(c)
        if c == 0 {
            err = err_nul
        }
    }
    if err != nil {
        if err == io::eof {
            r.eof = true
        } else if r.err == nil {
            r.err = err
        }
        c = 0
    }
    return c
}

// ImportReader.read_rest reads the entire rest of the file into r.buf.
function (mutable r: &ImportReader).read_rest() {
    loop {
        if r.buf.length() == r.buf.capacity() {
            r.buf = r.buf.appending(0)[..<r.buf.length()]
        }
        let (n, err) = r.b.read(r.buf[r.buf.length()..<r.buf.capacity()])
        r.buf = r.buf[..<r.buf.length() + n]
        if err != nil {
            if err == io::eof {
                r.eof = true
            } else if r.err == nil {
                r.err = err
            }
            break
        }
    }
}

// ImportReader.peek_byte returns the next byte from the input reader but does not advance beyond it.
// If skipSpace is set, peekByte skips leading spaces and comments.
function (mutable r: &ImportReader).peek_byte(skip_space: boolean) -> byte {
    if r.err != nil {
        {
            r.nerr += 1
            if r.nerr > 10000 {
                panic("x/build: import reader looping")
            }
        }
        return 0
    }
    let mutable c = r.peek
    if c == 0 {
        c = r.read_byte()
    }
    while r.err == nil and not r.eof {
        if skip_space {
            when c is {
                ' ' | '\f' | '\t' | '\r' | '\n' | ';' => {
                    c = r.read_byte()
                    continue
                }
                '/' => {
                    c = r.read_byte()
                    if c == '/' {
                        while c != '\n' and r.err == nil and not r.eof {
                            c = r.read_byte()
                        }
                    } else if c == '*' {
                        let mutable c1: byte = 0
                        while (c != '*' or c1 != '/') and r.err == nil {
                            if r.eof {
                                r.syntax_error()
                            }
                            (c, c1) = (c1, r.read_byte())
                        }
                    } else {
                        r.syntax_error()
                    }
                    c = r.read_byte()
                    continue
                }
            }
        }
        break
    }
    r.peek = c
    return r.peek
}

// ImportReader.next_byte is like peekByte but advances beyond the returned byte.
function (mutable r: &ImportReader).next_byte(skip_space: boolean) -> byte {
    let c = r.peek_byte(skip_space)
    r.peek = 0
    return c
}

// ImportReader.read_keyword reads the given keyword from the input.
// If the keyword is not present, readKeyword records a syntax error.
function (mutable r: &ImportReader).read_keyword(kw: string) {
    r.peek_byte(true)
    {
        let mutable i = 0
        while i < kw.length() {
            if r.next_byte(false) != kw[i] {
                r.syntax_error()
                return
            }
            i += 1
        }
    }
    if is_ident(r.peek_byte(false)) {
        r.syntax_error()
    }
}

// ImportReader.read_ident reads an identifier from the input.
// If an identifier is not present, readIdent records a syntax error.
function (mutable r: &ImportReader).read_ident() {
    let c = r.peek_byte(true)
    if not is_ident(c) {
        r.syntax_error()
        return
    }
    while is_ident(r.peek_byte(false)) {
        r.peek = 0
    }
}

// ImportReader.read_string reads a quoted string literal from the input.
// If an identifier is not present, readString records a syntax error.
function (mutable r: &ImportReader).read_string() {
    when r.next_byte(true) is {
        '`' => {
            while r.err == nil {
                if r.next_byte(false) == '`' {
                    break
                }
                if r.eof {
                    r.syntax_error()
                }
            }
        }
        '"' => {
            while r.err == nil {
                let c = r.next_byte(false)
                if c == '"' {
                    break
                }
                if r.eof or c == '\n' {
                    r.syntax_error()
                }
                if c == '\\' {
                    r.next_byte(false)
                }
            }
        }
        _ => {
            r.syntax_error()
        }
    }
}

// ImportReader.read_import reads an import clause - optional identifier followed by quoted string -
// from the input.
function (mutable r: &ImportReader).read_import() {
    let c = r.peek_byte(true)
    if c == '.' {
        r.peek = 0
    } else if is_ident(c) {
        r.read_ident()
    }
    r.read_string()
}

// read_comments is like io.ReadAll, except that it only reads the leading
// block of comments in the file.
// readComments should be an internal detail,
// but widely used packages access it using linkname.
// Notable members of the hall of shame include:
// - github.com/bazelbuild/bazel-gazelle
// Do not remove or change the type signature.
// See go.dev/issue/67401.
//x:linkname read_comments go/build.readComments
function read_comments(f: io::Reader) -> ([byte], Error) {
    let mutable r = new_import_reader("", f)
    r.peek_byte(true)
    if r.err == nil and not r.eof {
        r.buf = r.buf[..<r.buf.length() - 1]
    }
    return (r.buf, r.err)
}

//x:linkname read_go_info go/build.readGoInfo
// read_go_info expects a Go file as input and reads the file up to and including the import section.
// It records what it learned in *info.
// If info.fset is non-nil, readGoInfo parses the file and sets info.parsed, info.parseErr,
// info.imports and info.embeds.
// It only returns an error if there are problems reading the file,
// not for syntax errors in the file itself.
function read_go_info(f: io::Reader, mutable info: &FileInfo) -> Error {
    if strings::has_suffix(info.name, ".x") {
        return read_x_info(f, info)
    }
    let mutable r = new_import_reader(info.name, f)
    r.read_keyword("package")
    r.read_ident()
    while r.peek_byte(true) == 'i' {
        r.read_keyword("import")
        if r.peek_byte(true) == '(' {
            r.next_byte(false)
            while r.peek_byte(true) != ')' and r.err == nil {
                r.read_import()
            }
            r.next_byte(false)
        } else {
            r.read_import()
        }
    }
    info.header = r.buf
    if r.err == nil and not r.eof {
        info.header = r.buf[..<r.buf.length() - 1]
    }
    if r.err == err_syntax {
        r.err = nil
        r.read_rest()
        info.header = r.buf
    }
    if r.err != nil {
        return r.err
    }
    if info.fset == nil {
        return nil
    }
    (info.parsed, info.parse_err) = parser::parse_file(info.fset, info.name, info.header, parser::IMPORTS_ONLY | parser::PARSE_COMMENTS | parser::SKIP_OBJECT_RESOLUTION)
    if info.parse_err != nil {
        return nil
    }
    let mutable has_embed = false
    for decl in info.parsed.decls {
        let (d, ok) = try_as<&ast::GenDecl>(decl)
        if not ok {
            continue
        }
        for dspec in d.specs {
            let (mutable spec, ok) = try_as<&ast::ImportSpec>(dspec)
            if not ok {
                continue
            }
            let quoted = spec.path.value
            let (path, err) = strconv::unquote(quoted)
            if err != nil {
                return fmt::errorf("parser returned invalid quoted string: <%s>", quoted)
            }
            if not is_valid_import(path) {
                info.parse_err = &scanner::ErrorValue { pos: info.fset.position(spec.pos()), msg: "invalid import path: " + path }
                info.imports = nil
                return nil
            }
            if path == "embed" {
                has_embed = true
            }
            let mutable doc = spec.doc
            if doc == nil and d.specs.length() == 1 {
                doc = d.doc
            }
            info.imports = info.imports.appending(FileImport { path: path, pos: spec.pos(), doc: doc })
        }
    }
    for group in info.parsed.comments {
        if group.pos() >= info.parsed.package {
            break
        }
        for c in group.list {
            if strings::has_prefix(c.text, "//go:") {
                info.directives = info.directives.appending(Directive { text: c.text, pos: info.fset.position(c.slash) })
            } else if strings::has_prefix(c.text, "//x:") {
                info.directives = info.directives.appending(Directive { text: "//go:" + c.text[4..], pos: info.fset.position(c.slash) })
            }
        }
    }
    if has_embed {
        r.read_rest()
        let mutable fset = token::new_file_set()
        let file = fset.add_file(r.pos.filename, -1, r.buf.length())
        let mutable sc = scanner::Scanner {}
        sc.init(file, r.buf, nil, scanner::SCAN_COMMENTS)
        loop {
            let (pos, tok, lit) = sc.scan()
            if tok == token::EOF {
                break
            }
            if tok == token::COMMENT and (strings::has_prefix(lit, "//go:embed") or strings::has_prefix(lit, "//x:embed")) {
                let mutable norm_lit = lit
                if strings::has_prefix(norm_lit, "//x:embed") {
                    norm_lit = "//go:embed" + norm_lit["//x:embed".length()..]
                }
                let (embs, err) = parse_go_embed(fset, pos, norm_lit)
                if err == nil {
                    info.embeds = info.embeds.extend(embs)
                }
            }
        }
    }
    return nil
}

//x:linkname is_valid_import go/build.isValidImport
// is_valid_import checks if the import is a valid import using the more strict
// checks allowed by the implementation restriction in https://go.dev/ref/spec#Import_declarations.
// It was ported from the function of the same name that was removed from the
// parser in CL 424855, when the parser stopped doing these checks.
function is_valid_import(s: string) -> boolean {
    const ILLEGAL_CHARS = "!\"#$%&'()*,:;<=>?[\\]^{|}" + "`\uFFFD"
    for r in s {
        if not unicode::is_graphic(r) or unicode::is_space(r) or strings::contains_rune(ILLEGAL_CHARS, r) {
            return false
        }
    }
    return s != ""
}

//x:linkname parse_go_embed go/build.parseGoEmbed
// parse_go_embed parses a "//go:embed" to extract the glob patterns.
// It accepts unquoted space-separated patterns as well as double-quoted and back-quoted Go strings.
// This must match the behavior of cmd/compile/internal/noder.go.
function parse_go_embed(mutable fset: &token::FileSet, pos: token::Pos, comment: string) -> ([FileEmbed], Error) {
    let (mutable dir, ok) = ast::parse_directive(pos, comment)
    if not ok or dir.tool != "go" or dir.name != "embed" {
        return (nil, nil)
    }
    let (args, err) = dir.parse_args()
    if err != nil {
        return (nil, err)
    }
    let mutable list: [FileEmbed] = nil
    for arg in args {
        list = list.appending(FileEmbed { pattern: arg.arg, pos: fset.position(arg.pos) })
    }
    return (list, nil)
}

//x:linkname normalize_x_module_path go/build.normalizeXModulePath
// normalize_x_module_path converts a dotted X module/import path (e.g., "std.unsafe"
// or "std.golang.org.x.net.dns.dnsmessage") into a Go import path and package name,
// matching cmd/compile/internal/syntax/x_parser.go.
function normalize_x_module_path(raw: string) -> (string, string) {
    let mutable import_path: string = ""
    if raw == "" {
        return ("", "")
    }
    let segs = strings::split(raw, ".")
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
            if seg.length() > 0 and seg[0] == 'v' and i + 1 < segs.length() and segs[i + 1].length() > 0 and '0' <= segs[i + 1][0] and segs[i + 1][0] <= '9' {
                let mutable v = seg
                while i + 1 < segs.length() and segs[i + 1].length() > 0 and '0' <= segs[i + 1][0] and segs[i + 1][0] <= '9' {
                    i += 1
                    v += "." + segs[i]
                }
                normalized = normalized.appending(v)
                i += 1
                continue
            }
            if seg != "" {
                normalized = normalized.appending(seg)
            }
            i += 1
        }
    }
    if normalized.length() == 0 {
        return ("", "")
    }
    import_path = path::join(normalized...)
    let mutable last = normalized[normalized.length() - 1]
    last = strings::new_replacer(".", "_", "-", "_").replace(last)
    return (import_path, last)
}

//x:linkname read_x_info go/build.readXInfo
// read_x_info reads an X source file's module/import header and directive comments,
// constructing a synthetic Go header in info.header and populating info.parsed,
// info.imports, info.directives, and info.embeds.
function read_x_info(f: io::Reader, mutable info: &FileInfo) -> Error {
    let (mutable data, err) = io::read_all(f)
    if err != nil {
        return err
    }
    if bytes::has_prefix(data, bom) {
        data = data[bom.length()..]
    }
    let mutable hdr = bytes::Buffer {}
    let mutable pkg_emitted = false
    let mutable in_block_comment = false
    let mutable has_embed = false
    let lines = strings::split(data as string, "\n")
    for raw_line in lines {
        let line = strings::trim_suffix(raw_line, "\r")
        let trimmed = strings::trim_space(line)
        if not pkg_emitted {
            if strings::has_prefix(trimmed, "//") {
                hdr.write_string(line)
                hdr.write_byte('\n')
                continue
            }
            if in_block_comment {
                {
                    let idx = strings::index(trimmed, "*/")
                    if idx >= 0 {
                        in_block_comment = false
                    }
                }
                continue
            }
            if strings::has_prefix(trimmed, "/*") {
                if not strings::contains(trimmed[2..], "*/") {
                    in_block_comment = true
                }
                continue
            }
            if trimmed == "" {
                hdr.write_byte('\n')
                continue
            }
            if strings::has_prefix(trimmed, "package ") or strings::has_prefix(trimmed, "package\t") {
                hdr.write_string(line)
                hdr.write_byte('\n')
                pkg_emitted = true
                continue
            }
            if strings::has_prefix(trimmed, "module ") or strings::has_prefix(trimmed, "module\t") {
                let mutable rest = strings::trim_space(strings::trim_prefix(trimmed, "module"))
                {
                    let idx = strings::index(rest, "//")
                    if idx >= 0 {
                        rest = strings::trim_space(rest[..<idx])
                    }
                }
                let (_, mutable pkg_name) = normalize_x_module_path(rest)
                if pkg_name == "" {
                    pkg_name = "_"
                }
                hdr.write_string("package ")
                hdr.write_string(pkg_name)
                hdr.write_byte('\n')
                pkg_emitted = true
                continue
            }
            break
        }
        if in_block_comment {
            if strings::contains(trimmed, "*/") {
                in_block_comment = false
            }
            continue
        }
        if strings::has_prefix(trimmed, "/*") {
            if not strings::contains(trimmed[2..], "*/") {
                in_block_comment = true
            }
            continue
        }
        if trimmed == "" or strings::has_prefix(trimmed, "//") {
            if strings::has_prefix(trimmed, "//go:embed") or strings::has_prefix(trimmed, "// go:embed") or strings::has_prefix(trimmed, "//x:embed") or strings::has_prefix(trimmed, "// x:embed") {
                has_embed = true
            }
            continue
        }
        if strings::has_prefix(trimmed, "import ") or strings::has_prefix(trimmed, "import\t") {
            let mutable rest = strings::trim_space(strings::trim_prefix(trimmed, "import"))
            {
                let idx = strings::index(rest, "//")
                if idx >= 0 {
                    rest = strings::trim_space(rest[..<idx])
                }
            }
            let mutable alias = ""
            {
                let as_idx = strings::index(rest, " as ")
                if as_idx >= 0 {
                    alias = strings::trim_space(rest[as_idx + 4..])
                    rest = strings::trim_space(rest[..<as_idx])
                }
            }
            let mutable imp_path: string = ""
            if strings::has_prefix(rest, "\"") {
                {
                    let (u, err) = strconv::unquote(rest)
                    if err == nil {
                        imp_path = u
                    }
                }
            } else {
                (imp_path, _) = normalize_x_module_path(rest)
            }
            if imp_path != "" {
                if imp_path == "embed" or imp_path == "std/embed" {
                    has_embed = true
                }
                hdr.write_string("import ")
                if alias != "" {
                    hdr.write_string(alias)
                    hdr.write_byte(' ')
                }
                hdr.write_string(strconv::quote(imp_path))
                hdr.write_byte('\n')
            }
            continue
        }
        if strings::contains(trimmed, "//go:embed") or strings::contains(trimmed, "// go:embed") or strings::contains(trimmed, "//x:embed") or strings::contains(trimmed, "// x:embed") {
            has_embed = true
        }
        break
    }
    info.header = hdr.bytes()
    if info.fset == nil {
        return nil
    }
    (info.parsed, info.parse_err) = parser::parse_file(info.fset, info.name, info.header, parser::IMPORTS_ONLY | parser::PARSE_COMMENTS | parser::SKIP_OBJECT_RESOLUTION)
    if info.parse_err != nil {
        return nil
    }
    for decl in info.parsed.decls {
        let (d, ok) = try_as<&ast::GenDecl>(decl)
        if not ok {
            continue
        }
        for dspec in d.specs {
            let (mutable spec, ok) = try_as<&ast::ImportSpec>(dspec)
            if not ok {
                continue
            }
            let quoted = spec.path.value
            let (p, err) = strconv::unquote(quoted)
            if err != nil {
                return fmt::errorf("parser returned invalid quoted string: <%s>", quoted)
            }
            if not is_valid_import(p) {
                info.parse_err = &scanner::ErrorValue { pos: info.fset.position(spec.pos()), msg: "invalid import path: " + p }
                info.imports = nil
                return nil
            }
            if p == "embed" {
                has_embed = true
            }
            let mutable doc = spec.doc
            if doc == nil and d.specs.length() == 1 {
                doc = d.doc
            }
            info.imports = info.imports.appending(FileImport { path: p, pos: spec.pos(), doc: doc })
        }
    }
    for group in info.parsed.comments {
        if group.pos() >= info.parsed.package {
            break
        }
        for c in group.list {
            if strings::has_prefix(c.text, "//go:") {
                info.directives = info.directives.appending(Directive { text: c.text, pos: info.fset.position(c.slash) })
            } else if strings::has_prefix(c.text, "//x:") {
                info.directives = info.directives.appending(Directive { text: "//go:" + c.text[4..], pos: info.fset.position(c.slash) })
            }
        }
    }
    if has_embed or bytes::contains(data, "//go:embed" as [byte]) or bytes::contains(data, "// go:embed" as [byte]) or bytes::contains(data, "//x:embed" as [byte]) or bytes::contains(data, "// x:embed" as [byte]) {
        let mutable fset = token::new_file_set()
        let mutable file = fset.add_file(info.name, -1, data.length())
        for (i, raw_line) in lines {
            let mutable trimmed = strings::trim_space(strings::trim_suffix(raw_line, "\r"))
            if strings::has_prefix(trimmed, "// go:embed") {
                trimmed = "//go:embed" + strings::trim_prefix(trimmed, "// go:embed")
            } else if strings::has_prefix(trimmed, "//x:embed") {
                trimmed = "//go:embed" + strings::trim_prefix(trimmed, "//x:embed")
            } else if strings::has_prefix(trimmed, "// x:embed") {
                trimmed = "//go:embed" + strings::trim_prefix(trimmed, "// x:embed")
            }
            if strings::has_prefix(trimmed, "//go:embed") {
                let mutable offset = 0
                {
                    let mutable j = 0
                    while j < i {
                        offset += lines[j].length() + 1
                        j += 1
                    }
                }
                if offset < data.length() {
                    {
                        let (embs, err) = parse_go_embed(fset, file.pos(offset), trimmed)
                        if err == nil {
                            info.embeds = info.embeds.extend(embs)
                        }
                    }
                }
            }
        }
    }
    return nil
}
