#Requires -Version 7.0
param(
    [string] $ScoopDirectory
)
$ErrorActionPreference = 'Stop'
function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

$manifestPath = Join-Path $PSScriptRoot '..\bucket\cua-driver.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($ScoopDirectory) {
    Assert (Test-Json -Path $manifestPath -SchemaFile (Join-Path $ScoopDirectory 'schema.json')) 'The manifest must satisfy the Scoop schema'
}

$url = $manifest.architecture.'64bit'.url
$hash = $manifest.architecture.'64bit'.hash
$extractDir = $manifest.architecture.'64bit'.extract_dir
Assert ($manifest.version -match '^\d+\.\d+\.\d+$') 'The version must be stable semver'
Assert ($url -match [regex]::Escape("/cua-driver-rs-v$($manifest.version)/")) 'The download tag must match the manifest version'
Assert ($extractDir -eq "cua-driver-rs-$($manifest.version)-windows-x86_64") 'The extract_dir must match the archive root'
Assert ($hash -match '^[a-fA-F0-9]{64}$') 'The SHA-256 must be valid'
Assert ($manifest.bin -eq 'cua-driver.exe') 'Scoop must expose cua-driver.exe'
Assert ($null -ne $manifest.pre_install -and $null -eq $manifest.post_install -and $null -ne $manifest.pre_uninstall) 'Lifecycle hooks must match direct MCP mode'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('cua-driver-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
try {
    $uri = [Uri] $url
    $fileName = [IO.Path]::GetFileName($uri.AbsolutePath)
    $assetPath = Join-Path $temp $fileName
    $checksumPath = Join-Path $temp 'SHA256SUMS'
    Invoke-WebRequest -Uri $url -OutFile $assetPath
    $releaseUrl = $url.Substring(0, $url.LastIndexOf('/') + 1)
    Invoke-WebRequest -Uri "$($releaseUrl)SHA256SUMS" -OutFile $checksumPath

    $actualHash = (Get-FileHash -LiteralPath $assetPath -Algorithm SHA256).Hash
    Assert ($actualHash -eq $hash) 'The manifest hash must match the official archive'
    $checksums = Get-Content -LiteralPath $checksumPath -Raw
    $entry = [regex]::Match($checksums, "(?im)^($hash)\s+$([regex]::Escape($fileName))\s*$")
    Assert ($entry.Success) 'The official checksum list must contain the archive'

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($assetPath)
    try {
        Assert ($null -ne $archive.GetEntry("$extractDir/cua-driver.exe")) 'The archive must contain cua-driver.exe'
        Assert ($null -ne $archive.GetEntry("$extractDir/cua-driver-uia.exe")) 'The archive must contain cua-driver-uia.exe'
    } finally {
        $archive.Dispose()
    }

    Write-Output "PASS: Cua Driver $($manifest.version) manifest, official SHA-256, and archive."
} finally {
    $prefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not ([IO.Path]::GetFullPath($temp)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Test cleanup escaped TEMP.'
    }
    Remove-Item -LiteralPath $temp -Recurse -Force
}
