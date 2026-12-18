// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Etcd6708", etcd6708)
}

export newtype EndpointSelectionMode_etcd6708 = integer

export const ENDPOINT_SELECTION_RANDOM_ETCD6708: EndpointSelectionMode_etcd6708 = 0
export const ENDPOINT_SELECTION_PRIORITIZE_LEADER_ETCD6708: EndpointSelectionMode_etcd6708 = 1

export interface MembersAPI_etcd6708 {
    function leader(ctx: context::Context)
}

export interface Client_etcd6708 extends HttpClient_etcd6708 {
    function sync(ctx: context::Context)
    function set_endpoints()
}

interface HttpClient_etcd6708 {
    function do(context::Context)
}

struct HttpClusterClient_etcd6708 {
    export sync::RWMutex,
    selection_mode: EndpointSelectionMode_etcd6708,
}

function (mutable c: &HttpClusterClient_etcd6708).get_leader_endpoint() {
    let mutable m_api = new_members_api_etcd6708(c)
    m_api.leader(context::background())
}

export function (mutable c: &HttpClusterClient_etcd6708).set_endpoints() {
    when c.selection_mode is {
        ENDPOINT_SELECTION_RANDOM_ETCD6708 => {
        }
        ENDPOINT_SELECTION_PRIORITIZE_LEADER_ETCD6708 => {
            c.get_leader_endpoint()
        }
    }
}

export function (mutable c: &HttpClusterClient_etcd6708).do(mutable ctx: context::Context) {
    c.r_lock()
    c.r_unlock()
}

export function (mutable c: &HttpClusterClient_etcd6708).sync(mutable ctx: context::Context) {
    c.lock()
    defer c.unlock()
    c.set_endpoints()
}

struct HttpMembersAPI_etcd6708 {
    client: HttpClient_etcd6708,
}

export function (mutable m: &HttpMembersAPI_etcd6708).leader(mutable ctx: context::Context) {
    m.client.do(ctx)
}

export function new_members_api_etcd6708(mutable c: Client_etcd6708) -> MembersAPI_etcd6708 {
    return &HttpMembersAPI_etcd6708 { client: c }
}

export function etcd6708() {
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
            let mutable hc = &HttpClusterClient_etcd6708 { selection_mode: ENDPOINT_SELECTION_PRIORITIZE_LEADER_ETCD6708 }
            hc.sync(context::background())
        }() }
}
