package packages

import (
	"regexp"
	"strings"

	"go2x/internal/naming"
	"go2x/internal/xast"
)

var asmIdentRE = regexp.MustCompile(`[A-Za-z_][A-Za-z0-9_]*`)

// AssemblyTranslator rewrites Go assembly files (.s) to the symbol names used
// by translated X packages. X keeps original Go symbols for functions and
// variables through linkname directives, but struct field offsets and
// package-level constants use the emitted X names.
type AssemblyTranslator struct {
	infos map[*PackageModel]*asmPackageInfo
}

// NewAssemblyTranslator creates an assembly translator with an internal
// per-package cache.
func NewAssemblyTranslator() *AssemblyTranslator {
	return &AssemblyTranslator{infos: make(map[*PackageModel]*asmPackageInfo)}
}

type asmPackageInfo struct {
	typeXNames map[string]string
	fields     map[string]map[string]string
	consts     map[string]string
}

// Translate rewrites one assembly source text using the package model pm.
func (t *AssemblyTranslator) Translate(src string, pm *PackageModel) string {
	if src == "" {
		return src
	}
	var out string
	if pm == nil {
		out = src
	} else {
		info := t.infos[pm]
		if info == nil {
			info = buildAsmPackageInfo(pm)
			t.infos[pm] = info
		}
		out = asmIdentRE.ReplaceAllStringFunc(src, info.mapToken)
	}
	// cgo -> cx is a file-wide source rename in X, including comments and
	// include paths. Apply it after model lookup so model fields still match
	// their original Go names.
	return naming.ReplaceCgoIdent(out)
}

func buildAsmPackageInfo(pm *PackageModel) *asmPackageInfo {
	info := &asmPackageInfo{
		typeXNames: make(map[string]string, len(pm.Types)),
		fields:     make(map[string]map[string]string),
		consts:     make(map[string]string),
	}
	for goName, ti := range pm.Types {
		if ti != nil && ti.XName != "" {
			info.typeXNames[goName] = ti.XName
		}
		fields := info.fields[goName]
		if fields == nil {
			fields = make(map[string]string)
			info.fields[goName] = fields
		}
		for fname, fi := range ti.FieldByGo {
			if fi != nil && fi.XName != "" {
				fields[fname] = fi.XName
			}
		}
	}
	for goName, d := range pm.Decls {
		if d != nil && d.Kind == "const" && d.XName != "" {
			info.consts[goName] = d.XName
		}
	}
	// Platform-specific build-tag files often declare the same struct with
	// different field sets. The package model keeps only one declaration, so
	// scan every file and union the field names of all variants.
	for _, fm := range pm.Files {
		if fm == nil || fm.Ast == nil {
			continue
		}
		for _, d := range iterDecls(fm.Ast) {
			if xast.Kind(d) != "GenDecl" || xast.TokStr(d, "tok") != "type" {
				continue
			}
			for _, sp := range d.List("specs") {
				if xast.Kind(sp) != "TypeSpec" {
					continue
				}
				goName := sp.Node("name").Str("name")
				if goName == "" || goName == "_" {
					continue
				}
				ti := pm.Types[goName]
				if ti == nil || ti.Kind != "struct" {
					continue
				}
				tnode := sp.Node("type")
				if xast.Kind(tnode) != "StructType" {
					continue
				}
				fields := info.fields[goName]
				if fields == nil {
					fields = make(map[string]string)
					info.fields[goName] = fields
				}
				methodNames := map[string]bool{}
				for _, m := range ti.MethodList {
					methodNames[m.XName] = true
				}
				funiq := naming.NewUniqueNames(methodNames)
				var fl []*xast.Node
				if fnode := tnode.Node("fields"); fnode != nil {
					fl = fnode.List("list")
				}
				for _, f := range fl {
					names := f.List("names")
					typ := f.Node("type")
					if len(names) == 0 {
						base := BaseTypeName(typ)
						if base == "" {
							base = "_embedded"
						}
						desired := naming.Pascal(base)
						if sub := pm.Types[base]; sub != nil && sub.XName != "" {
							desired = sub.XName
						} else if _, builtin := naming.BuiltinTypeMap[base]; builtin {
							desired = base
							if base == "error" {
								desired = "Error"
							}
						}
						var xname string
						if funiq.Used[desired] {
							xname = funiq.Fresh(desired)
						} else {
							xname = desired
						}
						funiq.Reserve(xname)
						if _, exists := fields[base]; !exists {
							fields[base] = xname
						}
						continue
					}
					for _, nm := range names {
						goField := nm.Str("name")
						desired := naming.SnakeKind("field", goField)
						if methodNames[desired] {
							desired = desired + "_field"
						}
						xname := funiq.Fresh(desired)
						if _, exists := fields[goField]; !exists {
							fields[goField] = xname
						}
					}
				}
			}
		}
	}
	return info
}

func (info *asmPackageInfo) mapToken(tok string) string {
	if strings.HasPrefix(tok, "const_") {
		if x, ok := info.consts[tok[len("const_"):]]; ok {
			return "const_" + x
		}
	}
	if strings.HasSuffix(tok, "__size") {
		if x, ok := info.typeXNames[tok[:len(tok)-len("__size")]]; ok {
			return x + "__size"
		}
	}
	if strings.IndexByte(tok, '_') >= 0 {
		for i := 1; i+1 < len(tok); i++ {
			if tok[i] != '_' {
				continue
			}
			tname := tok[:i]
			tx, ok := info.typeXNames[tname]
			if !ok {
				continue
			}
			fields := info.fields[tname]
			if fields == nil {
				continue
			}
			if fx, ok := fields[tok[i+1:]]; ok {
				return tx + "_" + fx
			}
		}
	}
	return tok
}
