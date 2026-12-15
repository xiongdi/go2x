// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Cockroach35931", cockroach35931)
}

export interface RowReceiver_cockroach35931 {
    function push()
}

struct InboundStreamInfo_cockroach35931 {
    receiver: RowReceiver_cockroach35931,
}

export struct RowChannel_cockroach35931 {
    data_chan: Channel<struct {}>,
}

export function (mutable rc: &RowChannel_cockroach35931).push() {
    rc.data_chan.send(struct {} {})
}

function (mutable rc: &RowChannel_cockroach35931).init_with_buf_size_and_num_senders(mutable chan_buf_size: integer) {
    rc.data_chan = Channel<struct {}>::new(chan_buf_size)
}

struct FlowEntry_cockroach35931 {
    flow: &Flow_cockroach35931,
    inbound_streams: {integer: &InboundStreamInfo_cockroach35931},
}

struct FlowRegistry_cockroach35931 {
    export sync::Mutex,
    flows: {integer: &FlowEntry_cockroach35931},
}

function (mutable fr: &FlowRegistry_cockroach35931).get_entry_locked(mutable id: integer) -> &FlowEntry_cockroach35931 {
    let (mutable entry, mutable ok) = fr.flows[id]
    if not ok {
        entry = &FlowEntry_cockroach35931 {}
        fr.flows[id] = entry
    }
    return entry
}

function (mutable fr: &FlowRegistry_cockroach35931).cancel_pending_streams_locked(mutable id: integer) -> [RowReceiver_cockroach35931] {
    let mutable entry = fr.flows[id]
    let mutable pending_receivers = ([RowReceiver_cockroach35931])::with_length(0)
    for is_ in entry.inbound_streams.values() {
        pending_receivers = pending_receivers.appending(is_.receiver)
    }
    return pending_receivers
}

export struct Flow_cockroach35931 {
    id: integer,
    flow_registry: &FlowRegistry_cockroach35931,
    inbound_streams: {integer: &InboundStreamInfo_cockroach35931},
}

function (mutable f: &Flow_cockroach35931).cancel() {
    f.flow_registry.lock()
    let mutable timed_out_receivers = f.flow_registry.cancel_pending_streams_locked(f.id)
    f.flow_registry.unlock()
    for receiver in timed_out_receivers {
        receiver.push()
    }
}

export function (mutable fr: &FlowRegistry_cockroach35931).register_flow(mutable f: &Flow_cockroach35931, mutable inbound_streams: {integer: &InboundStreamInfo_cockroach35931}) {
    let mutable entry = fr.get_entry_locked(f.id)
    entry.flow = f
    entry.inbound_streams = inbound_streams
}

function make_flow_registry_cockroach35931() -> &FlowRegistry_cockroach35931 {
    return &FlowRegistry_cockroach35931 { flows: ({integer: &FlowEntry_cockroach35931})::new() }
}

export function cockroach35931() {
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
            let mutable fr = make_flow_registry_cockroach35931()
            let mutable left = &RowChannel_cockroach35931 {}
            left.init_with_buf_size_and_num_senders(1)
            let mutable right = &RowChannel_cockroach35931 {}
            right.init_with_buf_size_and_num_senders(1)
            let mutable inbound_streams = ({integer: &InboundStreamInfo_cockroach35931}) { 0: *InboundStreamInfo_cockroach35931 { receiver: left }, 1: *InboundStreamInfo_cockroach35931 { receiver: right } }
            left.push()
            let mutable flow = &Flow_cockroach35931 { id: 0, flow_registry: fr, inbound_streams: inbound_streams }
            fr.register_flow(flow, inbound_streams)
            flow.cancel()
        }() }
}
