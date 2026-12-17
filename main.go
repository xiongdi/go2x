// go2x: one-shot Go -> X project translator.
//
// Usage:
//
//	go2x translate <src-dir> <dst-dir> [--xroot PATH] [--module PATH] [--no-patches] [--preserve-testdata] [-v]
//	go2x ast <file.go>
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"go2x/internal/project"
	"go2x/internal/xast"
)

func usage() {
	fmt.Println("usage: go2x translate <src-dir> <dst-dir> [--xroot PATH] [--module PATH] [--no-patches] [--preserve-testdata] [-v]")
	fmt.Println("       go2x ast <file.go>")
	fmt.Println()
	fmt.Println("By default, hand-fixed overlay files embedded in the binary are applied")
	fmt.Println("over the translated tree. --no-patches disables the overlay.")
}

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	if len(args) == 0 {
		usage()
		return 2
	}
	switch args[0] {
	case "translate":
		return runTranslate(args[1:])
	case "ast":
		if len(args) != 2 {
			fmt.Fprintln(os.Stderr, "usage: go2x ast <file.go>")
			return 2
		}
		node, err := xast.ParseFile(args[1])
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		enc := json.NewEncoder(os.Stdout)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(node); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		return 0
	case "-h", "--help", "help":
		usage()
		return 0
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", args[0])
		usage()
		return 2
	}
}

func runTranslate(args []string) int {
	var positional []string
	xroot := ""
	verbose := false
	noPatches := false
	preserveTestdata := false
	var moduleSet bool
	var moduleVal string
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "-v" || a == "--verbose":
			verbose = true
		case a == "--no-patches":
			noPatches = true
		case a == "--preserve-testdata":
			preserveTestdata = true
		case a == "--xroot":
			if i+1 >= len(args) {
				fmt.Fprintln(os.Stderr, "go2x translate: --xroot requires a value")
				return 2
			}
			i++
			xroot = args[i]
		case strings.HasPrefix(a, "--xroot="):
			xroot = strings.TrimPrefix(a, "--xroot=")
		case a == "--module":
			if i+1 >= len(args) {
				fmt.Fprintln(os.Stderr, "go2x translate: --module requires a value")
				return 2
			}
			i++
			moduleVal = args[i]
			moduleSet = true
		case strings.HasPrefix(a, "--module="):
			moduleVal = strings.TrimPrefix(a, "--module=")
			moduleSet = true
		case a == "-h" || a == "--help":
			usage()
			return 0
		case strings.HasPrefix(a, "-"):
			fmt.Fprintf(os.Stderr, "go2x translate: unknown option: %s\n", a)
			return 2
		default:
			positional = append(positional, a)
		}
	}
	if len(positional) != 2 {
		fmt.Fprintln(os.Stderr, "go2x translate: expected <src-dir> <dst-dir>")
		return 2
	}
	var modulePtr *string
	if moduleSet {
		modulePtr = &moduleVal
	}
	stats, err := project.TranslateWithOptions(positional[0], positional[1], project.Options{
		XRoot:            xroot,
		ModulePath:       modulePtr,
		Verbose:          verbose,
		NoPatches:        noPatches,
		PreserveTestdata: preserveTestdata,
	})
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	fmt.Printf("translated: %d package(s), %d file(s), %d module(s), %d patch(es)\n",
		stats.Packages, stats.Files, stats.Modules, stats.Patches)
	return 0
}
