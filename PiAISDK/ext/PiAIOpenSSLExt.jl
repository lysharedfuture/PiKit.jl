module PiAIOpenSSLExt

using OpenSSL
using Logging
import PiAISDK

const LOG_TAG = "ext_pi_ai_openssl"

const _DEFAULT_TOKEN_URI = "https://oauth2.googleapis.com/token"
const _JWT_GRANT_TYPE = "urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer"

_base64url(data::AbstractString) = _base64url(Vector{UInt8}(codeunits(data)))

const _B64URL_ALPHABET = Vector{UInt8}(codeunits("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"))

# Unpadded base64url, as JWT requires. Implemented locally so the extension needs
# no dependency beyond OpenSSL.
function _base64url(data::Vector{UInt8})
    out = IOBuffer()
    i = 1
    n = length(data)
    while i <= n
        b1 = Int(data[i])
        b2 = i + 1 <= n ? Int(data[i + 1]) : 0
        b3 = i + 2 <= n ? Int(data[i + 2]) : 0
        write(out, _B64URL_ALPHABET[((b1 >> 2) & 0x3f) + 1])
        write(out, _B64URL_ALPHABET[(((b1 & 0x03) << 4) | ((b2 >> 4) & 0x0f)) + 1])
        i + 1 <= n && write(out, _B64URL_ALPHABET[(((b2 & 0x0f) << 2) | ((b3 >> 6) & 0x03)) + 1])
        i + 2 <= n && write(out, _B64URL_ALPHABET[(b3 & 0x3f) + 1])
        i += 3
    end
    return String(take!(out))
end

function _read_credentials(path::AbstractString)
    isfile(path) || throw(ErrorException("Google service-account file not found: $(path)"))
    raw = try
        read(path, String)
    catch err
        throw(ErrorException("Unable to read Google service-account file $(path): $(sprint(showerror, err))"))
    end
    parsed = try
        PiAISDK.json_parse(raw)
    catch err
        throw(ErrorException("Unable to parse Google service-account JSON at $(path): $(sprint(showerror, err))"))
    end
    parsed isa AbstractDict || throw(ErrorException("Google service-account JSON at $(path) is not an object"))
    return parsed
end

function _sign_jwt(credentials::AbstractDict, scopes)
    email = get(credentials, "client_email", nothing)
    email isa AbstractString && !isempty(email) ||
        throw(ErrorException("Google service-account JSON is missing client_email"))
    pem = get(credentials, "private_key", nothing)
    pem isa AbstractString && !isempty(pem) ||
        throw(ErrorException("Google service-account JSON is missing private_key"))
    token_uri = get(credentials, "token_uri", _DEFAULT_TOKEN_URI)
    token_uri isa AbstractString && !isempty(token_uri) || (token_uri = _DEFAULT_TOKEN_URI)
    now = round(Int, time())
    scope_list = scopes isa AbstractString ? String[String(scopes)] : String[String(s) for s in scopes]
    header = Dict{String,Any}("alg" => "RS256", "typ" => "JWT")
    claims = Dict{String,Any}(
        "iss" => String(email),
        "scope" => join(scope_list, " "),
        "aud" => String(token_uri),
        "iat" => now,
        "exp" => now + 3600,
    )
    signing_input = _base64url(PiAISDK.json_write(header)) * "." * _base64url(PiAISDK.json_write(claims))
    key = try
        OpenSSL.EvpPKey(String(pem))
    catch err
        throw(ErrorException("Unable to load the Google service-account private key: $(sprint(showerror, err))"))
    end
    signature = OpenSSL.digest_sign(OpenSSL.EvpSHA256(), key, IOBuffer(signing_input))
    return signing_input * "." * _base64url(signature), String(token_uri)
end

"""
    service_account_token(path; scopes=PiAISDK.GOOGLE_CLOUD_SCOPES) -> String

Read the service-account JSON at `path`, sign an RS256 JWT assertion with
OpenSSL, and exchange it for an OAuth access token. The token is returned as a
plain string; errors never include the private key or the minted token.
"""
function service_account_token(path::AbstractString;
                               scopes=PiAISDK.GOOGLE_CLOUD_SCOPES)
    credentials = _read_credentials(path)
    kind = get(credentials, "type", "service_account")
    kind isa AbstractString && kind == "service_account" ||
        throw(ErrorException("Unsupported Google credentials type $(kind): only service_account is supported"))
    assertion, token_uri = _sign_jwt(credentials, scopes)
    payload = "grant_type=" * _JWT_GRANT_TYPE * "&assertion=" * assertion
    response = try
        PiAISDK.HTTP.request("POST", token_uri;
            headers=["content-type" => "application/x-www-form-urlencoded"],
            body=payload, retry=false, status_exception=false, readtimeout=30_000)
    catch err
        throw(ErrorException("Google token endpoint request failed: $(sprint(showerror, err))"))
    end
    body = response.body isa AbstractVector{UInt8} ? String(copy(response.body)) : String(read(response.body))
    if response.status < 200 || response.status >= 300
        throw(ErrorException("Google token endpoint returned HTTP $(response.status): $(body)"))
    end
    parsed = try
        PiAISDK.json_parse(body)
    catch err
        throw(ErrorException("Google token endpoint returned invalid JSON: $(sprint(showerror, err))"))
    end
    token = parsed isa AbstractDict ? get(parsed, "access_token", nothing) : nothing
    token isa AbstractString && !isempty(token) ||
        throw(ErrorException("Google token endpoint response did not include access_token"))
    @info "google service-account token exchange succeeded" _group=LOG_TAG expires_in=get(parsed, "expires_in", nothing)
    return String(token)
end

_adc_hook(path; scopes=PiAISDK.GOOGLE_CLOUD_SCOPES) = service_account_token(path; scopes=scopes)

function __init__()
    # The hook lives in `providers/google.jl`; a partial source tree that has not
    # included it yet simply keeps the core "install OpenSSL" fallback.
    isdefined(PiAISDK, :_GOOGLE_ADC_HOOK) || return nothing
    PiAISDK._GOOGLE_ADC_HOOK[] = _adc_hook
    return nothing
end

end # module PiAIOpenSSLExt
