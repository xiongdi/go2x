module logsink_test

import bytes
import errors
import math
import reflect
import runtime
import slices
import testing
import time
import "github.com/golang/glog/internal/logsink"
import "github.com/golang/glog/internal/stackdump"
import "github.com/google/go-cmp/cmp"

// A savingTextSink saves the data argument of the last Emit call made to it.
struct SavingTextSink {
    data: [byte],
}

export function (self_recv: SavingTextSink).enabled(_: &logsink::Meta) -> boolean {
    return true
}

export function (mutable s: &SavingTextSink).emit(meta: &logsink::Meta, data: [byte]) -> (integer, Error) {
    s.data = slices::clone(data)
    return (data.length(), nil)
}

export function test_thread_padding(t: &testing::T) {
    let original_sinks = logsink::structured_sinks
    defer function() {
        logsink::structured_sinks = original_sinks
    }()
    let sink: SavingTextSink = SavingTextSink {}
    logsink::text_sinks = ([logsink::Text]) { &sink }
    let (_, file, line, _) = runtime::caller(0)
    let mutable meta = &logsink::Meta { time: time::now(), file: file, line: line, severity: logsink::INFO }
    const MSG = "DOOMBAH!"
    for tc in ([struct { n: uint64, want: [byte] }; 8]) { struct { n: uint64, want: [byte] } { want: ("         " as [byte]), n: 0 }, struct { n: uint64, want: [byte] } { want: ("       1 " as [byte]), n: 1 }, struct { n: uint64, want: [byte] } { want: ("  912389 " as [byte]), n: 912389 }, struct { n: uint64, want: [byte] } { want: (" 2147483648 " as [byte]), n: math::MAX_INT32 + 1 }, struct { n: uint64, want: [byte] } { want: (" 9223372036854775806 " as [byte]), n: math::MAX_INT64 - 1 }, struct { n: uint64, want: [byte] } { want: (" 9223372036854775808 " as [byte]), n: math::MAX_INT64 + 1 }, struct { n: uint64, want: [byte] } { want: (" 9223372036854775817 " as [byte]), n: math::MAX_INT64 + 10 }, struct { n: uint64, want: [byte] } { want: (" 18446744073709551614 " as [byte]), n: math::MAX_UINT64 - 1 } } {
        meta.thread = (tc.n as int64)
        logsink::printf(meta, "%v", MSG)
        t.logf("logsink.Printf(%+v, \"%%v\", %q)", meta, MSG)
        if not bytes::contains(sink.data, tc.want) {
            t.errorf("needle = '%s' not found in %s", tc.want, sink.data)
        }
    }
}

export function test_fatal_message(t: &testing::T) {
    const MSG = "DOOOOOOM!"
    let (_, file, line, _) = runtime::caller(0)
    let meta = &logsink::Meta { time: time::now(), file: file, line: line, severity: logsink::FATAL }
    logsink::printf(meta, "%v", MSG)
    t.logf("logsink.Printf(%+v, \"%%v\", %q)", meta, MSG)
    let (got_meta, got_msg, ok) = logsink::fatal_message()
    if not ok or not reflect::deep_equal(got_meta, meta) or not bytes::contains(got_msg, (MSG as [byte])) {
        t.errorf("logsink.FatalMessage() = %+v, %q, %v", got_meta, got_msg, ok)
    }
}

export function test_structured_sink(t: &testing::T) {
    let original_sinks = logsink::structured_sinks
    defer function() {
        logsink::structured_sinks = original_sinks
    }()
    let test_stacktrace = stackdump::caller(0)
    for test in ([struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] }]) { struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink is called with expected format and args", format: "test %d", args: ([any]) { 1 }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSink {} } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink is called with expected meta", meta: logsink::Meta { severity: logsink::INFO, file: "base/go/logsink_test.go", line: 1, time: time::unix(1545321163, 0), thread: 1 }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSink {} } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink is called with expected meta (2)", meta: logsink::Meta { severity: logsink::ERROR, file: "foo.go", line: 1337, time: time::unix(0, 0), thread: 123 }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSink {} } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink returns error", format: "test", meta: logsink::Meta { severity: logsink::INFO, file: "base/go/logsink_test.go", line: 1, time: time::unix(1545321163, 0), thread: 1 }, want_err: true, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSink { err: errors::new("err") } } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink is StackWanter and WantStack() returns true", sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "sink is StackWanter and WantStack() returns false", sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: false }, want_stack: false } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "use stacktrace from args if available", format: "test\n%s", args: ([any]) { test_stacktrace }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true, want_stack_equal: &test_stacktrace } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "respect StackWanter contract", format: "test\n%s", args: ([any]) { test_stacktrace }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true, want_stack_equal: &test_stacktrace }, TestStructuredSinkAndWants { sink: &FakeStructuredSink {} } } }, struct { name: string, format: string, args: [any], meta: logsink::Meta, want_err: boolean, sinks: [TestStructuredSinkAndWants] } { name: "respect StackWanter contract for multiple sinks", format: "test\n%s", args: ([any]) { test_stacktrace }, sinks: ([TestStructuredSinkAndWants]) { TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true, want_stack_equal: &test_stacktrace }, TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: false }, want_stack: false }, TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true, want_stack_equal: &test_stacktrace }, TestStructuredSinkAndWants { sink: &FakeStructuredSink {}, want_stack: false }, TestStructuredSinkAndWants { sink: &FakeStructuredSinkThatWantsStack { want_stack_field: true }, want_stack: true, want_stack_equal: &test_stacktrace } } } } {
        t.run(test.name, function(t_1: &testing::T) {
            let mutable test_structured_sinks = ([logsink::Structured])::with_length(test.sinks.length())
            for (i, sink) in test.sinks {
                test_structured_sinks[i] = sink.sink
            }
            logsink::structured_sinks = test_structured_sinks
            let meta = test.meta
            let (_, err) = logsink::printf(&meta, test.format, test.args...)
            {
                let got_err = err != nil
                if got_err != test.want_err {
                    t_1.fatalf("logsink.Printf() = (_, %v), want err? %t", err, test.want_err)
                }
            }
            for test_structured_sink_and_wants in test.sinks {
                {
                    let (got, want) = (test_structured_sink_and_wants.sink.calls(), 1)
                    if got != want {
                        t_1.fatalf("sink.calls = %d, want %d", got, want)
                    }
                }
                let got_meta = test_structured_sink_and_wants.sink.got_meta()
                let cmp_ignore_some_fields = cmp::filter_path(function(p: cmp::Path) -> boolean {
                    return (p.string() == "stack") or (p.string() == "depth")
                }, cmp::ignore())
                {
                    let diff = cmp::diff(&test.meta, got_meta, cmp_ignore_some_fields)
                    if diff != "" {
                        t_1.errorf("sink.meta diff -want +got:\n%s", diff)
                    }
                }
                if test_structured_sink_and_wants.want_stack and (got_meta.stack == nil) {
                    t_1.errorf("sink.meta.Stack = %v, but WantStack = %t", got_meta.stack, test_structured_sink_and_wants.want_stack)
                } else if test_structured_sink_and_wants.want_stack_equal != nil {
                    {
                        let diff_1 = cmp::diff(test_structured_sink_and_wants.want_stack_equal, got_meta.stack)
                        if diff_1 != "" {
                            t_1.errorf("sink.meta.Stack diff -want +got:\n%s", diff_1)
                        }
                    }
                }
                {
                    let (got_1, want_1) = (got_meta.depth, 1)
                    if got_1 != want_1 {
                        t_1.errorf("sink.meta.Depth = %d, want %d", got_1, want_1)
                    }
                }
                {
                    let (got_2, want_2) = (test_structured_sink_and_wants.sink.got_format(), test.format)
                    if got_2 != want_2 {
                        t_1.errorf("sink.format = %q, want %q", got_2, want_2)
                    }
                }
                {
                    let diff_2 = cmp::diff(test.args, test_structured_sink_and_wants.sink.got_args())
                    if diff_2 != "" {
                        t_1.errorf("sink.args diff -want +got:\n%s", diff_2)
                    }
                }
            }
        })
    }
}

export function benchmark_structured_sink(b: &testing::B) {
    let original_sinks = logsink::structured_sinks
    defer function() {
        logsink::structured_sinks = original_sinks
    }()
    let noop = NoopStructuredSink {}
    let noop_ws = NoopStructuredSinkWantStack {}
    let string_ws = StringStructuredSinkWantStack {}
    let (_, file, line, _) = runtime::caller(0)
    let stack = stackdump::caller(0)
    let gen_meta = function(dump: &stackdump::Stack) -> &logsink::Meta {
        return &logsink::Meta { time: time::now(), file: file, line: line, severity: logsink::WARNING, thread: 1240, stack: dump }
    }
    for test in ([struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta }]) { struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_01_sinks_00_want_stack_pconly", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta___stack_01_sinks_01_want_stack_pconly", meta: gen_meta(&stack), sinks: ([logsink::Structured]) { noop_ws } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_01_sinks_01_want_stack_pconly", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop_ws } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_01_sinks_01_want_stack_string", meta: gen_meta(nil), sinks: ([logsink::Structured]) { string_ws } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_02_sinks_01_want_stack_pconly", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop_ws, noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_02_sinks_02_want_stack_string", meta: gen_meta(nil), sinks: ([logsink::Structured]) { string_ws, string_ws } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_10_sinks_00_want_stack_pconly", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop, noop, noop, noop, noop, noop, noop, noop, noop, noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_10_sinks_05_want_stack_pconly", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop, noop_ws, noop, noop, noop_ws, noop, noop_ws, noop_ws, noop_ws, noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta_nostack_10_sinks_05_want_stack_string", meta: gen_meta(nil), sinks: ([logsink::Structured]) { noop, string_ws, noop, noop, string_ws, noop, string_ws, string_ws, string_ws, noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta___stack_10_sinks_05_want_stack_pconly", meta: gen_meta(&stack), sinks: ([logsink::Structured]) { noop, noop_ws, noop, noop, noop_ws, noop, noop_ws, noop_ws, noop_ws, noop } }, struct { name: string, sinks: [logsink::Structured], meta: &logsink::Meta } { name: "meta___stack_10_sinks_05_want_stack_string", meta: gen_meta(&stack), sinks: ([logsink::Structured]) { noop, string_ws, noop, noop, string_ws, noop, string_ws, string_ws, string_ws, noop } } } {
        b.run(test.name, function(b_1: &testing::B) {
            logsink::structured_sinks = test.sinks
            let saved_stack = test.meta.stack
            let args = ([any]) { 1 }
            b_1.reset_timer()
            {
                let mutable i = 0
                while i < b_1.n {
                    let (_, err) = logsink::printf(test.meta, "test %d", args...)
                    if err != nil {
                        b_1.fatalf("logsink.Printf(): didn't expect any error while benchmarking, got %v", err)
                    }
                    test.meta.depth = 0
                    test.meta.stack = saved_stack
                    i += 1
                }
            }
        })
    }
}

// testStructuredSinkAndWants contains a StructuredSink under test
// and its wanted values. The struct is created to help with testing
// multiple StructuredSinks for Printf().
struct TestStructuredSinkAndWants {
    sink: TestStructuredSink,
    want_stack: boolean,
    want_stack_equal: &stackdump::Stack,
}

interface TestStructuredSink extends logsink::Structured {
    function got_meta() -> &logsink::Meta
    function got_format() -> string
    function got_args() -> [any]
    function calls() -> integer
}

struct FakeStructuredSink {
    err: Error,
    got_meta_field: &logsink::Meta,
    got_format_field: string,
    got_args_field: [any],
    calls_field: integer,
}

export function (s: &FakeStructuredSink).got_meta() -> &logsink::Meta {
    return s.got_meta_field
}

export function (s: &FakeStructuredSink).got_format() -> string {
    return s.got_format_field
}

export function (s: &FakeStructuredSink).got_args() -> [any] {
    return s.got_args_field
}

export function (s: &FakeStructuredSink).calls() -> integer {
    return s.calls_field
}

export function (mutable s: &FakeStructuredSink).printf(meta: &logsink::Meta, format: string, a: [any]...) -> (integer, Error) {
    s.got_meta_field = meta
    s.got_format_field = format
    s.got_args_field = a
    s.calls_field += 1
    return (0, s.err)
}

struct FakeStructuredSinkThatWantsStack {
    private FakeStructuredSink,
    want_stack_field: boolean,
}

export function (s: &FakeStructuredSinkThatWantsStack).want_stack(meta: &logsink::Meta) -> boolean {
    return s.want_stack_field
}

struct NoopStructuredSink {
}

export function (s: NoopStructuredSink).printf(meta: &logsink::Meta, format: string, a: [any]...) -> (integer, Error) {
    return (0, nil)
}

struct NoopStructuredSinkWantStack {
}

export function (s: NoopStructuredSinkWantStack).want_stack(_: &logsink::Meta) -> boolean {
    return true
}

export function (s: NoopStructuredSinkWantStack).printf(meta: &logsink::Meta, format: string, a: [any]...) -> (integer, Error) {
    return (0, nil)
}

struct StringStructuredSinkWantStack {
}

export function (s: StringStructuredSinkWantStack).want_stack(_: &logsink::Meta) -> boolean {
    return true
}

export function (s: StringStructuredSinkWantStack).printf(meta: &logsink::Meta, format: string, a: [any]...) -> (integer, Error) {
    return (meta.stack.string().length(), nil)
}

// TestStructuredTextWrapper tests StructuredTextWrapper.Printf().
// It validates the input received by each Text sink in StructuredTextWrapper.TextSinks
// by comparing it to the input received by a Text sink in logsink.TextSinks. We assume
// that logsink.TextSinks receives a correct input (that fact is already tested in log.test.go)
export function test_structured_text_wrapper(t: &testing::T) {
    let original_text_sinks = logsink::text_sinks
    defer function() {
        logsink::text_sinks = original_text_sinks
    }()
    let reference = FakeTextSink { enabled_field: true }
    logsink::text_sinks = ([logsink::Text]) { &reference }
    let meta = logsink::Meta { severity: logsink::INFO, file: "base/go/logsink_test.go", line: 1, time: time::unix(1545321163, 0), thread: 1 }
    let format = "test %d"
    let args = ([any]) { 1 }
    for test in ([struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean }]) { struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "no sinks", sinks: ([FakeTextSink])::with_length(0) }, struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "single sink", sinks: ([FakeTextSink]) { FakeTextSink { enabled_field: true, byte_count: 300 } }, want_byte_count: 300 }, struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "multiple sinks", sinks: ([FakeTextSink]) { FakeTextSink { enabled_field: true, byte_count: 100 }, FakeTextSink { enabled_field: true, byte_count: 300 }, FakeTextSink { enabled_field: true, byte_count: 200 } }, want_byte_count: 300 }, struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "some sinks disabled", sinks: ([FakeTextSink]) { FakeTextSink { enabled_field: true, byte_count: 100 }, FakeTextSink { enabled_field: true, byte_count: 200 }, FakeTextSink {}, FakeTextSink {} }, want_byte_count: 200 }, struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "all sinks disabled", sinks: ([FakeTextSink]) { FakeTextSink {}, FakeTextSink {}, FakeTextSink {} } }, struct { name: string, sinks: [FakeTextSink], want_byte_count: integer, want_err: boolean } { name: "error", sinks: ([FakeTextSink]) { FakeTextSink { enabled_field: true, byte_count: 100 }, FakeTextSink { enabled_field: true, err: errors::new("err") }, FakeTextSink { enabled_field: true, byte_count: 200 } }, want_err: true } } {
        t.run(test.name, function(t_1: &testing::T) {
            let mutable wrapper = logsink::StructuredTextWrapper {}
            for i in 0..<test.sinks.length() {
                wrapper.text_sinks = wrapper.text_sinks.appending(&test.sinks[i])
            }
            let mutable m = meta
            {
                let (_, err) = logsink::printf(&m, format, args)
                if err != nil {
                    t_1.fatalf("failed to write to reference sink: %v", err)
                }
            }
            m = meta
            let (n, err_1) = wrapper.printf(&m, format, args)
            {
                let got_err = err_1 != nil
                if got_err != test.want_err {
                    t_1.fatalf("StructuredTextWrapper.Printf() returned err=%v, want err? %t", err_1, test.want_err)
                }
            }
            if err_1 != nil {
                return
            }
            if n != test.want_byte_count {
                t_1.fatalf("StructuredTextWrapper.Printf() returned n=%v, want %v", n, test.want_byte_count)
            }
            for (i_1, sink) in test.sinks {
                if sink.enabled_field {
                    {
                        let (got, want) = (sink.calls, 1)
                        if got != want {
                            t_1.fatalf("sinks[%v].calls = %d, want %d", i_1, got, want)
                        }
                    }
                    {
                        let diff = cmp::diff(&meta, sink.got_meta)
                        if diff != "" {
                            t_1.errorf("sinks[%v].meta diff -want +got:\n%s", i_1, diff)
                        }
                    }
                    {
                        let (got_1, want_1) = (sink.got_bytes, reference.got_bytes)
                        if bytes::compare(got_1, want_1) != 0 {
                            t_1.errorf("sinks[%v].bytes = %s, want %s", i_1, got_1, want_1)
                        }
                    }
                } else {
                    {
                        let (got_2, want_2) = (sink.calls, 0)
                        if got_2 != want_2 {
                            t_1.fatalf("sinks[%v].calls = %d, want %d", i_1, got_2, want_2)
                        }
                    }
                }
            }
        })
    }
}

struct FakeTextSink {
    enabled_field: boolean,
    byte_count: integer,
    err: Error,
    got_meta: &logsink::Meta,
    got_bytes: [byte],
    calls: integer,
}

export function (s: &FakeTextSink).enabled(meta: &logsink::Meta) -> boolean {
    return s.enabled_field
}

export function (mutable s: &FakeTextSink).emit(meta: &logsink::Meta, bytes_1: [byte]) -> (integer, Error) {
    s.got_meta = meta
    s.got_bytes = bytes_1
    s.calls += 1
    return (s.byte_count, s.err)
}
