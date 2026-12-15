// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt

function init() {
    register("CheckAVX", check_avx)
}

export function check_avx() {
    check_avx_1()
    fmt::println("OK")
}

extern function check_avx_1()
