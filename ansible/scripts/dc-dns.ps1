# A DC's DNS server, right after its promotion's restart: it answers on the lab address only,
# forwards to the lab's forwarder (no root hints). A child domain's DC also forwards its parent's
# zone to the parent DC and starts AD Web Services on its own (GOAD issue 156). It first waits for
# the DC to advertise itself (Wait-DcAdvertising): every later phase, and every other machine, needs it.
. "$PSScriptRoot\common.ps1"

Wait-DcAdvertising

$ip = $Run.ips.$HostKey
$listen = @((Get-DnsServerSetting -All).ListeningIPAddress | ForEach-Object { "$_" })
if (($listen -join ',') -ne $ip) {
    $null = Invoke-Native dnscmd ., /resetlistenaddresses, $ip -Quiet
    Set-Changed "DNS listens on $ip only"
}

$fwd = Get-DnsServerForwarder
if ((@($fwd.IPAddress | ForEach-Object { "$_" }) -join ',') -ne $Run.dns_forwarder -or $fwd.UseRootHint) {
    Set-DnsServerForwarder -IPAddress $Run.dns_forwarder -UseRootHint $false
    Set-Changed "DNS forwarder $($Run.dns_forwarder), no root hints"
}

$parentDomain = ($MyDomain -split '\.', 2)[1]
if ($Lab.domains.PSObject.Properties.Name -contains $parentDomain) {
    if ((Get-CimInstance Win32_Service -Filter "Name='adws'").StartMode -ne 'Auto') {
        Set-Service -Name adws -StartupType Automatic
        Set-Changed 'AD Web Services start automatically'
    }
    $parentIp = $Run.ips.($Lab.domains.$parentDomain.dc)
    if (-not (Get-DnsServerZone -Name $parentDomain -ErrorAction SilentlyContinue)) {
        Add-DnsServerConditionalForwarderZone -Name $parentDomain -MasterServers $parentIp
        Set-Changed "conditional forwarder $parentDomain -> $parentIp"
    }
}

Complete-Phase
