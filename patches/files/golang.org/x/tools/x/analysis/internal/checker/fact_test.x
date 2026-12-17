// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module checker_test

import errors
import x.types
import testing
import "golang.org/x/tools/x/analysis"
import "golang.org/x/tools/x/analysis/checker"
import "golang.org/x/tools/x/packages"
import "golang.org/x/tools/internal/testenv"

// TestFactEncoding tests the fact encoding sanity check: a call to
// Pass.Export{Object,Package}Fact with a fact that cannot be
// serialized deterministically promptly results in a panic, unless
// the fact type opts out by returning errors.ErrUnsupported from its
// GobEncode or MarshalBinary method.
export function test_fact_encoding(t: &testing::T) {
    testenv::needs_go_packages(t)
    testenv::redirect_stderr(t)
    let cfg = &packages::Config { mode: packages::LOAD_ALL_SYNTAX }
    let (initial, err) = packages::load(cfg, "errors")
    if err != nil {
        t.fatal(err)
    }
    let opts = &checker::Options { sanity_check: true }
    for test in ([struct { name: string, fact: (&types::Func) -> analysis::Fact, pkg_fact: boolean, want: string }]) { struct { name: string, fact: (&types::Func) -> analysis::Fact, pkg_fact: boolean, want: string } { name: "unserializable object fact", fact: function(fn: &types::Func) -> analysis::Fact {
        return &BadFact { fn: fn }
    }, pkg_fact: false, want: "^\\*checker_test\\.BadFact fact on func errors\\.New\\(text string\\) error cannot be serialized \\(gob: type types\\.Func has no exported fields\\)\\. " + "This sanity check can be bypassed by adding a \\(\\*checker_test\\.BadFact\\)\\.GobEncode method that returns errors\\.ErrUnsupported" }, struct { name: string, fact: (&types::Func) -> analysis::Fact, pkg_fact: boolean, want: string } { name: "unserializable package fact", fact: function(fn_1: &types::Func) -> analysis::Fact {
        return &BadFact { fn: fn_1 }
    }, pkg_fact: true, want: "^\\*checker_test\\.BadFact fact on package errors \\(\"errors\"\\) cannot be serialized" }, struct { name: string, fact: (&types::Func) -> analysis::Fact, pkg_fact: boolean, want: string } { name: "failing MarshalBinary", fact: function(fn_2: &types::Func) -> analysis::Fact {
        return &BadMarshalFact { fn: fn_2 }
    }, pkg_fact: false, want: "cannot be serialized \\(oops\\)\\. .*\\(\\*checker_test\\.BadMarshalFact\\)\\.MarshalBinary method" }, struct { name: string, fact: (&types::Func) -> analysis::Fact, pkg_fact: boolean, want: string } { name: "nondeterministic", fact: function(fn_3: &types::Func) -> analysis::Fact {
        return &NondetFact { fn: fn_3 }
    }, pkg_fact: false, want: "^\\*checker_test\\.NondetFact fact on func errors\\.New\\(text string\\) error has non-deterministic encoding\\. " + "This sanity check can be bypassed by adding a \\(\\*checker_test\\.NondetFact\\)\\.GobEncode method that returns errors\\.ErrUnsupported" } } {
        t.run(test.name, function(t_1: &testing::T) {
            let mutable reached = false
            let a = &analysis::Analyzer { name: "a", doc: "doc", fact_types: ([analysis::Fact]) { test.fact(nil) }, run: function(pass: &analysis::Pass) -> (any, Error) {
                if pass.pkg.path() != "errors" {
                    return (nil, nil)
                }
                reached = true
                let fn_4 = assert_as<&types::Func>(pass.pkg.scope().lookup("New"))
                panics(t_1, test.want, function() {
                    if test.pkg_fact {
                        pass.export_package_fact(test.fact(fn_4))
                    } else {
                        pass.export_object_fact(fn_4, test.fact(fn_4))
                    }
                })
                return (nil, nil)
            } }
            {
                let (_, err_1) = checker::analyze(([&analysis::Analyzer]) { a }, initial, opts)
                if err_1 != nil {
                    t_1.fatalf("Analyze failed: %v", err_1)
                }
            }
            if not reached {
                t_1.error("analyzer was never invoked")
            }
        })
    }
    for test_1 in ([struct { name: string, fact: (&types::Package) -> analysis::Fact, pkg: (analysis::Fact) -> &types::Package }]) { struct { name: string, fact: (&types::Package) -> analysis::Fact, pkg: (analysis::Fact) -> &types::Package } { name: "opt out via GobEncode", fact: function(pkg: &types::Package) -> analysis::Fact {
        return &OptOutGobFact { pkg: pkg }
    }, pkg: function(fact: analysis::Fact) -> &types::Package {
        return assert_as<&OptOutGobFact>(fact).pkg
    } }, struct { name: string, fact: (&types::Package) -> analysis::Fact, pkg: (analysis::Fact) -> &types::Package } { name: "opt out via MarshalBinary", fact: function(pkg_1: &types::Package) -> analysis::Fact {
        return &OptOutMarshalFact { pkg: pkg_1 }
    }, pkg: function(fact_1: analysis::Fact) -> &types::Package {
        return assert_as<&OptOutMarshalFact>(fact_1).pkg
    } } } {
        t.run(test_1.name, function(t_2: &testing::T) {
            let mutable reached_1 = false
            let a_1 = &analysis::Analyzer { name: "a", doc: "doc", fact_types: ([analysis::Fact]) { test_1.fact(nil) }, run: function(pass_1: &analysis::Pass) -> (any, Error) {
                if pass_1.pkg.path() == "errors" {
                    reached_1 = true
                }
                for imp in pass_1.pkg.imports() {
                    let fact_2 = test_1.fact(nil)
                    if not pass_1.import_package_fact(imp, fact_2) {
                        t_2.errorf("%s: no fact for import %s", pass_1.pkg.path(), imp.path())
                    } else {
                        {
                            let got = test_1.pkg(fact_2)
                            if got != imp {
                                t_2.errorf("%s: fact for import %s refers to %v", pass_1.pkg.path(), imp.path(), got)
                            }
                        }
                    }
                }
                pass_1.export_package_fact(test_1.fact(pass_1.pkg))
                return (nil, nil)
            } }
            let (graph, err_2) = checker::analyze(([&analysis::Analyzer]) { a_1 }, initial, opts)
            if err_2 != nil {
                t_2.fatalf("Analyze failed: %v", err_2)
            }
            for act in graph.all() {
                if act.err != nil {
                    t_2.errorf("%s: %v", act, act.err)
                }
            }
            if not reached_1 {
                t_2.error("analyzer was never invoked")
            }
        })
    }
}

// badFact cannot be gob-encoded: types.Func has no exported fields.
struct BadFact {
    export fn: &types::Func `json:"Fn" xml:"Fn,xdefault"`,
}

export function (self_recv: &BadFact).a_fact() {
}

// badMarshalFact has a MarshalBinary method that fails.
struct BadMarshalFact {
    export fn: &types::Func `json:"Fn" xml:"Fn,xdefault"`,
}

export function (self_recv: &BadMarshalFact).a_fact() {
}

export function (self_recv: &BadMarshalFact).marshal_binary() -> ([byte], Error) {
    return (nil, errors::new("oops"))
}

// nondetFact has a nondeterministic encoding.
struct NondetFact {
    export fn: &types::Func `json:"Fn" xml:"Fn,xdefault"`,
}

let mutable nondet_counter: byte

export function (self_recv: &NondetFact).a_fact() {
}

export function (self_recv: &NondetFact).gob_encode() -> ([byte], Error) {
    nondet_counter += 1
    return (([byte]) { nondet_counter }, nil)
}

export function (self_recv: &NondetFact).gob_decode(data: [byte]) -> Error {
    return nil
}

// optOutGobFact declares itself unserializable using GobEncode.
struct OptOutGobFact {
    export pkg: &types::Package `json:"Pkg" xml:"Pkg,xdefault"`,
}

export function (self_recv: &OptOutGobFact).a_fact() {
}

export function (self_recv: &OptOutGobFact).gob_encode() -> ([byte], Error) {
    return (nil, errors::err_unsupported)
}

// optOutMarshalFact declares itself unserializable using MarshalBinary.
struct OptOutMarshalFact {
    export pkg: &types::Package `json:"Pkg" xml:"Pkg,xdefault"`,
}

export function (self_recv: &OptOutMarshalFact).a_fact() {
}

export function (self_recv: &OptOutMarshalFact).marshal_binary() -> ([byte], Error) {
    return (nil, errors::err_unsupported)
}
