// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c

function init() {
    register("TracebackSigpanic", traceback_sigpanic)
}

export function traceback_sigpanic() {
    C::f1()
}
