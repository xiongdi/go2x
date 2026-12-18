// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/crypto/tls/bogo_shim_test.x
module tls

import bytes
import crypto.internal.cryptotest
import crypto.x509
import encoding.base64
import encoding.json
import encoding.pem
import errors
import flag
import fmt
import html.template
import internal.byteorder
import internal.testenv
import io
import log
import net
import os
import os.exec
import path.filepath
import runtime
import slices
import strconv
import strings
import testing
import time
import "golang.org/x/crypto/cryptobyte"

// BORINGSSL_MOD_VER is the version of BoringSSL that we test against.
// The pseudo-version can be found by executing:
// go mod download -json boringssl.googlesource.com/boringssl.git@latest
const BORINGSSL_MOD_VER = "v0.0.0-20260209204302-2a7ca5404e13"

let port = flag::string_val("port", "", "")

let server_inner = flag::bool_val("server", false, "")

let is_handshaker_supported = flag::bool_val("is-handshaker-supported", false, "")

let keyfile = flag::string_val("key-file", "", "")

let certfile = flag::string_val("cert-file", "", "")

let ocsp_response = flag_base64("ocsp-response", "")

let signing_prefs = flag_int_slice("signing-prefs", "")

let trust_cert = flag::string_val("trust-cert", "", "")

let min_version = flag::int_val("min-version", VERSION_SSL30, "")

let max_version = flag::int_val("max-version", VERSION_TLS13, "")

let expect_version = flag::int_val("expect-version", 0, "")

let no_tls1 = flag::bool_val("no-tls1", false, "")

let no_tls11 = flag::bool_val("no-tls11", false, "")

let no_tls12 = flag::bool_val("no-tls12", false, "")

let no_tls13 = flag::bool_val("no-tls13", false, "")

let require_any_client_certificate = flag::bool_val("require-any-client-certificate", false, "")

let shim_writes_first = flag::bool_val("shim-writes-first", false, "")

let resume_count = flag::int_val("resume-count", 0, "")

let curves = flag_int_slice("curves", "")

let expected_curve = flag::string_val("expect-curve-id", "", "")

let verify_prefs = flag_int_slice("verify-prefs", "")

let expected_sig_alg = flag::string_val("expect-peer-signature-algorithm", "", "")

let expected_peer_sig_alg = flag_int_slice("expect-peer-verify-pref", "")

let shim_id = flag::uint64_val("shim-id", 0, "")

let flag_ipv6 = flag::bool_val("ipv6", false, "")

let flag_expect_no_ech_name_override = flag::bool_val("expect-no-ech-name-override", false, "")

let flag_expect_ech_name_override = flag::string_val("expect-ech-name-override", "", "")

let flag_reverify_on_resume = flag::bool_val("reverify-on-resume", false, "")

let flag_on_resume_expect_reject_early_data = flag::bool_val("on-resume-expect-reject-early-data", false, "")

let flag_on_resume_expect_no_ech_name_override = flag::bool_val("on-resume-expect-no-ech-name-override", false, "")

let flag_enable_early_data = flag::bool_val("enable-early-data", false, "")

let flag_on_resume_expect_accept_early_data = flag::bool_val("on-resume-expect-accept-early-data", false, "")

let flag_expect_ticket_supports_early_data = flag::bool_val("expect-ticket-supports-early-data", false, "")

let flag_on_resume_shim_writes_first = flag::bool_val("on-resume-shim-writes-first", false, "")

let flag_use_custom_verify_callback = flag::bool_val("use-custom-verify-callback", false, "")

let ech_config_list = flag_base64("ech-config-list", "")

let expect_ech_accepted = flag::bool_val("expect-ech-accept", false, "")

let expect_hrr = flag::bool_val("expect-hrr", false, "")

let expect_no_hrr = flag::bool_val("expect-no-hrr", false, "")

let expected_ech_retry_configs = flag::string_val("expect-ech-retry-configs", "", "")

let expect_no_ech_retry_configs = flag::bool_val("expect-no-ech-retry-configs", false, "")

let on_initial_expect_ech_accepted = flag::bool_val("on-initial-expect-ech-accept", false, "")

let on_resume_ech_config_list = flag_base64("on-resume-ech-config-list", "")

let on_resume_expect_ech_accepted = flag::bool_val("on-resume-expect-ech-accept", false, "")

let expected_server_name = flag::string_val("expect-server-name", "", "")

let ech_server_config = flag_string_slice("ech-server-config", "")

let ech_server_key = flag_string_slice("ech-server-key", "")

let ech_server_retry_config = flag_string_slice("ech-is-retry-config", "")

let expect_session_miss = flag::bool_val("expect-session-miss", false, "")

let advertise_alpn = flag::string_val("advertise-alpn", "", "")

let expect_alpn = flag::string_val("expect-alpn", "", "")

let reject_alpn = flag::bool_val("reject-alpn", false, "")

let decline_alpn = flag::bool_val("decline-alpn", false, "")

let expect_advertised_alpn = flag::string_val("expect-advertised-alpn", "", "")

let select_alpn = flag::string_val("select-alpn", "", "")

let host_name = flag::string_val("host-name", "", "")

let verify_peer = flag::bool_val("verify-peer", false, "")

let wait_for_debugger = flag::bool_val("wait-for-debugger", false, "")

newtype StringSlice = [string]

function flag_string_slice(name: string, usage: string) -> &StringSlice {
    let f = &StringSlice::zero()
    flag::var(f, name, usage)
    return f
}

export function (saf: &StringSlice).string() -> string {
    return strings::join(*saf, ",")
}

export function (mutable saf: &StringSlice).set(s: string) -> Error {
    *saf = (*saf).appending(s)
    return nil
}

newtype IntSlice = [int64]

function flag_int_slice(name: string, usage: string) -> &IntSlice {
    let f = &IntSlice::zero()
    flag::var(f, name, usage)
    return f
}

export function (sf: &IntSlice).string() -> string {
    return strings::join(strings::split(fmt::sprint(*sf), " "), ",")
}

export function (mutable sf: &IntSlice).set(s: string) -> Error {
    let (i, err) = strconv::parse_int(s, 10, 64)
    if err != nil {
        return err
    }
    *sf = (*sf).appending(i)
    return nil
}

newtype Base64Flag = [byte]

function flag_base64(name: string, usage: string) -> &Base64Flag {
    let f = &Base64Flag::zero()
    flag::var(f, name, usage)
    return f
}

export function (f: &Base64Flag).string() -> string {
    return base64::std_encoding.encode_to_string(*f)
}

export function (mutable f: &Base64Flag).set(s: string) -> Error {
    if *f != nil {
        return fmt::errorf("multiple base64 values not supported")
    }
    let (b, err) = base64::std_encoding.decode_string(s)
    if err != nil {
        return err
    }
    *f = b
    return nil
}

function bogo_shim() {
    if *is_handshaker_supported {
        fmt::println("No")
        return
    }
    fmt::printf("BoGo shim flags: %q", os::args[1..])
    os::setenv("GODEBUG", os::getenv("GODEBUG") + ",tlsdemote256ecc=0")
    let mutable ciphersuites: [uint16] = nil
    for s in cipher_suites().extend(insecure_cipher_suites()) {
        ciphersuites = ciphersuites.appending(s.id)
    }
    let mutable cfg = &Config {
        server_name: "test",
        min_version: (*min_version) as uint16,
        max_version: (*max_version) as uint16,
        client_session_cache: new_lru_client_session_cache(0),
        cipher_suites: ciphersuites,
        get_config_for_client: function(chi: &ClientHelloInfo) -> (&Config, Error) {
            if *expect_advertised_alpn != "" {
                let mutable s = (*expect_advertised_alpn) as cryptobyte::StringValue
                let mutable expected_alp_ns: [string] = nil
                while not s.empty() {
                    let mutable alpn: cryptobyte::StringValue = nil
                    if not s.read_uint8_length_prefixed(&alpn) {
                        return (nil, fmt::errorf("unexpected error while parsing arguments for -expect-advertised-alpn"))
                    }
                    expected_alp_ns = expected_alp_ns.appending(alpn as string)
                }
                if not slices::equal(chi.supported_protos, expected_alp_ns) {
                    return (nil, fmt::errorf("unexpected ALPN: got %q, want %q", chi.supported_protos, expected_alp_ns))
                }
            }
            return (nil, nil)
        },
    }
    if *no_tls1 {
        cfg.min_version = VERSION_TLS11
        if *no_tls11 {
            cfg.min_version = VERSION_TLS12
            if *no_tls12 {
                cfg.min_version = VERSION_TLS13
                if *no_tls13 {
                    log::fatalf("no supported versions enabled")
                }
            }
        }
    } else if *no_tls13 {
        cfg.max_version = VERSION_TLS12
        if *no_tls12 {
            cfg.max_version = VERSION_TLS11
            if *no_tls11 {
                cfg.max_version = VERSION_TLS10
                if *no_tls1 {
                    log::fatalf("no supported versions enabled")
                }
            }
        }
    }
    if *advertise_alpn != "" {
        let mutable alpns = *advertise_alpn
        while alpns.length() > 0 {
            let alpn_len = alpns[0] as integer
            cfg.next_protos = cfg.next_protos.appending(alpns[1..<1 + alpn_len])
            alpns = alpns[alpn_len + 1..]
        }
    }
    if *reject_alpn {
        cfg.next_protos = ["unnegotiableprotocol"]
    }
    if *decline_alpn {
        cfg.next_protos = ([string])::with_length(0)
    }
    if *select_alpn != "" {
        cfg.next_protos = [*select_alpn]
    }
    if *host_name != "" {
        cfg.server_name = *host_name
    }
    if *keyfile != "" or *certfile != "" {
        let (mutable pair, err) = load_x509_key_pair(*certfile, *keyfile)
        if err != nil {
            log::fatalf("load key-file err: %s", err)
        }
        for id in *signing_prefs {
            pair.supported_signature_algorithms = pair.supported_signature_algorithms.appending(id as SignatureScheme)
        }
        pair.ocsp_staple = *ocsp_response
        cfg.get_certificate = function(chi: &ClientHelloInfo) -> (&Certificate, Error) {
            if *expected_peer_sig_alg != nil {
                if chi.signature_schemes.length() != (*expected_peer_sig_alg).length() {
                    return (nil, fmt::errorf("unexpected signature algorithms: got %s, want %v", chi.signature_schemes, *expected_peer_sig_alg))
                }
                for i in 0..<(*expected_peer_sig_alg).length() {
                    if chi.signature_schemes[i] != (*expected_peer_sig_alg)[i] as SignatureScheme {
                        return (nil, fmt::errorf("unexpected signature algorithms: got %s, want %v", chi.signature_schemes, *expected_peer_sig_alg))
                    }
                }
            }
            return (&pair, nil)
        }
        cfg.get_client_certificate = function(cri: &CertificateRequestInfo) -> (&Certificate, Error) {
            if *expected_peer_sig_alg != nil {
                if cri.signature_schemes.length() != (*expected_peer_sig_alg).length() {
                    return (nil, fmt::errorf("unexpected signature algorithms: got %s, want %v", cri.signature_schemes, *expected_peer_sig_alg))
                }
                for i in 0..<(*expected_peer_sig_alg).length() {
                    if cri.signature_schemes[i] != (*expected_peer_sig_alg)[i] as SignatureScheme {
                        return (nil, fmt::errorf("unexpected signature algorithms: got %s, want %v", cri.signature_schemes, *expected_peer_sig_alg))
                    }
                }
            }
            return (&pair, nil)
        }
    }
    if *trust_cert != "" {
        let mutable pool = x509::new_cert_pool()
        let (cert_file, mutable err) = os::read_file(*trust_cert)
        if err != nil {
            log::fatalf("load trust-cert err: %s", err)
        }
        let (block, _) = pem::decode(cert_file)
        let (cert, _re_0_1) = x509::parse_certificate(block.bytes)
        err = _re_0_1
        if err != nil {
            log::fatalf("parse trust-cert err: %s", err)
        }
        pool.add_cert(cert)
        cfg.root_c_as = pool
    }
    if *require_any_client_certificate {
        cfg.client_auth = REQUIRE_ANY_CLIENT_CERT
    }
    if *verify_peer {
        cfg.client_auth = VERIFY_CLIENT_CERT_IF_GIVEN
    }
    if *ech_config_list != nil {
        cfg.encrypted_client_hello_config_list = *ech_config_list
        cfg.min_version = VERSION_TLS13
    }
    if *curves != nil {
        for id in *curves {
            cfg.curve_preferences = cfg.curve_preferences.appending(id as CurveID)
        }
    }
    if *verify_prefs != nil {
        for id in *verify_prefs {
            testing_only_supported_signature_algorithms = testing_only_supported_signature_algorithms.appending(id as SignatureScheme)
        }
    }
    if *ech_server_config != nil {
        if (*ech_server_config).length() != (*ech_server_key).length() or (*ech_server_config).length() != (*ech_server_retry_config).length() {
            log::fatal("-ech-server-config, -ech-server-key, and -ech-is-retry-config mismatch")
        }
        for (i, c) in *ech_server_config {
            let (config_bytes, mutable err) = base64::std_encoding.decode_string(c)
            if err != nil {
                log::fatalf("parse ech-server-config err: %s", err)
            }
            let (priv_bytes, _re_1_1) = base64::std_encoding.decode_string((*ech_server_key)[i])
            err = _re_1_1
            if err != nil {
                log::fatalf("parse ech-server-key err: %s", err)
            }
            cfg.encrypted_client_hello_keys = cfg.encrypted_client_hello_keys.appending(EncryptedClientHelloKey { config: config_bytes, private_key: priv_bytes, send_as_retry: (*ech_server_retry_config)[i] == "1" })
        }
    }
    {
        let mutable i = 0
        while i < *resume_count + 1 {
            if i > 0 and *on_resume_ech_config_list != nil {
                cfg.encrypted_client_hello_config_list = *on_resume_ech_config_list
            }
            let (conn, mutable err) = net::dial("tcp", net::join_host_port("localhost", *port))
            if err != nil {
                log::fatalf("dial err: %s", err)
            }
            defer conn.close()
            let shim_id_bytes = ([byte])::with_length(8)
            byteorder::le_put_uint64(shim_id_bytes, *shim_id)
            {
                let (_, err) = conn.write(shim_id_bytes)
                if err != nil {
                    log::fatalf("failed to write shim id: %s", err)
                }
            }
            let mutable tls_conn: &Conn = nil
            if *server_inner {
                tls_conn = server(conn, cfg)
            } else {
                tls_conn = client(conn, cfg)
            }
            if i == 0 and *shim_writes_first {
                {
                    let (_, err) = tls_conn.write("hello" as [byte])
                    if err != nil {
                        log::fatalf("write err: %s", err)
                    }
                }
            }
            if *wait_for_debugger {
                pause_process()
            }
            loop {
                let mutable buf = ([byte])::with_length(500)
                let mutable n: integer = 0
                (n, err) = tls_conn.read(buf)
                if err != nil {
                    break
                }
                buf = buf[..<n]
                for i in 0..<buf.length() {
                    buf[i] ^= 0xff
                }
                {
                    (_, err) = tls_conn.write(buf)
                    if err != nil {
                        break
                    }
                }
            }
            if err != io::eof {
                orderly_shutdown(tls_conn)
                let (retry_err, ok) = try_as<&ECHRejectionError>(err)
                if not ok {
                    log::fatal(err)
                }
                if *expect_no_ech_retry_configs and retry_err.retry_config_list.length() > 0 {
                    log::fatalf("expected no ECH retry configs, got some")
                }
                if *expected_ech_retry_configs != "" {
                    let (expected_retry_configs, err) = base64::std_encoding.decode_string(*expected_ech_retry_configs)
                    if err != nil {
                        log::fatalf("failed to decode expected retry configs: %s", err)
                    }
                    if not bytes::equal(retry_err.retry_config_list, expected_retry_configs) {
                        log::fatalf("unexpected retry list returned: got %x, want %x", retry_err.retry_config_list, expected_retry_configs)
                    }
                }
                log::fatalf("conn error: %s", err)
            }
            let cs = tls_conn.connection_state()
            if cs.handshake_complete {
                if *expect_alpn != "" and cs.negotiated_protocol != *expect_alpn {
                    log::fatalf("unexpected protocol negotiated: want %q, got %q", *expect_alpn, cs.negotiated_protocol)
                }
                if *select_alpn != "" and cs.negotiated_protocol != *select_alpn {
                    log::fatalf("unexpected protocol negotiated: want %q, got %q", *select_alpn, cs.negotiated_protocol)
                }
                if *expect_version != 0 and cs.version != (*expect_version) as uint16 {
                    log::fatalf("expected ssl version %d, got %d", *expect_version, cs.version)
                }
                if *decline_alpn and cs.negotiated_protocol != "" {
                    log::fatal("unexpected ALPN protocol")
                }
                if *expect_ech_accepted and not cs.ech_accepted {
                    log::fatal("expected ECH to be accepted, but connection state shows it was not")
                } else if i == 0 and *on_initial_expect_ech_accepted and not cs.ech_accepted {
                    log::fatal("expected ECH to be accepted, but connection state shows it was not")
                } else if i > 0 and *on_resume_expect_ech_accepted and not cs.ech_accepted {
                    log::fatal("expected ECH to be accepted on resumption, but connection state shows it was not")
                } else if i == 0 and not (*expect_ech_accepted) and cs.ech_accepted {
                    log::fatal("did not expect ECH, but it was accepted")
                }
                if *expect_hrr and not cs.hello_retry_request {
                    log::fatal("expected HRR but did not do it")
                }
                if *expect_no_hrr and cs.hello_retry_request {
                    log::fatal("expected no HRR but did do it")
                }
                if *expect_session_miss and cs.did_resume {
                    log::fatal("unexpected session resumption")
                }
                if *expected_server_name != "" and cs.server_name != *expected_server_name {
                    log::fatalf("unexpected server name: got %q, want %q", cs.server_name, *expected_server_name)
                }
            }
            if *expected_curve != "" {
                let (expected_curve_id, err) = strconv::atoi(*expected_curve)
                if err != nil {
                    log::fatalf("failed to parse -expect-curve-id: %s", err)
                }
                if cs.curve_id != expected_curve_id as CurveID {
                    log::fatalf("unexpected curve id: want %d, got %d", expected_curve_id, tls_conn.curve_id)
                }
            }
            if *expected_sig_alg != "" and not cs.did_resume {
                let (expected_sig_alg_id, err) = strconv::atoi(*expected_sig_alg)
                if err != nil {
                    log::fatalf("failed to parse -expect-peer-signature-algorithm: %s", err)
                }
                if cs.testing_only_peer_signature_algorithm != expected_sig_alg_id as SignatureScheme {
                    log::fatalf("unexpected peer signature algorithm: want %s, got %s", expected_sig_alg_id as SignatureScheme, cs.testing_only_peer_signature_algorithm)
                }
            }
            i += 1
        }
    }
}

// If the test case produces an error, we don't want to immediately close the
// TCP connection after generating an alert. The runner side may try to write
// additional data to the connection before it reads the alert. If the conn
// has already been torn down, then these writes will produce an unexpected
// broken pipe err and fail the test.
function orderly_shutdown(mutable tls_conn: &Conn) {
    tls_conn.flush()
    let net_conn = tls_conn.net_conn()
    let mutable tcp_conn = assert_as<&net::TCPConn>(net_conn)
    tcp_conn.close_write()
    let buf = ([byte])::with_length(MAX_PLAINTEXT)
    loop {
        let (n, err) = tcp_conn.read(buf)
        if n == 0 or err != nil {
            break
        }
    }
    tcp_conn.close_read()
}

export function test_bogo_suite(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping in short mode")
    }
    if testenv::builder() != "" and runtime::GOOS == "windows" {
        t.skip("#66913: windows network connections are flakey on builders")
    }
    {
        let (c, probe_err) = net::dial("tcp", "[::1]:1")
        if c != nil {
            c.close()
        }
        if probe_err != nil and errors::is_(probe_err, os::err_permission) {
            t.skip("skipping: IPv6 loopback connections are blocked by the environment")
        }
    }
    skip_fips(t)
    let (go_tool, mutable go_err) = exec::look_path("go")
    if go_err != nil or go_tool == "" {
        t.skip("skipping: building the BoringSSL test runner requires a Go toolchain")
    }
    {
        let (_, err) = os::stat("bogo_config.json")
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable bogo_dir: string = ""
    if *bogo_local_dir != "" {
        ensure_local_bogo(t, *bogo_local_dir)
        bogo_dir = *bogo_local_dir
    } else {
        bogo_dir = cryptotest::fetch_module(t, "boringssl.googlesource.com/boringssl.git", BORINGSSL_MOD_VER)
    }
    let (cwd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    let results_file = filepath::join(t.temp_dir(), "results.json")
    let mutable args = [
        "test", ".", fmt::sprintf("-shim-config=%s", filepath::join(cwd, "bogo_config.json")),
        fmt::sprintf("-shim-path=%s", testenv::executable(t)), "-shim-extra-flags=-bogo-mode",
        "-allow-unimplemented", "-loose-errors", fmt::sprintf("-json-output=%s", results_file)
    ]
    if *bogo_filter != "" {
        args = args.appending(fmt::sprintf("-test=%s", *bogo_filter))
    }
    let mutable cmd = testenv::command(t, go_tool, args...)
    cmd.dir = filepath::join(bogo_dir, "ssl/test/runner")
    let (out, _re_2_1) = cmd.combined_output()
    err = _re_2_1
    let (results_json, json_err) = os::read_file(results_file)
    if json_err != nil {
        if err != nil {
            t.fatalf("bogo failed: %s\n%s", err, out)
        }
        t.fatalf("failed to read results JSON file: %s", json_err)
    }
    let mutable results = BogoResults {}
    {
        let err = json::unmarshal(results_json, &results)
        if err != nil {
            t.fatalf("failed to parse results JSON: %s", err)
        }
    }
    if *bogo_report != "" {
        {
            let err = generate_report(results, *bogo_report)
            if err != nil {
                t.fatalf("failed to generate report: %v", err)
            }
        }
    }
    let assert_results: {string: string} = {
        "CurveTest-Client-X25519MLKEM768-TLS13": "PASS",
        "CurveTest-Server-X25519MLKEM768-TLS13": "PASS",
        "CurveTest-Client-MLKEM1024-TLS13": "PASS",
        "CurveTest-Server-MLKEM1024-TLS13": "PASS",
        "ClientAuth-Enforced": "PASS",
        "ServerAuth-Enforced": "PASS",
        "ClientAuth-Enforced-TLS13": "PASS",
        "ServerAuth-Enforced-TLS13": "PASS",
        "VerifyPreferences-Advertised": "PASS",
        "VerifyPreferences-Enforced": "PASS",
        "Client-TLS12-NoSign-RSA_PKCS1_MD5_SHA1": "PASS",
        "Server-TLS12-NoSign-RSA_PKCS1_MD5_SHA1": "PASS",
        "Client-TLS13-NoSign-RSA_PKCS1_MD5_SHA1": "PASS",
        "Server-TLS13-NoSign-RSA_PKCS1_MD5_SHA1": "PASS",
    }
    for (name, result) in results.tests {
        t.run(name, function(mutable t: &testing::T) {
            if result.actual == "FAIL" and result.is_unexpected {
                t.fail()
            }
            if result.error != "" {
                t.log(result.error)
            }
            {
                let (exp, ok) = assert_results[name]
                if ok and exp != result.actual {
                    t.errorf("unexpected result: got %s, want %s", result.actual, exp)
                }
            }
            assert_results.remove(name)
            if result.actual == "SKIP" {
                t.skip_now()
            }
        })
    }
    if *bogo_filter == "" {
        for (name, expected_result) in assert_results {
            t.run(name, function(mutable t: &testing::T) {
                t.fatalf("expected test to run with result %s, but it was not present in the test results", expected_result)
            })
        }
    }
}

// ensure_local_bogo fetches BoringSSL to localBogoDir at the correct revision
// (from boringsslModVer) if localBogoDir doesn't already exist.
// If localBogoDir does exist, ensureLocalBogo fails the test if it isn't
// a directory.
function ensure_local_bogo(mutable t: &testing::T, local_bogo_dir: string) {
    t.helper()
    {
        let (stat, err) = os::stat(local_bogo_dir)
        if err == nil {
            if not stat.is_dir() {
                t.fatalf("local bogo dir (%q) exists but is not a directory", local_bogo_dir)
            }
            t.logf("using local bogo checkout from %q", local_bogo_dir)
            return
        } else if not errors::is_(err, os::err_not_exist) {
            t.fatalf("failed to stat local bogo dir (%q): %v", local_bogo_dir, err)
        }
    }
    testenv::must_have_exec_path(t, "git")
    let idx = strings::last_index(BORINGSSL_MOD_VER, "-")
    if idx == -1 or idx == BORINGSSL_MOD_VER.length() - 1 {
        t.fatalf("invalid boringsslModVer format: %q", BORINGSSL_MOD_VER)
    }
    let commit_sha = BORINGSSL_MOD_VER[idx + 1..]
    t.logf("cloning boringssl@%s to %q", commit_sha, local_bogo_dir)
    let mutable clone_cmd = testenv::command(t, "git", "clone", "--no-checkout", "https://boringssl.googlesource.com/boringssl", local_bogo_dir)
    {
        let err = clone_cmd.run()
        if err != nil {
            t.fatalf("git clone failed: %v", err)
        }
    }
    let mutable checkout_cmd = testenv::command(t, "git", "checkout", commit_sha)
    checkout_cmd.dir = local_bogo_dir
    {
        let err = checkout_cmd.run()
        if err != nil {
            t.fatalf("git checkout failed: %v", err)
        }
    }
    t.logf("using fresh local bogo checkout from %q", local_bogo_dir)
}

function generate_report(results: BogoResults, out_path: string) -> Error {
    let data = ReportData { results: results, timestamp: time::unix(results.seconds_since_epoch as int64, 0).format("2006-01-02 15:04:05"), revision: BORINGSSL_MOD_VER }
    let mutable tmpl = template::must(template::new("report").parse(REPORT_TEMPLATE))
    let (mutable file, err) = os::create(out_path)
    if err != nil {
        return err
    }
    defer file.close()
    return tmpl.execute(file, data)
}

// BogoResults is a copy of boringssl.googlesource.com/boringssl/testresults.Results
struct BogoResults {
    export version: integer `json:"version"`,
    export interrupted: boolean `json:"interrupted"`,
    export path_delimiter: string `json:"path_delimiter"`,
    export seconds_since_epoch: float `json:"seconds_since_epoch"`,
    export num_failures_by_type: {string: integer} `json:"num_failures_by_type"`,
    export tests: {string: struct { export actual: string `json:"actual"`, export expected: string `json:"expected"`, export is_unexpected: boolean `json:"is_unexpected"`, export error: string `json:"error,omitempty"` }} `json:"tests"`,
}

struct ReportData {
    export results: BogoResults,
    export skip_reasons: {string: string},
    export timestamp: string,
    export revision: string,
}

const REPORT_TEMPLATE = "\n<!DOCTYPE html>\n<html>\n<head>\n    <title>BoGo Results Report</title>\n    <style>\n        body { font-family: monospace; margin: 20px; }\n        .summary { background: #f5f5f5; padding: 10px; margin-bottom: 20px; }\n        .controls { margin-bottom: 10px; }\n        .controls input, select { margin-right: 10px; }\n        table { width: 100%; border-collapse: collapse; table-layout: fixed; }\n        th, td { border: 1px solid #ddd; padding: 8px; text-align: left; vertical-align: top; }\n        th { background-color: #f2f2f2; cursor: pointer; }\n        .name-col { width: 30%; }\n        .status-col { width: 8%; }\n        .actual-col { width: 8%; }\n        .expected-col { width: 8%; }\n        .error-col { width: 26%; }\n        .PASS { background-color: #d4edda; }\n        .FAIL { background-color: #f8d7da; }\n        .SKIP { background-color: #fff3cd; }\n        .error {\n            font-family: monospace;\n            font-size: 0.9em;\n            color: #721c24;\n            white-space: pre-wrap;\n            word-break: break-word;\n        }\n    </style>\n</head>\n<body>\n<h1>BoGo Results Report</h1>\n\n<div class=\"summary\">\n    <strong>Generated:</strong> {{.Timestamp}} | <strong>BoGo Revision:</strong> {{.Revision}}<br>\n    {{range $status, $count := .Results.NumFailuresByType}}\n    <strong>{{$status}}:</strong> {{$count}} |\n    {{end}}\n</div>\n\n<div class=\"controls\">\n    <input type=\"text\" id=\"search\" placeholder=\"Search tests...\" onkeyup=\"filterTests()\">\n    <select id=\"statusFilter\" onchange=\"filterTests()\">\n        <option value=\"\">All</option>\n        <option value=\"FAIL\">Failed</option>\n        <option value=\"PASS\">Passed</option>\n        <option value=\"SKIP\">Skipped</option>\n    </select>\n</div>\n\n<table id=\"resultsTable\">\n    <thead>\n    <tr>\n        <th class=\"name-col\" onclick=\"sortBy('name')\">Test Name</th>\n        <th class=\"status-col\" onclick=\"sortBy('status')\">Status</th>\n        <th class=\"actual-col\" onclick=\"sortBy('actual')\">Actual</th>\n        <th class=\"expected-col\" onclick=\"sortBy('expected')\">Expected</th>\n        <th class=\"error-col\">Error</th>\n    </tr>\n    </thead>\n    <tbody>\n    {{range $name, $test := .Results.Tests}}\n    <tr class=\"{{$test.Actual}}\" data-name=\"{{$name}}\" data-status=\"{{$test.Actual}}\">\n        <td>{{$name}}</td>\n        <td>{{$test.Actual}}</td>\n        <td>{{$test.Actual}}</td>\n        <td>{{$test.Expected}}</td>\n        <td class=\"error\">{{$test.Error}}</td>\n    </tr>\n    {{end}}\n    </tbody>\n</table>\n\n<script>\n    function filterTests() {\n        const search = document.getElementById('search').value.toLowerCase();\n        const status = document.getElementById('statusFilter').value;\n        const rows = document.querySelectorAll('#resultsTable tbody tr');\n\n        rows.forEach(row => {\n            const name = row.dataset.name.toLowerCase();\n            const rowStatus = row.dataset.status;\n            const matchesSearch = name.includes(search);\n            const matchesStatus = !status || rowStatus === status;\n\n            row.style.display = matchesSearch && matchesStatus ? '' : 'none';\n        });\n    }\n\n    function sortBy(column) {\n        const tbody = document.querySelector('#resultsTable tbody');\n        const rows = Array.from(tbody.querySelectorAll('tr'));\n\n        rows.sort((a, b) => {\n            if (column === 'status') {\n                const statusOrder = {'FAIL': 0, 'PASS': 1, 'SKIP': 2};\n                const aStatus = a.dataset.status;\n                const bStatus = b.dataset.status;\n                if (aStatus !== bStatus) {\n                    return statusOrder[aStatus] - statusOrder[bStatus];\n                }\n                return a.dataset.name.localeCompare(b.dataset.name);\n            } else {\n                return a.dataset.name.localeCompare(b.dataset.name);\n            }\n        });\n\n        rows.forEach(row => tbody.appendChild(row));\n        filterTests();\n    }\n\n    sortBy(\"status\");\n</script>\n</body>\n</html>\n"
