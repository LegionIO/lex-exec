# lex-exec

Sandboxed shell execution extension for LegionIO. Runs shell commands, git operations, and bundler workflows with allowlist enforcement and an in-memory audit log. Used by agentic swarm pipelines (e.g., `lex-swarm-github`) to validate and publish generated extensions.

## Installation

Add to your `Gemfile`:

```ruby
gem 'lex-exec'
```

Or install directly:

```bash
gem install lex-exec
```

## Overview

`lex-exec` provides four runners:

- **Shell** - Execute arbitrary shell commands against an allowlist
- **Git** - Common git operations (init, add, commit, push, status, diff, branch, log, show, create_repo)
- **Filesystem** - Native wrappers for common file commands (`pwd`, `mkdir`, `touch`, `cat`, `head`, `tail`, `wc`, `cp`, `mv`, `rm`)
- **Bundler** - Run `bundle install`, `rspec`, and `rubocop` with structured output parsing

The dedicated `Filesystem.ls` wrapper is retired. Directory listing remains available through `client.execute(command: 'ls -la')` under the shell allowlist.

Runner methods expose Legion definition metadata (`mcp_prefix`, category, inputs, idempotency, and trigger words) so the extension can be discovered as native tools. All shell execution goes through a `Sandbox` that checks the base command against an allowlist and rejects commands matching blocked patterns. Every execution is recorded in a thread-safe in-memory `AuditLog`.

## Allowlisted Commands

Only the following base commands are permitted:

```
bundle  git  gh  ruby  rspec  rubocop
ls  cat  mkdir  cp  mv  rm  touch  echo  wc  head  tail
pwd  python3  pip3
```

Commands not in this list are rejected before execution with `success: false, error: :blocked`.

## Blocked Patterns

The following patterns are always rejected regardless of allowlist membership:

- `rm -rf /` (root deletion)
- `rm -rf ~` (home deletion)
- `rm -rf ..` (parent directory deletion)
- `sudo` (privilege escalation)
- `chmod 777` (world-writable permissions)
- `curl | sh` (pipe-to-shell download execution)
- Redirects to `/etc` or `/usr`

## Limits

| Parameter | Default | Maximum |
|-----------|---------|---------|
| Timeout | 120,000 ms | 600,000 ms (10 min) |
| Output size (stdout/stderr) | — | 1,048,576 bytes (1 MB) |
| Audit log entries | — | 1,000 (ring buffer) |

Output exceeding 1 MB is truncated; `truncated: true` is set in the result and recorded in the audit log.

## Usage

### Direct runner calls

```ruby
# Shell runner
result = Legion::Extensions::Exec::Runners::Shell.execute(
  command: 'bundle exec rspec',
  cwd:     '/path/to/project',
  timeout: 120_000
)
# => { success: true, stdout: "...", stderr: "...", exit_code: 0, duration_ms: 1234, truncated: false }

# Retrieve audit log
audit = Legion::Extensions::Exec::Runners::Shell.audit(limit: 50)
# => { success: true, entries: [...], stats: { total:, success:, failure:, avg_duration_ms: } }
```

### Client interface

`Legion::Extensions::Exec::Client` provides a unified interface delegating to all four runners:

```ruby
client = Legion::Extensions::Exec::Client.new(base_path: '/path/to/project')

# Shell
client.execute(command: 'ls -la')
client.audit(limit: 25)

# Git
client.init
client.add(files: ['lib/foo.rb', 'spec/foo_spec.rb'])
client.commit(message: 'add foo runner')
client.push(remote: 'origin', branch: 'main', set_upstream: true)
client.status
client.diff(staged: true)
client.branch(all: true)
client.log(max_count: 10)
client.show(ref: 'HEAD')
client.create_repo(name: 'lex-foo', org: 'LegionIO', description: 'foo extension', public: true)

# Filesystem
client.pwd
client.mkdir(path: '/path/to/project/tmp/reports')
client.cat(path: '/path/to/project/README.md')
client.head(path: '/path/to/project/CHANGELOG.md', lines: 20)

# Bundler
client.install
client.exec_rspec(format: 'progress')
client.exec_rubocop(autocorrect: false)
```

### Local project verification

The singleton flags `extensions.exec.remote_invocable` and
`extensions.exec.mcp_tools` control fleet exposure and default to `true`.
Project preparation and verification carry local-only runner metadata.
Authorized in-process callers can use them independently of the fleet
surface flags. Including `Legion::Extensions::Exec` in a host supplies
instance predicates that decline remote invocation, MCP tools and deferred
MCP discovery.

```ruby
client = Legion::Extensions::Exec::Client.new(base_path: '/path/to/reviewed/project')
report = client.verify_project
```

Use this only with a trusted local project and reviewed dependencies.
RSpec and RuboCop can execute project Ruby. A temporary home isolates
their reports and is not a code sandbox. The operation uses the project's
existing `Gemfile` and `Gemfile.lock`. It installs no dependencies, makes
no source corrections and accepts no command or test-report arguments.

The check reads a fresh full-suite report and requires at least one
passing example with zero failures and zero errors outside examples.
Only then does it run full-project lint. The result includes `success`,
`rspec` and, if attempted, `rubocop`. Each measured check supplies
`exit_code` and a `parsed` summary. A missing, oversized or inconsistent
report fails the check. The two checks share
`extensions.exec.verification.timeout_seconds` (300 seconds).
`extensions.exec.verification.report_bytes` defaults to 16,777,216 per file.

### Git runner

```ruby
# Initialize a new repo
Legion::Extensions::Exec::Runners::Git.init(path: '/path/to/dir')

# Stage files
Legion::Extensions::Exec::Runners::Git.add(path: '/path/to/dir', files: '.')
Legion::Extensions::Exec::Runners::Git.add(path: '/path/to/dir', files: ['file1.rb', 'file2.rb'])

# Commit
Legion::Extensions::Exec::Runners::Git.commit(path: '/path/to/dir', message: 'initial commit')

# Push (set_upstream: true adds -u flag)
Legion::Extensions::Exec::Runners::Git.push(path: '/path/to/dir', remote: 'origin', branch: 'main', set_upstream: true)

# Status (parses --porcelain output into structured form)
Legion::Extensions::Exec::Runners::Git.status(path: '/path/to/dir')

# Diff, branch, log, and show
Legion::Extensions::Exec::Runners::Git.diff(path: '/path/to/dir', staged: true)
Legion::Extensions::Exec::Runners::Git.branch(path: '/path/to/dir', all: true)
Legion::Extensions::Exec::Runners::Git.log(path: '/path/to/dir', max_count: 20)
Legion::Extensions::Exec::Runners::Git.show(path: '/path/to/dir', ref: 'HEAD')

# Create GitHub repo via gh CLI
Legion::Extensions::Exec::Runners::Git.create_repo(
  name:        'lex-myext',
  org:         'LegionIO',
  description: 'my extension',
  public:      true
)
```

### Filesystem runner

```ruby
Legion::Extensions::Exec::Runners::Filesystem.pwd(path: '/path/to/project')
Legion::Extensions::Exec::Runners::Filesystem.mkdir(path: '/path/to/project/tmp/reports')
Legion::Extensions::Exec::Runners::Filesystem.touch(path: '/path/to/project/tmp/report.txt')
Legion::Extensions::Exec::Runners::Filesystem.cat(path: '/path/to/project/README.md')
Legion::Extensions::Exec::Runners::Filesystem.head(path: '/path/to/project/CHANGELOG.md', lines: 20)
Legion::Extensions::Exec::Runners::Filesystem.tail(path: '/path/to/project/log/development.log', lines: 50)
Legion::Extensions::Exec::Runners::Filesystem.wc(path: '/path/to/project/README.md')
Legion::Extensions::Exec::Runners::Filesystem.cp(source: '/tmp/a.txt', destination: '/tmp/b.txt')
Legion::Extensions::Exec::Runners::Filesystem.mv(source: '/tmp/b.txt', destination: '/tmp/c.txt')
Legion::Extensions::Exec::Runners::Filesystem.rm(path: '/tmp/c.txt')
```

### Bundler runner

```ruby
# Install dependencies (5 min timeout)
Legion::Extensions::Exec::Runners::Bundler.install(path: '/path/to/project')

# Run RSpec with parsed output
result = Legion::Extensions::Exec::Runners::Bundler.exec_rspec(path: '/path/to/project', format: 'progress')
# result[:parsed] => { examples:, failures:, pending:, passed: }

# Run RuboCop with parsed output
result = Legion::Extensions::Exec::Runners::Bundler.exec_rubocop(path: '/path/to/project')
# result[:parsed] => { offenses:, files_inspected: }

# Run RuboCop with autocorrect
Legion::Extensions::Exec::Runners::Bundler.exec_rubocop(path: '/path/to/project', autocorrect: true)
```

## Return Value Shape

All runners return a hash with at minimum:

```ruby
{
  success:     true | false,
  stdout:      "...",          # present on success
  stderr:      "...",          # present on success
  exit_code:   0,              # present on success
  duration_ms: 123,            # present on success
  truncated:   false           # true if stdout exceeded 1 MB
}
```

On failure:

```ruby
{ success: false, error: :blocked, reason: "command 'sudo' is not in the allowlist" }
{ success: false, error: :timeout, timeout_ms: 120_000 }
{ success: false, error: "invalid argument message" }
```

## Agentic Pipeline Integration

`lex-exec` is designed to work alongside `lex-codegen` in the agentic swarm pipeline:

```
lex-codegen (scaffold_extension)    # generates file tree from ERB templates
      |
      v
lex-exec (Bundler.install)          # installs gem dependencies
      |
      v
lex-exec (Bundler.exec_rspec)       # runs test suite, returns pass/fail counts
      |
      v
lex-exec (Bundler.exec_rubocop)     # lints code, returns offense count
      |
      v
lex-exec (Git.commit + Git.push)    # commits and pushes validated extension
```

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

### Native candidate isolation checks

`Helpers::PublicCall` requires the macOS seatbelt runtime at `/usr/bin/sandbox-exec`. An unsupported host returns `isolation_unavailable` before launching candidate code. The complete suite runs on Linux and macOS. Native boundary examples run on macOS, and the macOS CI job requires the runtime to be present for both supported Ruby versions.

`IsolatedRuby` denies content reads outside the candidate scratch directory, entry file, Ruby/system runtime and explicitly declared library directories. Declared protected paths remain denied even inside a granted library. Filesystem metadata and the literal root directory remain readable for Ruby/dyld startup; this does not grant descendant contents. Ruby's resolver may read the canonical `/etc/resolv.conf` file during initialization, not its containing directory or other system configuration. Writes stay inside scratch; network and process-fork are denied. PublicCall allocates scratch outside a caller's private `TMPDIR`, so protecting a verifier workspace does not expose it or prevent the candidate from loading.

The native regressions exercise a real declared dependency, undeclared home/system/adjacent-trial reads, protected descendants, writes, network and fork. Inert source staging alone is not isolation; the verifier must invoke candidates through this boundary and keep reviewer authority outside it.

## License

MIT
