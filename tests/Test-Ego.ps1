#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot
. "$repoRoot\scripts\Ego.Common.ps1"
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
Get-ChildItem -LiteralPath "$repoRoot\scripts", $PSScriptRoot -Filter '*.ps1' | ForEach-Object {
    $tokens = $null
    $parseErrors = $null
    [Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
    if ($parseErrors) { throw ($parseErrors | Out-String) }
}
$hash = 'a' * 64
$fixture = @{ response = @{ protocol = '4.0'; apps = @(@{
    appid = $EgoAppId; status = 'ok'; updatecheck = @{
        status = 'ok'; nextversion = '0.6.4.31'; pipelines = @(@{
            pipeline_id = 'full'; operations = @(
                @{ type = 'download'; size = 123; out = @{ sha256 = $hash }
                    urls = @(@{ url = 'https://dl5iyq18oa4ov.cloudfront.net/ego%20lite/stable/win/x64/0.6.4.31/id/package.crx3?Expires=1' }) },
                @{ type = 'crx3'; path = 'mini_installer_uncompressed.exe'; in = @{ sha256 = $hash } }
            )
        })
    }
}) }}
$json = $fixture | ConvertTo-Json -Depth 20 -Compress
$parsed = ConvertFrom-EgoResponse (")]}'`n" + $json)
Assert ($parsed.Version -eq '0.6.4.31' -and $parsed.Sha256 -eq $hash) 'The official response must parse'
$rotated = ConvertFrom-EgoResponse ($json.Replace('dl5iyq18oa4ov', 'd1klwchks1nojq'))
Assert ($rotated.Version -eq $parsed.Version) 'Official CDN rotation must be accepted'
Assert-Throws { ConvertFrom-EgoResponse ($json.Replace('dl5iyq18oa4ov.cloudfront.net', 'example.com')) } 'Unexpected official download'
Assert-Throws { ConvertFrom-EgoResponse ($json.Replace('cloudfront.net', 'cloudfront.net.example.com')) } 'Unexpected official download'
Assert-Throws { ConvertFrom-EgoResponse ($json.Replace('mini_installer_uncompressed.exe', '../setup.exe')) } 'Unsupported official package'
Assert-Throws { ConvertFrom-EgoResponse ($json.Replace('"full"', '"delta"')) } 'Expected one full'
Assert-Throws { ConvertFrom-EgoResponse ($json.Replace('0.6.4.31', 'latest')) } 'Official update check failed'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('ego-bucket-test-' + [guid]::NewGuid().ToString('N'))
$EgoRegistryPath = 'Software\EgoBucketTests\' + [guid]::NewGuid().ToString('N')
$EgoUserDataPath = Join-Path $temp 'localappdata\Citro Labs\ego\User Data'
$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
try {
    foreach ($version in @('0.6.4.28', '0.6.4.31')) {
        $dir = Join-Path $temp "scoop\apps\ego-lite\$version"
        New-Item -ItemType Directory -Path "$dir\$version\local-ego-daemon", "$dir\$version\ego-skills" -Force | Out-Null
        $source = Join-Path $temp 'fixture.cs'
        @"
using System.Reflection;
[assembly: AssemblyVersion("$version")]
[assembly: AssemblyFileVersion("$version")]
[assembly: AssemblyInformationalVersion("$version")]
public class Fixture {}
"@ | Set-Content -LiteralPath $source -Encoding ascii
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        & $compiler /nologo /target:library "/out:$dir\ego.exe" $source
        if ($LASTEXITCODE -ne 0) { throw 'Fixture compilation failed.' }
        Copy-Item -LiteralPath "$dir\ego.exe" -Destination "$dir\$version\chrome.dll"
        Copy-Item -LiteralPath "$dir\ego.exe" -Destination "$dir\$version\ego-browser.exe"
        Set-Content -LiteralPath "$dir\$version\resources.pak" -Value 'fixture'
        Set-EgoRegistration $dir $version
        $key = $registry.OpenSubKey($EgoRegistryPath)
        try { Assert ($key.GetValue('pv') -eq $version) 'Install and upgrade must register their real version' }
        finally { $key.Dispose() }
    }
    $oldDir = Join-Path $temp 'scoop\apps\ego-lite\0.6.4.28'
    Set-EgoRegistration $oldDir '0.6.4.28'
    $key = $registry.OpenSubKey($EgoRegistryPath, $true)
    try {
        Assert ($key.GetValue('pv') -eq '0.6.4.28') 'Launching a reset version must repair pv'
        $key.SetValue($EgoRegistryOwner, 'C:\other')
    } finally { $key.Dispose() }
    Assert-Throws { Set-EgoRegistration $oldDir '0.6.4.28' } 'another installation'
    Remove-EgoRegistration $oldDir '0.6.4.28'
    $key = $registry.OpenSubKey($EgoRegistryPath, $true)
    try {
        Assert ($key.GetValue('pv') -eq '0.6.4.28') 'Uninstall must preserve another installation'
        $key.SetValue($EgoRegistryOwner, (Join-Path $temp 'scoop'))
        $key.SetValue('unrelated', 'keep')
    } finally { $key.Dispose() }
    Remove-EgoRegistration $oldDir '0.6.4.28'
    $key = $registry.OpenSubKey($EgoRegistryPath)
    try {
        Assert ($null -eq $key.GetValue('pv') -and $key.GetValue('unrelated') -eq 'keep') 'Uninstall must only remove owned values'
    } finally { $key.Dispose() }
    $registry.DeleteSubKeyTree($EgoRegistryPath)
    $key = $registry.CreateSubKey($EgoRegistryPath)
    try {
        $key.SetValue('pv', '0.6.4.28', 'String')
        $child = $key.CreateSubKey('unmanaged')
        $child.Dispose()
    } finally { $key.Dispose() }
    Assert-Throws { Set-EgoRegistration $oldDir '0.6.4.28' } 'unmanaged browser'
    $key = $registry.OpenSubKey($EgoRegistryPath, $true)
    try { $key.DeleteSubKey('unmanaged') } finally { $key.Dispose() }
    Set-EgoRegistration $oldDir '0.6.4.28'
    $key = $registry.OpenSubKey($EgoRegistryPath)
    try { Assert ($key.GetValue($EgoRegistryOwner) -eq (Join-Path $temp 'scoop')) 'A verified pv-only legacy key can be adopted' }
    finally { $key.Dispose() }

    $originalRegistration = ${function:Set-EgoRegistration}.ToString()
    try {
        $write = '$key.SetValue(''pv'', $Version, ''String'')'
        $broken = $originalRegistration.Replace($write, 'throw ''simulated registry write failure''')
        Assert ($broken -ne $originalRegistration) 'The failure fixture must replace the write'
        Set-Item Function:Set-EgoRegistration ([scriptblock]::Create($broken))
        Assert-Throws { Set-EgoRegistration (Join-Path $temp 'scoop\apps\ego-lite\0.6.4.31') '0.6.4.31' } 'simulated registry write failure'
        $key = $registry.OpenSubKey($EgoRegistryPath)
        try { Assert ($key.GetValue('pv') -eq '0.6.4.28') 'A failed write must preserve the previous pv' }
        finally { $key.Dispose() }
    } finally { Set-Item Function:Set-EgoRegistration ([scriptblock]::Create($originalRegistration)) }
    Assert-Throws { Set-EgoRegistration $oldDir '0.6.4.31' } 'Payload version mismatch'
    Assert-Throws { Test-EgoSignature "$oldDir\ego.exe" } 'Invalid Citro Labs signature'
    Assert-Throws { Test-EgoHash "$oldDir\ego.exe" $hash 1 } 'SHA-256 mismatch'

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $badZip = Join-Path $temp 'traversal.zip'
    $archive = [IO.Compression.ZipFile]::Open($badZip, 'Create')
    try { $archive.CreateEntry('../escape.txt') | Out-Null } finally { $archive.Dispose() }
    Assert-Throws { Expand-EgoArchive $badZip (Join-Path $temp 'unpacked') } 'Unsafe archive path'

    $persistData = Join-Path $temp 'scoop\persist\ego-lite\User Data'
    Set-EgoUserDataLink $oldDir
    $linkItem = Get-Item -LiteralPath $EgoUserDataPath -Force
    Assert ($linkItem.LinkType -eq 'Junction' -and (Get-EgoJunctionTarget $linkItem) -ieq $persistData) 'Register must link User Data to Scoop persist'
    Set-Content -LiteralPath (Join-Path $persistData 'marker.txt') -Value 'keep'
    Set-EgoUserDataLink (Join-Path $temp 'scoop\apps\ego-lite\0.6.4.31')
    Remove-EgoUserDataLink $oldDir
    Assert (-not (Get-Item -LiteralPath $EgoUserDataPath -Force -ErrorAction SilentlyContinue)) 'Unregister must remove owned User Data junction'
    Assert ((Get-Content -LiteralPath (Join-Path $persistData 'marker.txt') -Raw).Trim() -eq 'keep') 'Unregister must preserve persisted User Data'

    New-Item -ItemType Directory -Path $EgoUserDataPath -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $EgoUserDataPath 'real.txt') -Value 'real'
    Assert-Throws { Set-EgoUserDataLink $oldDir } 'Existing user data found'
    Remove-EgoUserDataLink $oldDir
    Assert (Test-Path -LiteralPath (Join-Path $EgoUserDataPath 'real.txt')) 'Unregister must not delete a real User Data directory'
    Remove-Item -LiteralPath $EgoUserDataPath -Recurse -Force

    $otherData = Join-Path $temp 'other-data'
    New-Item -ItemType Directory -Path $otherData -Force | Out-Null
    New-Item -ItemType Junction -Path $EgoUserDataPath -Target $otherData | Out-Null
    Assert-Throws { Set-EgoUserDataLink $oldDir } 'points to another location'
    Remove-EgoUserDataLink $oldDir
    Assert ((Get-Item -LiteralPath $EgoUserDataPath -Force).LinkType -eq 'Junction') 'Unregister must preserve a foreign junction'
    [IO.Directory]::Delete($EgoUserDataPath)

    Write-Output 'PASS: response validation, full packages, URL trust, versions, registry ownership, rollback, signatures, hashes, archive paths and User Data junction.'
} finally {
    $registry.DeleteSubKeyTree($EgoRegistryPath, $false)
    $registry.Dispose()
    $prefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not ([IO.Path]::GetFullPath($temp)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Test cleanup escaped TEMP.' }
    if (Test-Path -LiteralPath $temp) { [IO.Directory]::Delete($temp, $true) }
}
