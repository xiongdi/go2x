// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module test

import errors
import fmt
import os
import os.exec
import path.filepath
import runtime
import strings
import testing
import "golang.org/x/vuln/internal/testenv"

let unsupported_goos_goarch = ({string: boolean}) { "darwin/386": true, "darwin/arm": true }

// GoBuild runs "go build" on dir using the additional environment variables in
// envVarVals, which should be an alternating list of variables and values.
// It returns the path to the resulting binary, and a function
// to call when finished with the binary.
export function go_build(t: &testing::T, dir: string, tags: string, strip: boolean, env_var_vals: [string]...) -> (string, () -> unit) {
    let mutable binary_path: string = ""
    _ = binary_path
    testenv::needs_go_build(t)
    if (env_var_vals.length() % 2) != 0 {
        t.fatal("last args should be alternating variables and values")
    }
    let mutable env: [string] = nil
    if env_var_vals.length() > 0 {
        env = os::environ()
        {
            let mutable i = 0
            while i < env_var_vals.length() {
                env = env.appending(fmt::sprintf("%s=%s", env_var_vals[i], env_var_vals[i + 1]))
                i += 2
            }
        }
    }
    {
        let (_, err_mod) = os::stat(filepath::join(dir, "go.mod"))
        if err_mod != nil {
            if env.length() == 0 {
                env = os::environ()
            }
            env = env.appending("GO111MODULE=off")
        }
    }
    let gg = lookup_env("GOOS", env, runtime::GOOS) + "/" + lookup_env("GOARCH", env, runtime::GOARCH)
    if unsupported_goos_goarch[gg] {
        t.skipf("skipping unsupported GOOS/GOARCH pair %s", gg)
    }
    let (tmp_dir, mutable err) = os::mkdir_temp("", "buildtest")
    if err != nil {
        t.fatal(err)
    }
    let (abs, _tmp) = filepath::abs(dir)
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    binary_path = filepath::join(tmp_dir, filepath::base(abs))
    let mutable exe_suffix: string = ""
    if runtime::GOOS == "windows" {
        exe_suffix = ".exe"
    }
    let go_command_path = filepath::join(runtime::goroot(), "bin", "go" + exe_suffix)
    {
        let (_, mutable err_1) = os::stat(go_command_path)
        if err_1 != nil {
            t.fatal(err_1)
        }
    }
    let mutable args = ([string]) { "build", "-o", binary_path + exe_suffix }
    if tags != "" {
        args = args.appending_all(["-tags", tags])
    }
    if strip {
        args = args.appending_all(["-ldflags", "-s -w"])
    }
    let mutable cmd = exec::command(go_command_path, args...)
    cmd.dir = dir
    cmd.env = env
    cmd.stdout = os::stdout
    cmd.stderr = os::stderr
    {
        let mutable err_2 = cmd.run()
        if err_2 != nil {
            {
                let ee = (nil as (&exec::ExitError))
                if errors::as(err_2, &ee) and (ee.stderr.length() > 0) {
                    t.fatalf("%v: %v\n%s", cmd, err_2, ee.stderr)
                }
            }
            t.fatalf("%v: %v", cmd, err_2)
        }
    }
    return (binary_path + exe_suffix, function() {
        os::remove_all(tmp_dir)
    })
}

// lookEnv looks for name in env, a list of "VAR=VALUE" strings. It returns
// the value if name is found, and defaultValue if it is not.
function lookup_env(name: string, env: [string], default_value: string) -> string {
    for vv in env {
        let i = strings::index_byte(vv, '=')
        if i < 0 {
            continue
        }
        if name == vv[..<i] {
            return vv[i + 1..]
        }
    }
    return default_value
}
