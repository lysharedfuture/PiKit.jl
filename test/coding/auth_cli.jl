@testset "auth CLI" begin
    dir = mktempdir()
    agent_dir = joinpath(dir, "agent")
    PiKit.AI.auth_write!("openai", Dict{String,Any}("type" => "api_key", "key" => "k");
                         agent_dir=agent_dir)
    rc, raw = mktemp() do _, io
        code = redirect_stdout(io) do
            withenv("PIKIT_AGENT_DIR" => agent_dir) do
                PiKit.cli_main(["auth", "status", "--json"])
            end
        end
        flush(io)
        seekstart(io)
        (code, read(io, String))
    end
    @test rc == 0
    parsed = PiKit.AI.json_parse(raw)
    @test parsed["openai"]["type"] == "api_key"

    rc2 = withenv("PIKIT_AGENT_DIR" => agent_dir) do
        redirect_stdout(devnull) do
            PiKit.cli_main(["auth", "logout", "openai"])
        end
    end
    @test PiKit.AI.auth_get("openai"; agent_dir=agent_dir) === nothing

    @test PiKit.cli_main(["auth"]) == 2
    @test PiKit.cli_main(["auth", "bogus"]) == 2
end
