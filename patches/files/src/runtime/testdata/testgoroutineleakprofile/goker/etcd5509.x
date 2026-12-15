// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import io
import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Etcd5509", etcd5509)
}

export let mutable err_conn_closed_etcd5509: Error

export struct Client_etcd5509 {
    mu: sync::RWMutex,
    ctx: context::Context,
    cancel: context::CancelFunc,
}

export function (mutable c: &Client_etcd5509).close() {
    c.mu.lock()
    defer c.mu.unlock()
    if c.cancel == nil {
        return
    }
    c.cancel()
    c.cancel = nil
    c.mu.unlock()
    c.mu.lock()
}

struct RemoteClient_etcd5509 {
    client: &Client_etcd5509,
    mu: sync::Mutex,
}

function (mutable r: &RemoteClient_etcd5509).acquire(mutable ctx: context::Context) -> Error {
    loop {
        r.client.mu.r_lock()
        let mutable closed = r.client.cancel == nil
        r.mu.lock()
        r.mu.unlock()
        if closed {
            return err_conn_closed_etcd5509
        }
        r.client.mu.r_unlock()
    }
}

struct Kv_etcd5509 {
    rc: &RemoteClient_etcd5509,
}

export function (mutable kv: &Kv_etcd5509).get(mutable ctx: context::Context) -> Error {
    return kv.do(ctx)
}

export function (mutable kv: &Kv_etcd5509).do(mutable ctx: context::Context) -> Error {
    loop {
        let mutable err = kv.do_1(ctx)
        if err == nil {
            return nil
        }
        return err
    }
}

function (mutable kv: &Kv_etcd5509).do_1(mutable ctx: context::Context) -> Error {
    let mutable err = kv.get_remote(ctx)
    return err
}

function (mutable kv: &Kv_etcd5509).get_remote(mutable ctx: context::Context) -> Error {
    return kv.rc.acquire(ctx)
}

export interface KV {
    function get(ctx: context::Context) -> Error
    function do(ctx: context::Context) -> Error
}

export function new_kv_etcd5509(mutable c: &Client_etcd5509) -> KV {
    return &Kv_etcd5509 { rc: &RemoteClient_etcd5509 { client: c } }
}

export function etcd5509() {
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
            let (mutable ctx, _) = context::with_cancel(context::todo())
            let mutable cli = &Client_etcd5509 { ctx: ctx }
            let mutable kv = new_kv_etcd5509(cli)
            let mutable donec = Channel<struct {}>::new()
            concurrently { function() {
                    defer close(donec)
                    let mutable err = kv.get(context::todo())
                    if (err != nil) and (err != err_conn_closed_etcd5509) {
                        io::discard.write(("Expect ErrConnClosed" as [byte]))
                    }
                }() }
            runtime::gosched()
            cli.close()
            donec.receive()
        }() }
}
