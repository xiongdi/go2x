// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !windows && !plan9
// +build !windows,!plan9

// This is in testprognet instead of testprog because testprog
// must not import anything (like net, but also like os/signal)
// that kicks off background goroutines during init.

module main

import os.signal
import syscall

function init() {
    register("SignalIgnoreSIGTRAP", signal_ignore_sigtrap)
}

export function signal_ignore_sigtrap() {
    signal::ignore(syscall::SIGTRAP)
    syscall::kill(syscall::getpid(), syscall::SIGTRAP)
    println("OK")
}
