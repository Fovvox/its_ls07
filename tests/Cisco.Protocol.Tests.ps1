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
    Test-Case 'all Cisco phases support WhatIf without credentials or Windows imports' {
        function Get-Credential { throw 'WhatIf must not prompt' }
        function Import-Module { throw 'WhatIf must not import Hyper-V' }
        function New-Item { throw 'WhatIf must not create files' }
        foreach ($name in @('Host', 'Configure', 'Verify')) {
            $preview = & $ScriptPath -Target Cisco -Phase $name -WhatIf 6>&1 | Out-String
            Assert-True ($preview -like "*Cisco phase '$name'*") 'Missing phase preview'
        }
        Assert-Throws { & $ScriptPath -Target Cisco -Phase Host -CleanupArchive -WhatIf } '*only valid*Verify*'
    }

    Test-Case 'MAC formats normalize but invalid/unassigned MACs are refused' {
        foreach ($value in @('0015.5d01.0101', '00-15-5D-01-01-01', '00:15:5d:01:01:01')) {
            Assert-True ((ConvertTo-CiscoMac $value) -eq '00155D010101') 'MAC normalization failed'
        }
        Assert-Throws { ConvertTo-CiscoMac '000000000000' } '*invalid router MAC*'
        Assert-Throws { ConvertTo-CiscoMac '00155D' } '*invalid router MAC*'
    }

    Test-Case 'interface validation rejects a wrong Munich mask, shutdown or secondary address' {
        $valid = "interface GigabitEthernet2`r`n ip address 172.16.0.1 255.255.0.0`r`n no shutdown`r`n!"
        Assert-CiscoInterfaceConfig $valid $script:Links[1]
        Assert-Throws { Assert-CiscoInterfaceConfig ($valid.Replace('255.255.0.0', '255.255.255.0')) $script:Links[1] } '*IPv4/mask/admin-state*'
        Assert-Throws { Assert-CiscoInterfaceConfig ($valid.Replace('no shutdown', 'shutdown')) $script:Links[1] } '*IPv4/mask/admin-state*'
        Assert-Throws { Assert-CiscoInterfaceConfig ($valid + "`r`n ip address 10.1.1.1 255.0.0.0 secondary") $script:Links[1] } '*IPv4/mask/admin-state*'
    }

    Test-Case 'up/up and exact IP are required rather than any matching interface name' {
        Assert-True (Test-CiscoLinkUp 'GigabitEthernet1 192.168.0.1 YES manual up up' $script:Links[0]) 'Valid link rejected'
        Assert-True (-not (Test-CiscoLinkUp 'GigabitEthernet1 192.168.0.1 YES manual administratively down down' $script:Links[0])) 'Shutdown link accepted'
        Assert-True (-not (Test-CiscoLinkUp 'GigabitEthernet1 192.168.0.2 YES manual up up' $script:Links[0])) 'Wrong IP accepted'
    }

    Test-Case 'ping success requires the exact 100 percent and 2/2 output shape' {
        Assert-True (Test-CiscoPingSuccess 'Success rate is 100 percent (2/2)') 'Valid ping rejected'
        foreach ($response in @('Success rate is 50 percent (1/2)', 'Success rate is 100 percent (1/1)', '!!', '')) {
            Assert-True (-not (Test-CiscoPingSuccess $response)) 'Incomplete/failed ping accepted'
        }
    }

    Test-Case 'IOS errors are surfaced but asynchronous link messages are not errors' {
        Assert-CiscoReply '%LINK-3-UPDOWN: Interface GigabitEthernet1 changed state to up' 'no shutdown'
        Assert-Throws { Assert-CiscoReply "% Invalid input detected at '^' marker." 'bad command' } '*IOS rejected*'
        Assert-Throws { Assert-CiscoReply '% 192.168.0.0 overlaps with GigabitEthernet2' 'ip address' } '*IOS rejected*'
    }

    Test-Case 'routing commands remain separate strings with both correct masks' {
        $script:Sent = [Collections.Generic.List[string]]::new()
        function Invoke-CiscoCommand { param($Pipe, $Command, [switch]$Save) $script:Sent.Add($Command); '' }
        function Assert-CiscoState {}
        Set-CiscoRouting $null
        Assert-True ($script:Sent.Count -eq 13) "Wrong command boundaries/count: $($script:Sent -join '; ')"
        Assert-True ('ip address 172.16.0.1 255.255.0.0' -in $script:Sent) 'Munich mask lost'
        Assert-True ('ip address 192.168.0.1 255.255.255.0' -in $script:Sent) 'Berlin mask lost'
    }

    Test-Case 'real fragmented pipe exchange configures and verifies saved IOS settings' {
        function Get-VMNetworkAdapter { Get-TestAdapters }
        Use-CiscoFixture {
            param($pipe, $server)
            Enter-CiscoConsole $pipe
            Assert-CiscoInterfaceMapping $pipe $null
            Set-CiscoRouting $pipe
            Assert-True $server.Saved 'Startup configuration was not saved'
            Assert-True ('ip address 172.16.0.1 255.255.0.0' -in $server.Commands.ToArray()) 'Required command absent'
        }
    }

    Test-Case 'MAC mismatch stops before any interface configuration is sent' {
        function Get-VMNetworkAdapter { Get-TestAdapters }
        Use-CiscoFixture {
            param($pipe, $server)
            $server.FirstMac = '0015.5d99.9999'
            Enter-CiscoConsole $pipe
            Assert-Throws { Assert-CiscoInterfaceMapping $pipe $null } '*does not match*'
            Assert-True ('configure terminal' -notin $server.Commands.ToArray()) 'Configuration started before MAC validation'
        }
    }

    Test-Case 'IOS command failure aborts before saving' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.RejectCommand = 'ip address 172.16.0.1 255.255.0.0'
            Enter-CiscoConsole $pipe
            Assert-Throws { Set-CiscoRouting $pipe } '*IOS rejected*'
            Assert-True (-not $server.Saved) 'Failed configuration was saved'
        }
    }

    Test-Case 'a wrong saved mask fails even when the save itself returned OK' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.WrongStartup = $true
            Enter-CiscoConsole $pipe
            Assert-Throws { Set-CiscoRouting $pipe } '*IPv4/mask/admin-state*'
            Assert-True $server.Saved 'Fixture must have acknowledged save before verification'
        }
    }

    Test-Case 'a missing OK save acknowledgement is not treated as success' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.NoSaveAck = $true
            Enter-CiscoConsole $pipe
            Assert-Throws { Invoke-CiscoCommand $pipe 'copy running-config startup-config' -Save } '*did not confirm*'
        }
    }

    Test-Case 'authentication prompts fail explicitly without sending credentials' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.AuthRequired = $true
            Assert-Throws { Enter-CiscoConsole $pipe } '*authentication*'
            Assert-True ($server.Commands.ToArray().Length -eq 1) 'Unexpected authentication input sent'
        }
    }

    Test-Case 'silent console response times out rather than blocking indefinitely' {
        Use-CiscoFixture {
            param($pipe, $server)
            $server.Silent = $true
            Send-CiscoText $pipe ''
            $timer = [Diagnostics.Stopwatch]::StartNew()
            Assert-Throws { Read-CiscoMessage $pipe -TimeoutSeconds 1 } '*Timed out waiting for IOS*'
            Assert-True ($timer.Elapsed.TotalSeconds -lt 4) 'Read timeout did not bound the wait'
        }
    }

    Test-Case 'configuration normalization ignores generated headers but not actual IOS changes' {
        $one = "Building configuration...`r`nCurrent configuration : 11 bytes`r`n! generated`r`nversion 16.3`r`nhostname CSR1`r`n!`r`nend`r`nCSR1#"
        $two = "Using 11 out of 999 bytes`n! other header`nversion 16.3`nhostname CSR1  `n!`nend`nCSR1#"
        Assert-True ((ConvertFrom-CiscoConfiguration $one) -ceq (ConvertFrom-CiscoConfiguration $two)) 'Generated headers created a false pending diff'
        Assert-True ((ConvertFrom-CiscoConfiguration $one) -cne (ConvertFrom-CiscoConfiguration $two.Replace('hostname CSR1', 'hostname Other'))) 'A real hostname difference was ignored'
        Assert-True ((ConvertFrom-CiscoConfiguration $one) -cne (ConvertFrom-CiscoConfiguration $two.Replace("`n!`n", "`n! pending banner/comment`n"))) 'A meaningful exclamation-prefixed difference was ignored'
        Assert-Throws { ConvertFrom-CiscoConfiguration 'truncated version output without end' } '*complete IOS configuration body*'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
