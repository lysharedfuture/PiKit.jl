@testset "provider metadata" begin
    api = "test-responses-api"
    f = (m, c, o) -> AI.error_event_stream(m, "unused")
    m1 = AI.Model("m1", "m1", api, "prov-a", "http://a")
    m2 = AI.Model("m2", "m2", api, "prov-b", "http://b")

    AI.register_provider!(api, f; id="prov-a", base_url="http://a",
        env=Dict{String,Vector{String}}("api_key" => ["A_KEY"]),
        headers=Dict{String,String}("x-test" => "1"), models=[m1])
    AI.register_provider!(api, f; id="prov-b", base_url="http://b", models=[m2])

    @test AI.provider_registered(api)
    @test AI.provider_spec("prov-a").api == api
    @test AI.provider_spec("prov-a").base_url == "http://a"
    @test AI.provider_spec("prov-a").env["api_key"] == ["A_KEY"]
    @test AI.provider_spec("prov-a").headers["x-test"] == "1"
    @test AI.provider_spec("prov-b").base_url == "http://b"
    @test AI.provider_spec("missing") === nothing

    # two providers share one api adapter; catalog has both models exactly once
    catalog = AI.PROVIDER_MODELS[api]
    @test count(m -> m.provider == "prov-a" && m.id == "m1", catalog) == 1
    @test count(m -> m.provider == "prov-b" && m.id == "m2", catalog) == 1

    # re-registration is idempotent and never duplicates catalog entries
    AI.register_provider!(api, f; id="prov-a", base_url="http://a2", models=[m1])
    @test AI.provider_spec("prov-a").base_url == "http://a2"
    @test count(m -> m.provider == "prov-a" && m.id == "m1", AI.PROVIDER_MODELS[api]) == 1
end
