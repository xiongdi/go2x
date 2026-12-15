// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

extern function _(a: integer, b: /* ERROR missing parameter type */ )
extern function _(a: integer, /* ERROR missing parameter name */ [integer])
extern function _(a: integer, /* ERROR missing parameter name */ [integer], c: integer)
