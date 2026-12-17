// Copyright 2025 The Go MCP SDK Authors. All rights reserved.
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file.

module mcp

import encoding.json
import fmt
import maps
import "github.com/modelcontextprotocol/go-sdk/internal/json" as internaljson
import "github.com/modelcontextprotocol/go-sdk/internal/mcpgodebug"

// resultType indicates whether a result is complete or requires further input
// from the client via the multi round-trip request protocol.
type ResultType = string

// resultTypeComplete indicates the result is final.
// This is the default when resultType is empty.
const RESULT_TYPE_COMPLETE: ResultType = "complete"
// resultTypeInputRequired indicates the server needs additional client
// input before it can complete the request. The client should fulfill the
// InputRequests and retry the call with the responses.
const RESULT_TYPE_INPUT_REQUIRED: ResultType = "input_required"

struct CompleteResultWithType {
    export result_type: ResultType `json:"resultType,omitempty" xml:"ResultType,xdefault"`,
}

function (mutable r: &CompleteResultWithType).set_result_type(rt: ResultType) {
    r.result_type = rt
}

function (self_recv: &CompleteResultWithType).is_complete_result() {
}

interface CompleteResultResponse {
    private function set_result_type(ResultType)
    private function is_complete_result()
}

// annotateResultType sets the resultType that protocol 2026-07-28 requires on
// every result.
function annotate_result_type(res: Result) {
    when res is {
        CompleteResultResponse as r => {
            r.set_result_type(RESULT_TYPE_COMPLETE)
        }
        MultiRoundTripResponse as r => {
            if asks_for_input(r) {
                r.set_result_type(RESULT_TYPE_INPUT_REQUIRED)
            } else {
                r.set_result_type(RESULT_TYPE_COMPLETE)
            }
        }
    }
}

// InputRequest is a type for parameters that a server can include in the response
// to request input from client (SEP-2322). Implementations are [*ElicitParams],
// [*CreateMessageParams], [*CreateMessageWithToolsParams], and [*ListRootsParams].
export interface InputRequest {
    private function is_input_request()
}

// InputRequestMap maps server-assigned request IDs to [InputRequest] values.
// It is used in result types to tell the client what input the server needs.
export type InputRequestMap = {string: InputRequest}

export function (m: InputRequestMap).marshal_json() -> ([byte], Error) {
    if m == nil {
        return json::marshal((nil as {string: any}))
    }
    struct Wire {
        export method: string `json:"method" xml:"Method,xdefault"`,
        export params: InputRequest `json:"params,omitempty" xml:"Params,xdefault"`,
    }
    let type_to_method = function(v: InputRequest) -> (string, Error) {
        when v is {
            &ElicitParams => {
                return (METHOD_ELICIT, nil)
            }
            &CreateMessageParams | &CreateMessageWithToolsParams => {
                return (METHOD_CREATE_MESSAGE, nil)
            }
            &ListRootsParams => {
                return (METHOD_LIST_ROOTS, nil)
            }
            _ => {
                return ("", fmt::errorf("unsupported type: %T", v))
            }
        }
    }
    let mutable converted = ({string: &Wire})::new()
    for (k, v_1) in m {
        let (method, err) = type_to_method(v_1)
        if err != nil {
            return (nil, err)
        }
        {
            let (ep, ok) = try_as<&ElicitParams>(v_1)
            if ok {
                v_1 = ep.infer_elicit_mode()
            }
        }
        converted[k] = &Wire { method: method, params: v_1 }
    }
    return json::marshal(converted)
}

export function (m: &InputRequestMap).unmarshal_json(data: [byte]) -> Error {
    struct Raw {
        export method: string `json:"method" xml:"Method,xdefault"`,
        export params: json::RawMessage `json:"params" xml:"Params,xdefault"`,
    }
    let raw_map: {string: Raw} = nil
    {
        let err = internaljson::unmarshal(data, &raw_map)
        if err != nil {
            return err
        }
    }
    if raw_map == nil {
        return nil
    }
    let mutable result = make(InputRequestMap, raw_map.length())
    for (k, raw) in raw_map {
        when raw.method is {
            METHOD_ELICIT => {
                let p: ElicitParams = ElicitParams {}
                {
                    let err_1 = internaljson::unmarshal(raw.params, &p)
                    if err_1 != nil {
                        return err_1
                    }
                }
                result[k] = &p
            }
            METHOD_CREATE_MESSAGE => {
                let p_1: CreateMessageWithToolsParams = CreateMessageWithToolsParams {}
                {
                    let err_2 = internaljson::unmarshal(raw.params, &p_1)
                    if err_2 != nil {
                        return err_2
                    }
                }
                result[k] = &p_1
            }
            METHOD_LIST_ROOTS => {
                let p_2: ListRootsParams = ListRootsParams {}
                if raw.params.length() > 0 {
                    {
                        let err_3 = internaljson::unmarshal(raw.params, &p_2)
                        if err_3 != nil {
                            return err_3
                        }
                    }
                }
                result[k] = &p_2
            }
            _ => {
                return fmt::errorf("unsupported InputRequest method: %q", raw.method)
            }
        }
    }
    *m = result
    return nil
}

// InputResponse is a type for results that a client sends back when fulfilling
// a server input request (SEP-2322). Implementations are [*ElicitResult],
// [*CreateMessageResult], [*CreateMessageWithToolsResult], and [*ListRootsResult].
export interface InputResponse {
    private function is_input_response()
}

// InputResponseMap maps request IDs (from [InputRequestMap]) to [InputResponse]
// values. It is used in params types when retrying a call after an
// input-required result.
export type InputResponseMap = {string: InputResponse}

export function (m: &InputResponseMap).unmarshal_json(data: [byte]) -> Error {
    let raw_map: {string: json::RawMessage} = nil
    {
        let err = internaljson::unmarshal(data, &raw_map)
        if err != nil {
            return err
        }
    }
    let mutable result = make(InputResponseMap, raw_map.length())
    for (k, raw) in raw_map {
        let (v, err_1) = unmarshal_input_response(raw)
        if err_1 != nil {
            return fmt::errorf("inputResponses[%q]: %w", k, err_1)
        }
        result[k] = v
    }
    *m = result
    return nil
}

// unmarshalInputResponse determines the concrete InputResponse type from the
// JSON structure by searching for a discriminating key in a raw message.
function unmarshal_input_response(data: json::RawMessage) -> (InputResponse, Error) {
    let probe: struct { export action: json::RawMessage `json:"action" xml:"Action,xdefault"`, export role: json::RawMessage `json:"role" xml:"Role,xdefault"`, export roots: json::RawMessage `json:"roots" xml:"Roots,xdefault"` } = struct { export action: json::RawMessage `json:"action" xml:"Action,xdefault"`, export role: json::RawMessage `json:"role" xml:"Role,xdefault"`, export roots: json::RawMessage `json:"roots" xml:"Roots,xdefault"` } {}
    {
        let err = internaljson::unmarshal(data, &probe)
        if err != nil {
            return (nil, err)
        }
    }
    when {
        (probe.roots != nil) => {
            let p: ListRootsResult = ListRootsResult {}
            {
                let err_1 = internaljson::unmarshal(data, &p)
                if err_1 != nil {
                    return (nil, err_1)
                }
            }
            return (&p, nil)
        }
        (probe.action != nil) => {
            let p_1: ElicitResult = ElicitResult {}
            {
                let err_2 = internaljson::unmarshal(data, &p_1)
                if err_2 != nil {
                    return (nil, err_2)
                }
            }
            return (&p_1, nil)
        }
        (probe.role != nil) => {
            let p_2: CreateMessageWithToolsResult = CreateMessageWithToolsResult {}
            {
                let err_3 = internaljson::unmarshal(data, &p_2)
                if err_3 != nil {
                    return (nil, err_3)
                }
            }
            return (&p_2, nil)
        }
        _ => {
            return (nil, fmt::errorf("cannot determine InputResponse type: expected \"action\", \"role\", or \"roots\" key"))
        }
    }
}

// Optional annotations for the client. The client can use annotations to inform
// how objects are used or displayed.
export struct Annotations {
    export audience: [Role] `json:"audience,omitempty" xml:"Audience,xdefault"`,
    export last_modified: string `json:"lastModified,omitempty" xml:"LastModified,xdefault"`,
    export priority: float `json:"priority,omitempty" xml:"Priority,xdefault"`,
    has_priority_field: boolean,
}

// SetPriority sets the priority and marks it as explicitly present, so that a
// priority of 0 (least important) is not omitted when marshaling.
export function (mutable a: &Annotations).set_priority(p: float) {
    a.priority = p
    a.has_priority_field = true
}

// HasPriority reports whether a priority was explicitly set with
// [Annotations.SetPriority], received on the wire, or assigned a non-zero value.
export function (a: &Annotations).has_priority() -> boolean {
    return a.has_priority_field or (a.priority != 0)
}

// UnmarshalJSON implements [json.Unmarshaler] for Annotations. It records
// whether priority was present, so that an explicit 0 survives a round trip.
export function (a: &Annotations).unmarshal_json(data: [byte]) -> Error {
    struct Wire {
        export audience: [Role] `json:"audience,omitempty" xml:"Audience,xdefault"`,
        export last_modified: string `json:"lastModified,omitempty" xml:"LastModified,xdefault"`,
        export priority: &float `json:"priority,omitempty" xml:"Priority,xdefault"`,
    }
    let w: Wire = Wire {}
    {
        let err = internaljson::unmarshal(data, &w)
        if err != nil {
            return err
        }
    }
    *a = Annotations { audience: w.audience, last_modified: w.last_modified }
    if w.priority != nil {
        a.set_priority(*w.priority)
    }
    return nil
}

// MarshalJSON implements [json.Marshaler] for Annotations. It emits priority
// whenever [Annotations.HasPriority] reports true, including a priority of 0.
export function (a: Annotations).marshal_json() -> ([byte], Error) {
    struct Wire {
        export audience: [Role] `json:"audience,omitempty" xml:"Audience,xdefault"`,
        export last_modified: string `json:"lastModified,omitempty" xml:"LastModified,xdefault"`,
        export priority: &float `json:"priority,omitempty" xml:"Priority,xdefault"`,
    }
    let mutable w = Wire { audience: a.audience, last_modified: a.last_modified }
    if a.has_priority() {
        let p = a.priority
        w.priority = &p
    }
    return json::marshal(w)
}

// CallToolParams is used by clients to call a tool.
export struct CallToolParams {
    export Meta `json:"_meta,omitempty"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export arguments: any `json:"arguments,omitempty" xml:"Arguments,xdefault"`,
    export input_responses: InputResponseMap `json:"inputResponses,omitempty" xml:"InputResponses,xdefault"`,
    export request_state: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
}

// CallToolParamsRaw is passed to tool handlers on the server. Its arguments
// are not yet unmarshaled (hence "raw"), so that the handlers can perform
// unmarshaling themselves.
export struct CallToolParamsRaw {
    export Meta `json:"_meta,omitempty"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export arguments: json::RawMessage `json:"arguments,omitempty" xml:"Arguments,xdefault"`,
    export input_responses: InputResponseMap `json:"inputResponses,omitempty" xml:"InputResponses,xdefault"`,
    export request_state: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
}

// A CallToolResult is the server's response to a tool call.
//
// The [ToolHandler] and [ToolHandlerFor] handler functions return this result,
// though [ToolHandlerFor] populates much of it automatically as documented at
// each field.
export struct CallToolResult {
    export Meta `json:"_meta,omitempty"`,
    export content: [Content] `json:"content" xml:"Content,xdefault"`,
    export structured_content: any `json:"structuredContent,omitempty" xml:"StructuredContent,xdefault"`,
    export is_error: boolean `json:"isError,omitempty" xml:"IsError,xdefault"`,
    export input_requests_field: InputRequestMap `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    export request_state_field: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
    result_type: ResultType,
    err: Error,
}

// SetError sets the error for the tool result and sets IsError to true.
// If Content has not already been populated, it is set to the error text.
// If Content has already been populated, it is left unchanged, allowing callers
// to provide a user-friendly message while still recording the underlying error
// for inspection via [GetError] in server middleware.
export function (mutable r: &CallToolResult).set_error(err: Error) {
    if r.content.length() == 0 {
        r.content = ([Content]) { &TextContent { text: err.error() } }
    }
    r.is_error = true
    r.err = err
}

// GetError returns the error set with SetError, or nil if none.
// This function always returns nil on clients.
export function (r: &CallToolResult).get_error() -> Error {
    return r.err
}

function (self_recv: &CallToolResult).is_result() {
}

function (x: &CallToolResult).is_nil() -> boolean {
    return x == nil
}

function (mutable r: &CallToolResult).set_result_type(rt: ResultType) {
    r.result_type = rt
}

function (r: &CallToolResult).request_state() -> string {
    return r.request_state_field
}

function (r: &CallToolResult).input_requests() -> {string: InputRequest} {
    if r == nil {
        return nil
    }
    return r.input_requests_field
}

function (r: &CallToolResult).has_content() -> boolean {
    return (r.content.length() > 0) or (r.structured_content != nil)
}

// NeedsInput reports whether this result requires further client input.
// This is true when the server returned a resultType of "input_required".
// When NeedsInput returns true, check InputRequests for the set of
// requests the server needs fulfilled before retrying the call.
// An empty InputRequests with NeedsInput true indicates load-shedding.
export function (r: &CallToolResult).needs_input() -> boolean {
    return r.result_type == RESULT_TYPE_INPUT_REQUIRED
}

// structuredcontentfloat64 is a compatibility parameter that restores the
// previous behavior of decoding numbers in [CallToolResult.StructuredContent]
// as float64 values. By default, numbers are decoded as [json.Number] to avoid
// losing precision. The option will be removed in the 1.11.0 version of the SDK.
let structuredcontentfloat64 = mcpgodebug::value("structuredcontentfloat64")

export function (x: &CallToolResult).marshal_json() -> ([byte], Error) {
    type Res = CallToolResult
    struct Wire {
        private Res,
        export result_type: ResultType `json:"resultType,omitempty" xml:"ResultType,xdefault"`,
        export input_requests: json::RawMessage `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    }
    let mutable w = Wire { Res: ((*x) as Res), result_type: x.result_type }
    if x.input_requests_field != nil {
        let (ir, err) = json::marshal(x.input_requests_field)
        if err != nil {
            return (nil, err)
        }
        w.input_requests = ir
    }
    return json::marshal(w)
}

export function (x: &CallToolResult).unmarshal_json(data: [byte]) -> Error {
    type Res = CallToolResult
    let mutable wire: struct { private Res, export content: [&WireContent] `json:"content" xml:"Content,xdefault"`, export structured_content: json::RawMessage `json:"structuredContent" xml:"StructuredContent,xdefault"`, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } = struct { private Res, export content: [&WireContent] `json:"content" xml:"Content,xdefault"`, export structured_content: json::RawMessage `json:"structuredContent" xml:"StructuredContent,xdefault"`, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    if wire.structured_content.length() > 0 {
        let mutable unmarshal = internaljson::unmarshal_use_number
        if structuredcontentfloat64 == "1" {
            unmarshal = internaljson::unmarshal
        }
        {
            let mutable err_1 = unmarshal(wire.structured_content, &wire.Res.structured_content)
            if err_1 != nil {
                return err_1
            }
        }
        if wire.Res.structured_content == nil {
            wire.Res.structured_content = ("null" as json::RawMessage)
        }
    }
    let mutable err_2: Error = nil
    {
        (wire.Res.content, err_2) = contents_from_wire(wire.content, nil)
        if err_2 != nil {
            return err_2
        }
    }
    wire.Res.result_type = wire.result_type
    *x = (wire.Res as CallToolResult)
    return nil
}

function (x: &CallToolParams).is_params() {
}

function (x: &CallToolParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &CallToolParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &CallToolParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

function (x: &CallToolParamsRaw).is_params() {
}

function (x: &CallToolParamsRaw).is_nil() -> boolean {
    return x == nil
}

export function (x: &CallToolParamsRaw).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &CallToolParamsRaw).set_progress_token(t: any) {
    set_progress_token(x, t)
}

export struct CancelledParams {
    export Meta `json:"_meta,omitempty"`,
    export reason: string `json:"reason,omitempty" xml:"Reason,xdefault"`,
    export request_id: any `json:"requestId" xml:"RequestID,xdefault"`,
}

function (x: &CancelledParams).is_params() {
}

function (x: &CancelledParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &CancelledParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &CancelledParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// RootCapabilities describes a client's support for roots.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct RootCapabilities {
    export list_changed: boolean `json:"listChanged,omitempty" xml:"ListChanged,xdefault"`,
}

// Capabilities a client may support. Known capabilities are defined here, in
// this schema, but this is not a closed set: any client can define its own,
// additional capabilities.
export struct ClientCapabilities {
    export experimental: {string: any} `json:"experimental,omitempty" xml:"Experimental,xdefault"`,
    export extensions: {string: any} `json:"extensions,omitempty" xml:"Extensions,xdefault"`,
    export roots: struct { export list_changed: boolean `json:"listChanged,omitempty" xml:"ListChanged,xdefault"` } `json:"roots,omitempty" xml:"Roots,xdefault"`,
    export roots_v2: &RootCapabilities `json:"-" xml:"RootsV2,xdefault"`,
    export sampling: &SamplingCapabilities `json:"sampling,omitempty" xml:"Sampling,xdefault"`,
    export elicitation: &ElicitationCapabilities `json:"elicitation,omitempty" xml:"Elicitation,xdefault"`,
}

// AddExtension adds an extension with the given name and settings.
// If settings is nil, an empty map is used to ensure valid JSON serialization
// (the spec requires an object, not null).
// The settings map should not be modified after the call.
export function (mutable c: &ClientCapabilities).add_extension(name: string, mutable settings: {string: any}) {
    if c.extensions == nil {
        c.extensions = ({string: any})::new()
    }
    if settings == nil {
        settings = ({string: any})::new()
    }
    c.extensions[name] = settings
}

// clone returns a copy of the ClientCapabilities.
// Values in the Extensions and Experimental maps are shallow-copied.
function (c: &ClientCapabilities).clone() -> &ClientCapabilities {
    let mutable cp = *c
    cp.experimental = maps::clone(c.experimental)
    cp.extensions = maps::clone(c.extensions)
    cp.roots_v2 = shallow_clone(c.roots_v2)
    if c.sampling != nil {
        let mutable x = *c.sampling
        x.tools = shallow_clone(c.sampling.tools)
        x.context = shallow_clone(c.sampling.context)
        cp.sampling = &x
    }
    if c.elicitation != nil {
        let mutable x_1 = *c.elicitation
        x_1.form = shallow_clone(c.elicitation.form)
        x_1.url = shallow_clone(c.elicitation.url)
        cp.elicitation = &x_1
    }
    return &cp
}

// shallowClone returns a shallow clone of *p, or nil if p is nil.
function shallow_clone<T>(p: &T) -> &T {
    if p == nil {
        return nil
    }
    let x = *p
    return &x
}

function (c: &ClientCapabilities).to_v2() -> &ClientCapabilitiesV2 {
    return &ClientCapabilitiesV2 { ClientCapabilities: *c, roots: c.roots_v2 }
}

// clientCapabilitiesV2 is a version of ClientCapabilities that fixes the bug
// described in #607: Roots should have been a pointer to value type
// RootCapabilities.
struct ClientCapabilitiesV2 {
    export ClientCapabilities,
    export roots: &RootCapabilities `json:"roots,omitempty" xml:"Roots,xdefault"`,
}

function (c: &ClientCapabilitiesV2).to_v1() -> &ClientCapabilities {
    let mutable caps = c.ClientCapabilities
    caps.roots_v2 = c.roots
    if caps.roots_v2 != nil {
        caps.roots = *caps.roots_v2
    }
    return &caps
}

export struct CompleteParamsArgument {
    export name: string `json:"name" xml:"Name,xdefault"`,
    export value: string `json:"value" xml:"Value,xdefault"`,
}

// CompleteContext represents additional, optional context for completions.
export struct CompleteContext {
    export arguments: {string: string} `json:"arguments,omitempty" xml:"Arguments,xdefault"`,
}

// CompleteReference represents a completion reference type (ref/prompt ref/resource).
// The Type field determines which other fields are relevant.
export struct CompleteReference {
    export type: string `json:"type" xml:"Type,xdefault"`,
    export name: string `json:"name,omitempty" xml:"Name,xdefault"`,
    export uri: string `json:"uri,omitempty" xml:"URI,xdefault"`,
}

export function (r: &CompleteReference).unmarshal_json(data: [byte]) -> Error {
    type WireCompleteReference = CompleteReference
    let r2: WireCompleteReference = WireCompleteReference {}
    {
        let err = internaljson::unmarshal(data, &r2)
        if err != nil {
            return err
        }
    }
    when r2.type is {
        "ref/prompt" | "ref/resource" => {
            if (r2.type == "ref/prompt") and (r2.uri != "") {
                return fmt::errorf("reference of type %q must not have a URI set", r2.type)
            }
            if (r2.type == "ref/resource") and (r2.name != "") {
                return fmt::errorf("reference of type %q must not have a Name set", r2.type)
            }
        }
        _ => {
            return fmt::errorf("unrecognized content type %q", r2.type)
        }
    }
    *r = (r2 as CompleteReference)
    return nil
}

export function (r: &CompleteReference).marshal_json() -> ([byte], Error) {
    when r.type is {
        "ref/prompt" => {
            if r.uri != "" {
                return (nil, fmt::errorf("reference of type %q must not have a URI set for marshalling", r.type))
            }
        }
        "ref/resource" => {
            if r.name != "" {
                return (nil, fmt::errorf("reference of type %q must not have a Name set for marshalling", r.type))
            }
        }
        _ => {
            return (nil, fmt::errorf("unrecognized reference type %q for marshalling", r.type))
        }
    }
    type WireReference = CompleteReference
    return json::marshal(((*r) as WireReference))
}

export struct CompleteParams {
    export Meta `json:"_meta,omitempty"`,
    export argument: CompleteParamsArgument `json:"argument" xml:"Argument,xdefault"`,
    export context: &CompleteContext `json:"context,omitempty" xml:"Context,xdefault"`,
    export ref: &CompleteReference `json:"ref" xml:"Ref,xdefault"`,
}

function (x: &CompleteParams).is_params() {
}

function (x: &CompleteParams).is_nil() -> boolean {
    return x == nil
}

export struct CompletionResultDetails {
    export has_more: boolean `json:"hasMore,omitempty" xml:"HasMore,xdefault"`,
    export total: integer `json:"total,omitempty" xml:"Total,xdefault"`,
    export values: [string] `json:"values" xml:"Values,xdefault"`,
}

// The server's response to a completion/complete request
export struct CompleteResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export completion: CompletionResultDetails `json:"completion" xml:"Completion,xdefault"`,
}

function (self_recv: &CompleteResult).is_result() {
}

function (x: &CompleteResult).is_nil() -> boolean {
    return x == nil
}

// CreateMessageParams holds parameters for a sampling/createMessage request.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct CreateMessageParams {
    export Meta `json:"_meta,omitempty"`,
    export include_context: string `json:"includeContext,omitempty" xml:"IncludeContext,xdefault"`,
    export max_tokens: int64 `json:"maxTokens" xml:"MaxTokens,xdefault"`,
    export messages: [&SamplingMessage] `json:"messages" xml:"Messages,xdefault"`,
    export metadata: any `json:"metadata,omitempty" xml:"Metadata,xdefault"`,
    export model_preferences: &ModelPreferences `json:"modelPreferences,omitempty" xml:"ModelPreferences,xdefault"`,
    export stop_sequences: [string] `json:"stopSequences,omitempty" xml:"StopSequences,xdefault"`,
    export system_prompt: string `json:"systemPrompt,omitempty" xml:"SystemPrompt,xdefault"`,
    export temperature: float `json:"temperature,omitempty" xml:"Temperature,xdefault"`,
}

function (x: &CreateMessageParams).is_params() {
}

function (x: &CreateMessageParams).is_input_request() {
}

function (x: &CreateMessageParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &CreateMessageParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &CreateMessageParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// CreateMessageWithToolsParams is a sampling request that includes tools.
// It extends the basic [CreateMessageParams] fields with tools, tool choice,
// and messages that support array content (for parallel tool calls).
//
// Use with [ServerSession.CreateMessageWithTools].
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct CreateMessageWithToolsParams {
    export Meta `json:"_meta,omitempty"`,
    export include_context: string `json:"includeContext,omitempty" xml:"IncludeContext,xdefault"`,
    export max_tokens: int64 `json:"maxTokens" xml:"MaxTokens,xdefault"`,
    export messages: [&SamplingMessageV2] `json:"messages" xml:"Messages,xdefault"`,
    export metadata: any `json:"metadata,omitempty" xml:"Metadata,xdefault"`,
    export model_preferences: &ModelPreferences `json:"modelPreferences,omitempty" xml:"ModelPreferences,xdefault"`,
    export stop_sequences: [string] `json:"stopSequences,omitempty" xml:"StopSequences,xdefault"`,
    export system_prompt: string `json:"systemPrompt,omitempty" xml:"SystemPrompt,xdefault"`,
    export temperature: float `json:"temperature,omitempty" xml:"Temperature,xdefault"`,
    export tools: [&Tool] `json:"tools,omitempty" xml:"Tools,xdefault"`,
    export tool_choice: &ToolChoice `json:"toolChoice,omitempty" xml:"ToolChoice,xdefault"`,
}

function (x: &CreateMessageWithToolsParams).is_params() {
}

function (x: &CreateMessageWithToolsParams).is_input_request() {
}

function (x: &CreateMessageWithToolsParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &CreateMessageWithToolsParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &CreateMessageWithToolsParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// toBase converts to CreateMessageParams by taking the content block from each
// message. Tools and ToolChoice are dropped. Returns an error if any message
// has multiple content blocks, since SamplingMessage only supports one.
function (p: &CreateMessageWithToolsParams).to_base() -> (&CreateMessageParams, Error) {
    let mutable msgs: [&SamplingMessage] = nil
    for m in p.messages {
        if m.content.length() > 1 {
            return (nil, fmt::errorf("message has %d content blocks; use CreateMessageWithToolsHandler to support multiple content", m.content.length()))
        }
        let mutable content: Content = nil
        if m.content.length() > 0 {
            content = m.content[0]
        }
        msgs = msgs.appending(&SamplingMessage { content: content, role: m.role })
    }
    return (&CreateMessageParams { Meta: p.Meta, include_context: p.include_context, max_tokens: p.max_tokens, messages: msgs, metadata: p.metadata, model_preferences: p.model_preferences, stop_sequences: p.stop_sequences, system_prompt: p.system_prompt, temperature: p.temperature }, nil)
}

// SamplingMessageV2 describes a message issued to or received from an
// LLM API, supporting array content for parallel tool calls. The "V2" refers
// to the 2025-11-25 spec, which changed content from a single block to
// single-or-array. In v2 of the SDK, this will replace [SamplingMessage].
//
// When marshaling, a single-element Content slice is marshaled as a single
// object for compatibility with pre-2025-11-25 implementations. When
// unmarshaling, a single JSON content object is accepted and wrapped in a
// one-element slice.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SamplingMessageV2 {
    export content: [Content] `json:"content" xml:"Content,xdefault"`,
    export role: Role `json:"role" xml:"Role,xdefault"`,
}

let sampling_with_tools_allow = ({string: boolean}) { "text": true, "image": true, "audio": true, "tool_use": true, "tool_result": true }

// MarshalJSON marshals the message. A single-element Content slice is marshaled
// as a single object for backward compatibility.
export function (m: &SamplingMessageV2).marshal_json() -> ([byte], Error) {
    if m.content.length() == 1 {
        return json::marshal(&SamplingMessage { content: m.content[0], role: m.role })
    }
    type Msg = SamplingMessageV2
    return json::marshal((m as (&Msg)))
}

export function (m: &SamplingMessageV2).unmarshal_json(data: [byte]) -> Error {
    type Msg = SamplingMessageV2
    let mutable wire: struct { private Msg, export content: json::RawMessage `json:"content" xml:"Content,xdefault"` } = struct { private Msg, export content: json::RawMessage `json:"content" xml:"Content,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    let mutable err_1: Error = nil
    {
        (wire.Msg.content, err_1) = unmarshal_content(wire.content, sampling_with_tools_allow)
        if err_1 != nil {
            return err_1
        }
    }
    *m = (wire.Msg as SamplingMessageV2)
    return nil
}

// The client's response to a sampling/create_message request from the server.
// The client should inform the user before returning the sampled message, to
// allow them to inspect the response (human in the loop) and decide whether to
// allow the server to see it.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct CreateMessageResult {
    export Meta `json:"_meta,omitempty"`,
    export content: Content `json:"content" xml:"Content,xdefault"`,
    export model: string `json:"model" xml:"Model,xdefault"`,
    export role: Role `json:"role" xml:"Role,xdefault"`,
    export stop_reason: string `json:"stopReason,omitempty" xml:"StopReason,xdefault"`,
}

function (self_recv: &CreateMessageResult).is_result() {
}

function (x: &CreateMessageResult).is_nil() -> boolean {
    return x == nil
}

function (self_recv: &CreateMessageResult).is_input_response() {
}

export function (r: &CreateMessageResult).unmarshal_json(data: [byte]) -> Error {
    type Result_1 = CreateMessageResult
    let mutable wire: struct { private Result_1, export content: &WireContent `json:"content" xml:"Content,xdefault"` } = struct { private Result_1, export content: &WireContent `json:"content" xml:"Content,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    let mutable err_1: Error = nil
    {
        (wire.Result_1.content, err_1) = content_from_wire(wire.content, ({string: boolean}) { "text": true, "image": true, "audio": true })
        if err_1 != nil {
            return err_1
        }
    }
    *r = (wire.Result_1 as CreateMessageResult)
    return nil
}

// CreateMessageWithToolsResult is the client's response to a
// sampling/create_message request that included tools. Content is a slice to
// support parallel tool calls (multiple tool_use blocks in one response).
//
// Use [ServerSession.CreateMessageWithTools] to send a sampling request with
// tools and receive this result type.
//
// When unmarshaling, a single JSON content object is accepted and wrapped in a
// one-element slice, for compatibility with clients that return a single block.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct CreateMessageWithToolsResult {
    export Meta `json:"_meta,omitempty"`,
    export content: [Content] `json:"content" xml:"Content,xdefault"`,
    export model: string `json:"model" xml:"Model,xdefault"`,
    export role: Role `json:"role" xml:"Role,xdefault"`,
    export stop_reason: string `json:"stopReason,omitempty" xml:"StopReason,xdefault"`,
}

// createMessageWithToolsResultAllow lists content types valid in assistant responses.
// tool_result is excluded: it only appears in user messages.
let create_message_with_tools_result_allow = ({string: boolean}) { "text": true, "image": true, "audio": true, "tool_use": true }

function (self_recv: &CreateMessageWithToolsResult).is_result() {
}

function (x: &CreateMessageWithToolsResult).is_nil() -> boolean {
    return x == nil
}

function (self_recv: &CreateMessageWithToolsResult).is_input_response() {
}

// MarshalJSON marshals the result. When Content has a single element, it is
// marshaled as a single object for compatibility with pre-2025-11-25
// implementations that expect a single content block.
export function (r: &CreateMessageWithToolsResult).marshal_json() -> ([byte], Error) {
    if r.content.length() == 1 {
        return json::marshal(&CreateMessageResult { Meta: r.Meta, content: r.content[0], model: r.model, role: r.role, stop_reason: r.stop_reason })
    }
    type Result_1 = CreateMessageWithToolsResult
    return json::marshal((r as (&Result_1)))
}

export function (r: &CreateMessageWithToolsResult).unmarshal_json(data: [byte]) -> Error {
    type Result_1 = CreateMessageWithToolsResult
    let mutable wire: struct { private Result_1, export content: json::RawMessage `json:"content" xml:"Content,xdefault"` } = struct { private Result_1, export content: json::RawMessage `json:"content" xml:"Content,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    let mutable err_1: Error = nil
    {
        (wire.Result_1.content, err_1) = unmarshal_content(wire.content, create_message_with_tools_result_allow)
        if err_1 != nil {
            return err_1
        }
    }
    *r = (wire.Result_1 as CreateMessageWithToolsResult)
    return nil
}

// toWithTools converts a CreateMessageResult to CreateMessageWithToolsResult.
function (r: &CreateMessageResult).to_with_tools() -> &CreateMessageWithToolsResult {
    let mutable content: [Content] = nil
    if r.content != nil {
        content = ([Content]) { r.content }
    }
    return &CreateMessageWithToolsResult { Meta: r.Meta, content: content, model: r.model, role: r.role, stop_reason: r.stop_reason }
}

export struct GetPromptParams {
    export Meta `json:"_meta,omitempty"`,
    export arguments: {string: string} `json:"arguments,omitempty" xml:"Arguments,xdefault"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export input_responses: InputResponseMap `json:"inputResponses,omitempty" xml:"InputResponses,xdefault"`,
    export request_state: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
}

function (x: &GetPromptParams).is_params() {
}

function (x: &GetPromptParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &GetPromptParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &GetPromptParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// The server's response to a prompts/get request from the client.
export struct GetPromptResult {
    export Meta `json:"_meta,omitempty"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export messages: [&PromptMessage] `json:"messages" xml:"Messages,xdefault"`,
    export input_requests_field: InputRequestMap `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    export request_state_field: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
    result_type: ResultType,
}

function (self_recv: &GetPromptResult).is_result() {
}

function (x: &GetPromptResult).is_nil() -> boolean {
    return x == nil
}

function (mutable r: &GetPromptResult).set_result_type(rt: ResultType) {
    r.result_type = rt
}

function (r: &GetPromptResult).request_state() -> string {
    return r.request_state_field
}

function (r: &GetPromptResult).input_requests() -> {string: InputRequest} {
    if r == nil {
        return nil
    }
    return r.input_requests_field
}

function (r: &GetPromptResult).has_content() -> boolean {
    return r.messages.length() > 0
}

// NeedsInput reports whether this result requires further client input.
// See [CallToolResult.NeedsInput] for details.
export function (r: &GetPromptResult).needs_input() -> boolean {
    return r.result_type == RESULT_TYPE_INPUT_REQUIRED
}

export function (x: &GetPromptResult).marshal_json() -> ([byte], Error) {
    type Res = GetPromptResult
    struct Wire {
        private Res,
        export result_type: ResultType `json:"resultType,omitempty" xml:"ResultType,xdefault"`,
        export input_requests: json::RawMessage `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    }
    let mutable w = Wire { Res: ((*x) as Res), result_type: x.result_type }
    if x.input_requests_field != nil {
        let (ir, err) = json::marshal(x.input_requests_field)
        if err != nil {
            return (nil, err)
        }
        w.input_requests = ir
    }
    return json::marshal(w)
}

export function (x: &GetPromptResult).unmarshal_json(data: [byte]) -> Error {
    type Res = GetPromptResult
    let mutable wire: struct { private Res, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } = struct { private Res, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } {}
    {
        let err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    wire.Res.result_type = wire.result_type
    *x = (wire.Res as GetPromptResult)
    return nil
}

// InitializeParams is sent by the client to initialize the session.
export struct InitializeParams {
    export Meta `json:"_meta,omitempty"`,
    export capabilities: &ClientCapabilities `json:"capabilities" xml:"Capabilities,xdefault"`,
    export client_info: &Implementation `json:"clientInfo" xml:"ClientInfo,xdefault"`,
    export protocol_version: string `json:"protocolVersion" xml:"ProtocolVersion,xdefault"`,
}

function (p: &InitializeParams).to_v2() -> &InitializeParamsV2 {
    return &InitializeParamsV2 { InitializeParams: *p, capabilities: p.capabilities.to_v2() }
}

// initializeParamsV2 works around the mistake in #607: Capabilities.Roots
// should have been a pointer.
struct InitializeParamsV2 {
    export InitializeParams,
    export capabilities: &ClientCapabilitiesV2 `json:"capabilities" xml:"Capabilities,xdefault"`,
}

function (p: &InitializeParamsV2).to_v1() -> &InitializeParams {
    let mutable p1 = p.InitializeParams
    if p.capabilities != nil {
        p1.capabilities = p.capabilities.to_v1()
    }
    return &p1
}

function (x: &InitializeParams).is_params() {
}

function (x: &InitializeParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &InitializeParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &InitializeParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// InitializeResult is sent by the server in response to an initialize request
// from the client.
export struct InitializeResult {
    export Meta `json:"_meta,omitempty"`,
    export capabilities: &ServerCapabilities `json:"capabilities" xml:"Capabilities,xdefault"`,
    export instructions: string `json:"instructions,omitempty" xml:"Instructions,xdefault"`,
    export protocol_version: string `json:"protocolVersion" xml:"ProtocolVersion,xdefault"`,
    export server_info: &Implementation `json:"serverInfo" xml:"ServerInfo,xdefault"`,
}

function (self_recv: &InitializeResult).is_result() {
}

function (x: &InitializeResult).is_nil() -> boolean {
    return x == nil
}

export struct InitializedParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &InitializedParams).is_params() {
}

function (x: &InitializedParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &InitializedParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &InitializedParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

export struct ListPromptsParams {
    export Meta `json:"_meta,omitempty"`,
    export cursor: string `json:"cursor,omitempty" xml:"Cursor,xdefault"`,
}

export struct DiscoverParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &DiscoverParams).is_params() {
}

function (x: &DiscoverParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &DiscoverParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &DiscoverParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

export struct DiscoverResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export supported_versions: [string] `json:"supportedVersions" xml:"SupportedVersions,xdefault"`,
    export capabilities: &ServerCapabilities `json:"capabilities" xml:"Capabilities,xdefault"`,
    export instructions: string `json:"instructions,omitempty" xml:"Instructions,xdefault"`,
}

function (self_recv: &DiscoverResult).is_result() {
}

function (x: &DiscoverResult).is_nil() -> boolean {
    return x == nil
}

function (x: &ListPromptsParams).is_params() {
}

function (x: &ListPromptsParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ListPromptsParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ListPromptsParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

function (x: &ListPromptsParams).cursor_ptr() -> &string {
    return &x.cursor
}

// CacheableResult is a result that supports a time-to-live (TTL) hint for
// client-side caching.
export interface CacheableResult extends Result {
    function get_ttl_ms() -> integer
    function get_cache_scope() -> string
}

// Cacheable describes a result that supports a time-to-live (TTL) hint for
// client-side caching.
export struct Cacheable {
    export ttl_ms: integer `json:"ttlMs" xml:"TTLMs,xdefault"`,
    export cache_scope: string `json:"cacheScope" xml:"CacheScope,xdefault"`,
}

// GetTTLMs returns the TTL hint in milliseconds.
export function (c: Cacheable).get_ttl_ms() -> integer {
    return c.ttl_ms
}

// GetCacheScope returns the cache scope.
export function (c: Cacheable).get_cache_scope() -> string {
    return c.cache_scope
}

// normalize fills in the protocol default for any cache field left
// unset. An absent cacheScope means "public", but the field is required on the
// wire, so the default is materialized here rather than sent empty.
//
// Values already present are preserved: this must not undo a decision made by
// a resource handler or by [ServerOptions.SetCacheable].
function (mutable c: &Cacheable).normalize() {
    if c.cache_scope == "" {
        c.cache_scope = "public"
    }
}

// The server's response to a prompts/list request from the client.
export struct ListPromptsResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export next_cursor: string `json:"nextCursor,omitempty" xml:"NextCursor,xdefault"`,
    export prompts: [&Prompt] `json:"prompts" xml:"Prompts,xdefault"`,
}

function (x: &ListPromptsResult).is_result() {
}

function (x: &ListPromptsResult).is_nil() -> boolean {
    return x == nil
}

function (x: &ListPromptsResult).next_cursor_ptr() -> &string {
    return &x.next_cursor
}

export struct ListResourceTemplatesParams {
    export Meta `json:"_meta,omitempty"`,
    export cursor: string `json:"cursor,omitempty" xml:"Cursor,xdefault"`,
}

function (x: &ListResourceTemplatesParams).is_params() {
}

function (x: &ListResourceTemplatesParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ListResourceTemplatesParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ListResourceTemplatesParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

function (x: &ListResourceTemplatesParams).cursor_ptr() -> &string {
    return &x.cursor
}

// The server's response to a resources/templates/list request from the client.
export struct ListResourceTemplatesResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export next_cursor: string `json:"nextCursor,omitempty" xml:"NextCursor,xdefault"`,
    export resource_templates: [&ResourceTemplate] `json:"resourceTemplates" xml:"ResourceTemplates,xdefault"`,
}

function (x: &ListResourceTemplatesResult).is_result() {
}

function (x: &ListResourceTemplatesResult).is_nil() -> boolean {
    return x == nil
}

function (x: &ListResourceTemplatesResult).next_cursor_ptr() -> &string {
    return &x.next_cursor
}

export struct ListResourcesParams {
    export Meta `json:"_meta,omitempty"`,
    export cursor: string `json:"cursor,omitempty" xml:"Cursor,xdefault"`,
}

function (x: &ListResourcesParams).is_params() {
}

function (x: &ListResourcesParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ListResourcesParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ListResourcesParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

function (x: &ListResourcesParams).cursor_ptr() -> &string {
    return &x.cursor
}

// The server's response to a resources/list request from the client.
export struct ListResourcesResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export next_cursor: string `json:"nextCursor,omitempty" xml:"NextCursor,xdefault"`,
    export resources: [&Resource] `json:"resources" xml:"Resources,xdefault"`,
}

function (x: &ListResourcesResult).is_result() {
}

function (x: &ListResourcesResult).is_nil() -> boolean {
    return x == nil
}

function (x: &ListResourcesResult).next_cursor_ptr() -> &string {
    return &x.next_cursor
}

// ListRootsParams holds parameters for a roots/list request.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct ListRootsParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &ListRootsParams).is_params() {
}

function (x: &ListRootsParams).is_input_request() {
}

function (x: &ListRootsParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ListRootsParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ListRootsParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// The client's response to a roots/list request from the server. This result
// contains an array of Root objects, each representing a root directory or file
// that the server can operate on.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct ListRootsResult {
    export Meta `json:"_meta,omitempty"`,
    export roots: [&Root] `json:"roots" xml:"Roots,xdefault"`,
}

function (self_recv: &ListRootsResult).is_result() {
}

function (x: &ListRootsResult).is_nil() -> boolean {
    return x == nil
}

function (self_recv: &ListRootsResult).is_input_response() {
}

export struct ListToolsParams {
    export Meta `json:"_meta,omitempty"`,
    export cursor: string `json:"cursor,omitempty" xml:"Cursor,xdefault"`,
}

function (x: &ListToolsParams).is_params() {
}

function (x: &ListToolsParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ListToolsParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ListToolsParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

function (x: &ListToolsParams).cursor_ptr() -> &string {
    return &x.cursor
}

// The server's response to a tools/list request from the client.
export struct ListToolsResult {
    private CompleteResultWithType,
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export next_cursor: string `json:"nextCursor,omitempty" xml:"NextCursor,xdefault"`,
    export tools: [&Tool] `json:"tools" xml:"Tools,xdefault"`,
}

function (x: &ListToolsResult).is_result() {
}

function (x: &ListToolsResult).is_nil() -> boolean {
    return x == nil
}

function (x: &ListToolsResult).next_cursor_ptr() -> &string {
    return &x.next_cursor
}

// The severity of a log message.
//
// These map to syslog message severities, as specified in RFC-5424:
// https://datatracker.ietf.org/doc/html/rfc5424#section-6.2.1
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export type LoggingLevel = string

// LoggingMessageParams holds the parameters for a notifications/message
// notification.
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct LoggingMessageParams {
    export Meta `json:"_meta,omitempty"`,
    export data: any `json:"data" xml:"Data,xdefault"`,
    export level: LoggingLevel `json:"level" xml:"Level,xdefault"`,
    export logger: string `json:"logger,omitempty" xml:"Logger,xdefault"`,
}

function (x: &LoggingMessageParams).is_params() {
}

function (x: &LoggingMessageParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &LoggingMessageParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &LoggingMessageParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// Hints to use for model selection.
//
// Keys not declared here are currently left unspecified by the spec and are up
// to the client to interpret.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct ModelHint {
    export name: string `json:"name,omitempty" xml:"Name,xdefault"`,
}

// The server's preferences for model selection, requested of the client during
// sampling.
//
// Because LLMs can vary along multiple dimensions, choosing the "best" model is
// rarely straightforward. Different models excel in different areas—some are
// faster but less capable, others are more capable but more expensive, and so
// on. This interface allows servers to express their priorities across multiple
// dimensions to help clients make an appropriate selection for their use case.
//
// These preferences are always advisory. The client may ignore them. It is also
// up to the client to decide how to interpret these preferences and how to
// balance them against other considerations.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct ModelPreferences {
    export cost_priority: float `json:"costPriority,omitempty" xml:"CostPriority,xdefault"`,
    export hints: [&ModelHint] `json:"hints,omitempty" xml:"Hints,xdefault"`,
    export intelligence_priority: float `json:"intelligencePriority,omitempty" xml:"IntelligencePriority,xdefault"`,
    export speed_priority: float `json:"speedPriority,omitempty" xml:"SpeedPriority,xdefault"`,
}

export struct PingParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &PingParams).is_params() {
}

function (x: &PingParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &PingParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &PingParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

export struct ProgressNotificationParams {
    export Meta `json:"_meta,omitempty"`,
    export progress_token: any `json:"progressToken" xml:"ProgressToken,xdefault"`,
    export message: string `json:"message,omitempty" xml:"Message,xdefault"`,
    export progress: float `json:"progress" xml:"Progress,xdefault"`,
    export total: float `json:"total,omitempty" xml:"Total,xdefault"`,
}

function (x: &ProgressNotificationParams).is_params() {
}

function (x: &ProgressNotificationParams).is_nil() -> boolean {
    return x == nil
}

// IconTheme specifies the theme an icon is designed for.
export type IconTheme = string

// IconThemeLight indicates the icon is designed for a light background.
export const ICON_THEME_LIGHT: IconTheme = "light"
// IconThemeDark indicates the icon is designed for a dark background.
export const ICON_THEME_DARK: IconTheme = "dark"

// Icon provides visual identifiers for their resources, tools, prompts, and implementations
// See [/specification/draft/basic/index#icons] for notes on icons
//
// TODO(iamsurajbobade): update specification url from draft.
export struct Icon {
    export source: string `json:"src" xml:"Source,xdefault"`,
    export mime_type: string `json:"mimeType,omitempty" xml:"MIMEType,xdefault"`,
    export sizes: [string] `json:"sizes,omitempty" xml:"Sizes,xdefault"`,
    export theme: IconTheme `json:"theme,omitempty" xml:"Theme,xdefault"`,
}

// A prompt or prompt template that the server offers.
export struct Prompt {
    export Meta `json:"_meta,omitempty"`,
    export arguments: [&PromptArgument] `json:"arguments,omitempty" xml:"Arguments,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export icons: [Icon] `json:"icons,omitempty" xml:"Icons,xdefault"`,
}

// Describes an argument that a prompt can accept.
export struct PromptArgument {
    export name: string `json:"name" xml:"Name,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export required: boolean `json:"required,omitempty" xml:"Required,xdefault"`,
}

export struct PromptListChangedParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &PromptListChangedParams).is_params() {
}

function (x: &PromptListChangedParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &PromptListChangedParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &PromptListChangedParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// Describes a message returned as part of a prompt.
//
// This is similar to SamplingMessage, but also supports the embedding of
// resources from the MCP server.
export struct PromptMessage {
    export content: Content `json:"content" xml:"Content,xdefault"`,
    export role: Role `json:"role" xml:"Role,xdefault"`,
}

// UnmarshalJSON handles the unmarshalling of content into the Content
// interface.
export function (m: &PromptMessage).unmarshal_json(data: [byte]) -> Error {
    type Msg = PromptMessage
    let mutable wire: struct { private Msg, export content: &WireContent `json:"content" xml:"Content,xdefault"` } = struct { private Msg, export content: &WireContent `json:"content" xml:"Content,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    let mutable err_1: Error = nil
    {
        (wire.Msg.content, err_1) = content_from_wire(wire.content, nil)
        if err_1 != nil {
            return err_1
        }
    }
    *m = (wire.Msg as PromptMessage)
    return nil
}

export struct ReadResourceParams {
    export Meta `json:"_meta,omitempty"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
    export input_responses: InputResponseMap `json:"inputResponses,omitempty" xml:"InputResponses,xdefault"`,
    export request_state: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
}

function (x: &ReadResourceParams).is_params() {
}

function (x: &ReadResourceParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ReadResourceParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ReadResourceParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// The server's response to a resources/read request from the client.
export struct ReadResourceResult {
    export Meta `json:"_meta,omitempty"`,
    export Cacheable,
    export contents: [&ResourceContents] `json:"contents" xml:"Contents,xdefault"`,
    export input_requests_field: InputRequestMap `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    export request_state_field: string `json:"requestState,omitempty" xml:"RequestState,xdefault"`,
    result_type: ResultType,
    retried: boolean,
}

function (self_recv: &ReadResourceResult).is_result() {
}

function (x: &ReadResourceResult).is_nil() -> boolean {
    return x == nil
}

function (mutable r: &ReadResourceResult).set_result_type(rt: ResultType) {
    r.result_type = rt
}

function (mutable r: &ReadResourceResult).mark_retried() {
    r.retried = true
}

function (r: &ReadResourceResult).request_state() -> string {
    return r.request_state_field
}

function (r: &ReadResourceResult).input_requests() -> {string: InputRequest} {
    if r == nil {
        return nil
    }
    return r.input_requests_field
}

function (r: &ReadResourceResult).has_content() -> boolean {
    return r.contents.length() > 0
}

// NeedsInput reports whether this result requires further client input.
// See [CallToolResult.NeedsInput] for details.
export function (r: &ReadResourceResult).needs_input() -> boolean {
    return r.result_type == RESULT_TYPE_INPUT_REQUIRED
}

export function (x: &ReadResourceResult).marshal_json() -> ([byte], Error) {
    type Res = ReadResourceResult
    struct Wire {
        private Res,
        export result_type: ResultType `json:"resultType,omitempty" xml:"ResultType,xdefault"`,
        export input_requests: json::RawMessage `json:"inputRequests,omitempty" xml:"InputRequests,xdefault"`,
    }
    let mutable w = Wire { Res: ((*x) as Res), result_type: x.result_type }
    if x.input_requests_field != nil {
        let (ir, err) = json::marshal(x.input_requests_field)
        if err != nil {
            return (nil, err)
        }
        w.input_requests = ir
    }
    return json::marshal(w)
}

export function (x: &ReadResourceResult).unmarshal_json(data: [byte]) -> Error {
    type Res = ReadResourceResult
    let mutable wire: struct { private Res, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } = struct { private Res, export result_type: ResultType `json:"resultType" xml:"ResultType,xdefault"` } {}
    {
        let err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    wire.Res.result_type = wire.result_type
    *x = (wire.Res as ReadResourceResult)
    return nil
}

// A known resource that the server is capable of reading.
export struct Resource {
    export Meta `json:"_meta,omitempty"`,
    export annotations: &Annotations `json:"annotations,omitempty" xml:"Annotations,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export mime_type: string `json:"mimeType,omitempty" xml:"MIMEType,xdefault"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export size: int64 `json:"size,omitempty" xml:"Size,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
    export icons: [Icon] `json:"icons,omitempty" xml:"Icons,xdefault"`,
}

export struct ResourceListChangedParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &ResourceListChangedParams).is_params() {
}

function (x: &ResourceListChangedParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ResourceListChangedParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ResourceListChangedParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// A template description for resources available on the server.
export struct ResourceTemplate {
    export Meta `json:"_meta,omitempty"`,
    export annotations: &Annotations `json:"annotations,omitempty" xml:"Annotations,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export mime_type: string `json:"mimeType,omitempty" xml:"MIMEType,xdefault"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export uri_template: string `json:"uriTemplate" xml:"URITemplate,xdefault"`,
    export icons: [Icon] `json:"icons,omitempty" xml:"Icons,xdefault"`,
}

// The sender or recipient of messages and data in a conversation.
export type Role = string

// Represents a root directory or file that the server can operate on.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct Root {
    export Meta `json:"_meta,omitempty"`,
    export name: string `json:"name,omitempty" xml:"Name,xdefault"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
}

// RootsListChangedParams holds parameters for a notifications/roots/list_changed
// notification.
//
// Deprecated: the roots feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct RootsListChangedParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &RootsListChangedParams).is_params() {
}

function (x: &RootsListChangedParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &RootsListChangedParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &RootsListChangedParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// SamplingCapabilities describes the client's support for sampling.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SamplingCapabilities {
    export context: &SamplingContextCapabilities `json:"context,omitempty" xml:"Context,xdefault"`,
    export tools: &SamplingToolsCapabilities `json:"tools,omitempty" xml:"Tools,xdefault"`,
}

// SamplingContextCapabilities indicates the client supports context inclusion.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SamplingContextCapabilities {
}

// SamplingToolsCapabilities indicates the client supports tool use in sampling.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SamplingToolsCapabilities {
}

// ToolChoice controls how the model uses tools during sampling.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct ToolChoice {
    export mode: string `json:"mode,omitempty" xml:"Mode,xdefault"`,
}

// ElicitationCapabilities describes the capabilities for elicitation.
//
// If neither Form nor URL is set, the 'Form' capability is assumed.
export struct ElicitationCapabilities {
    export form: &FormElicitationCapabilities `json:"form,omitempty" xml:"Form,xdefault"`,
    export url: &URLElicitationCapabilities `json:"url,omitempty" xml:"URL,xdefault"`,
}

// FormElicitationCapabilities describes capabilities for form elicitation.
export struct FormElicitationCapabilities {
}

// URLElicitationCapabilities describes capabilities for url elicitation.
export struct URLElicitationCapabilities {
}

// Describes a message issued to or received from an LLM API.
//
// For assistant messages, Content may be text, image, audio, or tool_use.
// For user messages, Content may be text, image, audio, or tool_result.
//
// Deprecated: the sampling feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SamplingMessage {
    export content: Content `json:"content" xml:"Content,xdefault"`,
    export role: Role `json:"role" xml:"Role,xdefault"`,
}

// UnmarshalJSON handles the unmarshalling of content into the Content
// interface.
export function (m: &SamplingMessage).unmarshal_json(data: [byte]) -> Error {
    type Msg = SamplingMessage
    let mutable wire: struct { private Msg, export content: &WireContent `json:"content" xml:"Content,xdefault"` } = struct { private Msg, export content: &WireContent `json:"content" xml:"Content,xdefault"` } {}
    {
        let mutable err = internaljson::unmarshal(data, &wire)
        if err != nil {
            return err
        }
    }
    let mutable err_1: Error = nil
    {
        (wire.Msg.content, err_1) = content_from_wire(wire.content, ({string: boolean}) { "text": true, "image": true, "audio": true, "tool_use": true, "tool_result": true })
        if err_1 != nil {
            return err_1
        }
    }
    *m = (wire.Msg as SamplingMessage)
    return nil
}

// SetLoggingLevelParams holds parameters for a logging/setLevel request.
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct SetLoggingLevelParams {
    export Meta `json:"_meta,omitempty"`,
    export level: LoggingLevel `json:"level" xml:"Level,xdefault"`,
}

function (x: &SetLoggingLevelParams).is_params() {
}

function (x: &SetLoggingLevelParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &SetLoggingLevelParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &SetLoggingLevelParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// Definition for a tool the client can call.
export struct Tool {
    export Meta `json:"_meta,omitempty"`,
    export annotations: &ToolAnnotations `json:"annotations,omitempty" xml:"Annotations,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export input_schema: any `json:"inputSchema" xml:"InputSchema,xdefault"`,
    export name: string `json:"name" xml:"Name,xdefault"`,
    export output_schema: any `json:"outputSchema,omitempty" xml:"OutputSchema,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export icons: [Icon] `json:"icons,omitempty" xml:"Icons,xdefault"`,
}

// Additional properties describing a Tool to clients.
//
// NOTE: all properties in ToolAnnotations are hints. They are not
// guaranteed to provide a faithful description of tool behavior (including
// descriptive properties like title).
//
// Clients should never make tool use decisions based on ToolAnnotations
// received from untrusted servers.
export struct ToolAnnotations {
    export destructive_hint: &boolean `json:"destructiveHint,omitempty" xml:"DestructiveHint,xdefault"`,
    export idempotent_hint: boolean `json:"idempotentHint" xml:"IdempotentHint,xdefault"`,
    export open_world_hint: &boolean `json:"openWorldHint,omitempty" xml:"OpenWorldHint,xdefault"`,
    export read_only_hint: boolean `json:"readOnlyHint" xml:"ReadOnlyHint,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
}

// MarshalJSON implements [json.Marshaler] for ToolAnnotations.
export function (t: ToolAnnotations).marshal_json() -> ([byte], Error) {
    type Nomethod = ToolAnnotations
    return json::marshal((t as Nomethod))
}

export struct ToolListChangedParams {
    export Meta `json:"_meta,omitempty"`,
}

function (x: &ToolListChangedParams).is_params() {
}

function (x: &ToolListChangedParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ToolListChangedParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ToolListChangedParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// Sent from the client to request resources/updated notifications from the
// server whenever a particular resource changes.
export struct SubscribeParams {
    export Meta `json:"_meta,omitempty"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
}

function (x: &SubscribeParams).is_params() {
}

function (x: &SubscribeParams).is_nil() -> boolean {
    return x == nil
}

// Sent from the client to request cancellation of resources/updated
// notifications from the server. This should follow a previous
// resources/subscribe request.
export struct UnsubscribeParams {
    export Meta `json:"_meta,omitempty"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
}

function (x: &UnsubscribeParams).is_params() {
}

function (x: &UnsubscribeParams).is_nil() -> boolean {
    return x == nil
}

// A notification from the server to the client, informing it that a resource
// has changed and may need to be read again. This should only be sent if the
// client previously sent a resources/subscribe request.
export struct ResourceUpdatedNotificationParams {
    export Meta `json:"_meta,omitempty"`,
    export uri: string `json:"uri" xml:"URI,xdefault"`,
}

function (x: &ResourceUpdatedNotificationParams).is_params() {
}

function (x: &ResourceUpdatedNotificationParams).is_nil() -> boolean {
    return x == nil
}

// NotificationSubscriptions describes the set of server-to-client
// notifications a client wishes to receive on a [SubscriptionsListenParams]
// stream. Each field is an explicit opt-in: a server MUST NOT push
// notifications of a type the client did not request.
export struct NotificationSubscriptions {
    export tools_list_changed: boolean `json:"toolsListChanged,omitempty" xml:"ToolsListChanged,xdefault"`,
    export prompts_list_changed: boolean `json:"promptsListChanged,omitempty" xml:"PromptsListChanged,xdefault"`,
    export resources_list_changed: boolean `json:"resourcesListChanged,omitempty" xml:"ResourcesListChanged,xdefault"`,
    export resource_subscriptions: [string] `json:"resourceSubscriptions,omitempty" xml:"ResourceSubscriptions,xdefault"`,
}

// SubscriptionsListenParams are the parameters for the
// "subscriptions/listen" RPC.
export struct SubscriptionsListenParams {
    export Meta `json:"_meta,omitempty"`,
    export notifications: &NotificationSubscriptions `json:"notifications" xml:"Notifications,xdefault"`,
}

function (x: &SubscriptionsListenParams).is_params() {
}

function (x: &SubscriptionsListenParams).is_nil() -> boolean {
    return x == nil
}

// SubscriptionsAcknowledgedParams are the parameters for the
// "notifications/subscriptions/acknowledged" notification, which the server
// MUST send as the first message on a subscriptions/listen stream. It carries
// the subset of the requested [NotificationSubscriptions] that the server has
// agreed to honor.
export struct SubscriptionsAcknowledgedParams {
    export Meta `json:"_meta,omitempty"`,
    export notifications: NotificationSubscriptions `json:"notifications" xml:"Notifications,xdefault"`,
}

function (x: &SubscriptionsAcknowledgedParams).is_params() {
}

function (x: &SubscriptionsAcknowledgedParams).is_nil() -> boolean {
    return x == nil
}

// SubscriptionsListenResult is the response to a "subscriptions/listen"
// request, signalling that the subscription has ended gracefully (for example,
// during server shutdown). Because the listen stream is long-lived, this
// result is sent only when the server tears the subscription down; an abrupt
// transport close carries no response.
export struct SubscriptionsListenResult {
    private CompleteResultWithType,
    export Meta `json:"_meta"`,
}

function (self_recv: &SubscriptionsListenResult).is_result() {
}

function (x: &SubscriptionsListenResult).is_nil() -> boolean {
    return x == nil
}

// A request from the server to elicit additional information from the user via the client.
export struct ElicitParams {
    export Meta `json:"_meta,omitempty"`,
    export mode: string `json:"mode" xml:"Mode,xdefault"`,
    export message: string `json:"message" xml:"Message,xdefault"`,
    export requested_schema: any `json:"requestedSchema,omitempty" xml:"RequestedSchema,xdefault"`,
    export url: string `json:"url,omitempty" xml:"URL,xdefault"`,
    export elicitation_id: string `json:"elicitationId,omitempty" xml:"ElicitationID,xdefault"`,
}

function (x: &ElicitParams).is_params() {
}

function (x: &ElicitParams).is_input_request() {
}

function (x: &ElicitParams).is_nil() -> boolean {
    return x == nil
}

export function (x: &ElicitParams).get_progress_token() -> any {
    return get_progress_token(x)
}

export function (x: &ElicitParams).set_progress_token(t: any) {
    set_progress_token(x, t)
}

// inferElicitMode returns x with Mode populated by inference if it was empty.
// Mode is inferred as "url" when URL or ElicitationID is set, otherwise "form".
function (x: &ElicitParams).infer_elicit_mode() -> &ElicitParams {
    if (x == nil) or (x.mode != "") {
        return x
    }
    let mutable x2 = *x
    if (x.url != "") or (x.elicitation_id != "") {
        x2.mode = "url"
    } else {
        x2.mode = "form"
    }
    return &x2
}

// The client's response to an elicitation/create request from the server.
export struct ElicitResult {
    export Meta `json:"_meta,omitempty"`,
    export action: string `json:"action" xml:"Action,xdefault"`,
    export content: {string: any} `json:"content,omitempty" xml:"Content,xdefault"`,
}

function (self_recv: &ElicitResult).is_result() {
}

function (x: &ElicitResult).is_nil() -> boolean {
    return x == nil
}

function (self_recv: &ElicitResult).is_input_response() {
}

// ElicitationCompleteParams is sent from the server to the client, informing it that an out-of-band elicitation interaction has completed.
export struct ElicitationCompleteParams {
    export Meta `json:"_meta,omitempty"`,
    export elicitation_id: string `json:"elicitationId" xml:"ElicitationID,xdefault"`,
}

function (x: &ElicitationCompleteParams).is_params() {
}

function (x: &ElicitationCompleteParams).is_nil() -> boolean {
    return x == nil
}

// An Implementation describes the name and version of an MCP implementation, with
// optional display metadata.
export struct Implementation {
    export name: string `json:"name" xml:"Name,xdefault"`,
    export title: string `json:"title,omitempty" xml:"Title,xdefault"`,
    export description: string `json:"description,omitempty" xml:"Description,xdefault"`,
    export version: string `json:"version" xml:"Version,xdefault"`,
    export website_url: string `json:"websiteUrl,omitempty" xml:"WebsiteURL,xdefault"`,
    export icons: [Icon] `json:"icons,omitempty" xml:"Icons,xdefault"`,
}

// CompletionCapabilities describes the server's support for argument autocompletion.
export struct CompletionCapabilities {
}

// LoggingCapabilities describes the server's support for sending log messages to the client.
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation window
// (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export struct LoggingCapabilities {
}

// PromptCapabilities describes the server's support for prompts.
export struct PromptCapabilities {
    export list_changed: boolean `json:"listChanged,omitempty" xml:"ListChanged,xdefault"`,
}

// ResourceCapabilities describes the server's support for resources.
export struct ResourceCapabilities {
    export list_changed: boolean `json:"listChanged,omitempty" xml:"ListChanged,xdefault"`,
    export subscribe: boolean `json:"subscribe,omitempty" xml:"Subscribe,xdefault"`,
}

// ToolCapabilities describes the server's support for tools.
export struct ToolCapabilities {
    export list_changed: boolean `json:"listChanged,omitempty" xml:"ListChanged,xdefault"`,
}

// ServerCapabilities describes capabilities that a server supports.
export struct ServerCapabilities {
    export experimental: {string: any} `json:"experimental,omitempty" xml:"Experimental,xdefault"`,
    export extensions: {string: any} `json:"extensions,omitempty" xml:"Extensions,xdefault"`,
    export completions: &CompletionCapabilities `json:"completions,omitempty" xml:"Completions,xdefault"`,
    export logging: &LoggingCapabilities `json:"logging,omitempty" xml:"Logging,xdefault"`,
    export prompts: &PromptCapabilities `json:"prompts,omitempty" xml:"Prompts,xdefault"`,
    export resources: &ResourceCapabilities `json:"resources,omitempty" xml:"Resources,xdefault"`,
    export tools: &ToolCapabilities `json:"tools,omitempty" xml:"Tools,xdefault"`,
}

// AddExtension adds an extension with the given name and settings.
// If settings is nil, an empty map is used to ensure valid JSON serialization
// (the spec requires an object, not null).
// The settings map should not be modified after the call.
export function (mutable c: &ServerCapabilities).add_extension(name: string, mutable settings: {string: any}) {
    if c.extensions == nil {
        c.extensions = ({string: any})::new()
    }
    if settings == nil {
        settings = ({string: any})::new()
    }
    c.extensions[name] = settings
}

// clone returns a copy of the ServerCapabilities.
// Values in the Extensions and Experimental maps are shallow-copied.
function (c: &ServerCapabilities).clone() -> &ServerCapabilities {
    let mutable cp = *c
    cp.experimental = maps::clone(c.experimental)
    cp.extensions = maps::clone(c.extensions)
    cp.completions = shallow_clone(c.completions)
    cp.logging = shallow_clone(c.logging)
    cp.prompts = shallow_clone(c.prompts)
    cp.resources = shallow_clone(c.resources)
    cp.tools = shallow_clone(c.tools)
    return &cp
}

const METHOD_CALL_TOOL = "tools/call"
const NOTIFICATION_CANCELLED = "notifications/cancelled"
const METHOD_COMPLETE = "completion/complete"
const METHOD_DISCOVER = "server/discover"
const METHOD_CREATE_MESSAGE = "sampling/createMessage"
const METHOD_ELICIT = "elicitation/create"
const NOTIFICATION_ELICITATION_COMPLETE = "notifications/elicitation/complete"
const METHOD_GET_PROMPT = "prompts/get"
const METHOD_INITIALIZE = "initialize"
const NOTIFICATION_INITIALIZED = "notifications/initialized"
const METHOD_LIST_PROMPTS = "prompts/list"
const METHOD_LIST_RESOURCE_TEMPLATES = "resources/templates/list"
const METHOD_LIST_RESOURCES = "resources/list"
const METHOD_LIST_ROOTS = "roots/list"
const METHOD_LIST_TOOLS = "tools/list"
const NOTIFICATION_LOGGING_MESSAGE = "notifications/message"
const METHOD_PING = "ping"
const NOTIFICATION_PROGRESS = "notifications/progress"
const NOTIFICATION_PROMPT_LIST_CHANGED = "notifications/prompts/list_changed"
const METHOD_READ_RESOURCE = "resources/read"
const NOTIFICATION_RESOURCE_LIST_CHANGED = "notifications/resources/list_changed"
const NOTIFICATION_RESOURCE_UPDATED = "notifications/resources/updated"
const NOTIFICATION_ROOTS_LIST_CHANGED = "notifications/roots/list_changed"
const METHOD_SET_LEVEL = "logging/setLevel"
const METHOD_SUBSCRIBE = "resources/subscribe"
const METHOD_SUBSCRIPTIONS_LISTEN = "subscriptions/listen"
const NOTIFICATION_TOOL_LIST_CHANGED = "notifications/tools/list_changed"
const METHOD_UNSUBSCRIBE = "resources/unsubscribe"
const NOTIFICATION_SUBSCRIPTIONS_ACK = "notifications/subscriptions/acknowledged"

// Per-request _meta field names for the >= 2026-07-28 protocol version.
//
// These keys appear inside a Params._meta map and carry information that
// previously came from the initialization handshake (SEP-2575).
// MetaKeyProtocolVersion identifies the MCP protocol version that the
// request follows.
export const META_KEY_PROTOCOL_VERSION = "io.modelcontextprotocol/protocolVersion"
// MetaKeyClientInfo carries the client's [Implementation].
export const META_KEY_CLIENT_INFO = "io.modelcontextprotocol/clientInfo"
// MetaKeyServerInfo carries the server's [Implementation] on responses.
export const META_KEY_SERVER_INFO = "io.modelcontextprotocol/serverInfo"
// MetaKeyClientCapabilities carries the client's [ClientCapabilities].
export const META_KEY_CLIENT_CAPABILITIES = "io.modelcontextprotocol/clientCapabilities"
// MetaKeyLogLevel identifies the desired log level for the request.
//
// Deprecated: the logging feature is deprecated as of protocol version
// 2026-07-28 (SEP-2577). It remains functional during the deprecation
// window (at least twelve months). See
// https://modelcontextprotocol.io/seps/2577-deprecate-roots-sampling-and-logging.
export const META_KEY_LOG_LEVEL = "io.modelcontextprotocol/logLevel"
// MetaKeySubscriptionID identifies the subscriptions/listen request that an
// out-of-band notification belongs to.
export const META_KEY_SUBSCRIPTION_ID = "io.modelcontextprotocol/subscriptionId"

// UnsupportedProtocolVersionData is the SEP-2575 payload carried in the
// `data` field of a JSON-RPC error response with code
// [CodeUnsupportedProtocolVersion]. The server uses it to advertise which
// versions it supports so the client can pick a mutually supported one.
export struct UnsupportedProtocolVersionData {
    export supported: [string] `json:"supported" xml:"Supported,xdefault"`,
    export requested: string `json:"requested" xml:"Requested,xdefault"`,
}

// MissingRequiredClientCapabilityData is the SEP-2575 payload carried in the
// `data` field of a JSON-RPC error response with code
// [CodeMissingRequiredClientCapabilities]. The server uses it to indicate
// which client capabilities are required to process the request but were not
// declared by the client in its per-request `_meta` field.
//
// Handlers that require a specific client capability should inspect the
// per-request [ServerRequest.ClientCapabilities] and return a JSON-RPC error
// populated with this structure when the required capability is missing.
export struct MissingRequiredClientCapabilityData {
    export required_capabilities: &ClientCapabilities `json:"requiredCapabilities" xml:"RequiredCapabilities,xdefault"`,
}
