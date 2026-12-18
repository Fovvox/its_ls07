#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Cisco
. (Join-Path $PSScriptRoot 'Support.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'fixtures/CiscoIOS.cs')

$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'router verification records a failed ping and preserves cache on failure' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $server.Hostname = 'CSR1'
        $server.DropPeer = '172.16.0.210'
        $script:Phase = 'Verify'
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        $script:CleanupArchive = $true
        function Get-LS07VMByName { [pscustomobject]@{ Name = 'CSR1'; State = 'Running' } }
        function Assert-CiscoVM {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function Out-Host {}
        Set-Content -LiteralPath 'C:\Temp\csr1.zip' -Value 'preserve cache'
        try {
            Assert-Throws { Invoke-CiscoSerialPhase } '*1 router ping tests failed*'
            Assert-True (Test-Path -LiteralPath 'C:\Temp\csr1.zip') 'Cache removed after failed tests'
            $report = Get-ChildItem 'C:\Temp' -Filter 'LS07-CSR1-Pruefprotokoll-*.csv' | Sort-Object Name | Select-Object -Last 1
            $rows = @(Import-Csv -LiteralPath $report.FullName)
            Assert-True ($rows.Count -eq 4) 'Not all four tests were recorded'
            Assert-True (@($rows | Where-Object { $_.Target -eq '172.16.0.210' -and $_.Success -eq 'False' }).Count -eq 1) 'Failed target missing from saved report'
        }
        finally { $server.Dispose() }
    }

    Test-Case 'successful router checks clean only CSR1 ZIP when explicitly requested' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $server.Hostname = 'CSR1'
        $script:Phase = 'Verify'
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        $script:CleanupArchive = $true
        function Get-LS07VMByName { [pscustomobject]@{ Name = 'CSR1'; State = 'Running' } }
        function Assert-CiscoVM {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function Out-Host {}
        Set-Content -LiteralPath 'C:\Temp\unrelated.zip' -Value 'preserve unrelated data'
        try {
            Invoke-CiscoSerialPhase
            Assert-True (-not (Test-Path -LiteralPath 'C:\Temp\csr1.zip')) 'Opt-in cache cleanup did not happen'
            Assert-True (Test-Path -LiteralPath 'C:\Temp\unrelated.zip') 'Unrelated archive was deleted'
            $report = Get-ChildItem 'C:\Temp' -Filter 'LS07-CSR1-Pruefprotokoll-*.csv' | Sort-Object Name | Select-Object -Last 1
            $rows = @(Import-Csv -LiteralPath $report.FullName)
            Assert-True ($rows.Count -eq 4 -and @($rows | Where-Object Success -NE 'True').Count -eq 0) 'Expected four successful router tests'
            $commands = $server.Commands.ToArray()
            foreach ($peer in @('192.168.0.100', '192.168.0.210')) {
                Assert-True ("ping $peer source 192.168.0.1 repeat 2 timeout 2" -in $commands) 'Wrong Berlin ping source/options'
            }
            foreach ($peer in @('172.16.0.100', '172.16.0.210')) {
                Assert-True ("ping $peer source 172.16.0.1 repeat 2 timeout 2" -in $commands) 'Wrong Munich ping source/options'
            }
        }
        finally { $server.Dispose() }
    }

    Test-Case 'already configured CSR1 repeats do not save, checkpoint or enter config mode' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $server.Hostname = 'CSR1'
        $script:Phase = 'Configure'
        $script:CheckOnly = $false
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        function Get-LS07VMByName { Get-TestCiscoVM }
        function Assert-CiscoVM {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function New-LS07SafetyCheckpoint { throw 'Compliant repeat must not checkpoint' }
        try {
            Invoke-CiscoSerialPhase
            $commands = $server.Commands.ToArray()
            Assert-True ('configure terminal' -notin $commands -and 'copy running-config startup-config' -notin $commands) 'Compliant repeat wrote configuration'
        }
        finally { $server.Dispose() }
    }

    Test-Case 'Cisco Configure CheckOnly inspects but never saves or checkpoints' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $script:Phase = 'Configure'
        $script:CheckOnly = $true
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        function Get-LS07VMByName { Get-TestCiscoVM }
        function Assert-CiscoVM {}
        function Assert-LS07CheckpointSpace {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function New-LS07SafetyCheckpoint { throw 'CheckOnly must not checkpoint' }
        try {
            Invoke-CiscoSerialPhase
            Assert-True ('show running-config' -in $server.Commands.ToArray()) 'CheckOnly did not inspect live configuration'
            Assert-True ('configure terminal' -notin $server.Commands.ToArray() -and -not $server.Saved) 'CheckOnly wrote configuration'
        }
        finally { $server.Dispose() }
    }

    Test-Case 'pending unrelated IOS changes block writes unless explicitly approved' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.PendingDifference = $true
            Enter-CiscoConsole $pipe
            $AllowSavePendingChanges = $false
            Assert-Throws { Get-CiscoConfigurationPlan $pipe } '*Running and startup configurations differ*'
            Assert-True (-not $server.Saved -and 'configure terminal' -notin $server.Commands.ToArray()) 'Pending-change preflight wrote settings'
            $AllowSavePendingChanges = $true
            $plan = Get-CiscoConfigurationPlan $pipe
            Assert-True ($plan.PendingChanges -and $plan.NeedsChange) 'Explicitly approved pending changes were not identified'
        }
    }

    Test-Case 'custom static router addressing requires approval but DHCP does not' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.FirstAddress = '10.1.1.1 255.255.255.0'
            Enter-CiscoConsole $pipe
            $AllowAddressChanges = $false
            Assert-Throws { Get-CiscoConfigurationPlan $pipe } '*Existing static IPv4*'
            $AllowAddressChanges = $true
            $plan = Get-CiscoConfigurationPlan $pipe
            Assert-True $plan.NeedsChange 'Explicit address approval did not allow a plan'
            $AllowAddressChanges = $false
            $server.FirstAddress = 'dhcp client-id GigabitEthernet1'
            $plan = Get-CiscoConfigurationPlan $pipe
            Assert-True $plan.NeedsChange 'Initial DHCP configuration incorrectly blocked'
        }
    }

    Test-Case 'secondary router addresses require manual review even with approval' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.FirstAddress = "192.168.0.1 255.255.255.0`r`n ip address 10.1.1.1 255.0.0.0 secondary"
            $AllowAddressChanges = $true
            Enter-CiscoConsole $pipe
            Assert-Throws { Get-CiscoConfigurationPlan $pipe } '*Multiple/secondary*'
        }
    }

    Test-Case 'Cisco backup failure blocks the first configuration command' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $script:Phase = 'Configure'
        $script:CheckOnly = $false
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        function Get-LS07VMByName { Get-TestCiscoVM }
        function Assert-CiscoVM {}
        function Assert-LS07CheckpointSpace {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function New-LS07SafetyCheckpoint { throw 'Simulated Cisco backup failure' }
        $previous = $script:CiscoContext
        $script:CiscoContext = [pscustomobject]@{}
        $script:CiscoContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try {
            Assert-Throws { Invoke-CiscoSerialPhase } '*Simulated Cisco backup failure*'
            Assert-True ('configure terminal' -notin $server.Commands.ToArray() -and -not $server.Saved) 'Backup failure did not block writes'
        }
        finally { $script:CiscoContext = $previous; $server.Dispose() }
    }

    Test-Case 'needed Cisco changes have a checkpoint before commands and save' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $script:Phase = 'Configure'
        $script:CheckOnly = $false
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        $script:ActiveFixture = $server
        $script:BackupCreated = $false
        function Get-LS07VMByName { Get-TestCiscoVM }
        function Assert-CiscoVM {}
        function Assert-LS07CheckpointSpace {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function New-LS07SafetyCheckpoint {
            Assert-True ('configure terminal' -notin $script:ActiveFixture.Commands.ToArray()) 'Configuration began before checkpoint'
            $script:BackupCreated = $true
            'fixture checkpoint'
        }
        $previous = $script:CiscoContext
        $script:CiscoContext = [pscustomobject]@{}
        $script:CiscoContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try {
            Invoke-CiscoSerialPhase
            Assert-True ($script:BackupCreated -and $server.Saved) 'Required backup/save sequence missing'
        }
        finally { $script:CiscoContext = $previous; $server.Dispose() }
    }

    Test-Case 'Cisco Verify CheckOnly never pings, writes reports or deletes cache' {
        $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
        $server.Hostname = 'CSR1'
        $script:Phase = 'Verify'
        $script:CheckOnly = $true
        $script:CleanupArchive = $true
        $script:PipeName = $server.Name
        $script:PipePath = '\\.\pipe\' + $server.Name
        function Get-LS07VMByName { Get-TestCiscoVM }
        function Assert-CiscoVM {}
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function Get-VMNetworkAdapter { Get-TestAdapters }
        function Invoke-CiscoPeerTests { throw 'CheckOnly must not run pings/write reports' }
        Set-Content 'C:\Temp\csr1.zip' 'preserve in CheckOnly'
        try {
            Invoke-CiscoSerialPhase
            Assert-True (Test-Path 'C:\Temp\csr1.zip') 'CheckOnly removed cache'
            Assert-True (@($server.Commands.ToArray() | Where-Object { $_ -like 'ping *' }).Count -eq 0) 'CheckOnly ran pings'
        }
        finally { $server.Dispose() }
    }

    Test-Case 'connected routes alone cannot conceal disabled IPv4 routing' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.Hostname = 'CSR1'
            $server.RoutingDisabled = $true
            Enter-CiscoConsole $pipe
            Assert-Throws { Assert-CiscoState $pipe } '*IPv4 routing is disabled*'
        }
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
