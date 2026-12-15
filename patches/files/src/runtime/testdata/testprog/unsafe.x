module main

import unsafe

function init() {
    register("panicOnNilAndEleSizeIsZero", panic_on_nil_and_ele_size_is_zero)
}

function panic_on_nil_and_ele_size_is_zero() {
    let mutable p: &struct {} = nil
    _ = unsafe::slice(p, 5)
}
