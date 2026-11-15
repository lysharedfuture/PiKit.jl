# Format assertion functions. Pass `PiSchema.formats` to `compile` to enable
# them; without it `format` is an annotation.

function _valid_date(text::AbstractString)
    m = match(r"^([0-9]{4})-([0-9]{2})-([0-9]{2})\z", text)
    m === nothing && return false
    year, month, day = Base.parse(Int, m.captures[1]), Base.parse(Int, m.captures[2]), Base.parse(Int, m.captures[3])
    1 <= month <= 12 || return false
    days = if month == 2
        (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
    elseif month in (4, 6, 9, 11)
        30
    else
        31
    end
    return 1 <= day <= days
end

function _valid_time(text::AbstractString)
    m = match(r"^([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.[0-9]+)?(?:[Zz]|[+-]([0-9]{2}):([0-9]{2}))\z", text)
    m === nothing && return false
    hour, minute, second = Base.parse(Int, m.captures[1]), Base.parse(Int, m.captures[2]), Base.parse(Int, m.captures[3])
    hour <= 23 || return false
    minute <= 59 || return false
    second <= 60 || return false
    if m.captures[4] !== nothing
        offset_hour = Base.parse(Int, m.captures[4])
        offset_minute = Base.parse(Int, m.captures[5])
        offset_hour <= 23 || return false
        offset_minute <= 59 || return false
        if second == 60
            offset_sign = occursin('+', text) ? '+' : '-'
            utc_minutes = hour * 60 + minute - (offset_sign == '+' ? 1 : -1) * (offset_hour * 60 + offset_minute)
            mod(utc_minutes, 1440) == 23 * 60 + 59 || return false
        end
    elseif second == 60
        hour == 23 && minute == 59 || return false
    end
    return true
end

function _valid_date_time(text::AbstractString)
    parts = split(text, r"[Tt]"; limit = 2)
    length(parts) == 2 || return false
    return _valid_date(parts[1]) && _valid_time(parts[2])
end

function _valid_duration(text::AbstractString)
    m = match(r"^P(?:([0-9]+)Y)?(?:([0-9]+)M)?(?:([0-9]+)W)?(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+)S)?)?\z", text)
    m === nothing && return false
    captures = [c === nothing ? nothing : Base.parse(BigInt, c) for c in m.captures]
    any(!isnothing, captures) || return false
    years, months, weeks, days, hours, minutes, seconds = captures
    weeks !== nothing && (years !== nothing || months !== nothing || days !== nothing ||
                          hours !== nothing || minutes !== nothing || seconds !== nothing) && return false
    years !== nothing && days !== nothing && months === nothing && return false
    hours !== nothing && seconds !== nothing && minutes === nothing && return false
    return true
end

function _valid_dot_atom(text::AbstractString)
    isempty(text) && return false
    startswith(text, ".") || endswith(text, ".") || occursin("..", text) && return false
    return occursin(r"^[A-Za-z0-9!#\$%&'*+/=?^_`{|}~.-]+\z", text)
end

function _valid_local_part(text::AbstractString)
    if startswith(text, "\"")
        endswith(text, "\"") && length(text) >= 2 || return false
        body = chop(text; head = 1, tail = 1)
        return !occursin(r"(?<!\\)[\r\n]", body)
    end
    return _valid_dot_atom(text)
end

function _valid_email_domain(text::AbstractString)
    if startswith(text, "[") && endswith(text, "]")
        literal = text[2:end-1]
        startswith(lowercase(literal), "ipv6:") && return _valid_ipv6(literal[6:end])
        return _valid_ipv4(literal)
    end
    return _valid_hostname(text)
end

function _valid_email(text::AbstractString)
    occursin('@', text) || return false
    local_part, domain = split(text, '@'; limit = 2)
    _valid_local_part(local_part) || return false
    return _valid_email_domain(domain)
end

function _valid_idn_email(text::AbstractString)
    occursin('@', text) || return false
    local_part, domain = split(text, '@'; limit = 2)
    isempty(local_part) && return false
    occursin(r"\s", text) && return false
    if startswith(domain, "[") && endswith(domain, "]")
        return _valid_email_domain(domain)
    end
    occursin(r"^[A-Za-z0-9.-]+\z", domain) || return false
    return _valid_hostname(domain)
end

function _valid_hostname(text::AbstractString)
    isempty(text) && return false
    length(text) <= 253 || return false
    endswith(text, ".") && return false
    for label in split(text, '.')
        isempty(label) && return false
        length(label) <= 63 || return false
        (startswith(label, "-") || endswith(label, "-")) && return false
        occursin(r"^[A-Za-z0-9-]+\z", label) || return false
    end
    return true
end

function _valid_ipv4(text::AbstractString)
    parts = split(text, '.')
    length(parts) == 4 || return false
    for part in parts
        occursin(r"^(0|[1-9][0-9]{0,2})\z", part) || return false
        Base.parse(Int, part) <= 255 || return false
    end
    return true
end

function _valid_ipv6(text::AbstractString)
    isempty(text) && return false
    # A trailing IPv4 piece counts as two 16-bit groups.
    if occursin('.', text)
        index = findlast(':', text)
        index === nothing && return false
        prefix = text[1:index]
        ipv4 = text[index+1:end]
        _valid_ipv4(ipv4) || return false
        text = prefix * "0:0"
    end
    occurrences = count(==(':'), text)
    occurrences <= 7 || return false
    if occursin("::", text)
        occursin(r"::.*::", text) && return false
        left, right = split(text, "::"; limit = 2)
        left_groups = isempty(left) ? String[] : split(left, ':')
        right_groups = isempty(right) ? String[] : split(right, ':')
        length(left_groups) + length(right_groups) <= 7 || return false
        groups = vcat(left_groups, right_groups)
    else
        groups = split(text, ':')
        length(groups) == 8 || return false
    end
    for group in groups
        occursin(r"^[0-9A-Fa-f]{1,4}\z", group) || return false
    end
    return true
end

function _valid_uri_reference(text::AbstractString)
    occursin(r"\s", text) && return false
    occursin(r"[^\x00-\x7f]", text) && return false
    occursin(r"[\x00-\x1f\x7f\"<>\\^`{|}]", text) && return false
    for m in eachmatch(r"%(..)", text)
        occursin(r"^[0-9A-Fa-f]{2}\z", m.captures[1]) || return false
    end
    occursin(r"%(?![0-9A-Fa-f]{2})", text) && return false
    if startswith(text, "//")
        authority = split(text[3:end], '/'; limit = 2)[1]
        m = match(r"^[^/?#]*?:([0-9]+)$", authority)
        if m !== nothing
            return occursin(r"^(0|[1-9][0-9]*)\z", m.captures[1])
        end
    end
    return true
end

function _valid_uri(text::AbstractString)
    _valid_uri_reference(text) || return false
    return occursin(r"^[A-Za-z][A-Za-z0-9+.-]*:", text)
end

function _valid_uri_template(text::AbstractString)
    occursin(r"\s", text) && return false
    occursin(r"[\x00-\x1f\x7f\"<>\\^`|]", text) && return false
    rest = text
    for m in eachmatch(r"\{([^}]*)\}", text)
        body = m.captures[1]
        isempty(body) && return false
        body = something(match(r"^[+#./;?&=,!@|](.*)$", body), match(r"^(.*)$", body)).captures[1]
        isempty(body) && return false
        for variable in split(body, ',')
            occursin(r"^[A-Za-z0-9_%][A-Za-z0-9_.%]*(\*|:[0-9]{1,4}|\*:[0-9]{1,4})?\z", variable) || return false
            name = replace(variable, r"(\*|:[0-9]{1,4}|\*:[0-9]{1,4})\z" => "")
            (startswith(name, ".") || endswith(name, ".") || occursin("..", name)) && return false
            for m in eachmatch(r"%(..)", name)
                occursin(r"^[0-9A-Fa-f]{2}\z", m.captures[1]) || return false
            end
            occursin(r"%(?![0-9A-Fa-f]{2})", name) && return false
            prefix_match = match(r":([0-9]{1,4})\z", variable)
            if prefix_match !== nothing
                prefix = prefix_match.captures[1]
                length(prefix) > 1 && startswith(prefix, "0") && return false
                prefix == "0" && return false
            end
        end
        rest = replace(rest, m.match => ""; count = 1)
    end
    occursin(r"[{}]", rest) && return false
    for m in eachmatch(r"%(..)", rest)
        occursin(r"^[0-9A-Fa-f]{2}\z", m.captures[1]) || return false
    end
    occursin(r"%(?![0-9A-Fa-f]{2})", rest) && return false
    return true
end

function _valid_json_pointer(text::AbstractString)
    return text == "" || occursin(r"^(/([^~/]|~[01])*)*\z", text)
end

function _valid_relative_json_pointer(text::AbstractString)
    return occursin(r"^(0|[1-9][0-9]*)(#|(/([^~/]|~[01])*)*)\z", text)
end

function _valid_regex(text::AbstractString)
    occursin(r"\\a", text) && return false
    occursin(r"\(\?P[<=]|\(\?#|\(\?[imsx]+\)", text) && return false
    try
        Regex(text)
        return true
    catch
        return false
    end
end

"""
    formats

`name => predicate` dictionary for JSON Schema `format` assertions. Pass it as
`compile(schema; formats = PiSchema.formats)`.
"""
const formats = Dict{String,Function}(
    "date" => _valid_date,
    "time" => _valid_time,
    "date-time" => _valid_date_time,
    "duration" => _valid_duration,
    "email" => _valid_email,
    "idn-email" => _valid_idn_email,
    "hostname" => _valid_hostname,
    "idn-hostname" => _valid_hostname,
    "ipv4" => _valid_ipv4,
    "ipv6" => _valid_ipv6,
    "uri" => _valid_uri,
    "iri" => _valid_uri,
    "uri-reference" => _valid_uri_reference,
    "iri-reference" => _valid_uri_reference,
    "uri-template" => _valid_uri_template,
    "uuid" => text -> occursin(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\z", text),
    "regex" => _valid_regex,
    "json-pointer" => _valid_json_pointer,
    "relative-json-pointer" => _valid_relative_json_pointer,
)
