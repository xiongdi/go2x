// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Package str provides string manipulation utilities.

// X 0.0.3 — src/cmd/go/internal/str/str.x
module str

import fmt
import strings
import unicode
import unicode.utf8

// string_list flattens its arguments into a single []string.
// Each argument in args must have type string or []string.
export function string_list(args: [any]...) -> [string] {
    let mutable x: [string] = nil
    for arg in args {
        {
            let arg = arg
            when arg is type {
                [string] as arg => {
                    x = x.extend(arg)
                }
                string as arg => {
                    x = x.appending(arg)
                }
                _ => {
                    panic("stringList: invalid argument of type " + fmt::sprintf("%T", arg))
                }
            }
        }
    }
    return x
}

// to_fold returns a string with the property that
// strings.EqualFold(s, t) iff ToFold(s) == ToFold(t)
// This lets us test a large set of strings for fold-equivalent
// duplicates without making a quadratic number of calls
// to EqualFold. Note that strings.ToUpper and strings.ToLower
// do not have the desired property in some corner cases.
export function to_fold(s: string) -> string {
    {
        let mutable i = 0
        while i < s.length() {
            let c = s[i]
            if c >= utf8::RUNE_SELF or ('A' <= c and c <= 'Z') {
                return to_fold_slow(s)
            }
            i += 1
        }
    }
    return s
}

function to_fold_slow(s: string) -> string {
    let mutable b = strings::Builder {}
    for r in s {
        loop {
            let r0 = r
            r = unicode::simple_fold(r0)
            if r <= r0 {
                break
            }
        }
        if 'A' <= r and r <= 'Z' {
            r += 'a' - 'A'
        }
        b.write_rune(r)
    }
    return b.string()
}

// fold_dup reports a pair of strings from the list that are
// equal according to strings.EqualFold.
// It returns "", "" if there are no such strings.
export function fold_dup(list: [string]) -> (string, string) {
    let mutable clash = ({string: string})::new()
    for s in list {
        let fold = to_fold(s)
        {
            let mutable t = clash[fold]
            if t != "" {
                if s > t {
                    (s, t) = (t, s)
                }
                return (s, t)
            }
        }
        clash[fold] = s
    }
    return ("", "")
}

// uniq removes consecutive duplicate strings from ss.
export function uniq(mutable ss: &[string]) {
    if (*ss).length() <= 1 {
        return
    }
    let mutable uniq = (*ss)[..<1]
    for s in *ss {
        if s != uniq[uniq.length() - 1] {
            uniq = uniq.appending(s)
        }
    }
    *ss = uniq
}
