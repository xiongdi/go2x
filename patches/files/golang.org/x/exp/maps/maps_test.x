// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module maps

import math
import sort
import strconv
import testing
import "golang.org/x/exp/slices"

let m1 = ({integer: integer}) { 1: 2, 2: 4, 4: 8, 8: 16 }

let m2 = ({integer: string}) { 1: "2", 2: "4", 4: "8", 8: "16" }

export function test_keys(t: &testing::T) {
    let want = ([integer]) { 1, 2, 4, 8 }
    let got1 = keys(m1)
    sort::ints(got1)
    if not slices::equal(got1, want) {
        t.errorf("Keys(%v) = %v, want %v", m1, got1, want)
    }
    let got2 = keys(m2)
    sort::ints(got2)
    if not slices::equal(got2, want) {
        t.errorf("Keys(%v) = %v, want %v", m2, got2, want)
    }
}

export function test_values(t: &testing::T) {
    let got1 = values(m1)
    let want1 = ([integer]) { 2, 4, 8, 16 }
    sort::ints(got1)
    if not slices::equal(got1, want1) {
        t.errorf("Values(%v) = %v, want %v", m1, got1, want1)
    }
    let got2 = values(m2)
    let want2 = ([string]) { "16", "2", "4", "8" }
    sort::strings(got2)
    if not slices::equal(got2, want2) {
        t.errorf("Values(%v) = %v, want %v", m2, got2, want2)
    }
}

export function test_equal(t: &testing::T) {
    if not equal(m1, m1) {
        t.errorf("Equal(%v, %v) = false, want true", m1, m1)
    }
    if equal(m1, (nil as ({integer: integer}))) {
        t.errorf("Equal(%v, nil) = true, want false", m1)
    }
    if equal((nil as ({integer: integer})), m1) {
        t.errorf("Equal(nil, %v) = true, want false", m1)
    }
    if not equal<{integer: integer}, {integer: integer}>(nil, nil) {
        t.error("Equal(nil, nil) = false, want true")
    }
    {
        let ms = ({integer: integer}) { 1: 2 }
        if equal(m1, ms) {
            t.errorf("Equal(%v, %v) = true, want false", m1, ms)
        }
    }
    let mf = ({integer: float}) { 1: 0, 2: math::nan() }
    if equal(mf, mf) {
        t.errorf("Equal(%v, %v) = true, want false", mf, mf)
    }
}

// equal is simply ==.
function equal_1<T: Comparable>(v1: T, v2: T) -> boolean {
    return v1 == v2
}

// equalNaN is like == except that all NaNs are equal.
function equal_nan<T: Comparable>(v1: T, v2: T) -> boolean {
    let is_nan = function(f: T) -> boolean {
        return f != f
    }
    return (v1 == v2) or (is_nan(v1) and is_nan(v2))
}

// equalIntStr compares ints and strings.
function equal_int_str(v1: integer, v2: string) -> boolean {
    return strconv::itoa(v1) == v2
}

export function test_equal_func(t: &testing::T) {
    if not equal_func(m1, m1, equal_1<integer>) {
        t.errorf("EqualFunc(%v, %v, equal) = false, want true", m1, m1)
    }
    if equal_func(m1, (nil as ({integer: integer})), equal_1<integer>) {
        t.errorf("EqualFunc(%v, nil, equal) = true, want false", m1)
    }
    if equal_func((nil as ({integer: integer})), m1, equal_1<integer>) {
        t.errorf("EqualFunc(nil, %v, equal) = true, want false", m1)
    }
    if not equal_func<{integer: integer}, {integer: integer}>(nil, nil, equal_1<integer>) {
        t.error("EqualFunc(nil, nil, equal) = false, want true")
    }
    {
        let ms = ({integer: integer}) { 1: 2 }
        if equal_func(m1, ms, equal_1<integer>) {
            t.errorf("EqualFunc(%v, %v, equal) = true, want false", m1, ms)
        }
    }
    let mf = ({integer: float}) { 1: 0, 2: math::nan() }
    if equal_func(mf, mf, equal_1<float>) {
        t.errorf("EqualFunc(%v, %v, equal) = true, want false", mf, mf)
    }
    if not equal_func(mf, mf, equal_nan<float>) {
        t.errorf("EqualFunc(%v, %v, equalNaN) = false, want true", mf, mf)
    }
    if not equal_func(m1, m2, equal_int_str) {
        t.errorf("EqualFunc(%v, %v, equalIntStr) = false, want true", m1, m2)
    }
}

export function test_clear(t: &testing::T) {
    let ml = ({integer: integer}) { 1: 1, 2: 2, 3: 3 }
    clear(ml)
    {
        let got = ml.length()
        if got != 0 {
            t.errorf("len(%v) = %d after Clear, want 0", ml, got)
        }
    }
    if not equal(ml, (nil as ({integer: integer}))) {
        t.errorf("Equal(%v, nil) = false, want true", ml)
    }
}

export function test_clone(t: &testing::T) {
    let mutable mc = clone(m1)
    if not equal(mc, m1) {
        t.errorf("Clone(%v) = %v, want %v", m1, mc, m1)
    }
    mc[16] = 32
    if equal(mc, m1) {
        t.errorf("Equal(%v, %v) = true, want false", mc, m1)
    }
}

export function test_clone_nil(t: &testing::T) {
    let m1_1: {string: integer} = nil
    let mc = clone(m1_1)
    if mc != nil {
        t.errorf("Clone(%v) = %v, want %v", m1_1, mc, m1_1)
    }
}

export function test_copy(t: &testing::T) {
    let mc = clone(m1)
    copy(mc, mc)
    if not equal(mc, m1) {
        t.errorf("Copy(%v, %v) = %v, want %v", m1, m1, mc, m1)
    }
    copy(mc, ({integer: integer}) { 16: 32 })
    let want = ({integer: integer}) { 1: 2, 2: 4, 4: 8, 8: 16, 16: 32 }
    if not equal(mc, want) {
        t.errorf("Copy result = %v, want %v", mc, want)
    }
    type M1 = {integer: boolean}
    type M2 = {integer: boolean}
    copy((({integer: boolean})::new()), (({integer: boolean})::new()))
}

export function test_delete_func(t: &testing::T) {
    let mc = clone(m1)
    delete_func(mc, function(_: integer, _: integer) -> boolean {
        return false
    })
    if not equal(mc, m1) {
        t.errorf("DeleteFunc(%v, true) = %v, want %v", m1, mc, m1)
    }
    delete_func(mc, function(k: integer, v: integer) -> boolean {
        return k > 3
    })
    let want = ({integer: integer}) { 1: 2, 2: 4 }
    if not equal(mc, want) {
        t.errorf("DeleteFunc result = %v, want %v", mc, want)
    }
}
