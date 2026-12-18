// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import time

function init() {
    register("Cockroach2448", cockroach2448)
}

export struct Stopper_cockroach2448 {
    export done: Channel<boolean>,
}

export function (mutable s: &Stopper_cockroach2448).should_stop() -> Channel<boolean> {
    return s.done
}

export struct EventMembershipChangeCommitted_cockroach2448 {
    export callback: () -> unit,
}

export struct MultiRaft_cockroach2448 {
    stopper: &Stopper_cockroach2448,
    export events: Channel<any>,
    callback_chan: Channel<() -> unit>,
}

// sendEvent can be invoked many times
function (mutable m: &MultiRaft_cockroach2448).send_event(mutable event: any) {
    wait race {
        m.events.send(event) => {
        }
        m.stopper.should_stop().receive() => {
        }
    }
}

struct State_cockroach2448 {
    export &MultiRaft_cockroach2448,
}

function (mutable s: &State_cockroach2448).start() {
    loop {
        wait race {
            s.stopper.should_stop().receive() => {
                return
            }
            let cb = s.callback_chan.receive() => {
                cb()
            }
            _ => {
                s.handle_write_response()
                time::sleep(100 * time::MICROSECOND)
            }
        }
    }
}

function (mutable s: &State_cockroach2448).handle_write_response() {
    s.send_event(&EventMembershipChangeCommitted_cockroach2448 { callback: function() {
        wait race {
            s.callback_chan.send(function() {
                time::sleep(time::NANOSECOND)
            }) => {
            }
            s.stopper.should_stop().receive() => {
            }
        }
    } })
}

export struct Store_cockroach2448 {
    multiraft: &MultiRaft_cockroach2448,
}

function (mutable s: &Store_cockroach2448).process_raft() {
    loop {
        wait race {
            let e = s.multiraft.events.receive() => {
                when e is type {
                    &EventMembershipChangeCommitted_cockroach2448 as e_1 => {
                        let mutable callback = e_1.callback
                        runtime::gosched()
                        if callback != nil {
                            callback()
                        }
                    }
                }
            }
            s.multiraft.stopper.should_stop().receive() => {
                return
            }
        }
    }
}

export function new_store_and_state_cockroach2448() -> (&Store_cockroach2448, &State_cockroach2448) {
    let mutable stopper = &Stopper_cockroach2448 { done: Channel<boolean>::new() }
    let mutable mltrft = &MultiRaft_cockroach2448 { stopper: stopper, events: Channel<any>::new(), callback_chan: Channel<() -> unit>::new() }
    let mutable st = &State_cockroach2448 { MultiRaft_cockroach2448: mltrft }
    let mutable s = &Store_cockroach2448 { multiraft: mltrft }
    return (s, st)
}

export function cockroach2448() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let (mutable s, mutable st) = new_store_and_state_cockroach2448()
                    concurrently { s.process_raft() }
                    concurrently { st.start() }
                }() }
            i += 1
        }
    }
}
