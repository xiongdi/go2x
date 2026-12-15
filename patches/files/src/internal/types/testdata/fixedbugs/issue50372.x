// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

function _(mutable s: [integer]) {
    let mutable i: integer = 0
    let mutable j: integer = 0
    let mutable k: integer = 0
    let mutable l: integer = 0
    (_, _, _, _) = (i, j, k, l)

    for _ in s {
    }
    for i in 0..<s.length() {
    }
    for (i, j) in s {
    }
    for (i, j, k /* ERRORx "range clause permits at most two iteration variables|at most 2 expressions" */) in s {
    }
    for (i, j, k, l /* ERRORx "range clause permits at most two iteration variables|at most 2 expressions" */) in s {
    }
}

function _(mutable s: Channel<integer>) {
    let mutable i: integer = 0
    let mutable j: integer = 0
    let mutable k: integer = 0
    let mutable l: integer = 0
    (_, _, _, _) = (i, j, k, l)

    for _ in s {
    }
    for i in s {
    }
    for (i, j /* ERRORx `range over .* permits only one iteration variable` */) in s {
    }
    for (i, j, k /* ERRORx `range over .* permits only one iteration variable|at most 2 expressions` */) in s {
    }
    for (i, j, k, l /* ERRORx `range over .* permits only one iteration variable|at most 2 expressions` */) in s {
    }
}
