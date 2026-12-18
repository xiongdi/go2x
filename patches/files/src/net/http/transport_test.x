// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Tests for transport.go.
//
// More tests are in clientserver_test.go (for things testing both client & server for both
// HTTP/1 and HTTP/2). This

// X 0.0.3 — src/net/http/transport_test.x
module http_test

import bufio
import bytes
import compress.gzip
import context
import crypto.rand
import crypto.tls
import crypto.x509
import encoding.binary
import errors
import fmt
import x.token
import internal.nettrace
import io
import log
import math.rand as mrand
import net
import net.http
import net.http as .
import net.http.httptest
import net.http.httptrace
import net.http.httputil
import net.http.internal.testcert
import net.textproto
import net.url
import os
import reflect
import runtime
import slices
import strconv
import strings
import sync
import sync.atomic
import testing
import testing.iotest
import testing.synctest
import time
import "golang.org/x/net/http/httpguts"
import syscall

// host_port_handler writes back the client's "host:port".
let host_port_handler = function(w: ResponseWriter, mutable r: &Request) {
    if r.form_value("close") == "true" {
        w.header().set("Connection", "close")
    }
    w.header().set("X-Saw-Close", fmt::sprint(r.close))
    w.write(r.remote_addr as [byte])
    {
        let (c, ok) = response_writer_conn_for_testing(w)
        if ok {
            fmt::fprintf(w, ", %T %p", c, c)
        }
    }
} as HandlerFunc

// TestCloseConn is a net.Conn tracked by a testConnSet.
struct TestCloseConn {
    export conn: net::Conn,
    set: &TestConnSet,
}

export function (self_recv: TestCloseConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: TestCloseConn).read(b: [byte]) -> (integer, Error) {
    return self_recv.conn.read(b)
}

export function (self_recv: TestCloseConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: TestCloseConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: TestCloseConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: TestCloseConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (self_recv: TestCloseConn).write(b: [byte]) -> (integer, Error) {
    return self_recv.conn.write(b)
}

export function (mutable c: &TestCloseConn).close() -> Error {
    c.set.remove(c)
    return c.conn.close()
}

// TestConnSet tracks a set of TCP connections and whether they've
// been closed.
struct TestConnSet {
    t: &testing::T,
    mu: sync::Mutex,
    closed: {net::Conn: boolean},
    list: [net::Conn],
}

function (mutable tcs: &TestConnSet).insert(c: net::Conn) {
    tcs.mu.lock()
    defer tcs.mu.unlock()
    tcs.closed[c] = false
    tcs.list = tcs.list.appending(c)
}

function (mutable tcs: &TestConnSet).remove(c: net::Conn) {
    tcs.mu.lock()
    defer tcs.mu.unlock()
    tcs.closed[c] = true
}

// some tests use this to manage raw tcp connections for later inspection
function make_test_dial(t: &testing::T) -> (&TestConnSet, (string, string) -> (net::Conn, Error)) {
    let mutable conn_set = &TestConnSet { t: t, closed: ({net::Conn: boolean})::new() }
    let dial = function(n: string, addr: string) -> (net::Conn, Error) {
        let (c, err) = net::dial(n, addr)
        if err != nil {
            return (nil, err)
        }
        let tc = &TestCloseConn { conn: c, set: conn_set }
        conn_set.insert(tc)
        return (tc, nil)
    }
    return (conn_set, dial)
}

function (mutable tcs: &TestConnSet).check(mutable t: &testing::T) {
    tcs.mu.lock()
    defer tcs.mu.unlock()
    {
        let mutable i = 4
        while i >= 0 {
            for (i, c) in tcs.list {
                if tcs.closed[c] {
                    continue
                }
                if i != 0 {
                    tcs.mu.unlock()
                    time::sleep(50 * time::MILLISECOND)
                    tcs.mu.lock()
                    continue
                }
                t.errorf("TCP connection #%d, %p (of %d total) was not closed", i + 1, c, tcs.list.length())
            }
            i -= 1
        }
    }
}

export function test_reuse_request(t: &testing::T) {
    run(t, test_reuse_request_inner)
}

function test_reuse_request_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.write("{}" as [byte])
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (req, _) = new_request("GET", ts.url, nil)
    let (mutable res, mutable err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    err = res.body.close()
    if err != nil {
        t.fatal(err)
    }
    (res, err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    err = res.body.close()
    if err != nil {
        t.fatal(err)
    }
}

// Two subsequent requests and verify their response is the same.
// The response from the server is our own IP:port
export function test_transport_keep_alives(t: &testing::T) {
    run(t, test_transport_keep_alives_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_keep_alives_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let mutable c = ts.client()
    for disable_keep_alive in (([boolean]) { false, true }) {
        (assert_as<&Transport>(c.transport)).disable_keep_alives = disable_keep_alive
        let fetch = function(n: integer) -> string {
            let (res, mutable err) = c.get(ts.url)
            if err != nil {
                t.fatalf("error in disableKeepAlive=%v, req #%d, GET: %v", disable_keep_alive, n, err)
            }
            let (body, _re_0_1) = io::read_all(res.body)
            err = _re_0_1
            if err != nil {
                t.fatalf("error in disableKeepAlive=%v, req #%d, ReadAll: %v", disable_keep_alive, n, err)
            }
            return body as string
        }
        let body1 = fetch(1)
        let body2 = fetch(2)
        let bodies_differ = body1 != body2
        if bodies_differ != disable_keep_alive {
            t.errorf("error in disableKeepAlive=%v. unexpected bodiesDiffer=%v; body1=%q; body2=%q", disable_keep_alive, bodies_differ, body1, body2)
        }
    }
}

export function test_transport_connection_close_on_response(t: &testing::T) {
    run(t, test_transport_connection_close_on_response_inner, http3_skipped_mode)
}

function test_transport_connection_close_on_response_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let (mutable conn_set, test_dial) = make_test_dial(t)
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.dial = test_dial
    for connection_close in (([boolean]) { false, true }) {
        let fetch = function(n: integer) -> string {
            let mutable req = &Request {}
            let mutable err: Error = nil
            (req.url, err) = url::parse(ts.url + fmt::sprintf("/?close=%v", connection_close))
            if err != nil {
                t.fatalf("URL parse error: %v", err)
            }
            req.method = "GET"
            req.proto = "HTTP/1.1"
            req.proto_major = 1
            req.proto_minor = 1
            let (res, _re_1_1) = c.do(req)
            err = _re_1_1
            if err != nil {
                t.fatalf("error in connectionClose=%v, req #%d, Do: %v", connection_close, n, err)
            }
            defer res.body.close()
            let (body, _re_2_1) = io::read_all(res.body)
            err = _re_2_1
            if err != nil {
                t.fatalf("error in connectionClose=%v, req #%d, ReadAll: %v", connection_close, n, err)
            }
            return body as string
        }
        let body1 = fetch(1)
        let body2 = fetch(2)
        let bodies_differ = body1 != body2
        if bodies_differ != connection_close {
            t.errorf("error in connectionClose=%v. unexpected bodiesDiffer=%v; body1=%q; body2=%q", connection_close, bodies_differ, body1, body2)
        }
        tr.close_idle_connections()
    }
    conn_set.check(t)
}

// test_transport_connection_close_on_request tests that the Transport's doesn't reuse
// an underlying TCP connection after making an http.Request with Request.Close set.
// It tests the behavior by making an HTTP request to a server which
// describes the source connection it got (remote port number +
// address of its net.Conn).
export function test_transport_connection_close_on_request(t: &testing::T) {
    run(t, test_transport_connection_close_on_request_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_connection_close_on_request_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let (mutable conn_set, test_dial) = make_test_dial(t)
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.dial = test_dial
    for req_close in (([boolean]) { false, true }) {
        let fetch = function(n: integer) -> string {
            let mutable req = &Request {}
            let mutable err: Error = nil
            (req.url, err) = url::parse(ts.url)
            if err != nil {
                t.fatalf("URL parse error: %v", err)
            }
            req.method = "GET"
            req.proto = "HTTP/1.1"
            req.proto_major = 1
            req.proto_minor = 1
            req.close = req_close
            let (res, _re_3_1) = c.do(req)
            err = _re_3_1
            if err != nil {
                t.fatalf("error in Request.Close=%v, req #%d, Do: %v", req_close, n, err)
            }
            {
                let got = res.header.get("X-Saw-Close")
                let want = fmt::sprint(req_close)
                if got != want {
                    t.errorf("for Request.Close = %v; handler's X-Saw-Close was %v; want %v", req_close, got, not req_close)
                }
            }
            let (body, _re_4_1) = io::read_all(res.body)
            err = _re_4_1
            if err != nil {
                t.fatalf("for Request.Close=%v, on request %v/2: ReadAll: %v", req_close, n, err)
            }
            return body as string
        }
        let body1 = fetch(1)
        let body2 = fetch(2)
        let mutable got = 1
        if body1 != body2 {
            got += 1
        }
        let mutable want = 1
        if req_close {
            want = 2
        }
        if got != want {
            t.errorf("for Request.Close=%v: server saw %v unique connections, wanted %v\n\nbodies were: %q and %q", req_close, got, want, body1, body2)
        }
        tr.close_idle_connections()
    }
    conn_set.check(t)
}

// if the Transport's DisableKeepAlives is set, all requests should
// send Connection: close.
// HTTP/1-only (Connection: close doesn't exist in h2)
export function test_transport_connection_close_on_request_disable_keep_alive(t: &testing::T) {
    run(t, test_transport_connection_close_on_request_disable_keep_alive_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_connection_close_on_request_disable_keep_alive_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).disable_keep_alives = true
    let (res, err) = c.get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    if res.header.get("X-Saw-Close") != "true" {
        t.errorf("handler didn't see Connection: close ")
    }
}

// Test that Transport only sends one "Connection: close", regardless of
// how "close" was indicated.
export function test_transport_respect_request_wants_close(t: &testing::T) {
    run(t, test_transport_respect_request_wants_close_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_respect_request_wants_close_inner(mutable t: &testing::T, mode: TestMode) {
    let tests: [struct { disable_keep_alives: boolean, close: boolean }] = [struct { disable_keep_alives: boolean, close: boolean } { disable_keep_alives: false, close: false }, struct { disable_keep_alives: boolean, close: boolean } { disable_keep_alives: false, close: true }, struct { disable_keep_alives: boolean, close: boolean } { disable_keep_alives: true, close: false }, struct { disable_keep_alives: boolean, close: boolean } { disable_keep_alives: true, close: true }]
    for tc in tests {
        t.run(fmt::sprintf("DisableKeepAlive=%v,RequestClose=%v", tc.disable_keep_alives, tc.close), function(mutable t: &testing::T) {
            let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
            let mutable c = ts.client()
            (assert_as<&Transport>(c.transport)).disable_keep_alives = tc.disable_keep_alives
            let (mutable req, mutable err) = new_request("GET", ts.url, nil)
            if err != nil {
                t.fatal(err)
            }
            let mutable count = 0
            let trace = &httptrace::ClientTrace { wrote_header_field: function(key: string, field: [string]) {
                if key != "Connection" {
                    return
                }
                if httpguts::header_values_contains_token(field, "close") {
                    count += 1
                }
            } }
            req = req.with_context(httptrace::with_client_trace(req.context(), trace))
            req.close = tc.close
            let (res, _re_5_1) = c.do(req)
            err = _re_5_1
            if err != nil {
                t.fatal(err)
            }
            defer res.body.close()
            {
                let want = tc.disable_keep_alives or tc.close
                if count > 1 or (count == 1) != want {
                    t.errorf("expecting want:%v, got 'Connection: close':%d", want, count)
                }
            }
        })
    }
}

export function test_transport_idle_cache_keys(t: &testing::T) {
    run(t, test_transport_idle_cache_keys_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_idle_cache_keys_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    {
        let e = 0
        let g = tr.idle_conn_keys_for_testing().length()
        if e != g {
            t.errorf("After CloseIdleConnections expected %d idle conn cache keys; got %d", e, g)
        }
    }
    let (resp, err) = c.get(ts.url)
    if err != nil {
        t.error(err)
    }
    io::read_all(resp.body)
    let keys = tr.idle_conn_keys_for_testing()
    {
        let e = 1
        let g = keys.length()
        if e != g {
            t.fatalf("After Get expected %d idle conn cache keys; got %d", e, g)
        }
    }
    {
        let e = "|http|" + ts.listener.addr().string()
        if keys[0] != e {
            t.errorf("Expected idle cache key %q; got %q", e, keys[0])
        }
    }
    tr.close_idle_connections()
    {
        let e = 0
        let g = tr.idle_conn_keys_for_testing().length()
        if e != g {
            t.errorf("After CloseIdleConnections expected %d idle conn cache keys; got %d", e, g)
        }
    }
}

// Tests that the HTTP transport re-uses connections when a client
// reads to the end of a response Body without closing it.
export function test_transport_read_to_end_reuses_conn(t: &testing::T) {
    run(t, test_transport_read_to_end_reuses_conn_inner)
}

function test_transport_read_to_end_reuses_conn_inner(mutable t: &testing::T, mode: TestMode) {
    const MSG = "foobar"
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Remote-Addr", r.remote_addr)
        if r.url.path == "/chunked/" {
            w.write_header(200)
            (assert_as<Flusher>(w)).flush()
        } else {
            w.header().set("Content-Length", strconv::itoa(MSG.length()))
            w.write_header(200)
        }
        w.write(MSG as [byte])
    } as HandlerFunc).ts
    for (pi, path) in (([string]) { "/content-length/", "/chunked/" }) {
        let want_len = ([integer]) { MSG.length(), -1 }[pi]
        let mutable addr_seen = ({string: integer})::new()
        for _ in 0..<3 {
            let (res, mutable err) = ts.client().get(ts.url + path)
            if err != nil {
                t.errorf("Get %s: %v", path, err)
                continue
            }
            defer res.body.close()
            if res.content_length != want_len as int64 {
                t.errorf("%s res.ContentLength = %d; want %d", path, res.content_length, want_len)
            }
            let (got, _re_6_1) = io::read_all(res.body)
            err = _re_6_1
            if got as string != MSG or err != nil {
                t.errorf("%s ReadAll(Body) = %q, %v; want %q, nil", path, got as string, err, MSG)
            }
            addr_seen[res.header.get("Remote-Addr")] += 1
        }
        if addr_seen.length() != 1 {
            t.errorf("for %s, server saw %d distinct client addresses; want 1", path, addr_seen.length())
        }
    }
}

// In HTTP/1, if a response body has not been fully read by the time it is
// closed, we try to drain it, up to a maximum byte and time limit. If we
// manage to drain it before the next request, the connection is re-used;
// otherwise, a new connection is made.
export function test_transport_not_read_to_end_connection_reuse(t: &testing::T) {
    run(t, test_transport_not_read_to_end_connection_reuse_inner, ([TestMode]) { HTTP1_MODE, HTTPS1_MODE })
}

function test_transport_not_read_to_end_connection_reuse_inner(mutable t: &testing::T, mode: TestMode) {
    let tests: [struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean }] = [struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "unconsumed body within drain limit",
        body_len: 200 * 1024,
        time_between_reqs: http::max_post_close_read_time,
        want_reuse: true,
    }, struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "unconsumed body within drain limit with known length",
        body_len: 200 * 1024,
        content_len_known: true,
        time_between_reqs: http::max_post_close_read_time,
        want_reuse: true,
    }, struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "unconsumed body larger than drain limit",
        body_len: 500 * 1024,
        time_between_reqs: http::max_post_close_read_time,
        want_reuse: false,
    }, struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "unconsumed body larger than drain limit with known length",
        body_len: 500 * 1024,
        content_len_known: true,
        time_between_reqs: http::max_post_close_read_time,
        want_reuse: false,
    }, struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "new requests start before drain for old requests are finished",
        body_len: 200 * 1024,
        time_between_reqs: 0,
        response_time: time::MINUTE,
        want_reuse: false,
    }, struct { name: string, body_len: integer, content_len_known: boolean, head_request: boolean, time_between_reqs: time::Duration, response_time: time::Duration, want_reuse: boolean } {
        name: "unconsumed body larger than drain limit for HEAD request",
        body_len: 500 * 1024,
        head_request: true,
        want_reuse: true,
    }]
    for tc in tests {
        let subtest = function(mutable t: &testing::T) {
            let mutable addr_seen = ({string: integer})::new()
            let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
                addr_seen[r.remote_addr] += 1
                time::sleep(tc.response_time)
                if tc.content_len_known {
                    w.header().add("Content-Length", strconv::itoa(tc.body_len))
                }
                w.write(slices::repeat("a" as [byte], tc.body_len))
            } as HandlerFunc, opt_fake_net).ts
            let mutable wg = sync::WaitGroup {}
            for _ in 0..<10 {
                wg.go(function() {
                    let mutable method = http::METHOD_GET
                    if tc.head_request {
                        method = http::METHOD_HEAD
                    }
                    let (ctx, cancel) = context::with_cancel(context::background())
                    let (req, mutable err) = http::new_request_with_context(ctx, method, ts.url, nil)
                    if err != nil {
                        log::fatal(err)
                    }
                    let (resp, _re_7_1) = ts.client().do(req)
                    err = _re_7_1
                    if err != nil {
                        t.fatal(err)
                    }
                    if resp.status_code != http::STATUS_OK {
                        t.errorf("expected HTTP 200, got: %v", resp.status_code)
                    }
                    resp.body.close()
                    cancel()
                    {
                        let (n, err) = resp.body.read(([byte])::with_length(0))
                        if n != 0 or err == nil {
                            t.errorf("read after body has been closed should not succeed, but read %v byte with %v error", n, err)
                        }
                    }
                })
                time::sleep(tc.time_between_reqs)
                synctest::wait()
            }
            wg.wait()
            if (addr_seen.length() == 1) != tc.want_reuse {
                t.errorf("want connection reuse to be %v, but %v connections were created", tc.want_reuse, addr_seen.length())
            }
        }
        t.run(tc.name, function(t: &testing::T) {
            synctest::test(t, subtest)
        })
    }
}

export function test_transport_max_per_host_idle_conns(t: &testing::T) {
    run(t, test_transport_max_per_host_idle_conns_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_max_per_host_idle_conns_inner(mutable t: &testing::T, mode: TestMode) {
    let stop = Channel<struct {}>::new()
    defer stop.close()
    let resch = Channel<string>::new()
    let got_req = Channel<boolean>::new()
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        got_req.send(true)
        let mutable msg: string = ""
        wait race {
            stop.receive() => {
                return
            }
            msg = resch.receive() => {
            }
        }
        let (_, err) = w.write(msg as [byte])
        if err != nil {
            t.errorf("Write: %v", err)
            return
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let max_idle_conns_per_host = 2
    tr.max_idle_conns_per_host = max_idle_conns_per_host
    let donech = Channel<boolean>::new()
    let do_req = function() {
        defer function() {
            wait race {
                stop.receive() => {
                    return
                }
                donech.send(t.failed()) => {
                }
            }
        }()
        let (resp, err) = c.get(ts.url)
        if err != nil {
            t.error(err)
            return
        }
        {
            let (_, err) = io::read_all(resp.body)
            if err != nil {
                t.errorf("ReadAll: %v", err)
                return
            }
        }
    }
    concurrently { do_req() }
    got_req.receive()
    concurrently { do_req() }
    got_req.receive()
    concurrently { do_req() }
    got_req.receive()
    {
        let e = 0
        let g = tr.idle_conn_keys_for_testing().length()
        if e != g {
            t.fatalf("Before writes, expected %d idle conn cache keys; got %d", e, g)
        }
    }
    resch.send("res1")
    donech.receive()
    let keys = tr.idle_conn_keys_for_testing()
    {
        let e = 1
        let g = keys.length()
        if e != g {
            t.fatalf("after first response, expected %d idle conn cache keys; got %d", e, g)
        }
    }
    let addr = ts.listener.addr().string()
    let cache_key = "|http|" + addr
    if keys[0] != cache_key {
        t.fatalf("Expected idle cache key %q; got %q", cache_key, keys[0])
    }
    {
        let e = 1
        let g = tr.idle_conn_count_for_testing("http", addr)
        if e != g {
            t.errorf("after first response, expected %d idle conns; got %d", e, g)
        }
    }
    resch.send("res2")
    donech.receive()
    {
        let g = tr.idle_conn_count_for_testing("http", addr)
        let w = 2
        if g != w {
            t.errorf("after second response, idle conns = %d; want %d", g, w)
        }
    }
    resch.send("res3")
    donech.receive()
    {
        let g = tr.idle_conn_count_for_testing("http", addr)
        let w = max_idle_conns_per_host
        if g != w {
            t.errorf("after third response, idle conns = %d; want %d", g, w)
        }
    }
}

export function test_transport_max_conns_per_host_include_dial_in_progress(t: &testing::T) {
    run(t, test_transport_max_conns_per_host_include_dial_in_progress_inner, http3_skipped_mode)
}

function test_transport_max_conns_per_host_include_dial_in_progress_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (_, err) = w.write("foo" as [byte])
        if err != nil {
            t.fatalf("Write: %v", err)
        }
    } as HandlerFunc).ts
    let c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let dial_started = Channel<struct {}>::new()
    let stall_dial = Channel<struct {}>::new()
    tr.dial = function(network: string, addr: string) -> (net::Conn, Error) {
        dial_started.send(struct {})
        stall_dial.receive()
        return net::dial(network, addr)
    }
    tr.disable_keep_alives = true
    tr.max_conns_per_host = 1
    let pre_dial = Channel<struct {}>::new()
    let req_complete = Channel<struct {}>::new()
    let do_req = function(req_id: string) {
        let (mutable req, _) = new_request("GET", ts.url, nil)
        let trace = &httptrace::ClientTrace { get_conn: function(host_port: string) {
            pre_dial.send(struct {})
        } }
        req = req.with_context(httptrace::with_client_trace(req.context(), trace))
        let (resp, mutable err) = tr.round_trip(req)
        if err != nil {
            t.errorf("unexpected error for request %s: %v", req_id, err)
        }
        (_, err) = io::read_all(resp.body)
        if err != nil {
            t.errorf("unexpected error for request %s: %v", req_id, err)
        }
        req_complete.send(struct {})
    }
    concurrently { do_req("req1") }
    pre_dial.receive()
    dial_started.receive()
    concurrently { do_req("req2") }
    pre_dial.receive()
    wait race {
        dial_started.receive() => {
            t.error("req2 dial started while req1 dial in progress")
            return
        }
        _ => {
        }
    }
    stall_dial.send(struct {})
    req_complete.receive()
    dial_started.receive()
    stall_dial.send(struct {})
    req_complete.receive()
}

export function test_transport_max_conns_per_host(t: &testing::T) {
    run(t, test_transport_max_conns_per_host_inner, ([TestMode]) { HTTP1_MODE, HTTPS1_MODE, HTTP2_MODE })
}

function test_transport_max_conns_per_host_inner(mutable t: &testing::T, mode: TestMode) {
    cond_skip_http2(t)
    let h = function(w: ResponseWriter, r: &Request) {
        let (_, err) = w.write("foo" as [byte])
        if err != nil {
            t.fatalf("Write: %v", err)
        }
    } as HandlerFunc
    let mutable ts = new_client_server_test(t, mode, h).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.max_conns_per_host = 1
    let mutable mu = sync::Mutex {}
    let mutable conns: [net::Conn] = nil
    let mutable dial_cnt: int32 = 0
    let mutable got_conn_cnt: int32 = 0
    let mutable tls_handshake_cnt: int32 = 0
    tr.dial = function(network: string, addr: string) -> (net::Conn, Error) {
        atomic::add_int32(&dial_cnt, 1)
        let (c, err) = net::dial(network, addr)
        mu.lock()
        defer mu.unlock()
        conns = conns.appending(c)
        return (c, err)
    }
    let do_req = function() {
        let trace = &httptrace::ClientTrace { got_conn: function(conn_info: httptrace::GotConnInfo) {
            if not conn_info.reused {
                atomic::add_int32(&got_conn_cnt, 1)
            }
        }, tls_handshake_start: function() {
            atomic::add_int32(&tls_handshake_cnt, 1)
        } }
        let (mutable req, _) = new_request("GET", ts.url, nil)
        req = req.with_context(httptrace::with_client_trace(req.context(), trace))
        let (resp, mutable err) = c.do(req)
        if err != nil {
            t.fatalf("request failed: %v", err)
        }
        defer resp.body.close()
        (_, err) = io::read_all(resp.body)
        if err != nil {
            t.fatalf("read body failed: %v", err)
        }
    }
    let mutable wg = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < 10 {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                do_req()
            }() }
            i += 1
        }
    }
    wg.wait()
    let mutable expected = tr.max_conns_per_host as int32
    if dial_cnt != expected {
        t.errorf("round 1: too many dials: %d != %d", dial_cnt, expected)
    }
    if got_conn_cnt != expected {
        t.errorf("round 1: too many get connections: %d != %d", got_conn_cnt, expected)
    }
    if ts.tls != nil and tls_handshake_cnt != expected {
        t.errorf("round 1: too many tls handshakes: %d != %d", tls_handshake_cnt, expected)
    }
    if t.failed() {
        t.fail_now()
    }
    mu.lock()
    for c in conns {
        c.close()
    }
    conns = nil
    mu.unlock()
    tr.close_idle_connections()
    do_req()
    expected += 1
    if dial_cnt != expected {
        t.errorf("round 2: too many dials: %d", dial_cnt)
    }
    if got_conn_cnt != expected {
        t.errorf("round 2: too many get connections: %d != %d", got_conn_cnt, expected)
    }
    if ts.tls != nil and tls_handshake_cnt != expected {
        t.errorf("round 2: too many tls handshakes: %d != %d", tls_handshake_cnt, expected)
    }
}

export function test_transport_max_conns_per_host_dial_cancellation(t: &testing::T) {
    run(t, test_transport_max_conns_per_host_dial_cancellation_inner, test_not_parallel, ([TestMode]) { HTTP1_MODE, HTTPS1_MODE, HTTP2_MODE })
}

function test_transport_max_conns_per_host_dial_cancellation_inner(mutable t: &testing::T, mode: TestMode) {
    cond_skip_http2(t)
    let h = function(w: ResponseWriter, r: &Request) {
        let (_, err) = w.write("foo" as [byte])
        if err != nil {
            t.fatalf("Write: %v", err)
        }
    } as HandlerFunc
    let mutable cst = new_client_server_test(t, mode, h)
    defer cst.close()
    let mutable ts = cst.ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.max_conns_per_host = 1
    let (ctx, cancel) = context::with_cancel(context::background())
    defer cancel()
    set_pending_dial_hooks(cancel, nil)
    defer set_pending_dial_hooks(nil, nil)
    let (mutable req, _) = new_request_with_context(ctx, "GET", ts.url, nil)
    let (_, mutable err) = c.do(req)
    if not errors::is_(err, context::canceled) {
        t.errorf("expected error %v, got %v", context::canceled, err)
    }
    set_pending_dial_hooks(nil, nil)
    (req, _) = new_request("GET", ts.url, nil)
    let (resp, _re_8_1) = c.do(req)
    err = _re_8_1
    if err != nil {
        t.fatalf("request failed: %v", err)
    }
    defer resp.body.close()
    (_, err) = io::read_all(resp.body)
    if err != nil {
        t.fatalf("read body failed: %v", err)
    }
}

export function test_transport_removes_dead_idle_connections(t: &testing::T) {
    run(t, test_transport_removes_dead_idle_connections_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_removes_dead_idle_connections_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        io::write_string(w, r.remote_addr)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let do_req = function(name: string) {
        let (res, mutable err) = c.post(ts.url, "", nil)
        if err != nil {
            t.fatalf("%s: %v", name, err)
        }
        if res.status_code != 200 {
            t.fatalf("%s: %v", name, res.status)
        }
        defer res.body.close()
        let (slurp, _re_9_1) = io::read_all(res.body)
        err = _re_9_1
        if err != nil {
            t.fatalf("%s: %v", name, err)
        }
        t.logf("%s: ok (%q)", name, slurp)
    }
    do_req("first")
    let keys1 = tr.idle_conn_keys_for_testing()
    ts.close_client_connections()
    let mutable keys2: [string] = nil
    wait_condition(t, 10 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        keys2 = tr.idle_conn_keys_for_testing()
        if keys2.length() != 0 {
            if d > 0 {
                t.logf("Transport hasn't noticed idle connection's death in %v.\nbefore: %q\n after: %q\n", d, keys1, keys2)
            }
            return false
        }
        return true
    })
    do_req("second")
}

// Test that the Transport notices when a server hangs up on its
// unexpectedly (a keep-alive connection is closed).
export function test_transport_server_closing_unexpectedly(t: &testing::T) {
    run(t, test_transport_server_closing_unexpectedly_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_server_closing_unexpectedly_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, host_port_handler).ts
    let mutable c = ts.client()
    let fetch = function(n: integer, mutable retries: integer) -> string {
        let cond_fatalf = function(format: string, arg: [any]...) {
            if retries <= 0 {
                t.fatalf(format, arg...)
            }
            t.logf("retrying shortly after expected error: " + format, arg...)
            time::sleep(time::SECOND / (retries as time::Duration))
        }
        while retries >= 0 {
            retries -= 1
            let (res, mutable err) = c.get(ts.url)
            if err != nil {
                cond_fatalf("error in req #%d, GET: %v", n, err)
                continue
            }
            let (body, _re_10_1) = io::read_all(res.body)
            err = _re_10_1
            if err != nil {
                cond_fatalf("error in req #%d, ReadAll: %v", n, err)
                continue
            }
            res.body.close()
            return body as string
        }
        panic("unreachable")
    }
    let body1 = fetch(1, 0)
    let body2 = fetch(2, 0)
    export_close_transport_conns_abruptly(assert_as<&Transport>(c.transport))
    let body3 = fetch(3, 5)
    if body1 != body2 {
        t.errorf("expected body1 and body2 to be equal")
    }
    if body2 == body3 {
        t.errorf("expected body2 and body3 to be different")
    }
}

// Test for https://golang.org/issue/2616 (appropriate issue number)
// This fails pretty reliably with GOMAXPROCS=100 or something high.
export function test_stress_surprise_server_closes(t: &testing::T) {
    run(t, test_stress_surprise_server_closes_inner, ([TestMode]) { HTTP1_MODE })
}

function test_stress_surprise_server_closes_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping test in short mode")
    }
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Length", "5")
        w.header().set("Content-Type", "text/plain")
        w.write("Hello" as [byte])
        (assert_as<Flusher>(w)).flush()
        let (conn, mutable buf, _) = (assert_as<Hijacker>(w)).hijack()
        buf.writer.flush()
        conn.close()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    const NUM_CLIENTS = 20
    const REQS_PER_CLIENT = 25
    let mutable wg = sync::WaitGroup {}
    wg.add(NUM_CLIENTS * REQS_PER_CLIENT)
    {
        let mutable i = 0
        while i < NUM_CLIENTS {
            concurrently { function() {
                {
                    let mutable i = 0
                    while i < REQS_PER_CLIENT {
                        let (res, err) = c.get(ts.url)
                        if err == nil {
                            res.body.close()
                        }
                        wg.done()
                        i += 1
                    }
                }
            }() }
            i += 1
        }
    }
    wg.wait()
}

// test_transport_head_responses verifies that we deal with Content-Lengths
// with no bodies properly
export function test_transport_head_responses(t: &testing::T) {
    run(t, test_transport_head_responses_inner)
}

function test_transport_head_responses_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method != "HEAD" {
            panic("expected HEAD; got " + r.method)
        }
        w.header().set("Content-Length", "123")
        w.write_header(200)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    {
        let mutable i = 0
        while i < 2 {
            let (res, err) = c.head(ts.url)
            if err != nil {
                t.errorf("error on loop %d: %v", i, err)
                i += 1
                continue
            }
            {
                let e = "123"
                let g = res.header.get("Content-Length")
                if e != g {
                    t.errorf("loop %d: expected Content-Length header of %q, got %q", i, e, g)
                }
            }
            {
                let e = 123 as int64
                let g = res.content_length
                if e != g {
                    t.errorf("loop %d: expected res.ContentLength of %v, got %v", i, e, g)
                }
            }
            {
                let (all, err) = io::read_all(res.body)
                if err != nil {
                    t.errorf("loop %d: Body ReadAll: %v", i, err)
                } else if all.length() != 0 {
                    t.errorf("Bogus body %q", all)
                }
            }
            i += 1
        }
    }
}

// test_transport_head_chunked_response verifies that we ignore chunked transfer-encoding
// on responses to HEAD requests.
export function test_transport_head_chunked_response(t: &testing::T) {
    run(t, test_transport_head_chunked_response_inner, ([TestMode]) { HTTP1_MODE }, test_not_parallel)
}

function test_transport_head_chunked_response_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method != "HEAD" {
            panic("expected HEAD; got " + r.method)
        }
        w.header().set("Transfer-Encoding", "chunked")
        w.header().set("x-client-ipport", r.remote_addr)
        w.write_header(200)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let did_read = Channel<boolean>::new()
    set_read_loop_before_next_read_hook(function() {
        did_read.send(true)
    })
    defer set_read_loop_before_next_read_hook(nil)
    let (res1, mutable err) = c.head(ts.url)
    did_read.receive()
    if err != nil {
        t.fatalf("request 1 error: %v", err)
    }
    let (res2, _re_11_1) = c.head(ts.url)
    err = _re_11_1
    did_read.receive()
    if err != nil {
        t.fatalf("request 2 error: %v", err)
    }
    {
        let v1 = res1.header.get("x-client-ipport")
        let v2 = res2.header.get("x-client-ipport")
        if v1 != v2 {
            t.errorf("ip/ports differed between head requests: %q vs %q", v1, v2)
        }
    }
}

let round_trip_tests: [struct { accept: string, expect_accept: string, compressed: boolean }] = [struct { accept: string, expect_accept: string, compressed: boolean } { accept: "", expect_accept: "gzip", compressed: false }, struct { accept: string, expect_accept: string, compressed: boolean } { accept: "foo", expect_accept: "foo", compressed: false }, struct { accept: string, expect_accept: string, compressed: boolean } { accept: "gzip", expect_accept: "gzip", compressed: true }]

// Test that the modification made to the Request by the RoundTripper is cleaned up
export function test_round_trip_gzip(t: &testing::T) {
    run(t, test_round_trip_gzip_inner, http3_skipped_mode)
}

function test_round_trip_gzip_inner(mutable t: &testing::T, mode: TestMode) {
    const RESPONSE_BODY = "test response body"
    let mutable ts = new_client_server_test(t, mode, function(rw: ResponseWriter, mutable req: &Request) {
        let accept = req.header.get("Accept-Encoding")
        {
            let expect = req.form_value("expect_accept")
            if accept != expect {
                t.errorf("in handler, test %v: Accept-Encoding = %q, want %q", req.form_value("testnum"), accept, expect)
            }
        }
        if accept == "gzip" {
            rw.header().set("Content-Encoding", "gzip")
            let mutable gz = gzip::new_writer(rw)
            gz.write(RESPONSE_BODY as [byte])
            gz.close()
        } else {
            rw.header().set("Content-Encoding", accept)
            rw.write(RESPONSE_BODY as [byte])
        }
    } as HandlerFunc).ts
    let mutable tr = assert_as<&Transport>(ts.client().transport)
    for (i, test) in round_trip_tests {
        let (req, _) = new_request("GET", fmt::sprintf("%s/?testnum=%d&expect_accept=%s", ts.url, i, test.expect_accept), nil)
        if test.accept != "" {
            req.header.set("Accept-Encoding", test.accept)
        }
        let (res, mutable err) = tr.round_trip(req)
        if err != nil {
            t.errorf("%d. RoundTrip: %v", i, err)
            continue
        }
        let mutable body: [byte] = nil
        if test.compressed {
            let mutable r: &gzip::Reader = nil
            (r, err) = gzip::new_reader(res.body)
            if err != nil {
                t.errorf("%d. gzip NewReader: %v", i, err)
                continue
            }
            (body, err) = io::read_all(r)
            res.body.close()
        } else {
            (body, err) = io::read_all(res.body)
        }
        if err != nil {
            t.errorf("%d. Error: %q", i, err)
            continue
        }
        {
            let g = body as string
            let e = RESPONSE_BODY
            if g != e {
                t.errorf("%d. body = %q; want %q", i, g, e)
            }
        }
        {
            let g = req.header.get("Accept-Encoding")
            let e = test.accept
            if g != e {
                t.errorf("%d. Accept-Encoding = %q; want %q (it was mutated, in violation of RoundTrip contract)", i, g, e)
            }
        }
        {
            let g = res.header.get("Content-Encoding")
            let e = test.accept
            if g != e {
                t.errorf("%d. Content-Encoding = %q; want %q", i, g, e)
            }
        }
    }
}

export function test_transport_gzip(t: &testing::T) {
    run(t, test_transport_gzip_inner, http3_skipped_mode)
}

function test_transport_gzip_inner(mutable t: &testing::T, mode: TestMode) {
    const TEST_STRING = "The test string aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    const N_RAND_BYTES = 1024 * 1024
    let mutable ts = new_client_server_test(t, mode, function(rw: ResponseWriter, mutable req: &Request) {
        if req.method == "HEAD" {
            {
                let g = req.header.get("Accept-Encoding")
                if g != "" {
                    t.errorf("HEAD request sent with Accept-Encoding of %q; want none", g)
                }
            }
            return
        }
        {
            let g = req.header.get("Accept-Encoding")
            let e = "gzip"
            if g != e {
                t.errorf("Accept-Encoding = %q, want %q", g, e)
            }
        }
        rw.header().set("Content-Encoding", "gzip")
        let mutable w: io::Writer = rw
        let mutable buf = bytes::Buffer {}
        if req.form_value("chunked") == "0" {
            w = &buf
            defer io::copy(rw, &buf)
            defer function() {
                rw.header().set("Content-Length", strconv::itoa(buf.len()))
            }()
        }
        let mutable gz = gzip::new_writer(w)
        gz.write(TEST_STRING as [byte])
        if req.form_value("body") == "large" {
            io::copy_n(gz, rand::reader, N_RAND_BYTES)
        }
        gz.close()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    for chunked in (([string]) { "1", "0" }) {
        let (mutable res, mutable err) = c.get(ts.url + "/?body=large&chunked=" + chunked)
        if err != nil {
            t.fatalf("large get: %v", err)
        }
        let buf = ([byte])::with_length(TEST_STRING.length())
        let (mutable n, _re_12_1) = io::read_full(res.body, buf)
        err = _re_12_1
        if err != nil {
            t.fatalf("partial read of large response: size=%d, %v", n, err)
        }
        {
            let e = TEST_STRING
            let g = buf as string
            if e != g {
                t.errorf("partial read got %q, expected %q", g, e)
            }
        }
        res.body.close()
        (n, err) = res.body.read(buf)
        if n != 0 or err == nil {
            t.errorf("expected error post-closed large Read; got = %d, %v", n, err)
        }
        (res, err) = c.get(ts.url + "/?chunked=" + chunked)
        if err != nil {
            t.fatal(err)
        }
        let (body, _re_13_1) = io::read_all(res.body)
        err = _re_13_1
        if err != nil {
            t.fatal(err)
        }
        {
            let g = body as string
            let e = TEST_STRING
            if g != e {
                t.fatalf("body = %q; want %q", g, e)
            }
        }
        {
            let g = res.header.get("Content-Encoding")
            let e = ""
            if g != e {
                t.fatalf("Content-Encoding = %q; want %q", g, e)
            }
        }
        (n, err) = res.body.read(buf)
        if n != 0 or err == nil {
            t.errorf("expected Read error after exhausted reads; got %d, %v", n, err)
        }
        res.body.close()
        (n, err) = res.body.read(buf)
        if n != 0 or err == nil {
            t.errorf("expected Read error after Close; got %d, %v", n, err)
        }
    }
    let (res, err) = c.head(ts.url)
    if err != nil {
        t.fatalf("Head: %v", err)
    }
    if res.status_code != 200 {
        t.errorf("Head status=%d; want=200", res.status_code)
    }
}

// A transport100Continue test exercises Transport behaviors when sending a
// request with an Expect: 100-continue header.
struct Transport100ContinueTest {
    t: &testing::T,
    reqdone: Channel<struct {}>,
    resp: &Response,
    resp_err: Error,
    conn: net::Conn,
    reader: &bufio::Reader,
}

const TRANSPORT100_CONTINUE_TEST_BODY = "request body"

// new_transport100_continue_test creates a Transport and sends an Expect: 100-continue
// request on it.
function new_transport100_continue_test(mutable t: &testing::T, timeout: time::Duration) -> &Transport100ContinueTest {
    let ln = new_local_listener(t)
    defer ln.close()
    let mutable test = &Transport100ContinueTest { t: t, reqdone: Channel<struct {}>::new() }
    let mutable tr = &Transport { expect_continue_timeout: timeout }
    concurrently { function() {
        defer test.reqdone.close()
        let body = strings::new_reader(TRANSPORT100_CONTINUE_TEST_BODY)
        let (mutable req, _) = new_request("PUT", "http://" + ln.addr().string(), body)
        req.header.set("Expect", "100-continue")
        req.content_length = TRANSPORT100_CONTINUE_TEST_BODY.length() as int64
        (test.resp, test.resp_err) = tr.round_trip(req)
        test.resp.body.close()
    }() }
    let (c, mutable err) = ln.accept()
    if err != nil {
        t.fatalf("Accept: %v", err)
    }
    t.cleanup(function() {
        c.close()
    })
    let br = bufio::new_reader(c)
    (_, err) = read_request(br)
    if err != nil {
        t.fatalf("ReadRequest: %v", err)
    }
    test.conn = c
    test.reader = br
    t.cleanup(function() {
        test.reqdone.receive()
        tr.close_idle_connections()
        let (got, _) = io::read_all(test.reader)
        if got.length() > 0 {
            t.fatalf("Transport sent unexpected bytes: %q", got)
        }
    })
    return test
}

// Transport100ContinueTest.respond sends response lines from the server to the transport.
function (mutable test: &Transport100ContinueTest).respond(lines: [string]...) {
    for line in lines {
        {
            let (_, err) = test.conn.write((line + "\r\n") as [byte])
            if err != nil {
                test.t.fatalf("Write: %v", err)
            }
        }
    }
    {
        let (_, err) = test.conn.write("\r\n" as [byte])
        if err != nil {
            test.t.fatalf("Write: %v", err)
        }
    }
}

// Transport100ContinueTest.want_body_sent ensures the transport has sent the request body to the server.
function (mutable test: &Transport100ContinueTest).want_body_sent() {
    let (got, err) = io::read_all(io::limit_reader(test.reader, TRANSPORT100_CONTINUE_TEST_BODY.length() as int64))
    if err != nil {
        test.t.fatalf("unexpected error reading body: %v", err)
    }
    {
        let got = got as string
        let want = TRANSPORT100_CONTINUE_TEST_BODY
        if got != want {
            test.t.fatalf("unexpected body: got %q, want %q", got, want)
        }
    }
}

// Transport100ContinueTest.want_request_done ensures the Transport.RoundTrip has completed with the expected status.
function (mutable test: &Transport100ContinueTest).want_request_done(want: integer) {
    test.reqdone.receive()
    if test.resp_err != nil {
        test.t.fatalf("unexpected RoundTrip error: %v", test.resp_err)
    }
    {
        let got = test.resp.status_code
        if got != want {
            test.t.fatalf("unexpected response code: got %v, want %v", got, want)
        }
    }
}

export function test_transport_expect100_continue_sent(t: &testing::T) {
    let mutable test = new_transport100_continue_test(t, 1 * time::HOUR)
    test.respond("HTTP/1.1 100 Continue")
    test.want_body_sent()
    test.respond("HTTP/1.1 200", "Content-Length: 0")
    test.want_request_done(200)
}

export function test_transport_expect100_continue200_response_no_conn_close(t: &testing::T) {
    let mutable test = new_transport100_continue_test(t, 1 * time::HOUR)
    test.respond("HTTP/1.1 200", "Content-Length: 0")
    test.want_body_sent()
    test.want_request_done(200)
}

export function test_transport_expect100_continue200_response_with_conn_close(t: &testing::T) {
    let mutable test = new_transport100_continue_test(t, 1 * time::HOUR)
    test.respond("HTTP/1.1 200", "Connection: close", "Content-Length: 0")
    test.want_request_done(200)
}

export function test_transport_expect100_continue500_response_no_conn_close(t: &testing::T) {
    let mutable test = new_transport100_continue_test(t, 1 * time::HOUR)
    test.respond("HTTP/1.1 500", "Content-Length: 0")
    test.want_body_sent()
    test.want_request_done(500)
}

export function test_transport_expect100_continue500_response_timeout(t: &testing::T) {
    let mutable test = new_transport100_continue_test(t, 5 * time::MILLISECOND)
    test.want_body_sent()
    test.respond("HTTP/1.1 200", "Content-Length: 0")
    test.want_request_done(200)
}

export function test_socks5_proxy(t: &testing::T) {
    run(t, test_socks5_proxy_inner, ([TestMode]) { HTTP1_MODE, HTTPS1_MODE, HTTP2_MODE })
}

function test_socks5_proxy_inner(mutable t: &testing::T, mode: TestMode) {
    let ch = Channel<string>::new(1)
    let l = new_local_listener(t)
    defer l.close()
    defer ch.close()
    let proxy = function(mutable t: &testing::T) {
        let (s, mutable err) = l.accept()
        if err != nil {
            t.errorf("socks5 proxy Accept(): %v", err)
            return
        }
        defer s.close()
        let buf: [byte; 22] = ([byte; 22])::zero()
        {
            let (_, err) = io::read_full(s, buf[..<3])
            if err != nil {
                t.errorf("socks5 proxy initial read: %v", err)
                return
            }
        }
        {
            let want: [byte] = [5, 1, 0]
            if not bytes::equal(buf[..<3], want) {
                t.errorf("socks5 proxy initial read: got %v, want %v", buf[..<3], want)
                return
            }
        }
        {
            let (_, err) = s.write([5, 0])
            if err != nil {
                t.errorf("socks5 proxy initial write: %v", err)
                return
            }
        }
        {
            let (_, err) = io::read_full(s, buf[..<4])
            if err != nil {
                t.errorf("socks5 proxy second read: %v", err)
                return
            }
        }
        {
            let want: [byte] = [5, 1, 0]
            if not bytes::equal(buf[..<3], want) {
                t.errorf("socks5 proxy second read: got %v, want %v", buf[..<3], want)
                return
            }
        }
        let mutable ip_len: integer = 0
        when buf[3] is {
            1 => {
                ip_len = net::I_PV4LEN
            }
            4 => {
                ip_len = net::I_PV6LEN
            }
            _ => {
                t.errorf("socks5 proxy second read: unexpected address type %v", buf[4])
                return
            }
        }
        {
            let (_, err) = io::read_full(s, buf[4..<ip_len + 6])
            if err != nil {
                t.errorf("socks5 proxy address read: %v", err)
                return
            }
        }
        let ip = buf[4..<ip_len + 4] as net::IP
        let port = binary::big_endian.uint16(buf[ip_len + 4..<ip_len + 6])
        buf[..<3].copy_from(([byte]) { 5, 0, 0 })
        {
            let (_, err) = s.write(buf[..<ip_len + 6])
            if err != nil {
                t.errorf("socks5 proxy connect write: %v", err)
                return
            }
        }
        ch.send(fmt::sprintf("proxy for %s:%d", ip, port))
        let target_host = net::join_host_port(ip.string(), strconv::itoa(port as integer))
        let (target_conn, _re_14_1) = net::dial("tcp", target_host)
        err = _re_14_1
        if err != nil {
            t.errorf("net.Dial failed")
            return
        }
        concurrently { io::copy(target_conn, s) }
        io::copy(s, target_conn)
        target_conn.close()
    }
    let (pu, err) = url::parse("socks5://" + l.addr().string())
    if err != nil {
        t.fatal(err)
    }
    let sentinel_header = "X-Sentinel"
    let sentinel_value = "12345"
    let h = function(w: ResponseWriter, r: &Request) {
        w.header().set(sentinel_header, sentinel_value)
    } as HandlerFunc
    for use_tls in (([boolean]) { false, true }) {
        t.run(fmt::sprintf("useTLS=%v", use_tls), function(mutable t: &testing::T) {
            let mutable ts = new_client_server_test(t, mode, h).ts
            concurrently { proxy(t) }
            let mutable c = ts.client()
            (assert_as<&Transport>(c.transport)).proxy = proxy_url(pu)
            let (r, mutable err) = c.head(ts.url)
            if err != nil {
                t.fatal(err)
            }
            if r.header.get(sentinel_header) != sentinel_value {
                t.errorf("Failed to retrieve sentinel value")
            }
            let got = ch.receive()
            ts.close()
            let (tsu, _re_15_1) = url::parse(ts.url)
            err = _re_15_1
            if err != nil {
                t.fatal(err)
            }
            let want = "proxy for " + tsu.host
            if got != want {
                t.errorf("got %q, want %q", got, want)
            }
        })
    }
}

export function test_transport_proxy(mutable t: &testing::T) {
    defer after_test(t)
    let test_cases: [struct { site_mode: TestMode, proxy_mode: TestMode }] = [struct { site_mode: TestMode, proxy_mode: TestMode } { site_mode: HTTP1_MODE, proxy_mode: HTTP1_MODE }, struct { site_mode: TestMode, proxy_mode: TestMode } { site_mode: HTTP1_MODE, proxy_mode: HTTPS1_MODE }, struct { site_mode: TestMode, proxy_mode: TestMode } { site_mode: HTTPS1_MODE, proxy_mode: HTTP1_MODE }, struct { site_mode: TestMode, proxy_mode: TestMode } { site_mode: HTTPS1_MODE, proxy_mode: HTTPS1_MODE }]
    for test_case in test_cases {
        let site_mode = test_case.site_mode
        let proxy_mode = test_case.proxy_mode
        t.run(fmt::sprintf("site=%v/proxy=%v", site_mode, proxy_mode), function(mutable t: &testing::T) {
            let site_ch = Channel<&Request>::new(1)
            let h1 = function(w: ResponseWriter, r: &Request) {
                site_ch.send(r)
            } as HandlerFunc
            let proxy_ch = Channel<&Request>::new(1)
            let h2 = function(w: ResponseWriter, r: &Request) {
                proxy_ch.send(r)
                if r.method == "CONNECT" {
                    let (hijacker, ok) = try_as<Hijacker>(w)
                    if not ok {
                        t.errorf("hijack not allowed")
                        return
                    }
                    let (client_conn, _, mutable err) = hijacker.hijack()
                    if err != nil {
                        t.errorf("hijacking failed")
                        return
                    }
                    let mutable res = &Response { status_code: STATUS_OK, proto: "HTTP/1.1", proto_major: 1, proto_minor: 1, header: Header::new() }
                    let (target_conn, _re_16_1) = net::dial("tcp", r.url.host)
                    err = _re_16_1
                    if err != nil {
                        t.errorf("net.Dial(%q) failed: %v", r.url.host, err)
                        return
                    }
                    {
                        let err = res.write(client_conn)
                        if err != nil {
                            t.errorf("Writing 200 OK failed: %v", err)
                            return
                        }
                    }
                    concurrently { io::copy(target_conn, client_conn) }
                    concurrently { function() {
                        io::copy(client_conn, target_conn)
                        target_conn.close()
                    }() }
                }
            } as HandlerFunc
            let mutable ts = new_client_server_test(t, site_mode, h1).ts
            let mutable proxy = new_client_server_test(t, proxy_mode, h2).ts
            let (pu, err) = url::parse(proxy.url)
            if err != nil {
                t.fatal(err)
            }
            let mutable c = proxy.client()
            if site_mode == HTTPS1_MODE {
                c = ts.client()
            }
            (assert_as<&Transport>(c.transport)).proxy = proxy_url(pu)
            {
                let (_, err) = c.head(ts.url)
                if err != nil {
                    t.error(err)
                }
            }
            let mutable got = proxy_ch.receive()
            (assert_as<&Transport>(c.transport)).close_idle_connections()
            ts.close()
            proxy.close()
            if site_mode == HTTPS1_MODE {
                if got.method != "CONNECT" {
                    t.errorf("Wrong method for secure proxying: %q", got.method)
                }
                let got_host = got.url.host
                let (pu, err) = url::parse(ts.url)
                if err != nil {
                    t.fatal("Invalid site URL")
                }
                {
                    let want_host = pu.host
                    if got_host != want_host {
                        t.errorf("Got CONNECT host %q, want %q", got_host, want_host)
                    }
                }
                let mutable next = site_ch.receive()
                if next.method != "HEAD" {
                    t.errorf("Wrong method at destination: %s", next.method)
                }
                {
                    let next_url = next.url.string()
                    if next_url != "/" {
                        t.errorf("Wrong URL at destination: %s", next_url)
                    }
                }
            } else {
                if got.method != "HEAD" {
                    t.errorf("Wrong method for destination: %q", got.method)
                }
                let got_url = got.url.string()
                let want_url = ts.url + "/"
                if got_url != want_url {
                    t.errorf("Got URL %q, want %q", got_url, want_url)
                }
            }
        })
    }
}

// test_transport_https_proxy_http2_pool_poisoning validates the fix for #83349.
// It used to be possible for us to negotiate HTTP/2 with an https:// proxy,
// and then add that proxy into the connection pool under the address of the
// target host (the one we're proxying *to*).
export function test_transport_https_proxy_http2_pool_poisoning(t: &testing::T) {
    cond_skip_http2(t)
    synctest::test(t, function(mutable t: &testing::T) {
        let mutable protocols = &Protocols {}
        protocols.set_http1(true)
        protocols.set_http2(true)
        let (cert, mutable err) = tls::x509_key_pair(testcert::localhost_cert, testcert::localhost_key)
        if err != nil {
            t.fatal(err)
        }
        let server_tls_conf = &tls::Config { certificates: [cert] }
        let mutable got_connect = atomic::Bool {}
        let mutable li = fake_net_listen()
        defer li.close()
        let mutable proxy = &Server { handler: function(w: ResponseWriter, r: &Request) {
            if r.proto_major != 1 {
                t.errorf("proxy received ProtoMajor=%v; want 1", r.proto_major)
            }
            if r.method == "CONNECT" {
                got_connect.store(true)
                w.write_header(STATUS_FORBIDDEN)
                return
            }
            if r.url.path == "/https" {
                t.errorf("proxy received HTTPS request")
            }
        } as HandlerFunc, tls_config: server_tls_conf, protocols: protocols }
        concurrently { proxy.serve_tls(li, "", "") }
        defer proxy.close()
        let (proxy_url_1, _) = url::parse("https://proxy.example.tld")
        let mutable tr = &Transport {
            dial_context: function(ctx: context::Context, network: string, address: string) -> (net::Conn, Error) {
                return (li.connect(), nil)
            },
            tls_client_config: &tls::Config { insecure_skip_verify: true },
            protocols: protocols,
            proxy: proxy_url(proxy_url_1),
        }
        defer tr.close_idle_connections()
        let (req1, _) = new_request("GET", "http://target.tld:443/http", nil)
        let (resp1, _re_17_1) = tr.round_trip(req1)
        err = _re_17_1
        if err != nil {
            t.fatalf("%v: %v", req1.url, err)
        }
        resp1.body.close()
        let (req2, _) = new_request("GET", "https://target.tld:443/https", nil)
        let (resp2, _re_18_1) = tr.round_trip(req2)
        err = _re_18_1
        if err == nil {
            resp2.body.close()
            t.fatalf("%v: unexpected success (want proxy error)", req2.url)
        }
        if not got_connect.load() {
            t.errorf("expected proxy to receive CONNECT; did not")
        }
    })
}

// Issue 74633: verify that a client will not indefinitely read a response from
// a proxy server that writes an infinite byte of stream, rather than
// responding with 200 OK.
export function test_proxy_with_infinite_header(mutable t: &testing::T) {
    defer after_test(t)
    let ln = new_local_listener(t)
    defer ln.close()
    let cancelc = Channel<struct {}>::new()
    defer cancelc.close()
    concurrently { function() {
        let (c, mutable err) = ln.accept()
        if err != nil {
            t.errorf("Accept: %v", err)
            return
        }
        defer c.close()
        let br = bufio::new_reader(c)
        let (cr, _re_19_1) = read_request(br)
        err = _re_19_1
        if err != nil {
            t.errorf("proxy server failed to read CONNECT request")
            return
        }
        if cr.method != "CONNECT" {
            t.errorf("unexpected method %q", cr.method)
            return
        }
        loop {
            runtime::gosched()
            wait race {
                cancelc.receive() => {
                    return
                }
                _ => {
                    c.write("infinite stream of bytes" as [byte])
                }
            }
        }
    }() }
    let mutable c = &Client { transport: &Transport { proxy: function(_: &Request) -> (&url::URL, Error) {
        return url::parse("http://" + ln.addr().string())
    }, max_response_header_bytes: 1024 } }
    let (req, mutable err) = new_request("GET", "https://golang.fake.tld/", nil)
    if err != nil {
        t.fatal(err)
    }
    (_, err) = c.do(req)
    if err == nil {
        t.errorf("unexpected Get success")
    }
}

export function test_on_proxy_connect_response(mutable t: &testing::T) {
    let tcases: [struct { proxy_status_code: integer, err: Error }] = [struct { proxy_status_code: integer, err: Error } { proxy_status_code: STATUS_OK, err: nil }, struct { proxy_status_code: integer, err: Error } { proxy_status_code: STATUS_FORBIDDEN, err: errors::new("403") }]
    for tcase in tcases {
        let h1 = function(w: ResponseWriter, r: &Request) {
        } as HandlerFunc
        let h2 = function(w: ResponseWriter, r: &Request) {
            if r.method == "CONNECT" {
                if tcase.proxy_status_code != STATUS_OK {
                    w.write_header(tcase.proxy_status_code)
                    return
                }
                let (hijacker, ok) = try_as<Hijacker>(w)
                if not ok {
                    t.errorf("hijack not allowed")
                    return
                }
                let (client_conn, _, mutable err) = hijacker.hijack()
                if err != nil {
                    t.errorf("hijacking failed")
                    return
                }
                let mutable res = &Response { status_code: STATUS_OK, proto: "HTTP/1.1", proto_major: 1, proto_minor: 1, header: Header::new() }
                let (target_conn, _re_20_1) = net::dial("tcp", r.url.host)
                err = _re_20_1
                if err != nil {
                    t.errorf("net.Dial(%q) failed: %v", r.url.host, err)
                    return
                }
                {
                    let err = res.write(client_conn)
                    if err != nil {
                        t.errorf("Writing 200 OK failed: %v", err)
                        return
                    }
                }
                concurrently { io::copy(target_conn, client_conn) }
                concurrently { function() {
                    io::copy(client_conn, target_conn)
                    target_conn.close()
                }() }
            }
        } as HandlerFunc
        let ts = new_client_server_test(t, HTTPS1_MODE, h1).ts
        let mutable proxy = new_client_server_test(t, HTTPS1_MODE, h2).ts
        let (mutable pu, err) = url::parse(proxy.url)
        if err != nil {
            t.fatal(err)
        }
        let mutable c = proxy.client()
        let mutable dials = atomic::Int32 {}
        let mutable closes = atomic::Int32 {}
        (assert_as<&Transport>(c.transport)).dial_context = function(ctx: context::Context, network: string, addr: string) -> (net::Conn, Error) {
            let (conn, err) = net::dial(network, addr)
            if err != nil {
                return (nil, err)
            }
            dials.add(1)
            return (NoteCloseConn { conn: conn, close_func: function() {
                closes.add(1)
            } }, nil)
        }
        (assert_as<&Transport>(c.transport)).proxy = proxy_url(pu)
        (assert_as<&Transport>(c.transport)).on_proxy_connect_response = function(ctx: context::Context, mutable proxy_url_1: &url::URL, mutable connect_req: &Request, connect_res: &Response) -> Error {
            if proxy_url_1.string() != pu.string() {
                t.errorf("proxy url got %s, want %s", proxy_url_1, pu)
            }
            if "https://" + connect_req.url.string() != ts.url {
                t.errorf("connect url got %s, want %s", connect_req.url, ts.url)
            }
            return tcase.err
        }
        let mutable want_closes = 0 as int32
        {
            let (_, err) = c.head(ts.url)
            if err != nil {
                want_closes = 1
                if tcase.err != nil and not strings::contains(err.error(), tcase.err.error()) {
                    t.errorf("got %v, want %v", err, tcase.err)
                }
            } else {
                if tcase.err != nil {
                    t.errorf("got %v, want nil", err)
                }
            }
        }
        {
            let got = dials.load()
            let want = 1 as int32
            if got != want {
                t.errorf("got %v dials, want %v", got, want)
            }
        }
        {
            let got = closes.load()
            let want = want_closes
            if got != want {
                t.errorf("got %v closes, want %v", got, want)
            }
        }
    }
}

// Issue 28012: verify that the Transport closes its TCP connection to http proxies
// when they're slow to reply to HTTPS CONNECT responses.
export function test_transport_proxy_https_connect_leak(mutable t: &testing::T) {
    let cancelc = Channel<struct {}>::new()
    set_test_hook_proxy_connect_timeout(t, function(mutable ctx: context::Context, timeout: time::Duration) -> (context::Context, context::CancelFunc) {
        let (_re_21_0, cancel) = context::with_cancel(ctx)
        ctx = _re_21_0
        concurrently { function() {
            wait race {
                cancelc.receive() => {
                }
                ctx.done().receive() => {
                }
            }
            cancel()
        }() }
        return (ctx, cancel)
    })
    defer after_test(t)
    let ln = new_local_listener(t)
    defer ln.close()
    let listener_done = Channel<struct {}>::new()
    concurrently { function() {
        defer listener_done.close()
        let (c, mutable err) = ln.accept()
        if err != nil {
            t.errorf("Accept: %v", err)
            return
        }
        defer c.close()
        let mutable br = bufio::new_reader(c)
        let (cr, _re_22_1) = read_request(br)
        err = _re_22_1
        if err != nil {
            t.errorf("proxy server failed to read CONNECT request")
            return
        }
        if cr.method != "CONNECT" {
            t.errorf("unexpected method %q", cr.method)
            return
        }
        cancelc.close()
        let buf: [byte; 1] = ([byte; 1])::zero()
        (_, err) = br.read(buf[..])
        if err != io::eof {
            t.errorf("proxy server Read err = %v; want EOF", err)
        }
        return
    }() }
    let mutable c = &Client { transport: &Transport { proxy: function(_: &Request) -> (&url::URL, Error) {
        return url::parse("http://" + ln.addr().string())
    } } }
    let (req, mutable err) = new_request("GET", "https://golang.fake.tld/", nil)
    if err != nil {
        t.fatal(err)
    }
    (_, err) = c.do(req)
    if err == nil {
        t.errorf("unexpected Get success")
    }
    listener_done.receive()
}

// Issue 16997: test transport dial preserves typed errors
export function test_transport_dial_preserves_net_op_proxy_error(mutable t: &testing::T) {
    defer after_test(t)
    let err_dial = errors::new("some dial error")
    let mutable tr = &Transport { proxy: function(_: &Request) -> (&url::URL, Error) {
        return url::parse("http://proxy.fake.tld/")
    }, dial: function(_: string, _: string) -> (net::Conn, Error) {
        return (nil, err_dial)
    } }
    defer tr.close_idle_connections()
    let mutable c = &Client { transport: tr }
    let (req, _) = new_request("GET", "http://fake.tld", nil)
    let (res, err) = c.do(req)
    if err == nil {
        res.body.close()
        t.fatal("wanted a non-nil error")
    }
    let (uerr, mutable ok) = try_as<&url::ErrorValue>(err)
    if not ok {
        t.fatalf("got %T, want *url.Error", err)
    }
    let (oe, _re_23_1) = try_as<&net::OpError>(uerr.err)
    ok = _re_23_1
    if not ok {
        t.fatalf("url.Error.Err =  %T; want *net.OpError", uerr.err)
    }
    let want = &net::OpError { op: "proxyconnect", net: "tcp", err: err_dial }
    if not reflect::deep_equal(oe, want) {
        t.errorf("Got error %#v; want %#v", oe, want)
    }
}

// Issue 36431: calls to RoundTrip should not mutate t.ProxyConnectHeader.
// (A bug caused dialConn to instead write the per-request Proxy-Authorization
// header through to the shared Header instance, introducing a data race.)
export function test_transport_proxy_dial_does_not_mutate_proxy_connect_header(t: &testing::T) {
    run(t, test_transport_proxy_dial_does_not_mutate_proxy_connect_header_inner, http3_skipped_mode)
}

function test_transport_proxy_dial_does_not_mutate_proxy_connect_header_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable proxy = new_client_server_test(t, mode, not_found_handler()).ts
    defer proxy.close()
    let mutable c = proxy.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.proxy = function(_: &Request) -> (&url::URL, Error) {
        let (mutable u, _) = url::parse(proxy.url)
        u.user = url::user_password("aladdin", "opensesame")
        return (u, nil)
    }
    let mutable h = tr.proxy_connect_header
    if h == nil {
        h = Header::new()
    }
    tr.proxy_connect_header = h.clone()
    let (req, mutable err) = new_request("GET", "https://golang.fake.tld/", nil)
    if err != nil {
        t.fatal(err)
    }
    (_, err) = c.do(req)
    if err == nil {
        t.errorf("unexpected Get success")
    }
    if not reflect::deep_equal(tr.proxy_connect_header, h) {
        t.errorf("tr.ProxyConnectHeader = %v; want %v", tr.proxy_connect_header, h)
    }
}

// test_transport_gzip_recursive sends a gzip quine and checks that the
// client gets the same value back. This is more cute than anything,
// but checks that we don't recurse forever, and checks that
// Content-Encoding is removed.
export function test_transport_gzip_recursive(t: &testing::T) {
    run(t, test_transport_gzip_recursive_inner, http3_skipped_mode)
}

function test_transport_gzip_recursive_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Encoding", "gzip")
        w.write(rgz)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (res, mutable err) = c.get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    let (body, _re_24_1) = io::read_all(res.body)
    err = _re_24_1
    if err != nil {
        t.fatal(err)
    }
    if not bytes::equal(body, rgz) {
        t.fatalf("Incorrect result from recursive gz:\nhave=%x\nwant=%x", body, rgz)
    }
    {
        let g = res.header.get("Content-Encoding")
        let e = ""
        if g != e {
            t.fatalf("Content-Encoding = %q; want %q", g, e)
        }
    }
}

// golang.org/issue/7750: request fails when server replies with
// a short gzip body
export function test_transport_gzip_short(t: &testing::T) {
    run(t, test_transport_gzip_short_inner, http3_skipped_mode)
}

function test_transport_gzip_short_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Encoding", "gzip")
        w.write([0x1f, 0x8b])
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (res, mutable err) = c.get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    (_, err) = io::read_all(res.body)
    if err == nil {
        t.fatal("Expect an error from reading a body.")
    }
    if err != io::err_unexpected_eof {
        t.errorf("ReadAll error = %v; want io.ErrUnexpectedEOF", err)
    }
}

export function test_transport_gzip_concurrent_close_and_read(t: &testing::T) {
    run_synctest(t, test_transport_gzip_concurrent_close_and_read_inner, http3_skipped_mode)
}

function test_transport_gzip_concurrent_close_and_read_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Encoding", "gzip")
        w.write_header(200)
        (assert_as<Flusher>(w)).flush()
    } as HandlerFunc, opt_fake_net)
    if mode == HTTP1_MODE {
        cst.tr.disable_keep_alives = true
    }
    let (res, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    let read_err_ch = Channel<Error>::new(1)
    concurrently { function() {
        let buf: [byte; 10] = ([byte; 10])::zero()
        let (_, err) = res.body.read(buf[..])
        read_err_ch.send(err)
    }() }
    synctest::wait()
    {
        let err = res.body.close()
        if err != nil {
            t.fatal(err)
        }
    }
    synctest::wait()
    wait race {
        let err = read_err_ch.receive() => {
            if err == nil {
                t.error("Read returned nil error, want error")
            }
        }
        _ => {
            t.fatal("Read did not unblock on Close")
        }
    }
}

// Wait until number of tasks is no greater than nmax, or time out.
function wait_num_goroutine(nmax: integer) -> integer {
    let mutable nfinal = runtime::num_goroutine()
    {
        let mutable ntries = 10
        while ntries > 0 and nfinal > nmax {
            time::sleep(50 * time::MILLISECOND)
            runtime::gc()
            nfinal = runtime::num_goroutine()
            ntries -= 1
        }
    }
    return nfinal
}

// tests that persistent task connections shut down when no longer desired.
export function test_transport_persist_conn_leak(t: &testing::T) {
    run(t, test_transport_persist_conn_leak_inner, test_not_parallel)
}

function test_transport_persist_conn_leak_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE or mode == HTTP3_MODE {
        t.skip("flaky in HTTP/2 and HTTP/3")
    }
    // Not parallel: counts tasks
    const NUM_REQ = 25
    let got_req_ch = Channel<boolean>::new(NUM_REQ)
    let unblock_ch = Channel<boolean>::new(NUM_REQ)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        got_req_ch.send(true)
        unblock_ch.receive()
        w.header().set("Content-Length", "0")
        w.write_header(204)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let n0 = runtime::num_goroutine()
    let did_req_ch = Channel<boolean>::new(NUM_REQ)
    let failed = Channel<boolean>::new(NUM_REQ)
    {
        let mutable i = 0
        while i < NUM_REQ {
            concurrently { function() {
                let (res, err) = c.get(ts.url)
                did_req_ch.send(true)
                if err != nil {
                    t.logf("client fetch error: %v", err)
                    failed.send(true)
                    return
                }
                res.body.close()
            }() }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < NUM_REQ {
            wait race {
                got_req_ch.receive() => {
                }
                failed.receive() => {
                }
            }
            i += 1
        }
    }
    let nhigh = runtime::num_goroutine()
    unblock_ch.close()
    {
        let mutable i = 0
        while i < NUM_REQ {
            did_req_ch.receive()
            i += 1
        }
    }
    tr.close_idle_connections()
    let nfinal = wait_num_goroutine(n0 + 5)
    let growth = nfinal - n0
    if growth as integer > 5 {
        t.logf("goroutine growth: %d -> %d -> %d (delta: %d)", n0, nhigh, nfinal, growth)
        t.error("too many new goroutines")
    }
}

// golang.org/issue/4531: Transport leaks tasks when
// request.ContentLength is explicitly short
export function test_transport_persist_conn_leak_short_body(t: &testing::T) {
    run(t, test_transport_persist_conn_leak_short_body_inner, test_not_parallel)
}

function test_transport_persist_conn_leak_short_body_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE or mode == HTTP3_MODE {
        t.skip("flaky in HTTP/2 and HTTP/3")
    }
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let n0 = runtime::num_goroutine()
    let body = "Hello" as [byte]
    {
        let mutable i = 0
        while i < 20 {
            let (mutable req, mutable err) = new_request("POST", ts.url, bytes::new_reader(body))
            if err != nil {
                t.fatal(err)
            }
            req.content_length = (body.length() - 2) as int64
            (_, err) = c.do(req)
            if err == nil {
                t.fatal("Expect an error from writing too long of a body.")
            }
            i += 1
        }
    }
    let nhigh = runtime::num_goroutine()
    tr.close_idle_connections()
    let nfinal = wait_num_goroutine(n0 + 5)
    let growth = nfinal - n0
    t.logf("goroutine growth: %d -> %d -> %d (delta: %d)", n0, nhigh, nfinal, growth)
    if growth as integer > 5 {
        t.error("too many new goroutines")
    }
}

// A countedConn is a net.Conn that decrements an atomic counter when finalized.
struct CountedConn {
    export conn: net::Conn,
}

export function (self_recv: CountedConn).close() -> Error {
    return self_recv.conn.close()
}

export function (self_recv: CountedConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: CountedConn).read(b: [byte]) -> (integer, Error) {
    return self_recv.conn.read(b)
}

export function (self_recv: CountedConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: CountedConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: CountedConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: CountedConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (self_recv: CountedConn).write(b: [byte]) -> (integer, Error) {
    return self_recv.conn.write(b)
}

// A countingDialer dials connections and counts the number that remain reachable.
struct CountingDialer {
    dialer: net::Dialer,
    mu: sync::Mutex,
    total: int64,
    live: int64,
}

export function (mutable d: &CountingDialer).dial_context(ctx: context::Context, network: string, address: string) -> (net::Conn, Error) {
    let (conn, err) = d.dialer.dial_context(ctx, network, address)
    if err != nil {
        return (nil, err)
    }
    let mutable counted = &CountedConn {}
    counted.conn = conn
    d.mu.lock()
    defer d.mu.unlock()
    d.total += 1
    d.live += 1
    runtime::add_cleanup(counted, function(mutable dd: &CountingDialer) {
        dd.decrement(nil)
    }, d)
    return (counted, nil)
}

function (mutable d: &CountingDialer).decrement(_: &CountedConn) {
    d.mu.lock()
    defer d.mu.unlock()
    d.live -= 1
}

export function (mutable d: &CountingDialer).read() -> (int64, int64) {
    d.mu.lock()
    defer d.mu.unlock()
    return (d.total, d.live)
}

export function test_transport_persist_conn_leak_never_idle(t: &testing::T) {
    run(t, test_transport_persist_conn_leak_never_idle_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_persist_conn_leak_never_idle_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, _, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.errorf("Hijack failed unexpectedly: %v", err)
            return
        }
        conn.close()
    } as HandlerFunc).ts
    let mutable d = CountingDialer {}
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial_context = d.dial_context
    let body = "Hello" as [byte]
    {
        let mutable i = 0
        loop {
            let (total, live) = d.read()
            if live < total {
                break
            }
            if i >= 1 << 12 {
                t.fatalf("Count of live client net.Conns (%d) not lower than total (%d) after %d Do / GC iterations.", live, total, i)
            }
            let (req, mutable err) = new_request("POST", ts.url, bytes::new_reader(body))
            if err != nil {
                t.fatal(err)
            }
            (_, err) = c.do(req)
            if err == nil {
                t.fatal("expected broken connection")
            }
            runtime::gc()
            i += 1
        }
    }
}

struct CountedContext {
    export context: context::Context,
}

export function (self_recv: CountedContext).deadline() -> (time::Time, boolean) {
    return self_recv.context.deadline()
}

export function (self_recv: CountedContext).done() -> Channel<struct {}> {
    return self_recv.context.done()
}

export function (self_recv: CountedContext).err() -> Error {
    return self_recv.context.err()
}

export function (self_recv: CountedContext).value(key: any) -> any {
    return self_recv.context.value(key)
}

struct ContextCounter {
    mu: sync::Mutex,
    live: int64,
}

export function (mutable cc: &ContextCounter).track(ctx: context::Context) -> context::Context {
    let mutable counted = &CountedContext {}
    counted.context = ctx
    cc.mu.lock()
    defer cc.mu.unlock()
    cc.live += 1
    runtime::add_cleanup(counted, function(c: &ContextCounter) {
        cc.decrement(nil)
    }, cc)
    return counted
}

function (mutable cc: &ContextCounter).decrement(_: &CountedContext) {
    cc.mu.lock()
    defer cc.mu.unlock()
    cc.live -= 1
}

export function (mutable cc: &ContextCounter).read() -> int64 {
    cc.mu.lock()
    defer cc.mu.unlock()
    return cc.live
}

export function test_transport_persist_conn_context_leak_max_conns_per_host(t: &testing::T) {
    run(t, test_transport_persist_conn_context_leak_max_conns_per_host_inner, http3_skipped_mode)
}

function test_transport_persist_conn_context_leak_max_conns_per_host_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE {
        t.skip("https://go.dev/issue/56021")
    }
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        runtime::gosched()
        w.write_header(STATUS_OK)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).max_conns_per_host = 1
    let ctx = context::background()
    let body = "Hello" as [byte]
    let do_posts = function(mutable cc: &ContextCounter) {
        let mutable wg = sync::WaitGroup {}
        {
            let mutable n = 64
            while n > 0 {
                wg.add(1)
                concurrently { function() {
                    defer wg.done()
                    let ctx = cc.track(ctx)
                    let (mutable req, mutable err) = new_request("POST", ts.url, bytes::new_reader(body))
                    if err != nil {
                        t.error(err)
                    }
                    (_, err) = c.do(req.with_context(ctx))
                    if err != nil {
                        t.errorf("Do failed with error: %v", err)
                    }
                }() }
                n -= 1
            }
        }
        wg.wait()
    }
    let mutable initial_cc = ContextCounter {}
    do_posts(&initial_cc)
    let mutable flush_cc = ContextCounter {}
    {
        let mutable i = 0
        loop {
            let live = initial_cc.read()
            if live == 0 {
                break
            }
            if i >= 100 {
                t.fatalf("%d Contexts still not finalized after %d GC cycles.", live, i)
            }
            do_posts(&flush_cc)
            runtime::gc()
            i += 1
        }
    }
}

// This used to crash; https://golang.org/issue/3266
export function test_transport_idle_conn_crash(t: &testing::T) {
    run(t, test_transport_idle_conn_crash_inner, http3_skipped_mode)
}

function test_transport_idle_conn_crash_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable tr: &Transport = nil
    let unblock_ch = Channel<boolean>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        unblock_ch.receive()
        tr.close_idle_connections()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    tr = assert_as<&Transport>(c.transport)
    let didreq = Channel<boolean>::new()
    concurrently { function() {
        let (res, err) = c.get(ts.url)
        if err != nil {
            t.error(err)
        } else {
            res.body.close()
        }
        didreq.send(true)
    }() }
    unblock_ch.send(true)
    didreq.receive()
}

// Test that the transport doesn't close the TCP connection early,
// before the response body has been read. This was a regression
// which sadly lacked a triggering test. The large response body made
// the old race easier to trigger.
export function test_issue3644(t: &testing::T) {
    run(t, test_issue3644_inner)
}

function test_issue3644_inner(mutable t: &testing::T, mode: TestMode) {
    const NUM_FOOS = 5000
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Connection", "close")
        {
            let mutable i = 0
            while i < NUM_FOOS {
                w.write("foo " as [byte])
                i += 1
            }
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (res, mutable err) = c.get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    let (bs, _re_25_1) = io::read_all(res.body)
    err = _re_25_1
    if err != nil {
        t.fatal(err)
    }
    if bs.length() != NUM_FOOS * "foo ".length() {
        t.errorf("unexpected response length")
    }
}

// Test that a client receives a server's reply, even if the server doesn't read
// the entire request body.
export function test_issue3595(t: &testing::T) {
    run(t, test_issue3595_inner, test_not_parallel, http3_skipped_mode)
}

function test_issue3595_inner(t: &testing::T, mode: TestMode) {
    run_time_sensitive_test(t, [
        1 * time::MILLISECOND, 5 * time::MILLISECOND, 10 * time::MILLISECOND,
        50 * time::MILLISECOND, 100 * time::MILLISECOND, 500 * time::MILLISECOND, time::SECOND,
        5 * time::SECOND
    ], function(mutable t: &testing::T, timeout: time::Duration) -> Error {
        set_rst_avoidance_delay(t, timeout)
        t.logf("set RST avoidance delay to %v", timeout)
        const DENIED_MSG = "sorry, denied."
        let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
            error_val(w, DENIED_MSG, STATUS_UNAUTHORIZED)
        } as HandlerFunc)
        defer cst.close()
        let mutable ts = cst.ts
        let mutable c = ts.client()
        let (res, mutable err) = c.post(ts.url, "application/octet-stream", 'a' as NeverEnding)
        if err != nil {
            return fmt::errorf("Post: %v", err)
        }
        let (got, _re_26_1) = io::read_all(res.body)
        err = _re_26_1
        if err != nil {
            return fmt::errorf("Body ReadAll: %v", err)
        }
        t.logf("server response:\n%s", got)
        if not strings::contains(got as string, DENIED_MSG) {
            t.errorf("Known bug: response %q does not contain %q", got, DENIED_MSG)
        }
        return nil
    })
}

// From https://golang.org/issue/4454 ,
// "client fails to handle requests with no body and chunked encoding"
export function test_chunked_no_content(t: &testing::T) {
    run(t, test_chunked_no_content_inner)
}

function test_chunked_no_content_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.write_header(STATUS_NO_CONTENT)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    for close_body in (([boolean]) { true, false }) {
        const N = 4
        {
            let mutable i = 1
            while i <= N {
                let (res, err) = c.get(ts.url)
                if err != nil {
                    t.errorf("closingBody=%v, req %d/%d: %v", close_body, i, N, err)
                } else {
                    if close_body {
                        res.body.close()
                    }
                }
                i += 1
            }
        }
    }
}

export function test_transport_concurrency(t: &testing::T) {
    run(t, test_transport_concurrency_inner, test_not_parallel, ([TestMode]) { HTTP1_MODE })
}

function test_transport_concurrency_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable max_procs = 16
    let mutable num_reqs = 500
    if testing::short() {
        (max_procs, num_reqs) = (4, 50)
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(max_procs))
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, mutable r: &Request) {
        fmt::fprintf(w, "%v", r.form_value("echo"))
    } as HandlerFunc).ts
    let mutable wg = sync::WaitGroup {}
    wg.add(num_reqs)
    set_pending_dial_hooks(function() {
        wg.add(1)
    }, wg.done)
    defer set_pending_dial_hooks(nil, nil)
    let mutable c = ts.client()
    let reqs = Channel<string>::new()
    defer reqs.close()
    {
        let mutable i = 0
        while i < max_procs * 2 {
            concurrently { function() {
                for req in reqs {
                    let (res, mutable err) = c.get(ts.url + "/?echo=" + req)
                    if err != nil {
                        if runtime::GOOS == "netbsd" and strings::has_suffix(err.error(), ": connection reset by peer") {
                            t.logf("error on req %s: %v", req, err)
                            t.logf("(see https://go.dev/issue/52168)")
                        } else {
                            t.errorf("error on req %s: %v", req, err)
                        }
                        wg.done()
                        continue
                    }
                    let (all, _re_27_1) = io::read_all(res.body)
                    err = _re_27_1
                    if err != nil {
                        t.errorf("read error on req %s: %v", req, err)
                    } else if all as string != req {
                        t.errorf("body of req %s = %q; want %q", req, all, req)
                    }
                    res.body.close()
                    wg.done()
                }
            }() }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < num_reqs {
            reqs.send(fmt::sprintf("request-%d", i))
            i += 1
        }
    }
    wg.wait()
}

export function test_issue4191_infinite_get_timeout(t: &testing::T) {
    run(t, test_issue4191_infinite_get_timeout_inner, http3_skipped_mode)
}

function test_issue4191_infinite_get_timeout_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable mux = new_serve_mux()
    mux.handle_func("/get", function(w: ResponseWriter, r: &Request) {
        io::copy(w, 'a' as NeverEnding)
    })
    let mutable ts = new_client_server_test(t, mode, mux).ts
    let connc = Channel<net::Conn>::new(1)
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial = function(n: string, addr: string) -> (net::Conn, Error) {
        let (conn, err) = net::dial(n, addr)
        if err != nil {
            return (nil, err)
        }
        wait race {
            connc.send(conn) => {
            }
            _ => {
            }
        }
        return (conn, nil)
    }
    let (res, mutable err) = c.get(ts.url + "/get")
    if err != nil {
        t.fatalf("Error issuing GET: %v", err)
    }
    defer res.body.close()
    let conn = connc.receive()
    conn.set_deadline(time::now().add(1 * time::MILLISECOND))
    (_, err) = io::copy(io::discard, res.body)
    if err == nil {
        t.errorf("Unexpected successful copy")
    }
}

export function test_issue4191_infinite_get_to_put_timeout(t: &testing::T) {
    run(t, test_issue4191_infinite_get_to_put_timeout_inner, ([TestMode]) { HTTP1_MODE })
}

function test_issue4191_infinite_get_to_put_timeout_inner(mutable t: &testing::T, mode: TestMode) {
    const DEBUG = false
    let mutable mux = new_serve_mux()
    mux.handle_func("/get", function(w: ResponseWriter, r: &Request) {
        io::copy(w, 'a' as NeverEnding)
    })
    mux.handle_func("/put", function(w: ResponseWriter, r: &Request) {
        defer r.body.close()
        io::copy(io::discard, r.body)
    })
    let mutable ts = new_client_server_test(t, mode, mux).ts
    let mutable timeout = 100 * time::MILLISECOND
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial = function(n: string, addr: string) -> (net::Conn, Error) {
        let (mutable conn, err) = net::dial(n, addr)
        if err != nil {
            return (nil, err)
        }
        conn.set_deadline(time::now().add(timeout))
        if DEBUG {
            conn = new_logging_conn("client", conn)
        }
        return (conn, nil)
    }
    let mutable get_failed = false
    let mutable n_runs = 5
    if testing::short() {
        n_runs = 1
    }
    {
        let mutable i = 0
        while i < n_runs {
            if DEBUG {
                println("run", i + 1, "of", n_runs)
            }
            let (sres, mutable err) = c.get(ts.url + "/get")
            if err != nil {
                if not get_failed {
                    get_failed = true
                    t.logf("increasing timeout")
                    i -= 1
                    timeout *= 10
                    i += 1
                    continue
                }
                t.errorf("Error issuing GET: %v", err)
                break
            }
            let (req, _) = new_request("PUT", ts.url + "/put", sres.body)
            (_, err) = c.do(req)
            if err == nil {
                sres.body.close()
                t.errorf("Unexpected successful PUT")
                break
            }
            sres.body.close()
            i += 1
        }
    }
    if DEBUG {
        println("tests complete; waiting for handlers to finish")
    }
    ts.close()
}

export function test_transport_response_header_timeout(t: &testing::T) {
    run(t, test_transport_response_header_timeout_inner, http3_skipped_mode)
}

function test_transport_response_header_timeout_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping timeout test in -short mode")
    }
    let mutable timeout = 2 * time::MILLISECOND
    let mutable retry = true
    while retry and not t.failed() {
        let mutable srv_wg = sync::WaitGroup {}
        let in_handler = Channel<boolean>::new(1)
        let mutable mux = new_serve_mux()
        mux.handle_func("/fast", function(w: ResponseWriter, r: &Request) {
            in_handler.send(true)
            srv_wg.done()
        })
        mux.handle_func("/slow", function(w: ResponseWriter, mutable r: &Request) {
            in_handler.send(true)
            r.context().done().receive()
            srv_wg.done()
        })
        let mutable ts = new_client_server_test(t, mode, mux).ts
        let mutable c = ts.client()
        (assert_as<&Transport>(c.transport)).response_header_timeout = timeout
        retry = false
        srv_wg.add(3)
        let tests: [struct { path: string, want_timeout: boolean }] = [struct { path: string, want_timeout: boolean } { path: "/fast" }, struct { path: string, want_timeout: boolean } { path: "/slow", want_timeout: true }, struct { path: string, want_timeout: boolean } { path: "/fast" }]
        for (i, tt) in tests {
            let (mutable req, _) = new_request("GET", ts.url + tt.path, nil)
            req = req.with_t(t)
            let (res, err) = c.do(req)
            in_handler.receive()
            if err != nil {
                let (uerr, mutable ok) = try_as<&url::ErrorValue>(err)
                if not ok {
                    t.errorf("error is not a url.Error; got: %#v", err)
                    continue
                }
                let (nerr, _re_28_1) = try_as<net::ErrorValue>(uerr.err)
                ok = _re_28_1
                if not ok {
                    t.errorf("error does not satisfy net.Error interface; got: %#v", err)
                    continue
                }
                if not nerr.timeout() {
                    t.errorf("want timeout error; got: %q", nerr)
                    continue
                }
                if not tt.want_timeout {
                    if not retry {
                        t.logf("unexpected timeout for path %q after %v; retrying with longer timeout", tt.path, timeout)
                        timeout *= 2
                        retry = true
                    }
                }
                if not strings::contains(err.error(), "timeout awaiting response headers") {
                    t.errorf("%d. unexpected error: %v", i, err)
                }
                continue
            }
            if tt.want_timeout {
                t.errorf("no error for path %q; expected \"timeout awaiting response headers\"", tt.path)
                continue
            }
            if res.status_code != 200 {
                t.errorf("%d for path %q status = %d; want 200", i, tt.path, res.status_code)
            }
        }
        srv_wg.wait()
        ts.close()
    }
}

// A cancelTest is a test of request cancellation.
struct CancelTest {
    mode: TestMode,
    new_req: (&Request) -> &Request,
    cancel: (&Transport, &Request) -> unit,
    check_err: (string, Error) -> unit,
}

// run_cancel_test_transport uses Transport.CancelRequest.
function run_cancel_test_transport(mutable t: &testing::T, mode: TestMode, f: (&testing::T, CancelTest) -> unit) {
    t.run("TransportCancel", function(mutable t: &testing::T) {
        f(t, CancelTest {
            mode: mode,
            new_req: function(req: &Request) -> &Request {
                return req
            },
            cancel: function(mutable tr: &Transport, req: &Request) {
                tr.cancel_request(req)
            },
            check_err: function(when_val: string, err: Error) {
                if not errors::is_(err, export_err_request_canceled) and not errors::is_(err, export_err_request_canceled_conn) {
                    t.errorf("%v error = %v, want errRequestCanceled or errRequestCanceledConn", when_val, err)
                }
            },
        })
    })
}

// run_cancel_test_channel uses Request.Cancel.
function run_cancel_test_channel(mutable t: &testing::T, mode: TestMode, f: (&testing::T, CancelTest) -> unit) {
    let cancelc = Channel<struct {}>::new()
    let cancel_once = sync::once_func(function() {
        cancelc.close()
    })
    f(t, CancelTest {
        mode: mode,
        new_req: function(mutable req: &Request) -> &Request {
            req.cancel = cancelc
            return req
        },
        cancel: function(tr: &Transport, req: &Request) {
            cancel_once()
        },
        check_err: function(when_val: string, err: Error) {
            if not errors::is_(err, export_err_request_canceled) and not errors::is_(err, export_err_request_canceled_conn) {
                t.errorf("%v error = %v, want errRequestCanceled or errRequestCanceledConn", when_val, err)
            }
        },
    })
}

// run_cancel_test_context uses a request context.
function run_cancel_test_context(mutable t: &testing::T, mode: TestMode, f: (&testing::T, CancelTest) -> unit) {
    let (ctx, cancel) = context::with_cancel(context::background())
    f(t, CancelTest {
        mode: mode,
        new_req: function(mutable req: &Request) -> &Request {
            return req.with_context(ctx)
        },
        cancel: function(tr: &Transport, req: &Request) {
            cancel()
        },
        check_err: function(when_val: string, err: Error) {
            if not errors::is_(err, context::canceled) {
                t.errorf("%v error = %v, want context.Canceled", when_val, err)
            }
        },
    })
}

function run_cancel_test(t: &testing::T, f: (&testing::T, CancelTest) -> unit, opts: [any]...) {
    run(t, function(mutable t: &testing::T, mode: TestMode) {
        if mode == HTTP1_MODE {
            t.run("TransportCancel", function(t: &testing::T) {
                run_cancel_test_transport(t, mode, f)
            })
        }
        t.run("RequestCancel", function(t: &testing::T) {
            run_cancel_test_channel(t, mode, f)
        })
        t.run("ContextCancel", function(t: &testing::T) {
            run_cancel_test_context(t, mode, f)
        })
    }, opts...)
}

export function test_transport_cancel_request(t: &testing::T) {
    run_cancel_test(t, test_transport_cancel_request_inner, http3_skipped_mode)
}

function test_transport_cancel_request_inner(mutable t: &testing::T, test: CancelTest) {
    if testing::short() {
        t.skip("skipping test in -short mode")
    }
    const MSG = "Hello"
    let unblockc = Channel<boolean>::new()
    let mutable ts = new_client_server_test(t, test.mode, function(w: ResponseWriter, r: &Request) {
        io::write_string(w, MSG)
        (assert_as<Flusher>(w)).flush()
        unblockc.receive()
    } as HandlerFunc).ts
    defer unblockc.close()
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let (mutable req, _) = new_request("GET", ts.url, nil)
    req = test.new_req(req)
    let (res, mutable err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    let body = ([byte])::with_length(MSG.length())
    let (n, _) = io::read_full(res.body, body)
    if n != body.length() or not bytes::equal(body, MSG as [byte]) {
        t.errorf("Body = %q; want %q", body[..<n], MSG)
    }
    test.cancel(tr, req)
    let (tail, _re_29_1) = io::read_all(res.body)
    err = _re_29_1
    res.body.close()
    test.check_err("Body.Read", err)
    if tail.length() > 0 {
        t.errorf("Spurious bytes from Body.Read: %q", tail)
    }
    wait_condition(t, 10 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        let n = tr.num_pending_requests_for_testing()
        if n > 0 {
            if d > 0 {
                t.logf("pending requests = %d after %v (want 0)", n, d)
            }
            return false
        }
        return true
    })
}

function test_transport_cancel_request_in_do_inner(mutable t: &testing::T, test: CancelTest, body: io::Reader) {
    if testing::short() {
        t.skip("skipping test in -short mode")
    }
    let unblockc = Channel<boolean>::new()
    let mutable ts = new_client_server_test(t, test.mode, function(w: ResponseWriter, r: &Request) {
        unblockc.receive()
    } as HandlerFunc).ts
    defer unblockc.close()
    let mutable c = ts.client()
    let tr = assert_as<&Transport>(c.transport)
    let donec = Channel<boolean>::new()
    let (mutable req, _) = new_request("GET", ts.url, body)
    req = test.new_req(req)
    concurrently { function() {
        defer donec.close()
        c.do(req)
    }() }
    unblockc.send(true)
    wait_condition(t, 10 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        test.cancel(tr, req)
        wait race {
            donec.receive() => {
                return true
            }
            _ => {
                if d > 0 {
                    t.logf("Do of canceled request has not returned after %v", d)
                }
                return false
            }
        }
    })
}

export function test_transport_cancel_request_in_do(t: &testing::T) {
    run_cancel_test(t, function(t: &testing::T, test: CancelTest) {
        test_transport_cancel_request_in_do_inner(t, test, nil)
    })
}

export function test_transport_cancel_request_with_body_in_do(t: &testing::T) {
    run_cancel_test(t, function(t: &testing::T, test: CancelTest) {
        test_transport_cancel_request_in_do_inner(t, test, bytes::new_buffer([0]))
    })
}

export function test_transport_cancel_request_in_dial(t: &testing::T) {
    run_cancel_test(t, test_transport_cancel_request_in_dial_inner)
}

function test_transport_cancel_request_in_dial_inner(mutable t: &testing::T, test: CancelTest) {
    defer after_test(t)
    if testing::short() {
        t.skip("skipping test in -short mode")
    }
    let mutable logbuf = strings::Builder {}
    let mutable event_log = log::new(&logbuf, "", 0)
    let unblock_dial = Channel<boolean>::new()
    defer unblock_dial.close()
    let in_dial = Channel<boolean>::new()
    let tr = &Transport { dial: function(network: string, addr: string) -> (net::Conn, Error) {
        event_log.println("dial: blocking")
        if not (in_dial.receive()) {
            return (nil, errors::new("main Test goroutine exited"))
        }
        unblock_dial.receive()
        return (nil, errors::new("nope"))
    } }
    let mutable cl = &Client { transport: tr }
    let gotres = Channel<boolean>::new()
    let (mutable req, _) = new_request("GET", "http://something.no-network.tld/", nil)
    req = test.new_req(req)
    concurrently { function() {
        let (_, err) = cl.do(req)
        event_log.printf("Get error = %v", err != nil)
        test.check_err("Get", err)
        gotres.send(true)
    }() }
    in_dial.send(true)
    event_log.printf("canceling")
    test.cancel(tr, req)
    test.cancel(tr, req)
    {
        let (d, ok) = t.deadline()
        if ok {
            let timeout = time::until(d) * 19 / 20
            let mutable timer = time::after_func(timeout, function() {
                panic(fmt::sprintf("hang in %s. events are: %s", t.name(), logbuf.string()))
            })
            defer timer.stop()
        }
    }
    gotres.receive()
    let got = logbuf.string()
    let want = "dial: blocking\ncanceling\nGet error = true\n"
    if got != want {
        t.errorf("Got events:\n%s\nWant:\n%s", got, want)
    }
}

// Issue 51354
export function test_transport_cancel_request_with_body(t: &testing::T) {
    run_cancel_test(t, test_transport_cancel_request_with_body_inner, http3_skipped_mode)
}

function test_transport_cancel_request_with_body_inner(mutable t: &testing::T, test: CancelTest) {
    if testing::short() {
        t.skip("skipping test in -short mode")
    }
    const MSG = "Hello"
    let unblockc = Channel<struct {}>::new()
    let mutable ts = new_client_server_test(t, test.mode, function(w: ResponseWriter, r: &Request) {
        io::write_string(w, MSG)
        (assert_as<Flusher>(w)).flush()
        unblockc.receive()
    } as HandlerFunc).ts
    defer unblockc.close()
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let (mutable req, _) = new_request("POST", ts.url, strings::new_reader("withbody"))
    req = test.new_req(req)
    let (res, mutable err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    let body = ([byte])::with_length(MSG.length())
    let (n, _) = io::read_full(res.body, body)
    if n != body.length() or not bytes::equal(body, MSG as [byte]) {
        t.errorf("Body = %q; want %q", body[..<n], MSG)
    }
    test.cancel(tr, req)
    let (tail, _re_30_1) = io::read_all(res.body)
    err = _re_30_1
    res.body.close()
    test.check_err("Body.Read", err)
    if tail.length() > 0 {
        t.errorf("Spurious bytes from Body.Read: %q", tail)
    }
    wait_condition(t, 10 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        let n = tr.num_pending_requests_for_testing()
        if n > 0 {
            if d > 0 {
                t.logf("pending requests = %d after %v (want 0)", n, d)
            }
            return false
        }
        return true
    })
}

export function test_transport_cancel_request_before_do(t: &testing::T) {
    run(t, function(mutable t: &testing::T, mode: TestMode) {
        t.run("RequestCancel", function(t: &testing::T) {
            run_cancel_test_channel(t, mode, test_transport_cancel_request_before_do_inner)
        })
        t.run("ContextCancel", function(t: &testing::T) {
            run_cancel_test_context(t, mode, test_transport_cancel_request_before_do_inner)
        })
    }, http3_skipped_mode)
}

function test_transport_cancel_request_before_do_inner(t: &testing::T, test: CancelTest) {
    let unblockc = Channel<boolean>::new()
    let mutable cst = new_client_server_test(t, test.mode, function(w: ResponseWriter, r: &Request) {
        unblockc.receive()
    } as HandlerFunc)
    defer unblockc.close()
    let mutable c = cst.ts.client()
    let (mutable req, _) = new_request("GET", cst.ts.url, nil)
    req = test.new_req(req)
    test.cancel(cst.tr, req)
    let (_, err) = c.do(req)
    test.check_err("Do", err)
}

// Issue 11020. The returned error message should be errRequestCanceled
export function test_transport_cancel_request_before_response_headers(t: &testing::T) {
    run_cancel_test(t, test_transport_cancel_request_before_response_headers_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_cancel_request_before_response_headers_inner(mutable t: &testing::T, test: CancelTest) {
    defer after_test(t)
    let server_conn_ch = Channel<net::Conn>::new(1)
    let mutable tr = &Transport { dial: function(network: string, addr: string) -> (net::Conn, Error) {
        let (cc, sc) = net::pipe()
        server_conn_ch.send(sc)
        return (cc, nil)
    } }
    defer tr.close_idle_connections()
    let errc = Channel<Error>::new(1)
    let (mutable req, _) = new_request("GET", "http://example.com/", nil)
    req = test.new_req(req)
    concurrently { function() {
        let (_, err) = tr.round_trip(req)
        errc.send(err)
    }() }
    let sc = server_conn_ch.receive()
    let verb = ([byte])::with_length(3)
    {
        let (_, err) = io::read_full(sc, verb)
        if err != nil {
            t.errorf("Error reading HTTP verb from server: %v", err)
        }
    }
    if verb as string != "GET" {
        t.errorf("server received %q; want GET", verb)
    }
    defer sc.close()
    test.cancel(tr, req)
    let err = errc.receive()
    if err == nil {
        t.fatalf("unexpected success from RoundTrip")
    }
    test.check_err("RoundTrip", err)
}

// golang.org/issue/3672 -- Client can't close HTTP stream
// Calling Close on a Response.Body used to just read until EOF.
// Now it actually closes the TCP connection.
export function test_transport_close_response_body(t: &testing::T) {
    run(t, test_transport_close_response_body_inner, http3_skipped_mode)
}

function test_transport_close_response_body_inner(mutable t: &testing::T, mode: TestMode) {
    let write_err = Channel<Error>::new(1)
    let msg = "young\n" as [byte]
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        loop {
            let (_, err) = w.write(msg)
            if err != nil {
                write_err.send(err)
                return
            }
            (assert_as<Flusher>(w)).flush()
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let (req, _) = new_request("GET", ts.url, nil)
    defer tr.cancel_request(req)
    let (res, mutable err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    const REPEATS = 3
    let buf = ([byte])::with_length(msg.length() * REPEATS)
    let want = bytes::repeat(msg, REPEATS)
    (_, err) = io::read_full(res.body, buf)
    if err != nil {
        t.fatal(err)
    }
    if not bytes::equal(buf, want) {
        t.fatalf("read %q; want %q", buf, want)
    }
    {
        let err = res.body.close()
        if err != nil {
            t.errorf("Close = %v", err)
        }
    }
    {
        let err = write_err.receive()
        if err == nil {
            t.errorf("expected non-nil write error")
        }
    }
}

struct FooProto {}

export function (FooProto).round_trip(mutable req: &Request) -> (&Response, Error) {
    let res = &Response {
        status: "200 OK",
        status_code: 200,
        header: Header::new(),
        body: io::nop_closer(strings::new_reader("You wanted " + req.url.string())),
    }
    return (res, nil)
}

export function test_transport_alt_proto(mutable t: &testing::T) {
    defer after_test(t)
    let mutable tr = &Transport {}
    let mutable c = &Client { transport: tr }
    tr.register_protocol("foo", FooProto {})
    let (res, mutable err) = c.get("foo://bar.com/path")
    if err != nil {
        t.fatal(err)
    }
    let (bodyb, _re_31_1) = io::read_all(res.body)
    err = _re_31_1
    if err != nil {
        t.fatal(err)
    }
    let body = bodyb as string
    {
        let e = "You wanted foo://bar.com/path"
        if body != e {
            t.errorf("got response %q, want %q", body, e)
        }
    }
}

export function test_transport_no_host(mutable t: &testing::T) {
    defer after_test(t)
    let mutable tr = &Transport {}
    let (_, err) = tr.round_trip(&Request { header: Header::new(), url: &url::URL { scheme: "http" } })
    let want = "http: no Host in request URL"
    {
        let got = fmt::sprint(err)
        if got != want {
            t.errorf("error = %v; want %q", err, want)
        }
    }
}

// Issue 13311
export function test_transport_empty_method(mutable t: &testing::T) {
    let (mutable req, _) = new_request("GET", "http://foo.com/", nil)
    req.method = ""
    let (got, err) = httputil::dump_request_out(req, false)
    if err != nil {
        t.fatal(err)
    }
    if not strings::contains(got as string, "GET ") {
        t.fatalf("expected substring 'GET '; got: %s", got)
    }
}

export function test_transport_socket_late_binding(t: &testing::T) {
    run(t, test_transport_socket_late_binding_inner, http3_skipped_mode)
}

function test_transport_socket_late_binding_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable mux = new_serve_mux()
    let foo_gate = Channel<boolean>::new(1)
    mux.handle_func("/foo", function(w: ResponseWriter, r: &Request) {
        w.header().set("foo-ipport", r.remote_addr)
        (assert_as<Flusher>(w)).flush()
        foo_gate.receive()
    })
    mux.handle_func("/bar", function(w: ResponseWriter, r: &Request) {
        w.header().set("bar-ipport", r.remote_addr)
    })
    let mutable ts = new_client_server_test(t, mode, mux).ts
    let dial_gate = Channel<boolean>::new(1)
    let dialing = Channel<boolean>::new()
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial = function(n: string, addr: string) -> (net::Conn, Error) {
        loop {
            wait race {
                let ok = dial_gate.receive() => {
                    if not ok {
                        return (nil, errors::new("manually closed"))
                    }
                    return net::dial(n, addr)
                }
                dialing.send(true) => {
                }
            }
        }
    }
    defer dial_gate.close()
    dial_gate.send(true)
    let (foo_res, mutable err) = c.get(ts.url + "/foo")
    if err != nil {
        t.fatal(err)
    }
    let foo_addr = foo_res.header.get("foo-ipport")
    if foo_addr == "" {
        t.fatal("No addr on /foo request")
    }
    let foo_done = Channel<struct {}>::new()
    concurrently { function() {
        if mode == HTTP2_MODE {
            wait race {
                dialing.receive() => {
                    t.errorf("unexpected second Dial in HTTP/2 mode")
                }
                time::after(10 * time::MILLISECOND).receive() => {
                }
            }
        } else {
            dialing.receive()
        }
        foo_gate.send(true)
        io::copy(io::discard, foo_res.body)
        foo_res.body.close()
        foo_done.close()
    }() }
    defer function() {
        foo_done.receive()
    }()
    let (bar_res, _re_32_1) = c.get(ts.url + "/bar")
    err = _re_32_1
    if err != nil {
        t.fatal(err)
    }
    let bar_addr = bar_res.header.get("bar-ipport")
    if bar_addr != foo_addr {
        t.fatalf("/foo came from conn %q; /bar came from %q instead", foo_addr, bar_addr)
    }
    bar_res.body.close()
}

// Issue 2184
export function test_transport_reading100_continue(mutable t: &testing::T) {
    defer after_test(t)
    const NUM_REQS = 5
    let req_body = function(n: integer) -> string {
        return fmt::sprintf("request body %d", n)
    }
    let req_id = function(n: integer) -> string {
        return fmt::sprintf("REQ-ID-%d", n)
    }
    let send100_response = function(mutable w: &io::PipeWriter, mutable r: &io::PipeReader) {
        defer w.close()
        defer r.close()
        let br = bufio::new_reader(r)
        let mutable n = 0
        loop {
            n += 1
            let (req, mutable err) = read_request(br)
            if err == io::eof {
                return
            }
            if err != nil {
                t.error(err)
                return
            }
            let (slurp, _re_33_1) = io::read_all(req.body)
            err = _re_33_1
            if err != nil {
                t.errorf("Server request body slurp: %v", err)
                return
            }
            let id = req.header.get("Request-Id")
            let mutable res_code = req.header.get("X-Want-Response-Code")
            if res_code == "" {
                res_code = "100 Continue"
                if slurp as string != req_body(n) {
                    t.errorf("Server got %q, %v; want %q", slurp, err, req_body(n))
                }
            }
            let body = fmt::sprintf("Response number %d", n)
            let v = strings::replace(fmt::sprintf("HTTP/1.1 %s\nDate: Thu, 28 Feb 2013 17:55:41 GMT\n\nHTTP/1.1 200 OK\nContent-Type: text/html\nEcho-Request-Id: %s\nContent-Length: %d\n\n%s", res_code, id, body.length(), body), "\n", "\r\n", -1) as [byte]
            w.write(v)
            if id == req_id(NUM_REQS) {
                return
            }
        }
    }
    let mutable tr = &Transport { dial: function(n: string, addr: string) -> (net::Conn, Error) {
        let (sr, mutable sw) = io::pipe()
        let (cr, mutable cw) = io::pipe()
        let conn = &RwTestConn { reader: cr, writer: sw, close_func: function() -> Error {
            sw.close()
            cw.close()
            return nil
        } }
        concurrently { send100_response(cw, sr) }
        return (conn, nil)
    }, disable_keep_alives: false }
    defer tr.close_idle_connections()
    let mutable c = &Client { transport: tr }
    let test_response = function(req: &Request, name: string, want_code: integer) {
        t.helper()
        let (res, mutable err) = c.do(req)
        if err != nil {
            t.fatalf("%s: Do: %v", name, err)
        }
        if res.status_code != want_code {
            t.fatalf("%s: Response Statuscode=%d; want %d", name, res.status_code, want_code)
        }
        {
            let id = req.header.get("Request-Id")
            let id_back = res.header.get("Echo-Request-Id")
            if id != "" and id != id_back {
                t.errorf("%s: response id %q != request id %q", name, id_back, id)
            }
        }
        (_, err) = io::read_all(res.body)
        if err != nil {
            t.fatalf("%s: Slurp error: %v", name, err)
        }
    }
    {
        let mutable i = 1
        while i <= NUM_REQS {
            let (req, _) = new_request("POST", "http://dummy.tld/", strings::new_reader(req_body(i)))
            req.header.set("Request-Id", req_id(i))
            test_response(req, fmt::sprintf("100, %d/%d", i, NUM_REQS), 200)
            i += 1
        }
    }
}

// Issue 17739: the HTTP client must ignore any unknown 1xx
// informational responses before the actual response.
export function test_transport_ignore1xx_responses(t: &testing::T) {
    run(t, test_transport_ignore1xx_responses_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_ignore1xx_responses_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, mutable buf, _) = (assert_as<Hijacker>(w)).hijack()
        buf.writer.write("HTTP/1.1 123 OneTwoThree\r\nFoo: bar\r\n\r\nHTTP/1.1 200 OK\r\nBar: baz\r\nContent-Length: 5\r\n\r\nHello" as [byte])
        buf.writer.flush()
        conn.close()
    } as HandlerFunc)
    cst.tr.disable_keep_alives = true
    let mutable got = strings::Builder {}
    let (mutable req, _) = new_request("GET", cst.ts.url, nil)
    req = req.with_context(httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { got1xx_response: function(code: integer, header: textproto::MIMEHeader) -> Error {
        fmt::fprintf(&got, "1xx: code=%v, header=%v\n", code, header)
        return nil
    } }))
    let (mutable res, err) = cst.c.do(req)
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    res.write(&got)
    let want = "1xx: code=123, header=map[Foo:[bar]]\nHTTP/1.1 200 OK\r\nContent-Length: 5\r\nBar: baz\r\n\r\nHello"
    if got.string() != want {
        t.errorf(" got: %q\nwant: %q\n", got.string(), want)
    }
}

export function test_transport_limits1xx_responses(t: &testing::T) {
    run(t, test_transport_limits1xx_responses_inner, http3_skipped_mode)
}

function test_transport_limits1xx_responses_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().add("X-Header", strings::repeat("a", 100))
        {
            let mutable i = 0
            while i < 10 {
                w.write_header(123)
                i += 1
            }
        }
        w.write_header(204)
    } as HandlerFunc)
    cst.tr.disable_keep_alives = true
    cst.tr.max_response_header_bytes = 1000
    let (res, err) = cst.c.get(cst.ts.url)
    if err == nil {
        res.body.close()
        t.fatalf("RoundTrip succeeded; want error")
    }
    for want in (([string]) { "response headers exceeded", "too many 1xx", "header list too large" }) {
        if strings::contains(err.error(), want) {
            return
        }
    }
    t.errorf("got error %q; want \"response headers exceeded\" or \"too many 1xx\"", err)
}

export function test_transport_does_not_limit_delivered1xx_responses(t: &testing::T) {
    run(t, test_transport_does_not_limit_delivered1xx_responses_inner, http3_skipped_mode)
}

function test_transport_does_not_limit_delivered1xx_responses_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE {
        t.skip("skip until x/net/http2 updated")
    }
    const NUM1XX = 10
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().add("X-Header", strings::repeat("a", 100))
        {
            let mutable i = 0
            while i < 10 {
                w.write_header(123)
                i += 1
            }
        }
        w.write_header(204)
    } as HandlerFunc)
    cst.tr.disable_keep_alives = true
    cst.tr.max_response_header_bytes = 1000
    let mutable got1xx = 0
    let ctx = httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { got1xx_response: function(code: integer, header: textproto::MIMEHeader) -> Error {
        got1xx += 1
        return nil
    } })
    let (req, _) = new_request_with_context(ctx, "GET", cst.ts.url, nil)
    let (res, err) = cst.c.do(req)
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    if got1xx != NUM1XX {
        t.errorf("Got %v 1xx responses, want %x", got1xx, NUM1XX)
    }
}

// Issue 26161: the HTTP client must treat 101 responses
// as the final response.
export function test_transport_treat101_terminal(t: &testing::T) {
    run(t, test_transport_treat101_terminal_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_treat101_terminal_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, mutable buf, _) = (assert_as<Hijacker>(w)).hijack()
        buf.writer.write("HTTP/1.1 101 Switching Protocols\r\n\r\n" as [byte])
        buf.writer.write("HTTP/1.1 204 No Content\r\n\r\n" as [byte])
        buf.writer.flush()
        conn.close()
    } as HandlerFunc)
    let (res, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    if res.status_code != STATUS_SWITCHING_PROTOCOLS {
        t.errorf("StatusCode = %v; want 101 Switching Protocols", res.status_code)
    }
}

struct ProxyFromEnvTest {
    req: string,
    env: string,
    httpsenv: string,
    noenv: string,
    reqmeth: string,
    want: string,
    wanterr: Error,
}

export function (t: ProxyFromEnvTest).string() -> string {
    let mutable buf = strings::Builder {}
    let space = function() {
        if buf.len() > 0 {
            buf.write_byte(' ')
        }
    }
    if t.env != "" {
        fmt::fprintf(&buf, "http_proxy=%q", t.env)
    }
    if t.httpsenv != "" {
        space()
        fmt::fprintf(&buf, "https_proxy=%q", t.httpsenv)
    }
    if t.noenv != "" {
        space()
        fmt::fprintf(&buf, "no_proxy=%q", t.noenv)
    }
    if t.reqmeth != "" {
        space()
        fmt::fprintf(&buf, "request_method=%q", t.reqmeth)
    }
    let mutable req = "http://example.com"
    if t.req != "" {
        req = t.req
    }
    space()
    fmt::fprintf(&buf, "req=%q", req)
    return strings::trim_space(buf.string())
}

let proxy_from_env_tests: [ProxyFromEnvTest] = [ProxyFromEnvTest { env: "127.0.0.1:8080", want: "http://127.0.0.1:8080" }, ProxyFromEnvTest { env: "cache.corp.example.com:1234", want: "http://cache.corp.example.com:1234" }, ProxyFromEnvTest { env: "cache.corp.example.com", want: "http://cache.corp.example.com" }, ProxyFromEnvTest { env: "https://cache.corp.example.com", want: "https://cache.corp.example.com" }, ProxyFromEnvTest { env: "http://127.0.0.1:8080", want: "http://127.0.0.1:8080" }, ProxyFromEnvTest { env: "https://127.0.0.1:8080", want: "https://127.0.0.1:8080" }, ProxyFromEnvTest { env: "socks5://127.0.0.1", want: "socks5://127.0.0.1" }, ProxyFromEnvTest { env: "socks5h://127.0.0.1", want: "socks5h://127.0.0.1" }, ProxyFromEnvTest {
    req: "http://insecure.tld/",
    env: "http.proxy.tld",
    httpsenv: "secure.proxy.tld",
    want: "http://http.proxy.tld",
}, ProxyFromEnvTest {
    req: "https://secure.tld/",
    env: "http.proxy.tld",
    httpsenv: "secure.proxy.tld",
    want: "http://secure.proxy.tld",
}, ProxyFromEnvTest {
    req: "https://secure.tld/",
    env: "http.proxy.tld",
    httpsenv: "https://secure.proxy.tld",
    want: "https://secure.proxy.tld",
}, ProxyFromEnvTest {
    env: "http://10.1.2.3:8080",
    reqmeth: "POST",
    want: "<nil>",
    wanterr: errors::new("refusing to use HTTP_PROXY value in CGI environment; see golang.org/s/cgihttpproxy"),
}, ProxyFromEnvTest { want: "<nil>" }, ProxyFromEnvTest { noenv: "example.com", req: "http://example.com/", env: "proxy", want: "<nil>" }, ProxyFromEnvTest { noenv: ".example.com", req: "http://example.com/", env: "proxy", want: "http://proxy" }, ProxyFromEnvTest { noenv: "ample.com", req: "http://example.com/", env: "proxy", want: "http://proxy" }, ProxyFromEnvTest { noenv: "example.com", req: "http://foo.example.com/", env: "proxy", want: "<nil>" }, ProxyFromEnvTest { noenv: ".foo.com", req: "http://example.com/", env: "proxy", want: "http://proxy" }]

function test_proxy_for_request(mutable t: &testing::T, tt: ProxyFromEnvTest, proxy_for_request: (&Request) -> (&url::URL, Error)) {
    t.helper()
    let mutable req_url = tt.req
    if req_url == "" {
        req_url = "http://example.com"
    }
    let (req, _) = new_request("GET", req_url, nil)
    let (url, err) = proxy_for_request(req)
    {
        let g = fmt::sprintf("%v", err)
        let e = fmt::sprintf("%v", tt.wanterr)
        if g != e {
            t.errorf("%v: got error = %q, want %q", tt, g, e)
            return
        }
    }
    {
        let got = fmt::sprintf("%s", url)
        if got != tt.want {
            t.errorf("%v: got URL = %q, want %q", tt, url, tt.want)
        }
    }
}

export function test_proxy_from_environment(t: &testing::T) {
    reset_proxy_env()
    defer reset_proxy_env()
    for tt in proxy_from_env_tests {
        test_proxy_for_request(t, tt, function(req: &Request) -> (&url::URL, Error) {
            os::setenv("HTTP_PROXY", tt.env)
            os::setenv("HTTPS_PROXY", tt.httpsenv)
            os::setenv("NO_PROXY", tt.noenv)
            os::setenv("REQUEST_METHOD", tt.reqmeth)
            reset_cached_environment()
            return proxy_from_environment(req)
        })
    }
}

export function test_proxy_from_environment_lower_case(t: &testing::T) {
    reset_proxy_env()
    defer reset_proxy_env()
    for tt in proxy_from_env_tests {
        test_proxy_for_request(t, tt, function(req: &Request) -> (&url::URL, Error) {
            os::setenv("http_proxy", tt.env)
            os::setenv("https_proxy", tt.httpsenv)
            os::setenv("no_proxy", tt.noenv)
            os::setenv("REQUEST_METHOD", tt.reqmeth)
            reset_cached_environment()
            return proxy_from_environment(req)
        })
    }
}

export function test_idle_conn_channel_leak(t: &testing::T) {
    run(t, test_idle_conn_channel_leak_inner, ([TestMode]) { HTTP1_MODE }, test_not_parallel)
}

function test_idle_conn_channel_leak_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable mu = sync::Mutex {}
    let mutable n: integer = 0
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        mu.lock()
        n += 1
        mu.unlock()
    } as HandlerFunc).ts
    const N_REQS = 5
    let did_read = Channel<boolean>::new(N_REQS)
    set_read_loop_before_next_read_hook(function() {
        did_read.send(true)
    })
    defer set_read_loop_before_next_read_hook(nil)
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.dial = function(netw: string, addr: string) -> (net::Conn, Error) {
        return net::dial(netw, ts.listener.addr().string())
    }
    for disable_keep in (([boolean]) { true, false }) {
        tr.disable_keep_alives = disable_keep
        {
            let mutable i = 0
            while i < N_REQS {
                let (_, err) = c.get(fmt::sprintf("http://foo-host-%d.tld/", i))
                if err != nil {
                    t.fatal(err)
                }
                i += 1
            }
        }
        {
            let mutable i = 0
            while i < N_REQS {
                did_read.receive()
                i += 1
            }
        }
        {
            let got = tr.idle_conn_wait_map_size_for_testing()
            if got != 0 {
                t.fatalf("for DisableKeepAlives = %v, map size = %d; want 0", disable_keep, got)
            }
        }
    }
}

// Verify the status quo: that the Client.Post function coerces its
// body into a ReadCloser if it's a Closer, and that the Transport
// then closes it.
export function test_transport_closes_request_body(t: &testing::T) {
    run(t, test_transport_closes_request_body_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_closes_request_body_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        io::copy(io::discard, r.body)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable closes = 0
    let (res, err) = c.post(ts.url, "text/plain", CountCloseReader { n: &closes, reader: strings::new_reader("hello") })
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    if closes != 1 {
        t.errorf("closes = %d; want 1", closes)
    }
}

export function test_transport_tls_handshake_timeout(mutable t: &testing::T) {
    defer after_test(t)
    if testing::short() {
        t.skip("skipping in short mode")
    }
    let ln = new_local_listener(t)
    defer ln.close()
    let testdonec = Channel<struct {}>::new()
    defer testdonec.close()
    concurrently { function() {
        let (c, err) = ln.accept()
        if err != nil {
            t.error(err)
            return
        }
        testdonec.receive()
        c.close()
    }() }
    let tr = &Transport { dial: function(_: string, _: string) -> (net::Conn, Error) {
        return net::dial("tcp", ln.addr().string())
    }, tls_handshake_timeout: 250 * time::MILLISECOND }
    let mutable cl = &Client { transport: tr }
    let (_, err) = cl.get("https://dummy.tld/")
    if err == nil {
        t.error("expected error")
        return
    }
    let (ue, mutable ok) = try_as<&url::ErrorValue>(err)
    if not ok {
        t.errorf("expected url.Error; got %#v", err)
        return
    }
    let (ne, _re_34_1) = try_as<net::ErrorValue>(ue.err)
    ok = _re_34_1
    if not ok {
        t.errorf("expected net.Error; got %#v", err)
        return
    }
    if not ne.timeout() {
        t.errorf("expected timeout error; got %v", err)
    }
    if not strings::contains(err.error(), "handshake timeout") {
        t.errorf("expected 'handshake timeout' in error; got %v", err)
    }
}

// Trying to repro golang.org/issue/3514
export function test_tls_server_closes_connection(t: &testing::T) {
    run(t, test_tls_server_closes_connection_inner, ([TestMode]) { HTTPS1_MODE })
}

function test_tls_server_closes_connection_inner(mutable t: &testing::T, mode: TestMode) {
    let closedc = Channel<boolean>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if strings::contains(r.url.path, "/keep-alive-then-die") {
            let (conn, _, _) = (assert_as<Hijacker>(w)).hijack()
            conn.write("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nfoo" as [byte])
            conn.close()
            closedc.send(true)
            return
        }
        fmt::fprintf(w, "hello")
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    let mutable n_success = 0
    let mutable errs: [Error] = nil
    const TRIALS = 20
    {
        let mutable i = 0
        while i < TRIALS {
            tr.close_idle_connections()
            let (mutable res, mutable err) = c.get(ts.url + "/keep-alive-then-die")
            if err != nil {
                t.fatal(err)
            }
            closedc.receive()
            let (mutable slurp, _re_35_1) = io::read_all(res.body)
            err = _re_35_1
            if err != nil {
                t.fatal(err)
            }
            if slurp as string != "foo" {
                t.errorf("Got %q, want foo", slurp)
            }
            (res, err) = c.get(ts.url + "/")
            if err != nil {
                errs = errs.appending(err)
                i += 1
                continue
            }
            (slurp, err) = io::read_all(res.body)
            if err != nil {
                errs = errs.appending(err)
                i += 1
                continue
            }
            n_success += 1
            i += 1
        }
    }
    if n_success > 0 {
        t.logf("successes = %d of %d", n_success, TRIALS)
    } else {
        t.errorf("All runs failed:")
    }
    for err in errs {
        t.logf("  err: %v", err)
    }
}

// ByteFromChanReader is an io.Reader that reads a single byte at a
// time from the channel. When the channel is closed, the reader
// returns io.EOF.
newtype ByteFromChanReader = Channel<byte>

export function (c: ByteFromChanReader).read(mutable p: [byte]) -> (integer, Error) {
    let n: integer = 0
    let err: Error = nil
    if p.length() == 0 {
        return (n, err)
    }
    let (b, ok) = c.receive()
    if not ok {
        return (0, io::eof)
    }
    p[0] = b
    return (1, nil)
}

// Verifies that the Transport doesn't reuse a connection in the case
// where the server replies before the request has been fully
// written. We still honor that reply (see TestIssue3595), but don't
// send future requests on the connection because it's then in a
// questionable state.
// golang.org/issue/7569
export function test_transport_no_reuse_after_early_response(t: &testing::T) {
    run(t, test_transport_no_reuse_after_early_response_inner, ([TestMode]) { HTTP1_MODE }, test_not_parallel)
}

function test_transport_no_reuse_after_early_response_inner(mutable t: &testing::T, mode: TestMode) {
    defer function(d: time::Duration) {
        *max_write_wait_before_conn_reuse = d
    }(*max_write_wait_before_conn_reuse)
    *max_write_wait_before_conn_reuse = 10 * time::MILLISECOND
    let mutable sconn = struct { export mutex: sync::Mutex, c: net::Conn } {}
    let mutable get_okay: boolean = false
    let mutable will_copy = sync::WaitGroup {}
    let close_conn = function() {
        sconn.mutex.lock()
        defer sconn.mutex.unlock()
        if sconn.c != nil {
            sconn.c.close()
            sconn.c = nil
            if not get_okay {
                t.logf("Closed server connection")
            }
        }
    }
    defer function() {
        close_conn()
        will_copy.wait()
    }()
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method == "GET" {
            io::write_string(w, "bar")
            return
        }
        let (conn, _, _) = (assert_as<Hijacker>(w)).hijack()
        sconn.mutex.lock()
        sconn.c = conn
        sconn.mutex.unlock()
        will_copy.add(1)
        conn.write("HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nfoo" as [byte])
        concurrently { function() {
            io::copy(io::discard, conn)
            will_copy.done()
        }() }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    const BODY_SIZE = 256 << 10
    let final_bit = ByteFromChanReader::new(1)
    let (mutable req, _) = new_request("POST", ts.url, io::multi_reader(io::limit_reader('x' as NeverEnding, BODY_SIZE - 1), final_bit))
    req.content_length = BODY_SIZE
    let (mutable res, mutable err) = c.do(req)
    {
        let err = want_body(res, err, "foo")
        if err != nil {
            t.errorf("POST response: %v", err)
        }
    }
    (res, err) = c.get(ts.url)
    {
        let err = want_body(res, err, "bar")
        if err != nil {
            t.errorf("GET response: %v", err)
            return
        }
    }
    get_okay = true
    final_bit.send('x')
    final_bit.close()
}

// Tests that we don't leak Transport persistConn.readLoop tasks
// when a server hangs up immediately after saying it would keep-alive.
export function test_transport_issue10457(t: &testing::T) {
    run(t, test_transport_issue10457_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_issue10457_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, _, _) = (assert_as<Hijacker>(w)).hijack()
        conn.write("HTTP/1.1 200 OK\r\nFoo: Bar\r\nContent-Length: 0\r\n\r\n" as [byte])
        conn.close()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (res, err) = c.get(ts.url)
    if err != nil {
        t.fatalf("Get: %v", err)
    }
    defer res.body.close()
    {
        let got = res.header.get("Foo")
        let want = "Bar"
        if got != want {
            t.errorf("Foo header = %q; want %q", got, want)
        }
    }
}

newtype CloserFunc = () -> Error

export function (f: CloserFunc).close() -> Error {
    return f()
}

struct WriterFuncConn {
    export conn: net::Conn,
    write_field: ([byte]) -> (integer, Error),
}

export function (self_recv: WriterFuncConn).close() -> Error {
    return self_recv.conn.close()
}

export function (self_recv: WriterFuncConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: WriterFuncConn).read(b: [byte]) -> (integer, Error) {
    return self_recv.conn.read(b)
}

export function (self_recv: WriterFuncConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: WriterFuncConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: WriterFuncConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: WriterFuncConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (c: WriterFuncConn).write(p: [byte]) -> (integer, Error) {
    return c.write_field(p)
}

// Issues 4677, 18241, and 17844. If we try to reuse a connection that the
// server is in the process of closing, we may end up successfully writing out
// our request (or a portion of our request) only to find a connection error
// when we try to read from (or finish writing to) the socket.
// NOTE: we resend a request only if:
// - we reused a keep-alive connection
// - we haven't yet received any header data
// - either we wrote no bytes to the server, or the request is idempotent
// This automatically prevents an infinite resend loop because we'll run out of
// the cached keep-alive connections eventually.
export function test_retry_requests_on_error(t: &testing::T) {
    run(t, test_retry_requests_on_error_inner, test_not_parallel, ([TestMode]) { HTTP1_MODE })
}

function test_retry_requests_on_error_inner(mutable t: &testing::T, mode: TestMode) {
    let new_request_1 = function(method: string, url_str: string, body: io::Reader) -> &Request {
        let (req, err) = new_request(method, url_str, body)
        if err != nil {
            t.fatal(err)
        }
        return req
    }
    let test_cases: [struct { name: string, failure_n: integer, failure_err: Error, req: () -> &Request, req_string: string }] = [struct { name: string, failure_n: integer, failure_err: Error, req: () -> &http::Request, req_string: string } {
        name: "IdempotentNoBodySomeWritten",
        failure_n: 1,
        failure_err: export_err_server_closed_idle,
        req: function() -> &Request {
            return new_request_1("GET", "http://fake.golang", nil)
        },
        req_string: "GET / HTTP/1.1\\r\\nHost: fake.golang\\r\\nUser-Agent: Go-http-client/1.1\\r\\nAccept-Encoding: gzip\\r\\n\\r\\n",
    }, struct { name: string, failure_n: integer, failure_err: Error, req: () -> &http::Request, req_string: string } {
        name: "IdempotentGetBodySomeWritten",
        failure_n: 1,
        failure_err: export_err_server_closed_idle,
        req: function() -> &Request {
            return new_request_1("GET", "http://fake.golang", strings::new_reader("foo\n"))
        },
        req_string: "GET / HTTP/1.1\\r\\nHost: fake.golang\\r\\nUser-Agent: Go-http-client/1.1\\r\\nContent-Length: 4\\r\\nAccept-Encoding: gzip\\r\\n\\r\\nfoo\\n",
    }, struct { name: string, failure_n: integer, failure_err: Error, req: () -> &http::Request, req_string: string } {
        name: "NothingWrittenNoBody",
        failure_n: 0,
        failure_err: errors::new("second write fails"),
        req: function() -> &Request {
            return new_request_1("DELETE", "http://fake.golang", nil)
        },
        req_string: "DELETE / HTTP/1.1\\r\\nHost: fake.golang\\r\\nUser-Agent: Go-http-client/1.1\\r\\nAccept-Encoding: gzip\\r\\n\\r\\n",
    }, struct { name: string, failure_n: integer, failure_err: Error, req: () -> &http::Request, req_string: string } {
        name: "NothingWrittenGetBody",
        failure_n: 0,
        failure_err: errors::new("second write fails"),
        req: function() -> &Request {
            return new_request_1("POST", "http://fake.golang", strings::new_reader("foo\n"))
        },
        req_string: "POST / HTTP/1.1\\r\\nHost: fake.golang\\r\\nUser-Agent: Go-http-client/1.1\\r\\nContent-Length: 4\\r\\nAccept-Encoding: gzip\\r\\n\\r\\nfoo\\n",
    }]
    for tc in test_cases {
        t.run(tc.name, function(mutable t: &testing::T) {
            let mutable mu = sync::Mutex {}
            let mutable logbuf = strings::Builder {}
            let logf = function(format: string, args: [any]...) {
                mu.lock()
                defer mu.unlock()
                fmt::fprintf(&logbuf, format, args...)
                logbuf.write_byte('\n')
            }
            let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
                logf("Handler")
                w.header().set("X-Status", "ok")
            } as HandlerFunc).ts
            let mutable write_num_atomic: int32 = 0
            let mutable c = ts.client()
            (assert_as<&Transport>(c.transport)).dial = function(network: string, addr: string) -> (net::Conn, Error) {
                logf("Dial")
                let (c, err) = net::dial(network, ts.listener.addr().string())
                if err != nil {
                    logf("Dial error: %v", err)
                    return (nil, err)
                }
                return (&WriterFuncConn { conn: c, write_field: function(p: [byte]) -> (integer, Error) {
                    if atomic::add_int32(&write_num_atomic, 1) == 2 {
                        logf("intentional write failure")
                        return (tc.failure_n, tc.failure_err)
                    }
                    logf("Write(%q)", p)
                    return c.write(p)
                } }, nil)
            }
            set_round_trip_retried(function() {
                logf("Retried.")
            })
            defer set_round_trip_retried(nil)
            {
                let mutable i = 0
                while i < 3 {
                    let t0 = time::now()
                    let req = tc.req()
                    let (res, err) = c.do(req)
                    if err != nil {
                        if time::since(t0) < *max_write_wait_before_conn_reuse / 2 {
                            mu.lock()
                            let got = logbuf.string()
                            mu.unlock()
                            t.fatalf("i=%d: Do = %v; log:\n%s", i, err, got)
                        }
                        t.skipf("connection likely wasn't recycled within %d, interfering with actual test; skipping", *max_write_wait_before_conn_reuse)
                    }
                    res.body.close()
                    if res.request != req {
                        t.errorf("Response.Request != original request; want identical Request")
                    }
                    i += 1
                }
            }
            mu.lock()
            let got = logbuf.string()
            mu.unlock()
            let want = fmt::sprintf("Dial\nWrite(\"%s\")\nHandler\nintentional write failure\nRetried.\nDial\nWrite(\"%s\")\nHandler\nWrite(\"%s\")\nHandler\n", tc.req_string, tc.req_string, tc.req_string)
            if got != want {
                t.errorf("Log of events differs. Got:\n%s\nWant:\n%s", got, want)
            }
        })
    }
}

// Issue 6981
export function test_transport_closes_body_on_error(t: &testing::T) {
    run(t, test_transport_closes_body_on_error_inner)
}

function test_transport_closes_body_on_error_inner(mutable t: &testing::T, mode: TestMode) {
    let read_body = Channel<Error>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (_, err) = io::read_all(r.body)
        read_body.send(err)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let fake_err = errors::new("fake error")
    let did_close = Channel<boolean>::new(1)
    let (req, _) = new_request("POST", ts.url, Anon_transport_test_36 { reader: io::multi_reader(io::limit_reader('x' as NeverEnding, 1 << 20), iotest::err_reader(fake_err)), closer: function() -> Error {
        wait race {
            did_close.send(true) => {
            }
            _ => {
            }
        }
        return nil
    } as CloserFunc })
    req.header.set("Expect", "100-continue")
    let (res, err) = c.do(req)
    if res != nil {
        defer res.body.close()
    }
    if err == nil or not strings::contains(err.error(), fake_err.error()) {
        t.fatalf("Do error = %v; want something containing %q", err, fake_err.error())
    }
    {
        let err = read_body.receive()
        if err == nil {
            t.errorf("Unexpected success reading request body from handler; want 'unexpected EOF reading trailer'")
        }
    }
    wait race {
        did_close.receive() => {
        }
        _ => {
            t.errorf("didn't see Body.Close")
        }
    }
}

export function test_transport_dial_tls(t: &testing::T) {
    run(t, test_transport_dial_tls_inner, ([TestMode]) { HTTPS1_MODE, HTTP2_MODE })
}

function test_transport_dial_tls_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable mu = sync::Mutex {}
    let mutable got_req: boolean = false
    let mutable did_dial: boolean = false
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        mu.lock()
        got_req = true
        mu.unlock()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial_tls = function(netw: string, addr: string) -> (net::Conn, Error) {
        mu.lock()
        did_dial = true
        mu.unlock()
        let (mutable c, err) = tls::dial(netw, addr, (assert_as<&Transport>(c.transport)).tls_client_config)
        if err != nil {
            return (nil, err)
        }
        return (c, c.handshake())
    }
    let (res, err) = c.get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    mu.lock()
    if not got_req {
        t.error("didn't get request")
    }
    if not did_dial {
        t.error("didn't use dial hook")
    }
}

export function test_transport_dial_context(t: &testing::T) {
    run(t, test_transport_dial_context_inner, http3_skipped_mode)
}

function test_transport_dial_context_inner(mutable t: &testing::T, mode: TestMode) {
    let ctx_key = "some-key"
    let ctx_value = "some-value"
    let mutable mu = sync::Mutex {}
    let mutable got_req: boolean = false
    let mutable got_ctx_value: any = nil
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        mu.lock()
        got_req = true
        mu.unlock()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial_context = function(ctx: context::Context, netw: string, addr: string) -> (net::Conn, Error) {
        mu.lock()
        got_ctx_value = ctx.value(ctx_key)
        mu.unlock()
        return net::dial(netw, addr)
    }
    let (mutable req, mutable err) = new_request("GET", ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    let ctx = context::with_value(context::background(), ctx_key, ctx_value)
    let (res, _re_37_1) = c.do(req.with_context(ctx))
    err = _re_37_1
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    mu.lock()
    if not got_req {
        t.error("didn't get request")
    }
    {
        let got = got_ctx_value
        let want = ctx_value
        if got != want {
            t.errorf("got context with value %v, want %v", got, want)
        }
    }
}

export function test_transport_dial_tls_context(t: &testing::T) {
    run(t, test_transport_dial_tls_context_inner, ([TestMode]) { HTTPS1_MODE, HTTP2_MODE })
}

function test_transport_dial_tls_context_inner(mutable t: &testing::T, mode: TestMode) {
    let ctx_key = "some-key"
    let ctx_value = "some-value"
    let mutable mu = sync::Mutex {}
    let mutable got_req: boolean = false
    let mutable got_ctx_value: any = nil
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        mu.lock()
        got_req = true
        mu.unlock()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).dial_tls_context = function(ctx: context::Context, netw: string, addr: string) -> (net::Conn, Error) {
        mu.lock()
        got_ctx_value = ctx.value(ctx_key)
        mu.unlock()
        let (mutable c, err) = tls::dial(netw, addr, (assert_as<&Transport>(c.transport)).tls_client_config)
        if err != nil {
            return (nil, err)
        }
        return (c, c.handshake_context(ctx))
    }
    let (mutable req, mutable err) = new_request("GET", ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    let ctx = context::with_value(context::background(), ctx_key, ctx_value)
    let (res, _re_38_1) = c.do(req.with_context(ctx))
    err = _re_38_1
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    mu.lock()
    if not got_req {
        t.error("didn't get request")
    }
    {
        let got = got_ctx_value
        let want = ctx_value
        if got != want {
            t.errorf("got context with value %v, want %v", got, want)
        }
    }
}

// Test for issue 8755
// Ensure that if a proxy returns an error, it is exposed by RoundTrip
export function test_round_trip_returns_proxy_error(mutable t: &testing::T) {
    let bad_proxy = function(_: &Request) -> (&url::URL, Error) {
        return (nil, errors::new("errorMessage"))
    }
    let mutable tr = &Transport { proxy: bad_proxy }
    let (req, _) = new_request("GET", "http://example.com", nil)
    let (_, err) = tr.round_trip(req)
    if err == nil {
        t.error("Expected proxy error to be returned by RoundTrip")
    }
}

// tests that putting an idle conn after a call to CloseIdleConns does return it
export function test_transport_close_idle_conns_then_return(mutable t: &testing::T) {
    let mutable tr = &Transport {}
    let want_idle = function(when_val: string, n: integer) -> boolean {
        let got = tr.idle_conn_count_for_testing("http", "example.com")
        if got == n {
            return true
        }
        t.errorf("%s: idle conns = %d; want %d", when_val, got, n)
        return false
    }
    want_idle("start", 0)
    if not tr.put_idle_test_conn("http", "example.com") {
        t.fatal("put failed")
    }
    if not tr.put_idle_test_conn("http", "example.com") {
        t.fatal("second put failed")
    }
    want_idle("after put", 2)
    tr.close_idle_connections()
    if not tr.is_idle_for_testing() {
        t.error("should be idle after CloseIdleConnections")
    }
    want_idle("after close idle", 0)
    if tr.put_idle_test_conn("http", "example.com") {
        t.fatal("put didn't fail")
    }
    want_idle("after second put", 0)
    tr.queue_for_idle_conn_for_testing()
    if tr.is_idle_for_testing() {
        t.error("shouldn't be idle after QueueForIdleConnForTesting")
    }
    if not tr.put_idle_test_conn("http", "example.com") {
        t.fatal("after re-activation")
    }
    want_idle("after final put", 1)
}

// Test for issue 34282
// Ensure that getConn doesn't call the GotConn trace hook on an HTTP/2 idle conn
export function test_transport_trace_got_conn_h2_idle_conns(mutable t: &testing::T) {
    let mutable tr = &Transport {}
    let want_idle = function(when_val: string, n: integer) -> boolean {
        let got = tr.idle_conn_count_for_testing("https", "example.com:443")
        if got == n {
            return true
        }
        t.errorf("%s: idle conns = %d; want %d", when_val, got, n)
        return false
    }
    want_idle("start", 0)
    let alt = function() {
    } as FuncRoundTripper
    if not tr.put_idle_test_conn_h2("https", "example.com:443", alt) {
        t.fatal("put failed")
    }
    want_idle("after put", 1)
    let ctx = httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { got_conn: function(_: httptrace::GotConnInfo) {
        t.error("GotConn called")
    } })
    let (req, _) = new_request_with_context(ctx, METHOD_GET, "https://example.com", nil)
    let (_, err) = tr.round_trip(req)
    if err != err_fake_round_trip {
        t.errorf("got error: %v; want %q", err, err_fake_round_trip)
    }
    want_idle("after round trip", 1)
}

// https://go.dev/issue/70515
// When the first request on a new connection fails, we do not retry the request.
// If the first request on a connection races with IdleConnTimeout,
// we should not fail the request.
export function test_transport_idle_conn_races_request(t: &testing::T) {
    run_synctest(t, test_transport_idle_conn_races_request_inner, ([TestMode]) { HTTP1_MODE, HTTP2_UNENCRYPTED_MODE })
}

function test_transport_idle_conn_races_request_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_UNENCRYPTED_MODE {
        t.skip("remove skip when #70515 is fixed")
    }
    let timeout = 1 * time::MILLISECOND
    let tr_func = function(mutable tr: &Transport) {
        tr.idle_conn_timeout = timeout
    }
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc, tr_func, opt_fake_net)
    cst.li.track_conns = true
    let dialc = Channel<struct {}>::new()
    cst.li.on_dial = function() {
        dialc.receive()
    }
    let closec = Channel<struct {}>::new()
    cst.li.on_close = function(_: &FakeNetConn) {
        closec.receive()
    }
    let (ctx, cancel) = context::with_cancel(context::background())
    let req1c = Channel<Error>::new()
    concurrently { function() {
        let (req, _) = new_request_with_context(ctx, "GET", cst.ts.url, nil)
        let (resp, err) = cst.c.do(req)
        if err == nil {
            resp.body.close()
        }
        req1c.send(err)
    }() }
    synctest::wait()
    cancel()
    synctest::wait()
    {
        let err = req1c.receive()
        if err == nil {
            t.fatal("expected request to fail, but it succeeded")
        }
    }
    dialc.close()
    synctest::wait()
    time::sleep(timeout)
    synctest::wait()
    let req2c = Channel<Error>::new()
    concurrently { function() {
        let (resp, err) = cst.c.get(cst.ts.url)
        if err == nil {
            resp.body.close()
        }
        req2c.send(err)
    }() }
    closec.close()
    {
        let err = req2c.receive()
        if err != nil {
            t.fatalf("Get: %v", err)
        }
    }
}

export function test_transport_removes_conns_after_idle(t: &testing::T) {
    run_synctest(t, test_transport_removes_conns_after_idle_inner, http3_skipped_mode)
}

function test_transport_removes_conns_after_idle_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping in short mode")
    }
    let timeout = 1 * time::SECOND
    let tr_func = function(mutable tr: &Transport) {
        tr.max_conns_per_host = 1
        tr.max_idle_conns_per_host = 1
        tr.idle_conn_timeout = timeout
    }
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("X-Addr", r.remote_addr)
    } as HandlerFunc, tr_func, opt_fake_net)
    let make_request = function() -> string {
        let (resp, err) = cst.c.get(cst.ts.url)
        if err != nil {
            t.fatalf("got error: %s", err)
        }
        resp.body.close()
        return resp.header.get("X-Addr")
    }
    let addr1 = make_request()
    time::sleep(timeout / 2)
    synctest::wait()
    let addr2 = make_request()
    if addr1 != addr2 {
        t.fatalf("two requests made within IdleConnTimeout should have used the same conn, but used %v, %v", addr1, addr2)
    }
    time::sleep(timeout)
    synctest::wait()
    let addr3 = make_request()
    if addr1 == addr3 {
        t.fatalf("two requests made more than IdleConnTimeout apart should have used different conns, but used %v, %v", addr1, addr3)
    }
}

export function test_transport_removes_conns_after_broken(t: &testing::T) {
    run_synctest(t, test_transport_removes_conns_after_broken_inner, http3_skipped_mode)
}

function test_transport_removes_conns_after_broken_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping in short mode")
    }
    let tr_func = function(mutable tr: &Transport) {
        tr.max_conns_per_host = 1
        tr.max_idle_conns_per_host = 1
    }
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("X-Addr", r.remote_addr)
    } as HandlerFunc, tr_func, opt_fake_net)
    cst.li.track_conns = true
    let make_request = function() -> string {
        let (resp, err) = cst.c.get(cst.ts.url)
        if err != nil {
            t.fatalf("got error: %s", err)
        }
        resp.body.close()
        return resp.header.get("X-Addr")
    }
    let addr1 = make_request()
    let addr2 = make_request()
    if addr1 != addr2 {
        t.fatalf("successive requests should have used the same conn, but used %v, %v", addr1, addr2)
    }
    synctest::wait()
    cst.li.conns[0].peer.close()
    synctest::wait()
    let addr3 = make_request()
    if addr1 == addr3 {
        t.fatalf("successive requests made with conn broken between should have used different conns, but used %v, %v", addr1, addr3)
    }
}

// This tests that a client requesting a content range won't also
// implicitly ask for gzip support. If they want that, they need to do it
// on their own.
// golang.org/issue/8923
export function test_transport_range_and_gzip(t: &testing::T) {
    run(t, test_transport_range_and_gzip_inner)
}

function test_transport_range_and_gzip_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if strings::contains(r.header.get("Accept-Encoding"), "gzip") {
            t.error("Transport advertised gzip support in the Accept header")
        }
        if r.header.get("Range") == "" {
            t.error("no Range in request")
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let (req, _) = new_request("GET", ts.url, nil)
    req.header.set("Range", "bytes=7-11")
    let (res, err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
}

// Test for issue 10474
export function test_transport_response_cancel_race(t: &testing::T) {
    run(t, test_transport_response_cancel_race_inner)
}

function test_transport_response_cancel_race_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let b: [byte; 1024] = ([byte; 1024])::zero()
        w.write(b[..])
    } as HandlerFunc).ts
    let mutable tr = assert_as<&Transport>(ts.client().transport)
    let (req, mutable err) = new_request("GET", ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    let (mutable res, _re_39_1) = tr.round_trip(req)
    err = _re_39_1
    if err != nil {
        t.fatal(err)
    }
    {
        let (_, err) = io::copy(io::discard, res.body)
        if err != nil {
            t.fatal(err)
        }
    }
    let (req2, _re_40_1) = new_request("GET", ts.url, nil)
    err = _re_40_1
    if err != nil {
        t.fatal(err)
    }
    tr.cancel_request(req)
    (res, err) = tr.round_trip(req2)
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
}

// Test for issue 19248: Content-Encoding's value is case insensitive.
export function test_transport_content_encoding_case_insensitive(t: &testing::T) {
    run(t, test_transport_content_encoding_case_insensitive_inner, http3_skipped_mode)
}

function test_transport_content_encoding_case_insensitive_inner(mutable t: &testing::T, mode: TestMode) {
    for ce in (([string]) { "gzip", "GZIP" }) {
        t.run(ce, function(mutable t: &testing::T) {
            const ENCODED_STRING = "Hello Gopher"
            let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
                w.header().set("Content-Encoding", ce)
                let mutable gz = gzip::new_writer(w)
                gz.write(ENCODED_STRING as [byte])
                gz.close()
            } as HandlerFunc).ts
            let (res, mutable err) = ts.client().get(ts.url)
            if err != nil {
                t.fatal(err)
            }
            let (body, _re_41_1) = io::read_all(res.body)
            err = _re_41_1
            res.body.close()
            if err != nil {
                t.fatal(err)
            }
            if body as string != ENCODED_STRING {
                t.fatalf("Expected body %q, got: %q\n", ENCODED_STRING, body as string)
            }
        })
    }
}

// https://go.dev/issue/49621
export function test_conn_closed_before_request_is_written(t: &testing::T) {
    run(t, test_conn_closed_before_request_is_written_inner, test_not_parallel, ([TestMode]) { HTTP1_MODE })
}

function test_conn_closed_before_request_is_written_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc, function(mutable tr: &Transport) {
        tr.dial_context = function(_: context::Context, network: string, addr: string) -> (net::Conn, Error) {
            return (&FuncConn { read_field: function(_: [byte]) -> (integer, Error) {
                return (0, errors::new("error"))
            }, write_field: function(_: [byte]) -> (integer, Error) {
                return (0, errors::new("error"))
            } }, nil)
        }
    }).ts
    set_enter_round_trip_hook(function() {
        time::sleep(1 * time::MILLISECOND)
    })
    defer set_enter_round_trip_hook(nil)
    let mutable closes: integer = 0
    let (_, err) = ts.client().post(ts.url, "text/plain", CountCloseReader { n: &closes, reader: strings::new_reader("hello") })
    if err == nil {
        t.fatalf("expected request to fail, but it did not")
    }
    if closes != 1 {
        t.errorf("after RoundTrip, request body was closed %v times; want 1", closes)
    }
}

// LogWritesConn is a net.Conn that logs each Write call to writes
// and then proxies to w.
// It proxies Read calls to a reader it receives from rch.
struct LogWritesConn {
    export conn: net::Conn,
    w: io::Writer,
    rch: Channel<io::Reader>,
    r: io::Reader,
    mu: sync::Mutex,
    writes: [string],
}

export function (self_recv: LogWritesConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: LogWritesConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: LogWritesConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: LogWritesConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: LogWritesConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (mutable c: &LogWritesConn).write(p: [byte]) -> (integer, Error) {
    c.mu.lock()
    defer c.mu.unlock()
    c.writes = c.writes.appending(p as string)
    return c.w.write(p)
}

export function (mutable c: &LogWritesConn).read(p: [byte]) -> (integer, Error) {
    if c.r == nil {
        c.r = c.rch.receive()
    }
    return c.r.read(p)
}

export function (c: &LogWritesConn).close() -> Error {
    return nil
}

// Issue 6574
export function test_transport_flushes_body_chunks(mutable t: &testing::T) {
    defer after_test(t)
    let res_body = Channel<io::Reader>::new(1)
    let (connr, connw) = io::pipe()
    let lw = &LogWritesConn { rch: res_body, w: connw }
    let mutable tr = &Transport { dial: function(network: string, addr: string) -> (net::Conn, Error) {
        return (lw, nil)
    } }
    let (bodyr, mutable bodyw) = io::pipe()
    concurrently { function() {
        defer bodyw.close()
        {
            let mutable i = 0
            while i < 3 {
                fmt::fprintf(bodyw, "num%d\n", i)
                i += 1
            }
        }
    }() }
    let resc = Channel<&Response>::new()
    concurrently { function() {
        let (req, _) = new_request("POST", "http://localhost:8080", bodyr)
        req.header.set("User-Agent", "x")
        let (res, err) = tr.round_trip(req)
        if err != nil {
            t.errorf("RoundTrip: %v", err)
            resc.close()
            return
        }
        resc.send(res)
    }() }
    let (req, err) = read_request(bufio::new_reader(connr))
    if err != nil {
        t.fatal(err)
    }
    io::copy(io::discard, req.body)
    res_body.send(strings::new_reader("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"))
    let (res, ok) = resc.receive()
    if not ok {
        return
    }
    defer res.body.close()
    let want = [
        "POST / HTTP/1.1\r\nHost: localhost:8080\r\nUser-Agent: x\r\nTransfer-Encoding: chunked\r\nAccept-Encoding: gzip\r\n\r\n",
        "5\r\nnum0\n\r\n", "5\r\nnum1\n\r\n", "5\r\nnum2\n\r\n", "0\r\n\r\n"
    ]
    if not slices::equal(lw.writes, want) {
        t.errorf("Writes differed.\n Got: %q\nWant: %q\n", lw.writes, want)
    }
}

// Issue 22088: flush Transport request headers if we're not sure the body won't block on read.
export function test_transport_flushes_request_header(t: &testing::T) {
    run(t, test_transport_flushes_request_header_inner)
}

function test_transport_flushes_request_header_inner(mutable t: &testing::T, mode: TestMode) {
    let got_req = Channel<struct {}>::new()
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        got_req.close()
    } as HandlerFunc)
    let (pr, mutable pw) = io::pipe()
    let (req, err) = new_request("POST", cst.ts.url, pr)
    if err != nil {
        t.fatal(err)
    }
    let got_res = Channel<struct {}>::new()
    concurrently { function() {
        defer got_res.close()
        let (res, err) = cst.tr.round_trip(req)
        if err != nil {
            t.error(err)
            return
        }
        res.body.close()
    }() }
    got_req.receive()
    pw.close()
    got_res.receive()
}

struct WgReadCloser {
    export reader: io::Reader,
    wg: &sync::WaitGroup,
    closed: boolean,
}

export function (self_recv: WgReadCloser).read(p: [byte]) -> (integer, Error) {
    return self_recv.reader.read(p)
}

export function (mutable c: &WgReadCloser).close() -> Error {
    if c.closed {
        return net::err_closed
    }
    c.closed = true
    c.wg.done()
    return nil
}

// Issue 11745.
export function test_transport_prefers_response_over_write_error(t: &testing::T) {
    run(t, test_transport_prefers_response_over_write_error_inner, test_not_parallel, http3_skipped_mode)
}

function test_transport_prefers_response_over_write_error_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping in short mode")
    }
    run_time_sensitive_test(t, [
        1 * time::MILLISECOND, 5 * time::MILLISECOND, 10 * time::MILLISECOND,
        50 * time::MILLISECOND, 100 * time::MILLISECOND, 500 * time::MILLISECOND, time::SECOND,
        5 * time::SECOND
    ], function(mutable t: &testing::T, timeout: time::Duration) -> Error {
        set_rst_avoidance_delay(t, timeout)
        t.logf("set RST avoidance delay to %v", timeout)
        const CONTENT_LENGTH_LIMIT = 1024 * 1024
        let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
            if r.content_length >= CONTENT_LENGTH_LIMIT {
                w.write_header(STATUS_BAD_REQUEST)
                r.body.close()
                return
            }
            w.write_header(STATUS_OK)
        } as HandlerFunc)
        defer cst.close()
        let mutable ts = cst.ts
        let mutable c = ts.client()
        let count = 100
        let big_body = strings::repeat("a", CONTENT_LENGTH_LIMIT * 2)
        let mutable wg = sync::WaitGroup {}
        defer wg.wait()
        let get_body = function() -> (io::ReadCloser, Error) {
            wg.add(1)
            let body = &WgReadCloser { reader: strings::new_reader(big_body), wg: &wg }
            return (body, nil)
        }
        {
            let mutable i = 0
            while i < count {
                let (req_body, _) = get_body()
                let (mutable req, mutable err) = new_request("PUT", ts.url, req_body)
                if err != nil {
                    req_body.close()
                    t.fatal(err)
                }
                req.content_length = big_body.length() as int64
                req.get_body = get_body
                let (resp, _re_42_1) = c.do(req)
                err = _re_42_1
                if err != nil {
                    return fmt::errorf("Do %d: %v", i, err)
                } else {
                    resp.body.close()
                    if resp.status_code != 400 {
                        t.errorf("Expected status code 400, got %v", resp.status)
                    }
                }
                i += 1
            }
        }
        return nil
    })
}

export function test_transport_automatic_http2(t: &testing::T) {
    test_transport_auto_http(t, &Transport {}, true)
}

export function test_transport_automatic_http2_dialer_and_tls_config_supports_http2_and_tls_config(t: &testing::T) {
    test_transport_auto_http(t, &Transport { force_attempt_http2: true, tls_client_config: &tls::Config {} }, true)
}

// golang.org/issue/14391: also check DefaultTransport
export function test_transport_automatic_http2_default_transport(t: &testing::T) {
    test_transport_auto_http(t, assert_as<&Transport>(default_transport), true)
}

export function test_transport_automatic_http2_tls_next_proto(t: &testing::T) {
    test_transport_auto_http(t, &Transport { tls_next_proto: ({string: (string, &tls::Conn) -> RoundTripper})::new() }, false)
}

export function test_transport_automatic_http2_tls_config(t: &testing::T) {
    test_transport_auto_http(t, &Transport { tls_client_config: &tls::Config {} }, false)
}

export function test_transport_automatic_http2_expect_continue_timeout(t: &testing::T) {
    test_transport_auto_http(t, &Transport { expect_continue_timeout: 1 * time::SECOND }, true)
}

export function test_transport_automatic_http2_dial(t: &testing::T) {
    let d = net::Dialer {}
    test_transport_auto_http(t, &Transport { dial: d.dial }, false)
}

export function test_transport_automatic_http2_dial_context(t: &testing::T) {
    let d = net::Dialer {}
    test_transport_auto_http(t, &Transport { dial_context: d.dial_context }, false)
}

export function test_transport_automatic_http2_dial_tls(t: &testing::T) {
    test_transport_auto_http(t, &Transport { dial_tls: function(network: string, addr: string) -> (net::Conn, Error) {
        panic("unused")
    } }, false)
}

function test_transport_auto_http(mutable t: &testing::T, mutable tr: &Transport, want_h2: boolean) {
    cond_skip_http2(t)
    let (_, err) = tr.round_trip(&Request {})
    if err == nil {
        t.error("expected error from RoundTrip")
    }
    {
        let reg = tr.tls_next_proto["h2"] != nil
        if reg != want_h2 {
            t.errorf("HTTP/2 registered = %v; want %v", reg, want_h2)
        }
    }
}

// Issue 13633: there was a race where we returned bodyless responses
// to callers before recycling the persistent connection, which meant
// a client doing two subsequent requests could end up on different
// connections. It's somewhat harmless but enough tests assume it's
// not true in order to test other things that it's worth fixing.
// Plus it's nice to be consistent and not have timing-dependent
// behavior.
export function test_transport_reuse_conn_empty_response_body(t: &testing::T) {
    run(t, test_transport_reuse_conn_empty_response_body_inner)
}

function test_transport_reuse_conn_empty_response_body_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("X-Addr", r.remote_addr)
    } as HandlerFunc)
    let mutable n = 100
    if testing::short() {
        n = 10
    }
    let mutable first_addr: string = ""
    {
        let mutable i = 0
        while i < n {
            let (res, err) = cst.c.get(cst.ts.url)
            if err != nil {
                log::fatal(err)
            }
            let addr = res.header.get("X-Addr")
            if i == 0 {
                first_addr = addr
            } else if addr != first_addr {
                t.fatalf("On request %d, addr %q != original addr %q", i + 1, addr, first_addr)
            }
            res.body.close()
            i += 1
        }
    }
}

// Issue 13839
export function test_no_crash_returning_transport_alt_conn(mutable t: &testing::T) {
    let (cert, mutable err) = tls::x509_key_pair(testcert::localhost_cert, testcert::localhost_key)
    if err != nil {
        t.fatal(err)
    }
    let ln = new_local_listener(t)
    defer ln.close()
    let mutable wg = sync::WaitGroup {}
    set_pending_dial_hooks(function() {
        wg.add(1)
    }, wg.done)
    defer set_pending_dial_hooks(nil, nil)
    let test_done = Channel<struct {}>::new()
    defer test_done.close()
    concurrently { function() {
        let tln = tls::new_listener(ln, &tls::Config { next_protos: ["foo"], certificates: [cert] })
        let (sc, err) = tln.accept()
        if err != nil {
            t.error(err)
            return
        }
        {
            let err = (assert_as<&tls::Conn>(sc)).handshake()
            if err != nil {
                t.error(err)
                return
            }
        }
        test_done.receive()
        sc.close()
    }() }
    let addr = ln.addr().string()
    let (mutable req, _) = new_request("GET", "https://fake.tld/", nil)
    let cancel = Channel<struct {}>::new()
    req.cancel = cancel
    let do_returned = Channel<boolean>::new(1)
    let made_round_tripper = Channel<boolean>::new(1)
    let tr = &Transport {
        disable_keep_alives: true,
        tls_next_proto: { "foo": function(authority: string, c: &tls::Conn) -> RoundTripper {
            made_round_tripper.send(true)
            return function() {
                t.error("foo RoundTripper should not be called")
            } as FuncRoundTripper
        } },
        dial: function(_: string, _: string) -> (net::Conn, Error) {
            panic("shouldn't be called")
        },
        dial_tls: function(_: string, _: string) -> (net::Conn, Error) {
            let (mutable tc, err) = tls::dial("tcp", addr, &tls::Config { insecure_skip_verify: true, next_protos: ["foo"] })
            if err != nil {
                return (nil, err)
            }
            {
                let err = tc.handshake()
                if err != nil {
                    return (nil, err)
                }
            }
            cancel.close()
            do_returned.receive()
            return (tc, nil)
        },
    }
    let mutable c = &Client { transport: tr }
    (_, err) = c.do(req)
    {
        let (ue, ok) = try_as<&url::ErrorValue>(err)
        if not ok or ue.err != export_err_request_canceled_conn {
            t.fatalf("Do error = %v; want url.Error with errRequestCanceledConn", err)
        }
    }
    do_returned.send(true)
    made_round_tripper.receive()
    wg.wait()
}

export function test_transport_reuse_connection_gzip_chunked(t: &testing::T) {
    run(t, function(t: &testing::T, mode: TestMode) {
        test_transport_reuse_connection_gzip(t, mode, true)
    })
}

export function test_transport_reuse_connection_gzip_content_length(t: &testing::T) {
    run(t, function(t: &testing::T, mode: TestMode) {
        test_transport_reuse_connection_gzip(t, mode, false)
    })
}

// Make sure we re-use underlying TCP connection for gzipped responses too.
function test_transport_reuse_connection_gzip(mutable t: &testing::T, mode: TestMode, chunked: boolean) {
    let addr = Channel<string>::new(2)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        addr.send(r.remote_addr)
        w.header().set("Content-Encoding", "gzip")
        if chunked {
            (assert_as<Flusher>(w)).flush()
        }
        w.write(rgz)
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let trace = &httptrace::ClientTrace {
        get_conn: function(host_port: string) {
            t.logf("GetConn(%q)", host_port)
        },
        got_conn: function(ci: httptrace::GotConnInfo) {
            t.logf("GotConn(%+v)", ci)
        },
        put_idle_conn: function(err: Error) {
            t.logf("PutIdleConn(%v)", err)
        },
        connect_start: function(network: string, addr: string) {
            t.logf("ConnectStart(%q, %q)", network, addr)
        },
        connect_done: function(network: string, addr: string, err: Error) {
            t.logf("ConnectDone(%q, %q, %v)", network, addr, err)
        },
    }
    let ctx = httptrace::with_client_trace(context::background(), trace)
    {
        let mutable i = 0
        while i < 2 {
            let (mutable req, _) = new_request("GET", ts.url, nil)
            req = req.with_context(ctx)
            let (res, err) = c.do(req)
            if err != nil {
                t.fatal(err)
            }
            let buf = ([byte])::with_length(rgz.length())
            {
                let (n, err) = io::read_full(res.body, buf)
                if err != nil {
                    t.errorf("%d. ReadFull = %v, %v", i, n, err)
                }
            }
            i += 1
        }
    }
    let a1 = addr.receive()
    let a2 = addr.receive()
    if a1 != a2 {
        t.fatalf("didn't reuse connection")
    }
}

export function test_transport_response_header_length(t: &testing::T) {
    run(t, test_transport_response_header_length_inner, http3_skipped_mode)
}

function test_transport_response_header_length_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE {
        t.skip("HTTP/2 Transport doesn't support MaxResponseHeaderBytes")
    }
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.url.path == "/long" {
            w.header().set("Long", strings::repeat("a", 1 << 20))
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).max_response_header_bytes = 512 << 10
    {
        let (res, err) = c.get(ts.url)
        if err != nil {
            t.fatal(err)
        } else {
            res.body.close()
        }
    }
    let (res, err) = c.get(ts.url + "/long")
    if err == nil {
        defer res.body.close()
        let mutable n: int64 = 0
        for (k, vv) in res.header {
            for v in vv {
                n += (k.length() as int64) + (v.length() as int64)
            }
        }
        t.fatalf("Unexpected success. Got %v and %d bytes of response headers", res.status, n)
    }
    {
        let want = "server response headers exceeded 524288 bytes"
        if not strings::contains(err.error(), want) {
            t.errorf("got error: %v; want %q", err, want)
        }
    }
}

export function test_transport_event_trace(t: &testing::T) {
    run(t, function(t: &testing::T, mode: TestMode) {
        test_transport_event_trace_inner(t, mode, false)
    }, test_not_parallel, http3_skipped_mode)
}

// test a non-nil httptrace.ClientTrace but with all hooks set to zero.
export function test_transport_event_trace_no_hooks(t: &testing::T) {
    run(t, function(t: &testing::T, mode: TestMode) {
        test_transport_event_trace_inner(t, mode, true)
    }, test_not_parallel, http3_skipped_mode)
}

function test_transport_event_trace_inner(mutable t: &testing::T, mode: TestMode, no_hooks: boolean) {
    const RES_BODY = "some body"
    let got_wrote_req_event = Channel<struct {}>::new(500)
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method == "GET" {
            return
        }
        {
            let (_, err) = io::read_all(r.body)
            if err != nil {
                t.error(err)
            }
        }
        if not no_hooks {
            got_wrote_req_event.receive()
        }
        io::write_string(w, RES_BODY)
    } as HandlerFunc, function(mutable tr: &Transport) {
        if tr.tls_client_config != nil {
            tr.tls_client_config.insecure_skip_verify = true
        }
    })
    defer cst.close()
    cst.tr.expect_continue_timeout = 1 * time::SECOND
    let mutable mu = sync::Mutex {}
    let mutable buf = strings::Builder {}
    let logf = function(format: string, args: [any]...) {
        mu.lock()
        defer mu.unlock()
        fmt::fprintf(&buf, format, args...)
        buf.write_byte('\n')
    }
    let addr_str = cst.ts.listener.addr().string()
    let (ip, port, mutable err) = net::split_host_port(addr_str)
    if err != nil {
        t.fatal(err)
    }
    let ctx = context::with_value(context::background(), nettrace::LookupIPAltResolverKey {}, function(ctx: context::Context, network: string, host: string) -> ([net::IPAddr], Error) {
        if host != "dns-is-faked.golang" {
            t.errorf("unexpected DNS host lookup for %q/%q", network, host)
            return (nil, nil)
        }
        return ([net::IPAddr { ip: net::parse_ip(ip) }], nil)
    })
    let body = "some body"
    let (mutable req, _) = new_request("POST", cst.scheme() + "://dns-is-faked.golang:" + port, strings::new_reader(body))
    req.header["X-Foo-Multiple-Vals"] = ["bar", "baz"]
    let mutable trace = &httptrace::ClientTrace {
        get_conn: function(host_port: string) {
            logf("Getting conn for %v ...", host_port)
        },
        got_conn: function(ci: httptrace::GotConnInfo) {
            logf("got conn: %+v", ci)
        },
        got_first_response_byte: function() {
            logf("first response byte")
        },
        put_idle_conn: function(err: Error) {
            logf("PutIdleConn = %v", err)
        },
        dns_start: function(e: httptrace::DNSStartInfo) {
            logf("DNS start: %+v", e)
        },
        dns_done: function(e: httptrace::DNSDoneInfo) {
            logf("DNS done: %+v", e)
        },
        connect_start: function(network: string, addr: string) {
            logf("ConnectStart: Connecting to %s %s ...", network, addr)
        },
        connect_done: function(network: string, addr: string, err: Error) {
            if err != nil {
                t.errorf("ConnectDone: %v", err)
            }
            logf("ConnectDone: connected to %s %s = %v", network, addr, err)
        },
        wrote_header_field: function(key: string, value: [string]) {
            logf("WroteHeaderField: %s: %v", key, value)
        },
        wrote_headers: function() {
            logf("WroteHeaders")
        },
        wait100_continue: function() {
            logf("Wait100Continue")
        },
        got100_continue: function() {
            logf("Got100Continue")
        },
        wrote_request: function(e: httptrace::WroteRequestInfo) {
            logf("WroteRequest: %+v", e)
            got_wrote_req_event.send(struct {})
        },
    }
    if mode == HTTP2_MODE {
        trace.tls_handshake_start = function() {
            logf("tls handshake start")
        }
        trace.tls_handshake_done = function(s: tls::ConnectionState, err: Error) {
            logf("tls handshake done. ConnectionState = %v \n err = %v", s, err)
        }
    }
    if no_hooks {
        *trace = httptrace::ClientTrace {}
    }
    req = req.with_context(httptrace::with_client_trace(ctx, trace))
    req.header.set("Expect", "100-continue")
    let (mutable res, _re_43_1) = cst.c.do(req)
    err = _re_43_1
    if err != nil {
        t.fatal(err)
    }
    logf("got roundtrip.response")
    let (slurp, _re_44_1) = io::read_all(res.body)
    err = _re_44_1
    if err != nil {
        t.fatal(err)
    }
    logf("consumed body")
    if slurp as string != RES_BODY or res.status_code != 200 {
        t.fatalf("Got %q, %v; want %q, 200 OK", slurp, res.status, RES_BODY)
    }
    res.body.close()
    if no_hooks {
        return
    }
    mu.lock()
    let mutable got = buf.string()
    mu.unlock()
    let want_once = function(sub: string) {
        if strings::count(got, sub) != 1 {
            t.errorf("expected substring %q exactly once in output.", sub)
        }
    }
    let want_once_or_more = function(sub: string) {
        if strings::count(got, sub) == 0 {
            t.errorf("expected substring %q at least once in output.", sub)
        }
    }
    want_once("Getting conn for dns-is-faked.golang:" + port)
    want_once("DNS start: {host:dns-is-faked.golang}")
    want_once("DNS done: {addrs:[{ip:" + ip + " zone:}] err:<nil> coalesced:false}")
    want_once("got conn: {")
    want_once_or_more("Connecting to tcp " + addr_str)
    want_once_or_more("connected to tcp " + addr_str + " = <nil>")
    want_once("reused:false was_idle:false idle_time:0s")
    want_once("first response byte")
    if mode == HTTP2_MODE {
        want_once("tls handshake start")
        want_once("tls handshake done")
    } else {
        want_once("PutIdleConn = <nil>")
        want_once("WroteHeaderField: User-Agent: [Go-http-client/1.1]")
        want_once(fmt::sprintf("WroteHeaderField: Host: [dns-is-faked.golang:%s]", port))
        want_once(fmt::sprintf("WroteHeaderField: Content-Length: [%d]", body.length()))
        want_once("WroteHeaderField: X-Foo-Multiple-Vals: [bar baz]")
        want_once("WroteHeaderField: Accept-Encoding: [gzip]")
    }
    want_once("WroteHeaders")
    want_once("Wait100Continue")
    want_once("Got100Continue")
    want_once("WroteRequest: {err:<nil>}")
    if strings::contains(got, " to udp ") {
        t.errorf("should not see UDP (DNS) connections")
    }
    if t.failed() {
        t.errorf("Output:\n%s", got)
    }
    (req, _) = new_request("GET", cst.scheme() + "://dns-is-faked.golang:" + port, nil)
    req = req.with_context(httptrace::with_client_trace(ctx, trace))
    (res, err) = cst.c.do(req)
    if err != nil {
        t.fatal(err)
    }
    if res.status_code != 200 {
        t.fatal(res.status)
    }
    res.body.close()
    mu.lock()
    got = buf.string()
    mu.unlock()
    let sub = "Getting conn for dns-is-faked.golang:"
    {
        let gotn = strings::count(got, sub)
        let want = 2
        if gotn != want {
            t.errorf("substring %q appeared %d times; want %d. Log:\n%s", sub, gotn, want, got)
        }
    }
}

export function test_transport_event_trace_tls_verify(t: &testing::T) {
    run(t, test_transport_event_trace_tls_verify_inner, ([TestMode]) { HTTPS1_MODE, HTTP2_MODE })
}

function test_transport_event_trace_tls_verify_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable mu = sync::Mutex {}
    let mutable buf = strings::Builder {}
    let logf = function(format: string, args: [any]...) {
        mu.lock()
        defer mu.unlock()
        fmt::fprintf(&buf, format, args...)
        buf.write_byte('\n')
    }
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        t.error("Unexpected request")
    } as HandlerFunc, function(mutable ts: &httptest::Server) {
        ts.config.error_log = log::new(function(p: [byte]) -> (integer, Error) {
            logf("%s", p)
            return (p.length(), nil)
        } as FuncWriter, "", 0)
    }).ts
    let mutable certpool = x509::new_cert_pool()
    certpool.add_cert(ts.certificate())
    let mutable c = &Client { transport: &Transport { tls_client_config: &tls::Config { server_name: "dns-is-faked.golang", root_c_as: certpool } } }
    let trace = &httptrace::ClientTrace { tls_handshake_start: function() {
        logf("TLSHandshakeStart")
    }, tls_handshake_done: function(s: tls::ConnectionState, err: Error) {
        logf("TLSHandshakeDone: ConnectionState = %v \n err = %v", s, err)
    } }
    let (mutable req, _) = new_request("GET", ts.url, nil)
    req = req.with_context(httptrace::with_client_trace(context::background(), trace))
    let (_, err) = c.do(req)
    if err == nil {
        t.error("Expected request to fail TLS verification")
    }
    mu.lock()
    let got = buf.string()
    mu.unlock()
    let want_once = function(sub: string) {
        if strings::count(got, sub) != 1 {
            t.errorf("expected substring %q exactly once in output.", sub)
        }
    }
    want_once("TLSHandshakeStart")
    want_once("TLSHandshakeDone")
    want_once("err = tls: failed to verify certificate: x509: certificate is valid for example.com")
    if t.failed() {
        t.errorf("Output:\n%s", got)
    }
}

let is_dns_hijacked = sync::once_value(function() -> boolean {
    let (addrs, _) = net::lookup_host("dns-should-not-resolve.golang")
    return addrs.length() != 0
})

function skip_if_dns_hijacked(mutable t: &testing::T) {
    if is_dns_hijacked() {
        t.skip("skipping; test requires non-hijacking DNS server")
    }
}

export function test_transport_event_trace_real_dns(mutable t: &testing::T) {
    skip_if_dns_hijacked(t)
    defer after_test(t)
    let mutable tr = &Transport {}
    defer tr.close_idle_connections()
    let mutable c = &Client { transport: tr }
    let mutable mu = sync::Mutex {}
    let mutable buf = strings::Builder {}
    let logf = function(format: string, args: [any]...) {
        mu.lock()
        defer mu.unlock()
        fmt::fprintf(&buf, format, args...)
        buf.write_byte('\n')
    }
    let (mutable req, _) = new_request("GET", "http://dns-should-not-resolve.golang:80", nil)
    let trace = &httptrace::ClientTrace {
        dns_start: function(e: httptrace::DNSStartInfo) {
            logf("DNSStart: %+v", e)
        },
        dns_done: function(e: httptrace::DNSDoneInfo) {
            logf("DNSDone: %+v", e)
        },
        connect_start: function(network: string, addr: string) {
            logf("ConnectStart: %s %s", network, addr)
        },
        connect_done: function(network: string, addr: string, err: Error) {
            logf("ConnectDone: %s %s %v", network, addr, err)
        },
    }
    req = req.with_context(httptrace::with_client_trace(context::background(), trace))
    let (resp, err) = c.do(req)
    if err == nil {
        resp.body.close()
        t.fatal("expected error during DNS lookup")
    }
    mu.lock()
    let got = buf.string()
    mu.unlock()
    let want_sub = function(sub: string) {
        if not strings::contains(got, sub) {
            t.errorf("expected substring %q in output.", sub)
        }
    }
    want_sub("DNSStart: {host:dns-should-not-resolve.golang}")
    want_sub("DNSDone: {addrs:[] err:")
    if strings::contains(got, "ConnectStart") or strings::contains(got, "ConnectDone") {
        t.errorf("should not see Connect events")
    }
    if t.failed() {
        t.errorf("Output:\n%s", got)
    }
}

// Issue 14353: port can only contain digits.
export function test_transport_rejects_alpha_port(mutable t: &testing::T) {
    let (res, err) = get("http://dummy.tld:123foo/bar")
    if err == nil {
        res.body.close()
        t.fatal("unexpected success")
    }
    let (ue, ok) = try_as<&url::ErrorValue>(err)
    if not ok {
        t.fatalf("got %#v; want *url.Error", err)
    }
    let got = ue.err.error()
    let want = "invalid port \":123foo\" after host"
    if got != want {
        t.errorf("got error %q; want %q", got, want)
    }
}

// Test the httptrace.TLSHandshake{Start,Done} hooks with an https http1
// connections. The http2 test is done in TestTransportEventTrace_h2
export function test_tls_handshake_trace(t: &testing::T) {
    run(t, test_tls_handshake_trace_inner, ([TestMode]) { HTTPS1_MODE, HTTP2_MODE })
}

function test_tls_handshake_trace_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc).ts
    let mutable mu = sync::Mutex {}
    let mutable start: boolean = false
    let mutable done: boolean = false
    let trace = &httptrace::ClientTrace { tls_handshake_start: function() {
        mu.lock()
        defer mu.unlock()
        start = true
    }, tls_handshake_done: function(s: tls::ConnectionState, err: Error) {
        mu.lock()
        defer mu.unlock()
        done = true
        if err != nil {
            t.fatal("Expected error to be nil but was:", err)
        }
    } }
    let mutable c = ts.client()
    let (mutable req, mutable err) = new_request("GET", ts.url, nil)
    if err != nil {
        t.fatal("Unable to construct test request:", err)
    }
    req = req.with_context(httptrace::with_client_trace(req.context(), trace))
    let (r, _re_45_1) = c.do(req)
    err = _re_45_1
    if err != nil {
        t.fatal("Unexpected error making request:", err)
    }
    r.body.close()
    mu.lock()
    defer mu.unlock()
    if not start {
        t.fatal("Expected TLSHandshakeStart to be called, but wasn't")
    }
    if not done {
        t.fatal("Expected TLSHandshakeDone to be called, but wasn't")
    }
}

export function test_transport_max_idle_conns(t: &testing::T) {
    run(t, test_transport_max_idle_conns_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_max_idle_conns_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.max_idle_conns = 4
    let (ip, port, err) = net::split_host_port(ts.listener.addr().string())
    if err != nil {
        t.fatal(err)
    }
    let ctx = context::with_value(context::background(), nettrace::LookupIPAltResolverKey {}, function(ctx: context::Context, _: string, host: string) -> ([net::IPAddr], Error) {
        return ([net::IPAddr { ip: net::parse_ip(ip) }], nil)
    })
    let hit_host = function(n: integer) {
        let (mutable req, _) = new_request("GET", fmt::sprintf("http://host-%d.dns-is-faked.golang:" + port, n), nil)
        req = req.with_context(ctx)
        let (res, err) = c.do(req)
        if err != nil {
            t.fatal(err)
        }
        res.body.close()
    }
    {
        let mutable i = 0
        while i < 4 {
            hit_host(i)
            i += 1
        }
    }
    let mutable want = ["|http|host-0.dns-is-faked.golang:" + port, "|http|host-1.dns-is-faked.golang:" + port, "|http|host-2.dns-is-faked.golang:" + port, "|http|host-3.dns-is-faked.golang:" + port]
    {
        let got = tr.idle_conn_keys_for_testing()
        if not slices::equal(got, want) {
            t.fatalf("idle conn keys mismatch.\n got: %q\nwant: %q\n", got, want)
        }
    }
    hit_host(4)
    want = ["|http|host-1.dns-is-faked.golang:" + port, "|http|host-2.dns-is-faked.golang:" + port, "|http|host-3.dns-is-faked.golang:" + port, "|http|host-4.dns-is-faked.golang:" + port]
    {
        let got = tr.idle_conn_keys_for_testing()
        if not slices::equal(got, want) {
            t.fatalf("idle conn keys mismatch after 5th host.\n got: %q\nwant: %q\n", got, want)
        }
    }
}

export function test_transport_idle_conn_timeout(t: &testing::T) {
    run(t, test_transport_idle_conn_timeout_inner, http3_skipped_mode)
}

function test_transport_idle_conn_timeout_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        t.skip("skipping in short mode")
    }
    let mutable timeout = 1 * time::MILLISECOND
    label timeout_loop:
    loop {
        let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        } as HandlerFunc)
        let mutable tr = cst.tr
        tr.idle_conn_timeout = timeout
        defer tr.close_idle_connections()
        let mutable c = &Client { transport: tr }
        let idle_conns = function() -> [string] {
            return tr.idle_conn_strs_for_testing()
        }
        let mutable conn: string = ""
        let do_req = function(n: integer) -> boolean {
            let (mutable req, _) = new_request("GET", cst.ts.url, nil)
            req = req.with_context(httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { put_idle_conn: function(err: Error) {
                if err != nil {
                    t.errorf("failed to keep idle conn: %v", err)
                }
            } }))
            let (res, err) = c.do(req)
            if err != nil {
                if strings::contains(err.error(), "use of closed network connection") {
                    t.logf("req %v: connection closed prematurely", n)
                    return false
                }
            }
            if err == nil {
                res.body.close()
            }
            let conns = idle_conns()
            if conns.length() != 1 {
                if conns.length() == 0 {
                    t.logf("req %v: no idle conns", n)
                    return false
                }
                t.fatalf("req %v: unexpected number of idle conns: %q", n, conns)
            }
            if conn == "" {
                conn = conns[0]
            }
            if conn != conns[0] {
                t.logf("req %v: cached connection changed; expected the same one throughout the test", n)
                return false
            }
            return true
        }
        {
            let mutable i = 0
            while i < 3 {
                if not do_req(i) {
                    t.logf("idle conn timeout %v appears to be too short; retrying with longer", timeout)
                    timeout *= 2
                    cst.close()
                    continue timeout_loop
                }
                time::sleep(timeout / 2)
                i += 1
            }
        }
        wait_condition(t, timeout / 2, function(d: time::Duration) -> boolean {
            {
                let got = idle_conns()
                if got.length() != 0 {
                    if d >= timeout * 3 / 2 {
                        t.logf("after %v, idle conns = %q", d, got)
                    }
                    return false
                }
            }
            return true
        })
        break
    }
}

// Issue 16208: Go 1.7 crashed after Transport.IdleConnTimeout if an
// HTTP/2 connection was established but its caller no longer
// wanted it. (Assuming the connection cache was enabled, which it is
// by default)
// This test reproduced the crash by setting the IdleConnTimeout low
// (to make the test reasonable) and then making a request which is
// canceled by the DialTLS hook, which then also waits to return the
// real connection until after the RoundTrip saw the error.  Then we
// know the successful tls.Dial from DialTLS will need to go into the
// idle pool. Then we give it a of time to explode.
export function test_idle_conn_h2_crash(t: &testing::T) {
    run(t, test_idle_conn_h2_crash_inner, ([TestMode]) { HTTP2_MODE })
}

function test_idle_conn_h2_crash_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc)
    let (ctx, cancel) = context::with_cancel(context::background())
    defer cancel()
    let saw_do_err = Channel<boolean>::new(1)
    let test_done = Channel<struct {}>::new()
    defer test_done.close()
    cst.tr.idle_conn_timeout = 5 * time::MILLISECOND
    cst.tr.dial_tls = function(network: string, addr: string) -> (net::Conn, Error) {
        let (mutable c, err) = tls::dial(network, addr, &tls::Config { insecure_skip_verify: true, next_protos: ["h2"] })
        if err != nil {
            t.error(err)
            return (nil, err)
        }
        {
            let cs = c.connection_state()
            if cs.negotiated_protocol != "h2" {
                t.errorf("protocol = %q; want %q", cs.negotiated_protocol, "h2")
                c.close()
                return (nil, errors::new("bogus"))
            }
        }
        cancel()
        wait race {
            saw_do_err.receive() => {
            }
            test_done.receive() => {
            }
        }
        return (c, nil)
    }
    let (mutable req, _) = new_request("GET", cst.ts.url, nil)
    req = req.with_context(ctx)
    let (res, err) = cst.c.do(req)
    if err == nil {
        res.body.close()
        t.fatal("unexpected success")
    }
    saw_do_err.send(true)
    time::sleep(cst.tr.idle_conn_timeout * 10)
}

struct FuncConn {
    export conn: net::Conn,
    read_field: ([byte]) -> (integer, Error),
    write_field: ([byte]) -> (integer, Error),
}

export function (self_recv: FuncConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: FuncConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: FuncConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: FuncConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: FuncConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (c: FuncConn).read(p: [byte]) -> (integer, Error) {
    return c.read_field(p)
}

export function (c: FuncConn).write(p: [byte]) -> (integer, Error) {
    return c.write_field(p)
}

export function (c: FuncConn).close() -> Error {
    return nil
}

// Issue 16465: Transport.RoundTrip should return the raw net.Conn.Read error from Peek
// back to the caller.
export function test_transport_returns_peek_error(mutable t: &testing::T) {
    let err_value = errors::new("specific error value")
    let wrote = Channel<struct {}>::new()
    let wrote_once = sync::once_func(function() {
        wrote.close()
    })
    let mutable tr = &Transport { dial: function(network: string, addr: string) -> (net::Conn, Error) {
        let c = FuncConn { read_field: function(_: [byte]) -> (integer, Error) {
            wrote.receive()
            return (0, err_value)
        }, write_field: function(p: [byte]) -> (integer, Error) {
            wrote_once()
            return (p.length(), nil)
        } }
        return (c, nil)
    } }
    let (_, err) = tr.round_trip(httptest::new_request("GET", "http://fake.tld/", nil))
    if err != err_value {
        t.errorf("error = %#v; want %v", err, err_value)
    }
}

// Issue 13835: international domain names should work
export function test_transport_idna(t: &testing::T) {
    run(t, test_transport_idna_inner, http3_skipped_mode)
}

function test_transport_idna_inner(mutable t: &testing::T, mode: TestMode) {
    const UNI_DOMAIN = "гофер.го"
    const PUNY_DOMAIN = "xn--c1ae0ajs.xn--c1aw"
    let mutable port: string = ""
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let want = PUNY_DOMAIN + ":" + port
        if r.host != want {
            t.errorf("Host header = %q; want %q", r.host, want)
        }
        if mode == HTTP2_MODE {
            if r.tls == nil {
                t.errorf("r.TLS == nil")
            } else if r.tls.server_name != PUNY_DOMAIN {
                t.errorf("TLS.ServerName = %q; want %q", r.tls.server_name, PUNY_DOMAIN)
            }
        }
        w.header().set("Hit-Handler", "1")
    } as HandlerFunc, function(mutable tr: &Transport) {
        if tr.tls_client_config != nil {
            tr.tls_client_config.insecure_skip_verify = true
        }
    })
    let (ip, _re_46_1, mutable err) = net::split_host_port(cst.ts.listener.addr().string())
    port = _re_46_1
    if err != nil {
        t.fatal(err)
    }
    let ctx = context::with_value(context::background(), nettrace::LookupIPAltResolverKey {}, function(ctx: context::Context, network: string, host: string) -> ([net::IPAddr], Error) {
        if host != PUNY_DOMAIN {
            t.errorf("got DNS host lookup for %q/%q; want %q", network, host, PUNY_DOMAIN)
            return (nil, nil)
        }
        return ([net::IPAddr { ip: net::parse_ip(ip) }], nil)
    })
    let (mutable req, _) = new_request("GET", cst.scheme() + "://" + UNI_DOMAIN + ":" + port, nil)
    let trace = &httptrace::ClientTrace { get_conn: function(host_port: string) {
        let want = net::join_host_port(PUNY_DOMAIN, port)
        if host_port != want {
            t.errorf("getting conn for %q; want %q", host_port, want)
        }
    }, dns_start: function(e: httptrace::DNSStartInfo) {
        if e.host != PUNY_DOMAIN {
            t.errorf("DNSStart Host = %q; want %q", e.host, PUNY_DOMAIN)
        }
    } }
    req = req.with_context(httptrace::with_client_trace(ctx, trace))
    let (res, _re_47_1) = cst.tr.round_trip(req)
    err = _re_47_1
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    if res.header.get("Hit-Handler") != "1" {
        let (out, err) = httputil::dump_response(res, true)
        if err != nil {
            t.fatal(err)
        }
        t.errorf("Response body wasn't from Handler. Got:\n%s\n", out)
    }
}

// Issue 13290: send User-Agent in proxy CONNECT
export function test_transport_proxy_connect_header(t: &testing::T) {
    run(t, test_transport_proxy_connect_header_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_proxy_connect_header_inner(mutable t: &testing::T, mode: TestMode) {
    let reqc = Channel<&Request>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method != "CONNECT" {
            t.errorf("method = %q; want CONNECT", r.method)
        }
        reqc.send(r)
        let (c, _, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.errorf("Hijack: %v", err)
            return
        }
        c.close()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).proxy = function(r: &Request) -> (&url::URL, Error) {
        return url::parse(ts.url)
    }
    (assert_as<&Transport>(c.transport)).proxy_connect_header = { "User-Agent": ["foo"], "Other": ["bar"] }
    let (res, err) = c.get("https://dummy.tld/")
    if err == nil {
        res.body.close()
        t.errorf("unexpected success")
    }
    let r = reqc.receive()
    {
        let got = r.header.get("User-Agent")
        let want = "foo"
        if got != want {
            t.errorf("CONNECT request User-Agent = %q; want %q", got, want)
        }
    }
    {
        let got = r.header.get("Other")
        let want = "bar"
        if got != want {
            t.errorf("CONNECT request Other = %q; want %q", got, want)
        }
    }
}

export function test_transport_proxy_get_connect_header(t: &testing::T) {
    run(t, test_transport_proxy_get_connect_header_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_proxy_get_connect_header_inner(mutable t: &testing::T, mode: TestMode) {
    let reqc = Channel<&Request>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method != "CONNECT" {
            t.errorf("method = %q; want CONNECT", r.method)
        }
        reqc.send(r)
        let (c, _, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.errorf("Hijack: %v", err)
            return
        }
        c.close()
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).proxy = function(r: &Request) -> (&url::URL, Error) {
        return url::parse(ts.url)
    }
    (assert_as<&Transport>(c.transport)).proxy_connect_header = { "User-Agent": ["foo"], "Other": ["bar"] }
    (assert_as<&Transport>(c.transport)).get_proxy_connect_header = function(ctx: context::Context, proxy_url: &url::URL, target: string) -> (Header, Error) {
        return ({ "User-Agent": ["foo2"], "Other": ["bar2"] }, nil)
    }
    let (res, err) = c.get("https://dummy.tld/")
    if err == nil {
        res.body.close()
        t.errorf("unexpected success")
    }
    let r = reqc.receive()
    {
        let got = r.header.get("User-Agent")
        let want = "foo2"
        if got != want {
            t.errorf("CONNECT request User-Agent = %q; want %q", got, want)
        }
    }
    {
        let got = r.header.get("Other")
        let want = "bar2"
        if got != want {
            t.errorf("CONNECT request Other = %q; want %q", got, want)
        }
    }
}

let err_fake_round_trip = errors::new("fake roundtrip")

newtype FuncRoundTripper = () -> unit

export function (fn: FuncRoundTripper).round_trip(_: &Request) -> (&Response, Error) {
    fn()
    return (nil, err_fake_round_trip)
}

function want_body(res: &Response, mutable err: Error, want: string) -> Error {
    if err != nil {
        return err
    }
    let (slurp, _re_48_1) = io::read_all(res.body)
    err = _re_48_1
    if err != nil {
        return fmt::errorf("error reading body: %v", err)
    }
    if slurp as string != want {
        return fmt::errorf("body = %q; want %q", slurp, want)
    }
    {
        let err = res.body.close()
        if err != nil {
            return fmt::errorf("body Close = %v", err)
        }
    }
    return nil
}

function new_local_listener(mutable t: &testing::T) -> net::Listener {
    let (mutable ln, mutable err) = net::listen("tcp", "127.0.0.1:0")
    if err != nil {
        (ln, err) = net::listen("tcp6", "[::1]:0")
    }
    if err != nil {
        t.fatal(err)
    }
    return ln
}

struct CountCloseReader {
    n: &integer,
    export reader: io::Reader,
}

export function (self_recv: CountCloseReader).read(p: [byte]) -> (integer, Error) {
    return self_recv.reader.read(p)
}

export function (mutable cr: CountCloseReader).close() -> Error {
    *cr.n += 1
    return nil
}

// rgz is a gzip quine that uncompresses to itself.
let rgz: [byte] = [
    0x1f, 0x8b, 0x08, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x72, 0x65, 0x63, 0x75, 0x72,
    0x73, 0x69, 0x76, 0x65, 0x00, 0x92, 0xef, 0xe6, 0xe0, 0x60, 0x00, 0x83, 0xa2, 0xd4, 0xe4,
    0xd2, 0xa2, 0xe2, 0xcc, 0xb2, 0x54, 0x06, 0x00, 0x00, 0x17, 0x00, 0xe8, 0xff, 0x92, 0xef,
    0xe6, 0xe0, 0x60, 0x00, 0x83, 0xa2, 0xd4, 0xe4, 0xd2, 0xa2, 0xe2, 0xcc, 0xb2, 0x54, 0x06,
    0x00, 0x00, 0x17, 0x00, 0xe8, 0xff, 0x42, 0x12, 0x46, 0x16, 0x06, 0x00, 0x05, 0x00, 0xfa,
    0xff, 0x42, 0x12, 0x46, 0x16, 0x06, 0x00, 0x05, 0x00, 0xfa, 0xff, 0x00, 0x05, 0x00, 0xfa,
    0xff, 0x00, 0x14, 0x00, 0xeb, 0xff, 0x42, 0x12, 0x46, 0x16, 0x06, 0x00, 0x05, 0x00, 0xfa,
    0xff, 0x00, 0x05, 0x00, 0xfa, 0xff, 0x00, 0x14, 0x00, 0xeb, 0xff, 0x42, 0x88, 0x21, 0xc4,
    0x00, 0x00, 0x14, 0x00, 0xeb, 0xff, 0x42, 0x88, 0x21, 0xc4, 0x00, 0x00, 0x14, 0x00, 0xeb,
    0xff, 0x42, 0x88, 0x21, 0xc4, 0x00, 0x00, 0x14, 0x00, 0xeb, 0xff, 0x42, 0x88, 0x21, 0xc4,
    0x00, 0x00, 0x14, 0x00, 0xeb, 0xff, 0x42, 0x88, 0x21, 0xc4, 0x00, 0x00, 0x00, 0x00, 0xff,
    0xff, 0x00, 0x00, 0x00, 0xff, 0xff, 0x00, 0x17, 0x00, 0xe8, 0xff, 0x42, 0x88, 0x21, 0xc4,
    0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0x00, 0x00, 0x00, 0xff, 0xff, 0x00, 0x17, 0x00, 0xe8,
    0xff, 0x42, 0x12, 0x46, 0x16, 0x06, 0x00, 0x00, 0x00, 0xff, 0xff, 0x01, 0x08, 0x00, 0xf7,
    0xff, 0x3d, 0xb1, 0x20, 0x85, 0xfa, 0x00, 0x00, 0x00, 0x42, 0x12, 0x46, 0x16, 0x06, 0x00,
    0x00, 0x00, 0xff, 0xff, 0x01, 0x08, 0x00, 0xf7, 0xff, 0x3d, 0xb1, 0x20, 0x85, 0xfa, 0x00,
    0x00, 0x00, 0x3d, 0xb1, 0x20, 0x85, 0xfa, 0x00, 0x00, 0x00
]

// Ensure that a missing status doesn't make the server panic
// See Issue https://golang.org/issues/21701
export function test_missing_status_no_panic(mutable t: &testing::T) {
    t.parallel()
    const WANT = "unknown status code"
    let ln = new_local_listener(t)
    let addr = ln.addr().string()
    let done = Channel<boolean>::new()
    let full_addr_url = fmt::sprintf("http://%s", addr)
    let raw = "HTTP/1.1 400\r\n" + "Date: Wed, 30 Aug 2017 19:09:27 GMT\r\n" + "Content-Type: text/html; charset=utf-8\r\n" + "Content-Length: 10\r\n" + "Last-Modified: Wed, 30 Aug 2017 19:02:02 GMT\r\n" + "Vary: Accept-Encoding\r\n\r\n" + "Aloha Olaa"
    concurrently { function() {
        defer done.close()
        let (conn, _) = ln.accept()
        if conn != nil {
            io::write_string(conn, raw)
            io::read_all(conn)
            conn.close()
        }
    }() }
    let (proxy_url_1, mutable err) = url::parse(full_addr_url)
    if err != nil {
        t.fatalf("proxyURL: %v", err)
    }
    let tr = &Transport { proxy: proxy_url(proxy_url_1) }
    let (req, _) = new_request("GET", "https://golang.org/", nil)
    let (res, _re_49_1, panicked) = do_fetch_check_panic(tr, req)
    err = _re_49_1
    if panicked {
        t.error("panicked, expecting an error")
    }
    if res != nil and res.body != nil {
        io::copy(io::discard, res.body)
        res.body.close()
    }
    if err == nil or not strings::contains(err.error(), WANT) {
        t.errorf("got=%v want=%q", err, WANT)
    }
    ln.close()
    done.receive()
}

function do_fetch_check_panic(mutable tr: &Transport, req: &Request) -> (mutable res: &Response, mutable err: Error, mutable panicked: boolean) {
    defer function() {
        {
            let r = recover()
            if r != nil {
                panicked = true
            }
        }
    }()
    (res, err) = tr.round_trip(req)
    return
}

// Issue 22330: do not allow the response body to be read when the status code
// forbids a response body.
export function test_no_body_on_chunked304_response(t: &testing::T) {
    run(t, test_no_body_on_chunked304_response_inner, ([TestMode]) { HTTP1_MODE })
}

function test_no_body_on_chunked304_response_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, mutable buf, _) = (assert_as<Hijacker>(w)).hijack()
        buf.writer.write("HTTP/1.1 304 NOT MODIFIED\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" as [byte])
        buf.writer.flush()
        conn.close()
    } as HandlerFunc)
    cst.tr.disable_keep_alives = true
    let (res, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    if res.body != no_body {
        t.errorf("Unexpected body on 304 response")
    }
}

newtype FuncWriter = ([byte]) -> (integer, Error)

export function (f: FuncWriter).write(p: [byte]) -> (integer, Error) {
    return f(p)
}

struct DoneContext {
    export context: context::Context,
    err_field: Error,
}

export function (self_recv: DoneContext).deadline() -> (time::Time, boolean) {
    return self_recv.context.deadline()
}

export function (self_recv: DoneContext).value(key: any) -> any {
    return self_recv.context.value(key)
}

export function (DoneContext).done() -> Channel<struct {}> {
    let c = Channel<struct {}>::new()
    c.close()
    return c
}

export function (d: DoneContext).err() -> Error {
    return d.err_field
}

// Issue 25852: Transport should check whether Context is done early.
export function test_transport_check_context_done_early(mutable t: &testing::T) {
    let mutable tr = &Transport {}
    let (mutable req, _) = new_request("GET", "http://fake.example/", nil)
    let want_err = errors::new("some error")
    req = req.with_context(DoneContext { context: context::background(), err_field: want_err })
    let (_, err) = tr.round_trip(req)
    if err != want_err {
        t.errorf("error = %v; want %v", err, want_err)
    }
}

// Issue 23399: verify that if a client request times out, the Transport's
// conn is closed so that it's not reused.
// This is the test variant that times out before the server replies with
// any response headers.
export function test_client_timeout_kills_conn_before_headers(t: &testing::T) {
    run(t, test_client_timeout_kills_conn_before_headers_inner, ([TestMode]) { HTTP1_MODE })
}

function test_client_timeout_kills_conn_before_headers_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable timeout = 1 * time::MILLISECOND
    loop {
        let in_handler = Channel<boolean>::new()
        let cancel_handler = Channel<struct {}>::new()
        let handler_done = Channel<boolean>::new()
        let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, mutable r: &Request) {
            r.context().done().receive()
            wait race {
                cancel_handler.receive() => {
                    return
                }
                in_handler.send(true) => {
                }
            }
            defer function() {
                handler_done.send(true)
            }()
            let (conn, _, mutable err) = (assert_as<Hijacker>(w)).hijack()
            if err != nil {
                t.error(err)
                return
            }
            let (n, _re_50_1) = conn.read([0])
            err = _re_50_1
            if n != 0 or err != io::eof {
                t.errorf("unexpected Read result: %v, %v", n, err)
            }
            conn.close()
        } as HandlerFunc)
        cst.c.timeout = timeout
        let (_, err) = cst.c.get(cst.ts.url)
        if err == nil {
            cancel_handler.close()
            t.fatal("unexpected Get success")
        }
        let mutable too_slow = time::new_timer(timeout * 10)
        wait race {
            too_slow.c.receive() => {
                t.logf("no handler seen in %v; retrying with longer timeout", timeout)
                cancel_handler.close()
                cst.close()
                timeout *= 2
                continue
            }
            in_handler.receive() => {
                too_slow.stop()
                handler_done.receive()
            }
        }
        break
    }
}

// Issue 23399: verify that if a client request times out, the Transport's
// conn is closed so that it's not reused.
// This is the test variant that has the server send response headers
// first, and time out during the write of the response body.
export function test_client_timeout_kills_conn_after_headers(t: &testing::T) {
    run(t, test_client_timeout_kills_conn_after_headers_inner, ([TestMode]) { HTTP1_MODE })
}

function test_client_timeout_kills_conn_after_headers_inner(mutable t: &testing::T, mode: TestMode) {
    let in_handler = Channel<boolean>::new()
    let cancel_handler = Channel<struct {}>::new()
    let handler_done = Channel<boolean>::new()
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Length", "100")
        (assert_as<Flusher>(w)).flush()
        wait race {
            cancel_handler.receive() => {
                return
            }
            in_handler.send(true) => {
            }
        }
        defer function() {
            handler_done.send(true)
        }()
        let (conn, _, mutable err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.error(err)
            return
        }
        conn.write("foo" as [byte])
        let (n, _re_51_1) = conn.read([0])
        err = _re_51_1
        if n != 0 or err == nil {
            t.errorf("unexpected Read result: %v, %v", n, err)
        }
        conn.close()
    } as HandlerFunc)
    cst.c.timeout = 24 * time::HOUR
    let (mutable req, _) = new_request("GET", cst.ts.url, nil)
    let cancel_req = Channel<struct {}>::new()
    req.cancel = cancel_req
    let (res, mutable err) = cst.c.do(req)
    if err != nil {
        cancel_handler.close()
        t.fatalf("Get error: %v", err)
    }
    cancel_req.close()
    let (got, _re_52_1) = io::read_all(res.body)
    err = _re_52_1
    if err == nil {
        t.errorf("unexpected success; read %q, nil", got)
    }
    in_handler.receive()
    handler_done.receive()
}

export function test_transport_response_body_writable_on_protocol_switch(t: &testing::T) {
    run(t, test_transport_response_body_writable_on_protocol_switch_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_response_body_writable_on_protocol_switch_inner(mutable t: &testing::T, mode: TestMode) {
    let done = Channel<struct {}>::new()
    defer done.close()
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, _, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.error(err)
            return
        }
        defer conn.close()
        io::write_string(conn, "HTTP/1.1 101 Switching Protocols Hi\r\nConnection: upgRADe\r\nUpgrade: foo\r\n\r\nSome buffered data\n")
        let mutable bs = bufio::new_scanner(conn)
        bs.scan()
        fmt::fprintf(conn, "%s\n", strings::to_upper(bs.text()))
        done.receive()
    } as HandlerFunc)
    let (req, _) = new_request("GET", cst.ts.url, nil)
    req.header.set("Upgrade", "foo")
    req.header.set("Connection", "upgrade")
    let (res, err) = cst.c.do(req)
    if err != nil {
        t.fatal(err)
    }
    if res.status_code != 101 {
        t.fatalf("expected 101 switching protocols; got %v, %v", res.status, res.header)
    }
    let (rwc, ok) = try_as<io::ReadWriteCloser>(res.body)
    if not ok {
        t.fatalf("expected a ReadWriteCloser; got a %T", res.body)
    }
    defer rwc.close()
    let mutable bs = bufio::new_scanner(rwc)
    if not bs.scan() {
        t.fatalf("expected readable input")
    }
    {
        let got = bs.text()
        let want = "Some buffered data"
        if got != want {
            t.errorf("read %q; want %q", got, want)
        }
    }
    io::write_string(rwc, "echo\n")
    if not bs.scan() {
        t.fatalf("expected another line")
    }
    {
        let got = bs.text()
        let want = "ECHO"
        if got != want {
            t.errorf("read %q; want %q", got, want)
        }
    }
}

export function test_transport_connect_bidi(t: &testing::T) {
    run(t, test_transport_connect_bidi_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_connect_bidi_inner(mutable t: &testing::T, mode: TestMode) {
    const TARGET = "backend:443"
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        if r.method != "CONNECT" {
            t.errorf("unexpected method %q", r.method)
            w.write_header(500)
            return
        }
        if r.request_uri != TARGET {
            t.errorf("unexpected CONNECT target %q", r.request_uri)
            w.write_header(500)
            return
        }
        let (nc, mutable brw, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.error(err)
            return
        }
        defer nc.close()
        nc.write("HTTP/1.1 200 OK\r\n\r\n" as [byte])
        loop {
            let (line, err) = brw.reader.read_string('\n')
            if err != nil {
                if err != io::eof {
                    t.error(err)
                }
                return
            }
            io::write_string(brw, strings::to_upper(line))
            brw.writer.flush()
        }
    } as HandlerFunc)
    let (pr, mutable pw) = io::pipe()
    defer pw.close()
    let (mutable req, mutable err) = new_request("CONNECT", cst.ts.url, pr)
    if err != nil {
        t.fatal(err)
    }
    req.url.opaque = TARGET
    let (res, _re_53_1) = cst.c.do(req)
    err = _re_53_1
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    if res.status_code != 200 {
        t.fatalf("status code = %d; want 200", res.status_code)
    }
    let mutable br = bufio::new_reader(res.body)
    for str in (([string]) { "foo", "bar", "baz" }) {
        fmt::fprintf(pw, "%s\n", str)
        let (mutable got, err) = br.read_string('\n')
        if err != nil {
            t.fatal(err)
        }
        got = strings::trim_space(got)
        let want = strings::to_upper(str)
        if got != want {
            t.fatalf("got %q; want %q", got, want)
        }
    }
}

export function test_transport_connect_rejected(t: &testing::T) {
    run_synctest(t, test_transport_connect_rejected_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_connect_rejected_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable tt = new_http1_transport_test(t)
    let sent_req = &Request {
        method: "CONNECT",
        url: &url::URL { scheme: "http", opaque: "backend.example.tld:80", host: "proxy.example.tld" },
        host: "proxy.example.tld",
        header: Header::new(),
    }
    let mutable rt = tt.round_trip(sent_req)
    let mutable dial = tt.want_dial("tcp", "proxy.example.tld:80")
    let mutable conn = dial.connect()
    let recv_req = conn.read_request()
    {
        let got = recv_req.url.path
        let want = sent_req.url.path
        if got != want {
            t.fatalf("read request path %q, want %q", got, want)
        }
    }
    conn.write_message("HTTP/1.1 405 We Have No Connections Today", "Content-Length: 0", "")
    rt.want_status(405)
    conn.want_closed()
}

export function test_transport_request_replayable(mutable t: &testing::T) {
    let some_body = io::nop_closer(strings::new_reader(""))
    let tests: [struct { name: string, req: &Request, want: boolean }] = [
        struct { name: string, req: &http::Request, want: boolean } { name: "GET", req: &Request { method: "GET" }, want: true },
        struct { name: string, req: &http::Request, want: boolean } { name: "GET_http.NoBody", req: &Request { method: "GET", body: no_body }, want: true },
        struct { name: string, req: &http::Request, want: boolean } { name: "GET_body", req: &Request { method: "GET", body: some_body }, want: false },
        struct { name: string, req: &http::Request, want: boolean } { name: "POST", req: &Request { method: "POST" }, want: false },
        struct { name: string, req: &http::Request, want: boolean } { name: "POST_idempotency-key", req: &Request { method: "POST", header: { "Idempotency-Key": ["x"] } }, want: true },
        struct { name: string, req: &http::Request, want: boolean } { name: "POST_x-idempotency-key", req: &Request { method: "POST", header: { "X-Idempotency-Key": ["x"] } }, want: true },
        struct { name: string, req: &http::Request, want: boolean } { name: "POST_body", req: &Request { method: "POST", header: { "Idempotency-Key": ["x"] }, body: some_body }, want: false }
    ]
    for tt in tests {
        t.run(tt.name, function(mutable t: &testing::T) {
            let got = tt.req.export_is_replayable()
            if got != tt.want {
                t.errorf("replyable = %v; want %v", got, tt.want)
            }
        })
    }
}

// TestMockTCPConn is a mock TCP connection used to test that
// ReadFrom is called when sending the request body.
struct TestMockTCPConn {
    export tcp_conn: &net::TCPConn,
    export read_from_called: boolean,
}

export function (self_recv: TestMockTCPConn).close() -> Error {
    return self_recv.tcp_conn.close()
}

export function (self_recv: TestMockTCPConn).close_read() -> Error {
    return self_recv.tcp_conn.close_read()
}

export function (self_recv: TestMockTCPConn).close_write() -> Error {
    return self_recv.tcp_conn.close_write()
}

export function (self_recv: TestMockTCPConn).file() -> (&os::File, Error) {
    return self_recv.tcp_conn.file()
}

export function (self_recv: TestMockTCPConn).local_addr() -> net::Addr {
    return self_recv.tcp_conn.local_addr()
}

export function (self_recv: TestMockTCPConn).multipath_tcp() -> (boolean, Error) {
    return self_recv.tcp_conn.multipath_tcp()
}

export function (self_recv: TestMockTCPConn).read(b: [byte]) -> (integer, Error) {
    return self_recv.tcp_conn.read(b)
}

export function (self_recv: TestMockTCPConn).remote_addr() -> net::Addr {
    return self_recv.tcp_conn.remote_addr()
}

export function (self_recv: TestMockTCPConn).set_deadline(t: time::Time) -> Error {
    return self_recv.tcp_conn.set_deadline(t)
}

export function (self_recv: TestMockTCPConn).set_keep_alive(keepalive: boolean) -> Error {
    return self_recv.tcp_conn.set_keep_alive(keepalive)
}

export function (self_recv: TestMockTCPConn).set_keep_alive_config(config: net::KeepAliveConfig) -> Error {
    return self_recv.tcp_conn.set_keep_alive_config(config)
}

export function (self_recv: TestMockTCPConn).set_keep_alive_period(d: time::Duration) -> Error {
    return self_recv.tcp_conn.set_keep_alive_period(d)
}

export function (self_recv: TestMockTCPConn).set_linger(sec: integer) -> Error {
    return self_recv.tcp_conn.set_linger(sec)
}

export function (self_recv: TestMockTCPConn).set_no_delay(no_delay: boolean) -> Error {
    return self_recv.tcp_conn.set_no_delay(no_delay)
}

export function (self_recv: TestMockTCPConn).set_read_buffer(bytes: integer) -> Error {
    return self_recv.tcp_conn.set_read_buffer(bytes)
}

export function (self_recv: TestMockTCPConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.tcp_conn.set_read_deadline(t)
}

export function (self_recv: TestMockTCPConn).set_write_buffer(bytes: integer) -> Error {
    return self_recv.tcp_conn.set_write_buffer(bytes)
}

export function (self_recv: TestMockTCPConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.tcp_conn.set_write_deadline(t)
}

export function (self_recv: TestMockTCPConn).syscall_conn() -> (syscall::RawConn, Error) {
    return self_recv.tcp_conn.syscall_conn()
}

export function (self_recv: TestMockTCPConn).write(b: [byte]) -> (integer, Error) {
    return self_recv.tcp_conn.write(b)
}

export function (self_recv: TestMockTCPConn).write_to(w: io::Writer) -> (int64, Error) {
    return self_recv.tcp_conn.write_to(w)
}

export function (mutable c: &TestMockTCPConn).read_from(r: io::Reader) -> (int64, Error) {
    c.read_from_called = true
    return c.tcp_conn.read_from(r)
}

export function test_transport_request_write_round_trip(t: &testing::T) {
    run(t, test_transport_request_write_round_trip_inner)
}

function test_transport_request_write_round_trip_inner(mutable t: &testing::T, mode: TestMode) {
    let n_bytes = (1 << 10) as int64
    let new_file_func = function() -> (io::Reader, () -> unit, Error) {
        let mutable done: () -> unit = nil
        let mutable err: Error = nil
        let (mutable f, _re_54_1) = os::create_temp("", "net-http-newfilefunc")
        err = _re_54_1
        if err != nil {
            return (nil, nil, err)
        }
        {
            let (_, err) = io::copy_n(f, rand::reader, n_bytes)
            if err != nil {
                return (nil, nil, fmt::errorf("failed to write data to file: %v", err))
            }
        }
        {
            let (_, err) = f.seek(0, 0)
            if err != nil {
                return (nil, nil, fmt::errorf("failed to seek to front: %v", err))
            }
        }
        done = function() {
            f.close()
            os::remove(f.name())
        }
        return (f, done, nil)
    }
    let new_buffer_func = function() -> (io::Reader, () -> unit, Error) {
        return (bytes::new_buffer(([byte])::with_length(n_bytes)), function() {
        }, nil)
    }
    let cases: [struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean }] = [struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } {
        name: "file, length",
        reader_func: new_file_func,
        content_length: n_bytes,
        expected_read_from: true,
    }, struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } { name: "file, no length", reader_func: new_file_func }, struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } { name: "file, negative length", reader_func: new_file_func, content_length: -1 }, struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } { name: "buffer", content_length: n_bytes, reader_func: new_buffer_func }, struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } { name: "buffer, no length", reader_func: new_buffer_func }, struct { name: string, reader_func: () -> (io::Reader, () -> unit, Error), content_length: int64, expected_read_from: boolean } { name: "buffer, length -1", content_length: -1, reader_func: new_buffer_func }]
    for tc in cases {
        t.run(tc.name, function(mutable t: &testing::T) {
            let (r, cleanup, mutable err) = tc.reader_func()
            if err != nil {
                t.fatal(err)
            }
            defer cleanup()
            let mutable t_conn = &TestMockTCPConn {}
            let tr_func = function(mutable tr: &Transport) {
                tr.dial_context = function(ctx: context::Context, network: string, addr: string) -> (net::Conn, Error) {
                    let mutable d = net::Dialer {}
                    let (conn, err) = d.dial_context(ctx, network, addr)
                    if err != nil {
                        return (nil, err)
                    }
                    let (tcp_conn, ok) = try_as<&net::TCPConn>(conn)
                    if not ok {
                        return (nil, fmt::errorf("%s/%s does not provide a *net.TCPConn", network, addr))
                    }
                    t_conn.tcp_conn = tcp_conn
                    return (t_conn, nil)
                }
            }
            let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
                io::copy(io::discard, r.body)
                r.body.close()
                w.write_header(200)
            } as HandlerFunc, tr_func)
            let (mutable req, _re_55_1) = new_request("PUT", cst.ts.url, r)
            err = _re_55_1
            if err != nil {
                t.fatal(err)
            }
            req.content_length = tc.content_length
            req.header.set("Content-Type", "application/octet-stream")
            let (resp, _re_56_1) = cst.c.do(req)
            err = _re_56_1
            if err != nil {
                t.fatal(err)
            }
            defer resp.body.close()
            if resp.status_code != 200 {
                t.fatalf("status code = %d; want 200", resp.status_code)
            }
            let mutable expected_read_from = tc.expected_read_from
            if mode != HTTP1_MODE {
                expected_read_from = false
            }
            if not t_conn.read_from_called and expected_read_from {
                t.fatalf("did not call ReadFrom")
            }
            if t_conn.read_from_called and not expected_read_from {
                t.fatalf("ReadFrom was unexpectedly invoked")
            }
        })
    }
}

export function test_transport_clone(mutable t: &testing::T) {
    let mutable tr = &Transport {
        proxy: function(_: &Request) -> (&url::URL, Error) {
            panic("")
        },
        on_proxy_connect_response: function(ctx: context::Context, proxy_url: &url::URL, connect_req: &Request, connect_res: &Response) -> Error {
            return nil
        },
        dial_context: function(ctx: context::Context, network: string, addr: string) -> (net::Conn, Error) {
            panic("")
        },
        dial: function(network: string, addr: string) -> (net::Conn, Error) {
            panic("")
        },
        dial_tls: function(network: string, addr: string) -> (net::Conn, Error) {
            panic("")
        },
        dial_tls_context: function(ctx: context::Context, network: string, addr: string) -> (net::Conn, Error) {
            panic("")
        },
        tls_client_config: &tls::Config {},
        tls_handshake_timeout: time::SECOND,
        disable_keep_alives: true,
        disable_compression: true,
        max_idle_conns: 1,
        max_idle_conns_per_host: 1,
        max_conns_per_host: 1,
        idle_conn_timeout: time::SECOND,
        response_header_timeout: time::SECOND,
        expect_continue_timeout: time::SECOND,
        proxy_connect_header: Header::new(),
        get_proxy_connect_header: function(_: context::Context, _: &url::URL, _: string) -> (Header, Error) {
            return (nil, nil)
        },
        max_response_header_bytes: 1,
        force_attempt_http2: true,
        http2: &HTTP2Config { max_concurrent_streams: 1 },
        protocols: &Protocols {},
        tls_next_proto: { "foo": function(authority: string, c: &tls::Conn) -> RoundTripper {
            panic("")
        } },
        read_buffer_size: 1,
        write_buffer_size: 1,
    }
    tr.protocols.set_http1(true)
    tr.protocols.set_http2(true)
    let mutable tr2 = tr.clone()
    let rv = reflect::value_of(tr2).elem()
    let rt = rv.type()
    {
        let mutable i = 0
        while i < rt.num_field() {
            let sf = rt.field(i)
            if not token::is_exported(sf.name) {
                i += 1
                continue
            }
            if rv.field(i).is_zero() {
                t.errorf("cloned field t2.%s is zero", sf.name)
            }
            i += 1
        }
    }
    {
        let (_, ok) = tr2.tls_next_proto["foo"]
        if not ok {
            t.errorf("cloned Transport lacked TLSNextProto 'foo' key")
        }
    }
    tr = &Transport {}
    tr2 = tr.clone()
    if tr2.tls_next_proto != nil {
        t.errorf("Transport.TLSNextProto unexpected non-nil")
    }
}

export function test_is408(mutable t: &testing::T) {
    let tests: [struct { in: string, want: boolean }] = [
        struct { in: string, want: boolean } { in: "HTTP/1.0 408", want: true },
        struct { in: string, want: boolean } { in: "HTTP/1.1 408", want: true },
        struct { in: string, want: boolean } { in: "HTTP/1.8 408", want: true },
        struct { in: string, want: boolean } { in: "HTTP/2.0 408", want: false },
        struct { in: string, want: boolean } { in: "HTTP/1.1 408 ", want: true },
        struct { in: string, want: boolean } { in: "HTTP/1.1 40", want: false },
        struct { in: string, want: boolean } { in: "http/1.0 408", want: false },
        struct { in: string, want: boolean } { in: "HTTP/1-1 408", want: false }
    ]
    for tt in tests {
        {
            let got = export_is408_message(tt.in as [byte])
            if got != tt.want {
                t.errorf("is408Message(%q) = %v; want %v", tt.in, got, tt.want)
            }
        }
    }
}

export function test_transport_ignores408(t: &testing::T) {
    run(t, test_transport_ignores408_inner, ([TestMode]) { HTTP1_MODE }, test_not_parallel)
}

function test_transport_ignores408_inner(mutable t: &testing::T, mode: TestMode) {
    defer log::set_output(log::writer())
    let mutable logout = strings::Builder {}
    log::set_output(&logout)
    const TARGET = "backend:443"
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (nc, _, err) = (assert_as<Hijacker>(w)).hijack()
        if err != nil {
            t.error(err)
            return
        }
        defer nc.close()
        nc.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok" as [byte])
        nc.write("HTTP/1.1 408 bye\r\n" as [byte])
    } as HandlerFunc)
    let (req, mutable err) = new_request("GET", cst.ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    let (res, _re_57_1) = cst.c.do(req)
    err = _re_57_1
    if err != nil {
        t.fatal(err)
    }
    let (slurp, _re_58_1) = io::read_all(res.body)
    err = _re_58_1
    if err != nil {
        t.fatal(err)
    }
    if err != nil {
        t.fatal(err)
    }
    if slurp as string != "ok" {
        t.fatalf("got %q; want ok", slurp)
    }
    wait_condition(t, 1 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        {
            let n = cst.tr.idle_conn_key_count_for_testing()
            if n != 0 {
                if d > 0 {
                    t.logf("%v idle conns still present after %v", n, d)
                }
                return false
            }
        }
        return true
    })
    {
        let got = logout.string()
        if got != "" {
            t.fatalf("expected no log output; got: %s", got)
        }
    }
}

export function test_invalid_header_response(t: &testing::T) {
    run(t, test_invalid_header_response_inner, ([TestMode]) { HTTP1_MODE })
}

function test_invalid_header_response_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let (conn, mutable buf, _) = (assert_as<Hijacker>(w)).hijack()
        buf.writer.write(("HTTP/1.1 200 OK\r\n" + "Date: Wed, 30 Aug 2017 19:09:27 GMT\r\n" + "Content-Type: text/html; charset=utf-8\r\n" + "Content-Length: 0\r\n" + "Foo : bar\r\n\r\n") as [byte])
        buf.writer.flush()
        conn.close()
    } as HandlerFunc)
    let (res, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    {
        let v = res.header.get("Foo")
        if v != "" {
            t.errorf("unexpected \"Foo\" header: %q", v)
        }
    }
    {
        let v = res.header.get("Foo ")
        if v != "bar" {
            t.errorf("bad \"Foo \" header value: %q, want %q", v, "bar")
        }
    }
}

newtype BodyCloser = boolean

export function (mutable bc: &BodyCloser).close() -> Error {
    *bc = true
    return nil
}

export function (bc: &BodyCloser).read(b: [byte]) -> (integer, Error) {
    return (0, io::eof)
}

// Issue 35015: ensure that Transport closes the body on any error
// with an invalid request, as promised by Client.Do docs.
export function test_transport_closes_body_on_invalid_requests(t: &testing::T) {
    run(t, test_transport_closes_body_on_invalid_requests_inner)
}

function test_transport_closes_body_on_invalid_requests_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        t.errorf("Should not have been invoked")
    } as HandlerFunc).ts
    let (u, _) = url::parse(cst.url)
    let tests: [struct { name: string, req: &Request, want_err: string }] = [
        struct { name: string, req: &http::Request, want_err: string } { name: "invalid method", req: &Request { method: " ", url: u }, want_err: "invalid method \" \"" },
        struct { name: string, req: &http::Request, want_err: string } { name: "nil URL", req: &Request { method: "GET" }, want_err: "nil Request.URL" },
        struct { name: string, req: &http::Request, want_err: string } { name: "invalid header key", req: &Request { method: "GET", header: { "💡": ["emoji"] }, url: u }, want_err: "invalid header field name \"💡\"" },
        struct { name: string, req: &http::Request, want_err: string } { name: "invalid header value", req: &Request { method: "POST", header: { "key": ["\x19"] }, url: u }, want_err: "invalid header field value for \"key\"" },
        struct { name: string, req: &http::Request, want_err: string } { name: "non HTTP(s) scheme", req: &Request { method: "POST", url: &url::URL { scheme: "faux" } }, want_err: "unsupported protocol scheme \"faux\"" },
        struct { name: string, req: &http::Request, want_err: string } { name: "no Host in URL", req: &Request { method: "POST", url: &url::URL { scheme: "http" } }, want_err: "no Host in request URL" }
    ]
    for tt in tests {
        t.run(tt.name, function(mutable t: &testing::T) {
            let mutable bc: BodyCloser = false
            let mutable req = tt.req
            req.body = &bc
            let (_, err) = cst.client().do(tt.req)
            if err == nil {
                t.fatal("Expected an error")
            }
            if not bc {
                t.fatal("Expected body to have been closed")
            }
            {
                let g = err.error()
                let w = tt.want_err
                if not strings::has_suffix(g, w) {
                    t.fatalf("Error mismatch: %q does not end with %q", g, w)
                }
            }
        })
    }
}

// BreakableConn is a net.Conn wrapper with a Write method
// that will fail when its brokenState is true.
struct BreakableConn {
    export conn: net::Conn,
    export broken_state: &BrokenState,
}

export function (self_recv: BreakableConn).close() -> Error {
    return self_recv.conn.close()
}

export function (self_recv: BreakableConn).local_addr() -> net::Addr {
    return self_recv.conn.local_addr()
}

export function (self_recv: BreakableConn).lock() {
    self_recv.broken_state.mutex.lock()
}

export function (self_recv: BreakableConn).read(b: [byte]) -> (integer, Error) {
    return self_recv.conn.read(b)
}

export function (self_recv: BreakableConn).remote_addr() -> net::Addr {
    return self_recv.conn.remote_addr()
}

export function (self_recv: BreakableConn).set_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_deadline(t)
}

export function (self_recv: BreakableConn).set_read_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_read_deadline(t)
}

export function (self_recv: BreakableConn).set_write_deadline(t: time::Time) -> Error {
    return self_recv.conn.set_write_deadline(t)
}

export function (self_recv: BreakableConn).try_lock() -> boolean {
    return self_recv.broken_state.mutex.try_lock()
}

export function (self_recv: BreakableConn).unlock() {
    self_recv.broken_state.mutex.unlock()
}

struct BrokenState {
    export mutex: sync::Mutex,
    broken: boolean,
}

export function (self_recv: &BrokenState).lock() {
    self_recv.mutex.lock()
}

export function (self_recv: &BrokenState).try_lock() -> boolean {
    return self_recv.mutex.try_lock()
}

export function (self_recv: &BrokenState).unlock() {
    self_recv.mutex.unlock()
}

export function (mutable w: &BreakableConn).write(b: [byte]) -> (integer, Error) {
    w.broken_state.mutex.lock()
    defer w.broken_state.mutex.unlock()
    if w.broken_state.broken {
        return (0, errors::new("some write error"))
    }
    return w.conn.write(b)
}

// Issue 34978: don't cache a broken HTTP/2 connection
export function test_dont_cache_broken_http2_conn(t: &testing::T) {
    run(t, test_dont_cache_broken_http2_conn_inner, ([TestMode]) { HTTP2_MODE })
}

function test_dont_cache_broken_http2_conn_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
    } as HandlerFunc, opt_quiet_log)
    let mutable broken_state = BrokenState {}
    const NUM_REQS = 5
    let mutable num_dials: uint32 = 0
    let mutable got_conns: uint32 = 0
    cst.tr.dial = function(netw: string, addr: string) -> (net::Conn, Error) {
        atomic::add_uint32(&num_dials, 1)
        let (c, err) = net::dial(netw, addr)
        if err != nil {
            t.errorf("unexpected Dial error: %v", err)
            return (nil, err)
        }
        return (&BreakableConn { conn: c, broken_state: &broken_state }, err)
    }
    {
        let mutable i = 1
        while i <= NUM_REQS {
            broken_state.mutex.lock()
            broken_state.broken = false
            broken_state.mutex.unlock()
            let do_break = i != NUM_REQS
            let ctx = httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { got_conn: function(info: httptrace::GotConnInfo) {
                t.logf("got conn: %v, reused=%v, wasIdle=%v, idleTime=%v", info.conn.local_addr(), info.reused, info.was_idle, info.idle_time)
                atomic::add_uint32(&got_conns, 1)
            }, tls_handshake_done: function(cfg: tls::ConnectionState, err: Error) {
                broken_state.mutex.lock()
                defer broken_state.mutex.unlock()
                if do_break {
                    broken_state.broken = true
                }
            } })
            let (req, mutable err) = new_request_with_context(ctx, "GET", cst.ts.url, nil)
            if err != nil {
                t.fatal(err)
            }
            (_, err) = cst.c.do(req)
            if do_break != (err != nil) {
                t.errorf("for iteration %d, doBreak=%v; unexpected error %v", i, do_break, err)
            }
            i += 1
        }
    }
    {
        let got = atomic::load_uint32(&got_conns)
        let want = 1
        if got as integer != want {
            t.errorf("GotConn calls = %v; want %v", got, want)
        }
    }
    {
        let got = atomic::load_uint32(&num_dials)
        let want = NUM_REQS
        if got as integer != want {
            t.errorf("Dials = %v; want %v", got, want)
        }
    }
}

// Issue 34941
// When the client has too many concurrent requests on a single connection,
// http.http2noCachedConnError is reported on multiple requests. There should
// only be one decrement regardless of the number of failures.
export function test_transport_decrement_conn_when_idle_conn_removed(t: &testing::T) {
    run(t, test_transport_decrement_conn_when_idle_conn_removed_inner, ([TestMode]) { HTTP2_MODE })
}

function test_transport_decrement_conn_when_idle_conn_removed_inner(mutable t: &testing::T, mode: TestMode) {
    cond_skip_http2(t)
    let h = function(w: ResponseWriter, r: &Request) {
        let (_, err) = w.write("foo" as [byte])
        if err != nil {
            t.fatalf("Write: %v", err)
        }
    } as HandlerFunc
    let mutable ts = new_client_server_test(t, mode, h).ts
    let mutable c = ts.client()
    let mutable tr = assert_as<&Transport>(c.transport)
    tr.max_conns_per_host = 1
    let err_ch = Channel<Error>::new(300)
    let do_req = function() {
        let (resp, mutable err) = c.get(ts.url)
        if err != nil {
            err_ch.send(fmt::errorf("request failed: %v", err))
            return
        }
        defer resp.body.close()
        (_, err) = io::read_all(resp.body)
        if err != nil {
            err_ch.send(fmt::errorf("read body failed: %v", err))
        }
    }
    let mutable wg = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < 300 {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                do_req()
            }() }
            i += 1
        }
    }
    wg.wait()
    err_ch.close()
    for err in err_ch {
        t.errorf("error occurred: %v", err)
    }
}

// Issue 36820
// Test that we use the older backward compatible cancellation protocol
// when a RoundTripper is registered via RegisterProtocol.
export function test_alt_proto_cancellation(mutable t: &testing::T) {
    defer after_test(t)
    let mutable tr = &Transport {}
    let mutable c = &Client { transport: tr, timeout: time::MILLISECOND }
    tr.register_protocol("cancel", CancelProto {})
    let (_, err) = c.get("cancel://bar.com/path")
    if err == nil {
        t.error("request unexpectedly succeeded")
    } else if not strings::contains(err.error(), err_cancel_proto.error()) {
        t.errorf("got error %q, does not contain expected string %q", err, err_cancel_proto)
    }
}

let err_cancel_proto = errors::new("canceled as expected")

struct CancelProto {}

export function (CancelProto).round_trip(req: &Request) -> (&Response, Error) {
    req.cancel.receive()
    return (nil, err_cancel_proto)
}

newtype RoundTripFunc = (&Request) -> (&Response, Error)

export function (f: RoundTripFunc).round_trip(r: &Request) -> (&Response, Error) {
    return f(r)
}

// Issue 32441: body is not reset after ErrSkipAltProtocol
export function test_issue32441(t: &testing::T) {
    run(t, test_issue32441_inner, ([TestMode]) { HTTP1_MODE })
}

function test_issue32441_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        {
            let (n, _) = io::copy(io::discard, r.body)
            if n == 0 {
                t.error("body length is zero")
            }
        }
    } as HandlerFunc).ts
    let mutable c = ts.client()
    (assert_as<&Transport>(c.transport)).register_protocol("http", function(r: &Request) -> (&Response, Error) {
        {
            let (n, _) = io::copy(io::discard, r.body)
            if n == 0 {
                t.error("body length is zero during round trip")
            }
        }
        return (nil, err_skip_alt_protocol)
    } as RoundTripFunc)
    {
        let (_, err) = c.post(ts.url, "application/octet-stream", bytes::new_buffer_string("data"))
        if err != nil {
            t.error(err)
        }
    }
}

// Issue 39017. Ensure that HTTP/1 transports reject Content-Length headers
// that contain a sign (eg. "+3"), per RFC 2616, Section 14.13.
export function test_transport_rejects_sign_in_content_length(t: &testing::T) {
    run(t, test_transport_rejects_sign_in_content_length_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_rejects_sign_in_content_length_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Length", "+3")
        w.write("abc" as [byte])
    } as HandlerFunc).ts
    let mutable c = cst.client()
    let (res, err) = c.get(cst.url)
    if err == nil or res != nil {
        t.fatal("Expected a non-nil error and a nil http.Response")
    }
    {
        let got = err.error()
        let want = "bad Content-Length \"+3\""
        if not strings::contains(got, want) {
            t.fatalf("Error mismatch\nGot: %q\nWanted substring: %q", got, want)
        }
    }
}

// DumpConn is a net.Conn which writes to Writer and reads from Reader
struct DumpConn {
    export writer: io::Writer,
    export reader: io::Reader,
}

export function (self_recv: DumpConn).read(p: [byte]) -> (integer, Error) {
    return self_recv.reader.read(p)
}

export function (self_recv: DumpConn).write(p: [byte]) -> (integer, Error) {
    return self_recv.writer.write(p)
}

export function (c: &DumpConn).close() -> Error {
    return nil
}

export function (c: &DumpConn).local_addr() -> net::Addr {
    return nil
}

export function (c: &DumpConn).remote_addr() -> net::Addr {
    return nil
}

export function (c: &DumpConn).set_deadline(t: time::Time) -> Error {
    return nil
}

export function (c: &DumpConn).set_read_deadline(t: time::Time) -> Error {
    return nil
}

export function (c: &DumpConn).set_write_deadline(t: time::Time) -> Error {
    return nil
}

// DelegateReader is a reader that delegates to another reader,
// once it arrives on a channel.
struct DelegateReader {
    c: Channel<io::Reader>,
    r: io::Reader,
}

export function (mutable r: &DelegateReader).read(p: [byte]) -> (integer, Error) {
    if r.r == nil {
        let mutable ok: boolean = false
        {
            (r.r, ok) = r.c.receive()
            if not ok {
                return (0, errors::new("delegate closed"))
            }
        }
    }
    return r.r.read(p)
}

function test_transport_race(mutable req: &Request) {
    let save = req.body
    let (mutable pr, mutable pw) = io::pipe()
    defer pr.close()
    defer pw.close()
    let dr = &DelegateReader { c: Channel<io::Reader>::new() }
    let mutable t = &Transport { dial: function(net: string, addr: string) -> (net::Conn, Error) {
        return (&DumpConn { writer: pw, reader: dr }, nil)
    } }
    defer t.close_idle_connections()
    let quit_read_ch = Channel<struct {}>::new()
    concurrently { function() {
        defer quit_read_ch.close()
        let (req, err) = read_request(bufio::new_reader(pr))
        if err == nil {
            io::copy(io::discard, req.body)
            req.body.close()
        }
        wait race {
            dr.c.send(strings::new_reader("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")) => {
            }
            quit_read_ch.send(struct {}) => {
                dr.c.close()
            }
        }
    }() }
    t.round_trip(req)
    pw.close()
    quit_read_ch.receive()
    req.body = save
}

// Issue 37669
// Test that a cancellation doesn't result in a data race due to the writeLoop
// task being left running, if the caller mutates the processed Request
// upon completion.
export function test_error_write_loop_race(mutable t: &testing::T) {
    if testing::short() {
        return
    }
    t.parallel()
    {
        let mutable i = 0
        while i < 1000 {
            let delay = (mrand::intn(5) as time::Duration) * time::MILLISECOND
            let (ctx, cancel) = context::with_timeout(context::background(), delay)
            defer cancel()
            let r = bytes::new_buffer(([byte])::with_length(10000))
            let (req, err) = new_request_with_context(ctx, METHOD_POST, "http://example.com", r)
            if err != nil {
                t.fatal(err)
            }
            test_transport_race(req)
            i += 1
        }
    }
}

// Issue 41600
// Test that a new request which uses the connection of an active request
// cannot cause it to be canceled as well.
export function test_cancel_request_when_sharing_connection(t: &testing::T) {
    run(t, test_cancel_request_when_sharing_connection_inner, ([TestMode]) { HTTP1_MODE })
}

function test_cancel_request_when_sharing_connection_inner(mutable t: &testing::T, mode: TestMode) {
    let reqc = Channel<Channel<struct {}>>::new(2)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, req: &Request) {
        let ch = Channel<struct {}>::new(1)
        reqc.send(ch)
        ch.receive()
        w.header().add("Content-Length", "0")
    } as HandlerFunc).ts
    let mutable client = ts.client()
    let mutable transport = assert_as<&Transport>(client.transport)
    transport.max_idle_conns = 1
    transport.max_conns_per_host = 1
    let mutable wg = sync::WaitGroup {}
    wg.add(1)
    let putidlec = Channel<Channel<struct {}>>::new(1)
    let reqerrc = Channel<Error>::new(1)
    concurrently { function() {
        defer wg.done()
        let ctx = httptrace::with_client_trace(context::background(), &httptrace::ClientTrace { put_idle_conn: function(_: Error) {
            let ch = Channel<struct {}>::new()
            putidlec.send(ch)
            putidlec.close()
            ch.receive()
        } })
        let (req, _) = new_request_with_context(ctx, "GET", ts.url, nil)
        let (res, err) = client.do(req)
        if err != nil {
            reqerrc.send(err)
        } else {
            res.body.close()
        }
    }() }
    wait race {
        let err = reqerrc.receive() => {
            t.fatalf("request 1: got err %v, want nil", err)
        }
        let r1c = reqc.receive() => {
            r1c.close()
        }
    }
    let mutable idlec: Channel<struct {}> = nil
    wait race {
        let err = reqerrc.receive() => {
            t.fatalf("request 1: got err %v, want nil", err)
        }
        idlec = putidlec.receive() => {
        }
    }
    wg.add(1)
    let (cancelctx, cancel) = context::with_cancel(context::background())
    concurrently { function() {
        defer wg.done()
        let (req, _) = new_request_with_context(cancelctx, "GET", ts.url, nil)
        let (res, err) = client.do(req)
        if err == nil {
            res.body.close()
        }
        if not errors::is_(err, context::canceled) {
            t.errorf("request 2: got err %v, want Canceled", err)
        }
        idlec.close()
    }() }
    let r2c = reqc.receive()
    cancel()
    idlec.receive()
    r2c.close()
    wg.wait()
}

export function test_handler_abort_races_body_read(t: &testing::T) {
    run(t, test_handler_abort_races_body_read_inner, http3_skipped_mode)
}

function test_handler_abort_races_body_read_inner(t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(rw: ResponseWriter, req: &Request) {
        concurrently { io::copy(io::discard, req.body) }
        panic(err_abort_handler)
    } as HandlerFunc).ts
    let mutable wg = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < 2 {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                {
                    let mutable j = 0
                    while j < 10 {
                        const REQ_LEN = 6 * 1024 * 1024
                        let (mutable req, _) = new_request("POST", ts.url, &io::LimitedReader { r: 'x' as NeverEnding, n: REQ_LEN })
                        req.content_length = REQ_LEN
                        let (resp, _) = ts.client().transport.round_trip(req)
                        if resp != nil {
                            resp.body.close()
                        }
                        j += 1
                    }
                }
            }() }
            i += 1
        }
    }
    wg.wait()
}

export function test_request_sanitization(t: &testing::T) {
    run(t, test_request_sanitization_inner)
}

function test_request_sanitization_inner(mutable t: &testing::T, mode: TestMode) {
    if mode == HTTP2_MODE {
        t.skip("https://go.dev/issue/60374 test fails when run with HTTP/2")
    }
    let mutable ts = new_client_server_test(t, mode, function(rw: ResponseWriter, req: &Request) {
        {
            let (h, ok) = req.header["X-Evil"]
            if ok {
                t.errorf("request has X-Evil header: %q", h)
            }
        }
    } as HandlerFunc).ts
    let (mutable req, _) = new_request("GET", ts.url, nil)
    req.host = "go.dev\r\nX-Evil:evil"
    let (resp, _) = ts.client().do(req)
    if resp != nil {
        resp.body.close()
    }
}

export function test_proxy_auth_header(t: &testing::T) {
    run(t, test_proxy_auth_header_inner, ([TestMode]) { HTTP1_MODE }, test_not_parallel)
}

function test_proxy_auth_header_inner(mutable t: &testing::T, mode: TestMode) {
    const USERNAME = "u"
    const PASSWORD = "@/?!"
    let mutable cst = new_client_server_test(t, mode, function(rw: ResponseWriter, req: &Request) {
        let mutable r2: Request = http::Request {}
        r2.header = { "Authorization": req.header["Proxy-Authorization"] }
        let (gotuser, gotpass, ok) = r2.basic_auth()
        if not ok or gotuser != USERNAME or gotpass != PASSWORD {
            t.errorf("req.BasicAuth() = %q, %q, %v; want %q, %q, true", gotuser, gotpass, ok, USERNAME, PASSWORD)
        }
    } as HandlerFunc)
    let (mutable u, mutable err) = url::parse(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    u.user = url::user_password(USERNAME, PASSWORD)
    t.setenv("HTTP_PROXY", u.string())
    cst.tr.proxy = proxy_url(u)
    let (resp, _re_59_1) = cst.c.get("http://_/")
    err = _re_59_1
    if err != nil {
        t.fatal(err)
    }
    resp.body.close()
}

// Issue 61708
export function test_transport_req_canceler_cleanup_on_request_body_write_error(mutable t: &testing::T) {
    let ln = new_local_listener(t)
    let addr = ln.addr().string()
    let done = Channel<struct {}>::new()
    concurrently { function() {
        let (conn, err) = ln.accept()
        if err != nil {
            t.errorf("ln.Accept: %v", err)
            return
        }
        {
            let (_, err) = io::read_full(conn, ([byte])::with_length(1))
            if err != nil {
                t.errorf("conn.Read: %v", err)
                return
            }
        }
        io::write_string(conn, "HTTP/1.1 200\r\nContent-Length: 3\r\n\r\nfoo")
        done.receive()
        conn.close()
    }() }
    let did_read = Channel<boolean>::new()
    set_read_loop_before_next_read_hook(function() {
        did_read.send(true)
    })
    defer set_read_loop_before_next_read_hook(nil)
    let mutable tr = &Transport {}
    let (req, mutable err) = new_request("POST", "http://" + addr, io::limit_reader('x' as NeverEnding, 1 << 30))
    if err != nil {
        t.fatalf("NewRequest: %v", err)
    }
    let (resp, _re_60_1) = tr.round_trip(req)
    err = _re_60_1
    if err != nil {
        t.fatalf("tr.RoundTrip: %v", err)
    }
    done.close()
    did_read.receive()
    resp.body.close()
    wait_condition(t, 10 * time::MILLISECOND, function(d: time::Duration) -> boolean {
        let n = tr.num_pending_requests_for_testing()
        if n > 0 {
            if d > 0 {
                t.logf("pending requests = %d after %v (want 0)", n, d)
            }
            return false
        }
        return true
    })
}

export function test_transport_response_body_drain_read_and_close(t: &testing::T) {
    let tests: [struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean }] = [struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "concurrent early close and read to eof",
        read: true,
        close_early: true,
        want_read_err: io::eof,
        want_reuse: true,
    }, struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "concurrent early close and unexpected read error",
        read: true,
        close_early: true,
        server_truncate: true,
        want_read_err: io::err_unexpected_eof,
        want_reuse: false,
    }, struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "unexpected read error without any close",
        read: true,
        server_truncate: true,
        want_read_err: io::err_unexpected_eof,
        want_reuse: false,
    }, struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "unexpected read error followed by close",
        read: true,
        close_after_read: true,
        server_truncate: true,
        want_read_err: io::err_unexpected_eof,
        want_close_err: nil,
        want_reuse: false,
    }, struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "early close without any read",
        read: false,
        close_early: true,
        want_reuse: true,
    }, struct { name: string, read: boolean, close_early: boolean, close_after_read: boolean, server_truncate: boolean, want_read_err: Error, want_close_err: Error, want_reuse: boolean } {
        name: "read all then close",
        read: true,
        close_after_read: true,
        want_read_err: io::eof,
        want_reuse: true,
    }]
    let synctest_subtest = function(mutable t: &testing::T, name: string, f: (&testing::T) -> unit) {
        t.helper()
        t.run(name, function(mutable t: &testing::T) {
            t.helper()
            synctest::test(t, f)
        })
    }
    for tc in tests {
        synctest_subtest(t, tc.name, function(mutable t: &testing::T) {
            let mutable tt = new_http1_transport_test(t)
            let (mutable req, _) = new_request("GET", "http://example.tld/", nil)
            let mutable rt = tt.round_trip(req)
            let mutable conn = tt.want_dial("tcp", "example.tld:80").connect()
            conn.read_request()
            conn.write_message("HTTP/1.1 200 OK", "Transfer-Encoding: chunked", "")
            let res = rt.response()
            let read_err = Channel<Error>::new(1)
            if tc.read {
                concurrently { function() {
                    let buf: [byte; 1] = ([byte; 1])::zero()
                    let (_, err) = res.body.read(buf[..])
                    read_err.send(err)
                }() }
                synctest::wait()
            }
            if tc.close_early {
                {
                    let err = res.body.close()
                    if not errors::is_(err, tc.want_close_err) {
                        t.fatalf("Close = %v, want %v", err, tc.want_close_err)
                    }
                }
            }
            if tc.server_truncate {
                conn.conn.close_write()
            } else {
                conn.write_message("0", "")
            }
            if tc.read {
                synctest::wait()
                {
                    let err = read_err.receive()
                    if not errors::is_(err, tc.want_read_err) {
                        t.fatalf("Read = %v, want %v", err, tc.want_read_err)
                    }
                }
            }
            if tc.close_after_read {
                {
                    let err = res.body.close()
                    if not errors::is_(err, tc.want_close_err) {
                        t.fatalf("Close = %v, want %v", err, tc.want_close_err)
                    }
                }
            }
            if not tc.want_reuse {
                conn.want_closed()
            } else {
                synctest::wait()
                (req, _) = new_request("GET", "http://example.tld/next", nil)
                rt = tt.round_trip(req)
                {
                    let got = conn.read_request().url.path
                    if got != "/next" {
                        t.fatalf("request path = %q, want /next", got)
                    }
                }
                conn.write_message("HTTP/1.1 200 OK", "Content-Length: 0", "")
                rt.want_status(200)
            }
        })
    }
}

// When a response body is automatically drained, it should read the trailer to
// make sure the connection is reusable. Additionally, it should not populate
// the Response.Trailer: by the time Close returns, Response belongs to the
// caller and cannot be written to anymore by the draining task.
export function test_transport_response_body_drain_drops_trailers(t: &testing::T) {
    synctest::test(t, function(mutable t: &testing::T) {
        let mutable tt = new_http1_transport_test(t)
        let (mutable req, _) = new_request("GET", "http://example.tld/", nil)
        let mutable rt = tt.round_trip(req)
        let mutable conn = tt.want_dial("tcp", "example.tld:80").connect()
        conn.read_request()
        conn.write_message("HTTP/1.1 200 OK", "Transfer-Encoding: chunked", "Trailer: X-Test", "", "5", "hello")
        let res = rt.response()
        {
            let err = res.body.close()
            if err != nil {
                t.fatalf("Close = %v, want nil", err)
            }
        }
        conn.write_message("0", "X-Test: v", "")
        synctest::wait()
        {
            let got = res.trailer.get("X-Test")
            if got != "" {
                t.error("drained response body unexpectedly has populated trailers")
            }
        }
        (req, _) = new_request("GET", "http://example.tld/next", nil)
        rt = tt.round_trip(req)
        {
            let got = conn.read_request().url.path
            if got != "/next" {
                t.fatalf("request path = %q, want /next", got)
            }
        }
        conn.write_message("HTTP/1.1 200 OK", "Content-Length: 0", "")
        rt.want_status(200)
    })
}

export function test_validate_client_request_trailers(t: &testing::T) {
    run(t, test_validate_client_request_trailers_inner)
}

function test_validate_client_request_trailers_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(rw: ResponseWriter, req: &Request) {
        rw.write("Hello" as [byte])
    } as HandlerFunc).ts
    let cases: [struct { trailer: Header, want_err: string }] = [struct { trailer: http::Header, want_err: string } { trailer: { "Trx": ["x\r\nX-Another-One"] }, want_err: "invalid trailer field value for \"Trx\"" }, struct { trailer: http::Header, want_err: string } { trailer: { "\r\nTrx": ["X-Another-One"] }, want_err: "invalid trailer field name \"\\r\\nTrx\"" }]
    for (i, tt) in cases {
        let test_name = fmt::sprintf("%s%d", mode, i)
        t.run(test_name, function(mutable t: &testing::T) {
            let (mutable req, mutable err) = new_request("GET", cst.url, nil)
            if err != nil {
                t.fatal(err)
            }
            req.trailer = tt.trailer
            let (res, _re_61_1) = cst.client().do(req)
            err = _re_61_1
            if err == nil {
                t.fatal("Expected an error")
            }
            {
                let g = err.error()
                let w = tt.want_err
                if not strings::contains(g, w) {
                    t.fatalf("Mismatched error\n\t%q\ndoes not contain\n\t%q", g, w)
                }
            }
            if res != nil {
                t.fatal("Unexpected non-nil response")
            }
        })
    }
}

export function test_transport_server_protocols(mutable t: &testing::T) {
    cond_skip_http2(t)
    (assert_as<&Transport>(default_transport)).close_idle_connections()
    let (cert, mutable err) = tls::x509_key_pair(testcert::localhost_cert, testcert::localhost_key)
    if err != nil {
        t.fatal(err)
    }
    let (leaf_cert, _re_62_1) = x509::parse_certificate(cert.certificate[0])
    err = _re_62_1
    if err != nil {
        t.fatal(err)
    }
    let mutable certpool = x509::new_cert_pool()
    certpool.add_cert(leaf_cert)
    for test in (([struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&Transport) -> unit, server: (&Server) -> unit, want: string }]) { struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } { name: "http default", scheme: "http", want: "HTTP/1.1" }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https default",
        scheme: "https",
        transport: function(tr: &Transport) {
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https transport protocols include HTTP2",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
            tr.protocols.set_http2(true)
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https transport protocols only include HTTP1",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https transport ForceAttemptHTTP2",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.force_attempt_http2 = true
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https transport protocols override TLSNextProto",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
            tr.protocols.set_http2(true)
            tr.tls_next_proto = ({string: (string, &tls::Conn) -> RoundTripper})::new()
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https server disables HTTP2 with TLSNextProto",
        scheme: "https",
        server: function(mutable srv: &Server) {
            srv.tls_next_proto = ({string: (&Server, &tls::Conn, Handler) -> unit})::new()
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https server Protocols overrides empty TLSNextProto",
        scheme: "https",
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http1(true)
            srv.protocols.set_http2(true)
            srv.tls_next_proto = ({string: (&Server, &tls::Conn, Handler) -> unit})::new()
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https server protocols only include HTTP1",
        scheme: "https",
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http1(true)
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "https server protocols include HTTP2",
        scheme: "https",
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http1(true)
            srv.protocols.set_http2(true)
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "GODEBUG disables HTTP2 client",
        scheme: "https",
        setup: function(mutable t: &testing::T) {
            t.setenv("GODEBUG", "http2client=0")
        },
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
            tr.protocols.set_http2(true)
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "GODEBUG disables HTTP2 server",
        scheme: "https",
        setup: function(mutable t: &testing::T) {
            t.setenv("GODEBUG", "http2server=0")
        },
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
            tr.protocols.set_http2(true)
        },
        want: "HTTP/1.1",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "unencrypted HTTP2 with prior knowledge",
        scheme: "http",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_unencrypted_http2(true)
        },
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http1(true)
            srv.protocols.set_unencrypted_http2(true)
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "unencrypted HTTP2 only on server",
        scheme: "http",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_unencrypted_http2(true)
        },
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_unencrypted_http2(true)
        },
        want: "HTTP/2.0",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "unencrypted HTTP2 with no server support",
        scheme: "http",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_unencrypted_http2(true)
        },
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http1(true)
        },
        want: "error",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "HTTP1 with no server support",
        scheme: "http",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
        },
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_unencrypted_http2(true)
        },
        want: "error",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "HTTPS1 with no server support",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http1(true)
        },
        server: function(mutable srv: &Server) {
            srv.protocols = &Protocols {}
            srv.protocols.set_http2(true)
        },
        want: "error",
    }, struct { name: string, scheme: string, setup: (&testing::T) -> unit, transport: (&http::Transport) -> unit, server: (&http::Server) -> unit, want: string } {
        name: "ConfigureServer updates TLSNextProto",
        scheme: "https",
        transport: function(mutable tr: &Transport) {
            tr.protocols = &Protocols {}
            tr.protocols.set_http2(true)
        },
        server: function(mutable srv: &Server) {
            srv.tls_next_proto = ({string: (&http::Server, &tls::Conn, http::Handler) -> unit})::new()
            test_http2_configure_server(srv)
        },
        want: "HTTP/2.0",
    } }) {
        t.run(test.name, function(mutable t: &testing::T) {
            let mutable srv = &Server { tls_config: &tls::Config { certificates: [cert] }, handler: function(w: ResponseWriter, req: &Request) {
                w.header().set("X-Proto", req.proto)
            } as HandlerFunc }
            let mutable tr = &Transport { tls_client_config: &tls::Config { root_c_as: certpool } }
            if test.setup != nil {
                test.setup(t)
            }
            if test.server != nil {
                test.server(srv)
            }
            if test.transport != nil {
                test.transport(tr)
            } else {
                tr.protocols = &Protocols {}
                tr.protocols.set_http1(true)
                tr.protocols.set_http2(true)
            }
            let listener = new_local_listener(t)
            let srvc = Channel<Error>::new(1)
            concurrently { function() {
                when test.scheme is {
                    "http" => {
                        srvc.send(srv.serve(listener))
                    }
                    "https" => {
                        srvc.send(srv.serve_tls(listener, "", ""))
                    }
                }
            }() }
            t.cleanup(function() {
                srv.close()
                srvc.receive()
            })
            let mutable client = &Client { transport: tr }
            let (resp, err) = client.get(test.scheme + "://" + listener.addr().string())
            if err != nil {
                if test.want == "error" {
                    return
                }
                t.fatal(err)
            }
            {
                let got = resp.header.get("X-Proto")
                if got != test.want {
                    t.fatalf("request proto %q, want %q", got, test.want)
                }
            }
        })
    }
}

// test_http2_configure_server is a stripped-down version of http2.ConfigureServer.
function test_http2_configure_server(mutable s: &Server) {
    s.serve(TestHTTP2ServerConfig {})
}

struct TestHTTP2ServerConfig {
    export listener: net::Listener,
}

export function (self_recv: TestHTTP2ServerConfig).accept() -> (net::Conn, Error) {
    return self_recv.listener.accept()
}

export function (self_recv: TestHTTP2ServerConfig).addr() -> net::Addr {
    return self_recv.listener.addr()
}

export function (self_recv: TestHTTP2ServerConfig).close() -> Error {
    return self_recv.listener.close()
}

export function (TestHTTP2ServerConfig).http2_config() -> HTTP2Config {
    return HTTP2Config {}
}

export function (TestHTTP2ServerConfig).idle_timeout() -> time::Duration {
    return 0
}

export function (TestHTTP2ServerConfig).serve_conn_func(_: (context::Context, net::Conn, Handler, boolean, &Request, [byte]) -> unit) {
}

export function test_issue61474(t: &testing::T) {
    run(t, test_issue61474_inner, ([TestMode]) { HTTP2_MODE })
}

function test_issue61474_inner(mutable t: &testing::T, mode: TestMode) {
    if testing::short() {
        return
    }
    t.skip("test is too large")
    let mutable cst = new_client_server_test(t, mode, function(rw: ResponseWriter, req: &Request) {
    } as HandlerFunc, function(mutable tr: &Transport) {
        tr.max_conns_per_host = 1
    })
    let mutable wg = sync::WaitGroup {}
    defer wg.wait()
    for _ in 0..<100000 {
        wg.go(function() {
            let (ctx, cancel) = context::with_timeout(t.context(), 1 * time::MILLISECOND)
            defer cancel()
            let (req, _) = new_request_with_context(ctx, "GET", cst.ts.url, nil)
            let (resp, err) = cst.c.do(req)
            if err == nil {
                resp.body.close()
            }
        })
    }
}

// After Body.Close returns, the Response belongs to the caller. readLoop
// used to read resp.ContentLength after letting Close return; run with -race.
export function test_transport_response_write_after_early_close(t: &testing::T) {
    run(t, test_transport_response_write_after_early_close_inner, ([TestMode]) { HTTP1_MODE })
}

function test_transport_response_write_after_early_close_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        io::write_string(w, "hello")
    } as HandlerFunc)
    let (mutable res, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    {
        let err = res.body.close()
        if err != nil {
            t.fatal(err)
        }
    }
    res.content_length = 0
}

struct Anon_transport_test_36 {
    export reader: io::Reader,
    export closer: io::Closer,
}

export function (self_recv: Anon_transport_test_36).close() -> Error {
    return self_recv.closer.close()
}

export function (self_recv: Anon_transport_test_36).read(p: [byte]) -> (integer, Error) {
    return self_recv.reader.read(p)
}
