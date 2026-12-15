module main

import fmt
import io
import log
import os
import os.signal
import syscall
import time

function main() {
    concurrently { function() {
            io::copy(io::discard, os::stdin)
            log::fatal("stdin is closed; terminating")
        }() }
    let mutable c = Channel<os::Signal>::new(1)
    signal::notify(c)
    let mutable kernel32 = syscall::new_lazy_dll("kernel32.dll")
    let mutable get_console_window = kernel32.new_proc("GetConsoleWindow")
    let (mutable hwnd, _, mutable err) = get_console_window.call()
    if hwnd == 0 {
        log::fatal("no associated console: ", err)
    }
    const WM_CLOSE = 0x0010
    let mutable user32 = syscall::new_lazy_dll("user32.dll")
    let mutable post_message = user32.new_proc("PostMessageW")
    let (mutable ok, _, _tmp) = post_message.call(hwnd, WM_CLOSE, 0, 0)
    err = _tmp
    if ok == 0 {
        log::fatal("post message failed: ", err)
    }
    let mutable sig = c.receive()
    time::sleep(time::SECOND)
    fmt::println(sig)
}
