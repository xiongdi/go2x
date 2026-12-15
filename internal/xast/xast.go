// Package xast parses Go source with the standard library parser and exposes
// a JSON-compatible node tree matching the schema consumed by the translator.
package xast

import (
	"encoding/json"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"sort"
	"strconv"
	"strings"
)

// Node is a generic syntax tree node backed by a field map. The map keys and
// value shapes mirror the X parser AST JSON schema used by the original
// translator.
type Node struct {
	M map[string]any
}

func New(m map[string]any) *Node { return &Node{M: m} }

func (n *Node) Get(k string) any {
	if n == nil {
		return nil
	}
	return n.M[k]
}

func (n *Node) Has(k string) bool {
	if n == nil {
		return false
	}
	_, ok := n.M[k]
	return ok
}

func (n *Node) Node(k string) *Node {
	if n == nil {
		return nil
	}
	v, _ := n.M[k].(*Node)
	return v
}

func (n *Node) List(k string) []*Node {
	if n == nil {
		return nil
	}
	v, _ := n.M[k].([]*Node)
	return v
}

func (n *Node) Str(k string) string {
	if n == nil {
		return ""
	}
	s, _ := n.M[k].(string)
	return s
}

func (n *Node) StrDefault(k, def string) string {
	if n == nil {
		return def
	}
	v, ok := n.M[k]
	if !ok || v == nil {
		return def
	}
	s, ok := v.(string)
	if !ok {
		return def
	}
	return s
}

func (n *Node) Int(k string) int {
	if n == nil {
		return 0
	}
	switch v := n.M[k].(type) {
	case int:
		return v
	case int64:
		return int(v)
	case float64:
		return int(v)
	}
	return 0
}

func (n *Node) Bool(k string) bool {
	if n == nil {
		return false
	}
	b, _ := n.M[k].(bool)
	return b
}

func (n *Node) MarshalJSON() ([]byte, error) {
	if n == nil {
		return []byte("null"), nil
	}
	return json.Marshal(n.M)
}

// ParseFile reads and parses a Go source file, returning the X-schema AST.
func ParseFile(path string) (*Node, error) {
	src, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, path, src, parser.ParseComments|parser.SkipObjectResolution)
	if err != nil {
		return nil, err
	}
	return convNode(f), nil
}

func convList[T ast.Node](xs []T) []*Node {
	if len(xs) == 0 {
		return nil
	}
	out := make([]*Node, len(xs))
	for i, x := range xs {
		out[i] = convNode(x)
	}
	return out
}

func pos(p token.Pos) int { return int(p) }

func convNode(n ast.Node) *Node {
	if n == nil {
		return nil
	}
	switch x := n.(type) {
	case *ast.CommentGroup:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"list": convList(x.List),
		})
	case *ast.Comment:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"slash": pos(x.Slash),
			"text":  x.Text,
		})
	case *ast.Field:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":     convNode(x.Doc),
			"names":   convList(x.Names),
			"type":    convNode(x.Type),
			"tag":     convNode(x.Tag),
			"comment": convNode(x.Comment),
		})
	case *ast.FieldList:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"opening": pos(x.Opening),
			"list":    convList(x.List),
			"closing": pos(x.Closing),
		})
	case *ast.BadExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{"from": pos(x.From), "to": pos(x.To)})
	case *ast.Ident:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"name_pos": pos(x.NamePos),
			"name":     x.Name,
			"obj":      nil,
		})
	case *ast.Ellipsis:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"ellipsis": pos(x.Ellipsis),
			"elt":      convNode(x.Elt),
		})
	case *ast.BasicLit:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"value_pos": pos(x.ValuePos),
			"value_end": pos(x.ValueEnd),
			"kind":      int(x.Kind),
			"value":     x.Value,
		})
	case *ast.FuncLit:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"type": convNode(x.Type),
			"body": convNode(x.Body),
		})
	case *ast.CompositeLit:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"type":       convNode(x.Type),
			"lbrace":     pos(x.Lbrace),
			"elts":       convList(x.Elts),
			"rbrace":     pos(x.Rbrace),
			"incomplete": x.Incomplete,
		})
	case *ast.ParenExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"lparen": pos(x.Lparen),
			"x":      convNode(x.X),
			"rparen": pos(x.Rparen),
		})
	case *ast.SelectorExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":   convNode(x.X),
			"sel": convNode(x.Sel),
		})
	case *ast.IndexExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":      convNode(x.X),
			"lbrack": pos(x.Lbrack),
			"index":  convNode(x.Index),
			"rbrack": pos(x.Rbrack),
		})
	case *ast.IndexListExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":       convNode(x.X),
			"lbrack":  pos(x.Lbrack),
			"indices": convList(x.Indices),
			"rbrack":  pos(x.Rbrack),
		})
	case *ast.SliceExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":      convNode(x.X),
			"lbrack": pos(x.Lbrack),
			"low":    convNode(x.Low),
			"high":   convNode(x.High),
			"max":    convNode(x.Max),
			"slice3": x.Slice3,
			"rbrack": pos(x.Rbrack),
		})
	case *ast.TypeAssertExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":      convNode(x.X),
			"lparen": pos(x.Lparen),
			"type":   convNode(x.Type),
			"rparen": pos(x.Rparen),
		})
	case *ast.CallExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"fun":      convNode(x.Fun),
			"lparen":   pos(x.Lparen),
			"args":     convList(x.Args),
			"ellipsis": pos(x.Ellipsis),
			"rparen":   pos(x.Rparen),
		})
	case *ast.StarExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"star": pos(x.Star),
			"x":    convNode(x.X),
		})
	case *ast.UnaryExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"op_pos": pos(x.OpPos),
			"op":     int(x.Op),
			"x":      convNode(x.X),
		})
	case *ast.BinaryExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":      convNode(x.X),
			"op_pos": pos(x.OpPos),
			"op":     int(x.Op),
			"y":      convNode(x.Y),
		})
	case *ast.KeyValueExpr:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"key":   convNode(x.Key),
			"colon": pos(x.Colon),
			"value": convNode(x.Value),
		})
	case *ast.ArrayType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"lbrack": pos(x.Lbrack),
			"len":    convNode(x.Len),
			"elt":    convNode(x.Elt),
		})
	case *ast.StructType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"struct":     pos(x.Struct),
			"fields":     convNode(x.Fields),
			"incomplete": x.Incomplete,
		})
	case *ast.FuncType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"func":        pos(x.Func),
			"type_params": convNode(x.TypeParams),
			"params":      convNode(x.Params),
			"results":     convNode(x.Results),
		})
	case *ast.InterfaceType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"interface":  pos(x.Interface),
			"methods":    convNode(x.Methods),
			"incomplete": x.Incomplete,
		})
	case *ast.MapType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"map":   pos(x.Map),
			"key":   convNode(x.Key),
			"value": convNode(x.Value),
		})
	case *ast.ChanType:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"begin": pos(x.Begin),
			"arrow": pos(x.Arrow),
			"dir":   int(x.Dir),
			"value": convNode(x.Value),
		})
	case *ast.BadStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{"from": pos(x.From), "to": pos(x.To)})
	case *ast.DeclStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{"decl": convNode(x.Decl)})
	case *ast.EmptyStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"semicolon": pos(x.Semicolon),
			"implicit":  x.Implicit,
		})
	case *ast.LabeledStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"label": convNode(x.Label),
			"colon": pos(x.Colon),
			"stmt":  convNode(x.Stmt),
		})
	case *ast.ExprStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{"x": convNode(x.X)})
	case *ast.SendStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"chan":  convNode(x.Chan),
			"arrow": pos(x.Arrow),
			"value": convNode(x.Value),
		})
	case *ast.IncDecStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"x":       convNode(x.X),
			"tok_pos": pos(x.TokPos),
			"tok":     int(x.Tok),
		})
	case *ast.AssignStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"lhs":     convList(x.Lhs),
			"tok_pos": pos(x.TokPos),
			"tok":     int(x.Tok),
			"rhs":     convList(x.Rhs),
		})
	case *ast.GoStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"go":   pos(x.Go),
			"call": convNode(x.Call),
		})
	case *ast.DeferStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"defer": pos(x.Defer),
			"call":  convNode(x.Call),
		})
	case *ast.ReturnStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"return":  pos(x.Return),
			"results": convList(x.Results),
		})
	case *ast.BranchStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"tok_pos": pos(x.TokPos),
			"tok":     int(x.Tok),
			"label":   convNode(x.Label),
		})
	case *ast.BlockStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"lbrace": pos(x.Lbrace),
			"list":   convList(x.List),
			"rbrace": pos(x.Rbrace),
		})
	case *ast.IfStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"if":   pos(x.If),
			"init": convNode(x.Init),
			"cond": convNode(x.Cond),
			"body": convNode(x.Body),
			"else": convNode(x.Else),
		})
	case *ast.CaseClause:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"case":  pos(x.Case),
			"list":  convList(x.List),
			"colon": pos(x.Colon),
			"body":  convList(x.Body),
		})
	case *ast.SwitchStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"switch": pos(x.Switch),
			"init":   convNode(x.Init),
			"tag":    convNode(x.Tag),
			"body":   convNode(x.Body),
		})
	case *ast.TypeSwitchStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"switch": pos(x.Switch),
			"init":   convNode(x.Init),
			"assign": convNode(x.Assign),
			"body":   convNode(x.Body),
		})
	case *ast.CommClause:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"case":  pos(x.Case),
			"comm":  convNode(x.Comm),
			"colon": pos(x.Colon),
			"body":  convList(x.Body),
		})
	case *ast.SelectStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"select": pos(x.Select),
			"body":   convNode(x.Body),
		})
	case *ast.ForStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"for":  pos(x.For),
			"init": convNode(x.Init),
			"cond": convNode(x.Cond),
			"post": convNode(x.Post),
			"body": convNode(x.Body),
		})
	case *ast.RangeStmt:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"for":     pos(x.For),
			"key":     convNode(x.Key),
			"value":   convNode(x.Value),
			"tok_pos": pos(x.TokPos),
			"tok":     int(x.Tok),
			"range":   pos(x.Range),
			"x":       convNode(x.X),
			"body":    convNode(x.Body),
		})
	case *ast.ImportSpec:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":     convNode(x.Doc),
			"name":    convNode(x.Name),
			"path":    convNode(x.Path),
			"comment": convNode(x.Comment),
			"end_pos": pos(x.EndPos),
		})
	case *ast.ValueSpec:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":     convNode(x.Doc),
			"names":   convList(x.Names),
			"type":    convNode(x.Type),
			"values":  convList(x.Values),
			"comment": convNode(x.Comment),
		})
	case *ast.TypeSpec:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":         convNode(x.Doc),
			"name":        convNode(x.Name),
			"type_params": convNode(x.TypeParams),
			"assign":      pos(x.Assign),
			"type":        convNode(x.Type),
			"comment":     convNode(x.Comment),
		})
	case *ast.BadDecl:
		if x == nil {
			return nil
		}
		return New(map[string]any{"from": pos(x.From), "to": pos(x.To)})
	case *ast.GenDecl:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":     convNode(x.Doc),
			"tok_pos": pos(x.TokPos),
			"tok":     int(x.Tok),
			"lparen":  pos(x.Lparen),
			"specs":   convList(x.Specs),
			"rparen":  pos(x.Rparen),
		})
	case *ast.FuncDecl:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":  convNode(x.Doc),
			"recv": convNode(x.Recv),
			"name": convNode(x.Name),
			"type": convNode(x.Type),
			"body": convNode(x.Body),
		})
	case *ast.File:
		if x == nil {
			return nil
		}
		return New(map[string]any{
			"doc":        convNode(x.Doc),
			"package":    pos(x.Package),
			"name":       convNode(x.Name),
			"decls":      convList(x.Decls),
			"file_start": pos(x.FileStart),
			"file_end":   pos(x.FileEnd),
			"scope":      nil,
			"imports":    convList(x.Imports),
			"unresolved": nil,
			"comments":   convList(x.Comments),
			"go_version": x.GoVersion,
		})
	default:
		panic(fmt.Sprintf("xast: unsupported AST node %T", n))
	}
}

// AST JSON helpers mirroring astnodes.py.

// Tok maps Go/X token numeric values to their symbolic names.
var Tok = map[int]string{
	1: "EOF", 2: "COMMENT", 4: "IDENT", 5: "INT", 6: "FLOAT", 7: "IMAG",
	8: "CHAR", 9: "STRING", 12: "+", 13: "-", 14: "*", 15: "/", 16: "%",
	17: "&", 18: "|", 19: "^", 20: "<<", 21: ">>", 22: "&^",
	23: "+=", 24: "-=", 25: "*=", 26: "/=", 27: "%=", 28: "&=",
	29: "|=", 30: "^=", 31: "<<=", 32: ">>=", 33: "&^=",
	34: "&&", 35: "||", 36: "<-", 37: "++", 38: "--", 39: "==",
	40: "<", 41: ">", 42: "=", 43: "!", 44: "!=", 45: "<=", 46: ">=",
	47: ":=", 48: "...", 49: "(", 50: "[", 51: "{", 52: ",", 53: ".",
	54: ")", 55: "]", 56: "}", 57: ";", 58: ":",
	61: "break", 62: "case", 63: "chan", 64: "const", 65: "continue",
	66: "default", 67: "defer", 68: "else", 69: "fallthrough", 70: "for",
	71: "func", 72: "go", 73: "goto", 74: "if", 75: "import",
	76: "interface", 77: "map", 78: "package", 79: "range", 80: "return",
	81: "select", 82: "struct", 83: "switch", 84: "type", 85: "var",
	88: "~",
}

// Kind classifies a node by its field signature, matching astnodes.kind.
func Kind(n *Node) string {
	if n == nil {
		return "Nil"
	}
	k := n.M
	has := func(key string) bool { _, ok := k[key]; return ok }
	if has("name_pos") && has("name") {
		return "Ident"
	}
	if has("value_pos") && has("value") && has("kind") {
		return "BasicLit"
	}
	if has("path") && has("end_pos") {
		return "ImportSpec"
	}
	if has("values") && has("names") {
		return "ValueSpec"
	}
	if has("type_params") && has("assign") {
		return "TypeSpec"
	}
	if has("specs") && has("tok") {
		return "GenDecl"
	}
	if has("recv") && has("type") && has("name") {
		return "FuncDecl"
	}
	if has("file_start") && has("decls") {
		return "File"
	}
	if has("names") && has("type") && has("tag") {
		return "Field"
	}
	if has("opening") && has("closing") && has("list") {
		return "FieldList"
	}
	if has("elt") && has("ellipsis") {
		return "Ellipsis"
	}
	if has("type") && has("body") && !has("lparen") {
		return "FuncLit"
	}
	if has("lbrace") && has("elts") {
		return "CompositeLit"
	}
	if has("lparen") && has("rparen") && has("x") && has("type") {
		return "TypeAssertExpr"
	}
	if has("lparen") && has("rparen") && has("x") {
		return "ParenExpr"
	}
	if has("sel") && has("x") {
		return "SelectorExpr"
	}
	if has("lbrack") && has("rbrack") && has("indices") {
		return "IndexListExpr"
	}
	if has("lbrack") && has("rbrack") && has("slice3") {
		return "SliceExpr"
	}
	if has("lbrack") && has("rbrack") && has("index") {
		return "IndexExpr"
	}
	if has("fun") && has("args") {
		return "CallExpr"
	}
	if has("star") && has("x") {
		return "StarExpr"
	}
	if has("op_pos") && has("op") && has("x") && !has("y") {
		return "UnaryExpr"
	}
	if has("op_pos") && has("op") && has("x") && has("y") {
		return "BinaryExpr"
	}
	if has("key") && has("colon") && has("value") {
		return "KeyValueExpr"
	}
	if has("lbrack") && has("elt") && has("len") {
		return "ArrayType"
	}
	if has("struct") && has("fields") {
		return "StructType"
	}
	if has("func") && has("params") {
		return "FuncType"
	}
	if has("interface") && has("methods") {
		return "InterfaceType"
	}
	if has("map") && has("key") && has("value") {
		return "MapType"
	}
	if has("begin") && has("arrow") && has("dir") && has("value") {
		return "ChanType"
	}
	if has("lbrace") && has("list") {
		return "BlockStmt"
	}
	if has("if") && has("cond") && has("body") {
		return "IfStmt"
	}
	if has("for") && has("init") && has("post") {
		return "ForStmt"
	}
	if has("for") && has("key") && has("range") && has("x") {
		return "RangeStmt"
	}
	if has("lhs") && has("tok") && has("rhs") {
		return "AssignStmt"
	}
	if has("return") && has("results") {
		return "ReturnStmt"
	}
	if has("tok") && has("label") && has("tok_pos") {
		return "BranchStmt"
	}
	if has("switch") && has("tag") && has("body") {
		return "SwitchStmt"
	}
	if has("switch") && has("assign") && has("body") {
		return "TypeSwitchStmt"
	}
	if has("case") && has("list") && has("body") {
		return "CaseClause"
	}
	if has("case") && has("comm") && has("body") {
		return "CommClause"
	}
	if has("select") && has("body") {
		return "SelectStmt"
	}
	if has("defer") && has("call") {
		return "DeferStmt"
	}
	if has("go") && has("call") {
		return "GoStmt"
	}
	if has("chan") && has("arrow") && has("value") {
		return "SendStmt"
	}
	if has("x") && has("tok") && has("tok_pos") {
		return "IncDecStmt"
	}
	if has("x") && len(k) == 1 {
		return "ExprStmt"
	}
	if has("label") && has("colon") && has("stmt") {
		return "LabeledStmt"
	}
	if has("decl") {
		return "DeclStmt"
	}
	if has("semicolon") && has("implicit") {
		return "EmptyStmt"
	}
	keys := make([]string, 0, len(k))
	for key := range k {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return "Unknown:" + strings.Join(keys, ",")
}

// TokStr returns the symbolic token name for n[field], matching tokstr().
func TokStr(n *Node, field string) string {
	if n == nil {
		return "None"
	}
	v, ok := n.M[field]
	if !ok || v == nil {
		return "None"
	}
	switch t := v.(type) {
	case int:
		if s, ok := Tok[t]; ok {
			return s
		}
		return strconv.Itoa(t)
	case int64:
		i := int(t)
		if s, ok := Tok[i]; ok {
			return s
		}
		return strconv.Itoa(i)
	default:
		return fmt.Sprint(v)
	}
}

func NodeKindOfLit(n *Node) string {
	if n == nil {
		return "None"
	}
	switch k := n.Get("kind").(type) {
	case int:
		switch k {
		case 5:
			return "INT"
		case 6:
			return "FLOAT"
		case 7:
			return "IMAG"
		case 8:
			return "CHAR"
		case 9:
			return "STRING"
		}
		return strconv.Itoa(k)
	case int64:
		return NodeKindOfLit(New(map[string]any{"kind": int(k)}))
	default:
		return fmt.Sprint(k)
	}
}

func IsIdentName(n *Node, name string) bool {
	return Kind(n) == "Ident" && n.Str("name") == name
}

func FieldNames(field *Node) []*Node {
	if field == nil {
		return nil
	}
	return field.List("names")
}

func IdentName(expr *Node) (string, bool) {
	if Kind(expr) == "Ident" {
		return expr.Str("name"), true
	}
	return "", false
}
