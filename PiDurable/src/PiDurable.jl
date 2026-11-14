"""
    PiDurable

Durable execution harness for PiKit: JSONL format-1 storage, atomic commits,
immutable transcript entries, submissions, documents, task state machines,
tool replay, deferred polling and crash recovery.
"""
module PiDurable

using Dates
using Logging
using Random
using UUIDs
using PiAISDK
using PiAgentCore

include("storage.jl")
include("types.jl")
include("documents.jl")
include("session.jl")
include("tasks.jl")
include("harness.jl")

export Storage, MemoryStorage, JsonlStorage, open_store, close_store!, StoreLockedError, StoreCorruptError,
       DocumentDef, DocTransaction, read_document, write_document!, transaction, commit!, builtin_document,
       AGENT_DOC, PROVIDER_DOC, LIVE_DOC, INBOX_DOC, USAGE_DOC,
       DurableError, TaskRecord, create_task!, save_task!, step_task!, resume!, close!, abort_task!,
       Harness, open_harness, submit!, run_pending!, append_entry!, create_conversation!,
       fork_conversation!, conversation_entries, conversation, entry, task, submission,
       ROOT_CONVERSATION_ID, register_handler!, register_tool!, tool_replay, execute_tool_task!,
       generation_task!, compaction_task!, poll_deferred!, crash_point!, sleep_task!, commit_deferred!

end # module PiDurable
