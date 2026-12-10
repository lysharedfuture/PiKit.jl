#!/usr/bin/env julia
# Release-readiness gate for the PiKit package stack.
#
# Kept independent of the Julia floor and TagBot token permissions by design.
#
#   julia --project=scripts scripts/check-release-readiness.jl
using TOML

const ROOT = normpath(joinpath(@__DIR__, ".."))
const PACKAGES = ["PiKit", "PiSchema", "PiTelemetry", "PiAISDK", "PiAgentCore",
                  "PiDurable", "PiMCP", "PiCodingAgent"]
const RELEASE_PAGE = joinpath(ROOT, "docs", "src", "release-0.3.0.md")

failures = String[]
function fail!(message)
    push!(failures, message)
end

package_path(name) = name == "PiKit" ? ROOT : joinpath(ROOT, name)
test_path(name) = joinpath(package_path(name), "test")

function files_under(dir::AbstractString)
    files = String[]
    isdir(dir) || return files
    for (root, _, names) in walkdir(dir)
        for name in names
            push!(files, joinpath(root, name))
        end
    end
    return files
end

# Every test file must be reachable from runtests.jl, except fixture helpers.
function reachable_tests(file::AbstractString, seen::Set{String})
    path = abspath(file)
    (path in seen || !isfile(path)) && return
    push!(seen, path)
    text = read(path, String)
    for m in eachmatch(r"include\(\s*\"([^\"]+)\"\s*\)", text)
        reachable_tests(joinpath(dirname(path), m.captures[1]), seen)
    end
end

for name in PACKAGES
    package_path(name) |> isdir || (fail!("missing package directory: $(name)"); continue)
    runtests = joinpath(test_path(name), "runtests.jl")
    isfile(runtests) || (fail!("missing test/runtests.jl: $(name)"); continue)
    seen = Set{String}()
    reachable_tests(runtests, seen)
    for file in sort(collect(files_under(test_path(name))))
        endswith(file, ".jl") || continue
        file == abspath(runtests) && continue
        occursin("/fixtures/", replace(file, '\\' => '/')) && continue
        file in seen || fail!("test file is not included from runtests.jl: $(relpath(file, ROOT))")
    end
end

# Release materials must exist and be wired into Documenter.
isfile(RELEASE_PAGE) || fail!("missing docs/src/release-0.3.0.md")
make = read(joinpath(ROOT, "docs", "make.jl"), String)
occursin("release-0.3.0.md", make) || fail!("docs/make.jl does not include release-0.3.0.md")
if isfile(RELEASE_PAGE)
    notes = read(RELEASE_PAGE, String)
    occursin(r"(?i)breaking|changelog", notes) ||
        fail!("release-0.3.0.md has no breaking/changelog notice")
    occursin("@JuliaRegistrator register", notes) ||
        fail!("release-0.3.0.md has no Registrator templates")
end

# The durable package must not claim full upstream 1.6.1 parity.
durable_text = lowercase(read(joinpath(ROOT, "PiDurable", "README.md"), String) *
                         read(joinpath(ROOT, "docs", "src", "durable.md"), String))
occursin("1.6.1 core subset", durable_text) || fail!("PiDurable docs do not say \"1.6.1 core subset\"")
occursin("signals", durable_text) || fail!("PiDurable docs do not list excluded features")

# All package versions must agree with the root version.
root_version = TOML.parsefile(joinpath(ROOT, "Project.toml"))["version"]
for name in PACKAGES
    name == "PiKit" && continue
    project = joinpath(package_path(name), "Project.toml")
    isfile(project) || (fail!("missing $(name)/Project.toml"); continue)
    version = get(TOML.parsefile(project), "version", nothing)
    version == root_version ||
        fail!("$(name) version $(repr(version)) differs from root $(repr(root_version))")
end

if isempty(failures)
    println("OK: release readiness clean ($(length(PACKAGES)) packages)")
else
    for message in failures
        println(stderr, "FAIL: ", message)
    end
    exit(1)
end
