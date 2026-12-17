module s1008

import fmt
import x.ast
import x.constant
import x.token
import strings
import "honnef.co/go/tools/analysis/code"
import "honnef.co/go/tools/analysis/facts/generated"
import "honnef.co/go/tools/analysis/lint"
import "honnef.co/go/tools/analysis/report"
import "honnef.co/go/tools/pattern"
import "golang.org/x/tools/go/analysis"
import "golang.org/x/tools/go/analysis/passes/inspect"

export let sc_analyzer = lint::initialize_analyzer(&lint::Analyzer { analyzer: &analysis::Analyzer { name: "S1008", run: run, requires: ([&analysis::Analyzer]) { inspect::analyzer, generated::analyzer } }, doc: &lint::RawDocumentation { title: "Simplify returning boolean expression", before: "\nif <expr> {\n    return true\n}\nreturn false", after: "return <expr>", since: "2017.1", merge_if: lint::MERGE_IF_ANY } })

export let analyzer = sc_analyzer.analyzer

let check_if_return_q_if = pattern::must_parse("(IfStmt nil cond [(ReturnStmt [ret@(Builtin (Or \"true\" \"false\"))])] nil)")
let check_if_return_q_ret = pattern::must_parse("(ReturnStmt [ret@(Builtin (Or \"true\" \"false\"))])")

function run(pass: &analysis::Pass) -> (any, Error) {
    let mutable cm: ast::CommentMap = nil
    let fn = function(node: ast::Node) {
        {
            let (f, mutable ok) = try_as<&ast::File>(node)
            if ok {
                cm = ast::new_comment_map(pass.fset, f, f.comments)
                return
            }
        }
        let block = assert_as<&ast::BlockStmt>(node)
        let l = block.list.length()
        if l < 2 {
            return
        }
        let (n1, n2) = (block.list[l - 2], block.list[l - 1])
        if block.list.length() >= 3 {
            {
                let (_, mutable ok_1) = try_as<&ast::IfStmt>(block.list[l - 3])
                if ok_1 {
                    return
                }
            }
        }
        let (m1, mutable ok_2) = code::match(pass, check_if_return_q_if, n1)
        if not ok_2 {
            return
        }
        let (m2, _tmp) = code::match(pass, check_if_return_q_ret, n2)
        ok_2 = _tmp
        if not ok_2 {
            return
        }
        {
            let (op, mutable ok_3) = try_as<&ast::BinaryExpr>(m1.state["cond"])
            if ok_3 {
                when op.op is {
                    token::EQL | token::LSS | token::GTR | token::NEQ | token::LEQ | token::GEQ => {
                    }
                    _ => {
                        return
                    }
                }
            }
        }
        let ret1 = assert_as<&ast::Ident>(m1.state["ret"])
        let ret2 = assert_as<&ast::Ident>(m2.state["ret"])
        if ret1.name == ret2.name {
            return
        }
        let has_comments = function(n: ast::Node) -> boolean {
            let cmf = cm.filter(n)
            for (_, groups) in cmf {
                for group in groups {
                    for cmt in group.list {
                        if strings::has_prefix(cmt.text, "//@ diag") {
                            continue
                        }
                        return true
                    }
                }
            }
            return false
        }
        if has_comments(n1) or has_comments(n2) {
            return
        }
        let mutable cond = assert_as<ast::Expr>(m1.state["cond"])
        let orig_cond = cond
        if ret1.name == "false" {
            cond = negate(pass, cond)
        }
        report::report(pass, n1, fmt::sprintf("should use 'return %s' instead of 'if %s { return %s }; return %s'", report::render(pass, cond), report::render(pass, orig_cond), report::render(pass, ret1), report::render(pass, ret2)), report::filter_generated())
    }
    code::preorder(pass, fn, (nil as (&ast::File)), (nil as (&ast::BlockStmt)))
    return (nil, nil)
}

function negate(pass: &analysis::Pass, expr: ast::Expr) -> ast::Expr {
    when expr is {
        &ast::BinaryExpr as expr_1 => {
            let mutable out = *expr_1
            when expr_1.op is {
                token::EQL => {
                    out.op = token::NEQ
                }
                token::LSS => {
                    out.op = token::GEQ
                }
                token::GTR => {
                    {
                        let (call, ok) = try_as<&ast::CallExpr>(expr_1.x)
                        if ok and code::is_call_to_any(pass, call, "len", "cap", "copy") and code::is_integer_literal(pass, expr_1.y, constant::make_int64(0)) {
                            out.op = token::EQL
                        } else {
                            out.op = token::LEQ
                        }
                    }
                }
                token::NEQ => {
                    out.op = token::EQL
                }
                token::LEQ => {
                    out.op = token::GTR
                }
                token::GEQ => {
                    out.op = token::LSS
                }
            }
            return &out
        }
        &ast::Ident | &ast::CallExpr | &ast::IndexExpr | &ast::StarExpr as expr_1 => {
            return &ast::UnaryExpr { op: token::NOT, x: expr_1 }
        }
        &ast::UnaryExpr as expr_1 => {
            if expr_1.op == token::NOT {
                return expr_1.x
            }
            return &ast::UnaryExpr { op: token::NOT, x: expr_1 }
        }
        _ => {
            let expr_1 = expr
            return &ast::UnaryExpr { op: token::NOT, x: &ast::ParenExpr { x: expr_1 } }
        }
    }
}
