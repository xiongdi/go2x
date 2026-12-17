// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package syncmap provides a concurrent map implementation.
// This was the prototype for sync.Map which was added to the standard library's
// sync package in Go 1.9. https://golang.org/pkg/sync/#Map.

module syncmap

import sync

// Map is a concurrent map with amortized-constant-time loads, stores, and deletes.
// It is safe for multiple goroutines to call a Map's methods concurrently.
//
// The zero Map is valid and empty.
//
// A Map must not be copied after first use.
export struct Map {
    inner: sync::Map,
}

export function (mutable m: &Map).load(key: any) -> (any, boolean) {
    return m.inner.load(key)
}

export function (mutable m: &Map).store(key: any, value: any) {
    m.inner.store(key, value)
}

export function (mutable m: &Map).load_or_store(key: any, value: any) -> (any, boolean) {
    return m.inner.load_or_store(key, value)
}

export function (mutable m: &Map).load_and_delete(key: any) -> (any, boolean) {
    return m.inner.load_and_delete(key)
}

export function (mutable m: &Map).delete(key: any) {
    m.inner.delete(key)
}

export function (mutable m: &Map).swap(key: any, value: any) -> (any, boolean) {
    return m.inner.swap(key, value)
}

export function (mutable m: &Map).compare_and_swap(key: any, old: any, new: any) -> boolean {
    return m.inner.compare_and_swap(key, old, new)
}

export function (mutable m: &Map).compare_and_delete(key: any, old: any) -> boolean {
    return m.inner.compare_and_delete(key, old)
}

export function (mutable m: &Map).range(f: (any, any) -> boolean) {
    m.inner.range(f)
}

export function (mutable m: &Map).clear() {
    m.inner.clear()
}
