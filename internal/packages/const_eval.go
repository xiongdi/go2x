package packages

import (
	"strconv"
	"strings"

	"go2x/internal/xast"
)

// EvalIntConstExpr evaluates a simple integer constant expression from the
// Go AST, returning ok=false when the expression is not an integer constant
// that can be evaluated here (for example an imported constant or a call).
func EvalIntConstExpr(n *xast.Node, lookup func(string) (int64, bool), iota int) (int64, bool) {
	return EvalIntConstExprWithSelector(n, lookup, nil, iota)
}

// EvalIntConstExprWithSelector is EvalIntConstExpr with support for qualified
// constants such as pkg.Const (Go) / pkg::CONST (X AST representation is still
// Go-selector based). selectorLookup receives the package identifier and member
// name and returns the constant's integer value.
func EvalIntConstExprWithSelector(n *xast.Node, lookup func(string) (int64, bool), selectorLookup func(pkg, member string) (int64, bool), iota int) (int64, bool) {
	if n == nil {
		return 0, false
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return EvalIntConstExprWithSelector(n.Node("x"), lookup, selectorLookup, iota)
	case "BasicLit":
		v := strings.TrimSpace(n.StrDefault("value", ""))
		switch xast.NodeKindOfLit(n) {
		case "INT":
			x, err := strconv.ParseInt(v, 0, 64)
			if err != nil {
				if ux, uerr := strconv.ParseUint(v, 0, 64); uerr == nil {
					return int64(ux), true
				}
				return 0, false
			}
			return x, true
		case "CHAR":
			// Unquote a single character literal such as 'a' or '\n'.
			if len(v) >= 2 && v[0] == '\'' && v[len(v)-1] == '\'' {
				inner := v[1 : len(v)-1]
				if r, _, tail, err := strconv.UnquoteChar(inner, '\''); err == nil && tail == "" {
					return int64(r), true
				}
			}
			return 0, false
		}
		return 0, false
	case "Ident":
		name := n.Str("name")
		if name == "iota" {
			return int64(iota), true
		}
		if name == "true" {
			return 1, true
		}
		if name == "false" {
			return 0, true
		}
		if lookup != nil {
			if v, ok := lookup(name); ok {
				return v, true
			}
		}
		return 0, false
	case "SelectorExpr":
		if selectorLookup != nil {
			x := n.Node("x")
			sel := n.Node("sel")
			if xast.Kind(x) == "Ident" && xast.Kind(sel) == "Ident" {
				return selectorLookup(x.Str("name"), sel.Str("name"))
			}
		}
		return 0, false
	case "UnaryExpr":
		v, ok := EvalIntConstExprWithSelector(n.Node("x"), lookup, selectorLookup, iota)
		if !ok {
			return 0, false
		}
		switch xast.TokStr(n, "op") {
		case "+":
			return v, true
		case "-":
			return -v, true
		case "^":
			return ^v, true
		}
		return 0, false
	case "BinaryExpr":
		x, ok := EvalIntConstExprWithSelector(n.Node("x"), lookup, selectorLookup, iota)
		if !ok {
			return 0, false
		}
		y, ok := EvalIntConstExprWithSelector(n.Node("y"), lookup, selectorLookup, iota)
		if !ok {
			return 0, false
		}
		switch xast.TokStr(n, "op") {
		case "+":
			return x + y, true
		case "-":
			return x - y, true
		case "*":
			return x * y, true
		case "/":
			if y == 0 {
				return 0, false
			}
			return x / y, true
		case "%":
			if y == 0 {
				return 0, false
			}
			return x % y, true
		case "<<":
			if y < 0 || y >= 64 {
				return 0, false
			}
			return x << uint(y), true
		case ">>":
			if y < 0 || y >= 64 {
				return 0, false
			}
			return x >> uint(y), true
		case "&":
			return x & y, true
		case "|":
			return x | y, true
		case "^":
			return x ^ y, true
		case "&^":
			return x &^ y, true
		}
		return 0, false
	case "CallExpr":
		// Integer type conversion: T(const).
		if args := n.List("args"); len(args) == 1 {
			return EvalIntConstExprWithSelector(args[0], lookup, selectorLookup, iota)
		}
		return 0, false
	}
	return 0, false
}

// ComputePackageConstInts evaluates package-level integer constants of pm.
// It runs until no new constants can be resolved so constants declared in
// different files can refer to each other.
func ComputePackageConstInts(pm *PackageModel) map[string]int64 {
	if pm.ConstInts == nil {
		pm.ConstInts = make(map[string]int64)
	}
	lookup := func(name string) (int64, bool) {
		v, ok := pm.ConstInts[name]
		return v, ok
	}
	for pass := 0; pass < 6; pass++ {
		changed := false
		for _, fm := range pm.Files {
			if fm == nil || fm.Ast == nil {
				continue
			}
			for _, d := range fm.Ast.List("decls") {
				if xast.Kind(d) != "GenDecl" || xast.TokStr(d, "tok") != "const" {
					continue
				}
				var prevValues []*xast.Node
				iota := 0
				for _, sp := range d.List("specs") {
					if xast.Kind(sp) != "ValueSpec" {
						continue
					}
					values := sp.List("values")
					if len(values) > 0 {
						prevValues = values
					}
					names := sp.List("names")
					for i, nm := range names {
						goName := nm.Str("name")
						if goName == "" || goName == "_" {
							continue
						}
						if _, done := pm.ConstInts[goName]; done {
							continue
						}
						if i >= len(prevValues) {
							continue
						}
						if v, ok := EvalIntConstExpr(prevValues[i], lookup, iota); ok {
							pm.ConstInts[goName] = v
							changed = true
						}
					}
					iota++
				}
			}
		}
		if !changed {
			break
		}
	}
	return pm.ConstInts
}
