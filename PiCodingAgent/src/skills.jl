const LOG_TAG = "coding_skills"

const SKILL_MAX_NAME_LENGTH = 64
const SKILL_MAX_DESCRIPTION_LENGTH = 1024
const SKILL_IGNORE_FILES = (".ignore", ".fdignore")

"""
    Skill(name, description, file_path, base_dir, source, disable_model_invocation, body)

One loaded Agent Skill.
"""
struct Skill
    name::String
    description::String
    file_path::String
    base_dir::String
    source::String
    disable_model_invocation::Bool
    body::String
end

"""
    SkillDiagnostic(kind, message, path, winner)

Warning or collision produced while loading skills.
"""
struct SkillDiagnostic
    kind::Symbol
    message::String
    path::String
    winner::Union{Nothing,String}
end

function _parse_frontmatter(text::String)
    startswith(text, "---") || return (Dict{String,Any}(), text)
    lines = split(text, '\n')
    isempty(lines) && return (Dict{String,Any}(), text)
    startswith(lines[1], "---") || return (Dict{String,Any}(), text)
    closing = findfirst(i -> i > 1 && strip(lines[i]) == "---", eachindex(lines))
    closing === nothing && return (Dict{String,Any}(), text)
    data = Dict{String,Any}()
    for line in lines[2:closing-1]
        isempty(strip(line)) && continue
        startswith(strip(line), "#") && continue
        m = match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line)
        m === nothing && continue
        key, raw = String(m.captures[1]), strip(String(m.captures[2]))
        if raw in ("true", "false")
            data[key] = raw == "true"
        elseif startswith(raw, "\"") && endswith(raw, "\"")
            data[key] = unescape_string(raw[2:end-1])
        elseif startswith(raw, "'") && endswith(raw, "'")
            data[key] = String(raw[2:end-1])
        else
            data[key] = String(raw)
        end
    end
    body = join(lines[closing+1:end], "\n")
    return (data, body)
end

function _valid_skill_name(name::String)
    errors = String[]
    length(name) > SKILL_MAX_NAME_LENGTH && push!(errors, "name exceeds $(SKILL_MAX_NAME_LENGTH) characters")
    occursin(r"^[a-z0-9-]+$", name) || push!(errors, "name must contain lowercase a-z, 0-9, hyphens only")
    (startswith(name, "-") || endswith(name, "-")) && push!(errors, "name must not start or end with a hyphen")
    occursin("--", name) && push!(errors, "name must not contain consecutive hyphens")
    return errors
end

function _skill_from_file(path::String, source::String, diagnostics)
    text = try
        read(path, String)
    catch err
        push!(diagnostics, SkillDiagnostic(:warning, "failed to read skill file: $(sprint(showerror, err))", path, nothing))
        return nothing
    end
    frontmatter, body = _parse_frontmatter(text)
    description = get(frontmatter, "description", nothing)
    has_description = description isa AbstractString && !isempty(strip(description))
    is_declared = basename(path) == "SKILL.md"
    if !has_description
        is_declared && push!(diagnostics, SkillDiagnostic(:warning, "description is required", path, nothing))
        return nothing
    end
    if length(description) > SKILL_MAX_DESCRIPTION_LENGTH
        push!(diagnostics, SkillDiagnostic(:warning,
            "description exceeds $(SKILL_MAX_DESCRIPTION_LENGTH) characters", path, nothing))
    end
    frontmatter_name = get(frontmatter, "name", nothing)
    name = frontmatter_name isa AbstractString && !isempty(strip(frontmatter_name)) ?
           String(frontmatter_name) :
           (is_declared ? basename(dirname(path)) : first(splitext(basename(path))))
    for error in _valid_skill_name(name)
        push!(diagnostics, SkillDiagnostic(:warning, error, path, nothing))
    end
    base_dir = dirname(path)
    return Skill(name, String(description), abspath(path), abspath(base_dir), source,
                 get(frontmatter, "disable-model-invocation", false) === true, body)
end

function _skill_ignore_matchers(root::String)
    git = IgnoreMatcher(root)
    sources = Tuple{String,String}[]
    try
        for (dir, dirs, files) in walkdir(root)
            filter!(d -> d != ".git" && !startswith(d, "."), dirs)
            rel = relpath(dir, root)
            prefix = rel == "." ? "" : replace(rel, '\\' => '/')
            for name in SKILL_IGNORE_FILES
                path = joinpath(dir, name)
                isfile(path) || continue
                push!(sources, (prefix, read(path, String)))
            end
        end
    catch err
        @debug "skill ignore scan failed" _group=LOG_TAG root=root exception=(err, catch_backtrace())
    end
    extra = isempty(sources) ? nothing : IgnoreMatcher(root, sources)
    return git, extra
end

function _skill_ignored(matchers, rel::String, is_dir::Bool)
    git, extra = matchers
    rel = replace(rel, '\\' => '/')
    isempty(rel) && return false
    isignored(git, rel, is_dir) && return true
    extra === nothing && return false
    return isignored(extra, rel, is_dir)
end

function _scan_skills_dir(dir::String, source::String, diagnostics, seen_paths, matchers,
                          include_root_files::Bool=true, root::String=dir)
    isdir(dir) || return Skill[]
    islink(dir) && (dir = realpath(dir))
    rel = root == dir ? "" : replace(relpath(dir, root), '\\' => '/')
    # A directory with SKILL.md is one skill; do not recurse into it.
    skill_file = joinpath(dir, "SKILL.md")
    if isfile(skill_file)
        real = try realpath(skill_file) catch; skill_file end
        real in seen_paths && return Skill[]
        push!(seen_paths, real)
        skill = _skill_from_file(skill_file, source, diagnostics)
        return skill === nothing ? Skill[] : Skill[skill]
    end
    skills = Skill[]
    entries = try
        readdir(dir; join=false)
    catch err
        @debug "skill directory unreadable" _group=LOG_TAG dir=dir exception=(err, catch_backtrace())
        return skills
    end
    for name in entries
        startswith(name, ".") && continue
        name == "node_modules" && continue
        path = joinpath(dir, name)
        is_directory = isdir(path) || (islink(path) && isdir(try realpath(path) catch; path end))
        rel_path = replace(relpath(path, root), '\\' => '/')
        _skill_ignored(matchers, rel_path, is_directory) && continue
        if is_directory
            append!(skills, _scan_skills_dir(path, source, diagnostics, seen_paths,
                                             matchers, false, root))
        elseif include_root_files && endswith(lowercase(name), ".md")
            real = try realpath(path) catch; path end
            real in seen_paths && continue
            push!(seen_paths, real)
            skill = _skill_from_file(path, source, diagnostics)
            skill === nothing || push!(skills, skill)
        end
    end
    return skills
end

function _skill_source_entries(cwd::String, agent_dir::String, skill_paths, settings::AbstractDict)
    sources = Tuple{String,String,Bool}[]
    defaults = [
        (joinpath(cwd, ".pi", "skills"), "project"),
        (joinpath(agent_dir, "skills"), "user"),
        (joinpath(cwd, ".agents", "skills"), "agents"),
        (joinpath(homedir(), ".agents", "skills"), "agents"),
    ]
    for (path, source) in defaults
        push!(sources, (path, source, true))
    end
    skills_settings = get(settings, "skills", nothing)
    if skills_settings isa AbstractVector
        for entry in skills_settings
            entry isa AbstractString && push!(sources, (String(entry), "settings", true))
        end
    elseif skills_settings isa AbstractDict
        for entry in get(skills_settings, "sources", Any[])
            entry isa AbstractString && push!(sources, (String(entry), "settings", true))
            if entry isa AbstractDict && get(entry, "path", nothing) isa AbstractString
                push!(sources, (String(entry["path"]), String(get(entry, "source", "settings")),
                                get(entry, "enabled", true) !== false))
            end
        end
    end
    packages = get(settings, "packages", nothing)
    if packages isa AbstractVector
        for package in packages
            package isa AbstractDict || continue
            get(package, "enabled", true) === false && continue
            skill_path = get(package, "skills", nothing)
            skill_path isa AbstractString && push!(sources, (skill_path, "package", true))
        end
    elseif packages isa AbstractDict
        for (_, package) in packages
            package isa AbstractDict || continue
            get(package, "enabled", true) === false && continue
            skill_path = get(package, "skills", nothing)
            skill_path isa AbstractString && push!(sources, (skill_path, "package", true))
        end
    end
    for path in skill_paths
        push!(sources, (String(path), "path", true))
    end
    return sources
end

"""
    load_skills(cwd; agent_dir=default_agent_dir(), skill_paths=String[],
                include_defaults=true, settings=Dict()) -> (skills, diagnostics)

Discover Agent Skills from project/user/agents directories, explicit paths,
settings sources and enabled packages. Symlink-resolved duplicates load once;
same-name collisions keep the first source and produce a diagnostic.
"""
function load_skills(cwd::String; agent_dir::String=default_agent_dir(),
                     skill_paths=String[], include_defaults::Bool=true,
                     settings::AbstractDict=Dict{String,Any}())
    skills = Skill[]
    diagnostics = SkillDiagnostic[]
    seen_names = Dict{String,Skill}()
    seen_paths = Set{String}()
    for (path, source, enabled) in _skill_source_entries(cwd, agent_dir, skill_paths, settings)
        enabled || continue
        include_defaults || source ∉ ("project", "user", "agents") || continue
        resolved = isabspath(path) ? path : joinpath(cwd, path)
        if !ispath(resolved)
            source in ("path",) &&
                push!(diagnostics, SkillDiagnostic(:warning, "skill path does not exist", resolved, nothing))
            continue
        end
        roots = if isdir(resolved)
            [resolved]
        elseif isfile(resolved) && endswith(lowercase(resolved), ".md")
            [dirname(resolved)]
        else
            push!(diagnostics, SkillDiagnostic(:warning, "skill path is not a markdown file or directory", resolved, nothing))
            String[]
        end
        for root in roots
            matchers = _skill_ignore_matchers(root)
            found = if isfile(resolved) && endswith(lowercase(resolved), ".md")
                skill = _skill_from_file(resolved, source, diagnostics)
                skill === nothing ? Skill[] : Skill[skill]
            else
                _scan_skills_dir(root, source, diagnostics, seen_paths, matchers, true, root)
            end
            for skill in found
                if haskey(seen_names, skill.name)
                    push!(diagnostics, SkillDiagnostic(:collision,
                        "name \"$(skill.name)\" collision", skill.file_path,
                        seen_names[skill.name].file_path))
                    continue
                end
                seen_names[skill.name] = skill
                push!(skills, skill)
            end
        end
    end
    # settings enabled/override
    skills_settings = get(settings, "skills", nothing)
    if skills_settings isa AbstractDict
        enabled_map = get(skills_settings, "enabled", Dict{String,Any}())
        override_map = get(skills_settings, "override", Dict{String,Any}())
        filtered = Skill[]
        for skill in skills
            enabled = true
            if enabled_map isa AbstractDict && haskey(enabled_map, skill.name)
                value = enabled_map[skill.name]
                enabled = value isa Bool ? value : get(value, "enabled", true) !== false
            end
            override = override_map isa AbstractDict ? get(override_map, skill.name, nothing) : nothing
            if override isa AbstractDict
                enabled = get(override, "enabled", enabled) !== false
                disabled = get(override, "disable-model-invocation",
                               skill.disable_model_invocation) === true
                skill = Skill(skill.name, skill.description, skill.file_path, skill.base_dir,
                              skill.source, disabled, skill.body)
            end
            enabled && push!(filtered, skill)
        end
        skills = filtered
    end
    return skills, diagnostics
end

function _escape_xml(text::AbstractString)
    return replace(String(text), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;",
                   "\"" => "&quot;", "'" => "&apos;")
end

"""Format visible skills as `<available_skills>`; disabled skills are omitted."""
function format_skills_for_prompt(skills::AbstractVector)
    visible = [s for s in skills if !s.disable_model_invocation]
    isempty(visible) && return ""
    lines = String[
        "The following skills provide specialized instructions for specific tasks.",
        "Use the read tool to load a skill's file when the task matches its description.",
        "Resolve relative paths against the skill's directory (parent of SKILL.md).",
        "",
        "<available_skills>",
    ]
    for skill in visible
        push!(lines, "  <skill>")
        push!(lines, "    <name>$(_escape_xml(skill.name))</name>")
        push!(lines, "    <description>$(_escape_xml(skill.description))</description>")
        push!(lines, "    <location>$(_escape_xml(skill.file_path))</location>")
        push!(lines, "  </skill>")
    end
    push!(lines, "</available_skills>")
    return join(lines, "\n")
end

"""
    expand_skill_prompt(s, text) -> String

Expand `/skill:<name> [args]` into a `<skill>` block with the skill body (no
frontmatter). Unknown skills return the original text.
"""
function expand_skill_prompt(s, text::AbstractString)
    m = match(r"^\s*/skill:([a-z0-9-]+)(?:\s+(.*))?$"s, text)
    m === nothing && return String(text)
    name = String(m.captures[1])
    args = m.captures[2] === nothing ? "" : String(m.captures[2])
    skill = findfirst(x -> x.name == name, s.skills)
    skill === nothing && return String(text)
    sk = s.skills[skill]
    block = "<skill name=\"$(_escape_xml(sk.name))\" location=\"$(_escape_xml(sk.file_path))\">\n" *
            sk.body * "\n</skill>"
    return isempty(args) ? block : block * "\n\n" * args
end
