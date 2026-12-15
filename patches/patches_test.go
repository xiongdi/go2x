package patches

import (
	"bytes"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

func mapFS(manifest string, files map[string][]byte) fstest.MapFS {
	fsys := fstest.MapFS{
		"manifest.json": &fstest.MapFile{Data: []byte(manifest)},
	}
	for name, data := range files {
		fsys[name] = &fstest.MapFile{Data: data}
	}
	return fsys
}

func TestLoadDerivesTarget(t *testing.T) {
	fsys := mapFS(`{
		"patches": [
			{"source": "src/go/build/read.go", "file": "src/x/build/read.x"},
			{"source": "src/foo/bar.go", "target": "custom/baz.x", "file": "src/x/build/read.x"}
		]
	}`, map[string][]byte{
		"files/src/x/build/read.x": []byte("archived"),
	})
	m, err := Load(fsys)
	if err != nil {
		t.Fatal(err)
	}
	if len(m.Patches) != 2 {
		t.Fatalf("got %d patches, want 2", len(m.Patches))
	}
	if got, want := m.Patches[0].Target, "src/x/build/read.x"; got != want {
		t.Errorf("derived target = %q, want %q", got, want)
	}
	if got, want := m.Patches[1].Target, "custom/baz.x"; got != want {
		t.Errorf("explicit target = %q, want %q", got, want)
	}
}

func TestLoadErrors(t *testing.T) {
	existing := map[string][]byte{"files/a.x": []byte("a")}
	cases := []struct {
		name     string
		manifest string
		files    map[string][]byte
		want     string
	}{
		{
			name:     "malformed json",
			manifest: `{"patches": [`,
			files:    existing,
			want:     "parse manifest.json",
		},
		{
			name:     "missing archived file",
			manifest: `{"patches":[{"source":"a.go","target":"a.x","file":"missing.x"}]}`,
			files:    existing,
			want:     "does not exist",
		},
		{
			name:     "empty source",
			manifest: `{"patches":[{"source":"","target":"a.x","file":"a.x"}]}`,
			files:    existing,
			want:     "source is empty",
		},
		{
			name:     "empty file",
			manifest: `{"patches":[{"source":"a.go","target":"a.x","file":""}]}`,
			files:    existing,
			want:     "file is empty",
		},
		{
			name:     "absolute target",
			manifest: `{"patches":[{"source":"a.go","target":"/tmp/a.x","file":"a.x"}]}`,
			files:    existing,
			want:     "absolute",
		},
		{
			name:     "windows drive target",
			manifest: `{"patches":[{"source":"a.go","target":"C:/tmp/a.x","file":"a.x"}]}`,
			files:    existing,
			want:     "absolute",
		},
		{
			name:     "dotdot target",
			manifest: `{"patches":[{"source":"a.go","target":"../a.x","file":"a.x"}]}`,
			files:    existing,
			want:     "escapes the root",
		},
		{
			name:     "dotdot source derives escaping target",
			manifest: `{"patches":[{"source":"../a.go","file":"a.x"}]}`,
			files:    existing,
			want:     "escapes the root",
		},
		{
			name:     "backslash target",
			manifest: `{"patches":[{"source":"a.go","target":"src\\a.x","file":"a.x"}]}`,
			files:    existing,
			want:     "backslash",
		},
		{
			name:     "dotdot file",
			manifest: `{"patches":[{"source":"a.go","target":"a.x","file":"../a.x"}]}`,
			files:    existing,
			want:     "escapes the root",
		},
		{
			name:     "directory as archived file",
			manifest: `{"patches":[{"source":"a.go","target":"a.x","file":"dir"}]}`,
			files:    map[string][]byte{"files/dir/keep.x": []byte("x")},
			want:     "is a directory",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Load(mapFS(tc.manifest, tc.files))
			if err == nil {
				t.Fatal("Load succeeded, want error")
			}
			if !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("error %q does not contain %q", err, tc.want)
			}
		})
	}
}

func TestCheckRelPath(t *testing.T) {
	valid := []string{"a", "src/x/build/read.x", "src/internal/trace/testdata/testprog/gc-stress.x"}
	for _, p := range valid {
		if err := checkRelPath("target", p); err != nil {
			t.Errorf("checkRelPath(%q) = %v, want nil", p, err)
		}
	}
	invalid := []string{"", ".", "..", "../x", "/abs/x", `C:\abs\x`, "C:rel", "a//b", "a/./b", "a/", `a\b`}
	for _, p := range invalid {
		if err := checkRelPath("target", p); err == nil {
			t.Errorf("checkRelPath(%q) = nil, want error", p)
		}
	}
}

func TestApplyWritesVerbatim(t *testing.T) {
	// Mixed line endings and a NUL byte prove Apply does not transform text.
	deep := []byte("package demo\r\n\r\nconst A = 1\n\x00binary\n")
	top := []byte("// top\n")
	fsys := mapFS(`{
		"patches": [
			{"source": "a.go", "target": "pkg/deep/out.x", "file": "archived/deep.x"},
			{"source": "b.go", "target": "top.x", "file": "archived/top.x"}
		]
	}`, map[string][]byte{
		"files/archived/deep.x": deep,
		"files/archived/top.x":  top,
	})
	dst := t.TempDir()
	n, err := Apply(fsys, dst)
	if err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Fatalf("applied %d patches, want 2", n)
	}
	for rel, want := range map[string][]byte{
		"pkg/deep/out.x": deep,
		"top.x":          top,
	} {
		got, err := os.ReadFile(filepath.Join(dst, filepath.FromSlash(rel)))
		if err != nil {
			t.Fatalf("read %s: %v", rel, err)
		}
		if !bytes.Equal(got, want) {
			t.Errorf("%s content = %q, want %q", rel, got, want)
		}
	}
	if _, err := os.Stat(filepath.Join(dst, "pkg", "deep")); err != nil {
		t.Errorf("nested target directory missing: %v", err)
	}
}

func TestManifestApplyRevalidatesTargets(t *testing.T) {
	fsys := mapFS(`{"patches":[]}`, map[string][]byte{"files/a.x": []byte("a")})
	m := Manifest{Patches: []Patch{{Source: "a.go", Target: "../escape.x", File: "a.x"}}}
	if _, err := m.Apply(fsys, t.TempDir()); err == nil {
		t.Fatal("Apply accepted an escaping target")
	}
}

func TestEmbeddedArchive(t *testing.T) {
	m, err := Load(FS())
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"src/go/build/read.go":                              "src/x/build/read.x",
		"src/go/internal/gcimporter/gcimporter_test.go":     "src/x/internal/gcimporter/gcimporter_test.x",
		"src/go/parser/interface.go":                        "src/x/parser/interface.x",
		"src/go/parser/parser_test.go":                      "src/x/parser/parser_test.x",
		"src/go/types/check_test.go":                        "src/x/types/check_test.x",
		"src/go/build/build_test.go":                        "src/x/build/build_test.x",
		"src/cmd/compile/internal/syntax/error_test.go":     "src/cmd/compile/internal/syntax/error_test.x",
		"src/cmd/compile/internal/syntax/parser_test.go":    "src/cmd/compile/internal/syntax/parser_test.x",
		"src/cmd/compile/internal/syntax/scanner_test.go":   "src/cmd/compile/internal/syntax/scanner_test.x",
		"src/cmd/compile/internal/types2/api_test.go":       "src/cmd/compile/internal/types2/api_test.x",
		"src/cmd/compile/internal/types2/check_test.go":     "src/cmd/compile/internal/types2/check_test.x",
		"src/cmd/compile/internal/types2/issues_test.go":    "src/cmd/compile/internal/types2/issues_test.x",
		"src/internal/trace/trace_test.go":                  "src/internal/trace/trace_test.x",
		"src/internal/trace/testdata/testprog/gc-stress.go": "src/internal/trace/testdata/testprog/gc-stress.x",
		"src/internal/types/errors/codes_test.go":           "src/internal/types/errors/codes_test.x",
		"src/runtime/metrics/description.go":                "src/runtime/metrics/description.x",
		"src/runtime/metrics/doc.go":                        "src/runtime/metrics/doc.x",
		"src/crypto/internal/fips140test/entropy_test.go":   "src/crypto/internal/fips140test/entropy_test.x",
	}
	got := make(map[string]string, len(m.Patches))
	for _, p := range m.Patches {
		got[p.Source] = p.Target
		if p.Target == "" {
			t.Errorf("embedded entry %s has empty target", p.Source)
		}
		if _, err := fs.ReadFile(FS(), embedFilePath(p.File)); err != nil {
			t.Errorf("embedded file for %s: %v", p.Source, err)
		}
	}
	for source, target := range want {
		if got[source] != target {
			t.Errorf("embedded entry %s target = %q, want %q", source, got[source], target)
		}
	}
	if len(m.Patches) < len(want) {
		t.Errorf("embedded manifest has %d entries, want at least %d", len(m.Patches), len(want))
	}
}
