// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package cfg holds configuration shared by multiple parts
// of the go command.

module cfg

import bytes
import context
import fmt
import x.build
import internal.buildcfg
import internal.cfg
import internal.platform
import io
import io.fs
import os
import path.filepath
import runtime
import strings
import sync
import time
import cmd.x.internal.fsys
import cmd.internal.pathcache
import unsafe as _

// Global build parameters (used during package load)
//x:linkname goos cmd/go/internal/cfg.Goos
export let mutable goos = env_or("GOOS", build::default.goos)
//x:linkname goarch cmd/go/internal/cfg.Goarch
export let mutable goarch = env_or("GOARCH", build::default.goarch)
//x:linkname exe_suffix_inner cmd/go/internal/cfg.ExeSuffix
export let mutable exe_suffix_inner = exe_suffix()
//x:linkname modules_enabled cmd/go/internal/cfg.ModulesEnabled
// ModulesEnabled specifies whether the go command is running
// in module-aware mode (as opposed to GOPATH mode).
// It is equal to modload.Enabled, but not all packages can import modload.
export let mutable modules_enabled: boolean

//x:linkname exe_suffix cmd/go/internal/cfg.exeSuffix
function exe_suffix() -> string {
    if goos == "windows" {
        return ".exe"
    }
    return ""
}

// Configuration for tools installed to GOROOT/bin.
// Normally these match runtime.GOOS and runtime.GOARCH,
// but when testing a cross-compiled cmd/go they will
// indicate the GOOS and GOARCH of the installed cmd/go
// rather than the test binary.
//x:linkname installed_goos cmd/go/internal/cfg.installedGOOS
let mutable installed_goos: string
//x:linkname installed_goarch cmd/go/internal/cfg.installedGOARCH
let mutable installed_goarch: string

//x:linkname tool_exe_suffix cmd/go/internal/cfg.ToolExeSuffix
// ToolExeSuffix returns the suffix for executables installed
// in build.ToolDir.
export function tool_exe_suffix() -> string {
    if installed_goos == "windows" {
        return ".exe"
    }
    return ""
}

// These are general "build flags" used by build and other commands.
//x:linkname build_a cmd/go/internal/cfg.BuildA
export let mutable build_a: boolean
//x:linkname build_buildmode cmd/go/internal/cfg.BuildBuildmode
export let mutable build_buildmode: string
//x:linkname build_buildvcs cmd/go/internal/cfg.BuildBuildvcs
export let build_buildvcs = "auto"
//x:linkname build_context cmd/go/internal/cfg.BuildContext
export let mutable build_context = default_context()
//x:linkname build_mod cmd/go/internal/cfg.BuildMod
export let mutable build_mod: string
//x:linkname build_mod_explicit cmd/go/internal/cfg.BuildModExplicit
export let mutable build_mod_explicit: boolean
//x:linkname build_mod_reason cmd/go/internal/cfg.BuildModReason
export let mutable build_mod_reason: string
//x:linkname build_linkshared cmd/go/internal/cfg.BuildLinkshared
export let mutable build_linkshared: boolean
//x:linkname build_m_san cmd/go/internal/cfg.BuildMSan
export let mutable build_m_san: boolean
//x:linkname build_a_san cmd/go/internal/cfg.BuildASan
export let mutable build_a_san: boolean
//x:linkname build_cover cmd/go/internal/cfg.BuildCover
export let mutable build_cover: boolean
//x:linkname build_cover_mode cmd/go/internal/cfg.BuildCoverMode
export let mutable build_cover_mode: string
//x:linkname build_cover_pkg cmd/go/internal/cfg.BuildCoverPkg
export let mutable build_cover_pkg: [string]
//x:linkname build_json cmd/go/internal/cfg.BuildJSON
export let mutable build_json: boolean
//x:linkname build_n cmd/go/internal/cfg.BuildN
export let mutable build_n: boolean
//x:linkname build_o cmd/go/internal/cfg.BuildO
export let mutable build_o: string
//x:linkname build_p cmd/go/internal/cfg.BuildP
export let build_p = runtime::gomaxprocs(0)
//x:linkname build_pgo cmd/go/internal/cfg.BuildPGO
export let mutable build_pgo: string
//x:linkname build_pkgdir cmd/go/internal/cfg.BuildPkgdir
export let mutable build_pkgdir: string
//x:linkname build_race cmd/go/internal/cfg.BuildRace
export let mutable build_race: boolean
//x:linkname build_toolexec cmd/go/internal/cfg.BuildToolexec
export let mutable build_toolexec: [string]
//x:linkname build_toolchain_name cmd/go/internal/cfg.BuildToolchainName
export let mutable build_toolchain_name: string
//x:linkname build_toolchain_compiler cmd/go/internal/cfg.BuildToolchainCompiler
export let mutable build_toolchain_compiler: () -> string
//x:linkname build_toolchain_linker cmd/go/internal/cfg.BuildToolchainLinker
export let mutable build_toolchain_linker: () -> string
//x:linkname build_trimpath cmd/go/internal/cfg.BuildTrimpath
export let mutable build_trimpath: boolean
//x:linkname build_v cmd/go/internal/cfg.BuildV
export let mutable build_v: boolean
//x:linkname build_work cmd/go/internal/cfg.BuildWork
export let mutable build_work: boolean
//x:linkname build_x cmd/go/internal/cfg.BuildX
export let mutable build_x: boolean
//x:linkname mod_cache_rw cmd/go/internal/cfg.ModCacheRW
export let mutable mod_cache_rw: boolean
//x:linkname mod_file cmd/go/internal/cfg.ModFile
export let mutable mod_file: string
//x:linkname cmd_name cmd/go/internal/cfg.CmdName
export let mutable cmd_name: string
//x:linkname debug_actiongraph cmd/go/internal/cfg.DebugActiongraph
export let mutable debug_actiongraph: string
//x:linkname debug_trace cmd/go/internal/cfg.DebugTrace
export let mutable debug_trace: string
//x:linkname debug_runtime_trace cmd/go/internal/cfg.DebugRuntimeTrace
export let mutable debug_runtime_trace: string
//x:linkname go_path_error cmd/go/internal/cfg.GoPathError
// GoPathError is set when GOPATH is not set. it contains an
// explanation why GOPATH is unset.
export let mutable go_path_error: string
//x:linkname gopath_changed cmd/go/internal/cfg.GOPATHChanged
export let mutable gopath_changed: boolean
//x:linkname cx_changed cmd/go/internal/cfg.CXChanged
export let mutable cx_changed: boolean

//x:linkname default_context cmd/go/internal/cfg.defaultContext
function default_context() -> build::Context {
    let ctxt = build::default
    ctxt.join_path_field = filepath::join
    (ctxt.gopath_field, gopath_changed) = env_or_and_changed("GOPATH", gopath(ctxt))
    ctxt.goos = goos
    ctxt.goarch = goarch
    let mutable save: [string] = nil
    for tag in ctxt.tool_tags {
        if not strings::has_prefix(tag, "goexperiment.") {
            save = save.appending(tag)
        }
    }
    ctxt.tool_tags = save
    let mutable default_cx_enabled = false
    if buildcfg::DEFAULT_CX_ENABLED == "1" {
        default_cx_enabled = true
    } else if buildcfg::DEFAULT_CX_ENABLED == "0" {
    } else if (runtime::GOARCH == ctxt.goarch) and (runtime::GOOS == ctxt.goos) {
        default_cx_enabled = platform::cx_supported(ctxt.goos, ctxt.goarch)
        if ctxt.cx_enabled {
            if os::getenv("CC") == "" {
                let cc = default_cc(ctxt.goos, ctxt.goarch)
                {
                    let (_, err) = pathcache::look_path(cc)
                    if err != nil {
                        default_cx_enabled = false
                    }
                }
            }
        }
    }
    ctxt.cx_enabled = default_cx_enabled
    {
        let v = getenv("CX_ENABLED")
        if (v == "0") or (v == "1") {
            ctxt.cx_enabled = v[0] == '1'
        }
    }
    cx_changed = ctxt.cx_enabled != default_cx_enabled
    ctxt.open_file_field = function(path: string) -> (io::ReadCloser, Error) {
        return fsys::open(path)
    }
    ctxt.read_dir_field = function(path_inner: string) -> ([fs::FileInfo], Error) {
        let (dirs, err_inner) = fsys::read_dir(path_inner)
        let infos = [fs::FileInfo]::with_length(dirs.length())
        for (i, dir) in dirs {
            infos[i] = &DirInfo { dir: dir }
        }
        return (infos, err_inner)
    }
    ctxt.is_dir_field = function(path_inner_2: string) -> boolean {
        let (is_dir, err_inner_2) = fsys::is_dir(path_inner_2)
        return (err_inner_2 == nil) and is_dir
    }
    return ctxt
}

function init() {
    set_goroot(getenv("GOROOT"), false)
}

//x:linkname force_host cmd/go/internal/cfg.ForceHost
// ForceHost forces GOOS and GOARCH to runtime.GOOS and runtime.GOARCH.
// This is used by go tool to build tools for the go command's own
// GOOS and GOARCH.
export function force_host() {
    goos = runtime::GOOS
    goarch = runtime::GOARCH
    exe_suffix_inner = exe_suffix()
    go386 = buildcfg::DEFAULT_GO386
    goamd64 = buildcfg::DEFAULT_GOAMD64
    goarm = buildcfg::DEFAULT_GOARM
    goarm64 = buildcfg::DEFAULT_GOARM64
    gomips = buildcfg::DEFAULT_GOMIPS
    gomips64 = buildcfg::DEFAULT_GOMIPS64
    goppc64 = buildcfg::DEFAULT_GOPPC64
    goriscv64 = buildcfg::DEFAULT_GORISCV64
    gowasm = ""
    build_context = default_context()
    set_goroot(getenv("GOROOT"), false)
    compute_experiment()
}

//x:linkname set_goroot cmd/go/internal/cfg.SetGOROOT
// SetGOROOT sets GOROOT and associated variables to the given values.
//
// If isTestGo is true, build.ToolDir is set based on the TESTGO_GOHOSTOS and
// TESTGO_GOHOSTARCH environment variables instead of runtime.GOOS and
// runtime.GOARCH.
export function set_goroot(goroot_inner: string, is_test_go: boolean) {
    build_context.goroot = goroot_inner
    goroot = goroot_inner
    if goroot_inner == "" {
        goroo_tbin = ""
        goroo_tpkg = ""
        goroo_tsrc = ""
    } else {
        goroo_tbin = filepath::join(goroot_inner, "bin")
        goroo_tpkg = filepath::join(goroot_inner, "pkg")
        goroo_tsrc = filepath::join(goroot_inner, "src")
    }
    installed_goos = runtime::GOOS
    installed_goarch = runtime::GOARCH
    if is_test_go {
        {
            let test_os = os::getenv("TESTGO_GOHOSTOS")
            if test_os != "" {
                installed_goos = test_os
            }
        }
        {
            let test_arch = os::getenv("TESTGO_GOHOSTARCH")
            if test_arch != "" {
                installed_goarch = test_arch
            }
        }
    }
    if runtime::COMPILER != "gccgo" {
        if goroot_inner == "" {
            build::tool_dir = ""
        } else {
            build::tool_dir = filepath::join(goroo_tpkg, "tool", installed_goos + "_" + installed_goarch)
        }
    }
}

// Experiment configuration.
//x:linkname raw_goexperiment cmd/go/internal/cfg.RawGOEXPERIMENT
// RawGOEXPERIMENT is the GOEXPERIMENT value set by the user.
export let raw_goexperiment = env_or("GOEXPERIMENT", buildcfg::DEFAULT_GOEXPERIMENT)
//x:linkname clean_goexperiment cmd/go/internal/cfg.CleanGOEXPERIMENT
// CleanGOEXPERIMENT is the minimal GOEXPERIMENT value needed to reproduce the
// experiments enabled by RawGOEXPERIMENT.
export let mutable clean_goexperiment = raw_goexperiment
//x:linkname experiment cmd/go/internal/cfg.Experiment
export let mutable experiment: &buildcfg::ExperimentFlags
//x:linkname experiment_err cmd/go/internal/cfg.ExperimentErr
export let mutable experiment_err: Error

function init() {
    compute_experiment()
}

//x:linkname compute_experiment cmd/go/internal/cfg.computeExperiment
function compute_experiment() {
    (experiment, experiment_err) = buildcfg::parse_goexperiment(goos, goarch, raw_goexperiment)
    if experiment_err != nil {
        return
    }
    clean_goexperiment = experiment.string()
    let exps = experiment.enabled()
    let mutable exp_tags = [string]::with_capacity(exps.length() + build_context.tool_tags.length())
    for exp in exps {
        exp_tags = exp_tags.appending("goexperiment." + exp)
    }
    build_context.tool_tags = exp_tags.extend(build_context.tool_tags)
}

// An EnvVar is an environment variable Name=Value.
export struct EnvVar {
    export name: string,
    export value: string,
    export changed: boolean,
}

//x:linkname orig_env cmd/go/internal/cfg.OrigEnv
// OrigEnv is the original environment of the program at startup.
export let mutable orig_env: [string]

//x:linkname cmd_env cmd/go/internal/cfg.CmdEnv
// CmdEnv is the new environment for running go tool commands.
// User binaries (during go test or go run) are run with OrigEnv,
// not CmdEnv.
export let mutable cmd_env: [EnvVar]

//x:linkname env_cache cmd/go/internal/cfg.envCache
let mutable env_cache: struct { once: sync::Once, m: {string: string}, goroot: {string: string} }

let go_to_x_env_inner: {string: string} = {
    "GO111MODULE": "X111MODULE",
    "GO386": "X386",
    "GOAMD64": "XAMD64",
    "GOARCH": "XARCH",
    "GOARM": "XARM",
    "GOARM64": "XARM64",
    "GOAUTH": "XAUTH",
    "GOBIN": "XBIN",
    "GOCACHE": "XCACHE",
    "GOCACHEPROG": "XCACHEPROG",
    "GODEBUG": "XDEBUG",
    "GOENV": "XENV",
    "GOEXE": "XEXE",
    "GOEXPERIMENT": "XEXPERIMENT",
    "GOFIPS140": "XFIPS140",
    "GOFLAGS": "XFLAGS",
    "GOGCCFLAGS": "XGCCFLAGS",
    "GOHOSTARCH": "XHOSTARCH",
    "GOHOSTOS": "XHOSTOS",
    "GOINSECURE": "XINSECURE",
    "GOMIPS": "XMIPS",
    "GOMIPS64": "XMIPS64",
    "GOMOD": "XMOD",
    "GOMODCACHE": "XMODCACHE",
    "GONOPROXY": "XNOPROXY",
    "GONOSUMDB": "XNOSUMDB",
    "GOOS": "XOS",
    "GOPACKAGESDRIVER": "XPACKAGESDRIVER",
    "GOPATH": "XPATH",
    "GOPPC64": "XPPC64",
    "GOPRIVATE": "XPRIVATE",
    "GOPROXY": "XPROXY",
    "GORISCV64": "XRISCV64",
    "GOROOT": "XROOT",
    "GOSUMDB": "XSUMDB",
    "GOTELEMETRY": "XTELEMETRY",
    "GOTELEMETRYDIR": "XTELEMETRYDIR",
    "GOTMPDIR": "XTMPDIR",
    "GOTOOLCHAIN": "XTOOLCHAIN",
    "GOTOOLDIR": "XTOOLDIR",
    "GOVCS": "XVCS",
    "GOVERSION": "XVERSION",
    "GOWASM": "XWASM",
    "GOWORK": "XWORK",
}

let x_to_go_env = function() -> {string: string} {
    let mutable m = ({string: string})::with_capacity(go_to_x_env_inner.length())
    for (k, v) in go_to_x_env_inner {
        m[v] = k
    }
    return m
}()

// go_to_x_env returns the X* display/env name corresponding to a canonical GO* key.
export function go_to_x_env(key: string) -> string {
    {
        let (x, ok) = go_to_x_env_inner[key]
        if ok {
            return x
        }
    }
    return key
}

// canonical_env_key normalizes an X* environment key to its canonical internal key.
export function canonical_env_key(key: string) -> string {
    {
        let (g, ok) = x_to_go_env[key]
        if ok {
            return g
        }
    }
    return key
}

//x:linkname env_file cmd/go/internal/cfg.EnvFile
// EnvFile returns the name of the Go environment configuration file,
// and reports whether the effective value differs from the default.
export function env_file() -> (string, boolean, Error) {
    for k in ([string]) { "XENV", "GOENV" } {
        {
            let file = os::getenv(k)
            if file != "" {
                if file == "off" {
                    return ("", false, fmt::errorf("%s=off", k))
                }
                return (file, true, nil)
            }
        }
    }
    let (dir, err) = os::user_config_dir()
    if err != nil {
        return ("", false, err)
    }
    if dir == "" {
        return ("", false, fmt::errorf("missing user-config dir"))
    }
    return (filepath::join(dir, "x/env"), false, nil)
}

//x:linkname init_env_cache cmd/go/internal/cfg.initEnvCache
function init_env_cache() {
    env_cache.m = {string: string}::new()
    env_cache.goroot = {string: string}::new()
    {
        let (file, _, _) = env_file()
        if file != "" {
            read_env_file(file, "user")
        }
    }
    let goroot_inner = find_goroot(env_cache.m["GOROOT"])
    if goroot_inner != "" {
        let xenv_path = filepath::join(goroot_inner, "x.env")
        {
            let (_, err_inner) = os::stat(xenv_path)
            if err_inner == nil {
                read_env_file(xenv_path, "GOROOT")
            } else {
                read_env_file(filepath::join(goroot_inner, "go.env"), "GOROOT")
            }
        }
    }
    env_cache.m["GOROOT"] = goroot_inner
}

//x:linkname read_env_file cmd/go/internal/cfg.readEnvFile
function read_env_file(file: string, source: string) {
    if file == "" {
        return
    }
    let (mutable data, err) = os::read_file(file)
    if err != nil {
        return
    }
    while data.length() > 0 {
        let mutable line = data
        let mutable i = bytes::index_byte(data, '\n')
        if i >= 0 {
            (line, data) = (line[..<i], data[i + 1..])
        } else {
            data = nil
        }
        i = bytes::index_byte(line, '=')
        if (i < 0) or (line[0] < 'A') or ('Z' < line[0]) {
            continue
        }
        let key_str = canonical_env_key((line[..<i] as string))
        let val = (line[i + 1..] as string)
        if source == "GOROOT" {
            env_cache.goroot[key_str] = val
            {
                let (_, ok) = env_cache.m[key_str]
                if ok {
                    continue
                }
            }
        }
        env_cache.m[key_str] = val
    }
}

//x:linkname getenv cmd/go/internal/cfg.Getenv
// Getenv gets the value for the configuration key.
// It consults the operating system environment
// and then the go/env file.
// If Getenv is called for a key that cannot be set
// in the go/env file (for example GODEBUG), it panics.
// This ensures that CanGetenv is accurate, so that
// 'go env -w' stays in sync with what Getenv can retrieve.
export function getenv(mutable key: string) -> string {
    key = canonical_env_key(key)
    if not can_getenv(key) {
        when key is {
            "CX_TEST_ALLOW", "CX_TEST_DISALLOW", "CX_test_ALLOW", "CX_test_DISALLOW" => {
            }
            _ => {
                panic("internal error: invalid Getenv " + key)
            }
        }
    }
    {
        let x_key = go_to_x_env_inner[key]
        if x_key != "" {
            {
                let val = os::getenv(x_key)
                if val != "" {
                    return val
                }
            }
        }
    }
    let val = os::getenv(key)
    if val != "" {
        return val
    }
    env_cache.once.do(init_env_cache)
    return env_cache.m[key]
}

//x:linkname can_getenv cmd/go/internal/cfg.CanGetenv
// CanGetenv reports whether key is a valid go/env configuration key.
export function can_getenv(mutable key: string) -> boolean {
    key = canonical_env_key(key)
    env_cache.once.do(init_env_cache)
    {
        let (_, ok) = env_cache.m[key]
        if ok {
            return true
        }
    }
    return strings::contains(cfg::KNOWN_ENV, "\t" + key + "\n")
}

//x:linkname goroot cmd/go/internal/cfg.GOROOT
export let mutable goroot: string
//x:linkname goroo_tbin cmd/go/internal/cfg.GOROOTbin
// Either empty or produced by filepath.Join(GOROOT, …).
export let mutable goroo_tbin: string
//x:linkname goroo_tpkg cmd/go/internal/cfg.GOROOTpkg
export let mutable goroo_tpkg: string
//x:linkname goroo_tsrc cmd/go/internal/cfg.GOROOTsrc
export let mutable goroo_tsrc: string
export let (gobin, gobin_changed) = env_or_and_changed("GOBIN", "")
export let (gocacheprog, gocacheprog_changed) = env_or_and_changed("GOCACHEPROG", "")
export let (gomodcache, gomodcache_changed) = env_or_and_changed("GOMODCACHE", gopath_dir("pkg/mod"))
// Used in envcmd.MkEnv and build ID computations.
export let (mutable goarm64, go_arm64_changed) = env_or_and_changed("GOARM64", buildcfg::DEFAULT_GOARM64)
export let (mutable goarm, go_arm_changed) = env_or_and_changed("GOARM", buildcfg::DEFAULT_GOARM)
export let (mutable go386, go386_changed) = env_or_and_changed("GO386", buildcfg::DEFAULT_GO386)
export let (mutable goamd64, go_amd64_changed) = env_or_and_changed("GOAMD64", buildcfg::DEFAULT_GOAMD64)
export let (mutable gomips, go_mips_changed) = env_or_and_changed("GOMIPS", buildcfg::DEFAULT_GOMIPS)
export let (mutable gomips64, go_mips64_changed) = env_or_and_changed("GOMIPS64", buildcfg::DEFAULT_GOMIPS64)
export let (mutable goppc64, go_ppc64_changed) = env_or_and_changed("GOPPC64", buildcfg::DEFAULT_GOPPC64)
export let (mutable goriscv64, go_riscv64_changed) = env_or_and_changed("GORISCV64", buildcfg::DEFAULT_GORISCV64)
export let (mutable gowasm, go_wasm_changed) = env_or_and_changed("GOWASM", fmt::sprint(buildcfg::gowasm_inner))
export let (gofips140, gofips140_changed) = env_or_and_changed("GOFIPS140", buildcfg::DEFAULT_GOFIPS140)
export let (goproxy, goproxy_changed) = env_or_and_changed("GOPROXY", "")
export let (gosumdb, gosumdb_changed) = env_or_and_changed("GOSUMDB", "")
//x:linkname goprivate cmd/go/internal/cfg.GOPRIVATE
export let goprivate = getenv("GOPRIVATE")
export let (gonoproxy, gonoproxy_changed) = env_or_and_changed("GONOPROXY", goprivate)
export let (gonosumdb, gonosumdb_changed) = env_or_and_changed("GONOSUMDB", goprivate)
//x:linkname goinsecure cmd/go/internal/cfg.GOINSECURE
export let goinsecure = getenv("GOINSECURE")
//x:linkname govcs cmd/go/internal/cfg.GOVCS
export let govcs = getenv("GOVCS")
export let (goauth, goauth_changed) = env_or_and_changed("GOAUTH", "netrc")

//x:linkname env_or_and_changed cmd/go/internal/cfg.EnvOrAndChanged
// EnvOrAndChanged returns the environment variable value
// and reports whether it differs from the default value.
export function env_or_and_changed(name: string, def: string) -> (string, boolean) {
    let mutable v: string = ""
    let mutable changed: boolean = false
    let val = getenv(name)
    if val != "" {
        v = val
        {
            let (g, ok) = env_cache.goroot[name]
            if ok {
                changed = val != g
            } else {
                changed = val != def
            }
        }
        return (v, changed)
    }
    return (def, false)
}

//x:linkname sumdb_dir cmd/go/internal/cfg.SumdbDir
export let sumdb_dir = gopath_dir("pkg/sumdb")

//x:linkname get_arch_env cmd/go/internal/cfg.GetArchEnv
// GetArchEnv returns the name and setting of the
// GOARCH-specific architecture environment variable.
// If the current architecture has no GOARCH-specific variable,
// GetArchEnv returns empty key and value.
export function get_arch_env() -> (string, string, boolean) {
    when goarch is {
        "arm" => {
            return ("GOARM", goarm, go_arm_changed)
        }
        "arm64" => {
            return ("GOARM64", goarm64, go_arm64_changed)
        }
        "386" => {
            return ("GO386", go386, go386_changed)
        }
        "amd64" => {
            return ("GOAMD64", goamd64, go_amd64_changed)
        }
        "mips", "mipsle" => {
            return ("GOMIPS", gomips, go_mips_changed)
        }
        "mips64", "mips64le" => {
            return ("GOMIPS64", gomips64, go_mips64_changed)
        }
        "ppc64", "ppc64le" => {
            return ("GOPPC64", goppc64, go_ppc64_changed)
        }
        "riscv64" => {
            return ("GORISCV64", goriscv64, go_riscv64_changed)
        }
        "wasm" => {
            return ("GOWASM", gowasm, go_wasm_changed)
        }
    }
    return ("", "", false)
}

//x:linkname env_or cmd/go/internal/cfg.envOr
// envOr returns Getenv(key) if set, or else def.
function env_or(key: string, def: string) -> string {
    let mutable val = getenv(key)
    if val == "" {
        val = def
    }
    return val
}

//x:linkname find_goroot cmd/go/internal/cfg.findGOROOT
// findGOROOT returns the GOROOT value, using either an explicitly
// provided environment variable, a GOROOT that contains the current
// os.Executable value, or else the GOROOT that the binary was built
// with from runtime.GOROOT().
//
// There is a copy of this code in x/tools/cmd/godoc/goroot.go.
function find_goroot(mutable env: string) -> string {
    if env == "" {
        env = os::getenv("XROOT")
        if env == "" {
            env = os::getenv("GOROOT")
        }
    }
    if env != "" {
        return filepath::clean(env)
    }
    let mutable def = ""
    {
        let r = runtime::goroot()
        if r != "" {
            def = filepath::clean(r)
        }
    }
    if runtime::COMPILER == "gccgo" {
        return def
    }
    let canonical = function(dir: string) -> string {
        if is_same_dir(def, dir) {
            return def
        }
        return dir
    }
    let (mutable exe, mutable err) = os::executable()
    if err == nil {
        (exe, err) = filepath::abs(exe)
        if err == nil {
            {
                let dir_inner = filepath::join(exe, "../..")
                if is_goroot(dir_inner) {
                    return canonical(dir_inner)
                }
            }
            {
                let dir_inner_2 = filepath::join(exe, "../../..")
                if is_goroot(dir_inner_2) {
                    return canonical(dir_inner_2)
                }
            }
            (exe, err) = filepath::eval_symlinks(exe)
            if err == nil {
                {
                    let dir_inner_3 = filepath::join(exe, "../..")
                    if is_goroot(dir_inner_3) {
                        return canonical(dir_inner_3)
                    }
                }
                {
                    let dir_inner_4 = filepath::join(exe, "../../..")
                    if is_goroot(dir_inner_4) {
                        return canonical(dir_inner_4)
                    }
                }
            }
        }
    }
    return def
}

//x:linkname is_same_dir cmd/go/internal/cfg.isSameDir
// isSameDir reports whether dir1 and dir2 are the same directory.
function is_same_dir(dir1: string, dir2: string) -> boolean {
    if dir1 == dir2 {
        return true
    }
    let (info1, err1) = os::stat(dir1)
    let (info2, err2) = os::stat(dir2)
    return (err1 == nil) and (err2 == nil) and os::same_file(info1, info2)
}

//x:linkname is_goroot cmd/go/internal/cfg.isGOROOT
// isGOROOT reports whether path looks like a GOROOT.
//
// It does this by looking for the path/pkg/tool directory,
// which is necessary for useful operation of the cmd/go tool,
// and is not typically present in a GOPATH.
//
// There is a copy of this code in x/tools/cmd/godoc/goroot.go.
function is_goroot(path: string) -> boolean {
    let (stat, err) = os::stat(filepath::join(path, "pkg", "tool"))
    if err != nil {
        return false
    }
    return stat.is_dir()
}

//x:linkname gopath_dir cmd/go/internal/cfg.gopathDir
function gopath_dir(rel: string) -> string {
    let list = filepath::split_list(build_context.gopath_field)
    if (list.length() == 0) or (list[0] == "") {
        return ""
    }
    return filepath::join(list[0], rel)
}

// Keep consistent with go/build.defaultGOPATH.
function gopath(ctxt: build::Context) -> string {
    if ctxt.gopath_field.length() > 0 {
        return ctxt.gopath_field
    }
    let mutable env = "HOME"
    if runtime::GOOS == "windows" {
        env = "USERPROFILE"
    } else if runtime::GOOS == "plan9" {
        env = "home"
    }
    {
        let home = os::getenv(env)
        if home != "" {
            let def = filepath::join(home, "x")
            if filepath::clean(def) == filepath::clean(runtime::goroot()) {
                go_path_error = "cannot set XROOT as XPATH"
            }
            return ""
        }
    }
    go_path_error = fmt::sprintf("%s is not set", env)
    return ""
}

//x:linkname with_build_x_writer cmd/go/internal/cfg.WithBuildXWriter
// WithBuildXWriter returns a Context in which BuildX output is written
// to given io.Writer.
export function with_build_x_writer(ctx: context::Context, x_log: io::Writer) -> context::Context {
    return context::with_value(ctx, BuildXContextKey {}, x_log)
}

struct BuildXContextKey {
}

//x:linkname build_x_writer cmd/go/internal/cfg.BuildXWriter
// BuildXWriter returns nil if BuildX is false, or
// the writer to which BuildX output should be written otherwise.
export function build_x_writer(ctx: context::Context) -> (io::Writer, boolean) {
    if not build_x {
        return (nil, false)
    }
    {
        let v = ctx.value(BuildXContextKey {})
        if v != nil {
            return (assert_as<io::Writer>(v), true)
        }
    }
    return (os::stderr, true)
}

// A dirInfo implements fs.FileInfo from fs.DirEntry.
// We know that go/build doesn't use the non-DirEntry parts,
// so we can panic instead of doing difficult work.
struct DirInfo {
    dir: fs::DirEntry,
}

export function (d: &DirInfo).name() -> string {
    return d.dir.name()
}

export function (d: &DirInfo).is_dir() -> boolean {
    return d.dir.is_dir()
}

export function (d: &DirInfo).mode() -> fs::FileMode {
    return d.dir.type()
}

export function (d: &DirInfo).size() -> int64 {
    panic("dirInfo.Size")
}

export function (d: &DirInfo).mod_time() -> time::Time {
    panic("dirInfo.ModTime")
}

export function (d: &DirInfo).sys() -> any {
    panic("dirInfo.Sys")
}
