// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/nodes.x
module syntax

import fmt

export interface Node {
    function pos() -> Pos
    function set_pos(_: Pos)
    private function a_node()
}

struct Node_inner {
    pos_field: Pos,
}

export function (n: &Node_inner).pos() -> Pos {
    return n.pos_field
}

export function (mutable n: &Node_inner).set_pos(pos: Pos) {
    n.pos_field = pos
}

function (&Node_inner).a_node() {
}

// package PkgName; DeclList[0], DeclList[1], ...
export struct File {
    export pragma: Pragma,
    export pkg_name: &Name,
    export decl_list: [Decl],
    export eof: Pos,
    export go_version: string,
    export is_x_file: boolean,
    export has_skipped_targets: boolean,
    node: Node_inner,
}

export function (self_recv: &File).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &File).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &File).a_node() {
    self_recv.node.a_node()
}

export function (f: &File).string() -> string {
    return fmt::sprintf("File{PkgName:%v, DeclList:%v}", f.pkg_name, f.decl_list)
}

export interface Decl extends Node {
    private function a_decl()
}

// Path
// LocalPkgName Path
export struct ImportDecl {
    export group: &Group,
    export pragma: Pragma,
    export local_pkg_name: &Name,
    export path: &BasicLit,
    decl: Decl_inner,
}

export function (self_recv: &ImportDecl).pos() -> Pos {
    return self_recv.decl.node.pos()
}

export function (self_recv: &ImportDecl).set_pos(pos: Pos) {
    self_recv.decl.node.set_pos(pos)
}

function (self_recv: &ImportDecl).a_decl() {
    self_recv.decl.a_decl()
}

function (self_recv: &ImportDecl).a_node() {
    self_recv.decl.node.a_node()
}

// NameList
// NameList      = Values
// NameList Type = Values
export struct ConstDecl {
    export group: &Group,
    export pragma: Pragma,
    export name_list: [&Name],
    export type: Expr,
    export values: Expr,
    decl: Decl_inner,
}

export function (self_recv: &ConstDecl).pos() -> Pos {
    return self_recv.decl.node.pos()
}

export function (self_recv: &ConstDecl).set_pos(pos: Pos) {
    self_recv.decl.node.set_pos(pos)
}

function (self_recv: &ConstDecl).a_decl() {
    self_recv.decl.a_decl()
}

function (self_recv: &ConstDecl).a_node() {
    self_recv.decl.node.a_node()
}

// Name Type
export struct TypeDecl {
    export group: &Group,
    export pragma: Pragma,
    export name: &Name,
    export t_param_list: [&Field],
    export alias: boolean,
    export type: Expr,
    decl: Decl_inner,
}

export function (self_recv: &TypeDecl).pos() -> Pos {
    return self_recv.decl.node.pos()
}

export function (self_recv: &TypeDecl).set_pos(pos: Pos) {
    self_recv.decl.node.set_pos(pos)
}

function (self_recv: &TypeDecl).a_decl() {
    self_recv.decl.a_decl()
}

function (self_recv: &TypeDecl).a_node() {
    self_recv.decl.node.a_node()
}

// NameList Type
// NameList Type = Values
// NameList      = Values
export struct VarDecl {
    export group: &Group,
    export pragma: Pragma,
    export name_list: [&Name],
    export type: Expr,
    export values: Expr,
    decl: Decl_inner,
}

export function (self_recv: &VarDecl).pos() -> Pos {
    return self_recv.decl.node.pos()
}

export function (self_recv: &VarDecl).set_pos(pos: Pos) {
    self_recv.decl.node.set_pos(pos)
}

function (self_recv: &VarDecl).a_decl() {
    self_recv.decl.a_decl()
}

function (self_recv: &VarDecl).a_node() {
    self_recv.decl.node.a_node()
}

// func          Name Type { Body }
// func          Name Type
// func Receiver Name Type { Body }
// func Receiver Name Type
export struct FuncDecl {
    export pragma: Pragma,
    export recv: &Field,
    export name: &Name,
    export t_param_list: [&Field],
    export type: &FuncType,
    export body: &BlockStmt,
    decl: Decl_inner,
}

export function (self_recv: &FuncDecl).pos() -> Pos {
    return self_recv.decl.node.pos()
}

export function (self_recv: &FuncDecl).set_pos(pos: Pos) {
    self_recv.decl.node.set_pos(pos)
}

function (self_recv: &FuncDecl).a_decl() {
    self_recv.decl.a_decl()
}

function (self_recv: &FuncDecl).a_node() {
    self_recv.decl.node.a_node()
}

export function (d: &FuncDecl).string() -> string {
    return fmt::sprintf("FuncDecl{Name:%v}", d.name)
}

export function (d: &TypeDecl).string() -> string {
    return fmt::sprintf("TypeDecl{Name:%v}", d.name)
}

export function (d: &VarDecl).string() -> string {
    return fmt::sprintf("FuncDecl{NameList:%v}", d.name_list)
}

struct Decl_inner {
    node: Node_inner,
}

export function (self_recv: &Decl_inner).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &Decl_inner).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &Decl_inner).a_node() {
    self_recv.node.a_node()
}

function (&Decl_inner).a_decl() {
}

// All declarations belonging to the same group point to the same Group node.
export struct Group {
    _: integer,
}

export function new_name(pos: Pos, value: string) -> &Name {
    let mutable n = &Name {}
    n.expr.node.pos_field = pos
    n.value = value
    return n
}

export const EXPORT_DEFAULT: uint8 = 0

export const EXPORT_PUBLIC: uint8 = 1

export const EXPORT_PRIVATE: uint8 = 2

export interface Expr extends Node, TypeInfo {
    private function a_expr()
}

// Placeholder for an expression that failed to parse
// correctly and where we can't provide a better node.
export struct BadExpr {
    expr: Expr_inner,
}

export function (self_recv: &BadExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &BadExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &BadExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &BadExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &BadExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &BadExpr).a_node() {
    self_recv.expr.node.a_node()
}

// Value
export struct Name {
    export value: string,
    export export_flag: uint8,
    export mutable: boolean,
    expr: Expr_inner,
}

export function (self_recv: &Name).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &Name).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &Name).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &Name).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &Name).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &Name).a_node() {
    self_recv.expr.node.a_node()
}

// Value
export struct BasicLit {
    export value: string,
    export kind: LitKind,
    export bad: boolean,
    expr: Expr_inner,
}

export function (self_recv: &BasicLit).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &BasicLit).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &BasicLit).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &BasicLit).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &BasicLit).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &BasicLit).a_node() {
    self_recv.expr.node.a_node()
}

// Type { ElemList[0], ElemList[1], ... }
export struct CompositeLit {
    export type: Expr,
    export elem_list: [Expr],
    export n_keys: integer,
    export rbrace: Pos,
    expr: Expr_inner,
}

export function (self_recv: &CompositeLit).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &CompositeLit).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &CompositeLit).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &CompositeLit).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &CompositeLit).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &CompositeLit).a_node() {
    self_recv.expr.node.a_node()
}

// Key: Value
export struct KeyValueExpr {
    export key: Expr,
    export value: Expr,
    expr: Expr_inner,
}

export function (self_recv: &KeyValueExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &KeyValueExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &KeyValueExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &KeyValueExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &KeyValueExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &KeyValueExpr).a_node() {
    self_recv.expr.node.a_node()
}

// func Type { Body }
export struct FuncLit {
    export type: &FuncType,
    export body: &BlockStmt,
    expr: Expr_inner,
}

export function (self_recv: &FuncLit).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &FuncLit).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &FuncLit).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &FuncLit).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &FuncLit).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &FuncLit).a_node() {
    self_recv.expr.node.a_node()
}

// (X)
export struct ParenExpr {
    export x: Expr,
    expr: Expr_inner,
}

export function (self_recv: &ParenExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &ParenExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &ParenExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &ParenExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &ParenExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &ParenExpr).a_node() {
    self_recv.expr.node.a_node()
}

// X.Sel
export struct SelectorExpr {
    export x: Expr,
    export sel: &Name,
    expr: Expr_inner,
}

export function (self_recv: &SelectorExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &SelectorExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &SelectorExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &SelectorExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &SelectorExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &SelectorExpr).a_node() {
    self_recv.expr.node.a_node()
}

// X[Index]
// X[T1, T2, ...] (with Ti = Index.(*ListExpr).ElemList[i])
export struct IndexExpr {
    export x: Expr,
    export index: Expr,
    expr: Expr_inner,
}

export function (self_recv: &IndexExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &IndexExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &IndexExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &IndexExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &IndexExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &IndexExpr).a_node() {
    self_recv.expr.node.a_node()
}

// X[Index[0] : Index[1] : Index[2]]
export struct SliceExpr {
    export x: Expr,
    export index: [Expr; 3],
    export full: boolean,
    expr: Expr_inner,
}

export function (self_recv: &SliceExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &SliceExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &SliceExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &SliceExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &SliceExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &SliceExpr).a_node() {
    self_recv.expr.node.a_node()
}

// X.(Type)
export struct AssertExpr {
    export x: Expr,
    export type: Expr,
    expr: Expr_inner,
}

export function (self_recv: &AssertExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &AssertExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &AssertExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &AssertExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &AssertExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &AssertExpr).a_node() {
    self_recv.expr.node.a_node()
}

// X.(type)
// Lhs := X.(type)
export struct TypeSwitchGuard {
    export lhs: &Name,
    export x: Expr,
    expr: Expr_inner,
}

export function (self_recv: &TypeSwitchGuard).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &TypeSwitchGuard).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &TypeSwitchGuard).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &TypeSwitchGuard).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &TypeSwitchGuard).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &TypeSwitchGuard).a_node() {
    self_recv.expr.node.a_node()
}

export struct Operation {
    export op: Operator,
    export x: Expr,
    export y: Expr,
    expr: Expr_inner,
}

export function (self_recv: &Operation).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &Operation).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &Operation).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &Operation).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &Operation).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &Operation).a_node() {
    self_recv.expr.node.a_node()
}

// Fun(ArgList[0], ArgList[1], ...)
export struct CallExpr {
    export fun: Expr,
    export arg_list: [Expr],
    export has_dots: boolean,
    expr: Expr_inner,
}

export function (self_recv: &CallExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &CallExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &CallExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &CallExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &CallExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &CallExpr).a_node() {
    self_recv.expr.node.a_node()
}

// ElemList[0], ElemList[1], ...
export struct ListExpr {
    export elem_list: [Expr],
    expr: Expr_inner,
}

export function (self_recv: &ListExpr).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &ListExpr).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &ListExpr).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &ListExpr).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &ListExpr).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &ListExpr).a_node() {
    self_recv.expr.node.a_node()
}

// [Len]Elem
export struct ArrayType {
    export len: Expr,
    export elem: Expr,
    expr: Expr_inner,
}

export function (self_recv: &ArrayType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &ArrayType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &ArrayType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &ArrayType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &ArrayType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &ArrayType).a_node() {
    self_recv.expr.node.a_node()
}

// []Elem
export struct SliceType {
    export elem: Expr,
    expr: Expr_inner,
}

export function (self_recv: &SliceType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &SliceType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &SliceType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &SliceType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &SliceType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &SliceType).a_node() {
    self_recv.expr.node.a_node()
}

// ...Elem
export struct DotsType {
    export elem: Expr,
    expr: Expr_inner,
}

export function (self_recv: &DotsType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &DotsType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &DotsType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &DotsType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &DotsType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &DotsType).a_node() {
    self_recv.expr.node.a_node()
}

// struct { FieldList[0] TagList[0]; FieldList[1] TagList[1]; ... }
export struct StructType {
    export field_list: [&Field],
    export tag_list: [&BasicLit],
    expr: Expr_inner,
}

export function (self_recv: &StructType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &StructType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &StructType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &StructType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &StructType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &StructType).a_node() {
    self_recv.expr.node.a_node()
}

// Name Type
// Type
export struct Field {
    export name: &Name,
    export type: Expr,
    node: Node_inner,
}

export function (self_recv: &Field).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &Field).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &Field).a_node() {
    self_recv.node.a_node()
}

// interface { MethodList[0]; MethodList[1]; ... }
export struct InterfaceType {
    export method_list: [&Field],
    expr: Expr_inner,
}

export function (self_recv: &InterfaceType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &InterfaceType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &InterfaceType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &InterfaceType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &InterfaceType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &InterfaceType).a_node() {
    self_recv.expr.node.a_node()
}

export struct FuncType {
    export param_list: [&Field],
    export result_list: [&Field],
    expr: Expr_inner,
}

export function (self_recv: &FuncType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &FuncType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &FuncType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &FuncType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &FuncType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &FuncType).a_node() {
    self_recv.expr.node.a_node()
}

// map[Key]Value
export struct MapType {
    export key: Expr,
    export value: Expr,
    expr: Expr_inner,
}

export function (self_recv: &MapType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &MapType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &MapType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &MapType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &MapType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &MapType).a_node() {
    self_recv.expr.node.a_node()
}

// chan Elem
// <-chan Elem
// chan<- Elem
export struct ChanType {
    export dir: ChanDir,
    export elem: Expr,
    expr: Expr_inner,
}

export function (self_recv: &ChanType).get_type_info() -> TypeAndValue {
    return self_recv.expr.type_and_value.get_type_info()
}

export function (self_recv: &ChanType).pos() -> Pos {
    return self_recv.expr.node.pos()
}

export function (self_recv: &ChanType).set_pos(pos: Pos) {
    self_recv.expr.node.set_pos(pos)
}

export function (self_recv: &ChanType).set_type_info(tv: TypeAndValue) {
    self_recv.expr.type_and_value.set_type_info(tv)
}

function (self_recv: &ChanType).a_expr() {
    self_recv.expr.a_expr()
}

function (self_recv: &ChanType).a_node() {
    self_recv.expr.node.a_node()
}

struct Expr_inner {
    node: Node_inner,
    type_and_value: TypeAndValue_inner,
}

export function (self_recv: &Expr_inner).get_type_info() -> TypeAndValue {
    return self_recv.type_and_value.get_type_info()
}

export function (self_recv: &Expr_inner).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &Expr_inner).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

export function (self_recv: &Expr_inner).set_type_info(tv: TypeAndValue) {
    self_recv.type_and_value.set_type_info(tv)
}

function (self_recv: &Expr_inner).a_node() {
    self_recv.node.a_node()
}

function (&Expr_inner).a_expr() {
}

export newtype ChanDir = uint

export const SEND_ONLY: ChanDir = 1

export const RECV_ONLY: ChanDir = 2

export interface Stmt extends Node {
    private function a_stmt()
}

export interface SimpleStmt extends Stmt {
    private function a_simple_stmt()
}

export struct EmptyStmt {
    simple_stmt: SimpleStmt_inner,
}

export function (self_recv: &EmptyStmt).pos() -> Pos {
    return self_recv.simple_stmt.stmt.node.pos()
}

export function (self_recv: &EmptyStmt).set_pos(pos: Pos) {
    self_recv.simple_stmt.stmt.node.set_pos(pos)
}

function (self_recv: &EmptyStmt).a_node() {
    self_recv.simple_stmt.stmt.node.a_node()
}

function (self_recv: EmptyStmt).a_simple_stmt() {
    self_recv.simple_stmt.a_simple_stmt()
}

function (self_recv: EmptyStmt).a_stmt() {
    self_recv.simple_stmt.stmt.a_stmt()
}

export struct LabeledStmt {
    export label: &Name,
    export stmt: Stmt,
    stmt_2: Stmt_inner,
}

export function (self_recv: &LabeledStmt).pos() -> Pos {
    return self_recv.stmt_2.node.pos()
}

export function (self_recv: &LabeledStmt).set_pos(pos: Pos) {
    self_recv.stmt_2.node.set_pos(pos)
}

function (self_recv: &LabeledStmt).a_node() {
    self_recv.stmt_2.node.a_node()
}

function (self_recv: LabeledStmt).a_stmt() {
    self_recv.stmt_2.a_stmt()
}

export struct BlockStmt {
    export list: [Stmt],
    export rbrace: Pos,
    stmt: Stmt_inner,
}

export function (self_recv: &BlockStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &BlockStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &BlockStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: BlockStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct ExprStmt {
    export x: Expr,
    simple_stmt: SimpleStmt_inner,
}

export function (self_recv: &ExprStmt).pos() -> Pos {
    return self_recv.simple_stmt.stmt.node.pos()
}

export function (self_recv: &ExprStmt).set_pos(pos: Pos) {
    self_recv.simple_stmt.stmt.node.set_pos(pos)
}

function (self_recv: &ExprStmt).a_node() {
    self_recv.simple_stmt.stmt.node.a_node()
}

function (self_recv: ExprStmt).a_simple_stmt() {
    self_recv.simple_stmt.a_simple_stmt()
}

function (self_recv: ExprStmt).a_stmt() {
    self_recv.simple_stmt.stmt.a_stmt()
}

export struct SendStmt {
    export chan: Expr,
    export value: Expr,
    simple_stmt: SimpleStmt_inner,
}

export function (self_recv: &SendStmt).pos() -> Pos {
    return self_recv.simple_stmt.stmt.node.pos()
}

export function (self_recv: &SendStmt).set_pos(pos: Pos) {
    self_recv.simple_stmt.stmt.node.set_pos(pos)
}

function (self_recv: &SendStmt).a_node() {
    self_recv.simple_stmt.stmt.node.a_node()
}

function (self_recv: SendStmt).a_simple_stmt() {
    self_recv.simple_stmt.a_simple_stmt()
}

function (self_recv: SendStmt).a_stmt() {
    self_recv.simple_stmt.stmt.a_stmt()
}

export struct DeclStmt {
    export decl_list: [Decl],
    stmt: Stmt_inner,
}

export function (self_recv: &DeclStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &DeclStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &DeclStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: DeclStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct AssignStmt {
    export op: Operator,
    export lhs: Expr,
    export rhs: Expr,
    simple_stmt: SimpleStmt_inner,
}

export function (self_recv: &AssignStmt).pos() -> Pos {
    return self_recv.simple_stmt.stmt.node.pos()
}

export function (self_recv: &AssignStmt).set_pos(pos: Pos) {
    self_recv.simple_stmt.stmt.node.set_pos(pos)
}

function (self_recv: &AssignStmt).a_node() {
    self_recv.simple_stmt.stmt.node.a_node()
}

function (self_recv: AssignStmt).a_simple_stmt() {
    self_recv.simple_stmt.a_simple_stmt()
}

function (self_recv: AssignStmt).a_stmt() {
    self_recv.simple_stmt.stmt.a_stmt()
}

export struct BranchStmt {
    export tok: Token_inner,
    export label: &Name,
    export target: Stmt,
    stmt: Stmt_inner,
}

export function (self_recv: &BranchStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &BranchStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &BranchStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: BranchStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct CallStmt {
    export tok: Token_inner,
    export call: Expr,
    export defer_at: Expr,
    stmt: Stmt_inner,
}

export function (self_recv: &CallStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &CallStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &CallStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: CallStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct ReturnStmt {
    export results: Expr,
    stmt: Stmt_inner,
}

export function (self_recv: &ReturnStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &ReturnStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &ReturnStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: ReturnStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct IfStmt {
    export init: SimpleStmt,
    export cond: Expr,
    export then: &BlockStmt,
    export else: Stmt,
    stmt: Stmt_inner,
}

export function (self_recv: &IfStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &IfStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &IfStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: IfStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct ForStmt {
    export init: SimpleStmt,
    export cond: Expr,
    export post: SimpleStmt,
    export body: &BlockStmt,
    stmt: Stmt_inner,
}

export function (self_recv: &ForStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &ForStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &ForStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: ForStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct SwitchStmt {
    export init: SimpleStmt,
    export tag: Expr,
    export body: [&CaseClause],
    export rbrace: Pos,
    stmt: Stmt_inner,
}

export function (self_recv: &SwitchStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &SwitchStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &SwitchStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: SwitchStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct SelectStmt {
    export body: [&CommClause],
    export rbrace: Pos,
    stmt: Stmt_inner,
}

export function (self_recv: &SelectStmt).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &SelectStmt).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &SelectStmt).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: SelectStmt).a_stmt() {
    self_recv.stmt.a_stmt()
}

export struct RangeClause {
    export lhs: Expr,
    export def: boolean,
    export x: Expr,
    simple_stmt: SimpleStmt_inner,
}

export function (self_recv: &RangeClause).pos() -> Pos {
    return self_recv.simple_stmt.stmt.node.pos()
}

export function (self_recv: &RangeClause).set_pos(pos: Pos) {
    self_recv.simple_stmt.stmt.node.set_pos(pos)
}

function (self_recv: &RangeClause).a_node() {
    self_recv.simple_stmt.stmt.node.a_node()
}

function (self_recv: RangeClause).a_simple_stmt() {
    self_recv.simple_stmt.a_simple_stmt()
}

function (self_recv: RangeClause).a_stmt() {
    self_recv.simple_stmt.stmt.a_stmt()
}

export struct CaseClause {
    export cases: Expr,
    export body: [Stmt],
    export colon: Pos,
    node: Node_inner,
}

export function (self_recv: &CaseClause).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &CaseClause).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &CaseClause).a_node() {
    self_recv.node.a_node()
}

export struct CommClause {
    export comm: SimpleStmt,
    export body: [Stmt],
    export colon: Pos,
    node: Node_inner,
}

export function (self_recv: &CommClause).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &CommClause).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &CommClause).a_node() {
    self_recv.node.a_node()
}

struct Stmt_inner {
    node: Node_inner,
}

export function (self_recv: &Stmt_inner).pos() -> Pos {
    return self_recv.node.pos()
}

export function (self_recv: &Stmt_inner).set_pos(pos: Pos) {
    self_recv.node.set_pos(pos)
}

function (self_recv: &Stmt_inner).a_node() {
    self_recv.node.a_node()
}

function (Stmt_inner).a_stmt() {
}

struct SimpleStmt_inner {
    stmt: Stmt_inner,
}

export function (self_recv: &SimpleStmt_inner).pos() -> Pos {
    return self_recv.stmt.node.pos()
}

export function (self_recv: &SimpleStmt_inner).set_pos(pos: Pos) {
    self_recv.stmt.node.set_pos(pos)
}

function (self_recv: &SimpleStmt_inner).a_node() {
    self_recv.stmt.node.a_node()
}

function (self_recv: SimpleStmt_inner).a_stmt() {
    self_recv.stmt.a_stmt()
}

function (SimpleStmt_inner).a_simple_stmt() {
}

// TODO(gri) Consider renaming to CommentPos, CommentPlacement, etc.
// Kind = Above doesn't make much sense.
export newtype CommentKind = uint

export const ABOVE: CommentKind = 0

export const BELOW: CommentKind = 1

export const LEFT: CommentKind = 2

export const RIGHT: CommentKind = 3

export struct Comment {
    export kind: CommentKind,
    export text: string,
    export next: &Comment,
}
