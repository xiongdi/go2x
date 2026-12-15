// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os
import runtime
import sync
import time

let mutable main_tid: integer

function init() {
    register_init("LockOSThreadMain", function() {
        main_tid = gettid()
    })
    register("LockOSThreadMain", lock_os_thread_main)
    register_init("LockOSThreadAlt", function() {
        runtime::lock_os_thread()
    })
    register("LockOSThreadAlt", lock_os_thread_alt)
    register_init("LockOSThreadAvoidsStatePropagation", function() {
        runtime::lock_os_thread()
    })
    register("LockOSThreadAvoidsStatePropagation", lock_os_thread_avoids_state_propagation)
    register("LockOSThreadTemplateThreadRace", lock_os_thread_template_thread_race)
}

export function lock_os_thread_main() {
    if runtime::gomaxprocs(-1) != 1 {
        println("requires GOMAXPROCS=1")
        os::exit(1)
    }
    let mutable ready = Channel<boolean>::new(1)
    concurrently { function() {
            runtime::lock_os_thread()
            if (main_tid != 0) and (gettid() != main_tid) {
                println("failed to start goroutine on main thread")
                os::exit(1)
            }
            ready.send(true)
        }() }
    ready.receive()
    time::sleep(1 * time::MILLISECOND)
    if (main_tid != 0) and (gettid() == main_tid) {
        println("goroutine migrated to locked thread")
        os::exit(1)
    }
    println("OK")
}

export function lock_os_thread_alt() {
    let mutable sub_tid: integer = 0
    let mutable ready = Channel<boolean>::new(1)
    concurrently { function() {
            runtime::lock_os_thread()
            sub_tid = gettid()
            ready.send(true)
        }() }
    ready.receive()
    runtime::unlock_os_thread()
    {
        let mutable i = 0
        while i < 100 {
            time::sleep(1 * time::MILLISECOND)
            if (sub_tid != 0) and (gettid() == sub_tid) {
                println("locked thread reused")
                os::exit(1)
            }
            let (mutable exists, mutable supported, mutable err) = tid_exists(sub_tid)
            if err != nil {
                println("error:", err.error())
                return
            }
            if not supported or not exists {
                jump 'ok
            }
            i += 1
        }
    }
    println("sub thread", sub_tid, "still running")
    return
    label 'ok:
    println("OK")
}

export function lock_os_thread_avoids_state_propagation() {
    if runtime::gomaxprocs(-1) != 1 {
        println("requires GOMAXPROCS=1")
        os::exit(1)
    }
    {
        let mutable err = chdir("/")
        if err != nil {
            println("failed to chdir:", err.error())
            os::exit(1)
        }
    }
    let (mutable cwd, mutable err_1) = getcwd()
    if err_1 != nil {
        println("failed to get cwd:", err_1.error())
        os::exit(1)
    }
    if (cwd != "") and (cwd != "/") {
        println("unexpected cwd", cwd, " wanted /")
        os::exit(1)
    }
    let mutable ready = Channel<boolean>::new(1)
    concurrently { function() {
            runtime::lock_os_thread()
            {
                let mutable err_2 = unshare_fs()
                if err_2 != nil {
                    if err_2 == err_not_permitted {
                        println("unshare not permitted")
                        os::exit(0)
                    }
                    println("failed to unshare fs:", err_2.error())
                    os::exit(1)
                }
            }
            {
                let mutable err_3 = chdir(os::temp_dir())
                if err_3 != nil {
                    println("failed to chdir:", err_3.error())
                    os::exit(1)
                }
            }
            ready.send(true)
        }() }
    ready.receive()
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            runtime::lock_os_thread()
            let (mutable wd, mutable err_4) = getcwd()
            if err_4 != nil {
                println("failed to get cwd:", err_4.error())
                os::exit(1)
            }
            if wd != cwd {
                println("bad state from old thread propagated after it should have died")
                os::exit(1)
            }
            done.receive()
            runtime::unlock_os_thread()
        }() }
    done.send(true)
    runtime::unlock_os_thread()
    println("OK")
}

export function lock_os_thread_template_thread_race() {
    runtime::gomaxprocs(4)
    concurrently { function() {
            let mutable m: runtime::MemStats = runtime::MemStats {}
            loop {
                runtime::read_mem_stats(&m)
            }
        }() }
    let mutable start = time::now().add(10 * time::MILLISECOND)
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(2)
    {
        let mutable i = 0
        while i < 2 {
            concurrently { function() {
                    while time::now().before(start) {
                    }
                    concurrently { function() {
                        }() }
                    runtime::lock_os_thread()
                    runtime::gosched()
                    wg.done()
                }() }
            i += 1
        }
    }
    wg.wait()
    println("OK")
}
