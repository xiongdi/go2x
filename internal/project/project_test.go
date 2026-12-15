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
