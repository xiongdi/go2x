package helper

import "testing"

func TestAdd(t *testing.T) {
	if Add(2, 3) != 5 || Sum([]int{1, 2, 3}) != 6 {
		t.Fatalf("bad helper result")
	}
}
