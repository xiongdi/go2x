// Copyright 2021 The etcd Authors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

module resolver

import "go.etcd.io/etcd/client/v3/internal/endpoint"
import "google.golang.org/grpc/resolver"
import "google.golang.org/grpc/resolver/manual"
import "google.golang.org/grpc/serviceconfig"

export const SCHEMA = "etcd-endpoints"

// EtcdManualResolver is a Resolver (and resolver.Builder) that can be updated
// using SetEndpoints.
export struct EtcdManualResolver {
    export &manual::Resolver,
    endpoints: [string],
    service_config: &serviceconfig::ParseResult,
}

export function new(endpoints: [string]...) -> &EtcdManualResolver {
    let r = manual::new_builder_with_scheme(SCHEMA)
    return &EtcdManualResolver { Resolver: r, endpoints: endpoints, service_config: nil }
}

// Build returns itself for Resolver, because it's both a builder and a resolver.
export function (mutable r: &EtcdManualResolver).build(target: resolver::Target, cc: resolver::ClientConn, opts: resolver::BuildOptions) -> (resolver::Resolver, Error) {
    r.service_config = cc.parse_service_config("{\"loadBalancingPolicy\": \"round_robin\"}")
    if r.service_config.err != nil {
        return (nil, r.service_config.err)
    }
    let (res, err) = r.Resolver.build(target, cc, opts)
    if err != nil {
        return (nil, err)
    }
    r.update_state_local()
    return (res, nil)
}

export function (mutable r: &EtcdManualResolver).set_endpoints(endpoints: [string]) {
    r.endpoints = endpoints
    r.update_state_local()
}

function (r: EtcdManualResolver).update_state_local() {
    if r.cc != nil {
        let mutable addresses = ([resolver::Address])::with_length(r.endpoints.length())
        for (i, ep) in r.endpoints {
            let (addr, server_name) = endpoint::interpret(ep)
            addresses[i] = resolver::Address { addr: addr, server_name: server_name }
        }
        let state = resolver::State { addresses: addresses, service_config: r.service_config }
        r.Resolver.update_state(state)
    }
}
