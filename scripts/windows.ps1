#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the native Mars Windows application (shared Rust mars-core.exe + WinUI 3 / .NET 8 frontend).
#>
[CmdletBinding()]
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release",
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    [switch]$SkipRust,
    [switch]$SkipFrontend
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $RepoRoot

try {
    $RustTarget = if ($Arch -eq "arm64") { "aarch64-pc-windows-msvc" } else { "x86_64-pc-windows-msvc" }
    $Rid = "win-$Arch"

    if (-not $SkipRust) {
        Write-Host "==> Building mars-core ($RustTarget, $Configuration)..." -ForegroundColor Cyan
        $cargoArgs = @("build", "--locked", "--target", $RustTarget)
        if ($Configuration -eq "Release") { $cargoArgs += "--release" }
        & cargo @cargoArgs
        if ($LASTEXITCODE -ne 0) { throw "cargo build failed with exit code $LASTEXITCODE" }
    }

    $RustProfile = $Configuration.ToLowerInvariant()
    $CoreExe = Join-Path $RepoRoot "target\$RustTarget\$RustProfile\mars-core.exe"
    if (-not (Test-Path $CoreExe)) {
        throw "Expected mars-core.exe not found at $CoreExe"
    }

    # Bundle mars-core.exe alongside the WinUI 3 output.
    $BundleDir = Join-Path $RepoRoot "windows\Mars.App\Assets\Bin"
    New-Item -ItemType Directory -Force -Path $BundleDir | Out-Null
    Copy-Item -Force $CoreExe (Join-Path $BundleDir "mars-core.exe")

    if (-not $SkipFrontend) {
        Write-Host "==> Building Mars Windows solution ($Configuration, $Rid)..." -ForegroundColor Cyan
        & dotnet build "windows\Mars.sln" -c $Configuration -p:Platform=$Arch
        if ($LASTEXITCODE -ne 0) { throw "dotnet build failed with exit code $LASTEXITCODE" }
    }

    Write-Host "==> Mars Windows build complete ($Configuration / $Arch)." -ForegroundColor Green
}
finally {
    Pop-Location
}
