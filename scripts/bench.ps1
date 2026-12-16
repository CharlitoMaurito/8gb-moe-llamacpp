<#
.SYNOPSIS
  Same prompt, same context size against Ollama or llama-server; prints prompt and generation speed.

.EXAMPLE
  .\bench.ps1 -Mode ollama -Url http://127.0.0.1:11434 -Model qwen4:35b-a3b
  .\bench.ps1 -Mode llama  -Url http://127.0.0.1:8090  -Model qwen4-35b-a3b

  Only one big model should be generating on the machine while you measure.
  The first run includes loading the model; look at the later runs.
#>
param(
    [ValidateSet('ollama', 'llama')] [string] $Mode = 'llama',
    [string] $Url = 'http://127.0.0.1:8090',
    [string] $Model = 'qwen4-35b-a3b',
    [int] $Ctx = 65536,
    [int] $Tokens = 300,
    [int] $Runs = 3
)
$para = 'Fishing for carp on large rivers needs some planning: rod length, line strength, reel size, bait and the spot all matter, and beginners often get these choices wrong. '
$prompt = ($para * 100) + "`n`nBased on the text above, write a detailed ~300-word guide for beginner anglers."
$messages = @(@{ role = 'user'; content = $prompt })

for ($i = 1; $i -le $Runs; $i++) {
    if ($Mode -eq 'ollama') {
        $body = @{ model = $Model; messages = $messages; stream = $false; think = $false
                   options = @{ num_ctx = $Ctx; num_predict = $Tokens; temperature = 0.7; seed = 1 } } | ConvertTo-Json -Depth 6
        $r = Invoke-RestMethod -Uri "$Url/api/chat" -Method Post -ContentType 'application/json' -TimeoutSec 1800 `
                               -Body ([Text.Encoding]::UTF8.GetBytes($body))
        '{0}: prompt {1} tok @ {2:N1} tok/s | gen {3} tok @ {4:N1} tok/s' -f $i, $r.prompt_eval_count,
            ($r.prompt_eval_count / ($r.prompt_eval_duration / 1e9)), $r.eval_count, ($r.eval_count / ($r.eval_duration / 1e9))
    } else {
        # context size is set on the server (-c / ctx-size); cache_prompt=false so every run processes the prompt
        $body = @{ model = $Model; messages = $messages; max_tokens = $Tokens; temperature = 0.7; seed = 1
                   cache_prompt = $false; chat_template_kwargs = @{ enable_thinking = $false } } | ConvertTo-Json -Depth 6
        $r = Invoke-RestMethod -Uri "$Url/v1/chat/completions" -Method Post -ContentType 'application/json' -TimeoutSec 1800 `
                               -Body ([Text.Encoding]::UTF8.GetBytes($body))
        $t = $r.timings
        '{0}: prompt {1} tok @ {2:N1} tok/s | gen {3} tok @ {4:N1} tok/s' -f $i, $t.prompt_n, $t.prompt_per_second,
            $t.predicted_n, $t.predicted_per_second
    }
}
