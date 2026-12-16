<#
.SYNOPSIS
  Pause a background agent while you use another model; resume it automatically.

.DESCRIPTION
  Polls every few seconds.
  PAUSE when
    - a model listed in $PauseModels is loaded on the llama-server router (e.g. a model you chat with by hand), or
    - anything is loaded in Ollama (you are using another model there) - then the router is stopped too,
      so the Ollama model has the RAM/VRAM.
  RESUME when nothing has needed the pause for $ResumeAfterSec seconds: the router is started again and the agent
  is resumed - but only if it was running when the pause started.
  Otherwise it keeps the router running (starts it at boot, restarts it after a crash).

  Edit the CONFIG section. The agent hooks are script blocks: point them at your own agent, service or task.

  Start it OUTSIDE your terminal's process tree (Startup folder, Task Scheduler, or
  Invoke-CimMethod Win32_Process Create ...), otherwise it can die together with the terminal that started it.
#>

# ---------------- CONFIG ----------------
$LlamaExe       = 'C:\llama.cpp\llama-server.exe'
$Preset         = Join-Path $PSScriptRoot '..\router\models.ini'
$Port           = 8090
$PauseModels    = @('qwen4-abliterated-35b-a3b')   # router models whose use pauses the agent
$WatchOllama    = $true                            # any model loaded in Ollama pauses the agent too
$OllamaUrl      = 'http://127.0.0.1:11434'
$PollSec        = 5
$ResumeAfterSec = 60
$StateDir       = $PSScriptRoot

# Is the agent running?
$AgentRunning = { [bool](Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
                         Where-Object { $_.CommandLine -match 'my_agent\.py' }) }
# Stop it (should let current work finish if it can).
$AgentStop    = { Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'my_agent\.py' } |
                  ForEach-Object { Stop-Process -Id $_.ProcessId } }
# Start it again.
$AgentStart   = { Start-Process -FilePath 'C:\my_agent\.venv\Scripts\pythonw.exe' -ArgumentList 'my_agent.py' -WorkingDirectory 'C:\my_agent' }
# Optional: called every poll while paused (e.g. refresh a lock file other tools respect). Leave empty if unused.
$WhilePaused  = { }
$OnResume     = { }
# ----------------------------------------

$Router    = "http://127.0.0.1:$Port"
$Preset    = [IO.Path]::GetFullPath($Preset)
$LlamaArgs = "--models-preset `"$Preset`" --models-max 1 --host 127.0.0.1 --port $Port"
$Flag      = Join-Path $StateDir 'paused.flag'      # content: agent=1 / agent=0
$LogFile   = Join-Path $StateDir 'pause-watcher.log'
$SrvLog    = Join-Path $StateDir 'llama-server.log'

function Log($s) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $s" | Add-Content -Path $LogFile -Encoding utf8 }

$mutex = New-Object System.Threading.Mutex($false, "Global\PauseWatcher_$Port")
if (-not $mutex.WaitOne(0)) { exit }

function Get-OllamaModels {
    if (-not $WatchOllama) { return @() }
    try { @((Invoke-RestMethod "$OllamaUrl/api/ps" -TimeoutSec 5).models | ForEach-Object { $_.name } | Where-Object { $_ }) }
    catch { @() }
}

function Get-ActivePauseModels {
    try {
        @((Invoke-RestMethod "$Router/models" -TimeoutSec 5).data |
          Where-Object { $PauseModels -contains $_.id -and @('loaded', 'loading') -contains $_.status.value } |
          ForEach-Object { $_.id })
    } catch { @() }
}

function Get-RouterProcs {
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match [regex]::Escape($Preset) }
}

function Start-Router {
    if (Get-RouterProcs) { return }
    Log 'starting router'
    Start-Process -FilePath $LlamaExe -ArgumentList $LlamaArgs -WindowStyle Hidden `
        -RedirectStandardError $SrvLog -RedirectStandardOutput "$SrvLog.out" | Out-Null
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep 2
        try { if ((Invoke-RestMethod "$Router/health" -TimeoutSec 3).status -eq 'ok') { Log 'router ready'; return } } catch {}
    }
    Log "WARNING: router did not come up (see $SrvLog)"
}

function Stop-Router {
    $r = @(Get-RouterProcs)
    # the router's model instances are its child processes
    $kids = @(Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
              Where-Object { $r.ProcessId -contains $_.ParentProcessId })
    ($r + $kids) | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    if ($r) { Log 'router stopped' }
    Start-Sleep 2
}

Log "watcher started (router :$Port, pause models: $($PauseModels -join ', '), watch Ollama: $WatchOllama)"
$quietSince = $null
$lastStartTry = [datetime]::MinValue

while ($true) {
    $ollama  = @(Get-OllamaModels)
    $reasons = @(Get-ActivePauseModels) + @($ollama | ForEach-Object { "Ollama: $_" })

    if ($reasons.Count -gt 0) {
        $quietSince = $null
        & $WhilePaused
        if (-not (Test-Path $Flag)) {
            $was = & $AgentRunning
            Log "pause: $($reasons -join ', ') (agent was running: $was)"
            "agent=$([int]$was)" | Set-Content -Path $Flag -Encoding ascii
            if ($was) { & $AgentStop; Start-Sleep 3 }
            if (& $AgentRunning) { Log 'WARNING: agent still running' } else { Log 'agent stopped' }
        }
        if ($ollama.Count -gt 0 -and (Get-RouterProcs)) { Stop-Router }
    }
    elseif (Test-Path $Flag) {
        if (-not $quietSince) { $quietSince = Get-Date }
        if (((Get-Date) - $quietSince).TotalSeconds -ge $ResumeAfterSec) {
            Log 'nothing needs the pause -> resume'
            Start-Router
            & $OnResume
            if ((Get-Content $Flag -Raw) -match 'agent=1' -and -not (& $AgentRunning)) {
                & $AgentStart
                Start-Sleep 5
                if (& $AgentRunning) { Log 'agent resumed' } else { Log 'WARNING: agent did not start' }
            }
            Remove-Item $Flag -Force
            $quietSince = $null
        }
    }
    elseif (-not (Get-RouterProcs) -and ((Get-Date) - $lastStartTry).TotalSeconds -ge 60) {
        $lastStartTry = Get-Date
        Start-Router
    }
    Start-Sleep $PollSec
}
