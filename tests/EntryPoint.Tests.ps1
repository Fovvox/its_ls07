#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Windows
. (Join-Path $PSScriptRoot 'Support.ps1')
$script:Passed = 0

Test-Case 'the public command requires a target and preserves the Host default' {
    $command = Get-Command $ScriptPath
    $attribute = $command.Parameters['Target'].Attributes | Where-Object {
        $_ -is [System.Management.Automation.ParameterAttribute]
    }
    Assert-True $attribute.Mandatory 'Target is not mandatory'
    $windows = & $ScriptPath -Target Windows -WhatIf 6>&1 | Out-String
    $cisco = & $ScriptPath -Target Cisco -WhatIf 6>&1 | Out-String
    Assert-True ($windows -like "*LS07 phase 'Host'*") 'Wrong Windows default phase'
    Assert-True ($cisco -like "*Cisco phase 'Host'*") 'Wrong Cisco default phase'
}

Test-Case 'wrong target phases and foreign options fail before host access' {
    Assert-Throws { & $ScriptPath -Target Cisco -Phase Guests -WhatIf } '*not supported*Cisco*'
    Assert-Throws { & $ScriptPath -Target Windows -Phase Configure -WhatIf } '*not supported*Windows*'
    Assert-Throws { & $ScriptPath -Target Windows -PipeName serial_csr1 -WhatIf } '*PipeName*not supported*Windows*'
    Assert-Throws { & $ScriptPath -Target Cisco -CleanupArchives -WhatIf } '*CleanupArchives*not supported*Cisco*'
    Assert-Throws { & $ScriptPath -Target Windows -AllowAddressChanges -Phase Verify -WhatIf } '*only valid*Guests*'
    Assert-Throws { & $ScriptPath -Target Cisco -AllowSavePendingChanges -Phase Host -WhatIf } '*only valid*Configure*'
}

Test-Case 'all documented phases preview without importing or requesting credentials' {
    function Import-Module { throw 'Preview imported a Windows module' }
    function Get-Credential { throw 'Preview requested credentials' }
    function New-Item { throw 'Preview wrote to the filesystem' }
    foreach ($target in @('Windows', 'Cisco')) {
        $phases = $(if ($target -eq 'Windows') { @('User', 'Host', 'Guests', 'Verify', 'Finalize') } else { @('Host', 'Configure', 'Verify') })
        foreach ($phase in $phases) { & $ScriptPath -Target $target -Phase $phase -WhatIf | Out-Null }
    }
}

Test-Case 'loading works outside the project and does not leak caller settings' {
    $definitions = $script:Definitions
    $functionsBefore = @(Get-Command -CommandType Function | Select-Object -ExpandProperty Name)
    Push-Location ([IO.Path]::GetTempPath())
    try {
        & $ScriptPath -Target Windows -Phase Host -WhatIf | Out-Null
        & $ScriptPath -Target Cisco -Phase Host -WhatIf | Out-Null
    }
    finally { Pop-Location }
    Assert-True ([object]::ReferenceEquals($definitions, $script:Definitions)) 'Target settings leaked into caller state'
    $functionsAfter = @(Get-Command -CommandType Function | Select-Object -ExpandProperty Name)
    Assert-True (@(Compare-Object $functionsBefore $functionsAfter).Count -eq 0) 'Internal functions leaked out of the script invocation'
}

Test-Case 'Windows CheckOnly dispatches preflight without locks or setup' {
    $CheckOnly = $true
    $script:Preflights = 0
    function Assert-LS07Environment {}
    function Import-Module {}
    function Assert-LabHostPlan { $script:Preflights++ }
    function Invoke-HostSetup { throw 'CheckOnly performed host setup' }
    function Invoke-LS07Exclusive { throw 'CheckOnly acquired the setup lock' }
    Invoke-LS07Command Windows Host @{}
    Assert-True ($script:Preflights -eq 1) 'Wrong preflight dispatch'
}

Test-Case 'Cisco dispatch keeps Host preflight distinct from serial checks' {
    $script:Calls = @()
    function Assert-CiscoHostPlan { $script:Calls += 'preflight' }
    function Invoke-CiscoHostSetup { $script:Calls += 'host' }
    function Invoke-CiscoSerialPhase { $script:Calls += "serial:$Phase" }
    Invoke-LS07Phase Cisco Host -InspectOnly
    Invoke-LS07Phase Cisco Host
    Invoke-LS07Phase Cisco Configure
    Invoke-LS07Phase Cisco Verify -InspectOnly
    Assert-True (($script:Calls -join ',') -eq 'preflight,host,serial:Configure,serial:Verify') 'Wrong Cisco handler selected'
}

Test-Case 'the original confirmation context can decline before the lock or setup' {
    function Assert-LS07Environment {}
    function Import-Module {}
    function Invoke-LS07Exclusive { throw 'Declined confirmation reached setup' }
    $previous = $script:CommandContext
    $script:CommandContext = [pscustomobject]@{}
    $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { $false }
    try { Invoke-LS07Command Windows Host @{} }
    finally { $script:CommandContext = $previous }
}

Test-Case 'approved invocation uses the lock and only the selected handler' {
    function Assert-LS07Environment {}
    function Import-Module {}
    $script:Locked = $false
    $script:Ran = $false
    function Invoke-LS07Exclusive { param($Action) $script:Locked = $true; & $Action }
    function Invoke-HostSetup { Assert-True $script:Locked 'Setup bypassed the lock'; $script:Ran = $true }
    function Invoke-CiscoHostSetup { throw 'Windows invocation ran Cisco setup' }
    $previous = $script:CommandContext
    $script:CommandContext = [pscustomobject]@{}
    $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { $true }
    try {
        Invoke-LS07Command Windows Host @{}
        Assert-True $script:Ran 'Approved host handler was not run'
    }
    finally { $script:CommandContext = $previous }
}

Test-Case 'Linux live execution fails explicitly even when CheckOnly is requested' {
    Assert-Throws { & $ScriptPath -Target Windows -Phase Host -CheckOnly } '*Windows VDI*not Linux*'
    Assert-Throws { & $ScriptPath -Target Cisco -Phase Verify -CheckOnly } '*Windows VDI*not Linux*'
}

Test-Case 'phase-limited options remain distinct for Windows and Cisco' {
    Assert-LS07Arguments Windows Finalize @{ CleanupArchives = $true; RemoveInitialCheckpoints = $true }
    Assert-LS07Arguments Cisco Verify @{ CleanupArchive = $true }
    Assert-LS07Arguments Windows Guests @{ AllowAddressChanges = $true }
    Assert-LS07Arguments Cisco Configure @{ AllowAddressChanges = $true; AllowSavePendingChanges = $true }
    Assert-Throws { Assert-LS07Arguments Windows Verify @{ CleanupArchives = $true } } '*only valid*Finalize*'
    Assert-Throws { Assert-LS07Arguments Cisco Configure @{ CleanupArchive = $true } } '*only valid*Verify*'
}

Write-Host "`n$script:Passed entry-point tests passed."
