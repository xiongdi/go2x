// Package packages implements project/package discovery, AST loading, and
// exported symbol metadata for translation.
package packages

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/xast"
)

var astCache = map[string]*xast.Node{}

// ParseGoFile parses a Go file (with caching) to the X-schema AST.
func ParseGoFile(path string) (*xast.Node, error) {
	abs, err := filepath.Abs(path)
	if err != nil {
		abs = path
	}
	abs = filepath.Clean(abs)
	if n, ok := astCache[abs]; ok {
		return n, nil
	}
	n, err := xast.ParseFile(abs)
	if err != nil {
		return nil, err
	}
	astCache[abs] = n
	return n, nil
}

func normalizeNewlines(s string) string {
	if !strings.ContainsRune(s, '\r') {
		return s
	}
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	return s
}

// ReadText mirrors Python Path.read_text(encoding="utf-8", errors="surrogateescape")
// including universal newline translation.
func ReadText(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return normalizeNewlines(string(b))
}

// ReadTextReplace mirrors Path.read_text(encoding="utf-8", errors="replace").
func ReadTextReplace(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return normalizeNewlines(strings.ToValidUTF8(string(b), "\ufffd"))
}

func readXText(p string) string {
	b, err := os.ReadFile(p)
	if err != nil {
		return ""
	}
	return normalizeNewlines(strings.ToValidUTF8(string(b), "\ufffd"))
}

// replaceCgo applies the formal cgo -> cx rename to a single path segment.
// The Go identifiers gccgo (and its derivatives) and gcgort are not the cgo
// toolchain name and are kept verbatim, matching the x-lang master tree.
func replaceCgo(seg string) string {
	if !strings.Contains(seg, "cgo") {
		return seg
	}
	seg = strings.ReplaceAll(seg, "gccgo", "\x00GCCGO\x00")
	seg = strings.ReplaceAll(seg, "gcgort", "\x00GCGORT\x00")
	seg = strings.ReplaceAll(seg, "cgo", "cx")
	seg = strings.ReplaceAll(seg, "\x00GCCGO\x00", "gccgo")
	seg = strings.ReplaceAll(seg, "\x00GCGORT\x00", "gcgort")
	return seg
}

// RenamePathSegment maps one path or import-path segment using the formal
// Go -> X naming rules. It is context-free; use RenameRelPath for complete
// tree paths where vendor/testdata subtrees keep literal go/gofmt segments.
func RenamePathSegment(seg string) string {
	switch seg {
	case "go":
		return "x"
	case "gofmt":
		return "xfmt"
	case "go.mod":
		return "x.mod"
	case "go.sum":
		return "x.sum"
	case "go.work":
		return "x.work"
	}
	return replaceCgo(seg)
}

// RenameRelPath maps a Go source-tree relative path to its X counterpart.
//
// The mapping is a 1:1 structural rename:
//   - path segments named exactly go/gofmt become x/xfmt, except inside
//     vendor/ and testdata/ subtrees, whose literal directory names belong
//     to external modules or test fixtures and are preserved;
//   - the substring cgo becomes cx in every segment (except gccgo/gcgort);
//   - module files go.mod/go.sum/go.work become x.mod/x.sum/x.work;
//   - a .go source file suffix becomes .x.
func RenameRelPath(rel string) string {
	parts := strings.Split(strings.ReplaceAll(rel, "\\", "/"), "/")
	out := make([]string, len(parts))
	protected := false
	for i, p := range parts {
		if p == "vendor" || p == "testdata" {
			protected = true
		}
		q := p
		if !protected {
			if q == "go" {
				q = "x"
			} else if q == "gofmt" {
				q = "xfmt"
			}
		}
		switch q {
		case "go.mod":
			q = "x.mod"
		case "go.sum":
			q = "x.sum"
		case "go.work":
			q = "x.work"
		default:
			q = replaceCgo(q)
		}
		if i == len(parts)-1 && strings.HasSuffix(q, ".go") {
			q = q[:len(q)-3] + ".x"
		}
		out[i] = q
	}
	return strings.Join(out, "/")
}

// RewriteImportPath maps a Go import path to its X import path.
func RewriteImportPath(p, modulePath string) string {
	if p == "C" {
		return p
	}
	if modulePath != "" && (p == modulePath || strings.HasPrefix(p, modulePath+"/")) {
		rest := strings.TrimLeft(p[len(modulePath):], "/")
		if rest == "" {
			return modulePath
		}
		return modulePath + "/" + RenameRelPath(rest)
	}
	parts := strings.Split(p, "/")
	if len(parts) > 0 && parts[0] == "go" {
		parts[0] = "x"
	} else if len(parts) >= 2 && parts[0] == "cmd" && (parts[1] == "go" || parts[1] == "gofmt") {
		if parts[1] == "go" {
			parts[1] = "x"
		} else {
			parts[1] = "xfmt"
		}
	} else if len(parts) > 0 && parts[0] == "gofmt" {
		parts[0] = "xfmt"
	}
	for i := range parts {
		parts[i] = replaceCgo(parts[i])
	}
	return strings.Join(parts, "/")
}

func XImportText(xpath string) string {
	if xpath == "C" {
		return `"C"`
	}
	parts := strings.Split(xpath, "/")
	if strings.Contains(parts[0], ".") {
		return `"` + strings.ReplaceAll(xpath, "\\", "/") + `"`
	}
	return strings.Join(parts, ".")
}

func GoUnquote(s string) string {
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		var out string
		if err := json.Unmarshal([]byte(s), &out); err == nil {
			return out
		}
		return s[1 : len(s)-1]
	}
	if len(s) >= 2 && s[0] == '`' && s[len(s)-1] == '`' {
		return s[1 : len(s)-1]
	}
	var out string
	if err := json.Unmarshal([]byte(`"`+s+`"`), &out); err == nil {
		return out
	}
	return s
}

type FieldInfo struct {
	GoName       string
	XName        string
	TypeNode     *xast.Node
	Embedded     bool
	Tag          string
	Exported     bool
	GoFieldNames []string
}

type MethodInfo struct {
	GoName         string
	XName          string
	TypeNode       *xast.Node
	FuncDecl       *xast.Node
	RecvPtr        bool
	ReceiverGoType string
}

type TypeInfo struct {
	GoName     string
	XName      string
	Exported   bool
	Spec       *xast.Node
	TypeNode   *xast.Node
	Kind       string // struct/interface/alias/other
	TypeParams []TypeParam
	Fields     []*FieldInfo
	FieldByGo  map[string]*FieldInfo
	Methods    map[string]*MethodInfo
	MethodList []*MethodInfo
}

type DeclInfo struct {
	GoName   string
	XName    string
	Exported bool
	Kind     string // func/var/const/type
	Node     *xast.Node
	Spec     *xast.Node
	TypeNode *xast.Node
}

type PackageModel struct {
	Name            string
	XName           string
	Dir             string
	ModulePath      string
	ImportPath      string
	Files           []*FileModel
	Types           map[string]*TypeInfo
	Decls           map[string]*DeclInfo
	ReservedNames   map[string]bool
	CollisionFields map[string]bool
	ImportsUsed     map[string]*ImportSpec
}

func NewPackageModel(name, dir, modulePath string) *PackageModel {
	return &PackageModel{
		Name:            name,
		XName:           name,
		Dir:             dir,
		ModulePath:      modulePath,
		Types:           make(map[string]*TypeInfo),
		Decls:           make(map[string]*DeclInfo),
		ReservedNames:   make(map[string]bool),
		CollisionFields: make(map[string]bool),
		ImportsUsed:     make(map[string]*ImportSpec),
	}
}

type ImportSpec struct {
	Alias     string
	HasAlias  bool
	Path      string
	XPath     string
	XText     string
	Binding   string
	XAlias    string
	HasXAlias bool
	Pkg       *PackageModel
	XSyms     *XPackageSymbols
	Dot       bool
	Blank     bool
}

type FileModel struct {
	SrcPath      string
	RelPath      string
	Ast          *xast.Node
	Source       string
	Pkg          *PackageModel
	Imports      []*ImportSpec
	ImportByName map[string]*ImportSpec
	DotImports   []*ImportSpec
}

type XPackageSymbols struct {
	XPath        string
	ModuleName   string
	ModuleCounts map[string]int
	Types        map[string]bool
	Structs      map[string]bool
	StructFields map[string][]string
	ScalarTypes  map[string]string
	Funcs        map[string]bool
	Vars         map[string]bool
	Consts       map[string]bool
}

func NewXPackageSymbols(xpath string) *XPackageSymbols {
	return &XPackageSymbols{
		XPath:        xpath,
		ModuleCounts: make(map[string]int),
		Types:        make(map[string]bool),
		Structs:      make(map[string]bool),
		StructFields: make(map[string][]string),
		ScalarTypes:  make(map[string]string),
		Funcs:        make(map[string]bool),
		Vars:         make(map[string]bool),
		Consts:       make(map[string]bool),
	}
}

// ScalarZero reports the zero literal for a named scalar type exported by the
// package (for example time.Duration -> "0").
func (s *XPackageSymbols) ScalarZero(name string) (string, bool) {
	kind, ok := s.ScalarTypes[name]
	if !ok {
		return "", false
	}
	switch kind {
	case "int":
		return "0", true
	case "float":
		return "0.0", true
	case "bool":
		return "false", true
	case "string":
		return `""`, true
	}
	return "", false
}

var (
	reModuleLine     = regexp.MustCompile(`^module\s+([A-Za-z_]\w*)`)
	reExportConst    = regexp.MustCompile(`^export\s+const\s+([A-Za-z_]\w*)`)
	reExportLet      = regexp.MustCompile(`^export\s+let\s+(?:mutable\s+)?([A-Za-z_]\w*)`)
	reExportFunc     = regexp.MustCompile(`^export\s+function\s+([A-Za-z_]\w*)`)
	reExportStruct   = regexp.MustCompile(`^export\s+struct\s+([A-Za-z_]\w*)`)
	reExportType     = regexp.MustCompile(`^export\s+(?:type|interface)\s+([A-Za-z_]\w*)`)
	reExportTypeBase = regexp.MustCompile(`^export\s+type\s+([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)`)
)

func scalarKindOf(underlying string) string {
	switch underlying {
	case "integer", "int", "int8", "int16", "int32", "int64",
		"uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
		"byte", "character", "rune":
		return "int"
	case "float", "float32", "float64", "complex32", "complex64", "complex128":
		return "float"
	case "boolean", "bool":
		return "bool"
	case "string", "String":
		return "string"
	}
	return ""
}

func (s *XPackageSymbols) ScanText(text string) {
	seenModule := false
	curStruct := ""
	for _, line := range splitLinesPython(text) {
		if curStruct != "" {
			if strings.HasPrefix(line, "}") {
				curStruct = ""
				continue
			}
			st := strings.TrimSpace(line)
			if st == "" || strings.HasPrefix(st, "//") {
				continue
			}
			body := strings.TrimRight(st, ",")
			if idx := strings.Index(body, "`"); idx >= 0 {
				body = strings.TrimSpace(body[:idx])
			}
			var fname string
			if idx := strings.Index(body, ":"); idx >= 0 {
				left := strings.TrimSpace(body[:idx])
				for _, kw := range []string{"export ", "private "} {
					if strings.HasPrefix(left, kw) {
						left = left[len(kw):]
					}
				}
				fields := strings.Fields(left)
				if len(fields) > 0 {
					fname = fields[0]
				}
			} else {
				left := body
				for _, kw := range []string{"export ", "private "} {
					if strings.HasPrefix(left, kw) {
						left = left[len(kw):]
					}
				}
				left = strings.TrimSpace(strings.TrimLeft(left, "&"))
				if idx := strings.LastIndex(left, "::"); idx >= 0 {
					left = left[idx+2:]
				}
				if idx := strings.LastIndex(left, "."); idx >= 0 {
					left = left[idx+1:]
				}
				fname = strings.TrimSpace(left)
			}
			if fname != "" {
				s.StructFields[curStruct] = append(s.StructFields[curStruct], fname)
			}
			continue
		}
		if !seenModule {
			if m := reModuleLine.FindStringSubmatch(line); m != nil {
				seenModule = true
				mod := m[1]
				s.ModuleCounts[mod]++
				continue
			}
		}
		if m := reExportConst.FindStringSubmatch(line); m != nil {
			s.Consts[m[1]] = true
			continue
		}
		if m := reExportLet.FindStringSubmatch(line); m != nil {
			s.Vars[m[1]] = true
			continue
		}
		if m := reExportFunc.FindStringSubmatch(line); m != nil {
			s.Funcs[m[1]] = true
			continue
		}
		if m := reExportStruct.FindStringSubmatch(line); m != nil {
			name := m[1]
			s.Types[name] = true
			s.Structs[name] = true
			if _, ok := s.StructFields[name]; !ok {
				s.StructFields[name] = nil
			}
			curStruct = name
			continue
		}
		if m := reExportTypeBase.FindStringSubmatch(line); m != nil {
			if kind := scalarKindOf(m[2]); kind != "" {
				s.ScalarTypes[m[1]] = kind
			}
		}
		if m := reExportType.FindStringSubmatch(line); m != nil {
			s.Types[m[1]] = true
			continue
		}
	}
}

var reVersionDir = regexp.MustCompile(`^v[0-9]+$`)

func (s *XPackageSymbols) Finish() {
	base := s.XPath
	if idx := strings.LastIndex(base, "/"); idx >= 0 {
		base = base[idx+1:]
	}
	if trimmed := reVersionDir.ReplaceAllString(base, ""); trimmed != "" {
		base = trimmed
	}
	if _, ok := s.ModuleCounts[base]; ok {
		s.ModuleName = base
		return
	}
	type cand struct {
		cnt int
		mod string
	}
	var cands []cand
	for mod, cnt := range s.ModuleCounts {
		if mod != "main" {
			cands = append(cands, cand{cnt, mod})
		}
	}
	if len(cands) > 0 {
		sort.Slice(cands, func(i, j int) bool {
			if cands[i].cnt != cands[j].cnt {
				return cands[i].cnt > cands[j].cnt
			}
			return cands[i].mod < cands[j].mod
		})
		s.ModuleName = cands[0].mod
		return
	}
	if len(s.ModuleCounts) > 0 {
		all := make([]cand, 0, len(s.ModuleCounts))
		for mod, cnt := range s.ModuleCounts {
			all = append(all, cand{cnt, mod})
		}
		sort.Slice(all, func(i, j int) bool {
			if all[i].cnt != all[j].cnt {
				return all[i].cnt > all[j].cnt
			}
			return all[i].mod < all[j].mod
		})
		s.ModuleName = all[0].mod
		return
	}
	s.ModuleName = base
}

type Environment struct {
	XRoot         string
	ModulePath    string
	PackageModels map[string]*PackageModel
	xScanCache    map[string]*XPackageSymbols
}

func NewEnvironment(xroot, modulePath string) *Environment {
	if xroot == "" {
		xroot = os.Getenv("XROOT")
	}
	if xroot == "" {
		xroot = "C:/Users/ixion/workspace/x-lang"
	}
	if _, err := os.Stat(xroot); err != nil {
		alt := "/c/Users/ixion/workspace/x-lang"
		if _, err2 := os.Stat(alt); err2 == nil {
			xroot = alt
		}
	}
	return &Environment{
		XRoot:         xroot,
		ModulePath:    modulePath,
		PackageModels: make(map[string]*PackageModel),
		xScanCache:    make(map[string]*XPackageSymbols),
	}
}

// canonicalImportPath derives the import path a package is referenced by.
// A package under a vendor/ subtree uses its canonical path after the last
// "vendor/" segment, matching Go's vendor resolution.
func canonicalImportPath(modPath, relDir, pkgName string) string {
	if relDir == "" {
		if modPath != "" {
			return modPath
		}
		return pkgName
	}
	segs := strings.Split(relDir, "/")
	for i := len(segs) - 1; i >= 0; i-- {
		if segs[i] == "vendor" && i+1 < len(segs) {
			return strings.Join(segs[i+1:], "/")
		}
	}
	if modPath != "" {
		return modPath + "/" + relDir
	}
	return segs[len(segs)-1]
}

func (e *Environment) StdDir(xpath string) string {
	return filepath.Join(e.XRoot, "src", filepath.FromSlash(xpath))
}

func (e *Environment) ScanXPackage(xpath string) *XPackageSymbols {
	if syms, ok := e.xScanCache[xpath]; ok {
		return syms
	}
	d := e.StdDir(xpath)
	syms := NewXPackageSymbols(xpath)
	if st, err := os.Stat(d); err == nil && st.IsDir() {
		entries, err := os.ReadDir(d)
		if err == nil {
			names := make([]string, 0, len(entries))
			for _, ent := range entries {
				n := ent.Name()
				if strings.HasSuffix(n, ".x") && !strings.HasSuffix(n, "_test.x") {
					names = append(names, n)
				}
			}
			sort.Strings(names)
			for _, name := range names {
				p := filepath.Join(d, name)
				st, err := os.Stat(p)
				if err != nil || st.IsDir() {
					continue
				}
				text := readXText(p)
				syms.ScanText(text)
			}
		}
	}
	syms.Finish()
	e.xScanCache[xpath] = syms
	return syms
}

type TypeParam struct {
	GoName string
	Node   *xast.Node
}

func ReceiverBaseType(recvFieldList *xast.Node) (string, bool) {
	if recvFieldList == nil {
		return "", false
	}
	lst := recvFieldList.List("list")
	if len(lst) == 0 {
		return "", false
	}
	f := lst[0]
	return BaseTypeName(f.Node("type")), IsPointerType(f.Node("type"))
}

func IsPointerType(n *xast.Node) bool {
	switch xast.Kind(n) {
	case "StarExpr":
		return true
	case "ParenExpr":
		return IsPointerType(n.Node("x"))
	}
	return false
}

func BaseTypeName(n *xast.Node) string {
	switch xast.Kind(n) {
	case "Ident":
		return n.Str("name")
	case "StarExpr":
		return BaseTypeName(n.Node("x"))
	case "ParenExpr":
		return BaseTypeName(n.Node("x"))
	case "SelectorExpr":
		sel := n.Node("sel")
		if xast.Kind(sel) == "Ident" {
			return sel.Str("name")
		}
		return ""
	case "IndexExpr", "IndexListExpr":
		return BaseTypeName(n.Node("x"))
	}
	return ""
}

func TypeParamsList(specOrDecl *xast.Node) []TypeParam {
	if specOrDecl == nil {
		return nil
	}
	lst := specOrDecl.Node("type_params")
	if lst == nil {
		return nil
	}
	var out []TypeParam
	for _, f := range lst.List("list") {
		names := f.List("names")
		typ := f.Node("type")
		for _, nm := range names {
			out = append(out, TypeParam{GoName: nm.Str("name"), Node: typ})
		}
	}
	return out
}

func iterDecls(astFile *xast.Node) []*xast.Node {
	if astFile == nil {
		return nil
	}
	return astFile.List("decls")
}

func relDirOf(rel string) string {
	rel = strings.ReplaceAll(rel, "\\", "/")
	idx := strings.LastIndex(rel, "/")
	if idx < 0 {
		return ""
	}
	return rel[:idx]
}

type walkFile struct {
	path string
	rel  string
}

func walkSourceFiles(root string) []walkFile {
	var files []walkFile
	var rec func(dir string, parts []string)
	rec = func(dir string, parts []string) {
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		var dirs, names []string
		for _, ent := range entries {
			name := ent.Name()
			if ent.IsDir() {
				if name == ".git" || name == ".hg" || name == ".svn" || name == "node_modules" {
					continue
				}
				dirs = append(dirs, name)
			} else {
				names = append(names, name)
			}
		}
		sort.Strings(dirs)
		sort.Strings(names)
		for _, fn := range names {
			if !strings.HasSuffix(fn, ".go") {
				continue
			}
			rel := fn
			if len(parts) > 0 {
				rel = strings.Join(parts, "/") + "/" + fn
			}
			files = append(files, walkFile{path: filepath.Join(dir, fn), rel: rel})
		}
		for _, d := range dirs {
			rec(filepath.Join(dir, d), append(append([]string{}, parts...), d))
		}
	}
	rec(root, nil)
	return files
}

var reGoModModule = regexp.MustCompile(`\s*module\s+(\S+)`)

// CollectPackageModels parses all non-testdata .go files under srcRoot and
// returns the package models in insertion order.
func CollectPackageModels(srcRoot string, env *Environment) []*PackageModel {
	modPath := env.ModulePath
	if modPath == "" {
		gm := filepath.Join(srcRoot, "go.mod")
		if st, err := os.Stat(gm); err == nil && !st.IsDir() {
			for _, line := range splitLinesPython(ReadTextReplace(gm)) {
				if m := reGoModModule.FindStringSubmatch(line); m != nil {
					modPath = m[1]
					break
				}
			}
			env.ModulePath = modPath
		}
	}
	files := walkSourceFiles(srcRoot)

	models := map[string]*PackageModel{}
	var keyOrder []string

	for _, wf := range files {
		astFile, err := ParseGoFile(wf.path)
		if err != nil {
			fmt.Printf("warning: cannot parse %s: %v\n", wf.path, err)
			continue
		}
		pkgName := "main"
		if nameNode := astFile.Node("name"); nameNode != nil {
			pkgName = nameNode.Str("name")
		}
		relDir := relDirOf(wf.rel)
		key := relDir + "\x00" + pkgName
		pm, ok := models[key]
		if !ok {
			d := srcRoot
			if relDir != "" {
				d = filepath.Join(srcRoot, filepath.FromSlash(relDir))
			}
			pm = NewPackageModel(pkgName, d, modPath)
			models[key] = pm
			keyOrder = append(keyOrder, key)
		}
		source := ReadText(wf.path)
		fm := &FileModel{
			SrcPath:      wf.path,
			RelPath:      wf.rel,
			Ast:          astFile,
			Source:       source,
			Pkg:          pm,
			ImportByName: make(map[string]*ImportSpec),
		}
		pm.Files = append(pm.Files, fm)
	}

	order := make([]*PackageModel, 0, len(keyOrder))
	for _, key := range keyOrder {
		pm := models[key]
		relDir := strings.SplitN(key, "\x00", 2)[0]
		pm.ImportPath = canonicalImportPath(modPath, relDir, pm.Name)
		order = append(order, pm)
	}

	// Register in env by import path: primary package first, not external
	// test package or build-ignored generator main packages.
	priorityKeys := append([]string{}, keyOrder...)
	priority := func(pm *PackageModel) int {
		if pm.Name == "main" || strings.HasSuffix(pm.Name, "_test") {
			return 1
		}
		return 0
	}
	sort.Slice(priorityKeys, func(i, j int) bool {
		pi, pj := priority(models[priorityKeys[i]]), priority(models[priorityKeys[j]])
		if pi != pj {
			return pi < pj
		}
		return priorityKeys[i] < priorityKeys[j]
	})
	for _, key := range priorityKeys {
		pm := models[key]
		ip := pm.ImportPath
		if ip == "" {
			ip = pm.Name
		}
		if _, ok := env.PackageModels[ip]; !ok {
			env.PackageModels[ip] = pm
		}
	}

	for _, pm := range order {
		AnalyzePackage(pm)
	}
	for _, pm := range order {
		for _, fm := range pm.Files {
			ResolveFileImports(fm, env)
		}
	}
	return order
}

func sortDeclNamesFromMap[T any](m map[string]T) []string {
	names := make([]string, 0, len(m))
	for k := range m {
		names = append(names, k)
	}
	sort.Slice(names, func(i, j int) bool {
		ui := naming.FirstRuneIsUpper(names[i])
		uj := naming.FirstRuneIsUpper(names[j])
		if ui != uj {
			return ui
		}
		return names[i] < names[j]
	})
	return names
}

func AnalyzePackage(pm *PackageModel) {
	type typeRaw struct {
		spec *xast.Node
		node *xast.Node
	}
	typesRaw := map[string]typeRaw{}
	funcsRaw := map[string]*xast.Node{}
	varsRaw := map[string]*xast.Node{}
	constsRaw := map[string]*xast.Node{}
	type methodRaw struct {
		base string
		decl *xast.Node
	}
	var methodsRaw []methodRaw

	for _, fm := range pm.Files {
		for _, d := range iterDecls(fm.Ast) {
			dk := xast.Kind(d)
			if dk == "FuncDecl" {
				name := d.Node("name").Str("name")
				if name == "" {
					continue
				}
				recv := d.Node("recv")
				if recv != nil && len(recv.List("list")) > 0 {
					base, _ := ReceiverBaseType(recv)
					if base != "" {
						methodsRaw = append(methodsRaw, methodRaw{base, d})
					}
				} else {
					funcsRaw[name] = d
				}
			} else if dk == "GenDecl" {
				tok := xast.TokStr(d, "tok")
				for _, sp := range d.List("specs") {
					sk := xast.Kind(sp)
					if tok == "type" && sk == "TypeSpec" {
						nm := sp.Node("name").Str("name")
						if nm != "" {
							typesRaw[nm] = typeRaw{sp, sp.Node("type")}
						}
					} else if tok == "var" && sk == "ValueSpec" {
						for _, nmn := range sp.List("names") {
							nm := nmn.Str("name")
							if nm != "" {
								varsRaw[nm] = sp
							}
						}
					} else if tok == "const" && sk == "ValueSpec" {
						for _, nmn := range sp.List("names") {
							nm := nmn.Str("name")
							if nm != "" {
								constsRaw[nm] = sp
							}
						}
					}
				}
			}
		}
	}

	uniq := naming.NewUniqueNames(nil)
	typeOrder := make([]string, 0, len(typesRaw))
	for _, goName := range sortDeclNamesFromMap(typesRaw) {
		xname := uniq.Fresh(naming.SnakeKind("type", goName))
		tr := typesRaw[goName]
		ti := &TypeInfo{
			GoName:     goName,
			XName:      xname,
			Exported:   naming.FirstRuneIsUpper(goName),
			Spec:       tr.spec,
			TypeNode:   tr.node,
			TypeParams: TypeParamsList(tr.spec),
			FieldByGo:  make(map[string]*FieldInfo),
			Methods:    make(map[string]*MethodInfo),
		}
		tk := xast.Kind(tr.node)
		if tk == "StructType" {
			ti.Kind = "struct"
		} else if tk == "InterfaceType" {
			ti.Kind = "interface"
		} else if tr.spec.Int("assign") != 0 {
			ti.Kind = "alias"
		} else {
			ti.Kind = "other"
		}
		pm.Types[goName] = ti
		typeOrder = append(typeOrder, goName)
		pm.Decls[goName] = &DeclInfo{GoName: goName, XName: xname, Exported: ti.Exported, Kind: "type", Spec: tr.spec, TypeNode: tr.node}
	}

	for _, goName := range sortDeclNamesFromMap(funcsRaw) {
		xname := uniq.Fresh(naming.SnakeKind("func", goName))
		d := funcsRaw[goName]
		pm.Decls[goName] = &DeclInfo{GoName: goName, XName: xname, Exported: naming.FirstRuneIsUpper(goName), Kind: "func", Node: d}
	}
	for _, goName := range sortDeclNamesFromMap(varsRaw) {
		xname := uniq.Fresh(naming.SnakeKind("var", goName))
		sp := varsRaw[goName]
		pm.Decls[goName] = &DeclInfo{GoName: goName, XName: xname, Exported: naming.FirstRuneIsUpper(goName), Kind: "var", Spec: sp, TypeNode: sp.Node("type")}
	}
	for _, goName := range sortDeclNamesFromMap(constsRaw) {
		xname := uniq.Fresh(naming.SnakeKind("const", goName))
		sp := constsRaw[goName]
		pm.Decls[goName] = &DeclInfo{GoName: goName, XName: xname, Exported: naming.FirstRuneIsUpper(goName), Kind: "const", Spec: sp, TypeNode: sp.Node("type")}
	}

	for _, mr := range methodsRaw {
		ti := pm.Types[mr.base]
		if ti == nil {
			continue
		}
		mname := mr.decl.Node("name").Str("name")
		if mname == "" {
			continue
		}
		recvList := mr.decl.Node("recv").List("list")
		ptr := false
		if len(recvList) > 0 {
			ptr = IsPointerType(recvList[0].Node("type"))
		}
		mi := &MethodInfo{GoName: mname, XName: "", TypeNode: nil, FuncDecl: mr.decl, RecvPtr: ptr, ReceiverGoType: mr.base}
		ti.Methods[mname] = mi
		ti.MethodList = append(ti.MethodList, mi)
	}

	for _, tn := range typeOrder {
		ti := pm.Types[tn]
		muniq := naming.NewUniqueNames(nil)
		sortedMethods := append([]*MethodInfo{}, ti.MethodList...)
		sort.Slice(sortedMethods, func(i, j int) bool {
			ui := naming.FirstRuneIsUpper(sortedMethods[i].GoName)
			uj := naming.FirstRuneIsUpper(sortedMethods[j].GoName)
			if ui != uj {
				return ui
			}
			return sortedMethods[i].GoName < sortedMethods[j].GoName
		})
		for _, m := range sortedMethods {
			m.XName = muniq.Fresh(naming.SnakeKind("method", m.GoName))
			ft := m.FuncDecl.Node("type")
			if ft != nil {
				res := ft.Node("results")
				if res != nil {
					rl := res.List("list")
					if len(rl) == 1 {
						m.TypeNode = rl[0].Node("type")
					}
				}
			}
		}

		if ti.Kind == "struct" {
			var fields []*xast.Node
			if tnode := ti.TypeNode; tnode != nil {
				if fl := tnode.Node("fields"); fl != nil {
					fields = fl.List("list")
				}
			}
			type exp struct {
				goName   string
				typ      *xast.Node
				tag      string
				exported bool
				embedded bool
				base     string
			}
			var expand []exp
			for _, f := range fields {
				names := f.List("names")
				typ := f.Node("type")
				tagNode := f.Node("tag")
				tag := ""
				if tagNode != nil {
					tag = tagNode.Str("value")
				}
				if len(names) == 0 {
					base := BaseTypeName(typ)
					if base == "" {
						base = "_embedded"
					}
					exported := naming.FirstRuneIsUpper(base)
					expand = append(expand, exp{goName: base, typ: typ, tag: tag, exported: exported, embedded: true, base: base})
				} else {
					for _, nm := range names {
						goName := nm.Str("name")
						expand = append(expand, exp{goName: goName, typ: typ, tag: tag, exported: naming.FirstRuneIsUpper(goName), embedded: false, base: goName})
					}
				}
			}
			methodNames := map[string]bool{}
			for _, m := range ti.MethodList {
				methodNames[m.XName] = true
			}
			funiq := naming.NewUniqueNames(methodNames)
			for _, e := range expand {
				goName := e.goName
				var xname string
				if e.embedded {
					desired := naming.Pascal(e.base)
					if funiq.Used[desired] {
						xname = funiq.Fresh(desired)
					} else {
						xname = desired
					}
					funiq.Reserve(xname)
				} else {
					desired := naming.SnakeKind("field", goName)
					if methodNames[desired] {
						desired = desired + "_field"
						pm.CollisionFields[naming.Snake(goName)] = true
					}
					xname = funiq.Fresh(desired)
				}
				fi := &FieldInfo{
					GoName:       goName,
					XName:        xname,
					TypeNode:     e.typ,
					Embedded:     e.embedded,
					Tag:          e.tag,
					Exported:     e.exported,
					GoFieldNames: []string{goName},
				}
				ti.Fields = append(ti.Fields, fi)
				ti.FieldByGo[goName] = fi
			}
		} else if ti.Kind == "interface" {
			var methods []*xast.Node
			if tnode := ti.TypeNode; tnode != nil {
				if mf := tnode.Node("methods"); mf != nil {
					methods = mf.List("list")
				}
			}
			imuniq := naming.NewUniqueNames(nil)
			for _, f := range methods {
				names := f.List("names")
				typ := f.Node("type")
				if len(names) == 0 {
					base := BaseTypeName(typ)
					if base == "" {
						base = "_"
					}
					fi := &FieldInfo{
						GoName:   base,
						XName:    "",
						TypeNode: typ,
						Embedded: true,
						Exported: naming.FirstRuneIsUpper(base),
					}
					ti.Fields = append(ti.Fields, fi)
					ti.FieldByGo[base] = fi
					continue
				}
				for _, nm := range names {
					goName := nm.Str("name")
					xname := imuniq.Fresh(naming.SnakeKind("method", goName))
					mi := &MethodInfo{GoName: goName, XName: xname, TypeNode: nil, FuncDecl: nil}
					ft := typ
					if xast.Kind(ft) == "FuncType" {
						res := ft.Node("results")
						if res != nil {
							rl := res.List("list")
							if len(rl) == 1 {
								mi.TypeNode = rl[0].Node("type")
							}
						}
					}
					ti.Methods[goName] = mi
					ti.MethodList = append(ti.MethodList, mi)
					fi := &FieldInfo{
						GoName:   goName,
						XName:    xname,
						TypeNode: typ,
						Exported: naming.FirstRuneIsUpper(goName),
					}
					ti.Fields = append(ti.Fields, fi)
					ti.FieldByGo[goName] = fi
				}
			}
		}
	}

	pm.ReservedNames = make(map[string]bool, len(uniq.Used))
	for k, v := range uniq.Used {
		pm.ReservedNames[k] = v
	}
}

func ResolveFileImports(fm *FileModel, env *Environment) {
	pkg := fm.Pkg
	modulePath := env.ModulePath
	if modulePath == "" {
		modulePath = pkg.ModulePath
	}
	for _, d := range iterDecls(fm.Ast) {
		if xast.Kind(d) != "GenDecl" || xast.TokStr(d, "tok") != "import" {
			continue
		}
		for _, sp := range d.List("specs") {
			if xast.Kind(sp) != "ImportSpec" {
				continue
			}
			pnode := sp.Node("path")
			orig := GoUnquote(pnode.StrDefault("value", `""`))
			xpath := RewriteImportPath(orig, modulePath)
			aliasNode := sp.Node("name")
			alias := ""
			hasAlias := false
			if xast.Kind(aliasNode) == "Ident" {
				alias = aliasNode.Str("name")
				hasAlias = true
			}
			xtext := XImportText(xpath)
			blank := alias == "_"
			dot := alias == "."
			localPkg := env.PackageModels[orig]
			var xsyms *XPackageSymbols
			if localPkg == nil && !blank {
				scanPath := orig
				if strings.HasPrefix(scanPath, "go/") {
					scanPath = "x/" + scanPath[3:]
				}
				xsyms = env.ScanXPackage(scanPath)
			}
			var declared string
			if localPkg != nil {
				declared = localPkg.Name
			} else if xsyms != nil && xsyms.ModuleName != "" {
				declared = xsyms.ModuleName
			} else {
				declared = naming.ModuleAlias(orig)
				if strings.HasPrefix(declared, "go_") && strings.HasPrefix(orig, "go/") {
					declared = declared[3:]
				}
			}
			var binding string
			var xalias string
			hasXalias := false
			if hasAlias && alias != "" && !blank && !dot {
				binding = alias
				xalias = naming.SafeIdent(naming.Snake(alias))
				hasXalias = true
			} else {
				binding = declared
				if dot {
					xalias = "."
					hasXalias = true
				} else if blank {
					xalias = "_"
					hasXalias = true
				}
			}
			imp := &ImportSpec{
				Alias:     alias,
				HasAlias:  hasAlias,
				Path:      orig,
				XPath:     xpath,
				XText:     xtext,
				Binding:   binding,
				XAlias:    xalias,
				HasXAlias: hasXalias,
				Pkg:       localPkg,
				XSyms:     xsyms,
				Dot:       dot,
				Blank:     blank,
			}
			fm.Imports = append(fm.Imports, imp)
			if !blank && !dot {
				fm.ImportByName[binding] = imp
			}
			if dot {
				fm.DotImports = append(fm.DotImports, imp)
			}
			pkg.ImportsUsed[binding] = imp
		}
	}
}

// splitLinesPython approximates Python str.splitlines() for normalized text.
func splitLinesPython(s string) []string {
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
