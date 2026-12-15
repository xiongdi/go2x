// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import os
import runtime
import sync.atomic
import time
import unsafe
import "C" as c

let mutable main_thread: C::Pthread_t

function init() {
    register_init("LockOSThreadMain", function() {
        main_thread = C::pthread_self()
    })
    register("LockOSThreadMain", lock_os_thread_main)
    register_init("LockOSThreadAlt", function() {
        runtime::lock_os_thread()
    })
    register("LockOSThreadAlt", lock_os_thread_alt)
}

export function lock_os_thread_main() {
    if runtime::gomaxprocs(-1) != 1 {
        println("requires GOMAXPROCS=1")
        os::exit(1)
    }
    let mutable ready_1 = Channel<boolean>::new(1)
    concurrently { function() {
            runtime::lock_os_thread()
            let mutable self = C::pthread_self()
            if C::pthread_equal(main_thread, self) == 0 {
                println("failed to start goroutine on main thread")
                os::exit(1)
            }
            ready_1.send(true)
        }() }
    ready_1.receive()
    time::sleep(1 * time::MILLISECOND)
    let mutable self_1 = C::pthread_self()
    if C::pthread_equal(main_thread, self_1) != 0 {
        println("goroutine migrated to locked thread")
        os::exit(1)
    }
    println("OK")
}

export function lock_os_thread_alt() {
    let mutable sub_thread: C::Pthread_t = nil
    let mutable ready_1 = Channel<boolean>::new(1)
    C::thread_exited = 0
    concurrently { function() {
            runtime::lock_os_thread()
            sub_thread = C::pthread_self()
            let mutable key: C::Pthread_key_t = nil
            C::pthread_key_create(&key, ((C::set_exited as unsafe::Pointer) as (&[byte; 0])))
            C::pthread_setspecific(key, (new(integer) as unsafe::Pointer))
            ready_1.send(true)
        }() }
    ready_1.receive()
    loop {
        time::sleep(1 * time::MILLISECOND)
        let mutable self = C::pthread_self()
        if C::pthread_equal(sub_thread, self) != 0 {
            println("locked thread reused")
            os::exit(1)
        }
        if atomic::load_uint32(((&C::thread_exited) as (&uint32))) != 0 {
            println("OK")
            return
        }
    }
}
