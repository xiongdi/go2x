// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build !fips140v1.0

// X 0.0.3 — src/crypto/internal/fips140test/entropy_test.x
module fipstest

import bytes
import crypto.internal.cryptotest
import "crypto/internal/entropy/v1.0.0" as entropy
import crypto.internal.fips140.drbg
import crypto.rand
import crypto.sha256
import crypto.sha512
import encoding.hex
import flag
import fmt
import internal.testenv
import io.fs
import os
import path.filepath
import runtime
import strings
import testing
import time

let flag_entropy_samples = flag::string_val("entropy-samples", "", "store entropy samples with the provided `suffix`")

let flag_nistsp80090_b = flag::bool_val("nist-sp800-90b", false, "run NIST SP 800-90B tests (requires docker)")

export function test_entropy_samples(mutable t: &testing::T) {
    cryptotest::must_support_fips140(t)
    let now = time::now().utc()
    let mutable seq_sample_count = 1_000_000
    if *flag_entropy_samples != "" {
        seq_sample_count = 300_000_000
    }
    let seq_samples = ([uint8])::with_length(seq_sample_count)
    samples_or_try_again(t, seq_samples)
    let seq_samples_name = fmt::sprintf("entropy_samples_sequential_%s_%s_%s_%s_%s.bin", entropy::version(), runtime::GOOS, runtime::GOARCH, *flag_entropy_samples, now.format("20060102T150405Z"))
    if *flag_entropy_samples != "" {
        {
            let err = os::write_file(seq_samples_name, seq_samples, 0o644)
            if err != nil {
                t.fatalf("failed to write samples to %q: %v", seq_samples_name, err)
            }
        }
        t.logf("wrote %s", seq_samples_name)
    }
    let restart_samples: [[uint8; 1000]; 1000] = ([[byte; 1000]; 1000])::zero()
    for i in 0..<restart_samples.length() {
        let samples: [uint8; 1024] = ([byte; 1024])::zero()
        samples_or_try_again(t, samples[..])
        restart_samples[i][..].copy_from(samples[..])
    }
    let restart_samples_name = fmt::sprintf("entropy_samples_restart_%s_%s_%s_%s_%s.bin", entropy::version(), runtime::GOOS, runtime::GOARCH, *flag_entropy_samples, now.format("20060102T150405Z"))
    if *flag_entropy_samples != "" {
        let (mutable f, err) = os::create(restart_samples_name)
        if err != nil {
            t.fatalf("failed to create %q: %v", restart_samples_name, err)
        }
        for i in 0..<restart_samples.length() {
            {
                let (_, err) = f.write(restart_samples[i][..])
                if err != nil {
                    t.fatalf("failed to write samples to %q: %v", restart_samples_name, err)
                }
            }
        }
        {
            let err = f.close()
            if err != nil {
                t.fatalf("failed to close %q: %v", restart_samples_name, err)
            }
        }
        t.logf("wrote %s", restart_samples_name)
    }
    if *flag_nistsp80090_b {
        if *flag_entropy_samples == "" {
            t.fatalf("-nist-sp800-90b requires -entropy-samples to be set too")
        }
        {
            let err = testenv::command(t, "docker", "image", "inspect", "nist-sp800-90b").run()
            if err != nil {
                t.logf("building nist-sp800-90b docker image")
                let dockerfile = filepath::join(t.temp_dir(), "Dockerfile.SP800-90B_EntropyAssessment")
                {
                    let err = os::write_file(dockerfile, nistsp80090_b_dockerfile as [byte], 0o644)
                    if err != nil {
                        t.fatalf("failed to write Dockerfile: %v", err)
                    }
                }
                let (out, err) = testenv::command(t, "docker", "build", "-t", "nist-sp800-90b", "-f", dockerfile, "/var/empty").combined_output()
                if err != nil {
                    t.fatalf("failed to build nist-sp800-90b docker image: %v\n%s", err, out)
                }
            }
        }
        let (pwd, mutable err) = os::getwd()
        if err != nil {
            t.fatalf("failed to get current working directory: %v", err)
        }
        t.logf("running ea_non_iid analysis")
        let (mutable out, _re_0_1) = testenv::command(t, "docker", "run", "--rm", "-v", fmt::sprintf("%s:%s", pwd, pwd), "-w", pwd, "nist-sp800-90b", "ea_non_iid", seq_samples_name, "8").combined_output()
        err = _re_0_1
        if err != nil {
            t.fatalf("ea_non_iid failed: %v\n%s", err, out)
        }
        t.logf("\n%s", out)
        let mutable h_i = out as string
        h_i = strings::trim_space(h_i[strings::last_index_byte(h_i, ' ') + 1..])
        t.logf("running ea_restart analysis with H_I = %s", h_i)
        (out, err) = testenv::command(t, "docker", "run", "--rm", "-v", fmt::sprintf("%s:%s", pwd, pwd), "-w", pwd, "nist-sp800-90b", "ea_restart", restart_samples_name, "8", h_i).combined_output()
        if err != nil {
            t.fatalf("ea_restart failed: %v\n%s", err, out)
        }
        t.logf("\n%s", out)
    }
}

export let nistsp80090_b_dockerfile = "\nFROM ubuntu:24.04\nRUN apt-get update && apt-get install -y build-essential git \\\n    libbz2-dev libdivsufsort-dev libjsoncpp-dev libgmp-dev libmpfr-dev libssl-dev \\\n    && rm -rf /var/lib/apt/lists/*\nRUN git clone --depth 1 https://github.com/usnistgov/SP800-90B_EntropyAssessment.git\nRUN cd SP800-90B_EntropyAssessment && git checkout 8924f158c97e7b805e0f95247403ad4c44b9cd6f\nWORKDIR ./SP800-90B_EntropyAssessment/cpp/\nRUN make all\nRUN cd selftest && ./selftest\nRUN cp ea_non_iid ea_restart /usr/local/bin/\n"

let mutable memory: entropy::ScratchBuffer

// samples_or_try_again calls entropy.Samples up to 10 times until it succeeds.
// Samples has a non-negligible chance of failing the health tests, as required
// by SP 800-90B.
function samples_or_try_again(mutable t: &testing::T, samples: [uint8]) {
    t.helper()
    for _ in 0..<10 {
        {
            let err = entropy::samples(samples, &memory)
            if err != nil {
                t.logf("entropy.Samples() failed: %v", err)
                continue
            }
        }
        return
    }
    t.fatal("entropy.Samples() failed 10 times in a row")
}

export function test_entropy_sha384(mutable t: &testing::T) {
    let mutable input: [uint8; 1024] = ([byte; 1024])::zero()
    for i in 0..<input.length() {
        input[i] = i as uint8
    }
    let want = sha512::sum384(input[..])
    let got = entropy::sha384(&input)
    if got != want {
        t.errorf("SHA384() = %x, want %x", got, want)
    }
    for l in 0..<1024 * 3 + 1 {
        let input = ([byte])::with_length(l)
        rand::read(input)
        let want = sha512::sum384(input)
        let got = entropy::testing_only_sha384(input)
        if got != want {
            t.errorf("TestingOnlySHA384(%d bytes) = %x, want %x", l, got, want)
        }
    }
}

export function test_entropy_repetition_count_test(mutable t: &testing::T) {
    let good = bytes::repeat(bytes::repeat([42], 40).appending(1), 100)
    {
        let err = entropy::repetition_count_test(good)
        if err != nil {
            t.errorf("RepetitionCountTest(good) = %v, want nil", err)
        }
    }
    let mutable bad = bytes::repeat([0], 40)
    bad = bad.extend(bytes::repeat([1], 40))
    bad = bad.extend(bytes::repeat([42], 41))
    bad = bad.extend(bytes::repeat([2], 40))
    {
        let err = entropy::repetition_count_test(bad)
        if err == nil {
            t.error("RepetitionCountTest(bad) = nil, want error")
        }
    }
    bad = bytes::repeat([42], 41)
    {
        let err = entropy::repetition_count_test(bad)
        if err == nil {
            t.error("RepetitionCountTest(bad) = nil, want error")
        }
    }
}

export function test_entropy_adaptive_proportion_test(mutable t: &testing::T) {
    let mutable good = bytes::repeat([0], 409)
    good = good.extend(bytes::repeat([1], 512 - 409))
    good = good.extend(bytes::repeat([0], 409))
    {
        let err = entropy::adaptive_proportion_test(good)
        if err != nil {
            t.errorf("AdaptiveProportionTest(good) = %v, want nil", err)
        }
    }
    let mutable bad = bytes::repeat([1], 100)
    bad = bad.extend(bytes::repeat([1, 2, 3, 4, 5, 6], 100))
    bad = bad.extend(bytes::repeat([42], 410))
    {
        let err = entropy::adaptive_proportion_test(bad[..<bad.length() - 1])
        if err != nil {
            t.errorf("AdaptiveProportionTest(bad[:len(bad)-1]) = %v, want nil", err)
        }
    }
    {
        let err = entropy::adaptive_proportion_test(bad)
        if err == nil {
            t.error("AdaptiveProportionTest(bad) = nil, want error")
        }
    }
}

export function test_entropy_unchanged(mutable t: &testing::T) {
    testenv::must_have_source(t)
    let h = sha256::new()
    let root = os::dir_fs("../entropy/v1.0.0")
    {
        let err = fs::walk_dir(root, ".", function(path: string, d: fs::DirEntry, mutable err: Error) -> Error {
            if err != nil {
                return err
            }
            if d.is_dir() {
                return nil
            }
            let (data, _re_1_1) = fs::read_file(root, path)
            err = _re_1_1
            if err != nil {
                return err
            }
            t.logf("Hashing %s (%d bytes)", path, data.length())
            fmt::fprintf(h, "%s %d\n", path, data.length())
            h.write(data)
            return nil
        })
        if err != nil {
            t.fatalf("WalkDir: %v", err)
        }
    }
    let exp = "435580503e3a56c3e3e0baf4ceb726325bd3acb800ce2a1a2791a59aa88ed128"
    {
        let got = hex::encode_to_string(h.sum(nil))
        if got != exp {
            t.errorf("hash of crypto/internal/entropy/v1.0.0 = %s, want %s", got, exp)
        }
    }
}

export function test_entropy_race(t: &testing::T) {
    for _ in 0..<16 {
        concurrently { function() {
            (_, _) = entropy::seed(&memory)
        }() }
    }
    for _ in 0..<16 {
        concurrently { function() {
            let b: [byte; 64] = ([byte; 64])::zero()
            drbg::read(b[..])
        }() }
    }
}

let mutable sink: byte

export function benchmark_entropy_seed(mutable b: &testing::B) {
    while b.loop() {
        let (seed, err) = entropy::seed(&memory)
        if err != nil {
            b.fatalf("entropy.Seed() failed: %v", err)
        }
        sink ^= seed[0]
    }
}
