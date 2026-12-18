#Requires -Version 5.1

function ConvertTo-CiscoMac {
    param([string]$Value)
    $normal = $Value -replace '[.:-]', ''
    if ($normal -notmatch '^[0-9A-Fa-f]{12}$' -or $normal -eq '000000000000') {
        throw 'Missing or invalid router MAC address.'
    }
    return $normal.ToUpperInvariant()
}

function Assert-CiscoInterfaceMapping {
    param($Pipe, $VM)
    $adapters = @(Get-VMNetworkAdapter -VM $VM)
    foreach ($link in $script:Links) {
        $adapter = @($adapters | Where-Object SwitchName -EQ $link.Switch)
        if ($adapter.Count -ne 1) { throw "Cannot identify the '$($link.Name)' Hyper-V NIC." }
        $reply = Invoke-CiscoCommand $Pipe ("show interfaces " + $link.Interface)
        $match = [regex]::Match($reply, '(?im)\baddress is\s+([0-9a-f]{4}\.[0-9a-f]{4}\.[0-9a-f]{4}|[0-9a-f]{2}(?:[:-][0-9a-f]{2}){5})\b')
        if (-not $match.Success -or
            (ConvertTo-CiscoMac $match.Groups[1].Value) -ne (ConvertTo-CiscoMac $adapter[0].MacAddress)) {
            throw "$($link.Interface) does not match the Hyper-V '$($link.Name)' NIC MAC. No interface configuration will be applied; inspect NIC creation order."
        }
    }
}

function Assert-CiscoInterfaceConfig {
    param([string]$Text, $Link)
    $addressLines = [regex]::Matches($Text, '(?m)^[ \t]+ip address[^\r\n]*')
    $expected = '(?m)^[ \t]+ip address ' + [regex]::Escape($Link.IP) + ' ' + [regex]::Escape($Link.Mask) + '[ \t]*\r?$'
    if ($addressLines.Count -ne 1 -or $Text -notmatch $expected -or
        $Text -match '(?m)^[ \t]+shutdown[ \t]*\r?$') {
        throw "IPv4/mask/admin-state check failed for '$($Link.Interface)' ($($Link.IP) $($Link.Mask))."
    }
}

function Test-CiscoLinkUp {
    param([string]$Text, $Link)
    $interface = '(?:' + [regex]::Escape($Link.Interface) + '|' + [regex]::Escape($Link.ShortInterface) + ')'
    return $Text -match ('(?m)^[ \t]*' + $interface + '\s+' + [regex]::Escape($Link.IP) + '\s+\S+\s+\S+\s+up\s+up[ \t]*\r?$')
}

function Assert-CiscoState {
    param($Pipe)
    foreach ($kind in @('running', 'startup')) {
        $disabledRouting = Invoke-CiscoCommand $Pipe "show $kind-config | include ^no ip routing"
        if ($disabledRouting -match '(?m)^no ip routing[ \t]*\r?$') {
            throw "IPv4 routing is disabled in $kind configuration."
        }
        $hostname = Invoke-CiscoCommand $Pipe "show $kind-config | include ^hostname"
        if ($hostname -notmatch '(?m)^hostname CSR1[ \t]*\r?$') { throw "CSR1 hostname missing in $kind configuration." }
        foreach ($link in $script:Links) {
            $command = $(if ($kind -eq 'running') {
                'show running-config interface ' + $link.Interface
            } else {
                'show startup-config | section ^interface ' + $link.Interface + '$'
            })
            Assert-CiscoInterfaceConfig (Invoke-CiscoCommand $Pipe $command) $link
        }
    }
    $up = $false
    for ($attempt = 0; $attempt -lt 6; $attempt++) {
        $brief = Invoke-CiscoCommand $Pipe 'show ip interface brief'
        $up = @( $script:Links | Where-Object { -not (Test-CiscoLinkUp $brief $_) } ).Count -eq 0
        if ($up) { break }
        if ($attempt -lt 5) { Start-Sleep -Seconds 5 }
    }
    if (-not $up) { throw 'Both router interfaces must have their expected IPv4 address and be up/up; check Hyper-V NICs and IOS no shutdown.' }
    $routes = Invoke-CiscoCommand $Pipe 'show ip route connected'
    foreach ($link in $script:Links) {
        $pattern = '(?m)^[ \t]*C\s+' + [regex]::Escape($link.Network) +
            '\s+is directly connected,\s+' + [regex]::Escape($link.Interface) + '[ \t]*\r?$'
        if ($routes -notmatch $pattern) { throw "Missing connected route '$($link.Network)' on '$($link.Interface)'." }
    }
    Write-Host 'Router running/startup settings, interface states and connected routes verified.'
}

function Test-CiscoPingSuccess {
    param([string]$Text)
    return $Text -match 'Success rate is 100 percent \(\s*2/2\s*\)'
}

function Invoke-CiscoPeerTests {
    param($Pipe)
    $rows = @(foreach ($link in $script:Links) {
        foreach ($peer in $link.Peers) {
            $command = "ping $peer source $($link.IP) repeat 2 timeout 2"
            $reply = Invoke-CiscoCommand $Pipe $command
            [pscustomobject]@{
                Source = $link.IP; Target = $peer; Success = Test-CiscoPingSuccess $reply
                Check = 'Router-origin ping'; Details = 'Require 100 percent (2/2)'
            }
        }
    })
    if (-not (Test-Path -LiteralPath 'C:\Temp')) { New-Item -Path 'C:\Temp' -ItemType Directory | Out-Null }
    $report = Join-Path 'C:\Temp' ("LS07-CSR1-Pruefprotokoll-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss-ffff'))
    $rows | Export-Csv -LiteralPath $report -NoTypeInformation -Encoding UTF8 -NoClobber
    $rows | Format-Table Source, Target, Success -AutoSize | Out-Host
    Write-Host "Cisco inspection report: $report"
    $failed = @($rows | Where-Object { -not $_.Success })
    if ($failed.Count -gt 0) { throw "$($failed.Count) router ping tests failed. No archive cleanup was performed. See '$report'." }
    return $report
}
