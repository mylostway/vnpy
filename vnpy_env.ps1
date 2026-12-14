#requires -Version 5.1
# VeighNa / vnpy bootstrap script for Windows PowerShell.
#
# It uses uv to manage a Python interpreter and a virtual environment inside
# the project directory. It does not modify PowerShell profiles and does not
# activate any environment in the current shell.
#
# Commands:
#   .\vnpy_env.ps1              Bootstrap if needed, then launch VeighNa Trader
#   .\vnpy_env.ps1 install      Bootstrap/update environment only
#   .\vnpy_env.ps1 run          Launch examples/veighna_trader/run.py
#   .\vnpy_env.ps1 python -V    Run Python from the isolated environment
#   .\vnpy_env.ps1 update       Force rebuild and reinstall dependencies
#   .\vnpy_env.ps1 info         Show environment paths and status
#   .\vnpy_env.ps1 help         Show help
#
# Overridable environment variables:
#   VNPY_PYTHON_VERSION     Default comes from .python-version, otherwise 3.13
#   VNPY_UV_ENV_DIR         Default "<project directory>\.venv"
#   UV_BIN                  Path to an existing uv executable
#   VNPY_EXTRAS             Optional vnpy extras, e.g. alpha or dev
#   VNPY_EXT_PACKAGES       Extra VeighNa packages, space separated; empty skips all
#   VNPY_TA_LIB_INDEX       Extra package index, default https://pypi.vnpy.com
#   VNPY_RUN_SCRIPT         Launch script path
#   VNPY_FORCE_INSTALL      Non-empty value forces environment rebuild

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Get-EnvValue {
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Default
    )

    $value = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }
    return $value
}

$ProjectDir = $PSScriptRoot
$PythonVersionFile = Join-Path $ProjectDir ".python-version"
$EnvDir = Get-EnvValue -Name "VNPY_UV_ENV_DIR" -Default (Join-Path $ProjectDir ".venv")
$MachineId = [Environment]::MachineName
$MarkerFile = Join-Path $EnvDir ".vnpy-uv-marker"
$TaLibIndex = Get-EnvValue -Name "VNPY_TA_LIB_INDEX" -Default "https://pypi.vnpy.com"
$RunScript = Get-EnvValue -Name "VNPY_RUN_SCRIPT" -Default (Join-Path $ProjectDir "examples\veighna_trader\run.py")
$SettingFile = Join-Path $ProjectDir "vnpy\trader\setting.py"
$DataPackage = "vnpy_tushare"
$UvInstallUrl = "https://astral.sh/uv/install.ps1"

$script:UV = $null
$script:EnvPython = Join-Path $EnvDir "Scripts\python.exe"

function Write-Log {
    param([string] $Message)
    Write-Host "[vnpy-env] $Message"
}

function Write-WarnLog {
    param([string] $Message)
    Write-Host "[vnpy-env] WARN: $Message" -ForegroundColor Yellow
}

function Stop-WithError {
    param([string] $Message)
    Write-Host "[vnpy-env] ERROR: $Message" -ForegroundColor Red
    exit 1
}

function Get-LastExitCode {
    if (Test-Path -Path Variable:LASTEXITCODE) {
        return [int] $LASTEXITCODE
    }
    return 0
}

function Assert-LastExitCode {
    $code = Get-LastExitCode
    if ($code -ne 0) {
        throw "Command failed with exit code $code"
    }
}

function Write-TextNoBom {
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [string] $Text
    )

    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}

function Resolve-Uv {
    $configured = [Environment]::GetEnvironmentVariable("UV_BIN")
    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        if (-not (Test-Path -LiteralPath $configured)) {
            throw "UV_BIN does not exist: $configured"
        }
        $script:UV = $configured
        return
    }

    $command = Get-Command uv -ErrorAction SilentlyContinue
    if ($command) {
        $script:UV = $command.Source
        return
    }

    $localBin = Join-Path $HOME ".local\bin"
    $candidates = @(
        (Join-Path $localBin "uv.exe"),
        (Join-Path $localBin "uv")
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            $script:UV = $candidate
            return
        }
    }

    $script:UV = $null
}

function Install-Uv {
    Write-Log "uv not found; installing uv without changing shell profile"

    $oldValue = [Environment]::GetEnvironmentVariable("UV_NO_MODIFY_PATH")
    try {
        [Environment]::SetEnvironmentVariable("UV_NO_MODIFY_PATH", "1", "Process")
        $installer = Invoke-RestMethod -Uri $UvInstallUrl
        Invoke-Expression $installer
    }
    finally {
        if ($null -eq $oldValue) {
            [Environment]::SetEnvironmentVariable("UV_NO_MODIFY_PATH", $null, "Process")
        }
        else {
            [Environment]::SetEnvironmentVariable("UV_NO_MODIFY_PATH", $oldValue, "Process")
        }
    }

    Resolve-Uv
    if (-not $script:UV) {
        throw "uv was installed but could not be found. Set UV_BIN and retry."
    }

    Write-Log "uv installed: $script:UV"
}

function Ensure-Uv {
    Resolve-Uv
    if (-not $script:UV) {
        Install-Uv
    }
}

function Read-PythonVersion {
    $configured = [Environment]::GetEnvironmentVariable("VNPY_PYTHON_VERSION")
    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        return $configured.Trim()
    }

    if (Test-Path -LiteralPath $PythonVersionFile) {
        $value = (Get-Content -LiteralPath $PythonVersionFile -Raw).Trim()
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            return $value
        }
    }

    Write-TextNoBom -Path $PythonVersionFile -Text "3.13`n"
    Write-Log "Created $PythonVersionFile with Python 3.13"
    return "3.13"
}

function Get-ExtPackages {
    $raw = [Environment]::GetEnvironmentVariable("VNPY_EXT_PACKAGES")
    if ($null -eq $raw) {
        return @(
            "vnpy_sqlite",
            "vnpy_ctp",
            "vnpy_ctastrategy",
            "vnpy_ctabacktester",
            "vnpy_datamanager"
        )
    }

    if ([string]::IsNullOrWhiteSpace($raw)) {
        return @()
    }

    return @($raw -split "\s+" | Where-Object { $_ })
}

function Get-PyProjectSha {
    $pyproject = Join-Path $ProjectDir "pyproject.toml"
    if (-not (Test-Path -LiteralPath $pyproject)) {
        throw "pyproject.toml not found: $pyproject"
    }

    $hash = (Get-FileHash -LiteralPath $pyproject -Algorithm SHA256).Hash
    return $hash.Substring(0, 12).ToLowerInvariant()
}

function Get-MarkerText {
    param(
        [Parameter(Mandatory = $true)] [string] $PythonVersion,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Extras,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [string[]] $ExtPackages
    )

    $lines = @(
        "python=$PythonVersion",
        "machine=$MachineId",
        "project=$ProjectDir",
        "pyproject_sha=$(Get-PyProjectSha)",
        "extras=$Extras",
        "packages=$($ExtPackages -join ' ')"
    )

    return ($lines -join "`n")
}

function Get-PythonInstallDir {
    $configured = [Environment]::GetEnvironmentVariable("UV_PYTHON_INSTALL_DIR")
    if (-not [string]::IsNullOrWhiteSpace($configured)) {
        return $configured
    }

    $oldPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $lines = @(& $script:UV python dir 2>&1 | ForEach-Object { $_.ToString() })
        if ($lines.Count -gt 0) {
            return $lines[$lines.Count - 1].Trim()
        }
    }
    finally {
        $ErrorActionPreference = $oldPreference
    }
    return ""
}

function Resolve-ExactPython {
    param(
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $InstallDir
    )

    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        return $null
    }

    if ($Version -match '^\d+\.\d+\.\d+') {
        $pattern = "cpython-$Version-*"
    }
    else {
        $pattern = "cpython-$Version.*-*"
    }

    $directories = @(
        Get-ChildItem -LiteralPath $InstallDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like $pattern } |
            Sort-Object Name -Descending
    )

    foreach ($dir in $directories) {
        foreach ($relative in @("python.exe", "bin\python3.exe", "bin\python.exe", "bin\python3", "bin\python")) {
            $candidate = Join-Path $dir.FullName $relative
            if (Test-Path -LiteralPath $candidate) {
                return $candidate
            }
        }
    }
    return $null
}

function Ensure-ManagedPython {
    param([Parameter(Mandatory = $true)] [string] $Version)

    $installDir = Get-PythonInstallDir
    $oldPreference = $ErrorActionPreference

    try {
        $ErrorActionPreference = "Continue"
        & $script:UV python install $Version --no-bin 2>&1 | Out-Null
        $code = Get-LastExitCode
    }
    finally {
        $ErrorActionPreference = $oldPreference
    }

    if ($code -eq 0) {
        $script:PythonSpec = $Version
        return
    }

    try {
        $ErrorActionPreference = "Continue"
        & $script:UV python install $Version 2>&1 | Out-Null
        $code = Get-LastExitCode
    }
    finally {
        $ErrorActionPreference = $oldPreference
    }

    if ($code -eq 0) {
        $script:PythonSpec = $Version
        return
    }

    $exactPython = Resolve-ExactPython -Version $Version -InstallDir $installDir
    if ($exactPython) {
        $script:PythonSpec = $exactPython
        Write-WarnLog "uv could not create the Python minor version link; using exact interpreter: $exactPython"
        return
    }

    throw "uv python install failed and no exact Python interpreter was found"
}

function Test-DataDependency {
    if (-not (Test-Path -LiteralPath $script:EnvPython)) {
        return $false
    }

    $oldPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & $script:EnvPython -c "import vnpy_tushare" 2>&1 | Out-Null
        $code = Get-LastExitCode
    }
    finally {
        $ErrorActionPreference = $oldPreference
    }

    return ($code -eq 0)
}

function Ensure-DataDependency {
    if (Test-DataDependency) {
        return
    }

    Write-Log "Installing data dependency: $DataPackage"
    & $script:UV pip install --python $EnvDir --extra-index-url $TaLibIndex $DataPackage
    Assert-LastExitCode
}

function Ensure-Environment {
    Ensure-Uv

    $pythonVersion = Read-PythonVersion
    $extras = Get-EnvValue -Name "VNPY_EXTRAS" -Default ""
    $extPackages = Get-ExtPackages
    $expectedMarker = Get-MarkerText -PythonVersion $pythonVersion -Extras $extras -ExtPackages $extPackages
    $force = -not [string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable("VNPY_FORCE_INSTALL"))

    if ((-not $force) -and (Test-Path -LiteralPath $script:EnvPython) -and (Test-Path -LiteralPath $MarkerFile)) {
        $actualMarker = [System.IO.File]::ReadAllText($MarkerFile).Replace("`r`n", "`n").TrimEnd("`n")
        if ($actualMarker -eq $expectedMarker) {
            Ensure-DataDependency
            Write-Log "Environment is ready: $EnvDir"
            return
        }
    }

    Write-Log "Python version: $pythonVersion"
    Write-Log "Environment directory: $EnvDir"

    Ensure-ManagedPython -Version $pythonVersion

    if (Test-Path -LiteralPath $EnvDir) {
        Write-Log "Environment config changed; recreating virtual environment"
        & $script:UV venv $EnvDir --python $script:PythonSpec --clear
    }
    else {
        Write-Log "Creating project virtual environment"
        & $script:UV venv $EnvDir --python $script:PythonSpec
    }
    Assert-LastExitCode

    if (-not (Test-Path -LiteralPath $script:EnvPython)) {
        throw "Virtual environment creation failed: $script:EnvPython not found"
    }

    $projectSpec = $ProjectDir
    if (-not [string]::IsNullOrWhiteSpace($extras)) {
        $projectSpec = "$ProjectDir[$extras]"
    }

    Write-Log "Installing vnpy core dependencies and local project"
    & $script:UV pip install --python $EnvDir --extra-index-url $TaLibIndex -e $projectSpec
    Assert-LastExitCode

    if ($extPackages.Count -gt 0) {
        Write-Log "Installing VeighNa extensions: $($extPackages -join ' ')"
        & $script:UV pip install --python $EnvDir --extra-index-url $TaLibIndex @extPackages
        Assert-LastExitCode
    }

    Ensure-DataDependency

    Write-TextNoBom -Path $MarkerFile -Text ($expectedMarker + "`n")
    Write-Log "Environment initialized"
}

function Show-Info {
    Ensure-Uv
    $pythonVersion = Read-PythonVersion

    Write-Log "Project dir: $ProjectDir"
    Write-Log "Python version: $pythonVersion"
    Write-Log "uv executable: $script:UV"
    Write-Log "Environment dir: $EnvDir"
    Write-Log "Environment Python: $script:EnvPython"
    Write-Log "Launch script: $RunScript"
    Write-Log "Initialized: $(Test-Path -LiteralPath $MarkerFile)"
}

function Show-Help {
    @"
Usage: .\vnpy_env.ps1 [command] [args...]

Commands:
  run       Bootstrap if needed, then launch VeighNa Trader (default)
  install   Bootstrap/update environment only
  update    Force rebuild and reinstall dependencies
  python    Run Python from the isolated environment
  info      Show environment paths and status
  help      Show this help

Examples:
  .\vnpy_env.ps1
  .\vnpy_env.ps1 install
  .\vnpy_env.ps1 python -V
  .\vnpy_env.ps1 update

Notes:
  - Virtual environment is stored in the project directory: $EnvDir
  - This script does not modify PowerShell profiles.
  - This script does not activate the environment in the current shell.
"@
}

$Command = "run"
$Rest = @()

if ($args.Count -gt 0) {
    $Command = [string] $args[0]
}
if ($args.Count -gt 1) {
    $Rest = @($args[1..($args.Count - 1)])
}

try {
    switch ($Command.ToLowerInvariant()) {
        "run" {
            Ensure-Environment
            if (-not (Test-Path -LiteralPath $RunScript)) {
                throw "Launch script not found: $RunScript"
            }
            Write-Log "Launching VeighNa Trader"
            & $script:EnvPython $RunScript @Rest
            exit (Get-LastExitCode)
        }
        "start" {
            Ensure-Environment
            if (-not (Test-Path -LiteralPath $RunScript)) {
                throw "Launch script not found: $RunScript"
            }
            Write-Log "Launching VeighNa Trader"
            & $script:EnvPython $RunScript @Rest
            exit (Get-LastExitCode)
        }
        "install" {
            Ensure-Environment
        }
        "bootstrap" {
            Ensure-Environment
        }
        "update" {
            [Environment]::SetEnvironmentVariable("VNPY_FORCE_INSTALL", "1", "Process")
            Ensure-Environment
        }
        "rebuild" {
            [Environment]::SetEnvironmentVariable("VNPY_FORCE_INSTALL", "1", "Process")
            Ensure-Environment
        }
        "python" {
            Ensure-Environment
            & $script:EnvPython @Rest
            exit (Get-LastExitCode)
        }
        "py" {
            Ensure-Environment
            & $script:EnvPython @Rest
            exit (Get-LastExitCode)
        }
        "info" {
            Show-Info
        }
        "status" {
            Show-Info
        }
        "help" {
            Show-Help
        }
        "-h" {
            Show-Help
        }
        "--help" {
            Show-Help
        }
        default {
            throw "Unknown command: $Command. Use .\vnpy_env.ps1 help"
        }
    }
}
catch {
    Write-Host "[vnpy-env] ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    Write-Host "[vnpy-env] Remember to configure the datafeed node in $SettingFile before starting VeighNa Trader." -ForegroundColor Cyan
}
