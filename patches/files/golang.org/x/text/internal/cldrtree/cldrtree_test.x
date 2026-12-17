// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module cldrtree

import bytes
import flag
import log
import math.rand
import os
import path.filepath
import reflect
import regexp
import strconv
import strings
import testing
import "golang.org/x/text/internal/gen"
import "golang.org/x/text/internal/language/compact"
import "golang.org/x/text/language"
import "golang.org/x/text/unicode/cldr"

let gen_output = flag::bool_val("gen", false, "generate output files")

export function test_alias_regexp(t: &testing::T) {
    let test_cases = ([struct { alias: string, want: [string] }]) { struct { alias: string, want: [string] } { alias: "miscPatterns[@numberSystem='latn']", want: ([string]) { "miscPatterns[@numberSystem='latn']", "miscPatterns", "[@numberSystem='latn']", "numberSystem", "latn" } }, struct { alias: string, want: [string] } { alias: "calendar[@type='greg-foo']/days/", want: ([string]) { "calendar[@type='greg-foo']", "calendar", "[@type='greg-foo']", "type", "greg-foo" } }, struct { alias: string, want: [string] } { alias: "eraAbbr", want: ([string]) { "eraAbbr", "eraAbbr", "", "", "" } }, struct { alias: string, want: [string] } { alias: "../calendar[@type='gregorian']/days/" } }
    for tc in test_cases {
        t.run(tc.alias, function(t_1: &testing::T) {
            let got = alias_re.find_string_submatch(tc.alias)
            if not reflect::deep_equal(got, tc.want) {
                t_1.errorf("got %v; want %v", got, tc.want)
            }
        })
    }
}

export function test_build(t: &testing::T) {
    let (tree1, _) = load_testdata(t, "test1")
    let (tree2, _) = load_testdata(t, "test2")
    const CALENDAR = 0
    const FIELD = 1
    const MONTH = 0
    const ERA = 1
    const FILLER = 2
    const CYCLIC_NAME_SET = 3
    const ABBREVIATED = 0
    const NARROW = 1
    const WIDE = 2
    let test_cases = ([struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string }]) { struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/chinese month format wide m1", tree: tree1, locale: "und", path: path(CALENDAR, 0, MONTH, 0, WIDE, 1), result: "cM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/chinese month format wide m12", tree: tree1, locale: "und", path: path(CALENDAR, 0, MONTH, 0, WIDE, 12), result: "cM12" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/non-existing value", tree: tree1, locale: "und", path: path(CALENDAR, 0, MONTH, 0, WIDE, 13), result: "" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/dangi:chinese month format wide", tree: tree1, locale: "und", path: path(CALENDAR, 1, MONTH, 0, WIDE, 1), result: "cM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/chinese month format abbreviated:wide", tree: tree1, locale: "und", path: path(CALENDAR, 0, MONTH, 0, ABBREVIATED, 1), result: "cM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/chinese month format narrow:wide", tree: tree1, locale: "und", path: path(CALENDAR, 0, MONTH, 0, NARROW, 1), result: "cM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/gregorian month format wide", tree: tree1, locale: "und", path: path(CALENDAR, 2, MONTH, 0, WIDE, 2), result: "gM02" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/gregorian month format:stand-alone narrow", tree: tree1, locale: "und", path: path(CALENDAR, 2, MONTH, 0, NARROW, 1), result: "1" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/gregorian month stand-alone:format abbreviated", tree: tree1, locale: "und", path: path(CALENDAR, 2, MONTH, 1, ABBREVIATED, 1), result: "gM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/gregorian month stand-alone:format wide ", tree: tree1, locale: "und", path: path(CALENDAR, 2, MONTH, 1, ABBREVIATED, 1), result: "gM01" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/dangi:chinese month format narrow:wide ", tree: tree1, locale: "und", path: path(CALENDAR, 1, MONTH, 0, NARROW, 4), result: "cM04" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/field era displayname 0", tree: tree2, locale: "und", path: path(FIELD, 0, 0, 0), result: "Era" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en/field era displayname 0", tree: tree2, locale: "en", path: path(FIELD, 0, 0, 0), result: "era" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/calendar hebrew format wide 7-leap", tree: tree2, locale: "und", path: path(CALENDAR, 7, MONTH, 0, WIDE, 0), result: "Adar II" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB:en-001:en:und/calendar hebrew format wide 7-leap", tree: tree2, locale: "en-GB", path: path(CALENDAR, 7, MONTH, 0, WIDE, 0), result: "Adar II" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "und/buddhist month format wide 11", tree: tree2, locale: "und", path: path(CALENDAR, 0, MONTH, 0, WIDE, 12), result: "genWideM12" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian month stand-alone narrow 2", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, MONTH, 1, NARROW, 3), result: "gbNarrowM3" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian month format narrow 3/missing in en-GB", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, MONTH, 0, NARROW, 4), result: "enNarrowM4" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian month format narrow 3/missing in en and en-GB", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, MONTH, 0, NARROW, 7), result: "gregNarrowM7" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian month format narrow 3/missing in en and en-GB", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, MONTH, 0, NARROW, 7), result: "gregNarrowM7" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian era narrow", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, ERA, ABBREVIATED, 0, 1), is_feature: true, result: "AD" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian era narrow", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, ERA, NARROW, 0, 0), is_feature: true, result: "BC" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/gregorian era narrow", tree: tree2, locale: "en-GB", path: path(CALENDAR, 6, ERA, WIDE, 1, 0), is_feature: true, result: "Before Common Era" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/dangi:chinese cyclicName, months, format, narrow:abbreviated 2", tree: tree2, locale: "en-GB", path: path(CALENDAR, 1, CYCLIC_NAME_SET, 3, 0, 1, 2), is_feature: true, result: "year2" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/field era-narrow ", tree: tree2, locale: "en-GB", path: path(FIELD, 2, 0, 0), result: "era" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/field month-narrow relativeTime future one", tree: tree2, locale: "en-GB", path: path(FIELD, 5, 2, 0, 1), is_feature: true, result: "001NarrowFutMOne" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/field month-short relativeTime past one:other", tree: tree2, locale: "en-GB", path: path(FIELD, 4, 2, 1, 1), is_feature: true, result: "001ShortPastMOther" }, struct { desc: string, tree: &Tree, locale: string, path: [uint16], is_feature: boolean, result: string } { desc: "en-GB/field month relativeTime future two:other", tree: tree2, locale: "en-GB", path: path(FIELD, 3, 2, 0, 2), is_feature: true, result: "enFutMOther" } }
    for tc in test_cases {
        t.run(tc.desc, function(t_1: &testing::T) {
            let (tag, _) = compact::regional_id((language::must_parse(tc.locale) as compact::Tag))
            let s = tc.tree.lookup_1(tag, tc.is_feature, tc.path...)
            if s != tc.result {
                t_1.errorf("got %q; want %q", s, tc.result)
            }
        })
    }
}

function path(e: [uint16]...) -> [uint16] {
    return e
}

export function test_gen(t: &testing::T) {
    t.skip("golden output files are translated to X while the generator emits Go source")
    let test_cases = ([string]) { "test1", "test2" }
    for tc in test_cases {
        t.run(tc, function(t_1: &testing::T) {
            let (_, mutable got) = load_testdata(t_1, tc)
            let mutable re = regexp::must_compile("// Size: [0-9]*")
            got = re.replace_all_literal(got, ("// Size: xxxx" as [byte]))
            re = regexp::must_compile("// Total table size [0-9]*")
            got = re.replace_all_literal(got, ("// Total table size: xxxx" as [byte]))
            let file = filepath::join("testdata", tc, "output.x")
            if *gen_output {
                os::write_file(file, got, 0700)
                t_1.skip_now()
            }
            let (b, err) = os::read_file(file)
            if err != nil {
                t_1.fatalf("failed to open file: %v", err)
            }
            {
                let want = (b as string)
                if (got as string) != want {
                    t_1.log((got as string))
                    t_1.errorf("files differ")
                }
            }
        })
    }
}

function load_testdata(t: &testing::T, test: string) -> (&Tree, [byte]) {
    let mutable tree: &Tree = nil
    _ = tree
    let b = new("test")
    let d: cldr::Decoder = cldr::Decoder {}
    let (data, mutable err) = d.decode_path(filepath::join("testdata", test))
    if err != nil {
        t.fatalf("error decoding testdata: %v", err)
    }
    let context = enum("context")
    let width_map = function(mutable s: string) -> string {
        {
            let (r, ok) = ({string: string}) { "eraAbbr": "abbreviated", "eraNarrow": "narrow", "eraNames": "wide" }[s]
            if ok {
                s = r
            }
        }
        return "w" + strings::title(s)
    }
    let width = enum_func("width", width_map, "abbreviated", "narrow", "wide")
    let month = enum("month", "leap7")
    let relative = enum_func("relative", function(s_1: string) -> string {
        let (x, err_1) = strconv::parse_int(s_1, 10, 8)
        if err_1 != nil {
            log::fatal("Invalid number:", err_1)
        }
        return ([string]) { "before1", "current", "after1" }[x + 1]
    })
    let cycle_type = enum_func("cycleType", function(s_2: string) -> string {
        return "cyc" + strings::title(s_2)
    })
    let r_1 = rand::new(rand::new_source(0))
    for loc in data.locales() {
        let ldml = data.raw_ldml(loc)
        let x_1 = b.locale(language::make(loc))
        {
            let x_2 = x_1.index(ldml.dates.calendars)
            if x_2 != nil {
                for cal in ldml.dates.calendars.calendar {
                    let x_3 = x_2.index_from_type(cal)
                    {
                        let x_4 = x_3.index(cal.months)
                        if x_4 != nil {
                            for mc in cal.months.month_context {
                                let x_5 = x_4.index_from_type(mc, context)
                                for mw in mc.month_width {
                                    let x_6 = x_5.index_from_type(mw, width)
                                    for m in mw.month {
                                        x_6.set_value(m.yeartype + m.type, m, month)
                                    }
                                }
                            }
                        }
                    }
                    {
                        let x_7 = x_3.index(cal.cyclic_name_sets)
                        if x_7 != nil {
                            for cns in cal.cyclic_name_sets.cyclic_name_set {
                                let x_8 = x_7.index_from_type(cns, cycle_type)
                                for cc in cns.cyclic_name_context {
                                    let x_9 = x_8.index_from_type(cc, context)
                                    for cw in cc.cyclic_name_width {
                                        let x_10 = x_9.index_from_type(cw, width)
                                        for c in cw.cyclic_name {
                                            x_10.set_value(c.type, c)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    {
                        let x_11 = x_3.index(cal.eras)
                        if x_11 != nil {
                            let opts = ([Option]) { width, shared_type() }
                            {
                                let x_12 = x_11.index(cal.eras.era_names, opts...)
                                if x_12 != nil {
                                    for e in cal.eras.era_names.era {
                                        x_12.index_from_alt(e).set_value(e.type, e)
                                    }
                                }
                            }
                            {
                                let x_13 = x_11.index(cal.eras.era_abbr, opts...)
                                if x_13 != nil {
                                    for e_1 in cal.eras.era_abbr.era {
                                        x_13.index_from_alt(e_1).set_value(e_1.type, e_1)
                                    }
                                }
                            }
                            {
                                let x_14 = x_11.index(cal.eras.era_narrow, opts...)
                                if x_14 != nil {
                                    for e_2 in cal.eras.era_narrow.era {
                                        x_14.index_from_alt(e_2).set_value(e_2.type, e_2)
                                    }
                                }
                            }
                        }
                    }
                    {
                        let f = x_3.index_with_name("filler")
                        let b_1 = ([byte])::with_length(MAX_STRLEN)
                        let opt = &Options { parent: x_3 }
                        r_1.read(b_1)
                        f.set_value_1("0", (b_1 as string), opt)
                    }
                }
            }
        }
        {
            let x_15 = x_1.index(ldml.dates.fields)
            if x_15 != nil {
                for f_1 in ldml.dates.fields.field {
                    let x_16 = x_15.index_from_type(f_1)
                    for d_1 in f_1.display_name {
                        x_16.index(d_1).set_value("", d_1)
                    }
                    for r_2 in f_1.relative {
                        x_16.index(r_2).set_value(r_2.type, r_2, relative)
                    }
                    for rt in f_1.relative_time {
                        let x_17 = x_16.index(rt).index_from_type(rt)
                        for p in rt.relative_time_pattern {
                            x_17.set_value(p.count, p)
                        }
                    }
                    for rp in f_1.relative_period {
                        x_16.index(rp).set_value("", rp)
                    }
                }
            }
        }
    }
    (tree, err) = build(b)
    if err != nil {
        t.fatal("error building tree:", err)
    }
    let w = gen::new_code_writer()
    generate(b, tree, w)
    generate_test_data(b, w)
    let buf = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
    {
        (_, err) = w.write_go(buf, "test", "")
        if err != nil {
            t.log(buf.string())
            t.fatal("error generating code:", err)
        }
    }
    return (tree, buf.bytes())
}
