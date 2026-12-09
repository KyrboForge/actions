param([string]$CargoAboutPath)

$ErrorActionPreference = 'Stop'

function Get-WorkspaceFile([string]$Path) {
    if ($Path -notmatch '^[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*\z' -or ($Path -split '/') -contains '..') {
        throw 'Expected a workspace-relative file path'
    }
    $current = (Get-Location).Path
    foreach ($component in ($Path -split '/')) {
        $current = Join-Path $current $component
        $item = Get-Item -LiteralPath $current -Force
        if ($item.LinkType) { throw 'Workspace paths must not use links' }
    }
    if ($item.PSIsContainer) { throw 'Expected a regular file' }
    $item.FullName
}

function Get-HttpsSource([string]$Url) {
    if ($Url -cmatch '^https://[A-Za-z0-9.-]+(?::[0-9]+)?(?:/[A-Za-z0-9._~/%+@-]*)?\z') { $Url }
}

function Format-LicenseText([string]$Text) {
    (($Text -replace '\r\n?', "`n").TrimEnd() -split "`n" | ForEach-Object { "    $_" }) -join "`n"
}

function Test-Notice([string]$Content, [string]$Header) {
    $lines = $Content -split "`n"
    if ($lines[0] -cne $Header -or [string]::IsNullOrWhiteSpace(($lines | Select-Object -Skip 1) -join "`n")) {
        throw 'Notice must have the expected package heading and a body'
    }
    foreach ($section in ($Content -csplit '(?m)^## ' | Select-Object -Skip 1)) {
        $title, $body = $section -split "`n", 2
        if ($title -match '\b(UNKNOWN|UNLICENSED|UNACCEPTED|NOASSERTION)\b') { throw 'Unresolved license in notice' }
        if ($title -match '\bMPL-2\.0\b') {
            $rows = [regex]::Matches($body, '(?m)^- [^\n]+')
            if ($rows.Count -eq 0) { throw 'MPL-2.0 section is missing package entries' }
            foreach ($row in $rows) {
                if ($row.Value -cnotmatch '\[MPL Source Code Form\]\(<([^ <>]+)>\)' -or -not (Get-HttpsSource $Matches[1])) {
                    throw 'MPL-2.0 package is missing its source location'
                }
            }
        }
    }
}

if ($env:NOTICE_MODE -ceq 'off') { return }
if ($env:NOTICE_MODE -cnotin @('optional', 'required')) { throw 'Invalid third-party-notices mode' }

try {
    foreach ($name in @($env:BINARY, $env:TARGET)) {
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*\z') { throw 'Invalid binary or target name' }
    }
    if ($env:PACKAGE -and $env:PACKAGE -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*\z') { throw 'Invalid package name' }
    if ($env:FEATURES -and $env:FEATURES -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.+?/-]*(?:[ ,]+[A-Za-z0-9_][A-Za-z0-9_.+?/-]*)*\z') {
        throw 'Invalid Cargo features'
    }
    if ($env:ALL_FEATURES -cnotin @('true', 'false') -or $env:NO_DEFAULT_FEATURES -cnotin @('true', 'false')) {
        throw 'Invalid Cargo feature flag'
    }
    # A pre-generated file cannot be checked for completeness against the dependency graph.
    if ($env:NOTICE_FILE -and $env:NOTICE_MODE -ceq 'required') {
        throw 'third-party-notices-file is not supported with required notices; use generation (optionally with third-party-notices-config)'
    }
    if ($env:NOTICE_FILE -and $env:NOTICE_CONFIG) { throw 'Choose a pre-generated notice or a cargo-about config' }
    $manifest = Get-WorkspaceFile $env:MANIFEST
    if ((Split-Path -Leaf $manifest) -cne 'Cargo.toml') { throw 'Expected a Cargo.toml manifest' }
    $metadata = cargo metadata --format-version 1 --no-deps --frozen --manifest-path $manifest
    if ($LASTEXITCODE -ne 0) { throw 'Could not identify release Cargo package' }
    $packages = ($metadata | ConvertFrom-Json).packages
    $release = if ($env:PACKAGE) {
        $packages | Where-Object { $_.name -ceq $env:PACKAGE }
    } else {
        $packages | Where-Object { $_.manifest_path -ceq $manifest }
    }
    if (@($release).Count -ne 1 -or -not ($release.targets | Where-Object { $_.name -ceq $env:BINARY -and $_.kind -contains 'bin' })) {
        throw 'Cannot identify the binary package; set package for a virtual workspace or a different member'
    }
    if ($release.name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*\z') { throw 'Invalid release package name' }
    $header = '# Third-party notices for ' + $release.name
    $scratch = Join-Path $env:RUNNER_TEMP ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $scratch | Out-Null

    if ($env:NOTICE_FILE) {
        $content = [IO.File]::ReadAllText((Get-WorkspaceFile $env:NOTICE_FILE)) -replace '\r\n?', "`n"
    } else {
        $config = if ($env:NOTICE_CONFIG) { Get-WorkspaceFile $env:NOTICE_CONFIG } else { Join-Path $PSScriptRoot 'about.toml' }
        if (-not $CargoAboutPath) { $CargoAboutPath = & "$PSScriptRoot/install-cargo-about.ps1" -Directory $scratch }

        # Cargo metadata resolves workspace and target variants before cargo-about filters the graph.
        cargo fetch --locked --manifest-path $manifest
        if ($LASTEXITCODE -ne 0) { throw 'Could not fetch the locked Cargo graph' }
        $aboutArgs = @('about', 'generate', '--frozen', '--fail', '--format', 'json', '--config', $config,
            '--manifest-path', $release.manifest_path, '--target', $env:TARGET)
        if ($env:ALL_FEATURES -ceq 'true') { $aboutArgs += '--all-features' }
        if ($env:NO_DEFAULT_FEATURES -ceq 'true') { $aboutArgs += '--no-default-features' }
        if ($env:FEATURES) {
            foreach ($feature in ($env:FEATURES -split '[ ,]+')) { $aboutArgs += @('--features', $feature) }
        }
        # cargo-about refuses redirected stdout under PowerShell (encoding issues); write to a file instead.
        $jsonFile = Join-Path $scratch 'about.json'
        & $CargoAboutPath @aboutArgs --output-file $jsonFile
        if ($LASTEXITCODE -ne 0) { throw 'cargo-about could not resolve the release licenses' }
        $report = [IO.File]::ReadAllText($jsonFile, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -Depth 100
        if (-not $report.crates -or $null -eq $report.licenses) { throw 'Missing cargo-about graph or license list' }

        $blocks = [Collections.Generic.List[string]]::new()
        $covered = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($license in $report.licenses) {
            if ($license.id -notmatch '^[A-Za-z0-9][A-Za-z0-9.+-]*\z' -or [string]::IsNullOrWhiteSpace($license.text)) {
                throw 'Unresolved license or missing license text'
            }
            $rows = [Collections.Generic.List[string]]::new()
            foreach ($use in $license.used_by) {
                $crate = $use.crate
                if ($crate.id -ceq $release.id) { continue }
                [void]$covered.Add($crate.id)
                $repository = Get-HttpsSource $crate.repository
                $source = if ($crate.source -cin @('registry+https://github.com/rust-lang/crates.io-index', 'sparse+https://index.crates.io/')) {
                    "https://crates.io/api/v1/crates/$($crate.name)/$($crate.version)/download"
                } elseif ($crate.source -cmatch '^git\+(https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(?:\?[^#]*)?#([a-f0-9]{40})\z') {
                    ($Matches[1] -replace '\.git\z', '') + '/tree/' + $Matches[2]
                } else {
                    $repository
                }
                $row = '- `{0} {1}`' -f $crate.name, $crate.version
                if ($crate.license) { $row += ' (declared: ' + [Net.WebUtility]::HtmlEncode(($crate.license -replace '\s+', ' ')) + ')' }
                if ($crate.authors) { $row += ' — ' + [Net.WebUtility]::HtmlEncode((($crate.authors -join ', ') -replace '\s+', ' ')) }
                if ($license.id -ceq 'MPL-2.0') {
                    if (-not $source) { throw "MPL-2.0 source location missing for $($crate.name) $($crate.version)" }
                    $row += " — [MPL Source Code Form](<$source>)"
                } elseif ($source) { $row += " — [Source](<$source>)" }
                if ($repository -and $repository -cne $source) { $row += " — [Repository](<$repository>)" }
                if ($license.id -ceq 'Apache-2.0') {
                    foreach ($notice in (Get-ChildItem -LiteralPath (Split-Path -Parent $crate.manifest_path) -File | Where-Object Name -Match '^NOTICE(?:\.(?:txt|md))?\z' | Sort-Object Name)) {
                        if ($notice.LinkType) { throw 'Apache NOTICE must be a regular file' }
                        $row += "`n`n    $($notice.Name):`n`n" + (Format-LicenseText ([IO.File]::ReadAllText($notice.FullName)))
                    }
                }
                $rows.Add($row)
            }
            if ($rows.Count -gt 0) {
                $rows.Sort([StringComparer]::Ordinal)
                $blocks.Add("## License: $($license.id)`n`n" + ($rows -join "`n`n") + "`n`n" + (Format-LicenseText $license.text))
            }
        }
        foreach ($entry in $report.crates) {
            if ($entry.package.id -cne $release.id -and -not $covered.Contains($entry.package.id)) {
                throw "No selected license text for $($entry.package.name) $($entry.package.version)"
            }
        }
        $blocks.Sort([StringComparer]::Ordinal)
        $content = "$header`n`nThird-party Cargo dependencies for ``$env:TARGET``. See LICENSE for the application license.`n"
        if ($blocks.Count) {
            if ($blocks -cmatch '^## License: MPL-2\.0\n') {
                $content += "`nFor packages under MPL-2.0, use the Source Code Form links below to obtain the covered source under MPL-2.0.`n"
            }
            $content += "`n" + ($blocks -join "`n`n") + "`n"
        }
    }

    Test-Notice $content $header
    $file = Join-Path $scratch 'THIRD_PARTY_NOTICES.md'
    [IO.File]::WriteAllText($file, $content)
    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "file=$file" -Encoding utf8
} catch {
    if ($scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
    if ($env:NOTICE_MODE -ceq 'required') { throw }
    Write-Output '::warning::Third-party notices could not be prepared. Packaging without notices.'
    Write-Warning $_.Exception.Message
}
