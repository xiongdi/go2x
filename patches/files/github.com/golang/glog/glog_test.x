module glog

import bytes
import context
import flag
import fmt
import io.ioutil
import log as std_log
import path.filepath
import runtime
import strconv
import strings
import testing
import time
import "github.com/golang/glog/internal/logsink"

// Test that shortHostname works as advertised.
export function test_short_hostname(t: &testing::T) {
    for (hostname, expect) in ({string: string}) { "": "", "host": "host", "host.google.com": "host", "host.corp.google.com": "host" } {
        {
            let got = short_hostname(hostname)
            if expect != got {
                t.errorf("shortHostname(%q): expected %q, got %q", hostname, expect, got)
            }
        }
    }
}

// flushBuffer wraps a bytes.Buffer to satisfy flushSyncWriter.
struct FlushBuffer {
    export bytes::Buffer,
}

export function (f: &FlushBuffer).flush() -> Error {
    f.Buffer.reset()
    return nil
}

export function (f: &FlushBuffer).sync() -> Error {
    return nil
}

function (f: &FlushBuffer).filenames() -> [string] {
    return ([string]) { "<local name>" }
}

// swap sets the log writers and returns the old array.
function (mutable s: &FileSink).swap(writers: SeverityWriters) -> SeverityWriters {
    let mutable old: SeverityWriters = ([FlushSyncWriter; 4])::zero()
    function() {
        s.mu.lock()
        defer s.mu.unlock()
        old = s.file
        for (i, w) in writers {
            s.file[i] = w
        }
        return
    }()
    return old
}

// newBuffers sets the log writers to all new byte buffers and returns the old array.
function (s: &FileSink).new_buffers() -> SeverityWriters {
    return s.swap(SeverityWriters { &FlushBuffer {}, &FlushBuffer {}, &FlushBuffer {}, &FlushBuffer {} })
}

function (s: &FileSink).reset_buffers() {
    s.mu.lock()
    defer s.mu.unlock()
    for buf in s.file {
        if buf != nil {
            buf.flush()
        }
    }
}

// contents returns the specified log value as a string.
function contents(s: logsink::Severity) -> string {
    return assert_as<&FlushBuffer>(sinks.file.file[s]).string()
}

// contains reports whether the string is contained in the log.
function contains(s: logsink::Severity, str: string, t: &testing::T) -> boolean {
    return strings::contains(contents(s), str)
}

// setFlags configures the logging flags how the test expects them.
function set_flags() {
    to_stderr = false
}

// Test that Info works as advertised.
export function test_info(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let funcs = ([(args: [any]...) -> unit]) { info, function(args: [any]...) {
        info_context(context::background(), args)
    } }
    for f in funcs {
        sinks.file.reset_buffers()
        f("test")
        if not contains(logsink::INFO, "I", t) {
            t.errorf("Info has wrong character: %q", contents(logsink::INFO))
        }
        if not contains(logsink::INFO, "test", t) {
            t.error("Info failed")
        }
    }
}

export function test_info_depth(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let funcs = ([(d: integer, args: [any]...) -> unit]) { info_depth, function(d: integer, args: [any]...) {
        info_context_depth(context::background(), d + 1, args)
    } }
    for info_depth_1 in funcs {
        sinks.file.reset_buffers()
        let f = function() {
            info_depth_1(1, "depth-test1")
        }
        let (_, _, mutable want_line, _) = runtime::caller(0)
        info_depth_1(0, "depth-test0")
        f()
        let msgs = strings::split(strings::trim_suffix(contents(logsink::INFO), "\n"), "\n")
        if msgs.length() != 2 {
            t.fatalf("Got %d lines, expected 2", msgs.length())
        }
        for (i, m) in msgs {
            if not strings::has_prefix(m, "I") {
                t.errorf("InfoDepth[%d] has wrong character: %q", i, m)
            }
            let w = fmt::sprintf("depth-test%d", i)
            if not strings::contains(m, w) {
                t.errorf("InfoDepth[%d] missing %q: %q", i, w, m)
            }
            let msg = m[strings::last_index(m, ":") + 1..]
            let x = strings::index(msg, "]")
            if x < 0 {
                t.errorf("InfoDepth[%d]: missing ']': %q", i, m)
                continue
            }
            let (line, err) = strconv::atoi(msg[..<x])
            if err != nil {
                t.errorf("InfoDepth[%d]: bad line number: %q", i, m)
                continue
            }
            want_line += 1
            if want_line != line {
                t.errorf("InfoDepth[%d]: got line %d, want %d", i, line, want_line)
            }
        }
    }
}

function init() {
    copy_standard_log_to("INFO")
}

// Test that CopyStandardLogTo panics on bad input.
export function test_copy_standard_log_to_panic(t: &testing::T) {
    defer function() {
        {
            let (s, ok) = try_as<string>(recover())
            if not ok or not strings::contains(s, "LOG") {
                t.errorf("CopyStandardLogTo(\"LOG\") should have panicked: %v", s)
            }
        }
    }()
    copy_standard_log_to("LOG")
}

// Test that using the standard log package logs to INFO.
export function test_standard_log(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    std_log::print("test")
    if not contains(logsink::INFO, "I", t) {
        t.errorf("Info has wrong character: %q", contents(logsink::INFO))
    }
    if not contains(logsink::INFO, "test", t) {
        t.error("Info failed")
    }
}

// Test that the header has the correct format.
export function test_header(t: &testing::T) {
    set_flags()
    defer function(previous: () -> time::Time) {
        time_now = previous
    }(time_now)
    time_now = function() -> time::Time {
        return time::date(2006, 1, 2, 15, 4, 5, .067890e9, time::local)
    }
    let old_pid = pid
    defer function() {
        pid = old_pid
    }()
    pid = 1234
    defer sinks.file.swap(sinks.file.new_buffers())
    info("testHeader")
    let line: integer = 0
    let format = "I0102 15:04:05.067890 %7d glog_test.x:%d] testHeader\n"
    let got_pid: int64 = 0
    let (n, err) = fmt::sscanf(contents(logsink::INFO), format, &got_pid, &line)
    if (n != 2) or (err != nil) {
        t.errorf("log format error: %d elements, error %s:\n%s", n, err, contents(logsink::INFO))
    }
    {
        let want = (pid as int64)
        if got_pid != want {
            t.errorf("expected log line to be logged with process ID %d, got %d", want, got_pid)
        }
    }
    let want_1 = fmt::sprintf(format, got_pid, line)
    if contents(logsink::INFO) != want_1 {
        t.errorf("log format error: got:\n\t%q\nwant:\n\t%q", contents(logsink::INFO), want_1)
    }
}

// Test that an Error log goes to Warning and Info.
// Even in the Info log, the source character will be E, so the data should
// all be identical.
export function test_error(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let funcs = ([(args: [any]...) -> unit]) { error_val, function(args: [any]...) {
        error_context(context::background(), args)
    } }
    for error in funcs {
        sinks.file.reset_buffers()
        error("test")
        if not contains(logsink::ERROR, "E", t) {
            t.errorf("Error has wrong character: %q", contents(logsink::ERROR))
        }
        if not contains(logsink::ERROR, "test", t) {
            t.error("Error failed")
        }
        let str = contents(logsink::ERROR)
        if not contains(logsink::WARNING, str, t) {
            t.error("Warning failed")
        }
        if not contains(logsink::INFO, str, t) {
            t.error("Info failed")
        }
    }
}

// Test that a Warning log goes to Info.
// Even in the Info log, the source character will be W, so the data should
// all be identical.
export function test_warning(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let funcs = ([(args: [any]...) -> unit]) { warning, function(args: [any]...) {
        warning_context(context::background(), args)
    } }
    for warning_1 in funcs {
        sinks.file.reset_buffers()
        warning_1("test")
        if not contains(logsink::WARNING, "W", t) {
            t.errorf("Warning has wrong character: %q", contents(logsink::WARNING))
        }
        if not contains(logsink::WARNING, "test", t) {
            t.error("Warning failed")
        }
        let str = contents(logsink::WARNING)
        if not contains(logsink::INFO, str, t) {
            t.error("Info failed")
        }
    }
}

// Test that a V log goes to Info.
export function test_v(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("v").value.set("2")
        if err != nil {
            t.fatalf("Failed to set -v=2: %v", err)
        }
    }
    defer flag::lookup("v").value.set("0")
    let funcs = ([(args: [any]...) -> unit]) { v(2).info, function(args: [any]...) {
        v(2).info_context(context::background(), args)
    } }
    for info_1 in funcs {
        sinks.file.reset_buffers()
        info_1("test")
        if not contains(logsink::INFO, "I", t) {
            t.errorf("Info has wrong character: %q", contents(logsink::INFO))
        }
        if not contains(logsink::INFO, "test", t) {
            t.error("Info failed")
        }
    }
}

// Test that updating -v at runtime, while -vmodule is set to a non-empty
// value, resets the modules cache correctly.
export function test_v_flag_updates(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("vmodule").value.set("non_existent_module=3")
        if err != nil {
            t.fatalf("Failed to set -vmodule=log_test=3: %v", err)
        }
    }
    defer flag::lookup("vmodule").value.set("")
    {
        let err_1 = flag::lookup("v").value.set("3")
        if err_1 != nil {
            t.fatalf("Failed to set -v=3: %v", err_1)
        }
    }
    defer flag::lookup("v").value.set("0")
    if not v(2) {
        t.error("V(2) not enabled for 2")
    }
    if not v(3) {
        t.error("V(3) not enabled for 3")
    }
    {
        let err_2 = flag::lookup("v").value.set("2")
        if err_2 != nil {
            t.fatalf("Failed to set -v=2: %v", err_2)
        }
    }
    if not v(2) {
        t.error("V(2) not enabled for 2")
    }
    if v(3) {
        t.error("V(3) enabled for 3")
    }
}

// Test that an arbitrary log.Level value does not modify -v.
export function test_level(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("v").value.set("3")
        if err != nil {
            t.fatalf("Failed to set -v=3: %v", err)
        }
    }
    defer flag::lookup("v").value.set("0")
    let l: Level = 0
    {
        let (got, want) = (l.string(), "0")
        if got != want {
            t.errorf("l.String() = %q, want %q", got, want)
        }
    }
    {
        let err_1 = l.set("2")
        if err_1 != nil {
            t.fatalf("l.Set(2) failed: %v", err_1)
        }
    }
    {
        let (got_1, want_1) = (l.string(), "2")
        if got_1 != want_1 {
            t.errorf("l.String() = %q, want %q", got_1, want_1)
        }
    }
    {
        let (got_2, want_2) = (flag::lookup("v").value.string(), "3")
        if got_2 != want_2 {
            t.errorf("-v=%v, want %v", got_2, want_2)
        }
    }
}

// Test that a vmodule enables a log in this file.
export function test_vmodule_on(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("vmodule").value.set("glog_test=2")
        if err != nil {
            t.fatalf("Failed to set -vmodule=log_test=2: %v", err)
        }
    }
    defer flag::lookup("vmodule").value.set("")
    if not v(1) {
        t.error("V not enabled for 1")
    }
    if not v(2) {
        t.error("V not enabled for 2")
    }
    if v(3) {
        t.error("V enabled for 3")
    }
    v(2).info("test")
    if not contains(logsink::INFO, "I", t) {
        t.errorf("Info has wrong character: %q", contents(logsink::INFO))
    }
    if not contains(logsink::INFO, "test", t) {
        t.error("Info failed")
    }
}

// Test that a VDepth calculates the depth correctly.
export function test_v_depth(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("vmodule").value.set("glog_test=3")
        if err != nil {
            t.fatalf("Failed to set -vmodule=glog_test=3: %v", err)
        }
    }
    defer flag::lookup("vmodule").value.set("")
    if not v(3) {
        t.error("V not enabled for 3")
    }
    if not v_depth(0, 2) {
        t.error("VDepth(0) not enabled for 2")
    }
    if not v_depth(0, 3) {
        t.error("VDepth(0) not enabled for 3")
    }
    if v_depth(0, 4) {
        t.error("VDepth(0) enabled for 4")
    }
    if not run_in_another_module(function() -> boolean {
        return (v_depth(0, 3) as boolean)
    }) {
        t.error("VDepth(0) in closure not enabled for 3")
    }
    if run_in_another_module(function() -> boolean {
        return (v_depth(1, 3) as boolean)
    }) {
        t.error("VDepth(1) in closure enabled for 3")
    }
    if not run_in_another_module(function() -> boolean {
        return (v_depth(2, 3) as boolean)
    }) {
        t.error("VDepth(2) in closure not enabled for 3")
    }
}

// Test that a vmodule of another file does not enable a log in this file.
export function test_vmodule_off(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("vmodule").value.set("notthisfile=2")
        if err != nil {
            t.fatalf("Failed to set -vmodule=notthisfile=2: %v", err)
        }
    }
    defer flag::lookup("vmodule").value.set("")
    {
        let mutable i = 1
        while i <= 3 {
            if v((i as Level)) {
                t.errorf("V enabled for %d", i)
            }
            i += 1
        }
    }
    v(2).info("test")
    if contents(logsink::INFO) != "" {
        t.error("V logged incorrectly")
    }
}

// vGlobs are patterns that match/don't match this file at V=2.
let v_globs = ({string: boolean}) { "glog_test=1": false, "glog_test=2": true, "glog_test=3": true, "*=2": true, "?l*=2": true, "????_*=2": true, "??[mno]?_*t=2": true, "*x=2": false, "m*=2": false, "??_*=2": false, "?[abc]?_*t=2": false }

// Test that vmodule globbing works as advertised.
function test_vmodule_glob_1(pat: string, match: boolean, t: &testing::T) {
    t.helper()
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    {
        let err = flag::lookup("vmodule").value.set(pat)
        if err != nil {
            t.errorf("Failed to set -vmodule=%s: %v", pat, err)
        }
    }
    defer flag::lookup("vmodule").value.set("")
    if v(2) != (match as Verbose) {
        t.errorf("incorrect match for %q: got %t expected %t", pat, v(2), match)
    }
}

// Test that a vmodule globbing works as advertised.
export function test_vmodule_glob(t: &testing::T) {
    for (glob, match) in v_globs {
        test_vmodule_glob_1(glob, match, t)
    }
}

// Test that a vmodule globbing on a full path works as advertised.
export function test_vmodule_full_glob(t: &testing::T) {
    let (_, file, _, _) = runtime::caller(0)
    for (glob, match) in v_globs {
        test_vmodule_glob_1(filepath::join(filepath::dir(file), glob), match, t)
    }
}

// Test that a vmodule globbing across multiple directories works as advertised.
export function test_vmodule_full_glob_multiple_directories(t: &testing::T) {
    let (_, file, _, _) = runtime::caller(0)
    let dir = filepath::dir(filepath::dir(file))
    test_vmodule_glob_1(filepath::join(dir, "*/glog_test=2"), true, t)
    test_vmodule_glob_1(filepath::join(dir, "*/glog_????=2"), true, t)
}

function log_at_various_levels() {
    v(3).infof("level 3 message")
    v(2).infof("level 2 message")
    v(1).infof("level 1 message")
    infof("default level message")
}

export function test_rollover(t: &testing::T) {
    set_flags()
    defer function(previous: () -> time::Time) {
        time_now = previous
    }(time_now)
    let mutable fake_now = time::date(2024, 12, 23, 1, 23, 45, 0, time::local)
    time_now = function() -> time::Time {
        return fake_now
    }
    let tick = function(d: time::Duration) {
        fake_now = fake_now.add(d)
    }
    info("x")
    let (info_1, ok) = try_as<&SyncBuffer>(sinks.file.file[logsink::INFO])
    if not ok {
        t.fatal("info wasn't created")
    }
    info_1.flush()
    let (fi, mutable err) = info_1.file.stat()
    if err != nil {
        t.fatalf("Unable to stat log file %s: %v", info_1.file.name(), err)
    }
    let long_message = strings::repeat("x", 1024)
    defer function(previous_1: uint64) {
        max_size = previous_1
    }(max_size)
    max_size = ((fi.size() as uint64) + ((2 * long_message.length()) as uint64)) - 1
    let fname0 = info_1.file.name()
    tick(1500 * time::MILLISECOND)
    info(long_message)
    info(long_message)
    info_1.flush()
    let fname1 = info_1.file.name()
    if fname0 == fname1 {
        t.errorf("info.f.Name did not change: %v", fname0)
    }
    if info_1.nbytes >= max_size {
        t.errorf("file size was not reset: %d", info_1.nbytes)
    }
    let (f0, _tmp) = ioutil::read_file(fname0)
    err = _tmp
    if err != nil {
        t.fatalf("Unable to read file %s: %v", fname0, err)
    }
    if not bytes::has_suffix(f0, (FOOTER as [byte])) {
        t.errorf("%v: Missing footer %q", fname0, FOOTER)
    }
    let mutable found = false
    for l in bytes::split(f0, ("\n" as [byte])) {
        let file: string = ""
        (_, err) = fmt::sscanf((l as string), "Next log: %s\n", &file)
        if err != nil {
            continue
        }
        if file != fname1 {
            t.errorf("%v: Wanted next filename %s, got %s", fname0, fname1, file)
        }
        found = true
    }
    if not found {
        t.errorf("%v: Next log footer not found", fname0)
    }
    let (f1, _tmp_1) = ioutil::read_file(fname1)
    err = _tmp_1
    if err != nil {
        t.fatalf("Unable to read file %s: %v", fname1, err)
    }
    found = false
    for l_1 in bytes::split(f1, ("\n" as [byte])) {
        let file_1: string = ""
        (_, err) = fmt::sscanf((l_1 as string), "Previous log: %s\n", &file_1)
        if err != nil {
            continue
        }
        if file_1 != fname0 {
            t.errorf("%v: Wanted previous filename %s, got %s", fname1, fname0, file_1)
        }
        found = true
    }
    if not found {
        t.errorf("%v: Previous log header not found", fname1)
    }
    let (mutable n, _tmp_2) = names("INFO")
    err = _tmp_2
    if ((n.length() != 2) or (err != nil)) and (n[0] != fname0) and (n[1] != fname1) {
        t.errorf("Names(INFO) wanted [%s, %s]/nil, got %v/%v", fname0, fname1, n, err)
    }
    if fake_now.nanosecond() != 5e8 {
        t.fatalf("BUG: fake clock should be exactly at .5 seconds")
    }
    tick(499 * time::MILLISECOND)
    info(long_message)
    info(long_message)
    (n, err) = names("INFO")
    {
        let (got, want) = (n.length(), 2)
        if (got != want) or (err != nil) {
            t.errorf("Names(INFO) = %v (len=%v), %v, want %d names: expected no rotation within same second", n, got, err, want)
        }
    }
    tick(1 * time::MILLISECOND)
    info(long_message)
    info(long_message)
    (n, err) = names("INFO")
    {
        let (got_1, want_1) = (n.length(), 3)
        if (got_1 != want_1) or (err != nil) {
            t.errorf("Names(INFO) = %v (len=%v), %v, want %d names: expected a rotation after under a second when filename does not conflict", n, got_1, err, want_1)
        }
    }
    tick(time::MINUTE)
    info(long_message)
    info(long_message)
    (n, err) = names("INFO")
    {
        let (got_2, want_2) = (n.length(), 4)
        if (got_2 != want_2) or (err != nil) {
            t.errorf("Names(INFO) = %v (len=%v), %v, want %d names: expected a rotation after one minute since last rotation", n, got_2, err, want_2)
        }
    }
    if t.failed() {
        t.logf("========================================================")
        t.logf("%s:\n%s", fname0, f0)
        t.logf("========================================================")
        t.logf("%s:\n%s", fname1, f1)
    }
}

export function test_log_backtrace_at(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let mutable info_line: string = ""
    let set_trace_location = function(mutable file: string, line: integer, ok: boolean, delta: integer) {
        if not ok {
            t.fatal("could not get file:line")
        }
        (_, file) = filepath::split(file)
        info_line = fmt::sprintf("%s:%d", file, line + delta)
        let err = log_backtrace_at.set(info_line)
        if err != nil {
            t.fatal("error setting log_backtrace_at: ", err)
        }
    }
    {
        let (_, mutable file_1, line_1, ok_1) = runtime::caller(0)
        set_trace_location(file_1, line_1, ok_1, +2)
        info("we want a stack trace here")
    }
    let num_appearances = strings::count(contents(logsink::INFO), info_line)
    if num_appearances < 2 {
        t.fatal("got no trace back; log is ", contents(logsink::INFO))
    }
}

export function test_new_standard_logger_log_backtrace_at(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let s = new_standard_logger("INFO")
    let mutable info_line: string = ""
    let set_trace_location = function(mutable file: string, line: integer, ok: boolean, delta: integer) {
        if not ok {
            t.fatal("could not get file:line")
        }
        (_, file) = filepath::split(file)
        info_line = fmt::sprintf("%s:%d", file, line + delta)
        let err = log_backtrace_at.set(info_line)
        if err != nil {
            t.fatal("error setting log_backtrace_at: ", err)
        }
    }
    {
        let (_, mutable file_1, line_1, ok_1) = runtime::caller(0)
        set_trace_location(file_1, line_1, ok_1, +2)
        s.printf("we want a stack trace here")
    }
    let info_contents = contents(logsink::INFO)
    if strings::contains(info_contents, info_line + "] [") {
        t.fatal("got extra bracketing around log line contents; log is ", info_contents)
    }
    let num_appearances = strings::count(info_contents, info_line)
    if num_appearances < 2 {
        t.fatal("got no trace back; log is ", info_contents)
    }
}

// Test to make sure the log naming function works properly.
export function test_log_names(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    let (mutable n, mutable e) = names("FOO")
    if e == nil {
        t.errorf("Names(FOO) was %v/nil, should be []/error", n)
    }
    let h = sinks.file.file[logsink::INFO]
    sinks.file.file[logsink::INFO] = nil
    (n, e) = names("INFO")
    if e != err_no_log {
        t.errorf("Names(INFO) was %v/%v, should be [], ErrNoLog", n, e)
    }
    sinks.file.file[logsink::INFO] = h
    info("test")
    (n, e) = names("INFO")
    if (n.length() != 1) and (n[0] != "<local name>") {
        t.errorf("Names(INFO) got %s, want <local name>", n)
    }
}

export function test_log_length(t: &testing::T) {
    set_flags()
    defer sinks.file.swap(sinks.file.new_buffers())
    info(strings::repeat("X", logsink::MAX_LOG_MESSAGE_LEN * 2))
    {
        let c = contents(logsink::INFO)
        if c.length() != logsink::MAX_LOG_MESSAGE_LEN {
            t.errorf("Info was not truncated: got length %d, want %d, contents %q", c.length(), logsink::MAX_LOG_MESSAGE_LEN, c)
        }
    }
}

export function test_create_fails_if_exists(t: &testing::T) {
    let tmp = t.temp_dir()
    let now = time::now()
    {
        let (f, _, err) = create("INFO", now, tmp)
        if err != nil {
            t.errorf("create() failed on first call: %v", err)
        } else {
            f.close()
        }
    }
    {
        let (_, _, err_1) = create("INFO", now, tmp)
        if err_1 == nil {
            t.errorf("create() succeeded on second call, want error")
        }
    }
}
