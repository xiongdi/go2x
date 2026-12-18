// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Use an external test to avoid os/exec -> net/http -> crypto/x509 -> os/exec
// circular dependency on non-cx darwin.

// X 0.0.3 — src/os/exec/exec_test.x
module exec_test

import bufio
import bytes
import context
import errors
import flag
import fmt
import internal.poll
import internal.testenv
import io
import log
import net
import net.http
import net.http.httptest
import os
import os.exec
import os.exec.internal.fdtest
import os.signal
import path.filepath
import runtime
import runtime.debug
import strconv
import strings
import sync
import sync.atomic
import testing
import time

// have_unexpected_f_ds is set at init time to report whether any file descriptors
// were open at program start.
let mutable have_unexpected_f_ds: boolean

function init() {
    let mutable godebug = os::getenv("GODEBUG")
    if godebug != "" {
        godebug += ","
    }
    godebug += "execwait=2"
    os::setenv("GODEBUG", godebug)
    if os::getenv("GO_EXEC_TEST_PID") != "" {
        return
    }
    if runtime::GOOS == "windows" {
        return
    }
    {
        let mutable fd = 3 as uintptr
        while fd <= 100 {
            if poll::is_poll_descriptor(fd) {
                fd += 1
                continue
            }
            if fdtest::exists(fd) {
                have_unexpected_f_ds = true
                return
            }
            fd += 1
        }
    }
}

// test_main allows the test binary to impersonate many other binaries,
// some of which may manipulate os.Stdin, os.Stdout, and/or os.Stderr
// (and thus cannot run as an ordinary Test function, since the testing
// package monkey-patches those variables before running tests).
export function test_main(mutable m: &testing::M) {
    flag::parse()
    let pid = os::getpid()
    if os::getenv("GO_EXEC_TEST_PID") == "" {
        os::setenv("GO_EXEC_TEST_PID", strconv::itoa(pid))
        if runtime::GOOS == "windows" {
            os::setenv("NoDefaultCurrentDirectoryInExePath", "TRUE")
        }
        let mutable code = m.run()
        if code == 0 and flag::lookup("test.run").value.string() == "" and flag::lookup("test.list").value.string() == "" {
            for cmd in helper_commands.keys() {
                {
                    let (_, ok) = helper_command_used.load(cmd)
                    if not ok {
                        fmt::fprintf(os::stderr, "helper command unused: %q\n", cmd)
                        code = 1
                    }
                }
            }
        }
        if not testing::short() {
            runtime::gc()
            runtime::gc()
        }
        os::exit(code)
    }
    let mutable args = flag::args()
    if args.length() == 0 {
        fmt::fprintf(os::stderr, "No command\n")
        os::exit(2)
    }
    let mutable cmd: string = ""
    (cmd, args) = (args[0], args[1..])
    let (f, ok) = helper_commands[cmd]
    if not ok {
        fmt::fprintf(os::stderr, "Unknown command %q\n", cmd)
        os::exit(2)
    }
    f(args...)
    os::exit(0)
}

// register_helper_command registers a command that the test process can impersonate.
// A command should be registered in the same source file in which it is used.
// If all tests are run and pass, all registered commands must be used.
// (This prevents stale commands from accreting if tests are removed or
// refactored over time.)
function register_helper_command(name: string, f: ([string]...) -> unit) {
    if helper_commands[name] != nil {
        panic("duplicate command registered: " + name)
    }
    helper_commands[name] = f
}

// may_skip_helper_command records that the test that uses the named helper command
// was invoked, but may call Skip on the test before actually calling
// helperCommand.
function may_skip_helper_command(name: string) {
    helper_command_used.store(name, true)
}

// helper_command returns an exec.Cmd that will run the named helper command.
function helper_command(mutable t: &testing::T, name: string, args: [string]...) -> &exec::Cmd {
    t.helper()
    return helper_command_context(t, nil, name, args...)
}

// helper_command_context is like helperCommand, but also accepts a Context under
// which to run the command.
function helper_command_context(mutable t: &testing::T, ctx: context::Context, name: string, args: [string]...) -> &exec::Cmd {
    let mutable cmd: &exec::Cmd = nil
    helper_command_used.load_or_store(name, true)
    t.helper()
    let exe = testenv::executable(t)
    let cs = ([string]) { name }.extend(args)
    if ctx != nil {
        cmd = exec::command_context(ctx, exe, cs...)
    } else {
        cmd = exec::command(exe, cs...)
    }
    return cmd
}

let mutable helper_command_used: sync::Map

let mutable helper_commands: {string: ([string]...) -> unit} = {
    "echo": cmd_echo,
    "echoenv": cmd_echo_env,
    "cat": cmd_cat,
    "pipetest": cmd_pipe_test,
    "stdinClose": cmd_stdin_close,
    "exit": cmd_exit,
    "describefiles": cmd_describe_files,
    "stderrfail": cmd_stderr_fail,
    "yes": cmd_yes,
    "hang": cmd_hang,
}

function cmd_echo(args: [string]...) {
    let mutable iargs = ([any])::with_length(0)
    for s in args {
        iargs = iargs.appending(s)
    }
    fmt::println(iargs...)
}

function cmd_echo_env(args: [string]...) {
    for s in args {
        fmt::println(os::getenv(s))
    }
}

function cmd_cat(args: [string]...) {
    if args.length() == 0 {
        io::copy(os::stdout, os::stdin)
        return
    }
    let mutable exit = 0
    for fn in args {
        let (mutable f, err) = os::open(fn)
        if err != nil {
            fmt::fprintf(os::stderr, "Error: %v\n", err)
            exit = 2
        } else {
            defer f.close()
            io::copy(os::stdout, f)
        }
    }
    os::exit(exit)
}

function cmd_pipe_test(_: [string]...) {
    let mutable bufr = bufio::new_reader(os::stdin)
    loop {
        let (line, _, err) = bufr.read_line()
        if err == io::eof {
            break
        } else if err != nil {
            os::exit(1)
        }
        if bytes::has_prefix(line, "O:" as [byte]) {
            os::stdout.write(line)
            os::stdout.write(['\n'])
        } else if bytes::has_prefix(line, "E:" as [byte]) {
            os::stderr.write(line)
            os::stderr.write(['\n'])
        } else {
            os::exit(1)
        }
    }
}

function cmd_stdin_close(_: [string]...) {
    let (b, err) = io::read_all(os::stdin)
    if err != nil {
        fmt::fprintf(os::stderr, "Error: %v\n", err)
        os::exit(1)
    }
    {
        let s = b as string
        if s != STDIN_CLOSE_TEST_STRING {
            fmt::fprintf(os::stderr, "Error: Read %q, want %q", s, STDIN_CLOSE_TEST_STRING)
            os::exit(1)
        }
    }
}

function cmd_exit(args: [string]...) {
    let (n, _) = strconv::atoi(args[0])
    os::exit(n)
}

function cmd_describe_files(args: [string]...) {
    let f = os::new_file(3, "fd3")
    let (ln, err) = net::file_listener(f)
    if err == nil {
        fmt::printf("fd3: listener %s\n", ln.addr())
        ln.close()
    }
}

function cmd_stderr_fail(_: [string]...) {
    fmt::fprintf(os::stderr, "some stderr text\n")
    os::exit(1)
}

function cmd_yes(mutable args: [string]...) {
    if args.length() == 0 {
        args = ["y"]
    }
    let s = strings::join(args, " ") + "\n"
    loop {
        let (_, err) = os::stdout.write_string(s)
        if err != nil {
            os::exit(1)
        }
    }
}

export function test_echo(mutable t: &testing::T) {
    t.parallel()
    let (bs, err) = helper_command(t, "echo", "foo bar", "baz").output()
    if err != nil {
        t.errorf("echo: %v", err)
    }
    {
        let g = bs as string
        let e = "foo bar baz\n"
        if g != e {
            t.errorf("echo: want %q, got %q", e, g)
        }
    }
}

export function test_command_relative_name(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "echo", "foo")
    let base = filepath::base(os::args[0])
    let dir = filepath::dir(os::args[0])
    if dir == "." {
        t.skip("skipping; running test at root somehow")
    }
    let parent_dir = filepath::dir(dir)
    let dir_base = filepath::base(dir)
    if dir_base == "." {
        t.skipf("skipping; unexpected shallow dir of %q", dir)
    }
    cmd.path = filepath::join(dir_base, base)
    cmd.dir = parent_dir
    let (out, err) = cmd.output()
    if err != nil {
        t.errorf("echo: %v", err)
    }
    {
        let g = out as string
        let e = "foo\n"
        if g != e {
            t.errorf("echo: want %q, got %q", e, g)
        }
    }
}

export function test_cat_stdin(mutable t: &testing::T) {
    t.parallel()
    let input = "Input string\nLine 2"
    let mutable p = helper_command(t, "cat")
    p.stdin = strings::new_reader(input)
    let (bs, err) = p.output()
    if err != nil {
        t.errorf("cat: %v", err)
    }
    let s = bs as string
    if s != input {
        t.errorf("cat: want %q, got %q", input, s)
    }
}

export function test_echo_file_race(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "echo")
    let (stdin, err) = cmd.stdin_pipe()
    if err != nil {
        t.fatalf("StdinPipe: %v", err)
    }
    {
        let err = cmd.start()
        if err != nil {
            t.fatalf("Start: %v", err)
        }
    }
    let wrote = Channel<boolean>::new()
    concurrently { function() {
        defer wrote.close()
        fmt::fprint(stdin, "echo\n")
    }() }
    {
        let err = cmd.wait()
        if err != nil {
            t.fatalf("Wait: %v", err)
        }
    }
    wrote.receive()
}

export function test_cat_good_and_bad_file(mutable t: &testing::T) {
    t.parallel()
    let (bs, err) = helper_command(t, "cat", "/bogus/file.foo", "exec_test.x").combined_output()
    {
        let (_, ok) = try_as<&exec::ExitError>(err)
        if not ok {
            t.errorf("expected *exec.ExitError from cat combined; got %T: %v", err, err)
        }
    }
    let (err_line, body, ok) = strings::cut(bs as string, "\n")
    if not ok {
        t.fatalf("expected two lines from cat; got %q", bs)
    }
    if not strings::has_prefix(err_line, "Error: open /bogus/file.foo") {
        t.errorf("expected stderr to complain about file; got %q", err_line)
    }
    if not strings::contains(body, "export function test_cat_good_and_bad_file(") {
        t.errorf("expected test code; got %q (len %d)", body, body.length())
    }
}

export function test_no_exist_executable(mutable t: &testing::T) {
    t.parallel()
    let err = exec::command("/no-exist-executable").run()
    if err == nil {
        t.error("expected error from /no-exist-executable")
    }
}

export function test_exit_status(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "exit", "42")
    let err = cmd.run()
    let mutable want = "exit status 42"
    when runtime::GOOS is {
        "plan9" => {
            want = fmt::sprintf("exit status: '%s %d: 42'", filepath::base(cmd.path), cmd.process_state.pid())
        }
    }
    {
        let (mutable werr, ok) = try_as<&exec::ExitError>(err)
        if ok {
            {
                let s = werr.error()
                if s != want {
                    t.errorf("from exit 42 got exit %q, want %q", s, want)
                }
            }
        } else {
            t.fatalf("expected *exec.ExitError from exit 42; got %T: %v", err, err)
        }
    }
}

export function test_exit_code(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "exit", "42")
    cmd.run()
    let mutable want = 42
    if runtime::GOOS == "plan9" {
        want = 1
    }
    let mutable got = cmd.process_state.exit_code()
    if want != got {
        t.errorf("ExitCode got %d, want %d", got, want)
    }
    cmd = helper_command(t, "/no-exist-executable")
    cmd.run()
    want = 2
    if runtime::GOOS == "plan9" {
        want = 1
    }
    got = cmd.process_state.exit_code()
    if want != got {
        t.errorf("ExitCode got %d, want %d", got, want)
    }
    cmd = helper_command(t, "exit", "255")
    cmd.run()
    want = 255
    if runtime::GOOS == "plan9" {
        want = 1
    }
    got = cmd.process_state.exit_code()
    if want != got {
        t.errorf("ExitCode got %d, want %d", got, want)
    }
    cmd = helper_command(t, "cat")
    cmd.run()
    want = 0
    got = cmd.process_state.exit_code()
    if want != got {
        t.errorf("ExitCode got %d, want %d", got, want)
    }
    cmd = helper_command(t, "cat")
    want = -1
    got = cmd.process_state.exit_code()
    if want != got {
        t.errorf("ExitCode got %d, want %d", got, want)
    }
}

export function test_pipes(mutable t: &testing::T) {
    t.parallel()
    let check = function(what: string, err: Error) {
        if err != nil {
            t.fatalf("%s: %v", what, err)
        }
    }
    let mutable c = helper_command(t, "pipetest")
    let (stdin, mutable err) = c.stdin_pipe()
    check("StdinPipe", err)
    let (stdout, _re_0_1) = c.stdout_pipe()
    err = _re_0_1
    check("StdoutPipe", err)
    let (stderr, _re_1_1) = c.stderr_pipe()
    err = _re_1_1
    check("StderrPipe", err)
    let outbr = bufio::new_reader(stdout)
    let errbr = bufio::new_reader(stderr)
    let line = function(what: string, mutable br: &bufio::Reader) -> string {
        let (line, _, err) = br.read_line()
        if err != nil {
            t.fatalf("%s: %v", what, err)
        }
        return line as string
    }
    err = c.start()
    check("Start", err)
    (_, err) = stdin.write("O:I am output\n" as [byte])
    check("first stdin Write", err)
    {
        let g = line("first output line", outbr)
        let e = "O:I am output"
        if g != e {
            t.errorf("got %q, want %q", g, e)
        }
    }
    (_, err) = stdin.write("E:I am error\n" as [byte])
    check("second stdin Write", err)
    {
        let g = line("first error line", errbr)
        let e = "E:I am error"
        if g != e {
            t.errorf("got %q, want %q", g, e)
        }
    }
    (_, err) = stdin.write("O:I am output2\n" as [byte])
    check("third stdin Write 3", err)
    {
        let g = line("second output line", outbr)
        let e = "O:I am output2"
        if g != e {
            t.errorf("got %q, want %q", g, e)
        }
    }
    stdin.close()
    err = c.wait()
    check("Wait", err)
}

const STDIN_CLOSE_TEST_STRING = "Some test string."

// Issue 6270.
export function test_stdin_close(mutable t: &testing::T) {
    t.parallel()
    let check = function(what: string, err: Error) {
        if err != nil {
            t.fatalf("%s: %v", what, err)
        }
    }
    let mutable cmd = helper_command(t, "stdinClose")
    let (stdin, err) = cmd.stdin_pipe()
    check("StdinPipe", err)
    {
        let (_, ok) = try_as<interface { function fd() -> uintptr }>(stdin)
        if not ok {
            t.error("can't access methods of underlying *os.File")
        }
    }
    check("Start", cmd.start())
    let mutable wg = sync::WaitGroup {}
    wg.add(1)
    defer wg.wait()
    concurrently { function() {
        defer wg.done()
        let (_, err) = io::copy(stdin, strings::new_reader(STDIN_CLOSE_TEST_STRING))
        check("Copy", err)
        {
            let err = stdin.close()
            if err != nil and not errors::is_(err, os::err_closed) {
                t.errorf("Close: %v", err)
            }
        }
    }() }
    check("Wait", cmd.wait())
}

// Issue 17647.
// It used to be the case that TestStdinClose, above, would fail when
// run under the race detector. This test is a variant of TestStdinClose
// that also used to fail when run under the race detector.
// This test is run by cmd/dist under the race detector to verify that
// the race detector no longer reports any problems.
export function test_stdin_close_race(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "stdinClose")
    let (stdin, err) = cmd.stdin_pipe()
    if err != nil {
        t.fatalf("StdinPipe: %v", err)
    }
    {
        let err = cmd.start()
        if err != nil {
            t.fatalf("Start: %v", err)
        }
    }
    let mutable wg = sync::WaitGroup {}
    wg.add(2)
    defer wg.wait()
    concurrently { function() {
        defer wg.done()
        cmd.process.kill()
    }() }
    concurrently { function() {
        defer wg.done()
        io::copy(stdin, strings::new_reader("unexpected string"))
        {
            let err = stdin.close()
            if err != nil and not errors::is_(err, os::err_closed) {
                t.errorf("stdin.Close: %v", err)
            }
        }
    }() }
    {
        let err = cmd.wait()
        if err == nil {
            t.fatalf("Wait: succeeded unexpectedly")
        }
    }
}

// Issue 5071
export function test_pipe_look_path_leak(mutable t: &testing::T) {
    if runtime::GOOS == "windows" {
        t.skip("we don't currently suppore counting open handles on windows")
    }
    let open_f_ds = function() -> [uintptr] {
        let mutable fds: [uintptr] = nil
        {
            let mutable i = 0 as uintptr
            while i < 100 {
                if fdtest::exists(i) {
                    fds = fds.appending(i)
                }
                i += 1
            }
        }
        return fds
    }
    let mutable old = ({uintptr: boolean})::new()
    for fd in open_f_ds() {
        old[fd] = true
    }
    {
        let mutable i = 0
        while i < 6 {
            let mutable cmd = exec::command("something-that-does-not-exist-executable")
            cmd.stdout_pipe()
            cmd.stderr_pipe()
            cmd.stdin_pipe()
            {
                let err = cmd.run()
                if err == nil {
                    t.fatal("unexpected success")
                }
            }
            i += 1
        }
    }
    for fd in open_f_ds() {
        if not old[fd] {
            t.errorf("leaked file descriptor %v", fd)
        }
    }
}

export function test_extra_files(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("skipping test in short mode that would build a helper binary")
    }
    if have_unexpected_f_ds {
        t.skip("skipping test because test was run with FDs open")
    }
    testenv::must_have_exec(t)
    testenv::must_have_go_build(t)
    testenv::must_internal_link(t, testenv::no_special_build_types)
    if runtime::GOOS == "windows" {
        t.skipf("skipping test on %q", runtime::GOOS)
    }
    let (ln, mutable err) = net::listen("tcp", "127.0.0.1:0")
    if err != nil {
        t.fatal(err)
    }
    defer ln.close()
    let (mutable f, _re_2_1) = (assert_as<&net::TCPListener>(ln)).file()
    err = _re_2_1
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let (ln2, _re_3_1) = net::file_listener(f)
    err = _re_3_1
    if err != nil {
        t.fatal(err)
    }
    defer ln2.close()
    let mutable ts = httptest::new_unstarted_server(function(w: http::ResponseWriter, r: &http::Request) {
    } as http::HandlerFunc)
    ts.config.error_log = log::new(io::discard, "", 0)
    ts.start_tls()
    defer ts.close()
    (_, err) = http::get(ts.url)
    if err == nil {
        t.errorf("success trying to fetch %s; want an error", ts.url)
    }
    let (mutable tf, _re_4_1) = os::create_temp("", "")
    err = _re_4_1
    if err != nil {
        t.fatalf("TempFile: %v", err)
    }
    defer os::remove(tf.name())
    defer tf.close()
    const TEXT = "Hello, fd 3!"
    (_, err) = tf.write(TEXT as [byte])
    if err != nil {
        t.fatalf("Write: %v", err)
    }
    (_, err) = tf.seek(0, io::SEEK_START)
    if err != nil {
        t.fatalf("Seek: %v", err)
    }
    let tempdir = t.temp_dir()
    let exe = filepath::join(tempdir, "read3.exe")
    let mutable c = testenv::command(t, testenv::go_tool_path(t), "build", "-o", exe, "read3.x")
    c.env = os::environ().appending("CX_ENABLED=0")
    {
        let (output, err) = c.combined_output()
        if err != nil {
            t.logf("x build -o %s read3.x\n%s", exe, output)
            t.fatalf("go build failed: %v", err)
        }
    }
    let mutable ctx = context::background()
    {
        let (mutable deadline, ok) = t.deadline()
        if ok {
            deadline = deadline.add(-time::until(deadline) / 5)
            let mutable cancel: context::CancelFunc = nil
            (ctx, cancel) = context::with_deadline(ctx, deadline)
            defer cancel()
        }
    }
    c = exec::command_context(ctx, exe)
    let mutable stdout = strings::Builder {}
    let mutable stderr = strings::Builder {}
    c.stdout = &stdout
    c.stderr = &stderr
    c.extra_files = [tf]
    if runtime::GOOS == "illumos" {
        c.env = os::environ().appending("GOMAXPROCS=1")
    }
    err = c.run()
    if err != nil {
        t.fatalf("Run: %v\n--- stdout:\n%s--- stderr:\n%s", err, stdout.string(), stderr.string())
    }
    if stdout.string() != TEXT {
        t.errorf("got stdout %q, stderr %q; want %q on stdout", stdout.string(), stderr.string(), TEXT)
    }
}

export function test_extra_files_race(mutable t: &testing::T) {
    if runtime::GOOS == "windows" {
        may_skip_helper_command("describefiles")
        t.skip("no operating system support; skipping")
    }
    t.parallel()
    let listen = function() -> net::Listener {
        let (ln, err) = net::listen("tcp", "127.0.0.1:0")
        if err != nil {
            t.fatal(err)
        }
        return ln
    }
    let listener_file = function(ln: net::Listener) -> &os::File {
        let (f, err) = (assert_as<&net::TCPListener>(ln)).file()
        if err != nil {
            t.fatal(err)
        }
        return f
    }
    let run_command = function(mutable c: &exec::Cmd, out: Channel<string>) {
        let (bout, err) = c.combined_output()
        if err != nil {
            out.send("ERROR:" + err.error())
        } else {
            out.send(bout as string)
        }
    }
    {
        let mutable i = 0
        while i < 10 {
            if testing::short() and i >= 3 {
                break
            }
            let la = listen()
            let mutable ca = helper_command(t, "describefiles")
            ca.extra_files = [listener_file(la)]
            let lb = listen()
            let mutable cb = helper_command(t, "describefiles")
            cb.extra_files = [listener_file(lb)]
            let ares = Channel<string>::new()
            let bres = Channel<string>::new()
            concurrently { run_command(ca, ares) }
            concurrently { run_command(cb, bres) }
            {
                let got = ares.receive()
                let want = fmt::sprintf("fd3: listener %s\n", la.addr())
                if got != want {
                    t.errorf("iteration %d, process A got:\n%s\nwant:\n%s\n", i, got, want)
                }
            }
            {
                let got = bres.receive()
                let want = fmt::sprintf("fd3: listener %s\n", lb.addr())
                if got != want {
                    t.errorf("iteration %d, process B got:\n%s\nwant:\n%s\n", i, got, want)
                }
            }
            la.close()
            lb.close()
            for f in ca.extra_files {
                f.close()
            }
            for f in cb.extra_files {
                f.close()
            }
            i += 1
        }
    }
}

struct DelayedInfiniteReader {}

export function (DelayedInfiniteReader).read(mutable b: [byte]) -> (integer, Error) {
    time::sleep(100 * time::MILLISECOND)
    for i in 0..<b.length() {
        b[i] = 'x'
    }
    return (b.length(), nil)
}

// Issue 9173: ignore stdin pipe writes if the program completes successfully.
export function test_ignore_pipe_error_on_success(mutable t: &testing::T) {
    t.parallel()
    let test_with = function(r: io::Reader) -> (&testing::T) -> unit {
        return function(mutable t: &testing::T) {
            t.parallel()
            let mutable cmd = helper_command(t, "echo", "foo")
            let mutable out = strings::Builder {}
            cmd.stdin = r
            cmd.stdout = &out
            {
                let err = cmd.run()
                if err != nil {
                    t.fatal(err)
                }
            }
            {
                let got = out.string()
                let want = "foo\n"
                if got != want {
                    t.errorf("output = %q; want %q", got, want)
                }
            }
        }
    }
    t.run("10MB", test_with(strings::new_reader(strings::repeat("x", 10 << 20))))
    t.run("Infinite", test_with(DelayedInfiniteReader {}))
}

struct BadWriter {}

export function (w: &BadWriter).write(data: [byte]) -> (integer, Error) {
    return (0, io::err_unexpected_eof)
}

export function test_close_pipe_on_copy_error(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "yes")
    cmd.stdout = &BadWriter {}
    let err = cmd.run()
    if err == nil {
        t.errorf("yes unexpectedly completed successfully")
    }
}

export function test_output_stderr_capture(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "stderrfail")
    let (_, err) = cmd.output()
    let (ee, ok) = try_as<&exec::ExitError>(err)
    if not ok {
        t.fatalf("Output error type = %T; want ExitError", err)
    }
    let got = ee.stderr as string
    let want = "some stderr text\n"
    if got != want {
        t.errorf("ExitError.Stderr = %q; want %q", got, want)
    }
}

export function test_context(mutable t: &testing::T) {
    t.parallel()
    let (ctx, cancel) = context::with_cancel(context::background())
    let mutable c = helper_command_context(t, ctx, "pipetest")
    let (stdin, mutable err) = c.stdin_pipe()
    if err != nil {
        t.fatal(err)
    }
    let (stdout, _re_5_1) = c.stdout_pipe()
    err = _re_5_1
    if err != nil {
        t.fatal(err)
    }
    {
        let err = c.start()
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = stdin.write("O:hi\n" as [byte])
        if err != nil {
            t.fatal(err)
        }
    }
    let buf = ([byte])::with_length(5)
    let (n, _re_6_1) = io::read_full(stdout, buf)
    err = _re_6_1
    if n != buf.length() or err != nil or buf as string != "O:hi\n" {
        t.fatalf("ReadFull = %d, %v, %q", n, err, buf[..<n])
    }
    concurrently { cancel() }
    {
        let err = c.wait()
        if err == nil {
            t.fatal("expected Wait failure")
        }
    }
}

export function test_context_cancel(mutable t: &testing::T) {
    if runtime::GOOS == "netbsd" and runtime::GOARCH == "arm64" {
        may_skip_helper_command("cat")
        testenv::skip_flaky(t, 42061)
    }
    t.parallel()
    let (ctx, cancel) = context::with_cancel(context::background())
    defer cancel()
    let mutable c = helper_command_context(t, ctx, "cat")
    let (stdin, err) = c.stdin_pipe()
    if err != nil {
        t.fatal(err)
    }
    defer stdin.close()
    {
        let err = c.start()
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = io::write_string(stdin, "echo")
        if err != nil {
            t.fatal(err)
        }
    }
    cancel()
    let start = time::now()
    let mutable delay = 1 * time::MILLISECOND
    loop {
        {
            let (_, err) = io::write_string(stdin, "echo")
            if err != nil {
                break
            }
        }
        if time::since(start) > time::MINUTE {
            debug::set_traceback("system")
            panic("canceling context did not stop program")
        }
        delay *= 2
        if delay > 1 * time::SECOND {
            delay = 1 * time::SECOND
        }
        time::sleep(delay)
    }
    {
        let err = c.wait()
        if err == nil {
            t.error("program unexpectedly exited successfully")
        } else {
            t.logf("exit status: %v", err)
        }
    }
}

// test that environment variables are de-duped.
export function test_dedup_env_echo(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "echoenv", "FOO")
    cmd.env = cmd.environ().appending_all(["FOO=bad", "FOO=good"])
    let (out, err) = cmd.combined_output()
    if err != nil {
        t.fatal(err)
    }
    {
        let got = strings::trim_space(out as string)
        let want = "good"
        if got != want {
            t.errorf("output = %q; want %q", got, want)
        }
    }
}

export function test_env_nul_character(mutable t: &testing::T) {
    if runtime::GOOS == "plan9" {
        t.skip("plan9 explicitly allows NUL in the environment")
    }
    let mutable cmd = helper_command(t, "echoenv", "FOO", "BAR")
    cmd.env = cmd.environ().appending("FOO=foo\x00BAR=bar")
    let (out, err) = cmd.combined_output()
    if err == nil {
        t.errorf("output = %q; want error", out as string)
    }
}

export function test_string(mutable t: &testing::T) {
    t.parallel()
    let (echo_path, err) = exec::look_path("echo")
    if err != nil {
        t.skip(err)
    }
    let tests = ([struct { path: string, args: [string], want: string }; 3]) { struct { path: string, args: [string], want: string } { path: "echo", args: nil, want: echo_path }, struct { path: string, args: [string], want: string } { path: "echo", args: ["a"], want: echo_path + " a" }, struct { path: string, args: [string], want: string } { path: "echo", args: ["a", "b"], want: echo_path + " a b" } }
    for test in tests {
        let mutable cmd = exec::command(test.path, test.args...)
        {
            let got = cmd.string()
            if got != test.want {
                t.errorf("String(%q, %q) = %q, want %q", test.path, test.args, got, test.want)
            }
        }
    }
}

export function test_string_path_not_resolved(mutable t: &testing::T) {
    t.parallel()
    let (_, err) = exec::look_path("makemeasandwich")
    if err == nil {
        t.skip("wow, thanks")
    }
    let mutable cmd = exec::command("makemeasandwich", "-lettuce")
    let want = "makemeasandwich -lettuce"
    {
        let got = cmd.string()
        if got != want {
            t.errorf("String(%q, %q) = %q, want %q", "makemeasandwich", "-lettuce", got, want)
        }
    }
}

export function test_no_path(mutable t: &testing::T) {
    let err = (&exec::Cmd {}).start()
    let want = "exec: no command"
    if err == nil or err.error() != want {
        t.errorf("new(Cmd).Start() = %v, want %q", err, want)
    }
}

// test_double_start_leaves_pipes_open checks for a regression in which calling
// Start twice, which returns an error on the second call, would spuriously
// close the pipes established in the first call.
export function test_double_start_leaves_pipes_open(mutable t: &testing::T) {
    t.parallel()
    let mutable cmd = helper_command(t, "pipetest")
    let (in, mutable err) = cmd.stdin_pipe()
    if err != nil {
        t.fatal(err)
    }
    let (out, _re_7_1) = cmd.stdout_pipe()
    err = _re_7_1
    if err != nil {
        t.fatal(err)
    }
    {
        let err = cmd.start()
        if err != nil {
            t.fatal(err)
        }
    }
    t.cleanup(function() {
        {
            let err = cmd.wait()
            if err != nil {
                t.error(err)
            }
        }
    })
    {
        let err = cmd.start()
        if err == nil or not strings::has_suffix(err.error(), "already started") {
            t.fatalf("second call to Start returned a nil; want an 'already started' error")
        }
    }
    let outc = Channel<[byte]>::new(1)
    concurrently { function() {
        let (b, err) = io::read_all(out)
        if err != nil {
            t.error(err)
        }
        outc.send(b)
    }() }
    const MSG = "O:Hello, pipe!\n"
    (_, err) = io::write_string(in, MSG)
    if err != nil {
        t.fatal(err)
    }
    in.close()
    let b = outc.receive()
    if not bytes::equal(b, MSG as [byte]) {
        t.fatalf("read %q from stdout pipe; want %q", b, MSG)
    }
}

function cmd_hang(args: [string]...) {
    let (sleep, err) = time::parse_duration(args[0])
    if err != nil {
        panic(err)
    }
    let mutable fs = flag::new_flag_set("hang", flag::EXIT_ON_ERROR)
    let exit_on_interrupt = fs.bool("interrupt", false, "if true, commands should exit 0 on os.Interrupt")
    let subsleep = fs.duration("subsleep", 0, "amount of time for the 'hang' helper to leave an orphaned subprocess sleeping with stderr open")
    let probe = fs.duration("probe", 0, "if nonzero, the 'hang' helper should write to stderr at this interval, and exit nonzero if a write fails")
    let read = fs.bool("read", false, "if true, the 'hang' helper should read stdin to completion before sleeping")
    fs.parse(args[1..])
    let pid = os::getpid()
    if *subsleep != 0 {
        let mutable cmd = exec::command(testenv::executable(nil), "hang", subsleep.string(), "-read=true", "-probe=" + probe.string())
        cmd.stdin = os::stdin
        cmd.stderr = os::stderr
        let (out, err) = cmd.stdout_pipe()
        if err != nil {
            fmt::fprintln(os::stderr, err)
            os::exit(1)
        }
        cmd.start()
        let buf = &strings::Builder {}
        {
            let (_, err) = io::copy(buf, out)
            if err != nil {
                fmt::fprintln(os::stderr, err)
                cmd.process.kill()
                cmd.wait()
                os::exit(1)
            }
        }
        fmt::fprintf(os::stderr, "%d: started %d: %v\n", pid, cmd.process.pid, cmd)
        concurrently { cmd.wait() }
    }
    if *exit_on_interrupt {
        let c = Channel<os::Signal>::new(1)
        signal::notify(c, os::interrupt)
        concurrently { function() {
            let sig = c.receive()
            fmt::fprintf(os::stderr, "%d: received %v\n", pid, sig)
            os::exit(0)
        }() }
    } else {
        signal::ignore(os::interrupt)
    }
    os::stdout.close()
    if *read {
        if pipe_signal != nil {
            signal::ignore(pipe_signal)
        }
        let mutable r = bufio::new_reader(os::stdin)
        loop {
            let (line, err) = r.read_bytes('\n')
            if line.length() > 0 {
                fmt::fprintf(os::stderr, "%d: read %s", pid, line)
            }
            if err != nil {
                fmt::fprintf(os::stderr, "%d: finished read: %v", pid, err)
                break
            }
        }
    }
    if *probe != 0 {
        let ticker = time::new_ticker(*probe)
        concurrently { function() {
            for _ in ticker.c {
                {
                    let (_, err) = fmt::fprintf(os::stderr, "%d: ok\n", pid)
                    if err != nil {
                        os::exit(1)
                    }
                }
            }
        }() }
    }
    if sleep != 0 {
        time::sleep(sleep)
        fmt::fprintf(os::stderr, "%d: slept %v\n", pid, sleep)
    }
}

// A tickReader reads an unbounded sequence of timestamps at no more than a
// fixed interval.
struct TickReader {
    interval: time::Duration,
    last_tick: time::Time,
    s: string,
}

function new_tick_reader(interval: time::Duration) -> &TickReader {
    return &TickReader { interval: interval }
}

export function (mutable r: &TickReader).read(p: [byte]) -> (integer, Error) {
    let mutable n: integer = 0
    if r.s.length() == 0 {
        {
            let d = r.interval - time::since(r.last_tick)
            if d > 0 {
                time::sleep(d)
            }
        }
        r.last_tick = time::now()
        r.s = r.last_tick.format(time::RFC3339_NANO + "\n")
    }
    n = p.copy_from(r.s)
    r.s = r.s[n..]
    return (n, nil)
}

function start_hang(mutable t: &testing::T, ctx: context::Context, hang_time: time::Duration, interrupt: os::Signal, wait_delay: time::Duration, flags: [string]...) -> &exec::Cmd {
    t.helper()
    let args = ([string]) { hang_time.string() }.extend(flags)
    let mutable cmd = helper_command_context(t, ctx, "hang", args...)
    cmd.stdin = new_tick_reader(1 * time::MILLISECOND)
    cmd.stderr = &strings::Builder {}
    if interrupt == nil {
        cmd.cancel = nil
    } else {
        cmd.cancel = function() -> Error {
            return cmd.process.signal(interrupt)
        }
    }
    cmd.wait_delay = wait_delay
    let (out, err) = cmd.stdout_pipe()
    if err != nil {
        t.fatal(err)
    }
    t.log(cmd)
    {
        let err = cmd.start()
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable buf = &strings::Builder {}
    {
        let (_, err) = io::copy(buf, out)
        if err != nil {
            t.error(err)
            cmd.process.kill()
            cmd.wait()
            t.fail_now()
        }
    }
    if buf.len() > 0 {
        t.logf("stdout %v:\n%s", cmd.args, buf)
    }
    return cmd
}

export function test_wait_interrupt(mutable t: &testing::T) {
    t.parallel()
    // TOO_LONG is an arbitrary duration that is expected to be much longer than
    // the test runs, but short enough that leaked processes will eventually exit
    // on their own.
    const TOO_LONG = 10 * time::MINUTE
    t.run("Wait", function(mutable t: &testing::T) {
        t.parallel()
        let mutable cmd = start_hang(t, context::background(), 1 * time::MILLISECOND, os::kill, 0)
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        if err != nil {
            t.errorf("Wait: %v; want <nil>", err)
        }
        {
            let mutable ps = cmd.process_state
            if not ps.exited() {
                t.errorf("cmd did not exit: %v", ps)
            } else {
                {
                    let code = ps.exit_code()
                    if code != 0 {
                        t.errorf("cmd.ProcessState.ExitCode() = %v; want 0", code)
                    }
                }
            }
        }
    })
    t.run("WaitDelay", function(mutable t: &testing::T) {
        if runtime::GOOS == "windows" {
            t.skipf("skipping: os.Interrupt is not implemented on Windows")
        }
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        let mutable cmd = start_hang(t, ctx, TOO_LONG, nil, TOO_LONG, "-interrupt=true")
        cancel()
        time::sleep(1 * time::MILLISECOND)
        {
            let err = cmd.process.signal(os::interrupt)
            if err != nil {
                t.error(err)
            }
        }
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        if err != nil {
            t.errorf("Wait: %v; want nil", err)
        }
        {
            let mutable ps = cmd.process_state
            if not ps.exited() {
                t.errorf("cmd did not exit: %v", ps)
            } else {
                {
                    let code = ps.exit_code()
                    if code != 0 {
                        t.errorf("cmd.ProcessState.ExitCode() = %v; want 0", code)
                    }
                }
            }
        }
    })
    t.run("SIGKILL-hang", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        let mutable cmd = start_hang(t, ctx, TOO_LONG, os::kill, 10 * time::MILLISECOND, "-subsleep=10m", "-probe=1ms")
        cancel()
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        {
            let (ee, ok) = errors::as_type<&exec::ExitError>(err)
            if not ok {
                t.errorf("Wait error = %v; want %T", err, ee)
            }
        }
    })
    t.run("Exit-hang", function(mutable t: &testing::T) {
        t.parallel()
        let mutable cmd = start_hang(t, context::background(), 1 * time::MILLISECOND, nil, 10 * time::MILLISECOND, "-subsleep=10m", "-probe=1ms")
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        if not errors::is_(err, exec::err_wait_delay) {
            t.errorf("Wait error = %v; want %T", err, exec::err_wait_delay)
        }
    })
    t.run("SIGINT-ignored", function(mutable t: &testing::T) {
        if runtime::GOOS == "windows" {
            t.skipf("skipping: os.Interrupt is not implemented on Windows")
        }
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        let mutable cmd = start_hang(t, ctx, TOO_LONG, os::interrupt, 10 * time::MILLISECOND, "-interrupt=false")
        cancel()
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        {
            let (ee, ok) = errors::as_type<&exec::ExitError>(err)
            if not ok {
                t.errorf("Wait error = %v; want %T", err, ee)
            }
        }
    })
    t.run("SIGINT-handled", function(mutable t: &testing::T) {
        if runtime::GOOS == "windows" {
            t.skipf("skipping: os.Interrupt is not implemented on Windows")
        }
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        let mutable cmd = start_hang(t, ctx, TOO_LONG, os::interrupt, 0, "-interrupt=true")
        cancel()
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        if not errors::is_(err, ctx.err()) {
            t.errorf("Wait error = %v; want %v", err, ctx.err())
        }
        {
            let mutable ps = cmd.process_state
            if not ps.exited() {
                t.errorf("cmd did not exit: %v", ps)
            } else {
                {
                    let code = ps.exit_code()
                    if code != 0 {
                        t.errorf("cmd.ProcessState.ExitCode() = %v; want 0", code)
                    }
                }
            }
        }
    })
    t.run("SIGQUIT", function(mutable t: &testing::T) {
        if quit_signal == nil {
            t.skipf("skipping: SIGQUIT is not supported on %v", runtime::GOOS)
        }
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        let mutable cmd = start_hang(t, ctx, TOO_LONG, quit_signal, 0)
        cancel()
        let err = cmd.wait()
        t.logf("stderr:\n%s", cmd.stderr)
        t.logf("[%d] %v", cmd.process.pid, err)
        {
            let (_, ok) = errors::as_type<&exec::ExitError>(err)
            if not ok {
                t.errorf("Wait error = %v; want %v", err, ctx.err())
            }
        }
        {
            let mutable ps = cmd.process_state
            if not ps.exited() {
                t.errorf("cmd did not exit: %v", ps)
            } else {
                {
                    let code = ps.exit_code()
                    if code != 2 {
                        t.errorf("cmd.ProcessState.ExitCode() = %v; want 2", code)
                    }
                }
            }
        }
        if not strings::contains(fmt::sprint(cmd.stderr), "\n\ngoroutine ") {
            t.errorf("cmd.Stderr does not contain a goroutine dump")
        }
    })
}

export function test_cancel_errors(mutable t: &testing::T) {
    t.parallel()
    t.run("success after error", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        defer cancel()
        let mutable cmd = helper_command_context(t, ctx, "pipetest")
        let (stdin, mutable err) = cmd.stdin_pipe()
        if err != nil {
            t.fatal(err)
        }
        let err_arbitrary = errors::new("arbitrary error")
        cmd.cancel = function() -> Error {
            stdin.close()
            t.logf("Cancel returning %v", err_arbitrary)
            return err_arbitrary
        }
        {
            let err = cmd.start()
            if err != nil {
                t.fatal(err)
            }
        }
        cancel()
        err = cmd.wait()
        t.logf("[%d] %v", cmd.process.pid, err)
        if not errors::is_(err, err_arbitrary) or err == err_arbitrary {
            t.errorf("Wait error = %v; want an error wrapping %v", err, err_arbitrary)
        }
    })
    t.run("success after ErrProcessDone", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        defer cancel()
        let mutable cmd = helper_command_context(t, ctx, "pipetest")
        let (stdin, mutable err) = cmd.stdin_pipe()
        if err != nil {
            t.fatal(err)
        }
        let (stdout, _re_8_1) = cmd.stdout_pipe()
        err = _re_8_1
        if err != nil {
            t.fatal(err)
        }
        let interrupt_called = Channel<struct {}>::new()
        let done = Channel<struct {}>::new()
        cmd.cancel = function() -> Error {
            interrupt_called.close()
            done.receive()
            t.logf("Cancel returning an error wrapping ErrProcessDone")
            return fmt::errorf("%w: stdout closed", os::err_process_done)
        }
        {
            let err = cmd.start()
            if err != nil {
                t.fatal(err)
            }
        }
        cancel()
        interrupt_called.receive()
        stdin.close()
        io::copy(io::discard, stdout)
        done.close()
        err = cmd.wait()
        t.logf("[%d] %v", cmd.process.pid, err)
        if err != nil {
            t.errorf("Wait error = %v; want nil", err)
        }
    })
    t.run("killed after error", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        defer cancel()
        let mutable cmd = helper_command_context(t, ctx, "pipetest")
        let (stdin, mutable err) = cmd.stdin_pipe()
        if err != nil {
            t.fatal(err)
        }
        defer stdin.close()
        let err_arbitrary = errors::new("arbitrary error")
        let mutable interrupt_called = atomic::Bool {}
        cmd.cancel = function() -> Error {
            t.logf("Cancel called")
            interrupt_called.store(true)
            return err_arbitrary
        }
        cmd.wait_delay = 1 * time::MILLISECOND
        {
            let err = cmd.start()
            if err != nil {
                t.fatal(err)
            }
        }
        cancel()
        err = cmd.wait()
        t.logf("[%d] %v", cmd.process.pid, err)
        if not interrupt_called.load() {
            t.errorf("Cancel was not called when the context was canceled")
        }
        {
            let (_, ok) = try_as<&exec::ExitError>(err)
            if not ok {
                t.errorf("Wait error = %v; want *exec.ExitError", err)
            }
        }
    })
    t.run("killed after spurious ErrProcessDone", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        defer cancel()
        let mutable cmd = helper_command_context(t, ctx, "pipetest")
        let (stdin, mutable err) = cmd.stdin_pipe()
        if err != nil {
            t.fatal(err)
        }
        defer stdin.close()
        let mutable interrupt_called = atomic::Bool {}
        cmd.cancel = function() -> Error {
            t.logf("Cancel returning an error wrapping ErrProcessDone")
            interrupt_called.store(true)
            return fmt::errorf("%w: stdout closed", os::err_process_done)
        }
        cmd.wait_delay = 1 * time::MILLISECOND
        {
            let err = cmd.start()
            if err != nil {
                t.fatal(err)
            }
        }
        cancel()
        err = cmd.wait()
        t.logf("[%d] %v", cmd.process.pid, err)
        if not interrupt_called.load() {
            t.errorf("Cancel was not called when the context was canceled")
        }
        {
            let (ee, ok) = try_as<&exec::ExitError>(err)
            if not ok {
                t.errorf("Wait error of type %T; want %T", err, ee)
            }
        }
    })
    t.run("nonzero exit after error", function(mutable t: &testing::T) {
        t.parallel()
        let (ctx, cancel) = context::with_cancel(context::background())
        defer cancel()
        let mutable cmd = helper_command_context(t, ctx, "stderrfail")
        let (stderr, mutable err) = cmd.stderr_pipe()
        if err != nil {
            t.fatal(err)
        }
        let err_arbitrary = errors::new("arbitrary error")
        let interrupted = Channel<struct {}>::new()
        cmd.cancel = function() -> Error {
            interrupted.close()
            return err_arbitrary
        }
        {
            let err = cmd.start()
            if err != nil {
                t.fatal(err)
            }
        }
        cancel()
        interrupted.receive()
        io::copy(io::discard, stderr)
        err = cmd.wait()
        t.logf("[%d] %v", cmd.process.pid, err)
        {
            let (mutable ee, ok) = try_as<&exec::ExitError>(err)
            if not ok or ee.process_state.exit_code() != 1 {
                t.errorf("Wait error = %v; want exit status 1", err)
            }
        }
    })
}

// test_concurrent_exec is a regression test for https://go.dev/issue/61080.
// Forking multiple child processes concurrently would sometimes hang on darwin.
// (This test hung on a gomote with -count=100 after only a few iterations.)
export function test_concurrent_exec(mutable t: &testing::T) {
    let (ctx, cancel) = context::with_cancel(context::background())
    let n_hangs = runtime::gomaxprocs(0)
    let n_exits = runtime::gomaxprocs(0)
    let mutable hangs = sync::WaitGroup {}
    let mutable exits = sync::WaitGroup {}
    hangs.add(n_hangs)
    exits.add(n_exits)
    let mutable ready = sync::WaitGroup {}
    ready.add(n_hangs + n_exits)
    {
        let mutable i = 0
        while i < n_hangs {
            concurrently { function() {
                defer hangs.done()
                let mutable cmd = helper_command_context(t, ctx, "pipetest")
                let (stdin, err) = cmd.stdin_pipe()
                if err != nil {
                    ready.done()
                    t.error(err)
                    return
                }
                cmd.cancel = stdin.close
                ready.done()
                ready.wait()
                {
                    let err = cmd.start()
                    if err != nil {
                        if not errors::is_(err, context::canceled) {
                            t.error(err)
                        }
                        return
                    }
                }
                cmd.wait()
            }() }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < n_exits {
            concurrently { function() {
                defer exits.done()
                let mutable cmd = helper_command_context(t, ctx, "exit", "0")
                ready.done()
                ready.wait()
                {
                    let err = cmd.run()
                    if err != nil {
                        t.error(err)
                    }
                }
            }() }
            i += 1
        }
    }
    exits.wait()
    cancel()
    hangs.wait()
}

// test_path_race tests that `Cmd.string` can be called concurrently
// with `Cmd.start`.
export function test_path_race(mutable t: &testing::T) {
    let mutable cmd = helper_command(t, "exit", "0")
    let done = Channel<struct {}>::new()
    concurrently { function() {
        let (out, err) = cmd.combined_output()
        t.logf("%v: %v\n%s", cmd, err, out)
        done.close()
    }() }
    t.logf("running in background: %v", cmd)
    done.receive()
}

function x_binary_name(name: string) -> string {
    if runtime::GOOS == "windows" {
        return name + ".exe"
    }
    return name
}

export function test_abs_path_exec(mutable t: &testing::T) {
    testenv::must_have_exec(t)
    testenv::must_have_go_build(t)
    let exe = filepath::join(testenv::goroot(t), "bin/" + x_binary_name("xfmt"))
    let mutable cmd = exec::command(exe)
    if cmd.path != exe {
        t.errorf("exec.Command(%#q) set Path=%#q", exe, cmd.path)
    }
    let mutable err = cmd.run()
    if err != nil {
        t.errorf("using exec.Command(%#q): %v", exe, err)
    }
    cmd = &exec::Cmd { path: exe }
    err = cmd.run()
    if err != nil {
        t.errorf("using exec.Cmd{Path: %#q}: %v", cmd.path, err)
    }
    cmd = &exec::Cmd { path: "xfmt", dir: "/" }
    err = cmd.run()
    if err == nil {
        t.errorf("using exec.Cmd{Path: %#q}: unexpected success", cmd.path)
    }
    t.run("modified", function(mutable t: &testing::T) {
        if exec::command(filepath::join(testenv::goroot(t), "bin/" + x_binary_name("x"))).run() == nil {
            t.fatal("test case needs updating to verify fix for go.dev/issue/68314")
        }
        let exe1 = filepath::join(testenv::goroot(t), "bin/" + x_binary_name("x"))
        let exe2 = filepath::join(testenv::goroot(t), "bin/" + x_binary_name("xfmt"))
        let mutable cmd = exec::command(exe1)
        cmd.path = exe2
        cmd.args = [cmd.path]
        let err = cmd.run()
        if err != nil {
            t.error("ran wrong binary")
        }
    })
}

// Calling Start twice is an error, regardless of outcome.
export function test_start_twice(mutable t: &testing::T) {
    testenv::must_have_exec(t)
    let mutable cmd = exec::command("/bin/nonesuch")
    {
        let err = cmd.start()
        if err == nil {
            t.fatalf("running invalid command succeeded")
        }
    }
    let err = cmd.start()
    let got = fmt::sprint(err)
    let want = "exec: already started"
    if got != want {
        t.fatalf("Start call returned err %q, want %q", got, want)
    }
}

export function test_no_string_panic(mutable t: &testing::T) {
    {
        let s = fmt::sprintf("%v", &exec::Cmd {})
        if strings::contains(s, "PANIC") {
            t.fatalf("got %q, want no panic", s)
        }
    }
}
