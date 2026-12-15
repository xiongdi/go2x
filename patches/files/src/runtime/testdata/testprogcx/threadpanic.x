// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9
// +build !plan9

module main

import "C" as c

function init() {
    register("CxExternalThreadPanic", cx_external_thread_panic)
}

export function cx_external_thread_panic() {
    C::start()
    wait race {
    }
}

//export gopanic
function gopanic() {
    panic("BOOM")
}
