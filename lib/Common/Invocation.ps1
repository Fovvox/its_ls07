#Requires -Version 5.1

function Assert-LS07Arguments {
    param([string]$Target, [string]$Phase, [hashtable]$Arguments)
    $phases = @{
        Windows = @('User', 'Host', 'Guests', 'Verify', 'Finalize')
        Cisco = @('Host', 'Configure', 'Verify')
    }
    if ($Phase -notin $phases[$Target]) {
        throw "Phase '$Phase' is not supported for target '$Target'. Valid phases: $($phases[$Target] -join ', ')."
    }
    $otherTargetOptions = @{
        Windows = @('PipeName', 'CleanupArchive', 'AllowSavePendingChanges')
        Cisco = @('RouterVMName', 'InitializeLabDisk', 'RouterTestsPassed',
            'RemoveInitialCheckpoints', 'CleanupArchives', 'ServerCredential', 'WorkstationCredential')
    }
    foreach ($name in $otherTargetOptions[$Target]) {
        if ($Arguments.ContainsKey($name)) { throw "Option '-$name' is not supported for target '$Target'." }
    }
    $optionPhases = @{
        InitializeLabDisk = 'Host'
        RemoveInitialCheckpoints = 'Finalize'
        CleanupArchives = 'Finalize'
        CleanupArchive = 'Verify'
        AllowSavePendingChanges = 'Configure'
        AllowAddressChanges = $(if ($Target -eq 'Windows') { 'Guests' } else { 'Configure' })
    }
    foreach ($name in $optionPhases.Keys) {
        if ($Arguments.ContainsKey($name) -and [bool]$Arguments[$name] -and $Phase -ne $optionPhases[$name]) {
            throw "Option '-$name' is only valid with -Target $Target -Phase $($optionPhases[$name])."
        }
    }
}

function Show-LS07Preview {
    param([string]$Target, [string]$Phase)
    if ($Target -eq 'Windows') {
        Write-Host "What if: LS07 phase '$Phase'; existing router and VDI-Ethernet will not be reconfigured."
        switch ($Phase) {
            User { Write-Host 'Map L: without replacing another mapping, show file extensions, create BAT only if absent.' }
            Host {
                Write-Host "Prepare $script:VMRoot, vSwitchBerlin/vSwitchMuenchen (Private), four Gen1 Windows VMs and initial checkpoints for new VMs only."
                if ($InitializeLabDisk) { Write-Host 'Disk 1 initialization requested: RAW/empty/non-system/size checks and an additional confirmation are mandatory.' }
                $script:Definitions | Format-Table Name, Memory, Switch, IP, Prefix, Gateway | Out-Host
            }
            Guests { Write-Host 'Prompt for guest credentials; set IPv4, private profile, IPv6 binding, ping rule, unlimited password age and hostname. Restart renamed guests normally.' }
            Verify { Write-Host 'Read guest and VM settings, run Windows ping tests, write CSV; router-origin tests require human confirmation.' }
            Finalize { Write-Host 'Require confirmed router tests and successful verification; create offline final checkpoints and restart lab VMs. Cleanup only with explicit switches.' }
        }
        return
    }
    Write-Host "What if: Cisco phase '$Phase'; never modify VDI-Ethernet or create an external switch."
    switch ($Phase) {
        Host { Write-Host "Copy csr1.zip only if needed; create/reuse CSR1 Gen1, 2500 MiB static, two private NICs, COM1 $script:PipePath; start the VM. Never overwrite another disk/VM." }
        Configure { Write-Host 'After manual serial bootstrap: verify NIC MAC mapping, configure CSR1 hostname, IPv4 routing and both LAN interfaces, save and verify startup configuration.' }
        Verify { Write-Host 'Verify MACs, running/startup settings, masks, up/up state and connected routes; require 2/2 replies for all four router-origin ping tests; write CSV.' }
    }
    if ($CleanupArchive) { Write-Host 'Delete only C:\Temp\csr1.zip, and only after every router test succeeds.' }
}

function Assert-LS07Environment {
    param([string]$Target, [string]$Phase)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'Run setup on the Windows VDI, not Linux. Local pwsh supports tests and -WhatIf only.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdministrator = ([Security.Principal.WindowsPrincipal]$identity).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($Target -eq 'Windows' -and $Phase -eq 'User') {
        if ($isAdministrator) { throw 'Run -Target Windows -Phase User in NON-elevated PowerShell so L: is visible in Explorer.' }
        return
    }
    if (-not $isAdministrator) { throw 'Open Windows PowerShell as Administrator for this phase.' }
    if ($PSVersionTable.PSEdition -ne 'Desktop') {
        throw 'Use Windows PowerShell 5.1 (powershell.exe), not PowerShell 7, for this Hyper-V setup.'
    }
}

function Invoke-LS07Phase {
    param([string]$Target, [string]$Phase, [switch]$InspectOnly)
    if ($Target -eq 'Cisco') {
        if ($Phase -eq 'Host') {
            if ($InspectOnly) { Assert-CiscoHostPlan }
            else { Invoke-CiscoHostSetup }
        }
        else { Invoke-CiscoSerialPhase }
        return
    }
    if ($InspectOnly) {
        switch ($Phase) {
            User { Invoke-UserSetup -InspectOnly }
            Host { Assert-LabHostPlan }
            Guests { Invoke-GuestSetup -InspectOnly }
            Verify { Assert-LabVerificationPlan }
            Finalize { Assert-LabFinalizationPlan }
        }
        return
    }
    switch ($Phase) {
        User { Invoke-UserSetup }
        Host { Invoke-HostSetup }
        Guests { Invoke-GuestSetup }
        Verify { Invoke-LabVerification }
        Finalize { Invoke-LabFinalization }
    }
}

function Invoke-LS07Command {
    param([string]$Target, [string]$Phase, [hashtable]$Arguments)
    Assert-LS07Arguments -Target $Target -Phase $Phase -Arguments $Arguments
    if ($WhatIfPreference) {
        Show-LS07Preview -Target $Target -Phase $Phase
        return
    }
    Assert-LS07Environment -Target $Target -Phase $Phase
    if ($Target -eq 'Cisco' -or $Phase -ne 'User') { Import-Module Hyper-V }
    if ($CheckOnly) {
        Invoke-LS07Phase -Target $Target -Phase $Phase -InspectOnly
        Write-Host 'CheckOnly finished without applying setup or cleanup. Recheck if the VM state changes.'
        return
    }
    $subject = $(if ($Target -eq 'Cisco') { 'CSR1 only' } else { "LS07 phase '$Phase' on VDI '$env:COMPUTERNAME'" })
    if (-not $script:CommandContext.ShouldProcess($subject, "Perform $Target phase '$Phase' (never change VDI-Ethernet)")) {
        return
    }
    Invoke-LS07Exclusive { Invoke-LS07Phase -Target $Target -Phase $Phase }
}
