package naming

import "testing"

func TestSnakeAndVariants(t *testing.T) {
	cases := []struct {
		in       string
		snake    string
		shouting string
		pascal   string
	}{
		{"ParseInt", "parse_int", "PARSE_INT", "ParseInt"},
		{"URLPath", "url_path", "URL_PATH", "URLPath"},
		{"IOError", "io_error", "IO_ERROR", "IOError"},
		{"HTTPServer", "http_server", "HTTP_SERVER", "HTTPServer"},
		{"UTF8", "utf8", "UTF8", "UTF8"},
		{"NaN", "nan", "NAN", "NaN"},
		{"IsNaN", "is_nan", "IS_NAN", "IsNaN"},
		{"IntN", "int_n", "INT_N", "IntN"},
		{"makeN", "make_n", "MAKE_N", "MakeN"},
		{"sendmsgN", "sendmsg_n", "SENDMSG_N", "SendmsgN"},
		{"ABc", "a_bc", "A_BC", "ABc"},
		{"ABCd", "ab_cd", "AB_CD", "ABCd"},
		{"_embedded", "embedded", "EMBEDDED", "Embedded"},
		{"mode_", "mode_", "MODE_", "Mode_"},
		{"constant_", "constant_", "CONSTANT_", "Constant_"},
	}
	for _, tc := range cases {
		if got := Snake(tc.in); got != tc.snake {
			t.Errorf("Snake(%q) = %q, want %q", tc.in, got, tc.snake)
		}
		if got := Shouting(tc.in); got != tc.shouting {
			t.Errorf("Shouting(%q) = %q, want %q", tc.in, got, tc.shouting)
		}
		if got := Pascal(tc.in); got != tc.pascal {
			t.Errorf("Pascal(%q) = %q, want %q", tc.in, got, tc.pascal)
		}
	}
}

func TestSafeIdentAndTypes(t *testing.T) {
	cases := []struct {
		in   string
		safe string
	}{
		{"if", "if_"},
		{"in", "in"},
		{"type", "type_"},
		{"", "_"},
		{"1abc", "_1abc"},
		{"value", "value"},
	}
	for _, tc := range cases {
		if got := SafeIdent(tc.in); got != tc.safe {
			t.Errorf("SafeIdent(%q) = %q, want %q", tc.in, got, tc.safe)
		}
	}
	if got := TypeXName("Error"); got != "ErrorValue" {
		t.Errorf("TypeXName(Error) = %q", got)
	}
	if got := TypeXName("String"); got != "StringValue" {
		t.Errorf("TypeXName(String) = %q", got)
	}
	if got := TypeXName("Node"); got != "Node" {
		t.Errorf("TypeXName(Node) = %q", got)
	}
	if got := SnakeKind("const", "maxItems"); got != "MAX_ITEMS" {
		t.Errorf("SnakeKind const = %q", got)
	}
	if got := SnakeKind("method", "WriteString"); got != "write_string" {
		t.Errorf("SnakeKind method = %q", got)
	}
	if got := ModuleAlias("example.com/foo"); got != "foo" {
		t.Errorf("ModuleAlias = %q", got)
	}
}

func TestUniqueNames(t *testing.T) {
	u := NewUniqueNames(map[string]bool{"x": true})
	if got := u.Fresh("x"); got != "x_inner" {
		t.Errorf("got %q", got)
	}
	if got := u.Fresh("x"); got != "x_inner_2" {
		t.Errorf("got %q", got)
	}
	if got := u.Fresh("y"); got != "y" {
		t.Errorf("got %q", got)
	}
}

func TestReadabilityKeywordAndComplexNames(t *testing.T) {
	if len(XKeywords) != 39 {
		t.Errorf("XKeywords has %d entries, want 39", len(XKeywords))
	}
	if XKeywords["public"] {
		t.Error("public must no longer be an X keyword")
	}
	if !XKeywords["newtype"] {
		t.Error("newtype must be an X keyword")
	}
	for in, want := range map[string]string{
		"public":     "public",
		"newtype":    "newtype_",
		"loop":       "loop_",
		"complex64":  "complex64",
		"complex128": "complex128",
	} {
		if got := SafeIdent(in); got != want {
			t.Errorf("SafeIdent(%q) = %q, want %q", in, got, want)
		}
	}
	if got := BuiltinTypeMap["complex64"]; got != "complex64" {
		t.Errorf("BuiltinTypeMap[complex64] = %q, want complex64", got)
	}
	if got := BuiltinTypeMap["complex128"]; got != "complex128" {
		t.Errorf("BuiltinTypeMap[complex128] = %q, want complex128", got)
	}
	if _, ok := BuiltinTypeMap["complex32"]; ok {
		t.Error("BuiltinTypeMap must not map to removed complex32")
	}
}

func TestCgoIdentifierRename(t *testing.T) {
	cases := map[string]string{
		"callCgoMmap":     "callCxMmap",
		"SetCgoTraceback": "SetCxTraceback",
		"CGO_ENABLED":     "CX_ENABLED",
		"gccgo":           "gccgo",
		"gcgort":          "gcgort",
		"gccgoFrontend":   "gccgoFrontend",
		"m_cgoCallers":    "m_cxCallers",
	}
	for in, want := range cases {
		if got := ReplaceCgoIdent(in); got != want {
			t.Errorf("ReplaceCgoIdent(%q) = %q, want %q", in, got, want)
		}
	}
	if got := TypeXName("CgoCallers"); got != "CxCallers" {
		t.Errorf("TypeXName(CgoCallers) = %q, want CxCallers", got)
	}
}

func TestSnakeKindFieldLeadingUnderscore(t *testing.T) {
	if got := SnakeKind("field", "_32bit"); got != "_32bit" {
		t.Errorf("SnakeKind(field, _32bit) = %q, want _32bit", got)
	}
	if got := SnakeKind("field", "Type"); got != "type" {
		t.Errorf("SnakeKind(field, Type) = %q, want type", got)
	}
}

func TestReplaceCgoIdentInStringWordBoundary(t *testing.T) {
	cases := map[string]string{
		"go:cgo_unsafe_args": "go:cx_unsafe_args",
		"forfuncgogoto":      "forfuncgogoto",
		"gccgo":              "gccgo",
		"runtime/cgo":        "runtime/cx",
		"#cgo CFLAGS":        "#cx CFLAGS",
	}
	for in, want := range cases {
		if got := ReplaceCgoIdentInString(in); got != want {
			t.Errorf("ReplaceCgoIdentInString(%q) = %q, want %q", in, got, want)
		}
	}
}
