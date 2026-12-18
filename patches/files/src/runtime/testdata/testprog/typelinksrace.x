// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import reflect

function init() {
    register("TypelinksRace", typelinks_race)
}

export const N = 2

export newtype T = integer

// just needs some exotic type that the compiler doesn't build its pointer type
let t = reflect::type_of(([T; 5])::zero())

let mutable ch = Channel<integer>::new(N)

export function typelinks_race() {
    for _ in 0..<N {
        concurrently { function() {
                _ = reflect::pointer_to(t)
                ch.send(1)
            }() }
    }
    for _ in 0..<N {
        ch.receive()
    }
    fmt::println("OK")
}
