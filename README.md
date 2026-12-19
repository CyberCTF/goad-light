# GOAD-Light (Game of Active Directory)

GOAD-Light by [Orange Cyberdefense](https://github.com/Orange-Cyberdefense/GOAD): one forest, two
domains, three Windows Server 2019 machines. This repository runs it with
[Isoloom](https://www.isoloom.com): [`isoloom.yml`](isoloom.yml) describes the machines, and a
controller builds the lab with [`ansible/main.yml`](ansible/main.yml): Ansible sends each machine
its PowerShell scripts ([`ansible/scripts`](ansible/scripts)) and GOAD's data
([`config.json`](ad/GOAD-Light/data/config.json)), runs them phase by phase and restarts the
machines where Windows needs it.

| Machine | Name | Domain |
| --- | --- | --- |
| dc01 | KINGSLANDING | sevenkingdoms.local |
| dc02 | WINTERFELL | north.sevenkingdoms.local |
| srv02 | CASTELBLACK | north.sevenkingdoms.local (IIS, MSSQL) |

## Run it

In the Cyber CTF launcher (2.3.0 or later), or by hand:

```bash
isoloom generate
cd .isoloom/vagrant && vagrant up
```

Built end to end with Isoloom 5.1.0 and Isothrum 6.2.1 on libvirt (KVM), and earlier (Isoloom
5.0.2) on VirtualBox, with no failed task. About 13 GB of memory (11.7 GB for the three machines,
1 GB for the controller). Once the Windows box (about 7 GB) is downloaded, the lab is up about 18
minutes after `vagrant up`: Isoloom boots the three Windows VMs at once (under 3 minutes), then the
controller, which starts provisioning 3 and a half minutes in. The longest chain is the domains':
kingslanding's forest, then winterfell's child domain (6 minutes, 4 of them the promotion itself),
castelblack's join and MSSQL's domain account, and a last restart of every machine (2 minutes).
Castelblack's installs (IIS, SSMS, MSSQL, installed before the join) run alongside. Each machine
logs its steps, timed, in `C:\Windows\Temp\goad\provision.log`; `ansible/ansible.cfg` prints each
task's time. Lab guide: the [GOAD documentation](https://orange-cyberdefense.github.io/GOAD/).

## Licence

GPL-3.0, as GOAD ([LICENSE](LICENSE)). This lab is deliberately vulnerable: keep it isolated.
