// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module collection_test

import iter
import testing
import "golang.org/x/exp/collection/hashed"
import "golang.org/x/exp/collection/set"
import "golang.org/x/exp/collection/sorted"

// _AbstractCollection models a collection C of elements E,
// such as *hash.Map, *hash.Set, *ordered.Map, or set.Set.
interface AbstractCollection<E, C: AbstractCollection<E, C>> {
    function clear()
    function clone() -> C
    function contains(E) -> boolean
    function len() -> integer
    function string() -> string
}

// _AbstractMap models a mapping M from keys K to values V,
// such as *hash.Map or *ordered.Map.
interface AbstractMap<K, V, M: AbstractMap<K, V, M>> extends AbstractCollection<K, M> {
    function all() -> iter::Seq2<K, V>
    function delete(K) -> (V, boolean)
    function delete_func((K, V) -> boolean) -> boolean
    function get(K) -> V
    function keys() -> iter::Seq<K>
    function lookup(K) -> (V, boolean)
    function set(K, V) -> (V, boolean)
    function values() -> iter::Seq<V>
}

// _AbstractSet models a set S of elements E,
// such as *hash.Set, or set.Set.
interface AbstractSet<E, S: AbstractSet<E, S>> extends AbstractCollection<E, S> {
    function all() -> iter::Seq<E>
    function delete(E) -> boolean
    function delete_func((E) -> boolean) -> boolean
    function difference(S) -> S
    function difference_with(S)
    function equal(S) -> boolean
    function insert(E) -> boolean
    function intersection(S) -> S
    function intersection_with(S)
    function intersects(S) -> boolean
    function symmetric_difference(S) -> S
    function symmetric_difference_with(S)
    function union(S) -> S
    function union_with(S)
}

let _: AbstractSet<integer, set::Set<integer>> = make(set::Set<integer>)

let _: AbstractSet<integer, &hashed::Set<integer>> = &hashed::Set<integer> {}

let _: AbstractSet<integer, &sorted::Set<integer>> = &sorted::Set<integer> {}

let _: AbstractMap<string, integer, &hashed::Map<string, integer>> = &hashed::Map<string, integer> {}

let _: AbstractMap<string, integer, &sorted::Map<string, integer>> = &sorted::Map<string, integer> {}

export function test(_: &testing::T) {
}

// ContainsAny reports whether set x contains any element of sequence y.
export function contains_any<E, S: AbstractSet<E, S>>(x: S, y: iter::Seq<E>) -> boolean {
    for elem in y {
        if x.contains(elem) {
            return true
        }
    }
    return false
}

// ContainsAll reports whether set x contains all elements of sequence y.
export function contains_all<E, S: AbstractSet<E, S>>(x: S, y: iter::Seq<E>) -> boolean {
    for elem in y {
        if not x.contains(elem) {
            return false
        }
    }
    return true
}

// Take removes and returns an arbitrary element from a set.
// It returns zero if the set was empty.
export function take<S: AbstractSet<E, S>, E>(set_1: S) -> (E, boolean) {
    let mutable e: E = E::zero()
    _ = e
    let mutable found: boolean = false
    _ = found
    for e_1 in set_1.all() {
        e = e_1
        found = true
        set_1.delete(e)
        break
    }
    return (e, found)
}

// Take2 removes and returns an arbitrary key/value entry from a map.
// It returns zero if the map was entry.
export function take2<M: AbstractMap<K, V, M>, K, V>(m: M) -> (K, V, boolean) {
    let mutable k: K = K::zero()
    _ = k
    let mutable v: V = V::zero()
    _ = v
    let mutable found: boolean = false
    _ = found
    for (k_1, v_1) in m.all() {
        (k, v) = (k_1, v_1)
        found = true
        m.delete(k)
        break
    }
    return (k, v, found)
}

// Arbitrary returns an arbitrary element from a set.
// It returns zero if the set was empty.
export function arbitrary<S: AbstractSet<E, S>, E>(set_1: S) -> (E, boolean) {
    let mutable e: E = E::zero()
    _ = e
    let mutable found: boolean = false
    _ = found
    for e_1 in set_1.all() {
        e = e_1
        found = true
        break
    }
    return (e, found)
}

// Arbitrary2 removes and returns an arbitrary key/value entry from a map.
// It returns zero if the map was entry.
export function arbitrary2<M: AbstractMap<K, V, M>, K, V>(m: M) -> (K, V, boolean) {
    let mutable k: K = K::zero()
    _ = k
    let mutable v: V = V::zero()
    _ = v
    for (k_1, v_1) in m.all() {
        (k, v) = (k_1, v_1)
        break
    }
    return (k, v, false)
}

// Subset reports whether set x is a subset of set y.
export function subset<S: AbstractSet<E, S>, E>(x: S, y: S) -> boolean {
    return (x.len() <= y.len()) and contains_all(y, x.all())
}

// Superset reports whether x is a superset of y.
export function superset<S: AbstractSet<E, S>, E>(x: S, y: S) -> boolean {
    return subset(y, x)
}
