/*
 *
 * Copyright 2023 gRPC authors.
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

module grpc

import sync

// SharedBufferPool is a pool of buffers that can be shared, resulting in
// decreased memory allocation. Currently, in gRPC-go, it is only utilized
// for parsing incoming messages.
//
// # Experimental
//
// Notice: This API is EXPERIMENTAL and may be changed or removed in a
// later release.
export interface SharedBufferPool {
    function get(length: integer) -> [byte]
    function put(&[byte])
}

// NewSharedBufferPool creates a simple SharedBufferPool with buckets
// of different sizes to optimize memory usage. This prevents the pool from
// wasting large amounts of memory, even when handling messages of varying sizes.
//
// # Experimental
//
// Notice: This API is EXPERIMENTAL and may be changed or removed in a
// later release.
export function new_shared_buffer_pool() -> SharedBufferPool {
    return &SimpleSharedBufferPool { pools: ([SimpleSharedBufferChildPool; POOL_ARRAY_SIZE]) { new_bytes_pool(LEVEL0_POOL_MAX_SIZE), new_bytes_pool(LEVEL1_POOL_MAX_SIZE), new_bytes_pool(LEVEL2_POOL_MAX_SIZE), new_bytes_pool(LEVEL3_POOL_MAX_SIZE), new_bytes_pool(LEVEL4_POOL_MAX_SIZE), new_bytes_pool(0) } }
}

// simpleSharedBufferPool is a simple implementation of SharedBufferPool.
struct SimpleSharedBufferPool {
    pools: [SimpleSharedBufferChildPool; POOL_ARRAY_SIZE],
}

export function (p: &SimpleSharedBufferPool).get(size: integer) -> [byte] {
    return p.pools[p.pool_idx(size)].get(size)
}

export function (p: &SimpleSharedBufferPool).put(bs: &[byte]) {
    p.pools[p.pool_idx((*bs).capacity())].put(bs)
}

function (p: &SimpleSharedBufferPool).pool_idx(size: integer) -> integer {
    when {
        (size <= LEVEL0_POOL_MAX_SIZE) => {
            return LEVEL0_POOL_IDX
        }
        (size <= LEVEL1_POOL_MAX_SIZE) => {
            return LEVEL1_POOL_IDX
        }
        (size <= LEVEL2_POOL_MAX_SIZE) => {
            return LEVEL2_POOL_IDX
        }
        (size <= LEVEL3_POOL_MAX_SIZE) => {
            return LEVEL3_POOL_IDX
        }
        (size <= LEVEL4_POOL_MAX_SIZE) => {
            return LEVEL4_POOL_IDX
        }
        _ => {
            return LEVEL_MAX_POOL_IDX
        }
    }
}

const LEVEL0_POOL_MAX_SIZE = 16
const LEVEL1_POOL_MAX_SIZE = LEVEL0_POOL_MAX_SIZE * 16
const LEVEL2_POOL_MAX_SIZE = LEVEL1_POOL_MAX_SIZE * 16
const LEVEL3_POOL_MAX_SIZE = LEVEL2_POOL_MAX_SIZE * 16
const LEVEL4_POOL_MAX_SIZE = LEVEL3_POOL_MAX_SIZE * 16

const LEVEL0_POOL_IDX = 0
const LEVEL1_POOL_IDX = 1
const LEVEL2_POOL_IDX = 2
const LEVEL3_POOL_IDX = 3
const LEVEL4_POOL_IDX = 4
const LEVEL_MAX_POOL_IDX = 5
const POOL_ARRAY_SIZE = 6

interface SimpleSharedBufferChildPool {
    function get(size: integer) -> [byte]
    function put(any)
}

struct BufferPool {
    export Pool: sync::Pool,
    default_size: integer,
}

export function (p: &BufferPool).get(size: integer) -> [byte] {
    let bs = assert_as<&[byte]>(p.Pool.get())
    if (*bs).capacity() < size {
        p.Pool.put(bs)
        return ([byte])::with_length(size)
    }
    return (*bs)[..<size]
}

export function (mutable p: &BufferPool).put(v: any) {
    p.Pool.put(v)
}

function new_bytes_pool(size: integer) -> SimpleSharedBufferChildPool {
    return &BufferPool { Pool: sync::Pool { new: function() -> any {
        let bs = ([byte])::with_length(size)
        return &bs
    } }, default_size: size }
}

// nopBufferPool is a buffer pool just makes new buffer without pooling.
struct NopBufferPool {
}

export function (self_recv: NopBufferPool).get(length: integer) -> [byte] {
    return ([byte])::with_length(length)
}

export function (self_recv: NopBufferPool).put(_: &[byte]) {
}
