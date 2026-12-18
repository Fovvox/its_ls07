#Requires -Version 5.1

function Assert-LabDiskCandidate {
    param($Disk, [object[]]$Partitions)
    if ($Disk.Number -ne 1 -or $Disk.IsBoot -or $Disk.IsSystem -or
        $Disk.PartitionStyle -ne 'RAW' -or $Partitions.Count -ne 0 -or
        $Disk.Size -lt 90GB -or $Disk.Size -gt 110GB -or
        $Disk.IsOffline -or $Disk.IsReadOnly) {
        throw 'Refusing initialization: disk 1 must be online, writable, RAW, empty, non-system and 90-110 GiB. Inspect Get-Disk and Get-Partition manually.'
    }
}

function Initialize-LabStorage {
    param([switch]$InspectOnly)
    $disk = Get-Disk -Number 1
    $partitions = @(Get-Partition | Where-Object DiskNumber -EQ 1)
    $d = @(Get-CimInstance Win32_LogicalDisk | Where-Object DeviceID -EQ 'D:')
    if ($d.Count -eq 1 -and $d[0].DriveType -eq 3) {
        $partition = @($partitions | Where-Object DriveLetter -EQ 'D')
        if ($partition.Count -ne 1 -or $disk.IsBoot -or $disk.IsSystem -or
            $d[0].FileSystem -ne 'NTFS') {
            throw 'D: is not the expected NTFS data volume on non-system disk 1. No disk was changed.'
        }
        if ($d[0].VolumeName -ne 'VM_Pool') {
            Write-Warning 'Existing D: preserved, including its volume label. The PDF requests label VM_Pool; rename it manually if appropriate.'
        }
        return
    }
    if (-not $InitializeLabDisk) {
        throw 'D: is not prepared. Inspect Get-Disk first. Use -InitializeLabDisk only to initialize an empty lab disk; existing partitions are never formatted.'
    }
    Assert-LabDiskCandidate -Disk $disk -Partitions $partitions
    if ($d.Count -gt 0 -and $d[0].DriveType -ne 5) {
        throw 'D: is occupied by a non-DVD device; it will not be reassigned.'
    }
    if ($d.Count -eq 1 -and @(Get-CimInstance Win32_LogicalDisk |
            Where-Object DeviceID -EQ 'E:').Count -gt 0) {
        throw 'The DVD uses D:, but E: is occupied. Resolve the drive letters manually.'
    }
    if ($InspectOnly) {
        Write-Host "Disk 1 is an eligible initialization candidate (ID '$($disk.UniqueId)'). CheckOnly did not initialize it or move a DVD."
        return
    }
    $message = "Initialize empty disk 1 ($([math]::Round($disk.Size / 1GB, 1)) GiB), ID '$($disk.UniqueId)', as GPT/NTFS D: VM_Pool? A DVD on D: will move to E:."
    if (-not $script:CommandContext.ShouldContinue($message, 'Confirm lab disk initialization')) {
        throw 'Disk initialization cancelled.'
    }
    # Recheck after the interactive prompt before making any storage changes.
    $currentDisk = Get-Disk -Number 1
    if ($currentDisk.UniqueId -ne $disk.UniqueId) {
        throw 'Disk 1 identity changed while waiting for confirmation. No disk was initialized.'
    }
    Assert-LabDiskCandidate -Disk $currentDisk -Partitions @(
        Get-Partition | Where-Object DiskNumber -EQ 1
    )
    if ($d.Count -eq 1) {
        Get-CimInstance Win32_Volume -Filter "DriveLetter = 'D:' AND DriveType = 5" |
            Set-CimInstance -Property @{ DriveLetter = 'E:' } | Out-Null
    }
    Initialize-Disk -Number 1 -PartitionStyle GPT | Out-Null
    New-Partition -DiskNumber 1 -UseMaximumSize -DriveLetter D |
        Format-Volume -FileSystem NTFS -NewFileSystemLabel VM_Pool -Confirm:$false |
        Out-Null
}
