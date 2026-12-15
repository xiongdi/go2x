// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

// test case from issue

interface _ {
    private function m /* ERROR unexpected name int in interface type; possibly missing semicolon or newline or } */ integer
}

// other cases where the fix for this issue affects the error message

const x: integer = 10 /* ERROR unexpected literal "foo" in grouped declaration; possibly missing semicolon or newline or \) */ "foo"

let mutable _ = ([integer]) { 1, 2, 3 /* ERROR unexpected name int in composite literal; possibly missing comma or } */ integer }

struct _ {
    x: y /* ERROR syntax error: unexpected comma in struct type; possibly missing semicolon or newline or } */ ,
}

function f(a: c, b: c /* ERROR unexpected name d in parameter list; possibly missing comma or \) */ d) {
    f(a, b, c /* ERROR unexpected name d in argument list; possibly missing comma or \) */ d)
}
