// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file contains tests for sizes.

// X 0.0.3 — src/cmd/compile/internal/types2/sizes_test.x
module types2_test

import cmd.compile.internal.syntax
import cmd.compile.internal.types2
import internal.testenv
import testing

// find_struct_type typechecks src and returns the first struct type encountered.
function find_struct_type(t: &testing::T, src: string) -> &types2::Struct {
    return find_struct_type_config(t, src, &types2::Config {})
}

function find_struct_type_config(mutable t: &testing::T, src: string, conf: &types2::Config) -> &types2::Struct {
    let types = ({syntax::Expr: types2::TypeAndValue})::new()
    must_typecheck(src, nil, &types2::Info { types: types })
    for tv in types.values() {
        {
            let (ts, ok) = try_as<&types2::Struct>(tv.type)
            if ok {
                return ts
            }
        }
    }
    t.fatalf("failed to find a struct type in src:\n%s\n", src)
    return nil
}

// go.dev/issue/16316
export function test_multiple_size_use(mutable t: &testing::T) {
    const SRC = "\npackage main\n\ntype S struct {\n    i int\n    b bool\n    s string\n    n int\n}\n"
    let ts = find_struct_type(t, SRC)
    let mutable sizes = types2::StdSizes { word_size: 4, max_align: 4 }
    {
        let got = sizes.sizeof(ts)
        if got != 20 {
            t.errorf("Sizeof(%v) with WordSize 4 = %d want 20", ts, got)
        }
    }
    sizes = types2::StdSizes { word_size: 8, max_align: 8 }
    {
        let got = sizes.sizeof(ts)
        if got != 40 {
            t.errorf("Sizeof(%v) with WordSize 8 = %d want 40", ts, got)
        }
    }
}

// go.dev/issue/16464
export function test_alignof_nacl_slice(mutable t: &testing::T) {
    const SRC = "\npackage main\n\nvar s struct {\n\tx *int\n\ty []byte\n}\n"
    let mutable ts = find_struct_type(t, SRC)
    let mutable sizes = &types2::StdSizes { word_size: 4, max_align: 8 }
    let mutable fields: [&types2::Var] = nil
    {
        let mutable i = 0
        while i < ts.num_fields() {
            fields = fields.appending(ts.field(i))
            i += 1
        }
    }
    let offsets = sizes.offsetsof(fields)
    if offsets[0] != 0 or offsets[1] != 4 {
        t.errorf("OffsetsOf(%v) = %v want %v", ts, offsets, ([integer]) { 0, 4 })
    }
}

export function test_issue16902(t: &testing::T) {
    const SRC = "\npackage a\n\nimport \"unsafe\"\n\nconst _ = unsafe.Offsetof(struct{ x int64 }{}.x)\n"
    let mutable info = types2::Info { types: ({syntax::Expr: types2::TypeAndValue})::new() }
    let mutable conf = types2::Config { importer: default_importer(), sizes: &types2::StdSizes { word_size: 8, max_align: 8 } }
    must_typecheck(SRC, &conf, &info)
    for tv in info.types.values() {
        _ = conf.sizes.sizeof(tv.type)
        _ = conf.sizes.alignof(tv.type)
    }
}

// go.dev/issue/53884.
export function test_atomic_align(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    const SRC = "\npackage main\n\nimport \"sync/atomic\"\n\nvar s struct {\n\tx int32\n\ty atomic.Int64\n\tz int64\n}\n"
    let want: [int64] = [0, 8, 16]
    for arch in (([string]) { "386", "amd64" }) {
        t.run(arch, function(mutable t: &testing::T) {
            if arch == "386" {
                t.skip("X 32-bit atomic alignment differs from Go ABI")
            }
            let mutable conf = types2::Config { importer: default_importer(), sizes: types2::sizes_for("gc", arch) }
            let mutable ts = find_struct_type_config(t, SRC, &conf)
            let mutable fields: [&types2::Var] = nil
            {
                let mutable i = 0
                while i < ts.num_fields() {
                    fields = fields.appending(ts.field(i))
                    i += 1
                }
            }
            let offsets = conf.sizes.offsetsof(fields)
            if offsets[0] != want[0] or offsets[1] != want[1] or offsets[2] != want[2] {
                t.errorf("OffsetsOf(%v) = %v want %v", ts, offsets, want)
            }
        })
    }
}

struct GcSizeTest {
    name: string,
    src: string,
}

let gc_sizes_tests: [GcSizeTest] = [GcSizeTest { name: "issue60431", src: "\npackage main\n\nimport \"unsafe\"\n\n// The foo struct size is expected to be rounded up to 16 bytes.\ntype foo struct {\n\ta int64\n\tb bool\n}\n\nfunc main() {\n\tassert(unsafe.Sizeof(foo{}) == 16)\n}" }, GcSizeTest { name: "issue60734", src: "\npackage main\n\nimport (\n\t\"unsafe\"\n)\n\n// The Data struct size is expected to be rounded up to 16 bytes.\ntype Data struct {\n\tValue  uint32   // 4 bytes\n\tLabel  [10]byte // 10 bytes\n\tActive bool     // 1 byte\n\t// padded with 1 byte to make it align\n}\n\nfunc main() {\n\tassert(unsafe.Sizeof(Data{}) == 16)\n}\n" }]

export function test_gc_sizes(mutable t: &testing::T) {
    types2::def_predeclared_test_funcs()
    for tc in gc_sizes_tests {
        t.run(tc.name, function(mutable t: &testing::T) {
            t.parallel()
            let mutable conf = types2::Config { importer: default_importer(), sizes: types2::sizes_for("gc", "amd64") }
            must_typecheck(tc.src, &conf, nil)
        })
    }
}
