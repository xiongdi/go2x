// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build faketime && !windows
// Faketime isn't currently supported on Windows. This would require
// modifying syscall.Write to call syscall.faketimeWrite,
// translating the Stdout and Stderr handles into FDs 1 and 2.
// (See CL 192739 PS 3.)

// X 0.0.3 — src/runtime/time_fake.x
module runtime

import unsafe

// faketime is the simulated time in nanoseconds since 1970 for the
// playground.
let faketime: int64 = 1257894000000000000

//x:linkname faketime_state runtime.faketimeState
let mutable faketime_state: struct { lock: Mutex_inner, lastfaketime: int64, lastfd: uintptr }

//x:linkname nanotime_inner runtime.nanotime
//x:nosplit
function nanotime_inner() -> int64 {
    return faketime
}

//x:linkname time_now time.now
function time_now() -> (int64, int32, int64) {
    return (faketime / 1e9, (faketime % 1e9) as int32, faketime)
}

// write_inner is like the Unix write system call.
// We have to avoid write barriers to avoid potential deadlock
// on write calls.
//x:nowritebarrierrec
function write_inner(fd: uintptr, p: unsafe::Pointer, n: int32) -> int32 {
    if not (fd == 1 or fd == 2) {
        return write1(fd, p, n)
    }
    lock_inner(&faketime_state.lock)
    let mutable t = faketime_state.lastfaketime
    if fd != faketime_state.lastfd {
        t += 1
        faketime_state.lastfd = fd
    }
    if faketime > t {
        t = faketime
    }
    faketime_state.lastfaketime = t
    let mutable buf: [byte; 4 + 8 + 4] = ([byte; 16])::zero()
    buf[2] = 'P'
    buf[3] = 'B'
    let tu = t as uint64
    buf[4] = (tu >> (7 * 8)) as byte
    buf[5] = (tu >> (6 * 8)) as byte
    buf[6] = (tu >> (5 * 8)) as byte
    buf[7] = (tu >> (4 * 8)) as byte
    buf[8] = (tu >> (3 * 8)) as byte
    buf[9] = (tu >> (2 * 8)) as byte
    buf[10] = (tu >> (1 * 8)) as byte
    buf[11] = (tu >> (0 * 8)) as byte
    let nu = n as uint32
    buf[12] = (nu >> (3 * 8)) as byte
    buf[13] = (nu >> (2 * 8)) as byte
    buf[14] = (nu >> (1 * 8)) as byte
    buf[15] = (nu >> (0 * 8)) as byte
    write1(fd, (&buf[0]) as unsafe::Pointer, buf.length() as int32)
    let res = write1(fd, p, n)
    unlock_inner(&faketime_state.lock)
    return res
}
