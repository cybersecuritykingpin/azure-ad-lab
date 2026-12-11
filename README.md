# azure-ad-lab

An on-demand Active Directory lab in Azure for testing directory administration and Group Policy. It runs on Spot VMs and can be deallocated between sessions.

| VM | what | size | public IP |
|---|---|---|---|
| `dc01` | WS2025 DC, new forest `lab.example.test` at the 2025 level, PDC emulator, 10.0.0.4. It also carries RSAT, GPMC, the Visual C++ runtime, Node 22, PowerShell 7 + 5.1 and Git for running lab tools. | D2as_v5 Spot | yes, RDP from your IP only |
| `arm01` | Win11 Arm64 member, only with `-Arm`. It answers the workerd-on-Arm question. It needs 2 more Spot vCPUs than the default quota of 3. | D2ps_v6 Spot | no |

The default deployment uses one DC to keep Spot vCPU usage low.

There's no Bastion, no LDAPS and no AD CS. The lab has the Recycle Bin and Directory Service Changes auditing turned on, and every VM shuts down automatically at 19:00 Arizona time.

## First time

```sh
./setup.sh          # az login, pick subscription, passwords into Keychain
pwsh ./build.ps1    # ~30 min: deploy, promote forest, install tools, seed, verify
```

`build.ps1` is safe to run again. Every step checks its state first, so you can re-run it after a failure or to re-converge. Use `-SkipSeed` to skip seeding, or `-Arm` to add `arm01`.

## Daily use

```sh
RG=rg-adlab

# up: start everything, re-point the RDP rule at your current IP
az vm start --ids $(az vm list -g $RG --query "[].id" -o tsv)
az network nsg rule update -g $RG --nsg-name nsg-lab -n allow-rdp-myip \
  --source-address-prefixes "$(curl -s https://api.ipify.org)/32" -o none
az network public-ip show -g $RG -n pip-dc01 --query ipAddress -o tsv

# down: deallocate (compute cost goes to $0, disks stay)
az vm deallocate --ids $(az vm list -g $RG --query "[].id" -o tsv) --no-wait

# status
az vm list -d -g $RG --query "[].{vm:name, power:powerState}" -o table

# re-converge / re-seed (idempotent)
pwsh ./build.ps1
```

**RDP:** connect to the dc01 IP as `LAB\labadmin`, `LAB\lab.da` or `LAB\lab.delegated`. Get the passwords with `security find-generic-password -a adlab -s adlab-admin -w` (or `-s adlab-user`). Seeding grants `lab.delegated` RDP and logon rights on DCs, through Remote Desktop Users in the Default Domain Controllers Policy. A real domain wouldn't allow that, but this is a lab.

**Spot eviction:** if Azure needs the capacity back, it deallocates a VM and keeps the disk. Run the "up" commands again. If Spot capacity for D2as_v5 dries up in eastus2, resize with `az vm resize -g $RG -n dc01 --size Standard_D2as_v6` or similar.

## Delete it for good

```sh
az group delete -n rg-adlab --yes --no-wait
```

The Keychain entries stay. Remove them with `security delete-generic-password -a adlab -s adlab-admin` and `-s adlab-user`.

## Cost (eastus2, Oct 2026)

| state | cost |
|---|---|
| running | about $0.035/hr Spot |
| deallocated | about $6/mo: one 32 GB StandardSSD disk + one Standard public IP |
| deleted | $0 |

## Seed data (`guest/seed.ps1`)

- `OU=Lab` with the child OUs Sales, IT, Disabled, Bulk, Groups and Computers.
- 50 users, `user01`–`user50`. Users 41–45 are disabled. Users 46–50 are stale: they have never logged on, and their `accountExpires` is set 200 days back. `lastLogonTimestamp` belongs to SAM and can't be written, so it can't be backdated.
- `GG-Bulk` with 1,600 members, to test range retrieval.
- Nested groups: `GG-Sales-All` ⊃ `GG-Sales-East` and `GG-Sales-West`, and `GG-IT-All` ⊃ `GG-IT-Admins`.
- `lab.da` (Domain Admins) and `lab.delegated` (full control on `OU=Lab` only, plus edit rights on the GPO).
- `LAB-WKS01` with Windows LAPS `msLAPS-Password` set, a confidential attribute for testing sealed reads.
- The GPO `Lab Baseline` with one registry policy setting (Personalization › NoLockScreen = 1), linked to `OU=Lab`.

## Checks (`guest/verify.ps1`)

`build.ps1` ends by running the directory and tooling checks on dc01 as `lab.da`, which runs the full set of checks. It then runs the AD and GPO read checks again as `lab.delegated`.

## workerd on Windows on Arm64

workerd publishes no `windows-arm64` npm package. Its only Windows build is `@cloudflare/workerd-windows-64`. `pwsh ./build.ps1 -Arm` forces the x64 build onto `arm01` and runs it under emulation.

**Result:** not checked yet.

## Layout

```
infra/main.bicep        VNet, NSG, VMs (Spot), auto-shutdown
guest/*.ps1             run inside the VMs through az vm run-command
build.ps1               runs the guest scripts in order
setup.sh                one-time manual steps (generated with /wizard)
```

## License

[MIT](LICENSE)
