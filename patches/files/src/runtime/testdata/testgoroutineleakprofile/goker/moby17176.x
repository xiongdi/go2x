// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/17176
 * Buggy version: d295dc66521e2734390473ec1f1da8a73ad3288a
 * fix commit-id: 2f16895ee94848e2d8ad72bc01968b4c88d84cb8
 * Flaky: 100/100
 */

module main

import errors
import os
import runtime.pprof
import sync
import time

function init() {
    register("Moby17176", moby17176)
}

export struct DeviceSet_moby17176 {
    export sync::Mutex,
    nr_deleted_devices: integer,
}

function (mutable devices: &DeviceSet_moby17176).cleanup_deleted_devices() -> Error {
    devices.lock()
    if devices.nr_deleted_devices == 0 {
        return nil
    }
    devices.unlock()
    return errors::new("Error")
}

function test_devmapper_lock_released_device_deletion_moby17176() {
    let mutable ds = &DeviceSet_moby17176 { nr_deleted_devices: 0 }
    ds.cleanup_deleted_devices()
    let mutable done_chan = Channel<boolean>::new()
    concurrently { function() {
            ds.lock()
            defer ds.unlock()
            done_chan.send(true)
        }() }
    wait race {
        time::after(time::MILLISECOND).receive() => {
        }
        done_chan.receive() => {
        }
    }
}

export function moby17176() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { test_devmapper_lock_released_device_deletion_moby17176() }
            i += 1
        }
    }
}
