# The forest's enterprise CA on this DC (the adcs group): AD CS with web enrollment (ESC8), its
# CA named <NETBIOS>-CA.
. "$PSScriptRoot\common.ps1"

$null = Install-Features AD-Certificate -AllSubFeatures -ManagementTools
$null = Install-Features ADCS-Cert-Authority -ManagementTools
$webEnrollment = $true
if ($null -ne $MyDomainData.ca_web_enrollment) { $webEnrollment = [bool]$MyDomainData.ca_web_enrollment }
if ($webEnrollment) { $null = Install-Features ADCS-Web-Enrollment }

$caName = "$($MyDomainData.netbios_name)-CA"
$caConfigured = [bool](Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\CertSvc\Configuration' -Name Active -ErrorAction SilentlyContinue)
if (-not $caConfigured) {
    Write-Step "configuring the enterprise root CA $caName"
    Install-AdcsCertificationAuthority -Credential (Get-DomainAdminCredential $MyDomain) -CAType EnterpriseRootCA `
        -CryptoProviderName 'RSA#Microsoft Software Key Storage Provider' -KeyLength 2048 -HashAlgorithmName SHA256 `
        -ValidityPeriod Years -ValidityPeriodUnits 5 -CACommonName $caName -Force | Out-Null
    Set-Changed "CA $caName"
} else { Write-Step "CA in place: $((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\CertSvc\Configuration').Active)" }

if ($webEnrollment) {
    Import-Module WebAdministration -Verbose:$false
    if (-not (Get-WebApplication -Site 'Default Web Site' -Name CertSrv)) {
        Install-AdcsWebEnrollment -Force | Out-Null
        Set-Changed 'CA web enrollment'
    } else { Write-Step 'CA web enrollment in place' }
}

if ($script:GoadChanged) { $null = Invoke-Native gpupdate /force -Quiet; Write-Step 'group policy refreshed' }

Complete-Phase
