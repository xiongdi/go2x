// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/4951
 * Buggy version: 81f148be566ab2b17810ad4be61a5d8beac8330f
 * fix commit-id: 2ffef1b7eb618162673c6ffabccb9ca57c7dfce3
 * Flaky: 100/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Moby4951", moby4951)
}

export struct DeviceSet_moby4951 {
    export sync::Mutex,
    infos: {string: &DevInfo_moby4951},
    nr_deleted_devices: integer,
}

export function (mutable devices: &DeviceSet_moby4951).delete_device(mutable hash: string) {
    devices.lock()
    defer devices.unlock()
    let mutable info = devices.lookup_device(hash)
    info.lock.lock()
    runtime::gosched()
    defer info.lock.unlock()
    devices.delete_device_1(info)
}

function (mutable devices: &DeviceSet_moby4951).lookup_device(mutable hash: string) -> &DevInfo_moby4951 {
    let (mutable existing, mutable ok) = devices.infos[hash]
    if not ok {
        return nil
    }
    return existing
}

function (mutable devices: &DeviceSet_moby4951).delete_device_1(mutable info: &DevInfo_moby4951) {
    devices.remove_device_and_wait(info.name())
}

function (mutable devices: &DeviceSet_moby4951).remove_device_and_wait(mutable devname: string) {
    devices.unlock()
    time::sleep(300 * time::NANOSECOND)
    devices.lock()
}

export struct DevInfo_moby4951 {
    lock: sync::Mutex,
    name_field: string,
}

export function (mutable info: &DevInfo_moby4951).name() -> string {
    return info.name_field
}

export function new_device_set_moby4951() -> &DeviceSet_moby4951 {
    let mutable devices = &DeviceSet_moby4951 { infos: ({string: &DevInfo_moby4951})::new() }
    let mutable info1 = &DevInfo_moby4951 { name_field: "info1" }
    let mutable info2 = &DevInfo_moby4951 { name_field: "info2" }
    devices.infos[info1.name_field] = info1
    devices.infos[info2.name_field] = info2
    return devices
}

export function moby4951() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            let mutable ds = new_device_set_moby4951()
            concurrently { ds.delete_device("info1") }
            concurrently { ds.delete_device("info1") }
        }() }
}
