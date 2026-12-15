// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import runtime
import runtime.debug
import time

function init() {
    register_init("InitDeadlock", init_deadlock)
    register_init("NoHelperGoroutines", no_helper_goroutines)
    register("SimpleDeadlock", simple_deadlock)
    register("LockedDeadlock", locked_deadlock)
    register("LockedDeadlock2", locked_deadlock2)
    register("GoexitDeadlock", goexit_deadlock)
    register("StackOverflow", stack_overflow)
    register("ThreadExhaustion", thread_exhaustion)
    register("RecursivePanic", recursive_panic)
    register("RecursivePanic2", recursive_panic2)
    register("RecursivePanic3", recursive_panic3)
    register("RecursivePanic4", recursive_panic4)
    register("RecursivePanic5", recursive_panic5)
    register("GoexitExit", goexit_exit)
    register("GoNil", go_nil)
    register("MainGoroutineID", main_goroutine_id)
    register("Breakpoint", breakpoint)
    register("GoexitInPanic", goexit_in_panic)
    register("PanicAfterGoexit", panic_after_goexit)
    register("RecoveredPanicAfterGoexit", recovered_panic_after_goexit)
    register("RecoverBeforePanicAfterGoexit", recover_before_panic_after_goexit)
    register("RecoverBeforePanicAfterGoexit2", recover_before_panic_after_goexit2)
    register("PanicTraceback", panic_traceback)
    register("GoschedInPanic", gosched_in_panic)
    register("SyscallInPanic", syscall_in_panic)
    register("PanicLoop", panic_loop)
}

export function simple_deadlock() {
    wait race {
    }
    panic("not reached")
}

export function init_deadlock() {
    wait race {
    }
    panic("not reached")
}

export function locked_deadlock() {
    runtime::lock_os_thread()
    wait race {
    }
}

export function locked_deadlock2() {
    concurrently { function() {
            runtime::lock_os_thread()
            wait race {
            }
        }() }
    time::sleep(time::MILLISECOND)
    wait race {
    }
}

export function goexit_deadlock() {
    let mutable f = function() {
        {
            let mutable i = 0
            while i < 10 {
                i += 1
            }
        }
    }
    concurrently { f() }
    concurrently { f() }
    runtime::goexit()
}

export function stack_overflow() {
    let mutable f: () -> byte = nil
    f = function() -> byte {
        let mutable buf: [byte; 64 << 10] = ([byte; 64 << 10])::zero()
        return buf[0] + f()
    }
    debug::set_max_stack(1474560)
    f()
}

export function thread_exhaustion() {
    debug::set_max_threads(10)
    let mutable c = Channel<integer>::new()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    runtime::lock_os_thread()
                    c.send(0)
                    wait race {
                    }
                }() }
            c.receive()
            i += 1
        }
    }
}

export function recursive_panic() {
    function() {
        defer function() {
            fmt::println(recover())
        }()
        let mutable x: [byte; 8192] = ([byte; 8192])::zero()
        function(mutable x_1: [byte; 8192]) {
            defer function() {
                {
                    let mutable err = recover()
                    if err != nil {
                        panic("wrap: " + assert_as<string>(err))
                    }
                }
            }()
            panic("bad")
        }(x)
    }()
    panic("again")
}

// Same as RecursivePanic, but do the first recover and the second panic in
// separate defers, and make sure they are executed in the correct order.
export function recursive_panic2() {
    function() {
        defer function() {
            fmt::println(recover())
        }()
        let mutable x: [byte; 8192] = ([byte; 8192])::zero()
        function(mutable x_1: [byte; 8192]) {
            defer function() {
                panic("second panic")
            }()
            defer function() {
                fmt::println(recover())
            }()
            panic("first panic")
        }(x)
    }()
    panic("third panic")
}

// Make sure that the first panic finished as a panic, even though the second
// panic was recovered
export function recursive_panic3() {
    defer function() {
        defer function() {
            recover()
        }()
        panic("second panic")
    }()
    panic("first panic")
}

// Test case where a single defer recovers one panic but starts another panic. If
// the second panic is never recovered, then the recovered first panic will still
// appear on the panic stack (labeled '[recovered]') and the runtime stack.
export function recursive_panic4() {
    defer function() {
        recover()
        panic("second panic")
    }()
    panic("first panic")
}

// Test case where we have an open-coded defer higher up the stack (in two), and
// in the current function (three) we recover in a defer while we still have
// another defer to be processed.
export function recursive_panic5() {
    one()
    panic("third panic")
}

//x:noinline
function one() {
    two()
}

//x:noinline
function two() {
    defer function() {
    }()
    three()
}

//x:noinline
function three() {
    defer function() {
    }()
    defer function() {
        fmt::println(recover())
    }()
    defer function() {
        fmt::println(recover())
        panic("second panic")
    }()
    panic("first panic")
}

export function goexit_exit() {
    println("t1")
    concurrently { function() {
            time::sleep(time::MILLISECOND)
        }() }
    let mutable i = 0
    println("t2")
    runtime::set_finalizer(&i, function(mutable p: &integer) {
    })
    println("t3")
    runtime::gc()
    println("t4")
    runtime::goexit()
}

export function go_nil() {
    defer function() {
        recover()
    }()
    let mutable f: () -> unit = nil
    concurrently { f() }
    wait race {
    }
}

export function main_goroutine_id() {
    panic("test")
}

export function no_helper_goroutines() {
    let mutable i = 0
    runtime::set_finalizer(&i, function(mutable p: &integer) {
    })
    time::after_func(time::HOUR, function() {
    })
    panic("oops")
}

export function breakpoint() {
    runtime::breakpoint()
}

export function goexit_in_panic() {
    concurrently { function() {
            defer function() {
                runtime::goexit()
            }()
            panic("hello")
        }() }
    runtime::goexit()
}

struct ErrorThatGosched {
}

export function (mutable self_recv: ErrorThatGosched).error() -> string {
    runtime::gosched()
    return "errorThatGosched"
}

export function gosched_in_panic() {
    panic(ErrorThatGosched {})
}

struct ErrorThatPrint {
}

export function (mutable self_recv: ErrorThatPrint).error() -> string {
    fmt::println("1")
    fmt::println("2")
    return "3"
}

export function syscall_in_panic() {
    panic(ErrorThatPrint {})
}

export function panic_after_goexit() {
    defer function() {
        panic("hello")
    }()
    runtime::goexit()
}

export function recovered_panic_after_goexit() {
    defer function() {
        defer function() {
            let mutable r = recover()
            if r == nil {
                panic("bad recover")
            }
        }()
        panic("hello")
    }()
    runtime::goexit()
}

export function recover_before_panic_after_goexit() {
    defer function() {
        let mutable r = recover()
        if r == nil {
            panic("bad recover")
        }
    }()
    defer function() {
        panic("hello")
    }()
    runtime::goexit()
}

export function recover_before_panic_after_goexit2() {
    {
        let mutable i = 0
        while i < 2 {
            defer function() {
            }()
            i += 1
        }
    }
    defer function() {
        let mutable r = recover()
        if r == nil {
            panic("bad recover")
        }
    }()
    defer function() {
        panic("hello")
    }()
    runtime::goexit()
}

export function panic_traceback() {
    pt1()
}

function pt1() {
    defer function() {
        panic("panic pt1")
    }()
    pt2()
}

function pt2() {
    defer function() {
        panic("panic pt2")
    }()
    panic("hello")
}

struct PanicError {
}

export function (mutable self_recv: &PanicError).error() -> string {
    panic("double error")
}

export function panic_loop() {
    panic(&PanicError {})
}
