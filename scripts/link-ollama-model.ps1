<#
.SYNOPSIS
  Reuse a model pulled with Ollama in llama.cpp, without copying it.

.DESCRIPTION
  Reads the model's Ollama manifest and creates hardlinks to its blobs under GGUF file names llama.cpp accepts:
    - one model layer   -> <Name>.gguf
    - N model layers    -> <Name>-00001-of-0000N.gguf ... (split model; point llama.cpp at the first part)
    - vision projector  -> <Name>.mmproj.gguf
  Hardlinks share the data with the Ollama blob: no extra disk space. They must be on the same drive as the
  Ollama model store; use -Copy otherwise.

.EXAMPLE
  .\link-ollama-model.ps1 -Model qwen4:35b-a3b -OutDir C:\models\gguf
  .\link-ollama-model.ps1 -Model huihui_ai/Qwen4-abliterated:35b-a3b-UD-Q4_K_M -OutDir C:\models\gguf -Name qwen4-abliterated-35b-a3b
#>
param(
    [Parameter(Mandatory)] [string] $Model,
    [Parameter(Mandatory)] [string] $OutDir,
    [string] $Name,
    [string] $OllamaModels = $(if ($env:OLLAMA_MODELS) { $env:OLLAMA_MODELS } else { Join-Path $env:USERPROFILE '.ollama\models' }),
    [switch] $Copy
)
$ErrorActionPreference = 'Stop'

# name[:tag], name may be "model", "namespace/model" or "host/namespace/model"
$tag = 'latest'
$ref = $Model
if ($ref -match '^(.*):([^/:]+)$') { $ref = $Matches[1]; $tag = $Matches[2] }
$parts = $ref.Split('/')
switch ($parts.Count) {
    1 { $hosts = @('registry.ollama.ai', 'ollama.com'); $ns = 'library'; $mn = $parts[0] }
    2 { $hosts = @('registry.ollama.ai', 'ollama.com'); $ns = $parts[0]; $mn = $parts[1] }
    default { $hosts = @($parts[0]); $ns = $parts[1]; $mn = $parts[2] }
}
$candidates = foreach ($h in $hosts) { foreach ($dir in 'manifests', 'manifests-v2') { Join-Path $OllamaModels "$dir\$h\$ns\$mn\$tag" } }
$manifest = $candidates | Where-Object { Test-Path $_ -PathType Leaf } | Select-Object -First 1
if (-not $manifest) { throw "No Ollama manifest found for '$Model'. Looked in:`n  $($candidates -join "`n  ")" }

$layers = (Get-Content $manifest -Raw | ConvertFrom-Json).layers
$blob = { param($l) Join-Path $OllamaModels ('blobs\' + ($l.digest -replace ':', '-')) }
$modelLayers = @($layers | Where-Object { $_.mediaType -eq 'application/vnd.ollama.image.model' })
$projector = $layers | Where-Object { $_.mediaType -eq 'application/vnd.ollama.image.projector' } | Select-Object -First 1
if (-not $modelLayers) { throw "Manifest has no model layer: $manifest" }

if (-not $Name) { $Name = ($mn + '-' + $tag) -replace '[^A-Za-z0-9._-]', '-' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function New-Link($target, $path) {
    if (Test-Path $path) { Write-Host "exists   $path"; return }
    if ($Copy) { Copy-Item $target $path; Write-Host "copied   $path"; return }
    if ([IO.Path]::GetPathRoot((Resolve-Path $OutDir).Path) -ne [IO.Path]::GetPathRoot($target)) {
        throw "Hardlinks only work on the same drive ($target). Use -Copy or an -OutDir on that drive."
    }
    New-Item -ItemType HardLink -Path $path -Target $target | Out-Null
    Write-Host "linked   $path"
}

$n = $modelLayers.Count
$first = $null
for ($i = 0; $i -lt $n; $i++) {
    $file = if ($n -eq 1) { "$Name.gguf" } else { '{0}-{1:D5}-of-{2:D5}.gguf' -f $Name, ($i + 1), $n }
    $path = Join-Path $OutDir $file
    New-Link (& $blob $modelLayers[$i]) $path
    if (-not $first) { $first = $path }
}
$mmproj = $null
if ($projector) {
    $mmproj = Join-Path $OutDir "$Name.mmproj.gguf"
    New-Link (& $blob $projector) $mmproj
}

Write-Host "`nFor router/models.ini:`n"
Write-Host "[$($Name -replace ':', '-')]"
Write-Host "model = $first"
if ($mmproj) { Write-Host "mmproj = $mmproj" }
