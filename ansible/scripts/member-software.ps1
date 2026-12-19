# A member server, before it can join (its domain is still being created): everything that needs
# no domain. IIS with its management and IIS 6 tools (the iis group), the WebDAV client, the file
# server role, GOAD's picture, SSMS (mssql_ssms), and MSSQL's installer, media and configuration
# file (mssql) so that only the install itself waits for the domain. The downloads run while the
# features install. Ends with whether a restart is due.
. "$PSScriptRoot\common.ps1"

$reboot = $false
$groups = @($Run.groups)
$mssql = $Me.mssql
$sqlDir = 'c:\setup\mssql'

# --- Downloads, in the background ---------------------------------------------------------------------
$downloads = @()
if ($groups -contains 'mssql_ssms' -or $groups -contains 'mssql') {
    foreach ($d in 'c:\setup', $sqlDir, "$sqlDir\media") { New-Directory $d }
}
$want = @()
if ($groups -contains 'mssql_ssms') { $want += , @($Run.ssms_url, "$sqlDir\SSMS20_installer.exe") }
if ($groups -contains 'mssql') { $want += , @($Run.mssql_url, "$sqlDir\sql_installer.exe") }
foreach ($w in $want) {
    if (Test-Path -LiteralPath $w[1]) { Write-Step "present: $($w[1])"; continue }
    Write-Step "downloading $($w[0]) in the background"
    $downloads += Start-Job -ArgumentList $w[0], $w[1] -ScriptBlock {
        param($url, $dest)
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        (New-Object System.Net.WebClient).DownloadFile($url, "$dest.part")
        Move-Item -LiteralPath "$dest.part" -Destination $dest -Force
    }
}

# --- Windows Update stays on here (the update group): started, automatic, as the iis role left it --
if ($groups -contains 'iis' -or $groups -contains 'update') {
    $wu = Get-CimInstance Win32_Service -Filter "Name='wuauserv'"
    # Started once, as GOAD did; it stops by itself when idle, so a later run leaves it be.
    if ($wu.StartMode -ne 'Auto') { Set-Service wuauserv -StartupType Automatic; Start-Service wuauserv; Set-Changed 'wuauserv automatic, started' }
}

# --- IIS -----------------------------------------------------------------------------------------------
if ($groups -contains 'iis') {
    $reboot = (Install-Features Web-Mgmt-Tools, Web-Mgmt-Console, Web-Scripting-Tools, Web-Mgmt-Service) -or $reboot
    # SYSTEM's rights on the machine keys, which the IIS 6 components' install needs.
    Add-FolderAce 'C:\ProgramData\Microsoft\Crypto\RSA\MachineKeys' SYSTEM FullControl 'ContainerInherit, ObjectInherit' 'InheritOnly'
    $reboot = (Install-Features Web-Mgmt-Compat, Web-Metabase, Web-Lgcy-Mgmt-Console, Web-Lgcy-Scripting, Web-WMI) -or $reboot
    $reboot = (Install-Features Web-Server -AllSubFeatures -ManagementTools) -or $reboot
    New-Directory 'C:\inetpub'
    New-Directory 'C:\inetpub\wwwroot'
    # GOAD's default page, only on a fresh IIS: the lab's own site (settings, files) replaces it.
    if (-not (Test-Path 'C:\inetpub\wwwroot\index.html')) { Copy-LabFile "$GoadRoot\files\iis-index.html" 'C:\inetpub\wwwroot\index.html' }
}
if ($groups -contains 'webdav') { $reboot = (Install-Features WebDAV-Redirector) -or $reboot }
# The file server role, as member_server installs it before the join.
$reboot = (Install-Features File-Services, FS-FileServer -ManagementTools) -or $reboot

# GOAD's picture, on every member server (settings/copy_files).
New-Directory 'C:\tmp'
Copy-LabFile "$GoadRoot\files\GOAD.png" 'C:\tmp\GOAD.png'

# --- MSSQL's configuration file, byte for byte what GOAD's template renders -------------------------
if ($groups -contains 'mssql') {
    $svc = "$MyDomain\$($mssql.svcaccount)"
    $svcPassword = $Lab.domains.$MyDomain.users.($mssql.svcaccount).password
    $ini = @(
        ';SQL Server Configuration File', '[OPTIONS]', 'IACCEPTSQLSERVERLICENSETERMS="True"', 'ACTION="Install"', 'ENU="True"',
        'QUIET="True"', 'QUIETSIMPLE="False"', 'UpdateEnabled="False"', 'ERRORREPORTING="False"', 'USEMICROSOFTUPDATE="False"',
        'FEATURES=SQLENGINE,FULLTEXT', 'UpdateSource="MU"', 'HELP="False"', 'INDICATEPROGRESS="False"', 'X86="False"',
        'INSTALLSHAREDDIR="C:\Program Files\Microsoft SQL Server"', 'INSTALLSHAREDWOWDIR="C:\Program Files (x86)\Microsoft SQL Server"',
        "INSTANCENAME=`"$($Run.sql_instance)`"", 'SQMREPORTING="False"', "INSTANCEID=`"$($Run.sql_instance)`"",
        'RSINSTALLMODE="DefaultNativeMode"', 'INSTANCEDIR="C:\Program Files\Microsoft SQL Server"',
        'AGTSVCACCOUNT="NT AUTHORITY\NETWORK SERVICE"', 'AGTSVCSTARTUPTYPE="Automatic"', 'COMMFABRICPORT="0"',
        'COMMFABRICNETWORKLEVEL="0"', 'COMMFABRICENCRYPTION="0"', 'MATRIXCMBRICKCOMMPORT="0"', 'SQLSVCSTARTUPTYPE="Automatic"',
        'FILESTREAMLEVEL="0"', 'ENABLERANU="False"', 'SQLCOLLATION="SQL_Latin1_General_CP1_CI_AS"', "SQLSVCACCOUNT=`"$svc`""
    )
    if ($svcPassword) { $ini += "SQLSVCPASSWORD=`"$svcPassword`"" }
    $ini += @(
        "SAPWD=`"$($mssql.sa_password)`"", "SQLSYSADMINACCOUNTS=`"$svc`"", 'ADDCURRENTUSERASSQLADMIN="True"', 'TCPENABLED="1"',
        'NPENABLED="0"', 'BROWSERSVCSTARTUPTYPE="Disabled"', 'RSSVCSTARTUPTYPE="manual"', 'FTSVCACCOUNT="NT Service\MSSQLFDLauncher"'
    )
    $text = $ini -join "`r`n"
    $iniPath = "$sqlDir\sql_conf.ini"
    if (-not (Test-Path $iniPath) -or [IO.File]::ReadAllText($iniPath) -cne $text) {
        [IO.File]::WriteAllText($iniPath, $text, (New-Object System.Text.UTF8Encoding($false)))
        Set-Changed $iniPath
    }
}

# --- The downloads, then SSMS and MSSQL's media -------------------------------------------------------
foreach ($j in $downloads) {
    $j | Wait-Job | Out-Null
    if ($j.State -ne 'Completed') { throw "download failed: $(($j | Receive-Job 2>&1) -join ' ')" }
    $j | Receive-Job | Out-Null
    Set-Changed "downloaded ($($j.Id))"
}

if ($groups -contains 'mssql_ssms') {
    $ssms = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Microsoft SQL Server Management Studio*' }
    if (-not $ssms) {
        Write-Step 'installing SSMS'
        $rc = Invoke-Native "$sqlDir\SSMS20_installer.exe" '/install', '/quiet', '/norestart' -Ok 0, 3010
        Set-Changed "SSMS (exit $rc)"
        $reboot = $true
    } else { Write-Step "SSMS in place: $(@($ssms)[0].DisplayName)" }
}

if ($groups -contains 'mssql') {
    # The Express package, downloaded and unpacked now; the install after the join runs its setup.
    $media = "$sqlDir\media"
    $package = Get-ChildItem -LiteralPath $media -Filter '*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $package) {
        Write-Step 'downloading the MSSQL media'
        $null = Invoke-Native "$sqlDir\sql_installer.exe" '/ACTION=Download', "/MEDIAPATH=$media", '/MEDIATYPE=Core', '/QUIET' -Quiet
        $package = Get-ChildItem -LiteralPath $media -Filter '*.exe' | Select-Object -First 1
        if (-not $package) { throw "no MSSQL package in $media after the download" }
        Set-Changed "MSSQL media $($package.Name)"
    }
    $extracted = Join-Path $media $package.BaseName
    if (-not (Test-Path "$extracted\setup.exe")) {
        $null = Invoke-Native $package.FullName '/q', "/x:$extracted"
        Set-Changed "MSSQL media unpacked in $extracted"
    } else { Write-Step "MSSQL media in place: $extracted" }
}

if (Test-PendingRename) { $reboot = $true }
Complete-Phase
[pscustomobject]@{ reboot_required = $reboot }
