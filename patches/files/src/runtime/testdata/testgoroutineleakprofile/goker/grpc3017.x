// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Grpc3017", grpc3017)
}

export newtype Address_grpc3017 = integer

export newtype SubConn_grpc3017 = integer

struct SubConnCacheEntry_grpc3017 {
    sc: SubConn_grpc3017,
    cancel: () -> unit,
    abort_deleting: boolean,
}

struct LbCacheClientConn_grpc3017 {
    mu: sync::Mutex,
    timeout: time::Duration,
    sub_conn_cache: {Address_grpc3017: &SubConnCacheEntry_grpc3017},
    sub_conn_to_addr: {SubConn_grpc3017: Address_grpc3017},
}

export function (mutable ccc: &LbCacheClientConn_grpc3017).new_sub_conn(mutable addrs: [Address_grpc3017]) -> SubConn_grpc3017 {
    if addrs.length() != 1 {
        return (1 as SubConn_grpc3017)
    }
    let mutable addr_without_md = addrs[0]
    ccc.mu.lock()
    defer ccc.mu.unlock()
    {
        let (mutable entry, mutable ok) = ccc.sub_conn_cache[addr_without_md]
        if ok {
            entry.cancel()
            ccc.sub_conn_cache.remove(addr_without_md)
            return entry.sc
        }
    }
    let mutable sc_new = (1 as SubConn_grpc3017)
    ccc.sub_conn_to_addr[sc_new] = addr_without_md
    return sc_new
}

export function (mutable ccc: &LbCacheClientConn_grpc3017).remove_sub_conn(mutable sc: SubConn_grpc3017) {
    ccc.mu.lock()
    defer ccc.mu.unlock()
    let (mutable addr, mutable ok) = ccc.sub_conn_to_addr[sc]
    if not ok {
        return
    }
    {
        let (mutable entry, mutable ok_1) = ccc.sub_conn_cache[addr]
        if ok_1 {
            if entry.sc != sc {
                ccc.sub_conn_to_addr.remove(sc)
            }
            return
        }
    }
    let mutable entry_1 = &SubConnCacheEntry_grpc3017 { sc: sc }
    ccc.sub_conn_cache[addr] = entry_1
    let mutable timer = time::after_func(ccc.timeout, function() {
        runtime::gosched()
        ccc.mu.lock()
        if entry_1.abort_deleting {
            return
        }
        ccc.sub_conn_to_addr.remove(sc)
        ccc.sub_conn_cache.remove(addr)
        ccc.mu.unlock()
    })
    entry_1.cancel = function() {
        if not timer.stop() {
            entry_1.abort_deleting = true
        }
    }
}

export function grpc3017() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable done = Channel<struct {}>::new()
                    let mutable ccc = &LbCacheClientConn_grpc3017 { timeout: time::NANOSECOND, sub_conn_cache: ({Address_grpc3017: &SubConnCacheEntry_grpc3017})::new(), sub_conn_to_addr: ({SubConn_grpc3017: Address_grpc3017})::new() }
                    let mutable sc = ccc.new_sub_conn(([Address_grpc3017]) { (1 as Address_grpc3017) })
                    concurrently { function() {
                            {
                                let mutable i_1 = 0
                                while i_1 < 10000 {
                                    ccc.remove_sub_conn(sc)
                                    sc = ccc.new_sub_conn(([Address_grpc3017]) { (1 as Address_grpc3017) })
                                    i_1 += 1
                                }
                            }
                            close(done)
                        }() }
                    done.receive()
                }() }
            i += 1
        }
    }
}
