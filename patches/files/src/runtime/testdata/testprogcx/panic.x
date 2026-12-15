module main

import "C" as c

function init() {
    register("PanicCallback", panic_callback)
}

//export panic_callback
function panic_callback_1() {
    let mutable i: &integer = nil
    *i = 42
}

export function panic_callback() {
    C::call_callback()
}
