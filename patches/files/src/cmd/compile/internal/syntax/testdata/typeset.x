// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file contains test cases for typeset-only constraint elements.

module p

type _<_: t> = t
type _<_: ~t> = t
type _<_: t | t> = t
type _<_: ~t | t> = t
type _<_: t | ~t> = t
type _<_: ~t | ~t> = t

type _<_: t, _: t | t, _: t | t> = t
type _<_: t, _: ~t | t, _: ~t | t> = t
type _<_: t, _: t | ~t, _: t | ~t> = t
type _<_: t, _: ~t | ~t, _: ~t | ~t> = t

type _<_: t::t> = t
type _<_: ~t::t> = t
type _<_: t::t | t::t> = t
type _<_: ~t::t | t::t> = t
type _<_: t::t | ~t::t> = t
type _<_: ~t::t | ~t::t> = t

type _<_: t, _: t::t | t::t, _: t::t | t::t> = t
type _<_: t, _: ~t::t | t::t, _: ~t::t | t::t> = t
type _<_: t, _: t::t | ~t::t, _: t::t | ~t::t> = t
type _<_: t, _: ~t::t | ~t::t, _: ~t::t | ~t::t> = t

type _<_: struct {}> = t
type _<_: ~struct {}> = t

type _<_: struct {} | t> = t
type _<_: ~struct {} | t> = t
type _<_: struct {} | ~t> = t
type _<_: ~struct {} | ~t> = t

type _<_: t | struct {}> = t
type _<_: ~t | struct {}> = t
type _<_: t | ~struct {}> = t
type _<_: ~t | ~struct {}> = t

// test cases for go.dev/issue/49175
type _<_: [t]> = t
type _<_: [t; 1]> = t
type _<_: ~[t]> = t
type _<_: ~[t; 1]> = t
type t</* ERROR missing type parameter name */ t<0>> = t

// test cases for go.dev/issue/49174
function _<_: t>() {}
function _<_: [t]>() {}
function _<_: [t; 1]>() {}
function _<_: [t] | t>() {}
function _<_: [t; 1] | t>() {}
function _<_: t | [t]>() {}
function _<_: [t] | [t]>() {}
function _<_: [t; 1] | [t; 1]>() {}
function _<_: t<t> | t<t>>() {}

// Single-expression type parameter lists and those that don't start
// with a (type parameter) name are considered array sizes.
// The term must be a valid expression (it could be a type incl. a
// tilde term) but the type-checker will complain.
type _ = [t; t]
type _ = [t; t | t]

// These are invalid and the type-checker will complain.
type _ = [t; ~t]
type _ = [t; ~t | t]
type _ = [t; t | ~t]
type _ = [t; ~t | ~t]

type _<_: t, t /* ERROR missing type constraint */> = t
type _<_: ~t, t /* ERROR missing type constraint */> = t
type _<_: t, /* ERROR missing type parameter name */ ~t> = t
type _<_: ~t, /* ERROR missing type parameter name */ ~t> = t

type _<_: t | t, /* ERROR missing type parameter name */ t | t> = t
type _<_: ~t | t, /* ERROR missing type parameter name */ t | t> = t
type _<_: t | t, /* ERROR missing type parameter name */ ~t | t> = t
type _<_: ~t | t, /* ERROR missing type parameter name */ ~t | t> = t
