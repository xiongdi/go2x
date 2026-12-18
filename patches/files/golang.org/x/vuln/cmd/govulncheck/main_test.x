// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import context
import errors
import flag
import fmt
import os
import path.filepath
import runtime
import sync
import testing
import unsafe
import "github.com/google/go-cmdtest"
import "github.com/google/go-cmp/cmp"
import "golang.org/x/vuln/internal/govulncheck"
import "golang.org/x/vuln/internal/test"
import "golang.org/x/vuln/internal/web"
import "golang.org/x/vuln/scan"

let update = flag::bool_val("update", false, "update test files with results")

export function test_command(t: &testing::T) {
    t.skip("uses the internet to build testdata module fixtures")
    if testing::short() {
        t.skip("skipping test that uses internet in short mode")
    }
    let (test_dir, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    let (fs, _tmp) = os::read_dir(filepath::join(test_dir, "testdata"))
    err = _tmp
    if err != nil {
        t.fatalf("failed to read test cases: %v", err)
    }
    for tc in fs {
        if not tc.is_dir() {
            continue
        }
        t.run(tc.name(), function(t_1: &testing::T) {
            run_test_case(t_1, tc.name(), test_dir)
        })
    }
}

function run_test_case(t: &testing::T, tc_name: string, test_dir: string) {
    let mutable test_case_dir = filepath::join(test_dir, "testdata", tc_name)
    let (cfg, mutable err) = load_config(filepath::join(test_case_dir, "config.json"))
    if err != nil {
        t.fatalf("failed to load config: %v", err)
    }
    if cfg.skip() {
        return
    }
    if cfg.copy {
        test_case_dir = copy_test_case(test_case_dir, t)
    }
    let vulndb_dir = filepath::join(test_case_dir, "vulndb-v1")
    let modules_dir = filepath::join(test_case_dir, "modules")
    let testfiles_dir = filepath::join(test_case_dir, "testfiles")
    let (govulndb_uri, _tmp) = web::url_from_file_path(vulndb_dir)
    err = _tmp
    if err != nil {
        t.fatalf("failed to create vulndb url: %v", err)
    }
    let (module_dirs, _tmp_1) = filepath::glob(filepath::join(modules_dir, "*"))
    err = _tmp_1
    if err != nil {
        t.fatal(err)
    }
    for md in module_dirs {
        if cfg.skip_build {
            continue
        }
        let (binary, cleanup) = test::go_build(t, md, "", cfg.strip)
        t.cleanup(cleanup)
        let var_name = tc_name + "_" + filepath::base(md) + "_binary"
        os::setenv(var_name, binary)
    }
    os::setenv("moddir", modules_dir)
    os::setenv("testdir", testfiles_dir)
    run_test_suite(t, testfiles_dir, govulndb_uri.string(), cfg, *update)
}

// Limit the number of concurrent scans. Scanning is implemented using
// x/tools/go/ssa, which is known to be memory-hungry
// (see https://go.dev/issue/14113), and by default the testing package
// allows up to GOMAXPROCS parallel tests at a time.
//
// For now we arbitrarily limit to ⌈GOMAXPROCS/4⌉, on the theory that many Go
// developer and CI machines have at least 8 logical cores and we want most
// runs of the test to exercise at least a little concurrency. If that turns
// out to still be too high, we may consider reducing it further.
//
// Since all of the scans run in the same process, we need an especially low
// limit on 32-bit platforms: we may run out of virtual address space well
// before we run out of system RAM.
let mutable parallel_limiter: Channel<struct {}>
let mutable parallel_limiter_init: sync::Once

// testSuite creates a cmdtest suite from testfilesDir. It also defines
// a govulncheck command on the suite that runs govulncheck against
// vulnerability database available at vulndbDir.
function run_test_suite(t: &testing::T, testfiles_dir: string, vulndb_dir: string, cfg: &Config, update_1: boolean) {
    parallel_limiter_init.do(function() {
        let mutable limit = (runtime::gomaxprocs(0) + 3) / 4
        if (limit > 2) and (unsafe::sizeof((0 as uintptr)) < 8) {
            limit = 2
        }
        parallel_limiter = Channel<struct {}>::new(limit)
    })
    let (mutable ts, mutable err) = cmdtest::read(filepath::join(testfiles_dir, "*"))
    if err != nil {
        t.fatal(err)
    }
    ts.disable_logging = true
    let govulncheck_cmd = function(args: [string], input_file: string) -> ([byte], Error) {
        parallel_limiter.send(struct {} {})
        defer function() {
            parallel_limiter.receive()
        }()
        let newargs = ([string]) { "-db", vulndb_dir }.extend(args)
        let buf = &bytes::Buffer {}
        let mutable cmd = scan::command(context::background(), newargs...)
        cmd.stdout = buf
        cmd.stderr = buf
        if input_file != "" {
            let (input, mutable err_1) = os::open(filepath::join(testfiles_dir, input_file))
            if err_1 != nil {
                return (nil, err_1)
            }
            defer input.close()
            cmd.stdin = input
        }
        cmd.env = os::environ().appending("GOVERSION=go1.18")
        {
            let mutable err_2 = cmd.start()
            if err_2 != nil {
                return (nil, err_2)
            }
        }
        let mutable err_3 = cmd.wait()
        if err_3 != nil {
            let e: interface { function exit_code() -> integer } = nil
            if errors::as(err_3, &e) {
                let code = e.exit_code()
                let mutable print_error_to_stderr = true
                {
                    let (_, ok) = try_as<interface { function exit_code() -> integer }>(err_3)
                    if ok {
                        print_error_to_stderr = false
                    }
                }
                if print_error_to_stderr {
                    fmt::fprintln(buf, err_3)
                }
                err_3 = &cmdtest::ExitCodeErr { msg: err_3.error(), code: code }
                if code == 0 {
                    err_3 = nil
                }
            } else {
                fmt::fprintln(buf, err_3)
                err_3 = &cmdtest::ExitCodeErr { msg: err_3.error(), code: 1 }
            }
        }
        let mutable sorted = buf
        if (err_3 == nil) and is_json_mode(args) {
            let mutable gather = test::new_mock_handler()
            {
                let mutable err_4 = govulncheck::handle_json(buf, gather)
                if err_4 != nil {
                    return (nil, err_4)
                }
            }
            if not cfg.enable_sbom {
                gather.sbom_messages = nil
            }
            sorted = &bytes::Buffer {}
            let h = govulncheck::new_json_handler(sorted)
            {
                let mutable err_5 = gather.write(h)
                if err_5 != nil {
                    return (nil, err_5)
                }
            }
        }
        let mutable out = sorted.bytes()
        for fix in cfg.fixups {
            out = fix.apply(out)
        }
        return (out, err_3)
    }
    ts.commands["govulncheck"] = govulncheck_cmd
    ts.commands["govulncheck-cmp"] = function(args_1: [string], input_file_1: string) -> ([byte], Error) {
        let l = args_1.length()
        if l == 0 {
            return (nil, nil)
        }
        let cmp_arg = args_1[l - 1]
        let g_args = args_1[..<l - 1]
        let (out_1, mutable err_6) = govulncheck_cmd(g_args, input_file_1)
        if err_6 != nil {
            return (nil, &cmdtest::ExitCodeErr { msg: err_6.error(), code: 1 })
        }
        let got = (out_1 as string)
        let (file, _tmp) = os::read_file(cmp_arg)
        err_6 = _tmp
        if err_6 != nil {
            return (nil, &cmdtest::ExitCodeErr { msg: err_6.error(), code: 1 })
        }
        let want = (file as string)
        {
            let diff = cmp::diff(want, got)
            if diff != "" {
                return (nil, &cmdtest::ExitCodeErr { msg: "govulncheck output not matching the file contents:\n" + diff, code: 1 })
            }
        }
        return (nil, nil)
    }
    if update_1 {
        ts.run(t, true)
        return
    }
    ts.run_parallel(t, false)
}

function is_json_mode(args: [string]) -> boolean {
    for arg in args {
        if arg == "json" {
            return true
        }
    }
    return false
}
