// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Tests a GC-heavy program. This is useful for shaking out
// all sorts of corner cases about GC-related ranges.

//x:build ignore

module main

import log
import os
import runtime
import runtime.debug
import runtime.trace
import time

struct Node {
    children: [&Node; 4],
    data: [byte; 128],
}

alias NodeArray = [&Node; 1024]

alias BallastArray = [&NodeArray; 16]

function make_tree(mutable depth: integer) -> &Node {
    if depth == 0 {
        return &Node {}
    }
    return &Node { children: ([&Node; 4]) { make_tree(depth - 1), make_tree(depth - 1), make_tree(depth - 1), make_tree(depth - 1) } }
}

function init_tree(mutable n: &Node) {
    if n == nil {
        return
    }
    for i in 0..<n.data.length() {
        n.data[i] = 'a'
    }
    for i_1 in 0..<n.children.length() {
        init_tree(n.children[i_1])
    }
}

let mutable trees: [&Node; 16]

let mutable ballast: &BallastArray

let mutable sink: [&Node]

function main() {
    debug::set_memory_limit(50 << 20)
    for i in 0..<trees.length() {
        trees[i] = make_tree(6)
    }
    ballast = new(BallastArray)
    for i_1 in 0..<ballast.length() {
        ballast[i_1] = new(NodeArray)
        for j in 0..<ballast[i_1].length() {
            ballast[i_1][j] = &Node { data: ([byte; 128]) { 1, 2, 3, 4 } }
        }
    }
    let mutable procs = runtime::gomaxprocs(-1)
    sink = ([&Node])::with_length(procs)
    {
        let mutable i_2 = 0
        while i_2 < procs {
            let mutable i_3 = i_2
            concurrently { function() {
                    loop {
                        sink[i_3] = make_tree(3)
                        for _ in 0..<5 {
                            init_tree(sink[i_3])
                            runtime::gosched()
                        }
                    }
                }() }
            i_2 += 1
        }
    }
    time::sleep(5 * time::MILLISECOND)
    {
        let mutable err = trace::start(os::stdout)
        if err != nil {
            log::fatalf("failed to start tracing: %v", err)
        }
    }
    defer trace::stop()
    time::sleep(400 * time::MILLISECOND)
}
