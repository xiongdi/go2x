// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package modload provides module and package loading functionality.

module modload

import bytes
import context
import errors
import fmt
import internal.godebugs
import internal.lazyregexp
import io
import maps
import os
import path
import path.filepath
import slices
import strconv
import strings
import sync
import cmd.x.internal.base
import cmd.x.internal.cfg
import cmd.x.internal.fips140
import cmd.x.internal.fsys
import cmd.x.internal.gover
import cmd.x.internal.lockedfile
import cmd.x.internal.modfetch
import cmd.x.internal.search
import "golang.org/x/mod/modfile"
import "golang.org/x/mod/module" as module_val
import unsafe as _

//x:linkname explicit_write_go_mod cmd/go/internal/modload.ExplicitWriteGoMod
// Variables set by other packages.
//
// TODO(#40775): See if these can be plumbed as explicit parameters.
// ExplicitWriteGoMod prevents LoadPackages, ListModules, and other functions
// from updating go.mod and go.sum or reporting errors when updates are
// needed. A package should set this if it would cause go.mod to be written
// multiple times (for example, 'go get' calls LoadPackages multiple times) or
// if it needs some other operation to be successful before go.mod and go.sum
// can be written (for example, 'go mod download' must download modules before
// adding sums to go.sum). Packages that set this are responsible for calling
// WriteGoMod explicitly.
export let mutable explicit_write_go_mod: boolean

// Variables set in Init.
let mutable gopath: string

//x:linkname enter_module cmd/go/internal/modload.EnterModule
// EnterModule resets MainModules and requirements to refer to just this one module.
export function enter_module(ld: &Loader, ctx: context::Context, enter_modroot: string) {
    ld.main_modules = nil
    ld.requirements = nil
    ld.work_file_path = ""
    ld.fetcher().reset()
    ld.mod_roots = [string] { enter_modroot }
    load_mod_file(ld, ctx)
}

//x:linkname enter_workspace cmd/go/internal/modload.EnterWorkspace
// EnterWorkspace enters workspace mode from module mode, applying the updated requirements to the main
// module to that module in the workspace. There should be no calls to any of the exported
// functions of the modload package running concurrently with a call to EnterWorkspace as
// EnterWorkspace will modify the global state they depend on in a non-thread-safe way.
export function enter_workspace(ld: &Loader, ctx: context::Context) -> (() -> unit, Error) {
    let mutable err: Error = nil
    let mm = ld.main_modules.must_get_single_main_module(ld)
    let (_, _, updatedmodfile, _tmp) = update_go_mod_from_reqs(ld, ctx, WriteOpts {})
    err = _tmp
    if err != nil {
        return (nil, err)
    }
    let oldstate = ld.set_state(new_loader())
    ld.force_use_modules = true
    ld.init_workfile()
    load_mod_file(ld, ctx)
    *ld.main_modules.mod_file(mm) = *updatedmodfile
    ld.requirements = requirements_from_mod_files(ld, ctx, ld.main_modules.work_file_field, slices::collect(maps::values(ld.main_modules.mod_files)), nil)
    return (function() {
        ld.set_state(oldstate)
    }, nil)
}

export struct MainModuleSet {
    versions_field: [module_val::Version],
    mod_root_field: {module_val::Version: string},
    path_prefix_field: {module_val::Version: string},
    in_goroot_src_field: {module_val::Version: boolean},
    mod_files: {module_val::Version: &modfile::File},
    tools_field: {string: boolean},
    mod_containing_cwd_field: module_val::Version,
    work_file_field: &modfile::WorkFile,
    work_file_replace_map_field: {module_val::Version: module_val::Version},
    highest_replaced_field: {string: string},
    index_mu: sync::RWMutex,
    indices: {module_val::Version: &ModFileIndex},
}

export function (mms: &MainModuleSet).path_prefix(m: module_val::Version) -> string {
    return mms.path_prefix_field[m]
}

// Versions returns the module.Version values of each of the main modules.
// For each of them, the Path fields are ordinary module paths and the Version
// fields are empty strings.
// Callers should not modify the returned slice.
export function (mms: &MainModuleSet).versions() -> [module_val::Version] {
    if mms == nil {
        return nil
    }
    return mms.versions_field
}

// Tools returns the tools defined by all the main modules.
// The key is the absolute package path of the tool.
export function (mms: &MainModuleSet).tools() -> {string: boolean} {
    if mms == nil {
        return nil
    }
    return mms.tools_field
}

export function (mms: &MainModuleSet).contains(path_inner: string) -> boolean {
    if mms == nil {
        return false
    }
    for v in mms.versions_field {
        if v.path == path_inner {
            return true
        }
    }
    return false
}

export function (mms: &MainModuleSet).mod_root(m: module_val::Version) -> string {
    if mms == nil {
        return ""
    }
    return mms.mod_root_field[m]
}

export function (mms: &MainModuleSet).in_goroot_src(m: module_val::Version) -> boolean {
    if mms == nil {
        return false
    }
    return mms.in_goroot_src_field[m]
}

function (mms: &MainModuleSet).must_get_single_main_module(ld: &Loader) -> module_val::Version {
    let (mm, err) = mms.get_single_main_module(ld)
    if err != nil {
        panic(err)
    }
    return mm
}

function (mms: &MainModuleSet).get_single_main_module(ld: &Loader) -> (module_val::Version, Error) {
    if (mms == nil) or (mms.versions_field.length() == 0) {
        return (module_val::Version {}, errors::new("internal error: mustGetSingleMainModule called in context with no main modules"))
    }
    if mms.versions_field.length() != 1 {
        if ld.in_workspace_mode() {
            return (module_val::Version {}, errors::new("internal error: mustGetSingleMainModule called in workspace mode"))
        } else {
            return (module_val::Version {}, errors::new("internal error: multiple main modules present outside of workspace mode"))
        }
    }
    return (mms.versions_field[0], nil)
}

export function (mms: &MainModuleSet).get_single_index_or_nil(ld: &Loader) -> &ModFileIndex {
    if mms == nil {
        return nil
    }
    if mms.versions_field.length() == 0 {
        return nil
    }
    return mms.indices[mms.must_get_single_main_module(ld)]
}

export function (mms: &MainModuleSet).index(m: module_val::Version) -> &ModFileIndex {
    mms.index_mu.r_lock()
    defer mms.index_mu.r_unlock()
    return mms.indices[m]
}

export function (mms: &MainModuleSet).set_index(m: module_val::Version, index: &ModFileIndex) {
    mms.index_mu.lock()
    defer mms.index_mu.unlock()
    mms.indices[m] = index
}

export function (mms: &MainModuleSet).mod_file(m: module_val::Version) -> &modfile::File {
    return mms.mod_files[m]
}

export function (mms: &MainModuleSet).work_file() -> &modfile::WorkFile {
    return mms.work_file_field
}

export function (mms: &MainModuleSet).len() -> integer {
    if mms == nil {
        return 0
    }
    return mms.versions_field.length()
}

// ModContainingCWD returns the main module containing the working directory,
// or module.Version{} if none of the main modules contain the working
// directory.
export function (mms: &MainModuleSet).mod_containing_cwd() -> module_val::Version {
    return mms.mod_containing_cwd_field
}

export function (mms: &MainModuleSet).highest_replaced() -> {string: string} {
    return mms.highest_replaced_field
}

// GoVersion returns the go version set on the single module, in module mode,
// or the go.work file in workspace mode.
export function (mms: &MainModuleSet).go_version(ld: &Loader) -> string {
    if ld.in_workspace_mode() {
        return gover::from_go_work(mms.work_file_field)
    }
    if (mms != nil) and (mms.versions_field.length() == 1) {
        let f = mms.mod_file(mms.must_get_single_main_module(ld))
        if f == nil {
            return gover::local()
        }
        return gover::from_go_mod(f)
    }
    return gover::DEFAULT_GO_MOD_VERSION
}

// Godebugs returns the godebug lines set on the single module, in module mode,
// or on the go.work file in workspace mode.
// The caller must not modify the result.
export function (mms: &MainModuleSet).godebugs(ld: &Loader) -> [&modfile::Godebug] {
    if ld.in_workspace_mode() {
        if mms.work_file_field != nil {
            return mms.work_file_field.godebug
        }
        return nil
    }
    if (mms != nil) and (mms.versions_field.length() == 1) {
        let f = mms.mod_file(mms.must_get_single_main_module(ld))
        if f == nil {
            return nil
        }
        return f.godebug
    }
    return nil
}

export function (mms: &MainModuleSet).work_file_replace_map() -> {module_val::Version: module_val::Version} {
    return mms.work_file_replace_map_field
}

export newtype Root = integer

// AutoRoot is the default for most commands. modload.Init will look for
// a go.mod file in the current directory or any parent. If none is found,
// modules may be disabled (GO111MODULE=auto) or commands may run in a
// limited module mode.
export const AUTO_ROOT: Root = 0
// NoRoot is used for commands that run in module mode and ignore any go.mod
// file the current directory or in parent directories.
export const NO_ROOT: Root = 1
// NeedRoot is used for commands that must run in module mode and don't
// make sense without a main module.
export const NEED_ROOT: Root = 2

//x:linkname mod_file cmd/go/internal/modload.ModFile
// ModFile returns the parsed go.mod file.
//
// Note that after calling LoadPackages or LoadModGraph,
// the require statements in the modfile.File are no longer
// the source of truth and will be ignored: edits made directly
// will be lost at the next call to WriteGoMod.
// To make permanent changes to the require statements
// in go.mod, edit it before loading.
export function mod_file(ld: &Loader) -> &modfile::File {
    init(ld)
    let mod_file_inner = ld.main_modules.mod_file(ld.main_modules.must_get_single_main_module(ld))
    if mod_file_inner == nil {
        die(ld)
    }
    return mod_file_inner
}

//x:linkname bin_dir cmd/go/internal/modload.BinDir
export function bin_dir(ld: &Loader) -> string {
    init(ld)
    if cfg::gobin != "" {
        return cfg::gobin
    }
    if gopath == "" {
        return ""
    }
    return filepath::join(gopath, "bin")
}

// InitWorkfile initializes the workFilePath variable for commands that
// operate in workspace mode. It should not be called by other commands,
// for example 'go mod tidy', that don't operate in workspace mode.
export function (ld: &Loader).init_workfile() {
    fips140::init()
    {
        let err = fsys::init()
        if err != nil {
            base::fatal(err)
        }
    }
    ld.work_file_path = ld.find_go_work(base::cwd())
}

// FindGoWork returns the name of the go.work file for this command,
// or the empty string if there isn't one.
// Most code should use Init and Enabled rather than use this directly.
// It is exported mainly for Go toolchain switching, which must process
// the go.work very early at startup.
export function (ld: &Loader).find_go_work(wd: string) -> string {
    if ld.root_mode == NO_ROOT {
        return ""
    }
    {
        let gowork = cfg::getenv("GOWORK")
        when gowork is {
            "off" => {
                return ""
            }
            "", "auto" => {
                return find_workspace_file(wd)
            }
            _ => {
                if not filepath::is_abs(gowork) {
                    base::fatalf("go: invalid GOWORK: not an absolute path")
                }
                return gowork
            }
        }
    }
}

//x:linkname work_file_path cmd/go/internal/modload.WorkFilePath
// WorkFilePath returns the absolute path of the go.work file, or "" if not in
// workspace mode. WorkFilePath must be called after InitWorkfile.
export function work_file_path(ld: &Loader) -> string {
    return ld.work_file_path
}

// Reset clears all the initialized, cached state about the use of modules,
// so that we can start over.
export function (ld: &Loader).reset() {
    ld.set_state(new_loader())
}

function (ld: &Loader).set_state(new_inner: &Loader) -> &Loader {
    let mutable old: &Loader = nil
    old = &Loader { initialized: ld.initialized, force_use_modules: ld.force_use_modules, root_mode: ld.root_mode, mod_roots: ld.mod_roots, modules_enabled: cfg::modules_enabled, main_modules: ld.main_modules, requirements: ld.requirements, work_file_path: ld.work_file_path, fetcher_field: ld.fetcher_field }
    ld.initialized = new_inner.initialized
    ld.force_use_modules = new_inner.force_use_modules
    ld.root_mode = new_inner.root_mode
    ld.mod_roots = new_inner.mod_roots
    cfg::modules_enabled = new_inner.modules_enabled
    ld.main_modules = new_inner.main_modules
    ld.requirements = new_inner.requirements
    ld.work_file_path = new_inner.work_file_path
    old.fetcher_field = ld.fetcher_field.set_state(new_inner.fetcher_field)
    return old
}

export struct Loader {
    initialized: boolean,
    allow_missing_module_imports_field: boolean,
    export force_use_modules: boolean,
    export root_mode: Root,
    mod_roots: [string],
    modules_enabled: boolean,
    export main_modules: &MainModuleSet,
    pkg_loader: &PackageLoader,
    requirements: &Requirements,
    work_file_path: string,
    fetcher_field: &modfetch::Fetcher,
}

//x:linkname new_loader cmd/go/internal/modload.NewLoader
export function new_loader() -> &Loader {
    let s = &Loader {}
    s.fetcher_field = modfetch::new_fetcher()
    return s
}

//x:linkname new_disabled_state cmd/go/internal/modload.NewDisabledState
export function new_disabled_state() -> &Loader {
    fips140::init()
    return &Loader { initialized: true, modules_enabled: false }
}

export function (ld: &Loader).fetcher() -> &modfetch::Fetcher {
    return ld.fetcher_field
}

//x:linkname init cmd/go/internal/modload.Init
// Init determines whether module mode is enabled, locates the root of the
// current module (if any), sets environment variables for Git subprocesses, and
// configures the cfg, codehost, load, modfetch, and search packages for use
// with modules.
export function init(ld: &Loader) {
    if ld.initialized {
        return
    }
    ld.initialized = true
    fips140::init()
    let mutable must_use_modules: boolean = false
    let env = cfg::getenv("GO111MODULE")
    when env is {
        _ => {
            base::fatalf("go: unknown environment setting GO111MODULE=%s", env)
        }
        "auto" => {
            must_use_modules = ld.force_use_modules
        }
        "on", "" => {
            must_use_modules = true
        }
        "off" => {
            if ld.force_use_modules {
                base::fatalf("go: modules disabled by GO111MODULE=off; see 'go help modules'")
            }
            must_use_modules = false
            return
        }
    }
    {
        let err = fsys::init()
        if err != nil {
            base::fatal(err)
        }
    }
    if os::getenv("GIT_TERMINAL_PROMPT") == "" {
        os::setenv("GIT_TERMINAL_PROMPT", "0")
    }
    if os::getenv("GCM_INTERACTIVE") == "" {
        os::setenv("GCM_INTERACTIVE", "never")
    }
    if ld.mod_roots != nil {
    } else if ld.root_mode == NO_ROOT {
        if (cfg::mod_file != "") and not base::in_goflags("-modfile") {
            base::fatalf("go: -modfile cannot be used with commands that ignore the current module")
        }
        ld.mod_roots = nil
    } else if ld.work_file_path != "" {
        if cfg::mod_file != "" {
            base::fatalf("go: -modfile cannot be used in workspace mode")
        }
    } else {
        {
            let mod_root = find_module_root(base::cwd())
            if mod_root == "" {
                if cfg::mod_file != "" {
                    base::fatalf("go: cannot find main module, but -modfile was set.\n\t-modfile cannot be used to set the module root directory.")
                }
                if ld.root_mode == NEED_ROOT {
                    base::fatal(new_no_main_modules_error(ld))
                }
                if not must_use_modules {
                    return
                }
            } else if search::in_dir(mod_root, os::temp_dir()) == "." {
                fmt::fprintf(os::stderr, "go: warning: ignoring go.mod in system temp root %v\n", os::temp_dir())
                if ld.root_mode == NEED_ROOT {
                    base::fatal(new_no_main_modules_error(ld))
                }
                if not must_use_modules {
                    return
                }
            } else {
                ld.mod_roots = [string] { mod_root }
            }
        }
    }
    if (cfg::mod_file != "") and not strings::has_suffix(cfg::mod_file, ".mod") {
        base::fatalf("go: -modfile=%s: file does not have .mod extension", cfg::mod_file)
    }
    cfg::modules_enabled = true
    set_default_build_mod(ld)
    let list = filepath::split_list(cfg::build_context.gopath_field)
    if (list.length() > 0) and (list[0] != "") {
        gopath = list[0]
        {
            if has_mod_file_in_dir(gopath) {
                fmt::fprintf(os::stderr, "x: warning: ignoring module file in $XPATH %v\n", gopath)
                if ld.root_mode == NEED_ROOT {
                    base::fatal(new_no_main_modules_error(ld))
                }
                if not must_use_modules {
                    return
                }
            }
        }
    }
}

// WillBeEnabled checks whether modules should be enabled but does not
// initialize modules by installing hooks. If Init has already been called,
// WillBeEnabled returns the same result as Enabled.
//
// This function is needed to break a cycle. The main package needs to know
// whether modules are enabled in order to install the module or GOPATH version
// of 'go get', but Init reads the -modfile flag in 'go get', so it shouldn't
// be called until the command is installed and flags are parsed. Instead of
// calling Init and Enabled, the main package can call this function.
export function (ld: &Loader).will_be_enabled() -> boolean {
    if (ld.mod_roots != nil) or cfg::modules_enabled {
        return true
    }
    if ld.initialized {
        return false
    }
    let env = cfg::getenv("GO111MODULE")
    when env is {
        "on", "" => {
            return true
        }
        "auto" => {
            break
        }
        _ => {
            return false
        }
    }
    return (find_go_mod(base::cwd()) != "") or (ld.find_go_work(base::cwd()) != "")
}

//x:linkname find_go_mod cmd/go/internal/modload.FindGoMod
// FindGoMod returns the name of the go.mod file for this command,
// or the empty string if there isn't one.
// Most code should use Init and Enabled rather than use this directly.
// It is exported mainly for Go toolchain switching, which must process
// the go.mod very early at startup.
export function find_go_mod(wd: string) -> string {
    let mod_root = find_module_root(wd)
    if mod_root == "" {
        return ""
    }
    if search::in_dir(mod_root, os::temp_dir()) == "." {
        return ""
    }
    return mod_file_in_dir(mod_root)
}

// Enabled reports whether modules are (or must be) enabled.
// If modules are enabled but there is no main module, Enabled returns true
// and then the first use of module information will call die
// (usually through MustModRoot).
export function (ld: &Loader).enabled() -> boolean {
    init(ld)
    return (ld.mod_roots != nil) or cfg::modules_enabled
}

function (ld: &Loader).vendor_dir() -> (string, Error) {
    if ld.in_workspace_mode() {
        return (filepath::join(filepath::dir(work_file_path(ld)), "vendor"), nil)
    }
    let (main_module, err) = ld.main_modules.get_single_main_module(ld)
    if err != nil {
        return ("", err)
    }
    let mod_root = ld.main_modules.mod_root(main_module)
    if mod_root == "" {
        return ("", errors::new("vendor directory does not exist when in single module mode outside of a module"))
    }
    return (filepath::join(mod_root, "vendor"), nil)
}

export function (ld: &Loader).vendor_dir_or_empty() -> string {
    let (dir, err) = ld.vendor_dir()
    if err != nil {
        return ""
    }
    return dir
}

//x:linkname vendor_dir cmd/go/internal/modload.VendorDir
export function vendor_dir(ld: &Loader) -> string {
    let (dir, err) = ld.vendor_dir()
    if err != nil {
        panic(err)
    }
    return dir
}

function (ld: &Loader).in_workspace_mode() -> boolean {
    if not ld.initialized {
        panic("inWorkspaceMode called before modload.Init called")
    }
    if not ld.enabled() {
        return false
    }
    return ld.work_file_path != ""
}

// HasModRoot reports whether a main module or main modules are present.
// HasModRoot may return false even if Enabled returns true: for example, 'get'
// does not require a main module.
export function (ld: &Loader).has_mod_root() -> boolean {
    init(ld)
    return ld.mod_roots != nil
}

// MustHaveModRoot checks that a main module or main modules are present,
// and calls base.Fatalf if there are no main modules.
export function (ld: &Loader).must_have_mod_root() {
    init(ld)
    if not ld.has_mod_root() {
        die(ld)
    }
}

// ModFilePath returns the path that would be used for the go.mod
// file, if in module mode. ModFilePath calls base.Fatalf if there is no main
// module, even if -modfile is set.
export function (ld: &Loader).mod_file_path() -> string {
    ld.must_have_mod_root()
    return mod_file_path(find_module_root(base::cwd()))
}

//x:linkname mod_file_path cmd/go/internal/modload.modFilePath
function mod_file_path(mod_root: string) -> string {
    if cfg::mod_file != "" {
        return cfg::mod_file
    }
    return mod_file_in_dir(mod_root)
}

function mod_file_in_dir(dir: string) -> string {
    let xp = filepath::join(dir, "x.mod")
    {
        let (fi, err) = fsys::stat(xp)
        if (err == nil) and not fi.is_dir() {
            return xp
        }
    }
    return filepath::join(dir, "go.mod")
}

function has_mod_file_in_dir(dir: string) -> boolean {
    {
        let (fi, err) = fsys::stat(filepath::join(dir, "x.mod"))
        if (err == nil) and not fi.is_dir() {
            return true
        }
    }
    let (fi, err) = fsys::stat(filepath::join(dir, "go.mod"))
    return (err == nil) and not fi.is_dir()
}

function die(ld: &Loader) {
    if cfg::getenv("GO111MODULE") == "off" {
        base::fatalf("go: modules disabled by GO111MODULE=off; see 'go help modules'")
    }
    if not ld.in_workspace_mode() {
        {
            let (dir, name) = find_alt_config(base::cwd())
            if dir != "" {
                let (mutable rel, err) = filepath::rel(base::cwd(), dir)
                if err != nil {
                    rel = dir
                }
                let mutable cd_cmd = ""
                if rel != "." {
                    cd_cmd = fmt::sprintf("cd %s && ", rel)
                }
                base::fatalf("go: cannot find main module, but found %s in %s\n\tto create a module there, run:\n\t%sgo mod init", name, dir, cd_cmd)
            }
        }
    }
    base::fatal(new_no_main_modules_error(ld))
}

//x:linkname err_no_mod_root cmd/go/internal/modload.ErrNoModRoot
export let err_no_mod_root = errors::new("no module root")

// noMainModulesError returns the appropriate error if there is no main module or
// main modules depending on whether the go command is in workspace mode.
struct NoMainModulesError {
    in_workspace_mode: boolean,
}

export function (e: NoMainModulesError).error() -> string {
    if e.in_workspace_mode {
        return "no modules were found in the current workspace; see 'go help work'"
    }
    return "go.mod file not found in current directory or any parent directory; see 'go help modules'"
}

export function (e: NoMainModulesError).unwrap() -> Error {
    return err_no_mod_root
}

//x:linkname new_no_main_modules_error cmd/go/internal/modload.NewNoMainModulesError
export function new_no_main_modules_error(ld: &Loader) -> NoMainModulesError {
    return NoMainModulesError { in_workspace_mode: ld.in_workspace_mode() }
}

struct GoModDirtyError {
}

export function (self_recv: GoModDirtyError).error() -> string {
    if cfg::build_mod_explicit {
        return fmt::sprintf("updates to go.mod needed, disabled by -mod=%v; to update it:\n\tgo mod tidy", cfg::build_mod)
    }
    if cfg::build_mod_reason != "" {
        return fmt::sprintf("updates to go.mod needed, disabled by -mod=%s\n\t(%s)\n\tto update it:\n\tgo mod tidy", cfg::build_mod, cfg::build_mod_reason)
    }
    return "updates to go.mod needed; to update it:\n\tgo mod tidy"
}

//x:linkname err_go_mod_dirty cmd/go/internal/modload.errGoModDirty
let err_go_mod_dirty: Error = GoModDirtyError {}

//x:linkname load_work_file cmd/go/internal/modload.LoadWorkFile
// LoadWorkFile parses and checks the go.work file at the given path,
// and returns the absolute paths of the workspace modules' modroots.
// It does not modify the global state of the modload package.
export function load_work_file(path_inner: string) -> (&modfile::WorkFile, [string], Error) {
    let mutable mod_roots: [string] = nil
    let mutable err: Error = nil
    let work_dir = filepath::dir(path_inner)
    let (wf, _tmp) = read_work_file(path_inner)
    err = _tmp
    if err != nil {
        return (nil, nil, err)
    }
    let seen = {string: boolean}::new()
    for d in wf.use {
        let mutable mod_root = d.path
        if not filepath::is_abs(mod_root) {
            mod_root = filepath::join(work_dir, mod_root)
        }
        if seen[mod_root] {
            return (nil, nil, fmt::errorf("error loading go.work:\n%s:%d: path %s appears multiple times in workspace", base::short_path(path_inner), d.syntax.start.line, mod_root))
        }
        seen[mod_root] = true
        mod_roots = mod_roots.appending(mod_root)
    }
    for g in wf.godebug {
        {
            let mutable err_inner = check_godebug("godebug", g.key, g.value)
            if err_inner != nil {
                return (nil, nil, fmt::errorf("error loading go.work:\n%s:%d: %w", base::short_path(path_inner), g.syntax.start.line, err_inner))
            }
        }
    }
    return (wf, mod_roots, nil)
}

//x:linkname read_work_file cmd/go/internal/modload.ReadWorkFile
// ReadWorkFile reads and parses the go.work file at the given path.
export function read_work_file(mutable path_inner: string) -> (&modfile::WorkFile, Error) {
    path_inner = base::short_path(path_inner)
    let (work_data, mutable err) = fsys::read_file(path_inner)
    if err != nil {
        return (nil, fmt::errorf("reading go.work: %w", err))
    }
    let (f, _tmp) = modfile::parse_work(path_inner, work_data, nil)
    err = _tmp
    if err != nil {
        return (nil, fmt::errorf("errors parsing go.work:\n%w", err))
    }
    if (f.go != nil) and (gover::compare(f.go.version, gover::local()) > 0) and (cfg::cmd_name != "work edit") {
        base::fatal(&gover::TooNewError { what: base::short_path(path_inner), go_version: f.go.version })
    }
    return (f, nil)
}

//x:linkname write_work_file cmd/go/internal/modload.WriteWorkFile
// WriteWorkFile cleans and writes out the go.work file to the given path.
export function write_work_file(path_inner: string, wf: &modfile::WorkFile) -> Error {
    wf.sort_blocks()
    wf.cleanup()
    let out = modfile::format(wf.syntax)
    return os::write_file(path_inner, out, 0o666)
}

//x:linkname update_work_go_version cmd/go/internal/modload.UpdateWorkGoVersion
// UpdateWorkGoVersion updates the go line in wf to be at least goVers,
// reporting whether it changed the file.
export function update_work_go_version(wf: &modfile::WorkFile, go_vers: string) -> boolean {
    let old = gover::from_go_work(wf)
    if gover::compare(old, go_vers) >= 0 {
        return false
    }
    wf.add_go_stmt(go_vers)
    if wf.toolchain == nil {
        return true
    }
    let toolchain = wf.toolchain.name
    let tool_vers = gover::from_toolchain(toolchain)
    if (toolchain == ("go" + go_vers)) or (gover::compare(tool_vers, go_vers) < 0) or (gover::compare(tool_vers, gover::GO_STRICT_VERSION) < 0) {
        wf.drop_toolchain_stmt()
    }
    return true
}

//x:linkname update_work_file cmd/go/internal/modload.UpdateWorkFile
// UpdateWorkFile updates comments on directory directives in the go.work
// file to include the associated module path.
export function update_work_file(wf: &modfile::WorkFile) {
    let missing_module_paths = {string: string}::new()
    for d in wf.use {
        if d.path == "" {
            continue
        }
        let mod_root = d.path
        if d.module_path == "" {
            missing_module_paths[d.path] = mod_root
        }
    }
    for (moddir, absmodroot) in missing_module_paths {
        let (_, f, err) = read_mod_file(mod_file_in_dir(absmodroot), nil)
        if err != nil {
            continue
        }
        wf.add_use(moddir, f.module.mod.path)
    }
}

//x:linkname load_mod_file cmd/go/internal/modload.LoadModFile
// LoadModFile sets Target and, if there is a main module, parses the initial
// build list from its go.mod file.
//
// LoadModFile may make changes in memory, like adding a go directive and
// ensuring requirements are consistent. The caller is responsible for ensuring
// those changes are written to disk by calling LoadPackages or ListModules
// (unless ExplicitWriteGoMod is set) or by calling WriteGoMod directly.
//
// As a side-effect, LoadModFile may change cfg.BuildMod to "vendor" if
// -mod wasn't set explicitly and automatic vendoring should be enabled.
//
// If LoadModFile or CreateModFile has already been called, LoadModFile returns
// the existing in-memory requirements (rather than re-reading them from disk).
//
// LoadModFile checks the roots of the module graph for consistency with each
// other, but unlike LoadModGraph does not load the full module graph or check
// it for global consistency. Most callers outside of the modload package should
// use LoadModGraph instead.
export function load_mod_file(ld: &Loader, ctx: context::Context) -> &Requirements {
    let (rs, err) = load_mod_file_inner(ld, ctx, nil)
    if err != nil {
        base::fatal(err)
    }
    return rs
}

//x:linkname load_mod_file_inner cmd/go/internal/modload.loadModFile
function load_mod_file_inner(ld: &Loader, ctx: context::Context, opts: &PackageOpts) -> (&Requirements, Error) {
    if ld.requirements != nil {
        return (ld.requirements, nil)
    }
    init(ld)
    let mutable work_file: &modfile::WorkFile = nil
    if ld.in_workspace_mode() {
        let mutable err: Error = nil
        (work_file, ld.mod_roots, err) = load_work_file(ld.work_file_path)
        if err != nil {
            return (nil, err)
        }
        for mod_root in ld.mod_roots {
            let sum_file = strings::trim_suffix(mod_file_path(mod_root), ".mod") + ".sum"
            ld.fetcher().add_workspace_go_sum_file(sum_file)
        }
        ld.fetcher().set_go_sum_file(ld.work_file_path + ".sum")
    } else if ld.mod_roots.length() == 0 {
    } else {
        ld.fetcher().set_go_sum_file(strings::trim_suffix(mod_file_path(ld.mod_roots[0]), ".mod") + ".sum")
    }
    if ld.mod_roots.length() == 0 {
        let main_module = module_val::Version { path: "command-line-arguments" }
        ld.main_modules = make_main_modules(ld, [module_val::Version] { main_module }, [string] { "" }, [&modfile::File] { nil }, [&ModFileIndex] { nil }, nil)
        let mutable go_version: string = ""
        let mutable pruning: ModPruning = 0
        let mutable roots: [module_val::Version] = nil
        let direct = {string: boolean} { "go": true }
        if ld.in_workspace_mode() {
            go_version = ld.main_modules.go_version(ld)
            pruning = WORKSPACE
            roots = [module_val::Version] { main_module, module_val::Version { path: "go", version: go_version }, module_val::Version { path: "toolchain", version: gover::local_toolchain() } }
        } else {
            go_version = gover::local()
            pruning = pruning_for_go_version(go_version)
            roots = [module_val::Version] { module_val::Version { path: "go", version: go_version }, module_val::Version { path: "toolchain", version: gover::local_toolchain() } }
        }
        raw_go_version.store(main_module, go_version)
        ld.requirements = new_requirements(ld, pruning, roots, direct)
        if cfg::build_mod == "vendor" {
            ld.requirements.init_vendor(ld, nil)
        }
        return (ld.requirements, nil)
    }
    let mutable mod_files: [&modfile::File] = nil
    let mutable main_modules: [module_val::Version] = nil
    let mutable indices: [&ModFileIndex] = nil
    let mutable errs: [Error] = nil
    for modroot in ld.mod_roots {
        let gomod = mod_file_path(modroot)
        let fixed: boolean = false
        let (data, f, mutable err_inner) = read_mod_file(gomod, fix_version(ld, ctx, &fixed))
        if err_inner != nil {
            if ld.in_workspace_mode() {
                {
                    let (too_new, mutable ok) = try_as<&gover::TooNewError>(err_inner)
                    if ok and not strings::has_prefix(cfg::cmd_name, "work ") {
                        err_inner = err_work_too_old(gomod, work_file, too_new.go_version)
                    } else {
                        err_inner = fmt::errorf("cannot load module %s listed in go.work file: %w", base::short_path(filepath::dir(gomod)), base::short_path_error(err_inner))
                    }
                }
            }
            errs = errs.appending(err_inner)
            continue
        }
        if ld.in_workspace_mode() and not strings::has_prefix(cfg::cmd_name, "work ") {
            let mv = gover::from_go_mod(f)
            let wv = gover::from_go_work(work_file)
            if (gover::compare(mv, wv) > 0) and (gover::compare(mv, gover::GO_STRICT_VERSION) >= 0) {
                errs = errs.appending(err_work_too_old(gomod, work_file, mv))
                continue
            }
        }
        if not ld.in_workspace_mode() {
            let mutable ok_inner = true
            for g in f.godebug {
                {
                    let mutable err_inner_2 = check_godebug("godebug", g.key, g.value)
                    if err_inner_2 != nil {
                        errs = errs.appending(fmt::errorf("error loading go.mod:\n%s:%d: %v", base::short_path(gomod), g.syntax.start.line, err_inner_2))
                        ok_inner = false
                    }
                }
            }
            if not ok_inner {
                continue
            }
        }
        mod_files = mod_files.appending(f)
        let main_module_inner = f.module.mod
        main_modules = main_modules.appending(main_module_inner)
        indices = indices.appending(index_mod_file(data, f, main_module_inner, fixed))
        {
            let mutable err_inner_3 = module_val::check_import_path(f.module.mod.path)
            if err_inner_3 != nil {
                {
                    let (path_err, mutable ok_inner_2) = try_as<&module_val::InvalidPathError>(err_inner_3)
                    if ok_inner_2 {
                        path_err.kind = "module"
                    }
                }
                errs = errs.appending(err_inner_3)
            }
        }
    }
    if errs.length() > 0 {
        return (nil, errors::join(errs...))
    }
    ld.main_modules = make_main_modules(ld, main_modules, ld.mod_roots, mod_files, indices, work_file)
    set_default_build_mod(ld)
    let mutable rs = requirements_from_mod_files(ld, ctx, work_file, mod_files, opts)
    if cfg::build_mod == "vendor" {
        read_vendor_list(vendor_dir(ld))
        let versions_inner = ld.main_modules.versions()
        let mutable indexes = [&ModFileIndex]::with_capacity(versions_inner.length())
        let mutable mod_files_inner = [&modfile::File]::with_capacity(versions_inner.length())
        let mutable mod_roots = [string]::with_capacity(versions_inner.length())
        for m in versions_inner {
            indexes = indexes.appending(ld.main_modules.index(m))
            mod_files_inner = mod_files_inner.appending(ld.main_modules.mod_file(m))
            mod_roots = mod_roots.appending(ld.main_modules.mod_root(m))
        }
        check_vendor_consistency(ld, indexes, mod_files_inner, mod_roots)
        rs.init_vendor(ld, vendor_list)
    }
    if ld.in_workspace_mode() {
        ld.requirements = rs
        return (rs, nil)
    }
    let main_module_inner_2 = ld.main_modules.must_get_single_main_module(ld)
    if rs.has_redundant_root(ld) {
        let mutable err_inner_4: Error = nil
        (rs, err_inner_4) = update_roots(ld, ctx, rs.direct, rs, nil, nil, false)
        if err_inner_4 != nil {
            return (nil, err_inner_4)
        }
    }
    if (ld.main_modules.index(main_module_inner_2).go_version == "") and (rs.pruning != WORKSPACE) {
        if (cfg::build_mod == "mod") and (cfg::cmd_name != "mod graph") and (cfg::cmd_name != "mod why") {
            let mutable v = gover::local()
            if (opts != nil) and (opts.tidy_go_version != "") {
                v = opts.tidy_go_version
            }
            add_go_stmt(ld.main_modules.mod_file(main_module_inner_2), main_module_inner_2, v)
            rs = override_roots(ld, ctx, rs, [module_val::Version] { module_val::Version { path: "go", version: v } })
            if gover::compare(v, gover::EXPLICIT_INDIRECT_VERSION) >= 0 {
                let mutable err_inner_5: Error = nil
                (rs, err_inner_5) = convert_pruning(ld, ctx, rs, PRUNED)
                if err_inner_5 != nil {
                    return (nil, err_inner_5)
                }
            }
        } else {
            raw_go_version.store(main_module_inner_2, gover::DEFAULT_GO_MOD_VERSION)
        }
    }
    ld.requirements = rs
    return (ld.requirements, nil)
}

//x:linkname err_work_too_old cmd/go/internal/modload.errWorkTooOld
function err_work_too_old(gomod: string, wf: &modfile::WorkFile, go_vers: string) -> Error {
    let mutable verb = "lists"
    if (wf == nil) or (wf.go == nil) {
        verb = "implicitly requires"
    }
    return fmt::errorf("module %s listed in go.work file requires go >= %s, but go.work %s go %s; to download and use go %s:\n\tgo work use", base::short_path(filepath::dir(gomod)), go_vers, verb, gover::from_go_work(wf), go_vers)
}

//x:linkname check_reserved_module_path cmd/go/internal/modload.CheckReservedModulePath
// CheckReservedModulePath checks whether the module path is a reserved module path
// that can't be used for a user's module.
export function check_reserved_module_path(path_inner: string) -> Error {
    if gover::is_toolchain(path_inner) {
        return errors::new("module path is reserved")
    }
    return nil
}

//x:linkname create_mod_file cmd/go/internal/modload.CreateModFile
// CreateModFile initializes a new module by creating a go.mod file.
//
// If modPath is empty, CreateModFile will attempt to infer the path from the
// directory location within GOPATH.
//
// If a vendoring configuration file is present, CreateModFile will attempt to
// translate it to go.mod directives. The resulting build list may not be
// exactly the same as in the legacy configuration (for example, we can't get
// packages at multiple versions from the same module).
export function create_mod_file(ld: &Loader, ctx: context::Context, mutable mod_path: string) {
    let mod_root = base::cwd()
    ld.mod_roots = [string] { mod_root }
    init(ld)
    let mod_file_path_inner = mod_file_path(mod_root)
    {
        let (_, mutable err) = fsys::stat(mod_file_path_inner)
        if err == nil {
            base::fatalf("go: %s already exists", mod_file_path_inner)
        }
    }
    if mod_path == "" {
        let mutable err_inner: Error = nil
        (mod_path, err_inner) = find_module_path(mod_root)
        if err_inner != nil {
            base::fatal(err_inner)
        }
    }
    check_module_path(mod_path)
    if cfg::mod_file != "" {
        fmt::fprintf(os::stderr, "go: creating new go.mod (using -modfile path %s): module %s\n", base::short_path(mod_file_path_inner), mod_path)
    } else {
        fmt::fprintf(os::stderr, "go: creating new go.mod: module %s\n", mod_path)
    }
    let mod_file_inner = &modfile::File {}
    mod_file_inner.add_module_stmt(mod_path)
    ld.main_modules = make_main_modules(ld, [module_val::Version] { mod_file_inner.module.mod }, [string] { mod_root }, [&modfile::File] { mod_file_inner }, [&ModFileIndex] { nil }, nil)
    add_go_stmt(mod_file_inner, mod_file_inner.module.mod, gover::local())
    let mutable rs = requirements_from_mod_files(ld, ctx, nil, [&modfile::File] { mod_file_inner }, nil)
    let (_tmp, mutable err_inner_2) = update_roots(ld, ctx, rs.direct, rs, nil, nil, false)
    rs = _tmp
    if err_inner_2 != nil {
        base::fatal(err_inner_2)
    }
    ld.requirements = rs
    {
        let mutable err_inner_3 = commit_requirements(ld, ctx, WriteOpts {})
        if err_inner_3 != nil {
            base::fatal(err_inner_3)
        }
    }
    let mutable empty = true
    let (files, _) = os::read_dir(mod_root)
    for f in files {
        let name = f.name()
        if strings::has_prefix(name, ".") or strings::has_prefix(name, "_") {
            continue
        }
        if strings::has_suffix(name, ".go") or f.is_dir() {
            empty = false
            break
        }
    }
    if not empty {
        fmt::fprintf(os::stderr, "go: to add module requirements and sums:\n\tgo mod tidy\n")
    }
}

//x:linkname check_module_path cmd/go/internal/modload.checkModulePath
function check_module_path(mod_path: string) {
    {
        let err = module_val::check_import_path(mod_path)
        if err != nil {
            {
                let (path_err, ok) = try_as<&module_val::InvalidPathError>(err)
                if ok {
                    path_err.kind = "module"
                    if (path_err.path == ".") or (path_err.path == "..") or strings::has_prefix(path_err.path, "./") or strings::has_prefix(path_err.path, "../") {
                        path_err.err = errors::new("is a local import path")
                    }
                }
            }
            base::fatal(err)
        }
    }
    {
        let err_inner = check_reserved_module_path(mod_path)
        if err_inner != nil {
            base::fatalf("go: invalid module path %q: ", mod_path)
        }
    }
    {
        let (_, _, ok_inner) = module_val::split_path_version(mod_path)
        if not ok_inner {
            if strings::has_prefix(mod_path, "gopkg.in/") {
                let invalid_major_version_msg = fmt::errorf("module paths beginning with gopkg.in/ must always have a major version suffix in the form of .vN:\n\tgo mod init %s", suggest_gopkg_in(mod_path))
                base::fatalf("go: invalid module path \"%v\": %v", mod_path, invalid_major_version_msg)
            }
            let invalid_major_version_msg_inner = fmt::errorf("major version suffixes must be in the form of /vN and are only allowed for v2 or later:\n\tgo mod init %s", suggest_module_path(mod_path))
            base::fatalf("go: invalid module path \"%v\": %v", mod_path, invalid_major_version_msg_inner)
        }
    }
}

//x:linkname fix_version cmd/go/internal/modload.fixVersion
// fixVersion returns a modfile.VersionFixer implemented using the Query function.
//
// It resolves commit hashes and branch names to versions,
// canonicalizes versions that appeared in early vgo drafts,
// and does nothing for versions that already appear to be canonical.
//
// The VersionFixer sets 'fixed' if it ever returns a non-canonical version.
function fix_version(ld: &Loader, ctx: context::Context, fixed: &boolean) -> modfile::VersionFixer {
    return function(path_inner: string, mutable vers: string) -> (string, Error) {
        let mutable resolved: string = ""
        _ = resolved
        let mutable err: Error = nil
        _ = err
        function() {
            defer function() {
                if (err == nil) and (resolved != vers) {
                    *fixed = true
                }
            }()
            if strings::has_prefix(path_inner, "gopkg.in/") and strings::contains(vers, "-gopkgin-") {
                vers = vers[strings::index(vers, "-gopkgin-") + "-gopkgin-".length()..]
            }
            let (_, path_major, ok) = module_val::split_path_version(path_inner)
            if not ok {
                (resolved, err) = ("", &module_val::ModuleError { path: path_inner, err: &module_val::InvalidVersionError { version: vers, err: fmt::errorf("malformed module path %q", path_inner) } })
                return
            }
            if (vers != "") and (module_val::canonical_version(vers) == vers) {
                {
                    let mutable err_inner = module_val::check_path_major(vers, path_major)
                    if err_inner != nil {
                        (resolved, err) = ("", module_val::version_error(module_val::Version { path: path_inner, version: vers }, err_inner))
                        return
                    }
                }
                (resolved, err) = (vers, nil)
                return
            }
            let (info, _tmp) = query(ld, ctx, path_inner, vers, "", nil)
            err = _tmp
            if err != nil {
                (resolved, err) = ("", err)
                return
            }
            (resolved, err) = (info.version, nil)
            return
        }()
        return (resolved, err)
    }
}

// AllowMissingModuleImports allows import paths to be resolved to modules
// when there is no module root. Normally, this is forbidden because it's slow
// and there's no way to make the result reproducible, but some commands
// like 'go get' are expected to do this.
//
// This function affects the default cfg.BuildMod when outside of a module,
// so it can only be called prior to Init.
export function (ld: &Loader).allow_missing_module_imports() {
    if ld.initialized {
        panic("AllowMissingModuleImports after Init")
    }
    ld.allow_missing_module_imports_field = true
}

//x:linkname make_main_modules cmd/go/internal/modload.makeMainModules
// makeMainModules creates a MainModuleSet and associated variables according to
// the given main modules.
function make_main_modules(ld: &Loader, ms: [module_val::Version], root_dirs: [string], mod_files: [&modfile::File], indices: [&ModFileIndex], work_file: &modfile::WorkFile) -> &MainModuleSet {
    for m in ms {
        if m.version != "" {
            panic("mainModulesCalled with module.Version with non empty Version field: " + fmt::sprintf("%#v", m))
        }
    }
    let mod_root_containing_cwd = find_module_root(base::cwd())
    let main_modules = &MainModuleSet { versions_field: slices::clip(ms), in_goroot_src_field: {module_val::Version: boolean}::new(), path_prefix_field: {module_val::Version: string}::new(), mod_root_field: {module_val::Version: string}::new(), mod_files: {module_val::Version: &modfile::File}::new(), indices: {module_val::Version: &ModFileIndex}::new(), highest_replaced_field: {string: string}::new(), tools_field: {string: boolean}::new(), work_file_field: work_file }
    let mutable work_file_replaces: [&modfile::Replace] = nil
    if work_file != nil {
        work_file_replaces = work_file.replace
        main_modules.work_file_replace_map_field = to_replace_map(work_file.replace)
    }
    let main_module_paths = {string: boolean}::new()
    for m_inner in ms {
        if main_module_paths[m_inner.path] {
            base::errorf("go: module %s appears multiple times in workspace", m_inner.path)
        }
        main_module_paths[m_inner.path] = true
    }
    let replaced_by_work_file = {string: boolean}::new()
    let replacements = {module_val::Version: module_val::Version}::new()
    for r in work_file_replaces {
        if main_module_paths[r.old.path] and (r.old.version == "") {
            base::errorf("go: workspace module %v is replaced at all versions in the go.work file. To fix, remove the replacement from the go.work file or specify the version at which to replace the module.", r.old.path)
        }
        replaced_by_work_file[r.old.path] = true
        let (v, ok) = main_modules.highest_replaced_field[r.old.path]
        if not ok or (gover::mod_compare(r.old.path, r.old.version, v) > 0) {
            main_modules.highest_replaced_field[r.old.path] = r.old.version
        }
        replacements[r.old] = r.new
    }
    for (i, m_inner_2) in ms {
        main_modules.path_prefix_field[m_inner_2] = m_inner_2.path
        main_modules.mod_root_field[m_inner_2] = root_dirs[i]
        main_modules.mod_files[m_inner_2] = mod_files[i]
        main_modules.indices[m_inner_2] = indices[i]
        if main_modules.mod_root_field[m_inner_2] == mod_root_containing_cwd {
            main_modules.mod_containing_cwd_field = m_inner_2
        }
        {
            let rel = search::in_dir(root_dirs[i], cfg::goroo_tsrc)
            if rel != "" {
                main_modules.in_goroot_src_field[m_inner_2] = true
                if m_inner_2.path == "std" {
                    main_modules.path_prefix_field[m_inner_2] = ""
                }
            }
        }
        if mod_files[i] != nil {
            let cur_module_replaces = {module_val::Version: boolean}::new()
            for r_inner in mod_files[i].replace {
                if replaced_by_work_file[r_inner.old.path] {
                    continue
                }
                let new_v: module_val::Version = r_inner.new
                if (work_file_path(ld) != "") and (new_v.version == "") and not filepath::is_abs(new_v.path) {
                    new_v.path = filepath::join(root_dirs[i], new_v.path)
                }
                {
                    let (prev, ok_inner) = replacements[r_inner.old]
                    if ok_inner and not cur_module_replaces[r_inner.old] and (prev != new_v) {
                        base::fatalf("go: conflicting replacements for %v:\n\t%v\n\t%v\nuse \"go work edit -replace %v=[override]\" to resolve", r_inner.old, prev, new_v, r_inner.old)
                    }
                }
                cur_module_replaces[r_inner.old] = true
                replacements[r_inner.old] = new_v
                let (v_inner, ok_inner_2) = main_modules.highest_replaced_field[r_inner.old.path]
                if not ok_inner_2 or (gover::mod_compare(r_inner.old.path, r_inner.old.version, v_inner) > 0) {
                    main_modules.highest_replaced_field[r_inner.old.path] = r_inner.old.version
                }
            }
            for t in mod_files[i].tool {
                {
                    let err = module_val::check_import_path(t.path)
                    if err != nil {
                        {
                            let (e, ok_inner_3) = try_as<&module_val::InvalidPathError>(err)
                            if ok_inner_3 {
                                e.kind = "tool"
                            }
                        }
                        base::fatal(err)
                    }
                }
                main_modules.tools_field[t.path] = true
            }
        }
    }
    return main_modules
}

//x:linkname requirements_from_mod_files cmd/go/internal/modload.requirementsFromModFiles
// requirementsFromModFiles returns the set of non-excluded requirements from
// the global modFile.
function requirements_from_mod_files(ld: &Loader, ctx: context::Context, work_file: &modfile::WorkFile, mod_files: [&modfile::File], opts: &PackageOpts) -> &Requirements {
    let mutable roots: [module_val::Version] = nil
    let mutable direct = {string: boolean}::new()
    let mutable pruning: ModPruning = 0
    if ld.in_workspace_mode() {
        pruning = WORKSPACE
        roots = [module_val::Version]::with_length_and_capacity(ld.main_modules.versions().length(), 2 + ld.main_modules.versions().length())
        roots.copy_from(ld.main_modules.versions())
        let go_version = gover::from_go_work(work_file)
        let mutable toolchain: string = ""
        if work_file.toolchain != nil {
            toolchain = work_file.toolchain.name
        }
        roots = append_go_and_toolchain_roots(roots, go_version, toolchain, direct)
        direct = direct_requirements(mod_files)
    } else {
        pruning = pruning_for_go_version(ld.main_modules.go_version(ld))
        if mod_files.length() != 1 {
            panic(fmt::errorf("requirementsFromModFiles called with %v modfiles outside workspace mode", mod_files.length()))
        }
        let mod_file_inner = mod_files[0]
        (roots, direct) = roots_from_mod_file(ld, ld.main_modules.must_get_single_main_module(ld), mod_file_inner, WITH_TOOLCHAIN_ROOT)
    }
    gover::mod_sort(roots)
    let rs = new_requirements(ld, pruning, roots, direct)
    return rs
}

newtype AddToolchainRoot = boolean

const OMIT_TOOLCHAIN_ROOT: AddToolchainRoot = false
const WITH_TOOLCHAIN_ROOT = true

//x:linkname direct_requirements cmd/go/internal/modload.directRequirements
function direct_requirements(mod_files: [&modfile::File]) -> {string: boolean} {
    let direct = {string: boolean}::new()
    for mod_file_inner in mod_files {
        for r in mod_file_inner.require {
            if not r.indirect {
                direct[r.mod.path] = true
            }
        }
    }
    return direct
}

//x:linkname roots_from_mod_file cmd/go/internal/modload.rootsFromModFile
function roots_from_mod_file(ld: &Loader, m: module_val::Version, mod_file_inner: &modfile::File, add_toolchain_root: AddToolchainRoot) -> ([module_val::Version], {string: boolean}) {
    let mutable roots: [module_val::Version] = nil
    let mutable direct: {string: boolean} = nil
    direct = {string: boolean}::new()
    let mutable padding = 2
    if not add_toolchain_root {
        padding = 1
    }
    roots = [module_val::Version]::with_capacity(padding + mod_file_inner.require.length())
    for r in mod_file_inner.require {
        {
            let index = ld.main_modules.index(m)
            if (index != nil) and index.exclude[r.mod] {
                if cfg::build_mod == "mod" {
                    fmt::fprintf(os::stderr, "go: dropping requirement on excluded version %s %s\n", r.mod.path, r.mod.version)
                } else {
                    fmt::fprintf(os::stderr, "go: ignoring requirement on excluded version %s %s\n", r.mod.path, r.mod.version)
                }
                continue
            }
        }
        roots = roots.appending(r.mod)
        if not r.indirect {
            direct[r.mod.path] = true
        }
    }
    let go_version = gover::from_go_mod(mod_file_inner)
    let mutable toolchain: string = ""
    if add_toolchain_root and (mod_file_inner.toolchain != nil) {
        toolchain = mod_file_inner.toolchain.name
    }
    roots = append_go_and_toolchain_roots(roots, go_version, toolchain, direct)
    return (roots, direct)
}

//x:linkname append_go_and_toolchain_roots cmd/go/internal/modload.appendGoAndToolchainRoots
function append_go_and_toolchain_roots(mutable roots: [module_val::Version], go_version: string, toolchain: string, direct: {string: boolean}) -> [module_val::Version] {
    roots = roots.appending(module_val::Version { path: "go", version: go_version })
    direct["go"] = true
    if toolchain != "" {
        roots = roots.appending(module_val::Version { path: "toolchain", version: toolchain })
    }
    return roots
}

//x:linkname set_default_build_mod cmd/go/internal/modload.setDefaultBuildMod
// setDefaultBuildMod sets a default value for cfg.BuildMod if the -mod flag
// wasn't provided. setDefaultBuildMod may be called multiple times.
function set_default_build_mod(ld: &Loader) {
    if cfg::build_mod_explicit {
        if ld.in_workspace_mode() and (cfg::build_mod != "readonly") and (cfg::build_mod != "vendor") {
            when cfg::cmd_name is {
                "work sync", "mod graph", "mod verify", "mod why" => {
                    panic("in workspace mode and -mod was set explicitly, but command doesn't support setting -mod")
                }
                _ => {
                    base::fatalf("go: -mod may only be set to readonly or vendor when in workspace mode, but it is set to %q" + "\n\tRemove the -mod flag to use the default readonly value, " + "\n\tor set GOWORK=off to disable workspace mode.", cfg::build_mod)
                }
            }
        }
        return
    }
    when cfg::cmd_name is {
        "get", "mod download", "mod init", "mod tidy", "work sync" => {
            cfg::build_mod = "mod"
            return
        }
        "mod graph", "mod verify", "mod why" => {
            cfg::build_mod = "mod"
            return
        }
        "mod vendor", "work vendor" => {
            cfg::build_mod = "readonly"
            return
        }
    }
    if ld.mod_roots == nil {
        if ld.allow_missing_module_imports_field {
            cfg::build_mod = "mod"
        } else {
            cfg::build_mod = "readonly"
        }
        return
    }
    if ld.mod_roots.length() >= 1 {
        let mutable go_version: string = ""
        let mutable version_source: string = ""
        if ld.in_workspace_mode() {
            version_source = "go.work"
            {
                let wfg = ld.main_modules.work_file().go
                if wfg != nil {
                    go_version = wfg.version
                }
            }
        } else {
            version_source = "go.mod"
            let index = ld.main_modules.get_single_index_or_nil(ld)
            if index != nil {
                go_version = index.go_version
            }
        }
        let mutable vendor_dir_inner = ""
        if ld.work_file_path != "" {
            vendor_dir_inner = filepath::join(filepath::dir(ld.work_file_path), "vendor")
        } else {
            if ld.mod_roots.length() != 1 {
                panic(fmt::errorf("outside workspace mode, but have %v modRoots", ld.mod_roots))
            }
            vendor_dir_inner = filepath::join(ld.mod_roots[0], "vendor")
        }
        {
            let (fi, err) = fsys::stat(vendor_dir_inner)
            if (err == nil) and fi.is_dir() {
                if go_version != "" {
                    if gover::compare(go_version, "1.14") < 0 {
                        cfg::build_mod_reason = fmt::sprintf("Go version in " + version_source + " is %s, so vendor directory was not used.", go_version)
                    } else {
                        let (vendored_workspace, err_inner) = modules_text_is_for_workspace(vendor_dir_inner)
                        if err_inner != nil {
                            base::fatalf("go: reading modules.txt for vendor directory: %v", err_inner)
                        }
                        if vendored_workspace != (version_source == "go.work") {
                            if vendored_workspace {
                                cfg::build_mod_reason = "Outside workspace mode, but vendor directory is for a workspace."
                            } else {
                                cfg::build_mod_reason = "In workspace mode, but vendor directory is not for a workspace"
                            }
                        } else {
                            cfg::build_mod = "vendor"
                            cfg::build_mod_reason = "Go version in " + version_source + " is at least 1.14 and vendor directory exists."
                            return
                        }
                    }
                } else {
                    cfg::build_mod_reason = fmt::sprintf("Go version in %s is unspecified, so vendor directory was not used.", version_source)
                }
            }
        }
    }
    cfg::build_mod = "readonly"
}

//x:linkname modules_text_is_for_workspace cmd/go/internal/modload.modulesTextIsForWorkspace
function modules_text_is_for_workspace(vendor_dir_inner: string) -> (boolean, Error) {
    let (f, mutable err) = fsys::open(filepath::join(vendor_dir_inner, "modules.txt"))
    if errors::is_(err, os::err_not_exist) {
        return (false, nil)
    }
    if err != nil {
        return (false, err)
    }
    defer f.close()
    let buf: [byte; 512] = [byte; 512]::zero()
    let (n, _tmp) = f.read(buf[..])
    err = _tmp
    if (err != nil) and (err != io::eof) {
        return (false, err)
    }
    let (line, _, _) = strings::cut((buf[..<n] as string), "\n")
    {
        let (annotations, ok) = strings::cut_prefix(line, "## ")
        if ok {
            for entry in strings::split_seq(annotations, ";") {
                entry = strings::trim_space(entry)
                if entry == "workspace" {
                    return (true, nil)
                }
            }
        }
    }
    return (false, nil)
}

//x:linkname must_have_complete_requirements cmd/go/internal/modload.mustHaveCompleteRequirements
function must_have_complete_requirements(ld: &Loader) -> boolean {
    return (cfg::build_mod != "mod") and not ld.in_workspace_mode()
}

//x:linkname add_go_stmt cmd/go/internal/modload.addGoStmt
// addGoStmt adds a go directive to the go.mod file if it does not already
// include one. The 'go' version added, if any, is the latest version supported
// by this toolchain.
function add_go_stmt(mod_file_inner: &modfile::File, mod: module_val::Version, v: string) {
    if (mod_file_inner.go != nil) and (mod_file_inner.go.version != "") {
        return
    }
    force_go_stmt(mod_file_inner, mod, v)
}

//x:linkname force_go_stmt cmd/go/internal/modload.forceGoStmt
function force_go_stmt(mod_file_inner: &modfile::File, mod: module_val::Version, v: string) {
    {
        let err = mod_file_inner.add_go_stmt(v)
        if err != nil {
            base::fatalf("go: internal error: %v", err)
        }
    }
    raw_go_version.store(mod, v)
}

//x:linkname alt_configs cmd/go/internal/modload.altConfigs
let alt_configs = [string] { ".git/config" }

//x:linkname find_module_root cmd/go/internal/modload.findModuleRoot
function find_module_root(mutable dir: string) -> string {
    if dir == "" {
        panic("dir not set")
    }
    dir = filepath::clean(dir)
    loop {
        if has_mod_file_in_dir(dir) {
            return dir
        }
        let d = filepath::dir(dir)
        if d == dir {
            break
        }
        dir = d
    }
    return ""
}

//x:linkname find_workspace_file cmd/go/internal/modload.findWorkspaceFile
function find_workspace_file(mutable dir: string) -> string {
    if dir == "" {
        panic("dir not set")
    }
    dir = filepath::clean(dir)
    loop {
        for wname in ([string]) { "x.work", "go.work" } {
            let f = filepath::join(dir, wname)
            {
                let (fi, err) = fsys::stat(f)
                if (err == nil) and not fi.is_dir() {
                    return f
                }
            }
        }
        let d = filepath::dir(dir)
        if d == dir {
            break
        }
        if d == cfg::goroot {
            return ""
        }
        dir = d
    }
    return ""
}

//x:linkname find_alt_config cmd/go/internal/modload.findAltConfig
function find_alt_config(mutable dir: string) -> (string, string) {
    if dir == "" {
        panic("dir not set")
    }
    dir = filepath::clean(dir)
    {
        let rel = search::in_dir(dir, cfg::build_context.goroot)
        if rel != "" {
            return ("", "")
        }
    }
    loop {
        for name_inner in alt_configs {
            {
                let (fi, err) = fsys::stat(filepath::join(dir, name_inner))
                if (err == nil) and not fi.is_dir() {
                    return (dir, name_inner)
                }
            }
        }
        let d = filepath::dir(dir)
        if d == dir {
            break
        }
        dir = d
    }
    return ("", "")
}

//x:linkname find_module_path cmd/go/internal/modload.findModulePath
function find_module_path(dir: string) -> (string, Error) {
    let (list, _) = os::read_dir(dir)
    for info in list {
        if info.type().is_regular() and (strings::has_suffix(info.name(), ".go") or strings::has_suffix(info.name(), ".x")) {
            {
                let com = find_import_comment(filepath::join(dir, info.name()))
                if com != "" {
                    return (com, nil)
                }
            }
        }
    }
    for info1 in list {
        if info1.is_dir() {
            let (files, _) = os::read_dir(filepath::join(dir, info1.name()))
            for info2 in files {
                if info2.type().is_regular() and (strings::has_suffix(info2.name(), ".go") or strings::has_suffix(info2.name(), ".x")) {
                    {
                        let com_inner = find_import_comment(filepath::join(dir, info1.name(), info2.name()))
                        if com_inner != "" {
                            return (path::dir(com_inner), nil)
                        }
                    }
                }
            }
        }
    }
    let mutable bad_path_err: Error = nil
    for gpdir in filepath::split_list(cfg::build_context.gopath_field) {
        if gpdir == "" {
            continue
        }
        {
            let rel = search::in_dir(dir, filepath::join(gpdir, "src"))
            if (rel != "") and (rel != ".") {
                let path_inner = filepath::to_slash(rel)
                {
                    let err = module_val::check_import_path(path_inner)
                    if err != nil {
                        bad_path_err = err
                        break
                    }
                }
                return (path_inner, nil)
            }
        }
    }
    let mutable reason = "outside GOPATH, module path must be specified"
    if bad_path_err != nil {
        reason = fmt::sprintf("bad module path inferred from directory in GOPATH: %v", bad_path_err)
    }
    let msg = "cannot determine module path for source directory %s (%s)\n\nExample usage:\n\t'go mod init example.com/m' to initialize a v0 or v1 module\n\t'go mod init example.com/m/v2' to initialize a v2 module\n\nRun 'go help mod init' for more information.\n"
    return ("", fmt::errorf(msg, dir, reason))
}

//x:linkname import_comment_re cmd/go/internal/modload.importCommentRE
let import_comment_re = lazyregexp::new("(?m)^package[ \\t]+[^ \\t\\r\\n/]+[ \\t]+//[ \\t]+import[ \\t]+(\\\"[^\"]+\\\")[ \\t]*\\r?\\n")

//x:linkname find_import_comment cmd/go/internal/modload.findImportComment
function find_import_comment(file: string) -> string {
    let (data, mutable err) = os::read_file(file)
    if err != nil {
        return ""
    }
    let m = import_comment_re.find_submatch(data)
    if m == nil {
        return ""
    }
    let (path_inner, _tmp) = strconv::unquote((m[1] as string))
    err = _tmp
    if err != nil {
        return ""
    }
    return path_inner
}

// WriteOpts control the behavior of WriteGoMod.
export struct WriteOpts {
    export drop_toolchain: boolean,
    export explicit_toolchain: boolean,
    export add_tools: [string],
    export drop_tools: [string],
    export tidy_wrote_go: boolean,
}

//x:linkname write_go_mod cmd/go/internal/modload.WriteGoMod
// WriteGoMod writes the current build list back to go.mod.
export function write_go_mod(ld: &Loader, ctx: context::Context, opts: WriteOpts) -> Error {
    ld.requirements = load_mod_file(ld, ctx)
    return commit_requirements(ld, ctx, opts)
}

//x:linkname err_no_change cmd/go/internal/modload.errNoChange
let err_no_change = errors::new("no update needed")

//x:linkname update_go_mod_from_reqs cmd/go/internal/modload.UpdateGoModFromReqs
// UpdateGoModFromReqs returns a modified go.mod file using the current
// requirements. It does not commit these changes to disk.
export function update_go_mod_from_reqs(ld: &Loader, ctx: context::Context, opts: WriteOpts) -> ([byte], [byte], &modfile::File, Error) {
    let mutable before: [byte] = nil
    let mutable after: [byte] = nil
    let mutable mod_file_inner: &modfile::File = nil
    let mutable err: Error = nil
    if (ld.main_modules.len() != 1) or (ld.main_modules.mod_root(ld.main_modules.versions()[0]) == "") {
        return (nil, nil, nil, err_no_change)
    }
    let main_module = ld.main_modules.must_get_single_main_module(ld)
    mod_file_inner = ld.main_modules.mod_file(main_module)
    if mod_file_inner == nil {
        return (nil, nil, nil, err_no_change)
    }
    (before, err) = mod_file_inner.format()
    if err != nil {
        return (nil, nil, nil, err)
    }
    let mutable list: [&modfile::Require] = nil
    let mutable toolchain = ""
    let mutable go_version = ""
    for m in ld.requirements.root_modules {
        if m.path == "go" {
            go_version = m.version
            continue
        }
        if m.path == "toolchain" {
            toolchain = m.version
            continue
        }
        list = list.appending(&modfile::Require { mod: m, indirect: not ld.requirements.direct[m.path] })
    }
    if go_version == "" {
        base::fatalf("go: internal error: missing go root module in WriteGoMod")
    }
    if gover::compare(go_version, gover::local()) > 0 {
        return (nil, nil, nil, &gover::TooNewError { what: "updating go.mod", go_version: go_version })
    }
    let mutable wrote_go = opts.tidy_wrote_go
    if (not wrote_go and (mod_file_inner.go == nil)) or (mod_file_inner.go.version != go_version) {
        let always_update = (cfg::build_mod == "mod") or (cfg::cmd_name == "mod tidy") or (cfg::cmd_name == "get")
        if (mod_file_inner.go == nil) and (go_version == gover::DEFAULT_GO_MOD_VERSION) and not always_update {
        } else {
            wrote_go = true
            force_go_stmt(mod_file_inner, main_module, go_version)
        }
    }
    let tools = {string: boolean}::new()
    for t in mod_file_inner.tool {
        tools[t.path] = true
    }
    for t_inner in opts.drop_tools {
        tools.remove(t_inner)
    }
    for t_inner_2 in opts.add_tools {
        tools[t_inner_2] = true
    }
    if (tools.length() > 0) and (gover::compare(go_version, gover::GO_MOD_TOOL_VERSION) < 0) and (cfg::cmd_name == "get") {
        if opts.explicit_toolchain {
            return (nil, nil, nil, errors::new(gover::GO_MOD_TOOL_VERSION + " is required for tool directives in go.mod: go get go@" + gover::GO_MOD_TOOL_VERSION + ".0"))
        }
        go_version = gover::GO_MOD_TOOL_VERSION
        force_go_stmt(mod_file_inner, main_module, gover::GO_MOD_TOOL_VERSION)
    }
    if toolchain == "" {
        toolchain = "go" + go_version
    }
    let tool_vers = gover::from_toolchain(toolchain)
    if opts.drop_toolchain or (toolchain == ("go" + go_version)) or ((gover::compare(tool_vers, gover::GO_STRICT_VERSION) < 0) and not opts.explicit_toolchain) {
        mod_file_inner.drop_toolchain_stmt()
    } else {
        mod_file_inner.add_toolchain_stmt(toolchain)
    }
    for path_inner in opts.add_tools {
        mod_file_inner.add_tool(path_inner)
    }
    for path_inner_2 in opts.drop_tools {
        mod_file_inner.drop_tool(path_inner_2)
    }
    if gover::compare(go_version, gover::SEPARATE_INDIRECT_VERSION) < 0 {
        mod_file_inner.set_require(list)
    } else if gover::compare(go_version, gover::SIMPLIFY_REQUIRE_VERSION) < 0 {
        mod_file_inner.set_require_separate_indirect(list)
    } else {
        mod_file_inner.set_require_at_most_two(list)
    }
    mod_file_inner.cleanup()
    (after, err) = mod_file_inner.format()
    if err != nil {
        return (nil, nil, nil, err)
    }
    return (before, after, mod_file_inner, nil)
}

//x:linkname commit_requirements cmd/go/internal/modload.commitRequirements
// commitRequirements ensures go.mod and go.sum are up to date with the current
// requirements.
//
// In "mod" mode, commitRequirements writes changes to go.mod and go.sum.
//
// In "readonly" and "vendor" modes, commitRequirements returns an error if
// go.mod or go.sum are out of date in a semantically significant way.
//
// In workspace mode, commitRequirements only writes changes to go.work.sum.
function commit_requirements(ld: &Loader, ctx: context::Context, opts: WriteOpts) -> Error {
    let mutable err: Error = nil
    _ = err
    function() {
        if ld.in_workspace_mode() {
            err = ld.fetcher().write_go_sum(ctx, keep_sums(ld, ctx, ld.pkg_loader, ld.requirements, ADD_BUILD_LIST_ZIP_SUMS), must_have_complete_requirements(ld))
            return
        }
        let (_, updated_go_mod, mod_file_inner, _tmp) = update_go_mod_from_reqs(ld, ctx, opts)
        err = _tmp
        if err != nil {
            if errors::is_(err, err_no_change) {
                err = nil
                return
            }
            err = err
            return
        }
        let index = ld.main_modules.get_single_index_or_nil(ld)
        let dirty = index.mod_file_is_dirty(mod_file_inner) or (opts.drop_tools.length() > 0) or (opts.add_tools.length() > 0)
        if dirty and (cfg::build_mod != "mod") {
            err = err_go_mod_dirty
            return
        }
        if not dirty and (cfg::cmd_name != "mod tidy") {
            if cfg::cmd_name != "mod init" {
                {
                    let mutable err_inner = ld.fetcher().write_go_sum(ctx, keep_sums(ld, ctx, ld.pkg_loader, ld.requirements, ADD_BUILD_LIST_ZIP_SUMS), must_have_complete_requirements(ld))
                    if err_inner != nil {
                        err = err_inner
                        return
                    }
                }
            }
            err = nil
            return
        }
        let main_module = ld.main_modules.must_get_single_main_module(ld)
        let mod_file_path_inner = mod_file_path(ld.main_modules.mod_root(main_module))
        if fsys::replaced(mod_file_path_inner) {
            if dirty {
                err = errors::new("updates to go.mod needed, but go.mod is part of the overlay specified with -overlay")
                return
            }
            err = nil
            return
        }
        defer function() {
            ld.main_modules.set_index(main_module, index_mod_file(updated_go_mod, mod_file_inner, main_module, false))
            if cfg::cmd_name != "mod init" {
                if err == nil {
                    err = ld.fetcher().write_go_sum(ctx, keep_sums(ld, ctx, ld.pkg_loader, ld.requirements, ADD_BUILD_LIST_ZIP_SUMS), must_have_complete_requirements(ld))
                }
            }
        }()
        {
            let (unlock, mutable err_inner_2) = modfetch::side_lock(ctx)
            if err_inner_2 == nil {
                defer unlock()
            }
        }
        err = lockedfile::transform(mod_file_path_inner, function(old: [byte]) -> ([byte], Error) {
            if bytes::equal(old, updated_go_mod) {
                return (nil, err_no_change)
            }
            if (index != nil) and not bytes::equal(old, index.data) {
                return (nil, fmt::errorf("existing contents have changed since last read"))
            }
            return (updated_go_mod, nil)
        })
        if (err != nil) and (err != err_no_change) {
            err = fmt::errorf("updating go.mod: %w", err)
            return
        }
        err = nil
        return
    }()
    return err
}

//x:linkname keep_sums cmd/go/internal/modload.keepSums
// keepSums returns the set of modules (and go.mod file entries) for which
// checksums would be needed in order to reload the same set of packages
// loaded by the most recent call to LoadPackages or ImportFromFiles,
// including any go.mod files needed to reconstruct the MVS result
// or identify go versions,
// in addition to the checksums for every module in keepMods.
function keep_sums(ld: &Loader, ctx: context::Context, pld: &PackageLoader, rs: &Requirements, which: WhichSums) -> {module_val::Version: boolean} {
    let keep = {module_val::Version: boolean}::new()
    let mutable keep_mod_sums_for_zip_sums = true
    if pld == nil {
        if (gover::compare(ld.main_modules.go_version(ld), gover::TIDY_GO_MOD_SUM_VERSION) < 0) and (cfg::build_mod != "mod") {
            keep_mod_sums_for_zip_sums = false
        }
    } else {
        let mutable keep_pkg_go_mod_sums = true
        if (gover::compare(pld.loader_params.requirements.go_version(ld), gover::TIDY_GO_MOD_SUM_VERSION) < 0) and (pld.loader_params.package_opts.tidy or (cfg::build_mod != "mod")) {
            keep_pkg_go_mod_sums = false
            keep_mod_sums_for_zip_sums = false
        }
        for pkg in pld.pkgs {
            if (pkg.test_of != nil) or ((pkg.mod.path == "") and (pkg.err == nil)) or (module_val::check_import_path(pkg.path) != nil) {
                continue
            }
            if keep_pkg_go_mod_sums {
                let r = resolve_replacement(ld, pkg.mod)
                keep[modkey(r)] = true
            }
            if (rs.pruning == PRUNED) and (pkg.mod.path != "") {
                {
                    let (v, ok) = rs.root_selected(ld, pkg.mod.path)
                    if ok and (v == pkg.mod.version) {
                        {
                            let mutable prefix = pkg.path
                            while prefix != "." {
                                {
                                    let (v_inner, ok_inner) = rs.root_selected(ld, prefix)
                                    if ok_inner and (v_inner != "none") {
                                        let m = module_val::Version { path: prefix, version: v_inner }
                                        let r_inner = resolve_replacement(ld, m)
                                        keep[r_inner] = true
                                    }
                                }
                                prefix = path::dir(prefix)
                            }
                        }
                        continue
                    }
                }
            }
            let (mg, _) = rs.graph(ld, ctx)
            {
                let mutable prefix_inner = pkg.path
                while prefix_inner != "." {
                    {
                        let v_inner_2 = mg.selected(prefix_inner)
                        if v_inner_2 != "none" {
                            let m_inner = module_val::Version { path: prefix_inner, version: v_inner_2 }
                            let r_inner_2 = resolve_replacement(ld, m_inner)
                            keep[r_inner_2] = true
                        }
                    }
                    prefix_inner = path::dir(prefix_inner)
                }
            }
        }
    }
    if rs.graph_field.load() == nil {
        for m_inner_2 in rs.root_modules {
            let r_inner_3 = resolve_replacement(ld, m_inner_2)
            keep[modkey(r_inner_3)] = true
            if which == ADD_BUILD_LIST_ZIP_SUMS {
                keep[r_inner_3] = true
            }
        }
    } else {
        let (mg_inner, _) = rs.graph(ld, ctx)
        mg_inner.walk_breadth_first(function(m_inner_3: module_val::Version) {
            {
                let (_, ok_inner_2) = mg_inner.required_by(m_inner_3)
                if ok_inner_2 {
                    let r_inner_4 = resolve_replacement(ld, m_inner_3)
                    keep[modkey(r_inner_4)] = true
                }
            }
        })
        if which == ADD_BUILD_LIST_ZIP_SUMS {
            for m_inner_4 in mg_inner.build_list() {
                let r_inner_5 = resolve_replacement(ld, m_inner_4)
                if keep_mod_sums_for_zip_sums {
                    keep[modkey(r_inner_5)] = true
                }
                keep[r_inner_5] = true
            }
        }
    }
    return keep
}

newtype WhichSums = int8

const LOADED_ZIP_SUMS_ONLY = (0 as WhichSums)
const ADD_BUILD_LIST_ZIP_SUMS = (1 as WhichSums)

// modkey returns the module.Version under which the checksum for m's go.mod
// file is stored in the go.sum file.
function modkey(m: module_val::Version) -> module_val::Version {
    return module_val::Version { path: m.path, version: m.version + "/go.mod" }
}

//x:linkname suggest_module_path cmd/go/internal/modload.suggestModulePath
function suggest_module_path(path_inner: string) -> string {
    let mutable m: string = ""
    let mutable i = path_inner.length()
    while (i > 0) and ((('0' <= path_inner[i - 1]) and (path_inner[i - 1] <= '9')) or (path_inner[i - 1] == '.')) {
        i -= 1
    }
    let mutable url = path_inner[..<i]
    url = strings::trim_suffix(url, "/v")
    url = strings::trim_suffix(url, "/")
    let f = function(c: character) -> boolean {
        return (c > '9') or (c < '0')
    }
    let s = strings::fields_func(path_inner[i..], f)
    if s.length() > 0 {
        m = s[0]
    }
    m = strings::trim_left(m, "0")
    if (m == "") or (m == "1") {
        return url + "/v2"
    }
    return url + "/v" + m
}

//x:linkname suggest_gopkg_in cmd/go/internal/modload.suggestGopkgIn
function suggest_gopkg_in(path_inner: string) -> string {
    let mutable m: string = ""
    let mutable i = path_inner.length()
    while (i > 0) and ((('0' <= path_inner[i - 1]) and (path_inner[i - 1] <= '9')) or (path_inner[i - 1] == '.')) {
        i -= 1
    }
    let mutable url = path_inner[..<i]
    url = strings::trim_suffix(url, ".v")
    url = strings::trim_suffix(url, "/v")
    url = strings::trim_suffix(url, "/")
    let f = function(c: character) -> boolean {
        return (c > '9') or (c < '0')
    }
    let s = strings::fields_func(path_inner, f)
    if s.length() > 0 {
        m = s[0]
    }
    m = strings::trim_left(m, "0")
    if m == "" {
        return url + ".v1"
    }
    return url + ".v" + m
}

//x:linkname check_godebug cmd/go/internal/modload.CheckGodebug
export function check_godebug(verb: string, k: string, v: string) -> Error {
    if strings::contains_any(k, " \t") {
        return fmt::errorf("key contains space")
    }
    if strings::contains_any(v, " \t") {
        return fmt::errorf("value contains space")
    }
    if strings::contains_any(k, ",") {
        return fmt::errorf("key contains comma")
    }
    if strings::contains_any(v, ",") {
        return fmt::errorf("value contains comma")
    }
    if k == "default" {
        if not strings::has_prefix(v, "go") or not gover::is_valid(v["go".length()..]) {
            return fmt::errorf("value for default= must be goVERSION")
        }
        if gover::compare(v["go".length()..], gover::local()) > 0 {
            return fmt::errorf("default=%s too new (toolchain is go%s)", v, gover::local())
        }
        return nil
    }
    if godebugs::lookup(k) != nil {
        return nil
    }
    for info in godebugs::removed {
        if info.name == k {
            if info.old(v) {
                return fmt::errorf("removed GODEBUG %q set to old value %q (https://go.dev/doc/godebug#go-1%v)", k, v, info.removed)
            }
            return nil
        }
    }
    return fmt::errorf("unknown %s %q", verb, k)
}
