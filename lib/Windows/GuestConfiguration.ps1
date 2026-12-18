#Requires -Version 5.1
# Self-contained payload sent over VMBus; no host helpers are available in the guest.

$script:GuestOperation = {
    param([string]$Mode, $Definition, [string]$Mac, [bool]$AllowAddressChanges)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not ([Security.Principal.WindowsPrincipal]$identity).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'An administrative guest account is required.'
    }
    $computer = Get-CimInstance Win32_ComputerSystem
    $adapters = @(Get-NetAdapter | Where-Object {
        ($_.MacAddress -replace '[-:]', '') -eq $Mac
    })
    if ($adapters.Count -ne 1 -or $adapters[0].Name -eq 'VDI-Ethernet') {
        throw 'Cannot identify exactly one safe guest NIC by its Hyper-V MAC address.'
    }
    $index = $adapters[0].InterfaceIndex
    $pendingName = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName').ComputerName
    $addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object InterfaceIndex -EQ $index)
    $routes = @(Get-NetRoute -AddressFamily IPv4 | Where-Object {
        $_.InterfaceIndex -eq $index -and $_.DestinationPrefix -eq '0.0.0.0/0'
    })
    $staticConflicts = @(
        $addresses | Where-Object {
            $_.PrefixOrigin -eq 'Manual' -and $_.IPAddress -notlike '169.254.*' -and
                ($_.IPAddress -ne $Definition.IP -or $_.PrefixLength -ne $Definition.Prefix)
        } | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }
        $routes | Where-Object {
            $_.Protocol -eq 'NetMgmt' -and $_.NextHop -ne $Definition.Gateway
        } | ForEach-Object { "gateway $($_.NextHop)" }
    )
    if ($Mode -eq 'Configure') {
        if ($computer.PartOfDomain) {
            throw 'Guest is domain-joined. Refusing to change an existing domain setup automatically.'
        }
        if ($pendingName -ine $computer.Name -and $pendingName -ine $Definition.Name) {
            throw "Another hostname change to '$pendingName' is pending. Resolve it before configuring this guest."
        }
        if ($staticConflicts.Count -gt 0 -and -not $AllowAddressChanges) {
            throw "Existing static settings conflict: $($staticConflicts -join ', '). Inspect them first; replacement requires -AllowAddressChanges."
        }
        Set-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4 -Dhcp Disabled
        $addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object InterfaceIndex -EQ $index)
        if ($addresses.Count -ne 1 -or $addresses[0].IPAddress -ne $Definition.IP -or
            $addresses[0].PrefixLength -ne $Definition.Prefix) {
            foreach ($address in $addresses) {
                $address | Remove-NetIPAddress -Confirm:$false
            }
            New-NetIPAddress -InterfaceIndex $index -IPAddress $Definition.IP `
                -PrefixLength $Definition.Prefix | Out-Null
        }
        $routes = @(Get-NetRoute -AddressFamily IPv4 | Where-Object {
            $_.InterfaceIndex -eq $index -and $_.DestinationPrefix -eq '0.0.0.0/0'
        })
        if ($routes.Count -ne 1 -or $routes[0].NextHop -ne $Definition.Gateway) {
            foreach ($route in $routes) { $route | Remove-NetRoute -Confirm:$false }
            New-NetRoute -InterfaceIndex $index -DestinationPrefix '0.0.0.0/0' `
                -NextHop $Definition.Gateway | Out-Null
        }
        Disable-NetAdapterBinding -Name $adapters[0].Name -ComponentID ms_tcpip6 | Out-Null
        $profiles = @()
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            $profiles = @(Get-NetConnectionProfile | Where-Object InterfaceIndex -EQ $index)
            if ($profiles.Count -eq 1) { break }
            Start-Sleep -Seconds 1
        }
        if ($profiles.Count -ne 1) { throw 'Guest network profile did not become available within 30 seconds.' }
        Set-NetConnectionProfile -InterfaceIndex $index -NetworkCategory Private
        $rule = @(Get-NetFirewallRule | Where-Object Name -EQ 'LS07-Allow-IPv4-Ping')
        if ($rule.Count -gt 0) { $rule | Remove-NetFirewallRule }
        New-NetFirewallRule -Name 'LS07-Allow-IPv4-Ping' -DisplayName 'Allow IPv4 Ping (LS07)' `
            -Direction Inbound -Action Allow -Protocol ICMPv4 -IcmpType 8 `
            -Enabled True -Profile Domain, Private | Out-Null
        $policyOutput = (& net.exe accounts /maxpwage:unlimited | Out-String)
        if ($LASTEXITCODE -ne 0) { throw "Setting maximum password age failed: $policyOutput" }
        $rename = $computer.Name -ine $Definition.Name
        if ($rename -and $pendingName -ine $Definition.Name) {
            Rename-Computer -NewName $Definition.Name -Force
        }
        return [pscustomobject]@{ RebootRequired = $rename }
    }

    # NetAPI avoids parsing localized `net accounts` output when checking Unlimited.
    if (-not ('LS07.PasswordPolicy' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace LS07 {
    public static class PasswordPolicy {
        [DllImport("Netapi32.dll", CharSet = CharSet.Unicode)]
        private static extern int NetUserModalsGet(string server, int level, out IntPtr buffer);
        [DllImport("Netapi32.dll")]
        private static extern int NetApiBufferFree(IntPtr buffer);
        public static uint MaxAgeSeconds() {
            IntPtr buffer;
            int result = NetUserModalsGet(null, 0, out buffer);
            if (result != 0) throw new Win32Exception(result);
            try {
                // USER_MODALS_INFO_0: max_passwd_age follows min_passwd_len (DWORD).
                return unchecked((uint)Marshal.ReadInt32(buffer, 4));
            } finally {
                int freed = NetApiBufferFree(buffer);
                if (freed != 0) throw new Win32Exception(freed);
            }
        }
    }
}
'@
    }
    $addresses = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object InterfaceIndex -EQ $index)
    $routes = @(Get-NetRoute -AddressFamily IPv4 | Where-Object {
        $_.InterfaceIndex -eq $index -and $_.DestinationPrefix -eq '0.0.0.0/0'
    })
    $profiles = @(Get-NetConnectionProfile | Where-Object InterfaceIndex -EQ $index)
    $rule = @(Get-NetFirewallRule | Where-Object Name -EQ 'LS07-Allow-IPv4-Ping')
    $ruleCorrect = $false
    if ($rule.Count -eq 1) {
        $port = $rule[0] | Get-NetFirewallPortFilter
        $scope = $rule[0] | Get-NetFirewallAddressFilter
        $echoTypes = @($port.IcmpType | Where-Object { [string]$_ -match '^8(?::(?:Any|\*))?$' })
        $ruleCorrect = $rule[0].Enabled -eq 'True' -and $rule[0].Action -eq 'Allow' -and
            $rule[0].Direction -eq 'Inbound' -and [int]$rule[0].Profile -eq 3 -and
            [string]$port.Protocol -in @('ICMPv4', '1') -and $echoTypes.Count -gt 0 -and
            $scope.RemoteAddress -eq 'Any' -and $scope.LocalAddress -eq 'Any'
    }
    $checks = [ordered]@{
        Hostname = $computer.Name -ieq $Definition.Name
        IPv4 = $addresses.Count -eq 1 -and $addresses[0].IPAddress -eq $Definition.IP -and
            $addresses[0].PrefixLength -eq $Definition.Prefix -and
            (Get-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4).Dhcp -eq 'Disabled'
        Gateway = $routes.Count -eq 1 -and $routes[0].NextHop -eq $Definition.Gateway
        IPv6Disabled = -not (Get-NetAdapterBinding -Name $adapters[0].Name -ComponentID ms_tcpip6).Enabled
        PrivateNetwork = $profiles.Count -eq 1 -and $profiles[0].NetworkCategory -eq 'Private'
        PingFirewallRule = $ruleCorrect
        UnlimitedPasswordAge = [LS07.PasswordPolicy]::MaxAgeSeconds() -eq [uint32]::MaxValue
    }
    $pings = @()
    if ($Mode -eq 'Verify') {
        $pings = @(foreach ($target in $Definition.Pings) {
            [pscustomobject]@{
                Target = $target
                Success = [bool](Test-Connection -ComputerName $target -Count 2 -Quiet)
            }
        })
    }
    [pscustomobject]@{
        Checks = [pscustomobject]$checks; Pings = $pings
        DomainJoined = [bool]$computer.PartOfDomain
        CurrentName = $computer.Name; PendingName = $pendingName
        StaticConflicts = $staticConflicts
    }
}
