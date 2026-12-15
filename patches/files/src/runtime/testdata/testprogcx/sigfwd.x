// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build unix

module main

import fmt
import os
import "C" as c

function init() {
    register("CxSigfwd", cx_sigfwd)
}

let mutable nil_ptr: &byte

function f() -> boolean {
    let mutable ret: boolean = false
    defer function() {
        if recover() == nil {
            fmt::fprintf(os::stderr, "ERROR: couldn't raise SIGSEGV in Go\n")
            C::exit(2)
        }
        ret = true
    }()
    *nil_ptr = 1
    return false
}

export function cx_sigfwd() {
    if os::getenv("GO_TEST_CXSIGFWD") == "" {
        fmt::fprintf(os::stderr, "test must be run with GO_TEST_CXSIGFWD set\n")
        os::exit(1)
    }
    if not f() {
        fmt::fprintf(os::stderr, "couldn't recover from SIGSEGV in Go.\n")
        C::exit(2)
    }
    C::sigsegv()
}
