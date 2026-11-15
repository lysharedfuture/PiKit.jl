# Official JSON-Schema-Test-Suite gate.
#
# Every vendored test runs. Tests in KNOWN_FAILURES must keep failing: when one
# starts passing the gate fails and asks for its removal. A failing test outside
# the list names the exact suite case.

const SUITE_ROOT = joinpath(HERE, "fixtures", "json-schema-test-suite")
const META_ROOT = joinpath(HERE, "fixtures", "meta-schemas")

const KNOWN_FAILURES = Set{String}([
    # custom meta-schema vocabularies are not interpreted
    "draft2020-12/vocabulary > schema that uses custom metaschema with with no validation vocabulary > no validation: invalid number, but it still validates",
    # cross-draft refs use the compile draft
    "draft2020-12/optional/cross-draft > refs to historic drafts are processed as historic drafts > first item not a string is valid",
    # float overflow edge cases
    "draft2020-12/optional/float-overflow > all integers are multiples of 0.5, if overflow is handled > valid if optional overflow handling is implemented",
    "draft7/optional/float-overflow > all integers are multiples of 0.5, if overflow is handled > valid if optional overflow handling is implemented",
    # custom meta-schema format-assertion vocabulary is not interpreted
    "draft2020-12/optional/format-assertion > schema that uses custom metaschema with format-assertion: false > format-assertion: false: invalid string",
    "draft2020-12/optional/format-assertion > schema that uses custom metaschema with format-assertion: true > format-assertion: true: invalid string",
    # ISO 8601 duration corner cases
    "draft2020-12/optional/format/duration > validation of duration strings > no time elements present",
    # ECMAScript/PCRE2 regex differences
    "draft2020-12/optional/format/ecmascript-regex > ECMA 262 lookbehind is valid, including variable width > a variable-width lookbehind (ES2018)",
    "draft2020-12/optional/format/ecmascript-regex > ECMA 262 character classes and escapes > an empty character class is valid ECMA 262",
    "draft2020-12/optional/format/ecmascript-regex > ECMA 262 character classes and escapes > a negated empty character class is valid ECMA 262",
    "draft7/optional/format/ecmascript-regex > ECMA 262 lookbehind is valid, including variable width > a variable-width lookbehind (ES2018)",
    "draft7/optional/format/ecmascript-regex > ECMA 262 character classes and escapes > an empty character class is valid ECMA 262",
    "draft7/optional/format/ecmascript-regex > ECMA 262 character classes and escapes > a negated empty character class is valid ECMA 262",
    # RFC 5322 quoted/address-literal corner cases
    "draft2020-12/optional/format/email > validation of e-mail addresses > a quoted string with a @ in the local part is valid",
    "draft2020-12/optional/format/email > validation of e-mail addresses > dot before local part is not valid",
    "draft2020-12/optional/format/email > validation of e-mail addresses > dot after local part is not valid",
    "draft2020-12/optional/format/email > validation of e-mail addresses > a non-ASCII character in a quoted pair is not valid",
    "draft7/optional/format/email > validation of e-mail addresses > a quoted string with a @ in the local part is valid",
    "draft7/optional/format/email > validation of e-mail addresses > dot before local part is not valid",
    "draft7/optional/format/email > validation of e-mail addresses > dot after local part is not valid",
    "draft7/optional/format/email > validation of e-mail addresses > a non-ASCII character in a quoted pair is not valid",
    # IDNA/Punycode label validation is not implemented
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > invalid Punycode",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > contains illegal char U+302E Hangul single dot tone mark",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Begins with a Spacing Combining Mark",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Begins with a Nonspacing Mark",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Begins with an Enclosing Mark",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Exceptions that are DISALLOWED, right-to-left chars",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Exceptions that are DISALLOWED, left-to-right chars",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with no preceding 'l'",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with nothing preceding",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with no following 'l'",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with nothing following",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Greek KERAIA not followed by Greek",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Greek KERAIA not followed by anything",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERESH not preceded by Hebrew",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERESH not preceded by anything",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERSHAYIM not preceded by Hebrew",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERSHAYIM not preceded by anything",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > KATAKANA MIDDLE DOT with no Hiragana, Katakana, or Han",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > KATAKANA MIDDLE DOT with no other characters",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > Arabic-Indic digits mixed with Extended Arabic-Indic digits",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > ZERO WIDTH JOINER not preceded by Virama",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > ZERO WIDTH JOINER not preceded by anything",
    "draft2020-12/optional/format/hostname > validation of A-label (punycode) host names > contains \"--\" in the 3rd and 4th position",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > a valid host name (example.test in Hangul)",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > invalid Punycode",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > U-label contains \"--\" in the 3rd and 4th position",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Exceptions that are PVALID, left-to-right chars",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Exceptions that are PVALID, right-to-left chars",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > MIDDLE DOT with surrounding 'l's",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Greek KERAIA followed by Greek",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Hebrew GERESH preceded by Hebrew",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Hebrew GERSHAYIM preceded by Hebrew",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Hiragana",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Katakana",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Han",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Arabic-Indic digits not mixed with Extended Arabic-Indic digits",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > Extended Arabic-Indic digits not mixed with Arabic-Indic digits",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH JOINER preceded by Virama",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH NON-JOINER preceded by Virama",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH NON-JOINER not preceded by Virama but matches regexp",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > fullwidth digits are mapped to ASCII digits",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > a zero width space is ignored by the mapping",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > the two Arabic-Indic digit blocks may appear in different labels",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > a non-NFC U-label is valid after UTS 46 normalisation",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > a label of 63 fullwidth characters is valid after mapping",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > an ACE prefix produced by the mapping step is decoded as an A-label",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > A-label that decodes to a disallowed code point is invalid",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > A-label that decodes to a Bidi rule violation is invalid",
    "draft2020-12/optional/format/idn-hostname > validation of internationalized host names > non-canonical Punycode that does not re-encode to itself is invalid",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > ideographic full stop as label separator",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > fullwidth full stop as label separator",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > halfwidth ideographic full stop as label separator",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (full stop)",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (ideographic full stop)",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (fullwidth full stop)",
    "draft2020-12/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (halfwidth ideographic full stop)",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > invalid Punycode",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > contains illegal char U+302E Hangul single dot tone mark",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Begins with a Spacing Combining Mark",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Begins with a Nonspacing Mark",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Begins with an Enclosing Mark",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Exceptions that are DISALLOWED, right-to-left chars",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Exceptions that are DISALLOWED, left-to-right chars",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with no preceding 'l'",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with nothing preceding",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with no following 'l'",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > MIDDLE DOT with nothing following",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Greek KERAIA not followed by Greek",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Greek KERAIA not followed by anything",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERESH not preceded by Hebrew",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERESH not preceded by anything",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERSHAYIM not preceded by Hebrew",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Hebrew GERSHAYIM not preceded by anything",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > KATAKANA MIDDLE DOT with no Hiragana, Katakana, or Han",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > KATAKANA MIDDLE DOT with no other characters",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > Arabic-Indic digits mixed with Extended Arabic-Indic digits",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > ZERO WIDTH JOINER not preceded by Virama",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > ZERO WIDTH JOINER not preceded by anything",
    "draft7/optional/format/hostname > validation of A-label (punycode) host names > contains \"--\" in the 3rd and 4th position",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > a valid host name (example.test in Hangul)",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > invalid Punycode",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > U-label contains \"--\" in the 3rd and 4th position",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Exceptions that are PVALID, left-to-right chars",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Exceptions that are PVALID, right-to-left chars",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > MIDDLE DOT with surrounding 'l's",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Greek KERAIA followed by Greek",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Hebrew GERESH preceded by Hebrew",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Hebrew GERSHAYIM preceded by Hebrew",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Hiragana",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Katakana",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > KATAKANA MIDDLE DOT with Han",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Arabic-Indic digits not mixed with Extended Arabic-Indic digits",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > Extended Arabic-Indic digits not mixed with Arabic-Indic digits",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH JOINER preceded by Virama",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH NON-JOINER preceded by Virama",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > ZERO WIDTH NON-JOINER not preceded by Virama but matches regexp",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > fullwidth digits are mapped to ASCII digits",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > a zero width space is ignored by the mapping",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > the two Arabic-Indic digit blocks may appear in different labels",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > a non-NFC U-label is valid after UTS 46 normalisation",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > a label of 63 fullwidth characters is valid after mapping",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > an ACE prefix produced by the mapping step is decoded as an A-label",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > A-label that decodes to a disallowed code point is invalid",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > A-label that decodes to a Bidi rule violation is invalid",
    "draft7/optional/format/idn-hostname > validation of internationalized host names > non-canonical Punycode that does not re-encode to itself is invalid",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > ideographic full stop as label separator",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > fullwidth full stop as label separator",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > halfwidth ideographic full stop as label separator",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (full stop)",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (ideographic full stop)",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (fullwidth full stop)",
    "draft7/optional/format/idn-hostname > validation of separators in internationalized host names > label too long if separator ignored (halfwidth ideographic full stop)",
    # known implementation gap
    "draft2020-12/optional/format/idn-email > validation of an internationalized e-mail addresses > a valid idn e-mail (example@example.test in Hangul)",
    "draft2020-12/optional/format/idn-email > validation of an internationalized e-mail addresses > a domain label that is not in Unicode NFC is valid",
    "draft2020-12/optional/format/idn-email > validation of an internationalized e-mail addresses > a C1 control in the local part is valid",
    "draft7/optional/format/idn-email > validation of an internationalized e-mail addresses > a valid idn e-mail (example@example.test in Hangul)",
    "draft7/optional/format/idn-email > validation of an internationalized e-mail addresses > a domain label that is not in Unicode NFC is valid",
    "draft7/optional/format/idn-email > validation of an internationalized e-mail addresses > a C1 control in the local part is valid",
    # IPv6 literal corner cases
    "draft2020-12/optional/format/ipv6 > validation of IPv6 addresses > leading '::' before five groups and an embedded IPv4 is valid",
    "draft7/optional/format/ipv6 > validation of IPv6 addresses > leading '::' before five groups and an embedded IPv4 is valid",
    # IRI Unicode grammar is not implemented
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid IRI",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid protocol-relative IRI Reference",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid relative IRI Reference",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid IRI Reference",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid IRI fragment",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > an embedded IPv4 with a leading zero is invalid",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a valid relative IRI Reference with a supplementary-plane character",
    "draft2020-12/optional/format/iri-reference > validation of IRI References > a query-only IRI Reference with a supplementary private-use char",
    "draft2020-12/optional/format/iri > validation of IRIs > a valid IRI with anchor tag",
    "draft2020-12/optional/format/iri > validation of IRIs > a valid IRI with anchor tag and parentheses",
    "draft2020-12/optional/format/iri > validation of IRIs > a valid IRI with URL-encoded stuff",
    "draft2020-12/optional/format/iri > validation of IRIs > an IPv6 address without enclosing brackets is invalid",
    "draft2020-12/optional/format/iri > validation of IRIs > an IPv6 host whose embedded IPv4 has a leading zero is invalid",
    "draft2020-12/optional/format/iri > validation of IRIs > a valid IRI with a supplementary-plane character in the path",
    "draft2020-12/optional/format/iri > validation of IRIs > a valid IRI with a supplementary-plane private-use char in query",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid IRI",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid protocol-relative IRI Reference",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid relative IRI Reference",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid IRI Reference",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid IRI fragment",
    "draft7/optional/format/iri-reference > validation of IRI References > an embedded IPv4 with a leading zero is invalid",
    "draft7/optional/format/iri-reference > validation of IRI References > a valid relative IRI Reference with a supplementary-plane character",
    "draft7/optional/format/iri-reference > validation of IRI References > a query-only IRI Reference with a supplementary private-use char",
    "draft7/optional/format/iri > validation of IRIs > a valid IRI with anchor tag",
    "draft7/optional/format/iri > validation of IRIs > a valid IRI with anchor tag and parentheses",
    "draft7/optional/format/iri > validation of IRIs > a valid IRI with URL-encoded stuff",
    "draft7/optional/format/iri > validation of IRIs > an IPv6 address without enclosing brackets is invalid",
    "draft7/optional/format/iri > validation of IRIs > an IPv6 host whose embedded IPv4 has a leading zero is invalid",
    "draft7/optional/format/iri > validation of IRIs > a valid IRI with a supplementary-plane character in the path",
    "draft7/optional/format/iri > validation of IRIs > a valid IRI with a supplementary-plane private-use char in query",
    # URI grammar corner cases
    "draft2020-12/optional/format/uri-reference > validation of URI References > square brackets outside an authority",
    "draft2020-12/optional/format/uri-reference > validation of URI References > a non-numeric port in a network-path reference",
    "draft2020-12/optional/format/uri-reference > validation of URI References > more than one at-sign in the authority",
    "draft2020-12/optional/format/uri-reference > validation of URI References > a leading zero in the IPv4 part of an IPv6 literal",
    "draft2020-12/optional/format/uri-reference > validation of URI References > a colon in the first segment of a relative-path reference",
    "draft2020-12/optional/format/uri > validation of URIs > invalid userinfo",
    "draft2020-12/optional/format/uri > validation of URIs > non-numeric port is invalid",
    "draft2020-12/optional/format/uri > validation of URIs > leading zero in an embedded IPv4 address is invalid",
    "draft2020-12/optional/format/uri > validation of URIs > square brackets are not allowed in a path segment",
    "draft2020-12/optional/format/uri > validation of URIs > an IPv6 address without enclosing brackets is invalid",
    "draft7/optional/format/uri-reference > validation of URI References > square brackets outside an authority",
    "draft7/optional/format/uri-reference > validation of URI References > a non-numeric port in a network-path reference",
    "draft7/optional/format/uri-reference > validation of URI References > more than one at-sign in the authority",
    "draft7/optional/format/uri-reference > validation of URI References > a leading zero in the IPv4 part of an IPv6 literal",
    "draft7/optional/format/uri-reference > validation of URI References > a colon in the first segment of a relative-path reference",
    "draft7/optional/format/uri > validation of URIs > invalid userinfo",
    "draft7/optional/format/uri > validation of URIs > non-numeric port is invalid",
    "draft7/optional/format/uri > validation of URIs > leading zero in an embedded IPv4 address is invalid",
    "draft7/optional/format/uri > validation of URIs > square brackets are not allowed in a path segment",
    "draft7/optional/format/uri > validation of URIs > an IPv6 address without enclosing brackets is invalid",
    # contentMediaType/contentEncoding are annotations (same as upstream known failures)
    "draft7/optional/content > validation of string-encoded content based on media type > an invalid JSON document",
    "draft7/optional/content > validation of binary string-encoding > an invalid base64 string (% is not a valid character)",
    "draft7/optional/content > validation of binary-encoded media type documents > a validly-encoded invalid JSON document",
    "draft7/optional/content > validation of binary-encoded media type documents > an invalid base64 string that is valid JSON",
])

function suite_files()
    files = Tuple{String,Symbol,Vector{Any}}[]
    for (directory, draft) in (("draft2020-12", :draft2020_12), ("draft7", :draft7))
        root = joinpath(SUITE_ROOT, "tests", directory)
        for (dir, _, names) in walkdir(root)
            for name in names
                endswith(name, ".json") || continue
                path = joinpath(dir, name)
                rel = replace(relpath(joinpath(dir, name), joinpath(SUITE_ROOT, "tests")), r"\.json$" => "")
                push!(files, (rel, draft, JSON.parsefile(path)))
            end
        end
    end
    return files
end

function suite_schemas()
    schemas = Dict{String,Any}()
    remotes = joinpath(SUITE_ROOT, "remotes")
    for (dir, _, names) in walkdir(remotes)
        for name in names
            endswith(name, ".json") || continue
            path = joinpath(dir, name)
            rel = replace(relpath(path, remotes), "\\" => "/")
            schemas["http://localhost:1234/" * rel] = JSON.parsefile(path)
        end
    end
    schemas["http://json-schema.org/draft-07/schema"] = JSON.parsefile(joinpath(META_ROOT, "draft-07-schema.json"))
    schemas["https://json-schema.org/draft/2020-12/schema"] = JSON.parsefile(joinpath(META_ROOT, "draft2020-12-schema.json"))
    for vocabulary in ("core", "applicator", "unevaluated", "validation", "meta-data", "format-annotation", "content")
        schemas["https://json-schema.org/draft/2020-12/meta/" * vocabulary] =
            JSON.parsefile(joinpath(META_ROOT, "draft2020-12-meta-" * vocabulary * ".json"))
    end
    return schemas
end

@testset "json-schema-test-suite" begin
    schemas = suite_schemas()
    unexpected = String[]
    passed = 0
    known_passed = String[]
    for (file, draft, groups) in suite_files()
        use_formats = occursin("/optional/format/", file) ? PiSchema.formats : nothing
        for group in groups
            options = Dict{String,Any}("draft" => draft, "schemas" => schemas,
                                       "formats" => use_formats)
            validator = try
                compile(group["schema"]; draft = draft, schemas = schemas, formats = use_formats)
            catch err
                for test in group["tests"]
                    id = string(file, " > ", group["description"], " > ", test["description"])
                    push!(unexpected, id * " (compile error: " * sprint(showerror, err) * ")")
                end
                continue
            end
            for test in group["tests"]
                id = string(file, " > ", group["description"], " > ", test["description"])
                known = id in KNOWN_FAILURES
                got = try
                    check(validator, test["data"])
                catch err
                    if known
                        continue
                    end
                    push!(unexpected, id * " (error: " * sprint(showerror, err) * ")")
                    continue
                end
                if known
                    got == test["valid"] && push!(known_passed, id)
                elseif got != test["valid"]
                    push!(unexpected, id * " (expected " * string(test["valid"]) * ", got " * string(got) * ")")
                else
                    passed += 1
                end
            end
        end
    end
    if !isempty(known_passed)
        @info "known failures now pass; remove them" ids = known_passed
    end
    if !isempty(unexpected)
        for id in first(unexpected, min(length(unexpected), 200))
            @info "unexpected suite result" id = id
        end
    end
    @test isempty(known_passed)
    @test isempty(unexpected)
    @info "schema conformance" passed = passed known = length(KNOWN_FAILURES)
end
