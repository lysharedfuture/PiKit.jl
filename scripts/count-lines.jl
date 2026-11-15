#!/usr/bin/env julia
# Count non-empty Julia code lines per package and category.
#
#   julia --startup-file=no scripts/count-lines.jl
#   julia --startup-file=no scripts/count-lines.jl --format json
#
# "Non-empty" means a line whose stripped text is non-empty; comments and
# docstrings are included. Generated/build/vendor directories are skipped.

const SKIP_DIRS = Set([".git", ".upstream", "node_modules", "build", "changes"])
const PACKAGES = ["PiAISDK", "PiAgentCore", "PiCodingAgent", "PiDurable", "PiKit"]
const KIND_ORDER = ["src", "test", "tooling"]

struct Stats
    files::Int
    lines::Int
end
Stats() = Stats(0, 0)

function add!(a::Stats, b::Stats)
    return Stats(a.files + b.files, a.lines + b.lines)
end

function count_file!(s::Stats, path::AbstractString)
    text = read(path, String)
    lines = count(l -> !isempty(strip(l)), split(text, '\n'))
    return Stats(s.files + 1, s.lines + lines)
end

function count_tree(root::AbstractString; predicate)
    stats = Stats()
    isdir(root) || return stats
    for (dir, dirs, files) in walkdir(root)
        filter!(d -> !(d in SKIP_DIRS), dirs)
        for name in files
            endswith(name, ".jl") || continue
            path = joinpath(dir, name)
            predicate(path) || continue
            stats = add!(stats, count_file!(Stats(), path))
        end
    end
    return stats
end

function package_stats(root::AbstractString, package::AbstractString)
    pkgdir = package == "PiKit" ? root : joinpath(root, package)
    src = Stats()
    test = Stats()
    tooling = Stats()
    if package == "PiKit"
        src = add!(src, count_tree(joinpath(pkgdir, "src"); predicate=p -> true))
        test = add!(test, count_tree(joinpath(pkgdir, "test"); predicate=p -> true))
        tooling = add!(tooling, count_tree(joinpath(pkgdir, "scripts"); predicate=p -> endswith(p, ".jl")))
        makefile = joinpath(pkgdir, "docs", "make.jl")
        isfile(makefile) && (tooling = add!(tooling, count_file!(Stats(), makefile)))
    else
        src = count_tree(joinpath(pkgdir, "src"); predicate=p -> true)
        ext = joinpath(pkgdir, "ext")
        src = add!(src, count_tree(ext; predicate=p -> true))
        test = count_tree(joinpath(pkgdir, "test"); predicate=p -> true)
    end
    return Dict("src" => src, "test" => test, "tooling" => tooling)
end

function collect_all(root::AbstractString)
    return Dict(pkg => package_stats(root, pkg) for pkg in PACKAGES)
end

function print_markdown(all)
    println("| Package | Source | Tests | Tooling | Total |")
    println("|---|---:|---:|---:|---:|")
    totals = Dict(k => Stats() for k in KIND_ORDER)
    grand = Stats()
    for pkg in PACKAGES
        row = all[pkg]
        total = Stats()
        for k in KIND_ORDER
            total = add!(total, row[k])
            totals[k] = add!(totals[k], row[k])
        end
        grand = add!(grand, total)
        println("| `", pkg, "` | ", row["src"].lines, " | ", row["test"].lines,
                " | ", row["tooling"].lines, " | ", total.lines, " |")
    end
    println("| **Total** | **", totals["src"].lines, "** | **", totals["test"].lines,
            "** | **", totals["tooling"].lines, "** | **", grand.lines, "** |")
    println()
    println("Files: ", grand.files, " (src ", totals["src"].files,
            ", tests ", totals["test"].files, ", tooling ", totals["tooling"].files, ")")
end

function print_tsv(all)
    println("package\tkind\tfiles\tnonempty_lines")
    for pkg in PACKAGES, k in KIND_ORDER
        s = all[pkg][k]
        println(pkg, "\t", k, "\t", s.files, "\t", s.lines)
    end
end

function json_escape(s::AbstractString)
    return replace(s, '\\' => "\\\\", '"' => "\\\"", '\n' => "\\n")
end

function print_json(all)
    print("{")
    first_pkg = true
    for pkg in PACKAGES
        first_pkg || print(",")
        first_pkg = false
        print("\"", json_escape(pkg), "\":{")
        first_kind = true
        for k in KIND_ORDER
            first_kind || print(",")
            first_kind = false
            s = all[pkg][k]
            print("\"", k, "\":{\"files\":", s.files, ",\"lines\":", s.lines, "}")
        end
        print("}")
    end
    println("}")
end

function main(args)
    root = normpath(joinpath(@__DIR__, ".."))
    format = "markdown"
    i = 1
    while i <= length(args)
        arg = args[i]
        if arg == "--root"
            i < length(args) || error("--root requires a path")
            root = normpath(args[i + 1])
            i += 1
        elseif arg == "--format"
            i < length(args) || error("--format requires markdown|tsv|json")
            format = args[i + 1]
            i += 1
        elseif arg in ("-h", "--help")
            println("Usage: julia scripts/count-lines.jl [--root DIR] [--format markdown|tsv|json]")
            return
        else
            error("unknown argument: $arg")
        end
        i += 1
    end
    format in ("markdown", "tsv", "json") || error("invalid format: $format")
    all = collect_all(root)
    if format == "markdown"
        print_markdown(all)
    elseif format == "tsv"
        print_tsv(all)
    else
        print_json(all)
    end
end

main(ARGS)
