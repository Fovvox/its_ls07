#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Windows
. (Join-Path $PSScriptRoot 'Support.ps1')


$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'router selection never accepts a Windows lab guest or creates a router' {
        function Get-VM { [pscustomobject]@{ Name = 'DC-Berlin' } }
        $RouterVMName = 'DC-Berlin'
        Assert-Throws { Get-ExistingLabRouter } '*must not name one of the four Windows lab guests*'
        $RouterVMName = 'MissingRouter'
        Assert-Throws { Get-ExistingLabRouter } '*was not found*'
    }

    Test-Case 'finalization requires explicit confirmation of manual router pings' {
        $RouterTestsPassed = $false
        function Get-ExistingLabRouter { throw 'Must refuse before further operations' }
        Assert-Throws { Invoke-LabFinalization } '*explicitly supply -RouterTestsPassed*'
    }

    Test-Case 'verification exports required cross-site pings without faking router tests' {
        $RouterTestsPassed = $false
        function Get-ExistingLabRouter { [pscustomobject]@{ Name = 'ExistingRouter'; State = 'Running' } }
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Invoke-LabGuest {
            param($Definition, $Mode)
            Assert-True ($Mode -eq 'Verify') 'Verification must not configure guests'
            [pscustomobject]@{
                Checks = [pscustomobject]@{ Hostname = $true; IPv4 = $true }
                Pings = @($Definition.Pings | ForEach-Object {
                    [pscustomobject]@{ Target = $_; Success = $true }
                })
            }
        }
        function Out-Host {}
        $WarningPreference = 'SilentlyContinue'
        $report = Invoke-LabVerification
        $rows = @(Import-Csv -LiteralPath $report)
        $manual = @($rows | Where-Object Check -EQ 'Router-origin ping (manual)')
        Assert-True ($manual.Count -eq 4) 'Expected the four router-origin PDF tests'
        Assert-True (@($manual | Where-Object Success -NE '').Count -eq 0) 'Manual router tests were falsely marked successful'
        foreach ($pair in @(
            @('WKS-B', '172.16.0.100'), @('WKS-B', '172.16.0.210'),
            @('WKS-M', '192.168.0.100'), @('WKS-M', '192.168.0.210')
        )) {
            Assert-True (@($rows | Where-Object {
                $_.Source -eq $pair[0] -and $_.Target -eq $pair[1] -and $_.Check -eq 'Ping' -and $_.Success -eq 'True'
            }).Count -eq 1) "Missing required cross-site ping: $pair"
        }
    }

    Test-Case 'a failed ping produces a persistent failed report and terminating error' {
        $RouterTestsPassed = $false
        function Get-ExistingLabRouter { [pscustomobject]@{ Name = 'ExistingRouter'; State = 'Running' } }
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Invoke-LabGuest {
            param($Definition, $Mode)
            [pscustomobject]@{
                Checks = [pscustomobject]@{ Hostname = $true }
                Pings = @([pscustomobject]@{
                    Target = $Definition.Gateway; Success = $Definition.Name -ne 'WKS-B'
                })
            }
        }
        function Out-Host {}
        $before = @(Get-ChildItem 'C:\Temp' -Filter 'LS07-Pruefprotokoll-*.csv').Count
        Assert-Throws { Invoke-LabVerification } '*1 lab checks failed*'
        $reports = @(Get-ChildItem 'C:\Temp' -Filter 'LS07-Pruefprotokoll-*.csv' | Sort-Object Name)
        Assert-True ($reports.Count -eq $before + 1) 'Failure report was not saved'
        $rows = @(Import-Csv -LiteralPath $reports[-1].FullName)
        Assert-True (@($rows | Where-Object { $_.Source -eq 'WKS-B' -and $_.Success -eq 'False' }).Count -eq 1) 'Failed ping missing from report'
    }

    Test-Case 'failed verification prevents shutdown, checkpoints and cleanup' {
        $RouterTestsPassed = $true
        function Get-ExistingLabRouter { [pscustomobject]@{ Name = 'ExistingRouter' } }
        function Get-VMSnapshot {}
        function Assert-LabFinalizationPlan {}
        function Invoke-LabVerification { throw 'A required ping failed' }
        function Stop-VM { throw 'Must not shut down after failed verification' }
        function Checkpoint-VM { throw 'Must not checkpoint after failed verification' }
        function Remove-Item { throw 'Must not clean up after failed verification' }
        Assert-Throws { Invoke-LabFinalization } '*A required ping failed*'
    }

    Test-Case 'existing final checkpoints prevent replacement and cleanup' {
        $RouterTestsPassed = $true
        function Get-ExistingLabRouter { [pscustomobject]@{ Name = 'ExistingRouter' } }
        function Get-VMSnapshot { [pscustomobject]@{ Name = '1-Nach Inbetriebnahme' } }
        function Invoke-LabVerification { throw 'Must reject existing checkpoint before verification' }
        function Remove-VMSnapshot { throw 'Existing final checkpoint must be preserved' }
        Assert-Throws { Invoke-LabFinalization } '*Final checkpoint already exists*'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
