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

Built end to end with Isoloom 5.0.2 and Isothrum 6.2.1 on libvirt (KVM), and earlier on
VirtualBox, with no failed task. About 13 GB of memory (11.7 GB for the three machines, 1 GB for
the controller), and about 35 minutes the first time (the Windows box, about 7 GB, is downloaded
once before that): about 12 to boot the VMs one at a time, as Isoloom's Vagrantfile starts them,
then 23 for the controller and the provisioning. Booted at once, the three Windows VMs take under
3 minutes, and the lab is up 25 minutes after `vagrant up`. The longest chain is castelblack's:
IIS, SSMS, its restarts and the domain join, then MSSQL. Each machine logs its steps, timed, in
`C:\Windows\Temp\goad\provision.log`; `ansible/ansible.cfg` prints each task's time. Lab guide: the
[GOAD documentation](https://orange-cyberdefense.github.io/GOAD/).

## Licence

GPL-3.0, as GOAD ([LICENSE](LICENSE)). This lab is deliberately vulnerable: keep it isolated.
