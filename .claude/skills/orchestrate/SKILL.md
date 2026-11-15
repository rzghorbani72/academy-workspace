---
name: orchestrate
description: Opus plans, cheaper models build. Use when the user types /orchestrate or asks to split a task into small chunks for Sonnet/Haiku workers. Opus breaks the task into small, self-contained chunks, delegates each to the implementer (Sonnet) or quick-worker (Haiku) agent, then reviews and integrates.
---

# Orchestrate (Opus = lead, Sonnet/Haiku = workers)

The user explicitly asked for delegation by invoking this skill.

## 1. Understand (Opus, once)
- Read only what you need (graphify query first). Find the exact files, patterns, and types.
- Decide the design yourself. Workers must never make architecture decisions.

## 2. Split into chunks
Each chunk must be:
- Small: 1–3 files, one clear goal, ~15 min of work.
- Self-contained: the worker needs no other context than the chunk text.
- Checkable: has a done-check command.

Chunk template (send this as the agent prompt):
```
GOAL: <one sentence>
FILES: <exact paths; create or edit>
CONTEXT: <the types/signatures/snippets the worker needs — paste them, don't make it search>
CHANGE: <precise steps>
EXAMPLE: <path:line of an existing pattern to copy, if any>
DO NOT: <what to leave alone>
DONE-CHECK: <e.g. cd Backend && npx tsc --noEmit -p . | grep <file>  /  npx jest <spec>>
```

## 3. Pick the worker
| Chunk type | Agent |
|---|---|
| Mechanical: rename, i18n keys, DTO field, copy a pattern, simple test from example | `quick-worker` (Haiku) |
| Normal logic: service method, component, endpoint, test with some thinking | `implementer` (Sonnet) |
| Money, tenant isolation, auth/RBAC, learning-record durability, migrations | **Opus does it itself** |

## 4. Run
- Chunks that touch different files and don't depend on each other: launch in parallel (one message, several Agent calls).
- Dependent chunks: run in order.
- Never let two parallel chunks edit the same file.

## 5. Review & integrate (Opus)
- Read each worker's diff (not its whole report). Fix small issues yourself; re-send only if large.
- Run the full check once at the end (tsc / tests / `npm run log:catalog:check` if logs changed).
- Then give the commit messages per repo (commit-summary skill).

## When NOT to orchestrate
Task is < ~3 files or needs deep reasoning everywhere → just do it directly. Delegation overhead (each worker starts cold) only pays off on bigger, splittable work.
