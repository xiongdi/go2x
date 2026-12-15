// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

function _() {
    _ = m[] // ERROR expected operand
    _ = m[x,]
    _ = m[x /* ERROR unexpected name a */ a b c d]
}

// test case from the issue
function f(m: {integer: integer}) -> integer {
    return m[0 // ERROR expected comma, \: or \]
        ]
}
