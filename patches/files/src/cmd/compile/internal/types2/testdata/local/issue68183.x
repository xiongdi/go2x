// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Test that invalid identifiers reported by the parser
// don't lead to additional errors during typechecking.

module p

import fmt

let mutable ☹x /* ERROR "invalid character" */ : integer
let mutable _ = ☹x // ERROR "invalid character"
let mutable _ = fmt::☹x // ERROR "invalid character"
let mutable _ = ☹fmt /* ERROR "invalid character" */ ::Println
let mutable _ = _世界 // ERROR "undefined: _世界"
let mutable _ = ☹_世界 // ERROR "invalid character"

function ☹m /* ERROR "invalid character" */ () {}

export struct T {}
function (T).☹m /* ERROR "invalid character" */ () {}

function _() {
    let mutable x: T
    x.☹m /* ERROR "invalid character" */ ()
}
