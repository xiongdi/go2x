// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module cache

import bytes
import context
import errors
import fmt
import maps
import os
import path.filepath
import slices
import strconv
import strings
import sync
import sync.atomic
import time
import "golang.org/x/tools/gopls/internal/cache/metadata"
import "golang.org/x/tools/gopls/internal/cache/typerefs"
import "golang.org/x/tools/gopls/internal/file"
import "golang.org/x/tools/gopls/internal/label" as label_val
import "golang.org/x/tools/gopls/internal/protocol"
import "golang.org/x/tools/gopls/internal/util/bug"
import "golang.org/x/tools/gopls/internal/util/memoize"
import "golang.org/x/tools/gopls/internal/util/persistent"
import "golang.org/x/tools/gopls/internal/vulncheck"
import "golang.org/x/tools/internal/collection/set"
import "golang.org/x/tools/internal/event"
import "golang.org/x/tools/internal/event/keys"
import "golang.org/x/tools/internal/gocommand"
import "golang.org/x/tools/internal/imports"

// NewSession creates a new gopls session with the given cache.
export function new_session(ctx: context::Context, c: &Cache) -> &Session {
    let index = atomic::add_int64(&session_index, 1)
    let s = &Session { id_field: strconv::format_int(index, 10), cache_field: c, gocmd_runner: &gocommand::Runner {}, OverlayFS: new_overlay_fs(c), parse_cache: new_parse_cache(1 * time::MINUTE), view_map: ({protocol::DocumentURI: &View})::new() }
    event::log(ctx, "New session", key_create_session.of(s))
    return s
}

// A Session holds the state (views, file contents, parse cache,
// memoized computations) of a gopls server process.
//
// It implements the file.Source interface.
export struct Session {
    id_field: string,
    cache_field: &Cache,
    gocmd_runner: &gocommand::Runner,
    view_mu: sync::Mutex,
    views_field: [&View],
    view_map: {protocol::DocumentURI: &View},
    snapshot_wg: sync::WaitGroup,
    parse_cache: &ParseCache,
    private &OverlayFS,
}

// ID returns the unique identifier for this session on this server.
export function (s: &Session).id() -> string {
    return s.id_field
}

export function (s: &Session).string() -> string {
    return s.id_field
}

// GoCommandRunner returns the gocommand Runner for this session.
export function (s: &Session).go_command_runner() -> &gocommand::Runner {
    return s.gocmd_runner
}

// Shutdown the session and all views it has created.
export function (mutable s: &Session).shutdown(ctx: context::Context) {
    let mutable views: [&View] = nil
    s.view_mu.lock()
    views = views.extend(s.views_field)
    s.views_field = nil
    s.view_map = nil
    s.view_mu.unlock()
    for view in views {
        view.shutdown_1()
    }
    s.parse_cache.stop()
    s.snapshot_wg.wait()
    event::log(ctx, "Shutdown session", key_shutdown_session.of(s))
}

// Cache returns the cache that created this session, for debugging only.
export function (s: &Session).cache() -> &Cache {
    return s.cache_field
}

// TODO(rfindley): is the logic surrounding this error actually necessary?
export let err_view_exists = errors::new("view already exists for session")

// ErrSessionShutdown is returned when an operation is attempted on a Session
// that has been shut down.
export let err_session_shutdown = errors::new("session is shut down")

// NewView creates a new View, returning it and its first snapshot. If a
// non-empty tempWorkspace directory is provided, the View will record a copy
// of its gopls workspace module in that directory, so that client tooling
// can execute in the same main module.  On success it also returns a release
// function that must be called when the Snapshot is no longer needed.
export function (mutable s: &Session).new_view(ctx: context::Context, folder: &Folder) -> (&View, &Snapshot, () -> unit, Error) {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    if s.view_map == nil {
        return (nil, nil, nil, err_session_shutdown)
    }
    {
        let (inode1, err) = os::stat(filepath::from_slash(folder.dir.path()))
        if err == nil {
            for view in s.views_field {
                let (inode2, err_1) = os::stat(filepath::from_slash(view.ViewDefinition.folder.dir.path()))
                if (err_1 == nil) and os::same_file(inode1, inode2) {
                    return (nil, nil, nil, err_view_exists)
                }
            }
        }
    }
    let (def, err_2) = define_view(ctx, s, folder, nil)
    if err_2 != nil {
        return (nil, nil, nil, err_2)
    }
    let (view_1, snapshot, release) = s.create_view(ctx, def)
    s.views_field = s.views_field.appending(view_1)
    s.view_map[folder.dir.clean()] = view_1
    return (view_1, snapshot, release, nil)
}

// HasView checks whether the uri's view exists.
export function (s: &Session).has_view(mutable uri: protocol::DocumentURI) -> boolean {
    uri = uri.clean()
    s.view_mu.lock()
    defer s.view_mu.unlock()
    let (_, ok) = s.view_map[uri]
    return ok
}

// createView creates a new view, with an initial snapshot that retains the
// supplied context, detached from events and cancellation.
//
// The caller is responsible for calling the release function once.
function (s: &Session).create_view(ctx: context::Context, def: &ViewDefinition) -> (&View, &Snapshot, () -> unit) {
    let index = atomic::add_int64(&view_index, 1)
    let base_ctx = event::detach(context::without_cancel(ctx))
    let (background_ctx, cancel) = context::with_cancel(base_ctx)
    let mutable skip_path: (string) -> boolean = nil
    {
        let dir_prefix = strings::trim_suffix((def.folder.dir as string), "/") + "/"
        let path_included = path_include_func(def.folder.options.directory_filters)
        skip_path = function(dir: string) -> boolean {
            let uri = strings::trim_suffix((protocol::uri_from_path(dir) as string), "/")
            {
                let (rel, ok) = strings::cut_prefix(uri, dir_prefix)
                if ok {
                    return not path_included(rel)
                }
            }
            return false
        }
    }
    let mutable ignore_filter: &IgnoreFilter = nil
    {
        let mutable dirs: [string] = nil
        if def.workspace_mod_files.length() == 0 {
            for entry in filepath::split_list(def.folder.env.gopath) {
                dirs = dirs.appending(filepath::join(entry, "src"))
            }
        } else {
            dirs = dirs.appending(def.folder.env.gomodcache)
            for (m, _) in def.workspace_mod_files {
                dirs = dirs.appending(m.dir_path())
            }
        }
        ignore_filter = new_ignore_filter(dirs)
    }
    let mutable pe: &imports::ProcessEnv = nil
    {
        let mutable env = ({string: string})::new()
        let env_slice = slices::concat(os::environ(), def.folder.options.env_slice(), ([string]) { "GO111MODULE=" + def.adjusted_go111_module() })
        for kv in env_slice {
            {
                let (k, mutable v, ok_1) = strings::cut(kv, "=")
                if ok_1 {
                    env[k] = v
                }
            }
        }
        pe = &imports::ProcessEnv { gocmd_runner: s.gocmd_runner, build_flags: slices::clone(def.folder.options.build_flags), mod_flag: "readonly", skip_path_in_scan: skip_path, env_field: env, working_dir: def.root_field.path(), mod_cache: s.cache_field.mod_cache.dir_cache(def.folder.env.gomodcache) }
        if def.folder.options.verbose_output {
            pe.logf_field = function(format: string, args: [any]...) {
                event::log(ctx, fmt::sprintf(format, args...))
            }
        }
    }
    let mutable v_1 = &View { id_field: strconv::format_int(index, 10), gocmd_runner: s.gocmd_runner, initial_workspace_load: Channel<struct {}>::new(), initialization_sema: Channel<struct {}>::new(1), reload_sema: Channel<struct {}>::new(1), base_ctx: base_ctx, pkg_index: typerefs::new_package_index(), parse_cache: s.parse_cache, ignore_filter: ignore_filter, fs: s.OverlayFS, ViewDefinition: def, imports_state: new_imports_state(background_ctx, s.cache_field.mod_cache, pe), modcache_state: new_modcache_state(def.folder.env.gomodcache) }
    s.snapshot_wg.add(1)
    v_1.snapshot_field = &Snapshot { view_field: v_1, background_ctx: background_ctx, cancel: cancel, store: s.cache_field.store, refcount: 1, done: s.snapshot_wg.done, packages: &persistent::Map<PackageID, &PackageHandle> {}, full_analysis_keys: &persistent::Map<PackageID, file::Hash> {}, facty_analysis_keys: &persistent::Map<PackageID, file::Hash> {}, meta: &metadata::Graph {}, files: new_file_map(), should_load: &persistent::Map<PackageID, [PackagePath]> {}, unloadable_files: &persistent::Set<protocol::DocumentURI> {}, parse_mod_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, parse_work_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, parse_vet_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, mod_tidy_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, mod_vuln_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, mod_why_promises: &persistent::Map<protocol::DocumentURI, &memoize::Promise> {}, module_upgrades_field: &persistent::Map<protocol::DocumentURI, {string: string}> {}, vulns: &persistent::Map<protocol::DocumentURI, &vulncheck::Result> {} }
    for o in s.OverlayFS.overlays() {
        (_, _) = v_1.snapshot_field.read_file(ctx, o.uri())
    }
    event::log(ctx, fmt::sprintf("Created View (#%s)", v_1.id_field), label_val::directory.of(v_1.ViewDefinition.folder.dir.path()), view_type_key.of(v_1.typ.string()), root_dir_key.of((v_1.root_field as string)), go_version_key.of(strings::trim_right(v_1.ViewDefinition.folder.env.go_version_output, "\n")), build_flags_key.of(fmt::sprint(v_1.ViewDefinition.folder.options.build_flags)), env_key.of(fmt::sprintf("%+v", v_1.ViewDefinition.folder.env)), env_overlay_key.of(v_1.env_overlay()))
    let (init_ctx, init_cancel) = context::with_cancel(context::without_cancel(ctx))
    v_1.cancel_initial_workspace_load = init_cancel
    let snapshot = v_1.snapshot_field
    let bg_release = snapshot.acquire()
    concurrently { function() {
        defer bg_release()
        snapshot.initialize(init_ctx, true)
    }() }
    return (v_1, snapshot, snapshot.acquire())
}

// These keys are used to log view metadata in createView.
let view_type_key = keys::new_string("view_type", "")
let root_dir_key = keys::new_string("root_dir", "")
let go_version_key = keys::new_string("go_version", "")
let build_flags_key = keys::new("build_flags", "")
let env_key = keys::new("env", "")
let env_overlay_key = keys::new("env_overlay", "")

// RemoveView removes from the session the view rooted at the specified directory.
// It reports whether a view of that directory was removed.
export function (mutable s: &Session).remove_view(ctx: context::Context, dir: protocol::DocumentURI) -> boolean {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    if s.view_map == nil {
        return false
    }
    s.view_map = ({protocol::DocumentURI: &View})::new()
    let mutable new_views: [&View] = nil
    for view in s.views_field {
        if view.ViewDefinition.folder.dir == dir {
            view.shutdown_1()
        } else {
            new_views = new_views.appending(view)
        }
    }
    let removed = s.views_field.length() - new_views.length()
    if removed != 1 {
        event::error_val(ctx, "removing view", fmt::errorf("removed %d views, want exactly 1", removed))
    }
    s.views_field = new_views
    return removed > 0
}

// View returns the view with a matching id, if present.
export function (s: &Session).view(id: string) -> (&View, Error) {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    for view in s.views_field {
        if view.id() == id {
            return (view, nil)
        }
    }
    return (nil, fmt::errorf("no view with ID %q", id))
}

// SnapshotOf returns a Snapshot corresponding to the given URI.
//
// In the case where the file can be  can be associated with a View by
// [RelevantViews] (based on directory information alone, without package
// metadata), SnapshotOf returns the current Snapshot for that View. Otherwise,
// it awaits loading package metadata and returns a Snapshot for the first View
// containing a real (=not command-line-arguments) package for the file.
//
// If that also fails to find a View, SnapshotOf returns a Snapshot for the
// first view in s.views that is not shut down (i.e. s.views[0] unless we lose
// a race), for determinism in tests and so that we tend to aggregate the
// resulting command-line-arguments packages into a single view.
//
// SnapshotOf returns an error if a failure occurs along the way (most likely due
// to context cancellation), or if there are no Views in the Session.
//
// On success, the caller must call the returned function to release the snapshot.
export function (s: &Session).snapshot_of(ctx: context::Context, mutable uri: protocol::DocumentURI) -> (&Snapshot, () -> unit, Error) {
    uri = uri.clean()
    s.view_mu.lock()
    let (v, err) = s.view_of_locked(ctx, uri)
    s.view_mu.unlock()
    if err != nil {
        return (nil, nil, err)
    }
    if v != nil {
        let (snapshot, release, err_1) = v.snapshot()
        if err_1 == nil {
            return (snapshot, release, nil)
        }
        s.view_mu.lock()
        if s.view_map[uri] == v {
            s.view_map.remove(uri)
        }
        s.view_mu.unlock()
    }
    let views = s.views()
    for v_1 in views {
        let (snapshot_1, release_1, err_2) = v_1.snapshot()
        if err_2 != nil {
            continue
        }
        _ = snapshot_1.await_loaded(ctx)
        let g = snapshot_1.metadata_graph()
        if ctx.err() != nil {
            release_1()
            return (nil, nil, ctx.err())
        }
        if snapshot_1.is_builtin(uri) {
            return (snapshot_1, release_1, nil)
        }
        for pkg in g.for_file[uri] {
            if not metadata::is_command_line_arguments(pkg.id) or pkg.standalone {
                return (snapshot_1, release_1, nil)
            }
        }
        release_1()
    }
    for v_2 in views {
        let (snapshot_2, release_2, err_3) = v_2.snapshot()
        if err_3 == nil {
            return (snapshot_2, release_2, nil)
        }
    }
    s.view_mu.lock()
    let shutdown = s.view_map == nil
    s.view_mu.unlock()
    if shutdown {
        return (nil, nil, err_session_shutdown)
    }
    return (nil, nil, err_no_views)
}

// FileOf returns the file for a given URI and its snapshot.
// On success, the returned function must be called to release the snapshot.
export function (s: &Session).file_of(ctx: context::Context, uri: protocol::DocumentURI) -> (file::Handle, &Snapshot, () -> unit, Error) {
    let (snapshot, release, mutable err) = s.snapshot_of(ctx, uri)
    if err != nil {
        return (nil, nil, nil, err)
    }
    let (fh, _tmp) = snapshot.read_file(ctx, uri)
    err = _tmp
    if err != nil {
        release()
        return (nil, nil, nil, err)
    }
    return (fh, snapshot, release, nil)
}

// errNoViews is sought by orphaned file diagnostics, to detect the case where
// we have no view containing a file.
let err_no_views = errors::new("no views")

// viewOfLocked evaluates the best view for uri, memoizing its result in
// s.viewMap.
//
// Precondition: caller holds s.viewMu lock; uri must be clean.
//
// May return (nil, nil) if no best view can be determined.
function (mutable s: &Session).view_of_locked(ctx: context::Context, uri: protocol::DocumentURI) -> (&View, Error) {
    if s.view_map == nil {
        return (nil, err_session_shutdown)
    }
    let (mutable v, hit) = s.view_map[uri]
    if not hit {
        let (fh, mutable err) = s.read_file(ctx, uri)
        if err != nil {
            return (nil, err)
        }
        let (relevant_views_1, _tmp) = relevant_views(ctx, s, fh.uri(), s.views_field)
        err = _tmp
        if err != nil {
            return (nil, err)
        }
        v = matching_view(fh, relevant_views_1)
        if (v == nil) and (relevant_views_1.length() > 0) {
            v = relevant_views_1[0]
        }
        s.view_map[uri] = v
    }
    return (v, nil)
}

export function (s: &Session).views() -> [&View] {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    let result = ([&View])::with_length(s.views_field.length())
    result.copy_from(s.views_field)
    return result
}

// selectViewDefs constructs the best set of views covering the provided workspace
// folders and open files.
//
// This implements the zero-config algorithm of golang/go#57979.
function select_view_defs(ctx: context::Context, fs: file::Source, folders: [&Folder], open_files: [protocol::DocumentURI]) -> ([&ViewDefinition], Error) {
    let mutable defs: [&ViewDefinition] = nil
    for folder in folders {
        let (mutable def, mutable err) = define_view(ctx, fs, folder, nil)
        if err != nil {
            return (nil, err)
        }
        defs = defs.appending(def)
    }
    let folder_for_file = function(uri: protocol::DocumentURI) -> &Folder {
        let mutable longest: &Folder = nil
        for folder_1 in folders {
            if ((longest == nil) or (folder_1.dir.length() > longest.dir.length())) and folder_1.dir.encloses(uri) and (strings::count((uri as string), "/vendor/") == strings::count((folder_1.dir as string) + "/", "/vendor/")) {
                longest = folder_1
            }
        }
        return longest
    }
    label 'check_files:
    for uri_1 in open_files {
        let folder_2 = folder_for_file(uri_1)
        if (folder_2 == nil) or not folder_2.options.zero_config {
            continue
        }
        let (fh, mutable err_1) = fs.read_file(ctx, uri_1)
        if err_1 != nil {
            return (nil, err_1)
        }
        let (relevant_views_1, _tmp) = relevant_views(ctx, fs, fh.uri(), defs)
        err_1 = _tmp
        if err_1 != nil {
            return (nil, bug::errorf("failed to find best view for open file: %v", err_1))
        }
        let mutable def_1 = matching_view(fh, relevant_views_1)
        if def_1 != nil {
            continue
        }
        (def_1, err_1) = define_view(ctx, fs, folder_2, fh)
        if err_1 != nil {
            return (nil, fmt::errorf("failed to define view for open file: %v", err_1))
        }
        for alt in defs {
            if view_definitions_equal(alt, def_1) {
                continue 'check_files
            }
        }
        defs = defs.appending(def_1)
    }
    return (defs, nil)
}

// The viewDefiner interface allows the [RelevantViews] algorithm to operate on both
// Views and viewDefinitions.
interface ViewDefiner {
    private function definition() -> &ViewDefinition
}

// RelevantViews returns the views that may contain the given URI, or nil if
// none exist. A view is "relevant" if, ignoring build constraints, it may have
// a workspace package containing uri. Therefore, the definition of relevance
// depends on the view type.
export function relevant_views<V: ViewDefiner>(ctx: context::Context, fs: file::Source, uri: protocol::DocumentURI, views: [V]) -> ([V], Error) {
    if views.length() == 0 {
        return (nil, nil)
    }
    let dir = uri.dir()
    let (mod_uri, err) = find_root_pattern(ctx, dir, "go.mod", fs)
    if err != nil {
        return (nil, err)
    }
    let go_packages_views: [V] = nil
    let work_views: [V] = nil
    let mutable mod_views: [V] = nil
    let gopath_views: [V] = nil
    let mutable ad_hoc_views: [V] = nil
    let push_view = function(views_1: &[V], v: V) {
        if (*views_1).length() == 0 {
            *views_1 = ([V]) { v }
            return
        }
        let better = function(l: V, r: V) -> boolean {
            return l.definition().root_field.length() > r.definition().root_field.length()
        }
        let existing = (*views_1)[0]
        when {
            better(existing, v) => {
            }
            better(v, existing) => {
                *views_1 = ([V]) { v }
            }
            _ => {
                *views_1 = (*views_1).appending(v)
            }
        }
    }
    for view in views {
        {
            let def = view.definition()
            when def.type() is {
                GO_PACKAGES_DRIVER_VIEW => {
                    if def.root_field.encloses(dir) {
                        push_view(&go_packages_views, view)
                    }
                }
                GO_WORK_VIEW => {
                    if def.workspace_mod_files.contains(mod_uri) or (uri == def.gowork) {
                        push_view(&work_views, view)
                    }
                }
                GO_MOD_VIEW => {
                    if def.workspace_mod_files.contains(mod_uri) {
                        mod_views = mod_views.appending(view)
                    }
                }
                GOPATH_VIEW => {
                    if def.root_field.encloses(dir) {
                        push_view(&gopath_views, view)
                    }
                }
                AD_HOC_VIEW => {
                    if def.root_field == dir {
                        ad_hoc_views = ad_hoc_views.appending(view)
                    }
                }
            }
        }
    }
    let mutable relevant_views_1: [V] = nil
    when {
        (work_views.length() > 0) => {
            relevant_views_1 = work_views
        }
        (mod_views.length() > 0) => {
            relevant_views_1 = mod_views
        }
        (gopath_views.length() > 0) => {
            relevant_views_1 = gopath_views
        }
        (go_packages_views.length() > 0) => {
            relevant_views_1 = go_packages_views
        }
        (ad_hoc_views.length() > 0) => {
            relevant_views_1 = ad_hoc_views
        }
    }
    return (relevant_views_1, nil)
}

// zeroConfigSupported reports whether the specified file kind
// is supported by gopls' "zero config" view-selection mechanism.
function zero_config_supported(kind: file::Kind) -> boolean {
    return (kind == file::GO) or (kind == file::ASM)
}

// matchingView returns the View or viewDefinition out of relevantViews that
// matches the given file's build constraints, or nil if no match is found.
//
// Making this function generic is convenient so that we can avoid mapping view
// definitions back to views inside Session.DidModifyFiles, where performance
// matters. It is, however, not the cleanest application of generics.
//
// Note: keep this function in sync with defineView.
function matching_view<V: ViewDefiner>(fh: file::Handle, relevant_views_1: [V]) -> V {
    let zero: V = V::zero()
    if relevant_views_1.length() == 0 {
        return zero
    }
    let (mutable content, err) = fh.content()
    let kind = file_kind(fh)
    if (err != nil) or not zero_config_supported(kind) {
        return relevant_views_1[0]
    }
    let path = fh.uri().path()
    content = build_constraint_file(kind, content)
    for v in relevant_views_1 {
        let def = v.definition()
        let view_port = Port { goos: def.goos(), goarch: def.goarch() }
        if view_port.matches(path, content) {
            return v
        }
    }
    return zero
}

// ResetView resets the best view for the given URI.
export function (mutable s: &Session).reset_view(ctx: context::Context, uri: protocol::DocumentURI) -> (&View, Error) {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    if s.view_map == nil {
        return (nil, err_session_shutdown)
    }
    let (view, err) = s.view_of_locked(ctx, uri.clean())
    if err != nil {
        return (nil, err)
    }
    if view == nil {
        return (nil, fmt::errorf("no view for %s", uri))
    }
    s.view_map = ({protocol::DocumentURI: &View})::new()
    for (i, v) in s.views_field {
        if v == view {
            let (v2, _, release) = s.create_view(ctx, view.ViewDefinition)
            release()
            v.shutdown_1()
            s.views_field[i] = v2
            return (v2, nil)
        }
    }
    return (nil, bug::errorf("missing view"))
}

// DidModifyFiles reports a file modification to the session. It returns
// the new snapshots after the modifications have been applied, paired with
// the affected file URIs for those snapshots.
// On success, it returns a release function that
// must be called when the snapshots are no longer needed.
//
// TODO(rfindley): what happens if this function fails? It must leave us in a
// broken state, which we should surface to the user, probably as a request to
// restart gopls.
export function (mutable s: &Session).did_modify_files(ctx: context::Context, modifications: [file::Modification]) -> ({&View: [protocol::DocumentURI]}, Error) {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    if s.view_map == nil {
        return (nil, err_session_shutdown)
    }
    let (replaced, err) = s.update_overlays(ctx, modifications)
    if err != nil {
        return (nil, err)
    }
    let mutable check_views = false
    let mutable folders: [&Folder] = nil
    let workspace_file_globs_set = make(set::Set<string>)
    let seen = make(set::Set<&Folder>)
    for v in s.views_field {
        if not seen.insert(v.ViewDefinition.folder) {
            continue
        }
        folders = folders.appending(v.ViewDefinition.folder)
        for glob in v.ViewDefinition.folder.options.workspace_files {
            workspace_file_globs_set.insert(glob)
        }
    }
    let workspace_file_globs = slices::collect(maps::keys(workspace_file_globs_set))
    let mutable changed = ({protocol::DocumentURI: file::Handle})::new()
    for c in modifications {
        let fh = must_read_file(ctx, s, c.uri)
        changed[c.uri] = fh
        if (c.action == file::OPEN) or (c.action == file::CLOSE) {
            check_views = true
        }
        if (is_go_work(c.uri) or is_go_mod(c.uri) or is_workspace_file(c.uri, workspace_file_globs)) and ((c.action == file::SAVE) or c.on_disk) {
            check_views = true
        }
        let kind = file_kind(fh)
        {
            let (old, ok) = replaced[c.uri]
            if ok and not check_views and zero_config_supported(kind) {
                {
                    let (new_1, ok_1) = try_as<&Overlay>(fh)
                    if ok_1 {
                        if not bytes::equal(build_constraint_file(kind, old.content_field), build_constraint_file(kind, new_1.content_field)) {
                            check_views = true
                        }
                    }
                }
            }
        }
    }
    if check_views {
        let mutable open_files: [protocol::DocumentURI] = nil
        for o in s.overlays() {
            open_files = open_files.appending(o.uri())
        }
        slices::sort(open_files)
        let (defs, err_1) = select_view_defs(ctx, s, folders, open_files)
        if err_1 != nil {
            event::error_val(ctx, "selecting new views", err_1)
        } else {
            let kept = make(set::Set<&View>)
            let mutable new_views: [&View] = nil
            for def in defs {
                let mutable new_view: &View = nil
                for v_1 in s.views_field {
                    if view_definitions_equal(def, v_1.ViewDefinition) {
                        new_view = v_1
                        kept.insert(v_1)
                        break
                    }
                }
                if new_view == nil {
                    let (v_2, _, release) = s.create_view(ctx, def)
                    release()
                    new_view = v_2
                }
                new_views = new_views.appending(new_view)
            }
            for v_3 in s.views_field {
                if not kept.contains(v_3) {
                    v_3.shutdown_1()
                }
            }
            s.views_field = new_views
            s.view_map = ({protocol::DocumentURI: &View})::new()
        }
    }
    let mutable views_to_diagnose = ({&View: [protocol::DocumentURI]})::new()
    for mod in modifications {
        let (v_4, err_2) = s.view_of_locked(ctx, mod.uri)
        if err_2 != nil {
            bug::reportf("finding best view for change: %v", err_2)
            continue
        }
        if v_4 != nil {
            views_to_diagnose[v_4] = views_to_diagnose[v_4].appending(mod.uri)
        }
    }
    for v_5 in s.views_field {
        let (_, release_1, needs_diagnosis) = s.invalidate_view_locked(ctx, v_5, StateChange { modifications: modifications, files: changed })
        release_1()
        if needs_diagnosis or check_views {
            {
                let (_, ok_2) = views_to_diagnose[v_5]
                if not ok_2 {
                    views_to_diagnose[v_5] = nil
                }
            }
        }
    }
    return (views_to_diagnose, nil)
}

// ExpandModificationsToDirectories returns the set of changes with the
// directory changes removed and expanded to include all of the files in
// the directory.
export function (s: &Session).expand_modifications_to_directories(ctx: context::Context, changes: [file::Modification]) -> [file::Modification] {
    let mutable snapshots: [&Snapshot] = nil
    s.view_mu.lock()
    for v in s.views_field {
        let (snapshot, release, err) = v.snapshot()
        if err != nil {
            continue
        }
        defer release()
        snapshots = snapshots.appending(snapshot)
    }
    s.view_mu.unlock()
    let mutable result: [file::Modification] = nil
    for c in changes {
        let expanded = make(set::Set<protocol::DocumentURI>)
        for snapshot_1 in snapshots {
            for uri in snapshot_1.files_in_dir(c.uri) {
                expanded.insert(uri)
            }
        }
        if expanded.length() == 0 {
            result = result.appending(c)
        } else {
            for (uri_1, _) in expanded {
                result = result.appending(file::Modification { uri: uri_1, action: c.action, language_id: "", on_disk: c.on_disk })
            }
        }
    }
    return result
}

// updateOverlays updates the set of overlays and returns a map of any existing
// overlay values that were replaced.
//
// Precondition: caller holds s.viewMu lock.
// TODO(rfindley): move this to fs_overlay.go.
function (mutable fs: &OverlayFS).update_overlays(ctx: context::Context, changes: [file::Modification]) -> ({protocol::DocumentURI: &Overlay}, Error) {
    fs.mu.lock()
    defer fs.mu.unlock()
    let mutable replaced = ({protocol::DocumentURI: &Overlay})::new()
    for c in changes {
        let (mutable o, ok) = fs.overlays_field[c.uri]
        if ok {
            replaced[c.uri] = o
        }
        if not ok and c.on_disk {
            continue
        }
        let mutable kind: file::Kind = 0
        when c.action is {
            file::OPEN => {
                kind = file::kind_for_lang(c.language_id)
            }
            _ => {
                if not ok {
                    return (nil, fmt::errorf("updateOverlays: modifying unopened overlay %v", c.uri))
                }
                kind = o.kind_field
            }
        }
        if c.action == file::CLOSE {
            fs.overlays_field.remove(c.uri)
            continue
        }
        let mutable text = c.text
        if (text == nil) and ((c.action == file::SAVE) or c.on_disk) {
            if not ok {
                return (nil, fmt::errorf("no known content for overlay for %s", c.action))
            }
            text = o.content_field
        }
        let mutable version = c.version
        if c.on_disk or (c.action == file::SAVE) {
            version = o.version_field
        }
        let hash = file::hash_of(text)
        let mutable same_content_on_disk: boolean = false
        when c.action is {
            file::DELETE => {
            }
            file::SAVE => {
                if false and (o.version_field != version) {
                    return (nil, fmt::errorf("updateOverlays: saving %s at version %v, currently at %v", c.uri, c.version, o.version_field))
                }
                if (c.text != nil) and (o.hash != hash) {
                    return (nil, fmt::errorf("updateOverlays: overlay %s changed on save", c.uri))
                }
                same_content_on_disk = true
            }
            _ => {
                let fh = must_read_file(ctx, fs.delegate, c.uri)
                let (_, read_err) = fh.content()
                same_content_on_disk = ((read_err == nil) and (fh.identity().hash == hash))
            }
        }
        o = &Overlay { uri_field: c.uri, version_field: version, content_field: text, mod_time_field: time::now(), kind_field: kind, hash: hash, saved: same_content_on_disk }
        fs.overlays_field[c.uri] = o
    }
    return (replaced, nil)
}

function must_read_file(mutable ctx: context::Context, fs: file::Source, uri: protocol::DocumentURI) -> file::Handle {
    ctx = context::without_cancel(ctx)
    let (fh, err) = fs.read_file(ctx, uri)
    if err != nil {
        bug::reportf("reading file failed unexpectedly: %v", err)
        return BrokenFile { uri_field: uri, err: err }
    }
    return fh
}

// A brokenFile represents an unexpected failure to read a file.
struct BrokenFile {
    uri_field: protocol::DocumentURI,
    err: Error,
}

export function (b: BrokenFile).string() -> string {
    return b.uri_field.path()
}

export function (b: BrokenFile).uri() -> protocol::DocumentURI {
    return b.uri_field
}

export function (b: BrokenFile).identity() -> file::Identity {
    return file::Identity { uri: b.uri_field }
}

export function (b: BrokenFile).same_contents_on_disk() -> boolean {
    return false
}

export function (b: BrokenFile).version() -> int32 {
    return 0
}

export function (b: BrokenFile).content() -> ([byte], Error) {
    return (nil, b.err)
}

export function (b: BrokenFile).mod_time() -> (time::Time, Error) {
    return (time::Time {}, b.err)
}

// FileWatchingGlobPatterns returns a set of glob patterns that the client is
// required to watch for changes, and notify the server of them, in order to
// keep the server's state up to date.
//
// This set includes
//  1. all go.mod and go.work files in the workspace; and
//  2. all files defined by the WorkspaceFiles option in BuildOptions (to support custom GOPACKAGESDRIVERS); and
//  3. for each Snapshot, its modules (or directory for ad-hoc views). In
//     module mode, this is the set of active modules (and for VS Code, all
//     workspace directories within them, due to golang/go#42348).
//
// The watch for workspace files in (1) is sufficient to
// capture changes to the repo structure that may affect the set of views.
// Whenever this set changes, we reload the workspace and invalidate memoized
// files.
//
// The watch for workspace directories in (2) should keep each View up to date,
// as it should capture any newly added/modified/deleted Go files.
//
// Patterns are returned as a set of protocol.RelativePatterns, since they can
// always be later translated to glob patterns (i.e. strings) if the client
// lacks relative pattern support. By convention, any pattern returned with
// empty baseURI should be served as a glob pattern.
//
// In general, we prefer to serve relative patterns, as they work better on
// most clients that support both, and do not have issues with Windows driver
// letter casing:
// https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#relativePattern
//
// TODO(golang/go#57979): we need to reset the memoizedFS when a view changes.
// Consider the case where we incidentally read a file, then it moved outside
// of an active module, and subsequently changed: we would still observe the
// original file state.
export function (s: &Session).file_watching_glob_patterns(ctx: context::Context) -> set::Set<protocol::RelativePattern> {
    s.view_mu.lock()
    defer s.view_mu.unlock()
    let patterns = set::of(protocol::RelativePattern { pattern: "**/*.{mod,work}" })
    for view in s.views_field {
        let (snapshot, release, err) = view.snapshot()
        if err != nil {
            continue
        }
        patterns.union_with(snapshot.file_watching_glob_patterns_1())
        release()
    }
    return patterns
}

// OrphanedFileDiagnostics reports diagnostics describing why open files have
// no packages or have only command-line-arguments packages.
//
// If the resulting diagnostic is nil, the file is either not orphaned or we
// can't produce a good diagnostic.
//
// The caller must not mutate the result.
export function (s: &Session).orphaned_file_diagnostics(ctx: context::Context) -> ({protocol::DocumentURI: [&Diagnostic]}, Error) {
    {
        let mutable err = ctx.err()
        if err != nil {
            return (nil, err)
        }
    }
    s.view_mu.lock()
    if s.view_map == nil {
        s.view_mu.unlock()
        return (nil, err_session_shutdown)
    }
    s.view_mu.unlock()
    let mutable diagnostics = ({protocol::DocumentURI: [&Diagnostic]})::new()
    let mutable by_view = ({&View: [&Overlay]})::new()
    for o in s.overlays() {
        let uri = o.uri()
        let (snapshot, release, mutable err_1) = s.snapshot_of(ctx, uri)
        if err_1 != nil {
            if errors::is(err_1, err_no_views) {
                if strings::has_suffix((uri as string), ".go") {
                    {
                        let (_, rng, ok) = orphaned_file_diagnostic_range(ctx, s.parse_cache, o)
                        if ok {
                            diagnostics[uri] = ([&Diagnostic]) { &Diagnostic { uri: uri, range: rng, severity: protocol::SEVERITY_WARNING, source: LIST_ERROR, message: fmt::sprintf("No active builds contain %s: consider opening a new workspace folder containing it", uri.path()) } }
                        }
                    }
                }
                continue
            }
            return (nil, err_1)
        }
        let v = snapshot.view()
        release()
        by_view[v] = by_view[v].appending(o)
    }
    for (view, overlays) in by_view {
        let (snapshot_1, release_1, mutable err_2) = view.snapshot()
        if err_2 != nil {
            continue
        }
        defer release_1()
        let (diags, _tmp) = snapshot_1.orphaned_file_diagnostics_1(ctx, overlays)
        err_2 = _tmp
        if err_2 != nil {
            return (nil, err_2)
        }
        for d in diags {
            diagnostics[d.uri] = diagnostics[d.uri].appending(d)
        }
    }
    return (diagnostics, nil)
}
