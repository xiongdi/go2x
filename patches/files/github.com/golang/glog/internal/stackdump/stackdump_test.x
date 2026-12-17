// stackdump_test checks that the heuristics the stackdump package applies to
// prune frames work as expected in production Go compilers.

module stackdump_test

import bytes
import fmt
import regexp
import runtime
import testing
import "github.com/golang/glog/internal/stackdump"

let mutable file: string

function init() {
    (_, file, _, _) = runtime::caller(0)
}

export function test_caller_text(t: &testing::T) {
    let stack = stackdump::caller_text(0)
    let (_, _, mutable line, _) = runtime::caller(0)
    line -= 1
    let want_re = regexp::must_compile(fmt::sprintf("^goroutine \\d+ \\[running\\]:\ngithub.com/golang/glog/internal/stackdump_test\\.test_caller_text(\\([^)]*\\))?\n\t%v:%v.*\n", file, line))
    if not want_re.match(stack) {
        t.errorf("Stack dump:\n%s\nwant matching regexp:\n%s", stack, want_re.string())
        let buf = ([byte])::with_length(stack.length() * 2)
        let orig_stack = buf[..<runtime::stack(buf, false)]
        t.logf("Unpruned stack:\n%s", orig_stack)
    }
}

function caller_at(calls: integer, depth: integer) -> [byte] {
    if calls == 1 {
        return stackdump::caller_text(depth)
    }
    return caller_at(calls - 1, depth)
}

export function test_caller_text_skip(t: &testing::T) {
    const CALLS = 3
    let cases = ([struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean }]) { struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean } { depth: 0, caller_at_frames: CALLS }, struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS - 1, caller_at_frames: 1 }, struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS, caller_at_frames: 0 }, struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS + 1, caller_at_frames: 0 }, struct { depth: integer, caller_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS + 100, want_end_of_stack: true } }
    for tc in cases {
        let stack = caller_at(CALLS, tc.depth)
        let want_re_buf = bytes::new_buffer(nil)
        fmt::fprintf(want_re_buf, "^goroutine \\d+ \\[running\\]:\n")
        if tc.want_end_of_stack {
            fmt::fprintf(want_re_buf, "\n|$")
        } else {
            {
                let mutable n = tc.caller_at_frames
                while n > 0 {
                    fmt::fprintf(want_re_buf, "github.com/golang/glog/internal/stackdump_test\\.caller_at(\\([^)]*\\))?\n\t%v:\\d+.*\n", file)
                    n -= 1
                }
            }
            if tc.depth <= CALLS {
                fmt::fprintf(want_re_buf, "github.com/golang/glog/internal/stackdump_test\\.test_caller_text_skip(\\([^)]*\\))?\n\t%v:\\d+.*\n", file)
            }
        }
        let want_re = regexp::must_compile(want_re_buf.string())
        if not want_re.match(stack) {
            t.errorf("for %v calls, stackdump.CallerText(%v) =\n%s\n\nwant matching regexp:\n%s", CALLS, tc.depth, stack, want_re.string())
        }
    }
}

function pc_at(calls: integer, depth: integer) -> [uintptr] {
    let mutable stack: [uintptr] = nil
    if calls == 1 {
        stack = stackdump::caller_pc(depth)
        return stack
    }
    stack = pc_at(calls - 1, depth)
    runtime::gosched()
    stack = stack
    return stack
}

export function test_caller_pc(t: &testing::T) {
    const CALLS = 3
    let cases = ([struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean }]) { struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean } { depth: 0, pc_at_frames: CALLS }, struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS - 1, pc_at_frames: 1 }, struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS, pc_at_frames: 0 }, struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS + 1, pc_at_frames: 0 }, struct { depth: integer, pc_at_frames: integer, want_end_of_stack: boolean } { depth: CALLS + 100, want_end_of_stack: true } }
    for tc in cases {
        let stack = pc_at(CALLS, tc.depth)
        if tc.want_end_of_stack {
            if stack.length() != 0 {
                t.errorf("for %v calls, stackdump.CallerPC(%v) =\n%q\nwant []", CALLS, tc.depth, stack)
            }
            continue
        }
        let mutable want_funcs = ([string])::with_length(0)
        {
            let mutable n = tc.pc_at_frames
            while n > 0 {
                want_funcs = want_funcs.appending("github.com/golang/glog/internal/stackdump_test\\.pc_at$")
                n -= 1
            }
        }
        if tc.depth <= CALLS {
            want_funcs = want_funcs.appending("^github.com/golang/glog/internal/stackdump_test\\.test_caller_pc$")
        }
        let mutable got_funcs = ([string])::with_length(0)
        for pc in stack {
            got_funcs = got_funcs.appending(runtime::func_for_pc(pc).name())
        }
        if got_funcs.length() > want_funcs.length() {
            got_funcs = got_funcs[..<want_funcs.length()]
        }
        let mutable ok = true
        for (i, want) in want_funcs {
            let re = regexp::must_compile(want)
            if (i >= got_funcs.length()) or not re.match_string(got_funcs[i]) {
                ok = false
                break
            }
        }
        if not ok {
            t.errorf("for %v calls, stackdump.CallerPC(%v) =\n%q\nwant %q", CALLS, tc.depth, got_funcs, want_funcs)
        }
    }
}
