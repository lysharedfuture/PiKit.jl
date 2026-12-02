# PiDurable

`PiDurable` is the durable execution layer of PiKit. It provides the upstream
`pi-durable 1.6.1 core subset`: JSONL format-1 storage (`main.jsonl` plus
task/document sidecars), atomic commits, immutable conversation entries and
forks, request-idempotent submissions, document transactions, task checkpoints,
tool replay policies, deferred polling and crash recovery.

It is **not** full 1.6.1 durable parity. Excluded: signals, parks/gates, the
tagged 1.6.x API reshape, `ConversationTranscript`/window/watch,
`StoreStorage`, codemode, images, env and tool-search.

```julia
using PiDurable

h = open_harness(mktempdir(); fsync=false)
cid = create_conversation!(h.session)
append_entry!(h.session, cid, "message", Dict("role" => "user", "content" => "hi"))
close!(h)
```

Read-only open uses `open_harness(path; read_only=true)`; it refuses writes and
does not resume tasks. The durable CLI flags are documented in the CLI page.

## API reference

```@autodocs
Modules = [PiDurable]
```
