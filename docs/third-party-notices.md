# Third-party notices for Rust binary releases

Tooling support for shipping a `THIRD_PARTY_NOTICES.md` beside the binary, the application `LICENSE`
and the README in each archive. It is **not legal advice and not a blanket compliance guarantee**;
see [residual review](#residual-legal-and-technical-review). The feature is opt-in: with the default
`third-party-notices: off` archives, checksums and behavior of existing callers are unchanged,
except that Windows `.sha256` files are now LF-only (see [checksum fix](#checksum-line-endings)).

## Tool evaluation

Both tools were run (cargo-about 0.8.4, cargo-deny 0.22.3, macOS arm64) on a synthetic crate with a
`MIT OR Apache-2.0` dependency, an optional `MPL-2.0` dependency and a `cfg(windows)` dependency.

| Criterion | cargo-about 0.8.4 (chosen) | cargo-deny 0.22.3 |
| --- | --- | --- |
| Purpose | License attribution generation | License/ban/advisory policy gate |
| Notice text | Emits license text per license id plus the using crates (JSON, templates) | None; `cargo deny list` prints only license ids per crate |
| Target selection | `--target`: the `cfg(windows)` dependency was excluded for a Linux target | `list` showed the Windows-only dependency on a Linux run; `check` supports `--target`/`[graph]` |
| Features | `--features`, `--all-features`, `--no-default-features` | Same flags for `check`; none for `list` |
| Lockfile | `--locked`/`--frozen` honored | `--locked`/`--offline` honored |
| SPDX `OR` | Resolved by the order of `accepted` (first accepted wins); the dual crate was attributed once under Apache-2.0 | `list` reports every alternative; policy only checks that one is allowed |
| Unaccepted/missing license | `--fail` exits nonzero | `check licenses` exits nonzero (policy only) |
| MPL-2.0 source | No source location in output; the wrapper adds one from the registry/git source or repository | Not provided |
| Determinism | Stable order from cargo metadata; the wrapper additionally sorts blocks and rows and strips absolute paths | n/a |
| Maintenance/CI cost | Embark Studios, active; one checksummed binary per OS, no extra compilation | Same maintainer; larger scope than needed |

Decision: cargo-about generates attribution; cargo-deny remains a separate optional policy gate that a
consumer may run in its own audit job (it cannot replace notice generation). Pin: cargo-about `0.8.4`, with
per-platform SHA-256 digests embedded in
`generate-third-party-notices/install-cargo-about.ps1` (Linux/macOS/Windows, x86_64 and ARM64). The
installer verifies the digest before extraction; bump version and digests together.

## What is generated, and what is not

For the locked graph of one `package` / `target` / feature selection, excluding build and dev
dependencies (`about.toml`: `ignore-build-dependencies`, `ignore-dev-dependencies`):

- one `## License: <SPDX id>` section per distinct license text, listing each crate (name, version,
  declared license expression, authors, source link) followed by the full text;
- Apache-2.0 crates: any `NOTICE`, `NOTICE.txt` or `NOTICE.md` in the crate root is reproduced;
- MPL-2.0 crates (obligation: MPL-2.0 §3.2(a), Executable Form must be accompanied by information on how
  to obtain the Source Code Form by reasonable means): each row carries an HTTPS `MPL Source Code Form`
  link (crates.io download URL for registry crates, a `/tree/<commit>` URL for GitHub git sources, else
  the declared repository) and generation fails if none can be derived;
- MIT/BSD/ISC/Zlib/0BSD and similar: license text with the copyright holders only as far as the license
  file found by cargo-about contains them. If cargo-about falls back to a canonical SPDX template (as for
  a fixture without license files), the original copyright line is not available.

The shared policy accepts Apache-2.0, MIT, BSD-2/3-Clause, ISC, Unicode-3.0, Unicode-DFS-2016, Zlib, 0BSD
and MPL-2.0. Anything else (or missing metadata) fails generation; use a custom configuration to widen it.

## Inputs

`generate-third-party-notices` (and the identically named inputs on `rust-release.yml`):

| Input | Default | Meaning |
| --- | --- | --- |
| `third-party-notices` | `off` | `off`: nothing. `optional`: on any failure emit a warning and package without notices. `required`: any failure fails the job before packaging; no archive or checksum is produced. Other values fail. |
| `third-party-notices-file` | empty | `optional` mode only; rejected with an error in `required` mode. Workspace-relative pre-generated Markdown used instead of generating. Unvalidated beyond a structural check (heading, nonempty body, no unresolved license title, MPL source links): completeness against the dependency graph is not verified, so it is best-effort. Exclusive with the config input. |
| `third-party-notices-config` | shared `about.toml` | Workspace-relative cargo-about configuration replacing the shared policy; allowed in `required` mode because notices are still generated from the graph by cargo-about. |
| `binary`, `target` | required | Same as `build-rust-binary`. |
| `package`, `manifest-path`, `features`, `all-features`, `no-default-features` | empty / `Cargo.toml` / false | Must match what was built. `build-rust-binary` accepts the same inputs for tests and build. |

Output `file` is the absolute path of the validated file (empty when none). `package-rust-binary` takes
it as `third-party-notices-file`, stages it as `THIRD_PARTY_NOTICES.md` and fails if an extra file
already uses that name (case-insensitively). The checksum is computed after the final archive is built.
All inputs are validated and passed through environment variables, never interpolated into a shell. Paths
must be workspace-relative, free of `..` and links.

## Using it

Per-target generation in each matrix job reuses the toolchain and `Cargo.lock` already prepared by the
build; it runs `cargo fetch --locked` and `cargo about` only, with no extra compilation, and never runs
`build.rs`. Feature and target selection therefore match the shipped binary exactly. Because the graph is
per target, notices can differ between platforms (for example a Windows-only crate).

```yaml
jobs:
  release:
    uses: KyrboForge/actions/.github/workflows/rust-release.yml@<MERGED_SHA> # main
    with:
      binary: aoc
      third-party-notices: required
```

Step-level use (jobs that follow the [release example](rust-release.md)):

```yaml
- id: notices
  uses: KyrboForge/actions/generate-third-party-notices@<MERGED_SHA> # main
  with:
    third-party-notices: required
    binary: aoc
    target: ${{ matrix.target }}
- uses: KyrboForge/actions/package-rust-binary@<MERGED_SHA> # main
  with:
    binary: aoc
    target: ${{ matrix.target }}
    asset: aoc-toolkit-${{ github.ref_name }}-${{ matrix.target }}
    extra-files: |
      README.md
      LICENSE
    third-party-notices-file: ${{ steps.notices.outputs.file }}
```

Inside `rust-release.yml` the sibling actions are referenced as `$/<path>`, GitHub's syntax resolving in
the reusable workflow's own repository at its own commit (no unpinnable self-reference). actionlint 1.7.12
does not know this syntax, so `.github/actionlint.yaml` ignores exactly that diagnostic for exactly those
three references in `rust-release.yml`. CI calls `./.github/workflows/rust-release.yml` end to end (see
[Validation](#validation)) so resolution is exercised on real runners; **it was not verifiable locally**. If it fails, replace the three references by SHA-pinned `KyrboForge/actions/...` references to a
previously merged commit and drop the ignore.

## Validation

- `tests/third_party_notices_test.rb` (offline synthetic fixtures, set `CARGO_ABOUT_PATH` to the pinned
  binary): OR choice, MPL source and text, target/feature selection, missing/unaccepted license and missing
  MPL source failing closed, optional warning, determinism across checkouts, tar.gz and zip contents,
  post-archive LF checksum, collision rejection and unchanged no-notice archives. Zip tests need `pwsh`.
- `tests/rust_release_test.rb`: build flags and validation, workflow wiring, YAML and `bash -n`.
- `tests/third_party_notices_test.rb` also generates against the committed `tests/fixtures/release-smoke`
  (offline path crates with authentic MIT, Apache-2.0 and MPL-2.0 license files plus an Apache `NOTICE`)
  and asserts crate names and versions, license texts, the NOTICE and the MPL Source Code Form link, and
  determinism.
- CI smoke job: `required` notices with a native Windows ZIP and checksum inspection.
- CI end-to-end smoke (non-publishing): `release-smoke-off` and `release-smoke-required` call
  `./.github/workflows/rust-release.yml` on the PR revision for the committed fixture on all six native
  targets (distinct `asset-prefix` each). `verify-release-smoke` downloads the artifacts and runs
  `verify-release-assets` plus `tests/verify-release-smoke.sh`: archive names, valid LF-only checksums,
  README/LICENSE preserved, no `THIRD_PARTY_NOTICES.md` when off, expected notice content when required.
  The fixture is built with `--manifest-path`; the root `.cargo/config.toml` (`target-dir = "target"`)
  keeps the binary at `target/<triple>/release`, as `package-rust-binary` expects.

## Migration

- **AoC Toolkit** (`release.yml`, `build` job; add after the matrix steps and replace the
  `package-rust-binary` ref; do not change this repository from here):

  ```yaml
  - id: notices
    uses: KyrboForge/actions/generate-third-party-notices@<MERGED_SHA> # main
    with:
      third-party-notices: required
      binary: aoc
      target: ${{ matrix.target }}
  - uses: KyrboForge/actions/package-rust-binary@<MERGED_SHA> # main
    with:
      binary: aoc
      target: ${{ matrix.target }}
      asset: aoc-toolkit-${{ github.ref_name }}-${{ matrix.target }}
      extra-files: |
        README.md
        LICENSE
      third-party-notices-file: ${{ steps.notices.outputs.file }}
  ```

  Add `package: aoc-toolkit` and the feature inputs used by the release build (match `build-rust-binary`)
  if the binary is not the root package; `required` makes the six archives fail rather than ship
  without notices. Archive names and the set of files are otherwise unchanged (plus
  `THIRD_PARTY_NOTICES.md`).
- **Agenvil**: can adopt the same two steps; keep `checksum: false` and its aggregate `SHA256SUMS` job.
  Notice files land in the archives before aggregation, so the aggregate digest must be computed after
  packaging. Not adoptable unmodified if its archives are assembled outside
  `package-rust-binary`.
- **Binloom**: not yet. Its musl/cross builds and inline packaging do not use `build-rust-binary` or
  `package-rust-binary`, and legacy asset names must stay. It may run `generate-third-party-notices` with
  the matching `target` after its cross build (the graph needs only `cargo fetch`/cargo-about on the host)
  and add the file to its inline archive step; this has not been exercised.

## Checksum line endings

`package-rust-binary` previously wrote `.sha256` with `Set-Content`, producing CRLF on Windows. It now
writes `<hash>  <name>\n` (ASCII, LF, no BOM) after the final archive on every OS. `sha256sum -c` and
`verify-release-assets` accept it; consumers parsing the old CRLF output must tolerate LF.

## Residual legal and technical review

Maintainers remain responsible for:

- non-standard or custom license texts, `license-file` crates and license-text confidence below the
  tool's threshold;
- the choice made for dual-licensed (`OR`) crates (here, `accepted` order) and for `AND` expressions;
- NOTICE files outside the crate root and attribution requirements not captured in metadata;
- vendored or statically linked C/C++ libraries and bundled sources invisible to `cargo metadata`
  (for example `-sys` crates building bundled code);
- the Rust standard library and toolchain notices, and runtime or compiler-support code linked into the binary;
- build-only dependencies (excluded by the shared policy even if code they generate is shipped);
- musl, cross-compilation images and system libraries linked into the final binary;
- MPL-2.0 wording of the source offer and whether links remain available for the support period;
- whether the author, source link and copyright text is accurate for the shipped version.
