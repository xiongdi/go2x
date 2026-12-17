// Copyright 2025 The Go MCP SDK Authors. All rights reserved.
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file.

// This file implements Authorization Server Metadata.
// See https://www.rfc-editor.org/rfc/rfc8414.html.

module oauthex

import bytes
import context
import encoding.json
import fmt
import io
import net.http
import time
import "github.com/modelcontextprotocol/go-sdk/internal/json" as internaljson
import "github.com/modelcontextprotocol/go-sdk/internal/util"

// ClientRegistrationMetadata represents the client metadata fields for the DCR POST request (RFC 7591).
//
// Note: URL fields in this struct are validated by validateClientRegistrationURLs
// to prevent XSS attacks. If you add a new URL field, you must also add it to
// that function.
export struct ClientRegistrationMetadata {
    export redirect_ur_is: [string] `json:"redirect_uris" xml:"RedirectURIs,xdefault"`,
    export token_endpoint_auth_method: string `json:"token_endpoint_auth_method,omitempty" xml:"TokenEndpointAuthMethod,xdefault"`,
    export grant_types: [string] `json:"grant_types,omitempty" xml:"GrantTypes,xdefault"`,
    export response_types: [string] `json:"response_types,omitempty" xml:"ResponseTypes,xdefault"`,
    export client_name: string `json:"client_name,omitempty" xml:"ClientName,xdefault"`,
    export client_uri: string `json:"client_uri,omitempty" xml:"ClientURI,xdefault"`,
    export logo_uri: string `json:"logo_uri,omitempty" xml:"LogoURI,xdefault"`,
    export scope: string `json:"scope,omitempty" xml:"Scope,xdefault"`,
    export contacts: [string] `json:"contacts,omitempty" xml:"Contacts,xdefault"`,
    export tosuri: string `json:"tos_uri,omitempty" xml:"TOSURI,xdefault"`,
    export policy_uri: string `json:"policy_uri,omitempty" xml:"PolicyURI,xdefault"`,
    export jwksuri: string `json:"jwks_uri,omitempty" xml:"JWKSURI,xdefault"`,
    export jwks: string `json:"jwks,omitempty" xml:"JWKS,xdefault"`,
    export software_id: string `json:"software_id,omitempty" xml:"SoftwareID,xdefault"`,
    export software_version: string `json:"software_version,omitempty" xml:"SoftwareVersion,xdefault"`,
    export software_statement: string `json:"software_statement,omitempty" xml:"SoftwareStatement,xdefault"`,
    export application_type: string `json:"application_type,omitempty" xml:"ApplicationType,xdefault"`,
}

// clientRegistrationMetadata has the fields of ClientRegistrationMetadata
// without its JSON methods. Embedding it, with a shadowing "jwks" field, lets
// ClientRegistrationMetadata and ClientRegistrationResponse use the default
// encoding for every other field.
type ClientRegistrationMetadata_1 = ClientRegistrationMetadata

export function (m: &ClientRegistrationMetadata).marshal_json() -> ([byte], Error) {
    return json::marshal(&struct { private &ClientRegistrationMetadata_1, export jwks: json::RawMessage `json:"jwks,omitempty" xml:"JWKS,xdefault"` } { ClientRegistrationMetadata_1: (m as (&ClientRegistrationMetadata_1)), jwks: encode_jwks(m.jwks) })
}

export function (mutable m: &ClientRegistrationMetadata).unmarshal_json(data: [byte]) -> Error {
    let aux = &struct { private &ClientRegistrationMetadata_1, export jwks: json::RawMessage `json:"jwks,omitempty" xml:"JWKS,xdefault"` } { ClientRegistrationMetadata_1: (m as (&ClientRegistrationMetadata_1)) }
    {
        let err = internaljson::unmarshal(data, aux)
        if err != nil {
            return err
        }
    }
    let (jwks, err_1) = decode_jwks(aux.jwks)
    if err_1 != nil {
        return err_1
    }
    m.jwks = jwks
    return nil
}

// encodeJWKS returns the JSON encoding of a JWKS field value: the value itself
// if it is a JSON object, and a JSON string otherwise.
function encode_jwks(jwks: string) -> json::RawMessage {
    if jwks == "" {
        return nil
    }
    {
        let b = bytes::trim_space((jwks as [byte]))
        if (b.length() > 0) and (b[0] == '{') and json::valid(b) {
            return b
        }
    }
    let (b_1, _) = json::marshal(jwks)
    return b_1
}

// decodeJWKS returns the JWKS field value for the raw JSON of a "jwks" member.
function decode_jwks(raw: json::RawMessage) -> (string, Error) {
    let b = bytes::trim_space(raw)
    when {
        ((b.length() == 0) or ((b as string) == "null")) => {
            return ("", nil)
        }
        (b[0] == '"') => {
            let s: string = ""
            {
                let err = json::unmarshal(b, &s)
                if err != nil {
                    return ("", fmt::errorf("jwks: %w", err))
                }
            }
            return (s, nil)
        }
        (b[0] == '{') => {
            return ((b as string), nil)
        }
        _ => {
            return ("", fmt::errorf("jwks: want a JSON object, got %.20s", b))
        }
    }
}

// ClientRegistrationResponse represents the fields returned by the Authorization Server
// (RFC 7591, Section 3.2.1 and 3.2.2).
export struct ClientRegistrationResponse {
    export ClientRegistrationMetadata,
    export client_id: string `json:"client_id" xml:"ClientID,xdefault"`,
    export client_secret: string `json:"client_secret,omitempty" xml:"ClientSecret,xdefault"`,
    export client_id_issued_at: time::Time `json:"client_id_issued_at,omitempty" xml:"ClientIDIssuedAt,xdefault"`,
    export client_secret_expires_at: time::Time `json:"client_secret_expires_at,omitempty" xml:"ClientSecretExpiresAt,xdefault"`,
}

// clientRegistrationResponseJSON is the wire form of ClientRegistrationResponse.
// It lists the response fields instead of embedding an alias of
// ClientRegistrationResponse, whose promoted ClientRegistrationMetadata
// methods would otherwise encode only the metadata.
struct ClientRegistrationResponseJSON {
    private &ClientRegistrationMetadata_1,
    export jwks: json::RawMessage `json:"jwks,omitempty" xml:"JWKS,xdefault"`,
    export client_id: string `json:"client_id" xml:"ClientID,xdefault"`,
    export client_secret: string `json:"client_secret,omitempty" xml:"ClientSecret,xdefault"`,
    export client_id_issued_at: int64 `json:"client_id_issued_at,omitempty" xml:"ClientIDIssuedAt,xdefault"`,
    export client_secret_expires_at: int64 `json:"client_secret_expires_at,omitempty" xml:"ClientSecretExpiresAt,xdefault"`,
}

export function (r: &ClientRegistrationResponse).marshal_json() -> ([byte], Error) {
    let mutable aux = &ClientRegistrationResponseJSON { ClientRegistrationMetadata_1: ((&r.ClientRegistrationMetadata) as (&ClientRegistrationMetadata_1)), jwks: encode_jwks(r.jwks), client_id: r.client_id, client_secret: r.client_secret }
    if not r.client_id_issued_at.is_zero() {
        aux.client_id_issued_at = r.client_id_issued_at.unix()
    }
    if not r.client_secret_expires_at.is_zero() {
        aux.client_secret_expires_at = r.client_secret_expires_at.unix()
    }
    return json::marshal(aux)
}

export function (mutable r: &ClientRegistrationResponse).unmarshal_json(data: [byte]) -> Error {
    let aux = &ClientRegistrationResponseJSON { ClientRegistrationMetadata_1: ((&r.ClientRegistrationMetadata) as (&ClientRegistrationMetadata_1)) }
    {
        let err = internaljson::unmarshal(data, aux)
        if err != nil {
            return err
        }
    }
    let (jwks, err_1) = decode_jwks(aux.jwks)
    if err_1 != nil {
        return err_1
    }
    r.jwks = jwks
    r.client_id = aux.client_id
    r.client_secret = aux.client_secret
    if aux.client_id_issued_at != 0 {
        r.client_id_issued_at = time::unix(aux.client_id_issued_at, 0)
    }
    if aux.client_secret_expires_at != 0 {
        r.client_secret_expires_at = time::unix(aux.client_secret_expires_at, 0)
    }
    return nil
}

// ClientRegistrationError is the error response from the Authorization Server
// for a failed registration attempt (RFC 7591, Section 3.2.2).
export struct ClientRegistrationError {
    export error_code: string `json:"error" xml:"ErrorCode,xdefault"`,
    export error_description: string `json:"error_description,omitempty" xml:"ErrorDescription,xdefault"`,
}

export function (e: &ClientRegistrationError).error() -> string {
    return fmt::sprintf("registration failed: %s (%s)", e.error_code, e.error_description)
}

// maxRegistrationResponseBytes bounds the dynamic client registration response
// body read from the authorization server.
const MAX_REGISTRATION_RESPONSE_BYTES = 1 << 20

// RegisterClient performs Dynamic Client Registration according to RFC 7591.
//
// If c is nil, http.DefaultClient is used. Unless c sets CheckRedirect, the
// request follows a redirect only within the origin of the request and only if
// it keeps the method.
export function register_client(ctx: context::Context, registration_endpoint: string, client_meta: &ClientRegistrationMetadata, mutable c: &http::Client) -> (&ClientRegistrationResponse, Error) {
    if registration_endpoint == "" {
        return (nil, fmt::errorf("registration_endpoint is required"))
    }
    c = util::restrict_redirects(c)
    let (payload, mutable err) = json::marshal(client_meta)
    if err != nil {
        return (nil, fmt::errorf("failed to marshal client metadata: %w", err))
    }
    let (req, _tmp) = http::new_request_with_context(ctx, "POST", registration_endpoint, bytes::new_buffer(payload))
    err = _tmp
    if err != nil {
        return (nil, fmt::errorf("failed to create registration request: %w", err))
    }
    req.header.set("Content-Type", "application/json")
    req.header.set("Accept", "application/json")
    let (resp, _tmp_1) = c.do(req)
    err = _tmp_1
    if err != nil {
        return (nil, fmt::errorf("registration request failed: %w", err))
    }
    defer resp.body.close()
    let (body, _tmp_2) = io::read_all(io::limit_reader(resp.body, MAX_REGISTRATION_RESPONSE_BYTES))
    err = _tmp_2
    if err != nil {
        return (nil, fmt::errorf("failed to read registration response body: %w", err))
    }
    if (resp.status_code == http::STATUS_CREATED) or (resp.status_code == http::STATUS_OK) {
        let reg_response: ClientRegistrationResponse = ClientRegistrationResponse {}
        {
            let mutable err_1 = internaljson::unmarshal(body, &reg_response)
            if err_1 != nil {
                return (nil, fmt::errorf("failed to decode successful registration response: %w (%s)", err_1, (body as string)))
            }
        }
        if reg_response.client_id == "" {
            return (nil, fmt::errorf("registration response is missing required 'client_id' field"))
        }
        {
            let mutable err_2 = validate_client_registration_ur_ls(&reg_response.ClientRegistrationMetadata)
            if err_2 != nil {
                return (nil, err_2)
            }
        }
        return (&reg_response, nil)
    }
    if resp.status_code == http::STATUS_BAD_REQUEST {
        let reg_error: ClientRegistrationError = ClientRegistrationError {}
        {
            let mutable err_3 = internaljson::unmarshal(body, &reg_error)
            if err_3 != nil {
                return (nil, fmt::errorf("failed to decode registration error response: %w (%s)", err_3, (body as string)))
            }
        }
        return (nil, &reg_error)
    }
    return (nil, fmt::errorf("registration failed with status %s: %s", resp.status, (body as string)))
}

// validateClientRegistrationURLs validates all URL fields in ClientRegistrationMetadata
// to ensure they don't use dangerous schemes that could enable XSS attacks.
function validate_client_registration_ur_ls(meta: &ClientRegistrationMetadata) -> Error {
    for (i, uri) in meta.redirect_ur_is {
        {
            let err = check_url_scheme(uri)
            if err != nil {
                return fmt::errorf("redirect_uris[%d]: %w", i, err)
            }
        }
    }
    let urls = ([struct { name: string, value: string }]) { struct { name: string, value: string } { name: "client_uri", value: meta.client_uri }, struct { name: string, value: string } { name: "logo_uri", value: meta.logo_uri }, struct { name: string, value: string } { name: "tos_uri", value: meta.tosuri }, struct { name: string, value: string } { name: "policy_uri", value: meta.policy_uri }, struct { name: string, value: string } { name: "jwks_uri", value: meta.jwksuri } }
    for u in urls {
        {
            let err_1 = check_url_scheme(u.value)
            if err_1 != nil {
                return fmt::errorf("%s: %w", u.name, err_1)
            }
        }
    }
    return nil
}
