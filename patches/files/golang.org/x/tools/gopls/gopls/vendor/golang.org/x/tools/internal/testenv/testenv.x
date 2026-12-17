// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package testenv contains helper functions for skipping tests
// based on which tools are present in the environment.

module testenv

import bufio
import bytes
import context
import fmt
import x.build
import log
import os
import os.exec
import path.filepath
import runtime
import runtime.debug
import slices
import strings
import sync
import testing
import time
import "golang.org/x/mod/modfile"
import "golang.org/x/tools/internal/gocommand"

// packageMainIsDevel reports whether the module containing package main
// is a development version (if module information is available).
function package_main_is_devel() -> boolean {
    let (info, ok) = debug::read_build_info()
    if not ok {
        return true
    }
    return info.main.version == "(devel)"
}

let mutable check_go_build: struct { once: sync::Once, err: Error }

// HasTool reports an error if the required tool is not available in PATH.
//
// For certain tools, it checks that the tool executable is correct.
export function has_tool(tool: string) -> Error {
    if tool == "cgo" {
        let (enabled, mutable err) = cx_enabled(false)
        if err != nil {
            return fmt::errorf("checking cgo: %v", err)
        }
        if not enabled {
            return fmt::errorf("cgo not enabled")
        }
        return nil
    }
    let (_, mutable err_1) = exec::look_path(tool)
    if err_1 != nil {
        return err_1
    }
    when tool is {
        "patch" => {
            let (temp, mutable err_2) = os::create_temp("", "patch-test")
            if err_2 != nil {
                return err_2
            }
            temp.close()
            defer os::remove(temp.name())
            let mutable cmd = exec::command(tool, "-o", temp.name())
            {
                let mutable err_3 = cmd.run()
                if err_3 != nil {
                    return err_3
                }
            }
        }
        "go" => {
            check_go_build.once.do(function() {
                if runtime::goroot() != "" {
                    let (out, mutable err_4) = exec::command(tool, "env", "GOROOT").output()
                    if err_4 != nil {
                        {
                            let (exit, ok) = try_as<&exec::ExitError>(err_4)
                            if ok and (exit.stderr.length() > 0) {
                                err_4 = fmt::errorf("%w\nstderr:\n%s)", err_4, exit.stderr)
                            }
                        }
                        check_go_build.err = err_4
                        return
                    }
                    let goroot_1 = strings::trim_space((out as string))
                    if goroot_1 != runtime::goroot() {
                        check_go_build.err = fmt::errorf("'go env GOROOT' does not match runtime.GOROOT:\n\tgo env: %s\n\tGOROOT: %s", goroot_1, runtime::goroot())
                        return
                    }
                }
                let (dir, mutable err_5) = os::mkdir_temp("", "testenv-*")
                if err_5 != nil {
                    check_go_build.err = err_5
                    return
                }
                defer os::remove_all(dir)
                let main_go = filepath::join(dir, "main.go")
                {
                    let mutable err_6 = os::write_file(main_go, ("package main\nfunc main() {}\n" as [byte]), 0644)
                    if err_6 != nil {
                        check_go_build.err = err_6
                        return
                    }
                }
                let mutable cmd_1 = exec::command("go", "build", "-o", os::DEV_NULL, main_go)
                cmd_1.dir = dir
                {
                    let (out_1, mutable err_7) = cmd_1.combined_output()
                    if err_7 != nil {
                        if out_1.length() > 0 {
                            check_go_build.err = fmt::errorf("%v: %v\n%s", cmd_1, err_7, out_1)
                        } else {
                            check_go_build.err = fmt::errorf("%v: %v", cmd_1, err_7)
                        }
                    }
                }
            })
            if check_go_build.err != nil {
                return check_go_build.err
            }
        }
        "diff" => {
            let (mutable out_2, mutable err_8) = exec::command(tool, "-version").output()
            if err_8 != nil {
                (out_2, _) = exec::command(tool, "--version").output()
                if bytes::contains(out_2, ("Apple diff" as [byte])) {
                    return nil
                }
                return err_8
            }
            if not bytes::contains(out_2, ("GNU diffutils" as [byte])) {
                return fmt::errorf("diff is not the GNU version")
            }
        }
    }
    return nil
}

function cx_enabled(bypass_environment: boolean) -> (boolean, Error) {
    let mutable cmd = exec::command("go", "env", "CGO_ENABLED")
    if bypass_environment {
        cmd.env = os::environ().appending("CGO_ENABLED=")
    }
    let (out, mutable err) = cmd.output()
    if err != nil {
        {
            let (exit, ok) = try_as<&exec::ExitError>(err)
            if ok and (exit.stderr.length() > 0) {
                err = fmt::errorf("%w\nstderr:\n%s", err, exit.stderr)
            }
        }
        return (false, err)
    }
    let enabled = strings::trim_space((out as string))
    return (enabled == "1", nil)
}

function allow_missing_tool(tool: string) -> boolean {
    when runtime::GOOS is {
        "aix" | "darwin" | "dragonfly" | "freebsd" | "illumos" | "linux" | "netbsd" | "openbsd" | "plan9" | "solaris" | "windows" => {
        }
        _ => {
            return true
        }
    }
    when tool is {
        "cgo" => {
            if strings::has_suffix(os::getenv("GO_BUILDER_NAME"), "-nocgo") {
                return true
            }
            {
                let (enabled, err) = cx_enabled(true)
                if (err == nil) and not enabled {
                    return true
                }
            }
            {
                let (enabled, err) = cx_enabled(false)
                if (err == nil) and not enabled {
                    return true
                }
            }
        }
        "go" => {
            if os::getenv("GO_BUILDER_NAME") == "illumos-amd64-joyent" {
                return true
            }
        }
        "diff" => {
            if os::getenv("GO_BUILDER_NAME") != "" {
                return true
            }
        }
        "patch" => {
            if os::getenv("GO_BUILDER_NAME") != "" {
                return true
            }
        }
    }
    return not package_main_is_devel()
}

// NeedsTool skips t if the named tool is not present in the path.
// As a special case, "cgo" means "go" is present and can compile cgo programs.
export function needs_tool(t: testing::TB, tool: string) {
    let err = has_tool(tool)
    if err == nil {
        return
    }
    t.helper()
    if allow_missing_tool(tool) {
        t.skipf("skipping because %s tool not available: %v", tool, err)
    } else {
        t.fatalf("%s tool not available: %v", tool, err)
    }
}

// NeedsGoPackages skips t if the go/packages driver (or 'go' tool) implied by
// the current process environment is not present in the path.
export function needs_go_packages(t: testing::TB) {
    t.helper()
    let mutable tool = os::getenv("GOPACKAGESDRIVER")
    when tool is {
        "off" => {
            tool = "go"
        }
        "" => {
            {
                let (_, err) = exec::look_path("gopackagesdriver")
                if err == nil {
                    tool = "gopackagesdriver"
                } else {
                    tool = "go"
                }
            }
        }
    }
    needs_tool(t, tool)
}

// NeedsGoPackagesEnv skips t if the go/packages driver (or 'go' tool) implied
// by env is not present in the path.
export function needs_go_packages_env(t: testing::TB, env: [string]) {
    t.helper()
    for v in env {
        {
            let (after, ok) = strings::cut_prefix(v, "GOPACKAGESDRIVER=")
            if ok {
                let tool = after
                if tool == "off" {
                    needs_tool(t, "go")
                } else {
                    needs_tool(t, tool)
                }
                return
            }
        }
    }
    needs_go_packages(t)
}

// NeedsGoBuild skips t if the current system can't build programs with “go build”
// and then run them with os.StartProcess or exec.Command.
// Android doesn't have the userspace go build needs to run,
// and js/wasm doesn't support running subprocesses.
export function needs_go_build(t: testing::TB) {
    t.helper()
    needs_tool(t, "go")
}

// NeedsDefaultImporter skips t if the test uses the default importer,
// returned by [go/importer.Default].
export function needs_default_importer(t: testing::TB) {
    t.helper()
    needs_tool(t, "go")
}

// ExitIfSmallMachine emits a helpful diagnostic and calls os.Exit(0) if the
// current machine is a builder known to have scarce resources.
//
// It should be called from within a TestMain function.
export function exit_if_small_machine() {
    {
        let b = os::getenv("GO_BUILDER_NAME")
        when b is {
            "linux-arm-scaleway" => {
                fmt::fprintln(os::stderr, "skipping test: linux-arm-scaleway builder lacks sufficient memory (https://golang.org/issue/32834)")
            }
            "plan9-arm" => {
                fmt::fprintln(os::stderr, "skipping test: plan9-arm builder lacks sufficient memory (https://golang.org/issue/38772)")
            }
            "netbsd-arm-bsiegert" | "netbsd-arm64-bsiegert" => {
                fmt::fprintf(os::stderr, "skipping test: %s builder is very slow\n", b)
            }
            "dragonfly-amd64" => {
                fmt::fprintln(os::stderr, "skipping test: dragonfly-amd64 has slow disk (https://golang.org/issue/45216)")
            }
            "linux-riscv64-unmatched" => {
                fmt::fprintf(os::stderr, "skipping test: %s builder is too slow (https://golang.org/issue/49321)\n", b)
            }
            _ => {
                when runtime::GOOS is {
                    "android" | "ios" => {
                        fmt::fprintf(os::stderr, "skipping test: assuming that %s is resource-constrained\n", runtime::GOOS)
                    }
                    _ => {
                        return
                    }
                }
            }
        }
    }
    os::exit(0)
}

// Go1Point returns the x in Go 1.x.
export function go1_point() -> integer {
    for (_, tag) in slices::backward(build::default.release_tags) {
        let version: integer = 0
        {
            let (_, err) = fmt::sscanf(tag, "go1.%d", &version)
            if err != nil {
                continue
            }
        }
        return version
    }
    panic("bad release tags")
}

// NeedsGoCommand1Point skips t if the ambient go command version in the PATH
// of the current process is older than 1.x.
//
// NeedsGoCommand1Point memoizes the result of running the go command, so
// should be called after all mutations of PATH.
export function needs_go_command1_point(t: testing::TB, x: integer) {
    needs_tool(t, "go")
    let (go1point, err) = go_command1_point()
    if err != nil {
        panic(fmt::sprintf("unable to determine go version: %v", err))
    }
    if go1point < x {
        t.helper()
        t.skipf("go command is version 1.%d, older than required 1.%d", go1point, x)
    }
}

let mutable go_command1_point_once: sync::Once
let mutable go_command1_point_1: integer
let mutable go_command1_point_err: Error

function go_command1_point() -> (integer, Error) {
    go_command1_point_once.do(function() {
        (go_command1_point_1, go_command1_point_err) = gocommand::go_version(context::background(), gocommand::Invocation {}, &gocommand::Runner {})
    })
    return (go_command1_point_1, go_command1_point_err)
}

// NeedsGo1Point skips t if the Go version used to run the test is older than
// 1.x.
export function needs_go1_point(t: testing::TB, x: integer) {
    if go1_point() < x {
        t.helper()
        t.skipf("running Go version %q is version 1.%d, older than required 1.%d", runtime::version(), go1_point(), x)
    }
}

// SkipAfterGoCommand1Point skips t if the ambient go command version in the PATH of
// the current process is newer than 1.x.
//
// SkipAfterGoCommand1Point memoizes the result of running the go command, so
// should be called after any mutation of PATH.
export function skip_after_go_command1_point(t: testing::TB, x: integer) {
    needs_tool(t, "go")
    let (go1point, err) = go_command1_point()
    if err != nil {
        panic(fmt::sprintf("unable to determine go version: %v", err))
    }
    if go1point > x {
        t.helper()
        t.skipf("go command is version 1.%d, newer than maximum 1.%d", go1point, x)
    }
}

// SkipAfterGo1Point skips t if the Go version used to run the test is newer than
// 1.x.
export function skip_after_go1_point(t: testing::TB, x: integer) {
    if go1_point() > x {
        t.helper()
        t.skipf("running Go version %q is version 1.%d, newer than maximum 1.%d", runtime::version(), go1_point(), x)
    }
}

// NeedsLocalhostNet skips t if networking does not work for ports opened
// with "localhost".
export function needs_localhost_net(t: testing::TB) {
    when runtime::GOOS is {
        "js" | "wasip1" => {
            t.skipf("Listening on \"localhost\" fails on %s; see https://go.dev/issue/59718", runtime::GOOS)
        }
    }
}

// Deadline returns the deadline of t, if known,
// using the Deadline method added in Go 1.15.
export function deadline(t: testing::TB) -> (time::Time, boolean) {
    let (td, ok) = try_as<interface { function deadline() -> (time::Time, boolean) }>(t)
    if not ok {
        return (time::Time {}, false)
    }
    return td.deadline()
}

let mutable goroot_once: sync::Once
let mutable goroot_path: string
let mutable goroot_err: Error

function find_goroot() -> (string, Error) {
    goroot_once.do(function() {
        goroot_path = runtime::goroot()
        if goroot_path != "" {
            return
        }
        let cmd = exec::command("go", "env", "GOROOT")
        let (out, err) = cmd.output()
        if err != nil {
            goroot_err = fmt::errorf("%v: %v", cmd, err)
        }
        goroot_path = strings::trim_space((out as string))
    })
    return (goroot_path, goroot_err)
}

// GOROOT reports the path to the directory containing the root of the Go
// project source tree. This is normally equivalent to runtime.GOROOT, but
// works even if the test binary was built with -trimpath.
//
// If GOROOT cannot be found, GOROOT skips t if t is non-nil,
// or panics otherwise.
export function goroot(t: testing::TB) -> string {
    let (path, err) = find_goroot()
    if err != nil {
        if t == nil {
            panic(err)
        }
        t.helper()
        t.skip(err)
    }
    return path
}

// NeedsLocalXTools skips t if the golang.org/x/tools module is replaced and
// its replacement directory does not exist (or does not contain the module).
export function needs_local_x_tools(t: testing::TB) {
    t.helper()
    needs_tool(t, "go")
    let cmd = command(t, "go", "list", "-f", "{{with .Replace}}{{.Dir}}{{end}}", "-m", "golang.org/x/tools")
    let (out, mutable err) = cmd.output()
    if err != nil {
        {
            let (ee, ok) = try_as<&exec::ExitError>(err)
            if ok and (ee.stderr.length() > 0) {
                t.skipf("skipping test: %v: %v\n%s", cmd, err, ee.stderr)
            }
        }
        t.skipf("skipping test: %v: %v", cmd, err)
    }
    let dir = (bytes::trim_space(out) as string)
    if dir == "" {
        return
    }
    let mod_file_path = filepath::join(dir, "go.mod")
    let (b, _tmp) = os::read_file(mod_file_path)
    err = _tmp
    if err != nil {
        t.skipf("skipping test: x/tools replacement not found: %v", err)
    }
    let module_path = modfile::module_path(b)
    {
        let want = "golang.org/x/tools"
        if module_path != want {
            t.skipf("skipping test: %s module path is %q, not %q", mod_file_path, module_path, want)
        }
    }
}

// NeedsGoExperiment skips t if the current process environment does not
// have a GOEXPERIMENT flag set.
export function needs_go_experiment(t: testing::TB, flag: string) {
    t.helper()
    let goexp = os::getenv("GOEXPERIMENT")
    let mutable set = false
    for f in strings::split_seq(goexp, ",") {
        if f == "" {
            continue
        }
        if f == "none" {
            set = false
            break
        }
        let mutable val = true
        if strings::has_prefix(f, "no") {
            (f, val) = (f[2..], false)
        }
        if f == flag {
            set = val
        }
    }
    if not set {
        t.skipf("skipping test: flag %q is not set in GOEXPERIMENT=%q", flag, goexp)
    }
}

// NeedsGOROOTDir skips the test if GOROOT/dir does not exist, and GOROOT is a
// released version of Go (=has a VERSION file). Some GOROOT directories are
// removed by cmd/distpack.
//
// See also golang/go#70081.
export function needs_goroot_dir(t: &testing::T, dir: string) {
    let goroot_test = filepath::join(goroot(t), dir)
    {
        let (_, err) = os::stat(goroot_test)
        if os::is_not_exist(err) {
            {
                let (_, err_1) = os::stat(filepath::join(goroot(t), "VERSION"))
                if err_1 == nil {
                    t.skipf("skipping: GOROOT/%s not present", dir)
                }
            }
        }
    }
}

// RedirectStderr causes os.Stderr (and the global logger) to be
// temporarily replaced so that writes to it are sent to t.Log.
// It is restored at test cleanup.
export function redirect_stderr(t: testing::TB) {
    t.setenv("RedirectStderr", "")
    let (r, w, err) = os::pipe()
    if err != nil {
        t.fatalf("pipe: %v", err)
    }
    let done = Channel<struct {}>::new()
    concurrently { function() {
        {
            let sc = bufio::new_scanner(r)
            while sc.scan() {
                t.log(sc.text())
            }
        }
        r.close()
        close(done)
    }() }
    let (saved_writer, saved_prefix, saved_flags) = (log::writer(), log::prefix(), log::flags())
    log::set_prefix("log: ")
    log::set_output(w)
    log::set_flags(0)
    let old_stderr = os::stderr
    os::stderr = w
    t.cleanup(function() {
        w.close()
        os::stderr = old_stderr
        log::set_output(saved_writer)
        log::set_prefix(saved_prefix)
        log::set_flags(saved_flags)
        done.receive()
    })
}
