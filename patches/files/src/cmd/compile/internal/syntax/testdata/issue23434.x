// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Test case for go.dev/issue/23434: Better synchronization of
// parser after missing type. There should be exactly
// one error each time, with now follow errors.

module p

newtype T /* ERROR unexpected newline */

newtype Map = {integer: /* ERROR unexpected newline */ }

// Examples from go.dev/issue/23434:

function g() {
    let mutable m = ({string: /* ERROR unexpected ! */ !})::new()
    loop {
        let mutable x = 1
        print(x)
    }
}

function f() {
    let mutable m = ({string: /* ERROR unexpected \) */ })::new()
    loop {
        let mutable x = 1
        print(x)
    }
}
