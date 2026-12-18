// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

// 0 and 1-element []-lists are syntactically valid
newtype _<A, B /* ERROR missing type constraint */> = integer
newtype _<A, /* ERROR missing type parameter name */ interface {}> = integer
newtype _<A, B, C /* ERROR missing type constraint */> = integer
newtype _<A: B, C /* ERROR missing type constraint */> = integer
newtype _<A: B, /* ERROR missing type parameter name */ interface {}> = integer
newtype _<A: B, /* ERROR missing type parameter name */ interface {}, C: D> = integer
newtype _<A: B, /* ERROR missing type parameter name */ interface {}, C, D> = integer
newtype _<A: B, /* ERROR missing type parameter name */ interface {}, C, interface {}> = integer
newtype _<A: B, C: interface {}, D, /* ERROR missing type parameter name */ interface {}> = integer

// function type parameters use the same parsing routine - just have a couple of tests

function _<A, B /* ERROR missing type constraint */>() {}
function _<A, /* ERROR missing type parameter name */ interface {}>() {}
