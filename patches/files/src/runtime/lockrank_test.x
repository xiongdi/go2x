// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module runtime_test

import bytes
import internal.testenv
import os
import os.exec
import testing
import unsafe as _

//x:linkname test_lock_rank_generated runtime.TestLockRankGenerated
// Test that the generated code for the lock rank graph is up-to-date.
export function test_lock_rank_generated(t: &testing::T) {
    testenv::must_have_go_run(t)
    let cmd = testenv::clean_cmd_env(testenv::command(t, testenv::go_tool_path(t), "run", "mklockrank.x"))
    let (want, mutable err_inner) = cmd.output()
    if err_inner != nil {
        {
            let (ee, ok_inner) = try_as<&exec::ExitError>(err_inner)
            if ok_inner and (ee.stderr.length() > 0) {
                t.fatalf("%v: %v\n%s", cmd, err_inner, ee.stderr)
            }
        }
        t.fatalf("%v: %v", cmd, err_inner)
    }
    let (got, _tmp) = os::read_file("lockrank.x")
    err_inner = _tmp
    if err_inner != nil {
        t.fatal(err_inner)
    }
    if not bytes::equal(want, got) {
        t.fatalf("lockrank.x is out of date. Please run go generate.")
    }
}
