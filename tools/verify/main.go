// Command verify translates every fixture project and runs its X test suite.
//
// Usage:
//
//	go run ./tools/verify [--xroot PATH] [--fixture NAME] [--keep OUTDIR]
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"

	"go2x/internal/project"
)

func defaultXRoot() string {
	if v := os.Getenv("XROOT"); v != "" {
		if _, err := os.Stat(v); err == nil {
			return v
		}
	}
	for _, cand := range []string{"C:/Users/ixion/workspace/x-lang", "/c/Users/ixion/workspace/x-lang"} {
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	return "/c/Users/ixion/workspace/x-lang"
}

func xBinary(xroot string) string {
	for _, cand := range []string{
		filepath.Join(xroot, "bin", "x.exe"),
		filepath.Join(xroot, "bin", "x"),
	} {
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	return "x"
}

func repoRoot() string {
	if _, file, _, ok := runtime.Caller(0); ok {
		root := filepath.Dir(filepath.Dir(filepath.Dir(file)))
		if st, err := os.Stat(filepath.Join(root, "fixtures")); err == nil && st.IsDir() {
			return root
		}
	}
	if wd, err := os.Getwd(); err == nil {
		dir := wd
		for {
			if st, err := os.Stat(filepath.Join(dir, "fixtures")); err == nil && st.IsDir() {
				return dir
			}
			parent := filepath.Dir(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
	}
	return "."
}

func runX(xroot string, args []string, cwd string, timeout time.Duration) (int, string) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, xBinary(xroot), args...)
	cmd.Dir = cwd
	var env []string
	for _, kv := range os.Environ() {
		name := kv
		if i := strings.IndexByte(kv, '='); i >= 0 {
			name = kv[:i]
		}
		switch name {
		case "GOROOT", "GOCACHE", "GOTOOLCHAIN", "GOENV", "XROOT", "XTOOLCHAIN", "CGO_ENABLED":
			continue
		}
		env = append(env, kv)
	}
	env = append(env, "XROOT="+xroot, "XTOOLCHAIN=local", "CGO_ENABLED=0")
	cmd.Env = env
	out, err := cmd.CombinedOutput()
	rc := 0
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			rc = ee.ExitCode()
		} else {
			rc = 1
			out = append(out, []byte(err.Error())...)
		}
	}
	return rc, string(out)
}

func main() {
	os.Exit(run())
}

func run() int {
	fs := flag.NewFlagSet("verify", flag.ContinueOnError)
	xrootFlag := fs.String("xroot", "", "path to X toolchain root")
	fixtureFlag := fs.String("fixture", "", "only verify this fixture")
	keepFlag := fs.String("keep", "", "keep translated output in this directory")
	timeoutFlag := fs.Int("timeout", 180, "per-command timeout in seconds")
	if err := fs.Parse(os.Args[1:]); err != nil {
		return 2
	}
	xroot := *xrootFlag
	if xroot == "" {
		xroot = defaultXRoot()
	}
	fixturesDir := filepath.Join(repoRoot(), "fixtures")
	entries, err := os.ReadDir(fixturesDir)
	if err != nil {
		fmt.Println("cannot read fixtures:", err)
		return 1
	}
	var names []string
	for _, ent := range entries {
		if !ent.IsDir() {
			continue
		}
		name := ent.Name()
		if st, err := os.Stat(filepath.Join(fixturesDir, name, "go.mod")); err == nil && !st.IsDir() {
			names = append(names, name)
		}
	}
	sort.Strings(names)
	if *fixtureFlag != "" {
		var filtered []string
		for _, n := range names {
			if n == *fixtureFlag {
				filtered = append(filtered, n)
			}
		}
		names = filtered
	}
	if len(names) == 0 {
		fmt.Println("no fixtures found")
		return 1
	}
	var outBase string
	if *keepFlag != "" {
		outBase = *keepFlag
		if err := os.RemoveAll(outBase); err != nil {
			fmt.Println("cannot clear keep dir:", err)
			return 1
		}
		if err := os.MkdirAll(outBase, 0777); err != nil {
			fmt.Println("cannot create keep dir:", err)
			return 1
		}
	} else {
		tmp, err := os.MkdirTemp("", "go2x_verify_")
		if err != nil {
			fmt.Println("cannot create temp dir:", err)
			return 1
		}
		defer os.RemoveAll(tmp)
		outBase = tmp
	}
	var failures []string
	timeout := time.Duration(*timeoutFlag) * time.Second
	for _, name := range names {
		src := filepath.Join(fixturesDir, name)
		dst := filepath.Join(outBase, name)
		fmt.Printf("=== %s: translate\n", name)
		// Fixtures are self-contained test projects, not translations of the
		// Go tree, so keep the toolchain overlay out of them.
		stats, err := project.TranslateWithOptions(src, dst, project.Options{
			XRoot:     xroot,
			NoPatches: true,
		})
		if err != nil {
			fmt.Printf("FAIL %s: translation error: %v\n", name, err)
			failures = append(failures, name)
			continue
		}
		fmt.Printf("    translated %d package(s), %d file(s)\n", stats.Packages, stats.Files)
		var rc int
		var out string
		if name == "tree" {
			rc, out = runX(xroot, []string{"test", "./...", "-count=1"}, dst, timeout)
		} else {
			rc, out = runX(xroot, []string{"test", ".", "-count=1"}, dst, timeout)
		}
		if rc != 0 {
			fmt.Printf("FAIL %s: x test exited %d\n", name, rc)
			lines := strings.Split(strings.TrimRight(out, "\r\n"), "\n")
			if len(lines) > 40 {
				lines = lines[len(lines)-40:]
			}
			for _, ln := range lines {
				fmt.Println(ln)
			}
			failures = append(failures, name)
			continue
		}
		if name == "tree" {
			rc2, out2 := runX(xroot, []string{"run", "./app"}, dst, timeout)
			if rc2 != 0 || strings.TrimSpace(out2) != "HI 3 9" {
				fmt.Printf("FAIL %s: x run ./app rc=%d out=%q\n", name, rc2, strings.TrimSpace(out2))
				failures = append(failures, name)
				continue
			}
		}
		trimmed := strings.TrimSpace(out)
		last := "ok"
		if trimmed != "" {
			lines := strings.Split(trimmed, "\n")
			last = strings.TrimSpace(lines[len(lines)-1])
		}
		fmt.Printf("PASS %s: %s\n", name, last)
	}
	if len(failures) > 0 {
		fmt.Printf("\n%d fixture(s) failed: %s\n", len(failures), strings.Join(failures, ", "))
		return 1
	}
	fmt.Printf("\nAll %d fixture project(s) passed.\n", len(names))
	return 0
}
