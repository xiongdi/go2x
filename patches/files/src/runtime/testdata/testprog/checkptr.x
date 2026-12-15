// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime
import time
import unsafe

function init() {
    register("CheckPtrAlignmentNoPtr", check_ptr_alignment_no_ptr)
    register("CheckPtrAlignmentPtr", check_ptr_alignment_ptr)
    register("CheckPtrAlignmentNilPtr", check_ptr_alignment_nil_ptr)
    register("CheckPtrArithmetic", check_ptr_arithmetic)
    register("CheckPtrArithmetic2", check_ptr_arithmetic2)
    register("CheckPtrArithmeticUnsafeAdd", check_ptr_arithmetic_unsafe_add)
    register("CheckPtrSize", check_ptr_size)
    register("CheckPtrSmall", check_ptr_small)
    register("CheckPtrSliceOK", check_ptr_slice_ok)
    register("CheckPtrSliceFail", check_ptr_slice_fail)
    register("CheckPtrStringOK", check_ptr_string_ok)
    register("CheckPtrStringFail", check_ptr_string_fail)
    register("CheckPtrAlignmentNested", check_ptr_alignment_nested)
}

alias CheckPtrInt64x4 = [int64; 4]

alias CheckPtrBytes4 = [byte; 4]

export function check_ptr_alignment_no_ptr() {
    let mutable x: [int64; 2] = ([int64; 2])::zero()
    let mutable p = ((&x[0]) as unsafe::Pointer)
    sink2 = ((((p as uintptr) + 1) as unsafe::Pointer) as (&int64))
}

export function check_ptr_alignment_ptr() {
    let mutable x: [int64; 2] = ([int64; 2])::zero()
    let mutable p = ((&x[0]) as unsafe::Pointer)
    sink2 = ((((p as uintptr) + 1) as unsafe::Pointer) as (&&int64))
}

// CheckPtrAlignmentNilPtr tests that checkptrAlignment doesn't crash
// on nil pointers (#47430).
export function check_ptr_alignment_nil_ptr() {
    let mutable do: (integer) -> unit = nil
    do = function(mutable n: integer) {
        if n > 0 {
            do(n - 1)
        }
        let mutable p: unsafe::Pointer = nil
        _ = (p as (&integer))
    }
    concurrently { function() {
            loop {
                runtime::gc()
            }
        }() }
    concurrently { function() {
            {
                let mutable i = 0
                loop {
                    do(i % 1024)
                    i += 1
                }
            }
        }() }
    time::sleep(time::SECOND)
}

export function check_ptr_arithmetic() {
    let mutable x: integer = 0
    let mutable i = (((&x) as unsafe::Pointer) as uintptr)
    sink2 = ((i as unsafe::Pointer) as (&integer))
}

export function check_ptr_arithmetic2() {
    let mutable x: [int64; 2] = ([int64; 2])::zero()
    let mutable p = ((&x[1]) as unsafe::Pointer)
    let mutable one_1: uintptr = 1
    sink2 = (((p as uintptr) & ~one_1) as unsafe::Pointer)
}

export function check_ptr_arithmetic_unsafe_add() {
    let mutable data = ([byte])::with_length(128)
    sink2 = (unsafe::add((unsafe::slice_data(data) as unsafe::Pointer), data.length()) as (&byte))
}

export function check_ptr_size() {
    let mutable p = new(int64)
    sink2 = p
    sink2 = ((p as unsafe::Pointer) as (&[int64; 100]))
}

export function check_ptr_small() {
    sink2 = ((1 as uintptr) as unsafe::Pointer)
}

export function check_ptr_slice_ok() {
    let mutable p = new(CheckPtrInt64x4)
    sink2 = unsafe::slice(&p[1], 3)
}

export function check_ptr_slice_fail() {
    let mutable p = new(int64)
    sink2 = p
    sink2 = unsafe::slice(p, 100)
}

export function check_ptr_string_ok() {
    let mutable p = new(CheckPtrBytes4)
    sink2 = unsafe::string(&p[1], 3)
}

export function check_ptr_string_fail() {
    let mutable p = new(byte)
    sink2 = p
    sink2 = unsafe::string(p, 100)
}

export function check_ptr_alignment_nested() {
    let mutable s = ([int8])::with_length(100)
    let mutable p = ((&s[0]) as unsafe::Pointer)
    let mutable n = 9
    _ = ((((((&p) as unsafe::Pointer) as (&[int64; 10])) as unsafe::Pointer) as (&[int8; 10])))[..<n][..<n]
}
