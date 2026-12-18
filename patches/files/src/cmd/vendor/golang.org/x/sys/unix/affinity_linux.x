// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// CPU affinity functions

// X 0.0.3 — src/cmd/vendor/golang.org/x/sys/unix/affinity_linux.x
module unix

import math.bits
import unsafe

const CPU_SET_SIZE = CPU_SETSIZE / NCPUBITS

// CPUSet represents a bit mask of CPUs, to be used with `sched_getaffinity`, `sched_setaffinity`,
// and `set_mem_policy`.
// Note this type can only represent CPU IDs 0 through 1023.
// Use `CPUSetDynamic`/`new_cpu_set` instead to avoid this limit.
export newtype CPUSet = [CpuMask; CPU_SET_SIZE]

// CPUSetDynamic represents a bit mask of CPUs, to be used with `sched_getaffinity_dynamic`,
// `sched_setaffinity_dynamic`, and `set_mem_policy_dynamic`. Use `new_cpu_set` to allocate.
export newtype CPUSetDynamic = [CpuMask]

//x:linkname sched_affinity cmd/vendor/golang.org/x/sys/unix.schedAffinity
function sched_affinity(trap: uintptr, pid: integer, size: uintptr, ptr: unsafe::Pointer) -> Error {
    let (_, _, e) = raw_syscall(trap, pid as uintptr, size as uintptr, ptr as uintptr)
    if e != 0 {
        return errno_err(e)
    }
    return nil
}

//x:linkname sched_getaffinity cmd/vendor/golang.org/x/sys/unix.SchedGetaffinity
// sched_getaffinity gets the CPU affinity mask of the thread specified by pid.
// If pid is 0 the calling thread is used.
export function sched_getaffinity(pid: integer, set: &CPUSet) -> Error {
    return sched_affinity(SYS_SCHED_GETAFFINITY, pid, unsafe::sizeof(*set), set as unsafe::Pointer)
}

//x:linkname sched_setaffinity cmd/vendor/golang.org/x/sys/unix.SchedSetaffinity
// sched_setaffinity sets the CPU affinity mask of the thread specified by pid.
// If pid is 0 the calling thread is used.
export function sched_setaffinity(pid: integer, set: &CPUSet) -> Error {
    return sched_affinity(SYS_SCHED_SETAFFINITY, pid, unsafe::sizeof(*set), set as unsafe::Pointer)
}

// CPUSet.zero clears the set s, so that it contains no CPUs.
export function (s: &CPUSet).zero() {
    s[..].clear()
}

// CPUSet.fill adds all possible CPU bits to the set s. On Linux, `sched_setaffinity`
// will silently ignore any invalid CPU bits in `CPUSet` so this is an
// efficient way of resetting the CPU affinity of a process.
export function (s: &CPUSet).fill() {
    cpu_mask_fill(s[..])
}

//x:linkname cpu_bits_index cmd/vendor/golang.org/x/sys/unix.cpuBitsIndex
function cpu_bits_index(cpu: integer) -> integer {
    return cpu / NCPUBITS
}

//x:linkname cpu_bits_mask cmd/vendor/golang.org/x/sys/unix.cpuBitsMask
function cpu_bits_mask(cpu: integer) -> CpuMask {
    return (1 << ((cpu as uint) % NCPUBITS)) as CpuMask
}

//x:linkname cpu_mask_fill cmd/vendor/golang.org/x/sys/unix.cpuMaskFill
function cpu_mask_fill(mutable s: [CpuMask]) {
    for i in 0..<s.length() {
        s[i] = ~(0 as CpuMask)
    }
}

//x:linkname cpu_mask_set cmd/vendor/golang.org/x/sys/unix.cpuMaskSet
function cpu_mask_set(mutable s: [CpuMask], cpu: integer) {
    let i = cpu_bits_index(cpu)
    if i < s.length() {
        s[i] |= cpu_bits_mask(cpu)
    }
}

//x:linkname cpu_mask_clear cmd/vendor/golang.org/x/sys/unix.cpuMaskClear
function cpu_mask_clear(mutable s: [CpuMask], cpu: integer) {
    let i = cpu_bits_index(cpu)
    if i < s.length() {
        s[i] &= ~cpu_bits_mask(cpu)
    }
}

//x:linkname cpu_mask_is_set cmd/vendor/golang.org/x/sys/unix.cpuMaskIsSet
function cpu_mask_is_set(s: [CpuMask], cpu: integer) -> boolean {
    let i = cpu_bits_index(cpu)
    if i < s.length() {
        return s[i] & cpu_bits_mask(cpu) != 0
    }
    return false
}

//x:linkname cpu_mask_count cmd/vendor/golang.org/x/sys/unix.cpuMaskCount
function cpu_mask_count(s: [CpuMask]) -> integer {
    let mutable c = 0
    for b in s {
        c += bits::ones_count64(b as uint64)
    }
    return c
}

// CPUSet.set adds cpu to the set s. If cpu is out of bounds for s, no action is taken.
export function (s: &CPUSet).set(cpu: integer) {
    cpu_mask_set(s[..], cpu)
}

// CPUSet.clear removes cpu from the set s. If cpu is out of bounds for s, no action is taken.
export function (s: &CPUSet).clear(cpu: integer) {
    cpu_mask_clear(s[..], cpu)
}

// CPUSet.is_set reports whether cpu is in the set s.
export function (s: &CPUSet).is_set(cpu: integer) -> boolean {
    return cpu_mask_is_set(s[..], cpu)
}

// CPUSet.count returns the number of CPUs in the set s.
export function (s: &CPUSet).count() -> integer {
    return cpu_mask_count(s[..])
}

//x:linkname new_cpu_set cmd/vendor/golang.org/x/sys/unix.NewCPUSet
// new_cpu_set creates a CPU affinity mask capable of representing CPU IDs
// up to maxCPU (exclusive).
export function new_cpu_set(max_cpu: integer) -> CPUSetDynamic {
    let mutable num_masks = (max_cpu + NCPUBITS - 1) / NCPUBITS
    if num_masks == 0 {
        num_masks = 1
    }
    return CPUSetDynamic::with_length(num_masks)
}

// CPUSetDynamic.zero clears the set s, so that it contains no CPUs.
export function (s: CPUSetDynamic).zero() {
    for i in 0..<s.length() {
        s[i] = 0 as CpuMask
    }
}

// CPUSetDynamic.fill adds all possible CPU bits to the set s. On Linux, `sched_setaffinity_dynamic`
// will silently ignore any invalid CPU bits in `CPUSetDynamic` so this is an
// efficient way of resetting the CPU affinity of a process.
export function (s: CPUSetDynamic).fill() {
    cpu_mask_fill(s)
}

// CPUSetDynamic.set adds cpu to the set s. If cpu is out of bounds for s, no action is taken.
export function (s: CPUSetDynamic).set(cpu: integer) {
    cpu_mask_set(s, cpu)
}

// CPUSetDynamic.clear removes cpu from the set s. If cpu is out of bounds for s, no action is taken.
export function (s: CPUSetDynamic).clear(cpu: integer) {
    cpu_mask_clear(s, cpu)
}

// CPUSetDynamic.is_set reports whether cpu is in the set s.
export function (s: CPUSetDynamic).is_set(cpu: integer) -> boolean {
    return cpu_mask_is_set(s, cpu)
}

// CPUSetDynamic.count returns the number of CPUs in the set s.
export function (s: CPUSetDynamic).count() -> integer {
    return cpu_mask_count(s)
}

function (s: CPUSetDynamic).size() -> uintptr {
    return (s.length() as uintptr) * unsafe::sizeof(0 as CpuMask)
}

function (mutable s: CPUSetDynamic).pointer() -> unsafe::Pointer {
    if s.length() == 0 {
        return nil
    }
    return (&s[0]) as unsafe::Pointer
}

//x:linkname sched_getaffinity_dynamic cmd/vendor/golang.org/x/sys/unix.SchedGetaffinityDynamic
// sched_getaffinity_dynamic gets the CPU affinity mask of the thread specified by pid.
// If pid is 0 the calling thread is used.
// If the set is smaller than the size of the affinity mask used by the kernel,
// `EINVAL` is returned.
export function sched_getaffinity_dynamic(pid: integer, set: CPUSetDynamic) -> Error {
    return sched_affinity(SYS_SCHED_GETAFFINITY, pid, set.size(), set.pointer())
}

//x:linkname sched_setaffinity_dynamic cmd/vendor/golang.org/x/sys/unix.SchedSetaffinityDynamic
// sched_setaffinity_dynamic sets the CPU affinity mask of the thread specified by pid.
// If pid is 0 the calling thread is used.
export function sched_setaffinity_dynamic(pid: integer, set: CPUSetDynamic) -> Error {
    return sched_affinity(SYS_SCHED_SETAFFINITY, pid, set.size(), set.pointer())
}
