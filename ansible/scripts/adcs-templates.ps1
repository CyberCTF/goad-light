# The vulnerable certificate templates (adcs_templates, ESC1), published on the CA. Ansible runs
# this one as the domain admin (become), as GOAD did: a template is created in the configuration
# partition by its owner.
#
# GOAD passed -Identity "<domain>\Domain Users" for an Enroll ACE, but the lab it builds has no
# such ACE on ESC1: the module's lookup failed and, without ErrorAction Stop, it went on to
# publish. The lab's state is the reference, so no -Identity here (and ESC1 stays enrollable only
# as GOAD's lab leaves it).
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

Complete-Phase
