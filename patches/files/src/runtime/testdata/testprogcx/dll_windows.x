// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import runtime.testdata.testprogcx.windows

function init() {
    register("CxDLLImportsMain", cx_dll_imports_main)
}

export function cx_dll_imports_main() {
    C::getthread()
    windows::get_thread()
    println("OK")
}
