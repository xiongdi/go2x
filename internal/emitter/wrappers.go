package emitter

import (
	"fmt"
	"sort"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/packages"
	"go2x/internal/xast"
)

// wrapperCandidate is a method promoted from a named embedded field for which
// the X compiler cannot synthesize a wrapper (because an anonymous embedded
// member would collide with an outer method after snake-case renaming).
type wrapperCandidate struct {
	pm         *packages.PackageModel
	mi         *packages.MethodInfo
	path       []string
	pointerEnv bool
	subst      map[string]*xast.Node
}

// emitEmbeddedWrappers emits explicit forwarding methods for named embedded
// fields. Anonymous embedding is normally handled by the X compiler, but when
// a promoted method's X name collides with an outer method the field is
// emitted as a named field (see embeddedFieldNeedsNamed), so its promoted
// methods must be forwarded manually.
func (e *Emitter) emitEmbeddedWrappers(ti *packages.TypeInfo, tpScope *Scope, ind int) {
	if ti == nil || ti.Kind != "struct" {
		return
	}
	var namedFields []*packages.FieldInfo
	var anonFields []*packages.FieldInfo
	for _, fi := range ti.Fields {
		if fi == nil || !fi.Embedded {
			continue
		}
		if e.embeddedFieldNeedsNamed(ti, fi, tpScope) {
			namedFields = append(namedFields, fi)
		} else {
			anonFields = append(anonFields, fi)
		}
	}
	if len(namedFields) == 0 {
		return
	}

	outerGo := map[string]bool{}
	outerX := map[string]bool{}
	for k := range ti.Methods {
		outerGo[k] = true
	}
	for _, mi := range ti.Methods {
		if mi != nil && mi.XName != "" {
			outerX[mi.XName] = true
		}
	}
	for _, fi := range ti.Fields {
		if fi == nil {
			continue
		}
		if fi.GoName != "" {
			outerGo[fi.GoName] = true
		}
		if fi.XName != "" {
			outerX[fi.XName] = true
		}
	}

	// Methods already auto-promoted through anonymous embedded fields are
	// synthesized by the compiler; emitting explicit wrappers for the same
	// name would redeclare them.
	autoGo := map[string]bool{}
	autoX := map[string]bool{}
	for _, fi := range anonFields {
		cands, _ := e.collectPromotedCandidates(ti, fi, tpScope)
		for _, c := range cands {
			autoGo[c.mi.GoName] = true
			autoX[c.mi.XName] = true
		}
	}

	// A method promoted from two embedded fields at the same shallowest
	// depth is ambiguous in Go and is not part of the outer method set. Do
	// not emit a forwarding wrapper for it (for example the embedded
	// NoWriteTo and *File in os.fileWithoutWriteTo both promote WriteTo).
	perField := map[*packages.FieldInfo][]wrapperCandidate{}
	minDepth := map[string]int{}
	depthCount := map[string]map[int]int{}
	for _, fi := range namedFields {
		cands, _ := e.collectPromotedCandidates(ti, fi, tpScope)
		perField[fi] = cands
		for _, c := range cands {
			if c.mi == nil || c.mi.XName == "" {
				continue
			}
			gn := c.mi.GoName
			d := len(c.path)
			cur, ok := minDepth[gn]
			if !ok || d < cur {
				minDepth[gn] = d
				depthCount[gn] = map[int]int{d: 1}
			} else if d == cur {
				depthCount[gn][d]++
			}
		}
	}
	ambiguousCandidate := func(c wrapperCandidate) bool {
		if c.mi == nil {
			return false
		}
		gn := c.mi.GoName
		d := len(c.path)
		if cur, ok := minDepth[gn]; ok && d > cur {
			return true
		}
		return depthCount[gn][d] > 1
	}

	seenX := map[string]bool{}
	emittedAny := false
	for _, fi := range namedFields {
		if isEmbeddedErrorField(fi) {
			if outerGo["Error"] || outerX["error"] || autoGo["Error"] || autoX["error"] || seenX["error"] {
				continue
			}
			if e.emitBuiltinErrorWrapper(ti, fi, ind) {
				seenX["error"] = true
				if !emittedAny {
					e.out = append(e.out, "")
					emittedAny = true
				}
			}
			continue
		}
		cands := perField[fi]
		if cands == nil {
			cands, _ = e.collectPromotedCandidates(ti, fi, tpScope)
		}
		sort.Slice(cands, func(i, j int) bool {
			if cands[i].mi.XName != cands[j].mi.XName {
				return cands[i].mi.XName < cands[j].mi.XName
			}
			return strings.Join(cands[i].path, ".") < strings.Join(cands[j].path, ".")
		})
		for _, c := range cands {
			if c.mi == nil || (c.mi.FuncDecl == nil && c.mi.Sig == nil) || c.mi.XName == "" {
				continue
			}
			// Unexported methods of an embedded type from another package
			// are not accessible outside that package in Go and cannot be
			// forwarded across packages in X either.
			if !naming.FirstRuneIsUpper(c.mi.GoName) && c.pm != nil && e.Pkg != nil && c.pm != e.Pkg {
				continue
			}
			if !e.wrapperMethodAvailable(c) {
				continue
			}
			if ambiguousCandidate(c) {
				continue
			}
			if outerGo[c.mi.GoName] || outerX[c.mi.XName] || autoGo[c.mi.GoName] || autoX[c.mi.XName] || seenX[c.mi.XName] {
				continue
			}
			if e.emitWrapperMethod(ti, c, ind) {
				seenX[c.mi.XName] = true
				if !emittedAny {
					e.out = append(e.out, "")
					emittedAny = true
				}
			}
		}
	}
}

// wrapperMethodAvailable reports whether a method declared in c.pm is visible
// from the file currently being emitted. Methods declared in Go test files are
// excluded from normal package builds, so a non-test file must not forward to
// them (for example sync.poolDequeue's exported test-only PushHead/PopHead
// methods from export_test.go).
func (e *Emitter) wrapperMethodAvailable(c wrapperCandidate) bool {
	if c.pm == nil || c.mi == nil {
		return false
	}
	if c.mi.FuncDecl == nil {
		return true
	}
	fm := e.findMethodFile(c.pm, c.mi.FuncDecl)
	if fm == nil {
		return true
	}
	rel := strings.ReplaceAll(fm.RelPath, "\\", "/")
	isTestDecl := strings.HasSuffix(rel, "_test.go") || strings.HasSuffix(rel, "_test.x")
	if !isTestDecl {
		return true
	}
	curRel := ""
	if e.Fm != nil {
		curRel = strings.ReplaceAll(e.Fm.RelPath, "\\", "/")
	}
	curIsTest := strings.HasSuffix(curRel, "_test.go") || strings.HasSuffix(curRel, "_test.x")
	return curIsTest && c.pm == e.Pkg
}

// collectPromotedCandidates walks embedded fields of fi's type breadth-first
// and returns non-ambiguous promoted methods together with their field path.
func (e *Emitter) collectPromotedCandidates(outer *packages.TypeInfo, fi *packages.FieldInfo, scope *Scope) ([]wrapperCandidate, map[string]bool) {
	type item struct {
		pm    *packages.PackageModel
		ti    *packages.TypeInfo
		path  []string
		ptr   bool
		subst map[string]*xast.Node
		seen  map[string]bool
	}
	raw := unwrapParen(fi.TypeNode)
	ptrSeen := xast.Kind(raw) == "StarExpr"
	base := e.unwrapPtr(raw)
	var startArgs []*xast.Node
	if args := genericTypeArgs(base); len(args) > 0 {
		startArgs = args
		base = stripGenericTypeNode(base)
	}
	startPM, startTI, startPath := e.resolveWrapperType(base, scope)
	if startTI == nil {
		return nil, nil
	}
	startPM, startTI = e.unwrapAliasWrapperType(startPM, startTI, scope, map[*packages.TypeInfo]bool{})
	var startSubst map[string]*xast.Node
	if len(startArgs) > 0 && len(startTI.TypeParams) > 0 {
		startSubst = map[string]*xast.Node{}
		for i, tp := range startTI.TypeParams {
			if i < len(startArgs) {
				startSubst[tp.GoName] = startArgs[i]
			}
		}
	}
	path := append([]string{}, startPath...)
	if fi.XName != "" {
		path = append([]string{fi.XName}, path...)
	} else if fi.GoName != "" {
		path = append([]string{naming.Pascal(fi.GoName)}, path...)
	}
	queue := []item{{pm: startPM, ti: startTI, path: path, ptr: ptrSeen, subst: startSubst, seen: map[string]bool{startTI.GoName: true}}}
	blocked := map[string]bool{}
	resolved := map[string]bool{}

	var out []wrapperCandidate
	for depth := 0; len(queue) > 0; depth++ {
		type cand struct {
			c wrapperCandidate
			n int
		}
		level := map[string]*cand{}
		var next []item
		for _, it := range queue {
			if it.ti == nil {
				continue
			}
			methodNames := make([]string, 0, len(it.ti.Methods))
			for goName := range it.ti.Methods {
				methodNames = append(methodNames, goName)
			}
			sort.Strings(methodNames)
			for _, goName := range methodNames {
				mi := it.ti.Methods[goName]
				if mi == nil || (mi.FuncDecl == nil && mi.Sig == nil) {
					continue
				}
				if !e.memberAccessible(mi.GoName, mi.Owner, it.ti.Owner) {
					continue
				}
				if blocked[goName] || resolved[goName] {
					continue
				}
				entry := level[goName]
				if entry == nil {
					p := append([]string{}, it.path...)
					entry = &cand{c: wrapperCandidate{pm: it.pm, mi: mi, path: p, pointerEnv: it.ptr, subst: it.subst}}
					level[goName] = entry
				}
				entry.n++
			}
			for _, sub := range it.ti.Fields {
				if sub == nil || !sub.Embedded {
					continue
				}
				subRaw := unwrapParen(sub.TypeNode)
				subPtr := it.ptr || xast.Kind(subRaw) == "StarExpr"
				subBase := e.unwrapPtr(subRaw)
				var subArgs []*xast.Node
				if args := genericTypeArgs(subBase); len(args) > 0 {
					subArgs = args
					subBase = stripGenericTypeNode(subBase)
				}
				subPM, subTI, subPath := e.resolveWrapperTypeFrom(subBase, it.pm, scope)
				if subTI == nil {
					continue
				}
				subPM, subTI = e.unwrapAliasWrapperType(subPM, subTI, scope, map[*packages.TypeInfo]bool{})
				if subTI == nil || it.seen[subTI.GoName] {
					continue
				}
				var subSubst map[string]*xast.Node
				if len(subArgs) > 0 && len(subTI.TypeParams) > 0 {
					subSubst = map[string]*xast.Node{}
					for i, tp := range subTI.TypeParams {
						if i < len(subArgs) {
							a := subArgs[i]
							if len(it.subst) > 0 {
								a = substituteTypeParamNode(e.cloneTypeNodeMarks(a), it.subst)
							}
							subSubst[tp.GoName] = a
						}
					}
				}
				seenCopy := map[string]bool{}
				for k, v := range it.seen {
					seenCopy[k] = v
				}
				seenCopy[subTI.GoName] = true
				np := append([]string{}, it.path...)
				if it.ti.Kind != "interface" {
					if sub.XName != "" {
						np = append(np, sub.XName)
					} else if sub.GoName != "" {
						np = append(np, naming.Pascal(sub.GoName))
					}
				}
				np = append(np, subPath...)
				next = append(next, item{pm: subPM, ti: subTI, path: np, ptr: subPtr, subst: subSubst, seen: seenCopy})
			}
		}
		levelNames := make([]string, 0, len(level))
		for goName := range level {
			levelNames = append(levelNames, goName)
		}
		sort.Strings(levelNames)
		for _, goName := range levelNames {
			entry := level[goName]
			if entry.n > 1 {
				blocked[goName] = true
				continue
			}
			resolved[goName] = true
			out = append(out, entry.c)
		}
		queue = next
	}
	return out, resolved
}

// unwrapAliasWrapperType follows type aliases to the underlying target type
// so promoted methods of an embedded alias interface or struct are visible.
func (e *Emitter) unwrapAliasWrapperType(pm *packages.PackageModel, ti *packages.TypeInfo, scope *Scope, seen map[*packages.TypeInfo]bool) (*packages.PackageModel, *packages.TypeInfo) {
	for ti != nil && ti.Kind == "alias" && ti.TypeNode != nil && !seen[ti] {
		seen[ti] = true
		node := unwrapParen(ti.TypeNode)
		npm, nti, path := e.resolveWrapperTypeFrom(stripGenericTypeNode(node), pm, scope)
		if nti == nil || len(path) > 0 {
			break
		}
		pm, ti = npm, nti
	}
	return pm, ti
}

// stripGenericTypeNode removes IndexExpr/IndexListExpr wrappers from a type
// node, returning the underlying base type node.
func stripGenericTypeNode(n *xast.Node) *xast.Node {
	n = unwrapParen(n)
	for k := xast.Kind(n); k == "IndexExpr" || k == "IndexListExpr"; k = xast.Kind(n) {
		n = unwrapParen(n.Node("x"))
	}
	return n
}

func (e *Emitter) resolveWrapperType(n *xast.Node, scope *Scope) (*packages.PackageModel, *packages.TypeInfo, []string) {
	return e.resolveWrapperTypeFrom(n, e.Pkg, scope)
}

// resolveWrapperTypeFrom resolves a type expression used in a source package
// pm (whose declarations may live in other files). It returns the target
// package model, type info and an optional trailing field path when the type
// expression is itself a selector.
func (e *Emitter) resolveWrapperTypeFrom(n *xast.Node, pm *packages.PackageModel, scope *Scope) (*packages.PackageModel, *packages.TypeInfo, []string) {
	if n == nil {
		return nil, nil, nil
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return e.resolveWrapperTypeFrom(n.Node("x"), pm, scope)
	case "StarExpr":
		return e.resolveWrapperTypeFrom(n.Node("x"), pm, scope)
	case "IndexExpr", "IndexListExpr":
		return e.resolveWrapperTypeFrom(n.Node("x"), pm, scope)
	case "Ident":
		name := n.Str("name")
		if pm != nil {
			if ti := pm.Types[name]; ti != nil {
				return pm, ti, nil
			}
		}
		if scope != nil {
			if t := scope.LookupType(name); t != nil {
				if ti, ok := t.(*packages.TypeInfo); ok {
					return pm, ti, nil
				}
			}
		}
		if e.fileTypes != nil {
			if ti := e.fileTypes[name]; ti != nil {
				return e.Pkg, ti, nil
			}
		}
		return nil, nil, nil
	case "SelectorExpr":
		x := n.Node("x")
		sel := n.Node("sel")
		if xast.Kind(x) != "Ident" || xast.Kind(sel) != "Ident" {
			return nil, nil, nil
		}
		xname := x.Str("name")
		path := ""
		if srcFM := e.fileForPMType(pm, n); srcFM != nil {
			if imp := srcFM.ImportByName[xname]; imp != nil {
				path = imp.Path
			}
		}
		if path == "" && e.Fm != nil {
			if imp := e.Fm.ImportByName[xname]; imp != nil {
				path = imp.Path
			}
		}
		if path == "" {
			if pm != nil {
				if imp := pm.ImportsUsed[xname]; imp != nil {
					path = imp.Path
				}
			}
		}
		var targetPM *packages.PackageModel
		if e.Env != nil && path != "" {
			targetPM = e.Env.PackageModels[path]
			if targetPM == nil {
				rewritten := packages.RewriteImportPath(path, e.Env.ModulePath)
				targetPM = e.Env.PackageModels[rewritten]
			}
		}
		if targetPM == nil {
			return nil, nil, nil
		}
		ti := targetPM.Types[sel.Str("name")]
		if ti == nil {
			return nil, nil, nil
		}
		return targetPM, ti, nil
	}
	return nil, nil, nil
}

// fileForPMType returns the source FileModel whose AST owns node n, used to
// resolve package import aliases in signatures from other packages.
func (e *Emitter) fileForPMType(pm *packages.PackageModel, n *xast.Node) *packages.FileModel {
	if pm == nil || n == nil {
		return nil
	}
	for _, fm := range pm.Files {
		if fm == nil || fm.Ast == nil {
			continue
		}
		if nodeContainsFile(fm.Ast, n) {
			return fm
		}
	}
	return nil
}

// nodeContainsFile is a lightweight ownership test based on source position:
// declarations parsed from the same file carry positions within that file.
func nodeContainsFile(fmAst, n *xast.Node) bool {
	// xast nodes do not expose positions uniformly across schema versions;
	// fall back to scanning declarations by pointer identity when possible.
	if fmAst == n {
		return true
	}
	for _, d := range fmAst.List("decls") {
		if declContainsNode(d, n) {
			return true
		}
	}
	return false
}

func declContainsNode(root, target *xast.Node) bool {
	if root == nil || target == nil {
		return false
	}
	if root == target {
		return true
	}
	for _, v := range root.M {
		switch sub := v.(type) {
		case *xast.Node:
			if declContainsNode(sub, target) {
				return true
			}
		case []*xast.Node:
			for _, n := range sub {
				if declContainsNode(n, target) {
					return true
				}
			}
		}
	}
	return false
}

// findMethodFile locates the FileModel containing a method declaration.
func (e *Emitter) findMethodFile(pm *packages.PackageModel, decl *xast.Node) *packages.FileModel {
	if pm == nil || decl == nil {
		return nil
	}
	for _, fm := range pm.Files {
		if fm == nil || fm.Ast == nil {
			continue
		}
		for _, d := range fm.Ast.List("decls") {
			if d == decl {
				return fm
			}
		}
	}
	return nil
}

// isEmbeddedErrorField reports whether fi embeds the predeclared error
// interface, whose promoted Error() string method must be forwarded to the
// named field.
func isEmbeddedErrorField(fi *packages.FieldInfo) bool {
	if fi == nil || !fi.Embedded {
		return false
	}
	t := unwrapParen(fi.TypeNode)
	return xast.Kind(t) == "Ident" && t.Str("name") == "error"
}

// emitBuiltinErrorWrapper emits the forwarding Error() -> error() method for a
// struct that embeds the predeclared error interface.
func (e *Emitter) emitBuiltinErrorWrapper(outer *packages.TypeInfo, fi *packages.FieldInfo, ind int) bool {
	if outer == nil || fi == nil {
		return false
	}
	recvType := outer.XName
	if len(outer.TypeParams) > 0 {
		var tps []string
		for _, tp := range outer.TypeParams {
			tps = append(tps, naming.SafeIdent(naming.Pascal(tp.GoName)))
		}
		recvType += "<" + strings.Join(tps, ", ") + ">"
	}
	field := fi.XName
	if field == "" {
		field = "error_field"
	}
	e.emitLine(ind, "export function (self_recv: "+recvType+").error() -> string {")
	e.emitLine(ind+1, "return self_recv."+field+".error()")
	e.emitLine(ind, "}")
	e.out = append(e.out, "")
	return true
}

// not wraps a locally defined helper to satisfy references in method bodies.
func (e *Emitter) emitWrapperMethod(outer *packages.TypeInfo, c wrapperCandidate, ind int) bool {
	mi := c.mi
	var srcFM *packages.FileModel
	var ft *xast.Node
	if mi.FuncDecl != nil {
		srcFM = e.findMethodFile(c.pm, mi.FuncDecl)
		ft = mi.FuncDecl.Node("type")
	} else {
		ft = mi.Sig
		if ft != nil {
			srcFM = e.fileForPMType(c.pm, ft)
		}
	}
	if srcFM == nil {
		srcFM = &packages.FileModel{Pkg: c.pm, ImportByName: map[string]*packages.ImportSpec{}}
	}
	if ft == nil {
		return false
	}
	recvPtr := mi.RecvPtr && !c.pointerEnv
	recvType := outer.XName
	if len(outer.TypeParams) > 0 {
		var tps []string
		for _, tp := range outer.TypeParams {
			tps = append(tps, naming.SafeIdent(naming.Pascal(tp.GoName)))
		}
		recvType += "<" + strings.Join(tps, ", ") + ">"
	}
	if recvPtr {
		recvType = "&" + recvType
	}

	// Parameters.
	var paramStrs []string
	var argStrs []string
	used := map[string]bool{"self_recv": true}
	paramIdx := 0
	paramsField := ft.Node("params")
	if paramsField != nil {
		for _, f := range paramsField.List("list") {
			typ := f.Node("type")
			variadic := xast.Kind(typ) == "Ellipsis"
			var ts string
			if variadic {
				ts = "[" + e.renderWrapperType(c.pm, srcFM, e.wrapperTypeNode(c, typ.Node("elt"))) + "]..."
			} else {
				ts = e.renderWrapperType(c.pm, srcFM, e.wrapperTypeNode(c, typ))
			}
			names := f.List("names")
			nameNodes := names
			if len(nameNodes) == 0 {
				nameNodes = []*xast.Node{nil}
			}
			for _, nm := range nameNodes {
				goName := ""
				if nm != nil {
					goName = nm.Str("name")
				}
				xname := ""
				if goName == "" || goName == "_" {
					xname = fmt.Sprintf("arg_%d", paramIdx)
					for used[xname] {
						xname += "_1"
					}
				} else {
					xname = naming.SafeIdent(naming.Snake(goName))
					if used[xname] {
						for i := 1; ; i++ {
							cand := fmt.Sprintf("%s_%d", xname, i)
							if !used[cand] {
								xname = cand
								break
							}
						}
					}
				}
				used[xname] = true
				paramIdx++
				paramStrs = append(paramStrs, xname+": "+ts)
				arg := xname
				if variadic {
					arg += "..."
				}
				argStrs = append(argStrs, arg)
			}
		}
	}

	// Results (wrapper results are emitted unnamed; named results are not
	// part of a method's type).
	var resultTypes []string
	if results := ft.Node("results"); results != nil {
		for _, f := range results.List("list") {
			typ := f.Node("type")
			ts := e.renderWrapperType(c.pm, srcFM, e.wrapperTypeNode(c, typ))
			n := len(f.List("names"))
			if n == 0 {
				n = 1
			}
			for i := 0; i < n; i++ {
				resultTypes = append(resultTypes, ts)
			}
		}
	}
	resSig := ""
	if len(resultTypes) == 1 {
		resSig = " -> " + resultTypes[0]
	} else if len(resultTypes) > 1 {
		resSig = " -> (" + strings.Join(resultTypes, ", ") + ")"
	}

	recvName := "self_recv"
	if used[recvName] {
		recvName = "self_recv_1"
	}
	kw := "function "
	if naming.FirstRuneIsUpper(mi.GoName) {
		kw = "export function "
	}
	header := kw + "(" + recvName + ": " + recvType + ")." + mi.XName + "(" + strings.Join(paramStrs, ", ") + ")" + resSig + " {"
	call := recvName + "." + strings.Join(c.path, ".") + "." + mi.XName + "(" + strings.Join(argStrs, ", ") + ")"
	e.emitLine(ind, header)
	if len(resultTypes) > 0 {
		e.emitLine(ind+1, "return "+call)
	} else {
		e.emitLine(ind+1, call)
	}
	e.emitLine(ind, "}")
	e.out = append(e.out, "")
	return true
}

func (e *Emitter) wrapperTypeNode(c wrapperCandidate, n *xast.Node) *xast.Node {
	if n == nil || len(c.subst) == 0 {
		return n
	}
	return substituteTypeParamNode(e.cloneTypeNodeMarks(n), c.subst)
}

// renderWrapperType renders a type expression from a source package/file in
// the current file's import context, qualifying package-local types when the
// signature comes from another package.
func (e *Emitter) renderWrapperType(srcPM *packages.PackageModel, srcFM *packages.FileModel, n *xast.Node) string {
	if n == nil {
		return "any"
	}
	switch xast.Kind(n) {
	case "ParenExpr":
		return "(" + e.renderWrapperType(srcPM, srcFM, n.Node("x")) + ")"
	case "Ident":
		name := n.Str("name")
		if name == "any" {
			return "any"
		}
		if name == "comparable" {
			return "Comparable"
		}
		if srcPM != nil {
			if ti := srcPM.Types[name]; ti != nil {
				if srcPM == e.Pkg {
					return ti.XName
				}
				if srcPM.ImportPath != "" {
					if alias := e.wrapperImportAlias(srcPM.ImportPath); alias != "" {
						return alias + "::" + ti.XName
					}
				}
				return ti.XName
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
			if srcFM != nil {
				if imp := srcFM.ImportByName[x.Str("name")]; imp != nil {
					path := imp.Path
					alias := e.wrapperImportAlias(path)
					tx := naming.TypeXName(sel.Str("name"))
					if pm := e.wrapperPkgForPath(path); pm != nil {
						if ti := pm.Types[sel.Str("name")]; ti != nil {
							tx = ti.XName
						} else if d := pm.Decls[sel.Str("name")]; d != nil && d.XName != "" {
							tx = d.XName
						}
					}
					if alias != "" {
						return alias + "::" + tx
					}
					return tx
				}
			}
			return naming.SafeIdent(x.Str("name")) + "." + naming.Pascal(sel.Str("name"))
		}
		return e.emitExpr(n, nil, 0)
	case "StarExpr":
		inner := e.renderWrapperType(srcPM, srcFM, n.Node("x"))
		xk := xast.Kind(n.Node("x"))
		if xk == "FuncType" || xk == "ChanType" {
			inner = "(" + inner + ")"
		}
		return "&" + inner
	case "ArrayType":
		elt := e.renderWrapperType(srcPM, srcFM, n.Node("elt"))
		lenNode := n.Node("len")
		if lenNode == nil {
			return "[" + elt + "]"
		}
		if xast.Kind(lenNode) == "Ellipsis" {
			return "[...]" + elt
		}
		return "[" + elt + "; " + e.renderWrapperExpr(srcPM, srcFM, lenNode) + "]"
	case "MapType":
		return "{" + e.renderWrapperType(srcPM, srcFM, n.Node("key")) + ": " + e.renderWrapperType(srcPM, srcFM, n.Node("value")) + "}"
	case "ChanType":
		return "Channel<" + e.renderWrapperType(srcPM, srcFM, n.Node("value")) + ">"
	case "Ellipsis":
		return "[" + e.renderWrapperType(srcPM, srcFM, n.Node("elt")) + "]..."
	case "FuncType":
		return e.renderWrapperFuncType(srcPM, srcFM, n)
	case "InterfaceType":
		if n.Node("methods") == nil {
			return "any"
		}
		methods := n.Node("methods").List("list")
		if len(methods) == 0 {
			return "any"
		}
		var parts []string
		for _, f := range methods {
			typ := f.Node("type")
			if typ == nil || xast.Kind(typ) != "FuncType" {
				continue
			}
			names := f.List("names")
			if len(names) == 0 {
				continue
			}
			for _, nm := range names {
				parts = append(parts, "function "+naming.Snake(nm.Str("name"))+e.renderWrapperFuncType(srcPM, srcFM, typ))
			}
		}
		if len(parts) == 0 {
			return "any"
		}
		return "interface { " + strings.Join(parts, " ") + " }"
	case "StructType":
		var fields []*xast.Node
		if fl := n.Node("fields"); fl != nil {
			fields = fl.List("list")
		}
		if len(fields) == 0 {
			return "struct {}"
		}
		var parts []string
		for _, f := range fields {
			typ := f.Node("type")
			ts := e.renderWrapperType(srcPM, srcFM, typ)
			names := f.List("names")
			if len(names) == 0 {
				base := packages.BaseTypeName(typ)
				name := naming.SnakeKind("field", base)
				parts = append(parts, name+": "+ts)
				continue
			}
			for _, nm := range names {
				parts = append(parts, naming.SnakeKind("field", nm.Str("name"))+": "+ts)
			}
		}
		if len(parts) == 0 {
			return "struct {}"
		}
		return "struct { " + strings.Join(parts, ", ") + " }"
	case "IndexExpr":
		base := e.renderWrapperType(srcPM, srcFM, n.Node("x"))
		return base + "<" + e.renderWrapperType(srcPM, srcFM, n.Node("index")) + ">"
	case "IndexListExpr":
		base := e.renderWrapperType(srcPM, srcFM, n.Node("x"))
		var args []string
		for _, a := range n.List("indices") {
			args = append(args, e.renderWrapperType(srcPM, srcFM, a))
		}
		return base + "<" + strings.Join(args, ", ") + ">"
	}
	return "any"
}

func (e *Emitter) renderWrapperFuncType(srcPM *packages.PackageModel, srcFM *packages.FileModel, ft *xast.Node) string {
	var params []string
	if pf := ft.Node("params"); pf != nil {
		for _, f := range pf.List("list") {
			ts := e.renderWrapperType(srcPM, srcFM, f.Node("type"))
			n := len(f.List("names"))
			if n == 0 {
				n = 1
			}
			for i := 0; i < n; i++ {
				params = append(params, ts)
			}
		}
	}
	var results []string
	if rf := ft.Node("results"); rf != nil {
		for _, f := range rf.List("list") {
			ts := e.renderWrapperType(srcPM, srcFM, f.Node("type"))
			n := len(f.List("names"))
			if n == 0 {
				n = 1
			}
			for i := 0; i < n; i++ {
				results = append(results, ts)
			}
		}
	}
	res := "unit"
	if len(results) == 1 {
		res = results[0]
	} else if len(results) > 1 {
		res = "(" + strings.Join(results, ", ") + ")"
	}
	return "(" + strings.Join(params, ", ") + ") -> " + res
}

func (e *Emitter) renderWrapperExpr(srcPM *packages.PackageModel, srcFM *packages.FileModel, n *xast.Node) string {
	if n == nil {
		return "0"
	}
	switch xast.Kind(n) {
	case "BasicLit":
		return n.StrDefault("value", "0")
	case "Ident":
		name := n.Str("name")
		if srcPM != nil {
			if v, ok := srcPM.ConstInts[name]; ok {
				return fmt.Sprintf("%d", v)
			}
			if d := srcPM.Decls[name]; d != nil {
				return d.XName
			}
		}
		return naming.SafeIdent(naming.Snake(name))
	case "BinaryExpr":
		op := xast.TokStr(n, "op")
		return e.renderWrapperExpr(srcPM, srcFM, n.Node("x")) + " " + op + " " + e.renderWrapperExpr(srcPM, srcFM, n.Node("y"))
	case "ParenExpr":
		return "(" + e.renderWrapperExpr(srcPM, srcFM, n.Node("x")) + ")"
	}
	return "0"
}

// wrapperPkgForPath resolves the collected package model for an import path.
func (e *Emitter) wrapperPkgForPath(path string) *packages.PackageModel {
	if e.Env == nil || path == "" {
		return nil
	}
	if pm := e.Env.PackageModels[path]; pm != nil {
		return pm
	}
	return e.Env.PackageModels[packages.RewriteImportPath(path, e.Env.ModulePath)]
}

// wrapperImportAlias returns the import alias usable in the current file for
// path, adding an import line when the file did not previously import it.
func (e *Emitter) wrapperImportAlias(path string) string {
	if path == "" || path == "C" {
		return ""
	}
	for _, imp := range e.Fm.Imports {
		if imp.Path == path && imp.Binding != "_" && imp.XAlias != "_" {
			return e.importAlias(imp)
		}
	}
	if e.wrapperImports == nil {
		e.wrapperImports = map[string]string{}
	}
	if alias, ok := e.wrapperImports[path]; ok {
		return alias
	}
	used := map[string]bool{}
	for _, imp := range e.Fm.Imports {
		used[e.importAlias(imp)] = true
	}
	for k := range e.Pkg.Decls {
		if d := e.Pkg.Decls[k]; d != nil {
			used[d.XName] = true
		}
	}
	for _, a := range e.wrapperImports {
		used[a] = true
	}
	base := naming.SafeImportAlias(naming.ModuleAlias(path))
	if base == "" {
		base = "pkg"
	}
	alias := base
	for i := 1; used[alias]; i++ {
		alias = fmt.Sprintf("%s_%d", base, i)
	}
	e.wrapperImports[path] = alias
	xpath := packages.RewriteImportPath(path, e.Env.ModulePath)
	line := "import " + packages.XImportText(xpath) + " as " + alias
	insertAt := -1
	for i, ln := range e.out {
		if strings.HasPrefix(ln, "import ") {
			insertAt = i
		}
	}
	if insertAt >= 0 {
		e.out = append(e.out[:insertAt+1], append([]string{line}, e.out[insertAt+1:]...)...)
	} else {
		// Insert after the module line and its blank separator.
		for i, ln := range e.out {
			if strings.HasPrefix(ln, "module ") {
				insertAt = i + 1
				e.out = append(e.out[:insertAt], append([]string{"", line, ""}, e.out[insertAt:]...)...)
				return alias
			}
		}
		e.out = append(e.out, line)
	}
	return alias
}
