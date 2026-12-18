// Copyright 2017 The Go Authors.  All rights reserved.
// Use of this srcFile code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build darwin || dragonfly || freebsd || linux || netbsd || openbsd || solaris

module gocore

import bytes
import cmp
import errors
import fmt
import maps
import os
import os.exec
import path.filepath
import runtime
import slices
import strconv
import strings
import testing
import "golang.org/x/debug/internal/core" as core_pkg
import "golang.org/x/debug/internal/testenv"
import "golang.org/x/sys/unix"

function load_core(t: &testing::T, core_path: string, base: string, exe_path: string) -> &Process {
    t.helper()
    let (c, mutable err) = core_pkg::core(core_path, base, exe_path)
    if err != nil {
        t.fatalf("can't load test core file: %s", err)
    }
    let (p, _tmp) = core(c)
    err = _tmp
    if err != nil {
        t.fatalf("can't parse Go core: %s", err)
    }
    return p
}

// createAndLoadCore generates a core from a binary built with [runtime.GOROOT].
// Returns the core as a [gocore.Process] and the crasher output (combined
// stdout and stderr).
function create_and_load_core(t: &testing::T, src_file: string, build_flags: [string], env: [string]) -> (&Process, string) {
    t.helper()
    testenv::must_have_go_build(t)
    when runtime::GOOS is {
        "js" | "plan9" | "windows" => {
            t.skipf("skipping: no core files on %s", runtime::GOOS)
        }
    }
    if runtime::GOARCH != "amd64" {
        t.skipf("skipping: only parsing of amd64 cores is supported")
    }
    let cleanup = setup_core_pattern(t)
    defer cleanup()
    {
        let err = adjust_core_rlimit(t)
        if err != nil {
            t.fatalf("unable to adjust core limit, can't test generated core dump: %v", err)
        }
    }
    let dir = t.temp_dir()
    let (file, out, err_1) = generate_core(src_file, dir, build_flags, env)
    t.logf("crasher output: %s", out)
    if err_1 != nil {
        t.fatalf("generateCore() got err %v want nil", err_1)
    }
    return (load_core(t, file, "", ""), (out as string))
}

function setup_core_pattern(t: &testing::T) -> () -> unit {
    if runtime::GOOS != "linux" {
        t.skip("skipping: core file pattern check implemented only for Linux")
    }
    const CORE_PATTERN_PATH = "/proc/sys/kernel/core_pattern"
    const NEW_PATTERN = "core"
    let (b, mutable err) = os::read_file(CORE_PATTERN_PATH)
    if err != nil {
        t.fatalf("unable to read core pattern: %v", err)
    }
    let pattern = (b as string)
    t.logf("original core pattern: %s", pattern)
    if not strings::has_prefix(pattern, "|") and not strings::contains(pattern, "/") and strings::contains(pattern, "core") {
        return function() {
        }
    }
    if os::getenv("GO_BUILDER_NAME") == "" {
        t.skipf("skipping: unable to generate core file due to incompatible core pattern %q; set %s to %q", pattern, CORE_PATTERN_PATH, NEW_PATTERN)
    }
    t.logf("updating core pattern to %q", NEW_PATTERN)
    err = os::write_file(CORE_PATTERN_PATH, (NEW_PATTERN as [byte]), 0)
    if err != nil {
        t.skipf("skipping: unable to write core pattern: %v", err)
    }
    return function() {
        t.logf("resetting core pattern to %q", pattern)
        let err_1 = os::write_file(CORE_PATTERN_PATH, (pattern as [byte]), 0)
        if err_1 != nil {
            t.errorf("unable to write core pattern back to original value: %v", err_1)
        }
    }
}

function adjust_core_rlimit(t: &testing::T) -> Error {
    let mutable limit: unix::Rlimit = unix::Rlimit {}
    {
        let err = unix::getrlimit(unix::RLIMIT_CORE, &limit)
        if err != nil {
            return fmt::errorf("getrlimit(RLIMIT_CORE) error: %v", err)
        }
    }
    if limit.max == 0 {
        return fmt::errorf("RLIMIT_CORE maximum is 0, core dumping is not possible")
    }
    if limit.cur < limit.max {
        let old_limit = limit
        limit.cur = limit.max
        {
            let err_1 = unix::setrlimit(unix::RLIMIT_CORE, &limit)
            if err_1 != nil {
                return fmt::errorf("setrlimit(RLIMIT_CORE, %+v) error: %v", limit, err_1)
            }
        }
        t.logf("adjusted RLIMIT_CORE from %+v to %+v", old_limit, limit)
    }
    return nil
}

// doRunCrasher spawns the supplied cmd, propagating parent state (see
// [exec.Cmd.Run]), and returns an error if the process failed to start or did
// *NOT* crash.
function do_run_crasher(mutable cmd: &exec::Cmd) -> (integer, [byte], Error) {
    let mutable err: Error = nil
    _ = err
    let b: bytes::Buffer = bytes::Buffer {}
    cmd.stdout = &b
    cmd.stderr = &b
    runtime::lock_os_thread()
    err = cmd.run()
    runtime::unlock_os_thread()
    let ee: &exec::ExitError = nil
    if not errors::as(err, &ee) {
        return (cmd.process.pid, b.bytes(), fmt::errorf("crasher did not crash, got err %T %w", err, err))
    }
    return (cmd.process.pid, b.bytes(), nil)
}

function generate_core(src_file: string, dir: string, build_flags: [string], env: [string]) -> (string, [byte], Error) {
    let (go_tool, mutable err) = testenv::go_tool()
    if err != nil {
        return ("", nil, fmt::errorf("cannot find go tool: %w", err))
    }
    let (cwd, _tmp) = os::getwd()
    err = _tmp
    if err != nil {
        return ("", nil, fmt::errorf("erroring getting cwd: %w", err))
    }
    let src_path = filepath::join(cwd, src_file)
    let mutable argv = ([string]) { "build" }
    argv = argv.extend(build_flags)
    argv = argv.appending_all(["-o", filepath::join(dir, "test.exe"), "./" + filepath::base(src_file)])
    let mutable cmd = exec::command(go_tool, argv...)
    cmd.dir = filepath::dir(src_path)
    let (mutable b, _tmp_1) = cmd.combined_output()
    err = _tmp_1
    if err != nil {
        return ("", nil, fmt::errorf("error building crasher: %w\n%s", err, (b as string)))
    }
    cmd = exec::command("./test.exe")
    cmd.env = os::environ().appending_all(["GOMAXPROCS=2", "GOTRACEBACK=crash"])
    cmd.env = cmd.env.extend(env)
    cmd.dir = dir
    (_, b, err) = do_run_crasher(cmd)
    if err != nil {
        return ("", b, err)
    }
    let (dd, _tmp_2) = os::read_dir(dir)
    err = _tmp_2
    if err != nil {
        return ("", b, fmt::errorf("error reading output directory: %w", err))
    }
    for d in dd {
        if strings::contains(d.name(), "core") {
            return (filepath::join(dir, d.name()), b, nil)
        }
    }
    let mutable names = ([string])::with_capacity(dd.length())
    for d_1 in dd {
        names = names.appending(d_1.name())
    }
    return ("", b, fmt::errorf("did not find core file in %+v", names))
}

function check_process(t: &testing::T, p: &Process) {
    t.helper()
    {
        let gs = p.goroutines()
        if gs.length() == 0 {
            t.error("len(p.Goroutines()) == 0, want >0")
        }
    }
    const HEAP_NAME = "heap"
    let heap_stat = p.stats().sub(HEAP_NAME)
    if (heap_stat == nil) or (heap_stat.value == 0) {
        t.errorf("stat[%q].Size == 0, want >0", HEAP_NAME)
    }
    let lt = run_lt(p)
    if not check_dominator(t, lt) {
        t.errorf("sanityCheckDominator(...) = false, want true")
    }
}

struct Parameters {
    build_flags: [string],
    env: [string],
}

export function (p: Parameters).string() -> string {
    let mutable parts: [string] = nil
    if p.build_flags.length() != 0 {
        parts = parts.appending("gcflags=" + strings::join(p.build_flags, ","))
    }
    if p.env.length() != 0 {
        parts = parts.appending("env=" + strings::join(p.env, ","))
    }
    return cmp::or_else(strings::join(parts, "%"), "default")
}

// Variations in build and execution environments common to different tests.
let variations = ([Parameters; 3]) { Parameters {}, Parameters { build_flags: ([string]) { "-buildmode=pie" } }, Parameters { build_flags: ([string]) { "-buildmode=pie" }, env: ([string]) { "GO_DEBUG_TEST_COREDUMP_FILTER=0x3f" } } }

function test_src_files(t: &testing::T) -> [string] {
    let (srcs, err) = filepath::glob("testdata/testprogs/*.go")
    if err != nil {
        t.skipf("failed to find sources: %v", err)
    }
    return srcs
}

export function test_versions(t: &testing::T) {
    t.skip("requires Go source layout and go.mod to build testprogs; X tree uses .x sources")
    t.run("goroot", function(t_1: &testing::T) {
        for test in variations {
            for src in test_src_files(t_1) {
                t_1.run(test.string() + "/" + filepath::base(src), function(t_2: &testing::T) {
                    let (p, _) = create_and_load_core(t_2, src, test.build_flags, test.env)
                    check_process(t_2, p)
                })
            }
        }
    })
}

export function test_objects(t: &testing::T) {
    t.skip("requires Go source layout and go.mod to build testprogs; X tree uses .x sources")
    const LARGE_OBJECT_THRESHOLD = 32768
    t.run("goroot", function(t_1: &testing::T) {
        for test in variations {
            t_1.run(test.string(), function(t_2: &testing::T) {
                t_2.run("bigslice.go", function(t_3: &testing::T) {
                    let (p, _) = create_and_load_core(t_3, "testdata/testprogs/bigslice.go", test.build_flags, test.env)
                    let mutable large_objects = 0
                    let mutable big_slice_elem_objects = 0
                    p.for_each_object(function(x: Object) -> boolean {
                        let siz = p.size(x)
                        let typ = type_name(p, x)
                        if siz >= LARGE_OBJECT_THRESHOLD {
                            large_objects += 1
                        }
                        when typ is {
                            "main.bigSliceElem" => {
                                big_slice_elem_objects += 1
                            }
                        }
                        return true
                    })
                    if large_objects != 3 {
                        t_3.errorf("expected exactly three object larger than %d, found %d", LARGE_OBJECT_THRESHOLD, large_objects)
                    }
                    {
                        let want = 3 * (32 << 10)
                        if big_slice_elem_objects != want {
                            t_3.errorf("expected exactly %d main.bigSliceElem objects, found %d", want, big_slice_elem_objects)
                        }
                    }
                })
                t_2.run("large.go", function(t_4: &testing::T) {
                    let (p_1, _) = create_and_load_core(t_4, "testdata/testprogs/large.go", test.build_flags, test.env)
                    let mutable large_objects_1 = 0
                    p_1.for_each_object(function(x_1: Object) -> boolean {
                        let siz_1 = p_1.size(x_1)
                        if siz_1 >= LARGE_OBJECT_THRESHOLD {
                            large_objects_1 += 1
                        }
                        return true
                    })
                    if large_objects_1 != 1 {
                        t_4.errorf("expected exactly one object larger than %d, found %d", LARGE_OBJECT_THRESHOLD, large_objects_1)
                    }
                })
                t_2.run("trees.go", function(t_5: &testing::T) {
                    let (p_2, _) = create_and_load_core(t_5, "testdata/testprogs/trees.go", test.build_flags, test.env)
                    let mutable n = 0
                    let mutable my_pair_objects = 0
                    let mutable any_node_objects = 0
                    let mutable type_safe_node_objects = 0
                    p_2.for_each_object(function(x_2: Object) -> boolean {
                        let typ_1 = type_name(p_2, x_2)
                        when typ_1 is {
                            "main.myPair" => {
                                my_pair_objects += 1
                            }
                            "main.anyNode" => {
                                any_node_objects += 1
                            }
                            "main.typeSafeNode[main.myPair]" => {
                                type_safe_node_objects += 1
                            }
                        }
                        n += 1
                        return true
                    })
                    if n < 10 {
                        t_5.errorf("#objects = %d, want >10", n)
                    }
                    const DEPTH = 5
                    const TS_TREES = 3
                    const AN_TREES = 2
                    const NODES = (1 << DEPTH) - 1
                    {
                        let want_1 = (TS_TREES * NODES) + (AN_TREES * NODES * 2)
                        if my_pair_objects != want_1 {
                            t_5.errorf("expected exactly %d main.myPair objects, found %d", want_1, my_pair_objects)
                        }
                    }
                    {
                        let want_2 = AN_TREES * NODES
                        if any_node_objects != want_2 {
                            t_5.errorf("expected exactly %d main.anyNode objects, found %d", want_2, any_node_objects)
                        }
                    }
                    {
                        let want_3 = TS_TREES * NODES
                        if type_safe_node_objects != want_3 {
                            t_5.errorf("expected exactly %d main.typeSafeNode[main.myPair] objects, found %d", want_3, type_safe_node_objects)
                        }
                    }
                })
            })
        }
    })
}

export function test_globals(t: &testing::T) {
    t.skip("requires Go source layout and go.mod to build testprogs; X tree uses .x sources")
    t.run("goroot", function(t_1: &testing::T) {
        for test in variations {
            t_1.run(test.string(), function(t_2: &testing::T) {
                t_2.run("globals.go", function(t_3: &testing::T) {
                    let (p, _) = create_and_load_core(t_3, "testdata/testprogs/globals.go", test.build_flags, test.env)
                    for g in p.globals() {
                        let mutable want: [boolean] = nil
                        when g.name is {
                            _ => {
                                continue
                            }
                            "main.string_" => {
                                want = ([boolean]) { true, false }
                            }
                            "main.slice" => {
                                want = ([boolean]) { true, false, false }
                            }
                            "main.struct_" => {
                                want = ([boolean]) { false, false, false, true, false, true, false, false }
                            }
                        }
                        let a = g.addr()
                        for (i, want_ptr) in want {
                            let got_ptr = p.is_ptr(a.add((i as int64) * p.process().ptr_size()))
                            if got_ptr != want_ptr {
                                t_3.errorf("IsPtr(%s+%d)=%v, want %v", g.name, (i as int64) * p.process().ptr_size(), got_ptr, want_ptr)
                            }
                        }
                    }
                })
            })
        }
    })
}

// typeName returns a string representing the type of this object.
function type_name(c: &Process, x: Object) -> string {
    let size = c.size(x)
    let (typ, repeat) = c.type(x)
    if typ == nil {
        return fmt::sprintf("unk%d", size)
    }
    let mutable name = typ.string()
    let n = size / typ.size
    if n > 1 {
        if repeat < n {
            name = fmt::sprintf("[%d+%d?]%s", repeat, n - repeat, name)
        } else {
            name = fmt::sprintf("[%d]%s", repeat, name)
        }
    }
    return name
}

export function test_reachable(t: &testing::T) {
    t.skip("requires Go source layout and go.mod to build testprogs; X tree uses .x sources")
    t.run("goroot", function(t_1: &testing::T) {
        for test in variations {
            t_1.run(test.string(), function(t_2: &testing::T) {
                let (p, output) = create_and_load_core(t_2, "testdata/testprogs/reachable.go", test.build_flags, test.env)
                let mutable addr_str: string = ""
                for line in strings::split_seq(output, "\n") {
                    {
                        let (s, ok) = strings::cut_prefix(line, "OBJPOINTER ")
                        if ok {
                            addr_str = s
                            break
                        }
                    }
                }
                if addr_str == "" {
                    t_2.fatalf("OBJPOINTER not found in output")
                }
                let (addr, err) = strconv::parse_uint(addr_str, 0, 64)
                if err != nil {
                    t_2.fatalf("can't parse %q as an object address: %v", addr_str, err)
                }
                let (obj, _) = p.find_object((addr as core_pkg::Address))
                if obj == 0 {
                    t_2.fatalf("can't find object at address %s", addr_str)
                }
                let mutable found_roots = ({string: integer})::new()
                let mutable num_paths: integer = 0
                let mutable num_global_roots: integer = 0
                for (r, chain) in p.reachable(obj) {
                    found_roots[r.name] += 1
                    num_paths += 1
                    if r.frame == nil {
                        num_global_roots += 1
                    }
                    if r.frame == nil {
                        t_2.logf("[global]")
                    } else {
                        t_2.logf("[goroutine]")
                    }
                    for (_, fr) in slices::backward(collect_frames(r.frame)) {
                        t_2.logf("0x%x %s", fr.pc(), fr.func().name())
                    }
                    let sb: strings::Builder = strings::Builder {}
                    fmt::fprintf(&sb, "\t%s\t", r.name)
                    for (i, o) in chain {
                        if i == 0 {
                            let mutable loc = "[reg/imm]"
                            if r.has_address() {
                                loc = ""
                                if r.frame != nil {
                                    loc += fmt::sprintf("[SP+0x%x]", r.addr() - r.frame.min())
                                }
                                loc += fmt::sprintf(" 0x%x", r.addr())
                            }
                            fmt::fprintf(&sb, "%s (%s%s)", loc, r.type.string(), obj_region_raw(r.type, 0, o.src_off))
                        }
                        fmt::fprintf(&sb, " → 0x%x (%s%s)", p.addr(o.dst), type_name(p, o.dst), obj_region(p, o.dst, o.dst_off))
                        if i != 0 {
                            let prev = chain[i - 1]
                            fmt::fprintf(&sb, " | %s → %s", obj_field(p, prev.dst, o.src_off), obj_region(p, o.dst, o.dst_off))
                        }
                    }
                    t_2.log(sb.string())
                }
                let expected_roots = ({string: integer}) { "main.gPlainMyObj": 1, "ref": 6, "otherRef": 4, "unk": 4 }
                let mutable total_roots: integer = 0
                for (name, want) in expected_roots {
                    {
                        let got = found_roots[name]
                        if got != want {
                            t_2.errorf("root %q: got %d paths, want %d", name, got, want)
                        }
                    }
                    total_roots += want
                }
                if num_paths != total_roots {
                    t_2.errorf("got %d total roots, want %d", num_paths, total_roots)
                }
                {
                    let (got_1, want_1) = (found_roots.length(), 4)
                    if got_1 != want_1 {
                        t_2.errorf("got %d unique roots (%v), want %d", got_1, slices::collect(maps::keys(found_roots)), want_1)
                    }
                }
                if num_global_roots != 1 {
                    t_2.errorf("got %d global roots, want 1", num_global_roots)
                }
            })
        }
    })
}

function collect_frames(mutable fr: &Frame) -> [&Frame] {
    let mutable frames: [&Frame] = nil
    while fr != nil {
        frames = frames.appending(fr)
        fr = fr.parent()
    }
    return frames
}

// typeFieldName returns the name of the field at offset off in t.
function type_field_name(t: &Type, off: int64) -> string {
    when t.kind is {
        KIND_BOOL | KIND_INT | KIND_UINT | KIND_FLOAT => {
            return ""
        }
        KIND_COMPLEX => {
            if off == 0 {
                return ".real"
            }
            return ".imag"
        }
        KIND_IFACE | KIND_EFACE => {
            if off == 0 {
                return ".type"
            }
            return ".data"
        }
        KIND_PTR | KIND_FUNC => {
            return ""
        }
        KIND_STRING => {
            if off == 0 {
                return ".ptr"
            }
            return ".len"
        }
        KIND_SLICE => {
            if off == 0 {
                return ".ptr"
            }
            if off <= (t.size / 2) {
                return ".len"
            }
            return ".cap"
        }
        KIND_ARRAY => {
            let s = t.elem.size
            let i = off / s
            return fmt::sprintf("[%d]%s", i, type_field_name(t.elem, off - (i * s)))
        }
        KIND_STRUCT => {
            for f in t.fields {
                if (f.off <= off) and (off < (f.off + f.type.size)) {
                    return "." + f.name + type_field_name(f.type, off - f.off)
                }
            }
        }
    }
    return ".???"
}

// Returns the name of the field at offset off in x.
function obj_field(c: &Process, x: Object, mutable off: int64) -> string {
    let (t, r) = c.type(x)
    if t == nil {
        return fmt::sprintf("f+0x%x", off)
    }
    let mutable s = ""
    if r > 1 {
        s = fmt::sprintf("[%d]", off / t.size)
        off %= t.size
    }
    return s + type_field_name(t, off)
}

function obj_region(c: &Process, x: Object, off: int64) -> string {
    let (t, r) = c.type(x)
    return obj_region_raw(t, r, off)
}

function obj_region_raw(t: &Type, r: int64, mutable off: int64) -> string {
    if t == nil {
        return fmt::sprintf("+0x%x", off)
    }
    if off == 0 {
        return ""
    }
    let mutable s = ""
    if r > 1 {
        s = fmt::sprintf("[%d]", off / t.size)
        off %= t.size
    }
    return s + type_field_name(t, off)
}
