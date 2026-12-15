// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import fmt

function init() {
    register("NeedmDeadlock", needm_deadlock)
}

//export GoNeedM
export function go_needm() {
}

export function needm_deadlock() {
    C::run_needm_signal_thread()
    fmt::println("OK")
}
