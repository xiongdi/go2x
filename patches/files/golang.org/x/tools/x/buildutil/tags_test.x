// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module buildutil_test

import bytes
import flag
import x.build
import os
import os.exec
import path.filepath
import reflect
import strings
import testing
import "golang.org/x/tools/x/buildutil"
import "golang.org/x/tools/internal/testenv"

export function test_tags(t: &testing::T) {
    let taggedir = t.temp_dir()
    {
        let err = os::write_file(filepath::join(taggedir, "go.mod"), ("module example.com/tags\n\ngo 1.20\n" as [byte]), 0666)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err_1 = os::write_file(filepath::join(taggedir, "main.go"), ("package main\n" as [byte]), 0666)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    struct TagTestCase {
        tags: string,
        want: [string],
        want_err: boolean,
    }
    for (name, tc) in ({string: TagTestCase}) { "empty": TagTestCase { tags: "", want: ([string])::with_length(0) }, "commas": TagTestCase { tags: "tag1,tag_2,🐹,tag/3,tag-4", want: ([string]) { "tag1", "tag_2", "🐹", "tag/3", "tag-4" } }, "delimiters are spaces": TagTestCase { tags: "a b\tc\rd\ne", want: ([string]) { "a", "b", "c", "d", "e" } }, "old quote and space form": TagTestCase { tags: "'a' 'b' 'c'", want: ([string]) { "a", "b", "c" } }, "unterminated": TagTestCase { tags: "\"missing closing quote", want: ([string])::with_length(0), want_err: true }, "unterminated single": TagTestCase { tags: "'missing closing quote", want: ([string])::with_length(0), want_err: true }, "unterminated no spaces": TagTestCase { tags: "\"missing_closing_quote", want: ([string]) { "\"missing_closing_quote" } }, "unterminated no spaces single": TagTestCase { tags: "'missing_closing_quote", want: ([string])::with_length(0), want_err: true }, "delimiters contiguous spaces": TagTestCase { tags: "a \t\r\n, b \t\r\nc,d\te\tf", want: ([string]) { "a", ",", "b", "c,d", "e", "f" } }, "quotes and spaces": TagTestCase { tags: " 'one'\"two\"\t'three \"four\"'", want: ([string]) { "one", "two", "three \"four\"" } }, "quotes single no spaces": TagTestCase { tags: "'t1','t2',\"t3\"", want: ([string]) { "t1", ",'t2',\"t3\"" } }, "quotes double no spaces": TagTestCase { tags: "\"t1\",\"t2\",\"t3\"", want: ([string]) { "\"t1\"", "\"t2\"", "\"t3\"" } } } {
        t.run(name, function(t_1: &testing::T) {
            let f = flag::new_flag_set("TestTags", flag::CONTINUE_ON_ERROR)
            let ctxt: build::Context = build::Context {}
            f.var(((&ctxt.build_tags) as (&buildutil::TagsFlag)), "tags", buildutil::TAGS_FLAG_DOC)
            f.parse(([string]) { "-tags", tc.tags, "rest" })
            if not reflect::deep_equal(ctxt.build_tags, tc.want) {
                t_1.errorf("Case = %s, BuildTags = %q, want %q", name, ctxt.build_tags, tc.want)
            }
            {
                let want = ([string]) { "rest" }
                if not reflect::deep_equal(f.args(), want) {
                    t_1.errorf("Case = %s, f.Args() = %q, want %q", name, f.args(), want)
                }
            }
            let mutable cmd = testenv::command(t_1, "go", "list", "-f", "{{context.BuildTags}}", "-tags", tc.tags, ".")
            cmd.dir = taggedir
            let out: bytes::Buffer = bytes::Buffer {}
            cmd.stdout = &out
            {
                let err = cmd.run()
                if err != nil {
                    {
                        let (ee, ok) = try_as<&exec::ExitError>(err)
                        if ok and (ee.stderr.length() > 0) {
                            t_1.logf("stderr:\n%s", ee.stderr)
                        }
                    }
                    if not tc.want_err {
                        t_1.errorf("%v: %v", cmd, err)
                    }
                } else if tc.want_err {
                    t_1.errorf("Expected failure for %v", cmd)
                } else {
                    let want_description = strings::join(tc.want, " ")
                    let output = strings::trim(strings::trim_suffix(out.string(), "\n"), "[]")
                    if output != want_description {
                        t_1.errorf("Output = %s, want %s", output, want_description)
                    }
                }
            }
        })
    }
}
