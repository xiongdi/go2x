// Command app exercises local module imports.
package main

import (
	"fmt"

	"example.com/tree/go/helper"
	"example.com/tree/gofmt"
)

func main() {
	fmt.Println(formatter.Upper("hi"), helper.Add(1, 2), helper.Sum([]int{4, 5}))
}
