// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module xerrors_test

import fmt
import regexp
import testing
import "golang.org/x/xerrors"

export function test_new_equal(mutable t: &testing::T) {
    if xerrors::new("abc") == xerrors::new("abc") {
        t.errorf("New(\"abc\") == New(\"abc\")")
    }
    if xerrors::new("abc") == xerrors::new("xyz") {
        t.errorf("New(\"abc\") == New(\"xyz\")")
    }
    let mutable err = xerrors::new("jkl")
    if err != err {
        t.errorf("err != err")
    }
}

export function test_error_method(mutable t: &testing::T) {
    let mutable err = xerrors::new("abc")
    if err.error() != "abc" {
        t.errorf("New(\"abc\").Error() = %q, want %q", err.error(), "abc")
    }
}

export function test_new_detail(mutable t: &testing::T) {
    let mutable got = fmt::sprintf("%+v", xerrors::new("error"))
    let mutable want = "(?s)error:.+errors_test.x:\\d+"
    let (mutable ok, mutable err) = regexp::match_string(want, got)
    if err != nil {
        t.fatal(err)
    }
    if not ok {
        t.errorf("fmt.Sprintf(\"%%+v\", New(\"error\")) = %q, want %q\"", got, want)
    }
}

export function example_new() {
    let mutable err = xerrors::new("emit macho dwarf: elf header corrupted")
    if err != nil {
        fmt::print(err)
    }
}

// The fmt package's Errorf function lets us use the package's formatting
// features to create descriptive error messages.
export function example_new_errorf() {
    const NAME = "bimmler"
    const ID = 17
    let mutable err = fmt::errorf("user %q (id %d) not found", NAME, ID)
    if err != nil {
        fmt::print(err)
    }
}
