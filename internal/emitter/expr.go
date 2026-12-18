package emitter

import (
	"fmt"
	"strconv"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/packages"
	"go2x/internal/xast"
)

func (e *Emitter) emitExpr(n *xast.Node, scope *Scope, ind int) string {
	return e.emitExprFull(n, scope, ind, 0, nil, "value")
}

func (e *Emitter) emitExprFull(n *xast.Node, scope *Scope, ind int, parentPrec int, expectedType *xast.Node, hint string) string {
	if n == nil {
		return ""
	}
	k := xast.Kind(n)
	switch k {
	case "Ident":
		return e.emitIdent(n, scope, hint)
	case "BasicLit":
		if xast.NodeKindOfLit(n) == "STRING" {
			return stringLiteralToX(n.StrDefault("value", `""`))
		}
		return n.StrDefault("value", "")
	case "ParenExpr":
		inner := e.emitExprFull(n.Node("x"), scope, ind, 0, expectedType, "value")
		return "(" + inner + ")"
	case "SelectorExpr":
		return e.emitSelector(n, scope, ind, hint)
	case "CompositeLit":
		return e.emitCompositeLit(n, scope, ind, expectedType)
	case "CallExpr":
		return e.emitCall(n, scope, ind)
	case "IndexExpr":
		return e.emitIndexExpr(n, scope, ind)
	case "IndexListExpr":
		base := e.emitExprFull(n.Node("x"), scope, ind, 0, nil, "type")
		var args []string
		for _, a := range n.List("indices") {
			args = append(args, e.emitType(a, scope, false))
		}
		return base + "<" + strings.Join(args, ", ") + ">"
	case "SliceExpr":
		return e.emitSliceExpr(n, scope, ind)
	case "TypeAssertExpr":
		inner := e.emitExpr(n.Node("x"), scope, ind)
		if xk := xast.Kind(n.Node("x")); xk == "BinaryExpr" || xk == "UnaryExpr" {
			inner = "(" + inner + ")"
		}
		tstr := e.emitType(n.Node("type"), scope, false)
		return "assert_as<" + tstr + ">(" + inner + ")"
	case "StarExpr":
		inner := e.emitExprFull(n.Node("x"), scope, ind, 6, nil, "value")
		if xk := xast.Kind(n.Node("x")); xk == "BinaryExpr" || xk == "UnaryExpr" {
			inner = "(" + inner + ")"
		}
		return "*" + inner
	case "UnaryExpr":
		return e.emitUnary(n, scope, ind)
	case "BinaryExpr":
		return e.emitBinary(n, scope, ind, parentPrec)
	case "FuncLit":
		return e.emitFuncLit(n, scope, ind)
	case "KeyValueExpr":
		return e.emitExpr(n.Node("key"), scope, ind) + ": " + e.emitExpr(n.Node("value"), scope, ind)
	case "Ellipsis":
		return "..."
	case "ArrayType":
		return e.emitType(n, scope, false)
	case "StructType":
		return e.emitInlineStructType(n, scope)
	case "MapType":
		return e.emitType(n, scope, false)
	case "ChanType":
		return e.emitType(n, scope, false)
	case "FuncType":
		return e.emitType(n, scope, false)
	case "InterfaceType":
		return e.emitType(n, scope, false)
	}
	unsupported("unsupported expression node %s", k)
	return ""
}

func (e *Emitter) emitIdent(n *xast.Node, scope *Scope, hint string) string {
	name := n.Str("name")
	if name == "true" || name == "false" || name == "nil" {
		return name
	}
	if name == "_" {
		return "_"
	}
	var b *Binding
	if scope != nil {
		b = scope.Lookup(name)
	}
	if b != nil {
		return b.XName
	}
	if imp := e.Fm.ImportByName[name]; imp != nil && hint != "type" {
		return e.importAlias(imp)
	}
	if d := e.Pkg.Decls[name]; d != nil {
		return d.XName
	}
	if hint == "type" {
		if v, ok := naming.BuiltinTypeMap[name]; ok {
			return v
		}
		return naming.SafeIdent(naming.Pascal(name))
	}
	if name == "iota" {
		return "iota"
	}
	if len(e.Fm.DotImports) > 0 {
		if sym, ok := e.dotImportSymbol(name, "value"); ok {
			return sym
		}
	}
	if v, ok := naming.BuiltinTypeMap[name]; ok {
		return v
	}
	if naming.BuiltinFuncs[name] {
		return name
	}
	return naming.SafeIdent(naming.Snake(name))
}

func (e *Emitter) emitReceiver(n *xast.Node, scope *Scope, ind int) string {
	s := e.emitExprFull(n, scope, ind, 6, nil, "value")
	k := xast.Kind(n)
	if k == "UnaryExpr" || k == "StarExpr" || k == "BinaryExpr" {
		return "(" + s + ")"
	}
	if strings.HasPrefix(s, "&") || strings.HasPrefix(s, "*") {
		return "(" + s + ")"
	}
	return s
}

func (e *Emitter) emitSelector(n *xast.Node, scope *Scope, ind int, hint string) string {
	x := n.Node("x")
	sel := n.Node("sel")
	selName := ""
	if xast.Kind(sel) == "Ident" {
		selName = sel.Str("name")
	} else {
		selName = fmt.Sprint(sel)
	}
	// Go method expressions (`T.M`, `(*T).M`, `pkg.T.M`, `G[int].M`) select
	// a method on a type rather than on a value. X spells these with a static
	// type path `(Type)::method` (or `Type::method`), so emitting a normal
	// value selector here would be rejected as a field access on a type.
	if e.isTypeExpr(x, scope) {
		ts := e.emitType(x, scope, false)
		if xast.Kind(x) == "StarExpr" {
			ts = "(" + ts + ")"
		}
		return ts + "::" + e.methodExpressionName(x, selName, scope)
	}
	if xast.Kind(x) == "Ident" {
		xnameGo := x.Str("name")
		var b *Binding
		if scope != nil {
			b = scope.Lookup(xnameGo)
		}
		if b == nil {
			if imp := e.Fm.ImportByName[xnameGo]; imp != nil {
				alias := e.importAlias(imp)
				mapped := e.mapPkgSymbol(imp, selName, hint)
				return alias + "::" + mapped
			}
		}
	}
	xs := e.emitReceiver(x, scope, ind)
	recvT := e.inferType(x, scope, nil)
	var ti *packages.TypeInfo
	if recvT != nil {
		ti = e.resolveTypeInfo(e.unwrapPtr(recvT), scope)
	}
	if ti != nil {
		if fi := ti.FieldByGo[selName]; fi != nil && e.memberAccessible(fi.GoName, fi.Owner, ti.Owner) {
			return xs + "." + fi.XName
		}
		if mi := ti.Methods[selName]; mi != nil && e.memberAccessible(mi.GoName, mi.Owner, ti.Owner) {
			return xs + "." + mi.XName
		}
		if path, explicit, fi, mi := e.lookupEmbeddedMemberPath(ti, selName, scope, map[string]bool{}); fi != nil {
			if ti.Kind == "interface" {
				// Interface embeddings (`) extends ...`) expose promoted
				// methods directly on values of the interface type; no
				// intermediate field exists at runtime.
				return xs + "." + fi.XName
			}
			if explicit || e.xMemberNameCollides(ti, fi.XName) {
				return xs + "." + path + "." + fi.XName
			}
			return xs + "." + fi.XName
		} else if mi != nil {
			if ti.Kind == "interface" {
				return xs + "." + mi.XName
			}
			// Package-level structs forward promoted methods through explicit
			// wrapper methods (see emitEmbeddedWrappers), so call the wrapper
			// directly. Local structs have no wrappers and their embedded
			// fields are named, so descend through the field path.
			if ti.Local || ti.DefinedOverNamed || e.xMemberNameCollides(ti, mi.XName) {
				if path != "" {
					return xs + "." + path + "." + mi.XName
				}
				return xs + "." + mi.XName
			}
			return xs + "." + mi.XName
		}
		if sub, ok := e.namedEmbeddedExternalSelector(ti, selName, scope, hint); ok {
			return xs + "." + sub
		}
	}
	kindArg := "field"
	if hint == "call" {
		kindArg = "method"
	}
	name := naming.SnakeKind(kindArg, selName)
	if hint != "call" {
		if fname, ok := e.externalFieldXName(recvT, scope, selName); ok {
			name = fname
		}
	}
	return xs + "." + name
}

func (e *Emitter) methodExpressionName(x *xast.Node, selName string, scope *Scope) string {
	if ti := e.resolveTypeInfo(x, scope); ti != nil {
		if mi := ti.Methods[selName]; mi != nil && mi.XName != "" && e.memberAccessible(mi.GoName, mi.Owner, ti.Owner) {
			return mi.XName
		}
	}
	base := e.unwrapPtr(unwrapParen(x))
	if xast.Kind(base) == "SelectorExpr" {
		bx := base.Node("x")
		bsel := base.Node("sel")
		if xast.Kind(bx) == "Ident" && xast.Kind(bsel) == "Ident" && (scope == nil || scope.Lookup(bx.Str("name")) == nil) {
			if imp := e.Fm.ImportByName[bx.Str("name")]; imp != nil && imp.XSyms != nil {
				recv := naming.Pascal(bsel.Str("name"))
				if v, ok := naming.ReservedTypeNames[recv]; ok {
					recv = v
				}
				cand := naming.Snake(selName)
				if imp.XSyms.Methods[recv][cand] {
					return naming.SafeIdent(cand)
				}
			}
		}
	}
	return naming.SnakeKind("method", selName)
}

func (e *Emitter) externalFieldXName(recvT *xast.Node, scope *Scope, goField string) (string, bool) {
	if recvT == nil {
		return "", false
	}
	t := unwrapParen(e.unwrapPtr(recvT))
	if xast.Kind(t) != "SelectorExpr" {
		return "", false
	}
	x := t.Node("x")
	sel := t.Node("sel")
	if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
		return "", false
	}
	if scope != nil && scope.Lookup(x.Str("name")) != nil {
		return "", false
	}
	imp := e.Fm.ImportByName[x.Str("name")]
	if imp == nil {
		return "", false
	}
	if imp.Path == "archive/zip" {
		if fname, ok := zipExternalField(sel.Str("name"), goField); ok {
			return fname, true
		}
	}
	if imp.XSyms == nil {
		return "", false
	}
	pa := naming.Pascal(sel.Str("name"))
	if v, ok := naming.ReservedTypeNames[pa]; ok {
		pa = v
	}
	fields, ok := imp.XSyms.StructFields[pa]
	if !ok {
		return "", false
	}
	cand := naming.Snake(goField)
	alt := cand + "_field"
	hasCand := false
	hasAlt := false
	for _, f := range fields {
		if f == cand {
			hasCand = true
		}
		if f == alt {
			hasAlt = true
		}
	}
	if hasCand {
		return cand, true
	}
	if hasAlt {
		return alt, true
	}
	return "", false
}

// memberAccessible reports whether a field or method identifier declared in
// the given package can be selected from the package currently being emitted.
// Unexported members of an embedded type from another package are distinct
// package-scoped identifiers in Go: they are neither accessible nor promoted
// here, and must not shadow same-named members from a same-package embedding
// (for example modfetch.dbClient embedding both *sumdb.Client and *dbBase).
func (e *Emitter) memberAccessible(goName string, memberOwner, typeOwner *packages.PackageModel) bool {
	if naming.FirstRuneIsUpper(goName) {
		return true
	}
	owner := memberOwner
	if owner == nil {
		owner = typeOwner
	}
	if owner == nil || e.Pkg == nil {
		return true
	}
	return owner == e.Pkg
}

func (e *Emitter) lookupEmbeddedMemberInfo(ti *packages.TypeInfo, selName string, scope *Scope, seen map[string]bool) (*packages.FieldInfo, *packages.MethodInfo) {
	key := ti.GoName
	if key == "" {
		key = fmt.Sprintf("%p", ti)
	}
	if seen[key] {
		return nil, nil
	}
	seen[key] = true
	for _, fi := range ti.Fields {
		if !fi.Embedded {
			continue
		}
		owner := fi.Owner
		if owner == nil {
			owner = ti.Owner
		}
		e.markTypeNodeOwner(fi.TypeNode, owner)
		sub := e.resolveTypeInfo(fi.TypeNode, scope)
		if sub == nil {
			continue
		}
		if sf := sub.FieldByGo[selName]; sf != nil && e.memberAccessible(sf.GoName, sf.Owner, sub.Owner) {
			return sf, nil
		}
		if sm := sub.Methods[selName]; sm != nil && e.memberAccessible(sm.GoName, sm.Owner, sub.Owner) {
			return nil, sm
		}
		if sub.Kind == "struct" {
			if sf, sm := e.lookupEmbeddedMemberInfo(sub, selName, scope, seen); sf != nil || sm != nil {
				return sf, sm
			}
		}
	}
	return nil, nil
}

func (e *Emitter) lookupEmbeddedMember(ti *packages.TypeInfo, selName string, scope *Scope, seen map[string]bool) string {
	fi, mi := e.lookupEmbeddedMemberInfo(ti, selName, scope, seen)
	if fi != nil {
		return fi.XName
	}
	if mi != nil {
		return mi.XName
	}
	return ""
}

func (e *Emitter) xMemberNameCollides(ti *packages.TypeInfo, xname string) bool {
	if ti == nil || xname == "" {
		return false
	}
	for _, fi := range ti.Fields {
		if fi != nil && fi.XName == xname {
			return true
		}
	}
	for _, mi := range ti.Methods {
		if mi != nil && mi.XName == xname {
			return true
		}
	}
	return false
}

// lookupEmbeddedMemberPath is like lookupEmbeddedMemberInfo but also returns
// the dotted path of embedded field names leading to the member, so callers
// can emit an explicit selector such as p.Pattern.affix when promoted-member
// access would be ambiguous.
// embeddedFieldNeedsNamed reports whether an embedded field must be emitted as
// a named field instead of anonymous embedding. X flattens promoted methods
// into wrapper functions named after the snake-case member, so an embedded
// type (local, external, value or pointer) whose promoted member collides with
// a method or field of the outer struct (for example Pinner.unpin from its
// embedded *pinner) makes the compiler reject duplicate wrappers.
func (e *Emitter) embeddedFieldNeedsNamed(ti *packages.TypeInfo, fi *packages.FieldInfo, scope *Scope) bool {
	// X embedded fields are always emitted as ordinary snake_case fields with
	// explicit forwarding wrappers (the established x-lang convention). This
	// keeps field access and promoted-method calls consistent with method and
	// field fallback naming, and avoids relying on compiler-synthesized
	// wrappers whose snake-case names can collide with outer methods.
	return ti != nil && fi != nil && fi.Embedded
}

func (e *Emitter) embeddedFieldNeedsNamedCollision(ti *packages.TypeInfo, fi *packages.FieldInfo, scope *Scope) bool {
	if ti == nil || fi == nil || !fi.Embedded {
		return false
	}
	outer := map[string]bool{}
	for _, mi := range ti.Methods {
		if mi != nil && mi.XName != "" {
			outer[mi.XName] = true
		}
	}
	for _, of := range ti.Fields {
		if of != nil && of != fi && of.XName != "" && !of.Embedded {
			outer[of.XName] = true
		}
	}
	if len(outer) == 0 {
		return false
	}
	raw := unwrapParen(fi.TypeNode)
	typ := e.unwrapPtr(raw)
	// Local (or modelled) embedded types: collect promoted members recursively,
	// including non-struct defined types that carry methods (for example
	// reflectlite.Value embedding Flag).
	if sub := e.resolveTypeInfo(typ, scope); sub != nil {
		seen := map[*packages.TypeInfo]bool{}
		var collect func(*packages.TypeInfo) bool
		collect = func(cur *packages.TypeInfo) bool {
			if cur == nil || seen[cur] {
				return false
			}
			seen[cur] = true
			for _, mi := range cur.Methods {
				if mi != nil && outer[mi.XName] {
					return true
				}
			}
			for _, f := range cur.Fields {
				if f != nil && outer[f.XName] {
					return true
				}
			}
			for _, f := range cur.Fields {
				if f == nil || !f.Embedded {
					continue
				}
				if collect(e.resolveTypeInfo(f.TypeNode, scope)) {
					return true
				}
			}
			return false
		}
		if collect(sub) {
			return true
		}
	}
	if xast.Kind(typ) != "SelectorExpr" {
		return false
	}
	x := typ.Node("x")
	sel := typ.Node("sel")
	if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
		return false
	}
	if scope != nil && scope.Lookup(x.Str("name")) != nil {
		return false
	}
	imp := e.Fm.ImportByName[x.Str("name")]
	if imp == nil || imp.XSyms == nil {
		return false
	}
	recv := naming.Pascal(sel.Str("name"))
	if v, ok := naming.ReservedTypeNames[recv]; ok {
		recv = v
	}
	for name := range imp.XSyms.Methods[recv] {
		if outer[name] {
			return true
		}
	}
	for _, f := range imp.XSyms.StructFields[recv] {
		if outer[f] {
			return true
		}
	}
	return false
}

// namedEmbeddedExternalSelector resolves a promoted member of an external
// stdlib embedded field that was emitted as a named field (see
// embeddedFieldNeedsNamed), returning "Field.member".
func (e *Emitter) namedEmbeddedExternalSelector(ti *packages.TypeInfo, selName string, scope *Scope, hint string) (string, bool) {
	if ti == nil {
		return "", false
	}
	for _, fi := range ti.Fields {
		if !e.embeddedFieldNeedsNamed(ti, fi, scope) {
			continue
		}
		typ := unwrapParen(e.unwrapPtr(fi.TypeNode))
		if xast.Kind(typ) != "SelectorExpr" {
			continue
		}
		x := typ.Node("x")
		sel := typ.Node("sel")
		if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
			continue
		}
		imp := e.Fm.ImportByName[x.Str("name")]
		if imp == nil || imp.XSyms == nil {
			continue
		}
		recv := naming.Pascal(sel.Str("name"))
		if v, ok := naming.ReservedTypeNames[recv]; ok {
			recv = v
		}
		if hint == "call" {
			cand := naming.SnakeKind("method", selName)
			if imp.XSyms.Methods[recv][cand] {
				return fi.XName + "." + cand, true
			}
			continue
		}
		for _, f := range imp.XSyms.StructFields[recv] {
			if f == naming.Snake(selName) || f == naming.Snake(selName)+"_field" {
				return fi.XName + "." + f, true
			}
		}
	}
	return "", false
}

// lookupEmbeddedMemberPath is like lookupEmbeddedMemberInfo but also returns
// the dotted path of embedded field names leading to the member, so callers
// can emit an explicit selector such as p.Pattern.affix when promoted-member
// access would be ambiguous.
func (e *Emitter) lookupEmbeddedMemberPath(ti *packages.TypeInfo, selName string, scope *Scope, seen map[string]bool) (string, bool, *packages.FieldInfo, *packages.MethodInfo) {
	key := ti.GoName
	if key == "" {
		key = fmt.Sprintf("%p", ti)
	}
	if seen[key] {
		return "", false, nil, nil
	}
	seen[key] = true
	for _, fi := range ti.Fields {
		if !fi.Embedded {
			continue
		}
		owner := fi.Owner
		if owner == nil {
			owner = ti.Owner
		}
		e.markTypeNodeOwner(fi.TypeNode, owner)
		sub := e.resolveTypeInfo(fi.TypeNode, scope)
		namedEmbedded := e.embeddedFieldNeedsNamed(ti, fi, scope)
		seg := fi.XName
		if seg == "" {
			seg = naming.Pascal(fi.GoName)
		}
		if sub == nil {
			if vf := e.variantStructField(packages.BaseTypeName(fi.TypeNode), selName); vf != nil {
				return seg, namedEmbedded, vf, nil
			}
			continue
		}
		if sf := sub.FieldByGo[selName]; sf != nil && e.memberAccessible(sf.GoName, sf.Owner, sub.Owner) {
			return seg, namedEmbedded, sf, nil
		}
		if sm := sub.Methods[selName]; sm != nil && e.memberAccessible(sm.GoName, sm.Owner, sub.Owner) {
			return seg, namedEmbedded, nil, sm
		}
		if sub.Kind == "struct" {
			if rest, subExplicit, sf, sm := e.lookupEmbeddedMemberPath(sub, selName, scope, seen); sf != nil || sm != nil {
				return seg + "." + rest, namedEmbedded || subExplicit, sf, sm
			}
		}
		if vf := e.variantStructField(sub.GoName, selName); vf != nil {
			return seg, namedEmbedded, vf, nil
		}
	}
	return "", false, nil, nil
}

// variantStructField searches every file declaration of goName for a field
// named selName. Build-tagged files often declare the same type (for example
// runtime.mOS) with platform-specific fields; the package-wide model keeps
// only one variant, while selectors in another platform's file still need to
// resolve the promoted field and its embedded path.
func (e *Emitter) variantStructField(goName, selName string) *packages.FieldInfo {
	if e.Pkg == nil || goName == "" {
		return nil
	}
	methodNames := map[string]bool{}
	if base := e.lookupPkgType(goName); base != nil {
		for _, m := range base.MethodList {
			if m != nil && m.XName != "" {
				methodNames[m.XName] = true
			}
		}
	}
	find := func(fields []*xast.Node) *packages.FieldInfo {
		for _, f := range fields {
			names := f.List("names")
			typ := f.Node("type")
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				if base != selName {
					continue
				}
				desired := naming.SnakeKind("field", base)
				if _, builtin := naming.BuiltinTypeMap[base]; builtin {
					desired = base
					if base == "error" {
						desired = "error_field"
					}
				}
				if methodNames[desired] {
					desired += "_field"
				}
				return &packages.FieldInfo{
					GoName: selName, XName: desired, TypeNode: typ, Embedded: true,
					GoFieldNames: []string{selName}, Owner: e.Pkg,
				}
			}
			for _, nm := range names {
				if nm.Str("name") != selName {
					continue
				}
				desired := naming.SnakeKind("field", selName)
				if methodNames[desired] {
					desired += "_field"
				}
				return &packages.FieldInfo{
					GoName: selName, XName: desired, TypeNode: typ,
					GoFieldNames: []string{selName}, Owner: e.Pkg,
				}
			}
		}
		return nil
	}
	for _, fm := range e.Pkg.Files {
		if fm == nil || fm.Ast == nil {
			continue
		}
		for _, d := range fm.Ast.List("decls") {
			if xast.Kind(d) != "GenDecl" || xast.TokStr(d, "tok") != "type" {
				continue
			}
			for _, sp := range d.List("specs") {
				if xast.Kind(sp) != "TypeSpec" || sp.Node("name").Str("name") != goName {
					continue
				}
				tn := sp.Node("type")
				if xast.Kind(tn) != "StructType" {
					continue
				}
				var fields []*xast.Node
				if fl := tn.Node("fields"); fl != nil {
					fields = fl.List("list")
				}
				if vf := find(fields); vf != nil {
					e.markTypeNodeOwner(vf.TypeNode, e.Pkg)
					return vf
				}
			}
		}
	}
	return nil
}

func (e *Emitter) emitUnary(n *xast.Node, scope *Scope, ind int) string {
	op := xast.TokStr(n, "op")
	x := n.Node("x")
	switch op {
	case "!":
		inner := e.emitExprFull(x, scope, ind, 6, nil, "value")
		if xast.Kind(x) == "BinaryExpr" {
			inner = "(" + inner + ")"
		}
		return "not " + inner
	case "^":
		return "~" + e.emitExprFull(x, scope, ind, 6, nil, "value")
	case "&":
		if xast.Kind(x) == "CompositeLit" {
			val := e.emitCompositeLit(x, scope, ind, nil)
			if strings.HasSuffix(val, "::with_length(0)") || strings.HasSuffix(val, "::new()") {
				// X cannot take the address of a make(...) constructor such as
				// [T]::with_length(0) or {K: V}::new(); allocate a local instead.
				t := x.Node("type")
				tstr := e.emitType(t, scope, false)
				return "(function() -> &" + tstr + " { let mutable v = " + val + "; return &v })()"
			}
			return "&" + val
		}
		inner := e.emitExprFull(x, scope, ind, 6, nil, "value")
		return "&" + inner
	case "<-":
		chanS := e.emitExprFull(x, scope, ind, 6, nil, "value")
		if needsParenChan(x) {
			chanS = "(" + chanS + ")"
		}
		return chanS + ".receive()"
	case "+", "-":
		inner := e.emitExprFull(x, scope, ind, 6, nil, "value")
		if xk := xast.Kind(x); xk == "BinaryExpr" || xk == "UnaryExpr" {
			inner = "(" + inner + ")"
		}
		return op + inner
	case "*":
		return "*" + e.emitExprFull(x, scope, ind, 6, nil, "value")
	}
	return op + e.emitExprFull(x, scope, ind, 6, nil, "value")
}

func needsParenChan(x *xast.Node) bool {
	switch xast.Kind(x) {
	case "BinaryExpr", "UnaryExpr":
		return true
	}
	return false
}

func (e *Emitter) emitBinary(n *xast.Node, scope *Scope, ind int, parentPrec int) string {
	op := xast.TokStr(n, "op")
	x := n.Node("x")
	y := n.Node("y")
	opx := op
	if op == "&&" {
		opx = "and"
	} else if op == "||" {
		opx = "or"
	}
	left := e.emitExpr(x, scope, ind)
	if xast.Kind(x) == "BinaryExpr" && xast.TokStr(x, "op") != op {
		left = "(" + left + ")"
	}
	if op == "&^" {
		rv := e.bitclearOperand(y, x, scope, ind)
		return left + " & ~" + rv
	}
	right := e.emitExpr(y, scope, ind)
	if xast.Kind(y) == "BinaryExpr" {
		right = "(" + right + ")"
	}
	return left + " " + opx + " " + right
}

func (e *Emitter) bitclearOperand(y, leftNode *xast.Node, scope *Scope, ind int) string {
	rv := e.emitExprFull(y, scope, ind, 6, nil, "value")
	yk := xast.Kind(y)
	cast := false
	switch yk {
	case "BasicLit":
		lk := xast.NodeKindOfLit(y)
		cast = lk == "INT" || lk == "CHAR"
	case "Ident", "SelectorExpr", "ParenExpr", "BinaryExpr", "UnaryExpr":
		cast = true
	}
	if xast.Kind(y) == "BinaryExpr" {
		rv = "(" + rv + ")"
	}
	if cast && !e.isUntypedConstExpr(leftNode, scope) {
		if ts, ok := e.bitclearCastType(leftNode, scope); ok {
			return "(" + rv + " as " + ts + ")"
		}
	}
	return rv
}

func (e *Emitter) bitclearCastType(leftNode *xast.Node, scope *Scope) (string, bool) {
	lt := e.inferType(leftNode, scope, nil)
	if lt == nil {
		return "", false
	}
	base := unwrapParen(lt)
	castable := false
	if xast.Kind(base) == "Ident" {
		nm := base.Str("name")
		_, isBuiltin := naming.BuiltinTypeMap[nm]
		switch nm {
		case "bool", "string", "error", "any":
			isBuiltin = false
		}
		if isBuiltin {
			castable = true
		}
		if ti := e.resolveTypeInfo(base, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
			castable = true
		}
	}
	if xast.Kind(base) == "SelectorExpr" {
		if ti := e.resolveTypeInfo(base, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
			castable = true
		}
	}
	if castable {
		ts := e.emitType(base, scope, false)
		baseName := ""
		if xast.Kind(base) == "Ident" {
			baseName = base.Str("name")
		}
		if !naming.BuiltinTypeNames[baseName] && baseName != "int" && baseName != "uint" && baseName != "uintptr" {
			if owner := e.typeNodePkg(base); owner != nil && owner != e.Pkg {
				for _, imp := range e.Fm.Imports {
					if imp.Pkg == owner {
						ts = e.importAlias(imp) + "::" + ts
						break
					}
				}
			}
		}
		return ts, true
	}
	return "", false
}

func (e *Emitter) isUntypedConstExpr(n *xast.Node, scope *Scope) bool {
	if n == nil {
		return false
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return e.isUntypedConstExpr(n.Node("x"), scope)
	case "BasicLit":
		return xast.NodeKindOfLit(n) == "INT" || xast.NodeKindOfLit(n) == "CHAR"
	case "Ident":
		name := n.Str("name")
		if scope != nil {
			if b := scope.Lookup(name); b != nil {
				if b.Kind == "const" || b.HasConst {
					return b.TypeNode == nil
				}
				return false
			}
		}
		if d := e.Pkg.Decls[name]; d != nil && d.Kind == "const" {
			if d.TypeNode != nil {
				return false
			}
			if d.Spec != nil && d.Spec.Node("type") != nil {
				return false
			}
			return true
		}
		return false
	case "UnaryExpr", "BinaryExpr":
		return e.isUntypedConstExpr(n.Node("x"), scope) && e.isUntypedConstExpr(n.Node("y"), scope)
	}
	return false
}

func (e *Emitter) emitIndexExpr(n *xast.Node, scope *Scope, ind int) string {
	x := n.Node("x")
	idx := n.Node("index")
	if e.isGenericIndex(x, idx, scope) {
		base := e.emitExprFull(x, scope, ind, 0, nil, "value")
		return base + "<" + e.emitType(idx, scope, false) + ">"
	}
	base := e.emitReceiver(x, scope, ind)
	return base + "[" + e.emitExpr(idx, scope, ind) + "]"
}

func (e *Emitter) isGenericIndex(x, idx *xast.Node, scope *Scope) bool {
	if xast.Kind(idx) == "Ident" && scope != nil {
		nm := idx.Str("name")
		if scope.Lookup(nm) == nil && scope.LookupConstraint(nm) != nil {
			return true
		}
	}
	if xast.Kind(x) == "Ident" {
		name := x.Str("name")
		if scope != nil && scope.Lookup(name) != nil {
			return false
		}
		if d := e.Pkg.Decls[name]; d != nil && (d.Kind == "func" || d.Kind == "type") {
			if d.Kind == "func" && d.Node != nil {
				if ft := d.Node.Node("type"); ft != nil && ft.Node("type_params") != nil {
					return true
				}
			}
			if d.Kind == "type" && d.Spec != nil && d.Spec.Node("type_params") != nil {
				return true
			}
		}
		if ti := e.lookupPkgType(name); ti != nil && len(ti.TypeParams) > 0 {
			return true
		}
	}
	if xast.Kind(x) == "SelectorExpr" {
		xsel := x.Node("x")
		sel := x.Node("sel")
		if xast.Kind(xsel) == "Ident" && xast.Kind(sel) == "Ident" {
			imp := e.Fm.ImportByName[xsel.Str("name")]
			if imp != nil && imp.Pkg != nil {
				d := imp.Pkg.Decls[sel.Str("name")]
				if d != nil && d.Kind == "func" && d.Node != nil {
					if ft := d.Node.Node("type"); ft != nil && ft.Node("type_params") != nil {
						return true
					}
				}
				if d != nil && d.Kind == "type" && d.Spec != nil && d.Spec.Node("type_params") != nil {
					return true
				}
			}
		}
	}
	return false
}

func (e *Emitter) sliceResultTypeText(x *xast.Node, scope *Scope) (string, bool) {
	tx := e.inferType(x, scope, nil)
	if tx == nil {
		return "", false
	}
	t := unwrapParen(e.unwrapPtr(tx))
	if u, _ := e.resolveUnderlyingTypeNode(t, scope); u != nil {
		t = u
	}
	if xast.Kind(t) == "ArrayType" {
		if elt := t.Node("elt"); elt != nil {
			return "[" + e.emitType(elt, scope, false) + "]", true
		}
	}
	return "", false
}

func (e *Emitter) emitSliceExpr(n *xast.Node, scope *Scope, ind int) string {
	x := n.Node("x")
	low := n.Node("low")
	high := n.Node("high")
	mx := n.Node("max")
	base := e.emitReceiver(x, scope, ind)
	if n.Bool("slice3") && mx != nil {
		// X expresses Go's full slice a[low:high:max] as a slice expression
		// followed by with_max_capacity(max); this preserves the backing array
		// and capacity without allocating a fresh slice.
		loS := ""
		if low != nil {
			loS = e.emitExpr(low, scope, ind)
		}
		hiS := ""
		if high != nil {
			hiS = e.emitExpr(high, scope, ind)
		}
		mxS := e.emitExpr(mx, scope, ind)
		var part string
		if low == nil {
			if high != nil {
				part = base + "[..<" + hiS + "]"
			} else {
				part = base + "[..]"
			}
		} else if high != nil {
			part = base + "[" + loS + "..<" + hiS + "]"
		} else {
			part = base + "[" + loS + "..]"
		}
		return part + ".with_max_capacity(" + mxS + ")"
	}
	if low == nil && high == nil {
		return base + "[..]"
	}
	if low == nil {
		return base + "[..<" + e.emitExpr(high, scope, ind) + "]"
	}
	if high == nil {
		if mx != nil {
			return base + "[" + e.emitExpr(low, scope, ind) + "..<" + e.emitExpr(mx, scope, ind) + "]"
		}
		return base + "[" + e.emitExpr(low, scope, ind) + "..]"
	}
	lo := e.emitExpr(low, scope, ind)
	hi := e.emitExpr(high, scope, ind)
	return base + "[" + lo + "..<" + hi + "]"
}

func (e *Emitter) emitCompositeLit(n *xast.Node, scope *Scope, ind int, expectedType *xast.Node) string {
	t := n.Node("type")
	if t == nil {
		t = expectedType
	}
	if t == nil {
		unsupported("composite literal without type")
	}
	elts := n.List("elts")
	tk := xast.Kind(t)
	if tk == "StarExpr" {
		// Elided pointer element literal, e.g. []*T{{...}}: the element is
		// implicitly a pointer, so emit &T{...} around the inner literal.
		clone := xast.New(map[string]any{})
		for key, val := range n.M {
			clone.M[key] = val
		}
		clone.M["type"] = t.Node("x")
		return "&" + e.emitCompositeLit(clone, scope, ind, nil)
	}
	if tk == "ArrayType" {
		eltType := t.Node("elt")
		lenNode := t.Node("len")
		if lenNode == nil {
			tstr := "[" + e.emitType(eltType, scope, false) + "]"
			if len(elts) == 0 {
				return ctorPrefix(tstr) + "::with_length(0)"
			}
			parts := make([]string, 0, len(elts))
			for _, el := range elts {
				if xast.Kind(el) == "KeyValueExpr" {
					parts = append(parts, e.emitKVExpr(el, eltType, nil, scope, ind))
				} else {
					parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
				}
			}
			return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
		}
		var tstr string
		if xast.Kind(lenNode) == "Ellipsis" {
			length := strconv.Itoa(e.arrayLiteralLen(elts, scope))
			tstr = "[" + e.emitType(eltType, scope, false) + "; " + length + "]"
		} else {
			tstr = e.emitType(t, scope, false)
		}
		if len(elts) == 0 {
			return ctorPrefix(tstr) + "::zero()"
		}
		parts := make([]string, 0, len(elts))
		for _, el := range elts {
			if xast.Kind(el) == "KeyValueExpr" {
				parts = append(parts, e.emitExpr(el.Node("key"), scope, ind)+": "+
					e.emitExprFull(el.Node("value"), scope, ind, 0, eltType, "value"))
			} else {
				parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
			}
		}
		return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
	}
	if tk == "MapType" {
		keyT := t.Node("key")
		valT := t.Node("value")
		tstr := e.emitType(t, scope, false)
		if len(elts) == 0 {
			return ctorPrefix(tstr) + "::new()"
		}
		parts := make([]string, 0, len(elts))
		for _, el := range elts {
			if xast.Kind(el) == "KeyValueExpr" {
				ke := e.emitExprFull(el.Node("key"), scope, ind, 0, keyT, "value")
				ve := e.emitExprFull(el.Node("value"), scope, ind, 0, valT, "value")
				parts = append(parts, ke+": "+ve)
			} else {
				parts = append(parts, e.emitExpr(el, scope, ind))
			}
		}
		return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
	}
	if tk == "StructType" {
		tstr := e.emitInlineStructType(t, scope)
		return e.emitStructLiteral(tstr, t, elts, scope, ind, nil)
	}
	var tstr string
	switch tk {
	case "Ident", "SelectorExpr", "IndexExpr", "IndexListExpr":
		tstr = e.emitType(t, scope, false)
	default:
		tstr = e.emitExprFull(t, scope, ind, 0, nil, "type")
	}
	ti := e.resolveTypeInfo(t, scope)
	if ti != nil && ti.Kind == "struct" {
		return e.emitStructLiteral(tstr, ti.TypeNode, elts, scope, ind, ti)
	}
	if ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
		ut := ti.TypeNode
		seenT := map[*packages.TypeInfo]bool{ti: true}
		for xast.Kind(ut) != "ArrayType" && xast.Kind(ut) != "MapType" && xast.Kind(ut) != "StructType" {
			k := xast.Kind(ut)
			if k != "Ident" && k != "SelectorExpr" && k != "StarExpr" {
				break
			}
			sub := e.resolveTypeInfo(ut, scope)
			if sub == nil || seenT[sub] || sub.TypeNode == nil {
				break
			}
			seenT[sub] = true
			ut = sub.TypeNode
		}
		uk := xast.Kind(ut)
		if uk == "ArrayType" {
			eltType := ut.Node("elt")
			if ut.Node("len") == nil {
				if len(elts) == 0 {
					return ctorPrefix(tstr) + "::with_length(0)"
				}
				parts := make([]string, 0, len(elts))
				for _, el := range elts {
					if xast.Kind(el) == "KeyValueExpr" {
						parts = append(parts, e.emitKVExpr(el, eltType, nil, scope, ind))
					} else {
						parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
					}
				}
				return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
			}
			if len(elts) == 0 {
				return ctorPrefix(tstr) + " {}"
			}
			parts := make([]string, 0, len(elts))
			for _, el := range elts {
				if xast.Kind(el) == "KeyValueExpr" {
					parts = append(parts, e.emitExpr(el.Node("key"), scope, ind)+": "+
						e.emitExprFull(el.Node("value"), scope, ind, 0, eltType, "value"))
				} else {
					parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
				}
			}
			return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
		}
		if uk == "MapType" {
			keyT := ut.Node("key")
			valT := ut.Node("value")
			if len(elts) == 0 {
				return ctorPrefix(tstr) + "::new()"
			}
			parts := make([]string, 0, len(elts))
			for _, el := range elts {
				if xast.Kind(el) == "KeyValueExpr" {
					ke := e.emitExprFull(el.Node("key"), scope, ind, 0, keyT, "value")
					ve := e.emitExprFull(el.Node("value"), scope, ind, 0, valT, "value")
					parts = append(parts, ke+": "+ve)
				} else {
					parts = append(parts, e.emitExpr(el, scope, ind))
				}
			}
			return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
		}
	}
	extFields, hasExt := e.externalStructFields(t, scope)
	if hasExt && len(elts) > 0 && !allKeyValue(elts) {
		parts := make([]string, 0, len(elts))
		for i, el := range elts {
			if xast.Kind(el) == "KeyValueExpr" {
				ke := el.Node("key")
				goKey := ""
				if xast.Kind(ke) == "Ident" {
					goKey = ke.Str("name")
				}
				var fname string
				if goKey != "" {
					fname = naming.SafeIdent(naming.Snake(goKey))
				} else {
					fname = e.emitExpr(ke, scope, ind)
				}
				parts = append(parts, fname+": "+e.emitExpr(el.Node("value"), scope, ind))
			} else {
				fname := fmt.Sprintf("_%d", i)
				if i < len(extFields) {
					fname = extFields[i]
				}
				parts = append(parts, fname+": "+e.emitExpr(el, scope, ind))
			}
		}
		return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
	}
	return e.emitStructLiteral(tstr, nil, elts, scope, ind, nil)
}

func allKeyValue(elts []*xast.Node) bool {
	for _, el := range elts {
		if xast.Kind(el) != "KeyValueExpr" {
			return false
		}
	}
	return true
}

func arrayLiteralHasNonLiteralKey(elts []*xast.Node) bool {
	for _, el := range elts {
		if xast.Kind(el) != "KeyValueExpr" {
			continue
		}
		key := el.Node("key")
		if xast.Kind(key) != "BasicLit" {
			return true
		}
		if _, err := strconv.ParseInt(key.StrDefault("value", ""), 0, 64); err != nil {
			return true
		}
	}
	return false
}

func (e *Emitter) emitKVExpr(el *xast.Node, valType, keyType *xast.Node, scope *Scope, ind int) string {
	keyNode := el.Node("key")
	var ks string
	if keyType != nil {
		ks = e.emitExprFull(keyNode, scope, ind, 0, keyType, "value")
	} else {
		ks = e.emitExpr(keyNode, scope, ind)
	}
	vs := e.emitExprFull(el.Node("value"), scope, ind, 0, valType, "value")
	return ks + ": " + vs
}

func arrayLiteralLen(elts []*xast.Node) int {
	maxIdx := -1
	for i, el := range elts {
		if xast.Kind(el) == "KeyValueExpr" {
			key := el.Node("key")
			if xast.Kind(key) == "BasicLit" {
				if idx, err := strconv.ParseInt(key.StrDefault("value", ""), 0, 64); err == nil {
					if int(idx) > maxIdx {
						maxIdx = int(idx)
					}
				} else if i > maxIdx {
					maxIdx = i
				}
			} else if i > maxIdx {
				maxIdx = i
			}
		} else if i > maxIdx {
			maxIdx = i
		}
	}
	return maxIdx + 1
}

func (e *Emitter) arrayLiteralLen(elts []*xast.Node, scope *Scope) int {
	lookup := func(name string) (int64, bool) {
		if scope != nil {
			if b := scope.Lookup(name); b != nil && b.HasConst {
				return b.ConstVal, true
			}
		}
		if e.Pkg != nil {
			if v, ok := packages.ComputePackageConstInts(e.Pkg)[name]; ok {
				return v, true
			}
		}
		return 0, false
	}
	selectorLookup := func(pkgName, member string) (int64, bool) {
		imp := e.importBinding(pkgName, scope)
		if imp == nil || imp.Pkg == nil {
			return 0, false
		}
		if v, ok := packages.ComputePackageConstInts(imp.Pkg)[member]; ok {
			return v, true
		}
		return 0, false
	}
	maxIdx := -1
	next := 0
	for _, el := range elts {
		idx := next
		if xast.Kind(el) == "KeyValueExpr" {
			if v, ok := packages.EvalIntConstExprWithSelector(el.Node("key"), lookup, selectorLookup, 0); ok {
				idx = int(v)
			}
		}
		if idx > maxIdx {
			maxIdx = idx
		}
		next = idx + 1
	}
	return maxIdx + 1
}

func embeddedLiteralFieldName(base string) string {
	if _, builtin := naming.BuiltinTypeMap[base]; builtin {
		if base == "error" {
			return "Error"
		}
		return base
	}
	return naming.Pascal(base)
}

func (e *Emitter) fieldInfoForStruct(ti *packages.TypeInfo, stNode *xast.Node, scope *Scope, goKey string) (string, *xast.Node) {
	if ti != nil {
		if fi := ti.FieldByGo[goKey]; fi != nil {
			return fi.XName, fi.TypeNode
		}
		if _, ok := ti.Methods[goKey]; ok {
			return "", nil
		}
		return naming.SafeIdent(naming.Snake(goKey)), nil
	}
	if stNode != nil {
		var fields []*xast.Node
		if fl := stNode.Node("fields"); fl != nil {
			fields = fl.List("list")
		}
		for _, f := range fields {
			names := f.List("names")
			typ := f.Node("type")
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				if base == goKey {
					return embeddedLiteralFieldName(base), typ
				}
			} else {
				for _, nm := range names {
					if nm.Str("name") == goKey {
						return naming.SafeIdent(naming.Snake(goKey)), typ
					}
				}
			}
		}
		return naming.SafeIdent(naming.Snake(goKey)), nil
	}
	return naming.SafeIdent(naming.Snake(goKey)), nil
}

type orderedField struct {
	key string
	typ *xast.Node
}

func (e *Emitter) structFieldsOrdered(ti *packages.TypeInfo, stNode *xast.Node) []orderedField {
	var out []orderedField
	if ti != nil {
		for _, fi := range ti.Fields {
			if fi.Embedded {
				name := fi.XName
				if name == "" {
					name = naming.Pascal(fi.GoName)
				}
				out = append(out, orderedField{name, fi.TypeNode})
			} else {
				out = append(out, orderedField{fi.XName, fi.TypeNode})
			}
		}
		return out
	}
	if stNode != nil {
		var fields []*xast.Node
		if fl := stNode.Node("fields"); fl != nil {
			fields = fl.List("list")
		}
		for _, f := range fields {
			names := f.List("names")
			typ := f.Node("type")
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				if base == "" {
					base = "Embedded"
				}
				out = append(out, orderedField{embeddedLiteralFieldName(base), typ})
			} else {
				for _, nm := range names {
					out = append(out, orderedField{naming.SafeIdent(naming.Snake(nm.Str("name"))), typ})
				}
			}
		}
	}
	return out
}

func (e *Emitter) externalStructFields(tnode *xast.Node, scope *Scope) ([]string, bool) {
	n := unwrapParen(tnode)
	if xast.Kind(n) == "Ident" {
		name := n.Str("name")
		for _, imp := range e.Fm.DotImports {
			if imp.Pkg != nil {
				if ti := imp.Pkg.Types[name]; ti != nil && ti.Kind == "struct" {
					out := make([]string, 0, len(ti.Fields))
					for _, fi := range ti.Fields {
						if fi.Embedded {
							fname := fi.XName
							if fname == "" {
								fname = naming.TypeXName(fi.GoName)
							}
							out = append(out, fname)
						} else {
							out = append(out, fi.XName)
						}
					}
					return out, true
				}
			}
			if imp.XSyms != nil {
				pa := naming.Pascal(name)
				if v, ok := naming.ReservedTypeNames[pa]; ok {
					pa = v
				}
				if fields, ok := imp.XSyms.StructFields[pa]; ok {
					return fields, true
				}
			}
		}
		return nil, false
	}
	if xast.Kind(n) != "SelectorExpr" {
		return nil, false
	}
	x := n.Node("x")
	sel := n.Node("sel")
	if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
		return nil, false
	}
	imp := e.Fm.ImportByName[x.Str("name")]
	if imp == nil {
		return nil, false
	}
	pa := naming.Pascal(sel.Str("name"))
	if v, ok := naming.ReservedTypeNames[pa]; ok {
		pa = v
	}
	if imp.Pkg != nil {
		ti := imp.Pkg.Types[sel.Str("name")]
		if ti != nil && ti.Kind == "struct" {
			out := make([]string, 0, len(ti.Fields))
			for _, fi := range ti.Fields {
				if fi.Embedded {
					fname := fi.XName
					if fname == "" {
						fname = naming.TypeXName(fi.GoName)
					}
					out = append(out, fname)
				} else {
					out = append(out, fi.XName)
				}
			}
			return out, true
		}
		return nil, false
	}
	if imp.XSyms != nil {
		fields, ok := imp.XSyms.StructFields[pa]
		return fields, ok
	}
	return nil, false
}

func (e *Emitter) emitStructLiteral(tstr string, stNode *xast.Node, elts []*xast.Node, scope *Scope, ind int, typeInfo *packages.TypeInfo) string {
	if len(elts) == 0 {
		return ctorPrefix(tstr) + " {}"
	}
	ordered := e.structFieldsOrdered(typeInfo, stNode)
	parts := make([]string, 0, len(elts))
	if allKeyValue(elts) {
		for _, el := range elts {
			keyNode := el.Node("key")
			goKey := ""
			if xast.Kind(keyNode) == "Ident" {
				goKey = keyNode.Str("name")
			}
			val := el.Node("value")
			if goKey != "" {
				xkey, ftype := e.fieldInfoForStruct(typeInfo, stNode, scope, goKey)
				if xkey == "" {
					xkey = naming.SafeIdent(naming.Snake(goKey))
				}
				ve := e.emitExprFull(val, scope, ind, 0, ftype, "value")
				parts = append(parts, xkey+": "+ve)
			} else {
				ke := e.emitExpr(keyNode, scope, ind)
				ve := e.emitExpr(val, scope, ind)
				parts = append(parts, ke+": "+ve)
			}
		}
	} else {
		for i, el := range elts {
			var xkey string
			var ftype *xast.Node
			if i < len(ordered) {
				xkey = ordered[i].key
				ftype = ordered[i].typ
			} else {
				xkey = fmt.Sprintf("_%d", i)
			}
			ve := e.emitExprFull(el, scope, ind, 0, ftype, "value")
			parts = append(parts, xkey+": "+ve)
		}
	}
	return ctorPrefix(tstr) + " { " + strings.Join(parts, ", ") + " }"
}

// ----------------------------------------------------------------------
// calls and builtins
// ----------------------------------------------------------------------

func (e *Emitter) emitCall(n *xast.Node, scope *Scope, ind int) string {
	fun := n.Node("fun")
	args := n.List("args")
	ellipsis := n.Int("ellipsis") != 0
	if e.isTypeExpr(fun, scope) {
		tstr := e.emitType(fun, scope, false)
		if len(args) == 1 {
			argS := e.emitExpr(args[0], scope, ind)
			switch xast.Kind(args[0]) {
			case "BinaryExpr", "UnaryExpr", "StarExpr":
				argS = "(" + argS + ")"
			}
			return "(" + argS + " as " + tstr + ")"
		}
		return tstr + "()"
	}
	if xast.Kind(fun) == "Ident" {
		name := fun.Str("name")
		var b *Binding
		if scope != nil {
			b = scope.Lookup(name)
		}
		if b == nil {
			if name == "len" && len(args) == 1 {
				if e.builtinMethodCollides(args[0], scope, "length") {
					return "len(" + e.emitReceiver(args[0], scope, ind) + ")"
				}
				return e.methodOn(args[0], "length", scope, ind)
			}
			if name == "cap" && len(args) == 1 {
				if e.builtinMethodCollides(args[0], scope, "capacity") {
					return "cap(" + e.emitReceiver(args[0], scope, ind) + ")"
				}
				return e.methodOn(args[0], "capacity", scope, ind)
			}
			if name == "append" {
				if len(args) == 0 {
					return "nil"
				}
				base := e.emitReceiver(args[0], scope, ind)
				rest := args[1:]
				if len(rest) == 0 {
					return base
				}
				if ellipsis && len(rest) == 1 {
					return base + ".extend(" + e.emitExpr(rest[0], scope, ind) + ")"
				}
				if len(rest) == 1 {
					return base + ".appending(" + e.emitExpr(rest[0], scope, ind) + ")"
				}
				// Group multiple appended elements into a single append call so
				// all arguments are evaluated before the backing array is
				// modified (chained .appending mutations would alias them).
				parts := make([]string, len(rest))
				for i, a := range rest {
					parts[i] = e.emitExpr(a, scope, ind)
				}
				return base + ".appending_all([" + strings.Join(parts, ", ") + "])"
			}
			if name == "copy" && len(args) == 2 {
				dst := e.emitReceiver(args[0], scope, ind)
				src := e.emitExpr(args[1], scope, ind)
				return dst + ".copy_from(" + src + ")"
			}
			if name == "make" {
				return e.emitMake(args, scope, ind)
			}
			if name == "new" && len(args) == 1 {
				return e.emitNew(args[0], scope, ind)
			}
			if name == "delete" && len(args) == 2 {
				m := e.emitReceiver(args[0], scope, ind)
				k := e.emitExpr(args[1], scope, ind)
				return m + ".remove(" + k + ")"
			}
			switch name {
			case "panic", "recover", "print", "println", "close", "complex", "real", "imag", "clear":
				return e.emitPlainCall(name, n, scope, ind)
			case "min", "max":
				// Package-level declarations (for example slices.Min, which
				// becomes X `min`) shadow the builtin in Go source only when
				// referenced by their Go name. Calls to the predeclared
				// builtin must use X's internal builtin spelling so they are
				// not captured by a same-named X declaration.
				if e.Pkg != nil && e.Pkg.Decls[name] != nil {
					break
				}
				return e.emitPlainCall("__x_"+name+"__", n, scope, ind)
			}
		}
	}
	callee := e.emitExprFull(fun, scope, ind, 0, nil, "call")
	reflectMethodByName := false
	reflectFieldByName := false
	if xast.Kind(fun) == "SelectorExpr" {
		if sel := fun.Node("sel"); sel != nil && xast.Kind(sel) == "Ident" {
			switch sel.Str("name") {
			case "MethodByName":
				reflectMethodByName = true
			case "FieldByName":
				reflectFieldByName = true
			}
		}
	}
	argStrs := make([]string, 0, len(args))
	for i, a := range args {
		if (reflectMethodByName || reflectFieldByName) && i == 0 && xast.Kind(a) == "BasicLit" && xast.NodeKindOfLit(a) == "STRING" {
			raw := a.StrDefault("value", "")
			if unq, err := strconv.Unquote(raw); err == nil {
				// Go reflection uses Go method/field names, while translated X
				// declarations use snake_case names visible to X reflect.
				argStrs = append(argStrs, strconv.Quote(naming.Snake(unq)))
				continue
			}
		}
		s := e.emitExpr(a, scope, ind)
		if ellipsis && i == len(args)-1 {
			s = s + "..."
		}
		argStrs = append(argStrs, s)
	}
	return callee + "(" + strings.Join(argStrs, ", ") + ")"
}

func (e *Emitter) emitPlainCall(name string, n *xast.Node, scope *Scope, ind int) string {
	args := n.List("args")
	ellipsis := n.Int("ellipsis") != 0
	parts := make([]string, 0, len(args))
	for i, a := range args {
		s := e.emitExpr(a, scope, ind)
		if ellipsis && i == len(args)-1 {
			s += "..."
		}
		parts = append(parts, s)
	}
	return name + "(" + strings.Join(parts, ", ") + ")"
}

func (e *Emitter) methodOn(arg *xast.Node, method string, scope *Scope, ind int) string {
	s := e.emitReceiver(arg, scope, ind)
	return s + "." + method + "()"
}

// builtinMethodCollides reports whether the value's named type defines a
// method with the same X name as the builtin container method (length or
// capacity). In X a user method shadows the builtin method, so callers must
// use the len()/cap() builtins instead.
func (e *Emitter) builtinMethodCollides(arg *xast.Node, scope *Scope, method string) bool {
	t := e.inferType(arg, scope, nil)
	if t == nil {
		return false
	}
	t = e.unwrapPtr(t)
	ti := e.resolveTypeInfo(t, scope)
	if ti == nil {
		return false
	}
	for _, m := range ti.Methods {
		if m != nil && m.XName == method {
			return true
		}
	}
	return false
}

// collectionKindForMake returns the underlying X collection kind (slice,
// map or chan) for a make() type argument, following type aliases, defined
// types and generic type-parameter constraints.
func (e *Emitter) collectionKindForMake(t *xast.Node, scope *Scope, seen map[*packages.TypeInfo]bool) string {
	t = unwrapParen(t)
	if t == nil {
		return ""
	}
	switch xast.Kind(t) {
	case "ArrayType":
		if t.Node("len") == nil {
			return "slice"
		}
		return ""
	case "MapType":
		return "map"
	case "ChanType":
		return "chan"
	case "UnaryExpr":
		if xast.TokStr(t, "op") == "~" {
			return e.collectionKindForMake(t.Node("x"), scope, seen)
		}
	case "Ellipsis":
		return e.collectionKindForMake(t.Node("elt"), scope, seen)
	case "InterfaceType":
		if mf := t.Node("methods"); mf != nil {
			for _, f := range mf.List("list") {
				if len(f.List("names")) == 0 {
					if k := e.collectionKindForMake(f.Node("type"), scope, seen); k != "" {
						return k
					}
				}
			}
		}
	case "Ident":
		name := t.Str("name")
		if scope != nil {
			if c := scope.LookupConstraint(name); c != nil {
				if k := e.collectionKindForMake(c, scope, seen); k != "" {
					return k
				}
			}
		}
		if ti := e.resolveTypeInfo(t, scope); ti != nil && ti.TypeNode != nil && !seen[ti] {
			seen[ti] = true
			return e.collectionKindForMake(ti.TypeNode, scope, seen)
		}
	case "SelectorExpr", "IndexExpr", "IndexListExpr":
		if ti := e.resolveTypeInfo(t, scope); ti != nil && ti.TypeNode != nil && !seen[ti] {
			seen[ti] = true
			return e.collectionKindForMake(ti.TypeNode, scope, seen)
		}
		if k := xast.Kind(t); k == "IndexExpr" || k == "IndexListExpr" {
			return e.collectionKindForMake(t.Node("x"), scope, seen)
		}
	}
	return ""
}

func (e *Emitter) emitMake(args []*xast.Node, scope *Scope, ind int) string {
	if len(args) == 0 {
		return "nil"
	}
	t := e.exprToTypeNode(args[0], scope)
	kind := e.collectionKindForMake(t, scope, map[*packages.TypeInfo]bool{})
	tstr := e.emitType(t, scope, false)
	rest := make([]string, 0, len(args)-1)
	for _, a := range args[1:] {
		rest = append(rest, e.emitExpr(a, scope, ind))
	}
	switch kind {
	case "slice":
		if len(rest) == 0 {
			return ctorPrefix(tstr) + "::with_length(0)"
		}
		if len(rest) == 1 {
			return ctorPrefix(tstr) + "::with_length(" + rest[0] + ")"
		}
		if strings.TrimSpace(rest[0]) == "0" {
			return ctorPrefix(tstr) + "::with_capacity(" + rest[1] + ")"
		}
		return ctorPrefix(tstr) + "::with_length_and_capacity(" + rest[0] + ", " + rest[1] + ")"
	case "map":
		if len(rest) > 0 {
			return ctorPrefix(tstr) + "::with_capacity(" + rest[0] + ")"
		}
		return ctorPrefix(tstr) + "::new()"
	case "chan":
		if len(rest) > 0 {
			return ctorPrefix(tstr) + "::new(" + rest[0] + ")"
		}
		return ctorPrefix(tstr) + "::new()"
	}
	parts := make([]string, 0, len(args))
	for _, a := range args {
		parts = append(parts, e.emitExpr(a, scope, ind))
	}
	return "make(" + strings.Join(parts, ", ") + ")"
}

func (e *Emitter) emitNew(typeArg *xast.Node, scope *Scope, ind int) string {
	// Go 1.26+ allows new(expr), which allocates a variable initialized with
	// expr and returns its address. Only a type argument lowers to the X
	// zero-value constructor form; expression arguments stay as new(expr).
	if !e.isTypeExpr(typeArg, scope) {
		return "new(" + e.emitExpr(typeArg, scope, ind) + ")"
	}
	t := e.exprToTypeNode(typeArg, scope)
	tk := xast.Kind(t)
	if tk == "StructType" {
		return e.emitInlineStructType(t, scope) + " {}"
	}
	zeroPtr := func(tstr string) string {
		if tstr != "" {
			c := tstr[0]
			if c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
				return "&" + ctorPrefix(tstr) + "::zero()"
			}
		}
		return "&(" + tstr + ")::zero()"
	}
	switch tk {
	case "Ident", "SelectorExpr", "IndexExpr", "IndexListExpr":
		tstr := e.emitType(t, scope, false)
		ti := e.resolveTypeInfo(t, scope)
		if ti != nil {
			if ti.Kind == "struct" {
				return "&" + tstr + " {}"
			}
			if ti.Kind == "alias" {
				if xast.Kind(ti.TypeNode) == "StructType" {
					return "&" + tstr + " {}"
				}
			}
			return zeroPtr(tstr)
		}
		if tk == "Ident" {
			name := t.Str("name")
			switch name {
			case "string", "bool", "byte", "rune", "uintptr", "any", "error":
				return zeroPtr(tstr)
			}
			if _, ok := naming.BuiltinTypeMap[name]; ok {
				return zeroPtr(tstr)
			}
			if scope != nil {
				if _, ok := scope.LookupType(name).(string); ok {
					// Generic type parameter: construct a zero value on the stack
					// and take its address, matching Go's new(T).
					return "(&" + ctorPrefix(tstr) + "::zero())"
				}
			}
			return "&" + tstr + " {}"
		}
		if tk == "SelectorExpr" {
			x := t.Node("x")
			sel := t.Node("sel")
			if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
				imp := e.Fm.ImportByName[x.Str("name")]
				if imp != nil && imp.XSyms != nil {
					pa := naming.Pascal(sel.Str("name"))
					if v, ok := naming.ReservedTypeNames[pa]; ok {
						pa = v
					}
					if imp.XSyms.Structs[pa] {
						return "&" + tstr + " {}"
					}
					if imp.XSyms.Types[pa] {
						return zeroPtr(tstr)
					}
				}
			}
		}
		return "&" + tstr + " {}"
	}
	tstr := e.emitType(t, scope, false)
	if tk == "ArrayType" && t.Node("len") != nil {
		return zeroPtr(tstr)
	}
	return zeroPtr(tstr)
}

// ----------------------------------------------------------------------
// function-like rendering
// ----------------------------------------------------------------------

func (e *Emitter) functionReserved() map[string]bool {
	reserved := e.pkgDeclNames()
	for k := range e.Fm.ImportByName {
		reserved[k] = true
	}
	for k := range naming.BuiltinFuncs {
		reserved[k] = true
	}
	for _, v := range naming.BuiltinTypeMap {
		reserved[v] = true
	}
	return reserved
}

func (e *Emitter) emitFuncLit(n *xast.Node, scope *Scope, ind int) string {
	parentFC := e.fc
	if parentFC == nil {
		parentFC = &FuncCtx{Parent: nil, Uniq: naming.NewUniqueNames(e.functionReserved())}
	}
	childFC := &FuncCtx{Parent: parentFC, Uniq: parentFC.Uniq}
	oldFC := e.fc
	e.fc = childFC
	childScope := NewScope(scope)
	ft := n.Node("type")
	childFC.Mutated = e.functionMutatedNames("", ft, n.Node("body"))
	e.registerTypeParams(ft.Node("type_params"), childScope)
	paramStrs := e.bindParams(ft.Node("params"), childScope, childFC)
	childFC.ResultEntries = expandResultEntries(ft.Node("results"))
	childFC.ResultTypes = make([]*xast.Node, len(childFC.ResultEntries))
	for i, entry := range childFC.ResultEntries {
		childFC.ResultTypes[i] = entry.TypeNode
	}
	for _, entry := range childFC.ResultEntries {
		if entry.GoName != "" {
			xn := childFC.Uniq.Fresh(naming.SafeIdent(naming.Snake(entry.GoName)))
			entry.XName = xn
			b := newBinding(entry.GoName, xn, entry.TypeNode)
			childScope.Define(b)
			entry.Binding = b
		}
	}
	sig := "(" + strings.Join(paramStrs, ", ") + ")"
	sig += e.resultSignature(ft.Node("results"), childScope)
	body := n.Node("body")
	text := e.renderFunctionBody("function"+sig, body, childFC, childScope, ind)
	e.fc = oldFC
	return text
}

func (e *Emitter) registerTypeParams(tparamsField *xast.Node, scope *Scope) []TypeParam {
	var tps []TypeParam
	if tparamsField == nil {
		return tps
	}
	for _, f := range tparamsField.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		for _, nm := range names {
			goName := nm.Str("name")
			xn := naming.SafeIdent(naming.Pascal(goName))
			scope.Types[goName] = xn
			if typ != nil {
				scope.Constraints[goName] = typ
			}
			tps = append(tps, TypeParam{GoName: goName, Node: typ, XName: xn})
		}
	}
	return tps
}

func (e *Emitter) resultSignature(resultsField *xast.Node, scope *Scope) string {
	tys := expandFieldTypes(resultsField)
	if len(tys) == 0 {
		return ""
	}
	if len(tys) == 1 {
		return " -> " + e.emitType(tys[0], scope, false)
	}
	parts := make([]string, len(tys))
	for i, t := range tys {
		parts[i] = e.emitType(t, scope, false)
	}
	return " -> (" + strings.Join(parts, ", ") + ")"
}

func (e *Emitter) bindParams(paramsField *xast.Node, scope *Scope, fc *FuncCtx) []string {
	if paramsField == nil {
		return nil
	}
	var out []string
	for _, f := range paramsField.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		isVariadic := xast.Kind(typ) == "Ellipsis"
		var ts string
		var bindType *xast.Node
		if isVariadic {
			elem := typ.Node("elt")
			ts = "[" + e.emitType(elem, scope, false) + "]..."
			bindType = mkSlice(elem)
		} else {
			ts = e.emitType(typ, scope, false)
			bindType = typ
		}
		if len(names) > 0 {
			for _, nm := range names {
				goName := nm.Str("name")
				if goName == "_" {
					out = append(out, "_: "+ts)
					continue
				}
				desired := naming.SafeIdent(naming.Snake(goName))
				xn := fc.Uniq.Fresh(desired)
				b := newBinding(goName, xn, bindType)
				b.Mutable = e.isMutated(fc, goName)
				scope.Define(b)
				out = append(out, fmt.Sprintf("%s%s: %s", e.mutablePrefix(fc, goName), xn, ts))
			}
		} else {
			out = append(out, "_: "+ts)
		}
	}
	return out
}

func (e *Emitter) renderFunctionDecl(d *xast.Node, scope *Scope, fc *FuncCtx) string {
	if fc == nil {
		fc = &FuncCtx{Parent: nil, Uniq: naming.NewUniqueNames(e.functionReserved())}
	}
	e.fc = fc
	funcScope := NewScope(scope)
	ft := d.Node("type")
	recv := d.Node("recv")
	body := d.Node("body")
	recvGoName := ""
	if recv != nil && len(recv.List("list")) > 0 {
		if names := recv.List("list")[0].List("names"); len(names) > 0 {
			recvGoName = names[0].Str("name")
			if recvGoName == "_" {
				recvGoName = ""
			}
		}
	}
	fc.Mutated = e.functionMutatedNames(recvGoName, ft, body)
	recvStr := ""
	hasRecv := false
	recvBaseName := ""
	if recv != nil && len(recv.List("list")) > 0 {
		rf := recv.List("list")[0]
		recvBaseName = packages.BaseTypeName(rf.Node("type"))
		e.registerReceiverTypeParams(rf.Node("type"), funcScope)
		goName := recvGoName
		recvName := ""
		if goName != "" {
			xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
			b := newBinding(goName, xn, rf.Node("type"))
			b.Mutable = e.isMutated(fc, goName)
			funcScope.Define(b)
			recvName = xn
		} else {
			recvName = "self_recv"
		}
		rtype := rf.Node("type")
		var ts string
		if xast.Kind(rtype) == "Ellipsis" {
			ts = "[" + e.emitType(rtype.Node("elt"), funcScope, false) + "]..."
		} else {
			ts = e.emitType(rtype, funcScope, false)
		}
		recvStr = "(" + e.mutablePrefix(fc, recvGoName) + recvName + ": " + ts + ")"
		hasRecv = true
	}
	tps := e.registerTypeParams(ft.Node("type_params"), funcScope)
	tpClause := ""
	if len(tps) > 0 {
		tpClause = e.emitConstraintClause(tps, funcScope)
	}
	paramStrs := e.bindParams(ft.Node("params"), funcScope, fc)
	fc.ResultEntries = expandResultEntries(ft.Node("results"))
	fc.ResultTypes = make([]*xast.Node, len(fc.ResultEntries))
	for i, entry := range fc.ResultEntries {
		fc.ResultTypes[i] = entry.TypeNode
	}
	for _, entry := range fc.ResultEntries {
		if entry.GoName != "" {
			xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(entry.GoName)))
			entry.XName = xn
			b := newBinding(entry.GoName, xn, entry.TypeNode)
			funcScope.Define(b)
			entry.Binding = b
		}
	}
	sig := "(" + strings.Join(paramStrs, ", ") + ")"
	sig += e.resultSignature(ft.Node("results"), funcScope)
	var header string
	if hasRecv {
		base := recvBaseName
		var ti *packages.TypeInfo
		if base != "" {
			ti = e.lookupPkgType(base)
		}
		goMethod := d.Node("name").Str("name")
		var mname string
		if ti != nil && ti.Methods[goMethod] != nil {
			mname = ti.Methods[goMethod].XName
		} else {
			if goMethod == "" {
				goMethod = "method"
			}
			mname = naming.SafeIdent(naming.Snake(goMethod))
		}
		exported := naming.FirstRuneIsUpper(d.Node("name").Str("name"))
		kw := "function "
		if exported {
			kw = "export function "
		}
		header = kw + recvStr + "." + mname + tpClause + sig
	} else {
		goName := d.Node("name").Str("name")
		if goName == "" {
			goName = "anonymous"
		}
		var xname string
		if goName == "_" {
			suffix := strings.Map(func(r rune) rune {
				if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
					return r
				}
				return '_'
			}, e.Fm.RelPath)
			suffix = strings.Trim(suffix, "_")
			if suffix == "" {
				suffix = "blank"
			}
			e.blankFuncSeq++
			xname = "unused_" + suffix
			if e.blankFuncSeq > 1 {
				xname = fmt.Sprintf("%s_%d", xname, e.blankFuncSeq)
			}
		} else if decl := e.Pkg.Decls[goName]; decl != nil {
			xname = decl.XName
		} else {
			xname = naming.SafeIdent(naming.Snake(goName))
		}
		exported := naming.FirstRuneIsUpper(goName) && goName != "main"
		kw := "function "
		if exported {
			kw = "export function "
		}
		header = kw + xname + tpClause + sig
	}
	if body == nil {
		if strings.HasPrefix(header, "export ") {
			return "export extern " + strings.TrimPrefix(header, "export ")
		}
		return "extern " + header
	}
	return e.renderFunctionBody(header, body, fc, funcScope, 0)
}

func (e *Emitter) registerReceiverTypeParams(recvType *xast.Node, scope *Scope) {
	n := recvType
	for {
		k := xast.Kind(n)
		if k != "StarExpr" && k != "ParenExpr" {
			break
		}
		n = n.Node("x")
	}
	k := xast.Kind(n)
	if k == "IndexExpr" || k == "IndexListExpr" {
		var args []*xast.Node
		if k == "IndexExpr" {
			args = []*xast.Node{n.Node("index")}
		} else {
			args = n.List("indices")
		}
		for _, a := range args {
			if xast.Kind(a) == "Ident" {
				name := a.Str("name")
				scope.Types[name] = naming.SafeIdent(naming.Pascal(name))
			}
		}
	}
}

func hasDirectDefer(n *xast.Node) bool {
	if n == nil {
		return false
	}
	k := xast.Kind(n)
	if k == "FuncLit" {
		return false
	}
	if k == "DeferStmt" {
		return true
	}
	for _, v := range n.M {
		if anyHasDirectDefer(v) {
			return true
		}
	}
	return false
}

func anyHasDirectDefer(v any) bool {
	switch t := v.(type) {
	case *xast.Node:
		return hasDirectDefer(t)
	case []*xast.Node:
		for _, x := range t {
			if hasDirectDefer(x) {
				return true
			}
		}
	case []any:
		for _, x := range t {
			if anyHasDirectDefer(x) {
				return true
			}
		}
	}
	return false
}

func (e *Emitter) renderFunctionBody(header string, body *xast.Node, fc *FuncCtx, funcScope *Scope, ind int) string {
	savedOut := e.out
	e.out = nil
	bodyInd := ind + 1
	names := make([]string, 0, len(fc.ResultEntries))
	for _, entry := range fc.ResultEntries {
		if entry.GoName != "" {
			names = append(names, entry.GoName)
		}
	}
	usedNames := e.scanResultUsage(body, names)
	// A Go defer runs after explicit return values are assigned to named
	// result variables, so it can still modify the returned values. X has no
	// named results and evaluates a return tuple before running defers. Wrap
	// the body in an inner closure that assigns the outer result variables
	// and returns void; the defers run inside that closure, and the outer
	// function then returns the final variable values.
	wrapNamed := false
	if body != nil && hasDirectDefer(body) {
		for _, entry := range fc.ResultEntries {
			if entry.GoName != "" && entry.GoName != "_" && usedNames[entry.GoName] {
				wrapNamed = true
				break
			}
		}
	}
	if wrapNamed {
		for i, entry := range fc.ResultEntries {
			if entry.XName == "" || entry.XName == "_" {
				entry.XName = fc.Uniq.Fresh(fmt.Sprintf("result_%d", i))
			}
			ts := e.emitType(entry.TypeNode, funcScope, false)
			zv := e.zeroValue(entry.TypeNode, funcScope)
			e.emitLine(bodyInd, fmt.Sprintf("let mutable %s: %s = %s", entry.XName, ts, zv))
			// Go permits named results that are only assigned, while X
			// rejects unused locals.
			e.emitLine(bodyInd, "_ = "+entry.XName)
			entry.Declared = true
		}
		oldWrap := fc.WrappedNamedResults
		fc.WrappedNamedResults = true
		e.emitLine(bodyInd, "function() {")
		if body != nil {
			e.emitStmtList(body.List("list"), funcScope, fc, bodyInd+1)
		}
		e.emitLine(bodyInd, "}()")
		fc.WrappedNamedResults = oldWrap
		vars := make([]string, len(fc.ResultEntries))
		for i, entry := range fc.ResultEntries {
			vars[i] = entry.XName
		}
		if len(vars) == 1 {
			e.emitLine(bodyInd, "return "+vars[0])
		} else {
			e.emitLine(bodyInd, "return ("+strings.Join(vars, ", ")+")")
		}
		bodyLines := e.out
		e.out = savedOut
		parts := make([]string, 0, len(bodyLines)+2)
		parts = append(parts, header+" {")
		parts = append(parts, bodyLines...)
		parts = append(parts, indentS(ind)+"}")
		return strings.Join(parts, "\n")
	}
	for _, entry := range fc.ResultEntries {
		if entry.GoName == "" || entry.GoName == "_" {
			continue
		}
		if usedNames[entry.GoName] {
			ts := e.emitType(entry.TypeNode, funcScope, false)
			zv := e.zeroValue(entry.TypeNode, funcScope)
			e.emitLine(bodyInd, fmt.Sprintf("let mutable %s: %s = %s", entry.XName, ts, zv))
			entry.Declared = true
		}
	}
	if body != nil {
		e.emitStmtList(body.List("list"), funcScope, fc, bodyInd)
	}
	bodyLines := e.out
	e.out = savedOut
	parts := make([]string, 0, len(bodyLines)+2)
	parts = append(parts, header+" {")
	parts = append(parts, bodyLines...)
	parts = append(parts, indentS(ind)+"}")
	return strings.Join(parts, "\n")
}

func (e *Emitter) scanResultUsage(body *xast.Node, names []string) map[string]bool {
	found := map[string]bool{}
	wanted := map[string]bool{}
	for _, n := range names {
		wanted[n] = true
	}
	if len(wanted) == 0 || body == nil {
		return found
	}
	scopes := []map[string]bool{{}}
	containsAny := func(name string) bool {
		for _, sc := range scopes {
			if sc[name] {
				return true
			}
		}
		return false
	}
	noteIdent := func(name string) {
		if wanted[name] && !containsAny(name) {
			found[name] = true
		}
	}
	var walkExpr func(any)
	var walkStmt func(*xast.Node)
	var walkBlock func(*xast.Node, bool)
	declareShort := func(lhs []*xast.Node) {
		for _, el := range lhs {
			if xast.Kind(el) == "Ident" {
				nm := el.Str("name")
				if nm == "_" {
					continue
				}
				last := scopes[len(scopes)-1]
				if wanted[nm] && len(scopes) == 1 {
					found[nm] = true
				} else if last[nm] {
					noteIdent(nm)
				} else {
					last[nm] = true
				}
			}
		}
	}
	walkExpr = func(v any) {
		switch t := v.(type) {
		case []*xast.Node:
			for _, it := range t {
				walkExpr(it)
			}
		case *xast.Node:
			if t == nil {
				return
			}
			k := xast.Kind(t)
			switch k {
			case "Ident":
				noteIdent(t.Str("name"))
				return
			case "SelectorExpr":
				walkExpr(t.Get("x"))
				return
			case "KeyValueExpr":
				if xast.Kind(t.Node("key")) != "Ident" {
					walkExpr(t.Get("key"))
				}
				walkExpr(t.Get("value"))
				return
			case "CompositeLit":
				walkExpr(t.Get("type"))
				for _, el := range t.List("elts") {
					walkExpr(el)
				}
				return
			case "FuncLit":
				scopes = append(scopes, map[string]bool{})
				ft := t.Node("type")
				if ft != nil {
					if params := ft.Node("params"); params != nil {
						for _, f := range params.List("list") {
							for _, nm := range f.List("names") {
								scopes[len(scopes)-1][nm.Str("name")] = true
							}
						}
					}
					if results := ft.Node("results"); results != nil {
						for _, f := range results.List("list") {
							for _, nm := range f.List("names") {
								scopes[len(scopes)-1][nm.Str("name")] = true
							}
						}
					}
				}
				if b := t.Node("body"); b != nil {
					walkBlock(b, false)
				}
				scopes = scopes[:len(scopes)-1]
				return
			}
			for key, val := range t.M {
				switch key {
				case "doc", "comment", "names", "tag", "type_params":
					continue
				}
				walkExpr(val)
			}
		}
	}
	walkBlock = func(block *xast.Node, push bool) {
		if block == nil {
			return
		}
		if push {
			scopes = append(scopes, map[string]bool{})
		}
		for _, st := range block.List("list") {
			walkStmt(st)
		}
		if push {
			scopes = scopes[:len(scopes)-1]
		}
	}
	walkStmt = func(st *xast.Node) {
		if st == nil {
			return
		}
		k := xast.Kind(st)
		switch k {
		case "BlockStmt":
			walkBlock(st, true)
			return
		case "AssignStmt":
			tok := xast.TokStr(st, "tok")
			lhs := st.List("lhs")
			rhs := st.List("rhs")
			for _, r := range rhs {
				walkExpr(r)
			}
			if tok == ":=" {
				declareShort(lhs)
			} else {
				for _, el := range lhs {
					walkExpr(el)
				}
			}
			return
		case "DeclStmt":
			d := st.Node("decl")
			if d != nil {
				for _, sp := range d.List("specs") {
					if xast.Kind(sp) == "ValueSpec" {
						for _, v := range sp.List("values") {
							walkExpr(v)
						}
						for _, nm := range sp.List("names") {
							n := nm.Str("name")
							if n != "" && n != "_" {
								scopes[len(scopes)-1][n] = true
							}
						}
					}
				}
			}
			return
		case "IncDecStmt":
			walkExpr(st.Get("x"))
			return
		case "ExprStmt":
			walkExpr(st.Get("x"))
			return
		case "ReturnStmt":
			for _, r := range st.List("results") {
				walkExpr(r)
			}
			return
		case "IfStmt":
			scopes = append(scopes, map[string]bool{})
			if init := st.Node("init"); init != nil {
				walkStmt(init)
			}
			walkExpr(st.Get("cond"))
			walkBlock(st.Node("body"), true)
			if els := st.Node("else"); els != nil {
				if xast.Kind(els) == "BlockStmt" {
					walkBlock(els, true)
				} else {
					walkStmt(els)
				}
			}
			scopes = scopes[:len(scopes)-1]
			return
		case "ForStmt":
			scopes = append(scopes, map[string]bool{})
			if init := st.Node("init"); init != nil {
				walkStmt(init)
			}
			walkExpr(st.Get("cond"))
			walkExpr(st.Get("post"))
			walkBlock(st.Node("body"), true)
			scopes = scopes[:len(scopes)-1]
			return
		case "RangeStmt":
			walkExpr(st.Get("x"))
			scopes = append(scopes, map[string]bool{})
			if xast.TokStr(st, "tok") == ":=" {
				for _, el := range []*xast.Node{st.Node("key"), st.Node("value")} {
					if el != nil && xast.Kind(el) == "Ident" {
						nm := el.Str("name")
						if nm != "" && nm != "_" {
							scopes[len(scopes)-1][nm] = true
						}
					}
				}
			} else {
				for _, el := range []*xast.Node{st.Node("key"), st.Node("value")} {
					if el != nil {
						walkExpr(el)
					}
				}
			}
			walkBlock(st.Node("body"), true)
			scopes = scopes[:len(scopes)-1]
			return
		case "SwitchStmt", "TypeSwitchStmt":
			scopes = append(scopes, map[string]bool{})
			if init := st.Node("init"); init != nil {
				walkStmt(init)
			}
			if k == "SwitchStmt" {
				walkExpr(st.Get("tag"))
			} else {
				walkExpr(st.Get("assign"))
			}
			body := st.Node("body")
			var clauses []*xast.Node
			if body != nil {
				clauses = body.List("list")
			}
			for _, cl := range clauses {
				if xast.Kind(cl) == "CaseClause" {
					for _, p := range cl.List("list") {
						walkExpr(p)
					}
					if k == "TypeSwitchStmt" {
						scopes = append(scopes, map[string]bool{})
						assign := st.Node("assign")
						if xast.Kind(assign) == "AssignStmt" {
							for _, el := range assign.List("lhs") {
								if xast.Kind(el) == "Ident" && el.Str("name") != "_" {
									scopes[len(scopes)-1][el.Str("name")] = true
								}
							}
						}
					}
					scopes = append(scopes, map[string]bool{})
					for _, s2 := range cl.List("body") {
						walkStmt(s2)
					}
					scopes = scopes[:len(scopes)-1]
					if k == "TypeSwitchStmt" {
						scopes = scopes[:len(scopes)-1]
					}
				}
			}
			scopes = scopes[:len(scopes)-1]
			return
		case "SelectStmt":
			body := st.Node("body")
			var clauses []*xast.Node
			if body != nil {
				clauses = body.List("list")
			}
			for _, cl := range clauses {
				if xast.Kind(cl) == "CommClause" {
					scopes = append(scopes, map[string]bool{})
					comm := cl.Node("comm")
					if comm != nil {
						ck := xast.Kind(comm)
						if ck == "AssignStmt" {
							tok := xast.TokStr(comm, "tok")
							for _, r := range comm.List("rhs") {
								walkExpr(r)
							}
							if tok == ":=" {
								declareShort(comm.List("lhs"))
							} else {
								for _, el := range comm.List("lhs") {
									walkExpr(el)
								}
							}
						} else {
							walkStmt(comm)
						}
					}
					for _, s2 := range cl.List("body") {
						walkStmt(s2)
					}
					scopes = scopes[:len(scopes)-1]
				}
			}
			return
		case "SendStmt":
			walkExpr(st.Get("chan"))
			walkExpr(st.Get("value"))
			return
		case "DeferStmt", "GoStmt":
			walkExpr(st.Get("call"))
			return
		case "LabeledStmt":
			walkStmt(st.Node("stmt"))
			return
		case "BranchStmt", "EmptyStmt":
			return
		default:
			for _, val := range st.M {
				walkExpr(val)
			}
		}
	}
	walkBlock(body, false)
	return found
}

func (e *Emitter) nodeUsesIdent(node any, name string) bool {
	found := false
	var walk func(any)
	walk = func(v any) {
		if found {
			return
		}
		switch t := v.(type) {
		case []*xast.Node:
			for _, it := range t {
				walk(it)
			}
			return
		case *xast.Node:
			if t == nil {
				return
			}
			k := xast.Kind(t)
			if k == "Ident" {
				if t.Str("name") == name {
					found = true
				}
				return
			}
			if k == "SelectorExpr" {
				walk(t.Get("x"))
				return
			}
			if k == "KeyValueExpr" {
				if xast.Kind(t.Node("key")) != "Ident" {
					walk(t.Get("key"))
				}
				walk(t.Get("value"))
				return
			}
			if k == "FuncLit" {
				// A parameter or named result shadows the outer name
				// for the whole literal (e.g. func(u Type) { ... }.
				if ft := t.Node("type"); ft != nil {
					for _, field := range []*xast.Node{ft.Node("params"), ft.Node("results")} {
						if field == nil {
							continue
						}
						for _, f := range field.List("list") {
							for _, nm := range f.List("names") {
								if nm.Str("name") == name {
									return
								}
							}
						}
					}
				}
			}
			if k == "TypeSwitchStmt" {
				// The guard binding shadows the outer name throughout every
				// case clause, including nested type switches that reuse it.
				if init := t.Node("init"); init != nil {
					walk(init)
				}
				shadow := false
				if assign := t.Node("assign"); assign != nil {
					if xast.Kind(assign) == "AssignStmt" {
						for _, l := range assign.List("lhs") {
							if xast.Kind(l) == "Ident" && l.Str("name") == name {
								shadow = true
							}
						}
						if shadow {
							for _, r := range assign.List("rhs") {
								walk(r)
							}
						} else {
							walk(assign)
						}
					} else {
						walk(assign)
					}
				}
				if !shadow {
					walk(t.Get("body"))
				}
				return
			}
			for _, val := range t.M {
				walk(val)
			}
		}
	}
	walk(node)
	return found
}

var zipFileHeaderFields = map[string]bool{
	"Name": true, "Comment": true, "NonUTF8": true, "CreatorVersion": true,
	"ReaderVersion": true, "Flags": true, "Method": true, "Modified": true,
	"ModifiedTime": true, "ModifiedDate": true, "CRC32": true,
	"CompressedSize": true, "UncompressedSize": true,
	"CompressedSize64": true, "UncompressedSize64": true,
	"Extra": true, "ExternalAttrs": true,
}

func zipExternalField(typeName, goField string) (string, bool) {
	switch typeName {
	case "File":
		if goField == "FileHeader" {
			return "file_header", true
		}
		if zipFileHeaderFields[goField] {
			return "file_header." + naming.Snake(goField), true
		}
	case "ReadCloser":
		switch goField {
		case "Reader":
			return "reader", true
		case "File":
			return "reader.file", true
		case "Comment":
			return "reader.comment", true
		}
	case "Reader":
		switch goField {
		case "File":
			return "file", true
		case "Comment":
			return "comment", true
		}
	}
	return "", false
}

func (e *Emitter) stdlibCallResult(imp *packages.ImportSpec, pkgIdent, fn string) *xast.Node {
	if imp == nil {
		return nil
	}
	switch imp.Path {
	case "archive/zip":
		switch fn {
		case "OpenReader":
			return mkPtr(mkSelector(pkgIdent, "ReadCloser"))
		case "NewReader":
			return mkPtr(mkSelector(pkgIdent, "Reader"))
		}
	}
	return nil
}

func (e *Emitter) externalStdlibFieldType(recvT *xast.Node, scope *Scope, field string) *xast.Node {
	if recvT == nil {
		return nil
	}
	t := unwrapParen(e.unwrapPtr(recvT))
	if xast.Kind(t) != "SelectorExpr" {
		return nil
	}
	x := t.Node("x")
	sel := t.Node("sel")
	if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
		return nil
	}
	if scope != nil && scope.Lookup(x.Str("name")) != nil {
		return nil
	}
	imp := e.Fm.ImportByName[x.Str("name")]
	if imp == nil {
		return nil
	}
	if imp.Path == "archive/zip" {
		pkg := x.Str("name")
		switch sel.Str("name") {
		case "ReadCloser", "Reader":
			switch field {
			case "File":
				return mkSlice(mkPtr(mkSelector(pkg, "File")))
			case "Comment":
				return mkIdent("string")
			}
		case "File":
			switch field {
			case "FileHeader":
				return mkSelector(pkg, "FileHeader")
			case "Name", "Comment":
				return mkIdent("string")
			case "UncompressedSize64", "CompressedSize64":
				return mkIdent("uint64")
			case "UncompressedSize", "CompressedSize":
				return mkIdent("uint32")
			}
		}
	}
	if imp.XSyms != nil {
		recvName := naming.Pascal(sel.Str("name"))
		if v, ok := naming.ReservedTypeNames[recvName]; ok && (imp.XSyms.Structs[v] || imp.XSyms.Types[v]) {
			recvName = v
		}
		fields := imp.XSyms.StructFieldTypes[recvName]
		if fields == nil {
			fields = imp.XSyms.StructFieldTypes[sel.Str("name")]
		}
		if fields != nil {
			pkgBinding := e.importAlias(imp)
			cand := naming.Snake(field)
			if raw, ok := fields[cand]; ok {
				if tn := parseXTypeText(raw); tn != nil {
					tn = qualifyExternalTypeNode(tn, imp.XSyms, pkgBinding)
					e.markStdTypeNode(tn, imp.XSyms)
					return tn
				}
			}
			if raw, ok := fields[cand+"_field"]; ok {
				if tn := parseXTypeText(raw); tn != nil {
					tn = qualifyExternalTypeNode(tn, imp.XSyms, pkgBinding)
					e.markStdTypeNode(tn, imp.XSyms)
					return tn
				}
			}
		}
	}
	return nil
}
