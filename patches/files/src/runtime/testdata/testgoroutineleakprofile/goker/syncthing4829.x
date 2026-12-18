// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Syncthing4829", syncthing4829)
}

export newtype Address_syncthing4829 = integer

export struct Mapping_syncthing4829 {
    mut: sync::RWMutex,
    ext_addresses: {string: Address_syncthing4829},
}

function (mutable m: &Mapping_syncthing4829).clear_addresses() {
    m.mut.lock()
    let mutable removed: [Address_syncthing4829] = nil
    for (id, addr) in m.ext_addresses {
        removed = removed.appending(addr)
        m.ext_addresses.remove(id)
    }
    if removed.length() > 0 {
        m.notify(nil, removed)
    }
    m.mut.unlock()
}

function (mutable m: &Mapping_syncthing4829).notify(mutable added: [Address_syncthing4829], mutable remove: [Address_syncthing4829]) {
    m.mut.r_lock()
    m.mut.r_unlock()
}

export struct Service_syncthing4829 {
    mut: sync::RWMutex,
    mappings: [&Mapping_syncthing4829],
}

export function (mutable s: &Service_syncthing4829).new_mapping() -> &Mapping_syncthing4829 {
    let mutable mapping = &Mapping_syncthing4829 { ext_addresses: ({string: Address_syncthing4829})::new() }
    s.mut.lock()
    s.mappings = s.mappings.appending(mapping)
    s.mut.unlock()
    return mapping
}

export function (mutable s: &Service_syncthing4829).remove_mapping(mutable mapping: &Mapping_syncthing4829) {
    s.mut.lock()
    defer s.mut.unlock()
    for existing in s.mappings {
        if existing == mapping {
            mapping.clear_addresses()
        }
    }
}

export function syncthing4829() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        {
            let mutable i = 0
            while i < YIELD_COUNT {
                runtime::gosched()
                i += 1
            }
        }
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            let mutable nat_svc = &Service_syncthing4829 {}
            let mutable m = nat_svc.new_mapping()
            m.ext_addresses["test"] = 0
            nat_svc.remove_mapping(m)
        }() }
}
