// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module ssagen

import fmt
import strings
import unicode
import internal.abi
import internal.buildcfg
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.ssa
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.sys
import unsafe as _

let mutable intrinsics: IntrinsicBuilders

// An intrinsicBuilder converts a call node n into an ssa value that
// implements that call as an intrinsic. args is a list of arguments to the func.
newtype IntrinsicBuilder = (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value

struct IntrinsicKey {
    arch: &sys::Arch,
    pkg: string,
    fn: string,
}

// intrinsicBuildConfig specifies the config to use for intrinsic building.
struct IntrinsicBuildConfig {
    instrumenting: boolean,
    go386: string,
    goamd64: integer,
    goarm: buildcfg::GoarmFeatures,
    goarm64: buildcfg::Goarm64Features,
    gomips: string,
    gomips64: string,
    goppc64: integer,
    goriscv64: integer,
}

newtype IntrinsicBuilders = {IntrinsicKey: IntrinsicBuilder}

// add adds the intrinsic builder b for pkg.fn for the given architecture.
function (ib: IntrinsicBuilders).add(arch_inner: &sys::Arch, pkg: string, fn: string, b: IntrinsicBuilder) {
    {
        let (_, found) = ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn }]
        if found {
            panic(fmt::sprintf("intrinsic already exists for %v.%v on %v", pkg, fn, arch_inner.name))
        }
    }
    ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn }] = b
}

// addForArchs adds the intrinsic builder b for pkg.fn for the given architectures.
function (ib: IntrinsicBuilders).add_for_archs(pkg: string, fn: string, b: IntrinsicBuilder, archs: [&sys::Arch]...) {
    let fn_snake = x_snake_intrinsic_name(fn)
    for arch_inner in archs {
        ib.add(arch_inner, pkg, fn, b)
        if fn_snake != fn {
            {
                let (_, found) = ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }]
                if not found {
                    ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }] = b
                }
            }
        }
    }
}

// addForFamilies does the same as addForArchs but operates on architecture families.
function (ib: IntrinsicBuilders).add_for_families(pkg: string, fn: string, b: IntrinsicBuilder, arch_families: [sys::ArchFamily]...) {
    let fn_snake = x_snake_intrinsic_name(fn)
    for arch_inner in sys::archs {
        if arch_inner.in_family(arch_families...) {
            ib.add(arch_inner, pkg, fn, b)
            if fn_snake != fn {
                {
                    let (_, found) = ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }]
                    if not found {
                        ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }] = b
                    }
                }
            }
        }
    }
}

// alias aliases pkg.fn to targetPkg.targetFn for all architectures in archs
// for which targetPkg.targetFn already exists.
function (ib: IntrinsicBuilders).alias(pkg: string, fn: string, target_pkg: string, target_fn: string, archs: [&sys::Arch]...) {
    let mutable aliased = false
    let fn_snake = x_snake_intrinsic_name(fn)
    for arch_inner in archs {
        {
            let b = intrinsics.lookup(arch_inner, target_pkg, target_fn)
            if b != nil {
                ib.add(arch_inner, pkg, fn, b)
                if fn_snake != fn {
                    {
                        let (_, found) = ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }]
                        if not found {
                            ib[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn_snake }] = b
                        }
                    }
                }
                aliased = true
            }
        }
    }
    if not aliased {
        panic(fmt::sprintf("attempted to alias undefined intrinsic: %s.%s", pkg, fn))
    }
}

// lookup looks up the intrinsic for a pkg.fn on the specified architecture.
function (ib: IntrinsicBuilders).lookup(arch_inner: &sys::Arch, pkg: string, fn: string) -> IntrinsicBuilder {
    return intrinsics[IntrinsicKey { arch: arch_inner, pkg: pkg, fn: fn }]
}

function x_snake_intrinsic_name(fn: string) -> string {
    {
        let i = strings::last_index_byte(fn, '.')
        if i >= 0 {
            return fn[..<i + 1] + x_to_snake(fn[i + 1..])
        }
    }
    return x_to_snake(fn)
}

function x_to_snake(name: string) -> string {
    if (name == "") or (name == "_") {
        return name
    }
    let runes = name as [character]
    let b = strings::Builder {}
    for (i, r) in runes {
        if r == '_' {
            if (b.len() > 0) and not strings::has_suffix(b.string(), "_") {
                b.write_rune('_')
            }
            continue
        }
        if unicode::is_upper(r) {
            if i > 0 {
                let prev = runes[i - 1]
                let has_next_lower = (i + 1 < runes.length()) and unicode::is_lower(runes[i + 1])
                if (prev != '_') and (unicode::is_lower(prev) or unicode::is_digit(prev) or (unicode::is_upper(prev) and has_next_lower)) {
                    if not strings::has_suffix(b.string(), "_") {
                        b.write_rune('_')
                    }
                }
            }
            b.write_rune(unicode::to_lower(r))
        } else {
            b.write_rune(r)
        }
    }
    let mutable out = strings::trim(b.string(), "_")
    while strings::contains(out, "__") {
        out = strings::replace_all(out, "__", "_")
    }
    out = strings::replace_all(out, "_na_n_", "_nan_")
    if strings::has_suffix(out, "_na_n") {
        out = strings::trim_suffix(out, "_na_n") + "_nan"
    } else if out == "na_n" {
        out = "nan"
    }
    return out
}

//x:linkname init_intrinsics cmd/compile/internal/ssagen.initIntrinsics
function init_intrinsics(mutable cfg: &IntrinsicBuildConfig) {
    if cfg == nil {
        cfg = &IntrinsicBuildConfig { instrumenting: base::flag.cfg.instrumenting, go386: buildcfg::go386, goamd64: buildcfg::goamd64_inner, goarm: buildcfg::goarm_inner, goarm64: buildcfg::goarm64_inner, gomips: buildcfg::gomips_inner, gomips64: buildcfg::gomips64_inner, goppc64: buildcfg::goppc64_inner, goriscv64: buildcfg::goriscv64_inner }
    }
    intrinsics = IntrinsicBuilders::new()
    let mutable p4: [&sys::Arch] = nil
    let mutable p8: [&sys::Arch] = nil
    let mutable lwatomics: [&sys::Arch] = nil
    for a in sys::archs {
        if a.ptr_size == 4 {
            p4 = p4.appending(a)
        } else {
            p8 = p8.appending(a)
        }
        if a.family != sys::PPC64 {
            lwatomics = lwatomics.appending(a)
        }
    }
    let all = sys::archs[..]
    let add = function(pkg: string, fn: string, b: IntrinsicBuilder, archs: [&sys::Arch]...) {
        intrinsics.add_for_archs(pkg, fn, b, archs...)
    }
    let add_f = function(pkg_inner: string, fn_inner: string, b_inner: IntrinsicBuilder, arch_families: [sys::ArchFamily]...) {
        intrinsics.add_for_families(pkg_inner, fn_inner, b_inner, arch_families...)
    }
    let alias_ = function(pkg_inner_2: string, fn_inner_2: string, pkg2: string, fn2: string, archs_inner: [&sys::Arch]...) {
        intrinsics.alias(pkg_inner_2, fn_inner_2, pkg2, fn2, archs_inner...)
    }
    if not cfg.instrumenting {
        add("runtime", "slicebytetostringtmp", function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
            return s.new_value2(ssa::OP_STRING_MAKE, n.type(), args[0], args[1])
        }, all...)
    }
    add_f("internal/runtime/math", "MulUintptr", function(s_inner: &State_inner, n_inner: &ir::CallExpr, args_inner: [&ssa::Value]) -> &ssa::Value {
        if s_inner.config.ptr_size == 4 {
            return s_inner.new_value2(ssa::OP_MUL32UOVER, types::new_tuple(types::types[types::TUINT], types::types[types::TUINT]), args_inner[0], args_inner[1])
        }
        return s_inner.new_value2(ssa::OP_MUL64UOVER, types::new_tuple(types::types[types::TUINT], types::types[types::TUINT]), args_inner[0], args_inner[1])
    }, sys::AMD64, sys::I386, sys::LOONG64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::ARM64)
    add("runtime", "KeepAlive", function(s_inner_2: &State_inner, n_inner_2: &ir::CallExpr, args_inner_2: [&ssa::Value]) -> &ssa::Value {
        let data = s_inner_2.new_value1(ssa::OP_I_DATA, s_inner_2.f.config.types.byte_ptr, args_inner_2[0])
        s_inner_2.vars[mem_var] = s_inner_2.new_value2(ssa::OP_KEEP_ALIVE, types::type_mem, data, s_inner_2.mem())
        return nil
    }, all...)
    add_f("runtime", "publicationBarrier", function(s_inner_3: &State_inner, n_inner_3: &ir::CallExpr, args_inner_3: [&ssa::Value]) -> &ssa::Value {
        s_inner_3.vars[mem_var] = s_inner_3.new_value1(ssa::OP_PUB_BARRIER, types::type_mem, s_inner_3.mem())
        return nil
    }, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64)
    add("internal/runtime/sys", "GetCallerPC", function(s_inner_4: &State_inner, n_inner_4: &ir::CallExpr, args_inner_4: [&ssa::Value]) -> &ssa::Value {
        return s_inner_4.new_value0(ssa::OP_GET_CALLER_PC, s_inner_4.f.config.types.uintptr)
    }, all...)
    add("internal/runtime/sys", "GetCallerSP", function(s_inner_5: &State_inner, n_inner_5: &ir::CallExpr, args_inner_5: [&ssa::Value]) -> &ssa::Value {
        return s_inner_5.new_value1(ssa::OP_GET_CALLER_SP, s_inner_5.f.config.types.uintptr, s_inner_5.mem())
    }, all...)
    add("internal/runtime/sys", "GetClosurePtr", function(s_inner_6: &State_inner, n_inner_6: &ir::CallExpr, args_inner_6: [&ssa::Value]) -> &ssa::Value {
        return s_inner_6.new_value0(ssa::OP_GET_CLOSURE_PTR, s_inner_6.f.config.types.uintptr)
    }, all...)
    add_f("internal/runtime/sys", "Bswap32", function(s_inner_7: &State_inner, n_inner_7: &ir::CallExpr, args_inner_7: [&ssa::Value]) -> &ssa::Value {
        return s_inner_7.new_value1(ssa::OP_BSWAP32, types::types[types::TUINT32], args_inner_7[0])
    }, sys::AMD64, sys::I386, sys::ARM64, sys::ARM, sys::LOONG64, sys::S390_X)
    add_f("internal/runtime/sys", "Bswap64", function(s_inner_8: &State_inner, n_inner_8: &ir::CallExpr, args_inner_8: [&ssa::Value]) -> &ssa::Value {
        return s_inner_8.new_value1(ssa::OP_BSWAP64, types::types[types::TUINT64], args_inner_8[0])
    }, sys::AMD64, sys::I386, sys::ARM64, sys::ARM, sys::LOONG64, sys::S390_X)
    add_f("runtime", "memequal", function(s_inner_9: &State_inner, n_inner_9: &ir::CallExpr, args_inner_9: [&ssa::Value]) -> &ssa::Value {
        return s_inner_9.new_value4(ssa::OP_MEM_EQ, s_inner_9.f.config.types.bool, args_inner_9[0], args_inner_9[1], args_inner_9[2], s_inner_9.mem())
    }, sys::ARM64)
    if cfg.goppc64 >= 10 {
        add_f("internal/runtime/sys", "Bswap32", function(s_inner_10: &State_inner, n_inner_10: &ir::CallExpr, args_inner_10: [&ssa::Value]) -> &ssa::Value {
            return s_inner_10.new_value1(ssa::OP_BSWAP32, types::types[types::TUINT32], args_inner_10[0])
        }, sys::PPC64)
        add_f("internal/runtime/sys", "Bswap64", function(s_inner_11: &State_inner, n_inner_11: &ir::CallExpr, args_inner_11: [&ssa::Value]) -> &ssa::Value {
            return s_inner_11.new_value1(ssa::OP_BSWAP64, types::types[types::TUINT64], args_inner_11[0])
        }, sys::PPC64)
    }
    if cfg.goriscv64 >= 22 {
        add_f("internal/runtime/sys", "Bswap32", function(s_inner_12: &State_inner, n_inner_12: &ir::CallExpr, args_inner_12: [&ssa::Value]) -> &ssa::Value {
            return s_inner_12.new_value1(ssa::OP_BSWAP32, types::types[types::TUINT32], args_inner_12[0])
        }, sys::RISCV64)
        add_f("internal/runtime/sys", "Bswap64", function(s_inner_13: &State_inner, n_inner_13: &ir::CallExpr, args_inner_13: [&ssa::Value]) -> &ssa::Value {
            return s_inner_13.new_value1(ssa::OP_BSWAP64, types::types[types::TUINT64], args_inner_13[0])
        }, sys::RISCV64)
    }
    let make_prefetch_func = function(op: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_14: &State_inner, n_inner_14: &ir::CallExpr, args_inner_14: [&ssa::Value]) -> &ssa::Value {
            s_inner_14.vars[mem_var] = s_inner_14.new_value2(op, types::type_mem, args_inner_14[0], s_inner_14.mem())
            return nil
        }
    }
    add_f("internal/runtime/sys", "Prefetch", make_prefetch_func(ssa::OP_PREFETCH_CACHE), sys::AMD64, sys::ARM64, sys::LOONG64, sys::PPC64)
    add_f("internal/runtime/sys", "PrefetchStreamed", make_prefetch_func(ssa::OP_PREFETCH_CACHE_STREAMED), sys::AMD64, sys::ARM64, sys::LOONG64, sys::PPC64)
    newtype AtomicOpEmitter = (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value], op: ssa::Op, typ: types::Kind, need_return: boolean) -> unit
    add_f("internal/runtime/atomic", "Load", function(s_inner_15: &State_inner, n_inner_15: &ir::CallExpr, args_inner_15: [&ssa::Value]) -> &ssa::Value {
        let v = s_inner_15.new_value2(ssa::OP_ATOMIC_LOAD32, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_15[0], s_inner_15.mem())
        s_inner_15.vars[mem_var] = s_inner_15.new_value1(ssa::OP_SELECT1, types::type_mem, v)
        return s_inner_15.new_value1(ssa::OP_SELECT0, types::types[types::TUINT32], v)
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Load8", function(s_inner_16: &State_inner, n_inner_16: &ir::CallExpr, args_inner_16: [&ssa::Value]) -> &ssa::Value {
        let v_inner = s_inner_16.new_value2(ssa::OP_ATOMIC_LOAD8, types::new_tuple(types::types[types::TUINT8], types::type_mem), args_inner_16[0], s_inner_16.mem())
        s_inner_16.vars[mem_var] = s_inner_16.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner)
        return s_inner_16.new_value1(ssa::OP_SELECT0, types::types[types::TUINT8], v_inner)
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Load64", function(s_inner_17: &State_inner, n_inner_17: &ir::CallExpr, args_inner_17: [&ssa::Value]) -> &ssa::Value {
        let v_inner_2 = s_inner_17.new_value2(ssa::OP_ATOMIC_LOAD64, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_17[0], s_inner_17.mem())
        s_inner_17.vars[mem_var] = s_inner_17.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_2)
        return s_inner_17.new_value1(ssa::OP_SELECT0, types::types[types::TUINT64], v_inner_2)
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "LoadAcq", function(s_inner_18: &State_inner, n_inner_18: &ir::CallExpr, args_inner_18: [&ssa::Value]) -> &ssa::Value {
        let v_inner_3 = s_inner_18.new_value2(ssa::OP_ATOMIC_LOAD_ACQ32, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_18[0], s_inner_18.mem())
        s_inner_18.vars[mem_var] = s_inner_18.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_3)
        return s_inner_18.new_value1(ssa::OP_SELECT0, types::types[types::TUINT32], v_inner_3)
    }, sys::PPC64)
    add_f("internal/runtime/atomic", "LoadAcq64", function(s_inner_19: &State_inner, n_inner_19: &ir::CallExpr, args_inner_19: [&ssa::Value]) -> &ssa::Value {
        let v_inner_4 = s_inner_19.new_value2(ssa::OP_ATOMIC_LOAD_ACQ64, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_19[0], s_inner_19.mem())
        s_inner_19.vars[mem_var] = s_inner_19.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_4)
        return s_inner_19.new_value1(ssa::OP_SELECT0, types::types[types::TUINT64], v_inner_4)
    }, sys::PPC64)
    add_f("internal/runtime/atomic", "Loadp", function(s_inner_20: &State_inner, n_inner_20: &ir::CallExpr, args_inner_20: [&ssa::Value]) -> &ssa::Value {
        let v_inner_5 = s_inner_20.new_value2(ssa::OP_ATOMIC_LOAD_PTR, types::new_tuple(s_inner_20.f.config.types.byte_ptr, types::type_mem), args_inner_20[0], s_inner_20.mem())
        s_inner_20.vars[mem_var] = s_inner_20.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_5)
        return s_inner_20.new_value1(ssa::OP_SELECT0, s_inner_20.f.config.types.byte_ptr, v_inner_5)
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Store", function(s_inner_21: &State_inner, n_inner_21: &ir::CallExpr, args_inner_21: [&ssa::Value]) -> &ssa::Value {
        s_inner_21.vars[mem_var] = s_inner_21.new_value3(ssa::OP_ATOMIC_STORE32, types::type_mem, args_inner_21[0], args_inner_21[1], s_inner_21.mem())
        return nil
    }, sys::AMD64, sys::ARM64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Store8", function(s_inner_22: &State_inner, n_inner_22: &ir::CallExpr, args_inner_22: [&ssa::Value]) -> &ssa::Value {
        s_inner_22.vars[mem_var] = s_inner_22.new_value3(ssa::OP_ATOMIC_STORE8, types::type_mem, args_inner_22[0], args_inner_22[1], s_inner_22.mem())
        return nil
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Store64", function(s_inner_23: &State_inner, n_inner_23: &ir::CallExpr, args_inner_23: [&ssa::Value]) -> &ssa::Value {
        s_inner_23.vars[mem_var] = s_inner_23.new_value3(ssa::OP_ATOMIC_STORE64, types::type_mem, args_inner_23[0], args_inner_23[1], s_inner_23.mem())
        return nil
    }, sys::AMD64, sys::ARM64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "StorepNoWB", function(s_inner_24: &State_inner, n_inner_24: &ir::CallExpr, args_inner_24: [&ssa::Value]) -> &ssa::Value {
        s_inner_24.vars[mem_var] = s_inner_24.new_value3(ssa::OP_ATOMIC_STORE_PTR_NO_WB, types::type_mem, args_inner_24[0], args_inner_24[1], s_inner_24.mem())
        return nil
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "StoreRel", function(s_inner_25: &State_inner, n_inner_25: &ir::CallExpr, args_inner_25: [&ssa::Value]) -> &ssa::Value {
        s_inner_25.vars[mem_var] = s_inner_25.new_value3(ssa::OP_ATOMIC_STORE_REL32, types::type_mem, args_inner_25[0], args_inner_25[1], s_inner_25.mem())
        return nil
    }, sys::PPC64)
    add_f("internal/runtime/atomic", "StoreRel64", function(s_inner_26: &State_inner, n_inner_26: &ir::CallExpr, args_inner_26: [&ssa::Value]) -> &ssa::Value {
        s_inner_26.vars[mem_var] = s_inner_26.new_value3(ssa::OP_ATOMIC_STORE_REL64, types::type_mem, args_inner_26[0], args_inner_26[1], s_inner_26.mem())
        return nil
    }, sys::PPC64)
    let make_atomic_store_guarded_intrinsic_loong64 = function(op0: ssa::Op, op1: ssa::Op, typ: types::Kind, emit: AtomicOpEmitter) -> IntrinsicBuilder {
        return function(s_inner_27: &State_inner, n_inner_27: &ir::CallExpr, args_inner_27: [&ssa::Value]) -> &ssa::Value {
            let addr = s_inner_27.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.loong64_has_dbar_hints, s_inner_27.sb)
            let v_inner_6 = s_inner_27.load(types::types[types::TBOOL], addr)
            let b_inner_2 = s_inner_27.end_block()
            b_inner_2.kind = ssa::BLOCK_IF
            b_inner_2.set_control(v_inner_6)
            let b_true = s_inner_27.f.new_block(ssa::BLOCK_PLAIN)
            let b_false = s_inner_27.f.new_block(ssa::BLOCK_PLAIN)
            let b_end = s_inner_27.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_2.add_edge_to(b_true)
            b_inner_2.add_edge_to(b_false)
            b_inner_2.likely = ssa::BRANCH_LIKELY
            s_inner_27.start_block(b_true)
            emit(s_inner_27, n_inner_27, args_inner_27, op0, typ, false)
            s_inner_27.end_block().add_edge_to(b_end)
            s_inner_27.start_block(b_false)
            emit(s_inner_27, n_inner_27, args_inner_27, op1, typ, false)
            s_inner_27.end_block().add_edge_to(b_end)
            s_inner_27.start_block(b_end)
            return nil
        }
    }
    let atomic_store_emitter_loong64 = function(s_inner_28: &State_inner, n_inner_28: &ir::CallExpr, args_inner_28: [&ssa::Value], op_inner: ssa::Op, typ_inner: types::Kind, need_return: boolean) {
        let v_inner_7 = s_inner_28.new_value3(op_inner, types::new_tuple(types::types[typ_inner], types::type_mem), args_inner_28[0], args_inner_28[1], s_inner_28.mem())
        s_inner_28.vars[mem_var] = s_inner_28.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_7)
        if need_return {
            s_inner_28.vars[n_inner_28] = s_inner_28.new_value1(ssa::OP_SELECT0, types::types[typ_inner], v_inner_7)
        }
    }
    add_f("internal/runtime/atomic", "Store", make_atomic_store_guarded_intrinsic_loong64(ssa::OP_ATOMIC_STORE32, ssa::OP_ATOMIC_STORE32_VARIANT, types::TUINT8, atomic_store_emitter_loong64), sys::LOONG64)
    add_f("internal/runtime/atomic", "Store64", make_atomic_store_guarded_intrinsic_loong64(ssa::OP_ATOMIC_STORE64, ssa::OP_ATOMIC_STORE64_VARIANT, types::TUINT8, atomic_store_emitter_loong64), sys::LOONG64)
    add_f("internal/runtime/atomic", "Xchg8", function(s_inner_29: &State_inner, n_inner_29: &ir::CallExpr, args_inner_29: [&ssa::Value]) -> &ssa::Value {
        let v_inner_8 = s_inner_29.new_value3(ssa::OP_ATOMIC_EXCHANGE8, types::new_tuple(types::types[types::TUINT8], types::type_mem), args_inner_29[0], args_inner_29[1], s_inner_29.mem())
        s_inner_29.vars[mem_var] = s_inner_29.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_8)
        return s_inner_29.new_value1(ssa::OP_SELECT0, types::types[types::TUINT8], v_inner_8)
    }, sys::AMD64, sys::PPC64)
    add_f("internal/runtime/atomic", "Xchg", function(s_inner_30: &State_inner, n_inner_30: &ir::CallExpr, args_inner_30: [&ssa::Value]) -> &ssa::Value {
        let v_inner_9 = s_inner_30.new_value3(ssa::OP_ATOMIC_EXCHANGE32, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_30[0], args_inner_30[1], s_inner_30.mem())
        s_inner_30.vars[mem_var] = s_inner_30.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_9)
        return s_inner_30.new_value1(ssa::OP_SELECT0, types::types[types::TUINT32], v_inner_9)
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Xchg64", function(s_inner_31: &State_inner, n_inner_31: &ir::CallExpr, args_inner_31: [&ssa::Value]) -> &ssa::Value {
        let v_inner_10 = s_inner_31.new_value3(ssa::OP_ATOMIC_EXCHANGE64, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_31[0], args_inner_31[1], s_inner_31.mem())
        s_inner_31.vars[mem_var] = s_inner_31.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_10)
        return s_inner_31.new_value1(ssa::OP_SELECT0, types::types[types::TUINT64], v_inner_10)
    }, sys::AMD64, sys::LOONG64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    let make_atomic_guarded_intrinsic_arm64common = function(op0_inner: ssa::Op, op1_inner: ssa::Op, typ_inner_2: types::Kind, emit_inner: AtomicOpEmitter, need_return_inner: boolean) -> IntrinsicBuilder {
        return function(s_inner_32: &State_inner, n_inner_32: &ir::CallExpr, args_inner_32: [&ssa::Value]) -> &ssa::Value {
            if cfg.goarm64.lse {
                emit_inner(s_inner_32, n_inner_32, args_inner_32, op1_inner, typ_inner_2, need_return_inner)
            } else {
                let addr_inner = s_inner_32.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.arm64_has_atomics, s_inner_32.sb)
                let v_inner_11 = s_inner_32.load(types::types[types::TBOOL], addr_inner)
                let b_inner_3 = s_inner_32.end_block()
                b_inner_3.kind = ssa::BLOCK_IF
                b_inner_3.set_control(v_inner_11)
                let b_true_inner = s_inner_32.f.new_block(ssa::BLOCK_PLAIN)
                let b_false_inner = s_inner_32.f.new_block(ssa::BLOCK_PLAIN)
                let b_end_inner = s_inner_32.f.new_block(ssa::BLOCK_PLAIN)
                b_inner_3.add_edge_to(b_true_inner)
                b_inner_3.add_edge_to(b_false_inner)
                b_inner_3.likely = ssa::BRANCH_LIKELY
                s_inner_32.start_block(b_true_inner)
                emit_inner(s_inner_32, n_inner_32, args_inner_32, op1_inner, typ_inner_2, need_return_inner)
                s_inner_32.end_block().add_edge_to(b_end_inner)
                s_inner_32.start_block(b_false_inner)
                emit_inner(s_inner_32, n_inner_32, args_inner_32, op0_inner, typ_inner_2, need_return_inner)
                s_inner_32.end_block().add_edge_to(b_end_inner)
                s_inner_32.start_block(b_end_inner)
            }
            if need_return_inner {
                return s_inner_32.variable(n_inner_32, types::types[typ_inner_2])
            } else {
                return nil
            }
        }
    }
    let make_atomic_guarded_intrinsic_arm64 = function(op0_inner_2: ssa::Op, op1_inner_2: ssa::Op, typ_inner_3: types::Kind, emit_inner_2: AtomicOpEmitter) -> IntrinsicBuilder {
        return make_atomic_guarded_intrinsic_arm64common(op0_inner_2, op1_inner_2, typ_inner_3, emit_inner_2, true)
    }
    let make_atomic_guarded_intrinsic_arm64old = function(op0_inner_3: ssa::Op, op1_inner_3: ssa::Op, typ_inner_4: types::Kind, emit_inner_3: AtomicOpEmitter) -> IntrinsicBuilder {
        return make_atomic_guarded_intrinsic_arm64common(op0_inner_3, op1_inner_3, typ_inner_4, emit_inner_3, false)
    }
    let atomic_emitter_arm64 = function(s_inner_33: &State_inner, n_inner_33: &ir::CallExpr, args_inner_33: [&ssa::Value], op_inner_2: ssa::Op, typ_inner_5: types::Kind, need_return_inner_2: boolean) {
        let v_inner_12 = s_inner_33.new_value3(op_inner_2, types::new_tuple(types::types[typ_inner_5], types::type_mem), args_inner_33[0], args_inner_33[1], s_inner_33.mem())
        s_inner_33.vars[mem_var] = s_inner_33.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_12)
        if need_return_inner_2 {
            s_inner_33.vars[n_inner_33] = s_inner_33.new_value1(ssa::OP_SELECT0, types::types[typ_inner_5], v_inner_12)
        }
    }
    add_f("internal/runtime/atomic", "Xchg8", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_EXCHANGE8, ssa::OP_ATOMIC_EXCHANGE8_VARIANT, types::TUINT8, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Xchg", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_EXCHANGE32, ssa::OP_ATOMIC_EXCHANGE32_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Xchg64", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_EXCHANGE64, ssa::OP_ATOMIC_EXCHANGE64_VARIANT, types::TUINT64, atomic_emitter_arm64), sys::ARM64)
    let make_atomic_xchg8_guarded_intrinsic_loong64 = function(op_inner_3: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_34: &State_inner, n_inner_34: &ir::CallExpr, args_inner_34: [&ssa::Value]) -> &ssa::Value {
            let addr_inner_2 = s_inner_34.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.loong64_has_lam_bh, s_inner_34.sb)
            let v_inner_13 = s_inner_34.load(types::types[types::TBOOL], addr_inner_2)
            let b_inner_4 = s_inner_34.end_block()
            b_inner_4.kind = ssa::BLOCK_IF
            b_inner_4.set_control(v_inner_13)
            let b_true_inner_2 = s_inner_34.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_2 = s_inner_34.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_2 = s_inner_34.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_4.add_edge_to(b_true_inner_2)
            b_inner_4.add_edge_to(b_false_inner_2)
            b_inner_4.likely = ssa::BRANCH_LIKELY
            s_inner_34.start_block(b_true_inner_2)
            s_inner_34.vars[n_inner_34] = s_inner_34.new_value3(op_inner_3, types::new_tuple(types::types[types::TUINT8], types::type_mem), args_inner_34[0], args_inner_34[1], s_inner_34.mem())
            s_inner_34.vars[mem_var] = s_inner_34.new_value1(ssa::OP_SELECT1, types::type_mem, s_inner_34.vars[n_inner_34])
            s_inner_34.vars[n_inner_34] = s_inner_34.new_value1(ssa::OP_SELECT0, types::types[types::TUINT8], s_inner_34.vars[n_inner_34])
            s_inner_34.end_block().add_edge_to(b_end_inner_2)
            s_inner_34.start_block(b_false_inner_2)
            s_inner_34.vars[n_inner_34] = s_inner_34.call_result(n_inner_34, CALL_NORMAL)
            s_inner_34.end_block().add_edge_to(b_end_inner_2)
            s_inner_34.start_block(b_end_inner_2)
            return s_inner_34.variable(n_inner_34, types::types[types::TUINT8])
        }
    }
    add_f("internal/runtime/atomic", "Xchg8", make_atomic_xchg8_guarded_intrinsic_loong64(ssa::OP_ATOMIC_EXCHANGE8_VARIANT), sys::LOONG64)
    add_f("internal/runtime/atomic", "Xadd", function(s_inner_35: &State_inner, n_inner_35: &ir::CallExpr, args_inner_35: [&ssa::Value]) -> &ssa::Value {
        let v_inner_14 = s_inner_35.new_value3(ssa::OP_ATOMIC_ADD32, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_35[0], args_inner_35[1], s_inner_35.mem())
        s_inner_35.vars[mem_var] = s_inner_35.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_14)
        return s_inner_35.new_value1(ssa::OP_SELECT0, types::types[types::TUINT32], v_inner_14)
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Xadd64", function(s_inner_36: &State_inner, n_inner_36: &ir::CallExpr, args_inner_36: [&ssa::Value]) -> &ssa::Value {
        let v_inner_15 = s_inner_36.new_value3(ssa::OP_ATOMIC_ADD64, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_36[0], args_inner_36[1], s_inner_36.mem())
        s_inner_36.vars[mem_var] = s_inner_36.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_15)
        return s_inner_36.new_value1(ssa::OP_SELECT0, types::types[types::TUINT64], v_inner_15)
    }, sys::AMD64, sys::LOONG64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Xadd", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_ADD32, ssa::OP_ATOMIC_ADD32_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Xadd64", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_ADD64, ssa::OP_ATOMIC_ADD64_VARIANT, types::TUINT64, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Cas", function(s_inner_37: &State_inner, n_inner_37: &ir::CallExpr, args_inner_37: [&ssa::Value]) -> &ssa::Value {
        let v_inner_16 = s_inner_37.new_value4(ssa::OP_ATOMIC_COMPARE_AND_SWAP32, types::new_tuple(types::types[types::TBOOL], types::type_mem), args_inner_37[0], args_inner_37[1], args_inner_37[2], s_inner_37.mem())
        s_inner_37.vars[mem_var] = s_inner_37.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_16)
        return s_inner_37.new_value1(ssa::OP_SELECT0, types::types[types::TBOOL], v_inner_16)
    }, sys::AMD64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Cas64", function(s_inner_38: &State_inner, n_inner_38: &ir::CallExpr, args_inner_38: [&ssa::Value]) -> &ssa::Value {
        let v_inner_17 = s_inner_38.new_value4(ssa::OP_ATOMIC_COMPARE_AND_SWAP64, types::new_tuple(types::types[types::TBOOL], types::type_mem), args_inner_38[0], args_inner_38[1], args_inner_38[2], s_inner_38.mem())
        s_inner_38.vars[mem_var] = s_inner_38.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_17)
        return s_inner_38.new_value1(ssa::OP_SELECT0, types::types[types::TBOOL], v_inner_17)
    }, sys::AMD64, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "CasRel", function(s_inner_39: &State_inner, n_inner_39: &ir::CallExpr, args_inner_39: [&ssa::Value]) -> &ssa::Value {
        let v_inner_18 = s_inner_39.new_value4(ssa::OP_ATOMIC_COMPARE_AND_SWAP32, types::new_tuple(types::types[types::TBOOL], types::type_mem), args_inner_39[0], args_inner_39[1], args_inner_39[2], s_inner_39.mem())
        s_inner_39.vars[mem_var] = s_inner_39.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_18)
        return s_inner_39.new_value1(ssa::OP_SELECT0, types::types[types::TBOOL], v_inner_18)
    }, sys::PPC64)
    let atomic_cas_emitter_arm64 = function(s_inner_40: &State_inner, n_inner_40: &ir::CallExpr, args_inner_40: [&ssa::Value], op_inner_4: ssa::Op, typ_inner_6: types::Kind, need_return_inner_3: boolean) {
        let v_inner_19 = s_inner_40.new_value4(op_inner_4, types::new_tuple(types::types[types::TBOOL], types::type_mem), args_inner_40[0], args_inner_40[1], args_inner_40[2], s_inner_40.mem())
        s_inner_40.vars[mem_var] = s_inner_40.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_19)
        if need_return_inner_3 {
            s_inner_40.vars[n_inner_40] = s_inner_40.new_value1(ssa::OP_SELECT0, types::types[typ_inner_6], v_inner_19)
        }
    }
    add_f("internal/runtime/atomic", "Cas", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_COMPARE_AND_SWAP32, ssa::OP_ATOMIC_COMPARE_AND_SWAP32_VARIANT, types::TBOOL, atomic_cas_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Cas64", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_COMPARE_AND_SWAP64, ssa::OP_ATOMIC_COMPARE_AND_SWAP64_VARIANT, types::TBOOL, atomic_cas_emitter_arm64), sys::ARM64)
    let atomic_cas_emitter_loong64 = function(s_inner_41: &State_inner, n_inner_41: &ir::CallExpr, args_inner_41: [&ssa::Value], op_inner_5: ssa::Op, typ_inner_7: types::Kind, need_return_inner_4: boolean) {
        let v_inner_20 = s_inner_41.new_value4(op_inner_5, types::new_tuple(types::types[types::TBOOL], types::type_mem), args_inner_41[0], args_inner_41[1], args_inner_41[2], s_inner_41.mem())
        s_inner_41.vars[mem_var] = s_inner_41.new_value1(ssa::OP_SELECT1, types::type_mem, v_inner_20)
        if need_return_inner_4 {
            s_inner_41.vars[n_inner_41] = s_inner_41.new_value1(ssa::OP_SELECT0, types::types[typ_inner_7], v_inner_20)
        }
    }
    let make_atomic_cas_guarded_intrinsic_loong64 = function(op0_inner_4: ssa::Op, op1_inner_4: ssa::Op, emit_inner_4: AtomicOpEmitter) -> IntrinsicBuilder {
        return function(s_inner_42: &State_inner, n_inner_42: &ir::CallExpr, args_inner_42: [&ssa::Value]) -> &ssa::Value {
            let addr_inner_3 = s_inner_42.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.loong64_has_lamcas, s_inner_42.sb)
            let v_inner_21 = s_inner_42.load(types::types[types::TBOOL], addr_inner_3)
            let b_inner_5 = s_inner_42.end_block()
            b_inner_5.kind = ssa::BLOCK_IF
            b_inner_5.set_control(v_inner_21)
            let b_true_inner_3 = s_inner_42.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_3 = s_inner_42.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_3 = s_inner_42.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_5.add_edge_to(b_true_inner_3)
            b_inner_5.add_edge_to(b_false_inner_3)
            b_inner_5.likely = ssa::BRANCH_LIKELY
            s_inner_42.start_block(b_true_inner_3)
            emit_inner_4(s_inner_42, n_inner_42, args_inner_42, op1_inner_4, types::TBOOL, true)
            s_inner_42.end_block().add_edge_to(b_end_inner_3)
            s_inner_42.start_block(b_false_inner_3)
            emit_inner_4(s_inner_42, n_inner_42, args_inner_42, op0_inner_4, types::TBOOL, true)
            s_inner_42.end_block().add_edge_to(b_end_inner_3)
            s_inner_42.start_block(b_end_inner_3)
            return s_inner_42.variable(n_inner_42, types::types[types::TBOOL])
        }
    }
    add_f("internal/runtime/atomic", "Cas", make_atomic_cas_guarded_intrinsic_loong64(ssa::OP_ATOMIC_COMPARE_AND_SWAP32, ssa::OP_ATOMIC_COMPARE_AND_SWAP32_VARIANT, atomic_cas_emitter_loong64), sys::LOONG64)
    add_f("internal/runtime/atomic", "Cas64", make_atomic_cas_guarded_intrinsic_loong64(ssa::OP_ATOMIC_COMPARE_AND_SWAP64, ssa::OP_ATOMIC_COMPARE_AND_SWAP64_VARIANT, atomic_cas_emitter_loong64), sys::LOONG64)
    add_f("internal/runtime/atomic", "And8", function(s_inner_43: &State_inner, n_inner_43: &ir::CallExpr, args_inner_43: [&ssa::Value]) -> &ssa::Value {
        s_inner_43.vars[mem_var] = s_inner_43.new_value3(ssa::OP_ATOMIC_AND8, types::type_mem, args_inner_43[0], args_inner_43[1], s_inner_43.mem())
        return nil
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "And", function(s_inner_44: &State_inner, n_inner_44: &ir::CallExpr, args_inner_44: [&ssa::Value]) -> &ssa::Value {
        s_inner_44.vars[mem_var] = s_inner_44.new_value3(ssa::OP_ATOMIC_AND32, types::type_mem, args_inner_44[0], args_inner_44[1], s_inner_44.mem())
        return nil
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Or8", function(s_inner_45: &State_inner, n_inner_45: &ir::CallExpr, args_inner_45: [&ssa::Value]) -> &ssa::Value {
        s_inner_45.vars[mem_var] = s_inner_45.new_value3(ssa::OP_ATOMIC_OR8, types::type_mem, args_inner_45[0], args_inner_45[1], s_inner_45.mem())
        return nil
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "Or", function(s_inner_46: &State_inner, n_inner_46: &ir::CallExpr, args_inner_46: [&ssa::Value]) -> &ssa::Value {
        s_inner_46.vars[mem_var] = s_inner_46.new_value3(ssa::OP_ATOMIC_OR32, types::type_mem, args_inner_46[0], args_inner_46[1], s_inner_46.mem())
        return nil
    }, sys::AMD64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("internal/runtime/atomic", "And8", make_atomic_guarded_intrinsic_arm64old(ssa::OP_ATOMIC_AND8VALUE, ssa::OP_ATOMIC_AND8VALUE_VARIANT, types::TUINT8, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Or8", make_atomic_guarded_intrinsic_arm64old(ssa::OP_ATOMIC_OR8VALUE, ssa::OP_ATOMIC_OR8VALUE_VARIANT, types::TUINT8, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "And64", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_AND64VALUE, ssa::OP_ATOMIC_AND64VALUE_VARIANT, types::TUINT64, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "And32", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_AND32VALUE, ssa::OP_ATOMIC_AND32VALUE_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "And", make_atomic_guarded_intrinsic_arm64old(ssa::OP_ATOMIC_AND32VALUE, ssa::OP_ATOMIC_AND32VALUE_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Or64", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_OR64VALUE, ssa::OP_ATOMIC_OR64VALUE_VARIANT, types::TUINT64, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Or32", make_atomic_guarded_intrinsic_arm64(ssa::OP_ATOMIC_OR32VALUE, ssa::OP_ATOMIC_OR32VALUE_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "Or", make_atomic_guarded_intrinsic_arm64old(ssa::OP_ATOMIC_OR32VALUE, ssa::OP_ATOMIC_OR32VALUE_VARIANT, types::TUINT32, atomic_emitter_arm64), sys::ARM64)
    add_f("internal/runtime/atomic", "And64", function(s_inner_47: &State_inner, n_inner_47: &ir::CallExpr, args_inner_47: [&ssa::Value]) -> &ssa::Value {
        let v_inner_22 = s_inner_47.new_value3(ssa::OP_ATOMIC_AND64VALUE, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_47[0], args_inner_47[1], s_inner_47.mem())
        let (p0, p1) = s_inner_47.split(v_inner_22)
        s_inner_47.vars[mem_var] = p1
        return p0
    }, sys::AMD64, sys::LOONG64)
    add_f("internal/runtime/atomic", "And32", function(s_inner_48: &State_inner, n_inner_48: &ir::CallExpr, args_inner_48: [&ssa::Value]) -> &ssa::Value {
        let v_inner_23 = s_inner_48.new_value3(ssa::OP_ATOMIC_AND32VALUE, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_48[0], args_inner_48[1], s_inner_48.mem())
        let (p0_inner, p1_inner) = s_inner_48.split(v_inner_23)
        s_inner_48.vars[mem_var] = p1_inner
        return p0_inner
    }, sys::AMD64, sys::LOONG64)
    add_f("internal/runtime/atomic", "Or64", function(s_inner_49: &State_inner, n_inner_49: &ir::CallExpr, args_inner_49: [&ssa::Value]) -> &ssa::Value {
        let v_inner_24 = s_inner_49.new_value3(ssa::OP_ATOMIC_OR64VALUE, types::new_tuple(types::types[types::TUINT64], types::type_mem), args_inner_49[0], args_inner_49[1], s_inner_49.mem())
        let (p0_inner_2, p1_inner_2) = s_inner_49.split(v_inner_24)
        s_inner_49.vars[mem_var] = p1_inner_2
        return p0_inner_2
    }, sys::AMD64, sys::LOONG64)
    add_f("internal/runtime/atomic", "Or32", function(s_inner_50: &State_inner, n_inner_50: &ir::CallExpr, args_inner_50: [&ssa::Value]) -> &ssa::Value {
        let v_inner_25 = s_inner_50.new_value3(ssa::OP_ATOMIC_OR32VALUE, types::new_tuple(types::types[types::TUINT32], types::type_mem), args_inner_50[0], args_inner_50[1], s_inner_50.mem())
        let (p0_inner_3, p1_inner_3) = s_inner_50.split(v_inner_25)
        s_inner_50.vars[mem_var] = p1_inner_3
        return p0_inner_3
    }, sys::AMD64, sys::LOONG64)
    alias_("internal/runtime/atomic", "Loadint32", "internal/runtime/atomic", "Load", all...)
    alias_("internal/runtime/atomic", "Loadint64", "internal/runtime/atomic", "Load64", all...)
    alias_("internal/runtime/atomic", "Loaduintptr", "internal/runtime/atomic", "Load", p4...)
    alias_("internal/runtime/atomic", "Loaduintptr", "internal/runtime/atomic", "Load64", p8...)
    alias_("internal/runtime/atomic", "Loaduint", "internal/runtime/atomic", "Load", p4...)
    alias_("internal/runtime/atomic", "Loaduint", "internal/runtime/atomic", "Load64", p8...)
    alias_("internal/runtime/atomic", "LoadAcq", "internal/runtime/atomic", "Load", lwatomics...)
    alias_("internal/runtime/atomic", "LoadAcq64", "internal/runtime/atomic", "Load64", lwatomics...)
    alias_("internal/runtime/atomic", "LoadAcquintptr", "internal/runtime/atomic", "LoadAcq", p4...)
    alias_("internal/runtime/atomic", "LoadAcquintptr", "internal/runtime/atomic", "LoadAcq64", p8...)
    alias_("internal/runtime/atomic", "Storeint32", "internal/runtime/atomic", "Store", all...)
    alias_("internal/runtime/atomic", "Storeint64", "internal/runtime/atomic", "Store64", all...)
    alias_("internal/runtime/atomic", "Storeuintptr", "internal/runtime/atomic", "Store", p4...)
    alias_("internal/runtime/atomic", "Storeuintptr", "internal/runtime/atomic", "Store64", p8...)
    alias_("internal/runtime/atomic", "StoreRel", "internal/runtime/atomic", "Store", lwatomics...)
    alias_("internal/runtime/atomic", "StoreRel64", "internal/runtime/atomic", "Store64", lwatomics...)
    alias_("internal/runtime/atomic", "StoreReluintptr", "internal/runtime/atomic", "StoreRel", p4...)
    alias_("internal/runtime/atomic", "StoreReluintptr", "internal/runtime/atomic", "StoreRel64", p8...)
    alias_("internal/runtime/atomic", "Xchgint32", "internal/runtime/atomic", "Xchg", all...)
    alias_("internal/runtime/atomic", "Xchgint64", "internal/runtime/atomic", "Xchg64", all...)
    alias_("internal/runtime/atomic", "Xchguintptr", "internal/runtime/atomic", "Xchg", p4...)
    alias_("internal/runtime/atomic", "Xchguintptr", "internal/runtime/atomic", "Xchg64", p8...)
    alias_("internal/runtime/atomic", "Xaddint32", "internal/runtime/atomic", "Xadd", all...)
    alias_("internal/runtime/atomic", "Xaddint64", "internal/runtime/atomic", "Xadd64", all...)
    alias_("internal/runtime/atomic", "Xadduintptr", "internal/runtime/atomic", "Xadd", p4...)
    alias_("internal/runtime/atomic", "Xadduintptr", "internal/runtime/atomic", "Xadd64", p8...)
    alias_("internal/runtime/atomic", "Casint32", "internal/runtime/atomic", "Cas", all...)
    alias_("internal/runtime/atomic", "Casint64", "internal/runtime/atomic", "Cas64", all...)
    alias_("internal/runtime/atomic", "Casuintptr", "internal/runtime/atomic", "Cas", p4...)
    alias_("internal/runtime/atomic", "Casuintptr", "internal/runtime/atomic", "Cas64", p8...)
    alias_("internal/runtime/atomic", "Casp1", "internal/runtime/atomic", "Cas", p4...)
    alias_("internal/runtime/atomic", "Casp1", "internal/runtime/atomic", "Cas64", p8...)
    alias_("internal/runtime/atomic", "CasRel", "internal/runtime/atomic", "Cas", lwatomics...)
    alias_("internal/runtime/atomic", "Anduintptr", "internal/runtime/atomic", "And64", sys::arch_arm64, sys::arch_loong64)
    alias_("internal/runtime/atomic", "Oruintptr", "internal/runtime/atomic", "Or64", sys::arch_arm64, sys::arch_loong64)
    add_f("math", "sqrt", function(s_inner_51: &State_inner, n_inner_51: &ir::CallExpr, args_inner_51: [&ssa::Value]) -> &ssa::Value {
        return s_inner_51.new_value1(ssa::OP_SQRT, types::types[types::TFLOAT64], args_inner_51[0])
    }, sys::I386, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::MIPS, sys::MIPS64, sys::PPC64, sys::RISCV64, sys::S390_X, sys::WASM)
    add_f("math", "Trunc", function(s_inner_52: &State_inner, n_inner_52: &ir::CallExpr, args_inner_52: [&ssa::Value]) -> &ssa::Value {
        return s_inner_52.new_value1(ssa::OP_TRUNC, types::types[types::TFLOAT64], args_inner_52[0])
    }, sys::ARM64, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math", "Ceil", function(s_inner_53: &State_inner, n_inner_53: &ir::CallExpr, args_inner_53: [&ssa::Value]) -> &ssa::Value {
        return s_inner_53.new_value1(ssa::OP_CEIL, types::types[types::TFLOAT64], args_inner_53[0])
    }, sys::ARM64, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math", "Floor", function(s_inner_54: &State_inner, n_inner_54: &ir::CallExpr, args_inner_54: [&ssa::Value]) -> &ssa::Value {
        return s_inner_54.new_value1(ssa::OP_FLOOR, types::types[types::TFLOAT64], args_inner_54[0])
    }, sys::ARM64, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math", "Round", function(s_inner_55: &State_inner, n_inner_55: &ir::CallExpr, args_inner_55: [&ssa::Value]) -> &ssa::Value {
        return s_inner_55.new_value1(ssa::OP_ROUND, types::types[types::TFLOAT64], args_inner_55[0])
    }, sys::ARM64, sys::PPC64, sys::S390_X)
    add_f("math", "RoundToEven", function(s_inner_56: &State_inner, n_inner_56: &ir::CallExpr, args_inner_56: [&ssa::Value]) -> &ssa::Value {
        return s_inner_56.new_value1(ssa::OP_ROUND_TO_EVEN, types::types[types::TFLOAT64], args_inner_56[0])
    }, sys::ARM64, sys::S390_X, sys::WASM)
    add_f("math", "Abs", function(s_inner_57: &State_inner, n_inner_57: &ir::CallExpr, args_inner_57: [&ssa::Value]) -> &ssa::Value {
        return s_inner_57.new_value1(ssa::OP_ABS, types::types[types::TFLOAT64], args_inner_57[0])
    }, sys::ARM64, sys::ARM, sys::LOONG64, sys::PPC64, sys::RISCV64, sys::WASM, sys::MIPS, sys::MIPS64)
    add_f("math", "Copysign", function(s_inner_58: &State_inner, n_inner_58: &ir::CallExpr, args_inner_58: [&ssa::Value]) -> &ssa::Value {
        return s_inner_58.new_value2(ssa::OP_COPYSIGN, types::types[types::TFLOAT64], args_inner_58[0], args_inner_58[1])
    }, sys::LOONG64, sys::PPC64, sys::RISCV64, sys::WASM)
    add_f("math", "FMA", function(s_inner_59: &State_inner, n_inner_59: &ir::CallExpr, args_inner_59: [&ssa::Value]) -> &ssa::Value {
        return s_inner_59.new_value3(ssa::OP_FMA, types::types[types::TFLOAT64], args_inner_59[0], args_inner_59[1], args_inner_59[2])
    }, sys::ARM64, sys::LOONG64, sys::PPC64, sys::RISCV64, sys::S390_X)
    add_f("math", "FMA", function(s_inner_60: &State_inner, n_inner_60: &ir::CallExpr, args_inner_60: [&ssa::Value]) -> &ssa::Value {
        if cfg.goamd64 >= 3 {
            return s_inner_60.new_value3(ssa::OP_FMA, types::types[types::TFLOAT64], args_inner_60[0], args_inner_60[1], args_inner_60[2])
        }
        let v_inner_26 = s_inner_60.entry_new_value0_a(ssa::OP_HAS_CPU_FEATURE, types::types[types::TBOOL], ir::syms.x86_has_fma)
        let b_inner_6 = s_inner_60.end_block()
        b_inner_6.kind = ssa::BLOCK_IF
        b_inner_6.set_control(v_inner_26)
        let b_true_inner_4 = s_inner_60.f.new_block(ssa::BLOCK_PLAIN)
        let b_false_inner_4 = s_inner_60.f.new_block(ssa::BLOCK_PLAIN)
        let b_end_inner_4 = s_inner_60.f.new_block(ssa::BLOCK_PLAIN)
        b_inner_6.add_edge_to(b_true_inner_4)
        b_inner_6.add_edge_to(b_false_inner_4)
        b_inner_6.likely = ssa::BRANCH_LIKELY
        s_inner_60.start_block(b_true_inner_4)
        s_inner_60.vars[n_inner_60] = s_inner_60.new_value3(ssa::OP_FMA, types::types[types::TFLOAT64], args_inner_60[0], args_inner_60[1], args_inner_60[2])
        s_inner_60.end_block().add_edge_to(b_end_inner_4)
        s_inner_60.start_block(b_false_inner_4)
        s_inner_60.vars[n_inner_60] = s_inner_60.call_result(n_inner_60, CALL_NORMAL)
        s_inner_60.end_block().add_edge_to(b_end_inner_4)
        s_inner_60.start_block(b_end_inner_4)
        return s_inner_60.variable(n_inner_60, types::types[types::TFLOAT64])
    }, sys::AMD64)
    add_f("math", "FMA", function(s_inner_61: &State_inner, n_inner_61: &ir::CallExpr, args_inner_61: [&ssa::Value]) -> &ssa::Value {
        let addr_inner_4 = s_inner_61.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.arm_has_vf_pv4, s_inner_61.sb)
        let v_inner_27 = s_inner_61.load(types::types[types::TBOOL], addr_inner_4)
        let b_inner_7 = s_inner_61.end_block()
        b_inner_7.kind = ssa::BLOCK_IF
        b_inner_7.set_control(v_inner_27)
        let b_true_inner_5 = s_inner_61.f.new_block(ssa::BLOCK_PLAIN)
        let b_false_inner_5 = s_inner_61.f.new_block(ssa::BLOCK_PLAIN)
        let b_end_inner_5 = s_inner_61.f.new_block(ssa::BLOCK_PLAIN)
        b_inner_7.add_edge_to(b_true_inner_5)
        b_inner_7.add_edge_to(b_false_inner_5)
        b_inner_7.likely = ssa::BRANCH_LIKELY
        s_inner_61.start_block(b_true_inner_5)
        s_inner_61.vars[n_inner_61] = s_inner_61.new_value3(ssa::OP_FMA, types::types[types::TFLOAT64], args_inner_61[0], args_inner_61[1], args_inner_61[2])
        s_inner_61.end_block().add_edge_to(b_end_inner_5)
        s_inner_61.start_block(b_false_inner_5)
        s_inner_61.vars[n_inner_61] = s_inner_61.call_result(n_inner_61, CALL_NORMAL)
        s_inner_61.end_block().add_edge_to(b_end_inner_5)
        s_inner_61.start_block(b_end_inner_5)
        return s_inner_61.variable(n_inner_61, types::types[types::TFLOAT64])
    }, sys::ARM)
    let make_round_amd64 = function(op_inner_6: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_62: &State_inner, n_inner_62: &ir::CallExpr, args_inner_62: [&ssa::Value]) -> &ssa::Value {
            if cfg.goamd64 >= 2 {
                return s_inner_62.new_value1(op_inner_6, types::types[types::TFLOAT64], args_inner_62[0])
            }
            let v_inner_28 = s_inner_62.entry_new_value0_a(ssa::OP_HAS_CPU_FEATURE, types::types[types::TBOOL], ir::syms.x86_has_sse41)
            let b_inner_8 = s_inner_62.end_block()
            b_inner_8.kind = ssa::BLOCK_IF
            b_inner_8.set_control(v_inner_28)
            let b_true_inner_6 = s_inner_62.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_6 = s_inner_62.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_6 = s_inner_62.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_8.add_edge_to(b_true_inner_6)
            b_inner_8.add_edge_to(b_false_inner_6)
            b_inner_8.likely = ssa::BRANCH_LIKELY
            s_inner_62.start_block(b_true_inner_6)
            s_inner_62.vars[n_inner_62] = s_inner_62.new_value1(op_inner_6, types::types[types::TFLOAT64], args_inner_62[0])
            s_inner_62.end_block().add_edge_to(b_end_inner_6)
            s_inner_62.start_block(b_false_inner_6)
            s_inner_62.vars[n_inner_62] = s_inner_62.call_result(n_inner_62, CALL_NORMAL)
            s_inner_62.end_block().add_edge_to(b_end_inner_6)
            s_inner_62.start_block(b_end_inner_6)
            return s_inner_62.variable(n_inner_62, types::types[types::TFLOAT64])
        }
    }
    add_f("math", "RoundToEven", make_round_amd64(ssa::OP_ROUND_TO_EVEN), sys::AMD64)
    add_f("math", "Floor", make_round_amd64(ssa::OP_FLOOR), sys::AMD64)
    add_f("math", "Ceil", make_round_amd64(ssa::OP_CEIL), sys::AMD64)
    add_f("math", "Trunc", make_round_amd64(ssa::OP_TRUNC), sys::AMD64)
    let make_round_loong64 = function(op_inner_7: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_63: &State_inner, n_inner_63: &ir::CallExpr, args_inner_63: [&ssa::Value]) -> &ssa::Value {
            let addr_inner_5 = s_inner_63.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.loong64_has_lsx, s_inner_63.sb)
            let v_inner_29 = s_inner_63.load(types::types[types::TBOOL], addr_inner_5)
            let b_inner_9 = s_inner_63.end_block()
            b_inner_9.kind = ssa::BLOCK_IF
            b_inner_9.set_control(v_inner_29)
            let b_true_inner_7 = s_inner_63.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_7 = s_inner_63.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_7 = s_inner_63.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_9.add_edge_to(b_true_inner_7)
            b_inner_9.add_edge_to(b_false_inner_7)
            b_inner_9.likely = ssa::BRANCH_LIKELY
            s_inner_63.start_block(b_true_inner_7)
            s_inner_63.vars[n_inner_63] = s_inner_63.new_value1(op_inner_7, types::types[types::TFLOAT64], args_inner_63[0])
            s_inner_63.end_block().add_edge_to(b_end_inner_7)
            s_inner_63.start_block(b_false_inner_7)
            s_inner_63.vars[n_inner_63] = s_inner_63.call_result(n_inner_63, CALL_NORMAL)
            s_inner_63.end_block().add_edge_to(b_end_inner_7)
            s_inner_63.start_block(b_end_inner_7)
            return s_inner_63.variable(n_inner_63, types::types[types::TFLOAT64])
        }
    }
    add_f("math", "RoundToEven", make_round_loong64(ssa::OP_ROUND_TO_EVEN), sys::LOONG64)
    add_f("math", "Floor", make_round_loong64(ssa::OP_FLOOR), sys::LOONG64)
    add_f("math", "Ceil", make_round_loong64(ssa::OP_CEIL), sys::LOONG64)
    add_f("math", "Trunc", make_round_loong64(ssa::OP_TRUNC), sys::LOONG64)
    add_f("math/bits", "TrailingZeros64", function(s_inner_64: &State_inner, n_inner_64: &ir::CallExpr, args_inner_64: [&ssa::Value]) -> &ssa::Value {
        return s_inner_64.new_value1(ssa::OP_CTZ64, types::types[types::TINT], args_inner_64[0])
    }, sys::AMD64, sys::ARM64, sys::ARM, sys::LOONG64, sys::S390_X, sys::MIPS, sys::PPC64, sys::WASM)
    add_f("math/bits", "TrailingZeros64", function(s_inner_65: &State_inner, n_inner_65: &ir::CallExpr, args_inner_65: [&ssa::Value]) -> &ssa::Value {
        let lo = s_inner_65.new_value1(ssa::OP_INT64_LO, types::types[types::TUINT32], args_inner_65[0])
        let hi = s_inner_65.new_value1(ssa::OP_INT64_HI, types::types[types::TUINT32], args_inner_65[0])
        return s_inner_65.new_value2(ssa::OP_CTZ64_ON32, types::types[types::TINT], lo, hi)
    }, sys::I386)
    add_f("math/bits", "TrailingZeros32", function(s_inner_66: &State_inner, n_inner_66: &ir::CallExpr, args_inner_66: [&ssa::Value]) -> &ssa::Value {
        return s_inner_66.new_value1(ssa::OP_CTZ32, types::types[types::TINT], args_inner_66[0])
    }, sys::AMD64, sys::I386, sys::ARM64, sys::ARM, sys::LOONG64, sys::S390_X, sys::MIPS, sys::PPC64, sys::WASM)
    add_f("math/bits", "TrailingZeros16", function(s_inner_67: &State_inner, n_inner_67: &ir::CallExpr, args_inner_67: [&ssa::Value]) -> &ssa::Value {
        return s_inner_67.new_value1(ssa::OP_CTZ16, types::types[types::TINT], args_inner_67[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::I386, sys::MIPS, sys::LOONG64, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math/bits", "TrailingZeros8", function(s_inner_68: &State_inner, n_inner_68: &ir::CallExpr, args_inner_68: [&ssa::Value]) -> &ssa::Value {
        return s_inner_68.new_value1(ssa::OP_CTZ8, types::types[types::TINT], args_inner_68[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::I386, sys::MIPS, sys::LOONG64, sys::PPC64, sys::S390_X, sys::WASM)
    if cfg.goriscv64 >= 22 {
        add_f("math/bits", "TrailingZeros64", function(s_inner_69: &State_inner, n_inner_69: &ir::CallExpr, args_inner_69: [&ssa::Value]) -> &ssa::Value {
            return s_inner_69.new_value1(ssa::OP_CTZ64, types::types[types::TINT], args_inner_69[0])
        }, sys::RISCV64)
        add_f("math/bits", "TrailingZeros32", function(s_inner_70: &State_inner, n_inner_70: &ir::CallExpr, args_inner_70: [&ssa::Value]) -> &ssa::Value {
            return s_inner_70.new_value1(ssa::OP_CTZ32, types::types[types::TINT], args_inner_70[0])
        }, sys::RISCV64)
        add_f("math/bits", "TrailingZeros16", function(s_inner_71: &State_inner, n_inner_71: &ir::CallExpr, args_inner_71: [&ssa::Value]) -> &ssa::Value {
            return s_inner_71.new_value1(ssa::OP_CTZ16, types::types[types::TINT], args_inner_71[0])
        }, sys::RISCV64)
        add_f("math/bits", "TrailingZeros8", function(s_inner_72: &State_inner, n_inner_72: &ir::CallExpr, args_inner_72: [&ssa::Value]) -> &ssa::Value {
            return s_inner_72.new_value1(ssa::OP_CTZ8, types::types[types::TINT], args_inner_72[0])
        }, sys::RISCV64)
    }
    alias_("math/bits", "ReverseBytes64", "internal/runtime/sys", "Bswap64", all...)
    alias_("math/bits", "ReverseBytes32", "internal/runtime/sys", "Bswap32", all...)
    add_f("math/bits", "ReverseBytes16", function(s_inner_73: &State_inner, n_inner_73: &ir::CallExpr, args_inner_73: [&ssa::Value]) -> &ssa::Value {
        return s_inner_73.new_value1(ssa::OP_BSWAP16, types::types[types::TUINT16], args_inner_73[0])
    }, sys::LOONG64)
    if cfg.goppc64 >= 10 {
        add_f("math/bits", "ReverseBytes16", function(s_inner_74: &State_inner, n_inner_74: &ir::CallExpr, args_inner_74: [&ssa::Value]) -> &ssa::Value {
            return s_inner_74.new_value1(ssa::OP_BSWAP16, types::types[types::TUINT], args_inner_74[0])
        }, sys::PPC64)
    }
    if cfg.goriscv64 >= 22 {
        add_f("math/bits", "ReverseBytes16", function(s_inner_75: &State_inner, n_inner_75: &ir::CallExpr, args_inner_75: [&ssa::Value]) -> &ssa::Value {
            return s_inner_75.new_value1(ssa::OP_BSWAP16, types::types[types::TUINT16], args_inner_75[0])
        }, sys::RISCV64)
    }
    add_f("math/bits", "Len64", function(s_inner_76: &State_inner, n_inner_76: &ir::CallExpr, args_inner_76: [&ssa::Value]) -> &ssa::Value {
        return s_inner_76.new_value1(ssa::OP_BIT_LEN64, types::types[types::TINT], args_inner_76[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::MIPS, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math/bits", "Len32", function(s_inner_77: &State_inner, n_inner_77: &ir::CallExpr, args_inner_77: [&ssa::Value]) -> &ssa::Value {
        return s_inner_77.new_value1(ssa::OP_BIT_LEN32, types::types[types::TINT], args_inner_77[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::MIPS, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math/bits", "Len16", function(s_inner_78: &State_inner, n_inner_78: &ir::CallExpr, args_inner_78: [&ssa::Value]) -> &ssa::Value {
        return s_inner_78.new_value1(ssa::OP_BIT_LEN16, types::types[types::TINT], args_inner_78[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::MIPS, sys::PPC64, sys::S390_X, sys::WASM)
    add_f("math/bits", "Len8", function(s_inner_79: &State_inner, n_inner_79: &ir::CallExpr, args_inner_79: [&ssa::Value]) -> &ssa::Value {
        return s_inner_79.new_value1(ssa::OP_BIT_LEN8, types::types[types::TINT], args_inner_79[0])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::MIPS, sys::PPC64, sys::S390_X, sys::WASM)
    if cfg.goriscv64 >= 22 {
        add_f("math/bits", "Len64", function(s_inner_80: &State_inner, n_inner_80: &ir::CallExpr, args_inner_80: [&ssa::Value]) -> &ssa::Value {
            return s_inner_80.new_value1(ssa::OP_BIT_LEN64, types::types[types::TINT], args_inner_80[0])
        }, sys::RISCV64)
        add_f("math/bits", "Len32", function(s_inner_81: &State_inner, n_inner_81: &ir::CallExpr, args_inner_81: [&ssa::Value]) -> &ssa::Value {
            return s_inner_81.new_value1(ssa::OP_BIT_LEN32, types::types[types::TINT], args_inner_81[0])
        }, sys::RISCV64)
        add_f("math/bits", "Len16", function(s_inner_82: &State_inner, n_inner_82: &ir::CallExpr, args_inner_82: [&ssa::Value]) -> &ssa::Value {
            return s_inner_82.new_value1(ssa::OP_BIT_LEN16, types::types[types::TINT], args_inner_82[0])
        }, sys::RISCV64)
        add_f("math/bits", "Len8", function(s_inner_83: &State_inner, n_inner_83: &ir::CallExpr, args_inner_83: [&ssa::Value]) -> &ssa::Value {
            return s_inner_83.new_value1(ssa::OP_BIT_LEN8, types::types[types::TINT], args_inner_83[0])
        }, sys::RISCV64)
    }
    alias_("math/bits", "Len", "math/bits", "Len64", p8...)
    alias_("math/bits", "Len", "math/bits", "Len32", p4...)
    add_f("math/bits", "Reverse64", function(s_inner_84: &State_inner, n_inner_84: &ir::CallExpr, args_inner_84: [&ssa::Value]) -> &ssa::Value {
        return s_inner_84.new_value1(ssa::OP_BIT_REV64, types::types[types::TUINT64], args_inner_84[0])
    }, sys::ARM64, sys::LOONG64)
    add_f("math/bits", "Reverse32", function(s_inner_85: &State_inner, n_inner_85: &ir::CallExpr, args_inner_85: [&ssa::Value]) -> &ssa::Value {
        return s_inner_85.new_value1(ssa::OP_BIT_REV32, types::types[types::TUINT32], args_inner_85[0])
    }, sys::ARM64, sys::LOONG64)
    add_f("math/bits", "Reverse16", function(s_inner_86: &State_inner, n_inner_86: &ir::CallExpr, args_inner_86: [&ssa::Value]) -> &ssa::Value {
        return s_inner_86.new_value1(ssa::OP_BIT_REV16, types::types[types::TUINT16], args_inner_86[0])
    }, sys::ARM64, sys::LOONG64)
    add_f("math/bits", "Reverse8", function(s_inner_87: &State_inner, n_inner_87: &ir::CallExpr, args_inner_87: [&ssa::Value]) -> &ssa::Value {
        return s_inner_87.new_value1(ssa::OP_BIT_REV8, types::types[types::TUINT8], args_inner_87[0])
    }, sys::ARM64, sys::LOONG64)
    add_f("math/bits", "Reverse", function(s_inner_88: &State_inner, n_inner_88: &ir::CallExpr, args_inner_88: [&ssa::Value]) -> &ssa::Value {
        return s_inner_88.new_value1(ssa::OP_BIT_REV64, types::types[types::TUINT], args_inner_88[0])
    }, sys::ARM64, sys::LOONG64)
    add_f("math/bits", "RotateLeft8", function(s_inner_89: &State_inner, n_inner_89: &ir::CallExpr, args_inner_89: [&ssa::Value]) -> &ssa::Value {
        return s_inner_89.new_value2(ssa::OP_ROTATE_LEFT8, types::types[types::TUINT8], args_inner_89[0], args_inner_89[1])
    }, sys::AMD64, sys::RISCV64)
    add_f("math/bits", "RotateLeft16", function(s_inner_90: &State_inner, n_inner_90: &ir::CallExpr, args_inner_90: [&ssa::Value]) -> &ssa::Value {
        return s_inner_90.new_value2(ssa::OP_ROTATE_LEFT16, types::types[types::TUINT16], args_inner_90[0], args_inner_90[1])
    }, sys::AMD64, sys::RISCV64)
    add_f("math/bits", "RotateLeft32", function(s_inner_91: &State_inner, n_inner_91: &ir::CallExpr, args_inner_91: [&ssa::Value]) -> &ssa::Value {
        return s_inner_91.new_value2(ssa::OP_ROTATE_LEFT32, types::types[types::TUINT32], args_inner_91[0], args_inner_91[1])
    }, sys::AMD64, sys::ARM, sys::ARM64, sys::LOONG64, sys::PPC64, sys::RISCV64, sys::S390_X, sys::WASM)
    add_f("math/bits", "RotateLeft64", function(s_inner_92: &State_inner, n_inner_92: &ir::CallExpr, args_inner_92: [&ssa::Value]) -> &ssa::Value {
        return s_inner_92.new_value2(ssa::OP_ROTATE_LEFT64, types::types[types::TUINT64], args_inner_92[0], args_inner_92[1])
    }, sys::AMD64, sys::ARM64, sys::LOONG64, sys::PPC64, sys::RISCV64, sys::S390_X, sys::WASM)
    alias_("math/bits", "RotateLeft", "math/bits", "RotateLeft64", p8...)
    let make_ones_count_amd64 = function(op_inner_8: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_93: &State_inner, n_inner_93: &ir::CallExpr, args_inner_93: [&ssa::Value]) -> &ssa::Value {
            if cfg.goamd64 >= 2 {
                return s_inner_93.new_value1(op_inner_8, types::types[types::TINT], args_inner_93[0])
            }
            let v_inner_30 = s_inner_93.entry_new_value0_a(ssa::OP_HAS_CPU_FEATURE, types::types[types::TBOOL], ir::syms.x86_has_popcnt)
            let b_inner_10 = s_inner_93.end_block()
            b_inner_10.kind = ssa::BLOCK_IF
            b_inner_10.set_control(v_inner_30)
            let b_true_inner_8 = s_inner_93.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_8 = s_inner_93.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_8 = s_inner_93.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_10.add_edge_to(b_true_inner_8)
            b_inner_10.add_edge_to(b_false_inner_8)
            b_inner_10.likely = ssa::BRANCH_LIKELY
            s_inner_93.start_block(b_true_inner_8)
            s_inner_93.vars[n_inner_93] = s_inner_93.new_value1(op_inner_8, types::types[types::TINT], args_inner_93[0])
            s_inner_93.end_block().add_edge_to(b_end_inner_8)
            s_inner_93.start_block(b_false_inner_8)
            s_inner_93.vars[n_inner_93] = s_inner_93.call_result(n_inner_93, CALL_NORMAL)
            s_inner_93.end_block().add_edge_to(b_end_inner_8)
            s_inner_93.start_block(b_end_inner_8)
            return s_inner_93.variable(n_inner_93, types::types[types::TINT])
        }
    }
    let make_ones_count_loong64 = function(op_inner_9: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_94: &State_inner, n_inner_94: &ir::CallExpr, args_inner_94: [&ssa::Value]) -> &ssa::Value {
            let addr_inner_6 = s_inner_94.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.loong64_has_lsx, s_inner_94.sb)
            let v_inner_31 = s_inner_94.load(types::types[types::TBOOL], addr_inner_6)
            let b_inner_11 = s_inner_94.end_block()
            b_inner_11.kind = ssa::BLOCK_IF
            b_inner_11.set_control(v_inner_31)
            let b_true_inner_9 = s_inner_94.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_9 = s_inner_94.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_9 = s_inner_94.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_11.add_edge_to(b_true_inner_9)
            b_inner_11.add_edge_to(b_false_inner_9)
            b_inner_11.likely = ssa::BRANCH_LIKELY
            s_inner_94.start_block(b_true_inner_9)
            s_inner_94.vars[n_inner_94] = s_inner_94.new_value1(op_inner_9, types::types[types::TINT], args_inner_94[0])
            s_inner_94.end_block().add_edge_to(b_end_inner_9)
            s_inner_94.start_block(b_false_inner_9)
            s_inner_94.vars[n_inner_94] = s_inner_94.call_result(n_inner_94, CALL_NORMAL)
            s_inner_94.end_block().add_edge_to(b_end_inner_9)
            s_inner_94.start_block(b_end_inner_9)
            return s_inner_94.variable(n_inner_94, types::types[types::TINT])
        }
    }
    let make_ones_count_riscv64 = function(op_inner_10: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return function(s_inner_95: &State_inner, n_inner_95: &ir::CallExpr, args_inner_95: [&ssa::Value]) -> &ssa::Value {
            if cfg.goriscv64 >= 22 {
                return s_inner_95.new_value1(op_inner_10, types::types[types::TINT], args_inner_95[0])
            }
            let addr_inner_7 = s_inner_95.entry_new_value1_a(ssa::OP_ADDR, types::types[types::TBOOL].ptr_to(), ir::syms.riscv64_has_zbb, s_inner_95.sb)
            let v_inner_32 = s_inner_95.load(types::types[types::TBOOL], addr_inner_7)
            let b_inner_12 = s_inner_95.end_block()
            b_inner_12.kind = ssa::BLOCK_IF
            b_inner_12.set_control(v_inner_32)
            let b_true_inner_10 = s_inner_95.f.new_block(ssa::BLOCK_PLAIN)
            let b_false_inner_10 = s_inner_95.f.new_block(ssa::BLOCK_PLAIN)
            let b_end_inner_10 = s_inner_95.f.new_block(ssa::BLOCK_PLAIN)
            b_inner_12.add_edge_to(b_true_inner_10)
            b_inner_12.add_edge_to(b_false_inner_10)
            b_inner_12.likely = ssa::BRANCH_LIKELY
            s_inner_95.start_block(b_true_inner_10)
            s_inner_95.vars[n_inner_95] = s_inner_95.new_value1(op_inner_10, types::types[types::TINT], args_inner_95[0])
            s_inner_95.end_block().add_edge_to(b_end_inner_10)
            s_inner_95.start_block(b_false_inner_10)
            s_inner_95.vars[n_inner_95] = s_inner_95.call_result(n_inner_95, CALL_NORMAL)
            s_inner_95.end_block().add_edge_to(b_end_inner_10)
            s_inner_95.start_block(b_end_inner_10)
            return s_inner_95.variable(n_inner_95, types::types[types::TINT])
        }
    }
    add_f("math/bits", "OnesCount64", make_ones_count_amd64(ssa::OP_POP_COUNT64), sys::AMD64)
    add_f("math/bits", "OnesCount64", make_ones_count_loong64(ssa::OP_POP_COUNT64), sys::LOONG64)
    add_f("math/bits", "OnesCount64", make_ones_count_riscv64(ssa::OP_POP_COUNT64), sys::RISCV64)
    add_f("math/bits", "OnesCount64", function(s_inner_96: &State_inner, n_inner_96: &ir::CallExpr, args_inner_96: [&ssa::Value]) -> &ssa::Value {
        return s_inner_96.new_value1(ssa::OP_POP_COUNT64, types::types[types::TINT], args_inner_96[0])
    }, sys::PPC64, sys::ARM64, sys::S390_X, sys::WASM)
    add_f("math/bits", "OnesCount32", make_ones_count_amd64(ssa::OP_POP_COUNT32), sys::AMD64)
    add_f("math/bits", "OnesCount32", make_ones_count_loong64(ssa::OP_POP_COUNT32), sys::LOONG64)
    add_f("math/bits", "OnesCount32", make_ones_count_riscv64(ssa::OP_POP_COUNT32), sys::RISCV64)
    add_f("math/bits", "OnesCount32", function(s_inner_97: &State_inner, n_inner_97: &ir::CallExpr, args_inner_97: [&ssa::Value]) -> &ssa::Value {
        return s_inner_97.new_value1(ssa::OP_POP_COUNT32, types::types[types::TINT], args_inner_97[0])
    }, sys::PPC64, sys::ARM64, sys::S390_X, sys::WASM)
    add_f("math/bits", "OnesCount16", make_ones_count_amd64(ssa::OP_POP_COUNT16), sys::AMD64)
    add_f("math/bits", "OnesCount16", make_ones_count_loong64(ssa::OP_POP_COUNT16), sys::LOONG64)
    add_f("math/bits", "OnesCount16", make_ones_count_riscv64(ssa::OP_POP_COUNT16), sys::RISCV64)
    add_f("math/bits", "OnesCount16", function(s_inner_98: &State_inner, n_inner_98: &ir::CallExpr, args_inner_98: [&ssa::Value]) -> &ssa::Value {
        return s_inner_98.new_value1(ssa::OP_POP_COUNT16, types::types[types::TINT], args_inner_98[0])
    }, sys::ARM64, sys::S390_X, sys::PPC64, sys::WASM)
    add_f("math/bits", "OnesCount8", function(s_inner_99: &State_inner, n_inner_99: &ir::CallExpr, args_inner_99: [&ssa::Value]) -> &ssa::Value {
        return s_inner_99.new_value1(ssa::OP_POP_COUNT8, types::types[types::TINT], args_inner_99[0])
    }, sys::S390_X, sys::PPC64, sys::WASM)
    if cfg.goriscv64 >= 22 {
        add_f("math/bits", "OnesCount8", make_ones_count_riscv64(ssa::OP_POP_COUNT8), sys::RISCV64)
    }
    alias_("math/bits", "OnesCount", "math/bits", "OnesCount64", p8...)
    add("math/bits", "Mul64", function(s_inner_100: &State_inner, n_inner_100: &ir::CallExpr, args_inner_100: [&ssa::Value]) -> &ssa::Value {
        return s_inner_100.new_value2(ssa::OP_MUL64UHILO, types::new_tuple(types::types[types::TUINT64], types::types[types::TUINT64]), args_inner_100[0], args_inner_100[1])
    }, all...)
    alias_("math/bits", "Mul", "math/bits", "Mul64", p8...)
    add_f("math/bits", "Add64", function(s_inner_101: &State_inner, n_inner_101: &ir::CallExpr, args_inner_101: [&ssa::Value]) -> &ssa::Value {
        return s_inner_101.new_value3(ssa::OP_ADD64CARRY, types::new_tuple(types::types[types::TUINT64], types::types[types::TUINT64]), args_inner_101[0], args_inner_101[1], args_inner_101[2])
    }, sys::AMD64, sys::ARM64, sys::PPC64, sys::S390_X, sys::RISCV64, sys::LOONG64, sys::MIPS64)
    alias_("math/bits", "Add", "math/bits", "Add64", p8...)
    alias_("internal/runtime/math", "Add64", "math/bits", "Add64", all...)
    add_f("math/bits", "Sub64", function(s_inner_102: &State_inner, n_inner_102: &ir::CallExpr, args_inner_102: [&ssa::Value]) -> &ssa::Value {
        return s_inner_102.new_value3(ssa::OP_SUB64BORROW, types::new_tuple(types::types[types::TUINT64], types::types[types::TUINT64]), args_inner_102[0], args_inner_102[1], args_inner_102[2])
    }, sys::AMD64, sys::ARM64, sys::PPC64, sys::S390_X, sys::RISCV64, sys::LOONG64, sys::MIPS64)
    alias_("math/bits", "Sub", "math/bits", "Sub64", p8...)
    add_f("math/bits", "Div64", function(s_inner_103: &State_inner, n_inner_103: &ir::CallExpr, args_inner_103: [&ssa::Value]) -> &ssa::Value {
        let cmp_zero = s_inner_103.new_value2(s_inner_103.ssa_op(ir::ONE, types::types[types::TUINT64]), types::types[types::TBOOL], args_inner_103[2], s_inner_103.zero_val(types::types[types::TUINT64]))
        s_inner_103.check(cmp_zero, ir::syms.panicdivide)
        let cmp_overflow = s_inner_103.new_value2(s_inner_103.ssa_op(ir::OLT, types::types[types::TUINT64]), types::types[types::TBOOL], args_inner_103[0], args_inner_103[2])
        s_inner_103.check(cmp_overflow, ir::syms.panicoverflow)
        return s_inner_103.new_value3(ssa::OP_DIV128U, types::new_tuple(types::types[types::TUINT64], types::types[types::TUINT64]), args_inner_103[0], args_inner_103[1], args_inner_103[2])
    }, sys::AMD64)
    alias_("math/bits", "Div", "math/bits", "Div64", sys::arch_amd64)
    alias_("internal/runtime/sys", "TrailingZeros8", "math/bits", "TrailingZeros8", all...)
    alias_("internal/runtime/sys", "TrailingZeros32", "math/bits", "TrailingZeros32", all...)
    alias_("internal/runtime/sys", "TrailingZeros64", "math/bits", "TrailingZeros64", all...)
    alias_("internal/runtime/sys", "Len8", "math/bits", "Len8", all...)
    alias_("internal/runtime/sys", "Len64", "math/bits", "Len64", all...)
    alias_("internal/runtime/sys", "OnesCount64", "math/bits", "OnesCount64", all...)
    alias_("sync/atomic", "LoadInt32", "internal/runtime/atomic", "Load", all...)
    alias_("sync/atomic", "LoadInt64", "internal/runtime/atomic", "Load64", all...)
    alias_("sync/atomic", "LoadPointer", "internal/runtime/atomic", "Loadp", all...)
    alias_("sync/atomic", "LoadUint32", "internal/runtime/atomic", "Load", all...)
    alias_("sync/atomic", "LoadUint64", "internal/runtime/atomic", "Load64", all...)
    alias_("sync/atomic", "LoadUintptr", "internal/runtime/atomic", "Load", p4...)
    alias_("sync/atomic", "LoadUintptr", "internal/runtime/atomic", "Load64", p8...)
    alias_("sync/atomic", "StoreInt32", "internal/runtime/atomic", "Store", all...)
    alias_("sync/atomic", "StoreInt64", "internal/runtime/atomic", "Store64", all...)
    alias_("sync/atomic", "StoreUint32", "internal/runtime/atomic", "Store", all...)
    alias_("sync/atomic", "StoreUint64", "internal/runtime/atomic", "Store64", all...)
    alias_("sync/atomic", "StoreUintptr", "internal/runtime/atomic", "Store", p4...)
    alias_("sync/atomic", "StoreUintptr", "internal/runtime/atomic", "Store64", p8...)
    alias_("sync/atomic", "SwapInt32", "internal/runtime/atomic", "Xchg", all...)
    alias_("sync/atomic", "SwapInt64", "internal/runtime/atomic", "Xchg64", all...)
    alias_("sync/atomic", "SwapUint32", "internal/runtime/atomic", "Xchg", all...)
    alias_("sync/atomic", "SwapUint64", "internal/runtime/atomic", "Xchg64", all...)
    alias_("sync/atomic", "SwapUintptr", "internal/runtime/atomic", "Xchg", p4...)
    alias_("sync/atomic", "SwapUintptr", "internal/runtime/atomic", "Xchg64", p8...)
    alias_("sync/atomic", "CompareAndSwapInt32", "internal/runtime/atomic", "Cas", all...)
    alias_("sync/atomic", "CompareAndSwapInt64", "internal/runtime/atomic", "Cas64", all...)
    alias_("sync/atomic", "CompareAndSwapUint32", "internal/runtime/atomic", "Cas", all...)
    alias_("sync/atomic", "CompareAndSwapUint64", "internal/runtime/atomic", "Cas64", all...)
    alias_("sync/atomic", "CompareAndSwapUintptr", "internal/runtime/atomic", "Cas", p4...)
    alias_("sync/atomic", "CompareAndSwapUintptr", "internal/runtime/atomic", "Cas64", p8...)
    alias_("sync/atomic", "AddInt32", "internal/runtime/atomic", "Xadd", all...)
    alias_("sync/atomic", "AddInt64", "internal/runtime/atomic", "Xadd64", all...)
    alias_("sync/atomic", "AddUint32", "internal/runtime/atomic", "Xadd", all...)
    alias_("sync/atomic", "AddUint64", "internal/runtime/atomic", "Xadd64", all...)
    alias_("sync/atomic", "AddUintptr", "internal/runtime/atomic", "Xadd", p4...)
    alias_("sync/atomic", "AddUintptr", "internal/runtime/atomic", "Xadd64", p8...)
    alias_("sync/atomic", "AndInt32", "internal/runtime/atomic", "And32", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "AndUint32", "internal/runtime/atomic", "And32", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "AndInt64", "internal/runtime/atomic", "And64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "AndUint64", "internal/runtime/atomic", "And64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "AndUintptr", "internal/runtime/atomic", "And64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "OrInt32", "internal/runtime/atomic", "Or32", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "OrUint32", "internal/runtime/atomic", "Or32", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "OrInt64", "internal/runtime/atomic", "Or64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "OrUint64", "internal/runtime/atomic", "Or64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("sync/atomic", "OrUintptr", "internal/runtime/atomic", "Or64", sys::arch_arm64, sys::arch_amd64, sys::arch_loong64)
    alias_("math/big", "mulWW", "math/bits", "Mul64", p8...)
    alias_("internal/runtime/maps", "bitsetFirst", "internal/runtime/sys", "TrailingZeros64", sys::arch_amd64)
    add_f("internal/runtime/maps", "bitsetRemoveBelow", function(s_inner_104: &State_inner, n_inner_104: &ir::CallExpr, args_inner_104: [&ssa::Value]) -> &ssa::Value {
        let b_inner_13 = args_inner_104[0]
        let i = args_inner_104[1]
        let one = s_inner_104.const_int64(types::types[types::TUINT64], 1)
        let mutable mask = s_inner_104.new_value2(ssa::OP_LSH8X8, types::types[types::TUINT64], one, i)
        mask = s_inner_104.new_value2(ssa::OP_SUB64, types::types[types::TUINT64], mask, one)
        mask = s_inner_104.new_value1(ssa::OP_COM64, types::types[types::TUINT64], mask)
        return s_inner_104.new_value2(ssa::OP_AND64, types::types[types::TUINT64], b_inner_13, mask)
    }, sys::AMD64)
    add_f("internal/runtime/maps", "bitsetLowestSet", function(s_inner_105: &State_inner, n_inner_105: &ir::CallExpr, args_inner_105: [&ssa::Value]) -> &ssa::Value {
        let b_inner_14 = args_inner_105[0]
        let one_inner = s_inner_105.const_int64(types::types[types::TUINT64], 1)
        let and_ = s_inner_105.new_value2(ssa::OP_AND64, types::types[types::TUINT64], b_inner_14, one_inner)
        return s_inner_105.new_value2(ssa::OP_EQ64, types::types[types::TBOOL], and_, one_inner)
    }, sys::AMD64)
    add_f("internal/runtime/maps", "bitsetShiftOutLowest", function(s_inner_106: &State_inner, n_inner_106: &ir::CallExpr, args_inner_106: [&ssa::Value]) -> &ssa::Value {
        let b_inner_15 = args_inner_106[0]
        let one_inner_2 = s_inner_106.const_int64(types::types[types::TUINT64], 1)
        return s_inner_106.new_value2(ssa::OP_RSH64_UX64, types::types[types::TUINT64], b_inner_15, one_inner_2)
    }, sys::AMD64)
    add_f("internal/runtime/maps", "ctrlGroupMatchH2", function(s_inner_107: &State_inner, n_inner_107: &ir::CallExpr, args_inner_107: [&ssa::Value]) -> &ssa::Value {
        let g = args_inner_107[0]
        let h = args_inner_107[1]
        let gfp = s_inner_107.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, g)
        let hfp = s_inner_107.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, h)
        let mutable broadcast: &ssa::Value = nil
        if buildcfg::goamd64_inner >= 4 {
            broadcast = s_inner_107.new_value1(ssa::OP_AMD64_VPBROADCASTB, types::type_int128, h)
        } else if buildcfg::goamd64_inner >= 2 {
            broadcast = s_inner_107.new_value1(ssa::OP_AMD64_PSHUF_BBROADCAST, types::type_int128, hfp)
        } else {
            let unpack = s_inner_107.new_value2(ssa::OP_AMD64_PUNPCKLBW, types::type_int128, hfp, hfp)
            broadcast = s_inner_107.new_value1_i(ssa::OP_AMD64_PSHUFLW, types::type_int128, 0, unpack)
        }
        let eq = s_inner_107.new_value2(ssa::OP_AMD64_PCMPEQB, types::type_int128, broadcast, gfp)
        let out = s_inner_107.new_value1(ssa::OP_AMD64_PMOVMSKB, types::types[types::TUINT8], eq)
        let ret = s_inner_107.new_value1(ssa::OP_ZERO_EXT8TO64, types::types[types::TUINT64], out)
        return ret
    }, sys::AMD64)
    add_f("internal/runtime/maps", "ctrlGroupMatchEmpty", function(s_inner_108: &State_inner, n_inner_108: &ir::CallExpr, args_inner_108: [&ssa::Value]) -> &ssa::Value {
        let g_inner = args_inner_108[0]
        let gfp_inner = s_inner_108.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, g_inner)
        if buildcfg::goamd64_inner >= 2 {
            let sign = s_inner_108.new_value2(ssa::OP_AMD64_PSIGNB, types::type_int128, gfp_inner, gfp_inner)
            let ret_inner = s_inner_108.new_value1(ssa::OP_AMD64_PMOVMSKB, types::types[types::TUINT64], sign)
            return ret_inner
        }
        let ctrls_empty: uint64 = abi::MAP_CTRL_EMPTY
        let e = s_inner_108.const_int64(types::types[types::TUINT64], (ctrls_empty as int64))
        let efp = s_inner_108.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, e)
        let eq_inner = s_inner_108.new_value2(ssa::OP_AMD64_PCMPEQB, types::type_int128, efp, gfp_inner)
        let out_inner = s_inner_108.new_value1(ssa::OP_AMD64_PMOVMSKB, types::types[types::TUINT8], eq_inner)
        return s_inner_108.new_value1(ssa::OP_ZERO_EXT8TO64, types::types[types::TUINT64], out_inner)
    }, sys::AMD64)
    add_f("internal/runtime/maps", "ctrlGroupMatchEmptyOrDeleted", function(s_inner_109: &State_inner, n_inner_109: &ir::CallExpr, args_inner_109: [&ssa::Value]) -> &ssa::Value {
        let g_inner_2 = args_inner_109[0]
        let gfp_inner_2 = s_inner_109.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, g_inner_2)
        let ret_inner_2 = s_inner_109.new_value1(ssa::OP_AMD64_PMOVMSKB, types::types[types::TUINT64], gfp_inner_2)
        return ret_inner_2
    }, sys::AMD64)
    add_f("internal/runtime/maps", "ctrlGroupMatchFull", function(s_inner_110: &State_inner, n_inner_110: &ir::CallExpr, args_inner_110: [&ssa::Value]) -> &ssa::Value {
        let g_inner_3 = args_inner_110[0]
        let gfp_inner_3 = s_inner_110.new_value1(ssa::OP_AMD64_MOV_QI2F, types::type_int128, g_inner_3)
        let mask_inner = s_inner_110.new_value1(ssa::OP_AMD64_PMOVMSKB, types::types[types::TUINT8], gfp_inner_3)
        let out_inner_2 = s_inner_110.new_value1(ssa::OP_COM8, types::types[types::TUINT8], mask_inner)
        return s_inner_110.new_value1(ssa::OP_ZERO_EXT8TO64, types::types[types::TUINT64], out_inner_2)
    }, sys::AMD64)
    let mutable has_cmov = [&sys::Arch] { sys::arch_amd64, sys::arch_arm64, sys::arch_loong64, sys::arch_ppc64, sys::arch_ppc64_le, sys::arch_wasm }
    if cfg.goriscv64 >= 23 {
        has_cmov = has_cmov.appending(sys::arch_riscv64)
    }
    add("crypto/internal/constanttime", "Select", function(s_inner_111: &State_inner, n_inner_111: &ir::CallExpr, args_inner_111: [&ssa::Value]) -> &ssa::Value {
        let (v_inner_33, x, y) = (args_inner_111[0], args_inner_111[1], args_inner_111[2])
        let mutable check_op: ssa::Op = 0
        let mutable zero: &ssa::Value = nil
        when s_inner_111.config.ptr_size is {
            8 => {
                check_op = ssa::OP_NEQ64
                zero = s_inner_111.const_int64(types::types[types::TINT], 0)
            }
            4 => {
                check_op = ssa::OP_NEQ32
                zero = s_inner_111.const_int32(types::types[types::TINT], 0)
            }
            _ => {
                panic("unreachable")
            }
        }
        let check = s_inner_111.new_value2(check_op, types::types[types::TBOOL], zero, v_inner_33)
        return s_inner_111.new_value3(ssa::OP_COND_SELECT, types::types[types::TINT], x, y, check)
    }, has_cmov...)
    add("crypto/internal/constanttime", "boolToUint8", function(s_inner_112: &State_inner, n_inner_112: &ir::CallExpr, args_inner_112: [&ssa::Value]) -> &ssa::Value {
        return s_inner_112.new_value1(ssa::OP_CVT_BOOL_TO_UINT8, types::types[types::TUINT8], args_inner_112[0])
    }, all...)
    if buildcfg::experiment.flags.simd {
        simd_amd64_intrinsics(add_f)
        simd_arm64_intrinsics(add_f)
        init_wasm_simd()
        add_f(SIMD_PACKAGE, "ClearAVXUpperBits", function(s_inner_113: &State_inner, n_inner_113: &ir::CallExpr, args_inner_113: [&ssa::Value]) -> &ssa::Value {
            s_inner_113.vars[mem_var] = s_inner_113.new_value1(ssa::OP_AMD64_VZEROUPPER, types::type_mem, s_inner_113.mem())
            return nil
        }, sys::AMD64)
        add_f(SIMD_PACKAGE, "Int8x16.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int16x8.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int32x4.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int64x2.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint8x16.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint16x8.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint32x4.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint64x2.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int8x32.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int16x16.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int32x8.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Int64x4.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint8x32.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint16x16.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint32x8.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Uint64x4.IsZero", op_len1(ssa::OP_IS_ZERO_VEC, types::types[types::TBOOL]), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float32x4.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT32X4, types::type_vec128), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float32x8.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT32X8, types::type_vec256), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float32x16.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT32X16, types::type_vec512), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float64x2.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT64X2, types::type_vec128), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float64x4.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT64X4, types::type_vec256), sys::AMD64)
        add_f(SIMD_PACKAGE, "Float64x8.IsNaN", op_len1(ssa::OP_IS_NAN_FLOAT64X8, types::type_vec512), sys::AMD64)
        let sfp4 = function(method: string, hwop: ssa::Op, vectype: &types::Type) {
            add_f(SIMD_PACKAGE, method, function(s_inner_114: &State_inner, n_inner_114: &ir::CallExpr, args_inner_114: [&ssa::Value]) -> &ssa::Value {
                let (x_inner, a_inner, b_inner_16, c, d, y_inner) = (args_inner_114[0], args_inner_114[1], args_inner_114[2], args_inner_114[3], args_inner_114[4], args_inner_114[5])
                if (a_inner.op == ssa::OP_CONST8) and (b_inner_16.op == ssa::OP_CONST8) and (c.op == ssa::OP_CONST8) and (d.op == ssa::OP_CONST8) {
                    let z = select4_from_pair(x_inner, a_inner, b_inner_16, c, d, y_inner, s_inner_114, hwop, vectype)
                    if z != nil {
                        return z
                    }
                }
                return s_inner_114.call_result(n_inner_114, CALL_NORMAL)
            }, sys::AMD64)
        }
        sfp4("Int32x4.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_INT32X4, types::type_vec128)
        sfp4("Uint32x4.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_UINT32X4, types::type_vec128)
        sfp4("Float32x4.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_FLOAT32X4, types::type_vec128)
        sfp4("Int32x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_INT32X8, types::type_vec256)
        sfp4("Uint32x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_UINT32X8, types::type_vec256)
        sfp4("Float32x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_FLOAT32X8, types::type_vec256)
        sfp4("Int32x16.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_INT32X16, types::type_vec512)
        sfp4("Uint32x16.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_UINT32X16, types::type_vec512)
        sfp4("Float32x16.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_FLOAT32X16, types::type_vec512)
        let sfp2 = function(method_inner: string, hwop_inner: ssa::Op, vectype_inner: &types::Type, cscimm: (i: uint8, j: uint8) -> int64) {
            add_f(SIMD_PACKAGE, method_inner, function(s_inner_115: &State_inner, n_inner_115: &ir::CallExpr, args_inner_115: [&ssa::Value]) -> &ssa::Value {
                let (x_inner_2, a_inner_2, b_inner_17, y_inner_2) = (args_inner_115[0], args_inner_115[1], args_inner_115[2], args_inner_115[3])
                if (a_inner_2.op == ssa::OP_CONST8) and (b_inner_17.op == ssa::OP_CONST8) {
                    let z_inner = select2_from_pair(x_inner_2, a_inner_2, b_inner_17, y_inner_2, s_inner_115, hwop_inner, vectype_inner, cscimm)
                    if z_inner != nil {
                        return z_inner
                    }
                }
                return s_inner_115.call_result(n_inner_115, CALL_NORMAL)
            }, sys::AMD64)
        }
        sfp2("Uint64x2.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_UINT64X2, types::type_vec128, cscimm2)
        sfp2("Int64x2.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_INT64X2, types::type_vec128, cscimm2)
        sfp2("Float64x2.ConcatPermuteScalars", ssa::OPCONCAT_SELECTED_CONSTANT_FLOAT64X2, types::type_vec128, cscimm2)
        sfp2("Uint64x4.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_UINT64X4, types::type_vec256, cscimm2g2)
        sfp2("Int64x4.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_INT64X4, types::type_vec256, cscimm2g2)
        sfp2("Float64x4.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_FLOAT64X4, types::type_vec256, cscimm2g2)
        sfp2("Uint64x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_UINT64X8, types::type_vec512, cscimm2g4)
        sfp2("Int64x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_INT64X8, types::type_vec512, cscimm2g4)
        sfp2("Float64x8.ConcatPermuteScalarsGrouped", ssa::OPCONCAT_SELECTED_CONSTANT_GROUPED_FLOAT64X8, types::type_vec512, cscimm2g4)
    }
}

const SIMD_PACKAGE = "simd/archsimd"

function cscimm4(a: uint8, b: uint8, c: uint8, d: uint8) -> int64 {
    return se(a + (b << 2) + (c << 4) + (d << 6))
}

function cscimm2(a: uint8, b: uint8) -> int64 {
    return se(a + (b << 1))
}

function cscimm2g2(a: uint8, b: uint8) -> int64 {
    let g = cscimm2(a, b)
    return (((g + (g << 2)) as int8) as int64)
}

function cscimm2g4(a: uint8, b: uint8) -> int64 {
    let g = cscimm2g2(a, b)
    return (((g + (g << 4)) as int8) as int64)
}

const LLLL = 0
const HLLL = 1
const LHLL = 2
const HHLL = 3
const LLHL = 4
const HLHL = 5
const LHHL = 6
const HHHL = 7
const LLLH = 8
const HLLH = 9
const LHLH = 10
const HHLH = 11
const LLHH = 12
const HLHH = 13
const LHHH = 14
const HHHH = 15

const LL = 0
const HL = 1
const LH = 2
const HH = 3

//x:linkname select2_from_pair cmd/compile/internal/ssagen.select2FromPair
function select2_from_pair(x: &ssa::Value, a: &ssa::Value, b: &ssa::Value, y: &ssa::Value, s: &State_inner, op: ssa::Op, t: &types::Type, csc: (a: uint8, b: uint8) -> int64) -> &ssa::Value {
    let (mutable a_inner, mutable b_inner) = ((a.aux_int8() as uint8), (b.aux_int8() as uint8))
    if (a_inner > 3) or (b_inner > 3) {
        return nil
    }
    let pattern = ((a_inner & 2) >> 1) + (b_inner & 2)
    (a_inner, b_inner) = (a_inner & 1, b_inner & 1)
    when pattern is {
        LL => {
            return s.new_value2_i(op, t, csc(a_inner, b_inner), x, x)
        }
        HH => {
            return s.new_value2_i(op, t, csc(a_inner, b_inner), y, y)
        }
        LH => {
            return s.new_value2_i(op, t, csc(a_inner, b_inner), x, y)
        }
        HL => {
            return s.new_value2_i(op, t, csc(a_inner, b_inner), y, x)
        }
    }
    panic("The preceding switch should have been exhaustive")
}

//x:linkname select4_from_pair cmd/compile/internal/ssagen.select4FromPair
function select4_from_pair(x: &ssa::Value, a: &ssa::Value, b: &ssa::Value, c: &ssa::Value, d: &ssa::Value, y: &ssa::Value, s: &State_inner, op: ssa::Op, t: &types::Type) -> &ssa::Value {
    let (mutable a_inner, mutable b_inner, mutable c_inner, mutable d_inner) = ((a.aux_int8() as uint8), (b.aux_int8() as uint8), (c.aux_int8() as uint8), (d.aux_int8() as uint8))
    if (a_inner > 7) or (b_inner > 7) or (c_inner > 7) or (d_inner > 7) {
        return nil
    }
    let pattern = (a_inner >> 2) + ((b_inner & 4) >> 1) + (c_inner & 4) + ((d_inner & 4) << 1)
    (a_inner, b_inner, c_inner, d_inner) = (a_inner & 3, b_inner & 3, c_inner & 3, d_inner & 3)
    when pattern is {
        LLLL => {
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, c_inner, d_inner), x, x)
        }
        HHHH => {
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, c_inner, d_inner), y, y)
        }
        LLHH => {
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, c_inner, d_inner), x, y)
        }
        HHLL => {
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, c_inner, d_inner), y, x)
        }
        HLLL => {
            let z = s.new_value2_i(op, t, cscimm4(a_inner, a_inner, b_inner, b_inner), y, x)
            return s.new_value2_i(op, t, cscimm4(0, 2, c_inner, d_inner), z, x)
        }
        LHLL => {
            let z_inner = s.new_value2_i(op, t, cscimm4(a_inner, a_inner, b_inner, b_inner), x, y)
            return s.new_value2_i(op, t, cscimm4(0, 2, c_inner, d_inner), z_inner, x)
        }
        HLHH => {
            let z_inner_2 = s.new_value2_i(op, t, cscimm4(a_inner, a_inner, b_inner, b_inner), y, x)
            return s.new_value2_i(op, t, cscimm4(0, 2, c_inner, d_inner), z_inner_2, y)
        }
        LHHH => {
            let z_inner_3 = s.new_value2_i(op, t, cscimm4(a_inner, a_inner, b_inner, b_inner), x, y)
            return s.new_value2_i(op, t, cscimm4(0, 2, c_inner, d_inner), z_inner_3, y)
        }
        LLLH => {
            let z_inner_4 = s.new_value2_i(op, t, cscimm4(c_inner, c_inner, d_inner, d_inner), x, y)
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, 0, 2), x, z_inner_4)
        }
        LLHL => {
            let z_inner_5 = s.new_value2_i(op, t, cscimm4(c_inner, c_inner, d_inner, d_inner), y, x)
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, 0, 2), x, z_inner_5)
        }
        HHLH => {
            let z_inner_6 = s.new_value2_i(op, t, cscimm4(c_inner, c_inner, d_inner, d_inner), x, y)
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, 0, 2), y, z_inner_6)
        }
        HHHL => {
            let z_inner_7 = s.new_value2_i(op, t, cscimm4(c_inner, c_inner, d_inner, d_inner), y, x)
            return s.new_value2_i(op, t, cscimm4(a_inner, b_inner, 0, 2), y, z_inner_7)
        }
        LHLH => {
            let z_inner_8 = s.new_value2_i(op, t, cscimm4(a_inner, c_inner, b_inner, d_inner), x, y)
            return s.new_value2_i(op, t, se(0b11_01_10_00), z_inner_8, z_inner_8)
        }
        HLHL => {
            let z_inner_9 = s.new_value2_i(op, t, cscimm4(b_inner, d_inner, a_inner, c_inner), x, y)
            return s.new_value2_i(op, t, se(0b01_11_00_10), z_inner_9, z_inner_9)
        }
        HLLH => {
            let z_inner_10 = s.new_value2_i(op, t, cscimm4(b_inner, c_inner, a_inner, d_inner), x, y)
            return s.new_value2_i(op, t, se(0b11_01_00_10), z_inner_10, z_inner_10)
        }
        LHHL => {
            let z_inner_11 = s.new_value2_i(op, t, cscimm4(a_inner, d_inner, b_inner, c_inner), x, y)
            return s.new_value2_i(op, t, se(0b01_11_10_00), z_inner_11, z_inner_11)
        }
    }
    panic("The preceding switch should have been exhaustive")
}

// se smears the not-really-a-sign bit of a uint8 to conform to the conventions
// for representing AuxInt in ssa.
function se(x: uint8) -> int64 {
    return ((x as int8) as int64)
}

//x:linkname op_len1 cmd/compile/internal/ssagen.opLen1
function op_len1(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value1(op, t, args[0])
    }
}

//x:linkname op_len2 cmd/compile/internal/ssagen.opLen2
function op_len2(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value2(op, t, args[0], args[1])
    }
}

//x:linkname op_len2_21 cmd/compile/internal/ssagen.opLen2_21
function op_len2_21(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value2(op, t, args[1], args[0])
    }
}

//x:linkname op_len3 cmd/compile/internal/ssagen.opLen3
function op_len3(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value3(op, t, args[0], args[1], args[2])
    }
}

//x:linkname ssa_vec_by_size cmd/compile/internal/ssagen.ssaVecBySize
let ssa_vec_by_size = {int64: &types::Type} { 16: types::type_vec128, 32: types::type_vec256, 64: types::type_vec512 }

//x:linkname op_len3_31_zero3 cmd/compile/internal/ssagen.opLen3_31Zero3
function op_len3_31_zero3(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        {
            let (t_inner, ok) = ssa_vec_by_size[args[1].type.size()]
            if not ok {
                panic("unknown simd vector size")
            } else {
                return s.new_value3(op, t_inner, s.new_value0(ssa::OP_ZERO_SIMD, t_inner), args[1], args[0])
            }
        }
    }
}

//x:linkname op_len3_21 cmd/compile/internal/ssagen.opLen3_21
function op_len3_21(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value3(op, t, args[1], args[0], args[2])
    }
}

//x:linkname op_len3_231 cmd/compile/internal/ssagen.opLen3_231
function op_len3_231(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value3(op, t, args[2], args[0], args[1])
    }
}

//x:linkname op_len4 cmd/compile/internal/ssagen.opLen4
function op_len4(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value4(op, t, args[0], args[1], args[2], args[3])
    }
}

//x:linkname op_len4_231 cmd/compile/internal/ssagen.opLen4_231
function op_len4_231(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value4(op, t, args[2], args[0], args[1], args[3])
    }
}

//x:linkname op_len4_31 cmd/compile/internal/ssagen.opLen4_31
function op_len4_31(op: ssa::Op, t: &types::Type) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value4(op, t, args[2], args[1], args[0], args[3])
    }
}

//x:linkname imm_jump_table cmd/compile/internal/ssagen.immJumpTable
function imm_jump_table(s: &State_inner, mutable idx: &ssa::Value, intrinsic_call: &ir::CallExpr, gen_op: (&State_inner, integer) -> unit) -> &ssa::Value {
    if not idx.type.is_kind(types::TUINT8) and not idx.type.is_kind(types::TUINT64) {
        panic("immJumpTable expects uint8 or uint64 value")
    }
    if idx.type.is_kind(types::TUINT64) {
        idx = s.conv(nil, idx, idx.type, types::types[types::TUINT8])
    }
    if base::ctxt.retpoline {
        return branch_table_imm8(s, idx, intrinsic_call, gen_op)
    }
    let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
    let t = types::types[types::TUINTPTR]
    idx = s.conv(nil, idx, idx.type, t)
    let b = s.cur_block
    b.kind = ssa::BLOCK_JUMP_TABLE
    b.pos = intrinsic_call.pos()
    b.set_control(idx)
    let targets = [&ssa::Block; 256]::zero()
    for i in 0..<256 {
        let t_inner = s.f.new_block(ssa::BLOCK_PLAIN)
        targets[i] = t_inner
        b.add_edge_to(t_inner)
    }
    s.end_block()
    for (i_inner, t_inner_2) in targets {
        s.start_block(t_inner_2)
        gen_op(s, i_inner)
        if t_inner_2.kind != ssa::BLOCK_EXIT {
            t_inner_2.add_edge_to(b_end)
        }
        s.end_block()
    }
    s.start_block(b_end)
    let ret = s.variable(intrinsic_call, intrinsic_call.type())
    return ret
}

//x:linkname branch_table_imm8 cmd/compile/internal/ssagen.branchTableImm8
function branch_table_imm8(s: &State_inner, idx: &ssa::Value, intrinsic_call: &ir::CallExpr, gen_op: (&State_inner, integer) -> unit) -> &ssa::Value {
    return branch_table_n(s, idx, intrinsic_call, gen_op, 256, true)
}

//x:linkname branch_table_n cmd/compile/internal/ssagen.branchTableN
function branch_table_n(s: &State_inner, mutable idx: &ssa::Value, intrinsic_call: &ir::CallExpr, gen_op: (&State_inner, integer) -> unit, imm_limit: uint64, pre_checked: boolean) -> &ssa::Value {
    let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_panic = s.f.new_block(ssa::BLOCK_PLAIN)
    let jt = s.f.new_block(ssa::BLOCK_PLAIN)
    let t = types::types[types::TUINTPTR]
    idx = s.conv(nil, idx, idx.type, t)
    if not pre_checked {
        let width = s.uintptr_constant(imm_limit)
        let cmp = s.new_value2(s.ssa_op(ir::OLT, t), types::types[types::TBOOL], idx, width)
        let bb = s.end_block()
        bb.kind = ssa::BLOCK_IF
        bb.set_control(cmp)
        bb.add_edge_to(jt)
        bb.add_edge_to(b_panic)
        bb.likely = ssa::BRANCH_LIKELY
        s.start_block(b_panic)
        s.rtcall(ir::syms.panic_simd_imm, false, nil)
    }
    if s.cur_block != nil {
        let bb_inner = s.end_block()
        bb_inner.add_edge_to(jt)
    }
    s.start_block(jt)
    jt.kind = ssa::BLOCK_PLAIN
    jt.pos = intrinsic_call.pos()
    branch_table_n_inner(s, idx, 0, imm_limit, gen_op, b_end)
    s.start_block(b_end)
    let ret = s.variable(intrinsic_call, intrinsic_call.type())
    return ret
}

//x:linkname branch_table_n_inner cmd/compile/internal/ssagen.branchTableNInner
function branch_table_n_inner(s: &State_inner, idx: &ssa::Value, low_inclusive: uint64, len_inner: uint64, gen_op: (&State_inner, integer) -> unit, b_end: &ssa::Block) {
    let t = types::types[types::TUINTPTR]
    if len_inner == 0 {
        panic("empty branch table")
    }
    if len_inner == 1 {
        gen_op(s, (((low_inclusive + len_inner) - 1) as integer))
        if s.cur_block != nil {
            if s.cur_block.kind != ssa::BLOCK_EXIT {
                s.cur_block.add_edge_to(b_end)
            }
            s.end_block()
        }
        return
    }
    s.cur_block.kind = ssa::BLOCK_IF
    let cmp = s.new_value2(s.ssa_op(ir::OLT, t), types::types[types::TBOOL], idx, s.uintptr_constant(low_inclusive + (len_inner / 2)))
    let bb = s.end_block()
    bb.kind = ssa::BLOCK_IF
    bb.set_control(cmp)
    let b_match = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_next = s.f.new_block(ssa::BLOCK_PLAIN)
    bb.add_edge_to(b_match)
    bb.add_edge_to(b_next)
    s.start_block(b_match)
    branch_table_n_inner(s, idx, low_inclusive, len_inner / 2, gen_op, b_end)
    s.start_block(b_next)
    branch_table_n_inner(s, idx, low_inclusive + (len_inner / 2), len_inner - (len_inner / 2), gen_op, b_end)
}

//x:linkname imm_jump_table_n cmd/compile/internal/ssagen.immJumpTableN
// immJumpTableN emits a jump table to one of a number of indexed cases, from zero to n-1.
// an index of n or larger will panic
function imm_jump_table_n(s: &State_inner, mutable idx: &ssa::Value, intrinsic_call: &ir::CallExpr, imm_limit: uint64, gen_op: (&State_inner, integer) -> unit) -> &ssa::Value {
    if not idx.type.is_kind(types::TUINT8) and not idx.type.is_kind(types::TUINT64) {
        s.fatalf("immJumpTable expects uint8 or uint64 value, saw %v instead, val=%s", idx.type.string(), idx.long_string())
    }
    if (base::flag.n != 0) or not arch.link_arch.arch.can_jump_table or base::ctxt.retpoline {
        return branch_table_n(s, idx, intrinsic_call, gen_op, imm_limit, false)
    }
    let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_panic = s.f.new_block(ssa::BLOCK_PLAIN)
    let jt = s.f.new_block(ssa::BLOCK_JUMP_TABLE)
    let t = types::types[types::TUINTPTR]
    idx = s.conv(nil, idx, idx.type, t)
    let width = s.uintptr_constant(imm_limit)
    let cmp = s.new_value2(s.ssa_op(ir::OLT, t), types::types[types::TBOOL], idx, width)
    let bb = s.end_block()
    bb.kind = ssa::BLOCK_IF
    bb.set_control(cmp)
    bb.add_edge_to(jt)
    bb.add_edge_to(b_panic)
    bb.likely = ssa::BRANCH_LIKELY
    s.start_block(b_panic)
    s.rtcall(ir::syms.panic_simd_imm, false, nil)
    s.end_block()
    s.start_block(jt)
    jt.kind = ssa::BLOCK_JUMP_TABLE
    jt.pos = intrinsic_call.pos()
    if base::flag.cfg.spectre_index {
        idx = s.new_value2(ssa::OP_SPECTRE_SLICE_INDEX, t, idx, s.uintptr_constant(imm_limit - 1))
    }
    jt.set_control(idx)
    let targets = [&ssa::Block]::with_length_and_capacity(imm_limit, imm_limit)
    for i in 0..<imm_limit {
        let t_inner = s.f.new_block(ssa::BLOCK_PLAIN)
        targets[i] = t_inner
        jt.add_edge_to(t_inner)
    }
    s.end_block()
    for (i_inner, t_inner_2) in targets {
        s.start_block(t_inner_2)
        gen_op(s, i_inner)
        if t_inner_2.kind != ssa::BLOCK_EXIT {
            t_inner_2.add_edge_to(b_end)
        }
        s.end_block()
    }
    s.start_block(b_end)
    let ret = s.variable(intrinsic_call, intrinsic_call.type())
    return ret
}

//x:linkname op_len1_imm8 cmd/compile/internal/ssagen.opLen1Imm8
function op_len1_imm8(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64) {
            return s.new_value1_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0])
        }
        return imm_jump_table(s, args[1], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value1_i(op, t, (((idx << offset) as int8) as int64), args[0])
        })
    }
}

//x:linkname op_len2_imm8 cmd/compile/internal/ssagen.opLen2Imm8
function op_len2_imm8(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64) {
            return s.new_value2_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0], args[2])
        }
        return imm_jump_table(s, args[1], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value2_i(op, t, (((idx << offset) as int8) as int64), args[0], args[2])
        })
    }
}

//x:linkname op_len3_imm8 cmd/compile/internal/ssagen.opLen3Imm8
function op_len3_imm8(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64) {
            return s.new_value3_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0], args[2], args[3])
        }
        return imm_jump_table(s, args[1], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value3_i(op, t, (((idx << offset) as int8) as int64), args[0], args[2], args[3])
        })
    }
}

//x:linkname op_len2_imm8_2_i cmd/compile/internal/ssagen.opLen2Imm8_2I
function op_len2_imm8_2_i(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[2].op == ssa::OP_CONST8) or (args[2].op == ssa::OP_CONST64) {
            return s.new_value2_i(op, t, (((args[2].aux_int << (offset as int64)) as int8) as int64), args[0], args[1])
        }
        return imm_jump_table(s, args[2], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value2_i(op, t, (((idx << offset) as int8) as int64), args[0], args[1])
        })
    }
}

//x:linkname op_len2_imm8_ii cmd/compile/internal/ssagen.opLen2Imm8_II
// Two immediates instead of just 1.  Offset is ignored, so it is a _ parameter instead.
function op_len2_imm8_ii(op: ssa::Op, t: &types::Type, _: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if ((args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64)) and ((args[2].op == ssa::OP_CONST8) or (args[2].op == ssa::OP_CONST64)) and ((args[1].aux_int & ~3) == 0) and ((args[2].aux_int & ~3) == 0) {
            let (i1, i2) = (args[1].aux_int, args[2].aux_int)
            return s.new_value2_i(op, t, (((i1 + (i2 << 4)) as int8) as int64), args[0], args[3])
        }
        let four = s.const_int64(types::types[types::TUINT8], 4)
        let shifted = s.new_value2(ssa::OP_LSH8X8, types::types[types::TUINT8], args[2], four)
        let combined = s.new_value2(ssa::OP_ADD8, types::types[types::TUINT8], args[1], shifted)
        return imm_jump_table(s, combined, n, function(s_new: &State_inner, idx: integer) {
            if (idx & ~(3 + (3 << 4))) == 0 {
                s.vars[n] = s_new.new_value2_i(op, t, ((idx as int8) as int64), args[0], args[3])
            } else {
                s_new.rtcall(ir::syms.panic_simd_imm, false, nil)
            }
        })
    }
}

//x:linkname op_len2_imm8_sha1_rnds4 cmd/compile/internal/ssagen.opLen2Imm8_SHA1RNDS4
// The assembler requires the imm value of a SHA1RNDS4 instruction to be one of 0,1,2,3...
function op_len2_imm8_sha1_rnds4(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64) {
            return s.new_value2_i(op, t, ((((args[1].aux_int << (offset as int64)) & 0b11) as int8) as int64), args[0], args[2])
        }
        return imm_jump_table(s, args[1], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value2_i(op, t, (((idx << offset) as int8) as int64) & 0b11, args[0], args[2])
        })
    }
}

//x:linkname op_len1_imm cmd/compile/internal/ssagen.opLen1Imm
function op_len1_imm(op: ssa::Op, t: &types::Type, offset: integer, imm_max: uint64) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if ((args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64)) and ((args[1].aux_int as uint64) <= imm_max) {
            return s.new_value1_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0])
        }
        return imm_jump_table_n(s, args[1], n, imm_max + 1, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value1_i(op, t, (((idx << offset) as int8) as int64), args[0])
        })
    }
}

//x:linkname op_len2_imm cmd/compile/internal/ssagen.opLen2Imm
function op_len2_imm(op: ssa::Op, t: &types::Type, offset: integer, imm_max: uint64) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if ((args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64)) and ((args[1].aux_int as uint64) <= imm_max) {
            return s.new_value2_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0], args[2])
        }
        return imm_jump_table_n(s, args[1], n, imm_max + 1, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value2_i(op, t, (((idx << offset) as int8) as int64), args[0], args[2])
        })
    }
}

//x:linkname op_len3_imm cmd/compile/internal/ssagen.opLen3Imm
function op_len3_imm(op: ssa::Op, t: &types::Type, offset: integer, imm_max: uint64) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if ((args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64)) and ((args[1].aux_int as uint64) <= imm_max) {
            return s.new_value3_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0], args[2], args[3])
        }
        return imm_jump_table_n(s, args[1], n, imm_max + 1, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value3_i(op, t, (((idx << offset) as int8) as int64), args[0], args[2], args[3])
        })
    }
}

//x:linkname op_len2_imm_2_i cmd/compile/internal/ssagen.opLen2Imm_2I
function op_len2_imm_2_i(op: ssa::Op, t: &types::Type, offset: integer, imm_max: uint64) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if ((args[2].op == ssa::OP_CONST8) or (args[2].op == ssa::OP_CONST64)) and ((args[2].aux_int as uint64) <= imm_max) {
            return s.new_value2_i(op, t, (((args[2].aux_int << (offset as int64)) as int8) as int64), args[0], args[1])
        }
        return imm_jump_table_n(s, args[2], n, imm_max + 1, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value2_i(op, t, (((idx << offset) as int8) as int64), args[0], args[1])
        })
    }
}

//x:linkname op_len3_imm8_2_i cmd/compile/internal/ssagen.opLen3Imm8_2I
function op_len3_imm8_2_i(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[2].op == ssa::OP_CONST8) or (args[2].op == ssa::OP_CONST64) {
            return s.new_value3_i(op, t, (((args[2].aux_int << (offset as int64)) as int8) as int64), args[0], args[1], args[3])
        }
        return imm_jump_table(s, args[2], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value3_i(op, t, (((idx << offset) as int8) as int64), args[0], args[1], args[3])
        })
    }
}

//x:linkname op_len4_imm8 cmd/compile/internal/ssagen.opLen4Imm8
function op_len4_imm8(op: ssa::Op, t: &types::Type, offset: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        if (args[1].op == ssa::OP_CONST8) or (args[1].op == ssa::OP_CONST64) {
            return s.new_value4_i(op, t, (((args[1].aux_int << (offset as int64)) as int8) as int64), args[0], args[2], args[3], args[4])
        }
        return imm_jump_table(s, args[1], n, function(s_new: &State_inner, idx: integer) {
            s.vars[n] = s_new.new_value4_i(op, t, (((idx << offset) as int8) as int64), args[0], args[2], args[3], args[4])
        })
    }
}

//x:linkname simd_broadcast cmd/compile/internal/ssagen.simdBroadcast
function simd_broadcast(op: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value2(op, n.type(), args[0], s.mem())
    }
}

//x:linkname simd_load cmd/compile/internal/ssagen.simdLoad
function simd_load() -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value2(ssa::OP_LOAD, n.type(), args[0], s.mem())
    }
}

//x:linkname simd_store cmd/compile/internal/ssagen.simdStore
function simd_store() -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        s.store(args[0].type, args[1], args[0])
        return nil
    }
}

//x:linkname cvt_v_to_mask_opcodes cmd/compile/internal/ssagen.cvtVToMaskOpcodes
let cvt_v_to_mask_opcodes: {integer: {integer: ssa::Op}} = {
    8: { 16: ssa::OP_CVT16TO_MASK8X16, 32: ssa::OP_CVT32TO_MASK8X32, 64: ssa::OP_CVT64TO_MASK8X64 },
    16: { 8: ssa::OP_CVT8TO_MASK16X8, 16: ssa::OP_CVT16TO_MASK16X16, 32: ssa::OP_CVT32TO_MASK16X32 },
    32: { 4: ssa::OP_CVT8TO_MASK32X4, 8: ssa::OP_CVT8TO_MASK32X8, 16: ssa::OP_CVT16TO_MASK32X16 },
    64: { 2: ssa::OP_CVT8TO_MASK64X2, 4: ssa::OP_CVT8TO_MASK64X4, 8: ssa::OP_CVT8TO_MASK64X8 },
}

//x:linkname cvt_mask_to_v_opcodes cmd/compile/internal/ssagen.cvtMaskToVOpcodes
let cvt_mask_to_v_opcodes: {integer: {integer: ssa::Op}} = {
    8: { 16: ssa::OP_CVT_MASK8X16TO16, 32: ssa::OP_CVT_MASK8X32TO32, 64: ssa::OP_CVT_MASK8X64TO64 },
    16: { 8: ssa::OP_CVT_MASK16X8TO8, 16: ssa::OP_CVT_MASK16X16TO16, 32: ssa::OP_CVT_MASK16X32TO32 },
    32: { 4: ssa::OP_CVT_MASK32X4TO8, 8: ssa::OP_CVT_MASK32X8TO8, 16: ssa::OP_CVT_MASK32X16TO16 },
    64: { 2: ssa::OP_CVT_MASK64X2TO8, 4: ssa::OP_CVT_MASK64X4TO8, 8: ssa::OP_CVT_MASK64X8TO8 },
}

//x:linkname simd_cvt_v_to_mask cmd/compile/internal/ssagen.simdCvtVToMask
function simd_cvt_v_to_mask(elem_bits: integer, lanes: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        let op = cvt_v_to_mask_opcodes[elem_bits][lanes]
        if op == 0 {
            panic(fmt::sprintf("Unknown mask shape: Mask%dx%d", elem_bits, lanes))
        }
        return s.new_value1(op, types::type_mask, args[0])
    }
}

//x:linkname simd_cvt_mask_to_v cmd/compile/internal/ssagen.simdCvtMaskToV
function simd_cvt_mask_to_v(elem_bits: integer, lanes: integer) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        let op = cvt_mask_to_v_opcodes[elem_bits][lanes]
        if op == 0 {
            panic(fmt::sprintf("Unknown mask shape: Mask%dx%d", elem_bits, lanes))
        }
        return s.new_value1(op, n.type(), args[0])
    }
}

//x:linkname simd_masked_load cmd/compile/internal/ssagen.simdMaskedLoad
function simd_masked_load(op: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        return s.new_value3(op, n.type(), args[0], args[1], s.mem())
    }
}

//x:linkname simd_masked_store cmd/compile/internal/ssagen.simdMaskedStore
function simd_masked_store(op: ssa::Op) -> (s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
    return function(s: &State_inner, n: &ir::CallExpr, args: [&ssa::Value]) -> &ssa::Value {
        s.vars[mem_var] = s.new_value4_a(op, types::type_mem, args[0].type, args[1], args[2], args[0], s.mem())
        return nil
    }
}

//x:linkname find_intrinsic cmd/compile/internal/ssagen.findIntrinsic
// findIntrinsic returns a function which builds the SSA equivalent of the
// function identified by the symbol sym.  If sym is not an intrinsic call, returns nil.
function find_intrinsic(sym: &types::Sym) -> IntrinsicBuilder {
    if (sym == nil) or (sym.pkg == nil) {
        return nil
    }
    let mutable pkg = sym.pkg.path
    if sym.pkg == ir::pkgs.runtime {
        pkg = "runtime"
    }
    if base::flag.race and (pkg == "sync/atomic") {
        return nil
    }
    if arch.soft_float and (pkg == "math") {
        return nil
    }
    let fn = sym.name
    if ssa::intrinsics_disable {
        if ((pkg == "internal/runtime/sys") and ((fn == "GetCallerPC") or (fn == "GetCallerSP") or (fn == "GetClosurePtr"))) or (pkg == SIMD_PACKAGE) {
        } else {
            return nil
        }
    }
    return intrinsics.lookup(arch.link_arch.arch, pkg, fn)
}

//x:linkname is_intrinsic_call cmd/compile/internal/ssagen.IsIntrinsicCall
export function is_intrinsic_call(n: &ir::CallExpr) -> boolean {
    if n == nil {
        return false
    }
    let (name, ok) = try_as<&ir::Name>(n.fun)
    if not ok {
        if n.fun.op() == ir::OMETHEXPR {
            {
                let meth = ir::method_expr_name(n.fun)
                if meth != nil {
                    {
                        let fn = meth.func
                        if fn != nil {
                            return is_intrinsic_sym(fn.sym())
                        }
                    }
                }
            }
        }
        return false
    }
    return is_intrinsic_sym(name.sym())
}

//x:linkname is_intrinsic_sym cmd/compile/internal/ssagen.IsIntrinsicSym
export function is_intrinsic_sym(sym: &types::Sym) -> boolean {
    return find_intrinsic(sym) != nil
}

//x:linkname gen_intrinsic_body cmd/compile/internal/ssagen.GenIntrinsicBody
// GenIntrinsicBody generates the function body for a bodyless intrinsic.
// This is used when the intrinsic is used in a non-call context, e.g.
// as a function pointer, or (for a method) being referenced from the type
// descriptor.
//
// The compiler already recognizes a call to fn as an intrinsic and can
// directly generate code for it. So we just fill in the body with a call
// to fn.
export function gen_intrinsic_body(fn: &ir::Func) {
    if ir::cur_func != nil {
        base::fatalf_at(fn.pos(), "enqueueFunc %v inside %v", fn, ir::cur_func)
    }
    if base::flag.lower_r != 0 {
        fmt::println("generate intrinsic for", ir::func_name(fn))
    }
    let pos = fn.pos()
    let ft = fn.type()
    let mutable ret: ir::Node = nil
    let call = ir::new_call_expr(pos, ir::OCALLFUNC, fn.nname, nil)
    call.args = ir::recv_param_names(ft)
    call.is_ddd = ft.is_variadic()
    typecheck::exprs(call.args)
    call.set_typecheck(1)
    call.set_walked(true)
    ret = call
    if ft.num_results() > 0 {
        if ft.num_results() == 1 {
            call.set_type(ft.result(0).type)
        } else {
            call.set_type(ft.results_tuple())
        }
        let n = ir::new_return_stmt(base::pos, nil)
        n.results = [ir::Node] { call }
        ret = n
    }
    fn.body.append(ret)
    if base::flag.lower_r != 0 {
        ir::dump_list("generate intrinsic body", fn.body)
    }
    ir::cur_func = fn
    typecheck::stmts(fn.body)
    ir::cur_func = nil
}
