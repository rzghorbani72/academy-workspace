---
name: commit-summary
description: Produce brief, per-repo commit messages after a set of changes in this monorepo. Use after finishing edits, or whenever the user asks for the commit message. Splits messages by app (Backend / AdminPanel / edusphere) since they are separate repos.
---

# Commit Summary (per repo)

This monorepo's apps are tracked separately. After changes, ALWAYS give the
commit message per affected repo — the user expects this every time.

## Output format

For each app that changed, output one block:

```
Backend:
<type>: <short summary>

AdminPanel:
<type>: <short summary>
```

Only include apps that actually changed (Backend / AdminPanel / edusphere, and
root if root files changed).

## Rules

- Brief and small — one line where possible. No essays.
- Conventional-style prefix: `feat`, `fix`, `chore`, `refactor`, `test`,
  `docs`, `perf`.
- Describe the change, not the files. Imperative mood ("add", "fix", not "added").
- If one logical change spans multiple apps, use the same summary across their
  blocks so they read as one feature.
- Do NOT commit or push unless the user explicitly asks. Just produce the message.
- Never include secrets or generated noise.

## Steps

1. Determine which apps changed (Backend / AdminPanel / edusphere / root).
2. Summarize the intent of the change per app in one short line.
3. Output the per-repo blocks. Stop — do not run git commit unless asked.
