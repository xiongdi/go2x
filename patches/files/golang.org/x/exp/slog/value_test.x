// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module slog

import fmt
import reflect
import strings
import testing
import time as time_pkg
import unsafe

export function test_value_equal(t: &testing::T) {
    let x: integer = 0
    let y: integer = 0
    let vals = ([Value]) { Value {}, int64_value(1), int64_value(2), float64_value(3.5), float64_value(3.7), bool_value(true), bool_value(false), time_value(test_time), any_value(&x), any_value(&y), group_value(bool_val("b", true), int_val("i", 3)) }
    for (i, v1) in vals {
        for (j, v2) in vals {
            let got = v1.equal(v2)
            let want = i == j
            if got != want {
                t.errorf("%v.Equal(%v): got %t, want %t", v1, v2, got, want)
            }
        }
    }
}

function panics(f: () -> unit) -> boolean {
    let mutable b: boolean = false
    function() {
        defer function() {
            {
                let x = recover()
                if x != nil {
                    b = true
                }
            }
        }()
        f()
        b = false
        return
    }()
    return b
}

export function test_value_string(t: &testing::T) {
    for test in ([struct { v: Value, want: string }]) { struct { v: Value, want: string } { v: int64_value(-3), want: "-3" }, struct { v: Value, want: string } { v: float64_value(.15), want: "0.15" }, struct { v: Value, want: string } { v: bool_value(true), want: "true" }, struct { v: Value, want: string } { v: string_value("foo"), want: "foo" }, struct { v: Value, want: string } { v: time_value(test_time), want: "2000-01-02 03:04:05 +0000 UTC" }, struct { v: Value, want: string } { v: any_value(((3 * time_pkg::SECOND) as time_pkg::Duration)), want: "3s" }, struct { v: Value, want: string } { v: group_value(int_val("a", 1), bool_val("b", true)), want: "[a=1 b=true]" } } {
        {
            let got = test.v.string()
            if got != test.want {
                t.errorf("%#v:\ngot  %q\nwant %q", test.v, got, test.want)
            }
        }
    }
}

export function test_value_no_alloc(t: &testing::T) {
    let mutable i: int64 = 0
    let mutable u: uint64 = 0
    let mutable f: float = 0.0
    let mutable b: boolean = false
    let mutable s: string = ""
    let mutable x: any = nil
    let p = &i
    let mutable d: time_pkg::Duration = 0
    let mutable tm: time_pkg::Time = time_pkg::Time {}
    let a = (testing::allocs_per_run(5, function() {
        i = int64_value(1).int64()
        u = uint64_value(1).uint64()
        f = float64_value(1).float64()
        b = bool_value(true).bool()
        s = string_value("foo").string()
        d = duration_value(d).duration()
        tm = time_value(test_time).time()
        x = any_value(p).any()
    }) as integer)
    if a != 0 {
        t.errorf("got %d allocs, want zero", a)
    }
    _ = u
    _ = f
    _ = b
    _ = s
    _ = x
    _ = tm
}

export function test_any_level_alloc(t: &testing::T) {
    let mutable a: Value = Value {}
    let x = LEVEL_DEBUG + 100
    want_allocs(t, 0, function() {
        a = any_value(x)
    })
    _ = a
}

export function test_any_value(t: &testing::T) {
    for test in ([struct { in: any, want: Value }]) { struct { in: any, want: Value } { in: 1, want: int_value(1) }, struct { in: any, want: Value } { in: 1.5, want: float64_value(1.5) }, struct { in: any, want: Value } { in: "s", want: string_value("s") }, struct { in: any, want: Value } { in: (2 as uint), want: uint64_value(2) }, struct { in: any, want: Value } { in: true, want: bool_value(true) }, struct { in: any, want: Value } { in: test_time, want: time_value(test_time) }, struct { in: any, want: Value } { in: time_pkg::HOUR, want: duration_value(time_pkg::HOUR) }, struct { in: any, want: Value } { in: ([Attr]) { int_val("i", 3) }, want: group_value(int_val("i", 3)) }, struct { in: any, want: Value } { in: int_value(4), want: int_value(4) } } {
        let got = any_value(test.in)
        if not got.equal(test.want) {
            t.errorf("%v (%[1]T): got %v (kind %s), want %v (kind %s)", test.in, got, got.kind(), test.want, test.want.kind())
        }
    }
}

export function test_value_any(t: &testing::T) {
    for want in ([any]) { nil, LEVEL_DEBUG + 100, time_pkg::utc, KIND_BOOL, ([Attr]) { int_val("a", 1) } } {
        let v = any_value(want)
        let got = v.any()
        if not reflect::deep_equal(got, want) {
            t.errorf("got %v, want %v", got, want)
        }
    }
}

export function test_log_value(t: &testing::T) {
    let want = "replaced"
    let mutable r = &Replace { v: string_value(want) }
    let mutable v = any_value(r)
    {
        let (g, w) = (v.kind(), KIND_LOG_VALUER)
        if g != w {
            t.errorf("got %s, want %s", g, w)
        }
    }
    let mutable got = v.log_valuer().log_value().any()
    if got != want {
        t.errorf("got %#v, want %#v", got, want)
    }
    got = v.resolve().any()
    if got != want {
        t.errorf("got %#v, want %#v", got, want)
    }
    r.v = any_value(r)
    got = any_value(r).resolve().any()
    {
        let (_, ok) = try_as<Error>(got)
        if not ok {
            t.errorf("expected error, got %T", got)
        }
    }
    let c = any_val("c", &Replace { v: string_value("d") })
    v = any_value(&Replace { v: group_value(int_val("a", 1), group("b", c)) })
    let got2 = assert_as<[Attr]>(v.resolve().any())
    let want2 = ([Attr]) { int_val("a", 1), group("b", c) }
    if not attrs_equal(got2, want2) {
        t.errorf("got %v, want %v", got2, want2)
    }
    v = any_value(PanickingLogValue {})
    got = v.resolve().any()
    let (got_err, ok_1) = try_as<Error>(got)
    if not ok_1 {
        t.errorf("expected error, got %T", got)
    }
    {
        let (mutable got_1, want_1) = (got_err.error(), "test_log_value")
        if not strings::contains(got_1, want_1) {
            t.errorf("got %q, want substring %q", got_1, want_1)
        }
    }
}

export function test_zero_time(t: &testing::T) {
    let z = time_pkg::Time {}
    let got = time_value(z).time()
    if not got.is_zero() {
        t.errorf("got %s (%#[1]v), not zero time (%#v)", got, z)
    }
}

struct Replace {
    v: Value,
}

export function (r: &Replace).log_value() -> Value {
    return r.v
}

struct PanickingLogValue {
}

export function (self_recv: PanickingLogValue).log_value() -> Value {
    panic("bad")
}

// Run this with and without -tags unsafe_kvs to compare.
export function benchmark_unsafe_strings(b: &testing::B) {
    b.report_allocs()
    let dst = ([Value])::with_length(100)
    let mutable src = ([Value])::with_length(dst.length())
    b.logf("Value size = %d", unsafe::sizeof(Value {}))
    for i in 0..<src.length() {
        src[i] = string_value(fmt::sprintf("string#%d", i))
    }
    b.reset_timer()
    let mutable d: string = ""
    {
        let mutable i_1 = 0
        while i_1 < b.n {
            dst.copy_from(src)
            for a in dst {
                d = a.string()
            }
            i_1 += 1
        }
    }
    _ = d
}
