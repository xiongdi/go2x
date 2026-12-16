// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/ssa/known_bits.x
module ssa

import slices
import strings
import unsafe as _

function (mutable kb: &KnownBitsState).fold(mutable v: &Value) -> (mutable value: int64, mutable known: int64) {
    if kb.seen_values.test(v.id as uint32) {
        return (kb.entries[v.id].value, kb.entries[v.id].known)
    }
    defer function() {
        if v.type.is_boolean() {
            value &= 1
            known |= ~1
        }
        when v.type.size() is {
            1 => {
                value = value as int8 as int64
                known = known as int8 as int64
            }
            2 => {
                value = value as int16 as int64
                known = known as int16 as int64
            }
            4 => {
                value = value as int32 as int64
                known = known as int32 as int64
            }
            8 => {
            }
            _ => {
                panic("unreachable; unknown integer size")
            }
        }
        value &= known
        kb.entries[v.id].known = known
        kb.entries[v.id].value = value
        if v.block.func.pass.debug > 1 {
            v.block.func.warnl(v.pos, "known bits state %v: %v", v, kb.entries[v.id])
        }
    }()
    kb.seen_values.set(v.id as uint32)
    when v.op is {
        OP_CONST64 | OP_CONST32 | OP_CONST16 | OP_CONST8 | OP_CONST_BOOL => {
            return (v.aux_int, -1)
        }
        OP_AND64 | OP_AND32 | OP_AND16 | OP_AND8 | OP_AND_B => {
            let (x, xk) = kb.fold(v.args[0])
            let (y, yk) = kb.fold(v.args[1])
            let ones_in_both = x & y
            let zeros_in_x = ~x & xk
            let zeros_in_y = ~y & yk
            return (x & y, ones_in_both | zeros_in_x | zeros_in_y)
        }
        OP_OR64 | OP_OR32 | OP_OR16 | OP_OR8 | OP_OR_B => {
            let (x, xk) = kb.fold(v.args[0])
            let (y, yk) = kb.fold(v.args[1])
            let zeros_in_both = ~x & ~y & (xk & yk)
            let ones_in_x = x
            let ones_in_y = y
            return (x | y, ones_in_x | ones_in_y | zeros_in_both)
        }
        OP_XOR64 | OP_XOR32 | OP_XOR16 | OP_XOR8 => {
            let (x, xk) = kb.fold(v.args[0])
            let (y, yk) = kb.fold(v.args[1])
            return (x ^ y, xk & yk)
        }
        OP_COM64 | OP_COM32 | OP_COM16 | OP_COM8 | OP_NOT => {
            let (x, xk) = kb.fold(v.args[0])
            return (~x, xk)
        }
        OP_PHI => {
            let mutable set = false
            for (i, arg) in v.args {
                if not kb.is_live_in_edge(v.block, i as uint) {
                    continue
                }
                let (a, k) = kb.fold(arg)
                if not set {
                    (value, known) = (a, k)
                    set = true
                } else {
                    known &= ~(value ^ a)
                    known &= k
                }
                if known == 0 {
                    break
                }
            }
            return (value, known)
        }
        OP_COPY | OP_CVT_BOOL_TO_UINT8 | OP_SIGN_EXT8TO16 | OP_SIGN_EXT8TO32 | OP_SIGN_EXT8TO64 | OP_SIGN_EXT16TO32 | OP_SIGN_EXT16TO64 | OP_SIGN_EXT32TO64 | OP_TRUNC64TO32 | OP_TRUNC64TO16 | OP_TRUNC64TO8 | OP_TRUNC32TO16 | OP_TRUNC32TO8 | OP_TRUNC16TO8 => {
            return kb.fold(v.args[0])
        }
        OP_EQ64 | OP_EQ32 | OP_EQ16 | OP_EQ8 | OP_EQ_B => {
            let (x, xk) = kb.fold(v.args[0])
            let (y, yk) = kb.fold(v.args[1])
            let different_bits = x ^ y
            if different_bits & xk & yk != 0 {
                return (0, -1)
            }
            if xk == -1 and yk == -1 {
                return (bool_to_aux_int(x == y), -1)
            }
            return (0, -1 << 1)
        }
        OP_NEQ64 | OP_NEQ32 | OP_NEQ16 | OP_NEQ8 | OP_NEQ_B => {
            let (x, xk) = kb.fold(v.args[0])
            let (y, yk) = kb.fold(v.args[1])
            let different_bits = x ^ y
            if different_bits & xk & yk != 0 {
                return (1, -1)
            }
            if xk == -1 and yk == -1 {
                return (bool_to_aux_int(x != y), -1)
            }
            return (0, -1 << 1)
        }
        OP_ZERO_EXT8TO16 | OP_ZERO_EXT8TO32 | OP_ZERO_EXT8TO64 | OP_ZERO_EXT16TO32 | OP_ZERO_EXT16TO64 | OP_ZERO_EXT32TO64 => {
            let (x, k) = kb.fold(v.args[0])
            let src_size = v.args[0].type.size() * 8
            let mask = ((1 << src_size) - 1) as int64
            return (x & mask, k | ~mask)
        }
        OP_LSH8X8 | OP_LSH16X8 | OP_LSH32X8 | OP_LSH64X8 | OP_LSH8X16 | OP_LSH16X16 | OP_LSH32X16 | OP_LSH64X16 | OP_LSH8X32 | OP_LSH16X32 | OP_LSH32X32 | OP_LSH64X32 | OP_LSH8X64 | OP_LSH16X64 | OP_LSH32X64 | OP_LSH64X64 => {
            return kb.compute_known_bits_for_shift(v, function(x: int64, xk: int64, x_size: int64, shift: int64) -> (int64, int64) {
                return (x << shift, (xk << shift) | ((1 << shift) - 1))
            })
        }
        OP_RSH8_UX8 | OP_RSH16_UX8 | OP_RSH32_UX8 | OP_RSH64_UX8 | OP_RSH8_UX16 | OP_RSH16_UX16 | OP_RSH32_UX16 | OP_RSH64_UX16 | OP_RSH8_UX32 | OP_RSH16_UX32 | OP_RSH32_UX32 | OP_RSH64_UX32 | OP_RSH8_UX64 | OP_RSH16_UX64 | OP_RSH32_UX64 | OP_RSH64_UX64 => {
            return kb.compute_known_bits_for_shift(v, function(mutable x: int64, mutable xk: int64, x_size: int64, shift: int64) -> (int64, int64) {
                x &= (1 << x_size) - 1
                xk |= -1 << x_size
                return (((x as uint64) >> shift) as int64, (((xk as uint64) >> shift) | (~(0 as uint64) << (64 - shift))) as int64)
            })
        }
        OP_RSH8X8 | OP_RSH16X8 | OP_RSH32X8 | OP_RSH64X8 | OP_RSH8X16 | OP_RSH16X16 | OP_RSH32X16 | OP_RSH64X16 | OP_RSH8X32 | OP_RSH16X32 | OP_RSH32X32 | OP_RSH64X32 | OP_RSH8X64 | OP_RSH16X64 | OP_RSH32X64 | OP_RSH64X64 => {
            return kb.compute_known_bits_for_shift(v, function(x: int64, xk: int64, x_size: int64, shift: int64) -> (int64, int64) {
                return (x >> shift, xk >> shift)
            })
        }
        _ => {
            return (0, 0)
        }
    }
}

//x:linkname known_bits cmd/compile/internal/ssa.knownBits
// known_bits does constant folding across bitfields
function known_bits(mutable f: &Func) {
    let mutable kb = &KnownBitsState { entries: f.cache.alloc_known_bits_entries_slice(f.num_values()), seen_values: f.cache.alloc_bitset(f.num_values()), reachable_blocks: f.cache.alloc_bitset(f.num_blocks()) }
    defer f.cache.free_known_bits_entries_slice(kb.entries)
    defer f.cache.free_bitset(kb.seen_values)
    defer f.cache.free_bitset(kb.reachable_blocks)
    clear(kb.seen_values)
    clear(kb.entries)
    clear(kb.reachable_blocks)
    let blocks = f.postorder_inner()
    for b in blocks {
        kb.reachable_blocks.set(b.id as uint32)
    }
    for (_, b) in slices::backward(blocks) {
        for v in b.values {
            if v.uses == 0 or not (v.type.is_integer() or v.type.is_boolean()) {
                continue
            }
            when v.op is {
                OP_CONST64 | OP_CONST32 | OP_CONST16 | OP_CONST8 | OP_CONST_BOOL => {
                    continue
                }
            }
            let (val, k) = kb.fold(v)
            if k != -1 {
                continue
            }
            if f.pass.debug > 0 {
                let mutable pval: any = val
                if v.type.is_boolean() {
                    pval = val != 0
                }
                f.warnl(v.pos, "known value of %v (%v): %v", v, v.op, pval)
            }
            let mutable c: &Value = nil
            when v.type.size() is {
                1 => {
                    if v.type.is_boolean() {
                        c = f.const_bool(v.type, val != 0)
                        break
                    }
                    c = f.const_int8(v.type, val as int8)
                }
                2 => {
                    c = f.const_int16(v.type, val as int16)
                }
                4 => {
                    c = f.const_int32(v.type, val as int32)
                }
                8 => {
                    c = f.const_int64(v.type, val)
                }
                _ => {
                    panic("unreachable; unknown integer size")
                }
            }
            v.copy_of(c)
        }
    }
}

struct KnownBitsState {
    entries: [KnownBitsEntry],
    seen_values: Bitset,
    reachable_blocks: Bitset,
}

struct KnownBitsEntry {
    known: int64,
    value: int64,
}

export function (kbe: KnownBitsEntry).string() -> string {
    let lut: [character] = ['?', '¿', '0', '1']
    let mutable sb = strings::Builder {}
    sb.grow(64)
    {
        let mutable i = 63
        while i >= 0 {
            let bits = (((kbe.known >> i) & 1) << 1) | ((kbe.value >> i) & 1)
            sb.write_rune(lut[bits])
            i -= 1
        }
    }
    return sb.string()
}

function (mutable kb: &KnownBitsState).is_live_in_edge(b: &Block, index: uint) -> boolean {
    let in_edge = b.preds[index]
    return kb.is_live_out_edge(in_edge.b, in_edge.i as uint)
}

function (kb: &KnownBitsState).is_live_out_edge(b: &Block, index: uint) -> boolean {
    if not kb.reachable_blocks.test(b.id as uint32) {
        return false
    }
    when b.kind is {
        BLOCK_FIRST => {
            return index == 0
        }
        BLOCK_PLAIN | BLOCK_IF | BLOCK_DEFER | BLOCK_RET | BLOCK_RET_JMP | BLOCK_EXIT | BLOCK_JUMP_TABLE => {
            return true
        }
        _ => {
            panic("unreachable; unknown block kind")
        }
    }
}

// KnownBitsState.compute_known_bits_for_shift computes the known bits for a shift operation.
// Considering the following piece of code x = x << uint8(i)
// The algorithm is based on two observations:
// 1. computing a shift of a lattice by a constant (i) is easy:
// value, known = x<<i, xk<<i|(1<<i-1)
// each point in the lattice is shifted by the constant, all new shifted in bits are known zeros.
// 2. x = uint8(x) << i is equivalent to
// switch i {
// case 0:  x0 = x << 0
// case 1:  x1 = x << 1
// case 2:  x2 = x << 2
// case 3:  x3 = x << 3
// case 4:  x4 = x << 4
// case 5:  x5 = x << 5
// case 6:  x6 = x << 6
// case 7:  x7 = x << 7
// default: xd = x << 8
// }
// x = phi(x0, x1, x2, x3, x4, x5, x6, x7, xd)
// The algorithm below then models the phi in the equivalence above using same intersection algorithm phi uses.
// We also leverage known bits of the shift amount to remove "branches" in the switch that are proved to be impossible.
function (mutable kb: &KnownBitsState).compute_known_bits_for_shift(mutable v: &Value, do_shift_by_a_const: (int64, int64, int64, int64) -> (int64, int64)) -> (int64, int64) {
    let mutable value: int64 = 0
    let mutable known: int64 = 0
    let x_size = v.args[0].type.size() * 8
    let (x, xk) = kb.fold(v.args[0])
    let (y, mutable yk) = kb.fold(v.args[1])
    if y as uint64 >= x_size as uint64 {
        return do_shift_by_a_const(x, xk, x_size, 64)
    }
    let mutable set = false
    if v.aux_int == 0 and (~yk) as uint64 >= x_size as uint64 {
        (value, known) = do_shift_by_a_const(x, xk, x_size, 64)
        set = true
    }
    yk |= ~(x_size - 1)
    for i in all_possible_values(y, yk) {
        let (a, k) = do_shift_by_a_const(x, xk, x_size, i)
        if not set {
            (value, known) = (a, k)
            set = true
        } else {
            known &= ~(value ^ a)
            known &= k
        }
        if known == 0 {
            break
        }
    }
    return (value & known, known)
}

//x:linkname all_possible_values cmd/compile/internal/ssa.allPossibleValues
// all_possible_values iterates over all values that could exist.
// It scales exponentially with the number of unknown bits,
// the exact number of iterations will be uint128(1)<<bits.OnesCount64(^known)
// thus be careful with what values you pass to it.
function all_possible_values(value: int64, known: int64) -> ((int64) -> boolean) -> unit {
    let unknown = ~known
    return function(yield: (int64) -> boolean) {
        {
            let mutable s = 0 as int64
            loop {
                if not yield(value | s) {
                    return
                }
                if s == unknown {
                    break
                }
                s = (s - unknown) & unknown
            }
        }
    }
}
