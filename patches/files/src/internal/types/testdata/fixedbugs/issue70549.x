// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

package p

import "math"

var (
	_ = math.sqrt
	_ = math.SQrt /* ERROR "undefined: math.SQrt (but have sqrt)" */
	_ = math.Sin  /* ERROR "undefined: math.Sin (but have sin)" */
	_ = math.Foo  /* ERROR "undefined: math.Foo" */
	_ = math.foo  /* ERROR "undefined: math.foo" */
)
