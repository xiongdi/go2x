// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package edge defines identifiers for each field of an ast.Node
// struct type that refers to another Node.

module edge

import fmt
import x.ast
import reflect

// A Kind describes a field of an [ast.Node] struct.
export newtype Kind = uint8

// String returns a description of the edge kind.
export function (k: Kind).string() -> string {
    if k == INVALID {
        return "<invalid>"
    }
    let info_1 = field_infos[k]
    return fmt::sprintf("%v.%s", info_1.node_type.elem().name(), info_1.name)
}

// NodeType returns the pointer-to-struct type of the ast.Node implementation.
export function (k: Kind).node_type() -> reflect::Type {
    return field_infos[k].node_type
}

// FieldName returns the name of the field.
export function (k: Kind).field_name() -> string {
    return field_infos[k].name
}

// FieldType returns the declared type of the field.
export function (k: Kind).field_type() -> reflect::Type {
    return field_infos[k].field_type
}

// Get returns the direct child of n identified by (k, idx).
// n's type must match k.NodeType().
// idx must be a valid slice index, or -1 for a non-slice.
export function (k: Kind).get(n: ast::Node, idx: integer) -> ast::Node {
    if k.node_type() != reflect::type_of(n) {
        panic(fmt::sprintf("%v.Get(%T): invalid node type", k, n))
    }
    let mutable v = reflect::value_of(n).elem().field(field_infos[k].index)
    if v.kind() == reflect::SLICE {
        v = v.index(idx)
    } else if idx != -1 {
        panic(fmt::sprintf("%v, Get(%T, %d): cannot index non-slice", v, n, idx))
    }
    let (out, _) = try_as<ast::Node>(v.interface())
    return out
}

// Each [Kind] is named Type_Field, where Type is the
// [ast.Node] struct type and Field is the name of the field
export const INVALID: Kind = 0
export const ARRAY_TYPE_ELT: Kind = 1
export const ARRAY_TYPE_LEN: Kind = 2
export const ASSIGN_STMT_LHS: Kind = 3
export const ASSIGN_STMT_RHS: Kind = 4
export const BINARY_EXPR_X: Kind = 5
export const BINARY_EXPR_Y: Kind = 6
export const BLOCK_STMT_LIST: Kind = 7
export const BRANCH_STMT_LABEL: Kind = 8
export const CALL_EXPR_ARGS: Kind = 9
export const CALL_EXPR_FUN: Kind = 10
export const CASE_CLAUSE_BODY: Kind = 11
export const CASE_CLAUSE_LIST: Kind = 12
export const CHAN_TYPE_VALUE: Kind = 13
export const COMM_CLAUSE_BODY: Kind = 14
export const COMM_CLAUSE_COMM: Kind = 15
export const COMMENT_GROUP_LIST: Kind = 16
export const COMPOSITE_LIT_ELTS: Kind = 17
export const COMPOSITE_LIT_TYPE: Kind = 18
export const DECL_STMT_DECL: Kind = 19
export const DEFER_STMT_CALL: Kind = 20
export const ELLIPSIS_ELT: Kind = 21
export const EXPR_STMT_X: Kind = 22
export const FIELD_LIST_LIST: Kind = 23
export const FIELD_COMMENT: Kind = 24
export const FIELD_DOC: Kind = 25
export const FIELD_NAMES: Kind = 26
export const FIELD_TAG: Kind = 27
export const FIELD_TYPE: Kind = 28
export const FILE_DECLS: Kind = 29
export const FILE_DOC: Kind = 30
export const FILE_NAME: Kind = 31
export const FOR_STMT_BODY: Kind = 32
export const FOR_STMT_COND: Kind = 33
export const FOR_STMT_INIT: Kind = 34
export const FOR_STMT_POST: Kind = 35
export const FUNC_DECL_BODY: Kind = 36
export const FUNC_DECL_DOC: Kind = 37
export const FUNC_DECL_NAME: Kind = 38
export const FUNC_DECL_RECV: Kind = 39
export const FUNC_DECL_TYPE: Kind = 40
export const FUNC_LIT_BODY: Kind = 41
export const FUNC_LIT_TYPE: Kind = 42
export const FUNC_TYPE_PARAMS: Kind = 43
export const FUNC_TYPE_RESULTS: Kind = 44
export const FUNC_TYPE_TYPE_PARAMS: Kind = 45
export const GEN_DECL_DOC: Kind = 46
export const GEN_DECL_SPECS: Kind = 47
export const GO_STMT_CALL: Kind = 48
export const IF_STMT_BODY: Kind = 49
export const IF_STMT_COND: Kind = 50
export const IF_STMT_ELSE: Kind = 51
export const IF_STMT_INIT: Kind = 52
export const IMPORT_SPEC_COMMENT: Kind = 53
export const IMPORT_SPEC_DOC: Kind = 54
export const IMPORT_SPEC_NAME: Kind = 55
export const IMPORT_SPEC_PATH: Kind = 56
export const INC_DEC_STMT_X: Kind = 57
export const INDEX_EXPR_INDEX: Kind = 58
export const INDEX_EXPR_X: Kind = 59
export const INDEX_LIST_EXPR_INDICES: Kind = 60
export const INDEX_LIST_EXPR_X: Kind = 61
export const INTERFACE_TYPE_METHODS: Kind = 62
export const KEY_VALUE_EXPR_KEY: Kind = 63
export const KEY_VALUE_EXPR_VALUE: Kind = 64
export const LABELED_STMT_LABEL: Kind = 65
export const LABELED_STMT_STMT: Kind = 66
export const MAP_TYPE_KEY: Kind = 67
export const MAP_TYPE_VALUE: Kind = 68
export const PAREN_EXPR_X: Kind = 69
export const RANGE_STMT_BODY: Kind = 70
export const RANGE_STMT_KEY: Kind = 71
export const RANGE_STMT_VALUE: Kind = 72
export const RANGE_STMT_X: Kind = 73
export const RETURN_STMT_RESULTS: Kind = 74
export const SELECT_STMT_BODY: Kind = 75
export const SELECTOR_EXPR_SEL: Kind = 76
export const SELECTOR_EXPR_X: Kind = 77
export const SEND_STMT_CHAN: Kind = 78
export const SEND_STMT_VALUE: Kind = 79
export const SLICE_EXPR_HIGH: Kind = 80
export const SLICE_EXPR_LOW: Kind = 81
export const SLICE_EXPR_MAX: Kind = 82
export const SLICE_EXPR_X: Kind = 83
export const STAR_EXPR_X: Kind = 84
export const STRUCT_TYPE_FIELDS: Kind = 85
export const SWITCH_STMT_BODY: Kind = 86
export const SWITCH_STMT_INIT: Kind = 87
export const SWITCH_STMT_TAG: Kind = 88
export const TYPE_ASSERT_EXPR_TYPE: Kind = 89
export const TYPE_ASSERT_EXPR_X: Kind = 90
export const TYPE_SPEC_COMMENT: Kind = 91
export const TYPE_SPEC_DOC: Kind = 92
export const TYPE_SPEC_NAME: Kind = 93
export const TYPE_SPEC_TYPE: Kind = 94
export const TYPE_SPEC_TYPE_PARAMS: Kind = 95
export const TYPE_SWITCH_STMT_ASSIGN: Kind = 96
export const TYPE_SWITCH_STMT_BODY: Kind = 97
export const TYPE_SWITCH_STMT_INIT: Kind = 98
export const UNARY_EXPR_X: Kind = 99
export const VALUE_SPEC_COMMENT: Kind = 100
export const VALUE_SPEC_DOC: Kind = 101
export const VALUE_SPEC_NAMES: Kind = 102
export const VALUE_SPEC_TYPE: Kind = 103
export const VALUE_SPEC_VALUES: Kind = 104
const MAX_KIND: Kind = 105

// Assert that the encoding fits in 7 bits,
// as the inspector relies on this.
// (We are currently at 104.)
let _ = ([struct {}; 1 << 7])::zero()[MAX_KIND]

struct FieldInfo {
    node_type: reflect::Type,
    name: string,
    index: integer,
    field_type: reflect::Type,
}

function info<N: ast::Node>(field_name: string) -> FieldInfo {
    let node_ptr_type = reflect::type_for<N>()
    let (f, ok) = node_ptr_type.elem().field_by_name(field_name)
    if not ok {
        panic(field_name)
    }
    return FieldInfo { node_type: node_ptr_type, name: field_name, index: f.index[0], field_type: f.type }
}

let field_infos = ([FieldInfo]) { INVALID: FieldInfo {}, ARRAY_TYPE_ELT: info<&ast::ArrayType>("elt"), ARRAY_TYPE_LEN: info<&ast::ArrayType>("len"), ASSIGN_STMT_LHS: info<&ast::AssignStmt>("lhs"), ASSIGN_STMT_RHS: info<&ast::AssignStmt>("rhs"), BINARY_EXPR_X: info<&ast::BinaryExpr>("x"), BINARY_EXPR_Y: info<&ast::BinaryExpr>("y"), BLOCK_STMT_LIST: info<&ast::BlockStmt>("list"), BRANCH_STMT_LABEL: info<&ast::BranchStmt>("label"), CALL_EXPR_ARGS: info<&ast::CallExpr>("args"), CALL_EXPR_FUN: info<&ast::CallExpr>("fun"), CASE_CLAUSE_BODY: info<&ast::CaseClause>("body"), CASE_CLAUSE_LIST: info<&ast::CaseClause>("list"), CHAN_TYPE_VALUE: info<&ast::ChanType>("value"), COMM_CLAUSE_BODY: info<&ast::CommClause>("body"), COMM_CLAUSE_COMM: info<&ast::CommClause>("comm"), COMMENT_GROUP_LIST: info<&ast::CommentGroup>("list"), COMPOSITE_LIT_ELTS: info<&ast::CompositeLit>("elts"), COMPOSITE_LIT_TYPE: info<&ast::CompositeLit>("type"), DECL_STMT_DECL: info<&ast::DeclStmt>("decl"), DEFER_STMT_CALL: info<&ast::DeferStmt>("call"), ELLIPSIS_ELT: info<&ast::Ellipsis>("elt"), EXPR_STMT_X: info<&ast::ExprStmt>("x"), FIELD_LIST_LIST: info<&ast::FieldList>("list"), FIELD_COMMENT: info<&ast::Field>("comment"), FIELD_DOC: info<&ast::Field>("doc"), FIELD_NAMES: info<&ast::Field>("names"), FIELD_TAG: info<&ast::Field>("tag"), FIELD_TYPE: info<&ast::Field>("type"), FILE_DECLS: info<&ast::File>("decls"), FILE_DOC: info<&ast::File>("doc"), FILE_NAME: info<&ast::File>("name"), FOR_STMT_BODY: info<&ast::ForStmt>("body"), FOR_STMT_COND: info<&ast::ForStmt>("cond"), FOR_STMT_INIT: info<&ast::ForStmt>("init"), FOR_STMT_POST: info<&ast::ForStmt>("post"), FUNC_DECL_BODY: info<&ast::FuncDecl>("body"), FUNC_DECL_DOC: info<&ast::FuncDecl>("doc"), FUNC_DECL_NAME: info<&ast::FuncDecl>("name"), FUNC_DECL_RECV: info<&ast::FuncDecl>("recv"), FUNC_DECL_TYPE: info<&ast::FuncDecl>("type"), FUNC_LIT_BODY: info<&ast::FuncLit>("body"), FUNC_LIT_TYPE: info<&ast::FuncLit>("type"), FUNC_TYPE_PARAMS: info<&ast::FuncType>("params"), FUNC_TYPE_RESULTS: info<&ast::FuncType>("results"), FUNC_TYPE_TYPE_PARAMS: info<&ast::FuncType>("type_params"), GEN_DECL_DOC: info<&ast::GenDecl>("doc"), GEN_DECL_SPECS: info<&ast::GenDecl>("specs"), GO_STMT_CALL: info<&ast::GoStmt>("call"), IF_STMT_BODY: info<&ast::IfStmt>("body"), IF_STMT_COND: info<&ast::IfStmt>("cond"), IF_STMT_ELSE: info<&ast::IfStmt>("else"), IF_STMT_INIT: info<&ast::IfStmt>("init"), IMPORT_SPEC_COMMENT: info<&ast::ImportSpec>("comment"), IMPORT_SPEC_DOC: info<&ast::ImportSpec>("doc"), IMPORT_SPEC_NAME: info<&ast::ImportSpec>("name"), IMPORT_SPEC_PATH: info<&ast::ImportSpec>("path"), INC_DEC_STMT_X: info<&ast::IncDecStmt>("x"), INDEX_EXPR_INDEX: info<&ast::IndexExpr>("index"), INDEX_EXPR_X: info<&ast::IndexExpr>("x"), INDEX_LIST_EXPR_INDICES: info<&ast::IndexListExpr>("indices"), INDEX_LIST_EXPR_X: info<&ast::IndexListExpr>("x"), INTERFACE_TYPE_METHODS: info<&ast::InterfaceType>("methods"), KEY_VALUE_EXPR_KEY: info<&ast::KeyValueExpr>("key"), KEY_VALUE_EXPR_VALUE: info<&ast::KeyValueExpr>("value"), LABELED_STMT_LABEL: info<&ast::LabeledStmt>("label"), LABELED_STMT_STMT: info<&ast::LabeledStmt>("stmt"), MAP_TYPE_KEY: info<&ast::MapType>("key"), MAP_TYPE_VALUE: info<&ast::MapType>("value"), PAREN_EXPR_X: info<&ast::ParenExpr>("x"), RANGE_STMT_BODY: info<&ast::RangeStmt>("body"), RANGE_STMT_KEY: info<&ast::RangeStmt>("key"), RANGE_STMT_VALUE: info<&ast::RangeStmt>("value"), RANGE_STMT_X: info<&ast::RangeStmt>("x"), RETURN_STMT_RESULTS: info<&ast::ReturnStmt>("results"), SELECT_STMT_BODY: info<&ast::SelectStmt>("body"), SELECTOR_EXPR_SEL: info<&ast::SelectorExpr>("sel"), SELECTOR_EXPR_X: info<&ast::SelectorExpr>("x"), SEND_STMT_CHAN: info<&ast::SendStmt>("chan"), SEND_STMT_VALUE: info<&ast::SendStmt>("value"), SLICE_EXPR_HIGH: info<&ast::SliceExpr>("high"), SLICE_EXPR_LOW: info<&ast::SliceExpr>("low"), SLICE_EXPR_MAX: info<&ast::SliceExpr>("max"), SLICE_EXPR_X: info<&ast::SliceExpr>("x"), STAR_EXPR_X: info<&ast::StarExpr>("x"), STRUCT_TYPE_FIELDS: info<&ast::StructType>("fields"), SWITCH_STMT_BODY: info<&ast::SwitchStmt>("body"), SWITCH_STMT_INIT: info<&ast::SwitchStmt>("init"), SWITCH_STMT_TAG: info<&ast::SwitchStmt>("tag"), TYPE_ASSERT_EXPR_TYPE: info<&ast::TypeAssertExpr>("type"), TYPE_ASSERT_EXPR_X: info<&ast::TypeAssertExpr>("x"), TYPE_SPEC_COMMENT: info<&ast::TypeSpec>("comment"), TYPE_SPEC_DOC: info<&ast::TypeSpec>("doc"), TYPE_SPEC_NAME: info<&ast::TypeSpec>("name"), TYPE_SPEC_TYPE: info<&ast::TypeSpec>("type"), TYPE_SPEC_TYPE_PARAMS: info<&ast::TypeSpec>("type_params"), TYPE_SWITCH_STMT_ASSIGN: info<&ast::TypeSwitchStmt>("assign"), TYPE_SWITCH_STMT_BODY: info<&ast::TypeSwitchStmt>("body"), TYPE_SWITCH_STMT_INIT: info<&ast::TypeSwitchStmt>("init"), UNARY_EXPR_X: info<&ast::UnaryExpr>("x"), VALUE_SPEC_COMMENT: info<&ast::ValueSpec>("comment"), VALUE_SPEC_DOC: info<&ast::ValueSpec>("doc"), VALUE_SPEC_NAMES: info<&ast::ValueSpec>("names"), VALUE_SPEC_TYPE: info<&ast::ValueSpec>("type"), VALUE_SPEC_VALUES: info<&ast::ValueSpec>("values") }
