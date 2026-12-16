// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Tests of internal functions and things with no better homes.

// X 0.0.3 — src/net/http/http_test.x
module http

import bytes
import internal.testenv
import io.fs as fs_pkg
import net.url
import os
import regexp
import slices
import strings
import testing

export function test_foreach_header_element(mutable t: &testing::T) {
    let tests: [struct { in: string, want: [string] }] = [
        struct { in: string, want: [string] } { in: "Foo", want: ["Foo"] },
        struct { in: string, want: [string] } { in: " Foo", want: ["Foo"] },
        struct { in: string, want: [string] } { in: "Foo ", want: ["Foo"] },
        struct { in: string, want: [string] } { in: " Foo ", want: ["Foo"] },
        struct { in: string, want: [string] } { in: "foo", want: ["foo"] },
        struct { in: string, want: [string] } { in: "anY-cAsE", want: ["anY-cAsE"] },
        struct { in: string, want: [string] } { in: "", want: nil },
        struct { in: string, want: [string] } { in: ",,,,  ,  ,,   ,,, ,", want: nil },
        struct { in: string, want: [string] } { in: " Foo,Bar, Baz,lower,,Quux ", want: ["Foo", "Bar", "Baz", "lower", "Quux"] }
    ]
    for tt in tests {
        let mutable got: [string] = nil
        foreach_header_element(tt.in, function(v: string) {
            got = got.appending(v)
        })
        if not slices::equal(got, tt.want) {
            t.errorf("foreachHeaderElement(%q) = %q; want %q", tt.in, got, tt.want)
        }
    }
}

// Test that cmd/go doesn't link in the HTTP server.
// This catches accidental dependencies between the HTTP transport and
// server code.
export function test_cmd_go_no_http_server(mutable t: &testing::T) {
    t.parallel()
    let go_bin = testenv::go_tool_path(t)
    let (out, err) = testenv::command(t, go_bin, "tool", "nm", go_bin).combined_output()
    if err != nil {
        t.fatalf("go tool nm: %v: %s", err, out)
    }
    let want_sym: {string: boolean} = {
        "net/http.(*Client).do_inner": true,
        "net/http.(*Transport).round_trip": true,
        "net/http/internal/http2.(*Server).serve_conn": false,
        "net/http.(*Server).serve": false,
        "net/http.(*ServeMux).serve_http": false,
        "net/http.DefaultServeMux": false,
    }
    for (sym, want) in want_sym {
        let got = bytes::contains(out, sym as [byte])
        if not want and got {
            t.errorf("cmd/go unexpectedly links in HTTP server code; found symbol %q in cmd/go", sym)
        }
        if want and not got {
            t.errorf("expected to find symbol %q in cmd/go; not found", sym)
        }
    }
}

let mutable values_count: integer

export function benchmark_copy_values(mutable b: &testing::B) {
    b.report_allocs()
    let src: url::Values = {
        "a": ["1", "2", "3", "4", "5"],
        "b": ["2", "2", "3", "4", "5"],
        "c": ["3", "2", "3", "4", "5"],
        "d": ["4", "2", "3", "4", "5"],
        "e": ["1", "1", "2", "3", "4", "5", "6", "7", "abcdef", "l", "a", "b", "c", "d", "z"],
        "j": ["1", "2"],
        "m": nil,
    }
    {
        let mutable i = 0
        while i < b.n {
            let dst: url::Values = { "a": ["b"], "b": ["2"], "c": ["3"], "d": ["4"], "j": nil, "m": ["x"] }
            copy_values(dst, src)
            {
                values_count = dst["a"].length()
                if values_count != 6 {
                    b.fatalf("%d items in dst[\"a\"] but expected 6", values_count)
                }
            }
            i += 1
        }
    }
    if values_count == 0 {
        b.fatal("Benchmark wasn't run")
    }
}

let forbidden_strings_functions: {string: boolean} = {
    "EqualFold": true,
    "Title": true,
    "ToLower": true,
    "ToLowerSpecial": true,
    "ToTitle": true,
    "ToTitleSpecial": true,
    "ToUpper": true,
    "ToUpperSpecial": true,
    "Fields": true,
    "TrimSpace": true,
}

// test_no_unicode_strings checks that nothing in net/http uses the Unicode-aware
// strings and bytes package functions. HTTP is mostly ASCII based, and doing
// Unicode-aware case folding or space stripping can introduce vulnerabilities.
export function test_no_unicode_strings(mutable t: &testing::T) {
    testenv::must_have_source(t)
    let mutable re = regexp::must_compile("(strings|bytes).([A-Za-z]+)")
    {
        let err = fs_pkg::walk_dir(os::dir_fs("."), ".", function(path: string, d: fs_pkg::DirEntry, mutable err: Error) -> Error {
            if err != nil {
                t.fatal(err)
            }
            if path == "internal/ascii" {
                return fs_pkg::skip_dir
            }
            if not strings::has_suffix(path, ".go") or strings::has_suffix(path, "_test.go") or path == "internal/http2/ascii.go" or path == "internal/httpcommon/httpcommon.go" or d.is_dir() {
                return nil
            }
            let (contents, _re_0_1) = os::read_file(path)
            err = _re_0_1
            if err != nil {
                t.fatal(err)
            }
            for (line_num, line) in strings::split(contents as string, "\n") {
                for match in re.find_all_string_submatch(line, -1) {
                    if not forbidden_strings_functions[match[2]] {
                        continue
                    }
                    t.errorf("disallowed call to %s at %s:%d", match[0], path, line_num + 1)
                }
            }
            return nil
        })
        if err != nil {
            t.fatal(err)
        }
    }
}

export function test_protocols(mutable t: &testing::T) {
    let mutable p = Protocols {}
    if p.http1() {
        t.errorf("zero-value protocols: p.HTTP1() = true, want false")
    }
    p.set_http1(true)
    p.set_http2(true)
    if not p.http1() {
        t.errorf("initialized protocols: p.HTTP1() = false, want true")
    }
    if not p.http2() {
        t.errorf("initialized protocols: p.HTTP2() = false, want true")
    }
    p.set_http1(false)
    if p.http1() {
        t.errorf("after unsetting HTTP1: p.HTTP1() = true, want false")
    }
    if not p.http2() {
        t.errorf("after unsetting HTTP1: p.HTTP2() = false, want true")
    }
}

const REDIRECT_URL = "/thisaredirect细雪withasciilettersのけぶabcdefghijk.html"

export function benchmark_hex_escape_non_ascii(mutable b: &testing::B) {
    b.report_allocs()
    {
        let mutable i = 0
        while i < b.n {
            hex_escape_non_ascii(REDIRECT_URL)
            i += 1
        }
    }
}

export function test_remove_port(mutable t: &testing::T) {
    let tests: [struct { in: string, want: string }] = [
        struct { in: string, want: string } { in: "example.com:8080", want: "example.com" },
        struct { in: string, want: string } { in: "example.com", want: "example.com" },
        struct { in: string, want: string } { in: "[2001:db8::1]:443", want: "[2001:db8::1]" },
        struct { in: string, want: string } { in: "[2001:db8::1]", want: "[2001:db8::1]" },
        struct { in: string, want: string } { in: "192.0.2.1:8080", want: "192.0.2.1" },
        struct { in: string, want: string } { in: "192.0.2.1", want: "192.0.2.1" }
    ]
    for tc in tests {
        let got = remove_port(tc.in)
        if got != tc.want {
            t.errorf("removePort(%q) = %q; want %q", tc.in, got, tc.want)
        }
    }
}
