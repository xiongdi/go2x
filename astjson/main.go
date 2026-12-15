// AST JSON bridge for the X translator.
// Reads Go source text and prints a JSON encoding of the X parser AST.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"x/parser"
	"x/token"
)

func main() {
	if len(os.args) != 2 {
		fmt.fprintln(os.stderr, "usage: astjson <file.go>")
		os.exit(2)
	}
	filename := os.args[1]
	src, err := os.read_file(filename)
	if err != nil {
		fmt.fprintln(os.stderr, err)
		os.exit(1)
	}
	fset := token.new_file_set()
	f, err := parser.parse_file(fset, filename, src, parser.PARSE_COMMENTS|parser.SKIP_OBJECT_RESOLUTION)
	if err != nil {
		fmt.fprintln(os.stderr, err)
		os.exit(1)
	}
	out, err := json.marshal(f)
	if err != nil {
		fmt.fprintln(os.stderr, err)
		os.exit(1)
	}
	os.stdout.write(out)
	os.stdout.write([]byte("\n"))
}
