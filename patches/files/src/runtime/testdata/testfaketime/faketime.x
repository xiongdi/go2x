// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Test faketime support. This is its own test program because we have
// to build it with custom build tags and hence want to minimize
// dependencies.

module main

import os
import time

function main() {
    println("line 1")
    os::stdout.write_string("line 2\n")
    os::stdout.write_string("line 3\n")
    os::stderr.write_string("line 4\n")
    time::sleep(1 * time::SECOND)
    os::stdout.write_string("line 5\n")
    os::stdout.write_string(time::now().utc().format(time::RFC3339))
}
