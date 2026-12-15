// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

export function F(s: string) {
    when s[0] is {
        'a' => {}
        s[2] { // ERROR unexpected {
        'b' => {}
        }
    }
} // ERROR non-declaration statement
