// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file contains basic generic code snippets.

module p

// type parameter lists
export struct B<P: any> {}
struct _<P: any> {}
struct _<P: B> {}
struct _<P: B<P>> {}

struct _<A: any, B: any, C: any> {}
struct _<A: B, B: B, C: B> {}
struct _<A: B<A, B, C>, B: B<A, B, C>, C: B<A, B, C>> {}
struct _<A1: B1, A2: B1, A3: B2, A4: B3, A5: B3, A6: B3> {}

struct _<A: any> {}
struct _<A: interface { private function m() }, B: interface { private function m() }> {}

struct _<A: any, B: any, C: any> {}

// in functions
extern function _<P: any>()
extern function _<P: any>()
extern function _<P: B>()
extern function _<P: B<P>>()

// type instantiations
newtype _ = T<integer>

// in expressions
let mutable _ = T<integer> {}

// in embedded types
struct _ { export T<integer>, }

// interfaces
interface _ {
    private function m()
    ~integer
}

interface _ {
    ~integer | ~float | ~string
    ~complex128
    private function underlying(underlying: underlying) -> underlying
}

interface _ {
    T
    T<integer>
}

// tricky cases
extern function _(_: T<P>, _: T<P1, P2>)
extern function _(a: [T; N])

struct _ {
    export T<P>,
    export T<P1, P2>,
    private f<N>,
}
interface _ {
    private function m()

    // instantiated types
    T< /* ERROR empty type argument list */ >
    T<P>
    T<P1, P2>
}

// generic method
export newtype List<E: any> = [E]

export function (l: List<E>).map<F: any>(m: (E) -> F) -> (r: List<F>) {
    for x in l {
        r = r.appending(m(x))
    }
    return
}

function _() {
    let mutable l = List<string> { "foo", "foobar", "42" }
    let mutable r = l.map(function(s: string) -> integer { return s.length() })
    _ = r
}

function _<E: any, F: any>(l: List<E>) -> List<F> {
    let mutable f: (List<E>, (E) -> F) -> List<F> = List<E>.map  // method expression & type inference
    return f(l, function(E) -> F { let mutable f: F; return f })
}

// disallowed type parameters

newtype _ = function /* ERROR function type must have no type parameters */ <P: any>(P) -> unit
interface _ {
    private function m /* ERROR interface method must have no type parameters */ <P: any>(P)
}

let mutable _ = function /* ERROR function type must have no type parameters */ <P: any>(P) {}
