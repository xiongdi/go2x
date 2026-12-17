// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module inspector_test

import fmt
import x.ast
import x.parser
import x.token
import iter
import math.rand
import reflect
import slices
import strings
import testing
import "golang.org/x/tools/x/ast/edge"
import "golang.org/x/tools/x/ast/inspector"

export function test_cursor_preorder(t: &testing::T) {
    let inspect = net_inspect
    let node_filter = ([ast::Node]) { (nil as (&ast::FuncDecl)), (nil as (&ast::FuncLit)) }
    let mutable want: [ast::Node] = nil
    for cur in inspect.root().preorder(node_filter...) {
        want = want.appending(cur.node())
    }
    let mutable got = slices::collect(inspect.preorder_seq(node_filter...))
    compare(t, got, want)
    got = got[..<0]
    for c in first_n(10, inspect.root().preorder(node_filter...)) {
        got = got.appending(c.node())
    }
    compare(t, got, want[..<10])
}

export function test_cursor_nested_traversal(t: &testing::T) {
    const SRC = "package a\nfunc f() {\n\tprint(\"hello\")\n}\nfunc g() {\n\tprint(\"goodbye\")\n\tpanic(\"oops\")\n}\n"
    let fset = token::new_file_set()
    let (f, _) = parser::parse_file(fset, "a.go", SRC, 0)
    let inspect = inspector::new(([&ast::File]) { f })
    let func_decls = ([ast::Node]) { (nil as (&ast::FuncDecl)) }
    let call_exprs = ([ast::Node]) { (nil as (&ast::CallExpr)) }
    let mutable nfuncs = 0
    let mutable ncalls = 0
    for cur_func in inspect.root().preorder(func_decls...) {
        _ = assert_as<&ast::FuncDecl>(cur_func.node())
        {
            let (k, idx) = cur_func.parent_edge()
            if (k != edge::FILE_DECLS) or (idx != nfuncs) {
                t.errorf("%v.ParentEdge() = (%v, %d),  want edge.File_Decls, %d", cur_func, k, idx, nfuncs)
            }
        }
        nfuncs += 1
        let stack = slices::collect(cur_func.enclosing())
        {
            let (got, want) = (fmt::sprint(stack), "[*ast.FuncDecl *ast.File]")
            if got != want {
                t.errorf("curFunc.Enclosing() = %q, want %q", got, want)
            }
        }
        let mutable i = 0
        {
            let mutable c = cur_func
            while c.node() != nil {
                {
                    let (got_1, want_1) = (stack[i], c)
                    if got_1 != want_1 {
                        t.errorf("Enclosing[%d] = %v; Parent()^%d = %v", i, got_1, i, want_1)
                    }
                }
                i += 1
                c = c.parent()
            }
        }
        let want_stack = "[*ast.CallExpr *ast.ExprStmt *ast.BlockStmt *ast.FuncDecl *ast.File]"
        let mutable preorder_count = 0
        for cur_call in cur_func.preorder(call_exprs...) {
            _ = assert_as<&ast::CallExpr>(cur_call.node())
            preorder_count += 1
            let stack_1 = slices::collect(cur_call.enclosing())
            {
                let got_2 = fmt::sprint(stack_1)
                if got_2 != want_stack {
                    t.errorf("curCall.Enclosing() = %q, want %q", got_2, want_stack)
                }
            }
        }
        let mutable inspect_count = 0
        cur_func.inspect(call_exprs, function(cur_call_1: inspector::Cursor) -> boolean {
            _ = assert_as<&ast::CallExpr>(cur_call_1.node())
            inspect_count += 1
            let stack_2 = slices::collect(cur_call_1.enclosing())
            {
                let got_3 = fmt::sprint(stack_2)
                if got_3 != want_stack {
                    t.errorf("curCall.Enclosing() = %q, want %q", got_3, want_stack)
                }
            }
            return true
        })
        if inspect_count != preorder_count {
            t.errorf("Inspect (%d) and Preorder (%d) events are not consistent", inspect_count, preorder_count)
        }
        ncalls += preorder_count
    }
    if nfuncs != 2 {
        t.errorf("Found %d FuncDecls, want 2", nfuncs)
    }
    if ncalls != 3 {
        t.errorf("Found %d CallExprs, want 3", ncalls)
    }
}

export function test_cursor_children(t: &testing::T) {
    let inspect = net_inspect
    let mutable want: [ast::Node] = nil
    let mutable got: [ast::Node] = nil
    for c in inspect.root().preorder() {
        want = want[..<0]
        {
            let parent = c.node()
            ast::inspect(parent, function(n: ast::Node) -> boolean {
                if (n != nil) and (n != parent) {
                    want = want.appending(n)
                }
                return n == parent
            })
        }
        got = got[..<0]
        for child in c.children() {
            got = got.appending(child.node())
        }
        if not slices::equal(got, want) {
            t.errorf("For %v\n" + "Using FirstChild+NextSibling: %v\n" + "Using ast.Inspect:            %v", c, slice_types(got), slice_types(want))
        }
        got = got[..<0]
        {
            let (mutable c_1, mutable ok) = c.last_child()
            while ok {
                got = got.appending(c_1.node())
                (c_1, ok) = c_1.prev_sibling()
            }
        }
        slices::reverse(got)
        if not slices::equal(got, want) {
            t.errorf("For %v\n" + "Using LastChild+PrevSibling: %v\n" + "Using ast.Inspect:           %v", c, slice_types(got), slice_types(want))
        }
    }
}

export function test_cursor_inspect(t: &testing::T) {
    let inspect = net_inspect
    let switches = ([ast::Node]) { (nil as (&ast::SwitchStmt)), (nil as (&ast::TypeSwitchStmt)) }
    let mutable nodes_a: [ast::Node] = nil
    for f in net_files {
        ast::inspect(f, function(n: ast::Node) -> boolean {
            when n is {
                &ast::SwitchStmt | &ast::TypeSwitchStmt => {
                    nodes_a = nodes_a.appending(n)
                    return not is_<&ast::SwitchStmt>(n)
                }
            }
            return true
        })
    }
    let mutable nodes_b: [ast::Node] = nil
    inspect.root().inspect(switches, function(c: inspector::Cursor) -> boolean {
        let n_1 = c.node()
        nodes_b = nodes_b.appending(n_1)
        return not is_<&ast::SwitchStmt>(n_1)
    })
    compare(t, nodes_a, nodes_b)
    let mutable nodes_c: [ast::Node] = nil
    inspect.with_stack(switches, function(n_2: ast::Node, push: boolean, stack: [ast::Node]) -> boolean {
        if push {
            nodes_c = nodes_c.appending(n_2)
            return not is_<&ast::SwitchStmt>(n_2)
        }
        return false
    })
    compare(t, nodes_a, nodes_c)
}

export function test_cursor_find_node(t: &testing::T) {
    let inspect = net_inspect
    let root = inspect.root()
    for c in root.preorder((nil as (&ast::BasicLit))) {
        let node = c.node()
        let (got, ok) = root.find_node(node)
        if not ok {
            t.errorf("root.FindNode failed")
        } else if got != c {
            t.errorf("root.FindNode returned %v, want %v", got, c)
        }
    }
    for func_decl in root.preorder((nil as (&ast::FuncDecl))) {
        for c_1 in func_decl.preorder((nil as (&ast::BasicLit))) {
            let node_1 = c_1.node()
            let (got_1, ok_1) = func_decl.find_node(node_1)
            if not ok_1 {
                t.errorf("funcDecl.FindNode failed")
            } else if got_1 != c_1 {
                t.errorf("funcDecl.FindNode returned %v, want %v", got_1, c_1)
            }
            {
                let (prev_func, ok_2) = func_decl.prev_sibling()
                if ok_2 {
                    let (got_2, ok_3) = prev_func.find_node(node_1)
                    if ok_3 {
                        t.errorf("prevFunc.FindNode succeeded unexpectedly: %v", got_2)
                    }
                }
            }
        }
    }
}

// TestCursor_FindByPos_order ensures that FindByPos does not assume files are in Pos order.
export function test_cursor_find_by_pos_order(t: &testing::T) {
    let target = net_files[7].decls[0]
    let (mutable cur, mutable ok) = net_inspect.root().find_by_pos(target.pos(), target.end())
    if not ok or (cur.node() != target) {
        t.fatalf("unshuffled: FindByPos(%T) = (%v, %t)", target, cur, ok)
    }
    let mutable files = slices::clone(net_files)
    rand::shuffle(files.length(), function(i: integer, j: integer) {
        (files[i], files[j]) = (files[j], files[i])
    })
    let inspect = inspector::new(files)
    (cur, ok) = inspect.root().find_by_pos(target.pos(), target.end())
    if not ok or (cur.node() != target) {
        t.fatalf("shuffled: FindByPos(%T) = (%v, %t)", target, cur, ok)
    }
}

export function test_cursor_edge(t: &testing::T) {
    let root = net_inspect.root()
    for cur in root.preorder() {
        if cur == root {
            continue
        }
        let parent = cur.parent()
        let (e, idx) = cur.parent_edge()
        if parent.node() == nil {
            if (e != edge::INVALID) or (idx != -1) {
                t.errorf("%v.Edge = (%v, %d), want (Invalid, -1)", cur, e, idx)
            }
            continue
        }
        if e.node_type() != reflect::type_of(parent.node()) {
            t.errorf("Edge.NodeType = %v, Parent.Node has type %T", e.node_type(), parent.node())
        }
        {
            let got = e.get(parent.node(), idx)
            if got != cur.node() {
                t.errorf("cur=%v@%s: %s.Get(cur.Parent().Node(), %d) = %T@%s, want cur.Node()", cur, net_fset.position(cur.node().pos()), e, idx, got, net_fset.position(got.pos()))
            }
        }
        {
            let got_1 = parent.child_at(e, idx)
            if got_1 != cur {
                t.errorf("cur=%v@%s: cur.Parent().ChildAt(%v, %d) = %T@%s, want cur", cur, net_fset.position(cur.node().pos()), e, idx, got_1.node(), net_fset.position(got_1.node().pos()))
            }
        }
        let mutable fv = reflect::value_of(parent.node()).elem().field_by_name(e.field_name())
        if idx >= 0 {
            fv = fv.index(idx)
        }
        if fv.kind() == reflect::INTERFACE {
            fv = fv.elem()
        }
        let got_2 = assert_as<ast::Node>(fv.interface())
        if got_2 != cur.node() {
            t.errorf("%v.Edge = (%v, %d); FieldName/Index reflection gave %T@%s, not original node", cur, e, idx, got_2, net_fset.position(got_2.pos()))
        }
        if cur.parent().child(cur.node()) != cur {
            t.errorf("Cursor.Parent.Child = %v, want %v", cur.parent().child(cur.node()), cur)
        }
        if not cur.contains(cur) {
            t.errorf("!cur.Contains(cur): %v", cur)
        }
        if not parent.contains(cur) {
            t.errorf("!cur.Parent().Contains(cur): %v", cur)
        }
        if cur.contains(parent) {
            t.errorf("cur.Contains(cur.Parent()): %v", cur)
        }
        {
            let grandparent = cur.parent()
            if grandparent.node() != nil {
                if not grandparent.contains(cur) {
                    t.errorf("!cur.Parent().Parent().Contains(cur): %v", cur)
                }
                if cur.contains(grandparent) {
                    t.errorf("cur.Contains(cur.Parent().Parent()): %v", cur)
                }
            }
        }
        {
            let (uncle, ok) = parent.next_sibling()
            if ok {
                if uncle.contains(cur) {
                    t.errorf("cur.Parent().NextSibling().Contains(cur): %v", cur)
                }
                if cur.contains(uncle) {
                    t.errorf("cur.Contains(cur.Parent().NextSibling()): %v", cur)
                }
            }
        }
    }
}

// Regression test for multiple matching nodes in FindByPos (#76872).
export function test_cursor_find_by_pos_boundary(t: &testing::T) {
    const SRC = "package p; func foo(a int){}"
    let fset = token::new_file_set()
    let (f, _) = parser::parse_file(fset, "p.go", SRC, 0)
    let tok_file = fset.file(f.file_start)
    let inspect = inspector::new(([&ast::File]) { f })
    let d = assert_as<&ast::FuncDecl>(f.decls[0])
    let format = function(pos: token::Pos) -> string {
        let off = tok_file.offset(pos)
        return fmt::sprintf("...%s<<>>%s...", SRC[off - 1..<off], SRC[off..<off + 1])
    }
    for test in ([struct { pos: token::Pos, want: ast::Node }]) { struct { pos: token::Pos, want: ast::Node } { pos: d.type.params.opening, want: d.name }, struct { pos: token::Pos, want: ast::Node } { pos: d.body.pos(), want: d.type.params } } {
        let (cur, ok) = inspect.root().find_by_pos(test.pos, test.pos)
        if not ok {
            t.fatalf("FindByPos(%d) %s found nothing", test.pos, format(test.pos))
        }
        if cur.node() != test.want {
            t.errorf("FindByPos(%d) %s:\ngot  %T (%v)\nwant %T (%v)", test.pos, format(test.pos), cur.node(), cur.node(), test.want, test.want)
        }
    }
}

// Regression test for FuncDecl.Type irregularity in FindByPos (#75997).
export function test_cursor_find_by_pos(t: &testing::T) {
    const SRC = "package a; func (recv) method(params) (results) { body }"
    let fset = token::new_file_set()
    let (f, _) = parser::parse_file(fset, "a.go", SRC, 0)
    let tok_file = fset.file(f.file_start)
    let inspect = inspector::new(([&ast::File]) { f })
    let format = function(start: token::Pos, end: token::Pos) -> string {
        let start_offset = tok_file.offset(start)
        let end_offset = tok_file.offset(end)
        return fmt::sprintf("%s<<%s>>%s", SRC[..<start_offset], SRC[start_offset..<end_offset], SRC[end_offset..])
    }
    let d = assert_as<&ast::FuncDecl>(f.decls[0])
    for test in ([struct { start: token::Pos, end: token::Pos, want: ast::Node }]) { struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.pos(), end: d.end(), want: d }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.recv.pos(), end: d.recv.end(), want: d.recv }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.name.pos(), end: d.name.end(), want: d.name }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.params.pos(), end: d.type.params.end(), want: d.type.params }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.results.pos(), end: d.type.results.end(), want: d.type.results }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.body.pos(), end: d.body.end(), want: d.body }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.func, end: d.type.func + 4, want: d }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.recv.pos(), end: d.recv.pos() + 1, want: d.recv }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.recv.list[0].pos(), end: d.recv.list[0].pos() + 1, want: d.recv.list[0].type }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.name.pos(), end: d.name.pos() + 1, want: d.name }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.params.pos(), end: d.type.params.pos() + 1, want: d.type.params }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.params.list[0].pos(), end: d.type.params.list[0].pos() + 1, want: d.type.params.list[0].type }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.results.pos(), end: d.type.results.pos() + 1, want: d.type.results }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.type.results.list[0].pos(), end: d.type.results.list[0].pos() + 1, want: d.type.results.list[0].type }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.body.pos(), end: d.body.pos() + 1, want: d.body }, struct { start: token::Pos, end: token::Pos, want: ast::Node } { start: d.body.list[0].pos(), end: d.body.list[0].pos() + 1, want: assert_as<&ast::ExprStmt>(d.body.list[0]).x } } {
        let (cur, ok) = inspect.root().find_by_pos(test.start, test.end)
        if not ok or (cur.node() == nil) {
            t.errorf("%s: FindByPos failed", format(test.start, test.end))
            continue
        }
        let got = cur.node()
        if got != test.want {
            t.errorf("FindByPos:\ninput:\t%s\ngot:\t%s (%T)\nwant:\t%s (%T)", format(test.start, test.end), format(got.pos(), got.end()), got, format(test.want.pos(), test.want.end()), test.want)
        }
    }
}

export function test_cursor_go_string(t: &testing::T) {
    const SRC = "package a\nfunc f()\nfunc g() {\n\tprint(\"goodbye\")\n}\n"
    let fset = token::new_file_set()
    let (file, _) = parser::parse_file(fset, "a.go", SRC, 0)
    let root = inspector::new(([&ast::File]) { file }).root()
    let mutable cur_lit: inspector::Cursor = inspector::Cursor {}
    for cur in root.preorder((nil as (&ast::BasicLit))) {
        cur_lit = cur
    }
    let got = cur_lit.go_string()
    let want = "File.decls[1].(*ast.FuncDecl).body.list[0].(*ast.ExprStmt).x.(*ast.CallExpr).args[0].(*ast.BasicLit)"
    if got != want {
        t.errorf("GoString = %q, want %s", got, want)
    }
    if assert_as<&ast::BasicLit>(assert_as<&ast::CallExpr>(assert_as<&ast::ExprStmt>(assert_as<&ast::FuncDecl>(file.decls[1]).body.list[0]).x).args[0]) != cur_lit.node() {
        t.errorf("GoString path was inaccurate")
    }
}

function is_<T>(x: any) -> boolean {
    let (_, ok) = try_as<T>(x)
    return ok
}

// sliceTypes is a debugging helper that formats each slice element with %T.
function slice_types<T>(slice: [T]) -> string {
    let buf: strings::Builder = strings::Builder {}
    buf.write_byte('[')
    for (i, elem) in slice {
        if i > 0 {
            buf.write_byte(' ')
        }
        fmt::fprintf(&buf, "%T", elem)
    }
    buf.write_byte(']')
    return buf.string()
}

export function benchmark_inspect_calls(b: &testing::B) {
    let inspect = net_inspect
    let call_exprs = ([ast::Node]) { (nil as (&ast::CallExpr)) }
    b.run("Preorder", function(b_1: &testing::B) {
        let mutable ncalls: integer = 0
        while b_1.loop() {
            inspect.preorder(call_exprs, function(n: ast::Node) {
                _ = assert_as<&ast::CallExpr>(n)
                ncalls += 1
            })
        }
    })
    b.run("WithStack", function(b_2: &testing::B) {
        let mutable ncalls_1: integer = 0
        while b_2.loop() {
            inspect.with_stack(call_exprs, function(n_1: ast::Node, push: boolean, stack: [ast::Node]) -> boolean {
                _ = assert_as<&ast::CallExpr>(n_1)
                if push {
                    ncalls_1 += 1
                }
                return true
            })
        }
    })
    b.run("Cursor", function(b_3: &testing::B) {
        let mutable ncalls_2: integer = 0
        while b_3.loop() {
            for cur in inspect.root().preorder(call_exprs...) {
                _ = assert_as<&ast::CallExpr>(cur.node())
                ncalls_2 += 1
            }
        }
    })
    b.run("CursorEnclosing", function(b_4: &testing::B) {
        let mutable ncalls_3: integer = 0
        while b_4.loop() {
            for cur_1 in inspect.root().preorder(call_exprs...) {
                _ = assert_as<&ast::CallExpr>(cur_1.node())
                for _ in cur_1.enclosing() {
                }
                ncalls_3 += 1
            }
        }
    })
}

// This benchmark compares methods for finding a known node in a tree.
export function benchmark_cursor_find_node(b: &testing::B) {
    let root = net_inspect.root()
    let call_exprs = ([ast::Node]) { (nil as (&ast::CallExpr)) }
    let mutable needle: inspector::Cursor = inspector::Cursor {}
    {
        let mutable count = 0
        let mutable found = false
        for c in root.preorder(call_exprs...) {
            count += 1
            if (count >= 1000) and (iterlen(c.enclosing()) >= 6) {
                needle = c
                found = true
                break
            }
        }
        if not found {
            b.fatal("can't choose needle")
        }
    }
    b.reset_timer()
    b.run("Cursor.Preorder", function(b_1: &testing::B) {
        let needle_node = needle.node()
        while b_1.loop() {
            let mutable found_1: inspector::Cursor = inspector::Cursor {}
            for c_1 in root.preorder(call_exprs...) {
                if c_1.node() == needle_node {
                    found_1 = c_1
                    break
                }
            }
            if found_1 != needle {
                b_1.errorf("Preorder search failed: got %v, want %v", found_1, needle)
            }
        }
    })
    b.run("Cursor.FindNode", function(b_2: &testing::B) {
        while b_2.loop() {
            let (found_2, ok) = root.find_node(needle.node())
            if not ok or (found_2 != needle) {
                b_2.errorf("FindNode search failed: got %v, want %v", found_2, needle)
            }
        }
    })
    b.run("Cursor.FindByPos", function(b_3: &testing::B) {
        let needle_node_1 = needle.node()
        while b_3.loop() {
            let (found_3, ok_1) = root.find_by_pos(needle_node_1.pos(), needle_node_1.end())
            if not ok_1 or (found_3 != needle) {
                b_3.errorf("FindByPos search failed: got %v, want %v", found_3, needle)
            }
        }
    })
}

function iterlen<T>(seq: iter::Seq<T>) -> integer {
    let mutable len_1: integer = 0
    _ = len_1
    for _ in seq {
        len_1 += 1
    }
    return len_1
}

export function test_cursor_unparen(t: &testing::T) {
    const SRC = "package p; var _ = (((x)))+y"
    let fset = token::new_file_set()
    let (f, err) = parser::parse_file(fset, "p.go", SRC, 0)
    if err != nil {
        t.fatal(err)
    }
    let root = inspector::new(([&ast::File]) { f }).root()
    let mutable outer: inspector::Cursor = inspector::Cursor {}
    let mutable x: inspector::Cursor = inspector::Cursor {}
    let mutable y: inspector::Cursor = inspector::Cursor {}
    for cur in root.preorder((nil as (&ast::ParenExpr)), (nil as (&ast::Ident))) {
        when cur.node() is {
            &ast::ParenExpr => {
                if not outer.valid() {
                    outer = cur
                }
            }
            &ast::Ident as n => {
                when n.name is {
                    "x" => {
                        x = cur
                    }
                    "y" => {
                        y = cur
                    }
                }
            }
        }
    }
    {
        let got = outer.unparen()
        if got != x {
            t.errorf("outer.Unparen() = %v, want %v", got, x)
        }
    }
    {
        let got_1 = x.unparen()
        if got_1 != x {
            t.errorf("x.Unparen() = %v, want %v", got_1, x)
        }
    }
    {
        let got_2 = x.unparen_enclosing()
        if got_2 != outer {
            t.errorf("x.UnparenEnclosing() = %v, want %v", got_2, outer)
        }
    }
    {
        let got_3 = outer.unparen_enclosing()
        if got_3 != outer {
            t.errorf("outer.UnparenEnclosing() = %v, want %v", got_3, outer)
        }
    }
    {
        let got_4 = y.unparen_enclosing()
        if got_4 != y {
            t.errorf("y.UnparenEnclosing() = %v, want %v", got_4, y)
        }
    }
    {
        let (got_5, want) = (x.unparen_enclosing().parent_edge_kind(), edge::BINARY_EXPR_X)
        if got_5 != want {
            t.errorf("x.UnparenEnclosing().ParentEdgeKind() = %v, want %v", got_5, want)
        }
    }
}
