// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import context
import embed as _
import flag
import io
import net.http
import net.http.httptest
import os
import path.filepath
import runtime
import strings
import testing
import "golang.org/x/telemetry/godev/internal/config"
import "golang.org/x/telemetry/internal/config" as tconfig
import "golang.org/x/telemetry/internal/telemetry"
import "golang.org/x/telemetry/internal/testenv"

export function test_main(m: &testing::M) {
    if not can_run_go_dev_module_tests() {
        return
    }
    os::exit(m.run())
}

// First class ports, https://go.dev/wiki/PortingPolicy, excluding 386 and arm.
let on_supported_platform = ({string: boolean}) { "darwin/amd64": true, "darwin/arm64": true, "linux/amd64": true, "linux/arm64": true, "windows/amd64": true }

// canRunGoDevModuleTests returns whether the current test environment
// is suitable for golang.org/x/telemetry/godev module tests.
function can_run_go_dev_module_tests() -> boolean {
    {
        let goosarch = runtime::GOOS + "/" + runtime::GOARCH
        if not on_supported_platform[goosarch] {
            return false
        }
    }
    {
        let err = testenv::has_go()
        if err != nil {
            return false
        }
    }
    let (wd, err_1) = os::getwd()
    if err_1 != nil {
        return false
    }
    let x_telemetry_dir = filepath::join(wd, "..", "..", "..")
    {
        let (_, err_2) = os::stat(filepath::join(x_telemetry_dir, "go.mod"))
        let (_, err_2x) = os::stat(filepath::join(x_telemetry_dir, "x.mod"))
        if (err_2 != nil) and (err_2x != nil) {
            return false
        }
    }
    {
        let (_, err_3) = os::stat(filepath::join(x_telemetry_dir, "config", "config.json"))
        if err_3 != nil {
            return false
        }
    }
    return true
}

// If telemetry_url is configured, TestPaths may be used as a basic push test.
let telemetry_url = flag::string_val("telemetry_url", "", "url of the telemetry instance to test")

export function test_paths(t: &testing::T) {
    let mutable root_url = *telemetry_url
    if root_url == "" {
        let ctx = context::background()
        let mutable cfg = config::new_config()
        cfg.local_storage = t.temp_dir()
        cfg.project_id = ""
        cfg.upload_config = filepath::join("..", "..", "..", "config", "config.json")
        let handler = new_handler(ctx, cfg)
        let ts = httptest::new_server(handler)
        defer ts.close()
        root_url = ts.url
    }
    let tests = ([struct { method: string, path: string, body: string, code: integer, fragments: [string] }]) { struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/", body: "", code: 200, fragments: ([string]) { "Go Telemetry" } }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/privacy", body: "", code: 200, fragments: ([string]) { "Privacy Policy" } }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/config", body: "", code: 200, fragments: ([string]) { "Chart Config" } }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/charts/2023-01-01", body: "", code: 404, fragments: nil }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/charts/2023-01-01_2023-01-07", body: "", code: 404, fragments: nil }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/charts/invalid", body: "", code: 400, fragments: nil }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "GET", path: "/charts/..%2Fconfig", body: "", code: 400, fragments: nil }, struct { method: string, path: string, body: string, code: integer, fragments: [string] } { method: "POST", path: "/upload/2023-01-01/123.json", body: "{\"Week\":\"2023-01-01\",\"LastWeek\":\"2022-12-25\",\"X\":0.123,\"Programs\":null,\"Config\":\"v0.0.0-20230822160736-17171dbf1d76\"}", code: 200, fragments: nil } }
    for test in tests {
        t.run(test.method + " " + test.path, function(t_1: &testing::T) {
            let url = strings::trim_right(root_url, "/") + test.path
            let r = strings::new_reader(test.body)
            let (req, mutable err) = http::new_request(test.method, url, r)
            if err != nil {
                t_1.fatalf("NewRequest failed: %v", err)
            }
            let (resp, _tmp) = http::default_client.do(req)
            err = _tmp
            if err != nil {
                t_1.fatalf("request failed: %v", err)
            }
            defer resp.body.close()
            if resp.status_code != test.code {
                t_1.errorf("status code = %d, want %d", resp.status_code, test.code)
            }
            let (content, _tmp_1) = io::read_all(resp.body)
            err = _tmp_1
            if err != nil {
                t_1.fatalf("reading body: %v", err)
            }
            for fragment in test.fragments {
                if not bytes::contains(content, (fragment as [byte])) {
                    t_1.errorf("missing fragment %q", fragment)
                }
            }
        })
    }
}

export function test_validate(t: &testing::T) {
    let (cfg, err) = tconfig::read_config("testdata/config.json")
    if err != nil {
        t.fatal(err)
    }
    let tests = ([struct { name: string, report: &telemetry::Report, want_err: boolean }]) { struct { name: string, report: &telemetry::Report, want_err: boolean } { name: "empty report", report: &telemetry::Report {}, want_err: true }, struct { name: string, report: &telemetry::Report, want_err: boolean } { name: "valid report with no counters", report: &telemetry::Report { week: "2023-06-15", last_week: "", x: 0.1, programs: ([&telemetry::ProgramReport])::with_length(0), config: "v0.0.1-test" }, want_err: false }, struct { name: string, report: &telemetry::Report, want_err: boolean } { name: "valid report with counters", report: &telemetry::Report { week: "2023-06-15", last_week: "", x: 0.1, programs: ([&telemetry::ProgramReport]) { &telemetry::ProgramReport { program: "golang.org/x/tools/gopls", version: "v0.10.1", go_version: "go1.20.1", goos: "linux", goarch: "arm64", counters: ({string: int64}) { "editor:vim": 100 } } }, config: "v0.0.1-test" } }, struct { name: string, report: &telemetry::Report, want_err: boolean } { name: "valid report with a stack counter", report: &telemetry::Report { week: "2023-06-15", last_week: "", x: 1.0, programs: ([&telemetry::ProgramReport]) { &telemetry::ProgramReport { program: "golang.org/x/tools/gopls", version: "v0.10.1", go_version: "go1.20.1", goos: "linux", goarch: "arm64", stacks: ({string: int64}) { "gopls/bug\ngolang.org/x/tools/gopls/internal/bug.report:35\ngolang.org/x/tools/gopls/internal/bug.Errorf:2\ngolang.org/x/tools/gopls/internal/lsp.(*Server).SignatureHelp:1\nruntime.goexit:0": 1 } } }, config: "v0.0.1-test" } } }
    for tt in tests {
        t.run(tt.name, function(t_1: &testing::T) {
            {
                let err_1 = validate(tt.report, cfg)
                if (err_1 != nil) != tt.want_err {
                    t_1.errorf("validate() error = %v, wantErr %v", err_1, tt.want_err)
                }
            }
        })
    }
}
