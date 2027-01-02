# Changelog

## [0.1.29] - 2027-01-02

### Added
- Expose `ProjectVerification#produce` for an approved synchronous owner to run the existing bound checks once and receive the same report envelope as `ProjectReport.verify`, without calling another runner or accepting an external report as execution evidence.

## [0.1.28] - 2027-01-01

### Added
- Add the registered local-only `ProjectReport.verify` runner for an approved local caller to normalize a complete bound project-verification report into exact report bytes, its canonical Exec digest, and ordered parent execution references. The caller retains project-material storage and custody; this runner neither resolves project references nor writes a report store.

## [0.1.27] - 2026-12-31

### Fixed
- Apply framework settings, logging, exception, loading and keyword conventions throughout Exec while retaining published standalone and local execution contracts.
- Clarify that provider-neutral local Git observations belong to Exec; retain the separately documented legacy GitHub repository creation contract until an equivalent owner migration exists.
- Keep command arguments and synthetic credentials out of logs/audit; retain safe executable, status and timing metadata without changing execution or authentication.
- Preserve existing runner exposure with public singleton operations and move implementation work to non-runner owners without private methods or new commands.
- Refuse traversal in task/workspace identifiers at the native owner, and stop treating missing suite/lint evidence or unhandled Git states as clean results.
- Exercise the real published native Definitions owner plus standalone and late-owner metadata compatibility using a test-only dependency.

## [0.1.26] - 2026-12-31

### Added
- Add local, bounded verified file writes within an explicitly selected owned workspace. Preserve existing permission bits, reject unsafe paths and conflicting prior bytes, and return exact readback commitments without introducing a runner or remote write surface.
- Observe local checkout identity, native ancestry and independently expected registered push destinations through one generic helper, without exposing remote URLs or credentials.

### Fixed
- Preserve absent exit codes for signaled/non-exited shell children instead of converting them to zero. Native unsuccessful status remains unsuccessful in command results and audit counts.
- Preserve native shared-checkout read authorization and explicitly selected case-insensitive repository normalization without aliasing doubled suffixes.

## [0.1.25] - 2026-12-30

### Fixed
- Retain the validated parent-side source, declared callable and exact input commitments on every started manifest execution receipt, including cancellation, crash, invalid output and missing terminal proof. These commitments identify the submitted invocation; they never claim the callable completed or that child-supplied identity is trusted.
- Report the actually loaded Exec package version separately from the pinned interpreter version and executable digest.
- Validate any supplied runtime descriptor before launch, including direct supervisor calls without a source subtree; legacy Ruby delegation retains its existing policy.

## [0.1.24] - 2026-12-30

### Added
- Stage complete versioned source manifests for one exact JSON input per fresh isolated Ruby or configured CPython child. Preserve legacy public calls and batching.
- Bind parent-observed process/runtime/profile receipts to source, callable and exact input/output identities, with bounded cancellation and cleanup.
- Add optional source-bound trusted project reports with explicit complete-suite contracts and full report digests.

### Fixed
- Describe direct repeat execution accurately in lifecycle coverage and retain native read/write/network/process controls.

## [0.1.23] - 2026-12-28

### Fixed
- Permit Ruby's resolver to initialize inside the candidate sandbox by granting the canonical resolver configuration file only. Other system configuration, network access and child processes remain denied.
- Exercise real resolver loading and deterministic scratch configuration parsing through the native launcher.

## [0.1.22] - 2026-12-28

### Fixed
- Confine candidate content reads to declared scratch, entry, library and runtime paths; protected descendants override grants. Permit only the literal root directory required by dyld bootstrap, not its undeclared contents.
- Allocate PublicCall scratch outside private verifier temporary directories, retain bounded child failure diagnostics, and preserve write, network and fork restrictions.
- Add native positive and negative coverage for declared dependencies, undeclared home/system/adjacent-trial reads and nested protected controls.

## [0.1.21] - 2026-12-27

### Fixed
- Fix child stdin encoding for non-ASCII (UTF-8) payloads: the child entry reads stdin in binary mode and force-encodes to UTF-8 before JSON parsing. The seatbelt clears LANG/LC_ALL, so the child defaults to US-ASCII; without binmode + force_encoding, non-ASCII bytes raise `Encoding::InvalidByteSequenceError`.

## [0.1.20] - 2026-12-27

### Added
- Record the staged candidate source digest (`source_sha256`) on every successful public-call execution record, so the loaded selection is identified by the record and a probe rather than a restarted pid.
- Add cold process lifecycle coverage through the real seatbelt path: fresh start with a positive control and clean reaping, clean scratch per invocation, crash-mid-start and SIGKILL-during-boot reconciliation without duplicate calls, selection verification by probe plus source digest, rollback to the prior selection, and candidate self-claim / privilege scoping checks.
- Document the remaining boundary explicitly: the process boundary is not an OS sandbox; seatbelt read isolation is a deny-list of declared protected paths, while writes, network, and process-fork are hard-denied.

## [0.1.19] - 2026-12-27

### Changed
- Decline remote invocation, MCP tools and deferred MCP discovery when Exec is included in a host. Preserve the configurable singleton fleet predicates.
- Retire the dedicated filesystem `ls` wrapper and its discovery entry. Directory listing remains available through the allowlisted shell runner.

### Fixed
- Run native seatbelt verification on macOS CI for Ruby 3.4 and 4.0, while retaining fail-closed coverage on unsupported hosts. Require the native runtime in the macOS job.

## [0.1.18] - 2026-12-26

### Added
- Enforce OS-level seatbelt isolation on isolated candidate execution: reads denied for controller-protected paths, writes limited to the candidate scratch directory, network and process-fork denied. Record boundary, pid, uid, profile digest and protected paths on each successful launch. Report isolation_unavailable when the seatbelt runtime is absent.

## [0.1.17] - 2026-12-26

### Fixed
- fix: guard public_call_child entry point so discovery require is inert

## [0.1.16] - 2026-12-25

### Added
- Add bounded native public-call verification in a fresh process, returning untrusted observations only.

## [0.1.15] - 2026-12-25

### Changed
- Treat remote and MCP flags as surface availability; keep project verification local-only through runner exposure metadata and the approved caller's authorization checks.

## [0.1.14] - 2026-12-25

### Added
- Include failed RuboCop offense locations as project-relative path, cop, line, column, and severity, without source snippets.

## [0.1.13] - 2026-12-25

### Changed
- Create new offline project lockfiles without empty checksum entries; keep strict frozen checks and existing lockfiles unchanged.

## [0.1.12] - 2026-12-25

### Added
- Prepare approved local projects with `bundle lock --local` and `bundle check` before strict frozen verification, without rewriting an existing lockfile or exposing a remote/MCP runner.

## [0.1.11] - 2026-12-23

### Added
- Verify an approved project with its own frozen bundle. The local check requires passing examples and clean lint, and reports missing, incomplete or timed-out checks as failures.
- Respect host settings for Exec subscriptions and MCP discovery. Turning both off enables in-process project verification. Existing fleet defaults and runner signatures remain unchanged.

## [0.1.10] - 2026-05-23

### Added
- Runner definition metadata for Shell, Git, Bundler, and Filesystem operations.
- Filesystem runner wrappers for common local commands including `pwd`, `ls`, `mkdir`, `touch`, `cat`, `head`, `tail`, `wc`, `cp`, `mv`, and `rm`.
- Git runner wrappers for `diff`, `branch`, `log`, and `show`.

### Changed
- Shell-escape Git command arguments for staging, commits, repository creation, and filtered diffs.

## [0.1.9] - 2026-04-13

### Added
- `Git.clone` — shallow/branched clone with depth read from `Legion::Settings.dig(:fleet, :git, :depth)`
- `Git.fetch` — `git fetch --all --prune` or named remote
- `Git.checkout` — checkout ref or create new branch with `-b`
- `Worktree.create/remove/list` — `repo_path:` parameter passes `chdir:` to `Open3.capture3` for shared-worker correctness
- `Helpers::RepoMaterializer` — strategy-based repo materialization (`materialize/release`); Phase 1 implements `:clone` strategy with `credential_provider` injection
- `worktree_path` now checks `Legion::Settings.dig(:fleet, :workspace, :worktree_base)` before falling back to `:worktree, :base_dir`

## [0.1.8] - 2026-04-09

### Changed
- `LEGION_PYTHON_VENV` constant reads `LEGION_PYTHON_VENV` env var first, falls back to `~/.legionio/python`

## [0.1.7] - 2026-04-09

### Added
- Python venv integration: route bare `python3`/`pip3` commands to Legion-managed venv (`~/.legionio/python`)
- `python3`, `python`, `pip3`, `pip` added to sandbox allowlist
- Runtime venv resolution via `Constants.venv_python`/`.venv_pip`/`.venv_exists?` (no longer frozen at load time)

## [0.1.6] - 2026-03-30

### Changed
- update to rubocop-legion 0.1.7, resolve all offenses

## [0.1.5] - 2026-03-29

### Changed
- All runner methods (`Bundler`, `Shell`, `Git`) accept `**` for task system payload compatibility

### Fixed
- Checkpoint spec: use `File::NULL` and `git add -f file.rb` to bypass global gitignore, fixing flaky restore spec on macOS

## [0.1.4] - 2026-03-22

### Changed
- Added runtime dependencies on legion-cache, legion-crypt, legion-data, legion-json, legion-logging, legion-settings, and legion-transport to gemspec
- Updated spec_helper to require real sub-gem helpers instead of inline stubs; added Helpers::Lex stub

## [0.1.3] - 2026-03-20

### Fixed
- Gemspec missing `spec.files` declaration — gem build previously produced an empty gem with no files
- Entry point missing `require_relative` for `Helpers::Checkpoint` and `Helpers::Worktree`

## [0.1.2] - 2026-03-20

### Added
- `Helpers::Worktree` for git worktree creation, removal, and listing
- `Helpers::Checkpoint` for hidden-ref-based state snapshots and restore

## [0.1.1] - 2026-03-18

### Fixed
- `Git.push` default branch changed from `'master'` to `'main'` to match GitHub's default since 2020

## [0.1.0] - 2026-03-13

### Added
- Initial release
