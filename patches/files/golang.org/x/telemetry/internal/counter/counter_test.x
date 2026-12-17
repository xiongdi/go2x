// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module counter

import bytes
import encoding.hex
import fmt
import log
import os
import path.filepath
import reflect
import runtime
import strings
import sync
import testing
import time
import "golang.org/x/telemetry/internal/telemetry"
import "golang.org/x/telemetry/internal/testenv"

export function test_basic(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    let c = f.new("gophers")
    c.add(9)
    f.rotate()
    if f.err != nil {
        t.fatal(f.err)
    }
    let current = f.current.load()
    if current == nil {
        t.fatal("no mapped file")
    }
    c.add(0x90)
    let name = current.f.name()
    t.logf("wrote %s:\n%s", name, hex_dump(current.mapping.data))
    let (data, mutable err) = os::read_file(name)
    if err != nil {
        t.fatal(err)
    }
    let (pf, _tmp) = parse(name, data)
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let want = ({string: uint64}) { "gophers": 0x99 }
    if not reflect::deep_equal(pf.count, want) {
        t.errorf("pf.Count = %v, want %v", pf.count, want)
    }
}

export function test_missing_local_dir(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    let err = os::remove_all(telemetry::default.local_dir())
    if err != nil {
        t.fatal(err)
    }
    test_basic(t)
}

export function test_parallel(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    let c = f.new("manygophers")
    let wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(100)
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                c.inc()
                wg.done()
            }() }
            i += 1
        }
    }
    wg.wait()
    f.rotate()
    if f.err != nil {
        t.fatal(f.err)
    }
    let current = f.current.load()
    if current == nil {
        t.fatal("no mapped file")
    }
    let name = current.f.name()
    t.logf("wrote %s:\n%s", name, hex_dump(current.mapping.data))
    let (data, mutable err) = os::read_file(name)
    if err != nil {
        t.fatal(err)
    }
    let (pf, _tmp) = parse(name, data)
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let want = ({string: uint64}) { "manygophers": 100 }
    if not reflect::deep_equal(pf.count, want) {
        t.errorf("pf.Count = %v, want %v", pf.count, want)
    }
}

// close ensures that the given mapped file is closed. On Windows, this is
// necessary prior to test cleanup.
// TODO(rfindley): rename.
function close(f: &File_1) {
    let mf = f.current.load()
    if mf == nil {
        return
    }
    mf.close()
}

export function test_large(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    f.rotate()
    {
        let mutable i = (0 as int64)
        while i < 10000 {
            let c = f.new(fmt::sprint("gophers", i))
            c.add((i * i) + 1)
            i += 1
        }
    }
    {
        let mutable i_1 = (0 as int64)
        while i_1 < 10000 {
            let c_1 = f.new(fmt::sprint("gophers", i_1))
            c_1.add(i_1 / 2)
            i_1 += 1
        }
    }
    let current = f.current.load()
    if current == nil {
        t.fatal("no mapped file")
    }
    let name = current.f.name()
    let (data, mutable err) = os::read_file(name)
    if err != nil {
        t.fatal(err)
    }
    let (pf, _tmp) = parse(name, data)
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let mutable errcnt: integer = 0
    {
        let mutable i_2 = (0 as uint64)
        while i_2 < 10000 {
            let key = fmt::sprint("gophers", i_2)
            let want = 1 + (i_2 * i_2) + (i_2 / 2)
            {
                let n = pf.count[key]
                if n != want {
                    t.errorf("Count[%s] = %d, want %d", key, n, want)
                    errcnt += 1
                    if errcnt > 5 {
                        return
                    }
                }
            }
            i_2 += 1
        }
    }
}

export function test_corruption_truncation(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    if runtime::GOOS == "windows" {
        t.skip("windows does not permit truncating a file that is mapped")
    }
    defer function(crash: boolean) {
        crash_on_bugs = crash
    }(crash_on_bugs)
    crash_on_bugs = false
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    f.rotate1()
    const NUM_COUNTERS = 1000
    {
        let mutable i = (0 as int64)
        while i < NUM_COUNTERS {
            f.new(fmt::sprint("gophers", i)).inc()
            i += 1
        }
    }
    let current = f.current.load()
    if current == nil {
        t.fatal("no mapped file")
    }
    {
        let err = current.f.truncate(MIN_FILE_LEN)
        if err != nil {
            t.fatalf("truncating %q: %v", current.f.name(), err)
        }
    }
    let f2: File_1 = File_1 {}
    defer close(&f2)
    f2.rotate1()
    {
        let mutable i_1 = (0 as int64)
        while i_1 < NUM_COUNTERS {
            f2.new(fmt::sprint("gophers", i_1)).inc()
            i_1 += 1
        }
    }
}

export function test_repeated_new(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    f.rotate()
    f.new("gophers")
    let c1ptr = f.lookup("gophers")
    f.new("gophers")
    let c2ptr = f.lookup("gophers")
    if c1ptr != c2ptr {
        t.errorf("c1ptr = %p, c2ptr = %p, want same", c1ptr, c2ptr)
    }
}

function hex_dump(data: [byte]) -> string {
    let mutable lines = strings::split_after(hex::dump(data), "\n")
    let mutable keep: [string] = nil
    while lines.length() > 0 {
        let line = lines[0]
        keep = keep.appending(line)
        lines = lines[1..]
        const ALL_ZEROS = "00 00 00 00 00 00 00 00  00 00 00 00 00 00 00 00"
        if strings::contains(line, ALL_ZEROS) {
            let mutable i = 0
            while (i < lines.length()) and strings::contains(lines[i], ALL_ZEROS) {
                i += 1
            }
            if i > 2 {
                keep = keep.appending_all(["*\n", lines[i - 1]])
                lines = lines[i..]
            }
        }
    }
    return strings::join(keep, "")
}

export function test_new_file(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let now = counter_time().utc()
    let (year, month, day) = now.date()
    let test_start_time = time::date(year, month, day, 0, 0, 0, 0, time::utc)
    {
        let mutable i = 0
        while i < 20 {
            let f: File_1 = File_1 {}
            let c = f.new("gophers")
            let (mutable fi, mutable err) = os::read_dir(telemetry::default.local_dir())
            if err != nil {
                t.fatal(err)
            }
            if fi.length() != 0 {
                t.fatalf("len(fi) = %d, want 0", fi.length())
            }
            c.add(9)
            (fi, err) = os::read_dir(telemetry::default.local_dir())
            if err != nil {
                close(&f)
                t.fatal(err)
            }
            if fi.length() != 0 {
                close(&f)
                t.fatalf("len(fi) = %d, want 0", fi.length())
            }
            f.rotate()
            (fi, _) = os::read_dir(telemetry::default.local_dir())
            if fi.length() != 2 {
                close(&f)
                t.fatalf("len(fi) = %d, want 2", fi.length())
            }
            let mutable count_file: string = ""
            let mutable weekends_file: string = ""
            for f_1 in fi {
                when f_1.name() is {
                    "weekends" => {
                        weekends_file = f_1.name()
                        let (mutable buf, mutable err_1) = os::read_file(filepath::join(telemetry::default.local_dir(), weekends_file))
                        if err_1 != nil {
                            t.fatal(err_1)
                        }
                        buf = bytes::trim_space(buf)
                        if (buf.length() == 0) or (buf[0] < '0') or (buf[0] >= '7') {
                            t.errorf("weekends file has bad data: %q", buf)
                        }
                    }
                    _ => {
                        count_file = f_1.name()
                    }
                }
            }
            let (mutable buf_1, _tmp) = os::read_file(filepath::join(telemetry::default.local_dir(), count_file))
            err = _tmp
            if err != nil {
                close(&f)
                t.fatal(err)
            }
            let (cf, _tmp_1) = parse(count_file, buf_1)
            err = _tmp_1
            if err != nil {
                close(&f)
                t.fatal(err)
            }
            let (time_end, _tmp_2) = time::parse(time::RFC3339, cf.meta["TimeEnd"])
            err = _tmp_2
            if err != nil {
                close(&f)
                t.fatal(err)
            }
            let days = (time_end.sub(test_start_time)) / (24 * time::HOUR)
            if (days <= 0) or (days > 7) {
                let (time_begin, _) = time::parse(time::RFC3339, cf.meta["TimeBegin"])
                t.logf("testStartTime: %v file: %v TimeBegin: %v TimeEnd: %v", test_start_time, fi[0].name(), time_begin, time_end)
                t.errorf("%d: days = %d, want 7 < days <= 14", i, days)
            }
            close(&f)
            os::remove(filepath::join(telemetry::default.local_dir(), count_file))
            os::remove(filepath::join(telemetry::default.local_dir(), weekends_file))
            i += 1
        }
    }
}

export function test_weekends(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    setup(t)
    {
        let mutable i = 0
        while i < 7 {
            counter_time = future(i)
            for (index, _) in "0123456" {
                os::write_file(filepath::join(telemetry::default.local_dir(), "weekends"), ([byte]) { ((index + '0') as byte) }, 0666)
                let f: File_1 = File_1 {}
                let c = f.new("gophers")
                c.add(7)
                f.rotate1()
                let (fis, err) = os::read_dir(telemetry::default.local_dir())
                if err != nil {
                    t.fatal(err)
                }
                let mutable weekends = ((-1) as time::Weekday)
                let mutable begins: time::Time = time::Time {}
                let mutable ends: time::Time = time::Time {}
                for fi in fis {
                    if fi.name() == "weekends" {
                        let (mutable buf, _) = os::read_file(filepath::join(telemetry::default.local_dir(), fi.name()))
                        buf = bytes::trim_space(buf)
                        weekends = ((buf[0] - '0') as time::Weekday)
                    } else if strings::has_suffix(fi.name(), ".count") {
                        let (mutable buf_1, _) = os::read_file(filepath::join(telemetry::default.local_dir(), fi.name()))
                        let (parsed, _) = parse(fi.name(), buf_1)
                        (begins, _) = time::parse(time::RFC3339, parsed.meta["TimeBegin"])
                        (ends, _) = time::parse(time::RFC3339, parsed.meta["TimeEnd"])
                    }
                }
                if weekends < 0 {
                    for f_1 in fis {
                        t.errorf("in %s, weekends is %d", f_1.name(), weekends)
                    }
                    continue
                }
                let delta = ((ends.sub(begins) / (24 * time::HOUR)) as integer)
                let more = 0
                if (delta <= (0 + more)) or (delta > (7 + more)) {
                    t.errorf("delta %d, expected %d<delta<=%d", delta, more, more + 7)
                }
                if weekends != ends.weekday() {
                    t.errorf("weekends %s unexpecteledy not end day %s", weekends, ends.weekday())
                }
                close(&f)
                for f_2 in fis {
                    os::remove(filepath::join(telemetry::default.local_dir(), f_2.name()))
                }
            }
            i += 1
        }
    }
}

function future(days: integer) -> () -> time::Time {
    return function() -> time::Time {
        return time::now().utc().add_date(0, 0, days)
    }
}

export function test_stack(t: &testing::T) {
    testenv::skip_if_unsupported_platform(t)
    t.logf("GOOS %s GOARCH %s", runtime::GOOS, runtime::GOARCH)
    setup(t)
    let f: File_1 = File_1 {}
    defer close(&f)
    f.rotate()
    let c = f.new_stack("foo", 5)
    c.inc()
    c.inc()
    let names = c.names()
    if names.length() != 2 {
        t.fatalf("got %d names, want 2", names.length())
    }
    let n0 = strings::split(names[0], "\n")
    let n1 = strings::split(names[1], "\n")
    if (n0.length() != 4) or (n1.length() != 4) {
        t.errorf("got %d and %d lines, want 4 (%q,%q)", n0.length(), n1.length(), n0, n1)
    }
    {
        let mutable i = 0
        while (i < 4) and (i < n0.length()) and (i < n1.length()) {
            if i == 1 {
                i += 1
                continue
            }
            if n0[i] != n1[i] {
                t.errorf("line %d differs:\n%s\n%s", i, n0[i], n1[i])
            }
            i += 1
        }
    }
    let (mp, mutable err) = read_stack(c)
    if mp.length() != 2 {
        t.errorf("ReadStack returned %d values, expected 2", mp.length())
    }
    for (k, v) in mp {
        if v != 1 {
            t.errorf("got %d for %q, expected 1", v, k)
        }
    }
    let mutable oldnames = ({string: boolean})::new()
    for nm in names {
        oldnames[nm] = true
    }
    {
        let mutable i_1 = 0
        while i_1 < 2 {
            fn(t, 4, c)
            i_1 += 1
        }
    }
    let mutable newnames = ({string: boolean})::new()
    for nm_1 in c.names() {
        if not oldnames[nm_1] {
            newnames[nm_1] = true
        }
    }
    if newnames.length() != 5 {
        t.errorf("got %d new names, want 5", newnames.length())
    }
    for (k_1, _) in newnames {
        if not strings::contains(k_1, "\"") {
            t.errorf("new name %q does not contain \"", k_1)
        }
    }
    for ct in c.counters() {
        if ct == nil {
            t.fatal("nil counter")
        }
        let (_, mutable err_1) = read(ct)
        if err_1 != nil {
            t.errorf("failed to read known counter %v", err_1)
        }
        if ct.ptr.count == nil {
            t.errorf("%q has nil ptr.count", ct.name())
            continue
        }
        if oldnames[ct.name()] and (ct.ptr.count.load() != 1) {
            t.errorf("old name %q has count %d, want 1", ct.name(), ct.ptr.count.load())
        }
        if newnames[ct.name()] and (ct.ptr.count.load() != 2) {
            t.errorf("new name %q has count %d, want 2", ct.name(), ct.ptr.count.load())
        }
    }
    let current = f.current.load()
    if current == nil {
        t.fatal("no mapped file")
    }
    let data = current.mapping.data
    let fname = "2023-01-01.v1.count"
    let (the_file, _tmp) = parse(fname, data)
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let known = ({string: boolean}) { "foo": true, "golang.org/x/telemetry/internal/counter.fn": true, "golang.org/x/telemetry/internal/counter.test_stack": true, "runtime.goexit": true, "testing.tRunner": true }
    let counts = the_file.count
    for (k_2, _) in counts {
        let ll = strings::split(k_2, "\n")
        for line in ll {
            let ix = strings::last_index(line, ":")
            if ix < 0 {
                continue
            }
            line = line[..<ix]
            if not known[line] {
                t.errorf("unexpected line %q", line)
            }
        }
    }
}

// fn calls itself n times recursively while incrementing the stack counter.
function fn(t: &testing::T, n: integer, c: &StackCounter) {
    c.inc()
    if n > 0 {
        fn(t, n - 1, c)
    }
}

function setup(t: &testing::T) {
    log::set_flags(log::LSHORTFILE)
    telemetry::default = telemetry::new_dir(t.temp_dir())
    os::mkdir_all(telemetry::default.local_dir(), 0777)
    os::mkdir_all(telemetry::default.upload_dir(), 0777)
    t.cleanup(function() {
        counter_time = function() -> time::Time {
            return time::now().utc()
        }
    })
}

export function (f: &File_1).new(name: string) -> &Counter {
    return &Counter { name_field: name, file: f }
}

export function (f: &File_1).new_stack(name: string, depth: integer) -> &StackCounter {
    return &StackCounter { name: name, depth: depth, file: f }
}
