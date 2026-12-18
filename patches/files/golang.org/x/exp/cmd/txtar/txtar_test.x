// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main_test

import fmt
import os
import os.exec
import path.filepath
import runtime
import strings
import sync
import testing

const COMMENT = "This is a txtar archive.\n"

const TESTDATA = "This is a txtar archive.\n-- one.txt --\none\n-- dir/two.txt --\ntwo\n-- $SPECIAL_LOCATION/three.txt --\nthree\n"

let filelist = "\none.txt\ndir/two.txt\n$SPECIAL_LOCATION/three.txt\n"[1..]

export function test_main(m: &testing::M) {
    let code = m.run()
    txtar_bin.once.do(function() {
    })
    if txtar_bin.name != "" {
        os::remove(txtar_bin.name)
    }
    os::exit(code)
}

export function test_round_trip(t: &testing::T) {
    t.skip("test builds txtar with the Go tool from Go package sources unavailable in X tree")
    os::setenv("SPECIAL_LOCATION", "special")
    defer os::unsetenv("SPECIAL_LOCATION")
    let (parent_dir, err) = os::mkdir_temp("", "txtar")
    if err != nil {
        t.fatal(err)
    }
    defer os::remove_all(parent_dir)
    let dir = filepath::join(parent_dir, "dir")
    {
        let err_1 = os::mkdir(dir, 0755)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    {
        let (out, err_2) = txtar(t, dir, TESTDATA, "--list")
        if err_2 != nil {
            t.fatal(err_2)
        } else if out != filelist {
            t.fatalf("txtar --list: stdout:\n%s\nwant:\n%s", out, filelist)
        }
    }
    {
        let (entries, err_3) = os::read_dir(dir)
        if err_3 != nil {
            t.fatal(err_3)
        } else if entries.length() > 0 {
            t.fatalf("txtar --list: did not expect any extracted files")
        }
    }
    {
        let (out_1, err_4) = txtar(t, dir, TESTDATA, "--extract")
        if err_4 != nil {
            t.fatal(err_4)
        } else if out_1 != COMMENT {
            t.fatalf("txtar --extract: stdout:\n%s\nwant:\n%s", out_1, COMMENT)
        }
    }
    let args = ([string]) { "one.txt", "dir", "$SPECIAL_LOCATION" }
    {
        let (out_2, err_5) = txtar(t, dir, COMMENT, args...)
        if err_5 != nil {
            t.fatal(err_5)
        } else if out_2 != TESTDATA {
            t.fatalf("txtar %s: archive:\n%s\n\nwant:\n%s", strings::join(args, " "), out_2, TESTDATA)
        }
    }
}

export function test_unsafe_paths(t: &testing::T) {
    t.skip("test builds txtar with the Go tool from Go package sources unavailable in X tree")
    let (parent_dir, mutable err) = os::mkdir_temp("", "txtar")
    if err != nil {
        t.fatal(err)
    }
    defer os::remove_all(parent_dir)
    let dir = filepath::join(parent_dir, "dir")
    {
        let mutable err_1 = os::mkdir(dir, 0755)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    let testcases = ([struct { name: string, path: string }]) { struct { name: string, path: string } { name: "Absolute", path: filepath::join(parent_dir, "dirSpecial") }, struct { name: string, path: string } { name: "Relative", path: "../special" } }
    for tc in testcases {
        t.run(tc.name, function(t_1: &testing::T) {
            t_1.setenv("SPECIAL_LOCATION", tc.path)
            {
                let (_, mutable err_2) = txtar(t_1, dir, TESTDATA, "--extract")
                if err_2 == nil {
                    t_1.fatalf("txtar --extract: extracts to unsafe paths")
                }
            }
            let (mutable out, mutable err_3) = txtar(t_1, dir, TESTDATA, "--extract", "--unsafe")
            if err_3 != nil {
                t_1.fatal(err_3)
            }
            if out != COMMENT {
                t_1.fatalf("txtar --extract --unsafe: stdout:\n%s\nwant:\n%s", out, COMMENT)
            }
            let args = ([string]) { "one.txt", "dir", "$SPECIAL_LOCATION" }
            (out, err_3) = txtar(t_1, dir, COMMENT, args...)
            if err_3 != nil {
                t_1.fatal(err_3)
            }
            if out != TESTDATA {
                t_1.fatalf("txtar %s: archive:\n%s\n\nwant:\n%s", strings::join(args, " "), out, TESTDATA)
            }
        })
    }
}

// txtar runs the txtar command in the given directory with the given input and
// arguments.
function txtar(t: &testing::T, dir: string, input: string, args: [string]...) -> (string, Error) {
    t.helper()
    let mutable cmd = exec::command(txtar_name(t), args...)
    cmd.dir = dir
    cmd.env = os::environ().appending("PWD=" + dir)
    cmd.stdin = strings::new_reader(input)
    let stderr = &strings::Builder {}
    cmd.stderr = stderr
    let (out, err) = cmd.output()
    if err != nil {
        return ("", fmt::errorf("%s: %v\n%s", strings::join(cmd.args, " "), err, stderr))
    }
    if stderr.string() != "" {
        t.logf("OK: %s\n%s", strings::join(cmd.args, " "), stderr)
    }
    return ((out as string), nil)
}

let mutable txtar_bin: struct { once: sync::Once, name: string, err: Error }

// txtarName returns the name of the txtar executable, building it if needed.
function txtar_name(t: &testing::T) -> string {
    t.helper()
    {
        let (_, mutable err) = exec::look_path("go")
        if err != nil {
            t.skipf("cannot build txtar binary: %v", err)
        }
    }
    txtar_bin.once.do(function() {
        let (exe, mutable err_1) = os::create_temp("", "txtar-*.exe")
        if err_1 != nil {
            txtar_bin.err = err_1
            return
        }
        exe.close()
        txtar_bin.name = exe.name()
        let cmd = exec::command("go", "build", "-o", txtar_bin.name, ".")
        let (out, _tmp) = cmd.combined_output()
        err_1 = _tmp
        if err_1 != nil {
            txtar_bin.err = fmt::errorf("%s: %v\n%s", strings::join(cmd.args, " "), err_1, out)
        }
    })
    if txtar_bin.err != nil {
        if runtime::GOOS == "android" {
            t.skipf("skipping test after failing to build txtar binary: go_android_exec may have failed to copy needed dependencies (see https://golang.org/issue/37088)")
        }
        t.fatal(txtar_bin.err)
    }
    return txtar_bin.name
}
