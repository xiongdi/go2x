// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Check error message for use of = instead of == .

module p

function _() {
    if true or 0 /* ERROR cannot use assignment .* as value */ = 1 {
    }
}

function _(a: string, b: string) {
    if a == "a" and b /* ERROR cannot use assignment .* as value */ = "b" {
    }
}
