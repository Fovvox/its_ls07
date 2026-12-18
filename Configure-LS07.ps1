#Requires -Version 5.1
<#
.SYNOPSIS
Single entry point for the LS07 Windows and Cisco lab.
.DESCRIPTION
Copy this whole folder, including lib/, to the Windows VDI. Use Windows
PowerShell 5.1, non-elevated for Windows User and Administrator for other phases.

Windows phases: User, Host, Guests, Verify, Finalize.
Cisco phases: Host, Configure, Verify. Complete the one-time serial-console
bootstrap in README-LS07.md before Cisco Configure/Verify.

-WhatIf is a generic preview without host access. -CheckOnly is live preflight
without setup writes; running guests/serial access may be required.
Pre-change checkpoints and all existing address/disk/COM/cleanup guards remain.
VDI-Ethernet is never changed. No automatic rollback is performed on failure.

Windows-only options: RouterVMName, InitializeLabDisk, RouterTestsPassed,
RemoveInitialCheckpoints, CleanupArchives, ServerCredential, WorkstationCredential.
Cisco-only options: PipeName, CleanupArchive, AllowSavePendingChanges.
AllowAddressChanges applies to Windows Guests or Cisco Configure only.
Credentials are prompted when needed; passwords are never embedded.
.EXAMPLE
.\Configure-LS07.ps1 -Target Windows -Phase Host -CheckOnly
.EXAMPLE
.\Configure-LS07.ps1 -Target Windows -Phase Guests
.EXAMPLE
.\Configure-LS07.ps1 -Target Cisco -Phase Configure -CheckOnly
.EXAMPLE
.\Configure-LS07.ps1 -Target Cisco -Phase Verify
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Windows', 'Cisco')]
    [string]$Target,
    [ValidateSet('User', 'Host', 'Guests', 'Configure', 'Verify', 'Finalize')]
    [string]$Phase = 'Host',
    [string]$RouterVMName,
    [switch]$InitializeLabDisk,
    [switch]$RouterTestsPassed,
    [switch]$RemoveInitialCheckpoints,
    [switch]$CleanupArchives,
    [switch]$CleanupArchive,
    [switch]$CheckOnly,
    [switch]$AllowAddressChanges,
    [switch]$AllowSavePendingChanges,
    [ValidatePattern('^[A-Za-z0-9_.-]{1,64}$')]
    [string]$PipeName = 'serial_csr1',
    [PSCredential]$ShareCredential,
    [PSCredential]$ServerCredential,
    [PSCredential]$WorkstationCredential
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:CommandContext = $PSCmdlet
$script:CiscoContext = $PSCmdlet

$commonFiles = @(
    'lib/Settings.ps1'
    'lib/Common/Invocation.ps1'
    'lib/Common/HyperV.ps1'
    'lib/Common/Safety.ps1'
    'lib/Common/Templates.ps1'
)
$targetFiles = @{
    Windows = @(
        'lib/Windows/User.ps1'
        'lib/Windows/Storage.ps1'
        'lib/Windows/Host.ps1'
        'lib/Windows/GuestConfiguration.ps1'
        'lib/Windows/Guests.ps1'
        'lib/Windows/Verification.ps1'
        'lib/Windows/Finalization.ps1'
    )
    Cisco = @(
        'lib/Cisco/Host.ps1'
        'lib/Cisco/Console.ps1'
        'lib/Cisco/Configuration.ps1'
        'lib/Cisco/Verification.ps1'
    )
}
foreach ($file in $commonFiles + $targetFiles[$Target]) {
    . (Join-Path $PSScriptRoot $file)
}
Initialize-LS07Settings -Target $Target -PipeName $PipeName

# Dot-sourcing exposes definitions to the local tests without launching setup.
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-LS07Command -Target $Target -Phase $Phase -Arguments $PSBoundParameters
}
