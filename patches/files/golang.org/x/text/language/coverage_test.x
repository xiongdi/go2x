// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module language

import fmt
import reflect
import testing
import "golang.org/x/text/internal/language"

export function test_supported(t: &testing::T) {
    let tests = ({string: integer}) { "base_languages": language::NUM_LANGUAGES, "scripts": language::NUM_SCRIPTS, "regions": language::NUM_REGIONS, "tags": 0 }
    let sup = reflect::value_of(supported)
    for (name, num) in tests {
        let v = sup.method_by_name(name).call(nil)[0]
        {
            let n = v.len()
            if n != num {
                t.errorf("len(%s()) was %d; want %d", name, n, num)
            }
        }
        let mutable dup = ({string: boolean})::new()
        {
            let mutable i = 0
            while i < v.len() {
                let x = v.index(i).interface()
                let s = fmt::sprint(x)
                if dup[s] {
                    t.errorf("%s: duplicate entry %q", name, s)
                }
                dup[s] = true
                i += 1
            }
        }
        if dup.length() != v.len() {
            t.errorf("%s: # unique entries was %d; want %d", name, dup.length(), v.len())
        }
    }
}

export function test_new_coverage(t: &testing::T) {
    let bases = ([Base]) { Base { lang_id: 0 }, Base { lang_id: 3 }, Base { lang_id: 7 } }
    let scripts = ([Script]) { Script { script_id: 11 }, Script { script_id: 17 }, Script { script_id: 23 } }
    let regions = ([Region]) { Region { region_id: 101 }, Region { region_id: 103 }, Region { region_id: 107 } }
    let tags = ([Tag]) { make("pt"), make("en"), make("en-GB"), make("en-US"), make("pt-PT") }
    let fbases = function() -> [Base] {
        return bases
    }
    let fscripts = function() -> [Script] {
        return scripts
    }
    let fregions = function() -> [Region] {
        return regions
    }
    let ftags = function() -> [Tag] {
        return tags
    }
    let tests = ([struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] }]) { struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "empty" }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "bases", list: ([any]) { bases }, bases: bases }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "scripts", list: ([any]) { scripts }, scripts: scripts }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "regions", list: ([any]) { regions }, regions: regions }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "bases derives from tags", list: ([any]) { tags }, bases: ([Base]) { Base { lang_id: EN }, Base { lang_id: PT_1 } }, tags: tags }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "tags and bases", list: ([any]) { tags, bases }, bases: bases, tags: tags }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "fully specified", list: ([any]) { tags, bases, scripts, regions }, bases: bases, scripts: scripts, regions: regions, tags: tags }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "bases func", list: ([any]) { fbases }, bases: bases }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "scripts func", list: ([any]) { fscripts }, scripts: scripts }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "regions func", list: ([any]) { fregions }, regions: regions }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "tags func", list: ([any]) { ftags }, bases: ([Base]) { Base { lang_id: EN }, Base { lang_id: PT_1 } }, tags: tags }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "tags and bases", list: ([any]) { ftags, fbases }, bases: bases, tags: tags }, struct { desc: string, list: [any], bases: [Base], scripts: [Script], regions: [Region], tags: [Tag] } { desc: "fully specified", list: ([any]) { ftags, fbases, fscripts, fregions }, bases: bases, scripts: scripts, regions: regions, tags: tags } }
    for (i, tt) in tests {
        let l = new_coverage(tt.list...)
        {
            let a = l.base_languages()
            if not reflect::deep_equal(a, tt.bases) {
                t.errorf("%d:%s: BaseLanguages was %v; want %v", i, tt.desc, a, tt.bases)
            }
        }
        {
            let a_1 = l.scripts()
            if not reflect::deep_equal(a_1, tt.scripts) {
                t.errorf("%d:%s: Scripts was %v; want %v", i, tt.desc, a_1, tt.scripts)
            }
        }
        {
            let a_2 = l.regions()
            if not reflect::deep_equal(a_2, tt.regions) {
                t.errorf("%d:%s: Regions was %v; want %v", i, tt.desc, a_2, tt.regions)
            }
        }
        {
            let a_3 = l.tags()
            if not reflect::deep_equal(a_3, tt.tags) {
                t.errorf("%d:%s: Tags was %v; want %v", i, tt.desc, a_3, tt.tags)
            }
        }
    }
}
