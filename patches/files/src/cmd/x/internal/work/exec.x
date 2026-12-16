// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Action graph execution.

// X 0.0.3 — src/cmd/go/internal/work/exec.x
module work

import bytes
import cmd.internal.cov.covcmd
import cmd.internal.pathcache
import context
import crypto.sha256
import encoding.json
import errors
import fmt
import x.token
import internal.lazyregexp
import io
import io.fs
import log
import math.rand
import os
import os.exec
import path.filepath
import regexp
import runtime
import slices
import sort
import strconv
import strings
import sync
import time
import cmd.x.internal.base
import cmd.x.internal.cache
import cmd.x.internal.cfg
import cmd.x.internal.fsys
import cmd.x.internal.gover
import cmd.x.internal.load
import cmd.x.internal.modinfo
import cmd.x.internal.modload
import cmd.x.internal.str
import cmd.x.internal.trace
import cmd.internal.buildid
import cmd.internal.quoted
import cmd.internal.sys
import "golang.org/x/tools/go/analysis"
import unsafe as _

export const DEFAULT_C_FLAGS = "-O2 -g"

// action_list returns the list of actions in the dag rooted at root
// as visited in a depth-first post-order traversal.
function action_list(root: &Action) -> [&Action] {
    let mutable seen = ({&Action: boolean})::new()
    let mutable all: [&Action] = []
    let mutable walk: (&Action) -> unit = nil
    walk = function(a: &Action) {
        if seen[a] {
            return
        }
        seen[a] = true
        for a1 in a.deps {
            walk(a1)
        }
        all = all.appending(a)
    }
    walk(root)
    return all
}

// Builder.do runs the action graph rooted at root.
export function (mutable b: &Builder).do(mutable ctx: context::Context, root: &Action) {
    let mutable span: &trace::Span = nil
    (ctx, span) = trace::start_span(ctx, "exec.Builder.Do (" + root.mode + " " + root.target + ")")
    defer span.done()
    if not b.is_cmd_list {
        let c = cache::default()
        defer function() {
            {
                let err = c.close()
                if err != nil {
                    base::fatalf("go: failed to trim cache: %v", err)
                }
            }
        }()
    }
    let all = action_list(root)
    for (i, a) in all {
        a.priority = i
    }
    let write_action_graph = function() {
        {
            let file = cfg::debug_actiongraph
            if file != "" {
                if strings::has_suffix(file, ".go") or strings::has_suffix(file, ".x") {
                    base::fatalf("go: refusing to write action graph to %v\n", file)
                }
                let js = action_graph_json(root)
                {
                    let err = os::write_file(file, js as [byte], 0o666)
                    if err != nil {
                        fmt::fprintf(os::stderr, "go: writing action graph: %v\n", err)
                        base::set_exit_status(1)
                    }
                }
            }
        }
    }
    write_action_graph()
    b.ready_sema = Channel<boolean>::new(all.length())
    for a in all {
        for a1 in a.deps {
            a1.triggers = a1.triggers.appending(a)
        }
        a.pending = a.deps.length()
        if a.pending == 0 {
            b.ready.push_inner(a)
            b.ready_sema.send(true)
        }
    }
    let handle = function(ctx: context::Context, mutable a: &Action) {
        if a.json != nil {
            a.json.time_start = time::now()
        }
        let mutable err: Error = nil
        if a.actor != nil and (a.failed == nil or a.ignore_fail) {
            let mutable desc = "Executing action (" + a.mode
            if a.package != nil {
                desc += " " + a.package.desc()
            }
            desc += ")"
            let (ctx, mutable span) = trace::start_span(ctx, desc)
            a.trace_span = span
            for d in a.deps {
                trace::flow(ctx, d.trace_span, a.trace_span)
            }
            err = a.actor.act(b, ctx, a)
            span.done()
        }
        if a.json != nil {
            a.json.time_done = time::now()
        }
        b.exec.lock()
        defer b.exec.unlock()
        if err != nil {
            if b.allow_errors and a.package != nil {
                if a.package.package_public.error == nil {
                    a.package.package_public.error = &load::PackageError { err: err }
                    a.package.package_public.incomplete = true
                }
            } else {
                if a.package != nil {
                    {
                        let (ipe, ok) = errors::as_type<load::ImportPathError>(err)
                        if not ok or ipe.import_path() != a.package.package_public.import_path {
                            err = fmt::errorf("%s: %v", a.package.package_public.import_path, err)
                        }
                    }
                }
                let mutable sh = b.shell(a)
                sh.errorf("%s", err)
            }
            if a.failed == nil {
                a.failed = a
            }
        }
        for a0 in a.triggers {
            if a.failed != nil {
                if a0.mode == "test barrier" {
                    for bt in a0.triggers {
                        if bt.mode != "test barrier" {
                            bt.failed = a.failed
                        }
                    }
                } else {
                    a0.failed = a.failed
                }
            }
            {
                a0.pending -= 1
                if a0.pending == 0 {
                    b.ready.push_inner(a0)
                    b.ready_sema.send(true)
                }
            }
        }
        if a == root {
            b.ready_sema.close()
        }
    }
    let mutable wg = sync::WaitGroup {}
    let mutable par = cfg::build_p
    if cfg::build_n {
        par = 1
    }
    {
        let mutable i = 0
        while i < par {
            wg.add(1)
            concurrently { function() {
                let ctx = trace::start_goroutine(ctx)
                defer wg.done()
                loop {
                    wait race {
                        let (_, ok) = b.ready_sema.receive() => {
                            if not ok {
                                return
                            }
                            b.exec.lock()
                            let a = b.ready.pop_inner()
                            b.exec.unlock()
                            handle(ctx, a)
                        }
                        base::interrupted.receive() => {
                            base::set_exit_status(1)
                            return
                        }
                    }
                }
            }() }
            i += 1
        }
    }
    wg.wait()
    if tokens != total_tokens or concurrent_processes != 0 {
        base::fatalf("internal error: tokens not restored at end of build: tokens: %d, totalTokens: %d, concurrentProcesses: %d", tokens, total_tokens, concurrent_processes)
    }
    write_action_graph()
}

// Builder.build_action_id computes the action ID for a build action.
function (mutable b: &Builder).build_action_id(a: &Action) -> cache::ActionID {
    let mutable p = a.package
    let mutable h = cache::new_hash("build " + p.package_public.import_path)
    fmt::fprintf(h, "compile\n")
    if cfg::build_trimpath {
        if p.package_public.module != nil {
            fmt::fprintf(h, "module %s@%s\n", p.package_public.module.path, p.package_public.module.version)
        }
    } else if p.package_public.goroot {
    } else if not strings::has_prefix(p.package_public.dir, b.work_dir) {
        fmt::fprintf(h, "dir %s\n", p.package_public.dir)
    }
    if p.package_public.module != nil {
        fmt::fprintf(h, "go %s\n", p.package_public.module.go_version)
    }
    fmt::fprintf(h, "goos %s goarch %s\n", cfg::goos, cfg::goarch)
    fmt::fprintf(h, "import %q\n", p.package_public.import_path)
    fmt::fprintf(h, "omitdebug %v standard %v local %v prefix %q\n", p.internal.omit_debug, p.package_public.standard, p.internal.local, p.internal.local_prefix)
    if cfg::build_trimpath {
        fmt::fprintln(h, "trimpath")
    }
    if p.internal.force_library {
        fmt::fprintf(h, "forcelibrary\n")
    }
    if p.package_public.cx_files.length() + p.package_public.swig_files.length() + p.package_public.swig_cxx_files.length() > 0 {
        fmt::fprintf(h, "cx %q\n", b.tool_id("cx"))
        let (cppflags, cflags, cxxflags, fflags, ldflags, _) = b.c_flags(p)
        let cc_exe = b.cc_exe()
        fmt::fprintf(h, "CC=%q %q %q %q\n", cc_exe, cppflags, cflags, ldflags)
        {
            let (cc_id, _, err) = b.gcc_tool_id(cc_exe[0], "c")
            if err == nil {
                fmt::fprintf(h, "CC ID=%q\n", cc_id)
            } else {
                fmt::fprintf(h, "CC ID ERROR=%q\n", err)
            }
        }
        if p.package_public.cxx_files.length() + p.package_public.swig_cxx_files.length() > 0 {
            let cxx_exe = b.cxx_exe()
            fmt::fprintf(h, "CXX=%q %q\n", cxx_exe, cxxflags)
            {
                let (cxx_id, _, err) = b.gcc_tool_id(cxx_exe[0], "c++")
                if err == nil {
                    fmt::fprintf(h, "CXX ID=%q\n", cxx_id)
                } else {
                    fmt::fprintf(h, "CXX ID ERROR=%q\n", err)
                }
            }
        }
        if p.package_public.f_files.length() > 0 {
            let fc_exe = b.fc_exe()
            fmt::fprintf(h, "FC=%q %q\n", fc_exe, fflags)
            {
                let (fc_id, _, err) = b.gcc_tool_id(fc_exe[0], "f95")
                if err == nil {
                    fmt::fprintf(h, "FC ID=%q\n", fc_id)
                } else {
                    fmt::fprintf(h, "FC ID ERROR=%q\n", err)
                }
            }
        }
    }
    if p.internal.cover.mode != "" {
        fmt::fprintf(h, "cover %q %q\n", p.internal.cover.mode, b.tool_id("cover"))
    }
    if p.internal.fuzz_instrument {
        {
            let fuzz_flags = fuzz_instrument_flags()
            if fuzz_flags != nil {
                fmt::fprintf(h, "fuzz %q\n", fuzz_flags)
            }
        }
    }
    if p.internal.build_info != nil {
        fmt::fprintf(h, "modinfo %q\n", p.internal.build_info.string())
    }
    when cfg::build_toolchain_name is {
        "gc" => {
            fmt::fprintf(h, "compile %s %q %q\n", b.tool_id("compile"), forced_gcflags, p.internal.gcflags)
            if p.package_public.s_files.length() > 0 {
                fmt::fprintf(h, "asm %q %q %q\n", b.tool_id("asm"), forced_asmflags, p.internal.asmflags)
            }
            let (key, val, _) = cfg::get_arch_env()
            fmt::fprintf(h, "%s=%s\n", key, val)
            if cfg::clean_goexperiment != "" {
                fmt::fprintf(h, "GOEXPERIMENT=%q\n", cfg::clean_goexperiment)
            }
            let magic = ["GOCLOBBERDEADHASH", "GOSSAFUNC", "GOSSADIR", "GOCOMPILEDEBUG"]
            for env in magic {
                {
                    let x = os::getenv(env)
                    if x != "" {
                        fmt::fprintf(h, "magic %s=%s\n", env, x)
                    }
                }
            }
        }
        "gccgo" => {
            let (mutable id, _, err) = b.gcc_tool_id(build_toolchain.compiler(), "go")
            if err != nil {
                base::fatalf("%v", err)
            }
            fmt::fprintf(h, "compile %s %q %q\n", id, forced_gccgoflags, p.internal.gccgoflags)
            fmt::fprintf(h, "pkgpath %s\n", gccgo_pkgpath(p))
            fmt::fprintf(h, "ar %q\n", (assert_as<GccgoToolchain>(build_toolchain)).ar())
            if p.package_public.s_files.length() > 0 {
                (id, _, _) = b.gcc_tool_id(build_toolchain.compiler(), "assembler-with-cpp")
                fmt::fprintf(h, "asm %q\n", id)
            }
        }
        _ => {
            base::fatalf("buildActionID: unknown build toolchain %q", cfg::build_toolchain_name)
        }
    }
    let input_files = str::string_list(p.package_public.go_files, p.package_public.cx_files, p.package_public.c_files, p.package_public.cxx_files, p.package_public.f_files, p.package_public.m_files, p.package_public.h_files, p.package_public.s_files, p.package_public.syso_files, p.package_public.swig_files, p.package_public.swig_cxx_files, p.package_public.embed_files)
    for file in input_files {
        fmt::fprintf(h, "file %s %s\n", file, b.file_hash(filepath::join(p.package_public.dir, file)))
    }
    for a1 in a.deps {
        let p1 = a1.package
        if p1 != nil {
            fmt::fprintf(h, "import %s %s\n", p1.package_public.import_path, content_id(a1.build_id_field))
        }
        if a1.mode == "preprocess PGO profile" {
            fmt::fprintf(h, "pgofile %s\n", b.file_hash(a1.built))
        }
    }
    return h.sum()
}

// Builder.need_cx_hdr reports whether the actions triggered by this one
// expect to be able to access the cx-generated header file.
function (b: &Builder).need_cx_hdr(mutable a: &Action) -> boolean {
    if not b.is_cmd_list and (a.package.uses_cx() or a.package.uses_swig()) and (cfg::build_buildmode == "c-archive" or cfg::build_buildmode == "c-shared") {
        for t1 in a.triggers {
            if t1.mode == "install header" {
                return true
            }
        }
        for t1 in a.triggers {
            for t2 in t1.triggers {
                if t2.mode == "install header" {
                    return true
                }
            }
        }
    }
    return false
}

// allowed_version reports whether the version v is an allowed version of go
// (one that we can compile).
// v is known to be of the form "1.23".
function allowed_version(v: string) -> boolean {
    if v == "" {
        return true
    }
    return gover::compare(gover::local(), v) >= 0
}

function (b: &Builder).compute_non_go_overlay(mutable a: &Action, p: &load::Package, mutable sh: &Shell, objdir: string, non_go_file_lists: [[string]]) -> Error {
    label 'overlay_loop:
    for fs in non_go_file_lists {
        for f in fs {
            if fsys::replaced(mk_abs(p.package_public.dir, f)) {
                a.non_go_overlay = ({string: string})::new()
                break 'overlay_loop
            }
        }
    }
    if a.non_go_overlay != nil {
        for fs in non_go_file_lists {
            for i in 0..<fs.length() {
                let from = mk_abs(p.package_public.dir, fs[i])
                let dst = objdir + filepath::base(fs[i])
                {
                    let err = sh.copy_file(dst, fsys::actual(from), 0o666, false)
                    if err != nil {
                        return err
                    }
                }
                a.non_go_overlay[from] = dst
            }
        }
    }
    return nil
}

// Builder.needs_build reports whether the Action (which must be mode "build") needs
// to produce the built output.
function (b: &Builder).needs_build(a: &Action) -> boolean {
    return (not b.is_cmd_list and a.need_build) or b.need_export
}

const NEED_BUILD: uint32 = 1

const NEED_CX_HDR: uint32 = 2

const NEED_VET: uint32 = 4

const NEED_COMPILED_GO_FILES: uint32 = 8

const NEED_COV_META_FILE: uint32 = 16

const NEED_STALE: uint32 = 32

// Builder.check_cache_for_build checks the cache for the outputs of the buildAction to determine
// what work needs to be done by it and the actions preceding it. a is the action
// currently being run, which has an actor of type *checkCacheActor and is a dependency
// of the buildAction.
function (mutable b: &Builder).check_cache_for_build(a: &Action, mutable build_action: &Action, cov_meta_file_name: string) -> (_: &CheckCacheProvider, mutable err: Error) {
    let mutable p = build_action.package
    let mutable sh = b.shell(a)
    let bit = function(x: uint32, b: boolean) -> uint32 {
        if b {
            return x
        }
        return 0
    }
    let mutable cached_build = false
    let need_cov_meta = p.internal.cover.gen_meta
    let mutable need = bit(NEED_BUILD, (not b.is_cmd_list and build_action.need_build) or b.need_export) | bit(NEED_CX_HDR, b.need_cx_hdr(build_action)) | bit(NEED_VET, build_action.need_vet) | bit(NEED_COV_META_FILE, need_cov_meta) | bit(NEED_COMPILED_GO_FILES, b.need_compiled_go_files)
    if not p.package_public.binary_only {
        if b.use_cache(build_action, b.build_action_id(a), p.package_public.target, need & NEED_BUILD != 0) {
            cached_build = true
            build_action.output = []
            need &= ~(NEED_BUILD as uint32)
            if b.need_export {
                p.package_public.export = build_action.built
                p.package_public.build_id = build_action.build_id_field
            }
            if need & NEED_COMPILED_GO_FILES != 0 {
                {
                    let err = b.load_cached_compiled_go_files(build_action)
                    if err == nil {
                        need &= ~(NEED_COMPILED_GO_FILES as uint32)
                    }
                }
            }
        }
        if not cached_build and need & NEED_COMPILED_GO_FILES != 0 {
            {
                let err = b.load_cached_compiled_go_files(build_action)
                if err == nil {
                    need &= ~(NEED_COMPILED_GO_FILES as uint32)
                }
            }
        }
        if need == 0 {
            return (&CheckCacheProvider { need: need }, nil)
        }
        defer b.flush_output(a)
    }
    defer function() {
        if err != nil and b.is_cmd_list and b.need_error and p.package_public.error == nil {
            p.package_public.error = &load::PackageError { err: err }
        }
    }()
    if p.package_public.error != nil {
        return (nil, p.package_public.error)
    }
    if p.package_public.binary_only {
        p.package_public.stale = true
        p.package_public.stale_reason = "binary-only packages are no longer supported"
        if b.is_cmd_list {
            return (&CheckCacheProvider { need: 0 }, nil)
        }
        return (nil, errors::new("binary-only packages are no longer supported"))
    }
    if p.package_public.module != nil and not allowed_version(p.package_public.module.go_version) {
        return (nil, errors::new("module requires Go " + p.package_public.module.go_version + " or later"))
    }
    {
        let err = b.check_directives(build_action)
        if err != nil {
            return (nil, err)
        }
    }
    {
        let err = sh.mkdir(build_action.objdir)
        if err != nil {
            return (nil, err)
        }
    }
    if cached_build and need & NEED_CX_HDR != 0 {
        {
            let err = b.load_cached_cx_hdr(build_action)
            if err == nil {
                need &= ~(NEED_CX_HDR as uint32)
            }
        }
    }
    if cached_build and need & NEED_COV_META_FILE != 0 {
        {
            let err = b.load_cached_objdir_file(build_action, cache::default(), cov_meta_file_name)
            if err == nil {
                need &= ~(NEED_COV_META_FILE as uint32)
            }
        }
    }
    if need == NEED_VET {
        {
            let err = b.load_cached_vet(build_action, a.deps)
            if err == nil {
                need &= ~(NEED_VET as uint32)
            }
        }
    }
    return (&CheckCacheProvider { need: need }, nil)
}

function (mutable b: &Builder).run_cover(a: &Action, build_action: &Action, objdir: string, mutable gofiles: [string], mutable cxfiles: [string]) -> (&CoverProvider, Error) {
    let p = a.package
    let mutable sh = b.shell(a)
    let mutable cache_provider: &CheckCacheProvider = nil
    for dep in a.deps {
        {
            let (pr, ok) = try_as<&CheckCacheProvider>(dep.provider)
            if ok {
                cache_provider = pr
            }
        }
    }
    if cache_provider == nil {
        base::fatalf("internal error: could not find checkCacheProvider")
    }
    let need = cache_provider.need
    if need == 0 {
        return (nil, nil)
    }
    {
        let err = sh.mkdir(a.objdir)
        if err != nil {
            return (nil, err)
        }
    }
    gofiles = slices::clone(gofiles)
    cxfiles = slices::clone(cxfiles)
    let mutable outfiles: [string] = []
    let mutable infiles: [string] = []
    for (i, file) in str::string_list(gofiles, cxfiles) {
        if base::is_test_file(file) {
            continue
        }
        let mutable source_file: string = ""
        let mutable cover_file: string = ""
        {
            let (mutable base, found) = strings::cut_suffix(file, ".cx1.go")
            if found {
                base = filepath::base(base)
                source_file = file
                cover_file = objdir + base + ".cx1.go"
            } else {
                source_file = filepath::join(p.package_public.dir, file)
                cover_file = objdir + file
            }
        }
        if strings::has_suffix(cover_file, ".x") {
            cover_file += ".cover.x"
        } else {
            cover_file = strings::trim_suffix(cover_file, ".go") + ".cover.go"
        }
        infiles = infiles.appending(source_file)
        outfiles = outfiles.appending(cover_file)
        if i < gofiles.length() {
            gofiles[i] = cover_file
        } else {
            cxfiles[i - gofiles.length()] = cover_file
        }
    }
    if infiles.length() != 0 {
        let sum = sha256::sum256(a.package.package_public.import_path as [byte])
        let cover_var = fmt::sprintf("goCover_%x_", sum[..<6])
        let mode = a.package.internal.cover.mode
        if mode == "" {
            panic("covermode should be set at this point")
        }
        {
            let (newoutfiles, err) = b.cover(a, infiles, outfiles, cover_var, mode)
            if err != nil {
                return (nil, err)
            } else {
                outfiles = newoutfiles
                gofiles = ([string]) { newoutfiles[0] }.extend(gofiles)
            }
        }
        {
            let (ca, ok) = try_as<&CoverActor>(a.actor)
            if ok and ca.cov_meta_file_name != "" {
                b.cache_objdir_file(build_action, cache::default(), ca.cov_meta_file_name)
            }
        }
    }
    return (&CoverProvider { go_sources: gofiles, cx_sources: cxfiles }, nil)
}

// Builder.build is the action for building a single package.
// Note that any new influence on this logic must be reported in b.buildActionID above as well.
function (mutable b: &Builder).build(ctx: context::Context, mutable a: &Action) -> Error {
    let mutable err: Error = nil
    let mutable p = a.package
    let mutable sh = b.shell(a)
    let mutable cache_provider: &CheckCacheProvider = nil
    let mutable cover_pr: &CoverProvider = nil
    let mutable run_cx_pr: &RunCxProvider = nil
    for dep in a.deps {
        when dep.provider is {
            &CoverProvider as pr => {
                cover_pr = pr
            }
            &CheckCacheProvider as pr => {
                cache_provider = pr
            }
            &RunCxProvider as pr => {
                run_cx_pr = pr
            }
        }
    }
    if cache_provider == nil {
        base::fatalf("internal error: could not find checkCacheProvider")
    }
    let mutable need = cache_provider.need
    need &= ~(NEED_COV_META_FILE as uint32)
    need &= ~(NEED_CX_HDR as uint32)
    if need == 0 {
        return err
    }
    defer b.flush_output(a)
    if cfg::build_n {
        sh.printf("\n#\n# %s\n#\n\n", p.package_public.import_path)
    }
    if cfg::build_v {
        sh.printf("%s\n", p.package_public.import_path)
    }
    let objdir = a.objdir
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    let (dir, _) = filepath::split(a.target)
    if dir != "" {
        {
            let err = sh.mkdir(dir)
            if err != nil {
                return err
            }
        }
    }
    let mutable gofiles = str::string_list(p.package_public.go_files)
    let mutable cfiles = str::string_list(p.package_public.c_files)
    let mutable sfiles = str::string_list(p.package_public.s_files)
    let mutable objects: [string] = nil
    let mutable cx_objects: [string] = nil
    if p.internal.cover.mode != "" {
        gofiles = cover_pr.go_sources
    }
    if p.uses_cx() or p.uses_swig() {
        if run_cx_pr == nil {
            base::fatalf("internal error: could not find runCxProvider")
        }
        cfiles = nil
        if p.package_public.standard and p.package_public.import_path == "runtime/cx" {
            let mutable i = 0
            for f in sfiles {
                if not strings::has_prefix(f, "gcc_") {
                    sfiles[i] = f
                    i += 1
                }
            }
            sfiles = sfiles[..<i]
        } else {
            sfiles = nil
        }
        let (out_go, out_obj, err) = b.process_cx_outputs(a, run_cx_pr, base::tool("cx"), objdir)
        if err != nil {
            return err
        }
        if cfg::build_toolchain_name == "gccgo" {
            cx_objects = cx_objects.appending(a.objdir + "_cx_flags")
        }
        cx_objects = cx_objects.extend(out_obj)
        gofiles = gofiles.extend(out_go)
        when cfg::build_buildmode is {
            "c-archive" | "c-shared" => {
                b.cache_cx_hdr(a)
            }
        }
    }
    let mutable srcfiles: [string] = nil
    srcfiles = srcfiles.extend(gofiles)
    srcfiles = srcfiles.extend(sfiles)
    srcfiles = srcfiles.extend(cfiles)
    b.cache_src_files(a, srcfiles)
    if gofiles.length() == 0 {
        return &load::NoGoError { package: p }
    }
    if need & NEED_VET != 0 {
        build_vet_config(a, srcfiles, a.deps)
        need &= ~(NEED_VET as uint32)
    }
    if need & NEED_COMPILED_GO_FILES != 0 {
        {
            let err = b.load_cached_compiled_go_files(a)
            if err != nil {
                return fmt::errorf("loading compiled Go files from cache: %w", err)
            }
        }
        need &= ~(NEED_COMPILED_GO_FILES as uint32)
    }
    if need == 0 {
        return nil
    }
    let mutable symabis: string = ""
    (symabis, err) = build_toolchain.symabis(b, a, sfiles)
    if err != nil {
        return err
    }
    let mutable icfg = bytes::Buffer {}
    fmt::fprintf(&icfg, "# import config\n")
    for (i, raw) in p.internal.raw_imports {
        let final = p.package_public.imports[i]
        if final != raw {
            fmt::fprintf(&icfg, "importmap %s=%s\n", raw, final)
        }
    }
    for a1 in a.deps {
        let p1 = a1.package
        if p1 == nil or p1.package_public.import_path == "" or a1.built == "" {
            continue
        }
        fmt::fprintf(&icfg, "packagefile %s=%s\n", p1.package_public.import_path, a1.built)
    }
    let mutable embedcfg: [byte] = nil
    if p.internal.embed.length() > 0 {
        let mutable embed = struct { export patterns: {string: [string]}, export files: {string: string} } {}
        embed.patterns = p.internal.embed
        embed.files = ({string: string})::new()
        for file in p.package_public.embed_files {
            embed.files[file] = fsys::actual(filepath::join(p.package_public.dir, file))
        }
        let (js, err) = json::marshal_indent(&embed, "", "\t")
        if err != nil {
            return fmt::errorf("marshal embedcfg: %v", err)
        }
        embedcfg = js
    }
    let mutable pgo_profile: string = ""
    for a1 in a.deps {
        if a1.mode != "preprocess PGO profile" {
            continue
        }
        if pgo_profile != "" {
            return fmt::errorf("action contains multiple PGO profile dependencies")
        }
        pgo_profile = a1.built
    }
    if p.internal.build_info != nil and cfg::modules_enabled {
        let prog = modload::mod_info_prog(p.internal.build_info.string(), cfg::build_toolchain_name == "gccgo")
        if prog.length() > 0 {
            {
                let err = sh.write_file(objdir + "_gomod_.go", prog)
                if err != nil {
                    return err
                }
            }
            gofiles = gofiles.appending(objdir + "_gomod_.go")
        }
    }
    let objpkg = objdir + "_pkg_.a"
    let mutable ofile: string = ""
    let mutable out: [byte] = nil
    (ofile, out, err) = build_toolchain.gc(b, a, objpkg, icfg.bytes(), embedcfg, symabis, sfiles.length() > 0, pgo_profile, gofiles)
    if out.length() > 0 and (p.uses_cx() or p.uses_swig()) and not cfg::build_x {
        out = cx_type_sig_re.replace_all(out, "C." as [byte])
    }
    {
        let err = sh.report_cmd("", "", out, err)
        if err != nil {
            return err
        }
    }
    if ofile != objpkg {
        objects = objects.appending(ofile)
    }
    let goos_goarch = "_" + cfg::goos + "_" + cfg::goarch
    let goos = "_" + cfg::goos
    let goarch = "_" + cfg::goarch
    for file in p.package_public.h_files {
        let (name, ext) = file_ext_split(file)
        when {
            strings::has_suffix(name, goos_goarch) => {
                let targ = file[..<name.length() - goos_goarch.length()] + "_GOOS_GOARCH." + ext
                {
                    let err = sh.copy_file(objdir + targ, filepath::join(p.package_public.dir, file), 0o666, true)
                    if err != nil {
                        return err
                    }
                }
            }
            strings::has_suffix(name, goarch) => {
                let targ = file[..<name.length() - goarch.length()] + "_GOARCH." + ext
                {
                    let err = sh.copy_file(objdir + targ, filepath::join(p.package_public.dir, file), 0o666, true)
                    if err != nil {
                        return err
                    }
                }
            }
            strings::has_suffix(name, goos) => {
                let targ = file[..<name.length() - goos.length()] + "_GOOS." + ext
                {
                    let err = sh.copy_file(objdir + targ, filepath::join(p.package_public.dir, file), 0o666, true)
                    if err != nil {
                        return err
                    }
                }
            }
        }
    }
    {
        let err = b.compute_non_go_overlay(a, p, sh, objdir, [cfiles])
        if err != nil {
            return err
        }
    }
    for file in cfiles {
        let out = file[..<file.length() - ".c".length()] + ".o"
        {
            let err = build_toolchain.cc(b, a, objdir + out, file)
            if err != nil {
                return err
            }
        }
        objects = objects.appending(out)
    }
    if sfiles.length() > 0 {
        let (ofiles, err) = build_toolchain.asm(b, a, sfiles)
        if err != nil {
            return err
        }
        objects = objects.extend(ofiles)
    }
    if a.build_id_field != "" and cfg::build_toolchain_name == "gccgo" {
        when cfg::goos is {
            "aix" | "android" | "dragonfly" | "freebsd" | "illumos" | "linux" | "netbsd" | "openbsd" | "solaris" => {
                let (asmfile, mutable err) = b.gccgo_build_id_file(a)
                if err != nil {
                    return err
                }
                let mutable ofiles: [string] = nil
                (ofiles, err) = build_toolchain.asm(b, a, [asmfile])
                if err != nil {
                    return err
                }
                objects = objects.extend(ofiles)
            }
        }
    }
    objects = objects.extend(cx_objects)
    for syso in p.package_public.syso_files {
        let syso_path = filepath::join(p.package_public.dir, syso)
        if not cfg::build_n {
            {
                let err = check_linker_input_file(".syso", syso_path)
                if err != nil {
                    return err
                }
            }
        }
        objects = objects.appending(syso_path)
    }
    if objects.length() > 0 {
        {
            let err = build_toolchain.pack(b, a, objpkg, objects)
            if err != nil {
                return err
            }
        }
    }
    {
        let err = b.update_build_id(a, objpkg)
        if err != nil {
            return err
        }
    }
    a.built = objpkg
    return nil
}

let mutable cx_type_sig_re = lazyregexp::new("\\b_C2?(type|func|var|macro)_\\B")

function (mutable b: &Builder).check_directives(a: &Action) -> Error {
    let mutable msg: [byte] = nil
    let p = a.package
    let mutable seen: {string: token::Position} = nil
    for d in p.internal.build.directives {
        if strings::has_prefix(d.text, "//go:debug") {
            let (key, _, err) = load::parse_go_debug(d.text)
            if err != nil and err != load::err_not_go_debug {
                msg = fmt::appendf(msg, "%s: invalid //go:debug: %v\n", d.pos, err)
                continue
            }
            {
                let (pos, ok) = seen[key]
                if ok {
                    msg = fmt::appendf(msg, "%s: repeated //go:debug for %v\n\t%s: previous //go:debug\n", d.pos, key, pos)
                    continue
                }
            }
            if seen == nil {
                seen = ({string: token::Position})::new()
            }
            seen[key] = d.pos
        }
    }
    if msg.length() > 0 {
        let err = errors::new("invalid directive")
        return b.shell(a).report_cmd("", "", msg, err)
    }
    return nil
}

function (b: &Builder).cache_objdir_file(a: &Action, c: cache::Cache, name: string) -> Error {
    let (mutable f, mutable err) = os::open(a.objdir + name)
    if err != nil {
        return err
    }
    defer f.close()
    (_, _, err) = c.put(cache::subkey(a.action_id, name), f)
    return err
}

function (b: &Builder).find_cached_objdir_file(a: &Action, c: cache::Cache, name: string) -> (string, Error) {
    let (file, _, err) = cache::get_file(c, cache::subkey(a.action_id, name))
    if err != nil {
        return ("", fmt::errorf("loading cached file %s: %w", name, err))
    }
    return (file, nil)
}

function (mutable b: &Builder).load_cached_objdir_file(a: &Action, c: cache::Cache, name: string) -> Error {
    let (cached, err) = b.find_cached_objdir_file(a, c, name)
    if err != nil {
        return err
    }
    return b.shell(a).copy_file(a.objdir + name, cached, 0o666, true)
}

function (mutable b: &Builder).cache_cx_hdr(a: &Action) {
    let c = cache::default()
    b.cache_objdir_file(a, c, "_cx_install.h")
}

function (mutable b: &Builder).load_cached_cx_hdr(a: &Action) -> Error {
    let c = cache::default()
    return b.load_cached_objdir_file(a, c, "_cx_install.h")
}

function (mutable b: &Builder).cache_src_files(a: &Action, srcfiles: [string]) {
    let c = cache::default()
    let mutable buf = bytes::Buffer {}
    for file in srcfiles {
        if not strings::has_prefix(file, a.objdir) {
            buf.write_string("./")
            buf.write_string(file)
            buf.write_string("\n")
            continue
        }
        let name = file[a.objdir.length()..]
        buf.write_string(name)
        buf.write_string("\n")
        {
            let err = b.cache_objdir_file(a, c, name)
            if err != nil {
                return
            }
        }
    }
    cache::put_bytes(c, cache::subkey(a.action_id, "srcfiles"), buf.bytes())
}

function (mutable b: &Builder).load_cached_vet(a: &Action, vet_deps: [&Action]) -> Error {
    let c = cache::default()
    let (list, _, err) = cache::get_bytes(c, cache::subkey(a.action_id, "srcfiles"))
    if err != nil {
        return fmt::errorf("reading srcfiles list: %w", err)
    }
    let mutable srcfiles: [string] = nil
    for name in strings::split_seq(list as string, "\n") {
        if name == "" {
            continue
        }
        if strings::has_prefix(name, "./") {
            srcfiles = srcfiles.appending(name[2..])
            continue
        }
        {
            let err = b.load_cached_objdir_file(a, c, name)
            if err != nil {
                return err
            }
        }
        srcfiles = srcfiles.appending(a.objdir + name)
    }
    build_vet_config(a, srcfiles, vet_deps)
    return nil
}

function (mutable b: &Builder).load_cached_compiled_go_files(mutable a: &Action) -> Error {
    let c = cache::default()
    let (list, _, err) = cache::get_bytes(c, cache::subkey(a.action_id, "srcfiles"))
    if err != nil {
        return fmt::errorf("reading srcfiles list: %w", err)
    }
    let mutable gofiles: [string] = nil
    for name in strings::split_seq(list as string, "\n") {
        if name == "" {
            continue
        } else if not strings::has_suffix(name, ".go") and not strings::has_suffix(name, ".x") {
            continue
        }
        if strings::has_prefix(name, "./") {
            gofiles = gofiles.appending(name["./".length()..])
            continue
        }
        let (file, err) = b.find_cached_objdir_file(a, c, name)
        if err != nil {
            return fmt::errorf("finding %s: %w", name, err)
        }
        gofiles = gofiles.appending(file)
    }
    a.package.package_public.compiled_go_files = gofiles
    return nil
}

// VetConfig is the configuration passed to vet describing a single package.
struct VetConfig {
    export id: string `json:"ID"`,
    export compiler: string `json:"Compiler"`,
    export dir: string `json:"Dir"`,
    export import_path: string `json:"ImportPath"`,
    export go_files: [string] `json:"GoFiles"`,
    export non_go_files: [string] `json:"NonGoFiles"`,
    export ignored_files: [string] `json:"IgnoredFiles"`,
    export module: &analysis::Module `json:"Module"`,
    export import_map: {string: string} `json:"ImportMap"`,
    export package_file: {string: string} `json:"PackageFile"`,
    export standard: {string: boolean} `json:"Standard"`,
    export package_vetx: {string: string} `json:"PackageVetx"`,
    export vetx_only: boolean `json:"VetxOnly"`,
    export vetx_output: string `json:"VetxOutput"`,
    export stdout: string `json:"Stdout"`,
    export go_version: string `json:"GoVersion"`,
    export fix_archive: string `json:"FixArchive"`,
    export succeed_on_typecheck_failure: boolean `json:"SucceedOnTypecheckFailure"`,
}

// analysis_module_from_module_public converts a modinfo.ModulePublic to a analysis.Module.
function analysis_module_from_module_public(m: &modinfo::ModulePublic) -> &analysis::Module {
    if m == nil {
        return nil
    }
    let mutable vm = &analysis::Module {
        path: m.path,
        version: m.version,
        replace: analysis_module_from_module_public(m.replace),
        time: m.time,
        main: m.main,
        indirect: m.indirect,
        dir: m.dir,
        go_mod: m.go_mod,
        go_version: m.go_version,
    }
    if m.error != nil {
        vm.error = &analysis::ModuleError { err: m.error.err }
    }
    return vm
}

function build_vet_config(mutable a: &Action, srcfiles: [string], vet_deps: [&Action]) {
    let mutable gofiles: [string] = nil
    let mutable nongofiles: [string] = nil
    for name in srcfiles {
        if strings::has_suffix(name, ".go") {
            gofiles = gofiles.appending(name)
        } else {
            nongofiles = nongofiles.appending(name)
        }
    }
    let ignored = str::string_list(a.package.package_public.ignored_go_files, a.package.package_public.ignored_other_files)
    let mutable vcfg = &VetConfig {
        id: a.package.package_public.import_path,
        compiler: cfg::build_toolchain_name,
        dir: a.package.package_public.dir,
        go_files: actual_files(mk_abs_files(a.package.package_public.dir, gofiles)),
        non_go_files: actual_files(mk_abs_files(a.package.package_public.dir, nongofiles)),
        ignored_files: actual_files(mk_abs_files(a.package.package_public.dir, ignored)),
        import_path: a.package.package_public.import_path,
        import_map: ({string: string})::new(),
        package_file: ({string: string})::new(),
        standard: ({string: boolean})::new(),
    }
    vcfg.go_version = "go" + gover::local()
    if a.package.package_public.module != nil {
        let mutable v = a.package.package_public.module.go_version
        if v == "" {
            v = gover::DEFAULT_GO_MOD_VERSION
        }
        vcfg.go_version = "go" + v
        vcfg.module = analysis_module_from_module_public(a.package.package_public.module)
    }
    a.vet_cfg = vcfg
    for (i, raw) in a.package.internal.raw_imports {
        let final = a.package.package_public.imports[i]
        vcfg.import_map[raw] = final
    }
    let mutable vcfg_mapped = ({string: boolean})::new()
    for p in vcfg.import_map.values() {
        vcfg_mapped[p] = true
    }
    for a1 in vet_deps {
        let p1 = a1.package
        if p1 == nil or p1.package_public.import_path == "" or p1 == a.package {
            continue
        }
        if not vcfg_mapped[p1.package_public.import_path] {
            vcfg.import_map[p1.package_public.import_path] = p1.package_public.import_path
        }
        if a1.built != "" {
            vcfg.package_file[p1.package_public.import_path] = a1.built
        }
        if p1.package_public.standard {
            vcfg.standard[p1.package_public.import_path] = true
        }
    }
}

// vet_tool is the path to the effective vet or fix tool binary.
// The user may specify a non-default value using -{vet,fix}tool.
// The caller is expected to set it (if needed) before executing any vet actions.
export let mutable vet_tool: string

// vet_flags are the default flags to pass to vet.
// The caller is expected to set them before executing any vet actions.
export let mutable vet_flags: [string]

// vet_handle_stdout determines how the stdout output of each vet tool
// invocation should be handled. The default behavior is to copy it to
// the go command's stdout, atomically.
export let vet_handle_stdout = copy_to_stdout

// vet_explicit records whether the vet flags (which may include
// -{vet,fix}tool) were set explicitly on the command line.
export let mutable vet_explicit: boolean

function (mutable b: &Builder).vet(ctx: context::Context, mutable a: &Action) -> Error {
    a.failed = nil
    if a.deps[0].failed != nil {
        return nil
    }
    let mutable vcfg = a.deps[0].vet_cfg
    if vcfg == nil {
        return fmt::errorf("vet config not found")
    }
    if vcfg.go_files.length() == 0 {
        return nil
    }
    let mutable sh = b.shell(a)
    vcfg.vetx_only = a.vetx_only
    vcfg.vetx_output = a.objdir + "vet.out"
    vcfg.stdout = a.objdir + "vet.stdout"
    if a.need_fix {
        vcfg.fix_archive = a.objdir + "vet.fix.zip"
    }
    vcfg.package_vetx = ({string: string})::new()
    let mutable h = cache::new_hash("vet " + a.package.package_public.import_path)
    fmt::fprintf(h, "vet %q\n", b.tool_id("vet"))
    fmt::fprintf(h, "vetxonly %v\n", vcfg.vetx_only)
    let mutable vet_flags_1 = vet_flags
    if a.package.package_public.goroot and not vet_explicit and vet_tool == base::tool("vet") {
        vet_flags_1 = ["-unsafeptr=false"]
        if cfg::cmd_name == "test" {
            vet_flags_1 = vet_flags_1.appending("-unreachable=false")
        }
    }
    fmt::fprintf(h, "vetflags %q\n", vet_flags_1)
    fmt::fprintf(h, "pkg %q\n", a.deps[0].action_id)
    for a1 in a.deps {
        if a1.mode == "vet" and a1.built != "" {
            fmt::fprintf(h, "vetout %q %s\n", a1.package.package_public.import_path, b.file_hash(a1.built))
            vcfg.package_vetx[a1.package.package_public.import_path] = a1.built
        }
    }
    let id = h.sum() as cache::ActionID
    let stdout_key = cache::subkey(id, "stdout")
    let fix_archive_key = cache::subkey(id, "fix.zip")
    if not cfg::build_a {
        let c = cache::default()
        let mutable vetx_file: string = ""
        let mutable fix_archive: string = ""
        let mutable stdout: io::Reader = bytes::new_reader(nil)
        let mutable err: Error = nil
        (vetx_file, _, err) = cache::get_file(c, id)
        if err != nil {
            jump 'cachemiss
        }
        if a.need_fix {
            let (file, _, err) = cache::get_file(c, fix_archive_key)
            if err != nil {
                jump 'cachemiss
            }
            fix_archive = file
        }
        {
            let (file, _, err) = cache::get_file(c, stdout_key)
            if err == nil {
                let (mutable f, err) = os::open(file)
                if err != nil {
                    jump 'cachemiss
                }
                defer f.close()
                stdout = f
            }
        }
        a.built = vetx_file
        a.fix_archive = fix_archive
        {
            let err = vet_handle_stdout(stdout)
            if err != nil {
                return err
            }
        }
        return nil
    }
    label 'cachemiss:
    let (mutable js, err) = json::marshal_indent(vcfg, "", "\t")
    if err != nil {
        return fmt::errorf("internal error marshaling vet config: %v", err)
    }
    js = js.appending('\n')
    {
        let err = sh.write_file(a.objdir + "vet.cfg", js)
        if err != nil {
            return err
        }
    }
    let mutable env = b.c_compiler_env()
    if cfg::build_toolchain_name == "gccgo" {
        env = env.appending("GCCGO=" + build_toolchain.compiler())
    }
    let p = a.package
    let tool = vet_tool
    if tool == "" {
        panic("VetTool unset")
    }
    {
        let err = sh.run(p.package_public.dir, p.package_public.import_path, env, cfg::build_toolexec, tool, vet_flags_1, a.objdir + "vet.cfg")
        if err != nil {
            return err
        }
    }
    {
        let (mutable f, err) = os::open(vcfg.vetx_output)
        if err == nil {
            defer f.close()
            a.built = vcfg.vetx_output
            cache::default().put(id, f)
        }
    }
    if a.need_fix {
        {
            let (mutable f, err) = os::open(vcfg.fix_archive)
            if err == nil {
                defer f.close()
                a.fix_archive = vcfg.fix_archive
                cache::default().put(fix_archive_key, f)
            }
        }
    }
    {
        let (mutable f, err) = os::open(vcfg.stdout)
        if err == nil {
            defer f.close()
            {
                let err = vet_handle_stdout(f)
                if err != nil {
                    return err
                }
            }
            f.seek(0, io::SEEK_START)
            cache::default().put(stdout_key, f)
        }
    }
    return nil
}

let mutable stdout_mu: sync::Mutex

// copy_to_stdout copies the stream to stdout while holding the lock.
function copy_to_stdout(r: io::Reader) -> Error {
    stdout_mu.lock()
    defer stdout_mu.unlock()
    {
        let (_, err) = io::copy(os::stdout, r)
        if err != nil {
            return fmt::errorf("copying vet tool stdout: %w", err)
        }
    }
    return nil
}

// Builder.link_action_id computes the action ID for a link action.
function (mutable b: &Builder).link_action_id(a: &Action) -> cache::ActionID {
    let p = a.package
    let mutable h = cache::new_hash("link " + p.package_public.import_path)
    fmt::fprintf(h, "link\n")
    fmt::fprintf(h, "buildmode %s goos %s goarch %s\n", cfg::build_buildmode, cfg::goos, cfg::goarch)
    fmt::fprintf(h, "import %q\n", p.package_public.import_path)
    fmt::fprintf(h, "omitdebug %v standard %v local %v prefix %q\n", p.internal.omit_debug, p.package_public.standard, p.internal.local, p.internal.local_prefix)
    fmt::fprintf(h, "defaultgodebug %q\n", p.package_public.default_godebug)
    if cfg::build_trimpath {
        fmt::fprintln(h, "trimpath")
    }
    b.print_linker_config(h, p)
    for a1 in a.deps {
        let p1 = a1.package
        if p1 != nil {
            if a1.built != "" or a1.build_id_field != "" {
                let mutable build_id = a1.build_id_field
                if build_id == "" {
                    build_id = b.build_id(a1.built)
                }
                fmt::fprintf(h, "packagefile %s=%s\n", p1.package_public.import_path, content_id(build_id))
            }
            if p1.package_public.name == "main" {
                fmt::fprintf(h, "packagemain %s\n", a1.build_id_field)
            }
            if p1.package_public.shlib != "" {
                fmt::fprintf(h, "packageshlib %s=%s\n", p1.package_public.import_path, content_id(b.build_id(p1.package_public.shlib)))
            }
        }
    }
    return h.sum()
}

// Builder.print_linker_config prints the linker config into the hash h,
// as part of the computation of a linker-related action ID.
function (mutable b: &Builder).print_linker_config(h: io::Writer, p: &load::Package) {
    when cfg::build_toolchain_name is {
        "gc" => {
            fmt::fprintf(h, "link %s %q %s\n", b.tool_id("link"), forced_ldflags, ld_buildmode)
            if p != nil {
                fmt::fprintf(h, "linkflags %q\n", p.internal.ldflags)
            }
            let (key, val, _) = cfg::get_arch_env()
            fmt::fprintf(h, "%s=%s\n", key, val)
            if cfg::clean_goexperiment != "" {
                fmt::fprintf(h, "GOEXPERIMENT=%q\n", cfg::clean_goexperiment)
            }
            let mutable goroot_final = cfg::goroot
            if cfg::build_trimpath {
                goroot_final = ""
            }
            fmt::fprintf(h, "GOROOT=%s\n", goroot_final)
            fmt::fprintf(h, "GO_EXTLINK_ENABLED=%s\n", cfg::getenv("GO_EXTLINK_ENABLED"))
        }
        "gccgo" => {
            let (id, _, err) = b.gcc_tool_id(build_toolchain.linker(), "go")
            if err != nil {
                base::fatalf("%v", err)
            }
            fmt::fprintf(h, "link %s %s\n", id, ld_buildmode)
        }
        _ => {
            base::fatalf("linkActionID: unknown toolchain %q", cfg::build_toolchain_name)
        }
    }
}

// Builder.link is the action for linking a single command.
// Note that any new influence on this logic must be reported in b.linkActionID above as well.
function (mutable b: &Builder).link(ctx: context::Context, mutable a: &Action) -> Error {
    if b.use_cache(a, b.link_action_id(a), a.package.package_public.target, not b.is_cmd_list) or b.is_cmd_list {
        return nil
    }
    defer b.flush_output(a)
    let mutable sh = b.shell(a)
    {
        let err = sh.mkdir(a.objdir)
        if err != nil {
            return err
        }
    }
    let importcfg = a.objdir + "importcfg.link"
    {
        let err = b.write_link_importcfg(a, importcfg)
        if err != nil {
            return err
        }
    }
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    let (dir, _) = filepath::split(a.target)
    if dir != "" {
        {
            let err = sh.mkdir(dir)
            if err != nil {
                return err
            }
        }
    }
    {
        let err = build_toolchain.ld(b, a, a.target, importcfg, a.deps[0].built)
        if err != nil {
            return err
        }
    }
    {
        let err = b.update_build_id(a, a.target)
        if err != nil {
            return err
        }
    }
    a.built = a.target
    return nil
}

function (mutable b: &Builder).write_link_importcfg(mutable a: &Action, file: string) -> Error {
    let mutable icfg = bytes::Buffer {}
    for a1 in a.deps {
        let p1 = a1.package
        if p1 == nil {
            continue
        }
        fmt::fprintf(&icfg, "packagefile %s=%s\n", p1.package_public.import_path, a1.built)
        if p1.package_public.shlib != "" {
            fmt::fprintf(&icfg, "packageshlib %s=%s\n", p1.package_public.import_path, p1.package_public.shlib)
        }
    }
    let mutable info = ""
    if a.package.internal.build_info != nil {
        info = a.package.internal.build_info.string()
    }
    fmt::fprintf(&icfg, "modinfo %q\n", modload::mod_info_data(info))
    return b.shell(a).write_file(file, icfg.bytes())
}

// Builder.pkgconfig_cmd returns a pkg-config binary name
// defaultPkgConfig is defined in zdefaultcc.go, written by cmd/dist.
export function (b: &Builder).pkgconfig_cmd() -> string {
    return env_list("PKG_CONFIG", cfg::DEFAULT_PKG_CONFIG)[0]
}

// split_pkg_config_output parses the pkg-config output into a slice of flags.
// This implements the shell quoting semantics described in
// https://pubs.opengroup.org/onlinepubs/9699919799/utilities/V3_chap02.html#tag_18_02,
// except that it does not support parameter or arithmetic expansion or command
// substitution and hard-codes the <blank> delimiters instead of reading them
// from LC_LOCALE.
function split_pkg_config_output(out: [byte]) -> ([string], Error) {
    if out.length() == 0 {
        return (nil, nil)
    }
    let mutable flags: [string] = nil
    let mutable flag = ([byte])::with_capacity(out.length())
    let mutable did_quote = false
    let mutable escaped = false
    let mutable quote = 0 as byte
    for c in out {
        if escaped {
            if quote == '"' {
                when c is {
                    '$' | '`' | '"' | '\\' | '\n' => {
                    }
                    _ => {
                        flag = flag.appending_all(['\\', c])
                        escaped = false
                        continue
                    }
                }
            }
            if c == '\n' {
            } else {
                flag = flag.appending(c)
            }
            escaped = false
            continue
        }
        if quote != 0 and c == quote {
            quote = 0
            continue
        }
        when quote is {
            '\'' => {
                flag = flag.appending(c)
                continue
            }
            '"' => {
                when c is {
                    '`' | '$' | '\\' => {
                    }
                    _ => {
                        flag = flag.appending(c)
                        continue
                    }
                }
            }
        }
        when c is {
            '|' | '&' | ';' | '<' | '>' | '(' | ')' | '$' | '`' => {
                return (nil, fmt::errorf("unexpected shell character %q in pkgconf output", c))
            }
            '\\' => {
                escaped = true
                continue
            }
            '"' | '\'' => {
                quote = c
                did_quote = true
                continue
            }
            ' ' | '\t' | '\n' => {
                if flag.length() > 0 or did_quote {
                    flags = flags.appending(flag as string)
                }
                (flag, did_quote) = (flag[..<0], false)
                continue
            }
        }
        flag = flag.appending(c)
    }
    if quote != 0 {
        return (nil, errors::new("unterminated quoted string in pkgconf output"))
    }
    if escaped {
        return (nil, errors::new("broken character escaping in pkgconf output"))
    }
    if flag.length() > 0 or did_quote {
        flags = flags.appending(flag as string)
    }
    return (flags, nil)
}

// Calls pkg-config if needed and returns the cflags/ldflags needed to build a's package.
function (mutable b: &Builder).get_pkg_config_flags(a: &Action, p: &load::Package) -> ([string], [string], Error) {
    let mutable cflags: [string] = nil
    let mutable ldflags: [string] = nil
    let mutable err: Error = nil
    let mutable sh = b.shell(a)
    {
        let pcargs = p.package_public.cx_pkg_config
        if pcargs.length() > 0 {
            let mutable pcflags: [string] = nil
            let mutable pkgs: [string] = nil
            for pcarg in pcargs {
                if pcarg == "--" {
                } else if strings::has_prefix(pcarg, "--") {
                    pcflags = pcflags.appending(pcarg)
                } else {
                    pkgs = pkgs.appending(pcarg)
                }
            }
            for pkg in pkgs {
                if not valid_pkg_config_name(pkg) {
                    return (nil, nil, fmt::errorf("invalid pkg-config package name: %s", pkg))
                }
            }
            {
                let err = check_pkg_config_flags("", "pkg-config", pcflags)
                if err != nil {
                    return (nil, nil, err)
                }
            }
            let mutable out: [byte] = nil
            (out, err) = sh.run_out(p.package_public.dir, nil, b.pkgconfig_cmd(), "--cflags", pcflags, "--", pkgs)
            if err != nil {
                let desc = b.pkgconfig_cmd() + " --cflags " + strings::join(pcflags, " ") + " -- " + strings::join(pkgs, " ")
                return (nil, nil, sh.report_cmd(desc, "", out, err))
            }
            if out.length() > 0 {
                (cflags, err) = split_pkg_config_output(bytes::trim_space(out))
                if err != nil {
                    return (nil, nil, err)
                }
                {
                    let err = check_compiler_flags("CFLAGS", "pkg-config --cflags", cflags)
                    if err != nil {
                        return (nil, nil, err)
                    }
                }
            }
            (out, err) = sh.run_out(p.package_public.dir, nil, b.pkgconfig_cmd(), "--libs", pcflags, "--", pkgs)
            if err != nil {
                let desc = b.pkgconfig_cmd() + " --libs " + strings::join(pcflags, " ") + " -- " + strings::join(pkgs, " ")
                return (nil, nil, sh.report_cmd(desc, "", out, err))
            }
            if out.length() > 0 {
                (ldflags, err) = split_pkg_config_output(bytes::trim_space(out))
                if err != nil {
                    return (nil, nil, err)
                }
                {
                    let err = check_linker_flags("LDFLAGS", "pkg-config --libs", ldflags)
                    if err != nil {
                        return (nil, nil, err)
                    }
                }
            }
        }
    }
    return (cflags, ldflags, err)
}

function (mutable b: &Builder).install_shlibname(ctx: context::Context, a: &Action) -> Error {
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    let mutable sh = b.shell(a)
    let a1 = a.deps[0]
    if not cfg::build_n {
        {
            let err = sh.mkdir(filepath::dir(a.target))
            if err != nil {
                return err
            }
        }
    }
    return sh.write_file(a.target, (filepath::base(a1.target) + "\n") as [byte])
}

function (mutable b: &Builder).link_shared_action_id(a: &Action) -> cache::ActionID {
    let mutable h = cache::new_hash("linkShared")
    fmt::fprintf(h, "linkShared\n")
    fmt::fprintf(h, "goos %s goarch %s\n", cfg::goos, cfg::goarch)
    b.print_linker_config(h, nil)
    for a1 in a.deps {
        let p1 = a1.package
        if a1.built == "" {
            continue
        }
        if p1 != nil {
            fmt::fprintf(h, "packagefile %s=%s\n", p1.package_public.import_path, content_id(b.build_id(a1.built)))
            if p1.package_public.shlib != "" {
                fmt::fprintf(h, "packageshlib %s=%s\n", p1.package_public.import_path, content_id(b.build_id(p1.package_public.shlib)))
            }
        }
    }
    for a1 in a.deps[0].deps {
        let p1 = a1.package
        fmt::fprintf(h, "top %s=%s\n", p1.package_public.import_path, content_id(b.build_id(a1.built)))
    }
    return h.sum()
}

function (mutable b: &Builder).link_shared(ctx: context::Context, mutable a: &Action) -> Error {
    if b.use_cache(a, b.link_shared_action_id(a), a.target, not b.is_cmd_list) or b.is_cmd_list {
        return nil
    }
    defer b.flush_output(a)
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    {
        let err = b.shell(a).mkdir(a.objdir)
        if err != nil {
            return err
        }
    }
    let importcfg = a.objdir + "importcfg.link"
    {
        let err = b.write_link_importcfg(a, importcfg)
        if err != nil {
            return err
        }
    }
    a.built = a.target
    return build_toolchain.ld_shared(b, a, a.deps[0].deps, a.target, importcfg, a.deps)
}

// build_install_func is the action for installing a single package or executable.
export function build_install_func(mutable b: &Builder, ctx: context::Context, mutable a: &Action) -> (mutable err: Error) {
    defer function() {
        if err != nil {
            let mutable sep = ""
            let mutable path = ""
            if a.package != nil {
                (sep, path) = (" ", a.package.package_public.import_path)
            }
            err = fmt::errorf("go %s%s%s: %v", cfg::cmd_name, sep, path, err)
        }
    }()
    let mutable sh = b.shell(a)
    let a1 = a.deps[0]
    a.build_id_field = a1.build_id_field
    if a.json != nil {
        a.json.build_id = a.build_id_field
    }
    if a1.built == a.target {
        a.built = a.target
        if not a.buggy_install {
            b.cleanup(a1)
        }
        if not a.buggy_install and not b.is_cmd_list {
            if cfg::build_n {
                sh.show_cmd("", "touch %s", a.target)
            } else {
                {
                    let err = allow_install(a)
                    if err == nil {
                        let now = time::now()
                        os::chtimes(a.target, now, now)
                    }
                }
            }
        }
        return nil
    }
    if b.is_cmd_list {
        a.built = a1.built
        return nil
    }
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    {
        let err = sh.mkdir(a.objdir)
        if err != nil {
            return err
        }
    }
    let mutable perm = 0o666 as fs::FileMode
    if a1.mode == "link" {
        when cfg::build_buildmode is {
            "c-archive" | "c-shared" | "plugin" => {
            }
            _ => {
                perm = 0o777
            }
        }
    }
    let (dir, _) = filepath::split(a.target)
    if dir != "" {
        {
            let err = sh.mkdir(dir)
            if err != nil {
                return err
            }
        }
    }
    if not a.buggy_install {
        defer b.cleanup(a1)
    }
    return sh.move_or_copy_file(a.target, a1.built, perm, false)
}

// allow_install returns a non-nil error if this invocation of the go command is
// allowed to install a.Target.
// The build of cmd/go running under its own test is forbidden from installing
// to its original GOROOT. The var is exported so it can be set by TestMain.
export let allow_install = function(_: &Action) -> Error {
    return nil
}

// Builder.cleanup removes a's object dir to keep the amount of
// on-disk garbage down in a large build. On an operating system
// with aggressive buffering, cleaning incrementally like
// this keeps the intermediate objects from hitting the disk.
function (mutable b: &Builder).cleanup(a: &Action) {
    if not cfg::build_work {
        b.shell(a).remove_all(a.objdir)
    }
}

// Install the cx export header file, if there is one.
function (mutable b: &Builder).install_header(ctx: context::Context, a: &Action) -> Error {
    let mutable sh = b.shell(a)
    let src = a.objdir + "_cx_install.h"
    {
        let (_, err) = os::stat(src)
        if os::is_not_exist(err) {
            if cfg::build_x {
                sh.show_cmd("", "# %s not created", src)
            }
            return nil
        }
    }
    {
        let err = allow_install(a)
        if err != nil {
            return err
        }
    }
    let (dir, _) = filepath::split(a.target)
    if dir != "" {
        {
            let err = sh.mkdir(dir)
            if err != nil {
                return err
            }
        }
    }
    return sh.move_or_copy_file(a.target, src, 0o666, true)
}

// Builder.cover runs, in effect,
// go tool cover -pkgcfg=<config file> -mode=b.coverMode -var="varName" -o <outfiles> <infiles>
// Return value is an updated output files list; in addition to the
// regular outputs (instrumented source files) the cover tool also
// writes a separate file (appearing first in the list of outputs)
// that will contain coverage counters and meta-data.
function (mutable b: &Builder).cover(a: &Action, infiles: [string], mutable outfiles: [string], var_name: string, mode: string) -> ([string], Error) {
    let pkgcfg = a.objdir + "pkgcfg.txt"
    let covoutputs = a.objdir + "coveroutfiles.txt"
    let odir = filepath::dir(outfiles[0])
    let cv = filepath::join(odir, "covervars.go")
    outfiles = ([string]) { cv }.extend(outfiles)
    {
        let err = b.write_cover_pkg_inputs(a, pkgcfg, covoutputs, outfiles)
        if err != nil {
            return (nil, err)
        }
    }
    let mutable args = [
        base::tool("cover"), "-pkgcfg", pkgcfg, "-mode", mode, "-var", var_name, "-outfilelist",
        covoutputs
    ]
    args = args.extend(infiles)
    {
        let err = b.shell(a).run(a.objdir, "", nil, cfg::build_toolexec, args)
        if err != nil {
            return (nil, err)
        }
    }
    return (outfiles, nil)
}

function (mutable b: &Builder).write_cover_pkg_inputs(a: &Action, pconfigfile: string, covoutputsfile: string, outfiles: [string]) -> Error {
    let mutable sh = b.shell(a)
    let mutable p = a.package
    p.internal.cover.cfg = a.objdir + "coveragecfg"
    let mutable pcfg = covcmd::CoverPkgConfig {
        pkg_path: p.package_public.import_path,
        pkg_name: p.package_public.name,
        granularity: "perblock",
        out_config: p.internal.cover.cfg,
        local: p.internal.local,
    }
    {
        let (ca, ok) = try_as<&CoverActor>(a.actor)
        if ok and ca.cov_meta_file_name != "" {
            pcfg.emit_meta_file = a.objdir + ca.cov_meta_file_name
        }
    }
    if a.package.package_public.module != nil {
        pcfg.module_path = a.package.package_public.module.path
    }
    let (mutable data, err) = json::marshal(pcfg)
    if err != nil {
        return err
    }
    data = data.appending('\n')
    {
        let err = sh.write_file(pconfigfile, data)
        if err != nil {
            return err
        }
    }
    let mutable sb = strings::Builder {}
    for i in 0..<outfiles.length() {
        fmt::fprintf(&sb, "%s\n", outfiles[i])
    }
    return sh.write_file(covoutputsfile, sb.string() as [byte])
}

let object_magic: [[byte]] = [
    ['!', '<', 'a', 'r', 'c', 'h', '>', '\n'], ['<', 'b', 'i', 'g', 'a', 'f', '>', '\n'],
    ['\x7F', 'E', 'L', 'F'], [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF],
    [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE], [0x4d, 0x5a, 0x90, 0x00, 0x03, 0x00],
    [0x4d, 0x5a, 0x78, 0x00, 0x01, 0x00], [0x00, 0x00, 0x01, 0xEB], [0x00, 0x00, 0x8a, 0x97],
    [0x00, 0x00, 0x06, 0x47], [0x00, 0x61, 0x73, 0x6D], [0x01, 0xDF], [0x01, 0xF7]
]

function is_object(s: string) -> boolean {
    let (mutable f, err) = os::open(s)
    if err != nil {
        return false
    }
    defer f.close()
    let buf = ([byte])::with_length(64)
    io::read_full(f, buf)
    for magic in object_magic {
        if bytes::has_prefix(buf, magic) {
            return true
        }
    }
    return false
}

// Builder.c_compiler_env returns environment variables to set when running the
// C compiler. This is needed to disable escape codes in clang error
// messages that confuse tools like cx.
function (b: &Builder).c_compiler_env() -> [string] {
    return ["TERM=dumb"]
}

// mk_abs returns an absolute path corresponding to
// evaluating f in the directory dir.
// We always pass absolute paths of source files so that
// the error messages will include the full path to a file
// in need of attention.
function mk_abs(dir: string, f: string) -> string {
    if filepath::is_abs(f) or strings::has_prefix(f, "$WORK") {
        return f
    }
    return filepath::join(dir, f)
}

interface Toolchain {
    private function gc(b: &Builder, a: &Action, archive: string, importcfg: [byte], embedcfg: [byte], symabis: string, asmhdr: boolean, pgo_profile: string, gofiles: [string]) -> (string, [byte], Error)
    private function cc(b: &Builder, a: &Action, ofile: string, cfile: string) -> Error
    private function asm(b: &Builder, a: &Action, sfiles: [string]) -> ([string], Error)
    private function symabis(b: &Builder, a: &Action, sfiles: [string]) -> (string, Error)
    private function pack(b: &Builder, a: &Action, afile: string, ofiles: [string]) -> Error
    private function ld(b: &Builder, root: &Action, target_path: string, importcfg: string, mainpkg: string) -> Error
    private function ld_shared(b: &Builder, root: &Action, toplevelactions: [&Action], target_path: string, importcfg: string, allactions: [&Action]) -> Error
    private function compiler() -> string
    private function linker() -> string
}

struct NoToolchain {}

function no_compiler() -> Error {
    log::fatalf("unknown compiler %q", cfg::build_context.compiler)
    return nil
}

function (NoToolchain).compiler() -> string {
    no_compiler()
    return ""
}

function (NoToolchain).linker() -> string {
    no_compiler()
    return ""
}

function (NoToolchain).gc(b: &Builder, a: &Action, archive: string, importcfg: [byte], embedcfg: [byte], symabis: string, asmhdr: boolean, pgo_profile: string, gofiles: [string]) -> (string, [byte], Error) {
    return ("", nil, no_compiler())
}

function (NoToolchain).asm(b: &Builder, a: &Action, sfiles: [string]) -> ([string], Error) {
    return (nil, no_compiler())
}

function (NoToolchain).symabis(b: &Builder, a: &Action, sfiles: [string]) -> (string, Error) {
    return ("", no_compiler())
}

function (NoToolchain).pack(b: &Builder, a: &Action, afile: string, ofiles: [string]) -> Error {
    return no_compiler()
}

function (NoToolchain).ld(b: &Builder, root: &Action, target_path: string, importcfg: string, mainpkg: string) -> Error {
    return no_compiler()
}

function (NoToolchain).ld_shared(b: &Builder, root: &Action, toplevelactions: [&Action], target_path: string, importcfg: string, allactions: [&Action]) -> Error {
    return no_compiler()
}

function (NoToolchain).cc(b: &Builder, a: &Action, ofile: string, cfile: string) -> Error {
    return no_compiler()
}

// Builder.gcc runs the gcc C compiler to create an object from a single C file.
function (mutable b: &Builder).gcc(a: &Action, workdir: string, out: string, flags: [string], cfile: string) -> Error {
    let p = a.package
    return b.ccompile(a, out, flags, cfile, b.gcc_cmd(p.package_public.dir, workdir))
}

// Builder.gas runs the gcc c compiler to create an object file from a single C assembly file.
function (mutable b: &Builder).gas(a: &Action, workdir: string, out: string, flags: [string], sfile: string) -> Error {
    let p = a.package
    let (data, err) = os::read_file(filepath::join(p.package_public.dir, sfile))
    if err == nil {
        if bytes::has_prefix(data, "TEXT" as [byte]) or bytes::contains(data, "\nTEXT" as [byte]) or bytes::has_prefix(data, "DATA" as [byte]) or bytes::contains(data, "\nDATA" as [byte]) or bytes::has_prefix(data, "GLOBL" as [byte]) or bytes::contains(data, "\nGLOBL" as [byte]) {
            return fmt::errorf("package using cx has Go assembly file %s", sfile)
        }
    }
    return b.ccompile(a, out, flags, sfile, b.gcc_cmd(p.package_public.dir, workdir))
}

// Builder.gxx runs the g++ C++ compiler to create an object from a single C++ file.
function (mutable b: &Builder).gxx(a: &Action, workdir: string, out: string, flags: [string], cxxfile: string) -> Error {
    let p = a.package
    return b.ccompile(a, out, flags, cxxfile, b.gxx_cmd(p.package_public.dir, workdir))
}

// Builder.gfortran runs the gfortran Fortran compiler to create an object from a single Fortran file.
function (mutable b: &Builder).gfortran(a: &Action, workdir: string, out: string, flags: [string], ffile: string) -> Error {
    let p = a.package
    return b.ccompile(a, out, flags, ffile, b.gfortran_cmd(p.package_public.dir, workdir))
}

// Builder.ccompile runs the given C or C++ compiler and creates an object from a single source file.
function (mutable b: &Builder).ccompile(a: &Action, mutable outfile: string, mutable flags: [string], mutable file: string, compiler: [string]) -> Error {
    let p = a.package
    let mutable sh = b.shell(a)
    file = mk_abs(p.package_public.dir, file)
    outfile = mk_abs(p.package_public.dir, outfile)
    flags = slices::clip(flags)
    if b.gcc_supports_flag(compiler, "-fdebug-prefix-map=a=b") {
        if cfg::build_trimpath or p.package_public.goroot {
            let mutable prefix_map_flag = "-fdebug-prefix-map"
            if b.gcc_supports_flag(compiler, "-ffile-prefix-map=a=b") {
                prefix_map_flag = "-ffile-prefix-map"
            }
            let mutable from: string = ""
            let mutable to_path: string = ""
            {
                let m = p.package_public.module
                if m == nil {
                    if p.package_public.root == "" {
                        from = p.package_public.dir
                        to_path = p.package_public.import_path
                    } else if p.package_public.goroot {
                        from = p.package_public.root
                        to_path = "GOROOT"
                    } else {
                        from = p.package_public.root
                        to_path = "GOPATH"
                    }
                } else if m.dir == "" {
                    from = b.get_vendor_dir()
                    to_path = "vendor"
                } else {
                    from = m.dir
                    to_path = m.path
                    if m.version != "" {
                        to_path += "@" + m.version
                    }
                }
            }
            let mutable to: string = ""
            if cfg::build_context.goos == "windows" {
                to = filepath::join("\\\\_\\_", to_path)
            } else {
                to = filepath::join("/_", to_path)
            }
            flags = slices::clip(flags).appending(prefix_map_flag + "=" + from + "=" + to)
        }
    }
    if b.gcc_supports_flag(compiler, "-frandom-seed=1") {
        flags = flags.appending("-frandom-seed=" + buildid::hash_to_string(a.action_id))
    }
    let mutable overlay_path = file
    {
        let (p, ok) = a.non_go_overlay[overlay_path]
        if ok {
            overlay_path = p
        }
    }
    let (mutable output, mutable err) = sh.run_out(filepath::dir(overlay_path), b.c_compiler_env(), compiler, flags, "-o", outfile, "-c", filepath::base(overlay_path))
    if bytes::contains(output, "DWARF2 only supports one section per compilation unit" as [byte]) {
        let mutable new_flags = ([string])::with_capacity(flags.length())
        for f in flags {
            if not strings::has_prefix(f, "-g") {
                new_flags = new_flags.appending(f)
            }
        }
        if new_flags.length() < flags.length() {
            return b.ccompile(a, outfile, new_flags, file, compiler)
        }
    }
    if output.length() > 0 and err == nil and os::getenv("GO_BUILDER_NAME") != "" {
        output = output.extend("C compiler warning promoted to error on Go builders\n")
        err = errors::new("warning promoted to error")
    }
    return sh.report_cmd("", "", output, err)
}

// Builder.gccld runs the gcc linker to create an executable from a set of object files.
function (mutable b: &Builder).gccld(a: &Action, objdir: string, outfile: string, flags: [string], objs: [string]) -> Error {
    let p = a.package
    let mutable sh = b.shell(a)
    let mutable cmd: [string] = nil
    if p.package_public.cxx_files.length() > 0 or p.package_public.swig_cxx_files.length() > 0 {
        cmd = b.gxx_cmd(p.package_public.dir, objdir)
    } else {
        cmd = b.gcc_cmd(p.package_public.dir, objdir)
    }
    let cmdargs: [any] = [cmd, "-o", outfile, objs, flags]
    let (_, err) = sh.run_out(base::cwd(), b.c_compiler_env(), cmdargs...)
    if cfg::build_n or cfg::build_x {
        let mutable saw = "succeeded"
        if err != nil {
            saw = "failed"
        }
        sh.show_cmd("", "%s # test for internal linking errors (%s)", join_unambiguously(str::string_list(cmdargs...)), saw)
    }
    return err
}

// Builder.gcc_cmd returns a gcc command line prefix
// defaultCC is defined in zdefaultcc.go, written by cmd/dist.
export function (mutable b: &Builder).gcc_cmd(incdir: string, workdir: string) -> [string] {
    return b.compiler_cmd(b.cc_exe(), incdir, workdir)
}

// Builder.gxx_cmd returns a g++ command line prefix
// defaultCXX is defined in zdefaultcc.go, written by cmd/dist.
export function (mutable b: &Builder).gxx_cmd(incdir: string, workdir: string) -> [string] {
    return b.compiler_cmd(b.cxx_exe(), incdir, workdir)
}

// Builder.gfortran_cmd returns a gfortran command line prefix.
function (mutable b: &Builder).gfortran_cmd(incdir: string, workdir: string) -> [string] {
    return b.compiler_cmd(b.fc_exe(), incdir, workdir)
}

// Builder.cc_exe returns the CC compiler setting without all the extra flags we add implicitly.
function (b: &Builder).cc_exe() -> [string] {
    return env_list("CC", cfg::default_cc(cfg::goos, cfg::goarch))
}

// Builder.cxx_exe returns the CXX compiler setting without all the extra flags we add implicitly.
function (b: &Builder).cxx_exe() -> [string] {
    return env_list("CXX", cfg::default_cxx(cfg::goos, cfg::goarch))
}

// Builder.fc_exe returns the FC compiler setting without all the extra flags we add implicitly.
function (b: &Builder).fc_exe() -> [string] {
    return env_list("FC", "gfortran")
}

// Builder.compiler_cmd returns a command line prefix for the given environment
// variable and using the default command when the variable is empty.
function (mutable b: &Builder).compiler_cmd(compiler: [string], incdir: string, mutable workdir: string) -> [string] {
    let mutable a = compiler.appending_all(["-I", incdir])
    if cfg::goos != "windows" {
        a = a.appending("-fPIC")
    }
    a = a.extend(b.gcc_arch_args())
    if cfg::build_context.cx_enabled {
        a = a.appending("-pthread")
    }
    if cfg::goos == "aix" {
        a = a.appending("-mcmodel=large")
    }
    if b.gcc_supports_flag(compiler, "-fno-caret-diagnostics") {
        a = a.appending("-fno-caret-diagnostics")
    }
    if b.gcc_supports_flag(compiler, "-Qunused-arguments") {
        a = a.appending("-Qunused-arguments")
    }
    if b.gcc_supports_flag(compiler, "-Wl,--no-gc-sections") {
        a = a.appending("-Wl,--no-gc-sections")
    }
    a = a.appending("-fmessage-length=0")
    if b.gcc_supports_flag(compiler, "-fdebug-prefix-map=a=b") {
        if workdir == "" {
            workdir = b.work_dir
        }
        workdir = strings::trim_suffix(workdir, filepath::SEPARATOR as string)
        if b.gcc_supports_flag(compiler, "-ffile-prefix-map=a=b") {
            a = a.appending("-ffile-prefix-map=" + workdir + "=/tmp/go-build")
        } else {
            a = a.appending("-fdebug-prefix-map=" + workdir + "=/tmp/go-build")
        }
    }
    if b.gcc_supports_flag(compiler, "-gno-record-gcc-switches") {
        a = a.appending("-gno-record-gcc-switches")
    }
    if cfg::goos == "darwin" or cfg::goos == "ios" {
        a = a.appending("-fno-common")
    }
    return a
}

// Builder.gcc_no_pie returns the flag to use to request non-PIE. On systems
// with PIE (position independent executables) enabled by default,
// -no-pie must be passed when doing a partial link with -Wl,-r.
// But -no-pie is not supported by all compilers, and clang spells it -nopie.
function (mutable b: &Builder).gcc_no_pie(linker: [string]) -> string {
    if b.gcc_supports_flag(linker, "-no-pie") {
        return "-no-pie"
    }
    if b.gcc_supports_flag(linker, "-nopie") {
        return "-nopie"
    }
    return ""
}

// Builder.gcc_supports_flag checks to see if the compiler supports a flag.
function (mutable b: &Builder).gcc_supports_flag(compiler: [string], flag: string) -> boolean {
    let mutable sh = b.background_shell()
    let key = ([string; 2]) { compiler[0], flag }
    let mutable tmp = os::DEV_NULL
    if runtime::GOOS == "windows" or runtime::GOOS == "ios" {
        let (mutable f, err) = os::create_temp(b.work_dir, "")
        if err != nil {
            return false
        }
        f.close()
        tmp = f.name()
        defer os::remove(tmp)
    }
    let mutable cmd_args = str::string_list(compiler, flag)
    if strings::has_prefix(flag, "-Wl,") {
        let (ldflags, err) = build_flags("LDFLAGS", DEFAULT_C_FLAGS, nil, check_linker_flags)
        if err != nil {
            return false
        }
        cmd_args = cmd_args.extend(ldflags)
    } else {
        let (cflags, err) = build_flags("CFLAGS", DEFAULT_C_FLAGS, nil, check_compiler_flags)
        if err != nil {
            return false
        }
        cmd_args = cmd_args.extend(cflags)
        cmd_args = cmd_args.appending("-c")
    }
    cmd_args = cmd_args.appending_all(["-x", "c", "-", "-o", tmp])
    if cfg::build_n {
        sh.show_cmd(b.work_dir, "%s || true", join_unambiguously(cmd_args))
        return false
    }
    let (compiler_id, cache_ok) = b.gcc_compiler_id(compiler[0])
    b.exec.lock()
    defer b.exec.unlock()
    {
        let (b, ok) = b.flag_cache[key]
        if ok {
            return b
        }
    }
    if b.flag_cache == nil {
        b.flag_cache = ({[string; 2]: boolean})::new()
    }
    let mutable flag_id: cache::ActionID = cache::ActionID::zero()
    if cache_ok {
        flag_id = cache::subkey(compiler_id, "gccSupportsFlag " + flag)
        {
            let (data, _, err) = cache::get_bytes(cache::default(), flag_id)
            if err == nil {
                let supported = data as string == "true"
                b.flag_cache[key] = supported
                return supported
            }
        }
    }
    if cfg::build_x {
        sh.show_cmd(b.work_dir, "%s || true", join_unambiguously(cmd_args))
    }
    let mutable cmd = exec::command(cmd_args[0], cmd_args[1..]...)
    cmd.dir = b.work_dir
    cmd.env = cmd.environ().appending("LC_ALL=C")
    let (out, _) = cmd.combined_output()
    let supported = not bytes::contains(out, "unrecognized" as [byte]) and not bytes::contains(out, "unknown" as [byte]) and not bytes::contains(out, "unrecognised" as [byte]) and not bytes::contains(out, "is not supported" as [byte]) and not bytes::contains(out, "not recognized" as [byte]) and not bytes::contains(out, "unsupported" as [byte])
    if cache_ok {
        let mutable s = "false"
        if supported {
            s = "true"
        }
        cache::put_bytes(cache::default(), flag_id, s as [byte])
    }
    b.flag_cache[key] = supported
    return supported
}

// stat_string returns a string form of an os.FileInfo, for serializing and comparison.
function stat_string(info: os::FileInfo) -> string {
    return fmt::sprintf("stat %d %x %v %v\n", info.size(), info.mode() as uint64, info.mod_time(), info.is_dir())
}

// Builder.gcc_compiler_id returns a build cache key for the current gcc,
// as identified by running 'compiler'.
// The caller can use subkeys of the key.
// Other parts of cmd/go can use the id as a hash
// of the installed compiler version.
function (mutable b: &Builder).gcc_compiler_id(compiler: string) -> (cache::ActionID, boolean) {
    let mutable id: cache::ActionID = cache::ActionID::zero()
    let mutable sh = b.background_shell()
    if cfg::build_n {
        sh.show_cmd(b.work_dir, "%s || true", join_unambiguously([compiler, "--version"]))
        return (cache::ActionID::zero(), false)
    }
    b.exec.lock()
    defer b.exec.unlock()
    {
        let (id, ok) = b.gcc_compiler_id_cache[compiler]
        if ok {
            return (id, ok)
        }
    }
    let (exe, mutable err) = pathcache::look_path(compiler)
    if err != nil {
        return (cache::ActionID::zero(), false)
    }
    let mutable h = cache::new_hash("gccCompilerID")
    fmt::fprintf(h, "gccCompilerID %q", exe)
    let key = h.sum()
    let mutable data: [byte] = nil
    (data, _, err) = cache::get_bytes(cache::default(), key)
    if err == nil and data.length() > id.length() {
        let stats = strings::split(data[..<data.length() - id.length()] as string, "\x00")
        if stats.length() % 2 != 0 {
            jump 'miss
        }
        {
            let mutable i = 0
            while i + 2 <= stats.length() {
                let (info, err) = os::stat(stats[i])
                if err != nil or stat_string(info) != stats[i + 1] {
                    jump 'miss
                }
                i += 1
            }
        }
        id[..].copy_from(data[data.length() - id.length()..])
        return (id, true)
        label 'miss:
    }
    let mutable tool_id: string = ""
    let mutable exe2: string = ""
    (tool_id, exe2, err) = b.gcc_tool_id(compiler, "c")
    if err != nil {
        return (cache::ActionID::zero(), false)
    }
    let mutable exes = [exe, exe2]
    str::uniq(&exes)
    fmt::fprintf(h, "gccCompilerID %q %q\n", exes, tool_id)
    id = h.sum()
    let mutable buf = bytes::Buffer {}
    for exe in exes {
        if exe == "" {
            continue
        }
        let (info, err) = os::stat(exe)
        if err != nil {
            return (cache::ActionID::zero(), false)
        }
        buf.write_string(exe)
        buf.write_string("\x00")
        buf.write_string(stat_string(info))
        buf.write_string("\x00")
    }
    buf.write(id[..])
    cache::put_bytes(cache::default(), key, buf.bytes())
    if b.gcc_compiler_id_cache == nil {
        b.gcc_compiler_id_cache = ({string: cache::ActionID})::new()
    }
    b.gcc_compiler_id_cache[compiler] = id
    return (id, true)
}

// Builder.gcc_arch_args returns arguments to pass to gcc based on the architecture.
function (b: &Builder).gcc_arch_args() -> [string] {
    when cfg::goarch is {
        "386" => {
            return ["-m32"]
        }
        "amd64" => {
            if cfg::goos == "darwin" {
                return ["-arch", "x86_64", "-m64"]
            }
            return ["-m64"]
        }
        "arm64" => {
            if cfg::goos == "darwin" {
                return ["-arch", "arm64"]
            }
        }
        "arm" => {
            return ["-marm"]
        }
        "s390x" => {
            return ["-m64", "-march=z13"]
        }
        "mips64" | "mips64le" => {
            let args = ["-mabi=64"]
            if cfg::gomips64 == "hardfloat" {
                return args.appending("-mhard-float")
            } else if cfg::gomips64 == "softfloat" {
                return args.appending("-msoft-float")
            }
        }
        "mips" | "mipsle" => {
            let args = ["-mabi=32", "-march=mips32"]
            if cfg::gomips == "hardfloat" {
                return args.appending_all(["-mhard-float", "-mfp32", "-mno-odd-spreg"])
            } else if cfg::gomips == "softfloat" {
                return args.appending("-msoft-float")
            }
        }
        "loong64" => {
            return ["-mabi=lp64d", "-mno-relax"]
        }
        "ppc64" => {
            if cfg::goos == "aix" {
                return ["-maix64"]
            }
        }
    }
    return nil
}

// env_list returns the value of the given environment variable broken
// into fields, using the default value when the variable is empty.
// The environment variable must be quoted correctly for
// quoted.Split. This should be done before building
// anything, for example, in BuildInit.
function env_list(key: string, def: string) -> [string] {
    let mutable v = cfg::getenv(key)
    if v == "" {
        v = def
    }
    let (args, err) = quoted::split(v)
    if err != nil {
        panic(fmt::sprintf("could not parse environment variable %s with value %q: %v", key, v, err))
    }
    return args
}

// Builder.c_flags returns the flags to use when invoking the C, C++ or Fortran compilers, or cx.
export function (b: &Builder).c_flags(p: &load::Package) -> ([string], [string], [string], [string], [string], Error) {
    let mutable cppflags: [string] = nil
    let mutable cflags: [string] = nil
    let mutable cxxflags: [string] = nil
    let mutable fflags: [string] = nil
    let mutable ldflags: [string] = nil
    let mutable err: Error = nil
    {
        (cppflags, err) = build_flags("CPPFLAGS", "", p.package_public.cx_cppflags, check_compiler_flags)
        if err != nil {
            return (cppflags, cflags, cxxflags, fflags, ldflags, err)
        }
    }
    {
        (cflags, err) = build_flags("CFLAGS", DEFAULT_C_FLAGS, p.package_public.cx_cflags, check_compiler_flags)
        if err != nil {
            return (cppflags, cflags, cxxflags, fflags, ldflags, err)
        }
    }
    {
        (cxxflags, err) = build_flags("CXXFLAGS", DEFAULT_C_FLAGS, p.package_public.cx_cxxflags, check_compiler_flags)
        if err != nil {
            return (cppflags, cflags, cxxflags, fflags, ldflags, err)
        }
    }
    {
        (fflags, err) = build_flags("FFLAGS", DEFAULT_C_FLAGS, p.package_public.cx_fflags, check_compiler_flags)
        if err != nil {
            return (cppflags, cflags, cxxflags, fflags, ldflags, err)
        }
    }
    {
        (ldflags, err) = build_flags("LDFLAGS", DEFAULT_C_FLAGS, p.package_public.cx_ldflags, check_linker_flags)
        if err != nil {
            return (cppflags, cflags, cxxflags, fflags, ldflags, err)
        }
    }
    if p.package_public.dir != "" and has_gcc_spec_flags(p.package_public.cx_ldflags) {
        {
            err = check_linker_spec_dir("#cx LDFLAGS", p.package_public.dir)
            if err != nil {
                return (cppflags, cflags, cxxflags, fflags, ldflags, err)
            }
        }
    }
    return (cppflags, cflags, cxxflags, fflags, ldflags, err)
}

function build_flags(name: string, defaults: string, from_package: [string], check: (string, string, [string]) -> Error) -> ([string], Error) {
    {
        let err = check(name, "#cx " + name, from_package)
        if err != nil {
            return (nil, err)
        }
    }
    return (str::string_list(env_list("CX_" + name, defaults), from_package), nil)
}

let cx_re = lazyregexp::new("[/\\\\:]")

struct RunCxProvider {
    export cflags: [string],
    export cxxflags: [string],
    export fflags: [string],
    export ldflags: [string],
    not_compatible_for_internal_linking: boolean,
    non_go_overlay: {string: string},
    go_files: [string],
}

function (pr: &RunCxProvider).cflags_inner() -> [string] {
    return pr.cflags
}

function (pr: &RunCxProvider).cxxflags_inner() -> [string] {
    return pr.cxxflags
}

function (pr: &RunCxProvider).fflags_inner() -> [string] {
    return pr.fflags
}

function (pr: &RunCxProvider).ldflags_inner() -> [string] {
    return pr.ldflags
}

function must_get_cover_info(a: &Action) -> &CoverProvider {
    for dep in a.deps {
        if dep.mode == "cover" {
            return assert_as<&CoverProvider>(dep.provider)
        }
    }
    base::fatalf("internal error: cover provider not found")
    panic("unreachable")
}

function (mutable b: &Builder).run_cx(ctx: context::Context, mutable a: &Action) -> Error {
    let mutable p = a.package
    let mutable sh = b.shell(a)
    let objdir = a.objdir
    {
        let err = sh.mkdir(objdir)
        if err != nil {
            return err
        }
    }
    let non_go_file_lists: [[string]] = [
        p.package_public.c_files, p.package_public.s_files, p.package_public.cxx_files,
        p.package_public.h_files, p.package_public.f_files
    ]
    {
        let err = b.compute_non_go_overlay(a, p, sh, objdir, non_go_file_lists)
        if err != nil {
            return err
        }
    }
    let mutable cxfiles = slices::clip(p.package_public.cx_files)
    if a.package.internal.cover.mode != "" {
        let cp = must_get_cover_info(a)
        cxfiles = cp.cx_sources
    }
    let (pc_cflags, pc_ldflags, mutable err) = b.get_pkg_config_flags(a, p)
    if err != nil {
        return err
    }
    if p.uses_swig() {
        {
            let err = b.swig(a, objdir, pc_cflags)
            if err != nil {
                return err
            }
        }
        let (out_go, _, _) = b.swig_outputs(p, objdir)
        cxfiles = cxfiles.extend(out_go)
    }
    let cx_exe = base::tool("cx")
    cxfiles = mk_abs_files(p.package_public.dir, cxfiles)
    let mutable cx_cppflags: [string] = nil
    let mutable cx_cflags: [string] = nil
    let mutable cx_cxxflags: [string] = nil
    let mutable cx_fflags: [string] = nil
    let mutable cx_ldflags: [string] = nil
    (cx_cppflags, cx_cflags, cx_cxxflags, cx_fflags, cx_ldflags, err) = b.c_flags(p)
    if err != nil {
        return err
    }
    cx_cppflags = cx_cppflags.extend(pc_cflags)
    cx_ldflags = cx_ldflags.extend(pc_ldflags)
    if p.package_public.m_files.length() > 0 {
        cx_ldflags = cx_ldflags.appending("-lobjc")
    }
    if p.package_public.f_files.length() > 0 {
        let mutable fc = cfg::getenv("FC")
        if fc == "" {
            fc = "gfortran"
        }
        if strings::contains(fc, "gfortran") {
            cx_ldflags = cx_ldflags.appending("-lgfortran")
        }
    }
    let flag_sources = ["CX_CPPFLAGS", "CX_CFLAGS", "CX_CXXFLAGS", "CX_FFLAGS"]
    let flag_lists: [[string]] = [cx_cppflags, cx_cflags, cx_cxxflags, cx_fflags]
    let mutable not_compatible_with_internal_linking = flags_not_compatible_with_internal_linking(flag_sources, flag_lists)
    if not not_compatible_with_internal_linking {
        {
            let err = check_linker_flags_for_internal_link("CX_LDFLAGS", "CX_LDFLAGS", cx_ldflags)
            if err != nil {
                not_compatible_with_internal_linking = true
            }
        }
    }
    if cfg::build_m_san {
        cx_cflags = ([string]) { "-fsanitize=memory" }.extend(cx_cflags)
        cx_ldflags = ([string]) { "-fsanitize=memory" }.extend(cx_ldflags)
    }
    if cfg::build_a_san {
        cx_cflags = ([string]) { "-fsanitize=address" }.extend(cx_cflags)
        cx_ldflags = ([string]) { "-fsanitize=address" }.extend(cx_ldflags)
    }
    cx_cppflags = cx_cppflags.appending_all(["-I", objdir])
    let mutable gofiles = [objdir + "_cx_gotypes.go"]
    let mutable cfiles = [objdir + "_cx_export.c"]
    for fn in cxfiles {
        let f = strings::trim_suffix(filepath::base(fn), ".go")
        gofiles = gofiles.appending(objdir + f + ".cx1.go")
        cfiles = cfiles.appending(objdir + f + ".cx2.c")
    }
    let mutable cxflags: [string] = []
    if p.package_public.standard and p.package_public.import_path == "runtime/cx" {
        cxflags = cxflags.appending("-import_runtime_cx=false")
    }
    if p.package_public.standard and (p.package_public.import_path == "runtime/race" or p.package_public.import_path == "runtime/msan" or p.package_public.import_path == "runtime/cx" or p.package_public.import_path == "runtime/asan") {
        cxflags = cxflags.appending("-import_syscall=false")
    }
    let mutable cxenv = b.c_compiler_env()
    cxenv = cxenv.extend(cfg_changed_env)
    let mutable ldflags_option: [string] = nil
    if cx_ldflags.length() > 0 {
        let mutable flags = ([string])::with_length(cx_ldflags.length())
        for (i, f) in cx_ldflags {
            flags[i] = strconv::quote(f)
        }
        ldflags_option = ["-ldflags=" + strings::join(flags, " ")]
        cxenv = cxenv.appending("CX_LDFLAGS=")
    }
    if cfg::build_toolchain_name == "gccgo" {
        if b.gcc_supports_flag([build_toolchain.compiler()], "-fsplit-stack") {
            cx_cflags = cx_cflags.appending("-fsplit-stack")
        }
        cxflags = cxflags.appending("-gccgo")
        {
            let pkgpath = gccgo_pkgpath(p)
            if pkgpath != "" {
                cxflags = cxflags.appending("-gccgopkgpath=" + pkgpath)
            }
        }
        if not (assert_as<GccgoToolchain>(build_toolchain)).supports_cx_incomplete(b, a) {
            cxflags = cxflags.appending("-gccgo_define_cxincomplete")
        }
    }
    when cfg::build_buildmode is {
        "c-archive" | "c-shared" => {
            cxflags = cxflags.appending("-exportheader=" + objdir + "_cx_install.h")
        }
    }
    let mutable trimpath: [string] = nil
    for i in 0..<cxfiles.length() {
        let path = mk_abs(p.package_public.dir, cxfiles[i])
        if fsys::replaced(path) {
            let actual = fsys::actual(path)
            cxfiles[i] = actual
            trimpath = trimpath.appending(actual + "=>" + path)
        }
    }
    if trimpath.length() > 0 {
        cxflags = cxflags.appending_all(["-trimpath", strings::join(trimpath, ";")])
    }
    {
        let err = sh.run(p.package_public.dir, p.package_public.import_path, cxenv, cfg::build_toolexec, cx_exe, "-objdir", objdir, "-importpath", p.package_public.import_path, cxflags, ldflags_option, "--", cx_cppflags, cx_cflags, cxfiles)
        if err != nil {
            return err
        }
    }
    a.provider = &RunCxProvider {
        cflags: str::string_list(cx_cppflags, cx_cflags),
        cxxflags: str::string_list(cx_cppflags, cx_cxxflags),
        fflags: str::string_list(cx_cppflags, cx_fflags),
        ldflags: cx_ldflags,
        not_compatible_for_internal_linking: not_compatible_with_internal_linking,
        non_go_overlay: a.non_go_overlay,
        go_files: gofiles,
    }
    return nil
}

function (mutable b: &Builder).process_cx_outputs(a: &Action, run_cx_provider: &RunCxProvider, cx_exe: string, objdir: string) -> ([string], [string], Error) {
    let mutable out_go: [string] = nil
    let mutable out_obj: [string] = nil
    out_go = slices::clip(run_cx_provider.go_files)
    let mutable sh = b.shell(a)
    if run_cx_provider.not_compatible_for_internal_linking {
        let token_file = objdir + "preferlinkext"
        {
            let err = sh.write_file(token_file, nil)
            if err != nil {
                return (nil, nil, err)
            }
        }
        out_obj = out_obj.appending(token_file)
    }
    let mutable collect_action: &Action = nil
    for dep in a.deps {
        if dep.mode == "collect cx" {
            collect_action = dep
        }
    }
    if collect_action == nil {
        base::fatalf("internal error: no cx collect action")
    }
    for dep in collect_action.deps {
        out_obj = out_obj.appending(dep.target)
    }
    when cfg::build_toolchain_name is {
        "gc" => {
            let import_go = objdir + "_cx_import.go"
            let (dyn_out_go, dyn_out_obj, err) = b.dynimport(a, objdir, import_go, cx_exe, run_cx_provider.cflags, run_cx_provider.ldflags, out_obj)
            if err != nil {
                return (nil, nil, err)
            }
            if dyn_out_go != "" {
                out_go = out_go.appending(dyn_out_go)
            }
            if dyn_out_obj != "" {
                out_obj = out_obj.appending(dyn_out_obj)
            }
        }
        "gccgo" => {
            let defun_c = objdir + "_cx_defun.c"
            let defun_obj = objdir + "_cx_defun.o"
            {
                let err = build_toolchain.cc(b, a, defun_obj, defun_c)
                if err != nil {
                    return (nil, nil, err)
                }
            }
            out_obj = out_obj.appending(defun_obj)
        }
        _ => {
            no_compiler()
        }
    }
    if cfg::build_toolchain_name == "gc" and not cfg::build_n {
        let mutable flags: [string] = nil
        for f in out_go {
            if not strings::has_prefix(filepath::base(f), "_cx_") {
                continue
            }
            let (mutable src, mutable err) = os::read_file(f)
            if err != nil {
                return (nil, nil, err)
            }
            const CX_LDFLAG = "//go:cx_ldflag"
            let mutable idx = bytes::index(src, CX_LDFLAG as [byte])
            while idx >= 0 {
                let mutable start = bytes::last_index(src[..<idx], "\n" as [byte])
                if start == -1 {
                    start = 0
                }
                let mutable end = bytes::index(src[idx..], "\n" as [byte])
                if end == -1 {
                    end = src.length()
                } else {
                    end += idx
                }
                let mutable comment_start = bytes::index(src[start..], "//" as [byte])
                comment_start += start
                if bytes::has_prefix(src[comment_start..], CX_LDFLAG as [byte]) {
                    let mutable flag = src[idx + CX_LDFLAG.length()..<end] as string
                    flag = strings::trim_space(flag)
                    (flag, err) = strconv::unquote(flag)
                    if err != nil {
                        return (nil, nil, err)
                    }
                    flags = flags.appending(flag)
                }
                src = src[end..]
                idx = bytes::index(src, CX_LDFLAG as [byte])
            }
        }
        {
            let n = run_cx_provider.ldflags.length()
            if n > 0 {
                label 'outer:
                let mutable i = 0
                while i + n <= flags.length() {
                    for (j, f) in run_cx_provider.ldflags {
                        if f != flags[i + j] {
                            i += 1
                            continue 'outer
                        }
                    }
                    flags = flags[..<i].extend(flags[i + n..])
                    break
                    i += 1
                }
            }
        }
        {
            let err = check_linker_flags("LDFLAGS", "go:cx_ldflag", flags)
            if err != nil {
                return (nil, nil, err)
            }
        }
    }
    return (out_go, out_obj, nil)
}

// flags_not_compatible_with_internal_linking scans the list of cx
// compiler flags (C/C++/Fortran) looking for flags that might cause
// problems if the build in question uses internal linking. The
// primary culprits are use of plugins or use of LTO, but we err on
// the side of caution, supporting only those flags that are on the
// allow-list for safe flags from security perspective. Return is TRUE
// if a sensitive flag is found, FALSE otherwise.
function flags_not_compatible_with_internal_linking(source_list: [string], flag_list_list: [[string]]) -> boolean {
    for i in 0..<source_list.length() {
        let sn = source_list[i]
        let fll = flag_list_list[i]
        {
            let err = check_compiler_flags_for_internal_link(sn, sn, fll)
            if err != nil {
                return true
            }
        }
    }
    return false
}

// Builder.dynimport creates a Go source file named importGo containing
// //go:cx_import_dynamic directives for each symbol or library
// dynamically imported by the object files outObj.
// dynOutGo, if not empty, is a new Go file to build as part of the package.
// dynOutObj, if not empty, is a new file to add to the generated archive.
function (mutable b: &Builder).dynimport(a: &Action, objdir: string, import_go: string, cx_exe: string, cflags: [string], cx_ldflags: [string], out_obj: [string]) -> (string, string, Error) {
    let mutable err: Error = nil
    let p = a.package
    let mutable sh = b.shell(a)
    let cfile = objdir + "_cx_main.c"
    let ofile = objdir + "_cx_main.o"
    {
        let err = b.gcc(a, objdir, ofile, cflags, cfile)
        if err != nil {
            return ("", "", err)
        }
    }
    let mutable syso: [string] = nil
    let mutable seen = ({&Action: boolean})::new()
    let mutable gather_syso: (&Action) -> unit = nil
    gather_syso = function(a1: &Action) {
        if seen[a1] {
            return
        }
        seen[a1] = true
        {
            let p1 = a1.package
            if p1 != nil {
                syso = syso.extend(mk_abs_files(p1.package_public.dir, p1.package_public.syso_files))
            }
        }
        for a2 in a1.deps {
            gather_syso(a2)
        }
    }
    gather_syso(a)
    sort::strings(syso)
    str::uniq(&syso)
    if not cfg::build_n {
        for f in syso {
            {
                let err = check_linker_input_file(".syso", f)
                if err != nil {
                    return ("", "", err)
                }
            }
        }
    }
    let linkobj = str::string_list(ofile, out_obj, syso)
    let dynobj = objdir + "_cx_.o"
    let mutable ldflags = cx_ldflags
    if (cfg::goarch == "arm" and cfg::goos == "linux") or cfg::goos == "android" {
        if not slices::contains(ldflags, "-no-pie") {
            ldflags = ldflags.appending("-pie")
        }
        if slices::contains(ldflags, "-pie") and slices::contains(ldflags, "-static") {
            let mutable n = ([string])::with_capacity(ldflags.length() - 1)
            for flag in ldflags {
                if flag != "-static" {
                    n = n.appending(flag)
                }
            }
            ldflags = n
        }
    }
    {
        let err = b.gccld(a, objdir, dynobj, ldflags, linkobj)
        if err != nil {
            let fail = objdir + "dynimportfail"
            {
                let err = sh.write_file(fail, nil)
                if err != nil {
                    return ("", "", err)
                }
            }
            return ("", fail, nil)
        }
    }
    let mutable cxflags: [string] = nil
    if p.package_public.standard and p.package_public.import_path == "runtime/cx" {
        cxflags = ["-dynlinker"]
    }
    err = sh.run(base::cwd(), p.package_public.import_path, b.c_compiler_env(), cfg::build_toolexec, cx_exe, "-dynpackage", p.package_public.name, "-dynimport", dynobj, "-dynout", import_go, cxflags)
    if err != nil {
        return ("", "", err)
    }
    return (import_go, "", nil)
}

// Run SWIG on all SWIG input files.
// TODO: Don't build a shared library, once SWIG emits the necessary
// pragmas for external linking.
function (mutable b: &Builder).swig(a: &Action, objdir: string, pc_cflags: [string]) -> Error {
    let p = a.package
    {
        let err = b.swig_version_check()
        if err != nil {
            return err
        }
    }
    let (intgosize, err) = b.swig_int_size(objdir)
    if err != nil {
        return err
    }
    for f in p.package_public.swig_files {
        {
            let err = b.swig_one(a, f, objdir, pc_cflags, false, intgosize)
            if err != nil {
                return err
            }
        }
    }
    for f in p.package_public.swig_cxx_files {
        {
            let err = b.swig_one(a, f, objdir, pc_cflags, true, intgosize)
            if err != nil {
                return err
            }
        }
    }
    return nil
}

function (b: &Builder).swig_outputs(p: &load::Package, objdir: string) -> ([string], [string], [string]) {
    let mutable out_go: [string] = nil
    let mutable out_c: [string] = nil
    let mutable out_cxx: [string] = nil
    for f in p.package_public.swig_files {
        let (go_file, c_file) = swig_one_outputs(f, objdir, false)
        out_go = out_go.appending(go_file)
        out_c = out_c.appending(c_file)
    }
    for f in p.package_public.swig_cxx_files {
        let (go_file, cxx_file) = swig_one_outputs(f, objdir, true)
        out_go = out_go.appending(go_file)
        out_cxx = out_cxx.appending(cxx_file)
    }
    return (out_go, out_c, out_cxx)
}

let mutable swig_check_once: sync::Once

let mutable swig_check: Error

function (mutable b: &Builder).swig_do_version_check() -> Error {
    let mutable sh = b.background_shell()
    let (out, mutable err) = sh.run_out(".", nil, "swig", "-version")
    if err != nil {
        return err
    }
    let mutable re = regexp::must_compile("[vV]ersion +(\\d+)([.]\\d+)?([.]\\d+)?")
    let matches = re.find_submatch(out)
    if matches == nil {
        return nil
    }
    let mutable major: integer = 0
    (major, err) = strconv::atoi(matches[1] as string)
    if err != nil {
        return nil
    }
    const ERRMSG = "must have SWIG version >= 3.0.6"
    if major < 3 {
        return errors::new(ERRMSG)
    }
    if major > 3 {
        return nil
    }
    if matches[2].length() > 0 {
        let (minor, err) = strconv::atoi(matches[2][1..] as string)
        if err != nil {
            return nil
        }
        if minor > 0 {
            return nil
        }
    }
    if matches[3].length() > 0 {
        let (patch, err) = strconv::atoi(matches[3][1..] as string)
        if err != nil {
            return nil
        }
        if patch < 6 {
            return errors::new(ERRMSG)
        }
    }
    return nil
}

function (mutable b: &Builder).swig_version_check() -> Error {
    swig_check_once.do(function() {
        swig_check = b.swig_do_version_check()
    })
    return swig_check
}

let mutable swig_int_size_once: sync::Once

let mutable swig_int_size: string

let mutable swig_int_size_error: Error

// This code fails to build if sizeof(int) <= 32
const SWIG_INT_SIZE_CODE = "\npackage main\nconst i int = 1 << 32\n"

// Determine the size of int on the target system for the -intgosize option
// of swig >= 2.0.9. Run only once.
function (b: &Builder).swig_do_int_size(objdir: string) -> (string, Error) {
    let intsize: string = ""
    let mutable err: Error = nil
    if cfg::build_n {
        return ("$INTBITS", nil)
    }
    let src = filepath::join(b.work_dir, "swig_intsize.go")
    {
        err = os::write_file(src, SWIG_INT_SIZE_CODE as [byte], 0o666)
        if err != nil {
            return (intsize, err)
        }
    }
    let srcs = [src]
    let p = load::go_files_package(modload::new_loader(), context::todo(), load::PackageOpts {}, srcs)
    {
        let (_, _, e) = build_toolchain.gc(b, &Action { mode: "swigDoIntSize", package: p, objdir: objdir }, "", nil, nil, "", false, "", srcs)
        if e != nil {
            return ("32", nil)
        }
    }
    return ("64", nil)
}

// Determine the size of int on the target system for the -intgosize option
// of swig >= 2.0.9.
function (mutable b: &Builder).swig_int_size(objdir: string) -> (string, Error) {
    swig_int_size_once.do(function() {
        (swig_int_size, swig_int_size_error) = b.swig_do_int_size(objdir)
    })
    return (swig_int_size, swig_int_size_error)
}

// Run SWIG on one SWIG input file.
function (mutable b: &Builder).swig_one(a: &Action, file: string, objdir: string, pc_cflags: [string], cxx: boolean, intgosize: string) -> Error {
    if strings::has_prefix(file, "cx") {
        return errors::new("SWIG file must not use prefix 'cx'")
    }
    let p = a.package
    let mutable sh = b.shell(a)
    let (cx_cppflags, cx_cflags, cx_cxxflags, _, _, mutable err) = b.c_flags(p)
    if err != nil {
        return err
    }
    let mutable cflags: [string] = nil
    if cxx {
        cflags = str::string_list(cx_cppflags, pc_cflags, cx_cxxflags)
    } else {
        cflags = str::string_list(cx_cppflags, pc_cflags, cx_cflags)
    }
    let base = swig_base(file, cxx)
    let (new_go_file, out_c) = swig_one_outputs(file, objdir, cxx)
    let gccgo = cfg::build_toolchain_name == "gccgo"
    let mutable args = ["-go", "-cx", "-intgosize", intgosize, "-module", base, "-o", out_c, "-outdir", objdir]
    for f in cflags {
        if f.length() > 3 and f[..<2] == "-I" {
            args = args.appending(f)
        }
    }
    if gccgo {
        args = args.appending("-gccgo")
        {
            let pkgpath = gccgo_pkgpath(p)
            if pkgpath != "" {
                args = args.appending_all(["-go-pkgpath", pkgpath])
            }
        }
    }
    if cxx {
        args = args.appending("-c++")
    }
    let mutable out: [byte] = nil
    (out, err) = sh.run_out(p.package_public.dir, nil, "swig", args, file)
    if err != nil and (bytes::contains(out, "-intgosize" as [byte]) or bytes::contains(out, "-cx" as [byte])) {
        return errors::new("must have SWIG version >= 3.0.6")
    }
    {
        let err = sh.report_cmd("", "", out, err)
        if err != nil {
            return err
        }
    }
    let go_file = objdir + base + ".go"
    if cfg::build_x or cfg::build_n {
        sh.show_cmd("", "mv %s %s", go_file, new_go_file)
    }
    if not cfg::build_n {
        {
            let err = os::rename(go_file, new_go_file)
            if err != nil {
                return err
            }
        }
    }
    return nil
}

function swig_base(file: string, cxx: boolean) -> string {
    let mutable n = 5
    if cxx {
        n = 8
    }
    return file[..<file.length() - n]
}

function swig_one_outputs(file: string, objdir: string, cxx: boolean) -> (string, string) {
    let base = swig_base(file, cxx)
    let gcc_base = base + "_wrap."
    let mutable gcc_ext = "c"
    if cxx {
        gcc_ext = "cxx"
    }
    let new_go_file = objdir + "_" + base + "_swig.go"
    let c_file = objdir + gcc_base + gcc_ext
    return (new_go_file, c_file)
}

// Builder.disable_build_id adjusts a linker command line to avoid creating a
// build ID when creating an object file rather than an executable or
// shared library. Some systems, such as Ubuntu, always add
// --build-id to every link, but we don't want a build ID when we are
// producing an object file. On some of those system a plain -r (not
// -Wl,-r) will turn off --build-id, but clang 3.0 doesn't support a
// plain -r. I don't know how to turn off --build-id when using clang
// other than passing a trailing --build-id=none. So that is what we
// do, but only on systems likely to support it, which is to say,
// systems that normally use gold or the GNU linker.
function (b: &Builder).disable_build_id(mutable ldflags: [string]) -> [string] {
    when cfg::goos is {
        "android" | "dragonfly" | "linux" | "netbsd" => {
            ldflags = ldflags.appending("-Wl,--build-id=none")
        }
    }
    return ldflags
}

// mk_abs_files converts files into a list of absolute files,
// assuming they were originally relative to dir,
// and returns that new list.
function mk_abs_files(dir: string, files: [string]) -> [string] {
    let mutable abs = ([string])::with_length(files.length())
    for (i, f) in files {
        if not filepath::is_abs(f) {
            f = filepath::join(dir, f)
        }
        abs[i] = f
    }
    return abs
}

// actual_files applies fsys.Actual to the list of files.
function actual_files(files: [string]) -> [string] {
    let mutable a = ([string])::with_length(files.length())
    for (i, f) in files {
        a[i] = fsys::actual(f)
    }
    return a
}

// pass_long_args_in_response_files modifies cmd such that, for
// certain programs, long arguments are passed in "response files", a
// file on disk with the arguments, with one arg per line. An actual
// argument starting with '@' means that the rest of the argument is
// a filename of arguments to expand.
// See issues 18468 (Windows) and 37768 (Darwin).
function pass_long_args_in_response_files(mutable cmd: &exec::Cmd) -> () -> unit {
    let mutable cleanup: () -> unit = nil
    cleanup = function() {
    }
    let mutable arg_len: integer = 0
    for arg in cmd.args {
        arg_len += arg.length()
    }
    if not use_response_file(cmd.path, arg_len) {
        return cleanup
    }
    let (mutable tf, err) = os::create_temp("", "args")
    if err != nil {
        log::fatalf("error writing long arguments to response file: %v", err)
    }
    cleanup = function() {
        os::remove(tf.name())
    }
    let mutable buf = bytes::Buffer {}
    for arg in cmd.args[1..] {
        fmt::fprintf(&buf, "%s\n", encode_arg(arg))
    }
    {
        let (_, err) = tf.write(buf.bytes())
        if err != nil {
            tf.close()
            cleanup()
            log::fatalf("error writing long arguments to response file: %v", err)
        }
    }
    {
        let err = tf.close()
        if err != nil {
            cleanup()
            log::fatalf("error writing long arguments to response file: %v", err)
        }
    }
    cmd.args = [cmd.args[0], "@" + tf.name()]
    return cleanup
}

function use_response_file(path: string, arg_len: integer) -> boolean {
    let prog = strings::trim_suffix(filepath::base(path), ".exe")
    when prog is {
        "compile" | "link" | "cx" | "asm" | "cover" | "pack" => {
        }
        _ => {
            return false
        }
    }
    if arg_len > sys::EXEC_ARG_LENGTH_LIMIT {
        return true
    }
    let is_builder = os::getenv("GO_BUILDER_NAME") != ""
    if is_builder and rand::intn(10) == 0 {
        return true
    }
    return false
}

// encode_arg encodes an argument for response file writing using GCC-compatible format.
// Arguments containing special characters are wrapped in double quotes with escapes.
function encode_arg(arg: string) -> string {
    if arg == "" {
        return "\"\""
    }
    if not strings::contains_any(arg, " \t\n\r'\"\\$`") {
        return arg
    }
    let mutable b = strings::Builder {}
    b.write_byte('"')
    for r in arg {
        when r is {
            '\\' => {
                b.write_string("\\\\")
            }
            '"' => {
                b.write_string("\\\"")
            }
            '$' => {
                b.write_string("\\$")
            }
            '`' => {
                b.write_string("\\`")
            }
            _ => {
                b.write_rune(r)
            }
        }
    }
    b.write_byte('"')
    return b.string()
}
