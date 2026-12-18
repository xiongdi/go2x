package project

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

func TestSanitizeModuleName(t *testing.T) {
	cases := map[string]string{
		"example.com/foo": "example_com_foo",
		"1abc":            "_1abc",
		"":                "_",
		"ok_name-1":       "ok_name_1",
	}
	for in, want := range cases {
		if got := SanitizeModuleName(in); got != want {
			t.Errorf("SanitizeModuleName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestTranslateGoMod(t *testing.T) {
	src := "module example.com/tree\r\n\r\ngo 1.24\r\n\r\ntoolchain go1.25.0\r\n"
	got := TranslateGoMod(src, "example.com/tree")
	want := "module example.com/tree\n\nx 0.0.3\n"
	if got != want {
		t.Errorf("TranslateGoMod() = %q, want %q", got, want)
	}
	synth := TranslateGoMod("", "example.com/x")
	if synth != "module example_com_x\n\nx 0.0.3\n" {
		t.Errorf("synthesized go.mod = %q", synth)
	}
}

func TestTranslateFeatures(t *testing.T) {
	src := filepath.Join("..", "..", "fixtures", "features")
	dst := t.TempDir()
	stats, err := Translate(src, dst, "", nil, false)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Packages != 1 || stats.Files != 2 || stats.Modules != 1 {
		t.Fatalf("unexpected stats: %+v", stats)
	}
	if stats.Patches != 0 {
		t.Fatalf("embedded patches applied to unrelated fixture: %d", stats.Patches)
	}
	if _, err := os.Stat(filepath.Join(dst, "src", "x", "build", "read.x")); !os.IsNotExist(err) {
		t.Errorf("embedded patch output should not exist, stat err = %v", err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "features.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	for _, want := range []string{
		"module features\n",
		"export struct Node {",
		"export function (mutable n: &Node).next() -> &Node {",
		"function max_val<T: integer | string>",
		"delete(s, k)",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("features.x missing %q", want)
		}
	}
	if _, err := os.Stat(filepath.Join(dst, "x.mod")); err != nil {
		t.Errorf("missing x.mod: %v", err)
	}
}

func writeTestFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0777); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0666); err != nil {
		t.Fatal(err)
	}
}

func TestTranslateStructFieldMethodAcrossBuildTags(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/tags\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "a_other.go"), "//go:build !wasm\n\npackage tags\n\ntype Handler struct {\n\tstop func()\n}\n\nfunc (h *Handler) Dispose() {\n\th.stop()\n}\n")
	writeTestFile(t, filepath.Join(src, "b_wasm.go"), "//go:build wasm\n\npackage tags\n\ntype Handler struct{}\n\nfunc (*Handler) stop() {}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "a_other.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if strings.Contains(text, "stop_field") || !strings.Contains(text, "stop: () -> unit") {
		t.Errorf("field stop should keep its name across disjoint build tags:\n%s", text)
	}
}

func TestTranslateAsmSymbols(t *testing.T) {
	renames := map[string]string{
		"writeBlocks": "write_blocks",
		"Sum64":       "sum64",
	}
	pkgRenames := map[string]map[string]string{
		"github.com/segmentio/asm/cpu": {"X86": "x86"},
	}
	src := "TEXT ·Sum64(SB), NOSPLIT|NOFRAME, $0-32\n" +
		"\tCALL ·writeBlocks(SB)\n" +
		"\tMOVQ ·primes+0(SB), AX\n" +
		"\tCALL runtime·Sum64(SB)\n" +
		"\tBTL $0x08, github·com∕segmentio∕asm∕cpu·X86+0(SB)\n" +
		"TEXT ·localOnly(SB), $0\n" +
		"\tRET\n"
	want := "TEXT ·sum64(SB), NOSPLIT|NOFRAME, $0-32\n" +
		"\tCALL ·write_blocks(SB)\n" +
		"\tMOVQ ·primes+0(SB), AX\n" +
		"\tCALL runtime·Sum64(SB)\n" +
		"\tBTL $0x08, github·com∕segmentio∕asm∕cpu·x86+0(SB)\n" +
		"TEXT ·localOnly(SB), $0\n" +
		"\tRET\n"
	if got := translateAsmSymbols(src, renames, pkgRenames); got != want {
		t.Errorf("translateAsmSymbols() =\n%s\nwant:\n%s", got, want)
	}
}

func TestTranslateRangeConstAndNamedSliceMake(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/rng\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), `package rng

type BlockMap[T any] []T

type domFrontier BlockMap[[]int]

type Palette []int

func f() int {
	const n = 64
	var df domFrontier
	_ = df
	p := make(Palette, 3)
	_ = p
	s := 0
	for i := range n {
		s += i
	}
	return s
}
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "p.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	for _, want := range []string{
		"let df: DomFrontier = nil",
		"let p = Palette::with_length(3)",
		"for i in 0..<N {",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("p.x missing %q:\n%s", want, text)
		}
	}
}

func TestTranslateAppliesPatchOverlay(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/overlay\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), "package p\n\nfunc Add(a, b int) int {\n\treturn a + b\n}\n")

	// LF-only content in the overlay proves no platform newline conversion is
	// applied to archived bytes.
	patchData := []byte("// hand-fixed overlay\nconst PATCHED = true\n")
	patchFS := fstest.MapFS{
		"manifest.json": &fstest.MapFile{Data: []byte(`{"patches":[{"source":"p.go","target":"p.x","file":"p.x"}]}`)},
		"files/p.x":     &fstest.MapFile{Data: patchData},
	}

	dst := t.TempDir()
	stats, err := TranslateWithOptions(src, dst, Options{PatchFS: patchFS})
	if err != nil {
		t.Fatal(err)
	}
	if stats.Patches != 1 {
		t.Fatalf("stats.Patches = %d, want 1", stats.Patches)
	}
	got, err := os.ReadFile(filepath.Join(dst, "p.x"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, patchData) {
		t.Errorf("patched p.x = %q, want %q", got, patchData)
	}
}

func TestTranslateNoPatches(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/overlay\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), "package p\n\nfunc Add(a, b int) int {\n\treturn a + b\n}\n")

	patchData := []byte("// hand-fixed overlay\n")
	patchFS := fstest.MapFS{
		"manifest.json": &fstest.MapFile{Data: []byte(`{"patches":[{"source":"p.go","target":"p.x","file":"p.x"}]}`)},
		"files/p.x":     &fstest.MapFile{Data: patchData},
	}

	dst := t.TempDir()
	stats, err := TranslateWithOptions(src, dst, Options{PatchFS: patchFS, NoPatches: true})
	if err != nil {
		t.Fatal(err)
	}
	if stats.Patches != 0 {
		t.Fatalf("stats.Patches = %d, want 0 with NoPatches", stats.Patches)
	}
	got, err := os.ReadFile(filepath.Join(dst, "p.x"))
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Equal(got, patchData) {
		t.Error("patched content was written despite NoPatches")
	}
	if !bytes.Contains(got, []byte("add")) {
		t.Errorf("generated p.x does not look translated: %q", got)
	}
}

func TestTranslateVendorPackages(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n\nrequire example.com/dep v0.0.0\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nimport \"example.com/dep\"\n\nfunc Total() int {\n\treturn dep.AddOne(2)\n}\n")
	writeTestFile(t, filepath.Join(src, "vendor", "modules.txt"), "# example.com/dep v0.0.0\n## explicit\nexample.com/dep\n")
	writeTestFile(t, filepath.Join(src, "vendor", "example.com", "dep", "dep.go"), "package dep\n\nfunc AddOne(v int) int {\n\treturn v + 1\n}\n")

	dst := t.TempDir()
	stats, err := Translate(src, dst, "", nil, false)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Skipped != 0 {
		t.Fatalf("unexpected skipped files: %+v", stats)
	}
	appData, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	appText := string(appData)
	for _, want := range []string{`import "example.com/dep"`, "dep::add_one(2)"} {
		if !strings.Contains(appText, want) {
			t.Errorf("app.x missing %q:\n%s", want, appText)
		}
	}
	depData, err := os.ReadFile(filepath.Join(dst, "vendor", "example.com", "dep", "dep.x"))
	if err != nil {
		t.Fatalf("vendored dep.x missing: %v", err)
	}
	if !strings.Contains(string(depData), "export function add_one(") {
		t.Errorf("vendored dep.x not translated with X naming:\n%s", depData)
	}
	modData, err := os.ReadFile(filepath.Join(dst, "vendor", "modules.txt"))
	if err != nil {
		t.Fatalf("vendor/modules.txt missing: %v", err)
	}
	if !strings.Contains(string(modData), "example.com/dep") {
		t.Errorf("vendor/modules.txt changed: %q", modData)
	}
}

func TestTranslateNestedGoMod(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/root\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "root.go"), "package root\n")
	writeTestFile(t, filepath.Join(src, "sub", "go.mod"), "module example.com/sub\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "sub", "sub.go"), "package sub\n")
	writeTestFile(t, filepath.Join(src, "testdata", "fix", "go.mod"), "module example.com/fix\n\ngo 1.17\n")
	writeTestFile(t, filepath.Join(src, "testdata", "fix", "fix.go"), "package fix\n")

	dst := t.TempDir()
	stats, err := Translate(src, dst, "", nil, false)
	if err != nil {
		t.Fatal(err)
	}
	if stats.Modules != 2 {
		t.Errorf("stats.Modules = %d, want 2", stats.Modules)
	}
	rootMod, err := os.ReadFile(filepath.Join(dst, "x.mod"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(rootMod), "x 0.0.3") {
		t.Errorf("root x.mod not converted: %q", rootMod)
	}
	subMod, err := os.ReadFile(filepath.Join(dst, "sub", "x.mod"))
	if err != nil {
		t.Fatal(err)
	}
	subText := strings.ReplaceAll(string(subMod), "\r\n", "\n")
	if !strings.Contains(subText, "module example.com/sub") || !strings.Contains(subText, "x 0.0.3") || strings.Contains(subText, "go 1.24") {
		t.Errorf("nested sub/x.mod not converted: %q", subText)
	}
	fixMod, err := os.ReadFile(filepath.Join(dst, "testdata", "fix", "x.mod"))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(fixMod), "go 1.17") {
		t.Errorf("testdata fixture go.mod should stay verbatim: %q", fixMod)
	}
}

func TestTranslateImportedScalarZeroAndAltStdlibName(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nimport (\n\t\"strings\"\n\t\"time\"\n)\n\nfunc F() time.Duration {\n\tvar d time.Duration\n\t_ = strings.SplitN(\"a:b\", \":\", 2)\n\treturn d\n}\n")
	xroot := t.TempDir()
	writeTestFile(t, filepath.Join(xroot, "src", "time", "time.x"), "module time\n\nexport type Duration = int64\n")
	writeTestFile(t, filepath.Join(xroot, "src", "strings", "strings.x"), "module strings\n\nexport function split_n(s: string, sep: string, n: integer) -> [string] {\n\treturn nil\n}\n")
	dst := t.TempDir()
	if _, err := TranslateWithOptions(src, dst, Options{XRoot: xroot}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	for _, want := range []string{"let d: time::Duration = 0", "strings::split_n("} {
		if !strings.Contains(text, want) {
			t.Errorf("app.x missing %q:\n%s", want, text)
		}
	}
}

func TestTranslateElidedPointerLiteral(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\ntype T struct {\n\tName string\n}\n\nfunc F() []*T {\n\treturn []*T{{Name: \"x\"}}\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "&T {") {
		t.Errorf("elided pointer literal not emitted as &T{...}:\n%s", text)
	}
	if strings.Contains(text, "*T {") {
		t.Errorf("elided pointer literal emitted as *T{...}:\n%s", text)
	}
}

func TestTranslateNamedResultExplicitReturn(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), "package p\n\ntype T struct{}\n\nfunc New() (t *T) {\n\tdefer func() {\n\t\tif t == nil {\n\t\t\tt = nil\n\t\t}\n\t}()\n\treturn &T{}\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "p.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "t = &T {}") || !strings.Contains(text, "return t") {
		t.Errorf("explicit return did not assign named result before defers:\n%s", text)
	}
}

func TestTranslateAnonymousStructFieldNoCollision(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/anon\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), "package p\n\ntype T struct{}\n\nfunc (T) Format() {}\n\nfunc Use() string {\n\titems := []struct {\n\t\tname   string\n\t\tformat string\n\t}{{\"a\", \"b\"}}\n\treturn items[0].format\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "p.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "items[0].format") {
		t.Errorf("anonymous struct field selector renamed incorrectly:\n%s", text)
	}
	if strings.Contains(text, "format_field") {
		t.Errorf("unexpected format_field collision suffix:\n%s", text)
	}
}

func TestTranslateBitclearShiftNoConstCast(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/bits\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "types_a.go"), "package bits\n\ntype FdSet struct {\n\tBits [16]int64\n}\n")
	writeTestFile(t, filepath.Join(src, "types_z.go"), "package bits\n\ntype FdSet struct {\n\tBits [64]int32\n}\n")
	writeTestFile(t, filepath.Join(src, "fdset.go"), "package bits\n\nfunc (fds *FdSet) Clear(fd int) {\n\tfds.Bits[fd/64] &^= 1 << (uintptr(fd) % 64)\n}\n\nfunc Mask(x int32) int32 {\n\tx &^= 1 << 3\n\treturn x\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "fdset.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "fds.bits[fd / 64] &= ~(1 <<") {
		t.Errorf("non-constant shift should not be cast to inferred platform width:\n%s", text)
	}
	if strings.Contains(text, "fds.bits[fd / 64] &= ~((1 <<") && strings.Contains(text, "as int32)") {
		t.Errorf("non-constant shift unexpectedly cast:\n%s", text)
	}
	if !strings.Contains(text, "x &= ~(1 << 3 as int32)") {
		t.Errorf("constant shift should keep its cast:\n%s", text)
	}
}

func TestTranslateUnsafeSizeofBitclearType(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nimport \"unsafe\"\n\nfunc NewPage[T any]() uintptr {\n\tconst pageSize = 4096\n\treturn (unsafe.Sizeof(*new(T)) + pageSize - 1) &^ (pageSize - 1)\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "as uintptr") {
		t.Errorf("unsafe.Sizeof bitclear should cast to uintptr:\n%s", text)
	}
	if strings.Contains(text, "as integer") {
		t.Errorf("unsafe.Sizeof bitclear should not cast to integer:\n%s", text)
	}
}

func TestTranslateTreePaths(t *testing.T) {
	src := filepath.Join("..", "..", "fixtures", "tree")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"x/helper/helper.x", "xfmt/formatter.x", "app/main.x", "x.mod"} {
		if _, err := os.Stat(filepath.Join(dst, filepath.FromSlash(rel))); err != nil {
			t.Errorf("missing %s: %v", rel, err)
		}
	}
}
