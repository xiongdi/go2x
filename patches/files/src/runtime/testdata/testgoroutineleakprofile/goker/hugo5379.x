// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import log
import os
import runtime.pprof
import sync
import time

function init() {
    register("Hugo5379", hugo5379)
}

struct ShortcodeHandler_hugo5379 {
    p: &PageWithoutContent_hugo5379,
    content_shortcodes: {integer: () -> Error},
    content_shortcodes_delta: {integer: () -> Error},
    init: sync::Once,
}

function (mutable s: &ShortcodeHandler_hugo5379).execute_shortcodes_for_delta(mutable p: &PageWithoutContent_hugo5379) -> Error {
    for k in s.content_shortcodes_delta.keys() {
        let mutable render = s.content_shortcodes_delta[k]
        {
            let mutable err = render()
            if err != nil {
                continue
            }
        }
    }
    return nil
}

function (mutable s: &ShortcodeHandler_hugo5379).update_delta() {
    s.init.do(function() {
        s.content_shortcodes = create_shortcode_renderers_hugo5379(s.p.without_content())
    })
    let mutable delta = ({integer: () -> Error})::new()
    for (k, v) in s.content_shortcodes {
        {
            let (_, mutable ok) = delta[k]
            if not ok {
                delta[k] = v
            }
        }
    }
    s.content_shortcodes_delta = delta
}

export struct Page_hugo5379 {
    private &PageInit_hugo5379,
    private &PageContentInit_hugo5379,
    page_without_content: &PageWithoutContent_hugo5379,
    content_init: sync::Once,
    content_init_mu: sync::Mutex,
    shortcode_state: &ShortcodeHandler_hugo5379,
}

export function (mutable p: &Page_hugo5379).word_count() {
    p.init_content_plain_and_meta()
}

function (mutable p: &Page_hugo5379).init_content_plain_and_meta() {
    p.init_content()
    p.init_plain(true)
}

function (mutable p: &Page_hugo5379).init_plain(mutable lock: boolean) {
    p.plain_init.do(function() {
        if lock {
            p.content_init_mu.lock()
            defer p.content_init_mu.unlock()
        }
    })
}

function (mutable p: &Page_hugo5379).without_content() -> &PageWithoutContent_hugo5379 {
    p.PageInit_hugo5379.without_content_init.do(function() {
        p.page_without_content = &PageWithoutContent_hugo5379 { Page_hugo5379: p }
    })
    return p.page_without_content
}

function (mutable p: &Page_hugo5379).prepare_for_render() -> Error {
    let mutable err: Error = nil
    {
        err = handle_shortcodes_hugo5379(p.without_content())
        if err != nil {
            return err
        }
    }
    return nil
}

function (mutable p: &Page_hugo5379).set_content_init() {
    p.shortcode_state.update_delta()
}

function (mutable p: &Page_hugo5379).init_content() {
    p.content_init.do(function() {
        let (mutable ctx, mutable cancel) = context::with_timeout(context::background(), time::MILLISECOND)
        defer cancel()
        let mutable c = Channel<Error>::new(1)
        concurrently { function() {
                let mutable err: Error = nil
                p.content_init_mu.lock()
                defer p.content_init_mu.unlock()
                err = p.prepare_for_render()
                if err != nil {
                    c.send(err)
                    return
                }
                c.send(err)
            }() }
        wait race {
            ctx.done().receive() => {
            }
            c.receive() => {
            }
        }
    })
}

export struct PageWithoutContent_hugo5379 {
    export &Page_hugo5379,
}

struct PageInit_hugo5379 {
    without_content_init: sync::Once,
}

struct PageContentInit_hugo5379 {
    content_init: sync::Once,
    plain_init: sync::Once,
}

export struct HugoSites_hugo5379 {
    export sites: [&Site_hugo5379],
}

function (mutable h: &HugoSites_hugo5379).render() {
    for s in h.sites {
        for s2 in h.sites {
            s2.prepare_pages_for_render()
        }
        s.render_pages()
    }
}

export function (mutable h: &HugoSites_hugo5379).build() {
    h.render()
}

export newtype Pages_hugo5379 = [&Page_hugo5379]

export struct PageCollections_hugo5379 {
    export pages: Pages_hugo5379,
}

export struct Site_hugo5379 {
    export &PageCollections_hugo5379,
}

function (mutable s: &Site_hugo5379).prepare_pages_for_render() {
    for p in s.pages {
        p.set_content_init()
    }
}

function (mutable s: &Site_hugo5379).render_for_layouts() {
    for p in s.pages {
        p.word_count()
    }
}

function (mutable s: &Site_hugo5379).render_and_write_page() {
    s.render_for_layouts()
}

function (mutable s: &Site_hugo5379).render_pages() {
    let mutable num_workers = 2
    let mutable wg = &sync::WaitGroup {}
    {
        let mutable i = 0
        while i < num_workers {
            wg.add(1)
            concurrently { page_renderer_hugo5379(s, wg) }
            i += 1
        }
    }
    wg.wait()
}

struct SitesBuilder_hugo5379 {
    export h: &HugoSites_hugo5379,
}

export function (mutable s: &SitesBuilder_hugo5379).build() -> &SitesBuilder_hugo5379 {
    return s.build_1()
}

function (mutable s: &SitesBuilder_hugo5379).build_1() -> &SitesBuilder_hugo5379 {
    s.h.build()
    return s
}

export function (mutable s: &SitesBuilder_hugo5379).create_sitese() -> Error {
    let (mutable sites, mutable err) = new_hugo_sites_hugo5379()
    if err != nil {
        return err
    }
    s.h = sites
    return nil
}

export function (mutable s: &SitesBuilder_hugo5379).create_sites() -> &SitesBuilder_hugo5379 {
    {
        let mutable err = s.create_sitese()
        if err != nil {
            log::fatalf("Failed to create sites: %s", err)
        }
    }
    return s
}

function new_hugo_sites_hugo5379_1(mutable sites: [&Site_hugo5379]...) -> (&HugoSites_hugo5379, Error) {
    let mutable h = &HugoSites_hugo5379 { sites: sites }
    return (h, nil)
}

function new_site_hugo5379() -> &Site_hugo5379 {
    let mutable c = &PageCollections_hugo5379 {}
    let mutable s = &Site_hugo5379 { PageCollections_hugo5379: c }
    return s
}

function create_sites_from_config_hugo5379() -> [&Site_hugo5379] {
    let mutable sites: [&Site_hugo5379] = nil
    let mutable s: &Site_hugo5379 = new_site_hugo5379()
    sites = sites.appending(s)
    return sites
}

export function new_hugo_sites_hugo5379() -> (&HugoSites_hugo5379, Error) {
    let mutable sites = create_sites_from_config_hugo5379()
    return new_hugo_sites_hugo5379_1(sites...)
}

function prepare_shortcode_for_page_hugo5379(mutable p: &PageWithoutContent_hugo5379) -> {integer: () -> Error} {
    let mutable m = ({integer: () -> Error})::new()
    m[0] = function() -> Error {
        return render_shortcode_hugo5379(p)
    }
    return m
}

function render_shortcode_hugo5379(mutable p: &PageWithoutContent_hugo5379) -> Error {
    return render_shortcode_with_page_hugo5379(p)
}

function render_shortcode_with_page_hugo5379(mutable p: &PageWithoutContent_hugo5379) -> Error {
    p.word_count()
    return nil
}

function create_shortcode_renderers_hugo5379(mutable p: &PageWithoutContent_hugo5379) -> {integer: () -> Error} {
    return prepare_shortcode_for_page_hugo5379(p)
}

function new_shortcode_handler_hugo5379(mutable p: &Page_hugo5379) -> &ShortcodeHandler_hugo5379 {
    return &ShortcodeHandler_hugo5379 { p: p.without_content(), content_shortcodes: ({integer: () -> Error})::new(), content_shortcodes_delta: ({integer: () -> Error})::new() }
}

function handle_shortcodes_hugo5379(mutable p: &PageWithoutContent_hugo5379) -> Error {
    return p.shortcode_state.execute_shortcodes_for_delta(p)
}

function page_renderer_hugo5379(mutable s: &Site_hugo5379, mutable wg: &sync::WaitGroup) {
    defer wg.done()
    s.render_and_write_page()
}

export function hugo5379() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable b = &SitesBuilder_hugo5379 {}
                    let mutable s = b.create_sites()
                    for site in s.h.sites {
                        let mutable p = &Page_hugo5379 { PageInit_hugo5379: &PageInit_hugo5379 {}, PageContentInit_hugo5379: &PageContentInit_hugo5379 {}, page_without_content: &PageWithoutContent_hugo5379 {}, content_init: sync::Once {}, content_init_mu: sync::Mutex {}, shortcode_state: nil }
                        p.shortcode_state = new_shortcode_handler_hugo5379(p)
                        site.pages = site.pages.appending(p)
                    }
                    s.build()
                }() }
            i += 1
        }
    }
}
