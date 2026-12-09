param([Parameter(Mandatory)][string]$Directory)

$ErrorActionPreference = 'Stop'
$version = '0.8.4'
$platform = switch ("$env:RUNNER_OS/$env:RUNNER_ARCH") {
    'Linux/X64'     { 'x86_64-unknown-linux-musl', 'c7381aa0cdc41fc0ee662cec8daa260da7817ad8ddea04cd4ddad425460adf14' }
    'Linux/ARM64'   { 'aarch64-unknown-linux-musl', '33e0d54c0366308095fdb9101642d281b224131299e1c62001f43aa02bb3573e' }
    'macOS/X64'     { 'x86_64-apple-darwin',       'e918d49c481f43eb17da92c406839d5c01d480261d8026a017f3d23706009d0d' }
    'macOS/ARM64'   { 'aarch64-apple-darwin',      'd5255ead3ac861a11c785bf19d4f70f16e59ac8b9519c312da61213d3d57351d' }
    'Windows/X64'   { 'x86_64-pc-windows-msvc',    'd5c38fb914bbad57c6a7d58c4847315bc3fe11efbe4fb51b3c515f997a56ceb7' }
    'Windows/ARM64' { 'aarch64-pc-windows-msvc',   '39d8f5498df1bc4c61b4c64067eb600d2432700a7a7b347ef479d147cc48b067' }
    default { throw 'No pinned cargo-about archive for this runner OS and architecture' }
}
$triple, $checksum = $platform
$archive = Join-Path $Directory "cargo-about-$version-$triple.tar.gz"
$url = "https://github.com/EmbarkStudios/cargo-about/releases/download/$version/$(Split-Path -Leaf $archive)"
$ProgressPreference = 'SilentlyContinue'
Invoke-WebRequest -Uri $url -OutFile $archive -TimeoutSec 60
if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $checksum) {
    throw 'cargo-about archive checksum mismatch'
}
tar -xzf $archive -C $Directory --strip-components 1
if ($LASTEXITCODE -ne 0) { throw 'Could not extract cargo-about' }
$executable = if ($IsWindows) { 'cargo-about.exe' } else { 'cargo-about' }
$path = Join-Path $Directory $executable
if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Missing cargo-about executable' }
$path
