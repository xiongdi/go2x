// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build go1.12

module multichecker_test

import fmt
import os
import os.exec
import runtime
import testing
import "golang.org/x/tools/x/analysis"
import "golang.org/x/tools/x/analysis/multichecker"
import "golang.org/x/tools/x/analysis/passes/findcall"
import "golang.org/x/tools/internal/testenv"

function main() {
    let fail = &analysis::Analyzer { name: "fail", doc: "always fail on a package 'sort'", run: function(pass: &analysis::Pass) -> (any, Error) {
        if pass.pkg.path() == "sort" {
            return (nil, fmt::errorf("failed"))
        }
        return (nil, nil)
    } }
    multichecker::main(findcall::analyzer, fail)
}

// TestExitCode ensures that analysis failures are reported correctly.
// This test fork/execs the main function above.
export function test_exit_code(t: &testing::T) {
    if runtime::GOOS != "linux" {
        t.skipf("skipping fork/exec test on this platform")
    }
    if os::getenv("MULTICHECKER_CHILD") == "1" {
        os::args = os::args[2..]
        os::args[0] = "vet"
        main()
        panic("unreachable")
    }
    testenv::needs_tool(t, "go")
    for test in ([struct { args: [string], want: integer }]) { struct { args: [string], want: integer } { args: ([string]) { "nosuchdir/..." }, want: 1 }, struct { args: [string], want: integer } { args: ([string]) { "nosuchpkg" }, want: 1 }, struct { args: [string], want: integer } { args: ([string]) { "-unknownflag" }, want: 2 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=panic", "io" }, want: 3 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall=0", "io" }, want: 0 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=nosuchfunc", "io" }, want: 0 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=panic", "sort", "io" }, want: 1 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=panic", "-json", "io" }, want: 0 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=panic", "-json", "io" }, want: 0 }, struct { args: [string], want: integer } { args: ([string]) { "-findcall.name=panic", "-json", "sort", "io" }, want: 0 } } {
        let mutable args = ([string]) { "-test.run=test_exit_code", "--" }
        args = args.extend(test.args)
        let mutable cmd = exec::command(os::args[0], args...)
        cmd.env = os::environ().appending("MULTICHECKER_CHILD=1")
        let (out, err) = cmd.combined_output()
        if out.length() > 0 {
            t.logf("%s: out=<<%s>>", test.args, out)
        }
        let mutable exitcode: integer = 0
        {
            let (err_1, ok) = try_as<&exec::ExitError>(err)
            if ok {
                exitcode = err_1.exit_code()
            }
        }
        if exitcode != test.want {
            t.errorf("%s: exited %d, want %d", test.args, exitcode, test.want)
        }
    }
}
