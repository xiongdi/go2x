// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main_test

import bytes
import fmt
import os
import os.exec
import path.filepath
import runtime
import strconv
import strings
import testing
import "golang.org/x/tools/internal/testenv"
import "golang.org/x/tools/txtar"

// Test runs the deadcode command on each scenario
// described by a testdata/*.txtar file.
export function test(t: &testing::T) {
    testenv::needs_tool(t, "go")
    if runtime::GOOS == "android" {
        t.skipf("the dependencies are not available on android")
    }
    let exe = build_deadcode(t)
    let (matches, err) = filepath::glob("testdata/*.txtar")
    if err != nil {
        t.fatal(err)
    }
    for filename in matches {
        t.run(filename, function(t_1: &testing::T) {
            t_1.parallel()
            let (ar, err_1) = txtar::parse_file(filename)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let tmpdir = extract_txtar(t_1, ar)
            struct Testcase {
                linenum: integer,
                args: [string],
                want_err: boolean,
                want: {string: boolean},
            }
            let mutable cases: [&Testcase] = nil
            let mutable current: &Testcase = nil
            for (i, line) in strings::split((ar.comment as string), "\n") {
                line = strings::trim_space(line)
                if (line == "") or (line[0] == '#') {
                    continue
                }
                let (words_1, err_2) = words(line)
                if err_2 != nil {
                    t_1.fatalf("cannot break line into words: %v (%s)", err_2, line)
                }
                {
                    let kind = words_1[0]
                    when kind is {
                        "deadcode" | "!deadcode" => {
                            current = &Testcase { linenum: i + 1, want: ({string: boolean})::new(), args: words_1[1..], want_err: kind[0] == '!' }
                            cases = cases.appending(current)
                        }
                        "want" | "!want" => {
                            if current == nil {
                                t_1.fatalf("'want' directive must be after 'deadcode'")
                            }
                            if words_1.length() != 2 {
                                t_1.fatalf("'want' directive needs argument <<%s>>", line)
                            }
                            current.want[words_1[1]] = kind[0] != '!'
                        }
                        _ => {
                            t_1.fatalf("%s: invalid directive %q", filename, kind)
                        }
                    }
                }
            }
            for tc in cases {
                t_1.run(fmt::sprintf("L%d", tc.linenum), function(t_2: &testing::T) {
                    let mutable cmd = exec::command(exe, tc.args...)
                    cmd.stdout = &bytes::Buffer {}
                    cmd.stderr = &bytes::Buffer {}
                    cmd.dir = tmpdir
                    cmd.env = os::environ().appending_all(["GOPROXY=", "GO111MODULE=on"])
                    let mutable got: string = ""
                    {
                        let err_3 = cmd.run()
                        if err_3 != nil {
                            if not tc.want_err {
                                t_2.fatalf("deadcode failed: %v (stderr=%s)", err_3, cmd.stderr)
                            }
                            got = fmt::sprint(cmd.stderr)
                        } else {
                            if tc.want_err {
                                t_2.fatalf("deadcode succeeded unexpectedly (stdout=%s)", cmd.stdout)
                            }
                            got = fmt::sprint(cmd.stdout)
                        }
                    }
                    for (str, sense) in tc.want {
                        let mutable ok = true
                        if strings::contains(got, str) != sense {
                            if sense {
                                t_2.errorf("missing %q", str)
                            } else {
                                t_2.errorf("unwanted %q", str)
                            }
                            ok = false
                        }
                        if not ok {
                            t_2.errorf("got: <<%s>>", got)
                        }
                    }
                })
            }
        })
    }
}

// TestDeterminism checks that the output of the deadcode command
// does not vary from one run to the next. It has a different form
// from the other tests because it is intentionally order-sensitive.
export function test_determinism(t: &testing::T) {
    testenv::needs_tool(t, "go")
    const ARCHIVE = "\n-- go.mod --\nmodule example.com\ngo 1.21\n\n-- main.go --\npackage main\n\n// These dead functions are all declared on the same line.\nfunc dead1() {}; func dead2() {}; func dead3() {}; func dead4() {}; func dead5() {}; func dead6() {}\n\n// These live functions all have the same signature and are\n// address-taken, so they are all candidate callees of the dynamic\n// call in main, and all of them reach target by a path of the same\n// length. (There is no static path to target.)\nvar funcs = []func(){live1, live2, live3, live4, live5, live6}\n\nfunc main() {\n\tfor _, f := range funcs {\n\t\tf()\n\t}\n}\n\nfunc live1() { target() }\nfunc live2() { target() }\nfunc live3() { target() }\nfunc live4() { target() }\nfunc live5() { target() }\nfunc live6() { target() }\n\nfunc target() {}\n"
    let exe = build_deadcode(t)
    let tmpdir = extract_txtar(t, txtar::parse((ARCHIVE as [byte])))
    for args in ([[string]]) { ([string]) { "." }, ([string]) { "-whylive=example.com.target", "." } } {
        t.run(strings::join(args, " "), function(t_1: &testing::T) {
            t_1.parallel()
            const RUNS = 10
            let mutable first: string = ""
            for i in 0..<RUNS {
                let mutable cmd = exec::command(exe, args...)
                cmd.stdout = &bytes::Buffer {}
                cmd.stderr = &bytes::Buffer {}
                cmd.dir = tmpdir
                cmd.env = os::environ().appending_all(["GOPROXY=", "GO111MODULE=on"])
                {
                    let err = cmd.run()
                    if err != nil {
                        t_1.fatalf("deadcode failed: %v (stderr=%s)", err, cmd.stderr)
                    }
                }
                let got = fmt::sprint(cmd.stdout)
                if i == 0 {
                    first = got
                } else if got != first {
                    t_1.fatalf("output of run #%d differs from run #1:\n" + "run #1: <<%s>>\nrun #%d: <<%s>>", i + 1, first, i + 1, got)
                }
            }
        })
    }
}

// extractTxtar writes the files of the archive to a new
// temporary directory and returns its name.
//
// TODO(adonovan): move to [testfiles.ExtractTxtarToTmp].
// Many other tests want it.
function extract_txtar(t: &testing::T, ar: &txtar::Archive) -> string {
    let tmpdir = t.temp_dir()
    for f in ar.files {
        let filename = filepath::join(tmpdir, f.name)
        {
            let err = os::mkdir_all(filepath::dir(filename), 0777)
            if err != nil {
                t.fatal(err)
            }
        }
        {
            let err_1 = os::write_file(filename, f.data, 0666)
            if err_1 != nil {
                t.fatal(err_1)
            }
        }
    }
    return tmpdir
}

// buildDeadcode builds the deadcode executable.
// It returns its path, and a cleanup function.
function build_deadcode(t: &testing::T) -> string {
    let mutable bin = filepath::join(t.temp_dir(), "deadcode")
    if runtime::GOOS == "windows" {
        bin += ".exe"
    }
    let cmd = exec::command("x", "build", "-o", bin)
    {
        let (out, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("Building deadcode: %v\n%s", err, out)
        }
    }
    return bin
}

// words breaks a string into words, respecting
// Go string quotations around words with spaces.
function words(mutable s: string) -> ([string], Error) {
    let mutable words_1: [string] = nil
    while s != "" {
        s = strings::trim_space(s)
        let mutable word: string = ""
        if (s[0] == '"') or (s[0] == '`') {
            let (prefix, err) = strconv::quoted_prefix(s)
            if err != nil {
                return (nil, err)
            }
            s = s[prefix.length()..]
            (word, _) = strconv::unquote(prefix)
        } else {
            let (prefix_1, rest, _) = strings::cut(s, " ")
            s = rest
            word = prefix_1
        }
        words_1 = words_1.appending(word)
    }
    return (words_1, nil)
}
