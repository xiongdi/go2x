// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import unsafe as _

// Defined in the runtime package.
//
//x:linkname runtime_getm_for_test runtime.getm
extern function runtime_getm_for_test() -> uintptr
