// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module zip_test

import archive.zip
import bytes
import crypto.sha256
import encoding.hex
import errors
import fmt
import x.build
import x.build.constraint
import io
import maps
import os
import os.exec
import path
import path.filepath
import runtime
import slices
import strings
import sync
import sync.atomic
import testing
import time
import "golang.org/x/mod/module" as module_val
import "golang.org/x/mod/sumdb/dirhash"
import "golang.org/x/mod/zip" as modzip
import "golang.org/x/tools/txtar"

const EMPTY_HASH = "h1:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU="

let mutable git_once: struct { path: string, err: Error, export sync::Once }

function init() {
    if (os::getenv("GO_BUILDER_NAME") != "") or (os::getenv("GIT_TRACE_CURL") == "1") {
        os::setenv("GIT_TRACE_CURL", "1")
        os::setenv("GIT_TRACE_CURL_NO_DATA", "1")
        os::setenv("GIT_REDACT_COOKIES", "o,SSO,GSSO_Uberproxy")
    }
}

// gitPath returns the path to a usable "git" command,
// or a non-nil error.
function git_path() -> (string, Error) {
    git_once.do(function() {
        let (path_1, err) = exec::look_path("git")
        if err != nil {
            git_once.err = err
            return
        }
        if runtime::GOOS == "plan9" {
            git_once.err = errors::new("plan9 git does not support the full git command line")
        }
        git_once.path = path_1
    })
    return (git_once.path, git_once.err)
}

function must_have_git(t: testing::TB) {
    {
        let (_, err) = git_path()
        if err != nil {
            t.helper()
            t.skipf("skipping: %v", err)
        }
    }
}

struct TestParams {
    path: string,
    version: string,
    want_err: string,
    hash: string,
    archive: &txtar::Archive,
}

// readTest loads a test from a txtar file. The comment section of the file
// should contain lines with key=value pairs. Valid keys are the field names
// from testParams.
function read_test(file: string) -> (TestParams, Error) {
    let mutable test: TestParams = TestParams {}
    let mutable err: Error = nil
    (test.archive, err) = txtar::parse_file(file)
    if err != nil {
        return (TestParams {}, err)
    }
    let lines = strings::split((test.archive.comment as string), "\n")
    for (n, line) in lines {
        n += 1
        {
            let i = strings::index_byte(line, '#')
            if i >= 0 {
                line = line[..<i]
            }
        }
        line = strings::trim_space(line)
        if line == "" {
            continue
        }
        let (before, after, ok) = strings::cut(line, "=")
        if not ok {
            return (TestParams {}, fmt::errorf("%s:%d: missing = separator", file, n))
        }
        let (key, value) = (strings::trim_space(before), strings::trim_space(after))
        when key is {
            "path" => {
                test.path = value
            }
            "version" => {
                test.version = value
            }
            "wantErr" => {
                test.want_err = value
            }
            "hash" => {
                test.hash = value
            }
            _ => {
                return (TestParams {}, fmt::errorf("%s:%d: unknown key %q", file, n, key))
            }
        }
    }
    return (test, nil)
}

function extract_txtar_to_temp_dir(t: testing::TB, arc: &txtar::Archive) -> (string, Error) {
    let mutable dir: string = ""
    dir = t.temp_dir()
    for f in arc.files {
        let file_path = filepath::join(dir, f.name)
        {
            let err_1 = os::mkdir_all(filepath::dir(file_path), 0777)
            if err_1 != nil {
                dir = ""
                return (dir, err_1)
            }
        }
        {
            let err_2 = os::write_file(file_path, f.data, 0666)
            if err_2 != nil {
                dir = ""
                return (dir, err_2)
            }
        }
    }
    dir = dir
    return (dir, nil)
}

function extract_txtar_to_temp_zip(t: &testing::T, arc: &txtar::Archive) -> (string, Error) {
    let mutable zip_path: string = ""
    let mutable err: Error = nil
    function() {
        zip_path = filepath::join(t.temp_dir(), "txtar.zip")
        let (zip_file, _tmp) = os::create(zip_path)
        err = _tmp
        if err != nil {
            (zip_path, err) = ("", err)
            return
        }
        defer function() {
            {
                let cerr = zip_file.close()
                if (err == nil) and (cerr != nil) {
                    err = cerr
                }
            }
        }()
        let zw = zip::new_writer(zip_file)
        for f in arc.files {
            let (zf, mutable err_1) = zw.create(f.name)
            if err_1 != nil {
                (zip_path, err) = ("", err_1)
                return
            }
            {
                let (_, mutable err_2) = zf.write(f.data)
                if err_2 != nil {
                    (zip_path, err) = ("", err_2)
                    return
                }
            }
        }
        {
            let mutable err_3 = zw.close()
            if err_3 != nil {
                (zip_path, err) = ("", err_3)
                return
            }
        }
        (zip_path, err) = (zip_file.name(), nil)
        return
    }()
    return (zip_path, err)
}

struct FakeFile {
    name: string,
    size: uint64,
    data: [byte],
}

export function (f: FakeFile).path() -> string {
    return f.name
}

export function (f: FakeFile).lstat() -> (os::FileInfo, Error) {
    return (FakeFileInfo { f: f }, nil)
}

export function (f: FakeFile).open() -> (io::ReadCloser, Error) {
    if f.data != nil {
        return (io::nop_closer(bytes::new_reader(f.data)), nil)
    }
    if f.size >= ((modzip::MAX_ZIP_FILE << 1) as uint64) {
        return (nil, fmt::errorf("cannot open fakeFile of size %d", f.size))
    }
    return (io::nop_closer(io::limit_reader(ZeroReader {}, (f.size as int64))), nil)
}

struct FakeFileInfo {
    f: FakeFile,
}

export function (fi: FakeFileInfo).name() -> string {
    return path::base(fi.f.name)
}

export function (fi: FakeFileInfo).size() -> int64 {
    return (fi.f.size as int64)
}

export function (fi: FakeFileInfo).mode() -> os::FileMode {
    return 0644
}

export function (fi: FakeFileInfo).mod_time() -> time::Time {
    return time::Time {}
}

export function (fi: FakeFileInfo).is_dir() -> boolean {
    return false
}

export function (fi: FakeFileInfo).sys() -> any {
    return nil
}

struct ZeroReader {
}

export function (r: ZeroReader).read(mutable b: [byte]) -> (integer, Error) {
    for i in 0..<b.length() {
        b[i] = 0
    }
    return (b.length(), nil)
}

function format_checked_files(cf: modzip::CheckedFiles) -> string {
    let buf = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
    fmt::fprintf(buf, "valid:\n")
    for f in cf.valid {
        fmt::fprintln(buf, f)
    }
    fmt::fprintf(buf, "\nomitted:\n")
    for f_1 in cf.omitted {
        fmt::fprintf(buf, "%s: %v\n", f_1.path, f_1.err)
    }
    fmt::fprintf(buf, "\ninvalid:\n")
    for f_2 in cf.invalid {
        fmt::fprintf(buf, "%s: %v\n", f_2.path, f_2.err)
    }
    return buf.string()
}

// TestCheckFiles verifies behavior of CheckFiles. Note that CheckFiles is also
// covered by TestCreate, TestCreateDir, and TestCreateSizeLimits, so this test
// focuses on how multiple errors and omissions are reported, rather than trying
// to cover every case.
export function test_check_files(t: &testing::T) {
    let (test_paths, err) = filepath::glob(filepath::from_slash("testdata/check_files/*.txt"))
    if err != nil {
        t.fatal(err)
    }
    for test_path in test_paths {
        let name = strings::trim_suffix(filepath::base(test_path), ".txt")
        t.run(name, function(t_1: &testing::T) {
            t_1.parallel()
            let (test, err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let mutable files = ([modzip::File])::with_capacity(test.archive.files.length())
            let mutable want: string = ""
            for tf in test.archive.files {
                if tf.name == "want" {
                    want = (tf.data as string)
                    continue
                }
                files = files.appending(FakeFile { name: tf.name, size: (tf.data.length() as uint64), data: tf.data })
            }
            let (cf, _) = modzip::check_files(files)
            let got = format_checked_files(cf)
            if got != want {
                t_1.errorf("got:\n%s\n\nwant:\n%s", got, want)
            }
            let mutable got_err: string = ""
            let mutable want_err: string = ""
            if cf.invalid.length() > 0 {
                want_err = (cf.invalid as modzip::FileErrorList).error()
            }
            {
                let err_2 = cf.err()
                if err_2 != nil {
                    got_err = err_2.error()
                }
            }
            if got_err != want_err {
                t_1.errorf("got error:\n%s\n\nwant error:\n%s", got_err, want_err)
            }
        })
    }
}

export function test_path_depth_limit(t: &testing::T) {
    let tests = ([struct { name: string, path: string, want_err: boolean }]) { struct { name: string, path: string, want_err: boolean } { name: "maxDepth", path: strings::repeat("A/", 512) + "x.go", want_err: false }, struct { name: string, path: string, want_err: boolean } { name: "tooDeep", path: strings::repeat("b/", 513) + "x.go", want_err: true } }
    for tc in tests {
        let (_, mutable err) = modzip::check_files(([modzip::File]) { FakeFile { name: tc.path } })
        if (err != nil) != tc.want_err {
            t.errorf("CheckFiles(%s): err = %v, wantErr = %v", tc.name, err, tc.want_err)
        }
    }
    let m = module_val::Version { path: "example.com/m", version: "v1.0.0" }
    for tc_1 in tests {
        let (zip_path, mutable err_1) = extract_txtar_to_temp_zip(t, &txtar::Archive { files: ([txtar::File]) { txtar::File { name: m.string() + "/" + tc_1.path } } })
        if err_1 != nil {
            t.fatal(err_1)
        }
        (_, err_1) = modzip::check_zip(m, zip_path)
        if (err_1 != nil) != tc_1.want_err {
            t.errorf("CheckZip(%s): err = %v, wantErr = %v", tc_1.name, err_1, tc_1.want_err)
        }
    }
}

// TestCheckDir verifies behavior of the CheckDir function. Note that CheckDir
// relies on CheckFiles and listFilesInDir (called by CreateFromDir), so this
// test focuses on how multiple errors and omissions are reported, rather than
// trying to cover every case.
export function test_check_dir(t: &testing::T) {
    let (test_paths, mutable err) = filepath::glob(filepath::from_slash("testdata/check_dir/*.txt"))
    if err != nil {
        t.fatal(err)
    }
    for test_path in test_paths {
        let name = strings::trim_suffix(filepath::base(test_path), ".txt")
        t.run(name, function(t_1: &testing::T) {
            t_1.parallel()
            let (mutable test, mutable err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let mutable want: string = ""
            for (i, f) in test.archive.files {
                if f.name == "want" {
                    want = (f.data as string)
                    test.archive.files = test.archive.files[..<i].extend(test.archive.files[i + 1..])
                    break
                }
            }
            let (tmp_dir, _tmp) = extract_txtar_to_temp_dir(t_1, test.archive)
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (cf, _tmp_1) = modzip::check_dir(tmp_dir)
            err_1 = _tmp_1
            if (err_1 != nil) and (err_1.error() != cf.err().error()) {
                t_1.fatal(err_1)
            }
            let rep = strings::new_replacer(tmp_dir, "$work", "'\\''", "'\\''", (os::PATH_SEPARATOR as string), "/")
            let got = rep.replace(format_checked_files(cf))
            if got != want {
                t_1.errorf("got:\n%s\n\nwant:\n%s", got, want)
            }
            let mutable got_err: string = ""
            let mutable want_err: string = ""
            if cf.invalid.length() > 0 {
                want_err = (cf.invalid as modzip::FileErrorList).error()
            }
            {
                let mutable err_2 = cf.err()
                if err_2 != nil {
                    got_err = err_2.error()
                }
            }
            if got_err != want_err {
                t_1.errorf("got error:\n%s\n\nwant error:\n%s", got_err, want_err)
            }
        })
    }
}

// TestCheckZip verifies behavior of CheckZip. Note that CheckZip is also
// covered by TestUnzip, so this test focuses on how multiple errors are
// reported, rather than trying to cover every case.
export function test_check_zip(t: &testing::T) {
    let (test_paths, mutable err) = filepath::glob(filepath::from_slash("testdata/check_zip/*.txt"))
    if err != nil {
        t.fatal(err)
    }
    for test_path in test_paths {
        let name = strings::trim_suffix(filepath::base(test_path), ".txt")
        t.run(name, function(t_1: &testing::T) {
            t_1.parallel()
            let (mutable test, mutable err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let mutable want: string = ""
            for (i, f) in test.archive.files {
                if f.name == "want" {
                    want = (f.data as string)
                    test.archive.files = test.archive.files[..<i].extend(test.archive.files[i + 1..])
                    break
                }
            }
            let (tmp_zip_path, _tmp) = extract_txtar_to_temp_zip(t_1, test.archive)
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let m = module_val::Version { path: test.path, version: test.version }
            let (cf, _tmp_1) = modzip::check_zip(m, tmp_zip_path)
            err_1 = _tmp_1
            if (err_1 != nil) and (err_1.error() != cf.err().error()) {
                t_1.fatal(err_1)
            }
            let got = format_checked_files(cf)
            if got != want {
                t_1.errorf("got:\n%s\n\nwant:\n%s", got, want)
            }
            let mutable got_err: string = ""
            let mutable want_err: string = ""
            if cf.invalid.length() > 0 {
                want_err = (cf.invalid as modzip::FileErrorList).error()
            }
            {
                let mutable err_2 = cf.err()
                if err_2 != nil {
                    got_err = err_2.error()
                }
            }
            if got_err != want_err {
                t_1.errorf("got error:\n%s\n\nwant error:\n%s", got_err, want_err)
            }
        })
    }
}

export function test_create(t: &testing::T) {
    let test_dir = filepath::from_slash("testdata/create")
    let (test_entries, mutable err) = os::read_dir(test_dir)
    if err != nil {
        t.fatal(err)
    }
    for test_entry in test_entries {
        let base = filepath::base(test_entry.name())
        if filepath::ext(base) != ".txt" {
            continue
        }
        t.run(base[..<base.length() - ".txt".length()], function(t_1: &testing::T) {
            t_1.parallel()
            let test_path = filepath::join(test_dir, test_entry.name())
            let (test, mutable err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (tmp_zip, _tmp) = os::create_temp(t_1.temp_dir(), "TestCreate-*.zip")
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let tmp_zip_path = tmp_zip.name()
            defer tmp_zip.close()
            let m = module_val::Version { path: test.path, version: test.version }
            let mutable files = ([modzip::File])::with_length(test.archive.files.length())
            for (i, tf) in test.archive.files {
                files[i] = FakeFile { name: tf.name, size: (tf.data.length() as uint64), data: tf.data }
            }
            {
                let mutable err_2 = modzip::create(tmp_zip, m, files)
                if err_2 != nil {
                    if test.want_err == "" {
                        t_1.fatalf("unexpected error: %v", err_2)
                    } else if not strings::contains(err_2.error(), test.want_err) {
                        t_1.fatalf("got error %q; want error containing %q", err_2.error(), test.want_err)
                    } else {
                        return
                    }
                } else if test.want_err != "" {
                    t_1.fatalf("unexpected success; wanted error containing %q", test.want_err)
                }
            }
            {
                let mutable err_3 = tmp_zip.close()
                if err_3 != nil {
                    t_1.fatal(err_3)
                }
            }
            {
                let (hash, mutable err_4) = dirhash::hash_zip(tmp_zip_path, dirhash::hash1)
                if err_4 != nil {
                    t_1.fatal(err_4)
                } else if hash != test.hash {
                    t_1.fatalf("got hash: %q\nwant: %q", hash, test.hash)
                }
            }
        })
    }
}

export function test_create_from_dir(t: &testing::T) {
    let test_dir = filepath::from_slash("testdata/create_from_dir")
    let (test_entries, mutable err) = os::read_dir(test_dir)
    if err != nil {
        t.fatal(err)
    }
    for test_entry in test_entries {
        let base = filepath::base(test_entry.name())
        if filepath::ext(base) != ".txt" {
            continue
        }
        t.run(base[..<base.length() - ".txt".length()], function(t_1: &testing::T) {
            t_1.parallel()
            let test_path = filepath::join(test_dir, test_entry.name())
            let (test, mutable err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (tmp_dir, _tmp) = extract_txtar_to_temp_dir(t_1, test.archive)
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (tmp_zip, _tmp_1) = os::create_temp(t_1.temp_dir(), "TestCreateFromDir-*.zip")
            err_1 = _tmp_1
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let tmp_zip_path = tmp_zip.name()
            defer tmp_zip.close()
            let m = module_val::Version { path: test.path, version: test.version }
            {
                let mutable err_2 = modzip::create_from_dir(tmp_zip, m, tmp_dir)
                if err_2 != nil {
                    if test.want_err == "" {
                        t_1.fatalf("unexpected error: %v", err_2)
                    } else if not strings::contains(err_2.error(), test.want_err) {
                        t_1.fatalf("got error %q; want error containing %q", err_2, test.want_err)
                    } else {
                        return
                    }
                } else if test.want_err != "" {
                    t_1.fatalf("unexpected success; want error containing %q", test.want_err)
                }
            }
            {
                let (hash, mutable err_3) = dirhash::hash_zip(tmp_zip_path, dirhash::hash1)
                if err_3 != nil {
                    t_1.fatal(err_3)
                } else if hash != test.hash {
                    t_1.fatalf("got hash: %q\nwant: %q", hash, test.hash)
                }
            }
        })
    }
}

export function test_create_from_dir_special(t: &testing::T) {
    for test in ([struct { desc: string, setup: (t: &testing::T, tmp_dir: string) -> string, want_hash: string }]) { struct { desc: string, setup: (t: &testing::T, tmp_dir: string) -> string, want_hash: string } { desc: "ignore_empty_dir", setup: function(t_1: &testing::T, tmp_dir: string) -> string {
        {
            let err = os::mkdir(filepath::join(tmp_dir, "empty"), 0777)
            if err != nil {
                t_1.fatal(err)
            }
        }
        return tmp_dir
    }, want_hash: EMPTY_HASH }, struct { desc: string, setup: (t: &testing::T, tmp_dir: string) -> string, want_hash: string } { desc: "ignore_symlink", setup: function(t_2: &testing::T, tmp_dir_1: string) -> string {
        {
            let err_1 = os::symlink(tmp_dir_1, filepath::join(tmp_dir_1, "link"))
            if err_1 != nil {
                when runtime::GOOS is {
                    "aix" | "android" | "darwin" | "dragonfly" | "freebsd" | "illumos" | "ios" | "js" | "linux" | "netbsd" | "openbsd" | "solaris" => {
                        t_2.fatal(err_1)
                    }
                    _ => {
                        t_2.skipf("could not create symlink: %v", err_1)
                    }
                }
            }
        }
        return tmp_dir_1
    }, want_hash: EMPTY_HASH }, struct { desc: string, setup: (t: &testing::T, tmp_dir: string) -> string, want_hash: string } { desc: "dir_is_vendor", setup: function(t_3: &testing::T, tmp_dir_2: string) -> string {
        let vendor_dir = filepath::join(tmp_dir_2, "vendor")
        {
            let err_2 = os::mkdir(vendor_dir, 0777)
            if err_2 != nil {
                t_3.fatal(err_2)
            }
        }
        let go_mod_data = ("module example.com/m\n\ngo 1.13\n" as [byte])
        {
            let err_3 = os::write_file(filepath::join(vendor_dir, "go.mod"), go_mod_data, 0666)
            if err_3 != nil {
                t_3.fatal(err_3)
            }
        }
        return vendor_dir
    }, want_hash: "h1:XduFAgX/GaspZa8Jv4pfzoGEzNaU/r88PiCunijw5ok=" } } {
        t.run(test.desc, function(t_4: &testing::T) {
            let dir = test.setup(t_4, t_4.temp_dir())
            let (tmp_zip_file, err_4) = os::create_temp(t_4.temp_dir(), "TestCreateFromDir-*.zip")
            if err_4 != nil {
                t_4.fatal(err_4)
            }
            let tmp_zip_path = tmp_zip_file.name()
            defer tmp_zip_file.close()
            let m = module_val::Version { path: "example.com/m", version: "v1.0.0" }
            {
                let err_5 = modzip::create_from_dir(tmp_zip_file, m, dir)
                if err_5 != nil {
                    t_4.fatal(err_5)
                }
            }
            {
                let err_6 = tmp_zip_file.close()
                if err_6 != nil {
                    t_4.fatal(err_6)
                }
            }
            {
                let (hash, err_7) = dirhash::hash_zip(tmp_zip_path, dirhash::hash1)
                if err_7 != nil {
                    t_4.fatal(err_7)
                } else if hash != test.want_hash {
                    t_4.fatalf("got hash %q; want %q", hash, EMPTY_HASH)
                }
            }
        })
    }
}

export function test_unzip(t: &testing::T) {
    let test_dir = filepath::from_slash("testdata/unzip")
    let (test_entries, mutable err) = os::read_dir(test_dir)
    if err != nil {
        t.fatal(err)
    }
    for test_entry in test_entries {
        let base = filepath::base(test_entry.name())
        if filepath::ext(base) != ".txt" {
            continue
        }
        t.run(base[..<base.length() - ".txt".length()], function(t_1: &testing::T) {
            let test_path = filepath::join(test_dir, test_entry.name())
            let (test, mutable err_1) = read_test(test_path)
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let (tmp_zip_path, _tmp) = extract_txtar_to_temp_zip(t_1, test.archive)
            err_1 = _tmp
            if err_1 != nil {
                t_1.fatal(err_1)
            }
            let tmp_dir = t_1.temp_dir()
            let m = module_val::Version { path: test.path, version: test.version }
            {
                let mutable err_2 = modzip::unzip(tmp_dir, m, tmp_zip_path)
                if err_2 != nil {
                    if test.want_err == "" {
                        t_1.fatalf("unexpected error: %v", err_2)
                    } else if not strings::contains(err_2.error(), test.want_err) {
                        t_1.fatalf("got error %q; want error containing %q", err_2.error(), test.want_err)
                    } else {
                        return
                    }
                } else if test.want_err != "" {
                    t_1.fatalf("unexpected success; wanted error containing %q", test.want_err)
                }
            }
            let prefix = fmt::sprintf("%s@%s/", test.path, test.version)
            {
                let (hash, mutable err_3) = dirhash::hash_dir(tmp_dir, prefix, dirhash::hash1)
                if err_3 != nil {
                    t_1.fatal(err_3)
                } else if hash != test.hash {
                    t_1.fatalf("got hash %q\nwant: %q", hash, test.hash)
                }
            }
        })
    }
}

struct SizeLimitTest {
    desc: string,
    files: [modzip::File],
    want_err: string,
    want_check_files_err: string,
    want_create_err: string,
    want_check_zip_err: string,
    want_unzip_err: string,
}

// sizeLimitTests is shared by TestCreateSizeLimits and TestUnzipSizeLimits.
let size_limit_tests = ([SizeLimitTest; 8]) { SizeLimitTest { desc: "one_large", files: ([modzip::File]) { FakeFile { name: "large.go", size: modzip::MAX_ZIP_FILE } } }, SizeLimitTest { desc: "one_too_large", files: ([modzip::File]) { FakeFile { name: "large.go", size: modzip::MAX_ZIP_FILE + 1 } }, want_check_files_err: "module source tree too large", want_create_err: "module source tree too large", want_check_zip_err: "total uncompressed size of module contents too large", want_unzip_err: "total uncompressed size of module contents too large" }, SizeLimitTest { desc: "total_large", files: ([modzip::File]) { FakeFile { name: "small.go", size: 10 }, FakeFile { name: "large.go", size: modzip::MAX_ZIP_FILE - 10 } } }, SizeLimitTest { desc: "total_too_large", files: ([modzip::File]) { FakeFile { name: "small.go", size: 10 }, FakeFile { name: "large.go", size: modzip::MAX_ZIP_FILE - 9 } }, want_check_files_err: "module source tree too large", want_create_err: "module source tree too large", want_check_zip_err: "total uncompressed size of module contents too large", want_unzip_err: "total uncompressed size of module contents too large" }, SizeLimitTest { desc: "large_gomod", files: ([modzip::File]) { FakeFile { name: "go.mod", size: modzip::MAX_GO_MOD } } }, SizeLimitTest { desc: "too_large_gomod", files: ([modzip::File]) { FakeFile { name: "go.mod", size: modzip::MAX_GO_MOD + 1 } }, want_err: "go.mod file too large" }, SizeLimitTest { desc: "large_license", files: ([modzip::File]) { FakeFile { name: "LICENSE", size: modzip::MAX_LICENSE } } }, SizeLimitTest { desc: "too_large_license", files: ([modzip::File]) { FakeFile { name: "LICENSE", size: modzip::MAX_LICENSE + 1 } }, want_err: "LICENSE file too large" } }

let size_limit_version = module_val::Version { path: "example.com/large", version: "v1.0.0" }

export function test_create_size_limits(t: &testing::T) {
    if testing::short() {
        t.skip("creating large files takes time")
    }
    let tests = size_limit_tests[..].appending(SizeLimitTest { desc: "negative", files: ([modzip::File]) { FakeFile { name: "neg.go", size: 0x8000000000000000 } }, want_err: "module source tree too large" }).appending(SizeLimitTest { desc: "size_is_a_lie", files: ([modzip::File]) { FakeFile { name: "lie.go", size: 1, data: ("package large" as [byte]) } }, want_create_err: "larger than declared size" })
    for test in tests {
        t.run(test.desc, function(t_1: &testing::T) {
            t_1.parallel()
            let mutable want_check_files_err = test.want_check_files_err
            if want_check_files_err == "" {
                want_check_files_err = test.want_err
            }
            {
                let (_, err) = modzip::check_files(test.files)
                if (err == nil) and (want_check_files_err != "") {
                    t_1.fatalf("CheckFiles: unexpected success; want error containing %q", want_check_files_err)
                } else if (err != nil) and (want_check_files_err == "") {
                    t_1.fatalf("CheckFiles: got error %q; want success", err)
                } else if (err != nil) and not strings::contains(err.error(), want_check_files_err) {
                    t_1.fatalf("CheckFiles: got error %q; want error containing %q", err, want_check_files_err)
                }
            }
            let mutable want_create_err = test.want_create_err
            if want_create_err == "" {
                want_create_err = test.want_err
            }
            {
                let err_1 = modzip::create(io::discard, size_limit_version, test.files)
                if (err_1 == nil) and (want_create_err != "") {
                    t_1.fatalf("Create: unexpected success; want error containing %q", want_create_err)
                } else if (err_1 != nil) and (want_create_err == "") {
                    t_1.fatalf("Create: got error %q; want success", err_1)
                } else if (err_1 != nil) and not strings::contains(err_1.error(), want_create_err) {
                    t_1.fatalf("Create: got error %q; want error containing %q", err_1, want_create_err)
                }
            }
        })
    }
}

export function test_unzip_size_limits(t: &testing::T) {
    if testing::short() {
        t.skip("creating large files takes time")
    }
    for test in size_limit_tests {
        t.run(test.desc, function(t_1: &testing::T) {
            t_1.parallel()
            let (tmp_zip_file, mutable err) = os::create_temp(t_1.temp_dir(), "TestUnzipSizeLimits-*.zip")
            if err != nil {
                t_1.fatal(err)
            }
            let tmp_zip_path = tmp_zip_file.name()
            defer tmp_zip_file.close()
            let zw = zip::new_writer(tmp_zip_file)
            let prefix = fmt::sprintf("%s@%s/", size_limit_version.path, size_limit_version.version)
            for tf in test.files {
                let (zf, mutable err_1) = zw.create(prefix + tf.path())
                if err_1 != nil {
                    t_1.fatal(err_1)
                }
                let (rc, _tmp) = tf.open()
                err_1 = _tmp
                if err_1 != nil {
                    t_1.fatal(err_1)
                }
                (_, err_1) = io::copy(zf, rc)
                rc.close()
                if err_1 != nil {
                    t_1.fatal(err_1)
                }
            }
            {
                let mutable err_2 = zw.close()
                if err_2 != nil {
                    t_1.fatal(err_2)
                }
            }
            {
                let mutable err_3 = tmp_zip_file.close()
                if err_3 != nil {
                    t_1.fatal(err_3)
                }
            }
            let mutable want_check_zip_err = test.want_check_zip_err
            if want_check_zip_err == "" {
                want_check_zip_err = test.want_err
            }
            let (cf, _tmp_1) = modzip::check_zip(size_limit_version, tmp_zip_path)
            err = _tmp_1
            if err == nil {
                err = cf.err()
            }
            if (err == nil) and (want_check_zip_err != "") {
                t_1.fatalf("CheckZip: unexpected success; want error containing %q", want_check_zip_err)
            } else if (err != nil) and (want_check_zip_err == "") {
                t_1.fatalf("CheckZip: got error %q; want success", err)
            } else if (err != nil) and not strings::contains(err.error(), want_check_zip_err) {
                t_1.fatalf("CheckZip: got error %q; want error containing %q", err, want_check_zip_err)
            }
            let mutable want_unzip_err = test.want_unzip_err
            if want_unzip_err == "" {
                want_unzip_err = test.want_err
            }
            {
                let mutable err_4 = modzip::unzip(t_1.temp_dir(), size_limit_version, tmp_zip_path)
                if (err_4 == nil) and (want_unzip_err != "") {
                    t_1.fatalf("Unzip: unexpected success; want error containing %q", want_unzip_err)
                } else if (err_4 != nil) and (want_unzip_err == "") {
                    t_1.fatalf("Unzip: got error %q; want success", err_4)
                } else if (err_4 != nil) and not strings::contains(err_4.error(), want_unzip_err) {
                    t_1.fatalf("Unzip: got error %q; want error containing %q", err_4, want_unzip_err)
                }
            }
        })
    }
}

export function test_unzip_size_limits_special(t: &testing::T) {
    if testing::short() {
        t.skip("skipping test; creating large files takes time")
    }
    for test in ([struct { desc: string, want_err1: string, want_err2: string, m: module_val::Version, write_zip: (t: &testing::T, zip_file: &os::File) -> unit }]) { struct { desc: string, want_err1: string, want_err2: string, m: module_val::Version, write_zip: (t: &testing::T, zip_file: &os::File) -> unit } { desc: "large_zip", m: module_val::Version { path: "example.com/m", version: "v1.0.0" }, write_zip: function(t_1: &testing::T, zip_file: &os::File) {
        {
            let err = zip_file.truncate(modzip::MAX_ZIP_FILE)
            if err != nil {
                t_1.fatal(err)
            }
        }
    }, want_err1: "not a valid zip file" }, struct { desc: string, want_err1: string, want_err2: string, m: module_val::Version, write_zip: (t: &testing::T, zip_file: &os::File) -> unit } { desc: "too_large_zip", m: module_val::Version { path: "example.com/m", version: "v1.0.0" }, write_zip: function(t_2: &testing::T, zip_file_1: &os::File) {
        {
            let err_1 = zip_file_1.truncate(modzip::MAX_ZIP_FILE + 1)
            if err_1 != nil {
                t_2.fatal(err_1)
            }
        }
    }, want_err1: "module zip file is too large" }, struct { desc: string, want_err1: string, want_err2: string, m: module_val::Version, write_zip: (t: &testing::T, zip_file: &os::File) -> unit } { desc: "size_is_a_lie", m: module_val::Version { path: "example.com/m", version: "v1.0.0" }, write_zip: function(t_3: &testing::T, zip_file_2: &os::File) {
        let zip_buf = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
        let zw = zip::new_writer(zip_buf)
        let (f, err_2) = zw.create("example.com/m@v1.0.0/go.mod")
        if err_2 != nil {
            t_3.fatal(err_2)
        }
        let real_size = 0x0BAD
        let buf = ([byte])::with_length(real_size)
        {
            let (_, err_3) = f.write(buf)
            if err_3 != nil {
                t_3.fatal(err_3)
            }
        }
        {
            let err_4 = zw.close()
            if err_4 != nil {
                t_3.fatal(err_4)
            }
        }
        let zip_data = zip_buf.bytes()
        let real_size_data = ([byte]) { 0xAD, 0x0B }
        let fake_size_data = ([byte]) { 0xAC, 0x00 }
        let mutable s = zip_data
        let mutable n = 0
        loop {
            {
                let i = bytes::index(s, real_size_data)
                if i < 0 {
                    break
                } else {
                    s = s[i..]
                }
            }
            s[..<fake_size_data.length()].copy_from(fake_size_data)
            n += 1
        }
        if n != 2 {
            t_3.fatalf("replaced size %d times; expected 2", n)
        }
        {
            let (_, err_5) = zip_file_2.write(zip_data)
            if err_5 != nil {
                t_3.fatal(err_5)
            }
        }
    }, want_err1: "uncompressed size of file example.com/m@v1.0.0/go.mod is larger than declared size", want_err2: "not a valid zip file" } } {
        t.run(test.desc, function(t_4: &testing::T) {
            t_4.parallel()
            let (tmp_zip_file, err_6) = os::create_temp(t_4.temp_dir(), "TestUnzipSizeLimitsSpecial-*.zip")
            if err_6 != nil {
                t_4.fatal(err_6)
            }
            let tmp_zip_path = tmp_zip_file.name()
            defer tmp_zip_file.close()
            test.write_zip(t_4, tmp_zip_file)
            {
                let err_7 = tmp_zip_file.close()
                if err_7 != nil {
                    t_4.fatal(err_7)
                }
            }
            let want = function() -> string {
                let mutable s_1 = fmt::sprintf("%q", test.want_err1)
                if test.want_err2 != "" {
                    s_1 = fmt::sprintf("%q or %q", test.want_err1, test.want_err2)
                }
                return s_1
            }
            {
                let err_8 = modzip::unzip(t_4.temp_dir(), test.m, tmp_zip_path)
                if (err_8 == nil) and (test.want_err1 != "") {
                    t_4.fatalf("unexpected success; want error containing %s", want())
                } else if (err_8 != nil) and (test.want_err1 == "") {
                    t_4.fatalf("got error %q; want success", err_8)
                } else if (err_8 != nil) and not strings::contains(err_8.error(), test.want_err1) and ((test.want_err2 == "") or not strings::contains(err_8.error(), test.want_err2)) {
                    t_4.fatalf("got error %q; want error containing %s", err_8, want())
                }
            }
        })
    }
}

// TestVCS clones a repository, creates a zip for a known version,
// and verifies the zip file itself has the same SHA-256 hash as the one
// 'go mod download' produces.
//
// This test is intended to build confidence that this implementation produces
// the same output as the go command, given the same VCS zip input. This is
// not intended to be a complete conformance test. The code that produces zip
// archives from VCS repos is based on the go command, but it's for testing
// only, and we don't export it.
//
// Note that we test the hash of the zip file itself. This is stricter than
// testing the hash of the content, which is what we've promised users.
// It's okay if the zip hash changes without changing the content hash, but
// we should not let that happen accidentally.
export function test_vcs(t: &testing::T) {
    if testing::short() {
        t.skip("skipping VCS cloning in -short mode")
    }
    t.skip("network VCS cloning test skipped in migrated tests")
    let download_error_count: int32 = 0
    const DOWNLOAD_ERROR_LIMIT = 3
    let (_, git_err) = git_path()
    let (_, hg_err) = exec::look_path("hg")
    let have_vcs = ({string: boolean}) { "git": git_err == nil, "hg": hg_err == nil }
    for test in ([struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string }]) { struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.0.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.0.0", want_content_hash: "h1:haUSojyo3j2M9g7CEUFG8Na09dtn7QKxvPGaPVQdGwM=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "da4f6166581725af8622e28d77791121f35ce86f8e1f96b4eb4730a9d21280d1", "//go:build !go1.27": "5c08ba2c09a364f93704aaa780e7504346102c6ef4fe1333a11f09904a732078" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.1.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.1.0", want_content_hash: "h1:n/ElL9GOlVEwL0mVjzaYj0UxTI/TX9aQ7lR5LHqP/Rw=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "04ddc8cbf27cc1bf87f971c5b1c53e24c0e35d2556048aa1df7c7a7b2ed6e394", "//go:build !go1.27": "730a5ae6e5c4e216e4f84bb93aa9785a85630ad73f96954ebb5f9daa123dcaa9" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.2.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.2.0", want_content_hash: "h1:fFMCNi0A97hfNrtUZVQKETbuc3h7bmfFQHnjutpPYCg=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "eb464bd19a59393165618e0a31a9c9627da8af72ea066619d1b2a493444d0e5b", "//go:build !go1.27": "fe1bd62652e9737a30d6b7fd396ea13e54ad13fb05f295669eb63d6d33290b06" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.2.1" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.2.1", want_content_hash: "h1:l+HtgC05eds8qgXNApuv6g1oK1q3B144BM5li1akqXY=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "3e202f48ea14950a08f5cc89106f0aa420616697e61402d78b5c670c980e8664", "//go:build !go1.27": "9f0e74de55a6bd20c1567a81e707814dc221f07df176af2a0270392c6faf32fd" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.3.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.3.0", want_content_hash: "h1:aPUoHx/0Cd7BTZs4SAaknT4TaKryH766GcFTvJjVbHU=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "90ff5f6b274f747260acb2bfd35115fdc34c6fb78728fdd79911531822c02f7b", "//go:build !go1.27": "03872ee7d6747bc2ee0abadbd4eb09e60f6df17d0a6142264abe8a8a00af50e7" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.4.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.4.0", want_content_hash: "h1:tYuJspOzwTRMUOX6qmSDRTEKFVV80GM0/l89OLZuVNg=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "e955cc309ba4796910969684654c8bee45f8ea467f1ed181b693a820a1bb7371", "//go:build !go1.27": "f60be8193c607bf197da01da4bedb3d683fe84c30de61040eb5d7afaf7869f2e" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.5.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.5.0", want_content_hash: "h1:mVjf/WMWxfIw299sOl/O3EXn5qEaaJPMDHMsv7DBDlw=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "5a23c3461bcff3a2182ba19c9ddb7d641c0da3378a6d65b29e16ec7429dd8511", "//go:build !go1.27": "a2d281834ce159703540da94425fa02c7aec73b88b560081ed0d3681bfe9cd1f" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.5.1" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.5.1", want_content_hash: "h1:ptSemFtffEBvMed43o25vSUpcTVcqxfXU8Jv0sfFVJs=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "fdc567b6bb602f66267d461688295536691a472a57a95d30a6dbc27ec3077047", "//go:build !go1.27": "4ecd78a6d9f571e84ed2baac1688fd150400db2c5b017b496c971af30aaece02" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.5.2" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.5.2", want_content_hash: "h1:w5fcysjrx7yqtD/aO+QwRjYZOKnaM9Uh2b40tElTs3Y=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "62f1ad9011d0abbf40fb14cd4d0fab155574da291b7dfeb60b3ac2a9e6f61958", "//go:build !go1.27": "643fcf8ef4e4cbb8f910622c42df3f9a81f3efe8b158a05825a81622c121ca0a" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote", version: "v1.5.3-pre1" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v1.5.3-pre1", want_content_hash: "h1:c3EJ21kn75/hyrOL/Dvj45+ifxGFSY8Wf4WBcoWTxF0=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "cef234502eb0dce0ba5ab8abb2c601f5564c4fe938ec4d39cc2be05ac011d787", "//go:build !go1.27": "24106f0f15384949df51fae5d34191bf120c3b80c1c904721ca2872cf83126b2" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote/v2", version: "v2.0.1" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v2.0.1", want_content_hash: "h1:DF8hmGbDhgiIa2tpqLjHLIKkJx6WjCtLEqZBAU+hACI=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "ae715a163c69369ed3dbfd00deff028e7531d0bfce4bf27215dea31342146709", "//go:build !go1.27": "009ed42474a59526fe56a14a9dd02bd7f977d1bd3844398bd209d0da0484aade" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "rsc.io/quote/v3", version: "v3.0.0" }, vcs: "git", url: "https://github.com/rsc/quote", rev: "v3.0.0", subdir: "v3", want_content_hash: "h1:OEIXClZHFMyx5FdatYfxxpNEvxTqHlu5PNdla+vSYGg=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "afa74a797f3e159db044e553d333bcd753d09b02cf52f600d3dc65dcee7b2326", "//go:build !go1.27": "cf3ff89056b785d7b3ef3a10e984efd83b47d9e65eabe8098b927b3370d5c3eb" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "vcs-test.golang.org/git/v3pkg.git/v3", version: "v3.0.0" }, vcs: "git", url: "https://vcs-test.golang.org/git/v3pkg", rev: "v3.0.0", want_content_hash: "h1:mZhljS1BaiW8lODR6wqY5pDxbhXja04rWPFXPwRAtvA=", want_zip_hash: "9c65f0d235e531008dc04e977f6fa5d678febc68679bb63d4148dadb91d3fe57" }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "vcs-test.golang.org/go/custom-hg-hello", version: "v0.0.0-20171010233936-a8c8e7a40da9" }, vcs: "hg", url: "https://vcs-test.golang.org/hg/custom-hg-hello", rev: "a8c8e7a40da9", want_content_hash: "h1:LU6jFCbwn5VVgTcj+y4LspOpJHLZvl5TGPE+LwwpMw4=", want_zip_hash: "a1b12047da979d618c639ee98f370767a13d0507bd77785dc2f8dad66b40e2e6" }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/arch", version: "v0.0.0-20190927153633-4e8777c89be4" }, vcs: "git", url: "https://go.googlesource.com/arch", rev: "4e8777c89be4d9e61691fbe5d4e6c8838a7806f3", want_content_hash: "h1:QlVATYS7JBoZMVaf+cNjb90WD/beKVHnIxFKT4QaHVI=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "c6a4647d1a604ce4c17b677fb437f1ed1c5123a70499b866889450dba3655160", "//go:build !go1.27": "d17551a0c4957180ec1507065d13dcdd0f5cd8bfd7dd735fb81f64f3e2b31b68" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/blog", version: "v0.0.0-20191017104857-0cd0cdff05c2" }, vcs: "git", url: "https://go.googlesource.com/blog", rev: "0cd0cdff05c251ad0c796cc94d7059e013311fc6", want_content_hash: "h1:IKGICrORhR1aH2xG/WqrnpggSNolSj5urQxggCfmj28=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "a2fad272a9264b42fd309fb5d5ee8100460ee8a4e459b50d19191b4c4e1a5b27", "//go:build !go1.27": "0fed6b400de54da34b52b464ef2cdff45167236aaaf9a99ba8eba8855036faff" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/crypto", version: "v0.0.0-20191011191535-87dc89f01550" }, vcs: "git", url: "https://go.googlesource.com/crypto", rev: "87dc89f01550277dc22b74ffcf4cd89fa2f40f4c", want_content_hash: "h1:ObdrDkeb4kJdCP557AjRjq69pTHfNouLtWZG7j9rPN8=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "2c7e512183a38e8d7aba86e20e1a5629b545bff3bae886f9b49f61fdaa1a0ada", "//go:build !go1.27": "88e47aa05eb25c6abdad7387ccccfc39e74541896d87b7b1269e9dd2fa00100d" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/net", version: "v0.0.0-20191014212845-da9a3fd4c582" }, vcs: "git", url: "https://go.googlesource.com/net", rev: "da9a3fd4c5820e74b24a6cb7fb438dc9b0dd377c", want_content_hash: "h1:p9xBe/w/OzkeYVKm234g55gMdD1nSIooTir5kV11kfA=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "dcdb96b6bf56cf11047530c7a93bee1252dafdffc900d1ddd68fd9a7066efcd5", "//go:build !go1.27": "34901a85e6c15475a40457c2393ce66fb0999accaf2d6aa5b64b4863751ddbde" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/sync", version: "v0.0.0-20190911185100-cd5d95a43a6e" }, vcs: "git", url: "https://go.googlesource.com/sync", rev: "cd5d95a43a6e21273425c7ae415d3df9ea832eeb", want_content_hash: "h1:vcxGaoTs7kV8m5Np9uUNQin4BrLOthgV7252N8V+FwY=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "5821c2f9ec68b279b0f2ff47cbaa3b6940d4a62b21b2e2473f3f3085a8c6156a", "//go:build !go1.27": "9c63fe51b0c533b258d3acc30d9319fe78679ce1a051109c9dea3105b93e2eef" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/sys", version: "v0.0.0-20191010194322-b09406accb47" }, vcs: "git", url: "https://go.googlesource.com/sys", rev: "b09406accb4736d857a32bf9444cd7edae2ffa79", want_content_hash: "h1:/XfQ9z7ib8eEJX2hdgFTZJ/ntt0swNk5oYBziWeTCvY=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "be942fcf114e729e4d54ab18a39624218f8ac0ce16f63b6c198d37187f9c1fa0", "//go:build !go1.27": "f26f2993757670b4d1fee3156d331513259757f17133a36966c158642c3f61df" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/talks", version: "v0.0.0-20191010201600-067e0d331fee" }, vcs: "git", url: "https://go.googlesource.com/talks", rev: "067e0d331feee4f8d0fa17d47444db533bd904e7", want_content_hash: "h1:8fnBMBUwliuiHuzfFw6kSSx79AzQpqkjZi3FSNIoqYs=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "fd76864eec51ab145bcfdb7d5e3cbca30eab69f637397f6c7ccf1c78f1d8a30d", "//go:build !go1.27": "fab2129f3005f970dbf2247378edb3220f6bd36726acdc7300ae3bb0f129e2f2" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/tools", version: "v0.0.0-20191017205301-920acffc3e65" }, vcs: "git", url: "https://go.googlesource.com/tools", rev: "920acffc3e65862cb002dae6b227b8d9695e3d29", want_content_hash: "h1:GwXwgmbrvlcHLDsENMqrQTTIC2C0kIPszsq929NruKI=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "0e9d300762a62ed33dca9ee60df5142a646854a705ee7831d7390e3cb93375c4", "//go:build !go1.27": "7f0ab7466448190f8ad1b8cfb05787c3fb08f4a8f9953cd4b40a51c76ddebb28" }) }, struct { m: module_val::Version, vcs: string, url: string, subdir: string, rev: string, want_content_hash: string, want_zip_hash: string } { m: module_val::Version { path: "golang.org/x/tour", version: "v0.0.0-20191002171047-6bb846ce41cd" }, vcs: "git", url: "https://go.googlesource.com/tour", rev: "6bb846ce41cdca087b14c8e3560a679691c424b6", want_content_hash: "h1:EUlK3Rq8iTkQERnCnveD654NvRJ/ZCM9XCDne+S5cJ8=", want_zip_hash: match(t, ({string: string}) { "//go:build go1.27": "5a7a6c942f386829b5028677c335edc06c533a0ab4c466a01e522505f143e013", "//go:build !go1.27": "d6a7e03e02e5f7714bd12653d319a3b0f6e1099c01b1f9a17bc3613fb31c9170" }) } } {
        let test_name = strings::replace_all(test.m.string(), "/", "_")
        t.run(test_name, function(t_1: &testing::T) {
            {
                let (have, ok) = have_vcs[test.vcs]
                if not ok {
                    t_1.fatalf("unknown vcs: %s", test.vcs)
                } else if not have {
                    t_1.skipf("no %s executable in path", test.vcs)
                }
            }
            t_1.parallel()
            let (repo, dl, mutable err) = download_vcs_zip(t_1, test.vcs, test.url, test.rev, test.subdir)
            if err != nil {
                let n = atomic::add_int32(&download_error_count, 1)
                if n < DOWNLOAD_ERROR_LIMIT {
                    t_1.skipf("failed to download zip from repository: %v", err)
                } else {
                    t_1.fatalf("failed to download zip from repository (repeated failure): %v", err)
                }
            }
            let (info, _tmp) = dl.stat()
            err = _tmp
            if err != nil {
                t_1.fatal(err)
            }
            let (zr, _tmp_1) = zip::new_reader(dl, info.size())
            err = _tmp_1
            if err != nil {
                t_1.fatal(err)
            }
            let mutable files: [modzip::File] = nil
            let mutable top_prefix = ""
            let mutable subdir = test.subdir
            if (subdir != "") and not strings::has_suffix(subdir, "/") {
                subdir += "/"
            }
            let mutable have_license = false
            for f in zr.file {
                if not f.file_info().mode().is_regular() {
                    continue
                }
                if top_prefix == "" {
                    let i = strings::index(f.file_header.name, "/")
                    if i < 0 {
                        t_1.fatal("missing top-level directory prefix")
                    }
                    top_prefix = f.file_header.name[..<i + 1]
                }
                if strings::has_suffix(f.file_header.name, "/") {
                    continue
                }
                if not strings::has_prefix(f.file_header.name, top_prefix) {
                    t_1.fatal("zip file contains more than one top-level directory")
                }
                let mutable name = strings::trim_prefix(f.file_header.name, top_prefix)
                if not strings::has_prefix(name, subdir) {
                    continue
                }
                name = strings::trim_prefix(name, subdir)
                if name == ".hg_archival.txt" {
                    continue
                }
                if name == "LICENSE" {
                    have_license = true
                }
                files = files.appending(ZipFile { name: name, f: f })
            }
            if not have_license and (subdir != "") {
                let (license, mutable err_1) = download_vcs_file(t_1, test.vcs, repo, test.rev, "LICENSE")
                if err_1 != nil {
                    t_1.fatal(err_1)
                }
                files = files.appending(FakeFile { name: "LICENSE", size: (license.length() as uint64), data: license })
            }
            let (tmp_mod_zip_file, _tmp_2) = os::create_temp(t_1.temp_dir(), "TestVCS-*.zip")
            err = _tmp_2
            if err != nil {
                t_1.fatal(err)
            }
            let tmp_mod_zip_path = tmp_mod_zip_file.name()
            defer tmp_mod_zip_file.close()
            let h = sha256::new()
            let w = io::multi_writer(tmp_mod_zip_file, h)
            {
                let mutable err_2 = modzip::create(w, test.m, files)
                if err_2 != nil {
                    t_1.fatal(err_2)
                }
            }
            {
                let mutable err_3 = tmp_mod_zip_file.close()
                if err_3 != nil {
                    t_1.fatal(err_3)
                }
            }
            let got_zip_hash = hex::encode_to_string(h.sum(nil))
            if got_zip_hash != test.want_zip_hash {
                {
                    let (got_sum, mutable err_4) = dirhash::hash_zip(tmp_mod_zip_path, dirhash::hash1)
                    if err_4 != nil {
                        t_1.fatal("dirhash.HashZip:", err_4)
                    } else if got_sum != test.want_content_hash {
                        t_1.fatalf("got file with sum %q, want %q", got_sum, test.want_content_hash)
                    } else {
                        t_1.fatalf("got file with hash %q, want %q (but content has correct sum)", got_zip_hash, test.want_zip_hash)
                    }
                }
            }
        })
    }
}

// match takes a map whose keys are a Go version query expressed using //go:build constraint syntax,
// and returns the single value that matches the current Go version.
function match<T>(t: &testing::T, m: {string: T}) -> T {
    t.helper()
    let mutable matches = ([T])::with_capacity(1)
    for (k, v) in m {
        let (c, err) = constraint::parse(k)
        if err != nil {
            t.fatal(err)
        }
        if c.eval(function(tag: string) -> boolean {
            return slices::contains(build::default.release_tags, tag)
        }) {
            matches = matches.appending(v)
        }
    }
    if matches.length() != 1 {
        t.fatalf("ambiguous query %q for version %q: got %d matches, want 1", slices::sorted(maps::keys(m)), runtime::version(), matches.length())
    }
    return matches[0]
}

function download_vcs_zip(t: testing::TB, vcs: string, url: string, rev: string, subdir: string) -> (string, &os::File, Error) {
    let mutable repo_dir: string = ""
    repo_dir = t.temp_dir()
    when vcs is {
        "git" => {
            {
                let (_, mutable err_1) = run_with_git_dir(t, repo_dir, repo_dir, "git", "init", "--bare")
                if err_1 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_1)
                }
            }
            {
                let mutable err_2 = os::mkdir_all(filepath::join(repo_dir, "info"), 0777)
                if err_2 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_2)
                }
            }
            let (attr_file, mutable err_3) = os::open_file(filepath::join(repo_dir, "info", "attributes"), os::O_CREATE | os::O_APPEND | os::O_RDWR, 0666)
            if err_3 != nil {
                repo_dir = ""
                return (repo_dir, nil, err_3)
            }
            {
                let (_, mutable err_4) = attr_file.write(("\n* -export-subst -export-ignore\n" as [byte]))
                if err_4 != nil {
                    attr_file.close()
                    repo_dir = ""
                    return (repo_dir, nil, err_4)
                }
            }
            {
                let mutable err_5 = attr_file.close()
                if err_5 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_5)
                }
            }
            {
                let (_, mutable err_6) = run_with_git_dir(t, repo_dir, repo_dir, "git", "remote", "add", "origin", "--", url)
                if err_6 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_6)
                }
            }
            let mutable ref_spec: string = ""
            if strings::has_prefix(rev, "v") {
                ref_spec = fmt::sprintf("refs/tags/%[1]s:refs/tags/%[1]s", rev)
            } else {
                ref_spec = fmt::sprintf("%s:refs/dummy", rev)
            }
            {
                let (_, mutable err_7) = run_with_git_dir(t, repo_dir, repo_dir, "git", "fetch", "-f", "--depth=1", "origin", ref_spec)
                if err_7 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_7)
                }
            }
            let (mutable tmp_zip_file, _tmp) = os::create_temp(t.temp_dir(), "downloadVCSZip-*.zip")
            err_3 = _tmp
            if err_3 != nil {
                repo_dir = ""
                return (repo_dir, nil, err_3)
            }
            t.cleanup(function() {
                tmp_zip_file.close()
            })
            let mutable subdir_arg = subdir
            if subdir == "" {
                subdir_arg = "."
            }
            let mutable cmd = exec::command("git", "-c", "core.autocrlf=input", "-c", "core.eol=lf", "archive", "--format=zip", "--prefix=prefix/", rev, "--", subdir_arg)
            cmd.dir = repo_dir
            cmd.env = cmd.environ().appending("GIT_DIR=" + repo_dir)
            cmd.stdout = tmp_zip_file
            let stderr = &strings::Builder {}
            cmd.stderr = stderr
            err_3 = cmd.run()
            if (stderr.len() > 0) and ((err_3 != nil) or testing::verbose()) {
                t.logf("%v: %v\n%s", err_3, cmd, stderr)
            } else if err_3 != nil {
                t.logf("%v: %v", err_3, cmd)
            } else {
                t.logf("%v", cmd)
            }
            if err_3 != nil {
                repo_dir = ""
                return (repo_dir, nil, err_3)
            }
            {
                let (_, mutable err_8) = tmp_zip_file.seek(0, 0)
                if err_8 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_8)
                }
            }
            repo_dir = repo_dir
            return (repo_dir, tmp_zip_file, nil)
        }
        "hg" => {
            {
                let (_, mutable err_9) = run(t, repo_dir, "hg", "clone", "-U", "--", url, ".")
                if err_9 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_9)
                }
            }
            let (mutable tmp_zip_file_1, mutable err_10) = os::create_temp(t.temp_dir(), "downloadVCSZip-*.zip")
            if err_10 != nil {
                repo_dir = ""
                return (repo_dir, nil, err_10)
            }
            let tmp_zip_path = tmp_zip_file_1.name()
            tmp_zip_file_1.close()
            let mutable args = ([string]) { "archive", "-t", "zip", "--no-decode", "-r", rev, "--prefix=prefix/" }
            if subdir != "" {
                args = args.appending("-I").appending(subdir + "/**")
            }
            args = args.appending("--").appending(tmp_zip_path)
            {
                let (_, mutable err_11) = run(t, repo_dir, "hg", args...)
                if err_11 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_11)
                }
            }
            {
                (tmp_zip_file_1, err_10) = os::open(tmp_zip_path)
                if err_10 != nil {
                    repo_dir = ""
                    return (repo_dir, nil, err_10)
                }
            }
            t.cleanup(function() {
                tmp_zip_file_1.close()
            })
            repo_dir = repo_dir
            return (repo_dir, tmp_zip_file_1, err_10)
        }
        _ => {
            repo_dir = ""
            return (repo_dir, nil, fmt::errorf("vcs %q not supported", vcs))
        }
    }
}

function download_vcs_file(t: testing::TB, vcs: string, repo: string, rev: string, file: string) -> ([byte], Error) {
    t.helper()
    when vcs is {
        "git" => {
            return run_with_git_dir(t, repo, repo, "git", "cat-file", "blob", rev + ":" + file)
        }
        _ => {
            return (nil, fmt::errorf("vcs %q not supported", vcs))
        }
    }
}

function run_with_git_dir(t: testing::TB, git_dir: string, dir: string, name: string, args: [string]...) -> ([byte], Error) {
    t.helper()
    let mutable cmd = exec::command(name, args...)
    cmd.dir = dir
    if git_dir != "" {
        cmd.env = cmd.environ().appending("GIT_DIR=" + git_dir)
    }
    let stderr = &strings::Builder {}
    cmd.stderr = stderr
    let (out, err) = cmd.output()
    if (stderr.len() > 0) and ((err != nil) or testing::verbose()) {
        t.logf("%v: %v\n%s", err, cmd, stderr)
    } else if err != nil {
        t.logf("%v: %v", err, cmd)
    } else {
        t.logf("%v", cmd)
    }
    return (out, err)
}

function run(t: testing::TB, dir: string, name: string, args: [string]...) -> ([byte], Error) {
    t.helper()
    return run_with_git_dir(t, "", dir, name, args...)
}

struct ZipFile {
    name: string,
    f: &zip::File,
}

export function (f: ZipFile).path() -> string {
    return f.name
}

export function (f: ZipFile).lstat() -> (os::FileInfo, Error) {
    return (f.f.file_info(), nil)
}

export function (f: ZipFile).open() -> (io::ReadCloser, Error) {
    return f.f.open()
}

export function test_create_from_vcs_basic(t: &testing::T) {
    must_have_git(t)
    let (tmp_dir, mutable err) = extract_txtar_to_temp_dir(t, txtar::parse(("-- go.mod --\nmodule example.com/foo/bar\n\ngo 1.12\n-- LICENSE --\nroot license\n-- a.go --\npackage a\n\nvar A = 5\n-- b.go --\npackage a\n\nvar B = 5\n-- c/c.go --\npackage c\n\nvar C = 5\n-- d/d.go --\npackage c\n\nvar D = 5\n-- e/LICENSE --\ne license\n-- e/e.go --\npackage e\n\nvar E = 5\n-- f/go.mod --\nmodule example.com/foo/bar/f\n\ngo 1.12\n-- f/f.go --\npackage f\n\nvar F = 5\n-- .gitignore --\nb.go\nc/" as [byte])))
    if err != nil {
        t.fatal(err)
    }
    git_init(t, tmp_dir)
    git_commit(t, tmp_dir)
    for tc in ([struct { desc: string, version: module_val::Version, subdir: string, want_files: [string], want_data: {string: string} }]) { struct { desc: string, version: module_val::Version, subdir: string, want_files: [string], want_data: {string: string} } { desc: "from root", version: module_val::Version { path: "example.com/foo/bar", version: "v0.0.1" }, subdir: "", want_files: ([string]) { "go.mod", "LICENSE", "a.go", "d/d.go", "e/LICENSE", "e/e.go", ".gitignore" }, want_data: ({string: string}) { "LICENSE": "root license\n" } }, struct { desc: string, version: module_val::Version, subdir: string, want_files: [string], want_data: {string: string} } { desc: "from subdir", version: module_val::Version { path: "example.com/foo/bar", version: "v0.0.1" }, subdir: "d/", want_files: ([string]) { "d.go", "LICENSE" }, want_data: ({string: string}) { "LICENSE": "root license\n" } }, struct { desc: string, version: module_val::Version, subdir: string, want_files: [string], want_data: {string: string} } { desc: "from subdir with license", version: module_val::Version { path: "example.com/foo/bar", version: "v0.0.1" }, subdir: "e/", want_files: ([string]) { "LICENSE", "e.go" }, want_data: ({string: string}) { "LICENSE": "e license\n" } }, struct { desc: string, version: module_val::Version, subdir: string, want_files: [string], want_data: {string: string} } { desc: "from submodule subdir", version: module_val::Version { path: "example.com/foo/bar/f", version: "v0.0.1" }, subdir: "f/", want_files: ([string]) { "go.mod", "f.go", "LICENSE" }, want_data: ({string: string}) { "LICENSE": "root license\n" } } } {
        t.run(tc.desc, function(t_1: &testing::T) {
            let tmp_zip = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
            {
                let mutable err_1 = modzip::create_from_vcs(tmp_zip, tc.version, tmp_dir, "HEAD", tc.subdir)
                if err_1 != nil {
                    t_1.fatal(err_1)
                }
            }
            let mutable want_data = ({string: string})::new()
            for (f, data) in tc.want_data {
                let p = path::join(tc.version.string(), f)
                want_data[p] = data
            }
            let reader_at = bytes::new_reader(tmp_zip.bytes())
            let (r, mutable err_2) = zip::new_reader(reader_at, (tmp_zip.len() as int64))
            if err_2 != nil {
                t_1.fatal(err_2)
            }
            let mutable got_files: [string] = nil
            let mutable got_map = ({string: boolean})::new()
            for f_1 in r.file {
                got_map[f_1.file_header.name] = true
                got_files = got_files.appending(f_1.file_header.name)
                {
                    let (want, ok) = want_data[f_1.file_header.name]
                    if ok {
                        let (r_1, mutable err_3) = f_1.open()
                        if err_3 != nil {
                            t_1.errorf("CreatedFromVCS: error opening %s: %v", f_1.file_header.name, err_3)
                            continue
                        }
                        defer r_1.close()
                        let (got, _tmp) = io::read_all(r_1)
                        err_3 = _tmp
                        if err_3 != nil {
                            t_1.errorf("CreatedFromVCS: error reading %s: %v", f_1.file_header.name, err_3)
                            continue
                        }
                        if want != (got as string) {
                            t_1.errorf("CreatedFromVCS: zipped file %s contains %s, expected %s", f_1.file_header.name, (got as string), want)
                            continue
                        }
                    }
                }
            }
            let mutable want_map = ({string: boolean})::new()
            for f_2 in tc.want_files {
                let p_1 = path::join(tc.version.string(), f_2)
                want_map[p_1] = true
            }
            for f_3 in got_map.keys() {
                if not want_map[f_3] {
                    t_1.errorf("CreatedFromVCS: zipped file contains %s, but expected it not to", f_3)
                }
            }
            for f_4 in want_map.keys() {
                if not got_map[f_4] {
                    t_1.errorf("CreatedFromVCS: zipped file doesn't contain %s, but expected it to. all files: %v", f_4, got_files)
                }
            }
            for f_5 in want_data.keys() {
                if not got_map[f_5] {
                    t_1.errorf("CreatedFromVCS: zipped file doesn't contain %s, but expected it to. all files: %v", f_5, got_files)
                }
            }
        })
    }
}

// Test what the experience of creating a zip from a v2 module is like.
export function test_create_from_vcs_v2(t: &testing::T) {
    must_have_git(t)
    let (tmp_dir, mutable err) = extract_txtar_to_temp_dir(t, txtar::parse(("-- go.mod --\nmodule example.com/foo/bar\n\ngo 1.12\n-- a.go --\npackage a\n\nvar A = 5\n-- b.go --\npackage a\n\nvar B = 5\n-- go.mod --\nmodule example.com/foo/bar\n\ngo 1.12\n-- gaz/v2/a_2.go --\npackage a\n\nvar C = 9\n-- gaz/v2/b_2.go --\npackage a\n\nvar B = 11\n-- gaz/v2/go.mod --\nmodule example.com/foo/bar/v2\n\ngo 1.12\n-- .gitignore --\n" as [byte])))
    if err != nil {
        t.fatal(err)
    }
    git_init(t, tmp_dir)
    git_commit(t, tmp_dir)
    let tmp_zip = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
    let m = module_val::Version { path: "example.com/foo/bar/v2", version: "v2.0.0" }
    {
        let mutable err_1 = modzip::create_from_vcs(tmp_zip, m, tmp_dir, "HEAD", "gaz/v2")
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    let reader_at = bytes::new_reader(tmp_zip.bytes())
    let (r, _tmp) = zip::new_reader(reader_at, (tmp_zip.len() as int64))
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let mutable got_files: [string] = nil
    let mutable got_map = ({string: boolean})::new()
    for f in r.file {
        got_map[f.file_header.name] = true
        got_files = got_files.appending(f.file_header.name)
    }
    let want_map = ({string: boolean}) { "example.com/foo/bar/v2@v2.0.0/a_2.go": true, "example.com/foo/bar/v2@v2.0.0/b_2.go": true, "example.com/foo/bar/v2@v2.0.0/go.mod": true }
    for f_1 in got_map.keys() {
        if not want_map[f_1] {
            t.errorf("CreatedFromVCS: zipped file contains %s, but expected it not to", f_1)
        }
    }
    for f_2 in want_map.keys() {
        if not got_map[f_2] {
            t.errorf("CreatedFromVCS: zipped file doesn't contain %s, but expected it to. all files: %v", f_2, got_files)
        }
    }
}

export function test_create_from_vcs_non_git_dir(t: &testing::T) {
    must_have_git(t)
    let (tmp_dir, mutable err) = extract_txtar_to_temp_dir(t, txtar::parse(("-- go.mod --\nmodule example.com/foo/bar\n\ngo 1.12\n-- a.go --\npackage a\n\nvar A = 5\n" as [byte])))
    if err != nil {
        t.fatal(err)
    }
    let (tmp_zip, _tmp) = os::create_temp(t.temp_dir(), "TestCreateFromDir-*.zip")
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    defer tmp_zip.close()
    let m = module_val::Version { path: "example.com/foo/bar", version: "v0.0.1" }
    err = modzip::create_from_vcs(tmp_zip, m, tmp_dir, "HEAD", "")
    if err == nil {
        t.fatal("CreateFromVCS: expected error, got nil")
    }
    let got_err: &modzip::UnrecognizedVCSError = nil
    if not errors::as(err, &got_err) {
        t.errorf("CreateFromVCS: returned error does not unwrap to modzip.UnrecognizedVCSError, but expected it to. returned error: %v", err)
    } else if got_err.repo_root != tmp_dir {
        t.errorf("CreateFromVCS: returned error has RepoRoot %q, but want %q. returned error: %v", got_err.repo_root, tmp_dir, err)
    }
}

export function test_create_from_vcs_zero_commits_git_dir(t: &testing::T) {
    must_have_git(t)
    let (tmp_dir, mutable err) = extract_txtar_to_temp_dir(t, txtar::parse(("-- go.mod --\nmodule example.com/foo/bar\n\ngo 1.12\n-- a.go --\npackage a\n\nvar A = 5\n" as [byte])))
    if err != nil {
        t.fatal(err)
    }
    git_init(t, tmp_dir)
    let (tmp_zip, _tmp) = os::create_temp(t.temp_dir(), "TestCreateFromDir-*.zip")
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    defer tmp_zip.close()
    let m = module_val::Version { path: "example.com/foo/bar", version: "v0.0.1" }
    {
        let mutable err_1 = modzip::create_from_vcs(tmp_zip, m, tmp_dir, "HEAD", "")
        if err_1 == nil {
            t.error("CreateFromVCS: expected error, got nil")
        }
    }
}

// gitInit runs "git init" at the specified dir.
//
// Note: some environments - and trybots - don't have git installed. This
// function will cause the calling test to be skipped if that's the case.
function git_init(t: testing::TB, dir: string) {
    t.helper()
    must_have_git(t)
    {
        let (_, err) = run(t, dir, "git", "init")
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err_1) = run(t, dir, "git", "config", "user.name", "Go Gopher")
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    {
        let (_, err_2) = run(t, dir, "git", "config", "user.email", "gopher@golang.org")
        if err_2 != nil {
            t.fatal(err_2)
        }
    }
}

function git_commit(t: testing::TB, dir: string) {
    t.helper()
    must_have_git(t)
    {
        let (_, err) = run(t, dir, "git", "add", "-A")
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err_1) = run(t, dir, "git", "commit", "-m", "some commit")
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
}
