/*
Copyright 2013 Google Inc.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

     http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

module groupcache

import context
import errors
import flag
import log
import net
import net.http
import os
import os.exec
import strconv
import strings
import sync
import testing
import time

let peer_addrs = flag::string_val("test_peer_addrs", "", "Comma-separated list of peer addresses; used by TestHTTPPool")
let peer_index = flag::int_val("test_peer_index", -1, "Index of which peer this child is; used by TestHTTPPool")
let peer_child = flag::bool_val("test_peer_child", false, "True if running as a child process; used by TestHTTPPool")

export function test_http_pool(t: &testing::T) {
    if *peer_child {
        be_child_for_test_http_pool()
        os::exit(0)
    }
    const N_CHILD = 4
    const N_GETS = 100
    let mutable child_addr: [string] = nil
    {
        let mutable i = 0
        while i < N_CHILD {
            child_addr = child_addr.appending(pick_free_addr(t))
            i += 1
        }
    }
    let mutable cmds: [&exec::Cmd] = nil
    let wg: sync::WaitGroup = sync::WaitGroup {}
    {
        let mutable i_1 = 0
        while i_1 < N_CHILD {
            let cmd = exec::command(os::args[0], "--test.run=test_http_pool", "--test_peer_child", "--test_peer_addrs=" + strings::join(child_addr, ","), "--test_peer_index=" + strconv::itoa(i_1))
            cmds = cmds.appending(cmd)
            wg.add(1)
            {
                let err = cmd.start()
                if err != nil {
                    t.fatal("failed to start child process: ", err)
                }
            }
            concurrently { await_addr_ready(t, child_addr[i_1], &wg) }
            i_1 += 1
        }
    }
    defer function() {
        {
            let mutable i_2 = 0
            while i_2 < N_CHILD {
                if cmds[i_2].process != nil {
                    cmds[i_2].process.kill()
                }
                i_2 += 1
            }
        }
    }()
    wg.wait()
    let p = new_http_pool("should-be-ignored")
    p.set(addr_to_url(child_addr)...)
    let getter = (function(ctx: context::Context, key: string, dest: Sink) -> Error {
        return errors::new("parent getter called; something's wrong")
    } as GetterFunc)
    let g = new_group("httpPoolTest", 1 << 20, getter)
    for key_1 in test_keys(N_GETS) {
        let value: string = ""
        {
            let err_1 = g.get(context::todo(), key_1, string_sink(&value))
            if err_1 != nil {
                t.fatal(err_1)
            }
        }
        {
            let suffix = ":" + key_1
            if not strings::has_suffix(value, suffix) {
                t.errorf("Get(%q) = %q, want value ending in %q", key_1, value, suffix)
            }
        }
        t.logf("Get key=%q, value=%q (peer:key)", key_1, value)
    }
}

function test_keys(n: integer) -> [string] {
    let mutable keys: [string] = nil
    keys = ([string])::with_length(n)
    for i in 0..<keys.length() {
        keys[i] = strconv::itoa(i)
    }
    return keys
}

function be_child_for_test_http_pool() {
    let addrs = strings::split(*peer_addrs, ",")
    let p = new_http_pool("http://" + addrs[*peer_index])
    p.set(addr_to_url(addrs)...)
    let getter = (function(ctx: context::Context, key: string, dest: Sink) -> Error {
        dest.set_string(strconv::itoa(*peer_index) + ":" + key)
        return nil
    } as GetterFunc)
    new_group("httpPoolTest", 1 << 20, getter)
    log::fatal(http::listen_and_serve(addrs[*peer_index], p))
}

// This is racy. Another process could swoop in and steal the port between the
// call to this function and the next listen call. Should be okay though.
// The proper way would be to pass the l.File() as ExtraFiles to the child
// process, and then close your copy once the child starts.
function pick_free_addr(t: &testing::T) -> string {
    let (l, err) = net::listen("tcp", "127.0.0.1:0")
    if err != nil {
        t.fatal(err)
    }
    defer l.close()
    return l.addr().string()
}

function addr_to_url(addr: [string]) -> [string] {
    let mutable url = ([string])::with_length(addr.length())
    for i in 0..<addr.length() {
        url[i] = "http://" + addr[i]
    }
    return url
}

function await_addr_ready(t: &testing::T, addr: string, wg: &sync::WaitGroup) {
    defer wg.done()
    const MAX = 1 * time::SECOND
    let mutable tries = 0
    loop {
        tries += 1
        let (c, err) = net::dial("tcp", addr)
        if err == nil {
            c.close()
            return
        }
        let mutable delay = (tries as time::Duration) * 25 * time::MILLISECOND
        if delay > MAX {
            delay = MAX
        }
        time::sleep(delay)
    }
}
