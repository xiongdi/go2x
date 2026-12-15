// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

interface _ {
    integer
    (integer)
    (&integer)
    &([byte])
    ~(integer)
    (integer) | (string)
    (integer) | ~(string)
    (/* ERROR unexpected ~ */ ~integer)
    (integer /* ERROR unexpected \| */ | /* ERROR unexpected name string */ string /* ERROR unexpected \) */ )
}
