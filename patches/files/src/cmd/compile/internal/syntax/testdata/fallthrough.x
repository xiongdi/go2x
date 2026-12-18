// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module fallthroughs

function _() {
    let mutable x: integer = 0
    when x is {
        0 => {
            fallthrough
        }

        1 => {
            fallthrough // ERROR fallthrough statement out of place
            {
            }
        }

        2 => {
            {
                fallthrough // ERROR fallthrough statement out of place
            }
        }

        3 => {
            loop {
                fallthrough // ERROR fallthrough statement out of place
            }
        }

        4 => {
            fallthrough // trailing empty statements are ok
            ;
            ;
        }

        5 => {
            fallthrough
        }

        _ => {
            fallthrough // ERROR cannot fallthrough final case in switch
        }
    }

    fallthrough // ERROR fallthrough statement out of place

    if true {
        fallthrough // ERROR fallthrough statement out of place
    }

    loop {
        fallthrough // ERROR fallthrough statement out of place
    }

    let mutable t: any = nil
    when t is type {
        integer => {
            fallthrough // ERROR cannot fallthrough in type switch
        }
    }
}
