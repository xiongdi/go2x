// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: etcd
 * Issue or PR  : https://github.com/etcd-io/etcd/pull/7492
 * Buggy version: 51939650057d602bb5ab090633138fffe36854dc
 * fix commit-id: 1b1fabef8ffec606909f01c3983300fff539f214
 * Flaky: 40/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Etcd7492", etcd7492)
}

export interface TokenProvider_etcd7492 {
    private function assign()
    private function enable()
    private function disable()
}

struct SimpleTokenTTLKeeper_etcd7492 {
    tokens: {string: time::Time},
    add_simple_token_ch: Channel<struct {}>,
    stop_ch: Channel<Channel<struct {}>>,
    delete_token_func: (string) -> unit,
}

struct AuthStore_etcd7492 {
    token_provider: TokenProvider_etcd7492,
}

export function (mutable as_: &AuthStore_etcd7492).authenticate() {
    as_.token_provider.assign()
}

export function new_simple_token_ttl_keeper_etcd7492(mutable deletefunc: (string) -> unit) -> &SimpleTokenTTLKeeper_etcd7492 {
    let mutable stk = &SimpleTokenTTLKeeper_etcd7492 { tokens: ({string: time::Time})::new(), add_simple_token_ch: Channel<struct {}>::new(1), stop_ch: Channel<Channel<struct {}>>::new(), delete_token_func: deletefunc }
    concurrently { stk.run() }
    return stk
}

function (mutable tm: &SimpleTokenTTLKeeper_etcd7492).run() {
    let mutable token_ticker = time::new_ticker(time::NANOSECOND)
    defer token_ticker.stop()
    loop {
        wait race {
            tm.add_simple_token_ch.receive() => {
                runtime::gosched()
                tm.tokens["1"] = time::now()
            }
            token_ticker.c.receive() => {
                runtime::gosched()
                for t in tm.tokens.keys() {
                    tm.delete_token_func(t)
                    tm.tokens.remove(t)
                }
            }
            let wait_ch = tm.stop_ch.receive() => {
                wait_ch.send(struct {} {})
                return
            }
        }
    }
}

function (mutable tm: &SimpleTokenTTLKeeper_etcd7492).add_simple_token() {
    tm.add_simple_token_ch.send(struct {} {})
    runtime::gosched()
}

function (mutable tm: &SimpleTokenTTLKeeper_etcd7492).stop() {
    let mutable wait_ch = Channel<struct {}>::new()
    tm.stop_ch.send(wait_ch)
    wait_ch.receive()
    close(tm.stop_ch)
}

struct TokenSimple_etcd7492 {
    simple_token_keeper: &SimpleTokenTTLKeeper_etcd7492,
    simple_tokens_mu: sync::RWMutex,
}

function (mutable t: &TokenSimple_etcd7492).assign() {
    t.assign_simple_token_to_user()
}

function (mutable t: &TokenSimple_etcd7492).assign_simple_token_to_user() {
    t.simple_tokens_mu.lock()
    runtime::gosched()
    t.simple_token_keeper.add_simple_token()
    t.simple_tokens_mu.unlock()
}

function new_deleter_func(mutable t: &TokenSimple_etcd7492) -> (string) -> unit {
    return function(mutable tk: string) {
        t.simple_tokens_mu.lock()
        defer t.simple_tokens_mu.unlock()
    }
}

function (mutable t: &TokenSimple_etcd7492).enable() {
    t.simple_token_keeper = new_simple_token_ttl_keeper_etcd7492(new_deleter_func(t))
}

function (mutable t: &TokenSimple_etcd7492).disable() {
    if t.simple_token_keeper != nil {
        t.simple_token_keeper.stop()
        t.simple_token_keeper = nil
    }
    t.simple_tokens_mu.lock()
    t.simple_tokens_mu.unlock()
}

function new_token_provider_simple_etcd7492() -> &TokenSimple_etcd7492 {
    return &TokenSimple_etcd7492 {}
}

function setup_auth_store_etcd7492() -> (&AuthStore_etcd7492, () -> unit) {
    let mutable as_ = &AuthStore_etcd7492 { token_provider: new_token_provider_simple_etcd7492() }
    as_.token_provider.enable()
    let mutable tear_down = function() {
        as_.token_provider.disable()
    }
    return (as_, tear_down)
}

export function etcd7492() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let (mutable as_, mutable tear_down) = setup_auth_store_etcd7492()
                    defer tear_down()
                    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
                    wg.add(3)
                    {
                        let mutable i_1 = 0
                        while i_1 < 3 {
                            concurrently { function() {
                                    as_.authenticate()
                                    defer wg.done()
                                }() }
                            i_1 += 1
                        }
                    }
                    wg.wait()
                }() }
            i += 1
        }
    }
}
