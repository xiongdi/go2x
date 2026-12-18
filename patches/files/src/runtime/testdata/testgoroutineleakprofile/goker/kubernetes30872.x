// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes30872", kubernetes30872)
}

export newtype PopProcessFunc_kubernetes30872 = () -> unit

export newtype ProcessFunc_kubernetes30872 = () -> unit

export function util_kubernetes30872(mutable f: () -> unit, mutable stop_ch: Channel<struct {}>) {
    jitter_until_kubernetes30872(f, stop_ch)
}

export function jitter_until_kubernetes30872(mutable f: () -> unit, mutable stop_ch: Channel<struct {}>) {
    loop {
        wait race {
            stop_ch.receive() => {
                return
            }
            _ => {
            }
        }
        function() {
            f()
        }()
    }
}

export interface Queue_kubernetes30872 {
    function has_synced()
    function pop(PopProcessFunc_kubernetes30872)
}

export struct Config_kubernetes30872 {
    export queue: Queue_kubernetes30872,
    export process: ProcessFunc_kubernetes30872,
}

export struct Controller_kubernetes30872 {
    config: Config_kubernetes30872,
}

export function (mutable c: &Controller_kubernetes30872).run(mutable stop_ch: Channel<struct {}>) {
    util_kubernetes30872(c.process_loop, stop_ch)
}

export function (mutable c: &Controller_kubernetes30872).has_synced() {
    c.config.queue.has_synced()
}

function (mutable c: &Controller_kubernetes30872).process_loop() {
    c.config.queue.pop((c.config.process as PopProcessFunc_kubernetes30872))
}

export interface ControllerInterface_kubernetes30872 {
    function run(Channel<struct {}>)
    function has_synced()
}

export interface ResourceEventHandler_kubernetes30872 {
    function on_add()
}

export struct ResourceEventHandlerFuncs_kubernetes30872 {
    export add_func: () -> unit,
}

export function (mutable r: ResourceEventHandlerFuncs_kubernetes30872).on_add() {
    if r.add_func != nil {
        r.add_func()
    }
}

struct Informer_kubernetes30872 {
    controller: ControllerInterface_kubernetes30872,
    stop_chan: Channel<struct {}>,
}

struct FederatedInformerImpl_kubernetes30872 {
    export sync::Mutex,
    cluster_informer: Informer_kubernetes30872,
}

export function (mutable f: &FederatedInformerImpl_kubernetes30872).clusters_synced() {
    f.lock()
    defer f.unlock()
    f.cluster_informer.controller.has_synced()
}

function (mutable f: &FederatedInformerImpl_kubernetes30872).add_cluster() {
    f.lock()
    defer f.unlock()
}

export function (mutable f: &FederatedInformerImpl_kubernetes30872).start() {
    f.lock()
    defer f.unlock()
    f.cluster_informer.stop_chan = Channel<struct {}>::new()
    concurrently { f.cluster_informer.controller.run(f.cluster_informer.stop_chan) }
    runtime::gosched()
}

export function (mutable f: &FederatedInformerImpl_kubernetes30872).stop() {
    f.lock()
    defer f.unlock()
    close(f.cluster_informer.stop_chan)
}

export struct DelayingDeliverer_kubernetes30872 {
}

export function (mutable d: &DelayingDeliverer_kubernetes30872).start_with_handler(mutable handler: () -> unit) {
    concurrently { function() {
            handler()
        }() }
}

export interface FederationView_kubernetes30872 {
    function clusters_synced()
}

export interface FederatedInformer_kubernetes30872 extends FederationView_kubernetes30872 {
    function start()
    function stop()
}

export struct NamespaceController_kubernetes30872 {
    namespace_deliverer: &DelayingDeliverer_kubernetes30872,
    namespace_federated_informer: FederatedInformer_kubernetes30872,
}

function (mutable nc: &NamespaceController_kubernetes30872).is_synced() {
    nc.namespace_federated_informer.clusters_synced()
}

function (mutable nc: &NamespaceController_kubernetes30872).reconcile_namespace() {
    nc.is_synced()
}

export function (mutable nc: &NamespaceController_kubernetes30872).run(mutable stop_chan: Channel<struct {}>) {
    nc.namespace_federated_informer.start()
    concurrently { function() {
            stop_chan.receive()
            nc.namespace_federated_informer.stop()
        }() }
    nc.namespace_deliverer.start_with_handler(function() {
        nc.reconcile_namespace()
    })
}

export struct DeltaFIFO_kubernetes30872 {
    lock: sync::RWMutex,
}

export function (mutable f: &DeltaFIFO_kubernetes30872).has_synced() {
    f.lock.lock()
    defer f.lock.unlock()
}

export function (mutable f: &DeltaFIFO_kubernetes30872).pop(mutable process: PopProcessFunc_kubernetes30872) {
    f.lock.lock()
    defer f.lock.unlock()
    process()
}

export function new_federated_informer_kubernetes30872() -> FederatedInformer_kubernetes30872 {
    let mutable federated_informer = &FederatedInformerImpl_kubernetes30872 {}
    federated_informer.cluster_informer.controller = new_informer_kubernetes30872(ResourceEventHandlerFuncs_kubernetes30872 { add_func: function() {
        federated_informer.add_cluster()
    } })
    return federated_informer
}

export function new_informer_kubernetes30872(mutable h: ResourceEventHandler_kubernetes30872) -> &Controller_kubernetes30872 {
    let mutable fifo = &DeltaFIFO_kubernetes30872 {}
    let mutable cfg = &Config_kubernetes30872 { queue: fifo, process: function() {
        h.on_add()
    } }
    return &Controller_kubernetes30872 { config: *cfg }
}

export function new_namespace_controller_kubernetes30872() -> &NamespaceController_kubernetes30872 {
    let mutable nc = &NamespaceController_kubernetes30872 {}
    nc.namespace_deliverer = &DelayingDeliverer_kubernetes30872 {}
    nc.namespace_federated_informer = new_federated_informer_kubernetes30872()
    return nc
}

export function kubernetes30872() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable namespace_controller = new_namespace_controller_kubernetes30872()
                    let mutable stop = Channel<struct {}>::new()
                    namespace_controller.run(stop)
                    close(stop)
                }() }
            i += 1
        }
    }
}
