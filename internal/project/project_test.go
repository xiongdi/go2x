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
		"export function (n: &Node).next() -> &Node {",
		"function max_val<T: integer | string>",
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

func TestTranslateImportedValueCollisionNames(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nimport (\n\t\"flags\"\n\t\"rtty\"\n)\n\nfunc F() bool {\n\t_ = rtty.Type\n\treturn flags.Bool(true)\n}\n")
	xroot := t.TempDir()
	writeTestFile(t, filepath.Join(xroot, "src", "rtty", "rtty.x"), "module rtty\n\nexport let mutable type_val: integer\n")
	writeTestFile(t, filepath.Join(xroot, "src", "flags", "flags.x"), "module flags\n\nexport function bool_val(b: boolean) -> boolean {\n\treturn b\n}\n")
	dst := t.TempDir()
	if _, err := TranslateWithOptions(src, dst, Options{XRoot: xroot}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	for _, want := range []string{"rtty::type_val", "flags::bool_val(true)"} {
		if !strings.Contains(text, want) {
			t.Errorf("app.x missing %q:\n%s", want, text)
		}
	}
}

func TestTranslateBlankTopFuncsAndTypedConstBitClear(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nconst M uint32 = 0xfeedface\n\nfunc _() {\n\tvar x [1]struct{}\n\t_ = x[0]\n}\n\nfunc _() {\n\tvar x [1]struct{}\n\t_ = x[0]\n}\n\nfunc F() uint32 { return M &^ 1 }\n\ntype Mode uint32\n\nfunc G(m Mode) Mode {\n\tm &^= 0222\n\treturn m\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if strings.Count(text, "function unused_") != 2 {
		t.Errorf("want two unique blank top-level function names:\n%s", text)
	}
	if !strings.Contains(text, "M & ~(1 as uint32)") {
		t.Errorf("typed const bit-clear did not cast mask operand to uint32:\n%s", text)
	}
	if !strings.Contains(text, "m &= ~(0222 as Mode)") {
		t.Errorf("named-type bit-clear assignment did not cast mask operand:\n%s", text)
	}
}

func TestTranslateImportedNamedTypeBitClear(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "stat", "mode.go"), "package stat\n\ntype FileMode uint32\n\nconst ReadOnly FileMode = 0444\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nimport \"example.com/app/stat\"\n\nfunc Clear(m *stat.FileMode) {\n\t*m &^= 0222\n\t*m &= 0777\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "~((0222) as stat::FileMode)") && !strings.Contains(text, "~(0222 as stat::FileMode)") {
		t.Errorf("imported named-type bit-clear did not cast mask operand:\n%s", text)
	}
}

func TestTranslateRangeSeqThroughLocalFunctionResultOwner(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/rangeowner\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "inspector", "cursor.go"), "package inspector\n\nimport \"iter\"\n\ntype Cursor struct{}\n\nfunc (Cursor) Preorder() iter.Seq[Cursor] { return nil }\n")
	writeTestFile(t, filepath.Join(src, "modernize", "next.go"), "package modernize\n\nimport (\n\t\"iter\"\n\t\"example.com/rangeowner/inspector\"\n)\n\nfunc next() iter.Seq[inspector.Cursor] { return nil }\n")
	writeTestFile(t, filepath.Join(src, "modernize", "use.go"), "package modernize\n\nfunc use() {\n\tfor c := range next() {\n\t\tfor d := range c.Preorder() {\n\t\t\t_ = d\n\t\t}\n\t}\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "modernize", "use.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "for d in c.preorder()") {
		t.Errorf("range over returned iter.Seq was not lowered as iterator loop:\n%s", text)
	}
	if strings.Contains(text, "0..<c.preorder") {
		t.Errorf("range over returned iter.Seq was lowered to integer index loop:\n%s", text)
	}
}

func TestTranslateDefinedTypeOverNamedStructPromotion(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/app\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "bio", "bio.go"), "package bio\n\ntype Inner struct{}\n\nfunc (Inner) Read(p []byte) (int, error) { return 0, nil }\n\ntype Reader struct {\n\t*Inner\n}\n")
	writeTestFile(t, filepath.Join(src, "load", "load.go"), "package load\n\nimport \"example.com/app/bio\"\n\ntype xBiobuf bio.Reader\n\nfunc (f *xBiobuf) Run(p []byte) (int, error) {\n\treturn f.Read(p)\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "load", "load.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "f.inner.read(p)") {
		t.Errorf("defined type over named struct did not forward promoted method through embedded field:\n%s", text)
	}
}

func TestTranslateCapturedForLoopVariablePerIteration(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/loopvar\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\nfunc F() int {\n\tf := func() int { return 0 }\n\tfor i := 0; i < 3; i++ {\n\t\tf = func() int { return i }\n\t}\n\treturn f()\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	for _, want := range []string{"let mutable i_iter_0 = i", "return i_iter_0", "i_next_0 += 1", "i = i_next_0"} {
		if !strings.Contains(text, want) {
			t.Errorf("app.x missing %q for captured loop variable:\n%s", want, text)
		}
	}
	if strings.Contains(text, "i_iter_0 += 1") {
		t.Errorf("loop post mutated closure-captured iteration variable:\n%s", text)
	}
}

func TestTranslateAmbiguousEmbeddedMethodsOmitted(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/ambiguous\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "oslike", "file.go"), `package oslike

type file struct{}

func (f *file) Read(p []byte) (int, error) { return 0, nil }
func (f *file) WriteTo(w any) (int64, error) { return 0, nil }

type noWriteTo struct{}

func (noWriteTo) WriteTo(w any) (int64, error) { return 0, nil }

type fileWithoutWriteTo struct {
	noWriteTo
	*file
}
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "oslike", "file.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if strings.Contains(text, "FileWithoutWriteTo).write_to(") {
		t.Errorf("ambiguous embedded WriteTo wrapper was emitted:\n%s", text)
	}
	if !strings.Contains(text, "FileWithoutWriteTo).read(") {
		t.Errorf("unambiguous embedded Read wrapper missing:\n%s", text)
	}
}

func TestTranslateMethodExpressions(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/methodexpr\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), `package app

type Limit int

func (l Limit) neg() Limit { return -l }

type pointer struct {
	value int
}

func (p *pointer) reset() { p.value = 0 }

var valueMethod = Limit.neg
var pointerMethod = (*pointer).reset
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "Limit::neg") {
		t.Errorf("value method expression not emitted as static type path:\n%s", text)
	}
	if !strings.Contains(text, "(&Pointer)::reset") {
		t.Errorf("pointer method expression not emitted as static type path:\n%s", text)
	}
	if strings.Contains(text, "Limit.neg") || strings.Contains(text, "(*Pointer).reset") {
		t.Errorf("method expression emitted as value selector:\n%s", text)
	}
}

func TestTranslateEmbeddedExternalUnexportedMemberSkipped(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/embedvis\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "ext", "client.go"), `package ext

type Client struct {
	name string
}

func (c *Client) hidden() string { return c.name }
`)
	writeTestFile(t, filepath.Join(src, "app", "app.go"), `package app

import "example.com/embedvis/ext"

type base struct {
	name string
}

func (b *base) hidden() string { return b.name }

type client struct {
	*ext.Client
	*base
}

func (c *client) ReadName() string { return c.name }
func (c *client) ReadHidden() string { return c.hidden() }
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app", "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "c.base.name") {
		t.Errorf("selector did not resolve same-package embedded field:\n%s", text)
	}
	if strings.Contains(text, "c.client.name") {
		t.Errorf("selector resolved inaccessible external embedded field:\n%s", text)
	}
	if !strings.Contains(text, "base.hidden()") {
		t.Errorf("wrapper did not forward same-package embedded method:\n%s", text)
	}
	if !strings.Contains(text, "c.hidden()") {
		t.Errorf("call did not use promoted wrapper for same-package embedded method:\n%s", text)
	}
	if strings.Contains(text, "client.hidden()") {
		t.Errorf("call resolved inaccessible external embedded method:\n%s", text)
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

func TestTranslateReadabilitySyntax(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/readable\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), `package readable

type Age int

type Years = Age

const (
	Zero = iota
	One
)

type node struct {
	next *node
}

func (n *node) Next() *node {
	n.next = &node{}
	return n.next
}

func (n *node) Reset() {
	n = nil
}

func classify(v any) string {
	switch x := v.(type) {
	case int:
		return "int"
	case string, []byte:
		return "s"
	case bool:
		_ = x
		return "bool"
	default:
		_ = x
		return "other"
	}
}

func values(n int) string {
	switch n {
	case 1, 2, 3:
		return "small"
	default:
		return "big"
	}
}

func labels() int {
	total := 0
outer:
	for i := 0; i < 3; i++ {
		for j := 0; j < 3; j++ {
			if j == 1 {
				continue outer
			}
			if i == 2 {
				goto done
			}
			total += i + j
		}
	}
done:
	return total
}

func slices(s []int) []int {
	return s[1 : len(s)-1]
}

func containers() ([]int, map[string]int) {
	a := make([]int, 0)
	b := []int{1, 2}
	c := map[string]int{"x": 1}
	d := make(map[string]int)
	_ = d
	return append(a, b...), c
}

func launch(ch chan int) {
	go func() {
		ch <- 1
	}()
}

func modify(a int, b int) int {
	a++
	return a + b
}

func complexTypes(x complex64, y complex128) (complex64, complex128) {
	return x, y
}

func publicUse() int {
	public := 1
	return public
}

func allocate(u *node) (*node, *node) {
	return new(node), new(*u)
}

func bounded(s []int) []int {
	for i := range 3 {
		_ = s[i:2:3]
	}
	return s
}

type embedded struct {
	n int
}

func (e *embedded) double() int {
	return e.n * 2
}

type wrapper struct {
	embedded
}

func (w *wrapper) calc() int {
	return w.double()
}
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	for _, want := range []string{
		"export newtype Age = integer",
		"export alias Years = Age",
		"when v is type {",
		"string, [byte] => {",
		"boolean as x => {",
		"1, 2, 3 => {",
		"label outer:",
		"continue outer",
		"label done:",
		"jump done",
		"s[1..<s.length() - 1]",
		"[integer]::with_length(0)",
		"[integer] { 1, 2 }",
		`{string: integer} { "x": 1 }`,
		"{string: integer}::new()",
		"concurrently {\n",
		"ch.send(1)",
		"(n: &Node).next()",
		"(mutable n: &Node).reset()",
		"modify(mutable a: integer, b: integer)",
		"complex64",
		"complex128",
		"let public = 1",
		"&Node {}",
		"new(*u)",
		"for i in 0..<3",
		"s[i..<2].with_max_capacity(3)",
		"const ZERO = 0",
		"const ONE = 1",
		"export embedded: Embedded",
		"w.double()",
	} {
		if !strings.Contains(text, want) {
			t.Errorf("app.x missing %q:\n%s", want, text)
		}
	}
	for _, bad := range []string{
		"label '",
		"continue '",
		"jump '",
		"when v is {",
		"complex32",
		"iota",
		"w.embedded.double()",
		"([integer])",
		"({string: integer})",
		"concurrently { function()",
		"(1 | 2)",
		"&(&u)",
	} {
		if strings.Contains(text, bad) {
			t.Errorf("app.x still contains %q:\n%s", bad, text)
		}
	}
}

func TestTranslateFloatingDirectives(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/linknames\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), `package linknames

import "unsafe"

//go:cgo_export_static main

//go:linkname _cgo_init _cgo_init
//go:linkname _cgo_yield _cgo_yield

var (
	_cgo_init  unsafe.Pointer
	_cgo_yield unsafe.Pointer
)

// doc comment
//go:linkname iscgo runtime.iscgo
var iscgo bool

func f() {
	//go:linkname fake runtime.fake
}
`)
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := strings.ReplaceAll(string(data), "\r\n", "\n")
	for _, want := range []string{
		"//x:cx_export_static main",
		"//x:linkname cx_init _cx_init",
		"//x:linkname cx_yield _cx_yield",
		"//x:linkname iscx runtime.iscx",
	} {
		if got := strings.Count(text, want); got != 1 {
			t.Errorf("app.x contains %q %d times, want 1:\n%s", want, got, text)
		}
	}
	if strings.Contains(text, "fake") {
		t.Errorf("app.x leaked function-body directive:\n%s", text)
	}
}

func TestTranslatePromotedMethodFieldCollisionConsistent(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/promofield\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package app\n\ntype Inner struct{}\n\nfunc (Inner) Elem() int { return 0 }\n\ntype Outer struct {\n\tInner\n\tElem int\n}\n\nfunc Use(o Outer) int {\n\to.Elem = 1\n\treturn o.Elem\n}\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	for _, want := range []string{"export elem_field: integer", "o.elem_field = 1", "return o.elem_field"} {
		if !strings.Contains(text, want) {
			t.Errorf("app.x missing %q:\n%s", want, text)
		}
	}
}

func TestTranslateEmbedDirectiveFilePatterns(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/assets\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "app.go"), "package assets\n\nimport _ \"embed\"\n\n//go:embed doc.go other/*.go plain.txt\nvar assets string\n")
	dst := t.TempDir()
	if _, err := Translate(src, dst, "", nil, false); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dst, "app.x"))
	if err != nil {
		t.Fatal(err)
	}
	text := string(data)
	if !strings.Contains(text, "//x:embed doc.x other/*.x plain.txt") {
		t.Errorf("embed directive did not rewrite .go patterns to .x:\n%s", text)
	}
}

func TestTranslateUnderscoreLiteralKeyAndCgoString(t *testing.T) {
	src := t.TempDir()
	writeTestFile(t, filepath.Join(src, "go.mod"), "module example.com/keys\n\ngo 1.24\n")
	writeTestFile(t, filepath.Join(src, "p.go"), "package p\n\nconst pragma = \"go:cgo_unsafe_args\"\nconst table = \"forfuncgogoto\"\n\ntype T struct{ _32bit int }\n\nfunc Use() T {\n\treturn T{_32bit: 1}\n}\n")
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
		"struct T {\n    _32bit: integer,\n}",
		"T { _32bit: 1 }",
		`"go:cx_unsafe_args"`,
		`"forfuncgogoto"`,
	} {
		if !strings.Contains(text, want) {
			t.Errorf("p.x missing %q:\n%s", want, text)
		}
	}
}
