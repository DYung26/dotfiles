$ErrorActionPreference = 'Continue'
$root = Join-Path $env:LOCALAPPDATA 'EchoProfile'
New-Item -ItemType Directory -Force -Path $root | Out-Null
$log = Join-Path $root 'mcp-http.log'
$repo = Join-Path $env:USERPROFILE 'Projects\echoprofile'
$uv = Join-Path $env:USERPROFILE '.local\bin\uv.exe'
if (-not (Test-Path $uv)) { $uv = 'uv' }
Set-Location $repo
$hostAddress = '100.98.45.0'
$mcpPort = '8757'
$healthUrl = "http://${hostAddress}:${mcpPort}/health"
$env:ECHOPROFILE_MCP_HTTP_HOST = $hostAddress
$env:ECHOPROFILE_MCP_HTTP_PORT = $mcpPort
$env:ECHOPROFILE_API_URL = 'http://127.0.0.1:8756'
while ($true) {
  while (-not (Get-NetIPAddress -IPAddress $hostAddress -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 5 }
  try {
    $health = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 2 -ErrorAction Stop
    if ($health.status -eq 'ok') { Start-Sleep -Seconds 5; continue }
  } catch { }
  Add-Content -Path $log -Value ("[" + (Get-Date -Format o) + "] Starting EchoProfile Extension MCP HTTP bridge on ${hostAddress}:${mcpPort}")
  $cmdArgs = '/d /s /c ""' + $uv + '" run --project "' + $repo + '" python -m echoprofile.mcp_http >> "' + $log + '" 2>&1"'
  $p = Start-Process -FilePath $env:ComSpec -ArgumentList $cmdArgs -PassThru -Wait -WindowStyle Hidden
  Add-Content -Path $log -Value ("[" + (Get-Date -Format o) + "] EchoProfile MCP HTTP bridge exited with code " + $p.ExitCode + "; retrying in 10 seconds")
  Start-Sleep -Seconds 10
}
