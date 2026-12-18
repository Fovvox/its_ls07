#Requires -Version 5.1

function Get-LS07VMByName {
    param([string]$Name)
    $matches = @(Get-VM | Where-Object Name -EQ $Name)
    if ($matches.Count -gt 1) { throw "More than one VM is named '$Name'." }
    if ($matches.Count -eq 1) { return $matches[0] }
}

function Assert-LS07DiskAvailable {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $target = Get-VHD -Path $Path
    if ($target.ParentPath) { throw "Disk '$Path' is a differencing disk; inspect its parent and ownership before attaching it to a new VM." }
    foreach ($vm in @(Get-VM)) {
        foreach ($attached in @(Get-VMHardDiskDrive -VM $vm)) {
            $disk = Get-VHD -Path $attached.Path
            while ($disk.ParentPath) { $disk = Get-VHD -Path $disk.ParentPath }
            if ($disk.Path -ieq $target.Path) {
                throw "Disk '$Path' is already used by VM '$($vm.Name)'. It will not be attached to another VM."
            }
        }
    }
}
