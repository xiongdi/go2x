// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module vardecl

// Prerequisites.
import math
function f() {}
function g() -> (mutable x: integer, mutable y: integer) { return }
let mutable m: {string: integer}

// Var decls must have a type or an initializer.
let mutable _: integer
let mutable _: integer
let mutable _: integer

let mutable _; /* ERROR "expected type" */
let (_, _); /* ERROR "expected type" */
let (_, _, _); /* ERROR "expected type" */

// The initializer must be an expression.
let mutable _ = integer /* ERROR "not an expression" */
let mutable _ = f /* ERROR "used as value" */ ()

// Identifier and expression arity must match.
let (_, _) = (1, 2)
let mutable _ = (1, 2 /* ERROR "extra init expr 2" */)
let (_, _) = 1 /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */
let (_, _, _ /* ERROR "missing init expr for _" */) = (1, 2)

let mutable _ = g /* ERROR "multiple-value g" */ ()
let (_, _) = g()
let (_, _, _) = g /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */ ()

let mutable _ = m["foo"]
let (_, _) = m["foo"]
let (_, _, _) = m  /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */ ["foo"]

let mutable _: integer = 1
let mutable _: integer = 2
let mutable _: integer = (1, 2 /* ERROR "extra init expr 2" */)
let (_, _): integer = 1 /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */
let (_, _, _ /* ERROR "missing init expr for _" */): integer = (1, 2)

let (_, _) = (1, 2)
let mutable _ = (1, 2 /* ERROR "extra init expr 2" */)
let (_, _) = 1 /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */
let (_, _, _ /* ERROR "missing init expr for _" */) = (1, 2)

let mutable _ = g /* ERROR "multiple-value g" */ ()
let (_, _) = g()
let (_, _, _) = g /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */ ()

let mutable _ = m["foo"]
let (_, _) = m["foo"]
let (_, _, _) = m /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */ ["foo"]

let (_, _): integer = (1, 2)
let mutable _: integer = (1, 2 /* ERROR "extra init expr 2" */)
let (_, _): integer = 1 /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */
let (_, _, _ /* ERROR "missing init expr for _" */): integer = (1, 2)

// Variables declared in function bodies must be 'used'.
export struct T {}

function (mutable r: T)._(mutable a: integer, mutable b: integer, mutable c: integer) -> (mutable u: integer, mutable v: integer, mutable w: integer) {
    let mutable x1 /* ERROR "declared and not used" */ : integer
    let mutable x2 /* ERROR "declared and not used" */ : integer
    x1 = 1
    (x2) = 2

    let mutable y1 /* ERROR "declared and not used" */ = 1
    let mutable y2 /* ERROR "declared and not used" */ = 2
    y1 = 1
    (y1) = 2

    {
        let mutable x1 /* ERROR "declared and not used" */ : integer
        let mutable x2 /* ERROR "declared and not used" */ : integer
        x1 = 1
        (x2) = 2

        let mutable y1 /* ERROR "declared and not used" */ = 1
        let mutable y2 /* ERROR "declared and not used" */ = 2
        y1 = 1
        (y1) = 2
    }

    { let mutable x /* ERROR "declared and not used" */ = 0; if a < b {} }

    {
        let (mutable x /* ERROR "declared and not used" */, mutable y) = (0, 1)
        when a is {
            0 => {
                _ = y
            }
            1 => {
                let mutable x /* ERROR "declared and not used" */ = 0
            }
        }
    }

    let mutable t: any
    when t /* ERROR "declared and not used" */ is {}

    when t /* ERROR "declared and not used" */ is type {
        integer => {
        }
    }

    when t /* ERROR "declared and not used" */ is type {
        integer => {
        }
        float32, complex64 as t => {
            t = nil
        }
    }

    when t is type {
        integer => {
        }
        float32, complex64 as t => {
            _ = t
        }
    }

    when t is type {
        integer => {
        }
        float32 => {
        }
        string as t => {
            _ = function() -> string {
                return t
            }
        }
    }

    {
        let mutable t = t
        when t /* ERROR "declared and not used" */ is {}
    }

    let mutable z1 /* ERROR "declared and not used" */ : integer
    let mutable z2: integer
    _ = function(mutable a: integer, mutable b: integer, mutable c: integer) -> (mutable u: integer, mutable v: integer, mutable w: integer) {
        z1 = a
        (z1) = b
        a = z2
        return
    }

    let mutable s: [integer]
    let mutable i /* ERROR "declared and not used" */ : integer
    let mutable j: integer
    for (i, j) in s {
        _ = j
    }

    for (i, j /* ERROR "declared and not used" */) in s {
        _ = function() -> integer {
            return i
        }
    }
    return
}

// Unused variables in function literals must lead to only one error (issue #22524).
function _() {
    _ = function() {
        let mutable x /* ERROR "declared and not used" */ : integer
    }
}

// Invalid variable declarations must not lead to "declared and not used errors".
// TODO(gri) enable these tests once go/types follows types2 logic for declared and not used variables
// func _() {
//	var a x                        // DISABLED_ERROR undefined: x
//	var b = x                      // DISABLED_ERROR undefined: x
//	var c int = x                  // DISABLED_ERROR undefined: x
//	var d, e, f x                  /* DISABLED_ERROR x */ /* DISABLED_ERROR x */ /* DISABLED_ERROR x */
//	var g, h, i = x, x, x          /* DISABLED_ERROR x */ /* DISABLED_ERROR x */ /* DISABLED_ERROR x */
//	var j, k, l float32 = x, x, x  /* DISABLED_ERROR x */ /* DISABLED_ERROR x */ /* DISABLED_ERROR x */
//	// but no "declared and not used" errors
// }

// Invalid (unused) expressions must not lead to spurious "declared and not used errors".
function _() {
    let mutable a: integer
    let mutable b: integer
    let mutable c: integer
    let mutable x: integer
    let mutable y: integer
    (x, y) = (a /* ERRORx `assignment mismatch: [1-9]+ variables but.*[1-9]+ value(s)?` */ , b, c)
    _ = x
    _ = y
}

function _() {
    let mutable x: integer
    return x /* ERROR "too many return values" */
    return math /* ERROR "too many return values" */ ::sin(0)
}

function _() -> integer {
    let mutable x: integer
    let mutable y: integer
    return (x, y /* ERROR "too many return values" */ )
}

// Short variable declarations must declare at least one new non-blank variable.
function _() {
    let (_) = /* ERROR "no new variables" */ 0
    let (_, mutable a) = (0, 1)
    let (_, mutable a) = /* ERROR "no new variables" */ (0, 1)
    let (_, mutable a, mutable b) = (0, 1, 2)
    let (_, _, _) = /* ERROR "no new variables" */ (0, 1, 2)

    _ = a
    _ = b
}

// Test case for variables depending on function literals (see also #22992).
export let mutable A /* ERROR "initialization cycle" */ = function() -> integer { return A }()

function _() {
    // The function literal below must not see a.
    let mutable a = function() -> integer { return a /* ERROR "undefined" */ }()
    let mutable _ = function() -> integer { return a }()

    // The function literal below must not see x, y, or z.
    let (mutable x, mutable y, mutable z) = (0, 1, function() -> integer { return x /* ERROR "undefined" */ + y /* ERROR "undefined" */ + z /* ERROR "undefined" */ }())
    (_, _, _) = (x, y, z)
}

// TODO(gri) consolidate other var decl checks in this file
