// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync
import sync.atomic

function init() {
    register("Cockroach35073", cockroach35073)
}

export newtype ConsumerStatus_cockroach35073 = uint32

export const NEED_MORE_ROWS_COCKROACH35073: ConsumerStatus_cockroach35073 = 0
export const DRAIN_REQUESTED_COCKROACH35073: ConsumerStatus_cockroach35073 = 1
export const CONSUMER_CLOSED_COCKROACH35073: ConsumerStatus_cockroach35073 = 2

const ROW_CHANNEL_BUF_SIZE_COCKROACH35073 = 16

const OUTBOX_BUF_ROWS_COCKROACH35073 = 16

struct RowSourceBase_cockroach35073 {
    consumer_status: ConsumerStatus_cockroach35073,
}

function (mutable rb: &RowSourceBase_cockroach35073).consumer_closed() {
    atomic::store_uint32(((&rb.consumer_status) as (&uint32)), (CONSUMER_CLOSED_COCKROACH35073 as uint32))
}

export newtype RowChannelMsg_cockroach35073 = integer

export struct RowChannel_cockroach35073 {
    private RowSourceBase_cockroach35073,
    data_chan: Channel<RowChannelMsg_cockroach35073>,
}

export function (mutable rc: &RowChannel_cockroach35073).consumer_closed() {
    rc.consumer_closed()
    wait race {
        rc.data_chan.receive() => {
        }
        _ => {
        }
    }
}

export function (mutable rc: &RowChannel_cockroach35073).push() -> ConsumerStatus_cockroach35073 {
    let mutable consumer_status = (atomic::load_uint32(((&rc.consumer_status) as (&uint32))) as ConsumerStatus_cockroach35073)
    when consumer_status is {
        NEED_MORE_ROWS_COCKROACH35073 => {
            rc.data_chan.send((0 as RowChannelMsg_cockroach35073))
        }
        DRAIN_REQUESTED_COCKROACH35073 => {
        }
        CONSUMER_CLOSED_COCKROACH35073 => {
        }
    }
    return consumer_status
}

export function (mutable rc: &RowChannel_cockroach35073).init_with_num_senders() {
    rc.init_with_buf_size_and_num_senders(ROW_CHANNEL_BUF_SIZE_COCKROACH35073)
}

function (mutable rc: &RowChannel_cockroach35073).init_with_buf_size_and_num_senders(mutable chan_buf_size: integer) {
    rc.data_chan = Channel<RowChannelMsg_cockroach35073>::new(chan_buf_size)
}

struct Outbox_cockroach35073 {
    export RowChannel_cockroach35073,
}

function (mutable m: &Outbox_cockroach35073).init() {
    m.RowChannel_cockroach35073.init_with_num_senders()
}

function (mutable m: &Outbox_cockroach35073).start(mutable wg: &sync::WaitGroup) {
    if wg != nil {
        wg.add(1)
    }
    concurrently { m.run(wg) }
}

function (mutable m: &Outbox_cockroach35073).run(mutable wg: &sync::WaitGroup) {
    if wg != nil {
        wg.done()
    }
}

export function cockroach35073() {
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
            let mutable outbox = &Outbox_cockroach35073 {}
            outbox.init()
            let mutable wg: sync::WaitGroup = sync::WaitGroup {}
            {
                let mutable i_1 = 0
                while i_1 < OUTBOX_BUF_ROWS_COCKROACH35073 {
                    outbox.push()
                    i_1 += 1
                }
            }
            let mutable blocked_pusher_wg: sync::WaitGroup = sync::WaitGroup {}
            blocked_pusher_wg.add(1)
            concurrently { function() {
                    outbox.push()
                    blocked_pusher_wg.done()
                }() }
            outbox.start(&wg)
            wg.wait()
            outbox.RowChannel_cockroach35073.push()
        }() }
}
