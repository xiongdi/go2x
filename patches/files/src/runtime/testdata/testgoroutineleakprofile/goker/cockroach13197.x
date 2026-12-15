// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/13197
 * Buggy version: fff27aedabafe20cef57f75905fe340cab48c2a4
 * fix commit-id: 9bf770cd8f6eaff5441b80d3aec1a5614e8747e1
 * Flaky: 100/100
 * Description: One goroutine executing (*Tx).awaitDone() blocks
 * waiting for a signal over context.Done() that never comes.
 */

module main

import context
import os
import runtime
import runtime.pprof

function init() {
    register("Cockroach13197", cockroach13197)
}

export struct DB_cockroach13197 {
}

function (mutable db: &DB_cockroach13197).begin(mutable ctx: context::Context) -> &Tx_cockroach13197 {
    let (_tmp, mutable cancel) = context::with_cancel(ctx)
    ctx = _tmp
    let mutable tx = &Tx_cockroach13197 { cancel: cancel, ctx: ctx }
    concurrently { tx.await_done() }
    return tx
}

export struct Tx_cockroach13197 {
    cancel: context::CancelFunc,
    ctx: context::Context,
}

function (mutable tx: &Tx_cockroach13197).await_done() {
    tx.ctx.done().receive()
}

export function (mutable tx: &Tx_cockroach13197).rollback() {
    tx.rollback_1()
}

function (mutable tx: &Tx_cockroach13197).rollback_1() {
    tx.close()
}

function (mutable tx: &Tx_cockroach13197).close() {
    tx.cancel()
}

export function cockroach13197() {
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
    let mutable db = &DB_cockroach13197 {}
    db.begin(context::background())
}
