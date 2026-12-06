#Requires -Version 5.1
param(
    [Parameter(Mandatory)][ValidateSet('Prepare', 'Register', 'Unregister', 'CheckStopped')][string] $Action,
    [Parameter(Mandatory)][string] $Directory,
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+\.\d+$')][string] $Version
)
. "$PSScriptRoot\Ego.Common.ps1"
$Directory = [IO.Path]::GetFullPath($Directory).TrimEnd('\')
switch ($Action) {
    'Prepare' {
        Assert-EgoStopped (Split-Path $Directory)
        $package = Join-Path $Directory "ego-$Version-x64.crx3"
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ('ego-scoop-' + [guid]::NewGuid().ToString('N'))
        try {
            # Keep the CRX3 extension so 7-Zip detects the embedded ZIP after its header.
            Expand-EgoArchive $package (Join-Path $scratch 'crx')
            $mini = Join-Path $scratch 'crx\mini_installer_uncompressed.exe'
            Test-EgoSignature $mini
            Expand-EgoArchive $mini (Join-Path $scratch 'browser')
            $payload = Join-Path $scratch 'browser\Chrome-bin'
            Test-EgoPayload $payload $Version -Signatures
            $items = @(Get-ChildItem -LiteralPath $payload -Force)
            foreach ($item in $items) {
                if (Test-Path -LiteralPath (Join-Path $Directory $item.Name)) { throw "Payload destination already exists: $($item.Name)" }
            }
            $items | Move-Item -Destination $Directory
        } finally {
            if (Test-Path -LiteralPath $scratch) { [IO.Directory]::Delete($scratch, $true) }
        }
        foreach ($mode in @('ego', 'ego-browser')) {
            $command = if ($mode -eq 'ego') { 'start "" "%~dp0ego.exe" %*' } else { '"%~dp0' + $Version + '\ego-browser.exe" %*' }
            @"
@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ego-scoop.ps1" -Action Register -Directory "%~dp0." -Version "$Version"
if errorlevel 1 exit /b 1
set "PATH=%~dp0$Version;%~dp0;%PATH%"
pushd "%~dp0$Version"
$command
set "code=%ERRORLEVEL%"
popd
exit /b %code%
"@ | Set-Content -LiteralPath (Join-Path $Directory "$mode.cmd") -Encoding ASCII
        }
        Remove-Item -LiteralPath $package
    }
    'Register' {
        Set-EgoRegistration $Directory $Version
        Set-EgoUserDataLink $Directory
    }
    'CheckStopped' { Assert-EgoStopped (Split-Path $Directory) }
    'Unregister' {
        Assert-EgoStopped (Split-Path $Directory)
        Remove-EgoUserDataLink $Directory
        Remove-EgoRegistration $Directory $Version
    }
}
