// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/ssagen/ssa.x
module ssagen

import bufio
import bytes
import cmp
import fmt
import x.constant
import html
import internal.buildcfg
import internal.goexperiment
import internal.runtime.gc
import os
import path.filepath
import slices
import strings
import cmd.compile.internal.abi
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.liveness
import cmd.compile.internal.objw
import cmd.compile.internal.reflectdata
import cmd.compile.internal.rttype
import cmd.compile.internal.ssa
import cmd.compile.internal.staticdata
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src
import cmd.internal.sys
import internal.abi as rtabi

let mutable ssa_config: &ssa::Config

let mutable ssa_caches: [ssa::Cache]

let mutable ssa_dump: string

let mutable ssa_dir: string

let mutable ssa_dump_stdout: boolean

let mutable ssa_dump_cfg: string

const SSA_DUMP_FILE = "ssa.html"

// ssa_dump_inlined holds all inlined functions when ssaDump contains a function name.
let mutable ssa_dump_inlined: [&ir::Func]

// Maximum size we will aggregate heap allocations of scalar locals.
// Almost certainly can't hurt to be as big as the tiny allocator.
// Might help to be a bit bigger.
const MAX_AGGREGATED_HEAP_ALLOCATION = 16

export function dump_inline(fn: &ir::Func) {
    if ssa_dump != "" and ssa_dump == ir::func_name(fn) {
        ssa_dump_inlined = ssa_dump_inlined.appending(fn)
    }
}

export function init_env() {
    ssa_dump = os::getenv("GOSSAFUNC")
    ssa_dir = os::getenv("GOSSADIR")
    if ssa_dump != "" {
        if strings::has_suffix(ssa_dump, "+") {
            ssa_dump = ssa_dump[..<ssa_dump.length() - 1]
            ssa_dump_stdout = true
        }
        let spl = strings::split(ssa_dump, ":")
        if spl.length() > 1 {
            ssa_dump = spl[0]
            ssa_dump_cfg = spl[1]
        }
    }
}

export function init_config() {
    let types_ = ssa::new_types()
    if arch.soft_float {
        softfloat_init()
    }
    _ = types::new_ptr(types::types[types::TINTER])
    _ = types::new_ptr(types::new_ptr(types::types[types::TSTRING]))
    _ = types::new_ptr(types::new_slice(types::types[types::TINTER]))
    _ = types::new_ptr(types::new_ptr(types::byte_type))
    _ = types::new_ptr(types::new_slice(types::byte_type))
    _ = types::new_ptr(types::new_slice(types::types[types::TSTRING]))
    _ = types::new_ptr(types::new_ptr(types::new_ptr(types::types[types::TUINT8])))
    _ = types::new_ptr(types::types[types::TINT16])
    _ = types::new_ptr(types::types[types::TINT64])
    _ = types::new_ptr(types::error_type)
    _ = types::new_ptr(reflectdata::map_type())
    _ = types::new_ptr(deferstruct())
    types::new_ptr_cache_enabled = false
    ssa_config = ssa::new_config(base::ctxt.arch.arch.name, *types_, base::ctxt, base::flag.n == 0, arch.soft_float)
    ssa_config.race = base::flag.race
    ssa_caches = ([ssa::Cache])::with_length(base::flag.lower_c)
    ir::syms.assert_e2_i = typecheck::lookup_runtime_func("assertE2I")
    ir::syms.assert_e2_i2 = typecheck::lookup_runtime_func("assertE2I2")
    ir::syms.cx_check_memmove = typecheck::lookup_runtime_func("cxCheckMemmove")
    ir::syms.cx_check_ptr_write = typecheck::lookup_runtime_func("cxCheckPtrWrite")
    ir::syms.check_ptr_alignment = typecheck::lookup_runtime_func("checkptrAlignment")
    ir::syms.deferproc = typecheck::lookup_runtime_func("deferproc")
    ir::syms.deferprocat = typecheck::lookup_runtime_func("deferprocat")
    ir::syms.deferproc_stack = typecheck::lookup_runtime_func("deferprocStack")
    ir::syms.deferreturn = typecheck::lookup_runtime_func("deferreturn")
    ir::syms.duffcopy = typecheck::lookup_runtime_func("duffcopy")
    ir::syms.duffzero = typecheck::lookup_runtime_func("duffzero")
    ir::syms.gc_write_barrier[0] = typecheck::lookup_runtime_func("gcWriteBarrier1")
    ir::syms.gc_write_barrier[1] = typecheck::lookup_runtime_func("gcWriteBarrier2")
    ir::syms.gc_write_barrier[2] = typecheck::lookup_runtime_func("gcWriteBarrier3")
    ir::syms.gc_write_barrier[3] = typecheck::lookup_runtime_func("gcWriteBarrier4")
    ir::syms.gc_write_barrier[4] = typecheck::lookup_runtime_func("gcWriteBarrier5")
    ir::syms.gc_write_barrier[5] = typecheck::lookup_runtime_func("gcWriteBarrier6")
    ir::syms.gc_write_barrier[6] = typecheck::lookup_runtime_func("gcWriteBarrier7")
    ir::syms.gc_write_barrier[7] = typecheck::lookup_runtime_func("gcWriteBarrier8")
    ir::syms.goschedguarded = typecheck::lookup_runtime_func("goschedguarded")
    ir::syms.growslice = typecheck::lookup_runtime_func("growslice")
    ir::syms.growslice_buf = typecheck::lookup_runtime_func("growsliceBuf")
    ir::syms.growslice_buf_no_alias = typecheck::lookup_runtime_func("growsliceBufNoAlias")
    ir::syms.growslice_no_alias = typecheck::lookup_runtime_func("growsliceNoAlias")
    ir::syms.move_slice = typecheck::lookup_runtime_func("moveSlice")
    ir::syms.move_slice_no_scan = typecheck::lookup_runtime_func("moveSliceNoScan")
    ir::syms.move_slice_no_cap = typecheck::lookup_runtime_func("moveSliceNoCap")
    ir::syms.move_slice_no_cap_no_scan = typecheck::lookup_runtime_func("moveSliceNoCapNoScan")
    ir::syms.interface_switch = typecheck::lookup_runtime_func("interfaceSwitch")
    {
        let mutable i = 1
        while i < ir::syms.malloc_gc_small_no_scan.length() {
            ir::syms.malloc_gc_small_no_scan[i] = typecheck::lookup_runtime_func(fmt::sprintf("mallocgcSmallNoScanSC%d", i))
            i += 1
        }
    }
    {
        let mutable i = 1
        while i < ir::syms.malloc_gc_small_scan_no_header.length() {
            ir::syms.malloc_gc_small_scan_no_header[i] = typecheck::lookup_runtime_func(fmt::sprintf("mallocgcSmallScanNoHeaderSC%d", i))
            i += 1
        }
    }
    ir::syms.malloc_gc_tiny = typecheck::lookup_runtime_func("mallocgcTinySC2")
    ir::syms.malloc_gc = typecheck::lookup_runtime_func("mallocgc")
    ir::syms.memmove = typecheck::lookup_runtime_func("memmove")
    ir::syms.memequal = typecheck::lookup_runtime_func("memequal")
    ir::syms.msanread = typecheck::lookup_runtime_func("msanread")
    ir::syms.msanwrite = typecheck::lookup_runtime_func("msanwrite")
    ir::syms.msanmove = typecheck::lookup_runtime_func("msanmove")
    ir::syms.asanread = typecheck::lookup_runtime_func("asanread")
    ir::syms.asanwrite = typecheck::lookup_runtime_func("asanwrite")
    ir::syms.newobject = typecheck::lookup_runtime_func("newobject")
    ir::syms.newproc = typecheck::lookup_runtime_func("newproc")
    ir::syms.panic_bounds = typecheck::lookup_runtime_func("panicBounds")
    ir::syms.panic_extend = typecheck::lookup_runtime_func("panicExtend")
    ir::syms.panicdivide = typecheck::lookup_runtime_func("panicdivide")
    ir::syms.panicdottype_e = typecheck::lookup_runtime_func("panicdottypeE")
    ir::syms.panicdottype_i = typecheck::lookup_runtime_func("panicdottypeI")
    ir::syms.panicnildottype = typecheck::lookup_runtime_func("panicnildottype")
    ir::syms.panicoverflow = typecheck::lookup_runtime_func("panicoverflow")
    ir::syms.panicshift = typecheck::lookup_runtime_func("panicshift")
    ir::syms.panic_simd_imm = typecheck::lookup_runtime_func("panicSimdImm")
    ir::syms.racefuncenter = typecheck::lookup_runtime_func("racefuncenter")
    ir::syms.racefuncexit = typecheck::lookup_runtime_func("racefuncexit")
    ir::syms.raceread = typecheck::lookup_runtime_func("raceread")
    ir::syms.racereadrange = typecheck::lookup_runtime_func("racereadrange")
    ir::syms.racewrite = typecheck::lookup_runtime_func("racewrite")
    ir::syms.racewriterange = typecheck::lookup_runtime_func("racewriterange")
    ir::syms.type_assert = typecheck::lookup_runtime_func("typeAssert")
    ir::syms.wb_zero = typecheck::lookup_runtime_func("wbZero")
    ir::syms.wb_move = typecheck::lookup_runtime_func("wbMove")
    ir::syms.x86_has_avx = typecheck::lookup_runtime_var("x86HasAVX")
    ir::syms.x86_has_fma = typecheck::lookup_runtime_var("x86HasFMA")
    ir::syms.x86_has_popcnt = typecheck::lookup_runtime_var("x86HasPOPCNT")
    ir::syms.x86_has_sse41 = typecheck::lookup_runtime_var("x86HasSSE41")
    ir::syms.arm_has_vf_pv4 = typecheck::lookup_runtime_var("armHasVFPv4")
    ir::syms.arm64_has_atomics = typecheck::lookup_runtime_var("arm64HasATOMICS")
    ir::syms.loong64_has_lamcas = typecheck::lookup_runtime_var("loong64HasLAMCAS")
    ir::syms.loong64_has_lam_bh = typecheck::lookup_runtime_var("loong64HasLAM_BH")
    ir::syms.loong64_has_dbar_hints = typecheck::lookup_runtime_var("loong64HasDBAR_HINTS")
    ir::syms.loong64_has_lsx = typecheck::lookup_runtime_var("loong64HasLSX")
    ir::syms.riscv64_has_zbb = typecheck::lookup_runtime_var("riscv64HasZbb")
    ir::syms.staticuint64s = typecheck::lookup_runtime_var("staticuint64s")
    ir::syms.typedmemmove = typecheck::lookup_runtime_func("typedmemmove")
    ir::syms.udiv = typecheck::lookup_runtime_var("udiv")
    ir::syms.write_barrier = typecheck::lookup_runtime_var("writeBarrier")
    ir::syms.zerobase = typecheck::lookup_runtime_var("zerobase")
    ir::syms.zero_val = typecheck::lookup_runtime_var("zeroVal")
    if arch.link_arch.arch.family == sys::WASM {
        bounds_check_func[ssa::BOUNDS_INDEX] = typecheck::lookup_runtime_func("goPanicIndex")
        bounds_check_func[ssa::BOUNDS_INDEX_U] = typecheck::lookup_runtime_func("goPanicIndexU")
        bounds_check_func[ssa::BOUNDS_SLICE_ALEN] = typecheck::lookup_runtime_func("goPanicSliceAlen")
        bounds_check_func[ssa::BOUNDS_SLICE_ALEN_U] = typecheck::lookup_runtime_func("goPanicSliceAlenU")
        bounds_check_func[ssa::BOUNDS_SLICE_ACAP] = typecheck::lookup_runtime_func("goPanicSliceAcap")
        bounds_check_func[ssa::BOUNDS_SLICE_ACAP_U] = typecheck::lookup_runtime_func("goPanicSliceAcapU")
        bounds_check_func[ssa::BOUNDS_SLICE_B] = typecheck::lookup_runtime_func("goPanicSliceB")
        bounds_check_func[ssa::BOUNDS_SLICE_BU] = typecheck::lookup_runtime_func("goPanicSliceBU")
        bounds_check_func[ssa::BOUNDS_SLICE3_ALEN] = typecheck::lookup_runtime_func("goPanicSlice3Alen")
        bounds_check_func[ssa::BOUNDS_SLICE3_ALEN_U] = typecheck::lookup_runtime_func("goPanicSlice3AlenU")
        bounds_check_func[ssa::BOUNDS_SLICE3_ACAP] = typecheck::lookup_runtime_func("goPanicSlice3Acap")
        bounds_check_func[ssa::BOUNDS_SLICE3_ACAP_U] = typecheck::lookup_runtime_func("goPanicSlice3AcapU")
        bounds_check_func[ssa::BOUNDS_SLICE3_B] = typecheck::lookup_runtime_func("goPanicSlice3B")
        bounds_check_func[ssa::BOUNDS_SLICE3_BU] = typecheck::lookup_runtime_func("goPanicSlice3BU")
        bounds_check_func[ssa::BOUNDS_SLICE3_C] = typecheck::lookup_runtime_func("goPanicSlice3C")
        bounds_check_func[ssa::BOUNDS_SLICE3_CU] = typecheck::lookup_runtime_func("goPanicSlice3CU")
        bounds_check_func[ssa::BOUNDS_CONVERT] = typecheck::lookup_runtime_func("goPanicSliceConvert")
    }
    ir::syms.wasm_div = typecheck::lookup_runtime_var("wasmDiv")
    ir::syms.wasm_trunc_s = typecheck::lookup_runtime_var("wasmTruncS")
    ir::syms.wasm_trunc_u = typecheck::lookup_runtime_var("wasmTruncU")
    ir::syms.sig_panic = typecheck::lookup_runtime_func("sigpanic")
}

export function init_tables() {
    init_intrinsics(nil)
}

// abi_for_bodyless_func_stack_map returns the ABI for a bodyless function's stack map.
// This is not necessarily the ABI used to call it.
// Currently (1.17 dev) such a stack map is always ABI0;
// any ABI wrapper that is present is nosplit, hence a precise
// stack map is not needed there (the parameters survive only long
// enough to call the wrapped assembly function).
export function abi_for_bodyless_func_stack_map(fn: &ir::Func) -> &abi::ABIConfig {
    return ssa_config.abi0
}

// abi_for_func implements ABI policy for a function.
// Passing a nil function returns the default ABI based on experiment configuration.
function abi_for_func(fn: &ir::Func, abi0: &abi::ABIConfig, abi1: &abi::ABIConfig) -> &abi::ABIConfig {
    if buildcfg::experiment.flags.regabi_args {
        if fn == nil {
            return abi1
        }
        when fn.abi is {
            obj::ABI0 => {
                return abi0
            }
            obj::ABI_INTERNAL => {
                return abi1
            }
        }
        base::fatalf("function %v has unknown ABI %v", fn, fn.abi)
        panic("not reachable")
    }
    let mutable a = abi0
    if fn != nil {
        if fn.pragma & ir::REGISTER_PARAMS != 0 {
            a = abi1
        }
    }
    return a
}

// State.emit_open_defer_info emits FUNCDATA information about the defers in a function
// that is using open-coded defers.  This funcdata is used to determine the active
// defers in a function and execute those defers during panic processing.
// The funcdata is all encoded in varints (since values will almost always be less than
// 128, but stack offsets could potentially be up to 2Gbyte). All "locations" (offsets)
// for stack variables are specified as the number of bytes below varp (pointer to the
// top of the local variables) for their starting address. The format is:
// - Offset of the deferBits variable
// - Offset of the first closure slot (the rest are laid out consecutively).
function (mutable s: &State_inner).emit_open_defer_info() {
    let first_offset = s.open_defers[0].closure_node.frame_offset()
    for (i, r) in s.open_defers {
        let have = r.closure_node.frame_offset()
        let want = first_offset + (i as int64) * (types::ptr_size as int64)
        if have != want {
            base::fatalf_at(s.curfn.pos(), "unexpected frame offset for open-coded defer slot #%v: have %v, want %v", i, have, want)
        }
    }
    let mutable x = base::ctxt.lookup(s.curfn.l_sym.name + ".opendefer")
    x.attribute.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    x.align = 1
    s.curfn.l_sym.func().open_coded_defer_info = x
    let mutable off = 0
    off = objw::uvarint(x, off, (-s.defer_bits_temp.frame_offset()) as uint64)
    off = objw::uvarint(x, off, (-first_offset) as uint64)
}

// buildssa builds an SSA function for fn.
// worker indicates which of the backend workers is doing the processing.
function buildssa(mutable fn: &ir::Func, worker: integer, is_pgo_hot: boolean) -> &ssa::Func {
    let name = ir::func_name(fn)
    let mutable abi_self = abi_for_func(fn, ssa_config.abi0, ssa_config.abi1)
    let mutable printssa = false
    if strings::contains(ssa_dump, name) {
        let mutable name_opt_abi = name
        {
            let l = ssa_dump.length()
            if l > 1 and ssa_dump[l - 2] == ',' {
                name_opt_abi = ssa::func_name_abi(name, abi_self.which())
            } else if strings::has_suffix(ssa_dump, ">") {
                let l = ssa_dump.length()
                if l >= 3 and ssa_dump[l - 3] == '<' {
                    name_opt_abi = ssa::func_name_abi(name, abi_self.which())
                    ssa_dump = ssa_dump[..<l - 3] + "," + ssa_dump[l - 2..<l - 1]
                }
            }
        }
        let pkg_dot_name = base::ctxt.pkgpath + "." + name_opt_abi
        printssa = name_opt_abi == ssa_dump or pkg_dot_name == ssa_dump or (strings::has_suffix(pkg_dot_name, ssa_dump) and strings::has_suffix(pkg_dot_name, "/" + ssa_dump))
    }
    let mutable ast_buf: &bytes::Buffer = nil
    if printssa {
        ast_buf = &bytes::Buffer {}
        ir::f_dump_list(ast_buf, "buildssa-body", fn.body)
        if ssa_dump_stdout {
            fmt::println("generating SSA for", name)
            fmt::print(ast_buf.string())
        }
    }
    let mutable s = State_inner {}
    s.push_line(fn.pos())
    defer s.pop_line()
    s.hasdefer = fn.has_defer()
    if fn.pragma & ir::CX_UNSAFE_ARGS != 0 {
        s.cx_unsafe_args = true
    }
    s.check_ptr_enabled = ir::should_check_ptr(fn, 1)
    if base::flag.cfg.instrumenting and fn.pragma & ir::NORACE == 0 and not fn.linksym().attribute.abi_wrapper() {
        if not base::flag.race or not objabi::lookup_pkg_special(fn.sym().pkg.path).no_race_func {
            s.instrument_memory = true
            if base::flag.race {
                s.instrument_enter_exit = true
            }
        }
    }
    let mutable fe = Ssafn { curfn: fn, log_field: printssa and ssa_dump_stdout }
    s.curfn = fn
    let mutable cache = &ssa_caches[worker]
    cache.reset()
    s.f = ssa_config.new_func(&fe, cache)
    s.config = ssa_config
    s.f.type = fn.type()
    s.f.name = name
    s.f.print_or_html_ssa = printssa
    if fn.pragma & ir::NOSPLIT != 0 {
        s.f.no_split = true
    }
    s.f.abi0 = ssa_config.abi0
    s.f.abi1 = ssa_config.abi1
    s.f.abi_default = abi_for_func(nil, ssa_config.abi0, ssa_config.abi1)
    s.f.abi_self = abi_self
    s.panics = ({FuncLine: &ssa::Block})::new()
    s.soft_float = s.config.soft_float
    s.f.entry = s.f.new_block(ssa::BLOCK_PLAIN)
    s.f.entry.pos = fn.pos()
    s.f.is_pgo_hot = is_pgo_hot
    if printssa {
        let mutable ssa_df = SSA_DUMP_FILE
        if ssa_dir != "" {
            ssa_df = filepath::join(ssa_dir, base::ctxt.pkgpath + "." + s.f.name_abi() + ".html")
            let ssa_d = filepath::dir(ssa_df)
            os::mkdir_all(ssa_d, 0o755)
        }
        s.f.html_writer = ssa::new_html_writer(ssa_df, s.f, ssa_dump_cfg)
        dump_sources_column(s.f.html_writer, fn)
        s.f.html_writer.write_ast("AST", ast_buf)
    }
    s.labels = ({string: &SsaLabel})::new()
    s.fwd_vars = ({ir::Node: &ssa::Value})::new()
    s.startmem = s.entry_new_value0(ssa::OP_INIT_MEM, types::type_mem)
    s.has_open_defers = base::flag.n == 0 and s.hasdefer and not s.curfn.open_coded_defer_disallowed()
    when {
        base::debug.no_open_defer != 0 => {
            s.has_open_defers = false
        }
        s.has_open_defers and (base::ctxt.flag_shared or base::ctxt.flag_dynlink) and base::ctxt.arch.arch.name == "386" => {
            s.has_open_defers = false
        }
    }
    if s.has_open_defers and s.instrument_enter_exit {
        s.has_open_defers = false
    }
    if s.has_open_defers {
        for f in s.curfn.type().results() {
            if not (assert_as<&ir::Name>(f.nname)).on_stack() {
                s.has_open_defers = false
                break
            }
        }
    }
    if s.has_open_defers and s.curfn.num_returns * s.curfn.num_defers > 15 {
        s.has_open_defers = false
    }
    s.sp = s.entry_new_value0(ssa::OP_SP, types::types[types::TUINTPTR])
    s.sb = s.entry_new_value0(ssa::OP_SB, types::types[types::TUINTPTR])
    s.start_block(s.f.entry)
    s.vars[mem_var] = s.startmem
    if s.has_open_defers {
        let mutable defer_bits_temp = typecheck::temp_at(src::no_x_pos, s.curfn, types::types[types::TUINT8])
        defer_bits_temp.set_addrtaken(true)
        s.defer_bits_temp = defer_bits_temp
        let start_defer_bits = s.entry_new_value0(ssa::OP_CONST8, types::types[types::TUINT8])
        s.vars[defer_bits_var] = start_defer_bits
        s.defer_bits_addr = s.addr(defer_bits_temp)
        s.store(types::types[types::TUINT8], s.defer_bits_addr, start_defer_bits)
        s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_LIVE, types::type_mem, defer_bits_temp, s.mem(), false)
    }
    let mutable params: &abi::ABIParamResultInfo = nil
    params = s.f.abi_self.abi_analyze(fn.type(), true)
    let mutable debug_info = ssa::FuncDebug {}
    for n in fn.dcl {
        if n.class == ir::PPARAMOUT and n.is_output_param_in_registers() {
            debug_info.reg_output_params = debug_info.reg_output_params.appending(n)
        }
    }
    fn.debug_info = &debug_info
    s.decladdrs = ({&ir::Name: &ssa::Value})::new()
    for n in fn.dcl {
        when n.class is {
            ir::PPARAM => {
                s.decladdrs[n] = s.entry_new_value2_a(ssa::OP_LOCAL_ADDR, types::new_ptr(n.type()), n, s.sp, s.startmem)
            }
            ir::PPARAMOUT => {
                s.decladdrs[n] = s.entry_new_value2_a(ssa::OP_LOCAL_ADDR, types::new_ptr(n.type()), n, s.sp, s.startmem)
            }
            ir::PAUTO => {
            }
            _ => {
                s.fatalf("local variable with class %v unimplemented", n.class)
            }
        }
    }
    s.f.own_aux = ssa::own_aux_call(fn.l_sym, params)
    for n in fn.dcl {
        if n.class == ir::PPARAM {
            if s.can_ssa(n) {
                let v = s.new_value0_a(ssa::OP_ARG, n.type(), n)
                s.vars[n] = v
                s.add_named_value(n, v)
            } else {
                let param_assignment = ssa::param_assignment_for_arg_name(s.f, n)
                if param_assignment.registers.length() > 0 {
                    if ssa::can_ssa(n.type()) {
                        let v = s.new_value0_a(ssa::OP_ARG, n.type(), n)
                        s.store(n.type(), s.decladdrs[n], v)
                    } else {
                        s.store_parameter_regs_to_stack(s.f.abi_self, param_assignment, n, s.decladdrs[n], false)
                    }
                }
            }
        }
    }
    if fn.needctxt() {
        let clo = s.entry_new_value0(ssa::OP_GET_CLOSURE_PTR, s.f.config.types.byte_ptr)
        if fn.range_parent != nil and base::flag.n != 0 {
            let sym = &types::Sym { name: ".closureptr", pkg: types::local_pkg }
            let mutable clo_slot = s.curfn.new_local(src::no_x_pos, sym, s.f.config.types.byte_ptr)
            clo_slot.set_used(true)
            clo_slot.set_esc(ir::ESC_NEVER)
            clo_slot.set_addrtaken(true)
            s.f.clo_slot = clo_slot
            s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_DEF, types::type_mem, clo_slot, s.mem(), false)
            let addr = s.addr(clo_slot)
            s.store(s.f.config.types.byte_ptr, addr, clo)
            s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_LIVE, types::type_mem, clo_slot, s.mem(), false)
        }
        let mutable csiter = typecheck::new_closure_struct_iter(fn.closure_vars)
        loop {
            let (mutable n, typ, offset) = csiter.next()
            if n == nil {
                break
            }
            let mutable ptr = s.new_value1_i(ssa::OP_OFF_PTR, types::new_ptr(typ), offset, clo)
            if n.byval() and not n.addrtaken() and ssa::can_ssa(n.type()) {
                n.class = ir::PAUTO
                fn.dcl = fn.dcl.appending(n)
                s.assign(n, s.load(n.type(), ptr), false, 0)
                continue
            }
            if not n.byval() {
                ptr = s.load(typ, ptr)
            }
            s.set_heapaddr(fn.pos(), n, ptr)
        }
    }
    if s.instrument_enter_exit {
        s.rtcall(ir::syms.racefuncenter, true, nil, s.new_value0(ssa::OP_GET_CALLER_PC, types::types[types::TUINTPTR]))
    }
    s.zero_results()
    s.params_to_heap()
    s.stmt_list(fn.body)
    if s.cur_block != nil {
        s.push_line(fn.endlineno)
        s.exit()
        s.pop_line()
    }
    for b in s.f.blocks {
        if b.pos != src::no_x_pos {
            s.update_unset_pred_pos(b)
        }
    }
    s.f.html_writer.write_phase("before insert phis", "before insert phis")
    s.insert_phis()
    ssa::compile(s.f)
    fe.alloc_frame(s.f)
    if s.open_defers.length() != 0 {
        s.emit_open_defer_info()
    }
    for p in params.in_params() {
        let (typs, offs) = p.register_types_and_offsets()
        if offs.length() < typs.length() {
            s.fatalf("len(offs)=%d < len(typs)=%d, params=\n%s", offs.length(), typs.length(), params)
        }
        for (i, t) in typs {
            let o = offs[i]
            let fo = p.frame_offset(params)
            let reg = ssa::obj_reg_for_abi_reg(p.registers[i], s.f.config)
            s.f.reg_args = s.f.reg_args.appending(ssa::Spill { reg: reg, offset: fo + o, type: t })
        }
    }
    return s.f
}

function (mutable s: &State_inner).store_parameter_regs_to_stack(abi: &abi::ABIConfig, mutable param_assignment: &abi::ABIParamAssignment, n: &ir::Name, addr: &ssa::Value, pointers_only: boolean) {
    let (typs, offs) = param_assignment.register_types_and_offsets()
    for (i, t) in typs {
        if pointers_only and not t.is_ptr_shaped() {
            continue
        }
        let r = param_assignment.registers[i]
        let o = offs[i]
        let (op, reg) = ssa::arg_op_and_register_for(r, abi)
        let aux = &ssa::AuxNameOffset { name: n, offset: o }
        let mutable v = s.new_value0_i(op, t, reg)
        v.aux = aux
        let p = s.new_value1_i(ssa::OP_OFF_PTR, types::new_ptr(t), o, addr)
        s.store(t, p, v)
    }
}

// State.zero_results zeros the return values at the start of the function.
// We need to do this very early in the function.  Defer might stop a
// panic and show the return values as they exist at the time of
// panic.  For precise stacks, the garbage collector assumes results
// are always live, so we need to zero them before any allocations,
// even allocations to move params/results to the heap.
function (mutable s: &State_inner).zero_results() {
    for f in s.curfn.type().results() {
        let mutable n = assert_as<&ir::Name>(f.nname)
        if not n.on_stack() {
            continue
        }
        {
            let mutable typ = n.type()
            if ssa::can_ssa(typ) {
                s.assign(n, s.zero_val(typ), false, 0)
            } else {
                if typ.has_pointers() or ssa::is_merge_candidate(n) {
                    s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, n, s.mem())
                }
                s.zero(n.type(), s.decladdrs[n])
            }
        }
    }
}

// State.params_to_heap produces code to allocate memory for heap-escaped parameters
// and to copy non-result parameters' values from the stack.
function (mutable s: &State_inner).params_to_heap() {
    let do = function(params: [&types::Field]) {
        for f in params {
            if f.nname == nil {
                continue
            }
            let mutable n = assert_as<&ir::Name>(f.nname)
            if ir::is_blank(n) or n.on_stack() {
                continue
            }
            s.new_heapaddr(n)
            if n.class == ir::PPARAM {
                s.move(n.type(), s.expr(n.heapaddr), s.decladdrs[n])
            }
        }
    }
    let mutable typ = s.curfn.type()
    do(typ.recvs())
    do(typ.params())
    do(typ.results())
}

// alloc_size_and_align returns the size and alignment of t.
// Normally just t.Size() and t.Alignment(), but there
// is a special case to handle 64-bit atomics on 32-bit systems.
function alloc_size_and_align(mutable t: &types::Type) -> (int64, int64) {
    let mutable size = t.size()
    let mutable align = t.alignment()
    if types::ptr_size == 4 and align == 4 and size >= 8 {
        size = types::round_up(size, 8)
        align = 8
    }
    return (size, align)
}

function alloc_size(t: &types::Type) -> int64 {
    let (size, _) = alloc_size_and_align(t)
    return size
}

function alloc_align(t: &types::Type) -> int64 {
    let (_, align) = alloc_size_and_align(t)
    return align
}

// State.new_heapaddr allocates heap memory for n and sets its heap address.
function (mutable s: &State_inner).new_heapaddr(mutable n: &ir::Name) {
    let size = alloc_size(n.type())
    if n.type().has_pointers() or size >= MAX_AGGREGATED_HEAP_ALLOCATION or size == 0 {
        s.set_heapaddr(n.pos(), n, s.new_object(n.type()))
        return
    }
    let mutable used: int64 = 0
    for v in s.pending_heap_allocations {
        used += alloc_size(v.type.elem())
    }
    if used + size > MAX_AGGREGATED_HEAP_ALLOCATION {
        s.flush_pending_heap_allocations()
    }
    let mutable alloc_call: &ssa::Value = nil
    if s.pending_heap_allocations.length() == 0 {
        alloc_call = s.new_object_non_specialized(n.type(), nil)
    } else {
        alloc_call = s.pending_heap_allocations[0].args[0]
    }
    let v = s.new_value1_i(ssa::OP_OFF_PTR, n.type().ptr_to(), 0, alloc_call)
    s.pending_heap_allocations = s.pending_heap_allocations.appending(v)
    s.set_heapaddr(n.pos(), n, v)
}

function (mutable s: &State_inner).flush_pending_heap_allocations() {
    let mutable pending = s.pending_heap_allocations
    if pending.length() == 0 {
        return
    }
    s.pending_heap_allocations = nil
    let mutable ptr = pending[0].args[0]
    let mutable call = ptr.args[0]
    if pending.length() == 1 {
        let mutable v = pending[0]
        v.op = ssa::OP_COPY
        return
    }
    slices::sort_stable_func(pending, function(mutable x: &ssa::Value, mutable y: &ssa::Value) -> integer {
        return cmp::compare(alloc_align(y.type.elem()), alloc_align(x.type.elem()))
    })
    let mutable size: int64 = 0
    for v in pending {
        v.aux_int = size
        size += alloc_size(v.type.elem())
    }
    let align = alloc_align(pending[0].type.elem())
    size = types::round_up(size, align)
    let args: [&ssa::Value] = [s.const_int(types::types[types::TUINTPTR], size), s.const_nil(call.args[0].type), s.const_bool(true), call.args[1]]
    let mutable malloc_sym = ir::syms.malloc_gc
    {
        let special_malloc_sym = s.specialized_malloc_sym(size, false)
        if special_malloc_sym != nil {
            malloc_sym = special_malloc_sym
        }
    }
    call.aux = ssa::static_aux_call(malloc_sym, s.f.abi_default.abi_analyze_types([args[0].type, args[1].type, args[2].type], [types::types[types::TUNSAFEPTR]]))
    call.aux_int = 4 * s.config.ptr_size
    call.set_args4(args[0], args[1], args[2], args[3])
    call.type = types::new_tuple(types::types[types::TUNSAFEPTR], types::type_mem)
    ptr.type = types::types[types::TUNSAFEPTR]
}

function (mutable s: &State_inner).specialized_malloc_sym(size: int64, has_pointers: boolean) -> &obj::LSym {
    if not s.size_specialized_malloc_enabled() {
        return nil
    }
    const SPECIALIZED_MALLOC_MAX = 80
    if size > SPECIALIZED_MALLOC_MAX {
        return nil
    }
    let div_round_up = function(n: uintptr, a: uintptr) -> uintptr {
        return (n + a - 1) / a
    }
    let size_class = gc::size_to_size_class8[div_round_up(size as uintptr, gc::SMALL_SIZE_DIV)]
    if has_pointers {
        return ir::syms.malloc_gc_small_scan_no_header[size_class]
    }
    if size < gc::TINY_SIZE {
        return ir::syms.malloc_gc_tiny
    }
    return ir::syms.malloc_gc_small_no_scan[size_class]
}

function (s: &State_inner).size_specialized_malloc_enabled() -> boolean {
    if base::flag.compiling_runtime {
        return false
    }
    return buildcfg::experiment.flags.size_specialized_malloc and not base::flag.cfg.instrumenting
}

// State.set_heapaddr allocates a new PAUTO variable to store ptr (which must be non-nil)
// and then sets it as n's heap address.
function (mutable s: &State_inner).set_heapaddr(pos: src::XPos, mutable n: &ir::Name, mutable ptr: &ssa::Value) {
    if not ptr.type.is_ptr() or not types::identical(n.type(), ptr.type.elem()) {
        base::fatalf_at(n.pos(), "setHeapaddr %L with type %v", n, ptr.type)
    }
    let sym = &types::Sym { name: "&" + n.sym().name, pkg: types::local_pkg }
    let mutable addr = s.curfn.new_local(pos, sym, types::new_ptr(n.type()))
    addr.set_used(true)
    types::calc_size(addr.type())
    if n.class == ir::PPARAMOUT {
        addr.set_is_output_param_heap_addr(true)
    }
    n.heapaddr = addr
    s.assign(addr, ptr, false, 0)
}

// State.new_object returns an SSA value denoting new(typ).
function (mutable s: &State_inner).new_object(mutable typ: &types::Type) -> &ssa::Value {
    if typ.size() == 0 {
        return s.new_value1_a(ssa::OP_ADDR, types::new_ptr(typ), ir::syms.zerobase, s.sb)
    }
    let rtype = s.reflect_type(typ)
    {
        let special_malloc_sym = s.specialized_malloc_sym(typ.size(), typ.has_pointers())
        if special_malloc_sym != nil {
            return s.rtcall(special_malloc_sym, true, [types::new_ptr(typ)], s.const_int(types::types[types::TUINTPTR], typ.size()), rtype, s.const_bool(true))[0]
        }
    }
    return s.rtcall(ir::syms.newobject, true, [types::new_ptr(typ)], rtype)[0]
}

// State.new_object_non_specialized returns an SSA value denoting new(typ). It does
// not produce size-specialized malloc functions.
function (mutable s: &State_inner).new_object_non_specialized(mutable typ: &types::Type, mutable rtype: &ssa::Value) -> &ssa::Value {
    if typ.size() == 0 {
        return s.new_value1_a(ssa::OP_ADDR, types::new_ptr(typ), ir::syms.zerobase, s.sb)
    }
    if rtype == nil {
        rtype = s.reflect_type(typ)
    }
    return s.rtcall(ir::syms.newobject, true, [types::new_ptr(typ)], rtype)[0]
}

function (mutable s: &State_inner).check_ptr_alignment(mutable n: &ir::ConvExpr, v: &ssa::Value, mutable count: &ssa::Value) {
    if not n.type().is_ptr() {
        s.fatalf("expected pointer type: %v", n.type())
    }
    let mutable elem = n.type().elem()
    let mutable rtype_expr = n.elem_r_type
    if count != nil {
        if not elem.is_array() {
            s.fatalf("expected array type: %v", elem)
        }
        (elem, rtype_expr) = (elem.elem(), n.elem_elem_r_type)
    }
    let size = elem.size()
    if elem.alignment() == 1 and (size == 0 or size == 1 or count == nil) {
        return
    }
    if count == nil {
        count = s.const_int(types::types[types::TUINTPTR], 1)
    }
    if count.type.size() != s.config.ptr_size {
        s.fatalf("expected count fit to a uintptr size, have: %d, want: %d", count.type.size(), s.config.ptr_size)
    }
    let mutable rtype: &ssa::Value = nil
    if rtype_expr != nil {
        rtype = s.expr(rtype_expr)
    } else {
        rtype = s.reflect_type(elem)
    }
    s.rtcall(ir::syms.check_ptr_alignment, true, nil, v, rtype, count)
}

// State.reflect_type returns an SSA value representing a pointer to typ's
// reflection type descriptor.
function (mutable s: &State_inner).reflect_type(typ: &types::Type) -> &ssa::Value {
    let lsym = reflectdata::type_linksym(typ)
    return s.entry_new_value1_a(ssa::OP_ADDR, types::new_ptr(types::types[types::TUINT8]), lsym, s.sb)
}

function dump_sources_column(mutable writer: &ssa::HTMLWriter, mutable fn: &ir::Func) {
    let fname = base::ctxt.pos_table.pos(fn.pos()).filename()
    let (target_fn, err) = read_func_lines(fname, fn.pos().line(), fn.endlineno.line())
    if err != nil {
        writer.logf("cannot read sources for function %v: %v", fn, err)
    }
    let mutable inl_fns: [&ssa::FuncLines] = nil
    for fi in ssa_dump_inlined {
        let elno = fi.endlineno
        let fname = base::ctxt.pos_table.pos(fi.pos()).filename()
        let (fn_lines, err) = read_func_lines(fname, fi.pos().line(), elno.line())
        if err != nil {
            writer.logf("cannot read sources for inlined function %v: %v", fi, err)
            continue
        }
        inl_fns = inl_fns.appending(fn_lines)
    }
    slices::sort_func(inl_fns, ssa::by_topo_cmp)
    if target_fn != nil {
        inl_fns = ([&ssa::FuncLines]) { target_fn }.extend(inl_fns)
    }
    writer.write_sources("sources", inl_fns)
}

function read_func_lines(file: string, start: uint, end: uint) -> (&ssa::FuncLines, Error) {
    let (mutable f, err) = os::open(os::expand_env(file))
    if err != nil {
        return (nil, err)
    }
    defer f.close()
    let mutable lines: [string] = nil
    let mutable ln = 1 as uint
    let mutable scanner = bufio::new_scanner(f)
    while scanner.scan() and ln <= end {
        if ln >= start {
            lines = lines.appending(scanner.text())
        }
        ln += 1
    }
    return (&ssa::FuncLines { filename: file, start_lineno: start, lines: lines }, nil)
}

// State.update_unset_pred_pos propagates the earliest-value position information for b
// towards all of b's predecessors that need a position, and recurs on that
// predecessor if its position is updated. B should have a non-empty position.
function (mutable s: &State_inner).update_unset_pred_pos(b: &ssa::Block) {
    if b.pos == src::no_x_pos {
        s.fatalf("Block %s should have a position", b)
    }
    let mutable best_pos = src::no_x_pos
    for e in b.preds {
        let mutable p = e.block()
        if not p.lacking_pos() {
            continue
        }
        if best_pos == src::no_x_pos {
            best_pos = b.pos
            for v in b.values {
                if v.lacking_pos() {
                    continue
                }
                if v.pos != src::no_x_pos {
                    best_pos = v.pos
                    break
                }
            }
        }
        p.pos = best_pos
        s.update_unset_pred_pos(p)
    }
}

// Information about each open-coded defer.
struct OpenDeferInfo {
    n: &ir::CallExpr,
    closure: &ssa::Value,
    closure_node: &ir::Name,
}

struct State_inner {
    config: &ssa::Config,
    f: &ssa::Func,
    curfn: &ir::Func,
    labels: {string: &SsaLabel},
    break_to: &ssa::Block,
    continue_to: &ssa::Block,
    cur_block: &ssa::Block,
    vars: {ir::Node: &ssa::Value},
    fwd_vars: {ir::Node: &ssa::Value},
    defvars: [{ir::Node: &ssa::Value}],
    decladdrs: {&ir::Name: &ssa::Value},
    startmem: &ssa::Value,
    sp: &ssa::Value,
    sb: &ssa::Value,
    defer_bits_addr: &ssa::Value,
    defer_bits_temp: &ir::Name,
    line: [src::XPos],
    last_pos: src::XPos,
    panics: {FuncLine: &ssa::Block},
    cx_unsafe_args: boolean,
    hasdefer: boolean,
    soft_float: boolean,
    has_open_defers: boolean,
    check_ptr_enabled: boolean,
    instrument_enter_exit: boolean,
    instrument_memory: boolean,
    open_defers: [&OpenDeferInfo],
    last_defer_exit: &ssa::Block,
    last_defer_final_block: &ssa::Block,
    last_defer_count: integer,
    prev_call: &ssa::Value,
    pending_heap_allocations: [&ssa::Value],
    append_targets: {ir::Node: boolean},
    block_starts: [src::XPos],
    backing_stores: {ir::Node: &BackingStoreInfo},
}

struct BackingStoreInfo {
    export k: int64,
    store: &ir::Name,
    used: &ir::Name,
    used_static: boolean,
}

struct FuncLine {
    f: &obj::LSym,
    base: &src::PosBase,
    line: uint,
}

struct SsaLabel {
    target: &ssa::Block,
    break_target: &ssa::Block,
    continue_target: &ssa::Block,
}

// State.label returns the label associated with sym, creating it if necessary.
function (mutable s: &State_inner).label(sym: &types::Sym) -> &SsaLabel {
    let mutable lab = s.labels[sym.name]
    if lab == nil {
        lab = &SsaLabel {}
        s.labels[sym.name] = lab
    }
    return lab
}

export function (mutable s: &State_inner).logf(msg: string, args: [any]...) {
    s.f.logf(msg, args...)
}

export function (mutable s: &State_inner).log() -> boolean {
    return s.f.log()
}

export function (mutable s: &State_inner).fatalf(msg: string, args: [any]...) {
    s.f.frontend().fatalf(s.peek_pos(), msg, args...)
}

export function (mutable s: &State_inner).warnl(pos: src::XPos, msg: string, args: [any]...) {
    s.f.warnl(pos, msg, args...)
}

export function (mutable s: &State_inner).debug_checknil() -> boolean {
    return s.f.frontend().debug_checknil()
}

function ssa_marker(name: string) -> &ir::Name {
    return ir::new_name_at(base::pos, &types::Sym { name: name }, nil)
}

// marker node for the memory variable
let mem_var = ssa_marker("mem")

// marker nodes for temporary variables
let ptr_var = ssa_marker("ptr")

let len_var = ssa_marker("len")

let cap_var = ssa_marker("cap")

let typ_var = ssa_marker("typ")

let ok_var = ssa_marker("ok")

let defer_bits_var = ssa_marker("deferBits")

let hash_var = ssa_marker("hash")

// State.start_block sets the current block we're generating code in to b.
function (mutable s: &State_inner).start_block(b: &ssa::Block) {
    if s.cur_block != nil {
        s.fatalf("starting block %v when block %v has not ended", b, s.cur_block)
    }
    s.cur_block = b
    s.vars = ({ir::Node: &ssa::Value})::new()
    s.fwd_vars.clear()
    while s.block_starts.length() <= b.id as integer {
        s.block_starts = s.block_starts.appending(src::no_x_pos)
    }
}

// State.end_block marks the end of generating code for the current block.
// Returns the (former) current block. Returns nil if there is no current
// block, i.e. if no code flows to the current execution point.
function (mutable s: &State_inner).end_block() -> &ssa::Block {
    let mutable b = s.cur_block
    if b == nil {
        return nil
    }
    s.flush_pending_heap_allocations()
    while s.defvars.length() <= b.id as integer {
        s.defvars = s.defvars.appending(nil)
    }
    s.defvars[b.id] = s.vars
    s.cur_block = nil
    s.vars = nil
    if b.lacking_pos() {
        b.pos = src::no_x_pos
    } else {
        b.pos = s.last_pos
        if s.block_starts[b.id] == src::no_x_pos {
            s.block_starts[b.id] = s.last_pos
        }
    }
    return b
}

// State.push_line pushes a line number on the line number stack.
function (mutable s: &State_inner).push_line(mutable line: src::XPos) {
    if not line.is_known() {
        line = s.peek_pos()
        if base::flag.k != 0 {
            base::warn("buildssa: unknown position (line 0)")
        }
    } else {
        s.last_pos = line
    }
    {
        let b = s.cur_block
        if b != nil and s.block_starts[b.id] == src::no_x_pos {
            s.block_starts[b.id] = line
        }
    }
    s.line = s.line.appending(line)
}

// State.pop_line pops the top of the line number stack.
function (mutable s: &State_inner).pop_line() {
    s.line = s.line[..<s.line.length() - 1]
}

// State.peek_pos peeks the top of the line number stack.
function (s: &State_inner).peek_pos() -> src::XPos {
    return s.line[s.line.length() - 1]
}

// State.new_value0 adds a new value with no arguments to the current block.
function (mutable s: &State_inner).new_value0(op: ssa::Op, t: &types::Type) -> &ssa::Value {
    return s.cur_block.new_value0(s.peek_pos(), op, t)
}

// State.new_value0_a adds a new value with no arguments and an aux value to the current block.
function (mutable s: &State_inner).new_value0_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux) -> &ssa::Value {
    return s.cur_block.new_value0_a(s.peek_pos(), op, t, aux)
}

// State.new_value0_i adds a new value with no arguments and an auxint value to the current block.
function (mutable s: &State_inner).new_value0_i(op: ssa::Op, t: &types::Type, auxint: int64) -> &ssa::Value {
    return s.cur_block.new_value0_i(s.peek_pos(), op, t, auxint)
}

// State.new_value1 adds a new value with one argument to the current block.
function (mutable s: &State_inner).new_value1(op: ssa::Op, t: &types::Type, arg: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value1(s.peek_pos(), op, t, arg)
}

// State.new_value1_a adds a new value with one argument and an aux value to the current block.
function (mutable s: &State_inner).new_value1_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value1_a(s.peek_pos(), op, t, aux, arg)
}

// State.new_value1_apos adds a new value with one argument and an aux value to the current block.
// isStmt determines whether the created values may be a statement or not
// (i.e., false means never, yes means maybe).
function (mutable s: &State_inner).new_value1_apos(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg: &ssa::Value, is_stmt: boolean) -> &ssa::Value {
    if is_stmt {
        return s.cur_block.new_value1_a(s.peek_pos(), op, t, aux, arg)
    }
    return s.cur_block.new_value1_a(s.peek_pos().with_not_stmt(), op, t, aux, arg)
}

// State.new_value1_i adds a new value with one argument and an auxint value to the current block.
function (mutable s: &State_inner).new_value1_i(op: ssa::Op, t: &types::Type, aux: int64, arg: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value1_i(s.peek_pos(), op, t, aux, arg)
}

// State.new_value2 adds a new value with two arguments to the current block.
function (mutable s: &State_inner).new_value2(op: ssa::Op, t: &types::Type, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value2(s.peek_pos(), op, t, arg0, arg1)
}

// State.new_value2_a adds a new value with two arguments and an aux value to the current block.
function (mutable s: &State_inner).new_value2_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value2_a(s.peek_pos(), op, t, aux, arg0, arg1)
}

// State.new_value2_apos adds a new value with two arguments and an aux value to the current block.
// isStmt determines whether the created values may be a statement or not
// (i.e., false means never, yes means maybe).
function (mutable s: &State_inner).new_value2_apos(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value, is_stmt: boolean) -> &ssa::Value {
    if is_stmt {
        return s.cur_block.new_value2_a(s.peek_pos(), op, t, aux, arg0, arg1)
    }
    return s.cur_block.new_value2_a(s.peek_pos().with_not_stmt(), op, t, aux, arg0, arg1)
}

// State.new_value2_i adds a new value with two arguments and an auxint value to the current block.
function (mutable s: &State_inner).new_value2_i(op: ssa::Op, t: &types::Type, aux: int64, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value2_i(s.peek_pos(), op, t, aux, arg0, arg1)
}

// State.new_value3 adds a new value with three arguments to the current block.
function (mutable s: &State_inner).new_value3(op: ssa::Op, t: &types::Type, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value3(s.peek_pos(), op, t, arg0, arg1, arg2)
}

// State.new_value3_i adds a new value with three arguments and an auxint value to the current block.
function (mutable s: &State_inner).new_value3_i(op: ssa::Op, t: &types::Type, aux: int64, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value3_i(s.peek_pos(), op, t, aux, arg0, arg1, arg2)
}

// State.new_value3_a adds a new value with three arguments and an aux value to the current block.
function (mutable s: &State_inner).new_value3_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value3_a(s.peek_pos(), op, t, aux, arg0, arg1, arg2)
}

// State.new_value3_apos adds a new value with three arguments and an aux value to the current block.
// isStmt determines whether the created values may be a statement or not
// (i.e., false means never, yes means maybe).
function (mutable s: &State_inner).new_value3_apos(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value, is_stmt: boolean) -> &ssa::Value {
    if is_stmt {
        return s.cur_block.new_value3_a(s.peek_pos(), op, t, aux, arg0, arg1, arg2)
    }
    return s.cur_block.new_value3_a(s.peek_pos().with_not_stmt(), op, t, aux, arg0, arg1, arg2)
}

// State.new_value4 adds a new value with four arguments to the current block.
function (mutable s: &State_inner).new_value4(op: ssa::Op, t: &types::Type, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value, arg3: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value4(s.peek_pos(), op, t, arg0, arg1, arg2, arg3)
}

// State.new_value4_a adds a new value with four arguments and an aux value to the current block.
function (mutable s: &State_inner).new_value4_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value, arg3: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value4_a(s.peek_pos(), op, t, aux, arg0, arg1, arg2, arg3)
}

// State.new_value4_i adds a new value with four arguments and an auxint value to the current block.
function (mutable s: &State_inner).new_value4_i(op: ssa::Op, t: &types::Type, aux: int64, arg0: &ssa::Value, arg1: &ssa::Value, arg2: &ssa::Value, arg3: &ssa::Value) -> &ssa::Value {
    return s.cur_block.new_value4_i(s.peek_pos(), op, t, aux, arg0, arg1, arg2, arg3)
}

function (s: &State_inner).entry_block() -> &ssa::Block {
    let mutable b = s.f.entry
    if base::flag.n > 0 and s.cur_block != nil {
        b = s.cur_block
    }
    return b
}

// State.entry_new_value0 adds a new value with no arguments to the entry block.
function (mutable s: &State_inner).entry_new_value0(op: ssa::Op, t: &types::Type) -> &ssa::Value {
    return s.entry_block().new_value0(src::no_x_pos, op, t)
}

// State.entry_new_value0_a adds a new value with no arguments and an aux value to the entry block.
function (mutable s: &State_inner).entry_new_value0_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux) -> &ssa::Value {
    return s.entry_block().new_value0_a(src::no_x_pos, op, t, aux)
}

// State.entry_new_value1 adds a new value with one argument to the entry block.
function (mutable s: &State_inner).entry_new_value1(op: ssa::Op, t: &types::Type, arg: &ssa::Value) -> &ssa::Value {
    return s.entry_block().new_value1(src::no_x_pos, op, t, arg)
}

// State.entry_new_value1_i adds a new value with one argument and an auxint value to the entry block.
function (mutable s: &State_inner).entry_new_value1_i(op: ssa::Op, t: &types::Type, auxint: int64, arg: &ssa::Value) -> &ssa::Value {
    return s.entry_block().new_value1_i(src::no_x_pos, op, t, auxint, arg)
}

// State.entry_new_value1_a adds a new value with one argument and an aux value to the entry block.
function (mutable s: &State_inner).entry_new_value1_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg: &ssa::Value) -> &ssa::Value {
    return s.entry_block().new_value1_a(src::no_x_pos, op, t, aux, arg)
}

// State.entry_new_value2 adds a new value with two arguments to the entry block.
function (mutable s: &State_inner).entry_new_value2(op: ssa::Op, t: &types::Type, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    return s.entry_block().new_value2(src::no_x_pos, op, t, arg0, arg1)
}

// State.entry_new_value2_a adds a new value with two arguments and an aux value to the entry block.
function (mutable s: &State_inner).entry_new_value2_a(op: ssa::Op, t: &types::Type, aux: ssa::Aux, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    return s.entry_block().new_value2_a(src::no_x_pos, op, t, aux, arg0, arg1)
}

// const* routines add a new const value to the entry block.
function (mutable s: &State_inner).const_slice(t: &types::Type) -> &ssa::Value {
    return s.f.const_slice(t)
}

function (mutable s: &State_inner).const_interface(t: &types::Type) -> &ssa::Value {
    return s.f.const_interface(t)
}

function (mutable s: &State_inner).const_nil(t: &types::Type) -> &ssa::Value {
    return s.f.const_nil(t)
}

function (mutable s: &State_inner).const_empty_string(t: &types::Type) -> &ssa::Value {
    return s.f.const_empty_string(t)
}

function (mutable s: &State_inner).const_bool(c: boolean) -> &ssa::Value {
    return s.f.const_bool(types::types[types::TBOOL], c)
}

function (mutable s: &State_inner).const_int8(t: &types::Type, c: int8) -> &ssa::Value {
    return s.f.const_int8(t, c)
}

function (mutable s: &State_inner).const_int16(t: &types::Type, c: int16) -> &ssa::Value {
    return s.f.const_int16(t, c)
}

function (mutable s: &State_inner).const_int32(t: &types::Type, c: int32) -> &ssa::Value {
    return s.f.const_int32(t, c)
}

function (mutable s: &State_inner).const_int64(t: &types::Type, c: int64) -> &ssa::Value {
    return s.f.const_int64(t, c)
}

function (mutable s: &State_inner).const_float32(t: &types::Type, c: float) -> &ssa::Value {
    return s.f.const_float32(t, c)
}

function (mutable s: &State_inner).const_float64(t: &types::Type, c: float) -> &ssa::Value {
    return s.f.const_float64(t, c)
}

function (mutable s: &State_inner).const_int(t: &types::Type, c: int64) -> &ssa::Value {
    if s.config.ptr_size == 8 {
        return s.const_int64(t, c)
    }
    if c as int32 as int64 != c {
        s.fatalf("integer constant too big %d", c)
    }
    return s.const_int32(t, c as int32)
}

// newValueOrSfCall* are wrappers around newValue*, which may create a call to a
// soft-float runtime function instead (when emitting soft-float code).
function (mutable s: &State_inner).new_value_or_sf_call1(op: ssa::Op, t: &types::Type, arg: &ssa::Value) -> &ssa::Value {
    if s.soft_float {
        {
            let (c, ok) = s.sfcall(op, arg)
            if ok {
                return c
            }
        }
    }
    return s.new_value1(op, t, arg)
}

function (mutable s: &State_inner).new_value_or_sf_call2(op: ssa::Op, t: &types::Type, arg0: &ssa::Value, arg1: &ssa::Value) -> &ssa::Value {
    if s.soft_float {
        {
            let (c, ok) = s.sfcall(op, arg0, arg1)
            if ok {
                return c
            }
        }
    }
    return s.new_value2(op, t, arg0, arg1)
}

type InstrumentKind = uint8

const INSTRUMENT_READ = 0

const INSTRUMENT_WRITE = 1

const INSTRUMENT_MOVE = 2

function (mutable s: &State_inner).instrument(t: &types::Type, addr: &ssa::Value, kind: InstrumentKind) {
    s.instrument2(t, addr, nil, kind)
}

// State.instrument_fields instruments a read/write operation on addr.
// If it is instrumenting for MSAN or ASAN and t is a struct type, it instruments
// operation for each field, instead of for the whole struct.
function (mutable s: &State_inner).instrument_fields(mutable t: &types::Type, addr: &ssa::Value, kind: InstrumentKind) {
    if not (base::flag.m_san or base::flag.a_san) or not is_struct_not_simd(t) {
        s.instrument(t, addr, kind)
        return
    }
    for f in t.fields() {
        if f.sym.is_blank() {
            continue
        }
        let offptr = s.new_value1_i(ssa::OP_OFF_PTR, types::new_ptr(f.type), f.offset, addr)
        s.instrument_fields(f.type, offptr, kind)
    }
}

function (mutable s: &State_inner).instrument_move(t: &types::Type, dst: &ssa::Value, src: &ssa::Value) {
    if base::flag.m_san {
        s.instrument2(t, dst, src, INSTRUMENT_MOVE)
    } else {
        s.instrument(t, src, INSTRUMENT_READ)
        s.instrument(t, dst, INSTRUMENT_WRITE)
    }
}

function (mutable s: &State_inner).instrument2(mutable t: &types::Type, addr: &ssa::Value, addr2: &ssa::Value, kind: InstrumentKind) {
    if not s.instrument_memory {
        return
    }
    let w = t.size()
    if w == 0 {
        return
    }
    if ssa::is_sanitizer_safe_addr(addr) {
        return
    }
    let mutable fn: &obj::LSym = nil
    let mutable need_width = false
    if addr2 != nil and kind != INSTRUMENT_MOVE {
        panic("instrument2: non-nil addr2 for non-move instrumentation")
    }
    if base::flag.m_san {
        when kind is {
            INSTRUMENT_READ => {
                fn = ir::syms.msanread
            }
            INSTRUMENT_WRITE => {
                fn = ir::syms.msanwrite
            }
            INSTRUMENT_MOVE => {
                fn = ir::syms.msanmove
            }
            _ => {
                panic("unreachable")
            }
        }
        need_width = true
    } else if base::flag.race and t.num_components(types::COUNT_BLANK_FIELDS) > 1 {
        when kind is {
            INSTRUMENT_READ => {
                fn = ir::syms.racereadrange
            }
            INSTRUMENT_WRITE => {
                fn = ir::syms.racewriterange
            }
            _ => {
                panic("unreachable")
            }
        }
        need_width = true
    } else if base::flag.race {
        when kind is {
            INSTRUMENT_READ => {
                fn = ir::syms.raceread
            }
            INSTRUMENT_WRITE => {
                fn = ir::syms.racewrite
            }
            _ => {
                panic("unreachable")
            }
        }
    } else if base::flag.a_san {
        when kind is {
            INSTRUMENT_READ => {
                fn = ir::syms.asanread
            }
            INSTRUMENT_WRITE => {
                fn = ir::syms.asanwrite
            }
            _ => {
                panic("unreachable")
            }
        }
        need_width = true
    } else {
        panic("unreachable")
    }
    let mutable args: [&ssa::Value] = [addr]
    if addr2 != nil {
        args = args.appending(addr2)
    }
    if need_width {
        args = args.appending(s.const_int(types::types[types::TUINTPTR], w))
    }
    s.rtcall(fn, true, nil, args...)
}

function (mutable s: &State_inner).load(t: &types::Type, src: &ssa::Value) -> &ssa::Value {
    s.instrument_fields(t, src, INSTRUMENT_READ)
    return s.raw_load(t, src)
}

function (mutable s: &State_inner).raw_load(t: &types::Type, src: &ssa::Value) -> &ssa::Value {
    return s.new_value2(ssa::OP_LOAD, t, src, s.mem())
}

function (mutable s: &State_inner).store(t: &types::Type, dst: &ssa::Value, val: &ssa::Value) {
    s.vars[mem_var] = s.new_value3_a(ssa::OP_STORE, types::type_mem, t, dst, val, s.mem())
}

function (mutable s: &State_inner).zero(mutable t: &types::Type, dst: &ssa::Value) {
    s.instrument(t, dst, INSTRUMENT_WRITE)
    let mutable store = s.new_value2_i(ssa::OP_ZERO, types::type_mem, t.size(), dst, s.mem())
    store.aux = t
    s.vars[mem_var] = store
}

function (mutable s: &State_inner).move(t: &types::Type, dst: &ssa::Value, src: &ssa::Value) {
    s.move_which_may_overlap(t, dst, src, false)
}

function (mutable s: &State_inner).move_which_may_overlap(mutable t: &types::Type, dst: &ssa::Value, src: &ssa::Value, may_overlap: boolean) {
    s.instrument_move(t, dst, src)
    if may_overlap and t.is_array() and t.num_elem() > 1 and not ssa::is_inlinable_memmove(dst, src, t.size(), s.f.config) {
        if t.has_pointers() {
            s.rtcall(ir::syms.typedmemmove, true, nil, s.reflect_type(t), dst, src)
            s.curfn.set_wb_pos(s.peek_pos())
        } else {
            s.rtcall(ir::syms.memmove, true, nil, dst, src, s.const_int(types::types[types::TUINTPTR], t.size()))
        }
        ssa::log_large_copy(s.f.name, s.peek_pos(), t.size())
        return
    }
    let mutable store = s.new_value3_i(ssa::OP_MOVE, types::type_mem, t.size(), dst, src, s.mem())
    store.aux = t
    s.vars[mem_var] = store
}

// State.stmt_list converts the statement list n to SSA and adds it to s.
function (mutable s: &State_inner).stmt_list(l: ir::Nodes) {
    for n in l {
        s.stmt(n)
    }
}

function peel_conv_nop(mutable n: ir::Node) -> ir::Node {
    if n == nil {
        return n
    }
    while n.op() == ir::OCONVNOP {
        n = (assert_as<&ir::ConvExpr>(n)).x
    }
    return n
}

// State.stmt converts the statement n to SSA and adds it to s.
function (mutable s: &State_inner).stmt(n: ir::Node) {
    s.push_line(n.pos())
    defer s.pop_line()
    if s.cur_block == nil and n.op() != ir::OLABEL {
        return
    }
    s.stmt_list(n.init())
    when n.op() is {
        ir::OBLOCK => {
            let n = assert_as<&ir::BlockStmt>(n)
            s.stmt_list(n.list)
        }
        ir::OFALL => {
        }
        ir::OCALLFUNC => {
            let n = assert_as<&ir::CallExpr>(n)
            if ir::is_intrinsic_call(n) {
                s.intrinsic_call(n)
                return
            }
            {
                s.call_result(n, CALL_NORMAL)
                if n.op() == ir::OCALLFUNC and n.fun.op() == ir::ONAME and (assert_as<&ir::Name>(n.fun)).class == ir::PFUNC {
                    {
                        let fn = n.fun.sym().name
                        if (base::flag.compiling_runtime and fn == "throw") or (n.fun.sym().pkg == ir::pkgs.runtime and (fn == "throwinit" or fn == "gopanic" or fn == "panicwrap" or fn == "block" or fn == "panicmakeslicelen" or fn == "panicmakeslicecap" or fn == "panicunsafeslicelen" or fn == "panicunsafeslicenilptr" or fn == "panicunsafestringlen" or fn == "panicunsafestringnilptr" or fn == "panicrangestate")) {
                            let m = s.mem()
                            let mutable b = s.end_block()
                            b.kind = ssa::BLOCK_EXIT
                            b.set_control(m)
                        }
                    }
                }
            }
        }
        ir::OCALLINTER => {
            let mutable n = assert_as<&ir::CallExpr>(n)
            s.call_result(n, CALL_NORMAL)
            if n.op() == ir::OCALLFUNC and n.fun.op() == ir::ONAME and (assert_as<&ir::Name>(n.fun)).class == ir::PFUNC {
                {
                    let fn = n.fun.sym().name
                    if (base::flag.compiling_runtime and fn == "throw") or (n.fun.sym().pkg == ir::pkgs.runtime and (fn == "throwinit" or fn == "gopanic" or fn == "panicwrap" or fn == "block" or fn == "panicmakeslicelen" or fn == "panicmakeslicecap" or fn == "panicunsafeslicelen" or fn == "panicunsafeslicenilptr" or fn == "panicunsafestringlen" or fn == "panicunsafestringnilptr" or fn == "panicrangestate")) {
                        let m = s.mem()
                        let mutable b = s.end_block()
                        b.kind = ssa::BLOCK_EXIT
                        b.set_control(m)
                    }
                }
            }
        }
        ir::ODEFER => {
            let mutable n = assert_as<&ir::GoDeferStmt>(n)
            if base::debug.defer > 0 {
                let mutable defertype: string = ""
                if s.has_open_defers {
                    defertype = "open-coded"
                } else if n.esc() == ir::ESC_NEVER {
                    defertype = "stack-allocated"
                } else {
                    defertype = "heap-allocated"
                }
                base::warnf_at(n.pos(), "%s defer", defertype)
            }
            if s.has_open_defers {
                s.open_defer_record(assert_as<&ir::CallExpr>(n.call))
            } else {
                let mutable d = CALL_DEFER
                if n.esc() == ir::ESC_NEVER and n.defer_at == nil {
                    d = CALL_DEFER_STACK
                }
                s.call(assert_as<&ir::CallExpr>(n.call), d, false, n.defer_at)
            }
        }
        ir::OGO => {
            let n = assert_as<&ir::GoDeferStmt>(n)
            s.call_result(assert_as<&ir::CallExpr>(n.call), CALL_GO)
        }
        ir::OAS2_DOTTYPE => {
            let n = assert_as<&ir::AssignListStmt>(n)
            let mutable res: &ssa::Value = nil
            let mutable resok: &ssa::Value = nil
            if n.rhs[0].op() == ir::ODOTTYPE2 {
                (res, resok) = s.dottype(assert_as<&ir::TypeAssertExpr>(n.rhs[0]), true)
            } else {
                (res, resok) = s.dynamic_dottype(assert_as<&ir::DynamicTypeAssertExpr>(n.rhs[0]), true)
            }
            let mutable deref = false
            if not ssa::can_ssa(n.rhs[0].type()) {
                if res.op != ssa::OP_LOAD {
                    s.fatalf("dottype of non-load")
                }
                let mem = s.mem()
                if res.args[1] != mem {
                    s.fatalf("memory no longer live from 2-result dottype load")
                }
                deref = true
                res = res.args[0]
            }
            s.assign(n.lhs[0], res, deref, 0)
            s.assign(n.lhs[1], resok, false, 0)
            return
        }
        ir::OAS2_FUNC => {
            let n = assert_as<&ir::AssignListStmt>(n)
            let call = assert_as<&ir::CallExpr>(n.rhs[0])
            if not ir::is_intrinsic_call(call) {
                s.fatalf("non-intrinsic AS2FUNC not expanded %v", call)
            }
            let v = s.intrinsic_call(call)
            let v1 = s.new_value1(ssa::OP_SELECT0, n.lhs[0].type(), v)
            let v2 = s.new_value1(ssa::OP_SELECT1, n.lhs[1].type(), v)
            s.assign(n.lhs[0], v1, false, 0)
            s.assign(n.lhs[1], v2, false, 0)
            return
        }
        ir::ODCL => {
            let n = assert_as<&ir::Decl>(n)
            {
                let mutable v = n.x
                if v.esc() == ir::ESC_HEAP {
                    s.new_heapaddr(v)
                }
            }
        }
        ir::OLABEL => {
            let n = assert_as<&ir::LabelStmt>(n)
            let mutable sym = n.label
            if sym.is_blank() {
                break
            }
            let mutable lab = s.label(sym)
            if lab.target == nil {
                lab.target = s.f.new_block(ssa::BLOCK_PLAIN)
            }
            if s.cur_block != nil {
                let mutable b = s.end_block()
                b.add_edge_to(lab.target)
            }
            s.start_block(lab.target)
        }
        ir::OGOTO => {
            let n = assert_as<&ir::BranchStmt>(n)
            let sym = n.label
            let mutable lab = s.label(sym)
            if lab.target == nil {
                lab.target = s.f.new_block(ssa::BLOCK_PLAIN)
            }
            let mutable b = s.end_block()
            b.pos = s.last_pos.with_is_stmt()
            b.add_edge_to(lab.target)
        }
        ir::OAS => {
            let mutable n = assert_as<&ir::AssignStmt>(n)
            if n.x == n.y and n.x.op() == ir::ONAME {
                return
            }
            let ny = peel_conv_nop(n.y)
            let mutable may_overlap = n.x.op() == ir::ODEREF and (n.y != nil and ny.op() == ir::ODEREF)
            if ny != nil and ny.op() == ir::ODEREF {
                let p = peel_conv_nop((assert_as<&ir::StarExpr>(ny)).x)
                if p.op() == ir::OSPTR and (assert_as<&ir::UnaryExpr>(p)).x.type().is_string() {
                    may_overlap = false
                }
            }
            let mutable rhs = n.y
            if rhs != nil {
                when rhs.op() is {
                    ir::OSTRUCTLIT | ir::OARRAYLIT | ir::OSLICELIT => {
                        if not ir::is_zero(rhs) {
                            s.fatalf("literal with nonzero value in SSA: %v", rhs)
                        }
                        rhs = nil
                    }
                    ir::OAPPEND => {
                        let rhs = assert_as<&ir::CallExpr>(rhs)
                        if not ir::same_safe_expr(n.x, rhs.args[0]) or base::flag.n != 0 {
                            break
                        }
                        if s.can_ssa(n.x) {
                            if base::debug.append > 0 {
                                base::warnf_at(n.pos(), "append: len-only update (in local slice)")
                            }
                            break
                        }
                        if base::debug.append > 0 {
                            base::warnf_at(n.pos(), "append: len-only update")
                        }
                        s.append(rhs, true)
                        return
                    }
                }
            }
            if ir::is_blank(n.x) {
                if rhs != nil {
                    s.expr(rhs)
                }
                return
            }
            let mutable t: &types::Type = nil
            if n.y != nil {
                t = n.y.type()
            } else {
                t = n.x.type()
            }
            let mutable r: &ssa::Value = nil
            let deref = not ssa::can_ssa(t)
            if deref {
                if rhs == nil {
                    r = nil
                } else {
                    r = s.addr(rhs)
                }
            } else {
                if rhs == nil {
                    r = s.zero_val(t)
                } else {
                    r = s.expr(rhs)
                }
            }
            let mutable skip: SkipMask = 0
            if rhs != nil and (rhs.op() == ir::OSLICE or rhs.op() == ir::OSLICE3 or rhs.op() == ir::OSLICESTR) and ir::same_safe_expr((assert_as<&ir::SliceExpr>(rhs)).x, n.x) {
                let rhs = assert_as<&ir::SliceExpr>(rhs)
                let mutable i = rhs.low
                let j = rhs.high
                let k = rhs.max
                if i != nil and (i.op() == ir::OLITERAL and i.val().kind() == constant::INT and ir::int64_val(i) == 0) {
                    i = nil
                }
                if i == nil {
                    skip |= SKIP_PTR
                    if j == nil {
                        skip |= SKIP_LEN
                    }
                    if k == nil {
                        skip |= SKIP_CAP
                    }
                }
            }
            s.assign_which_may_overlap(n.x, r, deref, skip, may_overlap)
        }
        ir::OIF => {
            let n = assert_as<&ir::IfStmt>(n)
            if ir::is_const(n.cond, constant::BOOL) {
                s.stmt_list(n.cond.init())
                if ir::bool_val(n.cond) {
                    s.stmt_list(n.body)
                } else {
                    s.stmt_list(n.else)
                }
                break
            }
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            let mutable likely: int8 = 0
            if n.likely {
                likely = 1
            }
            let mutable b_then: &ssa::Block = nil
            if n.body.length() != 0 {
                b_then = s.f.new_block(ssa::BLOCK_PLAIN)
            } else {
                b_then = b_end
            }
            let mutable b_else: &ssa::Block = nil
            if n.else.length() != 0 {
                b_else = s.f.new_block(ssa::BLOCK_PLAIN)
            } else {
                b_else = b_end
            }
            s.cond_branch(n.cond, b_then, b_else, likely)
            if n.body.length() != 0 {
                s.start_block(b_then)
                s.stmt_list(n.body)
                {
                    let mutable b = s.end_block()
                    if b != nil {
                        b.add_edge_to(b_end)
                    }
                }
            }
            if n.else.length() != 0 {
                s.start_block(b_else)
                s.stmt_list(n.else)
                {
                    let mutable b = s.end_block()
                    if b != nil {
                        b.add_edge_to(b_end)
                    }
                }
            }
            s.start_block(b_end)
        }
        ir::ORETURN => {
            let n = assert_as<&ir::ReturnStmt>(n)
            s.stmt_list(n.results)
            let mutable b = s.exit()
            b.pos = s.last_pos.with_is_stmt()
        }
        ir::OTAILCALL => {
            let n = assert_as<&ir::TailCallStmt>(n)
            s.call_result(n.call, CALL_TAIL)
            let call = s.mem()
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_RET_JMP
            b.set_control(call)
        }
        ir::OCONTINUE | ir::OBREAK => {
            let mutable n = assert_as<&ir::BranchStmt>(n)
            let mutable to: &ssa::Block = nil
            if n.label == nil {
                when n.op() is {
                    ir::OCONTINUE => {
                        to = s.continue_to
                    }
                    ir::OBREAK => {
                        to = s.break_to
                    }
                }
            } else {
                let sym = n.label
                let lab = s.label(sym)
                when n.op() is {
                    ir::OCONTINUE => {
                        to = lab.continue_target
                    }
                    ir::OBREAK => {
                        to = lab.break_target
                    }
                }
            }
            let mutable b = s.end_block()
            b.pos = s.last_pos.with_is_stmt()
            b.add_edge_to(to)
        }
        ir::OFOR => {
            let mutable n = assert_as<&ir::ForStmt>(n)
            base::assert(not n.distinct_vars)
            let b_cond = s.f.new_block(ssa::BLOCK_PLAIN)
            let mutable b_body = s.f.new_block(ssa::BLOCK_PLAIN)
            let b_incr = s.f.new_block(ssa::BLOCK_PLAIN)
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            b_body.pos = n.pos()
            let mutable b = s.end_block()
            b.add_edge_to(b_cond)
            s.start_block(b_cond)
            if n.cond != nil {
                s.cond_branch(n.cond, b_body, b_end, 1)
            } else {
                let mutable b = s.end_block()
                b.kind = ssa::BLOCK_PLAIN
                b.add_edge_to(b_body)
            }
            let prev_continue = s.continue_to
            let prev_break = s.break_to
            s.continue_to = b_incr
            s.break_to = b_end
            let mutable lab: &SsaLabel = nil
            {
                let sym = n.label
                if sym != nil {
                    lab = s.label(sym)
                    lab.continue_target = b_incr
                    lab.break_target = b_end
                }
            }
            s.start_block(b_body)
            s.stmt_list(n.body)
            s.continue_to = prev_continue
            s.break_to = prev_break
            if lab != nil {
                lab.continue_target = nil
                lab.break_target = nil
            }
            {
                let mutable b = s.end_block()
                if b != nil {
                    b.add_edge_to(b_incr)
                }
            }
            s.start_block(b_incr)
            if n.post != nil {
                s.stmt(n.post)
            }
            {
                let mutable b = s.end_block()
                if b != nil {
                    b.add_edge_to(b_cond)
                    if b.pos == src::no_x_pos {
                        b.pos = b_cond.pos
                    }
                }
            }
            s.start_block(b_end)
        }
        ir::OSWITCH | ir::OSELECT => {
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            let prev_break = s.break_to
            s.break_to = b_end
            let mutable sym: &types::Sym = nil
            let mutable body: ir::Nodes = nil
            if n.op() == ir::OSWITCH {
                let n = assert_as<&ir::SwitchStmt>(n)
                sym = n.label
                body = n.compiled
            } else {
                let n = assert_as<&ir::SelectStmt>(n)
                sym = n.label
                body = n.compiled
            }
            let mutable lab: &SsaLabel = nil
            if sym != nil {
                lab = s.label(sym)
                lab.break_target = b_end
            }
            s.stmt_list(body)
            s.break_to = prev_break
            if lab != nil {
                lab.break_target = nil
            }
            if s.cur_block != nil {
                let m = s.mem()
                let mutable b = s.end_block()
                b.kind = ssa::BLOCK_EXIT
                b.set_control(m)
            }
            s.start_block(b_end)
        }
        ir::OJUMPTABLE => {
            let mutable n = assert_as<&ir::JumpTableStmt>(n)
            let mutable jt = s.f.new_block(ssa::BLOCK_JUMP_TABLE)
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            let mutable idx = s.expr(n.idx)
            let unsigned = idx.type.is_unsigned()
            let t = types::types[types::TUINTPTR]
            idx = s.conv(nil, idx, idx.type, t)
            let mutable min: uint64 = 0
            let mutable max: uint64 = 0
            if unsigned {
                (min, _) = constant::uint64_val(n.cases[0])
                (max, _) = constant::uint64_val(n.cases[n.cases.length() - 1])
            } else {
                let (mn, _) = constant::int64_val(n.cases[0])
                let (mx, _) = constant::int64_val(n.cases[n.cases.length() - 1])
                min = mn as uint64
                max = mx as uint64
            }
            idx = s.new_value2(s.ssa_op(ir::OSUB, t), t, idx, s.uintptr_constant(min))
            let width = s.uintptr_constant(max - min)
            let cmp = s.new_value2(s.ssa_op(ir::OLE, t), types::types[types::TBOOL], idx, width)
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_IF
            b.set_control(cmp)
            b.add_edge_to(jt)
            b.add_edge_to(b_end)
            b.likely = ssa::BRANCH_LIKELY
            s.start_block(jt)
            jt.pos = n.pos()
            if base::flag.cfg.spectre_index {
                idx = s.new_value2(ssa::OP_SPECTRE_SLICE_INDEX, t, idx, width)
            }
            jt.set_control(idx)
            let mutable table = ([&ssa::Block])::with_length(max - min + 1)
            for i in 0..<table.length() {
                table[i] = b_end
            }
            for i in 0..<n.targets.length() {
                let c = n.cases[i]
                let mutable lab = s.label(n.targets[i])
                if lab.target == nil {
                    lab.target = s.f.new_block(ssa::BLOCK_PLAIN)
                }
                let mutable val: uint64 = 0
                if unsigned {
                    (val, _) = constant::uint64_val(c)
                } else {
                    let (vl, _) = constant::int64_val(c)
                    val = vl as uint64
                }
                table[val - min] = lab.target
            }
            for t in table {
                jt.add_edge_to(t)
            }
            s.end_block()
            s.start_block(b_end)
        }
        ir::OINTERFACESWITCH => {
            let n = assert_as<&ir::InterfaceSwitchStmt>(n)
            let typs = s.f.config.types
            let t = s.expr(n.runtime_type)
            let h = s.expr(n.hash)
            let d = s.new_value1_a(ssa::OP_ADDR, typs.byte_ptr, n.descriptor, s.sb)
            let mutable merge: &ssa::Block = nil
            if base::flag.n == 0 and rtabi::use_interface_switch_cache(arch.link_arch.arch.family) {
                if intrinsics.lookup(arch.link_arch.arch, "internal/runtime/atomic", "Loadp") == nil {
                    s.fatalf("atomic load not available")
                }
                merge = s.f.new_block(ssa::BLOCK_PLAIN)
                let cache_hit = s.f.new_block(ssa::BLOCK_PLAIN)
                let cache_miss = s.f.new_block(ssa::BLOCK_PLAIN)
                let loop_head = s.f.new_block(ssa::BLOCK_PLAIN)
                let loop_body = s.f.new_block(ssa::BLOCK_PLAIN)
                let mutable mul: ssa::Op = 0
                let mutable and_also: ssa::Op = 0
                let mutable add: ssa::Op = 0
                let mutable zext: ssa::Op = 0
                if s.config.ptr_size == 4 {
                    mul = ssa::OP_MUL32
                    and_also = ssa::OP_AND32
                    add = ssa::OP_ADD32
                    zext = ssa::OP_COPY
                } else {
                    mul = ssa::OP_MUL64
                    and_also = ssa::OP_AND64
                    add = ssa::OP_ADD64
                    zext = ssa::OP_ZERO_EXT32TO64
                }
                let atomic_load = s.new_value2(ssa::OP_ATOMIC_LOAD_PTR, types::new_tuple(typs.byte_ptr, types::type_mem), d, s.mem())
                let cache = s.new_value1(ssa::OP_SELECT0, typs.byte_ptr, atomic_load)
                s.vars[mem_var] = s.new_value1(ssa::OP_SELECT1, types::type_mem, atomic_load)
                s.vars[hash_var] = s.new_value1(zext, typs.uintptr, h)
                let mask = s.new_value2(ssa::OP_LOAD, typs.uintptr, cache, s.mem())
                let mutable b = s.end_block()
                b.add_edge_to(loop_head)
                s.start_block(loop_head)
                let entries = s.new_value2(ssa::OP_ADD_PTR, typs.uintptr_ptr, cache, s.uintptr_constant(s.config.ptr_size as uint64))
                let mutable idx = s.new_value2(and_also, typs.uintptr, s.variable(hash_var, typs.uintptr), mask)
                idx = s.new_value2(mul, typs.uintptr, idx, s.uintptr_constant((3 * s.config.ptr_size) as uint64))
                let e = s.new_value2(ssa::OP_ADD_PTR, typs.uintptr_ptr, entries, idx)
                s.vars[hash_var] = s.new_value2(add, typs.uintptr, s.variable(hash_var, typs.uintptr), s.uintptr_constant(1))
                let e_typ = s.new_value2(ssa::OP_LOAD, typs.uintptr, e, s.mem())
                let cmp1 = s.new_value2(ssa::OP_EQ_PTR, typs.bool, t, e_typ)
                b = s.end_block()
                b.kind = ssa::BLOCK_IF
                b.set_control(cmp1)
                b.add_edge_to(cache_hit)
                b.add_edge_to(loop_body)
                s.start_block(loop_body)
                let cmp2 = s.new_value2(ssa::OP_EQ_PTR, typs.bool, e_typ, s.const_nil(typs.byte_ptr))
                b = s.end_block()
                b.kind = ssa::BLOCK_IF
                b.set_control(cmp2)
                b.add_edge_to(cache_miss)
                b.add_edge_to(loop_head)
                s.start_block(cache_hit)
                let e_case = s.new_value2(ssa::OP_LOAD, typs.int, s.new_value1_i(ssa::OP_OFF_PTR, typs.int_ptr, s.config.ptr_size, e), s.mem())
                let e_itab = s.new_value2(ssa::OP_LOAD, typs.byte_ptr, s.new_value1_i(ssa::OP_OFF_PTR, typs.byte_ptr_ptr, 2 * s.config.ptr_size, e), s.mem())
                s.assign(n.case, e_case, false, 0)
                s.assign(n.itab, e_itab, false, 0)
                b = s.end_block()
                b.add_edge_to(merge)
                s.start_block(cache_miss)
            }
            let r = s.rtcall(ir::syms.interface_switch, true, [typs.int, typs.byte_ptr], d, t)
            s.assign(n.case, r[0], false, 0)
            s.assign(n.itab, r[1], false, 0)
            if merge != nil {
                let mutable b = s.end_block()
                b.kind = ssa::BLOCK_PLAIN
                b.add_edge_to(merge)
                s.start_block(merge)
            }
        }
        ir::OCHECKNIL => {
            let n = assert_as<&ir::UnaryExpr>(n)
            let p = s.expr(n.x)
            _ = s.nil_check(p)
        }
        ir::OINLMARK => {
            let n = assert_as<&ir::InlineMarkStmt>(n)
            s.new_value1_i(ssa::OP_INL_MARK, types::type_void, n.index, s.mem())
        }
        _ => {
            s.fatalf("unhandled stmt %v", n.op())
        }
    }
}

// If true, share as many open-coded defer exits as possible (with the downside of
// worse line-number information)
const SHARE_DEFER_EXITS = false

// State.exit processes any code that needs to be generated just before returning.
// It returns a BlockRet block that ends the control flow. Its control value
// will be set to the final memory state.
function (mutable s: &State_inner).exit() -> &ssa::Block {
    if s.hasdefer {
        if s.has_open_defers {
            if SHARE_DEFER_EXITS and s.last_defer_exit != nil and s.open_defers.length() == s.last_defer_count {
                if s.cur_block.kind != ssa::BLOCK_PLAIN {
                    panic("Block for an exit should be BlockPlain")
                }
                s.cur_block.add_edge_to(s.last_defer_exit)
                s.end_block()
                return s.last_defer_final_block
            }
            s.open_defer_exit()
        } else {
            s.push_line(s.curfn.endlineno)
            s.rtcall(ir::syms.deferreturn, true, nil)
            s.pop_line()
        }
    }
    let result_fields = s.curfn.type().results()
    let mutable results = ([&ssa::Value])::with_length_and_capacity(result_fields.length() + 1, result_fields.length() + 1)
    for (i, f) in result_fields {
        let mutable n = assert_as<&ir::Name>(f.nname)
        if s.can_ssa(n) {
            if not n.is_output_param_in_registers() and n.type().has_pointers() {
                s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, n, s.mem())
            }
            results[i] = s.variable(n, n.type())
        } else if not n.on_stack() {
            if n.type().has_pointers() {
                s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, n, s.mem())
            }
            let ha = s.expr(n.heapaddr)
            s.instrument_fields(n.type(), ha, INSTRUMENT_READ)
            results[i] = s.new_value2(ssa::OP_DEREFERENCE, n.type(), ha, s.mem())
        } else {
            results[i] = s.new_value2(ssa::OP_DEREFERENCE, n.type(), s.addr(n), s.mem())
        }
    }
    if s.instrument_enter_exit {
        s.rtcall(ir::syms.racefuncexit, true, nil)
    }
    results[results.length() - 1] = s.mem()
    let mutable m = s.new_value0(ssa::OP_MAKE_RESULT, s.f.own_aux.late_expansion_result_type())
    m.add_args(results...)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_RET
    b.set_control(m)
    if s.hasdefer and s.has_open_defers {
        s.last_defer_final_block = b
    }
    return b
}

struct OpAndType {
    op: ir::Op,
    etype: types::Kind,
}

let op_to_ssa: {OpAndType: ssa::Op} = {
    OpAndType { op: ir::OADD, etype: types::TINT8 }: ssa::OP_ADD8,
    OpAndType { op: ir::OADD, etype: types::TUINT8 }: ssa::OP_ADD8,
    OpAndType { op: ir::OADD, etype: types::TINT16 }: ssa::OP_ADD16,
    OpAndType { op: ir::OADD, etype: types::TUINT16 }: ssa::OP_ADD16,
    OpAndType { op: ir::OADD, etype: types::TINT32 }: ssa::OP_ADD32,
    OpAndType { op: ir::OADD, etype: types::TUINT32 }: ssa::OP_ADD32,
    OpAndType { op: ir::OADD, etype: types::TINT64 }: ssa::OP_ADD64,
    OpAndType { op: ir::OADD, etype: types::TUINT64 }: ssa::OP_ADD64,
    OpAndType { op: ir::OADD, etype: types::TFLOAT32 }: ssa::OP_ADD32_F,
    OpAndType { op: ir::OADD, etype: types::TFLOAT64 }: ssa::OP_ADD64_F,
    OpAndType { op: ir::OSUB, etype: types::TINT8 }: ssa::OP_SUB8,
    OpAndType { op: ir::OSUB, etype: types::TUINT8 }: ssa::OP_SUB8,
    OpAndType { op: ir::OSUB, etype: types::TINT16 }: ssa::OP_SUB16,
    OpAndType { op: ir::OSUB, etype: types::TUINT16 }: ssa::OP_SUB16,
    OpAndType { op: ir::OSUB, etype: types::TINT32 }: ssa::OP_SUB32,
    OpAndType { op: ir::OSUB, etype: types::TUINT32 }: ssa::OP_SUB32,
    OpAndType { op: ir::OSUB, etype: types::TINT64 }: ssa::OP_SUB64,
    OpAndType { op: ir::OSUB, etype: types::TUINT64 }: ssa::OP_SUB64,
    OpAndType { op: ir::OSUB, etype: types::TFLOAT32 }: ssa::OP_SUB32_F,
    OpAndType { op: ir::OSUB, etype: types::TFLOAT64 }: ssa::OP_SUB64_F,
    OpAndType { op: ir::ONOT, etype: types::TBOOL }: ssa::OP_NOT,
    OpAndType { op: ir::ONEG, etype: types::TINT8 }: ssa::OP_NEG8,
    OpAndType { op: ir::ONEG, etype: types::TUINT8 }: ssa::OP_NEG8,
    OpAndType { op: ir::ONEG, etype: types::TINT16 }: ssa::OP_NEG16,
    OpAndType { op: ir::ONEG, etype: types::TUINT16 }: ssa::OP_NEG16,
    OpAndType { op: ir::ONEG, etype: types::TINT32 }: ssa::OP_NEG32,
    OpAndType { op: ir::ONEG, etype: types::TUINT32 }: ssa::OP_NEG32,
    OpAndType { op: ir::ONEG, etype: types::TINT64 }: ssa::OP_NEG64,
    OpAndType { op: ir::ONEG, etype: types::TUINT64 }: ssa::OP_NEG64,
    OpAndType { op: ir::ONEG, etype: types::TFLOAT32 }: ssa::OP_NEG32_F,
    OpAndType { op: ir::ONEG, etype: types::TFLOAT64 }: ssa::OP_NEG64_F,
    OpAndType { op: ir::OBITNOT, etype: types::TINT8 }: ssa::OP_COM8,
    OpAndType { op: ir::OBITNOT, etype: types::TUINT8 }: ssa::OP_COM8,
    OpAndType { op: ir::OBITNOT, etype: types::TINT16 }: ssa::OP_COM16,
    OpAndType { op: ir::OBITNOT, etype: types::TUINT16 }: ssa::OP_COM16,
    OpAndType { op: ir::OBITNOT, etype: types::TINT32 }: ssa::OP_COM32,
    OpAndType { op: ir::OBITNOT, etype: types::TUINT32 }: ssa::OP_COM32,
    OpAndType { op: ir::OBITNOT, etype: types::TINT64 }: ssa::OP_COM64,
    OpAndType { op: ir::OBITNOT, etype: types::TUINT64 }: ssa::OP_COM64,
    OpAndType { op: ir::OIMAG, etype: types::TCOMPLEX64 }: ssa::OP_COMPLEX_IMAG,
    OpAndType { op: ir::OIMAG, etype: types::TCOMPLEX128 }: ssa::OP_COMPLEX_IMAG,
    OpAndType { op: ir::OREAL, etype: types::TCOMPLEX64 }: ssa::OP_COMPLEX_REAL,
    OpAndType { op: ir::OREAL, etype: types::TCOMPLEX128 }: ssa::OP_COMPLEX_REAL,
    OpAndType { op: ir::OMUL, etype: types::TINT8 }: ssa::OP_MUL8,
    OpAndType { op: ir::OMUL, etype: types::TUINT8 }: ssa::OP_MUL8,
    OpAndType { op: ir::OMUL, etype: types::TINT16 }: ssa::OP_MUL16,
    OpAndType { op: ir::OMUL, etype: types::TUINT16 }: ssa::OP_MUL16,
    OpAndType { op: ir::OMUL, etype: types::TINT32 }: ssa::OP_MUL32,
    OpAndType { op: ir::OMUL, etype: types::TUINT32 }: ssa::OP_MUL32,
    OpAndType { op: ir::OMUL, etype: types::TINT64 }: ssa::OP_MUL64,
    OpAndType { op: ir::OMUL, etype: types::TUINT64 }: ssa::OP_MUL64,
    OpAndType { op: ir::OMUL, etype: types::TFLOAT32 }: ssa::OP_MUL32_F,
    OpAndType { op: ir::OMUL, etype: types::TFLOAT64 }: ssa::OP_MUL64_F,
    OpAndType { op: ir::ODIV, etype: types::TFLOAT32 }: ssa::OP_DIV32_F,
    OpAndType { op: ir::ODIV, etype: types::TFLOAT64 }: ssa::OP_DIV64_F,
    OpAndType { op: ir::ODIV, etype: types::TINT8 }: ssa::OP_DIV8,
    OpAndType { op: ir::ODIV, etype: types::TUINT8 }: ssa::OP_DIV8U,
    OpAndType { op: ir::ODIV, etype: types::TINT16 }: ssa::OP_DIV16,
    OpAndType { op: ir::ODIV, etype: types::TUINT16 }: ssa::OP_DIV16U,
    OpAndType { op: ir::ODIV, etype: types::TINT32 }: ssa::OP_DIV32,
    OpAndType { op: ir::ODIV, etype: types::TUINT32 }: ssa::OP_DIV32U,
    OpAndType { op: ir::ODIV, etype: types::TINT64 }: ssa::OP_DIV64,
    OpAndType { op: ir::ODIV, etype: types::TUINT64 }: ssa::OP_DIV64U,
    OpAndType { op: ir::OMOD, etype: types::TINT8 }: ssa::OP_MOD8,
    OpAndType { op: ir::OMOD, etype: types::TUINT8 }: ssa::OP_MOD8U,
    OpAndType { op: ir::OMOD, etype: types::TINT16 }: ssa::OP_MOD16,
    OpAndType { op: ir::OMOD, etype: types::TUINT16 }: ssa::OP_MOD16U,
    OpAndType { op: ir::OMOD, etype: types::TINT32 }: ssa::OP_MOD32,
    OpAndType { op: ir::OMOD, etype: types::TUINT32 }: ssa::OP_MOD32U,
    OpAndType { op: ir::OMOD, etype: types::TINT64 }: ssa::OP_MOD64,
    OpAndType { op: ir::OMOD, etype: types::TUINT64 }: ssa::OP_MOD64U,
    OpAndType { op: ir::OAND, etype: types::TINT8 }: ssa::OP_AND8,
    OpAndType { op: ir::OAND, etype: types::TUINT8 }: ssa::OP_AND8,
    OpAndType { op: ir::OAND, etype: types::TINT16 }: ssa::OP_AND16,
    OpAndType { op: ir::OAND, etype: types::TUINT16 }: ssa::OP_AND16,
    OpAndType { op: ir::OAND, etype: types::TINT32 }: ssa::OP_AND32,
    OpAndType { op: ir::OAND, etype: types::TUINT32 }: ssa::OP_AND32,
    OpAndType { op: ir::OAND, etype: types::TINT64 }: ssa::OP_AND64,
    OpAndType { op: ir::OAND, etype: types::TUINT64 }: ssa::OP_AND64,
    OpAndType { op: ir::OOR, etype: types::TINT8 }: ssa::OP_OR8,
    OpAndType { op: ir::OOR, etype: types::TUINT8 }: ssa::OP_OR8,
    OpAndType { op: ir::OOR, etype: types::TINT16 }: ssa::OP_OR16,
    OpAndType { op: ir::OOR, etype: types::TUINT16 }: ssa::OP_OR16,
    OpAndType { op: ir::OOR, etype: types::TINT32 }: ssa::OP_OR32,
    OpAndType { op: ir::OOR, etype: types::TUINT32 }: ssa::OP_OR32,
    OpAndType { op: ir::OOR, etype: types::TINT64 }: ssa::OP_OR64,
    OpAndType { op: ir::OOR, etype: types::TUINT64 }: ssa::OP_OR64,
    OpAndType { op: ir::OXOR, etype: types::TINT8 }: ssa::OP_XOR8,
    OpAndType { op: ir::OXOR, etype: types::TUINT8 }: ssa::OP_XOR8,
    OpAndType { op: ir::OXOR, etype: types::TINT16 }: ssa::OP_XOR16,
    OpAndType { op: ir::OXOR, etype: types::TUINT16 }: ssa::OP_XOR16,
    OpAndType { op: ir::OXOR, etype: types::TINT32 }: ssa::OP_XOR32,
    OpAndType { op: ir::OXOR, etype: types::TUINT32 }: ssa::OP_XOR32,
    OpAndType { op: ir::OXOR, etype: types::TINT64 }: ssa::OP_XOR64,
    OpAndType { op: ir::OXOR, etype: types::TUINT64 }: ssa::OP_XOR64,
    OpAndType { op: ir::OEQ, etype: types::TBOOL }: ssa::OP_EQ_B,
    OpAndType { op: ir::OEQ, etype: types::TINT8 }: ssa::OP_EQ8,
    OpAndType { op: ir::OEQ, etype: types::TUINT8 }: ssa::OP_EQ8,
    OpAndType { op: ir::OEQ, etype: types::TINT16 }: ssa::OP_EQ16,
    OpAndType { op: ir::OEQ, etype: types::TUINT16 }: ssa::OP_EQ16,
    OpAndType { op: ir::OEQ, etype: types::TINT32 }: ssa::OP_EQ32,
    OpAndType { op: ir::OEQ, etype: types::TUINT32 }: ssa::OP_EQ32,
    OpAndType { op: ir::OEQ, etype: types::TINT64 }: ssa::OP_EQ64,
    OpAndType { op: ir::OEQ, etype: types::TUINT64 }: ssa::OP_EQ64,
    OpAndType { op: ir::OEQ, etype: types::TINTER }: ssa::OP_EQ_INTER,
    OpAndType { op: ir::OEQ, etype: types::TSLICE }: ssa::OP_EQ_SLICE,
    OpAndType { op: ir::OEQ, etype: types::TFUNC }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TMAP }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TCHAN }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TPTR }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TUINTPTR }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TUNSAFEPTR }: ssa::OP_EQ_PTR,
    OpAndType { op: ir::OEQ, etype: types::TFLOAT64 }: ssa::OP_EQ64_F,
    OpAndType { op: ir::OEQ, etype: types::TFLOAT32 }: ssa::OP_EQ32_F,
    OpAndType { op: ir::ONE, etype: types::TBOOL }: ssa::OP_NEQ_B,
    OpAndType { op: ir::ONE, etype: types::TINT8 }: ssa::OP_NEQ8,
    OpAndType { op: ir::ONE, etype: types::TUINT8 }: ssa::OP_NEQ8,
    OpAndType { op: ir::ONE, etype: types::TINT16 }: ssa::OP_NEQ16,
    OpAndType { op: ir::ONE, etype: types::TUINT16 }: ssa::OP_NEQ16,
    OpAndType { op: ir::ONE, etype: types::TINT32 }: ssa::OP_NEQ32,
    OpAndType { op: ir::ONE, etype: types::TUINT32 }: ssa::OP_NEQ32,
    OpAndType { op: ir::ONE, etype: types::TINT64 }: ssa::OP_NEQ64,
    OpAndType { op: ir::ONE, etype: types::TUINT64 }: ssa::OP_NEQ64,
    OpAndType { op: ir::ONE, etype: types::TINTER }: ssa::OP_NEQ_INTER,
    OpAndType { op: ir::ONE, etype: types::TSLICE }: ssa::OP_NEQ_SLICE,
    OpAndType { op: ir::ONE, etype: types::TFUNC }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TMAP }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TCHAN }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TPTR }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TUINTPTR }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TUNSAFEPTR }: ssa::OP_NEQ_PTR,
    OpAndType { op: ir::ONE, etype: types::TFLOAT64 }: ssa::OP_NEQ64_F,
    OpAndType { op: ir::ONE, etype: types::TFLOAT32 }: ssa::OP_NEQ32_F,
    OpAndType { op: ir::OLT, etype: types::TINT8 }: ssa::OP_LESS8,
    OpAndType { op: ir::OLT, etype: types::TUINT8 }: ssa::OP_LESS8_U,
    OpAndType { op: ir::OLT, etype: types::TINT16 }: ssa::OP_LESS16,
    OpAndType { op: ir::OLT, etype: types::TUINT16 }: ssa::OP_LESS16_U,
    OpAndType { op: ir::OLT, etype: types::TINT32 }: ssa::OP_LESS32,
    OpAndType { op: ir::OLT, etype: types::TUINT32 }: ssa::OP_LESS32_U,
    OpAndType { op: ir::OLT, etype: types::TINT64 }: ssa::OP_LESS64,
    OpAndType { op: ir::OLT, etype: types::TUINT64 }: ssa::OP_LESS64_U,
    OpAndType { op: ir::OLT, etype: types::TFLOAT64 }: ssa::OP_LESS64_F,
    OpAndType { op: ir::OLT, etype: types::TFLOAT32 }: ssa::OP_LESS32_F,
    OpAndType { op: ir::OLE, etype: types::TINT8 }: ssa::OP_LEQ8,
    OpAndType { op: ir::OLE, etype: types::TUINT8 }: ssa::OP_LEQ8_U,
    OpAndType { op: ir::OLE, etype: types::TINT16 }: ssa::OP_LEQ16,
    OpAndType { op: ir::OLE, etype: types::TUINT16 }: ssa::OP_LEQ16_U,
    OpAndType { op: ir::OLE, etype: types::TINT32 }: ssa::OP_LEQ32,
    OpAndType { op: ir::OLE, etype: types::TUINT32 }: ssa::OP_LEQ32_U,
    OpAndType { op: ir::OLE, etype: types::TINT64 }: ssa::OP_LEQ64,
    OpAndType { op: ir::OLE, etype: types::TUINT64 }: ssa::OP_LEQ64_U,
    OpAndType { op: ir::OLE, etype: types::TFLOAT64 }: ssa::OP_LEQ64_F,
    OpAndType { op: ir::OLE, etype: types::TFLOAT32 }: ssa::OP_LEQ32_F,
}

function (s: &State_inner).concrete_etype(mutable t: &types::Type) -> types::Kind {
    let e = t.kind()
    when e is {
        types::TINT => {
            if s.config.ptr_size == 8 {
                return types::TINT64
            }
            return types::TINT32
        }
        types::TUINT => {
            if s.config.ptr_size == 8 {
                return types::TUINT64
            }
            return types::TUINT32
        }
        types::TUINTPTR => {
            if s.config.ptr_size == 8 {
                return types::TUINT64
            }
            return types::TUINT32
        }
        _ => {
            return e
        }
    }
}

function (mutable s: &State_inner).ssa_op(op: ir::Op, t: &types::Type) -> ssa::Op {
    let etype = s.concrete_etype(t)
    let (x, ok) = op_to_ssa[OpAndType { op: op, etype: etype }]
    if not ok {
        s.fatalf("unhandled binary op %v %s", op, etype)
    }
    return x
}

struct OpAndTwoTypes {
    op: ir::Op,
    etype1: types::Kind,
    etype2: types::Kind,
}

struct TwoTypes {
    etype1: types::Kind,
    etype2: types::Kind,
}

struct TwoOpsAndType {
    op1: ssa::Op,
    op2: ssa::Op,
    intermediate_type: types::Kind,
}

let fp_conv_op_to_ssa: {TwoTypes: TwoOpsAndType} = {
    TwoTypes { etype1: types::TINT8, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_SIGN_EXT8TO32, op2: ssa::OP_CVT32TO32_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT16, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_SIGN_EXT16TO32, op2: ssa::OP_CVT32TO32_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT32, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT32TO32_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT64, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT64TO32_F, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TINT8, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_SIGN_EXT8TO32, op2: ssa::OP_CVT32TO64_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT16, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_SIGN_EXT16TO32, op2: ssa::OP_CVT32TO64_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT32, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT32TO64_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TINT64, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT64TO64_F, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TINT8 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32, op2: ssa::OP_TRUNC32TO8, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TINT16 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32, op2: ssa::OP_TRUNC32TO16, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TINT32 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32, op2: ssa::OP_COPY, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TINT64 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO64, op2: ssa::OP_COPY, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TINT8 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32, op2: ssa::OP_TRUNC32TO8, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TINT16 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32, op2: ssa::OP_TRUNC32TO16, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TINT32 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32, op2: ssa::OP_COPY, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TINT64 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO64, op2: ssa::OP_COPY, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TUINT8, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT8TO32, op2: ssa::OP_CVT32TO32_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TUINT16, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT16TO32, op2: ssa::OP_CVT32TO32_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TUINT32, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT32TO64, op2: ssa::OP_CVT64TO32_F, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TUINT64, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_INVALID, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TUINT8, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT8TO32, op2: ssa::OP_CVT32TO64_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TUINT16, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT16TO32, op2: ssa::OP_CVT32TO64_F, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TUINT32, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_ZERO_EXT32TO64, op2: ssa::OP_CVT64TO64_F, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TUINT64, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_INVALID, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT8 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32, op2: ssa::OP_TRUNC32TO8, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT16 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32, op2: ssa::OP_TRUNC32TO16, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT32 }: TwoOpsAndType { op1: ssa::OP_INVALID, op2: ssa::OP_COPY, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT64 }: TwoOpsAndType { op1: ssa::OP_INVALID, op2: ssa::OP_COPY, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT8 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32, op2: ssa::OP_TRUNC32TO8, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT16 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32, op2: ssa::OP_TRUNC32TO16, intermediate_type: types::TINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT32 }: TwoOpsAndType { op1: ssa::OP_INVALID, op2: ssa::OP_COPY, intermediate_type: types::TINT64 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT64 }: TwoOpsAndType { op1: ssa::OP_INVALID, op2: ssa::OP_COPY, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32_F, op2: ssa::OP_COPY, intermediate_type: types::TFLOAT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_ROUND64_F, op2: ssa::OP_COPY, intermediate_type: types::TFLOAT64 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_ROUND32_F, op2: ssa::OP_COPY, intermediate_type: types::TFLOAT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO64_F, op2: ssa::OP_COPY, intermediate_type: types::TFLOAT64 },
}

// this map is used only for 32-bit arch, and only includes the difference
// on 32-bit arch, don't use int64<->float conversion for uint32
let fp_conv_op_to_ssa32: {TwoTypes: TwoOpsAndType} = {
    TwoTypes { etype1: types::TUINT32, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT32_UTO32_F, intermediate_type: types::TUINT32 },
    TwoTypes { etype1: types::TUINT32, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT32_UTO64_F, intermediate_type: types::TUINT32 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT32 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO32_U, op2: ssa::OP_COPY, intermediate_type: types::TUINT32 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT32 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO32_U, op2: ssa::OP_COPY, intermediate_type: types::TUINT32 },
}

// uint64<->float conversions, only on machines that have instructions for that
let uint64fp_conv_op_to_ssa: {TwoTypes: TwoOpsAndType} = {
    TwoTypes { etype1: types::TUINT64, etype2: types::TFLOAT32 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT64_UTO32_F, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TUINT64, etype2: types::TFLOAT64 }: TwoOpsAndType { op1: ssa::OP_COPY, op2: ssa::OP_CVT64_UTO64_F, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TFLOAT32, etype2: types::TUINT64 }: TwoOpsAndType { op1: ssa::OP_CVT32_FTO64_U, op2: ssa::OP_COPY, intermediate_type: types::TUINT64 },
    TwoTypes { etype1: types::TFLOAT64, etype2: types::TUINT64 }: TwoOpsAndType { op1: ssa::OP_CVT64_FTO64_U, op2: ssa::OP_COPY, intermediate_type: types::TUINT64 },
}

let shift_op_to_ssa: {OpAndTwoTypes: ssa::Op} = {
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT8, etype2: types::TUINT8 }: ssa::OP_LSH8X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT8, etype2: types::TUINT8 }: ssa::OP_LSH8X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT8, etype2: types::TUINT16 }: ssa::OP_LSH8X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT8, etype2: types::TUINT16 }: ssa::OP_LSH8X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT8, etype2: types::TUINT32 }: ssa::OP_LSH8X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT8, etype2: types::TUINT32 }: ssa::OP_LSH8X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT8, etype2: types::TUINT64 }: ssa::OP_LSH8X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT8, etype2: types::TUINT64 }: ssa::OP_LSH8X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT16, etype2: types::TUINT8 }: ssa::OP_LSH16X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT16, etype2: types::TUINT8 }: ssa::OP_LSH16X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT16, etype2: types::TUINT16 }: ssa::OP_LSH16X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT16, etype2: types::TUINT16 }: ssa::OP_LSH16X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT16, etype2: types::TUINT32 }: ssa::OP_LSH16X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT16, etype2: types::TUINT32 }: ssa::OP_LSH16X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT16, etype2: types::TUINT64 }: ssa::OP_LSH16X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT16, etype2: types::TUINT64 }: ssa::OP_LSH16X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT32, etype2: types::TUINT8 }: ssa::OP_LSH32X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT32, etype2: types::TUINT8 }: ssa::OP_LSH32X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT32, etype2: types::TUINT16 }: ssa::OP_LSH32X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT32, etype2: types::TUINT16 }: ssa::OP_LSH32X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT32, etype2: types::TUINT32 }: ssa::OP_LSH32X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT32, etype2: types::TUINT32 }: ssa::OP_LSH32X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT32, etype2: types::TUINT64 }: ssa::OP_LSH32X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT32, etype2: types::TUINT64 }: ssa::OP_LSH32X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT64, etype2: types::TUINT8 }: ssa::OP_LSH64X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT64, etype2: types::TUINT8 }: ssa::OP_LSH64X8,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT64, etype2: types::TUINT16 }: ssa::OP_LSH64X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT64, etype2: types::TUINT16 }: ssa::OP_LSH64X16,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT64, etype2: types::TUINT32 }: ssa::OP_LSH64X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT64, etype2: types::TUINT32 }: ssa::OP_LSH64X32,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TINT64, etype2: types::TUINT64 }: ssa::OP_LSH64X64,
    OpAndTwoTypes { op: ir::OLSH, etype1: types::TUINT64, etype2: types::TUINT64 }: ssa::OP_LSH64X64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT8, etype2: types::TUINT8 }: ssa::OP_RSH8X8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT8, etype2: types::TUINT8 }: ssa::OP_RSH8_UX8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT8, etype2: types::TUINT16 }: ssa::OP_RSH8X16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT8, etype2: types::TUINT16 }: ssa::OP_RSH8_UX16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT8, etype2: types::TUINT32 }: ssa::OP_RSH8X32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT8, etype2: types::TUINT32 }: ssa::OP_RSH8_UX32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT8, etype2: types::TUINT64 }: ssa::OP_RSH8X64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT8, etype2: types::TUINT64 }: ssa::OP_RSH8_UX64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT16, etype2: types::TUINT8 }: ssa::OP_RSH16X8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT16, etype2: types::TUINT8 }: ssa::OP_RSH16_UX8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT16, etype2: types::TUINT16 }: ssa::OP_RSH16X16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT16, etype2: types::TUINT16 }: ssa::OP_RSH16_UX16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT16, etype2: types::TUINT32 }: ssa::OP_RSH16X32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT16, etype2: types::TUINT32 }: ssa::OP_RSH16_UX32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT16, etype2: types::TUINT64 }: ssa::OP_RSH16X64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT16, etype2: types::TUINT64 }: ssa::OP_RSH16_UX64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT32, etype2: types::TUINT8 }: ssa::OP_RSH32X8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT32, etype2: types::TUINT8 }: ssa::OP_RSH32_UX8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT32, etype2: types::TUINT16 }: ssa::OP_RSH32X16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT32, etype2: types::TUINT16 }: ssa::OP_RSH32_UX16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT32, etype2: types::TUINT32 }: ssa::OP_RSH32X32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT32, etype2: types::TUINT32 }: ssa::OP_RSH32_UX32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT32, etype2: types::TUINT64 }: ssa::OP_RSH32X64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT32, etype2: types::TUINT64 }: ssa::OP_RSH32_UX64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT64, etype2: types::TUINT8 }: ssa::OP_RSH64X8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT64, etype2: types::TUINT8 }: ssa::OP_RSH64_UX8,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT64, etype2: types::TUINT16 }: ssa::OP_RSH64X16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT64, etype2: types::TUINT16 }: ssa::OP_RSH64_UX16,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT64, etype2: types::TUINT32 }: ssa::OP_RSH64X32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT64, etype2: types::TUINT32 }: ssa::OP_RSH64_UX32,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TINT64, etype2: types::TUINT64 }: ssa::OP_RSH64X64,
    OpAndTwoTypes { op: ir::ORSH, etype1: types::TUINT64, etype2: types::TUINT64 }: ssa::OP_RSH64_UX64,
}

function (mutable s: &State_inner).ssa_shift_op(op: ir::Op, t: &types::Type, u: &types::Type) -> ssa::Op {
    let etype1 = s.concrete_etype(t)
    let etype2 = s.concrete_etype(u)
    let (x, ok) = shift_op_to_ssa[OpAndTwoTypes { op: op, etype1: etype1, etype2: etype2 }]
    if not ok {
        s.fatalf("unhandled shift op %v etype=%s/%s", op, etype1, etype2)
    }
    return x
}

function (mutable s: &State_inner).uintptr_constant(v: uint64) -> &ssa::Value {
    if s.config.ptr_size == 4 {
        return s.new_value0_i(ssa::OP_CONST32, types::types[types::TUINTPTR], v as int64)
    }
    return s.new_value0_i(ssa::OP_CONST64, types::types[types::TUINTPTR], v as int64)
}

function (mutable s: &State_inner).conv(n: ir::Node, mutable v: &ssa::Value, mutable ft: &types::Type, mutable tt: &types::Type) -> &ssa::Value {
    if ft.is_boolean() and tt.is_kind(types::TUINT8) {
        return s.new_value1(ssa::OP_CVT_BOOL_TO_UINT8, tt, v)
    }
    if ft.is_integer() and tt.is_integer() {
        let mutable op: ssa::Op = 0
        if tt.size() == ft.size() {
            op = ssa::OP_COPY
        } else if tt.size() < ft.size() {
            when 10 * ft.size() + tt.size() is {
                21 => {
                    op = ssa::OP_TRUNC16TO8
                }
                41 => {
                    op = ssa::OP_TRUNC32TO8
                }
                42 => {
                    op = ssa::OP_TRUNC32TO16
                }
                81 => {
                    op = ssa::OP_TRUNC64TO8
                }
                82 => {
                    op = ssa::OP_TRUNC64TO16
                }
                84 => {
                    op = ssa::OP_TRUNC64TO32
                }
                _ => {
                    s.fatalf("weird integer truncation %v -> %v", ft, tt)
                }
            }
        } else if ft.is_signed() {
            when 10 * ft.size() + tt.size() is {
                12 => {
                    op = ssa::OP_SIGN_EXT8TO16
                }
                14 => {
                    op = ssa::OP_SIGN_EXT8TO32
                }
                18 => {
                    op = ssa::OP_SIGN_EXT8TO64
                }
                24 => {
                    op = ssa::OP_SIGN_EXT16TO32
                }
                28 => {
                    op = ssa::OP_SIGN_EXT16TO64
                }
                48 => {
                    op = ssa::OP_SIGN_EXT32TO64
                }
                _ => {
                    s.fatalf("bad integer sign extension %v -> %v", ft, tt)
                }
            }
        } else {
            when 10 * ft.size() + tt.size() is {
                12 => {
                    op = ssa::OP_ZERO_EXT8TO16
                }
                14 => {
                    op = ssa::OP_ZERO_EXT8TO32
                }
                18 => {
                    op = ssa::OP_ZERO_EXT8TO64
                }
                24 => {
                    op = ssa::OP_ZERO_EXT16TO32
                }
                28 => {
                    op = ssa::OP_ZERO_EXT16TO64
                }
                48 => {
                    op = ssa::OP_ZERO_EXT32TO64
                }
                _ => {
                    s.fatalf("weird integer sign extension %v -> %v", ft, tt)
                }
            }
        }
        return s.new_value1(op, tt, v)
    }
    if ft.is_complex() and tt.is_complex() {
        let mutable op: ssa::Op = 0
        if ft.size() == tt.size() {
            when ft.size() is {
                8 => {
                    op = ssa::OP_ROUND32_F
                }
                16 => {
                    op = ssa::OP_ROUND64_F
                }
                _ => {
                    s.fatalf("weird complex conversion %v -> %v", ft, tt)
                }
            }
        } else if ft.size() == 8 and tt.size() == 16 {
            op = ssa::OP_CVT32_FTO64_F
        } else if ft.size() == 16 and tt.size() == 8 {
            op = ssa::OP_CVT64_FTO32_F
        } else {
            s.fatalf("weird complex conversion %v -> %v", ft, tt)
        }
        let ftp = types::float_for_complex(ft)
        let ttp = types::float_for_complex(tt)
        return s.new_value2(ssa::OP_COMPLEX_MAKE, tt, s.new_value_or_sf_call1(op, ttp, s.new_value1(ssa::OP_COMPLEX_REAL, ftp, v)), s.new_value_or_sf_call1(op, ttp, s.new_value1(ssa::OP_COMPLEX_IMAG, ftp, v)))
    }
    if tt.is_complex() {
        let et = types::float_for_complex(tt)
        v = s.conv(n, v, ft, et)
        return s.new_value2(ssa::OP_COMPLEX_MAKE, tt, v, s.zero_val(et))
    }
    if ft.is_float() or tt.is_float() {
        let cft = s.concrete_etype(ft)
        let ctt = s.concrete_etype(tt)
        let (mutable conv, ok) = fp_conv_op_to_ssa[TwoTypes { etype1: cft, etype2: ctt }]
        if ctt == types::TUINT32 and ft.is_float() and not base::convert_hash.match_pos_with_info(n.pos(), "U", nil) {
            conv.op1 = ssa::OP_CVT64_FTO64
            if cft == types::TFLOAT32 {
                conv.op1 = ssa::OP_CVT32_FTO64
            }
            conv.op2 = ssa::OP_TRUNC64TO32
        }
        if s.config.reg_size == 4 and arch.link_arch.arch.family != sys::MIPS and not s.soft_float {
            {
                let (conv1, ok1) = fp_conv_op_to_ssa32[TwoTypes { etype1: s.concrete_etype(ft), etype2: s.concrete_etype(tt) }]
                if ok1 {
                    conv = conv1
                }
            }
        }
        if arch.link_arch.arch.family == sys::ARM64 or arch.link_arch.arch.family == sys::WASM or arch.link_arch.arch.family == sys::S390_X or s.soft_float {
            {
                let (conv1, ok1) = uint64fp_conv_op_to_ssa[TwoTypes { etype1: s.concrete_etype(ft), etype2: s.concrete_etype(tt) }]
                if ok1 {
                    conv = conv1
                }
            }
        }
        if arch.link_arch.arch.family == sys::MIPS and not s.soft_float {
            if ft.size() == 4 and ft.is_integer() and not ft.is_signed() {
                if tt.size() == 4 {
                    return s.uint32_tofloat32(n, v, ft, tt)
                }
                if tt.size() == 8 {
                    return s.uint32_tofloat64(n, v, ft, tt)
                }
            } else if tt.size() == 4 and tt.is_integer() and not tt.is_signed() {
                if ft.size() == 4 {
                    return s.float32_to_uint32(n, v, ft, tt)
                }
                if ft.size() == 8 {
                    return s.float64_to_uint32(n, v, ft, tt)
                }
            }
        }
        if not ok {
            s.fatalf("weird float conversion %v -> %v", ft, tt)
        }
        let op1 = conv.op1
        let op2 = conv.op2
        let it = conv.intermediate_type
        if op1 != ssa::OP_INVALID and op2 != ssa::OP_INVALID {
            if op1 == ssa::OP_COPY {
                if op2 == ssa::OP_COPY {
                    return v
                }
                return s.new_value_or_sf_call1(op2, tt, v)
            }
            if op2 == ssa::OP_COPY {
                return s.new_value_or_sf_call1(op1, tt, v)
            }
            return s.new_value_or_sf_call1(op2, tt, s.new_value_or_sf_call1(op1, types::types[it], v))
        }
        if ft.is_integer() {
            if tt.size() == 4 {
                return s.uint64_tofloat32(n, v, ft, tt)
            }
            if tt.size() == 8 {
                return s.uint64_tofloat64(n, v, ft, tt)
            }
            s.fatalf("weird unsigned integer to float conversion %v -> %v", ft, tt)
        }
        if ft.size() == 4 {
            when tt.size() is {
                8 => {
                    return s.float32_to_uint64(n, v, ft, tt)
                }
                4 | 2 | 1 => {
                    return s.float32_to_uint32(n, v, ft, tt)
                }
            }
        }
        if ft.size() == 8 {
            when tt.size() is {
                8 => {
                    return s.float64_to_uint64(n, v, ft, tt)
                }
                4 | 2 | 1 => {
                    return s.float64_to_uint32(n, v, ft, tt)
                }
            }
        }
        s.fatalf("weird float to unsigned integer conversion %v -> %v", ft, tt)
        return nil
    }
    s.fatalf("unhandled OCONV %s -> %s", ft.kind(), tt.kind())
    return nil
}

// State.expr converts the expression n to ssa, adds it to s and returns the ssa result.
function (mutable s: &State_inner).expr(n: ir::Node) -> &ssa::Value {
    return s.expr_check_ptr(n, true)
}

function (mutable s: &State_inner).expr_check_ptr(n: ir::Node, check_ptr_ok: boolean) -> &ssa::Value {
    if ir::has_unique_pos(n) {
        s.push_line(n.pos())
        defer s.pop_line()
    }
    s.stmt_list(n.init())
    when n.op() is {
        ir::OBYTES2_STRTMP => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            let slice = s.expr(n.x)
            let ptr = s.new_value1(ssa::OP_SLICE_PTR, s.f.config.types.byte_ptr, slice)
            let len = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], slice)
            return s.new_value2(ssa::OP_STRING_MAKE, n.type(), ptr, len)
        }
        ir::OSTR2_BYTESTMP => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            let str = s.expr(n.x)
            let mutable ptr = s.new_value1(ssa::OP_STRING_PTR, s.f.config.types.byte_ptr, str)
            if not n.non_nil() {
                let cond = s.new_value2(ssa::OP_NEQ_PTR, types::types[types::TBOOL], ptr, s.const_nil(ptr.type))
                let zerobase = s.new_value1_a(ssa::OP_ADDR, ptr.type, ir::syms.zerobase, s.sb)
                ptr = s.ternary(cond, ptr, zerobase)
            }
            let len = s.new_value1(ssa::OP_STRING_LEN, types::types[types::TINT], str)
            return s.new_value3(ssa::OP_SLICE_MAKE, n.type(), ptr, len, len)
        }
        ir::OCFUNC => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let mutable aux = (assert_as<&ir::Name>(n.x)).linksym()
            if aux.attribute.abi() != obj::ABI_INTERNAL {
                s.fatalf("expected ABIInternal: %v", aux.attribute.abi())
            }
            return s.entry_new_value1_a(ssa::OP_ADDR, n.type(), aux, s.sb)
        }
        ir::ONAME => {
            let mutable n = assert_as<&ir::Name>(n)
            if n.class == ir::PFUNC {
                let sym = staticdata::func_linksym(n)
                return s.entry_new_value1_a(ssa::OP_ADDR, types::new_ptr(n.type()), sym, s.sb)
            }
            if s.can_ssa(n) {
                return s.variable(n, n.type())
            }
            return s.load(n.type(), s.addr(n))
        }
        ir::OLINKSYMOFFSET => {
            let mutable n = assert_as<&ir::LinksymOffsetExpr>(n)
            return s.load(n.type(), s.addr(n))
        }
        ir::ONIL => {
            let mutable n = assert_as<&ir::NilExpr>(n)
            let mutable t = n.type()
            when {
                t.is_slice() => {
                    return s.const_slice(t)
                }
                t.is_interface() => {
                    return s.const_interface(t)
                }
                _ => {
                    return s.const_nil(t)
                }
            }
        }
        ir::OLITERAL => {
            {
                let u = n.val()
                when u.kind() is {
                    constant::INT => {
                        let i = ir::int_val(n.type(), u)
                        when n.type().size() is {
                            1 => {
                                return s.const_int8(n.type(), i as int8)
                            }
                            2 => {
                                return s.const_int16(n.type(), i as int16)
                            }
                            4 => {
                                return s.const_int32(n.type(), i as int32)
                            }
                            8 => {
                                return s.const_int64(n.type(), i)
                            }
                            _ => {
                                s.fatalf("bad integer size %d", n.type().size())
                                return nil
                            }
                        }
                    }
                    constant::STRING => {
                        let i = constant::string_val(u)
                        if i == "" {
                            return s.const_empty_string(n.type())
                        }
                        return s.entry_new_value0_a(ssa::OP_CONST_STRING, n.type(), ssa::string_to_aux(i))
                    }
                    constant::BOOL => {
                        return s.const_bool(constant::bool_val(u))
                    }
                    constant::FLOAT => {
                        let (f, _) = constant::float64_val(u)
                        when n.type().size() is {
                            4 => {
                                return s.const_float32(n.type(), f)
                            }
                            8 => {
                                return s.const_float64(n.type(), f)
                            }
                            _ => {
                                s.fatalf("bad float size %d", n.type().size())
                                return nil
                            }
                        }
                    }
                    constant::COMPLEX => {
                        let (re, _) = constant::float64_val(constant::real(u))
                        let (im, _) = constant::float64_val(constant::imag(u))
                        when n.type().size() is {
                            8 => {
                                let pt = types::types[types::TFLOAT32]
                                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), s.const_float32(pt, re), s.const_float32(pt, im))
                            }
                            16 => {
                                let pt = types::types[types::TFLOAT64]
                                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), s.const_float64(pt, re), s.const_float64(pt, im))
                            }
                            _ => {
                                s.fatalf("bad complex size %d", n.type().size())
                                return nil
                            }
                        }
                    }
                    _ => {
                        s.fatalf("unhandled OLITERAL %v", u.kind())
                        return nil
                    }
                }
            }
        }
        ir::OCONVNOP => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            let mutable to = n.type()
            let mutable from = n.x.type()
            let x = s.expr(n.x)
            if to == from {
                return x
            }
            if to.is_ptr_shaped() != from.is_ptr_shaped() {
                return s.new_value2(ssa::OP_CONVERT, to, x, s.mem())
            }
            let v = s.new_value1(ssa::OP_COPY, to, x)
            if to.kind() == types::TFUNC and from.is_ptr_shaped() {
                return v
            }
            if from.kind() == to.kind() {
                return v
            }
            if (to.is_unsafe_ptr() and from.is_ptr_shaped()) or (from.is_unsafe_ptr() and to.is_ptr_shaped()) {
                if s.check_ptr_enabled and check_ptr_ok and to.is_ptr() and from.is_unsafe_ptr() {
                    s.check_ptr_alignment(n, v, nil)
                }
                return v
            }
            let mt = types::new_ptr(reflectdata::map_type())
            if to.kind() == types::TMAP and from == mt {
                return v
            }
            types::calc_size(from)
            types::calc_size(to)
            if from.size() != to.size() {
                s.fatalf("CONVNOP width mismatch %v (%d) -> %v (%d)\n", from, from.size(), to, to.size())
                return nil
            }
            if etypesign(from.kind()) != etypesign(to.kind()) {
                s.fatalf("CONVNOP sign mismatch %v (%s) -> %v (%s)\n", from, from.kind(), to, to.kind())
                return nil
            }
            if base::flag.cfg.instrumenting {
                return v
            }
            if etypesign(from.kind()) == 0 {
                s.fatalf("CONVNOP unrecognized non-integer %v -> %v\n", from, to)
                return nil
            }
            return v
        }
        ir::OCONV => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            let x = s.expr(n.x)
            return s.conv(n, x, n.x.type(), n.type())
        }
        ir::ODOTTYPE => {
            let n = assert_as<&ir::TypeAssertExpr>(n)
            let (res, _) = s.dottype(n, false)
            return res
        }
        ir::ODYNAMICDOTTYPE => {
            let n = assert_as<&ir::DynamicTypeAssertExpr>(n)
            let (res, _) = s.dynamic_dottype(n, false)
            return res
        }
        ir::OLT | ir::OEQ | ir::ONE | ir::OLE | ir::OGE | ir::OGT => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let mutable a = s.expr(n.x)
            let mutable b = s.expr(n.y)
            if n.x.type().is_complex() {
                let pt = types::float_for_complex(n.x.type())
                let op = s.ssa_op(ir::OEQ, pt)
                let r = s.new_value_or_sf_call2(op, types::types[types::TBOOL], s.new_value1(ssa::OP_COMPLEX_REAL, pt, a), s.new_value1(ssa::OP_COMPLEX_REAL, pt, b))
                let i = s.new_value_or_sf_call2(op, types::types[types::TBOOL], s.new_value1(ssa::OP_COMPLEX_IMAG, pt, a), s.new_value1(ssa::OP_COMPLEX_IMAG, pt, b))
                let c = s.new_value2(ssa::OP_AND_B, types::types[types::TBOOL], r, i)
                when n.op() is {
                    ir::OEQ => {
                        return c
                    }
                    ir::ONE => {
                        return s.new_value1(ssa::OP_NOT, types::types[types::TBOOL], c)
                    }
                    _ => {
                        s.fatalf("ordered complex compare %v", n.op())
                    }
                }
            }
            let mutable op = n.op()
            when op is {
                ir::OGE => {
                    (op, a, b) = (ir::OLE, b, a)
                }
                ir::OGT => {
                    (op, a, b) = (ir::OLT, b, a)
                }
            }
            if n.x.type().is_float() {
                return s.new_value_or_sf_call2(s.ssa_op(op, n.x.type()), types::types[types::TBOOL], a, b)
            }
            return s.new_value2(s.ssa_op(op, n.x.type()), types::types[types::TBOOL], a, b)
        }
        ir::OMUL => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            if n.type().is_complex() {
                let mulop = ssa::OP_MUL64_F
                let addop = ssa::OP_ADD64_F
                let subop = ssa::OP_SUB64_F
                let pt = types::float_for_complex(n.type())
                let wt = types::types[types::TFLOAT64]
                let mutable areal = s.new_value1(ssa::OP_COMPLEX_REAL, pt, a)
                let mutable breal = s.new_value1(ssa::OP_COMPLEX_REAL, pt, b)
                let mutable aimag = s.new_value1(ssa::OP_COMPLEX_IMAG, pt, a)
                let mutable bimag = s.new_value1(ssa::OP_COMPLEX_IMAG, pt, b)
                if pt != wt {
                    areal = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, areal)
                    breal = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, breal)
                    aimag = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, aimag)
                    bimag = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, bimag)
                }
                let mutable xreal = s.new_value_or_sf_call2(subop, wt, s.new_value_or_sf_call2(mulop, wt, areal, breal), s.new_value_or_sf_call2(mulop, wt, aimag, bimag))
                let mutable ximag = s.new_value_or_sf_call2(addop, wt, s.new_value_or_sf_call2(mulop, wt, areal, bimag), s.new_value_or_sf_call2(mulop, wt, aimag, breal))
                if pt != wt {
                    xreal = s.new_value_or_sf_call1(ssa::OP_CVT64_FTO32_F, pt, xreal)
                    ximag = s.new_value_or_sf_call1(ssa::OP_CVT64_FTO32_F, pt, ximag)
                }
                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), xreal, ximag)
            }
            if n.type().is_float() {
                return s.new_value_or_sf_call2(s.ssa_op(n.op(), n.type()), a.type, a, b)
            }
            return s.new_value2(s.ssa_op(n.op(), n.type()), a.type, a, b)
        }
        ir::ODIV => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            if n.type().is_complex() {
                let mulop = ssa::OP_MUL64_F
                let addop = ssa::OP_ADD64_F
                let subop = ssa::OP_SUB64_F
                let divop = ssa::OP_DIV64_F
                let pt = types::float_for_complex(n.type())
                let wt = types::types[types::TFLOAT64]
                let mutable areal = s.new_value1(ssa::OP_COMPLEX_REAL, pt, a)
                let mutable breal = s.new_value1(ssa::OP_COMPLEX_REAL, pt, b)
                let mutable aimag = s.new_value1(ssa::OP_COMPLEX_IMAG, pt, a)
                let mutable bimag = s.new_value1(ssa::OP_COMPLEX_IMAG, pt, b)
                if pt != wt {
                    areal = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, areal)
                    breal = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, breal)
                    aimag = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, aimag)
                    bimag = s.new_value_or_sf_call1(ssa::OP_CVT32_FTO64_F, wt, bimag)
                }
                let denom = s.new_value_or_sf_call2(addop, wt, s.new_value_or_sf_call2(mulop, wt, breal, breal), s.new_value_or_sf_call2(mulop, wt, bimag, bimag))
                let mutable xreal = s.new_value_or_sf_call2(addop, wt, s.new_value_or_sf_call2(mulop, wt, areal, breal), s.new_value_or_sf_call2(mulop, wt, aimag, bimag))
                let mutable ximag = s.new_value_or_sf_call2(subop, wt, s.new_value_or_sf_call2(mulop, wt, aimag, breal), s.new_value_or_sf_call2(mulop, wt, areal, bimag))
                xreal = s.new_value_or_sf_call2(divop, wt, xreal, denom)
                ximag = s.new_value_or_sf_call2(divop, wt, ximag, denom)
                if pt != wt {
                    xreal = s.new_value_or_sf_call1(ssa::OP_CVT64_FTO32_F, pt, xreal)
                    ximag = s.new_value_or_sf_call1(ssa::OP_CVT64_FTO32_F, pt, ximag)
                }
                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), xreal, ximag)
            }
            if n.type().is_float() {
                return s.new_value_or_sf_call2(s.ssa_op(n.op(), n.type()), a.type, a, b)
            }
            return s.int_divide(n, a, b)
        }
        ir::OMOD => {
            let n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            return s.int_divide(n, a, b)
        }
        ir::OADD | ir::OSUB => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            if n.type().is_complex() {
                let pt = types::float_for_complex(n.type())
                let op = s.ssa_op(n.op(), pt)
                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), s.new_value_or_sf_call2(op, pt, s.new_value1(ssa::OP_COMPLEX_REAL, pt, a), s.new_value1(ssa::OP_COMPLEX_REAL, pt, b)), s.new_value_or_sf_call2(op, pt, s.new_value1(ssa::OP_COMPLEX_IMAG, pt, a), s.new_value1(ssa::OP_COMPLEX_IMAG, pt, b)))
            }
            if n.type().is_float() {
                return s.new_value_or_sf_call2(s.ssa_op(n.op(), n.type()), a.type, a, b)
            }
            return s.new_value2(s.ssa_op(n.op(), n.type()), a.type, a, b)
        }
        ir::OAND | ir::OOR | ir::OXOR => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            return s.new_value2(s.ssa_op(n.op(), n.type()), a.type, a, b)
        }
        ir::OANDNOT => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let mutable b = s.expr(n.y)
            b = s.new_value1(s.ssa_op(ir::OBITNOT, b.type), b.type, b)
            return s.new_value2(s.ssa_op(ir::OAND, n.type()), a.type, a, b)
        }
        ir::OLSH | ir::ORSH => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let a = s.expr(n.x)
            let b = s.expr(n.y)
            let mutable bt = b.type
            if bt.is_signed() {
                let cmp = s.new_value2(s.ssa_op(ir::OLE, bt), types::types[types::TBOOL], s.zero_val(bt), b)
                s.check(cmp, ir::syms.panicshift)
                bt = bt.to_unsigned()
            }
            return s.new_value2(s.ssa_shift_op(n.op(), n.type(), bt), a.type, a, b)
        }
        ir::OANDAND | ir::OOROR => {
            let mutable n = assert_as<&ir::LogicalExpr>(n)
            let el = s.expr(n.x)
            s.vars[n] = el
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_IF
            b.set_control(el)
            let b_right = s.f.new_block(ssa::BLOCK_PLAIN)
            let b_result = s.f.new_block(ssa::BLOCK_PLAIN)
            if n.op() == ir::OANDAND {
                b.add_edge_to(b_right)
                b.add_edge_to(b_result)
            } else if n.op() == ir::OOROR {
                b.add_edge_to(b_result)
                b.add_edge_to(b_right)
            }
            s.start_block(b_right)
            let er = s.expr(n.y)
            s.vars[n] = er
            b = s.end_block()
            b.add_edge_to(b_result)
            s.start_block(b_result)
            return s.variable(n, types::types[types::TBOOL])
        }
        ir::OCOMPLEX => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let r = s.expr(n.x)
            let i = s.expr(n.y)
            return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), r, i)
        }
        ir::ONEG => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            if n.type().is_complex() {
                let tp = types::float_for_complex(n.type())
                let negop = s.ssa_op(n.op(), tp)
                return s.new_value2(ssa::OP_COMPLEX_MAKE, n.type(), s.new_value1(negop, tp, s.new_value1(ssa::OP_COMPLEX_REAL, tp, a)), s.new_value1(negop, tp, s.new_value1(ssa::OP_COMPLEX_IMAG, tp, a)))
            }
            return s.new_value1(s.ssa_op(n.op(), n.type()), a.type, a)
        }
        ir::ONOT | ir::OBITNOT => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            return s.new_value1(s.ssa_op(n.op(), n.type()), a.type, a)
        }
        ir::OIMAG | ir::OREAL => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            return s.new_value1(s.ssa_op(n.op(), n.x.type()), n.type(), a)
        }
        ir::OPLUS => {
            let n = assert_as<&ir::UnaryExpr>(n)
            return s.expr(n.x)
        }
        ir::OADDR => {
            let n = assert_as<&ir::AddrExpr>(n)
            return s.addr(n.x)
        }
        ir::ORESULT => {
            let mutable n = assert_as<&ir::ResultExpr>(n)
            if s.prev_call == nil or (s.prev_call.op != ssa::OP_STATIC_LE_CALL and s.prev_call.op != ssa::OP_INTER_LE_CALL and s.prev_call.op != ssa::OP_CLOSURE_LE_CALL) {
                panic("Expected to see a previous call")
            }
            let which = n.index
            if which == -1 {
                panic(fmt::errorf("ORESULT %v does not match call %s", n, s.prev_call))
            }
            return s.result_of_call(s.prev_call, which, n.type())
        }
        ir::ODEREF => {
            let mutable n = assert_as<&ir::StarExpr>(n)
            let p = s.expr_ptr(n.x, n.bounded(), n.pos())
            return s.load(n.type(), p)
        }
        ir::ODOT => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            if n.x.op() == ir::OSTRUCTLIT {
                if not ir::is_zero(n.x) {
                    s.fatalf("literal with nonzero value in SSA: %v", n.x)
                }
                return s.zero_val(n.type())
            }
            if ir::is_addressable(n) and not s.can_ssa(n) {
                let p = s.addr(n)
                return s.load(n.type(), p)
            }
            let v = s.expr(n.x)
            return s.new_value1_i(ssa::OP_STRUCT_SELECT, n.type(), field_idx(n) as int64, v)
        }
        ir::ODOTPTR => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            let mutable p = s.expr_ptr(n.x, n.bounded(), n.pos())
            p = s.new_value1_i(ssa::OP_OFF_PTR, types::new_ptr(n.type()), n.offset(), p)
            return s.load(n.type(), p)
        }
        ir::OINDEX => {
            let mutable n = assert_as<&ir::IndexExpr>(n)
            when {
                n.x.type().is_string() => {
                    if n.bounded() and ir::is_const(n.x, constant::STRING) and ir::is_const(n.index, constant::INT) {
                        return s.new_value0_i(ssa::OP_CONST8, types::types[types::TUINT8], ir::string_val(n.x)[ir::int64_val(n.index)] as int8 as int64)
                    }
                    let a = s.expr(n.x)
                    let mutable i = s.expr(n.index)
                    let len = s.new_value1(ssa::OP_STRING_LEN, types::types[types::TINT], a)
                    i = s.bounds_check(i, len, ssa::BOUNDS_INDEX, n.bounded())
                    let ptrtyp = s.f.config.types.byte_ptr
                    let mutable ptr = s.new_value1(ssa::OP_STRING_PTR, ptrtyp, a)
                    if ir::is_const(n.index, constant::INT) {
                        ptr = s.new_value1_i(ssa::OP_OFF_PTR, ptrtyp, ir::int64_val(n.index), ptr)
                    } else {
                        ptr = s.new_value2(ssa::OP_ADD_PTR, ptrtyp, ptr, i)
                    }
                    return s.load(types::types[types::TUINT8], ptr)
                }
                n.x.type().is_slice() => {
                    let p = s.addr(n)
                    return s.load(n.x.type().elem(), p)
                }
                n.x.type().is_array() => {
                    if ssa::can_ssa(n.x.type()) {
                        let bound = n.x.type().num_elem()
                        let a = s.expr(n.x)
                        let i = s.expr(n.index)
                        let len = s.const_int(types::types[types::TINT], bound)
                        if bound == 0 {
                            s.bounds_check(i, len, ssa::BOUNDS_INDEX, false)
                            return s.load(n.type(), s.const_nil(n.type().ptr_to()))
                        }
                        s.bounds_check(i, len, ssa::BOUNDS_INDEX, n.bounded())
                        return s.new_value1_i(ssa::OP_ARRAY_SELECT, n.type(), 0, a)
                    }
                    let p = s.addr(n)
                    return s.load(n.x.type().elem(), p)
                }
                _ => {
                    s.fatalf("bad type for index %v", n.x.type())
                    return nil
                }
            }
        }
        ir::OLEN | ir::OCAP => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            let mutable t = n.x.type()
            when {
                t.is_slice() => {
                    let mutable op = ssa::OP_SLICE_LEN
                    if n.op() == ir::OCAP {
                        op = ssa::OP_SLICE_CAP
                    }
                    return s.new_value1(op, types::types[types::TINT], a)
                }
                t.is_string() => {
                    return s.new_value1(ssa::OP_STRING_LEN, types::types[types::TINT], a)
                }
                t.is_map() | t.is_chan() => {
                    return s.reference_type_builtin(n, a)
                }
                t.is_array() => {
                    return s.const_int(types::types[types::TINT], t.num_elem())
                }
                t.is_ptr() and t.elem().is_array() => {
                    return s.const_int(types::types[types::TINT], t.elem().num_elem())
                }
                _ => {
                    s.fatalf("bad type in len/cap: %v", t)
                    return nil
                }
            }
        }
        ir::OSPTR => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            if n.x.type().is_slice() {
                if n.bounded() {
                    return s.new_value1(ssa::OP_SLICE_PTR, n.type(), a)
                }
                return s.new_value1(ssa::OP_SLICE_PTR_UNCHECKED, n.type(), a)
            } else {
                return s.new_value1(ssa::OP_STRING_PTR, n.type(), a)
            }
        }
        ir::OITAB => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            return s.new_value1(ssa::OP_I_TAB, n.type(), a)
        }
        ir::OIDATA => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            let a = s.expr(n.x)
            return s.new_value1(ssa::OP_I_DATA, n.type(), a)
        }
        ir::OMAKEFACE => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let tab = s.expr(n.x)
            let data = s.expr(n.y)
            return s.new_value2(ssa::OP_I_MAKE, n.type(), tab, data)
        }
        ir::OSLICEHEADER => {
            let mutable n = assert_as<&ir::SliceHeaderExpr>(n)
            let p = s.expr(n.ptr)
            let l = s.expr(n.len)
            let c = s.expr(n.cap)
            return s.new_value3(ssa::OP_SLICE_MAKE, n.type(), p, l, c)
        }
        ir::OSTRINGHEADER => {
            let mutable n = assert_as<&ir::StringHeaderExpr>(n)
            let p = s.expr(n.ptr)
            let l = s.expr(n.len)
            return s.new_value2(ssa::OP_STRING_MAKE, n.type(), p, l)
        }
        ir::OSLICE | ir::OSLICEARR | ir::OSLICE3 | ir::OSLICE3_ARR => {
            let mutable n = assert_as<&ir::SliceExpr>(n)
            let check = s.check_ptr_enabled and n.op() == ir::OSLICE3_ARR and n.x.op() == ir::OCONVNOP and (assert_as<&ir::ConvExpr>(n.x)).x.type().is_unsafe_ptr()
            let v = s.expr_check_ptr(n.x, not check)
            let mutable i: &ssa::Value = nil
            let mutable j: &ssa::Value = nil
            let mutable k: &ssa::Value = nil
            if n.low != nil {
                i = s.expr(n.low)
            }
            if n.high != nil {
                j = s.expr(n.high)
            }
            if n.max != nil {
                k = s.expr(n.max)
            }
            let (p, l, c) = s.slice(v, i, j, k, n.bounded())
            if check {
                s.check_ptr_alignment(assert_as<&ir::ConvExpr>(n.x), v, s.conv(n.max, k, k.type, types::types[types::TUINTPTR]))
            }
            return s.new_value3(ssa::OP_SLICE_MAKE, n.type(), p, l, c)
        }
        ir::OSLICESTR => {
            let mutable n = assert_as<&ir::SliceExpr>(n)
            let v = s.expr(n.x)
            let mutable i: &ssa::Value = nil
            let mutable j: &ssa::Value = nil
            if n.low != nil {
                i = s.expr(n.low)
            }
            if n.high != nil {
                j = s.expr(n.high)
            }
            let (p, l, _) = s.slice(v, i, j, nil, n.bounded())
            return s.new_value2(ssa::OP_STRING_MAKE, n.type(), p, l)
        }
        ir::OSLICE2_ARRPTR => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            let v = s.expr(n.x)
            let nelem = n.type().elem().num_elem()
            let arrlen = s.const_int(types::types[types::TINT], nelem)
            let cap = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], v)
            s.bounds_check(arrlen, cap, ssa::BOUNDS_CONVERT, false)
            let mutable op = ssa::OP_SLICE_PTR
            if nelem == 0 {
                op = ssa::OP_SLICE_PTR_UNCHECKED
            }
            return s.new_value1(op, n.type(), v)
        }
        ir::OCALLFUNC => {
            let n = assert_as<&ir::CallExpr>(n)
            if ir::is_intrinsic_call(n) {
                return s.intrinsic_call(n)
            }
            {
                return s.call_result(n, CALL_NORMAL)
            }
        }
        ir::OCALLINTER => {
            let n = assert_as<&ir::CallExpr>(n)
            return s.call_result(n, CALL_NORMAL)
        }
        ir::OGETG => {
            let mutable n = assert_as<&ir::CallExpr>(n)
            return s.new_value1(ssa::OP_GET_G, n.type(), s.mem())
        }
        ir::OGETCALLERSP => {
            let mutable n = assert_as<&ir::CallExpr>(n)
            return s.new_value1(ssa::OP_GET_CALLER_SP, n.type(), s.mem())
        }
        ir::OAPPEND => {
            return s.append(assert_as<&ir::CallExpr>(n), false)
        }
        ir::OMOVE2_HEAP => {
            return s.move2heap(assert_as<&ir::MoveToHeapExpr>(n))
        }
        ir::OMIN | ir::OMAX => {
            return s.min_max(assert_as<&ir::CallExpr>(n))
        }
        ir::OSTRUCTLIT | ir::OARRAYLIT => {
            let mutable n = assert_as<&ir::CompLitExpr>(n)
            if not ir::is_zero(n) {
                s.fatalf("literal with nonzero value in SSA: %v", n)
            }
            return s.zero_val(n.type())
        }
        ir::ONEW => {
            let mutable n = assert_as<&ir::UnaryExpr>(n)
            {
                let (mutable x, ok) = try_as<&ir::DynamicType>(n.x)
                if ok and x.op() == ir::ODYNAMICTYPE {
                    return s.new_object_non_specialized(n.type().elem(), s.expr(x.r_type))
                }
            }
            return s.new_object(n.type().elem())
        }
        ir::OUNSAFEADD => {
            let mutable n = assert_as<&ir::BinaryExpr>(n)
            let ptr = s.expr(n.x)
            let mutable len = s.expr(n.y)
            len = s.conv(n, len, len.type, types::types[types::TUINTPTR])
            return s.new_value2(ssa::OP_ADD_PTR, n.type(), ptr, len)
        }
        _ => {
            s.fatalf("unhandled expr %v", n.op())
            return nil
        }
    }
}

function (mutable s: &State_inner).result_of_call(c: &ssa::Value, which: int64, t: &types::Type) -> &ssa::Value {
    let mutable aux = assert_as<&ssa::AuxCall>(c.aux)
    let pa = aux.param_assignment_for_result(which)
    if pa.registers.length() == 0 and not ssa::can_ssa(t) {
        let addr = s.new_value1_i(ssa::OP_SELECT_N_ADDR, types::new_ptr(t), which, c)
        return s.raw_load(t, addr)
    }
    return s.new_value1_i(ssa::OP_SELECT_N, t, which, c)
}

function (mutable s: &State_inner).result_addr_of_call(c: &ssa::Value, which: int64, t: &types::Type) -> &ssa::Value {
    let mutable aux = assert_as<&ssa::AuxCall>(c.aux)
    let pa = aux.param_assignment_for_result(which)
    if pa.registers.length() == 0 {
        return s.new_value1_i(ssa::OP_SELECT_N_ADDR, types::new_ptr(t), which, c)
    }
    let (_, addr) = s.temp(c.pos, t)
    let rval = s.new_value1_i(ssa::OP_SELECT_N, t, which, c)
    s.vars[mem_var] = s.new_value3_apos(ssa::OP_STORE, types::type_mem, t, addr, rval, s.mem(), false)
    return addr
}

// Get backing store information for an append call.
function (mutable s: &State_inner).get_backing_store_info_for_append(mutable n: &ir::CallExpr) -> &BackingStoreInfo {
    if n.esc() != ir::ESC_NONE {
        return nil
    }
    return s.get_backing_store_info(n.args[0])
}

function (mutable s: &State_inner).get_backing_store_info(n: ir::Node) -> &BackingStoreInfo {
    let mutable t = n.type()
    let mutable et = t.elem()
    let max_stack_size = base::debug.variable_make_threshold as int64
    if et.size() == 0 or et.size() > max_stack_size {
        return nil
    }
    if base::flag.n != 0 {
        return nil
    }
    if not base::variable_make_hash.match_pos(n.pos(), nil) {
        return nil
    }
    let mutable i = s.backing_stores[n]
    if i != nil {
        return i
    }
    let k = max_stack_size / et.size()
    let mutable kt = types::new_array(et, k)
    kt.set_noalg(true)
    types::calc_array_size(kt)
    let align = types::new_array(types::types[types::TUINTPTR], 0)
    types::calc_array_size(align)
    let mutable store_typ = types::new_struct([&types::Field { sym: types::blank_sym, type: align }, &types::Field { sym: types::blank_sym, type: kt }])
    store_typ.set_noalg(true)
    types::calc_struct_size(store_typ)
    let mutable backing_store = typecheck::temp_at(n.pos(), s.curfn, store_typ)
    backing_store.set_addrtaken(true)
    let used = typecheck::temp_at(n.pos(), s.curfn, types::types[types::TBOOL])
    if s.cur_block == s.f.entry {
        s.vars[used] = s.const_bool(false)
    } else {
        s.defvars[s.f.entry.id][used] = s.const_bool(false)
    }
    if s.backing_stores == nil {
        s.backing_stores = ({ir::Node: &BackingStoreInfo})::new()
    }
    i = &BackingStoreInfo { k: k, store: backing_store, used: used, used_static: false }
    s.backing_stores[n] = i
    return i
}

// State.append converts an OAPPEND node to SSA.
// If inplace is false, it converts the OAPPEND expression n to an ssa.Value,
// adds it to s, and returns the Value.
// If inplace is true, it writes the result of the OAPPEND expression n
// back to the slice being appended to, and returns nil.
// inplace MUST be set to false if the slice can be SSA'd.
// Note: this code only handles fixed-count appends. Dotdotdot appends
// have already been rewritten at this point (by walk).
function (mutable s: &State_inner).append(mutable n: &ir::CallExpr, inplace: boolean) -> &ssa::Value {
    let mutable et = n.type().elem()
    let pt = types::new_ptr(et)
    let sn = n.args[0]
    let mutable slice: &ssa::Value = nil
    let mutable addr: &ssa::Value = nil
    if inplace {
        addr = s.addr(sn)
        slice = s.load(n.type(), addr)
    } else {
        slice = s.expr(sn)
    }
    let mutable grow = s.f.new_block(ssa::BLOCK_PLAIN)
    let assign = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable p = s.new_value1(ssa::OP_SLICE_PTR, pt, slice)
    let mutable l = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], slice)
    let mutable c = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], slice)
    let nargs = s.const_int(types::types[types::TINT], (n.args.length() - 1) as int64)
    let mutable old_len = l
    l = s.new_value2(s.ssa_op(ir::OADD, types::types[types::TINT]), types::types[types::TINT], l, nargs)
    let cmp = s.new_value2(s.ssa_op(ir::OLT, types::types[types::TUINT]), types::types[types::TBOOL], c, l)
    s.vars[ptr_var] = p
    s.vars[len_var] = l
    if not inplace {
        s.vars[cap_var] = c
    }
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.likely = ssa::BRANCH_UNLIKELY
    b.set_control(cmp)
    b.add_edge_to(grow)
    b.add_edge_to(assign)
    let mutable info: &BackingStoreInfo = nil
    if not inplace {
        info = s.get_backing_store_info_for_append(n)
    }
    if not inplace and info != nil and not n.use_buf and not info.used_static {
        info.used_static = true
        let used_test_block = s.f.new_block(ssa::BLOCK_PLAIN)
        let old_len_test_block = s.f.new_block(ssa::BLOCK_PLAIN)
        let body_block = s.f.new_block(ssa::BLOCK_PLAIN)
        let grow_slice = s.f.new_block(ssa::BLOCK_PLAIN)
        let t_int = types::types[types::TINT]
        let t_bool = types::types[types::TBOOL]
        s.start_block(grow)
        let k_test = s.new_value2(s.ssa_op(ir::OLE, t_int), t_bool, l, s.const_int(t_int, info.k))
        let mutable b = s.end_block()
        b.kind = ssa::BLOCK_IF
        b.set_control(k_test)
        b.add_edge_to(used_test_block)
        b.add_edge_to(grow_slice)
        b.likely = ssa::BRANCH_LIKELY
        s.start_block(used_test_block)
        let used_test = s.new_value1(ssa::OP_NOT, t_bool, s.expr(info.used))
        b = s.end_block()
        b.kind = ssa::BLOCK_IF
        b.set_control(used_test)
        b.add_edge_to(old_len_test_block)
        b.add_edge_to(grow_slice)
        b.likely = ssa::BRANCH_LIKELY
        s.start_block(old_len_test_block)
        let old_len_test = s.new_value2(s.ssa_op(ir::OEQ, t_int), t_bool, old_len, s.const_int(t_int, 0))
        b = s.end_block()
        b.kind = ssa::BLOCK_IF
        b.set_control(old_len_test)
        b.add_edge_to(body_block)
        b.add_edge_to(grow_slice)
        b.likely = ssa::BRANCH_LIKELY
        s.start_block(body_block)
        if et.has_pointers() {
            s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, info.store, s.mem())
        }
        let addr = s.addr(info.store)
        s.zero(info.store.type(), addr)
        s.vars[ptr_var] = addr
        s.vars[len_var] = l
        s.vars[cap_var] = s.const_int(t_int, info.k)
        s.assign(info.used, s.const_bool(true), false, 0)
        b = s.end_block()
        b.add_edge_to(assign)
        grow = grow_slice
    }
    s.start_block(grow)
    let taddr = s.expr(n.fun)
    let mutable r: [&ssa::Value] = nil
    if info != nil and n.use_buf {
        if et.has_pointers() and not info.used_static {
            let mutable mem = s.defvars[s.f.entry.id][mem_var]
            mem = s.f.entry.new_value1_a(n.pos(), ssa::OP_VAR_DEF, types::type_mem, info.store, mem)
            let addr = s.f.entry.new_value2_a(n.pos(), ssa::OP_LOCAL_ADDR, types::new_ptr(info.store.type()), info.store, s.sp, mem)
            mem = s.f.entry.new_value2_i(n.pos(), ssa::OP_ZERO, types::type_mem, info.store.type().size(), addr, mem)
            mem.aux = info.store.type()
            s.defvars[s.f.entry.id][mem_var] = mem
            info.used_static = true
        }
        let mutable fn = ir::syms.growslice_buf
        if goexperiment::RUNTIME_FREEGC and n.append_no_alias and not et.has_pointers() {
            fn = ir::syms.growslice_buf_no_alias
        }
        r = s.rtcall(fn, true, [n.type()], p, l, c, nargs, taddr, s.addr(info.store), s.const_int(types::types[types::TINT], info.k))
    } else {
        let mutable fn = ir::syms.growslice
        if goexperiment::RUNTIME_FREEGC and n.append_no_alias and not et.has_pointers() {
            fn = ir::syms.growslice_no_alias
        }
        r = s.rtcall(fn, true, [n.type()], p, l, c, nargs, taddr)
    }
    p = s.new_value1(ssa::OP_SLICE_PTR, pt, r[0])
    l = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], r[0])
    c = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], r[0])
    s.vars[ptr_var] = p
    s.vars[len_var] = l
    s.vars[cap_var] = c
    if inplace {
        if sn.op() == ir::ONAME {
            let sn = assert_as<&ir::Name>(sn)
            if sn.class != ir::PEXTERN {
                s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, sn, s.mem())
            }
        }
        let capaddr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.int_ptr, types::slice_cap_offset, addr)
        s.store(types::types[types::TINT], capaddr, c)
        s.store(pt, addr, p)
    }
    b = s.end_block()
    b.add_edge_to(assign)
    s.start_block(assign)
    p = s.variable(ptr_var, pt)
    l = s.variable(len_var, types::types[types::TINT])
    if not inplace {
        c = s.variable(cap_var, types::types[types::TINT])
    }
    if inplace {
        let lenaddr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.int_ptr, types::slice_len_offset, addr)
        s.store(types::types[types::TINT], lenaddr, l)
    }
    // Evaluate args
    struct ArgRec {
        v: &ssa::Value,
        store: boolean,
    }
    let mutable args = ([ArgRec])::with_capacity(n.args[1..].length())
    for n in n.args[1..] {
        if ssa::can_ssa(n.type()) {
            args = args.appending(ArgRec { v: s.expr(n), store: true })
        } else {
            let v = s.addr(n)
            args = args.appending(ArgRec { v: v })
        }
    }
    old_len = s.new_value2(s.ssa_op(ir::OSUB, types::types[types::TINT]), types::types[types::TINT], l, nargs)
    let p2 = s.new_value2(ssa::OP_PTR_INDEX, pt, p, old_len)
    for (i, arg) in args {
        let addr = s.new_value2(ssa::OP_PTR_INDEX, pt, p2, s.const_int(types::types[types::TINT], i as int64))
        if arg.store {
            s.store_type(et, addr, arg.v, 0, true)
        } else {
            s.move(et, addr, arg.v)
        }
    }
    s.vars.remove(ptr_var)
    s.vars.remove(len_var)
    if not inplace {
        s.vars.remove(cap_var)
    }
    if inplace {
        return nil
    }
    return s.new_value3(ssa::OP_SLICE_MAKE, n.type(), p, l, c)
}

function (mutable s: &State_inner).move2heap(n: &ir::MoveToHeapExpr) -> &ssa::Value {
    let mutable slice = s.expr(n.slice)
    let mutable et = slice.type.elem()
    let pt = types::new_ptr(et)
    let info = s.get_backing_store_info(n)
    if info == nil {
        return slice
    }
    let mutable p = s.new_value1(ssa::OP_SLICE_PTR, pt, slice)
    let mutable l = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], slice)
    let mutable c = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], slice)
    let move_block = s.f.new_block(ssa::BLOCK_PLAIN)
    let merge_block = s.f.new_block(ssa::BLOCK_PLAIN)
    s.vars[ptr_var] = p
    s.vars[len_var] = l
    s.vars[cap_var] = c
    let mutable sub = ssa::OP_SUB64
    let mutable less = ssa::OP_LESS64_U
    if s.config.ptr_size == 4 {
        sub = ssa::OP_SUB32
        less = ssa::OP_LESS32_U
    }
    let caller_sp = s.new_value1(ssa::OP_GET_CALLER_SP, types::types[types::TUINTPTR], s.mem())
    let frame_size = s.new_value2(sub, types::types[types::TUINTPTR], caller_sp, s.sp)
    let p_int = s.new_value2(ssa::OP_CONVERT, types::types[types::TUINTPTR], p, s.mem())
    let off = s.new_value2(sub, types::types[types::TUINTPTR], p_int, s.sp)
    let cond = s.new_value2(less, types::types[types::TBOOL], off, frame_size)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.likely = ssa::BRANCH_UNLIKELY
    b.set_control(cond)
    b.add_edge_to(move_block)
    b.add_edge_to(merge_block)
    s.start_block(move_block)
    let mutable new_slice: &ssa::Value = nil
    if et.has_pointers() {
        let typ = s.expr(n.r_type)
        if n.preserve_capacity {
            new_slice = s.rtcall(ir::syms.move_slice, true, [slice.type], typ, p, l, c)[0]
        } else {
            new_slice = s.rtcall(ir::syms.move_slice_no_cap, true, [slice.type], typ, p, l)[0]
        }
    } else {
        let elem_size = s.const_int(types::types[types::TUINTPTR], et.size())
        if n.preserve_capacity {
            new_slice = s.rtcall(ir::syms.move_slice_no_scan, true, [slice.type], elem_size, p, l, c)[0]
        } else {
            new_slice = s.rtcall(ir::syms.move_slice_no_cap_no_scan, true, [slice.type], elem_size, p, l)[0]
        }
    }
    s.vars[ptr_var] = s.new_value1(ssa::OP_SLICE_PTR, pt, new_slice)
    s.vars[len_var] = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], new_slice)
    s.vars[cap_var] = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], new_slice)
    b = s.end_block()
    b.add_edge_to(merge_block)
    s.start_block(merge_block)
    p = s.variable(ptr_var, pt)
    l = s.variable(len_var, types::types[types::TINT])
    c = s.variable(cap_var, types::types[types::TINT])
    s.vars.remove(ptr_var)
    s.vars.remove(len_var)
    s.vars.remove(cap_var)
    return s.new_value3(ssa::OP_SLICE_MAKE, slice.type, p, l, c)
}

// State.min_max converts an OMIN/OMAX builtin call into SSA.
function (mutable s: &State_inner).min_max(mutable n: &ir::CallExpr) -> &ssa::Value {
    let fold = function(op: (&ssa::Value, &ssa::Value) -> &ssa::Value) -> &ssa::Value {
        let mutable x = s.expr(n.args[0])
        for arg in n.args[1..] {
            x = op(x, s.expr(arg))
        }
        return x
    }
    let mutable typ = n.type()
    if typ.is_float() or typ.is_string() {
        if typ.is_float() {
            let mutable has_intrinsic = false
            when arch.link_arch.arch.family is {
                sys::AMD64 | sys::ARM64 | sys::LOONG64 | sys::RISCV64 => {
                    has_intrinsic = true
                }
                sys::PPC64 => {
                    has_intrinsic = buildcfg::goppc64 >= 9
                }
                sys::S390_X => {
                }
            }
            if has_intrinsic {
                let mutable op: ssa::Op = 0
                when {
                    typ.kind() == types::TFLOAT64 and n.op() == ir::OMIN => {
                        op = ssa::OP_MIN64_F
                    }
                    typ.kind() == types::TFLOAT64 and n.op() == ir::OMAX => {
                        op = ssa::OP_MAX64_F
                    }
                    typ.kind() == types::TFLOAT32 and n.op() == ir::OMIN => {
                        op = ssa::OP_MIN32_F
                    }
                    typ.kind() == types::TFLOAT32 and n.op() == ir::OMAX => {
                        op = ssa::OP_MAX32_F
                    }
                }
                return fold(function(x: &ssa::Value, a: &ssa::Value) -> &ssa::Value {
                    return s.new_value2(op, typ, x, a)
                })
            }
        }
        let mutable name: string = ""
        when typ.kind() is {
            types::TFLOAT32 => {
                when n.op() is {
                    ir::OMIN => {
                        name = "fmin32"
                    }
                    ir::OMAX => {
                        name = "fmax32"
                    }
                }
            }
            types::TFLOAT64 => {
                when n.op() is {
                    ir::OMIN => {
                        name = "fmin64"
                    }
                    ir::OMAX => {
                        name = "fmax64"
                    }
                }
            }
            types::TSTRING => {
                when n.op() is {
                    ir::OMIN => {
                        name = "strmin"
                    }
                    ir::OMAX => {
                        name = "strmax"
                    }
                }
            }
        }
        let fn = typecheck::lookup_runtime_func(name)
        return fold(function(x: &ssa::Value, a: &ssa::Value) -> &ssa::Value {
            return s.rtcall(fn, true, [typ], x, a)[0]
        })
    }
    if typ.is_integer() {
        if arch.link_arch.arch.family == sys::RISCV64 and buildcfg::goriscv64 >= 22 and typ.size() == 8 {
            let mutable op: ssa::Op = 0
            when {
                typ.is_signed() and n.op() == ir::OMIN => {
                    op = ssa::OP_MIN64
                }
                typ.is_signed() and n.op() == ir::OMAX => {
                    op = ssa::OP_MAX64
                }
                typ.is_unsigned() and n.op() == ir::OMIN => {
                    op = ssa::OP_MIN64U
                }
                typ.is_unsigned() and n.op() == ir::OMAX => {
                    op = ssa::OP_MAX64U
                }
            }
            return fold(function(x: &ssa::Value, a: &ssa::Value) -> &ssa::Value {
                return s.new_value2(op, typ, x, a)
            })
        }
    }
    let lt = s.ssa_op(ir::OLT, typ)
    return fold(function(x: &ssa::Value, a: &ssa::Value) -> &ssa::Value {
        when n.op() is {
            ir::OMIN => {
                return s.ternary(s.new_value2(lt, types::types[types::TBOOL], a, x), a, x)
            }
            ir::OMAX => {
                return s.ternary(s.new_value2(lt, types::types[types::TBOOL], x, a), a, x)
            }
        }
        panic("unreachable")
    })
}

// State.ternary emits code to evaluate cond ? x : y.
function (mutable s: &State_inner).ternary(cond: &ssa::Value, x: &ssa::Value, y: &ssa::Value) -> &ssa::Value {
    let ternary_var = ssa_marker("ternary")
    let b_then = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_else = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cond)
    b.add_edge_to(b_then)
    b.add_edge_to(b_else)
    s.start_block(b_then)
    s.vars[ternary_var] = x
    s.end_block().add_edge_to(b_end)
    s.start_block(b_else)
    s.vars[ternary_var] = y
    s.end_block().add_edge_to(b_end)
    s.start_block(b_end)
    let r = s.variable(ternary_var, x.type)
    s.vars.remove(ternary_var)
    return r
}

// State.cond_branch evaluates the boolean expression cond and branches to yes
// if cond is true and no if cond is false.
// This function is intended to handle && and || better than just calling
// s.expr(cond) and branching on the result.
function (mutable s: &State_inner).cond_branch(cond: ir::Node, yes: &ssa::Block, no: &ssa::Block, likely: int8) {
    when cond.op() is {
        ir::OANDAND => {
            let mutable cond = assert_as<&ir::LogicalExpr>(cond)
            let mid = s.f.new_block(ssa::BLOCK_PLAIN)
            s.stmt_list(cond.init())
            s.cond_branch(cond.x, mid, no, max(likely, 0))
            s.start_block(mid)
            s.cond_branch(cond.y, yes, no, likely)
            return
        }
        ir::OOROR => {
            let mutable cond = assert_as<&ir::LogicalExpr>(cond)
            let mid = s.f.new_block(ssa::BLOCK_PLAIN)
            s.stmt_list(cond.init())
            s.cond_branch(cond.x, yes, mid, min(likely, 0))
            s.start_block(mid)
            s.cond_branch(cond.y, yes, no, likely)
            return
        }
        ir::ONOT => {
            let mutable cond = assert_as<&ir::UnaryExpr>(cond)
            s.stmt_list(cond.init())
            s.cond_branch(cond.x, no, yes, -likely)
            return
        }
        ir::OCONVNOP => {
            let mutable cond = assert_as<&ir::ConvExpr>(cond)
            s.stmt_list(cond.init())
            s.cond_branch(cond.x, yes, no, likely)
            return
        }
    }
    let c = s.expr(cond)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(c)
    b.likely = likely as ssa::BranchPrediction
    b.add_edge_to(yes)
    b.add_edge_to(no)
}

type SkipMask = uint8

const SKIP_PTR: SkipMask = 1

const SKIP_LEN: SkipMask = 2

const SKIP_CAP: SkipMask = 4

// State.assign does left = right.
// Right has already been evaluated to ssa, left has not.
// If deref is true, then we do left = *right instead (and right has already been nil-checked).
// If deref is true and right == nil, just do left = 0.
// skip indicates assignments (at the top level) that can be avoided.
// mayOverlap indicates whether left&right might partially overlap in memory. Default is false.
function (mutable s: &State_inner).assign(left: ir::Node, right: &ssa::Value, deref: boolean, skip: SkipMask) {
    s.assign_which_may_overlap(left, right, deref, skip, false)
}

function (mutable s: &State_inner).assign_which_may_overlap(left: ir::Node, right: &ssa::Value, deref: boolean, skip: SkipMask, may_overlap: boolean) {
    if left.op() == ir::ONAME and ir::is_blank(left) {
        return
    }
    let mutable t = left.type()
    types::calc_size(t)
    if s.can_ssa(left) {
        if deref {
            s.fatalf("can SSA LHS %v but not RHS %s", left, right)
        }
        if left.op() == ir::ODOT {
            let mutable left = assert_as<&ir::SelectorExpr>(left)
            let mutable t = left.x.type()
            let nf = t.num_fields()
            let idx = field_idx(left)
            let old = s.expr(left.x)
            if left.type().size() == 0 {
                return
            }
            let mutable new = s.new_value0(ssa::OP_STRUCT_MAKE, t)
            {
                let mutable i = 0
                while i < nf {
                    if i == idx {
                        new.add_arg(right)
                    } else {
                        new.add_arg(s.new_value1_i(ssa::OP_STRUCT_SELECT, t.field_type(i), i as int64, old))
                    }
                    i += 1
                }
            }
            s.assign(left.x, new, false, 0)
            return
        }
        if left.op() == ir::OINDEX and (assert_as<&ir::IndexExpr>(left)).x.type().is_array() {
            let mutable left = assert_as<&ir::IndexExpr>(left)
            s.push_line(left.pos())
            defer s.pop_line()
            let mutable t = left.x.type()
            let n = t.num_elem()
            let i = s.expr(left.index)
            if n == 0 {
                _ = s.expr(left.x)
                let z = s.const_int(types::types[types::TINT], 0)
                s.bounds_check(z, z, ssa::BOUNDS_INDEX, false)
                return
            }
            if t.size() == 0 {
                _ = s.expr(left.x)
                let len = s.const_int(types::types[types::TINT], n)
                s.bounds_check(i, len, ssa::BOUNDS_INDEX, false)
                return
            }
            if n != 1 {
                _ = s.expr(left.x)
                return
            }
            let len = s.const_int(types::types[types::TINT], 1)
            s.bounds_check(i, len, ssa::BOUNDS_INDEX, false)
            let v = s.new_value1(ssa::OP_ARRAY_MAKE1, t, right)
            s.assign(left.x, v, false, 0)
            return
        }
        let left = assert_as<&ir::Name>(left)
        s.vars[left] = right
        s.add_named_value(left, right)
        return
    }
    {
        let (mutable base, ok) = try_as<&ir::Name>(clobber_base(left))
        if ok and base.on_stack() and skip == 0 and (t.has_pointers() or ssa::is_merge_candidate(base)) {
            s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_DEF, types::type_mem, base, s.mem(), not ir::is_auto_tmp(base))
        }
    }
    let addr = s.addr(left)
    if ir::is_reflect_header_data_field(left) {
        t = types::types[types::TUNSAFEPTR]
    }
    if deref {
        if right == nil {
            s.zero(t, addr)
        } else {
            s.move_which_may_overlap(t, addr, right, may_overlap)
        }
        return
    }
    s.store_type(t, addr, right, skip, not ir::is_auto_tmp(left))
}

// State.zero_val returns the zero value for type t.
function (mutable s: &State_inner).zero_val(mutable t: &types::Type) -> &ssa::Value {
    if t.size() == 0 {
        return s.entry_new_value0(ssa::OP_EMPTY, t)
    }
    when {
        t.is_integer() => {
            when t.size() is {
                1 => {
                    return s.const_int8(t, 0)
                }
                2 => {
                    return s.const_int16(t, 0)
                }
                4 => {
                    return s.const_int32(t, 0)
                }
                8 => {
                    return s.const_int64(t, 0)
                }
                _ => {
                    s.fatalf("bad sized integer type %v", t)
                }
            }
        }
        t.is_float() => {
            when t.size() is {
                4 => {
                    return s.const_float32(t, 0)
                }
                8 => {
                    return s.const_float64(t, 0)
                }
                _ => {
                    s.fatalf("bad sized float type %v", t)
                }
            }
        }
        t.is_complex() => {
            when t.size() is {
                8 => {
                    let z = s.const_float32(types::types[types::TFLOAT32], 0)
                    return s.entry_new_value2(ssa::OP_COMPLEX_MAKE, t, z, z)
                }
                16 => {
                    let z = s.const_float64(types::types[types::TFLOAT64], 0)
                    return s.entry_new_value2(ssa::OP_COMPLEX_MAKE, t, z, z)
                }
                _ => {
                    s.fatalf("bad sized complex type %v", t)
                }
            }
        }
        t.is_string() => {
            return s.const_empty_string(t)
        }
        t.is_ptr_shaped() => {
            return s.const_nil(t)
        }
        t.is_boolean() => {
            return s.const_bool(false)
        }
        t.is_interface() => {
            return s.const_interface(t)
        }
        t.is_slice() => {
            return s.const_slice(t)
        }
        is_struct_not_simd(t) => {
            let n = t.num_fields()
            let mutable v = s.entry_new_value0(ssa::OP_STRUCT_MAKE, t)
            {
                let mutable i = 0
                while i < n {
                    v.add_arg(s.zero_val(t.field_type(i)))
                    i += 1
                }
            }
            return v
        }
        t.is_array() and t.num_elem() == 1 => {
            return s.entry_new_value1(ssa::OP_ARRAY_MAKE1, t, s.zero_val(t.elem()))
        }
        t.is_simd() => {
            return s.new_value0(ssa::OP_ZERO_SIMD, t)
        }
    }
    s.fatalf("zero for type %v not implemented", t)
    return nil
}

type CallKind = int8

const CALL_NORMAL: CallKind = 0

const CALL_DEFER: CallKind = 1

const CALL_DEFER_STACK: CallKind = 2

const CALL_GO: CallKind = 3

const CALL_TAIL: CallKind = 4

struct SfRtCallDef {
    rtfn: &obj::LSym,
    rtype: types::Kind,
}

let mutable soft_float_ops: {ssa::Op: SfRtCallDef}

function softfloat_init() {
    soft_float_ops = {
        ssa::OP_ADD32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fadd32"), rtype: types::TFLOAT32 },
        ssa::OP_ADD64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fadd64"), rtype: types::TFLOAT64 },
        ssa::OP_SUB32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fadd32"), rtype: types::TFLOAT32 },
        ssa::OP_SUB64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fadd64"), rtype: types::TFLOAT64 },
        ssa::OP_MUL32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fmul32"), rtype: types::TFLOAT32 },
        ssa::OP_MUL64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fmul64"), rtype: types::TFLOAT64 },
        ssa::OP_DIV32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fdiv32"), rtype: types::TFLOAT32 },
        ssa::OP_DIV64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fdiv64"), rtype: types::TFLOAT64 },
        ssa::OP_EQ64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("feq64"), rtype: types::TBOOL },
        ssa::OP_EQ32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("feq32"), rtype: types::TBOOL },
        ssa::OP_NEQ64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("feq64"), rtype: types::TBOOL },
        ssa::OP_NEQ32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("feq32"), rtype: types::TBOOL },
        ssa::OP_LESS64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fgt64"), rtype: types::TBOOL },
        ssa::OP_LESS32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fgt32"), rtype: types::TBOOL },
        ssa::OP_LEQ64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fge64"), rtype: types::TBOOL },
        ssa::OP_LEQ32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fge32"), rtype: types::TBOOL },
        ssa::OP_CVT32TO32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fint32to32"), rtype: types::TFLOAT32 },
        ssa::OP_CVT32_FTO32: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f32toint32"), rtype: types::TINT32 },
        ssa::OP_CVT64TO32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fint64to32"), rtype: types::TFLOAT32 },
        ssa::OP_CVT32_FTO64: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f32toint64"), rtype: types::TINT64 },
        ssa::OP_CVT64_UTO32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fuint64to32"), rtype: types::TFLOAT32 },
        ssa::OP_CVT32_FTO64_U: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f32touint64"), rtype: types::TUINT64 },
        ssa::OP_CVT32TO64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fint32to64"), rtype: types::TFLOAT64 },
        ssa::OP_CVT64_FTO32: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f64toint32"), rtype: types::TINT32 },
        ssa::OP_CVT64TO64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fint64to64"), rtype: types::TFLOAT64 },
        ssa::OP_CVT64_FTO64: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f64toint64"), rtype: types::TINT64 },
        ssa::OP_CVT64_UTO64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("fuint64to64"), rtype: types::TFLOAT64 },
        ssa::OP_CVT64_FTO64_U: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f64touint64"), rtype: types::TUINT64 },
        ssa::OP_CVT32_FTO64_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f32to64"), rtype: types::TFLOAT64 },
        ssa::OP_CVT64_FTO32_F: SfRtCallDef { rtfn: typecheck::lookup_runtime_func("f64to32"), rtype: types::TFLOAT32 },
    }
}

// TODO: do not emit sfcall if operation can be optimized to constant in later
// opt phase
function (mutable s: &State_inner).sfcall(op: ssa::Op, mutable args: [&ssa::Value]...) -> (&ssa::Value, boolean) {
    let f2i = function(mutable t: &types::Type) -> &types::Type {
        when t.kind() is {
            types::TFLOAT32 => {
                return types::types[types::TUINT32]
            }
            types::TFLOAT64 => {
                return types::types[types::TUINT64]
            }
        }
        return t
    }
    {
        let (call_def, ok) = soft_float_ops[op]
        if ok {
            when op is {
                ssa::OP_LESS32_F | ssa::OP_LESS64_F | ssa::OP_LEQ32_F | ssa::OP_LEQ64_F => {
                    (args[0], args[1]) = (args[1], args[0])
                }
                ssa::OP_SUB32_F | ssa::OP_SUB64_F => {
                    args[1] = s.new_value1(s.ssa_op(ir::ONEG, types::types[call_def.rtype]), args[1].type, args[1])
                }
            }
            for (i, a) in args {
                if a.type.is_float() {
                    args[i] = s.new_value1(ssa::OP_COPY, f2i(a.type), a)
                }
            }
            let mutable rt = types::types[call_def.rtype]
            let mutable result = s.rtcall(call_def.rtfn, true, [f2i(rt)], args...)[0]
            if rt.is_float() {
                result = s.new_value1(ssa::OP_COPY, rt, result)
            }
            if op == ssa::OP_NEQ32_F or op == ssa::OP_NEQ64_F {
                result = s.new_value1(ssa::OP_NOT, result.type, result)
            }
            return (result, true)
        }
    }
    return (nil, false)
}

// State.split breaks up a tuple-typed value into its 2 parts.
function (mutable s: &State_inner).split(mutable v: &ssa::Value) -> (&ssa::Value, &ssa::Value) {
    let p0 = s.new_value1(ssa::OP_SELECT0, v.type.field_type(0), v)
    let p1 = s.new_value1(ssa::OP_SELECT1, v.type.field_type(1), v)
    return (p0, p1)
}

// State.intrinsic_call converts a call to a recognized intrinsic function into the intrinsic SSA operation.
function (mutable s: &State_inner).intrinsic_call(mutable n: &ir::CallExpr) -> &ssa::Value {
    let v = find_intrinsic(n.fun.sym())(s, n, s.intrinsic_args(n))
    if ssa::intrinsics_debug > 0 {
        let mutable x = v
        if x == nil {
            x = s.mem()
        }
        if x.op == ssa::OP_SELECT0 or x.op == ssa::OP_SELECT1 {
            x = x.args[0]
        }
        base::warnf_at(n.pos(), "intrinsic substitution for %v with %s", n.fun.sym().name, x.long_string())
    }
    return v
}

// State.intrinsic_args extracts args from n, evaluates them to SSA values, and returns them.
function (mutable s: &State_inner).intrinsic_args(n: &ir::CallExpr) -> [&ssa::Value] {
    let mutable args = ([&ssa::Value])::with_length(n.args.length())
    for (i, n) in n.args {
        args[i] = s.expr(n)
    }
    return args
}

// State.open_defer_record adds code to evaluate and store the function for an open-code defer
// call, and records info about the defer, so we can generate proper code on the
// exit paths. n is the sub-node of the defer node that is the actual function
// call. We will also record funcdata information on where the function is stored
// (as well as the deferBits variable), and this will enable us to run the proper
// defer calls during panics.
function (mutable s: &State_inner).open_defer_record(mutable n: &ir::CallExpr) {
    if n.args.length() != 0 or n.op() != ir::OCALLFUNC or n.fun.type().num_results() != 0 {
        s.fatalf("defer call with arguments or results: %v", n)
    }
    let mutable opendefer = &OpenDeferInfo { n: n }
    let fn = n.fun
    let closure_val = s.expr(fn)
    let closure = s.open_defer_save(fn.type(), closure_val)
    opendefer.closure_node = assert_as<&ir::Name>(closure.aux)
    if not (fn.op() == ir::ONAME and (assert_as<&ir::Name>(fn)).class == ir::PFUNC) {
        opendefer.closure = closure
    }
    let index = s.open_defers.length()
    s.open_defers = s.open_defers.appending(opendefer)
    let bitvalue = s.const_int8(types::types[types::TUINT8], 1 << (index as uint))
    let new_defer_bits = s.new_value2(ssa::OP_OR8, types::types[types::TUINT8], s.variable(defer_bits_var, types::types[types::TUINT8]), bitvalue)
    s.vars[defer_bits_var] = new_defer_bits
    s.store(types::types[types::TUINT8], s.defer_bits_addr, new_defer_bits)
}

// State.open_defer_save generates SSA nodes to store a value (with type t) for an
// open-coded defer at an explicit autotmp location on the stack, so it can be
// reloaded and used for the appropriate call on exit. Type t must be a function type
// (therefore SSAable). val is the value to be stored. The function returns an SSA
// value representing a pointer to the autotmp location.
function (mutable s: &State_inner).open_defer_save(mutable t: &types::Type, val: &ssa::Value) -> &ssa::Value {
    if not ssa::can_ssa(t) {
        s.fatalf("openDeferSave of non-SSA-able type %v val=%v", t, val)
    }
    if not t.has_pointers() {
        s.fatalf("openDeferSave of pointerless type %v val=%v", t, val)
    }
    let pos = val.pos
    let mutable temp = typecheck::temp_at(pos.with_not_stmt(), s.curfn, t)
    temp.set_open_defer_slot(true)
    temp.set_frame_offset(s.open_defers.length() as int64)
    let mutable addr_temp: &ssa::Value = nil
    if s.cur_block.id != s.f.entry.id {
        if t.has_pointers() {
            s.defvars[s.f.entry.id][mem_var] = s.f.entry.new_value1_a(src::no_x_pos, ssa::OP_VAR_DEF, types::type_mem, temp, s.defvars[s.f.entry.id][mem_var])
        }
        s.defvars[s.f.entry.id][mem_var] = s.f.entry.new_value1_a(src::no_x_pos, ssa::OP_VAR_LIVE, types::type_mem, temp, s.defvars[s.f.entry.id][mem_var])
        addr_temp = s.f.entry.new_value2_a(src::no_x_pos, ssa::OP_LOCAL_ADDR, types::new_ptr(temp.type()), temp, s.sp, s.defvars[s.f.entry.id][mem_var])
    } else {
        if t.has_pointers() {
            s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_DEF, types::type_mem, temp, s.mem(), false)
        }
        s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_LIVE, types::type_mem, temp, s.mem(), false)
        addr_temp = s.new_value2_apos(ssa::OP_LOCAL_ADDR, types::new_ptr(temp.type()), temp, s.sp, s.mem(), false)
    }
    temp.set_needzero(true)
    s.store(t, addr_temp, val)
    return addr_temp
}

// State.open_defer_exit generates SSA for processing all the open coded defers at exit.
// The code involves loading deferBits, and checking each of the bits to see if
// the corresponding defer statement was executed. For each bit that is turned
// on, the associated defer call is made.
function (mutable s: &State_inner).open_defer_exit() {
    let defer_exit = s.f.new_block(ssa::BLOCK_PLAIN)
    s.end_block().add_edge_to(defer_exit)
    s.start_block(defer_exit)
    s.last_defer_exit = defer_exit
    s.last_defer_count = s.open_defers.length()
    let zeroval = s.const_int8(types::types[types::TUINT8], 0)
    {
        let mutable i = s.open_defers.length() - 1
        while i >= 0 {
            let mutable r = s.open_defers[i]
            let mutable b_cond = s.f.new_block(ssa::BLOCK_PLAIN)
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            let defer_bits = s.variable(defer_bits_var, types::types[types::TUINT8])
            let bitval = s.const_int8(types::types[types::TUINT8], 1 << (i as uint))
            let andval = s.new_value2(ssa::OP_AND8, types::types[types::TUINT8], defer_bits, bitval)
            let eq_val = s.new_value2(ssa::OP_EQ8, types::types[types::TBOOL], andval, zeroval)
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_IF
            b.set_control(eq_val)
            b.add_edge_to(b_end)
            b.add_edge_to(b_cond)
            b_cond.add_edge_to(b_end)
            s.start_block(b_cond)
            let nbitval = s.new_value1(ssa::OP_COM8, types::types[types::TUINT8], bitval)
            let maskedval = s.new_value2(ssa::OP_AND8, types::types[types::TUINT8], defer_bits, nbitval)
            s.store(types::types[types::TUINT8], s.defer_bits_addr, maskedval)
            s.vars[defer_bits_var] = maskedval
            let fn = r.n.fun
            let stksize = fn.type().arg_width()
            let mutable call_args: [&ssa::Value] = nil
            let mutable call: &ssa::Value = nil
            if r.closure != nil {
                let v = s.load(r.closure.type.elem(), r.closure)
                s.maybe_nil_check_closure(v, CALL_DEFER)
                let codeptr = s.raw_load(types::types[types::TUINTPTR], v)
                let mutable aux = ssa::closure_aux_call(s.f.abi_default.abi_analyze_types(nil, nil))
                call = s.new_value2_a(ssa::OP_CLOSURE_LE_CALL, aux.late_expansion_result_type(), aux, codeptr, v)
            } else {
                let mutable aux = ssa::static_aux_call((assert_as<&ir::Name>(fn)).linksym(), s.f.abi_default.abi_analyze_types(nil, nil))
                call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
            }
            call_args = call_args.appending(s.mem())
            call.add_args(call_args...)
            call.aux_int = stksize
            s.vars[mem_var] = s.new_value1_i(ssa::OP_SELECT_N, types::type_mem, 0, call)
            if r.closure_node != nil {
                s.vars[mem_var] = s.new_value1_apos(ssa::OP_VAR_LIVE, types::type_mem, r.closure_node, s.mem(), false)
            }
            s.end_block()
            s.start_block(b_end)
            i -= 1
        }
    }
}

function (mutable s: &State_inner).call_result(n: &ir::CallExpr, k: CallKind) -> &ssa::Value {
    return s.call(n, k, false, nil)
}

function (mutable s: &State_inner).call_addr(n: &ir::CallExpr, k: CallKind) -> &ssa::Value {
    return s.call(n, k, true, nil)
}

// Calls the function n using the specified call type.
// Returns the address of the return value (or nil if none).
function (mutable s: &State_inner).call(mutable n: &ir::CallExpr, k: CallKind, return_result_addr: boolean, defer_extra: ir::Expr) -> &ssa::Value {
    s.prev_call = nil
    let mutable callee_l_sym: &obj::LSym = nil
    let mutable closure: &ssa::Value = nil
    let mutable codeptr: &ssa::Value = nil
    let mutable dextra: &ssa::Value = nil
    let mutable rcvr: &ssa::Value = nil
    let fn = n.fun
    let mutable ac_args: [&types::Type] = nil
    let mutable ac_results: [&types::Type] = nil
    let mutable call_args: [&ssa::Value] = nil
    let mutable call_abi = s.f.abi_default
    if k != CALL_NORMAL and k != CALL_TAIL and (n.args.length() != 0 or n.op() == ir::OCALLINTER or n.fun.type().num_results() != 0) {
        s.fatalf("go/defer call with arguments: %v", n)
    }
    let mutable is_call_defer_range_func = false
    when n.op() is {
        ir::OCALLFUNC => {
            if (k == CALL_NORMAL or k == CALL_TAIL) and fn.op() == ir::ONAME and (assert_as<&ir::Name>(fn)).class == ir::PFUNC {
                let mutable fn = assert_as<&ir::Name>(fn)
                callee_l_sym = call_target_l_sym(fn)
                if buildcfg::experiment.flags.regabi_args {
                    if fn.func != nil {
                        call_abi = abi_for_func(fn.func, s.f.abi0, s.f.abi1)
                    }
                } else {
                    let in_registers_imported = fn.pragma() & ir::REGISTER_PARAMS != 0
                    let in_registers_same_package = fn.func != nil and fn.func.pragma & ir::REGISTER_PARAMS != 0
                    if in_registers_imported or in_registers_same_package {
                        call_abi = s.f.abi1
                    }
                }
                {
                    let fn = n.fun.sym().name
                    if n.fun.sym().pkg == ir::pkgs.runtime and fn == "deferrangefunc" {
                        is_call_defer_range_func = true
                    }
                }
                break
            }
            closure = s.expr(fn)
            if k != CALL_DEFER and k != CALL_DEFER_STACK {
                s.maybe_nil_check_closure(closure, k)
            }
        }
        ir::OCALLINTER => {
            if fn.op() != ir::ODOTINTER {
                s.fatalf("OCALLINTER: n.Left not an ODOTINTER: %v", fn.op())
            }
            let fn = assert_as<&ir::SelectorExpr>(fn)
            let mutable iclosure: &ssa::Value = nil
            (iclosure, rcvr) = s.get_closure_and_rcvr(fn)
            if k == CALL_NORMAL or k == CALL_TAIL {
                codeptr = s.load(types::types[types::TUINTPTR], iclosure)
            } else {
                closure = iclosure
            }
        }
    }
    if defer_extra != nil {
        dextra = s.expr(defer_extra)
    }
    let mutable params = call_abi.abi_analyze(n.fun.type(), false)
    types::calc_size(fn.type())
    let mutable stksize = params.arg_width()
    let res = n.fun.type().results()
    if k == CALL_NORMAL or k == CALL_TAIL {
        for p in params.out_params() {
            ac_results = ac_results.appending(p.type)
        }
    }
    let mutable call: &ssa::Value = nil
    if k == CALL_DEFER_STACK {
        if stksize != 0 {
            s.fatalf("deferprocStack with non-zero stack size %d: %v", stksize, n)
        }
        let mutable t = deferstruct()
        let (mutable n, addr) = s.temp(n.pos(), t)
        n.set_non_mergeable(true)
        s.store(closure.type, s.new_value1_i(ssa::OP_OFF_PTR, closure.type.ptr_to(), t.field_off(DEFER_STRUCT_FN_FIELD), addr), closure)
        ac_args = ac_args.appending(types::types[types::TUINTPTR])
        let mutable aux = ssa::static_aux_call(ir::syms.deferproc_stack, s.f.abi_default.abi_analyze_types(ac_args, ac_results))
        call_args = call_args.appending_all([addr, s.mem()])
        call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
        call.add_args(call_args...)
        call.aux_int = types::ptr_size as int64
    } else {
        let mutable arg_start = base::ctxt.arch.arch.fixed_frame_size
        if k != CALL_NORMAL and k != CALL_TAIL {
            ac_args = ac_args.appending(types::types[types::TUINTPTR])
            call_args = call_args.appending(closure)
            stksize += types::ptr_size as int64
            arg_start += types::ptr_size as int64
            if dextra != nil {
                ac_args = ac_args.appending(types::types[types::TINTER])
                call_args = call_args.appending(dextra)
                stksize += 2 * (types::ptr_size as int64)
                arg_start += 2 * (types::ptr_size as int64)
            }
        }
        if rcvr != nil {
            call_args = call_args.appending(rcvr)
        }
        let mutable t = n.fun.type()
        let args = n.args
        for p in params.in_params() {
            ac_args = ac_args.appending(p.type)
        }
        if s.cur_block.id == s.f.entry.id and s.has_open_defers {
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_PLAIN
            let curb = s.f.new_block(ssa::BLOCK_PLAIN)
            b.add_edge_to(curb)
            s.start_block(curb)
        }
        for (i, n) in args {
            call_args = call_args.appending(s.put_arg(n, t.param(i).type))
        }
        if k == CALL_TAIL and s.instrument_enter_exit {
            s.rtcall(ir::syms.racefuncexit, true, nil)
        }
        call_args = call_args.appending(s.mem())
        when {
            k == CALL_DEFER => {
                let mutable sym = ir::syms.deferproc
                if dextra != nil {
                    sym = ir::syms.deferprocat
                }
                let mutable aux = ssa::static_aux_call(sym, s.f.abi_default.abi_analyze_types(ac_args, ac_results))
                call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
            }
            k == CALL_GO => {
                let mutable aux = ssa::static_aux_call(ir::syms.newproc, s.f.abi_default.abi_analyze_types(ac_args, ac_results))
                call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
            }
            closure != nil => {
                codeptr = s.raw_load(types::types[types::TUINTPTR], closure)
                let mutable aux = ssa::closure_aux_call(call_abi.abi_analyze_types(ac_args, ac_results))
                call = s.new_value2_a(ssa::OP_CLOSURE_LE_CALL, aux.late_expansion_result_type(), aux, codeptr, closure)
            }
            codeptr != nil => {
                let mutable aux = ssa::interface_aux_call(params)
                call = s.new_value1_a(ssa::OP_INTER_LE_CALL, aux.late_expansion_result_type(), aux, codeptr)
                if k == CALL_TAIL {
                    call.op = ssa::OP_TAIL_LE_CALL_INTER
                    stksize = 0
                }
            }
            callee_l_sym != nil => {
                let mutable aux = ssa::static_aux_call(callee_l_sym, params)
                call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
                if k == CALL_TAIL {
                    call.op = ssa::OP_TAIL_LE_CALL
                    stksize = 0
                }
            }
            _ => {
                s.fatalf("bad call type %v %v", n.op(), n)
            }
        }
        call.add_args(call_args...)
        call.aux_int = stksize
    }
    s.prev_call = call
    s.vars[mem_var] = s.new_value1_i(ssa::OP_SELECT_N, types::type_mem, ac_results.length() as int64, call)
    for v in n.keep_alive {
        if not v.addrtaken() {
            s.fatalf("KeepAlive variable %v must have Addrtaken set", v)
        }
        when v.class is {
            ir::PAUTO | ir::PPARAM | ir::PPARAMOUT => {
            }
            _ => {
                s.fatalf("KeepAlive variable %v must be Auto or Arg", v)
            }
        }
        s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_LIVE, types::type_mem, v, s.mem())
    }
    let mutable result: &ssa::Value = nil
    if res.length() == 0 or k != CALL_NORMAL {
        result = nil
    } else {
        let fp = res[0]
        if return_result_addr {
            result = s.result_addr_of_call(call, 0, fp.type)
        } else {
            result = s.new_value1_i(ssa::OP_SELECT_N, fp.type, 0, call)
        }
        if n.reshape {
            result = s.new_value1(ssa::OP_COPY, n.type(), result)
        }
    }
    if k == CALL_DEFER or k == CALL_DEFER_STACK or is_call_defer_range_func {
        let mutable b = s.end_block()
        b.kind = ssa::BLOCK_DEFER
        b.set_control(call)
        let b_next = s.f.new_block(ssa::BLOCK_PLAIN)
        b.add_edge_to(b_next)
        let mutable r = s.f.defer_return
        if r == nil {
            r = s.f.new_block(ssa::BLOCK_PLAIN)
            s.start_block(r)
            s.exit()
            s.f.defer_return = r
        }
        b.add_edge_to(r)
        b.likely = ssa::BRANCH_LIKELY
        s.start_block(b_next)
    }
    return result
}

// State.maybe_nil_check_closure checks if a nil check of a closure is needed in some
// architecture-dependent situations and, if so, emits the nil check.
function (mutable s: &State_inner).maybe_nil_check_closure(closure: &ssa::Value, k: CallKind) {
    if arch.link_arch.arch.family == sys::WASM or (buildcfg::goos == "aix" and k != CALL_GO) {
        s.nil_check(closure)
    }
}

// State.get_closure_and_rcvr returns values for the appropriate closure and receiver of an
// interface call
function (mutable s: &State_inner).get_closure_and_rcvr(mutable fn: &ir::SelectorExpr) -> (&ssa::Value, &ssa::Value) {
    let i = s.expr(fn.x)
    let itab = s.new_value1(ssa::OP_I_TAB, types::types[types::TUINTPTR], i)
    s.nil_check(itab)
    let itabidx = fn.offset() + rttype::i_tab.offset_of("Fun")
    let closure = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.uintptr_ptr, itabidx, itab)
    let rcvr = s.new_value1(ssa::OP_I_DATA, s.f.config.types.byte_ptr, i)
    return (closure, rcvr)
}

// etypesign returns the signed-ness of e, for integer/pointer etypes.
// -1 means signed, +1 means unsigned, 0 means non-integer/non-pointer.
function etypesign(e: types::Kind) -> int8 {
    when e is {
        types::TINT8 | types::TINT16 | types::TINT32 | types::TINT64 | types::TINT => {
            return -1
        }
        types::TUINT8 | types::TUINT16 | types::TUINT32 | types::TUINT64 | types::TUINT | types::TUINTPTR | types::TUNSAFEPTR => {
            return +1
        }
    }
    return 0
}

// State.addr converts the address of the expression n to SSA, adds it to s and returns the SSA result.
// The value that the returned Value represents is guaranteed to be non-nil.
function (mutable s: &State_inner).addr(n: ir::Node) -> &ssa::Value {
    if n.op() != ir::ONAME {
        s.push_line(n.pos())
        defer s.pop_line()
    }
    if s.can_ssa(n) {
        s.bounds_check_array_index(n)
        return s.new_value1_a(ssa::OP_ADDR, n.type().ptr_to(), ir::syms.zerobase, s.sb)
    }
    let t = types::new_ptr(n.type())
    let linksym_offset = function(lsym: &obj::LSym, offset: int64) -> &ssa::Value {
        let mutable v = s.entry_new_value1_a(ssa::OP_ADDR, t, lsym, s.sb)
        if offset != 0 {
            v = s.entry_new_value1_i(ssa::OP_OFF_PTR, v.type, offset, v)
        }
        return v
    }
    when n.op() is {
        ir::OLINKSYMOFFSET => {
            let no = assert_as<&ir::LinksymOffsetExpr>(n)
            return linksym_offset(no.linksym, no.offset_)
        }
        ir::ONAME => {
            let mutable n = assert_as<&ir::Name>(n)
            if n.heapaddr != nil {
                return s.expr(n.heapaddr)
            }
            when n.class is {
                ir::PEXTERN => {
                    return linksym_offset(n.linksym(), 0)
                }
                ir::PPARAM => {
                    let v = s.decladdrs[n]
                    if v != nil {
                        return v
                    }
                    s.fatalf("addr of undeclared ONAME %v. declared: %v", n, s.decladdrs)
                    return nil
                }
                ir::PAUTO => {
                    return s.new_value2_apos(ssa::OP_LOCAL_ADDR, t, n, s.sp, s.mem(), not ir::is_auto_tmp(n))
                }
                ir::PPARAMOUT => {
                    return s.new_value2_apos(ssa::OP_LOCAL_ADDR, t, n, s.sp, s.mem(), true)
                }
                _ => {
                    s.fatalf("variable address class %v not implemented", n.class)
                    return nil
                }
            }
        }
        ir::ORESULT => {
            let mutable n = assert_as<&ir::ResultExpr>(n)
            return s.result_addr_of_call(s.prev_call, n.index, n.type())
        }
        ir::OINDEX => {
            let mutable n = assert_as<&ir::IndexExpr>(n)
            if n.x.type().is_slice() {
                let a = s.expr(n.x)
                let mutable i = s.expr(n.index)
                let len = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], a)
                i = s.bounds_check(i, len, ssa::BOUNDS_INDEX, n.bounded())
                let p = s.new_value1(ssa::OP_SLICE_PTR, t, a)
                return s.new_value2(ssa::OP_PTR_INDEX, t, p, i)
            } else {
                let a = s.addr(n.x)
                let mutable i = s.expr(n.index)
                let len = s.const_int(types::types[types::TINT], n.x.type().num_elem())
                i = s.bounds_check(i, len, ssa::BOUNDS_INDEX, n.bounded())
                return s.new_value2(ssa::OP_PTR_INDEX, types::new_ptr(n.x.type().elem()), a, i)
            }
        }
        ir::ODEREF => {
            let mutable n = assert_as<&ir::StarExpr>(n)
            return s.expr_ptr(n.x, n.bounded(), n.pos())
        }
        ir::ODOT => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            let p = s.addr(n.x)
            return s.new_value1_i(ssa::OP_OFF_PTR, t, n.offset(), p)
        }
        ir::ODOTPTR => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            let p = s.expr_ptr(n.x, n.bounded(), n.pos())
            return s.new_value1_i(ssa::OP_OFF_PTR, t, n.offset(), p)
        }
        ir::OCONVNOP => {
            let mutable n = assert_as<&ir::ConvExpr>(n)
            if n.type() == n.x.type() {
                return s.addr(n.x)
            }
            let addr = s.addr(n.x)
            return s.new_value1(ssa::OP_COPY, t, addr)
        }
        ir::OCALLFUNC | ir::OCALLINTER => {
            let n = assert_as<&ir::CallExpr>(n)
            return s.call_addr(n, CALL_NORMAL)
        }
        ir::ODOTTYPE | ir::ODYNAMICDOTTYPE => {
            let mutable v: &ssa::Value = nil
            if n.op() == ir::ODOTTYPE {
                (v, _) = s.dottype(assert_as<&ir::TypeAssertExpr>(n), false)
            } else {
                (v, _) = s.dynamic_dottype(assert_as<&ir::DynamicTypeAssertExpr>(n), false)
            }
            if v.op != ssa::OP_LOAD {
                s.fatalf("dottype of non-load")
            }
            if v.args[1] != s.mem() {
                s.fatalf("memory no longer live from dottype load")
            }
            return v.args[0]
        }
        _ => {
            s.fatalf("unhandled addr %v", n.op())
            return nil
        }
    }
}

// State.can_ssa reports whether n is SSA-able.
// n must be an ONAME (or an ODOT sequence with an ONAME base).
function (mutable s: &State_inner).can_ssa(mutable n: ir::Node) -> boolean {
    if base::flag.n != 0 {
        return false
    }
    loop {
        let nn = n
        if nn.op() == ir::ODOT {
            let nn = assert_as<&ir::SelectorExpr>(nn)
            n = nn.x
            continue
        }
        if nn.op() == ir::OINDEX {
            let nn = assert_as<&ir::IndexExpr>(nn)
            if nn.x.type().is_array() {
                n = nn.x
                continue
            }
        }
        break
    }
    if n.op() != ir::ONAME {
        return false
    }
    return s.can_ssa_name(assert_as<&ir::Name>(n)) and ssa::can_ssa(n.type())
}

function (s: &State_inner).can_ssa_name(mutable name: &ir::Name) -> boolean {
    if name.addrtaken() or not name.on_stack() {
        return false
    }
    when name.class is {
        ir::PPARAMOUT => {
            if s.hasdefer {
                return false
            }
            if s.cx_unsafe_args {
                return false
            }
        }
    }
    return true
}

// State.expr_ptr evaluates n to a pointer and nil-checks it.
function (mutable s: &State_inner).expr_ptr(n: ir::Node, bounded: boolean, lineno: src::XPos) -> &ssa::Value {
    let mutable p = s.expr(n)
    if bounded or n.non_nil() {
        if s.f.frontend().debug_checknil() and lineno.line() > 1 {
            s.f.warnl(lineno, "removed nil check")
        }
        return p
    }
    p = s.nil_check(p)
    return p
}

// State.nil_check generates nil pointer checking code.
// Used only for automatically inserted nil checks,
// not for user code like 'x != nil'.
// Returns a "definitely not nil" copy of x to ensure proper ordering
// of the uses of the post-nilcheck pointer.
function (mutable s: &State_inner).nil_check(ptr: &ssa::Value) -> &ssa::Value {
    if base::debug.disable_nil != 0 or s.curfn.nil_check_disabled() {
        return ptr
    }
    return s.new_value2(ssa::OP_NIL_CHECK, ptr.type, ptr, s.mem())
}

// State.bounds_check_array_index generates bounds checking code for array indexing operations.
function (mutable s: &State_inner).bounds_check_array_index(n: ir::Node) {
    if n.op() != ir::OINDEX {
        return
    }
    let mutable nn = assert_as<&ir::IndexExpr>(n)
    let mutable typ = nn.x.type()
    if typ.is_array() {
        _ = s.expr(nn.x)
        let idx = s.expr(nn.index)
        let len = s.const_int(types::types[types::TINT], typ.num_elem())
        s.bounds_check(idx, len, ssa::BOUNDS_INDEX, nn.bounded())
    }
}

// State.bounds_check generates bounds checking code. Checks if 0 <= idx <[=] len, branches to exit if not.
// Starts a new block on return.
// On input, len must be converted to full int width and be nonnegative.
// Returns idx converted to full int width.
// If bounded is true then caller guarantees the index is not out of bounds
// (but boundsCheck will still extend the index to full int width).
function (mutable s: &State_inner).bounds_check(mutable idx: &ssa::Value, len: &ssa::Value, mutable kind: ssa::BoundsKind, bounded: boolean) -> &ssa::Value {
    idx = s.extend_index(idx, len, kind, bounded)
    if bounded or base::flag.b != 0 {
        return idx
    }
    let b_next = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_panic = s.f.new_block(ssa::BLOCK_EXIT)
    if not idx.type.is_signed() {
        when kind is {
            ssa::BOUNDS_INDEX => {
                kind = ssa::BOUNDS_INDEX_U
            }
            ssa::BOUNDS_SLICE_ALEN => {
                kind = ssa::BOUNDS_SLICE_ALEN_U
            }
            ssa::BOUNDS_SLICE_ACAP => {
                kind = ssa::BOUNDS_SLICE_ACAP_U
            }
            ssa::BOUNDS_SLICE_B => {
                kind = ssa::BOUNDS_SLICE_BU
            }
            ssa::BOUNDS_SLICE3_ALEN => {
                kind = ssa::BOUNDS_SLICE3_ALEN_U
            }
            ssa::BOUNDS_SLICE3_ACAP => {
                kind = ssa::BOUNDS_SLICE3_ACAP_U
            }
            ssa::BOUNDS_SLICE3_B => {
                kind = ssa::BOUNDS_SLICE3_BU
            }
            ssa::BOUNDS_SLICE3_C => {
                kind = ssa::BOUNDS_SLICE3_CU
            }
        }
    }
    let mutable cmp: &ssa::Value = nil
    if kind == ssa::BOUNDS_INDEX or kind == ssa::BOUNDS_INDEX_U {
        cmp = s.new_value2(ssa::OP_IS_IN_BOUNDS, types::types[types::TBOOL], idx, len)
    } else {
        cmp = s.new_value2(ssa::OP_IS_SLICE_IN_BOUNDS, types::types[types::TBOOL], idx, len)
    }
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_LIKELY
    b.add_edge_to(b_next)
    b.add_edge_to(b_panic)
    s.start_block(b_panic)
    if arch.link_arch.arch.family == sys::WASM {
        s.rtcall(bounds_check_func[kind], false, nil, idx, len)
    } else {
        let mem = s.new_value3_i(ssa::OP_PANIC_BOUNDS, types::type_mem, kind as int64, idx, len, s.mem())
        s.end_block().set_control(mem)
    }
    s.start_block(b_next)
    if base::flag.cfg.spectre_index {
        let mutable op = ssa::OP_SPECTRE_INDEX
        if kind != ssa::BOUNDS_INDEX and kind != ssa::BOUNDS_INDEX_U {
            op = ssa::OP_SPECTRE_SLICE_INDEX
        }
        idx = s.new_value2(op, types::types[types::TINT], idx, len)
    }
    return idx
}

// If cmp (a bool) is false, panic using the given function.
function (mutable s: &State_inner).check(cmp: &ssa::Value, fn: &obj::LSym) {
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_LIKELY
    let b_next = s.f.new_block(ssa::BLOCK_PLAIN)
    let line = s.peek_pos()
    let pos = base::ctxt.pos_table.pos(line)
    let fl = FuncLine { f: fn, base: pos.base(), line: pos.line() }
    let mutable b_panic = s.panics[fl]
    if b_panic == nil {
        b_panic = s.f.new_block(ssa::BLOCK_PLAIN)
        s.panics[fl] = b_panic
        s.start_block(b_panic)
        s.rtcall(fn, false, nil)
    }
    b.add_edge_to(b_next)
    b.add_edge_to(b_panic)
    s.start_block(b_next)
}

function (mutable s: &State_inner).int_divide(n: ir::Node, a: &ssa::Value, b: &ssa::Value) -> &ssa::Value {
    let mutable needcheck = true
    when b.op is {
        ssa::OP_CONST8 | ssa::OP_CONST16 | ssa::OP_CONST32 | ssa::OP_CONST64 => {
            if b.aux_int != 0 {
                needcheck = false
            }
        }
    }
    if needcheck {
        let cmp = s.new_value2(s.ssa_op(ir::ONE, n.type()), types::types[types::TBOOL], b, s.zero_val(n.type()))
        s.check(cmp, ir::syms.panicdivide)
    }
    return s.new_value2(s.ssa_op(n.op(), n.type()), a.type, a, b)
}

// State.rtcall issues a call to the given runtime function fn with the listed args.
// Returns a slice of results of the given result types.
// The call is added to the end of the current block.
// If returns is false, the block is marked as an exit block.
function (mutable s: &State_inner).rtcall(fn: &obj::LSym, returns: boolean, results: [&types::Type], args: [&ssa::Value]...) -> [&ssa::Value] {
    s.prev_call = nil
    let mutable off = base::ctxt.arch.arch.fixed_frame_size
    let mutable call_args: [&ssa::Value] = nil
    let mutable call_arg_types: [&types::Type] = nil
    for arg in args {
        let mutable t = arg.type
        off = types::round_up(off, t.alignment())
        let size = t.size()
        call_args = call_args.appending(arg)
        call_arg_types = call_arg_types.appending(t)
        off += size
    }
    off = types::round_up(off, types::reg_size as int64)
    let mutable call: &ssa::Value = nil
    let mutable aux = ssa::static_aux_call(fn, s.f.abi_default.abi_analyze_types(call_arg_types, results))
    call_args = call_args.appending(s.mem())
    call = s.new_value0_a(ssa::OP_STATIC_LE_CALL, aux.late_expansion_result_type(), aux)
    call.add_args(call_args...)
    s.vars[mem_var] = s.new_value1_i(ssa::OP_SELECT_N, types::type_mem, results.length() as int64, call)
    if not returns {
        let mutable b = s.end_block()
        b.kind = ssa::BLOCK_EXIT
        b.set_control(call)
        call.aux_int = off - base::ctxt.arch.arch.fixed_frame_size
        if results.length() > 0 {
            s.fatalf("panic call can't have results")
        }
        return nil
    }
    let mutable res = ([&ssa::Value])::with_length(results.length())
    for (i, t) in results {
        off = types::round_up(off, t.alignment())
        res[i] = s.result_of_call(call, i as int64, t)
        off += t.size()
    }
    off = types::round_up(off, types::ptr_size as int64)
    call.aux_int = off
    return res
}

// do *left = right for type t.
function (mutable s: &State_inner).store_type(mutable t: &types::Type, left: &ssa::Value, right: &ssa::Value, skip: SkipMask, left_is_stmt: boolean) {
    s.instrument(t, left, INSTRUMENT_WRITE)
    if skip == 0 and (not t.has_pointers() or ssa::is_stack_addr(left)) {
        s.vars[mem_var] = s.new_value3_apos(ssa::OP_STORE, types::type_mem, t, left, right, s.mem(), left_is_stmt)
        return
    }
    s.store_type_scalars(t, left, right, skip)
    if skip & SKIP_PTR == 0 and t.has_pointers() {
        s.store_type_ptrs(t, left, right)
    }
}

// do *left = right for all scalar (non-pointer) parts of t.
function (mutable s: &State_inner).store_type_scalars(mutable t: &types::Type, left: &ssa::Value, right: &ssa::Value, skip: SkipMask) {
    when {
        t.is_boolean() or t.is_integer() or t.is_float() or t.is_complex() or t.is_simd() => {
            s.store(t, left, right)
        }
        t.is_ptr_shaped() => {
            if t.is_ptr() and t.elem().not_in_heap() {
                s.store(t, left, right)
            }
        }
        t.is_string() => {
            if skip & SKIP_LEN != 0 {
                return
            }
            let len = s.new_value1(ssa::OP_STRING_LEN, types::types[types::TINT], right)
            let len_addr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.int_ptr, s.config.ptr_size, left)
            s.store(types::types[types::TINT], len_addr, len)
        }
        t.is_slice() => {
            if skip & SKIP_LEN == 0 {
                let len = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], right)
                let len_addr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.int_ptr, s.config.ptr_size, left)
                s.store(types::types[types::TINT], len_addr, len)
            }
            if skip & SKIP_CAP == 0 {
                let cap = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], right)
                let cap_addr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.int_ptr, 2 * s.config.ptr_size, left)
                s.store(types::types[types::TINT], cap_addr, cap)
            }
        }
        t.is_interface() => {
            let itab = s.new_value1(ssa::OP_I_TAB, s.f.config.types.byte_ptr, right)
            s.store(types::types[types::TUINTPTR], left, itab)
        }
        is_struct_not_simd(t) => {
            let n = t.num_fields()
            {
                let mutable i = 0
                while i < n {
                    let mutable ft = t.field_type(i)
                    let addr = s.new_value1_i(ssa::OP_OFF_PTR, ft.ptr_to(), t.field_off(i), left)
                    let val = s.new_value1_i(ssa::OP_STRUCT_SELECT, ft, i as int64, right)
                    s.store_type_scalars(ft, addr, val, 0)
                    i += 1
                }
            }
        }
        t.is_array() and t.size() == 0 => {
        }
        t.is_array() and t.num_elem() == 1 => {
            s.store_type_scalars(t.elem(), left, s.new_value1_i(ssa::OP_ARRAY_SELECT, t.elem(), 0, right), 0)
        }
        _ => {
            s.fatalf("bad write barrier type %v", t)
        }
    }
}

// do *left = right for all pointer parts of t.
function (mutable s: &State_inner).store_type_ptrs(mutable t: &types::Type, left: &ssa::Value, right: &ssa::Value) {
    when {
        t.is_ptr_shaped() => {
            if t.is_ptr() and t.elem().not_in_heap() {
                break
            }
            s.store(t, left, right)
        }
        t.is_string() => {
            let ptr = s.new_value1(ssa::OP_STRING_PTR, s.f.config.types.byte_ptr, right)
            s.store(s.f.config.types.byte_ptr, left, ptr)
        }
        t.is_slice() => {
            let el_type = types::new_ptr(t.elem())
            let ptr = s.new_value1(ssa::OP_SLICE_PTR, el_type, right)
            s.store(el_type, left, ptr)
        }
        t.is_interface() => {
            let idata = s.new_value1(ssa::OP_I_DATA, s.f.config.types.byte_ptr, right)
            let idata_addr = s.new_value1_i(ssa::OP_OFF_PTR, s.f.config.types.byte_ptr_ptr, s.config.ptr_size, left)
            s.store(s.f.config.types.byte_ptr, idata_addr, idata)
        }
        is_struct_not_simd(t) => {
            let n = t.num_fields()
            {
                let mutable i = 0
                while i < n {
                    let mutable ft = t.field_type(i)
                    if not ft.has_pointers() {
                        i += 1
                        continue
                    }
                    let addr = s.new_value1_i(ssa::OP_OFF_PTR, ft.ptr_to(), t.field_off(i), left)
                    let val = s.new_value1_i(ssa::OP_STRUCT_SELECT, ft, i as int64, right)
                    s.store_type_ptrs(ft, addr, val)
                    i += 1
                }
            }
        }
        t.is_array() and t.size() == 0 => {
        }
        t.is_array() and t.num_elem() == 1 => {
            s.store_type_ptrs(t.elem(), left, s.new_value1_i(ssa::OP_ARRAY_SELECT, t.elem(), 0, right))
        }
        _ => {
            s.fatalf("bad write barrier type %v", t)
        }
    }
}

// State.put_arg evaluates n for the purpose of passing it as an argument to a function and returns the value for the call.
function (mutable s: &State_inner).put_arg(n: ir::Node, t: &types::Type) -> &ssa::Value {
    let mutable a: &ssa::Value = nil
    if not ssa::can_ssa(t) {
        a = s.new_value2(ssa::OP_DEREFERENCE, t, s.addr(n), s.mem())
    } else {
        a = s.expr(n)
    }
    return a
}

// State.slice computes the slice v[i:j:k] and returns ptr, len, and cap of result.
// i,j,k may be nil, in which case they are set to their default value.
// v may be a slice, string or pointer to an array.
function (mutable s: &State_inner).slice(v: &ssa::Value, mutable i: &ssa::Value, mutable j: &ssa::Value, mutable k: &ssa::Value, bounded: boolean) -> (&ssa::Value, &ssa::Value, &ssa::Value) {
    let mutable t = v.type
    let mutable ptr: &ssa::Value = nil
    let mutable len: &ssa::Value = nil
    let mutable cap: &ssa::Value = nil
    when {
        t.is_slice() => {
            ptr = s.new_value1(ssa::OP_SLICE_PTR, types::new_ptr(t.elem()), v)
            len = s.new_value1(ssa::OP_SLICE_LEN, types::types[types::TINT], v)
            cap = s.new_value1(ssa::OP_SLICE_CAP, types::types[types::TINT], v)
        }
        t.is_string() => {
            ptr = s.new_value1(ssa::OP_STRING_PTR, types::new_ptr(types::types[types::TUINT8]), v)
            len = s.new_value1(ssa::OP_STRING_LEN, types::types[types::TINT], v)
            cap = len
        }
        t.is_ptr() => {
            if not t.elem().is_array() {
                s.fatalf("bad ptr to array in slice %v\n", t)
            }
            let nv = s.nil_check(v)
            ptr = s.new_value1(ssa::OP_COPY, types::new_ptr(t.elem().elem()), nv)
            len = s.const_int(types::types[types::TINT], t.elem().num_elem())
            cap = len
        }
        _ => {
            s.fatalf("bad type in slice %v\n", t)
        }
    }
    if i == nil {
        i = s.const_int(types::types[types::TINT], 0)
    }
    if j == nil {
        j = len
    }
    let mutable three = true
    if k == nil {
        three = false
        k = cap
    }
    if three {
        if k != cap {
            let mutable kind = ssa::BOUNDS_SLICE3_ALEN
            if t.is_slice() {
                kind = ssa::BOUNDS_SLICE3_ACAP
            }
            k = s.bounds_check(k, cap, kind, bounded)
        }
        if j != k {
            j = s.bounds_check(j, k, ssa::BOUNDS_SLICE3_B, bounded)
        }
        i = s.bounds_check(i, j, ssa::BOUNDS_SLICE3_C, bounded)
    } else {
        if j != k {
            let mutable kind = ssa::BOUNDS_SLICE_ALEN
            if t.is_slice() {
                kind = ssa::BOUNDS_SLICE_ACAP
            }
            j = s.bounds_check(j, k, kind, bounded)
        }
        i = s.bounds_check(i, j, ssa::BOUNDS_SLICE_B, bounded)
    }
    let sub_op = s.ssa_op(ir::OSUB, types::types[types::TINT])
    let mul_op = s.ssa_op(ir::OMUL, types::types[types::TINT])
    let and_op = s.ssa_op(ir::OAND, types::types[types::TINT])
    let rlen = s.new_value2(sub_op, types::types[types::TINT], j, i)
    let mutable rcap = rlen
    if j != k and not t.is_string() {
        rcap = s.new_value2(sub_op, types::types[types::TINT], k, i)
    }
    if (i.op == ssa::OP_CONST64 or i.op == ssa::OP_CONST32) and i.aux_int == 0 {
        return (ptr, rlen, rcap)
    }
    let stride = s.const_int(types::types[types::TINT], ptr.type.elem().size())
    let mutable delta = s.new_value2(mul_op, types::types[types::TINT], i, stride)
    let mask = s.new_value1(ssa::OP_SLICEMASK, types::types[types::TINT], rcap)
    delta = s.new_value2(and_op, types::types[types::TINT], delta, mask)
    let rptr = s.new_value2(ssa::OP_ADD_PTR, ptr.type, ptr, delta)
    return (rptr, rlen, rcap)
}

struct U642fcvtTab {
    leq: ssa::Op,
    cvt2_f: ssa::Op,
    and: ssa::Op,
    rsh: ssa::Op,
    or: ssa::Op,
    add: ssa::Op,
    one: (&State_inner, &types::Type, int64) -> &ssa::Value,
}

let mutable u64_f64 = U642fcvtTab {
    leq: ssa::OP_LEQ64,
    cvt2_f: ssa::OP_CVT64TO64_F,
    and: ssa::OP_AND64,
    rsh: ssa::OP_RSH64_UX64,
    or: ssa::OP_OR64,
    add: ssa::OP_ADD64_F,
    one: (&State_inner)::const_int64,
}

let mutable u64_f32 = U642fcvtTab {
    leq: ssa::OP_LEQ64,
    cvt2_f: ssa::OP_CVT64TO32_F,
    and: ssa::OP_AND64,
    rsh: ssa::OP_RSH64_UX64,
    or: ssa::OP_OR64,
    add: ssa::OP_ADD32_F,
    one: (&State_inner)::const_int64,
}

function (mutable s: &State_inner).uint64_tofloat64(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.uint64_tofloat(&u64_f64, n, x, ft, tt)
}

function (mutable s: &State_inner).uint64_tofloat32(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.uint64_tofloat(&u64_f32, n, x, ft, tt)
}

function (mutable s: &State_inner).uint64_tofloat(cvttab: &U642fcvtTab, n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    let cmp = s.new_value2(cvttab.leq, types::types[types::TBOOL], s.zero_val(ft), x)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_LIKELY
    let mutable b_then = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable b_else = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_after = s.f.new_block(ssa::BLOCK_PLAIN)
    b.add_edge_to(b_then)
    s.start_block(b_then)
    let a0 = s.new_value1(cvttab.cvt2_f, tt, x)
    s.vars[n] = a0
    s.end_block()
    b_then.add_edge_to(b_after)
    b.add_edge_to(b_else)
    s.start_block(b_else)
    let one = cvttab.one(s, ft, 1)
    let y = s.new_value2(cvttab.and, ft, x, one)
    let mutable z = s.new_value2(cvttab.rsh, ft, x, one)
    z = s.new_value2(cvttab.or, ft, z, y)
    let a = s.new_value1(cvttab.cvt2_f, tt, z)
    let a1 = s.new_value2(cvttab.add, tt, a, a)
    s.vars[n] = a1
    s.end_block()
    b_else.add_edge_to(b_after)
    s.start_block(b_after)
    return s.variable(n, n.type())
}

struct U322fcvtTab {
    cvt_i2_f: ssa::Op,
    cvt_f2_f: ssa::Op,
}

let mutable u32_f64 = U322fcvtTab { cvt_i2_f: ssa::OP_CVT32TO64_F, cvt_f2_f: ssa::OP_COPY }

let mutable u32_f32 = U322fcvtTab { cvt_i2_f: ssa::OP_CVT32TO32_F, cvt_f2_f: ssa::OP_CVT64_FTO32_F }

function (mutable s: &State_inner).uint32_tofloat64(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.uint32_tofloat(&u32_f64, n, x, ft, tt)
}

function (mutable s: &State_inner).uint32_tofloat32(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.uint32_tofloat(&u32_f32, n, x, ft, tt)
}

function (mutable s: &State_inner).uint32_tofloat(cvttab: &U322fcvtTab, n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    let cmp = s.new_value2(ssa::OP_LEQ32, types::types[types::TBOOL], s.zero_val(ft), x)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_LIKELY
    let mutable b_then = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable b_else = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_after = s.f.new_block(ssa::BLOCK_PLAIN)
    b.add_edge_to(b_then)
    s.start_block(b_then)
    let a0 = s.new_value1(cvttab.cvt_i2_f, tt, x)
    s.vars[n] = a0
    s.end_block()
    b_then.add_edge_to(b_after)
    b.add_edge_to(b_else)
    s.start_block(b_else)
    let a1 = s.new_value1(ssa::OP_CVT32TO64_F, types::types[types::TFLOAT64], x)
    let two_to_the32 = s.const_float64(types::types[types::TFLOAT64], (1 << 32) as float)
    let a2 = s.new_value2(ssa::OP_ADD64_F, types::types[types::TFLOAT64], a1, two_to_the32)
    let a3 = s.new_value1(cvttab.cvt_f2_f, tt, a2)
    s.vars[n] = a3
    s.end_block()
    b_else.add_edge_to(b_after)
    s.start_block(b_after)
    return s.variable(n, n.type())
}

// State.reference_type_builtin generates code for the len/cap builtins for maps and channels.
function (mutable s: &State_inner).reference_type_builtin(mutable n: &ir::UnaryExpr, x: &ssa::Value) -> &ssa::Value {
    if not n.x.type().is_map() and not n.x.type().is_chan() {
        s.fatalf("node must be a map or a channel")
    }
    if n.x.type().is_chan() and n.op() == ir::OLEN {
        s.fatalf("cannot inline len(chan)")
    }
    if n.x.type().is_chan() and n.op() == ir::OCAP {
        s.fatalf("cannot inline cap(chan)")
    }
    if n.x.type().is_map() and n.op() == ir::OCAP {
        s.fatalf("cannot inline cap(map)")
    }
    let mutable len_type = n.type()
    let nil_value = s.const_nil(types::types[types::TUINTPTR])
    let cmp = s.new_value2(ssa::OP_EQ_PTR, types::types[types::TBOOL], x, nil_value)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_UNLIKELY
    let mutable b_then = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable b_else = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_after = s.f.new_block(ssa::BLOCK_PLAIN)
    b.add_edge_to(b_then)
    s.start_block(b_then)
    s.vars[n] = s.zero_val(len_type)
    s.end_block()
    b_then.add_edge_to(b_after)
    b.add_edge_to(b_else)
    s.start_block(b_else)
    when n.op() is {
        ir::OLEN => {
            if n.x.type().is_map() {
                let load_type = reflectdata::map_type().field(0).type
                let load = s.load(load_type, x)
                s.vars[n] = s.conv(nil, load, load_type, len_type)
            } else {
                s.vars[n] = s.load(len_type, x)
            }
        }
        ir::OCAP => {
            let sw = s.new_value1_i(ssa::OP_OFF_PTR, len_type.ptr_to(), len_type.size(), x)
            s.vars[n] = s.load(len_type, sw)
        }
        _ => {
            s.fatalf("op must be OLEN or OCAP")
        }
    }
    s.end_block()
    b_else.add_edge_to(b_after)
    s.start_block(b_after)
    return s.variable(n, len_type)
}

struct F2uCvtTab {
    ltf: ssa::Op,
    cvt2_u: ssa::Op,
    subf: ssa::Op,
    or: ssa::Op,
    float_value: (&State_inner, &types::Type, float) -> &ssa::Value,
    int_value: (&State_inner, &types::Type, int64) -> &ssa::Value,
    cutoff: uint64,
}

let mutable f32_u64 = F2uCvtTab {
    ltf: ssa::OP_LESS32_F,
    cvt2_u: ssa::OP_CVT32_FTO64,
    subf: ssa::OP_SUB32_F,
    or: ssa::OP_OR64,
    float_value: (&State_inner)::const_float32,
    int_value: (&State_inner)::const_int64,
    cutoff: 1 << 63,
}

let mutable f64_u64 = F2uCvtTab {
    ltf: ssa::OP_LESS64_F,
    cvt2_u: ssa::OP_CVT64_FTO64,
    subf: ssa::OP_SUB64_F,
    or: ssa::OP_OR64,
    float_value: (&State_inner)::const_float64,
    int_value: (&State_inner)::const_int64,
    cutoff: 1 << 63,
}

let mutable f32_u32 = F2uCvtTab {
    ltf: ssa::OP_LESS32_F,
    cvt2_u: ssa::OP_CVT32_FTO32,
    subf: ssa::OP_SUB32_F,
    or: ssa::OP_OR32,
    float_value: (&State_inner)::const_float32,
    int_value: function(mutable s: &State_inner, t: &types::Type, v: int64) -> &ssa::Value {
        return s.const_int32(t, v as int32)
    },
    cutoff: 1 << 31,
}

let mutable f64_u32 = F2uCvtTab {
    ltf: ssa::OP_LESS64_F,
    cvt2_u: ssa::OP_CVT64_FTO32,
    subf: ssa::OP_SUB64_F,
    or: ssa::OP_OR32,
    float_value: (&State_inner)::const_float64,
    int_value: function(mutable s: &State_inner, t: &types::Type, v: int64) -> &ssa::Value {
        return s.const_int32(t, v as int32)
    },
    cutoff: 1 << 31,
}

function (mutable s: &State_inner).float32_to_uint64(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.float_to_uint(&f32_u64, n, x, ft, tt)
}

function (mutable s: &State_inner).float64_to_uint64(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.float_to_uint(&f64_u64, n, x, ft, tt)
}

function (mutable s: &State_inner).float32_to_uint32(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.float_to_uint(&f32_u32, n, x, ft, tt)
}

function (mutable s: &State_inner).float64_to_uint32(n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    return s.float_to_uint(&f64_u32, n, x, ft, tt)
}

function (mutable s: &State_inner).float_to_uint(cvttab: &F2uCvtTab, n: ir::Node, x: &ssa::Value, ft: &types::Type, tt: &types::Type) -> &ssa::Value {
    let cutoff = cvttab.float_value(s, ft, cvttab.cutoff as float)
    let cmp = s.new_value_or_sf_call2(cvttab.ltf, types::types[types::TBOOL], x, cutoff)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cmp)
    b.likely = ssa::BRANCH_LIKELY
    let mutable b_then: &ssa::Block = nil
    let mutable b_zero: &ssa::Block = nil
    let new_conversion = base::convert_hash.match_pos_with_info(n.pos(), "U", nil)
    if new_conversion {
        b_zero = s.f.new_block(ssa::BLOCK_PLAIN)
        b_then = s.f.new_block(ssa::BLOCK_IF)
    } else {
        b_then = s.f.new_block(ssa::BLOCK_PLAIN)
    }
    let mutable b_else = s.f.new_block(ssa::BLOCK_PLAIN)
    let b_after = s.f.new_block(ssa::BLOCK_PLAIN)
    b.add_edge_to(b_then)
    s.start_block(b_then)
    let a0 = s.new_value_or_sf_call1(cvttab.cvt2_u, tt, x)
    s.vars[n] = a0
    if new_conversion {
        let cmpz = s.new_value_or_sf_call2(cvttab.ltf, types::types[types::TBOOL], x, cvttab.float_value(s, ft, 0.0))
        s.end_block()
        b_then.set_control(cmpz)
        b_then.add_edge_to(b_zero)
        b_then.likely = ssa::BRANCH_UNLIKELY
        b_then.add_edge_to(b_after)
        s.start_block(b_zero)
        s.vars[n] = cvttab.int_value(s, tt, 0)
        s.end_block()
        b_zero.add_edge_to(b_after)
    } else {
        s.end_block()
        b_then.add_edge_to(b_after)
    }
    b.add_edge_to(b_else)
    s.start_block(b_else)
    let mutable y = s.new_value_or_sf_call2(cvttab.subf, ft, x, cutoff)
    y = s.new_value_or_sf_call1(cvttab.cvt2_u, tt, y)
    let z = cvttab.int_value(s, tt, (-cvttab.cutoff) as int64)
    let a1 = s.new_value2(cvttab.or, tt, y, z)
    s.vars[n] = a1
    s.end_block()
    b_else.add_edge_to(b_after)
    s.start_block(b_after)
    return s.variable(n, n.type())
}

// State.dottype generates SSA for a type assertion node.
// commaok indicates whether to panic or return a bool.
// If commaok is false, resok will be nil.
function (mutable s: &State_inner).dottype(mutable n: &ir::TypeAssertExpr, commaok: boolean) -> (&ssa::Value, &ssa::Value) {
    let mutable iface = s.expr(n.x)
    let target = s.reflect_type(n.type())
    let mutable target_itab: &ssa::Value = nil
    if n.i_tab != nil {
        target_itab = s.expr(n.i_tab)
    }
    if n.use_nil_panic {
        if commaok {
            base::fatalf("unexpected *ir.TypeAssertExpr with UseNilPanic == true && commaok == true")
        }
        if n.type().is_interface() {
            base::fatalf("unexpected *ir.TypeAssertExpr with UseNilPanic == true && Type().IsInterface() == true")
        }
        let typs = s.f.config.types
        iface = s.new_value2(ssa::OP_I_MAKE, iface.type, s.nil_check(s.new_value1(ssa::OP_I_TAB, typs.byte_ptr, iface)), s.new_value1(ssa::OP_I_DATA, typs.byte_ptr, iface))
    }
    return s.dottype1(n.pos(), n.x.type(), n.type(), iface, nil, target, target_itab, commaok, n.descriptor)
}

function (mutable s: &State_inner).dynamic_dottype(mutable n: &ir::DynamicTypeAssertExpr, commaok: boolean) -> (&ssa::Value, &ssa::Value) {
    let iface = s.expr(n.x)
    let mutable source: &ssa::Value = nil
    let mutable target: &ssa::Value = nil
    let mutable target_itab: &ssa::Value = nil
    if n.src_r_type != nil {
        source = s.expr(n.src_r_type)
    }
    if not n.x.type().is_empty_interface() and not n.type().is_interface() {
        let byteptr = s.f.config.types.byte_ptr
        target_itab = s.expr(n.i_tab)
        target = s.load(byteptr, s.new_value1_i(ssa::OP_OFF_PTR, byteptr, rttype::i_tab.offset_of("Type"), target_itab))
    } else {
        target = s.expr(n.r_type)
    }
    return s.dottype1(n.pos(), n.x.type(), n.type(), iface, source, target, target_itab, commaok, nil)
}

// State.dottype1 implements a x.(T) operation. iface is the argument (x), dst is the type we're asserting to (T)
// and src is the type we're asserting from.
// source is the *runtime._type of src
// target is the *runtime._type of dst.
// If src is a nonempty interface and dst is not an interface, targetItab is an itab representing (dst, src). Otherwise it is nil.
// commaok is true if the caller wants a boolean success value. Otherwise, the generated code panics if the conversion fails.
// descriptor is a compiler-allocated internal/abi.TypeAssert whose address is passed to runtime.typeAssert when
// the target type is a compile-time-known non-empty interface. It may be nil.
function (mutable s: &State_inner).dottype1(pos: src::XPos, mutable src: &types::Type, mutable dst: &types::Type, iface: &ssa::Value, source: &ssa::Value, target: &ssa::Value, target_itab: &ssa::Value, commaok: boolean, descriptor: &obj::LSym) -> (&ssa::Value, &ssa::Value) {
    let mutable res: &ssa::Value = nil
    let mutable resok: &ssa::Value = nil
    let typs = s.f.config.types
    let byteptr = typs.byte_ptr
    if dst.is_interface() {
        if dst.is_empty_interface() {
            if base::debug.type_assert > 0 {
                base::warnf_at(pos, "type assertion inlined")
            }
            let itab = s.new_value1(ssa::OP_I_TAB, byteptr, iface)
            let cond = s.new_value2(ssa::OP_NEQ_PTR, types::types[types::TBOOL], itab, s.const_nil(byteptr))
            if src.is_empty_interface() and commaok {
                return (iface, cond)
            }
            let mutable b = s.end_block()
            b.kind = ssa::BLOCK_IF
            b.set_control(cond)
            b.likely = ssa::BRANCH_LIKELY
            let mutable b_ok = s.f.new_block(ssa::BLOCK_PLAIN)
            let mutable b_fail = s.f.new_block(ssa::BLOCK_PLAIN)
            b.add_edge_to(b_ok)
            b.add_edge_to(b_fail)
            if not commaok {
                s.start_block(b_fail)
                s.rtcall(ir::syms.panicnildottype, false, nil, target)
                s.start_block(b_ok)
                if src.is_empty_interface() {
                    res = iface
                    return (res, resok)
                }
                let off = s.new_value1_i(ssa::OP_OFF_PTR, byteptr, rttype::i_tab.offset_of("Type"), itab)
                let typ = s.load(byteptr, off)
                let idata = s.new_value1(ssa::OP_I_DATA, byteptr, iface)
                res = s.new_value2(ssa::OP_I_MAKE, dst, typ, idata)
                return (res, resok)
            }
            s.start_block(b_ok)
            let off = s.new_value1_i(ssa::OP_OFF_PTR, byteptr, rttype::i_tab.offset_of("Type"), itab)
            s.vars[typ_var] = s.load(byteptr, off)
            s.end_block()
            s.start_block(b_fail)
            s.vars[typ_var] = itab
            s.end_block()
            let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
            b_ok.add_edge_to(b_end)
            b_fail.add_edge_to(b_end)
            s.start_block(b_end)
            let idata = s.new_value1(ssa::OP_I_DATA, byteptr, iface)
            res = s.new_value2(ssa::OP_I_MAKE, dst, s.variable(typ_var, byteptr), idata)
            resok = cond
            s.vars.remove(typ_var)
            return (res, resok)
        }
        if base::debug.type_assert > 0 {
            base::warnf_at(pos, "type assertion not inlined")
        }
        let mutable itab = s.new_value1(ssa::OP_I_TAB, byteptr, iface)
        let data = s.new_value1(ssa::OP_I_DATA, types::types[types::TUNSAFEPTR], iface)
        let b_nil = s.f.new_block(ssa::BLOCK_PLAIN)
        let b_non_nil = s.f.new_block(ssa::BLOCK_PLAIN)
        let b_merge = s.f.new_block(ssa::BLOCK_PLAIN)
        let cond = s.new_value2(ssa::OP_NEQ_PTR, types::types[types::TBOOL], itab, s.const_nil(byteptr))
        let mutable b = s.end_block()
        b.kind = ssa::BLOCK_IF
        b.set_control(cond)
        b.likely = ssa::BRANCH_LIKELY
        b.add_edge_to(b_non_nil)
        b.add_edge_to(b_nil)
        s.start_block(b_nil)
        if commaok {
            s.vars[typ_var] = itab
            let mutable b = s.end_block()
            b.add_edge_to(b_merge)
        } else {
            s.rtcall(ir::syms.panicnildottype, false, nil, target)
        }
        s.start_block(b_non_nil)
        let mutable typ = itab
        if not src.is_empty_interface() {
            typ = s.load(byteptr, s.new_value1_i(ssa::OP_OFF_PTR, byteptr, rttype::i_tab.offset_of("Type"), itab))
        }
        let mutable d: &ssa::Value = nil
        if descriptor != nil {
            d = s.new_value1_a(ssa::OP_ADDR, byteptr, descriptor, s.sb)
            if base::flag.n == 0 and rtabi::use_interface_switch_cache(arch.link_arch.arch.family) {
                if intrinsics.lookup(arch.link_arch.arch, "internal/runtime/atomic", "Loadp") == nil {
                    s.fatalf("atomic load not available")
                }
                let mutable mul: ssa::Op = 0
                let mutable and_also: ssa::Op = 0
                let mutable add: ssa::Op = 0
                let mutable zext: ssa::Op = 0
                if s.config.ptr_size == 4 {
                    mul = ssa::OP_MUL32
                    and_also = ssa::OP_AND32
                    add = ssa::OP_ADD32
                    zext = ssa::OP_COPY
                } else {
                    mul = ssa::OP_MUL64
                    and_also = ssa::OP_AND64
                    add = ssa::OP_ADD64
                    zext = ssa::OP_ZERO_EXT32TO64
                }
                let loop_head = s.f.new_block(ssa::BLOCK_PLAIN)
                let loop_body = s.f.new_block(ssa::BLOCK_PLAIN)
                let cache_hit = s.f.new_block(ssa::BLOCK_PLAIN)
                let cache_miss = s.f.new_block(ssa::BLOCK_PLAIN)
                let atomic_load = s.new_value2(ssa::OP_ATOMIC_LOAD_PTR, types::new_tuple(typs.byte_ptr, types::type_mem), d, s.mem())
                let cache = s.new_value1(ssa::OP_SELECT0, typs.byte_ptr, atomic_load)
                s.vars[mem_var] = s.new_value1(ssa::OP_SELECT1, types::type_mem, atomic_load)
                let mutable hash: &ssa::Value = nil
                if src.is_empty_interface() {
                    hash = s.new_value2(ssa::OP_LOAD, typs.u_int32, s.new_value1_i(ssa::OP_OFF_PTR, typs.u_int32_ptr, rttype::type_val.offset_of("Hash"), typ), s.mem())
                } else {
                    hash = s.new_value2(ssa::OP_LOAD, typs.u_int32, s.new_value1_i(ssa::OP_OFF_PTR, typs.u_int32_ptr, rttype::i_tab.offset_of("Hash"), itab), s.mem())
                }
                hash = s.new_value1(zext, typs.uintptr, hash)
                s.vars[hash_var] = hash
                let mask = s.new_value2(ssa::OP_LOAD, typs.uintptr, cache, s.mem())
                let mutable b = s.end_block()
                b.add_edge_to(loop_head)
                s.start_block(loop_head)
                let mutable idx = s.new_value2(and_also, typs.uintptr, s.variable(hash_var, typs.uintptr), mask)
                idx = s.new_value2(mul, typs.uintptr, idx, s.uintptr_constant((2 * s.config.ptr_size) as uint64))
                idx = s.new_value2(add, typs.uintptr, idx, s.uintptr_constant(s.config.ptr_size as uint64))
                let e = s.new_value2(ssa::OP_ADD_PTR, typs.uintptr_ptr, cache, idx)
                s.vars[hash_var] = s.new_value2(add, typs.uintptr, s.variable(hash_var, typs.uintptr), s.uintptr_constant(1))
                let e_typ = s.new_value2(ssa::OP_LOAD, typs.uintptr, e, s.mem())
                let cmp1 = s.new_value2(ssa::OP_EQ_PTR, typs.bool, typ, e_typ)
                b = s.end_block()
                b.kind = ssa::BLOCK_IF
                b.set_control(cmp1)
                b.add_edge_to(cache_hit)
                b.add_edge_to(loop_body)
                s.start_block(loop_body)
                let cmp2 = s.new_value2(ssa::OP_EQ_PTR, typs.bool, e_typ, s.const_nil(typs.byte_ptr))
                b = s.end_block()
                b.kind = ssa::BLOCK_IF
                b.set_control(cmp2)
                b.add_edge_to(cache_miss)
                b.add_edge_to(loop_head)
                s.start_block(cache_hit)
                let e_itab = s.new_value2(ssa::OP_LOAD, typs.byte_ptr, s.new_value1_i(ssa::OP_OFF_PTR, typs.byte_ptr_ptr, s.config.ptr_size, e), s.mem())
                s.vars[typ_var] = e_itab
                b = s.end_block()
                b.add_edge_to(b_merge)
                s.start_block(cache_miss)
            }
        }
        if descriptor != nil {
            itab = s.rtcall(ir::syms.type_assert, true, [byteptr], d, typ)[0]
        } else {
            let mutable fn: &obj::LSym = nil
            if commaok {
                fn = ir::syms.assert_e2_i2
            } else {
                fn = ir::syms.assert_e2_i
            }
            itab = s.rtcall(fn, true, [byteptr], target, typ)[0]
        }
        s.vars[typ_var] = itab
        b = s.end_block()
        b.add_edge_to(b_merge)
        s.start_block(b_merge)
        itab = s.variable(typ_var, byteptr)
        let mutable ok: &ssa::Value = nil
        if commaok {
            ok = s.new_value2(ssa::OP_NEQ_PTR, types::types[types::TBOOL], itab, s.const_nil(byteptr))
        }
        return (s.new_value2(ssa::OP_I_MAKE, dst, itab, data), ok)
    }
    if base::debug.type_assert > 0 {
        base::warnf_at(pos, "type assertion inlined")
    }
    let direct = types::is_direct_iface(dst)
    let itab = s.new_value1(ssa::OP_I_TAB, byteptr, iface)
    if base::debug.type_assert > 0 {
        base::warnf_at(pos, "type assertion inlined")
    }
    let mutable wanted_first_word: &ssa::Value = nil
    if src.is_empty_interface() {
        wanted_first_word = target
    } else {
        wanted_first_word = target_itab
    }
    let mutable tmp: ir::Node = nil
    let mutable addr: &ssa::Value = nil
    if commaok and not ssa::can_ssa(dst) {
        (tmp, addr) = s.temp(pos, dst)
    }
    let cond = s.new_value2(ssa::OP_EQ_PTR, types::types[types::TBOOL], itab, wanted_first_word)
    let mutable b = s.end_block()
    b.kind = ssa::BLOCK_IF
    b.set_control(cond)
    b.likely = ssa::BRANCH_LIKELY
    let mutable b_ok = s.f.new_block(ssa::BLOCK_PLAIN)
    let mutable b_fail = s.f.new_block(ssa::BLOCK_PLAIN)
    b.add_edge_to(b_ok)
    b.add_edge_to(b_fail)
    if not commaok {
        s.start_block(b_fail)
        let mutable taddr = source
        if taddr == nil {
            taddr = s.reflect_type(src)
        }
        if src.is_empty_interface() {
            s.rtcall(ir::syms.panicdottype_e, false, nil, itab, target, taddr)
        } else {
            s.rtcall(ir::syms.panicdottype_i, false, nil, itab, target, taddr)
        }
        s.start_block(b_ok)
        if direct {
            return (s.new_value1(ssa::OP_I_DATA, dst, iface), nil)
        }
        let p = s.new_value1(ssa::OP_I_DATA, types::new_ptr(dst), iface)
        return (s.load(dst, p), nil)
    }
    let b_end = s.f.new_block(ssa::BLOCK_PLAIN)
    let val_var = ssa_marker("val")
    s.start_block(b_ok)
    if tmp == nil {
        if direct {
            s.vars[val_var] = s.new_value1(ssa::OP_I_DATA, dst, iface)
        } else {
            let p = s.new_value1(ssa::OP_I_DATA, types::new_ptr(dst), iface)
            s.vars[val_var] = s.load(dst, p)
        }
    } else {
        let p = s.new_value1(ssa::OP_I_DATA, types::new_ptr(dst), iface)
        s.move(dst, addr, p)
    }
    s.vars[ok_var] = s.const_bool(true)
    s.end_block()
    b_ok.add_edge_to(b_end)
    s.start_block(b_fail)
    if tmp == nil {
        s.vars[val_var] = s.zero_val(dst)
    } else {
        s.zero(dst, addr)
    }
    s.vars[ok_var] = s.const_bool(false)
    s.end_block()
    b_fail.add_edge_to(b_end)
    s.start_block(b_end)
    if tmp == nil {
        res = s.variable(val_var, dst)
        s.vars.remove(val_var)
    } else {
        res = s.load(dst, addr)
    }
    resok = s.variable(ok_var, types::types[types::TBOOL])
    s.vars.remove(ok_var)
    return (res, resok)
}

// State.temp allocates a temp of type t at position pos
function (mutable s: &State_inner).temp(pos: src::XPos, mutable t: &types::Type) -> (&ir::Name, &ssa::Value) {
    let tmp = typecheck::temp_at(pos, s.curfn, t)
    if t.has_pointers() or (ssa::is_merge_candidate(tmp) and t != deferstruct()) {
        s.vars[mem_var] = s.new_value1_a(ssa::OP_VAR_DEF, types::type_mem, tmp, s.mem())
    }
    let addr = s.addr(tmp)
    return (tmp, addr)
}

// State.variable returns the value of a variable at the current location.
function (mutable s: &State_inner).variable(n: ir::Node, t: &types::Type) -> &ssa::Value {
    let mutable v = s.vars[n]
    if v != nil {
        return v
    }
    v = s.fwd_vars[n]
    if v != nil {
        return v
    }
    if s.cur_block == s.f.entry {
        s.f.fatalf("value %v (%v) incorrectly live at entry", n, v)
    }
    v = s.new_value0_a(ssa::OP_FWD_REF, t, FwdRefAux { n: n })
    s.fwd_vars[n] = v
    if n.op() == ir::ONAME {
        s.add_named_value(assert_as<&ir::Name>(n), v)
    }
    return v
}

function (mutable s: &State_inner).mem() -> &ssa::Value {
    return s.variable(mem_var, types::type_mem)
}

function (mutable s: &State_inner).add_named_value(mutable n: &ir::Name, v: &ssa::Value) {
    if n.class == ir::PXXX {
        return
    }
    if ir::is_auto_tmp(n) {
        return
    }
    if n.class == ir::PPARAMOUT {
        return
    }
    let mutable loc = ssa::LocalSlot { n: n, type: n.type(), off: 0 }
    let (values, ok) = s.f.named_values[loc]
    if not ok {
        s.f.names = s.f.names.appending(&loc)
        s.f.canonical_local_slots[loc] = &loc
    }
    s.f.named_values[loc] = values.appending(v)
}

// Branch is an unresolved branch.
export struct Branch {
    export p: &obj::Prog,
    export b: &ssa::Block,
}

// State contains state needed during Prog generation.
export struct State {
    export abi: obj::ABI,
    pp: &objw::Progs,
    export branches: [Branch],
    export jump_tables: [&ssa::Block],
    bstart: [&obj::Prog],
    maxarg: int64,
    liveness_map: liveness::Map,
    part_live_args: {&ir::Name: boolean},
    line_run_start: &obj::Prog,
    export on_wasm_stack_skipped: integer,
}

export function (mutable s: &State).func_info() -> &obj::FuncInfo {
    return s.pp.cur_func.l_sym.func()
}

// State.prog appends a new Prog.
export function (mutable s: &State).prog(as: obj::As) -> &obj::Prog {
    let mutable p = s.pp.prog(as)
    if objw::loses_stmt_mark(as) {
        return p
    }
    if s.line_run_start == nil or s.line_run_start.pos.line() != p.pos.line() {
        s.line_run_start = p
    } else if p.pos.is_stmt() == src::POS_IS_STMT {
        s.line_run_start.pos = s.line_run_start.pos.with_is_stmt()
        p.pos = p.pos.with_not_stmt()
    }
    return p
}

// State.pc returns the current Prog.
export function (s: &State).pc() -> &obj::Prog {
    return s.pp.next
}

// State.set_pos sets the current source position.
export function (mutable s: &State).set_pos(pos: src::XPos) {
    s.pp.pos = pos
}

// State.br emits a single branch instruction and returns the instruction.
// Not all architectures need the returned instruction, but otherwise
// the boilerplate is common to all.
export function (mutable s: &State).br(op: obj::As, target: &ssa::Block) -> &obj::Prog {
    let mutable p = s.prog(op)
    p.to.type = obj::TYPE_BRANCH
    s.branches = s.branches.appending(Branch { p: p, b: target })
    return p
}

// State.debug_friendly_set_pos_from adjusts Pos.IsStmt subject to heuristics
// that reduce "jumpy" line number churn when debugging.
// Spill/fill/copy instructions from the register allocator,
// phi functions, and instructions with a no-pos position
// are examples of instructions that can cause churn.
export function (mutable s: &State).debug_friendly_set_pos_from(v: &ssa::Value) {
    when v.op is {
        ssa::OP_PHI | ssa::OP_COPY | ssa::OP_LOAD_REG | ssa::OP_STORE_REG => {
            s.set_pos(v.pos.with_not_stmt())
        }
        _ => {
            let mutable p = v.pos
            if p != src::no_x_pos {
                if p.is_stmt() != src::POS_IS_STMT {
                    if s.pp.pos.is_stmt() == src::POS_IS_STMT and s.pp.pos.same_file_and_line(p) {
                        return
                    }
                    p = p.with_not_stmt()
                }
                s.set_pos(p)
            } else {
                s.set_pos(s.pp.pos.with_not_stmt())
            }
        }
    }
}

// emit argument info (locations on stack) for traceback.
function emit_arg_info_inner(mutable e: &Ssafn, mutable f: &ssa::Func, mutable pp: &objw::Progs) {
    let mutable ft = e.curfn.type()
    if ft.num_recvs() == 0 and ft.num_params() == 0 {
        return
    }
    let mutable x = emit_arg_info(e.curfn, f.own_aux.abi_info())
    x.attribute.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    e.curfn.l_sym.func().arg_info = x
    let mutable p = pp.prog(obj::AFUNCDATA)
    p.from.set_const(rtabi::FUNCDATA_ARG_INFO)
    p.to.type = obj::TYPE_MEM
    p.to.name = obj::NAME_EXTERN
    p.to.sym = x
}

// emit argument info (locations on stack) of f for traceback.
export function emit_arg_info(f: &ir::Func, mutable abi_info: &abi::ABIParamResultInfo) -> &obj::LSym {
    let mutable x = base::ctxt.lookup(fmt::sprintf("%s.arginfo%d", f.l_sym.name, f.abi))
    x.align = 1
    let ptr_size = types::ptr_size as int64
    let uintptr_typ = types::types[types::TUINTPTR]
    let is_aggregate = function(mutable t: &types::Type) -> boolean {
        return is_struct_not_simd(t) or t.is_array() or t.is_complex() or t.is_interface() or t.is_string() or t.is_slice()
    }
    let mutable w_off = 0
    let mutable n = 0
    let writebyte = function(o: uint8) {
        w_off = objw::uint8_val(x, w_off, o)
    }
    let write1 = function(sz: int64, offset: int64) {
        if offset >= rtabi::TRACE_ARGS_SPECIAL {
            writebyte(rtabi::TRACE_ARGS_OFFSET_TOO_LARGE)
        } else {
            writebyte(offset as uint8)
            writebyte(sz as uint8)
        }
        n += 1
    }
    let mutable visit_type: (int64, &types::Type, integer) -> boolean = nil
    visit_type = function(mutable base_offset: int64, mutable t: &types::Type, mutable depth: integer) -> boolean {
        if n >= rtabi::TRACE_ARGS_LIMIT {
            writebyte(rtabi::TRACE_ARGS_DOTDOTDOT)
            return false
        }
        if not is_aggregate(t) {
            write1(t.size(), base_offset)
            return true
        }
        writebyte(rtabi::TRACE_ARGS_START_AGG)
        depth += 1
        if depth >= rtabi::TRACE_ARGS_MAX_DEPTH {
            writebyte(rtabi::TRACE_ARGS_DOTDOTDOT)
            writebyte(rtabi::TRACE_ARGS_END_AGG)
            n += 1
            return true
        }
        when {
            t.is_interface() | t.is_string() => {
                _ = visit_type(base_offset, uintptr_typ, depth) and visit_type(base_offset + ptr_size, uintptr_typ, depth)
            }
            t.is_slice() => {
                _ = visit_type(base_offset, uintptr_typ, depth) and visit_type(base_offset + ptr_size, uintptr_typ, depth) and visit_type(base_offset + ptr_size * 2, uintptr_typ, depth)
            }
            t.is_complex() => {
                _ = visit_type(base_offset, types::float_for_complex(t), depth) and visit_type(base_offset + t.size() / 2, types::float_for_complex(t), depth)
            }
            t.is_array() => {
                if t.num_elem() == 0 {
                    n += 1
                    break
                }
                {
                    let mutable i = 0 as int64
                    while i < t.num_elem() {
                        if not visit_type(base_offset, t.elem(), depth) {
                            break
                        }
                        base_offset += t.elem().size()
                        i += 1
                    }
                }
            }
            is_struct_not_simd(t) => {
                if t.num_fields() == 0 {
                    n += 1
                    break
                }
                for field in t.fields() {
                    if not visit_type(base_offset + field.offset, field.type, depth) {
                        break
                    }
                }
            }
        }
        writebyte(rtabi::TRACE_ARGS_END_AGG)
        return true
    }
    let mutable start = 0
    if strings::contains(f.l_sym.name, "[") {
        start = 1
    }
    for a in abi_info.in_params()[start..] {
        if not visit_type(a.frame_offset(abi_info), a.type, 0) {
            break
        }
    }
    writebyte(rtabi::TRACE_ARGS_END_SEQ)
    if w_off > rtabi::TRACE_ARGS_MAX_LEN {
        base::fatalf("ArgInfo too large")
    }
    return x
}

// for wrapper, emit info of wrapped function.
function emit_wrapped_func_info(mutable e: &Ssafn, mutable pp: &objw::Progs) {
    if base::ctxt.flag_linkshared {
        return
    }
    let mutable wfn = e.curfn.wrapped_func
    if wfn == nil {
        return
    }
    let wsym = wfn.linksym()
    let x = base::ctxt.lookup_init(fmt::sprintf("%s.wrapinfo", wsym.name), function(mutable x: &obj::LSym) {
        objw::sym_ptr_off(x, 0, wsym)
        x.attribute.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
        x.align = 4
    })
    e.curfn.l_sym.func().wrap_info = x
    let mutable p = pp.prog(obj::AFUNCDATA)
    p.from.set_const(rtabi::FUNCDATA_WRAP_INFO)
    p.to.type = obj::TYPE_MEM
    p.to.name = obj::NAME_EXTERN
    p.to.sym = x
}

// genssa appends entries to pp for each instruction in f.
function genssa(mutable f: &ssa::Func, mutable pp: &objw::Progs) {
    let mutable s = State {}
    s.abi = f.own_aux.fn.attribute.abi()
    let mutable e = assert_as<&Ssafn>(f.frontend())
    let gather_print_info = f.print_or_html_ssa or ssa::genssa_dump[f.name]
    let mutable lv: &liveness::Liveness = nil
    (s.liveness_map, s.part_live_args, lv) = liveness::compute(e.curfn, f, e.stkptrsize, pp, gather_print_info)
    emit_arg_info_inner(e, f, pp)
    let (arg_live_block_map, arg_live_value_map) = liveness::arg_liveness(e.curfn, f, pp)
    let open_defer_info = e.curfn.l_sym.func().open_coded_defer_info
    if open_defer_info != nil {
        let mutable p = pp.prog(obj::AFUNCDATA)
        p.from.set_const(rtabi::FUNCDATA_OPEN_CODED_DEFER_INFO)
        p.to.type = obj::TYPE_MEM
        p.to.name = obj::NAME_EXTERN
        p.to.sym = open_defer_info
    }
    emit_wrapped_func_info(e, pp)
    s.bstart = ([&obj::Prog])::with_length(f.num_blocks())
    s.pp = pp
    let mutable prog_to_value: {&obj::Prog: &ssa::Value} = nil
    let mutable prog_to_block: {&obj::Prog: &ssa::Block} = nil
    let mutable value_to_prog_after: [&obj::Prog] = nil
    if gather_print_info {
        prog_to_value = ({&obj::Prog: &ssa::Value})::with_capacity(f.num_values())
        prog_to_block = ({&obj::Prog: &ssa::Block})::with_capacity(f.num_blocks())
        f.logf("genssa %s\n", f.name)
        prog_to_block[s.pp.next] = f.blocks[0]
    }
    if base::ctxt.flag_locationlists {
        if f.cache.value_to_prog_after.capacity() < f.num_values() {
            f.cache.value_to_prog_after = ([&obj::Prog])::with_length(f.num_values())
        }
        value_to_prog_after = f.cache.value_to_prog_after[..<f.num_values()]
        value_to_prog_after.clear()
    }
    let mutable first_pos = src::no_x_pos
    for v in f.entry.values {
        if v.pos.is_stmt() == src::POS_IS_STMT and v.op != ssa::OP_ARG and v.op != ssa::OP_ARG_INT_REG and v.op != ssa::OP_ARG_FLOAT_REG and v.op != ssa::OP_LOAD_REG and v.op != ssa::OP_STORE_REG {
            first_pos = v.pos
            v.pos = first_pos.with_default_stmt()
            break
        }
    }
    let mutable inl_marks: {&obj::Prog: int32} = nil
    let mutable inl_mark_list: [&obj::Prog] = nil
    let mutable inl_marks_by_pos: {src::XPos: [&obj::Prog]} = nil
    let mutable arg_live_idx: integer = -1
    let mutable hot_align: int64 = 0
    let mutable hot_require: int64 = 0
    if base::debug.align_hot > 0 {
        when base::ctxt.arch.arch.name is {
            "amd64" | "386" => {
                hot_align = 64
                hot_require = 31
            }
        }
    }
    for (i, b) in f.blocks {
        s.line_run_start = nil
        s.set_pos(s.pp.pos.with_not_stmt())
        if hot_align > 0 and b.hotness & ssa::HOT_PGO_INITIAL == ssa::HOT_PGO_INITIAL {
            let mutable p = s.pp.prog(obj::APCALIGNMAX)
            p.from.set_const(hot_align)
            p.to.set_const(hot_require)
        }
        s.bstart[b.id] = s.pp.next
        {
            let (idx, ok) = arg_live_block_map[b.id]
            if ok and idx != arg_live_idx {
                arg_live_idx = idx
                let mutable p = s.pp.prog(obj::APCDATA)
                p.from.set_const(rtabi::PCDATA_ARG_LIVE_INDEX)
                p.to.set_const(idx as int64)
            }
        }
        arch.ssa_mark_moves(&s, b)
        for v in b.values {
            let mutable x = s.pp.next
            s.debug_friendly_set_pos_from(v)
            if v.op.result_in_arg0() and v.result_reg() != v.args[0].reg() {
                v.fatalf("input[0] and output not in same register %s", v.long_string())
            }
            when v.op is {
                ssa::OP_INIT_MEM => {
                }
                ssa::OP_ARG => {
                }
                ssa::OP_SP | ssa::OP_SB => {
                }
                ssa::OP_SELECT0 | ssa::OP_SELECT1 | ssa::OP_SELECT_N | ssa::OP_MAKE_RESULT => {
                }
                ssa::OP_GET_G => {
                }
                ssa::OP_VAR_DEF | ssa::OP_VAR_LIVE | ssa::OP_KEEP_ALIVE | ssa::OP_W_BEND => {
                }
                ssa::OP_PHI => {
                    check_lowered_phi(v)
                }
                ssa::OP_CONVERT => {
                    if v.args[0].reg() != v.reg() {
                        v.fatalf("OpConvert should be a no-op: %s; %s", v.args[0].long_string(), v.long_string())
                    }
                }
                ssa::OP_INL_MARK => {
                    let p = arch.ginsnop(s.pp)
                    if inl_marks == nil {
                        inl_marks = ({&obj::Prog: int32})::new()
                        inl_marks_by_pos = ({src::XPos: [&obj::Prog]})::new()
                    }
                    inl_marks[p] = v.aux_int32()
                    inl_mark_list = inl_mark_list.appending(p)
                    let pos = v.pos.at_column1()
                    inl_marks_by_pos[pos] = inl_marks_by_pos[pos].appending(p)
                    first_pos = src::no_x_pos
                }
                _ => {
                    if first_pos != src::no_x_pos and v.op != ssa::OP_ARG_INT_REG and v.op != ssa::OP_ARG_FLOAT_REG and v.op != ssa::OP_LOAD_REG and v.op != ssa::OP_STORE_REG {
                        s.set_pos(first_pos)
                        first_pos = src::no_x_pos
                    }
                    s.pp.next_live = s.liveness_map.get(v)
                    s.pp.next_unsafe = s.liveness_map.get_unsafe(v)
                    arch.ssa_gen_value(&s, v)
                }
            }
            {
                let (idx, ok) = arg_live_value_map[v.id]
                if ok and idx != arg_live_idx {
                    arg_live_idx = idx
                    let mutable p = s.pp.prog(obj::APCDATA)
                    p.from.set_const(rtabi::PCDATA_ARG_LIVE_INDEX)
                    p.to.set_const(idx as int64)
                }
            }
            if base::ctxt.flag_locationlists {
                value_to_prog_after[v.id] = s.pp.next
            }
            if gather_print_info {
                while x != s.pp.next {
                    prog_to_value[x] = v
                    x = x.link
                }
            }
        }
        if s.bstart[b.id] == s.pp.next and b.succs.length() == 1 and b.succs[0].block() == b {
            let mutable p = arch.ginsnop(s.pp)
            p.pos = p.pos.with_is_stmt()
            if b.pos == src::no_x_pos {
                b.pos = p.pos
                if b.pos == src::no_x_pos {
                    b.pos = s.pp.text.pos
                }
            }
            b.pos = b.pos.with_bogus_line()
        }
        s.pp.next_unsafe = s.liveness_map.get_unsafe_block(b)
        let mutable next: &ssa::Block = nil
        if i < f.blocks.length() - 1 and base::flag.n == 0 {
            next = f.blocks[i + 1]
        }
        let mutable x = s.pp.next
        s.set_pos(b.pos)
        arch.ssa_gen_block(&s, b, next)
        if gather_print_info {
            while x != s.pp.next {
                prog_to_block[x] = b
                x = x.link
            }
        }
    }
    if f.blocks[f.blocks.length() - 1].kind == ssa::BLOCK_EXIT {
        arch.ginsnop(s.pp)
    }
    if open_defer_info != nil {
        s.pp.next_live = s.liveness_map.defer_return
        let mutable p = s.pp.prog(obj::ACALL)
        p.to.type = obj::TYPE_MEM
        p.to.name = obj::NAME_EXTERN
        p.to.sym = ir::syms.deferreturn
        for o in f.own_aux.abi_info().out_params() {
            let n = o.name
            let (rts, offs) = o.register_types_and_offsets()
            for i in 0..<o.registers.length() {
                arch.load_reg_result(&s, f, rts[i], ssa::obj_reg_for_abi_reg(o.registers[i], f.config), n, offs[i])
            }
        }
        s.pp.prog(obj::ARET)
    }
    if inl_marks != nil {
        let mutable has_call = false
        {
            let mutable p = s.pp.text
            while p != nil {
                if p.as == obj::ANOP or p.as == obj::AFUNCDATA or p.as == obj::APCDATA or p.as == obj::ATEXT or p.as == obj::APCALIGN or p.as == obj::APCALIGNMAX or arch.link_arch.arch.family == sys::WASM {
                    p = p.link
                    continue
                }
                {
                    let (_, ok) = inl_marks[p]
                    if ok {
                        p = p.link
                        continue
                    }
                }
                if p.as == obj::ACALL or p.as == obj::ADUFFCOPY or p.as == obj::ADUFFZERO {
                    has_call = true
                }
                let pos = p.pos.at_column1()
                let marks = inl_marks_by_pos[pos]
                if marks.length() == 0 {
                    p = p.link
                    continue
                }
                for m in marks {
                    p.pos = p.pos.with_is_stmt()
                    s.pp.cur_func.l_sym.func().add_inl_mark(p, inl_marks[m])
                    m.as = obj::ANOP
                    m.pos = src::no_x_pos
                    m.from = obj::Addr {}
                    m.to = obj::Addr {}
                }
                inl_marks_by_pos.remove(pos)
                p = p.link
            }
        }
        for p in inl_mark_list {
            if p.as != obj::ANOP {
                s.pp.cur_func.l_sym.func().add_inl_mark(p, inl_marks[p])
            }
        }
        if e.stksize == 0 and not has_call {
            {
                let mutable p = s.pp.text
                while p != nil {
                    if p.as == obj::AFUNCDATA or p.as == obj::APCDATA or p.as == obj::ATEXT or p.as == obj::ANOP {
                        p = p.link
                        continue
                    }
                    if base::ctxt.pos_table.pos(p.pos).base().inlining_index() >= 0 {
                        let mutable nop = arch.ginsnop(s.pp)
                        nop.pos = e.curfn.pos().with_is_stmt()
                        {
                            let mutable x = s.pp.text
                            while x != nil {
                                if x.link == nop {
                                    x.link = nop.link
                                    break
                                }
                                x = x.link
                            }
                        }
                        {
                            let mutable x = s.pp.text
                            while x != nil {
                                if x.link == p {
                                    nop.link = p
                                    x.link = nop
                                    break
                                }
                                x = x.link
                            }
                        }
                    }
                    break
                    p = p.link
                }
            }
        }
    }
    if base::ctxt.flag_locationlists {
        let mutable debug_info: &ssa::FuncDebug = nil
        debug_info = assert_as<&ssa::FuncDebug>(e.curfn.debug_info)
        debug_info.entry_id = f.entry.id
        if e.curfn.abi == obj::ABI_INTERNAL and base::flag.n != 0 {
            ssa::build_func_debug_no_optimized(base::ctxt, f, base::debug.location_lists > 1, stack_offset, debug_info)
        } else {
            ssa::build_func_debug(base::ctxt, f, base::debug.location_lists, stack_offset, debug_info)
        }
        let bstart = s.bstart
        let mutable id_to_idx = ([integer])::with_length(f.num_blocks())
        for (i, b) in f.blocks {
            id_to_idx[b.id] = i
        }
        debug_info.get_pc = function(b: ssa::ID, v: ssa::ID) -> int64 {
            when v is {
                ssa::block_start.id => {
                    if b == f.entry.id {
                        return 0
                    }
                    return bstart[b].pc
                }
                ssa::block_end.id => {
                    let blk = f.blocks[id_to_idx[b]]
                    let nv = blk.values.length()
                    return value_to_prog_after[blk.values[nv - 1].id].pc
                }
                ssa::func_end.id => {
                    return e.curfn.l_sym.size
                }
                _ => {
                    return value_to_prog_after[v].pc
                }
            }
        }
    }
    for br in s.branches {
        br.p.to.set_target(s.bstart[br.b.id])
        if br.p.pos.is_stmt() != src::POS_IS_STMT {
            br.p.pos = br.p.pos.with_not_stmt()
        } else {
            {
                let v0 = br.b.first_possible_stmt_value()
                if v0 != nil and v0.pos.line() == br.p.pos.line() and v0.pos.is_stmt() == src::POS_IS_STMT {
                    br.p.pos = br.p.pos.with_not_stmt()
                }
            }
        }
    }
    for jt in s.jump_tables {
        let mutable targets = ([&obj::Prog])::with_length(jt.succs.length())
        for (i, e) in jt.succs {
            targets[i] = s.bstart[e.block().id]
        }
        let mutable fi = s.pp.cur_func.l_sym.func()
        fi.jump_tables = fi.jump_tables.appending(obj::JumpTable { sym: assert_as<&obj::LSym>(jt.aux), targets: targets })
    }
    if e.log_field {
        let mutable filename = ""
        {
            let mutable p = s.pp.text
            while p != nil {
                if p.pos.is_known() and p.innermost_filename() != filename {
                    filename = p.innermost_filename()
                    f.logf("# %s\n", filename)
                }
                let mutable s: string = ""
                {
                    let (mutable v, ok) = prog_to_value[p]
                    if ok {
                        s = v.string()
                    } else {
                        {
                            let (mutable b, ok) = prog_to_block[p]
                            if ok {
                                s = b.string()
                            } else {
                                s = "   "
                            }
                        }
                    }
                }
                f.logf(" %-6s\t%.5d (%s)\t%s\n", s, p.pc, p.innermost_line_number(), p.instruction_string())
                p = p.link
            }
        }
    }
    if f.html_writer != nil {
        let mutable buf = strings::Builder {}
        buf.write_string("<code>")
        buf.write_string("<dl class=\"ssa-gen\">")
        let mutable filename = ""
        let liveness = lv.format(nil)
        if liveness != "" {
            buf.write_string("<dt class=\"ssa-prog-src\"></dt><dd class=\"ssa-prog\">")
            buf.write_string(html::escape_string("# " + liveness))
            buf.write_string("</dd>")
        }
        {
            let mutable p = s.pp.text
            while p != nil {
                if p.pos.is_known() and p.innermost_filename() != filename {
                    filename = p.innermost_filename()
                    buf.write_string("<dt class=\"ssa-prog-src\"></dt><dd class=\"ssa-prog\">")
                    buf.write_string(html::escape_string("# " + filename))
                    buf.write_string("</dd>")
                }
                buf.write_string("<dt class=\"ssa-prog-src\">")
                {
                    let (mutable v, ok) = prog_to_value[p]
                    if ok {
                        if p.as != obj::APCDATA {
                            {
                                let liveness = lv.format(v)
                                if liveness != "" {
                                    buf.write_string("</dt><dd class=\"ssa-prog\">")
                                    buf.write_string(html::escape_string("# " + liveness))
                                    buf.write_string("</dd>")
                                    buf.write_string("<dt class=\"ssa-prog-src\">")
                                }
                            }
                        }
                        buf.write_string(v.html())
                    } else {
                        {
                            let (mutable b, ok) = prog_to_block[p]
                            if ok {
                                buf.write_string("<b>" + b.html() + "</b>")
                            }
                        }
                    }
                }
                buf.write_string("</dt>")
                buf.write_string("<dd class=\"ssa-prog\">")
                fmt::fprintf(&buf, "%.5d <span class=\"l%v line-number\">(%s)</span> %s", p.pc, p.innermost_line_number(), p.innermost_line_number_html(), html::escape_string(p.instruction_string()))
                buf.write_string("</dd>")
                p = p.link
            }
        }
        buf.write_string("</dl>")
        buf.write_string("</code>")
        f.html_writer.write_column("genssa", "genssa", "ssa-prog", buf.string())
    }
    if ssa::genssa_dump[f.name] {
        let fi = f.dump_file_for_phase("genssa")
        if fi != nil {
            let inlining_differs = function(a: [src::Pos], b: [src::Pos]) -> boolean {
                if a.length() != b.length() {
                    return true
                }
                for i in 0..<a.length() {
                    if a[i].filename() != b[i].filename() {
                        return true
                    }
                    if i != a.length() - 1 and a[i].line() != b[i].line() {
                        return true
                    }
                }
                return false
            }
            let mutable all_pos_old: [src::Pos] = nil
            let mutable all_pos: [src::Pos] = nil
            {
                let mutable p = s.pp.text
                while p != nil {
                    if p.pos.is_known() {
                        all_pos = all_pos[..<0]
                        p.ctxt.all_pos(p.pos, function(pos: src::Pos) {
                            all_pos = all_pos.appending(pos)
                        })
                        if inlining_differs(all_pos, all_pos_old) {
                            for pos in all_pos {
                                fmt::fprintf(fi, "# %s:%d\n", pos.filename(), pos.line())
                            }
                            (all_pos, all_pos_old) = (all_pos_old, all_pos)
                        }
                    }
                    let mutable s: string = ""
                    {
                        let (mutable v, ok) = prog_to_value[p]
                        if ok {
                            s = v.string()
                        } else {
                            {
                                let (mutable b, ok) = prog_to_block[p]
                                if ok {
                                    s = b.string()
                                } else {
                                    s = "   "
                                }
                            }
                        }
                    }
                    fmt::fprintf(fi, " %-6s\t%.5d %s\t%s\n", s, p.pc, ssa::stmt_string(p.pos), p.instruction_string())
                    p = p.link
                }
            }
            fi.close()
        }
    }
    defframe(&s, e, f)
    f.html_writer.close()
    f.html_writer = nil
}

function defframe(mutable s: &State, mutable e: &Ssafn, mutable f: &ssa::Func) {
    let mutable pp = s.pp
    s.maxarg = types::round_up(s.maxarg, e.stkalign)
    let mutable frame = s.maxarg + e.stksize
    if arch.pad_frame != nil {
        frame = arch.pad_frame(frame)
    }
    pp.text.to.type = obj::TYPE_TEXTSIZE
    pp.text.to.val = types::round_up(f.own_aux.arg_width(), types::reg_size as int64) as int32
    pp.text.to.offset = frame
    let mutable p = pp.text
    if f.own_aux.abi_info().in_registers_used() != 0 and base::flag.n == 0 {
        // First, see if it is already spilled before it may be live. Look for a spill
        // in the entry block up to the first safepoint.
        struct NameOff {
            n: &ir::Name,
            off: int64,
        }
        let mutable part_live_args_spilled = ({NameOff: boolean})::new()
        for v in f.entry.values {
            if v.op.is_call() {
                break
            }
            if v.op != ssa::OP_STORE_REG or v.args[0].op != ssa::OP_ARG_INT_REG {
                continue
            }
            let (mutable n, off) = ssa::auto_var(v)
            if n.class != ir::PPARAM or n.addrtaken() or not ssa::can_ssa(n.type()) or not s.part_live_args[n] {
                continue
            }
            part_live_args_spilled[NameOff { n: n, off: off }] = true
        }
        for a in f.own_aux.abi_info().in_params() {
            let mutable n = a.name
            if n == nil or n.addrtaken() or not ssa::can_ssa(n.type()) or not s.part_live_args[n] or a.registers.length() <= 1 {
                continue
            }
            let (mutable rts, offs) = a.register_types_and_offsets()
            for i in 0..<a.registers.length() {
                if not rts[i].has_pointers() {
                    continue
                }
                if part_live_args_spilled[NameOff { n: n, off: offs[i] }] {
                    continue
                }
                let reg = ssa::obj_reg_for_abi_reg(a.registers[i], f.config)
                p = arch.spill_arg_reg(pp, p, f, rts[i], reg, n, offs[i])
            }
        }
    }
    let mutable lo: int64 = 0
    let mutable hi: int64 = 0
    let mutable state: uint32 = 0
    for n in e.curfn.dcl {
        if not n.needzero() {
            continue
        }
        if n.class != ir::PAUTO {
            e.fatalf(n.pos(), "needzero class %d", n.class)
        }
        if n.type().size() % (types::ptr_size as int64) != 0 or n.frame_offset() % (types::ptr_size as int64) != 0 or n.type().size() == 0 {
            e.fatalf(n.pos(), "var %L has size %d offset %d", n, n.type().size(), n.offset_)
        }
        if lo != hi and n.frame_offset() + n.type().size() >= lo - ((2 * types::reg_size) as int64) {
            lo = n.frame_offset()
            continue
        }
        p = arch.zero_range(pp, p, frame + lo, hi - lo, &state)
        lo = n.frame_offset()
        hi = lo + n.type().size()
    }
    arch.zero_range(pp, p, frame + lo, hi - lo, &state)
}

// For generating consecutive jump instructions to model a specific branching
export struct IndexJump {
    export jump: obj::As,
    export index: integer,
}

function (mutable s: &State).one_jump(b: &ssa::Block, jump: &IndexJump) {
    let mutable p = s.br(jump.jump, b.succs[jump.index].block())
    p.pos = b.pos
}

// State.comb_jump generates combinational instructions (2 at present) for a block jump,
// thereby the behaviour of non-standard condition codes could be simulated
export function (mutable s: &State).comb_jump(b: &ssa::Block, next: &ssa::Block, mutable jumps: &[[IndexJump; 2]; 2]) {
    when next is {
        b.succs[0].block() => {
            s.one_jump(b, &jumps[0][0])
            s.one_jump(b, &jumps[0][1])
        }
        b.succs[1].block() => {
            s.one_jump(b, &jumps[1][0])
            s.one_jump(b, &jumps[1][1])
        }
        _ => {
            let mutable q: &obj::Prog = nil
            if b.likely != ssa::BRANCH_UNLIKELY {
                s.one_jump(b, &jumps[1][0])
                s.one_jump(b, &jumps[1][1])
                q = s.br(obj::AJMP, b.succs[1].block())
            } else {
                s.one_jump(b, &jumps[0][0])
                s.one_jump(b, &jumps[0][1])
                q = s.br(obj::AJMP, b.succs[0].block())
            }
            q.pos = b.pos
        }
    }
}

// add_aux adds the offset in the aux fields (AuxInt and Aux) of v to a.
export function add_aux(a: &obj::Addr, v: &ssa::Value) {
    add_aux2(a, v, v.aux_int)
}

export function add_aux2(mutable a: &obj::Addr, mutable v: &ssa::Value, offset: int64) {
    if a.type != obj::TYPE_MEM and a.type != obj::TYPE_ADDR {
        v.fatalf("bad AddAux addr %v", a)
    }
    a.offset += offset
    if v.aux == nil {
        return
    }
    when v.aux is {
        &ssa::AuxCall as n => {
            a.name = obj::NAME_EXTERN
            a.sym = n.fn
        }
        &obj::LSym as n => {
            a.name = obj::NAME_EXTERN
            a.sym = n
        }
        &ir::Name as n => {
            if n.class == ir::PPARAM or (n.class == ir::PPARAMOUT and not n.is_output_param_in_registers()) {
                a.name = obj::NAME_PARAM
            } else {
                a.name = obj::NAME_AUTO
            }
            a.sym = n.linksym()
            a.offset += n.frame_offset()
        }
        _ => {
            v.fatalf("aux in %s not implemented %#v", v, v.aux)
        }
    }
}

// State.extend_index extends v to a full int width.
// panic with the given kind if v does not fit in an int (only on 32-bit archs).
function (mutable s: &State_inner).extend_index(mutable idx: &ssa::Value, len: &ssa::Value, mutable kind: ssa::BoundsKind, bounded: boolean) -> &ssa::Value {
    let size = idx.type.size()
    if size == s.config.ptr_size {
        return idx
    }
    if size > s.config.ptr_size {
        let mutable lo: &ssa::Value = nil
        if idx.type.is_signed() {
            lo = s.new_value1(ssa::OP_INT64_LO, types::types[types::TINT], idx)
        } else {
            lo = s.new_value1(ssa::OP_INT64_LO, types::types[types::TUINT], idx)
        }
        if bounded or base::flag.b != 0 {
            return lo
        }
        let b_next = s.f.new_block(ssa::BLOCK_PLAIN)
        let b_panic = s.f.new_block(ssa::BLOCK_EXIT)
        let hi = s.new_value1(ssa::OP_INT64_HI, types::types[types::TUINT32], idx)
        let cmp = s.new_value2(ssa::OP_EQ32, types::types[types::TBOOL], hi, s.const_int32(types::types[types::TUINT32], 0))
        if not idx.type.is_signed() {
            when kind is {
                ssa::BOUNDS_INDEX => {
                    kind = ssa::BOUNDS_INDEX_U
                }
                ssa::BOUNDS_SLICE_ALEN => {
                    kind = ssa::BOUNDS_SLICE_ALEN_U
                }
                ssa::BOUNDS_SLICE_ACAP => {
                    kind = ssa::BOUNDS_SLICE_ACAP_U
                }
                ssa::BOUNDS_SLICE_B => {
                    kind = ssa::BOUNDS_SLICE_BU
                }
                ssa::BOUNDS_SLICE3_ALEN => {
                    kind = ssa::BOUNDS_SLICE3_ALEN_U
                }
                ssa::BOUNDS_SLICE3_ACAP => {
                    kind = ssa::BOUNDS_SLICE3_ACAP_U
                }
                ssa::BOUNDS_SLICE3_B => {
                    kind = ssa::BOUNDS_SLICE3_BU
                }
                ssa::BOUNDS_SLICE3_C => {
                    kind = ssa::BOUNDS_SLICE3_CU
                }
            }
        }
        let mutable b = s.end_block()
        b.kind = ssa::BLOCK_IF
        b.set_control(cmp)
        b.likely = ssa::BRANCH_LIKELY
        b.add_edge_to(b_next)
        b.add_edge_to(b_panic)
        s.start_block(b_panic)
        let mem = s.new_value4_i(ssa::OP_PANIC_EXTEND, types::type_mem, kind as int64, hi, lo, len, s.mem())
        s.end_block().set_control(mem)
        s.start_block(b_next)
        return lo
    }
    let mutable op: ssa::Op = 0
    if idx.type.is_signed() {
        when 10 * size + s.config.ptr_size is {
            14 => {
                op = ssa::OP_SIGN_EXT8TO32
            }
            18 => {
                op = ssa::OP_SIGN_EXT8TO64
            }
            24 => {
                op = ssa::OP_SIGN_EXT16TO32
            }
            28 => {
                op = ssa::OP_SIGN_EXT16TO64
            }
            48 => {
                op = ssa::OP_SIGN_EXT32TO64
            }
            _ => {
                s.fatalf("bad signed index extension %s", idx.type)
            }
        }
    } else {
        when 10 * size + s.config.ptr_size is {
            14 => {
                op = ssa::OP_ZERO_EXT8TO32
            }
            18 => {
                op = ssa::OP_ZERO_EXT8TO64
            }
            24 => {
                op = ssa::OP_ZERO_EXT16TO32
            }
            28 => {
                op = ssa::OP_ZERO_EXT16TO64
            }
            48 => {
                op = ssa::OP_ZERO_EXT32TO64
            }
            _ => {
                s.fatalf("bad unsigned index extension %s", idx.type)
            }
        }
    }
    return s.new_value1(op, types::types[types::TINT], idx)
}

// check_lowered_phi checks that regalloc and stackalloc correctly handled phi values.
// Called during ssaGenValue.
export function check_lowered_phi(mutable v: &ssa::Value) {
    if v.op != ssa::OP_PHI {
        v.fatalf("CheckLoweredPhi called with non-phi value: %v", v.long_string())
    }
    if v.type.is_memory() {
        return
    }
    let f = v.block.func
    let loc = f.reg_alloc[v.id]
    for a in v.args {
        {
            let aloc = f.reg_alloc[a.id]
            if aloc != loc {
                v.fatalf("phi arg at different location than phi: %v @ %s, but arg %v @ %s\n%s\n", v, loc, a, aloc, v.block.func)
            }
        }
    }
}

// check_lowered_get_closure_ptr checks that v is the first instruction in the function's entry block,
// except for incoming in-register arguments.
// The output of LoweredGetClosurePtr is generally hardwired to the correct register.
// That register contains the closure pointer on closure entry.
export function check_lowered_get_closure_ptr(v: &ssa::Value) {
    let entry = v.block.func.entry
    if entry != v.block {
        base::fatalf("in %s, badly placed LoweredGetClosurePtr: %v %v", v.block.func.name, v.block, v)
    }
    for w in entry.values {
        if w == v {
            break
        }
        when w.op is {
            ssa::OP_ARG_INT_REG | ssa::OP_ARG_FLOAT_REG => {
            }
            _ => {
                base::fatalf("in %s, badly placed LoweredGetClosurePtr: %v %v", v.block.func.name, v.block, v)
            }
        }
    }
}

// check_arg_reg ensures that v is in the function's entry block.
export function check_arg_reg(v: &ssa::Value) {
    let entry = v.block.func.entry
    if entry != v.block {
        base::fatalf("in %s, badly placed ArgIReg or ArgFReg: %v %v", v.block.func.name, v.block, v)
    }
}

export function addr_auto(mutable a: &obj::Addr, v: &ssa::Value) {
    let (mutable n, off) = ssa::auto_var(v)
    a.type = obj::TYPE_MEM
    a.sym = n.linksym()
    a.reg = arch.regsp as int16
    a.offset = n.frame_offset() + off
    if n.class == ir::PPARAM or (n.class == ir::PPARAMOUT and not n.is_output_param_in_registers()) {
        a.name = obj::NAME_PARAM
    } else {
        a.name = obj::NAME_AUTO
    }
}

// State.call returns a new CALL instruction for the SSA value v.
// It uses PrepareCall to prepare the call.
export function (mutable s: &State).call(mutable v: &ssa::Value) -> &obj::Prog {
    let p_pos_is_stmt = s.pp.pos.is_stmt()
    s.prepare_call(v)
    let mutable p = s.prog(obj::ACALL)
    if p_pos_is_stmt == src::POS_IS_STMT {
        p.pos = v.pos.with_is_stmt()
    } else {
        p.pos = v.pos.with_not_stmt()
    }
    {
        let (sym, ok) = try_as<&ssa::AuxCall>(v.aux)
        if ok and sym.fn != nil {
            p.to.type = obj::TYPE_MEM
            p.to.name = obj::NAME_EXTERN
            p.to.sym = sym.fn
        } else {
            when arch.link_arch.arch.family is {
                sys::AMD64 | sys::I386 | sys::PPC64 | sys::RISCV64 | sys::S390_X | sys::WASM => {
                    p.to.type = obj::TYPE_REG
                }
                sys::ARM | sys::ARM64 | sys::LOONG64 | sys::MIPS | sys::MIPS64 => {
                    p.to.type = obj::TYPE_MEM
                }
                _ => {
                    base::fatalf("unknown indirect call family")
                }
            }
            p.to.reg = v.args[0].reg()
        }
    }
    return p
}

// State.tail_call returns a new tail call instruction for the SSA value v.
// It is like Call, but for a tail call.
export function (mutable s: &State).tail_call(v: &ssa::Value) -> &obj::Prog {
    let mutable p = s.call(v)
    p.as = obj::ARET
    return p
}

// State.prepare_call prepares to emit a CALL instruction for v and does call-related bookkeeping.
// It must be called immediately before emitting the actual CALL instruction,
// since it emits PCDATA for the stack map at the call (calls are safe points).
export function (mutable s: &State).prepare_call(mutable v: &ssa::Value) {
    let idx = s.liveness_map.get(v)
    if not idx.stack_map_valid() {
        {
            let (sym, ok) = try_as<&ssa::AuxCall>(v.aux)
            if not ok or not (sym.fn == ir::syms.wb_zero or sym.fn == ir::syms.wb_move) {
                base::fatalf("missing stack map index for %v", v.long_string())
            }
        }
    }
    let (call, ok) = try_as<&ssa::AuxCall>(v.aux)
    if ok {
        if nowritebarrierrec_check != nil {
            nowritebarrierrec_check.record_call(s.pp.cur_func, call.fn, v.pos)
        }
    }
    if s.maxarg < v.aux_int {
        s.maxarg = v.aux_int
    }
}

// State.use_args records the fact that an instruction needs a certain amount of
// callee args space for its use.
export function (mutable s: &State).use_args(n: int64) {
    if s.maxarg < n {
        s.maxarg = n
    }
}

// field_idx finds the index of the field referred to by the ODOT node n.
function field_idx(mutable n: &ir::SelectorExpr) -> integer {
    let mutable t = n.x.type()
    if not is_struct_not_simd(t) {
        panic("ODOT's LHS is not a struct")
    }
    for (i, f) in t.fields() {
        if f.sym == n.sel {
            if f.offset != n.offset() {
                panic("field offset doesn't match")
            }
            return i
        }
    }
    panic(fmt::sprintf("can't find field in expr %v\n", n))
}

// Ssafn holds frontend information about a function that the backend is processing.
// It also exports a bunch of compiler services for the ssa backend.
struct Ssafn {
    curfn: &ir::Func,
    strings: {string: &obj::LSym},
    stksize: int64,
    stkptrsize: int64,
    stkalign: int64,
    log_field: boolean,
}

// Ssafn.string_data returns a symbol which
// is the data component of a global string constant containing s.
export function (mutable e: &Ssafn).string_data(s: string) -> &obj::LSym {
    {
        let (aux, ok) = e.strings[s]
        if ok {
            return aux
        }
    }
    if e.strings == nil {
        e.strings = ({string: &obj::LSym})::new()
    }
    let data = staticdata::string_sym(e.curfn.pos(), s)
    e.strings[s] = data
    return data
}

// Ssafn.split_slot returns a slot representing the data of parent starting at offset.
export function (mutable e: &Ssafn).split_slot(mutable parent: &ssa::LocalSlot, suffix: string, offset: int64, t: &types::Type) -> ssa::LocalSlot {
    let mutable node = parent.n
    if node.class != ir::PAUTO or node.addrtaken() {
        return ssa::LocalSlot { n: node, type: t, off: parent.off + offset }
    }
    let sym = &types::Sym { name: node.sym().name + suffix, pkg: types::local_pkg }
    let mutable n = e.curfn.new_local(parent.n.pos(), sym, t)
    n.set_used(true)
    n.set_esc(ir::ESC_NEVER)
    types::calc_size(t)
    return ssa::LocalSlot { n: n, type: t, off: 0, split_of: parent, split_offset: offset }
}

// Ssafn.logf logs a message from the compiler.
export function (e: &Ssafn).logf(msg: string, args: [any]...) {
    if e.log_field {
        fmt::printf(msg, args...)
    }
}

export function (e: &Ssafn).log() -> boolean {
    return e.log_field
}

// Ssafn.fatalf reports a compiler error and exits.
export function (e: &Ssafn).fatalf(pos: src::XPos, msg: string, args: [any]...) {
    base::pos = pos
    let nargs = ([any]) { ir::func_name(e.curfn) }.extend(args)
    base::fatalf("'%s': " + msg, nargs...)
}

// Ssafn.warnl reports a "warning", which is usually flag-triggered
// logging output for the benefit of tests.
export function (e: &Ssafn).warnl(pos: src::XPos, fmt_: string, args: [any]...) {
    base::warnf_at(pos, fmt_, args...)
}

export function (e: &Ssafn).debug_checknil() -> boolean {
    return base::debug.nil_val != 0
}

export function (e: &Ssafn).use_write_barrier() -> boolean {
    return base::flag.wb
}

export function (mutable e: &Ssafn).syslook(name: string) -> &obj::LSym {
    when name is {
        "goschedguarded" => {
            return ir::syms.goschedguarded
        }
        "writeBarrier" => {
            return ir::syms.write_barrier
        }
        "wbZero" => {
            return ir::syms.wb_zero
        }
        "wbMove" => {
            return ir::syms.wb_move
        }
        "cxCheckMemmove" => {
            return ir::syms.cx_check_memmove
        }
        "cxCheckPtrWrite" => {
            return ir::syms.cx_check_ptr_write
        }
    }
    e.fatalf(src::no_x_pos, "unknown Syslook func %v", name)
    return nil
}

export function (e: &Ssafn).func() -> &ir::Func {
    return e.curfn
}

function clobber_base(n: ir::Node) -> ir::Node {
    if n.op() == ir::ODOT {
        let n = assert_as<&ir::SelectorExpr>(n)
        if n.x.type().num_fields() == 1 {
            return clobber_base(n.x)
        }
    }
    if n.op() == ir::OINDEX {
        let n = assert_as<&ir::IndexExpr>(n)
        if n.x.type().is_array() and n.x.type().num_elem() == 1 {
            return clobber_base(n.x)
        }
    }
    return n
}

// call_target_l_sym returns the correct LSym to call 'callee' using its ABI.
function call_target_l_sym(mutable callee: &ir::Name) -> &obj::LSym {
    if callee.func == nil {
        return callee.linksym()
    }
    return callee.linksym_abi(callee.func.abi)
}

// DEFER_STRUCT_FN_FIELD is the field index of _defer.fn.
const DEFER_STRUCT_FN_FIELD = 4

let mutable defer_type: &types::Type

// deferstruct returns a type interchangeable with runtime._defer.
// Make sure this stays in sync with runtime/runtime2.go:_defer.
function deferstruct() -> &types::Type {
    if defer_type != nil {
        return defer_type
    }
    let makefield = function(name: string, t: &types::Type) -> &types::Field {
        let sym = (nil as &types::Pkg).lookup(name)
        return types::new_field(src::no_x_pos, sym, t)
    }
    let fields: [&types::Field] = [
        makefield("heap", types::types[types::TBOOL]),
        makefield("rangefunc", types::types[types::TBOOL]),
        makefield("sp", types::types[types::TUINTPTR]),
        makefield("pc", types::types[types::TUINTPTR]),
        makefield("fn", types::types[types::TUINTPTR]),
        makefield("link", types::types[types::TUINTPTR]),
        makefield("head", types::types[types::TUINTPTR])
    ]
    {
        let name = fields[DEFER_STRUCT_FN_FIELD].sym.name
        if name != "fn" {
            base::fatalf("deferStructFnField is %q, not fn", name)
        }
    }
    let mutable n = ir::new_decl_name_at(src::no_x_pos, ir::OTYPE, ir::pkgs.runtime.lookup("_defer"))
    let mutable typ = types::new_named(n)
    n.set_type(typ)
    n.set_typecheck(1)
    typ.set_underlying(types::new_struct(fields))
    types::calc_struct_size(typ)
    defer_type = typ
    return typ
}

// spill_slot_addr uses LocalSlot information to initialize an obj.Addr
// The resulting addr is used in a non-standard context -- in the prologue
// of a function, before the frame has been constructed, so the standard
// addressing for the parameters will be wrong.
export function spill_slot_addr(spill: ssa::Spill, base_reg: int16, extra_offset: int64) -> obj::Addr {
    return obj::Addr { name: obj::NAME_NONE, type: obj::TYPE_MEM, reg: base_reg, offset: spill.offset + extra_offset }
}

function is_struct_not_simd(mutable t: &types::Type) -> boolean {
    return t.is_struct() and not t.is_simd()
}

export let mutable bounds_check_func: [&obj::LSym; ssa::BOUNDS_KIND_COUNT]
