// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// The version package permits running a specific version of Go.

module version

import archive.tar
import archive.zip
import compress.gzip
import crypto.sha256
import errors
import fmt
import io
import log
import net.http
import os
import os.exec
import os.signal
import os.user
import path
import path.filepath
import runtime
import strconv
import strings
import time

function init() {
    http::default_transport = &UserAgentTransport { rt: http::default_transport }
}

// Run runs the "go" tool of the provided Go version.
export function run(mutable version: string) {
    log::set_flags(0)
    let (mutable root, mutable err) = goroot(version)
    if err != nil {
        log::fatalf("%s: %v", version, err)
    }
    if (os::args.length() == 2) and (os::args[1] == "download") {
        {
            let mutable err_1 = install(root, version)
            if err_1 != nil {
                log::fatalf("%s: download failed: %v", version, err_1)
            }
        }
        os::exit(0)
    }
    {
        let (_, mutable err_2) = os::stat(filepath::join(root, UNPACKED_OKAY))
        if err_2 != nil {
            log::fatalf("%s: not downloaded. Run '%s download' to install to %v", version, version, root)
        }
    }
    run_go(root, "")
}

// runGo runs the "go" tool of the Go toolchain whose
// GOROOT is provided in root. gotoolchain optionally
// controls the GOTOOLCHAIN environment variable; the
// empty string means to use any existing GOTOOLCHAIN
// setting available in the environment as is.
function run_go(mutable root: string, mutable gotoolchain: string) {
    let mutable gobin = filepath::join(root, "bin", "go" + exe())
    let mutable cmd = exec::command(gobin, os::args[1..]...)
    cmd.stdin = os::stdin
    cmd.stdout = os::stdout
    cmd.stderr = os::stderr
    cmd.env = compute_env(root, gotoolchain, os::environ())
    handle_signals()
    let mutable err = cmd.run()
    {
        let (mutable eerr, mutable ok) = try_as<&exec::ExitError>(err)
        if ok {
            os::exit(eerr.exit_code())
        } else if err != nil {
            os::exit(1)
        }
    }
    os::exit(0)
}

// computeEnv computes the environment of the process in runGo.
// It's factored out of runGo so that TestComputeEnv can test it.
function compute_env(mutable root: string, mutable gotoolchain: string, mutable base_env: [string]) -> [string] {
    let mutable new_path = filepath::join(root, "bin")
    {
        let mutable p = os::getenv("PATH")
        if p != "" {
            new_path += (filepath::LIST_SEPARATOR as string) + p
        }
    }
    let mutable env = base_env.appending("GOROOT=" + root).appending("PATH=" + new_path)
    if gotoolchain != "" {
        env = env.appending("GOTOOLCHAIN=" + gotoolchain)
    }
    return dedup_env(CASE_INSENSITIVE_ENV, env)
}

function fmt_size(mutable size: int64) -> string {
    const BYTE_UNIT = 1 << (10 * 0)
    const KILOBYTE_UNIT = 1 << (10 * 1)
    const MEGABYTE_UNIT = 1 << (10 * 2)
    let mutable unit = "B"
    let mutable value = (size as float)
    when {
        size >= MEGABYTE_UNIT => {
            unit = "MB"
            value = value / MEGABYTE_UNIT
        }
        size >= KILOBYTE_UNIT => {
            unit = "KB"
            value = value / KILOBYTE_UNIT
        }
    }
    let mutable formatted = strings::trim_suffix(strconv::format_float(value, 'f', 1, 64), ".0")
    return fmt::sprintf("%s %s", formatted, unit)
}

// install installs a version of Go to the named target directory, creating the
// directory as needed.
function install(mutable target_dir: string, mutable version: string) -> Error {
    {
        let (_, mutable err) = os::stat(filepath::join(target_dir, UNPACKED_OKAY))
        if err == nil {
            log::printf("%s: already downloaded in %v", version, target_dir)
            return nil
        }
    }
    {
        let mutable err_1 = os::mkdir_all(target_dir, 0755)
        if err_1 != nil {
            return err_1
        }
    }
    let mutable go_url = version_archive_url(version)
    let (mutable res, mutable err_2) = http::head(go_url)
    if err_2 != nil {
        return err_2
    }
    if res.status_code == http::STATUS_NOT_FOUND {
        return fmt::errorf("no binary release of %v for %v/%v at %v", version, get_os(), runtime::GOARCH, go_url)
    }
    if res.status_code != http::STATUS_OK {
        return fmt::errorf("server returned %v checking size of %v", http::status_text(res.status_code), go_url)
    }
    let mutable base = path::base(go_url)
    let mutable archive_file = filepath::join(target_dir, base)
    {
        let (mutable fi, mutable err_3) = os::stat(archive_file)
        if (err_3 != nil) or (fi.size() != res.content_length) {
            if (err_3 != nil) and not os::is_not_exist(err_3) {
                return err_3
            }
            {
                let mutable err_4 = copy_from_url(archive_file, go_url)
                if err_4 != nil {
                    return fmt::errorf("error downloading %v: %v", go_url, err_4)
                }
            }
            (fi, err_3) = os::stat(archive_file)
            if err_3 != nil {
                return err_3
            }
            if fi.size() != res.content_length {
                return fmt::errorf("downloaded file %s size %v doesn't match server size %v", archive_file, fi.size(), res.content_length)
            }
        }
    }
    let (mutable want_sha, _tmp) = slurp_url_to_string(go_url + ".sha256")
    err_2 = _tmp
    if err_2 != nil {
        return err_2
    }
    {
        let mutable err_5 = verify_sha256(archive_file, strings::trim_space(want_sha))
        if err_5 != nil {
            return fmt::errorf("error verifying SHA256 of %v: %v", archive_file, err_5)
        }
    }
    log::printf("Unpacking %v ...", archive_file)
    {
        let mutable err_6 = unpack_archive(target_dir, archive_file)
        if err_6 != nil {
            return fmt::errorf("extracting archive %v: %v", archive_file, err_6)
        }
    }
    {
        let mutable err_7 = os::write_file(filepath::join(target_dir, UNPACKED_OKAY), nil, 0644)
        if err_7 != nil {
            return err_7
        }
    }
    log::printf("Success. You may now run '%v'", version)
    return nil
}

// unpackArchive unpacks the provided archive zip or tar.gz file to targetDir,
// removing the "go/" prefix from file entries.
function unpack_archive(mutable target_dir: string, mutable archive_file: string) -> Error {
    when {
        strings::has_suffix(archive_file, ".zip") => {
            return unpack_zip(target_dir, archive_file)
        }
        strings::has_suffix(archive_file, ".tar.gz") => {
            return unpack_tar_gz(target_dir, archive_file)
        }
        _ => {
            return errors::new("unsupported archive file")
        }
    }
}

// unpackTarGz is the tar.gz implementation of unpackArchive.
function unpack_tar_gz(mutable target_dir: string, mutable archive_file: string) -> Error {
    let (mutable r, mutable err) = os::open(archive_file)
    if err != nil {
        return err
    }
    defer r.close()
    let mutable made_dir = ({string: boolean})::new()
    let (mutable zr, _tmp) = gzip::new_reader(r)
    err = _tmp
    if err != nil {
        return err
    }
    let mutable tr = tar::new_reader(zr)
    loop {
        let (mutable f, mutable err_1) = tr.next()
        if err_1 == io::eof {
            break
        }
        if err_1 != nil {
            return err_1
        }
        if not valid_rel_path(f.name) {
            return fmt::errorf("tar file contained invalid name %q", f.name)
        }
        let mutable rel = filepath::from_slash(strings::trim_prefix(f.name, "go/"))
        let mutable abs = filepath::join(target_dir, rel)
        let mutable fi = f.file_info()
        let mutable mode = fi.mode()
        when {
            mode.is_regular() => {
                let mutable dir = filepath::dir(abs)
                if not made_dir[dir] {
                    {
                        let mutable err_2 = os::mkdir_all(filepath::dir(abs), 0755)
                        if err_2 != nil {
                            return err_2
                        }
                    }
                    made_dir[dir] = true
                }
                let (mutable wf, mutable err_3) = os::open_file(abs, (os::O_RDWR | os::O_CREATE) | os::O_TRUNC, mode.perm())
                if err_3 != nil {
                    return err_3
                }
                let (mutable n, _tmp_1) = io::copy(wf, tr)
                err_3 = _tmp_1
                {
                    let mutable close_err = wf.close()
                    if (close_err != nil) and (err_3 == nil) {
                        err_3 = close_err
                    }
                }
                if err_3 != nil {
                    return fmt::errorf("error writing to %s: %v", abs, err_3)
                }
                if n != f.size {
                    return fmt::errorf("only wrote %d bytes to %s; expected %d", n, abs, f.size)
                }
                if not f.mod_time.is_zero() {
                    {
                        let mutable err_4 = os::chtimes(abs, f.mod_time, f.mod_time)
                        if err_4 != nil {
                            log::printf("error changing modtime: %v", err_4)
                        }
                    }
                }
            }
            mode.is_dir() => {
                {
                    let mutable err_5 = os::mkdir_all(abs, 0755)
                    if err_5 != nil {
                        return err_5
                    }
                }
                made_dir[abs] = true
            }
            _ => {
                return fmt::errorf("tar file entry %s contained unsupported file type %v", f.name, mode)
            }
        }
    }
    return nil
}

// unpackZip is the zip implementation of unpackArchive.
function unpack_zip(mutable target_dir: string, mutable archive_file: string) -> Error {
    let (mutable zr, mutable err) = zip::open_reader(archive_file)
    if err != nil {
        return err
    }
    defer zr.close()
    for f in zr.reader.file {
        let mutable name = strings::trim_prefix(f.file_header.name, "go/")
        let mutable outpath = filepath::join(target_dir, name)
        if f.file_info().is_dir() {
            {
                let mutable err_1 = os::mkdir_all(outpath, 0755)
                if err_1 != nil {
                    return err_1
                }
            }
            continue
        }
        let (mutable rc, mutable err_2) = f.open()
        if err_2 != nil {
            return err_2
        }
        {
            let mutable err_3 = os::mkdir_all(filepath::dir(outpath), 0755)
            if err_3 != nil {
                return err_3
            }
        }
        let (mutable out, _tmp) = os::open_file(outpath, (os::O_WRONLY | os::O_CREATE) | os::O_TRUNC, f.mode())
        err_2 = _tmp
        if err_2 != nil {
            return err_2
        }
        (_, err_2) = io::copy(out, rc)
        rc.close()
        if err_2 != nil {
            out.close()
            return err_2
        }
        {
            let mutable err_4 = out.close()
            if err_4 != nil {
                return err_4
            }
        }
    }
    return nil
}

// verifySHA256 reports whether the named file has contents with
// SHA-256 of the given wantHex value.
function verify_sha256(mutable file: string, mutable want_hex: string) -> Error {
    let (mutable f, mutable err) = os::open(file)
    if err != nil {
        return err
    }
    defer f.close()
    let mutable hash = sha256::new()
    {
        let (_, mutable err_1) = io::copy(hash, f)
        if err_1 != nil {
            return err_1
        }
    }
    if fmt::sprintf("%x", hash.sum(nil)) != want_hex {
        return fmt::errorf("%s corrupt? does not have expected SHA-256 of %v", file, want_hex)
    }
    return nil
}

// slurpURLToString downloads the given URL and returns it as a string.
function slurp_url_to_string(mutable url: string) -> (string, Error) {
    let (mutable res, mutable err) = http::get(url)
    if err != nil {
        return ("", err)
    }
    defer res.body.close()
    if res.status_code != http::STATUS_OK {
        return ("", fmt::errorf("%s: %v", url, res.status))
    }
    let (mutable slurp, _tmp) = io::read_all(res.body)
    err = _tmp
    if err != nil {
        return ("", fmt::errorf("reading %s: %v", url, err))
    }
    return ((slurp as string), nil)
}

// copyFromURL downloads srcURL to dstFile.
function copy_from_url(mutable dst_file: string, mutable src_url: string) -> Error {
    let mutable err: Error = nil
    let (mutable f, _tmp) = os::create(dst_file)
    err = _tmp
    if err != nil {
        return err
    }
    defer function() {
        if err != nil {
            f.close()
            os::remove(dst_file)
        }
    }()
    let mutable c = &http::Client { transport: &UserAgentTransport { rt: &http::Transport { disable_compression: true, disable_keep_alives: true, proxy: http::proxy_from_environment } } }
    let (mutable res, _tmp_1) = c.get(src_url)
    err = _tmp_1
    if err != nil {
        return err
    }
    defer res.body.close()
    if res.status_code != http::STATUS_OK {
        return errors::new(res.status)
    }
    let mutable pw = &ProgressWriter { w: f, total: res.content_length, output: os::stderr }
    let (mutable n, _tmp_2) = io::copy(pw, res.body)
    err = _tmp_2
    if err != nil {
        return err
    }
    if (res.content_length != -1) and (res.content_length != n) {
        return fmt::errorf("copied %v bytes; expected %v", n, res.content_length)
    }
    pw.update()
    return f.close()
}

struct ProgressWriter {
    w: io::Writer,
    n: int64,
    total: int64,
    last: time::Time,
    formatted: boolean,
    output: io::Writer,
}

function (mutable p: &ProgressWriter).update() {
    let mutable end = " ..."
    if p.n == p.total {
        end = ""
    }
    if p.formatted {
        fmt::fprintf(p.output, "Downloaded %5.1f%% (%s / %s)%s\n", (100.0 * (p.n as float)) / (p.total as float), fmt_size(p.n), fmt_size(p.total), end)
    } else {
        fmt::fprintf(p.output, "Downloaded %5.1f%% (%*d / %d bytes)%s\n", (100.0 * (p.n as float)) / (p.total as float), ndigits(p.total), p.n, p.total, end)
    }
}

function ndigits(mutable i: int64) -> integer {
    let mutable n: integer = 0
    while i != 0 {
        n += 1
        i /= 10
    }
    return n
}

export function (mutable p: &ProgressWriter).write(mutable buf: [byte]) -> (integer, Error) {
    let mutable n: integer = 0
    let mutable err: Error = nil
    (n, err) = p.w.write(buf)
    p.n += (n as int64)
    {
        let mutable now = time::now()
        if now.unix() != p.last.unix() {
            p.update()
            p.last = now
        }
    }
    return (n, err)
}

// getOS returns runtime.GOOS. It exists as a function just for lazy
// testing of the Windows zip path when running on Linux/Darwin.
function get_os() -> string {
    return runtime::GOOS
}

// versionArchiveURL returns the zip or tar.gz URL of the given Go version.
function version_archive_url(mutable version: string) -> string {
    let mutable goos = get_os()
    let mutable ext = ".tar.gz"
    if goos == "windows" {
        ext = ".zip"
    }
    let mutable arch = runtime::GOARCH
    if (goos == "linux") and (runtime::GOARCH == "arm") {
        arch = "armv6l"
    }
    return ((((("https://dl.google.com/go/" + version) + ".") + goos) + "-") + arch) + ext
}

const CASE_INSENSITIVE_ENV = runtime::GOOS == "windows"

// unpackedOkay is a sentinel zero-byte file to indicate that the Go
// version was downloaded and unpacked successfully.
const UNPACKED_OKAY = ".unpacked-success"

function exe() -> string {
    if runtime::GOOS == "windows" {
        return ".exe"
    }
    return ""
}

function goroot(mutable version: string) -> (string, Error) {
    let (mutable home, mutable err) = homedir()
    if err != nil {
        return ("", fmt::errorf("failed to get home directory: %v", err))
    }
    return (filepath::join(home, "sdk", version), nil)
}

function homedir() -> (string, Error) {
    when get_os() is {
        "plan9" => {
            return ("", fmt::errorf("%q not yet supported", runtime::GOOS))
        }
        "windows" => {
            {
                let mutable dir = os::getenv("USERPROFILE")
                if dir != "" {
                    return (dir, nil)
                }
            }
            return ("", errors::new("can't find user home directory; %USERPROFILE% is empty"))
        }
        _ => {
            {
                let mutable dir_1 = os::getenv("HOME")
                if dir_1 != "" {
                    return (dir_1, nil)
                }
            }
            {
                let (mutable u, mutable err) = user::current()
                if (err == nil) and (u.home_dir != "") {
                    return (u.home_dir, nil)
                }
            }
            return ("", errors::new("can't find user home directory; $HOME is empty"))
        }
    }
}

function valid_rel_path(mutable p: string) -> boolean {
    if (((p == "") or strings::contains(p, "\\")) or strings::has_prefix(p, "/")) or strings::contains(p, "../") {
        return false
    }
    return true
}

struct UserAgentTransport {
    rt: http::RoundTripper,
}

export function (mutable uat: UserAgentTransport).round_trip(mutable r: &http::Request) -> (&http::Response, Error) {
    let mutable version = runtime::version()
    if strings::contains(version, "devel") {
        version = "devel"
    }
    r.header.set("User-Agent", "golang-x-build-version/" + version)
    return uat.rt.round_trip(r)
}

// dedupEnv returns a copy of env with any duplicates removed, in favor of
// later values.
// Items are expected to be on the normal environment "key=value" form.
// If caseInsensitive is true, the case of keys is ignored.
//
// This function is unnecessary when the binary is
// built with Go 1.9+, but keep it around for now until Go 1.8
// is no longer seen in the wild in common distros.
//
// This is copied verbatim from golang.org/x/build/envutil.Dedup at CL 10301
// (commit a91ae26).
function dedup_env(mutable case_insensitive: boolean, mutable env: [string]) -> [string] {
    let mutable out = ([string])::with_capacity(env.length())
    let mutable saw = ({string: integer})::new()
    for kv in env {
        let mutable eq = strings::index(kv, "=")
        if eq < 1 {
            out = out.appending(kv)
            continue
        }
        let mutable k = kv[..<eq]
        if case_insensitive {
            k = strings::to_lower(k)
        }
        {
            let (mutable dup_idx, mutable is_dup) = saw[k]
            if is_dup {
                out[dup_idx] = kv
            } else {
                saw[k] = out.length()
                out = out.appending(kv)
            }
        }
    }
    return out
}

function handle_signals() {
    signal::notify(Channel<os::Signal>::new(), signals_to_ignore...)
}
