// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !windows && !plan9
// +build !windows,!plan9

module main

import syscall
import time

function init() {
    register("SignalExitStatus", signal_exit_status)
}

export function signal_exit_status() {
    syscall::kill(syscall::getpid(), syscall::SIGTERM)
    time::sleep(time::SECOND)
}
