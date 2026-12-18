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
	"go2x/internal/naming"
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
	env := packages.NewEnvironment(opts.XRoot, detected)
	models := packages.CollectPackageModels(srcRoot, env)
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

	asmModels := map[string]*packages.PackageModel{}
	for _, pm := range models {
		if env.PackageModels[pm.ImportPath] != pm {
			continue
		}
		relDir, rerr := filepath.Rel(srcRoot, pm.Dir)
		if rerr != nil {
			continue
		}
		relDir = strings.ReplaceAll(relDir, "\\", "/")
		if relDir == "." {
			relDir = ""
		}
		asmModels[relDir] = pm
	}
	asmTranslator := packages.NewAssemblyTranslator()

	emittedPaths := map[string]bool{}
	for _, pm := range models {
		stats.Packages++
		for _, fm := range pm.Files {
			origRel, rerr := filepath.Rel(srcRoot, fm.SrcPath)
			if rerr != nil {
				origRel = fm.RelPath
			}
			origRel = strings.ReplaceAll(origRel, "\\", "/")
			em := emitter.New(env, pm, fm)
			text, err := em.EmitFile()
			if err != nil {
				fmt.Printf("warning: cannot translate %s: %v\n", origRel, err)
				stats.Skipped++
				continue
			}
			newRel := packages.RenameRelPath(fm.RelPath)
			if emittedPaths[newRel] {
				base, ext := splitExt(newRel)
				newRel = base + "_" + pm.XName + ext
			}
			emittedPaths[newRel] = true
			newRel = packages.RenameRelPath(origRel)
			if emittedPaths[newRel] && newRel != packages.RenameRelPath(fm.RelPath) {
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
				fmt.Printf("translated %s -> %s\n", origRel, newRel)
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
			newRel := packages.RenameRelPath(rel)
			target := filepath.Join(dstRoot, filepath.FromSlash(newRel))
			if strings.HasSuffix(rel, ".go") {
				if _, err := os.Stat(target); err == nil {
					continue
				}
			}
			_ = os.MkdirAll(filepath.Dir(target), 0777)
			if strings.HasSuffix(fn, ".s") {
				text := packages.ReadTextReplace(filepath.Join(dir, fn))
				dirRel := strings.Join(parts, "/")
				text = asmTranslator.Translate(text, asmModels[dirRel])
				if err := writeTextFile(target, text); err != nil {
					fmt.Printf("warning: translate %s: %v\n", rel, err)
					stats.Skipped++
				} else {
					stats.Files++
				}
				continue
			}
			if ext := filepath.Ext(fn); ext == ".c" || ext == ".h" || ext == ".S" || ext == ".cc" || ext == ".cpp" || ext == ".hpp" {
				text := naming.ReplaceCgoIdent(packages.ReadTextReplace(filepath.Join(dir, fn)))
				if err := writeTextFile(target, text); err != nil {
					fmt.Printf("warning: translate %s: %v\n", rel, err)
					stats.Skipped++
				} else {
					stats.Files++
				}
				continue
			}
			if err := copy2(filepath.Join(dir, fn), target); err != nil {
				fmt.Printf("warning: copy %s: %v\n", rel, err)
				stats.Skipped++
			} else {
				stats.Files++
			}
		}
		for _, d := range dirs {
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
