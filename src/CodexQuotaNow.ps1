param(
    [string] $CodexCommand = "codex",
    [int] $TimeoutSeconds = 20,
    [switch] $Json
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path $PSScriptRoot "CodexQuotaCore.psm1"
Import-Module $modulePath -Force

$quota = Get-CodexQuota -CodexCommand $CodexCommand -TimeoutSeconds $TimeoutSeconds

if ($Json) {
    $quota | ConvertTo-Json -Depth 100
} else {
    Format-CodexQuotaText -Quota $quota
}

if ($quota.ok) {
    exit 0
}

exit 1
