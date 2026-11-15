#!/usr/bin/env julia
# Count non-empty Julia lines and non-empty, non-comment code lines.
#
#   julia --startup-file=no scripts/count-lines.jl
#   julia --startup-file=no scripts/count-lines.jl --format json
#   julia --startup-file=no scripts/count-lines.jl --record docs/src/code-stats.md
#
# "Non-empty" means a line whose stripped text is non-empty. "Code" excludes
# blank lines, comment-only lines and `#= ... =#` blocks; inline trailing
# comments still count as code. Docstrings and multi-line strings count as code.
# Only Julia (.jl) files are counted; generated/build/vendor directories are skipped.

using Dates

const SKIP_DIRS = Set([".git", ".upstream", "node_modules", "build", "changes"])
const PACKAGES = ["PiSchema", "PiTelemetry", "PiAISDK", "PiAgentCore", "PiDurable",
                  "PiMCP", "PiCodingAgent", "PiKit"]
const KIND_ORDER = ["src", "test", "tooling"]
const HISTORY_MARKER = "<!-- count-lines:history -->"

struct Stats
    files::Int
    nonempty::Int
    code::Int
end
Stats() = Stats(0, 0, 0)

function add!(a::Stats, b::Stats)
    return Stats(a.files + b.files, a.nonempty + b.nonempty, a.code + b.code)
end

# Classify each physical line. This is a deliberately small lexer: it tracks
# nested `#= =#` blocks and multi-line strings so comment-looking text inside a
# string is not mistaken for a comment.
function count_code_lines(lines)
    code = 0
    block_depth = 0
    in_triple = false
    for raw in lines
        line = raw
        has_code = false
        i = firstindex(line)
        while i <= lastindex(line)
            if block_depth > 0
                if startswith(line[i:end], "#=")
                    block_depth += 1
                    i = nextind(line, i, 2)
                    continue
                elseif startswith(line[i:end], "=#")
                    block_depth -= 1
                    i = nextind(line, i, 2)
                    continue
                end
                i = nextind(line, i)
                continue
            end
            if in_triple
                found = findnext("\"\"\"", line, i)
                j = found === nothing ? nothing : first(found)
                if j === nothing
                    isempty(strip(line)) || (has_code = true)
                    i = lastindex(line) + 1
                    continue
                else
                    has_code = true
                    in_triple = false
                    i = nextind(line, j, 3)
                    continue
                end
            end
            c = line[i]
            if isspace(c)
                i = nextind(line, i)
                continue
            elseif startswith(line[i:end], "#=")
                block_depth += 1
                i = nextind(line, i, 2)
                continue
            elseif c == '#'
                break
            elseif startswith(line[i:end], "\"\"\"")
                has_code = true
                in_triple = true
                i = nextind(line, i, 3)
                continue
            elseif c == '"'
                has_code = true
                i = nextind(line, i)
                while i <= lastindex(line)
                    ch = line[i]
                    if ch == '\\'
                        i = nextind(line, i)
                        i <= lastindex(line) && (i = nextind(line, i))
                    elseif ch == '"'
                        i = nextind(line, i)
                        break
                    else
                        i = nextind(line, i)
                    end
                end
                continue
            elseif c == '\''
                has_code = true
                i = nextind(line, i)
                while i <= lastindex(line)
                    ch = line[i]
                    if ch == '\\'
                        i = nextind(line, i)
                        i <= lastindex(line) && (i = nextind(line, i))
                    elseif ch == '\''
                        i = nextind(line, i)
                        break
                    else
                        i = nextind(line, i)
                    end
                end
                continue
            else
                has_code = true
                i = nextind(line, i)
            end
        end
        has_code && (code += 1)
    end
    return code
end

function count_file!(path::AbstractString)
    text = read(path, String)
    lines = split(text, '\n')
    nonempty = count(l -> !isempty(strip(l)), lines)
    return Stats(1, nonempty, count_code_lines(lines))
end

function count_tree(root::AbstractString; predicate=p -> true)
    stats = Stats()
    isdir(root) || return stats
    for (dir, dirs, files) in walkdir(root)
        filter!(d -> !(d in SKIP_DIRS), dirs)
        for name in files
            endswith(name, ".jl") || continue
            path = joinpath(dir, name)
            predicate(path) && (stats = add!(stats, count_file!(path)))
        end
    end
    return stats
end

function package_stats(root::AbstractString, package::AbstractString)
    pkgdir = package == "PiKit" ? root : joinpath(root, package)
    if package == "PiKit"
        src = count_tree(joinpath(pkgdir, "src"))
        test = count_tree(joinpath(pkgdir, "test"))
        tooling = count_tree(joinpath(pkgdir, "scripts"); predicate=p -> endswith(p, ".jl"))
        makefile = joinpath(pkgdir, "docs", "make.jl")
        isfile(makefile) && (tooling = add!(tooling, count_file!(makefile)))
    else
        src = count_tree(joinpath(pkgdir, "src"))
        src = add!(src, count_tree(joinpath(pkgdir, "ext")))
        test = count_tree(joinpath(pkgdir, "test"))
        tooling = Stats()
    end
    return Dict("src" => src, "test" => test, "tooling" => tooling)
end

collect_all(root::AbstractString) = Dict(pkg => package_stats(root, pkg) for pkg in PACKAGES)

function markdown_table(all)
    io = IOBuffer()
    println(io, "| Package | Kind | Files | Non-empty | Code |")
    println(io, "|---|---|---:|---:|---:|")
    totals = Dict(k => Stats() for k in KIND_ORDER)
    grand = Stats()
    for pkg in PACKAGES
        pkg_total = Stats()
        for k in KIND_ORDER
            s = all[pkg][k]
            println(io, "| `", pkg, "` | ", k, " | ", s.files, " | ", s.nonempty, " | ", s.code, " |")
            totals[k] = add!(totals[k], s)
            pkg_total = add!(pkg_total, s)
        end
        println(io, "| `", pkg, "` | **total** | ", pkg_total.files, " | ", pkg_total.nonempty, " | ", pkg_total.code, " |")
        grand = add!(grand, pkg_total)
    end
    for k in KIND_ORDER
        println(io, "| **Total** | ", k, " | ", totals[k].files, " | ", totals[k].nonempty, " | ", totals[k].code, " |")
    end
    println(io, "| **Total** | **all** | **", grand.files, "** | **", grand.nonempty, "** | **", grand.code, "** |")
    return String(take!(io))
end

function print_tsv(all)
    println("package\tkind\tfiles\tnonempty\tcode")
    for pkg in PACKAGES, k in KIND_ORDER
        s = all[pkg][k]
        println(pkg, "\t", k, "\t", s.files, "\t", s.nonempty, "\t", s.code)
    end
end

json_escape(s::AbstractString) = replace(s, '\\' => "\\\\", '"' => "\\\"", '\n' => "\\n")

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
            print("\"", k, "\":{\"files\":", s.files, ",\"nonempty\":", s.nonempty,
                  ",\"code\":", s.code, "}")
        end
        print("}")
    end
    println("}")
end

function record!(path::AbstractString, all)
    isfile(path) || error("history file not found: $path")
    text = read(path, String)
    occursin(HISTORY_MARKER, text) ||
        error("history marker not found in $path: $HISTORY_MARKER")
    timestamp = Dates.format(Dates.now(Dates.UTC), "yyyy-mm-dd HH:MM:SS") * " UTC"
    totals = Stats()
    for pkg in PACKAGES, k in KIND_ORDER
        totals = add!(totals, all[pkg][k])
    end
    block = "\n### $(timestamp)\n\n" * markdown_table(all) *
            "\nTotals: $(totals.files) files, $(totals.nonempty) non-empty lines, $(totals.code) code lines.\n"
    write(path, text * block)
    println("recorded ", timestamp, " in ", path)
end

function main(args)
    root = normpath(joinpath(@__DIR__, ".."))
    format = "markdown"
    record_path = nothing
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
        elseif arg == "--record"
            i < length(args) || error("--record requires a Markdown path")
            record_path = args[i + 1]
            i += 1
        elseif arg in ("-h", "--help")
            println("Usage: julia scripts/count-lines.jl [--root DIR] [--format markdown|tsv|json] [--record FILE]")
            return
        else
            error("unknown argument: $arg")
        end
        i += 1
    end
    format in ("markdown", "tsv", "json") || error("invalid format: $format")
    all = collect_all(root)
    record_path === nothing || record!(record_path, all)
    if format == "markdown"
        print(markdown_table(all))
    elseif format == "tsv"
        print_tsv(all)
    else
        print_json(all)
    end
end

main(ARGS)
