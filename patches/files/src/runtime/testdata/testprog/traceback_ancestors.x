// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import runtime
import strings

function init() {
    register("TracebackAncestors", traceback_ancestors)
}

const NUM_GOROUTINES = 3

const NUM_FRAMES = 2

export function traceback_ancestors() {
    let mutable w = Channel<struct {}>::new()
    recurse_then_call_go(w, NUM_GOROUTINES, NUM_FRAMES, true)
    w.receive()
    print_stack()
    close(w)
}

let mutable ignore_goroutines = ({string: boolean})::new()

function print_stack() {
    let mutable buf = ([byte])::with_length(1024)
    loop {
        let mutable n = runtime::stack(buf, true)
        if n < buf.length() {
            let mutable all = (buf[..<n] as string)
            let mutable saved: string = ""
            while all != "" {
                let mutable g: string = ""
                (g, all, _) = strings::cut(all, "\n\n")
                if strings::has_prefix(g, "goroutine ") {
                    let (mutable id, _, _) = strings::cut(strings::trim_prefix(g, "goroutine "), " ")
                    if ignore_goroutines[id] {
                        continue
                    }
                }
                if saved != "" {
                    saved += "\n\n"
                }
                saved += g
            }
            fmt::print(saved)
            return
        }
        buf = ([byte])::with_length(2 * buf.length())
    }
}

function recurse_then_call_go(mutable w: Channel<struct {}>, mutable frames: integer, mutable goroutines: integer, mutable main_1: boolean) {
    if frames == 0 {
        w.send(struct {} {})
        w.receive()
        return
    }
    if goroutines == 0 {
        if not main_1 {
            ignore_goroutines[goroutine_id()] = true
        }
        concurrently { recurse_then_call_go(w, frames - 1, NUM_FRAMES, false) }
        return
    }
    recurse_then_call_go(w, frames, goroutines - 1, main_1)
}

function goroutine_id() -> string {
    let mutable buf = ([byte])::with_length(128)
    runtime::stack(buf, false)
    let mutable prefix = ("goroutine " as [byte])
    let mutable found: boolean = false
    {
        (buf, found) = bytes::cut_prefix(buf, prefix)
        if not found {
            panic(fmt::sprintf("expected %q at beginning of traceback:\n%s", prefix, buf))
        }
    }
    let (mutable id, _, _) = bytes::cut(buf, (" " as [byte]))
    return (id as string)
}
