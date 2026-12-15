// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

extern function _(... /* ERROR [.][.][.] is missing type */ )
extern function _(... /* ERROR [.][.][.] is missing type */ , integer)

extern function _(a: any, b: ... /* ERROR [.][.][.] is missing type */ )
extern function _(a: any, b: ... /* ERROR [.][.][.] is missing type */ , x: integer)

extern function _() -> (... /* ERROR [.][.][.] is missing type */ )
