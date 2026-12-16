// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/ehooks_test.x
module runtime_test

import os.exec
import strings
import testing

export function test_exit_hooks(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping due to -short")
    }
    let scenarios: [struct { mode: string, expected: string, musthave: [string] }] = [
        struct { mode: string, expected: string, musthave: [string] } { mode: "simple", expected: "bar foo" },
        struct { mode: string, expected: string, musthave: [string] } { mode: "goodexit", expected: "orange apple" },
        struct { mode: string, expected: string, musthave: [string] } { mode: "badexit", expected: "blub blix" },
        struct { mode: string, expected: string, musthave: [string] } { mode: "panics", musthave: ["fatal error: exit hook invoked panic", "main.test_panics"] },
        struct { mode: string, expected: string, musthave: [string] } { mode: "callsexit", musthave: ["fatal error: exit hook invoked exit"] },
        struct { mode: string, expected: string, musthave: [string] } { mode: "exit2", expected: "" }
    ]
    let (exe, err) = build_test_prog(t, "testexithooks")
    if err != nil {
        t.fatal(err)
    }
    for s in scenarios {
        let mutable cmd = exec::command(exe, ["-mode", s.mode]...)
        let (out, _) = cmd.combined_output()
        let mutable outs = strings::replace_all(out as string, "\n", " ")
        outs = strings::trim_space(outs)
        if s.expected != "" and s.expected != outs {
            t.fatalf("failed %s: wanted %q\noutput:\n%s", s.mode, s.expected, outs)
        }
        for need in s.musthave {
            if not strings::contains(outs, need) {
                t.fatalf("failed mode %s: output does not contain %q\noutput:\n%s", s.mode, need, outs)
            }
        }
        if s.expected == "" and s.musthave == nil and outs != "" {
            t.errorf("failed mode %s: wanted no output\noutput:\n%s", s.mode, outs)
        }
    }
}
