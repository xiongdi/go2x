// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import fmt
import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Hugo3251", hugo3251)
}

struct RemoteLock_hugo3251 {
    export sync::RWMutex,
    m: {string: &sync::Mutex},
}

export function (mutable l: &RemoteLock_hugo3251).url_lock(mutable url: string) {
    l.lock()
    {
        let (_, mutable ok) = l.m[url]
        if not ok {
            l.m[url] = &sync::Mutex {}
        }
    }
    l.m[url].lock()
    runtime::gosched()
    l.unlock()
}

export function (mutable l: &RemoteLock_hugo3251).url_unlock(mutable url: string) {
    l.r_lock()
    defer l.r_unlock()
    {
        let (mutable um, mutable ok) = l.m[url]
        if ok {
            um.unlock()
        }
    }
}

function res_get_remote_hugo3251(mutable remote_url_lock: &RemoteLock_hugo3251, mutable url: string) -> Error {
    remote_url_lock.url_lock(url)
    defer function() {
        remote_url_lock.url_unlock(url)
    }()
    return nil
}

export function hugo3251() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(time::SECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 11 {
            concurrently { function() {
                    let mutable url = "http://Foo.Bar/foo_Bar-Foo"
                    let mutable remote_url_lock = &RemoteLock_hugo3251 { m: ({string: &sync::Mutex})::new() }
                    for _ in ([boolean]) { false, true } {
                        let mutable wg: sync::WaitGroup = sync::WaitGroup {}
                        {
                            let mutable i_1 = 0
                            while i_1 < 100 {
                                wg.add(1)
                                concurrently { function(mutable gor: integer) {
                                        defer wg.done()
                                        {
                                            let mutable j = 0
                                            while j < 200 {
                                                let mutable err = res_get_remote_hugo3251(remote_url_lock, url)
                                                if err != nil {
                                                    fmt::errorf("Error getting resource content: %s", err)
                                                }
                                                time::sleep(300 * time::NANOSECOND)
                                                j += 1
                                            }
                                        }
                                    }(i_1) }
                                i_1 += 1
                            }
                        }
                        wg.wait()
                    }
                }() }
            i += 1
        }
    }
}
