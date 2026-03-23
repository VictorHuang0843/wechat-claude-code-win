# wechat-claude-code Windows Service Installer
# Registers the daemon to start automatically on Windows startup via Task Scheduler

param(
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"

$HOME_DIR = $env:USERPROFILE
$PROJECT_DIR = Split-Path -Parent $PSScriptRoot
$TASK_NAME = "wechat-claude-code-auto-start"

function Get-NodePath {
    $nodePath = (Get-Command node -ErrorAction SilentlyContinue).Source
    if (-not $nodePath) {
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

function Install-Service {
    $nodePath = Get-NodePath
    if (-not $nodePath) {
        Write-Error "Node.js not found. Please install Node.js >= 18 first."
        exit 1
    }

    $scriptPath = Join-Path $PROJECT_DIR "dist\main.js"
    if (-not (Test-Path $scriptPath)) {
        Write-Error "Compiled script not found: $scriptPath. Run 'npm run build' first."
        exit 1
    }

    Write-Host "Installing wechat-claude-code service..."
    Write-Host "  Node: $nodePath"
    Write-Host "  Script: $scriptPath"
    Write-Host "  Task: $TASK_NAME"
    Write-Host ""

    # Create Task Scheduler task for auto-start
    $taskAction = New-ScheduledTaskAction -Execute $nodePath -Argument "`"$scriptPath`" start"
    $taskTrigger = New-ScheduledTaskTrigger -AtLogOn
    $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

    # Remove existing task if present
    $existingTask = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
    if ($existingTask) {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
        Write-Host "Removed existing task."
    }

    # Register new task
    Register-ScheduledTask -TaskName $TASK_NAME -Action $taskAction -Trigger $taskTrigger -Settings $taskSettings -Description "WeChat Claude Code Bridge - Auto Start at Logon" | Out-Null

    Write-Host ""
    Write-Host "Service installed successfully!"
    Write-Host ""
    Write-Host "The daemon will start automatically when you log in."
    Write-Host ""
    Write-Host "To start now: npm run daemon:win -- start"
}

function Uninstall-Service {
    Write-Host "Uninstalling wechat-claude-code service..."

    $existingTask = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
    if ($existingTask) {
        Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
        Write-Host "Removed Task Scheduler task: $TASK_NAME"
    } else {
        Write-Host "No Task Scheduler task found."
    }

    Write-Host ""
    Write-Host "Service uninstalled. The daemon will no longer auto-start on login."
    Write-Host "To stop the running daemon: npm run daemon:win -- stop"
}

# Main
if ($Uninstall) {
    Uninstall-Service
} else {
    Install-Service
}
