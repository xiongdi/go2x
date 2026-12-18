// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

newtype _ = function /* ERROR function type must have no type parameters */ < /* ERROR empty type parameter list */ >() -> unit
newtype _ = function /* ERROR function type must have no type parameters */ <x /* ERROR missing type constraint */>() -> unit
newtype _ = function /* ERROR function type must have no type parameters */ <P: any>() -> unit

let mutable _ = (nil as (function /* ERROR function type must have no type parameters */ <P: any>() -> unit))
let mutable _ = function /* ERROR function type must have no type parameters */ <P: any>() {}

interface _ {
    private function m /* ERROR interface method must have no type parameters */ <P: any>()
}
