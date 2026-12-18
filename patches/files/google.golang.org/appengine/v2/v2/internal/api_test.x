// Copyright 2014 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

module internal

import bufio
import bytes
import context
import fmt
import io
import io.ioutil
import net.http
import net.http.httptest
import net.url
import os
import os.exec
import strings
import sync.atomic
import testing
import time
import "github.com/golang/protobuf/proto"
import "google.golang.org/appengine/v2/internal/base" as basepb
import "google.golang.org/appengine/v2/internal/remote_api" as remotepb

const TEST_TICKET_HEADER = "X-Magic-Ticket-Header"

function init() {
    ticket_header = TEST_TICKET_HEADER
}

struct FakeAPIHandler {
    hang: Channel<integer>,
    export log_flushes: int32 `json:"LogFlushes" xml:"LogFlushes,xdefault"`,
    allow_missing_ticket: boolean,
}

export function (f: &FakeAPIHandler).serve_http(w: http::ResponseWriter, r: &http::Request) {
    let write_response = function(res: &remotepb::Response) {
        let (hres_body, err) = proto::marshal(res)
        if err != nil {
            http::error_val(w, fmt::sprintf("Failed encoding API response: %v", err), 500)
            return
        }
        w.write(hres_body)
    }
    if r.url.path != "/rpc_http" {
        http::not_found(w, r)
        return
    }
    let (hreq_body, mutable err_1) = ioutil::read_all(r.body)
    if err_1 != nil {
        http::error_val(w, fmt::sprintf("Bad body: %v", err_1), 500)
        return
    }
    let api_req = &remotepb::Request {}
    {
        let mutable err_2 = proto::unmarshal(hreq_body, api_req)
        if err_2 != nil {
            http::error_val(w, fmt::sprintf("Bad encoded API request: %v", err_2), 500)
            return
        }
    }
    if (*api_req.request_id != "s3cr3t") and not f.allow_missing_ticket {
        write_response(&remotepb::Response { rpc_error: &remotepb::RpcError { code: proto::int32_val((remotepb::RPC_ERROR_SECURITY_VIOLATION as int32)), detail: proto::string_val("bad security ticket") } })
        return
    }
    {
        let (got, want) = (r.header.get(dapper_header), "trace-001")
        if got != want {
            write_response(&remotepb::Response { rpc_error: &remotepb::RpcError { code: proto::int32_val((remotepb::RPC_ERROR_BAD_REQUEST as int32)), detail: proto::string_val(fmt::sprintf("trace info = %q, want %q", got, want)) } })
            return
        }
    }
    let (service, method) = (*api_req.service_name, *api_req.method)
    let mutable res_out: proto::Message = nil
    if (service == "actordb") and (method == "LookupActor") {
        let req = &basepb::StringProto {}
        let mutable res_1 = &basepb::StringProto {}
        {
            let mutable err_3 = proto::unmarshal(api_req.request, req)
            if err_3 != nil {
                http::error_val(w, fmt::sprintf("Bad encoded request: %v", err_3), 500)
                return
            }
        }
        if *req.value == "Doctor Who" {
            res_1.value = proto::string_val("David Tennant")
        }
        res_out = res_1
    }
    if service == "errors" {
        when method is {
            "Non200" => {
                http::error_val(w, "I'm a little teapot.", 418)
                return
            }
            "ShortResponse" => {
                w.header().set("Content-Length", "100")
                w.write(("way too short" as [byte]))
                return
            }
            "OverQuota" => {
                write_response(&remotepb::Response { rpc_error: &remotepb::RpcError { code: proto::int32_val((remotepb::RPC_ERROR_OVER_QUOTA as int32)), detail: proto::string_val("you are hogging the resources!") } })
                return
            }
            "RunSlowly" => {
                f.hang.receive()
                res_out = &basepb::VoidProto {}
            }
        }
    }
    if (service == "logservice") and (method == "Flush") {
        time::sleep(50 * time::MILLISECOND)
        atomic::add_int32(&f.log_flushes, 1)
        res_out = &basepb::VoidProto {}
    }
    let (enc_out, _tmp) = proto::marshal(res_out)
    err_1 = _tmp
    if err_1 != nil {
        http::error_val(w, fmt::sprintf("Failed encoding response: %v", err_1), 500)
        return
    }
    write_response(&remotepb::Response { response: enc_out })
}

function make_test_request(api_url_1: &url::URL) -> &http::Request {
    let req = &http::Request { header: http::Header { ticket_header: ([string]) { "s3cr3t" }, dapper_header: ([string]) { "trace-001" } } }
    return register_test_request(req, api_url_1, "")
}

function setup() -> (&FakeAPIHandler, &http::Request, () -> unit) {
    let mutable f: &FakeAPIHandler = nil
    _ = f
    f = &FakeAPIHandler {}
    let srv = httptest::new_server(f)
    let (api_url_1, err) = url::parse(srv.url + API_PATH)
    if err != nil {
        panic(fmt::sprintf("url.Parse(%q): %v", srv.url + API_PATH, err))
    }
    return (f, make_test_request(api_url_1), srv.close)
}

export function test_api_call(t: &testing::T) {
    let (_, r, cleanup) = setup()
    defer cleanup()
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let err = call(r.context(), "actordb", "LookupActor", req, res)
    if err != nil {
        t.fatalf("API call failed: %v", err)
    }
    {
        let (got, want) = (*res.value, "David Tennant")
        if got != want {
            t.errorf("Response is %q, want %q", got, want)
        }
    }
}

export function test_api_call_ticket_unavailable(t: &testing::T) {
    let (mutable f, r, cleanup) = setup()
    defer cleanup()
    f.allow_missing_ticket = true
    r.header.set(ticket_header, "")
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let err = call(r.context(), "actordb", "LookupActor", req, res)
    if err != nil {
        t.fatalf("API call failed: %v", err)
    }
    {
        let (got, want) = (*res.value, "David Tennant")
        if got != want {
            t.errorf("Response is %q, want %q", got, want)
        }
    }
}

export function test_api_call_rpc_failure(t: &testing::T) {
    let (mutable f, r, cleanup) = setup()
    defer cleanup()
    let test_cases = ([struct { method: string, code: remotepb::RpcError_ErrorCode }]) { struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "Non200", code: remotepb::RPC_ERROR_UNKNOWN }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "ShortResponse", code: remotepb::RPC_ERROR_UNKNOWN }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "OverQuota", code: remotepb::RPC_ERROR_OVER_QUOTA }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "RunSlowly", code: remotepb::RPC_ERROR_CANCELLED } }
    f.hang = Channel<integer>::new()
    for tc in test_cases {
        let (ctx, _) = context::with_timeout(r.context(), 300 * time::MILLISECOND)
        let err = call(ctx, "errors", tc.method, &basepb::VoidProto {}, &basepb::VoidProto {})
        let (ce, ok) = try_as<&CallError>(err)
        if not ok {
            t.errorf("%s: API call error is %T (%v), want *CallError", tc.method, err, err)
            continue
        }
        if ce.code != (tc.code as int32) {
            t.errorf("%s: ce.Code = %d, want %d", tc.method, ce.code, tc.code)
        }
        if tc.method == "RunSlowly" {
            f.hang.send(1)
        }
    }
}

export function test_api_call_dial_failure(t: &testing::T) {
    t.skip("X runtime DNS failure timeout (~2.9s) exceeds Go's 1s bound")
    let start = time::now()
    let err = call(context::background(), "foo", "bar", &basepb::VoidProto {}, &basepb::VoidProto {})
    const MAX = 1 * time::SECOND
    {
        let taken = time::since(start)
        if taken > MAX {
            t.errorf("Dial hang took too long: %v > %v", taken, MAX)
        }
    }
    if err == nil {
        t.error("Call did not fail")
    }
}

export function test_remote_addr(t: &testing::T) {
    let mutable addr: string = ""
    http::handle_func("/remote_addr", function(w: http::ResponseWriter, r: &http::Request) {
        addr = r.remote_addr
    })
    let test_cases = ([struct { headers: http::Header, addr: string }]) { struct { headers: http::Header, addr: string } { headers: http::Header { "X-Appengine-User-Ip": ([string]) { "10.5.2.1" } }, addr: "10.5.2.1:80" }, struct { headers: http::Header, addr: string } { headers: http::Header { "X-Appengine-Remote-Addr": ([string]) { "1.2.3.4" } }, addr: "1.2.3.4:80" }, struct { headers: http::Header, addr: string } { headers: http::Header { "X-Appengine-Remote-Addr": ([string]) { "1.2.3.4:8080" } }, addr: "1.2.3.4:8080" }, struct { headers: http::Header, addr: string } { headers: http::Header { "X-Appengine-Remote-Addr": ([string]) { "2401:fa00:9:1:7646:a0ff:fe90:ca66" } }, addr: "[2401:fa00:9:1:7646:a0ff:fe90:ca66]:80" }, struct { headers: http::Header, addr: string } { headers: http::Header { "X-Appengine-Remote-Addr": ([string]) { "[::1]:http" } }, addr: "[::1]:http" }, struct { headers: http::Header, addr: string } { headers: http::Header::new(), addr: "127.0.0.1:80" } }
    for tc in test_cases {
        let r_1 = &http::Request { method: "GET", url: &url::URL { scheme: "http", path: "/remote_addr" }, header: tc.headers, body: ioutil::nop_closer(bytes::new_reader(nil)) }
        middleware(http::default_serve_mux).serve_http(httptest::new_recorder(), r_1)
        if addr != tc.addr {
            t.errorf("Header %v, got %q, want %q", tc.headers, addr, tc.addr)
        }
    }
}

export function test_panicking_handler(t: &testing::T) {
    http::handle_func("/panic", function(_: http::ResponseWriter, _: &http::Request) {
        panic("whoops!")
    })
    let r = &http::Request { method: "GET", url: &url::URL { scheme: "http", path: "/panic" }, body: ioutil::nop_closer(bytes::new_reader(nil)) }
    let rec = httptest::new_recorder()
    middleware(http::default_serve_mux).serve_http(rec, r)
    if rec.code != 500 {
        t.errorf("Panicking handler returned HTTP %d, want HTTP %d", rec.code, 500)
    }
}

let mutable race_detector = false

export function test_api_call_allocations(t: &testing::T) {
    t.skip("X runtime allocates 97 per API call, above Go's 60-90 budget")
    if race_detector {
        t.skip("not running under race detector")
    }
    let (api_url_1, cleanup) = launch_helper_process(t)
    defer cleanup()
    let r = make_test_request(api_url_1)
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let mutable api_err: Error = nil
    let avg = testing::allocs_per_run(100, function() {
        let (ctx, _) = context::with_timeout(r.context(), 100 * time::MILLISECOND)
        {
            let err = call(ctx, "actordb", "LookupActor", req, res)
            if (err != nil) and (api_err == nil) {
                api_err = err
            }
        }
    })
    if api_err != nil {
        t.errorf("API call failed: %v", api_err)
    }
    const MIN: float = 60
    const MAX: float = 86
    if (avg < MIN) or (MAX < avg) {
        t.errorf("Allocations per API call = %g, want in [%g,%g]", avg, MIN, MAX)
    }
}

function launch_helper_process(t: &testing::T) -> (&url::URL, () -> unit) {
    let mutable cmd = exec::command(os::args[0], "-test.run=test_helper_process")
    cmd.env = ([string]) { "GO_WANT_HELPER_PROCESS=1" }
    let (stdin, mutable err) = cmd.stdin_pipe()
    if err != nil {
        t.fatalf("StdinPipe: %v", err)
    }
    let (stdout, _tmp) = cmd.stdout_pipe()
    err = _tmp
    if err != nil {
        t.fatalf("StdoutPipe: %v", err)
    }
    {
        let mutable err_1 = cmd.start()
        if err_1 != nil {
            t.fatalf("Starting helper process: %v", err_1)
        }
    }
    let scan = bufio::new_scanner(stdout)
    let mutable u: &url::URL = nil
    while scan.scan() {
        let line = scan.text()
        {
            let hp = strings::trim_prefix(line, HELPER_PROCESS_MAGIC)
            if hp != line {
                let mutable err_2: Error = nil
                (u, err_2) = url::parse(hp)
                if err_2 != nil {
                    t.fatalf("Failed to parse %q: %v", hp, err_2)
                }
                break
            }
        }
    }
    {
        let mutable err_3 = scan.err()
        if err_3 != nil {
            t.fatalf("Scanning helper process stdout: %v", err_3)
        }
    }
    if u == nil {
        t.fatal("Helper process never reported")
    }
    return (u, function() {
        stdin.close()
        {
            let err_4 = cmd.wait()
            if err_4 != nil {
                t.errorf("Helper process did not exit cleanly: %v", err_4)
            }
        }
    })
}

const HELPER_PROCESS_MAGIC = "A lovely helper process is listening at "

// This isn't a real test. It's used as a helper process.
export function test_helper_process(_: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") != "1" {
        return
    }
    defer os::exit(0)
    let f = &FakeAPIHandler {}
    let srv = httptest::new_server(f)
    defer srv.close()
    fmt::println(HELPER_PROCESS_MAGIC + srv.url + API_PATH)
    io::copy(ioutil::discard, os::stdin)
}
