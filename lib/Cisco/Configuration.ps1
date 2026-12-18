#Requires -Version 5.1

function ConvertFrom-CiscoConfiguration {
    param([string]$Text)
    $start = [regex]::Match($Text, '(?m)^version[ \t]+\S[^\r\n]*\r?$')
    $ends = [regex]::Matches($Text, '(?m)^end[ \t]*\r?$')
    if (-not $start.Success -or $ends.Count -eq 0 -or $ends[$ends.Count - 1].Index -lt $start.Index) {
        throw 'Cannot identify a complete IOS configuration body. Inspect running/startup configuration manually; nothing will be saved.'
    }
    $end = $ends[$ends.Count - 1]
    $body = $Text.Substring($start.Index, $end.Index + $end.Length - $start.Index)
    return (($body -split '\r?\n' | Where-Object { $_ -notmatch '^\s*$' } |
        ForEach-Object { $_.TrimEnd() }) -join "`n")
}

function Get-CiscoConfigurationPlan {
    param($Pipe)
    $running = ConvertFrom-CiscoConfiguration (Invoke-CiscoCommand $Pipe 'show running-config')
    $startup = ConvertFrom-CiscoConfiguration (Invoke-CiscoCommand $Pipe 'show startup-config')
    $pending = $running -cne $startup
    if ($pending -and -not $AllowSavePendingChanges) {
        throw 'Running and startup configurations differ before setup. Saving would also commit unrelated pending changes. Review them manually; use -AllowSavePendingChanges only to approve that save.'
    }
    $needsChange = $running -notmatch '(?m)^hostname CSR1$' -or
        $running -match '(?m)^no ip routing$'
    foreach ($link in $script:Links) {
        $section = [regex]::Match($running,
            '(?ms)^interface ' + [regex]::Escape($link.Interface) + '[ \t]*\n(?<body>.*?)(?=^\S|\z)')
        if (-not $section.Success) { throw "Cannot inspect '$($link.Interface)' in the full running configuration." }
        $body = $section.Groups['body'].Value
        if ($body -match '(?m)^[ \t]+(?:ip )?vrf forwarding\b') {
            throw "Existing VRF binding on '$($link.Interface)' requires manual review; the lab script will not replace it."
        }
        $addresses = [regex]::Matches($body, '(?m)^[ \t]+ip address (?<value>[^\n]+)')
        if ($addresses.Count -gt 1) { throw "Multiple/secondary IPv4 addresses exist on '$($link.Interface)'; inspect them manually before setup." }
        $expected = $link.IP + ' ' + $link.Mask
        $current = $(if ($addresses.Count -eq 1) { $addresses[0].Groups['value'].Value.Trim() } else { '' })
        if ($current -and $current -notmatch '^dhcp(?:\s|$)' -and $current -ne $expected -and -not $AllowAddressChanges) {
            throw "Existing static IPv4 on '$($link.Interface)' is '$current', not '$expected'. Inspect it first; replacement requires -AllowAddressChanges."
        }
        if ($current -ne $expected -or $body -match '(?m)^[ \t]+shutdown[ \t]*$') { $needsChange = $true }
    }
    [pscustomobject]@{ NeedsChange = [bool]($needsChange -or $pending); PendingChanges = $pending }
}

function Set-CiscoRouting {
    param($Pipe)
    $commands = @('configure terminal', 'hostname CSR1', 'ip routing')
    foreach ($link in $script:Links) {
        $commands += @(
            ('interface ' + $link.Interface)
            ('ip address ' + $link.IP + ' ' + $link.Mask)
            'no shutdown'
            'exit'
        )
    }
    $commands += 'end'
    foreach ($command in $commands) { Invoke-CiscoCommand $Pipe $command | Out-Null }
    Invoke-CiscoCommand $Pipe 'copy running-config startup-config' -Save | Out-Null
    Assert-CiscoState $Pipe
}

function Invoke-CiscoSerialPhase {
    $vm = Get-LS07VMByName CSR1
    Assert-CiscoVM $vm
    if ($vm.State -ne 'Running') { throw 'CSR1 must be Running; start it and wait for IOS to boot.' }
    if ((Get-VMComPort -VM $vm -Number 1).Path -ine $script:PipePath) {
        throw 'CSR1 COM1 does not match this pipe. Run Host with the same -PipeName while CSR1 is Off.'
    }
    $pipe = [IO.Pipes.NamedPipeClientStream]::new(
        '.', $PipeName, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pipe.Connect(10000)
        Enter-CiscoConsole $pipe
        Assert-CiscoInterfaceMapping $pipe $vm
        if ($Phase -eq 'Configure') {
            $plan = Get-CiscoConfigurationPlan $pipe
            if (-not $plan.NeedsChange) {
                Assert-CiscoState $pipe
                Write-Host 'CSR1 already complies and running/startup configurations agree. No save, reconfiguration or checkpoint was needed.'
                return
            }
            Assert-LS07CheckpointSpace $vm
            if ($CheckOnly) {
                Write-Host 'Cisco configuration preflight passed. Changes would be needed; no checkpoint, configuration change or save was made.'
                return
            }
            if (-not $script:CiscoContext.ShouldContinue(
                    'Create a pre-change checkpoint, set the CSR1 lab hostname/IPv4 routing/interfaces, and save ALL running configuration to startup? Approved address/pending-change overrides apply. Save your work first.',
                    'Confirm Cisco configuration')) {
                throw 'Cisco configuration cancelled.'
            }
            New-LS07SafetyCheckpoint -VM $vm -Reason Cisco | Out-Null
            Assert-CiscoInterfaceMapping $pipe $vm
            Get-CiscoConfigurationPlan $pipe | Out-Null
            Set-CiscoRouting $pipe
        }
        else {
            Assert-CiscoState $pipe
            if ($CheckOnly) {
                Write-Host 'Cisco verification preflight passed. No pings, CSV report or cleanup were performed.'
                return
            }
            Invoke-CiscoPeerTests $pipe | Out-Null
            if ($CleanupArchive -and (Test-Path -LiteralPath 'C:\Temp\csr1.zip')) {
                Remove-Item -LiteralPath 'C:\Temp\csr1.zip'
                Write-Host 'Removed only the verified lab cache C:\Temp\csr1.zip.'
            }
        }
    }
    finally { $pipe.Dispose() }
}
