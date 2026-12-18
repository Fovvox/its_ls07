#Requires -Version 5.1

function Read-CiscoMessage {
    param($Pipe, [int]$TimeoutSeconds = 30, [switch]$AllowFilenamePrompt)
    $buffer = New-Object byte[] 4096
    $text = [Text.StringBuilder]::new()
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $read = $Pipe.ReadAsync($buffer, 0, $buffer.Length)
    do {
        if (-not $read.Wait(100)) { continue }
        $count = $read.GetAwaiter().GetResult()
        if ($count -eq 0) { throw 'Cisco serial pipe closed before an IOS prompt arrived.' }
        [void]$text.Append([Text.Encoding]::ASCII.GetString($buffer, 0, $count))
        if ($text.Length -gt 1MB) { throw 'Unexpectedly large Cisco console response; no transcript was saved.' }
        $clean = $text.ToString() -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
        if ($clean -match '(?im)(?:^|\n)[^\r\n]*(?:Username|Password):[ \t]*\r?$') {
            throw 'Cisco requests console/enable authentication. Authenticate manually; this script will not guess, send or record passwords.'
        }
        if ($clean -match $script:PromptPattern -or
            ($AllowFilenamePrompt -and $clean -match 'Destination filename \[startup-config\]\?[ \t]*$')) {
            return $clean
        }
        $read = $Pipe.ReadAsync($buffer, 0, $buffer.Length)
    } while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw 'Timed out waiting for IOS. Check that CSR1 is booted, platform console serial was saved/reloaded, and no other serial client is open.'
}

function Send-CiscoText {
    param($Pipe, [string]$Text)
    $bytes = [Text.Encoding]::ASCII.GetBytes($Text + "`r")
    $Pipe.Write($bytes, 0, $bytes.Length)
    $Pipe.Flush()
}

function Assert-CiscoReply {
    param([string]$Text, [string]$Command)
    $errorLine = [regex]::Match($Text,
        '(?im)^[ \t]*%[ \t]*(?:Invalid|Incomplete|Ambiguous|Error|Bad|Unrecognized|Cannot|.*\boverlaps\b|.*\bnot allowed\b|.*\bfailed\b)[^\r\n]*')
    if ($errorLine.Success) {
        throw "IOS rejected '$Command': $($errorLine.Value.Trim())"
    }
}

function Invoke-CiscoCommand {
    param($Pipe, [string]$Command, [switch]$Save)
    Send-CiscoText $Pipe $Command
    $reply = Read-CiscoMessage $Pipe -AllowFilenamePrompt:$Save
    Assert-CiscoReply $reply $Command
    if ($Save) {
        if ($reply -match 'Destination filename \[startup-config\]\?') {
            Send-CiscoText $Pipe ''
            $reply += Read-CiscoMessage $Pipe -TimeoutSeconds 60
            Assert-CiscoReply $reply $Command
        }
        if ($reply -notmatch '\[OK\]') { throw 'IOS did not confirm the startup-configuration save with [OK]. No saved-state success is assumed.' }
    }
    return $reply
}

function Enter-CiscoConsole {
    param($Pipe)
    Send-CiscoText $Pipe ''
    $reply = Read-CiscoMessage $Pipe
    $prompts = [regex]::Matches($reply, $script:PromptPattern)
    $prompt = $prompts[$prompts.Count - 1].Value.Trim()
    if ($prompt.EndsWith('>')) { $reply = Invoke-CiscoCommand $Pipe 'enable' }
    if ($reply -match '(?m)^[A-Za-z0-9_.-]+\([^\r\n)]*\)#[ \t]*\r?$') {
        $reply = Invoke-CiscoCommand $Pipe 'end'
    }
    if ($reply -notmatch '(?m)^[A-Za-z0-9_.-]+#[ \t]*\r?$') {
        throw 'An IOS privileged EXEC prompt (#) is required.'
    }
    Invoke-CiscoCommand $Pipe 'terminal length 0' | Out-Null
    Invoke-CiscoCommand $Pipe 'terminal width 511' | Out-Null
}
