#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$EgoAppId = '{712B23BF-E734-4038-BE42-D5736B6D9570}'
$EgoRegistryPath = 'Software\Citro Labs\Update\Clients\{A1C510F7-9F72-4268-BFF2-1483F1902A8B}'
$EgoRegistryOwner = 'EgoLiteScoopRoot'
$EgoUserDataPath = Join-Path $env:LOCALAPPDATA 'Citro Labs\ego\User Data'

function ConvertFrom-EgoResponse([string] $Content) {
    $json = $Content -replace '^\)\]\}''\r?\n', ''
    $response = ($json | ConvertFrom-Json).response
    $apps = @($response.apps | Where-Object { $_.appid -eq $EgoAppId })
    if ($response.protocol -ne '4.0' -or $apps.Count -ne 1 -or $apps[0].status -ne 'ok') {
        throw 'Unexpected official update response.'
    }
    $check = $apps[0].updatecheck
    if ($check.status -ne 'ok' -or $check.nextversion -notmatch '^\d+\.\d+\.\d+\.\d+$') {
        throw "Official update check failed: $($check.status)"
    }
    $pipelines = @($check.pipelines | Where-Object { $_.pipeline_id -eq 'full' })
    if ($pipelines.Count -ne 1) { throw 'Expected one full update pipeline.' }
    $operations = @($pipelines[0].operations)
    if ($operations.Count -ne 2 -or $operations[0].type -ne 'download' -or
        $operations[1].type -ne 'crx3' -or $operations[1].path -ne 'mini_installer_uncompressed.exe') {
        throw 'Unsupported official package pipeline.'
    }
    $download = $operations[0]
    if ($download.out.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or
        $download.out.sha256 -ne $operations[1].in.sha256 -or
        $download.size -le 0 -or $download.size -ge 2GB) {
        throw 'Invalid official package size or hash.'
    }
    $uri = [uri]$download.urls[0].url
    # The authenticated update service rotates CloudFront distributions.
    if ($uri.Scheme -ne 'https' -or $uri.Host -notmatch '^[a-z0-9]+\.cloudfront\.net$' -or
        $uri.UserInfo -or $uri.Port -ne 443 -or
        $uri.AbsolutePath -notmatch ('/stable/win/x64/' + [regex]::Escape($check.nextversion) + '/')) {
        throw 'Unexpected official download URL.'
    }
    [pscustomobject]@{ Version = $check.nextversion; Sha256 = $download.out.sha256.ToLowerInvariant()
        Size = [long]$download.size; Url = $uri.AbsoluteUri }
}

function Get-EgoUpdate([string] $Proxy) {
    $body = @{ request = @{ protocol = '4.0'; '@updater' = 'Chromium'; updaterversion = '0.6.4.31'
        acceptformat = 'crx3,download,run'; dedup = 'cr'; arch = 'x64'; '@os' = 'win'; ismachine = $false
        os = @{ platform = 'win'; version = '10.0.26100'; arch = 'x64' }
        apps = @(@{ appid = $EgoAppId; ap = '-arch_x64-statsdef_1'; version = '0.0.0.0'; updatecheck = @{} })
    }} | ConvertTo-Json -Depth 8 -Compress
    $options = @{ Uri = 'https://update.citrolabs.ai/service/update2'; Method = 'Post'
        ContentType = 'application/json'; Body = $body; UseBasicParsing = $true; TimeoutSec = 60 }
    if ($Proxy) { $options.Proxy = $Proxy }
    ConvertFrom-EgoResponse (Invoke-WebRequest @options).Content
}

function Test-EgoHash([string] $Path, [string] $Sha256, [long] $Size) {
    if ((Get-Item -LiteralPath $Path).Length -ne $Size -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Sha256) {
        throw "Package size or SHA-256 mismatch: $Path"
    }
}

function Test-EgoSignature([string] $Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Subject -notmatch '(?:^|, )CN=CITRO LABS PTE\. LIMITED(?:,|$)') {
        throw "Invalid Citro Labs signature: $Path ($($signature.Status))"
    }
}

function Test-EgoPayload([string] $Directory, [string] $Version, [switch] $Signatures) {
    foreach ($relative in @('ego.exe', "$Version\chrome.dll", "$Version\ego-browser.exe")) {
        $file = Join-Path $Directory $relative
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing payload file: $relative" }
        if ($relative -notlike '*ego-browser.exe' -and (Get-Item -LiteralPath $file).VersionInfo.ProductVersion -ne $Version) {
            throw "Payload version mismatch: $relative"
        }
        if ($Signatures) { Test-EgoSignature $file }
    }
    foreach ($relative in @("$Version\local-ego-daemon", "$Version\ego-skills", "$Version\resources.pak")) {
        if (-not (Test-Path -LiteralPath (Join-Path $Directory $relative))) { throw "Missing runtime asset: $relative" }
    }
}

function Expand-EgoArchive([string] $Archive, [string] $Destination) {
    $listing = @(& 7z l -slt -ba $Archive)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect package archive.' }
    $paths = @($listing | Where-Object { $_ -like 'Path = *' } | ForEach-Object { $_.Substring(7) })
    if (-not $paths.Count) { throw 'The archive contains no files.' }
    foreach ($path in $paths) {
        if ($path -match '(^[/\\]|:|(^|[/\\])\.\.([/\\]|$))') { throw "Unsafe archive path: $path" }
    }
    if ($listing -match '^(Symbolic Link|Hard Link) = ') { throw 'Archive links are not supported.' }
    & 7z x $Archive "-o$Destination" -y -bso0
    if ($LASTEXITCODE -ne 0) { throw 'Package extraction failed.' }
}

function Assert-EgoStopped([string] $AppRoot) {
    $prefix = [IO.Path]::GetFullPath($AppRoot).TrimEnd('\') + '\'
    $running = @(Get-CimInstance Win32_Process -Filter "Name = 'ego.exe' OR Name = 'ego-browser.exe'" |
        Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
    if ($running.Count) { throw 'Close this Ego installation before installing, updating or uninstalling it.' }
}

function Set-EgoRegistration([string] $Directory, [string] $Version) {
    Test-EgoPayload $Directory $Version
    $root = Split-Path (Split-Path (Split-Path ([IO.Path]::GetFullPath($Directory).TrimEnd('\'))))
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
    $key = $null
    try {
        $key = $registry.OpenSubKey($EgoRegistryPath, $true)
        if ($key -and ($key.ValueCount -or $key.SubKeyCount)) {
            $owner = $key.GetValue($EgoRegistryOwner)
            if ($owner -and $owner -ne $root) { throw 'Version registration belongs to another installation.' }
            if (-not $owner -and ($key.ValueCount -ne 1 -or $key.SubKeyCount -ne 0 -or
                $key.GetValueNames() -notcontains 'pv' -or $key.GetValueKind('pv') -ne 'String')) {
                throw 'Refusing to overwrite an unmanaged browser registration.'
            }
            if (-not $owner) {
                $oldVersion = $key.GetValue('pv')
                if ($oldVersion -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'Invalid unmanaged pv value.' }
                Test-EgoPayload (Join-Path (Split-Path $Directory) $oldVersion) $oldVersion
            }
        }
        if (-not $key) { $key = $registry.CreateSubKey($EgoRegistryPath) }
        $previous = @{}
        foreach ($name in @($EgoRegistryOwner, 'pv')) {
            if ($key.GetValueNames() -contains $name) {
                $previous[$name] = @{ Value = $key.GetValue($name); Kind = $key.GetValueKind($name) }
            }
        }
        try {
            $key.SetValue($EgoRegistryOwner, $root, 'String')
            $key.SetValue('pv', $Version, 'String')
            if ($key.GetValue('pv') -ne $Version) { throw 'Version registration readback failed.' }
        } catch {
            foreach ($name in @($EgoRegistryOwner, 'pv')) {
                if ($previous.ContainsKey($name)) { $key.SetValue($name, $previous[$name].Value, $previous[$name].Kind) }
                else { $key.DeleteValue($name, $false) }
            }
            throw
        }
    } finally {
        if ($key) { $key.Dispose() }
        $registry.Dispose()
    }
}

function Remove-EgoRegistration([string] $Directory, [string] $Version) {
    $root = Split-Path (Split-Path (Split-Path ([IO.Path]::GetFullPath($Directory).TrimEnd('\'))))
    $registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
    $key = $null
    try {
        $key = $registry.OpenSubKey($EgoRegistryPath, $true)
        if ($key -and $key.GetValue($EgoRegistryOwner) -eq $root -and $key.GetValue('pv') -eq $Version) {
            $key.DeleteValue('pv', $false)
            $key.DeleteValue($EgoRegistryOwner, $false)
        }
    } finally {
        if ($key) { $key.Dispose() }
        $registry.Dispose()
    }
}

function Get-EgoPersistUserDataPath([string] $Directory) {
    $full = [IO.Path]::GetFullPath($Directory).TrimEnd('\')
    $appDir = Split-Path $full
    $root = Split-Path (Split-Path $appDir)
    return [IO.Path]::GetFullPath((Join-Path $root ("persist\$(Split-Path $appDir -Leaf)\User Data"))).TrimEnd('\')
}

function Get-EgoJunctionTarget($Item) {
    $raw = [string](@($Item.Target)[0])
    if (-not $raw) { return '' }
    return [IO.Path]::GetFullPath(($raw -replace '^\\\?\?\\', '')).TrimEnd('\')
}

function Set-EgoUserDataLink([string] $Directory) {
    $target = Get-EgoPersistUserDataPath $Directory
    $link = [IO.Path]::GetFullPath($EgoUserDataPath).TrimEnd('\')
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $existing = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
    if ($existing) {
        $isJunction = (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) -and ($existing.LinkType -eq 'Junction')
        if (-not $isJunction) {
            throw "Existing user data found at $link. Close Ego and move it to $target before installing."
        }
        $currentTarget = Get-EgoJunctionTarget $existing
        if ($currentTarget -ieq $target) { return }
        throw "User data junction points to another location: $currentTarget"
    }
    New-Item -ItemType Directory -Path (Split-Path $link) -Force | Out-Null
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
}

function Remove-EgoUserDataLink([string] $Directory) {
    $target = Get-EgoPersistUserDataPath $Directory
    $link = [IO.Path]::GetFullPath($EgoUserDataPath).TrimEnd('\')
    $existing = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
    if (-not $existing) { return }
    $isJunction = (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) -and ($existing.LinkType -eq 'Junction')
    if ($isJunction -and (Get-EgoJunctionTarget $existing) -ieq $target) {
        [IO.Directory]::Delete($link)
    }
}
