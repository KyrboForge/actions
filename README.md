# KyrboForge Actions

[![Quality Gate](https://sonarcloud.io/api/project_badges/measure?project=KyrboForge_actions&metric=alert_status)](https://sonarcloud.io/dashboard?id=KyrboForge_actions)
[![Maintainability](https://sonarcloud.io/api/project_badges/measure?project=KyrboForge_actions&metric=sqale_rating)](https://sonarcloud.io/dashboard?id=KyrboForge_actions)
[![Reliability](https://sonarcloud.io/api/project_badges/measure?project=KyrboForge_actions&metric=reliability_rating)](https://sonarcloud.io/dashboard?id=KyrboForge_actions)
[![Security](https://sonarcloud.io/api/project_badges/measure?project=KyrboForge_actions&metric=security_rating)](https://sonarcloud.io/dashboard?id=KyrboForge_actions)
[![Duplicated Lines](https://sonarcloud.io/api/project_badges/measure?project=KyrboForge_actions&metric=duplicated_lines_density)](https://sonarcloud.io/dashboard?id=KyrboForge_actions)

Small, reusable GitHub Actions maintained by KyrboForge.

## SonarQube Cloud

Secretless analysis and coverage reporting: see [onboarding](docs/sonar-cloud.md).
The `sonar-oidc` composite authenticates via OIDC; `sonar-artifact.yml`
reuses existing reports and `sonar-rust-oidc.yml` collects Rust coverage.

## `release-token`

Creates a short-lived installation token for the KyrboForge release GitHub
App, scoped to the repository running the workflow.

### Organization setup

Configure these values under **KyrboForge → Settings → Secrets and
variables → Actions** and grant the target repositories access:

- variable `RELEASE_APP_CLIENT_ID` — the GitHub App client ID;
- secret `RELEASE_APP_PRIVATE_KEY` — the complete generated PEM private key.

Install the GitHub App on each target repository and add it to the relevant
ruleset bypass list.

### Usage

```yaml
- uses: KyrboForge/actions/release-token@<full-commit-sha> # main
  id: release-token
  with:
    client-id: ${{ vars.RELEASE_APP_CLIENT_ID }}
    private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}

- uses: actions/checkout@v7
  with:
    ref: main
    fetch-depth: 0
    token: ${{ steps.release-token.outputs.token }}
```

The token is revoked automatically when the job finishes. Keep subsequent
steps that use it in the same job.

## `update-homebrew-tap`

Opens an update PR in [KyrboForge/homebrew-tap](https://github.com/KyrboForge/homebrew-tap)
for a package with a supported release asset layout. It detects versioned tarballs with per-archive checksums, unversioned tarballs with SHA256SUMS, or legacy macOS gzip binaries with SHA256SUMS. Ambiguous or incomplete layouts fail closed.

Install the release App on `homebrew-tap` with **Contents: write** and
**Pull requests: write**. The workflow token is scoped to the tap.
Expose `RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY` to the calling
repository. For manual runs, expose them to this repository as well.

Call the workflow after the job that publishes the GitHub Release. Tag-triggered callers can omit `package` and `tag`; they default to the calling repository name (lowercase) and ref name. Dispatch-based callers must explicitly supply the released tag. Override `binary` when the executable differs from the package name:

```yaml
jobs:
  update-homebrew-tap:
    needs: publish-release
    uses: KyrboForge/actions/.github/workflows/update-homebrew-tap.yml@<full-commit-sha> # main
    permissions:
      contents: read
    with:
      binary: aoc
      allow-prerelease: true
    secrets:
      release-app-private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

For a retry, run **Update Homebrew tap** from the Actions tab and enter the package and published tag. Prerelease promotion is opt-in (`allow-prerelease: true`) and only applies until the formula reaches its first stable version. After that, all prereleases are skipped, even if they have a higher version. Stable releases continue updating the same formula. No separate channels are created.
A repeated run reuses the open PR for the same package and tag. A version
already present in the tap is a no-op.

Native squash auto-merge is enabled by default (`auto-merge: false` opts out).
The workflow only requests it after verifying the exact same-repository release
PR/head and a formula-only diff. It requires the tap's active branch ruleset to
require at least one effective required status check, and
repository **Allow auto-merge** enabled. Strict or loose checks are supported. If the required
rules cannot be verified or the setting is off, the workflow leaves the PR for
manual merge and emits a warning. A missing ruleset must never become an
unchecked merge. Do not grant the release App a bypass for the tap CI rule.
GitHub enforces checks and reviews; the workflow never uses `--admin`.
Treat release branches as generated/immutable; native auto-merge can remain
enabled after subsequent authorized pushes. Cancel the request before manually
editing a release branch. Restrict release branch writes to trusted automation.


## `setup-rust`

Installs Rust and restores repository-local Cargo dependencies and build
artifacts through Rust Cache. Cache misses must not change correctness.
The cache key includes the compiler, OS/architecture, Cargo inputs, and
the job or explicit shared scope. Workspace crates and Cargo-installed
executables are not cached. Never place secrets in cached directories.

```yaml
- uses: KyrboForge/actions/setup-rust@<full-commit-sha> # main
  with:
    components: clippy,rustfmt
    shared-cache-key: native-debug
    cache-key: ${{ matrix.os }}-all-features
- run: cargo test --locked --all-features
```

Cache policy:

| Policy | Restore | Save |
| --- | --- | --- |
| `auto` (default) | yes | default-branch push or same-repository PR merge ref |
| `restore-only` | yes | never |
| `trusted` | yes | default-branch push, schedule or manual dispatch |
| `pull-request` | yes | same-repository PR merge ref only |
| `disabled` | no | never |

The legacy `cache: 'false'` overrides every policy. Fork PRs can restore,
but cannot save through this action. Never run untrusted PR code in a
privileged event or check it out into a trusted cache writer. GitHub's
cache service isolates PR merge refs from the default branch and other PRs;
PRs can fall back to compatible default-branch caches. Other providers must
preserve equivalent scope isolation before being used as trusted writers.

Use `shared-cache-key` only for compatible jobs (e.g. a trusted warmer
and native CI); leave it empty to retain job isolation. Separate extra
keys for profiles, targets, runner images/providers, feature combinations
and instrumentation. A tag release should use restore-only and a separate
release scope populated on trusted main; do not share with debug jobs or
cache final release binaries. The release cache is not enabled by this PR.

Other inputs: `toolchain` (stable by default), `components`,
`cache-directories` (additional paths, newline-separated). The
`cache-hit` output indicates an exact match; a fallback or miss is not
a test failure. Cache writes are best effort and entries are evictable.
Disable cache for formatting-only jobs. Run after checkout.

## `test-rust`

Opt-in nextest runner for locked all-target tests; Cargo remains the
default until a consumer verifies equivalent test coverage. Nextest is
installed from a pinned tool version via a SHA-pinned installer.

```yaml
- uses: KyrboForge/actions/test-rust@<full-commit-sha> # main
  with:
    runner: nextest
    doctests: 'true'
```

Doctests are separate and optional (the existing all-target Cargo command
does not include them). Nextest disables default filtering and fails on
an empty test set. Custom harnesses, examples/benches, feature matrices,
coverage instrumentation, and tests relying on process-level state need
consumer-specific parity checks. Keep Cargo where parity is not established.
No automatic fallback after a test failure: failures remain failures.

## Optional compiler cache

`setup-sccache` installs sccache v0.21.0 via a pinned Mozilla action and
enables the GitHub Actions backend. Its cache policy is the same as
`setup-rust`: only trusted main events and isolated same-repository
PR merge refs may write under the corresponding policy; other contexts
restore only. No new cache credentials or provider are required.
The wrapper is optional: installation failures fall back to rustc,
server communication failures use sccache's documented compiler fallback,
and pre-existing compiler wrappers are not overwritten. Cargo incremental
compilation is disabled only when the wrapper is enabled. No build or test
failure is ignored. Prefer separate namespaces for distinct runner
providers and build profiles. Do not put secrets in caches.
The upstream stats post-step is disabled; callers can collect stats with
`sccache --show-stats` on a best-effort basis.

## Shared native CI and cache warm-up

`rust-ci.yml` uses the setup/test actions at the same immutable revision
as the reusable workflow. It accepts `test-runner: nextest`,
`doctests: true`, and `verify-build: false` (only after validating that
the normal non-test dependency graph is covered). Existing defaults
remain Cargo, no doctests, and normal build verification. Set
`compiler-cache: true` to opt in to sccache for native CI, integration,
and trusted warm-up; compare end-to-end timing and cache statistics before
adopting it. Release builds remain unchanged.

Native debug cache keys include both platform and configured runner
label, and are shared with `rust-integration.yml` and
`rust-cache-warm.yml`. The setup action combines the explicit shared
scope and extra key because upstream rust-cache otherwise ignores the
extra key when shared-key is supplied.

A consumer can add a separate manual cache warmer (optionally trigger
on a default-branch dependency/toolchain change later):

```yaml
name: Warm Rust caches
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  warm:
    uses: KyrboForge/actions/.github/workflows/rust-cache-warm.yml@<merged-sha>
    with:
      platforms: '["ubuntu-24.04","ubuntu-24.04-arm","macos-15","macos-15-intel","windows-2025","windows-11-arm"]'
      runner-overrides: ${{ vars.CI_RUNNERS || '{}' }}
```

It rejects non-default-branch and untrusted events. Use the same runner
labels as native CI (including provider overrides); do not warm every
platform on every merge. The Linux integration job refreshes its matching
scope on main. Cache remains optional, not part of CI correctness.

## Runner routing

Configure organization or repository variables `CI_RUNNERS` (native
runner label -> actual runner label) and `RELEASE_RUNNERS` (Rust target
triple -> actual runner label). Repository variables override organization
variables according to GitHub's normal precedence. Explicit
`runner-overrides` inputs override the relevant map; release-specific
routes override the CI-derived native defaults. The default six native
platforms are unchanged. Cache warmers and builds use the resolved label
in their cache scope. Maps must be JSON objects of single runner-label
strings; invalid configuration fails closed, not silently on another
provider. Do not select paid or third-party runners until they have been
provisioned and tested for the expected OS and CPU architecture.

Example (only after provisioning):

```json
{"macos-15-intel":"macos-15-large"}
```

This changes the Intel runner only; other platforms keep existing routes.
An explicit legacy Linux integration `runner` input takes precedence.
With no explicit input, integration follows the shared CI map.

## Runner comparison benchmark

Use the reusable `rust-runner-benchmark.yml` workflow from a consumer's
manual default-branch workflow. It compares two explicitly provisioned
runner labels on the same revision and native Rust host, with identical
test runner, toolchain and build options. Both jobs start with a fresh
target directory, cache disabled, and dependencies fetched separately;
the second pass reuses the first pass's local target. GitHub step and job
timings report first/repeated tests, build, setup and fetch; queue times
and billing must be compared separately. Run at least three trials before
choosing a provider, and compare total billed minutes as well as elapsed time.

```yaml
name: Benchmark native runners
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  compare:
    uses: KyrboForge/actions/.github/workflows/rust-runner-benchmark.yml@<merged-sha>
    with:
      baseline-runner: macos-15-intel
      candidate-runner: macos-15-large
      expected-host: x86_64-apple-darwin
      test-runner: nextest
```

The example requires separately provisioning the paid Intel runner.
For Apple Silicon, use the actual provisioned alternate runner label
and `aarch64-apple-darwin` as expected host. Do not configure production
routing before a successful benchmark. This generic benchmark tests root
Cargo workspace all-targets/default features; projects with special
feature matrices, coverage or fixtures require a representative
project-specific comparison too. No runner is provisioned or activated by
this workflow, and it does not run on PRs or automatically on push.

## Rust platform matrix

The reusable matrix workflow defaults to native Linux, macOS and Windows
on x64 and ARM64. Each repository retains its own platform job and test
commands, so feature combinations, coverage and smoke tests are not
silently changed. The matrix job adds one lightweight Linux job per run.

```yaml
jobs:
  platform-matrix:
    uses: KyrboForge/actions/.github/workflows/rust-platform-matrix.yml@<full-commit-sha> # main
  platforms:
    needs: platform-matrix
    runs-on: ${{ matrix.os }}
    strategy:
      fail-fast: false
      matrix:
        os: ${{ fromJSON(needs.platform-matrix.outputs.platforms) }}
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - uses: KyrboForge/actions/setup-rust@<full-commit-sha> # main
        with:
          cache-key: ${{ matrix.os }}
      - run: cargo test --locked
```

Override the runner list in the calling matrix job only for a documented
compatibility or availability reason, for example:

```yaml
    with:
      platforms: '["ubuntu-24.04","ubuntu-24.04-arm","macos-15","macos-15-intel"]'
```

An explicit override replaces the entire default list. Keep it nonempty
and unique; remove the override once the missing platforms are supported.
This checks native builds, not every possible target triple or Linux distro.

## CI Gate

Use one stable required check named `CI Gate` in the repository's ruleset.
List every mandatory top-level CI job in the gate's `needs` (including
matrix jobs). GitHub aggregates the matrix result into its job ID.
Do not use job-level `continue-on-error` for required jobs.

```yaml
  ci-gate:
    name: CI Gate
    if: ${{ always() }}
    needs: [quality, test]
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions: {}
    steps:
      - uses: KyrboForge/actions/ci-gate@<full-commit-sha> # main
        with:
          results: ${{ toJSON(needs) }}
```

The action requires a nonempty needs object and rejects failed, skipped,
cancelled or invalid job results. Keep the workflow enabled for every PR;
avoid path filters on required workflows. Conditional work can be skipped
inside a required job, not by skipping the entire job. This action needs
Bash and jq (available on GitHub-hosted Ubuntu), no checkout of consumer
code, and no token privileges. Code scanning and independent required
workflows remain separate protections.

Only switch the repository ruleset from the old matrix checks to
`CI Gate` after the new check has appeared and passed. Update `needs`
when adding new required jobs. Do not remove independent security checks.


## Rust release primitives

These actions run inside the caller's jobs. Keep repository-specific release
triggers, CI gates, permissions, environment and publishing order in the caller.
Pin all shared actions to a merged main SHA. See [release examples](docs/rust-release.md).

`generate-third-party-notices` optionally adds a deterministic `THIRD_PARTY_NOTICES.md` to
Rust binary archives (default off, additive; `required` always generates from the dependency graph and rejects a pre-generated file). See [third-party notices](docs/third-party-notices.md).

## Versioning

Consumers should pin each shared action and reusable workflow to a full commit SHA with an inline `# main` comment. This preserves reproducibility and lets Renovate track the default branch. Configure the GitHub Actions manager to pin digests and group updates from `KyrboForge/actions` in the same PR, keeping the consumer's existing merge policy.

```json
{
  "packageRules": [
    {
      "matchManagers": ["github-actions"],
      "matchPackageNames": ["KyrboForge/actions", "KyrboForge/actions/**"],
      "pinDigests": true,
      "groupName": "KyrboForge shared actions"
    }
  ]
}
```

When introducing a new consumer, use a SHA from the merged `main` branch, not an unmerged PR head. Do not remove the branch comment. For a versioned external action, use the actual version or branch being tracked.

## Shared Renovate policy

Renovate Community Cloud can be installed on public and private repositories
without a paid plan. Install the GitHub App for the desired KyrboForge
repositories, then opt in through a repository configuration.

After this preset is merged to main, consume it with:

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": ["github>KyrboForge/actions:renovate-preset"]
}
```

The preset pins GitHub Actions, groups our shared action/workflow pins, and
allows Renovate-managed PR automerge for ordinary patch/minor/pin/digest
updates only after tests pass. Major and non-Cargo pre-1.0 minor updates stay manual; Cargo pre-1.0
minor updates are eligible only with the same required checks. These can
contain breaking API changes.
Repository-specific configuration remains possible. Do not enable this
preset before confirming that the repository's CI runs on dependency PRs,
the required CI Gate is enforced, and the Renovate
App has no bypass. Repositories without adequate CI should use
`config:recommended` with automerge disabled until qualified.

The shared policy uses `platformAutomerge: true`: GitHub enforces required
checks and reviews before merging eligible updates. Enable repository
**Allow auto-merge** and enforce CI Gate before adopting this preset.
Repositories not yet qualified must explicitly disable automerge in their
local configuration (including inherited package-rule eligibility).
The default `automerge: false` is intentional: only the explicit update-type
allowlist enables automerge. Major and pre-1.0 minor updates stay manual.
Never give the Renovate App a bypass for required checks.
The hosted app is configured separately from our GitHub Actions; no hosted
service credentials or privileged workflow are required for its discovery.

## Trusted label auto-merge

This is an opt-in alternative to native persistent auto-merge for reviewed
PRs. The `auto-merge` label is an explicit merge request; only actors on a
configured allowlist can authorize it. The automation records the exact PR
head SHA and label event in a comment authored by a dedicated GitHub App.
It requests a normal SHA-conditional squash merge. GitHub is the sole authority on whether all required checks, reviews and branch protections permit it. It never uses an administrator override.

### Organization setup

Create a **separate** GitHub App for trusted merges (do not reuse the release
App, which has ruleset bypass in some repositories). Repository permissions:
Contents read/write, Pull requests read/write, Metadata read-only. Install
only on opted-in repositories and do not add the App to any ruleset bypass
list. No subscription or webhook server is needed; Actions uses short-lived
installation tokens. Provide these Actions settings to opted-in repositories:

- variable `AUTO_MERGE_APP_CLIENT_ID`: App client ID;
- secret `AUTO_MERGE_APP_PRIVATE_KEY`: App private key;
- variable `AUTO_MERGE_APP_BOT`: exact App bot login, e.g.
  `kyrboforge-merge[bot]` (replace with your actual App login);
- variable `AUTO_MERGE_ACTORS`: JSON array of authorized GitHub logins, e.g.
  `["Obryko"]`. Add the exact authenticated ForgeBot/connector login only
  once it is known and explicitly approved. Do not authorize all bots.

Require at least one effective required status check on the default branch, with no bypass for the merge App. The recommended KyrboForge check remains CI Gate, but the merge workflow never assumes a specific check name or source. Existing required reviews,
thread resolution, code scanning, and other rules stay in force. This
workflow uses the normal merge endpoint, so native "Allow auto-merge" need
not be enabled for this particular label mechanism. Create `auto-merge`
and `do-not-merge` labels in each opted-in repo.

### Caller

Add a small caller to each repository after the shared workflow is merged.
Pin the merged SHA as usual. The first caller installation needs a normal
review and merge: a label cannot activate a workflow that is not yet on the
default branch. After installation, apply the label to a new reviewed PR.
Replace the CI workflow name for Homebrew with
`Homebrew CI` (it must exactly match the workflow's top-level name).

```yaml
name: Trusted auto-merge
on:
  pull_request_target:
    types: [labeled]
  workflow_run:
    workflows: ["CI"]
    types: [completed]
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: read

jobs:
  merge:
    uses: KyrboForge/actions/.github/workflows/auto-merge.yml@<merged-sha> # main
    with:
      client-id: ${{ vars.AUTO_MERGE_APP_CLIENT_ID }}
      bot-login: ${{ vars.AUTO_MERGE_APP_BOT }}
      allowed-actors: ${{ vars.AUTO_MERGE_ACTORS || '["Obryko"]' }}
    secrets:
      app-private-key: ${{ secrets.AUTO_MERGE_APP_PRIVATE_KEY }}
```

Never checkout PR code or run its scripts in this privileged caller. The
reusable workflow only uses the API, not untrusted code or artifacts.

### Stacked pull requests

Stack dependent changes using the preceding PR's head branch as the
child PR's base. Never enable native auto-merge or apply `auto-merge`
to a child targeting an intermediate branch. The trusted-label workflow
only accepts the repository's default branch, even if an intermediate
branch has required checks.

Merge the stack bottom-up, always into the default branch. After a
parent is squash-merged, restack the remaining commits on the updated
default branch (exclude the already merged parent commits), retarget the
next PR, inspect its diff, and require fresh CI and head-bound approval.
Only then apply `auto-merge`. Preserve the original intermediate head
until the remaining stack is safely restacked. Never use an automatic
merge into the parent branch as a substitute for restacking.

### Semantics and limitations

- Add `auto-merge` after reviewing the current PR head. If CI has not yet
  passed, GitHub refuses the merge. The bot retains the SHA-bound approval and retries on a configured PR workflow completion (regardless of outcome), a default-branch push, or manual dispatch on the default branch. The workflow names are wake-up triggers, not authorization or check requirements. No polling, branch update, direct push to main, or persistent native auto-merge request.
- A different head, removal/reapplication of the approval label, a
  `do-not-merge` label, draft conversion, or other relevant timeline
  changes invalidate the old approval. Remove and re-add `auto-merge`
  after reviewing a new head. The existing label alone is insufficient.
  No approval is transferred to a different SHA, including a branch update. Independently managed Renovate and release native requests are untouched.
- Only open, non-draft, same-repository PRs targeting the default branch
  qualify. An existing native auto-merge request is left alone. Fork PRs
  require manual handling.
- The API re-reads current labels/timeline and uses a SHA-conditional
  merge, which prevents merging a changed head. Label changes and the
  merge request cannot be one atomic API transaction: a very narrow
  concurrent revocation race remains. Use branch protection or close the
  PR to block a merge urgently. The label mechanism does not cancel
  independent Renovate or release native auto-merge requests.
- A missing/unverifiable required-check rule or unexpected API error fails closed. GitHub's refusal (HTTP 405/409) defers the merge without bypass. If external checks or reviews become satisfied without a configured workflow completion, run the trusted caller manually on the default branch or relabel after review. Check the workflow run and approval comment to troubleshoot.
- Roll out in one pilot repo first with a synthetic PR and both passing
  and failing CI. Confirm the dedicated App identity, required checks,
  and that downstream push workflows run. Then expand via reviewable
  caller PRs. No live merge is performed by contract tests.

## License

Licensed under the [MIT License](LICENSE).

### CI cost policy and migration

Loose required checks are supported; keep required checks, no bypass, and all other protections. Trusted merge never synchronizes branches; GitHub enforces strictness if configured. GitHub rejects conflicts and enforces all required checks/reviews. Loose checks do not prove compatibility with later main changes. The Renovate preset batches patch updates, limits parallel PRs/branches and uses `rebaseWhen: conflicted`; strict repositories must override this until migrated. Keep `platformAutomerge: false` and manual review for major and zero-major minor upgrades. Merge the shared policy, update consumers to a merged SHA, then disable only the up-to-date toggle. PR CI remains mandatory; a separate inexpensive integration workflow tests the merged main on Linux, and manual full CI remains available. Release builds must still validate tags and assets; do not rerun the full PR pipeline by default. This policy works with public and private repositories without Merge Queue.

## Reusable CI building blocks

Keep the top-level `CI Gate` job in each caller (required check name and source must not change). Use the language-agnostic `ci-gate` and `actionlint` composite actions. PR CI remains read-only and cancellable; integration on main is advisory and never a prerequisite inferred from a different commit.

For standard Rust native binaries, `rust-change-detection` runs after checkout with full history on a Linux x86_64 runner; only narrow documentation and reviewed version-only pure Rust dependency changes reduce the supported matrix. Unknown changes/manual runs use all configured platforms. `rust-ci.yml` runs tests/build on the selected runners and quality on the Linux baseline. `rust-integration.yml` is the Linux-only test/build specialization. Repositories with custom coverage, fixture setup, feature matrices or non-Rust tools keep those explicit jobs; do not force them through generic command strings.

`rust-release.yml` builds and packages all six native artifacts, executes native tests by default, and smoke-tests each binary. It does not publish or receive publishing secrets. The caller must validate the exact protected tag, run its required audit and specialized tests, and publish only after every required job succeeds. Only use `tests-already-validated: true` when an upstream successful full native CI job ran on that same release revision. A successful PR or advisory main check is not sufficient. Binloom's musl/cross builds and project-specific publishing remain separate. Always pin these reusable workflows to a merged SHA.
