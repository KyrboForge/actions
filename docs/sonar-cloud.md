# SonarQube Cloud onboarding

Sonar is an opt-in reporting workflow, not a required CI Gate. Keep existing
tests, Clippy, dependency audits, and coverage floors. Do not change rulesets
until the first real analysis and baseline have been reviewed.

1. Import the GitHub organization into SonarQube Cloud, then import each
   repository with the exact key in its `sonar-project.properties`.
   Confirm project visibility matches GitHub (especially private projects).
2. Disable automatic analysis for CI-based projects to avoid conflicting
   analyses. Set organization Actions variable `SONAR_ORGANIZATION` to the
   actual Sonar organization key. Configure `SONAR_TOKEN` as an Actions secret
   with analysis permission, accessible only to the selected repositories.
   On Free use a personal analysis token; on Team prefer a scoped organization
   token. Never commit analysis credentials or private badge tokens.
3. Set repository Actions variable `SONAR_ENABLED=true` only after that
   project's import and visibility are confirmed. Run the workflow manually
   on main or push to main; inspect the coverage import and baseline.
4. Analysis on same-repository PRs targeting main can decorate the PR; skip
   forks and Dependabot without secrets. Do not use pull_request_target to
   analyze PR code. For private repositories opt in only after accepting the
   external source-code processing. A missing token must never silently
   publish a misleading empty coverage result.
5. The public README badges use the expected project keys. Verify project
   keys, badge URLs, visibility and the first analysis before merging those
   badge changes. Private projects get a dashboard link only.

The reusable Rust workflow collects one Linux LCOV report and keeps its
instrumented cache separate from normal test caches. This is an extra build
for repos without existing coverage. Existing instrumented jobs should reuse
their reports via the composite `sonar-scan` action. Keep token exposure
limited to the scanner step, and use full checkout history.

Public badge metric IDs: alert_status, coverage, sqale_rating,
reliability_rating, security_rating, duplicated_lines_density. Get canonical
URLs from the project's Information > Badges screen.
