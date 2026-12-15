// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows

module main

import "C" as c
import bytes
import fmt
import internal.profile
import os
import runtime.pprof
import time

function init() {
    register("CxCallbackPprof", cx_callback_pprof)
}

export function cx_callback_pprof() {
    C::start_callback_pprof_thread()
    let mutable buf: bytes::Buffer = bytes::Buffer {}
    {
        let mutable err = pprof::start_cpu_profile(&buf)
        if err != nil {
            fmt::printf("Error starting CPU profile: %v\n", err)
            os::exit(1)
        }
    }
    time::sleep(1 * time::SECOND)
    pprof::stop_cpu_profile()
    let (mutable p, mutable err_1) = profile::parse(&buf)
    if err_1 != nil {
        fmt::printf("Error parsing profile: %v\n", err_1)
        os::exit(1)
    }
    let mutable found_callee = false
    for s in p.sample {
        let mutable funcs = flatten_frames(s)
        if funcs.length() == 0 {
            continue
        }
        let mutable leaf = funcs[0]
        if leaf.name != "main.go_callback1_callee" {
            continue
        }
        found_callee = true
        if funcs.length() < 2 {
            fmt::printf("Profile: %s\n", p)
            let mutable frames = ([string])::with_length(funcs.length())
            for i in 0..<funcs.length() {
                frames[i] = funcs[i].name
            }
            fmt::printf("FAIL: main.go_callback1_callee sample missing caller in frames %v\n", frames)
            os::exit(1)
        }
        if funcs[1].name != "main.go_callback1" {
            fmt::printf("Profile: %s\n", p)
            let mutable frames_1 = ([string])::with_length(funcs.length())
            for i_1 in 0..<funcs.length() {
                frames_1[i_1] = funcs[i_1].name
            }
            fmt::printf("FAIL: main.go_callback1_callee sample caller got %s want main.go_callback1 in frames %v\n", funcs[1].name, frames_1)
            os::exit(1)
        }
    }
    if not found_callee {
        fmt::printf("Missing main.go_callback1_callee sample in profile %s\n", p)
        os::exit(1)
    }
    fmt::printf("OK\n")
}

// Return the frame functions in s, regardless of inlining.
function flatten_frames(mutable s: &profile::Sample) -> [&profile::Function] {
    let mutable ret = ([&profile::Function])::with_capacity(s.location.length())
    for loc in s.location {
        for line in loc.line {
            ret = ret.appending(line.function)
        }
    }
    return ret
}

//export go_callback1
function go_callback1() {
    go_callback1_callee()
}

function go_callback1_callee() {
    C::c_callback()
    loop {
    }
}

//export go_callback2
function go_callback2() {
}
