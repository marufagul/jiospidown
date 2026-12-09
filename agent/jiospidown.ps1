param(
  [int]$Port = 9080,
  [switch]$Dns,
  [switch]$OpenBrowser
)
$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ArgsList = @("$Here\index.mjs", "--port", "$Port")
if ($Dns) { $ArgsList += "--dns" }
$ArgsList += $args

if ($OpenBrowser) {
  Start-Job -ScriptBlock { param($p) Start-Sleep -Seconds 2; Start-Process "http://127.0.0.1:$p/" } -ArgumentList $Port | Out-Null
}
& node @ArgsList
