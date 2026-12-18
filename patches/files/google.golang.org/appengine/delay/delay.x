// Copyright 2011 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

/*
Package delay provides a way to execute code outside the scope of a
user request by using the taskqueue API.

To declare a function that may be executed later, call Func
in a top-level assignment context, passing it an arbitrary string key
and a function whose first argument is of type context.Context.
The key is used to look up the function so it can be called later.

	var laterFunc = delay.Func("key", myFunc)

It is also possible to use a function literal.

	var laterFunc = delay.Func("key", func(c context.Context, x string) {
		// ...
	})

To call a function, invoke its Call method.

	laterFunc.Call(c, "something")

A function may be called any number of times. If the function has any
return arguments, and the last one is of type error, the function may
return a non-nil error to signal that the function should be retried.

The arguments to functions may be of any type that is encodable by the gob
package. If an argument is of interface type, it is the client's responsibility
to register with the gob package whatever concrete type may be passed for that
argument; see http://golang.org/pkg/gob/#Register for details.

Any errors during initialization or execution of a function will be
logged to the application logs. Error logs that occur during initialization will
be associated with the request that invoked the Call method.

The state of a function invocation that has not yet successfully
executed is preserved by combining the file name in which it is declared
with the string key that was passed to the Func function. Updating an app
with pending function invocations should safe as long as the relevant
functions have the (filename, key) combination preserved. The filename is
parsed according to these rules:
  - Paths in package main are shortened to just the file name (github.com/foo/foo.go -> foo.go)
  - Paths are stripped to just package paths (/go/src/github.com/foo/bar.go -> github.com/foo/bar.go)
  - Module versions are stripped (/go/pkg/mod/github.com/foo/bar@v0.0.0-20181026220418-f595d03440dc/baz.go -> github.com/foo/bar/baz.go)

There is some inherent risk of pending function invocations being lost during
an update that contains large changes. For example, switching from using GOPATH
to go.mod is a large change that may inadvertently cause file paths to change.

The delay package uses the Task Queue API to create tasks that call the
reserved application path "/_ah/queue/go/delay".
This path must not be marked as "login: required" in app.yaml;
it must be marked as "login: admin" or have no access restriction.
*/

module delay

import bytes
import context
import encoding.gob
import errors
import fmt
import x.build
import log as stdlog
import net.http
import path.filepath
import reflect
import regexp
import runtime
import strings
import "google.golang.org/appengine"
import "google.golang.org/appengine/internal"
import "google.golang.org/appengine/log"
import "google.golang.org/appengine/taskqueue"

// Function represents a function that may have a delayed invocation.
export struct Function {
    fv: reflect::Value,
    key: string,
    err: Error,
}

// The HTTP path for invocations.
const PATH = "/_ah/queue/go/delay"
// Use the default queue.
const QUEUE = ""

type ContextKey = integer

// registry of all delayed functions
let mutable funcs = ({string: &Function})::new()
// precomputed types
let error_type = reflect::type_of((nil as (&Error))).elem()
// errors
let err_first_arg = errors::new("first argument must be context.Context")
let err_outside_delay_func = errors::new("request headers are only available inside a delay.Func")
// context keys
let headers_context_key: ContextKey = 0
let std_context_type = reflect::type_of((nil as (&context::Context))).elem()

function is_context(t: reflect::Type) -> boolean {
    return t == std_context_type
}

let mod_version_pat = regexp::must_compile("@v[^/]+")

// fileKey finds a stable representation of the caller's file path.
// For calls from package main: strip all leading path entries, leaving just the filename.
// For calls from anywhere else, strip $GOPATH/src, leaving just the package path and file path.
function file_key(mutable file: string) -> (string, Error) {
    if not internal::is_second_gen() {
        return (file, nil)
    }
    if filepath::dir(file) == internal::main_path {
        return (filepath::base(file), nil)
    }
    let s = (filepath::SEPARATOR as string)
    for s_1 in ([string]) { filepath::join("gopath", "src") + s, s + "srv" + s, filepath::join(build::default.gopath, "src") + s } {
        {
            let idx = strings::index(file, s_1)
            if idx > 0 {
                return (file[idx + s_1.length()..], nil)
            }
        }
    }
    let m = s + "mod" + s
    {
        let idx_1 = strings::index(file, m)
        if idx_1 > 0 {
            file = file[idx_1 + m.length()..]
        } else {
            return (file, fmt::errorf("fileKey: unknown file path format for %q", file))
        }
    }
    let pat = regexp::must_compile("@v[^" + regexp::quote_meta(s) + "/]+")
    return (pat.replace_all_string(file, ""), nil)
}

// Func declares a new Function. The second argument must be a function with a
// first argument of type context.Context.
// This function must be called at program initialization time. That means it
// must be called in a global variable declaration or from an init function.
// This restriction is necessary because the instance that delays a function
// call may not be the one that executes it. Only the code executed at program
// initialization time is guaranteed to have been run by an instance before it
// receives a request.
export function func(key: string, mutable i: any) -> &Function {
    let mutable f = &Function { fv: reflect::value_of(i) }
    let (_, file, _, _) = runtime::caller(1)
    let (fk, err) = file_key(file)
    if err != nil {
        stdlog::printf("delay: %v", err)
    }
    f.key = fk + ":" + key
    let t = f.fv.type()
    if t.kind() != reflect::FUNC {
        f.err = errors::new("not a function")
        return f
    }
    if (t.num_in() == 0) or not is_context(t.in(0)) {
        f.err = err_first_arg
        return f
    }
    {
        let mutable i_1 = 0
        while i_1 < t.num_in() {
            if t.in(i_1).kind() == reflect::INTERFACE {
                i_1 += 1
                continue
            }
            gob::register(reflect::zero(t.in(i_1)).interface())
            i_1 += 1
        }
    }
    {
        let mutable old = funcs[f.key]
        if old != nil {
            old.err = fmt::errorf("multiple functions registered for %s in %s", key, file)
        }
    }
    funcs[f.key] = f
    return f
}

struct Invocation {
    export key: string `json:"Key" xml:"Key,xdefault"`,
    export args: [any] `json:"Args" xml:"Args,xdefault"`,
}

// Call invokes a delayed function.
//
//	err := f.Call(c, ...)
//
// is equivalent to
//
//	t, _ := f.Task(...)
//	_, err := taskqueue.Add(c, t, "")
export function (f: &Function).call(c: context::Context, args: [any]...) -> Error {
    let (t, mutable err) = f.task(args...)
    if err != nil {
        return err
    }
    (_, err) = taskqueue_adder(c, t, QUEUE)
    return err
}

// Task creates a Task that will invoke the function.
// Its parameters may be tweaked before adding it to a queue.
// Users should not modify the Path or Payload fields of the returned Task.
export function (f: &Function).task(mutable args: [any]...) -> (&taskqueue::Task, Error) {
    if f.err != nil {
        return (nil, fmt::errorf("delay: func is invalid: %v", f.err))
    }
    let n_args = args.length() + 1
    let ft = f.fv.type()
    let mutable min_args = ft.num_in()
    if ft.is_variadic() {
        min_args -= 1
    }
    if n_args < min_args {
        return (nil, fmt::errorf("delay: too few arguments to func: %d < %d", n_args, min_args))
    }
    if not ft.is_variadic() and (n_args > min_args) {
        return (nil, fmt::errorf("delay: too many arguments to func: %d > %d", n_args, min_args))
    }
    {
        let mutable i = 1
        while i < n_args {
            let at = reflect::type_of(args[i - 1])
            let mutable dt: reflect::Type = nil
            if i < min_args {
                dt = ft.in(i)
            } else {
                dt = ft.in(min_args).elem()
            }
            if at == nil {
                when dt.kind() is {
                    reflect::CHAN | reflect::FUNC | reflect::INTERFACE | reflect::MAP | reflect::PTR | reflect::SLICE => {
                        i += 1
                        continue
                    }
                }
                return (nil, fmt::errorf("delay: argument %d has wrong type: %v is not nilable", i, dt))
            }
            when at.kind() is {
                reflect::CHAN | reflect::FUNC | reflect::INTERFACE | reflect::MAP | reflect::PTR | reflect::SLICE => {
                    let av = reflect::value_of(args[i - 1])
                    if av.is_nil() {
                        args[i - 1] = nil
                    }
                }
            }
            if not at.assignable_to(dt) {
                return (nil, fmt::errorf("delay: argument %d has wrong type: %v is not assignable to %v", i, at, dt))
            }
            i += 1
        }
    }
    let inv = Invocation { key: f.key, args: args }
    let buf = &bytes::Buffer {}
    {
        let err = gob::new_encoder(buf).encode(inv)
        if err != nil {
            return (nil, fmt::errorf("delay: gob encoding failed: %v", err))
        }
    }
    return (&taskqueue::Task { path: PATH, payload: buf.bytes() }, nil)
}

// RequestHeaders returns the special task-queue HTTP request headers for the current
// task queue handler. Returns an error if called from outside a delay.Func.
export function request_headers(c: context::Context) -> (&taskqueue::RequestHeaders, Error) {
    {
        let (ret, ok) = try_as<&taskqueue::RequestHeaders>(c.value(headers_context_key))
        if ok {
            return (ret, nil)
        }
    }
    return (nil, err_outside_delay_func)
}

let mutable taskqueue_adder = taskqueue::add

function init() {
    http::handle_func(PATH, function(w: http::ResponseWriter, req: &http::Request) {
        run_func(appengine::new_context(req), w, req)
    })
}

function run_func(mutable c: context::Context, w: http::ResponseWriter, req: &http::Request) {
    defer req.body.close()
    c = context::with_value(c, headers_context_key, taskqueue::parse_request_headers(req.header))
    let inv: Invocation = Invocation {}
    {
        let err = gob::new_decoder(req.body).decode(&inv)
        if err != nil {
            log::errorf(c, "delay: failed decoding task payload: %v", err)
            log::warningf(c, "delay: dropping task")
            return
        }
    }
    let f = funcs[inv.key]
    if f == nil {
        log::errorf(c, "delay: no func with key %q found", inv.key)
        log::warningf(c, "delay: dropping task")
        return
    }
    let ft = f.fv.type()
    let mutable in = ([reflect::Value]) { reflect::value_of(c) }
    for arg in inv.args {
        let mutable v: reflect::Value = reflect::Value {}
        if arg != nil {
            v = reflect::value_of(arg)
        } else {
            let n = in.length()
            let mutable at: reflect::Type = nil
            if not ft.is_variadic() or (n < (ft.num_in() - 1)) {
                at = ft.in(n)
            } else {
                at = ft.in(ft.num_in() - 1).elem()
            }
            v = reflect::zero(at)
        }
        in = in.appending(v)
    }
    let out = f.fv.call(in)
    {
        let n_1 = ft.num_out()
        if (n_1 > 0) and (ft.out(n_1 - 1) == error_type) {
            {
                let errv = out[n_1 - 1]
                if not errv.is_nil() {
                    log::errorf(c, "delay: func failed (will retry): %v", errv.interface())
                    w.write_header(http::STATUS_INTERNAL_SERVER_ERROR)
                    return
                }
            }
        }
    }
}
