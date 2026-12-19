<#
.SYNOPSIS
  Prints a GOAD-Light machine's final state as sorted, normalised text, to compare two builds.

.DESCRIPTION
  Read-only. The acceptance test for a change to the lab's provisioning: build the lab both ways,
  run this on each machine, and diff the outputs; any difference is a difference in the lab.

  Each line is `<section> | <item> | <detail>`, sorted within its section. What differs between
  two correct installs is left out or normalised: domain SIDs keep only their RID
  (`S-1-5-21-*-1104`), interface GUIDs and per-install addresses (the NAT adapter's DHCP lease)
  are dropped, and no timestamp is printed. A section that can't be read prints
  `<section> | ERROR | <message>` instead of stopping the dump.

  -Config, the lab's config.json (C:\isoloom\ad\GOAD-Light\data\config.json inside the
  machines), adds what needs the lab's data: MSSQL is read as `sa` (and the login proves
  sa's password), and with -CheckPasswords every user's password in it is tried. Trying a
  password is a logon: it updates the account's last-logon attributes (not configuration, and
  not dumped). A wrong password counts toward lockout (threshold 5 in this lab), so a failing
  build can lock an account: run it once.

  Run it elevated (vagrant winrm -e), as an administrator of the machine: on a DC the
  account is a domain account with read access to AD.

.EXAMPLE
  vagrant upload tools/state-dump.ps1 C:\Windows\Temp\state-dump.ps1 dc01
  vagrant winrm -e dc01 -c "& C:\Windows\Temp\state-dump.ps1 -Config C:\isoloom\ad\GOAD-Light\data\config.json -CheckPasswords"
#>
[CmdletBinding()]
param(
    [string]$Config,
    [switch]$CheckPasswords
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'

# --- Output and normalisation ---------------------------------------------------------------------

$script:sections = [ordered]@{}

function Add-Line([string]$Section, [string]$Item, [string]$Detail = '') {
    if (-not $script:sections.Contains($Section)) { $script:sections[$Section] = New-Object System.Collections.Generic.List[string] }
    # Names made per install: a DC's or domain's GUID in _msdcs records, the session suffix of
    # per-user services (CDPUserSvc_5eea6).
    if ($Section -eq 'dns server') { $Item = $Item -replace '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', '<guid>' }
    if ($Section -like 'services*') { $Item = $Item -replace '_[0-9a-f]{4,6}$', '_<session>' }
    $line = "$Section | $Item"
    if ($Detail -ne '') { $line += " | $Detail" }
    $script:sections[$Section].Add((Format-Normal $line))
}

# Domain SIDs differ per install: keep the RID only (and nothing of a domain's own SID).
function Format-Normal([string]$Text) {
    $Text = $Text -replace 'S-1-5-21-\d+-\d+-\d+-(\d+)', 'S-1-5-21-*-$1'
    $Text = $Text -replace 'S-1-5-21-\d+-\d+-\d+(?![-\d])', 'S-1-5-21-*'
    return ($Text -replace '\s+$', '')
}

function Invoke-Section([string]$Section, [scriptblock]$Body) {
    try { & $Body } catch { Add-Line $Section 'ERROR' ($_.Exception.Message -replace '\s+', ' ') }
}

function Join-Sorted($Values) {
    if ($null -eq $Values) { return '' }
    return (@($Values | ForEach-Object { "$_" } | Where-Object { $_ -ne '' } | Sort-Object -Unique) -join ', ')
}

function Resolve-Sid([string]$Sid) {
    try { return (New-Object System.Security.Principal.SecurityIdentifier $Sid).Translate([System.Security.Principal.NTAccount]).Value }
    catch { return $Sid }
}

function Get-Identity($Reference) {
    $value = "$Reference"
    if ($value -match '^S-1-') { return Resolve-Sid $value }
    return $value
}

# Windows' own certificate templates, by name: the ones a lab doesn't add.
$script:builtinTemplates = @('Administrator', 'CA', 'CAExchange', 'CEPEncryption', 'ClientAuth', 'CodeSigning', 'CrossCA', 'CTLSigning', 'DirectoryEmailReplication', 'DomainController', 'DomainControllerAuthentication', 'EFS', 'EFSRecovery', 'EnrollmentAgent', 'EnrollmentAgentOffline', 'ExchangeUser', 'ExchangeUserSignature', 'IPSECIntermediateOffline', 'IPSECIntermediateOnline', 'KerberosAuthentication', 'KeyRecoveryAgent', 'Machine', 'MachineEnrollmentAgent', 'OCSPResponseSigning', 'OfflineRouter', 'RASAndIASServer', 'SmartcardLogon', 'SmartcardUser', 'SubCA', 'User', 'UserSignature', 'WebServer', 'Workstation')

# --- What the machine is ---------------------------------------------------------------------------

$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$isDc = $cs.DomainRole -ge 4
$isMember = $cs.PartOfDomain
$lab = $null
if ($Config) { $lab = (Get-Content -Raw -LiteralPath $Config | ConvertFrom-Json).lab }

Invoke-Section 'system' {
    Add-Line 'system' 'hostname' $env:COMPUTERNAME
    Add-Line 'system' 'domain' $cs.Domain
    Add-Line 'system' 'part of domain' $cs.PartOfDomain
    Add-Line 'system' 'domain role' $cs.DomainRole
    Add-Line 'system' 'os' "$($os.Caption) $($os.Version)"
    Add-Line 'system' 'time zone' (Get-TimeZone).Id
}

Invoke-Section 'features' {
    foreach ($f in Get-WindowsFeature | Where-Object Installed) { Add-Line 'features' $f.Name }
}

Invoke-Section 'software' {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    foreach ($p in Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName }) {
        Add-Line 'software' $p.DisplayName $p.DisplayVersion
    }
}

Invoke-Section 'powershell modules' {
    foreach ($m in Get-Module -ListAvailable | Where-Object { $_.ModuleBase -like "$env:ProgramFiles\WindowsPowerShell\Modules\*" }) {
        Add-Line 'powershell modules' $m.Name "$($m.Version)"
    }
}

Invoke-Section 'hosts file' {
    foreach ($l in Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" | Where-Object { $_ -notmatch '^\s*(#|$)' }) {
        Add-Line 'hosts file' (($l -split '\s+' | Where-Object { $_ }) -join ' ')
    }
}

# --- Network and DNS client ------------------------------------------------------------------------

# The lab network's adapter is the one with a 192.168.56.x address; the other is the NAT
# adapter, whose DHCP lease differs per install (its address isn't dumped).
Invoke-Section 'network' {
    foreach ($a in Get-NetAdapter | Sort-Object Name) {
        $ips = @(Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object IPAddress)
        $labIps = @($ips | Where-Object { $_ -like '192.168.56.*' })
        $kind = if ($labIps) { "lab $($labIps -join ',')" } else { 'nat' }
        $ipif = Get-NetIPInterface -InterfaceIndex $a.ifIndex -AddressFamily IPv4
        $client = Get-DnsClient -InterfaceIndex $a.ifIndex
        $dns = (Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4).ServerAddresses
        $dnsShown = @($dns | ForEach-Object { if ($_ -like '192.168.56.*' -or $_ -eq '127.0.0.1') { $_ } else { 'other' } })
        Add-Line 'network' $a.Name "$kind; status $($a.Status); dhcp $($ipif.Dhcp); metric $($ipif.InterfaceMetric) (automatic $($ipif.AutomaticMetric)); dns $($dnsShown -join ','); register in dns $($client.RegisterThisConnectionsAddress)"
    }
    foreach ($r in Get-NetRoute -AddressFamily IPv4 -PolicyStore PersistentStore -ErrorAction SilentlyContinue) {
        Add-Line 'network' "persistent route $($r.DestinationPrefix)" "via $($r.NextHop) metric $($r.RouteMetric)"
    }
}

# --- Accounts on the machine -----------------------------------------------------------------------

if (-not $isDc) {
    Invoke-Section 'local users' {
        foreach ($u in Get-LocalUser) {
            Add-Line 'local users' $u.Name "enabled $($u.Enabled); password expires $([bool]$u.PasswordExpires); may change password $($u.UserMayChangePassword); password required $($u.PasswordRequired); description $($u.Description)"
        }
    }
    Invoke-Section 'local groups' {
        foreach ($g in Get-LocalGroup) {
            # Get-LocalGroupMember fails on a group holding an unresolvable SID: read it with ADSI.
            $members = @(([ADSI]"WinNT://./$($g.Name),group").psbase.Invoke('Members') | ForEach-Object {
                $path = $_.GetType().InvokeMember('ADsPath', 'GetProperty', $null, $_, $null)
                ($path -replace '^WinNT://', '') -replace '/', '\'
            })
            Add-Line 'local groups' $g.Name (Join-Sorted $members)
        }
    }
}

Invoke-Section 'user rights' {
    $tmp = Join-Path $env:TEMP "state-dump-$PID.inf"
    secedit /export /cfg $tmp /areas USER_RIGHTS /quiet | Out-Null
    $inRights = $false
    foreach ($l in Get-Content $tmp) {
        if ($l -match '^\[(.+)\]') { $inRights = ($Matches[1] -eq 'Privilege Rights'); continue }
        if ($inRights -and $l -match '^\s*(\S+)\s*=\s*(.*)$') {
            $who = $Matches[2] -split ',' | ForEach-Object { $s = $_.Trim().TrimStart('*'); if ($s -match '^S-1-') { Resolve-Sid $s } else { $s } }
            Add-Line 'user rights' $Matches[1] (Join-Sorted $who)
        }
    }
    Remove-Item $tmp -Force
}

# --- Services, tasks, shares, files ----------------------------------------------------------------

Invoke-Section 'services' {
    foreach ($s in Get-CimInstance Win32_Service) {
        Add-Line 'services' $s.Name "start $($s.StartMode); account $($s.StartName)"
    }
    # Whether a service runs is only stable for the ones set to start automatically, and not
    # for those Windows also starts on a trigger (they stop when idle: RemoteRegistry).
    foreach ($s in Get-CimInstance Win32_Service | Where-Object { $_.StartMode -eq 'Auto' -and -not $_.DelayedAutoStart -and -not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$($_.Name)\TriggerInfo") }) {
        Add-Line 'services running' $s.Name $s.State
    }
}

Invoke-Section 'scheduled tasks' {
    foreach ($t in Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.TaskName -notlike 'WinRM_Elevated_Shell*' }) {
        $actions = Join-Sorted ($t.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() })
        $triggers = Join-Sorted ($t.Triggers | ForEach-Object { "$($_.CimClass.CimClassName -replace 'MSFT_Task|Trigger','') repeat $($_.Repetition.Interval)" })
        Add-Line 'scheduled tasks' "$($t.TaskPath)$($t.TaskName)" "state $($t.State); runs as $($t.Principal.UserId); logon $($t.Principal.LogonType); run level $($t.Principal.RunLevel); actions $actions; triggers $triggers"
    }
}

Invoke-Section 'shares' {
    foreach ($s in Get-SmbShare | Where-Object { $_.Name -notmatch '\$$' -or $_.Name -in 'NETLOGON', 'SYSVOL' }) {
        Add-Line 'shares' $s.Name "path $($s.Path); description $($s.Description); folder enumeration $($s.FolderEnumerationMode)"
        foreach ($a in Get-SmbShareAccess -Name $s.Name) {
            Add-Line 'shares' "$($s.Name) access" "$(Get-Identity $a.AccountName): $($a.AccessControlType) $($a.AccessRight)"
        }
    }
}

# The folders the lab writes to, and the one IIS's role changes the ACL of.
$labPaths = 'C:\setup', 'C:\tmp', 'C:\shares', 'C:\inetpub\wwwroot', 'C:\Windows\SYSVOL\domain\scripts', 'C:\ProgramData\Microsoft\Crypto\RSA\MachineKeys'
$aclPaths = 'C:\setup', 'C:\tmp', 'C:\shares', 'C:\inetpub\wwwroot', 'C:\Windows\SYSVOL\domain\scripts'

Invoke-Section 'files' {
    foreach ($root in $aclPaths | Where-Object { Test-Path -LiteralPath $_ }) {
        foreach ($f in Get-ChildItem -LiteralPath $root -Recurse -Force -File -ErrorAction SilentlyContinue) {
            # Installers and their extracted media are large and per-download: name and size only.
            if ($f.Length -gt 20MB -or $f.FullName -like 'C:\setup\mssql\media\*') {
                if ($f.FullName -notlike 'C:\setup\mssql\media\*') { Add-Line 'files' $f.FullName "size $($f.Length)" }
                continue
            }
            Add-Line 'files' $f.FullName "sha256 $((Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)"
        }
        if (Test-Path -LiteralPath 'C:\setup\mssql\media') { Add-Line 'files' 'C:\setup\mssql\media' 'present (contents not listed)' }
    }
}

Invoke-Section 'folder acls' {
    foreach ($root in $labPaths | Where-Object { Test-Path -LiteralPath $_ }) {
        $items = @(Get-Item -LiteralPath $root -Force)
        if ($root -ne 'C:\ProgramData\Microsoft\Crypto\RSA\MachineKeys') {
            $items += @(Get-ChildItem -LiteralPath $root -Recurse -Force -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike 'C:\setup\mssql\media*' })
        }
        foreach ($i in $items) {
            $acl = Get-Acl -LiteralPath $i.FullName
            $explicit = @($acl.Access | Where-Object { -not $_.IsInherited } | ForEach-Object {
                "$(Get-Identity $_.IdentityReference): $($_.AccessControlType) $($_.FileSystemRights) ($($_.InheritanceFlags); $($_.PropagationFlags))"
            })
            Add-Line 'folder acls' $i.FullName "owner $(Get-Identity $acl.Owner); protected $($acl.AreAccessRulesProtected); explicit $(Join-Sorted $explicit)"
        }
    }
}

# --- Registry the lab sets ---------------------------------------------------------------------------

function Add-RegistryKey([string]$Path, [string[]]$Names) {
    if (-not (Test-Path -LiteralPath $Path)) { Add-Line 'registry' $Path 'absent'; return }
    $p = Get-ItemProperty -LiteralPath $Path
    $all = @($p.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object Name)
    foreach ($n in $(if ($Names) { $Names } else { $all })) {
        $v = if ($all -contains $n) { $p.$n } else { '(absent)' }
        # The port MSSQL picked for itself at install: differs from one install to the next.
        if ($n -eq 'TcpDynamicPorts' -and "$v" -match '^\d+$') { $v = '(a dynamic port)' }
        if ($v -is [array]) { $v = $v -join ',' }
        if ($v -is [byte[]]) { $v = [BitConverter]::ToString($v) }
        Add-Line 'registry' "$Path\$n" "$v"
    }
}

Invoke-Section 'registry' {
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' @('LmCompatibilityLevel', 'RunAsPPL', 'NoLmHash', 'RestrictAnonymous', 'RestrictAnonymousSAM', 'EveryoneIncludesAnonymous', 'DisableRestrictedAdmin')
    Add-RegistryKey 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' @('EnableMulticast')
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters' @('AllowInsecureGuestAuth', 'RequireSecuritySignature', 'EnableSecuritySignature')
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters' @('RequireSecuritySignature', 'EnableSecuritySignature', 'SMB1', 'RestrictNullSessAccess', 'NullSessionShares', 'NullSessionPipes')
    Add-RegistryKey 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' @('AutoAdminLogon', 'DefaultUserName', 'DefaultDomainName', 'AutoLogonCount', 'ForceAutoLogon')
    Add-RegistryKey 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' @('NoAutoUpdate')
    Add-RegistryKey 'HKLM:\SYSTEM\Keyboard Layouts\Preload' @()
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Control\Keyboard Layouts\Preload' @()
    Add-RegistryKey 'Registry::HKEY_USERS\.DEFAULT\Keyboard Layout\Preload' @()
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' @('fDenyTSConnections')
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' @('UserAuthentication', 'SecurityLayer')
    Add-RegistryKey 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' @('LocalAccountTokenFilterPolicy', 'EnableLUA', 'FilterAdministratorToken')
    Add-RegistryKey 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender' @()
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Services\Netlogon\Parameters' @('RequireSignOrSeal', 'RequireStrongKey', 'FullSecureChannelProtection', 'VulnerableChannelAllowList')
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Services\NTDS\Parameters' @('LDAPServerIntegrity', 'LdapEnforceChannelBinding')
    Add-RegistryKey 'HKLM:\SYSTEM\CurrentControlSet\Services\WinRM' @('Start')
    # NetBIOS over TCP/IP per interface: the interface keys are GUIDs, so the values only.
    $netbt = 'HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces'
    $opts = @(Get-ChildItem $netbt | ForEach-Object { (Get-ItemProperty $_.PSPath).NetbiosOptions })
    Add-Line 'registry' "$netbt\*\NetbiosOptions" (($opts | ForEach-Object { "$_" } | Sort-Object) -join ',')
    foreach ($inst in Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^MSSQL\d+\.' }) {
        Add-RegistryKey "$($inst.PSPath -replace '^Microsoft.PowerShell.Core\\Registry::HKEY_LOCAL_MACHINE', 'HKLM:')\MSSQLServer\SuperSocketNetLib\Tcp\IPAll" @('TcpPort', 'TcpDynamicPorts')
        Add-RegistryKey "$($inst.PSPath -replace '^Microsoft.PowerShell.Core\\Registry::HKEY_LOCAL_MACHINE', 'HKLM:')\MSSQLServer" @('LoginMode')
    }
}

# --- Firewall and Defender -------------------------------------------------------------------------

Invoke-Section 'firewall' {
    foreach ($p in Get-NetFirewallProfile) { Add-Line 'firewall' "profile $($p.Name)" "enabled $($p.Enabled)" }
    # Rules the lab adds have no group (Windows' own rules all have one).
    foreach ($r in Get-NetFirewallRule | Where-Object { -not $_.Group }) {
        $port = $r | Get-NetFirewallPortFilter
        Add-Line 'firewall' "rule $($r.DisplayName)" "enabled $($r.Enabled); $($r.Direction) $($r.Action); profile $($r.Profile); $($port.Protocol) $($port.LocalPort)"
    }
}

Invoke-Section 'defender' {
    $pref = Get-MpPreference
    foreach ($n in 'DisableRealtimeMonitoring', 'MAPSReporting', 'SubmitSamplesConsent', 'DisableScanningMappedNetworkDrivesForFullScan', 'DisableBehaviorMonitoring', 'DisableIOAVProtection') {
        Add-Line 'defender' $n "$($pref.$n)"
    }
    $status = Get-MpComputerStatus
    Add-Line 'defender' 'RealTimeProtectionEnabled' "$($status.RealTimeProtectionEnabled)"
    Add-Line 'defender' 'AntivirusEnabled' "$($status.AntivirusEnabled)"
}

# --- Credentials the machine keeps -----------------------------------------------------------------

# Stored credentials are per user and encrypted: their count per profile only.
Invoke-Section 'stored credentials' {
    foreach ($profile in Get-ChildItem 'C:\Users' -Directory -Force -ErrorAction SilentlyContinue) {
        foreach ($sub in 'AppData\Local\Microsoft\Credentials', 'AppData\Roaming\Microsoft\Credentials') {
            $dir = Join-Path $profile.FullName $sub
            if (Test-Path -LiteralPath $dir) {
                $n = @(Get-ChildItem -LiteralPath $dir -Force -File).Count
                if ($n) { Add-Line 'stored credentials' "$($profile.Name)\$sub" "$n file(s)" }
            }
        }
    }
    Add-Line 'stored credentials' 'profiles' (Join-Sorted (Get-ChildItem 'C:\Users' -Directory -Force | ForEach-Object Name))
}

# --- IIS -------------------------------------------------------------------------------------------

if (Get-Module -ListAvailable WebAdministration) {
    Invoke-Section 'iis' {
        Import-Module WebAdministration
        foreach ($s in Get-Website) {
            Add-Line 'iis' "site $($s.Name)" "state $($s.State); path $($s.PhysicalPath); bindings $(Join-Sorted ($s.Bindings.Collection | ForEach-Object { "$($_.protocol) $($_.bindingInformation)" }))"
        }
        foreach ($a in Get-WebApplication) { Add-Line 'iis' "application $($a.Path)" "pool $($a.ApplicationPool); path $($a.PhysicalPath)" }
        foreach ($v in Get-WebVirtualDirectory) { Add-Line 'iis' "virtual directory $($v.Path)" "path $($v.PhysicalPath)" }
        foreach ($p in Get-ChildItem IIS:\AppPools) { Add-Line 'iis' "pool $($p.Name)" "identity $($p.processModel.identityType); runtime $($p.managedRuntimeVersion)" }
    }
}

# --- MSSQL -----------------------------------------------------------------------------------------

$sqlService = Get-CimInstance Win32_Service | Where-Object { $_.Name -like 'MSSQL$*' -or $_.Name -eq 'MSSQLSERVER' } | Select-Object -First 1
if ($sqlService) {
    Invoke-Section 'mssql' {
        Add-Line 'mssql' 'service' "$($sqlService.Name) runs as $($sqlService.StartName); start $($sqlService.StartMode); $($sqlService.State)"
        $instance = if ($sqlService.Name -eq 'MSSQLSERVER') { 'localhost' } else { "localhost\$($sqlService.Name -replace '^MSSQL\$', '')" }
        $sa = $null
        if ($lab) {
            foreach ($h in $lab.hosts.PSObject.Properties) {
                if ($h.Value.hostname -eq $env:COMPUTERNAME -and $h.Value.mssql) { $sa = $h.Value.mssql.sa_password }
            }
        }
        if (-not $sa) { Add-Line 'mssql' 'ERROR' 'no sa password (pass -Config): logins not read'; return }
        $queries = [ordered]@{
            'login'            = "SELECT name, type_desc, is_disabled FROM sys.server_principals WHERE type IN ('S','U','G') AND name NOT LIKE '##%'"
            'server role'      = "SELECT r.name, m.name FROM sys.server_role_members rm JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id JOIN sys.server_principals m ON m.principal_id = rm.member_principal_id"
            'server permission' = "SELECT g.name, p.permission_name, p.state_desc, ISNULL(t.name, p.class_desc) FROM sys.server_permissions p JOIN sys.server_principals g ON g.principal_id = p.grantee_principal_id LEFT JOIN sys.server_principals t ON p.class = 101 AND t.principal_id = p.major_id WHERE g.name NOT LIKE '##%' AND p.permission_name NOT IN ('CONNECT SQL','VIEW ANY DATABASE')"
            'linked server'    = "SELECT name, product, provider, data_source, is_rpc_out_enabled, is_remote_login_enabled FROM sys.servers WHERE is_linked = 1"
            'linked login'     = "SELECT s.name, ISNULL(p.name, '(default)'), l.uses_self_credential, ISNULL(l.remote_name, '') FROM sys.linked_logins l JOIN sys.servers s ON s.server_id = l.server_id LEFT JOIN sys.server_principals p ON p.principal_id = l.local_principal_id WHERE s.is_linked = 1"
            'database'         = "SELECT name, state_desc FROM sys.databases"
            'master user'      = "SELECT name, type_desc FROM master.sys.database_principals WHERE type IN ('S','U','G') AND name NOT LIKE '##%'"
            'master permission' = "SELECT g.name, p.permission_name, p.state_desc, ISNULL(t.name, p.class_desc) FROM master.sys.database_permissions p JOIN master.sys.database_principals g ON g.principal_id = p.grantee_principal_id LEFT JOIN master.sys.database_principals t ON p.class = 4 AND t.principal_id = p.major_id WHERE p.permission_name = 'IMPERSONATE'"
            'msdb user'        = "SELECT name, type_desc FROM msdb.sys.database_principals WHERE type IN ('S','U','G') AND name NOT LIKE '##%'"
            'msdb permission'  = "SELECT g.name, p.permission_name, p.state_desc, ISNULL(t.name, p.class_desc) FROM msdb.sys.database_permissions p JOIN msdb.sys.database_principals g ON g.principal_id = p.grantee_principal_id LEFT JOIN msdb.sys.database_principals t ON p.class = 4 AND t.principal_id = p.major_id WHERE p.permission_name = 'IMPERSONATE'"
            'setting'          = "SELECT 'login mode', CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS varchar) UNION ALL SELECT 'version', CAST(SERVERPROPERTY('ProductVersion') AS varchar) UNION ALL SELECT 'edition', CAST(SERVERPROPERTY('Edition') AS varchar)"
        }
        foreach ($q in $queries.GetEnumerator()) {
            # sqlcmd as sa: the login itself proves sa is enabled and has the lab's password.
            $out = & sqlcmd -S $instance -U sa -P $sa -h -1 -W -s '|' -Q "SET NOCOUNT ON; $($q.Value)" 2>&1
            if ($LASTEXITCODE) { Add-Line 'mssql' 'ERROR' "$($q.Key): $($out -join ' ')"; continue }
            foreach ($row in $out | Where-Object { "$_".Trim() -ne '' }) { Add-Line 'mssql' $q.Key ("$row".Trim()) }
        }
        Add-Line 'mssql' 'sa login' 'ok with the lab password'
    }
}

# --- Active Directory (on a DC) --------------------------------------------------------------------

if ($isDc) {
    Import-Module ActiveDirectory
    $domain = Get-ADDomain
    $root = $domain.DistinguishedName
    $configNc = (Get-ADRootDSE).configurationNamingContext

    Invoke-Section 'ad domain' {
        Add-Line 'ad domain' 'dns root' $domain.DNSRoot
        Add-Line 'ad domain' 'netbios' $domain.NetBIOSName
        Add-Line 'ad domain' 'mode' $domain.DomainMode
        Add-Line 'ad domain' 'parent' "$($domain.ParentDomain)"
        Add-Line 'ad domain' 'children' (Join-Sorted $domain.ChildDomains)
        Add-Line 'ad domain' 'sid' $domain.DomainSID.Value
        $forest = Get-ADForest
        Add-Line 'ad domain' 'forest' "$($forest.Name); mode $($forest.ForestMode); domains $(Join-Sorted $forest.Domains)"
        foreach ($dc in Get-ADDomainController -Filter *) {
            Add-Line 'ad domain' "dc $($dc.HostName)" "site $($dc.Site); global catalog $($dc.IsGlobalCatalog); roles $(Join-Sorted $dc.OperationMasterRoles); ip $($dc.IPv4Address)"
        }
        foreach ($t in Get-ADTrust -Filter *) {
            Add-Line 'ad domain' "trust $($t.Name)" "direction $($t.Direction); type $($t.TrustType); transitive $(-not $t.DisallowTransivity); forest $($t.ForestTransitive); sid filtering $($t.SIDFilteringQuarantined)"
        }
        $pp = Get-ADDefaultDomainPasswordPolicy
        Add-Line 'ad domain' 'password policy' "complexity $($pp.ComplexityEnabled); min length $($pp.MinPasswordLength); history $($pp.PasswordHistoryCount); max age $($pp.MaxPasswordAge); min age $($pp.MinPasswordAge); lockout threshold $($pp.LockoutThreshold); lockout duration $($pp.LockoutDuration); observation $($pp.LockoutObservationWindow); reversible $($pp.ReversibleEncryptionEnabled)"
        foreach ($f in Get-ADFineGrainedPasswordPolicy -Filter * -ErrorAction SilentlyContinue) { Add-Line 'ad domain' "fine-grained policy $($f.Name)" "precedence $($f.Precedence)" }
    }

    Invoke-Section 'ad ous' {
        foreach ($o in Get-ADOrganizationalUnit -Filter * -Properties Description, ProtectedFromAccidentalDeletion, gPLink) {
            Add-Line 'ad ous' $o.DistinguishedName "description $($o.Description); protected $($o.ProtectedFromAccidentalDeletion)"
        }
    }

    function Get-Names($Dns) { Join-Sorted ($Dns | ForEach-Object { ($_ -split ',', 2)[0] -replace '^CN=', '' }) }

    Invoke-Section 'ad users' {
        $props = 'Description', 'GivenName', 'Surname', 'City', 'Enabled', 'PasswordNeverExpires', 'CannotChangePassword', 'PasswordNotRequired', 'DoesNotRequirePreAuth', 'TrustedForDelegation', 'TrustedToAuthForDelegation', 'AccountNotDelegated', 'userAccountControl', 'servicePrincipalName', 'msDS-AllowedToDelegateTo', 'msDS-AllowedToActOnBehalfOfOtherIdentity', 'MemberOf', 'PrimaryGroup', 'ScriptPath', 'HomeDirectory', 'UserPrincipalName', 'msDS-SupportedEncryptionTypes', 'SIDHistory'
        foreach ($u in Get-ADUser -Filter * -Properties $props) {
            Add-Line 'ad users' $u.SamAccountName "dn $($u.DistinguishedName); enabled $($u.Enabled); given $($u.GivenName); surname $($u.Surname); city $($u.City); description $($u.Description); upn $($u.UserPrincipalName); uac $($u.userAccountControl); never expires $($u.PasswordNeverExpires); cannot change $($u.CannotChangePassword); not required $($u.PasswordNotRequired); no preauth $($u.DoesNotRequirePreAuth); unconstrained $($u.TrustedForDelegation); protocol transition $($u.TrustedToAuthForDelegation); sensitive $($u.AccountNotDelegated); enc types $($u.'msDS-SupportedEncryptionTypes'); script $($u.ScriptPath); home $($u.HomeDirectory); primary $(Get-Names $u.PrimaryGroup)"
            Add-Line 'ad users' "$($u.SamAccountName) member of" (Get-Names $u.MemberOf)
            Add-Line 'ad users' "$($u.SamAccountName) spns" (Join-Sorted $u.servicePrincipalName)
            Add-Line 'ad users' "$($u.SamAccountName) delegates to" (Join-Sorted $u.'msDS-AllowedToDelegateTo')
            if ($u.'msDS-AllowedToActOnBehalfOfOtherIdentity') { Add-Line 'ad users' "$($u.SamAccountName) rbcd" 'set' }
            if ($u.SIDHistory) { Add-Line 'ad users' "$($u.SamAccountName) sid history" (Join-Sorted $u.SIDHistory) }
        }
    }

    Invoke-Section 'ad groups' {
        # Another domain's member is stored either as a foreign security principal or, inside the
        # forest, by its DN: either way it is shown as DOMAIN\name.
        # The NetBIOS names from this DC's own copy of the forest's partitions (no other DC asked).
        $netbiosByRoot = @{}
        $partitions = "CN=Partitions,$((Get-ADRootDSE).configurationNamingContext)"
        foreach ($ref in Get-ADObject -SearchBase $partitions -LDAPFilter '(&(objectClass=crossRef)(nETBIOSName=*))' -Properties nCName, nETBIOSName) {
            $netbiosByRoot[$ref.nCName.ToLowerInvariant()] = $ref.nETBIOSName
        }
        foreach ($g in Get-ADGroup -Filter * -Properties Description, ManagedBy, Members) {
            $members = @($g.Members | ForEach-Object {
                $name = ($_ -split ',', 2)[0] -replace '^CN=', ''
                $memberRoot = ($_ -replace '^.*?(?=,DC=)', '').TrimStart(',').ToLowerInvariant()
                if ($_ -like 'CN=S-1-*,CN=ForeignSecurityPrincipals,*') { Resolve-Sid $name }
                elseif ($memberRoot -ne $root.ToLowerInvariant() -and $netbiosByRoot.ContainsKey($memberRoot)) { "$($netbiosByRoot[$memberRoot])\$name" }
                else { $name }
            })
            Add-Line 'ad groups' $g.Name "dn $($g.DistinguishedName); scope $($g.GroupScope); category $($g.GroupCategory); managed by $(Get-Names $g.ManagedBy); description $($g.Description)"
            Add-Line 'ad groups' "$($g.Name) members" (Join-Sorted $members)
        }
    }

    Invoke-Section 'ad computers' {
        foreach ($c in Get-ADComputer -Filter * -Properties servicePrincipalName, 'msDS-AllowedToDelegateTo', TrustedForDelegation, TrustedToAuthForDelegation, userAccountControl, 'msDS-AllowedToActOnBehalfOfOtherIdentity', OperatingSystem, Description) {
            Add-Line 'ad computers' $c.Name "dn $($c.DistinguishedName); enabled $($c.Enabled); uac $($c.userAccountControl); unconstrained $($c.TrustedForDelegation); protocol transition $($c.TrustedToAuthForDelegation); os $($c.OperatingSystem); description $($c.Description)"
            Add-Line 'ad computers' "$($c.Name) spns" (Join-Sorted ($c.servicePrincipalName | Where-Object { $_ -notmatch '^(Dfsr-12F9A27C-BF97-4787-9364-D31B6C55EB04|E3514235-4B06-11D1-AB04-00C04FC2DCD2|GC|ldap|DNS|RestrictedKrbHost|HOST|TERMSRV|WSMAN|RPC|exchangeAB)/' }))
            Add-Line 'ad computers' "$($c.Name) delegates to" (Join-Sorted $c.'msDS-AllowedToDelegateTo')
            if ($c.'msDS-AllowedToActOnBehalfOfOtherIdentity') { Add-Line 'ad computers' "$($c.Name) rbcd" (Join-Sorted ($c.'msDS-AllowedToActOnBehalfOfOtherIdentity'.Access | ForEach-Object { Get-Identity $_.IdentityReference })) }
        }
    }

    Invoke-Section 'ad service accounts' {
        foreach ($s in Get-ADServiceAccount -Filter * -Properties servicePrincipalName, PrincipalsAllowedToRetrieveManagedPassword, DNSHostName) {
            Add-Line 'ad service accounts' $s.Name "dns $($s.DNSHostName); spns $(Join-Sorted $s.servicePrincipalName); may retrieve $(Get-Names $s.PrincipalsAllowedToRetrieveManagedPassword)"
        }
    }

    # Every ACE set on the object itself (not inherited), for the objects the lab creates or
    # changes and the ones its ACLs target: the domain, AdminSDHolder, OUs, users, groups,
    # computers, GPO containers. SDProp rewrites protected accounts' ACLs from AdminSDHolder
    # within an hour of a change: compare two builds at the same age, or after an hour.
    Invoke-Section 'ad acls' {
        Push-Location AD:
        try {
            $objects = @($root, "CN=AdminSDHolder,CN=System,$root")
            $objects += @(Get-ADOrganizationalUnit -Filter * | ForEach-Object DistinguishedName)
            $objects += @(Get-ADUser -Filter * | ForEach-Object DistinguishedName)
            $objects += @(Get-ADGroup -Filter * | ForEach-Object DistinguishedName)
            $objects += @(Get-ADComputer -Filter * | ForEach-Object DistinguishedName)
            $gpoNames = @{}
            foreach ($g in Get-ADObject -SearchBase "CN=Policies,CN=System,$root" -SearchScope OneLevel -Filter * -Properties displayName) {
                $objects += $g.DistinguishedName
                if ($g.displayName -notin 'Default Domain Policy', 'Default Domain Controllers Policy') { $gpoNames[$g.DistinguishedName] = $g.displayName }
            }
            foreach ($dn in $objects) {
                $acl = Get-Acl -Path "AD:$dn"
                $aces = @($acl.Access | Where-Object { -not $_.IsInherited } | ForEach-Object {
                    "$(Get-Identity $_.IdentityReference): $($_.AccessControlType) $($_.ActiveDirectoryRights) object $($_.ObjectType) inherited object $($_.InheritedObjectType) inheritance $($_.InheritanceType)"
                })
                $label = $dn -replace [regex]::Escape(",$root") + '$', ''
                # A GPO the lab creates gets a new GUID each install: named by its display name.
                if ($gpoNames.ContainsKey($dn)) { $label = "CN={$($gpoNames[$dn])},CN=Policies,CN=System" }
                Add-Line 'ad acls' $label "owner $(Get-Identity $acl.Owner); protected $($acl.AreAccessRulesProtected)"
                foreach ($a in $aces | Sort-Object -Unique) { Add-Line 'ad acls' "$label ace" $a }
            }
        } finally { Pop-Location }
    }

    Invoke-Section 'gpos' {
        # GPO containers and their links straight from AD (works without the GPMC module).
        $gpos = @{}
        foreach ($g in Get-ADObject -SearchBase "CN=Policies,CN=System,$root" -SearchScope OneLevel -Filter * -Properties displayName, flags, versionNumber, gPCWQLFilter) {
            $gpos[$g.Name.ToLowerInvariant()] = $g.displayName
            Add-Line 'gpos' $g.displayName "flags $($g.flags); wmi filter $([bool]$g.gPCWQLFilter)"
        }
        $linked = @($root) + @(Get-ADOrganizationalUnit -Filter * | ForEach-Object DistinguishedName)
        foreach ($dn in $linked) {
            $link = (Get-ADObject -Identity $dn -Properties gPLink).gPLink
            if (-not $link) { continue }
            $entries = [regex]::Matches($link, '\[LDAP://cn=(\{[^}]+\}),[^;]*;(\d)\]') | ForEach-Object {
                $name = $gpos[$_.Groups[1].Value.ToLowerInvariant()]
                "$name (options $($_.Groups[2].Value))"
            }
            Add-Line 'gpos' "links on $dn" ($entries -join ' > ')
        }
        if (Get-Module -ListAvailable GroupPolicy) {
            Import-Module GroupPolicy
            foreach ($g in Get-GPO -All) {
                Add-Line 'gpos' "$($g.DisplayName) status" "$($g.GpoStatus); description $($g.Description)"
                foreach ($p in Get-GPPermission -Guid $g.Id -All) {
                    Add-Line 'gpos' "$($g.DisplayName) permission" "$($p.Trustee.Domain)\$($p.Trustee.Name): $($p.Permission) denied $($p.Denied)"
                }
                [xml]$report = Get-GPOReport -Guid $g.Id -ReportType Xml
                foreach ($node in $report.SelectNodes("//*[local-name()='RegistrySetting' or local-name()='Policy' or local-name()='Account' or local-name()='SecurityOptions' or local-name()='UserRightsAssignment' or local-name()='Audit']")) {
                    $text = ($node.InnerText -replace '\s+', ' ').Trim()
                    if ($text) { Add-Line 'gpos' "$($g.DisplayName) setting $($node.LocalName)" $text }
                }
            }
        } else {
            Add-Line 'gpos' 'ERROR' 'GroupPolicy module not installed here: settings and permissions of GPOs not read (containers and links are)'
        }
    }

    Invoke-Section 'dns server' {
        foreach ($z in Get-DnsServerZone) {
            Add-Line 'dns server' "zone $($z.ZoneName)" "type $($z.ZoneType); ds integrated $($z.IsDsIntegrated); replication $($z.ReplicationScope); reverse $($z.IsReverseLookupZone); masters $(Join-Sorted $z.MasterServers.IPAddressToString); dynamic update $($z.DynamicUpdate)"
            if ($z.ZoneType -eq 'Primary' -and -not $z.IsAutoCreated -and $z.ZoneName -ne 'TrustAnchors') {
                foreach ($r in Get-DnsServerResourceRecord -ZoneName $z.ZoneName | Where-Object { $_.RecordType -in 'A', 'NS', 'CNAME', 'SRV' }) {
                    $data = switch ($r.RecordType) {
                        'A' { $r.RecordData.IPv4Address.IPAddressToString }
                        'NS' { $r.RecordData.NameServer }
                        'CNAME' { $r.RecordData.HostNameAlias }
                        'SRV' { "$($r.RecordData.DomainName):$($r.RecordData.Port)" }
                    }
                    # The NAT adapter's address isn't registered by design; any other non-lab A is per install.
                    if ($r.RecordType -eq 'A' -and $data -notlike '192.168.56.*') { $data = 'non-lab address' }
                    Add-Line 'dns server' "record $($z.ZoneName) $($r.HostName) $($r.RecordType)" $data
                }
            }
        }
        $fwd = Get-DnsServerForwarder
        Add-Line 'dns server' 'forwarders' "$(Join-Sorted $fwd.IPAddress.IPAddressToString); root hints $($fwd.UseRootHint)"
        Add-Line 'dns server' 'listen addresses' (Join-Sorted (Get-DnsServerSetting -All).ListeningIPAddress)
        $natNet = @(Get-NetIPAddress -AddressFamily IPv4 -PrefixOrigin Dhcp -ErrorAction SilentlyContinue | ForEach-Object { ($_.IPAddress -split '\.')[0..2] -join '.' })[0]
        if ($natNet) { $natNet = "$natNet." }
        foreach ($z in Get-DnsServerZone | Where-Object { $_.ZoneType -eq 'Primary' -and -not $_.IsReverseLookupZone -and -not $_.IsAutoCreated }) {
            foreach ($d in Get-DnsServerZoneDelegation -Name $z.ZoneName -ErrorAction SilentlyContinue) {
                # A NAT (DHCP) address the child DC registered is per install: shown as <nat>.
                $glue = @($d.IPAddress.RecordData.IPv4Address.IPAddressToString | ForEach-Object { if ($natNet -and $_.StartsWith($natNet)) { '<nat>' } else { $_ } })
                Add-Line 'dns server' "delegation $($z.ZoneName) $($d.ChildZoneName)" "$(Join-Sorted ($d.NameServer.RecordData.NameServer)); $(Join-Sorted $glue)"
            }
        }
    }

    # ADCS lives in the forest's configuration partition: the same on both DCs, dumped on each.
    Invoke-Section 'adcs' {
        $pks = "CN=Public Key Services,CN=Services,$configNc"
        foreach ($ca in Get-ADObject -SearchBase "CN=Enrollment Services,$pks" -SearchScope OneLevel -Filter * -Properties dNSHostName, certificateTemplates, flags) {
            Add-Line 'adcs' "ca $($ca.Name)" "host $($ca.dNSHostName); flags $($ca.flags)"
            Add-Line 'adcs' "ca $($ca.Name) published templates" (Join-Sorted $ca.certificateTemplates)
        }
        foreach ($ca in Get-ADObject -SearchBase "CN=Certification Authorities,$pks" -SearchScope OneLevel -Filter *) { Add-Line 'adcs' "root ca $($ca.Name)" }
        $tprops = 'displayName', 'msPKI-Certificate-Name-Flag', 'msPKI-Enrollment-Flag', 'msPKI-Private-Key-Flag', 'msPKI-RA-Signature', 'pKIExtendedKeyUsage', 'msPKI-Certificate-Application-Policy', 'msPKI-Template-Schema-Version', 'flags'
        foreach ($t in Get-ADObject -SearchBase "CN=Certificate Templates,$pks" -SearchScope OneLevel -Filter * -Properties $tprops) {
            Add-Line 'adcs' "template $($t.Name)" "display $($t.displayName); name flag $($t.'msPKI-Certificate-Name-Flag'); enrollment flag $($t.'msPKI-Enrollment-Flag'); private key flag $($t.'msPKI-Private-Key-Flag'); ra signatures $($t.'msPKI-RA-Signature'); eku $(Join-Sorted $t.pKIExtendedKeyUsage); app policy $(Join-Sorted $t.'msPKI-Certificate-Application-Policy'); schema $($t.'msPKI-Template-Schema-Version'); flags $($t.flags)"
        }
        # Who may enroll in the templates the lab adds (Windows' own templates keep their ACLs).
        Push-Location AD:
        try {
            foreach ($t in Get-ADObject -SearchBase "CN=Certificate Templates,$pks" -SearchScope OneLevel -Filter * -Properties 'msPKI-Template-Schema-Version', whenCreated | Where-Object { $_.Name -notin $script:builtinTemplates }) {
                $acl = Get-Acl -Path "AD:$($t.DistinguishedName)"
                foreach ($a in $acl.Access | Where-Object { -not $_.IsInherited }) {
                    Add-Line 'adcs' "template $($t.Name) ace" "$(Get-Identity $a.IdentityReference): $($a.AccessControlType) $($a.ActiveDirectoryRights) object $($a.ObjectType)"
                }
            }
        } finally { Pop-Location }
        if (Get-Service CertSvc -ErrorAction SilentlyContinue) {
            $name = (& certutil -cainfo name 2>$null | Select-String 'CA name:').ToString() -replace '.*CA name:\s*', ''
            Add-Line 'adcs' 'local ca' $name
            Add-Line 'adcs' 'local ca templates' (Join-Sorted (& certutil -catemplates 2>$null | Where-Object { $_ -match '^\S.*:' } | ForEach-Object { ($_ -split ':')[0].Trim() }))
            $edit = (& certutil -getreg policy\EditFlags 2>$null | Select-String 'EditFlags REG_DWORD').ToString().Trim()
            Add-Line 'adcs' 'local ca edit flags' $edit
        }
    }
}

# --- Passwords from the lab's data (opt-in) -------------------------------------------------------

if ($CheckPasswords -and $lab) {
    Invoke-Section 'passwords' {
        Add-Type -AssemblyName System.DirectoryServices.AccountManagement
        if ($isDc) {
            $dn = (Get-ADDomain).DNSRoot
            $d = $lab.domains.$dn
            $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext 'Domain', $dn
            foreach ($u in $d.users.PSObject.Properties) {
                Add-Line 'passwords' "$dn\$($u.Name)" ($(if ($ctx.ValidateCredentials($u.Name, $u.Value.password)) { 'ok' } else { 'WRONG' }))
            }
            Add-Line 'passwords' "$dn\administrator" ($(if ($ctx.ValidateCredentials('administrator', $d.domain_password)) { 'ok' } else { 'WRONG' }))
        } else {
            $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext 'Machine'
            foreach ($h in $lab.hosts.PSObject.Properties | Where-Object { $_.Value.hostname -eq $env:COMPUTERNAME }) {
                Add-Line 'passwords' 'local administrator' ($(if ($ctx.ValidateCredentials('Administrator', $h.Value.local_admin_password)) { 'ok' } else { 'WRONG' }))
                # A host without local_users has none to try (a missing key would loop once on nothing).
                foreach ($u in @($h.Value.local_users.PSObject.Properties | Where-Object { $_ })) {
                    Add-Line 'passwords' "local $($u.Name)" ($(if ($ctx.ValidateCredentials($u.Name, $u.Value.password)) { 'ok' } else { 'WRONG' }))
                }
            }
        }
    }
}

# --- Print -------------------------------------------------------------------------------------------

foreach ($s in $script:sections.GetEnumerator()) {
    $s.Value | Sort-Object -Unique -Culture 'en-US' | ForEach-Object { $_ }
}
