// Package helper lives in a directory named go.
package helper

// Add adds two ints.
func Add(a, b int) int { return a + b }

// Sum sums a slice.
func Sum(xs []int) int {
	t := 0
	for _, x := range xs {
		t += x
	}
	return t
}
