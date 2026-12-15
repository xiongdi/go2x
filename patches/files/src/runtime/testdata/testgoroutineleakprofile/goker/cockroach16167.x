// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/16167
 * Buggy version: 36fa784aa846b46c29e077634c4e362635f6e74a
 * fix commit-id: d064942b067ab84628f79cbfda001fa3138d8d6e
 * Flaky: 1/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Cockroach16167", cockroach16167)
}

export struct PreparedStatements_cockroach16167 {
    session: &Session_cockroach16167,
}

export function (mutable ps: PreparedStatements_cockroach16167).new(mutable e: &Executor_cockroach16167) {
    e.prepare(ps.session)
}

export struct Session_cockroach16167 {
    export prepared_statements: PreparedStatements_cockroach16167,
}

function (mutable s: &Session_cockroach16167).reset_for_batch(mutable e: &Executor_cockroach16167) {
    e.get_database_cache()
}

export struct Executor_cockroach16167 {
    system_config_cond: &sync::Cond,
    system_config_mu: sync::RWMutex,
}

export function (mutable e: &Executor_cockroach16167).start() {
    e.update_system_config()
}

function (mutable e: &Executor_cockroach16167).exec_parsed(mutable session: &Session_cockroach16167) {
    e.system_config_cond.l.lock()
    runtime::gosched()
    defer e.system_config_cond.l.unlock()
    run_txn_attempt_cockroach16167(e, session)
}

function (mutable e: &Executor_cockroach16167).exec_stmts_in_current_txn(mutable session: &Session_cockroach16167) {
    e.exec_stmt_in_open_txn(session)
}

function (mutable e: &Executor_cockroach16167).exec_stmt_in_open_txn(mutable session: &Session_cockroach16167) {
    session.prepared_statements.new(e)
}

export function (mutable e: &Executor_cockroach16167).prepare(mutable session: &Session_cockroach16167) {
    session.reset_for_batch(e)
}

function (mutable e: &Executor_cockroach16167).get_database_cache() {
    e.system_config_mu.r_lock()
    defer e.system_config_mu.r_unlock()
}

function (mutable e: &Executor_cockroach16167).update_system_config() {
    e.system_config_mu.lock()
    runtime::gosched()
    defer e.system_config_mu.unlock()
}

function run_txn_attempt_cockroach16167(mutable e: &Executor_cockroach16167, mutable session: &Session_cockroach16167) {
    e.exec_stmts_in_current_txn(session)
}

export function new_exector_and_session_cockroach16167() -> (&Executor_cockroach16167, &Session_cockroach16167) {
    let mutable session = &Session_cockroach16167 {}
    session.prepared_statements = PreparedStatements_cockroach16167 { session: session }
    let mutable e = &Executor_cockroach16167 {}
    return (e, session)
}

export function cockroach16167() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let (mutable e, mutable s) = new_exector_and_session_cockroach16167()
                    e.system_config_cond = sync::new_cond(e.system_config_mu.r_locker())
                    concurrently { e.start() }
                    e.exec_parsed(s)
                }() }
            i += 1
        }
    }
}
