// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

function _(mutable x: any) {
    when x is {
        0 => {
            fallthrough // ERROR "fallthrough statement out of place"
            _ = x
        }
        _ => {
        }
    }

    when x is type {
        integer => {
            fallthrough // ERROR "cannot fallthrough in type switch"
        }
        _ => {
        }
    }
}
