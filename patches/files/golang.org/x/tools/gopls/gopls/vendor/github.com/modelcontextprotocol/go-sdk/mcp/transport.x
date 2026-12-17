// Copyright 2025 The Go MCP SDK Authors. All rights reserved.
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file.

module mcp

import context
import encoding.json
import errors
import fmt
import io
import log.slog
import net
import os
import sync
import time
import "github.com/modelcontextprotocol/go-sdk/internal/json" as internaljson
import "github.com/modelcontextprotocol/go-sdk/internal/jsonrpc2"
import "github.com/modelcontextprotocol/go-sdk/internal/mcpgodebug"
import "github.com/modelcontextprotocol/go-sdk/jsonrpc"

// notifyCancellationTimeout bounds the cancellation notification we send to
// the peer when the caller's context is cancelled. The notification is
// best-effort: a degraded connection (e.g. an OAuth flow that has been
// abandoned) must not be able to block the caller's return path or
// re-trigger expensive recovery on its behalf. See issue #882.
const NOTIFY_CANCELLATION_TIMEOUT = 5 * time::SECOND

// blockingcancelnotify, when set to "1" via MCPGODEBUG, restores the previous
// behavior of blocking the caller's return on delivery of the best-effort
// notifications/cancelled message (up to notifyCancellationTimeout). By
// default, the call is retired immediately and the notification is sent
// asynchronously so the caller returns as soon as its context is cancelled.
let blockingcancelnotify = mcpgodebug::value("blockingcancelnotify")

// ErrConnectionClosed is returned when sending a message to a connection that
// is closed or in the process of closing.
export let err_connection_closed = errors::new("connection closed")

// ErrSessionMissing is returned when the session is known to not be present on
// the server.
export let err_session_missing = errors::new("session not found")

// A Transport is used to create a bidirectional connection between MCP client
// and server.
//
// Transports should be used for at most one call to [Server.Connect] or
// [Client.Connect].
export interface Transport {
    function connect(ctx: context::Context) -> (Connection, Error)
}

// ProtocolVersionSupporter is an optional capability that a [Transport] may
// implement to declare which MCP protocol versions it can serve.
//
// [Server.Connect] consults this interface to filter the
// list of versions advertised in server/discover responses. Transports that
// do not implement this interface are assumed to support every protocol
// version known to the SDK.
export interface ProtocolVersionSupporter {
    function supports_protocol_version(version: string) -> boolean
}

// A Connection is a logical bidirectional JSON-RPC connection.
export interface Connection {
    function read(context::Context) -> (jsonrpc::Message, Error)
    function write(context::Context, jsonrpc::Message) -> Error
    function close() -> Error
    function session_id() -> string
}

// A ClientConnection is a [Connection] that is specific to the MCP client.
//
// If client connections implement this interface, they may receive information
// about changes to the client session.
//
// TODO: should this interface be exported?
interface ClientConnection extends Connection {
    private function client_session_updated(ClientSessionState)
}

// A serverConnection is a Connection that is specific to the MCP server.
//
// If server connections implement this interface, they receive information
// about changes to the server session.
//
// TODO: should this interface be exported?
interface ServerConnection extends Connection {
    private function server_session_updated(ServerSessionState)
}

// DefaultMaxLineLength is the default maximum number of bytes buffered while
// decoding a single inbound JSON-RPC frame.
export const DEFAULT_MAX_LINE_LENGTH = 16 * 1024 * 1024

// A StdioTransport is a [Transport] that communicates over stdin/stdout using
// newline-delimited JSON.
export struct StdioTransport {
    export max_line_length: integer `json:"MaxLineLength" xml:"MaxLineLength,xdefault"`,
}

// Connect implements the [Transport] interface.
export function (t: &StdioTransport).connect(_: context::Context) -> (Connection, Error) {
    return (new_io_conn_limited(Rwc { rc: os::stdin, wc: NopCloserWriter { Writer: os::stdout } }, t.max_line_length), nil)
}

// nopCloserWriter is an io.WriteCloser with a trivial Close method.
struct NopCloserWriter {
    export io::Writer,
}

export function (self_recv: NopCloserWriter).close() -> Error {
    return nil
}

// An IOTransport is a [Transport] that communicates over separate
// io.ReadCloser and io.WriteCloser using newline-delimited JSON.
export struct IOTransport {
    export reader: io::ReadCloser `json:"Reader" xml:"Reader,xdefault"`,
    export writer: io::WriteCloser `json:"Writer" xml:"Writer,xdefault"`,
    export max_line_length: integer `json:"MaxLineLength" xml:"MaxLineLength,xdefault"`,
}

// Connect implements the [Transport] interface.
export function (t: &IOTransport).connect(_: context::Context) -> (Connection, Error) {
    return (new_io_conn_limited(Rwc { rc: t.reader, wc: t.writer }, t.max_line_length), nil)
}

// An InMemoryTransport is a [Transport] that communicates over an in-memory
// network connection, using newline-delimited JSON.
//
// InMemoryTransports should be constructed using [NewInMemoryTransports],
// which returns two transports connected to each other.
export struct InMemoryTransport {
    rwc: io::ReadWriteCloser,
}

// Connect implements the [Transport] interface.
export function (t: &InMemoryTransport).connect(_: context::Context) -> (Connection, Error) {
    return (new_io_conn(t.rwc), nil)
}

// NewInMemoryTransports returns two [InMemoryTransport] objects that connect
// to each other.
//
// The resulting transports are symmetrical: use either to connect to a server,
// and then the other to connect to a client. Servers must be connected before
// clients, as the client initializes the MCP session during connection.
export function new_in_memory_transports() -> (&InMemoryTransport, &InMemoryTransport) {
    let (c1, c2) = net::pipe()
    return (&InMemoryTransport { rwc: c1 }, &InMemoryTransport { rwc: c2 })
}

interface Binder<T: Handler, State> {
    private function bind(Connection, &jsonrpc2::Connection, State, () -> unit) -> T
    private function disconnect(T)
}

interface Handler {
    private function handle_1(ctx: context::Context, req: &jsonrpc::Request) -> (any, Error)
}

// connect wires a transport to a binder. logger must be non-nil; it receives
// jsonrpc2 internal errors that would otherwise be dropped (see #218).
function connect<H: Handler, State>(ctx: context::Context, t: Transport, b: Binder<H, State>, s: State, on_close: () -> unit, logger: &slog::Logger) -> (H, Error) {
    let zero: H = H::zero()
    let (mcp_conn, err) = t.connect(ctx)
    if err != nil {
        return (zero, err)
    }
    let (reader, writer) = ((mcp_conn as jsonrpc2::Reader), (mcp_conn as jsonrpc2::Writer))
    let mutable h: H = H::zero()
    let mutable preempter = Canceller { logger: logger }
    let bind = function(conn: &jsonrpc2::Connection) -> jsonrpc2::Handler {
        h = b.bind(mcp_conn, conn, s, on_close)
        preempter.conn = conn
        return (h.handle_1 as jsonrpc2::HandlerFunc)
    }
    let mutable propagate_cancellation: boolean = false
    {
        let (cp, ok) = try_as<CancellationPropagator>(mcp_conn)
        if ok {
            propagate_cancellation = cp.propagate_cancellation()
        }
    }
    _ = jsonrpc2::new_connection(ctx, jsonrpc2::ConnectionConfig { reader: reader, writer: writer, closer: mcp_conn, bind: bind, preempter: &preempter, on_done: function() {
        b.disconnect(h)
    }, on_internal_error: function(err_1: Error) {
        logger.error("jsonrpc2 internal error", "error", err_1)
    }, on_response_write_error: function(req: &jsonrpc2::Request, err_2: Error) {
        logger.warn("failed to write response", "method", req.method, "id", req.id.raw(), "error", err_2)
    }, propagate_cancellation: propagate_cancellation })
    assert(preempter.conn != nil, "unbound preempter")
    return (h, nil)
}

// cancellationPropagator is an optional interface implemented by a
// [Connection] whose own lifecycle should propagate cancellation into request
// handler contexts. The default jsonrpc2 behavior is to suppress propagation;
// transports that bind a connection to a single short-lived carrier (such as
// a one-shot HTTP request) should return true here so that handlers unwind
// when the carrier observes the peer going away.
interface CancellationPropagator {
    private function propagate_cancellation() -> boolean
}

// A canceller is a jsonrpc2.Preempter that cancels in-flight requests on MCP
// cancelled notifications. A connection that implements
// [jsonrpc2.ResponseDropper] can then drop the cancelled request's response,
// as the spec requires.
struct Canceller {
    conn: &jsonrpc2::Connection,
    logger: &slog::Logger,
}

// Preempt implements [jsonrpc2.Preempter].
export function (c: &Canceller).preempt(ctx: context::Context, req: &jsonrpc::Request) -> (any, Error) {
    if req.method == NOTIFICATION_CANCELLED {
        let params: CancelledParams = CancelledParams {}
        {
            let err_1 = internaljson::unmarshal_use_number(req.params, &params)
            if err_1 != nil {
                return (nil, err_1)
            }
        }
        let (id, err_2) = jsonrpc2::make_id(params.request_id)
        if err_2 != nil {
            return (nil, err_2)
        }
        c.logger.debug("request cancelled by the peer", "id", id.raw(), "reason", params.reason)
        c.conn.cancel_from_peer(id, &PeerCancelledError { reason: params.reason })
    }
    return (nil, jsonrpc2::err_not_handled)
}

// A peerCancelledError is the cause a request's context carries once the peer
// has sent a cancelled notification for it: [context.Cause] returns it to the
// handler with the reason the peer gave, and it unwraps to [context.Canceled]
// so that [errors.Is] keeps classifying the cancellation as one.
struct PeerCancelledError {
    reason: string,
}

export function (e: &PeerCancelledError).error() -> string {
    if e.reason == "" {
        return "request cancelled by the peer"
    }
    return "request cancelled by the peer: " + e.reason
}

export function (e: &PeerCancelledError).unwrap() -> Error {
    return context::canceled
}

// call executes and awaits a jsonrpc2 call on the given connection,
// translating errors into the mcp domain.
function call(ctx: context::Context, conn: &jsonrpc2::Connection, method: string, params: Params, result: Result) -> Error {
    let call_1 = conn.call(ctx, method, params)
    let err = call_1.await(ctx, result)
    when {
        (err == nil) => {
            return nil
        }
        errors::is(err, jsonrpc2::err_conn_closing) => {
            {
                let cause = without_closing_errors(err)
                if cause != nil {
                    return fmt::errorf("%w: calling %q: %w", err_connection_closed, method, cause)
                }
            }
            return fmt::errorf("%w: calling %q", err_connection_closed, method)
        }
        (ctx.err() != nil) => {
            if blockingcancelnotify == "1" {
                let err_1 = cancel_call(ctx, conn, call_1)
                return errors::join(ctx.err(), err_1)
            }
            conn.retire(call_1, ctx.err())
            concurrently { function() {
                let (notify_ctx, stop) = context::with_timeout(context::without_cancel(ctx), NOTIFY_CANCELLATION_TIMEOUT)
                defer stop()
                _ = conn.notify(notify_ctx, NOTIFICATION_CANCELLED, &CancelledParams { reason: ctx.err().error(), request_id: call_1.id().raw() })
            }() }
            return ctx.err()
        }
        (err != nil) => {
            return fmt::errorf("calling %q: %w", method, err)
        }
    }
    return nil
}

// withoutClosingErrors returns err with jsonrpc2.ErrConnClosing removed from
// its tree, or nil if nothing else is left. That error is internal: wrapping it
// would expose its code.
function without_closing_errors(err: Error) -> Error {
    if not errors::is(err, jsonrpc2::err_conn_closing) {
        return err
    }
    when err is {
        interface { function unwrap() -> [Error] } as err_1 => {
            let mutable causes: [Error] = nil
            for child in err_1.unwrap() {
                {
                    let cause = without_closing_errors(child)
                    if cause != nil {
                        causes = causes.appending(cause)
                    }
                }
            }
            return errors::join(causes...)
        }
        interface { function unwrap() -> Error } as err_1 => {
            return without_closing_errors(err_1.unwrap())
        }
        _ => {
            return nil
        }
    }
}

// cancelCall sends a "notifications/cancelled" notification for call and eagerly
// retires it from conn.
//
// By default, the jsonrpc2 library waits for graceful shutdown when the
// connection is closed, meaning it expects all outgoing and incoming requests
// to complete. However, for MCP this expectation is unrealistic, and can lead
// to hanging shutdown. For example, if a streamable client is killed, the
// server will not be able to detect this event, except via keepalive pings (if
// they are configured), and so outgoing calls may hang indefinitely.
//
// Therefore, we choose to eagerly retire calls, removing them from the
// outgoingCalls map, when the caller context is cancelled: if the caller will
// never receive the response, there's no need to track it.
function cancel_call(ctx: context::Context, conn: &jsonrpc2::Connection, call_1: &jsonrpc2::AsyncCall) -> Error {
    let (notify_ctx, cancel_notify) = context::with_timeout(context::without_cancel(ctx), NOTIFY_CANCELLATION_TIMEOUT)
    defer cancel_notify()
    let err = conn.notify(notify_ctx, NOTIFICATION_CANCELLED, &CancelledParams { reason: ctx.err().error(), request_id: call_1.id().raw() })
    conn.retire(call_1, ctx.err())
    return err
}

// A LoggingTransport is a [Transport] that delegates to another transport,
// writing RPC logs to an io.Writer.
export struct LoggingTransport {
    export transport: Transport `json:"Transport" xml:"Transport,xdefault"`,
    export writer: io::Writer `json:"Writer" xml:"Writer,xdefault"`,
}

// Connect connects the underlying transport, returning a [Connection] that writes
// logs to the configured destination.
export function (t: &LoggingTransport).connect(ctx: context::Context) -> (Connection, Error) {
    let (delegate, err) = t.transport.connect(ctx)
    if err != nil {
        return (nil, err)
    }
    return (&LoggingConn { delegate: delegate, w: t.writer }, nil)
}

struct LoggingConn {
    delegate: Connection,
    mu: sync::Mutex,
    w: io::Writer,
}

export function (c: &LoggingConn).session_id() -> string {
    return c.delegate.session_id()
}

// Read is a stream middleware that logs incoming messages.
export function (s: &LoggingConn).read(ctx: context::Context) -> (jsonrpc::Message, Error) {
    let (msg, err) = s.delegate.read(ctx)
    if err != nil {
        s.mu.lock()
        fmt::fprintf(s.w, "read error: %v\n", err)
        s.mu.unlock()
    } else {
        let (data, err_1) = jsonrpc2::encode_message(msg)
        s.mu.lock()
        if err_1 != nil {
            fmt::fprintf(s.w, "LoggingTransport: failed to marshal: %v", err_1)
        }
        fmt::fprintf(s.w, "read: %s\n", (data as string))
        s.mu.unlock()
    }
    return (msg, err)
}

// Write is a stream middleware that logs outgoing messages.
export function (s: &LoggingConn).write(ctx: context::Context, msg: jsonrpc::Message) -> Error {
    let err = s.delegate.write(ctx, msg)
    if err != nil {
        s.mu.lock()
        fmt::fprintf(s.w, "write error: %v\n", err)
        s.mu.unlock()
    } else {
        let (data, err_1) = jsonrpc2::encode_message(msg)
        s.mu.lock()
        if err_1 != nil {
            fmt::fprintf(s.w, "LoggingTransport: failed to marshal: %v", err_1)
        }
        fmt::fprintf(s.w, "write: %s\n", (data as string))
        s.mu.unlock()
    }
    return err
}

// DropResponse implements [jsonrpc2.ResponseDropper] by forwarding to the
// delegate: the connection asks its writer for the interface, so a wrapper
// without it would keep the delegate from learning that a call was cancelled.
export function (s: &LoggingConn).drop_response(id: jsonrpc::ID) {
    {
        let (dropper, ok) = try_as<jsonrpc2::ResponseDropper>(s.delegate)
        if ok {
            dropper.drop_response(id)
        }
    }
}

export function (s: &LoggingConn).close() -> Error {
    return s.delegate.close()
}

// The methods below forward the optional connection interfaces to the
// delegate. Client and server sessions look these up with a type assertion on
// the connection, so without them wrapping a transport in a LoggingTransport
// would silently change its behavior.
let _: ClientConnection = (nil as (&LoggingConn))
let _: ServerConnection = (nil as (&LoggingConn))
let _: CancellationPropagator = (nil as (&LoggingConn))
let _: jsonrpc2::ResponseDropper = (nil as (&LoggingConn))

function (s: &LoggingConn).client_session_updated(state: ClientSessionState) {
    {
        let (c, ok) = try_as<ClientConnection>(s.delegate)
        if ok {
            c.client_session_updated(state)
        }
    }
}

// serverSessionUpdated forwards to the delegate, whose behavior may depend on
// the negotiated protocol version (see [ioConn.DropResponse]).
function (s: &LoggingConn).server_session_updated(state: ServerSessionState) {
    {
        let (c, ok) = try_as<ServerConnection>(s.delegate)
        if ok {
            c.server_session_updated(state)
        }
    }
}

function (s: &LoggingConn).propagate_cancellation() -> boolean {
    let (cp, ok) = try_as<CancellationPropagator>(s.delegate)
    return ok and cp.propagate_cancellation()
}

// A rwc binds an io.ReadCloser and io.WriteCloser together to create an
// io.ReadWriteCloser.
struct Rwc {
    rc: io::ReadCloser,
    wc: io::WriteCloser,
}

export function (r: Rwc).read(p: [byte]) -> (integer, Error) {
    return r.rc.read(p)
}

export function (r: Rwc).write(p: [byte]) -> (integer, Error) {
    return r.wc.write(p)
}

export function (r: Rwc).close() -> Error {
    let rc_err = r.rc.close()
    let mutable wc_err: Error = nil
    if r.wc != nil {
        wc_err = r.wc.close()
    }
    return errors::join(rc_err, wc_err)
}

// An ioConn is a transport that delimits messages with newlines across
// a bidirectional stream, and supports jsonrpc.2 message batching.
//
// See https://github.com/ndjson/ndjson-spec for discussion of newline
// delimited JSON.
//
// See [msgBatch] for more discussion of message batching.
struct IoConn {
    session_mu: sync::Mutex,
    protocol_version: string,
    dropped: {jsonrpc2::ID: boolean},
    write_mu: Channel<struct {}>,
    rwc: io::ReadWriteCloser,
    incoming: Channel<MsgOrErr>,
    outgoing_batch: [jsonrpc::Message],
    queue: [jsonrpc::Message],
    batch_mu: sync::Mutex,
    batches: {jsonrpc2::ID: &MsgBatch},
    close_once: sync::Once,
    closed: Channel<struct {}>,
    close_err: Error,
}

struct MsgOrErr {
    msg: json::RawMessage,
    err: Error,
}

function new_io_conn(rwc: io::ReadWriteCloser) -> &IoConn {
    return new_io_conn_limited(rwc, DEFAULT_MAX_LINE_LENGTH)
}

// newIOConnLimited builds an [ioConn] over rwc that bounds the number of bytes
// buffered while decoding a single inbound JSON-RPC frame to maxLineLength.
// maxLineLength == 0 selects [DefaultMaxLineLength], a negative value means no cap.
function new_io_conn_limited(rwc: io::ReadWriteCloser, max_line_length: integer) -> &IoConn {
    let mutable limit = max_line_length
    if limit == 0 {
        limit = DEFAULT_MAX_LINE_LENGTH
    }
    let mutable incoming = Channel<MsgOrErr>::new()
    let closed = Channel<struct {}>::new()
    concurrently { function() {
        let mutable reader: io::Reader = rwc
        let mutable limiter: &FrameLimitReader = nil
        if limit > 0 {
            limiter = &FrameLimitReader { r: rwc, limit: (limit as int64) }
            reader = limiter
        }
        let dec = json::new_decoder(reader)
        loop {
            let raw: json::RawMessage = nil
            let mutable err = dec.decode(&raw)
            if err == nil {
                let tr: [byte; 1] = ([byte; 1])::zero()
                {
                    let (n, read_err) = dec.buffered().read(tr[..])
                    if n > 0 {
                        if (tr[0] != '\n') and (tr[0] != '\r') {
                            err = fmt::errorf("invalid trailing data at the end of stream")
                        }
                    } else if (read_err != nil) and (read_err != io::eof) {
                        err = read_err
                    }
                }
            }
            wait race {
                incoming.send(MsgOrErr { msg: raw, err: err }) => {
                }
                closed.receive() => {
                    return
                }
            }
            if err != nil {
                return
            }
            if limiter != nil {
                limiter.begin_frame(dec.input_offset())
            }
        }
    }() }
    return &IoConn { write_mu: Channel<struct {}>::new(1), rwc: rwc, incoming: incoming, closed: closed }
}

// errFrameTooLarge means that a single inbound JSON-RPC frame exceeded the configured byte
// limit before the value was completely received.
let err_frame_too_large = errors::new("inbound JSON-RPC frame exceeded the configured maximum line length")

// frameLimitReader bounds the number of bytes [json.Decoder] may buffer while
// decoding a single JSON value. Read returns [errFrameTooLarge] once the budget is exhausted.
//
// The decoder reads ahead, so when it finishes a value it may already hold
// bytes of the next one. Those bytes belong to the next frame's budget, which
// therefore starts at the decoder's input offset rather than at the reader's.
struct FrameLimitReader {
    r: io::Reader,
    limit: int64,
    read_field: int64,
    start: int64,
}

export function (mutable r: &FrameLimitReader).read(mutable p: [byte]) -> (integer, Error) {
    let remaining = r.limit - (r.read_field - r.start)
    if remaining <= 0 {
        return (0, err_frame_too_large)
    }
    if (p.length() as int64) > remaining {
        p = p[..<remaining]
    }
    let (n, err) = r.r.read(p)
    r.read_field += (n as int64)
    return (n, err)
}

// beginFrame starts the budget of a frame that begins at offset in r.
function (mutable r: &FrameLimitReader).begin_frame(offset: int64) {
    r.start = offset
}

export function (c: &IoConn).session_id() -> string {
    return ""
}

function (mutable c: &IoConn).server_session_updated(state: ServerSessionState) {
    let mutable protocol_version = state.negotiated_protocol_version
    if protocol_version == "" {
        protocol_version = PROTOCOL_VERSION20250326
    }
    c.session_mu.lock()
    c.protocol_version = protocol_version
    c.session_mu.unlock()
}

// addBatch records a msgBatch for an incoming batch payload.
// It returns an error if batch is malformed, containing previously seen IDs.
//
// See [msgBatch] for more.
function (mutable t: &IoConn).add_batch(batch: &MsgBatch) -> Error {
    t.batch_mu.lock()
    defer t.batch_mu.unlock()
    for (id, _) in batch.unresolved {
        {
            let (_, ok) = t.batches[id]
            if ok {
                return fmt::errorf("%w: batch contains previously seen request %v", jsonrpc2::err_invalid_request, id.raw())
            }
        }
    }
    for (id_1, _) in batch.unresolved {
        if t.batches == nil {
            t.batches = ({jsonrpc2::ID: &MsgBatch})::new()
        }
        t.batches[id_1] = batch
    }
    return nil
}

// DropResponse implements [jsonrpc2.ResponseDropper]: on a session using
// protocol version 2026-07-28 or later, Write discards the response to the
// cancelled call. Sessions on earlier versions keep answering it.
export function (mutable t: &IoConn).drop_response(id: jsonrpc::ID) {
    t.session_mu.lock()
    defer t.session_mu.unlock()
    if t.protocol_version < PROTOCOL_VERSION20260728 {
        return
    }
    if t.dropped == nil {
        t.dropped = ({jsonrpc2::ID: boolean})::new()
    }
    t.dropped[id] = true
}

// takeDropped reports whether the response to the call with the given ID is
// to be discarded (see [ioConn.DropResponse]), and forgets the call.
function (t: &IoConn).take_dropped(id: jsonrpc::ID) -> boolean {
    t.session_mu.lock()
    defer t.session_mu.unlock()
    let dropped = t.dropped[id]
    t.dropped.remove(id)
    return dropped
}

// updateBatch records a response in the message batch tracking the
// corresponding incoming call, if any.
//
// The second result reports whether resp was part of a batch. If this is true,
// the first result is nil if the batch is still incomplete, or the full set of
// batch responses if resp completed the batch.
function (t: &IoConn).update_batch(resp: &jsonrpc::Response) -> ([&jsonrpc::Response], boolean) {
    t.batch_mu.lock()
    defer t.batch_mu.unlock()
    {
        let (mutable batch, ok) = t.batches[resp.id]
        if ok {
            let (idx, ok_1) = batch.unresolved[resp.id]
            if not ok_1 {
                panic("internal error: inconsistent batches")
            }
            batch.responses[idx] = resp
            batch.unresolved.remove(resp.id)
            t.batches.remove(resp.id)
            if batch.unresolved.length() == 0 {
                return (batch.responses, true)
            }
            return (nil, true)
        }
    }
    return (nil, false)
}

// A msgBatch records information about an incoming batch of jsonrpc.2 calls.
//
// The jsonrpc.2 spec (https://www.jsonrpc.org/specification#batch) says:
//
// "The Server should respond with an Array containing the corresponding
// Response objects, after all of the batch Request objects have been
// processed. A Response object SHOULD exist for each Request object, except
// that there SHOULD NOT be any Response objects for notifications. The Server
// MAY process a batch rpc call as a set of concurrent tasks, processing them
// in any order and with any width of parallelism."
//
// Therefore, a msgBatch keeps track of outstanding calls and their responses.
// When there are no unresolved calls, the response payload is sent.
struct MsgBatch {
    unresolved: {jsonrpc2::ID: integer},
    responses: [&jsonrpc::Response],
}

export function (mutable t: &IoConn).read(ctx: context::Context) -> (jsonrpc::Message, Error) {
    wait race {
        ctx.done().receive() => {
            return (nil, ctx.err())
        }
        _ => {
        }
    }
    if t.queue.length() > 0 {
        let next = t.queue[0]
        t.queue = t.queue[1..]
        return (next, nil)
    }
    let mutable raw: json::RawMessage = nil
    wait race {
        ctx.done().receive() => {
            return (nil, ctx.err())
        }
        let v = t.incoming.receive() => {
            if v.err != nil {
                return (nil, v.err)
            }
            raw = v.msg
        }
        t.closed.receive() => {
            return (nil, io::eof)
        }
    }
    let (msgs, batch, err) = read_batch(raw)
    if err != nil {
        return (nil, err)
    }
    let mutable protocol_version: string = ""
    t.session_mu.lock()
    protocol_version = t.protocol_version
    t.session_mu.unlock()
    if batch and (protocol_version >= PROTOCOL_VERSION20250618) {
        return (nil, fmt::errorf("JSON-RPC batching is not supported in %s and later (request version: %s)", PROTOCOL_VERSION20250618, protocol_version))
    }
    t.queue = msgs[1..]
    if batch {
        let mutable resp_batch: &MsgBatch = nil
        for msg in msgs {
            {
                let (req, ok) = try_as<&jsonrpc::Request>(msg)
                if ok and req.is_call() {
                    if resp_batch == nil {
                        resp_batch = &MsgBatch { unresolved: ({jsonrpc2::ID: integer})::new() }
                    }
                    {
                        let (_, ok_1) = resp_batch.unresolved[req.id]
                        if ok_1 {
                            return (nil, fmt::errorf("duplicate message ID %q", req.id))
                        }
                    }
                    resp_batch.unresolved[req.id] = resp_batch.responses.length()
                    resp_batch.responses = resp_batch.responses.appending(nil)
                }
            }
        }
        if resp_batch != nil {
            {
                let err_1 = t.add_batch(resp_batch)
                if err_1 != nil {
                    return (nil, err_1)
                }
            }
        }
    }
    return (msgs[0], err)
}

// readBatch reads batch data, which may be either a single JSON-RPC message,
// or an array of JSON-RPC messages.
function read_batch(data: [byte]) -> ([jsonrpc::Message], boolean, Error) {
    let mutable msgs: [jsonrpc::Message] = nil
    _ = msgs
    let raw_batch: [json::RawMessage] = nil
    {
        let err = internaljson::unmarshal(data, &raw_batch)
        if err == nil {
            if raw_batch.length() == 0 {
                return (nil, true, fmt::errorf("empty batch"))
            }
            for raw in raw_batch {
                let (msg, err_1) = jsonrpc2::decode_message(raw)
                if err_1 != nil {
                    return (nil, true, err_1)
                }
                msgs = msgs.appending(msg)
            }
            return (msgs, true, nil)
        }
    }
    let (msg_1, err_2) = jsonrpc2::decode_message(data)
    return (([jsonrpc::Message]) { msg_1 }, false, err_2)
}

export function (mutable t: &IoConn).write(ctx: context::Context, msg: jsonrpc::Message) -> Error {
    wait race {
        ctx.done().receive() => {
            return ctx.err()
        }
        _ => {
        }
    }
    wait race {
        t.write_mu.send(struct {} {}) => {
        }
        ctx.done().receive() => {
            return ctx.err()
        }
    }
    defer function() {
        t.write_mu.receive()
    }()
    {
        let (resp, ok) = try_as<&jsonrpc::Response>(msg)
        if ok {
            if t.take_dropped(resp.id) {
                return nil
            }
            {
                let (batch, ok_1) = t.update_batch(resp)
                if ok_1 {
                    if batch.length() > 0 {
                        let (mutable data, mutable err) = marshal_messages(batch)
                        if err != nil {
                            return err
                        }
                        data = data.appending('\n')
                        (_, err) = t.rwc.write(data)
                        return err
                    }
                    return nil
                }
            }
        } else if t.outgoing_batch.length() < t.outgoing_batch.capacity() {
            t.outgoing_batch = t.outgoing_batch.appending(msg)
            if t.outgoing_batch.length() == t.outgoing_batch.capacity() {
                let (mutable data_1, mutable err_1) = marshal_messages(t.outgoing_batch)
                t.outgoing_batch = t.outgoing_batch[..<0]
                if err_1 != nil {
                    return err_1
                }
                data_1 = data_1.appending('\n')
                (_, err_1) = t.rwc.write(data_1)
                return err_1
            }
            return nil
        }
    }
    let (mutable data_2, mutable err_2) = jsonrpc2::encode_message(msg)
    if err_2 != nil {
        return fmt::errorf("marshaling message: %v", err_2)
    }
    data_2 = data_2.appending('\n')
    (_, err_2) = t.rwc.write(data_2)
    return err_2
}

export function (mutable t: &IoConn).close() -> Error {
    t.close_once.do(function() {
        t.close_err = t.rwc.close()
        close(t.closed)
    })
    return t.close_err
}

function marshal_messages<T: jsonrpc::Message>(msgs: [T]) -> ([byte], Error) {
    let mutable raw_msgs: [json::RawMessage] = nil
    for msg in msgs {
        let (raw, err) = jsonrpc2::encode_message(msg)
        if err != nil {
            return (nil, fmt::errorf("encoding batch message: %w", err))
        }
        raw_msgs = raw_msgs.appending(raw)
    }
    return json::marshal(raw_msgs)
}
