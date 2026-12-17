// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module server

import bytes
import context
import encoding.json
import errors
import fmt
import x.types
import io
import log
import maps
import os
import path.filepath
import regexp
import runtime
import runtime.pprof
import slices
import sort
import strings
import sync
import "github.com/fatih/gomodifytags/modifytags"
import "golang.org/x/mod/modfile"
import "golang.org/x/telemetry/counter"
import "golang.org/x/tools/go/ast/astutil"
import "golang.org/x/tools/gopls/internal/cache"
import "golang.org/x/tools/gopls/internal/cache/metadata"
import "golang.org/x/tools/gopls/internal/cache/parsego"
import "golang.org/x/tools/gopls/internal/debug"
import "golang.org/x/tools/gopls/internal/file"
import "golang.org/x/tools/gopls/internal/golang"
import "golang.org/x/tools/gopls/internal/progress"
import "golang.org/x/tools/gopls/internal/protocol"
import "golang.org/x/tools/gopls/internal/protocol/command"
import "golang.org/x/tools/gopls/internal/settings"
import "golang.org/x/tools/gopls/internal/util/bug"
import "golang.org/x/tools/gopls/internal/util/tokeninternal"
import "golang.org/x/tools/gopls/internal/vulncheck"
import "golang.org/x/tools/gopls/internal/vulncheck/scan"
import "golang.org/x/tools/internal/collection/set"
import "golang.org/x/tools/internal/diff"
import "golang.org/x/tools/internal/event"
import "golang.org/x/tools/internal/gocommand"
import "golang.org/x/tools/internal/jsonrpc2"
import "golang.org/x/tools/internal/typesinternal"

export function (s: &Server).execute_command(mutable ctx: context::Context, mutable params: &protocol::ExecuteCommandParams) -> (any, Error) {
    let (_tmp, done) = event::start(ctx, "server.ExecuteCommand")
    ctx = _tmp
    defer done()
    if s.options().verbose_work_done_progress {
        let work = s.progress_field.start(ctx, params.command, "Verbose: running command...", nil, nil)
        defer work.end(ctx, "Done.")
    }
    if not slices::contains(s.options().supported_commands, params.command) {
        return (nil, fmt::errorf("%s is not a supported command", params.command))
    }
    if params.arguments.length() > 0 {
        let last = params.arguments[params.arguments.length() - 1]
        let meta: struct { export source: string `json:"source" xml:"Source,xdefault"` } = struct { export source: string `json:"source" xml:"Source,xdefault"` } {}
        {
            let err = json::unmarshal(last, &meta)
            if (err == nil) and (meta.source != "") {
                let command_name = strings::trim_prefix(params.command, "gopls.")
                let counter_name = fmt::sprintf("gopls/cmd/source:%s-%s", command_name, meta.source)
                counter::new(counter_name).inc()
                params.arguments = params.arguments[..<params.arguments.length() - 1]
            }
        }
    }
    if params.form_answers.length() != 0 {
        let command_name_1 = strings::trim_prefix(params.command, "gopls.")
        let counter_name_1 = fmt::sprintf("gopls/interactive/command:%s", command_name_1)
        counter::new(counter_name_1).inc()
    }
    let handler = &CommandHandler { s: s, params: params }
    let (result, err_1) = command::dispatch(ctx, params, handler)
    if err_1 != nil {
        if errors::is(err_1, command::err_pending_answer) {
            return (nil, fmt::errorf("internal error, command requires additional information: %w", err_1))
        }
        return (nil, err_1)
    }
    {
        let (action, ok) = try_as<command::Action>(result)
        if ok {
            return (nil, action.perform(ctx))
        }
    }
    return (result, nil)
}

struct CommandHandler {
    s: &Server,
    params: &protocol::ExecuteCommandParams,
}

export function (h: &CommandHandler).modules(ctx: context::Context, args: command::ModulesArgs) -> (command::ModulesResult, Error) {
    let keep_module = function(go_mod: protocol::DocumentURI) -> boolean {
        if not args.dir.encloses(go_mod) {
            return false
        }
        let (rel, err) = filepath::rel(args.dir.path(), go_mod.path())
        if err != nil {
            return false
        }
        assert(go_mod.base() == "go.mod", fmt::sprintf("invalid go.mod path: want go.mod, got %q", go_mod.path()))
        let nparts = strings::count(rel, (filepath::SEPARATOR as string))
        return (args.max_depth < 0) or (nparts <= args.max_depth)
    }
    let mutable result: command::ModulesResult = command::ModulesResult {}
    let seen = make(set::Set<protocol::DocumentURI>)
    for v in h.s.session.views() {
        let (s, release, mutable err_1) = v.snapshot()
        if err_1 != nil {
            return (command::ModulesResult {}, err_1)
        }
        defer release()
        for mod_file in v.mod_files() {
            if not keep_module(mod_file) {
                continue
            }
            if not seen.insert(mod_file) {
                continue
            }
            let (fh, mutable err_2) = s.read_file(ctx, mod_file)
            if err_2 != nil {
                return (command::ModulesResult {}, err_2)
            }
            let (mod, _tmp) = s.parse_mod(ctx, fh)
            err_2 = _tmp
            if err_2 != nil {
                return (command::ModulesResult {}, err_2)
            }
            if mod.file.module == nil {
                continue
            }
            result.modules = result.modules.appending(command::Module { path: mod.file.module.mod.path, version: mod.file.module.mod.version, go_mod: mod.uri })
        }
    }
    return (result, nil)
}

export function (h: &CommandHandler).packages(ctx: context::Context, args: command::PackagesArgs) -> (command::PackagesResult, Error) {
    let mutable dirs = ([protocol::DocumentURI])::with_length(args.files.length())
    for (i, file_1) in args.files {
        if filepath::ext(file_1.path()) == ".go" {
            dirs[i] = file_1.dir()
        } else {
            dirs[i] = file_1
        }
    }
    let keep_package = function(pkg: &metadata::Package) -> boolean {
        for file_2 in pkg.go_files {
            for dir in dirs {
                if (file_2.dir() == dir) or (args.recursive and dir.encloses(file_2)) {
                    return true
                }
            }
        }
        return false
    }
    let mutable result = command::PackagesResult { module: ({string: command::Module})::new() }
    let mutable err_1 = h.run(ctx, CommandConfig { progress: "Packages" }, function(ctx_1: context::Context, _: CommandDeps) -> Error {
        for view in h.s.session.views() {
            let (snapshot, release, mutable err) = view.snapshot()
            if err != nil {
                return err
            }
            defer release()
            let (mutable metas, _tmp) = snapshot.workspace_metadata(ctx_1)
            err = _tmp
            if err != nil {
                return err
            }
            metas = slices::delete_func(metas, function(meta: &metadata::Package) -> boolean {
                return meta.is_intermediate_test_variant() or not keep_package(meta)
            })
            let start = result.packages.length()
            for meta_1 in metas {
                let mutable mod: command::Module = command::Module {}
                if meta_1.module != nil {
                    mod = command::Module { path: meta_1.module.path, version: meta_1.module.version, go_mod: protocol::uri_from_path(meta_1.module.go_mod) }
                    result.module[mod.path] = mod
                }
                result.packages = result.packages.appending(command::Package { path: (meta_1.pkg_path as string), for_test: (meta_1.for_test as string), module_path: mod.path })
            }
            if (args.mode & command::NEED_TESTS) == 0 {
                continue
            }
            let mutable ids: [cache::PackageID] = nil
            for meta_2 in metas {
                ids = ids.appending(meta_2.id)
            }
            let (all_tests, _tmp_1) = snapshot.tests(ctx_1, ids...)
            err = _tmp_1
            if err != nil {
                return err
            }
            for (i_1, tests) in all_tests {
                let mutable pkg_1 = &result.packages[start + i_1]
                let mutable file_by_path = ({protocol::DocumentURI: &command::TestFile})::new()
                for test in tests.all() {
                    let test_1 = command::TestCase { name: test.name, loc: test.location }
                    let (mutable file_3, ok) = file_by_path[test_1.loc.uri]
                    if not ok {
                        let f = command::TestFile { uri: test_1.loc.uri }
                        let i_2 = pkg_1.test_files.length()
                        pkg_1.test_files = pkg_1.test_files.appending(f)
                        file_3 = &pkg_1.test_files[i_2]
                        file_by_path[test_1.loc.uri] = file_3
                    }
                    file_3.tests = file_3.tests.appending(test_1)
                }
            }
        }
        return nil
    })
    return (result, err_1)
}

export function (h: &CommandHandler).maybe_prompt_for_telemetry(ctx: context::Context) -> Error {
    if not h.s.options().telemetry_prompt {
        concurrently { h.s.maybe_prompt_for_telemetry_1(ctx, true) }
    }
    return nil
}

export function (self_recv: &CommandHandler).add_telemetry_counters(_: context::Context, args: command::AddTelemetryCountersArgs) -> Error {
    if args.names.length() != args.values.length() {
        return fmt::errorf("Names and Values must have the same length")
    }
    for (i, n) in args.names {
        let v = args.values[i]
        if (n == "") or (v < 0) {
            continue
        }
        counter::add("fwd/" + n, v)
    }
    return nil
}

export function (c: &CommandHandler).add_test(ctx: context::Context, loc: protocol::Location) -> (&protocol::WorkspaceEdit, Error) {
    let result: &protocol::WorkspaceEdit = nil
    let err_2 = c.run(ctx, CommandConfig { for_uri: loc.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        if deps.snapshot.file_kind(deps.fh) != file::GO {
            return fmt::errorf("can't add test for non-Go file")
        }
        let (docedits, show, err) = golang::add_test_for_func(ctx_1, deps.snapshot, loc)
        if err != nil {
            return err
        }
        {
            let err_1 = apply_changes(ctx_1, c.s.client, docedits)
            if err_1 != nil {
                return err_1
            }
        }
        if show != nil {
            show_document_impl(ctx_1, c.s.client, (show.uri as protocol::URI), &show.range, c.s.options())
        }
        return nil
    })
    return (result, err_2)
}

export function (c: &CommandHandler).lsp(ctx: context::Context, param: command::LSPArgs) -> (any, Error) {
    let (response, valid, err) = protocol::server_dispatch_call(ctx, c.s, param.method, param.param)
    if not valid {
        return (nil, fmt::errorf("method %s does not exist", param.method))
    }
    return (response, err)
}

// commandConfig configures common command set-up and execution.
struct CommandConfig {
    require_save: boolean,
    progress: string,
    progress_style: settings::WorkDoneProgressStyle,
    for_view: string,
    for_uri: protocol::DocumentURI,
}

// commandDeps is evaluated from a commandConfig. Note that not all fields may
// be populated, depending on which configuration is set. See comments in-line
// for details.
struct CommandDeps {
    snapshot: &cache::Snapshot,
    fh: file::Handle,
    work: &progress::WorkDone,
}

type CommandFunc = (context::Context, CommandDeps) -> Error

// These strings are reported as the final WorkDoneProgressEnd message
// for each workspace/executeCommand request.
export const COMMAND_CANCELED = "canceled"
export const COMMAND_FAILED = "failed"
export const COMMAND_COMPLETED = "completed"

// run performs command setup for command execution, and invokes the given run
// function. If cfg.async is set, run executes the given func in a separate
// goroutine, and returns as soon as setup is complete and the goroutine is
// scheduled.
//
// Invariant: if the resulting error is non-nil, the given run func will
// (eventually) be executed exactly once.
function (c: &CommandHandler).run(mutable ctx: context::Context, cfg: CommandConfig, run: CommandFunc) -> Error {
    let mutable err: Error = nil
    _ = err
    if cfg.require_save {
        let mutable unsaved: [string] = nil
        for overlay in c.s.session.overlays() {
            if not overlay.same_contents_on_disk() {
                unsaved = unsaved.appending(overlay.uri().path())
            }
        }
        if unsaved.length() > 0 {
            return fmt::errorf("All files must be saved first (unsaved: %v).", unsaved)
        }
    }
    let mutable deps: CommandDeps = CommandDeps {}
    let mutable release: () -> unit = nil
    if (cfg.for_uri != "") and (cfg.for_view != "") {
        return bug::errorf("internal error: forURI=%q, forView=%q", cfg.for_uri, cfg.for_view)
    }
    if cfg.for_uri != "" {
        (deps.fh, deps.snapshot, release, err) = c.s.session.file_of(ctx, cfg.for_uri)
        if err != nil {
            return err
        }
    } else if cfg.for_view != "" {
        let (view, mutable err_1) = c.s.session.view(cfg.for_view)
        if err_1 != nil {
            return err_1
        }
        (deps.snapshot, release, err_1) = view.snapshot()
        if err_1 != nil {
            return err_1
        }
    } else {
        release = function() {
        }
    }
    let (_tmp, cancel) = context::with_cancel(context::without_cancel(ctx))
    ctx = _tmp
    if cfg.progress != "" {
        let mutable header = ""
        if c.s.options().supported_work_done_progress_formats.contains(cfg.progress_style) and (cfg.progress_style != "") {
            header = fmt::sprintf("style: %s\n\n", cfg.progress_style)
        }
        deps.work = c.s.progress_field.start(ctx, cfg.progress, header + "Running...", c.params.work_done_token, cancel)
    }
    let runcmd = function() -> Error {
        defer release()
        defer cancel()
        let err_2 = run(ctx, deps)
        if deps.work != nil {
            when {
                errors::is(err_2, context::canceled) => {
                    deps.work.end(ctx, COMMAND_CANCELED)
                }
                errors::is(err_2, command::err_pending_answer) => {
                    deps.work.end(ctx, COMMAND_COMPLETED)
                }
                (err_2 != nil) => {
                    event::error_val(ctx, "command error", err_2)
                    deps.work.end(ctx, COMMAND_FAILED)
                }
                _ => {
                    deps.work.end(ctx, COMMAND_COMPLETED)
                }
            }
        }
        return err_2
    }
    if c.params.command == "gopls.run_govulncheck" {
        if cfg.progress == "" {
            log::fatalf("asynchronous command gopls.run_govulncheck does not enable progress reporting")
        }
        concurrently { function() {
            {
                let err_3 = runcmd()
                if err_3 != nil {
                    show_message(ctx, c.s.client, protocol::ERROR, err_3.error())
                }
            }
        }() }
        return nil
    }
    return runcmd()
}

export function (c: &CommandHandler).apply_fix(ctx: context::Context, args: command::ApplyFixArgs) -> (&protocol::WorkspaceEdit, Error) {
    let mutable result: &protocol::WorkspaceEdit = nil
    let err_1 = c.run(ctx, CommandConfig { for_uri: args.location.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (changes, err) = golang::apply_fix(ctx_1, args.fix, deps.snapshot, deps.fh, args.location.range)
        if err != nil {
            return err
        }
        let wsedit = protocol::new_workspace_edit(changes...)
        if args.resolve_edits {
            result = wsedit
            return nil
        }
        return apply_changes(ctx_1, c.s.client, changes)
    })
    return (result, err_1)
}

export function (c: &CommandHandler).regenerate_cx(ctx: context::Context, args: command::URIArg) -> Error {
    return c.run(ctx, CommandConfig { progress: "Regenerating Cgo" }, function(ctx_1: context::Context, _: CommandDeps) -> Error {
        return c.modify_state(ctx_1, FROM_REGENERATE_CX, function() -> (&cache::Snapshot, () -> unit, Error) {
            let (v, err) = c.s.session.reset_view(ctx_1, args.uri)
            if err != nil {
                return (nil, nil, err)
            }
            return v.snapshot()
        })
    })
}

// modifyState performs an operation that modifies the snapshot state.
//
// It causes a snapshot diagnosis for the provided ModificationSource.
function (c: &CommandHandler).modify_state(ctx: context::Context, source: ModificationSource, work: () -> (&cache::Snapshot, () -> unit, Error)) -> Error {
    let wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(1)
    defer wg.done()
    if c.s.options().verbose_work_done_progress {
        let work_1 = c.s.progress_field.start(ctx, diagnostic_work_title(source), "Calculating file diagnostics...", nil, nil)
        concurrently { function() {
            wg.wait()
            work_1.end(ctx, "Done.")
        }() }
    }
    let (snapshot, release, err) = work()
    if err != nil {
        return err
    }
    wg.go(function() {
        c.s.diagnose_snapshot(snapshot.background_context(), snapshot, nil, 0)
        release()
    })
    return nil
}

export function (c: &CommandHandler).check_upgrades(ctx: context::Context, args: command::CheckUpgradesArgs) -> Error {
    return c.run(ctx, CommandConfig { for_uri: args.uri, progress: "Checking for upgrades" }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        return c.modify_state(ctx_1, FROM_CHECK_UPGRADES, function() -> (&cache::Snapshot, () -> unit, Error) {
            let (upgrades, err) = c.s.get_upgrades(ctx_1, deps.snapshot, args.uri, args.modules)
            if err != nil {
                return (nil, nil, err)
            }
            return c.s.session.invalidate_view(ctx_1, deps.snapshot.view(), cache::StateChange { module_upgrades: ({protocol::DocumentURI: {string: string}}) { args.uri: upgrades } })
        })
    })
}

export function (c: &CommandHandler).add_dependency(ctx: context::Context, args: command::DependencyArgs) -> Error {
    return c.go_get_module(ctx, args)
}

export function (c: &CommandHandler).upgrade_dependency(ctx: context::Context, args: command::DependencyArgs) -> Error {
    return c.go_get_module(ctx, args)
}

export function (c: &CommandHandler).reset_go_mod_diagnostics(ctx: context::Context, args: command::ResetGoModDiagnosticsArgs) -> Error {
    return c.run(ctx, CommandConfig { for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        return c.modify_state(ctx_1, FROM_RESET_GO_MOD_DIAGNOSTICS, function() -> (&cache::Snapshot, () -> unit, Error) {
            return c.s.session.invalidate_view(ctx_1, deps.snapshot.view(), cache::StateChange { module_upgrades: ({protocol::DocumentURI: {string: string}}) { deps.fh.uri(): nil }, vulns: ({protocol::DocumentURI: &vulncheck::Result}) { deps.fh.uri(): nil } })
        })
    })
}

export function (c: &CommandHandler).go_get_module(ctx: context::Context, args: command::DependencyArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Running go get", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        return c.s.run_go_mod_update_commands(ctx_1, deps.snapshot, args.uri, function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
            return run_go_get_module(invoke, args.add_require, args.go_cmd_args)
        })
    })
}

// TODO(rFindley): UpdateGoSum, Tidy, and Vendor could probably all be one command.
export function (c: &CommandHandler).update_go_sum(ctx: context::Context, args: command::URIArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Updating go.sum" }, function(ctx_1: context::Context, _: CommandDeps) -> Error {
        for uri in args.ur_is {
            let (fh, snapshot, release, err) = c.s.session.file_of(ctx_1, uri)
            if err != nil {
                return err
            }
            defer release()
            {
                let err_2 = c.s.run_go_mod_update_commands(ctx_1, snapshot, fh.uri(), function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
                    let (_, err_1) = invoke("list", "all")
                    return err_1
                })
                if err_2 != nil {
                    return err_2
                }
            }
        }
        return nil
    })
}

export function (c: &CommandHandler).tidy(ctx: context::Context, args: command::URIArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Running go mod tidy" }, function(ctx_1: context::Context, _: CommandDeps) -> Error {
        for uri in args.ur_is {
            let (fh, snapshot, release, err) = c.s.session.file_of(ctx_1, uri)
            if err != nil {
                return err
            }
            defer release()
            {
                let err_2 = c.s.run_go_mod_update_commands(ctx_1, snapshot, fh.uri(), function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
                    let (_, err_1) = invoke("mod", "tidy")
                    return err_1
                })
                if err_2 != nil {
                    return err_2
                }
            }
        }
        return nil
    })
}

export function (c: &CommandHandler).vendor(ctx: context::Context, args: command::URIArg) -> Error {
    return c.run(ctx, CommandConfig { require_save: true, progress: "Running go mod vendor", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let stderr = &bytes::Buffer {}
        let (inv, cleanup_invocation, mutable err) = deps.snapshot.go_command_invocation(cache::NETWORK_OK, args.uri.dir_path(), "mod", ([string]) { "vendor" })
        if err != nil {
            return err
        }
        defer cleanup_invocation()
        err = deps.snapshot.view().go_command_runner().run_piped(ctx_1, *inv, &bytes::Buffer {}, stderr)
        if err != nil {
            return fmt::errorf("running go mod vendor failed: %v\nstderr:\n%s", err, stderr.string())
        }
        return nil
    })
}

export function (c: &CommandHandler).edit_go_directive(ctx: context::Context, args: command::EditGoDirectiveArgs) -> Error {
    return c.run(ctx, CommandConfig { require_save: true, for_uri: args.uri }, function(ctx_1: context::Context, _: CommandDeps) -> Error {
        let (fh, snapshot, release, err) = c.s.session.file_of(ctx_1, args.uri)
        if err != nil {
            return err
        }
        defer release()
        {
            let err_2 = c.s.run_go_mod_update_commands(ctx_1, snapshot, fh.uri(), function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
                let (_, err_1) = invoke("mod", "edit", "-go", args.version)
                return err_1
            })
            if err_2 != nil {
                return err_2
            }
        }
        return nil
    })
}

export function (c: &CommandHandler).remove_dependency(ctx: context::Context, args: command::RemoveDependencyArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Removing dependency", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        if args.only_diagnostic {
            return c.s.run_go_mod_update_commands(ctx_1, deps.snapshot, args.uri, function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
                {
                    let err = run_go_get_module(invoke, false, ([string]) { "--", args.module_path + "@none" })
                    if err != nil {
                        return err
                    }
                }
                let (_, err_1) = invoke("mod", "tidy")
                return err_1
            })
        }
        let (pm, mutable err_2) = deps.snapshot.parse_mod(ctx_1, deps.fh)
        if err_2 != nil {
            return err_2
        }
        let (edits, _tmp) = drop_dependency(pm, args.module_path)
        err_2 = _tmp
        if err_2 != nil {
            return err_2
        }
        return apply_changes(ctx_1, c.s.client, ([protocol::DocumentChange]) { protocol::document_change_edit(deps.fh, edits) })
    })
}

// dropDependency returns the edits to remove the given require from the go.mod
// file.
function drop_dependency(pm: &cache::ParsedModule, module_path: string) -> ([protocol::TextEdit], Error) {
    let (copied, mutable err) = modfile::parse("", pm.mapper.content, nil)
    if err != nil {
        return (nil, err)
    }
    {
        let mutable err_1 = copied.drop_require(module_path)
        if err_1 != nil {
            return (nil, err_1)
        }
    }
    copied.cleanup()
    let (new_content, _tmp) = copied.format()
    err = _tmp
    if err != nil {
        return (nil, err)
    }
    let diff_1 = diff::bytes(pm.mapper.content, new_content)
    return protocol::edits_from_diff_edits(pm.mapper, diff_1)
}

export function (c: &CommandHandler).doc(ctx: context::Context, args: command::DocArgs) -> (protocol::URI, Error) {
    if args.location.uri == "" {
        return ("", errors::new("missing location URI"))
    }
    let mutable result: protocol::URI = ""
    let mutable err_1 = c.run(ctx, CommandConfig { progress: "", for_uri: args.location.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (pkg, pgf, mutable err) = golang::narrowest_package_for_file(ctx_1, deps.snapshot, args.location.uri)
        if err != nil {
            return err
        }
        let (start, end, _tmp) = pgf.range_pos(args.location.range)
        err = _tmp
        if err != nil {
            return err
        }
        let (web, _tmp_1) = c.s.get_web()
        err = _tmp_1
        if err != nil {
            return err
        }
        let (pkgpath, fragment, _) = golang::doc_fragment(pkg, pgf, start, end)
        result = web.pkg_url(deps.snapshot.view().id(), pkgpath, fragment)
        if args.show_document {
            open_client_browser(ctx_1, c.s.client, "Doc", result, c.s.options())
        }
        return nil
    })
    return (result, err_1)
}

export function (c: &CommandHandler).run_tests(ctx: context::Context, args: command::RunTestsArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Running go test", require_save: true, for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        jsonrpc2::async(ctx_1)
        return c.run_tests_1(ctx_1, deps.snapshot, deps.work, args.uri, args.tests, args.benchmarks)
    })
}

function (c: &CommandHandler).run_tests_1(ctx: context::Context, snapshot: &cache::Snapshot, work: &progress::WorkDone, uri: protocol::DocumentURI, tests: [string], benchmarks: [string]) -> Error {
    let (meta, err) = snapshot.narrowest_metadata_for_file(ctx, uri)
    if err != nil {
        return err
    }
    let pkg_path = (meta.for_test as string)
    let buf = &bytes::Buffer {}
    let ew = progress::new_event_writer(ctx, "test")
    let out = io::multi_writer(ew, progress::new_work_done_writer(ctx, work), buf)
    let mutable failed_tests: integer = 0
    for func_name in tests {
        let args = ([string]) { pkg_path, "-v", "-count=1", fmt::sprintf("-run=^%s$", regexp::quote_meta(func_name)) }
        let (inv, cleanup_invocation, err_1) = snapshot.go_command_invocation(cache::NO_NETWORK, uri.dir_path(), "test", args)
        if err_1 != nil {
            return err_1
        }
        defer cleanup_invocation()
        {
            let err_2 = snapshot.view().go_command_runner().run_piped(ctx, *inv, out, out)
            if err_2 != nil {
                if errors::is(err_2, context::canceled) {
                    return err_2
                }
                failed_tests += 1
            }
        }
    }
    let mutable failed_benchmarks: integer = 0
    for func_name_1 in benchmarks {
        let (inv_1, cleanup_invocation_1, err_3) = snapshot.go_command_invocation(cache::NO_NETWORK, uri.dir_path(), "test", ([string]) { pkg_path, "-v", "-run=^$", fmt::sprintf("-bench=^%s$", regexp::quote_meta(func_name_1)) })
        if err_3 != nil {
            return err_3
        }
        defer cleanup_invocation_1()
        {
            let err_4 = snapshot.view().go_command_runner().run_piped(ctx, *inv_1, out, out)
            if err_4 != nil {
                if errors::is(err_4, context::canceled) {
                    return err_4
                }
                failed_benchmarks += 1
            }
        }
    }
    let mutable title: string = ""
    if (tests.length() > 0) and (benchmarks.length() > 0) {
        title = "tests and benchmarks"
    } else if tests.length() > 0 {
        title = "tests"
    } else if benchmarks.length() > 0 {
        title = "benchmarks"
    } else {
        return errors::new("No functions were provided")
    }
    let mutable message = fmt::sprintf("all %s passed", title)
    if (failed_tests > 0) and (failed_benchmarks > 0) {
        message = fmt::sprintf("%d / %d tests failed and %d / %d benchmarks failed", failed_tests, tests.length(), failed_benchmarks, benchmarks.length())
    } else if failed_tests > 0 {
        message = fmt::sprintf("%d / %d tests failed", failed_tests, tests.length())
    } else if failed_benchmarks > 0 {
        message = fmt::sprintf("%d / %d benchmarks failed", failed_benchmarks, benchmarks.length())
    }
    if (failed_tests > 0) or (failed_benchmarks > 0) {
        message += "\n" + buf.string()
    }
    show_message(ctx, c.s.client, protocol::INFO, message)
    if (failed_tests > 0) or (failed_benchmarks > 0) {
        return errors::new("gopls.test command failed")
    }
    return nil
}

export function (c: &CommandHandler).generate(ctx: context::Context, args: command::GenerateArgs) -> Error {
    let mutable title = "Running go generate ."
    if args.recursive {
        title = "Running go generate ./..."
    }
    return c.run(ctx, CommandConfig { require_save: true, progress: title, for_uri: args.dir }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let er = progress::new_event_writer(ctx_1, "generate")
        let mutable pattern = "."
        if args.recursive {
            pattern = "./..."
        }
        let (inv, cleanup_invocation, err) = deps.snapshot.go_command_invocation(cache::NETWORK_OK, args.dir.path(), "generate", ([string]) { "-x", pattern })
        if err != nil {
            return err
        }
        defer cleanup_invocation()
        let stderr = io::multi_writer(er, progress::new_work_done_writer(ctx_1, deps.work))
        {
            let err_1 = deps.snapshot.view().go_command_runner().run_piped(ctx_1, *inv, er, stderr)
            if err_1 != nil {
                return err_1
            }
        }
        return nil
    })
}

export function (c: &CommandHandler).go_get_package(ctx: context::Context, args: command::GoGetPackageArgs) -> Error {
    return c.run(ctx, CommandConfig { for_uri: args.uri, progress: "Running go get" }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let snapshot = deps.snapshot
        let mod_uri = snapshot.go_mod_for_file(args.uri)
        if mod_uri == "" {
            return fmt::errorf("no go.mod file found for %s", args.uri)
        }
        let (temp_dir, cleanup_mod_dir, mutable err) = cache::temp_mod_dir(ctx_1, snapshot, mod_uri)
        if err != nil {
            return fmt::errorf("creating a temp go.mod: %v", err)
        }
        defer cleanup_mod_dir()
        let (inv, cleanup_invocation, _tmp) = snapshot.go_command_invocation(cache::NETWORK_OK, mod_uri.dir_path(), "list", ([string]) { "-f", "{{.Module.Path}}@{{.Module.Version}}", "-mod=mod", "-modfile=" + filepath::join(temp_dir, "go.mod"), "--", args.pkg }, "GOWORK=off")
        err = _tmp
        if err != nil {
            return err
        }
        defer cleanup_invocation()
        let (stdout, _tmp_1) = snapshot.view().go_command_runner().run(ctx_1, *inv)
        err = _tmp_1
        if err != nil {
            return err
        }
        let ver = strings::trim_space(stdout.string())
        return c.s.run_go_mod_update_commands(ctx_1, snapshot, args.uri, function(invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error {
            if args.add_require {
                {
                    let err_1 = add_module_require(invoke, ([string]) { ver })
                    if err_1 != nil {
                        return err_1
                    }
                }
            }
            let (_, err_2) = invoke("get", "-d", "--", args.pkg)
            return err_2
        })
    })
}

function (s: &Server).run_go_mod_update_commands(ctx: context::Context, snapshot: &cache::Snapshot, uri: protocol::DocumentURI, run: (invoke: ([string]...) -> (&bytes::Buffer, Error)) -> Error) -> Error {
    let mod_uri = snapshot.go_mod_for_file(uri)
    if mod_uri == "" {
        return fmt::errorf("no go.mod file found for %s", uri.path())
    }
    let (new_mod_bytes, new_sum_bytes, mutable err) = snapshot.run_go_mod_update_commands(ctx, mod_uri, run)
    if err != nil {
        return err
    }
    let sum_uri = protocol::uri_from_path(strings::trim_suffix(mod_uri.path(), ".mod") + ".sum")
    let (mod_change, _tmp) = compute_edit_change(ctx, snapshot, mod_uri, new_mod_bytes)
    err = _tmp
    if err != nil {
        return err
    }
    let (sum_change, _tmp_1) = compute_edit_change(ctx, snapshot, sum_uri, new_sum_bytes)
    err = _tmp_1
    if err != nil {
        return err
    }
    let mutable changes: [protocol::DocumentChange] = nil
    if mod_change.valid() {
        changes = changes.appending(mod_change)
    }
    if sum_change.valid() {
        changes = changes.appending(sum_change)
    }
    return apply_changes(ctx, s.client, changes)
}

// computeEditChange computes the edit change required to transform the
// snapshot file specified by uri to the provided new content.
// Beware: returns a DocumentChange that is !Valid() if none were necessary.
//
// If the file is not open, computeEditChange simply writes the new content to
// disk.
//
// TODO(rfindley): fix this API asymmetry. It should be up to the caller to
// write the file or apply the edits.
function compute_edit_change(ctx: context::Context, snapshot: &cache::Snapshot, uri: protocol::DocumentURI, new_content: [byte]) -> (protocol::DocumentChange, Error) {
    let (fh, mutable err) = snapshot.read_file(ctx, uri)
    if err != nil {
        return (protocol::DocumentChange {}, err)
    }
    let (old_content, _tmp) = fh.content()
    err = _tmp
    if (err != nil) and not os::is_not_exist(err) {
        return (protocol::DocumentChange {}, err)
    }
    if bytes::equal(old_content, new_content) {
        return (protocol::DocumentChange {}, nil)
    }
    if not snapshot.is_open(uri) {
        let mutable err_1 = os::write_file(uri.path(), new_content, 0666)
        return (protocol::DocumentChange {}, err_1)
    }
    let m = protocol::new_mapper(fh.uri(), old_content)
    let diff_1 = diff::bytes(old_content, new_content)
    let (textedits, _tmp_1) = protocol::edits_from_diff_edits(m, diff_1)
    err = _tmp_1
    if err != nil {
        return (protocol::DocumentChange {}, err)
    }
    return (protocol::document_change_edit(fh, textedits), nil)
}

// TODO(hxjiang): hide from command bodies; effects belong in an Action.
function apply_changes(ctx: context::Context, cli: protocol::Client, changes: [protocol::DocumentChange]) -> Error {
    if changes.length() == 0 {
        return nil
    }
    let (response, err) = cli.apply_edit(ctx, &protocol::ApplyWorkspaceEditParams { edit: *protocol::new_workspace_edit(changes...) })
    if err != nil {
        return err
    }
    if not response.applied {
        return fmt::errorf("edits not applied because of %s", response.failure_reason)
    }
    return nil
}

// applyEdits is the deferred form of [applyChanges]: a command returns one to
// have the edits applied once it has completed successfully.
struct ApplyEdits {
    cli: protocol::Client,
    changes: [protocol::DocumentChange],
}

let _: command::Action = ApplyEdits {}

export function (a: ApplyEdits).perform(ctx: context::Context) -> Error {
    return apply_changes(ctx, a.cli, a.changes)
}

function run_go_get_module(invoke: ([string]...) -> (&bytes::Buffer, Error), add_require: boolean, args: [string]) -> Error {
    if add_require {
        {
            let err = add_module_require(invoke, args)
            if err != nil {
                return err
            }
        }
    }
    let (_, err_1) = invoke(([string]) { "get", "-d" }.extend(args)...)
    return err_1
}

function add_module_require(invoke: ([string]...) -> (&bytes::Buffer, Error), args: [string]) -> Error {
    let mutable cmd = ([string]) { "mod", "edit" }
    for arg in args {
        if arg == "--" {
            continue
        }
        cmd = cmd.appending("-require=" + arg)
    }
    let (_, err) = invoke(cmd...)
    return err
}

// TODO(rfindley): inline.
function (s: &Server).get_upgrades(ctx: context::Context, snapshot: &cache::Snapshot, uri: protocol::DocumentURI, modules: [string]) -> ({string: string}, Error) {
    let args = ([string]) { "-mod=readonly", "-m", "-u", "-json", "--" }.extend(modules)
    let (inv, cleanup, mutable err) = snapshot.go_command_invocation(cache::NETWORK_OK, uri.dir_path(), "list", args)
    if err != nil {
        return (nil, err)
    }
    defer cleanup()
    let (stdout, _tmp) = snapshot.view().go_command_runner().run(ctx, *inv)
    err = _tmp
    if err != nil {
        return (nil, err)
    }
    let mutable upgrades = ({string: string})::new()
    {
        let dec = json::new_decoder(stdout)
        while dec.more() {
            let mod = &gocommand::ModuleJSON {}
            {
                let mutable err_1 = dec.decode(mod)
                if err_1 != nil {
                    return (nil, err_1)
                }
            }
            if mod.update == nil {
                continue
            }
            upgrades[mod.path] = mod.update.version
        }
    }
    return (upgrades, nil)
}

export function (c: &CommandHandler).gc_details(ctx: context::Context, uri: protocol::DocumentURI) -> Error {
    return c.run(ctx, CommandConfig { for_uri: uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        return c.modify_state(ctx_1, FROM_TOGGLE_COMPILER_OPT_DETAILS, function() -> (&cache::Snapshot, () -> unit, Error) {
            let (meta, err) = deps.snapshot.narrowest_metadata_for_file(ctx_1, deps.fh.uri())
            if err != nil {
                return (nil, nil, err)
            }
            if meta.compiled_go_files.length() == 0 {
                return (nil, nil, fmt::errorf("package %q does not compile file %q", meta.id, deps.fh.uri()))
            }
            let dir = meta.compiled_go_files[0].dir()
            let want = not deps.snapshot.want_compiler_opt_details(dir)
            return c.s.session.invalidate_view(ctx_1, deps.snapshot.view(), cache::StateChange { compiler_opt_details: ({protocol::DocumentURI: boolean}) { dir: want } })
        })
    })
}

export function (c: &CommandHandler).list_known_packages(ctx: context::Context, args: command::URIArg) -> (command::ListKnownPackagesResult, Error) {
    let mutable result: command::ListKnownPackagesResult = command::ListKnownPackagesResult {}
    let err_1 = c.run(ctx, CommandConfig { progress: "Listing packages", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (pkgs, err) = golang::known_package_paths(ctx_1, deps.snapshot, deps.fh)
        for pkg in pkgs {
            result.packages = result.packages.appending((pkg as string))
        }
        return err
    })
    return (result, err_1)
}

export function (c: &CommandHandler).list_imports(ctx: context::Context, args: command::URIArg) -> (command::ListImportsResult, Error) {
    let mutable result: command::ListImportsResult = command::ListImportsResult {}
    let mutable err_1 = c.run(ctx, CommandConfig { for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (fh, mutable err) = deps.snapshot.read_file(ctx_1, args.uri)
        if err != nil {
            return err
        }
        let (pgf, _tmp) = deps.snapshot.parse_go(ctx_1, fh, parsego::HEADER)
        err = _tmp
        if err != nil {
            return err
        }
        let fset = tokeninternal::file_set_for(pgf.tok)
        for group in astutil::imports(fset, pgf.file) {
            for imp in group {
                if imp.path == nil {
                    continue
                }
                let mutable name: string = ""
                if imp.name != nil {
                    name = imp.name.name
                }
                result.imports = result.imports.appending(command::FileImport { path: (metadata::unquote_import_path(imp) as string), name: name })
            }
        }
        let (meta, _tmp_1) = deps.snapshot.narrowest_metadata_for_file(ctx_1, args.uri)
        err = _tmp_1
        if err != nil {
            return err
        }
        for (pkg_path, _) in meta.deps_by_pkg_path {
            result.package_imports = result.package_imports.appending(command::PackageImport { path: (pkg_path as string) })
        }
        sort::slice(result.package_imports, function(i: integer, j: integer) -> boolean {
            return result.package_imports[i].path < result.package_imports[j].path
        })
        return nil
    })
    return (result, err_1)
}

export function (c: &CommandHandler).add_import(ctx: context::Context, args: command::AddImportArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Adding import", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (edits, err) = golang::add_import(ctx_1, deps.snapshot, deps.fh, args.import_path)
        if err != nil {
            return fmt::errorf("could not add import: %v", err)
        }
        return apply_changes(ctx_1, c.s.client, ([protocol::DocumentChange]) { protocol::document_change_edit(deps.fh, edits) })
    })
}

export function (c: &CommandHandler).extract_to_new_file(ctx: context::Context, args: protocol::Location) -> Error {
    return c.run(ctx, CommandConfig { progress: "Extract to a new file", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (changes, err) = golang::extract_to_new_file(ctx_1, deps.snapshot, deps.fh, args.range)
        if err != nil {
            return err
        }
        return apply_changes(ctx_1, c.s.client, changes)
    })
}

export function (c: &CommandHandler).start_debugging(ctx: context::Context, args: command::DebuggingArgs) -> (command::DebuggingResult, Error) {
    let mutable result: command::DebuggingResult = command::DebuggingResult {}
    _ = result
    let mutable addr = args.addr
    if addr == "" {
        addr = "localhost:0"
    }
    let di = debug::get_instance(ctx)
    if di == nil {
        return (result, errors::new("internal error: server has no debugging instance"))
    }
    let (listened_addr, err) = di.serve(ctx, addr)
    if err != nil {
        return (result, fmt::errorf("starting debug server: %w", err))
    }
    result.ur_ls = ([string]) { "http://" + listened_addr }
    open_client_browser(ctx, c.s.client, "Debug", result.ur_ls[0], c.s.options())
    return (result, nil)
}

export function (mutable c: &CommandHandler).start_profile(ctx: context::Context, args: command::StartProfileArgs) -> (command::StartProfileResult, Error) {
    let mutable result: command::StartProfileResult = command::StartProfileResult {}
    let mutable result_1: Error = nil
    function() {
        let (file_1, err) = os::create_temp("", "gopls-profile-*")
        if err != nil {
            (result, result_1) = (result, fmt::errorf("creating temp profile file: %v", err))
            return
        }
        c.s.ongoing_profile_mu.lock()
        defer c.s.ongoing_profile_mu.unlock()
        if c.s.ongoing_profile != nil {
            file_1.close()
            (result, result_1) = (result, fmt::errorf("profile already started (for %q)", c.s.ongoing_profile.name()))
            return
        }
        {
            let err_1 = pprof::start_cpu_profile(file_1)
            if err_1 != nil {
                file_1.close()
                (result, result_1) = (result, fmt::errorf("starting profile: %v", err_1))
                return
            }
        }
        c.s.ongoing_profile = file_1
        (result, result_1) = (result, nil)
        return
    }()
    return (result, result_1)
}

export function (mutable c: &CommandHandler).stop_profile(ctx: context::Context, args: command::StopProfileArgs) -> (command::StopProfileResult, Error) {
    let mutable result: command::StopProfileResult = command::StopProfileResult {}
    let mutable result_1: Error = nil
    function() {
        c.s.ongoing_profile_mu.lock()
        defer c.s.ongoing_profile_mu.unlock()
        let prof = c.s.ongoing_profile
        c.s.ongoing_profile = nil
        if prof == nil {
            (result, result_1) = (result, fmt::errorf("no ongoing profile"))
            return
        }
        pprof::stop_cpu_profile()
        {
            let err = prof.close()
            if err != nil {
                (result, result_1) = (result, fmt::errorf("closing profile file: %v", err))
                return
            }
        }
        result.file = prof.name()
        (result, result_1) = (result, nil)
        return
    }()
    return (result, result_1)
}

export function (c: &CommandHandler).fetch_vulncheck_result(ctx: context::Context, arg: command::URIArg) -> ({protocol::DocumentURI: &vulncheck::Result}, Error) {
    let mutable ret = ({protocol::DocumentURI: &vulncheck::Result})::new()
    let err_1 = c.run(ctx, CommandConfig { for_uri: arg.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        if deps.snapshot.options().vulncheck == settings::MODE_VULNCHECK_IMPORTS {
            for modfile_1 in deps.snapshot.view().mod_files() {
                let (res, err) = deps.snapshot.mod_vuln(ctx_1, modfile_1)
                if err != nil {
                    return err
                }
                ret[modfile_1] = res
            }
        }
        maps::copy(ret, deps.snapshot.vulnerabilities())
        return nil
    })
    return (ret, err_1)
}

export const GO_VULNCHECK_COMMAND_TITLE = "govulncheck"

export function (c: &CommandHandler).vulncheck(ctx: context::Context, args: command::VulncheckArgs) -> (command::VulncheckResult, Error) {
    if args.uri == "" {
        return (command::VulncheckResult {}, errors::new("VulncheckArgs is missing URI field"))
    }
    let mutable command_result: command::VulncheckResult = command::VulncheckResult {}
    let err_1 = c.run(ctx, CommandConfig { progress: GO_VULNCHECK_COMMAND_TITLE, progress_style: settings::WORK_DONE_PROGRESS_STYLE_LOG, require_save: true, for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        jsonrpc2::async(ctx_1)
        let work_done_writer = progress::new_work_done_writer(ctx_1, deps.work)
        let (result, err) = c.s.run_vulncheck(ctx_1, deps.snapshot, args.uri, args.pattern, work_done_writer)
        if err != nil {
            return err
        }
        command_result.result = result
        command_result.token = deps.work.token()
        let affecting = make(set::Set<string>, result.entries.length())
        for finding in result.findings {
            if finding.trace.length() > 1 {
                affecting.insert(finding.osv)
            }
        }
        if affecting.length() == 0 {
            show_message(ctx_1, c.s.client, protocol::INFO, "No vulnerabilities found")
            return nil
        }
        let mutable affecting_os_vs = ([string])::with_capacity(affecting.length())
        for (id, _) in affecting {
            affecting_os_vs = affecting_os_vs.appending(id)
        }
        sort::strings(affecting_os_vs)
        show_message(ctx_1, c.s.client, protocol::WARNING, fmt::sprintf("Found %v", strings::join(affecting_os_vs, ", ")))
        return nil
    })
    if err_1 != nil {
        return (command::VulncheckResult {}, err_1)
    }
    return (command_result, nil)
}

// RunGovulncheck is like Vulncheck (in fact, a copy), but is tweaked slightly
// to run asynchronously rather than return a result.
//
// This logic was copied, rather than factored out, as this implementation is
// slated for deletion.
//
// TODO(golang/vscode-go#3572)
// TODO(hxjiang): deprecate gopls.run_govulncheck.
export function (c: &CommandHandler).run_govulncheck(ctx: context::Context, args: command::VulncheckArgs) -> (command::RunVulncheckResult, Error) {
    if args.uri == "" {
        return (command::RunVulncheckResult {}, errors::new("VulncheckArgs is missing URI field"))
    }
    if not c.s.run_govulncheck_in_progress.compare_and_swap(false, true) {
        c.s.client.show_message(ctx, &protocol::ShowMessageParams { type: protocol::INFO, message: "A govulncheck scan is already in progress." })
        return (command::RunVulncheckResult {}, nil)
    }
    let mutable token_chan = Channel<protocol::ProgressToken>::new(1)
    let err_1 = c.run(ctx, CommandConfig { progress: GO_VULNCHECK_COMMAND_TITLE, require_save: true, for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        defer c.s.run_govulncheck_in_progress.store(false)
        token_chan.send(deps.work.token())
        let work_done_writer = progress::new_work_done_writer(ctx_1, deps.work)
        let (result, err) = c.s.run_vulncheck(ctx_1, deps.snapshot, args.uri, args.pattern, work_done_writer)
        if err != nil {
            return err
        }
        let affecting = make(set::Set<string>, result.entries.length())
        for finding in result.findings {
            if finding.trace.length() > 1 {
                affecting.insert(finding.osv)
            }
        }
        if affecting.length() == 0 {
            show_message(ctx_1, c.s.client, protocol::INFO, "No vulnerabilities found")
            return nil
        }
        let mutable affecting_os_vs = ([string])::with_capacity(affecting.length())
        for (id, _) in affecting {
            affecting_os_vs = affecting_os_vs.appending(id)
        }
        sort::strings(affecting_os_vs)
        show_message(ctx_1, c.s.client, protocol::WARNING, fmt::sprintf("Found %v", strings::join(affecting_os_vs, ", ")))
        return nil
    })
    if err_1 != nil {
        c.s.run_govulncheck_in_progress.store(false)
        return (command::RunVulncheckResult {}, err_1)
    }
    wait race {
        ctx.done().receive() => {
            return (command::RunVulncheckResult {}, ctx.err())
        }
        let token = token_chan.receive() => {
            return (command::RunVulncheckResult { token: token }, nil)
        }
    }
}

// runVulncheck executes a vulnerability scan and updates the server's state.
function (s: &Server).run_vulncheck(ctx: context::Context, snapshot: &cache::Snapshot, uri: protocol::DocumentURI, pattern: string, out: io::Writer) -> (&vulncheck::Result, Error) {
    let dir = uri.dir_path()
    let (result, mutable err) = scan::run_govulncheck(ctx, pattern, snapshot, dir, out)
    if err != nil {
        return (nil, err)
    }
    let (new_snapshot, release, _tmp) = s.session.invalidate_view(ctx, snapshot.view(), cache::StateChange { vulns: ({protocol::DocumentURI: &vulncheck::Result}) { uri: result } })
    err = _tmp
    if err != nil {
        return (nil, err)
    }
    defer release()
    s.diagnose_snapshot(new_snapshot.background_context(), new_snapshot, nil, 0)
    return (result, nil)
}

// MemStats implements the MemStats command. It returns an error as a
// future-proof API, but the resulting error is currently always nil.
export function (c: &CommandHandler).mem_stats(ctx: context::Context) -> (command::MemStatsResult, Error) {
    runtime::gc()
    runtime::gc()
    runtime::gc()
    let m: runtime::MemStats = runtime::MemStats {}
    runtime::read_mem_stats(&m)
    return (command::MemStatsResult { heap_alloc: m.heap_alloc, heap_in_use: m.heap_inuse, total_alloc: m.total_alloc }, nil)
}

// WorkspaceStats implements the WorkspaceStats command, reporting information
// about the current state of the loaded workspace for the current session.
export function (c: &CommandHandler).workspace_stats(ctx: context::Context) -> (command::WorkspaceStatsResult, Error) {
    let mutable res: command::WorkspaceStatsResult = command::WorkspaceStatsResult {}
    res.files = c.s.session.cache().file_stats()
    for view in c.s.session.views() {
        let (vs, err) = collect_view_stats(ctx, view)
        if err != nil {
            return (res, err)
        }
        res.views = res.views.appending(vs)
    }
    return (res, nil)
}

function collect_view_stats(ctx: context::Context, view: &cache::View) -> (command::ViewStats, Error) {
    let (s, release, mutable err) = view.snapshot()
    if err != nil {
        return (command::ViewStats {}, err)
    }
    defer release()
    let (all_md, _tmp) = s.all_metadata(ctx)
    err = _tmp
    if err != nil {
        return (command::ViewStats {}, err)
    }
    let all_packages = collect_package_stats(all_md)
    let (ws_md, _tmp_1) = s.workspace_metadata(ctx)
    err = _tmp_1
    if err != nil {
        return (command::ViewStats {}, err)
    }
    let workspace_packages = collect_package_stats(ws_md)
    let mutable ids: [golang::PackageID] = nil
    for mp in ws_md {
        ids = ids.appending(mp.id)
    }
    let (diags, _tmp_2) = s.package_diagnostics(ctx, ids...)
    err = _tmp_2
    if err != nil {
        return (command::ViewStats {}, err)
    }
    let mutable ndiags = 0
    for (_, d) in diags {
        ndiags += d.length()
    }
    return (command::ViewStats { go_command_version: view.go_version_string(), all_packages: all_packages, workspace_packages: workspace_packages, diagnostics: ndiags }, nil)
}

function collect_package_stats(mps: [&metadata::Package]) -> command::PackageStats {
    let mutable stats: command::PackageStats = command::PackageStats {}
    stats.packages = mps.length()
    let modules = make(set::Set<string>)
    for mp in mps {
        let n = mp.compiled_go_files.length()
        stats.compiled_go_files += n
        if n > stats.largest_package {
            stats.largest_package = n
        }
        if mp.module != nil {
            modules.insert(mp.module.path)
        }
    }
    stats.modules = modules.length()
    return stats
}

// RunGoWorkCommand invokes `go work <args>` with the provided arguments.
//
// args.InitFirst controls whether to first run `go work init`. This allows a
// single command to both create and recursively populate a go.work file -- as
// of writing there is no `go work init -r`.
//
// Some thought went into implementing this command. Unlike the go.mod commands
// above, this command simply invokes the go command and relies on the client
// to notify gopls of file changes via didChangeWatchedFile notifications.
// We could instead run these commands with GOWORK set to a temp file, but that
// poses the following problems:
//   - directory locations in the resulting temp go.work file will be computed
//     relative to the directory containing that go.work. If the go.work is in a
//     tempdir, the directories will need to be translated to/from that dir.
//   - it would be simpler to use a temp go.work file in the workspace
//     directory, or whichever directory contains the real go.work file, but
//     that sets a bad precedent of writing to a user-owned directory. We
//     shouldn't start doing that.
//   - Sending workspace edits to create a go.work file would require using
//     the CreateFile resource operation, which would need to be tested in every
//     client as we haven't used it before. We don't have time for that right
//     now.
//
// Therefore, we simply require that the current go.work file is saved (if it
// exists), and delegate to the go command.
export function (c: &CommandHandler).run_go_work_command(ctx: context::Context, args: command::RunGoWorkArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Running go work command", for_view: args.view_id }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let snapshot = deps.snapshot
        let view = snapshot.view()
        let view_dir = snapshot.folder().path()
        if (view.type() != cache::GO_WORK_VIEW) and (view.go_work() != "") {
            return fmt::errorf("cannot modify go.work files when GOWORK=off")
        }
        let mutable gowork: string = ""
        if view.go_work() != "" {
            gowork = view.go_work().path()
            let (fh, err) = snapshot.read_file(ctx_1, view.go_work())
            if err != nil {
                return err
            }
            if not fh.same_contents_on_disk() {
                return fmt::errorf("must save workspace file %s before running go work commands", view.go_work())
            }
        } else {
            if not args.init_first {
                return bug::errorf("internal error: cannot run go work command: required go.work file not found")
            }
            gowork = filepath::join(view_dir, "go.work")
            {
                let err_1 = c.invoke_go_work(ctx_1, view_dir, gowork, ([string]) { "init" })
                if err_1 != nil {
                    return fmt::errorf("running `go work init`: %v", err_1)
                }
            }
        }
        return c.invoke_go_work(ctx_1, view_dir, gowork, args.args)
    })
}

function (c: &CommandHandler).invoke_go_work(ctx: context::Context, view_dir: string, gowork: string, args: [string]) -> Error {
    let inv = gocommand::Invocation { verb: "work", args: args, working_dir: view_dir, env: os::environ().appending(fmt::sprintf("GOWORK=%s", gowork)) }
    {
        let (_, err) = c.s.session.go_command_runner().run(ctx, inv)
        if err != nil {
            return fmt::errorf("running go work command: %v", err)
        }
    }
    return nil
}

// showMessage causes the client to show a progress or error message.
//
// It reports whether it succeeded. If it fails, it writes an error to
// the server log, so most callers can safely ignore the result.
//
// TODO(hxjiang): hide from command bodies; effects belong in an Action.
function show_message(ctx: context::Context, cli: protocol::Client, typ: protocol::MessageType, message: string) -> boolean {
    let err = cli.show_message(ctx, &protocol::ShowMessageParams { type: typ, message: message })
    if err != nil {
        event::error_val(ctx, "client.showMessage: %v", err)
        return false
    }
    return true
}

// openClientBrowser causes the LSP client to open the specified URL
// in an external browser.
//
// If the client does not support window/showDocument, a window/showMessage
// request is instead used, with the format "$title: open your browser to $url".
//
// TODO(hxjiang): hide from command bodies; effects belong in an Action.
function open_client_browser(ctx: context::Context, cli: protocol::Client, title: string, url: protocol::URI, opts: &settings::Options) {
    if opts.show_document_supported {
        show_document_impl(ctx, cli, url, nil, opts)
    } else {
        let params = &protocol::ShowMessageParams { type: protocol::INFO, message: fmt::sprintf("%s: open your browser to %s", title, url) }
        {
            let err = cli.show_message(ctx, params)
            if err != nil {
                event::error_val(ctx, "failed to show browser url", err)
            }
        }
    }
}

// openClientEditor causes the LSP client to open the specified document
// and select the indicated range.
//
// Note that VS Code 1.87.2 doesn't currently raise the window; this is
// https://github.com/microsoft/vscode/issues/207634
//
// TODO(hxjiang): hide from command bodies; effects belong in an Action.
function open_client_editor(ctx: context::Context, cli: protocol::Client, loc: protocol::Location, opts: &settings::Options) {
    if not opts.show_document_supported {
        return
    }
    show_document_impl(ctx, cli, (loc.uri as protocol::URI), &loc.range, opts)
}

// TODO(hxjiang): hide from command bodies; effects belong in an Action.
function show_document_impl(ctx: context::Context, cli: protocol::Client, url: protocol::URI, range_opt: &protocol::Range, opts: &settings::Options) {
    if not opts.show_document_supported {
        return
    }
    let (res, err) = cli.show_document(ctx, &protocol::ShowDocumentParams { uri: url, external: range_opt == nil, take_focus: true, selection: range_opt })
    if err != nil {
        event::error_val(ctx, "client.showDocument: %v", err)
    } else if (res != nil) and not res.success {
        event::log(ctx, fmt::sprintf("client declined to open document %v", url))
    }
}

export function (c: &CommandHandler).change_signature(ctx: context::Context, args: command::ChangeSignatureArgs) -> (&protocol::WorkspaceEdit, Error) {
    count_change_signature.inc()
    let mutable result: &protocol::WorkspaceEdit = nil
    let mutable err_1 = c.run(ctx, CommandConfig { for_uri: args.location.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (pkg, pgf, mutable err) = golang::narrowest_package_for_file(ctx_1, deps.snapshot, args.location.uri)
        if err != nil {
            return err
        }
        let mutable perm: [integer] = nil
        for new_param in args.new_params {
            if new_param.new_field != "" {
                return fmt::errorf("adding new parameters is currently unsupported")
            }
            perm = perm.appending(new_param.old_index)
        }
        let (docedits, _tmp) = golang::change_signature(ctx_1, deps.snapshot, pkg, pgf, args.location.range, perm)
        err = _tmp
        if err != nil {
            return err
        }
        let wsedit = protocol::new_workspace_edit(docedits...)
        if args.resolve_edits {
            result = wsedit
            return nil
        }
        return apply_changes(ctx_1, c.s.client, docedits)
    })
    return (result, err_1)
}

export function (c: &CommandHandler).diagnose_files(mutable ctx: context::Context, args: command::DiagnoseFilesArgs) -> Error {
    return c.run(ctx, CommandConfig { progress: "Diagnose files" }, function(mutable ctx_1: context::Context, _: CommandDeps) -> Error {
        let (_tmp, done) = event::start(ctx_1, "commandHandler.DiagnoseFiles")
        ctx_1 = _tmp
        defer done()
        let snapshots = make(set::Set<&cache::Snapshot>)
        for uri in args.files {
            let (fh, snapshot, release, err) = c.s.session.file_of(ctx_1, uri)
            if err != nil {
                return err
            }
            if (snapshot.file_kind(fh) != file::GO) or not snapshots.insert(snapshot) {
                release()
                continue
            }
            defer release()
        }
        let wg: sync::WaitGroup = sync::WaitGroup {}
        for (snapshot_1, _) in snapshots {
            wg.go(function() {
                c.s.diagnose_snapshot(ctx_1, snapshot_1, nil, 0)
            })
        }
        wg.wait()
        return nil
    })
}

export function (c: &CommandHandler).views(ctx: context::Context) -> ([command::View], Error) {
    let mutable summaries: [command::View] = nil
    for view in c.s.session.views() {
        summaries = summaries.appending(command::View { id: view.id(), type: view.type().string(), root: view.root(), folder: view.folder().dir, env_overlay: view.env_overlay() })
    }
    return (summaries, nil)
}

export function (c: &CommandHandler).free_symbols(ctx: context::Context, view_id: string, loc: protocol::Location) -> Error {
    let (web, err) = c.s.get_web()
    if err != nil {
        return err
    }
    let url = web.freesymbols_url(view_id, loc)
    open_client_browser(ctx, c.s.client, "Free symbols", url, c.s.options())
    return nil
}

export function (c: &CommandHandler).split_package(ctx: context::Context, view_id: string, package_id: string) -> Error {
    let (web, err) = c.s.get_web()
    if err != nil {
        return err
    }
    let url = web.splitpkg_url(view_id, package_id)
    open_client_browser(ctx, c.s.client, "SplitPackage", url, c.s.options())
    return nil
}

export function (c: &CommandHandler).assembly(ctx: context::Context, view_id: string, package_id: string, symbol: string) -> Error {
    let (web, err) = c.s.get_web()
    if err != nil {
        return err
    }
    let url = web.assembly_url(view_id, package_id, symbol)
    open_client_browser(ctx, c.s.client, "Assembly", url, c.s.options())
    return nil
}

export function (c: &CommandHandler).client_open_url(ctx: context::Context, url: string) -> Error {
    open_client_browser(ctx, c.s.client, "Gopls", url, c.s.options())
    return nil
}

export function (c: &CommandHandler).scan_imports(ctx: context::Context) -> Error {
    for v in c.s.session.views() {
        v.scan_imports()
    }
    return nil
}

export function (c: &CommandHandler).package_symbols(ctx: context::Context, args: command::PackageSymbolsArgs) -> (command::PackageSymbolsResult, Error) {
    let mutable result: command::PackageSymbolsResult = command::PackageSymbolsResult {}
    let err_1 = c.run(ctx, CommandConfig { for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        if deps.snapshot.file_kind(deps.fh) != file::GO {
            return nil
        }
        let (res, err) = golang::package_symbols(ctx_1, deps.snapshot, args.uri)
        if err != nil {
            return err
        }
        result = res
        return nil
    })
    sort::slice_stable(result.symbols, function(i: integer, j: integer) -> boolean {
        let (iv, jv) = (result.symbols[i], result.symbols[j])
        if iv.name == jv.name {
            return iv.range.start.line < jv.range.start.line
        }
        return iv.name < jv.name
    })
    return (result, err_1)
}

// optionsStringToMap transforms comma-separated options of the form
// "foo=bar,baz=quux" to a go map. Returns nil if any options are malformed.
function options_string_to_map(options: string) -> ({string: [string]}, Error) {
    let mutable options_map = ({string: [string]})::new()
    for item in strings::split_seq(options, ",") {
        let (key, option, found) = strings::cut(item, "=")
        if not found {
            return (nil, fmt::errorf("invalid option %q", item))
        }
        options_map[key] = options_map[key].appending(option)
    }
    return (options_map, nil)
}

export function (c: &CommandHandler).implement_interface(ctx: context::Context, args: command::ImplementInterfaceArgs, params: &protocol::InteractiveParams) -> (command::Action, Error) {
    let mutable action: command::Action = nil
    _ = action
    let mutable err: Error = nil
    _ = err
    err = c.run(ctx, CommandConfig { progress: "Implement interface X", for_uri: args.location.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let d = golang::new_dialog(c.s.options().ClientOptions, params)
        let mutable iface = golang::dialog_ask(d, golang::interface_question.with_convert(golang::convert_interface(ctx_1, deps.snapshot)))
        {
            let err_1 = d.check()
            if err_1 != nil {
                return err_1
            }
        }
        let mutable type_args: [types::Type] = nil
        for _ in 0..<iface.type_params().len() {
            let typ = golang::dialog_ask(d, golang::type_param_question.with_convert(golang::convert_type_param(ctx_1, deps.snapshot)))
            type_args = type_args.appending(typ)
        }
        {
            let err_2 = d.check()
            if err_2 != nil {
                return err_2
            }
        }
        if type_args.length() > 0 {
            let (inst, err_3) = types::instantiate(nil, iface, type_args, true)
            if err_3 != nil {
                return err_3
            }
            iface = assert_as<typesinternal::NamedOrAlias>(inst)
        }
        let (edits, err_4) = golang::implement_interface(ctx_1, deps.snapshot, args.location, iface)
        if err_4 != nil {
            return err_4
        }
        action = ApplyEdits { cli: c.s.client, changes: edits }
        return nil
    })
    return (action, err)
}

export function (c: &CommandHandler).modify_tags(ctx: context::Context, mutable args: command::ModifyTagsArgs, params: &protocol::InteractiveParams) -> (command::Action, Error) {
    let mutable action: command::Action = nil
    _ = action
    let mutable err: Error = nil
    _ = err
    err = c.run(ctx, CommandConfig { progress: "Modifying tags", for_uri: args.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        when args.modification is {
            "add" => {
                if (args.add == "") and (args.add_options == "") {
                    let d = golang::new_dialog(c.s.options().ClientOptions, params)
                    let tags = golang::dialog_ask(d, golang::add_tags_question)
                    let transform = golang::dialog_ask(d, golang::transform_question)
                    {
                        let mutable err_1 = d.check()
                        if err_1 != nil {
                            return err_1
                        }
                    }
                    (args.add, args.transform) = (tags, transform)
                }
            }
            "remove" => {
                if (args.remove == "") and (args.remove_options == "") and not args.clear {
                    let d_1 = golang::new_dialog(c.s.options().ClientOptions, params)
                    let tags_1 = golang::dialog_ask(d_1, golang::remove_tags_question)
                    {
                        let mutable err_2 = d_1.check()
                        if err_2 != nil {
                            return err_2
                        }
                    }
                    args.remove = tags_1
                }
            }
            _ => {
                return fmt::errorf("unsupported modify tags operation: %s", args.modification)
            }
        }
        let mutable m = &modifytags::Modification { clear: args.clear, clear_options_field: args.clear_options, value_format: args.value_format, overwrite: args.overwrite }
        let (transform_1, mutable err_3) = parse_transform(args.transform)
        if err_3 != nil {
            return err_3
        }
        m.transform = transform_1
        if args.add != "" {
            count_add_struct_tags.inc()
            m.add = strings::split(args.add, ",")
        } else if args.clear {
            count_remove_struct_tags.inc()
        }
        if args.add_options != "" {
            {
                let (options, mutable err_4) = options_string_to_map(args.add_options)
                if err_4 != nil {
                    return err_4
                } else {
                    m.add_options = options
                }
            }
        }
        if args.remove != "" {
            m.remove = strings::split(args.remove, ",")
        }
        if args.remove_options != "" {
            {
                let (options_1, mutable err_5) = options_string_to_map(args.remove_options)
                if err_5 != nil {
                    return err_5
                } else {
                    m.remove_options = options_1
                }
            }
        }
        let (fh, _tmp) = deps.snapshot.read_file(ctx_1, args.uri)
        err_3 = _tmp
        if err_3 != nil {
            return err_3
        }
        let (changes, _tmp_1) = golang::modify_tags(ctx_1, deps.snapshot, fh, args, m)
        err_3 = _tmp_1
        if err_3 != nil {
            return err_3
        }
        action = ApplyEdits { cli: c.s.client, changes: changes }
        return nil
    })
    return (action, err)
}

export function (c: &CommandHandler).dragon_slayer(ctx: context::Context, args: command::DragonSlayerArgs, params: &protocol::InteractiveParams) -> (command::Action, Error) {
    let d = golang::new_dialog(c.s.options().ClientOptions, params)
    let (won, msg, err) = golang::dragon_slayer(d)
    if err != nil {
        return (nil, err)
    }
    if won {
        return (OpenURIAction { cli: c.s.client, title: msg, url: "https://www.google.com/search?udm=2&q=slain+dragon", opts: c.s.options() }, nil)
    }
    return (ShowMessageAction { cli: c.s.client, typ: protocol::INFO, msg: msg }, nil)
}

let _: command::Action = OpenURIAction {}

// openURIAction is the deferred form of [openClientBrowser].
struct OpenURIAction {
    cli: protocol::Client,
    title: string,
    url: protocol::URI,
    opts: &settings::Options,
}

export function (a: OpenURIAction).perform(ctx: context::Context) -> Error {
    open_client_browser(ctx, a.cli, a.title, a.url, a.opts)
    return nil
}

let _: command::Action = ShowMessageAction {}

// showMessageAction is the deferred form of [showMessage].
struct ShowMessageAction {
    cli: protocol::Client,
    typ: protocol::MessageType,
    msg: string,
}

export function (a: ShowMessageAction).perform(ctx: context::Context) -> Error {
    show_message(ctx, a.cli, a.typ, a.msg)
    return nil
}

function parse_transform(input: string) -> (modifytags::Transform, Error) {
    when input is {
        "camelcase" => {
            return (modifytags::CAMEL_CASE, nil)
        }
        "lispcase" => {
            return (modifytags::LISP_CASE, nil)
        }
        "pascalcase" => {
            return (modifytags::PASCAL_CASE, nil)
        }
        "titlecase" => {
            return (modifytags::TITLE_CASE, nil)
        }
        "keep" => {
            return (modifytags::KEEP, nil)
        }
        "" => {
            {
                return (modifytags::SNAKE_CASE, nil)
            }
        }
        "snakecase" => {
            return (modifytags::SNAKE_CASE, nil)
        }
        _ => {
            return (modifytags::SNAKE_CASE, fmt::errorf("invalid Transform value"))
        }
    }
}

export function (c: &CommandHandler).move_declaration(ctx: context::Context, args: command::MoveDeclarationArgs, params: &protocol::InteractiveParams) -> (command::Action, Error) {
    let mutable action: command::Action = nil
    _ = action
    let mutable err: Error = nil
    _ = err
    if args.locations.length() == 0 {
        return (nil, fmt::errorf("no declarations to move"))
    }
    let mutable moving_loc: protocol::Location = protocol::Location {}
    err = c.run(ctx, CommandConfig { for_uri: args.locations[0].uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let mutable dest_uri: protocol::DocumentURI = ""
        if args.destination != "" {
            let mutable err_1: Error = nil
            (dest_uri, err_1) = golang::move_declaration_dest((args.destination as string))
            if err_1 != nil {
                return err_1
            }
        } else {
            let d = golang::new_dialog(c.s.options().ClientOptions, params)
            dest_uri = golang::dialog_ask(d, golang::move_declaration_file_question)
            {
                let mutable err_2 = d.check()
                if err_2 != nil {
                    return err_2
                }
            }
        }
        let (changes, loc, mutable err_3) = golang::move_declaration(ctx_1, deps.snapshot, deps.fh, dest_uri, args.locations)
        if err_3 != nil {
            return err_3
        }
        moving_loc = loc
        action = ApplyEdits { cli: c.s.client, changes: changes }
        show_document_impl(ctx_1, c.s.client, (moving_loc.uri as protocol::URI), &moving_loc.range, c.s.options())
        return nil
    })
    return (action, err)
}

export function (c: &CommandHandler).resolve_target(ctx: context::Context, args: command::ResolveTargetParams) -> (command::ResolveTargetResult, Error) {
    let mutable result: command::ResolveTargetResult = command::ResolveTargetResult {}
    let err_1 = c.run(ctx, CommandConfig { for_uri: args.text_document.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (res, err) = golang::resolve_target(ctx_1, deps.snapshot, args)
        if err != nil {
            return err
        }
        result = res
        return nil
    })
    sort::slice_stable(result.matches, function(i: integer, j: integer) -> boolean {
        let (iv, jv) = (result.matches[i], result.matches[j])
        if iv.name != jv.name {
            return iv.name < jv.name
        } else if iv.location.uri != jv.location.uri {
            return iv.location.uri < jv.location.uri
        }
        return iv.location.range.start.line < jv.location.range.start.line
    })
    return (result, err_1)
}

export function (c: &CommandHandler).inspect(ctx: context::Context, args: command::InspectArgs) -> (command::InspectResult, Error) {
    let mutable result: command::InspectResult = command::InspectResult {}
    let err_1 = c.run(ctx, CommandConfig { for_uri: args.location.uri }, function(ctx_1: context::Context, deps: CommandDeps) -> Error {
        let (res, err) = golang::inspect(ctx_1, deps.snapshot, deps.fh, args)
        if err != nil {
            return err
        }
        result = res
        return nil
    })
    return (result, err_1)
}
