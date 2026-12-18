// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/cover/cover.x
module main

import bytes
import cmd.internal.cov.covcmd
import cmp
import encoding.json
import flag
import fmt
import x.ast
import x.parser
import x.scanner
import x.token
import internal.coverage
import internal.coverage.encodemeta
import internal.coverage.slicewriter
import io
import log
import os
import path.filepath
import slices
import strconv
import strings
import cmd.internal.edit
import cmd.internal.objabi
import cmd.internal.telemetry.counter
import unicode
import unicode.utf8

const USAGE_MESSAGE = "" + "Usage of 'go tool cover':\nGiven a coverage profile produced by 'go test':\n\tgo test -coverprofile=c.out\n\nOpen a web browser displaying annotated source code:\n\tgo tool cover -html=c.out\n\nWrite out an HTML file instead of launching a web browser:\n\tgo tool cover -html=c.out -o coverage.html\n\nDisplay coverage percentages to stdout for each function:\n\tgo tool cover -func=c.out\n\nFinally, to generate modified source code with coverage annotations\nfor a package (what go test -cover does):\n\tgo tool cover -mode=set -var=CoverageVariableName \\\n\t\t-pkgcfg=<config> -outfilelist=<file> file1.go ... fileN.go\n\nwhere -pkgcfg points to a file containing the package path,\npackage name, module path, and related info from \"go build\",\nand -outfilelist points to a file containing the filenames\nof the instrumented output files (one per input file).\nSee https://pkg.go.dev/cmd/internal/cov/covcmd#CoverPkgConfig for\nmore on the package config.\n"

function usage() {
    fmt::fprint(os::stderr, USAGE_MESSAGE)
    fmt::fprintln(os::stderr, "\nFlags:")
    flag::print_defaults()
    fmt::fprintln(os::stderr, "\n  Only one of -html, -func, or -mode may be set.")
    os::exit(2)
}

let mode = flag::string_val("mode", "", "coverage mode: set, count, atomic")

let var_var = flag::string_val("var", "GoCover", "name of coverage variable to generate")

let output = flag::string_val("o", "", "file for output")

let outfilelist = flag::string_val("outfilelist", "", "file containing list of output files (one per line) if -pkgcfg is in use")

let html_out = flag::string_val("html", "", "generate HTML representation of coverage profile")

let func_out = flag::string_val("func", "", "output coverage profile information for each function")

let pkgcfg = flag::string_val("pkgcfg", "", "enable full-package instrumentation mode using params from specified config file")

let mutable pkgconfig: covcmd::CoverPkgConfig

let mutable outputfiles: [string]

let mutable profile: string

let mutable counter_stmt: (&File, string) -> string

let mutable covervarsoutfile: string

let mutable cmode: coverage::CounterMode

let mutable cgran: coverage::CounterGranularity

const ATOMIC_PACKAGE_PATH = "sync/atomic"

const ATOMIC_PACKAGE_NAME = "_cover_atomic_"

function main() {
    main_inner()
}

function main_inner() {
    counter::open()
    objabi::add_version_flag()
    flag::usage = usage
    objabi::flagparse(usage)
    counter::inc("cover/invocations")
    counter::count_flags("cover/flag:", *flag::command_line)
    if flag::n_flag() == 0 and flag::n_arg() == 0 {
        flag::usage()
    }
    let mutable err = parse_flags()
    if err != nil {
        fmt::fprintln(os::stderr, err)
        fmt::fprintln(os::stderr, "For usage information, run \"go tool cover -help\"")
        os::exit(2)
    }
    if *mode != "" {
        annotate(flag::args())
        return
    }
    if *html_out != "" {
        err = html_output(profile, *output)
    } else {
        err = func_output(profile, *output)
    }
    if err != nil {
        fmt::fprintf(os::stderr, "cover: %v\n", err)
        os::exit(2)
    }
}

// parse_flags sets the profile and counterStmt globals and performs validations.
function parse_flags() -> Error {
    profile = *html_out
    if *func_out != "" {
        if profile != "" {
            return fmt::errorf("too many options")
        }
        profile = *func_out
    }
    if (profile == "") == (*mode == "") {
        return fmt::errorf("too many options")
    }
    if *var_var != "" and not token::is_identifier(*var_var) {
        return fmt::errorf("-var: %q is not a valid identifier", *var_var)
    }
    if *mode != "" {
        when *mode is {
            "set" => {
                counter_stmt = set_counter_stmt
                cmode = coverage::CTR_MODE_SET
            }
            "count" => {
                counter_stmt = inc_counter_stmt
                cmode = coverage::CTR_MODE_COUNT
            }
            "atomic" => {
                counter_stmt = atomic_counter_stmt
                cmode = coverage::CTR_MODE_ATOMIC
            }
            "regonly" => {
                counter_stmt = nil
                cmode = coverage::CTR_MODE_REG_ONLY
            }
            "testmain" => {
                counter_stmt = nil
                cmode = coverage::CTR_MODE_TEST_MAIN
            }
            _ => {
                return fmt::errorf("unknown -mode %v", *mode)
            }
        }
        if flag::n_arg() == 0 {
            return fmt::errorf("missing source file(s)")
        } else {
            if *pkgcfg != "" {
                if *output != "" {
                    return fmt::errorf("please use '-outfilelist' flag instead of '-o'")
                }
                let mutable err: Error = nil
                {
                    (outputfiles, err) = read_out_file_list(*outfilelist)
                    if err != nil {
                        return err
                    }
                }
                covervarsoutfile = outputfiles[0]
                outputfiles = outputfiles[1..]
                let num_inputs = flag::args().length()
                let num_outputs = outputfiles.length()
                if num_outputs != num_inputs {
                    return fmt::errorf("number of output files (%d) not equal to number of input files (%d)", num_outputs, num_inputs)
                }
                {
                    let err = read_package_config(*pkgcfg)
                    if err != nil {
                        return err
                    }
                }
                return nil
            } else {
                if *outfilelist != "" {
                    return fmt::errorf("'-outfilelist' flag applicable only when -pkgcfg used")
                }
            }
            if flag::n_arg() == 1 {
                return nil
            }
        }
    } else if flag::n_arg() == 0 {
        return nil
    }
    return fmt::errorf("too many arguments")
}

function read_out_file_list(path: string) -> ([string], Error) {
    let (data, err) = os::read_file(path)
    if err != nil {
        return (nil, fmt::errorf("error reading -outfilelist file %q: %v", path, err))
    }
    return (strings::split(strings::trim_space(data as string), "\n"), nil)
}

function read_package_config(path: string) -> Error {
    let (data, err) = os::read_file(path)
    if err != nil {
        return fmt::errorf("error reading pkgconfig file %q: %v", path, err)
    }
    {
        let err = json::unmarshal(data, &pkgconfig)
        if err != nil {
            return fmt::errorf("error reading pkgconfig file %q: %v", path, err)
        }
    }
    when pkgconfig.granularity is {
        "perblock" => {
            cgran = coverage::CTR_GRANULARITY_PER_BLOCK
        }
        "perfunc" => {
            cgran = coverage::CTR_GRANULARITY_PER_FUNC
        }
        _ => {
            return fmt::errorf("%s: pkgconfig requires perblock/perfunc value", path)
        }
    }
    return nil
}

// Block represents the information about a basic block to be recorded in the analysis.
// Note: Our definition of basic block is based on control structures; we don't break
// apart && and ||. We could but it doesn't seem important enough to bother.
export struct Block {
    start_byte: token::Pos,
    end_byte: token::Pos,
    num_stmt: integer,
}

// Package holds package-specific state.
export struct Package {
    mdb: &encodemeta::CoverageMetaDataBuilder,
    counter_lengths: [integer],
}

// Function holds func-specific state.
export struct Func {
    units: [coverage::CoverableUnit],
    counter_var: string,
}

// File is a wrapper for the state of a file used in the parser.
// The basic parse tree walker is a method of this type.
export struct File {
    fset: &token::FileSet,
    name: string,
    ast_file: &ast::File,
    blocks: [Block],
    content: [byte],
    edit: &edit::Buffer,
    mdb: &encodemeta::CoverageMetaDataBuilder,
    fn: Func,
    pkg: &Package,
}

// Range represents a contiguous range of executable code within a basic block.
export struct Range {
    pos: token::Pos,
    end: token::Pos,
}

// File.code_ranges analyzes a block range and returns the sub-ranges that contain
// executable code, excluding comment-only and blank lines.
// If no executable code is found, it returns a single zero-width range at
// start, so that callers always get at least one range (required by pkgcfg
// mode, which needs a counter unit for every function body).
function (mutable f: &File).code_ranges(start: token::Pos, end: token::Pos) -> [Range] {
    let start_offset = f.offset(start)
    let end_offset = f.offset(end)
    let src = f.content[start_offset..<end_offset]
    let mutable orig_file = f.fset.file(start)
    let mutable scan_file = token::new_file_set().add_file("", -1, src.length())
    let mutable s = scanner::Scanner {}
    s.init(scan_file, src, nil, 0)
    let mutable ranges: [Range] = nil
    let mutable code_start: token::Pos = 0
    let mutable prev_end_line = 0
    loop {
        let (pos, tok, lit) = s.scan()
        if tok == token::EOF {
            break
        }
        if tok == token::LBRACE or tok == token::RBRACE {
            continue
        }
        if tok == token::SEMICOLON and lit == "\n" {
            continue
        }
        let start_line = scan_file.position_for(pos, false).line
        let mutable end_line = start_line
        if tok == token::STRING {
            end_line = scan_file.position_for(pos + (lit.length() as token::Pos), false).line
        }
        if prev_end_line == 0 {
            code_start = orig_file.pos(start_offset + scan_file.offset(pos))
        } else if start_line > prev_end_line + 1 {
            let code_end = orig_file.pos(start_offset + scan_file.offset(scan_file.line_start(prev_end_line + 1)))
            ranges = ranges.appending(Range { pos: code_start, end: code_end })
            code_start = orig_file.pos(start_offset + scan_file.offset(pos))
        }
        if end_line > prev_end_line {
            prev_end_line = end_line
        }
    }
    if prev_end_line > 0 {
        if prev_end_line < scan_file.line_count() {
            let code_end = orig_file.pos(start_offset + scan_file.offset(scan_file.line_start(prev_end_line + 1)))
            ranges = ranges.appending(Range { pos: code_start, end: code_end })
        } else {
            ranges = ranges.appending(Range { pos: code_start, end: end })
        }
    }
    if ranges.length() == 0 {
        return [Range { pos: start, end: start }]
    }
    return ranges
}

// inside_statement reports whether pos falls strictly inside
// (not at the start of) any statement in stmts.
function inside_statement(pos: token::Pos, stmts: [ast::Stmt]) -> boolean {
    let (i, _) = slices::binary_search_func(stmts, pos, function(s: ast::Stmt, p: token::Pos) -> integer {
        return cmp::compare(s.pos(), p)
    })
    return i > 0 and pos < stmts[i - 1].end()
}

// mergeRangesWithinStatements merges consecutive ranges when a later range's
// start position falls strictly inside a statement. This prevents counter
// insertion inside multi-line statements such as const (...) blocks.
struct RangeWithStatements {
    export range: Range,
    num_stmt: integer,
}

function merge_ranges_within_statements(ranges: [Range], stmts: [ast::Stmt]) -> [RangeWithStatements] {
    let mutable merged = ([RangeWithStatements])::with_capacity(ranges.length())
    for r in ranges {
        let (first, _) = slices::binary_search_func(stmts, r.pos, function(s: ast::Stmt, p: token::Pos) -> integer {
            return cmp::compare(s.pos(), p)
        })
        let (last, _) = slices::binary_search_func(stmts, r.end, function(s: ast::Stmt, p: token::Pos) -> integer {
            return cmp::compare(s.pos(), p)
        })
        let num_stmt = last - first
        if merged.length() > 0 and inside_statement(r.pos, stmts) {
            let mutable last = &merged[merged.length() - 1]
            last.range.end = r.end
            last.num_stmt += num_stmt
        } else {
            merged = merged.appending(RangeWithStatements { range: r, num_stmt: num_stmt })
        }
    }
    return merged
}

// File.find_text finds text in the original source, starting at pos.
// It correctly skips over comments and assumes it need not
// handle quoted strings.
// It returns a byte offset within f.src.
function (mutable f: &File).find_text(pos: token::Pos, text: string) -> integer {
    let b = text as [byte]
    let start = f.offset(pos)
    let mutable i = start
    let s = f.content
    while i < s.length() {
        if bytes::has_prefix(s[i..], b) {
            return i
        }
        if i + 2 <= s.length() and s[i] == '/' and s[i + 1] == '/' {
            while i < s.length() and s[i] != '\n' {
                i += 1
            }
            continue
        }
        if i + 2 <= s.length() and s[i] == '/' and s[i + 1] == '*' {
            {
                i += 2
                loop {
                    if i + 2 > s.length() {
                        return 0
                    }
                    if s[i] == '*' and s[i + 1] == '/' {
                        i += 2
                        break
                    }
                    i += 1
                }
            }
            continue
        }
        i += 1
    }
    return -1
}

// File.visit implements the ast.Visitor interface.
export function (mutable f: &File).visit(node: ast::Node) -> ast::Visitor {
    when node is type {
        &ast::BlockStmt as n => {
            if n.list.length() > 0 {
                when n.list[0] is type {
                    &ast::CaseClause => {
                        for n in n.list {
                            let mutable clause = assert_as<&ast::CaseClause>(n)
                            f.add_counters(clause.colon + 1, clause.colon + 1, clause.end(), clause.body, false)
                        }
                        return f
                    }
                    &ast::CommClause => {
                        for n in n.list {
                            let mutable clause = assert_as<&ast::CommClause>(n)
                            f.add_counters(clause.colon + 1, clause.colon + 1, clause.end(), clause.body, false)
                        }
                        return f
                    }
                }
            }
            f.add_counters(n.lbrace, n.lbrace + 1, n.rbrace + 1, n.list, true)
        }
        &ast::IfStmt as n => {
            if n.init != nil {
                ast::walk(f, n.init)
            }
            ast::walk(f, n.cond)
            ast::walk(f, n.body)
            if n.else == nil {
                return nil
            }
            let else_offset = f.find_text(n.body.end(), "else")
            if else_offset < 0 {
                panic("lost else")
            }
            f.edit.insert(else_offset + 4, "{")
            f.edit.insert(f.offset(n.else.end()), "}")
            let pos = f.fset.file(n.body.end()).pos(else_offset + 4)
            when n.else is type {
                &ast::IfStmt as stmt => {
                    let block = &ast::BlockStmt { lbrace: pos, list: [stmt], rbrace: stmt.end() }
                    n.else = block
                }
                &ast::BlockStmt as stmt => {
                    stmt.lbrace = pos
                }
                _ => {
                    panic("unexpected node type in if")
                }
            }
            ast::walk(f, n.else)
            return nil
        }
        &ast::SelectStmt as n => {
            if n.body == nil or n.body.list.length() == 0 {
                return nil
            }
        }
        &ast::SwitchStmt as n => {
            if n.body == nil or n.body.list.length() == 0 {
                if n.init != nil {
                    ast::walk(f, n.init)
                }
                if n.tag != nil {
                    ast::walk(f, n.tag)
                }
                return nil
            }
        }
        &ast::TypeSwitchStmt as n => {
            if n.body == nil or n.body.list.length() == 0 {
                if n.init != nil {
                    ast::walk(f, n.init)
                }
                ast::walk(f, n.assign)
                return nil
            }
        }
        &ast::FuncDecl as n => {
            if n.name.name == "_" or n.body == nil {
                return nil
            }
            let mutable fname = n.name.name
            if atomic_on_atomic() and (fname == "AddUint32" or fname == "StoreUint32") {
                return nil
            }
            {
                let r = n.recv
                if r != nil and r.list.length() == 1 {
                    let mutable t = r.list[0].type
                    let mutable star = ""
                    {
                        let (p, _) = try_as<&ast::StarExpr>(t)
                        if p != nil {
                            t = p.x
                            star = "*"
                        }
                    }
                    {
                        let (p, _) = try_as<&ast::Ident>(t)
                        if p != nil {
                            fname = star + p.name + "." + fname
                        }
                    }
                }
            }
            let mutable walk_body = true
            if *pkgcfg != "" {
                f.pre_func(n, fname)
                if pkgconfig.granularity == "perfunc" {
                    walk_body = false
                }
            }
            if walk_body {
                ast::walk(f, n.body)
            }
            if *pkgcfg != "" {
                let flit = false
                f.post_func(n, fname, flit, n.body)
            }
            return nil
        }
        &ast::FuncLit as n => {
            if f.fn.counter_var != "" {
                return f
            }
            let pos = n.pos()
            let p = f.fset.file(pos).position(pos)
            let fname = fmt::sprintf("func.L%d.C%d", p.line, p.column)
            if *pkgcfg != "" {
                f.pre_func(n, fname)
            }
            if pkgconfig.granularity != "perfunc" {
                ast::walk(f, n.body)
            }
            if *pkgcfg != "" {
                let flit = true
                f.post_func(n, fname, flit, n.body)
            }
            return nil
        }
    }
    return f
}

function mk_counter_var_name(idx: integer) -> string {
    return fmt::sprintf("%s_%d", *var_var, idx)
}

function mk_package_id_var() -> string {
    return *var_var + "P"
}

function mk_meta_var() -> string {
    return *var_var + "M"
}

function mk_package_id_expression() -> string {
    let ppath = pkgconfig.pkg_path
    {
        let hcid = coverage::hard_coded_pkg_id(ppath)
        if hcid != -1 {
            return fmt::sprintf("uint32(%d)", hcid as uint32)
        }
    }
    return mk_package_id_var()
}

function (mutable f: &File).pre_func(fn: ast::Node, fname: string) {
    f.fn.units = f.fn.units[..<0]
    let cv = mk_counter_var_name(f.pkg.counter_lengths.length())
    f.fn.counter_var = cv
}

function (mutable f: &File).post_func(fn: ast::Node, funcname: string, flit: boolean, mutable body: &ast::BlockStmt) {
    let mutable single_ctr = ""
    if pkgconfig.granularity == "perfunc" {
        single_ctr = "; " + f.new_counter(fn.pos(), fn.pos(), 1)
    }
    let nc = f.fn.units.length() + coverage::FIRST_CTR_OFFSET
    f.pkg.counter_lengths = f.pkg.counter_lengths.appending(nc)
    let fnpos = f.fset.position(fn.pos())
    let ppath = pkgconfig.pkg_path
    let mutable filename = ppath + "/" + filepath::base(fnpos.filename)
    if pkgconfig.local {
        filename = f.name
    }
    let fd = coverage::FuncDesc { funcname: funcname, srcfile: filename, units: f.fn.units, lit: flit }
    let func_id = f.mdb.add_func(fd)
    let mutable hook_write = function(cv: string, which: integer, val: string) -> string {
        return fmt::sprintf("%s[%d] = %s", cv, which, val)
    }
    if *mode == "atomic" {
        hook_write = function(cv: string, which: integer, val: string) -> string {
            return fmt::sprintf("%sStoreUint32(&%s[%d], %s)", atomic_package_prefix(), cv, which, val)
        }
    }
    let cv = f.fn.counter_var
    let reg_hook = hook_write(cv, 0, strconv::itoa(f.fn.units.length())) + " ; " + hook_write(cv, 1, mk_package_id_expression()) + " ; " + hook_write(cv, 2, strconv::itoa(func_id as integer)) + single_ctr
    let boff = f.offset(body.pos())
    let ipos = f.fset.file(body.pos()).pos(boff)
    let ip = f.offset(ipos)
    f.edit.replace(ip, ip + 1, (f.content[ipos - 1] as string) + reg_hook + " ; ")
    f.fn.counter_var = ""
}

function annotate(names: [string]) {
    let mutable p: &Package = nil
    if *pkgcfg != "" {
        let pp = pkgconfig.pkg_path
        let pn = pkgconfig.pkg_name
        let mp = pkgconfig.module_path
        let (mdb, err) = encodemeta::new_coverage_meta_data_builder(pp, pn, mp)
        if err != nil {
            log::fatalf("creating coverage meta-data builder: %v\n", err)
        }
        p = &Package { mdb: mdb }
    }
    for (k, name) in names {
        if strings::contains_any(name, "\r\n") {
            log::fatalf("cover: input path contains newline character: %q", name)
        }
        let mutable fd = os::stdout
        let mutable is_stdout = true
        if *pkgcfg != "" {
            let mutable err: Error = nil
            (fd, err) = os::create(outputfiles[k])
            if err != nil {
                log::fatalf("cover: %s", err)
            }
            is_stdout = false
        } else if *output != "" {
            let mutable err: Error = nil
            (fd, err) = os::create(*output)
            if err != nil {
                log::fatalf("cover: %s", err)
            }
            is_stdout = false
        }
        p.annotate_file(name, fd)
        if not is_stdout {
            {
                let err = fd.close()
                if err != nil {
                    log::fatalf("cover: %s", err)
                }
            }
        }
    }
    if *pkgcfg != "" {
        let (mutable fd, err) = os::create(covervarsoutfile)
        if err != nil {
            log::fatalf("cover: %s", err)
        }
        p.emit_meta_data(fd)
        {
            let err = fd.close()
            if err != nil {
                log::fatalf("cover: %s", err)
            }
        }
    }
}

function (p: &Package).annotate_file(name: string, fd: io::Writer) {
    let fset = token::new_file_set()
    let (content, mutable err) = os::read_file(name)
    if err != nil {
        log::fatalf("cover: %s: %s", name, err)
    }
    if strings::has_suffix(name, ".x") {
        p.annotate_x_file(name, content, fd)
        return
    }
    let (parsed_file, _re_0_1) = parser::parse_file(fset, name, content, parser::PARSE_COMMENTS | parser::SKIP_OBJECT_RESOLUTION)
    err = _re_0_1
    if err != nil {
        log::fatalf("cover: %s: %s", name, err)
    }
    let mutable file = &File { fset: fset, name: name, content: content, edit: edit::new_buffer(content), ast_file: parsed_file }
    if p != nil {
        file.mdb = p.mdb
        file.pkg = p
    }
    if *mode == "atomic" {
        if pkgconfig.pkg_path != "sync/atomic" {
            file.edit.insert(file.offset(file.ast_file.name.end()), fmt::sprintf("; import %s %q", ATOMIC_PACKAGE_NAME, ATOMIC_PACKAGE_PATH))
        }
    }
    if pkgconfig.pkg_name == "main" {
        file.edit.insert(file.offset(file.ast_file.name.end()), "; import _ \"runtime/coverage\"")
    }
    if counter_stmt != nil {
        ast::walk(file, file.ast_file)
    }
    let new_content = file.edit.bytes()
    if strings::contains_any(name, "\r\n") {
        panic(fmt::sprintf("annotateFile: name contains unexpected newline character: %q", name))
    }
    fmt::fprintf(fd, "//line %s:1:1\n", name)
    fd.write(new_content)
    file.add_variables(fd)
    if *mode == "atomic" {
        fmt::fprintf(fd, "\nvar _ = %sLoadUint32\n", atomic_package_prefix())
    }
}

// set_counter_stmt returns the expression: __count[23] = 1.
function set_counter_stmt(f: &File, counter: string) -> string {
    return fmt::sprintf("%s = 1", counter)
}

// inc_counter_stmt returns the expression: __count[23]++.
function inc_counter_stmt(f: &File, counter: string) -> string {
    return fmt::sprintf("%s++", counter)
}

// atomic_counter_stmt returns the expression: atomic.AddUint32(&__count[23], 1)
function atomic_counter_stmt(f: &File, counter: string) -> string {
    return fmt::sprintf("%sAddUint32(&%s, 1)", atomic_package_prefix(), counter)
}

// File.new_counter creates a new counter expression of the appropriate form.
function (mutable f: &File).new_counter(start: token::Pos, end: token::Pos, num_stmt: integer) -> string {
    let mutable stmt: string = ""
    if *pkgcfg != "" {
        let slot = f.fn.units.length() + coverage::FIRST_CTR_OFFSET
        if f.fn.counter_var == "" {
            panic("internal error: counter var unset")
        }
        stmt = counter_stmt(f, fmt::sprintf("%s[%d]", f.fn.counter_var, slot))
        let mutable stpos = f.position(start)
        let mutable enpos = f.position(end)
        (stpos, enpos) = dedup(stpos, enpos)
        let unit_val = coverage::CoverableUnit {
            st_line: stpos.line as uint32,
            st_col: stpos.column as uint32,
            en_line: enpos.line as uint32,
            en_col: enpos.column as uint32,
            nx_stmts: num_stmt as uint32,
        }
        f.fn.units = f.fn.units.appending(unit_val)
    } else {
        stmt = counter_stmt(f, fmt::sprintf("%s.Count[%d]", *var_var, f.blocks.length()))
        f.blocks = f.blocks.appending(Block { start_byte: start, end_byte: end, num_stmt: num_stmt })
    }
    return stmt
}

// File.add_counters takes a list of statements and adds counters to the beginning of
// each basic block at the top level of that list. For instance, given
// S1
// if cond {
// S2
// }
// S3
// counters will be added before S1 and before S3. The block containing S2
// will be visited in a separate call.
// TODO: Nested simple blocks get unnecessary (but correct) counters
function (mutable f: &File).add_counters(mutable pos: token::Pos, mutable insert_pos: token::Pos, block_end: token::Pos, mutable list: [ast::Stmt], mutable extend_to_closing_brace: boolean) {
    if list.length() == 0 {
        let r = f.code_ranges(insert_pos, block_end)[0]
        f.edit.insert(f.offset(r.pos), f.new_counter(r.pos, r.end, 0) + ";")
        return
    }
    list = (nil as [ast::Stmt]).extend(list)
    loop {
        let mutable last: integer = 0
        let mutable end = block_end
        {
            last = 0
            while last < list.length() {
                let stmt = list[last]
                end = f.statement_boundary(stmt)
                if f.ends_basic_source_block(stmt) {
                    {
                        let (mutable label, is_label) = try_as<&ast::LabeledStmt>(stmt)
                        if is_label and not f.is_control(label.stmt) {
                            let mutable new_label = *label
                            new_label.stmt = &ast::EmptyStmt { semicolon: label.stmt.pos(), implicit: true }
                            end = label.pos()
                            list[last] = &new_label
                            list = list.appending(nil)
                            list[last + 1..].copy_from(list[last..])
                            list[last + 1] = label.stmt
                        }
                    }
                    last += 1
                    extend_to_closing_brace = false
                    break
                }
                last += 1
            }
        }
        if extend_to_closing_brace {
            end = block_end
        }
        if pos != end {
            for (i, r) in merge_ranges_within_statements(f.code_ranges(pos, end), list[..<last]) {
                let mutable insert_offset = f.offset(r.range.pos)
                if i == 0 {
                    insert_offset = f.offset(insert_pos)
                }
                f.edit.insert(insert_offset, f.new_counter(r.range.pos, r.range.end, r.num_stmt) + ";")
            }
        }
        list = list[last..]
        if list.length() == 0 {
            break
        }
        pos = list[0].pos()
        insert_pos = pos
    }
}

// has_func_literal reports the existence and position of the first func literal
// in the node, if any. If a func literal appears, it usually marks the termination
// of a basic block because the function body is itself a block.
// Therefore we draw a line at the start of the body of the first function literal we find.
// TODO: what if there's more than one? Probably doesn't matter much.
function has_func_literal(n: ast::Node) -> (boolean, token::Pos) {
    if n == nil {
        return (false, 0)
    }
    let mutable literal: FuncLitFinder = 0
    ast::walk(&literal, n)
    return (literal.found(), literal as token::Pos)
}

// File.statement_boundary finds the location in s that terminates the current basic
// block in the source.
function (mutable f: &File).statement_boundary(s: ast::Stmt) -> token::Pos {
    when s is type {
        &ast::BlockStmt as s => {
            return s.lbrace
        }
        &ast::IfStmt as s => {
            let (mutable found, mutable pos) = has_func_literal(s.init)
            if found {
                return pos
            }
            (found, pos) = has_func_literal(s.cond)
            if found {
                return pos
            }
            return s.body.lbrace
        }
        &ast::ForStmt as s => {
            let (mutable found, mutable pos) = has_func_literal(s.init)
            if found {
                return pos
            }
            (found, pos) = has_func_literal(s.cond)
            if found {
                return pos
            }
            (found, pos) = has_func_literal(s.post)
            if found {
                return pos
            }
            return s.body.lbrace
        }
        &ast::LabeledStmt as s => {
            return f.statement_boundary(s.stmt)
        }
        &ast::RangeStmt as s => {
            let (found, pos) = has_func_literal(s.x)
            if found {
                return pos
            }
            return s.body.lbrace
        }
        &ast::SwitchStmt as s => {
            let (mutable found, mutable pos) = has_func_literal(s.init)
            if found {
                return pos
            }
            (found, pos) = has_func_literal(s.tag)
            if found {
                return pos
            }
            return s.body.lbrace
        }
        &ast::SelectStmt as s => {
            return s.body.lbrace
        }
        &ast::TypeSwitchStmt as s => {
            let (found, pos) = has_func_literal(s.init)
            if found {
                return pos
            }
            return s.body.lbrace
        }
    }
    let (found, pos) = has_func_literal(s)
    if found {
        return pos
    }
    return s.end()
}

// File.ends_basic_source_block reports whether s changes the flow of control: break, if, etc.,
// or if it's just problematic, for instance contains a function literal, which will complicate
// accounting due to the block-within-an expression.
function (f: &File).ends_basic_source_block(s: ast::Stmt) -> boolean {
    when s is type {
        &ast::BlockStmt => {
            return true
        }
        &ast::BranchStmt => {
            return true
        }
        &ast::ForStmt => {
            return true
        }
        &ast::IfStmt => {
            return true
        }
        &ast::LabeledStmt => {
            return true
        }
        &ast::RangeStmt => {
            return true
        }
        &ast::SwitchStmt => {
            return true
        }
        &ast::SelectStmt => {
            return true
        }
        &ast::TypeSwitchStmt => {
            return true
        }
        &ast::ExprStmt as s => {
            {
                let (call, ok) = try_as<&ast::CallExpr>(s.x)
                if ok {
                    {
                        let (ident, ok) = try_as<&ast::Ident>(call.fun)
                        if ok and ident.name == "panic" and call.args.length() == 1 {
                            return true
                        }
                    }
                }
            }
        }
    }
    let (found, _) = has_func_literal(s)
    return found
}

// File.is_control reports whether s is a control statement that, if labeled, cannot be
// separated from its label.
function (f: &File).is_control(s: ast::Stmt) -> boolean {
    when s is type {
        &ast::ForStmt, &ast::RangeStmt, &ast::SwitchStmt, &ast::SelectStmt, &ast::TypeSwitchStmt => {
            return true
        }
    }
    return false
}

// FuncLitFinder implements the ast.Visitor pattern to find the location of any
// function literal in a subtree.
newtype FuncLitFinder = token::Pos

export function (mutable f: &FuncLitFinder).visit(node: ast::Node) -> ast::Visitor {
    if f.found() {
        return nil
    }
    when node is type {
        &ast::FuncLit as n => {
            *f = n.body.lbrace as FuncLitFinder
            return nil
        }
    }
    return f
}

function (f: &FuncLitFinder).found() -> boolean {
    return (*f) as token::Pos != token::NO_POS
}

struct Block1 {
    export block: Block,
    index: integer,
}

// File.position returns the Position for pos, ignoring //line directives.
function (mutable f: &File).position(pos: token::Pos) -> token::Position {
    return f.fset.position_for(pos, false)
}

// File.offset translates a token position into a 0-indexed byte offset.
function (mutable f: &File).offset(pos: token::Pos) -> integer {
    return f.position(pos).offset
}

// File.add_variables adds to the end of the file the declarations to set up the counter and position variables.
function (mutable f: &File).add_variables(w: io::Writer) {
    if *pkgcfg != "" {
        return
    }
    let mutable t = ([Block1])::with_length(f.blocks.length())
    for i in 0..<f.blocks.length() {
        t[i].block = f.blocks[i]
        t[i].index = i
    }
    slices::sort_func(t, function(a: Block1, b: Block1) -> integer {
        return cmp::compare(a.block.start_byte, b.block.start_byte)
    })
    {
        let mutable i = 1
        while i < t.length() {
            if t[i - 1].block.end_byte > t[i].block.start_byte {
                fmt::fprintf(os::stderr, "cover: internal error: block %d overlaps block %d\n", t[i - 1].index, t[i].index)
                fmt::fprintf(os::stderr, "\t%s:#%d,#%d %s:#%d,#%d\n", f.name, f.offset(t[i - 1].block.start_byte), f.offset(t[i - 1].block.end_byte), f.name, f.offset(t[i].block.start_byte), f.offset(t[i].block.end_byte))
            }
            i += 1
        }
    }
    fmt::fprintf(w, "\nvar %s = struct {\n", *var_var)
    fmt::fprintf(w, "\tCount     [%d]uint32\n", f.blocks.length())
    fmt::fprintf(w, "\tPos       [3 * %d]uint32\n", f.blocks.length())
    fmt::fprintf(w, "\tNumStmt   [%d]uint16\n", f.blocks.length())
    fmt::fprintf(w, "} {\n")
    fmt::fprintf(w, "\tPos: [3 * %d]uint32{\n", f.blocks.length())
    for (i, block) in f.blocks {
        let mutable start = f.position(block.start_byte)
        let mutable end = f.position(block.end_byte)
        (start, end) = dedup(start, end)
        fmt::fprintf(w, "\t\t%d, %d, %#x, // [%d]\n", start.line, end.line, ((end.column & 0xFFFF) << 16) | (start.column & 0xFFFF), i)
    }
    fmt::fprintf(w, "\t},\n")
    fmt::fprintf(w, "\tNumStmt: [%d]uint16{\n", f.blocks.length())
    for (i, block) in f.blocks {
        let mutable n = block.num_stmt
        if n > (1 << 16) - 1 {
            n = (1 << 16) - 1
        }
        fmt::fprintf(w, "\t\t%d, // %d\n", n, i)
    }
    fmt::fprintf(w, "\t},\n")
    fmt::fprintf(w, "}\n")
}

// Pos2 is a pair of token.Position values, used as a map key type.
struct Pos2 {
    p1: token::Position,
    p2: token::Position,
}

// seen_pos2 tracks whether we have seen a token.Position pair.
let mutable seen_pos2 = ({Pos2: boolean})::new()

// dedup takes a token.Position pair and returns a pair that does not
// duplicate any existing pair. The returned pair will have the Offset
// fields cleared.
function dedup(p1: token::Position, p2: token::Position) -> (token::Position, token::Position) {
    let mutable key = Pos2 { p1: p1, p2: p2 }
    key.p1.offset = 0
    key.p2.offset = 0
    while seen_pos2[key] {
        key.p2.column += 1
    }
    seen_pos2[key] = true
    return (key.p1, key.p2)
}

function (mutable p: &Package).emit_meta_data(w: io::Writer) {
    if *pkgcfg == "" {
        return
    }
    if pkgconfig.emit_meta_file != "" {
        p.emit_meta_file(pkgconfig.emit_meta_file)
    }
    if counter_stmt == nil and p.counter_lengths.length() != 0 {
        panic("internal error: seen functions with regonly/testmain")
    }
    fmt::fprintf(w, "\npackage %s\n\n", pkgconfig.pkg_name)
    fmt::fprintf(w, "\nvar %sP uint32\n", *var_var)
    for k in 0..<p.counter_lengths.length() {
        let cvn = mk_counter_var_name(k)
        fmt::fprintf(w, "var %s [%d]uint32\n", cvn, p.counter_lengths[k])
    }
    let mutable sws = slicewriter::WriteSeeker {}
    let (digest, mutable err) = p.mdb.emit(&sws)
    if err != nil {
        log::fatalf("encoding meta-data: %v", err)
    }
    p.mdb = nil
    fmt::fprintf(w, "var %s = [...]byte{\n", mk_meta_var())
    let payload = sws.bytes_written()
    for (k, b) in payload {
        fmt::fprintf(w, " 0x%x,", b)
        if k != 0 and k % 8 == 0 {
            fmt::fprintf(w, "\n")
        }
    }
    fmt::fprintf(w, "}\n")
    let fixcfg = covcmd::CoverFixupConfig {
        strategy: "normal",
        meta_var: mk_meta_var(),
        meta_len: payload.length(),
        meta_hash: fmt::sprintf("%x", digest),
        pkg_id_var: mk_package_id_var(),
        counter_prefix: *var_var,
        counter_granularity: pkgconfig.granularity,
        counter_mode: *mode,
    }
    let (fixdata, _re_1_1) = json::marshal(fixcfg)
    err = _re_1_1
    if err != nil {
        log::fatalf("marshal fixupcfg: %v", err)
    }
    {
        let err = os::write_file(pkgconfig.out_config, fixdata, 0o666)
        if err != nil {
            log::fatalf("error writing %s: %v", pkgconfig.out_config, err)
        }
    }
}

// atomic_on_atomic returns true if we're instrumenting
// the sync/atomic package AND using atomic mode.
function atomic_on_atomic() -> boolean {
    return *mode == "atomic" and pkgconfig.pkg_path == "sync/atomic"
}

// atomic_package_prefix returns the import path prefix used to refer to
// our special import of sync/atomic; this is either set to the
// constant atomicPackageName plus a dot or the empty string if we're
// instrumenting the sync/atomic package itself.
function atomic_package_prefix() -> string {
    if atomic_on_atomic() {
        return ""
    }
    return ATOMIC_PACKAGE_NAME + "."
}

function (mutable p: &Package).emit_meta_file(outpath: string) {
    let (mutable of, mutable err) = os::open_file(outpath, os::O_WRONLY | os::O_CREATE | os::O_TRUNC, 0o666)
    if err != nil {
        log::fatalf("opening covmeta %s: %v", outpath, err)
    }
    if p.counter_lengths.length() == 0 {
        {
            err = of.close()
            if err != nil {
                log::fatalf("closing meta-data file: %v", err)
            }
        }
        return
    }
    let mutable sws = slicewriter::WriteSeeker {}
    let (digest, _re_2_1) = p.mdb.emit(&sws)
    err = _re_2_1
    if err != nil {
        log::fatalf("encoding meta-data: %v", err)
    }
    let payload = sws.bytes_written()
    let blobs: [[byte]] = [payload]
    let mutable mfw = encodemeta::new_coverage_meta_file_writer(outpath, of)
    err = mfw.write(digest, blobs, cmode, cgran)
    if err != nil {
        log::fatalf("writing meta-data file: %v", err)
    }
    {
        err = of.close()
        if err != nil {
            log::fatalf("closing meta-data file: %v", err)
        }
    }
}

// Copyright 2026 The X Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.


newtype XTokKind = integer

const XTOK_EOF: XTokKind = 0
const XTOK_IDENT: XTokKind = 1
const XTOK_STRING: XTokKind = 2
const XTOK_CHAR: XTokKind = 3
const XTOK_NUMBER: XTokKind = 4
const XTOK_SEMI: XTokKind = 5
const XTOK_LBRACE: XTokKind = 6
const XTOK_RBRACE: XTokKind = 7
const XTOK_LPAREN: XTokKind = 8
const XTOK_RPAREN: XTokKind = 9
const XTOK_DOT: XTokKind = 10
const XTOK_COLON_COLON: XTokKind = 11
const XTOK_ARROW: XTokKind = 12
const XTOK_OTHER: XTokKind = 13

struct XTok {
    kind: XTokKind,
    lit: string,
    start: integer,
    end: integer,
    line: integer,
    col: integer,
}

struct XLineIndex {
    line_starts: [integer],
}

function newx_line_index(mutable src: [byte]) -> &XLineIndex {
    let mutable starts = ([integer]) { 0 }
    for (i, b) in src {
        if b == '\n' {
            starts = starts.appending(i + 1)
        }
    }
    return &XLineIndex { line_starts: starts }
}

function (mutable li: &XLineIndex).pos(mutable off: integer) -> (integer, integer) {
    let (mutable lo, mutable hi) = (0, li.line_starts.length() - 1)
    while lo <= hi {
        let mutable mid = (lo + hi) / 2
        if li.line_starts[mid] <= off {
            lo = mid + 1
        } else {
            hi = mid - 1
        }
    }
    let mutable idx = lo - 1
    if idx < 0 {
        idx = 0
    }
    return (idx + 1, (off - li.line_starts[idx]) + 1)
}

function scanx_tokens(mutable src: [byte]) -> ([XTok], &XLineIndex) {
    let mutable li = newx_line_index(src)
    let mutable toks: [XTok] = nil
    let mutable n = src.length()
    let mutable i = 0
    let mutable add = function(mutable kind: XTokKind, mutable start: integer, mutable end: integer, mutable lit: string) {
        let (mutable l, mutable c) = li.pos(start)
        toks = toks.appending(XTok { kind: kind, lit: lit, start: start, end: end, line: l, col: c })
    }
    while i < n {
        let mutable b = src[i]
        if (((b == ' ') or (b == '\t')) or (b == '\r')) or (b == '\n') {
            i += 1
            continue
        }
        if ((b == '/') and ((i + 1) < n)) and (src[i + 1] == '/') {
            i += 2
            while (i < n) and (src[i] != '\n') {
                i += 1
            }
            continue
        }
        if ((b == '/') and ((i + 1) < n)) and (src[i + 1] == '*') {
            i += 2
            while ((i + 1) < n) and not ((src[i] == '*') and (src[i + 1] == '/')) {
                i += 1
            }
            if (i + 1) < n {
                i += 2
            } else {
                i = n
            }
            continue
        }
        if b == '"' {
            let mutable start_1 = i
            i += 1
            while i < n {
                if (src[i] == '\\') and ((i + 1) < n) {
                    i += 2
                    continue
                }
                if src[i] == '"' {
                    i += 1
                    break
                }
                i += 1
            }
            add(XTOK_STRING, start_1, i, (src[start_1..<i] as string))
            continue
        }
        if b == '`' {
            let mutable start_2 = i
            i += 1
            while (i < n) and (src[i] != '`') {
                i += 1
            }
            if i < n {
                i += 1
            }
            add(XTOK_STRING, start_2, i, (src[start_2..<i] as string))
            continue
        }
        if b == '\'' {
            let (mutable r2, mutable w2) = utf8::decode_rune(src[i + 1..])
            if ((i + 1) < n) and ((r2 == '_') or unicode::is_letter(r2)) {
                let mutable j = (i + 1) + w2
                while j < n {
                    let (mutable rj, mutable wj) = utf8::decode_rune(src[j..])
                    if ((rj == '_') or unicode::is_letter(rj)) or unicode::is_digit(rj) {
                        j += wj
                    } else {
                        break
                    }
                }
                if (j >= n) or (src[j] != '\'') {
                    add(XTOK_OTHER, i, i + 1, "'")
                    i += 1
                    continue
                }
            }
            let mutable start_3 = i
            i += 1
            while i < n {
                if (src[i] == '\\') and ((i + 1) < n) {
                    i += 2
                    continue
                }
                if src[i] == '\'' {
                    i += 1
                    break
                }
                i += 1
            }
            add(XTOK_CHAR, start_3, i, (src[start_3..<i] as string))
            continue
        }
        if b == ';' {
            add(XTOK_SEMI, i, i + 1, ";")
            i += 1
            continue
        }
        if b == '{' {
            add(XTOK_LBRACE, i, i + 1, "{")
            i += 1
            continue
        }
        if b == '}' {
            add(XTOK_RBRACE, i, i + 1, "}")
            i += 1
            continue
        }
        if b == '(' {
            add(XTOK_LPAREN, i, i + 1, "(")
            i += 1
            continue
        }
        if b == ')' {
            add(XTOK_RPAREN, i, i + 1, ")")
            i += 1
            continue
        }
        if b == '.' {
            add(XTOK_DOT, i, i + 1, ".")
            i += 1
            continue
        }
        if ((b == ':') and ((i + 1) < n)) and (src[i + 1] == ':') {
            add(XTOK_COLON_COLON, i, i + 2, "::")
            i += 2
            continue
        }
        if ((b == '-') and ((i + 1) < n)) and (src[i + 1] == '>') {
            add(XTOK_ARROW, i, i + 2, "->")
            i += 2
            continue
        }
        let (mutable r, mutable w) = utf8::decode_rune(src[i..])
        if (r == '_') or unicode::is_letter(r) {
            let mutable start_4 = i
            i += w
            while i < n {
                let (mutable r2_1, mutable w2_1) = utf8::decode_rune(src[i..])
                if ((r2_1 == '_') or unicode::is_letter(r2_1)) or unicode::is_digit(r2_1) {
                    i += w2_1
                } else {
                    break
                }
            }
            add(XTOK_IDENT, start_4, i, (src[start_4..<i] as string))
            continue
        }
        if (r >= '0') and (r <= '9') {
            let mutable start_5 = i
            i += 1
            while (i < n) and (((((src[i] == '_') or ((src[i] >= '0') and (src[i] <= '9'))) or ((src[i] >= 'a') and (src[i] <= 'z'))) or ((src[i] >= 'A') and (src[i] <= 'Z'))) or (src[i] == '.')) {
                i += 1
            }
            add(XTOK_NUMBER, start_5, i, (src[start_5..<i] as string))
            continue
        }
        add(XTOK_OTHER, i, i + w, (src[i..<i + w] as string))
        i += w
    }
    return (toks, li)
}

function find_x_funcs(mutable name: string) -> ([&FuncExtent], string) {
    let (mutable content, mutable err) = os::read_file(name)
    if err != nil {
        return (nil, fmt::sprintf("%v", err))
    }
    let (mutable toks, _) = scanx_tokens((content as [byte]))
    let mutable funcs: [&FuncExtent] = nil
    let mutable brace_depth = 0
    {
        let mutable i = 0
        while i < toks.length() {
            let mutable t = toks[i]
            if t.kind == XTOK_LBRACE {
                brace_depth += 1
                i += 1
                continue
            }
            if t.kind == XTOK_RBRACE {
                if brace_depth > 0 {
                    brace_depth -= 1
                }
                i += 1
                continue
            }
            if brace_depth != 0 {
                i += 1
                continue
            }
            if (t.kind != XTOK_IDENT) or (t.lit != "function") {
                i += 1
                continue
            }
            if ((i > 0) and (toks[i - 1].kind == XTOK_IDENT)) and (toks[i - 1].lit == "extern") {
                i += 1
                continue
            }
            if ((i > 0) and not ((toks[i - 1].kind == XTOK_IDENT) and (toks[i - 1].lit == "export"))) and (i > 1) {
                if ((toks[i - 1].kind == XTOK_OTHER) or (toks[i - 1].kind == XTOK_LPAREN)) or (toks[i - 1].kind == XTOK_COLON_COLON) {
                    i += 1
                    continue
                }
            }
            let mutable j = i + 1
            if j >= toks.length() {
                i += 1
                continue
            }
            let mutable fname = "func"
            if toks[j].kind == XTOK_LPAREN {
                let mutable pdepth = 1
                j += 1
                while (j < toks.length()) and (pdepth > 0) {
                    if toks[j].kind == XTOK_LPAREN {
                        pdepth += 1
                    } else if toks[j].kind == XTOK_RPAREN {
                        pdepth -= 1
                    }
                    j += 1
                }
                if (((j + 1) < toks.length()) and (toks[j].kind == XTOK_DOT)) and (toks[j + 1].kind == XTOK_IDENT) {
                    fname = toks[j + 1].lit
                    j += 2
                }
            } else if toks[j].kind == XTOK_IDENT {
                fname = toks[j].lit
                j += 1
            }
            let mutable pdepth_1 = 0
            let mutable bdepth = 0
            let mutable gdepth = 0
            let mutable body_lbrace_idx = -1
            while j < toks.length() {
                if (toks[j].kind == XTOK_OTHER) and (toks[j].lit == "<") {
                    gdepth += 1
                    j += 1
                    continue
                } else if (toks[j].kind == XTOK_OTHER) and (toks[j].lit == ">") {
                    if gdepth > 0 {
                        gdepth -= 1
                    }
                    j += 1
                    continue
                }
                if toks[j].kind == XTOK_LPAREN {
                    pdepth_1 += 1
                } else if toks[j].kind == XTOK_RPAREN {
                    if pdepth_1 > 0 {
                        pdepth_1 -= 1
                    }
                } else if (toks[j].kind == XTOK_OTHER) and (toks[j].lit == "[") {
                    bdepth += 1
                } else if (toks[j].kind == XTOK_OTHER) and (toks[j].lit == "]") {
                    if bdepth > 0 {
                        bdepth -= 1
                    }
                } else if (((pdepth_1 == 0) and (bdepth == 0)) and (gdepth == 0)) and (toks[j].kind == XTOK_LBRACE) {
                    let mutable is_type_brace = false
                    if j > 0 {
                        let mutable prev = toks[j - 1]
                        if ((prev.kind == XTOK_IDENT) and ((prev.lit == "struct") or (prev.lit == "interface"))) or (prev.kind == XTOK_ARROW) {
                            is_type_brace = true
                        }
                    }
                    if is_type_brace {
                        let mutable bd = 1
                        j += 1
                        while (j < toks.length()) and (bd > 0) {
                            if toks[j].kind == XTOK_LBRACE {
                                bd += 1
                            } else if toks[j].kind == XTOK_RBRACE {
                                bd -= 1
                            }
                            j += 1
                        }
                        continue
                    }
                    body_lbrace_idx = j
                    break
                }
                j += 1
            }
            if body_lbrace_idx < 0 {
                i += 1
                continue
            }
            let mutable bd_1 = 1
            let mutable k = body_lbrace_idx + 1
            while (k < toks.length()) and (bd_1 > 0) {
                if toks[k].kind == XTOK_LBRACE {
                    bd_1 += 1
                } else if toks[k].kind == XTOK_RBRACE {
                    bd_1 -= 1
                    if bd_1 == 0 {
                        break
                    }
                }
                k += 1
            }
            if (k >= toks.length()) or (toks[k].kind != XTOK_RBRACE) {
                break
            }
            i = k
            let mutable lbrace = toks[body_lbrace_idx]
            let mutable rbrace = toks[k]
            funcs = funcs.appending(&FuncExtent { name: fname, start_line: lbrace.line, start_col: lbrace.col, end_line: rbrace.line, end_col: rbrace.col })
            i += 1
        }
    }
    return (funcs, "")
}

function x_counter_stmt_text(mutable counter: string) -> string {
    when *mode is {
        "set" => {
            return fmt::sprintf("%s = 1", counter)
        }
        "count" => {
            return fmt::sprintf("%s += 1", counter)
        }
        "atomic" => {
            let mutable prefix = ""
            if not atomic_on_atomic() {
                prefix = ATOMIC_PACKAGE_NAME + "::"
            }
            return fmt::sprintf("%sadd_uint32(&%s, 1)", prefix, counter)
        }
        _ => {
            return fmt::sprintf("%s = 1", counter)
        }
    }
}

function x_hook_write_text(mutable cv: string, mutable which: integer, mutable val: string) -> string {
    if *mode == "atomic" {
        let mutable prefix = ""
        if not atomic_on_atomic() {
            prefix = ATOMIC_PACKAGE_NAME + "::"
        }
        return fmt::sprintf("%sstore_uint32(&%s[%d], %s)", prefix, cv, which, val)
    }
    return fmt::sprintf("%s[%d] = %s", cv, which, val)
}

function (mutable p: &Package).annotate_x_file(mutable name: string, mutable content: [byte], mutable fd: io::Writer) {
    let (mutable toks, _) = scanx_tokens(content)
    let mutable ed = edit::new_buffer(content)
    let mutable module_end_off = -1
    {
        let mutable i = 0
        while i < toks.length() {
            if (toks[i].kind == XTOK_IDENT) and (toks[i].lit == "module") {
                let mutable j = i + 1
                while j < toks.length() {
                    if toks[j].kind == XTOK_IDENT {
                        module_end_off = toks[j].end
                        if ((j + 1) < toks.length()) and (toks[j + 1].kind == XTOK_DOT) {
                            j += 2
                            continue
                        }
                    }
                    break
                }
                break
            }
            i += 1
        }
    }
    if module_end_off >= 0 {
        let mutable extra_imports: bytes::Buffer = bytes::Buffer {}
        if (*mode == "atomic") and (pkgconfig.pkg_path != "sync/atomic") {
            fmt::fprintf(&extra_imports, "\nimport sync.atomic as %s", ATOMIC_PACKAGE_NAME)
        }
        if pkgconfig.pkg_name == "main" {
            extra_imports.write_string("\nimport runtime.coverage as _")
        }
        if extra_imports.len() > 0 {
            ed.insert(module_end_off, extra_imports.string())
        }
    }
    struct XBlock {
        st_line: integer,
        st_col: integer,
        en_line: integer,
        en_col: integer,
    }
    let mutable standalone_blocks: [XBlock] = nil
    let mutable brace_depth = 0
    {
        let mutable i_1 = 0
        while i_1 < toks.length() {
            let mutable t = toks[i_1]
            if t.kind == XTOK_LBRACE {
                brace_depth += 1
                i_1 += 1
                continue
            }
            if t.kind == XTOK_RBRACE {
                if brace_depth > 0 {
                    brace_depth -= 1
                }
                i_1 += 1
                continue
            }
            if brace_depth != 0 {
                i_1 += 1
                continue
            }
            if (t.kind != XTOK_IDENT) or (t.lit != "function") {
                i_1 += 1
                continue
            }
            if ((i_1 > 0) and (toks[i_1 - 1].kind == XTOK_IDENT)) and (toks[i_1 - 1].lit == "extern") {
                i_1 += 1
                continue
            }
            if ((i_1 > 0) and not ((toks[i_1 - 1].kind == XTOK_IDENT) and (toks[i_1 - 1].lit == "export"))) and (i_1 > 1) {
                if ((toks[i_1 - 1].kind == XTOK_OTHER) or (toks[i_1 - 1].kind == XTOK_LPAREN)) or (toks[i_1 - 1].kind == XTOK_COLON_COLON) {
                    i_1 += 1
                    continue
                }
            }
            let mutable j_1 = i_1 + 1
            if j_1 >= toks.length() {
                i_1 += 1
                continue
            }
            let mutable fname = "func"
            if toks[j_1].kind == XTOK_LPAREN {
                let mutable pdepth = 1
                j_1 += 1
                while (j_1 < toks.length()) and (pdepth > 0) {
                    if toks[j_1].kind == XTOK_LPAREN {
                        pdepth += 1
                    } else if toks[j_1].kind == XTOK_RPAREN {
                        pdepth -= 1
                    }
                    j_1 += 1
                }
                if (((j_1 + 1) < toks.length()) and (toks[j_1].kind == XTOK_DOT)) and (toks[j_1 + 1].kind == XTOK_IDENT) {
                    fname = toks[j_1 + 1].lit
                    j_1 += 2
                }
            } else if toks[j_1].kind == XTOK_IDENT {
                fname = toks[j_1].lit
                j_1 += 1
            }
            let mutable pdepth_1 = 0
            let mutable bdepth = 0
            let mutable gdepth = 0
            let mutable body_lbrace_idx = -1
            while j_1 < toks.length() {
                if (toks[j_1].kind == XTOK_OTHER) and (toks[j_1].lit == "<") {
                    gdepth += 1
                    j_1 += 1
                    continue
                } else if (toks[j_1].kind == XTOK_OTHER) and (toks[j_1].lit == ">") {
                    if gdepth > 0 {
                        gdepth -= 1
                    }
                    j_1 += 1
                    continue
                }
                if toks[j_1].kind == XTOK_LPAREN {
                    pdepth_1 += 1
                } else if toks[j_1].kind == XTOK_RPAREN {
                    if pdepth_1 > 0 {
                        pdepth_1 -= 1
                    }
                } else if (toks[j_1].kind == XTOK_OTHER) and (toks[j_1].lit == "[") {
                    bdepth += 1
                } else if (toks[j_1].kind == XTOK_OTHER) and (toks[j_1].lit == "]") {
                    if bdepth > 0 {
                        bdepth -= 1
                    }
                } else if (((pdepth_1 == 0) and (bdepth == 0)) and (gdepth == 0)) and (toks[j_1].kind == XTOK_LBRACE) {
                    let mutable is_type_brace = false
                    if j_1 > 0 {
                        let mutable prev = toks[j_1 - 1]
                        if ((prev.kind == XTOK_IDENT) and ((prev.lit == "struct") or (prev.lit == "interface"))) or (prev.kind == XTOK_ARROW) {
                            is_type_brace = true
                        }
                    }
                    if is_type_brace {
                        let mutable bd = 1
                        j_1 += 1
                        while (j_1 < toks.length()) and (bd > 0) {
                            if toks[j_1].kind == XTOK_LBRACE {
                                bd += 1
                            } else if toks[j_1].kind == XTOK_RBRACE {
                                bd -= 1
                            }
                            j_1 += 1
                        }
                        continue
                    }
                    body_lbrace_idx = j_1
                    break
                }
                j_1 += 1
            }
            if body_lbrace_idx < 0 {
                i_1 += 1
                continue
            }
            let mutable bd_1 = 1
            let mutable k = body_lbrace_idx + 1
            while (k < toks.length()) and (bd_1 > 0) {
                if toks[k].kind == XTOK_LBRACE {
                    bd_1 += 1
                } else if toks[k].kind == XTOK_RBRACE {
                    bd_1 -= 1
                    if bd_1 == 0 {
                        break
                    }
                }
                k += 1
            }
            if (k >= toks.length()) or (toks[k].kind != XTOK_RBRACE) {
                break
            }
            let mutable body_rbrace_idx = k
            i_1 = body_rbrace_idx
            if counter_stmt != nil {
                let mutable fn_tok = t
                let mutable lbrace = toks[body_lbrace_idx]
                let mutable rbrace = toks[body_rbrace_idx]
                let mutable st_pos = token::Position { line: lbrace.line, column: lbrace.col }
                let mutable en_pos = token::Position { line: rbrace.line, column: rbrace.col }
                (st_pos, en_pos) = dedup(st_pos, en_pos)
                struct XInnerBlock {
                    lbrace_idx: integer,
                    rbrace_idx: integer,
                    st_pos: token::Position,
                    en_pos: token::Position,
                }
                let mutable inner_blocks: [XInnerBlock] = nil
                let mutable bi = body_lbrace_idx + 1
                while bi < body_rbrace_idx {
                    if toks[bi].kind != XTOK_LBRACE {
                        bi += 1
                        continue
                    }
                    let mutable bj = bi + 1
                    let mutable bd2 = 1
                    while (bj < body_rbrace_idx) and (bd2 > 0) {
                        if toks[bj].kind == XTOK_LBRACE {
                            bd2 += 1
                        } else if toks[bj].kind == XTOK_RBRACE {
                            bd2 -= 1
                            if bd2 == 0 {
                                break
                            }
                        }
                        bj += 1
                    }
                    if (bj >= body_rbrace_idx) or (toks[bj].kind != XTOK_RBRACE) {
                        break
                    }
                    let mutable prev_line = -1
                    if bi > 0 {
                        prev_line = toks[bi - 1].line
                    }
                    if toks[bi].line != prev_line {
                        let mutable bs_pos = token::Position { line: toks[bi].line, column: toks[bi].col }
                        let mutable be_pos = token::Position { line: toks[bj].line, column: toks[bj].col }
                        (bs_pos, be_pos) = dedup(bs_pos, be_pos)
                        inner_blocks = inner_blocks.appending(XInnerBlock { lbrace_idx: bi, rbrace_idx: bj, st_pos: bs_pos, en_pos: be_pos })
                    }
                    bi = bj + 1
                }
                if ((*pkgcfg != "") and (p != nil)) and (p.mdb != nil) {
                    let mutable cv = mk_counter_var_name(p.counter_lengths.length())
                    let mutable slot = coverage::FIRST_CTR_OFFSET
                    let mutable units = ([coverage::CoverableUnit]) { coverage::CoverableUnit { st_line: (st_pos.line as uint32), st_col: (st_pos.column as uint32), en_line: (en_pos.line as uint32), en_col: (en_pos.column as uint32), nx_stmts: 1 } }
                    for ib in inner_blocks {
                        units = units.appending(coverage::CoverableUnit { st_line: (ib.st_pos.line as uint32), st_col: (ib.st_pos.column as uint32), en_line: (ib.en_pos.line as uint32), en_col: (ib.en_pos.column as uint32), nx_stmts: 1 })
                    }
                    p.counter_lengths = p.counter_lengths.appending(units.length() + coverage::FIRST_CTR_OFFSET)
                    let mutable ppath = pkgconfig.pkg_path
                    let mutable filename = (ppath + "/") + filepath::base(name)
                    if pkgconfig.local {
                        filename = name
                    }
                    let mutable func_id = p.mdb.add_func(coverage::FuncDesc { funcname: fname, srcfile: filename, units: units, lit: false })
                    let mutable reg_hook = (((x_hook_write_text(cv, 0, strconv::itoa(units.length())) + " ; ") + x_hook_write_text(cv, 1, mk_package_id_expression())) + " ; ") + x_hook_write_text(cv, 2, strconv::itoa((func_id as integer)))
                    let mutable ctr_stmt = x_counter_stmt_text(fmt::sprintf("%s[%d]", cv, slot))
                    ed.insert(lbrace.end, (((" " + reg_hook) + " ; ") + ctr_stmt) + " ; ")
                    for (i_2, ib_1) in inner_blocks {
                        let mutable bctr = x_counter_stmt_text(fmt::sprintf("%s[%d]", cv, (slot + 1) + i_2))
                        ed.insert(toks[ib_1.lbrace_idx].end, (" " + bctr) + " ; ")
                    }
                } else {
                    _ = fn_tok
                    let mutable ctr_idx = standalone_blocks.length()
                    standalone_blocks = standalone_blocks.appending(XBlock { st_line: st_pos.line, st_col: st_pos.column, en_line: en_pos.line, en_col: en_pos.column })
                    let mutable ctr_stmt_1 = x_counter_stmt_text(fmt::sprintf("%s.count[%d]", *var_var, ctr_idx))
                    ed.insert(lbrace.end, (" " + ctr_stmt_1) + " ; ")
                    for ib_2 in inner_blocks {
                        let mutable b_idx = standalone_blocks.length()
                        standalone_blocks = standalone_blocks.appending(XBlock { st_line: ib_2.st_pos.line, st_col: ib_2.st_pos.column, en_line: ib_2.en_pos.line, en_col: ib_2.en_pos.column })
                        let mutable bctr_1 = x_counter_stmt_text(fmt::sprintf("%s.count[%d]", *var_var, b_idx))
                        ed.insert(toks[ib_2.lbrace_idx].end, (" " + bctr_1) + " ; ")
                    }
                }
            }
            i_1 += 1
        }
    }
    let mutable new_content = ed.bytes()
    if strings::contains_any(name, "\r\n") {
        panic(fmt::sprintf("annotate_x_file: name contains unexpected newline character: %q", name))
    }
    fmt::fprintf(fd, "//line %s:1:1\n", name)
    fd.write(new_content)
    if *pkgcfg == "" {
        fmt::fprintf(fd, "\nlet mutable %s = struct {\n", *var_var)
        fmt::fprintf(fd, "\tcount: [uint32; %d],\n", standalone_blocks.length())
        fmt::fprintf(fd, "\tpos: [uint32; %d],\n", 3 * standalone_blocks.length())
        fmt::fprintf(fd, "\tnum_stmt: [uint16; %d],\n", standalone_blocks.length())
        fmt::fprintf(fd, "} {\n")
        fmt::fprintf(fd, "\tpos: ([uint32; %d]) {\n", 3 * standalone_blocks.length())
        for (i_3, blk) in standalone_blocks {
            fmt::fprintf(fd, "\t\t%d, %d, %#x, // [%d]\n", blk.st_line, blk.en_line, ((blk.en_col & 0xFFFF) << 16) | (blk.st_col & 0xFFFF), i_3)
        }
        fmt::fprintf(fd, "\t},\n")
        fmt::fprintf(fd, "\tnum_stmt: ([uint16; %d]) {\n", standalone_blocks.length())
        for i_4 in 0..<standalone_blocks.length() {
            fmt::fprintf(fd, "\t\t1, // %d\n", i_4)
        }
        fmt::fprintf(fd, "\t},\n}\n")
    }
    if *mode == "atomic" {
        let mutable prefix = ""
        if not atomic_on_atomic() {
            prefix = ATOMIC_PACKAGE_NAME + "::"
        }
        fmt::fprintf(fd, "\nlet _ = %sload_uint32\n", prefix)
    }
}
