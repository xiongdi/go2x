package packages

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestRenamePathSegment(t *testing.T) {
	cases := map[string]string{
		"go":              "x",
		"gofmt":           "xfmt",
		"go.mod":          "x.mod",
		"go.sum":          "x.sum",
		"go.work":         "x.work",
		"cgo":             "cx",
		"cgotest":         "cxtest",
		"testnocgo":       "testnocx",
		"cgocall":         "cxcall",
		"gccgo":           "gccgo",
		"gccgoimporter":   "gccgoimporter",
		"gcgort":          "gcgort",
		"gofmt_test.go":   "gofmt_test.go",
		"cgo_unix_cgo.go": "cx_unix_cx.go",
		"python":          "python",
	}
	for in, want := range cases {
		if got := RenamePathSegment(in); got != want {
			t.Errorf("RenamePathSegment(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestRenameRelPath(t *testing.T) {
	cases := map[string]string{
		// Go toolchain roots.
		"src/go/build/read.go":                       "src/x/build/read.x",
		"src/cmd/go/internal/modload/init.go":        "src/cmd/x/internal/modload/init.x",
		"src/cmd/gofmt/gofmt_test.go":                "src/cmd/xfmt/gofmt_test.x",
		"src/cmd/cgo/internal/cgotest/overlaydir.go": "src/cmd/cx/internal/cxtest/overlaydir.x",
		"misc/cgo/test/cgo_test.go":                  "misc/cx/test/cx_test.x",
		// cgo in ordinary package and fixture names.
		"src/runtime/cgo/callbacks.go":                   "src/runtime/cx/callbacks.x",
		"src/net/cgo_unix_cgo.go":                        "src/net/cx_unix_cx.x",
		"src/internal/x/testnocgo/nocgo.go":              "src/internal/x/testnocx/nocx.x",
		"src/cmd/x/testdata/script/autocgo.txt":          "src/cmd/x/testdata/script/autocx.txt",
		"src/x/internal/gcimporter/testdata/aliases.gox": "src/x/internal/gcimporter/testdata/aliases.gox",
		// gccgo and gcgort are names, not the cgo tool.
		"src/go/internal/gccgoimporter/parser.go": "src/x/internal/gccgoimporter/parser.x",
		"test/gcgort.go": "test/gcgort.x",
		// Vendor and testdata subtrees keep literal go/gofmt segments, but
		// cgo is still renamed everywhere.
		"src/cmd/vendor/golang.org/x/tools/go/analysis/passes/cgocall/cgocall.go":               "src/cmd/vendor/golang.org/x/tools/go/analysis/passes/cxcall/cxcall.x",
		"src/cmd/compile/internal/ssa/_gen/vendor/golang.org/x/tools/go/ast/astutil/rewrite.go": "src/cmd/compile/internal/ssa/_gen/vendor/golang.org/x/tools/go/ast/astutil/rewrite.x",
		"src/cmd/cgo/internal/testcshared/testdata/go2c2go/go/shlib.go":                         "src/cmd/cx/internal/testcshared/testdata/go2c2go/go/shlib.x",
		"src/cmd/go/testdata/vcstest/go/mod/a_test.go":                                          "src/cmd/x/testdata/vcstest/go/mod/a_test.x",
		// A directory may itself end in .go; only the final file suffix maps.
		"src/go/parser/testdata/issue42951/not_a_file.go/invalid.go": "src/x/parser/testdata/issue42951/not_a_file.go/invalid.x",
		// Module files and hidden Go files.
		"src/go.mod":      "src/x.mod",
		"src/cmd/go.sum":  "src/cmd/x.sum",
		"src/embed/.h.go": "src/embed/.h.x",
		"src/cmd/objdump/testdata/testfilenum/go.mod": "src/cmd/objdump/testdata/testfilenum/x.mod",
		// Non-Go fixture data is copied under the same formal path.
		"test/fixedbugs/bug123.dir/a.go": "test/fixedbugs/bug123.dir/a.x",
	}
	for in, want := range cases {
		if got := RenameRelPath(in); got != want {
			t.Errorf("RenameRelPath(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestCanonicalImportPath(t *testing.T) {
	cases := []struct {
		mod, relDir, pkg, want string
	}{
		{"example.com/app", "", "app", "example.com/app"},
		{"example.com/app", "sub", "sub", "example.com/app/sub"},
		{"example.com/app", "vendor/golang.org/x/sys/unix", "unix", "golang.org/x/sys/unix"},
		{"example.com/app", "a/vendor/example.com/dep", "dep", "example.com/dep"},
		{"example.com/app", "testdata/vendor/example.com/fix", "fix", "example.com/fix"},
		{"", "vendor/example.com/dep", "dep", "example.com/dep"},
		{"", "sub/dir", "dir", "dir"},
		{"", "", "main", "main"},
	}
	for _, tc := range cases {
		if got := canonicalImportPath(tc.mod, tc.relDir, tc.pkg); got != tc.want {
			t.Errorf("canonicalImportPath(%q, %q, %q) = %q, want %q", tc.mod, tc.relDir, tc.pkg, got, tc.want)
		}
	}
}

func TestRewriteImportPath(t *testing.T) {
	cases := []struct {
		path, module, want string
	}{
		// Standard library and toolchain imports.
		{"go/ast", "", "x/ast"},
		{"go/internal/gccgoimporter", "", "x/internal/gccgoimporter"},
		{"cmd/go/internal/cfg", "", "cmd/x/internal/cfg"},
		{"cmd/gofmt", "", "cmd/xfmt"},
		{"cmd/cgo/internal/cgotest", "", "cmd/cx/internal/cxtest"},
		{"gofmt", "", "xfmt"},
		{"C", "", "C"},
		// Module-local imports follow the same formal tree mapping.
		{"example.com/tree/go/helper", "example.com/tree", "example.com/tree/x/helper"},
		{"example.com/tree/gofmt", "example.com/tree", "example.com/tree/xfmt"},
		{"cmd/cgo/internal/cgotest", "cmd", "cmd/cx/internal/cxtest"},
		// External module paths keep their usual go/gofmt segments, but cgo
		// is still part of the X renaming.
		{"golang.org/x/tools/go/analysis/passes/cgocall", "", "golang.org/x/tools/go/analysis/passes/cxcall"},
		{"golang.org/x/tools/go/ast/astutil", "", "golang.org/x/tools/go/ast/astutil"},
	}
	for _, tc := range cases {
		if got := RewriteImportPath(tc.path, tc.module); got != tc.want {
			t.Errorf("RewriteImportPath(%q, %q) = %q, want %q", tc.path, tc.module, got, tc.want)
		}
	}
}

func TestScanTextReadabilityDeclarations(t *testing.T) {
	syms := NewXPackageSymbols("demo")
	syms.ScanText(`module demo

export newtype Duration = int64
export newtype Complex = complex128
export alias Count = integer
export interface Reader {
    function read() -> integer
}
export struct Point {
    export x: integer,
    y: integer,
}
export function helper() {}
export let mutable counter: integer
export const LIMIT = 10
`)
	for _, name := range []string{"Duration", "Complex", "Count", "Reader"} {
		if !syms.Types[name] {
			t.Errorf("type %s not recorded: %+v", name, syms.Types)
		}
	}
	if !syms.Structs["Point"] {
		t.Errorf("struct Point not recorded: %+v", syms.Structs)
	}
	if got := syms.StructFields["Point"]; len(got) != 2 || got[0] != "x" || got[1] != "y" {
		t.Errorf("Point fields = %q, want [x y]", got)
	}
	if !syms.Funcs["helper"] || !syms.Vars["counter"] || !syms.Consts["LIMIT"] {
		t.Errorf("declarations not recorded: funcs=%v vars=%v consts=%v", syms.Funcs, syms.Vars, syms.Consts)
	}
	if z, ok := syms.ScalarZero("Duration"); !ok || z != "0" {
		t.Errorf("Duration zero = %q, %v", z, ok)
	}
	if z, ok := syms.ScalarZero("Complex"); !ok || z != "0.0" {
		t.Errorf("Complex zero = %q, %v", z, ok)
	}
}

func TestProductionTypeWinsOverTestAlias(t *testing.T) {
	dir := t.TempDir()
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("go.mod", "module example.com/demo\n")
	write("runtime2.go", "package demo\n\ntype sudog struct { x int }\ntype g struct { y int }\n")
	write("export_test.go", "package demo\n\ntype Sudog = sudog\ntype G = g\n")
	env := NewEnvironment(t.TempDir(), "example.com/demo")
	models := CollectPackageModels(dir, env)
	if len(models) == 0 {
		t.Fatal("no package models")
	}
	pm := models[0]
	if got := pm.Types["sudog"].XName; got != "Sudog" {
		t.Errorf("production sudog XName = %q, want Sudog", got)
	}
	if got := pm.Types["Sudog"].XName; got != "Sudog_inner" {
		t.Errorf("test alias Sudog XName = %q, want Sudog_inner", got)
	}
	if got := pm.Types["g"].XName; got != "G" {
		t.Errorf("production g XName = %q, want G", got)
	}
	if got := pm.Types["G"].XName; got != "G_inner" {
		t.Errorf("test alias G XName = %q, want G_inner", got)
	}
}

func TestPlatformExclusiveDeclarationsShareXName(t *testing.T) {
	dir := t.TempDir()
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("go.mod", "module example.com/platform\n")
	write("sock_linux.go", "package platform\n\nfunc setsockopt() {}\n")
	write("sock_windows.go", "package platform\n\nfunc Setsockopt() {}\n")
	write("listen_linux.go", "package platform\n\nfunc Listen() {}\n")
	write("listen_windows.go", "package platform\n\nfunc Listen() {}\n")
	write("zlisten_windows.go", "package platform\n\nfunc listen() {}\n")
	env := NewEnvironment(t.TempDir(), "example.com/platform")
	models := CollectPackageModels(dir, env)
	if len(models) == 0 {
		t.Fatal("no package models")
	}
	pm := models[0]
	if got := pm.Decls["setsockopt"].XName; got != "setsockopt" {
		t.Errorf("Linux setsockopt XName = %q, want setsockopt", got)
	}
	if got := pm.Decls["Setsockopt"].XName; got != "setsockopt" {
		t.Errorf("Windows Setsockopt XName = %q, want setsockopt", got)
	}
	if got := pm.Decls["Listen"].XName; got != "listen" {
		t.Errorf("Listen XName = %q, want listen", got)
	}
	if got := pm.Decls["listen"].XName; got != "listen_inner" {
		t.Errorf("same-platform listen XName = %q, want listen_inner", got)
	}
}

func TestEmbeddedPromotedMethodRenamesCollidingField(t *testing.T) {
	dir := t.TempDir()
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("go.mod", "module example.com/promo\n")
	write("p.go", "package promo\n\ntype Inner struct{}\nfunc (*Inner) ID() string { return \"\" }\n\ntype Outer struct {\n\t*Inner\n\tid int\n}\n")
	env := NewEnvironment(t.TempDir(), "example.com/promo")
	models := CollectPackageModels(dir, env)
	if len(models) == 0 {
		t.Fatal("no package models")
	}
	ti := models[0].Types["Outer"]
	if ti == nil {
		t.Fatal("Outer missing")
	}
	fi := ti.FieldByGo["id"]
	if fi == nil || fi.XName != "id_field" {
		t.Fatalf("colliding field XName = %+v, want id_field", fi)
	}
}

func TestHostPlatformLayoutAndMethodsWin(t *testing.T) {
	dir := t.TempDir()
	write := func(name, content string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	other := "plan9"
	if runtime.GOOS == "plan9" {
		other = "windows"
	}
	write("go.mod", "module example.com/hostlayout\n")
	// The non-host file sorts first alphabetically. The package model must
	// still prefer the host-active layout and host-active method set.
	write("a_other.go", "//go:build "+other+"\n\npackage hostlayout\n\ntype S struct { A int }\nfunc (s *S) Other() {}\n")
	write("b_host.go", "//go:build "+runtime.GOOS+"\n\npackage hostlayout\n\ntype S struct { A int; B int }\nfunc (s *S) Host() {}\n")
	env := NewEnvironment(t.TempDir(), "example.com/hostlayout")
	models := CollectPackageModels(dir, env)
	if len(models) == 0 {
		t.Fatal("no package models")
	}
	ti := models[0].Types["S"]
	if ti == nil {
		t.Fatal("type S missing")
	}
	if len(ti.Fields) != 2 {
		t.Fatalf("host layout fields = %d, want 2: %+v", len(ti.Fields), ti.Fields)
	}
	if _, ok := ti.Methods["Host"]; !ok {
		t.Errorf("host method Host missing: %v", ti.Methods)
	}
	if _, ok := ti.Methods["Other"]; ok {
		t.Errorf("non-host method Other leaked into host method set: %v", ti.Methods)
	}
}
