package packages

import "testing"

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
