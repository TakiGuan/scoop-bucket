# Personal Scoop bucket

Unofficial, per-user Windows x64 packaging for software distributed outside Scoop.

| Package | Source | Notes |
| --- | --- | --- |
| `cua-driver` | [Cua Driver](https://github.com/trycua/cua) | Official Windows x64 release archive. Checks that cua-driver is stopped before Scoop updates or uninstalls. |
| `ego-lite` | [Ego Lite](https://lite.ego.app/) | Browser binaries remain subject to [Citro Labs' terms](https://lite.ego.app/terms). |
| `zfm` | [ZFM](https://github.com/helloxz/zfm) | Uses the official portable ZIP. Installing or updating it through Scoop keeps one package source for users. |

## Installation

```powershell
scoop bucket add personal https://github.com/TakiGuan/scoop-bucket
```

### Cua Driver

```powershell
scoop install personal/cua-driver
```

Point your MCP client config to `<scoop>\apps\cua-driver\current\cua-driver.exe`.

Exit any running agent or MCP client before upgrading through Scoop instead of `cua-driver update --apply`:

```powershell
scoop update cua-driver
```

`pre_install` and `pre_uninstall` abort if `cua-driver.exe` or `cua-driver-uia.exe` is still running under Scoop. If migrating from an older scheduled-task setup, run `cua-driver autostart disable` once. If migrating from the official installer, run the old `uninstall.ps1` (or disable autostart and remove `%LOCALAPPDATA%\Programs\Cua\cua-driver`).

### ZFM

```powershell
scoop install personal/zfm
zfm
```

Install and update ZFM through Scoop:

```powershell
scoop update zfm
```

ZFM's in-app updater can replace files managed by Scoop. Leave automatic installation off and decline in-app update prompts. Close ZFM before updating or uninstalling it.

### Ego Lite

```powershell
scoop install personal/ego-lite
ego
ego-browser --version
```

Close Ego before updating or uninstalling it:

```powershell
scoop update
scoop update ego-lite
```

The package preserves the existing green deployment layout. Starting with releases built from this branch, user data is stored in Scoop `persist\ego-lite\User Data`, with an NTFS junction at `%LOCALAPPDATA%\Citro Labs\ego\User Data`. The executable path uses Chromium's default product mode, with app GUID `{A1C510F7-9F72-4268-BFF2-1483F1902A8B}`. The official download uses the Lite app GUID `{712B23BF-E734-4038-BE42-D5736B6D9570}`. These are different selectors and must not be substituted for one another.

The launch wrappers register the actual selected version in the 32-bit view of HKCU, including after `scoop reset ego-lite@<version>`. Registration does not disable updates. This package does not install the vendor updater or remove an existing one. Always launch through `ego` or `ego-browser` so registration follows a reset.

### Ego Lite: existing manual installation

The previous Scoop-like script does not create Scoop installation metadata. Do not install this package over that directory. Close the browser, back up the application, shims and registry, and move the old application directory outside `scoop\apps` before installing. Move an existing `%LOCALAPPDATA%\Citro Labs\ego\User Data` directory into `<scoop>\persist\ego-lite\User Data` before installing so registration can create the junction without touching existing data. Never delete the profile to migrate.

## Package synchronization

The ZFM workflow checks the latest official GitHub release every six hours. It regenerates the manifest with Scoop `checkver`, verifies the official `SHA256SUMS.txt`, downloads the portable ZIP, checks its SHA-256, confirms `ZFM.exe` is present, and commits only after validation succeeds. The manifest always points at the upstream release asset, so this repository does not mirror the binary.

Scheduled workflows run from the default branch and can be delayed. GitHub may disable schedules after prolonged repository inactivity. Run the workflow manually from Actions when immediate synchronization is required.

### Ego Lite release workflow

The workflow checks the official browser update endpoint every six hours. The upstream GitHub releases contain the SDK, not the browser. Scheduled jobs can be delayed and may stop after prolonged inactivity in a public repository.

For a new version, the workflow:

1. Downloads the complete official CRX3 and checks its published size and SHA-256.
2. Extracts the signed mini-installer, verifies Citro Labs Authenticode signatures and checks browser versions and runtime files.
3. Creates a draft release containing the unchanged CRX3, the Scoop support scripts, SHA256SUMS and provenance.
4. Verifies every uploaded asset's GitHub SHA-256 digest, then publishes the release.
5. Commits the manifest only after publication succeeds.

Existing assets are never overwritten. A changed upstream hash for an unchanged version fails the job. Failed jobs retain the existing manifest. A draft release can be inspected and retried.

The owner has chosen Release mirroring for personal use. The repository variable `ALLOW_BINARY_MIRROR=true` enables the update job. Set it to `false` to stop future uploads. Existing assets remain until explicitly removed. This choice does not establish redistribution permission, and the public SDK license does not cover the browser.

Release URLs do not depend on expiring vendor download links, but installation still requires access to GitHub. There is no guarantee that every network can reach it. Support scripts are immutable within a browser release. A same-version support fix requires a reviewed replacement release and manifest rather than overwriting existing assets.

Private repositories require Git authentication to add the bucket, and a token with read access for release downloads. Scoop accepts the process-scoped `SCOOP_GH_TOKEN` variable. Do not commit tokens or store them in this repository.

## Local verification

```powershell
pwsh -NoProfile -File .\tests\Test-Ego.ps1
pwsh -NoProfile -File .\tests\Test-Publish.ps1
pwsh -NoProfile -File .\tests\Test-Zfm.ps1 -ScoopDirectory "$env:USERPROFILE\scoop\apps\scoop\current"
pwsh -NoProfile -File .\tests\Test-CuaDriver.ps1 -ScoopDirectory "$env:USERPROFILE\scoop\apps\scoop\current"
pwsh -NoProfile -File .\scripts\Update-Ego.ps1 -Proxy http://127.0.0.1:10808
```

The last command builds and verifies a release candidate under the system temporary directory. It does not publish, install, launch or upgrade the browser. Downloads and signed URLs are not committed. Tests use a separate temporary registry key and generated PE fixtures. Publication tests mock GitHub and verify draft ordering, retries and failures without making network requests.

To verify a candidate against an existing Scoop checkout without touching the live installation:

```powershell
pwsh -NoProfile -File .\tests\Test-Install.ps1 -CandidateDirectory '<candidate path>' -ScoopDirectory "$env:USERPROFILE\scoop\apps\scoop\current"
```

This checks the real extraction and install hooks in TEMP, using an isolated registry key. It does not launch the browser or modify the user PATH.

Only x64 Windows and per-user Scoop installs are supported. Public redistribution and local migration are separate from building a release candidate.
