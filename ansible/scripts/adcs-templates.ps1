# The vulnerable certificate templates (adcs_templates, ESC1), published on the CA. Ansible runs
# this one as the domain admin (become), as GOAD did: a template is created in the configuration
# partition by its owner.
#
# GOAD means Domain Users to enroll in ESC1 (that is the vulnerability: any user asks for a
# certificate naming whoever it likes): New-ADCSTemplate -Identity "<domain>\Domain Users" sets
# that right. But a GOAD-Light built by GOAD's own playbook has no Enroll right on ESC1, so its ESC1
# can't be used. GOAD's task skips a template that exists (if (-not (Get-ADCSTemplate ...))), and
# a failure in the module's rights step doesn't stop it (no ErrorAction Stop), so once the rights
# are missing no later run puts them back. (The same task run by hand on a finished lab does set
# them: the failure is a first run's.) Here the rights are set on every run, whether the template
# was just made or was already there: granted by SID (the domain's SID + 513, Domain Users),
# through ADSI, Read and Enroll as the module's -Identity gives, and read back.
. "$PSScriptRoot\common.ps1"

$null = Invoke-Native gpupdate /force -Quiet
Write-Step 'group policy refreshed'

Copy-LabFile "$GoadRoot\files\ADCSTemplate" 'C:\Program Files\WindowsPowerShell\Modules\ADCSTemplate'
New-Directory 'c:\setup'
Import-Module ADCSTemplate -Force -Verbose:$false

foreach ($t in Get-Entries $Me.vulns_vars.adcs_templates) {
    if (Get-ADCSTemplate -DisplayName $t.Value.template_name) { Write-Step "template in place: $($t.Value.template_name)"; continue }
    New-ADCSTemplate -DisplayName $t.Value.template_name -JSON (Get-Content $t.Value.template_file -Raw) -Publish
    Set-Changed "certificate template $($t.Value.template_name), published"
}

# Domain Users: Read and Enroll on each template (once: a later run finds them).
$rootDse = [ADSI]'LDAP://RootDSE'
$domainSid = New-Object System.Security.Principal.SecurityIdentifier(([ADSI]"LDAP://$($rootDse.defaultNamingContext)").objectSid.Value, 0)
$domainUsers = New-Object System.Security.Principal.SecurityIdentifier("$($domainSid.Value)-513")
$enroll = [GUID]'0e10c968-78fb-11d2-90d4-00c04f79dc55'
$templates = "CN=Certificate Templates,CN=Public Key Services,CN=Services,$($rootDse.configurationNamingContext)"
foreach ($t in Get-Entries $Me.vulns_vars.adcs_templates) {
    $name = $t.Value.template_name
    $entry = [ADSI]"LDAP://CN=$($name.Replace(' ', '')),$templates"
    if (-not $entry.psbase.Guid) { throw "certificate template $name not found under $templates" }
    $acl = $entry.psbase.ObjectSecurity
    $rules = $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
    $has = { param($Right, $Type) @($rules | Where-Object { $_.IdentityReference -eq $domainUsers -and $_.AccessControlType -eq 'Allow' -and ($_.ActiveDirectoryRights -band $Right) -eq $Right -and $_.ObjectType -eq $Type }).Count -gt 0 }
    $none = [GUID]::Empty
    $added = @()
    if (-not (& $has ([System.DirectoryServices.ActiveDirectoryRights]::GenericRead) $none)) {
        $acl.AddAccessRule((New-Object System.DirectoryServices.ActiveDirectoryAccessRule($domainUsers, 'GenericRead', 'Allow', $none, 'None', $none)))
        $added += 'Read'
    }
    if (-not (& $has ([System.DirectoryServices.ActiveDirectoryRights]::ExtendedRight) $enroll)) {
        $acl.AddAccessRule((New-Object System.DirectoryServices.ActiveDirectoryAccessRule($domainUsers, 'ExtendedRight', 'Allow', $enroll, 'None', $none)))
        $added += 'Enroll'
    }
    if ($added) {
        $entry.psbase.ObjectSecurity = $acl
        $entry.psbase.CommitChanges()
        Set-Changed "certificate template ${name}: Domain Users may $($added -join ' and ')"
    } else {
        Write-Step "certificate template ${name}: Domain Users already enroll"
    }
    # Read back: the vulnerability is the right being there.
    $entry = [ADSI]"LDAP://CN=$($name.Replace(' ', '')),$templates"
    $rules = $entry.psbase.ObjectSecurity.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])
    if (-not (& $has ([System.DirectoryServices.ActiveDirectoryRights]::ExtendedRight) $enroll)) { throw "certificate template ${name}: Domain Users still can't enroll" }
}

Complete-Phase
