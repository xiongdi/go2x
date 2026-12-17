module cldr

import fmt
import log
import reflect
import testing

function fail_on_error(err: Error) {
    if err != nil {
        log::panic(err)
    }
}

function data() -> &CLDR {
    let d = Decoder {}
    let (data_1, err) = d.decode(TestLoader {})
    fail_on_error(err)
    return data_1
}

struct H {
    export a: string `xml:"ha,attr" json:"A"`,
    export e: string `xml:"he" json:"E"`,
    export d: string `xml:",chardata" json:"D"`,
    export x: string `json:"X"`,
}

struct FieldTest {
    export Common,
    export to: string `xml:"to,attr" json:"To"`,
    export key: string `xml:"key,attr" json:"Key"`,
    export e: string `xml:"e" json:"E"`,
    export d: string `xml:",chardata" json:"D"`,
    export x: string `json:"X"`,
    private H,
}

let mutable test_struct = FieldTest { Common: Common { name: "mapping", type: "foo", alt: "foo" }, to: "nyc", key: "k", e: "E", d: "D", H: H { a: "A", e: "E", d: "D" } }

export function test_iter(t: &testing::T) {
    let tests = ({string: string}) { "type": "foo", "alt": "foo", "to": "nyc", "a": "A", "alias": "<nil>" }
    let mutable k = 0
    {
        let i = iter(reflect::value_of(test_struct))
        while not i.done() {
            let mutable v = i.value_1()
            if (v.kind() == reflect::PTR) and (v.elem().kind() == reflect::STRING) {
                v = v.elem()
            }
            let name = i.field().name
            {
                let (w, ok) = tests[name]
                if ok {
                    let s = fmt::sprint(v.interface())
                    if w != s {
                        t.errorf("value: found %q; want %q", w, s)
                    }
                    tests.remove(name)
                }
            }
            k += 1
            i.next()
        }
    }
    if tests.length() != 0 {
        t.errorf("missing fields: %v", tests)
    }
}

export function test_find_field(t: &testing::T) {
    let tests = ([struct { name: string, val: string, exist: boolean }]) { struct { name: string, val: string, exist: boolean } { name: "type", val: "foo", exist: true }, struct { name: string, val: string, exist: boolean } { name: "alt", val: "foo", exist: true }, struct { name: string, val: string, exist: boolean } { name: "to", val: "nyc", exist: true }, struct { name: string, val: string, exist: boolean } { name: "he", val: "E", exist: true }, struct { name: string, val: string, exist: boolean } { name: "q", val: "", exist: false } }
    let vf = reflect::value_of(test_struct)
    for (i, tt) in tests {
        let (mutable v, err) = find_field(vf, tt.name)
        if (err == nil) != tt.exist {
            t.errorf("%d: field %q present is %v; want %v", i, tt.name, err == nil, tt.exist)
        } else if tt.exist {
            if v.kind() == reflect::PTR {
                if v.is_nil() {
                    continue
                }
                v = v.elem()
            }
            if v.string() != tt.val {
                t.errorf("%d: found value %q; want %q", i, v.string(), tt.val)
            }
        }
    }
}

let key_tests = ([struct { exclude: [string], key: string }]) { struct { exclude: [string], key: string } { exclude: ([string])::with_length(0), key: "alt=foo;key=k;to=nyc" }, struct { exclude: [string], key: string } { exclude: ([string]) { "type" }, key: "alt=foo;key=k;to=nyc" }, struct { exclude: [string], key: string } { exclude: ([string]) { "choice" }, key: "alt=foo;key=k;to=nyc" }, struct { exclude: [string], key: string } { exclude: ([string]) { "alt" }, key: "key=k;to=nyc" }, struct { exclude: [string], key: string } { exclude: ([string]) { "a" }, key: "alt=foo;key=k;to=nyc" }, struct { exclude: [string], key: string } { exclude: ([string]) { "to" }, key: "alt=foo;key=k" }, struct { exclude: [string], key: string } { exclude: ([string]) { "alt", "to" }, key: "key=k" }, struct { exclude: [string], key: string } { exclude: ([string]) { "alt", "to", "key" }, key: "" } }

export function test_attr_key(t: &testing::T) {
    let v = reflect::value_of(&test_struct)
    for (i, tt) in key_tests {
        let key_1 = attr_key(v, tt.exclude...)
        if key_1 != tt.key {
            t.errorf("%d: found %q, want %q", i, key_1, tt.key)
        }
    }
}

export function test_key(t: &testing::T) {
    for (i, tt) in key_tests {
        let key_1 = key(&test_struct, tt.exclude...)
        if key_1 != tt.key {
            t.errorf("%d: found %q, want %q", i, key_1, tt.key)
        }
    }
}

function test_enclosing_1(t: &testing::T, x: &LDML, name: string) {
    let eq = function(a: Elem, mutable b: Elem, mutable i: integer) {
        while i > 0 {
            b = b.enclosing()
            i -= 1
        }
        if a != b {
            t.errorf("%s: found path %q, want %q", name, get_path(a), get_path(b))
        }
    }
    eq(x, x, 0)
    eq(x, x.identity, 1)
    eq(x, x.dates.calendars, 2)
    eq(x, x.dates.calendars.calendar[0], 3)
    eq(x, x.dates.calendars.calendar[1], 3)
    eq(x, x.dates.calendars.calendar[1].months, 4)
}

export function test_enclosing(t: &testing::T) {
    test_enclosing_1(t, data().raw_ldml("de"), "enclosing-raw")
    let (de, _) = data().ldml("de")
    test_enclosing_1(t, de, "enclosing")
}

export function test_deep_copy(t: &testing::T) {
    let eq = function(have: string, want: string) {
        if have != want {
            t.errorf("found %q; want %q", have, want)
        }
    }
    let (x, _) = data().ldml("de")
    let vc = deep_copy(reflect::value_of(x))
    let c = assert_as<&LDML>(vc.interface())
    link_enclosing(nil, c)
    if x == c {
        t.errorf("did not copy")
    }
    eq(c.name, "ldml")
    eq(c.dates.name, "dates")
    test_enclosing_1(t, c, "deepCopy")
}

struct GetTest {
    loc: string,
    path: string,
    field: string,
    data: string,
    alt_data: string,
    typ: string,
    length: integer,
    missing: boolean,
}

const BUD_MON = "dates/calendars/calendar[@type='buddhist']/months/"
const CHN_MON = "dates/calendars/calendar[@type='chinese']/months/"
const GRE_MON = "dates/calendars/calendar[@type='gregorian']/months/"

function month_val(path: string, context: string, width: string, month: integer) -> string {
    const FORMAT = "%s/monthContext[@type='%s']/monthWidth[@type='%s']/month[@type='%d']"
    return fmt::sprintf(FORMAT, path, context, width, month)
}

let root_get_tests = ([GetTest]) { GetTest { loc: "root", path: "identity/language", typ: "root" }, GetTest { loc: "root", path: "characters/moreInformation", data: "?" }, GetTest { loc: "root", path: "characters", field: "exemplarCharacters", length: 3 }, GetTest { loc: "root", path: GRE_MON, field: "monthContext", length: 2 }, GetTest { loc: "root", path: GRE_MON + "monthContext[@type='format']/monthWidth[@type='narrow']", field: "month", length: 4 }, GetTest { loc: "root", path: GRE_MON + "monthContext[@type='stand-alone']/monthWidth[@type='wide']", field: "month", length: 4 }, GetTest { loc: "root", path: "characters/exemplarCharacters[@type='punctuation']", data: "[\\- ‐ – — … ' ‘ ‚ \" “ „ \\& #]" }, GetTest { loc: "root", path: "dates/calendars/calendar", typ: "gregorian" }, GetTest { loc: "root", path: BUD_MON, field: "monthContext", length: 2 }, GetTest { loc: "root", path: BUD_MON + "monthContext[@type='format']/monthWidth[@type='narrow']", field: "month", length: 4 }, GetTest { loc: "root", path: BUD_MON + "monthContext[@type='stand-alone']/monthWidth[@type='wide']", field: "month", length: 4 }, GetTest { loc: "root", path: month_val(GRE_MON, "format", "wide", 1), data: "11" }, GetTest { loc: "root", path: month_val(GRE_MON, "format", "narrow", 2), data: "2" }, GetTest { loc: "root", path: month_val(GRE_MON, "stand-alone", "wide", 3), data: "33" }, GetTest { loc: "root", path: month_val(GRE_MON, "stand-alone", "narrow", 4), data: "4" }, GetTest { loc: "root", path: month_val(BUD_MON, "format", "wide", 1), data: "11" }, GetTest { loc: "root", path: month_val(BUD_MON, "format", "narrow", 2), data: "2" }, GetTest { loc: "root", path: month_val(BUD_MON, "stand-alone", "wide", 3), data: "33" }, GetTest { loc: "root", path: month_val(BUD_MON, "stand-alone", "narrow", 4), data: "4" } }

// 19
let de_get_tests = ([GetTest]) { GetTest { loc: "de", path: "identity/language", typ: "de" }, GetTest { loc: "de", path: "posix", length: 2 }, GetTest { loc: "de", path: "characters", field: "exemplarCharacters", length: 4 }, GetTest { loc: "de", path: "characters/exemplarCharacters[@type='auxiliary']", data: "[á à ă]" }, GetTest { loc: "de", path: "identity/generation", missing: true }, GetTest { loc: "root", path: "dates/calendars/calendar", typ: "gregorian" }, GetTest { loc: "gsw", path: "posix", field: "messages", length: 1 }, GetTest { loc: "gsw", path: "posix/messages/yesstr", data: "yes:y" } }

// 27(greMon) - 52(budMon) - 77(chnMon)
function cal_get_tests(s: string) -> [GetTest] {
    let mutable tests = ([GetTest]) { GetTest { loc: "de", path: s, length: 2 }, GetTest { loc: "de", path: s + "monthContext[@type='format']/monthWidth[@type='wide']", field: "month", length: 5 }, GetTest { loc: "de", path: month_val(s, "format", "wide", 1), data: "11" }, GetTest { loc: "de", path: month_val(s, "format", "wide", 2), data: "22" }, GetTest { loc: "de", path: month_val(s, "format", "wide", 3), data: "Maerz", alt_data: "bbb" }, GetTest { loc: "de", path: month_val(s, "format", "wide", 4), data: "April" }, GetTest { loc: "de", path: month_val(s, "format", "wide", 5), data: "Mai" }, GetTest { loc: "de", path: s + "monthContext[@type='format']/monthWidth[@type='narrow']", field: "month", length: 5 }, GetTest { loc: "de", path: month_val(s, "format", "narrow", 1), data: "1" }, GetTest { loc: "de", path: month_val(s, "format", "narrow", 2), data: "2" }, GetTest { loc: "de", path: month_val(s, "format", "narrow", 3), data: "M", alt_data: "BBB" }, GetTest { loc: "de", path: month_val(s, "format", "narrow", 4), data: "A" }, GetTest { loc: "de", path: month_val(s, "format", "narrow", 5), data: "m" }, GetTest { loc: "de", path: s + "monthContext[@type='stand-alone']/monthWidth[@type='wide']", field: "month", length: 5 }, GetTest { loc: "de", path: month_val(s, "stand-alone", "wide", 1), data: "11" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "wide", 2), data: "22" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "wide", 3), data: "Maerz", alt_data: "bbb" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "wide", 4), data: "april" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "wide", 5), data: "mai" }, GetTest { loc: "de", path: s + "monthContext[@type='stand-alone']/monthWidth[@type='narrow']", field: "month", length: 5 }, GetTest { loc: "de", path: month_val(s, "stand-alone", "narrow", 1), data: "1" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "narrow", 2), data: "2" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "narrow", 3), data: "m" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "narrow", 4), data: "4" }, GetTest { loc: "de", path: month_val(s, "stand-alone", "narrow", 5), data: "m" } }
    if s == BUD_MON {
        for (i, t) in tests {
            if t.alt_data != "" {
                tests[i].data = t.alt_data
            }
        }
    }
    return tests
}

let get_tests = root_get_tests.extend(de_get_tests.extend(cal_get_tests(GRE_MON).extend(cal_get_tests(BUD_MON).extend(cal_get_tests(CHN_MON)))))

export function test_path(t: &testing::T) {
    let d = data()
    for (i, tt) in get_tests {
        let (x, _) = d.ldml(tt.loc)
        let (e, err) = walk_x_path(x, tt.path)
        if err != nil {
            if not tt.missing {
                t.errorf("%d:error: %v %v", i, err, tt.missing)
            }
            continue
        }
        if tt.missing {
            t.errorf("%d: missing is %v; want %v", i, e == nil, tt.missing)
            continue
        }
        if (tt.data != "") and (e.get_common().data() != tt.data) {
            t.errorf("%d: data is %v; want %v", i, e.get_common().data(), tt.data)
            continue
        }
        if (tt.typ != "") and (e.get_common().type != tt.typ) {
            t.errorf("%d: type is %v; want %v", i, e.get_common().type, tt.typ)
            continue
        }
        if tt.field != "" {
            let (slice, _) = find_field(reflect::value_of(e), tt.field)
            if slice.len() != tt.length {
                t.errorf("%d: length is %v; want %v", i, slice.len(), tt.length)
                continue
            }
        }
    }
}

export function test_get(t: &testing::T) {
    let d = data()
    for (i, tt) in get_tests {
        let (x, _) = d.ldml(tt.loc)
        let (e, err) = get(x, tt.path)
        if err != nil {
            if not tt.missing {
                t.errorf("%d:error: %v %v", i, err, tt.missing)
            }
            continue
        }
        if tt.missing {
            t.errorf("%d: missing is %v; want %v", i, e == nil, tt.missing)
            continue
        }
        if (tt.data != "") and (e.get_common().data() != tt.data) {
            t.errorf("%d: data is %v; want %v", i, e.get_common().data(), tt.data)
            continue
        }
        if (tt.typ != "") and (e.get_common().type != tt.typ) {
            t.errorf("%d: type is %v; want %v", i, e.get_common().type, tt.typ)
            continue
        }
        if tt.field != "" {
            let (slice, _) = find_field(reflect::value_of(e), tt.field)
            if slice.len() != tt.length {
                t.errorf("%d: length is %v; want %v", i, slice.len(), tt.length)
                continue
            }
        }
    }
}
