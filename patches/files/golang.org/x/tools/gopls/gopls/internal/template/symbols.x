// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module template

import bytes
import context
import fmt
import text.template.parse
import "golang.org/x/tools/gopls/internal/cache"
import "golang.org/x/tools/gopls/internal/file"
import "golang.org/x/tools/gopls/internal/protocol"
import "golang.org/x/tools/internal/event"

// in local coordinates, to be translated to protocol.DocumentSymbol
struct Symbol {
    start: integer,
    len: integer,
    name: string,
    kind: protocol::SymbolKind,
    vardef: boolean,
}

function (s: Symbol).offsets() -> (integer, integer) {
    return (s.start, s.start + s.len)
}

export function (s: Symbol).string() -> string {
    return fmt::sprintf("{%d,%d,%s,%s,%v}", s.start, s.len, s.name, s.kind, s.vardef)
}

// for FieldNode or VariableNode (or ChainNode?)
function (p: &Parsed).fields(flds: [string], x: parse::Node) -> [Symbol] {
    let mutable ans = ([Symbol])::with_length(0)
    let mutable lookfor = ""
    when x is {
        &parse::FieldNode => {
            for f in flds {
                lookfor += "." + f
            }
        }
        &parse::VariableNode => {
            lookfor = flds[0]
            {
                let mutable i = 1
                while i < flds.length() {
                    lookfor += "." + flds[i]
                    i += 1
                }
            }
        }
        &parse::ChainNode => {
            for f_1 in flds {
                lookfor += "." + f_1
            }
        }
        _ => {
            event::log(context::background(), fmt::sprintf("%T unexpected in fields()", x))
            return nil
        }
    }
    if lookfor.length() == 0 {
        event::log(context::background(), fmt::sprintf("no strings in fields() %#v", x))
        return nil
    }
    let mutable starts_at = (x.position() as integer)
    let mutable ix = bytes::index(p.buf[starts_at..], (lookfor as [byte]))
    if (ix < 0) or (ix > lookfor.length()) {
        starts_at -= flds[0].length() + 1
        ix = bytes::index(p.buf[starts_at..], (lookfor as [byte]))
        if ix < 0 {
            return ans
        }
    }
    let mutable at = ix + starts_at
    for f_2 in flds {
        at += 1
        let mutable kind = protocol::METHOD
        if f_2[0] == '$' {
            kind = protocol::VARIABLE
        }
        let mutable sym = Symbol { name: f_2, kind: kind, start: at, len: f_2.length() }
        if (kind == protocol::VARIABLE) and (p.stack.length() > 1) {
            {
                let (pipe, ok) = try_as<&parse::PipeNode>(p.stack[p.stack.length() - 2])
                if ok {
                    for y in pipe.decl {
                        if x == y {
                            sym.vardef = true
                        }
                    }
                }
            }
        }
        ans = ans.appending(sym)
        at += f_2.length()
    }
    return ans
}

function (mutable p: &Parsed).find_symbols() {
    if p.stack.length() == 0 {
        return
    }
    let n = p.stack[p.stack.length() - 1]
    let pop = function() {
        p.stack = p.stack[..<p.stack.length() - 1]
    }
    if n == nil {
        pop()
        return
    }
    let nxt = function(nd: parse::Node) {
        p.stack = p.stack.appending(nd)
        p.find_symbols()
    }
    when n is {
        &parse::ActionNode as x => {
            nxt(x.pipe)
        }
        &parse::BoolNode as x => {
            let msg = fmt::sprintf("%v", x.true_val)
            p.symbols = p.symbols.appending(Symbol { start: (x.pos as integer), len: msg.length(), kind: protocol::BOOLEAN })
        }
        &parse::BranchNode as x => {
            nxt(x.pipe)
            nxt(x.list)
            nxt(x.else_list)
        }
        &parse::ChainNode as x => {
            p.symbols = p.symbols.extend(p.fields(x.field, x))
            nxt(x.node)
        }
        &parse::CommandNode as x => {
            for a in x.args {
                nxt(a)
            }
        }
        &parse::DotNode as x => {
            let sym = Symbol { name: "dot", kind: protocol::VARIABLE, start: (x.pos as integer), len: 1 }
            p.symbols = p.symbols.appending(sym)
        }
        &parse::FieldNode as x => {
            p.symbols = p.symbols.extend(p.fields(x.ident, x))
        }
        &parse::IdentifierNode as x => {
            let sym_1 = Symbol { name: x.ident, kind: protocol::FUNCTION, start: (x.pos as integer), len: x.ident.length() }
            p.symbols = p.symbols.appending(sym_1)
        }
        &parse::IfNode as x => {
            nxt(&x.branch_node)
        }
        &parse::ListNode as x => {
            if x != nil {
                for nd_1 in x.nodes {
                    nxt(nd_1)
                }
            }
        }
        &parse::NilNode as x => {
            let sym_2 = Symbol { name: "nil", kind: protocol::CONSTANT, start: (x.pos as integer), len: 3 }
            p.symbols = p.symbols.appending(sym_2)
        }
        &parse::NumberNode as x => {
            p.symbols = p.symbols.appending(Symbol { start: (x.pos as integer), len: x.text.length(), kind: protocol::NUMBER })
        }
        &parse::PipeNode as x => {
            if x == nil {
                return
            }
            for d in x.decl {
                nxt(d)
            }
            for c in x.cmds {
                nxt(c)
            }
        }
        &parse::RangeNode as x => {
            nxt(&x.branch_node)
        }
        &parse::StringNode as x => {
            p.symbols = p.symbols.appending(Symbol { start: (x.pos as integer), len: x.quoted.length(), kind: protocol::STRING })
        }
        &parse::TemplateNode as x => {
            p.symbols = p.symbols.appending(Symbol { name: x.name, kind: protocol::PACKAGE, start: (x.pos as integer) + "\"".length(), len: x.name.length() })
            nxt(x.pipe)
        }
        &parse::TextNode as x => {
            if (x.text.length() == 1) and (x.text[0] == '\n') {
                break
            }
            p.symbols = p.symbols.appending(Symbol { start: (x.pos as integer), len: x.text.length(), kind: protocol::CONSTANT })
        }
        &parse::VariableNode as x => {
            p.symbols = p.symbols.extend(p.fields(x.ident, x))
        }
        &parse::WithNode as x => {
            nxt(&x.branch_node)
        }
    }
    pop()
}

// DocumentSymbols returns a hierarchy of the symbols defined in a template file.
// (The hierarchy is flat. SymbolInformation might be better.)
export function document_symbols(snapshot: &cache::Snapshot, fh: file::Handle) -> ([protocol::DocumentSymbol], Error) {
    let (buf, err) = fh.content()
    if err != nil {
        return (nil, err)
    }
    let p = parse_buffer(fh.uri(), buf)
    if p.parse_err != nil {
        return (nil, p.parse_err)
    }
    let mutable ans: [protocol::DocumentSymbol] = nil
    for sym in p.symbols {
        if sym.kind == protocol::CONSTANT {
            continue
        }
        let mutable detail = fmt::sprint(sym.kind)
        if detail == "Namespace" {
            detail = "Template"
        }
        if sym.vardef {
            detail += "(def)"
        } else {
            detail += "(use)"
        }
        let (rng, err_1) = p.mapper.offset_range(sym.offsets())
        if err_1 != nil {
            return (nil, err_1)
        }
        ans = ans.appending(protocol::DocumentSymbol { name: sym.name, detail: detail, kind: sym.kind, range: rng, selection_range: rng })
    }
    return (ans, nil)
}
