//x:build windows
// +build windows

module main

import "C" as c

//export Dummy
export function dummy() -> integer {
    return 42
}

function main() {
}
