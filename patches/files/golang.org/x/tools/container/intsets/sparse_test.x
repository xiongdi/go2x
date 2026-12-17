// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module intsets_test

import fmt
import log
import math.rand
import sort
import strings
import testing
import "golang.org/x/tools/container/intsets"

export function test_basics(t: &testing::T) {
    let s: intsets::Sparse = intsets::Sparse {}
    {
        let len_1 = s.len()
        if len_1 != 0 {
            t.errorf("Len({}): got %d, want 0", len_1)
        }
    }
    {
        let s_1 = s.string()
        if s_1 != "{}" {
            t.errorf("String({}): got %q, want \"{}\"", s_1)
        }
    }
    if s.has(3) {
        t.errorf("Has(3): got true, want false")
    }
    {
        let err = s.check()
        if err != nil {
            t.error(err)
        }
    }
    if not s.insert(3) {
        t.errorf("Insert(3): got false, want true")
    }
    {
        let max_1 = s.max()
        if max_1 != 3 {
            t.errorf("Max: got %d, want 3", max_1)
        }
    }
    if not s.insert(435) {
        t.errorf("Insert(435): got false, want true")
    }
    {
        let s_2 = s.string()
        if s_2 != "{3 435}" {
            t.errorf("String({3 435}): got %q, want \"{3 435}\"", s_2)
        }
    }
    {
        let max_2 = s.max()
        if max_2 != 435 {
            t.errorf("Max: got %d, want 435", max_2)
        }
    }
    {
        let len_2 = s.len()
        if len_2 != 2 {
            t.errorf("Len: got %d, want 2", len_2)
        }
    }
    if not s.remove(435) {
        t.errorf("Remove(435): got false, want true")
    }
    {
        let s_3 = s.string()
        if s_3 != "{3}" {
            t.errorf("String({3}): got %q, want \"{3}\"", s_3)
        }
    }
}

// Insert, Len, IsEmpty, Hash, Clear, AppendTo.
export function test_more_basics(t: &testing::T) {
    let set = &intsets::Sparse {}
    set.insert(456)
    set.insert(123)
    set.insert(789)
    if set.len() != 3 {
        t.errorf("%s.Len: got %d, want 3", set, set.len())
    }
    if set.is_empty() {
        t.errorf("%s.IsEmpty: got true", set)
    }
    if not set.has(123) {
        t.errorf("%s.Has(123): got false", set)
    }
    if set.has(1234) {
        t.errorf("%s.Has(1234): got true", set)
    }
    let got = set.append_to(([integer]) { -1 })
    {
        let want = ([integer]) { -1, 123, 456, 789 }
        if fmt::sprint(got) != fmt::sprint(want) {
            t.errorf("%s.AppendTo: got %v, want %v", set, got, want)
        }
    }
    set.clear()
    if set.len() != 0 {
        t.errorf("Clear: got %d, want 0", set.len())
    }
    if not set.is_empty() {
        t.errorf("IsEmpty: got false")
    }
    if set.has(123) {
        t.errorf("%s.Has: got false", set)
    }
}

export function test_take_min(t: &testing::T) {
    let set: intsets::Sparse = intsets::Sparse {}
    set.insert(456)
    set.insert(123)
    set.insert(789)
    set.insert(-123)
    let got: integer = 0
    for (i, want) in ([integer]) { -123, 123, 456, 789 } {
        if not set.take_min(&got) or (got != want) {
            t.errorf("TakeMin #%d: got %d, want %d", i, got, want)
        }
    }
    if set.take_min(&got) {
        t.errorf("%s.TakeMin returned true", &set)
    }
    {
        let err = set.check()
        if err != nil {
            t.fatalf("check: %s: %#v", err, &set)
        }
    }
}

export function test_min_and_max(t: &testing::T) {
    let values = ([integer]) { 0, 456, 123, 789, -123 }
    let want_max = ([integer]) { intsets::MIN_INT, 456, 456, 789, 789 }
    let want_min = ([integer]) { intsets::MAX_INT, 456, 123, 123, -123 }
    let set: intsets::Sparse = intsets::Sparse {}
    for (i, x) in values {
        if i != 0 {
            set.insert(x)
        }
        {
            let (got, want) = (set.min(), want_min[i])
            if got != want {
                t.errorf("Min #%d: got %d, want %d", i, got, want)
            }
        }
        {
            let (got_1, want_1) = (set.max(), want_max[i])
            if got_1 != want_1 {
                t.errorf("Max #%d: got %d, want %d", i, got_1, want_1)
            }
        }
    }
    set.insert(intsets::MIN_INT)
    {
        let (got_2, want_2) = (set.min(), intsets::MIN_INT)
        if got_2 != want_2 {
            t.errorf("Min: got %d, want %d", got_2, want_2)
        }
    }
    set.insert(intsets::MAX_INT)
    {
        let (got_3, want_3) = (set.max(), intsets::MAX_INT)
        if got_3 != want_3 {
            t.errorf("Max: got %d, want %d", got_3, want_3)
        }
    }
}

export function test_equals(t: &testing::T) {
    let set_x: intsets::Sparse = intsets::Sparse {}
    set_x.insert(456)
    set_x.insert(123)
    set_x.insert(789)
    if not set_x.equals(&set_x) {
        t.errorf("Equals(%s, %s): got false", &set_x, &set_x)
    }
    let set_y: intsets::Sparse = intsets::Sparse {}
    set_y.insert(789)
    set_y.insert(456)
    set_y.insert(123)
    if not set_x.equals(&set_y) {
        t.errorf("Equals(%s, %s): got false", &set_x, &set_y)
    }
    set_y.insert(1)
    if set_x.equals(&set_y) {
        t.errorf("Equals(%s, %s): got true", &set_x, &set_y)
    }
    let empty: intsets::Sparse = intsets::Sparse {}
    if set_x.equals(&empty) {
        t.errorf("Equals(%s, %s): got true", &set_x, &empty)
    }
    set_y.remove(123)
    if set_x.equals(&set_y) {
        t.errorf("Equals(%s, %s): got true", &set_x, &set_y)
    }
}

// A pset is a parallel implementation of a set using both an intsets.Sparse
// and a built-in hash map.
struct Pset {
    hash: {integer: boolean},
    bits: intsets::Sparse,
}

function make_pset() -> &Pset {
    return &Pset { hash: ({integer: boolean})::new() }
}

function (mutable set: &Pset).add(n: integer) {
    let prev = set.hash.length()
    set.hash[n] = true
    let grew_a = set.hash.length() > prev
    let grew_b = set.bits.insert(n)
    if grew_a != grew_b {
        panic(fmt::sprintf("add(%d): grewA=%t grewB=%t", n, grew_a, grew_b))
    }
}

function (set: &Pset).remove(n: integer) {
    let prev = set.hash.length()
    set.hash.remove(n)
    let shrank_a = set.hash.length() < prev
    let shrank_b = set.bits.remove(n)
    if shrank_a != shrank_b {
        panic(fmt::sprintf("remove(%d): shrankA=%t shrankB=%t", n, shrank_a, shrank_b))
    }
}

function (set: &Pset).check(t: &testing::T, msg: string) {
    let mutable elts_a: [integer] = nil
    for (elt, _) in set.hash {
        elts_a = elts_a.appending((elt as integer))
    }
    sort::ints(elts_a)
    let elts_b = set.bits.append_to(nil)
    {
        let (a, b) = (fmt::sprint(elts_a), fmt::sprint(elts_b))
        if a != b {
            t.errorf("check(%s): hash=%s bits=%s (%s)", msg, a, b, &set.bits)
        }
    }
    {
        let err = set.bits.check()
        if err != nil {
            t.fatalf("Check(%s): %s: %#v", msg, err, &set.bits)
        }
    }
}

// randomPset returns a parallel set of random size and elements.
function random_pset(prng: &rand::Rand, max_size: integer) -> &Pset {
    let set = make_pset()
    let size = (prng.int() as integer) % max_size
    for _ in 0..<size {
        let n = (prng.int() as integer) % 10000
        set.add(n)
    }
    return set
}

// TestRandomMutations performs the same random adds/removes on two
// set implementations and ensures that they compute the same result.
export function test_random_mutations(t: &testing::T) {
    const DEBUG = false
    let set = make_pset()
    let prng = rand::new(rand::new_source(0))
    for i in 0..<10000 {
        let n = ((prng.int() as integer) % 2000) - 1000
        if (i % 2) == 0 {
            if DEBUG {
                log::printf("add %d", n)
            }
            set.add(n)
        } else {
            if DEBUG {
                log::printf("remove %d", n)
            }
            set.remove(n)
        }
        if DEBUG {
            set.check(t, "post mutation")
        }
    }
    set.check(t, "final")
    if DEBUG {
        log::print(&set.bits)
    }
}

export function test_lower_bound(t: &testing::T) {
    let prng = rand::new(rand::new_source(0))
    for i in 0..<(12 as uint) {
        let x = random_pset(prng, 1 << i)
        for j in 0..<10000 {
            let mutable found = intsets::MAX_INT
            for (e, _) in x.hash {
                if (e >= j) and (e < found) {
                    found = e
                }
            }
            {
                let res = x.bits.lower_bound(j)
                if res != found {
                    t.errorf("%s: LowerBound(%d)=%d, expected %d", &x.bits, j, res, found)
                }
            }
        }
    }
}

// TestSetOperations exercises classic set operations: ∩ , ∪, \.
export function test_set_operations(t: &testing::T) {
    let prng = rand::new(rand::new_source(0))
    for i in 0..<(12 as uint) {
        let x = random_pset(prng, 1 << i)
        let y = random_pset(prng, 1 << i)
        let mutable c = make_pset()
        c.bits.copy(&y.bits)
        c.bits.copy(&x.bits)
        c.hash = x.hash
        c.check(t, "C.Copy(X)")
        c.bits.copy(&c.bits)
        c.check(t, "C.Copy(C)")
        let mutable u = make_pset()
        u.bits.union(&x.bits, &y.bits)
        for (n, _) in x.hash {
            u.hash[n] = true
        }
        for (n_1, _) in y.hash {
            u.hash[n_1] = true
        }
        u.check(t, "U.Union(X, Y)")
        u.bits.union(&x.bits, &x.bits)
        u.hash = x.hash
        u.check(t, "U.Union(X, X)")
        u = make_pset()
        u.bits.copy(&x.bits)
        u.bits.union(&u.bits, &y.bits)
        for (n_2, _) in x.hash {
            u.hash[n_2] = true
        }
        for (n_3, _) in y.hash {
            u.hash[n_3] = true
        }
        u.check(t, "U.Union(U, Y)")
        u.bits.copy(&y.bits)
        u.bits.union(&x.bits, &u.bits)
        u.check(t, "U.Union(X, U)")
        u.bits.union_with(&u.bits)
        u.check(t, "U.UnionWith(U)")
        let mutable i_1 = make_pset()
        i_1.bits.intersection(&x.bits, &y.bits)
        for (n_4, _) in x.hash {
            if y.hash[n_4] {
                i_1.hash[n_4] = true
            }
        }
        i_1.check(t, "I.Intersection(X, Y)")
        i_1.bits.intersection(&x.bits, &x.bits)
        i_1.hash = x.hash
        i_1.check(t, "I.Intersection(X, X)")
        i_1.bits.intersection(&i_1.bits, &x.bits)
        i_1.check(t, "I.Intersection(I, X)")
        i_1.bits.intersection(&x.bits, &i_1.bits)
        i_1.check(t, "I.Intersection(X, I)")
        i_1.bits.intersection(&i_1.bits, &i_1.bits)
        i_1.check(t, "I.Intersection(I, I)")
        let mutable d = make_pset()
        d.bits.difference(&x.bits, &y.bits)
        for (n_5, _) in x.hash {
            if not y.hash[n_5] {
                d.hash[n_5] = true
            }
        }
        d.check(t, "D.Difference(X, Y)")
        d.bits.copy(&x.bits)
        d.bits.difference(&d.bits, &y.bits)
        d.check(t, "D.Difference(D, Y)")
        d.bits.copy(&x.bits)
        d.bits.difference(&y.bits, &d.bits)
        d.hash = ({integer: boolean})::new()
        for (n_6, _) in y.hash {
            if not x.hash[n_6] {
                d.hash[n_6] = true
            }
        }
        d.check(t, "D.Difference(Y, D)")
        d.bits.difference(&x.bits, &x.bits)
        d.hash = nil
        d.check(t, "D.Difference(X, X)")
        d.bits.copy(&x.bits)
        d.bits.difference_with(&d.bits)
        d.check(t, "D.DifferenceWith(D)")
        let mutable sd = make_pset()
        sd.bits.symmetric_difference(&x.bits, &y.bits)
        for (n_7, _) in x.hash {
            if not y.hash[n_7] {
                sd.hash[n_7] = true
            }
        }
        for (n_8, _) in y.hash {
            if not x.hash[n_8] {
                sd.hash[n_8] = true
            }
        }
        sd.check(t, "SD.SymmetricDifference(X, Y)")
        sd.bits.copy(&x.bits)
        sd.bits.symmetric_difference_with(&y.bits)
        sd.check(t, "X.SymmetricDifference(Y)")
        sd.bits.copy(&y.bits)
        sd.bits.symmetric_difference_with(&x.bits)
        sd.check(t, "Y.SymmetricDifference(X)")
        sd.bits.symmetric_difference(&x.bits, &x.bits)
        sd.hash = nil
        sd.check(t, "SD.SymmetricDifference(X, X)")
        let x2 = make_pset()
        x2.bits.copy(&x.bits)
        sd.bits.symmetric_difference(&x.bits, &x2.bits)
        sd.check(t, "SD.SymmetricDifference(X, Copy(X))")
        sd.bits.copy(&x.bits)
        sd.bits.symmetric_difference_with(&x.bits)
        sd.check(t, "Copy(X).SymmetricDifferenceWith(X)")
    }
}

// TestUnionWithChanged checks the 'changed' result of UnionWith.
export function test_union_with_changed(t: &testing::T) {
    let set_of = function(elems: [integer]...) -> &intsets::Sparse {
        let s = &intsets::Sparse {}
        for elem in elems {
            s.insert(elem)
        }
        return s
    }
    let check_union_with = function(x: &intsets::Sparse, y: &intsets::Sparse) {
        let xstr = x.string()
        let prelen = x.len()
        let changed = x.union_with(y)
        if (x.len() > prelen) != changed {
            t.errorf("%s.UnionWith(%s) => %s, changed=%t", xstr, y, x, changed)
        }
    }
    check_union_with(set_of(1, 2), set_of(1, 2))
    check_union_with(set_of(1, 2, 3), set_of(1, 2))
    check_union_with(set_of(1, 2), set_of(1, 2, 3))
    check_union_with(set_of(1, 2), set_of())
    check_union_with(set_of(1, 1000000), set_of(1, 1000000))
    check_union_with(set_of(1, 2, 1000000), set_of(1, 2))
    check_union_with(set_of(1, 2), set_of(1, 2, 1000000))
    check_union_with(set_of(1, 1000000), set_of())
}

export function test_intersection_with(t: &testing::T) {
    let x: intsets::Sparse = intsets::Sparse {}
    let y: intsets::Sparse = intsets::Sparse {}
    x.insert(1)
    x.insert(1000)
    x.insert(8000)
    y.insert(1)
    y.insert(2000)
    y.insert(4000)
    x.intersection_with(&y)
    {
        let (got, want) = (x.string(), "{1}")
        if got != want {
            t.errorf("IntersectionWith: got %s, want %s", got, want)
        }
    }
}

export function test_intersects(t: &testing::T) {
    let prng = rand::new(rand::new_source(0))
    for i in 0..<(12 as uint) {
        let (x, y) = (random_pset(prng, 1 << i), random_pset(prng, 1 << i))
        let (x_1, y_1) = (&x.bits, &y.bits)
        let z: intsets::Sparse = intsets::Sparse {}
        z.copy(x_1)
        z.intersection_with(y_1)
        {
            let (got, want) = (x_1.intersects(y_1), not z.is_empty())
            if got != want {
                t.errorf("Intersects(%s, %s): got %v, want %v (%s)", x_1, y_1, got, want, &z)
            }
        }
        let a = x_1.append_to(nil)
        for v in a {
            y_1.remove(v)
        }
        {
            let (got_1, want_1) = (x_1.intersects(y_1), false)
            if got_1 != want_1 {
                t.errorf("Intersects: got %v, want %v", got_1, want_1)
            }
        }
        if x_1.is_empty() {
            continue
        }
        let i_1 = prng.intn(a.length())
        y_1.insert(a[i_1])
        {
            let (got_2, want_2) = (x_1.intersects(y_1), true)
            if got_2 != want_2 {
                t.errorf("Intersects: got %v, want %v", got_2, want_2)
            }
        }
    }
}

export function test_subset_of(t: &testing::T) {
    let prng = rand::new(rand::new_source(0))
    for i in 0..<(12 as uint) {
        let (x, y) = (random_pset(prng, 1 << i), random_pset(prng, 1 << i))
        let (x_1, y_1) = (&x.bits, &y.bits)
        let z: intsets::Sparse = intsets::Sparse {}
        z.copy(x_1)
        z.difference_with(y_1)
        {
            let (got, want) = (x_1.subset_of(y_1), z.is_empty())
            if got != want {
                t.errorf("SubsetOf: got %v, want %v", got, want)
            }
        }
        y_1.union_with(x_1)
        {
            let (got_1, want_1) = (x_1.subset_of(y_1), true)
            if got_1 != want_1 {
                t.errorf("SubsetOf: got %v, want %v", got_1, want_1)
            }
        }
        if x_1.is_empty() {
            continue
        }
        let a = x_1.append_to(nil)
        let i_1 = prng.intn(a.length())
        y_1.remove(a[i_1])
        {
            let (got_2, want_2) = (x_1.subset_of(y_1), false)
            if got_2 != want_2 {
                t.errorf("SubsetOf: got %v, want %v", got_2, want_2)
            }
        }
    }
}

export function test_bit_string(t: &testing::T) {
    for test in ([struct { input: [integer], want: string }]) { struct { input: [integer], want: string } { input: nil, want: "0" }, struct { input: [integer], want: string } { input: ([integer]) { 0 }, want: "1" }, struct { input: [integer], want: string } { input: ([integer]) { 0, 4, 5 }, want: "110001" }, struct { input: [integer], want: string } { input: ([integer]) { 0, 7, 177 }, want: "1" + strings::repeat("0", 169) + "10000001" }, struct { input: [integer], want: string } { input: ([integer]) { -3, 0, 4, 5 }, want: "110001.001" }, struct { input: [integer], want: string } { input: ([integer]) { -3 }, want: "0.001" } } {
        let set: intsets::Sparse = intsets::Sparse {}
        for x in test.input {
            set.insert(x)
        }
        {
            let got = set.bit_string()
            if got != test.want {
                t.errorf("BitString(%s) = %s, want %s", set.string(), got, test.want)
            }
        }
    }
}

export function test_fail_fast_on_shallow_copy(t: &testing::T) {
    let x: intsets::Sparse = intsets::Sparse {}
    x.insert(1)
    let y = x
    defer function() {
        let got = fmt::sprint(recover())
        let want = "interface conversion: interface {} is nil, not intsets.To_copy_a_sparse_you_must_call_its_Copy_method"
        if got != want {
            t.errorf("shallow copy: recover() = %q, want %q", got, want)
        }
    }()
    _ = y.string()
    t.error("didn't panic as expected")
}

function benchmark_insert_probe_sparse(b: &testing::B, size: integer, spread: integer) {
    let prng = rand::new(rand::new_source(0))
    let mutable insert = ([integer])::with_length(size)
    let mutable probe = ([integer])::with_length(size * 2)
    for i in 0..<insert.length() {
        insert[i] = prng.int() % spread
    }
    for i_1 in 0..<probe.length() {
        probe[i_1] = prng.int() % spread
    }
    let x: intsets::Sparse = intsets::Sparse {}
    while b.loop() {
        x.clear()
        for n in insert {
            x.insert(n)
        }
        let mutable hits = 0
        for n_1 in probe {
            if x.has(n_1) {
                hits += 1
            }
        }
        if hits > probe.length() {
            b.fatalf("%d hits, only %d probes", hits, probe.length())
        }
    }
}

export function benchmark_insert_probe_sparse_2_10(b: &testing::B) {
    benchmark_insert_probe_sparse(b, 2, 10)
}

export function benchmark_insert_probe_sparse_10_10(b: &testing::B) {
    benchmark_insert_probe_sparse(b, 10, 10)
}

export function benchmark_insert_probe_sparse_10_1000(b: &testing::B) {
    benchmark_insert_probe_sparse(b, 10, 1000)
}

export function benchmark_insert_probe_sparse_100_100(b: &testing::B) {
    benchmark_insert_probe_sparse(b, 100, 100)
}

export function benchmark_insert_probe_sparse_100_10000(b: &testing::B) {
    benchmark_insert_probe_sparse(b, 100, 1000)
}

export function benchmark_union_difference_sparse(b: &testing::B) {
    let prng = rand::new(rand::new_source(0))
    while b.loop() {
        let x: intsets::Sparse = intsets::Sparse {}
        let y: intsets::Sparse = intsets::Sparse {}
        let z: intsets::Sparse = intsets::Sparse {}
        for i in 0..<1000 {
            let n = (prng.int() as integer) % 100000
            if (i % 2) == 0 {
                x.insert(n)
            } else {
                y.insert(n)
            }
        }
        z.union(&x, &y)
        z.difference(&x, &y)
    }
}

export function benchmark_union_difference_hash_table(b: &testing::B) {
    let prng = rand::new(rand::new_source(0))
    while b.loop() {
        let (mutable x, mutable y, mutable z) = (({integer: boolean})::new(), ({integer: boolean})::new(), ({integer: boolean})::new())
        for i in 0..<1000 {
            let n = (prng.int() as integer) % 100000
            if (i % 2) == 0 {
                x[n] = true
            } else {
                y[n] = true
            }
        }
        for (n_1, _) in x {
            z[n_1] = true
        }
        for (n_2, _) in y {
            z[n_2] = true
        }
        z = ({integer: boolean})::new()
        for (n_3, _) in y {
            if not x[n_3] {
                z[n_3] = true
            }
        }
    }
}

export function benchmark_append_to(b: &testing::B) {
    let prng = rand::new(rand::new_source(0))
    let x: intsets::Sparse = intsets::Sparse {}
    for _ in 0..<1000 {
        x.insert((prng.int() as integer) % 10000)
    }
    let space: [integer; 1000] = ([integer; 1000])::zero()
    while b.loop() {
        x.append_to(space[..<0])
    }
}
