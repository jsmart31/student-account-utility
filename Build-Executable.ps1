#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Source = "$PSScriptRoot\src\StudentAccountUtility.ps1",
    [string]$Output = "$PSScriptRoot\dist\StudentAccountUtility.exe"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$outputDirectory = Split-Path -Parent $Output
if (-not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -ItemType Directory -Path $outputDirectory | Out-Null
}

if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
    throw "Source script not found: $Source"
}

if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Write-Host 'Installing PS2EXE for the current user...'
    Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber
}

Import-Module ps2exe -ErrorAction Stop

Invoke-PS2EXE `
    -InputFile $Source `
    -OutputFile $Output `
    -NoConsole `
    -STA `
    -Title 'Student Account Lifecycle Utility' `
    -Product 'Student Account Lifecycle Utility' `
    -Company 'jsmart31' `
    -Description 'Validates, disables, and moves approved student Active Directory accounts.' `
    -Version '1.0.0.0' `
    -RequireAdmin:$false

Write-Host "Built: $Output"
Write-Host 'This build is intentionally unsigned.'
