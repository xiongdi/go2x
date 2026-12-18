// Package project implements project-level translation: tree copy, path
// renaming, and module conversion.
package project

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"go2x/internal/emitter"
	"go2x/internal/packages"
	"go2x/patches"
)

type Stats struct {
	Files    int
	Packages int
	Modules  int
	Skipped  int
	Patches  int
}

// Options controls a project translation.
type Options struct {
	// XRoot is the X toolchain root (defaults to $XROOT).
	XRoot string
	// ModulePath overrides the module path; nil keeps the detected one.
	ModulePath *string
	// Verbose prints per-file translation progress.
	Verbose bool
	// NoPatches disables the embedded hand-fixed overlay archive.
	NoPatches bool
	// PreserveTestdata copies testdata subtrees verbatim (keeping original
	// .go filenames and Go source text) instead of translating them. This is
	// needed by Go-tooling repositories whose tests load Go fixtures with the
	// Go toolchain and go/parser.
	PreserveTestdata bool
	// PatchFS overrides the embedded overlay archive (tests). When nil, the
	// archive compiled into the patches package is used.
	PatchFS fs.FS
}

var reSanitizeModule = regexp.MustCompile(`[^0-9A-Za-z_]`)

func SanitizeModuleName(name string) string {
	n := reSanitizeModule.ReplaceAllString(name, "_")
	first, _ := utf8.DecodeRuneInString(n)
	if n == "" || unicode.IsDigit(first) {
		n = "_" + n
	}
	return n
}

func splitLines(s string) []string {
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

var (
	reModModuleLine = regexp.MustCompile(`^\s*module\s+(\S+)\s*$`)
	reModGoLine     = regexp.MustCompile(`^\s*go\s+([0-9][^\s]*)\s*$`)
	reModToolchain  = regexp.MustCompile(`^\s*toolchain\s+`)
	reModGoPrefix   = regexp.MustCompile(`^\s*go\s+`)
	reModHasX       = regexp.MustCompile(`(?m)^\s*x\s+`)
	reModuleSearch  = regexp.MustCompile(`^\s*module\s+(\S+)`)
)

func TranslateGoMod(src string, modulePath string) string {
	var outLines []string
	sawModule := false
	for _, line := range splitLines(src) {
		if m := reModModuleLine.FindStringSubmatch(line); m != nil {
			sawModule = true
			outLines = append(outLines, "module "+m[1])
			continue
		}
		if m := reModGoLine.FindStringSubmatch(line); m != nil {
			_ = m
			outLines = append(outLines, "")
			outLines = append(outLines, "x 0.0.3")
			continue
		}
		if reModToolchain.MatchString(line) {
			continue
		}
		if reModGoPrefix.MatchString(line) {
			outLines = append(outLines, "x 0.0.3")
			continue
		}
		outLines = append(outLines, line)
	}
	for len(outLines) > 0 && strings.TrimSpace(outLines[len(outLines)-1]) == "" {
		outLines = outLines[:len(outLines)-1]
	}
	if !sawModule {
		if len(outLines) > 0 {
			outLines = append([]string{""}, outLines...)
		}
		mp := modulePath
		if mp == "" {
			mp = "main"
		}
		outLines = append([]string{"module " + SanitizeModuleName(mp)}, outLines...)
	}
	var compact []string
	for _, ln := range outLines {
		if strings.TrimSpace(ln) == "" && len(compact) > 0 && strings.TrimSpace(compact[len(compact)-1]) == "" {
			continue
		}
		compact = append(compact, ln)
	}
	text := strings.Join(compact, "\n")
	if !reModHasX.MatchString(text) {
		text += "\n\nx 0.0.3"
	}
	return text + "\n"
}

// normalizeVendorModules raises the recorded go version of vendored modules
// to at least 1.22. X uses the go directive from vendor/modules.txt as the
// compile language version; old modules without a go line default to go1.16
// and then reject constructs used by their translated X sources.
func normalizeVendorModules(text string) string {
	lines := splitLines(text)
	for i, ln := range lines {
		if !strings.HasPrefix(ln, "## ") {
			continue
		}
		parts := strings.Split(ln[3:], ";")
		var anns []string
		hasGo := false
		for _, p := range parts {
			p = strings.TrimSpace(p)
			if p == "" {
				continue
			}
			if strings.HasPrefix(p, "go ") {
				ver := strings.TrimSpace(strings.TrimPrefix(p, "go "))
				if goLangBefore122(ver) {
					ver = "1.22"
				}
				anns = append(anns, "go "+ver)
				hasGo = true
			} else {
				anns = append(anns, p)
			}
		}
		if !hasGo {
			anns = append(anns, "go 1.22")
		}
		lines[i] = "## " + strings.Join(anns, "; ")
	}
	out := strings.Join(lines, "\n")
	if strings.HasSuffix(text, "\n") || out != "" {
		out += "\n"
	}
	return out
}

func goLangBefore122(ver string) bool {
	parts := strings.Split(ver, ".")
	if len(parts) < 2 {
		return true
	}
	maj, err1 := strconv.Atoi(parts[0])
	min, err2 := strconv.Atoi(parts[1])
	if err1 != nil || err2 != nil {
		return true
	}
	return maj < 1 || (maj == 1 && min < 22)
}

func writeTextFile(path, text string) error {
	if runtime.GOOS == "windows" {
		text = strings.ReplaceAll(text, "\n", "\r\n")
	}
	return os.WriteFile(path, []byte(text), 0666)
}

func copy2(src, dst string) error {
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	info, err := os.Stat(src)
	if err != nil {
		return err
	}
	if err := os.WriteFile(dst, data, info.Mode().Perm()); err != nil {
		return err
	}
	if !info.ModTime().IsZero() {
		_ = os.Chtimes(dst, info.ModTime(), info.ModTime())
	}
	return nil
}

func splitExt(p string) (string, string) {
	sepIdx := -1
	for i := len(p) - 1; i >= 0; i-- {
		if p[i] == '/' || p[i] == '\\' {
			sepIdx = i
			break
		}
	}
	dotIdx := -1
	for i := len(p) - 1; i > sepIdx; i-- {
		if p[i] == '.' {
			dotIdx = i
			break
		}
	}
	if dotIdx > sepIdx {
		fnIdx := sepIdx + 1
		for fnIdx < len(p) && p[fnIdx] == '.' {
			fnIdx++
		}
		if dotIdx >= fnIdx {
			return p[:dotIdx], p[dotIdx:]
		}
	}
	return p, ""
}

func hasTestdataPart(parts []string) bool {
	for _, p := range parts {
		if p == "testdata" {
			return true
		}
	}
	return false
}

// inProtectedSubtree reports whether any directory segment is testdata or
// vendor, whose go.mod files are fixtures/vendored metadata rather than
// buildable module manifests and keep their literal content.
func inProtectedSubtree(parts []string) bool {
	for _, p := range parts {
		if p == "testdata" || p == "vendor" {
			return true
		}
	}
	return false
}

func hasNestedGoMod(root string) bool {
	found := false
	_ = filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if d.Name() == ".git" || d.Name() == "node_modules" {
				return filepath.SkipDir
			}
			return nil
		}
		if d.Name() == "go.mod" && filepath.Clean(filepath.Dir(p)) != filepath.Clean(root) {
			found = true
			return fs.SkipAll
		}
		return nil
	})
	return found
}

func hasTestdataSegment(rel string) bool {
	for _, seg := range strings.Split(strings.ReplaceAll(rel, "\\", "/"), "/") {
		if seg == "testdata" {
			return true
		}
	}
	return false
}

func filterRawModels(models []*packages.PackageModel, preserveTestdata bool, rawEmbedded map[string]bool, relPrefix string) []*packages.PackageModel {
	out := make([]*packages.PackageModel, 0, len(models))
	for _, pm := range models {
		files := pm.Files[:0:0]
		for _, fm := range pm.Files {
			rel := strings.ReplaceAll(fm.RelPath, "\\", "/")
			globalRel := rel
			if relPrefix != "" {
				globalRel = relPrefix + "/" + rel
			}
			if (preserveTestdata && hasTestdataSegment(globalRel)) || rawEmbedded[globalRel] {
				continue
			}
			files = append(files, fm)
		}
		if len(files) == 0 {
			continue
		}
		pm.Files = files
		out = append(out, pm)
	}
	return out
}

type moduleInfo struct {
	relDir     string // slash path relative to source root ("" for root)
	absDir     string
	modulePath string
}

func findModulePath(dir string) string {
	data, err := os.ReadFile(filepath.Join(dir, "go.mod"))
	if err != nil {
		return ""
	}
	for _, line := range splitLines(string(data)) {
		if m := reModuleSearch.FindStringSubmatch(line); m != nil {
			return m[1]
		}
	}
	return ""
}

// discoverModules returns the root module followed by real nested modules
// (excluding go.mod fixtures under testdata/vendor), sorted shallow-first.
func discoverModules(srcRoot, rootModulePath string) []moduleInfo {
	rootAbs, _ := filepath.Abs(srcRoot)
	rootAbs = filepath.Clean(rootAbs)
	mods := []moduleInfo{{relDir: "", absDir: rootAbs, modulePath: rootModulePath}}
	_ = filepath.WalkDir(rootAbs, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			name := d.Name()
			if p != rootAbs && (name == ".git" || name == ".hg" || name == ".svn" || name == "node_modules" || name == "testdata" || name == "vendor") {
				return filepath.SkipDir
			}
			return nil
		}
		if d.Name() != "go.mod" {
			return nil
		}
		dir := filepath.Clean(filepath.Dir(p))
		if dir == rootAbs {
			return nil
		}
		rel, rerr := filepath.Rel(rootAbs, dir)
		if rerr != nil || rel == "." {
			return nil
		}
		relSlash := filepath.ToSlash(rel)
		mp := findModulePath(dir)
		if mp == "" {
			mp = SanitizeModuleName(filepath.Base(dir))
		}
		mods = append(mods, moduleInfo{relDir: relSlash, absDir: dir, modulePath: mp})
		return nil
	})
	sort.SliceStable(mods[1:], func(i, j int) bool {
		a, b := mods[1+i], mods[1+j]
		da := strings.Count(a.relDir, "/")
		db := strings.Count(b.relDir, "/")
		if da != db {
			return da < db
		}
		return a.relDir < b.relDir
	})
	return mods
}

// splitEmbedArgs tokenizes //go:embed pattern arguments, unquoting Go
// string literals so quoted patterns match actual filenames.
func splitEmbedArgs(s string) []string {
	var out []string
	for i := 0; i < len(s); {
		for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n') {
			i++
		}
		if i >= len(s) {
			break
		}
		if s[i] == '"' || s[i] == '`' {
			q := s[i]
			start := i
			i++
			for i < len(s) {
				if q == '"' && s[i] == '\\' && i+1 < len(s) {
					i += 2
					continue
				}
				if s[i] == q {
					i++
					break
				}
				i++
			}
			raw := s[start:i]
			if q == '"' {
				if unq, err := strconv.Unquote(raw); err == nil {
					out = append(out, unq)
					continue
				}
			} else if len(raw) >= 2 {
				out = append(out, raw[1:len(raw)-1])
				continue
			}
			out = append(out, raw)
			continue
		}
		start := i
		for i < len(s) && s[i] != ' ' && s[i] != '\t' && s[i] != '\r' && s[i] != '\n' {
			i++
		}
		out = append(out, s[start:i])
	}
	return out
}

// embeddedGoFiles returns source-relative slash paths of .go files referenced
// by //go:embed directives. Such files are data fixtures (typically doc.go);
// they must keep their Go text and .go filename so Go parsers used by the
// translated code can read them.
func embeddedGoFiles(srcRoot string) map[string]bool {
	out := map[string]bool{}
	_ = filepath.WalkDir(srcRoot, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			if d.Name() == ".git" || d.Name() == "node_modules" || d.Name() == ".hg" || d.Name() == ".svn" {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(d.Name(), ".go") {
			return nil
		}
		data, rerr := os.ReadFile(p)
		if rerr != nil {
			return nil
		}
		dir := filepath.Dir(p)
		addFile := func(full string) {
			if !strings.HasSuffix(full, ".go") {
				return
			}
			if st, serr := os.Stat(full); serr == nil && !st.IsDir() {
				if rel, rerr := filepath.Rel(srcRoot, full); rerr == nil {
					out[filepath.ToSlash(rel)] = true
				}
			}
		}
		var addPath func(string)
		addPath = func(full string) {
			st, serr := os.Stat(full)
			if serr != nil {
				return
			}
			if !st.IsDir() {
				addFile(full)
				return
			}
			_ = filepath.WalkDir(full, func(fp string, d fs.DirEntry, werr error) error {
				if werr != nil {
					return nil
				}
				if d.IsDir() {
					name := d.Name()
					if fp != full && (name == ".git" || name == ".hg" || name == ".svn" || name == "node_modules") {
						return filepath.SkipDir
					}
					return nil
				}
				addFile(fp)
				return nil
			})
		}
		for _, line := range strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n") {
			t := strings.TrimSpace(line)
			if !strings.HasPrefix(t, "//go:embed") {
				continue
			}
			rest := t[len("//go:embed"):]
			for _, pat := range splitEmbedArgs(rest) {
				if strings.HasPrefix(pat, "/") || strings.Contains(pat, "..") {
					continue
				}
				if strings.ContainsAny(pat, "*?[\\") {
					matches, _ := filepath.Glob(filepath.Join(dir, filepath.FromSlash(pat)))
					for _, m := range matches {
						addPath(m)
					}
					continue
				}
				addPath(filepath.Join(dir, filepath.FromSlash(pat)))
			}
		}
		return nil
	})
	return out
}

func copyDirVerbatim(srcDir, dstRoot string, parts []string) (int, error) {
	count := 0
	prefix := ""
	if len(parts) > 0 {
		prefix = packages.RenameRelPath(strings.Join(parts, "/"))
	}
	err := filepath.WalkDir(srcDir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, rerr := filepath.Rel(srcDir, p)
		if rerr != nil {
			return rerr
		}
		if rel == "." {
			return nil
		}
		relSlash := filepath.ToSlash(rel)
		relFull := relSlash
		if prefix != "" {
			relFull = prefix + "/" + relSlash
		}
		target := filepath.Join(dstRoot, filepath.FromSlash(relFull))
		if d.IsDir() {
			return os.MkdirAll(target, 0777)
		}
		if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
			return err
		}
		if err := copy2(p, target); err != nil {
			return err
		}
		count++
		return nil
	})
	return count, err
}

// collectAsmRenames records Go -> X declaration renames by absolute package
// directory (for package-local symbols) and by import path (for qualified
// references to symbols in another package) so assembly files keep their
// symbols in sync.
func collectAsmRenames(models []*packages.PackageModel, dst, pkgDst map[string]map[string]string) {
	for _, pm := range models {
		if pm == nil || len(pm.Decls) == 0 {
			continue
		}
		abs, err := filepath.Abs(pm.Dir)
		if err != nil {
			continue
		}
		dir := filepath.Clean(abs)
		m := dst[dir]
		if m == nil {
			m = map[string]string{}
			dst[dir] = m
		}
		for goName, d := range pm.Decls {
			if d == nil || d.XName == "" || d.XName == goName {
				continue
			}
			m[goName] = d.XName
		}
		if len(m) > 0 && pm.ImportPath != "" && pkgDst != nil {
			pkgDst[pm.ImportPath] = m
		}
	}
}

func isAsmIdentByte(c byte) bool {
	return c == '_' || c >= '0' && c <= '9' || c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z'
}

func isAsmPathRune(r rune) bool {
	if r >= '0' && r <= '9' || r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z' {
		return true
	}
	switch r {
	case '_', '.', '/', '-', '·', '∕':
		return true
	}
	return false
}

// translateAsmSymbols renames package-local assembly symbol references (·Name)
// and package-qualified references (path·Name) to the X declaration spelling.
// A package-qualified reference is only rewritten when its decoded import path
// is present in pkgRenames; other qualified symbols (for example runtime·foo)
// are left untouched.
func translateAsmSymbols(text string, renames map[string]string, pkgRenames map[string]map[string]string) string {
	const dot = "·"
	rs := []rune(text)
	var b strings.Builder
	changed := false
	for i := 0; i < len(rs); {
		if !isAsmPathRune(rs[i]) {
			b.WriteRune(rs[i])
			i++
			continue
		}
		start := i
		for i < len(rs) && isAsmPathRune(rs[i]) {
			i++
		}
		tok := string(rs[start:i])
		li := strings.LastIndex(tok, dot)
		if li >= 0 {
			before := tok[:li]
			name := tok[li+len(dot):]
			valid := name != ""
			for k := 0; k < len(name); k++ {
				if !isAsmIdentByte(name[k]) {
					valid = false
					break
				}
			}
			if valid {
				var m map[string]string
				if before == "" {
					m = renames
				} else {
					path := strings.ReplaceAll(strings.ReplaceAll(before, "·", "."), "∕", "/")
					m = pkgRenames[path]
				}
				if xn, ok := m[name]; ok && xn != "" && xn != name {
					tok = before + dot + xn
					changed = true
				}
			}
		}
		b.WriteString(tok)
	}
	if !changed {
		return text
	}
	return b.String()
}

func translateProject(srcRoot, dstRoot string, opts Options) (Stats, error) {
	stats := Stats{}
	if st, err := os.Stat(srcRoot); err != nil || !st.IsDir() {
		return stats, fmt.Errorf("source is not a directory: %s", srcRoot)
	}
	modGo := filepath.Join(srcRoot, "go.mod")
	detected := ""
	moduleSpecified := opts.ModulePath != nil
	if moduleSpecified {
		detected = *opts.ModulePath
	} else {
		found := false
		if st, err := os.Stat(modGo); err == nil && !st.IsDir() {
			for _, line := range splitLines(packages.ReadTextReplace(modGo)) {
				if m := reModuleSearch.FindStringSubmatch(line); m != nil {
					detected = m[1]
					found = true
					break
				}
			}
		}
		if !found {
			detected = SanitizeModuleName(filepath.Base(filepath.Clean(srcRoot)))
		}
	}
	rawEmbedded := embeddedGoFiles(srcRoot)
	modules := discoverModules(srcRoot, detected)
	skipAbsByModule := map[string]map[string]bool{}
	for _, m := range modules {
		skips := map[string]bool{}
		for _, other := range modules {
			if other.absDir != m.absDir {
				skips[other.absDir] = true
			}
		}
		skipAbsByModule[m.absDir] = skips
	}
	if err := os.MkdirAll(dstRoot, 0777); err != nil {
		return stats, err
	}
	if st, err := os.Stat(modGo); err == nil && !st.IsDir() {
		xmodText := TranslateGoMod(packages.ReadTextReplace(modGo), detected)
		if err := writeTextFile(filepath.Join(dstRoot, "x.mod"), xmodText); err != nil {
			return stats, err
		}
		stats.Modules++
	} else if !hasNestedGoMod(srcRoot) {
		text := fmt.Sprintf("module %s\n\nx 0.0.3\n", SanitizeModuleName(detected))
		if err := writeTextFile(filepath.Join(dstRoot, "x.mod"), text); err != nil {
			return stats, err
		}
		stats.Modules++
	}

	emittedPaths := map[string]bool{}
	asmRenames := map[string]map[string]string{}
	asmPkgRenames := map[string]map[string]string{}
	joinRel := func(prefix, rel string) string {
		rel = strings.ReplaceAll(rel, "\\", "/")
		if prefix == "" {
			return rel
		}
		if rel == "" {
			return prefix
		}
		return prefix + "/" + rel
	}
	for _, m := range modules {
		env := packages.NewEnvironment(opts.XRoot, m.modulePath)
		models := packages.CollectPackageModelsSkip(m.absDir, env, skipAbsByModule[m.absDir])
		if opts.PreserveTestdata || len(rawEmbedded) > 0 {
			models = filterRawModels(models, opts.PreserveTestdata, rawEmbedded, m.relDir)
			// Drop models whose files were filtered (for example testdata
			// fixtures) from the import lookup so they cannot shadow X
			// standard-library packages with the same canonical import path.
			keep := make(map[*packages.PackageModel]bool, len(models))
			for _, pm := range models {
				keep[pm] = true
			}
			for ip, pm := range env.PackageModels {
				if !keep[pm] {
					delete(env.PackageModels, ip)
				}
			}
			for _, pm := range models {
				for _, fm := range pm.Files {
					packages.ResolveFileImports(fm, env)
				}
			}
		}
		collectAsmRenames(models, asmRenames, asmPkgRenames)
		renamedModuleRel := packages.RenameRelPath(m.relDir)
		for _, pm := range models {
			stats.Packages++
			for _, fm := range pm.Files {
				origRel, rerr := filepath.Rel(m.absDir, fm.SrcPath)
				if rerr != nil {
					origRel = fm.RelPath
				}
				origRel = strings.ReplaceAll(origRel, "\\", "/")
				em := emitter.New(env, pm, fm)
				text, err := em.EmitFile()
				if err != nil {
					fmt.Printf("warning: cannot translate %s: %v\n", joinRel(m.relDir, origRel), err)
					stats.Skipped++
					continue
				}
				newRel := joinRel(renamedModuleRel, packages.RenameRelPath(fm.RelPath))
				if emittedPaths[newRel] {
					base, ext := splitExt(newRel)
					newRel = base + "_" + pm.XName + ext
				}
				emittedPaths[newRel] = true
				newRel = joinRel(renamedModuleRel, packages.RenameRelPath(origRel))
				if emittedPaths[newRel] && newRel != joinRel(renamedModuleRel, packages.RenameRelPath(fm.RelPath)) {
					base, ext := splitExt(newRel)
					newRel = base + "_" + pm.XName + ext
				}
				emittedPaths[newRel] = true
				outPath := filepath.Join(dstRoot, filepath.FromSlash(newRel))
				if err := os.MkdirAll(filepath.Dir(outPath), 0777); err != nil {
					return stats, err
				}
				if err := writeTextFile(outPath, text); err != nil {
					return stats, err
				}
				stats.Files++
				if opts.Verbose {
					fmt.Printf("translated %s -> %s\n", joinRel(m.relDir, origRel), newRel)
				}
			}
		}
	}

	// Copy remaining files with path renaming, including hidden files and
	// testdata/vendor fixtures. A .go file that could not be parsed or
	// emitted (for example an intentional syntax-error test) is preserved
	// verbatim at its formal .x path so the output tree stays 1:1 with the
	// upstream Go tree.
	var rec func(dir string, parts []string)
	rec = func(dir string, parts []string) {
		absDir, _ := filepath.Abs(dir)
		absDir = filepath.Clean(absDir)
		entries, err := os.ReadDir(dir)
		if err != nil {
			return
		}
		var dirs, files []string
		for _, ent := range entries {
			name := ent.Name()
			if ent.IsDir() {
				if name == ".git" || name == "node_modules" || name == ".hg" || name == ".svn" {
					continue
				}
				dirs = append(dirs, name)
			} else {
				files = append(files, name)
			}
		}
		sort.Strings(dirs)
		sort.Strings(files)
		for _, fn := range files {
			rel := fn
			if len(parts) > 0 {
				rel = strings.Join(parts, "/") + "/" + fn
			}
			if rel == "go.mod" {
				continue
			}
			if fn == "go.mod" && !inProtectedSubtree(parts) {
				text := packages.ReadTextReplace(filepath.Join(dir, fn))
				newRel := packages.RenameRelPath(rel)
				target := filepath.Join(dstRoot, filepath.FromSlash(newRel))
				if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
					fmt.Printf("warning: mkdir for %s: %v\n", rel, err)
					stats.Skipped++
					continue
				}
				if err := writeTextFile(target, TranslateGoMod(text, "")); err != nil {
					fmt.Printf("warning: translate %s: %v\n", rel, err)
					stats.Skipped++
					continue
				}
				stats.Files++
				stats.Modules++
				if opts.Verbose {
					fmt.Printf("translated %s -> %s\n", rel, newRel)
				}
				continue
			}
			if fn == "modules.txt" && len(parts) > 0 && parts[len(parts)-1] == "vendor" && !hasTestdataPart(parts) {
				text := packages.ReadTextReplace(filepath.Join(dir, fn))
				newRel := packages.RenameRelPath(rel)
				target := filepath.Join(dstRoot, filepath.FromSlash(newRel))
				if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
					fmt.Printf("warning: mkdir for %s: %v\n", rel, err)
					stats.Skipped++
					continue
				}
				if err := writeTextFile(target, normalizeVendorModules(text)); err != nil {
					fmt.Printf("warning: translate %s: %v\n", rel, err)
					stats.Skipped++
					continue
				}
				stats.Files++
				continue
			}
			if rawEmbedded[rel] {
				// Keep the .go filename and raw Go text, but still apply
				// directory-segment rename (go -> x) to the parent dirs.
				targetRel := fn
				if ix := strings.LastIndex(rel, "/"); ix >= 0 {
					targetRel = packages.RenameRelPath(rel[:ix]) + "/" + fn
				}
				target := filepath.Join(dstRoot, filepath.FromSlash(targetRel))
				if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
					fmt.Printf("warning: mkdir for %s: %v\n", rel, err)
					stats.Skipped++
					continue
				}
				if err := copy2(filepath.Join(dir, fn), target); err != nil {
					fmt.Printf("warning: copy %s: %v\n", rel, err)
					stats.Skipped++
				} else {
					stats.Files++
				}
				continue
			}
			newRel := packages.RenameRelPath(rel)
			target := filepath.Join(dstRoot, filepath.FromSlash(newRel))
			if strings.HasSuffix(rel, ".go") {
				if _, err := os.Stat(target); err == nil {
					continue
				}
			}
			if strings.HasSuffix(fn, ".s") && !hasTestdataPart(parts) {
				renames := asmRenames[absDir]
				if len(renames) > 0 || len(asmPkgRenames) > 0 {
					if data, err := os.ReadFile(filepath.Join(dir, fn)); err == nil {
						if out := translateAsmSymbols(string(data), renames, asmPkgRenames); out != string(data) {
							if err := os.MkdirAll(filepath.Dir(target), 0777); err == nil {
								if err := writeTextFile(target, out); err == nil {
									stats.Files++
									continue
								}
							}
						}
					}
				}
			}
			_ = os.MkdirAll(filepath.Dir(target), 0777)
			if err := copy2(filepath.Join(dir, fn), target); err != nil {
				fmt.Printf("warning: copy %s: %v\n", rel, err)
				stats.Skipped++
			} else {
				stats.Files++
			}
		}
		for _, d := range dirs {
			if opts.PreserveTestdata && d == "testdata" {
				n, err := copyDirVerbatim(filepath.Join(dir, d), dstRoot, append(append([]string{}, parts...), d))
				stats.Files += n
				if err != nil {
					fmt.Printf("warning: copy testdata: %v\n", err)
					stats.Skipped++
				}
				continue
			}
			rec(filepath.Join(dir, d), append(append([]string{}, parts...), d))
		}
	}
	rec(srcRoot, nil)

	// Apply the hand-fixed overlay archive last, so archived bytes override
	// generated files verbatim.
	if !opts.NoPatches {
		patchFS := opts.PatchFS
		if patchFS == nil {
			patchFS = patches.FS()
		}
		n, err := patches.ApplyForSource(patchFS, srcRoot, dstRoot)
		if err != nil {
			return stats, fmt.Errorf("apply patches: %w", err)
		}
		stats.Patches = n
		if opts.Verbose {
			fmt.Printf("applied %d patch(es)\n", n)
		}
	}

	// Backdate generated files slightly so an immediate `x test`/`x run`
	// sees the translated tree as stable.
	stamp := time.Now().Add(-5 * time.Second)
	_ = filepath.Walk(dstRoot, func(p string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() {
			return nil
		}
		_ = os.Chtimes(p, stamp, stamp)
		return nil
	})
	return stats, nil
}

// Translate translates a Go project rooted at srcRoot to dstRoot and applies
// the embedded hand-fixed overlay archive.
func Translate(srcRoot, dstRoot, xroot string, modulePath *string, verbose bool) (Stats, error) {
	return TranslateWithOptions(srcRoot, dstRoot, Options{
		XRoot:      xroot,
		ModulePath: modulePath,
		Verbose:    verbose,
	})
}

// TranslateWithOptions translates a Go project rooted at srcRoot to dstRoot
// according to opts.
func TranslateWithOptions(srcRoot, dstRoot string, opts Options) (Stats, error) {
	return translateProject(srcRoot, dstRoot, opts)
}
