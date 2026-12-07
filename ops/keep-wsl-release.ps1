param(
    [Parameter(Mandatory)][string]$Adb,
    [Parameter(Mandatory)][string]$BoardSerial,
    [string]$Distro = 'Ubuntu',
    [string]$StateDirectory = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'
$wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
$log = Join-Path $StateDirectory 'supervisor.log'

function Write-State([string]$Message) {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) $Message"
}

function Invoke-Adb([string[]]$Arguments) {
    # Windows PowerShell 5 wraps native stderr as PowerShell errors.
    $ErrorActionPreference = 'Continue'
    $output = @(& $Adb @Arguments 2>$null)
    @{ ExitCode = $LASTEXITCODE; Output = $output }
}

$keepAlive = $null
$previous = ''
while ($true) {
    if ($null -eq $keepAlive -or $keepAlive.HasExited) {
        $keepAlive = Start-Process -FilePath $wsl -ArgumentList @(
            '--distribution', $Distro, '--exec', '/usr/bin/sleep', 'infinity'
        ) -WindowStyle Hidden -PassThru
        Write-State 'Started the WSL keepalive.'
    }

    $current = 'K3 ADB transport is unavailable.'
    $forward = Invoke-Adb -Arguments @('forward', '--list')
    if ($forward.ExitCode -eq 0) {
        $port = @($forward.Output | Where-Object { $_ -match '\s+tcp:2222\s+' })
        if ($port -contains "$BoardSerial tcp:2222 tcp:22") {
            $current = 'K3 SSH forwarding is ready.'
        } elseif ($port.Count -gt 0) {
            $current = 'Port 2222 belongs to a different ADB forward.'
        } else {
            $restore = Invoke-Adb -Arguments @('-s', $BoardSerial, 'forward', '--no-rebind', 'tcp:2222', 'tcp:22')
            if ($restore.ExitCode -eq 0) { $current = 'K3 SSH forwarding is ready.' }
        }
    }
    if ($current -ne $previous) {
        Write-State $current
        $previous = $current
    }
    Start-Sleep -Seconds 30
}
