// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module slog

import bytes
import context
import io
import log as log_pkg
import path.filepath
import regexp
import runtime
import strings
import sync
import testing
import time as time_pkg
import "golang.org/x/exp/slices"

// textTimeRE is a regexp to match log timestamps for Text handler.
// This is RFC3339Nano with the fixed 3 digit sub-second precision.
const TEXT_TIME_RE = "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}\\.\\d{3}(Z|[+-]\\d{2}:\\d{2})"

// jsonTimeRE is a regexp to match log timestamps for Text handler.
// This is RFC3339Nano with an arbitrary sub-second precision.
const JSON_TIME_RE = "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d+)?(Z|[+-]\\d{2}:\\d{2})"

export function test_log_text_handler(t: &testing::T) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let l = new(new_text_handler(&buf, nil))
    let check = function(mutable want: string) {
        t.helper()
        if want != "" {
            want = "time=" + TEXT_TIME_RE + " " + want
        }
        check_log_output(t, buf.string(), want)
        buf.reset()
    }
    l.info("msg", "a", 1, "b", 2)
    check("level=INFO msg=msg a=1 b=2")
    l.debug("bg", int_val("a", 1), "b", 2)
    check("")
    l.warn("w", duration("dur", 3 * time_pkg::SECOND))
    check("level=WARN msg=w dur=3s")
    l.error("bad", "a", 1)
    check("level=ERROR msg=bad a=1")
    l.log(nil, LEVEL_WARN + 1, "w", int_val("a", 1), string_val("b", "two"))
    check("level=WARN\\+1 msg=w a=1 b=two")
    l.log_attrs(nil, LEVEL_INFO + 1, "a b c", int_val("a", 1), string_val("b", "two"))
    check("level=INFO\\+1 msg=\"a b c\" a=1 b=two")
    l.info("info", "a", ([Attr]) { int_val("i", 1) })
    check("level=INFO msg=info a.i=1")
    l.info("info", "a", group_value(int_val("i", 1)))
    check("level=INFO msg=info a.i=1")
}

export function test_connections(t: &testing::T) {
    let logbuf: bytes::Buffer = bytes::Buffer {}
    let slogbuf: bytes::Buffer = bytes::Buffer {}
    let current_logger = default()
    set_default(new(new_default_handler(log_pkg::output)))
    t.cleanup(function() {
        set_default(current_logger)
    })
    log_pkg::set_output(&logbuf)
    log_pkg::set_flags(log_pkg::LSHORTFILE & ~log_pkg::LSTD_FLAGS)
    info("msg", "a", 1)
    check_log_output(t, logbuf.string(), "logger_test.x:\\d+: INFO msg a=1")
    logbuf.reset()
    warn("msg", "b", 2)
    check_log_output(t, logbuf.string(), "logger_test.x:\\d+: WARN msg b=2")
    logbuf.reset()
    error_val("msg", "err", io::eof, "c", 3)
    check_log_output(t, logbuf.string(), "logger_test.x:\\d+: ERROR msg err=EOF c=3")
    logbuf.reset()
    debug("msg", "c", 3)
    check_log_output(t, logbuf.string(), "")
    t.run("wrap default handler", function(t_1: &testing::T) {
        t_1.skip("skip until this package is in the standard library")
        let logger = new(WrappingHandler { h: default().handler() })
        logger.info("msg", "d", 4)
        check_log_output(t_1, logbuf.string(), "logger_test.x:\\d+: INFO msg d=4")
    })
    set_default(new(new_text_handler(&slogbuf, &HandlerOptions { add_source: true })))
    log_pkg::print("msg2")
    check_log_output(t, slogbuf.string(), "time=" + TEXT_TIME_RE + " level=INFO source=.*logger_test.x:\\d+ msg=msg2")
    slogbuf.reset()
    set_default(new(new_text_handler(&slogbuf, &HandlerOptions { level: LEVEL_WARN })))
    log_pkg::print("should not appear")
    {
        let got = slogbuf.string()
        if got != "" {
            t.errorf("got %q, want empty", got)
        }
    }
    logbuf.reset()
    slogbuf.reset()
    log_pkg::set_output(&logbuf)
    log_pkg::set_flags(log_pkg::LSHORTFILE & ~log_pkg::LSTD_FLAGS)
    log_pkg::print("msg3")
    check_log_output(t, logbuf.string(), "logger_test.x:\\d+: msg3")
    {
        let got_1 = slogbuf.string()
        if got_1 != "" {
            t.errorf("got %q, want empty", got_1)
        }
    }
}

struct WrappingHandler {
    h: Handler,
}

export function (h: WrappingHandler).enabled(ctx: context::Context, level: Level) -> boolean {
    return h.h.enabled(ctx, level)
}

export function (h: WrappingHandler).with_group(name: string) -> Handler {
    return h.h.with_group(name)
}

export function (h: WrappingHandler).with_attrs(as_: [Attr]) -> Handler {
    return h.h.with_attrs(as_)
}

export function (h: WrappingHandler).handle(ctx: context::Context, r: Record) -> Error {
    return h.h.handle(ctx, r)
}

export function test_attrs(t: &testing::T) {
    let check = function(got: [Attr], want: [Attr]...) {
        t.helper()
        if not attrs_equal(got, want) {
            t.errorf("got %v, want %v", got, want)
        }
    }
    let l1 = new(&CaptureHandler {}).with("a", 1)
    let l2 = new(l1.handler()).with("b", 2)
    l2.info("m", "c", 3)
    let h = assert_as<&CaptureHandler>(l2.handler())
    check(h.attrs, int_val("a", 1), int_val("b", 2))
    check(attrs_slice(h.r), int_val("c", 3))
}

export function test_call_depth(t: &testing::T) {
    let h = &CaptureHandler {}
    let mutable start_line: integer = 0
    let check = function(count: integer) {
        t.helper()
        const WANT_FUNC = "golang.org/x/exp/slog.test_call_depth"
        const WANT_FILE = "logger_test.x"
        let want_line = start_line + (count * 2)
        let got = h.r.source()
        let got_file = filepath::base(got.file)
        if (got.function != WANT_FUNC) or (got_file != WANT_FILE) or (got.line != want_line) {
            t.errorf("got (%s, %s, %d), want (%s, %s, %d)", got.function, got_file, got.line, WANT_FUNC, WANT_FILE, want_line)
        }
    }
    let logger = new(h)
    set_default(logger)
    let (f, _) = runtime::callers_frames(([uintptr]) { caller_pc(2) }).next()
    start_line = f.line + 2
    logger.log(nil, LEVEL_INFO, "")
    check(0)
    logger.log_attrs(nil, LEVEL_INFO, "")
    check(1)
    logger.debug("")
    check(2)
    logger.info("")
    check(3)
    logger.warn("")
    check(4)
    logger.error("")
    check(5)
    debug("")
    check(6)
    info("")
    check(7)
    warn("")
    check(8)
    error_val("")
    check(9)
    log(nil, LEVEL_INFO, "")
    check(10)
    log_attrs(nil, LEVEL_INFO, "")
    check(11)
}

export function test_alloc(t: &testing::T) {
    let dl = new(DiscardHandler {})
    defer function(d: &Logger) {
        set_default(d)
    }(default())
    set_default(dl)
    t.run("Info", function(t_1: &testing::T) {
        want_allocs(t_1, 0, function() {
            info("hello")
        })
    })
    t.run("Error", function(t_2: &testing::T) {
        want_allocs(t_2, 0, function() {
            error_val("hello")
        })
    })
    t.run("logger.Info", function(t_3: &testing::T) {
        want_allocs(t_3, 0, function() {
            dl.info("hello")
        })
    })
    t.run("logger.Log", function(t_4: &testing::T) {
        want_allocs(t_4, 0, function() {
            dl.log(nil, LEVEL_DEBUG, "hello")
        })
    })
    t.run("2 pairs", function(t_5: &testing::T) {
        let s = "abc"
        let i = 2000
        want_allocs(t_5, 2, function() {
            dl.info("hello", "n", i, "s", s)
        })
    })
    t.run("2 pairs disabled inline", function(t_6: &testing::T) {
        let l = new(DiscardHandler { disabled: true })
        let s_1 = "abc"
        let i_1 = 2000
        want_allocs(t_6, 2, function() {
            l.log(nil, LEVEL_INFO, "hello", "n", i_1, "s", s_1)
        })
    })
    t.run("2 pairs disabled", function(t_7: &testing::T) {
        let l_1 = new(DiscardHandler { disabled: true })
        let s_2 = "abc"
        let i_2 = 2000
        want_allocs(t_7, 0, function() {
            if l_1.enabled(nil, LEVEL_INFO) {
                l_1.log(nil, LEVEL_INFO, "hello", "n", i_2, "s", s_2)
            }
        })
    })
    t.run("9 kvs", function(t_8: &testing::T) {
        let s_3 = "abc"
        let i_3 = 2000
        let d_1 = time_pkg::SECOND
        want_allocs(t_8, 11, function() {
            dl.info("hello", "n", i_3, "s", s_3, "d", d_1, "n", i_3, "s", s_3, "d", d_1, "n", i_3, "s", s_3, "d", d_1)
        })
    })
    t.run("pairs", function(t_9: &testing::T) {
        want_allocs(t_9, 0, function() {
            dl.info("", "error", io::eof)
        })
    })
    t.run("attrs1", function(t_10: &testing::T) {
        want_allocs(t_10, 0, function() {
            dl.log_attrs(nil, LEVEL_INFO, "", int_val("a", 1))
        })
        want_allocs(t_10, 0, function() {
            dl.log_attrs(nil, LEVEL_INFO, "", any_val("error", io::eof))
        })
    })
    t.run("attrs3", function(t_11: &testing::T) {
        want_allocs(t_11, 0, function() {
            dl.log_attrs(nil, LEVEL_INFO, "hello", int_val("a", 1), string_val("b", "two"), duration("c", time_pkg::SECOND))
        })
    })
    t.run("attrs3 disabled", function(t_12: &testing::T) {
        let logger = new(DiscardHandler { disabled: true })
        want_allocs(t_12, 0, function() {
            logger.log_attrs(nil, LEVEL_INFO, "hello", int_val("a", 1), string_val("b", "two"), duration("c", time_pkg::SECOND))
        })
    })
    t.run("attrs6", function(t_13: &testing::T) {
        want_allocs(t_13, 1, function() {
            dl.log_attrs(nil, LEVEL_INFO, "hello", int_val("a", 1), string_val("b", "two"), duration("c", time_pkg::SECOND), int_val("d", 1), string_val("e", "two"), duration("f", time_pkg::SECOND))
        })
    })
    t.run("attrs9", function(t_14: &testing::T) {
        want_allocs(t_14, 1, function() {
            dl.log_attrs(nil, LEVEL_INFO, "hello", int_val("a", 1), string_val("b", "two"), duration("c", time_pkg::SECOND), int_val("d", 1), string_val("e", "two"), duration("f", time_pkg::SECOND), int_val("d", 1), string_val("e", "two"), duration("f", time_pkg::SECOND))
        })
    })
}

export function test_set_attrs(t: &testing::T) {
    for test in ([struct { args: [any], want: [Attr] }]) { struct { args: [any], want: [Attr] } { args: nil, want: nil }, struct { args: [any], want: [Attr] } { args: ([any]) { "a", 1 }, want: ([Attr]) { int_val("a", 1) } }, struct { args: [any], want: [Attr] } { args: ([any]) { "a", 1, "b", "two" }, want: ([Attr]) { int_val("a", 1), string_val("b", "two") } }, struct { args: [any], want: [Attr] } { args: ([any]) { "a" }, want: ([Attr]) { string_val(BAD_KEY, "a") } }, struct { args: [any], want: [Attr] } { args: ([any]) { "a", 1, "b" }, want: ([Attr]) { int_val("a", 1), string_val(BAD_KEY, "b") } }, struct { args: [any], want: [Attr] } { args: ([any]) { "a", 1, 2, 3 }, want: ([Attr]) { int_val("a", 1), int_val(BAD_KEY, 2), int_val(BAD_KEY, 3) } } } {
        let r = new_record(time_pkg::Time {}, 0, "", 0)
        r.add(test.args...)
        let got = attrs_slice(r)
        if not attrs_equal(got, test.want) {
            t.errorf("%v:\ngot  %v\nwant %v", test.args, got, test.want)
        }
    }
}

export function test_set_default(t: &testing::T) {
    let (ctx, cancel) = context::with_timeout(context::background(), time_pkg::SECOND)
    defer cancel()
    defer function(w: io::Writer) {
        log_pkg::set_output(w)
    }(log_pkg::writer())
    log_pkg::set_output(io::discard)
    concurrently { function() {
        info("A")
        set_default(default())
        info("B")
        cancel()
    }() }
    ctx.done().receive()
    {
        let err = ctx.err()
        if err != context::canceled {
            t.errorf("wanted canceled, got %v", err)
        }
    }
}

export function test_logger_error(t: &testing::T) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let remove_time = function(_: [string], a: Attr) -> Attr {
        if a.key == TIME_KEY {
            return Attr {}
        }
        return a
    }
    let l = new(new_text_handler(&buf, &HandlerOptions { replace_attr: remove_time }))
    l.error("msg", "err", io::eof, "a", 1)
    check_log_output(t, buf.string(), "level=ERROR msg=msg err=EOF a=1")
    buf.reset()
    l.error("msg", "err", io::eof, "a")
    check_log_output(t, buf.string(), "level=ERROR msg=msg err=EOF !BADKEY=a")
}

export function test_new_log_logger(t: &testing::T) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let h = new_text_handler(&buf, nil)
    let ll = new_log_logger(h, LEVEL_WARN)
    ll.print("hello")
    check_log_output(t, buf.string(), "time=" + TEXT_TIME_RE + " level=WARN msg=hello")
}

function check_log_output(t: &testing::T, mutable got: string, mutable want_regexp: string) {
    t.helper()
    got = clean(got)
    want_regexp = "^" + want_regexp + "$"
    let (matched, err) = regexp::match_string(want_regexp, got)
    if err != nil {
        t.fatal(err)
    }
    if not matched {
        t.errorf("\ngot  %s\nwant %s", got, want_regexp)
    }
}

// clean prepares log output for comparison.
function clean(mutable s: string) -> string {
    if (s.length() > 0) and (s[s.length() - 1] == '\n') {
        s = s[..<s.length() - 1]
    }
    return strings::replace_all(s, "\n", "~")
}

struct CaptureHandler {
    mu: sync::Mutex,
    r: Record,
    attrs: [Attr],
    groups: [string],
}

export function (mutable h: &CaptureHandler).handle(ctx: context::Context, r: Record) -> Error {
    h.mu.lock()
    defer h.mu.unlock()
    h.r = r
    return nil
}

export function (self_recv: &CaptureHandler).enabled(_: context::Context, _: Level) -> boolean {
    return true
}

export function (c: &CaptureHandler).with_attrs(as_: [Attr]) -> Handler {
    c.mu.lock()
    defer c.mu.unlock()
    let mutable c2: CaptureHandler = CaptureHandler {}
    c2.r = c.r
    c2.groups = c.groups
    c2.attrs = concat(c.attrs, as_)
    return &c2
}

export function (c: &CaptureHandler).with_group(name: string) -> Handler {
    c.mu.lock()
    defer c.mu.unlock()
    let mutable c2: CaptureHandler = CaptureHandler {}
    c2.r = c.r
    c2.attrs = c.attrs
    c2.groups = slices::clip(c.groups).appending(name)
    return &c2
}

struct DiscardHandler {
    disabled: boolean,
    attrs: [Attr],
}

export function (d: DiscardHandler).enabled(_: context::Context, _: Level) -> boolean {
    return not d.disabled
}

export function (self_recv: DiscardHandler).handle(_: context::Context, _: Record) -> Error {
    return nil
}

export function (mutable d: DiscardHandler).with_attrs(as_: [Attr]) -> Handler {
    d.attrs = concat(d.attrs, as_)
    return d
}

export function (h: DiscardHandler).with_group(name: string) -> Handler {
    return h
}

// concat returns a new slice with the elements of s1 followed
// by those of s2. The slice has no additional capacity.
function concat<T>(s1: [T], s2: [T]) -> [T] {
    let s = ([T])::with_length(s1.length() + s2.length())
    s.copy_from(s1)
    s[s1.length()..].copy_from(s2)
    return s
}

// This is a simple benchmark. See the benchmarks subdirectory for more extensive ones.
export function benchmark_nop_log(b: &testing::B) {
    let ctx = context::background()
    let l = new(&CaptureHandler {})
    b.run("no attrs", function(b_1: &testing::B) {
        b_1.report_allocs()
        {
            let mutable i = 0
            while i < b_1.n {
                l.log_attrs(nil, LEVEL_INFO, "msg")
                i += 1
            }
        }
    })
    b.run("attrs", function(b_2: &testing::B) {
        b_2.report_allocs()
        {
            let mutable i_1 = 0
            while i_1 < b_2.n {
                l.log_attrs(nil, LEVEL_INFO, "msg", int_val("a", 1), string_val("b", "two"), bool_val("c", true))
                i_1 += 1
            }
        }
    })
    b.run("attrs-parallel", function(b_3: &testing::B) {
        b_3.report_allocs()
        b_3.run_parallel(function(pb: &testing::PB) {
            while pb.next() {
                l.log_attrs(nil, LEVEL_INFO, "msg", int_val("a", 1), string_val("b", "two"), bool_val("c", true))
            }
        })
    })
    b.run("keys-values", function(b_4: &testing::B) {
        b_4.report_allocs()
        {
            let mutable i_2 = 0
            while i_2 < b_4.n {
                l.log(nil, LEVEL_INFO, "msg", "a", 1, "b", "two", "c", true)
                i_2 += 1
            }
        }
    })
    b.run("WithContext", function(b_5: &testing::B) {
        b_5.report_allocs()
        {
            let mutable i_3 = 0
            while i_3 < b_5.n {
                l.log_attrs(ctx, LEVEL_INFO, "msg2", int_val("a", 1), string_val("b", "two"), bool_val("c", true))
                i_3 += 1
            }
        }
    })
    b.run("WithContext-parallel", function(b_6: &testing::B) {
        b_6.report_allocs()
        b_6.run_parallel(function(pb_1: &testing::PB) {
            while pb_1.next() {
                l.log_attrs(ctx, LEVEL_INFO, "msg", int_val("a", 1), string_val("b", "two"), bool_val("c", true))
            }
        })
    })
}

// callerPC returns the program counter at the given stack depth.
function caller_pc(depth: integer) -> uintptr {
    let pcs: [uintptr; 1] = ([uintptr; 1])::zero()
    runtime::callers(depth, pcs[..])
    return pcs[0]
}

// panicTextAndJsonMarshaler is a type that panics in MarshalText and MarshalJSON.
struct PanicTextAndJsonMarshaler {
    msg: any,
}

export function (p: PanicTextAndJsonMarshaler).marshal_text() -> ([byte], Error) {
    panic(p.msg)
}

export function (p: PanicTextAndJsonMarshaler).marshal_json() -> ([byte], Error) {
    panic(p.msg)
}

export function test_panics(t: &testing::T) {
    let current_logger = default()
    let current_log_writer = log_pkg::writer()
    let current_log_flags = log_pkg::flags()
    t.cleanup(function() {
        set_default(current_logger)
        log_pkg::set_output(current_log_writer)
        log_pkg::set_flags(current_log_flags)
    })
    let log_buf: bytes::Buffer = bytes::Buffer {}
    log_pkg::set_output(&log_buf)
    log_pkg::set_flags(log_pkg::LSHORTFILE & ~log_pkg::LSTD_FLAGS)
    set_default(new(new_default_handler(log_pkg::output)))
    for pt in ([struct { in: any, out: string }]) { struct { in: any, out: string } { in: (nil as (&PanicTextAndJsonMarshaler)), out: "logger_test.x:\\d+: INFO msg p=<nil>" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: io::err_unexpected_eof }, out: "logger_test.x:\\d+: INFO msg p=\"!PANIC: unexpected EOF\"" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: "panicking" }, out: "logger_test.x:\\d+: INFO msg p=\"!PANIC: panicking\"" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: 42 }, out: "logger_test.x:\\d+: INFO msg p=\"!PANIC: 42\"" } } {
        info("msg", "p", pt.in)
        check_log_output(t, log_buf.string(), pt.out)
        log_buf.reset()
    }
    set_default(new(new_json_handler(&log_buf, nil)))
    for pt_1 in ([struct { in: any, out: string }]) { struct { in: any, out: string } { in: (nil as (&PanicTextAndJsonMarshaler)), out: "{\"time\":\"" + JSON_TIME_RE + "\",\"level\":\"INFO\",\"msg\":\"msg\",\"p\":null}" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: io::err_unexpected_eof }, out: "{\"time\":\"" + JSON_TIME_RE + "\",\"level\":\"INFO\",\"msg\":\"msg\",\"p\":\"!PANIC: unexpected EOF\"}" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: "panicking" }, out: "{\"time\":\"" + JSON_TIME_RE + "\",\"level\":\"INFO\",\"msg\":\"msg\",\"p\":\"!PANIC: panicking\"}" }, struct { in: any, out: string } { in: PanicTextAndJsonMarshaler { msg: 42 }, out: "{\"time\":\"" + JSON_TIME_RE + "\",\"level\":\"INFO\",\"msg\":\"msg\",\"p\":\"!PANIC: 42\"}" } } {
        info("msg", "p", pt_1.in)
        check_log_output(t, log_buf.string(), pt_1.out)
        log_buf.reset()
    }
}
