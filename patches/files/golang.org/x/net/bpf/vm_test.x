// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module bpf_test

import fmt
import testing
import "golang.org/x/net/bpf"

let _: bpf::Instruction = Unknown {}

struct Unknown {
}

export function (self_recv: Unknown).assemble() -> (bpf::RawInstruction, Error) {
    return (bpf::RawInstruction {}, nil)
}

export function test_vm_unknown_instruction(t: &testing::T) {
    let (vm, done, mutable err) = test_vm(t, ([bpf::Instruction]) { bpf::LoadConstant { dst: bpf::REG_A, val: 100 }, Unknown {}, bpf::RetA {} })
    if err != nil {
        t.fatalf("unexpected error: %v", err)
    }
    defer done()
    (_, err) = vm.run(([byte]) { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0x00 })
    if err_str(err) != "unknown Instruction at index 1: bpf_test.Unknown" {
        t.fatalf("unexpected error while running program: %v", err)
    }
}

export function test_vm_no_return_instruction(t: &testing::T) {
    let (_, _, err) = test_vm(t, ([bpf::Instruction]) { bpf::LoadConstant { dst: bpf::REG_A, val: 1 } })
    if err_str(err) != "BPF program must end with RetA or RetConstant" {
        t.fatalf("unexpected error: %v", err)
    }
}

export function test_vm_no_input_instructions(t: &testing::T) {
    let (_, _, err) = test_vm(t, ([bpf::Instruction])::with_length(0))
    if err_str(err) != "one or more Instructions must be specified" {
        t.fatalf("unexpected error: %v", err)
    }
}

// ExampleNewVM demonstrates usage of a VM, using an Ethernet frame
// as input and checking its EtherType to determine if it should be accepted.
export function example_new_vm() {
    const ET_OFF = 12
    const ET_LEN = 2
    const ET_ARP = 0x0806
    let (vm, mutable err) = bpf::new_vm(([bpf::Instruction]) { bpf::LoadAbsolute { off: ET_OFF, size: ET_LEN }, bpf::JumpIf { cond: bpf::JUMP_EQUAL, val: ET_ARP, skip_true: 1 }, bpf::RetConstant { val: 0 }, bpf::RetConstant { val: 1500 } })
    if err != nil {
        panic(fmt::sprintf("failed to load BPF program: %v", err))
    }
    let frame = ([byte]) { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x08, 0x06 }
    let (mutable out, _tmp) = vm.run(frame)
    err = _tmp
    if err != nil {
        panic(fmt::sprintf("failed to accept Ethernet frame: %v", err))
    }
    if out > frame.length() {
        out = frame.length()
    }
    fmt::printf("out: %d bytes", out)
}

// errStr returns the string representation of an error, or
// "<nil>" if it is nil.
function err_str(err: Error) -> string {
    if err == nil {
        return "<nil>"
    }
    return err.error()
}
