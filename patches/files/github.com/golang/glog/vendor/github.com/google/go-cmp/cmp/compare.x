// Copyright 2017, The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Package cmp determines equality of values.
//
// This package is intended to be a more powerful and safer alternative to
// [reflect.DeepEqual] for comparing whether two values are semantically equal.
// It is intended to only be used in tests, as performance is not a goal and
// it may panic if it cannot compare the values. Its propensity towards
// panicking means that its unsuitable for production environments where a
// spurious panic may be fatal.
//
// The primary features of cmp are:
//
//   - When the default behavior of equality does not suit the test's needs,
//     custom equality functions can override the equality operation.
//     For example, an equality function may report floats as equal so long as
//     they are within some tolerance of each other.
//
//   - Types with an Equal method (e.g., [time.Time.Equal]) may use that method
//     to determine equality. This allows package authors to determine
//     the equality operation for the types that they define.
//
//   - If no custom equality functions are used and no Equal method is defined,
//     equality is determined by recursively comparing the primitive kinds on
//     both values, much like [reflect.DeepEqual]. Unlike [reflect.DeepEqual],
//     unexported fields are not compared by default; they result in panics
//     unless suppressed by using an [Ignore] option
//     (see [github.com/google/go-cmp/cmp/cmpopts.IgnoreUnexported])
//     or explicitly compared using the [Exporter] option.

module cmp

import fmt
import reflect
import strings
import "github.com/google/go-cmp/cmp/internal/diff" as diff_pkg
import "github.com/google/go-cmp/cmp/internal/function" as function_val
import "github.com/google/go-cmp/cmp/internal/value"

// Equal reports whether x and y are equal by recursively applying the
// following rules in the given order to x and y and all of their sub-values:
//
//   - Let S be the set of all [Ignore], [Transformer], and [Comparer] options that
//     remain after applying all path filters, value filters, and type filters.
//     If at least one [Ignore] exists in S, then the comparison is ignored.
//     If the number of [Transformer] and [Comparer] options in S is non-zero,
//     then Equal panics because it is ambiguous which option to use.
//     If S contains a single [Transformer], then use that to transform
//     the current values and recursively call Equal on the output values.
//     If S contains a single [Comparer], then use that to compare the current values.
//     Otherwise, evaluation proceeds to the next rule.
//
//   - If the values have an Equal method of the form "(T) Equal(T) bool" or
//     "(T) Equal(I) bool" where T is assignable to I, then use the result of
//     x.Equal(y) even if x or y is nil. Otherwise, no such method exists and
//     evaluation proceeds to the next rule.
//
//   - Lastly, try to compare x and y based on their basic kinds.
//     Simple kinds like booleans, integers, floats, complex numbers, strings,
//     and channels are compared using the equivalent of the == operator in Go.
//     Functions are only equal if they are both nil, otherwise they are unequal.
//
// Structs are equal if recursively calling Equal on all fields report equal.
// If a struct contains unexported fields, Equal panics unless an [Ignore] option
// (e.g., [github.com/google/go-cmp/cmp/cmpopts.IgnoreUnexported]) ignores that field
// or the [Exporter] option explicitly permits comparing the unexported field.
//
// Slices are equal if they are both nil or both non-nil, where recursively
// calling Equal on all non-ignored slice or array elements report equal.
// Empty non-nil slices and nil slices are not equal; to equate empty slices,
// consider using [github.com/google/go-cmp/cmp/cmpopts.EquateEmpty].
//
// Maps are equal if they are both nil or both non-nil, where recursively
// calling Equal on all non-ignored map entries report equal.
// Map keys are equal according to the == operator.
// To use custom comparisons for map keys, consider using
// [github.com/google/go-cmp/cmp/cmpopts.SortMaps].
// Empty non-nil maps and nil maps are not equal; to equate empty maps,
// consider using [github.com/google/go-cmp/cmp/cmpopts.EquateEmpty].
//
// Pointers and interfaces are equal if they are both nil or both non-nil,
// where they have the same underlying concrete type and recursively
// calling Equal on the underlying values reports equal.
//
// Before recursing into a pointer, slice element, or map, the current path
// is checked to detect whether the address has already been visited.
// If there is a cycle, then the pointed at values are considered equal
// only if both addresses were previously visited in the same path step.
export function equal(x: any, y: any, opts: [Option]...) -> boolean {
    let s = new_state(opts)
    s.compare_any(root_step(x, y))
    return s.result.equal()
}

// Diff returns a human-readable report of the differences between two values:
// y - x. It returns an empty string if and only if Equal returns true for the
// same input values and options.
//
// The output is displayed as a literal in pseudo-Go syntax.
// At the start of each line, a "-" prefix indicates an element removed from x,
// a "+" prefix to indicates an element added from y, and the lack of a prefix
// indicates an element common to both x and y. If possible, the output
// uses fmt.Stringer.String or error.Error methods to produce more humanly
// readable outputs. In such cases, the string is prefixed with either an
// 's' or 'e' character, respectively, to indicate that the method was called.
//
// Do not depend on this output being stable. If you need the ability to
// programmatically interpret the difference, consider using a custom Reporter.
export function diff(x: any, y: any, opts: [Option]...) -> string {
    let mutable s = new_state(opts)
    if s.reporters.length() == 0 {
        s.compare_any(root_step(x, y))
        if s.result.equal() {
            return ""
        }
        s.result = diff_pkg::Result {}
    }
    let r = &DefaultReporter {}
    s.reporters = s.reporters.appending(Reporter { ReporterIface: r })
    s.compare_any(root_step(x, y))
    let d = r.string()
    if (d == "") != s.result.equal() {
        panic("inconsistent difference and equality results")
    }
    return d
}

// rootStep constructs the first path step. If x and y have differing types,
// then they are stored within an empty interface type.
function root_step(x: any, y: any) -> PathStep {
    let mutable vx = reflect::value_of(x)
    let mutable vy = reflect::value_of(y)
    let mutable t: reflect::Type = nil
    if not vx.is_valid() or not vy.is_valid() or (vx.type() != vy.type()) {
        t = any_type
        if vx.is_valid() {
            let vvx = reflect::new(t).elem()
            vvx.set(vx)
            vx = vvx
        }
        if vy.is_valid() {
            let vvy = reflect::new(t).elem()
            vvy.set(vy)
            vy = vvy
        }
    } else {
        t = vx.type()
    }
    return &PathStep_1 { typ: t, vx: vx, vy: vy }
}

struct State {
    result: diff_pkg::Result,
    cur_path: Path,
    cur_ptrs: PointerPath,
    reporters: [Reporter],
    rec_checker: RecChecker,
    dyn_checker: DynChecker,
    exporters: [Exporter],
    opts: Options,
}

function new_state(opts: [Option]) -> &State {
    let s = &State { opts: Options { Validator {} } }
    s.cur_ptrs.init()
    s.process_option((opts as Options))
    return s
}

function (mutable s: &State).process_option(opt: Option) {
    when opt is {
        nil => {
        }
        Options as opt_1 => {
            for o in opt_1 {
                s.process_option(o)
            }
        }
        CoreOption as opt_1 => {
            interface Filtered {
                private function is_filtered() -> boolean
            }
            {
                let (fopt, ok) = try_as<Filtered>(opt_1)
                if ok and not fopt.is_filtered() {
                    panic(fmt::sprintf("cannot use an unfiltered option: %v", opt_1))
                }
            }
            s.opts = s.opts.appending(opt_1)
        }
        Exporter as opt_1 => {
            s.exporters = s.exporters.appending(opt_1)
        }
        Reporter as opt_1 => {
            s.reporters = s.reporters.appending(opt_1)
        }
        _ => {
            let opt_1 = opt
            panic(fmt::sprintf("unknown option %T", opt_1))
        }
    }
}

// statelessCompare compares two values and returns the result.
// This function is stateless in that it does not alter the current result,
// or output to any registered reporters.
function (mutable s: &State).stateless_compare(step: PathStep) -> diff_pkg::Result {
    let (old_result, old_reporters) = (s.result, s.reporters)
    s.result = diff_pkg::Result {}
    s.reporters = nil
    s.compare_any(step)
    let res = s.result
    (s.result, s.reporters) = (old_result, old_reporters)
    return res
}

function (s: &State).compare_any(step: PathStep) {
    s.cur_path.push_1(step)
    defer s.cur_path.pop_1()
    for r in s.reporters {
        r.push_step(step)
        defer r.pop_step()
    }
    s.rec_checker.check(s.cur_path)
    let t = step.type()
    let (vx, vy) = step.values()
    {
        let (si, ok) = try_as<SliceIndex>(step)
        if ok and si.is_slice and vx.is_valid() and vy.is_valid() {
            let (px, py) = (vx.addr(), vy.addr())
            {
                let (eq, visited) = s.cur_ptrs.push(px, py)
                if visited {
                    s.report_1(eq, REPORT_BY_CYCLE)
                    return
                }
            }
            defer s.cur_ptrs.pop(px, py)
        }
    }
    if s.try_options(t, vx, vy) {
        return
    }
    if s.try_method(t, vx, vy) {
        return
    }
    when t.kind() is {
        reflect::BOOL => {
            s.report_1(vx.bool() == vy.bool(), 0)
        }
        reflect::INT | reflect::INT8 | reflect::INT16 | reflect::INT32 | reflect::INT64 => {
            s.report_1(vx.int() == vy.int(), 0)
        }
        reflect::UINT | reflect::UINT8 | reflect::UINT16 | reflect::UINT32 | reflect::UINT64 | reflect::UINTPTR => {
            s.report_1(vx.uint() == vy.uint(), 0)
        }
        reflect::FLOAT32 | reflect::FLOAT64 => {
            s.report_1(vx.float() == vy.float(), 0)
        }
        reflect::COMPLEX64 | reflect::COMPLEX128 => {
            s.report_1(vx.complex() == vy.complex(), 0)
        }
        reflect::STRING => {
            s.report_1(vx.string() == vy.string(), 0)
        }
        reflect::CHAN | reflect::UNSAFE_POINTER => {
            s.report_1(vx.pointer() == vy.pointer(), 0)
        }
        reflect::FUNC => {
            s.report_1(vx.is_nil() and vy.is_nil(), 0)
        }
        reflect::STRUCT => {
            s.compare_struct(t, vx, vy)
        }
        reflect::SLICE | reflect::ARRAY => {
            s.compare_slice(t, vx, vy)
        }
        reflect::MAP => {
            s.compare_map(t, vx, vy)
        }
        reflect::PTR => {
            s.compare_ptr(t, vx, vy)
        }
        reflect::INTERFACE => {
            s.compare_interface(t, vx, vy)
        }
        _ => {
            panic(fmt::sprintf("%v kind not handled", t.kind()))
        }
    }
}

function (s: &State).try_options(t: reflect::Type, vx: reflect::Value, vy: reflect::Value) -> boolean {
    {
        let opt = s.opts.filter(s, t, vx, vy)
        if opt != nil {
            opt.apply(s, vx, vy)
            return true
        }
    }
    return false
}

function (s: &State).try_method(t: reflect::Type, vx: reflect::Value, vy: reflect::Value) -> boolean {
    let (mutable m, mutable ok) = t.method_by_name("Equal")
    if not ok {
        (m, ok) = t.method_by_name("equal")
    }
    if not ok or not function_val::is_type(m.type, function_val::EQUAL_ASSIGNABLE) {
        return false
    }
    let eq = s.call_ttb_func(m.func, vx, vy)
    s.report_1(eq, REPORT_BY_METHOD)
    return true
}

function (s: &State).call_tr_func(f: reflect::Value, v: reflect::Value, mutable step: Transform) -> reflect::Value {
    if not s.dyn_checker.next() {
        return f.call(([reflect::Value]) { v })[0]
    }
    let c = Channel<reflect::Value>::new()
    concurrently { detect_races(c, f, v) }
    let got = c.receive()
    let want = f.call(([reflect::Value]) { v })[0]
    {
        (step.vx, step.vy) = (got, want)
        if not s.stateless_compare(step).equal() {
            {
                (step.vx, step.vy) = (want, want)
                if not s.stateless_compare(step).equal() {
                    return want
                }
            }
            panic(fmt::sprintf("non-deterministic function detected: %s", function_val::name_of(f)))
        }
    }
    return want
}

function (s: &State).call_ttb_func(f: reflect::Value, x: reflect::Value, y: reflect::Value) -> boolean {
    if not s.dyn_checker.next() {
        return f.call(([reflect::Value]) { x, y })[0].bool()
    }
    let c = Channel<reflect::Value>::new()
    concurrently { detect_races(c, f, y, x) }
    let got = c.receive()
    let want = f.call(([reflect::Value]) { x, y })[0].bool()
    if not got.is_valid() or (got.bool() != want) {
        panic(fmt::sprintf("non-deterministic or non-symmetric function detected: %s", function_val::name_of(f)))
    }
    return want
}

function detect_races(mutable c: Channel<reflect::Value>, f: reflect::Value, vs: [reflect::Value]...) {
    let mutable ret: reflect::Value = reflect::Value {}
    defer function() {
        recover()
        c.send(ret)
    }()
    ret = f.call(vs)[0]
}

function (s: &State).compare_struct(t: reflect::Type, vx: reflect::Value, vy: reflect::Value) {
    let mutable addr: boolean = false
    let mutable vax: reflect::Value = reflect::Value {}
    let mutable vay: reflect::Value = reflect::Value {}
    let mutable may_force: boolean = false
    let mutable may_force_init: boolean = false
    let mutable step = StructField { StructField_1: &StructField_1 {} }
    {
        let mutable i = 0
        while i < t.num_field() {
            step.typ = t.field(i).type
            step.vx = vx.field(i)
            step.vy = vy.field(i)
            step.StructField_1.name = t.field(i).name
            step.idx = i
            step.unexported = not is_exported(step.StructField_1.name)
            if step.unexported {
                if step.StructField_1.name == "_" {
                    i += 1
                    continue
                }
                if not vax.is_valid() or not vay.is_valid() {
                    addr = vx.can_addr() or vy.can_addr()
                    vax = make_addressable(vx)
                    vay = make_addressable(vy)
                }
                if not may_force_init {
                    for xf in s.exporters {
                        may_force = may_force or xf(t)
                    }
                    may_force_init = true
                }
                step.may_force = may_force
                step.paddr = addr
                step.pvx = vax
                step.pvy = vay
                step.field = t.field(i)
            }
            s.compare_any(step)
            i += 1
        }
    }
}

function (s: &State).compare_slice(t: reflect::Type, vx: reflect::Value, vy: reflect::Value) {
    let is_slice = t.kind() == reflect::SLICE
    if is_slice and (vx.is_nil() or vy.is_nil()) {
        s.report_1(vx.is_nil() and vy.is_nil(), 0)
        return
    }
    let mutable step = SliceIndex { SliceIndex_1: &SliceIndex_1 { PathStep_1: PathStep_1 { typ: t.elem() }, is_slice: is_slice } }
    let with_indexes = function(ix: integer, iy: integer) -> SliceIndex {
        if ix >= 0 {
            (step.vx, step.xkey) = (vx.index(ix), ix)
        } else {
            (step.vx, step.xkey) = (reflect::Value {}, -1)
        }
        if iy >= 0 {
            (step.vy, step.ykey) = (vy.index(iy), iy)
        } else {
            (step.vy, step.ykey) = (reflect::Value {}, -1)
        }
        return step
    }
    let mutable indexes_x: [integer] = nil
    let mutable indexes_y: [integer] = nil
    let mutable ignored_x: [boolean] = nil
    let mutable ignored_y: [boolean] = nil
    {
        let mutable ix_1 = 0
        while ix_1 < vx.len() {
            let ignored = s.stateless_compare(with_indexes(ix_1, -1)).num_diff == 0
            if not ignored {
                indexes_x = indexes_x.appending(ix_1)
            }
            ignored_x = ignored_x.appending(ignored)
            ix_1 += 1
        }
    }
    {
        let mutable iy_1 = 0
        while iy_1 < vy.len() {
            let ignored_1 = s.stateless_compare(with_indexes(-1, iy_1)).num_diff == 0
            if not ignored_1 {
                indexes_y = indexes_y.appending(iy_1)
            }
            ignored_y = ignored_y.appending(ignored_1)
            iy_1 += 1
        }
    }
    let mutable edits = diff_pkg::difference(indexes_x.length(), indexes_y.length(), function(ix_2: integer, iy_2: integer) -> diff_pkg::Result {
        return s.stateless_compare(with_indexes(indexes_x[ix_2], indexes_y[iy_2]))
    })
    let mutable ix_3: integer = 0
    let mutable iy_3: integer = 0
    while (ix_3 < vx.len()) or (iy_3 < vy.len()) {
        let mutable e: diff_pkg::EditType = 0
        when {
            ((ix_3 < ignored_x.length()) and ignored_x[ix_3]) => {
                e = diff_pkg::UNIQUE_X
            }
            ((iy_3 < ignored_y.length()) and ignored_y[iy_3]) => {
                e = diff_pkg::UNIQUE_Y
            }
            _ => {
                (e, edits) = (edits[0], edits[1..])
            }
        }
        when e is {
            diff_pkg::UNIQUE_X => {
                s.compare_any(with_indexes(ix_3, -1))
                ix_3 += 1
            }
            diff_pkg::UNIQUE_Y => {
                s.compare_any(with_indexes(-1, iy_3))
                iy_3 += 1
            }
            _ => {
                s.compare_any(with_indexes(ix_3, iy_3))
                ix_3 += 1
                iy_3 += 1
            }
        }
    }
}

function (s: &State).compare_map(t: reflect::Type, vx: reflect::Value, vy: reflect::Value) {
    if vx.is_nil() or vy.is_nil() {
        s.report_1(vx.is_nil() and vy.is_nil(), 0)
        return
    }
    {
        let (eq, visited) = s.cur_ptrs.push(vx, vy)
        if visited {
            s.report_1(eq, REPORT_BY_CYCLE)
            return
        }
    }
    defer s.cur_ptrs.pop(vx, vy)
    let mutable step = MapIndex { MapIndex_1: &MapIndex_1 { PathStep_1: PathStep_1 { typ: t.elem() } } }
    for k in value::sort_keys(vx.map_keys().extend(vy.map_keys())) {
        step.vx = vx.map_index(k)
        step.vy = vy.map_index(k)
        step.MapIndex_1.key = k
        if not step.vx.is_valid() and not step.vy.is_valid() {
            const HELP = "consider providing a Comparer to compare the map"
            panic(fmt::sprintf("%#v has map key with NaNs\n%s", s.cur_path, HELP))
        }
        s.compare_any(step)
    }
}

function (s: &State).compare_ptr(t: reflect::Type, mutable vx: reflect::Value, mutable vy: reflect::Value) {
    if vx.is_nil() or vy.is_nil() {
        s.report_1(vx.is_nil() and vy.is_nil(), 0)
        return
    }
    {
        let (eq, visited) = s.cur_ptrs.push(vx, vy)
        if visited {
            s.report_1(eq, REPORT_BY_CYCLE)
            return
        }
    }
    defer s.cur_ptrs.pop(vx, vy)
    (vx, vy) = (vx.elem(), vy.elem())
    s.compare_any(Indirect { Indirect_1: &Indirect_1 { PathStep_1: PathStep_1 { typ: t.elem(), vx: vx, vy: vy } } })
}

function (s: &State).compare_interface(t: reflect::Type, mutable vx: reflect::Value, mutable vy: reflect::Value) {
    if vx.is_nil() or vy.is_nil() {
        s.report_1(vx.is_nil() and vy.is_nil(), 0)
        return
    }
    (vx, vy) = (vx.elem(), vy.elem())
    if vx.type() != vy.type() {
        s.report_1(false, 0)
        return
    }
    s.compare_any(TypeAssertion { TypeAssertion_1: &TypeAssertion_1 { PathStep_1: PathStep_1 { typ: vx.type(), vx: vx, vy: vy } } })
}

function (mutable s: &State).report_1(eq: boolean, mutable rf: ResultFlags) {
    if (rf & REPORT_BY_IGNORE) == 0 {
        if eq {
            s.result.num_same += 1
            rf |= REPORT_EQUAL
        } else {
            s.result.num_diff += 1
            rf |= REPORT_UNEQUAL
        }
    }
    for r in s.reporters {
        r.report(Result { flags: rf })
    }
}

// recChecker tracks the state needed to periodically perform checks that
// user provided transformers are not stuck in an infinitely recursive cycle.
struct RecChecker {
    next: integer,
}

// Check scans the Path for any recursive transformers and panics when any
// recursive transformers are detected. Note that the presence of a
// recursive Transformer does not necessarily imply an infinite cycle.
// As such, this check only activates after some minimal number of path steps.
export function (mutable rc: &RecChecker).check(p: Path) {
    const MIN_LEN = 1 << 16
    if rc.next == 0 {
        rc.next = MIN_LEN
    }
    if p.length() < rc.next {
        return
    }
    rc.next <<= 1
    let mutable ss: [string] = nil
    let mutable m = ({Option: integer})::new()
    for ps in p {
        {
            let (t, ok) = try_as<Transform>(ps)
            if ok {
                let t_1 = t.option()
                if m[t_1] == 1 {
                    let tf = assert_as<&Transformer>(t_1).fnc.type()
                    ss = ss.appending(fmt::sprintf("%v: %v => %v", t_1, tf.in(0), tf.out(0)))
                }
                m[t_1] += 1
            }
        }
    }
    if ss.length() > 0 {
        const WARNING = "recursive set of Transformers detected"
        const HELP = "consider using cmpopts.AcyclicTransformer"
        let set = strings::join(ss, "\n\t")
        panic(fmt::sprintf("%s:\n\t%s\n%s", WARNING, set, HELP))
    }
}

// dynChecker tracks the state needed to periodically perform checks that
// user provided functions are symmetric and deterministic.
// The zero value is safe for immediate use.
struct DynChecker {
    curr: integer,
    next_field: integer,
}

// Next increments the state and reports whether a check should be performed.
//
// Checks occur every Nth function call, where N is a triangular number:
//
//	0 1 3 6 10 15 21 28 36 45 55 66 78 91 105 120 136 153 171 190 ...
//
// See https://en.wikipedia.org/wiki/Triangular_number
//
// This sequence ensures that the cost of checks drops significantly as
// the number of functions calls grows larger.
export function (mutable dc: &DynChecker).next() -> boolean {
    let ok = dc.curr == dc.next_field
    if ok {
        dc.curr = 0
        dc.next_field += 1
    }
    dc.curr += 1
    return ok
}

// makeAddressable returns a value that is always addressable.
// It returns the input verbatim if it is already addressable,
// otherwise it creates a new value and returns an addressable copy.
function make_addressable(v: reflect::Value) -> reflect::Value {
    if v.can_addr() {
        return v
    }
    let vc = reflect::new(v.type()).elem()
    vc.set(v)
    return vc
}
