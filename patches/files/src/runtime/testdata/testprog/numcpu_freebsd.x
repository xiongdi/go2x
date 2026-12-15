// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import os
import os.exec
import regexp
import runtime
import strconv
import strings
import syscall

let cpu_set_re = regexp::must_compile("(\\d,?)+")

function init() {
    register("FreeBSDNumCPU", free_bsd_num_cpu)
    register("FreeBSDNumCPUHelper", free_bsd_num_cpu_helper)
}

export function free_bsd_num_cpu_helper() {
    fmt::printf("%d\n", runtime::num_cpu())
}

export function free_bsd_num_cpu() {
    let (_, mutable err) = exec::look_path("cpuset")
    if err != nil {
        fmt::println("OK")
        return
    }
    (_, err) = exec::look_path("sysctl")
    if err != nil {
        fmt::println("OK")
        return
    }
    let mutable cmd = exec::command("sysctl", "-n", "kern.smp.active")
    let (mutable output, _tmp) = cmd.combined_output()
    err = _tmp
    if err != nil {
        fmt::printf("fail to launch %#q, error: %s, output: %s\n", cmd, err, output)
        return
    }
    if not bytes::equal(output, ("1\n" as [byte])) {
        fmt::println("OK")
        return
    }
    let (mutable list, _tmp_1) = get_list()
    err = _tmp_1
    if err != nil {
        fmt::printf("%s\n", err)
        return
    }
    err = check_ncpu(list)
    if err != nil {
        fmt::printf("%s\n", err)
        return
    }
    if list.length() >= 2 {
        err = check_ncpu(list[..<list.length() - 1])
        if err != nil {
            fmt::printf("%s\n", err)
            return
        }
    }
    fmt::println("OK")
    return
}

function get_list() -> ([string], Error) {
    let mutable pid = syscall::getpid()
    let mutable cmd = exec::command("cpuset", "-g", "-p", strconv::itoa(pid))
    let (mutable output, mutable err) = cmd.combined_output()
    if err != nil {
        return (nil, fmt::errorf("fail to execute %#q: %s", cmd, err))
    }
    let (_tmp, _, mutable ok) = bytes::cut(output, ("\n" as [byte]))
    output = _tmp
    if not ok {
        return (nil, fmt::errorf("invalid output from %#q, '\\n' not found: %s", cmd, output))
    }
    let (_, mutable cpus, _tmp_1) = bytes::cut(output, (":" as [byte]))
    ok = _tmp_1
    if not ok {
        return (nil, fmt::errorf("invalid output from %#q, ':' not found: %s", cmd, output))
    }
    let mutable list: [string] = nil
    for val in bytes::split(cpus, ("," as [byte])) {
        let mutable index = (bytes::trim_space(val) as string)
        if index.length() == 0 {
            continue
        }
        list = list.appending(index)
    }
    if list.length() == 0 {
        return (nil, fmt::errorf("empty CPU list from %#q: %s", cmd, output))
    }
    return (list, nil)
}

function check_ncpu(mutable list: [string]) -> Error {
    let mutable list_string = strings::join(list, ",")
    if list_string.length() == 0 {
        return fmt::errorf("could not check against an empty CPU list")
    }
    let mutable c_list_string = cpu_set_re.find_string(list_string)
    if c_list_string.length() == 0 {
        return fmt::errorf("invalid cpuset output '%s'", list_string)
    }
    let mutable cmd = exec::command("cpuset", "-l", c_list_string, os::args[0], "FreeBSDNumCPUHelper")
    let (mutable output, mutable err) = cmd.combined_output()
    if err != nil {
        return fmt::errorf("fail to launch child %#q, error: %s, output: %s", cmd, err, output)
    }
    output = bytes::trim_space(output)
    let (mutable n, _tmp) = strconv::atoi((output as string))
    err = _tmp
    if err != nil {
        return fmt::errorf("fail to parse output from child %#q, error: %s, output: %s", cmd, err, output)
    }
    if n != list.length() {
        return fmt::errorf("runtime.NumCPU() expected to %d, got %d when run with CPU list %s", list.length(), n, c_list_string)
    }
    return nil
}
