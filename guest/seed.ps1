# Seeds the lab domain with test objects. Runs on dc01 as LAB\labadmin.
# Idempotent: run it as often as you like, it only creates what is missing.
param(
    [Parameter(Mandatory)][string]$AdminAccountPassword,
    [int]$UserCount = 50,
    [int]$BulkCount = 1600
)
$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory, GroupPolicy

$domain = Get-ADDomain
$dn = $domain.DistinguishedName
$nb = $domain.NetBIOSName
$labDn = "OU=Lab,$dn"

function New-RandomPassword {
    $chars = [char[]]'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@#%^*'
    $bytes = [byte[]]::new(24)
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $pw = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    ConvertTo-SecureString "Aa1!$pw" -AsPlainText -Force
}

function Ensure-OU([string]$Name, [string]$Path) {
    if (-not (Get-ADOrganizationalUnit -Filter "Name -eq '$Name'" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $false
    }
}

function Ensure-Group([string]$Name, [string]$Path) {
    if (-not (Get-ADGroup -Filter "Name -eq '$Name'")) {
        New-ADGroup -Name $Name -SamAccountName $Name -GroupScope Global -GroupCategory Security -Path $Path
    }
}

# Adds only the members that are missing, so a second run does not error.
function Ensure-Members([string]$Group, [string[]]$Members) {
    $have = [string[]]@((Get-ADGroup $Group -Properties member).member | Where-Object { $_ })
    $haveSet = [Collections.Generic.HashSet[string]]::new($have, [StringComparer]::OrdinalIgnoreCase)
    $missing = @($Members | Where-Object { -not $haveSet.Contains($_) })
    for ($i = 0; $i -lt $missing.Count; $i += 500) {
        Add-ADGroupMember $Group -Members $missing[$i..([Math]::Min($i + 499, $missing.Count - 1))]
    }
}

# --- OUs --------------------------------------------------------------------
if (-not (Get-ADOrganizationalUnit -Filter "Name -eq 'Lab'" -SearchBase $dn -SearchScope OneLevel)) {
    New-ADOrganizationalUnit -Name Lab -Path $dn -ProtectedFromAccidentalDeletion $false
}
'Sales', 'IT', 'Disabled', 'Bulk', 'Groups', 'Computers' | ForEach-Object { Ensure-OU $_ $labDn }

# --- About 50 users, some disabled, some stale (never logged on, expired) -------
$existing = [Collections.Generic.HashSet[string]]::new(
    [string[]]@(Get-ADUser -Filter * -SearchBase $labDn | ForEach-Object SamAccountName),
    [StringComparer]::OrdinalIgnoreCase)

$staleTs = (Get-Date).AddDays(-200).ToFileTime()
for ($i = 1; $i -le $UserCount; $i++) {
    $sam = 'user{0:D2}' -f $i
    $dept = if ($i % 2) { 'Sales' } else { 'IT' }
    $disabled = $i -gt ($UserCount - 10) -and $i -le ($UserCount - 5)
    $stale = $i -gt ($UserCount - 5)
    $ou = if ($disabled) { "OU=Disabled,$labDn" } else { "OU=$dept,$labDn" }
    if (-not $existing.Contains($sam)) {
        New-ADUser -Name ('Lab User {0:D2}' -f $i) -SamAccountName $sam `
            -UserPrincipalName "$sam@$($domain.DNSRoot)" -GivenName 'Lab' -Surname ('User{0:D2}' -f $i) `
            -Department $dept -Path $ou -AccountPassword (New-RandomPassword) -Enabled (-not $disabled)
    }
    # lastLogonTimestamp is owned by SAM and cannot be written, so "stale" here means
    # never logged on and expired 200 days ago.
    if ($stale) { Set-ADUser $sam -Replace @{ accountExpires = $staleTs } }
}

# --- Nested groups ------------------------------------------------------------
$groupsOu = "OU=Groups,$labDn"
'GG-Sales-All', 'GG-Sales-East', 'GG-Sales-West', 'GG-IT-All', 'GG-IT-Admins', 'GG-Bulk' |
    ForEach-Object { Ensure-Group $_ $groupsOu }
$dnOf = { param($sam) (Get-ADObject -Filter "sAMAccountName -eq '$sam'").DistinguishedName }
Ensure-Members 'GG-Sales-All' @((& $dnOf 'GG-Sales-East'), (& $dnOf 'GG-Sales-West'))
Ensure-Members 'GG-IT-All' @(& $dnOf 'GG-IT-Admins')
Ensure-Members 'GG-Sales-East' @((Get-ADUser -Filter "Department -eq 'Sales'" -SearchBase "OU=Sales,$labDn" |
    Select-Object -First 10).DistinguishedName)
Ensure-Members 'GG-Sales-West' @((Get-ADUser -Filter "Department -eq 'Sales'" -SearchBase "OU=Sales,$labDn" |
    Select-Object -Skip 10).DistinguishedName)
Ensure-Members 'GG-IT-Admins' @((Get-ADUser -Filter * -SearchBase "OU=IT,$labDn" | Select-Object -First 3).DistinguishedName)

# --- A group with more than 1,500 members, for range retrieval ------------------
$bulkOu = "OU=Bulk,$labDn"
$bulkHave = [Collections.Generic.HashSet[string]]::new(
    [string[]]@(Get-ADUser -Filter * -SearchBase $bulkOu | ForEach-Object SamAccountName),
    [StringComparer]::OrdinalIgnoreCase)
for ($i = 1; $i -le $BulkCount; $i++) {
    $sam = 'bulk{0:D4}' -f $i
    if (-not $bulkHave.Contains($sam)) {
        # No password and not enabled: these exist only to fill GG-Bulk.
        New-ADUser -Name $sam -SamAccountName $sam -Path $bulkOu -Enabled $false
    }
}
Ensure-Members 'GG-Bulk' @((Get-ADUser -Filter * -SearchBase $bulkOu).DistinguishedName)

# --- Two admin accounts that are not built in --------------------------------------
$adminPw = ConvertTo-SecureString $AdminAccountPassword -AsPlainText -Force
foreach ($a in @(
        @{ Sam = 'lab.da'; Name = 'Lab Domain Admin' },
        @{ Sam = 'lab.delegated'; Name = 'Lab Delegated Admin' })) {
    if (-not (Get-ADUser -Filter "sAMAccountName -eq '$($a.Sam)'")) {
        New-ADUser -Name $a.Name -SamAccountName $a.Sam -UserPrincipalName "$($a.Sam)@$($domain.DNSRoot)" `
            -Path "OU=IT,$labDn" -AccountPassword $adminPw -Enabled $true -PasswordNeverExpires $true
    } else {
        Set-ADAccountPassword $a.Sam -Reset -NewPassword $adminPw
    }
}
Ensure-Members 'Domain Admins' @((Get-ADUser 'lab.da').DistinguishedName)

# lab.delegated gets full control on OU=Lab and everything under it, and nothing else.
$acl = (dsacls.exe $labDn) -join "`n"
if ($acl -notmatch [regex]::Escape("$nb\lab.delegated")) {
    dsacls.exe $labDn /I:T /G "$nb\lab.delegated:GA" | Out-Null
}

# --- Let non-admins sign in to dc01 (the lab has no member server) ----------------
# Remote Desktop Users gets RDP, local and batch logon through the Default Domain
# Controllers Policy, and lab.delegated joins that group.
Ensure-Members 'Remote Desktop Users' @((Get-ADUser 'lab.delegated').DistinguishedName)
$ddcpId = '{6AC1786C-016F-11D2-945F-00C04fB984F9}'
$gpoPath = "\\$($domain.DNSRoot)\SYSVOL\$($domain.DNSRoot)\Policies\$ddcpId"
$infPath = "$gpoPath\MACHINE\Microsoft\Windows NT\SecEdit\GptTmpl.inf"
$inf = [IO.File]::ReadAllLines($infPath, [Text.Encoding]::Unicode)
$rdu = '*S-1-5-32-555'
$changed = $false
foreach ($right in 'SeRemoteInteractiveLogonRight', 'SeInteractiveLogonRight', 'SeBatchLogonRight') {
    $idx = [Array]::FindIndex($inf, [Predicate[string]] { param($l) $l -match "^$right\s*=" })
    if ($idx -ge 0) {
        if ($inf[$idx] -notmatch [regex]::Escape($rdu)) { $inf[$idx] = "$($inf[$idx]),$rdu"; $changed = $true }
    } else {
        $at = [Array]::FindIndex($inf, [Predicate[string]] { param($l) $l -eq '[Privilege Rights]' })
        $list = [Collections.Generic.List[string]]$inf
        $list.Insert($at + 1, "$right = *S-1-5-32-544,$rdu")
        $inf = $list.ToArray(); $changed = $true
    }
}
if ($changed) {
    [IO.File]::WriteAllLines($infPath, $inf, [Text.Encoding]::Unicode)
    # Bump the computer half of the GPO version in GPT.ini and in AD, so DCs re-apply it.
    $ini = Get-Content "$gpoPath\GPT.INI"
    $ver = [int](($ini | Where-Object { $_ -match '^Version=' }) -replace 'Version=', '') + 1
    ($ini -replace '^Version=\d+', "Version=$ver") | Set-Content "$gpoPath\GPT.INI" -Encoding Ascii
    Set-ADObject "CN=$ddcpId,CN=Policies,CN=System,$dn" -Replace @{ versionNumber = $ver }
    gpupdate.exe /target:computer /force | Out-Null
}

# --- A confidential attribute: Windows LAPS on a fake computer ------------------
$compOu = "OU=Computers,$labDn"
if (-not (Get-ADObject -SearchBase (Get-ADRootDSE).schemaNamingContext -Filter "lDAPDisplayName -eq 'msLAPS-Password'")) {
    Update-LapsADSchema -Confirm:$false
}
if (-not (Get-ADComputer -Filter "Name -eq 'LAB-WKS01'")) {
    New-ADComputer -Name 'LAB-WKS01' -SamAccountName 'LAB-WKS01$' -Path $compOu -Enabled $false
}
$laps = (Get-ADComputer 'LAB-WKS01' -Properties 'msLAPS-Password').'msLAPS-Password'
if (-not $laps) {
    $expiry = (Get-Date).AddDays(30).ToFileTimeUtc()
    $value = @{ n = 'Administrator'; t = '{0:x}' -f $expiry; p = 'NotARealPassword-LabOnly-1' } | ConvertTo-Json -Compress
    Set-ADComputer 'LAB-WKS01' -Replace @{ 'msLAPS-Password' = $value; 'msLAPS-PasswordExpirationTime' = $expiry }
}

# --- A GPO with one registry-based policy setting, linked to OU=Lab ---------------
$gpoName = 'Lab Baseline'
$gpo = Get-GPO -Name $gpoName -ErrorAction SilentlyContinue
if (-not $gpo) { $gpo = New-GPO -Name $gpoName -Comment 'adlab seed' }
# Administrative Templates > Control Panel > Personalization > Do not display the lock screen
Set-GPRegistryValue -Name $gpoName -Key 'HKLM\Software\Policies\Microsoft\Windows\Personalization' `
    -ValueName 'NoLockScreen' -Type DWord -Value 1 | Out-Null
if (-not ((Get-GPInheritance -Target $labDn).GpoLinks | Where-Object DisplayName -eq $gpoName)) {
    New-GPLink -Name $gpoName -Target $labDn | Out-Null
}
Set-GPPermission -Name $gpoName -TargetName 'lab.delegated' -TargetType User `
    -PermissionLevel GpoEditDeleteModifySecurity | Out-Null

[pscustomobject]@{
    LabUsers     = (Get-ADUser -Filter * -SearchBase $labDn -SearchScope Subtree | Measure-Object).Count
    BulkMembers  = (Get-ADGroup 'GG-Bulk' -Properties member).member.Count
    DomainAdmins = (Get-ADGroupMember 'Domain Admins').SamAccountName -join ','
    Gpo          = $gpo.DisplayName
} | Format-List | Out-String
'SEEDED'
