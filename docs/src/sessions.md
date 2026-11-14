# Sessions

Sessions are append-only JSONL files under
`<agent>/sessions/--<cwd-slug>--/<timestamp>_<uuid>.jsonl`.

## Header

```json
{"type":"session","version":3,"id":"<uuid>","timestamp":"<ISO8601>","cwd":"...","parentSession":"..."}
```

`parentSession` appears on forks.

## Entries

Every entry has `type`, `id` (8 lowercase hex, falling back to UUID), `parentId`
(`null` at a root), and `timestamp` (ISO8601 UTC milliseconds).

Written by PiKit: `message`, `model_change`, `thinking_level_change`,
`compaction`, `context_edit`, `custom_message`, `session_info`.

`context_edit` targets `message` entries with user/assistant/toolResult content
or `custom_message` entries on the active branch. `replacement: null` excludes
only the target; it never implicitly excludes related `toolResult` entries.
A non-null replacement may contain a string or a text/image content array and
replaces only the message content (role, tool ids, timestamps and custom
metadata are preserved). The last edit on the branch wins, and repeating the
same null edit is idempotent.

`custom_message` stores `customType`, `content`, `display` and optional
`details`; it projects to a model-visible `UserMessage` without those custom
fields. Unknown entry types are kept as `UnknownEntry` (raw JSON preserved) and
are never rewritten.

Known entries retain unrecognized fields in an `extra` map; serialization starts
from that map and overwrites known fields, so fork/rewrite does not drop
upstream fields such as compaction `usage`, `details` or `fromHook`.

## Context reconstruction

`build_context` walks from the leaf to the root. With a compaction on the
branch, the latest compaction's `systemMessage` becomes the first system
message, the summary is added as a compaction summary message, messages from
`firstKeptEntryId` up to the compaction are kept (system messages in that range
are dropped when a `systemMessage` exists), and messages after the compaction
follow. Missing `firstKeptEntryId` falls back to keeping all messages. Then
`context_edit` exclusions are applied.

## Compaction

Triggers when estimated context tokens exceed
`contextWindow - reserveTokens` (default reserve 16384). Estimation anchors on
the last valid assistant `usage` and estimates only trailing messages with
`chars / 4` (images count 4800 chars). A cut point never lands on a tool result
and never splits an assistant turn: it backs up to the turn's user message.

The summary call uses the same provider, `max_tokens = min(model.maxTokens, 8192)`,
no tools, and retries with the session retry policy. Successful summaries append
a `compaction` entry (`tokensBefore`, `systemMessage`, `usage`, `details`,
`fromHook`). `details.readFiles`/`modifiedFiles` are collected from read/edit/
write tool calls; hook-provided `compact!(...; from_hook=true, details=...)`
preserves its details and sets `fromHook=true`. Failed, aborted or
length-truncated summaries append nothing.

## Persistence rules

`message_end` persists user, tool result and bash execution messages, plus all
assistant messages except `pending`. Failed (`error`, `aborted`, `length`)
attempts therefore remain readable. When retry or overflow recovery excludes a
failed assistant, PiKit appends explicit `context_edit(null)` entries for that
assistant and each of its `toolResult` entries; rebuild does not infer them.


## Durable store (2B)

`PiDurable` is a separate JSONL format-1 store (`main.jsonl` + task/document
sidecars), not a serialization of session v3. It commits immutable entries,
submissions, tasks and documents atomically under a single-writer lock, records
tool intents before effects, and resumes non-terminal tasks on open. Enable it
with `--durable-store <path>`; see [CLI](cli.md#durable-runtime).
