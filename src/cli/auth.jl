const LOG_TAG = "pikit_cli_auth"

const AUTH_USAGE = """
Usage:
  pikit auth login <anthropic|openai> [--manual] [--no-browser]
  pikit auth status [--json]
  pikit auth logout <anthropic|openai>
"""

function auth_status_text(status::Dict{String,Any})
    isempty(status) && return "No stored credentials."
    lines = String[]
    for provider in sort(collect(keys(status)))
        info = status[provider]
        detail = if info["type"] == "oauth"
            refresh = get(info, "hasRefresh", false) ? "refresh" : "no-refresh"
            expired = get(info, "expired", nothing)
            expires = get(info, "expires", nothing)
            state = expired === nothing ? "unknown expiry" : expired ? "expired" : "valid"
            when = expires isa Number && !expired ?
                " until " * string(Dates.unix2datetime(expires / 1000)) : ""
            "oauth ($refresh, $state$when)"
        elseif info["type"] == "api_key"
            "api_key"
        else
            String(info["type"])
        end
        push!(lines, "$(provider): $(detail)")
    end
    return join(lines, "\n")
end

function auth_cli(args)
    isempty(args) && (println(stderr, AUTH_USAGE); return 2)
    cmd = args[1]
    if cmd == "login"
        length(args) >= 2 || (println(stderr, AUTH_USAGE); return 2)
        provider = args[2]
        manual = "--manual" in args[3:end]
        open_browser = !("--no-browser" in args[3:end])
        try
            PiAISDK.oauth_login(provider; manual=manual, open_browser=open_browser)
            println("Stored $(provider) credential in ", PiAISDK.auth_store_path())
            return 0
        catch err
            err isa InterruptException && return 130
            println(stderr, "Login failed: ", sprint(showerror, err))
            return 1
        end
    elseif cmd == "status"
        provider_filter = nothing
        for a in args[2:end]
            startswith(a, "-") || (provider_filter = a)
        end
        status = PiAISDK.auth_status()
        if provider_filter !== nothing
            status = haskey(status, provider_filter) ?
                Dict{String,Any}(provider_filter => status[provider_filter]) : Dict{String,Any}()
        end
        if "--json" in args[2:end]
            println(PiAISDK.json_write(status))
        else
            println(auth_status_text(status))
        end
        return 0
    elseif cmd == "logout"
        length(args) >= 2 || (println(stderr, AUTH_USAGE); return 2)
        removed = PiAISDK.auth_delete!(args[2])
        println(removed ? "Removed $(args[2]) credential." : "No $(args[2]) credential stored.")
        return 0
    end
    println(stderr, "Unknown auth command: $cmd\n", AUTH_USAGE)
    return 2
end
