// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Test cases for go.dev/issue/31092: Better synchronization of
// parser after seeing an := rather than an = in a const,
// type, or variable declaration.

module p

const _ /* ERROR unexpected := */ := 0
newtype _ /* ERROR unexpected := */ := integer
let mutable _ /* ERROR unexpected := */ := 0

const _: integer /* ERROR unexpected := */ := 0
let mutable _: integer /* ERROR unexpected := */ := 0
