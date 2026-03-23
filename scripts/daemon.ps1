# wechat-claude-code Windows daemon manager
# Supports: Windows (Task Scheduler + nohup equivalent via Start-Process)

param(
    [Parameter(Position = 0)]
    [ValidateSet("start", "stop", "restart", "status", "logs")]
    [string]$Command = ""
)

$ErrorActionPreference = "Stop"

# =============================================================================
# Configuration
# =============================================================================

$HOME_DIR = $env:USERPROFILE
$DATA_DIR = Join-Path $HOME_DIR ".wechat-claude-code"
$PROJECT_DIR = Split-Path -Parent $PSScriptRoot
$SERVICE_NAME = "wechat-claude-code"
$TASK_NAME = "wechat-claude-code-auto-start"
$PID_FILE = Join-Path $DATA_DIR "wechat-claude-code.pid"
$LOG_DIR = Join-Path $DATA_DIR "logs"

# =============================================================================
# Helper Functions
# =============================================================================

function Get-NodePath {
    $nodePath = (Get-Command node -ErrorAction SilentlyContinue).Source
    if (-not $nodePath) {
        # Try common Node.js locations
        $commonPaths = @(
            "C:\Program Files\nodejs\node.exe",
            "${env:ProgramFiles}\nodejs\node.exe",
            "$env:APPDATA\npm\node.exe"
        )
        foreach ($path in $commonPaths) {
            if (Test-Path $path) {
                $nodePath = $path
                break
            }
        }
    }
    return $nodePath
}

function Ensure-DataDir {
    if (-not (Test-Path $DATA_DIR)) {
        New-Item -ItemType Directory -Path $DATA_DIR -Force | Out-Null
    }
    if (-not (Test-Path $LOG_DIR)) {
        New-Item -ItemType Directory -Path $LOG_DIR -Force | Out-Null
    }
}

function Get-CurrentPid {
    if (Test-Path $PID_FILE) {
        $content = Get-Content $PID_FILE -Raw -ErrorAction SilentlyContinue
        if ($content -match '^\d+$') {
            return [int]$content.Trim()
        }
    }
    return $null
}

function Remove-StalePid {
    if (Test-Path $PID_FILE) {
        Remove-Item $PID_FILE -Force -ErrorAction SilentlyContinue
    }
}

function Test-ProcessRunning {
    param([int]$ProcessId)
    if ($ProcessId -eq 0 -or $ProcessId -eq $null) { return $false }
    try {
        $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        return $null -ne $process
    } catch {
        return $false
    }
}

# =============================================================================
# Task Scheduler Functions (for auto-start on boot)
# =============================================================================

function Register-TaskSchedulerTask {
    param([string]$NodePath, [string]$ScriptPath)

    try {
        $taskAction = New-ScheduledTaskAction -Execute $NodePath -Argument "`"$ScriptPath`" start"
        $taskTrigger = New-ScheduledTaskTrigger -AtLogOn
        $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

        $existingTask = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
        if ($existingTask) {
            Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
        }

        Register-ScheduledTask -TaskName $TASK_NAME -Action $taskAction -Trigger $taskTrigger -Settings $taskSettings -Description "WeChat Claude Code Bridge - Auto Start" -ErrorAction Stop | Out-Null
        Write-Host "Registered Task Scheduler task: $TASK_NAME"
    } catch {
        Write-Host "Warning: Could not register Task Scheduler task (may need admin privileges)"
        Write-Host "The daemon will not auto-start on boot, but you can still use it manually."
    }
}

function Unregister-TaskSchedulerTask {
    $existingTask = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
    if ($existingTask) {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
        Write-Host "Unregistered Task Scheduler task: $TASK_NAME"
    }
}

# =============================================================================
# Daemon Operations
# =============================================================================

function Start-Daemon {
    $nodePath = Get-NodePath
    if (-not $nodePath) {
        throw "Node.js not found. Please install Node.js >= 18"
    }

    $currentPid = Get-CurrentPid
    if ($currentPid -and (Test-ProcessRunning -ProcessId $currentPid)) {
        Write-Host "Already running (PID: $currentPid)"
        return
    }

    Ensure-DataDir

    $scriptPath = Join-Path $PROJECT_DIR "dist\main.js"
    if (-not (Test-Path $scriptPath)) {
        throw "Compiled script not found: $scriptPath. Run 'npm run build' first."
    }

    # Use Start-Process with -NoNewWindow and redirect output
    $stdoutLog = Join-Path $LOG_DIR "stdout.log"
    $stderrLog = Join-Path $LOG_DIR "stderr.log"

    # Start the process
    $processInfo = Start-Process -FilePath $nodePath -ArgumentList "`"$scriptPath`"", "start" -WorkingDirectory $PROJECT_DIR -PassThru -NoNewWindow -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog

    # Give it a moment to start
    Start-Sleep -Milliseconds 500

    if (Test-ProcessRunning -ProcessId $processInfo.Id) {
        $processInfo.Id | Set-Content $PID_FILE -NoNewline
        Write-Host "Started wechat-claude-code daemon (PID: $($processInfo.Id))"
        Write-Host "Logs: $stdoutLog"
    } else {
        throw "Failed to start daemon process"
    }

    # Register auto-start task
    Register-TaskSchedulerTask -NodePath $nodePath -ScriptPath $scriptPath
}

function Stop-Daemon {
    $currentPid = Get-CurrentPid

    if (-not $currentPid) {
        Write-Host "Not running (no PID file)"
        # Try to find by process name anyway
        $processes = Get-Process -Name "node" -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -like "*main.js*start*" -or $_.CommandLine -like "*wechat-claude-code*"
        }
        if ($processes) {
            $currentPid = $processes[0].Id
        }
    }

    if ($currentPid -and (Test-ProcessRunning -ProcessId $currentPid)) {
        Stop-Process -Id $currentPid -Force -ErrorAction SilentlyContinue

        # Wait for process to stop
        $attempts = 0
        while ((Test-ProcessRunning -ProcessId $currentPid) -and $attempts -lt 10) {
            Start-Sleep -Seconds 1
            $attempts++
        }

        # Force kill if still running
        if (Test-ProcessRunning -ProcessId $currentPid) {
            Stop-Process -Id $currentPid -Force -ErrorAction SilentlyContinue
        }

        Write-Host "Stopped wechat-claude-code daemon (PID: $currentPid)"
    } else {
        Write-Host "Not running"
    }

    Remove-StalePid
    Unregister-TaskSchedulerTask
}

function Get-DaemonStatus {
    $currentPid = Get-CurrentPid

    if ($currentPid -and (Test-ProcessRunning -ProcessId $currentPid)) {
        Write-Host "Running (PID: $currentPid)"

        # Show some additional info
        try {
            $process = Get-Process -Id $currentPid -ErrorAction SilentlyContinue
            if ($process) {
                $startTime = $process.StartTime
                if ($startTime) {
                    Write-Host "Started: $startTime"
                }
            }
        } catch {}

        return
    }

    # Check if process exists but PID file is stale
    $processes = Get-Process -Name "node" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -like "*main.js*start*" -or $_.CommandLine -like "*wechat-claude-code*"
    }

    if ($processes) {
        Write-Host "Running (PID: $($processes[0].Id)) - stale PID file"
        return
    }

    Write-Host "Not running"
    Remove-StalePid
}

function Show-DaemonLogs {
    Ensure-DataDir

    $stdoutLog = Join-Path $LOG_DIR "stdout.log"
    $stderrLog = Join-Path $LOG_DIR "stderr.log"

    # Find most recent bridge log
    $bridgeLogs = Get-ChildItem -Path $LOG_DIR -Filter "bridge-*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1

    if ($bridgeLogs) {
        Write-Host "=== $($bridgeLogs.Name) ==="
        Get-Content $bridgeLogs.FullName -Tail 100
    }

    if (Test-Path $stdoutLog) {
        Write-Host ""
        Write-Host "=== stdout.log ==="
        Get-Content $stdoutLog -Tail 30
    }

    if (Test-Path $stderrLog) {
        Write-Host ""
        Write-Host "=== stderr.log ==="
        Get-Content $stderrLog -Tail 30
    }

    if (-not $bridgeLogs -and -not (Test-Path $stdoutLog) -and -not (Test-Path $stderrLog)) {
        Write-Host "No logs found"
    }
}

function Restart-Daemon {
    Stop-Daemon
    Start-Sleep -Seconds 2
    Start-Daemon
}

# =============================================================================
# Main Dispatcher
# =============================================================================

switch ($Command) {
    "start"   { Start-Daemon }
    "stop"    { Stop-Daemon }
    "restart" { Restart-Daemon }
    "status"  { Get-DaemonStatus }
    "logs"    { Show-DaemonLogs }
    default {
        Write-Host "Usage: daemon.ps1 {start|stop|restart|status|logs}"
        Write-Host "Platform: Windows (Task Scheduler)"
        exit 1
    }
}
