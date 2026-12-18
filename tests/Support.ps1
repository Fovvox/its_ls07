#Requires -Version 5.1

function New-TestSandbox {
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        throw 'These isolated fixture tests require Linux pwsh; they must not replace real Windows C:/D: drives.'
    }
    foreach ($name in @('C', 'D', 'LS07Source')) {
        if (Get-PSDrive | Where-Object Name -EQ $name) { throw "Test PSDrive '$name' already exists; use a fresh pwsh process." }
    }
    $script:Sandbox = Join-Path ([IO.Path]::GetTempPath()) ('ls07-tests-' + [guid]::NewGuid())
    New-Item -Path $script:Sandbox -ItemType Directory | Out-Null
    foreach ($name in @('C', 'D', 'LS07Source')) {
        $root = Join-Path $script:Sandbox $name
        New-Item -Path $root -ItemType Directory | Out-Null
        Microsoft.PowerShell.Management\New-PSDrive -Name $name -PSProvider FileSystem -Root $root -Scope Script | Out-Null
    }
    New-Item -Path 'C:\Temp', 'D:\VMs\DC-Berlin', 'D:\VMs\CSR1',
        'LS07Source:\Hyper-V Development' -ItemType Directory | Out-Null
}

function Remove-TestSandbox {
    foreach ($name in @('C', 'D', 'LS07Source')) {
        Microsoft.PowerShell.Management\Remove-PSDrive -Name $name -Scope Script
    }
    Remove-Item -LiteralPath $script:Sandbox -Recurse -Force
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern)
    $caught = $false
    try { & $Action }
    catch {
        $caught = $true
        if ($_.Exception.Message -notlike $Pattern) { throw }
    }
    if (-not $caught) { throw "Expected error matching: $Pattern" }
}

function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    & $Action
    $script:Passed++
    Write-Host "PASS: $Name"
}

function New-TestDisk {
    [pscustomobject]@{
        Number = 1; IsBoot = $false; IsSystem = $false; PartitionStyle = 'RAW'
        Size = 100GB; IsOffline = $false; IsReadOnly = $false; UniqueId = 'test-disk'
    }
}

function New-TestVM {
    param($Definition)
    [pscustomobject]@{
        Name = $Definition.Name; Generation = 1; MemoryStartup = $Definition.Memory
        DynamicMemoryEnabled = $false; State = 'Off'; Id = [guid]::NewGuid()
        MemoryAssigned = $Definition.Memory
        AutomaticCheckpointsEnabled = $false; SnapshotFileLocation = $script:SnapshotRoot
    }
}

function Join-TestPath {
    param([string]$Path, [string]$ChildPath)
    $joined = Microsoft.PowerShell.Management\Join-Path $Path $ChildPath
    if ($Path -match '^[CD]:') {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($joined)
    }
    return $joined
}

function New-TestInspection {
    param($Definition)
    [pscustomobject]@{
        DomainJoined = $false; CurrentName = $Definition.Name; PendingName = $Definition.Name
        StaticConflicts = @()
        Checks = [pscustomobject]@{
            Hostname = $true; IPv4 = $true; Gateway = $true; IPv6Disabled = $true
            PrivateNetwork = $true; PingFirewallRule = $true; UnlimitedPasswordAge = $true
        }
    }
}

function Get-TestAdapters {
    [pscustomobject]@{ Name = 'Berlin'; SwitchName = 'vSwitchBerlin'; MacAddress = '00155D010101' }
    [pscustomobject]@{ Name = 'Muenchen'; SwitchName = 'vSwitchMuenchen'; MacAddress = '00155D020202' }
}

function Get-TestCiscoVM {
    [pscustomobject]@{
        Name = 'CSR1'; State = 'Running'; Generation = 1; MemoryStartup = 2500MB
        MemoryAssigned = 2500MB; DynamicMemoryEnabled = $false
        AutomaticCheckpointsEnabled = $false; SnapshotFileLocation = $script:CiscoSnapshots
    }
}

function Use-CiscoFixture {
    param([scriptblock]$Action)
    $server = [CiscoIOSFixture]::new('ls07-cisco-' + [guid]::NewGuid().ToString('N'))
    $pipe = [IO.Pipes.NamedPipeClientStream]::new(
        '.', $server.Name, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pipe.Connect(3000)
        & $Action $pipe $server
    }
    finally { $pipe.Dispose(); $server.Dispose() }
}
