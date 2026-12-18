// Go support for leveled logs, analogous to https://github.com/google/glog.
//
// Copyright 2023 Google Inc. All Rights Reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

module glog

import bytes
import errors
import flag
import fmt
import path.filepath
import runtime
import strconv
import strings
import sync
import sync.atomic
import "github.com/golang/glog/internal/logsink"

// modulePat contains a filter for the -vmodule flag.
// It holds a verbosity level and a file pattern to match.
struct ModulePat {
    pattern: string,
    literal: boolean,
    full: boolean,
    level: Level,
}

// match reports whether the file matches the pattern. It uses a string
// comparison if the pattern contains no metacharacters.
function (m: &ModulePat).match(full: string, file: string) -> boolean {
    if m.literal {
        if m.full {
            return full == m.pattern
        }
        return file == m.pattern
    }
    if m.full {
        let (match, _) = filepath::match(m.pattern, full)
        return match
    }
    let (match_1, _) = filepath::match(m.pattern, file)
    return match_1
}

// isLiteral reports whether the pattern is a literal string, that is, has no metacharacters
// that require filepath.Match to be called to match the pattern.
function is_literal(pattern: string) -> boolean {
    return not strings::contains_any(pattern, "\\*?[]")
}

// isFull reports whether the pattern matches the full file path, that is,
// whether it contains /.
function is_full(pattern: string) -> boolean {
    return strings::contains_rune(pattern, '/') or strings::contains_rune(pattern, '\\')
}

// verboseFlags represents the setting of the -v and -vmodule flags.
struct VerboseFlags {
    module_level_cache: atomic::Value,
    mu: sync::Mutex,
    v: Level,
    module: [ModulePat],
    module_length: int32,
}

// String is part of the flag.Value interface.
export function (l: &Level).string() -> string {
    return strconv::format_int((assert_as<Level>(l.get()) as int64), 10)
}

// Get is part of the flag.Value interface.
export function (l: &Level).get() -> any {
    if l == &vflags.v {
        return (atomic::load_int32((l as (&int32))) as Level)
    }
    return *l
}

// Set is part of the flag.Value interface.
export function (l: &Level).set(value: string) -> Error {
    let (v_1, err) = strconv::atoi(value)
    if err != nil {
        return err
    }
    if l == &vflags.v {
        vflags.mu.lock()
        defer vflags.mu.unlock()
        vflags.module_level_cache.store((function() -> &sync::Map { let mutable v = sync::Map {}; return &v })())
        atomic::store_int32((l as (&int32)), (v_1 as int32))
        return nil
    }
    *l = (v_1 as Level)
    return nil
}

// vModuleFlag is the flag.Value for the --vmodule flag.
struct VModuleFlag {
    private &VerboseFlags,
}

export function (f: VModuleFlag).string() -> string {
    if f.VerboseFlags == nil {
        return ""
    }
    f.mu.lock()
    defer f.mu.unlock()
    let b: bytes::Buffer = bytes::Buffer {}
    for (i, f_1) in f.module {
        if i > 0 {
            b.write_rune(',')
        }
        fmt::fprintf(&b, "%s=%d", f_1.pattern, f_1.level)
    }
    return b.string()
}

// Get returns nil for this flag type since the struct is not exported.
export function (f: VModuleFlag).get() -> any {
    return nil
}

let err_vmodule_syntax = errors::new("syntax error: expect comma-separated list of filename=N")

// Syntax: -vmodule=recordio=2,foo/bar/baz=1,gfs*=3
export function (mutable f: VModuleFlag).set(value: string) -> Error {
    let mutable filter: [ModulePat] = nil
    for pat in strings::split(value, ",") {
        if pat.length() == 0 {
            continue
        }
        let pat_lev = strings::split(pat, "=")
        if (pat_lev.length() != 2) or (pat_lev[0].length() == 0) or (pat_lev[1].length() == 0) {
            return err_vmodule_syntax
        }
        let pattern = pat_lev[0]
        let (v_1, err) = strconv::atoi(pat_lev[1])
        if err != nil {
            return errors::new("syntax error: expect comma-separated list of filename=N")
        }
        filter = filter.appending(ModulePat { pattern: pattern, literal: is_literal(pattern), full: is_full(pattern), level: (v_1 as Level) })
    }
    f.mu.lock()
    defer f.mu.unlock()
    f.module = filter
    atomic::store_int32(((&f.module_length) as (&int32)), (f.module.length() as int32))
    f.module_level_cache.store((function() -> &sync::Map { let mutable v = sync::Map {}; return &v })())
    return nil
}

function (f: &VerboseFlags).level_for_pc(pc: uintptr) -> Level {
    {
        let (mutable level, ok) = assert_as<&sync::Map>(f.module_level_cache.load()).load(pc)
        if ok {
            return assert_as<Level>(level)
        }
    }
    f.mu.lock()
    defer f.mu.unlock()
    let mutable level_1 = (f.v as Level)
    let fn = runtime::func_for_pc(pc)
    let (mutable file, _) = fn.file_line(pc)
    file = strings::trim_suffix(file, ".x")
    file = strings::trim_suffix(file, ".go")
    file = filepath::from_slash(file)
    let full = file
    file = filepath::base(full)
    for filter in f.module {
        if filter.match(full, file) {
            level_1 = filter.level
            break
        }
    }
    assert_as<&sync::Map>(f.module_level_cache.load()).store(pc, level_1)
    return level_1
}

function (f: &VerboseFlags).enabled_1(caller_depth: integer, level: Level) -> boolean {
    if atomic::load_int32(&f.module_length) == 0 {
        return (atomic::load_int32(((&f.v) as (&int32))) as Level) >= level
    }
    let pcs = ([uintptr; 1])::zero()
    if runtime::callers(caller_depth + 2, pcs[..]) < 1 {
        return false
    }
    let (frame, _) = runtime::callers_frames(pcs[..]).next()
    return f.level_for_pc(frame.entry) >= level
}

// traceLocation represents an entry in the -log_backtrace_at flag.
struct TraceLocation {
    file: string,
    line: integer,
}

let err_trace_syntax = errors::new("syntax error: expect file.go:234")

function parse_trace_location(value: string) -> (TraceLocation, Error) {
    let fields = strings::split(value, ":")
    if fields.length() != 2 {
        return (TraceLocation {}, err_trace_syntax)
    }
    let (file, line_str) = (fields[0], fields[1])
    if not strings::contains(file, ".") {
        return (TraceLocation {}, err_trace_syntax)
    }
    let (line, err) = strconv::atoi(line_str)
    if err != nil {
        return (TraceLocation {}, err_trace_syntax)
    }
    if line < 0 {
        return (TraceLocation {}, errors::new("negative value for line"))
    }
    return (TraceLocation { file: file, line: line }, nil)
}

// match reports whether the specified file and line matches the trace location.
// The argument file name is the full path, not the basename specified in the flag.
function (t: TraceLocation).match(mutable file: string, line: integer) -> boolean {
    if t.line != line {
        return false
    }
    {
        let i = strings::last_index(file, "/")
        if i >= 0 {
            file = file[i + 1..]
        }
    }
    return t.file == file
}

export function (t: TraceLocation).string() -> string {
    return fmt::sprintf("%s:%d", t.file, t.line)
}

// traceLocations represents the -log_backtrace_at flag.
// Syntax: -log_backtrace_at=recordio.go:234,sstable.go:456
// Note that unlike vmodule the file extension is included here.
struct TraceLocations {
    mu: sync::Mutex,
    locs_len: int32,
    locs: [TraceLocation],
}

export function (t: &TraceLocations).string() -> string {
    t.mu.lock()
    defer t.mu.unlock()
    let buf: bytes::Buffer = bytes::Buffer {}
    for (i, tl) in t.locs {
        if i > 0 {
            buf.write_string(",")
        }
        buf.write_string(tl.string())
    }
    return buf.string()
}

// Get always returns nil for this flag type since the struct is not exported
export function (t: &TraceLocations).get() -> any {
    return nil
}

export function (mutable t: &TraceLocations).set(value: string) -> Error {
    let mutable locs: [TraceLocation] = nil
    for s in strings::split(value, ",") {
        if s == "" {
            continue
        }
        let (loc, err) = parse_trace_location(s)
        if err != nil {
            return err
        }
        locs = locs.appending(loc)
    }
    t.mu.lock()
    defer t.mu.unlock()
    atomic::store_int32(&t.locs_len, (locs.length() as int32))
    t.locs = locs
    return nil
}

function (t: &TraceLocations).match(file: string, line: integer) -> boolean {
    if atomic::load_int32(&t.locs_len) == 0 {
        return false
    }
    t.mu.lock()
    defer t.mu.unlock()
    for tl in t.locs {
        if tl.match(file, line) {
            return true
        }
    }
    return false
}

// severityFlag is an atomic flag.Value implementation for logsink.Severity.
newtype SeverityFlag = int32

function (s: &SeverityFlag).get_1() -> logsink::Severity {
    return (atomic::load_int32((s as (&int32))) as logsink::Severity)
}

export function (s: &SeverityFlag).string() -> string {
    return strconv::format_int(((*s) as int64), 10)
}

export function (s: &SeverityFlag).get() -> any {
    return s.get_1()
}

export function (s: &SeverityFlag).set(value: string) -> Error {
    let (mutable threshold, err) = logsink::parse_severity(value)
    if err != nil {
        let (v_1, err_1) = strconv::atoi(value)
        if err_1 != nil {
            return err_1
        }
        threshold = (v_1 as logsink::Severity)
        if (threshold < logsink::INFO) or (threshold > logsink::FATAL) {
            return fmt::errorf("Severity %d out of range (min %d, max %d).", v_1, logsink::INFO, logsink::FATAL)
        }
    }
    atomic::store_int32((s as (&int32)), (threshold as int32))
    return nil
}

let mutable vflags: VerboseFlags
let mutable log_backtrace_at: TraceLocations
// Boolean flags. Not handled atomically because the flag.Value interface
// does not let us avoid the =true, and that shorthand is necessary for
// compatibility. TODO: does this matter enough to fix? Seems unlikely.
let mutable to_stderr: boolean
let mutable also_to_stderr: boolean
let mutable stderr_threshold: SeverityFlag

// verboseEnabled returns whether the caller at the given depth should emit
// verbose logs at the given level, with depth 0 identifying the caller of
// verboseEnabled.
function verbose_enabled(caller_depth: integer, level: Level) -> boolean {
    return vflags.enabled_1(caller_depth + 1, level)
}

// backtraceAt returns whether the logging call at the given function and line
// should also emit a backtrace of the current call stack.
function backtrace_at(file: string, line: integer) -> boolean {
    return log_backtrace_at.match(file, line)
}

function init() {
    vflags.module_level_cache.store((function() -> &sync::Map { let mutable v = sync::Map {}; return &v })())
    flag::var(&vflags.v, "v", "log level for V logs")
    flag::var(VModuleFlag { VerboseFlags: &vflags }, "vmodule", "comma-separated list of pattern=N settings for file-filtered logging")
    flag::var(&log_backtrace_at, "log_backtrace_at", "when logging hits line file:N, emit a stack trace")
    stderr_threshold = (logsink::ERROR as SeverityFlag)
    flag::bool_var(&to_stderr, "logtostderr", false, "log to standard error instead of files")
    flag::bool_var(&also_to_stderr, "alsologtostderr", false, "log to standard error as well as files")
    flag::var(&stderr_threshold, "stderrthreshold", "logs at or above this threshold go to stderr")
}
