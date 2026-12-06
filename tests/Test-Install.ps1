#Requires -Version 7.0
param(
    [Parameter(Mandatory)][string] $CandidateDirectory,
    [Parameter(Mandatory)][string] $ScoopDirectory
)
$ErrorActionPreference = 'Stop'
function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw "Assertion failed: $Message" }
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ('ego-install-test-' + [guid]::NewGuid().ToString('N'))
$registryPath = 'Software\EgoBucketTests\' + [guid]::NewGuid().ToString('N')
$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
$savedEnvironment = @{}
foreach ($name in @('SCOOP', 'SCOOP_GLOBAL', 'SCOOP_CACHE', 'XDG_CONFIG_HOME')) {
    $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
try {
    $env:SCOOP = Join-Path $temp 'scoop'
    $env:SCOOP_GLOBAL = Join-Path $temp 'global'
    $env:SCOOP_CACHE = Join-Path $temp 'cache'
    $env:XDG_CONFIG_HOME = Join-Path $temp 'config'
    foreach ($library in @('core', 'manifest', 'install', 'download', 'decompress', 'depends')) {
        . (Join-Path $ScoopDirectory "lib\$library.ps1")
    }
    $scoopConfig = @{ use_external_7zip = $true }
    # Exercise real Scoop extraction, junctions and shims without changing the user's PATH.
    function Add-Path([string[]] $Path, [switch] $Global) {
        Assert (-not $Global -and $Path[0].StartsWith($temp, [StringComparison]::OrdinalIgnoreCase)) 'Shim paths must stay in TEMP'
    }
    $manifestFile = Join-Path $CandidateDirectory 'ego-lite.json'
    Assert (Test-Json -Path $manifestFile -SchemaFile (Join-Path $ScoopDirectory 'schema.json')) 'The manifest must satisfy the Scoop schema'
    $manifest = Get-Content $manifestFile -Raw | ConvertFrom-Json
    $version = $manifest.version
    $dir = Join-Path $env:SCOOP "apps\ego-lite\$version"
    $original_dir = $dir
    $global = $false
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $packageName = "ego-$version-x64.crx3"
    Copy-Item (Join-Path $CandidateDirectory $packageName) $dir
    Copy-Item (Join-Path $CandidateDirectory 'scoop-support.zip') $dir
    foreach ($i in 0..1) {
        $file = @($packageName, 'scoop-support.zip')[$i]
        Assert ((Get-FileHash (Join-Path $dir $file)).Hash -eq $manifest.architecture.'64bit'.hash[$i]) 'Candidate hashes must match'
    }
    try { Invoke-Extraction -Path $dir -Name @($packageName, 'scoop-support.zip') -Manifest $manifest -ProcessorArchitecture '64bit' }
    catch {
        $log = Join-Path $dir '7zip.log'
        if (Test-Path $log) { Get-Content $log | Write-Host }
        throw
    }
    $common = Join-Path $dir 'Ego.Common.ps1'
    $content = Get-Content $common -Raw
    $userDataPath = Join-Path $temp 'localappdata\Citro Labs\ego\User Data'
    $isolated = $content -replace '(?m)^\$EgoRegistryPath = .*$', ('$EgoRegistryPath = ''' + $registryPath + '''')
    $isolated = $isolated -replace '(?m)^\$EgoUserDataPath = .*$', ('$EgoUserDataPath = ''' + $userDataPath + '''')
    Assert ($isolated -ne $content -and $isolated.Contains($userDataPath)) 'Isolation must replace production registry and user data paths'
    Set-Content $common $isolated -Encoding utf8
    Invoke-HookScript -HookType pre_install -Manifest $manifest -ProcessorArchitecture '64bit'
    Assert (-not (Test-Path (Join-Path $dir 'mini_installer_uncompressed.exe'))) 'The installer must be removed after extraction'
    Assert (-not (Test-Path (Join-Path $dir $packageName))) 'The extracted download must not remain in the application directory'
    $dir = link_current $dir
    create_shims $manifest $dir $false '64bit'
    Invoke-HookScript -HookType post_install -Manifest $manifest -ProcessorArchitecture '64bit'
    $key = $registry.OpenSubKey($registryPath)
    try { Assert ($key.GetValue('pv') -eq $version) 'The install hook must register the real version' }
    finally { $key.Dispose() }
    Assert ((Get-Item -LiteralPath $userDataPath -Force).LinkType -eq 'Junction') 'The install hook must create the User Data junction'
    foreach ($name in @('ego', 'ego-browser')) {
        Assert (Test-Path (Join-Path $env:SCOOP "shims\$name.cmd")) 'Scoop must create the launcher shim'
        $wrapper = Get-Content (Join-Path $dir "$name.cmd") -Raw
        Assert ($wrapper.Contains('-Action Register')) 'Each launcher must repair registration after reset'
    }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'ego-scoop.ps1') -Action Register -Directory $dir -Version $version
    Assert ($LASTEXITCODE -eq 0) 'Registration must work in the Windows PowerShell used by the launchers'
    Invoke-HookScript -HookType pre_uninstall -Manifest $manifest -ProcessorArchitecture '64bit'
    Invoke-HookScript -HookType uninstaller -Manifest $manifest -ProcessorArchitecture '64bit'
    $key = $registry.OpenSubKey($registryPath)
    try { Assert ($null -eq $key.GetValue('pv')) 'Uninstall must remove only the test registration' }
    finally { $key.Dispose() }
    Assert (-not (Get-Item -LiteralPath $userDataPath -Force -ErrorAction SilentlyContinue)) 'Uninstall must remove the owned User Data junction'
    Assert (Test-Path -LiteralPath (Join-Path $env:SCOOP 'persist\ego-lite\User Data')) 'Uninstall must preserve persisted User Data'
    Write-Output 'PASS: real Scoop schema, extraction, signed payload, install hooks, junction, shims, PowerShell 5.1 registration and uninstall hooks. No browser was launched.'
} finally {
    $registry.DeleteSubKeyTree($registryPath, $false)
    $registry.Dispose()
    foreach ($name in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process') }
    $prefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not ([IO.Path]::GetFullPath($temp)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Test cleanup escaped TEMP.' }
    $junction = Join-Path $temp 'scoop\apps\ego-lite\current'
    if (Test-Path $junction) {
        & attrib.exe -R /L $junction
        if ($LASTEXITCODE -ne 0) { throw 'Cannot clear the test junction attribute.' }
        [IO.Directory]::Delete($junction)
    }
    if (Test-Path $temp) { [IO.Directory]::Delete($temp, $true) }
}
