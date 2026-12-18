package emitter

import (
	"fmt"
	"path/filepath"
	"strconv"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/packages"
	"go2x/internal/xast"
)

func (e *Emitter) emitStmtList(stmts []*xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	for _, st := range stmts {
		e.emitStmt(st, scope, fc, ind)
	}
}

func (e *Emitter) emitBlock(block *xast.Node, scope *Scope, fc *FuncCtx, ind int, newScope bool) []string {
	if block == nil {
		return nil
	}
	sc := scope
	if newScope {
		sc = NewScope(scope)
	}
	saved := e.out
	e.out = nil
	e.emitStmtList(block.List("list"), sc, fc, ind)
	lines := e.out
	e.out = saved
	return lines
}

func (e *Emitter) emitStmt(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if st == nil {
		return
	}
	k := xast.Kind(st)
	switch k {
	case "EmptyStmt":
		return
	case "BlockStmt":
		parent := scope
		if st.Get("x_fallthrough") == true && scope != nil && scope.Parent != nil {
			// A fallthrough clause body runs in the next case clause's own
			// scope; it must not see declarations from the preceding clause.
			parent = scope.Parent
		}
		sc := NewScope(parent)
		lines := e.emitBlock(st, sc, fc, ind+1, false)
		e.emitLine(ind, "{")
		e.out = append(e.out, lines...)
		e.emitLine(ind, "}")
		return
	case "DeclStmt":
		e.emitLocalDecl(st.Node("decl"), scope, fc, ind)
		return
	case "AssignStmt":
		e.emitAssign(st, scope, fc, ind, true)
		return
	case "IncDecStmt":
		x := e.emitExpr(st.Node("x"), scope, ind)
		op := xast.TokStr(st, "tok")
		if op == "++" {
			e.emitLine(ind, x+" += 1")
		} else {
			e.emitLine(ind, x+" -= 1")
		}
		return
	case "ExprStmt":
		ex := st.Node("x")
		ek := xast.Kind(ex)
		if ek == "UnaryExpr" && xast.TokStr(ex, "op") == "<-" {
			chanS := e.emitExprFull(ex.Node("x"), scope, ind, 6, nil, "value")
			if needsParenChan(ex.Node("x")) {
				chanS = "(" + chanS + ")"
			}
			e.emitLine(ind, chanS+".receive()")
		} else if ek == "CallExpr" && xast.Kind(ex.Node("fun")) == "Ident" &&
			ex.Node("fun").Str("name") == "copy" && (scope == nil || scope.Lookup("copy") == nil) {
			e.emitLine(ind, e.emitExpr(ex, scope, ind))
		} else {
			e.emitLine(ind, e.emitExpr(ex, scope, ind))
		}
		return
	case "ReturnStmt":
		e.emitReturn(st, scope, fc, ind)
		return
	case "IfStmt":
		e.emitIf(st, scope, fc, ind)
		return
	case "ForStmt":
		e.emitFor(st, scope, fc, ind, "")
		return
	case "RangeStmt":
		e.emitRange(st, scope, fc, ind, "")
		return
	case "SwitchStmt":
		e.emitSwitch(st, scope, fc, ind)
		return
	case "TypeSwitchStmt":
		e.emitTypeSwitch(st, scope, fc, ind)
		return
	case "SelectStmt":
		e.emitSelect(st, scope, fc, ind)
		return
	case "SendStmt":
		ch := e.emitExprFull(st.Node("chan"), scope, ind, 6, nil, "value")
		ck := xast.Kind(st.Node("chan"))
		if ck == "BinaryExpr" || ck == "UnaryExpr" {
			ch = "(" + ch + ")"
		}
		v := e.emitExpr(st.Node("value"), scope, ind)
		e.emitLine(ind, ch+".send("+v+")")
		return
	case "DeferStmt":
		e.emitLine(ind, "defer "+e.emitExpr(st.Node("call"), scope, ind))
		return
	case "GoStmt":
		call := st.Node("call")
		if xast.Kind(call) == "CallExpr" && len(call.List("args")) == 0 {
			fun := call.Node("fun")
			if xast.Kind(fun) == "FuncLit" {
				ft := fun.Node("type")
				hasResults := ft != nil && len(expandFieldTypes(ft.Node("results"))) > 0
				paramsEmpty := ft == nil || ft.Node("params") == nil || len(ft.Node("params").List("list")) == 0
				if !hasResults && paramsEmpty {
					body := fun.Node("body")
					childFC := &FuncCtx{Parent: fc, Uniq: fc.Uniq}
					if body != nil {
						childFC.Mutated = e.functionMutatedNames("", ft, body)
					}
					childScope := NewScope(scope)
					e.emitLine(ind, "concurrently {")
					lines := e.emitBlock(body, childScope, childFC, ind+1, false)
					e.out = append(e.out, lines...)
					e.emitLine(ind, "}")
					return
				}
			}
		}
		callS := e.emitExpr(call, scope, ind+1)
		e.emitLine(ind, "concurrently { "+callS+" }")
		return
	case "BranchStmt":
		tok := xast.TokStr(st, "tok")
		label := st.Node("label")
		lbl := ""
		if label != nil && xast.Kind(label) == "Ident" {
			lbl = " " + naming.SafeIdent(naming.Snake(label.Str("name")))
		}
		if tok == "break" {
			e.emitLine(ind, "break"+lbl)
		} else if tok == "continue" {
			targetLabel := ""
			if label != nil && xast.Kind(label) == "Ident" {
				targetLabel = label.Str("name")
			}
			var targetLoop *LoopInfo
			if targetLabel != "" {
				want := naming.SafeIdent(naming.Snake(targetLabel))
				for i := len(fc.Loops) - 1; i >= 0; i-- {
					if fc.Loops[i].Label == want {
						targetLoop = fc.Loops[i]
						break
					}
				}
			} else if len(fc.Loops) > 0 {
				targetLoop = fc.Loops[len(fc.Loops)-1]
			}
			if targetLoop != nil {
				for _, prep := range targetLoop.PostPrep {
					e.emitLine(ind, prep)
				}
				if targetLoop.Post != nil {
					postScope := targetLoop.PostScope
					if postScope == nil {
						postScope = targetLoop.Scope
					}
					e.emitSimpleStmt(targetLoop.Post, postScope, fc, ind)
				}
				for _, syn := range targetLoop.PostSync {
					e.emitLine(ind, syn)
				}
			}
			e.emitLine(ind, "continue"+lbl)
		} else if tok == "goto" {
			e.emitLine(ind, "jump"+lbl)
		} else if tok == "fallthrough" {
			unsupported("fallthrough statement is not supported")
		} else {
			unsupported("branch statement %s", tok)
		}
		return
	case "LabeledStmt":
		label := st.Node("label")
		nm := naming.SafeIdent(naming.Snake(label.Str("name")))
		target := st.Node("stmt")
		if xast.Kind(target) == "ForStmt" {
			e.emitFor(target, scope, fc, ind, nm)
			return
		}
		if xast.Kind(target) == "RangeStmt" {
			e.emitRange(target, scope, fc, ind, nm)
			return
		}
		e.emitLine(ind, "label "+nm+":")
		e.emitStmt(target, scope, fc, ind)
		return
	}
	unsupported("unsupported statement %s", k)
}

func (e *Emitter) emitReturn(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	res := st.List("results")
	entries := fc.ResultEntries
	if fc.WrappedNamedResults {
		if len(res) == 0 {
			e.emitLine(ind, "return")
			return
		}
		vars := make([]string, len(entries))
		for i, entry := range entries {
			vars[i] = entry.XName
		}
		if len(entries) == 1 && len(res) == 1 {
			exprS := e.emitExpr(res[0], scope, ind)
			e.emitLine(ind, vars[0]+" = "+exprS)
		} else if len(res) == 1 && len(entries) > 1 {
			exprS := e.emitExpr(res[0], scope, ind)
			e.emitLine(ind, "("+strings.Join(vars, ", ")+") = "+exprS)
		} else if len(res) == len(entries) {
			parts := make([]string, len(res))
			for i, r := range res {
				parts[i] = e.emitExpr(r, scope, ind)
			}
			if len(vars) == 1 {
				e.emitLine(ind, vars[0]+" = "+parts[0])
			} else {
				e.emitLine(ind, "("+strings.Join(vars, ", ")+") = ("+strings.Join(parts, ", ")+")")
			}
		}
		e.emitLine(ind, "return")
		return
	}
	if len(res) == 0 {
		if len(entries) > 0 {
			names := make([]string, 0, len(entries))
			for _, entry := range entries {
				if entry.Declared {
					names = append(names, entry.XName)
				} else {
					names = append(names, e.zeroValue(entry.TypeNode, scope))
				}
			}
			if len(names) == 1 {
				e.emitLine(ind, "return "+names[0])
			} else {
				e.emitLine(ind, "return ("+strings.Join(names, ", ")+")")
			}
		} else {
			e.emitLine(ind, "return")
		}
		return
	}
	if len(res) == 1 {
		exprS := e.emitExpr(res[0], scope, ind)
		e.emitLine(ind, "return "+exprS)
		return
	}
	parts := make([]string, len(res))
	for i, r := range res {
		parts[i] = e.emitExpr(r, scope, ind)
	}
	e.emitLine(ind, "return ("+strings.Join(parts, ", ")+")")
}

func (e *Emitter) emitIf(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	init := st.Node("init")
	cond := st.Node("cond")
	body := st.Node("body")
	els := st.Node("else")
	if init != nil {
		sc := NewScope(scope)
		e.emitLine(ind, "{")
		e.emitSimpleStmt(init, sc, fc, ind+1)
		e.emitIfAfterInit(cond, body, els, sc, fc, ind+1)
		e.emitLine(ind, "}")
	} else {
		e.emitIfAfterInit(cond, body, els, scope, fc, ind)
	}
}

func (e *Emitter) emitIfAfterInit(cond, body, els *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	condS := e.emitExpr(cond, scope, ind)
	e.emitLine(ind, "if "+condS+" {")
	lines := e.emitBlock(body, scope, fc, ind+1, true)
	e.out = append(e.out, lines...)
	e.emitIfTail(els, scope, fc, ind)
}

func (e *Emitter) emitIfTail(els *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if els == nil {
		e.emitLine(ind, "}")
		return
	}
	if xast.Kind(els) == "IfStmt" && els.Node("init") == nil {
		condS := e.emitExpr(els.Node("cond"), scope, ind)
		e.emitLine(ind, "} else if "+condS+" {")
		lines := e.emitBlock(els.Node("body"), scope, fc, ind+1, true)
		e.out = append(e.out, lines...)
		e.emitIfTail(els.Node("else"), scope, fc, ind)
		return
	}
	e.emitLine(ind, "} else {")
	if xast.Kind(els) == "BlockStmt" {
		lines := e.emitBlock(els, scope, fc, ind+1, true)
		e.out = append(e.out, lines...)
	} else {
		e.emitStmt(els, NewScope(scope), fc, ind+1)
	}
	e.emitLine(ind, "}")
}

func (e *Emitter) emitFor(st *xast.Node, scope *Scope, fc *FuncCtx, ind int, label string) {
	init := st.Node("init")
	cond := st.Node("cond")
	post := st.Node("post")
	body := st.Node("body")
	if label != "" && init == nil {
		e.emitLine(ind, "label "+label+":")
	}
	if init == nil && cond == nil && post == nil {
		e.emitLine(ind, "loop {")
		lp := &LoopInfo{Label: label, Post: nil, Scope: scope}
		fc.Loops = append(fc.Loops, lp)
		lines := e.emitBlock(body, scope, fc, ind+1, true)
		fc.Loops = fc.Loops[:len(fc.Loops)-1]
		e.out = append(e.out, lines...)
		e.emitLine(ind, "}")
		return
	}
	if init == nil {
		if cond == nil {
			e.emitLine(ind, "loop {")
		} else {
			condS := e.emitExpr(cond, scope, ind)
			e.emitLine(ind, "while "+condS+" {")
		}
		sc := NewScope(scope)
		lp := &LoopInfo{Label: label, Post: post, Scope: sc}
		fc.Loops = append(fc.Loops, lp)
		saved := e.out
		e.out = nil
		e.emitBlockList(body, sc, fc, ind+1)
		if post != nil {
			e.emitSimpleStmt(post, sc, fc, ind+1)
		}
		lines := e.out
		e.out = saved
		fc.Loops = fc.Loops[:len(fc.Loops)-1]
		e.out = append(e.out, lines...)
		e.emitLine(ind, "}")
		return
	}
	// A labeled for loop with an init statement is emitted in the flattened
	// form `label x: <init>; while ...` so the X parser re-attaches the init
	// statement to the loop as its init (the label then labels the ForStmt
	// directly, making `continue x` and jumps to x valid). Unlabeled loops use
	// an ordinary scoping block.
	sc := NewScope(scope)
	capturedLoopVars := e.loopCapturedInitVars(init, cond, post, body)
	for _, goName := range capturedLoopVars {
		if fc.Mutated != nil {
			fc.Mutated[goName] = true
		}
	}
	loopInd := ind
	wrapBlock := label == ""
	if wrapBlock {
		e.emitLine(ind, "{")
		loopInd = ind + 1
		e.emitSimpleStmt(init, sc, fc, loopInd)
	} else {
		e.emitLine(ind, "label "+label+":")
		e.emitSimpleStmt(init, sc, fc, ind)
	}
	bodySc := sc
	postSc := sc
	var copyLines []string
	var postPrep []string
	var syncLines []string
	for _, goName := range capturedLoopVars {
		b := sc.Lookup(goName)
		if b == nil {
			continue
		}
		outerX := b.XName
		innerX := fc.Uniq.Fresh(fmt.Sprintf("%s_iter_%d", outerX, e.loopIterSeq))
		nextX := fc.Uniq.Fresh(fmt.Sprintf("%s_next_%d", outerX, e.loopIterSeq))
		e.loopIterSeq++
		if bodySc == sc {
			bodySc = NewScope(sc)
		}
		if postSc == sc {
			postSc = NewScope(bodySc)
		}
		ib := newBinding(b.GoName, innerX, b.TypeNode)
		ib.Mutable = true
		bodySc.Define(ib)
		nb := newBinding(b.GoName, nextX, b.TypeNode)
		nb.Mutable = true
		postSc.Define(nb)
		copyLines = append(copyLines, "let mutable "+innerX+" = "+outerX)
		postPrep = append(postPrep, "let mutable "+nextX+" = "+innerX)
		syncLines = append(syncLines, outerX+" = "+nextX)
	}
	lp := &LoopInfo{Label: label, Post: post, PostPrep: postPrep, PostSync: syncLines, Scope: bodySc, PostScope: postSc}
	fc.Loops = append(fc.Loops, lp)
	if cond != nil {
		condS := e.emitExpr(cond, sc, loopInd)
		e.emitLine(loopInd, "while "+condS+" {")
		localSc := NewScope(bodySc)
		saved := e.out
		e.out = nil
		for _, cl := range copyLines {
			e.emitLine(loopInd+1, cl)
		}
		e.emitBlockList(body, localSc, fc, loopInd+1)
		for _, prep := range postPrep {
			e.emitLine(loopInd+1, prep)
		}
		if post != nil {
			e.emitSimpleStmt(post, postSc, fc, loopInd+1)
		}
		for _, syn := range syncLines {
			e.emitLine(loopInd+1, syn)
		}
		lines := e.out
		e.out = saved
		e.out = append(e.out, lines...)
		e.emitLine(loopInd, "}")
	} else {
		e.emitLine(loopInd, "loop {")
		saved := e.out
		e.out = nil
		for _, cl := range copyLines {
			e.emitLine(loopInd+1, cl)
		}
		localSc := NewScope(bodySc)
		e.emitBlockList(body, localSc, fc, loopInd+1)
		for _, prep := range postPrep {
			e.emitLine(loopInd+1, prep)
		}
		if post != nil {
			e.emitSimpleStmt(post, postSc, fc, loopInd+1)
		}
		for _, syn := range syncLines {
			e.emitLine(loopInd+1, syn)
		}
		lines := e.out
		e.out = saved
		e.out = append(e.out, lines...)
		e.emitLine(loopInd, "}")
	}
	fc.Loops = fc.Loops[:len(fc.Loops)-1]
	if wrapBlock {
		e.emitLine(ind, "}")
	}
}

// loopCapturedInitVars returns loop variables declared by a classic for
// init statement that are referenced inside a function literal in the loop.
// Go 1.22 gives each iteration a fresh loop variable; when closures capture
// one, the emitter must copy the outer loop state into a per-iteration inner
// binding to preserve those semantics.
func (e *Emitter) loopCapturedInitVars(init, cond, post, body *xast.Node) []string {
	var names []string
	seen := map[string]bool{}
	add := func(n string) {
		if n != "" && n != "_" && !seen[n] {
			seen[n] = true
			names = append(names, n)
		}
	}
	if init != nil {
		switch xast.Kind(init) {
		case "AssignStmt":
			if xast.TokStr(init, "tok") == ":=" {
				for _, lhs := range init.List("lhs") {
					lhs = unwrapParen(lhs)
					if xast.Kind(lhs) == "Ident" {
						add(lhs.Str("name"))
					}
				}
			}
		case "DeclStmt":
			if d := init.Node("decl"); d != nil {
				for _, sp := range d.List("specs") {
					if xast.Kind(sp) == "ValueSpec" {
						for _, nm := range sp.List("names") {
							add(nm.Str("name"))
						}
					}
				}
			}
		}
	}
	var out []string
	for _, name := range names {
		if identUsedUnderFuncLit(cond, name, false) || identUsedUnderFuncLit(post, name, false) || identUsedUnderFuncLit(body, name, false) {
			out = append(out, name)
		}
	}
	return out
}

func identUsedUnderFuncLit(n *xast.Node, name string, inLit bool) bool {
	if n == nil {
		return false
	}
	if xast.Kind(n) == "FuncLit" {
		inLit = true
	}
	if inLit && xast.Kind(n) == "Ident" && n.Str("name") == name {
		return true
	}
	for _, v := range n.M {
		switch t := v.(type) {
		case *xast.Node:
			if identUsedUnderFuncLit(t, name, inLit) {
				return true
			}
		case []*xast.Node:
			for _, it := range t {
				if identUsedUnderFuncLit(it, name, inLit) {
					return true
				}
			}
		}
	}
	return false
}

func (e *Emitter) emitBlockList(body *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if body == nil {
		return
	}
	e.emitStmtList(body.List("list"), scope, fc, ind)
}

func (e *Emitter) emitSimpleStmt(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	k := xast.Kind(st)
	switch k {
	case "DeclStmt":
		e.emitLocalDecl(st.Node("decl"), scope, fc, ind)
	case "AssignStmt":
		e.emitAssign(st, scope, fc, ind, true)
	case "IncDecStmt":
		x := e.emitExpr(st.Node("x"), scope, ind)
		if xast.TokStr(st, "tok") == "++" {
			e.emitLine(ind, x+" += 1")
		} else {
			e.emitLine(ind, x+" -= 1")
		}
	default:
		e.emitStmt(st, scope, fc, ind)
	}
}

func (e *Emitter) emitRange(st *xast.Node, scope *Scope, fc *FuncCtx, ind int, label string) {
	if label != "" {
		e.emitLine(ind, "label "+label+":")
	}
	key := st.Node("key")
	val := st.Node("value")
	x := st.Node("x")
	body := st.Node("body")
	xS := e.emitExpr(x, scope, ind)
	tx := e.inferType(x, scope, nil)
	kindClass, elemType, keyType := e.classifyRangeType(x, tx, scope)
	loopScope := NewScope(scope)
	assignMode := xast.TokStr(st, "tok") == "="
	var pendingRangeAssigns [][2]string
	bindRangeVar := func(exprNode *xast.Node, typ *xast.Node) string {
		if exprNode == nil {
			return ""
		}
		if xast.Kind(exprNode) == "Ident" && exprNode.Str("name") == "_" {
			return "_"
		}
		if assignMode {
			hint := "range_value"
			if exprNode == key {
				hint = "range_key"
			}
			if xast.Kind(exprNode) == "Ident" {
				if nm := exprNode.Str("name"); nm != "" && nm != "_" {
					hint = nm
				}
			}
			xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(hint)))
			targetS := e.emitExpr(exprNode, scope, ind)
			if targetS != "_" {
				pendingRangeAssigns = append(pendingRangeAssigns, [2]string{targetS, xn})
			}
			return xn
		}
		if xast.Kind(exprNode) != "Ident" {
			unsupported("non-identifier range variable")
		}
		goName := exprNode.Str("name")
		desired := naming.SafeIdent(naming.Snake(goName))
		xn := fc.Uniq.Fresh(desired)
		b := newBinding(goName, xn, typ)
		b.Mutable = true
		loopScope.Define(b)
		return xn
	}
	kname := ""
	vname := ""
	kgo := ""
	vgo := ""
	if key != nil && xast.Kind(key) == "Ident" {
		kgo = key.Str("name")
	}
	if val != nil && xast.Kind(val) == "Ident" {
		vgo = val.Str("name")
	}
	var header string
	if kindClass == "integer" {
		if key != nil {
			kname = bindRangeVar(key, INT_TYPE)
		} else {
			kname = "_"
		}
		header = fmt.Sprintf("for %s in 0..<%s", kname, xS)
	} else if kindClass == "string" {
		kt := keyType
		if kt == nil {
			kt = INT_TYPE
		}
		et := elemType
		if et == nil {
			et = RUNE_TYPE
		}
		if val != nil {
			if vgo != "_" {
				vname = bindRangeVar(val, et)
				if key != nil && kgo != "_" {
					kname = bindRangeVar(key, kt)
					header = fmt.Sprintf("for (%s, %s) in %s", kname, vname, xS)
				} else {
					header = "for " + vname + " in " + xS
				}
			} else if key != nil && kgo != "_" {
				kname = bindRangeVar(key, kt)
				header = fmt.Sprintf("for (%s, _) in %s", kname, xS)
			} else {
				header = "for _ in " + xS
			}
		} else if key != nil && kgo != "_" {
			kname = bindRangeVar(key, kt)
			header = fmt.Sprintf("for (%s, _) in %s", kname, xS)
		} else {
			header = "for _ in " + xS
		}
	} else if kindClass == "channel" {
		if key != nil {
			kname = bindRangeVar(key, elemType)
		} else {
			kname = "_"
		}
		header = "for " + kname + " in " + xS
	} else if kindClass == "seq" || kindClass == "seq2" {
		if kindClass == "seq" {
			if val != nil && vgo != "_" {
				vname = bindRangeVar(val, elemType)
				header = "for " + vname + " in " + xS
			} else if val != nil {
				header = "for _ in " + xS
			} else if key != nil && kgo != "_" {
				kname = bindRangeVar(key, elemType)
				header = "for " + kname + " in " + xS
			} else {
				header = "for _ in " + xS
			}
		} else {
			kt := keyType
			if kt == nil {
				kt = INT_TYPE
			}
			if val != nil && vgo != "_" {
				vname = bindRangeVar(val, elemType)
				if key != nil && kgo != "_" {
					kname = bindRangeVar(key, kt)
					header = fmt.Sprintf("for (%s, %s) in %s", kname, vname, xS)
				} else {
					header = fmt.Sprintf("for (_, %s) in %s", vname, xS)
				}
			} else if val != nil {
				if key != nil && kgo != "_" {
					kname = bindRangeVar(key, kt)
					header = fmt.Sprintf("for (%s, _) in %s", kname, xS)
				} else {
					header = "for (_, _) in " + xS
				}
			} else {
				if key != nil && kgo != "_" {
					kname = bindRangeVar(key, kt)
					header = fmt.Sprintf("for (%s, _) in %s", kname, xS)
				} else {
					header = "for (_, _) in " + xS
				}
			}
		}
	} else if kindClass == "map" {
		mapS := e.emitReceiver(x, scope, ind)
		valuesCollide := e.rangeTypeHasMember(tx, scope, "values")
		keysCollide := e.rangeTypeHasMember(tx, scope, "keys")
		if val != nil && vgo != "_" {
			if key != nil && kgo != "_" {
				kname = bindRangeVar(key, keyType)
				vname = bindRangeVar(val, elemType)
				header = fmt.Sprintf("for (%s, %s) in %s", kname, vname, mapS)
			} else if valuesCollide {
				vname = bindRangeVar(val, elemType)
				header = fmt.Sprintf("for (_, %s) in %s", vname, mapS)
			} else {
				vname = bindRangeVar(val, elemType)
				header = "for " + vname + " in " + mapS + ".values()"
			}
		} else {
			if key != nil && kgo != "_" {
				kname = bindRangeVar(key, keyType)
				if keysCollide {
					header = fmt.Sprintf("for (%s, _) in %s", kname, mapS)
				} else {
					header = "for " + kname + " in " + mapS + ".keys()"
				}
			} else if keysCollide {
				header = "for (_, _) in " + mapS
			} else {
				header = "for _ in " + mapS + ".keys()"
			}
		}
	} else {
		if val != nil {
			if vgo != "_" {
				if key != nil && (kgo != "_" || e.isSeq2RangeCall(x)) {
					kt := keyType
					if kt == nil {
						kt = INT_TYPE
					}
					kname = bindRangeVar(key, kt)
					vname = bindRangeVar(val, elemType)
					header = fmt.Sprintf("for (%s, %s) in %s", kname, vname, xS)
				} else {
					vname = bindRangeVar(val, elemType)
					header = "for " + vname + " in " + xS
				}
			} else {
				if key != nil && kgo != "_" {
					kt := keyType
					if kt == nil {
						kt = INT_TYPE
					}
					kname = bindRangeVar(key, kt)
					header = "for " + kname + " in 0..<" + e.rangeLengthExpr(x, scope, ind)
				} else {
					header = "for _ in " + xS
				}
			}
		} else {
			if key != nil && kgo != "_" {
				kt := keyType
				if kt == nil {
					kt = INT_TYPE
				}
				kname = bindRangeVar(key, kt)
				header = "for " + kname + " in 0..<" + e.rangeLengthExpr(x, scope, ind)
			} else {
				header = "for _ in " + xS
			}
		}
	}
	_ = kname
	_ = vname
	e.emitLine(ind, header+" {")
	if len(pendingRangeAssigns) == 1 {
		e.emitLine(ind+1, pendingRangeAssigns[0][0]+" = "+pendingRangeAssigns[0][1])
	} else if len(pendingRangeAssigns) > 1 {
		targets := make([]string, len(pendingRangeAssigns))
		temps := make([]string, len(pendingRangeAssigns))
		for i, pa := range pendingRangeAssigns {
			targets[i] = pa[0]
			temps[i] = pa[1]
		}
		e.emitLine(ind+1, "("+strings.Join(targets, ", ")+") = ("+strings.Join(temps, ", ")+")")
	}
	fc.Loops = append(fc.Loops, &LoopInfo{Label: label, Post: nil, Scope: loopScope})
	lines := e.emitBlock(body, loopScope, fc, ind+1, true)
	fc.Loops = fc.Loops[:len(fc.Loops)-1]
	e.out = append(e.out, lines...)
	e.emitLine(ind, "}")
}

func (e *Emitter) rangeLengthExpr(x *xast.Node, scope *Scope, ind int) string {
	recv := e.emitReceiver(x, scope, ind)
	if e.builtinMethodCollides(x, scope, "length") {
		return "len(" + recv + ")"
	}
	return recv + ".length()"
}

// isSeq2RangeCall reports whether x is a call to a standard-library iterator
// that yields (index, value) pairs, such as slices.Backward or slices.All.
func (e *Emitter) isSeq2RangeCall(x *xast.Node) bool {
	if xast.Kind(x) != "CallExpr" {
		return false
	}
	fun := x.Node("fun")
	if xast.Kind(fun) != "SelectorExpr" {
		return false
	}
	xx := fun.Node("x")
	sel := fun.Node("sel")
	if xast.Kind(xx) != "Ident" || xast.Kind(sel) != "Ident" {
		return false
	}
	pkgName := xx.Str("name")
	path := ""
	if imp := e.Fm.ImportByName[pkgName]; imp != nil {
		path = imp.Path
	} else {
		path = pkgName
	}
	if path != "slices" && !strings.HasSuffix(path, "/slices") {
		return false
	}
	switch sel.Str("name") {
	case "Backward", "All":
		return true
	}
	return false
}

func (e *Emitter) isIterSeqSelector(base *xast.Node, selName string) bool {
	base = unwrapParen(base)
	if xast.Kind(base) != "SelectorExpr" {
		return false
	}
	x := base.Node("x")
	sel := base.Node("sel")
	if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
		return false
	}
	if sel.Str("name") != selName {
		return false
	}
	isIterImp := func(imp *packages.ImportSpec) bool {
		if imp == nil {
			return false
		}
		p := imp.Path
		return p == "iter" || strings.HasSuffix(p, "/iter")
	}
	name := x.Str("name")
	if pkg := e.typeNodePkg(base); pkg != nil {
		for _, fm := range pkg.Files {
			if imp := fm.ImportByName[name]; imp != nil {
				return isIterImp(imp)
			}
		}
	}
	if imp := e.Fm.ImportByName[name]; imp != nil {
		return isIterImp(imp)
	}
	// Type texts captured from X stdlib signatures are written with the
	// module alias "iter" even when the current Go file did not import iter.
	return name == "iter"
}

func (e *Emitter) iterSeqType(tx *xast.Node, scope *Scope) (string, *xast.Node, *xast.Node, bool) {
	if tx == nil {
		return "", nil, nil, false
	}
	n := unwrapParen(tx)
	switch xast.Kind(n) {
	case "IndexExpr":
		base := unwrapParen(n.Node("x"))
		if e.isIterSeqSelector(base, "Seq") {
			return "seq", n.Node("index"), nil, true
		}
		if e.isIterSeqSelector(base, "Seq2") {
			return "seq2", nil, n.Node("index"), true
		}
	case "IndexListExpr":
		base := unwrapParen(n.Node("x"))
		idx := n.List("indices")
		if e.isIterSeqSelector(base, "Seq2") && len(idx) >= 2 {
			return "seq2", idx[1], idx[0], true
		}
		if e.isIterSeqSelector(base, "Seq") && len(idx) >= 1 {
			return "seq", idx[0], nil, true
		}
	case "SelectorExpr":
		if e.isIterSeqSelector(n, "Seq") {
			return "seq", nil, nil, true
		}
		if e.isIterSeqSelector(n, "Seq2") {
			return "seq2", nil, nil, true
		}
	case "FuncType":
		// Go 1.23 range-over-func: func(yield func() bool),
		// func(yield func(T) bool) or func(yield func(K, V) bool).
		paramsField := n.Node("params")
		if paramsField == nil {
			return "", nil, nil, false
		}
		pl := paramsField.List("list")
		if len(pl) != 1 {
			return "", nil, nil, false
		}
		cb := unwrapParen(pl[0].Node("type"))
		if xast.Kind(cb) != "FuncType" {
			return "", nil, nil, false
		}
		var elems []*xast.Node
		if cpf := cb.Node("params"); cpf != nil {
			for _, f := range cpf.List("list") {
				typ := f.Node("type")
				n := len(f.List("names"))
				if n == 0 {
					n = 1
				}
				for i := 0; i < n; i++ {
					elems = append(elems, typ)
				}
			}
		}
		switch len(elems) {
		case 0:
			return "seq", nil, nil, true
		case 1:
			return "seq", elems[0], nil, true
		case 2:
			return "seq2", elems[1], elems[0], true
		}
	case "Ident":
		if ti := e.resolveTypeInfo(n, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") && ti.TypeNode != nil && ti.TypeNode != n {
			e.markTypeNodeOwner(ti.TypeNode, ti.Owner)
			return e.iterSeqType(ti.TypeNode, scope)
		}
	}
	return "", nil, nil, false
}

func (e *Emitter) rangeArgUnderlying(arg *xast.Node, scope *Scope) *xast.Node {
	at := e.inferType(arg, scope, nil)
	if at == nil {
		return nil
	}
	under, _ := e.resolveUnderlyingTypeNode(at, scope)
	return under
}

func (e *Emitter) iterSeqCall(x *xast.Node, scope *Scope) (string, *xast.Node, *xast.Node, bool) {
	if xast.Kind(x) != "CallExpr" {
		return "", nil, nil, false
	}
	fun := x.Node("fun")
	if xast.Kind(fun) != "SelectorExpr" {
		return "", nil, nil, false
	}
	xx := fun.Node("x")
	sel := fun.Node("sel")
	if xast.Kind(xx) != "Ident" || xast.Kind(sel) != "Ident" {
		return "", nil, nil, false
	}
	imp := e.Fm.ImportByName[xx.Str("name")]
	if imp == nil {
		return "", nil, nil, false
	}
	path := imp.Path
	name := sel.Str("name")
	args := x.List("args")
	switch path {
	case "strings":
		switch name {
		case "SplitSeq", "SplitAfterSeq", "FieldsSeq", "FieldsFuncSeq", "Lines":
			return "seq", mkIdent("string"), nil, true
		}
	case "bytes":
		switch name {
		case "SplitSeq", "SplitAfterSeq", "FieldsSeq", "FieldsFuncSeq", "Lines":
			return "seq", mkSlice(BYTE_TYPE), nil, true
		}
	case "slices":
		if len(args) == 0 {
			return "", nil, nil, false
		}
		under := e.rangeArgUnderlying(args[0], scope)
		var elt *xast.Node
		if under != nil && xast.Kind(under) == "ArrayType" {
			elt = under.Node("elt")
		}
		switch name {
		case "Values":
			if elt != nil {
				return "seq", elt, nil, true
			}
		case "All", "Backward":
			if elt != nil {
				return "seq2", elt, INT_TYPE, true
			}
		case "Chunk":
			if elt != nil {
				return "seq", mkSlice(elt), nil, true
			}
		}
	case "maps":
		if len(args) == 0 {
			return "", nil, nil, false
		}
		under := e.rangeArgUnderlying(args[0], scope)
		var kt, vt *xast.Node
		if under != nil && xast.Kind(under) == "MapType" {
			kt = under.Node("key")
			vt = under.Node("value")
		}
		switch name {
		case "Keys":
			if kt != nil {
				return "seq", kt, nil, true
			}
		case "Values":
			if vt != nil {
				return "seq", vt, nil, true
			}
		case "All":
			if kt != nil && vt != nil {
				return "seq2", vt, kt, true
			}
		}
	}
	return "", nil, nil, false
}

func unwrapRangeConstraint(c *xast.Node) *xast.Node {
	n := unwrapParen(c)
	for n != nil {
		switch xast.Kind(n) {
		case "UnaryExpr":
			if xast.TokStr(n, "op") == "~" {
				n = unwrapParen(n.Node("x"))
				continue
			}
		case "InterfaceType":
			if mf := n.Node("methods"); mf != nil {
				lst := mf.List("list")
				if len(lst) == 1 && len(lst[0].List("names")) == 0 {
					n = unwrapParen(lst[0].Node("type"))
					continue
				}
			}
		case "BinaryExpr":
			if xast.TokStr(n, "op") == "|" {
				l := unwrapRangeConstraint(n.Node("x"))
				if l != nil && (xast.Kind(l) == "MapType" || xast.Kind(l) == "ArrayType" || xast.Kind(l) == "ChanType" || xast.Kind(l) == "BasicLit") {
					return l
				}
				n = unwrapParen(n.Node("y"))
				continue
			}
		}
		break
	}
	return n
}

// rangeTypeHasMember reports whether the map expression's named type declares
// (or promotes) a user method with the given X name. In that case emitting
// the builtin .values()/.keys() pseudo-method would call the user method
// instead, so the emitter falls back to tuple range syntax.
func (e *Emitter) rangeTypeHasMember(tx *xast.Node, scope *Scope, xname string) bool {
	if tx == nil || xname == "" {
		return false
	}
	seen := map[*packages.TypeInfo]bool{}
	var check func(ti *packages.TypeInfo) bool
	check = func(ti *packages.TypeInfo) bool {
		if ti == nil || seen[ti] {
			return false
		}
		seen[ti] = true
		for _, mi := range ti.Methods {
			if mi != nil && mi.XName == xname {
				return true
			}
		}
		return false
	}
	if ti := e.resolveTypeInfo(tx, scope); check(ti) {
		return true
	}
	n := unwrapParen(tx)
	for xast.Kind(n) == "StarExpr" {
		n = unwrapParen(n.Node("x"))
	}
	if ti := e.resolveTypeInfo(n, scope); check(ti) {
		return true
	}
	return false
}

func (e *Emitter) classifyRangeType(x, tx *xast.Node, scope *Scope) (string, *xast.Node, *xast.Node) {
	if tx != nil {
		if kind, elem, key, ok := e.iterSeqType(tx, scope); ok {
			return kind, elem, key
		}
		n := unwrapParen(tx)
		k := xast.Kind(n)
		if k == "MapType" {
			return "map", n.Node("value"), n.Node("key")
		}
		if k == "ChanType" {
			return "channel", n.Node("value"), n.Node("value")
		}
		if k == "ArrayType" {
			if n.Node("len") == nil {
				return "slice", n.Node("elt"), INT_TYPE
			}
			return "array", n.Node("elt"), INT_TYPE
		}
		if k == "Ident" {
			nm := n.Str("name")
			if scope != nil {
				if cons := scope.LookupConstraint(nm); cons != nil {
					if under := unwrapRangeConstraint(cons); under != nil && under != n {
						return e.classifyRangeType(x, under, scope)
					}
				}
			}
			if nm == "string" {
				return "string", RUNE_TYPE, INT_TYPE
			}
			switch nm {
			case "int", "integer", "int8", "int16", "int32", "int64",
				"uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
				"byte", "character", "rune":
				return "integer", nil, INT_TYPE
			}
			if ti := e.resolveTypeInfo(n, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
				e.markTypeNodeOwner(ti.TypeNode, ti.Owner)
				return e.classifyRangeType(x, ti.TypeNode, scope)
			}
		}
		if k == "SelectorExpr" {
			nm := ""
			if xast.Kind(n.Node("sel")) == "Ident" {
				nm = n.Node("sel").Str("name")
			}
			if nm == "string" {
				return "string", RUNE_TYPE, INT_TYPE
			}
			if ti := e.resolveTypeInfo(n, scope); ti != nil && (ti.Kind == "alias" || ti.Kind == "other") {
				e.markTypeNodeOwner(ti.TypeNode, ti.Owner)
				return e.classifyRangeType(x, ti.TypeNode, scope)
			}
		}
		if k == "BasicLit" {
			if xast.NodeKindOfLit(n) == "STRING" {
				return "string", RUNE_TYPE, INT_TYPE
			}
			return "integer", nil, INT_TYPE
		}
	}
	if kind, elem, key, ok := e.iterSeqCall(x, scope); ok {
		return kind, elem, key
	}
	if xast.Kind(x) == "BasicLit" {
		if xast.NodeKindOfLit(x) == "STRING" {
			return "string", RUNE_TYPE, INT_TYPE
		}
		return "integer", nil, INT_TYPE
	}
	if xast.Kind(x) == "Ident" {
		nm := x.Str("name")
		if scope == nil || scope.Lookup(nm) == nil {
			if _, ok := packages.ComputePackageConstInts(e.Pkg)[nm]; ok {
				return "integer", nil, INT_TYPE
			}
		}
	}
	if xast.Kind(x) == "SelectorExpr" {
		xid := x.Node("x")
		sel := x.Node("sel")
		if xast.Kind(xid) == "Ident" && xast.Kind(sel) == "Ident" {
			if scope == nil || scope.Lookup(xid.Str("name")) == nil {
				if imp := e.Fm.ImportByName[xid.Str("name")]; imp != nil && imp.XSyms != nil {
					sn := sel.Str("name")
					if imp.XSyms.Consts[naming.Shouting(sn)] || imp.XSyms.Consts[naming.Snake(sn)] {
						return "integer", nil, INT_TYPE
					}
				}
			}
		}
	}
	return "slice", nil, INT_TYPE
}

func (e *Emitter) emitSwitch(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	init := st.Node("init")
	tag := st.Node("tag")
	body := st.Node("body")
	if init != nil {
		sc := NewScope(scope)
		e.emitLine(ind, "{")
		e.emitSimpleStmt(init, sc, fc, ind+1)
		e.emitWhen(tag, body, sc, fc, ind+1)
		e.emitLine(ind, "}")
	} else {
		e.emitWhen(tag, body, scope, fc, ind)
	}
}

func (e *Emitter) switchClauseBodies(clauses []*xast.Node) [][]*xast.Node {
	bodies := make([][]*xast.Node, len(clauses))
	for i, cl := range clauses {
		src := cl.List("body")
		bodies[i] = append([]*xast.Node{}, src...)
	}
	resolved := make([][]*xast.Node, len(clauses))
	for i := len(clauses) - 1; i >= 0; i-- {
		b := bodies[i]
		if len(b) > 0 && xast.Kind(b[len(b)-1]) == "BranchStmt" && xast.TokStr(b[len(b)-1], "tok") == "fallthrough" {
			tail := b[:len(b)-1]
			if i+1 < len(clauses) {
				nxt := resolved[i+1]
				block := xast.New(map[string]any{"lbrace": 0, "list": append([]*xast.Node{}, nxt...), "rbrace": 0, "x_fallthrough": true})
				res := append([]*xast.Node{}, tail...)
				res = append(res, block)
				resolved[i] = res
			} else {
				resolved[i] = append([]*xast.Node{}, tail...)
			}
		} else {
			resolved[i] = b
		}
	}
	return resolved
}

func (e *Emitter) emitWhen(tag, body *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if tag != nil {
		tagS := e.emitExpr(tag, scope, ind)
		e.emitLine(ind, "when "+tagS+" is {")
	} else {
		e.emitLine(ind, "when {")
	}
	var clauses []*xast.Node
	if body != nil {
		for _, cl := range body.List("list") {
			if xast.Kind(cl) == "CaseClause" {
				clauses = append(clauses, cl)
			}
		}
	}
	resolved := e.switchClauseBodies(clauses)
	for idx, cl := range clauses {
		pats := cl.List("list")
		var patS string
		if len(pats) == 0 {
			patS = "_"
		} else {
			ps := make([]string, len(pats))
			for i, p := range pats {
				pat := e.emitExpr(p, scope, ind)
				if xast.Kind(p) == "BinaryExpr" {
					// Parenthesize bitwise/other binary case expressions so X
					// does not parse "a | b" as two alternative patterns.
					pat = "(" + pat + ")"
				}
				ps[i] = pat
			}
			patS = strings.Join(ps, ", ")
		}
		e.emitLine(ind+1, patS+" => {")
		saved := e.out
		e.out = nil
		sc := NewScope(scope)
		e.emitStmtList(resolved[idx], sc, fc, ind+2)
		lines := e.out
		e.out = saved
		e.out = append(e.out, lines...)
		e.emitLine(ind+1, "}")
	}
	e.emitLine(ind, "}")
}

func (e *Emitter) emitTypeSwitch(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	init := st.Node("init")
	assign := st.Node("assign")
	body := st.Node("body")
	if init != nil {
		sc := NewScope(scope)
		e.emitLine(ind, "{")
		e.emitSimpleStmt(init, sc, fc, ind+1)
		e.emitTypeSwitchInner(assign, body, sc, fc, ind+1)
		e.emitLine(ind, "}")
	} else {
		e.emitTypeSwitchInner(assign, body, scope, fc, ind)
	}
}

func (e *Emitter) emitTypeSwitchInner(assign, body *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	bindGo := ""
	var xExpr *xast.Node
	if assign != nil {
		ak := xast.Kind(assign)
		if ak == "AssignStmt" {
			lhs := assign.List("lhs")
			if len(lhs) > 0 && xast.Kind(lhs[0]) == "Ident" {
				bindGo = lhs[0].Str("name")
			}
			rhs := assign.List("rhs")
			if len(rhs) > 0 && xast.Kind(rhs[0]) == "TypeAssertExpr" {
				xExpr = rhs[0].Node("x")
			}
		} else if ak == "ExprStmt" {
			ex := assign.Node("x")
			if xast.Kind(ex) == "TypeAssertExpr" {
				xExpr = ex.Node("x")
			}
		} else if ak == "TypeAssertExpr" {
			xExpr = assign.Node("x")
		}
	}
	if xExpr == nil {
		unsupported("cannot parse type switch guard")
	}
	xS := e.emitExpr(xExpr, scope, ind)
	e.emitLine(ind, "when "+xS+" is type {")
	bindXName := ""
	if bindGo != "" && bindGo != "_" {
		bindXName = fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(bindGo)))
	}
	if body != nil {
		for _, cl := range body.List("list") {
			if xast.Kind(cl) != "CaseClause" {
				continue
			}
			pats := cl.List("list")
			if len(pats) == 0 {
				e.emitLine(ind+1, "_ => {")
				sc := NewScope(scope)
				saved := e.out
				e.out = nil
				if bindGo != "" && bindGo != "_" && bindXName != "" {
					armUses := e.nodeUsesIdent(cl.Get("body"), bindGo)
					sc.Define(newBinding(bindGo, bindXName, nil))
					if armUses {
						e.emitLine(ind+2, "let "+e.mutablePrefix(fc, bindGo)+bindXName+" = "+xS)
					}
				}
				e.emitStmtList(cl.List("body"), sc, fc, ind+2)
				lines := e.out
				e.out = saved
				e.out = append(e.out, lines...)
				e.emitLine(ind+1, "}")
				continue
			}
			var patStrs []string
			var caseType *xast.Node
			for _, p := range pats {
				if xast.Kind(p) == "Ident" && p.Str("name") == "nil" {
					patStrs = append(patStrs, "nil")
					caseType = nil
				} else if xast.IsIdentName(p, "_") {
					patStrs = append(patStrs, "_")
				} else {
					patStrs = append(patStrs, e.emitType(p, scope, false))
					if len(pats) == 1 {
						caseType = p
					}
				}
			}
			patS := strings.Join(patStrs, ", ")
			armUsesBind := false
			if bindGo != "" && bindGo != "_" {
				armUsesBind = e.nodeUsesIdent(cl.Get("body"), bindGo)
			}
			armHead := patS + " => {"
			if bindXName != "" && patS != "_" && armUsesBind {
				armHead = patS + " as " + bindXName + " => {"
			}
			e.emitLine(ind+1, armHead)
			sc := NewScope(scope)
			if bindGo != "" && bindGo != "_" && bindXName != "" {
				sc.Define(newBinding(bindGo, bindXName, caseType))
			}
			saved := e.out
			e.out = nil
			e.emitStmtList(cl.List("body"), sc, fc, ind+2)
			lines := e.out
			e.out = saved
			e.out = append(e.out, lines...)
			e.emitLine(ind+1, "}")
		}
	}
	e.emitLine(ind, "}")
}

func (e *Emitter) emitSelect(st *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	body := st.Node("body")
	e.emitLine(ind, "wait race {")
	if body != nil {
		for _, cl := range body.List("list") {
			if xast.Kind(cl) != "CommClause" {
				continue
			}
			comm := cl.Node("comm")
			sc := NewScope(scope)
			var head string
			if comm == nil {
				head = "_ => {"
			} else {
				head = e.selectCommHead(comm, sc, fc, ind+1)
			}
			e.emitLine(ind+1, head)
			saved := e.out
			e.out = nil
			e.emitStmtList(cl.List("body"), sc, fc, ind+2)
			lines := e.out
			e.out = saved
			e.out = append(e.out, lines...)
			e.emitLine(ind+1, "}")
		}
	}
	e.emitLine(ind, "}")
}

func (e *Emitter) inferChanElemType(chanExpr *xast.Node, scope *Scope) *xast.Node {
	t := e.inferType(chanExpr, scope, nil)
	if t == nil {
		return nil
	}
	u, _ := e.resolveUnderlyingTypeNode(t, scope)
	if u == nil || xast.Kind(u) != "ChanType" {
		return nil
	}
	return u.Node("value")
}

func (e *Emitter) selectCommHead(comm *xast.Node, scope *Scope, fc *FuncCtx, ind int) string {
	k := xast.Kind(comm)
	if k == "SendStmt" {
		ch := e.emitExprFull(comm.Node("chan"), scope, ind, 6, nil, "value")
		ck := xast.Kind(comm.Node("chan"))
		if ck == "BinaryExpr" || ck == "UnaryExpr" {
			ch = "(" + ch + ")"
		}
		v := e.emitExpr(comm.Node("value"), scope, ind)
		return ch + ".send(" + v + ") => {"
	}
	if k == "ExprStmt" {
		x := comm.Node("x")
		if xast.Kind(x) == "SendStmt" {
			return e.selectCommHead(x, scope, fc, ind)
		}
		if xast.Kind(x) == "UnaryExpr" && xast.TokStr(x, "op") == "<-" {
			ch := e.emitExprFull(x.Node("x"), scope, ind, 6, nil, "value")
			return ch + ".receive() => {"
		}
	}
	if k == "AssignStmt" {
		lhs := comm.List("lhs")
		rhs := comm.List("rhs")
		recvChan := ""
		if len(rhs) == 1 && xast.Kind(rhs[0]) == "UnaryExpr" && xast.TokStr(rhs[0], "op") == "<-" {
			recvChan = e.emitExprFull(rhs[0].Node("x"), scope, ind, 6, nil, "value")
		}
		if recvChan != "" {
			tok := xast.TokStr(comm, "tok")
			elemType := e.inferChanElemType(rhs[0].Node("x"), scope)
			parts := make([]string, 0, len(lhs))
			for i, el := range lhs {
				if xast.Kind(el) != "Ident" {
					parts = append(parts, e.emitExpr(el, scope, ind))
					continue
				}
				goName := el.Str("name")
				if goName == "_" {
					parts = append(parts, "_")
				} else if tok == ":=" {
					xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
					var bt *xast.Node
					if i == 0 {
						bt = elemType
					} else if i == 1 {
						bt = BOOL_TYPE
					}
					b := newBinding(goName, xn, bt)
					b.Mutable = e.isMutated(fc, goName)
					scope.Define(b)
					parts = append(parts, e.mutablePrefix(fc, goName)+xn)
				} else {
					parts = append(parts, e.emitIdent(el, scope, "value"))
				}
			}
			if tok == ":=" {
				if len(parts) == 1 {
					return "let " + parts[0] + " = " + recvChan + ".receive() => {"
				}
				return "let (" + strings.Join(parts, ", ") + ") = " + recvChan + ".receive() => {"
			}
			if len(parts) == 1 {
				return parts[0] + " = " + recvChan + ".receive() => {"
			}
			return "(" + strings.Join(parts, ", ") + ") = " + recvChan + ".receive() => {"
		}
	}
	unsupported("unsupported select comm %s", k)
	return ""
}

// ----------------------------------------------------------------------
// declarations
// ----------------------------------------------------------------------

func (e *Emitter) emitLocalDecl(d *xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if d == nil {
		return
	}
	tok := xast.TokStr(d, "tok")
	if tok == "type" {
		for _, sp := range d.List("specs") {
			if xast.Kind(sp) == "TypeSpec" {
				e.emitTypeSpec(sp, scope, ind, true, fc, nil)
			}
		}
	} else if tok == "const" {
		e.emitConstGen(d, scope, ind, true, fc)
	} else if tok == "var" {
		e.emitVarGen(d, scope, ind, true, fc)
	} else {
		unsupported("local decl %s", tok)
	}
}

func (e *Emitter) emitLocalTypeInfo(sp *xast.Node, scope *Scope, fc *FuncCtx) *packages.TypeInfo {
	goName := sp.Node("name").Str("name")
	xname := fc.Uniq.Fresh(naming.SnakeKind("type", goName))
	tnode := sp.Node("type")
	ti := &packages.TypeInfo{
		GoName:     goName,
		XName:      xname,
		Exported:   false,
		Local:      true,
		Spec:       sp,
		TypeNode:   tnode,
		TypeParams: packages.TypeParamsList(sp),
		FieldByGo:  make(map[string]*packages.FieldInfo),
		Methods:    make(map[string]*packages.MethodInfo),
		Owner:      e.Pkg,
	}
	tk := xast.Kind(tnode)
	if sp.Int("assign") != 0 {
		ti.Kind = "alias"
	} else if tk == "StructType" {
		ti.Kind = "struct"
		var fields []*xast.Node
		if tnode != nil {
			if fl := tnode.Node("fields"); fl != nil {
				fields = fl.List("list")
			}
		}
		conflicts := map[string]bool{}
		if e.Pkg != nil {
			for k := range e.Pkg.FieldConflictNames(goName) {
				conflicts[k] = true
			}
			for k := range e.Pkg.PromotedEmbeddedMethodNames(ti) {
				conflicts[k] = true
			}
		}
		for _, m := range ti.MethodList {
			conflicts[m.XName] = true
		}
		funiq := naming.NewUniqueNames(conflicts)
		for _, f := range fields {
			names := f.List("names")
			typ := f.Node("type")
			tagNode := f.Node("tag")
			tag := ""
			if tagNode != nil {
				tag = tagNode.Str("value")
			}
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				if base == "" {
					base = "Embedded"
				}
				xn := naming.SnakeKind("field", base)
				if conflicts[xn] {
					xn += "_field"
				}
				xn = funiq.Fresh(xn)
				fi := &packages.FieldInfo{GoName: base, XName: xn, TypeNode: typ, Embedded: true, Tag: tag, Exported: naming.FirstRuneIsUpper(base), Owner: e.Pkg}
				ti.Fields = append(ti.Fields, fi)
				ti.FieldByGo[base] = fi
			} else {
				for _, nm := range names {
					goName := nm.Str("name")
					desired := naming.SnakeKind("field", goName)
					if conflicts[desired] {
						desired += "_field"
					}
					xn := funiq.Fresh(desired)
					fi := &packages.FieldInfo{GoName: goName, XName: xn, TypeNode: typ, Tag: tag, Exported: naming.FirstRuneIsUpper(goName), Owner: e.Pkg}
					ti.Fields = append(ti.Fields, fi)
					ti.FieldByGo[goName] = fi
				}
			}
		}
	} else if tk == "InterfaceType" {
		ti.Kind = "interface"
		var methods []*xast.Node
		if tnode != nil {
			if mf := tnode.Node("methods"); mf != nil {
				methods = mf.List("list")
			}
		}
		imuniq := naming.NewUniqueNames(nil)
		for _, f := range methods {
			names := f.List("names")
			typ := f.Node("type")
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				if base == "" {
					base = "_"
				}
				fi := &packages.FieldInfo{
					GoName:   base,
					XName:    "",
					TypeNode: typ,
					Embedded: true,
					Exported: naming.FirstRuneIsUpper(base),
					Owner:    e.Pkg,
				}
				ti.Fields = append(ti.Fields, fi)
				ti.FieldByGo[base] = fi
				continue
			}
			for _, nm := range names {
				goName := nm.Str("name")
				xn := imuniq.Fresh(naming.SnakeKind("method", goName))
				mi := &packages.MethodInfo{GoName: goName, XName: xn, Owner: e.Pkg}
				if typ != nil && xast.Kind(typ) == "FuncType" {
					if res := typ.Node("results"); res != nil {
						if rl := res.List("list"); len(rl) == 1 {
							mi.TypeNode = rl[0].Node("type")
						}
					}
				}
				ti.Methods[goName] = mi
				ti.MethodList = append(ti.MethodList, mi)
				fi := &packages.FieldInfo{
					GoName:   goName,
					XName:    xn,
					TypeNode: typ,
					Exported: naming.FirstRuneIsUpper(goName),
					Owner:    e.Pkg,
				}
				ti.Fields = append(ti.Fields, fi)
				ti.FieldByGo[goName] = fi
			}
		}
	} else {
		ti.Kind = "other"
	}
	scope.Types[goName] = ti
	return ti
}

func hasEmbeddedField(ti *packages.TypeInfo) bool {
	if ti == nil {
		return false
	}
	for _, fi := range ti.Fields {
		if fi != nil && fi.Embedded {
			return true
		}
	}
	return false
}

func (e *Emitter) emitStructTypeDecl(ti *packages.TypeInfo, tpScope *Scope, tpClause string, ind int, exported bool, emitWrappers bool) {
	prefix := ""
	if exported {
		prefix = "export "
	}
	e.emitLine(ind, prefix+"struct "+ti.XName+tpClause+" {")
	for _, fi := range ti.Fields {
		if fi.Embedded {
			ts := e.emitType(fi.TypeNode, tpScope, false)
			// Embedded fields are emitted as named fields so promoted
			// members can be forwarded explicitly. They must be accessible
			// from other packages even when the Go embedded type is
			// unexported, because Go permits accessing promoted exported
			// members of an unexported embedded type.
			kw := "private "
			if fi.Exported || ind == 0 {
				kw = "export "
			}
			tag := ""
			if fi.Tag != "" {
				tag = " " + fi.Tag
			}
			if e.embeddedFieldNeedsNamed(ti, fi, tpScope) {
				e.emitLine(ind+1, kw+fi.XName+": "+ts+tag+",")
			} else {
				e.emitLine(ind+1, kw+ts+tag+",")
			}
		} else {
			ts := e.emitType(fi.TypeNode, tpScope, false)
			exp := ""
			if fi.Exported {
				exp = "export "
			}
			tag := ""
			if t := translateJSONTagField(fi.Tag, fi.GoName); t != "" {
				tag = " " + t
			}
			e.emitLine(ind+1, exp+fi.XName+": "+ts+tag+",")
		}
	}
	e.emitLine(ind, "}")
	if emitWrappers {
		e.emitEmbeddedWrappers(ti, tpScope, ind)
	}
}

// hoistedLocalTypeName returns a package-scope unique X name for a local type
// declaration that must be hoisted (for example a function-local struct with
// embedded interfaces whose forwarding methods must be top-level).
func (e *Emitter) hoistedLocalTypeName(goName string) string {
	base := "local"
	if e.Fm != nil && e.Fm.RelPath != "" {
		b := filepath.Base(e.Fm.RelPath)
		if ext := filepath.Ext(b); ext != "" {
			b = strings.TrimSuffix(b, ext)
		}
		var sb strings.Builder
		for _, r := range strings.ToLower(b) {
			if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '_' {
				sb.WriteRune(r)
			} else {
				sb.WriteByte('_')
			}
		}
		if s := strings.Trim(sb.String(), "_"); s != "" {
			base = s
		}
	}
	prefix := naming.SafeIdent(naming.SnakeKind("type", goName)) + "_" + base
	for {
		e.tmpSeq++
		cand := naming.SafeIdent(fmt.Sprintf("%s_%d", prefix, e.tmpSeq))
		if e.Pkg != nil {
			if e.Pkg.Types[cand] != nil {
				continue
			}
			if e.Pkg.Decls[cand] != nil {
				continue
			}
		}
		return cand
	}
}

func (e *Emitter) emitHoistedDecls() {
	for _, hd := range e.hoisted {
		e.emitBlank()
		e.emitStructTypeDecl(hd.ti, hd.tpScope, hd.tpClause, 0, false, true)
		e.emitBlank()
	}
}

func (e *Emitter) emitTypeSpec(sp *xast.Node, scope *Scope, ind int, local bool, fc *FuncCtx, pkgExport *bool) {
	goName := sp.Node("name").Str("name")
	if goName == "_" {
		// Go blank type declarations such as `type _ [N]byte` are
		// compile-time assertions; keep them as blank newtype declarations.
		if tnode := sp.Node("type"); tnode != nil {
			e.emitLine(ind, "newtype _ = "+e.emitType(tnode, scope, false))
		}
		return
	}
	var ti *packages.TypeInfo
	if local {
		ti = e.emitLocalTypeInfo(sp, scope, fc)
	} else {
		ti = e.lookupPkgType(goName)
	}
	if ti == nil {
		unsupported("unknown type spec %s", goName)
	}
	if !local && ti != nil && ti.Spec != nil && sp != nil && ti.Spec != sp {
		tmpFC := fc
		if tmpFC == nil {
			tmpFC = &FuncCtx{Uniq: naming.NewUniqueNames(nil)}
		}
		tmpScope := scope
		if tmpScope == nil {
			tmpScope = NewScope(nil)
		}
		localTI := e.emitLocalTypeInfo(sp, tmpScope, tmpFC)
		localTI.XName = ti.XName
		localTI.Exported = ti.Exported
		ti = localTI
	}
	tnode := sp.Node("type")
	exported := ti.Exported
	if pkgExport != nil {
		exported = *pkgExport
	}
	prefix := ""
	if exported && !local {
		prefix = "export "
	}
	tpScope := NewScope(scope)
	tparams := packages.TypeParamsList(sp)
	for _, tp := range tparams {
		tpScope.Types[tp.GoName] = naming.SafeIdent(naming.Pascal(tp.GoName))
	}
	tpClause := e.emitConstraintClause(convertTypeParams(tparams), tpScope)
	tk := xast.Kind(tnode)
	if tk == "StructType" && ti.Kind != "alias" {
		if local && ti != nil && len(ti.Fields) > 0 && hasEmbeddedField(ti) {
			// Local structs with embedded fields need forwarding wrappers,
			// which can only be declared at package scope. Hoist the type
			// (and its wrappers) to the end of the file, mirroring the old
			// generator's WriterOnly_formdata_1 convention.
			ti.XName = e.hoistedLocalTypeName(goName)
			e.hoisted = append(e.hoisted, hoistedDecl{ti: ti, tpScope: tpScope, tpClause: tpClause})
			return
		}
		e.emitStructTypeDecl(ti, tpScope, tpClause, ind, exported && !local, !local)
		return
	}
	if tk == "InterfaceType" && ti.Kind != "alias" {
		var extends []string
		var methodLines []string
		for _, fi := range ti.Fields {
			if fi.Embedded {
				extends = append(extends, e.emitType(fi.TypeNode, tpScope, false))
			} else {
				pre := "private "
				if fi.Exported {
					pre = ""
				}
				var ft *xast.Node
				if xast.Kind(fi.TypeNode) == "FuncType" {
					ft = fi.TypeNode
				} else {
					ft = xast.New(map[string]any{"params": nil, "results": nil})
				}
				sig := e.emitInterfaceFullSig(ft, tpScope)
				methodLines = append(methodLines, pre+"function "+fi.XName+sig)
			}
		}
		head := prefix + "interface " + ti.XName + tpClause
		if len(extends) > 0 {
			head += " extends " + strings.Join(extends, ", ")
		}
		if len(methodLines) > 0 {
			e.emitLine(ind, head+" {")
			for _, ml := range methodLines {
				e.emitLine(ind+1, ml)
			}
			e.emitLine(ind, "}")
		} else {
			e.emitLine(ind, head+" {}")
		}
		return
	}
	rhs := e.emitType(tnode, tpScope, false)
	typeKw := "newtype "
	if ti.Kind == "alias" {
		typeKw = "alias "
	}
	e.emitLine(ind, prefix+typeKw+ti.XName+tpClause+" = "+rhs)
}

func convertTypeParams(tparams []packages.TypeParam) []TypeParam {
	out := make([]TypeParam, len(tparams))
	for i, tp := range tparams {
		out[i] = TypeParam{GoName: tp.GoName, Node: tp.Node}
	}
	return out
}

func (e *Emitter) emitInterfaceFullSig(ft *xast.Node, scope *Scope) string {
	var params []string
	if pf := ft.Node("params"); pf != nil {
		for _, f := range pf.List("list") {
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
					params = append(params, pn+": "+ts)
				}
			} else {
				params = append(params, ts)
			}
		}
	}
	res := expandFieldTypes(ft.Node("results"))
	sig := "(" + strings.Join(params, ", ") + ")"
	if len(res) > 0 {
		if len(res) == 1 {
			sig += " -> " + e.emitType(res[0], scope, false)
		} else {
			parts := make([]string, len(res))
			for i, t := range res {
				parts[i] = e.emitType(t, scope, false)
			}
			sig += " -> (" + strings.Join(parts, ", ") + ")"
		}
	}
	return sig
}

func (e *Emitter) emitConstGen(d *xast.Node, scope *Scope, ind int, local bool, fc *FuncCtx) {
	var prevValues []*xast.Node
	var prevType *xast.Node
	iotaVal := 0
	for _, sp := range d.List("specs") {
		if xast.Kind(sp) != "ValueSpec" {
			continue
		}
		names := sp.List("names")
		values := sp.List("values")
		specType := sp.Node("type")
		var exprList []*xast.Node
		if len(values) > 0 {
			exprList = values
			prevValues = values
			prevType = specType
		} else {
			exprList = prevValues
			specType = prevType
		}
		if doc := sp.Node("doc"); doc != nil {
			e.emitComments(doc, ind)
		}
		for i, nm := range names {
			goName := nm.Str("name")
			var valNode *xast.Node
			if i < len(exprList) {
				valNode = exprList[i]
			} else if len(exprList) > 0 {
				valNode = exprList[0]
			}
			var xn string
			if local {
				desired := naming.SafeIdent(naming.Shouting(goName))
				if goName == "_" || fc == nil {
					xn = desired
				} else {
					xn = fc.Uniq.Fresh(desired)
				}
				var bt *xast.Node
				if specType != nil {
					bt = specType
				} else if valNode != nil {
					bt = e.inferType(valNode, scope, nil)
				}
				b := newBinding(goName, xn, bt)
				b.Kind = "const"
				if valNode != nil {
					lookup := func(nm string) (int64, bool) {
						if scope != nil {
							if sb := scope.Lookup(nm); sb != nil && sb.HasConst {
								return sb.ConstVal, true
							}
						}
						if e.Pkg != nil {
							if v, ok := packages.ComputePackageConstInts(e.Pkg)[nm]; ok {
								return v, true
							}
						}
						return 0, false
					}
					if cv, ok := packages.EvalIntConstExpr(valNode, lookup, iotaVal); ok {
						b.ConstVal = cv
						b.HasConst = true
					}
				}
				scope.Define(b)
			} else {
				if d := e.Pkg.Decls[goName]; d != nil {
					xn = d.XName
				} else {
					xn = naming.SafeIdent(naming.Shouting(goName))
				}
			}
			if valNode == nil {
				continue
			}
			valS := e.emitConstExprIota(valNode, scope, ind, iotaVal)
			tstr := ""
			if specType != nil {
				tstr = ": " + e.emitType(specType, scope, false)
			}
			if local {
				e.emitLine(ind, "const "+xn+tstr+" = "+valS)
			} else {
				exp := ""
				if naming.FirstRuneIsUpper(goName) {
					exp = "export "
				}
				e.emitLine(ind, exp+"const "+xn+tstr+" = "+valS)
			}
		}
		iotaVal++
	}
}

func (e *Emitter) emitConstExprIota(node *xast.Node, scope *Scope, ind int, iotaVal int) string {
	old := e.iotaValue
	e.iotaValue = iotaVal
	defer func() { e.iotaValue = old }()
	return e.emitConstExpr(node, scope, ind)
}

func (e *Emitter) emitConstExpr(n *xast.Node, scope *Scope, ind int) string {
	if n == nil {
		return ""
	}
	k := xast.Kind(n)
	if k == "Ident" && n.Str("name") == "iota" {
		return strconv.Itoa(e.iotaValue)
	}
	if k == "Ident" {
		name := n.Str("name")
		if name == "true" || name == "false" || name == "nil" {
			return name
		}
		var b *Binding
		if scope != nil {
			b = scope.Lookup(name)
		}
		if b != nil {
			return b.XName
		}
		if d := e.Pkg.Decls[name]; d != nil {
			return d.XName
		}
		if e.Fm.ImportByName[name] != nil {
			return e.emitExpr(n, scope, ind)
		}
		if len(e.Fm.DotImports) > 0 {
			if sym, ok := e.dotImportSymbol(name, "value"); ok {
				return sym
			}
		}
		return naming.SafeIdent(naming.Snake(name))
	}
	if k == "BasicLit" {
		if xast.NodeKindOfLit(n) == "STRING" {
			return stringLiteralToX(n.StrDefault("value", `""`))
		}
		return n.StrDefault("value", "")
	}
	if k == "ParenExpr" {
		return "(" + e.emitConstExpr(n.Node("x"), scope, ind) + ")"
	}
	if k == "UnaryExpr" {
		op := xast.TokStr(n, "op")
		inner := e.emitConstExpr(n.Node("x"), scope, ind)
		if xk := xast.Kind(n.Node("x")); xk == "BinaryExpr" || xk == "UnaryExpr" {
			inner = "(" + inner + ")"
		}
		if op == "^" {
			return "~" + inner
		}
		if op == "!" {
			return "not " + inner
		}
		return op + inner
	}
	if k == "BinaryExpr" {
		return e.emitConstBinary(n, scope, ind, 0)
	}
	if k == "CallExpr" {
		if fun := n.Node("fun"); fun != nil && e.isTypeExpr(fun, scope) {
			if args := n.List("args"); len(args) == 1 {
				argNode := args[0]
				arg := e.emitConstExpr(argNode, scope, ind)
				switch xast.Kind(argNode) {
				case "BinaryExpr", "UnaryExpr", "StarExpr":
					arg = "(" + arg + ")"
				}
				tstr := e.emitType(fun, scope, false)
				return "(" + arg + " as " + tstr + ")"
			}
		}
	}
	return e.emitExpr(n, scope, ind)
}

func (e *Emitter) emitConstBinary(n *xast.Node, scope *Scope, ind, parentPrec int) string {
	op := xast.TokStr(n, "op")
	x := n.Node("x")
	y := n.Node("y")
	opx := op
	if op == "&&" {
		opx = "and"
	} else if op == "||" {
		opx = "or"
	}
	left := e.emitConstBinaryOr(x, scope, ind, 0)
	if xast.Kind(x) == "BinaryExpr" && xast.TokStr(x, "op") != op {
		left = "(" + left + ")"
	}
	right := e.emitConstBinaryOr(y, scope, ind, 0)
	if xast.Kind(y) == "BinaryExpr" {
		right = "(" + right + ")"
	}
	if op == "&^" {
		return left + " & ~" + right
	}
	return left + " " + opx + " " + right
}

func (e *Emitter) emitConstBinaryOr(n *xast.Node, scope *Scope, ind, prec int) string {
	if xast.Kind(n) == "BinaryExpr" {
		return e.emitConstBinary(n, scope, ind, prec)
	}
	return e.emitConstExpr(n, scope, ind)
}

func (e *Emitter) emitVarGen(d *xast.Node, scope *Scope, ind int, local bool, fc *FuncCtx) {
	mutatedVars := map[string]bool{}
	if !local {
		mutatedVars = e.packageMutatedVars()
	}
	groupedVar := len(d.List("specs")) > 1
	for _, sp := range d.List("specs") {
		if xast.Kind(sp) != "ValueSpec" {
			continue
		}
		if !local && groupedVar {
			if names := sp.List("names"); len(names) == 1 {
				if ln := e.varSyntheticLinknameLine(d, sp, names[0].Str("name")); ln != "" {
					e.emitLine(ind, ln)
				}
			}
		}
		if doc := sp.Node("doc"); doc != nil {
			e.emitComments(doc, ind)
		}
		names := sp.List("names")
		if len(names) == 0 {
			continue
		}
		typ := sp.Node("type")
		values := sp.List("values")
		if local {
			e.emitLocalVarSpec(sp, scope, ind, fc)
			continue
		}
		if len(names) == 1 {
			goName := names[0].Str("name")
			var xn string
			if d := e.Pkg.Decls[goName]; d != nil {
				xn = d.XName
			} else {
				xn = naming.SafeIdent(naming.Snake(goName))
			}
			exp := ""
			if naming.FirstRuneIsUpper(goName) {
				exp = "export "
			}
			mut := ""
			if mutatedVars[goName] {
				mut = "mutable "
			}
			tstr := ""
			if typ != nil {
				tstr = ": " + e.emitType(typ, scope, false)
			}
			if len(values) > 0 {
				val := e.emitExpr(values[0], scope, ind)
				e.emitLine(ind, exp+"let "+mut+xn+tstr+" = "+val)
			} else {
				e.emitLine(ind, exp+"let mutable "+xn+tstr)
			}
		} else {
			if len(values) > 0 && len(values) == len(names) {
				for i, nm := range names {
					goName := nm.Str("name")
					var xn string
					if d := e.Pkg.Decls[goName]; d != nil {
						xn = d.XName
					} else {
						xn = naming.SafeIdent(naming.Snake(goName))
					}
					exp := ""
					if naming.FirstRuneIsUpper(goName) {
						exp = "export "
					}
					mut := ""
					if mutatedVars[goName] {
						mut = "mutable "
					}
					val := e.emitExpr(values[i], scope, ind)
					tstr := ""
					if typ != nil {
						tstr = ": " + e.emitType(typ, scope, false)
					}
					e.emitLine(ind, exp+"let "+mut+xn+tstr+" = "+val)
				}
			} else if len(values) == 1 {
				var comps []string
				for _, nm := range names {
					goName := nm.Str("name")
					if goName == "_" {
						comps = append(comps, "_")
					} else {
						var xn string
						if d := e.Pkg.Decls[goName]; d != nil {
							xn = d.XName
						} else {
							xn = naming.SafeIdent(naming.Snake(goName))
						}
						mut := ""
						if mutatedVars[goName] {
							mut = "mutable "
						}
						comps = append(comps, mut+xn)
					}
				}
				exportTuple := false
				for _, nm := range names {
					if naming.FirstRuneIsUpper(nm.Str("name")) {
						exportTuple = true
						break
					}
				}
				exp := ""
				if exportTuple {
					exp = "export "
				}
				val := e.emitExpr(values[0], scope, ind)
				e.emitLine(ind, exp+"let ("+strings.Join(comps, ", ")+") = "+val)
			} else {
				for _, nm := range names {
					goName := nm.Str("name")
					var xn string
					if d := e.Pkg.Decls[goName]; d != nil {
						xn = d.XName
					} else {
						xn = naming.SafeIdent(naming.Snake(goName))
					}
					exp := ""
					if naming.FirstRuneIsUpper(goName) {
						exp = "export "
					}
					tstr := ""
					if typ != nil {
						tstr = ": " + e.emitType(typ, scope, false)
					}
					head := exp + "let mutable " + xn + tstr
					if len(values) > 0 {
						val := e.emitExpr(values[0], scope, ind)
						e.emitLine(ind, head+" = "+val)
					} else {
						e.emitLine(ind, head)
					}
				}
			}
		}
	}
}

func (e *Emitter) emitLocalVarSpec(sp *xast.Node, scope *Scope, ind int, fc *FuncCtx) {
	names := sp.List("names")
	typ := sp.Node("type")
	values := sp.List("values")
	var valStrs []string
	var inferred []*xast.Node
	if len(values) == 1 && len(names) > 1 {
		rhsNode := values[0]
		rhsS := e.emitExpr(rhsNode, scope, ind)
		ts := e.inferExprTypes(rhsNode, scope)
		for i := range names {
			var t *xast.Node
			if i < len(ts) {
				t = ts[i]
			}
			inferred = append(inferred, t)
		}
		var comps []string
		for _, nm := range names {
			goName := nm.Str("name")
			if goName == "_" {
				comps = append(comps, "_")
				continue
			}
			xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
			if typ != nil {
				scope.Define(newBinding(goName, xn, typ))
			} else {
				var t *xast.Node
				if len(comps) < len(inferred) {
					t = inferred[len(comps)]
				}
				scope.Define(newBinding(goName, xn, t))
			}
			comps = append(comps, e.mutablePrefix(fc, goName)+xn)
		}
		e.emitLine(ind, "let ("+strings.Join(comps, ", ")+") = "+rhsS)
		return
	}
	if len(values) == len(names) && len(values) > 0 {
		for i, nm := range names {
			_ = nm
			vn := values[i]
			ts := e.inferType(vn, scope, nil)
			var expType *xast.Node
			if typ != nil {
				expType = typ
			} else {
				expType = ts
			}
			valStrs = append(valStrs, e.emitExprFull(vn, scope, ind, 0, expType, "value"))
			inferred = append(inferred, ts)
		}
	} else if len(values) > 0 {
		for _, vn := range values {
			valStrs = append(valStrs, e.emitExpr(vn, scope, ind))
			inferred = append(inferred, e.inferType(vn, scope, nil))
		}
	}
	if len(names) == 1 {
		goName := names[0].Str("name")
		if goName == "_" {
			if len(valStrs) > 0 {
				e.emitLine(ind, "_ = "+valStrs[0])
			}
			return
		}
		xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
		var t *xast.Node
		if typ != nil {
			t = typ
		} else if len(inferred) > 0 {
			t = inferred[0]
		}
		if len(valStrs) > 0 {
			tstr := ""
			if typ != nil {
				tstr = ": " + e.emitType(t, scope, false)
			}
			e.emitLine(ind, "let "+e.mutablePrefix(fc, goName)+xn+tstr+" = "+valStrs[0])
		} else {
			tstr := ""
			if t != nil {
				tstr = ": " + e.emitType(t, scope, false)
			}
			zv := e.zeroValue(t, scope)
			e.emitLine(ind, "let "+e.mutablePrefix(fc, goName)+xn+tstr+" = "+zv)
		}
		scope.Define(newBinding(goName, xn, t))
		return
	}
	if len(values) == len(names) && len(values) > 1 {
		type info struct {
			goName string
			xn     string
			t      *xast.Node
		}
		var infos []*info
		if typ != nil {
			// Preserve the explicit declared type when initializing multiple
			// separate values; a bare tuple let would infer each element's
			// type from the RHS (for example rune instead of byte).
			tstr := ": " + e.emitType(typ, scope, false)
			for i, nm := range names {
				goName := nm.Str("name")
				if goName == "_" {
					e.emitLine(ind, "let _"+tstr+" = "+valStrs[i])
					continue
				}
				xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
				e.emitLine(ind, "let "+e.mutablePrefix(fc, goName)+xn+tstr+" = "+valStrs[i])
				infos = append(infos, &info{goName, xn, typ})
			}
		} else {
			var comps []string
			for i, nm := range names {
				goName := nm.Str("name")
				if goName == "_" {
					comps = append(comps, "_")
					infos = append(infos, nil)
					continue
				}
				xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
				comps = append(comps, e.mutablePrefix(fc, goName)+xn)
				var t *xast.Node
				if i < len(inferred) {
					t = inferred[i]
				}
				infos = append(infos, &info{goName, xn, t})
			}
			e.emitLine(ind, "let ("+strings.Join(comps, ", ")+") = ("+strings.Join(valStrs, ", ")+")")
		}
		for _, info := range infos {
			if info != nil {
				scope.Define(newBinding(info.goName, info.xn, info.t))
			}
		}
		return
	}
	for _, nm := range names {
		goName := nm.Str("name")
		if goName == "_" {
			continue
		}
		xn := fc.Uniq.Fresh(naming.SafeIdent(naming.Snake(goName)))
		t := typ
		tstr := ""
		if t != nil {
			tstr = ": " + e.emitType(t, scope, false)
		}
		zv := e.zeroValue(t, scope)
		e.emitLine(ind, "let "+e.mutablePrefix(fc, goName)+xn+tstr+" = "+zv)
		scope.Define(newBinding(goName, xn, t))
	}
}

func (e *Emitter) emitAssign(st *xast.Node, scope *Scope, fc *FuncCtx, ind int, local bool) {
	lhs := st.List("lhs")
	rhs := st.List("rhs")
	tok := xast.TokStr(st, "tok")
	if tok == ":=" {
		e.emitDefine(st, lhs, rhs, scope, fc, ind)
		return
	}
	if len(lhs) == 1 && len(rhs) == 1 {
		l := e.emitExpr(lhs[0], scope, ind)
		if tok == "&^=" {
			r := e.bitclearOperand(rhs[0], lhs[0], scope, ind)
			e.emitLine(ind, l+" &= ~"+r)
			return
		}
		r := e.emitExpr(rhs[0], scope, ind)
		if tok == "=" {
			e.emitLine(ind, l+" = "+r)
		} else {
			e.emitLine(ind, l+" "+tok+" "+r)
		}
		return
	}
	lhsParts := make([]string, len(lhs))
	for i, el := range lhs {
		lhsParts[i] = e.emitExpr(el, scope, ind)
	}
	var rhsS string
	if len(rhs) == 1 {
		rhsS = e.emitExpr(rhs[0], scope, ind)
	} else {
		parts := make([]string, len(rhs))
		for i, r := range rhs {
			parts[i] = e.emitExpr(r, scope, ind)
		}
		rhsS = "(" + strings.Join(parts, ", ") + ")"
	}
	if tok == "=" {
		e.emitLine(ind, "("+strings.Join(lhsParts, ", ")+") = "+rhsS)
	} else {
		unsupported("multi compound assignment %s", tok)
	}
}

func (e *Emitter) emitDefine(st *xast.Node, lhs, rhs []*xast.Node, scope *Scope, fc *FuncCtx, ind int) {
	if len(lhs) == 1 && len(rhs) == 1 {
		el := lhs[0]
		if xast.Kind(el) != "Ident" {
			l := e.emitExpr(el, scope, ind)
			r := e.emitExpr(rhs[0], scope, ind)
			e.emitLine(ind, l+" = "+r)
			return
		}
		goName := el.Str("name")
		if goName == "_" {
			r := e.emitExpr(rhs[0], scope, ind)
			e.emitLine(ind, "_ = "+r)
			return
		}
		var existing *Binding
		if b, ok := scope.Bindings[goName]; ok {
			existing = b
		}
		r := e.emitExpr(rhs[0], scope, ind)
		if existing != nil {
			e.emitLine(ind, existing.XName+" = "+r)
		} else {
			desired := naming.SafeIdent(naming.Snake(goName))
			xn := fc.Uniq.Fresh(desired)
			t := e.inferType(rhs[0], scope, nil)
			e.emitLine(ind, "let "+e.mutablePrefix(fc, goName)+xn+" = "+r)
			scope.Define(newBinding(goName, xn, t))
		}
		return
	}
	var rhsS string
	var rhsTypes []*xast.Node
	if len(rhs) == 1 {
		rnode := rhs[0]
		if xast.Kind(rnode) == "TypeAssertExpr" {
			inner := e.emitExpr(rnode.Node("x"), scope, ind)
			if xk := xast.Kind(rnode.Node("x")); xk == "BinaryExpr" || xk == "UnaryExpr" {
				inner = "(" + inner + ")"
			}
			tstr := e.emitType(rnode.Node("type"), scope, false)
			rhsS = "try_as<" + tstr + ">(" + inner + ")"
		} else {
			rhsS = e.emitExpr(rnode, scope, ind)
		}
		rhsTypes = e.inferExprTypes(rnode, scope)
		if xast.Kind(rnode) == "TypeAssertExpr" {
			rhsTypes = []*xast.Node{rnode.Node("type"), BOOL_TYPE}
		} else if xast.Kind(rnode) == "UnaryExpr" && xast.TokStr(rnode, "op") == "<-" {
			chanT := e.inferType(rnode.Node("x"), scope, nil)
			var elem *xast.Node
			if chanT != nil && xast.Kind(chanT) == "ChanType" {
				elem = chanT.Node("value")
			}
			rhsTypes = []*xast.Node{elem, BOOL_TYPE}
		}
	} else {
		parts := make([]string, len(rhs))
		rhsTypes = make([]*xast.Node, len(rhs))
		for i, r := range rhs {
			parts[i] = e.emitExpr(r, scope, ind)
			rhsTypes[i] = e.inferType(r, scope, nil)
		}
		rhsS = "(" + strings.Join(parts, ", ") + ")"
	}
	type newInfo struct {
		goName string
		xn     string
		t      *xast.Node
	}
	var newInfos []*newInfo
	var comps []string
	type assignPair struct {
		el  *xast.Node
		tmp string
	}
	var assignments []assignPair
	hasExisting := false
	for i, el := range lhs {
		if xast.Kind(el) == "Ident" {
			goName := el.Str("name")
			if goName == "_" {
				comps = append(comps, "_")
				newInfos = append(newInfos, nil)
				continue
			}
			if _, ok := scope.Bindings[goName]; ok {
				hasExisting = true
				tmp := fc.Uniq.Fresh("_tmp")
				comps = append(comps, tmp)
				assignments = append(assignments, assignPair{el, tmp})
				newInfos = append(newInfos, nil)
				continue
			}
			desired := naming.SafeIdent(naming.Snake(goName))
			xn := fc.Uniq.Fresh(desired)
			comps = append(comps, e.mutablePrefix(fc, goName)+xn)
			var t *xast.Node
			if i < len(rhsTypes) {
				t = rhsTypes[i]
			}
			newInfos = append(newInfos, &newInfo{goName, xn, t})
		} else {
			hasExisting = true
			tmp := fc.Uniq.Fresh("_tmp")
			comps = append(comps, tmp)
			assignments = append(assignments, assignPair{el, tmp})
			newInfos = append(newInfos, nil)
		}
	}
	anyNew := false
	for _, info := range newInfos {
		if info != nil {
			anyNew = true
			break
		}
	}
	if !hasExisting {
		e.emitLine(ind, "let ("+strings.Join(comps, ", ")+") = "+rhsS)
		for _, info := range newInfos {
			if info != nil {
				scope.Define(newBinding(info.goName, info.xn, info.t))
			}
		}
		return
	}
	if !anyNew {
		lhsParts := make([]string, len(lhs))
		for i, el := range lhs {
			lhsParts[i] = e.emitExpr(el, scope, ind)
		}
		e.emitLine(ind, "("+strings.Join(lhsParts, ", ")+") = "+rhsS)
		return
	}
	e.emitLine(ind, "let ("+strings.Join(comps, ", ")+") = "+rhsS)
	for _, info := range newInfos {
		if info != nil {
			scope.Define(newBinding(info.goName, info.xn, info.t))
		}
	}
	for _, ap := range assignments {
		l := e.emitExpr(ap.el, scope, ind)
		e.emitLine(ind, l+" = "+ap.tmp)
	}
}

func (e *Emitter) emitPackageGenDecl(d *xast.Node, scope *Scope, extraDir []string) {
	tok := xast.TokStr(d, "tok")
	if tok == "var" && len(d.List("specs")) == 1 {
		if sp := d.List("specs")[0]; xast.Kind(sp) == "ValueSpec" {
			if names := sp.List("names"); len(names) == 1 {
				if ln := e.varSyntheticLinknameLine(d, sp, names[0].Str("name")); ln != "" {
					e.emitLine(0, ln)
				}
			}
		}
	}
	if doc := d.Node("doc"); doc != nil {
		e.emitComments(doc, 0)
	}
	for _, ln := range extraDir {
		e.emitLine(0, ln)
	}
	if tok == "type" {
		for i, sp := range d.List("specs") {
			if xast.Kind(sp) == "TypeSpec" {
				if i > 0 && sp.Node("doc") != nil {
					e.emitComments(sp.Node("doc"), 0)
				}
				e.emitTypeSpec(sp, scope, 0, false, nil, nil)
			}
		}
	} else if tok == "const" {
		e.emitConstGen(d, scope, 0, false, nil)
	} else if tok == "var" {
		e.emitVarGen(d, scope, 0, false, nil)
	} else if tok == "import" {
		// imports handled during file emission
	} else {
		unsupported("package decl %s", tok)
	}
}

// ----------------------------------------------------------------------
// file
// ----------------------------------------------------------------------

func (e *Emitter) emitFile() string {
	prefix := e.convertCommentLines(leadingSourceComments(e.Fm.Source))
	for _, ln := range prefix {
		e.out = append(e.out, ln)
	}
	if len(prefix) > 0 {
		e.out = append(e.out, "")
	}
	moduleName := e.Pkg.Name
	e.emitLine(0, "module "+moduleName)
	e.out = append(e.out, "")
	needUnsafeImport := e.fileNeedsUnsafeImport()
	if len(e.Fm.Imports) > 0 || needUnsafeImport {
		for _, imp := range e.Fm.Imports {
			if imp.Path == "C" {
				target := `"C"`
				alias := "c"
				if imp.HasXAlias && imp.XAlias != "" {
					alias = imp.XAlias
				} else if imp.HasAlias && imp.Alias != "" {
					alias = imp.Alias
				}
				if alias == "_" {
					e.emitLine(0, "import "+target+" as _")
				} else {
					e.emitLine(0, "import "+target+" as "+naming.SafeIdent(naming.Snake(alias)))
				}
				continue
			}
			line := "import " + imp.XText
			if imp.HasXAlias {
				line += " as " + imp.XAlias
			}
			e.emitLine(0, line)
		}
		if needUnsafeImport {
			e.emitLine(0, "import unsafe as _")
		}
		e.out = append(e.out, "")
	}
	pkgScope := NewScope(nil)
	floatingDecls := e.floatingDeclDirectiveMap()
	for _, d := range e.Fm.Ast.List("decls") {
		dk := xast.Kind(d)
		if dk == "GenDecl" && xast.TokStr(d, "tok") == "import" {
			continue
		}
		extraDir := floatingDecls[d]
		if dk == "GenDecl" {
			e.emitPackageGenDecl(d, pkgScope, extraDir)
			e.out = append(e.out, "")
		} else if dk == "FuncDecl" {
			if ln := e.funcSyntheticLinknameLine(d); ln != "" {
				e.emitLine(0, ln)
			}
			if doc := d.Node("doc"); doc != nil {
				e.emitComments(doc, 0)
			}
			for _, ln := range extraDir {
				e.emitLine(0, ln)
			}
			e.fc = nil
			text := e.renderFunctionDecl(d, pkgScope, nil)
			e.emitLine(0, text)
			e.out = append(e.out, "")
		} else {
			unsupported("file decl %s", dk)
		}
	}
	if dl := e.floatingFileDirectiveLines(); len(dl) > 0 {
		if len(e.out) > 0 && e.out[len(e.out)-1] != "" {
			e.out = append(e.out, "")
		}
		for _, ln := range dl {
			e.emitLine(0, ln)
		}
		e.out = append(e.out, "")
	}
	e.emitHoistedDecls()
	for len(e.out) > 0 && e.out[len(e.out)-1] == "" {
		e.out = e.out[:len(e.out)-1]
	}
	return strings.Join(e.out, "\n") + "\n"
}
