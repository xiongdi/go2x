// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module analysisflags_test

import fmt
import os
import os.exec
import runtime
import strings
import testing
import "golang.org/x/tools/x/analysis"
import "golang.org/x/tools/x/analysis/internal/analysisflags"

function main() {
    fmt::println(analysisflags::parse(([&analysis::Analyzer]) { &analysis::Analyzer { name: "a1", doc: "a1" }, &analysis::Analyzer { name: "a2", doc: "a2" }, &analysis::Analyzer { name: "a3", doc: "a3" } }, true))
    os::exit(0)
}

// This test fork/execs the main function above.
export function test_exec(t: &testing::T) {
    if runtime::GOOS != "linux" {
        t.skipf("skipping fork/exec test on this platform")
    }
    let progname = os::args[0]
    if os::getenv("ANALYSISFLAGS_CHILD") == "1" {
        os::args = strings::fields(progname + " " + os::getenv("FLAGS"))
        main()
        panic("unreachable")
    }
    for test in ([struct { flags: string, want: string }]) { struct { flags: string, want: string } { flags: "", want: "[a1 a2 a3]" }, struct { flags: string, want: string } { flags: "-a1=0", want: "[a2 a3]" }, struct { flags: string, want: string } { flags: "-a1=1", want: "[a1]" }, struct { flags: string, want: string } { flags: "-a1", want: "[a1]" }, struct { flags: string, want: string } { flags: "-a1=1 -a3=1", want: "[a1 a3]" }, struct { flags: string, want: string } { flags: "-a1=1 -a3=0", want: "[a1]" }, struct { flags: string, want: string } { flags: "-V=full", want: "analysisflags.test version devel" } } {
        let mutable cmd = exec::command(progname, "-test.run=test_exec")
        cmd.env = os::environ().appending_all(["ANALYSISFLAGS_CHILD=1", "FLAGS=" + test.flags])
        let (output, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("exec failed: %v; output=<<%s>>", err, output)
        }
        let got = strings::trim_space((output as string))
        if not strings::contains(got, test.want) {
            t.errorf("got %q, does not contain %q", got, test.want)
        }
    }
}
