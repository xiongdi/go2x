// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/metrics/description.x
module metrics

import internal.godebugs
import unsafe as _

// Description describes a runtime metric.
export struct Description {
    export name: string,
    export description: string,
    export kind: ValueKind,
    export cumulative: boolean,
}

//x:linkname all_desc runtime/metrics.allDesc
// The English language descriptions below must be kept in sync with the
// descriptions of each metric in doc.go by running 'go generate'.
let mutable all_desc: [Description] = [Description {
    name: "/cpu/classes/gc/mark/assist:cpu-seconds",
    description: "Estimated total CPU time goroutines spent performing GC tasks " + "to assist the GC and prevent it from falling behind the application. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/gc/mark/dedicated:cpu-seconds",
    description: "Estimated total CPU time spent performing GC tasks on " + "processors (as defined by GOMAXPROCS) dedicated to those tasks. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/gc/mark/idle:cpu-seconds",
    description: "Estimated total CPU time spent performing GC tasks on " + "spare CPU resources that the Go scheduler could not otherwise find " + "a use for. This should be subtracted from the total GC CPU time to " + "obtain a measure of compulsory GC CPU time. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/gc/pause:cpu-seconds",
    description: "Estimated total CPU time spent with the application paused by " + "the GC. Even if only one thread is running during the pause, this is " + "computed as GOMAXPROCS times the pause latency because nothing else " + "can be executing. This is the exact sum of samples in " + "/sched/pauses/total/gc:seconds if each sample is multiplied by " + "GOMAXPROCS at the time it is taken. This metric is an overestimate, " + "and not directly comparable to system CPU time measurements. Compare " + "only with other /cpu/classes metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/gc/total:cpu-seconds",
    description: "Estimated total CPU time spent performing GC tasks. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics. Sum of all metrics in /cpu/classes/gc.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/idle:cpu-seconds",
    description: "Estimated total available CPU time not spent executing any Go or Go runtime code. " + "In other words, the part of /cpu/classes/total:cpu-seconds that was unused. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/scavenge/assist:cpu-seconds",
    description: "Estimated total CPU time spent returning unused memory to the " + "underlying platform in response eagerly to memory pressure. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/scavenge/background:cpu-seconds",
    description: "Estimated total CPU time spent performing background tasks " + "to return unused memory to the underlying platform. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/scavenge/total:cpu-seconds",
    description: "Estimated total CPU time spent performing tasks that return " + "unused memory to the underlying platform. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics. Sum of all metrics in /cpu/classes/scavenge.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/total:cpu-seconds",
    description: "Estimated total available CPU time for user Go code " + "or the Go runtime, as defined by GOMAXPROCS. In other words, GOMAXPROCS " + "integrated over the wall-clock duration this process has been executing for. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics. Sum of all metrics in /cpu/classes.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cpu/classes/user:cpu-seconds",
    description: "Estimated total CPU time spent running user Go code. This may " + "also include some small amount of time spent in the Go runtime. " + "This metric is an overestimate, and not directly comparable to " + "system CPU time measurements. Compare only with other /cpu/classes " + "metrics.",
    kind: KIND_FLOAT64,
    cumulative: true,
}, Description {
    name: "/cx/go-to-c-calls:calls",
    description: "Count of calls made from Go to C by the current process.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/cleanups/executed:cleanups",
    description: "Approximate total count of cleanup functions (created by runtime.AddCleanup) " + "executed by the runtime. Subtract /gc/cleanups/queued:cleanups to approximate " + "cleanup queue length. Useful for detecting slow cleanups holding up the queue.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/cleanups/queued:cleanups",
    description: "Approximate total count of cleanup functions (created by runtime.AddCleanup) " + "queued by the runtime for execution. Subtract from /gc/cleanups/executed:cleanups " + "to approximate cleanup queue length. Useful for detecting slow cleanups holding up the queue.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/cycles/automatic:gc-cycles",
    description: "Count of completed GC cycles generated by the Go runtime.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/cycles/forced:gc-cycles",
    description: "Count of completed GC cycles forced by the application.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/cycles/total:gc-cycles",
    description: "Count of all completed GC cycles.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/finalizers/executed:finalizers",
    description: "Total count of finalizer functions (created by runtime.SetFinalizer) " + "executed by the runtime. Subtract /gc/finalizers/queued:finalizers to approximate " + "finalizer queue length. Useful for detecting finalizers overwhelming the queue, " + "either by being too slow, or by there being too many of them.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/finalizers/queued:finalizers",
    description: "Total count of finalizer functions (created by runtime.SetFinalizer) and " + "queued by the runtime for execution. Subtract from /gc/finalizers/executed:finalizers " + "to approximate finalizer queue length. Useful for detecting slow finalizers holding up the queue.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description { name: "/gc/gogc:percent", description: "Heap size target percentage configured by the user, otherwise 100. This " + "value is set by the GOGC environment variable, and the runtime/debug.SetGCPercent " + "function.", kind: KIND_UINT64 }, Description { name: "/gc/gomemlimit:bytes", description: "Go runtime memory limit configured by the user, otherwise " + "math.MaxInt64. This value is set by the GOMEMLIMIT environment variable, and " + "the runtime/debug.SetMemoryLimit function.", kind: KIND_UINT64 }, Description {
    name: "/gc/heap/allocs-by-size:bytes",
    description: "Distribution of heap allocations by approximate size. " + "Bucket counts increase monotonically. " + "Note that this does not include tiny objects as defined by " + "/gc/heap/tiny/allocs:objects, only tiny blocks.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/gc/heap/allocs:bytes",
    description: "Cumulative sum of memory allocated to the heap by the application.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/heap/allocs:objects",
    description: "Cumulative count of heap allocations triggered by the application. " + "Note that this does not include tiny objects as defined by " + "/gc/heap/tiny/allocs:objects, only tiny blocks.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/heap/frees-by-size:bytes",
    description: "Distribution of freed heap allocations by approximate size. " + "Bucket counts increase monotonically. " + "Note that this does not include tiny objects as defined by " + "/gc/heap/tiny/allocs:objects, only tiny blocks.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/gc/heap/frees:bytes",
    description: "Cumulative sum of heap memory freed by the garbage collector.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description {
    name: "/gc/heap/frees:objects",
    description: "Cumulative count of heap allocations whose storage was freed " + "by the garbage collector. " + "Note that this does not include tiny objects as defined by " + "/gc/heap/tiny/allocs:objects, only tiny blocks.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description { name: "/gc/heap/goal:bytes", description: "Heap size target for the end of the GC cycle.", kind: KIND_UINT64 }, Description { name: "/gc/heap/live:bytes", description: "Heap memory occupied by live objects that were marked by the previous GC.", kind: KIND_UINT64 }, Description { name: "/gc/heap/objects:objects", description: "Number of objects, live or unswept, occupying heap memory.", kind: KIND_UINT64 }, Description {
    name: "/gc/heap/tiny/allocs:objects",
    description: "Count of small allocations that are packed together into blocks. " + "These allocations are counted separately from other allocations " + "because each individual allocation is not tracked by the runtime, " + "only their block. Each block is already accounted for in " + "allocs-by-size and frees-by-size.",
    kind: KIND_UINT64,
    cumulative: true,
}, Description { name: "/gc/limiter/last-enabled:gc-cycle", description: "GC cycle the last time the GC CPU limiter was enabled. " + "This metric is useful for diagnosing the root cause of an out-of-memory " + "error, because the limiter trades memory for CPU time when the GC's CPU " + "time gets too high. This is most likely to occur with use of SetMemoryLimit. " + "The first GC cycle is cycle 1, so a value of 0 indicates that it was never enabled.", kind: KIND_UINT64 }, Description {
    name: "/gc/pauses:seconds",
    description: "Deprecated. Prefer the identical /sched/pauses/total/gc:seconds.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description { name: "/gc/scan/globals:bytes", description: "The total amount of global variable space that is scannable.", kind: KIND_UINT64 }, Description { name: "/gc/scan/heap:bytes", description: "The total amount of heap space that is scannable.", kind: KIND_UINT64 }, Description { name: "/gc/scan/stack:bytes", description: "The number of bytes of stack that were scanned last GC cycle.", kind: KIND_UINT64 }, Description { name: "/gc/scan/total:bytes", description: "The total amount space that is scannable. Sum of all metrics in /gc/scan.", kind: KIND_UINT64 }, Description {
    name: "/gc/stack/starting-size:bytes",
    description: "The stack size of new goroutines.",
    kind: KIND_UINT64,
    cumulative: false,
}, Description { name: "/memory/classes/heap/free:bytes", description: "Memory that is completely free and eligible to be returned to the underlying system, " + "but has not been. This metric is the runtime's estimate of free address space that is backed by " + "physical memory.", kind: KIND_UINT64 }, Description { name: "/memory/classes/heap/objects:bytes", description: "Memory occupied by live objects and dead objects that have not yet been marked free by the garbage collector.", kind: KIND_UINT64 }, Description { name: "/memory/classes/heap/released:bytes", description: "Memory that is completely free and has been returned to the underlying system. This " + "metric is the runtime's estimate of free address space that is still mapped into the process, " + "but is not backed by physical memory.", kind: KIND_UINT64 }, Description { name: "/memory/classes/heap/stacks:bytes", description: "Memory allocated from the heap that is reserved for stack space, whether or not it is currently in-use. " + "Currently, this represents all stack memory for goroutines. It also includes all OS thread stacks in non-cx programs. " + "Note that stacks may be allocated differently in the future, and this may change.", kind: KIND_UINT64 }, Description { name: "/memory/classes/heap/unused:bytes", description: "Memory that is reserved for heap objects but is not currently used to hold heap objects.", kind: KIND_UINT64 }, Description { name: "/memory/classes/metadata/mcache/free:bytes", description: "Memory that is reserved for runtime mcache structures, but not in-use.", kind: KIND_UINT64 }, Description { name: "/memory/classes/metadata/mcache/inuse:bytes", description: "Memory that is occupied by runtime mcache structures that are currently being used.", kind: KIND_UINT64 }, Description { name: "/memory/classes/metadata/mspan/free:bytes", description: "Memory that is reserved for runtime mspan structures, but not in-use.", kind: KIND_UINT64 }, Description { name: "/memory/classes/metadata/mspan/inuse:bytes", description: "Memory that is occupied by runtime mspan structures that are currently being used.", kind: KIND_UINT64 }, Description { name: "/memory/classes/metadata/other:bytes", description: "Memory that is reserved for or used to hold runtime metadata.", kind: KIND_UINT64 }, Description { name: "/memory/classes/os-stacks:bytes", description: "Stack memory allocated by the underlying operating system. " + "In non-cx programs this metric is currently zero. This may change in the future." + "In cx programs this metric includes OS thread stacks allocated directly from the OS. " + "Currently, this only accounts for one stack in c-shared and c-archive build modes, " + "and other sources of stacks from the OS are not measured. This too may change in the future.", kind: KIND_UINT64 }, Description { name: "/memory/classes/other:bytes", description: "Memory used by execution trace buffers, structures for debugging the runtime, finalizer and profiler specials, and more.", kind: KIND_UINT64 }, Description { name: "/memory/classes/profiling/buckets:bytes", description: "Memory that is used by the stack trace hash map used for profiling.", kind: KIND_UINT64 }, Description { name: "/memory/classes/total:bytes", description: "All memory mapped by the Go runtime into the current process as read-write. Note that this does not include memory mapped by code called via cx or via the syscall package. Sum of all metrics in /memory/classes.", kind: KIND_UINT64 }, Description { name: "/sched/gomaxprocs:threads", description: "The current runtime.GOMAXPROCS setting, or the number of operating system threads that can execute user-level Go code simultaneously.", kind: KIND_UINT64 }, Description {
    name: "/sched/goroutines-created:goroutines",
    description: "Count of goroutines created since program start.",
    cumulative: true,
    kind: KIND_UINT64,
}, Description { name: "/sched/goroutines/not-in-go:goroutines", description: "Approximate count of goroutines running or blocked in a system call or cx call. Not guaranteed to add up to /sched/goroutines:goroutines with other goroutine metrics.", kind: KIND_UINT64 }, Description { name: "/sched/goroutines/runnable:goroutines", description: "Approximate count of goroutines ready to execute, but not executing. Not guaranteed to add up to /sched/goroutines:goroutines with other goroutine metrics.", kind: KIND_UINT64 }, Description { name: "/sched/goroutines/running:goroutines", description: "Approximate count of goroutines executing. Always less than or equal to /sched/gomaxprocs:threads. Not guaranteed to add up to /sched/goroutines:goroutines with other goroutine metrics.", kind: KIND_UINT64 }, Description { name: "/sched/goroutines/waiting:goroutines", description: "Approximate count of goroutines waiting on a resource (I/O or sync primitives). Not guaranteed to add up to /sched/goroutines:goroutines with other goroutine metrics.", kind: KIND_UINT64 }, Description { name: "/sched/goroutines:goroutines", description: "Count of live goroutines.", kind: KIND_UINT64 }, Description {
    name: "/sched/latencies:seconds",
    description: "Distribution of the time goroutines have spent in the scheduler in a runnable state before actually running. Bucket counts increase monotonically.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/sched/pauses/stopping/gc:seconds",
    description: "Distribution of individual GC-related stop-the-world stopping latencies. This is the time it takes from deciding to stop the world until all Ps are stopped. This is a subset of the total GC-related stop-the-world time (/sched/pauses/total/gc:seconds). During this time, some threads may be executing. Bucket counts increase monotonically.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/sched/pauses/stopping/other:seconds",
    description: "Distribution of individual non-GC-related stop-the-world stopping latencies. This is the time it takes from deciding to stop the world until all Ps are stopped. This is a subset of the total non-GC-related stop-the-world time (/sched/pauses/total/other:seconds). During this time, some threads may be executing. Bucket counts increase monotonically.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/sched/pauses/total/gc:seconds",
    description: "Distribution of individual GC-related stop-the-world pause latencies. This is the time from deciding to stop the world until the world is started again. Some of this time is spent getting all threads to stop (this is measured directly in /sched/pauses/stopping/gc:seconds), during which some threads may still be running. Bucket counts increase monotonically.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description {
    name: "/sched/pauses/total/other:seconds",
    description: "Distribution of individual non-GC-related stop-the-world pause latencies. This is the time from deciding to stop the world until the world is started again. Some of this time is spent getting all threads to stop (measured directly in /sched/pauses/stopping/other:seconds). Bucket counts increase monotonically.",
    kind: KIND_FLOAT64_HISTOGRAM,
    cumulative: true,
}, Description { name: "/sched/threads/total:threads", description: "The current count of live threads that are owned by the Go runtime.", kind: KIND_UINT64 }, Description {
    name: "/sync/mutex/wait/total:seconds",
    description: "Approximate cumulative time goroutines have spent blocked on a sync.Mutex, sync.RWMutex, or runtime-internal lock. This metric is useful for identifying global changes in lock contention. Collect a mutex or block profile using the runtime/pprof package for more detailed contention data.",
    kind: KIND_FLOAT64,
    cumulative: true,
}]

function init() {
    let mutable i = 0
    while i < all_desc.length() and all_desc[i].name < "/godebug/" {
        i += 1
    }
    let mutable more = ([Description])::with_length_and_capacity(i, all_desc.length() + godebugs::all.length())
    more.copy_from(all_desc)
    for info in godebugs::all {
        if not info.opaque {
            more = more.appending(Description {
                name: "/godebug/non-default-behavior/" + info.name + ":events",
                description: "The number of non-default behaviors executed by the " + info.package + " package " + "due to a non-default " + "GODEBUG=" + info.name + "=... setting.",
                kind: KIND_UINT64,
                cumulative: true,
            })
        }
    }
    all_desc = more.extend(all_desc[i..])
}

//x:linkname all runtime/metrics.All
// all returns a slice of containing metric descriptions for all supported metrics.
export function all() -> [Description] {
    return all_desc
}
