// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import log
import os

function main() {
    if os::geteuid() == os::getuid() {
        os::exit(99)
    }
    fmt::fprintf(os::stdout, "GOTRACEBACK=%s\n", os::getenv("GOTRACEBACK"))
    let (mutable f, mutable err) = os::open_file(os::getenv("TEST_OUTPUT"), os::O_CREATE | os::O_RDWR, 0600)
    if err != nil {
        log::fatalf("os.Open failed: %s", err)
    }
    defer f.close()
    fmt::fprintf(os::stderr, "hello\n")
}
