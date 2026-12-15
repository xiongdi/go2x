// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/resolver_test.x
module types2_test

import cmd.compile.internal.syntax
import fmt
import internal.testenv
import slices
import testing
import cmd.compile.internal.types2 as .

struct ResolveTestImporter {
    importer: ImporterFrom,
    imported: {string: boolean},
}

export function (imp: &ResolveTestImporter).import(_: string) -> (&Package, Error) {
    panic("should not be called")
}

export function (mutable imp: &ResolveTestImporter).import_from(path: string, src_dir: string, mode: ImportMode) -> (&Package, Error) {
    if mode != 0 {
        panic("mode must be 0")
    }
    if imp.importer == nil {
        imp.importer = assert_as<ImporterFrom>(default_importer())
        imp.imported = ({string: boolean})::new()
    }
    let (pkg, err) = imp.importer.import_from(path, src_dir, mode)
    if err != nil {
        return (nil, err)
    }
    imp.imported[path] = true
    return (pkg, nil)
}

export function test_resolve_idents(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let sources = [
        "\n\t\tpackage p\n\t\timport \"fmt\"\n\t\timport \"math\"\n\t\tconst pi = math.PI\n\t\tfunc sin(x float64) float64 {\n\t\t\treturn math.sin(x)\n\t\t}\n\t\tvar Println = fmt.println\n\t\t",
        "\n\t\tpackage p\n\t\timport \"fmt\"\n\t\ttype errorStringer struct { fmt.Stringer; error }\n\t\tfunc f() string {\n\t\t\t_ = \"foo\"\n\t\t\treturn fmt.sprintf(\"%d\", g())\n\t\t}\n\t\tfunc g() (x int) { return }\n\t\t",
        "\n\t\tpackage p\n\t\timport . \"x/parser\"\n\t\timport \"sync\"\n\t\tfunc h() Mode { return IMPORTS_ONLY }\n\t\tvar _, x int = 1, 2\n\t\tfunc init() {}\n\t\ttype T struct{ *sync.Mutex; a, b, c int}\n\t\ttype I interface{ m() }\n\t\tvar _ = T{a: 1, b: 2, c: 3}\n\t\tfunc (_ T) m() {}\n\t\tfunc (T) _() {}\n\t\tvar i I\n\t\tvar _ = i.m\n\t\tfunc _(s []int) { for i, x := range s { _, _ = i, x } }\n\t\tfunc _(x interface{}) {\n\t\t\tswitch x := x.(type) {\n\t\t\tcase int:\n\t\t\t\t_ = x\n\t\t\t}\n\t\t\tswitch {} // implicit 'true' tag\n\t\t}\n\t\t",
        "\n\t\tpackage p\n\t\ttype S struct{}\n\t\tfunc (T) _() {}\n\t\tfunc (T) _() {}\n\t\t",
        "\n\t\tpackage p\n\t\tfunc _() {\n\t\tL0:\n\t\tL1:\n\t\t\tgoto L0\n\t\t\tfor {\n\t\t\t\tgoto L1\n\t\t\t}\n\t\t\tif true {\n\t\t\t\tgoto L2\n\t\t\t}\n\t\tL2:\n\t\t}\n\t\t"
    ]
    let pkgnames = ["fmt", "math"]
    let mutable files: [&syntax::File] = nil
    for src in sources {
        files = files.appending(must_parse(src))
    }
    let importer = &ResolveTestImporter {}
    let mutable conf = Config { importer: importer }
    let uses = ({&syntax::Name: Object})::new()
    let defs = ({&syntax::Name: Object})::new()
    let (_, err) = conf.check("testResolveIdents", files, &Info { defs: defs, uses: uses })
    if err != nil {
        t.fatal(err)
    }
    for name in pkgnames {
        if not importer.imported[name] {
            t.errorf("package %s not imported", name)
        }
    }
    for f in files {
        syntax::inspect(f, function(n: syntax::Node) -> boolean {
            {
                let (mutable s, ok) = try_as<&syntax::SelectorExpr>(n)
                if ok {
                    {
                        let (mutable x, ok) = try_as<&syntax::Name>(s.x)
                        if ok {
                            let obj = uses[x]
                            if obj == nil {
                                t.errorf("%s: unresolved qualified identifier %s", x.pos(), x.value)
                                return false
                            }
                            {
                                let (_, ok) = try_as<&PkgName>(obj)
                                if ok and uses[s.sel] == nil {
                                    t.errorf("%s: unresolved selector %s", s.sel.pos(), s.sel.value)
                                    return false
                                }
                            }
                            return false
                        }
                    }
                    return true
                }
            }
            return true
        })
    }
    for (id, obj) in uses {
        if obj == nil {
            t.errorf("%s: Uses[%s] == nil", id.pos(), id.value)
        }
    }
    let mutable found_uses = ({&syntax::Name: boolean})::new()
    let mutable found_defs = ({&syntax::Name: boolean})::new()
    let mutable both: [string] = nil
    for f in files {
        syntax::inspect(f, function(n: syntax::Node) -> boolean {
            {
                let (mutable x, ok) = try_as<&syntax::Name>(n)
                if ok {
                    let mutable objects: integer = 0
                    {
                        let (_, found) = uses[x]
                        if found {
                            objects |= 1
                            found_uses[x] = true
                        }
                    }
                    {
                        let (_, found) = defs[x]
                        if found {
                            objects |= 2
                            found_defs[x] = true
                        }
                    }
                    when objects is {
                        0 => {
                            t.errorf("%s: unresolved identifier %s", x.pos(), x.value)
                        }
                        3 => {
                            both = both.appending(x.value)
                        }
                    }
                    return false
                }
            }
            return true
        })
    }
    slices::sort(both)
    {
        let got = fmt::sprint(both)
        let want = "[Mutex Stringer error]"
        if got != want {
            t.errorf("simultaneous uses/defs = %s, want %s", got, want)
        }
    }
    for x in uses.keys() {
        if not found_uses[x] {
            t.errorf("%s: identifier %s not present in source", x.pos(), x.value)
        }
    }
    for x in defs.keys() {
        if not found_defs[x] {
            t.errorf("%s: identifier %s not present in source", x.pos(), x.value)
        }
    }
}
