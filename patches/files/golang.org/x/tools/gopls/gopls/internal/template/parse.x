// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package template contains code for dealing with templates

module template

import bytes
import fmt
import io
import log
import regexp
import sort
import text.template
import text.template.parse
import "golang.org/x/tools/gopls/internal/file"
import "golang.org/x/tools/gopls/internal/protocol"

let lbraces = ("{{" as [byte])
let rbraces = ("}}" as [byte])

struct Parsed {
    buf: [byte],
    mapper: &protocol::Mapper,
    elided: [integer],
    tokens: [Token],
    named: [&template::Template],
    parse_err: Error,
    symbols: [Symbol],
    stack: [parse::Node],
}

// A token is a single {{...}}.
struct Token {
    start: integer,
    end: integer,
}

// set contains the Parse of all the template files
struct Set {
    files: {protocol::DocumentURI: &Parsed},
}

// parseSet returns the set of the snapshot's tmpl files
// (maybe cache these, but then avoiding import cycles needs code rearrangements)
//
// TODO(adonovan): why doesn't parseSet return an error?
function parse_set(tmpls: {protocol::DocumentURI: file::Handle}) -> &Set {
    let mutable all = ({protocol::DocumentURI: &Parsed})::new()
    for (uri, fh) in tmpls {
        let (buf, err) = fh.content()
        if err != nil {
            log::printf("failed to read %s (%v)", fh.uri().path(), err)
            continue
        }
        all[uri] = parse_buffer(uri, buf)
    }
    return &Set { files: all }
}

function parse_buffer(uri: protocol::DocumentURI, buf: [byte]) -> &Parsed {
    let mutable ans = &Parsed { buf: buf, mapper: protocol::new_mapper(uri, buf) }
    if buf.length() == 0 {
        return ans
    }
    ans.set_tokens()
    let (mutable t, mutable err) = template::new("").parse((ans.buf as string))
    if err != nil {
        let mutable funcs = template::FuncMap::new()
        while (t == nil) and (ans.parse_err == nil) {
            let matches = parse_err_r.find_string_submatch(err.error())
            if matches.length() == 2 {
                funcs[matches[1]] = function() -> any {
                    return nil
                }
                (t, err) = template::new("").funcs(funcs).parse((ans.buf as string))
                continue
            }
            ans.parse_err = err
            return ans
        }
    }
    ans.named = t.templates()
    for t_1 in ans.named {
        ans.stack = ans.stack.appending(t_1.tree.root)
        ans.find_symbols()
        if t_1.name() != "" {
            let (at, sz) = ans.find_literal_before((t_1.tree.root.pos as integer))
            let s = Symbol { start: at, len: sz, name: t_1.name(), kind: protocol::NAMESPACE, vardef: true }
            ans.symbols = ans.symbols.appending(s)
        }
    }
    sort::slice(ans.symbols, function(i: integer, j: integer) -> boolean {
        let (left, right) = (ans.symbols[i], ans.symbols[j])
        if left.start != right.start {
            return left.start < right.start
        }
        if left.vardef != right.vardef {
            return left.vardef
        }
        return left.kind < right.kind
    })
    return ans
}

// findLiteralBefore locates the first preceding string literal
// returning its offset and length in buf or (-1, 0) if there is none.
// Assume double-quoted string rather than backquoted string for now.
function (p: &Parsed).find_literal_before(pos: integer) -> (integer, integer) {
    let (mutable left, mutable right) = (-1, -1)
    {
        let mutable i = pos - 1
        while i >= 0 {
            if p.buf[i] != '"' {
                i -= 1
                continue
            }
            if right == -1 {
                right = i
                i -= 1
                continue
            }
            left = i
            break
            i -= 1
        }
    }
    if left == -1 {
        return (-1, 0)
    }
    return (left + 1, right - left - 1)
}

let parse_err_r = regexp::must_compile("template:.*function \"([^\"]+)\" not defined")

function (mutable p: &Parsed).set_tokens() {
    // InRaw and InString only occur inside an action (SeenLeft)
    const START = 0
    const IN_RAW = 1
    const IN_STRING = 2
    const SEEN_LEFT = 3
    let mutable state = START
    let mutable left: integer = 0
    let mutable old_state: integer = 0
    {
        let mutable n = 0
        while n < p.buf.length() {
            let c = p.buf[n]
            when state is {
                IN_RAW => {
                    if c == '`' {
                        state = old_state
                    }
                }
                IN_STRING => {
                    if (c == '"') and not is_escaped(p.buf[..<n]) {
                        state = old_state
                    }
                }
                SEEN_LEFT => {
                    if c == '`' {
                        old_state = state
                        state = IN_RAW
                        n += 1
                        continue
                    }
                    if c == '"' {
                        old_state = state
                        state = IN_STRING
                        n += 1
                        continue
                    }
                    if bytes::has_prefix(p.buf[n..], rbraces) {
                        let right = n + rbraces.length()
                        let tok = Token { start: left, end: right }
                        p.tokens = p.tokens.appending(tok)
                        state = START
                    }
                    if bytes::has_prefix(p.buf[n..], lbraces) {
                        p.elide_at(left)
                        left = n
                        n += lbraces.length() - 1
                    }
                }
                START => {
                    if bytes::has_prefix(p.buf[n..], lbraces) {
                        left = n
                        state = SEEN_LEFT
                        n += lbraces.length() - 1
                    }
                }
            }
            n += 1
        }
    }
    if state != START {
        p.elide_at(left)
    }
}

function (mutable p: &Parsed).elide_at(left: integer) {
    if p.elided == nil {
        p.buf = bytes::clone(p.buf)
    }
    for i in 0..<lbraces.length() {
        p.buf[left + i] = ' '
    }
    p.elided = p.elided.appending(left)
}

// isEscaped reports whether the byte after buf is escaped
function is_escaped(buf: [byte]) -> boolean {
    let mutable back_slashes = 0
    {
        let mutable j = buf.length() - 1
        while (j >= 0) and (buf[j] == '\\') {
            back_slashes += 1
            j -= 1
        }
    }
    return (back_slashes % 2) == 1
}

// lineRange returns the range for the entire specified (1-based) line.
function line_range(m: &protocol::Mapper, line: integer) -> (protocol::Range, Error) {
    let mutable posn = protocol::Position { line: ((line - 1) as uint32) }
    let (start, err) = m.position_offset(posn)
    if err != nil {
        return (protocol::Range {}, err)
    }
    posn.line += 1
    let mutable end = m.content.length()
    {
        let (offset, err_1) = m.position_offset(posn)
        if err_1 != nil {
            end = offset - "\n".length()
        }
    }
    return m.offset_range(start, end)
}

function (p: &Parsed).write_node(w: io::Writer, n: parse::Node) {
    let wr = WrNode { p: p, w: w }
    wr.write_node(n, "")
}

struct WrNode {
    p: &Parsed,
    w: io::Writer,
}

function (wr: WrNode).write_node(n: parse::Node, indent: string) {
    if n == nil {
        return
    }
    let at = function(pos: parse::Pos) -> string {
        let offset = (pos as integer)
        let (posn, err) = wr.p.mapper.offset_position(offset)
        if err != nil {
            return fmt::sprintf("<bad pos %d: %v>", pos, err)
        }
        return fmt::sprintf("(%d)%v:%v", pos, posn.line, posn.character)
    }
    when n is {
        &parse::ActionNode as x => {
            fmt::fprintf(wr.w, "%sActionNode at %s\n", indent, at(x.pos))
            wr.write_node(x.pipe, indent + ". ")
        }
        &parse::BoolNode as x => {
            fmt::fprintf(wr.w, "%sBoolNode at %s, %v\n", indent, at(x.pos), x.true_val)
        }
        &parse::BranchNode as x => {
            fmt::fprintf(wr.w, "%sBranchNode at %s\n", indent, at(x.pos))
            wr.write_node(x.pipe, indent + "Pipe. ")
            wr.write_node(x.list, indent + "List. ")
            wr.write_node(x.else_list, indent + "Else. ")
        }
        &parse::ChainNode as x => {
            fmt::fprintf(wr.w, "%sChainNode at %s, %v\n", indent, at(x.pos), x.field)
        }
        &parse::CommandNode as x => {
            fmt::fprintf(wr.w, "%sCommandNode at %s, %d children\n", indent, at(x.pos), x.args.length())
            for a in x.args {
                wr.write_node(a, indent + ". ")
            }
        }
        &parse::DotNode as x => {
            fmt::fprintf(wr.w, "%sDotNode at %s\n", indent, at(x.pos))
        }
        &parse::FieldNode as x => {
            fmt::fprintf(wr.w, "%sFieldNode at %s, %v\n", indent, at(x.pos), x.ident)
        }
        &parse::IdentifierNode as x => {
            fmt::fprintf(wr.w, "%sIdentifierNode at %s, %v\n", indent, at(x.pos), x.ident)
        }
        &parse::IfNode as x => {
            fmt::fprintf(wr.w, "%sIfNode at %s\n", indent, at(x.branch_node.pos))
            wr.write_node(&x.branch_node, indent + ". ")
        }
        &parse::ListNode as x => {
            if x == nil {
                return
            }
            fmt::fprintf(wr.w, "%sListNode at %s, %d children\n", indent, at(x.pos), x.nodes.length())
            for n_1 in x.nodes {
                wr.write_node(n_1, indent + ". ")
            }
        }
        &parse::NilNode as x => {
            fmt::fprintf(wr.w, "%sNilNode at %s\n", indent, at(x.pos))
        }
        &parse::NumberNode as x => {
            fmt::fprintf(wr.w, "%sNumberNode at %s, %s\n", indent, at(x.pos), x.text)
        }
        &parse::PipeNode as x => {
            if x == nil {
                return
            }
            fmt::fprintf(wr.w, "%sPipeNode at %s, %d vars, %d cmds, IsAssign:%v\n", indent, at(x.pos), x.decl.length(), x.cmds.length(), x.is_assign)
            for d in x.decl {
                wr.write_node(d, indent + "Decl. ")
            }
            for c in x.cmds {
                wr.write_node(c, indent + "Cmd. ")
            }
        }
        &parse::RangeNode as x => {
            fmt::fprintf(wr.w, "%sRangeNode at %s\n", indent, at(x.branch_node.pos))
            wr.write_node(&x.branch_node, indent + ". ")
        }
        &parse::StringNode as x => {
            fmt::fprintf(wr.w, "%sStringNode at %s, %s\n", indent, at(x.pos), x.quoted)
        }
        &parse::TemplateNode as x => {
            fmt::fprintf(wr.w, "%sTemplateNode at %s, %s\n", indent, at(x.pos), x.name)
            wr.write_node(x.pipe, indent + ". ")
        }
        &parse::TextNode as x => {
            fmt::fprintf(wr.w, "%sTextNode at %s, len %d\n", indent, at(x.pos), x.text.length())
        }
        &parse::VariableNode as x => {
            fmt::fprintf(wr.w, "%sVariableNode at %s, %v\n", indent, at(x.pos), x.ident)
        }
        &parse::WithNode as x => {
            fmt::fprintf(wr.w, "%sWithNode at %s\n", indent, at(x.branch_node.pos))
            wr.write_node(&x.branch_node, indent + ". ")
        }
    }
}
