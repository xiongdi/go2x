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
		if fi := ti.FieldByGo[selName]; fi != nil {
			return xs + "." + fi.XName
		}
		if mi := ti.Methods[selName]; mi != nil {
			return xs + "." + mi.XName
		}
		if found := e.lookupEmbeddedMember(ti, selName, scope, map[string]bool{}); found != "" {
			return xs + "." + found
		}
	}
	kindArg := "field"
	if hint == "call" {
		kindArg = "method"
	}
	name := naming.SnakeKind(kindArg, selName)
	if hint != "call" && e.Pkg.CollisionFields[naming.Snake(selName)] {
		name = naming.Snake(selName) + "_field"
	}
	return xs + "." + name
}

func (e *Emitter) lookupEmbeddedMember(ti *packages.TypeInfo, selName string, scope *Scope, seen map[string]bool) string {
	if seen[ti.GoName] {
		return ""
	}
	seen[ti.GoName] = true
	for _, fi := range ti.Fields {
		if !fi.Embedded {
			continue
		}
		sub := e.resolveTypeInfo(fi.TypeNode, scope)
		if sub == nil || sub.Kind != "struct" {
			continue
		}
		if sf := sub.FieldByGo[selName]; sf != nil {
			return sf.XName
		}
		if sm := sub.Methods[selName]; sm != nil {
			return sm.XName
		}
		if r := e.lookupEmbeddedMember(sub, selName, scope, seen); r != "" {
			return r
		}
	}
	return ""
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
			return "&" + e.emitCompositeLit(x, scope, ind, nil)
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
	if xast.Kind(x) == "BinaryExpr" {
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
	if xast.Kind(y) == "BasicLit" {
		lk := xast.NodeKindOfLit(y)
		if lk == "INT" || lk == "CHAR" {
			if lt := e.inferType(leftNode, scope, nil); lt != nil {
				base := unwrapParen(lt)
				castable := false
				if xast.Kind(base) == "Ident" {
					nm := base.Str("name")
					_, isBuiltin := naming.BuiltinTypeMap[nm]
					switch nm {
					case "bool", "string", "error", "any", "uintptr":
						isBuiltin = false
					}
					if isBuiltin {
						castable = true
					}
					if ti := e.resolveTypeInfo(base, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
						castable = true
					}
				}
				if castable {
					ts := e.emitType(base, scope, false)
					return "(" + rv + " as " + ts + ")"
				}
			}
		}
	}
	if xast.Kind(y) == "BinaryExpr" {
		rv = "(" + rv + ")"
	}
	return rv
}

func (e *Emitter) emitIndexExpr(n *xast.Node, scope *Scope, ind int) string {
	x := n.Node("x")
	idx := n.Node("index")
	if e.isGenericIndex(x, idx, scope) {
		base := e.emitExprFull(x, scope, ind, 0, nil, "type")
		return base + "<" + e.emitType(idx, scope, false) + ">"
	}
	base := e.emitReceiver(x, scope, ind)
	return base + "[" + e.emitExpr(idx, scope, ind) + "]"
}

func (e *Emitter) isGenericIndex(x, idx *xast.Node, scope *Scope) bool {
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
		if ti := e.Pkg.Types[name]; ti != nil && len(ti.TypeParams) > 0 {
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

func (e *Emitter) emitSliceExpr(n *xast.Node, scope *Scope, ind int) string {
	x := n.Node("x")
	low := n.Node("low")
	high := n.Node("high")
	mx := n.Node("max")
	base := e.emitReceiver(x, scope, ind)
	if n.Bool("slice3") && mx != nil {
		mxS := e.emitExpr(mx, scope, ind)
		var part string
		if low == nil {
			part = base + "[..<" + mxS + "]"
		} else {
			lo := e.emitExpr(low, scope, ind)
			part = base + "[" + lo + "..<" + mxS + "]"
		}
		if high == nil {
			return part
		}
		hi := e.emitExpr(high, scope, ind)
		if low == nil {
			return part + "[..<" + hi + "]"
		}
		lo := e.emitExpr(low, scope, ind)
		var length string
		hk := xast.Kind(high)
		lk := xast.Kind(low)
		if (hk == "BasicLit" || hk == "Ident") && (lk == "BasicLit" || lk == "Ident") {
			length = hi + " - " + lo
		} else {
			length = "(" + hi + " - " + lo + ")"
		}
		return part + "[..<" + length + "]"
	}
	if low == nil && high == nil {
		return base + "[..]"
	}
	if low == nil {
		return base + "[..<" + e.emitExpr(high, scope, ind) + "]"
	}
	if high == nil {
		if mx != nil {
			return base + "[" + e.emitExpr(low, scope, ind) + ".." + e.emitExpr(mx, scope, ind) + "]"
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
				return "(" + tstr + ")::with_length(0)"
			}
			parts := make([]string, 0, len(elts))
			for _, el := range elts {
				if xast.Kind(el) == "KeyValueExpr" {
					parts = append(parts, e.emitExpr(el, scope, ind))
				} else {
					parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
				}
			}
			return "(" + tstr + ") { " + strings.Join(parts, ", ") + " }"
		}
		var tstr string
		if xast.Kind(lenNode) == "Ellipsis" {
			length := strconv.Itoa(arrayLiteralLen(elts))
			tstr = "[" + e.emitType(eltType, scope, false) + "; " + length + "]"
		} else {
			tstr = e.emitType(t, scope, false)
		}
		if len(elts) == 0 {
			return "(" + tstr + ")::zero()"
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
		return "(" + tstr + ") { " + strings.Join(parts, ", ") + " }"
	}
	if tk == "MapType" {
		keyT := t.Node("key")
		valT := t.Node("value")
		tstr := e.emitType(t, scope, false)
		if len(elts) == 0 {
			return "(" + tstr + ")::new()"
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
		return "(" + tstr + ") { " + strings.Join(parts, ", ") + " }"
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
		for xast.Kind(ut) != "ArrayType" && xast.Kind(ut) != "MapType" && xast.Kind(ut) != "StructType" && xast.Kind(ut) == "Ident" {
			sub := e.resolveTypeInfo(ut, scope)
			if sub == nil || seenT[sub] {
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
					return tstr + "::with_length(0)"
				}
				parts := make([]string, 0, len(elts))
				for _, el := range elts {
					if xast.Kind(el) == "KeyValueExpr" {
						parts = append(parts, e.emitExpr(el, scope, ind))
					} else {
						parts = append(parts, e.emitExprFull(el, scope, ind, 0, eltType, "value"))
					}
				}
				return tstr + " { " + strings.Join(parts, ", ") + " }"
			}
			if len(elts) == 0 {
				return tstr + " {}"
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
			return tstr + " { " + strings.Join(parts, ", ") + " }"
		}
		if uk == "MapType" {
			keyT := ut.Node("key")
			valT := ut.Node("value")
			if len(elts) == 0 {
				return tstr + "::new()"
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
			return tstr + " { " + strings.Join(parts, ", ") + " }"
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
		return tstr + " { " + strings.Join(parts, ", ") + " }"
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
					return naming.Pascal(base), typ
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
				name := fi.GoName
				if name == "" {
					name = fi.XName
				}
				out = append(out, orderedField{naming.Pascal(name), fi.TypeNode})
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
				out = append(out, orderedField{naming.Pascal(base), typ})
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
							fname := fi.GoName
							if fname == "" {
								fname = fi.XName
							}
							out = append(out, naming.TypeXName(fname))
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
					fname := fi.GoName
					if fname == "" {
						fname = fi.XName
					}
					out = append(out, naming.TypeXName(fname))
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
		return tstr + " {}"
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
	return tstr + " { " + strings.Join(parts, ", ") + " }"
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
				return e.methodOn(args[0], "length", scope, ind)
			}
			if name == "cap" && len(args) == 1 {
				return e.methodOn(args[0], "capacity", scope, ind)
			}
			if name == "append" {
				if len(args) == 0 {
					return "nil"
				}
				base := e.emitReceiver(args[0], scope, ind)
				rest := args[1:]
				res := base
				for i, a := range rest {
					astr := e.emitExpr(a, scope, ind)
					if i == len(rest)-1 && ellipsis {
						res = res + ".extend(" + astr + ")"
					} else {
						res = res + ".appending(" + astr + ")"
					}
				}
				return res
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
			case "panic", "recover", "print", "println", "close", "complex", "real", "imag", "min", "max", "clear":
				return e.emitPlainCall(name, n, scope, ind)
			}
		}
	}
	callee := e.emitExprFull(fun, scope, ind, 0, nil, "call")
	argStrs := make([]string, 0, len(args))
	for i, a := range args {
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

func (e *Emitter) emitMake(args []*xast.Node, scope *Scope, ind int) string {
	if len(args) == 0 {
		return "nil"
	}
	t := e.exprToTypeNode(args[0], scope)
	tk := xast.Kind(t)
	if tk == "ArrayType" && t.Node("len") == nil {
		elt := e.emitType(t.Node("elt"), scope, false)
		tstr := "[" + elt + "]"
		rest := make([]string, 0, len(args)-1)
		for _, a := range args[1:] {
			rest = append(rest, e.emitExpr(a, scope, ind))
		}
		if len(rest) == 0 {
			return "(" + tstr + ")::with_length(0)"
		}
		if len(rest) == 1 {
			return "(" + tstr + ")::with_length(" + rest[0] + ")"
		}
		if strings.TrimSpace(rest[0]) == "0" {
			return "(" + tstr + ")::with_capacity(" + rest[1] + ")"
		}
		return "(" + tstr + ")::with_length_and_capacity(" + rest[0] + ", " + rest[1] + ")"
	}
	if tk == "MapType" {
		tstr := e.emitType(t, scope, false)
		return "(" + tstr + ")::new()"
	}
	if tk == "ChanType" {
		elem := e.emitType(t.Node("value"), scope, false)
		if len(args) >= 2 {
			size := e.emitExpr(args[1], scope, ind)
			return "Channel<" + elem + ">::new(" + size + ")"
		}
		return "Channel<" + elem + ">::new()"
	}
	parts := make([]string, 0, len(args))
	for _, a := range args {
		parts = append(parts, e.emitExpr(a, scope, ind))
	}
	return "make(" + strings.Join(parts, ", ") + ")"
}

func (e *Emitter) emitNew(typeArg *xast.Node, scope *Scope, ind int) string {
	t := e.exprToTypeNode(typeArg, scope)
	tk := xast.Kind(t)
	if tk == "StructType" {
		return e.emitInlineStructType(t, scope) + " {}"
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
			return "new(" + tstr + ")"
		}
		if tk == "Ident" {
			name := t.Str("name")
			switch name {
			case "string", "bool", "byte", "rune", "uintptr", "any", "error":
				return "new(" + tstr + ")"
			}
			if _, ok := naming.BuiltinTypeMap[name]; ok {
				return "new(" + tstr + ")"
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
						return "new(" + tstr + ")"
					}
				}
			}
		}
		return "&" + tstr + " {}"
	}
	return "new(" + e.emitType(t, scope, false) + ")"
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
				scope.Define(b)
				out = append(out, fmt.Sprintf("mutable %s: %s", xn, ts))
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
	recvStr := ""
	hasRecv := false
	recvBaseName := ""
	if recv != nil && len(recv.List("list")) > 0 {
		rf := recv.List("list")[0]
		recvBaseName = packages.BaseTypeName(rf.Node("type"))
		e.registerReceiverTypeParams(rf.Node("type"), funcScope)
		names := rf.List("names")
		goName := ""
		if len(names) > 0 {
			goName = names[0].Str("name")
			if goName == "_" {
				goName = ""
			}
		}
		recvName := ""
		if goName != "" {
			xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
			b := newBinding(goName, xn, rf.Node("type"))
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
		recvStr = "(mutable " + recvName + ": " + ts + ")"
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
			ti = e.Pkg.Types[base]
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
		if decl := e.Pkg.Decls[goName]; decl != nil {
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
	body := d.Node("body")
	if body == nil {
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
	for _, entry := range fc.ResultEntries {
		if entry.GoName == "" {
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
			for _, val := range t.M {
				walk(val)
			}
		}
	}
	walk(node)
	return found
}
