#!/usr/bin/env julia
# Installed-layout smoke test: build a local registry for packages not already
# registered at the current version, add the stack into a clean environment, and
# run tests from the installed tree.
#
# Run with LocalRegistry available in the active environment, e.g.
#   julia --project=@temp -e 'using Pkg; Pkg.add("LocalRegistry");
#       include("scripts/check-installed-layout.jl")'
using Pkg
using LocalRegistry
using TOML
using UUIDs

const ROOT = normpath(joinpath(@__DIR__, ".."))
const REPO = ROOT
const PACKAGES = ["PiSchema", "PiTelemetry", "PiAISDK", "PiAgentCore",
                  "PiDurable", "PiMCP", "PiCodingAgent", "PiKit"]
const allow_dirty = get(ENV, "PIKIT_ALLOW_DIRTY", "") == "1"
const GITCONFIG = Dict("user.name" => "PiKit CI",
                       "user.email" => "ci@pikit.invalid")

package_path(name) = name == "PiKit" ? ROOT : joinpath(ROOT, name)

function project_info(name)
    project = TOML.parsefile(joinpath(package_path(name), "Project.toml"))
    return UUID(project["uuid"]), VersionNumber(project["version"])
end

function registered_versions(uuid)
    versions = VersionNumber[]
    for registry in Pkg.Registry.reachable_registries()
        entry = get(registry.pkgs, uuid, nothing)
        entry === nothing && continue
        append!(versions, keys(Pkg.Registry.registry_info(registry, entry).version_info))
    end
    return versions
end

registry_parent = mktempdir()
registry_path = joinpath(registry_parent, "PiKitLocalRegistry")
create_registry(registry_path, REPO; push = false, gitconfig = GITCONFIG)
registered_local = String[]
for name in PACKAGES
    uuid, version = project_info(name)
    if version in registered_versions(uuid)
        println("SKIP: $(name) $(version) is already in a reachable registry")
        continue
    end
    path = package_path(name)
    register(path; registry = registry_path, repo = REPO, push = false,
             allow_package_dirty = allow_dirty, gitconfig = GITCONFIG)
    push!(registered_local, name)
end
Pkg.Registry.add(Pkg.RegistrySpec(path = registry_path))
println("Local registry entries: ", isempty(registered_local) ? "(none)" : join(registered_local, ", "))

env = mktempdir()
Pkg.activate(env)
Pkg.add(PACKAGES)

tested = String[]
for name in registered_local
    name == "PiKit" && continue
    Pkg.test(name)
    push!(tested, name)
end
if isempty(tested)
    println("SKIP: no package in this tree needed a local registry entry")
else
    println("OK: installed-layout Pkg.add and Pkg.test passed for ", join(tested, ", "))
end
