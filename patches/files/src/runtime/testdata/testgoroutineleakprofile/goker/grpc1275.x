// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: grpc-go
 * Issue or PR  : https://github.com/grpc/grpc-go/pull/1275
 * Buggy version: (missing)
 * fix commit-id: 0669f3f89e0330e94bb13fa1ce8cc704aab50c9c
 * Flaky: 100/100
 */

module main

import os
import runtime.pprof
import time

function init() {
    register("Grpc1275", grpc1275)
}

struct RecvBuffer_grpc1275 {
    c: Channel<boolean>,
}

function (mutable b: &RecvBuffer_grpc1275).get() -> Channel<boolean> {
    return b.c
}

struct RecvBufferReader_grpc1275 {
    recv: &RecvBuffer_grpc1275,
}

export function (mutable r: &RecvBufferReader_grpc1275).read(mutable p: [byte]) -> (integer, Error) {
    wait race {
        r.recv.get().receive() => {
        }
    }
    return (0, nil)
}

interface Reader_grpc1275 {
    function read(p: [byte]) -> (integer, Error)
}

function read_full_grpc1275(mutable r: Reader_grpc1275, mutable buf: [byte]) -> (integer, Error) {
    let mutable n = 0
    while n < buf.length() {
        let (mutable nn, mutable err) = r.read(buf[n..])
        n += nn
        if err != nil {
            return (n, err)
        }
    }
    return (n, nil)
}

export struct Stream_grpc1275 {
    tr_reader: Reader_grpc1275,
}

export function (mutable s: &Stream_grpc1275).read(mutable p: [byte]) -> (integer, Error) {
    return read_full_grpc1275(s.tr_reader, p)
}

struct Http2Client_grpc1275 {
}

export function (mutable t: &Http2Client_grpc1275).close_stream(mutable s: &Stream_grpc1275) {
}

export function (mutable t: &Http2Client_grpc1275).new_stream() -> &Stream_grpc1275 {
    return &Stream_grpc1275 { tr_reader: &RecvBufferReader_grpc1275 { recv: &RecvBuffer_grpc1275 { c: Channel<boolean>::new() } } }
}

function test_inflight_stream_closing_grpc1275() {
    let mutable client = &Http2Client_grpc1275 {}
    let mutable stream = client.new_stream()
    let mutable donec = Channel<boolean>::new()
    concurrently { function() {
            defer close(donec)
            stream.read(([byte]) { 1 })
        }() }
    client.close_stream(stream)
    let mutable timeout = time::new_timer(300 * time::NANOSECOND)
    wait race {
        donec.receive() => {
            if not timeout.stop() {
                timeout.c.receive()
            }
        }
        timeout.c.receive() => {
        }
    }
}

export function grpc1275() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            test_inflight_stream_closing_grpc1275()
        }() }
}
