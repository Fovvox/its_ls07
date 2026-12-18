#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Windows
. (Join-Path $PSScriptRoot 'Support.ps1')

$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path (Split-Path $ScriptPath) 'lib/Windows/GuestConfiguration.ps1'),
    [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'PowerShell Direct retries transient transport failures explicitly' {
        $script:SessionAttempts = 0
        function New-PSSession {
            $script:SessionAttempts++
            if ($script:SessionAttempts -eq 1) {
                throw [System.Management.Automation.Remoting.PSRemotingTransportException]::new('Guest booting')
            }
            [pscustomobject]@{ State = 'Opened' }
        }
        function Start-Sleep {}
        $WarningPreference = 'SilentlyContinue'
        $session = New-LabGuestSession (New-TestVM $script:Definitions[0]) $script:ShareCredential
        Assert-True ($script:SessionAttempts -eq 2 -and $session.State -eq 'Opened') 'Transient retry failed'
    }

    Test-Case 'unexpected session failures are not swallowed or retried' {
        $script:SessionAttempts = 0
        function New-PSSession { $script:SessionAttempts++; throw 'Unexpected failure' }
        function Start-Sleep { throw 'Must not retry an unexpected error' }
        Assert-Throws { New-LabGuestSession (New-TestVM $script:Definitions[0]) $script:ShareCredential } '*Unexpected failure*'
        Assert-True ($script:SessionAttempts -eq 1) 'Unexpected failure was retried'
    }

    Test-Case 'guest guards reject domain/pending-name conflicts and require address approval' {
        $definition = $script:Definitions[0]
        $inspection = New-TestInspection $definition
        $inspection.StaticConflicts = @('10.1.1.8/24', 'gateway 10.1.1.1')
        Assert-Throws { Assert-LabGuestPlan $definition $inspection } '*conflicting static settings*'
        $AllowAddressChanges = $true
        Assert-LabGuestPlan $definition $inspection
        $inspection.DomainJoined = $true
        Assert-Throws { Assert-LabGuestPlan $definition $inspection } '*domain-joined*'
        $inspection.DomainJoined = $false
        $inspection.PendingName = 'UnrelatedPending'
        Assert-Throws { Assert-LabGuestPlan $definition $inspection } '*different pending hostname*'
        $inspection.CurrentName = 'OldTemplate'
        $inspection.PendingName = $definition.Name
        Assert-LabGuestPlan $definition $inspection
    }

    Test-Case 'the guest-side static guard runs before any Windows networking write' {
        # Exercise the real guest body, omitting only Windows token validation on Linux.
        $code = $script:GuestOperation.ToString()
        $securityStart = $code.IndexOf('$identity =')
        $computerStart = $code.IndexOf('$computer =')
        $core = [scriptblock]::Create($code.Remove($securityStart, $computerStart - $securityStart))
        function Get-CimInstance { [pscustomobject]@{ Name = 'Template'; PartOfDomain = $false } }
        function Get-NetAdapter { [pscustomobject]@{ Name = 'Ethernet'; MacAddress = '00-15-5D-01-01-01'; InterfaceIndex = 2 } }
        function Get-ItemProperty { [pscustomobject]@{ ComputerName = 'Template' } }
        function Get-NetIPAddress {
            [pscustomobject]@{ InterfaceIndex = 2; IPAddress = '10.1.1.5'; PrefixLength = 24; PrefixOrigin = 'Manual' }
        }
        function Get-NetRoute {
            [pscustomobject]@{ InterfaceIndex = 2; DestinationPrefix = '0.0.0.0/0'; NextHop = '10.1.1.1'; Protocol = 'NetMgmt' }
        }
        function Set-NetIPInterface { throw 'Network write occurred before the static-address guard' }
        function Remove-NetIPAddress { throw 'Static address was removed before approval' }
        Assert-Throws { & $core Configure $script:Definitions[0] '00155D010101' $false } '*Existing static settings conflict*'
    }

    Test-Case 'a guest checks its MAC and unrelated pending rename before writing settings' {
        $code = $script:GuestOperation.ToString()
        $securityStart = $code.IndexOf('$identity =')
        $computerStart = $code.IndexOf('$computer =')
        $core = [scriptblock]::Create($code.Remove($securityStart, $computerStart - $securityStart))
        function Get-CimInstance { [pscustomobject]@{ Name = 'Template'; PartOfDomain = $false } }
        function Get-NetAdapter { [pscustomobject]@{ Name = 'Ethernet'; MacAddress = '00-15-5D-01-01-01'; InterfaceIndex = 2 } }
        function Get-ItemProperty { [pscustomobject]@{ ComputerName = 'UnrelatedPendingRename' } }
        function Get-NetIPAddress {}
        function Get-NetRoute {}
        function Set-NetIPInterface { throw 'Network write occurred before pending-rename guard' }
        Assert-Throws { & $core Configure $script:Definitions[0] '00155D010101' $true } '*Another hostname change*pending*'
        Assert-Throws { & $core Configure $script:Definitions[0] '00155D020202' $true } '*Cannot identify exactly one safe guest NIC*'
    }

    Test-Case 'compliant guest repeats and CheckOnly never configure, reboot or checkpoint' {
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Invoke-LabGuest {
            param($Definition, $Mode)
            Assert-True ($Mode -eq 'Inspect') 'Compliant repeat attempted a write/verification ping'
            New-TestInspection $Definition
        }
        function New-LS07SafetyCheckpoint { throw 'Compliant/CheckOnly runs must not checkpoint' }
        function Start-VM { throw 'Must not start an already running guest' }
        function Stop-VM { throw 'Must not reboot a compliant guest' }
        $previous = $script:CommandContext
        $script:CommandContext = [pscustomobject]@{}
        $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try {
            Invoke-GuestSetup -InspectOnly
            Invoke-GuestSetup
        }
        finally { $script:CommandContext = $previous }
    }

    Test-Case 'a conflict on the last guest blocks changes to every guest' {
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Invoke-LabGuest {
            param($Definition, $Mode)
            Assert-True ($Mode -eq 'Inspect') 'Guest was configured before all plans passed'
            $inspection = New-TestInspection $Definition
            if ($Definition.Name -eq 'WKS-M') { $inspection.StaticConflicts = @('10.10.10.5/24') }
            $inspection
        }
        function New-LS07SafetyCheckpoint { throw 'Backup/configuration must not begin before all plans pass' }
        $previous = $script:CommandContext
        $script:CommandContext = [pscustomobject]@{}
        $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try { Assert-Throws { Invoke-GuestSetup } '*WKS-M*conflicting static settings*' }
        finally { $script:CommandContext = $previous }
    }

    Test-Case 'a backup failure prevents the first guest configuration command' {
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Assert-LS07CheckpointSpace {}
        function Invoke-LabGuest {
            param($Definition, $Mode)
            Assert-True ($Mode -eq 'Inspect') 'Guest was configured after backup failure'
            $inspection = New-TestInspection $Definition
            $inspection.Checks.IPv4 = $false
            $inspection
        }
        function New-LS07SafetyCheckpoint { throw 'Simulated checkpoint failure' }
        $previous = $script:CommandContext
        $script:CommandContext = [pscustomobject]@{}
        $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try { Assert-Throws { Invoke-GuestSetup } '*Simulated checkpoint failure*' }
        finally { $script:CommandContext = $previous }
    }

    Test-Case 'a changed guest is rechecked and checkpointed before configuration' {
        function Get-VM { $script:Definitions | ForEach-Object { $vm = New-TestVM $_; $vm.State = 'Running'; $vm } }
        function Assert-LabVMConfiguration {}
        function Assert-LS07CheckpointSpace {}
        $script:GuestBackupReady = $false
        $script:GuestWriteCount = 0
        $script:ChangedGuestInspections = 0
        function Invoke-LabGuest {
            param($Definition, $Mode)
            if ($Mode -eq 'Configure') {
                Assert-True ($script:GuestBackupReady -and $script:ChangedGuestInspections -eq 2) 'Guest was not backed up/rechecked before a write'
                $script:GuestWriteCount++
                return [pscustomobject]@{ RebootRequired = $false }
            }
            $inspection = New-TestInspection $Definition
            if ($Definition.Name -eq 'DC-Berlin') {
                $script:ChangedGuestInspections++
                $inspection.Checks.PingFirewallRule = $false
            }
            $inspection
        }
        function New-LS07SafetyCheckpoint {
            param($VM, $Reason)
            Assert-True ($VM.Name -eq 'DC-Berlin' -and $Reason -eq 'Guests') 'Wrong guest backup target'
            $script:GuestBackupReady = $true
        }
        $previous = $script:CommandContext
        $script:CommandContext = [pscustomobject]@{}
        $script:CommandContext | Add-Member -MemberType ScriptMethod -Name ShouldContinue -Value { $true }
        try {
            Invoke-GuestSetup
            Assert-True ($script:GuestWriteCount -eq 1) 'Compliant guests were unnecessarily configured'
        }
        finally { $script:CommandContext = $previous }
    }

    Test-Case 'the native password-policy verifier compiles successfully' {
        $source = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $node.Value -like '*namespace LS07*'
        }, $true)
        Assert-True ($source.Count -eq 1) 'Missing native password verification source'
        Add-Type -TypeDefinition $source[0].Value
        Assert-True ($null -ne ('LS07.PasswordPolicy' -as [type])) 'Native helper did not compile'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
