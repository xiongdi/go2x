// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// TODO: verify that the output of Marshal{Text,JSON} is suitably escaped.

module slog

import bytes
import context
import encoding.json
import io
import path.filepath
import strconv
import strings
import testing
import time as time_pkg
import "golang.org/x/exp/slices"
import "golang.org/x/exp/slog/internal/buffer"

export function test_default_handle(t: &testing::T) {
    let ctx = context::background()
    let pre_attrs = ([Attr]) { int_val("pre", 0) }
    let attrs = ([Attr]) { int_val("a", 1), string_val("b", "two") }
    for test in ([struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string }]) { struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "no attrs", want: "INFO message" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "attrs", attrs: attrs, want: "INFO message a=1 b=two" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "preformatted", with: function(h: Handler) -> Handler {
        return h.with_attrs(pre_attrs)
    }, attrs: attrs, want: "INFO message pre=0 a=1 b=two" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "groups", attrs: ([Attr]) { int_val("a", 1), group("g", int_val("b", 2), group("h", int_val("c", 3)), int_val("d", 4)), int_val("e", 5) }, want: "INFO message a=1 g.b=2 g.h.c=3 g.d=4 e=5" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "group", with: function(h_1: Handler) -> Handler {
        return h_1.with_attrs(pre_attrs).with_group("s")
    }, attrs: attrs, want: "INFO message pre=0 s.a=1 s.b=two" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "preformatted groups", with: function(h_2: Handler) -> Handler {
        return h_2.with_attrs(([Attr]) { int_val("p1", 1) }).with_group("s1").with_attrs(([Attr]) { int_val("p2", 2) }).with_group("s2")
    }, attrs: attrs, want: "INFO message p1=1 s1.p2=2 s1.s2.a=1 s1.s2.b=two" }, struct { name: string, with: (Handler) -> Handler, attrs: [Attr], want: string } { name: "two with-groups", with: function(h_3: Handler) -> Handler {
        return h_3.with_attrs(([Attr]) { int_val("p1", 1) }).with_group("s1").with_group("s2")
    }, attrs: attrs, want: "INFO message p1=1 s1.s2.a=1 s1.s2.b=two" } } {
        t.run(test.name, function(t_1: &testing::T) {
            let mutable got: string = ""
            let mutable h_4: Handler = new_default_handler(function(_: integer, s: string) -> Error {
                got = s
                return nil
            })
            if test.with != nil {
                h_4 = test.with(h_4)
            }
            let r = new_record(time_pkg::Time {}, LEVEL_INFO, "message", 0)
            r.add_attrs(test.attrs...)
            {
                let err = h_4.handle(ctx, r)
                if err != nil {
                    t_1.fatal(err)
                }
            }
            if got != test.want {
                t_1.errorf("\ngot  %s\nwant %s", got, test.want)
            }
        })
    }
}

// Verify the common parts of TextHandler and JSONHandler.
export function test_json_and_text_handlers(t: &testing::T) {
    let ctx = context::background()
    let remove_all = function(_: [string], a: Attr) -> Attr {
        return Attr {}
    }
    let attrs = ([Attr]) { string_val("a", "one"), int_val("b", 2), any_val("", nil) }
    let pre_attrs = ([Attr]) { int_val("pre", 3), string_val("x", "y") }
    for test in ([struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string }]) { struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "basic", attrs: attrs, want_text: "time=2000-01-02T03:04:05.000Z level=INFO msg=message a=one b=2", want_json: "{\"time\":\"2000-01-02T03:04:05Z\",\"level\":\"INFO\",\"msg\":\"message\",\"a\":\"one\",\"b\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "empty key", attrs: slices::clip(attrs).appending(any_val("", "v")), want_text: "time=2000-01-02T03:04:05.000Z level=INFO msg=message a=one b=2 \"\"=v", want_json: "{\"time\":\"2000-01-02T03:04:05Z\",\"level\":\"INFO\",\"msg\":\"message\",\"a\":\"one\",\"b\":2,\"\":\"v\"}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "cap keys", replace: upper_case_key, attrs: attrs, want_text: "TIME=2000-01-02T03:04:05.000Z LEVEL=INFO MSG=message A=one B=2", want_json: "{\"TIME\":\"2000-01-02T03:04:05Z\",\"LEVEL\":\"INFO\",\"MSG\":\"message\",\"A\":\"one\",\"B\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "remove all", replace: remove_all, attrs: attrs, want_text: "", want_json: "{}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "preformatted", with: function(h: Handler) -> Handler {
        return h.with_attrs(pre_attrs)
    }, pre_attrs: pre_attrs, attrs: attrs, want_text: "time=2000-01-02T03:04:05.000Z level=INFO msg=message pre=3 x=y a=one b=2", want_json: "{\"time\":\"2000-01-02T03:04:05Z\",\"level\":\"INFO\",\"msg\":\"message\",\"pre\":3,\"x\":\"y\",\"a\":\"one\",\"b\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "preformatted cap keys", replace: upper_case_key, with: function(h_1: Handler) -> Handler {
        return h_1.with_attrs(pre_attrs)
    }, pre_attrs: pre_attrs, attrs: attrs, want_text: "TIME=2000-01-02T03:04:05.000Z LEVEL=INFO MSG=message PRE=3 X=y A=one B=2", want_json: "{\"TIME\":\"2000-01-02T03:04:05Z\",\"LEVEL\":\"INFO\",\"MSG\":\"message\",\"PRE\":3,\"X\":\"y\",\"A\":\"one\",\"B\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "preformatted remove all", replace: remove_all, with: function(h_2: Handler) -> Handler {
        return h_2.with_attrs(pre_attrs)
    }, pre_attrs: pre_attrs, attrs: attrs, want_text: "", want_json: "{}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "remove built-in", replace: remove_keys(TIME_KEY, LEVEL_KEY, MESSAGE_KEY), attrs: attrs, want_text: "a=one b=2", want_json: "{\"a\":\"one\",\"b\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "preformatted remove built-in", replace: remove_keys(TIME_KEY, LEVEL_KEY, MESSAGE_KEY), with: function(h_3: Handler) -> Handler {
        return h_3.with_attrs(pre_attrs)
    }, attrs: attrs, want_text: "pre=3 x=y a=one b=2", want_json: "{\"pre\":3,\"x\":\"y\",\"a\":\"one\",\"b\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "groups", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { int_val("a", 1), group("g", int_val("b", 2), group("h", int_val("c", 3)), int_val("d", 4)), int_val("e", 5) }, want_text: "msg=message a=1 g.b=2 g.h.c=3 g.d=4 e=5", want_json: "{\"msg\":\"message\",\"a\":1,\"g\":{\"b\":2,\"h\":{\"c\":3},\"d\":4},\"e\":5}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "empty group", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { group("g"), group("h", int_val("a", 1)) }, want_text: "msg=message h.a=1", want_json: "{\"msg\":\"message\",\"h\":{\"a\":1}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "escapes", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { string_val("a b", "x\t\n\000y"), group(" b.c=\"\\x2E\t", string_val("d=e", "f.g\""), int_val("m.d", 1)) }, want_text: "msg=message \"a b\"=\"x\\t\\n\\x00y\" \" b.c=\\\"\\\\x2E\\t.d=e\"=\"f.g\\\"\" \" b.c=\\\"\\\\x2E\\t.m.d\"=1", want_json: "{\"msg\":\"message\",\"a b\":\"x\\t\\n\\u0000y\",\" b.c=\\\"\\\\x2E\\t\":{\"d=e\":\"f.g\\\"\",\"m.d\":1}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "LogValuer", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { int_val("a", 1), any_val("name", LogValueName { first: "Ren", last: "Hoek" }), int_val("b", 2) }, want_text: "msg=message a=1 name.first=Ren name.last=Hoek b=2", want_json: "{\"msg\":\"message\",\"a\":1,\"name\":{\"first\":\"Ren\",\"last\":\"Hoek\"},\"b\":2}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "resolve", attrs: ([Attr]) { any_val("", &Replace { v: Value {} }), any_val("name", LogValueName { first: "Ren", last: "Hoek" }) }, want_text: "time=2000-01-02T03:04:05.000Z level=INFO msg=message name.first=Ren name.last=Hoek", want_json: "{\"time\":\"2000-01-02T03:04:05Z\",\"level\":\"INFO\",\"msg\":\"message\",\"name\":{\"first\":\"Ren\",\"last\":\"Hoek\"}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "with-group", replace: remove_keys(TIME_KEY, LEVEL_KEY), with: function(h_4: Handler) -> Handler {
        return h_4.with_attrs(pre_attrs).with_group("s")
    }, attrs: attrs, want_text: "msg=message pre=3 x=y s.a=one s.b=2", want_json: "{\"msg\":\"message\",\"pre\":3,\"x\":\"y\",\"s\":{\"a\":\"one\",\"b\":2}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "preformatted with-groups", replace: remove_keys(TIME_KEY, LEVEL_KEY), with: function(h_5: Handler) -> Handler {
        return h_5.with_attrs(([Attr]) { int_val("p1", 1) }).with_group("s1").with_attrs(([Attr]) { int_val("p2", 2) }).with_group("s2")
    }, attrs: attrs, want_text: "msg=message p1=1 s1.p2=2 s1.s2.a=one s1.s2.b=2", want_json: "{\"msg\":\"message\",\"p1\":1,\"s1\":{\"p2\":2,\"s2\":{\"a\":\"one\",\"b\":2}}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "two with-groups", replace: remove_keys(TIME_KEY, LEVEL_KEY), with: function(h_6: Handler) -> Handler {
        return h_6.with_attrs(([Attr]) { int_val("p1", 1) }).with_group("s1").with_group("s2")
    }, attrs: attrs, want_text: "msg=message p1=1 s1.s2.a=one s1.s2.b=2", want_json: "{\"msg\":\"message\",\"p1\":1,\"s1\":{\"s2\":{\"a\":\"one\",\"b\":2}}}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "GroupValue as Attr value", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { Attr { key: "v", value: any_value(int_value(3)) } }, want_text: "msg=message v=3", want_json: "{\"msg\":\"message\",\"v\":3}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "byte slice", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { any_val("bs", ([byte]) { 1, 2, 3, 4 }) }, want_text: "msg=message bs=\"\\x01\\x02\\x03\\x04\"", want_json: "{\"msg\":\"message\",\"bs\":\"AQIDBA==\"}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "json.RawMessage", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { any_val("bs", (("1234" as [byte]) as json::RawMessage)) }, want_text: "msg=message bs=\"1234\"", want_json: "{\"msg\":\"message\",\"bs\":1234}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "inline group", replace: remove_keys(TIME_KEY, LEVEL_KEY), attrs: ([Attr]) { int_val("a", 1), group("", int_val("b", 2), int_val("c", 3)), int_val("d", 4) }, want_text: "msg=message a=1 b=2 c=3 d=4", want_json: "{\"msg\":\"message\",\"a\":1,\"b\":2,\"c\":3,\"d\":4}" }, struct { name: string, replace: ([string], Attr) -> Attr, add_source: boolean, with: (Handler) -> Handler, pre_attrs: [Attr], attrs: [Attr], want_text: string, want_json: string } { name: "Source", replace: function(gs: [string], a_1: Attr) -> Attr {
        if a_1.key == SOURCE_KEY {
            let mutable s = assert_as<&Source>(a_1.value.any())
            s.file = filepath::base(s.file)
            return any_val(a_1.key, s)
        }
        return remove_keys(TIME_KEY, LEVEL_KEY)(gs, a_1)
    }, add_source: true, want_text: "source=handler_test.x:$LINE msg=message", want_json: "{\"source\":{\"function\":\"golang.org/x/exp/slog.test_json_and_text_handlers\",\"file\":\"handler_test.x\",\"line\":$LINE},\"msg\":\"message\"}" } } {
        let r = new_record(test_time, LEVEL_INFO, "message", caller_pc(2))
        let line = strconv::itoa(r.source().line)
        r.add_attrs(test.attrs...)
        let buf: bytes::Buffer = bytes::Buffer {}
        let opts = HandlerOptions { replace_attr: test.replace, add_source: test.add_source }
        t.run(test.name, function(t_1: &testing::T) {
            for handler in ([struct { name: string, h: Handler, want: string }]) { struct { name: string, h: Handler, want: string } { name: "text", h: new_text_handler(&buf, &opts), want: test.want_text }, struct { name: string, h: Handler, want: string } { name: "json", h: new_json_handler(&buf, &opts), want: test.want_json } } {
                t_1.run(handler.name, function(t_2: &testing::T) {
                    let mutable h_7 = handler.h
                    if test.with != nil {
                        h_7 = test.with(h_7)
                    }
                    buf.reset()
                    {
                        let err = h_7.handle(ctx, r)
                        if err != nil {
                            t_2.fatal(err)
                        }
                    }
                    let want = strings::replace_all(handler.want, "$LINE", line)
                    let got = strings::trim_suffix(buf.string(), "\n")
                    if got != want {
                        t_2.errorf("\ngot  %s\nwant %s\n", got, want)
                    }
                })
            }
        })
    }
}

// removeKeys returns a function suitable for HandlerOptions.ReplaceAttr
// that removes all Attrs with the given keys.
function remove_keys(keys: [string]...) -> ([string], Attr) -> Attr {
    return function(_: [string], a: Attr) -> Attr {
        for k in keys {
            if a.key == k {
                return Attr {}
            }
        }
        return a
    }
}

function upper_case_key(_: [string], mutable a: Attr) -> Attr {
    a.key = strings::to_upper(a.key)
    return a
}

struct LogValueName {
    first: string,
    last: string,
}

export function (n: LogValueName).log_value() -> Value {
    return group_value(string_val("first", n.first), string_val("last", n.last))
}

export function test_handler_enabled(t: &testing::T) {
    let level_var = function(l: Level) -> &LevelVar {
        let al: LevelVar = LevelVar {}
        al.set(l)
        return &al
    }
    for test in ([struct { leveler: Leveler, want: boolean }]) { struct { leveler: Leveler, want: boolean } { leveler: nil, want: true }, struct { leveler: Leveler, want: boolean } { leveler: LEVEL_WARN, want: false }, struct { leveler: Leveler, want: boolean } { leveler: &LevelVar {}, want: true }, struct { leveler: Leveler, want: boolean } { leveler: level_var(LEVEL_WARN), want: false }, struct { leveler: Leveler, want: boolean } { leveler: LEVEL_DEBUG, want: true }, struct { leveler: Leveler, want: boolean } { leveler: level_var(LEVEL_DEBUG), want: true } } {
        let h = &CommonHandler { opts: HandlerOptions { level: test.leveler } }
        let got = h.enabled_1(LEVEL_INFO)
        if got != test.want {
            t.errorf("%v: got %t, want %t", test.leveler, got, test.want)
        }
    }
}

export function test_second_with(t: &testing::T) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let h = new_text_handler(&buf, &HandlerOptions { replace_attr: remove_keys(TIME_KEY) })
    let logger = new(h).with(string_val("app", "playground"), string_val("role", "tester"), int_val("data_version", 2))
    let app_logger = logger.with("type", "log")
    _ = logger.with("type", "metric")
    app_logger.info("foo")
    let got = strings::trim_space(buf.string())
    let want = "level=INFO msg=foo app=playground role=tester data_version=2 type=log"
    if got != want {
        t.errorf("\ngot  %s\nwant %s", got, want)
    }
}

export function test_replace_attr_groups(t: &testing::T) {
    struct Ga {
        groups: string,
        key: string,
        val: string,
    }
    let mutable got: [Ga] = nil
    let h = new_text_handler(io::discard, &HandlerOptions { replace_attr: function(gs: [string], a: Attr) -> Attr {
        let mutable v = a.value.string()
        if a.key == TIME_KEY {
            v = "<now>"
        }
        got = got.appending(Ga { groups: strings::join(gs, ","), key: a.key, val: v })
        return a
    } })
    new(h).with(int_val("a", 1)).with_group("g1").with(int_val("b", 2)).with_group("g2").with(int_val("c", 3), group("g3", int_val("d", 4)), int_val("e", 5)).info("m", int_val("f", 6), group("g4", int_val("h", 7)), int_val("i", 8))
    let want = ([Ga]) { Ga { groups: "", key: "a", val: "1" }, Ga { groups: "g1", key: "b", val: "2" }, Ga { groups: "g1,g2", key: "c", val: "3" }, Ga { groups: "g1,g2,g3", key: "d", val: "4" }, Ga { groups: "g1,g2", key: "e", val: "5" }, Ga { groups: "", key: "time", val: "<now>" }, Ga { groups: "", key: "level", val: "INFO" }, Ga { groups: "", key: "msg", val: "m" }, Ga { groups: "g1,g2", key: "f", val: "6" }, Ga { groups: "g1,g2,g4", key: "h", val: "7" }, Ga { groups: "g1,g2", key: "i", val: "8" } }
    if not slices::equal(got, want) {
        t.errorf("\ngot  %v\nwant %v", got, want)
    }
}

const RFC3339_MILLIS = "2006-01-02T15:04:05.000Z07:00"

export function test_write_time_rfc3339(t: &testing::T) {
    for tm in ([time_pkg::Time]) { time_pkg::date(2000, 1, 2, 3, 4, 5, 0, time_pkg::utc), time_pkg::date(2000, 1, 2, 3, 4, 5, 400, time_pkg::local), time_pkg::date(2000, 11, 12, 3, 4, 500, 5e7, time_pkg::utc) } {
        let want = tm.format(RFC3339_MILLIS)
        let buf = buffer::new()
        defer buf.free()
        write_time_rfc3339_millis(buf, tm)
        let got = buf.string()
        if got != want {
            t.errorf("got %s, want %s", got, want)
        }
    }
}

export function benchmark_write_time(b: &testing::B) {
    let buf = buffer::new()
    defer buf.free()
    let tm = time_pkg::date(2022, 3, 4, 5, 6, 7, 823456789, time_pkg::local)
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            write_time_rfc3339_millis(buf, tm)
            buf.reset()
            i += 1
        }
    }
}
