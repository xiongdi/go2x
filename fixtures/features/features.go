// Feature coverage fixture for go2x.
package features

import (
	"errors"
	"fmt"
	"strings"
	. "math"
	"sync"
)

const (
	ModeA = iota
	ModeB
	ModeC
)

const (
	MaxItems = 8
	label    = "features"
)

var counter int
var ErrBad = errors.New("bad feature")
var lookup = map[string]int{"a": 1, "b": 2}

type Node struct {
	next  *Node
	prev  *Node
	Value int
	tag   string `json:"tag,omitempty"`
}

func (n *Node) Next() *Node {
	if n.next == nil {
		n.next = &Node{Value: n.Value + 1, prev: n}
	}
	return n.next
}

func (n *Node) Prev() *Node { return n.prev }

type Base struct {
	ID int
}

func (b Base) Describe() string { return fmt.Sprint("base:", b.ID) }

type Child struct {
	Base
	*Node
	Name string
}

func (c Child) String() string { return c.Describe() + ":" + c.Name }

type Describer interface {
	Describe() string
}

type Named interface {
	Describer
	NameOf() string
}

type item struct {
	name string
}

func (i item) Describe() string { return i.name }
func (i item) NameOf() string   { return i.name }

func classify(v any) string {
	switch x := v.(type) {
	case nil:
		return "nil"
	case int:
		return fmt.Sprintf("int:%d", x)
	case string:
		return "string:" + x
	case []byte:
		return fmt.Sprintf("bytes:%d", len(x))
	default:
		return "other"
	}
}

func kind(v any) string {
	switch v.(type) {
	case int:
		return "i"
	case error:
		return "e"
	default:
		return "?"
	}
}

type stringSet map[string]bool

func (s stringSet) remove(k string) {
	delete(s, k)
}

type Box[T any] struct {
	Val T
}

func (b Box[T]) Get() T { return b.Val }

func identity[T any](v T) T { return v }

func maxVal[T interface{ ~int | ~string }](a, b T) T {
	if a > b {
		return a
	}
	return b
}

func mapOps() int {
	m := make(map[string]int, 4)
	m["a"] = 1
	m["b"] = 2
	if v, ok := m["a"]; ok {
		m["c"] = v + 10
	}
	delete(m, "b")
	total := 0
	for k := range m {
		total += len(k)
	}
	for _, v := range m {
		total += v
	}
	for k, v := range m {
		total += len(k) + v
	}
	return total
}

func sliceOps() int {
	s := []int{1, 2, 3}
	s = append(s, 4)
	more := []int{5, 6}
	s = append(s, more...)
	s = append(s, 7, 8)
	dst := make([]int, 2, 5)
	n := copy(dst, s)
	t := s[1:4:5]
	arr := [3]int{1, 2, 3}
	arr2 := [...]int{4, 5}
	var arr3 [3]byte
	return n + len(dst) + cap(dst) + len(t) + arr[1] + len(arr2) + int(arr3[0])
}

func stringOps() int {
	s := "héllo"
	count := 0
	for _, r := range s {
		if r > 127 {
			count++
		}
	}
	for i, r := range s {
		if i >= 0 && r != 0 {
			count += 0
		}
	}
	bs := []byte(s)
	st := string(bs)
	var b strings.Builder
	b.WriteString(st)
	b.WriteByte('!')
	b.WriteRune('x')
	return len(b.String()) + count
}

func parallelSum(nums []int) int {
	ch := make(chan int, len(nums))
	var wg sync.WaitGroup
	for _, n := range nums {
		wg.Add(1)
		go func(v int) {
			defer wg.Done()
			ch <- v * v
		}(n)
	}
	wg.Wait()
	close(ch)
	sum := 0
	for v := range ch {
		sum += v
	}
	return sum
}

func selectOps() int {
	a := make(chan int, 1)
	b := make(chan int, 1)
	a <- 7
	select {
	case v := <-a:
		return v
	case v, ok := <-b:
		if ok {
			return v
		}
		return -1
	default:
		return 0
	}
}

func recvTwo(ch chan int) (int, bool) {
	v, ok := <-ch
	return v, ok
}

func labelOps(n int) int {
	total := 0
outer:
	for i := 0; i < n; i++ {
		for j := 0; j < n; j++ {
			if i*j > 4 {
				continue outer
			}
			if i+j > 6 {
				break outer
			}
			total++
		}
	}
	i := 0
again:
	i++
	if i < 3 {
		goto again
	}
	return total + i
}

func bitOps(x uint8) uint8 {
	y := x &^ 0x0f
	y &^= 0x03
	z := ^x
	z = (x << 1) | (x >> 1)
	return y + z
}

func sum(nums ...int) int {
	total := 0
	for _, n := range nums {
		total += n
	}
	return total
}

func closureOps() int {
	f := func(a, b int) int { return a + b }
	total := 0
	for i := 0; i < 4; i++ {
		total += f(i, i+1)
	}
	vals := []int{1, 2, 3}
	total += sum(vals...)
	total += sum(4, 5)
	return total
}

func named(a int) (x int, err error) {
	x = a * 2
	if a < 0 {
		err = ErrBad
		return
	}
	return
}

func namedUnused(a int) (x int, err error) {
	x = a + 1
	return x, nil
}

type MyError string

func (e MyError) Error() string { return "my:" + string(e) }

var errMy error = MyError("oops")

func ifaceOps(d Describer) string {
	if n, ok := d.(Named); ok {
		return n.NameOf()
	}
	return d.Describe()
}

func ptrOps() int {
	p := new(Node)
	p.Value = 5
	q := &Node{Value: 7}
	return p.Value + q.Value
}

func anonStruct() int {
	s := struct {
		A int
		b string
	}{A: 3, b: "x"}
	return s.A + len(s.b)
}

func mixedAssign() int {
	a := 1
	b, a := 2, 3
	return a + b
}

func dotOps() int {
	return int(Abs(-4))
}

func nextCounter() int {
	counter++
	return counter
}

func modeName(m int) string {
	switch m {
	case ModeA:
		return "A"
	case ModeB:
		return "B"
	default:
		return "C"
	}
}

func fallthroughOps(x int) int {
	total := 0
	switch x {
	case 1:
		total += 1
		fallthrough
	case 2:
		total += 10
		fallthrough
	case 3:
		total += 100
	default:
		total += 1000
	}
	return total
}

func typeSwitchDefault(v any) string {
	switch x := v.(type) {
	case int:
		return fmt.Sprintf("i%d", x)
	default:
		return fmt.Sprintf("def:%v", x)
	}
}

func newScalar() int {
	p := new(int)
	*p = 11
	return *p
}
