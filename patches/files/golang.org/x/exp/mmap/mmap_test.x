// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module mmap

import bytes
import io
import os
import testing

export function test_open(t: &testing::T) {
    const FILENAME = "mmap_test.x"
    let (r, mutable err) = open(FILENAME)
    if err != nil {
        t.fatalf("Open: %v", err)
    }
    let got = ([byte])::with_length(r.len())
    {
        let (_, mutable err_1) = r.read_at(got, 0)
        if (err_1 != nil) and (err_1 != io::eof) {
            t.fatalf("ReadAt: %v", err_1)
        }
    }
    let (want, _tmp) = os::read_file(FILENAME)
    err = _tmp
    if err != nil {
        t.fatalf("os.ReadFile: %v", err)
    }
    if got.length() != want.length() {
        t.fatalf("got %d bytes, want %d", got.length(), want.length())
    }
    if not bytes::equal(got, want) {
        t.fatalf("\ngot  %q\nwant %q", (got as string), (want as string))
    }
}
