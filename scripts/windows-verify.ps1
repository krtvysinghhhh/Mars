#Requires -Version 5.1
<#
.SYNOPSIS
    Reproducible physical Windows acceptance verification script.
    Run on a physical Windows 10/11 desktop to verify mars-core.exe, DPAPI storage,
    ConPTY shell discovery, provider catalog, and packaged artifacts.
#>
$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $RepoRoot

try {
    Write-Host "=== Mars Windows Physical Verification ===" -ForegroundColor Cyan
    Write-Host "OS: $([System.Environment]::OSVersion.VersionString)"
    Write-Host "Arch: $([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture)"
    Write-Host "Dotnet: $(& dotnet --version)"
    Write-Host "Rust: $(& rustc --version)"

    & "$PSScriptRoot\windows-test.ps1" -Configuration Release
    & "$PSScriptRoot\windows-package.ps1" -Arch x64

    $Core = Join-Path $RepoRoot "target\x86_64-pc-windows-msvc\release\mars-core.exe"
    $ProvidersJson = & $Core providers
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($ProvidersJson)) {
        throw "mars-core.exe providers returned invalid output"
    }
    Write-Host "PASS: mars-core.exe providers responded cleanly ($(($ProvidersJson | Measure-Object -Character).Characters) chars)" -ForegroundColor Green
}
finally {
    Pop-Location
}
