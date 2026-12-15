// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

export type G<P> = integer

type _ = G<integer>
type _ = G<G /* ERRORx `cannot use.*without instantiation` */>
type _ = boolean /* ERROR "invalid operation: bool[int] (bool is not a generic type)" */ <integer>
type _ = boolean /* ERROR "invalid operation: bool[G] (bool is not a generic type)" */ <G>

// The example from the issue.
function _() {
    _ = &(([boolean /* ERRORx `invalid operation.*bool is not a generic type` */ <1 /* ERROR "expected type" */>; 10]) {})
}
