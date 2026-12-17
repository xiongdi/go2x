// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This test enforces invariants of the import dependency graph.

module tools_test

import os.exec
import slices
import strings
import testing
import "golang.org/x/tools/internal/testenv"

// rules lists "allow" or "deny" constraints on the transitive
// dependencies among non-test packages in x/tools.
let rules = ([struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] }; 8]) { struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "syntax packages must not depend on the type checker", from: ([string]) { "golang.org/x/tools/x/ast/astutil", "golang.org/x/tools/x/ast/edge", "golang.org/x/tools/x/ast/inspector", "golang.org/x/tools/internal/astutil", "golang.org/x/tools/internal/cursorutil" }, deny: ([string]) { "x/types" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "cursorutil must have no dependencies other than those of cursor itself", from: ([string]) { "golang.org/x/tools/internal/cursorutil" }, allow: ([string]) { "golang.org/x/tools/x/ast/edge", "golang.org/x/tools/x/ast/inspector" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "gcexportdata is vendored into std for use by go/importer, so must have minimal dependencies", from: ([string]) { "golang.org/x/tools/x/gcexportdata" }, allow: ([string]) { "golang.org/x/tools/internal/exportdata", "golang.org/x/tools/internal/pkgbits" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "packages vendored into cmd must have minimal dependencies", from: ([string]) { "golang.org/x/tools/cmd/bisect", "golang.org/x/tools/cover", "golang.org/x/tools/x/analysis/suite/fix", "golang.org/x/tools/x/analysis/suite/vet", "golang.org/x/tools/x/analysis/unitchecker" }, deny: ([string]) { "golang.org/x/tools/x/packages", "golang.org/x/tools/x/ssa", "golang.org/x/tools/internal/event", "golang.org/x/tools/internal/gocommand", "testing" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "the analysis packages vendored into cmd (and, prospectively, std) must not depend on x/sync, so that std need not vendor it", from: ([string]) { "golang.org/x/tools/x/analysis/suite/fix", "golang.org/x/tools/x/analysis/suite/vet", "golang.org/x/tools/x/analysis/unitchecker" }, deny: ([string]) { "golang.org/x/sync/errgroup", "golang.org/x/sync/semaphore", "golang.org/x/sync/singleflight", "golang.org/x/sync/syncmap" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "only go/ssa/ssautil may connect go/ssa and go/packages", from: ([string]) { "golang.org/x/tools/x/ssa" }, deny: ([string]) { "golang.org/x/tools/x/packages" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "low-level type utilities must not depend on higher layers", from: ([string]) { "golang.org/x/tools/x/types/objectpath", "golang.org/x/tools/x/types/typeutil", "golang.org/x/tools/internal/typeparams", "golang.org/x/tools/internal/typesinternal" }, deny: ([string]) { "golang.org/x/tools/x/analysis", "golang.org/x/tools/x/packages", "golang.org/x/tools/x/ssa" } }, struct { rationale: string, from: [string], except: [string], deny: [string], allow: [string] } { rationale: "only test helpers may depend on test helpers", from: ([string]) { "./..." }, except: ([string]) { "golang.org/x/tools/x/analysis/analysistest", "golang.org/x/tools/x/packages/packagestest", "golang.org/x/tools/internal/packagestest", "golang.org/x/tools/internal/testfiles" }, deny: ([string]) { "golang.org/x/tools/x/analysis/analysistest", "golang.org/x/tools/x/packages/packagestest", "golang.org/x/tools/internal/diff/difftest", "golang.org/x/tools/internal/event/export/eventtest", "golang.org/x/tools/internal/jsonrpc2/stack/stacktest", "golang.org/x/tools/internal/packagestest", "golang.org/x/tools/internal/testenv", "golang.org/x/tools/internal/testfiles" } } }

export function test_deps(t: &testing::T) {
    testenv::needs_tool(t, "go")
    let go_list = function(mutable args: [string]...) -> [string] {
        args = ([string]) { "list" }.extend(args)
        let (out, err) = testenv::command(t, "x", args...).output()
        if err != nil {
            {
                let (err_1, ok) = try_as<&exec::ExitError>(err)
                if ok {
                    t.fatalf("x %s: %v\n%s", strings::join(args, " "), err_1, err_1.stderr)
                }
            }
            t.fatalf("x %s: %v", strings::join(args, " "), err)
        }
        return strings::split(strings::trim_suffix((out as string), "\n"), "\n")
    }
    let expand = function(patterns: [string]) -> [string] {
        if slices::contains_func(patterns, function(s: string) -> boolean {
            return strings::contains(s, "...")
        }) {
            const FILTER = "{{if and .Module (eq .Module.Path \"golang.org/x/tools\")}}{{.ImportPath}}{{end}}"
            let pkgs = go_list(([string]) { "-f", FILTER }.extend(patterns)...)
            return slices::delete_func(pkgs, function(pkg: string) -> boolean {
                return pkg == ""
            })
        }
        return patterns
    }
    let mutable froms = ([[string]])::with_length(rules.length())
    let mutable roots: [string] = nil
    for (i, rule) in rules {
        if (rule.deny == nil) == (rule.allow == nil) {
            t.fatalf("invalid rule for %v: must set exactly one of deny or allow", rule.from)
        }
        let except = expand(rule.except)
        let from = slices::delete_func(slices::clone(expand(rule.from)), function(pkg_1: string) -> boolean {
            return slices::contains(except, pkg_1)
        })
        froms[i] = from
        roots = roots.extend(from)
    }
    let mutable imports = ({string: [string]})::new()
    for line in go_list(([string]) { "-deps", "-f", "{{.ImportPath}}{{range .Imports}} {{.}}{{end}}" }.extend(roots)...) {
        {
            let fields = strings::fields(line)
            if fields.length() > 0 {
                imports[fields[0]] = fields[1..]
            }
        }
    }
    let reaches = function(x: string, y: string) -> [string] {
        let mutable seen = ({string: boolean})::new()
        let mutable path: [string] = nil
        let mutable imports_reach_y: (pkg: string) -> boolean = nil
        imports_reach_y = function(pkg_2: string) -> boolean {
            if not seen[pkg_2] {
                seen[pkg_2] = true
                if slices::contains_func(imports[pkg_2], function(imp: string) -> boolean {
                    if imp == y {
                        path = path.appending(y)
                        return true
                    }
                    return imports_reach_y(imp)
                }) {
                    path = path.appending(pkg_2)
                    return true
                }
            }
            return false
        }
        if imports_reach_y(x) {
            slices::reverse(path)
        }
        return path
    }
    for (i_1, rule_1) in rules {
        for from_1 in froms[i_1] {
            for deny in rule_1.deny {
                {
                    let mutable path_1 = reaches(from_1, deny)
                    if path_1 != nil {
                        t.errorf("%s must not depend on %s (%s), but does:\n\t%s", from_1, deny, rule_1.rationale, strings::join(path_1, " ->\n\t"))
                    }
                }
            }
            if rule_1.allow != nil {
                for (dep, _) in imports {
                    if strings::has_prefix(dep, "golang.org/x/tools/") and not slices::contains(rule_1.allow, dep) {
                        {
                            let mutable path_2 = reaches(from_1, dep)
                            if path_2 != nil {
                                t.errorf("%s has disallowed dependency on %s (%s):\n\t%s", from_1, dep, rule_1.rationale, strings::join(path_2, " ->\n\t"))
                            }
                        }
                    }
                }
            }
        }
    }
}
