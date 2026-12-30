# lex-exec

Sandboxed shell execution for LegionIO. Runs shell commands, git operations, and bundler workflows with allowlist enforcement and a thread-safe audit log. Provides git worktree management and hidden-ref-based state checkpoints.

## Architecture

```
Legion::Extensions::Exec
├── Runners/
│   ├── Shell       # execute (Open3, allowlist + blocked patterns), audit
│   ├── Git         # init, add, commit, push, status, create_repo (git + gh CLI)
│   ├── Filesystem  # File operations except the retired ls wrapper
│   └── Bundler     # install, exec_rspec, exec_rubocop (structured output parsing)
├── Helpers/
│   ├── Sandbox     # Allowlist check, blocked pattern check
│   ├── AuditLog    # Thread-safe ring buffer (1000 entries max)
│   ├── ResultParser # Parses RSpec/RuboCop stdout into structured hashes
│   ├── Constants   # ALLOWED_COMMANDS, BLOCKED_PATTERNS arrays
│   ├── Worktree    # git worktree create/remove/list (.legion-worktrees/)
│   └── Checkpoint  # Hidden-ref snapshots: save/restore/list/prune
└── Client          # Delegates to all four runners and stores base_path
```

## Key Design Decisions

- The base command allowlist includes `bundle git gh ruby rspec rubocop ls cat mkdir cp mv rm touch echo wc head tail pwd python3 pip3`. Configured virtualenv Python and pip paths are also allowed.
- Blocked patterns include `rm -rf /`, `rm -rf ~`, `rm -rf ..`, `sudo`, `chmod 777`, `curl | sh` and redirects to `/etc` or `/usr`.
- Defaults bound execution to 120 seconds, configurable up to 600 seconds. Output is truncated at 1 MiB. The audit ring retains 1,000 entries.
- Runner methods are exposed with `module_function`.
- Worktrees stored under `settings[:worktree][:base_dir]` or `.legion-worktrees/`
- Checkpoints use `refs/checkpoints/<task_id>/<label>` hidden refs (no real commits on branches)
- Shell runner specs mock command execution. Verification specs exercise controlled fixtures, and native PublicCall examples launch isolated candidate processes.
- Runtime gem dependencies include `legion-cache`, `legion-crypt`, `legion-data`, `legion-json`, `legion-logging`, `legion-settings` and `legion-transport`.

## Verification

- Run the full RSpec suite with JSON and progress reports under `tmp/`. Run whole-repository `bundle exec rubocop -A` before push.
- `Helpers::PublicCall` requires macOS seatbelt. CI runs the full suite on Linux and macOS with both supported Ruby versions. The native macOS job requires the runtime and exercises protected reads, writes, networking and child-process refusal.
- In-process project preparation and verification have local-only definition metadata. Singleton fleet flags remain configurable. Included hosts decline remote invocation and MCP discovery.
