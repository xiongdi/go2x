// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module event_test

import context
import testing
import "golang.org/x/exp/event"
import "golang.org/x/exp/event/eventtest"

const THIS_IMPORT_PATH = "golang.org/x/exp/event_test"

export function test_namespace(t: &testing::T) {
    event::register_helper(test_helper_b)
    event::register_helper(THIS_IMPORT_PATH + ".test_helper_c")
    let mutable h = &eventtest::CaptureHandler {}
    let mutable opt = eventtest::exporter_options()
    opt.enable_namespaces = true
    let ctx = event::with_exporter(context::background(), event::new_exporter(h, opt))
    for test in ([struct { name: string, do: (context::Context) -> unit, expect: event::Source }]) { struct { name: string, do: (context::Context) -> unit, expect: event::Source } { name: "simple", do: test_a, expect: event::Source { space: THIS_IMPORT_PATH, name: "test_a" } }, struct { name: string, do: (context::Context) -> unit, expect: event::Source } { name: "pointer helper", do: test_b, expect: event::Source { space: THIS_IMPORT_PATH, name: "test_b" } }, struct { name: string, do: (context::Context) -> unit, expect: event::Source } { name: "named helper", do: test_c, expect: event::Source { space: THIS_IMPORT_PATH, name: "test_c" } }, struct { name: string, do: (context::Context) -> unit, expect: event::Source } { name: "method", do: test_d, expect: event::Source { space: THIS_IMPORT_PATH, owner: "Tester", name: "d" } } } {
        t.run(test.name, function(t_1: &testing::T) {
            h.got = h.got[..<0]
            test.do(ctx)
            if h.got.length() != 1 {
                t_1.fatalf("Expected 1 event, got %v", h.got.length())
            }
            let got = h.got[0].source
            if got.space != test.expect.space {
                t_1.errorf("got namespace %q, want, %q", got.space, test.expect.space)
            }
            if got.owner != test.expect.owner {
                t_1.errorf("got owner %q, want, %q", got.owner, test.expect.owner)
            }
            if got.name != test.expect.name {
                t_1.errorf("got name %q, want, %q", got.name, test.expect.name)
            }
        })
    }
}

struct Tester {
}

//x:noinline
function test_a(ctx: context::Context) {
    event::log(ctx, "test A")
}

//x:noinline
function test_b(ctx: context::Context) {
    test_helper_b(ctx)
}

//x:noinline
function test_helper_b(ctx: context::Context) {
    event::log(ctx, "test B")
}

//x:noinline
function test_c(ctx: context::Context) {
    test_helper_c(ctx)
}

//x:noinline
function test_helper_c(ctx: context::Context) {
    event::log(ctx, "test C")
}

//x:noinline
function test_d(ctx: context::Context) {
    Tester {}.d(ctx)
}

//x:noinline
export function (self_recv: Tester).d(ctx: context::Context) {
    event::log(ctx, "test D")
}
