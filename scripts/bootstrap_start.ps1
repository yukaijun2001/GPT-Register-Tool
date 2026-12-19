# One-click bootstrap for a freshly cloned GPT-Register-Tool checkout.
# Called by start.bat at the repository root. Keeps console output ASCII so it
# parses under Windows PowerShell 5.1 without a UTF-8 BOM.
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$Rebuild,
    [switch]$NoBuild,
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Python = Join-Path $RepoRoot "runtime\python\python.exe"
$SmsWorkbenchExe = Join-Path $RepoRoot "dist\net10\SmsWorkbench.exe"
$PowershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
if (-not (Test-Path -LiteralPath $PowershellExe)) { $PowershellExe = "powershell.exe" }

function Write-Step([string]$Message) {
    Write-Host ("[start] " + $Message)
}

function Test-PythonReady {
    if (-not (Test-Path -LiteralPath $Python)) { return $false }
    & $Python -c "import sys, curl_cffi, requests; sys.exit(0 if sys.version_info >= (3, 12) else 1)" 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Test-DotnetSdk([string]$DotnetPath, [string]$RequiredSdk) {
    if (-not $DotnetPath -or -not (Test-Path -LiteralPath $DotnetPath)) { return $false }
    $parts = @($RequiredSdk.Split("."))
    try {
        $lines = @(& $DotnetPath --list-sdks 2>$null)
        if ($LASTEXITCODE -ne 0) { return $false }
        foreach ($line in $lines) {
            if ($line -match "^(\d+)\.(\d+)\.(\d+)") {
                if ([int]$Matches[1] -eq [int]$parts[0] -and
                    [int]$Matches[2] -eq [int]$parts[1] -and
                    [int]$Matches[3] -ge [int]$parts[2]) { return $true }
            }
        }
    } catch { }
    return $false
}

try {
    if ($env:OS -ne "Windows_NT") { throw "start.bat requires Windows 10/11 x64." }
    if (-not [Environment]::Is64BitOperatingSystem) { throw "start.bat requires 64-bit Windows." }
    if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot "chatgpt_phone_reg.py"))) {
        throw ("Repository root not found: " + $RepoRoot)
    }
    Set-Location -LiteralPath $RepoRoot

    # ---- 1. Pinned CPython 3.12 runtime + Python dependencies -------------
    if ($Force -or -not (Test-PythonReady)) {
        Write-Step "Staging pinned CPython 3.12.15 and requirements into runtime\python (first run: several minutes)..."
        $stageScript = Join-Path $RepoRoot "scripts\stage_python_runtime.ps1"
        $stageArgs = @("-NoLogo", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $stageScript, "-RepoRoot", $RepoRoot)
        if (Test-Path -LiteralPath $Python) { $stageArgs += "-Force" }
        & $PowershellExe @stageArgs
        if ($LASTEXITCODE -ne 0) { throw "Python runtime staging failed (exit code $LASTEXITCODE)." }
        if (-not (Test-PythonReady)) { throw "Python runtime is staged but not usable." }
    }
    Write-Step ("Python runtime ready: " + ((& $Python --version 2>&1) -join " "))

    # ---- 2. .NET 10 SDK (needed by SmsWorkbench\build_dotnet.ps1) ---------
    $globalJson = Get-Content -LiteralPath (Join-Path $RepoRoot "global.json") -Raw | ConvertFrom-Json
    $requiredSdk = [string]$globalJson.sdk.version
    $dotnetPath = $null
    foreach ($candidate in @((Join-Path $RepoRoot ".dotnet\dotnet.exe"), (Join-Path $env:ProgramFiles "dotnet\dotnet.exe"))) {
        if (Test-DotnetSdk $candidate $requiredSdk) { $dotnetPath = $candidate; break }
    }
    if (-not $dotnetPath) {
        try {
            $cmd = Get-Command dotnet -ErrorAction Stop
            if (Test-DotnetSdk $cmd.Source $requiredSdk) { $dotnetPath = $cmd.Source }
        } catch { }
    }
    if (-not $dotnetPath) {
        Write-Step "Installing .NET SDK $requiredSdk into .dotnet (first run: ~200 MB)..."
        $installer = Join-Path $env:TEMP "grt-dotnet-install.ps1"
        Invoke-WebRequest -Uri "https://dot.net/v1/dotnet-install.ps1" -OutFile $installer -UseBasicParsing
        & $PowershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $installer -Channel "10.0" -Quality "GA" -DownloadTimeout 7200 -InstallDir (Join-Path $RepoRoot ".dotnet") -NoPath
        if ($LASTEXITCODE -ne 0) { throw "dotnet-install.ps1 failed (exit code $LASTEXITCODE)." }
        $dotnetPath = Join-Path $RepoRoot ".dotnet\dotnet.exe"
        if (-not (Test-DotnetSdk $dotnetPath $requiredSdk)) { throw "A compatible .NET SDK was not installed." }
    }
    $dotnetDir = Split-Path -Parent $dotnetPath
    $env:DOTNET_ROOT = $dotnetDir
    $env:DOTNET_ROOT_X64 = $dotnetDir
    $env:Path = $dotnetDir + ";" + $env:Path
    Write-Step ("dotnet SDK ready: " + ((& $dotnetPath --version 2>&1) -join " "))

    # ---- 3. Build the WPF desktop app (the only supported entrypoint) -----
    if (-not $NoBuild -and ($Rebuild -or -not (Test-Path -LiteralPath $SmsWorkbenchExe))) {
        Write-Step "Building SmsWorkbench via SmsWorkbench\build_dotnet.ps1..."
        & $PowershellExe -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "SmsWorkbench\build_dotnet.ps1")
        if ($LASTEXITCODE -ne 0) { throw "SmsWorkbench build failed (exit code $LASTEXITCODE)." }
    }
    if (-not (Test-Path -LiteralPath $SmsWorkbenchExe)) {
        throw ("SmsWorkbench executable not found: " + $SmsWorkbenchExe)
    }
    Write-Step ("SmsWorkbench executable ready: " + $SmsWorkbenchExe)

    # ---- 4. Create the per-user config shards on first run ----------------
    if (-not $env:GPT_REGISTER_CONFIG_DIR) {
        $configDir = Join-Path $env:LOCALAPPDATA "GPTRegisterTool\config"
    } else {
        $configDir = [Environment]::ExpandEnvironmentVariables($env:GPT_REGISTER_CONFIG_DIR)
    }
    if (-not (Test-Path -LiteralPath (Join-Path $configDir "proxy.json"))) {
        Write-Step ("Initializing config shards in " + $configDir + " ...")
        & $Python -m sms_tool --init-config
        if ($LASTEXITCODE -ne 0) { throw "--init-config failed (exit code $LASTEXITCODE)." }
    }

    # ---- 5. Quick doctor (informational; does not block launching) --------
    $doctorRaw = (& $Python (Join-Path $RepoRoot "chatgpt_phone_reg.py") --doctor --json 2>$null | Out-String)
    try {
        $doctor = $doctorRaw | ConvertFrom-Json
        Write-Step ("doctor: ok=" + $doctor.ok + " failed=" + $doctor.failed + " warned=" + $doctor.warned)
    } catch {
        Write-Step "doctor: no JSON report (run chatgpt_phone_reg.py --doctor for details)"
    }

    # ---- 6. Launch the desktop app ---------------------------------------
    if ($NoLaunch) {
        Write-Step "Bootstrap complete (NoLaunch)."
        exit 0
    }
    Write-Step "Launching SmsWorkbench..."
    $process = Start-Process -FilePath $SmsWorkbenchExe -WorkingDirectory $RepoRoot -PassThru
    Start-Sleep -Seconds 4
    if ($process.HasExited) { throw ("SmsWorkbench exited immediately (exit code " + $process.ExitCode + ").") }
    Write-Step ("SmsWorkbench started (PID " + $process.Id + ").")
    exit 0
}
catch {
    Write-Host ("[start] ERROR: " + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
