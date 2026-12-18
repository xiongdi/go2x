// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module dwtest_test

import bytes
import flag
import fmt
import os
import os.exec
import path.filepath
import runtime
import strings
import testing
import "golang.org/x/debug/internal/testenv"

let preserve_temp = flag::bool_val("keep", false, "keep tmpdir files for debugging")

// copyFilesForHarness copies various files into the build dir for the
// harness, including the main package, go.mod, and a copy of the
// dwtest package (the latter is why we are doing an explicit copy as
// opposed to just building directly from sources in testdata).
// Return value is the path to a build directory for the harness
// build.
function copy_files_for_harness(t: &testing::T, dir: string) -> string {
    let mkdir = function(d: string) {
        {
            let err = os::mkdir(d, 0777)
            if err != nil {
                t.fatalf("mkdir failed: %v", err)
            }
        }
    }
    let cp = function(from: string, to: string) {
        let mutable payload: [byte] = nil
        let (_tmp, mutable err_1) = os::read_file(from)
        payload = _tmp
        if err_1 != nil {
            t.fatalf("os.ReadFile failed: %v", err_1)
        }
        {
            err_1 = os::write_file(to, payload, 0644)
            if err_1 != nil {
                t.fatalf("os.WriteFile failed: %v", err_1)
            }
        }
    }
    let join = filepath::join
    let bd = join(dir, "build")
    let bdt = join(bd, "dwtest")
    mkdir(bd)
    mkdir(bdt)
    cp(join("testdata", "dwdumploc.go"), join(bd, "main.go"))
    cp(join("testdata", "go.mod.txt"), join(bd, "go.mod"))
    cp(join("testdata", "go.sum.txt"), join(bd, "go.sum"))
    cp("dwtest.go", join(bdt, "dwtest.go"))
    return bd
}

// buildHarness builds the helper program "dwdumploc.exe"
// and a companion executable "dwdumploc.noopt.exe", built
// with "-gcflags=all=-l -N".
function build_harness(t: &testing::T, dir: string) -> (string, string) {
    let bd = copy_files_for_harness(t, dir)
    let harness_path = filepath::join(dir, "dumpdwloc.exe")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "build", "-trimpath", "-o", harness_path)
    cmd.dir = bd
    {
        let (b, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("build failed (%v): %s", err, b)
        }
    }
    let noopt_harness_path = filepath::join(dir, "dumpdwloc.exe")
    cmd = exec::command(testenv::go_tool_path(t), "build", "-trimpath", "-gcflags=all=-l -N", "-o", noopt_harness_path)
    cmd.dir = bd
    {
        let (b_1, err_1) = cmd.combined_output()
        if err_1 != nil {
            t.fatalf("build failed (%v): %s", err_1, b_1)
        }
    }
    return (harness_path, noopt_harness_path)
}

// runHarness runs our previously built harness exec on a Go binary
// 'exePath' for function 'fcn' and returns the results. Stderr from
// the harness is printed to test stderr. Note: to debug the harness,
// try adding "-v=2" to the exec.Command below.
function run_harness(t: &testing::T, harness_path: string, exe_path: string, fcn: string) -> string {
    let mutable cmd = exec::command(harness_path, "-m", exe_path, "-f", fcn)
    let b: bytes::Buffer = bytes::Buffer {}
    cmd.stderr = os::stderr
    cmd.stdout = &b
    {
        let err = cmd.run()
        if err != nil {
            t.fatalf("running 'harness -m %s -f %s': %v", exe_path, fcn, err)
        }
    }
    return strings::trim_space(b.string())
}

// gobuild is a helper to build a Go program from source code,
// so that we can inspect selected bits of DWARF in the resulting binary.
// The first return value is the path to the binary compiled with optimizations,
// the second is the path to the binary compiled without optimizations.
function gobuild(t: &testing::T, source_code: string, pname: string, dir: string) -> (string, string) {
    let spath = filepath::join(dir, pname + ".go")
    {
        let err = os::write_file(spath, (source_code as [byte]), 0644)
        if err != nil {
            t.fatalf("write to %s failed: %s", spath, err)
        }
    }
    let epath = filepath::join(dir, pname + ".exe")
    let nooppath = filepath::join(dir, pname + ".noop.exe")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "build", "-trimpath", "-buildmode=exe", "-o", epath, spath)
    {
        let (b, err_1) = cmd.combined_output()
        if err_1 != nil {
            t.logf("%% build output: %s\n", b)
            t.fatalf("build failed: %s", err_1)
        }
    }
    cmd = exec::command(testenv::go_tool_path(t), "build", "-gcflags=-N -l", "-trimpath", "-buildmode=exe", "-o", nooppath, spath)
    {
        let (b_1, err_2) = cmd.combined_output()
        if err_2 != nil {
            t.logf("%% build output: %s\n", b_1)
            t.fatalf("build failed: %s", err_2)
        }
    }
    return (epath, nooppath)
}

const PROGRAM_SOURCE_CODE = "\npackage main\n\nimport (\n\t\"context\"\n\t\"strings\"\n\t\"fmt\"\n\t\"net/http\"\n)\n\nvar G int\n\n//go:noinline\nfunc another(x int) {\n\tprintln(G)\n}\n\n//go:noinline\nfunc docall(f func()) {\n\tf()\n}\n\n//go:noinline\nfunc Issue47354(s string) {\n\tdocall(func() {\n\t\tprintln(\"s is\", s)\n\t})\n\tG++\n\tanother(int(s[0]))\n}\n\ntype DB int\ntype driverConn int\ntype Result interface {\n\tFoo()\n}\n\n//go:noinline\nfunc (db *DB) Issue46845(ctx context.Context, dc *driverConn, release func(error), query string, args []interface{}) (res Result, err error) {\n\tdefer func() {\n\t\trelease(err)\n        println(len(args))\n\t}()\n\treturn nil, nil\n}\n\n//go:noinline\nfunc Issue72053() {\n\t\tu := Address{Addr: \"127.0.0.1\"}\n\t\tfmt.Println(u)\n}\n\ntype Address struct {\n\t\tTLS  bool\n\t\tAddr string\n}\n\n//go:noinline\nfunc (a Address) String() string {\n\t\tsb := new(strings.Builder)\n\t\tsb.WriteString(a.Addr)\n\t\treturn sb.String()\n}\n\n//go:noinline\nfunc Issue65405(a int, b string) (int, error) {\n\thttp.Handle(\"/\", http.StripPrefix(\"/static/\", http.FileServer(http.Dir(\"./output\"))))\n\treturn a + len(b), nil\n}\n\n//go:noinline\nfunc RegisterLivenessNamedRetParam() (result int) {\n\t// This function demonstrates the register reuse issue.\n\t// The return value 'result' should only be valid in its register\n\t// after it's actually set, not throughout the entire function.\n\n\t// Early in the function, do some work that uses registers\n\tx := 42\n\ty := 100\n\tz := x * y  // Register allocator may use RAX here for multiplication\n\n\t// Do more work that might reuse the return register\n\tfor i := 0; i < 10; i++ {\n\t\tz += i  // More register usage\n\t}\n\n\t// Only NOW do we actually set the return value\n\tresult = z  // Return value is only valid in RAX from here\n\n\t// A debugger querying 'result' before this point would get\n\t// incorrect values if the location list claims it's in RAX\n\t// for the entire function\n\treturn result\n}\n\n//go:noinline\nfunc RegisterLivenessUnnamedRetParam() int {\n\tx := 42\n\ty := 100\n\tz := x * y\n\n\tfor i := 0; i < 10; i++ {\n\t\tz += i  // More register usage\n\t}\n\n\treturn z\n}\n\n//go:noinline\nfunc multiReturn() (int, int, int, string, float64) {\n\treturn 1, 2, 3, \"test\", 4.5\n}\n\n//go:noinline\nfunc singleReturn() int {\n\treturn 42\n}\n\n//go:noinline\nfunc multiReturnStmts(i int) int {\n\tif i < 10 {\n\t\treturn 55\n\t}\n\ti += 100\n\ti *= i\n\treturn i\n}\n\n//go:noinline\nfunc ManyArgsWithNamedReturns(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p int) (sum int, product int) {\n\t// Use all arguments in computations\n\tsum = a + b + c + d + e + f + g + h\n\tproduct = 1\n\n\t// More operations to ensure all args are used\n\ttemp1 := i * j\n\ttemp2 := k * l\n\ttemp3 := m * n\n\ttemp4 := o * p\n\n\tsum += temp1 + temp2 + temp3 + temp4\n\n\t// Compute product using all arguments\n\tproduct = (a + 1) * (b + 1) * (c + 1) * (d + 1)\n\tproduct += (e + f) * (g + h) * (i + j) * (k + l)\n\tproduct += (m + n) * (o + p)\n\n\t// Final adjustments\n\tsum = sum * 2\n\tproduct = product / 2\n\n\treturn sum, product\n}\n\nfunc main() {\n\tIssue47354(\"poo\")\n\tvar d DB\n\td.Issue46845(context.Background(), nil, func(error) {}, \"foo\", nil)\n\tIssue72053()\n\t_, _ = Issue65405(42, \"test\")\n\ta, b, _, _, _ := multiReturn()\n\tf := singleReturn()\n\t_ = a + b + f\n\t_ = RegisterLivenessNamedRetParam()\n\t_ = RegisterLivenessUnnamedRetParam()\n\t_, _ = ManyArgsWithNamedReturns(1, 2, 3, 4, 5, 6, a, b, f, 1, 2, 3, 4, 5, 6, 7)\n\t_ = multiReturnStmts(a+b)\n}\n\n"

function test_issue47354(t: &testing::T, harness_path: string, ppath: string) {
    let expected = ({string: string}) { "amd64": "1: in-param \"s\" loc=\"{ [0: S=8 RAX] [1: S=8 RBX] }\"", "arm64": "1: in-param \"s\" loc=\"{ [0: S=8 R0] [1: S=8 R1] }\"" }
    let fname = "Issue47354"
    let got = run_harness(t, harness_path, ppath, "main." + fname)
    let want = expected[runtime::GOARCH]
    if got != want {
        t.errorf("failed Issue47354 arch %s:\ngot: %q\nwant: %q", runtime::GOARCH, got, want)
    }
}

function test_issue46845(t: &testing::T, harness_path: string, ppath: string) {
    let expected = ({string: string}) { "amd64": "\n1: in-param \"db\" loc=\"{ [0: S=0 RAX] }\"\n2: in-param \"ctx\" loc=\"{ [0: S=8 RBX] [1: S=8 RCX] }\"\n3: in-param \"dc\" loc=\"{ [0: S=0 RDI] }\"\n4: in-param \"release\" loc=\"{ [0: S=0 RSI] }\"\n5: in-param \"query\" loc=\"{ [0: S=8 R8] [1: S=8 R9] }\"\n6: in-param \"args\" loc=\"{ [0: S=8 addr=0x1000] [1: S=8 addr=0x1008] [2: S=8 addr=0x1010] }\"\n7: out-param \"res\" at RET[0] loc=\"addr=f98\"\n7: out-param \"res\" at RET[1] loc=\"addr=f98\"\n8: out-param \"err\" at RET[0] loc=\"addr=fa8\"\n8: out-param \"err\" at RET[1] loc=\"addr=fa8\"\n", "arm64": "\n1: in-param \"db\" loc=\"{ [0: S=0 R0] }\"\n2: in-param \"ctx\" loc=\"{ [0: S=8 R1] [1: S=8 R2] }\"\n3: in-param \"dc\" loc=\"{ [0: S=0 R3] }\"\n4: in-param \"release\" loc=\"{ [0: S=0 R4] }\"\n5: in-param \"query\" loc=\"{ [0: S=8 R5] [1: S=8 R6] }\"\n6: in-param \"args\" loc=\"{ [0: S=8 R7] [1: S=8 R8] [2: S=8 R9] }\"\n7: out-param \"res\" loc=\"<not available>\"\n8: out-param \"err\" loc=\"<not available>\"\n" }
    let fname = "(*DB).Issue46845"
    let got = run_harness(t, harness_path, ppath, "main." + fname)
    let want = strings::trim_space(expected[runtime::GOARCH])
    if got != want {
        t.errorf("failed Issue46845 arch %s:\ngot: %s\nwant: %s", runtime::GOARCH, got, want)
    }
}

function test_issue72053(t: &testing::T, harness_path: string, ppath: string) {
    testenv::needs_go1_point(t, 25)
    testenv::needs_arch(t, "amd64")
    let want = "1: in-param \"a\" loc=\"{ [0: S=1 RAX] [1: S=7 addr=0x0] [2: S=8 RBX] [3: S=8 RCX] }\"\n2: out-param \"~r0\" at RET[0] loc=\"addr=fa8\""
    let got = run_harness(t, harness_path, ppath, "main.Address.String")
    if got != want {
        t.errorf("failed Issue72053 arch %s:\ngot: %q\nwant: %q", runtime::GOARCH, got, want)
    }
}

// testRuntimeThrow verifies that we have well-formed DWARF for the
// single input parameter of 'runtime.throw'. This function is
// particularly important to handle correctly, since it is
// special-cased by Delve. The code below checks that things are ok
// both for the regular optimized case and the "-gcflags=all=-l -N"
// case, which Delve users are often selecting.
function test_runtime_throw(t: &testing::T, harness_path: string, noopt_harness_path: string, ppath: string) {
    let expected = ({string: string}) { "amd64": "1: in-param \"s\" loc=\"{ [0: S=8 RAX] [1: S=8 RBX] }\"", "arm64": "1: in-param \"s\" loc=\"{ [0: S=8 R0] [1: S=8 R1] }\"" }
    let fname = "runtime.throw"
    let harnesses = ([string]) { harness_path, noopt_harness_path }
    for harness in harnesses {
        let got = run_harness(t, harness, ppath, fname)
        let want = expected[runtime::GOARCH]
        if got != want {
            t.errorf("failed RuntimeThrow arch %s, harness %s:\ngot: %q\nwant: %q", runtime::GOARCH, harness, got, want)
        }
    }
}

function test_issue65405(t: &testing::T, harness_path: string, ppath: string) {
    let expected = ({string: string}) { "amd64": "1: in-param \"a\" loc=\"{ [0: S=0 RAX] }\"\n2: in-param \"b\" loc=\"{ [0: S=8 RBX] [1: S=8 RCX] }\"\n3: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 RAX] }\"\n4: out-param \"~r1\" at RET[0] loc=\"{ [0: S=8 RBX] [1: S=8 RCX] }\"", "arm64": "1: in-param \"a\" loc=\"{ [0: S=0 R0] }\"\n2: in-param \"b\" loc=\"{ [0: S=8 R1] [1: S=8 R2] }\"\n3: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 R0] }\"\n4: out-param \"~r1\" at RET[0] loc=\"{ [0: S=8 R1] [1: S=8 R2] }\"" }
    let fname = "Issue65405"
    let got = run_harness(t, harness_path, ppath, "main." + fname)
    let want = expected[runtime::GOARCH]
    if got != want {
        t.errorf("failed Issue65405 arch %s:\ngot: %q\nwant: %q", runtime::GOARCH, got, want)
    }
}

function test_return_value_registers(t: &testing::T, harness_path: string, ppath: string) {
    let expected = ({string: string}) { "amd64": "1: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 RAX] }\"\n2: out-param \"~r1\" at RET[0] loc=\"{ [0: S=0 RBX] }\"\n3: out-param \"~r2\" at RET[0] loc=\"{ [0: S=0 RCX] }\"\n4: out-param \"~r3\" at RET[0] loc=\"{ [0: S=8 RDI] [1: S=8 RSI] }\"\n5: out-param \"~r4\" at RET[0] loc=\"{ [0: S=0 X0] }\"", "arm64": "1: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 R0] }\"\n2: out-param \"~r1\" at RET[0] loc=\"{ [0: S=0 R1] }\"\n3: out-param \"~r2\" at RET[0] loc=\"{ [0: S=0 R2] }\"\n4: out-param \"~r3\" at RET[0] loc=\"{ [0: S=8 R3] [1: S=8 R4] }\"\n5: out-param \"~r4\" at RET[0] loc=\"{ [0: S=0 F0] }\"" }
    let fname = "multiReturn"
    let got = run_harness(t, harness_path, ppath, "main." + fname)
    let want = expected[runtime::GOARCH]
    if got != want {
        t.errorf("failed ReturnValueRegisters arch %s:\ngot: %q\nwant: %q", runtime::GOARCH, got, want)
    }
}

function test_register_liveness_named_ret_param(t: &testing::T, harness_path: string, noopt_harness_path: string, ppath: string, nooppath: string) {
    let fname = "RegisterLivenessNamedRetParam"
    let expected = ({string: string}) { "amd64": "1: out-param \"result\" at RET[0] loc=\"{ [0: S=0 RAX] }\"", "arm64": "" }
    let test_cases = ([struct { name: string, harness: string, binary: string }]) { struct { name: string, harness: string, binary: string } { name: "optimized", harness: harness_path, binary: ppath } }
    for tc in test_cases {
        t.run(tc.name, function(t_1: &testing::T) {
            let got = run_harness(t_1, tc.harness, tc.binary, "main." + fname)
            let want = expected[runtime::GOARCH]
            if got != want {
                t_1.fatalf("return parameter 'result' has incorrect location in %s build:\ngot:\n%s\nwant:\n%s", tc.name, got, want)
            }
        })
    }
}

function test_liveness_for_unnamed_ret_params(t: &testing::T, harness_path: string, noopt_harness_path: string, ppath: string, nooppath: string) {
    let fname = "RegisterLivenessUnnamedRetParam"
    let expected = ({string: string}) { "amd64": "1: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 RAX] }\"", "arm64": "" }
    let test_cases = ([struct { name: string, harness: string, binary: string }]) { struct { name: string, harness: string, binary: string } { name: "optimized", harness: harness_path, binary: ppath } }
    for tc in test_cases {
        t.run(tc.name, function(t_1: &testing::T) {
            let got = run_harness(t_1, tc.harness, tc.binary, "main." + fname)
            let want = expected[runtime::GOARCH]
            if got != want {
                t_1.fatalf("return parameter 'result' has incorrect location in %s build:\ngot:\n%s\nwant:\n%s", tc.name, got, want)
            }
        })
    }
}

function test_many_args_with_named_returns(t: &testing::T, harness_path: string, noopt_harness_path: string, ppath: string, nooppath: string) {
    let fname = "ManyArgsWithNamedReturns"
    let expected = ({string: string}) { "amd64": "1: in-param \"a\" loc=\"{ [0: S=0 RAX] }\"\n2: in-param \"b\" loc=\"{ [0: S=0 RBX] }\"\n3: in-param \"c\" loc=\"{ [0: S=0 RCX] }\"\n4: in-param \"d\" loc=\"{ [0: S=0 RDI] }\"\n5: in-param \"e\" loc=\"{ [0: S=0 RSI] }\"\n6: in-param \"f\" loc=\"{ [0: S=0 R8] }\"\n7: in-param \"g\" loc=\"{ [0: S=0 R9] }\"\n8: in-param \"h\" loc=\"{ [0: S=0 R10] }\"\n9: in-param \"i\" loc=\"{ [0: S=0 R11] }\"\n10: in-param \"j\" loc=\"addr=1000\"\n11: in-param \"k\" loc=\"addr=1008\"\n12: in-param \"l\" loc=\"addr=1010\"\n13: in-param \"m\" loc=\"addr=1018\"\n14: in-param \"n\" loc=\"addr=1020\"\n15: in-param \"o\" loc=\"addr=1028\"\n16: in-param \"p\" loc=\"addr=1030\"\n17: out-param \"sum\" at RET[0] loc=\"{ [0: S=0 RAX] }\"\n18: out-param \"product\" at RET[0] loc=\"{ [0: S=0 RBX] }\"", "arm64": "" }
    let test_cases = ([struct { name: string, harness: string, binary: string }]) { struct { name: string, harness: string, binary: string } { name: "optimized", harness: harness_path, binary: ppath } }
    for tc in test_cases {
        t.run(tc.name, function(t_1: &testing::T) {
            let got = run_harness(t_1, tc.harness, tc.binary, "main." + fname)
            let want = expected[runtime::GOARCH]
            if got != want {
                t_1.fatalf("return parameter 'result' has incorrect location in %s build:\ngot:\n%s\nwant:\n%s", tc.name, got, want)
            }
        })
    }
}

function test_multiple_return_stmts(t: &testing::T, harness_path: string, noopt_harness_path: string, ppath: string, nooppath: string) {
    let fname = "multiReturnStmts"
    let expected = ({string: string}) { "amd64": "1: in-param \"i\" loc=\"{ [0: S=0 RAX] }\"\n2: out-param \"~r0\" at RET[0] loc=\"{ [0: S=0 RAX] }\"\n2: out-param \"~r0\" at RET[1] loc=\"{ [0: S=0 RAX] }\"", "arm64": "" }
    let test_cases = ([struct { name: string, harness: string, binary: string }]) { struct { name: string, harness: string, binary: string } { name: "optimized", harness: harness_path, binary: ppath } }
    for tc in test_cases {
        t.run(tc.name, function(t_1: &testing::T) {
            let got = run_harness(t_1, tc.harness, tc.binary, "main." + fname)
            let want = expected[runtime::GOARCH]
            if got != want {
                t_1.fatalf("return parameter 'result' has incorrect location in %s build:\ngot:\n%s\nwant:\n%s", tc.name, got, want)
            }
        })
    }
}

export function test_dwarf_variable_locations(t: &testing::T) {
    t.skip("downloads Go module dependencies from the internet")
    testenv::needs_go1_point(t, 18)
    testenv::must_have_go_build(t)
    testenv::must_have_external_network(t)
    let pair = runtime::GOOS + "/" + runtime::GOARCH
    when pair is {
        "linux/amd64" | "linux/arm64" | "windows/amd64" | "darwin/amd64" | "darwin/arm64" => {
        }
        _ => {
            t.skipf("unsupported OS/ARCH pair %s (this tests supports only OS values supported by Delve", pair)
        }
    }
    let mutable tdir = t.temp_dir()
    if *preserve_temp {
        {
            let (td, err) = os::mkdir_temp("", "dwloctest")
            if err != nil {
                t.fatal(err)
            } else {
                tdir = td
                fmt::fprintf(os::stderr, "** preserving tmpdir %s\n", td)
            }
        }
    }
    let (harness_path, noopt_harness_path) = build_harness(t, tdir)
    let (ppath, nooppath) = gobuild(t, PROGRAM_SOURCE_CODE, "prog", tdir)
    t.run("Issue47354", function(t_1: &testing::T) {
        t_1.parallel()
        test_issue47354(t_1, harness_path, ppath)
    })
    t.run("Issue46845", function(t_2: &testing::T) {
        t_2.parallel()
        test_issue46845(t_2, harness_path, ppath)
    })
    t.run("Issue72053", function(t_3: &testing::T) {
        t_3.parallel()
        test_issue72053(t_3, harness_path, nooppath)
    })
    t.run("RuntimeThrow", function(t_4: &testing::T) {
        t_4.parallel()
        test_runtime_throw(t_4, harness_path, noopt_harness_path, ppath)
    })
    t.run("Issue65405", function(t_5: &testing::T) {
        t_5.parallel()
        test_issue65405(t_5, harness_path, ppath)
    })
    t.run("ReturnValueRegisters", function(t_6: &testing::T) {
        t_6.parallel()
        test_return_value_registers(t_6, harness_path, ppath)
    })
    t.run("RegisterLivenessNamedRetParam", function(t_7: &testing::T) {
        t_7.parallel()
        test_register_liveness_named_ret_param(t_7, harness_path, noopt_harness_path, ppath, nooppath)
    })
    t.run("RegisterLivenessUnnamedRetParam", function(t_8: &testing::T) {
        t_8.parallel()
        test_liveness_for_unnamed_ret_params(t_8, harness_path, noopt_harness_path, ppath, nooppath)
    })
    t.run("ManyArgsWithNamedReturns", function(t_9: &testing::T) {
        t_9.parallel()
        test_many_args_with_named_returns(t_9, harness_path, noopt_harness_path, ppath, nooppath)
    })
    t.run("multiReturnStmts", function(t_10: &testing::T) {
        t_10.parallel()
        test_multiple_return_stmts(t_10, harness_path, noopt_harness_path, ppath, nooppath)
    })
}
