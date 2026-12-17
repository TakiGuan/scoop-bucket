#Requires -Version 7.0
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')][string] $Repository = 'TakiGuan/scoop-bucket',
    [string] $OutputDirectory = (Join-Path ([IO.Path]::GetTempPath()) ('ego-release-' + [guid]::NewGuid().ToString('N'))),
    [string] $Proxy,
    [string] $PackagePath,
    [switch] $Publish
)
. "$PSScriptRoot\Ego.Common.ps1"
function Invoke-Gh([string[]] $Arguments) {
    $output = & gh @Arguments
    if ($LASTEXITCODE -ne 0) { throw "GitHub command failed: $($Arguments[0..1] -join ' ')" }
    return $output
}
if ($Publish -and $env:ALLOW_BINARY_MIRROR -ne 'true') {
    throw 'Binary mirroring is disabled. Set ALLOW_BINARY_MIRROR=true to enable publication.'
}
$repoRoot = Split-Path $PSScriptRoot
$manifestPath = Join-Path $repoRoot 'bucket\ego-lite.json'
$update = Get-EgoUpdate $Proxy
$previous = if (Test-Path -LiteralPath $manifestPath) { Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json } else { $null }
if ($previous) {
    if ([version]$update.Version -lt [version]$previous.version) { throw 'The official version is older than the bucket version.' }
    if ($update.Version -eq $previous.version -and $update.Sha256 -ne $previous.architecture.'64bit'.hash[0]) {
        throw 'The official package changed without a version change. Manual review is required.'
    }
}
Write-Host "Official browser version: $($update.Version)"
if ($Publish -and $previous -and $update.Version -eq $previous.version) {
    $release = Invoke-Gh @('api', "repos/$Repository/releases/tags/ego-lite-$($update.Version)") | ConvertFrom-Json
    if ($release.draft) { throw 'The current manifest points to a draft release.' }
    $assetNames = @("ego-$($update.Version)-x64.crx3", 'scoop-support.zip')
    for ($i = 0; $i -lt $assetNames.Count; $i++) {
        $asset = @($release.assets | Where-Object name -eq $assetNames[$i])
        if ($asset.Count -ne 1 -or $asset[0].digest -ne "sha256:$($previous.architecture.'64bit'.hash[$i])") {
            throw "The current release is missing or has changed: $($assetNames[$i])"
        }
    }
    Write-Host 'The bucket is current and its release assets match.'
    return
}

$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $OutputDirectory) { throw "Output directory already exists: $OutputDirectory" }
New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
$packageName = "ego-$($update.Version)-x64.crx3"
$package = Join-Path $OutputDirectory $packageName
if ($PackagePath) {
    Copy-Item -LiteralPath $PackagePath -Destination $package
} else {
    $options = @{ Uri = $update.Url; OutFile = $package; TimeoutSec = 900; UseBasicParsing = $true }
    if ($Proxy) { $options.Proxy = $Proxy }
    Invoke-WebRequest @options
}
Test-EgoHash $package $update.Sha256 $update.Size
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ego-verify-' + [guid]::NewGuid().ToString('N'))
try {
    Expand-EgoArchive $package (Join-Path $scratch 'crx')
    $mini = Join-Path $scratch 'crx\mini_installer_uncompressed.exe'
    Test-EgoSignature $mini
    Expand-EgoArchive $mini (Join-Path $scratch 'browser')
    Test-EgoPayload (Join-Path $scratch 'browser\Chrome-bin') $update.Version -Signatures
    $support = Join-Path $scratch 'support'
    New-Item -ItemType Directory -Path $support | Out-Null
    foreach ($name in @('ego-scoop.ps1', 'Ego.Common.ps1')) {
        $content = (Get-Content -LiteralPath (Join-Path $PSScriptRoot $name) -Raw) -replace '\r?\n', "`r`n"
        [IO.File]::WriteAllText((Join-Path $support $name), $content, [Text.UTF8Encoding]::new($false))
        (Get-Item -LiteralPath (Join-Path $support $name)).LastWriteTime = [datetime]'2000-01-01T00:00:00'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($support, (Join-Path $OutputDirectory 'scoop-support.zip'))
} finally {
    if (Test-Path -LiteralPath $scratch) { [IO.Directory]::Delete($scratch, $true) }
}
$supportHash = (Get-FileHash -LiteralPath (Join-Path $OutputDirectory 'scoop-support.zip') -Algorithm SHA256).Hash.ToLowerInvariant()
$tag = "ego-lite-$($update.Version)"
$baseUrl = "https://github.com/$Repository/releases/download/$tag"
$manifest = [ordered]@{
    version = $update.Version
    description = 'Ego browser and agent CLI, extracted from the signed official Windows package.'
    homepage = 'https://lite.ego.app/'
    license = @{ identifier = 'Proprietary'; url = 'https://lite.ego.app/terms' }
    depends = 'main/7zip'
    architecture = @{ '64bit' = @{
        url = @("$baseUrl/$packageName", "$baseUrl/scoop-support.zip")
        hash = @($update.Sha256, $supportHash)
    }}
    pre_install = @(
        'if ($global) { throw "Only per-user installation is supported." }',
        '& "$dir\ego-scoop.ps1" -Action Prepare -Directory $dir -Version $version'
    )
    bin = @(@('ego.cmd', 'ego'), @('ego-browser.cmd', 'ego-browser'))
    shortcuts = @(, @('ego.exe', 'Ego Lite', '--force-renderer-accessibility=basic'))
    persist = 'User Data'
    post_install = '& "$dir\ego-scoop.ps1" -Action Register -Directory $dir -Version $version'
    pre_uninstall = '& "$dir\ego-scoop.ps1" -Action CheckStopped -Directory $dir -Version $version'
    uninstaller = @{ script = '& "$dir\ego-scoop.ps1" -Action Unregister -Directory $dir -Version $version' }
    notes = @('User data is stored in Scoop persist, with a junction at %LOCALAPPDATA%\Citro Labs\ego\User Data.',
        'Close Ego before updating. The pv registration tracks the real selected version.',
        'The vendor updater is not installed. Existing updater services are not changed.')
}
$candidate = Join-Path $OutputDirectory 'ego-lite.json'
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $candidate -Encoding utf8
[ordered]@{
    version = $update.Version; officialEndpoint = 'https://update.citrolabs.ai/service/update2'
    officialAppId = $EgoAppId; packageSha256 = $update.Sha256; packageSize = $update.Size
    signer = 'CITRO LABS PTE. LIMITED'
    supportSha256 = $supportHash
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutputDirectory 'provenance.json') -Encoding utf8
"$($update.Sha256)  $packageName`n$supportHash  scoop-support.zip" |
    Set-Content -LiteralPath (Join-Path $OutputDirectory 'SHA256SUMS') -Encoding ascii
Write-Host "Verified release candidate: $OutputDirectory"
if (-not $Publish) { return }

$notes = Join-Path $OutputDirectory 'release-notes.md'
@"
Official Ego Windows x64 browser $($update.Version).

The CRX3 payload is unchanged from the official update service. Its size and SHA-256 were checked against the official response. The embedded installer and browser binaries passed Citro Labs Authenticode validation. No vendor installer was executed.

Browser binaries remain subject to https://lite.ego.app/terms. This is an unofficial personal Scoop package.
"@ | Set-Content -LiteralPath $notes -Encoding utf8
$existing = & gh release view $tag --repo $Repository --json databaseId,isDraft,assets 2>$null | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) {
    Invoke-Gh @('release', 'create', $tag, '--repo', $Repository, '--draft', '--title', "Ego $($update.Version)", '--notes-file', $notes) | Out-Null
    $existing = Invoke-Gh @('release', 'view', $tag, '--repo', $Repository, '--json', 'databaseId,isDraft,assets') | ConvertFrom-Json
}
foreach ($name in @($packageName, 'scoop-support.zip', 'SHA256SUMS', 'provenance.json')) {
    if (@($existing.assets | Where-Object name -eq $name).Count -eq 0) {
        if (-not $existing.isDraft) { throw "Published release is missing $name. Refusing to modify it." }
        Invoke-Gh @('release', 'upload', $tag, (Join-Path $OutputDirectory $name), '--repo', $Repository) | Out-Null
    }
}
# Drafts are addressable by ID, while the tag endpoint only resolves published releases.
$release = Invoke-Gh @('api', "repos/$Repository/releases/$($existing.databaseId)") | ConvertFrom-Json
foreach ($name in @($packageName, 'scoop-support.zip', 'SHA256SUMS', 'provenance.json')) {
    $asset = @($release.assets | Where-Object name -eq $name)
    $expected = (Get-FileHash -LiteralPath (Join-Path $OutputDirectory $name) -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($asset.Count -ne 1 -or $asset[0].digest -ne "sha256:$expected") { throw "Release asset verification failed: $name" }
}
if ($release.draft) { Invoke-Gh @('release', 'edit', $tag, '--repo', $Repository, '--draft=false') | Out-Null }
$published = Invoke-Gh @('api', "repos/$Repository/releases/tags/$tag") | ConvertFrom-Json
if ($published.draft) { throw 'The release is still a draft.' }
# Only advertise a version after all immutable assets have been verified and published.
New-Item -ItemType Directory -Path (Split-Path $manifestPath) -Force | Out-Null
Copy-Item -LiteralPath $candidate -Destination $manifestPath
Write-Host "Manifest updated after publishing $tag."
