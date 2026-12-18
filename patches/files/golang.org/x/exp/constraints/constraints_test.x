// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module constraints

import fmt
import os
import os.exec
import path.filepath
import regexp
import runtime
import testing

struct TestSigned<T: Signed> {
    f: T,
}
struct TestUnsigned<T: Unsigned> {
    f: T,
}
struct TestInteger<T: IntegerValue> {
    f: T,
}
struct TestFloat<T: FloatValue> {
    f: T,
}
struct TestComplex<T: Complex> {
    f: T,
}
struct TestOrdered<T: Ordered> {
    f: T,
}

// TestTypes passes if it compiles.
export struct TestTypes {
    _: TestSigned<integer>,
    __1: TestSigned<int64>,
    __2: TestUnsigned<uint>,
    __3: TestUnsigned<uintptr>,
    __4: TestInteger<int8>,
    __5: TestInteger<uint8>,
    __6: TestInteger<uintptr>,
    __7: TestFloat<float32>,
    __8: TestComplex<complex32>,
    __9: TestOrdered<integer>,
    __10: TestOrdered<float>,
    __11: TestOrdered<string>,
}

let prolog = ("\npackage constrainttest\n\nimport \"golang.org/x/exp/constraints\"\n\ntype (\n\ttestSigned[T constraints.Signed]     struct{ f T }\n\ttestUnsigned[T constraints.Unsigned] struct{ f T }\n\ttestInteger[T constraints.Integer]   struct{ f T }\n\ttestFloat[T constraints.Float]       struct{ f T }\n\ttestComplex[T constraints.Complex]   struct{ f T }\n\ttestOrdered[T constraints.Ordered]   struct{ f T }\n)\n" as [byte])

export function test_failure(t: &testing::T) {
    t.skip("runs go mod tidy against translated module without Go package sources")
    when runtime::GOOS is {
        "android" | "js" | "ios" => {
            t.skipf("can't run go tool on %s", runtime::GOOS)
        }
    }
    let mutable exe_suffix: string = ""
    if runtime::GOOS == "windows" {
        exe_suffix = ".exe"
    }
    let gocmd = filepath::join(runtime::goroot(), "bin", "go" + exe_suffix)
    {
        let (_, err) = os::stat(gocmd)
        if err != nil {
            t.skipf("skipping because can't stat %s: %v", gocmd, err)
        }
    }
    let tmpdir = t.temp_dir()
    let (cwd, err_1) = os::getwd()
    if err_1 != nil {
        t.fatal(err_1)
    }
    let exp_mod_dir = filepath::dir(cwd)
    let mod_file = fmt::sprintf("module constraintest\n\ngo 1.18\n\nreplace golang.org/x/exp => %s\n", exp_mod_dir)
    {
        let err_2 = os::write_file(filepath::join(tmpdir, "go.mod"), (mod_file as [byte]), 0666)
        if err_2 != nil {
            t.fatal(err_2)
        }
    }
    {
        let err_3 = os::write_file(filepath::join(tmpdir, "prolog.go"), (prolog as [byte]), 0666)
        if err_3 != nil {
            t.fatal(err_3)
        }
    }
    let mutable tidy_cmd = exec::command(gocmd, "mod", "tidy")
    tidy_cmd.dir = tmpdir
    tidy_cmd.env = os::environ().appending("PWD=" + tmpdir)
    {
        let (out, err_4) = tidy_cmd.combined_output()
        if err_4 != nil {
            t.fatalf("%v: %v\n%s", tidy_cmd, err_4, out)
        } else {
            t.logf("%v:\n%s", tidy_cmd, out)
        }
    }
    for (i, test) in ([struct { constraint: string, typ: string }]) { struct { constraint: string, typ: string } { constraint: "testSigned", typ: "uint" }, struct { constraint: string, typ: string } { constraint: "testUnsigned", typ: "int" }, struct { constraint: string, typ: string } { constraint: "testInteger", typ: "float32" }, struct { constraint: string, typ: string } { constraint: "testFloat", typ: "int8" }, struct { constraint: string, typ: string } { constraint: "testComplex", typ: "float64" }, struct { constraint: string, typ: string } { constraint: "testOrdered", typ: "bool" } } {
        let i_1 = i
        let test_1 = test
        t.run(fmt::sprintf("%s %d", test_1.constraint, i_1), function(t_1: &testing::T) {
            t_1.parallel()
            let name = fmt::sprintf("go%d.go", i_1)
            let (f, err_5) = os::create(filepath::join(tmpdir, name))
            if err_5 != nil {
                t_1.fatal(err_5)
            }
            {
                let (_, err_6) = f.write(prolog)
                if err_6 != nil {
                    t_1.fatal(err_6)
                }
            }
            {
                let (_, err_7) = fmt::fprintf(f, "var V %s[%s]\n", test_1.constraint, test_1.typ)
                if err_7 != nil {
                    t_1.fatal(err_7)
                }
            }
            {
                let err_8 = f.close()
                if err_8 != nil {
                    t_1.fatal(err_8)
                }
            }
            let mutable cmd = exec::command(gocmd, "build", name)
            cmd.dir = tmpdir
            {
                let (out_1, err_9) = cmd.combined_output()
                if err_9 == nil {
                    t_1.error("build succeeded, but expected to fail")
                } else if out_1.length() > 0 {
                    t_1.logf("%s", out_1)
                    if not want_rx.match(out_1) {
                        t_1.errorf("output does not match %q", want_rx)
                    }
                } else {
                    t_1.error("no error output, expected something")
                }
            }
        })
    }
}

let want_rx = regexp::must_compile("does not (implement|satisfy)")
