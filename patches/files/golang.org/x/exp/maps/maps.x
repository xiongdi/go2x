// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package maps defines various functions useful with maps of any type.

module maps

import maps as maps_std

// Keys returns the keys of the map m.
// The keys will be in an indeterminate order.
//
// The simplest true equivalent using the standard library  is:
//
//	slices.AppendSeq(make([]K, 0, len(m)), maps.Keys(m))
export function keys<M: {K: V}, K: Comparable, V>(m: M) -> [K] {
    let mutable r = ([K])::with_capacity(m.length())
    for (k, _) in m {
        r = r.appending(k)
    }
    return r
}

// Values returns the values of the map m.
// The values will be in an indeterminate order.
//
// The simplest true equivalent using the standard library is:
//
//	slices.AppendSeq(make([]V, 0, len(m)), maps.Values(m))
export function values<M: {K: V}, K: Comparable, V>(m: M) -> [V] {
    let mutable r = ([V])::with_capacity(m.length())
    for (_, v) in m {
        r = r.appending(v)
    }
    return r
}

// Equal reports whether two maps contain the same key/value pairs.
// Values are compared using ==.
//
//x:fix inline
export function equal<M1: {K: V}, M2: {K: V}, K: Comparable, V: Comparable>(m1_1: M1, m2_1: M2) -> boolean {
    return maps_std::equal(m1_1, m2_1)
}

// EqualFunc is like Equal, but compares values using eq.
// Keys are still compared with ==.
//
//x:fix inline
export function equal_func<M1: {K: V1}, M2: {K: V2}, K: Comparable, V1, V2>(m1_1: M1, m2_1: M2, eq: (V1, V2) -> boolean) -> boolean {
    return maps_std::equal_func(m1_1, m2_1, eq)
}

// Clear removes all entries from m, leaving it empty.
//
//x:fix inline
export function clear<M: {K: V}, K: Comparable, V>(mutable m: M) {
    for (k, _) in m {
        m.remove(k)
    }
}

// Clone returns a copy of m.  This is a shallow clone:
// the new keys and values are set using ordinary assignment.
//
//x:fix inline
export function clone<M: {K: V}, K: Comparable, V>(m: M) -> M {
    return maps_std::clone(m)
}

// Copy copies all key/value pairs in src adding them to dst.
// When a key in src is already present in dst,
// the value in dst will be overwritten by the value associated
// with the key in src.
//
//x:fix inline
export function copy<M1: {K: V}, M2: {K: V}, K: Comparable, V>(dst: M1, src: M2) {
    maps_std::copy(dst, src)
}

// DeleteFunc deletes any key/value pairs from m for which del returns true.
//
//x:fix inline
export function delete_func<M: {K: V}, K: Comparable, V>(m: M, del: (K, V) -> boolean) {
    maps_std::delete_func(m, del)
}
