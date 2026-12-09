#Requires -Version 7.0
param(
    [string] $ScoopDirectory
)
$ErrorActionPreference = 'Stop'
function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

$manifestPath = Join-Path $PSScriptRoot '..\bucket\zfm.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($ScoopDirectory) {
    Assert (Test-Json -Path $manifestPath -SchemaFile (Join-Path $ScoopDirectory 'schema.json')) 'The manifest must satisfy the Scoop schema'
}

$url = $manifest.architecture.'64bit'.url
$hash = $manifest.architecture.'64bit'.hash
Assert ($manifest.version -match '^\d+\.\d+\.\d+$') 'The version must be stable semver'
Assert ($url -match [regex]::Escape("/v$($manifest.version)/")) 'The download tag must match the manifest version'
Assert ($hash -match '^[a-fA-F0-9]{64}$') 'The SHA-256 must be valid'
Assert ($manifest.bin -eq 'ZFM.exe') 'Scoop must expose ZFM.exe'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('zfm-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $uri = [Uri] $url
    $assetPath = Join-Path $temp ([IO.Path]::GetFileName($uri.AbsolutePath))
    $checksumPath = Join-Path $temp 'SHA256SUMS.txt'
    Invoke-WebRequest -Uri $url -OutFile $assetPath
    $releaseUrl = $url.Substring(0, $url.LastIndexOf('/') + 1)
    Invoke-WebRequest -Uri "$($releaseUrl)SHA256SUMS.txt" -OutFile $checksumPath

    $actualHash = (Get-FileHash -LiteralPath $assetPath -Algorithm SHA256).Hash
    Assert ($actualHash -eq $hash) 'The manifest hash must match the official archive'
    $checksums = Get-Content -LiteralPath $checksumPath -Raw
    $entry = [regex]::Match($checksums, "(?im)^($hash)\s+\./$([regex]::Escape([IO.Path]::GetFileName($assetPath)))\s*$")
    Assert ($entry.Success) 'The official checksum list must contain the archive'

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($assetPath)
    try {
        Assert ($null -ne $archive.GetEntry('ZFM.exe')) 'The portable archive must contain ZFM.exe'
    } finally {
        $archive.Dispose()
    }

    Write-Output "PASS: ZFM $($manifest.version) manifest, official SHA-256, and portable archive."
} finally {
    $prefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not ([IO.Path]::GetFullPath($temp)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Test cleanup escaped TEMP.'
    }
    Remove-Item -LiteralPath $temp -Recurse -Force
}