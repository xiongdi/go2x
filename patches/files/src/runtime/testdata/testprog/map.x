// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime

function init() {
    register("concurrentMapWrites", concurrent_map_writes)
    register("concurrentMapReadWrite", concurrent_map_read_write)
    register("concurrentMapIterateWrite", concurrent_map_iterate_write)
}

function concurrent_map_writes() {
    let mutable m = ({integer: integer})::new()
    m[5] = 0
    m[6] = 0
    let mutable c = Channel<struct {}>::new()
    concurrently { function() {
            {
                let mutable i = 0
                while i < 10000 {
                    m[5] = 0
                    runtime::gosched()
                    i += 1
                }
            }
            c.send(struct {} {})
        }() }
    concurrently { function() {
            {
                let mutable i_1 = 0
                while i_1 < 10000 {
                    m[6] = 0
                    runtime::gosched()
                    i_1 += 1
                }
            }
            c.send(struct {} {})
        }() }
    c.receive()
    c.receive()
}

function concurrent_map_read_write() {
    let mutable m = ({integer: integer})::new()
    m[5] = 0
    m[6] = 0
    let mutable c = Channel<struct {}>::new()
    concurrently { function() {
            {
                let mutable i = 0
                while i < 10000 {
                    m[5] = 0
                    runtime::gosched()
                    i += 1
                }
            }
            c.send(struct {} {})
        }() }
    concurrently { function() {
            {
                let mutable i_1 = 0
                while i_1 < 10000 {
                    _ = m[6]
                    runtime::gosched()
                    i_1 += 1
                }
            }
            c.send(struct {} {})
        }() }
    c.receive()
    c.receive()
}

function concurrent_map_iterate_write() {
    let mutable m = ({integer: integer})::new()
    m[5] = 0
    m[6] = 0
    let mutable c = Channel<struct {}>::new()
    concurrently { function() {
            {
                let mutable i = 0
                while i < 10000 {
                    m[5] = 0
                    runtime::gosched()
                    i += 1
                }
            }
            c.send(struct {} {})
        }() }
    concurrently { function() {
            {
                let mutable i_1 = 0
                while i_1 < 10000 {
                    for _ in m.keys() {
                    }
                    runtime::gosched()
                    i_1 += 1
                }
            }
            c.send(struct {} {})
        }() }
    c.receive()
    c.receive()
}
