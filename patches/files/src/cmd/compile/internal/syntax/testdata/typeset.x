// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file contains test cases for typeset-only constraint elements.

module p

newtype _<_: t> = t
newtype _<_: ~t> = t
newtype _<_: t | t> = t
newtype _<_: ~t | t> = t
newtype _<_: t | ~t> = t
newtype _<_: ~t | ~t> = t

newtype _<_: t, _: t | t, _: t | t> = t
newtype _<_: t, _: ~t | t, _: ~t | t> = t
newtype _<_: t, _: t | ~t, _: t | ~t> = t
newtype _<_: t, _: ~t | ~t, _: ~t | ~t> = t

newtype _<_: t::t> = t
newtype _<_: ~t::t> = t
newtype _<_: t::t | t::t> = t
newtype _<_: ~t::t | t::t> = t
newtype _<_: t::t | ~t::t> = t
newtype _<_: ~t::t | ~t::t> = t

newtype _<_: t, _: t::t | t::t, _: t::t | t::t> = t
newtype _<_: t, _: ~t::t | t::t, _: ~t::t | t::t> = t
newtype _<_: t, _: t::t | ~t::t, _: t::t | ~t::t> = t
newtype _<_: t, _: ~t::t | ~t::t, _: ~t::t | ~t::t> = t

newtype _<_: struct {}> = t
newtype _<_: ~struct {}> = t

newtype _<_: struct {} | t> = t
newtype _<_: ~struct {} | t> = t
newtype _<_: struct {} | ~t> = t
newtype _<_: ~struct {} | ~t> = t

newtype _<_: t | struct {}> = t
newtype _<_: ~t | struct {}> = t
newtype _<_: t | ~struct {}> = t
newtype _<_: ~t | ~struct {}> = t

// test cases for go.dev/issue/49175
newtype _<_: [t]> = t
newtype _<_: [t; 1]> = t
newtype _<_: ~[t]> = t
newtype _<_: ~[t; 1]> = t
newtype t</* ERROR missing type parameter name */ t<0>> = t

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
newtype _ = [t; t]
newtype _ = [t; t | t]

// These are invalid and the type-checker will complain.
newtype _ = [t; ~t]
newtype _ = [t; ~t | t]
newtype _ = [t; t | ~t]
newtype _ = [t; ~t | ~t]

newtype _<_: t, t /* ERROR missing type constraint */> = t
newtype _<_: ~t, t /* ERROR missing type constraint */> = t
newtype _<_: t, /* ERROR missing type parameter name */ ~t> = t
newtype _<_: ~t, /* ERROR missing type parameter name */ ~t> = t

newtype _<_: t | t, /* ERROR missing type parameter name */ t | t> = t
newtype _<_: ~t | t, /* ERROR missing type parameter name */ t | t> = t
newtype _<_: t | t, /* ERROR missing type parameter name */ ~t | t> = t
newtype _<_: ~t | t, /* ERROR missing type parameter name */ ~t | t> = t
