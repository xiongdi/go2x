// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module pipeline

import bufio
import bytes
import encoding.json
import flag
import fmt
import x.build
import os
import os.exec
import path
import path.filepath
import reflect
import runtime
import strings
import testing
import "golang.org/x/text/language"

let gen_files = flag::bool_val("gen", false, "generate output files instead of comparing")

export function test_full_cycle(t: &testing::T) {
    t.skip("full pipeline cycle requires a Go toolchain and Go module files (go.sum)")
    if runtime::GOOS == "android" {
        t.skip("cannot load outside packages on android")
    }
    {
        let b = os::getenv("GO_BUILDER_NAME")
        if b == "plan9-arm" {
            t.skipf("skipping: test frequently times out on %s", b)
        }
    }
    {
        let (_, mutable err) = exec::look_path("go")
        if err != nil {
            t.skipf("skipping because 'go' command is unavailable: %v", err)
        }
    }
    let (gopath, mutable err_1) = os::mkdir_temp("", "pipeline_test")
    if err_1 != nil {
        t.fatal(err_1)
    }
    defer os::remove_all(gopath)
    let testdata = filepath::join(gopath, "src", "testdata")
    copy_testdata(t, testdata)
    init_testdata_module(t, testdata)
    defer function(prev: string) {
        build::default.gopath = prev
    }(build::default.gopath)
    build::default.gopath = gopath + (filepath::LIST_SEPARATOR as string) + build::default.gopath
    {
        let wd = reflect::value_of(&build::default).elem().field_by_name("working_dir")
        if wd.is_valid() {
            defer function(prev_1: string) {
                wd.set_string(prev_1)
            }(wd.string())
            wd.set_string(testdata)
        }
    }
    let (wd_1, _) = os::getwd()
    defer os::chdir(wd_1)
    let (dirs, _tmp) = os::read_dir(testdata)
    err_1 = _tmp
    if err_1 != nil {
        t.fatal(err_1)
    }
    for f in dirs {
        if not f.is_dir() {
            continue
        }
        t.run(f.name(), function(t_1: &testing::T) {
            let chk = function(t_2: &testing::T, err_2: Error) {
                t_2.helper()
                if err_2 != nil {
                    t_2.fatal(err_2)
                }
            }
            let dir = filepath::join(testdata, f.name())
            let pkg_path = "testdata/" + f.name()
            let config = Config { source_language: language::american_english, packages: ([string]) { pkg_path }, dir: filepath::join(dir, "locales"), gen_file: "catalog_gen.go", gen_package: pkg_path }
            os::chdir(dir)
            let (s, err_3) = extract(&config)
            chk(t_1, err_3)
            chk(t_1, s.import())
            chk(t_1, s.merge())
            chk(t_1, s.export())
            chk(t_1, s.generate())
            os::chdir(wd_1)
            write_json(t_1, filepath::join(dir, "extracted.gotext.json"), s.extracted)
            check_output(t_1, dir, f.name())
        })
    }
}

function copy_testdata(t: &testing::T, dst: string) {
    let mutable err_1 = filepath::walk("testdata", function(p: string, f: os::FileInfo, mutable err: Error) -> Error {
        if (p == "testdata") or strings::has_suffix(p, ".want") {
            return nil
        }
        let rel = strings::trim_prefix(p, "testdata" + (filepath::SEPARATOR as string))
        if f.is_dir() {
            return os::mkdir_all(filepath::join(dst, rel), 0755)
        }
        let (data, _tmp) = os::read_file(p)
        err = _tmp
        if err != nil {
            return err
        }
        return os::write_file(filepath::join(dst, rel), data, 0644)
    })
    if err_1 != nil {
        t.fatal(err_1)
    }
}

function init_testdata_module(t: &testing::T, dst: string) {
    let (x_text_dir, mutable err) = filepath::abs("../..")
    if err != nil {
        t.fatal(err)
    }
    let go_mod = fmt::sprintf("module testdata\n\nreplace golang.org/x/text => %s\n", x_text_dir)
    {
        let mutable err_1 = os::write_file(filepath::join(dst, "go.mod"), (go_mod as [byte]), 0644)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    let (data, _tmp) = os::read_file(filepath::join(x_text_dir, "go.sum"))
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    {
        let mutable err_2 = os::write_file(filepath::join(dst, "go.sum"), data, 0644)
        if err_2 != nil {
            t.fatal(err_2)
        }
    }
    let mutable get_cmd = exec::command("go", "get", "-d", "./...")
    get_cmd.dir = dst
    get_cmd.env = os::environ().appending_all(["PWD=" + dst, "GOPROXY=off", "GOCACHE=off"])
    {
        let (out, mutable err_3) = get_cmd.combined_output()
        if err_3 != nil {
            t.logf("%s", out)
            t.fatal(err_3)
        }
    }
}

function check_output(t: &testing::T, gen: string, testdata_dir: string) {
    let mutable err_3 = filepath::walk(gen, function(got_file: string, f: os::FileInfo, mutable err: Error) -> Error {
        if f.is_dir() {
            return nil
        }
        let rel = strings::trim_prefix(got_file, gen + (filepath::SEPARATOR as string))
        let want_file = filepath::join("testdata", testdata_dir, rel + ".want")
        {
            let (_, mutable err_1) = os::stat(want_file)
            if os::is_not_exist(err_1) {
                return nil
            }
        }
        let (got, _tmp) = os::read_file(got_file)
        err = _tmp
        if err != nil {
            t.errorf("failed to read %q", got_file)
            return nil
        }
        if *gen_files {
            {
                let mutable err_2 = os::write_file(want_file, got, 0644)
                if err_2 != nil {
                    t.fatal(err_2)
                }
            }
        }
        let (want, _tmp_1) = os::read_file(want_file)
        err = _tmp_1
        if err != nil {
            t.errorf("failed to read %q", want_file)
        } else {
            let scan_got = bufio::new_scanner(bytes::new_reader(got))
            let scan_want = bufio::new_scanner(bytes::new_reader(want))
            let mutable line = 0
            let clean = function(mutable s: string) -> string {
                {
                    let i = strings::last_index(s, "//")
                    if i != -1 {
                        s = s[..<i]
                    }
                }
                return path::clean(filepath::to_slash(s))
            }
            while scan_got.scan() and scan_want.scan() {
                let got_1 = clean(scan_got.text())
                let want_1 = clean(scan_want.text())
                if got_1 != want_1 {
                    t.errorf("file %q differs from .want file at line %d:\n\t%s\n\t%s", got_file, line, got_1, want_1)
                    break
                }
                line += 1
            }
            if scan_got.scan() or scan_want.scan() {
                t.errorf("file %q differs from .want file at line %d.", got_file, line)
            }
        }
        return nil
    })
    if err_3 != nil {
        t.fatal(err_3)
    }
}

function write_json(t: &testing::T, path_1: string, x: any) {
    let (data, err) = json::marshal_indent(x, "", "    ")
    if err != nil {
        t.fatal(err)
    }
    {
        let err_1 = os::write_file(path_1, data, 0644)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
}
