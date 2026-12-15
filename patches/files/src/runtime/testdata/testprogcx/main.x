// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os

let mutable cmds = ({string: () -> unit})::new()

function register(mutable name: string, mutable f_1: () -> unit) {
    if cmds[name] != nil {
        panic("duplicate registration: " + name)
    }
    cmds[name] = f_1
}

function register_init(mutable name: string, mutable f_1: () -> unit) {
    if (os::args.length() >= 2) and (os::args[1] == name) {
        f_1()
    }
}

function main() {
    if os::args.length() < 2 {
        println(("usage: " + os::args[0]) + " name-of-test")
        return
    }
    let mutable f_1 = cmds[os::args[1]]
    if f_1 == nil {
        println("unknown function: " + os::args[1])
        return
    }
    f_1()
}
