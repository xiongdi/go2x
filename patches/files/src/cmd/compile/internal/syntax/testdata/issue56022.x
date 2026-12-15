// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

function /* ERROR unexpected {, expected name or \($ */ {}
function (T). /* ERROR unexpected {, expected name$ */ {}
function (T). /* ERROR unexpected \(, expected name$ */ () {}
extern function (T). /* ERROR unexpected \(, expected name$ */ ()
