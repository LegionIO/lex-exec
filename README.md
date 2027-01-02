# lex-exec

Exec owns local command/process execution and provider-neutral local Git state.
The ordinary shell runner enforces an allowlist and blocked patterns; it is not
an OS sandbox. Untrusted candidate execution uses the separate native isolated
process boundary described below.

Local shell, Git and bundler execution for LegionIO with allowlist enforcement and an in-memory audit log. Workflows can use it independently of agentic extensions; isolated candidate execution is a distinct operation.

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

### Bound report adapter

`Legion::Extensions::Exec::Runners::ProjectReport#verify(path:, binding:, **)`
is the registered local-only adapter for an already approved local caller. It
uses the same bound `ProjectVerification` checks and returns the complete
schema-2 report, exact `Legion::JSON.dump` bytes, the canonical Exec
`report_digest`, and `verification_expected` binding with ordered parent `start_id`
references. The caller is responsible for committing those bytes to its own
ordinary project-material slot and obtaining its material reference/digest.

An owner performing verification synchronously inside its own assigned job uses
`Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: approved_root).produce(binding: binding)`.
This runs the existing verifier once and returns the identical envelope through
the same normalization. The owner resolves and approves the canonical workspace
and exact binding before calling it, then records the actual result and its
native task provenance. A caller-supplied report cannot replace that execution.
Existing `ProjectVerification#call(binding: nil, **)` results remain compatible.

The runner is explicitly `remote_invocable: false` and `mcp_exposed: false`:
paths, source manifests, and check-contract bytes remain local inputs and are
never RabbitMQ business arguments. It has no project-store lookup or write
behavior, and an incomplete or unassessed report yields no report bytes.

### Verified local file writes

An authorized in-process caller can write one file in an explicitly selected,
already owned workspace:

```ruby
result = Legion::Extensions::Exec::Helpers::VerifiedWrite.write(
  workspace_path: '/canonical/owned/project', path: 'lib/example.rb',
  content: "# exact replacement bytes\n", expected_sha256: prior_file_sha256
)
```

The root must already exist, be canonical and belong to the executing user.
The caller establishes project approval, permitted edits and exclusive custody
of the workspace. Paths use the existing source-manifest rules; repository
metadata, symlinks, hardlinks and nonregular targets are refused. Each input and
existing target is bounded by `isolation.source_bytes` (at most 65,536 bytes).
The helper creates missing parent directories and preserves an existing file's
permission bits and group. New files use 0644. Unrelated files are untouched.

`expected_sha256` is the frozen prior file digest, or `nil` for expected absence.
Different current bytes return `conflict`; an exact desired-byte replay returns
unchanged success. Successful results contain `success`, the exact relative
`path`, actual `byte_length`, `sha256` and `changed`. Every caller must check the
result. A failed post-write check reports `changed: true` without claiming a
verified digest. Recovery must reconcile that state before continuing.

Staging and final readback check exact bytes and permission bits. Detected path
or prior-state changes refuse replacement. The operation replaces a regular
file inode and does not copy extended attributes or ACLs; callers must retain
those requirements at their project owner. It is not a hostile concurrent-mutation sandbox, an atomic multi-file
transaction, a crash-durable receipt, project approval or execution evidence.
It executes no supplied content and adds no task, runner, CLI, MCP, HTTP or
remote write surface. Trusted project checks and isolated candidate execution
retain their separate boundaries.

### Local checkout and push-destination observations

`Legion::Extensions::Exec::Helpers::CheckoutIdentity.capture(workspace_path:,
base: 'HEAD', expected_head: nil)` observes an explicitly selected canonical
top-level checkout. Existing caller authorization and native Git ownership
protections govern shared readable checkouts; this read operation adds no owner
or execution-origin gate. It returns `success`, `workspace_path`, canonical `git_dir`,
full `head` and `base_commit`, requested `base`, actual `branch`, `clean` and
`base_ancestor`. Clean means raw porcelain output was exactly empty. An empty
branch string records a detached checkout. Native ancestry exit 0 means true;
exit 1 means false. An incomplete native result is unavailable. Optional
`expected_head` must equal the actual immutable commit. Nested roots and detected
root/head/branch changes refuse the observation. These are local facts, not
source approval, a complete concurrent snapshot or proof of a remote repository.

`CheckoutIdentity.repository_identity(url:, path_case_sensitive: true)` parses supported HTTPS and explicit
user SSH/scp locations into `success`, `transport`, `host`, effective `port`,
`repository_path` and `ssh_user`. HTTPS userinfo is accepted as opaque existing
configuration and excluded from every result. Raw URLs and authentication data
are never returned. Unknown schemes, ambiguous/encoded paths and invalid ports
are unsupported; no network operation resolves them.

```ruby
expected = Legion::Extensions::Exec::Helpers::CheckoutIdentity.repository_identity(
  url: 'https://example.invalid/team/project.git'
)
destination = Legion::Extensions::Exec::Helpers::CheckoutIdentity.push_remote(
  workspace_path: '/canonical/owned/project', expected_head: immutable_commit,
  destinations: [expected], remote: 'delivery'
)
```

The caller independently establishes every expected destination and checks each
parser result. `push_remote` requires an immutable `expected_head` and compares
all push URLs for the selected registered name against those exact transport,
authority/port, path and SSH-user identities. Default path comparison is case
sensitive; a caller may explicitly request `path_case_sensitive: false` for a
repository service with that contract. The parser uses the same explicit case
policy, folding before removing exactly one `.git` suffix; doubled suffixes
retain a distinct repository identity. With no selected name, exactly one
matching registered remote is required. Success contains only `success: true`
and that actual `remote` name. Missing, mismatched, ambiguous and unavailable
results have distinct `reason` values. No default remote or URL is invented.
Local reads never fetch, clone, switch branches, push, publish or grant approval.
The helper introduces no runner, task, CLI, HTTP or MCP operation.

Shell results retain `exit_code: nil` when a child did not exit normally;
success requires native successful status and explicit exit 0. Audit readers
count missing exit codes as unsuccessful observations.

### Git runner

Git is a local repository protocol here: working trees, refs, commits, ancestry
and registered push URLs. `CheckoutIdentity` performs local Git reads and accepts
independently supplied transport/host/port/path identities; it has no GitHub API,
organization or provider selector. Its native regressions use a non-GitHub
`example.invalid` remote, SSH and explicit ports. Applications retain repository
intent and publication decisions; the same generic contract serves Developer,
Validator and Factory without a dependency on a GitHub integration.

The pre-existing `create_repo(name:, org: 'LegionIO', public: true, ...)` is a
separate legacy GitHub CLI contract: it creates in the selected organization,
honors visibility and clones locally. It predates this PR and is retained for
released clients. The current native `lex-github` repository creator handles
authenticated-user repository creation and does not provide equivalent
organization-plus-clone behavior. No API substitution, cross-LEX forwarding or
silent removal is made here. A real migration requires the receiving owner and
an explicitly compatible caller release; local Git work does not move behind
an HTTP API.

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

The test-only dependency on published `legionio 1.9.52` exercises the actual
native Definitions owner through its public require without starting the Host.
Standalone subprocess cases also run without selecting Host and then load that
same real owner after Exec, verifying retained metadata. Exec adds no Host
runtime dependency or copied test DSL. Its published standalone metadata
compatibility remains when the optional owner is genuinely absent; selected
native-owner load failures propagate.

All repository helpers are public computations at their non-runner owner.
Git, Filesystem and Bundler keep public singleton operations, preserving their
existing instance-route absence. Shell still exposes only execute/audit, and
its former implementation helpers live in Sandbox/AuditLog. Fleet/MCP flags and
the explicit local-only project metadata retain their existing values. Native
Host dispatch is responsible for enforcing transport eligibility; definition
metadata alone is not an AMQP authorization boundary.

Command diagnostics and audit entries retain safe executable labels, status,
duration and byte counts rather than raw command arguments or authentication
data. Actual command, environment and authentication behavior are unchanged.
Python virtualenv and materialization defaults live in Exec settings. Existing
optional fleet/worktree configuration and positional helper calls remain
supported at the producer; the old dynamic constant names resolve current
settings without caching settings-derived constants.
Those legacy reads remain compatible; Ruby constant enumeration no longer
advertises environment-dependent values as immutable constants. Native
worktree/materializer identifiers must be a single normalized relative path
component; ordinary integer IDs and positional task-ID calls are retained.
Legacy textual summaries remain approximate diagnostics, and missing/zero/all
pending test evidence, missing lint coverage and nonempty Git status cannot
claim passing/clean results. Artifact-bound verification continues to use the
separate complete native report contract.

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

### Native candidate isolation checks

The separate legacy `--disable-gems` child keeps the minimal stdlib JSON wire
codec at its external-process boundary. Loading additional framework packages
there would require new readable dependency paths on some supported runtimes.
This standards pass does not expand that read grant, inherit user/project
paths, replace the protocol or introduce another serializer. Legion-side
runtime code uses `Legion::JSON`; manifest processing uses its already declared
native JSON runtime. The existing RubyGems capability check in the supervisor
and all confinement regressions are preserved.

`Helpers::PublicCall` requires the macOS seatbelt runtime at `/usr/bin/sandbox-exec`. An unsupported host returns `isolation_unavailable` before launching candidate code. The complete suite runs on Linux and macOS. Native boundary examples run on macOS, and the macOS CI job requires the runtime to be present for both supported Ruby versions.

`IsolatedRuby` denies content reads outside the candidate scratch directory, entry file, Ruby/system runtime and explicitly declared library directories. Declared protected paths remain denied even inside a granted library. Filesystem metadata and the literal root directory remain readable for Ruby/dyld startup; this does not grant descendant contents. Ruby's resolver may read the canonical `/etc/resolv.conf` file during initialization, not its containing directory or other system configuration. Writes stay inside scratch; network and process-fork are denied. PublicCall allocates scratch outside a caller's private `TMPDIR`, so protecting a verifier workspace does not expose it or prevent the candidate from loading.

The native regressions exercise a real declared dependency, undeclared home/system/adjacent-trial reads, protected descendants, writes, network and fork. Inert source staging alone is not isolation; the verifier must invoke candidates through this boundary and keep reviewer authority outside it.

## License

MIT

## Source-bound local observations

`PublicCall#call_manifest` and `PublicPythonCall#call_manifest` run one exact public
JSON object in a fresh child and return execution measurements. They use no
Developer records, task routing, scorer, expected answer or domain selection.
Existing `PublicCall#call` single-file batching keeps its signature and results.

Both adapters use the same macOS seatbelt supervisor. Linux/Windows and missing
seatbelt return unavailable before launch. Python defaults to unavailable until
an operator supplies a canonical pinned CPython 3 descriptor in
`extensions.exec.isolation.python_runtime`; no PATH lookup or installation occurs.
A configured descriptor has `adapter`, `executable`, `executable_sha256`, `version`
and `read_roots`. Ruby's server descriptor is `IsolatedRuby.runtime`. Paths belong
to the server; inputs cannot select commands or flags. Runtime roots must contain
only the pinned runtime and stdlib, excluding user/site packages and project data.

The local v1 manifest has `schema_version: 1`, `entries`, `source_set_digest`,
`entry`, `receiver`, `method`, `calling_convention: 'keyword'`, `dependencies`,
and optional opaque `material_ref`. Every entry supplies `path`, `role`, integer
`mode` (0644 or 0444), `byte_length`, lowercase `sha256` and exact `bytes`.
Paths are unique normalized UTF-8 relative paths. Ruby files retain nested modules
and sibling requires; Python retains package paths and `__init__.py`. Package
dependencies are manifested source files with their named role, plus explicit
`{name, version, sha256}` commitments. Native candidate packages are unsupported.
No checkout, installed candidate or evaluator store is substituted for missing files.

Source identity hashes `Legion::JSON.dump` of the fixed-order object
`{schema_version: 1, entries: [{path,role,mode,byte_length,sha256}], dependencies:
[{name,version,sha256}]}`. Entries sort by path bytes; dependencies sort by name
bytes. A dependency digest hashes its role's ordered entry metadata array. Bytes
and provenance are excluded from metadata serialization because each file's exact
bytes already have its recorded digest. `SourceManifest#source_set_digest` and
`#implementation_digest(runtime:)` expose the shared calculations. Implementation
identity hashes fixed-order `{schema_version,source_set_digest,entry,receiver,
method,calling_convention,runtime: {adapter,executable_sha256,version}}`; it contains
no machine paths.

`public_input` is the exact UTF-8 JSON object **String**, not a Ruby Hash;
`input_digest` hashes those exact bytes. Output must be one complete JSON object
`{output,unchanged}` without duplicate keys or extra output. The output may be any
JSON value. `output_digest` hashes its original serialized value bytes;
`raw_string_sha256` separately hashes a String's exact decoded UTF-8 bytes.
`observation_digest` hashes the fixed-order v1 measurement before adding that
digest. Source/input/runtime/callable identities and parent-observed process
start, terminal, deadline, limit, exit and profile evidence remain explicit.
Every actual execution receipt includes the loaded Exec `package_version` and its validated source, declared callable and exact input commitments, including unassessed failures. Interpreter identity remains separately pinned under `runtime`. These identify the submitted invocation, not proof that it completed. Bounded stdout/stderr transcripts remain losslessly base64-encoded on execution receipts, including failures. Candidate output and mutation assertions remain untrusted data. `observed`,
`unassessed`, `unavailable` and `refused` describe completeness, never correctness,
authorization, activation or release. Each call executes again; replay custody
belongs to the consuming operation.

Default manifest limits are 15 seconds, 1 MiB each of input/output, 64 KiB of
complete source and 512 files. Positive overrides cannot exceed 30 seconds,
1 MiB each of input/output, 64 KiB source or 512 files. Cancellation is a local
supervisor callable; it never becomes serialized business data. Source remains
read-only; network, external writes and additional processes remain denied.

Trusted `ProjectVerification#call(binding: ...)` additionally accepts a local
binding containing project/scope/operation/implementation references,
`source_set_digest`, `manifest`, `check_contract_ref`, `check_contract_digest`
and exact `check_contract` JSON bytes. Its source-set manifest has only
`schema_version`, `entries`, `source_set_digest`, `dependencies`. The project-owned
v1 check contract declares `checks: ['rspec','rubocop']`, complete unique
`rspec_example_ids` and complete `rubocop_paths`, plus `schema_version: 1`.
RSpec coverage requires exact membership without duplicate IDs, independently of execution order. Bound calls measure both mandatory checks even when RSpec fails; an incomplete report stays unassessed. The caller establishes project approval. Exec verifies the source before and
after native checks and adds schema-2 binding, execution and full report digests.
Unbound legacy reports keep their original shape. Project verification keeps its
separate 300-second/16-MiB defaults and executes trusted project code; it provides
no candidate isolation or authority to publish or ship.
