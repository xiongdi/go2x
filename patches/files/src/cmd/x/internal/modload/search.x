// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/go/internal/modload/search.x
module modload

import context
import errors
import fmt
import io.fs
import os
import path
import path.filepath
import runtime
import sort
import strings
import sync
import cmd.x.internal.cfg
import cmd.x.internal.fsys
import cmd.x.internal.gover
import cmd.x.internal.imports
import cmd.x.internal.modindex
import cmd.x.internal.search
import cmd.x.internal.str
import cmd.x.internal.trace
import cmd.internal.par
import cmd.internal.pkgpattern
import "golang.org/x/mod/module" as module_val

newtype StdFilter = int8

const OMIT_STD = 0

const INCLUDE_STD = 1

// match_packages is like m.MatchPackages, but uses a local variable (rather than
// a global) for tags, can include or exclude packages in the standard library,
// and is restricted to the given list of modules.
function match_packages(mutable ld: &Loader, mutable ctx: context::Context, mutable m: &search::Match, tags: {string: boolean}, filter: StdFilter, modules: [module_val::Version]) {
    let mutable span: &trace::Span = nil
    (ctx, span) = trace::start_span(ctx, "modload.matchPackages")
    defer span.done()
    m.pkgs = []
    let mutable is_match = function(_: string) -> boolean {
        return true
    }
    let mutable tree_can_match = function(_: string) -> boolean {
        return true
    }
    if not m.is_meta() {
        is_match = pkgpattern::match_pattern(m.pattern())
        tree_can_match = pkgpattern::tree_can_match_pattern(m.pattern())
    }
    let mutable mu = sync::Mutex {}
    let mutable have: {string: boolean} = { "builtin": true }
    let add_pkg = function(p: string) {
        mu.lock()
        m.pkgs = m.pkgs.appending(p)
        mu.unlock()
    }
    if not cfg::build_context.cx_enabled {
        have["runtime/cx"] = true
    }
    newtype Pruning = int8
    const PRUNE_VENDOR = 1
    const PRUNE_GO_MOD = 2
    let mutable q = par::new_queue(runtime::gomaxprocs(0))
    let mutable ignore_patterns_map = parse_ignore_patterns(ld, ctx, tree_can_match, modules)
    let walk_pkgs = function(mutable root: string, import_path_root: string, prune: Pruning) {
        let (_, mutable span) = trace::start_span(ctx, "walkPkgs " + root)
        defer span.done()
        let clean_root = filepath::clean(root)
        root = str::with_file_path_separator(clean_root)
        let err = fsys::walk_dir(root, function(pkg_dir: string, d: fs::DirEntry, err: Error) -> Error {
            if err != nil {
                m.add_error(err)
                return nil
            }
            let mutable want = true
            let mutable elem = ""
            let rel_pkg_dir = filepath::to_slash(pkg_dir[root.length()..])
            if pkg_dir == root {
                if import_path_root == "" {
                    return nil
                }
            } else {
                (_, elem) = filepath::split(pkg_dir)
                if strings::has_prefix(elem, ".") or strings::has_prefix(elem, "_") or elem == "testdata" {
                    want = false
                } else if ignore_patterns_map[clean_root] != nil and ignore_patterns_map[clean_root].should_ignore(rel_pkg_dir) {
                    if cfg::build_x {
                        fmt::fprintf(os::stderr, "# ignoring directory %s\n", pkg_dir)
                    }
                    want = false
                }
            }
            let name = path::join(import_path_root, rel_pkg_dir)
            if not tree_can_match(name) {
                want = false
            }
            if not d.is_dir() {
                if d.type() & fs::MODE_SYMLINK != 0 and want and strings::contains(m.pattern(), "...") {
                    {
                        let (target, err) = fsys::stat(pkg_dir)
                        if err == nil and target.is_dir() {
                            fmt::fprintf(os::stderr, "warning: ignoring symlink %s\n", pkg_dir)
                        }
                    }
                }
                return nil
            }
            if not want {
                return filepath::skip_dir
            }
            if prune & PRUNE_GO_MOD != 0 and pkg_dir != root {
                {
                    let (info, err) = os::stat(filepath::join(pkg_dir, "go.mod"))
                    if err == nil and not info.is_dir() {
                        return filepath::skip_dir
                    }
                }
            }
            if not have[name] {
                have[name] = true
                if is_match(name) {
                    q.add(function() {
                        {
                            let (_, _, err) = scan_dir(root, pkg_dir, tags)
                            if err != imports::err_no_go {
                                add_pkg(name)
                            }
                        }
                    })
                }
            }
            if elem == "vendor" and prune & PRUNE_VENDOR != 0 {
                return filepath::skip_dir
            }
            return nil
        })
        if err != nil {
            m.add_error(err)
        }
    }
    defer function() {
        q.idle().receive()
        sort::strings(m.pkgs)
    }()
    if filter == INCLUDE_STD {
        walk_pkgs(cfg::goroo_tsrc, "", PRUNE_GO_MOD)
        if tree_can_match("cmd") {
            walk_pkgs(filepath::join(cfg::goroo_tsrc, "cmd"), "cmd", PRUNE_GO_MOD)
        }
    }
    if cfg::build_mod == "vendor" {
        for mod in ld.main_modules.versions() {
            {
                let mod_root = ld.main_modules.mod_root(mod)
                if mod_root != "" {
                    walk_pkgs(mod_root, ld.main_modules.path_prefix(mod), PRUNE_GO_MOD | PRUNE_VENDOR)
                }
            }
        }
        if ld.has_mod_root() {
            walk_pkgs(vendor_dir(ld), "", PRUNE_VENDOR)
        }
        return
    }
    for mod in modules {
        if gover::is_toolchain(mod.path) or not tree_can_match(mod.path) {
            continue
        }
        let mutable root: string = ""
        let mutable mod_prefix: string = ""
        let mutable is_local: boolean = false
        if ld.main_modules.contains(mod.path) {
            if ld.main_modules.mod_root(mod) == "" {
                continue
            }
            root = ld.main_modules.mod_root(mod)
            mod_prefix = ld.main_modules.path_prefix(mod)
            is_local = true
        } else {
            let mutable err: Error = nil
            (root, is_local, err) = fetch(ld, ctx, mod)
            if err != nil {
                m.add_error(err)
                continue
            }
            mod_prefix = mod.path
        }
        {
            let (mi, err) = modindex::get_module(root)
            if err == nil {
                walk_from_index(mi, mod_prefix, is_match, tree_can_match, tags, have, add_pkg, ignore_patterns_map[root], root)
                continue
            } else if not errors::is_(err, modindex::err_not_indexed) {
                m.add_error(err)
            }
        }
        let mutable prune: Pruning = PRUNE_VENDOR
        if is_local {
            prune |= PRUNE_GO_MOD
        }
        walk_pkgs(root, mod_prefix, prune)
    }
}

// walk_from_index matches packages in a module using the module index. modroot
// is the module's root directory on disk, index is the modindex.Module for the
// module, and importPathRoot is the module's path prefix.
function walk_from_index(mutable index: &modindex::Module, import_path_root: string, is_match: (string) -> boolean, tree_can_match: (string) -> boolean, tags: {string: boolean}, mutable have: {string: boolean}, add_pkg: (string) -> unit, mutable ignore_patterns: &search::IgnorePatterns, mod_root: string) {
    index.walk(function(reldir: string) {
        let mutable p = reldir
        loop {
            let (elem, rest, found) = strings::cut(p, filepath::SEPARATOR as string)
            if strings::has_prefix(elem, ".") or strings::has_prefix(elem, "_") or elem == "testdata" {
                return
            }
            if found and elem == "vendor" {
                return
            }
            if not found {
                break
            }
            p = rest
        }
        if ignore_patterns != nil and ignore_patterns.should_ignore(reldir) {
            if cfg::build_x {
                let abs_path = filepath::join(mod_root, reldir)
                fmt::fprintf(os::stderr, "# ignoring directory %s\n", abs_path)
            }
            return
        }
        if reldir == "" and import_path_root == "" {
            return
        }
        let name = path::join(import_path_root, filepath::to_slash(reldir))
        if not tree_can_match(name) {
            return
        }
        if not have[name] {
            have[name] = true
            if is_match(name) {
                {
                    let (_, _, err) = index.package(reldir).scan_dir(tags)
                    if err != imports::err_no_go {
                        add_pkg(name)
                    }
                }
            }
        }
    })
}

// match_in_module identifies the packages matching the given pattern within the
// given module version, which does not need to be in the build list or module
// requirement graph.
// If m is the zero module.Version, MatchInModule matches the pattern
// against the standard library (std and cmd) in GOROOT/src.
export function match_in_module(ld: &Loader, ctx: context::Context, pattern: string, m: module_val::Version, tags: {string: boolean}) -> &search::Match {
    let mutable match = search::new_match(pattern)
    if m == module_val::Version {} {
        match_packages(ld, ctx, match, tags, INCLUDE_STD, nil)
    }
    load_mod_file(ld, ctx)
    if not match.is_literal() {
        match_packages(ld, ctx, match, tags, OMIT_STD, [m])
        return match
    }
    let (root, is_local, mutable err) = fetch(ld, ctx, m)
    if err != nil {
        match.errs = [err]
        return match
    }
    let mutable dir: string = ""
    let mutable have_go_files: boolean = false
    (dir, have_go_files, err) = dir_in_module(pattern, m.path, root, is_local)
    if err != nil {
        match.errs = [err]
        return match
    }
    if have_go_files {
        {
            let (_, _, err) = scan_dir(root, dir, tags)
            if err != imports::err_no_go {
                match.pkgs = [pattern]
            }
        }
    }
    return match
}

// parse_ignore_patterns collects all ignore patterns associated with the
// provided list of modules.
// It returns a map of module root -> *search.IgnorePatterns.
function parse_ignore_patterns(mutable ld: &Loader, ctx: context::Context, tree_can_match: (string) -> boolean, modules: [module_val::Version]) -> {string: &search::IgnorePatterns} {
    let mutable ignore_patterns_map = ({string: &search::IgnorePatterns})::new()
    for mod in modules {
        if gover::is_toolchain(mod.path) or not tree_can_match(mod.path) {
            continue
        }
        let mutable mod_root: string = ""
        let mutable ignore_patterns: [string] = nil
        if ld.main_modules.contains(mod.path) {
            mod_root = ld.main_modules.mod_root(mod)
            if mod_root == "" {
                continue
            }
            let mod_index = ld.main_modules.index(mod)
            if mod_index == nil {
                continue
            }
            ignore_patterns = mod_index.ignore
        } else if cfg::build_mod != "vendor" {
            let mutable err: Error = nil
            (mod_root, _, err) = fetch(ld, ctx, mod)
            if err != nil {
                continue
            }
            let mutable summary: &ModFileSummary = nil
            (summary, err) = go_mod_summary(ld, mod)
            if err != nil {
                continue
            }
            ignore_patterns = summary.ignore
        }
        ignore_patterns_map[mod_root] = search::new_ignore_patterns(ignore_patterns)
    }
    return ignore_patterns_map
}
