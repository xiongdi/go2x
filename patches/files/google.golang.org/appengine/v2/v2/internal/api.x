// Copyright 2011 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

module internal

import bytes
import context
import errors
import fmt
import io
import io.ioutil
import net
import net.http
import net.url
import os
import runtime
import strconv
import sync.atomic
import time
import "github.com/golang/protobuf/proto"
import "google.golang.org/appengine/v2/internal/remote_api" as remotepb

const API_PATH = "/rpc_http"

// Incoming headers.
let mutable ticket_header = http::canonical_header_key("X-AppEngine-API-Ticket")
let dapper_header = http::canonical_header_key("X-Google-DapperTraceInfo")
let trace_header = http::canonical_header_key("X-Cloud-Trace-Context")
let cur_namespace_header = http::canonical_header_key("X-AppEngine-Current-Namespace")
let user_ip_header = http::canonical_header_key("X-AppEngine-User-IP")
let remote_addr_header = http::canonical_header_key("X-AppEngine-Remote-Addr")
let dev_request_id_header = http::canonical_header_key("X-Appengine-Dev-Request-Id")
// Outgoing headers.
let api_endpoint_header = http::canonical_header_key("X-Google-RPC-Service-Endpoint")
let api_endpoint_header_value = ([string]) { "app-engine-apis" }
let api_method_header = http::canonical_header_key("X-Google-RPC-Service-Method")
let api_method_header_value = ([string]) { "/VMRemoteAPI.CallRemoteAPI" }
let api_deadline_header = http::canonical_header_key("X-Google-RPC-Service-Deadline")
let api_content_type = http::canonical_header_key("Content-Type")
let api_content_type_value = ([string]) { "application/octet-stream" }
let log_flush_header = http::canonical_header_key("X-AppEngine-Log-Flush-Count")
let api_http_client = &http::Client { transport: &http::Transport { proxy: http::proxy_from_environment, dial: limit_dial, max_idle_conns: 1000, max_idle_conns_per_host: 10000, idle_conn_timeout: 90 * time::SECOND } }
let mutable log_stream: io::Writer = os::stderr
let mutable time_now: () -> time::Time = time::now

function api_url(ctx: context::Context) -> &url::URL {
    let (mutable host, mutable port) = ("appengine.googleapis.internal", "10001")
    {
        let h = os::getenv("API_HOST")
        if h != "" {
            host = h
        }
    }
    {
        let host_override = ctx.value(api_host_override_key)
        if host_override != nil {
            host = assert_as<string>(host_override)
        }
    }
    {
        let p = os::getenv("API_PORT")
        if p != "" {
            port = p
        }
    }
    {
        let port_override = ctx.value(api_port_override_key)
        if port_override != nil {
            port = assert_as<string>(port_override)
        }
    }
    return &url::URL { scheme: "http", host: host + ":" + port, path: API_PATH }
}

// Middleware wraps an http handler so that it can make GAE API calls
export function middleware(next: http::Handler) -> http::Handler {
    return handle_http_middleware(execute_request_safely_middleware(next))
}

function handle_http_middleware(next: http::Handler) -> http::Handler {
    return (function(w: http::ResponseWriter, mutable r: &http::Request) {
        let mutable c = &AeContext { req: r, out_header: w.header() }
        r = r.with_context(with_context_1(r.context(), c))
        c.req = r
        {
            let mutable addr = r.header.get(user_ip_header)
            if addr != "" {
                r.remote_addr = addr
            } else {
                {
                    addr = r.header.get(remote_addr_header)
                    if addr != "" {
                        r.remote_addr = addr
                    } else {
                        r.remote_addr = "127.0.0.1"
                    }
                }
            }
        }
        {
            let (_, _, err) = net::split_host_port(r.remote_addr)
            if err != nil {
                r.remote_addr = net::join_host_port(r.remote_addr, "80")
            }
        }
        next.serve_http(c, r)
        c.out_header = nil
        if c.out_code != 0 {
            w.write_header(c.out_code)
        }
        if c.out_body != nil {
            w.write(c.out_body)
        }
    } as http::HandlerFunc)
}

function execute_request_safely_middleware(next: http::Handler) -> http::Handler {
    return (function(w: http::ResponseWriter, r: &http::Request) {
        defer function() {
            {
                let x = recover()
                if x != nil {
                    let mutable c = assert_as<&AeContext>(w)
                    logf_1(c, 4, "%s", render_panic(x))
                    c.out_code = 500
                }
            }
        }()
        next.serve_http(w, r)
    } as http::HandlerFunc)
}

function render_panic(x: any) -> string {
    let mutable buf = ([byte])::with_length(16 << 10)
    buf = buf[..<runtime::stack(buf, false)]
    const SKIP_START = "internal.render_panic"
    const SKIP_FRAMES = 2
    let start = bytes::index(buf, (SKIP_START as [byte]))
    let mutable p = start
    {
        let mutable i = 0
        while (i < (SKIP_FRAMES * 2)) and ((p + 1) < buf.length()) {
            p = bytes::index_byte(buf[p + 1..], '\n') + p + 1
            if p < 0 {
                break
            }
            i += 1
        }
    }
    if (start >= 0) and (p >= 0) {
        buf[start..].copy_from(buf[p + 1..])
        buf = buf[..<buf.length() - ((p + 1) - start)]
    }
    let head = fmt::sprintf("panic: %v\n\n", x)
    if head.length() > buf.length() {
        return head
    }
    buf[head.length()..].copy_from(buf)
    buf.copy_from(head)
    return (buf as string)
}

// aeContext represents the context of an in-flight HTTP request.
// It implements the appengine.Context and http.ResponseWriter interfaces.
struct AeContext {
    req: &http::Request,
    out_code: integer,
    out_header: http::Header,
    out_body: [byte],
}

let mutable context_key = "holds a *context"

// jointContext joins two contexts in a superficial way.
// It takes values and timeouts from a base context, and only values from another context.
struct JointContext {
    base: context::Context,
    values_only: context::Context,
}

export function (c: JointContext).deadline() -> (time::Time, boolean) {
    return c.base.deadline()
}

export function (c: JointContext).done() -> Channel<struct {}> {
    return c.base.done()
}

export function (c: JointContext).err() -> Error {
    return c.base.err()
}

export function (c: JointContext).value(key: any) -> any {
    {
        let val = c.base.value(key)
        if val != nil {
            return val
        }
    }
    return c.values_only.value(key)
}

// fromContext returns the App Engine context or nil if ctx is not
// derived from an App Engine context.
function from_context(ctx: context::Context) -> &AeContext {
    let (c, _) = try_as<&AeContext>(ctx.value(&context_key))
    return c
}

function with_context_1(parent: context::Context, c: &AeContext) -> context::Context {
    let mutable ctx = context::with_value(parent, &context_key, c)
    {
        let ns = c.req.header.get(cur_namespace_header)
        if ns != "" {
            ctx = with_namespace(ctx, ns)
        }
    }
    return ctx
}

function to_context(c: &AeContext) -> context::Context {
    return with_context_1(context::background(), c)
}

export function incoming_headers(ctx: context::Context) -> http::Header {
    {
        let c = from_context(ctx)
        if c != nil {
            return c.req.header
        }
    }
    return nil
}

export function req_context(req: &http::Request) -> context::Context {
    return req.context()
}

export function with_context(parent: context::Context, req: &http::Request) -> context::Context {
    return JointContext { base: parent, values_only: req.context() }
}

// RegisterTestRequest registers the HTTP request req for testing, such that
// any API calls are sent to the provided URL.
// It should only be used by test code or test helpers like aetest.
export function register_test_request(req: &http::Request, api_url_1: &url::URL, app_id_2: string) -> &http::Request {
    let mutable ctx = req.context()
    ctx = with_api_host_override(ctx, api_url_1.hostname())
    ctx = with_api_port_override(ctx, api_url_1.port())
    ctx = with_app_id_override(ctx, app_id_2)
    let mutable c = &AeContext { req: req }
    c.req = req.with_context(with_context_1(ctx, c))
    return c.req
}

let err_timeout = &CallError { detail: "Deadline exceeded", code: (remotepb::RPC_ERROR_CANCELLED as int32), timeout: true }

export function (c: &AeContext).header() -> http::Header {
    return c.out_header
}

// Copied from $GOROOT/src/pkg/net/http/transfer.go. Some response status
// codes do not permit a response body (nor response entity headers such as
// Content-Length, Content-Type, etc).
function body_allowed_for_status(status: integer) -> boolean {
    when {
        ((status >= 100) and (status <= 199)) => {
            return false
        }
        (status == 204) => {
            return false
        }
        (status == 304) => {
            return false
        }
    }
    return true
}

export function (mutable c: &AeContext).write(b: [byte]) -> (integer, Error) {
    if c.out_code == 0 {
        c.write_header(http::STATUS_OK)
    }
    if (b.length() > 0) and not body_allowed_for_status(c.out_code) {
        return (0, http::err_body_not_allowed)
    }
    c.out_body = c.out_body.extend(b)
    return (b.length(), nil)
}

export function (mutable c: &AeContext).write_header(code: integer) {
    if c.out_code != 0 {
        logf_1(c, 3, "WriteHeader called multiple times on request.")
        return
    }
    c.out_code = code
}

function post(ctx: context::Context, body: [byte], timeout: time::Duration) -> ([byte], Error) {
    let mutable b: [byte] = nil
    let mutable err: Error = nil
    function() {
        let api_url_1 = api_url(ctx)
        let hreq = &http::Request { method: "POST", url: api_url_1, header: http::Header { api_endpoint_header: api_endpoint_header_value, api_method_header: api_method_header_value, api_content_type: api_content_type_value, api_deadline_header: ([string]) { strconv::format_float(timeout.seconds(), 'f', -1, 64) } }, body: ioutil::nop_closer(bytes::new_reader(body)), content_length: (body.length() as int64), host: api_url_1.host }
        let c = from_context(ctx)
        if c != nil {
            {
                let info = c.req.header.get(dapper_header)
                if info != "" {
                    hreq.header.set(dapper_header, info)
                }
            }
            {
                let info_1 = c.req.header.get(trace_header)
                if info_1 != "" {
                    hreq.header.set(trace_header, info_1)
                }
            }
        }
        let tr = assert_as<&http::Transport>(api_http_client.transport)
        let timed_out: int32 = 0
        let t = time::after_func(timeout, function() {
            atomic::store_int32(&timed_out, 1)
            tr.cancel_request(hreq)
        })
        defer t.stop()
        defer function() {
            if atomic::load_int32(&timed_out) != 0 {
                err = err_timeout
            }
        }()
        let (hresp, _tmp) = api_http_client.do(hreq)
        err = _tmp
        if err != nil {
            (b, err) = (nil, &CallError { detail: fmt::sprintf("service bridge HTTP failed: %v", err), code: (remotepb::RPC_ERROR_UNKNOWN as int32) })
            return
        }
        defer hresp.body.close()
        let (hresp_body, _tmp_1) = ioutil::read_all(hresp.body)
        err = _tmp_1
        if hresp.status_code != 200 {
            (b, err) = (nil, &CallError { detail: fmt::sprintf("service bridge returned HTTP %d (%q)", hresp.status_code, hresp_body), code: (remotepb::RPC_ERROR_UNKNOWN as int32) })
            return
        }
        if err != nil {
            (b, err) = (nil, &CallError { detail: fmt::sprintf("service bridge response bad: %v", err), code: (remotepb::RPC_ERROR_UNKNOWN as int32) })
            return
        }
        (b, err) = (hresp_body, nil)
        return
    }()
    return (b, err)
}

export function call(ctx: context::Context, service: string, method: string, in: proto::Message, out: proto::Message) -> Error {
    {
        let ns = namespace_from_context(ctx)
        if ns != "" {
            {
                let (fn, ok) = namespace_mods[service]
                if ok {
                    fn(in, ns)
                }
            }
        }
    }
    {
        let (f, ctx_1, ok_1) = call_override_from_context(ctx)
        if ok_1 {
            return f(ctx_1, service, method, in, out)
        }
    }
    wait race {
        ctx.done().receive() => {
            return ctx.err()
        }
        _ => {
        }
    }
    let c = from_context(ctx)
    {
        let t = transaction_from_context_1(ctx)
        if t != nil {
            if t.finished {
                return errors::new("transaction context has expired")
            }
            apply_transaction(in, &t.transaction)
        }
    }
    let mutable timeout = 60 * time::SECOND
    {
        let (deadline, ok_2) = ctx.deadline()
        if ok_2 {
            timeout = deadline.sub(time::now())
        }
    }
    let (data, mutable err) = proto::marshal(in)
    if err != nil {
        return err
    }
    let mutable ticket = ""
    if c != nil {
        ticket = c.req.header.get(ticket_header)
        {
            let dri = c.req.header.get(dev_request_id_header)
            if is_dev_app_server() and (dri != "") {
                ticket = dri
            }
        }
    }
    let req = &remotepb::Request { service_name: &service, method: &method, request: data, request_id: &ticket }
    let (hreq_body, _tmp) = proto::marshal(req)
    err = _tmp
    if err != nil {
        return err
    }
    let (hresp_body, _tmp_1) = post(ctx, hreq_body, timeout)
    err = _tmp_1
    if err != nil {
        return err
    }
    let res = &remotepb::Response {}
    {
        let mutable err_1 = proto::unmarshal(hresp_body, res)
        if err_1 != nil {
            return err_1
        }
    }
    if res.rpc_error != nil {
        let mutable ce = &CallError { detail: res.rpc_error.get_detail(), code: *res.rpc_error.code }
        when (ce.code as remotepb::RpcError_ErrorCode) is {
            remotepb::RPC_ERROR_CANCELLED | remotepb::RPC_ERROR_DEADLINE_EXCEEDED => {
                ce.timeout = true
            }
        }
        return ce
    }
    if res.application_error != nil {
        return &APIError { service: *req.service_name, detail: res.application_error.get_detail(), code: *res.application_error.code }
    }
    if (res.exception != nil) or (res.java_exception != nil) {
        return &CallError { detail: "service bridge returned exception", code: (remotepb::RPC_ERROR_UNKNOWN as int32) }
    }
    return proto::unmarshal(res.response, out)
}

export function (c: &AeContext).request() -> &http::Request {
    return c.req
}

export function context_for_testing(req: &http::Request) -> context::Context {
    return to_context(&AeContext { req: req })
}
