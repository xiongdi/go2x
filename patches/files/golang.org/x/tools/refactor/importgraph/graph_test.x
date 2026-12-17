// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Incomplete std lib sources on Android.

//x:build !android

module importgraph_test

import fmt
import x.build
import os
import sort
import strings
import testing
import "golang.org/x/tools/internal/packagestest"
import "golang.org/x/tools/refactor/importgraph"
import crypto.hmac as _

const THIS = "golang.org/x/tools/refactor/importgraph"

export function test_build(t: &testing::T) {
    let exported = packagestest::export_(t, packagestest::gopath, ([packagestest::Module]) { packagestest::Module { name: "golang.org/x/tools/refactor/importgraph", files: packagestest::must_copy_file_tree(".") } })
    defer exported.cleanup()
    let mutable gopath: string = ""
    for env in exported.config.env {
        let mutable eq = strings::index(env, "=")
        if eq == 0 {
            eq = strings::index(env[1..], "=") + 1
        }
        if eq < 0 {
            t.fatalf("invalid variable in exported.Config.Env: %q", env)
        }
        let k = env[..<eq]
        let v = env[eq + 1..]
        if k == "GOPATH" {
            gopath = v
        }
        if os::getenv(k) == v {
            continue
        }
        defer function(prev: string, prev_ok: boolean) {
            if not prev_ok {
                {
                    let err = os::unsetenv(k)
                    if err != nil {
                        t.fatal(err)
                    }
                }
            } else {
                {
                    let err_1 = os::setenv(k, prev)
                    if err_1 != nil {
                        t.fatal(err_1)
                    }
                }
            }
        }(os::lookup_env(k))
        {
            let err_2 = os::setenv(k, v)
            if err_2 != nil {
                t.fatal(err_2)
            }
        }
        t.logf("%s=%s", k, v)
    }
    if gopath == "" {
        t.fatal("Failed to fish GOPATH out of env: ", exported.config.env)
    }
    let mutable build_context = build::default
    build_context.gopath = gopath
    build_context.dir = exported.config.dir
    let (forward, reverse, errs) = importgraph::build(&build_context)
    for (path, err_3) in errs {
        t.errorf("%s: %s", path, err_3)
    }
    if t.failed() {
        return
    }
    let mutable node_printed = ({string: boolean})::new()
    let print_node = function(direction: string, from: string) {
        let key = fmt::sprintf("%s[%q]", direction, from)
        if node_printed[key] {
            return
        }
        node_printed[key] = true
        let mutable g: importgraph::Graph = nil
        when direction is {
            "forward" => {
                g = forward
            }
            "reverse" => {
                g = reverse
            }
            _ => {
                t.helper()
                t.fatalf("bad direction: %q", direction)
            }
        }
        t.log(key)
        let mutable pkgs: [string] = nil
        for (pkg, _) in g[from] {
            pkgs = pkgs.appending(pkg)
        }
        sort::strings(pkgs)
        for pkg_1 in pkgs {
            t.logf("\t%s", pkg_1)
        }
    }
    if testing::verbose() {
        print_node("forward", THIS)
        print_node("reverse", THIS)
    }
    for p in ([string]) { "x/build", "testing", "crypto/hmac" } {
        if not forward[THIS][p] {
            print_node("forward", THIS)
            t.errorf("forward[%q][%q] not found", THIS, p)
        }
        if not reverse[p][THIS] {
            print_node("reverse", p)
            t.errorf("reverse[%q][%q] not found", p, THIS)
        }
    }
    for p_1 in ([string]) { "errors", "reflect" } {
        if forward[THIS][p_1] {
            print_node("forward", THIS)
            t.errorf("unexpected: forward[%q][%q] found", THIS, p_1)
        }
        if reverse[p_1][THIS] {
            print_node("reverse", p_1)
            t.errorf("unexpected: reverse[%q][%q] found", p_1, THIS)
        }
    }
    if not forward.search(THIS)[THIS] {
        print_node("forward", THIS)
        t.errorf("irreflexive: forward.Search(importgraph)[importgraph] not found")
    }
    if not reverse.search(THIS)[THIS] {
        print_node("reverse", THIS)
        t.errorf("irreflexive: reverse.Search(importgraph)[importgraph] not found")
    }
    for p_2 in ([string]) { "errors", "reflect", "unsafe" } {
        if not forward.search(THIS)[p_2] {
            print_node("forward", THIS)
            t.errorf("intransitive: forward.Search(importgraph)[%s] not found", p_2)
        }
        if not reverse.search(p_2)[THIS] {
            print_node("reverse", p_2)
            t.errorf("intransitive: reverse.Search(%s)[importgraph] not found", p_2)
        }
    }
    if not forward.search("fmt")["io"] or not forward.search("io")["fmt"] or not reverse.search("fmt")["io"] or not reverse.search("io")["fmt"] {
        print_node("forward", "fmt")
        print_node("forward", "io")
        print_node("reverse", "fmt")
        print_node("reverse", "io")
        t.errorf("fmt and io are not mutually reachable despite being in the same SCC")
    }
}
