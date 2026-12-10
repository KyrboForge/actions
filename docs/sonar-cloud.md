# SonarQube Cloud onboarding

Import and bind each repository in SonarQube Cloud. Confirm project
visibility matches GitHub, especially private projects, and disable automatic
analysis in each project. Enable Secretless analysis for GitHub Actions in the
Sonar organization. No Actions secret or Sonar organization/enable variable
is needed for the OIDC workflows. The authentication action returns the
bound organization and project key and a short-lived project-scoped token.
Only the scanner step receives the token.

Use `sonar-oidc` for direct static analysis, `sonar-artifact.yml` to scan
existing same-run coverage artifacts, and `sonar-rust-oidc.yml` to collect
Rust coverage in a separate read-only job. Grant `id-token: write` only to
the analysis job (or its reusable workflow call); the test jobs do not need
it. Fork PRs and Dependabot are skipped, as are non-default-branch pushes
and manual runs. Never use pull_request_target to analyze PR code.

The former token-based `sonar-scan` and `sonar-rust.yml` remain temporarily
for existing pinned consumers during migration. Do not use them in new
workflows. Remove the stored token and variables only after all consumers
are migrated and the new authentication is verified.

Reporting is separate from required CI Gate. Preserve tests, Clippy, audits
and existing coverage thresholds. Inspect baseline and real coverage import
before enforcing any Sonar quality gate. Public badges use the expected
project key; verify it against the bound project. Private projects have
dashboard links only, never private badge tokens.

The shared OIDC scanner restores `~/.sonar/cache` (analyzer packages) using
an OS/architecture-specific weekly key and prefix fallback. This refreshes
immutable entries at most once per week per platform rather than uploading
an identical archive on every main push. Only successful default-branch push or
manual analyses save the cache; PRs restore only. Cache failures are
best-effort and do not hide scanner failures. No credentials, source or
coverage files are cached. This is separate from the instrumented Cargo cache.
