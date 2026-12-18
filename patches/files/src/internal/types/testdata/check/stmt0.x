// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// statements

module stmt0

function assignments0() -> (integer, integer) {
    let mutable a: integer = 0
    let mutable b: integer = 0
    let mutable c: integer = 0
    let mutable ch: Channel<integer> = nil
    let mutable f0 = function() {
    }
    let mutable f1 = function() -> integer {
        return 1
    }
    let mutable f2 = function() -> (integer, integer) {
        return (1, 2)
    }
    let mutable f3 = function() -> (integer, integer, integer) {
        return (1, 2, 3)
    }

    (a, b, c) = (1, 2, 3)
    (a, b, c) = (1 /* ERROR "assignment mismatch: 3 variables but 2 values" */, 2)
    (a, b, c) = (1 /* ERROR "assignment mismatch: 3 variables but 4 values" */, 2, 3, 4)
    (_, _, _) = (a, b, c)

    a = f0 /* ERROR "used as value" */ ()
    a = f1()
    a = f2 /* ERROR "assignment mismatch: 1 variable but f2 returns 2 values" */ ()
    (a, b) = f2()
    (a, b, c) = f2 /* ERROR "assignment mismatch: 3 variables but f2 returns 2 values" */ ()
    (a, b, c) = f3()
    (a, b) = f3 /* ERROR "assignment mismatch: 2 variables but f3 returns 3 values" */ ()

    (a, b, c) = ch.receive() /* ERROR "assignment mismatch: 3 variables but 1 value" */

    return /* ERROR "not enough return values\n\thave ()\n\twant (int, int)" */
    return 1 /* ERROR "not enough return values\n\thave (number)\n\twant (int, int)" */
    return (1, 2)
    return (1, 2, 3 /* ERROR "too many return values\n\thave (number, number, number)\n\twant (int, int)" */)
}

function assignments1() {
    let (mutable b, mutable i, mutable f, mutable c, mutable s) = (false, 1, 1.0, 1i, "foo")
    b = i /* ERRORx `cannot use .* in assignment` */
    i = f /* ERRORx `cannot use .* in assignment` */
    f = c /* ERRORx `cannot use .* in assignment` */
    c = s /* ERRORx `cannot use .* in assignment` */
    s = b /* ERRORx `cannot use .* in assignment` */

    let (mutable v0, mutable v1, mutable v2) = (1 /* ERROR "assignment mismatch" */, 2, 3, 4)
    (_, _, _) = (v0, v1, v2)

    b = true

    i += 1
    i /* ERROR "mismatched types int and untyped string" */+= "foo"

    f -= 1
    f /= 0
    f = (0 as float32)/0 /* ERROR "division by zero" */
    f /* ERROR "mismatched types float64 and untyped string" */-= "foo"

    c *= 1
    c /= 0

    s += "bar"
    s /* ERROR "mismatched types string and untyped int" */+= 1

    let mutable u64: uint64 = 0
    u64 += 1<<u64

    undefined /* ERROR "undefined" */ = 991

    // test cases for issue 5800
    let _: integer = nil /* ERROR "cannot use nil as int value in variable declaration" */
    let _: [integer; 10] = nil /* ERROR "cannot use nil as [10]int value in variable declaration" */
    let _: [byte] = nil
    let _: struct {} = nil /* ERROR "cannot use nil as struct{} value in variable declaration" */
    let _: () -> unit = nil
    let _: {integer: string} = nil
    let _: Channel<integer> = nil

    // test cases for issue 5500
    _ = function() -> (integer, boolean) {
        let mutable m: {integer: integer} = nil
        return m /* ERROR "not enough return values" */ [0]
    }

    let mutable g = function(_: integer, _: boolean) {
    }
    let mutable m: {integer: integer} = nil
    g(m[0]) /* ERROR "not enough arguments" */

    // assignments to _
    _ = nil /* ERROR "use of untyped nil" */
    _ = 1  << /* ERROR "constant shift overflow" */ 1000
    (_) = 0
}

function assignments2() {
    newtype mybool = boolean
    let mutable m: {string: [boolean]} = nil
    let mutable s: [boolean] = nil
    let mutable b: boolean = false
    let mutable d: mybool = false
    _ = s
    _ = b
    _ = d

    // assignments to map index expressions are ok
    (s, b) = m["foo"]
    (_, d) = m["bar"]
    m["foo"] = nil
    m["foo"] = (nil /* ERROR "assignment mismatch: 1 variable but 2 values" */, false)
    _ = append(m["foo"])
    _ = append(m["foo"], true)

    let mutable c: Channel<integer> = nil
    (_, b) = c.receive()
    (_, d) = c.receive()
    c.receive() /* ERROR "cannot assign" */ = 0
    c.receive() = (0 /* ERROR "assignment mismatch: 1 variable but 2 values" */, false)

    let mutable x: any = nil
    (_, b) = assert_as<integer>(x)
    assert_as<integer>(x /* ERROR "cannot assign" */) = 0
    assert_as<integer>(x) = (0 /* ERROR "assignment mismatch: 1 variable but 2 values" */, false)

    assignments2 /* ERROR "used as value" */ () = nil
    integer /* ERROR "not an expression" */ = 0
}

function issue6487() {
    struct S {
        x: integer,
    }
    _ = &S /* ERROR "cannot take address" */ {}.x
    _ = &( /* ERROR "cannot take address" */ S {}.x)
    _ = (&S {}).x
    S /* ERROR "cannot assign" */ {}.x = 0
    (&S {}).x = 0

    newtype M = {string: S}
    let mutable m: M = nil
    m /* ERROR "cannot assign to struct field" */ ["foo"].x = 0
    _ = &( /* ERROR "cannot take address" */ m["foo"].x)
    _ = &m /* ERROR "cannot take address" */ ["foo"].x
}

function issue6766a() {
    let (mutable a, mutable a /* ERROR "a repeated on left side of :=" */) = (1, 2)
    _ = a
    let (mutable a, mutable b, mutable b /* ERROR "b repeated on left side of :=" */) = (1, 2, 3)
    _ = b
    let (mutable c, mutable c /* ERROR "c repeated on left side of :=" */, mutable b) = (1, 2, 3)
    _ = c
    let (mutable a, mutable b) = /* ERROR "no new variables" */ (1, 2)
}

function shortVarDecls1() {
    const c = 0
    newtype d = integer
    let (mutable a, mutable b, c /* ERROR "cannot assign" */, d /* ERROR "cannot assign" */) = (1, "zwei", 3.0, 4)
    let _: integer = a // a is of type int
    let _: string = b // b is of type string
}

function incdecs() {
    const c = 3.14
    c /* ERROR "cannot assign" */ += 1
    let mutable s = "foo"
    s /* ERROR "invalid operation" */ -= 1
    3.14 /* ERROR "cannot assign" */ += 1
    let mutable x: integer = 0
    let mutable y: float32 = 0.0
    let mutable z: complex128 = 0
    x += 1
    y -= 1
    z += 1
}

function sends() {
    let mutable ch: Channel<integer> = nil
    let mutable rch: Channel<out integer> = nil
    let mutable x: integer = 0
    x.send( /* ERROR "cannot send" */ x)
    rch.send( /* ERROR "cannot send" */ x)
    ch.send("foo" /* ERRORx `cannot use .* in send` */)
    ch.send(x)
}

function selects() {
    wait race {
    }
    let mutable ch: Channel<integer> = nil
    let mutable sc: Channel<in boolean> = nil
    wait race {
        ch.receive() => {
        }
        (ch.receive()) => {
        }
        let t = ch.receive() => {
            _ = t
        }
        let t = (ch.receive()) => {
            _ = t
        }
        let (t, ok) = ch.receive() => {
            (_, _) = (t, ok)
        }
        let (t, ok) = (ch.receive()) => {
            (_, _) = (t, ok)
        }
        sc.receive() /* ERROR "cannot receive from send-only channel" */ => {
        }
    }
    wait race {
        _ => {
        }
        _ /* ERROR "multiple defaults" */ => {
        }
    }
    wait race {
        let (a, b) = ch.receive() => {
            (_, b) = (a, b)
        }
        x /* ERROR "send or receive" */ => {
        }
        let a /* ERROR "send or receive" */ = ch => {
        }
    }

    // test for issue 9570: ch2 in second case falsely resolved to
    // ch2 declared in body of first case
    let mutable ch1 = Channel<integer>::new()
    let mutable ch2 = Channel<integer>::new()
    wait race {
        ch1.receive() => {
            let mutable ch2 /* ERROR "declared and not used: ch2" */ : Channel<boolean> = nil
        }
        let i = ch2.receive() => {
            print(i + 1)
        }
    }
}

function gos() {
    concurrently { 1 }; /* ERROR "must be function call" */
    concurrently { 0 as integer /* ERROR "go requires function call, not conversion" */ }
    concurrently { ( /* ERROR "expression in go must not be parenthesized" */ gos()) }
    concurrently { gos() }
    let mutable c: Channel<integer> = nil
    concurrently { close(c) }
    concurrently { len /* ERROR "go discards result" */ (c) }
}

function defers() {
    defer 1; /* ERROR "must be function call" */
    defer 0 as integer /* ERROR "defer requires function call, not conversion" */
    defer ( /* ERROR "expression in defer must not be parenthesized" */ defers())
    defer defers()
    let mutable c: Channel<integer> = nil
    defer close(c)
    defer len /* ERROR "defer discards result" */ (c)
}

function breaks() {
    let mutable x: integer = 0
    let mutable y: integer = 0

    break /* ERROR "break" */
    {
        break /* ERROR "break" */
    }
    if x < y {
        break /* ERROR "break" */
    }

    when x is {
        0 => {
            break
        }
        1 => {
            if x == y {
                break
            }
        }
        _ => {
            break
            break
        }
    }

    let mutable z: any = nil
    when z is type {
        integer => {
            break
        }
    }

    loop {
        break
    }

    let mutable a: [integer] = nil
    for _ in a {
        break
    }

    loop {
        if x == y {
            break
        }
    }

    let mutable ch: Channel<integer> = nil
    wait race {
        ch.receive() => {
            break
        }
    }

    wait race {
        ch.receive() => {
            if x == y {
                break
            }
        }
        _ => {
            break
        }
    }
}

function continues() {
    let mutable x: integer = 0
    let mutable y: integer = 0

    continue /* ERROR "continue" */
    {
        continue /* ERROR "continue" */
    }

    if x < y {
        continue /* ERROR "continue" */
    }

    when x is {
        0 => {
            continue /* ERROR "continue" */
        }
    }

    let mutable z: any = nil
    when z is type {
        integer => {
            continue /* ERROR "continue" */
        }
    }

    let mutable ch: Channel<integer> = nil
    wait race {
        ch.receive() => {
            continue /* ERROR "continue" */
        }
    }

    {
        let mutable i = 0
        while i < 10 {
            i += 1
            continue
            if x < y {
                continue
                break
            }
            when x is {
                y => {
                    continue
                }
                _ => {
                    break
                }
            }
            wait race {
                ch.receive() => {
                    continue
                }
            }
        }
    }

    let mutable a: [integer] = nil
    for _ in a {
        continue
        if x < y {
            continue
            break
        }
        when x is {
            y => {
                continue
            }
            _ => {
                break
            }
        }
        wait race {
            ch.receive() => {
                continue
            }
        }
    }
}

function returns0() {
    return
    return 0 /* ERROR "too many return values" */
}

function returns1(mutable x: float) -> (integer, &float) {
    return (0, &x)
    return /* ERROR "not enough return values" */
    return ("foo" /* ERRORx `cannot .* in return statement` */, x /* ERRORx `cannot use .* in return statement` */)
    return (0, &x, 1 /* ERROR "too many return values" */)
}

function returns2() -> (mutable a: integer, mutable b: integer) {
    return
    return (1, "foo" /* ERRORx `cannot use .* in return statement` */)
    return (1, 2, 3 /* ERROR "too many return values" */)
    {
        newtype a = integer
        return (1, 2)
        return /* ERROR "result parameter a not in scope at return" */
    }
}

function returns3() -> (mutable _: integer) {
    return
    {
        let _: integer = 0 // blank (_) identifiers never shadow since they are in no scope
        return
    }
}

function switches0() {
    let mutable x: integer = 0

    when x is {
    }

    when x is {
        _ => {
        }
        _ /* ERROR "multiple defaults" */ => {
        }
    }

    when {
        1  /* ERROR "cannot convert" */ => {
        }
    }

    let mutable true_ = "false"
    _ = true_
    // A tagless switch is equivalent to the bool
        // constant true, not the identifier 'true'.
    when {
        "false" /* ERROR "cannot convert" */ => {
        }
    }

    when (x as int32) is {
        1, 2 => {
        }
        x /* ERROR "invalid case x in switch on int32(x) (mismatched types int and int32)" */ => {
        }
    }

    when x is {
        1 /* ERROR "overflows" */ << 100 => {
        }
    }

    when x is {
        1 => {
        }
        1 /* ERROR "duplicate case" */ => {
        }
        ( /* ERROR "duplicate case" */ 1) => {
        }
        2, 3, 4 => {
        }
        5, 1 /* ERROR "duplicate case" */ => {
        }
    }

    when (x as uint64) is {
        (1 << 64) - 1 => {
        }
        1 /* ERROR "duplicate case" */ <<64 - 1 => {
        }
        2, 3, 4 => {
        }
        5, 1 /* ERROR "duplicate case" */ <<64 - 1 => {
        }
    }

    let mutable y32: float32 = 0.0
    when y32 is {
        1.1 => {
        }
        11 / 10 => { // integer division!
        }
        11. /* ERROR "duplicate case" */ /10 => {
        }
        2, 3.0, 4.1 => {
        }
        5.2, 1.10 /* ERROR "duplicate case" */ => {
        }
    }

    let mutable y64: float = 0.0
    when y64 is {
        1.1 => {
        }
        11 / 10 => { // integer division!
        }
        11. /* ERROR "duplicate case" */ /10 => {
        }
        2, 3.0, 4.1 => {
        }
        5.2, 1.10 /* ERROR "duplicate case" */ => {
        }
    }

    let mutable s: string = ""
    when s is {
        "foo" => {
        }
        "foo" /* ERROR "duplicate case" */ => {
        }
        "f" /* ERROR "duplicate case" */ + "oo" => {
        }
        "abc", "def", "ghi" => {
        }
        "jkl", "foo" /* ERROR "duplicate case" */ => {
        }
    }

    newtype T = integer
    newtype F = float
    newtype S = string
    newtype B = boolean
    let mutable i: any = nil
    when i is {
        nil => {
        }
        nil => { // no duplicate detection
        }
        (nil as (&integer)) => {
        }
        (nil as (&integer)) => { // do duplicate detection
        }
        1 => {
        }
        (1 as byte) => {
        }
        (1 as integer /* ERROR "duplicate case" */) => {
        }
        (1 as T) => {
        }
        1.0 => {
        }
        (1.0 as F) => {
        }
        (1.0 as F /* ERROR "duplicate case" */) => {
        }
        "hello" => {
        }
        ("hello" as S) => {
        }
        ("hello" as S /* ERROR "duplicate case" */) => {
        }
        1 == 1, (false as B) => {
        }
        false, ((2 == 2) as B) => {
        }
    }

    // switch on array
    let mutable a: [integer; 3] = ([integer; 3])::zero()
    when a is {
        ([integer; 3]) { 1, 2, 3 } => {
        }
        ([integer; 3]) { 1, 2, 3 } => { // no duplicate detection
        }
        ([ /* ERROR "mismatched types" */ integer; 4]) { 4, 5, 6 } => {
        }
    }

    // switch on channel
    let mutable c1: Channel<integer> = nil
    let mutable c2: Channel<integer> = nil
    when c1 is {
        nil => {
        }
        c1 => {
        }
        c2 => {
        }
        c1, c2 => { // no duplicate detection
        }
    }
}

function switches1() {
    fallthrough /* ERROR "fallthrough statement out of place" */

    let mutable x: integer = 0
    when x is {
        0 => {
            fallthrough /* ERROR "fallthrough statement out of place" */
            break
        }
        1 => {
            fallthrough
        }
        2 => {
            fallthrough; ; ; // trailing empty statements are ok
        }
        3 => {
        }
        _ => {
            fallthrough; ;
        }
        4 => {
            fallthrough /* ERROR "cannot fallthrough final case in switch" */
        }
    }

    let mutable y: any = nil
    when y is type {
        integer => {
            fallthrough /* ERROR "cannot fallthrough in type switch" */ ; ; ;
        }
        _ => {
        }
    }

    when x is {
        0 => {
            if x == 0 {
                fallthrough /* ERROR "fallthrough statement out of place" */
            }
        }
    }

    when x is {
        0 => {
            jump l1
            label l1: fallthrough; ;
        }
        1 => {
            jump l2
            jump l3
            jump l4
            label l2: label l3: label l4: fallthrough
        }
        _ => {
        }
    }

    when x is {
        0 => {
            jump l5
            label l5: fallthrough
        }
        _ => {
            jump l6
            jump l7
            jump l8
            label l6: label l7: label l8: fallthrough /* ERROR "cannot fallthrough final case in switch" */
        }
    }

    when x is {
        0 => {
            fallthrough; ;
        }
        1 => {
            {
                fallthrough /* ERROR "fallthrough statement out of place" */
            }
        }
        2 => {
            fallthrough
        }
        3 => {
            fallthrough /* ERROR "fallthrough statement out of place" */
            { /* empty block is not an empty statement */ }; ;
        }
        _ => {
            fallthrough /* ERROR "cannot fallthrough final case in switch" */
        }
    }

    when x is {
        0 => {
            {
                fallthrough /* ERROR "fallthrough statement out of place" */
            }
        }
    }
}

function switches2() {
    // untyped nil is not permitted as switch expression
    when nil /* ERROR "use of untyped nil" */ is {
        1, 2, "foo" => { // don't report additional errors here
        }
    }

    // untyped constants are converted to default types
    when 1<<63 - 1 is {
    }
    when 1 /* ERRORx `cannot use .* as int value.*\(overflows\)` */ << 63 is {
    }
    let mutable x: integer = 0
    when 1.0 is {
        1.0, 2.0, x /* ERROR "mismatched types int and float64" */ => {
        }
    }
    when x is {
        1.0 => {
        }
    }

    // untyped bools become of type bool
    newtype B = boolean
    let mutable b: B = true
    when x == x is {
        b /* ERROR "mismatched types B and bool" */ => {
        }
    }
    when {
        b /* ERROR "mismatched types B and bool" */ => {
        }
    }
}

function issue11667() {
    when 9223372036854775808 /* ERRORx `cannot use .* as int value.*\(overflows\)` */ is {
    }
    when 9223372036854775808 /* ERRORx `cannot use .* as int value.*\(overflows\)` */ is {
        9223372036854775808 => {
        }
    }
    let mutable x: integer = 0
    when x is {
        9223372036854775808 /* ERROR "overflows int" */ => {
        }
    }
    let mutable y: float = 0.0
    when y is {
        9223372036854775808 => {
        }
    }
}

function issue11687() {
    let mutable f = function() -> (mutable _: integer, mutable _: integer) {
        return
    }
    when f /* ERROR "multiple-value f" */ () is {
    }
    let mutable x: integer = 0
    when f /* ERROR "multiple-value f" */ () is {
        x => {
        }
    }
    when x is {
        f /* ERROR "multiple-value f" */ () => {
        }
    }
}

export interface I {
    private function m()
}

export interface I2 {
    private function m(integer)
}

export struct T {
}

export struct T1 {
}

export struct T2 {
}

function (mutable self_recv: T).m() {
}

function (mutable self_recv: T2).m(_: integer) {
}

function typeswitches() {
    let mutable i: integer = 0
    let mutable x: any = nil

    when x is {
    }
    when (x /* ERROR "outside type switch" */ .type) is {
    }

    when x is {
        _ => {
        }
        _ /* ERROR "multiple defaults" */ => {
        }
    }

    when x /* ERROR "declared and not used" */ is {
    }
    when _ /* ERROR "no new variable on left side of :=" */ is {
    }

    when x is type {
        integer as x => {
            let mutable y: integer = x
            _ = y
        }
    }

    when i /* ERROR "x declared and not used" */ /* ERROR "not an interface" */ is {
    }

    when x is type {
        nil as t => {
            let mutable v: boolean = t /* ERRORx `cannot use .* in variable declaration` */
            _ = v
        }
        integer as t => {
            let mutable v: integer = t
            _ = v
        }
        float32, complex64 as t => {
            let mutable v: float32 = t /* ERRORx `cannot use .* in variable declaration` */
            _ = v
        }
        _ => {
            let mutable t = x
            let mutable v: float32 = t /* ERRORx `cannot use .* in variable declaration` */
            _ = v
        }
    }

    let mutable t: I = nil
    when t is {
        T => {
        }
        T1 /* ERROR "missing method m" */ => {
        }
        T2 /* ERROR "wrong type for method m" */ => {
        }
        I2 /* STRICT "wrong type for method m" */ => { // only an error in strict mode (issue 8561)
        }
    }


    {
        let mutable x = 1
        let mutable v = 2
        when v /* ERROR "v (variable of type int) is not an interface" */ is {
            integer => {
                println(x)
                println(x / 0 /* ERROR "invalid operation: division by zero" */)
            }
            1 /* ERROR "1 is not a type" */ => {
            }
        }
    }
}

// Test that each case clause uses the correct type of the variable
// declared by the type switch (issue 5504).
function typeswitch0() {
    when (nil as any) is type {
        integer as y => {
            function() -> integer {
                return y + 0
            }()
        }
        float32 as y => {
            function() -> float32 {
                return y
            }()
        }
    }
}

// Test correct scope setup.
// (no redeclaration errors expected in the type switch)
function typeswitch1() {
    let mutable t: I = nil
    {
        let mutable t = t
        when t is type {
            nil as t => {
                let _: I = t
            }
            T as t => {
                let _: T = t
            }
            _ => {
                let mutable t = t
                let _: I = t
            }
        }
    }
}

// Test correct typeswitch against interface types.
export interface A {
    private function a()
}

export interface B {
    private function b()
}

export interface C {
    private function a(integer)
}

function typeswitch2() {
    when (nil as A) is {
        A => {
        }
        B => {
        }
        C /* STRICT "cannot have dynamic type" */ => { // only an error in strict mode (issue 8561)
        }
    }
}

function typeswitch3(mutable x: any) {
    when x is type {
        integer => {
        }
        float => {
        }
        integer /* ERROR "duplicate case" */ => {
        }
    }

    when x is type {
        nil => {
        }
        integer => {
        }
        nil /* ERROR "duplicate case" */, nil /* ERROR "duplicate case" */ => {
        }
    }

    newtype F = (integer) -> unit
    when x is type {
        nil => {
        }
        integer, (integer) -> unit => {
        }
        float32, ( /* ERROR "duplicate case" */ x: integer) -> unit => {
        }
        F => {
        }
    }
}

function fors1() {
    loop {
    }
    let mutable i: string = ""
    _ = i
    {
        let mutable i = 0
        while i < 10 {
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < 10 {
            i += 1
            let j /* ERROR "cannot declare" */ = 0; _ = j
        }
    }
}

function rangeloops1() {
    let mutable a: [float32; 10] = ([float32; 10])::zero()
    let mutable b: [string] = nil
    let mutable p: &[complex128; 10] = nil
    let mutable pp: &&[complex128; 10] = nil
    let mutable s: string = ""
    let mutable m: {integer: boolean} = nil
    let mutable c: Channel<integer> = nil
    let mutable sc: Channel<in integer> = nil
    let mutable rc: Channel<out integer> = nil
    let mutable xs: struct {} = struct {} {}

    for _ in xs /* ERROR "cannot range over" */ {
    }
    for _ in xs /* ERROR "cannot range over" */ {
    }
    for i in xs /* ERROR "cannot range over" */ {
        _ = i
    }

    for _ in a {
    }
    for i in 0..<a.length() {
        let mutable ii: integer = 0
        ii = i
        _ = ii
    }
    for (i, x) in a {
        let mutable ii: integer = 0
        ii = i
        _ = ii
        let mutable xx: float = 0.0
        xx = x /* ERRORx `cannot use .* in assignment` */
        _ = xx
    }
    let mutable ii: integer = 0
    let mutable xx: float32 = 0.0
    for (_key, _value) in a {
        ii = _key
        xx = _value
    }
    (_, _) = (ii, xx)

    for _ in b {
    }
    for i in 0..<b.length() {
        let mutable ii: integer = 0
        ii = i
        _ = ii
    }
    for (i, x) in b {
        let mutable ii: integer = 0
        ii = i
        _ = ii
        let mutable xx: string = ""
        xx = x
        _ = xx
    }

    for _ in s {
    }
    for i in 0..<s.length() {
        let mutable ii: integer = 0
        ii = i
        _ = ii
    }
    for (i, x) in s {
        let mutable ii: integer = 0
        ii = i
        _ = ii
        let mutable xx: character = 0
        xx = x
        _ = xx
    }

    for _ in p {
    }
    for (_, x) in p {
        let mutable xx: complex128 = 0
        xx = x
        _ = xx
    }

    for _ in pp /* ERROR "cannot range over" */ {
    }
    for (_, x) in pp /* ERROR "cannot range over" */ {
    }

    for _ in m.keys() {
    }
    for k in m.keys() {
        let mutable kk: int32 = 0
        kk = k /* ERRORx `cannot use .* in assignment` */
        _ = kk
    }
    for (k, v) in m {
        let mutable kk: integer = 0
        kk = k
        _ = kk
        if v {
        }
    }

    for _ in c {
    }
    for (_, _ /* ERROR "only one iteration variable" */) in c {
    }
    for e in c {
        let mutable ee: integer = 0
        ee = e
        _ = ee
    }
    for _ in sc /* ERROR "cannot range over" */ {
    }
    for _ in rc {
    }

    // constant strings
    const cs = "foo"
    for _ in cs {
    }
    for _ in "" {
    }
    for (i, x) in cs {
        (_, _) = (i, x)
    }
    for (i, x) in "" {
        let mutable ii: integer = 0
        ii = i
        _ = ii
        let mutable xx: character = 0
        xx = x
        _ = xx
    }
}

function rangeloops2() {
    newtype I = integer
    newtype R = character

    let mutable a: [integer; 10] = ([integer; 10])::zero()
    let mutable i: I = 0
    _ = i
    for (_key, _) in a {
        i /* ERRORx `cannot use .* in assignment` */ = _key
    }
    for (_key, _) in &a {
        i /* ERRORx `cannot use .* in assignment` */ = _key
    }
    for (_key, _) in a[..] {
        i /* ERRORx `cannot use .* in assignment` */ = _key
    }

    let mutable s: string = ""
    let mutable r: R = 0
    _ = r
    for (_key, _) in s {
        i /* ERRORx `cannot use .* in assignment` */ = _key
    }
    for (_key, _) in "foo" {
        i /* ERRORx `cannot use .* in assignment` */ = _key
    }
    for (_, _value) in s {
        r /* ERRORx `cannot use .* in assignment` */ = _value
    }
    for (_, _value) in "foo" {
        r /* ERRORx `cannot use .* in assignment` */ = _value
    }
}

function issue6766b() {
    for _ in /* ERROR "no new variables" */ "" {
    }
    for (a, a /* ERROR "redeclared" */) in "" {
        _ = a
    }
    let mutable a: integer = 0
    _ = a
    for (a, a /* ERROR "redeclared" */) in ([integer]) { 1, 2, 3 } {
        _ = a
    }
}

// Test that despite errors in the range clause,
// the loop body is still type-checked (and thus
// errors reported).
function issue10148() {
    for y /* ERROR "declared and not used" */ in "" {
        _ = "" /* ERROR "mismatched types untyped string and untyped int" */ + 1
    }
    for _ in 1.5 /* ERROR "cannot range over 1.5 (untyped float constant)" */ {
        _ = "" /* ERROR "mismatched types untyped string and untyped int" */ + 1
    }
    for y in 1.5 /* ERROR "cannot range over 1.5 (untyped float constant)" */ {
        _ = "" /* ERROR "mismatched types untyped string and untyped int" */ + 1
    }
}

function labels0() {
    jump l0
    jump l1
    label l0:
    label l1:
    label l1 /* ERROR "already declared" */ :
    if true {
        jump l2
        label l2:
        label l0 /* ERROR "already declared" */ :
    }
    _ = function() {
        jump l0
        jump l1
        jump l2
        label l0:
        label l1:
        label l2:
    }
}

function expression_statements(mutable ch: Channel<integer>) {
    expression_statements(ch)
    ch.receive()
    println()

    0 /* ERROR "not used" */
    1 /* ERROR "not used" */ +2
    cap /* ERROR "not used" */ (ch)
    println /* ERROR "must be called" */
}
