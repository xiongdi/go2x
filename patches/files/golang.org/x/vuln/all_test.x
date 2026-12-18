// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build go1.17 && !windows

module main

import bufio
import errors
import io.fs
import os
import os.exec
import regexp
import strings
import testing
import "golang.org/x/mod/modfile"
import "golang.org/x/vuln/internal/testenv"

// excluded contains the set of modules that x/vuln should not depend on.
let excluded = ({string: boolean}) { "golang.org/x/exp": true }

let go_header = regexp::must_compile("^// Copyright 20\\d\\d The Go Authors\\. All rights reserved\\.\n// Use of this source code is governed by a BSD-style\n// license that can be found in the LICENSE file\\.")

export function test_dependencies(t: &testing::T) {
    t.skip("requires Go module files (go.mod/go.sum) and Go toolchain layout")
    let (dat, mutable err) = os::read_file("go.mod")
    if err != nil {
        t.fatal(err)
    }
    let (f, _tmp) = modfile::parse("go.mod", dat, nil)
    err = _tmp
    if err != nil {
        t.fatalf("modfile.Parse: %v", err)
    }
    for r in f.require {
        for (ex, _) in excluded {
            if strings::has_prefix(r.mod.path, ex) {
                t.errorf("go.mod contains %q as a dependency, which should not happen", r.mod.path)
            }
        }
    }
}

export function test_vet(t: &testing::T) {
    t.skip("requires Go module files (go.mod/go.sum) and Go toolchain layout")
    rungo(t, "vet", "-all", "./...")
}

export function test_go_mod_tidy(t: &testing::T) {
    t.skip("requires Go module files (go.mod/go.sum) and Go toolchain layout")
    rungo(t, "mod", "tidy")
}

export function test_headers(t: &testing::T) {
    let sfs = os::dir_fs(".")
    fs::walk_dir(sfs, ".", function(path: string, d: fs::DirEntry, _: Error) -> Error {
        if d.is_dir() {
            if d.name() == "testdata" {
                return fs::skip_dir
            }
            return nil
        }
        if not strings::has_suffix(path, ".go") {
            return nil
        }
        let (f, err) = sfs.open(path)
        if err != nil {
            return err
        }
        defer f.close()
        if not go_header.match_reader(bufio::new_reader(f)) {
            t.errorf("%v: incorrect go header", path)
        }
        return nil
    })
}

function rungo(t: &testing::T, args: [string]...) {
    t.helper()
    testenv::needs_go_build(t)
    let cmd = exec::command("go", args...)
    {
        let (output, err) = cmd.combined_output()
        if err != nil {
            {
                let ee = (nil as (&exec::ExitError))
                if errors::as(err, &ee) and (ee.stderr.length() > 0) {
                    t.fatalf("%v: %v\n%s", cmd, err, ee.stderr)
                }
            }
            t.fatalf("%v: %v\n%s", cmd, err, output)
        }
    }
}
