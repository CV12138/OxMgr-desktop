#Requires -Version 7.2
param(
    [string]$Upstream,
    [switch]$Test,
    [string]$TestRedis,
    [string]$TestMySQL,
    [switch]$PackageOnly,
    [switch]$PrepareOnly
)
$ErrorActionPreference = 'Stop'
& "$PSScriptRoot\rust\build.ps1" @PSBoundParameters
