$ErrorActionPreference = 'Continue'
$root = Join-Path $env:LOCALAPPDATA 'EchoProfile'
New-Item -ItemType Directory -Force -Path $root | Out-Null
$log = Join-Path $root 'mcp-http.log'
$python = Join-Path $env:APPDATA 'uv\tools\echoprofile\Scripts\python.exe'
if (-not (Test-Path $python)) {
  $python = Join-Path $env:LOCALAPPDATA 'uv\tools\echoprofile\Scripts\python.exe'
}
Set-Location $env:USERPROFILE
$env:PYTHONPATH = Join-Path $env:USERPROFILE 'Projects\echoprofile'
$env:ECHOPROFILE_MCP_HOST = '100.98.45.0'
$env:ECHOPROFILE_MCP_PORT = '8757'
$env:ECHOPROFILE_API_URL = 'http://127.0.0.1:8756'
while ($true) {
  while (-not (Get-NetIPAddress -IPAddress '100.98.45.0' -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 5 }
  try {
    $health = Invoke-RestMethod -Uri 'http://100.98.45.0:8757/health' -TimeoutSec 2 -ErrorAction Stop
    if ($health.status -eq 'ok') { Start-Sleep -Seconds 5; continue }
  } catch { }
  Add-Content -Path $log -Value ("[" + (Get-Date -Format o) + "] Starting EchoProfile Extension MCP HTTP bridge on 100.98.45.0:8757")
  $cmdArgs = '/d /s /c ""' + $python + '" -m echoprofile.mcp_http >> "' + $log + '" 2>&1"'
  $p = Start-Process -FilePath $env:ComSpec -ArgumentList $cmdArgs -PassThru -Wait -WindowStyle Hidden
  Add-Content -Path $log -Value ("[" + (Get-Date -Format o) + "] EchoProfile MCP HTTP bridge exited with code " + $p.ExitCode + "; retrying in 10 seconds")
  Start-Sleep -Seconds 10
}
