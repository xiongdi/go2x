// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !linux
// +build !linux

module main

function gettid() -> integer {
    return 0
}

function tid_exists(mutable tid: integer) -> (boolean, boolean, Error) {
    return (false, false, nil)
}

function getcwd() -> (string, Error) {
    return ("", nil)
}

function unshare_fs() -> Error {
    return nil
}

function chdir(mutable path: string) -> Error {
    return nil
}
