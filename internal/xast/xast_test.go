package xast

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseSchema(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "hello.go")
	src := "// hi\npackage hello\n\nimport \"fmt\"\n\nfunc Add(a, b int) int { return a + b }\n"
	if err := os.WriteFile(file, []byte(src), 0644); err != nil {
		t.Fatal(err)
	}
	n, err := ParseFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if Kind(n) != "File" {
		t.Fatalf("root kind = %s", Kind(n))
	}
	if n.Node("name").Str("name") != "hello" {
		t.Fatalf("package name mismatch")
	}
	decls := n.List("decls")
	if len(decls) != 2 {
		t.Fatalf("decls = %d", len(decls))
	}
	if Kind(decls[0]) != "GenDecl" || TokStr(decls[0], "tok") != "import" {
		t.Fatalf("first decl = %s tok=%s", Kind(decls[0]), TokStr(decls[0], "tok"))
	}
	if Kind(decls[1]) != "FuncDecl" {
		t.Fatalf("second decl = %s", Kind(decls[1]))
	}
	if !n.Has("file_start") || !n.Has("scope") {
		t.Fatalf("missing File schema keys")
	}
}

func TestAllFixturesParse(t *testing.T) {
	root := filepath.Join("..", "..", "fixtures")
	count := 0
	err := filepath.Walk(root, func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if info.IsDir() || !strings.HasSuffix(path, ".go") {
			return nil
		}
		n, err := ParseFile(path)
		if err != nil {
			t.Errorf("parse %s: %v", path, err)
			return nil
		}
		if Kind(n) != "File" {
			t.Errorf("%s: kind %s", path, Kind(n))
		}
		count++
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if count == 0 {
		t.Fatal("no fixture files found")
	}
}
