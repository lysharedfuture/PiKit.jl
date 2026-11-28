#!/usr/bin/env julia
# Dependency-graph check for the monorepo package family.
#
#   julia --project=scripts scripts/check-package-dependencies.jl
#   julia --project=scripts scripts/check-package-dependencies.jl --root /tmp/fixture
#   julia --project=scripts scripts/check-package-dependencies.jl --upstream .upstream
#   julia --project=scripts scripts/check-package-dependencies.jl --strict
#   julia --project=scripts scripts/check-package-dependencies.jl --allow-missing-changes
#   julia --project=scripts scripts/check-package-dependencies.jl --self-test
#
# Enforces:
#   * `specs/package-boundaries/dependencies.toml` matches every Project.toml
#     (`[deps]`/`[weakdeps]`, plus `[compat]`, `[sources]`, `[extensions]`);
#   * internal edges follow `order`, are acyclic, never point at PiKit, and
#     zero-dependency packages stay zero-dependency;
#   * each internal edge is either present upstream or registered in
#     `[[deviations]]` with a reason and an existing change id;
#   * `planned` packages/edges do not exist yet, and `--strict` rejects any
#     planned entry that is still pending;
#   * when `.upstream` is available, declared upstream versions and internal
#     edges are verified against `packages/*/package.json`.

using TOML
using JSON

const DEFAULT_GRAPH = joinpath("specs", "package-boundaries", "dependencies.toml")
const MCP_FORBIDDEN = Set(["PiAISDK", "PiAgentCore", "PiCodingAgent", "PiDurable", "PiKit"])
const EDGE_RE = r"^\s*([A-Za-z0-9_]+)\s*->\s*([A-Za-z0-9_]+)\s*$"

package_dir(root::AbstractString, name::AbstractString) =
    name == "PiKit" ? root : joinpath(root, name)

fail!(v::Vector{String}, msg::AbstractString) = push!(v, String(msg))

function parse_edge(value)::Union{Nothing,Tuple{String,String}}
    value isa AbstractString || return nothing
    m = match(EDGE_RE, value)
    m === nothing && return nothing
    return (String(m.captures[1]), String(m.captures[2]))
end

function string_list(value)::Vector{String}
    value === nothing && return String[]
    value isa AbstractVector || return String[String(value)]
    return String[String(v) for v in value]
end

function discover_manifests(root::AbstractString)
    manifests = Dict{String,Any}()
    root_manifest = joinpath(root, "Project.toml")
    if isfile(root_manifest)
        m = TOML.parsefile(root_manifest)
        name = get(m, "name", nothing)
        name isa AbstractString && (manifests[String(name)] = m)
    end
    for entry in readdir(root)
        path = joinpath(root, entry, "Project.toml")
        isfile(path) || continue
        m = try
            TOML.parsefile(path)
        catch err
            continue
        end
        name = get(m, "name", nothing)
        name isa AbstractString && !isempty(name) && (manifests[String(name)] = m)
    end
    return manifests
end

function check(root::AbstractString;
               graph_path::AbstractString = joinpath(root, DEFAULT_GRAPH),
               upstream_dir::Union{Nothing,AbstractString} = nothing,
               strict::Bool = false, allow_missing_changes::Bool = false)
    violations = String[]
    isfile(graph_path) || (fail!(violations, "missing $(graph_path)"); return violations)

    graph = TOML.parsefile(graph_path)
    packages = get(graph, "packages", Dict{String,Any}())
    planned = get(graph, "planned", Dict{String,Any}())
    planned_edges_raw = get(graph, "planned_edges", Any[])
    deviations = get(graph, "deviations", Any[])
    order = string_list(get(graph, "order", nothing))
    names = union(Set(String.(keys(packages))), Set(String.(keys(planned))))

    manifests = discover_manifests(root)
    for name in sort(collect(keys(manifests)))
        startswith(name, "Pi") || continue
        name in names && continue
        fail!(violations, "$(name)/Project.toml: package not declared in $(relpath(graph_path, root))")
    end

    # --- A. package set, UUIDs, order -------------------------------------
    for name in sort(collect(names))
        entry = haskey(packages, name) ? packages[name] : planned[name]
        uuid = get(entry, "uuid", nothing)
        uuid isa AbstractString || fail!(violations, "$(name): missing uuid in dependencies.toml")
        if haskey(packages, name)
            manifest = get(manifests, name, nothing)
            if manifest === nothing
                fail!(violations, "$(name): declared package has no Project.toml")
            else
                manifest_uuid = get(manifest, "uuid", nothing)
                uuid isa AbstractString && manifest_uuid != uuid &&
                    fail!(violations, "$(name)/Project.toml: uuid $(manifest_uuid) differs from dependencies.toml $(uuid)")
            end
        elseif isdir(package_dir(root, name))
            fail!(violations, "$(name): planned package now exists; move it to [packages]")
        end
    end

    length(order) == length(unique(order)) ||
        fail!(violations, "dependencies.toml: duplicate entries in order")
    Set(order) == names ||
        fail!(violations, "dependencies.toml: order must list $(join(sort(collect(names)), ", ")); missing or extra entries")
    rank = Dict(name => i for (i, name) in enumerate(order))

    # --- B. manifests match the graph -------------------------------------
    actual_edges = Set{Tuple{String,String}}()
    weak_edges = Set{Tuple{String,String}}()
    for name in sort(collect(keys(packages)))
        manifest = get(manifests, name, nothing)
        manifest === nothing && continue
        entry = packages[name]
        deps = string_list(collect(keys(get(manifest, "deps", Dict{String,Any}()))))
        weak = string_list(collect(keys(get(manifest, "weakdeps", Dict{String,Any}()))))
        deps_internal = [d for d in deps if d in names]
        weak_internal = [d for d in weak if d in names]
        graph_deps = string_list(get(entry, "deps", String[]))
        graph_weak = string_list(get(entry, "weakdeps", String[]))

        for d in setdiff(Set(graph_deps), Set(deps_internal))
            fail!(violations, "$(name)/Project.toml: missing declared dependency $(d)")
        end
        for d in setdiff(Set(deps_internal), Set(graph_deps))
            fail!(violations, "$(name)/Project.toml: dependency $(d) not declared in dependencies.toml")
        end
        for d in setdiff(Set(graph_weak), Set(weak_internal))
            fail!(violations, "$(name)/Project.toml: missing declared weak dependency $(d)")
        end
        for d in setdiff(Set(weak_internal), Set(graph_weak))
            fail!(violations, "$(name)/Project.toml: weak dependency $(d) not declared in dependencies.toml")
        end

        compat = get(manifest, "compat", Dict{String,Any}())
        for d in deps_internal
            haskey(compat, d) || fail!(violations, "$(name)/Project.toml: missing [compat] $(d)")
        end

        extensions = get(manifest, "extensions", Dict{String,Any}())
        extension_deps = Set{String}()
        for (_, value) in extensions
            for d in string_list(value)
                push!(extension_deps, d)
            end
        end
        for d in weak
            d in extension_deps || fail!(violations, "$(name)/Project.toml: weak dependency $(d) has no [extensions] entry")
        end
        for d in extension_deps
            d in weak || fail!(violations, "$(name)/Project.toml: [extensions] dependency $(d) is not a weak dependency")
        end

        sources = get(manifest, "sources", Dict{String,Any}())
        for (dep, spec) in sources
            dep in deps || dep in weak ||
                fail!(violations, "$(name)/Project.toml: [sources] $(dep) is not a dependency")
            spec isa AbstractDict || continue
            path = get(spec, "path", nothing)
            path === nothing && continue
            path isa AbstractString || (fail!(violations, "$(name)/Project.toml: [sources] $(dep) path is not a string"); continue)
            startswith(path, "/") && fail!(violations, "$(name)/Project.toml: absolute [sources] path for $(dep)")
            isdir(normpath(joinpath(package_dir(root, name), path))) ||
                fail!(violations, "$(name)/Project.toml: [sources] path for $(dep) does not exist")
        end

        get(entry, "zero_deps", false) === true && (!isempty(deps_internal) || !isempty(weak_internal)) &&
            fail!(violations, "$(name): zero_deps is true but the manifest declares internal dependencies")

        for d in deps_internal
            push!(actual_edges, (name, d))
        end
        for d in weak_internal
            push!(weak_edges, (name, d))
        end
    end

    # --- C. direction, forbidden edges, cycles ----------------------------
    for (src, dst) in sort(collect(actual_edges))
        if !haskey(rank, src) || !haskey(rank, dst) || rank[src] <= rank[dst]
            fail!(violations, "forbidden dependency direction: $(src) -> $(dst) (order says otherwise)")
        end
        dst == "PiKit" && fail!(violations, "forbidden dependency on PiKit: $(src) -> PiKit")
        src == "PiMCP" && dst in MCP_FORBIDDEN &&
            fail!(violations, "forbidden upward dependency: PiMCP -> $(dst)")
    end

    # --- planned entries ---------------------------------------------------
    planned_set = Set{Tuple{String,String}}()
    seen_planned = Set{Tuple{String,String}}()
    for raw in planned_edges_raw
        raw isa AbstractDict || (fail!(violations, "dependencies.toml: planned_edges entry is not a table"); continue)
        edge = parse_edge(get(raw, "edge", nothing))
        if edge === nothing
            fail!(violations, "dependencies.toml: malformed planned edge $(repr(get(raw, "edge", nothing)))")
            continue
        end
        src, dst = edge
        edge in seen_planned && fail!(violations, "dependencies.toml: duplicate planned edge $(src) -> $(dst)")
        push!(seen_planned, edge)
        src in names || fail!(violations, "planned edge source unknown: $(src)")
        dst in names || fail!(violations, "planned edge target unknown: $(dst)")
        change = get(raw, "change", nothing)
        (change isa AbstractString &&
         (allow_missing_changes || isdir(joinpath(root, "changes", change)))) ||
            fail!(violations, "planned edge $(src) -> $(dst): missing or unknown change $(repr(change))")
        edge in actual_edges &&
            fail!(violations, "planned edge $(src) -> $(dst) now exists; promote it to the manifest graph")
        push!(planned_set, edge)
    end
    for name in sort(collect(keys(planned)))
        entry = planned[name]
        change = get(entry, "change", nothing)
        (change isa AbstractString &&
         (allow_missing_changes || isdir(joinpath(root, "changes", change)))) ||
            fail!(violations, "planned package $(name): missing or unknown change $(repr(change))")
        get(entry, "upstream", "") isa AbstractString ||
            fail!(violations, "planned package $(name): upstream must be a string")
    end
    strict && (!isempty(planned) || !isempty(planned_edges_raw)) &&
        fail!(violations, "strict: planned packages or edges remain ($(length(planned)) packages, $(length(planned_edges_raw)) edges)")

    # --- D/E. upstream comparison and deviations ---------------------------
    upstream_map = Dict{String,String}()
    for (name, entry) in Iterators.flatten((packages, planned))
        upstream = String(get(entry, "upstream", ""))
        isempty(upstream) && continue
        package_name = String(get(entry, "upstream_name", "pi-" * upstream))
        upstream_map["@earendil-works/" * package_name] = String(name)
    end

    upstream_edges = Dict{String,Set{Tuple{String,String}}}()
    upstream_checked = Set{String}()
    if upstream_dir !== nothing && isdir(upstream_dir)
        for name in sort(collect(keys(packages)))
            entry = packages[name]
            upstream = String(get(entry, "upstream", ""))
            isempty(upstream) && continue
            path = joinpath(upstream_dir, "packages", upstream, "package.json")
            if !isfile(path)
                fail!(violations, "$(name): upstream manifest not found at $(path)")
                continue
            end
            data = parsefile_any(path)
            expected = get(entry, "upstream_version", nothing)
            actual = get(data, "version", nothing)
            if expected !== nothing && actual != expected
                fail!(violations, "$(name): upstream_version $(expected) differs from $(upstream) package.json $(actual)")
            end
            edges = Set{Tuple{String,String}}()
            for (dep, _) in get(data, "dependencies", Dict{String,Any}())
                target = get(upstream_map, dep, nothing)
                target === nothing && continue
                push!(edges, (name, target))
            end
            upstream_edges[name] = edges
            push!(upstream_checked, name)
        end
    end

    deviation_kinds = Dict{Tuple{String,String},String}()
    for raw in deviations
        raw isa AbstractDict || (fail!(violations, "dependencies.toml: deviation entry is not a table"); continue)
        edge = parse_edge(get(raw, "edge", nothing))
        if edge === nothing
            fail!(violations, "dependencies.toml: malformed deviation edge $(repr(get(raw, "edge", nothing)))")
            continue
        end
        src, dst = edge
        kind = get(raw, "kind", nothing)
        reason = get(raw, "reason", nothing)
        change = get(raw, "change", nothing)
        if !(kind isa AbstractString) || !(kind in ("added", "omitted", "weak"))
            fail!(violations, "deviation $(src) -> $(dst): kind must be added, omitted, or weak")
            continue
        end
        reason isa AbstractString && !isempty(reason) ||
            fail!(violations, "deviation $(src) -> $(dst): missing reason")
        (change isa AbstractString &&
         (allow_missing_changes || isdir(joinpath(root, "changes", change)))) ||
            fail!(violations, "deviation $(src) -> $(dst): missing or unknown change $(repr(change))")
        src in names || fail!(violations, "deviation source unknown: $(src)")
        dst in names || fail!(violations, "deviation target unknown: $(dst)")
        haskey(deviation_kinds, edge) && fail!(violations, "duplicate deviation for $(src) -> $(dst)")
        deviation_kinds[edge] = kind

        if kind == "added"
            revisit = get(raw, "revisit", nothing)
            revisit isa AbstractString && !isempty(revisit) ||
                fail!(violations, "added deviation $(src) -> $(dst): missing revisit")
            edge in actual_edges || fail!(violations, "deviation $(src) -> $(dst) is stale: edge does not exist")
            if src in upstream_checked && edge in upstream_edges[src]
                fail!(violations, "deviation $(src) -> $(dst) is stale: upstream has this edge")
            end
        elseif kind == "omitted"
            edge in actual_edges && fail!(violations, "deviation $(src) -> $(dst) is stale: edge exists")
            edge in planned_set && fail!(violations, "deviation $(src) -> $(dst) is stale: planned edge exists")
            if src in upstream_checked && !(edge in upstream_edges[src])
                fail!(violations, "deviation $(src) -> $(dst) is stale: upstream has no such edge")
            end
        elseif kind == "weak"
            edge in weak_edges || fail!(violations, "deviation $(src) -> $(dst) is stale: weak edge does not exist")
            if src in upstream_checked && !(edge in upstream_edges[src])
                fail!(violations, "deviation $(src) -> $(dst) is stale: upstream has no such edge")
            end
        end
    end

    for name in sort(collect(keys(packages)))
        entry = packages[name]
        String(get(entry, "upstream", "")) == "" && continue
        name in upstream_checked || continue
        edges = upstream_edges[name]
        actual_for = Set((d for (s, d) in actual_edges if s == name))
        for edge in edges
            dst = edge[2]
            if dst in actual_for
                if edge in weak_edges && !(get(deviation_kinds, edge, nothing) == "weak")
                    fail!(violations, "$(name) -> $(dst): upstream is a hard dependency but Julia declares a weak dependency; register a weak deviation")
                end
            elseif edge in planned_set
                # Declared as a planned edge for a later change.
            elseif get(deviation_kinds, edge, nothing) == "omitted"
                # Explicitly recorded omission.
            else
                fail!(violations, "$(name)/Project.toml: missing upstream edge $(name) -> $(dst); add it to [deps], [[planned_edges]], or [[deviations]]")
            end
        end
        for dst in actual_for
            (name, dst) in edges && continue
            get(deviation_kinds, (name, dst), nothing) == "added" && continue
            fail!(violations, "$(name) -> $(dst): edge is not present upstream; register an added deviation")
        end
    end
    for edge in planned_set
        src, dst = edge
        if src in upstream_checked && !(edge in upstream_edges[src])
            fail!(violations, "planned edge $(src) -> $(dst) is not present upstream")
        end
    end

    return violations
end

# JSON.parsefile keeps JSON objects as Dict{String,Any} in JSON.jl 1.x.
parsefile_any(path) = JSON.parsefile(path)

# ---------------------------------------------------------------------------
# self-test

function write_project(path::AbstractString, name::AbstractString, uuid::AbstractString;
                       deps::Vector{Pair{String,String}} = Pair{String,String}[],
                       weakdeps::Vector{Pair{String,String}} = Pair{String,String}[],
                       extensions::Dict{String,Any} = Dict{String,Any}(),
                       compat::Vector{String} = String[],
                       sources::Vector{Pair{String,String}} = Pair{String,String}[])
    mkpath(dirname(path))
    open(path, "w") do io
        println(io, "name = \"", name, "\"")
        println(io, "uuid = \"", uuid, "\"")
        println(io, "version = \"0.2.0\"")
        if !isempty(deps)
            println(io, "\n[deps]")
            for (dep, id) in deps
                println(io, dep, " = \"", id, "\"")
            end
        end
        if !isempty(weakdeps)
            println(io, "\n[weakdeps]")
            for (dep, id) in weakdeps
                println(io, dep, " = \"", id, "\"")
            end
        end
        if !isempty(extensions)
            println(io, "\n[extensions]")
            for (ext, dep) in extensions
                println(io, ext, " = \"", dep, "\"")
            end
        end
        if !isempty(sources)
            println(io, "\n[sources]")
            for (dep, path) in sources
                println(io, dep, " = {path = \"", path, "\"}")
            end
        end
        if !isempty(compat)
            println(io, "\n[compat]")
            for dep in compat
                println(io, dep, " = \"0.2\"")
            end
            println(io, "julia = \"1.13\"")
        end
    end
end

const UTEST = ("11111111-1111-1111-1111-111111111111",
               "22222222-2222-2222-2222-222222222222",
               "33333333-3333-3333-3333-333333333333",
               "44444444-4444-4444-4444-444444444444")

function base_graph(; extra::AbstractString = "")
    text = """
    order = ["PiA", "PiB", "PiKit"]

    [packages.PiA]
    uuid = "$(UTEST[1])"
    upstream = ""
    deps = []
    weakdeps = []

    [packages.PiB]
    uuid = "$(UTEST[2])"
    upstream = ""
    deps = ["PiA"]
    weakdeps = []

    [packages.PiKit]
    uuid = "$(UTEST[3])"
    upstream = ""
    deps = ["PiA", "PiB"]
    weakdeps = []
    """
    return replace(text, r"(?m)^    " => "") * extra
end

function base_fixture(dir::AbstractString; graph::AbstractString = base_graph())
    mkpath(joinpath(dir, "specs", "package-boundaries"))
    write(joinpath(dir, "specs", "package-boundaries", "dependencies.toml"), graph)
    write_project(joinpath(dir, "Project.toml"), "PiKit", UTEST[3];
        deps = ["PiA" => UTEST[1], "PiB" => UTEST[2]],
        compat = ["PiA", "PiB"])
    write_project(joinpath(dir, "PiA", "Project.toml"), "PiA", UTEST[1])
    write_project(joinpath(dir, "PiB", "Project.toml"), "PiB", UTEST[2];
        deps = ["PiA" => UTEST[1]], compat = ["PiA"])
end

function upstream_graph()
    graph = replace(base_graph(),
        "upstream = \"\"\ndeps = []" => "upstream = \"a\"\nupstream_version = \"1.5.0\"\ndeps = []"; count = 1)
    graph = replace(graph,
        "upstream = \"\"\ndeps = [\"PiA\"]" => "upstream = \"b\"\nupstream_version = \"1.5.0\"\ndeps = [\"PiA\"]"; count = 1)
    return graph
end

function upstream_fixture(dir::AbstractString)
    upstream = joinpath(dir, "upstream")
    mkpath(joinpath(upstream, "packages", "a"))
    mkpath(joinpath(upstream, "packages", "b"))
    write(joinpath(upstream, "packages", "a", "package.json"),
        "{\"name\":\"@earendil-works/pi-a\",\"version\":\"1.5.0\",\"dependencies\":{\"@earendil-works/pi-b\":\"1.5.0\"}}")
    write(joinpath(upstream, "packages", "b", "package.json"),
        "{\"name\":\"@earendil-works/pi-b\",\"version\":\"1.5.0\",\"dependencies\":{\"@earendil-works/pi-a\":\"1.5.0\"}}")
    return upstream
end

function run_self_test()
    failures = String[]
    graph_path(dir) = joinpath(dir, "specs", "package-boundaries", "dependencies.toml")

    function expect(name::AbstractString, want_ok::Bool, dir::AbstractString;
                    upstream::Union{Nothing,AbstractString} = nothing)
        violations = check(dir; graph_path = graph_path(dir), upstream_dir = upstream)
        got_ok = isempty(violations)
        if got_ok != want_ok
            detail = isempty(violations) ? "no violations" : first(violations)
            push!(failures, "self-test $(name): expected $(want_ok ? "ok" : "failure"), got: $(detail)")
        end
    end

    dir = mktempdir(); base_fixture(dir); expect("baseline", true, dir)

    dir = mktempdir(); base_fixture(dir)
    write_project(joinpath(dir, "PiA", "Project.toml"), "PiA", UTEST[1];
        deps = ["PiB" => UTEST[2]], compat = ["PiB"])
    expect("undeclared dependency", false, dir)

    dir = mktempdir()
    graph = replace(base_graph(), "weakdeps = []\n\n[packages.PiKit]" =>
        "weakdeps = [\"PiA\"]\n\n[packages.PiKit]")
    graph = replace(graph, "deps = [\"PiA\"]" => "deps = []"; count = 1)
    base_fixture(dir; graph = graph)
    write_project(joinpath(dir, "PiB", "Project.toml"), "PiB", UTEST[2];
        weakdeps = ["PiA" => UTEST[1]], compat = ["PiA"])
    expect("weak dependency without extension", false, dir)

    dir = mktempdir()
    graph = base_graph(extra = """
    [[deviations]]
    edge = "PiA -> PiB"
    kind = "added"
    reason = "test"
    change = "phase2b-durable-runtime"
    """)
    base_fixture(dir; graph = graph)
    mkpath(joinpath(dir, "changes", "phase2b-durable-runtime"))
    expect("stale added deviation", false, dir)

    dir = mktempdir()
    graph = base_graph(extra = """
    [planned.PiC]
    uuid = "$(UTEST[4])"
    upstream = ""
    change = "phase2b-durable-runtime"
    """)
    base_fixture(dir; graph = graph)
    mkpath(joinpath(dir, "changes", "phase2b-durable-runtime"))
    write_project(joinpath(dir, "PiC", "Project.toml"), "PiC", UTEST[4])
    expect("planned package already exists", false, dir)

    dir = mktempdir()
    upstream = upstream_fixture(dir)
    base_fixture(dir; graph = upstream_graph())
    expect("missing upstream edge", false, dir; upstream = upstream)

    dir = mktempdir()
    upstream = upstream_fixture(dir)
    graph = upstream_graph() * """
    [[deviations]]
    edge = "PiA -> PiB"
    kind = "omitted"
    reason = "test"
    change = "phase2b-durable-runtime"
    """
    base_fixture(dir; graph = graph)
    mkpath(joinpath(dir, "changes", "phase2b-durable-runtime"))
    expect("registered upstream omission", true, dir; upstream = upstream)

    if isempty(failures)
        println("OK: dependency checker self-test (7 cases)")
    else
        foreach(msg -> println(stderr, "FAIL: ", msg), failures)
        println(stderr, "FAIL: dependency checker self-test")
        exit(1)
    end
end

# ---------------------------------------------------------------------------

function main(args)
    root = normpath(joinpath(@__DIR__, ".."))
    graph_path = nothing
    upstream_dir = nothing
    upstream_set = false
    strict = false
    allow_missing_changes = false
    self_test = false
    i = 1
    while i <= length(args)
        arg = args[i]
        if arg == "--root"
            i <= length(args) - 1 || error("--root requires a path")
            root = normpath(args[i + 1]); i += 1
        elseif arg == "--graph"
            i <= length(args) - 1 || error("--graph requires a path")
            graph_path = normpath(args[i + 1]); i += 1
        elseif arg == "--upstream"
            i <= length(args) - 1 || error("--upstream requires a path")
            upstream_dir = normpath(args[i + 1]); upstream_set = true; i += 1
        elseif arg == "--no-upstream"
            upstream_dir = nothing; upstream_set = true
        elseif arg == "--strict"
            strict = true
        elseif arg == "--allow-missing-changes"
            allow_missing_changes = true
        elseif arg == "--self-test"
            self_test = true
        else
            error("unknown argument: $(arg)")
        end
        i += 1
    end

    if !upstream_set
        candidate = joinpath(root, ".upstream")
        upstream_dir = isdir(candidate) ? candidate : nothing
    end

    self_test && (run_self_test(); return nothing)

    graph_file = graph_path === nothing ? joinpath(root, DEFAULT_GRAPH) : graph_path
    violations = check(root; graph_path = graph_file, upstream_dir = upstream_dir,
                       strict = strict, allow_missing_changes = allow_missing_changes)
    if isempty(violations)
        graph = TOML.parsefile(graph_file)
        packages = get(graph, "packages", Dict{String,Any}())
        edge_count = sum(length(string_list(get(e, "deps", String[]))) +
                         length(string_list(get(e, "weakdeps", String[])))
                         for (_, e) in packages)
        upstream = upstream_dir === nothing ? "skipped (no .upstream)" : "verified at $(upstream_dir)"
        println("OK: package dependencies clean (",
                length(packages), " packages, ", edge_count, " internal edges, ",
                length(get(graph, "deviations", Any[])), " deviations); upstream: ", upstream)
        return nothing
    end
    foreach(entry -> println(stderr, "FAIL: ", entry), violations)
    println(stderr, "FAIL: package dependency check (", length(violations), " violations)")
    exit(1)
end

main(ARGS)
