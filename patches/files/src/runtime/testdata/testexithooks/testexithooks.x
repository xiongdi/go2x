// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import flag
import internal.runtime.exithook
import os
import time
import unsafe as _

let modeflag = flag::string_val("mode", "", "mode to run in")

function main() {
    flag::parse()
    when *modeflag is {
        "simple" => {
            test_simple()
        }
        "goodexit" => {
            test_good_exit()
        }
        "badexit" => {
            test_bad_exit()
        }
        "panics" => {
            test_panics()
        }
        "callsexit" => {
            test_hook_calls_exit()
        }
        "exit2" => {
            test_exit2()
        }
        _ => {
            panic("unknown mode")
        }
    }
}

function test_simple() {
    let mutable f1 = function() {
        println("foo")
    }
    let mutable f2 = function() {
        println("bar")
    }
    exithook::add(exithook::Hook { f: f1 })
    exithook::add(exithook::Hook { f: f2 })
}

function test_good_exit() {
    let mutable f1 = function() {
        println("apple")
    }
    let mutable f2 = function() {
        println("orange")
    }
    exithook::add(exithook::Hook { f: f1 })
    exithook::add(exithook::Hook { f: f2 })
    os::exit(0)
}

function test_bad_exit() {
    let mutable f1 = function() {
        println("blog")
    }
    let mutable f2 = function() {
        println("blix")
    }
    let mutable f3 = function() {
        println("blek")
    }
    let mutable f4 = function() {
        println("blub")
    }
    let mutable f5 = function() {
        println("blat")
    }
    exithook::add(exithook::Hook { f: f1 })
    exithook::add(exithook::Hook { f: f2, run_on_failure: true })
    exithook::add(exithook::Hook { f: f3 })
    exithook::add(exithook::Hook { f: f4, run_on_failure: true })
    exithook::add(exithook::Hook { f: f5 })
    os::exit(1)
}

function test_panics() {
    let mutable f1 = function() {
        println("ok")
    }
    let mutable f2 = function() {
        panic("BADBADBAD")
    }
    let mutable f3 = function() {
        println("good")
    }
    exithook::add(exithook::Hook { f: f1, run_on_failure: true })
    exithook::add(exithook::Hook { f: f2, run_on_failure: true })
    exithook::add(exithook::Hook { f: f3, run_on_failure: true })
    os::exit(0)
}

function test_hook_calls_exit() {
    let mutable f1 = function() {
        println("ok")
    }
    let mutable f2 = function() {
        os::exit(1)
    }
    let mutable f3 = function() {
        println("good")
    }
    exithook::add(exithook::Hook { f: f1, run_on_failure: true })
    exithook::add(exithook::Hook { f: f2, run_on_failure: true })
    exithook::add(exithook::Hook { f: f3, run_on_failure: true })
    os::exit(1)
}

function test_exit2() {
    let mutable f1 = function() {
        time::sleep(100 * time::MILLISECOND)
    }
    exithook::add(exithook::Hook { f: f1 })
    for _ in 0..<10 {
        concurrently { os::exit(0) }
    }
    os::exit(0)
}
