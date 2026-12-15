// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os
import time

function init() {
    register("After1", after1)
}

export function after1() {
    os::stdout.write_string("ready\n")
    os::stdout.close()
    time::after(1 * time::SECOND).receive()
}
