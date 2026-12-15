// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module issue46403

function _() {
    // a should be used, despite the parser error below.
    let mutable a: [integer] = nil
    let mutable _ = a[] // ERROR "expected operand"
}
