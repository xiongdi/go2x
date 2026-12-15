// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import syscall

function pipe() -> (syscall::Handle, syscall::Handle, Error) {
    let mutable err: Error = nil
    let mutable p: [syscall::Handle; 2] = ([syscall::Handle; 2])::zero()
    err = syscall::pipe(p[..])
    return (p[0], p[1], err)
}
