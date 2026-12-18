// Command migrate drives the Go -> X migration of golang fork repositories.
//
// It keeps one work clone per repository under -migrate-dir, a pristine Go
// source tree with vendored dependencies under src/<repo>, the translated and
// hand-fixed X tree under out/<repo>, and a status ledger shared with go2x.
package main

import (
	"archive/tar"
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"sort"
	"strings"
)

const commitTrailer = "\n\nCo-Authored-By: Claude Code <noreply@anthropic.com>"

type RepoStatus struct {
	Category         string   `json:"category"`
	Batch            int      `json:"batch"`
	Module           string   `json:"module"`
	State            string   `json:"state"`
	UpstreamMaster   string   `json:"upstream_master"`
	XBranch          string   `json:"x_branch"`
	Vendor           []string `json:"vendor"`
	Patches          []string `json:"patches"`
	PreserveTestdata bool     `json:"preserve_testdata,omitempty"`
	PreserveVendor   bool     `json:"preserve_vendor,omitempty"`
	PreserveGoFiles  []string `json:"preserve_go_files,omitempty"`
	Notes            string   `json:"notes"`
	BlockedReason    string   `json:"blocked_reason"`
}

type Status struct {
	Repos map[string]*RepoStatus `json:"repos"`
}

type Config struct {
	MigrateDir string
	XRoot      string
	GoBin      string
	Go2xBin    string
	Go2xDir    string
	StatusPath string
	Timeout    string
}

func main() {
	cfg := Config{}
	flag.StringVar(&cfg.MigrateDir, "migrate-dir", "C:/Users/ixion/workspace/x-lang-org/_migrate", "migration work directory")
	flag.StringVar(&cfg.XRoot, "xroot", "C:/Users/ixion/workspace/x-lang-org/x-lang", "X toolchain root")
	flag.StringVar(&cfg.GoBin, "go", envOr("GO1275", "C:/Users/ixion/AppData/Local/Temp/go1275-be8911c5/go/bin/go.exe"), "Go 1.27.5 binary")
	flag.StringVar(&cfg.Go2xBin, "go2x", "C:/Users/ixion/workspace/xiongdi/go2x/go2x.exe", "go2x binary")
	flag.StringVar(&cfg.Go2xDir, "go2x-dir", "C:/Users/ixion/workspace/xiongdi/go2x", "go2x repository directory")
	flag.StringVar(&cfg.StatusPath, "status", "", "status ledger path (default <go2x-dir>/tools/migrate/status.json)")
	flag.StringVar(&cfg.Timeout, "timeout", "30m", "x test timeout")
	flag.Parse()
	if cfg.StatusPath == "" {
		cfg.StatusPath = filepath.Join(cfg.Go2xDir, "tools", "migrate", "status.json")
	}
	args := flag.Args()
	if len(args) == 0 {
		usage()
		os.Exit(2)
	}
	var err error
	switch args[0] {
	case "prepare":
		err = cfg.prepare(args[1:])
	case "translate":
		err = cfg.translate(args[1:], true)
	case "build":
		err = cfg.build(args[1:])
	case "test":
		err = cfg.test(args[1:])
	case "verify":
		err = cfg.verify(args[1:])
	case "reproduce":
		err = cfg.reproduce(args[1:])
	case "archive":
		err = cfg.archive(args[1:])
	case "publish":
		err = cfg.publish(args[1:])
	case "mirror":
		err = cfg.mirror(args[1:])
	case "set":
		err = cfg.set(args[1:])
	case "summary":
		err = cfg.summary()
	default:
		usage()
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "migrate:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Println(`usage: migrate [flags] <command> [args]

commands:
  prepare <repo>                 clone fork and extract origin/master to src/<repo>
  translate <repo>               go mod vendor + go2x translate to out/<repo>
  build <repo>                   x build ./... on out/<repo>
  test <repo>                    x test ./... on out/<repo>
  verify <repo>                  build then test
  reproduce <repo>               fresh translation must equal out/<repo>
  archive <repo> <target.x> [source.go]  archive fixed file into go2x patches
  publish <repo> [message]       commit out/<repo> on branch x and push
  mirror <repo>                  create remote branch x at master (non-Go repos)
  set <repo> <state> [reason]    update status ledger
  summary                        print status counts`)
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func (c *Config) workDir(repo string) string { return filepath.Join(c.MigrateDir, repo) }
func (c *Config) srcDir(repo string) string  { return filepath.Join(c.MigrateDir, "src", repo) }
func (c *Config) outDir(repo string) string  { return filepath.Join(c.MigrateDir, "out", repo) }

func (c *Config) loadStatus() (*Status, error) {
	data, err := os.ReadFile(c.StatusPath)
	if err != nil {
		return nil, err
	}
	st := &Status{}
	if err := json.Unmarshal(data, st); err != nil {
		return nil, err
	}
	if st.Repos == nil {
		st.Repos = map[string]*RepoStatus{}
	}
	return st, nil
}

func (c *Config) translateArgs(repo string) []string {
	args := []string{}
	if st, err := c.loadStatus(); err == nil {
		if rs := st.Repos[repo]; rs != nil && rs.PreserveTestdata {
			args = append(args, "--preserve-testdata")
		}
	}
	return args
}

func (c *Config) updateStatus(repo string, fn func(*RepoStatus)) error {
	st, err := c.loadStatus()
	if err != nil {
		return err
	}
	rs := st.Repos[repo]
	if rs == nil {
		return fmt.Errorf("repo %q missing from status ledger", repo)
	}
	fn(rs)
	out, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(c.StatusPath), 0777); err != nil {
		return err
	}
	return os.WriteFile(c.StatusPath, append(out, '\n'), 0666)
}

func runCmd(dir string, env []string, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	if dir != "" {
		cmd.Dir = dir
	}
	if len(env) > 0 {
		cmd.Env = append(os.Environ(), env...)
	}
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func mustRepoArg(args []string, usage string) (string, error) {
	if len(args) != 1 {
		return "", errors.New(usage)
	}
	return args[0], nil
}

func parseModule(gomod string) string {
	for _, line := range strings.Split(strings.ReplaceAll(gomod, "\r\n", "\n"), "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "module ") || strings.HasPrefix(line, "module\t") {
			rest := strings.TrimSpace(line[len("module"):])
			if i := strings.Index(rest, "//"); i >= 0 {
				rest = strings.TrimSpace(rest[:i])
			}
			return strings.Trim(rest, `"`)
		}
	}
	return ""
}

func listVendorModules(vendorDir string) []string {
	data, err := os.ReadFile(filepath.Join(vendorDir, "modules.txt"))
	if err != nil {
		return nil
	}
	var mods []string
	seen := map[string]bool{}
	for _, line := range strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n") {
		if !strings.HasPrefix(line, "# ") {
			continue
		}
		fields := strings.Fields(line[2:])
		if len(fields) == 0 {
			continue
		}
		if !seen[fields[0]] {
			seen[fields[0]] = true
			mods = append(mods, fields[0])
		}
	}
	return mods
}

func (c *Config) prepare(args []string) error {
	repo, err := mustRepoArg(args, "prepare <repo>")
	if err != nil {
		return err
	}
	wd := c.workDir(repo)
	if _, err := os.Stat(filepath.Join(wd, ".git")); err != nil {
		if out, err := runCmd("", nil, "git", "clone", "https://github.com/x-lang-org/"+repo+".git", wd); err != nil {
			return fmt.Errorf("git clone: %v: %s", err, out)
		}
	}
	if out, err := runCmd(wd, nil, "git", "fetch", "origin", "master", "--quiet"); err != nil {
		return fmt.Errorf("git fetch: %v: %s", err, out)
	}
	if out, err := runCmd(wd, nil, "git", "checkout", "-B", "x", "origin/master", "--quiet"); err != nil {
		return fmt.Errorf("git checkout x: %v: %s", err, out)
	}
	shaOut, err := runCmd(wd, nil, "git", "rev-parse", "origin/master")
	if err != nil {
		return fmt.Errorf("git rev-parse: %v: %s", err, shaOut)
	}
	sha := strings.TrimSpace(shaOut)
	archive, err := exec.Command("git", "-C", wd, "-c", "core.autocrlf=false", "-c", "core.eol=lf", "archive", "origin/master").Output()
	if err != nil {
		return fmt.Errorf("git archive: %v", err)
	}
	src := c.srcDir(repo)
	if err := os.RemoveAll(src); err != nil {
		return err
	}
	if err := os.MkdirAll(src, 0777); err != nil {
		return err
	}
	if err := extractTar(bytes.NewReader(archive), src); err != nil {
		return fmt.Errorf("extract archive: %v", err)
	}
	module := ""
	if data, err := os.ReadFile(filepath.Join(src, "go.mod")); err == nil {
		module = parseModule(string(data))
	}
	if err := c.updateStatus(repo, func(rs *RepoStatus) {
		rs.UpstreamMaster = sha
		if rs.Module == "" || rs.Module != "std" {
			if module != "" {
				rs.Module = module
			}
		}
		if rs.State == "pending" || rs.State == "" {
			rs.State = "prepared"
		}
	}); err != nil {
		return err
	}
	fmt.Printf("prepared %s at %s (module %s)\n", repo, sha, module)
	return nil
}

func extractTar(r io.Reader, dst string) error {
	tr := tar.NewReader(r)
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		name := filepath.FromSlash(hdr.Name)
		if name == "" || name == "." {
			continue
		}
		target := filepath.Join(dst, name)
		rel, err := filepath.Rel(dst, target)
		if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return fmt.Errorf("tar entry escapes destination: %s", hdr.Name)
		}
		switch hdr.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(target, 0777); err != nil {
				return err
			}
		case tar.TypeReg, tar.TypeRegA:
			if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
				return err
			}
			mode := os.FileMode(hdr.Mode).Perm()
			if mode == 0 {
				mode = 0666
			}
			f, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, mode)
			if err != nil {
				return err
			}
			if _, err := io.Copy(f, tr); err != nil {
				f.Close()
				return err
			}
			if err := f.Close(); err != nil {
				return err
			}
		case tar.TypeSymlink:
			if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
				return err
			}
			_ = os.Remove(target)
			if err := os.Symlink(hdr.Linkname, target); err != nil {
				return err
			}
		}
	}
}

func normalizeLF(root string) error {
	return filepath.Walk(root, func(p string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() {
			return err
		}
		switch filepath.Ext(p) {
		case ".x", ".mod", ".sum", ".work":
		default:
			return nil
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		if !bytes.Contains(data, []byte("\r\n")) {
			return nil
		}
		return os.WriteFile(p, bytes.ReplaceAll(data, []byte("\r\n"), []byte("\n")), info.Mode().Perm())
	})
}

func (c *Config) translate(args []string, resetOut bool) error {
	repo, err := mustRepoArg(args, "translate <repo>")
	if err != nil {
		return err
	}
	src := c.srcDir(repo)
	if _, err := os.Stat(src); err != nil {
		return fmt.Errorf("source tree %s missing; run prepare first", src)
	}
	if _, err := os.Stat(filepath.Join(src, "go.mod")); err == nil {
		env := []string{
			"GOTOOLCHAIN=local",
			"GOFLAGS=-mod=mod",
			"GOWORK=off",
		}
		preserveVendor := false
		if st, err := c.loadStatus(); err == nil {
			if rs := st.Repos[repo]; rs != nil {
				preserveVendor = rs.PreserveVendor
			}
		}
		savedVendor := filepath.Join(c.MigrateDir, ".vendor-preserve-"+repo)
		saved := false
		if preserveVendor {
			if st, err := os.Stat(filepath.Join(src, "vendor")); err == nil && st.IsDir() {
				if err := os.RemoveAll(savedVendor); err != nil {
					return err
				}
				if err := copyTree(filepath.Join(src, "vendor"), savedVendor); err != nil {
					return err
				}
				saved = true
			}
		}
		out, err := runCmd(src, env, c.GoBin, "mod", "vendor")
		if saved {
			if err == nil {
				// Restore the upstream copy of the Go command and the old
				// internal packages it needs, relocated under
				// vendor/cmd/go/internal so they cannot collide with the X
				// standard library packages of the same canonical import path.
				vendorDst := filepath.Join(src, "vendor")
				cmdGoSrc := filepath.Join(savedVendor, "cmd", "go")
				if _, stErr := os.Stat(cmdGoSrc); stErr == nil {
					if err2 := copyTree(cmdGoSrc, filepath.Join(vendorDst, "cmd", "go")); err2 != nil {
						err = err2
						out = ""
					}
				}
				for _, n := range []string{"browser", "buildid", "test2json"} {
					p := filepath.Join(savedVendor, "cmd", "internal", n)
					if _, stErr := os.Stat(p); stErr == nil {
						if err2 := copyTree(p, filepath.Join(vendorDst, "cmd", "go", "internal", n)); err2 != nil {
							err = err2
							out = ""
						}
					}
				}
				for _, n := range []string{"race", "singleflight", "testenv"} {
					p := filepath.Join(savedVendor, "internal", n)
					if _, stErr := os.Stat(p); stErr == nil {
						if err2 := copyTree(p, filepath.Join(vendorDst, "cmd", "go", "internal", n)); err2 != nil {
							err = err2
							out = ""
						}
					}
				}
				if err == nil {
					if err2 := rewritePreservedVendorImports(filepath.Join(vendorDst, "cmd", "go")); err2 != nil {
						err = err2
						out = ""
					}
				}
			}
			_ = os.RemoveAll(savedVendor)
		}
		if err != nil {
			return fmt.Errorf("go mod vendor: %v: %s", err, out)
		}
	}
	out := c.outDir(repo)
	if resetOut {
		if err := os.RemoveAll(out); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Dir(out), 0777); err != nil {
		return err
	}
	trArgs := append([]string{"translate", src, out, "--xroot", c.XRoot}, c.translateArgs(repo)...)
	trOut, err := runCmd("", nil, c.Go2xBin, trArgs...)
	if err != nil {
		return fmt.Errorf("go2x translate: %v: %s", err, trOut)
	}
	if err := normalizeLF(out); err != nil {
		return err
	}
	if st, stErr := c.loadStatus(); stErr == nil {
		if rs := st.Repos[repo]; rs != nil {
			for _, spec := range rs.PreserveGoFiles {
				srcRel, dstRel := spec, spec
				if i := strings.Index(spec, "=>"); i >= 0 {
					srcRel = strings.TrimSpace(spec[:i])
					dstRel = strings.TrimSpace(spec[i+2:])
				}
				srcRel = filepath.ToSlash(srcRel)
				dstRel = filepath.ToSlash(dstRel)
				data, rerr := os.ReadFile(filepath.Join(src, filepath.FromSlash(srcRel)))
				if rerr != nil {
					return fmt.Errorf("copy preserved go file %s: %v", srcRel, rerr)
				}
				dst := filepath.Join(out, filepath.FromSlash(dstRel))
				if mkerr := os.MkdirAll(filepath.Dir(dst), 0777); mkerr != nil {
					return mkerr
				}
				if werr := os.WriteFile(dst, data, 0666); werr != nil {
					return werr
				}
			}
		}
	}
	module := ""
	if data, err := os.ReadFile(filepath.Join(src, "go.mod")); err == nil {
		module = parseModule(string(data))
	}
	vendor := listVendorModules(filepath.Join(src, "vendor"))
	err = c.updateStatus(repo, func(rs *RepoStatus) {
		if rs.Module == "" || rs.Module != "std" {
			rs.Module = module
		}
		rs.Vendor = vendor
		switch rs.State {
		case "pending", "prepared", "translated":
			rs.State = "translated"
		}
	})
	if err != nil {
		return err
	}
	fmt.Printf("%s: %s", repo, trOut)
	return nil
}

func rewritePreservedVendorImports(root string) error {
	repl := strings.NewReplacer(
		`"cmd/internal/browser"`, `"cmd/go/internal/browser"`,
		`"cmd/internal/buildid"`, `"cmd/go/internal/buildid"`,
		`"cmd/internal/test2json"`, `"cmd/go/internal/test2json"`,
		`"internal/race"`, `"cmd/go/internal/race"`,
		`"internal/singleflight"`, `"cmd/go/internal/singleflight"`,
		`"internal/testenv"`, `"cmd/go/internal/testenv"`,
	)
	return filepath.Walk(root, func(p string, info os.FileInfo, err error) error {
		if err != nil || info == nil || info.IsDir() || !strings.HasSuffix(p, ".go") {
			return err
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		updated := []byte(repl.Replace(string(data)))
		if bytes.Equal(data, updated) {
			return nil
		}
		return os.WriteFile(p, updated, info.Mode().Perm())
	})
}

func (c *Config) xEnv(repo string) []string {
	pathVal := filepath.Dir(c.GoBin) + string(os.PathListSeparator) +
		filepath.Join(c.XRoot, "bin") + string(os.PathListSeparator) + os.Getenv("PATH")
	return []string{
		"XROOT=" + filepath.ToSlash(c.XRoot),
		"XTOOLCHAIN=local",
		"CGO_ENABLED=0",
		// The translated tests spawn the Go toolchain on Go fixtures; make
		// runtime.GOROOT() agree with `go env GOROOT`.
		"GOROOT=" + filepath.ToSlash(filepath.Dir(filepath.Dir(c.GoBin))),
		"XCACHE=" + filepath.ToSlash(filepath.Join(c.MigrateDir, "cache", repo)),
		"PATH=" + pathVal,
	}
}

func (c *Config) runX(repo, logName string, args ...string) error {
	out := c.outDir(repo)
	if _, err := os.Stat(out); err != nil {
		return fmt.Errorf("out tree missing: %s", out)
	}
	xbin := filepath.Join(c.XRoot, "bin", "x.exe")
	logDir := filepath.Join(c.MigrateDir, "logs")
	_ = os.MkdirAll(logDir, 0777)
	logPath := filepath.Join(logDir, repo+"-"+logName+".log")
	cmd := exec.Command(xbin, args...)
	cmd.Dir = out
	cmd.Env = append(os.Environ(), c.xEnv(repo)...)
	var buf bytes.Buffer
	cmd.Stdout = &buf
	cmd.Stderr = &buf
	err := cmd.Run()
	_ = os.WriteFile(logPath, buf.Bytes(), 0666)
	if err != nil {
		tail := lastLines(buf.String(), 80)
		return fmt.Errorf("x %s failed (%v), log %s:\n%s", strings.Join(args, " "), err, logPath, tail)
	}
	fmt.Printf("%s: x %s ok (%s)\n", repo, strings.Join(args[:min(2, len(args))], " "), logPath)
	return nil
}

func lastLines(s string, n int) string {
	lines := strings.Split(strings.TrimRight(s, "\n"), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func (c *Config) build(args []string) error {
	repo, err := mustRepoArg(args, "build <repo>")
	if err != nil {
		return err
	}
	if err := c.runX(repo, "build", "build", "./..."); err != nil {
		return err
	}
	return c.updateStatus(repo, func(rs *RepoStatus) {
		if rs.State == "pending" || rs.State == "prepared" || rs.State == "translated" {
			rs.State = "build-ok"
		}
	})
}

func (c *Config) test(args []string) error {
	repo, err := mustRepoArg(args, "test <repo>")
	if err != nil {
		return err
	}
	if err := c.runX(repo, "test", "test", "./...", "-count=1", "-timeout", c.Timeout); err != nil {
		return err
	}
	return c.updateStatus(repo, func(rs *RepoStatus) {
		if rs.State != "published" && rs.State != "mirrored" {
			rs.State = "test-ok"
		}
	})
}

func (c *Config) verify(args []string) error {
	repo, err := mustRepoArg(args, "verify <repo>")
	if err != nil {
		return err
	}
	if err := c.build([]string{repo}); err != nil {
		return err
	}
	return c.test([]string{repo})
}

func compareTrees(a, b string) ([]string, error) {
	collect := func(root string) (map[string]bool, error) {
		files := map[string]bool{}
		err := filepath.Walk(root, func(p string, info os.FileInfo, err error) error {
			if err != nil || info == nil || info.IsDir() {
				return err
			}
			rel, err := filepath.Rel(root, p)
			if err != nil {
				return err
			}
			files[filepath.ToSlash(rel)] = true
			return nil
		})
		return files, err
	}
	fa, err := collect(a)
	if err != nil {
		return nil, err
	}
	fb, err := collect(b)
	if err != nil {
		return nil, err
	}
	var diffs []string
	all := map[string]bool{}
	for k := range fa {
		all[k] = true
	}
	for k := range fb {
		all[k] = true
	}
	for rel := range all {
		if !fa[rel] || !fb[rel] {
			diffs = append(diffs, rel+" (only on one side)")
			continue
		}
		da, err := os.ReadFile(filepath.Join(a, filepath.FromSlash(rel)))
		if err != nil {
			return nil, err
		}
		db, err := os.ReadFile(filepath.Join(b, filepath.FromSlash(rel)))
		if err != nil {
			return nil, err
		}
		if !bytes.Equal(da, db) {
			diffs = append(diffs, rel+" (content differs)")
		}
	}
	sort.Strings(diffs)
	return diffs, nil
}

func (c *Config) reproduce(args []string) error {
	repo, err := mustRepoArg(args, "reproduce <repo>")
	if err != nil {
		return err
	}
	repro := filepath.Join(c.MigrateDir, "repro", repo)
	if err := os.RemoveAll(repro); err != nil {
		return err
	}
	trArgs := append([]string{"translate", c.srcDir(repo), repro, "--xroot", c.XRoot}, c.translateArgs(repo)...)
	if out, err := runCmd("", nil, c.Go2xBin, trArgs...); err != nil {
		return fmt.Errorf("go2x translate: %v: %s", err, out)
	}
	if err := normalizeLF(repro); err != nil {
		return err
	}
	diffs, err := compareTrees(c.outDir(repo), repro)
	if err != nil {
		return err
	}
	if len(diffs) > 0 {
		for _, d := range diffs {
			fmt.Println("diff:", d)
		}
		return fmt.Errorf("%d difference(s); archive fixes into go2x patches", len(diffs))
	}
	fmt.Printf("%s: fresh translation matches out/%s\n", repo, repo)
	return nil
}

func (c *Config) archive(args []string) error {
	if len(args) < 2 || len(args) > 3 {
		return errors.New("archive <repo> <target.x|target.s> [source.go|source.s]")
	}
	repo, targetRel := args[0], filepath.ToSlash(args[1])
	sourceRel := ""
	if len(args) == 3 {
		sourceRel = filepath.ToSlash(args[2])
	} else if strings.HasSuffix(targetRel, ".x") {
		sourceRel = strings.TrimSuffix(targetRel, ".x") + ".go"
	} else if strings.HasSuffix(targetRel, ".s") {
		sourceRel = targetRel
	}
	if !strings.HasSuffix(targetRel, ".x") && !strings.HasSuffix(targetRel, ".s") {
		return fmt.Errorf("target %q is not an .x or .s file", targetRel)
	}
	srcFile := filepath.Join(c.outDir(repo), filepath.FromSlash(targetRel))
	data, err := os.ReadFile(srcFile)
	if err != nil {
		return fmt.Errorf("read fixed file: %v", err)
	}
	if strings.HasSuffix(targetRel, ".x") {
		data = bytes.ReplaceAll(data, []byte("\r\n"), []byte("\n"))
	}
	module := ""
	moduleDir := path.Dir(sourceRel)
	for {
		if d, err := os.ReadFile(filepath.Join(c.srcDir(repo), filepath.FromSlash(moduleDir), "go.mod")); err == nil {
			module = parseModule(string(d))
			if module != "" {
				break
			}
		}
		if moduleDir == "." || moduleDir == "" || moduleDir == "/" {
			break
		}
		parent := path.Dir(moduleDir)
		if parent == moduleDir {
			break
		}
		moduleDir = parent
	}
	if module == "" {
		if d, err := os.ReadFile(filepath.Join(c.srcDir(repo), "go.mod")); err == nil {
			module = parseModule(string(d))
		}
	}
	if module == "" {
		return fmt.Errorf("cannot determine module path for %s", repo)
	}
	fileRel := path.Join(module, targetRel)
	dstFile := filepath.Join(c.Go2xDir, "patches", "files", filepath.FromSlash(fileRel))
	if err := os.MkdirAll(filepath.Dir(dstFile), 0777); err != nil {
		return err
	}
	if err := os.WriteFile(dstFile, data, 0666); err != nil {
		return err
	}
	manifestPath := filepath.Join(c.Go2xDir, "patches", "manifest.json")
	mdata, err := os.ReadFile(manifestPath)
	if err != nil {
		return err
	}
	var mf struct {
		Patches []struct {
			Module string `json:"module"`
			Source string `json:"source"`
			Target string `json:"target"`
			File   string `json:"file"`
		} `json:"patches"`
	}
	if err := json.Unmarshal(mdata, &mf); err != nil {
		return err
	}
	exists := false
	for _, p := range mf.Patches {
		if p.Module == module && p.Source == sourceRel && p.Target == targetRel {
			exists = true
			if p.File != fileRel {
				return fmt.Errorf("existing manifest entry for %s uses file %q, expected %q", sourceRel, p.File, fileRel)
			}
			break
		}
	}
	if !exists {
		body := strings.TrimRight(string(mdata), "\n")
		idx := strings.LastIndex(body, "\n  ]\n}")
		if idx < 0 {
			return errors.New("manifest.json does not end with expected patches array")
		}
		q := func(s string) string {
			b, _ := json.Marshal(s)
			return string(b)
		}
		block := "    {\n" +
			"      \"module\": " + q(module) + ",\n" +
			"      \"source\": " + q(sourceRel) + ",\n" +
			"      \"target\": " + q(targetRel) + ",\n" +
			"      \"file\": " + q(fileRel) + "\n" +
			"    }"
		newBody := body[:idx] + ",\n" + block + "\n  ]\n}" + "\n"
		if err := os.WriteFile(manifestPath, []byte(newBody), 0666); err != nil {
			return err
		}
	}
	if err := c.updateStatus(repo, func(rs *RepoStatus) {
		found := false
		for _, p := range rs.Patches {
			if p == sourceRel {
				found = true
				break
			}
		}
		if !found {
			rs.Patches = append(rs.Patches, sourceRel)
		}
	}); err != nil {
		return err
	}
	fmt.Printf("archived %s -> patches/files/%s (module %s, source %s)\n", targetRel, fileRel, module, sourceRel)
	fmt.Println("rebuild go2x: go build -o go2x.exe .")
	return nil
}

func copyTree(src, dst string) error {
	return filepath.Walk(src, func(p string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, p)
		if err != nil {
			return err
		}
		if rel == "." {
			return nil
		}
		target := filepath.Join(dst, rel)
		if info.IsDir() {
			return os.MkdirAll(target, 0777)
		}
		if info.Mode()&os.ModeSymlink != 0 {
			link, err := os.Readlink(p)
			if err != nil {
				return err
			}
			_ = os.Remove(target)
			return os.Symlink(link, target)
		}
		in, err := os.Open(p)
		if err != nil {
			return err
		}
		defer in.Close()
		if err := os.MkdirAll(filepath.Dir(target), 0777); err != nil {
			return err
		}
		out, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, info.Mode().Perm())
		if err != nil {
			return err
		}
		if _, err := io.Copy(out, in); err != nil {
			out.Close()
			return err
		}
		return out.Close()
	})
}

func (c *Config) publish(args []string) error {
	if len(args) < 1 || len(args) > 2 {
		return errors.New("publish <repo> [message]")
	}
	repo := args[0]
	msg := "x: translate to X with go2x"
	if len(args) == 2 {
		msg = args[1]
	}
	wd := c.workDir(repo)
	out := c.outDir(repo)
	if _, err := os.Stat(out); err != nil {
		return fmt.Errorf("out tree missing: %s", out)
	}
	if _, err := os.Stat(filepath.Join(wd, ".git")); err != nil {
		if err := c.prepare([]string{repo}); err != nil {
			return err
		}
	}
	if o, err := runCmd(wd, nil, "git", "fetch", "origin", "master", "--quiet"); err != nil {
		return fmt.Errorf("git fetch: %v: %s", err, o)
	}
	if o, err := runCmd(wd, nil, "git", "update-ref", "refs/heads/x", "origin/master"); err != nil {
		return fmt.Errorf("git update-ref x: %v: %s", err, o)
	}
	if o, err := runCmd(wd, nil, "git", "symbolic-ref", "HEAD", "refs/heads/x"); err != nil {
		return fmt.Errorf("git symbolic-ref HEAD: %v: %s", err, o)
	}
	// Populate the index from the base tree without checking out blobs; the
	// working tree is replaced by out/ below. This also supports partial
	// (blobless) clones of large repositories.
	if o, err := runCmd(wd, nil, "git", "read-tree", "origin/master"); err != nil {
		return fmt.Errorf("git read-tree: %v: %s", err, o)
	}
	entries, err := os.ReadDir(wd)
	if err != nil {
		return err
	}
	for _, ent := range entries {
		if ent.Name() == ".git" {
			continue
		}
		if err := os.RemoveAll(filepath.Join(wd, ent.Name())); err != nil {
			return err
		}
	}
	if err := copyTree(out, wd); err != nil {
		return err
	}
	if o, err := runCmd(wd, nil, "git", "add", "-A"); err != nil {
		return fmt.Errorf("git add: %v: %s", err, o)
	}
	if o, err := runCmd(wd, nil, "git", "commit", "-m", msg+commitTrailer); err != nil {
		return fmt.Errorf("git commit: %v: %s", err, o)
	}
	shaOut, err := runCmd(wd, nil, "git", "rev-parse", "HEAD")
	if err != nil {
		return fmt.Errorf("git rev-parse: %v: %s", err, shaOut)
	}
	sha := strings.TrimSpace(shaOut)
	if o, err := runCmd(wd, nil, "git", "push", "origin", "x"); err != nil {
		return fmt.Errorf("git push: %v: %s", err, o)
	}
	masterOut, _ := runCmd(wd, nil, "git", "rev-parse", "origin/master")
	master := strings.TrimSpace(masterOut)
	if err := c.updateStatus(repo, func(rs *RepoStatus) {
		rs.XBranch = sha
		rs.UpstreamMaster = master
		rs.State = "published"
	}); err != nil {
		return err
	}
	fmt.Printf("published %s branch x at %s\n", repo, sha)
	return nil
}

func (c *Config) mirror(args []string) error {
	repo, err := mustRepoArg(args, "mirror <repo>")
	if err != nil {
		return err
	}
	lsOut, err := runCmd("", nil, "git", "ls-remote", "https://github.com/x-lang-org/"+repo+".git", "refs/heads/master")
	if err != nil {
		return fmt.Errorf("git ls-remote: %v: %s", err, lsOut)
	}
	fields := strings.Fields(lsOut)
	if len(fields) == 0 {
		return fmt.Errorf("no master ref for %s", repo)
	}
	sha := fields[0]
	// Create branch x at the same commit via GitHub API (idempotent).
	apiOut, apiErr := runCmd("", nil, "gh", "api", "-X", "POST",
		"repos/x-lang-org/"+repo+"/git/refs",
		"-f", "ref=refs/heads/x", "-f", "sha="+sha)
	if apiErr != nil && !strings.Contains(apiOut, "already exists") && !strings.Contains(apiOut, "Reference already exists") {
		return fmt.Errorf("gh api create ref: %v: %s", apiErr, apiOut)
	}
	if err := c.updateStatus(repo, func(rs *RepoStatus) {
		rs.UpstreamMaster = sha
		rs.XBranch = sha
		rs.State = "mirrored"
	}); err != nil {
		return err
	}
	fmt.Printf("mirrored %s branch x -> %s\n", repo, sha)
	return nil
}

func (c *Config) set(args []string) error {
	if len(args) < 2 {
		return errors.New("set <repo> <state> [reason]")
	}
	repo, state := args[0], args[1]
	reason := strings.Join(args[2:], " ")
	if err := c.updateStatus(repo, func(rs *RepoStatus) {
		rs.State = state
		if state == "blocked" {
			rs.BlockedReason = reason
		} else if reason != "" {
			rs.Notes = reason
		}
	}); err != nil {
		return err
	}
	fmt.Printf("%s: state=%s %s\n", repo, state, reason)
	return nil
}

func (c *Config) summary() error {
	st, err := c.loadStatus()
	if err != nil {
		return err
	}
	counts := map[string]int{}
	var names []string
	for n := range st.Repos {
		names = append(names, n)
	}
	sort.Strings(names)
	var blocked []string
	for _, n := range names {
		rs := st.Repos[n]
		counts[rs.State]++
		if rs.State == "blocked" {
			blocked = append(blocked, n+": "+rs.BlockedReason)
		}
	}
	fmt.Printf("total %d\n", len(names))
	var states []string
	for s := range counts {
		states = append(states, s)
	}
	sort.Strings(states)
	for _, s := range states {
		fmt.Printf("  %-12s %d\n", s, counts[s])
	}
	for _, b := range blocked {
		fmt.Println("blocked:", b)
	}
	return nil
}
