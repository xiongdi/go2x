// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os

// The number of times the main (profiling) goroutine should yield
// in order to allow the leaking goroutines to get stuck.
const YIELD_COUNT = 10

let mutable cmds = ({string: () -> unit})::new()

function register(mutable name: string, mutable f: () -> unit) {
    if cmds[name] != nil {
        panic("duplicate registration: " + name)
    }
    cmds[name] = f
}

function register_init(mutable name: string, mutable f: () -> unit) {
    if (os::args.length() >= 2) and (os::args[1] == name) {
        f()
    }
}

function main() {
    if os::args.length() < 2 {
        println(("usage: " + os::args[0]) + " name-of-test")
        return
    }
    let mutable f = cmds[os::args[1]]
    if f == nil {
        println("unknown function: " + os::args[1])
        return
    }
    f()
}
