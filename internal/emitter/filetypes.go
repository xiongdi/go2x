package emitter

import (
	"go2x/internal/naming"
	"go2x/internal/packages"
	"go2x/internal/xast"
)

// initFileTypes builds type metadata for declarations that appear in the
// current file. Go packages often contain same-named declarations behind
// platform-specific build tags (for example runtime's defs_windows_amd64.go
// and defs_windows_arm64.go both declare Context). The package-wide model
// can only keep one of them, so emission of a file resolves types it declares
// through these file-local definitions.
func (e *Emitter) initFileTypes() {
	if e.Fm == nil || e.Fm.Ast == nil || e.Pkg == nil {
		return
	}
	e.fileTypes = map[string]*packages.TypeInfo{}
	for _, d := range e.Fm.Ast.List("decls") {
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
			tnode := sp.Node("type")
			var ti *packages.TypeInfo
			if base := e.Pkg.Types[goName]; base != nil {
				cp := *base
				ti = &cp
			} else {
				ti = &packages.TypeInfo{
					GoName:   goName,
					XName:    naming.SnakeKind("type", goName),
					Exported: naming.FirstRuneIsUpper(goName),
					Owner:    e.Pkg,
				}
			}
			ti.Spec = sp
			ti.TypeNode = tnode
			if tps := packages.TypeParamsList(sp); len(tps) > 0 {
				ti.TypeParams = tps
			}
			if ti.FieldByGo == nil {
				ti.FieldByGo = map[string]*packages.FieldInfo{}
			}
			if ti.Methods == nil {
				ti.Methods = map[string]*packages.MethodInfo{}
			}
			if sp.Int("assign") != 0 {
				ti.Kind = "alias"
				e.fileTypes[goName] = ti
				continue
			}
			switch xast.Kind(tnode) {
			case "StructType":
				ti.Kind = "struct"
				ti.Fields = nil
				ti.FieldByGo = map[string]*packages.FieldInfo{}
				var fields []*xast.Node
				if fl := tnode.Node("fields"); fl != nil {
					fields = fl.List("list")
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
						base := packages.BaseTypeName(typ)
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
				fieldGoNames := map[string]bool{}
				for _, ex := range expand {
					if !ex.embedded {
						fieldGoNames[ex.goName] = true
					}
				}
				for _, m := range ti.MethodList {
					if m != nil && fieldGoNames[m.GoName] {
						continue
					}
					methodNames[m.XName] = true
				}
				for name := range ti.ReservedFieldMethods {
					methodNames[name] = true
				}
				funiq := naming.NewUniqueNames(methodNames)
				for _, ex := range expand {
					var xname string
					if ex.embedded {
						desired := naming.Pascal(ex.base)
						if sub := e.Pkg.Types[ex.base]; sub != nil && sub.XName != "" {
							desired = sub.XName
						} else if _, builtin := naming.BuiltinTypeMap[ex.base]; builtin {
							desired = ex.base
							if ex.base == "error" {
								desired = "Error"
							}
						}
						if funiq.Used[desired] {
							xname = funiq.Fresh(desired)
						} else {
							xname = desired
						}
						funiq.Reserve(xname)
					} else {
						desired := naming.SnakeKind("field", ex.goName)
						if methodNames[desired] {
							desired = desired + "_field"
						}
						xname = funiq.Fresh(desired)
					}
					fi := &packages.FieldInfo{
						GoName:       ex.goName,
						XName:        xname,
						TypeNode:     ex.typ,
						Embedded:     ex.embedded,
						Tag:          ex.tag,
						Exported:     ex.exported,
						GoFieldNames: []string{ex.goName},
						Owner:        e.Pkg,
					}
					ti.Fields = append(ti.Fields, fi)
					ti.FieldByGo[ex.goName] = fi
				}
				packages.ResolveTypeEmbeddedMethodCollisions(e.Pkg, ti)
			case "InterfaceType":
				ti.Kind = "interface"
				// Method XNames come from the package-wide analysis; field
				// list can stay from base.
			default:
				ti.Kind = "other"
			}
			e.fileTypes[goName] = ti
		}
	}
}

func (e *Emitter) lookupPkgType(name string) *packages.TypeInfo {
	if e == nil {
		return nil
	}
	if e.fileTypes != nil {
		if ti := e.fileTypes[name]; ti != nil {
			return ti
		}
	}
	if e.Pkg != nil {
		return e.Pkg.Types[name]
	}
	return nil
}
