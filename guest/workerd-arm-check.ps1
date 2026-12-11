# Runs on arm01. workerd publishes no windows-arm64 build, so the question is
# whether the x64 build runs under Windows on Arm (Prism) emulation.
$ErrorActionPreference = 'Continue'
$env:Path = "$env:ProgramFiles\nodejs;$env:Path"
$dir = Join-Path $env:TEMP 'workerd-check'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Set-Location $dir

"arch: $env:PROCESSOR_ARCHITECTURE"
"node: $(node --version) ($(node -p process.arch))"
& npm.cmd init -y | Out-Null
& npm.cmd install workerd 2>&1 | Select-Object -Last 3
# Force the x64 binary package in, ignoring the cpu filter.
& npm.cmd install '@cloudflare/workerd-windows-64' --force --cpu=x64 2>&1 | Select-Object -Last 3

$exe = Get-ChildItem $dir -Recurse -Filter workerd.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $exe) { 'WORKERD_RESULT: no workerd.exe installed'; return }
$out = & $exe.FullName --version 2>&1
"workerd --version -> $out (exit $LASTEXITCODE)"
if ($LASTEXITCODE -eq 0) { 'WORKERD_RESULT: x64 build runs under emulation' } else { 'WORKERD_RESULT: x64 build fails' }
