// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/inline/inlheur/funcprop_string.x
module inlheur

import fmt
import strings

export function (mutable fp: &FuncProps).string() -> string {
    return fp.to_string("")
}

export function (fp: &FuncProps).to_string(prefix: string) -> string {
    let mutable sb = strings::Builder {}
    if fp.flags != 0 {
        fmt::fprintf(&sb, "%sFlags %s\n", prefix, fp.flags)
    }
    flag_slice_to_sb<ParamPropBits>(&sb, fp.param_flags, prefix, "ParamFlags")
    flag_slice_to_sb<ResultPropBits>(&sb, fp.result_flags, prefix, "ResultFlags")
    return sb.string()
}

function flag_slice_to_sb<T: interface { uint32; function string() -> string }>(mutable sb: &strings::Builder, sl: [T], prefix: string, tag: string) {
    let mutable sb2 = strings::Builder {}
    let mutable foundnz = false
    fmt::fprintf(&sb2, "%s%s\n", prefix, tag)
    for (i, e) in sl {
        if e != 0 {
            foundnz = true
        }
        fmt::fprintf(&sb2, "%s  %d %s\n", prefix, i, e.string())
    }
    if foundnz {
        sb.write_string(sb2.string())
    }
}
