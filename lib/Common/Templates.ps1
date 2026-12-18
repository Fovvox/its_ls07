#Requires -Version 5.1

function Copy-LS07TemplateDisk {
    param(
        [string]$ArchiveName,
        [string]$Destination,
        [PSCredential]$Credential,
        [string]$ShareRoot = '\\v8s510q13\labor'
    )
    if (Test-Path -LiteralPath $Destination) {
        Get-VHD -Path $Destination | Out-Null
        Write-Host "Preserving disk: $Destination"
        return
    }
    if (-not $Credential) { throw 'Share credentials are required to copy a missing lab disk.' }
    if (Get-PSDrive | Where-Object Name -EQ 'LS07Source') {
        throw 'Temporary PSDrive LS07Source already exists; choose a fresh PowerShell session.'
    }
    New-PSDrive -Name LS07Source -PSProvider FileSystem -Root $ShareRoot `
        -Credential $Credential -Scope Local | Out-Null
    try {
        $source = Join-Path 'LS07Source:\Hyper-V Development' $ArchiveName
        if (-not (Test-Path -LiteralPath $source)) {
            throw "Template missing or share inaccessible: $source. Check the share credentials and archive filename."
        }
        $archive = Join-Path 'C:\Temp' $ArchiveName
        if (Test-Path -LiteralPath $archive) {
            if ((Get-Item -LiteralPath $archive).Length -ne (Get-Item -LiteralPath $source).Length) {
                throw "Existing archive '$archive' has a different size. Inspect/remove that file manually; it was not overwritten."
            }
        }
        else {
            $partialArchive = $archive + '.ls07-partial'
            if (Test-Path -LiteralPath $partialArchive) {
                throw "Incomplete copy exists: $partialArchive. Inspect/remove it before retrying."
            }
            try {
                Copy-Item -LiteralPath $source -Destination $partialArchive
                if ((Get-Item -LiteralPath $partialArchive).Length -ne (Get-Item -LiteralPath $source).Length) {
                    throw "Archive copy length mismatch: $source"
                }
                Move-Item -LiteralPath $partialArchive -Destination $archive
            }
            finally {
                if (Test-Path -LiteralPath $partialArchive) {
                    Remove-Item -LiteralPath $partialArchive
                }
            }
        }
    }
    finally { Remove-PSDrive -Name LS07Source -Scope Local }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $extension = [IO.Path]::GetExtension($Destination)
    if ($extension -notin @('.vhd', '.vhdx')) { throw 'The target disk must be VHD or VHDX.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    $partialDisk = $Destination + '.ls07-partial'
    try {
        # Use the entry's filename only; never extract archive-controlled paths.
        $entries = @($zip.Entries | Where-Object { [IO.Path]::GetExtension($_.Name) -ieq $extension })
        if ($entries.Count -ne 1) {
            throw "Expected exactly one $extension disk in '$archive'; found $($entries.Count)."
        }
        if (Test-Path -LiteralPath $partialDisk) {
            throw "Incomplete disk exists: $partialDisk. Inspect/remove it before retrying."
        }
        if ((Get-Volume -DriveLetter D).SizeRemaining -lt $entries[0].Length) {
            throw "Not enough free space on D: to extract '$Destination'."
        }
        $output = [IO.File]::Open($partialDisk, [IO.FileMode]::CreateNew)
        try {
            $inputStream = $entries[0].Open()
            try { $inputStream.CopyTo($output) }
            finally { $inputStream.Dispose() }
        }
        finally { $output.Dispose() }
        if ((Get-Item -LiteralPath $partialDisk).Length -ne $entries[0].Length) {
            throw "Extracted disk length mismatch: $partialDisk"
        }
        Move-Item -LiteralPath $partialDisk -Destination $Destination
    }
    finally { $zip.Dispose() }
    Get-VHD -Path $Destination | Out-Null
}
