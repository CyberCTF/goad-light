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

    # The configuration and schema partitions come from the parent DC. Their first pulls can fail
    # while this DC restarts after its promotion (no parent DC found yet, error 1908), and
    # replication in a site then waits for the next change. Without them this DNS server can't
    # create its domain's DNS partition or enlist in the forest's (the naming master is out of its
    # reach, error 9906): its zone stays Legacy and the forest's _msdcs zone never reaches it. So
    # pull them now; the DNS server sees to both partitions as it starts, so restart it if needed.
    $rootDse = [ADSI]'LDAP://RootDSE'
    $config = "$($rootDse.configurationNamingContext)"
    $forestRoot = ("$($rootDse.rootDomainNamingContext)" -replace '^DC=', '') -replace ',DC=', '.'
    Wait-Until "the configuration and schema partitions from $parentDomain" -Minutes 10 {
        foreach ($nc in "CN=Schema,$config", $config) {
            $null = Invoke-Native repadmin /syncall, $env:COMPUTERNAME, $nc, /e -Quiet
        }
        $true
    }
    $domainDp = "DomainDnsZones.$MyDomain"
    $forestDp = "ForestDnsZones.$forestRoot"
    $dnsReady = {
        $dp = @(Get-DnsServerDirectoryPartition | Where-Object { "$($_.Flags)" -notmatch 'Not-Enlisted' })
        ($dp.DirectoryPartitionName -contains $domainDp) -and ($dp.DirectoryPartitionName -contains $forestDp)
    }
    if (-not (& $dnsReady)) {
        Restart-Service -Name DNS -Force
        Wait-Until "DNS partitions $domainDp and $forestDp" -Minutes 5 $dnsReady
        Set-Changed "DNS server restarted: partitions $domainDp and $forestDp"
    }
    # The DNS server moves its domain's zone there as it creates the partition; in case it doesn't.
    if ((Get-DnsServerZone -Name $MyDomain).ReplicationScope -ne 'Domain') {
        Set-DnsServerPrimaryZone -Name $MyDomain -ReplicationScope Domain
        Set-Changed "zone $MyDomain stored in $domainDp"
    }
}

Complete-Phase
