// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This test checks syntax errors which differ between
// go/parser and the syntax package.
// TODO: consolidate eventually

module p

export newtype F = { // ERRORx "expected type|type declaration"
    float
} // ERRORx "expected declaration|non-declaration statement"

function _<T: F | integer>(mutable x: T) {
    _ = x == 0 // don't crash when recording type of 0
}

// test case from issue

export newtype FloatType = { // ERRORx "expected type|type declaration"
    float32 | float
} // ERRORx "expected declaration|non-declaration statement"

export interface IntegerType extends int8 | int16 | int32 | int64 | integer | uint8 | uint16 | uint32 | uint64 | uint {}

export interface ComplexType extends complex64 | complex128 {}

export interface Number extends FloatType | IntegerType | ComplexType {}

export function get_default_number<T: Number>(mutable value: T, mutable default_value: T) -> T {
    if value == 0 {
        return default_value
    }
    return value
}
