#Requires -Version 5.1
<#
.SYNOPSIS
    Runs shared Rust tests and C#/.NET Windows tests for Mars.
#>
[CmdletBinding()]
param(
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Release",
    [switch]$SkipRust,
    [switch]$SkipDotnet
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
Push-Location $RepoRoot

try {
    if (-not $SkipRust) {
        Write-Host "==> Running Rust fmt, clippy, and unit/integration tests..." -ForegroundColor Cyan
        & cargo fmt --check
        if ($LASTEXITCODE -ne 0) { throw "cargo fmt --check failed" }
        & cargo clippy --all-targets -- -D warnings
        if ($LASTEXITCODE -ne 0) { throw "cargo clippy failed" }
        & cargo test --locked
        if ($LASTEXITCODE -ne 0) { throw "cargo test failed" }
    }

    if (-not $SkipDotnet) {
        Write-Host "==> Running .NET Mars.Core & protocol tests..." -ForegroundColor Cyan
        & dotnet test "windows\Mars.App.Tests\Mars.App.Tests.csproj" -c $Configuration --verbosity normal
        if ($LASTEXITCODE -ne 0) { throw "dotnet test failed" }
    }

    Write-Host "==> All Windows automated tests passed." -ForegroundColor Green
}
finally {
    Pop-Location
}
