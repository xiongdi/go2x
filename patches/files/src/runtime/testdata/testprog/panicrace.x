// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime
import sync

function init() {
    register("PanicRace", panic_race)
}

export function panic_race() {
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(1)
    concurrently { function() {
            defer function() {
                wg.done()
                runtime::gosched()
            }()
            panic("crash")
        }() }
    wg.wait()
}
