/*
 *
 * Copyright 2024 gRPC authors.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 */

// Package endpointsharding implements a load balancing policy that manages
// homogeneous child policies each owning a single endpoint.
//
// # Experimental
//
// Notice: This package is EXPERIMENTAL and may be changed or removed in a
// later release.

module endpointsharding

import errors
import math.rand.v2 as rand
import sync
import sync.atomic
import "google.golang.org/grpc/balancer"
import "google.golang.org/grpc/balancer/base"
import "google.golang.org/grpc/connectivity"
import "google.golang.org/grpc/resolver"

let rand_int_n = rand::int_n

// ChildState is the balancer state of a child along with the endpoint which
// identifies the child balancer.
export struct ChildState {
    export endpoint: resolver::Endpoint `json:"Endpoint" xml:"Endpoint,xdefault"`,
    export state: balancer::State `json:"State" xml:"State,xdefault"`,
    export balancer: ExitIdler `json:"Balancer" xml:"Balancer,xdefault"`,
}

// ExitIdler provides access to only the ExitIdle method of the child balancer.
export interface ExitIdler {
    function exit_idle()
}

// Options are the options to configure the behaviour of the
// endpointsharding balancer.
export struct Options {
    export disable_auto_reconnect: boolean `json:"DisableAutoReconnect" xml:"DisableAutoReconnect,xdefault"`,
}

// ChildBuilderFunc creates a new balancer with the ClientConn. It has the same
// type as the balancer.Builder.Build method.
export type ChildBuilderFunc = (cc: balancer::ClientConn, opts: balancer::BuildOptions) -> balancer::Balancer

// NewBalancer returns a load balancing policy that manages homogeneous child
// policies each owning a single endpoint. The endpointsharding balancer
// forwards the LoadBalancingConfig in ClientConn state updates to its children.
export function new_balancer(cc: balancer::ClientConn, opts: balancer::BuildOptions, child_builder: ChildBuilderFunc, es_opts: Options) -> balancer::Balancer {
    let es = &EndpointSharding { cc: cc, b_opts: opts, es_opts: es_opts, child_builder: child_builder }
    es.children.store(resolver::new_endpoint_map<&BalancerWrapper>())
    return es
}

// endpointSharding is a balancer that wraps child balancers. It creates a child
// balancer with child config for every unique Endpoint received. It updates the
// child states on any update from parent or child.
struct EndpointSharding {
    cc: balancer::ClientConn,
    b_opts: balancer::BuildOptions,
    es_opts: Options,
    child_builder: ChildBuilderFunc,
    child_mu: sync::Mutex,
    children: atomic::Pointer<resolver::EndpointMap<&BalancerWrapper>>,
    inhibit_child_updates: atomic::Bool,
    mu: sync::Mutex,
}

// rotateEndpoints returns a slice of all the input endpoints rotated a random
// amount.
function rotate_endpoints(es: [resolver::Endpoint]) -> [resolver::Endpoint] {
    let les = es.length()
    if les == 0 {
        return es
    }
    let r = rand_int_n(les)
    let ret = ([resolver::Endpoint])::with_length(les)
    ret.copy_from(es[r..])
    ret[les - r..].copy_from(es[..<r])
    return ret
}

// UpdateClientConnState creates a child for new endpoints and deletes children
// for endpoints that are no longer present. It also updates all the children,
// and sends a single synchronous update of the childrens' aggregated state at
// the end of the UpdateClientConnState operation. If any endpoint has no
// addresses it will ignore that endpoint. Otherwise, returns first error found
// from a child, but fully processes the new update.
export function (es: &EndpointSharding).update_client_conn_state(state: balancer::ClientConnState) -> Error {
    es.child_mu.lock()
    defer es.child_mu.unlock()
    es.inhibit_child_updates.store(true)
    defer function() {
        es.inhibit_child_updates.store(false)
        es.update_state_1()
    }()
    let mutable ret: Error = nil
    let children = es.children.load()
    let new_children = resolver::new_endpoint_map<&BalancerWrapper>()
    for endpoint in rotate_endpoints(state.resolver_state.endpoints) {
        {
            let (_, ok) = new_children.get(endpoint)
            if ok {
                continue
            }
        }
        let (mutable child_balancer, ok_1) = children.get(endpoint)
        if ok_1 {
            es.mu.lock()
            child_balancer.child_state.endpoint = endpoint
            es.mu.unlock()
        } else {
            child_balancer = &BalancerWrapper { child_state: ChildState { endpoint: endpoint }, ClientConn: es.cc, es: es }
            child_balancer.child_state.balancer = child_balancer
            child_balancer.child = es.child_builder(child_balancer, es.b_opts)
        }
        new_children.set(endpoint, child_balancer)
        {
            let err = child_balancer.update_client_conn_state_locked(balancer::ClientConnState { balancer_config: state.balancer_config, resolver_state: resolver::State { endpoints: ([resolver::Endpoint]) { endpoint }, attributes: state.resolver_state.attributes } })
            if (err != nil) and (ret == nil) {
                ret = err
            }
        }
    }
    for (e, child) in children.all() {
        {
            let (_, ok_2) = new_children.get(e)
            if not ok_2 {
                child.close_locked()
            }
        }
    }
    es.children.store(new_children)
    if new_children.len() == 0 {
        return balancer::err_bad_resolver_state
    }
    return ret
}

// ResolverError forwards the resolver error to all of the endpointSharding's
// children and sends a single synchronous update of the childStates at the end
// of the ResolverError operation.
export function (es: &EndpointSharding).resolver_error(err: Error) {
    es.child_mu.lock()
    defer es.child_mu.unlock()
    es.inhibit_child_updates.store(true)
    defer function() {
        es.inhibit_child_updates.store(false)
        es.update_state_1()
    }()
    let children = es.children.load()
    for child in children.values() {
        child.resolver_error_locked(err)
    }
}

export function (es: &EndpointSharding).update_sub_conn_state(_: balancer::SubConn, _: balancer::SubConnState) {
}

export function (es: &EndpointSharding).close() {
    es.child_mu.lock()
    defer es.child_mu.unlock()
    let children = es.children.load()
    for child in children.values() {
        child.close_locked()
    }
}

export function (es: &EndpointSharding).exit_idle() {
    es.child_mu.lock()
    defer es.child_mu.unlock()
    for bw in es.children.load().values() {
        if not bw.is_closed {
            bw.child.exit_idle()
        }
    }
}

// updateState updates this component's state. It sends the aggregated state,
// and a picker with round robin behavior with all the child states present if
// needed.
function (es: &EndpointSharding).update_state_1() {
    if es.inhibit_child_updates.load() {
        return
    }
    let mutable ready_pickers: [balancer::Picker] = nil
    let mutable connecting_pickers: [balancer::Picker] = nil
    let mutable idle_pickers: [balancer::Picker] = nil
    let mutable transient_failure_pickers: [balancer::Picker] = nil
    es.mu.lock()
    defer es.mu.unlock()
    let children = es.children.load()
    let mutable child_states = ([ChildState])::with_capacity(children.len())
    for child in children.values() {
        let child_state = child.child_state
        child_states = child_states.appending(child_state)
        let child_picker = child_state.state.picker
        when child_state.state.connectivity_state is {
            connectivity::READY => {
                ready_pickers = ready_pickers.appending(child_picker)
            }
            connectivity::CONNECTING => {
                connecting_pickers = connecting_pickers.appending(child_picker)
            }
            connectivity::IDLE => {
                idle_pickers = idle_pickers.appending(child_picker)
            }
            connectivity::TRANSIENT_FAILURE => {
                transient_failure_pickers = transient_failure_pickers.appending(child_picker)
            }
        }
    }
    let mutable agg_state: connectivity::State = 0
    let mutable pickers: [balancer::Picker] = nil
    if ready_pickers.length() >= 1 {
        agg_state = connectivity::READY
        pickers = ready_pickers
    } else if connecting_pickers.length() >= 1 {
        agg_state = connectivity::CONNECTING
        pickers = connecting_pickers
    } else if idle_pickers.length() >= 1 {
        agg_state = connectivity::IDLE
        pickers = idle_pickers
    } else if transient_failure_pickers.length() >= 1 {
        agg_state = connectivity::TRANSIENT_FAILURE
        pickers = transient_failure_pickers
    } else {
        agg_state = connectivity::TRANSIENT_FAILURE
        pickers = ([balancer::Picker]) { base::new_err_picker(errors::new("no children to pick from")) }
    }
    let p = &PickerWithChildStates { pickers: pickers, child_states: child_states, next: (rand_int_n(pickers.length()) as uint32) }
    es.cc.update_state(balancer::State { connectivity_state: agg_state, picker: p })
}

// pickerWithChildStates delegates to the pickers it holds in a round robin
// fashion. It also contains the childStates of all the endpointSharding's
// children.
struct PickerWithChildStates {
    pickers: [balancer::Picker],
    child_states: [ChildState],
    next: uint32,
}

export function (p: &PickerWithChildStates).pick(info: balancer::PickInfo) -> (balancer::PickResult, Error) {
    let next_index = atomic::add_uint32(&p.next, 1)
    let picker = p.pickers[next_index % (p.pickers.length() as uint32)]
    return picker.pick(info)
}

// ChildStatesFromPicker returns the state of all the children managed by the
// endpoint sharding balancer that created this picker.
export function child_states_from_picker(picker: balancer::Picker) -> [ChildState] {
    let (p, ok) = try_as<&PickerWithChildStates>(picker)
    if not ok {
        return nil
    }
    return p.child_states
}

// balancerWrapper is a wrapper of a balancer. It ID's a child balancer by
// endpoint, and persists recent child balancer state.
struct BalancerWrapper {
    child: balancer::Balancer,
    export balancer::ClientConn,
    es: &EndpointSharding,
    child_state: ChildState,
    is_closed: boolean,
}

export function (mutable bw: &BalancerWrapper).update_state(state: balancer::State) {
    bw.es.mu.lock()
    bw.child_state.state = state
    bw.es.mu.unlock()
    if (state.connectivity_state == connectivity::IDLE) and not bw.es.es_opts.disable_auto_reconnect {
        bw.exit_idle()
    }
    bw.es.update_state_1()
}

// ExitIdle pings an IDLE child balancer to exit idle in a new goroutine to
// avoid deadlocks due to synchronous balancer state updates.
export function (bw: &BalancerWrapper).exit_idle() {
    concurrently { function() {
        bw.es.child_mu.lock()
        if not bw.is_closed {
            bw.child.exit_idle()
        }
        bw.es.child_mu.unlock()
    }() }
}

// updateClientConnStateLocked delivers the ClientConnState to the child
// balancer. Callers must hold the child mutex of the parent endpointsharding
// balancer.
function (bw: &BalancerWrapper).update_client_conn_state_locked(ccs: balancer::ClientConnState) -> Error {
    return bw.child.update_client_conn_state(ccs)
}

// closeLocked closes the child balancer. Callers must hold the child mutext of
// the parent endpointsharding balancer.
function (mutable bw: &BalancerWrapper).close_locked() {
    bw.child.close()
    bw.is_closed = true
}

function (bw: &BalancerWrapper).resolver_error_locked(err: Error) {
    bw.child.resolver_error(err)
}
