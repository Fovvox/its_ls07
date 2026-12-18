#Requires -Version 5.1

function Initialize-LS07Settings {
    param([ValidateSet('Windows', 'Cisco')][string]$Target, [string]$PipeName)

    $script:ShareRoot = '\\v8s510q13\labor'
    $script:VMRoot = 'D:\VMs'
    $script:SnapshotRoot = 'C:\ProgramData\Microsoft\Windows\Hyper-V'
    if ($Target -eq 'Windows') {
        $script:Definitions = @(
            [pscustomobject]@{
                Name = 'DC-Berlin'; Archive = 'WIN-SERVER-2019.zip'; Memory = 1500MB
                Switch = 'vSwitchBerlin'; IP = '192.168.0.100'; Prefix = 24
                Gateway = '192.168.0.1'; User = 'Administrator'; Pings = @('192.168.0.1')
            }
            [pscustomobject]@{
                Name = 'DC-Muenchen'; Archive = 'WIN-SERVER-2022.zip'; Memory = 1500MB
                Switch = 'vSwitchMuenchen'; IP = '172.16.0.100'; Prefix = 16
                Gateway = '172.16.0.1'; User = 'Administrator'; Pings = @('172.16.0.1')
            }
            [pscustomobject]@{
                Name = 'WKS-B'; Archive = 'WIN-10-EDU.zip'; Memory = 1000MB
                Switch = 'vSwitchBerlin'; IP = '192.168.0.210'; Prefix = 24
                Gateway = '192.168.0.1'; User = 'Admin'
                Pings = @('192.168.0.1', '172.16.0.100', '172.16.0.210')
            }
            [pscustomobject]@{
                Name = 'WKS-M'; Archive = 'WIN-10-EDU.zip'; Memory = 1000MB
                Switch = 'vSwitchMuenchen'; IP = '172.16.0.210'; Prefix = 16
                Gateway = '172.16.0.1'; User = 'Admin'
                Pings = @('172.16.0.1', '192.168.0.100', '192.168.0.210')
            }
        )
    }
    else {
        $script:CiscoDisk = 'D:\VMs\CSR1\CSR1.vhd'
        $script:CiscoSnapshots = 'C:\ProgramData\Microsoft\Windows\Hyper-V'
        $script:PipePath = '\\.\pipe\' + $PipeName
        $script:PromptPattern = '(?m)^[A-Za-z0-9_.-]+(?:\([^\r\n)]*\))?[>#][ \t]*\r?$'
        $script:Links = @(
            [pscustomobject]@{
                Name = 'Berlin'; Interface = 'GigabitEthernet1'; ShortInterface = 'Gi1'
                Switch = 'vSwitchBerlin'; IP = '192.168.0.1'; Mask = '255.255.255.0'
                Network = '192.168.0.0/24'; Peers = @('192.168.0.100', '192.168.0.210')
            }
            [pscustomobject]@{
                Name = 'Muenchen'; Interface = 'GigabitEthernet2'; ShortInterface = 'Gi2'
                Switch = 'vSwitchMuenchen'; IP = '172.16.0.1'; Mask = '255.255.0.0'
                Network = '172.16.0.0/16'; Peers = @('172.16.0.100', '172.16.0.210')
            }
        )
    }
}
