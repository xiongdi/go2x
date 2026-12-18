// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

struct t<a, b /* ERROR missing type constraint */> {}
struct t<a: t, b: t, c /* ERROR missing type constraint */> {}
struct t {
    t: [byte; n],
    private t<a>,
    private t<a, b>,
}
interface t {
    t<a>
    private function m /* ERROR method must have no type parameters */ <_: _, _ /* ERROR missing parameter type */>()
    t<a, b>
}

extern function f< /* ERROR empty type parameter list */ >()
extern function f<a, b /* ERROR missing type constraint */>()
extern function f<a: t, b: t, c /* ERROR missing type constraint */>()

extern function f<a: b,  /* ERROR expected ] */ 0> ()

// go.dev/issue/49482
struct t<a: &[integer]> {}
struct t<a: &t,> {}
struct t<a: &t | [integer]> {}
struct t<a: &t | t,> {}
struct t<a: &t | ~t,> {}
struct t<a: &struct {} | t> {}
struct t<a: &t | struct {}> {}
struct t<a: &struct {} | ~t> {}

// go.dev/issue/51488
struct t<a: &t | t,> {}
struct t<a: &t | t, b: t> {}
struct t<a: &t | t> {}
struct t<a: &[t] | t> {}
struct t<a: ([t])> {}
struct t<a: ([t]) | t> {}

// go.dev/issue/60812
newtype t = [struct {}; t]
newtype t = [struct {}; [t]]
newtype t = [struct {}; [t; t]]
newtype t = [struct {}; /* ERROR missing type parameter name or invalid array length */ t[t]]
struct t<t: t<t>, /* ERROR missing type parameter name */ t<t>> {}
struct t</* ERROR missing type parameter name */ t<t>, t: t<t>> {}
struct t</* ERROR missing type parameter name */ t<t>, t<t>> {} // report only first error
