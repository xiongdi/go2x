module main

import os
import syscall

function main() {
    let mutable dll = syscall::must_load_dll("veh.dll")
    let mutable raise_no_except = dll.must_find_proc("RaiseNoExcept")
    let mutable thread_raise_no_except = dll.must_find_proc("ThreadRaiseNoExcept")
    let mutable thread = (os::args.length() > 1) and (os::args[1] == "thread")
    if not thread {
        raise_no_except.call()
    } else {
        thread_raise_no_except.call()
    }
}
