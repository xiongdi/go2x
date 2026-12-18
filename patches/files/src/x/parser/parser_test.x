// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/x/parser/parser_test.x
module parser

import fmt
import x.ast
import x.token
import reflect
import strings
import testing

export function test_parse_file(mutable t: &testing::T) {
    let src = "package p\nvar _=s[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]"
    let (_, err) = parse_file(token::new_file_set(), "", src, 0)
    if err == nil {
        t.errorf("ParseFile(%s) succeeded unexpectedly", src)
    }
}

export function test_parse_expr_from(mutable t: &testing::T) {
    let src = "s[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]+\ns[::]"
    let (_, err) = parse_expr_from(token::new_file_set(), "", src, 0)
    if err == nil {
        t.errorf("ParseExprFrom(%s) succeeded unexpectedly", src)
    }
}

export function test_issue42951(mutable t: &testing::T) {
    let path = "./testdata/issue42951"
    let (_, err) = parse_dir(token::new_file_set(), path, nil, 0)
    if err != nil {
        t.errorf("ParseDir(%s): %v", path, err)
    }
}

export function test_parse_expr(mutable t: &testing::T) {
    let mutable src = "a + b"
    let (mutable x, mutable err) = parse_expr(src)
    if err != nil {
        t.errorf("ParseExpr(%q): %v", src, err)
    }
    {
        let (_, ok) = try_as<&ast::BinaryExpr>(x)
        if not ok {
            t.errorf("ParseExpr(%q): got %T, want *ast.BinaryExpr", src, x)
        }
    }
    src = "struct{x *int}"
    (x, err) = parse_expr(src)
    if err != nil {
        t.errorf("ParseExpr(%q): %v", src, err)
    }
    {
        let (_, ok) = try_as<&ast::StructType>(x)
        if not ok {
            t.errorf("ParseExpr(%q): got %T, want *ast.StructType", src, x)
        }
    }
    src = "a + *"
    (x, err) = parse_expr(src)
    if err == nil {
        t.errorf("ParseExpr(%q): got no error", src)
    }
    if x == nil {
        t.errorf("ParseExpr(%q): got no (partial) result", src)
    }
    {
        let (_, ok) = try_as<&ast::BinaryExpr>(x)
        if not ok {
            t.errorf("ParseExpr(%q): got %T, want *ast.BinaryExpr", src, x)
        }
    }
    src = "a[i] := x"
    {
        let (_, err) = parse_expr(src)
        if err == nil {
            t.errorf("ParseExpr(%q): got no error", src)
        }
    }
    src = "a + b\n"
    {
        let (_, err) = parse_expr(src)
        if err != nil {
            t.errorf("ParseExpr(%q): got error %s", src, err)
        }
    }
    src = "a + b;"
    {
        let (_, err) = parse_expr(src)
        if err == nil {
            t.errorf("ParseExpr(%q): got no error", src)
        }
    }
    // various other stuff following a valid expression
    const VALID_EXPR = "a + b"
    const ANYTHING = "dh3*#D)#_"
    for c in "!)]};," {
        let src = VALID_EXPR + (c as string) + ANYTHING
        {
            let (_, err) = parse_expr(src)
            if err == nil {
                t.errorf("ParseExpr(%q): got no error", src)
            }
        }
    }
    for src in valids {
        parse_expr(src)
    }
}

export function test_colon_equals_scope(mutable t: &testing::T) {
    let (f, err) = parse_file(token::new_file_set(), "", "package p; func f() { x, y, z := x, y, z }", 0)
    if err != nil {
        t.fatal(err)
    }
    let as = assert_as<&ast::AssignStmt>((assert_as<&ast::FuncDecl>(f.decls[0])).body.list[0])
    for v in as.rhs {
        let id = assert_as<&ast::Ident>(v)
        if id.obj != nil {
            t.errorf("rhs %s has Obj, should not", id.name)
        }
    }
    for v in as.lhs {
        let id = assert_as<&ast::Ident>(v)
        if id.obj == nil {
            t.errorf("lhs %s does not have Obj, should", id.name)
        }
    }
}

export function test_var_scope(mutable t: &testing::T) {
    let (f, err) = parse_file(token::new_file_set(), "", "package p; func f() { var x, y, z = x, y, z }", 0)
    if err != nil {
        t.fatal(err)
    }
    let as = assert_as<&ast::ValueSpec>((assert_as<&ast::GenDecl>((assert_as<&ast::DeclStmt>((assert_as<&ast::FuncDecl>(f.decls[0])).body.list[0])).decl)).specs[0])
    for v in as.values {
        let id = assert_as<&ast::Ident>(v)
        if id.obj != nil {
            t.errorf("rhs %s has Obj, should not", id.name)
        }
    }
    for id in as.names {
        if id.obj == nil {
            t.errorf("lhs %s does not have Obj, should", id.name)
        }
    }
}

export function test_objects(mutable t: &testing::T) {
    const SRC = "\npackage p\nimport fmt \"fmt\"\nconst pi = 3.14\ntype T struct{}\nvar x int\nfunc f() { L: }\n"
    let (f, err) = parse_file(token::new_file_set(), "", SRC, 0)
    if err != nil {
        t.fatal(err)
    }
    let objects: {string: ast::ObjKind} = {
        "p": ast::BAD,
        "fmt": ast::BAD,
        "pi": ast::CON,
        "T": ast::TYP,
        "x": ast::VAR,
        "int": ast::BAD,
        "f": ast::FUN,
        "L": ast::LBL,
    }
    ast::inspect(f, function(n: ast::Node) -> boolean {
        {
            let (ident, ok) = try_as<&ast::Ident>(n)
            if ok {
                let obj = ident.obj
                if obj == nil {
                    if objects[ident.name] != ast::BAD {
                        t.errorf("no object for %s", ident.name)
                    }
                    return true
                }
                if obj.name != ident.name {
                    t.errorf("names don't match: obj.Name = %s, ident.Name = %s", obj.name, ident.name)
                }
                let kind = objects[ident.name]
                if obj.kind != kind {
                    t.errorf("%s: obj.Kind = %s; want %s", ident.name, obj.kind, kind)
                }
            }
        }
        return true
    })
}

export function test_unresolved(mutable t: &testing::T) {
    let (f, err) = parse_file(token::new_file_set(), "", "\npackage p\n//\nfunc f1a(int)\nfunc f2a(byte, int, float)\nfunc f3a(a, b int, c float)\nfunc f4a(...complex)\nfunc f5a(a s1a, b ...complex)\n//\nfunc f1b(*int)\nfunc f2b([]byte, (int), *float)\nfunc f3b(a, b *int, c []float)\nfunc f4b(...*complex)\nfunc f5b(a s1a, b ...[]complex)\n//\ntype s1a struct { int }\ntype s2a struct { byte; int; s1a }\ntype s3a struct { a, b int; c float }\n//\ntype s1b struct { *int }\ntype s2b struct { byte; int; *float }\ntype s3b struct { a, b *s3b; c []float }\n", 0)
    if err != nil {
        t.fatal(err)
    }
    let want = "int " + "byte int float " + "int float " + "complex " + "complex " + "int " + "byte int float " + "int float " + "complex " + "complex " + "int " + "byte int " + "int float " + "int " + "byte int float " + "float "
    let mutable buf = strings::Builder {}
    for u in f.unresolved {
        buf.write_string(u.name)
        buf.write_byte(' ')
    }
    let got = buf.string()
    if got != want {
        t.errorf("\ngot:  %s\nwant: %s", got, want)
    }
}

export function test_comment_groups(mutable t: &testing::T) {
    let (f, err) = parse_file(token::new_file_set(), "", "\npackage p /* 1a */ /* 1b */      /* 1c */ // 1d\n/* 2a\n*/\n// 2b\nconst pi = 3.1415\n/* 3a */ // 3b\n/* 3c */ const e = 2.7182\n\n// Example from go.dev/issue/3139\nfunc ExampleCount() {\n\tfmt.Println(strings.Count(\"cheese\", \"e\"))\n\tfmt.Println(strings.Count(\"five\", \"\")) // before & after each rune\n\t// Output:\n\t// 3\n\t// 5\n}\n", PARSE_COMMENTS)
    if err != nil {
        t.fatal(err)
    }
    let expected: [[string]] = [
        ["/* 1a */", "/* 1b */", "/* 1c */", "// 1d"], ["/* 2a\n*/", "// 2b"],
        ["/* 3a */", "// 3b", "/* 3c */"], ["// Example from go.dev/issue/3139"],
        ["// before & after each rune"], ["// Output:", "// 3", "// 5"]
    ]
    if f.comments.length() != expected.length() {
        t.fatalf("got %d comment groups; expected %d", f.comments.length(), expected.length())
    }
    for (i, exp) in expected {
        let got = f.comments[i].list
        if got.length() != exp.length() {
            t.errorf("got %d comments in group %d; expected %d", got.length(), i, exp.length())
            continue
        }
        for (j, exp) in exp {
            let got = got[j].text
            if got != exp {
                t.errorf("got %q in group %d; expected %q", got, i, exp)
            }
        }
    }
}

function get_field(file: &ast::File, fieldname: string) -> &ast::Field {
    let parts = strings::split(fieldname, ".")
    for d in file.decls {
        {
            let (d, ok) = try_as<&ast::GenDecl>(d)
            if ok and d.tok == token::TYPE {
                for s in d.specs {
                    {
                        let (s, ok) = try_as<&ast::TypeSpec>(s)
                        if ok and s.name.name == parts[0] {
                            {
                                let (s, ok) = try_as<&ast::StructType>(s.type)
                                if ok {
                                    for f in s.fields.list {
                                        for name in f.names {
                                            if name.name == parts[1] {
                                                return f
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return nil
}

// Don't use ast.CommentGroup.Text() - we want to see exact comment text.
function comment_text(c: &ast::CommentGroup) -> string {
    let mutable buf = strings::Builder {}
    if c != nil {
        for c in c.list {
            buf.write_string(c.text)
        }
    }
    return buf.string()
}

function check_field_comments(mutable t: &testing::T, file: &ast::File, fieldname: string, lead: string, line: string) {
    let f = get_field(file, fieldname)
    if f == nil {
        t.fatalf("field not found: %s", fieldname)
    }
    {
        let got = comment_text(f.doc)
        if got != lead {
            t.errorf("got lead comment %q; expected %q", got, lead)
        }
    }
    {
        let got = comment_text(f.comment)
        if got != line {
            t.errorf("got line comment %q; expected %q", got, line)
        }
    }
}

export function test_lead_and_line_comments(mutable t: &testing::T) {
    let (f, err) = parse_file(token::new_file_set(), "", "\npackage p\ntype T struct {\n\t/* F1 lead comment */\n\t//\n\tF1 int  /* F1 */ // line comment\n\t// F2 lead\n\t// comment\n\tF2 int  // F2 line comment\n\t// f3 lead comment\n\tf3 int  // f3 line comment\n\n\tf4 int   /* not a line comment */ ;\n        f5 int ; // f5 line comment\n\tf6 int ; /* f6 line comment */\n\tf7 int ; /*f7a*/ /*f7b*/ //f7c\n}\n", PARSE_COMMENTS)
    if err != nil {
        t.fatal(err)
    }
    check_field_comments(t, f, "T.F1", "/* F1 lead comment *///", "/* F1 */// line comment")
    check_field_comments(t, f, "T.F2", "// F2 lead// comment", "// F2 line comment")
    check_field_comments(t, f, "T.f3", "// f3 lead comment", "// f3 line comment")
    check_field_comments(t, f, "T.f4", "", "")
    check_field_comments(t, f, "T.f5", "", "// f5 line comment")
    check_field_comments(t, f, "T.f6", "", "/* f6 line comment */")
    check_field_comments(t, f, "T.f7", "", "/*f7a*//*f7b*///f7c")
    ast::file_exports(f)
    check_field_comments(t, f, "T.F1", "/* F1 lead comment *///", "/* F1 */// line comment")
    check_field_comments(t, f, "T.F2", "// F2 lead// comment", "// F2 line comment")
    if get_field(f, "T.f3") != nil {
        t.error("not expected to find T.f3")
    }
}

// test_issue9979 verifies that empty statements are contained within their enclosing blocks.
export function test_issue9979(mutable t: &testing::T) {
    for src in (([string]) { "package p; func f() {;}", "package p; func f() {L:}", "package p; func f() {L:;}", "package p; func f() {L:\n}", "package p; func f() {L:\n;}", "package p; func f() { ; }", "package p; func f() { L: }", "package p; func f() { L: ; }", "package p; func f() { L: \n}", "package p; func f() { L: \n; }" }) {
        let mutable fset = token::new_file_set()
        let (f, err) = parse_file(fset, "", src, 0)
        if err != nil {
            t.fatal(err)
        }
        let mutable pos: token::Pos = 0
        let mutable end: token::Pos = 0
        ast::inspect(f, function(x: ast::Node) -> boolean {
            when x is type {
                &ast::BlockStmt as s => {
                    (pos, end) = (s.pos() + 1, s.end() - 1)
                }
                &ast::LabeledStmt as s => {
                    (pos, end) = (s.pos() + 2, s.end())
                }
                &ast::EmptyStmt as s => {
                    if s.pos() < pos or s.end() > end {
                        t.errorf("%s: %T[%d, %d] not inside [%d, %d]", src, s, s.pos(), s.end(), pos, end)
                    }
                    let offs = fset.position(s.pos()).offset
                    {
                        let ch = src[offs]
                        if (ch != ';') != s.implicit {
                            let mutable want = "want ';'"
                            if s.implicit {
                                want = "but ';' is implicit"
                            }
                            t.errorf("%s: found %q at offset %d; %s", src, ch, offs, want)
                        }
                    }
                }
            }
            return true
        })
    }
}

export function test_file_start_end_pos(mutable t: &testing::T) {
    const SRC = "// Copyright\n\n//+build tag\n\n// Package p doc comment.\npackage p\n\nvar lastDecl int\n\n/* end of file */\n"
    let mutable fset = token::new_file_set()
    let (f, err) = parse_file(fset, "file.go", SRC, 0)
    if err != nil {
        t.fatal(err)
    }
    {
        let got = fset.position(f.file_start).string()
        let want = "file.go:1:1"
        if got != want {
            t.errorf("for File.FileStart, got %s, want %s", got, want)
        }
    }
    {
        let got = fset.position(f.file_end).string()
        let want = "file.go:10:19"
        if got != want {
            t.errorf("for File.FileEnd, got %s, want %s", got, want)
        }
    }
}

// test_incomplete_selection ensures that an incomplete selector
// expression is parsed as a (blank) *ast.SelectorExpr, not a
// *ast.BadExpr.
export function test_incomplete_selection(mutable t: &testing::T) {
    for src in (([string]) { "package p; var _ = fmt.", "package p; var _ = fmt.\ntype X int" }) {
        let fset = token::new_file_set()
        let (f, err) = parse_file(fset, "", src, 0)
        if err == nil {
            t.errorf("ParseFile(%s) succeeded unexpectedly", src)
            continue
        }
        const WANT_ERR = "expected selector or type assertion"
        if not strings::contains(err.error(), WANT_ERR) {
            t.errorf("ParseFile returned wrong error %q, want %q", err, WANT_ERR)
        }
        let mutable sel: &ast::SelectorExpr = nil
        ast::inspect(f, function(n: ast::Node) -> boolean {
            {
                let (n, ok) = try_as<&ast::SelectorExpr>(n)
                if ok {
                    sel = n
                }
            }
            return true
        })
        if sel == nil {
            t.error("found no *ast.SelectorExpr")
            continue
        }
        const WANT_SEL = "&{fmt _}"
        if fmt::sprint(sel) != WANT_SEL {
            t.errorf("found selector %s, want %s", sel, WANT_SEL)
            continue
        }
    }
}

export function test_last_line_comment(mutable t: &testing::T) {
    const SRC = "package main\ntype x int // comment\n"
    let fset = token::new_file_set()
    let (f, err) = parse_file(fset, "", SRC, PARSE_COMMENTS)
    if err != nil {
        t.fatal(err)
    }
    let comment = (assert_as<&ast::TypeSpec>((assert_as<&ast::GenDecl>(f.decls[0])).specs[0])).comment.list[0].text
    if comment != "// comment" {
        t.errorf("got %q, want %q", comment, "// comment")
    }
}

let parse_depth_tests: [struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer }] = [struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "array", format: "package main; var x «[1]»int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "slice", format: "package main; var x «[]»int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "struct", format: "package main; var x «struct { X «int» }»", scope: true }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "pointer", format: "package main; var x «*»int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "func", format: "package main; var x «func()»int", scope: true }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "chan", format: "package main; var x «chan »int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "chan2", format: "package main; var x «<-chan »int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "interface",
    format: "package main; var x «interface { M() «int» }»",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "map", format: "package main; var x «map[int]»int" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "slicelit", format: "package main; var x = []any{«[]any{«»}»}", parse_multiplier: 3 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "arraylit", format: "package main; var x = «[1]any{«nil»}»", parse_multiplier: 3 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "structlit", format: "package main; var x = «struct{x any}{«nil»}»", parse_multiplier: 3 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "maplit", format: "package main; var x = «map[int]any{1:«nil»}»", parse_multiplier: 3 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "element", format: "package main; var x = struct{x any}{x: «{«»}»}" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "dot", format: "package main; var x = «x.»x" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "index", format: "package main; var x = x«[1]»" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "slice", format: "package main; var x = x«[1:2]»" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "slice3", format: "package main; var x = x«[1:2:3]»" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "dottype", format: "package main; var x = x«.(any)»" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "callseq", format: "package main; var x = x«()»" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "methseq", format: "package main; var x = x«.m()»", parse_multiplier: 2 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "binary", format: "package main; var x = «1+»1" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "binaryparen", format: "package main; var x = «1+(«1»)»", parse_multiplier: 2 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "unary", format: "package main; var x = «^»1" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "addr", format: "package main; var x = «& »x" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "star", format: "package main; var x = «*»x" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "recv", format: "package main; var x = «<-»x" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "call", format: "package main; var x = «f(«1»)»", parse_multiplier: 2 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "conv", format: "package main; var x = «(*T)(«1»)»", parse_multiplier: 2 }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "label", format: "package main; func main() { «Label:» }" }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "if",
    format: "package main; func main() { «if true { «» }»}",
    parse_multiplier: 2,
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "ifelse", format: "package main; func main() { «if true {} else » {} }", scope: true }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "switch",
    format: "package main; func main() { «switch { default: «» }»}",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "typeswitch",
    format: "package main; func main() { «switch x.(type) { default: «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "for0",
    format: "package main; func main() { «for { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "for1",
    format: "package main; func main() { «for x { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "for3",
    format: "package main; func main() { «for f(); g(); h() { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "forrange0",
    format: "package main; func main() { «for range x { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "forrange1",
    format: "package main; func main() { «for x = range z { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "forrange2",
    format: "package main; func main() { «for x, y = range z { «» }» }",
    scope: true,
    scope_multiplier: 2,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "go",
    format: "package main; func main() { «go func() { «» }()» }",
    parse_multiplier: 2,
    scope: true,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } {
    name: "defer",
    format: "package main; func main() { «defer func() { «» }()» }",
    parse_multiplier: 2,
    scope: true,
}, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "select", format: "package main; func main() { «select { default: «» }» }", scope: true }, struct { name: string, format: string, parse_multiplier: integer, scope: boolean, scope_multiplier: integer } { name: "block", format: "package main; func main() { «{«»}» }", scope: true }]

// split splits pre«mid»post into pre, mid, post.
// If the string does not have that form, split returns x, "", "".
function split(x: string) -> (string, string, string) {
    let start = strings::index(x, "«")
    let end = strings::last_index(x, "»")
    if start < 0 or end < 0 {
        return (x, "", "")
    }
    return (x[..<start], x[start + "«".length()..<end], x[end + "»".length()..])
}

export function test_parse_depth_limit(mutable t: &testing::T) {
    if testing::short() {
        t.skip("test requires significant memory")
    }
    for tt in parse_depth_tests {
        for size in (([string]) { "small", "big" }) {
            t.run(tt.name + "/" + size, function(mutable t: &testing::T) {
                let mutable n = MAX_NEST_LEV + 1
                if tt.parse_multiplier > 0 {
                    n /= tt.parse_multiplier
                }
                if size == "small" {
                    n -= 10
                }
                let (pre, mutable mid, post) = split(tt.format)
                if strings::contains(mid, "«") {
                    let (left, base, right) = split(mid)
                    mid = strings::repeat(left, n) + base + strings::repeat(right, n)
                } else {
                    mid = strings::repeat(mid, n)
                }
                let input = pre + mid + post
                let fset = token::new_file_set()
                let (_, err) = parse_file(fset, "", input, PARSE_COMMENTS | SKIP_OBJECT_RESOLUTION)
                if size == "small" {
                    if err != nil {
                        t.errorf("ParseFile(...): %v (want success)", err)
                    }
                } else {
                    let expected = "exceeded max nesting depth"
                    if err == nil or not strings::has_suffix(err.error(), expected) {
                        t.errorf("ParseFile(...) = _, %v, want %q", err, expected)
                    }
                }
            })
        }
    }
}

export function test_scope_depth_limit(mutable t: &testing::T) {
    for tt in parse_depth_tests {
        if not tt.scope {
            continue
        }
        for size in (([string]) { "small", "big" }) {
            t.run(tt.name + "/" + size, function(mutable t: &testing::T) {
                let mutable n = MAX_SCOPE_DEPTH + 1
                if tt.scope_multiplier > 0 {
                    n /= tt.scope_multiplier
                }
                if size == "small" {
                    n -= 10
                }
                let (pre, mutable mid, post) = split(tt.format)
                if strings::contains(mid, "«") {
                    let (left, base, right) = split(mid)
                    mid = strings::repeat(left, n) + base + strings::repeat(right, n)
                } else {
                    mid = strings::repeat(mid, n)
                }
                let input = pre + mid + post
                let fset = token::new_file_set()
                let (_, err) = parse_file(fset, "", input, DECLARATION_ERRORS)
                if size == "small" {
                    if err != nil {
                        t.errorf("ParseFile(...): %v (want success)", err)
                    }
                } else {
                    let expected = "exceeded max scope depth during object resolution"
                    if err == nil or not strings::has_suffix(err.error(), expected) {
                        t.errorf("ParseFile(...) = _, %v, want %q", err, expected)
                    }
                }
            })
        }
    }
}

// proposal go.dev/issue/50429
export function test_range_pos(mutable t: &testing::T) {
    let testcases = [
        "package p; func _() { for range x {} }", "package p; func _() { for i = range x {} }",
        "package p; func _() { for i := range x {} }",
        "package p; func _() { for k, v = range x {} }",
        "package p; func _() { for k, v := range x {} }"
    ]
    for src in testcases {
        let mutable fset = token::new_file_set()
        let (f, err) = parse_file(fset, src, src, 0)
        if err != nil {
            t.fatal(err)
        }
        ast::inspect(f, function(x: ast::Node) -> boolean {
            when x is type {
                &ast::RangeStmt as s => {
                    let pos = fset.position(s.range)
                    if pos.offset != strings::index(src, "range") {
                        t.errorf("%s: got offset %v, want %v", src, pos.offset, strings::index(src, "range"))
                    }
                }
            }
            return true
        })
    }
}

// test_issue59180 tests that line number overflow doesn't cause an infinite loop.
export function test_issue59180(mutable t: &testing::T) {
    let testcases = ["package p\n//line :9223372036854775806\n\n//", "package p\n//line :1:9223372036854775806\n\n//", "package p\n//line file:9223372036854775806\n\n//"]
    for src in testcases {
        let (_, err) = parse_file(token::new_file_set(), "", src, PARSE_COMMENTS)
        if err == nil {
            t.errorf("ParseFile(%s) succeeded unexpectedly", src)
        }
    }
}

export function test_go_version(mutable t: &testing::T) {
    let mutable fset = token::new_file_set()
    let (pkgs, err) = parse_dir(fset, "./testdata/goversion", nil, 0)
    if err != nil {
        t.fatal(err)
    }
    for p in pkgs.values() {
        let mutable want = strings::replace_all(p.name, "_", ".")
        if want == "none" {
            want = ""
        }
        for f in p.files.values() {
            if f.go_version != want {
                t.errorf("%s: GoVersion = %q, want %q", fset.position(f.pos()), f.go_version, want)
            }
        }
    }
}

export function test_issue57490(mutable t: &testing::T) {
    let src = "package p; func f() { var x struct"
    let mutable fset = token::new_file_set()
    let (mutable file, err) = parse_file(fset, "", src, 0)
    if err == nil {
        t.fatalf("syntax error expected, but no error reported")
    }
    let func_end = file.decls[0].end()
    let mutable tok_file = fset.file(file.pos())
    let offset = tok_file.offset(func_end)
    if offset != tok_file.size() {
        t.fatalf("offset = %d, want %d", offset, tok_file.size())
    }
}

export function test_parse_type_params_as_paren_expr(mutable t: &testing::T) {
    const SRC = "package p; type X[A (B),] struct{}"
    let fset = token::new_file_set()
    let (f, err) = parse_file(fset, "test.go", SRC, PARSE_COMMENTS | SKIP_OBJECT_RESOLUTION)
    if err != nil {
        t.fatal(err)
    }
    let type_param = (assert_as<&ast::TypeSpec>((assert_as<&ast::GenDecl>(f.decls[0])).specs[0])).type_params.list[0].type
    let (_, ok) = try_as<&ast::ParenExpr>(type_param)
    if not ok {
        t.fatalf("typeParam is a %T; want: *ast.ParenExpr", type_param)
    }
}

// test_empty_file_has_valid_start_end is a regression test for #70162.
export function test_empty_file_has_valid_start_end(mutable t: &testing::T) {
    for test in (([struct { src: string, want: string }]) { struct { src: string, want: string } { src: "", want: "0 1 1" }, struct { src: string, want: string } { src: "package ", want: "0 1 9" }, struct { src: string, want: string } { src: "package p", want: "1 1 10" }, struct { src: string, want: string } { src: "type T int", want: "0 1 11" } }) {
        let fset = token::new_file_set()
        let (mutable f, _) = parse_file(fset, "a.go", test.src, 0)
        let got = fmt::sprintf("%d %d %d", f.pos(), f.file_start, f.file_end)
        if got != test.want {
            t.fatalf("src = %q: got %s, want %s", test.src, got, test.want)
        }
    }
}

export function test_comment_group_with_line_directive(mutable t: &testing::T) {
    const SRC = "package main\nfunc test() {\n//line a:15:1\n\t//\n}\n"
    let fset = token::new_file_set()
    let (f, err) = parse_file(fset, "test.go", SRC, PARSE_COMMENTS | SKIP_OBJECT_RESOLUTION)
    if err != nil {
        t.fatal(err)
    }
    let want_comment_groups: [&ast::CommentGroup] = [&ast::CommentGroup { list: [&ast::Comment { slash: 28 as token::Pos, text: "//line a:15:1" }, &ast::Comment { slash: 43 as token::Pos, text: "//" }] }]
    if not reflect::deep_equal(f.comments, want_comment_groups) {
        let mutable got = strings::Builder {}
        let mutable want = strings::Builder {}
        ast::fprint(&got, fset, f.comments, nil)
        ast::fprint(&want, fset, want_comment_groups, nil)
        t.fatalf("unexpected f.Comments got:\n%v\nwant:\n%v", got.string(), want.string())
    }
}

// test_both_line_and_lead_comment makes sure that we populate the
// p.lineComment field even though there is a comment after the
//line comment.
export function test_both_line_and_lead_comment(mutable t: &testing::T) {
    const SRC = "package test\n\nvar _ int; /* line comment */\n// Doc comment\nfunc _() {}\n\nvar _ int; /* line comment */\n// Some comment\n\nfunc _() {}\n"
    let fset = token::new_file_set()
    let (f, _) = parse_file(fset, "", SRC, PARSE_COMMENTS | SKIP_OBJECT_RESOLUTION)
    let line_comment = (assert_as<&ast::ValueSpec>((assert_as<&ast::GenDecl>(f.decls[0])).specs[0])).comment
    let doc_comment = (assert_as<&ast::FuncDecl>(f.decls[1])).doc
    if line_comment == nil {
        t.fatal("missing line comment")
    }
    if doc_comment == nil {
        t.fatal("missing doc comment")
    }
    if line_comment.list[0].text != "/* line comment */" {
        t.errorf("unexpected line comment got = %q; want \"/* line comment */\"", line_comment.list[0].text)
    }
    if doc_comment.list[0].text != "// Doc comment" {
        t.errorf("unexpected line comment got = %q; want \"// Doc comment\"", doc_comment.list[0].text)
    }
    let line_comment2 = (assert_as<&ast::ValueSpec>((assert_as<&ast::GenDecl>(f.decls[2])).specs[0])).comment
    if line_comment2 == nil {
        t.fatal("missing line comment")
    }
    if line_comment.list[0].text != "/* line comment */" {
        t.errorf("unexpected line comment got = %q; want \"/* line comment */\"", line_comment.list[0].text)
    }
    let doc_comment2 = (assert_as<&ast::FuncDecl>(f.decls[3])).doc
    if doc_comment2 != nil {
        t.errorf("unexpected doc comment %v", doc_comment2)
    }
}

// Tests of BasicLit.End() method, which in go1.26 started precisely
// recording the Value token's end position instead of heuristically
// computing it, which is inaccurate for strings containing "\r".
export function test_basic_lit_end(mutable t: &testing::T) {
    // lit is a raw string literal containing [a b c \r \n],
    // denoting "abc\n", because the scanner normalizes \r\n to \n.
    const STRINGLIT = "`abc\r\n`"
    // The semicolons exercise the case in which the next token
    // (a SEMICOLON implied by a \n) isn't immediate but follows
    // some horizontal space.
    const SRC = "package p\n\nimport " + STRINGLIT + " ;\n\ntype _ struct{ x int " + STRINGLIT + " }\n\nconst _ = " + STRINGLIT + " ;\n"
    let mutable fset = token::new_file_set()
    let (mutable f, _) = parse_file(fset, "", SRC, PARSE_COMMENTS | SKIP_OBJECT_RESOLUTION)
    let mutable tok_file = fset.file(f.pos())
    let mutable count = 0
    ast::inspect(f, function(n: ast::Node) -> boolean {
        {
            let (mutable lit, ok) = try_as<&ast::BasicLit>(n)
            if ok {
                count += 1
                let start = tok_file.offset(lit.pos())
                let end = tok_file.offset(lit.end())
                {
                    let want = "`abc\n`"
                    if lit.value != want {
                        t.errorf("%s: BasicLit.Value = %q, want %q", fset.position(lit.pos()), lit.value, want)
                    }
                }
                {
                    let got = SRC[start..<end]
                    if got != STRINGLIT {
                        t.errorf("%s: src[BasicLit.Pos:End] = %q, want %q", fset.position(lit.pos()), got, STRINGLIT)
                    }
                }
            }
        }
        return true
    })
    if count != 3 {
        t.errorf("found %d BasicLit, want 3", count)
    }
}
