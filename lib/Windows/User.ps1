#Requires -Version 5.1

function Invoke-UserSetup {
    param([switch]$InspectOnly)
    $mapping = @(Get-SmbMapping | Where-Object LocalPath -EQ 'L:')
    if ($mapping.Count -gt 0) {
        if ($mapping.Count -ne 1 -or $mapping[0].RemotePath -ine $script:ShareRoot) {
            throw 'L: already maps elsewhere. It will not be disconnected or replaced.'
        }
        if (-not (Test-Path -LiteralPath 'L:\')) {
            throw 'The existing L: mapping is unavailable. Reconnect it manually; it was preserved.'
        }
    }
    else {
        if (Get-PSDrive | Where-Object Name -EQ 'L') {
            throw 'L: is occupied by another drive; it will not be replaced.'
        }
        if ($InspectOnly) {
            Write-Host 'L: is free. The actual User phase will prompt for share credentials and create the mapping; access is not tested yet.'
            return
        }
        if (-not $script:ShareCredential) {
            $script:ShareCredential = Get-Credential -UserName 'virtasia\azubi' -Message 'Labor share credentials'
        }
        if (-not $script:ShareCredential) { throw 'Share credentials cancelled.' }
        New-PSDrive -Name L -PSProvider FileSystem -Root $script:ShareRoot `
            -Credential $script:ShareCredential -Persist -Scope Global | Out-Null
    }
    if ($InspectOnly) {
        Write-Host 'The existing L: mapping is correct and reachable. No registry/BAT changes were made.'
        return
    }
    $explorer = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    New-ItemProperty -Path $explorer -Name HideFileExt -PropertyType DWord -Value 0 -Force | Out-Null
    $batch = @'
@echo off
net use L: >nul 2>&1
if not errorlevel 1 (
  echo L: already exists and has NOT been changed. Check its target below.
  net use L:
  pause
  exit /b 0
)
net use L: \\v8s510q13\labor /user:virtasia\azubi * /persistent:yes
if errorlevel 1 (
  echo Mapping failed. No existing drive was disconnected.
  pause
  exit /b 1
)
explorer.exe L:\
pause
'@
    $path = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Laufwerke_verbinden.bat'
    if (Test-Path -LiteralPath $path) {
        Write-Warning "Existing '$path' preserved. It was not overwritten."
    }
    else {
        Set-Content -LiteralPath $path -Value ($batch -replace '\r?\n', "`r`n") -Encoding ASCII
    }
    Write-Host 'User setup complete. Reopen Explorer to see file extensions.'
    Write-Warning 'Pin Notepad++ and Hyper-V Manager to the taskbar manually; wallpaper is optional.'
}
