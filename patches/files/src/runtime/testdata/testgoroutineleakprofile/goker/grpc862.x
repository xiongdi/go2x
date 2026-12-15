// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: grpc-go
 * Issue or PR   : https://github.com/grpc/grpc-go/pull/862
 * Buggy version: d8f4ebe77f6b7b6403d7f98626de8a534f9b93a7
 * fix commit-id: dd5645bebff44f6b88780bb949022a09eadd7dae
 * Flaky: 100/100
 */

module main

import context
import os
import runtime
import runtime.pprof
import time

function init() {
    register("Grpc862", grpc862)
}

export struct ClientConn_grpc862 {
    ctx: context::Context,
    cancel: context::CancelFunc,
    conns: [&AddrConn_grpc862],
}

export function (mutable cc: &ClientConn_grpc862).close() {
    cc.cancel()
    let mutable conns = cc.conns
    cc.conns = nil
    for ac in conns {
        ac.tear_down()
    }
}

function (mutable cc: &ClientConn_grpc862).reset_addr_conn() {
    let mutable ac = &AddrConn_grpc862 { cc: cc }
    cc.conns = cc.conns.appending(ac)
    (ac.ctx, ac.cancel) = context::with_cancel(cc.ctx)
    ac.reset_transport()
}

struct AddrConn_grpc862 {
    cc: &ClientConn_grpc862,
    ctx: context::Context,
    cancel: context::CancelFunc,
}

function (mutable ac: &AddrConn_grpc862).reset_transport() {
    {
        let mutable retries = 1
        loop {
            _ = (2 * time::NANOSECOND) * (retries as time::Duration)
            let mutable timeout = 10 * time::NANOSECOND
            let (_, mutable cancel) = context::with_timeout(ac.ctx, timeout)
            _ = time::now()
            cancel()
            ac.ctx.done().receive()
            return
            retries += 1
        }
    }
}

function (mutable ac: &AddrConn_grpc862).tear_down() {
    ac.cancel()
}

export function dial_context_grpc862(mutable ctx: context::Context) -> &ClientConn_grpc862 {
    let mutable conn: &ClientConn_grpc862 = nil
    let mutable cc = &ClientConn_grpc862 {}
    (cc.ctx, cc.cancel) = context::with_cancel(context::background())
    defer function() {
        wait race {
            ctx.done().receive() => {
                if conn != nil {
                    conn.close()
                }
                conn = nil
            }
            _ => {
            }
        }
    }()
    concurrently { function() {
            cc.reset_addr_conn()
        }() }
    return conn
}

export function grpc862() {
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
            let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
            concurrently { dial_context_grpc862(ctx) }
            concurrently { cancel() }
        }() }
}
