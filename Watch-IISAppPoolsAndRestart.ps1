Import-Module WebAdministration

# Configurable threshold
$minimumDownMinutes = 45
$timestampFilePath = "C:\logs\appPoolDownTimestamps.json"

# Log file setup
$logDir = "C:\logs"
$logFile = Join-Path $logDir "AppPoolRestart_$(Get-Date -Format 'yyyyMMdd').log"
if (-not (Test-Path $logDir)) {
    New-Item -Path $logDir -ItemType Directory -Force | Out-Null
}
function Log-Write {
    param([string]$msg)
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "$timestamp - $msg"
    Write-Host $line
    Add-Content -Path $logFile -Value $line
}

# Slack Webhook
$slackWebhook = ""

# Check for norestart file
if (Test-Path "C:\PATH\norestart.txt") {
    $msg = "File 'norestart.txt' exists. Skipping App Pool restart on $env:COMPUTERNAME."
    Log-Write $msg
    $slackPayload = @{ text = ":warning: $msg" } | ConvertTo-Json -Depth 3
    try { Invoke-RestMethod -Uri $slackWebhook -Method Post -Body $slackPayload -ContentType 'application/json' } catch {}
    exit
}

# Load or initialize timestamp tracking
$downTimestamps = @{}
if (Test-Path $timestampFilePath) {
    try {
        $jsonContent = Get-Content $timestampFilePath -Raw
        $tempObject = ConvertFrom-Json $jsonContent
        foreach ($key in $tempObject.PSObject.Properties.Name) {
            $downTimestamps[$key] = [DateTime]::Parse($tempObject.$key).ToLocalTime()
        }
    } catch {
        Log-Write "Failed to read timestamp file: $_"
    }
}

# Get stopped pools
$appPools = Get-ChildItem IIS:\AppPools | Where-Object { $_.state -eq "Stopped" }
$now = Get-Date
$report = @()

foreach ($pool in $appPools) {
    $poolName = $pool.Name
    $initialState = $pool.state
    Log-Write "`nApp Pool: $poolName"
    Log-Write "  Initial State: $initialState"

    # Check if timestamp exists
    if (-not $downTimestamps.ContainsKey($poolName)) {
        $downTimestamps[$poolName] = $now
        Log-Write "  First detected as down now. Waiting $minimumDownMinutes minutes before restart."
        $remaining = $minimumDownMinutes
        Log-Write "  Still waiting: $remaining minute(s) remaining before eligible for restart."
        $report += @("App Pool: $poolName`n  Down for: 0 minute(s)`n  Waiting: $remaining minute(s) before restart.`n")
        continue
    }

    $firstDetected = $downTimestamps[$poolName]
    $minutesDown = ($now - $firstDetected).TotalMinutes

    if ($minutesDown -ge $minimumDownMinutes) {
        try {
            Start-WebAppPool -Name $poolName
            Start-Sleep -Seconds 1
            $updatedPool = Get-Item "IIS:\AppPools\$poolName"
            $finalState = $updatedPool.state
            Log-Write "  Restarted. Final State: $finalState"
            $report += @("App Pool: $poolName`n  Down for: $([math]::Round($minutesDown,1)) minute(s)`n  Restarted.`n  Final State: $finalState`n")
            $downTimestamps.Remove($poolName)
        } catch {
            Log-Write "  Error restarting: $_"
            $report += @("App Pool: $poolName`n  Restart failed: $_`n")
        }
    } else {
        $remaining = [math]::Ceiling($minimumDownMinutes - $minutesDown)
        Log-Write "  First detected as down at: $($firstDetected.ToString('yyyy-MM-dd HH:mm:ss'))"
        Log-Write "  Down for: $([math]::Round($minutesDown, 1)) minute(s)"
        Log-Write "  Still waiting: $remaining minute(s) remaining before eligible for restart."
        $report += @("App Pool: $poolName`n  Down for: $([math]::Round($minutesDown,1)) minute(s)`n  Waiting: $remaining minute(s) before restart.`n")
    }
}

# Clean up timestamps for pools no longer stopped
$stoppedPoolNames = $appPools.Name
$keysToRemove = @($downTimestamps.Keys | Where-Object { $_ -notin $stoppedPoolNames })
foreach ($key in $keysToRemove) {
    $recoveryTime = $now
    $downSince = $downTimestamps[$key]
    $wasDownFor = [math]::Round(($recoveryTime - $downSince).TotalMinutes, 1)
    Log-Write "Cleaning up timestamp for pool no longer stopped: $key"
    Log-Write "  Pool was manually recovered. Was down for: $wasDownFor minute(s)."
    $report += @("App Pool: $key`n  Was manually started before script restart.`n  Downtime duration: $wasDownFor minute(s)`n")
    $downTimestamps.Remove($key)
}

# Save timestamps in local ISO format
$localTimeTimestamps = @{}
foreach ($k in $downTimestamps.Keys) {
    $localTimeTimestamps[$k] = $downTimestamps[$k].ToString("o")  # ISO 8601 local time
}
$localTimeTimestamps | ConvertTo-Json | Set-Content $timestampFilePath -Encoding UTF8

# Send Slack update if any report
if ($report.Count -gt 0) {
    $slackText = "$env:COMPUTERNAME - App Pool Restart Check:`n`n" + ($report -join "`n")
    $message = @{ text = $slackText } | ConvertTo-Json -Depth 3
    try {
        Invoke-RestMethod -Uri $slackWebhook -Method Post -Body $message -ContentType 'application/json'
        Log-Write "Slack notification sent."
    } catch {
        Log-Write "Error sending Slack notification: $_"
    }
} else {
    Log-Write "All app pools are running or not yet eligible for restart."
}
