// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package checker provides an analysis driver based on the
// [golang.org/x/tools/go/packages] representation of a set of
// packages and all their dependencies, as produced by
// [packages.Load].
//
// It is the core of multichecker (the multi-analyzer driver),
// singlechecker (the single-analyzer driver often used to provide a
// convenient command alongside each analyzer), and analysistest, the
// test driver.
//
// By contrast, the 'go vet' command is based on unitchecker, an
// analysis driver that uses separate analysis--analogous to separate
// compilation--with file-based intermediate results. Like separate
// compilation, it is more scalable, especially for incremental
// analysis of large code bases. Commands based on multichecker and
// singlechecker are capable of detecting when they are being invoked
// by "go vet -vettool=exe" and instead dispatching to unitchecker.
//
// Programs built using this package will, in general, not be usable
// in that way. This package is intended only for use in applications
// that invoke the analysis driver as a subroutine, and need to insert
// additional steps before or after the analysis.
//
// See the Example of how to build a complete analysis driver program.

module checker

import bytes
import encoding
import encoding.gob
import errors
import fmt
import x.types
import io
import iter
import log
import os
import reflect
import sort
import strings
import sync
import time
import "golang.org/x/tools/go/analysis"
import "golang.org/x/tools/go/analysis/internal"
import "golang.org/x/tools/go/packages"
import "golang.org/x/tools/internal/analysis/driverutil"

// Options specifies options that control the analysis driver.
export struct Options {
    export sequential: boolean `json:"Sequential" xml:"Sequential,xdefault"`,
    export sanity_check: boolean `json:"SanityCheck" xml:"SanityCheck,xdefault"`,
    export fact_log: io::Writer `json:"FactLog" xml:"FactLog,xdefault"`,
    read_file: driverutil::ReadFileFunc,
}

// Graph holds the results of a round of analysis, including the graph
// of requested actions (analyzers applied to packages) plus any
// dependent actions that it was necessary to compute.
export struct Graph {
    export roots: [&Action] `json:"Roots" xml:"Roots,xdefault"`,
}

// All returns an iterator over the action graph in depth-first postorder.
//
// Example:
//
//	for act := range graph.All() {
//		...
//	}
export function (g: &Graph).all() -> iter::Seq<&Action> {
    return function(yield: (&Action) -> boolean) {
        for_each(g.roots, function(act: &Action) -> Error {
            if not yield(act) {
                return io::eof
            }
            return nil
        })
    }
}

// An Action represents one unit of analysis work by the driver: the
// application of one analysis to one package. It provides the inputs
// to and records the outputs of a single analysis.Pass.
//
// Actions form a DAG, both within a package (as different analyzers
// are applied, either in sequence or parallel), and across packages
// (as dependencies are analyzed).
export struct Action {
    export analyzer: &analysis::Analyzer `json:"Analyzer" xml:"Analyzer,xdefault"`,
    export package: &packages::Package `json:"Package" xml:"Package,xdefault"`,
    export is_root: boolean `json:"IsRoot" xml:"IsRoot,xdefault"`,
    export deps: [&Action] `json:"Deps" xml:"Deps,xdefault"`,
    export result: any `json:"Result" xml:"Result,xdefault"`,
    export err: Error `json:"Err" xml:"Err,xdefault"`,
    export diagnostics: [analysis::Diagnostic] `json:"Diagnostics" xml:"Diagnostics,xdefault"`,
    export duration: time::Duration `json:"Duration" xml:"Duration,xdefault"`,
    opts: &Options,
    once: sync::Once,
    pass: &analysis::Pass,
    object_facts: {ObjectFactKey: analysis::Fact},
    package_facts: {PackageFactKey: analysis::Fact},
}

export function (act: &Action).string() -> string {
    return fmt::sprintf("%s@%s", act.analyzer, act.package)
}

// Analyze runs the specified analyzers on the initial packages.
//
// The initial packages and all dependencies must have been loaded
// using the [packages.LoadAllSyntax] flag, Analyze may need to run
// some analyzer (those that consume and produce facts) on
// dependencies too.
//
// On success, it returns a Graph of actions whose Roots hold one
// item per (a, p) in the cross-product of analyzers and pkgs.
//
// If opts is nil, it is equivalent to new(Options).
export function analyze(analyzers: [&analysis::Analyzer], pkgs: [&packages::Package], mutable opts: &Options) -> (&Graph, Error) {
    if opts == nil {
        opts = &Options {}
    }
    {
        let err = analysis::validate(analyzers)
        if err != nil {
            return (nil, err)
        }
    }
    struct Key {
        a: &analysis::Analyzer,
        pkg: &packages::Package,
    }
    let mutable actions = ({Key: &Action})::new()
    let mutable mk_action: (a: &analysis::Analyzer, pkg: &packages::Package) -> &Action = nil
    mk_action = function(a: &analysis::Analyzer, pkg: &packages::Package) -> &Action {
        let k = Key { a: a, pkg: pkg }
        let (mutable act, ok) = actions[k]
        if not ok {
            act = &Action { analyzer: a, package: pkg, opts: opts }
            for req in a.requires {
                act.deps = act.deps.appending(mk_action(req, pkg))
            }
            if a.fact_types.length() > 0 {
                let mutable paths = ([string])::with_capacity(pkg.imports.length())
                for (path, _) in pkg.imports {
                    paths = paths.appending(path)
                }
                sort::strings(paths)
                for path_1 in paths {
                    let dep = mk_action(a, pkg.imports[path_1])
                    act.deps = act.deps.appending(dep)
                }
            }
            actions[k] = act
        }
        return act
    }
    let mutable roots: [&Action] = nil
    for a_1 in analyzers {
        for pkg_1 in pkgs {
            let mutable root = mk_action(a_1, pkg_1)
            root.is_root = true
            roots = roots.appending(root)
        }
    }
    exec_all(roots)
    for (_, act_1) in actions {
        if not act_1.is_root {
            act_1.result = nil
        }
    }
    return (&Graph { roots: roots }, nil)
}

function init() {
    internal::action_pass = function(x: any) -> &analysis::Pass {
        return assert_as<&Action>(x).pass
    }
}

struct ObjectFactKey {
    obj: types::Object,
    typ: reflect::Type,
}

struct PackageFactKey {
    pkg: &types::Package,
    typ: reflect::Type,
}

function exec_all(actions: [&Action]) {
    let wg: sync::WaitGroup = sync::WaitGroup {}
    for act in actions {
        wg.add(1)
        let work = function(act_1: &Action) {
            act_1.exec()
            wg.done()
        }
        if act.opts.sequential {
            work(act)
        } else {
            concurrently { work(act) }
        }
    }
    wg.wait()
}

function (act: &Action).exec() {
    act.once.do(act.exec_once)
}

function (mutable act: &Action).exec_once() {
    exec_all(act.deps)
    let t0 = time::now()
    defer function() {
        act.duration = time::since(t0)
    }()
    let mutable failed: [string] = nil
    for dep in act.deps {
        if dep.err != nil {
            failed = failed.appending(dep.string())
        }
    }
    if failed != nil {
        sort::strings(failed)
        act.err = fmt::errorf("failed prerequisites: %s", strings::join(failed, ", "))
        return
    }
    let mutable inputs = ({&analysis::Analyzer: any})::new()
    act.object_facts = ({ObjectFactKey: analysis::Fact})::new()
    act.package_facts = ({PackageFactKey: analysis::Fact})::new()
    for dep_1 in act.deps {
        if dep_1.package == act.package {
            inputs[dep_1.analyzer] = dep_1.result
        } else if dep_1.analyzer == act.analyzer {
            inherit_facts(act, dep_1)
        }
    }
    {
        let pkg = act.package
        if pkg.errors == nil {
            if (pkg.name == "") or (pkg.pkg_path == "") or (pkg.types == nil) or (pkg.fset == nil) or (pkg.types_sizes == nil) {
                panic("packages must be loaded with packages.LoadSyntax mode")
            }
        }
    }
    let mutable module_ = &analysis::Module {}
    {
        let mod = act.package.module
        if mod != nil {
            module_ = analysis_module_from_packages_module(mod)
        }
    }
    let mutable pass = &analysis::Pass { analyzer: act.analyzer, fset: act.package.fset, files: act.package.syntax, other_files: act.package.other_files, ignored_files: act.package.ignored_files, pkg: act.package.types, types_info: act.package.types_info, types_sizes: act.package.types_sizes, type_errors: act.package.type_errors, module: module_, result_of: inputs, report: function(d: analysis::Diagnostic) {
        {
            let err = driverutil::validate_fixes(act.package.fset, act.analyzer, d.suggested_fixes)
            if err != nil {
                panic(err)
            }
        }
        act.diagnostics = act.diagnostics.appending(d)
    }, import_object_fact: act.object_fact, export_object_fact: act.export_object_fact, import_package_fact: act.package_fact, export_package_fact: act.export_package_fact, all_object_facts: act.all_object_facts, all_package_facts: act.all_package_facts }
    let mutable read_file = os::read_file
    if act.opts.read_file != nil {
        read_file = act.opts.read_file
    }
    pass.read_file = driverutil::checked_read_file(pass, read_file)
    act.pass = pass
    (act.result, act.err) = function() -> (any, Error) {
        if act.package.ill_typed and not pass.analyzer.run_despite_errors {
            return (nil, fmt::errorf("analysis skipped due to errors in package"))
        }
        let (result, err_1) = pass.analyzer.run(pass)
        if err_1 != nil {
            return (nil, err_1)
        }
        {
            let (got, want) = (reflect::type_of(result), pass.analyzer.result_type)
            if got != want {
                return (nil, fmt::errorf("internal error: on package %s, analyzer %s returned a result of type %v, but declared ResultType %v", pass.pkg.path(), pass.analyzer, got, want))
            }
        }
        for i in 0..<act.diagnostics.length() {
            let (url, err_2) = driverutil::resolve_url(act.analyzer, act.diagnostics[i])
            if err_2 != nil {
                return (nil, err_2)
            }
            act.diagnostics[i].url = url
        }
        return (result, nil)
    }()
    pass.export_object_fact = nil
    pass.export_package_fact = nil
}

// inheritFacts populates act.facts with
// those it obtains from its dependency, dep.
function inherit_facts(mutable act: &Action, dep: &Action) {
    for (key, fact) in dep.object_facts {
        if not exported_from(key.obj, dep.package.types) {
            if false {
                log::printf("%v: discarding %T fact from %s for %s: %s", act, fact, dep, key.obj, fact)
            }
            continue
        }
        if false {
            log::printf("%v: inherited %T fact for %s: %s", act, fact, key.obj, fact)
        }
        act.object_facts[key] = fact
    }
    for (key_1, fact_1) in dep.package_facts {
        if act.opts.sanity_check {
            let (encoded_fact, err) = code_fact(fact_1)
            if err != nil {
                panic(fmt::sprintf("internal error: encoding of %T fact failed in %v: %v", fact_1, act, err))
            }
            fact_1 = encoded_fact
        }
        if false {
            log::printf("%v: inherited %T fact for %s: %s", act, fact_1, key_1.pkg.path(), fact_1)
        }
        act.package_facts[key_1] = fact_1
    }
}

// codeFact encodes then decodes a fact,
// just to exercise that logic.
//
// If the fact's type has declared itself unserializable (see
// [unserializable]), codeFact returns the fact itself, unchanged.
function code_fact(fact: analysis::Fact) -> (analysis::Fact, Error) {
    let buf: bytes::Buffer = bytes::Buffer {}
    {
        let err = gob::new_encoder(&buf).encode(fact)
        if err != nil {
            if unserializable(fact) {
                return (fact, nil)
            }
            return (nil, err)
        }
    }
    let buf2: bytes::Buffer = bytes::Buffer {}
    {
        let err_1 = gob::new_encoder(&buf2).encode(fact)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    if not bytes::equal(buf.bytes(), buf2.bytes()) {
        return (nil, NondeterministicError { fact: fact })
    }
    let new_1 = assert_as<analysis::Fact>(reflect::new(reflect::type_of(fact).elem()).interface())
    {
        let err_2 = gob::new_decoder(&buf).decode(new_1)
        if err_2 != nil {
            return (nil, err_2)
        }
    }
    return (new_1, nil)
}

// A nondeterministicError indicates that two encodings of the same
// fact were not identical.
//
// (Note that this error is itself returned nondeterministically; and
// test cases, which tend to be small, often don't exercise
// nondeterminism, for example because no Fact holds a map of size 2,
// or perhaps did and its iteration order was the same by 50% chance.)
struct NondeterministicError {
    fact: analysis::Fact,
}

export function (e: NondeterministicError).error() -> string {
    return fmt::sprintf("encoding of %T fact is nondeterministic", e.fact)
}

// unserializable reports whether the fact's type has declared itself
// unserializable by returning [errors.ErrUnsupported] from its
// GobEncode method or, if it has none, its MarshalBinary method.
//
// Such facts cannot be used by drivers that propagate facts across
// address spaces, such as unitchecker, but may be used by drivers that
// analyze all packages in a single address space, such as checker.
function unserializable(fact: analysis::Fact) -> boolean {
    let mutable err: Error = nil
    when fact is {
        gob::GobEncoder as fact_1 => {
            (_, err) = fact_1.gob_encode()
        }
        encoding::BinaryMarshaler as fact_1 => {
            (_, err) = fact_1.marshal_binary()
        }
    }
    return errors::is(err, errors::err_unsupported)
}

// exportedFrom reports whether obj may be visible to a package that imports pkg.
// This includes not just the exported members of pkg, but also unexported
// constants, types, fields, and methods, perhaps belonging to other packages,
// that find there way into the API.
// This is an overapproximation of the more accurate approach used by
// gc export data, which walks the type graph, but it's much simpler.
//
// TODO(adonovan): do more accurate filtering by walking the type graph.
function exported_from(obj: types::Object, pkg: &types::Package) -> boolean {
    when obj is {
        &types::Func as obj_1 => {
            return (obj_1.exported() and (obj_1.pkg() == pkg)) or (obj_1.signature().recv() != nil)
        }
        &types::Var as obj_1 => {
            if obj_1.is_field() {
                return true
            }
            return obj_1.pkg() == pkg
        }
        &types::TypeName | &types::Const => {
            return true
        }
    }
    return false
}

// ObjectFact retrieves a fact associated with obj,
// and returns true if one was found.
// Given a value ptr of type *T, where *T satisfies Fact,
// ObjectFact copies the value to *ptr.
//
// See documentation at ImportObjectFact field of [analysis.Pass].
export function (act: &Action).object_fact(obj: types::Object, ptr: analysis::Fact) -> boolean {
    if obj == nil {
        panic("nil object")
    }
    let key = ObjectFactKey { obj: obj, typ: fact_type(ptr) }
    {
        let (v, ok) = act.object_facts[key]
        if ok {
            reflect::value_of(ptr).elem().set(reflect::value_of(v).elem())
            return true
        }
    }
    return false
}

// exportObjectFact implements Pass.ExportObjectFact.
function (mutable act: &Action).export_object_fact(obj: types::Object, fact: analysis::Fact) {
    if act.pass.export_object_fact == nil {
        panic(fmt::sprintf("%s: Pass.ExportObjectFact(%s, %T) called after Run", act, obj, fact))
    }
    if obj.pkg() != act.package.types {
        panic(fmt::sprintf("internal error: in analysis %s of package %s: Fact.Set(%s, %T): can't set facts on objects belonging another package", act.analyzer, act.package, obj, fact))
    }
    if act.opts.sanity_check {
        check_fact_encoding(fact, obj)
    }
    let key = ObjectFactKey { obj: obj, typ: fact_type(fact) }
    act.object_facts[key] = fact
    {
        let log_1 = act.opts.fact_log
        if log_1 != nil {
            let objstr = types::object_string(obj, (*types::Package).name)
            fmt::fprintf(log_1, "%s: object %s has fact %s\n", act.package.fset.position(obj.pos()), objstr, fact)
        }
    }
}

// AllObjectFacts returns a new slice containing all object facts of
// the analysis's FactTypes in unspecified order.
//
// See documentation at AllObjectFacts field of [analysis.Pass].
export function (act: &Action).all_object_facts() -> [analysis::ObjectFact] {
    let mutable facts = ([analysis::ObjectFact])::with_capacity(act.object_facts.length())
    for (k, fact) in act.object_facts {
        facts = facts.appending(analysis::ObjectFact { object: k.obj, fact: fact })
    }
    return facts
}

// PackageFact retrieves a fact associated with package pkg,
// which must be this package or one of its dependencies.
//
// See documentation at ImportObjectFact field of [analysis.Pass].
export function (act: &Action).package_fact(pkg: &types::Package, ptr: analysis::Fact) -> boolean {
    if pkg == nil {
        panic("nil package")
    }
    let key = PackageFactKey { pkg: pkg, typ: fact_type(ptr) }
    {
        let (v, ok) = act.package_facts[key]
        if ok {
            reflect::value_of(ptr).elem().set(reflect::value_of(v).elem())
            return true
        }
    }
    return false
}

// exportPackageFact implements Pass.ExportPackageFact.
function (mutable act: &Action).export_package_fact(fact: analysis::Fact) {
    if act.pass.export_package_fact == nil {
        panic(fmt::sprintf("%s: Pass.ExportPackageFact(%T) called after Run", act, fact))
    }
    if act.opts.sanity_check {
        check_fact_encoding(fact, act.pass.pkg)
    }
    let key = PackageFactKey { pkg: act.pass.pkg, typ: fact_type(fact) }
    act.package_facts[key] = fact
    {
        let log_1 = act.opts.fact_log
        if log_1 != nil {
            fmt::fprintf(log_1, "%s: package %s has fact %s\n", act.package.fset.position(act.pass.files[0].pos()), act.pass.pkg.path(), fact)
        }
    }
}

function fact_type(fact: analysis::Fact) -> reflect::Type {
    let t = reflect::type_of(fact)
    if t.kind() != reflect::POINTER {
        log::fatalf("invalid Fact type: got %T, want pointer", fact)
    }
    return t
}

// AllPackageFacts returns a new slice containing all package
// facts of the analysis's FactTypes in unspecified order.
//
// See documentation at AllPackageFacts field of [analysis.Pass].
export function (act: &Action).all_package_facts() -> [analysis::PackageFact] {
    let mutable facts = ([analysis::PackageFact])::with_capacity(act.package_facts.length())
    for (k, fact) in act.package_facts {
        facts = facts.appending(analysis::PackageFact { package: k.pkg, fact: fact })
    }
    return facts
}

// checkFactEncoding asserts that each fact exported by this action
// can be encoded, and that encoding twice produces the same data.
//
// A fact whose encode method has declared itself [unserializable] is
// exempt from this check. (This is a concession, to avoid breaking
// users who have exploited the single-address-space design of this
// driver to stow arbitrary unserializable data in their facts.)
function check_fact_encoding(fact: analysis::Fact, desc: any) {
    {
        let (_, err) = code_fact(fact)
        if err != nil {
            let mutable predicate: string = ""
            if is_<NondeterministicError>(err) {
                predicate = "has non-deterministic encoding"
            } else {
                predicate = fmt::sprintf("cannot be serialized (%v)", err)
            }
            let method = cond(not is_<gob::GobEncoder>(fact) and is_<encoding::BinaryMarshaler>(fact), "MarshalBinary", "GobEncode")
            panic(fmt::sprintf("%T fact on %v %s. This sanity check can be bypassed by adding a (%T).%s method that returns errors.ErrUnsupported, but the analyzer will not be usable in most drivers, which analyze each unit in a separate process.", fact, desc, predicate, fact, method))
        }
    }
}

// forEach is a utility function for traversing the action graph. It
// applies function f to each action in the graph reachable from
// roots, in depth-first postorder. If any call to f returns an error,
// the traversal is aborted and ForEach returns the error.
function for_each(roots: [&Action], f: (&Action) -> Error) -> Error {
    let mutable seen = ({&Action: boolean})::new()
    let mutable visit_all: (actions: [&Action]) -> Error = nil
    visit_all = function(actions: [&Action]) -> Error {
        for act in actions {
            if not seen[act] {
                seen[act] = true
                {
                    let err = visit_all(act.deps)
                    if err != nil {
                        return err
                    }
                }
                {
                    let err_1 = f(act)
                    if err_1 != nil {
                        return err_1
                    }
                }
            }
        }
        return nil
    }
    return visit_all(roots)
}

function analysis_module_from_packages_module(mod: &packages::Module) -> &analysis::Module {
    if mod == nil {
        return nil
    }
    let mutable mod_err: &analysis::ModuleError = nil
    if mod.error != nil {
        mod_err = &analysis::ModuleError { err: mod.error.err }
    }
    return &analysis::Module { path: mod.path, version: mod.version, replace: analysis_module_from_packages_module(mod.replace), time: mod.time, main: mod.main, indirect: mod.indirect, dir: mod.dir, go_mod: mod.go_mod, go_version: mod.go_version, error: mod_err }
}

function is_<T>(x: any) -> boolean {
    let (_, ok) = try_as<T>(x)
    return ok
}

function cond<T>(cond_1: boolean, t: T, f: T) -> T {
    if cond_1 {
        return t
    } else {
        return f
    }
}
