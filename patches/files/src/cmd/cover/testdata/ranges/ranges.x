module main

import fmt

function main() {
«	fmt::println("Start")
	let x = 42
»
	// This is a regular comment
«	let mutable y = 0
	fmt::println("After comment")
»
	// Multiple comment lines
	// fmt.Println("commented code")
	// TODO: implement this later

«	fmt::println("After multiple comments")
»
	/* block comment */

«	fmt::println("After block comment")
	let mutable z = 0
»
	«if x > 0 {»
«		y = x * 2
»	} else {
«		y = x - 2
»	}

«	z = 5
»
	/* Multiline block
	comment spanning
	several lines */

«	let mutable z1 = 0
»
«	z1 = 1 /* inline comment
»	spanning lines
«	end */ z1 = 2
»
«	z1 = 3; /* // */ z1 = 4
»
«	z1 = 5 /* //
»	//
«	// */ z1 = 6
»
	/*
«	*/ z1 = 7 /*
»	*/

«	z1 = 8/*
»	*/ /* comment
«	*/z1 = 9
»
«	/* before */ z1 = 10
	/* before */ z1 = 10 /* after */
	             z1 = 10 /* after */
»
«	fmt::printf("Result: %d\n", z)
	fmt::printf("Result: %d\n", z1)
»
«	let mutable s = `This is a multi-line raw string
	// fake comment on line 2
	/* and fake comment on line 3 */
	and other`
»
«	s = `another multiline string
	` // another trap
»
«	fmt::printf("%s", s)
»
	// More comments to exclude
	// for i := 0; i < 10; i++ {
	//   fmt.Printf("Loop %d", i)
	// }

«	fmt::printf("Result: %d\n", y)»
	// end comment
}

function empty() {

}

function single_block() {
«	fmt::printf("ResultSomething")
»}

function just_comment() {
	// comment
}

function just_multiline_comment() {
	/* comment
	again
	until here */
}

function const_block() {
«	// const (
		const A = 1

		const B = 2
	// )
	fmt::printf("A=%d B=%d", A, B)
»}

function composite_lit() {
«	let m: {string: integer} = {
		"a": 1,
»	}
«	fmt::println(m)
»}
