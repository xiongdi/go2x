// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package eventtest supports logging events to a test.
// You can use NewContext to create a context that knows how to deliver
// telemetry events back to the test.
// You must use this context or a derived one anywhere you want telemetry to be
// correctly routed back to the test it was constructed with.

module eventtest

import context
import os
import testing
import time
import "github.com/google/go-cmp/cmp"
import "github.com/google/go-cmp/cmp/cmpopts"
import "golang.org/x/exp/event"
import "golang.org/x/exp/event/adapter/logfmt"

// NewContext returns a context you should use for the active test.
export function new_context(ctx: context::Context, tb: testing::TB) -> context::Context {
    let h = &TestHandler { tb: tb }
    return event::with_exporter(ctx, event::new_exporter(h, nil))
}

struct TestHandler {
    tb: testing::TB,
    printer: logfmt::Printer,
}

export function (h: &TestHandler).event(ctx: context::Context, ev: &event::Event) -> context::Context {
    h.printer.event(os::stdout, ev)
    return ctx
}

export let initial_time = function() -> time::Time {
    let (t, _) = time::parse(logfmt::TIME_FORMAT, "2020/03/05 14:27:48")
    return t
}()

export function exporter_options() -> &event::ExporterOptions {
    let mutable next_time = initial_time
    return &event::ExporterOptions { now: function() -> time::Time {
        let this_time = next_time
        next_time = next_time.add(time::SECOND)
        return this_time
    } }
}

export function cmp_options() -> [cmp::Option] {
    return ([cmp::Option]) { cmpopts::sort_slices(function(x: event::Label, y: event::Label) -> boolean {
        return x.name < y.name
    }), cmpopts::ignore_fields(event::Event {}, "At", "ctx", "target", "labels_1") }
}
