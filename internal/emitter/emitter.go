// Package emitter translates Go ASTs to X source code.
package emitter

import (
	"fmt"
	"regexp"
	"sort"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/packages"
	"go2x/internal/xast"
)

type UnsupportedError struct{ Msg string }

func (e *UnsupportedError) Error() string { return e.Msg }

func unsupported(format string, args ...any) {
	panic(&UnsupportedError{Msg: fmt.Sprintf(format, args...)})
}

type Binding struct {
	GoName   string
	XName    string
	TypeNode *xast.Node
	Mutable  bool
	Kind     string
}

func newBinding(goName, xname string, typeNode *xast.Node) *Binding {
	return &Binding{GoName: goName, XName: xname, TypeNode: typeNode, Mutable: true, Kind: "var"}
}

type Scope struct {
	Parent   *Scope
	Bindings map[string]*Binding
	Types    map[string]any // string or *packages.TypeInfo
}

func NewScope(parent *Scope) *Scope {
	return &Scope{Parent: parent, Bindings: make(map[string]*Binding), Types: make(map[string]any)}
}

func (s *Scope) Define(b *Binding) {
	if s == nil || b == nil {
		return
	}
	if b.GoName != "" {
		s.Bindings[b.GoName] = b
	}
}

func (s *Scope) Lookup(name string) *Binding {
	for sc := s; sc != nil; sc = sc.Parent {
		if b, ok := sc.Bindings[name]; ok {
			return b
		}
	}
	return nil
}

func (s *Scope) LookupType(name string) any {
	if s == nil {
		return nil
	}
	for sc := s; sc != nil; sc = sc.Parent {
		if v, ok := sc.Types[name]; ok {
			return v
		}
	}
	return nil
}

type ResultEntry struct {
	GoName   string
	TypeNode *xast.Node
	XName    string
	Binding  *Binding
	Declared bool
}

type LoopInfo struct {
	Label string
	Post  *xast.Node
	Scope *Scope
}

type FuncCtx struct {
	Parent        *FuncCtx
	Uniq          *naming.UniqueNames
	ResultEntries []*ResultEntry
	ResultTypes   []*xast.Node
	Loops         []*LoopInfo
}

func mkIdent(name string) *xast.Node {
	return xast.New(map[string]any{"name_pos": 0, "name": name, "obj": nil})
}

func mkSelector(xname, sel string) *xast.Node {
	return xast.New(map[string]any{"x": mkIdent(xname), "sel": mkIdent(sel)})
}

func mkPtr(inner *xast.Node) *xast.Node {
	return xast.New(map[string]any{"star": 0, "x": inner})
}

func mkSlice(elt *xast.Node) *xast.Node {
	return xast.New(map[string]any{"lbrack": 0, "len": nil, "elt": elt})
}

func mkArray(elt *xast.Node, length any) *xast.Node {
	return xast.New(map[string]any{"lbrack": 0, "len": length, "elt": elt})
}

func mkMap(key, val *xast.Node) *xast.Node {
	return xast.New(map[string]any{"map": 0, "key": key, "value": val})
}

func mkChan(val *xast.Node) *xast.Node {
	return xast.New(map[string]any{"begin": 0, "arrow": 0, "dir": 1, "value": val})
}

var (
	INT_TYPE    = mkIdent("int")
	STRING_TYPE = mkIdent("string")
	BOOL_TYPE   = mkIdent("bool")
	BYTE_TYPE   = mkIdent("byte")
	RUNE_TYPE   = mkIdent("rune")
	ERROR_TYPE  = mkIdent("error")
)

func unwrapParen(n *xast.Node) *xast.Node {
	for n != nil && xast.Kind(n) == "ParenExpr" {
		n = n.Node("x")
	}
	return n
}

func rootIdent(n *xast.Node) string {
	n = unwrapParen(n)
	switch xast.Kind(n) {
	case "Ident":
		return n.Str("name")
	case "SelectorExpr":
		return rootIdent(n.Node("x"))
	case "IndexExpr", "IndexListExpr", "SliceExpr", "TypeAssertExpr":
		return rootIdent(n.Node("x"))
	}
	return ""
}

func expandFieldTypes(fieldlist *xast.Node) []*xast.Node {
	var out []*xast.Node
	if fieldlist == nil {
		return out
	}
	for _, f := range fieldlist.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		if len(names) > 0 {
			for range names {
				out = append(out, typ)
			}
		} else {
			out = append(out, typ)
		}
	}
	return out
}

func expandResultEntries(fieldlist *xast.Node) []*ResultEntry {
	var out []*ResultEntry
	if fieldlist == nil {
		return out
	}
	for _, f := range fieldlist.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		if len(names) > 0 {
			for _, nm := range names {
				out = append(out, &ResultEntry{GoName: nm.Str("name"), TypeNode: typ})
			}
		} else {
			out = append(out, &ResultEntry{GoName: "", TypeNode: typ})
		}
	}
	return out
}

func stringLiteralToX(value string) string {
	if value == "" {
		return `""`
	}
	if len(value) >= 2 && value[0] == '`' && value[len(value)-1] == '`' {
		raw := strings.ReplaceAll(value[1:len(value)-1], "\r", "")
		var out strings.Builder
		out.WriteByte('"')
		for _, ch := range raw {
			switch {
			case ch == '\\':
				out.WriteString(`\\`)
			case ch == '"':
				out.WriteString(`\"`)
			case ch == '\n':
				out.WriteString(`\n`)
			case ch == '\t':
				out.WriteString(`\t`)
			case ch < 0x20:
				fmt.Fprintf(&out, `\x%02x`, ch)
			default:
				out.WriteRune(ch)
			}
		}
		out.WriteByte('"')
		return out.String()
	}
	return value
}

var (
	reGoDirective     = regexp.MustCompile(`^(\s*)//go:(.*)$`)
	rePackageLine     = regexp.MustCompile(`^\s*package\s+[A-Za-z_]\w*\s*$`)
	reLinknameComment = regexp.MustCompile(`^(\s*)//x:linkname\s+(\S+)(.*)$`)
)

func pySplitLines(s string) []string {
	if s == "" {
		return nil
	}
	var lines []string
	start := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\n' {
			lines = append(lines, s[start:i])
			start = i + 1
		} else if c == '\r' {
			lines = append(lines, s[start:i])
			if i+1 < len(s) && s[i+1] == '\n' {
				i++
			}
			start = i + 1
		}
	}
	if start < len(s) {
		lines = append(lines, s[start:])
	}
	return lines
}

func commentGroupText(doc *xast.Node) []string {
	if doc == nil {
		return nil
	}
	var lines []string
	for _, c := range doc.List("list") {
		text := c.Str("text")
		for _, ln := range pySplitLines(text) {
			if m := reGoDirective.FindStringSubmatch(ln); m != nil {
				ln = m[1] + "//x:" + m[2]
			}
			lines = append(lines, ln)
		}
	}
	return lines
}

func leadingSourceComments(source string) []string {
	lines := pySplitLines(source)
	var pre []string
	found := false
	for _, ln := range lines {
		if rePackageLine.MatchString(ln) {
			found = true
			break
		}
		pre = append(pre, ln)
	}
	if !found {
		pre = nil
	}
	for len(pre) > 0 && strings.TrimSpace(pre[len(pre)-1]) == "" {
		pre = pre[:len(pre)-1]
	}
	out := make([]string, 0, len(pre))
	for _, ln := range pre {
		if m := reGoDirective.FindStringSubmatch(ln); m != nil {
			ln = m[1] + "//x:" + m[2]
		}
		out = append(out, ln)
	}
	return out
}

type Emitter struct {
	Env             *packages.Environment
	Pkg             *packages.PackageModel
	Fm              *packages.FileModel
	out             []string
	pkgMutated      map[string]bool
	pkgMutatedReady bool
	localAnonCount  int
	fc              *FuncCtx
	iotaValue       int
}

func New(env *packages.Environment, pkg *packages.PackageModel, fm *packages.FileModel) *Emitter {
	return &Emitter{Env: env, Pkg: pkg, Fm: fm}
}

// EmitFile renders the whole file, converting unsupported construct panics
// into errors.
func (e *Emitter) EmitFile() (text string, err error) {
	defer func() {
		if r := recover(); r != nil {
			if u, ok := r.(*UnsupportedError); ok {
				err = u
				return
			}
			panic(r)
		}
	}()
	return e.emitFile(), nil
}

func indentS(level int) string {
	return strings.Repeat("    ", level)
}

func (e *Emitter) emitLine(ind int, text string) {
	e.out = append(e.out, indentS(ind)+text)
}

func (e *Emitter) emitBlank() {
	if len(e.out) > 0 && e.out[len(e.out)-1] != "" {
		e.out = append(e.out, "")
	}
}

func (e *Emitter) convertCommentLines(lines []string) []string {
	out := make([]string, 0, len(lines))
	for _, ln := range lines {
		if m := reLinknameComment.FindStringSubmatch(ln); m != nil {
			local := m[2]
			xl := ""
			if d := e.Pkg.Decls[local]; d != nil {
				xl = d.XName
			} else {
				xl = naming.SafeIdent(naming.Snake(local))
			}
			ln = m[1] + "//x:linkname " + xl + m[3]
		}
		out = append(out, ln)
	}
	return out
}

func (e *Emitter) emitComments(doc *xast.Node, ind int) {
	for _, ln := range e.convertCommentLines(commentGroupText(doc)) {
		e.emitLine(ind, ln)
	}
}

func (e *Emitter) pkgDeclNames() map[string]bool {
	out := make(map[string]bool, len(e.Pkg.Decls))
	for _, d := range e.Pkg.Decls {
		out[d.XName] = true
	}
	return out
}

func (e *Emitter) packageMutatedVars() map[string]bool {
	if e.pkgMutatedReady {
		return e.pkgMutated
	}
	varNames := map[string]bool{}
	for _, d := range e.Pkg.Decls {
		if d.Kind == "var" {
			varNames[d.GoName] = true
		}
	}
	mutated := map[string]bool{}
	var walk func(v any)
	walk = func(v any) {
		switch t := v.(type) {
		case []*xast.Node:
			for _, it := range t {
				walk(it)
			}
		case *xast.Node:
			if t == nil {
				return
			}
			k := xast.Kind(t)
			switch k {
			case "AssignStmt":
				for _, lhs := range t.List("lhs") {
					r := rootIdent(lhs)
					if varNames[r] {
						mutated[r] = true
					}
				}
			case "IncDecStmt":
				r := rootIdent(t.Node("x"))
				if varNames[r] {
					mutated[r] = true
				}
			case "UnaryExpr":
				if xast.TokStr(t, "op") == "&" {
					r := rootIdent(t.Node("x"))
					if varNames[r] {
						mutated[r] = true
					}
				}
			}
			for _, val := range t.M {
				walk(val)
			}
		}
	}
	for _, f := range e.Pkg.Files {
		walk(f.Ast)
	}
	e.pkgMutated = mutated
	e.pkgMutatedReady = true
	return mutated
}

func (e *Emitter) importBinding(name string, scope *Scope) *packages.ImportSpec {
	if scope != nil {
		if b := scope.Lookup(name); b != nil {
			return nil
		}
	}
	return e.Fm.ImportByName[name]
}

func (e *Emitter) importAlias(imp *packages.ImportSpec) string {
	if imp.HasXAlias && imp.XAlias != "" && imp.XAlias != "." && imp.XAlias != "_" {
		return imp.XAlias
	}
	if imp.HasXAlias && imp.XAlias == "_" {
		return imp.Binding
	}
	if imp.Pkg != nil {
		return imp.Pkg.XName
	}
	if imp.XSyms != nil && imp.XSyms.ModuleName != "" {
		return imp.XSyms.ModuleName
	}
	return imp.Binding
}

func (e *Emitter) pkgSymbolIsType(imp *packages.ImportSpec, goName string) bool {
	if imp.Pkg != nil {
		d := imp.Pkg.Decls[goName]
		return d != nil && d.Kind == "type"
	}
	if imp.XSyms != nil {
		pa := naming.Pascal(goName)
		paRes := pa
		if naming.FirstRuneIsUpper(goName) {
			if v, ok := naming.ReservedTypeNames[pa]; ok {
				paRes = v
			}
		}
		if imp.XSyms.Types[paRes] || imp.XSyms.Types[pa] {
			return true
		}
		return false
	}
	return false
}

// matchXSym looks up a symbol name in an X stdlib symbol set, falling back to
// ignoring underscore placement differences (for example go2x's snake name
// "splitn" vs the X stdlib name "split_n").
func matchXSym(set map[string]bool, want string) (string, bool) {
	if set[want] {
		return want, true
	}
	compact := strings.ReplaceAll(want, "_", "")
	var matches []string
	for name := range set {
		if strings.ReplaceAll(name, "_", "") == compact {
			matches = append(matches, name)
		}
	}
	if len(matches) == 0 {
		return "", false
	}
	sort.Strings(matches)
	return matches[0], true
}

func (e *Emitter) mapPkgSymbol(imp *packages.ImportSpec, goName, ctx string) string {
	if imp.Pkg != nil {
		if d := imp.Pkg.Decls[goName]; d != nil {
			return d.XName
		}
	}
	if imp.XSyms != nil {
		sn := naming.Snake(goName)
		pa := naming.Pascal(goName)
		paRes := pa
		if naming.FirstRuneIsUpper(goName) {
			if v, ok := naming.ReservedTypeNames[pa]; ok {
				paRes = v
			}
		}
		sh := naming.Shouting(goName)
		if ctx == "type" {
			if imp.XSyms.Types[paRes] {
				return paRes
			}
			if imp.XSyms.Types[pa] {
				return pa
			}
			if imp.XSyms.Types[sn] {
				return sn
			}
			return naming.SafeIdent(paRes)
		}
		if ctx == "call" {
			if f, ok := matchXSym(imp.XSyms.Funcs, sn); ok {
				return f
			}
			if f, ok := matchXSym(imp.XSyms.Funcs, sn+"_val"); ok {
				return f
			}
			if v, ok := matchXSym(imp.XSyms.Vars, sn); ok {
				return v
			}
			if imp.XSyms.Types[pa] {
				return pa
			}
			if c, ok := matchXSym(imp.XSyms.Consts, sn); ok {
				return c
			}
			return naming.SafeIdent(sn)
		}
		if v, ok := matchXSym(imp.XSyms.Vars, sn); ok {
			return v
		}
		if c, ok := matchXSym(imp.XSyms.Consts, sh); ok {
			return c
		}
		if c, ok := matchXSym(imp.XSyms.Consts, sn); ok {
			return c
		}
		if f, ok := matchXSym(imp.XSyms.Funcs, sn); ok {
			return f
		}
		if f, ok := matchXSym(imp.XSyms.Funcs, sn+"_val"); ok {
			return f
		}
		if imp.XSyms.Types[pa] {
			return pa
		}
		if naming.PyIsUpper(goName) || strings.Contains(goName, "_") {
			return naming.SafeIdent(sh)
		}
		return naming.SafeIdent(sn)
	}
	sn := naming.Snake(goName)
	if ctx == "type" {
		return naming.SafeIdent(naming.Pascal(goName))
	}
	if ctx == "call" {
		return naming.SafeIdent(sn)
	}
	if naming.PyIsUpper(goName) || strings.Contains(goName, "_") {
		return naming.SafeIdent(naming.Shouting(goName))
	}
	return naming.SafeIdent(sn)
}

func (e *Emitter) dotImportSymbol(goName, ctx string) (string, bool) {
	for _, imp := range e.Fm.DotImports {
		if imp.Pkg != nil {
			if d := imp.Pkg.Decls[goName]; d != nil {
				return d.XName, true
			}
		} else if imp.XSyms != nil {
			sn := naming.Snake(goName)
			pa := naming.Pascal(goName)
			sh := naming.Shouting(goName)
			if imp.XSyms.Funcs[sn] || imp.XSyms.Vars[sn] ||
				imp.XSyms.Types[pa] || imp.XSyms.Consts[sh] || imp.XSyms.Consts[sn] {
				return e.mapPkgSymbol(imp, goName, ctx), true
			}
		}
	}
	return "", false
}

// ----------------------------------------------------------------------
// type resolution / inference
// ----------------------------------------------------------------------

func (e *Emitter) resolveTypeInfo(tnode *xast.Node, scope *Scope) *packages.TypeInfo {
	return e.resolveTypeInfoSeen(tnode, scope, map[*packages.TypeInfo]bool{})
}

func (e *Emitter) resolveTypeInfoSeen(tnode *xast.Node, scope *Scope, seen map[*packages.TypeInfo]bool) *packages.TypeInfo {
	if tnode == nil {
		return nil
	}
	n := unwrapParen(tnode)
	switch xast.Kind(n) {
	case "StarExpr":
		return e.resolveTypeInfoSeen(n.Node("x"), scope, seen)
	case "IndexExpr", "IndexListExpr":
		return e.resolveTypeInfoSeen(n.Node("x"), scope, seen)
	case "StructType":
		return e.inlineStructTypeInfo(n)
	case "Ident":
		name := n.Str("name")
		var lt any
		if scope != nil {
			lt = scope.LookupType(name)
		}
		switch v := lt.(type) {
		case *packages.TypeInfo:
			if (v.Kind == "alias" || v.Kind == "other") && !seen[v] {
				seen[v] = true
				if sub := e.resolveTypeInfoSeen(v.TypeNode, scope, seen); sub != nil && sub.Kind == "struct" {
					return sub
				}
			}
			return v
		case string:
			return nil
		}
		if ti := e.Pkg.Types[name]; ti != nil {
			if (ti.Kind == "alias" || ti.Kind == "other") && !seen[ti] {
				seen[ti] = true
				if sub := e.resolveTypeInfoSeen(ti.TypeNode, scope, seen); sub != nil && sub.Kind == "struct" {
					return sub
				}
			}
			return ti
		}
		for _, imp := range e.Fm.DotImports {
			if imp.Pkg != nil {
				if ti2 := imp.Pkg.Types[name]; ti2 != nil {
					return ti2
				}
			}
		}
		return nil
	case "SelectorExpr":
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			imp := e.Fm.ImportByName[x.Str("name")]
			if imp != nil && imp.Pkg != nil {
				ti := imp.Pkg.Types[sel.Str("name")]
				if ti != nil && (ti.Kind == "alias" || ti.Kind == "other") && !seen[ti] {
					seen[ti] = true
					if sub := e.resolveTypeInfoSeen(ti.TypeNode, scope, seen); sub != nil && sub.Kind == "struct" {
						return sub
					}
				}
				return ti
			}
		}
		return nil
	}
	return nil
}

func (e *Emitter) resolveStructInfo(tnode *xast.Node, scope *Scope) *packages.TypeInfo {
	ti := e.resolveTypeInfo(tnode, scope)
	if ti != nil && ti.Kind == "struct" {
		return ti
	}
	return nil
}

func (e *Emitter) unwrapPtr(tnode *xast.Node) *xast.Node {
	if tnode == nil {
		return nil
	}
	n := unwrapParen(tnode)
	if xast.Kind(n) == "StarExpr" {
		return e.unwrapPtr(n.Node("x"))
	}
	return n
}

func (e *Emitter) unwrapPtrRetain(tnode *xast.Node) (*xast.Node, bool) {
	if tnode == nil {
		return nil, false
	}
	n := unwrapParen(tnode)
	if xast.Kind(n) == "StarExpr" {
		inner, _ := e.unwrapPtrRetain(n.Node("x"))
		return inner, true
	}
	return n, false
}

func (e *Emitter) declType(decl *packages.DeclInfo, scope *Scope) *xast.Node {
	if decl == nil {
		return nil
	}
	if decl.TypeNode != nil {
		return decl.TypeNode
	}
	if decl.Kind == "var" && decl.Spec != nil {
		vals := decl.Spec.List("values")
		if len(vals) == 1 {
			ts := e.inferExprTypes(vals[0], scope)
			if len(ts) > 0 && ts[0] != nil {
				decl.TypeNode = ts[0]
				return decl.TypeNode
			}
		} else if len(vals) > 0 {
			if t := e.inferType(vals[0], scope, nil); t != nil {
				decl.TypeNode = t
				return t
			}
		}
	}
	if decl.Kind == "const" && decl.Spec != nil {
		vals := decl.Spec.List("values")
		if len(vals) == 1 {
			if t := e.inferType(vals[0], scope, nil); t != nil {
				return t
			}
		}
	}
	return nil
}

func (e *Emitter) inferType(n *xast.Node, scope *Scope, seen map[*xast.Node]bool) *xast.Node {
	if n == nil {
		return nil
	}
	if seen == nil {
		seen = map[*xast.Node]bool{}
	}
	if seen[n] {
		return nil
	}
	seen[n] = true
	k := xast.Kind(n)
	switch k {
	case "ParenExpr":
		return e.inferType(n.Node("x"), scope, seen)
	case "Ident":
		name := n.Str("name")
		var b *Binding
		if scope != nil {
			b = scope.Lookup(name)
		}
		if b != nil {
			return b.TypeNode
		}
		if name == "true" || name == "false" {
			return BOOL_TYPE
		}
		if name == "nil" {
			return nil
		}
		if name == "iota" {
			return INT_TYPE
		}
		if e.Fm.ImportByName[name] != nil {
			return nil
		}
		if d := e.Pkg.Decls[name]; d != nil {
			return e.declType(d, scope)
		}
		if len(e.Fm.DotImports) > 0 {
			if _, ok := e.dotImportSymbol(name, "value"); ok {
				for _, imp2 := range e.Fm.DotImports {
					if imp2.Pkg != nil {
						if d2 := imp2.Pkg.Decls[name]; d2 != nil {
							return e.declType(d2, scope)
						}
					}
				}
			}
		}
		return nil
	case "BasicLit":
		switch xast.NodeKindOfLit(n) {
		case "INT":
			return INT_TYPE
		case "FLOAT":
			return mkIdent("float64")
		case "IMAG":
			return mkIdent("complex128")
		case "CHAR":
			return RUNE_TYPE
		case "STRING":
			return STRING_TYPE
		}
		return nil
	case "CompositeLit":
		if t := n.Node("type"); t != nil {
			return t
		}
		return nil
	case "UnaryExpr":
		op := xast.TokStr(n, "op")
		switch op {
		case "&":
			inner := e.inferType(n.Node("x"), scope, seen)
			if inner != nil {
				return mkPtr(inner)
			}
			return nil
		case "*":
			inner := e.inferType(n.Node("x"), scope, seen)
			if inner == nil {
				return nil
			}
			base, isptr := e.unwrapPtrRetain(inner)
			if isptr {
				return base
			}
			return nil
		case "<-":
			inner := e.inferType(n.Node("x"), scope, seen)
			if inner != nil && xast.Kind(inner) == "ChanType" {
				return inner.Node("value")
			}
			return nil
		case "+", "-", "^":
			return e.inferType(n.Node("x"), scope, seen)
		case "!":
			return BOOL_TYPE
		}
		return nil
	case "StarExpr":
		inner := e.inferType(n.Node("x"), scope, seen)
		if inner == nil {
			return nil
		}
		base, isptr := e.unwrapPtrRetain(inner)
		if isptr {
			return base
		}
		return nil
	case "SelectorExpr":
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			var b *Binding
			if scope != nil {
				b = scope.Lookup(x.Str("name"))
			}
			if b == nil {
				imp := e.Fm.ImportByName[x.Str("name")]
				if imp != nil {
					if imp.Pkg != nil {
						if d := imp.Pkg.Decls[sel.Str("name")]; d != nil {
							if d.Kind == "var" || d.Kind == "const" {
								return e.declType(d, scope)
							}
							if d.Kind == "func" {
								res := e.funcDeclResults(d.Node)
								if len(res) > 0 {
									return res[0]
								}
								return nil
							}
							if d.Kind == "type" {
								return nil
							}
						}
					}
					return nil
				}
			}
		}
		recvT := e.inferType(x, scope, seen)
		if recvT == nil {
			return nil
		}
		ti := e.resolveTypeInfo(e.unwrapPtr(recvT), scope)
		if ti == nil {
			return nil
		}
		fn := ""
		if xast.Kind(sel) == "Ident" {
			fn = sel.Str("name")
		}
		if fn != "" {
			if fi := ti.FieldByGo[fn]; fi != nil {
				return fi.TypeNode
			}
			if mi := ti.Methods[fn]; mi != nil {
				return mi.TypeNode
			}
		}
		return nil
	case "IndexExpr", "IndexListExpr":
		x := n.Node("x")
		if k == "IndexExpr" && xast.Kind(x) == "Ident" {
			if _, ok := e.Pkg.Types[x.Str("name")]; ok {
				return x
			}
		}
		baseT := e.inferType(x, scope, seen)
		if baseT == nil {
			if xast.Kind(x) == "Ident" && x.Str("name") == "string" {
				return BYTE_TYPE
			}
			return nil
		}
		b := unwrapParen(baseT)
		bk := xast.Kind(b)
		if bk == "ArrayType" {
			return b.Node("elt")
		}
		if bk == "MapType" {
			if k == "IndexExpr" {
				return b.Node("value")
			}
		}
		if bk == "Ident" && b.Str("name") == "string" {
			return BYTE_TYPE
		}
		return nil
	case "SliceExpr":
		baseT := e.inferType(n.Node("x"), scope, seen)
		if baseT == nil {
			return nil
		}
		b := unwrapParen(baseT)
		if xast.Kind(b) == "ArrayType" {
			if b.Node("len") == nil {
				return b
			}
			return mkSlice(b.Node("elt"))
		}
		return b
	case "TypeAssertExpr":
		return n.Node("type")
	case "BinaryExpr":
		op := xast.TokStr(n, "op")
		if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" || op == "&&" || op == "||" {
			return BOOL_TYPE
		}
		if op == "<<" || op == ">>" {
			if lt := e.inferType(n.Node("x"), scope, seen); lt != nil {
				return lt
			}
			return e.inferType(n.Node("y"), scope, seen)
		}
		if lt := e.inferType(n.Node("x"), scope, seen); lt != nil {
			return lt
		}
		return e.inferType(n.Node("y"), scope, seen)
	case "CallExpr":
		ts := e.callResultTypes(n, scope, seen)
		if len(ts) > 0 {
			return ts[0]
		}
		return nil
	case "FuncLit":
		return n.Node("type")
	}
	return nil
}

func (e *Emitter) funcTypeResults(ft *xast.Node) []*xast.Node {
	if ft == nil {
		return nil
	}
	return expandFieldTypes(ft.Node("results"))
}

func (e *Emitter) funcDeclResults(decl *xast.Node) []*xast.Node {
	if decl == nil {
		return nil
	}
	return e.funcTypeResults(decl.Node("type"))
}

func (e *Emitter) callResultTypes(n *xast.Node, scope *Scope, seen map[*xast.Node]bool) []*xast.Node {
	if seen == nil {
		seen = map[*xast.Node]bool{}
	}
	fun := n.Node("fun")
	fk := xast.Kind(fun)
	if e.isTypeExpr(fun, scope) {
		tn := e.exprToTypeNode(fun, scope)
		return []*xast.Node{tn}
	}
	if fk == "Ident" {
		name := fun.Str("name")
		var b *Binding
		if scope != nil {
			b = scope.Lookup(name)
		}
		if b == nil {
			if name == "len" || name == "cap" {
				return []*xast.Node{INT_TYPE}
			}
			if name == "make" {
				args := n.List("args")
				if len(args) > 0 {
					return []*xast.Node{e.exprToTypeNode(args[0], scope)}
				}
				return nil
			}
			if name == "new" {
				args := n.List("args")
				if len(args) > 0 {
					inner := e.exprToTypeNode(args[0], scope)
					if inner != nil {
						return []*xast.Node{mkPtr(inner)}
					}
				}
				return nil
			}
			if name == "append" {
				args := n.List("args")
				if len(args) > 0 {
					return []*xast.Node{e.inferType(args[0], scope, seen)}
				}
				return nil
			}
			if name == "min" || name == "max" {
				args := n.List("args")
				if len(args) > 0 {
					return []*xast.Node{e.inferType(args[0], scope, seen)}
				}
				return nil
			}
			if name == "copy" || name == "len" || name == "cap" {
				return []*xast.Node{INT_TYPE}
			}
			if name == "complex" || name == "real" || name == "imag" || name == "close" ||
				name == "delete" || name == "clear" || name == "panic" || name == "print" ||
				name == "println" || name == "recover" {
				return nil
			}
			if d := e.Pkg.Decls[name]; d != nil {
				if d.Kind == "func" {
					return e.funcDeclResults(d.Node)
				}
				if d.Kind == "var" && d.TypeNode != nil {
					return e.funcTypeResults(d.TypeNode)
				}
				if d.Kind == "const" || d.Kind == "var" {
					return nil
				}
			}
			if len(e.Fm.DotImports) > 0 {
				if _, ok := e.dotImportSymbol(name, "call"); ok {
					for _, imp := range e.Fm.DotImports {
						if imp.Pkg != nil {
							if d2 := imp.Pkg.Decls[name]; d2 != nil && d2.Kind == "func" {
								return e.funcDeclResults(d2.Node)
							}
						}
					}
				}
			}
		} else if b.TypeNode != nil {
			return e.funcTypeResults(b.TypeNode)
		}
		return nil
	}
	if fk == "SelectorExpr" {
		x := fun.Node("x")
		sel := fun.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			var b *Binding
			if scope != nil {
				b = scope.Lookup(x.Str("name"))
			}
			if b == nil {
				imp := e.Fm.ImportByName[x.Str("name")]
				if imp != nil {
					if imp.Pkg != nil {
						if d := imp.Pkg.Decls[sel.Str("name")]; d != nil && d.Kind == "func" {
							return e.funcDeclResults(d.Node)
						}
					}
					return nil
				}
			}
		}
		recvT := e.inferType(x, scope, seen)
		if recvT != nil {
			ti := e.resolveTypeInfo(e.unwrapPtr(recvT), scope)
			if ti != nil && xast.Kind(sel) == "Ident" {
				if mi := ti.Methods[sel.Str("name")]; mi != nil {
					if mi.FuncDecl != nil {
						return e.funcDeclResults(mi.FuncDecl)
					}
					if mi.TypeNode != nil {
						return []*xast.Node{mi.TypeNode}
					}
					return nil
				}
			}
		}
		if xast.Kind(sel) == "Ident" {
			mn := naming.Snake(sel.Str("name"))
			if mn == "bytes" || mn == "data" {
				return []*xast.Node{mkSlice(BYTE_TYPE)}
			}
			if mn == "string" {
				return []*xast.Node{STRING_TYPE}
			}
			if mn == "len" || mn == "cap" {
				return []*xast.Node{INT_TYPE}
			}
		}
		return nil
	}
	if fk == "FuncLit" {
		return e.funcTypeResults(fun.Node("type"))
	}
	if fk == "ParenExpr" {
		return e.callResultTypesForFun(n, fun.Node("x"), scope, seen)
	}
	return nil
}

func (e *Emitter) callResultTypesForFun(callNode *xast.Node, fun *xast.Node, scope *Scope, seen map[*xast.Node]bool) []*xast.Node {
	m := make(map[string]any, len(callNode.M))
	for k, v := range callNode.M {
		m[k] = v
	}
	m["fun"] = fun
	fake := xast.New(m)
	return e.callResultTypes(fake, scope, seen)
}

func (e *Emitter) inferExprTypes(n *xast.Node, scope *Scope) []*xast.Node {
	k := xast.Kind(n)
	if k == "CallExpr" {
		return e.callResultTypes(n, scope, nil)
	}
	if k == "TypeAssertExpr" {
		return []*xast.Node{n.Node("type"), BOOL_TYPE}
	}
	if k == "UnaryExpr" && xast.TokStr(n, "op") == "<-" {
		t := e.inferType(n.Node("x"), scope, nil)
		var elem *xast.Node
		if t != nil && xast.Kind(t) == "ChanType" {
			elem = t.Node("value")
		}
		return []*xast.Node{elem, BOOL_TYPE}
	}
	if k == "IndexExpr" {
		return []*xast.Node{e.inferType(n, scope, nil)}
	}
	return []*xast.Node{e.inferType(n, scope, nil)}
}

func (e *Emitter) exprToTypeNode(n *xast.Node, scope *Scope) *xast.Node {
	if n == nil {
		return nil
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return e.exprToTypeNode(n.Node("x"), scope)
	case "Ident":
		return n
	case "SelectorExpr":
		return n
	case "ArrayType", "MapType", "ChanType", "StructType", "InterfaceType", "FuncType", "StarExpr", "IndexExpr", "IndexListExpr", "Ellipsis":
		return n
	}
	return nil
}

func (e *Emitter) isTypeExpr(n *xast.Node, scope *Scope) bool {
	if n == nil {
		return false
	}
	n = unwrapParen(n)
	k := xast.Kind(n)
	switch k {
	case "ArrayType", "MapType", "ChanType", "StructType", "InterfaceType", "FuncType":
		return true
	case "StarExpr":
		return true
	case "Ident":
		name := n.Str("name")
		if scope != nil && scope.LookupType(name) != nil {
			return true
		}
		if naming.BuiltinTypeNames[name] {
			return true
		}
		if _, ok := e.Pkg.Types[name]; ok {
			return true
		}
		if scope != nil && scope.Lookup(name) != nil {
			return false
		}
		if d := e.Pkg.Decls[name]; d != nil {
			return d.Kind == "type"
		}
		return false
	case "SelectorExpr":
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			if scope != nil && scope.Lookup(x.Str("name")) != nil {
				return false
			}
			imp := e.Fm.ImportByName[x.Str("name")]
			if imp != nil {
				return e.pkgSymbolIsType(imp, sel.Str("name"))
			}
		}
		return false
	case "IndexExpr", "IndexListExpr":
		return e.isTypeExpr(n.Node("x"), scope)
	}
	return false
}

// ----------------------------------------------------------------------
// type printer
// ----------------------------------------------------------------------

func (e *Emitter) emitType(n *xast.Node, scope *Scope, constraint bool) string {
	if n == nil {
		return "any"
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return "(" + e.emitType(n.Node("x"), scope, constraint) + ")"
	case "Ident":
		name := n.Str("name")
		if name == "any" {
			return "any"
		}
		if name == "comparable" {
			return "Comparable"
		}
		if scope != nil {
			if lt := scope.LookupType(name); lt != nil {
				if s, ok := lt.(string); ok {
					return s
				}
				if ti, ok := lt.(*packages.TypeInfo); ok {
					return ti.XName
				}
			}
		}
		if ti := e.Pkg.Types[name]; ti != nil {
			return ti.XName
		}
		for _, imp := range e.Fm.DotImports {
			if imp.Pkg != nil {
				if ti2 := imp.Pkg.Types[name]; ti2 != nil {
					return ti2.XName
				}
			}
		}
		if v, ok := naming.BuiltinTypeMap[name]; ok {
			return v
		}
		return naming.TypeXName(name)
	case "SelectorExpr":
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			if imp := e.Fm.ImportByName[x.Str("name")]; imp != nil {
				alias := e.importAlias(imp)
				name := e.mapPkgSymbol(imp, sel.Str("name"), "type")
				return alias + "::" + name
			}
			return naming.SafeIdent(x.Str("name")) + "." + naming.Pascal(sel.Str("name"))
		}
		return e.emitExpr(n, scope, 0)
	case "StarExpr":
		inner := e.emitType(n.Node("x"), scope, constraint)
		xk := xast.Kind(n.Node("x"))
		if xk == "FuncType" || xk == "ChanType" {
			inner = "(" + inner + ")"
		}
		return "&" + inner
	case "ArrayType":
		elt := e.emitType(n.Node("elt"), scope, constraint)
		lenNode := n.Node("len")
		if lenNode == nil {
			return "[" + elt + "]"
		}
		if xast.Kind(lenNode) == "Ellipsis" {
			return "[...]" + elt
		}
		le := e.emitExpr(lenNode, scope, 0)
		return "[" + elt + "; " + le + "]"
	case "MapType":
		key := e.emitType(n.Node("key"), scope, constraint)
		val := e.emitType(n.Node("value"), scope, constraint)
		return "{" + key + ": " + val + "}"
	case "ChanType":
		return "Channel<" + e.emitType(n.Node("value"), scope, constraint) + ">"
	case "Ellipsis":
		return "[" + e.emitType(n.Node("elt"), scope, constraint) + "]..."
	case "FuncType":
		return e.emitFuncType(n, scope)
	case "StructType":
		return e.emitInlineStructType(n, scope)
	case "InterfaceType":
		return e.emitInlineInterfaceType(n, scope)
	case "IndexExpr", "IndexListExpr":
		base := e.emitType(n.Node("x"), scope, constraint)
		var args []string
		if xast.Kind(n) == "IndexExpr" {
			args = []string{e.emitType(n.Node("index"), scope, constraint)}
		} else {
			for _, a := range n.List("indices") {
				args = append(args, e.emitType(a, scope, constraint))
			}
		}
		return base + "<" + strings.Join(args, ", ") + ">"
	case "BinaryExpr":
		op := xast.TokStr(n, "op")
		if op == "|" {
			return e.emitType(n.Node("x"), scope, true) + " | " + e.emitType(n.Node("y"), scope, true)
		}
		if op == "&" {
			return e.emitType(n.Node("x"), scope, true) + " & " + e.emitType(n.Node("y"), scope, true)
		}
		return e.emitExpr(n, scope, 0)
	case "UnaryExpr":
		if xast.TokStr(n, "op") == "~" {
			return e.emitType(n.Node("x"), scope, constraint)
		}
		return e.emitExpr(n, scope, 0)
	case "BasicLit":
		return stringLiteralToX(n.StrDefault("value", `""`))
	}
	if n.Has("name") {
		if s, ok := n.Get("name").(string); ok {
			return naming.SafeIdent(s)
		}
		return naming.SafeIdent(fmt.Sprint(n.Get("name")))
	}
	return naming.SafeIdent("any")
}

func (e *Emitter) emitFuncType(ft *xast.Node, scope *Scope) string {
	params := e.emitTypeParamsInline(ft.Node("params"), scope)
	results := expandFieldTypes(ft.Node("results"))
	var res string
	if len(results) == 0 {
		res = "unit"
	} else if len(results) == 1 {
		res = e.emitType(results[0], scope, false)
	} else {
		parts := make([]string, len(results))
		for i, t := range results {
			parts[i] = e.emitType(t, scope, false)
		}
		res = "(" + strings.Join(parts, ", ") + ")"
	}
	return "(" + params + ") -> " + res
}

func (e *Emitter) emitTypeParamsInline(paramsFieldlist *xast.Node, scope *Scope) string {
	if paramsFieldlist == nil {
		return ""
	}
	var parts []string
	for _, f := range paramsFieldlist.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		var ts string
		if xast.Kind(typ) == "Ellipsis" {
			ts = "[" + e.emitType(typ.Node("elt"), scope, false) + "]..."
		} else {
			ts = e.emitType(typ, scope, false)
		}
		if len(names) > 0 {
			for _, nm := range names {
				pn := naming.SafeIdent(naming.Snake(nm.Str("name")))
				parts = append(parts, pn+": "+ts)
			}
		} else {
			parts = append(parts, ts)
		}
	}
	return strings.Join(parts, ", ")
}

// inlineStructTypeInfo builds field metadata for an anonymous struct type so
// selector emission resolves field X names directly instead of falling back
// to the package-wide collision heuristic.
func (e *Emitter) inlineStructTypeInfo(st *xast.Node) *packages.TypeInfo {
	ti := &packages.TypeInfo{
		Kind:      "struct",
		TypeNode:  st,
		FieldByGo: map[string]*packages.FieldInfo{},
		Methods:   map[string]*packages.MethodInfo{},
	}
	if st == nil {
		return ti
	}
	fl := st.Node("fields")
	if fl == nil {
		return ti
	}
	for _, f := range fl.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		if len(names) == 0 {
			base := packages.BaseTypeName(typ)
			if base == "" {
				base = "Embedded"
			}
			fi := &packages.FieldInfo{
				GoName: base, XName: naming.Pascal(base), TypeNode: typ,
				Embedded: true, Exported: naming.FirstRuneIsUpper(base),
			}
			ti.Fields = append(ti.Fields, fi)
			ti.FieldByGo[base] = fi
			continue
		}
		for _, nm := range names {
			goName := nm.Str("name")
			fi := &packages.FieldInfo{
				GoName: goName, XName: naming.SafeIdent(naming.Snake(goName)), TypeNode: typ,
				Exported: naming.FirstRuneIsUpper(goName),
			}
			ti.Fields = append(ti.Fields, fi)
			ti.FieldByGo[goName] = fi
		}
	}
	return ti
}

func (e *Emitter) emitInlineStructType(st *xast.Node, scope *Scope) string {
	var fields []*xast.Node
	if st != nil {
		if fl := st.Node("fields"); fl != nil {
			fields = fl.List("list")
		}
	}
	if len(fields) == 0 {
		return "struct {}"
	}
	var parts []string
	for _, f := range fields {
		names := f.List("names")
		typ := f.Node("type")
		tagNode := f.Node("tag")
		tag := ""
		if tagNode != nil && tagNode.Str("value") != "" {
			tag = " " + tagNode.Str("value")
		}
		if len(names) == 0 {
			base := packages.BaseTypeName(typ)
			if base == "" {
				base = "Embedded"
			}
			exported := naming.FirstRuneIsUpper(base)
			prefix := "private "
			if exported {
				prefix = "export "
			}
			parts = append(parts, prefix+e.emitType(typ, scope, false)+tag)
		} else {
			for _, nm := range names {
				goName := nm.Str("name")
				exp := ""
				if naming.FirstRuneIsUpper(goName) {
					exp = "export "
				}
				xn := naming.SafeIdent(naming.Snake(goName))
				parts = append(parts, exp+xn+": "+e.emitType(typ, scope, false)+tag)
			}
		}
	}
	return "struct { " + strings.Join(parts, ", ") + " }"
}

func (e *Emitter) emitInlineInterfaceType(it *xast.Node, scope *Scope) string {
	var lst []*xast.Node
	if it != nil {
		if mf := it.Node("methods"); mf != nil {
			lst = mf.List("list")
		}
	}
	if len(lst) == 0 {
		return "any"
	}
	var parts []string
	for _, f := range lst {
		names := f.List("names")
		typ := f.Node("type")
		if len(names) == 0 {
			if k := xast.Kind(typ); k == "BinaryExpr" || k == "UnaryExpr" {
				parts = append(parts, e.emitType(typ, scope, true))
			} else {
				parts = append(parts, e.emitType(typ, scope, false))
			}
			continue
		}
		for _, nm := range names {
			goName := nm.Str("name")
			pre := ""
			if !naming.FirstRuneIsUpper(goName) {
				pre = "private "
			}
			var ft *xast.Node
			if xast.Kind(typ) == "FuncType" {
				ft = typ
			} else {
				ft = xast.New(map[string]any{"params": nil, "results": nil})
			}
			sig := e.emitInterfaceMethodSig(ft, scope)
			parts = append(parts, pre+"function "+naming.SnakeKind("method", goName)+sig)
		}
	}
	if len(parts) == 1 && !strings.HasPrefix(parts[0], "private ") && !strings.HasPrefix(parts[0], "function ") {
		return parts[0]
	}
	return "interface { " + strings.Join(parts, "; ") + " }"
}

func (e *Emitter) emitInterfaceMethodSig(ft *xast.Node, scope *Scope) string {
	params := e.emitTypeParamsInline(ft.Node("params"), scope)
	results := expandFieldTypes(ft.Node("results"))
	if len(results) == 0 {
		return "(" + params + ")"
	}
	if len(results) == 1 {
		return "(" + params + ") -> " + e.emitType(results[0], scope, false)
	}
	parts := make([]string, len(results))
	for i, t := range results {
		parts[i] = e.emitType(t, scope, false)
	}
	return "(" + params + ") -> (" + strings.Join(parts, ", ") + ")"
}

type TypeParam struct {
	GoName string
	Node   *xast.Node
	XName  string
}

func (e *Emitter) emitConstraintClause(tparams []TypeParam, scope *Scope) string {
	if len(tparams) == 0 {
		return ""
	}
	var parts []string
	tpScope := NewScope(scope)
	for _, tp := range tparams {
		xname := naming.SafeIdent(naming.Pascal(tp.GoName))
		tpScope.Types[tp.GoName] = xname
	}
	for _, tp := range tparams {
		xname := tpScope.Types[tp.GoName].(string)
		c := tp.Node
		if c == nil {
			parts = append(parts, xname)
			continue
		}
		ck := xast.Kind(c)
		if ck == "Ident" && c.Str("name") == "any" {
			parts = append(parts, xname)
			continue
		}
		if ck == "InterfaceType" {
			var methods []*xast.Node
			if mf := c.Node("methods"); mf != nil {
				methods = mf.List("list")
			}
			if len(methods) == 0 {
				parts = append(parts, xname)
				continue
			}
			allUnnamed := true
			for _, f := range methods {
				if len(f.List("names")) > 0 {
					allUnnamed = false
					break
				}
			}
			if allUnnamed {
				var terms []string
				for _, f := range methods {
					terms = append(terms, e.emitConstraintType(f.Node("type"), tpScope))
				}
				parts = append(parts, xname+": "+strings.Join(terms, " | "))
				continue
			}
			parts = append(parts, xname+": "+e.emitInlineInterfaceType(c, tpScope))
			continue
		}
		parts = append(parts, xname+": "+e.emitConstraintType(c, tpScope))
	}
	return "<" + strings.Join(parts, ", ") + ">"
}

func (e *Emitter) emitConstraintType(n *xast.Node, scope *Scope) string {
	if n == nil {
		return "any"
	}
	switch xast.Kind(n) {
	case "UnaryExpr":
		if xast.TokStr(n, "op") == "~" {
			return e.emitConstraintType(n.Node("x"), scope)
		}
	case "BinaryExpr":
		if xast.TokStr(n, "op") == "|" {
			return e.emitConstraintType(n.Node("x"), scope) + " | " + e.emitConstraintType(n.Node("y"), scope)
		}
	}
	return e.emitType(n, scope, true)
}

func (e *Emitter) zeroValue(tnode *xast.Node, scope *Scope) string {
	if tnode == nil {
		return "nil"
	}
	n := unwrapParen(tnode)
	switch xast.Kind(n) {
	case "StarExpr":
		return "nil"
	case "ArrayType":
		if n.Node("len") == nil {
			return "nil"
		}
		elt := e.emitType(n.Node("elt"), scope, false)
		ln := e.emitExpr(n.Node("len"), scope, 0)
		return "([" + elt + "; " + ln + "])::zero()"
	case "MapType", "ChanType", "FuncType":
		return "nil"
	case "InterfaceType":
		return "nil"
	case "StructType":
		return e.emitInlineStructType(n, scope) + " {}"
	case "IndexExpr", "IndexListExpr":
		base := e.emitType(n.Node("x"), scope, false)
		var args []string
		if xast.Kind(n) == "IndexExpr" {
			args = []string{e.emitType(n.Node("index"), scope, false)}
		} else {
			for _, a := range n.List("indices") {
				args = append(args, e.emitType(a, scope, false))
			}
		}
		return base + "<" + strings.Join(args, ", ") + "> {}"
	case "Ident":
		name := n.Str("name")
		if name == "boolean" || name == "bool" {
			return "false"
		}
		if name == "string" || name == "String" {
			return `""`
		}
		if name == "integer" || name == "int" || name == "int8" || name == "int16" ||
			name == "int32" || name == "int64" || name == "uint" || name == "uint8" ||
			name == "uint16" || name == "uint32" || name == "uint64" || name == "uintptr" ||
			name == "byte" || name == "character" || name == "rune" {
			return "0"
		}
		if name == "float" || name == "float32" || name == "float64" || name == "complex32" || name == "complex64" {
			return "0.0"
		}
		if name == "Error" || name == "error" || name == "any" {
			return "nil"
		}
		if ti := e.resolveTypeInfo(n, scope); ti != nil {
			tk := ti.Kind
			if tk == "struct" {
				tp := emitTypeIndexParams(ti.TypeParams)
				return ti.XName + tp + " {}"
			}
			if tk == "interface" {
				return "nil"
			}
			sub := e.zeroValue(ti.TypeNode, scope)
			if sub != "nil" || xast.Kind(ti.TypeNode) == "Ident" {
				if xast.Kind(ti.TypeNode) == "Ident" {
					nm := ti.TypeNode.Str("name")
					if nm == "error" || nm == "any" {
						return "nil"
					}
				}
			}
			if tk == "alias" {
				return e.zeroValue(ti.TypeNode, scope)
			}
			return sub
		}
		if ti := e.Pkg.Types[name]; ti != nil {
			return e.zeroValue(ti.TypeNode, scope)
		}
		return "nil"
	case "SelectorExpr":
		if ti := e.resolveTypeInfo(n, scope); ti != nil && ti.Kind == "struct" {
			if x := n.Node("x"); xast.Kind(x) == "Ident" {
				if imp := e.Fm.ImportByName[x.Str("name")]; imp != nil {
					return e.importAlias(imp) + "::" + ti.XName + " {}"
				}
			}
			return ti.XName + " {}"
		}
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
			imp := e.Fm.ImportByName[x.Str("name")]
			if imp != nil {
				sname := naming.Pascal(sel.Str("name"))
				if imp.Pkg != nil {
					if lti := imp.Pkg.Types[sel.Str("name")]; lti != nil && lti.Kind == "struct" {
						return e.importAlias(imp) + "::" + lti.XName + " {}"
					}
				}
				if imp.XSyms != nil && imp.XSyms.Structs[sname] {
					return e.importAlias(imp) + "::" + sname + " {}"
				}
				if imp.XSyms != nil {
					if v, ok := naming.ReservedTypeNames[sname]; ok {
						sname = v
					}
					if z, ok := imp.XSyms.ScalarZero(sname); ok {
						return z
					}
				}
			}
		}
		return "nil"
	}
	return "nil"
}

func emitTypeIndexParams(tparams []packages.TypeParam) string {
	if len(tparams) == 0 {
		return ""
	}
	parts := make([]string, len(tparams))
	for i, tp := range tparams {
		parts[i] = naming.Pascal(tp.GoName)
	}
	return "<" + strings.Join(parts, ", ") + ">"
}
