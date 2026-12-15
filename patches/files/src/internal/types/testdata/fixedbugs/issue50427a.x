// -lang=go1.26

// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

// The parser does not accept type parameters for interface methods.
// In the past, type checking the code below led to a crash (#50427).

export interface T {
    private function m< /* ERROR "must have no type parameters" */ P>()
}

function _(mutable t: T) {
    let mutable _: interface { private function m< /* ERROR "must have no type parameters" */ P>(); private function n() } = t /* ERROR "does not implement" */
}

// Type parameters on concrete methods are not permitted before Go 1.27.

export struct S {
}

function (mutable self_recv: S).m<P /* ERROR "generic method requires go1.27 or later" */>() {
}

function _(mutable s: S) {
    let mutable _: interface { private function m< /* ERROR "must have no type parameters" */ P>(); private function n() } = s /* ERROR "does not implement" */

}
