// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Syncthing5795", syncthing5795)
}

interface Message_syncthing5795 {}

export struct ClusterConfig_syncthing5795 {
}

export interface Model_syncthing5795 {
    function cluster_config(Message_syncthing5795)
}

export struct TestModel_syncthing5795 {
    cc_fn: () -> unit,
}

export function (mutable t: &TestModel_syncthing5795).cluster_config(mutable msg: Message_syncthing5795) {
    if t.cc_fn != nil {
        t.cc_fn()
    }
}

export interface Connection_syncthing5795 {
    function start()
    function close()
}

struct RawConnection_syncthing5795 {
    receiver: Model_syncthing5795,
    inbox: Channel<Message_syncthing5795>,
    dispatcher_loop_stopped: Channel<struct {}>,
    closed: Channel<struct {}>,
    close_once: sync::Once,
}

export function (mutable c: &RawConnection_syncthing5795).start() {
    concurrently { c.dispatcher_loop() }
}

function (mutable c: &RawConnection_syncthing5795).dispatcher_loop() {
    defer close(c.dispatcher_loop_stopped)
    let mutable msg: Message_syncthing5795 = nil
    loop {
        wait race {
            msg = c.inbox.receive() => {
            }
            c.closed.receive() => {
                return
            }
        }
        when msg is type {
            &ClusterConfig_syncthing5795 as msg_1 => {
                c.receiver.cluster_config(msg_1)
            }
            _ => {
                return
            }
        }
    }
}

export function (mutable c: &RawConnection_syncthing5795).close() {
    c.close_once.do(function() {
        close(c.closed)
        c.dispatcher_loop_stopped.receive()
    })
}

export function syncthing5795() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        {
            let mutable i = 0
            while i < YIELD_COUNT {
                runtime::gosched()
                i += 1
            }
        }
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            let mutable m = &TestModel_syncthing5795 {}
            let mutable c = &RawConnection_syncthing5795 { dispatcher_loop_stopped: Channel<struct {}>::new(), closed: Channel<struct {}>::new(), inbox: Channel<Message_syncthing5795>::new(), receiver: m }
            m.cc_fn = c.close
            c.start()
            c.inbox.send(&ClusterConfig_syncthing5795 {})
            c.dispatcher_loop_stopped.receive()
        }() }
}
