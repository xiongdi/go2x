// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module bpf

import fmt
import os
import reflect
import strconv
import strings
import testing

// This is a direct translation of the program in
// testdata/all_instructions.txt.
let all_instructions = ([Instruction]) { LoadConstant { dst: REG_A, val: 42 }, LoadConstant { dst: REG_X, val: 42 }, LoadScratch { dst: REG_A, n: 3 }, LoadScratch { dst: REG_X, n: 3 }, LoadAbsolute { off: 42, size: 1 }, LoadAbsolute { off: 42, size: 2 }, LoadAbsolute { off: 42, size: 4 }, LoadIndirect { off: 42, size: 1 }, LoadIndirect { off: 42, size: 2 }, LoadIndirect { off: 42, size: 4 }, LoadMemShift { off: 42 }, LoadExtension { num: EXT_LEN }, LoadExtension { num: EXT_PROTO }, LoadExtension { num: EXT_TYPE }, LoadExtension { num: EXT_RAND }, StoreScratch { src: REG_A, n: 3 }, StoreScratch { src: REG_X, n: 3 }, ALUOpConstant { op: ALU_OP_ADD, val: 42 }, ALUOpConstant { op: ALU_OP_SUB, val: 42 }, ALUOpConstant { op: ALU_OP_MUL, val: 42 }, ALUOpConstant { op: ALU_OP_DIV, val: 42 }, ALUOpConstant { op: ALU_OP_OR, val: 42 }, ALUOpConstant { op: ALU_OP_AND, val: 42 }, ALUOpConstant { op: ALU_OP_SHIFT_LEFT, val: 42 }, ALUOpConstant { op: ALU_OP_SHIFT_RIGHT, val: 42 }, ALUOpConstant { op: ALU_OP_MOD, val: 42 }, ALUOpConstant { op: ALU_OP_XOR, val: 42 }, ALUOpX { op: ALU_OP_ADD }, ALUOpX { op: ALU_OP_SUB }, ALUOpX { op: ALU_OP_MUL }, ALUOpX { op: ALU_OP_DIV }, ALUOpX { op: ALU_OP_OR }, ALUOpX { op: ALU_OP_AND }, ALUOpX { op: ALU_OP_SHIFT_LEFT }, ALUOpX { op: ALU_OP_SHIFT_RIGHT }, ALUOpX { op: ALU_OP_MOD }, ALUOpX { op: ALU_OP_XOR }, NegateA {}, Jump { skip: 17 }, JumpIf { cond: JUMP_EQUAL, val: 42, skip_true: 15, skip_false: 16 }, JumpIf { cond: JUMP_NOT_EQUAL, val: 42, skip_true: 15 }, JumpIf { cond: JUMP_LESS_THAN, val: 42, skip_true: 14 }, JumpIf { cond: JUMP_LESS_OR_EQUAL, val: 42, skip_true: 13 }, JumpIf { cond: JUMP_GREATER_THAN, val: 42, skip_true: 11, skip_false: 12 }, JumpIf { cond: JUMP_GREATER_OR_EQUAL, val: 42, skip_true: 10, skip_false: 11 }, JumpIf { cond: JUMP_BITS_SET, val: 42, skip_true: 9, skip_false: 10 }, JumpIfX { cond: JUMP_EQUAL, skip_true: 8, skip_false: 9 }, JumpIfX { cond: JUMP_NOT_EQUAL, skip_true: 8 }, JumpIfX { cond: JUMP_LESS_THAN, skip_true: 7 }, JumpIfX { cond: JUMP_LESS_OR_EQUAL, skip_true: 6 }, JumpIfX { cond: JUMP_GREATER_THAN, skip_true: 4, skip_false: 5 }, JumpIfX { cond: JUMP_GREATER_OR_EQUAL, skip_true: 3, skip_false: 4 }, JumpIfX { cond: JUMP_BITS_SET, skip_true: 2, skip_false: 3 }, TAX {}, TXA {}, RetA {}, RetConstant { val: 42 } }

let all_instructions_expected = "testdata/all_instructions.bpf"

// Check that we produce the same output as the canonical bpf_asm
// linux kernel tool.
export function test_interop(t: &testing::T) {
    let (out, mutable err) = assemble(all_instructions)
    if err != nil {
        t.fatalf("assembly of allInstructions program failed: %s", err)
    }
    t.logf("Assembled program is %d instructions long", out.length())
    let (bs, _tmp) = os::read_file(all_instructions_expected)
    err = _tmp
    if err != nil {
        t.fatalf("reading %s: %s", all_instructions_expected, err)
    }
    let stmts = strings::split((bs as string), ",")
    if (stmts.length() - 2) != out.length() {
        t.fatalf("test program lengths don't match: %s has %d, Go implementation has %d", all_instructions_expected, stmts.length() - 2, all_instructions.length())
    }
    for (i, stmt) in stmts[1..<stmts.length() - 2] {
        let nums = strings::split(stmt, " ")
        if nums.length() != 4 {
            t.fatalf("malformed instruction %d in %s: %s", i + 1, all_instructions_expected, stmt)
        }
        let actual = out[i]
        let (op, mutable err_1) = strconv::parse_uint(nums[0], 10, 16)
        if err_1 != nil {
            t.fatalf("malformed opcode %s in instruction %d of %s", nums[0], i + 1, all_instructions_expected)
        }
        if actual.op != (op as uint16) {
            t.errorf("opcode mismatch on instruction %d (%#v): got 0x%02x, want 0x%02x", i + 1, all_instructions[i], actual.op, op)
        }
        let (jt, _tmp_1) = strconv::parse_uint(nums[1], 10, 8)
        err_1 = _tmp_1
        if err_1 != nil {
            t.fatalf("malformed jt offset %s in instruction %d of %s", nums[1], i + 1, all_instructions_expected)
        }
        if actual.jt != (jt as uint8) {
            t.errorf("jt mismatch on instruction %d (%#v): got %d, want %d", i + 1, all_instructions[i], actual.jt, jt)
        }
        let (jf, _tmp_2) = strconv::parse_uint(nums[2], 10, 8)
        err_1 = _tmp_2
        if err_1 != nil {
            t.fatalf("malformed jf offset %s in instruction %d of %s", nums[2], i + 1, all_instructions_expected)
        }
        if actual.jf != (jf as uint8) {
            t.errorf("jf mismatch on instruction %d (%#v): got %d, want %d", i + 1, all_instructions[i], actual.jf, jf)
        }
        let (k, _tmp_3) = strconv::parse_uint(nums[3], 10, 32)
        err_1 = _tmp_3
        if err_1 != nil {
            t.fatalf("malformed constant %s in instruction %d of %s", nums[3], i + 1, all_instructions_expected)
        }
        if actual.k != (k as uint32) {
            t.errorf("constant mismatch on instruction %d (%#v): got %d, want %d", i + 1, all_instructions[i], actual.k, k)
        }
    }
}

// Check that assembly and disassembly match each other.
export function test_asm_disasm(t: &testing::T) {
    let (prog1, err) = assemble(all_instructions)
    if err != nil {
        t.fatalf("assembly of allInstructions program failed: %s", err)
    }
    t.logf("Assembled program is %d instructions long", prog1.length())
    let (got, all_decoded) = disassemble(prog1)
    if not all_decoded {
        t.errorf("Disassemble(Assemble(allInstructions)) produced unrecognized instructions:")
        for (i, inst) in got {
            {
                let (r, ok) = try_as<RawInstruction>(inst)
                if ok {
                    t.logf("  insn %d, %#v --> %#v", i + 1, all_instructions[i], r)
                }
            }
        }
    }
    if all_instructions.length() != got.length() {
        t.fatalf("disassembly changed program size: %d insns before, %d insns after", all_instructions.length(), got.length())
    }
    if not reflect::deep_equal(all_instructions, got) {
        t.errorf("program mutated by disassembly:")
        for i_1 in 0..<got.length() {
            if not reflect::deep_equal(all_instructions[i_1], got[i_1]) {
                t.logf("  insn %d, s: %#v, p1: %#v, got: %#v", i_1 + 1, all_instructions[i_1], prog1[i_1], got[i_1])
            }
        }
    }
}

export struct InvalidInstruction {
}

export function (a: InvalidInstruction).assemble() -> (RawInstruction, Error) {
    return (RawInstruction {}, fmt::errorf("Invalid Instruction"))
}

export function (a: InvalidInstruction).string() -> string {
    return fmt::sprintf("unknown instruction: %#v", a)
}

export function test_string(t: &testing::T) {
    let test_cases = ([struct { instruction: Instruction, assembler: string }]) { struct { instruction: Instruction, assembler: string } { instruction: LoadConstant { dst: REG_A, val: 42 }, assembler: "ld #42" }, struct { instruction: Instruction, assembler: string } { instruction: LoadConstant { dst: REG_X, val: 42 }, assembler: "ldx #42" }, struct { instruction: Instruction, assembler: string } { instruction: LoadConstant { dst: 0xffff, val: 42 }, assembler: "unknown instruction: bpf.LoadConstant{dst:0xffff, val:0x2a}" }, struct { instruction: Instruction, assembler: string } { instruction: LoadScratch { dst: REG_A, n: 3 }, assembler: "ld M[3]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadScratch { dst: REG_X, n: 3 }, assembler: "ldx M[3]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadScratch { dst: 0xffff, n: 3 }, assembler: "unknown instruction: bpf.LoadScratch{dst:0xffff, n:3}" }, struct { instruction: Instruction, assembler: string } { instruction: LoadAbsolute { off: 42, size: 1 }, assembler: "ldb [42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadAbsolute { off: 42, size: 2 }, assembler: "ldh [42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadAbsolute { off: 42, size: 4 }, assembler: "ld [42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadAbsolute { off: 42, size: -1 }, assembler: "unknown instruction: bpf.LoadAbsolute{off:0x2a, size:-1}" }, struct { instruction: Instruction, assembler: string } { instruction: LoadIndirect { off: 42, size: 1 }, assembler: "ldb [x + 42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadIndirect { off: 42, size: 2 }, assembler: "ldh [x + 42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadIndirect { off: 42, size: 4 }, assembler: "ld [x + 42]" }, struct { instruction: Instruction, assembler: string } { instruction: LoadIndirect { off: 42, size: -1 }, assembler: "unknown instruction: bpf.LoadIndirect{off:0x2a, size:-1}" }, struct { instruction: Instruction, assembler: string } { instruction: LoadMemShift { off: 42 }, assembler: "ldx 4*([42]&0xf)" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_LEN }, assembler: "ld #len" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_PROTO }, assembler: "ld #proto" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_TYPE }, assembler: "ld #type" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_PAYLOAD_OFFSET }, assembler: "ld #poff" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_INTERFACE_INDEX }, assembler: "ld #ifidx" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_NETLINK_ATTR }, assembler: "ld #nla" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_NETLINK_ATTR_NESTED }, assembler: "ld #nlan" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_MARK }, assembler: "ld #mark" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_QUEUE }, assembler: "ld #queue" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_LINK_LAYER_TYPE }, assembler: "ld #hatype" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_RX_HASH }, assembler: "ld #rxhash" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_CPUID }, assembler: "ld #cpu" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_VLAN_TAG }, assembler: "ld #vlan_tci" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_VLAN_TAG_PRESENT }, assembler: "ld #vlan_avail" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_VLAN_PROTO }, assembler: "ld #vlan_tpid" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: EXT_RAND }, assembler: "ld #rand" }, struct { instruction: Instruction, assembler: string } { instruction: LoadAbsolute { off: 0xfffff038, size: 4 }, assembler: "ld #rand" }, struct { instruction: Instruction, assembler: string } { instruction: LoadExtension { num: 0xfff }, assembler: "unknown instruction: bpf.LoadExtension{num:4095}" }, struct { instruction: Instruction, assembler: string } { instruction: StoreScratch { src: REG_A, n: 3 }, assembler: "st M[3]" }, struct { instruction: Instruction, assembler: string } { instruction: StoreScratch { src: REG_X, n: 3 }, assembler: "stx M[3]" }, struct { instruction: Instruction, assembler: string } { instruction: StoreScratch { src: 0xffff, n: 3 }, assembler: "unknown instruction: bpf.StoreScratch{src:0xffff, n:3}" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_ADD, val: 42 }, assembler: "add #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_SUB, val: 42 }, assembler: "sub #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_MUL, val: 42 }, assembler: "mul #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_DIV, val: 42 }, assembler: "div #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_OR, val: 42 }, assembler: "or #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_AND, val: 42 }, assembler: "and #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_SHIFT_LEFT, val: 42 }, assembler: "lsh #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_SHIFT_RIGHT, val: 42 }, assembler: "rsh #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_MOD, val: 42 }, assembler: "mod #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: ALU_OP_XOR, val: 42 }, assembler: "xor #42" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpConstant { op: 0xffff, val: 42 }, assembler: "unknown instruction: bpf.ALUOpConstant{op:0xffff, val:0x2a}" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_ADD }, assembler: "add x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_SUB }, assembler: "sub x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_MUL }, assembler: "mul x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_DIV }, assembler: "div x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_OR }, assembler: "or x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_AND }, assembler: "and x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_SHIFT_LEFT }, assembler: "lsh x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_SHIFT_RIGHT }, assembler: "rsh x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_MOD }, assembler: "mod x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: ALU_OP_XOR }, assembler: "xor x" }, struct { instruction: Instruction, assembler: string } { instruction: ALUOpX { op: 0xffff }, assembler: "unknown instruction: bpf.ALUOpX{op:0xffff}" }, struct { instruction: Instruction, assembler: string } { instruction: NegateA {}, assembler: "neg" }, struct { instruction: Instruction, assembler: string } { instruction: Jump { skip: 10 }, assembler: "ja 10" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_EQUAL, val: 42, skip_true: 8, skip_false: 9 }, assembler: "jeq #42,8,9" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_EQUAL, val: 42, skip_true: 8 }, assembler: "jeq #42,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_EQUAL, val: 42, skip_false: 8 }, assembler: "jneq #42,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_NOT_EQUAL, val: 42, skip_true: 8 }, assembler: "jneq #42,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_LESS_THAN, val: 42, skip_true: 7 }, assembler: "jlt #42,7" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_LESS_OR_EQUAL, val: 42, skip_true: 6 }, assembler: "jle #42,6" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_GREATER_THAN, val: 42, skip_true: 4, skip_false: 5 }, assembler: "jgt #42,4,5" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_GREATER_THAN, val: 42, skip_true: 4 }, assembler: "jgt #42,4" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_GREATER_OR_EQUAL, val: 42, skip_true: 3, skip_false: 4 }, assembler: "jge #42,3,4" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_GREATER_OR_EQUAL, val: 42, skip_true: 3 }, assembler: "jge #42,3" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_BITS_SET, val: 42, skip_true: 2, skip_false: 3 }, assembler: "jset #42,2,3" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_BITS_SET, val: 42, skip_true: 2 }, assembler: "jset #42,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_BITS_NOT_SET, val: 42, skip_true: 2, skip_false: 3 }, assembler: "jset #42,3,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: JUMP_BITS_NOT_SET, val: 42, skip_true: 2 }, assembler: "jset #42,0,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIf { cond: 0xffff, val: 42, skip_true: 1, skip_false: 2 }, assembler: "unknown JumpTest 0xffff" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_EQUAL, skip_true: 8, skip_false: 9 }, assembler: "jeq x,8,9" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_EQUAL, skip_true: 8 }, assembler: "jeq x,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_EQUAL, skip_false: 8 }, assembler: "jneq x,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_NOT_EQUAL, skip_true: 8 }, assembler: "jneq x,8" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_LESS_THAN, skip_true: 7 }, assembler: "jlt x,7" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_LESS_OR_EQUAL, skip_true: 6 }, assembler: "jle x,6" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_GREATER_THAN, skip_true: 4, skip_false: 5 }, assembler: "jgt x,4,5" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_GREATER_THAN, skip_true: 4 }, assembler: "jgt x,4" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_GREATER_OR_EQUAL, skip_true: 3, skip_false: 4 }, assembler: "jge x,3,4" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_GREATER_OR_EQUAL, skip_true: 3 }, assembler: "jge x,3" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_BITS_SET, skip_true: 2, skip_false: 3 }, assembler: "jset x,2,3" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_BITS_SET, skip_true: 2 }, assembler: "jset x,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_BITS_NOT_SET, skip_true: 2, skip_false: 3 }, assembler: "jset x,3,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: JUMP_BITS_NOT_SET, skip_true: 2 }, assembler: "jset x,0,2" }, struct { instruction: Instruction, assembler: string } { instruction: JumpIfX { cond: 0xffff, skip_true: 1, skip_false: 2 }, assembler: "unknown JumpTest 0xffff" }, struct { instruction: Instruction, assembler: string } { instruction: TAX {}, assembler: "tax" }, struct { instruction: Instruction, assembler: string } { instruction: TXA {}, assembler: "txa" }, struct { instruction: Instruction, assembler: string } { instruction: RetA {}, assembler: "ret a" }, struct { instruction: Instruction, assembler: string } { instruction: RetConstant { val: 42 }, assembler: "ret #42" }, struct { instruction: Instruction, assembler: string } { instruction: InvalidInstruction {}, assembler: "unknown instruction: bpf.InvalidInstruction{}" } }
    for test_case in test_cases {
        {
            let (input, ok) = try_as<fmt::Stringer>(test_case.instruction)
            if ok {
                let got = input.string()
                if got != test_case.assembler {
                    t.errorf("String did not return expected assembler notation, expected: %s, got: %s", test_case.assembler, got)
                }
            } else {
                t.errorf("Instruction %#v is not a fmt.Stringer", test_case.instruction)
            }
        }
    }
}
