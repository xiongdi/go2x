// Copyright 2016 The LUCI Authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Package router provides an HTTP router.
//
// It wraps around julienschmidt/httprouter adding support for middlewares and
// subrouters.

module router

import net.http
import strings
import "github.com/julienschmidt/httprouter"

// Router is the main type for the package. To create a Router, use New.
export struct Router {
    hrouter: &httprouter::Router,
    middleware: MiddlewareChain,
    export base_path: string `json:"BasePath" xml:"BasePath,xdefault"`,
}

// Context contains the context, response writer, request, and params shared
// across Middleware and Handler functions.
//
// TODO: Remove Context in favor of Request.Context().
export struct Context {
    export writer: http::ResponseWriter `json:"Writer" xml:"Writer,xdefault"`,
    export request: &http::Request `json:"Request" xml:"Request,xdefault"`,
    export params: httprouter::Params `json:"Params" xml:"Params,xdefault"`,
    export handler_path: string `json:"HandlerPath" xml:"HandlerPath,xdefault"`,
}

let _: http::Handler = (nil as (&Router))

// New creates a Router.
export function new() -> &Router {
    return &Router { hrouter: httprouter::new(), middleware: new_middleware_chain(), base_path: "/" }
}

// Use adds middleware chains to the group. The added middleware applies to
// all handlers registered on the router and to all handlers registered on
// routers that may be derived from the router (using Subrouter).
export function (mutable r: &Router).use(mc: MiddlewareChain) {
    r.middleware = r.middleware.extend_chain(mc...)
}

// Subrouter creates a new router with an updated base path.
// The new router copies middleware and configuration from the
// router it derives from.
export function (r: &Router).subrouter(relative_path: string) -> &Router {
    return &Router { hrouter: r.hrouter, middleware: r.middleware, base_path: make_base_path(r.base_path, relative_path) }
}

// GET is a shortcut for router.Handle("GET", path, mc, h).
export function (r: &Router).get(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("GET", path, mc, h)
}

// HEAD is a shortcut for router.Handle("HEAD", path, mc, h).
export function (r: &Router).head(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("HEAD", path, mc, h)
}

// OPTIONS is a shortcut for router.Handle("OPTIONS", path, mc, h).
export function (r: &Router).options(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("OPTIONS", path, mc, h)
}

// POST is a shortcut for router.Handle("POST", path, mc, h).
export function (r: &Router).post(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("POST", path, mc, h)
}

// PUT is a shortcut for router.Handle("PUT", path, mc, h).
export function (r: &Router).put(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("PUT", path, mc, h)
}

// PATCH is a shortcut for router.Handle("PATCH", path, mc, h).
export function (r: &Router).patch(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("PATCH", path, mc, h)
}

// DELETE is a shortcut for router.Handle("DELETE", path, mc, h).
export function (r: &Router).delete(path: string, mc: MiddlewareChain, h: Handler) {
    r.handle("DELETE", path, mc, h)
}

// Handle registers a middleware chain and a handler for the given method and
// path. len(mc)==0 is allowed. See https://godoc.org/github.com/julienschmidt/httprouter
// for documentation on how the path may be formatted.
export function (r: &Router).handle(method: string, path: string, mc: MiddlewareChain, h: Handler) {
    let p = make_base_path(r.base_path, path)
    let handle = r.adapt(mc, h, p)
    r.hrouter.handle(method, p, handle)
}

// ServeHTTP makes Router implement the http.Handler interface.
export function (r: &Router).serve_http(rw: http::ResponseWriter, req: &http::Request) {
    r.hrouter.serve_http(rw, req)
}

// Params parases the httprouter.Params from the supplied method and path.
//
// If nothing is registered for method/path, Params will return false.
export function (r: &Router).params(method: string, path: string) -> (httprouter::Params, boolean) {
    {
        let (h, p, _) = r.hrouter.lookup(method, path)
        if h != nil {
            return (p, true)
        }
    }
    return (nil, false)
}

// NotFound sets the handler to be called when no matching route is found.
export function (mutable r: &Router).not_found(mc: MiddlewareChain, h: Handler) {
    let handle = r.adapt(mc, h, "")
    r.hrouter.not_found = (function(rw: http::ResponseWriter, req: &http::Request) {
        handle(rw, req, nil)
    } as http::HandlerFunc)
}

// Static installs handlers that serve static files.
export function (r: &Router).static(mutable prefix: string, mc: MiddlewareChain, root: http::FileSystem) {
    if not strings::has_suffix(prefix, "/") {
        prefix += "/"
    }
    let h = http::file_server(root)
    let p = make_base_path(r.base_path, prefix + "*static")
    let handle = r.adapt(mc, function(mutable ctx: &Context) {
        ctx.request.url.path = ctx.params.by_name("static")
        h.serve_http(ctx.writer, ctx.request)
    }, p)
    r.hrouter.handle("GET", p, handle)
    r.hrouter.handle("HEAD", p, handle)
}

// adapt adapts given middleware chain and handler into a httprouter-style handle.
function (r: &Router).adapt(mc: MiddlewareChain, h: Handler, path: string) -> httprouter::Handle {
    return function(rw: http::ResponseWriter, req: &http::Request, p: httprouter::Params) {
        run(&Context { writer: rw, request: req, params: p, handler_path: path }, r.middleware, mc, h)
    }
}

// makeBasePath combines the given base and relative path using "/".
// The result is: "/"+base+"/"+relative. Consecutive "/" are collapsed
// into a single "/".
//
// In addition, the following rules apply:
//   - The "/" between base and relative exists only if either base has a
//     trailing "/" or relative is not the empty string.
//   - A trailing "/" is added to the result if relative has a trailing "/".
function make_base_path(mutable base: string, relative: string) -> string {
    if not strings::has_suffix(base, "/") and (relative != "") {
        base += "/"
    }
    return httprouter::clean_path(base + relative)
}
