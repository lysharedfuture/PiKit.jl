# PiDurable

Durable execution harness of [PiKit.jl](https://github.com/lysharedfuture/PiKit.jl),
the Julia port of the `pi` agent stack. Unofficial; not affiliated with the
upstream authors; MIT licensed.

`PiDurable` implements the JSONL format-1 subset of `pi-durable`: atomic
commits, immutable conversation entries, submissions, document transactions,
task checkpoints, tool replay policies, deferred polling and crash recovery.
It sits below `PiKit` and beside `PiCodingAgent`:

```
PiAISDK ← PiAgentCore ← PiDurable
PiAISDK ← PiAgentCore ← PiCodingAgent ← PiKit
```

Upstream mapping: `@earendil-works/pi-durable` (`src/harness`, `src/storage`,
`src/documents`); codemode, images, env, tool-search and non-JSONL backends are
out of scope.

## Install

```julia
using Pkg
Pkg.develop(path="/path/to/PiKit/PiDurable")  # until registered
```

## Minimal example

```julia
using PiDurable

h = open_harness(mktempdir())          # JSONL store
cid = create_conversation!(h.session)
append_entry!(h.session, cid, "message", Dict("role" => "user", "content" => "hi"))
resume!(h)                             # recover unfinished tasks
close!(h)
```

`open_harness(path; read_only=true)` never writes or resumes. `MemoryStorage()`
provides the same conformance surface for tests.

## Docs

<https://lysharedfuture.github.io/PiKit.jl/dev/durable/>
