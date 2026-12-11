# Runs on dc01 (or arm01) through run-command. Installs RSAT AD + GPMC, the VC++ runtime, Node 22,
# PowerShell 7 and git. Every download is checked against its published SHA-256 or Microsoft's signature.
# Safe to run again: anything already installed is skipped.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
$tmp = Join-Path $env:TEMP 'adlab'
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$gh = @{ 'User-Agent' = 'adlab' }

function Get-Verified([string]$Url, [string]$Sha256) {
    $out = Join-Path $tmp ([IO.Path]::GetFileName($Url))
    Invoke-WebRequest -Uri $Url -OutFile $out -UseBasicParsing
    $actual = (Get-FileHash $out -Algorithm SHA256).Hash
    if ($actual -ne $Sha256.ToUpper()) { throw "Hash mismatch for $Url" }
    $out
}

function Install-Msi([string]$Path) {
    $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$Path`"", '/qn', '/norestart' -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec $Path exited $($p.ExitCode)" }
}

# RSAT: a feature on Server, a capability on client Windows.
$os = Get-CimInstance Win32_OperatingSystem
if ($os.ProductType -ne 1) {
    Install-WindowsFeature RSAT-AD-PowerShell, RSAT-AD-AdminCenter, RSAT-ADDS-Tools, GPMC | Out-Null
} else {
    foreach ($cap in 'Rsat.ActiveDirectory.DS-LDS.Tools~~~~0.0.1.0', 'Rsat.GroupPolicy.Management.Tools~~~~0.0.1.0') {
        if ((Get-WindowsCapability -Online -Name $cap).State -ne 'Installed') {
            Add-WindowsCapability -Online -Name $cap | Out-Null
        }
    }
}

# Visual C++ 2015-2022 runtime. Windows Server ships without it, and workerd
# fails to start with 0xC0000135 (DLL not found) when it is missing. The URL always serves the
# latest build, so there is no fixed hash; the file must carry Microsoft's valid signature instead.
if (-not (Test-Path "$env:SystemRoot\System32\vcruntime140_1.dll")) {
    $vc = Join-Path $tmp "vc_redist.$arch.exe"
    Invoke-WebRequest "https://aka.ms/vs/17/release/vc_redist.$arch.exe" -OutFile $vc -UseBasicParsing
    $sig = Get-AuthenticodeSignature $vc
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "vc_redist signature is $($sig.Status) ($($sig.SignerCertificate.Subject))"
    }
    $p = Start-Process $vc -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
    if ($p.ExitCode -notin 0, 1638, 3010) { throw "vc_redist exited $($p.ExitCode)" }
}

# Node 22 LTS.
if (-not (Test-Path "$env:ProgramFiles\nodejs\node.exe")) {
    $base = 'https://nodejs.org/dist/latest-v22.x'
    $line = (Invoke-WebRequest "$base/SHASUMS256.txt" -UseBasicParsing).Content -split "`n" |
        Where-Object { $_ -match "node-v22\.[\d.]+-$arch\.msi$" } | Select-Object -First 1
    $hash, $name = $line -split '\s+'
    Install-Msi (Get-Verified "$base/$name" $hash)
}

# Latest GitHub release asset, verified with the digest GitHub publishes.
function Get-GhAsset([string]$Repo, [string]$Pattern) {
    $rel = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -Headers $gh
    $asset = $rel.assets | Where-Object name -match $Pattern | Select-Object -First 1
    if (-not $asset.digest) { throw "No digest for $Repo $Pattern" }
    Get-Verified $asset.browser_download_url ($asset.digest -replace '^sha256:', '')
}

# PowerShell 7.
if (-not (Test-Path "$env:ProgramFiles\PowerShell\7\pwsh.exe")) {
    Install-Msi (Get-GhAsset 'PowerShell/PowerShell' "^PowerShell-[\d.]+-win-$arch\.msi$")
}

# git.
if (-not (Test-Path "$env:ProgramFiles\Git\cmd\git.exe")) {
    $gitPattern = if ($arch -eq 'arm64') { '^Git-[\d.]+-arm64\.exe$' } else { '^Git-[\d.]+-64-bit\.exe$' }
    $exe = Get-GhAsset 'git-for-windows/git' $gitPattern
    $p = Start-Process $exe -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES' -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "git installer exited $($p.ExitCode)" }
}

# On a member, let any domain user RDP in. It's a lab. (A DC has no local groups; seed.ps1 handles it.)
if ($os.ProductType -ne 2 -and (Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    $member = 'LAB\Domain Users'
    if (-not (Get-LocalGroupMember 'Remote Desktop Users' -ErrorAction SilentlyContinue | Where-Object Name -eq $member)) {
        Add-LocalGroupMember 'Remote Desktop Users' -Member $member
    }
}

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
'TOOLS_INSTALLED'
