# Archivist

See [docs/agents.md](docs/agents.md) for project conventions.

## Git workflow

After completing and verifying a requested repository change, stage the files or hunks for that task, create a Git commit with a descriptive message, and push it to the current branch's GitHub upstream. For a branch without an upstream, push it to the same-named branch on `origin` and set the upstream. Include the commit hash and push outcome in the final response.

Keep unrelated working-tree changes out of the commit. Honor any user request to keep work local or uncommitted. If the push fails, diagnose the failure and retry safe, authorized steps. Report any remaining blocker and keep the local commit intact.
