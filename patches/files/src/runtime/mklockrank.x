// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build ignore


// mklockrank records the static rank graph of the locks in the
// runtime and generates the rank checking structures in lockrank.go.

module main_inner

import bytes
import flag
import fmt
import x.format
import internal.dag
import io
import log
import os
import strings
import unsafe as _

// ranks describes the lock rank graph. See "go doc internal/dag" for
// the syntax.
//
// "a < b" means a must be acquired before b if both are held
// (or, if b is held, a cannot be acquired).
//
// "NONE < a" means no locks may be held when a is acquired.
//
// If a lock is not given a rank, then it is assumed to be a leaf
// lock, which means no other lock can be acquired while it is held.
// Therefore, leaf locks do not need to be given an explicit rank.
//
// Ranks in all caps are pseudo-nodes that help define order, but do
// not actually define a rank.
//
// TODO: It's often hard to correlate rank names to locks. Change
// these to be more consistent with the locks they label.
const RANKS = "\n# Sysmon\nNONE\n< sysmon\n< scavenge, forcegc, computeMaxProcs, updateMaxProcsG;\n\n# Defer\nNONE < defer;\n\n# GC\nNONE <\n  sweepWaiters,\n  assistQueue,\n  strongFromWeakQueue,\n  cleanupQueue,\n  sweep;\n\n# Test only\nNONE < testR, testW;\n\n# vgetrandom\nNONE < vgetrandom;\n\nNONE < timerSend;\n\n# Scheduler, timers, netpoll\nNONE < allocmW, execW, cpuprof, pollCache, pollDesc, wakeableSleep;\nscavenge, sweep, testR, wakeableSleep, timerSend < hchan;\nassistQueue,\n  cleanupQueue,\n  computeMaxProcs,\n  cpuprof,\n  forcegc,\n  updateMaxProcsG,\n  hchan,\n  pollDesc, # pollDesc can interact with timers, which can lock sched.\n  scavenge,\n  strongFromWeakQueue,\n  sweep,\n  sweepWaiters,\n  testR,\n  wakeableSleep\n# Above SCHED are things that can call into the scheduler.\n< SCHED\n# Below SCHED is the scheduler implementation.\n< allocmR,\n  execR;\nallocmR, execR, hchan < sched;\nsched < allg, allp;\n\n# Channels\nNONE < notifyList;\nhchan, notifyList < sudog;\n\nhchan, pollDesc, wakeableSleep < timers;\ntimers, timerSend < timer < netpollInit;\n\n# Semaphores\nNONE < root;\n\n# Itabs\nNONE\n< itab\n< reflectOffs;\n\n# Typelinks\nNONE\n< typelinks;\n\n# Synctest\nhchan,\n  notifyList,\n  reflectOffs,\n  root,\n  strongFromWeakQueue,\n  sweepWaiters,\n  timer,\n  timers\n< synctest;\n\n# User arena state\nNONE < userArenaState;\n\n# Tracing without a P uses a global trace buffer.\nscavenge\n# Above TRACEGLOBAL can emit a trace event without a P.\n< TRACEGLOBAL\n# Below TRACEGLOBAL manages the global tracing buffer.\n# Note that traceBuf eventually chains to MALLOC, but we never get that far\n# in the situation where there's no P.\n< traceBuf;\n# Starting/stopping tracing traces strings.\ntraceBuf < traceStrings;\n\n# Malloc\nallg,\n  allocmR,\n  allp, # procresize\n  execR, # May grow stack\n  execW, # May allocate after BeforeFork\n  hchan,\n  notifyList,\n  reflectOffs,\n  timer,\n  traceStrings,\n  typelinks,\n  userArenaState,\n  vgetrandom\n# Above MALLOC are things that can allocate memory.\n< MALLOC\n# Below MALLOC is the malloc implementation.\n< fin,\n  spanSetSpine,\n  mspanSpecial,\n  traceTypeTab,\n  MPROF;\n\n# We can acquire gcBitsArenas for pinner bits, and\n# it's guarded by mspanSpecial.\nMALLOC, mspanSpecial < gcBitsArenas;\n\n# Memory profiling\nMPROF < profInsert, profBlock, profMemActive;\nprofMemActive < profMemFuture;\n\n# Stack allocation and copying\ngcBitsArenas,\n  netpollInit,\n  profBlock,\n  profInsert,\n  profMemFuture,\n  spanSetSpine,\n  synctest,\n  fin,\n  root\n# Anything that can grow the stack can acquire STACKGROW.\n# (Most higher layers imply STACKGROW, like MALLOC.)\n< STACKGROW\n# Below STACKGROW is the stack allocator/copying implementation.\n< gscan;\ngscan < stackpool;\ngscan < stackLarge;\n# Generally, hchan must be acquired before gscan. But in one case,\n# where we suspend a G and then shrink its stack, syncadjustsudogs\n# can acquire hchan locks while holding gscan. To allow this case,\n# we use hchanLeaf instead of hchan.\ngscan < hchanLeaf;\n\n# Write barrier\ndefer,\n  gscan,\n  mspanSpecial,\n  pollCache,\n  sudog,\n  timer\n# Anything that can have write barriers can acquire WB.\n# Above WB, we can have write barriers.\n< WB\n# Below WB is the write barrier implementation.\n< wbufSpans;\n\n# xRegState allocator\nsched < xRegAlloc;\n\n# spanSPMCs allocator and list\nWB, sched < spanSPMCs;\n\n# Span allocator\nstackLarge,\n  stackpool,\n  wbufSpans\n# Above mheap is anything that can call the span allocator.\n< mheap;\n# Below mheap is the span allocator implementation.\n#\n# Specials: we're allowed to allocate a special while holding\n# an mspanSpecial lock, and they're part of the malloc implementation.\n# Pinner bits might be freed by the span allocator.\nmheap, mspanSpecial < mheapSpecial;\n# Fixallocs\nmheap, mheapSpecial, xRegAlloc, spanSPMCs < globalAlloc;\n\n# Execution tracer events (with a P)\nhchan,\n  mheap,\n  root,\n  sched,\n  traceStrings,\n  notifyList,\n  fin\n# Above TRACE is anything that can create a trace event\n< TRACE\n< trace\n< traceStackTab;\n\n# panic is handled specially. It is implicitly below all other locks.\nNONE < panic;\n# deadlock is not acquired while holding panic, but it also needs to be\n# below all other locks.\npanic < deadlock;\n# raceFini is only held while exiting.\npanic < raceFini;\n\n# RWMutex internal read lock\n\nallocmR,\n  allocmW\n< allocmRInternal;\n\nexecR,\n  execW\n< execRInternal;\n\ntestR,\n  testW\n< testRInternal;\n"

//x:linkname cyclic_ranks runtime.cyclicRanks
// cyclicRanks lists lock ranks that allow multiple locks of the same
// rank to be acquired simultaneously. The runtime enforces ordering
// within these ranks using a separate mechanism.
let cyclic_ranks = {string: boolean} { "timers": true, "hchan": true, "hchanLeaf": true, "deadlock": true }

function main_inner() {
    let flag_o = flag::string_val("o", "", "write to `file` instead of stdout")
    let flag_dot = flag::bool_val("dot", false, "emit graphviz output instead of Go")
    flag::parse()
    if flag::n_arg() != 0 {
        fmt::fprintf(os::stderr, "too many arguments")
        os::exit(2)
    }
    let (g, mutable err) = dag::parse(RANKS)
    if err != nil {
        log::fatal(err)
    }
    let mutable out: [byte] = nil
    if *flag_dot {
        let b: bytes::Buffer = bytes::Buffer {}
        g.transitive_reduction()
        for k in cyclic_ranks.keys() {
            g.add_edge(k, k)
        }
        g.transpose()
        generate_dot(&b, g)
        out = b.bytes()
    } else {
        let b_inner: bytes::Buffer = bytes::Buffer {}
        generate_go(&b_inner, g)
        (out, err) = format::source(b_inner.bytes())
        if err != nil {
            log::fatal(err)
        }
    }
    if *flag_o != "" {
        err = os::write_file(*flag_o, out, 0666)
    } else {
        (_, err) = os::stdout.write(out)
    }
    if err != nil {
        log::fatal(err)
    }
}

//x:linkname generate_go runtime.generateGo
function generate_go(w: io::Writer, g: &dag::Graph) {
    fmt::fprintf(w, "// Code generated by mklockrank.go; DO NOT EDIT.\n\nmodule runtime\n\nimport unsafe as _\n\nnewtype LockRank = int64\n\n")
    let topo = g.topo()
    {
        let (mutable i, mutable j) = (0, topo.length() - 1)
        while i < j {
            (topo[i], topo[j]) = (topo[j], topo[i])
            (i, j) = (i + 1, j - 1)
        }
    }
    fmt::fprintf(w, "// Constants representing the ranks of all non-leaf runtime locks, in rank order.\n// Locks with lower rank must be taken before locks with higher rank,\n// in addition to satisfying the partial order in lockPartialOrder.\n// A few ranks allow self-cycles, which are specified in lockPartialOrder.\n")
    let mutable value = 1
    for rank in topo {
        if is_pseudo(rank) {
            fmt::fprintf(w, "// %s\n", rank)
        } else {
            fmt::fprintf(w, "const %s: LockRank = %d\n", xconst(rank), value)
            value += 1
        }
    }
    fmt::fprintf(w, "\n// lockRankLeafRank is the rank of lock that does not have a declared rank,\n// and hence is a leaf lock.\nconst LOCK_RANK_LEAF_RANK: LockRank = 1000\n")
    fmt::fprintf(w, "\n//x:linkname lock_names runtime.lockNames\n// lockNames gives the names associated with each of the above ranks.\nlet lock_names = [string] {")
    let mutable first = true
    for rank in topo {
        if is_pseudo(rank) {
            continue
        }
        if first {
            fmt::fprintf(w, " ")
            first = false
        } else {
            fmt::fprintf(w, ", ")
        }
        fmt::fprintf(w, "%s: %q", xconst(rank), rank)
    }
    fmt::fprintf(w, " }\n")
    fmt::fprintf(w, "\nexport function (rank: LockRank).string() -> string {\n    if rank == 0 {\n        return \"UNKNOWN\"\n    }\n    if rank == LOCK_RANK_LEAF_RANK {\n        return \"LEAF\"\n    }\n    if (rank < 0) or ((rank as integer) >= lock_names.length()) {\n        return \"BAD RANK\"\n    }\n    return lock_names[rank]\n}\n")
    fmt::fprintf(w, "\n//x:linkname lock_partial_order_inner runtime.lockPartialOrder\n// lockPartialOrder is the transitive closure of the lock rank graph.\n// An entry for rank X lists all of the ranks that can already be held\n// when rank X is acquired.\n//\n// Lock ranks that allow self-cycles list themselves.\nlet lock_partial_order_inner: [[LockRank]] = [[LockRank]] {")
    let mutable first_inner = true
    for rank in topo {
        if is_pseudo(rank) {
            continue
        }
        let mutable list = ([string])::with_length(0)
        for before in g.edges(rank) {
            if not is_pseudo(before) {
                list = list.appending(xconst(before))
            }
        }
        if cyclic_ranks[rank] {
            list = list.appending(xconst(rank))
        }
        if first_inner {
            fmt::fprintf(w, " ")
            first_inner = false
        } else {
            fmt::fprintf(w, ", ")
        }
        fmt::fprintf(w, "%s: ", xconst(rank))
        if list.length() == 0 {
            fmt::fprintf(w, "[LockRank]::with_length(0)")
        } else {
            fmt::fprintf(w, "[LockRank] { %s }", strings::join(list, ", "))
        }
    }
    fmt::fprintf(w, " }\n")
}

// cname returns the Go const name for the given lock rank label.
function cname(label_: string) -> string {
    return "lockRank" + strings::to_upper(label_[..<1]) + label_[1..]
}

// xconst returns the X const name for the given lock rank label.
function xconst(label: string) -> string {
    let b = strings::Builder {}
    b.write_string("LOCK_RANK_")
    let n = label.length()
    for i in 0..<n {
        let c = label[i]
        if ('A' <= c) and (c <= 'Z') {
            if i > 0 {
                let prev = label[i - 1]
                let prev_lower = ('a' <= prev) and (prev <= 'z')
                let next_lower = (i + 1 < n) and ('a' <= label[i + 1]) and (label[i + 1] <= 'z')
                if prev_lower or next_lower {
                    b.write_byte(('_' as byte))
                }
            }
            b.write_byte(c)
        } else if ('a' <= c) and (c <= 'z') {
            b.write_byte(((c - 'a' + 'A') as byte))
        } else {
            b.write_byte(c)
        }
    }
    return b.string()
}

//x:linkname is_pseudo runtime.isPseudo
function is_pseudo(label_: string) -> boolean {
    return strings::to_upper(label_) == label_
}

//x:linkname generate_dot runtime.generateDot
// generateDot emits a Graphviz dot representation of g to w.
function generate_dot(w: io::Writer, g: &dag::Graph) {
    fmt::fprintf(w, "digraph g {\n")
    for node in g.nodes {
        fmt::fprintf(w, "%q;\n", node)
    }
    for node_inner in g.nodes {
        for to in g.edges(node_inner) {
            fmt::fprintf(w, "%q -> %q;\n", node_inner, to)
        }
    }
    fmt::fprintf(w, "}\n")
}
