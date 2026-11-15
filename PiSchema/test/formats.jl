@testset "formats" begin
    v = compile(Dict("type" => "string", "format" => "email"))
    @test check(v, "not an email")
    with_formats = compile(Dict("type" => "string", "format" => "email");
                           formats = PiSchema.formats)
    @test check(with_formats, "joe@example.com")
    @test !check(with_formats, "joe")

    for (format, valid, invalid) in [
        ("date", "2024-02-29", "2023-02-29"),
        ("time", "23:59:60Z", "24:00:00Z"),
        ("date-time", "2024-01-01T10:20:30+02:00", "2024-01-01"),
        ("duration", "P1Y2M3DT4H5M6S", "P"),
        ("hostname", "example.com", "-example.com"),
        ("ipv4", "192.168.0.1", "256.0.0.1"),
        ("ipv6", "::1", "1::2::3"),
        ("uuid", "123e4567-e89b-12d3-a456-426614174000", "1234"),
        ("json-pointer", "/a/~1b", "/a/~2"),
        ("regex", raw"^a+$", "["),
    ]
        check_format = compile(Dict("type" => "string", "format" => format);
                               formats = PiSchema.formats)
        @test check(check_format, valid)
        @test !check(check_format, invalid)
    end

    annotated = compile(Dict("format" => "uuid"))
    @test check(annotated, "not-a-uuid")
end
