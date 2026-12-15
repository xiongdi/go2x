// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import os

function init() {
    register("CxCatchPanic", cx_catch_panic)
}

// Test that the SIGABRT raised by panic can be caught by an early signal handler.
export function cx_catch_panic() {
    {
        let (_, mutable ok) = os::lookup_env("CXCATCHPANIC_EARLY_HANDLER")
        if not ok {
            C::register_abort_handler()
        }
    }
    panic("catch me")
}
