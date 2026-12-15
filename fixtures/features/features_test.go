package features

import (
	"testing"
)

func TestOps(t *testing.T) {
	if mapOps() != 28 {
		t.Fatalf("mapOps = %d", mapOps())
	}
	if sliceOps() != 2+2+5+3+2+2+0 {
		t.Fatalf("sliceOps = %d", sliceOps())
	}
	if stringOps() != 9 {
		t.Fatalf("stringOps = %d", stringOps())
	}
	if parallelSum([]int{1, 2, 3, 4}) != 30 {
		t.Fatalf("parallelSum = %d", parallelSum([]int{1, 2, 3, 4}))
	}
	if selectOps() != 7 {
		t.Fatalf("selectOps = %d", selectOps())
	}
	ch := make(chan int, 1)
	ch <- 9
	if v, ok := recvTwo(ch); !ok || v != 9 {
		t.Fatalf("recvTwo = %v, %v", v, ok)
	}
	if labelOps(4) != 16 {
		t.Fatalf("labelOps = %d", labelOps(4))
	}
	if bitOps(5) != 10 {
		t.Fatalf("bitOps = %d", bitOps(5))
	}
	if closureOps() != 31 {
		t.Fatalf("closureOps = %d", closureOps())
	}
	x, err := named(5)
	if x != 10 || err != nil {
		t.Fatalf("named = %v, %v", x, err)
	}
	_, err = named(-1)
	if err != ErrBad {
		t.Fatalf("named err = %v", err)
	}
	if y, e := namedUnused(4); y != 5 || e != nil {
		t.Fatalf("namedUnused = %v, %v", y, e)
	}
	if ifaceOps(item{"z"}) != "z" {
		t.Fatalf("ifaceOps = %s", ifaceOps(item{"z"}))
	}
	if errMy.Error() != "my:oops" {
		t.Fatalf("errMy = %s", errMy.Error())
	}
	if ptrOps() != 12 {
		t.Fatalf("ptrOps = %d", ptrOps())
	}
	if anonStruct() != 4 {
		t.Fatalf("anonStruct = %d", anonStruct())
	}
	if mixedAssign() != 5 {
		t.Fatalf("mixedAssign = %d", mixedAssign())
	}
	if dotOps() != 4 {
		t.Fatalf("dotOps = %d", dotOps())
	}
	if nextCounter() != 1 || nextCounter() != 2 {
		t.Fatalf("counter not mutable")
	}
	if modeName(ModeA) != "A" || modeName(ModeC) != "C" {
		t.Fatalf("modeName failed")
	}
}

func TestTypes(t *testing.T) {
	if classify(nil) != "nil" || classify(3) != "int:3" || classify("hi") != "string:hi" {
		t.Fatalf("classify basic failed")
	}
	if classify([]byte{1, 2}) != "bytes:2" || classify(3.5) != "other" {
		t.Fatalf("classify other failed")
	}
	if kind(1) != "i" || kind(ErrBad) != "e" || kind("x") != "?" {
		t.Fatalf("kind failed")
	}
	b := Box[int]{Val: 42}
	if b.Get() != 42 {
		t.Fatalf("Box.Get = %d", b.Get())
	}
	if identity[int](7) != 7 || identity("q") != "q" {
		t.Fatalf("identity failed")
	}
	if maxVal(3, 8) != 8 || maxVal("a", "z") != "z" {
		t.Fatalf("maxVal failed")
	}
	n := &Node{Value: 1}
	if n.Next().Value != 2 || n.Next().Value != 2 || n.next.Value != 2 {
		t.Fatalf("Node.Next failed")
	}
	if n.Next().prev != n {
		t.Fatalf("Node.prev failed")
	}
	c := Child{Base: Base{ID: 3}, Node: &Node{Value: 4}, Name: "kid"}
	if c.String() != "base:3:kid" || c.Describe() != "base:3" || c.ID != 3 || c.Node.Value != 4 {
		t.Fatalf("Child failed: %s", c.String())
	}
	_ = lookup
}

func TestMore(t *testing.T) {
	if fallthroughOps(1) != 111 || fallthroughOps(2) != 110 || fallthroughOps(3) != 100 || fallthroughOps(9) != 1000 {
		t.Fatalf("fallthroughOps failed: %d %d %d %d", fallthroughOps(1), fallthroughOps(2), fallthroughOps(3), fallthroughOps(9))
	}
	if typeSwitchDefault(3) != "i3" || typeSwitchDefault("x") != "def:x" {
		t.Fatalf("typeSwitchDefault failed: %s %s", typeSwitchDefault(3), typeSwitchDefault("x"))
	}
	if newScalar() != 11 {
		t.Fatalf("newScalar failed: %d", newScalar())
	}
}
