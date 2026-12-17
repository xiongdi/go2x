// Copyright 2025 The Go MCP SDK Authors. All rights reserved.
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file.

module mcp

import bytes
import context
import crypto.rand
import encoding.base64
import encoding.gob
import encoding.json
import errors
import fmt
import iter
import log.slog
import maps
import net.url
import path.filepath
import reflect
import slices
import sync
import sync.atomic
import time
import "github.com/google/jsonschema-go/jsonschema"
import "github.com/modelcontextprotocol/go-sdk/internal/json" as internaljson
import "github.com/modelcontextprotocol/go-sdk/internal/jsonrpc2"
import "github.com/modelcontextprotocol/go-sdk/internal/mcpgodebug"
import "github.com/modelcontextprotocol/go-sdk/internal/util"
import "github.com/modelcontextprotocol/go-sdk/jsonrpc"
import "github.com/yosida95/uritemplate/v3"

// demotesessionlifecyclelog, when set to "1" via MCPGODEBUG, demotes routine
// session bookkeeping records ("server connecting", "server session
// connected", "server session disconnected", "session initialized", "client
// log level set") from info to debug. On stateless streamable HTTP a session
// is minted per request, so these fire constantly and drown out the server's
// own logs (#1204). It is gated behind MCPGODEBUG because demoting them
// changes log output that existing users may rely on.
let demotesessionlifecyclelog = mcpgodebug::value("demotesessionlifecyclelog")

// logSessionLifecycle logs a routine session bookkeeping record at debug when
// MCPGODEBUG=demotesessionlifecyclelog=1, and at info (the historical level)
// otherwise.
function log_session_lifecycle(l: &slog::Logger, msg: string, args: [any]...) {
    if demotesessionlifecyclelog == "1" {
        l.debug(msg, args...)
        return
    }
    l.info(msg, args...)
}

// DefaultPageSize is the default for [ServerOptions.PageSize].
export const DEFAULT_PAGE_SIZE = 1000

// A Server is an instance of an MCP server.
//
// Servers expose server-side MCP features, which can serve one or more MCP
// sessions by using [Server.Run].
export struct Server {
    impl: &Implementation,
    opts: ServerOptions,
    protocol_versions: [string],
    mu: sync::Mutex,
    prompts: &FeatureSet<&ServerPrompt>,
    tools: &FeatureSet<&ServerTool>,
    resources: &FeatureSet<&ServerResource>,
    resource_templates: &FeatureSet<&ServerResourceTemplate>,
    sessions_field: [&ServerSession],
    sending_method_handler: MethodHandler,
    receiving_method_handler: MethodHandler,
    tool_change_subscriptions: {&ServerSession: [jsonrpc::ID]},
    prompt_change_subscriptions: {&ServerSession: [jsonrpc::ID]},
    resource_change_subscriptions: {&ServerSession: [jsonrpc::ID]},
    resource_subscriptions: {string: {&ServerSession: [jsonrpc::ID]}},
    pending_notifications: {string: &time::Timer},
    receive_methods: {string: MethodInfo},
}

// ServerOptions is used to configure behavior of the server.
export struct ServerOptions {
    export instructions: string `json:"Instructions" xml:"Instructions,xdefault"`,
    export logger: &slog::Logger `json:"Logger" xml:"Logger,xdefault"`,
    export initialized_handler: (context::Context, &InitializedRequest) -> unit `json:"InitializedHandler" xml:"InitializedHandler,xdefault"`,
    export page_size: integer `json:"PageSize" xml:"PageSize,xdefault"`,
    export roots_list_changed_handler: (context::Context, &RootsListChangedRequest) -> unit `json:"RootsListChangedHandler" xml:"RootsListChangedHandler,xdefault"`,
    export progress_notification_handler: (context::Context, &ProgressNotificationServerRequest) -> unit `json:"ProgressNotificationHandler" xml:"ProgressNotificationHandler,xdefault"`,
    export completion_handler: (context::Context, &CompleteRequest) -> (&CompleteResult, Error) `json:"CompletionHandler" xml:"CompletionHandler,xdefault"`,
    export keep_alive: time::Duration `json:"KeepAlive" xml:"KeepAlive,xdefault"`,
    export keep_alive_failure_threshold: integer `json:"KeepAliveFailureThreshold" xml:"KeepAliveFailureThreshold,xdefault"`,
    export subscribe_handler: (context::Context, &SubscribeRequest) -> Error `json:"SubscribeHandler" xml:"SubscribeHandler,xdefault"`,
    export unsubscribe_handler: (context::Context, &UnsubscribeRequest) -> Error `json:"UnsubscribeHandler" xml:"UnsubscribeHandler,xdefault"`,
    export capabilities: &ServerCapabilities `json:"Capabilities" xml:"Capabilities,xdefault"`,
    export has_prompts: boolean `json:"HasPrompts" xml:"HasPrompts,xdefault"`,
    export has_resources: boolean `json:"HasResources" xml:"HasResources,xdefault"`,
    export has_tools: boolean `json:"HasTools" xml:"HasTools,xdefault"`,
    export schema_cache: &SchemaCache `json:"SchemaCache" xml:"SchemaCache,xdefault"`,
    export get_session_id: () -> string `json:"GetSessionID" xml:"GetSessionID,xdefault"`,
    export set_cacheable: (ctx: context::Context, req: Request, c: &Cacheable) -> unit `json:"SetCacheable" xml:"SetCacheable,xdefault"`,
    export supported_protocol_versions: [string] `json:"SupportedProtocolVersions" xml:"SupportedProtocolVersions,xdefault"`,
}

// NewServer creates a new MCP server. The resulting server has no features:
// add features using the various Server.AddXXX methods, and the [AddTool] function.
//
// The server can be connected to one or more MCP clients using [Server.Run].
//
// The first argument must not be nil.
//
// If non-nil, the provided options are used to configure the server.
export function new_server(impl: &Implementation, mutable options: &ServerOptions) -> &Server {
    if impl == nil {
        panic("nil Implementation")
    }
    let mutable opts: ServerOptions = ServerOptions {}
    if options != nil {
        opts = *options
    }
    options = nil
    if opts.page_size < 0 {
        panic(fmt::errorf("invalid page size %d", opts.page_size))
    }
    if opts.page_size == 0 {
        opts.page_size = DEFAULT_PAGE_SIZE
    }
    if (opts.subscribe_handler != nil) and (opts.unsubscribe_handler == nil) {
        panic("SubscribeHandler requires UnsubscribeHandler")
    }
    if (opts.unsubscribe_handler != nil) and (opts.subscribe_handler == nil) {
        panic("UnsubscribeHandler requires SubscribeHandler")
    }
    if opts.get_session_id == nil {
        opts.get_session_id = rand::text
    }
    let mutable protocol_versions = supported_protocol_versions()
    if opts.supported_protocol_versions.length() > 0 {
        for v in opts.supported_protocol_versions {
            if not slices::contains(supported_protocol_versions_1, v) {
                panic(fmt::errorf("unsupported protocol version %q", v))
            }
        }
        protocol_versions = slices::delete_func(protocol_versions, function(v_1: string) -> boolean {
            return not slices::contains(opts.supported_protocol_versions, v_1)
        })
    }
    if opts.logger == nil {
        opts.logger = ensure_logger(nil)
    }
    let receive_methods = ({string: MethodInfo})::with_capacity(server_method_infos.length())
    maps::copy(receive_methods, server_method_infos)
    let s = &Server { impl: impl, opts: opts, protocol_versions: protocol_versions, prompts: new_feature_set(function(p: &ServerPrompt) -> string {
        return p.prompt.name
    }), tools: new_feature_set(function(t: &ServerTool) -> string {
        return t.tool.name
    }), resources: new_feature_set(function(r: &ServerResource) -> string {
        return r.resource.uri
    }), resource_templates: new_feature_set(function(t_1: &ServerResourceTemplate) -> string {
        return t_1.resource_template.uri_template
    }), sending_method_handler: default_sending_method_handler, receiving_method_handler: default_receiving_method_handler<&ServerSession>, tool_change_subscriptions: ({&ServerSession: [jsonrpc::ID]})::new(), prompt_change_subscriptions: ({&ServerSession: [jsonrpc::ID]})::new(), resource_change_subscriptions: ({&ServerSession: [jsonrpc::ID]})::new(), resource_subscriptions: ({string: {&ServerSession: [jsonrpc::ID]}})::new(), pending_notifications: ({string: &time::Timer})::new(), receive_methods: receive_methods }
    s.add_receiving_middleware(server_multi_round_trip_middleware())
    return s
}

// AddPrompt adds a [Prompt] to the server, or replaces one with the same name.
//
// A prompts/get request that omits an argument marked [PromptArgument.Required]
// is rejected with an invalid-params error before h is called.
export function (s: &Server).add_prompt(p: &Prompt, h: PromptHandler) {
    s.change_and_notify(NOTIFICATION_PROMPT_LIST_CHANGED, function() -> boolean {
        s.prompts.add(&ServerPrompt { prompt: p, handler: h })
        return true
    })
}

// RemovePrompts removes the prompts with the given names.
// It is not an error to remove a nonexistent prompt.
export function (s: &Server).remove_prompts(names: [string]...) {
    s.change_and_notify(NOTIFICATION_PROMPT_LIST_CHANGED, function() -> boolean {
        return s.prompts.remove(names...)
    })
}

// AddTool adds a [Tool] to the server, or replaces one with the same name.
// The Tool argument must not be modified after this call.
//
// The tool's input schema must be non-nil and have the type "object". For a tool
// that takes no input, or one where any input is valid, set [Tool.InputSchema] to
// `{"type": "object"}`, using your preferred library or `json.RawMessage`.
//
// If present, [Tool.OutputSchema] may be any valid JSON Schema (object, array,
// primitive, or composition).
//
// When the handler is invoked as part of a CallTool request, req.Params.Arguments
// will be a json.RawMessage.
//
// Unmarshaling the arguments and validating them against the input schema are the
// caller's responsibility.
//
// Validating the result against the output schema, if any, is the caller's responsibility.
//
// Setting the result's Content, StructuredContent and IsError fields are the caller's
// responsibility.
//
// Most users should use the top-level function [AddTool], which handles all these
// responsibilities.
export function (s: &Server).add_tool(t: &Tool, h: ToolHandler) {
    {
        let err = validate_tool_name(t.name)
        if err != nil {
            s.opts.logger.error(fmt::sprintf("AddTool: invalid tool name %q: %v", t.name, err))
        }
    }
    if t.input_schema == nil {
        panic(fmt::errorf("AddTool %q: missing input schema", t.name))
    }
    {
        let (s_1, ok) = try_as<&jsonschema::Schema>(t.input_schema)
        if ok {
            if s_1 == nil {
                panic(fmt::errorf("AddTool %q: input schema is nil", t.name))
            }
            if s_1.type != "object" {
                panic(fmt::errorf("AddTool %q: input schema must have type \"object\"", t.name))
            }
        } else {
            let m: {string: any} = nil
            {
                let err_1 = remarshal(t.input_schema, &m)
                if err_1 != nil {
                    panic(fmt::errorf("AddTool %q: can't marshal input schema to a JSON object: %v", t.name, err_1))
                }
            }
            {
                let typ = m["type"]
                if typ != "object" {
                    panic(fmt::errorf("AddTool %q: input schema must have type \"object\" (got %v)", t.name, typ))
                }
            }
        }
    }
    if t.output_schema != nil {
        {
            let (s_2, ok_1) = try_as<&jsonschema::Schema>(t.output_schema)
            if ok_1 {
                if s_2 == nil {
                    panic(fmt::errorf("AddTool %q: output schema is nil", t.name))
                }
            } else {
                let m_1: any = nil
                {
                    let err_2 = remarshal(t.output_schema, &m_1)
                    if err_2 != nil {
                        panic(fmt::errorf("AddTool %q: can't marshal output schema to JSON: %v", t.name, err_2))
                    }
                }
            }
        }
    }
    {
        let err_3 = validate_param_header_annotations(t)
        if err_3 != nil {
            panic(fmt::errorf("AddTool %q: invalid parameter header annotations: %v", t.name, err_3))
        }
    }
    let st = &ServerTool { tool: t, handler: h }
    s.change_and_notify(NOTIFICATION_TOOL_LIST_CHANGED, function() -> boolean {
        s.tools.add(st)
        return true
    })
}

function tool_for_err<In, Out>(t: &Tool, h: ToolHandlerFor<In, Out>, cache: &SchemaCache) -> (&Tool, ToolHandler, Error) {
    let mutable tt = *t
    if (reflect::type_for<In>() == reflect::type_for<any>()) and (t.input_schema == nil) {
        tt.input_schema = &jsonschema::Schema { type: "object" }
    }
    let input_resolved: &jsonschema::Resolved = nil
    {
        let (_, mutable err) = set_schema<In>(&tt.input_schema, &input_resolved, cache)
        if err != nil {
            return (nil, nil, fmt::errorf("input schema: %w", err))
        }
    }
    let mutable elem_zero: any = nil
    let output_resolved: &jsonschema::Resolved = nil
    if (t.output_schema != nil) or (reflect::type_for<Out>() != reflect::type_for<any>()) {
        let mutable err_1: Error = nil
        (elem_zero, err_1) = set_schema<Out>(&tt.output_schema, &output_resolved, cache)
        if err_1 != nil {
            return (nil, nil, fmt::errorf("output schema: %v", err_1))
        }
    }
    let th = function(ctx: context::Context, req: &CallToolRequest) -> (&CallToolResult, Error) {
        let mutable input: json::RawMessage = nil
        if req.params.arguments != nil {
            input = req.params.arguments
        }
        let mutable err_2: Error = nil
        (input, err_2) = apply_schema(input, input_resolved, false)
        if err_2 != nil {
            let err_res: CallToolResult = CallToolResult {}
            err_res.set_error(fmt::errorf("validating \"arguments\": %v", err_2))
            return (&err_res, nil)
        }
        let in: In = In::zero()
        if input != nil {
            {
                let mutable err_3 = internaljson::unmarshal(input, &in)
                if err_3 != nil {
                    let err_res_1: CallToolResult = CallToolResult {}
                    err_res_1.set_error(err_3)
                    return (&err_res_1, nil)
                }
            }
        }
        let (mutable res, out, _tmp) = h(ctx, req, in)
        err_2 = _tmp
        if err_2 != nil {
            {
                let (wire_err, ok) = try_as<&jsonrpc::ErrorValue>(err_2)
                if ok {
                    return (nil, wire_err)
                }
            }
            let err_res_2: CallToolResult = CallToolResult {}
            err_res_2.set_error(err_2)
            return (&err_res_2, nil)
        }
        if res == nil {
            res = &CallToolResult {}
        }
        let mutable outval: any = out
        if asks_for_input(res) or res.is_error {
            outval = nil
        } else if elem_zero != nil {
            let z: Out = Out::zero()
            if (out as any) == (z as any) {
                outval = elem_zero
            }
        }
        if outval != nil {
            let (outbytes, mutable err_4) = json::marshal(outval)
            if err_4 != nil {
                return (nil, fmt::errorf("marshaling output: %w", err_4))
            }
            let mutable out_json = (outbytes as json::RawMessage)
            (out_json, err_4) = apply_schema(out_json, output_resolved, true)
            if err_4 != nil {
                return (nil, fmt::errorf("validating tool output: %w", err_4))
            }
            res.structured_content = out_json
            if res.content == nil {
                res.content = ([Content]) { &TextContent { text: (out_json as string) } }
            } else if not is_object_json(out_json) {
                res.content = res.content.appending(&TextContent { text: (out_json as string) })
            }
        }
        return (res, nil)
    }
    return (&tt, th, nil)
}

// setSchema sets the schema and resolved schema corresponding to the type T.
//
// If sfield is nil, the schema is derived from T.
//
// Pointers are treated equivalently to non-pointers when deriving the schema.
// If an indirection occurred to derive the schema, a non-nil zero value is
// returned to be used in place of the typed nil zero value.
//
// Note that if sfield already holds a schema, zero will be nil even if T is a
// pointer: if the user provided the schema, they may have intentionally
// derived it from the pointer type, and handling of zero values is up to them.
//
// If cache is non-nil, schemas are cached to avoid repeated reflection.
//
// TODO(rfindley): we really shouldn't ever return 'null' results. Maybe we
// should have a jsonschema.Zero(schema) helper?
function set_schema<T>(sfield: &any, rfield: &&jsonschema::Resolved, cache: &SchemaCache) -> (any, Error) {
    let mutable zero: any = nil
    _ = zero
    let mutable err: Error = nil
    _ = err
    let mutable rt = reflect::type_for<T>()
    if rt.kind() == reflect::POINTER {
        rt = rt.elem()
        zero = reflect::zero(rt).interface()
    }
    let mutable internal_schema: &jsonschema::Schema = nil
    if *sfield == nil {
        if cache != nil {
            {
                let (schema, resolved, ok) = cache.get_by_type(rt)
                if ok {
                    *sfield = schema
                    *rfield = resolved
                    return (zero, nil)
                }
            }
        }
        (internal_schema, err) = jsonschema::for_type(rt, &jsonschema::ForOptions {})
        if err != nil {
            return (zero, err)
        }
        if internal_schema == nil {
            return (zero, fmt::errorf("schema is nil for type %v", rt))
        }
        *sfield = internal_schema
        let (resolved_1, mutable err_1) = internal_schema.resolve(&jsonschema::ResolveOptions { validate_defaults: true })
        if err_1 != nil {
            return (zero, err_1)
        }
        *rfield = resolved_1
        if cache != nil {
            cache.set_by_type(rt, internal_schema, resolved_1)
        }
        return (zero, nil)
    }
    {
        let (provided_schema, ok_1) = try_as<&jsonschema::Schema>((*sfield))
        if ok_1 {
            if cache != nil {
                {
                    let (resolved_2, ok_2) = cache.get_by_schema(provided_schema)
                    if ok_2 {
                        *rfield = resolved_2
                        return (zero, nil)
                    }
                }
            }
            internal_schema = provided_schema
        } else {
            {
                let mutable err_2 = remarshal(*sfield, &internal_schema)
                if err_2 != nil {
                    return (zero, err_2)
                }
            }
        }
    }
    if internal_schema == nil {
        return (zero, fmt::errorf("schema is nil for type %v", rt))
    }
    let (resolved_3, _tmp) = internal_schema.resolve(&jsonschema::ResolveOptions { validate_defaults: true })
    err = _tmp
    if err != nil {
        return (zero, err)
    }
    *rfield = resolved_3
    if cache != nil {
        {
            let (provided_schema_1, ok_3) = try_as<&jsonschema::Schema>((*sfield))
            if ok_3 {
                cache.set_by_schema(provided_schema_1, resolved_3)
            }
        }
    }
    return (zero, nil)
}

// AddTool adds a tool and typed tool handler to the server.
//
// If the tool's input schema is nil, it is set to the schema inferred from the
// In type parameter. Types are inferred from Go types, and property
// descriptions are read from the 'jsonschema' struct tag. Internally, the SDK
// uses the github.com/google/jsonschema-go package for inference and
// validation. The In type argument must be a map or a struct, so that its
// inferred JSON Schema has type "object", as required by the spec. As a
// special case, if the In type is 'any', the tool's input schema is set to an
// empty object schema value.
//
// If the tool's output schema is nil, and the Out type is not 'any', the
// output schema is set to the schema inferred from the Out type argument.
// Per SEP-2106, the Out type may be any Go type whose inferred schema is a
// valid JSON Schema (struct, map, slice, primitive, etc.). If the Out type is
// 'any', the output schema is omitted.
//
// Unlike [Server.AddTool], AddTool does a lot automatically, and forces
// tools to conform to the MCP spec. See [ToolHandlerFor] for a detailed
// description of this automatic behavior.
export function add_tool<In, Out>(s: &Server, t: &Tool, h: ToolHandlerFor<In, Out>) {
    let (tt, hh, err) = tool_for_err(t, h, s.opts.schema_cache)
    if err != nil {
        panic(fmt::sprintf("AddTool: tool %q: %v", t.name, err))
    }
    s.add_tool(tt, hh)
}

// RemoveTools removes the tools with the given names.
// It is not an error to remove a nonexistent tool.
export function (s: &Server).remove_tools(names: [string]...) {
    s.change_and_notify(NOTIFICATION_TOOL_LIST_CHANGED, function() -> boolean {
        return s.tools.remove(names...)
    })
}

// AddResource adds a [Resource] to the server, or replaces one with the same URI.
// AddResource panics if the resource URI is invalid or not absolute (has an empty scheme).
export function (s: &Server).add_resource(r: &Resource, h: ResourceHandler) {
    s.change_and_notify(NOTIFICATION_RESOURCE_LIST_CHANGED, function() -> boolean {
        {
            let (_, err) = url::parse(r.uri)
            if err != nil {
                panic(err)
            }
        }
        s.resources.add(&ServerResource { resource: r, handler: h })
        return true
    })
}

// RemoveResources removes the resources with the given URIs.
// It is not an error to remove a nonexistent resource.
export function (s: &Server).remove_resources(uris: [string]...) {
    s.change_and_notify(NOTIFICATION_RESOURCE_LIST_CHANGED, function() -> boolean {
        return s.resources.remove(uris...)
    })
}

// AddResourceTemplate adds a [ResourceTemplate] to the server, or replaces one with the same URI.
// AddResourceTemplate panics if a URI template is invalid or not absolute (has an empty scheme).
export function (s: &Server).add_resource_template(t: &ResourceTemplate, h: ResourceHandler) {
    s.change_and_notify(NOTIFICATION_RESOURCE_LIST_CHANGED, function() -> boolean {
        let (_, err) = uritemplate::new(t.uri_template)
        if err != nil {
            panic(fmt::errorf("URI template %q is invalid: %w", t.uri_template, err))
        }
        s.resource_templates.add(&ServerResourceTemplate { resource_template: t, handler: h })
        return true
    })
}

// RemoveResourceTemplates removes the resource templates with the given URI templates.
// It is not an error to remove a nonexistent resource.
export function (s: &Server).remove_resource_templates(uri_templates: [string]...) {
    s.change_and_notify(NOTIFICATION_RESOURCE_LIST_CHANGED, function() -> boolean {
        return s.resource_templates.remove(uri_templates...)
    })
}

function (s: &Server).capabilities() -> &ServerCapabilities {
    s.mu.lock()
    defer s.mu.unlock()
    let mutable caps: &ServerCapabilities = nil
    if s.opts.capabilities != nil {
        caps = s.opts.capabilities.clone()
    } else {
        caps = &ServerCapabilities { logging: &LoggingCapabilities {} }
    }
    if s.opts.has_tools or (s.tools.len() > 0) {
        if caps.tools == nil {
            caps.tools = &ToolCapabilities { list_changed: true }
        }
    }
    if s.opts.has_prompts or (s.prompts.len() > 0) {
        if caps.prompts == nil {
            caps.prompts = &PromptCapabilities { list_changed: true }
        }
    }
    if s.opts.has_resources or (s.resources.len() > 0) or (s.resource_templates.len() > 0) {
        if caps.resources == nil {
            caps.resources = &ResourceCapabilities { list_changed: true }
        }
        if s.opts.subscribe_handler != nil {
            caps.resources.subscribe = true
        }
    }
    if s.opts.completion_handler != nil {
        if caps.completions == nil {
            caps.completions = &CompletionCapabilities {}
        }
    }
    return caps
}

function (s: &Server).complete_1(ctx: context::Context, req: &CompleteRequest) -> (&CompleteResult, Error) {
    if req.params.ref == nil {
        return (nil, fmt::errorf("%w: missing required 'ref' field", jsonrpc2::err_invalid_params))
    }
    if req.params.argument.name == "" {
        return (nil, fmt::errorf("%w: missing required 'argument.name' field", jsonrpc2::err_invalid_params))
    }
    if s.opts.completion_handler == nil {
        return (nil, jsonrpc2::err_method_not_found)
    }
    let (mutable res, err) = s.opts.completion_handler(ctx, req)
    if (err == nil) and (res == nil) {
        res = &CompleteResult {}
    }
    if (err == nil) and (res.completion.values == nil) {
        let mutable res2 = *res
        res2.completion.values = ([string])::with_length(0)
        res = &res2
    }
    return (res, err)
}

// Map from notification name to a function creating its corresponding Params.
// We need to create a fresh one each time to add the jsonrpc ID. See
// [injectMetaSubscriptionID].
let change_notification_params = ({string: () -> Params}) { NOTIFICATION_TOOL_LIST_CHANGED: function() -> Params {
    return &ToolListChangedParams {}
}, NOTIFICATION_PROMPT_LIST_CHANGED: function() -> Params {
    return &PromptListChangedParams {}
}, NOTIFICATION_RESOURCE_LIST_CHANGED: function() -> Params {
    return &ResourceListChangedParams {}
} }

// How long to wait before sending a change notification.
const NOTIFICATION_DELAY = 10 * time::MILLISECOND

// changeAndNotify is called when a feature is added or removed.
// It calls change, which should do the work and report whether a change actually occurred.
// If there was a change, it sets a timer to send a notification.
// This debounces change notifications: a single notification is sent after
// multiple changes occur in close proximity.
function (mutable s: &Server).change_and_notify(notification: string, change: () -> boolean) {
    s.mu.lock()
    defer s.mu.unlock()
    if change() and s.should_send_list_changed_notification(notification) {
        if s.sessions_field.length() == 0 {
            {
                let t = s.pending_notifications[notification]
                if t != nil {
                    t.stop()
                    s.pending_notifications[notification] = nil
                }
            }
            return
        }
        {
            let t_1 = s.pending_notifications[notification]
            if t_1 == nil {
                s.pending_notifications[notification] = time::after_func(NOTIFICATION_DELAY, function() {
                    s.notify_sessions(notification)
                })
            } else {
                t_1.reset(NOTIFICATION_DELAY)
            }
        }
    }
}

// notifySessions sends the notification n to all existing sessions.
// It is called asynchronously by changeAndNotify.
//
// Legacy (pre-SEP-2575) sessions receive the notification on the shared
// session channel. Sessions speaking the new protocol receive it only if they
// have an active subscriptions/listen stream that opted in to this
// notification type.
function (mutable s: &Server).notify_sessions(n: string) {
    s.mu.lock()
    s.pending_notifications[n] = nil
    let mutable legacy_sessions: [&ServerSession] = nil
    for sess in s.sessions_field {
        if sess.negotiated_legacy_protocol() {
            legacy_sessions = legacy_sessions.appending(sess)
        }
    }
    let mutable subscribers: {&ServerSession: [jsonrpc::ID]} = nil
    when n is {
        NOTIFICATION_TOOL_LIST_CHANGED => {
            subscribers = clone_listens(s.tool_change_subscriptions)
        }
        NOTIFICATION_PROMPT_LIST_CHANGED => {
            subscribers = clone_listens(s.prompt_change_subscriptions)
        }
        NOTIFICATION_RESOURCE_LIST_CHANGED => {
            subscribers = clone_listens(s.resource_change_subscriptions)
        }
    }
    s.mu.unlock()
    notify_sessions(legacy_sessions, n, change_notification_params[n](), s.opts.logger)
    s.notify_subscribed_sessions(subscribers, n, change_notification_params[n])
}

// notifySubscribedSessions delivers a list-changed or resource-updated
// notification on each listen in subscribers, stamping the listen's
// request ID into the params' _meta so the receiving client can demultiplex
// notifications belonging to different concurrent listens.
function (s: &Server).notify_subscribed_sessions(subscribers: {&ServerSession: [jsonrpc::ID]}, method: string, make_params: () -> Params) {
    if subscribers.length() == 0 {
        return
    }
    let wg: sync::WaitGroup = sync::WaitGroup {}
    for (sess, req_i_ds) in subscribers {
        for req_id in req_i_ds {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                let (ctx, cancel) = context::with_timeout(context::background(), NOTIFY_TIMEOUT)
                defer cancel()
                let params = make_params()
                inject_meta_subscription_id(params, req_id)
                {
                    let err = handle_notify(ctx, method, new_request(sess, params))
                    if err != nil {
                        s.opts.logger.warn(fmt::sprintf("calling %s: %v", method, err))
                    }
                }
            }() }
        }
    }
    wg.wait()
}

// injectMetaSubscriptionID stamps the listen request's JSON-RPC ID into the
// params' _meta under [MetaKeySubscriptionID], so the receiving client can
// correlate the notification with the [subscriptions/listen] stream it
// originated.
//
// [subscriptions/listen]: https://modelcontextprotocol.io/seps/2575-stateless-mcp#multiple-concurrent-subscriptions
function inject_meta_subscription_id(params: Params, req_id: jsonrpc::ID) {
    let mutable m = maps::clone(params.get_meta())
    if m == nil {
        m = ({string: any})::new()
    }
    m[META_KEY_SUBSCRIPTION_ID] = req_id.raw()
    params.set_meta(m)
}

// shouldSendListChangedNotification checks if the server's capabilities allow
// sending the given list-changed notification.
function (s: &Server).should_send_list_changed_notification(notification: string) -> boolean {
    let caps = s.opts.capabilities
    when notification is {
        NOTIFICATION_TOOL_LIST_CHANGED => {
            if (caps == nil) or (caps.tools == nil) {
                return true
            }
            return caps.tools.list_changed
        }
        NOTIFICATION_PROMPT_LIST_CHANGED => {
            if (caps == nil) or (caps.prompts == nil) {
                return true
            }
            return caps.prompts.list_changed
        }
        NOTIFICATION_RESOURCE_LIST_CHANGED => {
            if (caps == nil) or (caps.resources == nil) {
                return true
            }
            return caps.resources.list_changed
        }
        _ => {
            return true
        }
    }
}

// Sessions returns an iterator that yields the current set of server sessions.
//
// There is no guarantee that the iterator observes sessions that are added or
// removed during iteration.
export function (s: &Server).sessions() -> iter::Seq<&ServerSession> {
    s.mu.lock()
    let clients = slices::clone(s.sessions_field)
    s.mu.unlock()
    return slices::values(clients)
}

function (s: &Server).list_prompts_1(ctx: context::Context, mutable req: &ListPromptsRequest) -> (&ListPromptsResult, Error) {
    s.mu.lock()
    defer s.mu.unlock()
    if req.params == nil {
        req.params = &ListPromptsParams {}
    }
    let (mutable res_1, err) = paginate_list(s.prompts, s.opts.page_size, req.params, &ListPromptsResult {}, function(mutable res: &ListPromptsResult, prompts: [&ServerPrompt]) {
        res.prompts = ([&Prompt])::with_length(0)
        for p in prompts {
            res.prompts = res.prompts.appending(p.prompt)
        }
    })
    if err != nil {
        return (nil, err)
    }
    s.resolve_cacheable(ctx, req, &res_1.Cacheable)
    return (res_1, nil)
}

// disablepromptargsvalidation is a compatibility parameter that restores the
// previous behavior of [Server.getPrompt], where the prompt handler was called
// even when a required argument of the prompt was missing. See the
// documentation for the mcpgodebug package for instructions how to enable it.
// The option will be removed in a future version of the SDK.
let disablepromptargsvalidation = mcpgodebug::value("disablepromptargsvalidation")

function (s: &Server).get_prompt_1(ctx: context::Context, req: &GetPromptRequest) -> (&GetPromptResult, Error) {
    s.mu.lock()
    let (prompt, ok) = s.prompts.get(req.params.name)
    s.mu.unlock()
    if not ok {
        return (nil, &jsonrpc::ErrorValue { code: jsonrpc::CODE_INVALID_PARAMS, message: fmt::sprintf("unknown prompt %q", req.params.name) })
    }
    if disablepromptargsvalidation != "1" {
        for arg in prompt.prompt.arguments {
            if (arg == nil) or not arg.required {
                continue
            }
            {
                let (_, ok_1) = req.params.arguments[arg.name]
                if not ok_1 {
                    return (nil, fmt::errorf("%w: missing required argument %q for prompt %q", jsonrpc2::err_invalid_params, arg.name, req.params.name))
                }
            }
        }
    }
    let (mutable res, err) = prompt.handler(ctx, req)
    if err == nil {
        if res == nil {
            res = &GetPromptResult {}
        }
        {
            let err_1 = validate_multi_round_trip_result(s.opts.logger, res)
            if err_1 != nil {
                return (nil, err_1)
            }
        }
        if (res.messages == nil) and not asks_for_input(res) {
            let mutable res2 = *res
            res2.messages = ([&PromptMessage])::with_length(0)
            res = &res2
        }
    }
    return (res, err)
}

// discover is the server-side handler for the SEP-2575 "server/discover" RPC.
//
// It returns the protocol versions supported by the underlying transport,
// the server's capabilities, the server's identity, and the server's
// instructions, allowing clients to negotiate without performing the legacy
// initialize handshake.
function (s: &Server).discover_1(ctx: context::Context, req: &ServerRequest<&DiscoverParams>) -> (&DiscoverResult, Error) {
    req.session.mu.lock()
    let mutable versions = req.session.supported_versions
    req.session.mu.unlock()
    if versions == nil {
        versions = slices::clone(s.protocol_versions)
    }
    let init_1 = &InitializeParams { protocol_version: req.protocol_version(), capabilities: req.client_capabilities(), client_info: req.client_info() }
    if slices::contains(versions, init_1.protocol_version) {
        req.session.update_state(function(mutable state: &ServerSessionState) {
            state.initialize_params = init_1
            state.negotiated_protocol_version = init_1.protocol_version
        })
    }
    let res = &DiscoverResult { supported_versions: versions, capabilities: s.capabilities(), instructions: s.opts.instructions }
    s.resolve_cacheable(ctx, req, &res.Cacheable)
    return (res, nil)
}

// filterSupportedVersions returns the subset of versions that the Transport
// can serve. If t does not implement [ProtocolVersionSupporter], every version
// is included.
function filter_supported_versions(t: Transport, versions: [string]) -> [string] {
    let (pvs, ok) = try_as<ProtocolVersionSupporter>(t)
    if not ok {
        return slices::clone(versions)
    }
    let mutable out = ([string])::with_capacity(versions.length())
    for v in versions {
        if pvs.supports_protocol_version(v) {
            out = out.appending(v)
        }
    }
    return out
}

function (s: &Server).list_tools_1(ctx: context::Context, mutable req: &ListToolsRequest) -> (&ListToolsResult, Error) {
    s.mu.lock()
    defer s.mu.unlock()
    if req.params == nil {
        req.params = &ListToolsParams {}
    }
    let (mutable res_1, err) = paginate_list(s.tools, s.opts.page_size, req.params, &ListToolsResult {}, function(mutable res: &ListToolsResult, tools: [&ServerTool]) {
        res.tools = ([&Tool])::with_length(0)
        for t in tools {
            res.tools = res.tools.appending(t.tool)
        }
    })
    if err != nil {
        return (nil, err)
    }
    s.resolve_cacheable(ctx, req, &res_1.Cacheable)
    return (res_1, nil)
}

// getServerTool looks up a server tool by name.
function (s: &Server).get_server_tool(name: string) -> (&ServerTool, boolean) {
    s.mu.lock()
    defer s.mu.unlock()
    return s.tools.get(name)
}

function (s: &Server).call_tool_1(ctx: context::Context, req: &CallToolRequest) -> (&CallToolResult, Error) {
    let (st, ok) = s.get_server_tool(req.params.name)
    if not ok {
        return (nil, &jsonrpc::ErrorValue { code: jsonrpc::CODE_INVALID_PARAMS, message: fmt::sprintf("unknown tool %q", req.params.name) })
    }
    let (mutable res, err) = st.handler(ctx, req)
    if err == nil {
        if res == nil {
            res = &CallToolResult {}
        }
        {
            let err_1 = validate_multi_round_trip_result(s.opts.logger, res)
            if err_1 != nil {
                return (nil, err_1)
            }
        }
        if (res.content == nil) and not asks_for_input(res) {
            let mutable res2 = *res
            res2.content = ([Content])::with_length(0)
            res = &res2
        }
    }
    return (res, err)
}

function (s: &Server).list_resources_1(ctx: context::Context, mutable req: &ListResourcesRequest) -> (&ListResourcesResult, Error) {
    s.mu.lock()
    defer s.mu.unlock()
    if req.params == nil {
        req.params = &ListResourcesParams {}
    }
    let (mutable res_1, err) = paginate_list(s.resources, s.opts.page_size, req.params, &ListResourcesResult {}, function(mutable res: &ListResourcesResult, resources: [&ServerResource]) {
        res.resources = ([&Resource])::with_length(0)
        for r in resources {
            res.resources = res.resources.appending(r.resource)
        }
    })
    if err != nil {
        return (nil, err)
    }
    s.resolve_cacheable(ctx, req, &res_1.Cacheable)
    return (res_1, nil)
}

function (s: &Server).list_resource_templates_1(ctx: context::Context, mutable req: &ListResourceTemplatesRequest) -> (&ListResourceTemplatesResult, Error) {
    s.mu.lock()
    defer s.mu.unlock()
    if req.params == nil {
        req.params = &ListResourceTemplatesParams {}
    }
    let (mutable res_1, err) = paginate_list(s.resource_templates, s.opts.page_size, req.params, &ListResourceTemplatesResult {}, function(mutable res: &ListResourceTemplatesResult, rts: [&ServerResourceTemplate]) {
        res.resource_templates = ([&ResourceTemplate])::with_length(0)
        for rt in rts {
            res.resource_templates = res.resource_templates.appending(rt.resource_template)
        }
    })
    if err != nil {
        return (nil, err)
    }
    s.resolve_cacheable(ctx, req, &res_1.Cacheable)
    return (res_1, nil)
}

function (s: &Server).read_resource_1(ctx: context::Context, req: &ReadResourceRequest) -> (&ReadResourceResult, Error) {
    let uri = req.params.uri
    let (handler, mime_type, ok) = s.lookup_resource_handler(uri)
    if not ok {
        return (nil, resource_not_found_error(uri))
    }
    let (res, err) = handler(ctx, req)
    if err != nil {
        return (nil, err)
    }
    if res == nil {
        return (nil, fmt::errorf("reading resource %s: read handler returned nil information", uri))
    }
    {
        let err_1 = validate_multi_round_trip_result(s.opts.logger, res)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    s.resolve_cacheable(ctx, req, &res.Cacheable)
    if asks_for_input(res) {
        return (res, nil)
    }
    if res.contents == nil {
        return (nil, fmt::errorf("reading resource %s: read handler returned nil information", uri))
    }
    for c in res.contents {
        if c.uri == "" {
            c.uri = uri
        }
        if c.mime_type == "" {
            c.mime_type = mime_type
        }
    }
    return (res, nil)
}

// resolveCacheable settles the cache-control fields of an outgoing result.
//
// On entry c holds whatever the feature handler produced, which is the zero
// value for results the SDK builds itself. [ServerOptions.SetCacheable] may
// then rewrite it, and any cacheScope still unset is filled with the protocol
// default.
//
// The list methods call this with s.mu held, so SetCacheable must not call
// back into the server; see its documentation.
function (s: &Server).resolve_cacheable(ctx: context::Context, req: Request, c: &Cacheable) {
    if s.opts.set_cacheable != nil {
        s.opts.set_cacheable(ctx, req, c)
    }
    c.normalize()
}

// lookupResourceHandler returns the resource handler and MIME type for the resource or
// resource template matching uri. If none, the last return value is false.
function (s: &Server).lookup_resource_handler(uri: string) -> (ResourceHandler, string, boolean) {
    s.mu.lock()
    defer s.mu.unlock()
    {
        let (r, ok) = s.resources.get(uri)
        if ok {
            return (r.handler, r.resource.mime_type, true)
        }
    }
    for rt in s.resource_templates.all() {
        if rt.matches(uri) {
            return (rt.handler, rt.resource_template.mime_type, true)
        }
    }
    return (nil, "", false)
}

// fileResourceHandler returns a ReadResourceHandler that reads paths using dir as
// a base directory.
// It honors client roots and protects against path traversal attacks.
//
// The dir argument should be a filesystem path. It need not be absolute, but
// that is recommended to avoid a dependency on the current working directory (the
// check against client roots is done with an absolute path). If dir is not absolute
// and the current working directory is unavailable, fileResourceHandler panics.
//
// Lexical path traversal attacks, where the path has ".." elements that escape dir,
// are always caught. The SDK also protects against symlink-based attacks,
// where symlinks under dir lead out of the tree.
function file_resource_handler(dir: string) -> ResourceHandler {
    let (dir_filepath, mutable err) = filepath::abs(dir)
    if err != nil {
        panic(err)
    }
    return function(ctx: context::Context, req: &ReadResourceRequest) -> (&ReadResourceResult, Error) {
        let mutable result_0: &ReadResourceResult = nil
        let mutable err_1: Error = nil
        function() {
            defer util::wrapf(&err_1, "reading resource %s", req.params.uri)
            let (root_res, _tmp) = req.session.list_roots(ctx, nil)
            err_1 = _tmp
            if err_1 != nil {
                (result_0, err_1) = (nil, fmt::errorf("listing roots: %w", err_1))
                return
            }
            let (roots, _tmp_1) = file_roots(root_res.roots)
            err_1 = _tmp_1
            if err_1 != nil {
                (result_0, err_1) = (nil, err_1)
                return
            }
            let (data, _tmp_2) = read_file_resource(req.params.uri, dir_filepath, roots)
            err_1 = _tmp_2
            if err_1 != nil {
                (result_0, err_1) = (nil, err_1)
                return
            }
            (result_0, err_1) = (&ReadResourceResult { contents: ([&ResourceContents]) { &ResourceContents { uri: req.params.uri, blob: data } } }, nil)
            return
        }()
        return (result_0, err_1)
    }
}

// ResourceUpdated sends a notification to all clients that have subscribed to the
// resource specified in params. This method is the primary way for a
// server author to signal that a resource has changed.
export function (s: &Server).resource_updated(ctx: context::Context, params: &ResourceUpdatedNotificationParams) -> Error {
    s.mu.lock()
    let subscribed_sessions = s.resource_subscriptions[params.uri]
    let mutable legacy_sessions: [&ServerSession] = nil
    let mutable new_sessions = ({&ServerSession: [jsonrpc::ID]})::new()
    let mutable listens = 0
    for (sess, req_i_ds) in subscribed_sessions {
        if sess.negotiated_legacy_protocol() {
            legacy_sessions = legacy_sessions.appending(sess)
        } else {
            new_sessions[sess] = slices::clone(req_i_ds)
            listens += req_i_ds.length()
        }
    }
    s.mu.unlock()
    notify_sessions(legacy_sessions, NOTIFICATION_RESOURCE_UPDATED, params, s.opts.logger)
    s.notify_subscribed_sessions(new_sessions, NOTIFICATION_RESOURCE_UPDATED, function() -> Params {
        let p = *params
        return &p
    })
    s.opts.logger.info("resource updated notification sent", "uri", params.uri, "subscriber_count", legacy_sessions.length() + listens)
    return nil
}

function (s: &Server).subscribe_1(ctx: context::Context, req: &SubscribeRequest) -> (&EmptyResult, Error) {
    return s.start_subscription(ctx, req, false)
}

// startSubscription subscribes the session to req.Params.URI under the request
// ID in ctx. A listen adds its ID to those of the session's other listens on
// the URI, since each listen is a subscription of its own; resources/subscribe
// replaces whatever the session held, as before.
function (mutable s: &Server).start_subscription(ctx: context::Context, req: &SubscribeRequest, listen: boolean) -> (&EmptyResult, Error) {
    let (request_id, ok) = try_as<jsonrpc::ID>(ctx.value(IdContextKey {}))
    if not ok or not request_id.is_valid() {
        return (nil, fmt::errorf("%w: subscribe requires a request ID", jsonrpc2::err_invalid_request))
    }
    if s.opts.subscribe_handler == nil {
        return (nil, fmt::errorf("%w: server does not support resource subscriptions", jsonrpc2::err_method_not_found))
    }
    {
        let err = s.opts.subscribe_handler(ctx, req)
        if err != nil {
            return (nil, err)
        }
    }
    s.mu.lock()
    defer s.mu.unlock()
    if s.resource_subscriptions[req.params.uri] == nil {
        s.resource_subscriptions[req.params.uri] = ({&ServerSession: [jsonrpc::ID]})::new()
    }
    if listen {
        add_listen(s.resource_subscriptions[req.params.uri], req.session, request_id)
    } else {
        s.resource_subscriptions[req.params.uri][req.session] = ([jsonrpc::ID]) { request_id }
    }
    s.opts.logger.info("resource subscribed", "uri", req.params.uri, "session_id", req.session.id(), "request_id", request_id)
    return (&EmptyResult {}, nil)
}

function (s: &Server).unsubscribe_1(ctx: context::Context, req: &UnsubscribeRequest) -> (&EmptyResult, Error) {
    return s.end_subscription(ctx, req, jsonrpc::ID {})
}

// endSubscription ends the session's subscription to req.Params.URI. A zero
// listenID removes the session's entry whichever requests made it; a valid one
// removes only that listen's ID, and the entry with the last of them, since
// other listens on the session may hold the URI too. The UnsubscribeHandler is
// called either way.
function (s: &Server).end_subscription(ctx: context::Context, req: &UnsubscribeRequest, listen_id: jsonrpc::ID) -> (&EmptyResult, Error) {
    if s.opts.unsubscribe_handler == nil {
        return (nil, jsonrpc2::err_method_not_found)
    }
    {
        let err = s.opts.unsubscribe_handler(ctx, req)
        if err != nil {
            return (nil, err)
        }
    }
    s.mu.lock()
    defer s.mu.unlock()
    {
        let (subscribed_sessions, ok) = s.resource_subscriptions[req.params.uri]
        if ok {
            if listen_id.is_valid() {
                remove_listen(subscribed_sessions, req.session, listen_id)
            } else {
                subscribed_sessions.remove(req.session)
            }
            if subscribed_sessions.length() == 0 {
                s.resource_subscriptions.remove(req.params.uri)
            }
        }
    }
    s.opts.logger.info("resource unsubscribed", "uri", req.params.uri, "session_id", req.session.id())
    return (&EmptyResult {}, nil)
}

// addListen records a listen's request ID in the session's entry of a
// subscription registry, once.
function add_listen(mutable registry: {&ServerSession: [jsonrpc::ID]}, ss: &ServerSession, id: jsonrpc::ID) {
    if not slices::contains(registry[ss], id) {
        registry[ss] = registry[ss].appending(id)
    }
}

// removeListen removes a listen's request ID from the session's entry of a
// subscription registry, and the entry with its last ID.
function remove_listen(mutable registry: {&ServerSession: [jsonrpc::ID]}, ss: &ServerSession, id: jsonrpc::ID) {
    {
        let ids = slices::delete_func(registry[ss], function(x: jsonrpc::ID) -> boolean {
            return x == id
        })
        if ids.length() > 0 {
            registry[ss] = ids
        } else {
            registry.remove(ss)
        }
    }
}

// cloneListens copies a subscription registry and its ID slices, which
// removeListen edits in place, so the copy can be read without s.mu.
function clone_listens(registry: {&ServerSession: [jsonrpc::ID]}) -> {&ServerSession: [jsonrpc::ID]} {
    let mutable listens = ({&ServerSession: [jsonrpc::ID]})::with_capacity(registry.length())
    for (ss, ids) in registry {
        listens[ss] = slices::clone(ids)
    }
    return listens
}

function (s: &Server).subscriptions_listen(ctx: context::Context, req: &SubscriptionsListenRequest) -> (&SubscriptionsListenResult, Error) {
    let (request_id, ok) = try_as<jsonrpc::ID>(ctx.value(IdContextKey {}))
    if not ok or not request_id.is_valid() {
        return (nil, fmt::errorf("%w: subscriptions/listen requires a request ID", jsonrpc2::err_invalid_request))
    }
    if req.params.notifications == nil {
        return (nil, fmt::errorf("%w: missing required 'notifications' field", jsonrpc2::err_invalid_params))
    }
    let allowed = s.allowed_subscriptions(req.params.notifications)
    s.mu.lock()
    if allowed.tools_list_changed {
        add_listen(s.tool_change_subscriptions, req.session, request_id)
    }
    if allowed.prompts_list_changed {
        add_listen(s.prompt_change_subscriptions, req.session, request_id)
    }
    if allowed.resources_list_changed {
        add_listen(s.resource_change_subscriptions, req.session, request_id)
    }
    s.mu.unlock()
    defer function() {
        s.mu.lock()
        if allowed.tools_list_changed {
            remove_listen(s.tool_change_subscriptions, req.session, request_id)
        }
        if allowed.prompts_list_changed {
            remove_listen(s.prompt_change_subscriptions, req.session, request_id)
        }
        if allowed.resources_list_changed {
            remove_listen(s.resource_change_subscriptions, req.session, request_id)
        }
        s.mu.unlock()
    }()
    for uri in allowed.resource_subscriptions {
        let (_, err) = s.start_subscription(ctx, &SubscribeRequest { session: req.session, params: &SubscribeParams { uri: uri, Meta: req.params.get_meta() } }, true)
        if err != nil {
            return (nil, err)
        }
        defer s.end_subscription(ctx, &UnsubscribeRequest { session: req.session, params: &UnsubscribeParams { uri: uri, Meta: req.params.get_meta() } }, request_id)
    }
    let ack_params = &SubscriptionsAcknowledgedParams { notifications: allowed, Meta: Meta { META_KEY_SUBSCRIPTION_ID: request_id.raw() } }
    {
        let err_1 = req.session.notify_subscription_acked(ctx, ack_params)
        if err_1 != nil {
            return (nil, fmt::errorf("sending subscriptions/acknowledged: %w", err_1))
        }
    }
    if (allowed.resource_subscriptions.length() > 0) or allowed.tools_list_changed or allowed.prompts_list_changed or allowed.resources_list_changed {
        ctx.done().receive()
    }
    return (&SubscriptionsListenResult { Meta: Meta { META_KEY_SUBSCRIPTION_ID: request_id.raw() } }, nil)
}

function (s: &Server).allowed_subscriptions(want: &NotificationSubscriptions) -> NotificationSubscriptions {
    let caps = s.capabilities()
    let mutable agreed = NotificationSubscriptions {}
    if want.tools_list_changed and (caps.tools != nil) and caps.tools.list_changed {
        agreed.tools_list_changed = true
    }
    if want.prompts_list_changed and (caps.prompts != nil) and caps.prompts.list_changed {
        agreed.prompts_list_changed = true
    }
    if want.resources_list_changed and (caps.resources != nil) and caps.resources.list_changed {
        agreed.resources_list_changed = true
    }
    if (want.resource_subscriptions.length() > 0) and (caps.resources != nil) and caps.resources.subscribe {
        agreed.resource_subscriptions = slices::clone(want.resource_subscriptions)
    }
    return agreed
}

// Run runs the server over the given transport, which must be persistent.
//
// Run blocks until the client terminates the connection or the provided
// context is cancelled. If the context is cancelled, Run closes the connection.
//
// If tools have been added to the server before this call, then the server will
// advertise the capability for tools, including the ability to send list-changed notifications.
// If no tools have been added, the server will not have the tool capability.
// The same goes for other features like prompts and resources.
//
// Run is a convenience for servers that handle a single session (or one session at a time).
// It need not be called on servers that are used for multiple concurrent connections,
// as with [StreamableHTTPHandler].
export function (s: &Server).run(ctx: context::Context, t: Transport) -> Error {
    s.opts.logger.info("server run start")
    let (ss, err) = s.connect(ctx, t, nil)
    if err != nil {
        s.opts.logger.error("server connect failed", "error", err)
        return err
    }
    let mutable ss_closed = Channel<Error>::new()
    concurrently { function() {
        ss_closed.send(ss.wait())
    }() }
    wait race {
        ctx.done().receive() => {
            ss.close()
            ss_closed.receive()
            s.opts.logger.error("server run cancelled", "error", ctx.err())
            return ctx.err()
        }
        let err_1 = ss_closed.receive() => {
            if err_1 != nil {
                s.opts.logger.error("server session ended with error", "error", err_1)
            } else {
                s.opts.logger.info("server session ended")
            }
            return err_1
        }
    }
}

// bind implements the binder[*ServerSession] interface, so that Servers can
// be connected using [connect].
function (mutable s: &Server).bind(mcp_conn: Connection, conn: &jsonrpc2::Connection, state: &ServerSessionState, on_close: () -> unit) -> &ServerSession {
    assert((mcp_conn != nil) and (conn != nil), "nil connection")
    let mutable ss = &ServerSession { conn: conn, mcp_conn: mcp_conn, server: s, on_close: on_close }
    if state != nil {
        ss.state = *state
    }
    s.mu.lock()
    s.sessions_field = s.sessions_field.appending(ss)
    s.mu.unlock()
    log_session_lifecycle(s.opts.logger, "server session connected", "session_id", ss.id())
    return ss
}

// disconnect implements the binder[*ServerSession] interface, so that
// Servers can be connected using [connect].
function (mutable s: &Server).disconnect(cc: &ServerSession) {
    s.mu.lock()
    defer s.mu.unlock()
    s.sessions_field = slices::delete_func(s.sessions_field, function(cc2: &ServerSession) -> boolean {
        return cc2 == cc
    })
    for (_, subscribed_sessions) in s.resource_subscriptions {
        subscribed_sessions.remove(cc)
    }
    s.tool_change_subscriptions.remove(cc)
    s.prompt_change_subscriptions.remove(cc)
    s.resource_change_subscriptions.remove(cc)
    log_session_lifecycle(s.opts.logger, "server session disconnected", "session_id", cc.id())
}

// ServerSessionOptions configures the server session.
export struct ServerSessionOptions {
    export state: &ServerSessionState `json:"State" xml:"State,xdefault"`,
    on_close: () -> unit,
}

// Connect connects the MCP server over the given transport and starts handling
// messages.
//
// It returns a connection object that may be used to terminate the connection
// (with [Connection.Close]), or await client termination (with
// [Connection.Wait]).
//
// If opts.State is non-nil, it is the initial state for the server.
export function (s: &Server).connect(ctx: context::Context, t: Transport, opts: &ServerSessionOptions) -> (&ServerSession, Error) {
    let mutable state: &ServerSessionState = nil
    let mutable on_close: () -> unit = nil
    if opts != nil {
        state = opts.state
        on_close = opts.on_close
    }
    log_session_lifecycle(s.opts.logger, "server connecting")
    let (mutable ss, err) = connect(ctx, t, s, state, on_close, s.opts.logger)
    if err != nil {
        s.opts.logger.error("server connect error", "error", err)
        return (nil, err)
    }
    ss.mu.lock()
    ss.supported_versions = filter_supported_versions(t, s.protocol_versions)
    ss.mu.unlock()
    if s.opts.keep_alive > 0 {
        ss.start_keepalive(ss.server.opts.keep_alive)
    }
    return (ss, nil)
}

// TODO: (nit) move all ServerSession methods below the ServerSession declaration.
function (ss: &ServerSession).initialized(ctx: context::Context, mutable params: &InitializedParams) -> (Result, Error) {
    if params == nil {
        params = &InitializedParams {}
    }
    let mutable was_init: boolean = false
    let mutable was_initd: boolean = false
    ss.update_state(function(mutable state: &ServerSessionState) {
        was_init = state.initialize_params != nil
        was_initd = state.initialized_params != nil
        if was_init and not was_initd {
            state.initialized_params = params
        }
    })
    if not was_init {
        ss.server.opts.logger.error("initialized before initialize")
        return (nil, fmt::errorf("%q before %q", NOTIFICATION_INITIALIZED, METHOD_INITIALIZE))
    }
    if was_initd {
        ss.server.opts.logger.error("duplicate initialized notification")
        return (nil, fmt::errorf("duplicate %q received", NOTIFICATION_INITIALIZED))
    }
    {
        let h = ss.server.opts.initialized_handler
        if h != nil {
            h(ctx, server_request_for(ss, params))
        }
    }
    log_session_lifecycle(ss.server.opts.logger, "session initialized")
    return (nil, nil)
}

function (s: &Server).call_roots_list_changed_handler(ctx: context::Context, req: &RootsListChangedRequest) -> (Result, Error) {
    {
        let h = s.opts.roots_list_changed_handler
        if h != nil {
            h(ctx, req)
        }
    }
    return (nil, nil)
}

function (ss: &ServerSession).call_progress_notification_handler(ctx: context::Context, p: &ProgressNotificationParams) -> (Result, Error) {
    {
        let h = ss.server.opts.progress_notification_handler
        if h != nil {
            h(ctx, server_request_for(ss, p))
        }
    }
    return (nil, nil)
}

// NotifyProgress sends a progress notification from the server to the client
// associated with this session.
// This is typically used to report on the status of a long-running request
// that was initiated by the client.
export function (ss: &ServerSession).notify_progress(ctx: context::Context, params: &ProgressNotificationParams) -> Error {
    return handle_notify(ctx, NOTIFICATION_PROGRESS, new_server_request(ss, or_zero<Params>(params)))
}

// NotifyToolListChanged sends a "notifications/tools/list_changed"
// notification to the client of this session.
//
// The server already sends this notification to every session when tools are
// added or removed. Use this method to notify a single session, for example
// when only the tools visible to that session have changed.
//
// The notification is sent once on each of the session's open
// subscriptions/listen streams that asked for tool list changes, and not at
// all if there are none. Only clients on protocol version 2026-07-28 or later
// open such streams, and only for lists the server advertises, so nothing is
// sent to earlier sessions or if [ToolCapabilities.ListChanged] is false.
//
// params may be nil.
export function (ss: &ServerSession).notify_tool_list_changed(ctx: context::Context, params: &ToolListChangedParams) -> Error {
    return ss.notify_list_changed(ctx, NOTIFICATION_TOOL_LIST_CHANGED, function() -> Params {
        if params == nil {
            return &ToolListChangedParams {}
        }
        let p = *params
        return &p
    })
}

// NotifyPromptListChanged sends a "notifications/prompts/list_changed"
// notification to the client of this session. It is like
// [ServerSession.NotifyToolListChanged], but for prompts, and is governed by
// [PromptCapabilities.ListChanged].
export function (ss: &ServerSession).notify_prompt_list_changed(ctx: context::Context, params: &PromptListChangedParams) -> Error {
    return ss.notify_list_changed(ctx, NOTIFICATION_PROMPT_LIST_CHANGED, function() -> Params {
        if params == nil {
            return &PromptListChangedParams {}
        }
        let p = *params
        return &p
    })
}

// NotifyResourceListChanged sends a "notifications/resources/list_changed"
// notification to the client of this session. It is like
// [ServerSession.NotifyToolListChanged], but for resources, and is governed by
// [ResourceCapabilities.ListChanged].
export function (ss: &ServerSession).notify_resource_list_changed(ctx: context::Context, params: &ResourceListChangedParams) -> Error {
    return ss.notify_list_changed(ctx, NOTIFICATION_RESOURCE_LIST_CHANGED, function() -> Params {
        if params == nil {
            return &ResourceListChangedParams {}
        }
        let p = *params
        return &p
    })
}

// NotifyResourceUpdated sends a "notifications/resources/updated"
// notification to the client of this session, about the resource identified
// by params.URI. Unlike [Server.ResourceUpdated], other sessions subscribed
// to the URI are not notified.
//
// The notification is sent once on each of the session's open
// subscriptions/listen streams that name the URI, and not at all if there
// are none. Only clients on protocol version 2026-07-28 or later open such
// streams, so nothing is sent to earlier sessions.
export function (ss: &ServerSession).notify_resource_updated(ctx: context::Context, params: &ResourceUpdatedNotificationParams) -> Error {
    if params == nil {
        return fmt::errorf("%w: params cannot be nil", jsonrpc2::err_invalid_params)
    }
    if params.uri == "" {
        return fmt::errorf("%w: URI cannot be empty", jsonrpc2::err_invalid_params)
    }
    if ss.negotiated_legacy_protocol() {
        return nil
    }
    let server = ss.server
    server.mu.lock()
    let ids = slices::clone(server.resource_subscriptions[params.uri][ss])
    server.mu.unlock()
    let make_params = function() -> Params {
        let p = *params
        return &p
    }
    return ss.notify_listens(ctx, NOTIFICATION_RESOURCE_UPDATED, ids, make_params)
}

// notifyListChanged implements the Notify*ListChanged methods for the given
// list-changed notification method.
function (ss: &ServerSession).notify_list_changed(ctx: context::Context, method: string, make_params: () -> Params) -> Error {
    let server = ss.server
    server.mu.lock()
    let mutable ids: [jsonrpc::ID] = nil
    when method is {
        NOTIFICATION_TOOL_LIST_CHANGED => {
            ids = slices::clone(server.tool_change_subscriptions[ss])
        }
        NOTIFICATION_PROMPT_LIST_CHANGED => {
            ids = slices::clone(server.prompt_change_subscriptions[ss])
        }
        NOTIFICATION_RESOURCE_LIST_CHANGED => {
            ids = slices::clone(server.resource_change_subscriptions[ss])
        }
    }
    server.mu.unlock()
    return ss.notify_listens(ctx, method, ids, make_params)
}

// notifyListens sends method once on each of the given subscriptions/listen
// requests of this session, stamping each listen's ID into _meta.
// makeParams must return a new value on each call.
function (ss: &ServerSession).notify_listens(ctx: context::Context, method: string, ids: [jsonrpc::ID], make_params: () -> Params) -> Error {
    let mutable errs: [Error] = nil
    for id in ids {
        let params = make_params()
        inject_meta_subscription_id(params, id)
        let ctx_1 = context::with_value(ctx, IdContextKey {}, id)
        {
            let err = handle_notify(ctx_1, method, new_server_request(ss, params))
            if err != nil {
                errs = errs.appending(err)
            }
        }
    }
    return errors::join(errs...)
}

// notifySubscriptionAcked sends a "notifications/subscriptions/acknowledged"
// notification on the listen stream represented by this session, indicating
// the subscription filter the server accepted (SEP-2575).
function (ss: &ServerSession).notify_subscription_acked(ctx: context::Context, params: &SubscriptionsAcknowledgedParams) -> Error {
    return handle_notify(ctx, NOTIFICATION_SUBSCRIPTIONS_ACK, new_server_request(ss, or_zero<Params>(params)))
}

function new_server_request<P: Params>(ss: &ServerSession, params: P) -> &ServerRequest<P> {
    return &ServerRequest<P> { session: ss, params: params }
}

// A ServerSession is a logical connection from a single MCP client. Its
// methods can be used to send requests or notifications to the client. Create
// a session by calling [Server.Connect].
//
// Call [ServerSession.Close] to close the connection, or await client
// termination with [ServerSession.Wait].
export struct ServerSession {
    called_on_close: atomic::Bool,
    on_close: () -> unit,
    server: &Server,
    conn: &jsonrpc2::Connection,
    mcp_conn: Connection,
    keepalive_cancel: context::CancelFunc,
    supported_versions: [string],
    mu: sync::Mutex,
    state: ServerSessionState,
    listen_i_ds: [jsonrpc::ID],
}

function (ss: &ServerSession).update_state(mut: (&ServerSessionState) -> unit) {
    ss.mu.lock()
    mut(&ss.state)
    let copy_1 = ss.state
    ss.mu.unlock()
    {
        let (c, ok) = try_as<ServerConnection>(ss.mcp_conn)
        if ok {
            c.server_session_updated(copy_1)
        }
    }
}

// hasInitialized reports whether the server has received the initialized
// notification.
//
// TODO(findleyr): use this to prevent change notifications.
function (ss: &ServerSession).has_initialized() -> boolean {
    ss.mu.lock()
    defer ss.mu.unlock()
    return ss.state.initialized_params != nil
}

// checkInitialized returns a formatted error if the server has not yet
// received the initialized notification.
function (ss: &ServerSession).check_initialized(method: string) -> Error {
    if not ss.has_initialized() {
    }
    return nil
}

export function (ss: &ServerSession).id() -> string {
    {
        let (c, ok) = try_as<HasSessionID>(ss.mcp_conn)
        if ok {
            return c.session_id()
        }
    }
    return ""
}

// assertServerInitiatedRequestAllowed returns an error when the session is
// negotiated at protocol version >= 2026-07-28, where the spec (SEP-2322 /
// SEP-2575) forbids server-initiated JSON-RPC requests for elicitation,
// sampling, and roots: those interactions MUST be embedded as [InputRequests]
// in an [InputRequiredResult] returned from a handler for one of the multi
// round-trip methods (`tools/call`, `prompts/get`, `resources/read`).
function (ss: &ServerSession).assert_server_initiated_request_allowed(method: string) -> Error {
    {
        let version = ss.protocol_version_1()
        if version >= PROTOCOL_VERSION20260728 {
            return fmt::errorf("%q cannot be sent while serving a request on protocol version %s: " + "return an InputRequests map instead (multi round-trip requests, SEP-2322)", method, version)
        }
    }
    return nil
}

// Ping pings the client.
export function (ss: &ServerSession).ping(ctx: context::Context, params: &PingParams) -> Error {
    let (_, err) = handle_send<&EmptyResult>(ctx, METHOD_PING, new_server_request(ss, or_zero<Params>(params)))
    return err
}

// ListRoots lists the client roots.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). Migrate to passing paths via tool parameters,
// resource URIs, or configuration. See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export function (ss: &ServerSession).list_roots(ctx: context::Context, params: &ListRootsParams) -> (&ListRootsResult, Error) {
    {
        let err = ss.check_initialized(METHOD_LIST_ROOTS)
        if err != nil {
            return (nil, err)
        }
    }
    {
        let err_1 = ss.assert_server_initiated_request_allowed(METHOD_LIST_ROOTS)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    return handle_send<&ListRootsResult>(ctx, METHOD_LIST_ROOTS, new_server_request(ss, or_zero<Params>(params)))
}

// CreateMessage sends a sampling request to the client.
//
// If the client returns multiple content blocks (e.g. parallel tool calls),
// CreateMessage returns an error. Use [ServerSession.CreateMessageWithTools]
// for tool-enabled sampling.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). Migrate to calling LLM provider APIs directly
// from your server. See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export function (ss: &ServerSession).create_message(ctx: context::Context, mutable params: &CreateMessageParams) -> (&CreateMessageResult, Error) {
    {
        let err = ss.check_initialized(METHOD_CREATE_MESSAGE)
        if err != nil {
            return (nil, err)
        }
    }
    {
        let err_1 = ss.assert_server_initiated_request_allowed(METHOD_CREATE_MESSAGE)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    if params == nil {
        params = &CreateMessageParams { messages: ([&SamplingMessage])::with_length(0) }
    }
    if params.messages == nil {
        let mutable p2 = *params
        p2.messages = ([&SamplingMessage])::with_length(0)
        params = &p2
    }
    let (res, err_2) = handle_send<&CreateMessageWithToolsResult>(ctx, METHOD_CREATE_MESSAGE, new_server_request(ss, or_zero<Params>(params)))
    if err_2 != nil {
        return (nil, err_2)
    }
    if res.content.length() > 1 {
        return (nil, fmt::errorf("CreateMessage result has %d content blocks; use CreateMessageWithTools for multiple content", res.content.length()))
    }
    let mutable content: Content = nil
    if res.content.length() > 0 {
        content = res.content[0]
    }
    return (&CreateMessageResult { Meta: res.Meta, content: content, model: res.model, role: res.role, stop_reason: res.stop_reason }, nil)
}

// CreateMessageWithTools sends a sampling request with tools to the client,
// returning a [CreateMessageWithToolsResult] that supports array content
// (for parallel tool calls). Use this instead of [ServerSession.CreateMessage]
// when the request includes tools.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). Migrate to calling LLM provider APIs directly
// from your server. See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export function (ss: &ServerSession).create_message_with_tools(ctx: context::Context, mutable params: &CreateMessageWithToolsParams) -> (&CreateMessageWithToolsResult, Error) {
    {
        let err = ss.check_initialized(METHOD_CREATE_MESSAGE)
        if err != nil {
            return (nil, err)
        }
    }
    {
        let err_1 = ss.assert_server_initiated_request_allowed(METHOD_CREATE_MESSAGE)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    if params == nil {
        params = &CreateMessageWithToolsParams { messages: ([&SamplingMessageV2])::with_length(0) }
    }
    if params.messages == nil {
        let mutable p2 = *params
        p2.messages = ([&SamplingMessageV2])::with_length(0)
        params = &p2
    }
    return handle_send<&CreateMessageWithToolsResult>(ctx, METHOD_CREATE_MESSAGE, new_server_request(ss, or_zero<Params>(params)))
}

// Elicit sends an elicitation request to the client asking for user input.
export function (ss: &ServerSession).elicit(ctx: context::Context, mutable params: &ElicitParams) -> (&ElicitResult, Error) {
    {
        let mutable err = ss.check_initialized(METHOD_ELICIT)
        if err != nil {
            return (nil, err)
        }
    }
    {
        let mutable err_1 = ss.assert_server_initiated_request_allowed(METHOD_ELICIT)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    if params == nil {
        return (nil, fmt::errorf("%w: params cannot be nil", jsonrpc2::err_invalid_params))
    }
    params = params.infer_elicit_mode()
    {
        let iparams = ss.initialize_params()
        if (iparams == nil) or (iparams.capabilities == nil) or (iparams.capabilities.elicitation == nil) {
            return (nil, fmt::errorf("client does not support elicitation"))
        }
    }
    let caps = ss.initialize_params().capabilities.elicitation
    when params.mode is {
        "form" => {
            if (caps.form == nil) and (caps.url != nil) {
                return (nil, errors::new("client does not support \"form\" elicitation"))
            }
        }
        "url" => {
            if caps.url == nil {
                return (nil, errors::new("client does not support \"url\" elicitation"))
            }
        }
    }
    let (res, mutable err_2) = handle_send<&ElicitResult>(ctx, METHOD_ELICIT, new_server_request(ss, or_zero<Params>(params)))
    if err_2 != nil {
        return (nil, err_2)
    }
    if (res.action != "accept") or (res.content == nil) {
        return (res, nil)
    }
    if params.requested_schema == nil {
        return (res, nil)
    }
    let (schema, _tmp) = validate_elicit_schema(params.requested_schema)
    err_2 = _tmp
    if err_2 != nil {
        return (nil, err_2)
    }
    if schema == nil {
        return (res, nil)
    }
    let (resolved, _tmp_1) = schema.resolve(nil)
    err_2 = _tmp_1
    if err_2 != nil {
        return (nil, err_2)
    }
    {
        let mutable err_3 = resolved.validate(res.content)
        if err_3 != nil {
            return (nil, fmt::errorf("elicitation result content does not match requested schema: %v", err_3))
        }
    }
    err_2 = resolved.apply_defaults(&res.content)
    if err_2 != nil {
        return (nil, fmt::errorf("failed to apply schema defaults to elicitation result: %v", err_2))
    }
    return (res, nil)
}

// NotifyElicitationComplete tells the client that the out-of-band ("url" mode)
// elicitation identified by params.ElicitationID has finished.
export function (ss: &ServerSession).notify_elicitation_complete(ctx: context::Context, params: &ElicitationCompleteParams) -> Error {
    if params == nil {
        return fmt::errorf("%w: params cannot be nil", jsonrpc2::err_invalid_params)
    }
    if params.elicitation_id == "" {
        return fmt::errorf("%w: ElicitationID cannot be empty", jsonrpc2::err_invalid_params)
    }
    return handle_notify(ctx, NOTIFICATION_ELICITATION_COMPLETE, new_server_request(ss, or_zero<Params>(params)))
}

// Log sends a log message to the client.
//
// For new-protocol (>= 2026-07-28) requests, the level is taken from the
// originating request's `_meta` field (SEP-2575); an absent or empty value
// suppresses the message per spec. For old-protocol requests, the level is
// taken from the session state set via `logging/setLevel`.
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export function (ss: &ServerSession).log(ctx: context::Context, params: &LoggingMessageParams) -> Error {
    let (mutable log_level, ok) = log_level_from_context(ctx)
    if not ok {
        ss.mu.lock()
        log_level = ss.state.log_level
        ss.mu.unlock()
    }
    if log_level == "" {
        return nil
    }
    if compare_levels(params.level, log_level) < 0 {
        return nil
    }
    return handle_notify(ctx, NOTIFICATION_LOGGING_MESSAGE, new_server_request(ss, or_zero<Params>(params)))
}

// AddSendingMiddleware wraps the current sending method handler using the provided
// middleware. Middleware is applied from right to left, so that the first one is
// executed first.
//
// For example, AddSendingMiddleware(m1, m2, m3) augments the method handler as
// m1(m2(m3(handler))).
//
// Sending middleware is called when a request is sent. It is useful for tasks
// such as tracing, metrics, and adding progress tokens.
export function (s: &Server).add_sending_middleware(middleware: [Middleware]...) {
    s.mu.lock()
    defer s.mu.unlock()
    add_middleware(&s.sending_method_handler, middleware)
}

// AddReceivingMiddleware wraps the current receiving method handler using
// the provided middleware. Middleware is applied from right to left, so that the
// first one is executed first.
//
// For example, AddReceivingMiddleware(m1, m2, m3) augments the method handler as
// m1(m2(m3(handler))).
//
// Receiving middleware is called when a request is received. It is useful for tasks
// such as authentication, request logging and metrics.
//
// A received message need not carry params: use [HasParams] before inspecting
// [Request.GetParams].
export function (s: &Server).add_receiving_middleware(middleware: [Middleware]...) {
    s.mu.lock()
    defer s.mu.unlock()
    add_middleware(&s.receiving_method_handler, middleware)
}

// serverMethodInfos maps from the RPC method name to serverMethodInfos.
//
// The 'allowMissingParams' values are extracted from the protocol schema.
// TODO(rfindley): actually load and validate the protocol schema, rather than
// curating these method flags.
let server_method_infos = ({string: MethodInfo}) { METHOD_COMPLETE: new_server_method_info(server_method((*Server).complete_1), 0), METHOD_DISCOVER: new_server_method_info(server_method((*Server).discover_1), MISSING_PARAMS_OK), METHOD_INITIALIZE: initialize_method_info(), METHOD_PING: new_server_method_info(server_session_method((*ServerSession).ping_1), MISSING_PARAMS_OK), METHOD_LIST_PROMPTS: new_server_method_info(server_method((*Server).list_prompts_1), MISSING_PARAMS_OK), METHOD_GET_PROMPT: new_server_method_info(server_method((*Server).get_prompt_1), 0), METHOD_LIST_TOOLS: new_server_method_info(server_method((*Server).list_tools_1), MISSING_PARAMS_OK), METHOD_CALL_TOOL: new_server_method_info(server_method((*Server).call_tool_1), 0), METHOD_LIST_RESOURCES: new_server_method_info(server_method((*Server).list_resources_1), MISSING_PARAMS_OK), METHOD_LIST_RESOURCE_TEMPLATES: new_server_method_info(server_method((*Server).list_resource_templates_1), MISSING_PARAMS_OK), METHOD_READ_RESOURCE: new_server_method_info(server_method((*Server).read_resource_1), 0), METHOD_SET_LEVEL: new_server_method_info(server_session_method((*ServerSession).set_level), 0), METHOD_SUBSCRIBE: new_server_method_info(server_method((*Server).subscribe_1), 0), METHOD_SUBSCRIPTIONS_LISTEN: new_server_method_info(server_method((*Server).subscriptions_listen), 0), METHOD_UNSUBSCRIBE: new_server_method_info(server_method((*Server).unsubscribe_1), 0), NOTIFICATION_CANCELLED: new_server_method_info(server_session_method((*ServerSession).cancel), NOTIFICATION | MISSING_PARAMS_OK), NOTIFICATION_INITIALIZED: new_server_method_info(server_session_method((*ServerSession).initialized), NOTIFICATION | MISSING_PARAMS_OK), NOTIFICATION_ROOTS_LIST_CHANGED: new_server_method_info(server_method((*Server).call_roots_list_changed_handler), NOTIFICATION | MISSING_PARAMS_OK), NOTIFICATION_PROGRESS: new_server_method_info(server_session_method((*ServerSession).call_progress_notification_handler), NOTIFICATION) }

// initializeMethodInfo handles the workaround for #607: we must set
// params.Capabilities.RootsV2.
function initialize_method_info() -> MethodInfo {
    let mutable info = new_server_method_info(server_session_method((*ServerSession).initialize), 0)
    info.unmarshal_params = function(m: json::RawMessage) -> (Params, Error) {
        let params: &InitializeParamsV2 = nil
        if m != nil {
            {
                let err = internaljson::unmarshal(m, &params)
                if err != nil {
                    return (nil, fmt::errorf("unmarshaling %q into a %T: %w", m, params, err))
                }
            }
        }
        if params == nil {
            return (nil, fmt::errorf("missing required \"params\""))
        }
        return (params.to_v1(), nil)
    }
    return info
}

function (ss: &ServerSession).sending_method_infos() -> {string: MethodInfo} {
    return client_method_infos
}

function (s: &Server).receiving_method_infos() -> {string: MethodInfo} {
    s.mu.lock()
    defer s.mu.unlock()
    return s.receive_methods
}

function (ss: &ServerSession).receiving_method_infos() -> {string: MethodInfo} {
    return ss.server.receiving_method_infos()
}

function (ss: &ServerSession).sending_method_handler() -> MethodHandler {
    let s = ss.server
    s.mu.lock()
    defer s.mu.unlock()
    return s.sending_method_handler
}

function (ss: &ServerSession).receiving_method_handler() -> MethodHandler {
    let s = ss.server
    s.mu.lock()
    defer s.mu.unlock()
    return s.receiving_method_handler
}

// getConn implements [session.getConn].
function (ss: &ServerSession).get_conn() -> &jsonrpc2::Connection {
    return ss.conn
}

// nopreinitinvalidrequest is a compatibility parameter that restores the
// previous behavior of a legacy server session that has not been initialized,
// where a request other than initialize or ping was refused with JSON-RPC
// error code 0 instead of -32600 (Invalid Request). See the documentation for
// the mcpgodebug package for instructions how to enable it. The option will be
// removed in a future version of the SDK.
let nopreinitinvalidrequest = mcpgodebug::value("nopreinitinvalidrequest")

// handle invokes the method described by the given JSON RPC request.
function (mutable ss: &ServerSession).handle_1(mutable ctx: context::Context, req: &jsonrpc::Request) -> (any, Error) {
    ss.mu.lock()
    let initialized = ss.state.initialize_params != nil
    ss.mu.unlock()
    let (validated_meta, per_request_err) = validate_request_meta(req)
    if per_request_err != nil {
        return (nil, per_request_err)
    }
    if validated_meta.uses_new_protocol and not slices::contains(ss.server.protocol_versions, validated_meta.initialize_params.protocol_version) {
        let (data, _) = json::marshal(UnsupportedProtocolVersionData { supported: ss.server.protocol_versions, requested: validated_meta.initialize_params.protocol_version })
        return (nil, &jsonrpc::ErrorValue { code: CODE_UNSUPPORTED_PROTOCOL_VERSION, message: "unsupported protocol version", data: data })
    }
    if not validated_meta.uses_new_protocol and req.is_call() and not slices::contains_func(ss.server.protocol_versions, function(v: string) -> boolean {
        return v < PROTOCOL_VERSION20260728
    }) {
        let (data_1, _) = json::marshal(UnsupportedProtocolVersionData { supported: ss.server.protocol_versions })
        return (nil, &jsonrpc::ErrorValue { code: CODE_UNSUPPORTED_PROTOCOL_VERSION, message: "legacy protocol version requests are not supported by this server", data: data_1 })
    }
    when req.method is {
        METHOD_INITIALIZE | METHOD_PING | NOTIFICATION_INITIALIZED | NOTIFICATION_ROOTS_LIST_CHANGED | METHOD_SET_LEVEL | METHOD_SUBSCRIBE | METHOD_UNSUBSCRIBE => {
            if validated_meta.uses_new_protocol {
                ss.server.opts.logger.error("method removed in the new protocol", "method", req.method)
                return (nil, &jsonrpc::ErrorValue { code: jsonrpc::CODE_METHOD_NOT_FOUND, message: fmt::sprintf("%q is not supported in the new protocol", req.method) })
            }
        }
        METHOD_DISCOVER => {
            if not validated_meta.uses_new_protocol {
                return (nil, &jsonrpc::ErrorValue { code: jsonrpc::CODE_METHOD_NOT_FOUND, message: fmt::sprintf("%q is only supported in protocol version >= %s", req.method, PROTOCOL_VERSION20260728) })
            }
        }
        _ => {
            if not initialized and validated_meta.uses_new_protocol and (validated_meta.initialize_params != nil) {
                ss.update_state(function(mutable state: &ServerSessionState) {
                    state.initialize_params = validated_meta.initialize_params
                    state.negotiated_protocol_version = validated_meta.initialize_params.protocol_version
                })
            }
        }
    }
    if not initialized and not validated_meta.uses_new_protocol and req.is_call() and (req.method != METHOD_INITIALIZE) and (req.method != METHOD_PING) {
        ss.server.opts.logger.error("method invalid during initialization", "method", req.method)
        let err = fmt::errorf("method %q is invalid during session initialization", req.method)
        if nopreinitinvalidrequest == "1" {
            return (nil, err)
        }
        return (nil, &jsonrpc::ErrorValue { code: jsonrpc::CODE_INVALID_REQUEST, message: err.error() })
    }
    if req.is_call() and (req.method != METHOD_INITIALIZE) {
        jsonrpc2::async(ctx)
    }
    ctx = context::with_value(ctx, IdContextKey {}, req.id)
    if validated_meta.uses_new_protocol {
        ctx = context::with_value(ctx, LogLevelContextKey {}, validated_meta.log_level)
    }
    if req.method == METHOD_SUBSCRIPTIONS_LISTEN {
        ss.mu.lock()
        ss.listen_i_ds = ss.listen_i_ds.appending(req.id)
        ss.mu.unlock()
        defer function() {
            ss.mu.lock()
            for (i, id) in ss.listen_i_ds {
                if id == req.id {
                    ss.listen_i_ds = ss.listen_i_ds[..<i].extend(ss.listen_i_ds[i + 1..])
                    break
                }
            }
            ss.mu.unlock()
        }()
    }
    let (res, err_1) = handle_receive(ctx, ss, req)
    if err_1 != nil {
        return (nil, err_1)
    }
    if validated_meta.uses_new_protocol and (res != nil) and not res.is_nil() {
        annotate_result_type(res)
        annotate_server_info(res, ss.server.impl)
    }
    return (res, nil)
}

// annotateServerInfo sets [MetaKeyServerInfo] on the result's `_meta` unless
// it is already present. Per SEP-2575, servers should identify themselves in
// each result's `_meta`.
function annotate_server_info(res: Result, impl: &Implementation) {
    if (res == nil) or (impl == nil) {
        return
    }
    {
        let (_, is_empty) = try_as<&EmptyResult>(res)
        if is_empty {
            return
        }
    }
    let mutable m = res.get_meta()
    if m == nil {
        m = ({string: any})::new()
    }
    {
        let (_, ok) = m[META_KEY_SERVER_INFO]
        if ok {
            return
        }
    }
    m[META_KEY_SERVER_INFO] = impl
    res.set_meta(m)
}

// InitializeParams returns the InitializeParams provided during the client's
// initial connection.
export function (ss: &ServerSession).initialize_params() -> &InitializeParams {
    ss.mu.lock()
    defer ss.mu.unlock()
    return ss.state.initialize_params
}

// protocolVersion returns the version the session speaks: the negotiated one,
// or the declared one when the state recorded none (a caller-supplied State, or
// state saved by an older release). It returns "" when neither is known.
function (ss: &ServerSession).protocol_version_1() -> string {
    ss.mu.lock()
    defer ss.mu.unlock()
    {
        let v = ss.state.negotiated_protocol_version
        if v != "" {
            return v
        }
    }
    if ss.state.initialize_params != nil {
        return ss.state.initialize_params.protocol_version
    }
    return ""
}

// negotiatedLegacyProtocol reports whether the session speaks a version older
// than protocolVersion20260728, a session with no recorded version included.
function (ss: &ServerSession).negotiated_legacy_protocol() -> boolean {
    let version = ss.protocol_version_1()
    return version < PROTOCOL_VERSION20260728
}

function (ss: &ServerSession).initialize(ctx: context::Context, params: &InitializeParams) -> (&InitializeResult, Error) {
    if params == nil {
        return (nil, fmt::errorf("%w: \"params\" must be be provided", jsonrpc2::err_invalid_params))
    }
    let mutable was_init: boolean = false
    let mutable negotiated: string = ""
    ss.update_state(function(mutable state: &ServerSessionState) {
        was_init = state.initialize_params != nil
        if not was_init {
            state.initialize_params = params
            state.negotiated_protocol_version = negotiated_version(params.protocol_version, ss.server.protocol_versions)
        }
        negotiated = state.negotiated_protocol_version
    })
    if was_init {
        ss.server.opts.logger.error("duplicate initialize request")
        return (nil, fmt::errorf("duplicate %q received", METHOD_INITIALIZE))
    }
    let s = ss.server
    return (&InitializeResult { protocol_version: negotiated, capabilities: s.capabilities(), instructions: s.opts.instructions, server_info: s.impl }, nil)
}

function (ss: &ServerSession).ping_1(_: context::Context, _: &PingParams) -> (&EmptyResult, Error) {
    return (&EmptyResult {}, nil)
}

// cancel is a placeholder: cancellation is handled the jsonrpc2 package.
//
// It should never be invoked in practice because cancellation is preempted,
// but having its signature here facilitates the construction of methodInfo
// that can be used to validate incoming cancellation notifications.
function (ss: &ServerSession).cancel(_: context::Context, _: &CancelledParams) -> (Result, Error) {
    return (nil, nil)
}

function (ss: &ServerSession).set_level(_: context::Context, params: &SetLoggingLevelParams) -> (&EmptyResult, Error) {
    ss.update_state(function(mutable state: &ServerSessionState) {
        state.log_level = params.level
    })
    log_session_lifecycle(ss.server.opts.logger, "client log level set", "level", params.level)
    return (&EmptyResult {}, nil)
}

// Close performs a graceful shutdown of the connection, preventing new
// requests from being handled, and waiting for ongoing requests to return.
// Close then terminates the connection.
//
// Close is idempotent and concurrency safe.
export function (mutable ss: &ServerSession).close() -> Error {
    if ss.keepalive_cancel != nil {
        ss.keepalive_cancel()
    }
    ss.mu.lock()
    let ids = ss.listen_i_ds
    ss.listen_i_ds = nil
    ss.mu.unlock()
    for id in ids {
        ss.conn.cancel(id)
    }
    let err = ss.conn.close()
    if (ss.on_close != nil) and ss.called_on_close.compare_and_swap(false, true) {
        ss.on_close()
    }
    return err
}

// Wait waits for the connection to be closed by the client.
export function (ss: &ServerSession).wait() -> Error {
    return ss.conn.wait()
}

// startKeepalive starts the keepalive mechanism for this server session.
function (ss: &ServerSession).start_keepalive(interval: time::Duration) {
    start_keepalive(ss, interval, ss.server.opts.keep_alive_failure_threshold, &ss.keepalive_cancel, ss.server.opts.logger)
}

// pageToken is the internal structure for the opaque pagination cursor.
// It will be Gob-encoded and then Base64-encoded for use as a string token.
struct PageToken {
    export last_uid: string `json:"LastUID" xml:"LastUID,xdefault"`,
}

// encodeCursor encodes a unique identifier (UID) into a opaque pagination cursor
// by serializing a pageToken struct.
function encode_cursor(uid: string) -> (string, Error) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let token = PageToken { last_uid: uid }
    let encoder = gob::new_encoder(&buf)
    {
        let err = encoder.encode(token)
        if err != nil {
            return ("", fmt::errorf("failed to encode page token: %w", err))
        }
    }
    return (base64::url_encoding.encode_to_string(buf.bytes()), nil)
}

// decodeCursor decodes an opaque pagination cursor into the original pageToken struct.
function decode_cursor(cursor: string) -> (&PageToken, Error) {
    let (decoded_bytes, err) = base64::url_encoding.decode_string(cursor)
    if err != nil {
        return (nil, fmt::errorf("failed to decode cursor: %w", err))
    }
    let token: PageToken = PageToken {}
    let buf = bytes::new_buffer(decoded_bytes)
    let decoder = gob::new_decoder(buf)
    {
        let err_1 = decoder.decode(&token)
        if err_1 != nil {
            return (nil, fmt::errorf("failed to decode page token: %w, cursor: %v", err_1, cursor))
        }
    }
    return (&token, nil)
}

// paginateList is a generic helper that returns a paginated slice of items
// from a featureSet. It populates the provided result res with the items
// and sets its next cursor for subsequent pages.
// If there are no more pages, the next cursor within the result will be an empty string.
function paginate_list<P: ListParams, R: ListResult<T>, T>(fs: &FeatureSet<T>, page_size: integer, params: P, res: R, set_func: (R, [T]) -> unit) -> (R, Error) {
    let mutable seq: iter::Seq<T> = nil
    if (params.cursor_ptr() == nil) or (*params.cursor_ptr() == "") {
        seq = fs.all()
    } else {
        let (page_token, err) = decode_cursor(*params.cursor_ptr())
        if err != nil {
            let zero: R = R::zero()
            return (zero, jsonrpc2::err_invalid_params)
        }
        seq = fs.above(page_token.last_uid)
    }
    let mutable count: integer = 0
    let mutable features: [T] = nil
    for f in seq {
        count += 1
        if count == (page_size + 1) {
            break
        }
        features = features.appending(f)
    }
    set_func(res, features)
    if count < (page_size + 1) {
        return (res, nil)
    }
    let (next_cursor, err_1) = encode_cursor(fs.unique_id(features[features.length() - 1]))
    if err_1 != nil {
        let zero_1: R = R::zero()
        return (zero_1, err_1)
    }
    *res.next_cursor_ptr() = next_cursor
    return (res, nil)
}

// AddReceivingCustomMethod registers a handler for a custom (non-standard)
// JSON-RPC method on the server.
//
// When a client sends a request with the given method name, the params will be
// unmarshaled into P, the handler will be called, and the returned R will be
// marshaled as the JSON-RPC result.
//
// Custom methods go through the server's middleware chain just like standard
// MCP methods (tools/call, prompts/list, etc.).
//
// P and R must implement [Params] and [Result] respectively, which is most
// easily done by embedding [ParamsBase] and [ResultBase]:
//
//	type SearchParams struct {
//	    mcp.ParamsBase
//	    Query string `json:"query"`
//	}
//
//	type SearchResult struct {
//	    mcp.ResultBase
//	    Hits []string `json:"hits"`
//	}
//
//	if err := mcp.AddReceivingCustomMethod(server, "acme/search",
//	    func(ctx context.Context, ss *mcp.ServerSession, params *SearchParams) (*SearchResult, error) {
//	        return &SearchResult{Hits: []string{"result"}}, nil
//	    }); err != nil {
//	    return err
//	}
//
// AddReceivingCustomMethod returns an error if method is the name of a
// standard MCP method. Registering the same custom method twice replaces the
// previous handler.
export function add_receiving_custom_method<P: ParamsPtr<T>, R: Result, T>(mutable s: &Server, method: string, handler: (ctx: context::Context, ss: &ServerSession, params: P) -> (R, Error)) -> Error {
    {
        let (_, ok) = server_method_infos[method]
        if ok {
            return fmt::errorf("mcp: AddReceivingCustomMethod: %q shadows a standard MCP method", method)
        }
    }
    let typed = (function(ctx: context::Context, req: &ServerRequest<P>) -> (R, Error) {
        return handler(ctx, req.session, req.params)
    } as TypedServerMethodHandler<P, R>)
    s.mu.lock()
    defer s.mu.unlock()
    s.receive_methods[method] = new_server_method_info(typed, MISSING_PARAMS_OK)
    return nil
}
