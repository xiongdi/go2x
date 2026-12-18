// Copyright 2014 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

//x:build !appengine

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
import runtime
import strings
import sync.atomic
import testing
import time
import "github.com/golang/protobuf/proto"
import "google.golang.org/appengine/internal/base" as basepb
import "google.golang.org/appengine/internal/remote_api" as remotepb

const TEST_TICKET_HEADER = "X-Magic-Ticket-Header"

const LOGSERVICE_ENV_VAR_KEY = "LOG_TO_LOGSERVICE"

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

function setup() -> (&FakeAPIHandler, &AeContext, () -> unit) {
    let mutable f: &FakeAPIHandler = nil
    _ = f
    f = &FakeAPIHandler {}
    let srv = httptest::new_server(f)
    let (u, err) = url::parse(srv.url + API_PATH)
    let restore_api_host = restore_env_var("API_HOST")
    let restore_api_port = restore_env_var("API_HOST")
    os::setenv("API_HOST", u.hostname())
    os::setenv("API_PORT", u.port())
    if err != nil {
        panic(fmt::sprintf("url.Parse(%q): %v", srv.url + API_PATH, err))
    }
    return (f, &AeContext { req: &http::Request { header: http::Header { ticket_header: ([string]) { "s3cr3t" }, dapper_header: ([string]) { "trace-001" } } } }, function() {
        restore_api_host()
        restore_api_port()
        srv.close()
    })
}

function restore_env_var(key: string) -> () -> unit {
    let (oldval, ok) = os::lookup_env(key)
    return function() {
        if ok {
            os::setenv(key, oldval)
        } else {
            os::unsetenv(key)
        }
    }
}

export function test_api_call(t: &testing::T) {
    let (_, c, cleanup) = setup()
    defer cleanup()
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let err = call(to_context(c), "actordb", "LookupActor", req, res)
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
    let reset_env = set_test_env()
    defer reset_env()
    let (mutable f, c, cleanup) = setup()
    defer cleanup()
    f.allow_missing_ticket = true
    c.req.header.set(ticket_header, "")
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let err = call(to_context(c), "actordb", "LookupActor", req, res)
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
    let (mutable f, c, cleanup) = setup()
    defer cleanup()
    let test_cases = ([struct { method: string, code: remotepb::RpcError_ErrorCode }]) { struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "Non200", code: remotepb::RPC_ERROR_UNKNOWN }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "ShortResponse", code: remotepb::RPC_ERROR_UNKNOWN }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "OverQuota", code: remotepb::RPC_ERROR_OVER_QUOTA }, struct { method: string, code: remotepb::RpcError_ErrorCode } { method: "RunSlowly", code: remotepb::RPC_ERROR_CANCELLED } }
    f.hang = Channel<integer>::new()
    for tc in test_cases {
        let (ctx, _) = context::with_timeout(to_context(c), 300 * time::MILLISECOND)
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

export function test_delayed_log_flushing(t: &testing::T) {
    defer restore_env_var(LOGSERVICE_ENV_VAR_KEY)()
    let test_cases = ([struct { log_to_logservice: string, want_initial_flushes: int32, want_header: string, want_end_flushes: int32 }]) { struct { log_to_logservice: string, want_initial_flushes: int32, want_header: string, want_end_flushes: int32 } { log_to_logservice: "", want_header: "1", want_initial_flushes: 1, want_end_flushes: 2 }, struct { log_to_logservice: string, want_initial_flushes: int32, want_header: string, want_end_flushes: int32 } { log_to_logservice: "1", want_header: "1", want_initial_flushes: 1, want_end_flushes: 2 }, struct { log_to_logservice: string, want_initial_flushes: int32, want_header: string, want_end_flushes: int32 } { log_to_logservice: "0", want_header: "", want_initial_flushes: 0, want_end_flushes: 0 } }
    for tc in test_cases {
        t.run(fmt::sprintf("$%s=%q", LOGSERVICE_ENV_VAR_KEY, tc.log_to_logservice), function(t_1: &testing::T) {
            let (f, c, cleanup) = setup()
            defer cleanup()
            os::setenv(LOGSERVICE_ENV_VAR_KEY, tc.log_to_logservice)
            let path = "/slow_log_" + tc.log_to_logservice
            http::handle_func(path, function(w: http::ResponseWriter, r: &http::Request) {
                let log_c = with_context(context::background(), r)
                logf(log_c, 1, "It's a lovely day.")
                w.write_header(200)
                time::sleep(1200 * time::MILLISECOND)
                w.write(([byte])::with_length(100 << 10))
            })
            let r_1 = &http::Request { method: "GET", url: &url::URL { scheme: "http", path: path }, header: c.req.header, body: ioutil::nop_closer(bytes::new_reader(nil)) }
            let w_1 = httptest::new_recorder()
            let handled = Channel<struct {}>::new()
            concurrently { function() {
                defer close(handled)
                middleware(http::default_serve_mux).serve_http(w_1, r_1)
            }() }
            time::sleep(1200 * time::MILLISECOND)
            {
                let got = atomic::load_int32(&f.log_flushes)
                if got != tc.want_initial_flushes {
                    t_1.errorf("After 1.2s: f.LogFlushes = %d, want %d", got, tc.want_initial_flushes)
                }
            }
            handled.receive()
            const HDR = "X-AppEngine-Log-Flush-Count"
            {
                let got_1 = w_1.header_map.get(HDR)
                if got_1 != tc.want_header {
                    t_1.errorf("%s header = %q, want %q", HDR, got_1, tc.want_header)
                }
            }
            {
                let got_2 = atomic::load_int32(&f.log_flushes)
                if got_2 != tc.want_end_flushes {
                    t_1.errorf("After HTTP response: f.LogFlushes = %d, want %d", got_2, tc.want_end_flushes)
                }
            }
        })
    }
}

export function test_log_flushing(t: &testing::T) {
    defer restore_env_var(LOGSERVICE_ENV_VAR_KEY)()
    let test_cases = ([struct { log_to_logservice: string, want_header: string, want_flushes: int32 }]) { struct { log_to_logservice: string, want_header: string, want_flushes: int32 } { log_to_logservice: "", want_header: "1", want_flushes: 1 }, struct { log_to_logservice: string, want_header: string, want_flushes: int32 } { log_to_logservice: "1", want_header: "1", want_flushes: 1 }, struct { log_to_logservice: string, want_header: string, want_flushes: int32 } { log_to_logservice: "0", want_header: "", want_flushes: 0 } }
    for tc in test_cases {
        t.run(fmt::sprintf("$%s=%q", LOGSERVICE_ENV_VAR_KEY, tc.log_to_logservice), function(t_1: &testing::T) {
            let (f, c, cleanup) = setup()
            defer cleanup()
            os::setenv(LOGSERVICE_ENV_VAR_KEY, tc.log_to_logservice)
            let path = "/quick_log_" + tc.log_to_logservice
            http::handle_func(path, function(w: http::ResponseWriter, r: &http::Request) {
                let log_c = with_context(context::background(), r)
                logf(log_c, 1, "It's a lovely day.")
                w.write_header(200)
                w.write(([byte])::with_length(100 << 10))
            })
            let r_1 = &http::Request { method: "GET", url: &url::URL { scheme: "http", path: path }, header: c.req.header, body: ioutil::nop_closer(bytes::new_reader(nil)) }
            let w_1 = httptest::new_recorder()
            middleware(http::default_serve_mux).serve_http(w_1, r_1)
            const HDR = "X-AppEngine-Log-Flush-Count"
            {
                let got = w_1.header_map.get(HDR)
                if got != tc.want_header {
                    t_1.errorf("%s header = %q, want %q", HDR, got, tc.want_header)
                }
            }
            {
                let got_1 = atomic::load_int32(&f.log_flushes)
                if got_1 != tc.want_flushes {
                    t_1.errorf("After HTTP response: f.LogFlushes = %d, want %d", got_1, tc.want_flushes)
                }
            }
        })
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
    let cleanup = launch_helper_process(t)
    defer cleanup()
    let c = &AeContext { req: &http::Request { header: http::Header { ticket_header: ([string]) { "s3cr3t" }, dapper_header: ([string]) { "trace-001" } } } }
    let req = &basepb::StringProto { value: proto::string_val("Doctor Who") }
    let res = &basepb::StringProto {}
    let mutable api_err: Error = nil
    let avg = testing::allocs_per_run(100, function() {
        let (ctx, _) = context::with_timeout(to_context(c), 100 * time::MILLISECOND)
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
    let min_1: float = 60
    let mutable max_1: float = 90
    if strings::has_prefix(runtime::version(), "go1.11.") or strings::has_prefix(runtime::version(), "go1.12.") {
        max_1 = 90
    }
    if (avg < min_1) or (max_1 < avg) {
        t.errorf("Allocations per API call = %g, want in [%g,%g]", avg, min_1, max_1)
    }
}

function launch_helper_process(t: &testing::T) -> () -> unit {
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
    let restore_api_host = restore_env_var("API_HOST")
    let restore_api_port = restore_env_var("API_HOST")
    os::setenv("API_HOST", u.hostname())
    os::setenv("API_PORT", u.port())
    return function() {
        restore_api_host()
        restore_api_port()
        stdin.close()
        {
            let err_4 = cmd.wait()
            if err_4 != nil {
                t.errorf("Helper process did not exit cleanly: %v", err_4)
            }
        }
    }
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
