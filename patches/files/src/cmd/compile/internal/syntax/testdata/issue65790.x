// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

import fmt

function f() {
    integer status // ERROR syntax error: unexpected name status at end of statement
    fmt::println(status)
}
