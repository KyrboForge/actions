# KyrboForge Actions

Small, reusable GitHub Actions maintained by KyrboForge.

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
- uses: KyrboForge/actions/release-token@<full-commit-sha>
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
for `binloom` or `aoc-toolkit`. It verifies both published macOS archives
against their release checksums and updates the existing formula.

Install the release App on `homebrew-tap` with **Contents: write** and
**Pull requests: write**. The workflow token is scoped to the tap.
Expose `RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY` to the calling
repository. For manual runs, expose them to this repository as well.

Call the workflow after the job that publishes the GitHub Release. Replace
`publish-release` and `needs.publish-release.outputs.tag` with the publishing
job and tag expression from the caller:

```yaml
jobs:
  update-homebrew-tap:
    needs: publish-release
    uses: KyrboForge/actions/.github/workflows/update-homebrew-tap.yml@<full-commit-sha>
    permissions:
      contents: read
    with:
      package: aoc-toolkit
      tag: ${{ needs.publish-release.outputs.tag }}
    secrets:
      release-app-private-key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}
```

For a prerelease or a retry, run **Update Homebrew tap** from the Actions tab
and enter the package and published tag. Enable **Allow promotion of a
prerelease** only when intentionally publishing that version to the tap.
A repeated run reuses the open PR for the same package and tag. A version
already present in the tap is a no-op.

## Versioning

Consumers should pin the action to a full commit SHA.

## License

Licensed under the [MIT License](LICENSE).
