// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module google

import context
import net.http
import net.http.httptest
import os
import strings
import testing
import "cloud.google.com/go/compute/metadata"

let sa_jsonjwt = ((
    "{\n" +
    "  \"type\": \"service_account\",\n" +
    "  \"project_id\": \"fake_project\",\n" +
    "  \"private_key_id\": \"268f54e43a1af97cfc71731688434f45aca15c8b\",\n" +
    "  \"private_key\": \"super secret key\",\n" +
    "  \"client_email\": \"gopher@developer.gserviceaccount.com\",\n" +
    "  \"client_id\": \"gopher.apps.googleusercontent.com\",\n" +
    "  \"auth_uri\": \"https://accounts.google.com/o/oauth2/auth\",\n" +
    "  \"token_uri\": \"https://oauth2.googleapis.com/token\",\n" +
    "  \"auth_provider_x509_cert_url\": \"https://www.googleapis.com/oauth2/v1/certs\",\n" +
    "  \"client_x509_cert_url\": \"https://www.googleapis.com/robot/v1/metadata/x509/gopher%40fake_project.iam.gserviceaccount.com\"\n" +
    "}") as [byte])

let sa_jsonjwt_universe_domain = ((
    "{\n" +
    "  \"type\": \"service_account\",\n" +
    "  \"project_id\": \"fake_project\",\n" +
    "  \"universe_domain\": \"example.com\",\n" +
    "  \"private_key_id\": \"268f54e43a1af97cfc71731688434f45aca15c8b\",\n" +
    "  \"private_key\": \"super secret key\",\n" +
    "  \"client_email\": \"gopher@developer.gserviceaccount.com\",\n" +
    "  \"client_id\": \"gopher.apps.googleusercontent.com\",\n" +
    "  \"auth_uri\": \"https://accounts.google.com/o/oauth2/auth\",\n" +
    "  \"token_uri\": \"https://oauth2.googleapis.com/token\",\n" +
    "  \"auth_provider_x509_cert_url\": \"https://www.googleapis.com/oauth2/v1/certs\",\n" +
    "  \"client_x509_cert_url\": \"https://www.googleapis.com/robot/v1/metadata/x509/gopher%40fake_project.iam.gserviceaccount.com\"\n" +
    "}") as [byte])

let user_json = ("{\n  \"client_id\": \"abc123.apps.googleusercontent.com\",\n  \"client_secret\": \"shh\",\n  \"refresh_token\": \"refreshing\",\n  \"type\": \"authorized_user\",\n  \"quota_project_id\": \"fake_project2\"\n}" as [byte])

let user_json_universe_domain = ("{\n  \"client_id\": \"abc123.apps.googleusercontent.com\",\n  \"client_secret\": \"shh\",\n  \"refresh_token\": \"refreshing\",\n  \"type\": \"authorized_user\",\n  \"quota_project_id\": \"fake_project2\",\n  \"universe_domain\": \"example.com\"\n}" as [byte])

let mutable universe_domain = "example.com"

let universe_domain2 = "apis-tpclp.goog"

export function test_credentials_from_json_with_params_sa(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope } }
    let (creds, err) = credentials_from_json_with_params(ctx, sa_jsonjwt, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "fake_project"
        if creds.project_id != want {
            t.fatalf("got %q, want %q", creds.project_id, want)
        }
    }
    {
        let want_1 = "googleapis.com"
        if creds.universe_domain() != want_1 {
            t.fatalf("got %q, want %q", creds.universe_domain(), want_1)
        }
    }
    {
        let want_2 = "googleapis.com"
        if creds.universe_domain() != want_2 {
            t.fatalf("got %q, want %q", creds.universe_domain(), want_2)
        }
    }
}

export function test_credentials_from_json_with_params_sa_params_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope }, universe_domain: universe_domain2 }
    let (creds, err) = credentials_from_json_with_params(ctx, sa_jsonjwt, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "fake_project"
        if creds.project_id != want {
            t.fatalf("got %q, want %q", creds.project_id, want)
        }
    }
    if creds.universe_domain() != universe_domain2 {
        t.fatalf("got %q, want %q", creds.universe_domain(), universe_domain2)
    }
    if creds.universe_domain() != universe_domain2 {
        t.fatalf("got %q, want %q", creds.universe_domain(), universe_domain2)
    }
}

export function test_credentials_from_json_with_params_sa_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope } }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, sa_jsonjwt_universe_domain, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "fake_project"
        if creds.project_id != want {
            t.fatalf("got %q, want %q", creds.project_id, want)
        }
    }
    if creds.universe_domain() != universe_domain {
        t.fatalf("got %q, want %q", creds.universe_domain(), universe_domain)
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    if got != universe_domain {
        t.fatalf("got %q, want %q", got, universe_domain)
    }
}

export function test_credentials_from_json_with_params_sa_universe_domain_params_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope }, universe_domain: universe_domain2 }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, sa_jsonjwt_universe_domain, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "fake_project"
        if creds.project_id != want {
            t.fatalf("got %q, want %q", creds.project_id, want)
        }
    }
    if creds.universe_domain() != universe_domain2 {
        t.fatalf("got %q, want %q", creds.universe_domain(), universe_domain2)
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    if got != universe_domain2 {
        t.fatalf("got %q, want %q", got, universe_domain2)
    }
}

export function test_credentials_from_json_with_params_user(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope } }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, user_json, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "googleapis.com"
        if creds.universe_domain() != want {
            t.fatalf("got %q, want %q", creds.universe_domain(), want)
        }
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    {
        let want_1 = "googleapis.com"
        if got != want_1 {
            t.fatalf("got %q, want %q", got, want_1)
        }
    }
}

export function test_credentials_from_json_with_params_user_params_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope }, universe_domain: universe_domain2 }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, user_json, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "googleapis.com"
        if creds.universe_domain() != want {
            t.fatalf("got %q, want %q", creds.universe_domain(), want)
        }
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    {
        let want_1 = "googleapis.com"
        if got != want_1 {
            t.fatalf("got %q, want %q", got, want_1)
        }
    }
}

export function test_credentials_from_json_with_params_user_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope } }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, user_json_universe_domain, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "googleapis.com"
        if creds.universe_domain() != want {
            t.fatalf("got %q, want %q", creds.universe_domain(), want)
        }
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    {
        let want_1 = "googleapis.com"
        if got != want_1 {
            t.fatalf("got %q, want %q", got, want_1)
        }
    }
}

export function test_credentials_from_json_with_params_user_universe_domain_params_universe_domain(t: &testing::T) {
    let ctx = context::background()
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope }, universe_domain: universe_domain2 }
    let (creds, mutable err) = credentials_from_json_with_params(ctx, user_json_universe_domain, params)
    if err != nil {
        t.fatal(err)
    }
    {
        let want = "googleapis.com"
        if creds.universe_domain() != want {
            t.fatalf("got %q, want %q", creds.universe_domain(), want)
        }
    }
    let (got, _tmp) = creds.get_universe_domain()
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    {
        let want_1 = "googleapis.com"
        if got != want_1 {
            t.fatalf("got %q, want %q", got, want_1)
        }
    }
}

export function test_compute_universe_domain(t: &testing::T) {
    let universe_domain_path = "/computeMetadata/v1/universe/universe-domain"
    let universe_domain_response_body = "example.com"
    let mutable requests: integer = 0
    let s = httptest::new_server((function(w: http::ResponseWriter, r: &http::Request) {
        requests += 1
        if r.url.path != universe_domain_path {
            t.errorf("bad path, got %s, want %s", r.url.path, universe_domain_path)
        }
        if requests > 1 {
            t.errorf("too many requests, got %d, want 1", requests)
        }
        w.write((universe_domain_response_body as [byte]))
    } as http::HandlerFunc))
    defer s.close()
    t.setenv("GCE_METADATA_HOST", strings::trim_prefix(s.url, "http://"))
    let scope = "https://www.googleapis.com/auth/cloud-platform"
    let params = CredentialsParams { scopes: ([string]) { scope } }
    let universe_domain_provider = function() -> (string, Error) {
        let (universe_domain_1, err) = metadata::get("universe/universe-domain")
        if err != nil {
            return ("", err)
        }
        return (universe_domain_1, nil)
    }
    let creds = &Credentials { project_id: "fake_project", token_source: compute_token_source_1("", params.early_token_refresh, params.scopes...), universe_domain_provider: universe_domain_provider, universe_domain_field: params.universe_domain }
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
        let (got, err_1) = creds.get_universe_domain()
        if err_1 != nil {
            t.error(err_1)
        }
        {
            let want = universe_domain_response_body
            if got != want {
                t.errorf("got %q, want %q", got, want)
            }
        }
        c.send(true)
    }() }
    let (got_1, err_2) = creds.get_universe_domain()
    c.receive()
    if err_2 != nil {
        t.error(err_2)
    }
    {
        let want_1 = universe_domain_response_body
        if got_1 != want_1 {
            t.errorf("got %q, want %q", got_1, want_1)
        }
    }
}

export function test_credentials_from_json_with_type(t: &testing::T) {
    let ctx = context::background()
    let (sa, mutable err) = os::read_file("testdata/sa.json")
    if err != nil {
        t.fatal(err)
    }
    let (user, _tmp) = os::read_file("testdata/user.json")
    err = _tmp
    if err != nil {
        t.fatal(err)
    }
    let (gdch, _tmp_1) = os::read_file("testdata/gdch.json")
    err = _tmp_1
    if err != nil {
        t.fatal(err)
    }
    let tests = ([struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string }]) { struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "ServiceAccount Success", cred_type: SERVICE_ACCOUNT, json: sa, want_err: false }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "User Success", cred_type: AUTHORIZED_USER, json: user, want_err: false }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "GDCH Success", cred_type: GDCH_SERVICE_ACCOUNT, json: gdch, want_err: false }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "ServiceAccount Mismatch", cred_type: SERVICE_ACCOUNT, json: user, want_err: true, want_err_msg: "google: expected credential type \"service_account\", found \"authorized_user\"" }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "User Mismatch", cred_type: AUTHORIZED_USER, json: sa, want_err: true, want_err_msg: "google: expected credential type \"authorized_user\", found \"service_account\"" }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "Malformed JSON", cred_type: SERVICE_ACCOUNT, json: ("{\"type\": \"service_account\",}" as [byte]), want_err: true, want_err_msg: "invalid character" }, struct { name: string, cred_type: CredentialsType, json: [byte], want_err: boolean, want_err_msg: string } { name: "Missing Type Field", cred_type: SERVICE_ACCOUNT, json: ("{\"project_id\": \"my-proj\"}" as [byte]), want_err: true, want_err_msg: "google: expected credential type \"service_account\", found \"\"" } }
    for tt in tests {
        t.run(tt.name, function(t_1: &testing::T) {
            let (_, err_1) = credentials_from_json_with_type(ctx, tt.json, tt.cred_type)
            if (err_1 != nil) != tt.want_err {
                t_1.fatalf("CredentialsFromJSONWithType() error = %v, wantErr %v", err_1, tt.want_err)
            }
            if tt.want_err {
                if not strings::contains(err_1.error(), tt.want_err_msg) {
                    t_1.errorf("CredentialsFromJSONWithType() error = %q, want error containing %q", err_1.error(), tt.want_err_msg)
                }
                return
            }
        })
    }
}
