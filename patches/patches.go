// Package patches stores the embedded overlay archive of hand-fixed X
// outputs.
//
// The archive lives next to this file: manifest.json lists the overlays and
// files/ holds the final X file contents. After go2x translates a project,
// every manifest entry is written verbatim (no newline conversion, no text
// transformation) over the generated tree. This turns a Go -> X project
// translation into a single `go2x translate` run.
package patches

import (
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"

	"go2x/internal/packages"
)

// embedPrefix is the directory inside the embedded archive that holds the
// archived file contents. Manifest "file" values are relative to it.
const embedPrefix = "files"

//go:embed manifest.json all:files
var embedded embed.FS

// Patch is one manifest entry: a hand-fixed X file archived under files/.
type Patch struct {
	// Module restricts the patch to a Go module path (the "module" line of
	// the source tree's go.mod), e.g. "golang.org/x/sync". Empty means the
	// entry is not module-scoped (the golang/go stdlib archive).
	Module string `json:"module,omitempty"`
	// Source is the original path relative to the Go source root, e.g.
	// "src/go/build/read.go". It identifies the upstream file the patch is
	// for and is used to derive Target when Target is empty.
	Source string `json:"source"`
	// Target is the path relative to the translated X destination root, e.g.
	// "src/x/build/read.x". When empty, Load fills it with
	// packages.RenameRelPath(Source).
	Target string `json:"target"`
	// File is the archived file path relative to files/, e.g.
	// "src/x/build/read.x".
	File string `json:"file"`
}

// Manifest is the parsed content of manifest.json.
type Manifest struct {
	Patches []Patch `json:"patches"`
}

// FS returns the compiled-in archive. manifest.json is at the root and the
// archived file contents are under files/.
func FS() fs.FS {
	return embedded
}

// Load reads, parses, and validates manifest.json from the root of fsys.
//
// Validation rejects missing sources/files, empty or non-clean relative
// paths, absolute paths, Windows drive paths, backslashes, and any ".."
// component. Entries with an empty Target get a derived target so the
// returned manifest is always fully resolved. Every referenced archived file
// must exist (and be a regular file) in fsys.
func Load(fsys fs.FS) (Manifest, error) {
	var m Manifest
	data, err := fs.ReadFile(fsys, "manifest.json")
	if err != nil {
		return m, fmt.Errorf("patches: read manifest.json: %w", err)
	}
	if err := json.Unmarshal(data, &m); err != nil {
		return Manifest{}, fmt.Errorf("patches: parse manifest.json: %w", err)
	}
	for i := range m.Patches {
		p := &m.Patches[i]
		if p.Target == "" {
			p.Target = packages.RenameRelPath(p.Source)
		}
		if err := validatePatch(fsys, *p); err != nil {
			src := p.Source
			if src == "" {
				src = "<empty source>"
			}
			return Manifest{}, fmt.Errorf("patches: manifest entry %d (%s): %w", i, src, err)
		}
	}
	return m, nil
}

// Apply loads the manifest from fsys and writes every archived file into
// dstRoot. It returns the number of applied entries.
func Apply(fsys fs.FS, dstRoot string) (int, error) {
	m, err := Load(fsys)
	if err != nil {
		return 0, err
	}
	return m.Apply(fsys, dstRoot)
}

// ApplyEmbedded applies the compiled-in archive to dstRoot.
func ApplyEmbedded(dstRoot string) (int, error) {
	return Apply(embedded, dstRoot)
}

// Apply writes every entry of m into dstRoot. Targets are re-validated here
// as well, so a manifest constructed programmatically cannot escape dstRoot.
// Archived bytes are written verbatim.
func (m Manifest) Apply(fsys fs.FS, dstRoot string) (int, error) {
	return m.applyWhere(fsys, dstRoot, func(Patch) bool { return true })
}

// ApplyForSource loads the manifest from fsys and applies only entries whose
// Source exists in srcRoot. This scopes the stdlib patch archive to the Go
// tree it was recorded for instead of overlaying unrelated projects.
func ApplyForSource(fsys fs.FS, srcRoot, dstRoot string) (int, error) {
	m, err := Load(fsys)
	if err != nil {
		return 0, err
	}
	return m.ApplyForSource(fsys, srcRoot, dstRoot)
}

// ApplyForSource writes only those entries of m whose Source is a regular file
// under srcRoot and whose Module (if set) matches the module path declared in
// srcRoot/go.mod.
func (m Manifest) ApplyForSource(fsys fs.FS, srcRoot, dstRoot string) (int, error) {
	rootAbs, _ := filepath.Abs(srcRoot)
	moduleCache := map[string]string{}
	moduleForSource := func(source string) string {
		dir, err := filepath.Abs(filepath.Dir(filepath.Join(srcRoot, filepath.FromSlash(source))))
		if err != nil {
			return ModulePathOf(srcRoot)
		}
		start := dir
		for {
			if mp, ok := moduleCache[dir]; ok {
				moduleCache[start] = mp
				return mp
			}
			if mp := ModulePathOf(dir); mp != "" {
				moduleCache[dir] = mp
				moduleCache[start] = mp
				return mp
			}
			if dir == rootAbs {
				break
			}
			parent := filepath.Dir(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
		mp := ModulePathOf(srcRoot)
		moduleCache[start] = mp
		return mp
	}
	return m.applyWhere(fsys, dstRoot, func(p Patch) bool {
		if p.Module != "" && p.Module != moduleForSource(p.Source) {
			return false
		}
		info, err := os.Stat(filepath.Join(srcRoot, filepath.FromSlash(p.Source)))
		return err == nil && !info.IsDir()
	})
}

// ModulePathOf returns the module path declared by srcRoot/go.mod, or "" when
// the file is missing or has no module directive.
func ModulePathOf(srcRoot string) string {
	data, err := os.ReadFile(filepath.Join(srcRoot, "go.mod"))
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n") {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, "module") {
			continue
		}
		rest := line[len("module"):]
		if rest == "" || (rest[0] != ' ' && rest[0] != '\t' && rest[0] != '"') {
			continue
		}
		rest = strings.TrimSpace(rest)
		if i := strings.Index(rest, "//"); i >= 0 {
			rest = strings.TrimSpace(rest[:i])
		}
		if len(rest) >= 2 && rest[0] == '"' && rest[len(rest)-1] == '"' {
			rest = rest[1 : len(rest)-1]
		}
		return rest
	}
	return ""
}

func (m Manifest) applyWhere(fsys fs.FS, dstRoot string, include func(Patch) bool) (int, error) {
	applied := 0
	for _, p := range m.Patches {
		if !include(p) {
			continue
		}
		archived := embedFilePath(p.File)
		data, err := fs.ReadFile(fsys, archived)
		if err != nil {
			return applied, fmt.Errorf("patches: read archived file %q for %s: %w", archived, p.Target, err)
		}
		outPath, err := resolveTarget(dstRoot, p.Target)
		if err != nil {
			return applied, fmt.Errorf("patches: entry %s: %w", p.Source, err)
		}
		if err := os.MkdirAll(filepath.Dir(outPath), 0777); err != nil {
			return applied, fmt.Errorf("patches: create directory for %q: %w", p.Target, err)
		}
		if err := os.WriteFile(outPath, data, 0666); err != nil {
			return applied, fmt.Errorf("patches: write %q: %w", p.Target, err)
		}
		applied++
	}
	return applied, nil
}

func embedFilePath(file string) string {
	return embedPrefix + "/" + file
}

func validatePatch(fsys fs.FS, p Patch) error {
	if strings.TrimSpace(p.Source) == "" {
		return errors.New("source is empty")
	}
	if err := checkRelPath("source", p.Source); err != nil {
		return err
	}
	if p.Module != "" {
		if err := checkRelPath("module", p.Module); err != nil {
			return err
		}
	}
	if strings.TrimSpace(p.File) == "" {
		return errors.New("file is empty")
	}
	if err := checkRelPath("file", p.File); err != nil {
		return err
	}
	if err := checkRelPath("target", p.Target); err != nil {
		return err
	}
	archived := embedFilePath(p.File)
	info, err := fs.Stat(fsys, archived)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("archived file %q does not exist", archived)
		}
		return fmt.Errorf("stat archived file %q: %w", archived, err)
	}
	if info.IsDir() {
		return fmt.Errorf("archived file %q is a directory", archived)
	}
	return nil
}

// checkRelPath ensures p is a clean, relative, slash-separated path that
// stays below the archive or destination root.
func checkRelPath(kind, p string) error {
	if p == "" {
		return fmt.Errorf("%s path is empty", kind)
	}
	if strings.ContainsRune(p, '\\') {
		return fmt.Errorf("%s path %q contains a backslash", kind, p)
	}
	if strings.ContainsRune(p, 0) {
		return fmt.Errorf("%s path %q contains a NUL byte", kind, p)
	}
	if path.IsAbs(p) || filepath.IsAbs(p) || filepath.VolumeName(p) != "" || hasDrivePrefix(p) {
		return fmt.Errorf("%s path %q is absolute", kind, p)
	}
	for _, seg := range strings.Split(p, "/") {
		switch seg {
		case "..":
			return fmt.Errorf("%s path %q escapes the root", kind, p)
		case "", ".":
			return fmt.Errorf("%s path %q is not a clean relative path", kind, p)
		}
	}
	if !fs.ValidPath(p) {
		return fmt.Errorf("%s path %q is not a valid relative path", kind, p)
	}
	return nil
}

// hasDrivePrefix reports a Windows drive-qualified path such as "C:foo"
// independently of the host OS. filepath.VolumeName only does so on Windows.
func hasDrivePrefix(p string) bool {
	if len(p) < 2 || p[1] != ':' {
		return false
	}
	c := p[0]
	return ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z')
}

// resolveTarget joins a validated target path onto dstRoot and double-checks
// that the result cannot escape the destination root.
func resolveTarget(dstRoot, target string) (string, error) {
	if err := checkRelPath("target", target); err != nil {
		return "", err
	}
	out := filepath.Join(dstRoot, filepath.FromSlash(target))
	rel, err := filepath.Rel(dstRoot, out)
	if err != nil {
		return "", fmt.Errorf("target %q: %w", target, err)
	}
	if rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", fmt.Errorf("target %q escapes the destination root", target)
	}
	return out, nil
}
