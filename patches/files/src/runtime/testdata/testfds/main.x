// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import io
import log
import os

function main() {
    let (mutable f, mutable err) = os::open_file(os::getenv("TEST_OUTPUT"), os::O_CREATE | os::O_RDWR, 0600)
    if err != nil {
        log::fatalf("os.Open failed: %s", err)
    }
    defer f.close()
    let (mutable b, _tmp) = io::read_all(os::stdin)
    err = _tmp
    if err != nil {
        log::fatalf("io.ReadAll(os.Stdin) failed: %s", err)
    }
    if b.length() != 0 {
        log::fatalf("io.ReadAll(os.Stdin) returned non-nil: %x", b)
    }
    fmt::fprintf(os::stdout, "stdout\n")
    fmt::fprintf(os::stderr, "stderr\n")
}
