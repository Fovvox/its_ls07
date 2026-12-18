# LS07: Windows and Cisco lab

One setup command, with separate implementation files:

```powershell
.\Configure-LS07.ps1 -Target Windows -Phase Host -CheckOnly
.\Configure-LS07.ps1 -Target Cisco -Phase Host -CheckOnly
```

**Run setup inside the Windows VDI, not on Linux or inside a lab guest.**
Use Windows PowerShell 5.1 (`powershell.exe`): normal PowerShell for Windows
`User`, Administrator for every other phase. Remmina/RDP is sufficient; SSH,
Tailscale and internet access from the lab are not required.

## Contents

- [Files and commands](#files-and-commands)
- [Safety on repeated runs](#safety-on-repeated-runs)
- [Target configuration](#target-configuration)
- [1. Prepare the user environment](#1-prepare-the-user-environment)
- [2. Prepare the Windows host](#2-prepare-the-windows-host)
- [3. Configure the Windows guests](#3-configure-the-windows-guests)
- [4. Prepare Cisco CSR1](#4-prepare-cisco-csr1)
- [5. Enable the serial console once](#5-enable-the-serial-console-once)
- [6. Apply Cisco routing](#6-apply-cisco-routing)
- [7. Verify the complete lab](#7-verify-the-complete-lab)
- [8. Create final checkpoints](#8-create-final-checkpoints)
- [9. Finish GUI and paperwork tasks](#9-finish-gui-and-paperwork-tasks)
- [Troubleshooting](#troubleshooting)
- [Local tests](#local-tests)

## Files and commands

Copy the **whole project folder, including `lib/`**, to the VDI, for example
`C:\Temp\LS07`. Do not copy only the entry script. `tests/` is needed for local
development checks, not for provisioning the VDI.

| File/folder | Responsibility |
|---|---|
| [Configure-LS07.ps1](./Configure-LS07.ps1) | Only setup entry point: parameters, explicit loading, dispatch |
| [lib/Settings.ps1](./lib/Settings.ps1) | Existing paths, Windows VM definitions, Cisco LAN definitions |
| [lib/Common/](./lib/Common/) | Invocation checks, VM lookup, safety checkpoints, locking, templates |
| [lib/Windows/](./lib/Windows/) | User, storage, host, VMBus guests, verification, finalization |
| [lib/Cisco/](./lib/Cisco/) | Hyper-V host, serial console, IOS configuration, verification |
| [tests/](./tests/) | Isolated regression suites and simulated IOS console |

Internal files define helpers; **do not run them directly**. The former
standalone Cisco script and root common file have been replaced by this layout.
The entry point loads only the selected target's helpers, using its own folder
rather than the current working directory.

| Target | Allowed phases |
|---|---|
| `Windows` | `User`, `Host`, `Guests`, `Verify`, `Finalize` |
| `Cisco` | `Host`, `Configure`, `Verify` |

`-Target` is required. `-Phase` defaults to `Host`. Existing option names remain:

- Both: `-CheckOnly`, `-WhatIf`, `-ShareCredential`; `-AllowAddressChanges` for
  Windows `Guests` or Cisco `Configure` only.
- Windows: `-InitializeLabDisk`, `-RouterVMName`, `-RouterTestsPassed`,
  `-RemoveInitialCheckpoints`, `-CleanupArchives`, server/workstation credentials.
- Cisco: `-PipeName` (default `serial_csr1`), `-AllowSavePendingChanges`,
  `-CleanupArchive` (singular).

Wrong target/phase/option combinations fail before host access. For complete help:

```powershell
Get-Help .\Configure-LS07.ps1 -Full
```

Source instructions remain in the parent folder:
[main PDF](../LS07_Inbetriebnahme_V1.6.0_PS_2Router.pdf) and
[Cisco guide](../ITS11_LS7_Inbetriebnahme_Cisco_Router_Konfigurieren.pdf).

## Safety on repeated runs

**Never change `VDI-Ethernet`.** None of these helpers configures it.

| Protection | What to expect |
|---|---|
| `-WhatIf` | Generic plan only; no VDI inspection or credentials |
| `-CheckOnly` | Live preflight; no setup writes, VM starts/stops, checkpoints, reports, pings or cleanup |
| Existing work | Matching VMs/disks reused; incompatible hardware, switches, COM pipes and disk ownership refused |
| Compliant configuration | Windows guests and saved Cisco setups skipped instead of rewritten |
| Pre-change checkpoints | Required and verified before changing Windows guests or IOS; never automatically deleted |
| Address/save overrides | Different static addresses need `-AllowAddressChanges`; pending IOS changes need `-AllowSavePendingChanges` |
| Concurrent runs | Actual setup/verification uses the existing exclusive lock; do not edit those VMs concurrently |
| Failed runs | No automatic rollback; inspect the error/checkpoint and rerun preflight, not every step blindly |

Guest preflight needs Running VMs and may prompt for their credentials. Cisco
preflight needs the serial bootstrap; it changes only temporary console display
settings. Preflight success is **not** proof that ping tests passed.

Save important work before approval. Standard checkpoints preserve memory;
production checkpoints do not. A checkpoint on the VDI is not an off-host backup.
Space guards reserve at least 1 GiB plus VM RAM on the checkpoint drive, and
another 1 GiB on each virtual-disk drive; monitor growing AVHDX files afterwards.
Never delete unknown AVHDX files to free space.

Safety checkpoints are named `LS07-Before-Guests-*` or `LS07-Before-Cisco-*`.
Different static settings are deliberately refused unless reviewed/approved.
Pending IOS configuration can contain secrets: inspect it locally, not in chats
or commits. Do not disable school execution/security policies to run scripts.

## Target configuration

Prerequisites: working Hyper-V, a suitable NTFS `D:` lab volume, teacher-provided
credentials, and access to `\\v8s510q13\labor\Hyper-V Development`. Required ZIPs:
`WIN-SERVER-2019.zip`, `WIN-SERVER-2022.zip`, `WIN-10-EDU.zip`, `csr1.zip`.
The five VMs require **7500 MiB startup RAM**, plus the VDI operating system.

| VM/interface | Gen. | Static RAM | Private switch | IPv4 | Gateway |
|---|---|---|---|---|---|
| DC-Berlin | 1 | 1500 MiB | vSwitchBerlin | 192.168.0.100/24 | 192.168.0.1 |
| DC-Muenchen | 1 | 1500 MiB | vSwitchMuenchen | 172.16.0.100/16 | 172.16.0.1 |
| WKS-B | 1 | 1000 MiB | vSwitchBerlin | 192.168.0.210/24 | 192.168.0.1 |
| WKS-M | 1 | 1000 MiB | vSwitchMuenchen | 172.16.0.210/16 | 172.16.0.1 |
| CSR1 / GigabitEthernet1 | 1 | 2500 MiB total | vSwitchBerlin | 192.168.0.1/24 | none |
| CSR1 / GigabitEthernet2 | same VM | same VM | vSwitchMuenchen | 172.16.0.1/16 | none |

CSR1 has exactly **two** LAN NICs, following the diagram and actual Cisco
instructions despite the guide's inconsistent introductory reference to three.
No WAN, external switch, Default Switch, NAT, DHCP, AD DS or DNS setup is added.
Both router networks are directly connected: no extra static route is needed.
The Windows script can still verify an existing router selected by `-RouterVMName`.

## 1. Prepare the user environment

**Before starting:** confirm you are on the VDI desktop in normal PowerShell.
`L:` must be free or mapped to `\\v8s510q13\labor`; do not disconnect another
mapping. Have the lab-share credentials ready.

```powershell
Set-Location 'C:\Temp\LS07'
.\Configure-LS07.ps1 -Target Windows -Phase User -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase User
```

Expected: persistent `L:`, visible file extensions, desktop reconnect BAT if
absent. Existing BAT files are preserved. Reopen Explorer. Administrator phases
access the UNC share independently; they do not depend on Explorer's `L:`.

## 2. Prepare the Windows host

**Before starting:** save work and close other setup processes. Inspect disk
numbers, RAM, existing VM/disk paths and private switches against the table.
Check ZIP/share access; inventory preflight does not download/authenticate missing
templates. If existing checkpoint metadata needs changing, shut down that VM
normally first. Half-created incompatible VMs are not automatically rebuilt.

In **Administrator Windows PowerShell**:

```powershell
Set-Location 'C:\Temp\LS07'
Get-Disk | Format-Table Number,FriendlyName,PartitionStyle,IsBoot,IsSystem,Size
.\Configure-LS07.ps1 -Target Windows -Phase Host -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase Host
```

Only if `D:` is not prepared and you have identified the empty non-system lab
disk 1 (90-110 GiB), use these instead of the two Host commands:

```powershell
.\Configure-LS07.ps1 -Target Windows -Phase Host -InitializeLabDisk -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase Host -InitializeLabDisk
```

Initialization requires explicit confirmation, never formats existing partitions,
and moves a DVD from `D:` to `E:` only if `E:` is free.

Expected: lab folders, private switches, `D:\VMs` Hyper-V defaults and four
Generation 1 Windows VMs using preserved/extracted disks. Automatic checkpoints
are disabled; the checkpoint directory is
`C:\ProgramData\Microsoft\Windows\Hyper-V`.
New Windows VMs receive offline `Ausgangszustand` checkpoints; existing VMs do
not receive a false fresh baseline. A different existing volume label is preserved
with a warning; the PDF's intended label is `VM_Pool`.

## 3. Configure the Windows guests

**Before starting:** save guest work. Check hardware, static IP/default routes,
checkpoint space and domain membership. Domain-joined guests and unrelated
pending hostname changes are refused. Review conflicts before adding
`-AllowAddressChanges`; do not add it blindly.

Start only the lab guests explicitly if needed; CheckOnly itself never starts VMs:

```powershell
Get-VM -Name DC-Berlin,DC-Muenchen,WKS-B,WKS-M |
    Where-Object State -EQ Off | Start-VM
.\Configure-LS07.ps1 -Target Windows -Phase Guests -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase Guests
```

Enter the template's **Administrator** credentials for servers and **Admin** for
workstations, not the VDI password. VMBus/PowerShell Direct needs no working IP
connection. All guests are inspected before configuration; changed guests get
pre-change checkpoints, compliant ones are skipped.

Expected: lab names/IPs/gateways, IPv6 NIC binding disabled, Private profiles,
Domain/Private ping rules and Unlimited password age. Renamed guests restart
normally. Passwords, software and files are preserved; DNS is unchanged.
These relaxed settings are for the isolated school lab, not production.

## 4. Prepare Cisco CSR1

**Before starting:** check NTFS `D:`, ZIP access and available RAM. Existing CSR1
must have the expected disk, static RAM and two private NICs. Preserve an existing
COM1 pipe by using its matching `-PipeName` on **every** Cisco command.
If COM/checkpoint metadata needs changing, save IOS and make only CSR1 Off first.

```powershell
.\Configure-LS07.ps1 -Target Cisco -Phase Host -CheckOnly
.\Configure-LS07.ps1 -Target Cisco -Phase Host
```

Expected: `D:\VMs\CSR1\CSR1.vhd`, Gen1/2500 MiB, Berlin NIC first, Muenchen
second, and COM1 `\\.\pipe\serial_csr1`. CSR1 starts; nothing forces it off.

## 5. Enable the serial console once

**Before starting:** skip this step if serial access already works. Check COM1.
For an existing router, inspect pending running/startup changes, save/export
important work and take a manual checkpoint. The manual save commits **all**
running changes. The automatic backup in step 6 does not protect this bootstrap.
Arrange a routing interruption before reload.

1. Open CSR1 in Hyper-V VMConnect. Wait for IOS; press Enter for `Router>`.
   Answer `no` if the initial configuration dialog appears.
2. Type these individually in the **Cisco console**, not PowerShell:

   ```text
   enable
   configure terminal
   platform console serial
   end
   copy running-config startup-config
   ```

3. Press Enter at `Destination filename [startup-config]?`; require `[OK]`.
4. Enter `reload` and confirm. If an unexpected additional save prompt appears,
   review it rather than automatically agreeing.
5. Wait for IOS again. The display console may no longer be the active CLI.

For manual serial access, open PuTTY as Administrator: **Serial**,
`\\.\pipe\serial_csr1`, **115200** speed. Close PuTTY before scripted phases;
only one client can own the pipe. VMConnect may use the image's keyboard layout
and lack paste support; this small bootstrap is the manual part.

## 6. Apply Cisco routing

**Before starting:** ensure serial bootstrap/boot completed, close other pipe
clients, inspect existing addressing and pending saves, and check backup space.
VRFs/secondary addresses require manual review. Overrides do not bypass MAC
checks or the backup requirement.

```powershell
.\Configure-LS07.ps1 -Target Cisco -Phase Configure -CheckOnly
.\Configure-LS07.ps1 -Target Cisco -Phase Configure
```

Expected: NIC MACs verified against Hyper-V, CSR1 hostname, IPv4 routing,
`192.168.0.1 255.255.255.0` on GigabitEthernet1 and
`172.16.0.1 255.255.0.0` on GigabitEthernet2, both enabled with `no shutdown`.
Running configuration is saved to startup; `[OK]`, saved settings, up/up state
and connected routes are checked. No password, SSH or reload is added.
An already compliant saved setup skips reconfiguration/save/checkpoint creation.

## 7. Verify the complete lab

**Before starting:** all five VMs must be Running and finished booting. Close
other serial clients and finish configuration edits. Use fresh reports, not an
earlier CSV. CheckOnly is not a ping success or proof for `-RouterTestsPassed`.

```powershell
.\Configure-LS07.ps1 -Target Cisco -Phase Verify -CheckOnly
.\Configure-LS07.ps1 -Target Cisco -Phase Verify
```

Every router-origin test requires **100 percent, 2/2**:

| Source | Targets |
|---|---|
| 192.168.0.1 | 192.168.0.100, 192.168.0.210 |
| 172.16.0.1 | 172.16.0.100, 172.16.0.210 |

After Cisco Verify succeeds:

```powershell
.\Configure-LS07.ps1 -Target Windows -Phase Verify -RouterVMName CSR1 -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase Verify -RouterVMName CSR1 -RouterTestsPassed
```

Windows checks include addressing/security/hardware and the four PDF cross-site
workstation pings. Reports are timestamped CSVs in `C:\Temp`:
`LS07-CSR1-Pruefprotokoll-*` and `LS07-Pruefprotokoll-*`.
`-RouterTestsPassed` acknowledges your separate Cisco result; Windows does not
infer it from an old report. Without the flag those tests remain unverified.

## 8. Create final checkpoints

**Before starting:** both current reports must pass; verify saved IOS settings,
save guest work, check space and arrange a routing interruption. No VM may already
have `1-Nach Inbetriebnahme`. Decide optional cleanup before the first Finalize
run; it cannot be repeated merely to remove ZIPs.

```powershell
.\Configure-LS07.ps1 -Target Windows -Phase Finalize -RouterVMName CSR1 -RouterTestsPassed -CheckOnly
.\Configure-LS07.ps1 -Target Windows -Phase Finalize -RouterVMName CSR1 -RouterTestsPassed
```

Expected: Windows tests rerun, offline `1-Nach Inbetriebnahme` checkpoint for
each VM, then restart. At the router prompt:

1. Ensure its startup configuration was verified after your last IOS edit.
2. Prefer Hyper-V **Shut Down** for **CSR1 only**.
3. If the CSR image lacks guest shutdown, deliberately choose **Turn Off**
   for **CSR1 only**, after saving/verifying. This removes power and loses
   unsaved runtime state; the script never forces it automatically.
4. Wait for **Off**, then press Enter. **Never stop or restart the VDI itself.**

Existing final checkpoints are not overwritten. After an interrupted Finalize,
inspect partial progress/checkpoints manually before retrying.

**Optional cleanup:** add `-RemoveInitialCheckpoints -CleanupArchives` to the
first Finalize command only after reviewing the deletion scope. It removes the
Windows lab's named initial checkpoints and three known Windows ZIPs, never the
`LS07-Before-*` safety checkpoints or unrelated data.

After CSR1 boots again, reverify:

```powershell
.\Configure-LS07.ps1 -Target Cisco -Phase Verify
```

Optionally add `-CleanupArchive` to that last command: it removes only
`C:\Temp\csr1.zip`, and only after every Cisco test succeeds.

## 9. Finish GUI and paperwork tasks

**Before starting:** confirm you are changing the VDI desktop, not a guest, and
review the latest reports for unresolved failures.

- Pin Notepad++ and Hyper-V Manager; optionally choose a distinctive wallpaper.
- Use 1440x900 in VMConnect if the connection mode offers it.
- Complete and sign the PDF inspection sheet yourself.

## Troubleshooting

| Symptom | Check/action |
|---|---|
| Helper missing | Copy the whole folder with `lib/`; internal helpers are not separate launchers |
| `L:` missing when elevated | Expected session separation; setup uses the UNC share independently |
| Share/copy failure | Check credentials/ZIP names/network; preserve unrelated SMB mappings |
| Existing VM/switch/COM conflict | Inspect its settings; do not delete/rebuild it blindly |
| `.ls07-partial` remains | Review/remove only that abandoned copy, never a whole VM folder |
| Address conflict | Inspect first; approve with `-AllowAddressChanges` on the relevant configuration phase |
| Pending IOS changes | Deliberately save/discard locally, or explicitly approve `-AllowSavePendingChanges` |
| Checkpoint/space failure | Configuration is blocked; inspect support/space without deleting unknown AVHDX files |
| Pipe/prompt timeout | Check Running/boot, saved serial bootstrap, pipe name and closed PuTTY clients |
| IOS authentication prompt | Automatic console login is unsupported; resolve authorized access manually |
| MAC mismatch | Inspect NIC creation order/interface mapping; do not blindly swap live NICs |
| Local pings pass, cross-site fail | Check Windows gateways and CSR1's two connected routes; no extra static route needed |
| Existing final checkpoint | Inspect it; Finalize intentionally refuses replacing it |

## Local tests

Your Linux `pwsh` can run parser, mock and real named-pipe **fixture** tests.
It does not make live Hyper-V setup supported on Linux or change the VDI runtime.
No test dependencies or downloads are needed.

```bash
pwsh -NoLogo -NoProfile -File ./tests/Run-Tests.ps1
pwsh -NoLogo -NoProfile -File ./tests/Run-Tests.ps1 -Suite EntryPoint
```

The runner executes each group in a fresh process. Windows/Cisco regression cases
preserve the prior behaviour; entry-point tests cover routing, argument guards,
loading, confirmation and preflight boundaries. Tests refuse to replace real
Windows `C:`/`D:` drives and clean up only their own temporary fixture files.
Live success still requires both verification phases on the VDI.
