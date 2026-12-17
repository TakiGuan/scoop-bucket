#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw "Assertion failed: $Message" }
}
function Assert-Throws([scriptblock] $Body, [string] $Pattern) {
    try { & $Body } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected error: $Pattern"
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ego-publish-test-' + [guid]::NewGuid().ToString('N'))
$oldMirror = $env:ALLOW_BINARY_MIRROR
try {
    $fixtureScripts = Join-Path $temp 'repo\scripts'
    New-Item -ItemType Directory -Path $fixtureScripts | Out-Null
    Copy-Item -Path "$PSScriptRoot\..\scripts\*.ps1" -Destination $fixtureScripts
    $package = Join-Path $temp 'fixture.crx3'
    Set-Content -LiteralPath $package -Value 'offline publication fixture'
    $fake = @{ Version = '0.6.4.31'; Hash = (Get-FileHash $package).Hash.ToLowerInvariant()
        Size = (Get-Item $package).Length; Release = $null; BadDigest = $true; Calls = [Collections.Generic.List[string]]::new() }
    # Replace only upstream I/O and payload checks in a disposable copy. Unit and real-package tests cover those boundaries.
    @'
function Get-EgoUpdate { [pscustomobject]@{ Version = $fake.Version; Sha256 = $fake.Hash; Size = $fake.Size } }
function Expand-EgoArchive { }
function Test-EgoSignature { }
function Test-EgoPayload { }
'@ | Add-Content -LiteralPath (Join-Path $fixtureScripts 'Ego.Common.ps1')
    function gh {
        $a = @($args)
        $global:LASTEXITCODE = 0
        $fake.Calls.Add(($a[0..1] -join ' '))
        switch ($a[0..1] -join ' ') {
            'release view' {
                if (-not $fake.Release) { $global:LASTEXITCODE = 1; return }
                @{ databaseId = 123; isDraft = $fake.Release.draft; assets = $fake.Release.assets } | ConvertTo-Json -Depth 5 -Compress
            }
            'release create' { $fake.Release = @{ draft = $true; assets = @() } }
            'release upload' {
                Assert ($fake.Release.draft) 'Upload only into a draft'
                $file = $a[3]
                $fake.Release.assets += @{ name = Split-Path $file -Leaf; digest = 'sha256:' + (Get-FileHash $file).Hash.ToLowerInvariant() }
            }
            'release edit' { $fake.Release.draft = $false }
            default {
                if ($a[0] -ne 'api') { throw "Unexpected mocked gh call: $($a -join ' ')" }
                if (-not $fake.Release) { $global:LASTEXITCODE = 1; return }
                if ($fake.Release.draft -and $a[1] -like '*/tags/*') { $global:LASTEXITCODE = 1; return }
                $json = $fake.Release | ConvertTo-Json -Depth 5 -Compress
                if ($fake.BadDigest) { $json = $json.Replace('sha256:', 'bad:') }
                $json
            }
        }
    }
    $updater = Join-Path $fixtureScripts 'Update-Ego.ps1'
    $manifestPath = Join-Path $temp 'repo\bucket\ego-lite.json'
    $env:ALLOW_BINARY_MIRROR = 'true'
    Assert-Throws { & $updater -PackagePath $package -OutputDirectory "$temp\failed" -Publish } 'Release asset verification failed'
    Assert (-not (Test-Path $manifestPath)) 'Failed asset verification must not advertise a version'
    Assert ($fake.Release.draft) 'Failed verification must leave the release unpublished'
    Assert (-not $fake.Calls.Contains('release edit')) 'Do not publish before verification'

    $fake.BadDigest = $false
    $uploads = @($fake.Calls | Where-Object { $_ -eq 'release upload' }).Count
    & $updater -PackagePath $package -OutputDirectory "$temp\retry" -Publish
    Assert (Test-Path $manifestPath) 'First publication must create the bucket manifest'
    $publishedManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    Assert ($publishedManifest.shortcuts.Count -eq 1 -and $publishedManifest.shortcuts[0] -is [object[]] -and
        $publishedManifest.shortcuts[0].Count -eq 3 -and
        $publishedManifest.shortcuts[0][0] -eq 'ego.exe' -and $publishedManifest.shortcuts[0][1] -eq 'Ego Lite' -and
        $publishedManifest.shortcuts[0][2] -eq '--force-renderer-accessibility=basic') 'Shortcuts must serialize as an array of arrays'
    Assert (-not $fake.Release.draft) 'The manifest must refer to a published release'
    Assert (@($fake.Calls | Where-Object { $_ -eq 'release upload' }).Count -eq $uploads) 'A retry must reuse verified draft assets'
    Assert ((Get-FileHash "$temp\failed\scoop-support.zip").Hash -eq (Get-FileHash "$temp\retry\scoop-support.zip").Hash) 'Support archives must be reproducible'

    & $updater -PackagePath $package -OutputDirectory "$temp\current" -Publish
    Assert (-not (Test-Path "$temp\current")) 'A verified current release must not rebuild or download'
    $before = (Get-FileHash $manifestPath).Hash
    $fake.BadDigest = $true
    Assert-Throws { & $updater -PackagePath $package -Publish } 'current release is missing or has changed'
    $fake.BadDigest = $false
    $fake.Hash = 'b' * 64
    Assert-Throws { & $updater -PackagePath $package -Publish } 'changed without a version change'
    $fake.Hash = (Get-FileHash $package).Hash.ToLowerInvariant()
    $fake.Version = '0.6.4.28'
    Assert-Throws { & $updater -PackagePath $package -Publish } 'older than the bucket version'
    Assert ((Get-FileHash $manifestPath).Hash -eq $before) 'Rejected updates must preserve the manifest'
    Write-Output 'PASS: draft ordering, failed digest, retry, reproducible assets, first manifest, current release, hash mutation and downgrade.'
} finally {
    $env:ALLOW_BINARY_MIRROR = $oldMirror
    $prefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not ([IO.Path]::GetFullPath($temp)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Test cleanup escaped TEMP.' }
    if (Test-Path $temp) { [IO.Directory]::Delete($temp, $true) }
}
