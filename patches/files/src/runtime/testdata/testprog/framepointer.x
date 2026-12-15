// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build amd64 || arm64

module main

import unsafe

function init() {
    register("FramePointerAdjust", frame_pointer_adjust)
}

export function frame_pointer_adjust() {
    frame_pointer_adjust1(0)
}

//x:noinline
function frame_pointer_adjust1(mutable x: integer) {
    let mutable argp = (((&x) as unsafe::Pointer) as uintptr)
    let mutable fp = *get_fp()
    if not (((argp - 0x100) <= fp) and (fp <= (argp + 0x100))) {
        print("saved FP=", fp, " &x=", argp, "\n")
        panic("FAIL")
    }
    grow(10000)
    argp = (((&x) as unsafe::Pointer) as uintptr)
    fp = *get_fp()
    if not (((argp - 0x100) <= fp) and (fp <= (argp + 0x100))) {
        print("saved FP=", fp, " &x=", argp, "\n")
        panic("FAIL")
    }
}

function grow(mutable n: integer) {
    if n > 0 {
        grow(n - 1)
    }
}

extern function get_fp() -> &uintptr
