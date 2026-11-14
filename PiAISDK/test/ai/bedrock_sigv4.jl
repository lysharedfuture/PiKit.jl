using Dates
import SHA

# The provider file is wired into the module by PiAISDK.jl; including it here
# keeps this test runnable while that registration is being landed.
if !isdefined(AI, :stream_bedrock)
    Base.include(AI, normpath(joinpath(@__DIR__, "..", "..", "src", "providers", "bedrock.jl")))
end

@testset "bedrock SigV4 and credentials" begin
    @testset "CRC32 IEEE vector" begin
        @test AI._crc32_ieee(codeunits("123456789")) == 0xCBF43926
        @test AI._crc32_ieee(UInt8[]) == 0x00000000
    end

    @testset "AWS official get-vanilla vector" begin
        timestamp = DateTime(2015, 8, 30, 12, 36, 0)
        headers = AI._sigv4_authorization("GET", "https://example.amazonaws.com/", "";
            access_key="AKIDEXAMPLE",
            secret_key="wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY",
            region="us-east-1", service="service", timestamp=timestamp)
        @test headers["x-amz-date"] == "20150830T123600Z"
        @test headers["authorization"] ==
              "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, " *
              "SignedHeaders=host;x-amz-date, " *
              "Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"
        @test !haskey(headers, "x-amz-security-token")
    end

    @testset "POST signature covers body and headers" begin
        timestamp = DateTime(2026, 1, 2, 3, 4, 5)
        url = "https://bedrock-runtime.us-west-2.amazonaws.com/model/anthropic.claude-test/converse-stream"
        body = """{"messages":[{"role":"user","content":[{"text":"hi"}]}],"inferenceConfig":{"maxTokens":32}}"""
        canonical = AI._sigv4_canonical_request("POST", url, body;
            region="us-west-2", service="bedrock", timestamp=timestamp)
        lines = split(canonical.request, "\n")
        @test lines[1] == "POST"
        @test lines[2] == "/model/anthropic.claude-test/converse-stream"
        @test lines[3] == ""
        @test lines[4] == "host:bedrock-runtime.us-west-2.amazonaws.com"
        @test lines[5] == "x-amz-date:20260102T030405Z"
        # The payload hash is the SHA-256 of the exact bytes sent.
        @test lines[8] == bytes2hex(SHA.sha256(codeunits(body)))
        @test canonical.signed_headers == "host;x-amz-date"

        headers = AI._sigv4_authorization("POST", url, body;
            access_key="AKIDEXAMPLE", secret_key="secretkey",
            region="us-west-2", service="bedrock", timestamp=timestamp)
        @test startswith(headers["authorization"], "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/")
        @test occursin("/20260102/us-west-2/bedrock/aws4_request", headers["authorization"])
        @test occursin("SignedHeaders=host;x-amz-date", headers["authorization"])
        signature = match(r"Signature=([0-9a-f]{64})$", headers["authorization"])
        @test signature !== nothing

        changed = AI._sigv4_authorization("POST", url, body * " ";
            access_key="AKIDEXAMPLE", secret_key="secretkey",
            region="us-west-2", service="bedrock", timestamp=timestamp)
        @test changed["authorization"] != headers["authorization"]
    end

    @testset "session token is signed" begin
        headers = AI._sigv4_authorization("POST",
            "https://bedrock-runtime.us-east-1.amazonaws.com/model/m/converse-stream", "{}";
            access_key="AK", secret_key="SK", session_token="TOKEN",
            region="us-east-1", service="bedrock", timestamp=DateTime(2026, 1, 2, 3, 4, 5))
        @test headers["x-amz-security-token"] == "TOKEN"
        @test occursin("SignedHeaders=host;x-amz-date;x-amz-security-token",
                       headers["authorization"])
    end

    @testset "explicit credentials from options env" begin
        opts = AI.StreamOptions(env=Dict{String,String}(
            "AWS_ACCESS_KEY_ID" => "AKID",
            "AWS_SECRET_ACCESS_KEY" => "SECRET",
            "AWS_SESSION_TOKEN" => "SESSION",
        ))
        credentials = AI.bedrock_credentials(opts)
        @test credentials !== nothing
        @test credentials.access_key == "AKID"
        @test credentials.secret_key == "SECRET"
        @test credentials.session_token == "SESSION"
    end

    @testset "shared credentials file respects AWS_PROFILE" begin
        mktempdir() do home
            aws_dir = joinpath(home, ".aws")
            mkpath(aws_dir)
            write(joinpath(aws_dir, "credentials"), """
            [default]
            aws_access_key_id = DEFAULT_KEY
            aws_secret_access_key = DEFAULT_SECRET

            [work]
            aws_access_key_id = WORK_KEY
            aws_secret_access_key = WORK_SECRET
            aws_session_token = WORK_TOKEN
            """)
            withenv("HOME" => home, "AWS_PROFILE" => "work",
                    "AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing,
                    "AWS_SESSION_TOKEN" => nothing) do
                opts = AI.StreamOptions()
                credentials = AI.bedrock_credentials(opts)
                @test credentials !== nothing
                @test credentials.access_key == "WORK_KEY"
                @test credentials.secret_key == "WORK_SECRET"
                @test credentials.session_token == "WORK_TOKEN"

                withenv("AWS_PROFILE" => nothing) do
                    defaults = AI.bedrock_credentials(AI.StreamOptions())
                    @test defaults !== nothing
                    @test defaults.access_key == "DEFAULT_KEY"
                    @test defaults.session_token === nothing
                end
            end
        end
    end

    @testset "missing credentials" begin
        mktempdir() do home
            withenv("HOME" => home, "AWS_PROFILE" => nothing,
                    "AWS_ACCESS_KEY_ID" => nothing, "AWS_SECRET_ACCESS_KEY" => nothing,
                    "AWS_SESSION_TOKEN" => nothing) do
                @test AI.bedrock_credentials(AI.StreamOptions()) === nothing
            end
        end
    end

    @testset "bearer tokens and skip auth" begin
        opts = AI.StreamOptions(env=Dict{String,String}("AWS_BEARER_TOKEN_BEDROCK" => "BEARER"))
        @test AI._bedrock_bearer_token(opts) == "BEARER"
        @test AI._bedrock_bearer_token(AI.StreamOptions(api_key="APIKEY")) == "APIKEY"

        skip = AI.StreamOptions(env=Dict{String,String}("AWS_BEDROCK_SKIP_AUTH" => "1"))
        @test AI.bedrock_skip_auth("http://127.0.0.1:1234", skip)
        @test !AI.bedrock_skip_auth("https://bedrock-runtime.us-east-1.amazonaws.com", skip)
        @test !AI.bedrock_skip_auth("http://127.0.0.1:1234", AI.StreamOptions())
    end

    @testset "region precedence" begin
        withenv("AWS_REGION" => nothing, "AWS_DEFAULT_REGION" => nothing) do
            plain = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "")
            configured = AI.Model("m", "m", "bedrock-converse-stream", "amazon-bedrock", "";
                                  compat=Dict{String,Any}("region" => "eu-central-1"))
            opts = AI.StreamOptions(env=Dict{String,String}("AWS_REGION" => "ap-south-1"))
            @test AI.bedrock_region(configured, opts, "") == "eu-central-1"
            @test AI.bedrock_region(plain, opts, "") == "ap-south-1"
            @test AI.bedrock_region(plain, AI.StreamOptions(env=Dict{String,String}(
                                        "AWS_DEFAULT_REGION" => "ca-central-1")), "") == "ca-central-1"
            @test AI.bedrock_region(plain, AI.StreamOptions(),
                                    "https://bedrock-runtime.eu-west-1.amazonaws.com") == "eu-west-1"
            @test AI.bedrock_region(plain, AI.StreamOptions(),
                                    "http://127.0.0.1:1234") == "us-east-1"
        end
    end
end
