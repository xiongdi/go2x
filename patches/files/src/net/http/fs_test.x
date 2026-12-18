// Copyright 2010 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/net/http/fs_test.x
module http_test

import bufio
import bytes
import compress.gzip
import errors
import fmt
import internal.testenv
import io
import io.fs as fs_pkg
import mime
import mime.multipart
import net
import net.http
import net.http as .
import net.http.httptest
import net.url
import os
import os.exec
import path
import path.filepath
import regexp
import runtime
import slices
import strconv
import strings
import testing
import testing.fstest
import time

const TEST_FILE = "testdata/file"

const TEST_FILE_LEN = 11

struct WantRange {
    start: int64,
    end: int64,
}

export let serve_file_range_tests: [struct { r: string, code: integer, ranges: [WantRange] }] = [
    struct { r: string, code: integer, ranges: [WantRange] } { r: "", code: STATUS_OK },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-4", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: 5 }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=2-", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 2, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=-5", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: TEST_FILE_LEN - 5, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=3-7", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 3, end: 8 }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-0,-2", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: 1 }, WantRange { start: TEST_FILE_LEN - 2, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-1,5-8", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: 2 }, WantRange { start: 5, end: 9 }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-1,5-", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: 2 }, WantRange { start: 5, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=5-1000", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 5, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-,1-,2-,3-,4-", code: STATUS_OK },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-9", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: TEST_FILE_LEN - 1 }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-10", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=0-11", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: 0, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=10-11", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: TEST_FILE_LEN - 1, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=10-", code: STATUS_PARTIAL_CONTENT, ranges: [WantRange { start: TEST_FILE_LEN - 1, end: TEST_FILE_LEN }] },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=11-", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=11-12", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=12-12", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=11-100", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=12-100", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=100-", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE },
    struct { r: string, code: integer, ranges: [WantRange] } { r: "bytes=100-1000", code: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE }
]

export function test_serve_file(t: &testing::T) {
    run(t, test_serve_file_inner)
}

function test_serve_file_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        serve_file(w, r, "testdata/file")
    } as HandlerFunc).ts
    let c = ts.client()
    let mutable err: Error = nil
    let (file, _re_0_1) = os::read_file(TEST_FILE)
    err = _re_0_1
    if err != nil {
        t.fatal("reading file:", err)
    }
    let mutable req: Request = http::Request {}
    req.header = Header::new()
    {
        (req.url, err) = url::parse(ts.url)
        if err != nil {
            t.fatal("ParseURL:", err)
        }
    }
    for method in (([string]) { METHOD_GET, METHOD_POST, METHOD_PUT, METHOD_PATCH, METHOD_DELETE, METHOD_OPTIONS, METHOD_TRACE }) {
        req.method = method
        let (_, body) = get_body(t, method, req, c)
        if not bytes::equal(body, file) {
            t.fatalf("body mismatch for %v request: got %q, want %q", method, body, file)
        }
    }
    req.method = METHOD_HEAD
    let (resp, body) = get_body(t, "HEAD", req, c)
    if body.length() != 0 {
        t.fatalf("body mismatch for HEAD request: got %q, want empty", body)
    }
    {
        let got = resp.header.get("Content-Length")
        let want = fmt::sprint(file.length())
        if got != want {
            t.fatalf("Content-Length mismatch for HEAD request: got %v, want %v", got, want)
        }
    }
    req.method = METHOD_GET
    label cases:
    for rt in serve_file_range_tests {
        if rt.r != "" {
            req.header.set("Range", rt.r)
        }
        let (resp, body) = get_body(t, fmt::sprintf("range test %q", rt.r), req, c)
        if resp.status_code != rt.code {
            t.errorf("range=%q: StatusCode=%d, want %d", rt.r, resp.status_code, rt.code)
        }
        if rt.code == STATUS_REQUESTED_RANGE_NOT_SATISFIABLE {
            continue
        }
        let mutable want_content_range = ""
        if rt.ranges.length() == 1 {
            let rng = rt.ranges[0]
            want_content_range = fmt::sprintf("bytes %d-%d/%d", rng.start, rng.end - 1, TEST_FILE_LEN)
        }
        let cr = resp.header.get("Content-Range")
        if cr != want_content_range {
            t.errorf("range=%q: Content-Range = %q, want %q", rt.r, cr, want_content_range)
        }
        let ct = resp.header.get("Content-Type")
        if rt.ranges.length() == 1 {
            let rng = rt.ranges[0]
            let want_body = file[rng.start..<rng.end]
            if not bytes::equal(body, want_body) {
                t.errorf("range=%q: body = %q, want %q", rt.r, body, want_body)
            }
            if strings::has_prefix(ct, "multipart/byteranges") {
                t.errorf("range=%q content-type = %q; unexpected multipart/byteranges", rt.r, ct)
            }
        }
        if rt.ranges.length() > 1 {
            let (typ, params, mutable err) = mime::parse_media_type(ct)
            if err != nil {
                t.errorf("range=%q content-type = %q; %v", rt.r, ct, err)
                continue
            }
            if typ != "multipart/byteranges" {
                t.errorf("range=%q content-type = %q; want multipart/byteranges", rt.r, typ)
                continue
            }
            if params["boundary"] == "" {
                t.errorf("range=%q content-type = %q; lacks boundary", rt.r, ct)
                continue
            }
            {
                let g = resp.content_length
                let w = body.length() as int64
                if g != w {
                    t.errorf("range=%q Content-Length = %d; want %d", rt.r, g, w)
                    continue
                }
            }
            let mutable mr = multipart::new_reader(bytes::new_reader(body), params["boundary"])
            for (ri, rng) in rt.ranges {
                let (part, mutable err) = mr.next_part()
                if err != nil {
                    t.errorf("range=%q, reading part index %d: %v", rt.r, ri, err)
                    continue cases
                }
                want_content_range = fmt::sprintf("bytes %d-%d/%d", rng.start, rng.end - 1, TEST_FILE_LEN)
                {
                    let g = part.header.get("Content-Range")
                    let w = want_content_range
                    if g != w {
                        t.errorf("range=%q: part Content-Range = %q; want %q", rt.r, g, w)
                    }
                }
                let (body, _re_1_1) = io::read_all(part)
                err = _re_1_1
                if err != nil {
                    t.errorf("range=%q, reading part index %d body: %v", rt.r, ri, err)
                    continue cases
                }
                let want_body = file[rng.start..<rng.end]
                if not bytes::equal(body, want_body) {
                    t.errorf("range=%q: body = %q, want %q", rt.r, body, want_body)
                }
            }
            (_, err) = mr.next_part()
            if err != io::eof {
                t.errorf("range=%q; expected final error io.EOF; got %v", rt.r, err)
            }
        }
    }
}

export function test_serve_file_dot_dot(mutable t: &testing::T) {
    let tests: [struct { req: string, want_status: integer }] = [
        struct { req: string, want_status: integer } { req: "/testdata/file", want_status: 200 },
        struct { req: string, want_status: integer } { req: "/../file", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/..", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/../", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/../foo", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/..\\foo", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/file/a", want_status: 200 },
        struct { req: string, want_status: integer } { req: "/file/a..", want_status: 200 },
        struct { req: string, want_status: integer } { req: "/file/a/..", want_status: 400 },
        struct { req: string, want_status: integer } { req: "/file/a\\..", want_status: 400 }
    ]
    for tt in tests {
        let (req, err) = read_request(bufio::new_reader(strings::new_reader("GET " + tt.req + " HTTP/1.1\r\nHost: foo\r\n\r\n")))
        if err != nil {
            t.errorf("bad request %q: %v", tt.req, err)
            continue
        }
        let rec = httptest::new_recorder()
        serve_file(rec, req, "testdata/file")
        if rec.code != tt.want_status {
            t.errorf("for request %q, status = %d; want %d", tt.req, rec.code, tt.want_status)
        }
    }
}

// Tests that this doesn't panic. (Issue 30165)
export function test_serve_file_dir_panic_empty_path(mutable t: &testing::T) {
    let mutable rec = httptest::new_recorder()
    let mutable req = httptest::new_request("GET", "/", nil)
    req.url.path = ""
    serve_file(rec, req, "testdata")
    let res = rec.result()
    if res.status_code != 301 {
        t.errorf("code = %v; want 301", res.status)
    }
}

// Tests that ranges are ignored with serving empty content. (Issue 54794)
export function test_serve_content_with_empty_content_ignore_ranges(mutable t: &testing::T) {
    for r in (([string]) { "bytes=0-128", "bytes=1-" }) {
        let mutable rec = httptest::new_recorder()
        let req = httptest::new_request("GET", "/", nil)
        req.header.set("Range", r)
        serve_content(rec, req, "nothing", time::now(), bytes::new_reader(nil))
        let res = rec.result()
        if res.status_code != 200 {
            t.errorf("code = %v; want 200", res.status)
        }
        let body_len = rec.body.len()
        if body_len != 0 {
            t.errorf("body.Len() = %v; want 0", res.status)
        }
    }
}

let fs_redirect_test_data: [struct { original: string, redirect: string, status: integer }] = [
    struct { original: string, redirect: string, status: integer } { original: "/test/index.html", redirect: "/test/", status: 200 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata", redirect: "/test/testdata/", status: 200 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata/file/", redirect: "/test/testdata/file", status: 200 },
    struct { original: string, redirect: string, status: integer } { original: "/test%2ftestdata", redirect: "/test/testdata", status: 404 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata%2ffile/", redirect: "/test/testdata/file/", status: 404 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata%2Findex.html", redirect: "/test/testdata/index.html", status: 404 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata%2ffile", redirect: "/test/testdata/file", status: 200 },
    struct { original: string, redirect: string, status: integer } { original: "/test/testdata%2F", redirect: "/test/testdata/", status: 200 }
]

export function test_fs_redirect(t: &testing::T) {
    run(t, test_fs_redirect_inner)
}

function test_fs_redirect_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, strip_prefix("/test", file_server("." as Dir))).ts
    for data in fs_redirect_test_data {
        let (res, err) = ts.client().get(ts.url + data.original)
        if err != nil {
            t.fatal(err)
        }
        res.body.close()
        {
            let g = res.request.url.path
            let e = data.redirect
            if g != e {
                t.errorf("redirect from %s: got %s, want %s", data.original, g, e)
            }
        }
        if res.status_code != data.status {
            t.errorf("redirect from %s: got status %d, want %d", data.original, res.status_code, data.status)
        }
    }
}

struct TestFileSystem {
    open_field: (string) -> (File, Error),
}

export function (fs: &TestFileSystem).open(name: string) -> (File, Error) {
    return fs.open_field(name)
}

export function test_file_server_cleans(mutable t: &testing::T) {
    defer after_test(t)
    let ch = Channel<string>::new(1)
    let fs = file_server(&TestFileSystem { open_field: function(name: string) -> (File, Error) {
        ch.send(name)
        return (nil, errors::new("file does not exist"))
    } })
    let tests: [struct { req_path: string, open_arg: string }] = [struct { req_path: string, open_arg: string } { req_path: "/foo.txt", open_arg: "/foo.txt" }, struct { req_path: string, open_arg: string } { req_path: "//foo.txt", open_arg: "/foo.txt" }, struct { req_path: string, open_arg: string } { req_path: "/../foo.txt", open_arg: "/foo.txt" }]
    let (mutable req, _) = new_request("GET", "http://example.com", nil)
    for (n, test) in tests {
        let rec = httptest::new_recorder()
        req.url.path = test.req_path
        fs.serve_http(rec, req)
        {
            let got = ch.receive()
            if got != test.open_arg {
                t.errorf("test %d: got %q, want %q", n, got, test.open_arg)
            }
        }
    }
}

export function test_file_server_escapes_names(t: &testing::T) {
    run(t, test_file_server_escapes_names_inner)
}

function test_file_server_escapes_names_inner(mutable t: &testing::T, mode: TestMode) {
    const DIR_LIST_PREFIX = "<!doctype html>\n<meta name=\"viewport\" content=\"width=device-width\">\n<pre>\n"
    const DIR_LIST_SUFFIX = "\n</pre>\n"
    let tests: [struct { name: string, escaped: string }] = [
        struct { name: string, escaped: string } { name: "simple_name", escaped: "<a href=\"simple_name\">simple_name</a>" },
        struct { name: string, escaped: string } { name: "\"'<>&", escaped: "<a href=\"%22%27%3C%3E&\">&#34;&#39;&lt;&gt;&amp;</a>" },
        struct { name: string, escaped: string } { name: "?foo=bar#baz", escaped: "<a href=\"%3Ffoo=bar%23baz\">?foo=bar#baz</a>" },
        struct { name: string, escaped: string } { name: "<combo>?foo", escaped: "<a href=\"%3Ccombo%3E%3Ffoo\">&lt;combo&gt;?foo</a>" },
        struct { name: string, escaped: string } { name: "foo:bar", escaped: "<a href=\"./foo:bar\">foo:bar</a>" }
    ]
    let mutable fs = FakeFS::new()
    for (i, test) in tests {
        let test_file = &FakeFileInfo { basename: test.name }
        fs[fmt::sprintf("/%d", i)] = &FakeFileInfo { dir: true, modtime: time::unix(1000000000, 0).utc(), ents: [test_file] }
        fs[fmt::sprintf("/%d/%s", i, test.name)] = test_file
    }
    let mutable ts = new_client_server_test(t, mode, file_server(&fs)).ts
    for (i, test) in tests {
        let url = fmt::sprintf("%s/%d", ts.url, i)
        let (res, mutable err) = ts.client().get(url)
        if err != nil {
            t.fatalf("test %q: Get: %v", test.name, err)
        }
        let (b, _re_2_1) = io::read_all(res.body)
        err = _re_2_1
        if err != nil {
            t.fatalf("test %q: read Body: %v", test.name, err)
        }
        let s = b as string
        if not strings::has_prefix(s, DIR_LIST_PREFIX) or not strings::has_suffix(s, DIR_LIST_SUFFIX) {
            t.errorf("test %q: listing dir, full output is %q, want prefix %q and suffix %q", test.name, s, DIR_LIST_PREFIX, DIR_LIST_SUFFIX)
        }
        {
            let trimmed = strings::trim_suffix(strings::trim_prefix(s, DIR_LIST_PREFIX), DIR_LIST_SUFFIX)
            if trimmed != test.escaped {
                t.errorf("test %q: listing dir, filename escaped to %q, want %q", test.name, trimmed, test.escaped)
            }
        }
        res.body.close()
    }
}

export function test_file_server_sorts_names(t: &testing::T) {
    run(t, test_file_server_sorts_names_inner)
}

function test_file_server_sorts_names_inner(mutable t: &testing::T, mode: TestMode) {
    const CONTENTS = "I am a fake file"
    let dir_mod = time::unix(123, 0).utc()
    let file_mod = time::unix(1000000000, 0).utc()
    let mutable fs: FakeFS = { "/": &FakeFileInfo { dir: true, modtime: dir_mod, ents: [&FakeFileInfo { basename: "b", modtime: file_mod, contents: CONTENTS }, &FakeFileInfo { basename: "a", modtime: file_mod, contents: CONTENTS }] } }
    let mutable ts = new_client_server_test(t, mode, file_server(&fs)).ts
    let (res, mutable err) = ts.client().get(ts.url)
    if err != nil {
        t.fatalf("Get: %v", err)
    }
    defer res.body.close()
    let (b, _re_3_1) = io::read_all(res.body)
    err = _re_3_1
    if err != nil {
        t.fatalf("read Body: %v", err)
    }
    let s = b as string
    if not strings::contains(s, "<a href=\"a\">a</a>\n<a href=\"b\">b</a>") {
        t.errorf("output appears to be unsorted:\n%s", s)
    }
}

function must_remove_all(dir: string) {
    let err = os::remove_all(dir)
    if err != nil {
        panic(err)
    }
}

export function test_file_server_implicit_leading_slash(t: &testing::T) {
    run(t, test_file_server_implicit_leading_slash_inner)
}

function test_file_server_implicit_leading_slash_inner(mutable t: &testing::T, mode: TestMode) {
    let temp_dir = t.temp_dir()
    {
        let err = os::write_file(filepath::join(temp_dir, "foo.txt"), "Hello world" as [byte], 0o644)
        if err != nil {
            t.fatalf("WriteFile: %v", err)
        }
    }
    let mutable ts = new_client_server_test(t, mode, strip_prefix("/bar/", file_server(temp_dir as Dir))).ts
    let get = function(suffix: string) -> string {
        let (res, mutable err) = ts.client().get(ts.url + suffix)
        if err != nil {
            t.fatalf("Get %s: %v", suffix, err)
        }
        let (b, _re_4_1) = io::read_all(res.body)
        err = _re_4_1
        if err != nil {
            t.fatalf("ReadAll %s: %v", suffix, err)
        }
        res.body.close()
        return b as string
    }
    {
        let s = get("/bar/")
        if not strings::contains(s, ">foo.txt<") {
            t.logf("expected a directory listing with foo.txt, got %q", s)
        }
    }
    {
        let s = get("/bar/foo.txt")
        if s != "Hello world" {
            t.logf("expected %q, got %q", "Hello world", s)
        }
    }
}

export function test_dir_join(mutable t: &testing::T) {
    if runtime::GOOS == "windows" {
        t.skip("skipping test on windows")
    }
    let (wfi, err) = os::stat("/etc/hosts")
    if err != nil {
        t.skip("skipping test; no /etc/hosts file")
    }
    let test = function(d: Dir, name: string) {
        let (f, mutable err) = d.open(name)
        if err != nil {
            t.fatalf("open of %s: %v", name, err)
        }
        defer f.close()
        let (gfi, _re_5_1) = f.stat()
        err = _re_5_1
        if err != nil {
            t.fatalf("stat of %s: %v", name, err)
        }
        if not os::same_file(gfi, wfi) {
            t.errorf("%s got different file", name)
        }
    }
    test("/etc/" as Dir, "/hosts")
    test("/etc/" as Dir, "hosts")
    test("/etc/" as Dir, "../../../../hosts")
    test("/etc" as Dir, "/hosts")
    test("/etc" as Dir, "hosts")
    test("/etc" as Dir, "../../../../hosts")
    test("/etc/hosts" as Dir, "")
    test("/etc/hosts" as Dir, "/")
    test("/etc/hosts" as Dir, "../")
}

export function test_empty_dir_open_cwd(mutable t: &testing::T) {
    let test = function(d: Dir) {
        let name = "fs_test.x"
        let (f, err) = d.open(name)
        if err != nil {
            t.fatalf("open of %s: %v", name, err)
        }
        defer f.close()
    }
    test("" as Dir)
    test("." as Dir)
    test("./" as Dir)
}

export function test_serve_file_content_type(t: &testing::T) {
    run(t, test_serve_file_content_type_inner)
}

function test_serve_file_content_type_inner(mutable t: &testing::T, mode: TestMode) {
    const CTYPE = "icecream/chocolate"
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, mutable r: &Request) {
        when r.form_value("override") is {
            "1" => {
                w.header().set("Content-Type", CTYPE)
            }
            "2" => {
                w.header()["Content-Type"] = ([string])::with_length(0)
            }
        }
        serve_file(w, r, "testdata/file")
    } as HandlerFunc).ts
    let get = function(override: string, want: [string]) {
        let (resp, err) = ts.client().get(ts.url + "?override=" + override)
        if err != nil {
            t.fatal(err)
        }
        {
            let h = resp.header["Content-Type"]
            if not slices::equal(h, want) {
                t.errorf("Content-Type mismatch: got %v, want %v", h, want)
            }
        }
        resp.body.close()
    }
    get("0", ["text/plain; charset=utf-8"])
    get("1", [CTYPE])
    get("2", nil)
}

export function test_serve_file_mime_type(t: &testing::T) {
    run(t, test_serve_file_mime_type_inner)
}

function test_serve_file_mime_type_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        serve_file(w, r, "testdata/style.css")
    } as HandlerFunc).ts
    let (resp, err) = ts.client().get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    resp.body.close()
    let want = "text/css; charset=utf-8"
    {
        let h = resp.header.get("Content-Type")
        if h != want {
            t.errorf("Content-Type mismatch: got %q, want %q", h, want)
        }
    }
}

export function test_serve_file_from_cwd(t: &testing::T) {
    run(t, test_serve_file_from_cwd_inner)
}

function test_serve_file_from_cwd_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        serve_file(w, r, "fs_test.x")
    } as HandlerFunc).ts
    let (r, err) = ts.client().get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    r.body.close()
    if r.status_code != 200 {
        t.fatalf("expected 200 OK, got %s", r.status)
    }
}

// Issue 13996
export function test_serve_dir_without_trailing_slash(t: &testing::T) {
    run(t, test_serve_dir_without_trailing_slash_inner)
}

function test_serve_dir_without_trailing_slash_inner(mutable t: &testing::T, mode: TestMode) {
    let e = "/testdata/"
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        serve_file(w, r, ".")
    } as HandlerFunc).ts
    let (r, err) = ts.client().get(ts.url + "/testdata")
    if err != nil {
        t.fatal(err)
    }
    r.body.close()
    {
        let g = r.request.url.path
        if g != e {
            t.errorf("got %s, want %s", g, e)
        }
    }
}

// Tests that ServeFile doesn't add a Content-Length if a Content-Encoding is
// specified.
export function test_serve_file_with_content_encoding(t: &testing::T) {
    run(t, test_serve_file_with_content_encoding_inner)
}

function test_serve_file_with_content_encoding_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Encoding", "foo")
        serve_file(w, r, "testdata/file")
        (assert_as<Flusher>(w)).flush()
    } as HandlerFunc)
    let (resp, err) = cst.c.get(cst.ts.url)
    if err != nil {
        t.fatal(err)
    }
    resp.body.close()
    {
        let g = resp.content_length
        let e = (-1) as int64
        if g != e {
            t.errorf("Content-Length mismatch: got %d, want %d", g, e)
        }
    }
}

// Tests that ServeFile does not generate representation metadata when
// file has not been modified, as per RFC 7232 section 4.1.
export function test_serve_file_not_modified(t: &testing::T) {
    run(t, test_serve_file_not_modified_inner)
}

function test_serve_file_not_modified_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Type", "application/json")
        w.header().set("Content-Encoding", "foo")
        w.header().set("Etag", "\"123\"")
        serve_file(w, r, "testdata/file")
        (assert_as<Flusher>(w)).flush()
    } as HandlerFunc)
    let (req, mutable err) = new_request("GET", cst.ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    req.header.set("If-None-Match", "\"123\"")
    let (resp, _re_6_1) = cst.c.do(req)
    err = _re_6_1
    if err != nil {
        t.fatal(err)
    }
    let (b, _re_7_1) = io::read_all(resp.body)
    err = _re_7_1
    resp.body.close()
    if err != nil {
        t.fatal("reading Body:", err)
    }
    if b.length() != 0 {
        t.errorf("non-empty body")
    }
    {
        let g = resp.status_code
        let e = STATUS_NOT_MODIFIED
        if g != e {
            t.errorf("status mismatch: got %d, want %d", g, e)
        }
    }
    {
        let g = resp.content_length
        let e1 = (-1) as int64
        let e2 = 0 as int64
        if g != e1 and g != e2 {
            t.errorf("Content-Length mismatch: got %d, want %d or %d", g, e1, e2)
        }
    }
    if resp.header.get("Content-Type") != "" {
        t.errorf("Content-Type present, but it should not be")
    }
    if resp.header.get("Content-Encoding") != "" {
        t.errorf("Content-Encoding present, but it should not be")
    }
}

export function test_serve_index_html(t: &testing::T) {
    run(t, test_serve_index_html_inner)
}

function test_serve_index_html_inner(mutable t: &testing::T, mode: TestMode) {
    {
        let mutable i = 0
        while i < 2 {
            let mutable h: Handler = nil
            let mutable name: string = ""
            when i is {
                0 => {
                    h = file_server("." as Dir)
                    name = "Dir"
                }
                1 => {
                    h = file_server(fs(os::dir_fs(".")))
                    name = "DirFS"
                }
            }
            t.run(name, function(mutable t: &testing::T) {
                const WANT = "index.html says hello\n"
                let mutable ts = new_client_server_test(t, mode, h).ts
                for path in (([string]) { "/testdata/", "/testdata/index.html" }) {
                    let (res, mutable err) = ts.client().get(ts.url + path)
                    if err != nil {
                        t.fatal(err)
                    }
                    let (b, _re_8_1) = io::read_all(res.body)
                    err = _re_8_1
                    if err != nil {
                        t.fatal("reading Body:", err)
                    }
                    {
                        let s = b as string
                        if s != WANT {
                            t.errorf("for path %q got %q, want %q", path, s, WANT)
                        }
                    }
                    res.body.close()
                }
            })
            i += 1
        }
    }
}

export function test_serve_index_html_fs(t: &testing::T) {
    run(t, test_serve_index_html_fs_inner)
}

function test_serve_index_html_fs_inner(mutable t: &testing::T, mode: TestMode) {
    const WANT = "index.html says hello\n"
    let mutable ts = new_client_server_test(t, mode, file_server("." as Dir)).ts
    defer ts.close()
    for path in (([string]) { "/testdata/", "/testdata/index.html" }) {
        let (res, mutable err) = ts.client().get(ts.url + path)
        if err != nil {
            t.fatal(err)
        }
        let (b, _re_9_1) = io::read_all(res.body)
        err = _re_9_1
        if err != nil {
            t.fatal("reading Body:", err)
        }
        {
            let s = b as string
            if s != WANT {
                t.errorf("for path %q got %q, want %q", path, s, WANT)
            }
        }
        res.body.close()
    }
}

export function test_file_server_zero_byte(t: &testing::T) {
    run(t, test_file_server_zero_byte_inner)
}

function test_file_server_zero_byte_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, file_server("." as Dir))
    let (mutable req, mutable err) = new_request("GET", cst.ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    req.url.path = "/..\x00"
    let (res, _re_10_1) = cst.c.do(req)
    err = _re_10_1
    if err != nil {
        t.fatal(err)
    }
    defer res.body.close()
    if res.status_code == 200 {
        t.errorf("got status 200; want an error")
    }
}

export function test_file_server_null_byte(t: &testing::T) {
    run(t, test_file_server_null_byte_inner)
}

function test_file_server_null_byte_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, file_server("testdata" as Dir)).ts
    for path in (([string]) { "/file%00", "/%00", "/file/qwe/%00" }) {
        let (res, err) = ts.client().get(ts.url + path)
        if err != nil {
            t.fatal(err)
        }
        res.body.close()
        if res.status_code != 404 {
            t.errorf("Get(%q): got status %v, want 404", path, res.status_code)
        }
    }
}

export function test_file_server_names_escape(t: &testing::T) {
    run(t, test_file_server_names_escape_inner)
}

function test_file_server_names_escape_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, file_server("testdata" as Dir)).ts
    for path in (([string]) { "/../testdata/file", "/NUL" }) {
        let (res, err) = ts.client().get(ts.url + path)
        if err != nil {
            t.fatal(err)
        }
        res.body.close()
        if res.status_code < 400 or res.status_code > 599 {
            t.errorf("Get(%q): got status %v, want 4xx or 5xx", path, res.status_code)
        }
    }
}

struct FakeFileInfo {
    dir: boolean,
    basename: string,
    modtime: time::Time,
    ents: [&FakeFileInfo],
    contents: string,
    err: Error,
}

export function (f: &FakeFileInfo).name() -> string {
    return f.basename
}

export function (f: &FakeFileInfo).sys() -> any {
    return nil
}

export function (f: &FakeFileInfo).mod_time() -> time::Time {
    return f.modtime
}

export function (f: &FakeFileInfo).is_dir() -> boolean {
    return f.dir
}

export function (f: &FakeFileInfo).size() -> int64 {
    return f.contents.length() as int64
}

export function (f: &FakeFileInfo).mode() -> fs_pkg::FileMode {
    if f.dir {
        return 0o755 | fs_pkg::MODE_DIR
    }
    return 0o644
}

export function (f: &FakeFileInfo).string() -> string {
    return fs_pkg::format_file_info(f)
}

struct FakeFile {
    export read_seeker: io::ReadSeeker,
    fi: &FakeFileInfo,
    path: string,
    entpos: integer,
}

export function (self_recv: FakeFile).read(p: [byte]) -> (integer, Error) {
    return self_recv.read_seeker.read(p)
}

export function (self_recv: FakeFile).seek(offset: int64, whence: integer) -> (int64, Error) {
    return self_recv.read_seeker.seek(offset, whence)
}

export function (f: &FakeFile).close() -> Error {
    return nil
}

export function (f: &FakeFile).stat() -> (fs_pkg::FileInfo, Error) {
    return (f.fi, nil)
}

export function (mutable f: &FakeFile).readdir(count: integer) -> ([fs_pkg::FileInfo], Error) {
    if not f.fi.dir {
        return (nil, fs_pkg::err_invalid)
    }
    let mutable fis: [fs_pkg::FileInfo] = nil
    let mutable limit = f.entpos + count
    if count <= 0 or limit > f.fi.ents.length() {
        limit = f.fi.ents.length()
    }
    while f.entpos < limit {
        fis = fis.appending(f.fi.ents[f.entpos])
        f.entpos += 1
    }
    if fis.length() == 0 and count > 0 {
        return (fis, io::eof)
    } else {
        return (fis, nil)
    }
}

newtype FakeFS = {string: &FakeFileInfo}

export function (fsys: FakeFS).open(mutable name: string) -> (File, Error) {
    name = path::clean(name)
    let (f, ok) = fsys[name]
    if not ok {
        return (nil, fs_pkg::err_not_exist)
    }
    if f.err != nil {
        return (nil, f.err)
    }
    return (&FakeFile { read_seeker: strings::new_reader(f.contents), fi: f, path: name }, nil)
}

export function test_directory_if_not_modified(t: &testing::T) {
    run(t, test_directory_if_not_modified_inner)
}

function test_directory_if_not_modified_inner(mutable t: &testing::T, mode: TestMode) {
    const INDEX_CONTENTS = "I am a fake index.html file"
    let file_mod = time::unix(1000000000, 0).utc()
    let file_mod_str = file_mod.format(TIME_FORMAT)
    let dir_mod = time::unix(123, 0).utc()
    let mutable index_file = &FakeFileInfo { basename: "index.html", modtime: file_mod, contents: INDEX_CONTENTS }
    let fs: FakeFS = { "/": &FakeFileInfo { dir: true, modtime: dir_mod, ents: [index_file] }, "/index.html": index_file }
    let mod_done = Channel<struct {}>::new()
    let fs_handler = file_server(fs)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        fs_handler.serve_http(w, r)
        if r.header.get("If-Modified-Since") != "" and index_file.modtime.equal(file_mod) {
            index_file.modtime = index_file.modtime.add(1 * time::HOUR)
            mod_done.close()
        }
    } as HandlerFunc).ts
    let (mutable res, mutable err) = ts.client().get(ts.url)
    if err != nil {
        t.fatal(err)
    }
    let (b, _re_11_1) = io::read_all(res.body)
    err = _re_11_1
    if err != nil {
        t.fatal(err)
    }
    if b as string != INDEX_CONTENTS {
        t.fatalf("Got body %q; want %q", b, INDEX_CONTENTS)
    }
    res.body.close()
    let last_mod = res.header.get("Last-Modified")
    if last_mod != file_mod_str {
        t.fatalf("initial Last-Modified = %q; want %q", last_mod, file_mod_str)
    }
    let (req, _) = new_request("GET", ts.url, nil)
    req.header.set("If-Modified-Since", last_mod)
    let mutable c = ts.client()
    (res, err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    if res.status_code != 304 {
        t.fatalf("Code after If-Modified-Since request = %v; want 304", res.status_code)
    }
    res.body.close()
    mod_done.receive()
    (res, err) = c.do(req)
    if err != nil {
        t.fatal(err)
    }
    if res.status_code != 200 {
        t.fatalf("Code after second If-Modified-Since request = %v; want 200; res is %#v", res.status_code, res)
    }
    res.body.close()
}

function must_stat(mutable t: &testing::T, file_name: string) -> fs_pkg::FileInfo {
    let (fi, err) = os::stat(file_name)
    if err != nil {
        t.fatal(err)
    }
    return fi
}

export function test_serve_content(t: &testing::T) {
    run(t, test_serve_content_inner)
}

function test_serve_content_inner(mutable t: &testing::T, mode: TestMode) {
    struct ServeParam {
        name: string,
        modtime: time::Time,
        content: io::ReadSeeker,
        content_type: string,
        etag: string,
    }
    let servec = Channel<ServeParam>::new(1)
    let mutable ts = new_client_server_test(t, mode, function(w: ResponseWriter, r: &Request) {
        let p = servec.receive()
        if p.etag != "" {
            w.header().set("ETag", p.etag)
        }
        if p.content_type != "" {
            w.header().set("Content-Type", p.content_type)
        }
        serve_content(w, r, p.name, p.modtime, p.content)
    } as HandlerFunc).ts
    struct TestCase {
        file: string,
        content: io::ReadSeeker,
        modtime: time::Time,
        serve_e_tag: string,
        serve_content_type: string,
        req_header: {string: string},
        want_last_mod: string,
        want_content_type: string,
        want_content_range: string,
        want_status: integer,
    }
    let html_mod_time = must_stat(t, "testdata/index.html").mod_time()
    let tests: {string: TestCase} = {
        "no_last_modified": TestCase { file: "testdata/style.css", want_content_type: "text/css; charset=utf-8", want_status: 200 },
        "with_last_modified": TestCase {
            file: "testdata/index.html",
            want_content_type: "text/html; charset=utf-8",
            modtime: html_mod_time,
            want_last_mod: html_mod_time.utc().format(TIME_FORMAT),
            want_status: 200,
        },
        "not_modified_modtime": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"foo\"",
            modtime: html_mod_time,
            req_header: { "If-Modified-Since": html_mod_time.utc().format(TIME_FORMAT) },
            want_status: 304,
        },
        "not_modified_modtime_with_contenttype": TestCase {
            file: "testdata/style.css",
            serve_content_type: "text/css",
            serve_e_tag: "\"foo\"",
            modtime: html_mod_time,
            req_header: { "If-Modified-Since": html_mod_time.utc().format(TIME_FORMAT) },
            want_status: 304,
        },
        "not_modified_etag": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"foo\"",
            req_header: { "If-None-Match": "\"foo\"" },
            want_status: 304,
        },
        "not_modified_etag_no_seek": TestCase {
            content: PanicOnSeek { read_seeker: nil },
            serve_e_tag: "W/\"foo\"",
            req_header: { "If-None-Match": "\"baz\", W/\"foo\"" },
            want_status: 304,
        },
        "if_none_match_mismatch": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"foo\"",
            req_header: { "If-None-Match": "\"Foo\"" },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "if_none_match_malformed": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"foo\"",
            req_header: { "If-None-Match": "," },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "range_good": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "Range": "bytes=0-4" },
            want_status: STATUS_PARTIAL_CONTENT,
            want_content_type: "text/css; charset=utf-8",
            want_content_range: "bytes 0-4/8",
        },
        "range_match": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "Range": "bytes=0-4", "If-Range": "\"A\"" },
            want_status: STATUS_PARTIAL_CONTENT,
            want_content_type: "text/css; charset=utf-8",
            want_content_range: "bytes 0-4/8",
        },
        "range_match_weak_etag": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "W/\"A\"",
            req_header: { "Range": "bytes=0-4", "If-Range": "W/\"A\"" },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "range_no_overlap": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "Range": "bytes=10-20" },
            want_status: STATUS_REQUESTED_RANGE_NOT_SATISFIABLE,
            want_content_type: "text/plain; charset=utf-8",
            want_content_range: "bytes */8",
        },
        "range_no_match": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "Range": "bytes=0-4", "If-Range": "\"B\"" },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "range_with_modtime": TestCase {
            file: "testdata/style.css",
            modtime: time::date(2014, 6, 25, 17, 12, 18, 0, time::utc),
            req_header: { "Range": "bytes=0-4", "If-Range": "Wed, 25 Jun 2014 17:12:18 GMT" },
            want_status: STATUS_PARTIAL_CONTENT,
            want_content_type: "text/css; charset=utf-8",
            want_content_range: "bytes 0-4/8",
            want_last_mod: "Wed, 25 Jun 2014 17:12:18 GMT",
        },
        "range_with_modtime_mismatch": TestCase {
            file: "testdata/style.css",
            modtime: time::date(2014, 6, 25, 17, 12, 18, 0, time::utc),
            req_header: { "Range": "bytes=0-4", "If-Range": "Wed, 25 Jun 2014 17:12:19 GMT" },
            want_status: STATUS_OK,
            want_content_type: "text/css; charset=utf-8",
            want_last_mod: "Wed, 25 Jun 2014 17:12:18 GMT",
        },
        "range_with_modtime_nanos": TestCase {
            file: "testdata/style.css",
            modtime: time::date(2014, 6, 25, 17, 12, 18, 123, time::utc),
            req_header: { "Range": "bytes=0-4", "If-Range": "Wed, 25 Jun 2014 17:12:18 GMT" },
            want_status: STATUS_PARTIAL_CONTENT,
            want_content_type: "text/css; charset=utf-8",
            want_content_range: "bytes 0-4/8",
            want_last_mod: "Wed, 25 Jun 2014 17:12:18 GMT",
        },
        "unix_zero_modtime": TestCase {
            content: strings::new_reader("<html>foo"),
            modtime: time::unix(0, 0),
            want_status: STATUS_OK,
            want_content_type: "text/html; charset=utf-8",
        },
        "ifmatch_matches": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "If-Match": "\"Z\", \"A\"" },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "ifmatch_star": TestCase {
            file: "testdata/style.css",
            serve_e_tag: "\"A\"",
            req_header: { "If-Match": "*" },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
        },
        "ifmatch_failed": TestCase { file: "testdata/style.css", serve_e_tag: "\"A\"", req_header: { "If-Match": "\"B\"" }, want_status: 412 },
        "ifmatch_fails_on_weak_etag": TestCase { file: "testdata/style.css", serve_e_tag: "W/\"A\"", req_header: { "If-Match": "W/\"A\"" }, want_status: 412 },
        "if_unmodified_since_true": TestCase {
            file: "testdata/style.css",
            modtime: html_mod_time,
            req_header: { "If-Unmodified-Since": html_mod_time.utc().format(TIME_FORMAT) },
            want_status: 200,
            want_content_type: "text/css; charset=utf-8",
            want_last_mod: html_mod_time.utc().format(TIME_FORMAT),
        },
        "if_unmodified_since_false": TestCase {
            file: "testdata/style.css",
            modtime: html_mod_time,
            req_header: { "If-Unmodified-Since": html_mod_time.add(-2 * time::SECOND).utc().format(TIME_FORMAT) },
            want_status: 412,
            want_last_mod: html_mod_time.utc().format(TIME_FORMAT),
        },
    }
    for (test_name, tt) in tests {
        let mutable content_bytes: [byte] = nil
        {
            let (sr, ok) = try_as<&strings::Reader>(tt.content)
            if ok {
                let mutable err: Error = nil
                {
                    (content_bytes, err) = io::read_all(sr)
                    if err != nil {
                        t.fatal(err)
                    }
                }
            }
        }
        for method in (([string]) { "GET", "HEAD" }) {
            let mutable content: io::ReadSeeker = nil
            if tt.file != "" {
                let (mutable f, err) = os::open(tt.file)
                if err != nil {
                    t.fatalf("test %q: %v", test_name, err)
                }
                defer f.close()
                content = f
            } else {
                content = strings::new_reader(content_bytes as string)
            }
            servec.send(ServeParam {
                name: filepath::base(tt.file),
                content: content,
                modtime: tt.modtime,
                etag: tt.serve_e_tag,
                content_type: tt.serve_content_type,
            })
            let (req, mutable err) = new_request(method, ts.url, nil)
            if err != nil {
                t.fatal(err)
            }
            for (k, v) in tt.req_header {
                req.header.set(k, v)
            }
            let mutable c = ts.client()
            let (res, _re_12_1) = c.do(req)
            err = _re_12_1
            if err != nil {
                t.fatal(err)
            }
            io::copy(io::discard, res.body)
            res.body.close()
            if res.status_code != tt.want_status {
                t.errorf("test %q using %q: got status = %d; want %d", test_name, method, res.status_code, tt.want_status)
            }
            {
                let g = res.header.get("Content-Type")
                let e = tt.want_content_type
                if g != e {
                    t.errorf("test %q using %q: got content-type = %q, want %q", test_name, method, g, e)
                }
            }
            {
                let g = res.header.get("Content-Range")
                let e = tt.want_content_range
                if g != e {
                    t.errorf("test %q using %q: got content-range = %q, want %q", test_name, method, g, e)
                }
            }
            {
                let g = res.header.get("Last-Modified")
                let e = tt.want_last_mod
                if g != e {
                    t.errorf("test %q using %q: got last-modified = %q, want %q", test_name, method, g, e)
                }
            }
        }
    }
}

// Issue 12991
export function test_server_file_stat_error(mutable t: &testing::T) {
    let mutable rec = httptest::new_recorder()
    let (r, _) = new_request("GET", "http://foo/", nil)
    let redirect = false
    let name = "file.txt"
    let fs = Issue12991FS {}
    export_serve_file(rec, r, fs, name, redirect)
    {
        let body = rec.body.string()
        if not strings::contains(body, "403") or not strings::contains(body, "Forbidden") {
            t.errorf("wanted 403 forbidden message; got: %s", body)
        }
    }
}

struct Issue12991FS {}

export function (Issue12991FS).open(_: string) -> (File, Error) {
    return (Issue12991File {}, nil)
}

struct Issue12991File {
    export file: File,
}

export function (self_recv: Issue12991File).read(p: [byte]) -> (integer, Error) {
    return self_recv.file.read(p)
}

export function (self_recv: Issue12991File).readdir(count: integer) -> ([fs_pkg::FileInfo], Error) {
    return self_recv.file.readdir(count)
}

export function (self_recv: Issue12991File).seek(offset: int64, whence: integer) -> (int64, Error) {
    return self_recv.file.seek(offset, whence)
}

export function (Issue12991File).stat() -> (fs_pkg::FileInfo, Error) {
    return (nil, fs_pkg::err_permission)
}

export function (Issue12991File).close() -> Error {
    return nil
}

export function test_file_server_error_messages(t: &testing::T) {
    run(t, function(mutable t: &testing::T, mode: TestMode) {
        t.run("keepheaders=0", function(t: &testing::T) {
            test_file_server_error_messages_inner(t, mode, false)
        })
        t.run("keepheaders=1", function(t: &testing::T) {
            test_file_server_error_messages_inner(t, mode, true)
        })
    }, test_not_parallel)
}

function test_file_server_error_messages_inner(mutable t: &testing::T, mode: TestMode, keep_headers: boolean) {
    if keep_headers {
        t.setenv("GODEBUG", "httpservecontentkeepheaders=1")
    }
    let fs: FakeFS = { "/500": &FakeFileInfo { err: errors::new("random error") }, "/403": &FakeFileInfo { err: &fs_pkg::PathError { err: fs_pkg::err_permission } } }
    let server = file_server(fs)
    let h = function(w: http::ResponseWriter, r: &http::Request) {
        w.header().set("Etag", "étude")
        w.header().set("Cache-Control", "yes")
        w.header().set("Content-Type", "awesome")
        w.header().set("Last-Modified", "yesterday")
        server.serve_http(w, r)
    }
    let mutable ts = new_client_server_test(t, mode, h as http::HandlerFunc).ts
    let mutable c = ts.client()
    for code in (([integer]) { 403, 404, 500 }) {
        let (res, err) = c.get(fmt::sprintf("%s/%d", ts.url, code))
        if err != nil {
            t.errorf("Error fetching /%d: %v", code, err)
            continue
        }
        res.body.close()
        if res.status_code != code {
            t.errorf("GET /%d: StatusCode = %d; want %d", code, res.status_code, code)
        }
        for hdr in (([string]) { "Etag", "Last-Modified", "Cache-Control" }) {
            {
                let (v, got) = res.header[hdr]
                if got != keep_headers {
                    let mutable want = "not present"
                    if keep_headers {
                        want = "present"
                    }
                    t.errorf("GET /%d: Header[%q] = %q, want %v", code, hdr, v, want)
                }
            }
        }
    }
}

// verifies that sendfile is being used on Linux
export function test_linux_sendfile(mutable t: &testing::T) {
    set_parallel(t)
    defer after_test(t)
    if runtime::GOOS != "linux" {
        t.skip("skipping; linux-only test")
    }
    {
        let (_, err) = exec::look_path("strace")
        if err != nil {
            t.skip("skipping; strace not found in path")
        }
    }
    let (ln, mutable err) = net::listen("tcp", "127.0.0.1:0")
    if err != nil {
        t.fatal(err)
    }
    let (lnf, _re_13_1) = (assert_as<&net::TCPListener>(ln)).file()
    err = _re_13_1
    if err != nil {
        t.fatal(err)
    }
    defer ln.close()
    {
        let err = testenv::command(t, "strace", "-f", "-q", os::args[0], "-test.run=^$").run()
        if err != nil {
            t.skipf("skipping; failed to run strace: %v", err)
        }
    }
    let filename = fmt::sprintf("1kb-%d", os::getpid())
    let filepath = path::join(os::temp_dir(), filename)
    {
        let err = os::write_file(filepath, bytes::repeat(['a'], 1 << 10), 0o755)
        if err != nil {
            t.fatal(err)
        }
    }
    defer os::remove(filepath)
    let mutable buf = strings::Builder {}
    let mutable child = testenv::command(t, "strace", "-f", "-q", os::args[0], "-test.run=^test_linux_sendfile_child$")
    child.extra_files = child.extra_files.appending(lnf)
    child.env = ([string]) { "GO_WANT_HELPER_PROCESS=1" }.extend(os::environ())
    child.stdout = &buf
    child.stderr = &buf
    {
        let err = child.start()
        if err != nil {
            t.skipf("skipping; failed to start straced child: %v", err)
        }
    }
    let (res, _re_14_1) = get(fmt::sprintf("http://%s/%s", ln.addr(), filename))
    err = _re_14_1
    if err != nil {
        t.fatalf("http client error: %v", err)
    }
    (_, err) = io::copy(io::discard, res.body)
    if err != nil {
        t.fatalf("client body read error: %v", err)
    }
    res.body.close()
    post(fmt::sprintf("http://%s/quit", ln.addr()), "", nil)
    child.wait()
    let mutable rx = regexp::must_compile("\\b(n64:)?sendfile(64)?\\(")
    let out = buf.string()
    if not rx.match_string(out) {
        t.errorf("no sendfile system call found in:\n%s", out)
    }
}

function get_body(mutable t: &testing::T, test_name: string, mutable req: Request, mutable client: &Client) -> (&Response, [byte]) {
    let (r, mutable err) = client.do(&req)
    if err != nil {
        t.fatalf("%s: for URL %q, send error: %v", test_name, req.url.string(), err)
    }
    let (b, _re_15_1) = io::read_all(r.body)
    err = _re_15_1
    if err != nil {
        t.fatalf("%s: for URL %q, reading body: %v", test_name, req.url.string(), err)
    }
    return (r, b)
}

// test_linux_sendfile_child isn't a real test. It's used as a helper process
// for TestLinuxSendfile.
export function test_linux_sendfile_child(_: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") != "1" {
        return
    }
    defer os::exit(0)
    let fd3 = os::new_file(3, "ephemeral-port-listener")
    let (ln, mutable err) = net::file_listener(fd3)
    if err != nil {
        panic(err)
    }
    let mutable mux = new_serve_mux()
    mux.handle("/", file_server(os::temp_dir() as Dir))
    mux.handle_func("/quit", function(_: ResponseWriter, _: &Request) {
        os::exit(0)
    })
    let mutable s = &Server { handler: mux }
    err = s.serve(ln)
    if err != nil {
        panic(err)
    }
}

// Issues 18984, 49552: tests that requests for paths beyond files return not-found errors
export function test_file_server_not_dir_error(t: &testing::T) {
    run(t, function(mutable t: &testing::T, mode: TestMode) {
        t.run("Dir", function(t: &testing::T) {
            test_file_server_not_dir_error_inner(t, mode, function(path: string) -> FileSystem {
                return path as Dir
            })
        })
        t.run("FS", function(t: &testing::T) {
            test_file_server_not_dir_error_inner(t, mode, function(path: string) -> FileSystem {
                return fs(os::dir_fs(path))
            })
        })
    })
}

function test_file_server_not_dir_error_inner(mutable t: &testing::T, mode: TestMode, newfs: (string) -> FileSystem) {
    let mutable ts = new_client_server_test(t, mode, file_server(newfs("testdata"))).ts
    let (res, mutable err) = ts.client().get(ts.url + "/index.html/not-a-file")
    if err != nil {
        t.fatal(err)
    }
    res.body.close()
    if res.status_code != 404 {
        t.errorf("StatusCode = %v; want 404", res.status_code)
    }
    let test = function(name: string, fsys: FileSystem) {
        t.run(name, function(mutable t: &testing::T) {
            (_, err) = fsys.open("/index.html/not-a-file")
            if err == nil {
                t.fatal("err == nil; want != nil")
            }
            if not errors::is_(err, fs_pkg::err_not_exist) {
                t.errorf("err = %v; errors.Is(err, fs.ErrNotExist) = %v; want true", err, errors::is_(err, fs_pkg::err_not_exist))
            }
            (_, err) = fsys.open("/index.html/not-a-dir/not-a-file")
            if err == nil {
                t.fatal("err == nil; want != nil")
            }
            if not errors::is_(err, fs_pkg::err_not_exist) {
                t.errorf("err = %v; errors.Is(err, fs.ErrNotExist) = %v; want true", err, errors::is_(err, fs_pkg::err_not_exist))
            }
        })
    }
    let (abs_path, _re_16_1) = filepath::abs("testdata")
    err = _re_16_1
    if err != nil {
        t.fatal("get abs path:", err)
    }
    test("RelativePath", newfs("testdata"))
    test("AbsolutePath", newfs(abs_path))
}

export function test_file_server_clean_path(mutable t: &testing::T) {
    let tests: [struct { path: string, want_code: integer, want_open: [string] }] = [struct { path: string, want_code: integer, want_open: [string] } { path: "/", want_code: 200, want_open: ["/", "/index.html"] }, struct { path: string, want_code: integer, want_open: [string] } { path: "/dir", want_code: 301, want_open: ["/dir"] }, struct { path: string, want_code: integer, want_open: [string] } { path: "/dir/", want_code: 200, want_open: ["/dir", "/dir/index.html"] }]
    for tt in tests {
        let mutable log: [string] = nil
        let rr = httptest::new_recorder()
        let (req, _) = new_request("GET", "http://foo.localhost" + tt.path, nil)
        file_server(FileServerCleanPathDir { log: &log }).serve_http(rr, req)
        if not slices::equal(log, tt.want_open) {
            t.logf("For %s: Opens = %q; want %q", tt.path, log, tt.want_open)
        }
        if rr.code != tt.want_code {
            t.logf("For %s: Response code = %d; want %d", tt.path, rr.code, tt.want_code)
        }
    }
}

struct FileServerCleanPathDir {
    log: &[string],
}

export function (mutable d: FileServerCleanPathDir).open(path: string) -> (File, Error) {
    *d.log = (*d.log).appending(path)
    if path == "/" or path == "/dir" or path == "/dir/" {
        return ("." as Dir).open(".")
    }
    return (nil, fs_pkg::err_not_exist)
}

struct PanicOnSeek {
    export read_seeker: io::ReadSeeker,
}

export function (self_recv: PanicOnSeek).read(p: [byte]) -> (integer, Error) {
    return self_recv.read_seeker.read(p)
}

export function (self_recv: PanicOnSeek).seek(offset: int64, whence: integer) -> (int64, Error) {
    return self_recv.read_seeker.seek(offset, whence)
}

export function test_scan_e_tag(mutable t: &testing::T) {
    let tests: [struct { in: string, want_e_tag: string, want_remain: string }] = [
        struct { in: string, want_e_tag: string, want_remain: string } { in: "W/\"etag-1\"", want_e_tag: "W/\"etag-1\"", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "\"etag-2\"", want_e_tag: "\"etag-2\"", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "\"etag-1\", \"etag-2\"", want_e_tag: "\"etag-1\"", want_remain: ", \"etag-2\"" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "", want_e_tag: "", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "W/", want_e_tag: "", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "W/\"truc", want_e_tag: "", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "w/\"case-sensitive\"", want_e_tag: "", want_remain: "" },
        struct { in: string, want_e_tag: string, want_remain: string } { in: "\"spaced etag\"", want_e_tag: "", want_remain: "" }
    ]
    for test in tests {
        let (etag, remain) = export_scan_e_tag(test.in)
        if etag != test.want_e_tag or remain != test.want_remain {
            t.errorf("scanETag(%q)=%q %q, want %q %q", test.in, etag, remain, test.want_e_tag, test.want_remain)
        }
    }
}

// Issue 40940: Ensure that we only accept non-negative suffix-lengths
// in "Range": "bytes=-N", and should reject "bytes=--2".
export function test_serve_file_rejects_invalid_suffix_lengths(t: &testing::T) {
    run(t, test_serve_file_rejects_invalid_suffix_lengths_inner, ([TestMode]) { HTTP1_MODE, HTTPS1_MODE, HTTP2_MODE })
}

function test_serve_file_rejects_invalid_suffix_lengths_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable cst = new_client_server_test(t, mode, file_server("testdata" as Dir)).ts
    let tests: [struct { r: string, want_code: integer, want_body: string }] = [
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=--6", want_code: 416, want_body: "invalid range\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=--0", want_code: 416, want_body: "invalid range\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=---0", want_code: 416, want_body: "invalid range\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=-6", want_code: 206, want_body: "hello\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=6-", want_code: 206, want_body: "html says hello\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=-6-", want_code: 416, want_body: "invalid range\n" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=-0", want_code: 206, want_body: "" },
        struct { r: string, want_code: integer, want_body: string } { r: "bytes=", want_code: 200, want_body: "index.html says hello\n" }
    ]
    for tt in tests {
        t.run(tt.r, function(mutable t: &testing::T) {
            let (req, mutable err) = new_request("GET", cst.url + "/index.html", nil)
            if err != nil {
                t.fatal(err)
            }
            req.header.set("Range", tt.r)
            let (res, _re_17_1) = cst.client().do(req)
            err = _re_17_1
            if err != nil {
                t.fatal(err)
            }
            {
                let g = res.status_code
                let w = tt.want_code
                if g != w {
                    t.errorf("StatusCode mismatch: got %d want %d", g, w)
                }
            }
            let (slurp, _re_18_1) = io::read_all(res.body)
            err = _re_18_1
            res.body.close()
            if err != nil {
                t.fatal(err)
            }
            {
                let g = slurp as string
                let w = tt.want_body
                if g != w {
                    t.fatalf("Content mismatch:\nGot:  %q\nWant: %q", g, w)
                }
            }
        })
    }
}

export function test_file_server_methods(t: &testing::T) {
    run(t, test_file_server_methods_inner)
}

function test_file_server_methods_inner(mutable t: &testing::T, mode: TestMode) {
    let mutable ts = new_client_server_test(t, mode, file_server("testdata" as Dir)).ts
    let (file, err) = os::read_file(TEST_FILE)
    if err != nil {
        t.fatal("reading file:", err)
    }
    for method in (([string]) { METHOD_GET, METHOD_HEAD, METHOD_POST, METHOD_PUT, METHOD_PATCH, METHOD_DELETE, METHOD_OPTIONS, METHOD_TRACE }) {
        let (req, _) = new_request(method, ts.url + "/file", nil)
        t.log(req.url)
        let (res, mutable err) = ts.client().do(req)
        if err != nil {
            t.fatal(err)
        }
        let (body, _re_19_1) = io::read_all(res.body)
        err = _re_19_1
        res.body.close()
        if err != nil {
            t.fatal(err)
        }
        let mutable want_body = file
        if method == METHOD_HEAD {
            want_body = nil
        }
        if not bytes::equal(body, want_body) {
            t.fatalf("%v: got body %q, want %q", method, body, want_body)
        }
        {
            let got = res.header.get("Content-Length")
            let want = fmt::sprint(file.length())
            if got != want {
                t.fatalf("%v: got Content-Length %q, want %q", method, got, want)
            }
        }
    }
}

export function test_file_server_fs(mutable t: &testing::T) {
    let filename = "index.html"
    let contents = "index.html says hello" as [byte]
    let fsys: fstest::MapFS = { filename: &fstest::MapFile { data: contents } }
    let mutable ts = new_client_server_test(t, HTTP1_MODE, file_server_fs(fsys)).ts
    defer ts.close()
    let (res, mutable err) = ts.client().get(ts.url + "/" + filename)
    if err != nil {
        t.fatal(err)
    }
    let (b, _re_20_1) = io::read_all(res.body)
    err = _re_20_1
    if err != nil {
        t.fatal("reading Body:", err)
    }
    {
        let s = b as string
        if s != contents as string {
            t.errorf("for path %q got %q, want %q", filename, s, contents)
        }
    }
    res.body.close()
}

export function test_serve_file_fs(mutable t: &testing::T) {
    let filename = "index.html"
    let contents = "index.html says hello" as [byte]
    let fsys: fstest::MapFS = { filename: &fstest::MapFile { data: contents } }
    let mutable ts = new_client_server_test(t, HTTP1_MODE, function(w: ResponseWriter, r: &Request) {
        serve_file_fs(w, r, fsys, filename)
    } as HandlerFunc).ts
    defer ts.close()
    let (res, mutable err) = ts.client().get(ts.url + "/" + filename)
    if err != nil {
        t.fatal(err)
    }
    let (b, _re_21_1) = io::read_all(res.body)
    err = _re_21_1
    if err != nil {
        t.fatal("reading Body:", err)
    }
    {
        let s = b as string
        if s != contents as string {
            t.errorf("for path %q got %q, want %q", filename, s, contents)
        }
    }
    res.body.close()
}

export function test_serve_file_zipping_response_writer(mutable t: &testing::T) {
    let filename = "index.html"
    let contents = "contents will be sent with Content-Encoding: gzip" as [byte]
    let fsys: fstest::MapFS = { filename: &fstest::MapFile { data: contents } }
    let mutable ts = new_client_server_test(t, HTTP1_MODE, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Encoding", "gzip")
        let mutable gzw = gzip::new_writer(w)
        defer gzw.close()
        serve_file_fs(GzipResponseWriter { w: gzw, response_writer: w }, r, fsys, filename)
    } as HandlerFunc).ts
    defer ts.close()
    let (res, mutable err) = ts.client().get(ts.url + "/" + filename)
    if err != nil {
        t.fatal(err)
    }
    let (b, _re_22_1) = io::read_all(res.body)
    err = _re_22_1
    if err != nil {
        t.fatal("reading Body:", err)
    }
    {
        let s = b as string
        if s != contents as string {
            t.errorf("for path %q got %q, want %q", filename, s, contents)
        }
    }
    res.body.close()
}

struct GzipResponseWriter {
    export response_writer: ResponseWriter,
    w: &gzip::Writer,
}

export function (self_recv: GzipResponseWriter).header() -> http::Header {
    return self_recv.response_writer.header()
}

export function (self_recv: GzipResponseWriter).write_header(status_code: integer) {
    self_recv.response_writer.write_header(status_code)
}

export function (mutable grw: GzipResponseWriter).write(b: [byte]) -> (integer, Error) {
    return grw.w.write(b)
}

export function (mutable grw: GzipResponseWriter).flush() {
    grw.w.flush()
    {
        let (fw, ok) = try_as<http::Flusher>(grw.response_writer)
        if ok {
            fw.flush()
        }
    }
}

// Issue 63769
export function test_file_server_dir_with_root_file(t: &testing::T) {
    run(t, test_file_server_dir_with_root_file_inner)
}

function test_file_server_dir_with_root_file_inner(mutable t: &testing::T, mode: TestMode) {
    let test_dir_file = function(mutable t: &testing::T, h: Handler) {
        let mutable ts = new_client_server_test(t, mode, h).ts
        defer ts.close()
        let (res, err) = ts.client().get(ts.url)
        if err != nil {
            t.fatal(err)
        }
        {
            let g = res.status_code
            let w = STATUS_INTERNAL_SERVER_ERROR
            if g != w {
                t.errorf("StatusCode mismatch: got %d, want: %d", g, w)
            }
        }
        res.body.close()
    }
    t.run("FileServer", function(t: &testing::T) {
        test_dir_file(t, file_server("testdata/index.html" as Dir))
    })
    t.run("FileServerFS", function(t: &testing::T) {
        test_dir_file(t, file_server_fs(os::dir_fs("testdata/index.html")))
    })
}

export function test_serve_content_headers_with_error(mutable t: &testing::T) {
    t.run("keepheaders=0", function(t: &testing::T) {
        test_serve_content_headers_with_error_inner(t, false)
    })
    t.run("keepheaders=1", function(t: &testing::T) {
        test_serve_content_headers_with_error_inner(t, true)
    })
}

function test_serve_content_headers_with_error_inner(mutable t: &testing::T, keep_headers: boolean) {
    if keep_headers {
        t.setenv("GODEBUG", "httpservecontentkeepheaders=1")
    }
    let contents = "content" as [byte]
    let mutable ts = new_client_server_test(t, HTTP1_MODE, function(w: ResponseWriter, r: &Request) {
        w.header().set("Content-Type", "application/octet-stream")
        w.header().set("Content-Length", strconv::itoa(contents.length()))
        w.header().set("Content-Encoding", "gzip")
        w.header().set("Etag", "\"abcdefgh\"")
        w.header().set("Last-Modified", "Wed, 21 Oct 2015 07:28:00 GMT")
        w.header().set("Cache-Control", "immutable")
        w.header().set("Other-Header", "test")
        serve_content(w, r, "", time::Time {}, bytes::new_reader(contents))
    } as HandlerFunc).ts
    defer ts.close()
    let (req, mutable err) = new_request("GET", ts.url, nil)
    if err != nil {
        t.fatal(err)
    }
    req.header.set("Range", "bytes=100-10000")
    let mutable c = ts.client()
    let (res, _re_23_1) = c.do(req)
    err = _re_23_1
    if err != nil {
        t.fatal(err)
    }
    let (out, _) = io::read_all(res.body)
    res.body.close()
    let if_kept = function(s: string) -> string {
        if keep_headers {
            return s
        }
        return ""
    }
    {
        let g = res.status_code
        let e = 416
        if g != e {
            t.errorf("got status = %d; want %d", g, e)
        }
    }
    {
        let g = out as string
        let e = "invalid range: failed to overlap\n"
        if g != e {
            t.errorf("got body = %q; want %q", g, e)
        }
    }
    {
        let g = res.header.get("Content-Type")
        let e = "text/plain; charset=utf-8"
        if g != e {
            t.errorf("got content-type = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Content-Length")
        let e = strconv::itoa(out.length())
        if g != e {
            t.errorf("got content-length = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Content-Encoding")
        let e = if_kept("gzip")
        if g != e {
            t.errorf("got content-encoding = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Etag")
        let e = if_kept("\"abcdefgh\"")
        if g != e {
            t.errorf("got etag = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Last-Modified")
        let e = if_kept("Wed, 21 Oct 2015 07:28:00 GMT")
        if g != e {
            t.errorf("got last-modified = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Cache-Control")
        let e = if_kept("immutable")
        if g != e {
            t.errorf("got cache-control = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Content-Range")
        let e = "bytes */7"
        if g != e {
            t.errorf("got content-range = %q, want %q", g, e)
        }
    }
    {
        let g = res.header.get("Other-Header")
        let e = "test"
        if g != e {
            t.errorf("got other-header = %q, want %q", g, e)
        }
    }
}
