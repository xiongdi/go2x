// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/text/template/exec.x
module template

import errors
import fmt
import internal.fmtsort
import io
import reflect
import runtime
import strings
import text.template.parse

// max_exec_depth specifies the maximum stack depth of templates within
// templates. This limit is only practically reached by accidentally
// recursive template invocations. This limit allows us to return
// an error instead of triggering a stack overflow.
let max_exec_depth = init_max_exec_depth()

function init_max_exec_depth() -> integer {
    if runtime::GOARCH == "wasm" {
        return 1000
    }
    return 100000
}

// State represents the state of an execution. It's not part of the
// template so that multiple executions of the same template
// can execute in parallel.
struct State {
    tmpl: &Template,
    wr: io::Writer,
    node: parse::Node,
    vars: [Variable],
    depth: integer,
}

// Variable holds the dynamic value of a variable such as $, $x etc.
struct Variable {
    name: string,
    value: reflect::Value,
}

// State.push pushes a new variable on the stack.
function (mutable s: &State).push(name: string, value: reflect::Value) {
    s.vars = s.vars.appending(Variable { name: name, value: value })
}

// State.mark returns the length of the variable stack.
function (s: &State).mark() -> integer {
    return s.vars.length()
}

// State.pop pops the variable stack up to the mark.
function (mutable s: &State).pop(mark: integer) {
    s.vars = s.vars[0..<mark]
}

// State.set_var overwrites the last declared variable with the given name.
// Used by variable assignments.
function (mutable s: &State).set_var(name: string, value: reflect::Value) {
    {
        let mutable i = s.mark() - 1
        while i >= 0 {
            if s.vars[i].name == name {
                s.vars[i].value = value
                return
            }
            i -= 1
        }
    }
    s.errorf("undefined variable: %s", name)
}

// State.set_top_var overwrites the top-nth variable on the stack. Used by range iterations.
function (mutable s: &State).set_top_var(n: integer, value: reflect::Value) {
    s.vars[s.vars.length() - n].value = value
}

// State.var_value returns the value of the named variable.
function (mutable s: &State).var_value(name: string) -> reflect::Value {
    {
        let mutable i = s.mark() - 1
        while i >= 0 {
            if s.vars[i].name == name {
                return s.vars[i].value
            }
            i -= 1
        }
    }
    s.errorf("undefined variable: %s", name)
    return zero
}

let mutable zero: reflect::Value

struct MissingValType {}

let missing_val = reflect::value_of(MissingValType {})

let missing_val_reflect_type = reflect::type_for<MissingValType>()

function is_missing(v: reflect::Value) -> boolean {
    return v.is_valid() and v.type() == missing_val_reflect_type
}

// State.at marks the state to be on node n, for error reporting.
function (mutable s: &State).at(node: parse::Node) {
    s.node = node
}

// double_percent returns the string with %'s replaced by %%, if necessary,
// so it can be used safely inside a Printf format string.
function double_percent(str: string) -> string {
    return strings::replace_all(str, "%", "%%")
}

// ExecError is the custom error type returned when Execute has an
// error evaluating its template. (If a write error occurs, the actual
// error is returned; it will not be of type ExecError.)
export struct ExecError {
    export name: string,
    export err: Error,
}

export function (e: ExecError).error() -> string {
    return e.err.error()
}

export function (e: ExecError).unwrap() -> Error {
    return e.err
}

// State.errorf records an ExecError and terminates processing.
function (mutable s: &State).errorf(mutable format: string, args: [any]...) {
    let name = double_percent(s.tmpl.name())
    if s.node == nil {
        format = fmt::sprintf("template: %s: %s", name, format)
    } else {
        let (location, context) = s.tmpl.tree.error_context(s.node)
        format = fmt::sprintf("template: %s: executing %q at <%s>: %s", location, name, double_percent(context), format)
    }
    panic(ExecError { name: s.tmpl.name(), err: fmt::errorf(format, args...) })
}

// WriteError is the wrapper type used internally when Execute has an
// error writing to its output. We strip the wrapper in errRecover.
// Note that this is not an implementation of error, so it cannot escape
// from the package as an error value.
struct WriteError {
    export err: Error,
}

function (s: &State).write_error(err: Error) {
    panic(WriteError { err: err })
}

// err_recover is the handler that turns panics into returns from the top
// level of Parse.
function err_recover(mutable errp: &Error) {
    let e = recover()
    if e != nil {
        when e is {
            runtime::ErrorValue => {
                panic(e)
            }
            WriteError as err => {
                *errp = err.err
            }
            ExecError as err => {
                *errp = err
            }
            _ => {
                panic(e)
            }
        }
    }
}

// Template.execute_template applies the template associated with t that has the given name
// to the specified data object and writes the output to wr.
// If an error occurs executing the template or writing its output,
// execution stops, but partial results may already have been written to
// the output writer.
// A template may be executed safely in parallel, although if parallel
// executions share a Writer the output may be interleaved.
export function (mutable t: &Template).execute_template(wr: io::Writer, name: string, data: any) -> Error {
    let mutable tmpl = t.lookup(name)
    if tmpl == nil {
        return fmt::errorf("template: no template %q associated with template %q", name, t.name_field)
    }
    return tmpl.execute(wr, data)
}

// Template.execute applies a parsed template to the specified data object,
// and writes the output to wr.
// If an error occurs executing the template or writing its output,
// execution stops, but partial results may already have been written to
// the output writer.
// A template may be executed safely in parallel, although if parallel
// executions share a Writer the output may be interleaved.
// If data is a `reflect::Value`, the template applies to the concrete
// value that the reflect.Value holds, as in `fmt::print`.
export function (mutable t: &Template).execute(wr: io::Writer, data: any) -> Error {
    return t.execute_inner(wr, data)
}

function (mutable t: &Template).execute_inner(wr: io::Writer, data: any) -> (mutable err: Error) {
    defer err_recover(&err)
    let (mutable value, ok) = try_as<reflect::Value>(data)
    if not ok {
        value = reflect::value_of(data)
    }
    let mutable state = &State { tmpl: t, wr: wr, vars: [Variable { name: "$", value: value }] }
    if t.tree == nil or t.tree.root == nil {
        state.errorf("%q is an incomplete or empty template", t.name())
    }
    state.walk(value, t.tree.root)
    return
}

// Template.defined_templates returns a string listing the defined templates,
// prefixed by the string "; defined templates are: ". If there are none,
// it returns the empty string. For generating an error message here
// and in [html/template].
export function (mutable t: &Template).defined_templates() -> string {
    if t.common == nil {
        return ""
    }
    let mutable b = strings::Builder {}
    t.common.mu_tmpl.r_lock()
    defer t.common.mu_tmpl.r_unlock()
    for (name, tmpl) in t.common.tmpl {
        if tmpl.tree == nil or tmpl.tree.root == nil {
            continue
        }
        if b.len() == 0 {
            b.write_string("; defined templates are: ")
        } else {
            b.write_string(", ")
        }
        fmt::fprintf(&b, "%q", name)
    }
    return b.string()
}

let walk_break = errors::new("break")

let walk_continue = errors::new("continue")

// Walk functions step through the major pieces of the template structure,
// generating output as they go.
function (mutable s: &State).walk(dot: reflect::Value, node: parse::Node) {
    s.at(node)
    {
        let node = node
        when node is {
            &parse::ActionNode as node => {
                let val = s.eval_pipeline(dot, node.pipe)
                if node.pipe.decl.length() == 0 {
                    s.print_value(node, val)
                }
            }
            &parse::BreakNode => {
                panic(walk_break)
            }
            &parse::CommentNode => {
            }
            &parse::ContinueNode => {
                panic(walk_continue)
            }
            &parse::IfNode as node => {
                s.walk_if_or_with(parse::NODE_IF, dot, node.branch_node.pipe, node.branch_node.list, node.branch_node.else_list)
            }
            &parse::ListNode as node => {
                for node in node.nodes {
                    s.walk(dot, node)
                }
            }
            &parse::RangeNode as node => {
                s.walk_range(dot, node)
            }
            &parse::TemplateNode as node => {
                s.walk_template(dot, node)
            }
            &parse::TextNode as node => {
                {
                    let (_, err) = s.wr.write(node.text)
                    if err != nil {
                        s.write_error(err)
                    }
                }
            }
            &parse::WithNode as node => {
                s.walk_if_or_with(parse::NODE_WITH, dot, node.branch_node.pipe, node.branch_node.list, node.branch_node.else_list)
            }
            _ => {
                s.errorf("unknown node: %s", node)
            }
        }
    }
}

// State.walk_if_or_with walks an 'if' or 'with' node. The two control structures
// are identical in behavior except that 'with' sets dot.
function (mutable s: &State).walk_if_or_with(typ: parse::NodeType, dot: reflect::Value, pipe: &parse::PipeNode, list: &parse::ListNode, else_list: &parse::ListNode) {
    defer s.pop(s.mark())
    let val = s.eval_pipeline(dot, pipe)
    let (truth, ok) = is_true_inner(indirect_interface(val))
    if not ok {
        s.errorf("if/with can't use %v", val)
    }
    if truth {
        if typ == parse::NODE_WITH {
            s.walk(val, list)
        } else {
            s.walk(dot, list)
        }
    } else if else_list != nil {
        s.walk(dot, else_list)
    }
}

// is_true reports whether the value is 'true', in the sense of not the zero of its type,
// and whether the value has a meaningful truth value. This is the definition of
// truth used by if and other such actions.
export function is_true(val: any) -> (boolean, boolean) {
    return is_true_inner(reflect::value_of(val))
}

function is_true_inner(val: reflect::Value) -> (boolean, boolean) {
    let mutable truth: boolean = false
    let ok: boolean = false
    if not val.is_valid() {
        return (false, true)
    }
    when val.kind() is {
        reflect::ARRAY | reflect::MAP | reflect::SLICE | reflect::STRING => {
            truth = val.len() > 0
        }
        reflect::BOOL => {
            truth = val.bool()
        }
        reflect::COMPLEX64 | reflect::COMPLEX128 => {
            truth = val.complex() != 0
        }
        reflect::CHAN | reflect::FUNC | reflect::POINTER | reflect::UNSAFE_POINTER | reflect::INTERFACE => {
            truth = not val.is_nil()
        }
        reflect::INT | reflect::INT8 | reflect::INT16 | reflect::INT32 | reflect::INT64 => {
            truth = val.int() != 0
        }
        reflect::FLOAT32 | reflect::FLOAT64 => {
            truth = val.float() != 0
        }
        reflect::UINT | reflect::UINT8 | reflect::UINT16 | reflect::UINT32 | reflect::UINT64 | reflect::UINTPTR => {
            truth = val.uint() != 0
        }
        reflect::STRUCT => {
            truth = true
        }
        _ => {
            return (truth, ok)
        }
    }
    return (truth, true)
}

function (mutable s: &State).walk_range(dot: reflect::Value, r: &parse::RangeNode) {
    s.at(r)
    defer function() {
        {
            let r = recover()
            if r != nil and r != walk_break {
                panic(r)
            }
        }
    }()
    defer s.pop(s.mark())
    let (val, _) = indirect(s.eval_pipeline(dot, r.branch_node.pipe))
    let mark = s.mark()
    let one_iteration = function(index: reflect::Value, elem: reflect::Value) {
        if r.branch_node.pipe.decl.length() > 0 {
            if r.branch_node.pipe.is_assign {
                if r.branch_node.pipe.decl.length() > 1 {
                    s.set_var(r.branch_node.pipe.decl[0].ident[0], index)
                } else {
                    s.set_var(r.branch_node.pipe.decl[0].ident[0], elem)
                }
            } else {
                s.set_top_var(1, elem)
            }
        }
        if r.branch_node.pipe.decl.length() > 1 {
            if r.branch_node.pipe.is_assign {
                s.set_var(r.branch_node.pipe.decl[1].ident[0], elem)
            } else {
                s.set_top_var(2, index)
            }
        }
        defer s.pop(mark)
        defer function() {
            {
                let r = recover()
                if r != nil and r != walk_continue {
                    panic(r)
                }
            }
        }()
        s.walk(elem, r.branch_node.list)
    }
    when val.kind() is {
        reflect::INT | reflect::INT8 | reflect::INT16 | reflect::INT32 | reflect::INT64 | reflect::UINT | reflect::UINT8 | reflect::UINT16 | reflect::UINT32 | reflect::UINT64 | reflect::UINTPTR => {
            if r.branch_node.pipe.decl.length() > 1 {
                s.errorf("can't use %v to iterate over more than one variable", val)
                break
            }
            let mutable run = false
            for v in val.seq() {
                run = true
                one_iteration(reflect::Value {}, v)
            }
            if not run {
                break
            }
            return
        }
        reflect::ARRAY | reflect::SLICE => {
            if val.len() == 0 {
                break
            }
            {
                let mutable i = 0
                while i < val.len() {
                    one_iteration(reflect::value_of(i), val.index(i))
                    i += 1
                }
            }
            return
        }
        reflect::MAP => {
            if val.len() == 0 {
                break
            }
            let om = fmtsort::sort(val)
            for m in om {
                one_iteration(m.key, m.value)
            }
            return
        }
        reflect::CHAN => {
            if val.is_nil() {
                break
            }
            if val.type().chan_dir() == reflect::SEND_DIR {
                s.errorf("range over send-only channel %v", val)
                break
            }
            let mutable i = 0
            loop {
                let (elem, ok) = val.recv()
                if not ok {
                    break
                }
                one_iteration(reflect::value_of(i), elem)
                i += 1
            }
            if i == 0 {
                break
            }
            return
        }
        reflect::INVALID => {
            break
        }
        reflect::FUNC => {
            if val.type().can_seq() {
                if r.branch_node.pipe.decl.length() > 1 {
                    s.errorf("can't use %v iterate over more than one variable", val)
                    break
                }
                let mutable run = false
                for v in val.seq() {
                    run = true
                    one_iteration(reflect::Value {}, v)
                }
                if not run {
                    break
                }
                return
            }
            if val.type().can_seq2() {
                let mutable run = false
                for (i, v) in val.seq2() {
                    run = true
                    if r.branch_node.pipe.decl.length() > 1 {
                        one_iteration(i, v)
                    } else {
                        one_iteration(reflect::Value {}, i)
                    }
                }
                if not run {
                    break
                }
                return
            }
            {
                s.errorf("range can't iterate over %v", val)
            }
        }
        _ => {
            s.errorf("range can't iterate over %v", val)
        }
    }
    if r.branch_node.else_list != nil {
        s.walk(dot, r.branch_node.else_list)
    }
}

function (mutable s: &State).walk_template(mutable dot: reflect::Value, t: &parse::TemplateNode) {
    s.at(t)
    let tmpl = s.tmpl.lookup(t.name)
    if tmpl == nil {
        s.errorf("template %q not defined", t.name)
    }
    if s.depth == max_exec_depth {
        s.errorf("exceeded maximum template depth (%v)", max_exec_depth)
    }
    dot = s.eval_pipeline(dot, t.pipe)
    let mutable new_state = *s
    new_state.depth += 1
    new_state.tmpl = tmpl
    new_state.vars = [Variable { name: "$", value: dot }]
    new_state.walk(dot, tmpl.tree.root)
}

// State.eval_pipeline returns the value acquired by evaluating a pipeline. If the
// pipeline has a variable declaration, the variable will be pushed on the
// stack. Callers should therefore pop the stack after they are finished
// executing commands depending on the pipeline value.
function (mutable s: &State).eval_pipeline(dot: reflect::Value, pipe: &parse::PipeNode) -> reflect::Value {
    let mutable value = reflect::Value {}
    if pipe == nil {
        return value
    }
    s.at(pipe)
    value = missing_val
    for cmd in pipe.cmds {
        value = s.eval_command(dot, cmd, value)
        if value.kind() == reflect::INTERFACE and value.type().num_method() == 0 {
            value = value.elem()
        }
    }
    for variable in pipe.decl {
        if pipe.is_assign {
            s.set_var(variable.ident[0], value)
        } else {
            s.push(variable.ident[0], value)
        }
    }
    return value
}

function (mutable s: &State).not_a_function(args: [parse::Node], final: reflect::Value) {
    if args.length() > 1 or not is_missing(final) {
        s.errorf("can't give argument to non-function %s", args[0])
    }
}

function (mutable s: &State).eval_command(dot: reflect::Value, cmd: &parse::CommandNode, final: reflect::Value) -> reflect::Value {
    let first_word = cmd.args[0]
    when first_word is {
        &parse::FieldNode as n => {
            return s.eval_field_node(dot, n, cmd.args, final)
        }
        &parse::ChainNode as n => {
            return s.eval_chain_node(dot, n, cmd.args, final)
        }
        &parse::IdentifierNode as n => {
            return s.eval_function(dot, n, cmd, cmd.args, final)
        }
        &parse::PipeNode as n => {
            s.not_a_function(cmd.args, final)
            return s.eval_pipeline(dot, n)
        }
        &parse::VariableNode as n => {
            return s.eval_variable_node(dot, n, cmd.args, final)
        }
    }
    s.at(first_word)
    s.not_a_function(cmd.args, final)
    when first_word is {
        &parse::BoolNode as word => {
            return reflect::value_of(word.true_val)
        }
        &parse::DotNode => {
            return dot
        }
        &parse::NilNode => {
            s.errorf("nil is not a command")
        }
        &parse::NumberNode as word => {
            return s.ideal_constant(word)
        }
        &parse::StringNode as word => {
            return reflect::value_of(word.text)
        }
    }
    s.errorf("can't evaluate command %q", first_word)
    panic("not reached")
}

// State.ideal_constant is called to return the value of a number in a context where
// we don't know the type. In that case, the syntax of the number tells us
// its type, and we use Go rules to resolve. Note there is no such thing as
// a uint ideal constant in this situation - the value must be of int type.
function (mutable s: &State).ideal_constant(constant: &parse::NumberNode) -> reflect::Value {
    s.at(constant)
    when {
        constant.is_complex => {
            return reflect::value_of(constant.complex128)
        }
        constant.is_float and not is_hex_int(constant.text) and not is_rune_int(constant.text) and strings::contains_any(constant.text, ".eEpP") => {
            return reflect::value_of(constant.float64)
        }
        constant.is_int => {
            let n = constant.int64 as integer
            if n as int64 != constant.int64 {
                s.errorf("%s overflows int", constant.text)
            }
            return reflect::value_of(n)
        }
        constant.is_uint => {
            s.errorf("%s overflows int", constant.text)
        }
    }
    return zero
}

function is_rune_int(s: string) -> boolean {
    return s.length() > 0 and s[0] == '\''
}

function is_hex_int(s: string) -> boolean {
    return s.length() > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X') and not strings::contains_any(s, "pP")
}

function (mutable s: &State).eval_field_node(dot: reflect::Value, field: &parse::FieldNode, args: [parse::Node], final: reflect::Value) -> reflect::Value {
    s.at(field)
    return s.eval_field_chain(dot, dot, field, field.ident, args, final)
}

function (mutable s: &State).eval_chain_node(dot: reflect::Value, chain: &parse::ChainNode, args: [parse::Node], final: reflect::Value) -> reflect::Value {
    s.at(chain)
    if chain.field.length() == 0 {
        s.errorf("internal error: no fields in evalChainNode")
    }
    if chain.node.type() == parse::NODE_NIL {
        s.errorf("indirection through explicit nil in %s", chain)
    }
    let pipe = s.eval_arg(dot, nil, chain.node)
    return s.eval_field_chain(dot, pipe, chain, chain.field, args, final)
}

function (mutable s: &State).eval_variable_node(dot: reflect::Value, variable: &parse::VariableNode, args: [parse::Node], final: reflect::Value) -> reflect::Value {
    s.at(variable)
    let value = s.var_value(variable.ident[0])
    if variable.ident.length() == 1 {
        s.not_a_function(args, final)
        return value
    }
    return s.eval_field_chain(dot, value, variable, variable.ident[1..], args, final)
}

// State.eval_field_chain evaluates .X.Y.Z possibly followed by arguments.
// dot is the environment in which to evaluate arguments, while
// receiver is the value being walked along the chain.
function (mutable s: &State).eval_field_chain(dot: reflect::Value, mutable receiver: reflect::Value, node: parse::Node, ident: [string], args: [parse::Node], final: reflect::Value) -> reflect::Value {
    let n = ident.length()
    {
        let mutable i = 0
        while i < n - 1 {
            receiver = s.eval_field(dot, ident[i], node, nil, missing_val, receiver)
            i += 1
        }
    }
    return s.eval_field(dot, ident[n - 1], node, args, final, receiver)
}

function (mutable s: &State).eval_function(dot: reflect::Value, node: &parse::IdentifierNode, cmd: parse::Node, args: [parse::Node], final: reflect::Value) -> reflect::Value {
    s.at(node)
    let name = node.ident
    let (func_val, is_builtin, ok) = find_function(name, s.tmpl)
    if not ok {
        s.errorf("%q is not a defined function", name)
    }
    return s.eval_call(dot, func_val, is_builtin, cmd, name, args, final)
}

// go_field_to_snake maps Go-style CamelCase template field/method names to
// X snake_case names, so Go templates translated without rewriting field
// references keep working against X structs.
function go_field_to_snake(name: string) -> string {
    let mutable b = strings::Builder {}
    let mutable prev_lower_or_digit = false
    for i in 0..<name.length() {
        let c = name[i]
        if 'A' <= c and c <= 'Z' {
            let next_lower = i + 1 < name.length() and ('a' <= name[i + 1] and name[i + 1] <= 'z')
            if i > 0 and (prev_lower_or_digit or next_lower) {
                b.write_byte('_')
            }
            b.write_byte(c - 'A' + 'a')
            prev_lower_or_digit = false
        } else {
            b.write_byte(c)
            prev_lower_or_digit = ('a' <= c and c <= 'z') or ('0' <= c and c <= '9')
        }
    }
    return b.string()
}

// State.eval_field evaluates an expression like (.Field) or (.Field arg1 arg2).
// The 'final' argument represents the return value from the preceding
// value of the pipeline, if any.
function (mutable s: &State).eval_field(dot: reflect::Value, field_name: string, node: parse::Node, args: [parse::Node], final: reflect::Value, mutable receiver: reflect::Value) -> reflect::Value {
    if not receiver.is_valid() {
        if s.tmpl.common.option.missing_key == MAP_ERROR {
            s.errorf("nil data; no entry for key %q", field_name)
        }
        return zero
    }
    let typ = receiver.type()
    let (_re_0_0, is_nil) = indirect(receiver)
    receiver = _re_0_0
    if receiver.kind() == reflect::INTERFACE and is_nil {
        s.errorf("nil pointer evaluating %s.%s", typ, field_name)
        return zero
    }
    let mutable ptr = receiver
    if ptr.kind() != reflect::INTERFACE and ptr.kind() != reflect::POINTER and ptr.can_addr() {
        ptr = ptr.addr()
    }
    let snake_name = go_field_to_snake(field_name)
    {
        let mutable method = ptr.method_by_name(field_name)
        if not method.is_valid() and snake_name != field_name {
            method = ptr.method_by_name(snake_name)
        }
        if method.is_valid() {
            return s.eval_call(dot, method, false, node, field_name, args, final)
        }
    }
    let has_args = args.length() > 1 or not is_missing(final)
    when receiver.kind() is {
        reflect::STRUCT => {
            let (mutable t_field, mutable ok) = receiver.type().field_by_name(field_name)
            if not ok and snake_name != field_name {
                (t_field, ok) = receiver.type().field_by_name(snake_name)
            }
            if ok {
                let (field, err) = receiver.field_by_index_err(t_field.index)
                if not t_field.is_exported() {
                    s.errorf("%s is an unexported field of struct type %s", field_name, typ)
                }
                if err != nil {
                    s.errorf("%v", err)
                }
                if has_args {
                    s.errorf("%s has arguments but cannot be invoked as function", field_name)
                }
                return field
            }
        }
        reflect::MAP => {
            let name_val = reflect::value_of(field_name)
            if name_val.type().assignable_to(receiver.type().key()) {
                if has_args {
                    s.errorf("%s is not a method but has arguments", field_name)
                }
                let mutable result = receiver.map_index(name_val)
                if not result.is_valid() {
                    when s.tmpl.common.option.missing_key is {
                        MAP_INVALID => {
                        }
                        MAP_ZERO_VALUE => {
                            result = reflect::zero(receiver.type().elem())
                        }
                        MAP_ERROR => {
                            s.errorf("map has no entry for key %q", field_name)
                        }
                    }
                }
                return result
            }
        }
        reflect::POINTER => {
            let etyp = receiver.type().elem()
            if etyp.kind() == reflect::STRUCT {
                {
                    let (_, mutable ok) = etyp.field_by_name(field_name)
                    if not ok and snake_name != field_name {
                        (_, ok) = etyp.field_by_name(snake_name)
                    }
                    if not ok {
                        break
                    }
                }
            }
            if is_nil {
                s.errorf("nil pointer evaluating %s.%s", typ, field_name)
            }
        }
    }
    s.errorf("can't evaluate field %s in type %s", field_name, typ)
    panic("not reached")
}

let error_type = reflect::type_for<Error>()

let fmt_stringer_type = reflect::type_for<fmt::Stringer>()

let reflect_value_type = reflect::type_for<reflect::Value>()

// State.eval_call executes a function or method call. If it's a method, fun already has the receiver bound, so
// it looks just like a function call. The arg list, if non-nil, includes (in the manner of the shell), arg[0]
// as the function itself.
function (mutable s: &State).eval_call(dot: reflect::Value, mutable fun: reflect::Value, is_builtin: boolean, node: parse::Node, name: string, mutable args: [parse::Node], final: reflect::Value) -> reflect::Value {
    if args != nil {
        args = args[1..]
    }
    let typ = fun.type()
    let mutable num_in = args.length()
    if not is_missing(final) {
        num_in += 1
    }
    let mutable num_fixed = args.length()
    if typ.is_variadic() {
        num_fixed = typ.num_in() - 1
        if num_in < num_fixed {
            s.errorf("wrong number of args for %s: want at least %d got %d", name, typ.num_in() - 1, args.length())
        }
    } else if num_in != typ.num_in() {
        s.errorf("wrong number of args for %s: want %d got %d", name, typ.num_in(), num_in)
    }
    {
        let err = good_func(name, typ)
        if err != nil {
            s.errorf("%v", err)
        }
    }
    let unwrap = function(mutable v: reflect::Value) -> reflect::Value {
        if v.type() == reflect_value_type {
            v = assert_as<reflect::Value>(v.interface())
        }
        return v
    }
    if is_builtin and (name == "and" or name == "or") {
        let arg_type = typ.in(0)
        let mutable v = reflect::Value {}
        for arg in args {
            v = assert_as<reflect::Value>(s.eval_arg(dot, arg_type, arg).interface())
            if truth(v) == (name == "or") {
                return v
            }
        }
        if not final.equal(missing_val) {
            v = unwrap(s.validate_type(final, arg_type))
        }
        return v
    }
    let mutable argv = ([reflect::Value])::with_length(num_in)
    let mutable i = 0
    while i < num_fixed and i < args.length() {
        argv[i] = s.eval_arg(dot, typ.in(i), args[i])
        i += 1
    }
    if typ.is_variadic() {
        let arg_type = typ.in(typ.num_in() - 1).elem()
        while i < args.length() {
            argv[i] = s.eval_arg(dot, arg_type, args[i])
            i += 1
        }
    }
    if not is_missing(final) {
        let mutable t = typ.in(typ.num_in() - 1)
        if typ.is_variadic() {
            if num_in - 1 < num_fixed {
                t = typ.in(num_in - 1)
            } else {
                t = t.elem()
            }
        }
        argv[i] = s.validate_type(final, t)
    }
    if is_builtin and name == "call" {
        let mutable callee_name: string = ""
        if args.length() == 0 {
            callee_name = final.string()
        } else {
            callee_name = args[0].string()
        }
        argv = ([reflect::Value]) { reflect::value_of(callee_name) }.extend(argv)
        fun = reflect::value_of(call)
    }
    let (v, err) = safe_call(fun, argv)
    if err != nil {
        s.at(node)
        s.errorf("error calling %s: %w", name, err)
    }
    return unwrap(v)
}

// can_be_nil reports whether an untyped nil can be assigned to the type. See reflect.Zero.
function can_be_nil(typ: reflect::Type) -> boolean {
    when typ.kind() is {
        reflect::CHAN | reflect::FUNC | reflect::INTERFACE | reflect::MAP | reflect::POINTER | reflect::SLICE => {
            return true
        }
        reflect::STRUCT => {
            return typ == reflect_value_type
        }
    }
    return false
}

// State.validate_type guarantees that the value is valid and assignable to the type.
function (mutable s: &State).validate_type(mutable value: reflect::Value, typ: reflect::Type) -> reflect::Value {
    if not value.is_valid() {
        if typ == nil {
            return reflect::value_of(nil)
        }
        if can_be_nil(typ) {
            return reflect::zero(typ)
        }
        s.errorf("invalid value; expected %s", typ)
    }
    if typ == reflect_value_type and value.type() != typ {
        return reflect::value_of(value)
    }
    if typ != nil and not value.type().assignable_to(typ) {
        if value.kind() == reflect::INTERFACE and not value.is_nil() {
            value = value.elem()
            if value.type().assignable_to(typ) {
                return value
            }
        }
        when {
            value.kind() == reflect::POINTER and value.type().elem().assignable_to(typ) => {
                value = value.elem()
                if not value.is_valid() {
                    s.errorf("dereference of nil pointer of type %s", typ)
                }
            }
            reflect::pointer_to(value.type()).assignable_to(typ) and value.can_addr() => {
                value = value.addr()
            }
            _ => {
                s.errorf("wrong type for value; expected %s; got %s", typ, value.type())
            }
        }
    }
    return value
}

function (mutable s: &State).eval_arg(dot: reflect::Value, typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    when n is {
        &parse::DotNode => {
            return s.validate_type(dot, typ)
        }
        &parse::NilNode => {
            if can_be_nil(typ) {
                return reflect::zero(typ)
            }
            s.errorf("cannot assign nil to %s", typ)
        }
        &parse::FieldNode as arg => {
            return s.validate_type(s.eval_field_node(dot, arg, [n], missing_val), typ)
        }
        &parse::VariableNode as arg => {
            return s.validate_type(s.eval_variable_node(dot, arg, nil, missing_val), typ)
        }
        &parse::PipeNode as arg => {
            return s.validate_type(s.eval_pipeline(dot, arg), typ)
        }
        &parse::IdentifierNode as arg => {
            return s.validate_type(s.eval_function(dot, arg, arg, nil, missing_val), typ)
        }
        &parse::ChainNode as arg => {
            return s.validate_type(s.eval_chain_node(dot, arg, nil, missing_val), typ)
        }
    }
    when typ.kind() is {
        reflect::BOOL => {
            return s.eval_bool(typ, n)
        }
        reflect::COMPLEX64 | reflect::COMPLEX128 => {
            return s.eval_complex(typ, n)
        }
        reflect::FLOAT32 | reflect::FLOAT64 => {
            return s.eval_float(typ, n)
        }
        reflect::INT | reflect::INT8 | reflect::INT16 | reflect::INT32 | reflect::INT64 => {
            return s.eval_integer(typ, n)
        }
        reflect::INTERFACE => {
            if typ.num_method() == 0 {
                return s.eval_empty_interface(dot, n)
            }
        }
        reflect::STRUCT => {
            if typ == reflect_value_type {
                return reflect::value_of(s.eval_empty_interface(dot, n))
            }
        }
        reflect::STRING => {
            return s.eval_string(typ, n)
        }
        reflect::UINT | reflect::UINT8 | reflect::UINT16 | reflect::UINT32 | reflect::UINT64 | reflect::UINTPTR => {
            return s.eval_unsigned_integer(typ, n)
        }
    }
    s.errorf("can't handle %s for arg of type %s", n, typ)
    panic("not reached")
}

function (mutable s: &State).eval_bool(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    {
        let (n, ok) = try_as<&parse::BoolNode>(n)
        if ok {
            let value = reflect::new(typ).elem()
            value.set_bool(n.true_val)
            return value
        }
    }
    s.errorf("expected bool; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_string(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    {
        let (n, ok) = try_as<&parse::StringNode>(n)
        if ok {
            let value = reflect::new(typ).elem()
            value.set_string(n.text)
            return value
        }
    }
    s.errorf("expected string; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_integer(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    {
        let (n, ok) = try_as<&parse::NumberNode>(n)
        if ok and n.is_int {
            let value = reflect::new(typ).elem()
            value.set_int(n.int64)
            return value
        }
    }
    s.errorf("expected integer; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_unsigned_integer(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    {
        let (n, ok) = try_as<&parse::NumberNode>(n)
        if ok and n.is_uint {
            let value = reflect::new(typ).elem()
            value.set_uint(n.uint64)
            return value
        }
    }
    s.errorf("expected unsigned integer; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_float(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    s.at(n)
    {
        let (n, ok) = try_as<&parse::NumberNode>(n)
        if ok and n.is_float {
            let value = reflect::new(typ).elem()
            value.set_float(n.float64)
            return value
        }
    }
    s.errorf("expected float; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_complex(typ: reflect::Type, n: parse::Node) -> reflect::Value {
    {
        let (n, ok) = try_as<&parse::NumberNode>(n)
        if ok and n.is_complex {
            let value = reflect::new(typ).elem()
            value.set_complex(n.complex128)
            return value
        }
    }
    s.errorf("expected complex; found %s", n)
    panic("not reached")
}

function (mutable s: &State).eval_empty_interface(dot: reflect::Value, n: parse::Node) -> reflect::Value {
    s.at(n)
    when n is {
        &parse::BoolNode as n => {
            return reflect::value_of(n.true_val)
        }
        &parse::DotNode => {
            return dot
        }
        &parse::FieldNode as n => {
            return s.eval_field_node(dot, n, nil, missing_val)
        }
        &parse::IdentifierNode as n => {
            return s.eval_function(dot, n, n, nil, missing_val)
        }
        &parse::NilNode => {
            s.errorf("evalEmptyInterface: nil (can't happen)")
        }
        &parse::NumberNode as n => {
            return s.ideal_constant(n)
        }
        &parse::StringNode as n => {
            return reflect::value_of(n.text)
        }
        &parse::VariableNode as n => {
            return s.eval_variable_node(dot, n, nil, missing_val)
        }
        &parse::PipeNode as n => {
            return s.eval_pipeline(dot, n)
        }
    }
    s.errorf("can't handle assignment of %s to empty interface argument", n)
    panic("not reached")
}

// indirect returns the item at the end of indirection, and a bool to indicate
// if it's nil. If the returned bool is true, the returned value's kind will be
// either a pointer or interface.
function indirect(mutable v: reflect::Value) -> (reflect::Value, boolean) {
    while v.kind() == reflect::POINTER or v.kind() == reflect::INTERFACE {
        if v.is_nil() {
            return (v, true)
        }
        v = v.elem()
    }
    return (v, false)
}

// indirect_interface returns the concrete value in an interface value,
// or else the zero reflect.Value.
// That is, if v represents the interface value x, the result is the same as reflect.ValueOf(x):
// the fact that x was an interface value is forgotten.
function indirect_interface(v: reflect::Value) -> reflect::Value {
    if v.kind() != reflect::INTERFACE {
        return v
    }
    if v.is_nil() {
        return reflect::Value {}
    }
    return v.elem()
}

// State.print_value writes the textual representation of the value to the output of
// the template.
function (mutable s: &State).print_value(n: parse::Node, v: reflect::Value) {
    s.at(n)
    let (iface, ok) = printable_value(v)
    if not ok {
        s.errorf("can't print %s of type %s", n, v.type())
    }
    let (_, err) = fmt::fprint(s.wr, iface)
    if err != nil {
        s.write_error(err)
    }
}

// printable_value returns the, possibly indirected, interface value inside v that
// is best for a call to formatted printer.
function printable_value(mutable v: reflect::Value) -> (any, boolean) {
    if v.kind() == reflect::POINTER {
        (v, _) = indirect(v)
    }
    if not v.is_valid() {
        return ("<no value>", true)
    }
    if not v.type().implements(error_type) and not v.type().implements(fmt_stringer_type) {
        if v.can_addr() and (reflect::pointer_to(v.type()).implements(error_type) or reflect::pointer_to(v.type()).implements(fmt_stringer_type)) {
            v = v.addr()
        } else {
            when v.kind() is {
                reflect::CHAN | reflect::FUNC => {
                    return (nil, false)
                }
            }
        }
    }
    return (v.interface(), true)
}
