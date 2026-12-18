// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/escape/leaks.x
module escape

import cmd.compile.internal.base
import math
import strings

// A leaks represents a set of assignment flows from a parameter to
// the heap, mutator, callee, or to any of its function's (first
// numEscResults) result parameters.
newtype Leaks = [uint8; 8]

const LEAK_HEAP = 0

const LEAK_MUTATOR = 1

const LEAK_CALLEE = 2

const LEAK_RESULT0 = 3

const NUM_ESC_RESULTS = 8 - LEAK_RESULT0

// Leaks.heap returns the minimum deref count of any assignment flow from l
// to the heap. If no such flows exist, Heap returns -1.
export function (l: Leaks).heap() -> integer {
    return l.get(LEAK_HEAP)
}

// Leaks.mutator returns the minimum deref count of any assignment flow from
// l to the pointer operand of an indirect assignment statement. If no
// such flows exist, Mutator returns -1.
export function (l: Leaks).mutator() -> integer {
    return l.get(LEAK_MUTATOR)
}

// Leaks.callee returns the minimum deref count of any assignment flow from
// l to the callee operand of call expression. If no such flows exist,
// Callee returns -1.
export function (l: Leaks).callee() -> integer {
    return l.get(LEAK_CALLEE)
}

// Leaks.result returns the minimum deref count of any assignment flow from
// l to its function's i'th result parameter. If no such flows exist,
// Result returns -1.
export function (l: Leaks).result(i: integer) -> integer {
    return l.get(LEAK_RESULT0 + i)
}

// Leaks.add_heap adds an assignment flow from l to the heap.
export function (mutable l: &Leaks).add_heap(derefs: integer) {
    l.add(LEAK_HEAP, derefs)
}

// Leaks.add_mutator adds a flow from l to the mutator (i.e., a pointer
// operand of an indirect assignment statement).
export function (mutable l: &Leaks).add_mutator(derefs: integer) {
    l.add(LEAK_MUTATOR, derefs)
}

// Leaks.add_callee adds an assignment flow from l to the callee operand of a
// call expression.
export function (mutable l: &Leaks).add_callee(derefs: integer) {
    l.add(LEAK_CALLEE, derefs)
}

// Leaks.add_result adds an assignment flow from l to its function's i'th
// result parameter.
export function (mutable l: &Leaks).add_result(i: integer, derefs: integer) {
    l.add(LEAK_RESULT0 + i, derefs)
}

function (l: Leaks).get(i: integer) -> integer {
    return (l[i] as integer) - 1
}

function (mutable l: &Leaks).add(i: integer, derefs: integer) {
    {
        let old = l.get(i)
        if old < 0 or derefs < old {
            l.set(i, derefs)
        }
    }
}

function (mutable l: &Leaks).set(i: integer, derefs: integer) {
    let mutable v = derefs + 1
    if v < 0 {
        base::fatalf("invalid derefs count: %v", derefs)
    }
    if v > math::MAX_UINT8 {
        v = math::MAX_UINT8
    }
    l[i] = v as uint8
}

// Leaks.optimize removes result flow paths that are equal in length or
// longer than the shortest heap flow path.
export function (mutable l: &Leaks).optimize() {
    {
        let x = l.heap()
        if x >= 0 {
            {
                let mutable i = 1
                while i < (*l).length() {
                    if l.get(i) >= x {
                        l.set(i, -1)
                    }
                    i += 1
                }
            }
        }
    }
}

let mutable leak_tag_cache = ({Leaks: string})::new()

// Leaks.encode converts l into a binary string for export data.
export function (l: Leaks).encode() -> string {
    if l.heap() == 0 {
        return ""
    }
    {
        let (s, ok) = leak_tag_cache[l]
        if ok {
            return s
        }
    }
    let mutable n = l.length()
    while n > 0 and l[n - 1] == 0 {
        n -= 1
    }
    let s = "esc:" + (l[..<n] as string)
    leak_tag_cache[l] = s
    return s
}

// parse_leaks_inner parses a binary string representing a leaks.
function parse_leaks_inner(s: string) -> Leaks {
    let mutable l: Leaks = Leaks::zero()
    if not strings::has_prefix(s, "esc:") {
        l.add_heap(0)
        return l
    }
    l[..].copy_from(s[4..])
    return l
}

export function parse_leaks(s: string) -> Leaks {
    return parse_leaks_inner(s)
}

// Leaks.any reports whether the value flows anywhere at all.
export function (l: Leaks).any() -> boolean {
    if l.heap() >= 0 or l.mutator() >= 0 or l.callee() >= 0 {
        return true
    }
    for i in 0..<NUM_ESC_RESULTS {
        if l.result(i) >= 0 {
            return true
        }
    }
    return false
}
