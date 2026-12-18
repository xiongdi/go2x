// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import sync

export newtype MyBool = boolean

export newtype MyComplex128 = complex128

export newtype MyComplex64 = complex64

export newtype MyFloat32 = float32

export newtype MyFloat64 = float

export newtype MyInt = integer

export newtype MyInt8 = int8

export newtype MyInt16 = int16

export newtype MyInt32 = int32

export newtype MyInt64 = int64

export newtype MyString = string

export newtype MyUint = uint

export newtype MyUint8 = uint8

export newtype MyUint16 = uint16

export newtype MyUint32 = uint32

export newtype MyUint64 = uint64

export newtype MyUintptr = uintptr

function panic_custom_complex64() {
    panic(((0.11 + 3i) as MyComplex64))
}

function panic_custom_complex128() {
    panic(((32.1 + 10i) as MyComplex128))
}

function panic_custom_string() {
    panic(("Panic\nline two" as MyString))
}

function panic_custom_bool() {
    panic((true as MyBool))
}

function panic_custom_int() {
    panic((93 as MyInt))
}

function panic_custom_int8() {
    panic((93 as MyInt8))
}

function panic_custom_int16() {
    panic((93 as MyInt16))
}

function panic_custom_int32() {
    panic((93 as MyInt32))
}

function panic_custom_int64() {
    panic((93 as MyInt64))
}

function panic_custom_uint() {
    panic((93 as MyUint))
}

function panic_custom_uint8() {
    panic((93 as MyUint8))
}

function panic_custom_uint16() {
    panic((93 as MyUint16))
}

function panic_custom_uint32() {
    panic((93 as MyUint32))
}

function panic_custom_uint64() {
    panic((93 as MyUint64))
}

function panic_custom_uintptr() {
    panic((93 as MyUintptr))
}

function panic_custom_float64() {
    panic(((-93.70) as MyFloat64))
}

function panic_custom_float32() {
    panic(((-93.70) as MyFloat32))
}

function panic_defer_fatal() {
    let mutable mu: sync::Mutex = sync::Mutex {}
    defer mu.unlock()
    let mutable i: &integer = nil
    *i = 0
}

function panic_doublie_defer_fatal() {
    let mutable mu: sync::Mutex = sync::Mutex {}
    defer mu.unlock()
    defer function() {
        panic(recover())
    }()
    let mutable i: &integer = nil
    *i = 0
}

function init() {
    register("panicCustomComplex64", panic_custom_complex64)
    register("panicCustomComplex128", panic_custom_complex128)
    register("panicCustomBool", panic_custom_bool)
    register("panicCustomFloat32", panic_custom_float32)
    register("panicCustomFloat64", panic_custom_float64)
    register("panicCustomInt", panic_custom_int)
    register("panicCustomInt8", panic_custom_int8)
    register("panicCustomInt16", panic_custom_int16)
    register("panicCustomInt32", panic_custom_int32)
    register("panicCustomInt64", panic_custom_int64)
    register("panicCustomString", panic_custom_string)
    register("panicCustomUint", panic_custom_uint)
    register("panicCustomUint8", panic_custom_uint8)
    register("panicCustomUint16", panic_custom_uint16)
    register("panicCustomUint32", panic_custom_uint32)
    register("panicCustomUint64", panic_custom_uint64)
    register("panicCustomUintptr", panic_custom_uintptr)
    register("panicDeferFatal", panic_defer_fatal)
    register("panicDoublieDeferFatal", panic_doublie_defer_fatal)
}
