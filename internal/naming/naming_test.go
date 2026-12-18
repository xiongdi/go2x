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
		{"in", "in_"},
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
	if got := u.Fresh("x"); got != "x_1" {
		t.Errorf("got %q", got)
	}
	if got := u.Fresh("x"); got != "x_2" {
		t.Errorf("got %q", got)
	}
	if got := u.Fresh("y"); got != "y" {
		t.Errorf("got %q", got)
	}
}

