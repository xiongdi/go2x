// Package naming implements Go -> X identifier and module naming rules.
package naming

import (
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"
)

// XKeywords is the exact keyword table of the X compiler
// (src/cmd/compile/internal/syntax/x_scanner.x).
var XKeywords = map[string]bool{
	"alias": true, "and": true, "as": true, "break": true, "concurrently": true,
	"const": true, "continue": true, "defer": true, "else": true, "export": true,
	"extends": true, "extern": true, "false": true, "for": true, "function": true,
	"if": true, "import": true, "in": true, "interface": true, "is": true,
	"jump": true, "label": true, "let": true, "loop": true, "module": true,
	"mutable": true, "newtype": true, "nil": true, "not": true, "or": true, "private": true,
	"race": true, "return": true, "struct": true, "true": true, "type": true,
	"wait": true, "when": true, "while": true,
}

// EscapeKeywords excludes contextual "in", which X accepts in member and
// binding positions.
var EscapeKeywords = func() map[string]bool {
	m := make(map[string]bool, len(XKeywords))
	for k := range XKeywords {
		if k != "in" {
			m[k] = true
		}
	}
	return m
}()

var BuiltinTypeNames = map[string]bool{
	"bool": true, "byte": true, "complex64": true, "complex128": true,
	"error": true, "float32": true, "float64": true, "int": true,
	"int8": true, "int16": true, "int32": true, "int64": true,
	"rune": true, "string": true, "uint": true, "uint8": true,
	"uint16": true, "uint32": true, "uint64": true, "uintptr": true,
	"any": true,
}

var BuiltinFuncs = map[string]bool{
	"append": true, "cap": true, "clear": true, "close": true,
	"complex": true, "copy": true, "delete": true, "imag": true,
	"len": true, "make": true, "max": true, "min": true,
	"new": true, "panic": true, "print": true, "println": true,
	"real": true, "recover": true,
}

var BuiltinTypeMap = map[string]string{
	"bool":       "boolean",
	"int":        "integer",
	"rune":       "character",
	"float64":    "float",
	"complex64":  "complex64",
	"complex128": "complex128",
	"error":      "Error",
	"any":        "any",
	"byte":       "byte",
	"string":     "string",
	"uint":       "uint",
	"uint8":      "uint8",
	"uint16":     "uint16",
	"uint32":     "uint32",
	"uint64":     "uint64",
	"uintptr":    "uintptr",
	"int8":       "int8",
	"int16":      "int16",
	"int32":      "int32",
	"int64":      "int64",
	"float32":    "float32",
}

var ReservedTypeNames = map[string]string{
	"Error":     "ErrorValue",
	"Float":     "FloatValue",
	"String":    "StringValue",
	"Integer":   "IntegerValue",
	"Boolean":   "BooleanValue",
	"Character": "CharacterValue",
	"Unit":      "UnitType",
	"Any":       "AnyType",
	"Never":     "NeverType",
	"Dynamic":   "DynamicType",
}

func isASCIIUpper(r rune) bool { return r >= 'A' && r <= 'Z' }
func isASCIILower(r rune) bool { return r >= 'a' && r <= 'z' }
func isASCIIDigit(r rune) bool { return r >= '0' && r <= '9' }

func isASCIIUpperByte(b byte) bool { return b >= 'A' && b <= 'Z' }

func isPyWordRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_'
}

// pyIsUpper mirrors Python's str.isupper(): true when there is at least one
// cased character and no lowercase characters.
func pyIsUpper(s string) bool {
	has := false
	for _, r := range s {
		if unicode.IsLower(r) {
			return false
		}
		if unicode.IsUpper(r) || unicode.IsTitle(r) {
			has = true
		}
	}
	return has
}

// FirstRuneIsUpper mirrors Python's s[:1].isupper().
func FirstRuneIsUpper(s string) bool {
	if s == "" {
		return false
	}
	r, _ := utf8.DecodeRuneInString(s)
	return unicode.IsUpper(r) || unicode.IsTitle(r)
}

// PyIsUpper exports Python-style str.isupper for identifier checks.
func PyIsUpper(s string) bool { return pyIsUpper(s) }

// Snake encodes CamelCase / acronyms to snake_case.
func Snake(name string) string {
	if name == "" {
		return name
	}
	// Preserve the established x-lang spelling of the special NaN word
	// (NaN -> nan, IsNaN -> is_nan) while allowing ordinary trailing
	// single-letter capitals to split as words (IntN -> int_n, makeN ->
	// make_n, sendmsgN -> sendmsg_n).
	name = strings.ReplaceAll(name, "NaN", "NAN")
	rs := []rune(name)
	n := len(rs)
	var parts []string
	for i := 0; i < n; {
		start := i
		matched := -1
		// [A-Z]+(?![a-z])
		if isASCIIUpper(rs[i]) {
			j := i
			for j < n && isASCIIUpper(rs[j]) {
				j++
			}
			runLen := j - i
			if runLen > 0 {
				if j == n || !isASCIILower(rs[j]) {
					matched = runLen
				} else if runLen > 1 {
					matched = runLen - 1
				}
			}
		}
		if matched < 0 {
			// [A-Z][a-z0-9]*
			if isASCIIUpper(rs[i]) {
				j := i + 1
				for j < n && (isASCIILower(rs[j]) || isASCIIDigit(rs[j])) {
					j++
				}
				matched = j - i
			} else if isASCIILower(rs[i]) || isASCIIDigit(rs[i]) {
				// [a-z0-9]+
				j := i
				for j < n && (isASCIILower(rs[j]) || isASCIIDigit(rs[j])) {
					j++
				}
				matched = j - i
			} else if unicode.IsLetter(rs[i]) {
				// [^\W\d_][\w]*
				j := i + 1
				for j < n && isPyWordRune(rs[j]) {
					j++
				}
				matched = j - i
			}
		}
		if matched > 0 {
			parts = append(parts, string(rs[start:start+matched]))
			i = start + matched
		} else {
			i++
		}
	}
	joined := strings.Join(parts, "_")
	// re.sub(r"(?<=[A-Z])(?=_[0-9])_", "", joined)
	var b strings.Builder
	for idx := 0; idx < len(joined); idx++ {
		if joined[idx] == '_' && idx > 0 && idx+1 < len(joined) &&
			isASCIIUpperByte(joined[idx-1]) && joined[idx+1] >= '0' && joined[idx+1] <= '9' {
			continue
		}
		b.WriteByte(joined[idx])
	}
	joined = strings.ToLower(b.String())
	// re.sub(r"_+", "_", ...).strip("_")
	var out strings.Builder
	prevUnderscore := false
	for _, r := range joined {
		if r == '_' {
			if prevUnderscore {
				continue
			}
			prevUnderscore = true
		} else {
			prevUnderscore = false
		}
		out.WriteRune(r)
	}
	raw := out.String()
	trailingUnderscore := strings.HasSuffix(name, "_")
	text := strings.Trim(raw, "_")
	if text == "" {
		return strings.ToLower(name)
	}
	if trailingUnderscore {
		text += "_"
	}
	return replaceCgoIdent(text)
}

// ReplaceCgoIdent applies x-lang's cgo -> cx identifier rename while keeping
// the unrelated names gccgo and gcgort intact.
func ReplaceCgoIdent(s string) string {
	return replaceCgoIdent(s)
}

// replaceCgoIdent applies x-lang's cgo -> cx identifier rename (case
// preserving: cgo/Cgo/CGO become cx/Cx/CX) while keeping the unrelated names
// gccgo and gcgort intact.
// ReplaceCgoIdentInString applies the cgo -> cx spelling inside string
// literal contents without corrupting unrelated text where the letters "cgo"
// span word boundaries (for example the token-name table "...funcgogoto...").
// An occurrence is rewritten only when it does not follow an identifier
// letter or digit.
func ReplaceCgoIdentInString(s string) string {
	if len(s) < 3 {
		return s
	}
	lower := strings.ToLower(s)
	if !strings.Contains(lower, "cgo") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); {
		if i+3 <= len(s) && lower[i:i+3] == "cgo" {
			prevOK := true
			if i > 0 {
				r, _ := utf8.DecodeLastRuneInString(s[:i])
				if unicode.IsLetter(r) || unicode.IsDigit(r) {
					prevOK = false
				}
			}
			if prevOK {
				b.WriteByte(s[i])
				if s[i+1] >= 'A' && s[i+1] <= 'Z' {
					b.WriteByte('X')
				} else {
					b.WriteByte('x')
				}
				i += 3
				continue
			}
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

func replaceCgoIdent(s string) string {
	if len(s) < 3 {
		return s
	}
	lower := strings.ToLower(s)
	if !strings.Contains(lower, "cgo") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); {
		if i+3 <= len(s) && lower[i:i+3] == "cgo" {
			// Protect identifiers carrying the gccgo/gcgort names.
			start := i
			for start > 0 && isIdentByte(s[start-1]) {
				start--
			}
			end := i + 3
			for end < len(s) && isIdentByte(s[end]) {
				end++
			}
			word := lower[start:end]
			if !strings.Contains(word, "gccgo") && !strings.Contains(word, "gcgort") {
				b.WriteByte(s[i])
				if s[i+1] >= 'A' && s[i+1] <= 'Z' {
					b.WriteByte('X')
				} else {
					b.WriteByte('x')
				}
				i += 3
				continue
			}
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

func isIdentByte(c byte) bool {
	return c == '_' || c >= '0' && c <= '9' || c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z'
}

func Shouting(name string) string {
	return strings.ToUpper(Snake(name))
}

func Pascal(name string) string {
	if name == "" {
		return name
	}
	stripped := strings.TrimLeft(name, "_")
	if stripped == "" {
		return "_"
	}
	r, size := utf8.DecodeRuneInString(stripped)
	return strings.ToUpper(string(r)) + stripped[size:]
}

func TypeXName(goName string) string {
	p := replaceCgoIdent(Pascal(goName))
	if FirstRuneIsUpper(goName) {
		if v, ok := ReservedTypeNames[p]; ok {
			p = v
		}
	}
	return SafeIdent(p)
}

// IsXPredeclaredTypeName reports whether name refers to a predeclared X type
// (canonical or Go spelling). Package-level declarations whose X name matches
// one of these shadow the type in declarations such as `-> float`.
func IsXPredeclaredTypeName(name string) bool {
	if BuiltinTypeNames[name] || name == "Error" || name == "comparable" || name == "unit" {
		return true
	}
	for _, v := range BuiltinTypeMap {
		if v == name {
			return true
		}
	}
	return false
}

// SafeDeclIdent renames package-level declarations whose X name would shadow
// a predeclared X/Go type name (for example Go func Bool -> bool, or Go func
// Float -> float, which makes `-> float` resolve the function instead of the
// builtin type). x-lang's convention for these collisions is a "_val" suffix.
func SafeDeclIdent(name string) string {
	if IsXPredeclaredTypeName(name) {
		return name + "_val"
	}
	return name
}

// SafeImportAlias returns an explicit X import alias when the natural Go
// package name collides with an X keyword or predeclared type name.
func SafeImportAlias(name string) string {
	if EscapeKeywords[name] || IsXPredeclaredTypeName(name) {
		return name + "_val"
	}
	return name
}

func SafeIdent(name string) string {
	if EscapeKeywords[name] {
		return name + "_"
	}
	if name == "" {
		return "_"
	}
	r, _ := utf8.DecodeRuneInString(name)
	if unicode.IsDigit(r) {
		return "_" + name
	}
	return name
}

func ModuleAlias(path string) string {
	last := path
	if idx := strings.LastIndex(last, "/"); idx >= 0 {
		last = last[idx+1:]
	}
	var b strings.Builder
	for _, r := range last {
		if (r >= '0' && r <= '9') || (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	last = b.String()
	if EscapeKeywords[last] {
		return last + "_"
	}
	if last == "" {
		return "pkg"
	}
	return last
}

func SnakeKind(kind, goName string) string {
	switch kind {
	case "type":
		return TypeXName(goName)
	case "const":
		return SafeIdent(Shouting(goName))
	case "method", "field":
		n := Snake(goName)
		if n == "" {
			return "_"
		}
		if n[0] >= '0' && n[0] <= '9' {
			return "_" + n
		}
		return n
	default:
		n := SafeIdent(Snake(goName))
		if kind == "func" || kind == "var" {
			n = SafeDeclIdent(n)
		}
		return n
	}
}

// UniqueNames allocates unique names in a namespace using the established
// x-lang collision suffix: _inner for the first collision, then _inner_2, ...
type UniqueNames struct {
	Used map[string]bool
}

func NewUniqueNames(reserved map[string]bool) *UniqueNames {
	u := &UniqueNames{Used: make(map[string]bool)}
	for k := range reserved {
		u.Used[k] = true
	}
	return u
}

func (u *UniqueNames) Reserve(name string) {
	u.Used[name] = true
}

func (u *UniqueNames) Fresh(desired string) string {
	if !u.Used[desired] {
		u.Used[desired] = true
		return desired
	}
	cand := desired + "_inner"
	if !u.Used[cand] {
		u.Used[cand] = true
		return cand
	}
	i := 2
	for u.Used[fmt.Sprintf("%s_inner_%d", desired, i)] {
		i++
	}
	name := fmt.Sprintf("%s_inner_%d", desired, i)
	u.Used[name] = true
	return name
}
