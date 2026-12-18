#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Windows
. (Join-Path $PSScriptRoot 'Support.ps1')


$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'only the empty, non-system 100 GiB disk is accepted' {
        foreach ($size in @(90GB, 100GB, 110GB)) {
            $disk = New-TestDisk
            $disk.Size = $size
            Assert-LabDiskCandidate $disk @()
        }
        $cases = @(
            @{ Number = 0 }, @{ IsBoot = $true }, @{ IsSystem = $true }
            @{ PartitionStyle = 'GPT' }, @{ Size = 89GB }, @{ Size = 111GB }
            @{ IsOffline = $true }, @{ IsReadOnly = $true }
        )
        foreach ($case in $cases) {
            $disk = New-TestDisk
            foreach ($key in $case.Keys) { $disk.$key = $case[$key] }
            Assert-Throws { Assert-LabDiskCandidate $disk @() } '*Refusing initialization*'
        }
        Assert-Throws { Assert-LabDiskCandidate (New-TestDisk) @([pscustomobject]@{ PartitionNumber = 1 }) } '*Refusing initialization*'
    }

    Test-Case 'an existing NTFS D: is preserved without formatting or relabeling' {
        function Get-Disk { New-TestDisk }
        function Get-Partition { [pscustomobject]@{ DiskNumber = 1; DriveLetter = 'D' } }
        function Get-CimInstance {
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3; FileSystem = 'NTFS'; VolumeName = 'ExistingData' }
        }
        function Initialize-Disk { throw 'Existing disk must never be initialized' }
        function Format-Volume { throw 'Existing volume must never be formatted' }
        function Set-Volume { throw 'Existing label must not be changed' }
        $WarningPreference = 'SilentlyContinue'
        Initialize-LabStorage
    }

    Test-Case 'non-NTFS or unrelated D: is refused without destructive operations' {
        function Get-Disk { New-TestDisk }
        function Get-Partition { [pscustomobject]@{ DiskNumber = 1; DriveLetter = 'F' } }
        function Get-CimInstance {
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3; FileSystem = 'NTFS'; VolumeName = 'ExistingData' }
        }
        function Initialize-Disk { throw 'Must never reach initialization' }
        Assert-Throws { Initialize-LabStorage } '*not the expected NTFS data volume*'
    }

    Test-Case 'RAW disk initialization is opt-in even when D: is empty' {
        function Get-Disk { New-TestDisk }
        function Get-Partition {}
        function Get-CimInstance {}
        function Initialize-Disk { throw 'Must not initialize implicitly' }
        Assert-Throws { Initialize-LabStorage } '*D: is not prepared*'
    }

    Test-Case 'disk identity is rechecked after confirmation before initialization' {
        $InitializeLabDisk = $true
        $script:DiskReads = 0
        function Get-Disk {
            $script:DiskReads++
            $disk = New-TestDisk
            $disk.UniqueId = "disk-$script:DiskReads"
            $disk
        }
        function Get-Partition {}
        function Get-CimInstance {}
        function Initialize-Disk { throw 'Must not initialize a replacement disk' }
        $previousContext = $script:CommandContext
        $script:CommandContext = [pscustomobject]@{}
        $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try { Assert-Throws { Initialize-LabStorage } '*Disk 1 identity changed*' }
        finally { $script:CommandContext = $previousContext }
    }

    Test-Case 'an existing VHDX is reused without requesting credentials or copying' {
        $destination = Get-LabDiskPath $script:Definitions[0]
        Set-Content -LiteralPath $destination -Value 'preserve me' -NoNewline
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path } }
        function Get-Credential { throw 'Must reuse existing disk without network credentials' }
        function Copy-Item { throw 'Must not overwrite existing disk' }
        Copy-LabTemplateDisk $script:Definitions[0]
        Assert-True ((Get-Content -LiteralPath $destination -Raw) -eq 'preserve me') 'Existing disk changed'
        Remove-Item -LiteralPath $destination
    }

    Test-Case 'ZIP extraction flattens only the VHDX and ignores traversal/other files' {
        function Join-Path { param($Path, $ChildPath) Join-TestPath $Path $ChildPath }
        $definition = $script:Definitions[0]
        $source = Join-Path 'LS07Source:\Hyper-V Development' $definition.Archive
        $physicalSource = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($source)
        $zip = [IO.Compression.ZipFile]::Open($physicalSource, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in @('../../disk.vhdx', '../../outside.txt')) {
                $entry = $zip.CreateEntry($name)
                $writer = [IO.StreamWriter]::new($entry.Open())
                try { $writer.Write('fixture payload') } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose() }
        function Get-PSDrive {
            Microsoft.PowerShell.Management\Get-PSDrive | Where-Object Name -NE 'LS07Source'
        }
        function New-PSDrive {}
        function Remove-PSDrive {}
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path } }
        function Get-Volume { [pscustomobject]@{ SizeRemaining = 1TB } }
        $script:ShareCredential = [PSCredential]::new('fixture', (ConvertTo-SecureString 'fixture-only' -AsPlainText -Force))
        Copy-LabTemplateDisk $definition
        $destination = Get-LabDiskPath $definition
        $physicalDestination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($destination)
        Assert-True ([IO.File]::ReadAllText($physicalDestination) -eq 'fixture payload') 'VHDX was not extracted correctly'
        Assert-True (@(Get-ChildItem -LiteralPath $script:Sandbox -Recurse -Filter outside.txt).Count -eq 0) 'Archive paths escaped the destination'
        Remove-Item -LiteralPath $destination
        Remove-Item -LiteralPath (Join-Path 'C:\Temp' $definition.Archive)
        Remove-Item -LiteralPath $source
    }

    Test-Case 'a preexisting partial disk is preserved and blocks extraction' {
        function Join-Path { param($Path, $ChildPath) Join-TestPath $Path $ChildPath }
        $definition = $script:Definitions[0]
        $source = Join-Path 'LS07Source:\Hyper-V Development' $definition.Archive
        $physicalSource = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($source)
        $zip = [IO.Compression.ZipFile]::Open($physicalSource, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $entry = $zip.CreateEntry('disk.vhdx')
            $writer = [IO.StreamWriter]::new($entry.Open())
            try { $writer.Write('fixture') } finally { $writer.Dispose() }
        }
        finally { $zip.Dispose() }
        function Get-PSDrive {
            Microsoft.PowerShell.Management\Get-PSDrive | Where-Object Name -NE 'LS07Source'
        }
        function New-PSDrive {}
        function Remove-PSDrive {}
        $partial = (Get-LabDiskPath $definition) + '.ls07-partial'
        Set-Content -LiteralPath $partial -Value 'existing partial data'
        Assert-Throws { Copy-LabTemplateDisk $definition } '*Incomplete disk exists*'
        Assert-True ((Get-Content -LiteralPath $partial -Raw).Trim() -eq 'existing partial data') 'Existing partial was overwritten or deleted'
    }

    Test-Case 'checkpoint free-space checks enforce RAM and per-drive reserve boundaries' {
        $vm = New-TestVM $script:Definitions[0]
        $vm.State = 'Running'
        $vm.MemoryAssigned = 3GB
        function Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'D:\VMs\disk.vhdx' } }
        $script:FreeC = 4GB
        $script:FreeD = 1GB
        function Get-Volume {
            param($DriveLetter)
            [pscustomobject]@{ SizeRemaining = $(if ($DriveLetter -eq 'C') { $script:FreeC } else { $script:FreeD }) }
        }
        Assert-LS07CheckpointSpace $vm
        $script:FreeC--
        Assert-Throws { Assert-LS07CheckpointSpace $vm } '*Insufficient checkpoint space on C:*'
        $script:FreeC = 4GB
        $script:FreeD--
        Assert-Throws { Assert-LS07CheckpointSpace $vm } '*Insufficient checkpoint space on D:*'
    }

    Test-Case 'backup checkpoints are uniquely named and must be confirmed before proceeding' {
        function Assert-LS07CheckpointSpace {}
        $script:BackupName = ''
        function Checkpoint-VM { param($VM, $SnapshotName) $script:BackupName = $SnapshotName }
        function Get-VMSnapshot { [pscustomobject]@{ Name = $script:BackupName } }
        $first = New-LS07SafetyCheckpoint (New-TestVM $script:Definitions[0]) Guests
        $second = New-LS07SafetyCheckpoint (New-TestVM $script:Definitions[0]) Guests
        Assert-True ($first -like 'LS07-Before-Guests-*' -and $first -ne $second) 'Backup names are not distinct/preserved'
        function Get-VMSnapshot {}
        Assert-Throws { New-LS07SafetyCheckpoint (New-TestVM $script:Definitions[0]) Guests } '*Cannot confirm backup checkpoint*'
    }

    Test-Case 'the exclusive-run lock blocks another thread and releases on errors' {
        Add-Type -TypeDefinition @'
    using System;
    using System.Threading;
    public sealed class LS07MutexFixture : IDisposable {
    private readonly ManualResetEvent ready = new ManualResetEvent(false);
    private readonly ManualResetEvent release = new ManualResetEvent(false);
    private readonly Thread thread;
    public string Error;
    public LS07MutexFixture() {
        thread = new Thread(() => {
            try {
                using (var mutex = new Mutex(false, "Global\\LS07-LabSetup")) {
                    mutex.WaitOne();
                    ready.Set();
                    release.WaitOne();
                    mutex.ReleaseMutex();
                }
            } catch (Exception e) { Error = e.Message; ready.Set(); }
        });
        thread.IsBackground = true;
        thread.Start();
        if (!ready.WaitOne(3000)) throw new TimeoutException("Test mutex did not initialize.");
    }
    public void Dispose() {
        release.Set();
        thread.Join(3000);
        ready.Dispose();
        release.Dispose();
    }
    }
'@
        $holder = [LS07MutexFixture]::new()
        try {
            Assert-True (-not $holder.Error) "Mutex fixture failed: $($holder.Error)"
            Assert-Throws { Invoke-LS07Exclusive { throw 'Must not run concurrently' } } '*Another LS07 setup*'
        }
        finally { $holder.Dispose() }
        Assert-Throws { Invoke-LS07Exclusive { throw 'Expected action failure' } } '*Expected action failure*'
        $result = Invoke-LS07Exclusive { 'lock released' }
        Assert-True ($result -eq 'lock released') 'Failed action retained the lock'
    }

    Test-Case 'existing disk ownership through checkpoint chains blocks duplicate attachment' {
        function Test-Path { $true }
        function Get-VM { [pscustomobject]@{ Name = 'OtherVM' } }
        function Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'D:\OtherVM\latest.avhdx' } }
        function Get-VHD {
            param($Path)
            [pscustomobject]@{
                Path = $Path
                ParentPath = $(if ($Path -like '*.avhdx') { 'D:\VMs\DC-Berlin\DC-Berlin.vhdx' } else { '' })
            }
        }
        Assert-Throws { Assert-LS07DiskAvailable 'D:\VMs\DC-Berlin\DC-Berlin.vhdx' } '*already used by VM*OtherVM*'
        Assert-Throws { Assert-LS07DiskAvailable 'D:\OtherVM\latest.avhdx' } '*differencing disk*'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
