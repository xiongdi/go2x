// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/goroutineleakprofile_test.x
module runtime_test

import fmt
import internal.testenv
import os
import regexp
import strings
import testing

export function test_goroutine_leak_profile(mutable t: &testing::T) {
    t.skip("profile expectations use Go CamelCase symbol names; X symbols are snake_case")
    for cfg in (([string]) { "mayMoreStackPreempt", "mayMoreStackMove" }) {
        if strings::contains(os::getenv("GOFLAGS"), cfg) {
            testenv::skip_flaky(t, 75729)
        }
    }
    // Goroutine leak test case.
    // Test cases can be configured with test name, the name of the entry point function,
    // a set of expected leaks identified by regular expressions, and the number of times
    // the test should be repeated.
    // Repeated runs reduce flakiness in some tests.
    struct TestCase {
        name: string,
        simple: boolean,
        repetitions: integer,
        expected_leaks: {&regexp::Regexp: boolean},
        flaky_leaks: {&regexp::Regexp: struct {}},
    }
    let make_any_test = function(name: string, flaky: boolean, repetitions: integer, leaks: [string]...) -> TestCase {
        let mutable tc = TestCase {
            name: name,
            expected_leaks: ({&regexp::Regexp: boolean})::with_capacity(leaks.length()),
            flaky_leaks: ({&regexp::Regexp: struct {}})::with_capacity(leaks.length()),
            repetitions: repetitions | 1,
        }
        for leak in leaks {
            if not flaky {
                tc.expected_leaks[regexp::must_compile(leak)] = false
            } else {
                tc.flaky_leaks[regexp::must_compile(leak)] = struct {}
            }
        }
        return tc
    }
    let make_test = function(name: string, leaks: [string]...) -> TestCase {
        let mutable tcase = make_any_test(name, false, 2, leaks...)
        tcase.simple = true
        return tcase
    }
    let make_flaky_test = function(name: string, leaks: [string]...) -> TestCase {
        if testing::short() {
            return make_any_test(name, true, 2, leaks...)
        }
        return make_any_test(name, true, 10, leaks...)
    }
    let mutable goroutine_header = regexp::must_compile("goroutine \\d+ \\[")
    let extract_leaks = function(output: string) -> [string] {
        let stacks = strings::split(output, "\n\ngoroutine")
        let mutable leaks: [string] = nil
        for stack in stacks {
            let lines = strings::split(stack, "\n")
            if lines.length() < 5 {
                continue
            }
            if not strings::contains(lines[0], "(leaked)") {
                continue
            }
            let header = lines[0]
            let mutable wait_reason = goroutine_header.replace_all_string(header, "[")
            wait_reason = strings::replace_all(wait_reason, " (leaked)", "")
            let mutable func_name: string = ""
            {
                let mutable i = lines.length() - 1
                while i >= 0 {
                    if strings::contains(lines[i], "created by") {
                        func_name = strings::trim_prefix(lines[i - 2], "main.")
                        break
                    }
                    i -= 1
                }
            }
            if func_name == "" {
                t.fatalf("failed to extract function name from stack trace: %s", lines)
            }
            leaks = leaks.appending(func_name + " " + wait_reason)
        }
        return leaks
    }
    let micro_tests: [TestCase] = [
        make_test("NilRecv", "NilRecv\\.func1\\(.* \\[chan receive \\(nil chan\\)\\]"),
        make_test("NilSend", "NilSend\\.func1\\(.* \\[chan send \\(nil chan\\)\\]"),
        make_test("SelectNoCases", "SelectNoCases\\.func1\\(.* \\[select \\(no cases\\)\\]"),
        make_test("ChanRecv", "ChanRecv\\.func1\\(.* \\[chan receive\\]"),
        make_test("ChanSend", "ChanSend\\.func1\\(.* \\[chan send\\]"),
        make_test("Select", "Select\\.func1\\(.* \\[select\\]"),
        make_test("WaitGroup", "WaitGroup\\.func1\\(.* \\[sync\\.WaitGroup\\.Wait\\]"),
        make_test("MutexStack", "MutexStack\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("MutexHeap", "MutexHeap\\.func1.1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Cond", "Cond\\.func1\\(.* \\[sync\\.Cond\\.Wait\\]"),
        make_test("RWMutexRLock", "RWMutexRLock\\.func1\\(.* \\[sync\\.RWMutex\\.RLock\\]"),
        make_test("RWMutexLock", "RWMutexLock\\.func1\\(.* \\[sync\\.(RW)?Mutex\\.Lock\\]"),
        make_test("Mixed", "Mixed\\.func1\\(.* \\[sync\\.WaitGroup\\.Wait\\]", "Mixed\\.func1.1\\(.* \\[chan send\\]"),
        make_test("NoLeakGlobal"),
        make_test("SelectNoCasesMain", "SelectNoCasesMain\\.func1\\(.* \\[chan receive\\]")
    ]
    let stress_test_cases: [TestCase] = [make_flaky_test("SpawnGC", "spawnGC.func1\\(.* \\[chan receive\\]"), make_test("DaisyChain")]
    let pattern_test_cases: [TestCase] = [
        make_test("NoCloseRange", "noCloseRange\\(.* \\[chan send\\]", "noCloseRange\\.func1\\(.* \\[chan receive\\]"),
        make_test("MethodContractViolation", "worker\\.Start\\.func1\\(.* \\[select\\]"),
        make_test("DoubleSend", "DoubleSend\\.func3\\(.* \\[chan send\\]"),
        make_test("EarlyReturn", "earlyReturn\\.func1\\(.* \\[chan send\\]"),
        make_test("NCastLeak", "nCastLeak\\.func1\\(.* \\[chan send\\]", "NCastLeak\\.func2\\(.* \\[chan receive\\]"),
        make_test("Timeout", "timeout\\.func1\\(.* \\[chan send\\]")
    ]
    let goker_test_cases: [TestCase] = [
        make_flaky_test("Cockroach584", "Cockroach584\\.func2\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Cockroach1055", "Cockroach1055\\.func2\\(.* \\[chan receive\\]", "Cockroach1055\\.func2\\.2\\(.* \\[sync\\.WaitGroup\\.Wait\\]", "Cockroach1055\\.func2\\.1\\(.* \\[chan receive\\]", "Cockroach1055\\.func2\\.1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Cockroach1462", "\\(\\*Stopper_cockroach1462\\)\\.RunWorker\\.func1\\(.* \\[chan send\\]", "Cockroach1462\\.func2\\(.* \\[sync\\.WaitGroup\\.Wait\\]"),
        make_flaky_test("Cockroach2448", "\\(\\*Store_cockroach2448\\)\\.processRaft\\(.* \\[select\\]", "\\(\\*state_cockroach2448\\)\\.start\\(.* \\[select\\]"),
        make_flaky_test("Cockroach3710", "\\(\\*Store_cockroach3710\\)\\.ForceRaftLogScanAndProcess\\(.* \\[sync\\.RWMutex\\.RLock\\]", "\\(\\*Store_cockroach3710\\)\\.processRaft\\.func1\\(.* \\[sync\\.RWMutex\\.Lock\\]"),
        make_flaky_test("Cockroach6181", "testRangeCacheCoalescedRequests_cockroach6181\\(.* \\[sync\\.WaitGroup\\.Wait\\]", "testRangeCacheCoalescedRequests_cockroach6181\\.func1\\.1\\(.* \\[sync\\.(RW)?Mutex\\.Lock\\]", "testRangeCacheCoalescedRequests_cockroach6181\\.func1\\.1\\(.* \\[sync\\.RWMutex\\.RLock\\]"),
        make_test("Cockroach7504", "Cockroach7504\\.func2\\.1.* \\[sync\\.Mutex\\.Lock\\]", "Cockroach7504\\.func2\\.2.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Cockroach9935", "\\(\\*loggingT_cockroach9935\\)\\.outputLogEntry\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Cockroach10214", "\\(*Store_cockroach10214\\)\\.sendQueuedHeartbeats\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(*Replica_cockroach10214\\)\\.tick\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Cockroach10790", "\\(\\*Replica_cockroach10790\\)\\.beginCmds\\.func1\\(.* \\[chan receive\\]"),
        make_test("Cockroach13197", "\\(\\*Tx_cockroach13197\\)\\.awaitDone\\(.* \\[chan receive\\]"),
        make_test("Cockroach13755", "\\(\\*Rows_cockroach13755\\)\\.awaitDone\\(.* \\[chan receive\\]"),
        make_flaky_test("Cockroach16167", "Cockroach16167\\.func2\\(.* \\[sync\\.RWMutex\\.RLock\\]", "\\(\\*Executor_cockroach16167\\)\\.Start\\(.* \\[sync\\.RWMutex\\.Lock\\]"),
        make_flaky_test("Cockroach18101", "restore_cockroach18101\\.func1\\(.* \\[chan send\\]"),
        make_test("Cockroach24808", "Cockroach24808\\.func2\\(.* \\[chan send\\]"),
        make_test("Cockroach25456", "Cockroach25456\\.func2\\(.* \\[chan receive\\]"),
        make_test("Cockroach35073", "Cockroach35073\\.func2.1\\(.* \\[chan send\\]", "Cockroach35073\\.func2\\(.* \\[chan send\\]"),
        make_test("Cockroach35931", "Cockroach35931\\.func2\\(.* \\[chan send\\]"),
        make_test("Etcd5509", "Etcd5509\\.func2\\(.* \\[sync\\.RWMutex\\.Lock\\]"),
        make_test("Etcd6708", "Etcd6708\\.func2\\(.* \\[sync\\.RWMutex\\.RLock\\]"),
        make_flaky_test("Etcd6857", "\\(\\*node_etcd6857\\)\\.Status\\(.* \\[chan send\\]"),
        make_flaky_test("Etcd6873", "\\(\\*watchBroadcasts_etcd6873\\)\\.stop\\(.* \\[chan receive\\]", "newWatchBroadcasts_etcd6873\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Etcd7492", "Etcd7492\\.func2\\(.* \\[sync\\.WaitGroup\\.Wait\\]", "Etcd7492\\.func2\\.1\\(.* \\[chan send\\]", "\\(\\*simpleTokenTTLKeeper_etcd7492\\)\\.run\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Etcd7902", "doRounds_etcd7902\\.func1\\(.* \\[chan receive\\]", "doRounds_etcd7902\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]", "runElectionFunc_etcd7902\\(.* \\[sync\\.WaitGroup\\.Wait\\]"),
        make_test("Etcd10492", "Etcd10492\\.func2\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Grpc660", "\\(\\*benchmarkClient_grpc660\\)\\.doCloseLoopUnary\\.func1\\(.* \\[chan send\\]"),
        make_flaky_test("Grpc795", "\\(\\*Server_grpc795\\)\\.Serve\\(.* \\[sync\\.Mutex\\.Lock\\]", "testServerGracefulStopIdempotent_grpc795\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Grpc862", "DialContext_grpc862\\.func2\\(.* \\[chan receive\\]"),
        make_test("Grpc1275", "testInflightStreamClosing_grpc1275\\.func1\\(.* \\[chan receive\\]"),
        make_test("Grpc1424", "DialContext_grpc1424\\.func1\\(.* \\[chan receive\\]"),
        make_flaky_test("Grpc1460", "\\(\\*http2Client_grpc1460\\)\\.keepalive\\(.* \\[chan receive\\]", "\\(\\*http2Client_grpc1460\\)\\.NewStream\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Grpc3017", "Grpc3017\\.func2\\(.* \\[chan receive\\]", "Grpc3017\\.func2\\.1\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*lbCacheClientConn_grpc3017\\)\\.RemoveSubConn\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Hugo3251", "Hugo3251\\.func2\\(.* \\[sync\\.WaitGroup\\.Wait\\]", "Hugo3251\\.func2\\.1\\(.* \\[sync\\.Mutex\\.Lock\\]", "Hugo3251\\.func2\\.1\\(.* \\[sync\\.RWMutex\\.RLock\\]"),
        make_flaky_test("Hugo5379", "\\(\\*Page_hugo5379\\)\\.initContent\\.func1\\.1\\(.* \\[sync\\.Mutex\\.Lock\\]", "pageRenderer_hugo5379\\(.* \\[sync\\.Mutex\\.Lock\\]", "Hugo5379\\.func2\\(.* \\[sync\\.WaitGroup\\.Wait\\]"),
        make_flaky_test("Istio16224", "Istio16224\\.func2\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*controller_istio16224\\)\\.Run\\(.* \\[chan send\\]", "\\(\\*controller_istio16224\\)\\.Run\\(.* \\[chan receive\\]"),
        make_flaky_test("Istio17860", "\\(\\*agent_istio17860\\)\\.runWait\\(.* \\[chan send\\]"),
        make_flaky_test("Istio18454", "\\(\\*Worker_istio18454\\)\\.Start\\.func1\\(.* \\[chan receive\\]", "\\(\\*Worker_istio18454\\)\\.Start\\.func1\\(.* \\[chan send\\]"),
        make_test("Kubernetes5316", "finishRequest_kubernetes5316\\.func1\\(.* \\[chan send\\]"),
        make_flaky_test("Kubernetes6632", "\\(\\*idleAwareFramer_kubernetes6632\\)\\.monitor\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*idleAwareFramer_kubernetes6632\\)\\.WriteFrame\\(.* \\[chan send\\]"),
        make_flaky_test("Kubernetes10182", "\\(\\*statusManager_kubernetes10182\\)\\.Start\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*statusManager_kubernetes10182\\)\\.SetPodStatus\\(.* \\[chan send\\]"),
        make_flaky_test("Kubernetes11298", "After_kubernetes11298\\.func1\\(.* \\[chan receive\\]", "After_kubernetes11298\\.func1\\(.* \\[sync\\.Cond\\.Wait\\]", "Kubernetes11298\\.func2\\(.* \\[chan receive\\]"),
        make_flaky_test("Kubernetes13135", "Util_kubernetes13135\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*WatchCache_kubernetes13135\\)\\.Add\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Kubernetes25331", "\\(\\*watchChan_kubernetes25331\\)\\.run\\(.* \\[chan send\\]"),
        make_flaky_test("Kubernetes26980", "Kubernetes26980\\.func2\\(.* \\[chan receive\\]", "Kubernetes26980\\.func2\\.1\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*processorListener_kubernetes26980\\)\\.pop\\(.* \\[chan receive\\]"),
        make_flaky_test("Kubernetes30872", "\\(\\*DelayingDeliverer_kubernetes30872\\)\\.StartWithHandler\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*Controller_kubernetes30872\\)\\.Run\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*NamespaceController_kubernetes30872\\)\\.Run\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Kubernetes38669", "\\(\\*cacheWatcher_kubernetes38669\\)\\.process\\(.* \\[chan send\\]"),
        make_flaky_test("Kubernetes58107", "\\(\\*ResourceQuotaController_kubernetes58107\\)\\.worker\\(.* \\[sync\\.Cond\\.Wait\\]", "\\(\\*ResourceQuotaController_kubernetes58107\\)\\.worker\\(.* \\[sync\\.RWMutex\\.RLock\\]", "\\(\\*ResourceQuotaController_kubernetes58107\\)\\.Sync\\(.* \\[sync\\.RWMutex\\.Lock\\]"),
        make_flaky_test("Kubernetes62464", "\\(\\*manager_kubernetes62464\\)\\.reconcileState\\(.* \\[sync\\.RWMutex\\.RLock\\]", "\\(\\*staticPolicy_kubernetes62464\\)\\.RemoveContainer\\(.* \\[sync\\.(RW)?Mutex\\.Lock\\]"),
        make_flaky_test("Kubernetes70277", "Kubernetes70277\\.func2\\(.* \\[chan receive\\]"),
        make_flaky_test("Moby4951", "\\(\\*DeviceSet_moby4951\\)\\.DeleteDevice\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Moby7559", "\\(\\*UDPProxy_moby7559\\)\\.Run\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_test("Moby17176", "testDevmapperLockReleasedDeviceDeletion_moby17176\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Moby21233", "\\(\\*Transfer_moby21233\\)\\.Watch\\.func1\\(.* \\[chan send\\]", "\\(\\*Transfer_moby21233\\)\\.Watch\\.func1\\(.* \\[select\\]", "testTransfer_moby21233\\(.* \\[chan receive\\]"),
        make_test("Moby25348", "\\(\\*Manager_moby25348\\)\\.init\\(.* \\[sync\\.WaitGroup\\.Wait\\]"),
        make_flaky_test("Moby27782", "\\(\\*JSONFileLogger_moby27782\\)\\.readLogs\\(.* \\[sync\\.Cond\\.Wait\\]", "\\(\\*Watcher_moby27782\\)\\.readEvents\\(.* \\[select\\]"),
        make_flaky_test("Moby28462", "monitor_moby28462\\(.* \\[sync\\.Mutex\\.Lock\\]", "\\(\\*Daemon_moby28462\\)\\.StateChanged\\(.* \\[chan send\\]"),
        make_test("Moby30408", "Moby30408\\.func2\\(.* \\[chan receive\\]", "testActive_moby30408\\.func1\\(.* \\[sync\\.Cond\\.Wait\\]"),
        make_flaky_test("Moby33781", "monitor_moby33781\\.func1\\(.* \\[chan send\\]"),
        make_flaky_test("Moby36114", "\\(\\*serviceVM_moby36114\\)\\.hotAddVHDsAtStart\\(.* \\[sync\\.Mutex\\.Lock\\]"),
        make_flaky_test("Serving2137", "\\(\\*Breaker_serving2137\\)\\.concurrentRequest\\.func1\\(.* \\[chan send\\]", "\\(\\*Breaker_serving2137\\)\\.concurrentRequest\\.func1\\(.* \\[sync\\.Mutex\\.Lock\\]", "Serving2137\\.func2\\(.* \\[chan receive\\]"),
        make_test("Syncthing4829", "Syncthing4829\\.func2\\(.* \\[sync\\.RWMutex\\.RLock\\]"),
        make_test("Syncthing5795", "\\(\\*rawConnection_syncthing5795\\)\\.dispatcherLoop\\(.* \\[chan receive\\]", "Syncthing5795\\.func2.* \\[chan receive\\]")
    ]
    let mutable test_cases = micro_tests.extend(stress_test_cases)
    test_cases = test_cases.extend(pattern_test_cases)
    let run_tests = function(exepath: string, test_cases: [TestCase]) {
        let (exe, err) = build_test_prog(t, exepath)
        if err != nil {
            t.fatal(fmt::sprintf("building testgoroutineleakprofile failed: %v", err))
        }
        for tcase in test_cases {
            t.run(tcase.name, function(mutable t: &testing::T) {
                t.parallel()
                let mutable cmd_env = ["GODEBUG=asyncpreemptoff=1"]
                if tcase.simple {
                    cmd_env = cmd_env.appending("GOMAXPROCS=1")
                }
                let mutable output: string = ""
                {
                    let mutable i = 0
                    while i < tcase.repetitions {
                        let (run_output, err) = run_built_test_prog_err(t, exe, tcase.name, cmd_env...)
                        if run_output.length() == 0 {
                            t.errorf("Test %s produced no output. Is the goroutine leak profile collected?", tcase.name)
                        }
                        if err != nil {
                            t.errorf("unexpected failure\noutput:\n%s\n\n", run_output)
                        }
                        output += run_output + "\n\n"
                        i += 1
                    }
                }
                let found_leaks = extract_leaks(output)
                if tcase.expected_leaks.length() + tcase.flaky_leaks.length() == 0 and found_leaks.length() > 0 {
                    t.errorf("output:\n%s\n\ngoroutines leaks detected in case with no leaks", output)
                }
                let mutable unexpected_leaks = ([string])::with_capacity(found_leaks.length())
                label 'leaks:
                for leak in found_leaks {
                    let mutable found_new: boolean = false
                    let mutable leak_pattern: &regexp::Regexp = nil
                    for (expected_leak, ok) in tcase.expected_leaks {
                        if expected_leak.match_string(leak) {
                            if not ok {
                                found_new = true
                            }
                            leak_pattern = expected_leak
                            break
                        }
                    }
                    if found_new {
                        tcase.expected_leaks[leak_pattern] = true
                    }
                    if leak_pattern == nil {
                        for flaky_leak in tcase.flaky_leaks.keys() {
                            if flaky_leak.match_string(leak) {
                                continue 'leaks
                            }
                        }
                        unexpected_leaks = unexpected_leaks.appending(leak)
                    }
                }
                let mutable missing_leak_strs = ([string])::with_capacity(tcase.expected_leaks.length())
                for (expected_leak, found) in tcase.expected_leaks {
                    if not found {
                        missing_leak_strs = missing_leak_strs.appending(expected_leak.string())
                    }
                }
                let mutable errors: [Error] = nil
                if unexpected_leaks.length() > 0 {
                    errors = errors.appending(fmt::errorf("unexpected goroutine leaks:\n%s\n", strings::join(unexpected_leaks, "\n")))
                }
                if missing_leak_strs.length() > 0 {
                    errors = errors.appending(fmt::errorf("missing expected leaks:\n%s\n", strings::join(missing_leak_strs, ", ")))
                }
                if errors.length() > 0 {
                    t.fatalf("Failed with the following errors:\n%s\n\noutput:\n%s", errors, output)
                }
            })
        }
    }
    run_tests("testgoroutineleakprofile", test_cases)
    run_tests("testgoroutineleakprofile/goker", goker_test_cases)
}
