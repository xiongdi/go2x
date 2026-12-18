// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module externalaccount

import context
import encoding.json
import errors
import fmt
import net.http
import net.http.httptest
import net.url as neturl
import reflect
import strings
import testing
import time

let default_time = time::date(2011, 9, 9, 23, 36, 0, 0, time::utc)

let second_default_time = time::date(2020, 8, 11, 6, 55, 22, 0, time::utc)

type ValidateHeaders = (r: &http::Request) -> unit

function set_time(test_time: time::Time) -> () -> time::Time {
    return function() -> time::Time {
        return test_time
    }
}

function set_environment(env: {string: string}) -> (string) -> string {
    return function(key: string) -> string {
        return env[key]
    }
}

let default_request_signer = &AwsRequestSigner { region_name: "us-east-1", aws_security_credentials: &AwsSecurityCredentials { access_key_id: "AKIDEXAMPLE", secret_access_key: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY" } }

const ACCESS_KEY_ID = "ASIARD4OQDT6A77FR3CL"
const SECRET_ACCESS_KEY = "Y8AfSaucF37G4Pp" + "vfguKZ3/l7Id4uocLXxX0+VTx"
const SECURITY_TOKEN = "IQoJb3JpZ2luX2VjEIz//////////wEaCXVzLWVhc3QtMiJGMEQCIH7MHX/Oy/OB8OlLQa9GrqU1B914+iMikqWQW7vPCKlgAiA/Lsv8Jcafn14owfxXn95FURZNKaaphj0ykpmS+Ki+CSq0AwhlEAAaDDA3NzA3MTM5MTk5NiIMx9sAeP1ovlMTMKLjKpEDwuJQg41/QUKx0laTZYjPlQvjwSqS3OB9P1KAXPWSLkliVMMqaHqelvMF/WO/glv3KwuTfQsavRNs3v5pcSEm4SPO3l7mCs7KrQUHwGP0neZhIKxEXy+Ls//1C/Bqt53NL+LSbaGv6RPHaX82laz2qElphg95aVLdYgIFY6JWV5fzyjgnhz0DQmy62/Vi8pNcM2/VnxeCQ8CC8dRDSt52ry2v+nc77vstuI9xV5k8mPtnaPoJDRANh0bjwY5Sdwkbp+mGRUJBAQRlNgHUJusefXQgVKBCiyJY4w3Csd8Bgj9IyDV+Azuy1jQqfFZWgP68LSz5bURyIjlWDQunO82stZ0BgplKKAa/KJHBPCp8Qi6i99uy7qh76FQAqgVTsnDuU6fGpHDcsDSGoCls2HgZjZFPeOj8mmRhFk1Xqvkbjuz8V1cJk54d3gIJvQt8gD2D6yJQZecnuGWd5K2e2HohvCc8Fc9kBl1300nUJPV+k4tr/A5R/0QfEKOZL1/k5lf1g9CREnrM8LVkGxCgdYMxLQow1uTL+QU67AHRRSp5PhhGX4Rek+01vdYSnJCMaPhSEgcLqDlQkhk6MPsyT91QMXcWmyO+cAZwUPwnRamFepuP4K8k2KVXs/LIJHLELwAZ0ekyaS7CptgOqS7uaSTFG3U+vzFZLEnGvWQ7y9IPNQZ+Dffgh4p3vF4J68y9049sI6Sr5d5wbKkcbm8hdCDHZcv4lnqohquPirLiFQ3q7B17V9krMPu3mz1cg4Ekgcrn/E09NTsxAqD8NcZ7C7ECom9r+X3zkDOxaajW6hu3Az8hGlyylDaMiFfRbBJpTIlxp7jfa7CxikNgNtEKLH9iCzvuSg2vhA=="

let request_signer_with_token = &AwsRequestSigner { region_name: "us-east-2", aws_security_credentials: &AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY, session_token: SECURITY_TOKEN } }

function set_default_time(req: &http::Request) {
    req.header.add("date", "Mon, 09 Sep 2011 23:36:00 GMT")
}

function test_request_signer(t: &testing::T, rs: &AwsRequestSigner, input: &http::Request, expected_output: &http::Request) {
    t.helper()
    let err = rs.sign_request(input)
    if err != nil {
        t.errorf("unexpected error: %q", err.error())
    }
    {
        let (got, want) = (input.url.string(), expected_output.url.string())
        if not reflect::deep_equal(got, want) {
            t.errorf("url = %q, want %q", got, want)
        }
    }
    {
        let (got_1, want_1) = (input.method, expected_output.method)
        if not reflect::deep_equal(got_1, want_1) {
            t.errorf("method = %q, want %q", got_1, want_1)
        }
    }
    for (header, _) in expected_output.header {
        {
            let (got_2, want_2) = (input.header[header], expected_output.header[header])
            if not reflect::deep_equal(got_2, want_2) {
                t.errorf("header[%q] = %q, want %q", header, got_2, want_2)
            }
        }
    }
}

export function test_aw_sv4_signature_get_request(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=b27ccfbfa7df52a200ff74193ca6e32d4b48b8856fab7ebf1c595d0670a7e470" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_relative_path(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/foo/bar/../..", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/foo/bar/../..", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=b27ccfbfa7df52a200ff74193ca6e32d4b48b8856fab7ebf1c595d0670a7e470" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_dot_path(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/./", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/./", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=b27ccfbfa7df52a200ff74193ca6e32d4b48b8856fab7ebf1c595d0670a7e470" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_pointless_dot_path(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/./foo", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/./foo", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=910e4d6c9abafaf87898e1eb4c929135782ea25bb0279703146455745391e63a" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_utf8_path(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/%E1%88%B4", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/%E1%88%B4", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=8d6634c189aa8c75c2e51e106b6b5121bed103fdb351f7d7d4381c738823af74" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_duplicate_query(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/?foo=Zoo&foo=aha", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/?foo=Zoo&foo=aha", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=be7148d34ebccdc6423b19085378aa0bee970bdc61d144bd1a8c48c33079ab09" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_misordered_query(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/?foo=b&foo=a", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/?foo=b&foo=a", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=feb926e49e382bec75c9d7dcb2a1b6dc8aa50ca43c25d2bc51143768c0875acc" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_utf8_query(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://host.foo.com/?ሴ=bar", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("GET", "https://host.foo.com/?ሴ=bar", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=6fb359e9a05394cc7074e0feb42573a2601abc0c869a953e8c5c12e4e01f1a8c" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_post_request(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://host.foo.com/", nil)
    set_default_time(input)
    input.header.add("ZOO", "zoobar")
    let (mutable output, _) = http::new_request("POST", "https://host.foo.com/", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host;zoo, Signature=b7a95a52518abbca0964a999a880429ab734f35ebbf1235bd79a5de87756dc4a" }, "Zoo": ([string]) { "zoobar" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_post_request_with_capitalized_header_value(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://host.foo.com/", nil)
    set_default_time(input)
    input.header.add("zoo", "ZOOBAR")
    let (mutable output, _) = http::new_request("POST", "https://host.foo.com/", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host;zoo, Signature=273313af9d0c265c531e11db70bbd653f3ba074c1009239e8559d3987039cad7" }, "Zoo": ([string]) { "ZOOBAR" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_post_request_phfft(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://host.foo.com/", nil)
    set_default_time(input)
    input.header.add("p", "phfft")
    let (mutable output, _) = http::new_request("POST", "https://host.foo.com/", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host;p, Signature=debf546796015d6f6ded8626f5ce98597c33b47b9164cf6b17b4642036fcb592" }, "P": ([string]) { "phfft" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_post_request_with_body(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://host.foo.com/", strings::new_reader("foo=bar"))
    set_default_time(input)
    input.header.add("Content-Type", "application/x-www-form-urlencoded")
    let (mutable output, _) = http::new_request("POST", "https://host.foo.com/", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Content-Type": ([string]) { "application/x-www-form-urlencoded" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=content-type;date;host, Signature=5a15b22cf462f047318703b92e6f4f38884e4a7ab7b1d6426ca46a8bd1c26cbc" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_post_request_with_query_string(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://host.foo.com/?foo=bar", nil)
    set_default_time(input)
    let (mutable output, _) = http::new_request("POST", "https://host.foo.com/?foo=bar", nil)
    output.header = http::Header { "Host": ([string]) { "host.foo.com" }, "Date": ([string]) { "Mon, 09 Sep 2011 23:36:00 GMT" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20110909/us-east-1/host/aws4_request, SignedHeaders=date;host, Signature=b6e3b79003ce0743a491606ba1035a804593b0efb1e20a11cba83f8c25a57a92" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    test_request_signer(t, default_request_signer, input, output)
}

export function test_aw_sv4_signature_get_request_with_security_token(t: &testing::T) {
    let (input, _) = http::new_request("GET", "https://ec2.us-east-2.amazonaws.com?Action=DescribeRegions&Version=2013-10-15", nil)
    let (mutable output, _) = http::new_request("GET", "https://ec2.us-east-2.amazonaws.com?Action=DescribeRegions&Version=2013-10-15", nil)
    output.header = http::Header { "Host": ([string]) { "ec2.us-east-2.amazonaws.com" }, "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=" + ACCESS_KEY_ID + "/20200811/us-east-2/ec2/aws4_request, SignedHeaders=host;x-amz-date;x-amz-security-token, Signature=631ea80cddfaa545fdadb120dc92c9f18166e38a5c47b50fab9fce476e022855" }, "X-Amz-Date": ([string]) { "20200811T065522Z" }, "X-Amz-Security-Token": ([string]) { SECURITY_TOKEN } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(second_default_time)
    test_request_signer(t, request_signer_with_token, input, output)
}

export function test_aw_sv4_signature_post_request_with_security_token(t: &testing::T) {
    let (input, _) = http::new_request("POST", "https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", nil)
    let (mutable output, _) = http::new_request("POST", "https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", nil)
    output.header = http::Header { "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=" + ACCESS_KEY_ID + "/20200811/us-east-2/sts/aws4_request, SignedHeaders=host;x-amz-date;x-amz-security-token, Signature=73452984e4a880ffdc5c392355733ec3f5ba310d5e0609a89244440cadfe7a7a" }, "Host": ([string]) { "sts.us-east-2.amazonaws.com" }, "X-Amz-Date": ([string]) { "20200811T065522Z" }, "X-Amz-Security-Token": ([string]) { SECURITY_TOKEN } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(second_default_time)
    test_request_signer(t, request_signer_with_token, input, output)
}

export function test_aw_sv4_signature_post_request_with_security_token_and_additional_headers(t: &testing::T) {
    let request_params = "{\"KeySchema\":[{\"KeyType\":\"HASH\",\"AttributeName\":\"Id\"}],\"TableName\":\"TestTable\",\"AttributeDefinitions\":[{\"AttributeName\":\"Id\",\"AttributeType\":\"S\"}],\"ProvisionedThroughput\":{\"WriteCapacityUnits\":5,\"ReadCapacityUnits\":5}}"
    let (input, _) = http::new_request("POST", "https://dynamodb.us-east-2.amazonaws.com/", strings::new_reader(request_params))
    input.header.add("Content-Type", "application/x-amz-json-1.0")
    input.header.add("x-amz-target", "DynamoDB_20120810.CreateTable")
    let (mutable output, _) = http::new_request("POST", "https://dynamodb.us-east-2.amazonaws.com/", strings::new_reader(request_params))
    output.header = http::Header { "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=" + ACCESS_KEY_ID + "/20200811/us-east-2/dynamodb/aws4_request, SignedHeaders=content-type;host;x-amz-date;x-amz-security-token;x-amz-target, Signature=fdaa5b9cc9c86b80fe61eaf504141c0b3523780349120f2bd8145448456e0385" }, "Host": ([string]) { "dynamodb.us-east-2.amazonaws.com" }, "X-Amz-Date": ([string]) { "20200811T065522Z" }, "Content-Type": ([string]) { "application/x-amz-json-1.0" }, "X-Amz-Target": ([string]) { "DynamoDB_20120810.CreateTable" }, "X-Amz-Security-Token": ([string]) { SECURITY_TOKEN } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(second_default_time)
    test_request_signer(t, request_signer_with_token, input, output)
}

export function test_aw_sv4_signature_post_request_with_amz_date_but_no_security_token(t: &testing::T) {
    let request_signer = &AwsRequestSigner { region_name: "us-east-2", aws_security_credentials: &AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY } }
    let (input, _) = http::new_request("POST", "https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", nil)
    let (mutable output, _) = http::new_request("POST", "https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", nil)
    output.header = http::Header { "Authorization": ([string]) { "AWS4-HMAC-SHA256 Credential=" + ACCESS_KEY_ID + "/20200811/us-east-2/sts/aws4_request, SignedHeaders=host;x-amz-date, Signature=d095ba304919cd0d5570ba8a3787884ee78b860f268ed040ba23831d55536d56" }, "Host": ([string]) { "sts.us-east-2.amazonaws.com" }, "X-Amz-Date": ([string]) { "20200811T065522Z" } }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(second_default_time)
    test_request_signer(t, request_signer, input, output)
}

struct TestAwsServer {
    url: string,
    security_credential_url: string,
    region_url: string,
    regional_cred_verification_url: string,
    imdsv2_session_token_url: string,
    export credentials: {string: string} `json:"Credentials" xml:"Credentials,xdefault"`,
    export write_rolename: (http::ResponseWriter, &http::Request) -> unit `json:"WriteRolename" xml:"WriteRolename,xdefault"`,
    export write_security_credentials: (http::ResponseWriter, &http::Request) -> unit `json:"WriteSecurityCredentials" xml:"WriteSecurityCredentials,xdefault"`,
    export write_region: (http::ResponseWriter, &http::Request) -> unit `json:"WriteRegion" xml:"WriteRegion,xdefault"`,
    export write_imd_sv2_session_token: (http::ResponseWriter, &http::Request) -> unit `json:"WriteIMDSv2SessionToken" xml:"WriteIMDSv2SessionToken,xdefault"`,
}

function create_aws_test_server(url: string, region_url: string, regional_cred_verification_url: string, imdsv2_session_token_url: string, rolename: string, region: string, credentials: {string: string}, imdsv2_session_token: string, validate_headers: ValidateHeaders) -> &TestAwsServer {
    let mutable server = &TestAwsServer { url: url, security_credential_url: fmt::sprintf("%s/%s", url, rolename), region_url: region_url, regional_cred_verification_url: regional_cred_verification_url, imdsv2_session_token_url: imdsv2_session_token_url, credentials: credentials, write_rolename: function(w: http::ResponseWriter, r: &http::Request) {
        validate_headers(r)
        w.write((rolename as [byte]))
    }, write_region: function(w_1: http::ResponseWriter, r_1: &http::Request) {
        validate_headers(r_1)
        w_1.write((region as [byte]))
    }, write_imd_sv2_session_token: function(w_2: http::ResponseWriter, r_2: &http::Request) {
        validate_headers(r_2)
        w_2.write((imdsv2_session_token as [byte]))
    } }
    server.write_security_credentials = function(w_3: http::ResponseWriter, r_3: &http::Request) {
        validate_headers(r_3)
        let (json_credentials, _) = json::marshal(server.credentials)
        w_3.write(json_credentials)
    }
    return server
}

function create_default_aws_test_server() -> &TestAwsServer {
    return create_aws_test_server("/latest/meta-data/iam/security-credentials", "/latest/meta-data/placement/availability-zone", "https://sts.{region}.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "", "gcp-aws-role", "us-east-2b", ({string: string}) { "SecretAccessKey": SECRET_ACCESS_KEY, "AccessKeyId": ACCESS_KEY_ID, "Token": SECURITY_TOKEN }, "", no_header_validation)
}

function create_default_aws_test_server_with_imdsv2(t: &testing::T) -> &TestAwsServer {
    let validate_session_token_headers = function(r: &http::Request) {
        if r.url.path == "/latest/api/token" {
            let header_value = r.header.get(AWS_IMD_SV2_SESSION_TTL_HEADER)
            if header_value != AWS_IMD_SV2_SESSION_TTL {
                t.errorf("%q = \n%q\n want \n%q", AWS_IMD_SV2_SESSION_TTL_HEADER, header_value, AWS_IMD_SV2_SESSION_TTL)
            }
        } else {
            let header_value_1 = r.header.get(AWS_IMD_SV2_SESSION_TOKEN_HEADER)
            if header_value_1 != "sessiontoken" {
                t.errorf("%q = \n%q\n want \n%q", AWS_IMD_SV2_SESSION_TOKEN_HEADER, header_value_1, "sessiontoken")
            }
        }
    }
    return create_aws_test_server("/latest/meta-data/iam/security-credentials", "/latest/meta-data/placement/availability-zone", "https://sts.{region}.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "/latest/api/token", "gcp-aws-role", "us-east-2b", ({string: string}) { "SecretAccessKey": SECRET_ACCESS_KEY, "AccessKeyId": ACCESS_KEY_ID, "Token": SECURITY_TOKEN }, "sessiontoken", validate_session_token_headers)
}

export function (server: &TestAwsServer).serve_http(w: http::ResponseWriter, r: &http::Request) {
    {
        let p = r.url.path
        when p is {
            server.url => {
                server.write_rolename(w, r)
            }
            server.security_credential_url => {
                server.write_security_credentials(w, r)
            }
            server.region_url => {
                server.write_region(w, r)
            }
            server.imdsv2_session_token_url => {
                server.write_imd_sv2_session_token(w, r)
            }
        }
    }
}

function not_found(w: http::ResponseWriter, r: &http::Request) {
    w.write_header(404)
    w.write(("Not Found" as [byte]))
}

function no_header_validation(r: &http::Request) {
}

function (server: &TestAwsServer).get_credential_source(url: string) -> &CredentialSource {
    return &CredentialSource { environment_id: "aws1", url: url + server.url, region_url: url + server.region_url, regional_cred_verification_url: server.regional_cred_verification_url, imd_sv2_session_token_url: url + server.imdsv2_session_token_url }
}

function get_expected_subject_token(url: string, region: string, access_key_id: string, secret_access_key: string, security_token: string) -> string {
    let (req, _) = http::new_request("POST", url, nil)
    req.header.add("x-goog-cloud-target-resource", test_file_config.audience)
    let signer = &AwsRequestSigner { region_name: region, aws_security_credentials: &AwsSecurityCredentials { access_key_id: access_key_id, secret_access_key: secret_access_key, session_token: security_token } }
    signer.sign_request(req)
    let mutable result = AwsRequest { url: url, method: "POST", headers: ([AwsRequestHeader]) { AwsRequestHeader { key: "Authorization", value: req.header.get("Authorization") }, AwsRequestHeader { key: "Host", value: req.header.get("Host") }, AwsRequestHeader { key: "X-Amz-Date", value: req.header.get("X-Amz-Date") } } }
    if security_token != "" {
        result.headers = result.headers.appending(AwsRequestHeader { key: "X-Amz-Security-Token", value: security_token })
    }
    result.headers = result.headers.appending(AwsRequestHeader { key: "X-Goog-Cloud-Target-Resource", value: test_file_config.audience })
    let (str, _) = json::marshal(result)
    return neturl::query_escape((str as string))
}

export function test_aws_credential_basic_request(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string})::new())
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, SECURITY_TOKEN)
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_imd_sv2(t: &testing::T) {
    let server = create_default_aws_test_server_with_imdsv2(t)
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string})::new())
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, SECURITY_TOKEN)
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_basic_request_without_security_token(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.credentials.remove("Token")
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string})::new())
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_basic_request_with_env(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE", "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "AWS_REGION": "us-west-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_basic_request_with_default_env(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE", "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "AWS_REGION": "us-west-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_basic_request_with_two_regions(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE", "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "AWS_REGION": "us-west-1", "AWS_DEFAULT_REGION": "us-east-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_request_with_bad_version(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    tfc.credential_source.environment_id = "aws3"
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (_, err) = tfc.parse(context::background())
    if err == nil {
        t.fatalf("parse() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: aws version '3' is not supported in the current build")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_no_region_url(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    tfc.credential_source.region_url = ""
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: unable to determine AWS region")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_bad_region_url(t: &testing::T) {
    let mutable server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.write_region = not_found
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: unable to retrieve AWS region - Not Found")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_missing_credential(t: &testing::T) {
    let mutable server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.write_security_credentials = function(w: http::ResponseWriter, r: &http::Request) {
        w.write(("{}" as [byte]))
    }
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: missing AccessKeyId credential")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_incomplete_credential(t: &testing::T) {
    let mutable server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.write_security_credentials = function(w: http::ResponseWriter, r: &http::Request) {
        w.write(("{\"AccessKeyId\":\"FOOBARBAS\"}" as [byte]))
    }
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: missing SecretAccessKey credential")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_no_credential_url(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    tfc.credential_source.url = ""
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: unable to determine the AWS metadata server security credentials endpoint")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_bad_credential_url(t: &testing::T) {
    let mutable server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.write_rolename = not_found
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: unable to retrieve AWS role name - Not Found")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_request_with_bad_final_credential_url(t: &testing::T) {
    let mutable server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    server.write_security_credentials = not_found
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    defer function() {
        getenv = old_getenv
    }()
    getenv = set_environment(({string: string})::new())
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("retrieveSubjectToken() should have failed")
    }
    {
        let (got, want) = (err.error(), "oauth2/google/externalaccount: unable to retrieve AWS security credentials - Not Found")
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = %q, want %q", got, want)
        }
    }
}

export function test_aws_credential_should_not_call_metadata_endpoint_when_creds_are_in_env(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let metadata_ts = httptest::new_server((function(w: http::ResponseWriter, r: &http::Request) {
        t.error("Metadata server should not have been called.")
    } as http::HandlerFunc))
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    tfc.credential_source.imd_sv2_session_token_url = metadata_ts.url
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE", "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "AWS_REGION": "us-west-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_should_call_metadata_endpoint_when_no_region(t: &testing::T) {
    let server = create_default_aws_test_server_with_imdsv2(t)
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": ACCESS_KEY_ID, "AWS_SECRET_ACCESS_KEY": SECRET_ACCESS_KEY })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_should_call_metadata_endpoint_when_no_access_key(t: &testing::T) {
    let server = create_default_aws_test_server_with_imdsv2(t)
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "AWS_REGION": "us-west-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", ACCESS_KEY_ID, SECRET_ACCESS_KEY, SECURITY_TOKEN)
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_should_call_metadata_endpoint_when_no_secret_access_key(t: &testing::T) {
    let server = create_default_aws_test_server_with_imdsv2(t)
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let old_getenv = getenv
    let old_now = now
    defer function() {
        getenv = old_getenv
        now = old_now
    }()
    getenv = set_environment(({string: string}) { "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE", "AWS_REGION": "us-west-1" })
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-west-1.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-west-1", ACCESS_KEY_ID, SECRET_ACCESS_KEY, SECURITY_TOKEN)
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_programmatic_auth(t: &testing::T) {
    let mutable tfc = test_file_config
    let security_credentials = AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY, session_token: SECURITY_TOKEN }
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "us-east-2", err: nil, credentials: &security_credentials }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, SECURITY_TOKEN)
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_programmatic_auth_no_session_token(t: &testing::T) {
    let mutable tfc = test_file_config
    let security_credentials = AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY }
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "us-east-2", err: nil, credentials: &security_credentials }
    let old_now = now
    defer function() {
        now = old_now
    }()
    now = set_time(default_time)
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    let (out, _tmp) = base.subject_token_1()
    err = _tmp
    if err != nil {
        t.fatalf("retrieveSubjectToken() failed: %v", err)
    }
    let expected = get_expected_subject_token("https://sts.us-east-2.amazonaws.com?Action=GetCallerIdentity&Version=2011-06-15", "us-east-2", ACCESS_KEY_ID, SECRET_ACCESS_KEY, "")
    {
        let (got, want) = (out, expected)
        if not reflect::deep_equal(got, want) {
            t.errorf("subjectToken = \n%q\n want \n%q", got, want)
        }
    }
}

export function test_aws_credential_programmatic_auth_error(t: &testing::T) {
    let mutable tfc = test_file_config
    let test_err = errors::new("test error")
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "us-east-2", err: test_err, credentials: nil }
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("subjectToken() should have failed")
    }
    if err != test_err {
        t.errorf("error = %e, want %e", err, test_err)
    }
}

export function test_aws_credential_programmatic_auth_region_error(t: &testing::T) {
    let mutable tfc = test_file_config
    let security_credentials = AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY }
    let test_err = errors::new("test")
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "", region_err: test_err, credentials: &security_credentials }
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err == nil {
        t.fatalf("subjectToken() should have failed")
    }
    if err != test_err {
        t.errorf("error = %e, want %e", err, test_err)
    }
}

export function test_aws_credential_programmatic_auth_options(t: &testing::T) {
    let mutable tfc = test_file_config
    let security_credentials = AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY }
    let expected_options = SupplierOptions { audience: tfc.audience, subject_token_type: tfc.subject_token_type }
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "us-east-2", credentials: &security_credentials, expected_options: &expected_options }
    let (base, mutable err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err != nil {
        t.fatalf("subjectToken() failed %v", err)
    }
}

export function test_aws_credential_programmatic_auth_context(t: &testing::T) {
    let mutable tfc = test_file_config
    let security_credentials = AwsSecurityCredentials { access_key_id: ACCESS_KEY_ID, secret_access_key: SECRET_ACCESS_KEY }
    let ctx = context::background()
    tfc.aws_security_credentials_supplier = TestAwsSupplier { aws_region_field: "us-east-2", credentials: &security_credentials, expected_context: ctx }
    let (base, mutable err) = tfc.parse(ctx)
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    (_, err) = base.subject_token_1()
    if err != nil {
        t.fatalf("subjectToken() failed %v", err)
    }
}

export function test_aws_credential_credential_source_type(t: &testing::T) {
    let server = create_default_aws_test_server()
    let ts = httptest::new_server(server)
    let mutable tfc = test_file_config
    tfc.credential_source = server.get_credential_source(ts.url)
    let (base, err) = tfc.parse(context::background())
    if err != nil {
        t.fatalf("parse() failed %v", err)
    }
    {
        let (got, want) = (base.credential_source_type(), "aws")
        if got != want {
            t.errorf("got %v but want %v", got, want)
        }
    }
}

struct TestAwsSupplier {
    err: Error,
    region_err: Error,
    aws_region_field: string,
    credentials: &AwsSecurityCredentials,
    expected_options: &SupplierOptions,
    expected_context: context::Context,
}

export function (supp: TestAwsSupplier).aws_region(ctx: context::Context, options: SupplierOptions) -> (string, Error) {
    if supp.region_err != nil {
        return ("", supp.region_err)
    }
    if supp.expected_options != nil {
        if supp.expected_options.audience != options.audience {
            return ("", errors::new("Audience does not match"))
        }
        if supp.expected_options.subject_token_type != options.subject_token_type {
            return ("", errors::new("Audience does not match"))
        }
    }
    if supp.expected_context != nil {
        if supp.expected_context != ctx {
            return ("", errors::new("Context does not match"))
        }
    }
    return (supp.aws_region_field, nil)
}

export function (supp: TestAwsSupplier).aws_security_credentials(ctx: context::Context, options: SupplierOptions) -> (&AwsSecurityCredentials, Error) {
    if supp.err != nil {
        return (nil, supp.err)
    }
    if supp.expected_options != nil {
        if supp.expected_options.audience != options.audience {
            return (nil, errors::new("Audience does not match"))
        }
        if supp.expected_options.subject_token_type != options.subject_token_type {
            return (nil, errors::new("Audience does not match"))
        }
    }
    if supp.expected_context != nil {
        if supp.expected_context != ctx {
            return (nil, errors::new("Context does not match"))
        }
    }
    return (supp.credentials, nil)
}
