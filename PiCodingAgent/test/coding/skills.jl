@testset "skills core" begin
    td = mktempdir()
    agent = joinpath(td, "agent")
    cwd = joinpath(td, "project")
    mkpath(joinpath(cwd, ".pi", "skills", "foo"))
    mkpath(joinpath(cwd, ".agents", "skills", "bar"))
    mkpath(joinpath(agent, "skills", "user-skill"))
    write(joinpath(cwd, ".pi", "skills", "foo", "SKILL.md"), """
---
name: foo
description: Foo skill
---
Foo body.
""")
    write(joinpath(cwd, ".agents", "skills", "bar", "SKILL.md"), """
---
name: bar
description: Bar skill
disable-model-invocation: true
---
Bar body.
""")
    write(joinpath(agent, "skills", "user-skill", "SKILL.md"), """
---
name: user-skill
description: User skill
---
User body.
""")
    skills, diagnostics = CA.load_skills(cwd; agent_dir=agent)
    @test [s.name for s in skills] == ["user-skill", "foo", "bar"] || Set(s.name for s in skills) == Set(["user-skill", "foo", "bar"])
    @test isempty([d for d in diagnostics if d.kind == :warning])
    prompt = CA.format_skills_for_prompt(skills)
    @test occursin("<available_skills>", prompt)
    @test occursin("<name>foo</name>", prompt)
    @test !occursin("<name>bar</name>", prompt)

    # Ignore files prune directories and support negation.
    write(joinpath(cwd, ".pi", "skills", ".gitignore"), "ignored/\n!ignored/keep/\n")
    mkpath(joinpath(cwd, ".pi", "skills", "ignored", "bad"))
    write(joinpath(cwd, ".pi", "skills", "ignored", "bad", "SKILL.md"), "---\ndescription: bad\n---\n")
    mkpath(joinpath(cwd, ".pi", "skills", "ignored", "keep"))
    write(joinpath(cwd, ".pi", "skills", "ignored", "keep", "SKILL.md"), "---\nname: kept\ndescription: kept\n---\n")
    skills2, _ = CA.load_skills(cwd; agent_dir=agent, include_defaults=true)
    @test !any(s -> s.name == "bad", skills2)

    # Same name collision keeps the first and reports it.
    mkpath(joinpath(cwd, ".pi", "skills", "foo2"))
    write(joinpath(cwd, ".pi", "skills", "foo2", "SKILL.md"), "---\nname: foo\ndescription: duplicate\n---\n")
    skills3, diags3 = CA.load_skills(cwd; agent_dir=agent)
    @test count(s -> s.name == "foo", skills3) == 1
    @test any(d -> d.kind == :collision, diags3)

    # Invalid frontmatter is a diagnostic, not a crash.
    mkpath(joinpath(cwd, ".pi", "skills", "badname"))
    write(joinpath(cwd, ".pi", "skills", "badname", "SKILL.md"), "---\nname: Bad--Name\ndescription: x\n---\n")
    skills4, diags4 = CA.load_skills(cwd; agent_dir=agent)
    @test any(d -> d.kind == :warning, diags4)
    @test any(s -> s.name == "Bad--Name", skills4)

    # .ignore/.fdignore pruning.
    mkpath(joinpath(cwd, ".pi", "skills", "extra-ignore"))
    write(joinpath(cwd, ".pi", "skills", ".ignore"), "extra-ignore/\n")
    write(joinpath(cwd, ".pi", "skills", "extra-ignore", "SKILL.md"), "---\nname: ignored-extra\ndescription: x\n---\n")
    skills_ignore, _ = CA.load_skills(cwd; agent_dir=agent)
    @test !any(s -> s.name == "ignored-extra", skills_ignore)

    # Settings enabled/override and package skills.
    pkgdir = joinpath(td, "pkg")
    mkpath(joinpath(pkgdir, "skills", "packaged"))
    write(joinpath(pkgdir, "skills", "packaged", "SKILL.md"),
          "---\nname: packaged\ndescription: Packaged\n---\nPackaged body")
    settings = Dict{String,Any}(
        "skills" => Dict{String,Any}(
            "enabled" => Dict{String,Any}("bar" => false),
            "override" => Dict{String,Any}("foo" => Dict{String,Any}("disable-model-invocation" => true))),
        "packages" => [Dict{String,Any}("skills" => joinpath(pkgdir, "skills"))],
    )
    skills_settings, _ = CA.load_skills(cwd; agent_dir=agent, settings=settings)
    @test !any(s -> s.name == "bar", skills_settings)
    @test any(s -> s.name == "foo" && s.disable_model_invocation, skills_settings)
    @test any(s -> s.name == "packaged" && s.source == "package", skills_settings)

    # Explicit paths and --no-skills.
    explicit = joinpath(td, "explicit")
    mkpath(explicit)
    write(joinpath(explicit, "extra.md"), "---\nname: extra\ndescription: Extra\n---\nBody")
    skills5, _ = CA.load_skills(cwd; agent_dir=agent, skill_paths=[explicit])
    @test any(s -> s.name == "extra", skills5)
    skills6, _ = CA.load_skills(cwd; agent_dir=agent, include_defaults=false)
    @test isempty([s for s in skills6 if s.source in ("project", "user", "agents")])

    # Session prompt injection and explicit invocation.
    model = AI.Model("faux-1", "faux", "faux", "faux", "http://x"; context_window=128_000)
    sm = CA.create_session(td; dir=td, in_memory=true)
    s = CA.create_agent_session(cwd=cwd, model=model, session_manager=sm,
                                settings=Dict{String,Any}("autoCompaction" => false),
                                tools_names=String[])
    try
        sys = only([m for m in CA.build_context(sm) if m isa AI.SystemMessage])
        @test occursin("available_skills", AI.json_write(sys.sections))
        expanded = CA.expand_skill_prompt(s, "/skill:foo argument")
        @test occursin("<skill name=\"foo\"", expanded)
        @test occursin("Foo body.", expanded)
        @test occursin("argument", expanded)
        @test !occursin("description: Foo skill", expanded)
        @test CA.expand_skill_prompt(s, "/skill:missing x") == "/skill:missing x"
    finally
        CA.close!(s)
    end
end
