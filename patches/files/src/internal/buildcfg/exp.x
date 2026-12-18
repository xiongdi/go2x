// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module buildcfg

import fmt
import reflect
import strings
import internal.goexperiment
import unsafe as _

// ExperimentFlags represents a set of GOEXPERIMENT flags relative to a baseline
// (platform-default) experiment configuration.
export struct ExperimentFlags {
    export flags: goexperiment::Flags,
    baseline: goexperiment::Flags,
}

//x:linkname experiment internal/buildcfg.Experiment
// Experiment contains the toolchain experiments enabled for the
// current build.
//
// (This is not necessarily the set of experiments the compiler itself
// was built with.)
//
// Experiment.baseline specifies the experiment flags that are enabled by
// default in the current toolchain. This is, in effect, the "control"
// configuration and any variation from this is an experiment.
export let experiment: ExperimentFlags = function() -> ExperimentFlags {
    let (flags, err) = parse_goexperiment(goos, goarch, env_or("GOEXPERIMENT", DEFAULT_GOEXPERIMENT_inner))
    if err != nil {
        error_val = err
        return ExperimentFlags {}
    }
    return *flags
}()

// DefaultGOEXPERIMENT is the embedded default GOEXPERIMENT string.
// It is not guaranteed to be canonical.
export const DEFAULT_GOEXPERIMENT = DEFAULT_GOEXPERIMENT_inner

//x:linkname frame_pointer_enabled internal/buildcfg.FramePointerEnabled
// FramePointerEnabled enables the use of platform conventions for
// saving frame pointers.
//
// This used to be an experiment, but now it's always enabled on
// platforms that support it.
//
// Note: must agree with runtime.framepointer_enabled.
export let frame_pointer_enabled = (goarch == "amd64") or (goarch == "arm64")

//x:linkname parse_goexperiment internal/buildcfg.ParseGOEXPERIMENT
// ParseGOEXPERIMENT parses a (GOOS, GOARCH, GOEXPERIMENT)
// configuration tuple and returns the enabled and baseline experiment
// flag sets.
//
// TODO(mdempsky): Move to [internal/goexperiment].
export function parse_goexperiment(goos_inner: string, goarch_inner: string, goexp: string) -> (&ExperimentFlags, Error) {
    let mutable regabi_supported: boolean = false
    let mutable regabi_always_on: boolean = false
    when goarch_inner is {
        "amd64", "arm64", "loong64", "ppc64le", "ppc64", "riscv64", "s390x" => {
            regabi_always_on = true
            regabi_supported = true
        }
    }
    let dwarf5_supported = ((goos_inner != "darwin") and (goos_inner != "ios") and (goos_inner != "aix"))
    let baseline = goexperiment::Flags { regabi_wrappers: regabi_supported, regabi_args: regabi_supported, dwarf5: dwarf5_supported, randomized_heap_base64: true, green_tea_gc: true, jso_nv2: true, size_specialized_malloc: true }
    let flags = &ExperimentFlags { flags: baseline, baseline: baseline }
    if goexp != "" {
        let names = {string: (boolean) -> unit}::new()
        let rv = reflect::value_of(&flags.flags).elem()
        let rt = rv.type()
        {
            let mutable i = 0
            while i < rt.num_field() {
                let field = rv.field(i)
                names[exp_name(rt.field(i).name)] = field.set_bool
                i += 1
            }
        }
        names["regabi"] = function(v: boolean) {
            flags.flags.regabi_wrappers = v
            flags.flags.regabi_args = v
        }
        for f in strings::split_seq(goexp, ",") {
            if f == "" {
                continue
            }
            if f == "none" {
                flags.flags = goexperiment::Flags {}
                continue
            }
            let mutable val = true
            if strings::has_prefix(f, "no") {
                (f, val) = (f[2..], false)
            }
            let (set, ok) = names[f]
            if not ok {
                return (nil, fmt::errorf("unknown GOEXPERIMENT %s", f))
            }
            set(val)
        }
    }
    if regabi_always_on {
        flags.flags.regabi_wrappers = true
        flags.flags.regabi_args = true
    }
    if not regabi_supported {
        flags.flags.regabi_wrappers = false
        flags.flags.regabi_args = false
    }
    if flags.flags.regabi_args and not flags.flags.regabi_wrappers {
        return (nil, fmt::errorf("GOEXPERIMENT regabiargs requires regabiwrappers"))
    }
    return (flags, nil)
}

// String returns the canonical GOEXPERIMENT string to enable this experiment
// configuration. (Experiments in the same state as in the baseline are elided.)
export function (exp: &ExperimentFlags).string() -> string {
    return strings::join(exp_list(&exp.flags, &exp.baseline, false), ",")
}

function exp_name(name: string) -> string {
    return strings::replace(strings::to_lower(name), "_", "", -1)
}

//x:linkname exp_list internal/buildcfg.expList
// expList returns the list of lower-cased experiment names for
// experiments that differ from base. base may be nil to indicate no
// experiments. If all is true, then include all experiment flags,
// regardless of base.
function exp_list(exp: &goexperiment::Flags, base: &goexperiment::Flags, all: boolean) -> [string] {
    let mutable list: [string] = nil
    let rv = reflect::value_of(exp).elem()
    let mutable r_base: reflect::Value = reflect::Value {}
    if base != nil {
        r_base = reflect::value_of(base).elem()
    }
    let rt = rv.type()
    {
        let mutable i = 0
        while i < rt.num_field() {
            let name = exp_name(rt.field(i).name)
            let val = rv.field(i).bool()
            let mutable base_val = false
            if base != nil {
                base_val = r_base.field(i).bool()
            }
            if all or (val != base_val) {
                if val {
                    list = list.appending(name)
                } else {
                    list = list.appending("no" + name)
                }
            }
            i += 1
        }
    }
    return list
}

// Enabled returns a list of enabled experiments, as
// lower-cased experiment names.
export function (exp: &ExperimentFlags).enabled() -> [string] {
    return exp_list(&exp.flags, nil, false)
}

// All returns a list of all experiment settings.
// Disabled experiments appear in the list prefixed by "no".
export function (exp: &ExperimentFlags).all() -> [string] {
    return exp_list(&exp.flags, nil, true)
}
