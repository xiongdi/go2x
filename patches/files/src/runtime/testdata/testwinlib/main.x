//x:build windows && cx
// +build windows,cx

module main

import "C" as c

// CallMeBack call backs C code.
//
//export CallMeBack
export function call_me_back(mutable callback: C::CallmeBackFunc) {
    C::bridge_callback(callback)
}

// Dummy is called by the C code before registering the exception/continue handlers simulating a debugger.
// This makes sure that the Go runtime's lastcontinuehandler is reached before the C continue handler and thus,
// validate that it does not crash the program before another handler could take an action.
// The idea here is to reproduce what happens when you attach a debugger to a running program.
// It also simulate the behavior of the .Net debugger, which register its exception/continue handlers lazily.
//
//export Dummy
export function dummy() -> integer {
    return 42
}

function main() {
}
