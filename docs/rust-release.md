# Shared Rust release primitives

Use the smallest shared unit that preserves the project's existing release contract.
All examples use a placeholder for a merged main SHA.

| Action | Contract |
| --- | --- |
| validate-rust-release | Checkout with full history and tags, set up Rust, validate current version tag against a selected Cargo package and main ancestry. |
| rust-release-matrix.yml | Six native Linux/macOS/Windows targets; reusable workflow outputs a matrix. |
| build-rust-binary | Build a locked release binary, optionally run all-target tests; Rust is already installed. Optional `manifest-path`, `features`, `all-features`, `no-default-features` apply to tests and build alike. |
| generate-third-party-notices | Opt-in (`off` default), deterministic `THIRD_PARTY_NOTICES.md` for the locked dependency set of one target. See [third-party notices](third-party-notices.md). |
| package-rust-binary | Native smoke checks and tar.gz/zip packaging; explicit asset basename, optional extra files, optional `third-party-notices-file` and per-archive SHA-256 (LF-only, written after the final archive). |
| verify-release-assets | Linux verification of exact archive count, file names and matching individual checksums. |
| github-release | Create a verified draft on an existing tag or publish it without replacing existing assets. |
| publish-rust-crate | Trusted Publishing within the existing caller job; requires id-token: write and an appropriately registered publisher. |

## Example

```yaml
jobs:
  matrix:
    uses: KyrboForge/actions/.github/workflows/rust-release-matrix.yml@<SHA> # main
  build:
    needs: matrix
    strategy:
      fail-fast: false
      matrix: ${{ fromJSON(needs.matrix.outputs.matrix) }}
    runs-on: ${{ fromJSON(vars.RELEASE_RUNNERS || '{}')[matrix.target] || matrix.runner }}
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - uses: KyrboForge/actions/setup-rust@<SHA> # main
        with:
          cache: 'false'
      - uses: KyrboForge/actions/build-rust-binary@<SHA> # main
        with:
          binary: aoc
          target: ${{ matrix.target }}
      - uses: KyrboForge/actions/package-rust-binary@<SHA> # main
        with:
          binary: aoc
          target: ${{ matrix.target }}
          asset: aoc-toolkit-${{ github.ref_name }}-${{ matrix.target }}
          extra-files: |
            README.md
            LICENSE
      - uses: actions/upload-artifact@v7
        with:
          name: ${{ matrix.target }}
          path: dist/*
          if-no-files-found: error
```

In a tag-triggered publishing job, after downloading the artifacts and setting up Rust:

```yaml
- uses: KyrboForge/actions/verify-release-assets@<SHA> # main
  with:
    directory: ${{ runner.temp }}/release-dist
    count: '6'
- uses: KyrboForge/actions/github-release@<SHA> # main
  with:
    mode: draft
    directory: ${{ runner.temp }}/release-dist
    token: ${{ github.token }}
- uses: KyrboForge/actions/publish-rust-crate@<SHA> # main
- uses: KyrboForge/actions/github-release@<SHA> # main
  with:
    mode: publish
    directory: ${{ runner.temp }}/release-dist
    token: ${{ github.token }}
```

Keep contents: write and id-token: write confined to the publishing job.
Do not run publishing on pull requests. A pre-existing draft must be inspected
before retrying; the action does not overwrite published assets.

The reusable `rust-release.yml` workflow accepts the same additive inputs (`third-party-notices`,
`third-party-notices-file`, `third-party-notices-config`, `package`, `manifest-path`, `features`,
`all-features`, `no-default-features`); defaults keep existing archives unchanged. `third-party-notices-file`
is only accepted with `optional` (best-effort, completeness not verified); `required` always generates.

## Optional trusted release dependency cache

For a root Cargo workspace, set `cache-release: true` on the reusable
release job. Only tag push runs restore the dedicated release cache; they
never save it. A cache miss or eviction must not affect release correctness.
The scope includes target, actual runner, binary, package and feature flags;
rust-cache additionally hashes Rust/Cargo configuration and dependency inputs.
Workspace crates and Cargo-installed tools are not intentionally cached.
The release still builds, packages, computes checksums and generates notices
according to the consumer's existing contract.

Populate the matching scope with a separate non-publishing workflow on the
default branch, using the same pinned revision, runner overrides and graph
inputs as the release caller:

```yaml
name: Warm release dependencies
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  warm:
    uses: KyrboForge/actions/.github/workflows/rust-release.yml@<merged-sha>
    with:
      binary: aoc
      asset-prefix: cache-warm-unused
      runner-overrides: ${{ vars.RELEASE_RUNNERS || '{}' }}
      warm-cache-only: true
```

Warm-up rejects PRs, tags, non-default branches and nested manifests. It
runs a locked release build only; no tests, license notices, packaging,
uploading or publishing. Do not use the warm-up job as release validation
or pass its outputs to a publish job. Enable the cache on consumers only
after measuring restore cost versus cold compilation. Non-root workspaces
keep caching disabled until explicit workspace/target mapping is supported.

## Migration boundaries

- AoC Toolkit: use native matrix, tag validation, build/package, verification
  and draft/crate/publish primitives; preserve existing release environment,
  six platform assets, names, bundled files, smoke checks and publication order.
- Agenvil: reuse native matrix/build/package and tag validation; preserve
  unversioned asset names, existing tests and aggregate SHA256SUMS contract.
  Set smoke-version and checksum to false for compatibility.
- Binloom: preserve its cross/musl builds, legacy gzip assets, wrapper generation,
  protected-tag creation and workflow-dispatch version preparation. Reuse
  crate publication after verifying its Trusted Publishing configuration.
- Update consumer pins only after the shared PR is merged and tests pass.
  Remove obsolete inline steps as part of the migration, not beforehand.
- Keep existing release assets immutable. Do not remove historical tags or
  releases. Delete only merged, obsolete branches after confirming their status.

## Homebrew promotion

The shared tap updater requests native squash auto-merge only when the tap
requires an up-to-date `CI Gate` from GitHub Actions. If protection cannot
be verified, the generated formula PR remains available for manual review.
The trusted-label merge App is separate from the release App; do not grant
it the release automation bypass.
