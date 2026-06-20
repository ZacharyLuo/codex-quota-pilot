function Get-CodexResolvedCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string] $CodexCommand
    )

    $explicit = -not ([string]::IsNullOrWhiteSpace($CodexCommand) -or $CodexCommand -eq "codex" -or $CodexCommand -eq "auto")
    $candidates = @()

    if (-not $explicit) {
        $localBin = Join-Path $env:LOCALAPPDATA "OpenAI\Codex\bin\codex.exe"
        if (Test-Path -LiteralPath $localBin) { $candidates += $localBin }

        $versionedBinsRoot = Join-Path $env:LOCALAPPDATA "OpenAI\Codex\bin"
        if (Test-Path -LiteralPath $versionedBinsRoot) {
            $versionedBins = Get-ChildItem -LiteralPath $versionedBinsRoot -Recurse -Filter "codex.exe" -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending |
                Select-Object -ExpandProperty FullName
            $candidates += $versionedBins
        }

        foreach ($name in @("codex.exe", "codex")) {
            try {
                $commands = Get-Command $name -All -ErrorAction Stop
                foreach ($command in $commands) {
                    if ($command.Source) { $candidates += $command.Source }
                    elseif ($command.Path) { $candidates += $command.Path }
                }
            } catch {}
        }

        $official = $candidates |
            Where-Object { $_ -and ($_ -match '\\OpenAI\\Codex\\' -or $_ -match '\\WindowsApps\\OpenAI\.Codex_') } |
            Select-Object -Unique -First 1

        if ($official) { return $official }
    }

    try {
        $command = Get-Command $CodexCommand -ErrorAction Stop
        $resolved = $null
        if ($command.Source) { $resolved = $command.Source }
        if (-not $resolved -and $command.Path) { $resolved = $command.Path }
        if ($resolved -and $resolved -match '\.ps1$') {
            $cmdSibling = [System.IO.Path]::ChangeExtension($resolved, ".cmd")
            if (Test-Path -LiteralPath $cmdSibling) { return $cmdSibling }
        }
        if ($resolved) {
            if (-not $explicit -and $resolved -match '\\npm\\(node_modules\\codex-cli|codex(\.cmd|\.ps1)?$)') {
                throw "The PATH entry '$resolved' appears to be the old npm package codex-cli, not OpenAI Codex. Pass -CodexCommand with the OpenAI codex.exe path."
            }
            return $resolved
        }
    } catch {
        if ($_.Exception.Message -match 'old npm package codex-cli') { throw }
        # Fall through and let Process.Start report a clearer launch error.
    }

    return $CodexCommand
}

function Get-CodexRpcStartInfo {
    param(
        [Parameter(Mandatory = $true)]
        [string] $CodexCommand
    )

    $resolved = Get-CodexResolvedCommand -CodexCommand $CodexCommand
    $codexArgs = "-s read-only -a untrusted app-server --listen stdio://"
    $psi = [System.Diagnostics.ProcessStartInfo]::new()

    if ($resolved -match '\.(cmd|bat)$') {
        $psi.FileName = $env:ComSpec
        $psi.Arguments = ('/d /s /c ""{0}" {1}"' -f $resolved, $codexArgs)
    } elseif ($resolved -match '\.ps1$') {
        $psi.FileName = "powershell.exe"
        $psi.Arguments = ('-NoProfile -ExecutionPolicy Bypass -File "{0}" {1}' -f $resolved, $codexArgs)
    } else {
        $psi.FileName = $resolved
        $psi.Arguments = $codexArgs
    }

    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return $psi
}

function Get-CodexProperty {
    param(
        [object] $Object,
        [string[]] $Names
    )

    if ($null -eq $Object) { return $null }
    foreach ($name in $Names) {
        $property = $Object.PSObject.Properties[$name]
        if ($null -ne $property) { return $property.Value }
    }

    return $null
}

function ConvertTo-CodexPercent {
    param([object] $Value)

    if ($null -eq $Value) { return $null }

    try {
        $text = [string] $Value
        $number = [double] $Value
        $isIntegerLike = ($Value -is [byte] -or $Value -is [int16] -or $Value -is [int] -or $Value -is [int64] -or $text -match '^\d+$')
        if (-not $isIntegerLike -and $number -le 1 -and $number -ge 0) {
            $number = $number * 100
        }
        return [math]::Round($number, 1)
    } catch {
        return $null
    }
}

function ConvertTo-CodexRemainingPercent {
    param(
        [object] $UsedPercentValue,
        [object] $RemainingPercentValue
    )

    $usedPercent = ConvertTo-CodexPercent $UsedPercentValue
    $remainingPercent = ConvertTo-CodexPercent $RemainingPercentValue

    if ($null -ne $usedPercent) {
        $usedPercent = [math]::Max(0, [math]::Min(100, $usedPercent))
    }

    if ($null -ne $remainingPercent) {
        $remainingPercent = [math]::Max(0, [math]::Min(100, $remainingPercent))
    }

    if ($null -ne $usedPercent -and $null -ne $remainingPercent) {
        $derivedRemaining = [math]::Round((100 - $usedPercent), 1)
        $sum = [math]::Abs(($usedPercent + $remainingPercent) - 100)

        if ($sum -gt 2 -and $derivedRemaining -gt $remainingPercent) {
            return $derivedRemaining
        }

        return $remainingPercent
    }

    if ($null -ne $remainingPercent) {
        return $remainingPercent
    }

    if ($null -ne $usedPercent) {
        return [math]::Round((100 - $usedPercent), 1)
    }

    return $null
}

function ConvertTo-CodexLocalTimeText {
    param([object] $Value)

    if ($null -eq $Value) { return $null }

    try {
        if ($Value -is [datetime]) {
            return $Value.ToLocalTime().ToString("MM-dd HH:mm")
        }

        $text = [string] $Value
        if ($text -match '^\d+$') {
            $epoch = [int64] $text
            if ($epoch -gt 9999999999) {
                return [DateTimeOffset]::FromUnixTimeMilliseconds($epoch).LocalDateTime.ToString("MM-dd HH:mm")
            }
            return [DateTimeOffset]::FromUnixTimeSeconds($epoch).LocalDateTime.ToString("MM-dd HH:mm")
        }

        $parsed = [DateTimeOffset]::Parse($text)
        return $parsed.LocalDateTime.ToString("MM-dd HH:mm")
    } catch {
        return [string] $Value
    }
}

function ConvertTo-CodexWindowSummary {
    param(
        [string] $Name,
        [object] $Window
    )

    if ($null -eq $Window) { return $null }

    $usedPercentValue = Get-CodexProperty $Window @(
        "usedPercent",
        "used_percent",
        "percentUsed",
        "percent_used",
        "usagePercent",
        "usage_percent"
    )

    $remainingPercentValue = Get-CodexProperty $Window @(
        "remainingPercent",
        "remaining_percent",
        "percentRemaining",
        "percent_remaining",
        "remaining",
        "remaining_pct",
        "remainingPct"
    )

    $usedPercent = ConvertTo-CodexPercent $usedPercentValue
    $remainingPercent = ConvertTo-CodexRemainingPercent -UsedPercentValue $usedPercentValue -RemainingPercentValue $remainingPercentValue

    $resetsAt = ConvertTo-CodexLocalTimeText (Get-CodexProperty $Window @(
        "resetsAt",
        "resets_at",
        "resetAt",
        "reset_at",
        "resetTime",
        "reset_time"
    ))

    return [pscustomobject] [ordered] @{
        name = $Name
        usedPercent = $usedPercent
        remainingPercent = $remainingPercent
        resetsAt = $resetsAt
        raw = $Window
    }
}

function Get-CodexDisplayName {
    param(
        [object] $Object,
        [string] $Fallback
    )

    $name = Get-CodexProperty $Object @("limitName", "limit_name", "title", "name", "limitId", "limit_id", "id")
    if ([string]::IsNullOrWhiteSpace($name)) { return $Fallback }
    return [string] $name
}

function ConvertTo-CodexRateLimitBucketSummary {
    param(
        [string] $Name,
        [object] $RateLimits
    )

    if ($null -eq $RateLimits) { return $null }

    $primary = Get-CodexProperty $rateLimits @("primaryWindow", "primary_window", "primary")
    $secondary = Get-CodexProperty $rateLimits @("secondaryWindow", "secondary_window", "secondary")
    $windows = @()

    $primarySummary = ConvertTo-CodexWindowSummary -Name "Session" -Window $primary
    if ($null -ne $primarySummary) { $windows += $primarySummary }

    $secondarySummary = ConvertTo-CodexWindowSummary -Name "Weekly" -Window $secondary
    if ($null -ne $secondarySummary) { $windows += $secondarySummary }

    $additional = Get-CodexProperty $rateLimits @("additionalRateLimits", "additional_rate_limits", "extraRateWindows", "extra_rate_windows")
    if ($null -ne $additional) {
        foreach ($item in @($additional)) {
            $title = Get-CodexProperty $item @("title", "name", "id")
            if ([string]::IsNullOrWhiteSpace($title)) { $title = "Extra" }
            $summary = ConvertTo-CodexWindowSummary -Name $title -Window $item
            if ($null -ne $summary) { $windows += $summary }
        }
    }

    $credits = Get-CodexProperty $rateLimits @("credits", "creditBalance", "credit_balance")
    if ($null -eq $credits) {
        $credits = Get-CodexProperty $rateResult @("credits", "creditBalance", "credit_balance")
    }
    $creditBalance = Get-CodexProperty $credits @("balance", "remaining", "available", "availableCount", "available_count")
    $creditUnlimited = Get-CodexProperty $credits @("unlimited", "isUnlimited", "is_unlimited")
    $hasCredits = Get-CodexProperty $credits @("hasCredits", "has_credits")

    $limitId = Get-CodexProperty $RateLimits @("limitId", "limit_id", "id")
    $limitName = Get-CodexProperty $RateLimits @("limitName", "limit_name", "name", "title")
    $planType = Get-CodexProperty $RateLimits @("planType", "plan_type", "plan")
    $reachedType = Get-CodexProperty $RateLimits @("rateLimitReachedType", "rate_limit_reached_type")

    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = Get-CodexDisplayName -Object $RateLimits -Fallback "Codex"
    }

    return [pscustomobject] [ordered] @{
        name = $Name
        limitId = $limitId
        limitName = $limitName
        planType = $planType
        rateLimitReachedType = $reachedType
        windows = $windows
        credits = [pscustomobject] [ordered] @{
            balance = $creditBalance
            unlimited = $creditUnlimited
            hasCredits = $hasCredits
            raw = $credits
        }
        raw = $RateLimits
    }
}

function ConvertTo-CodexQuotaSummary {
    param([object] $Result)

    $rateResult = $Result
    $rateLimits = Get-CodexProperty $rateResult @("rateLimits", "rate_limits", "rateLimit", "rate_limit")
    if ($null -eq $rateLimits) { $rateLimits = $rateResult }

    $buckets = @()
    $byLimitId = Get-CodexProperty $rateResult @("rateLimitsByLimitId", "rate_limits_by_limit_id")
    if ($null -ne $byLimitId) {
        foreach ($property in @($byLimitId.PSObject.Properties)) {
            $bucketName = Get-CodexDisplayName -Object $property.Value -Fallback $property.Name
            $bucket = ConvertTo-CodexRateLimitBucketSummary -Name $bucketName -RateLimits $property.Value
            if ($null -ne $bucket) { $buckets += $bucket }
        }
    }

    if ($buckets.Count -eq 0) {
        $bucketName = Get-CodexDisplayName -Object $rateLimits -Fallback "Codex"
        $bucket = ConvertTo-CodexRateLimitBucketSummary -Name $bucketName -RateLimits $rateLimits
        if ($null -ne $bucket) { $buckets += $bucket }
    }

    $buckets = @($buckets | Sort-Object @{ Expression = { if ($_.limitId -eq "codex" -or $_.name -eq "Codex") { 0 } else { 1 } } }, name)

    $primaryBucket = $null
    foreach ($bucket in $buckets) {
        if ($bucket.limitId -eq "codex" -or $bucket.name -eq "Codex") {
            $primaryBucket = $bucket
            break
        }
    }
    if ($null -eq $primaryBucket -and $buckets.Count -gt 0) {
        $primaryBucket = $buckets[0]
    }

    $windows = @()
    $credits = [pscustomobject] [ordered] @{
        balance = $null
        unlimited = $null
        hasCredits = $null
        raw = $null
    }

    if ($null -ne $primaryBucket) {
        $windows = $primaryBucket.windows
        $credits = $primaryBucket.credits
    }

    return [pscustomobject] [ordered] @{
        buckets = $buckets
        windows = $windows
        credits = $credits
    }
}

function Stop-CodexProcessTree {
    param([System.Diagnostics.Process] $Process)

    if ($null -eq $Process) { return }

    try { $Process.StandardInput.Close() } catch {}
    try {
        if (-not $Process.WaitForExit(750)) {
            if ($env:OS -eq "Windows_NT") {
                $null = & taskkill.exe /PID $Process.Id /T /F 2>$null
                if (-not $Process.WaitForExit(1000)) {
                    $Process.Kill()
                }
            } else {
                $Process.Kill()
            }
            [void] $Process.WaitForExit(2000)
        }
    } catch {}

    try { $Process.Dispose() } catch {}
}

function New-CodexQuotaError {
    param(
        [string] $Summary,
        [object] $Session = $null,
        [string] $CommandLine = $null,
        [object] $ErrorObject = $null,
        [object[]] $RawLines = @(),
        [object[]] $Diagnostics = @()
    )

    if ($null -ne $Session) {
        if (-not $CommandLine) { $CommandLine = $Session.commandLine }
        if ($Session.rawLines) { $RawLines = @($Session.rawLines) }
        if ($Session.diagnostics) { $Diagnostics = @($Session.diagnostics) }
    }

    return [pscustomobject] [ordered] @{
        ok = $false
        checkedAt = Get-Date
        summary = $Summary
        account = $null
        rateLimits = $null
        parsed = $null
        commandLine = $CommandLine
        raw = $RawLines
        diagnostics = $Diagnostics
        error = $ErrorObject
    }
}

function Add-CodexRpcOutputLine {
    param(
        [string] $Line,
        [System.Collections.Generic.List[string]] $RawLines,
        [hashtable] $Messages
    )

    if ([string]::IsNullOrWhiteSpace($Line)) { return }
    [void] $RawLines.Add($Line)

    try {
        $message = $Line | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $message.id) {
            $Messages[[int] $message.id] = $message
        }
    } catch {
        # Keep non-JSON stdout lines in rawLines for diagnostics.
    }
}

function Send-CodexRpcPayload {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Session,
        [Parameter(Mandatory = $true)]
        [hashtable] $Payload
    )

    $json = $Payload | ConvertTo-Json -Depth 20 -Compress
    $Session.process.StandardInput.WriteLine($json)
    $Session.process.StandardInput.Flush()
}

function Wait-CodexRpcResponse {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Session,
        [Parameter(Mandatory = $true)]
        [int] $ResponseId,
        [int] $TimeoutSeconds = 20
    )

    $deadline = (Get-Date).AddSeconds([math]::Max(1, $TimeoutSeconds))

    while ((Get-Date) -lt $deadline) {
        if ($Session.messages.ContainsKey($ResponseId)) {
            return $Session.messages[$ResponseId]
        }

        $tasks = @()
        $labels = @()

        if (-not $Session.stdoutClosed -and $null -ne $Session.stdoutTask) {
            $tasks += [System.Threading.Tasks.Task] $Session.stdoutTask
            $labels += "stdout"
        }

        if (-not $Session.stderrClosed -and $null -ne $Session.stderrTask) {
            $tasks += [System.Threading.Tasks.Task] $Session.stderrTask
            $labels += "stderr"
        }

        if ($tasks.Count -eq 0) {
            if ($Session.process.HasExited) { break }
            Start-Sleep -Milliseconds 50
            continue
        }

        $remainingMs = [int] [math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
        $waitMs = [math]::Min(100, $remainingMs)
        $index = [System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]] $tasks, $waitMs)

        if ($index -lt 0) {
            if ($Session.process.HasExited) { break }
            continue
        }

        if ($labels[$index] -eq "stdout") {
            $line = $Session.stdoutTask.Result
            if ($null -eq $line) {
                $Session.stdoutClosed = $true
                $Session.stdoutTask = $null
            } else {
                Add-CodexRpcOutputLine -Line $line -RawLines $Session.rawLines -Messages $Session.messages
                $Session.stdoutTask = $Session.process.StandardOutput.ReadLineAsync()
            }
        } else {
            $line = $Session.stderrTask.Result
            if ($null -eq $line) {
                $Session.stderrClosed = $true
                $Session.stderrTask = $null
            } elseif (-not [string]::IsNullOrWhiteSpace($line)) {
                [void] $Session.diagnostics.Add($line)
                $Session.stderrTask = $Session.process.StandardError.ReadLineAsync()
            } else {
                $Session.stderrTask = $Session.process.StandardError.ReadLineAsync()
            }
        }
    }

    throw "No response for JSON-RPC id $ResponseId before timeout."
}

function Invoke-CodexRpcRequest {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Session,
        [Parameter(Mandatory = $true)]
        [string] $Method,
        [hashtable] $Params = @{},
        [int] $TimeoutSeconds = 20
    )

    $id = $Session.nextId
    $Session.nextId = $Session.nextId + 1
    Send-CodexRpcPayload -Session $Session -Payload @{
        method = $Method
        id = $id
        params = $Params
    }

    return Wait-CodexRpcResponse -Session $Session -ResponseId $id -TimeoutSeconds $TimeoutSeconds
}

function Send-CodexRpcNotification {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Session,
        [Parameter(Mandatory = $true)]
        [string] $Method,
        [hashtable] $Params = @{}
    )

    Send-CodexRpcPayload -Session $Session -Payload @{
        method = $Method
        params = $Params
    }
}

function Start-CodexRpcSession {
    param(
        [string] $CodexCommand = "codex",
        [int] $TimeoutSeconds = 20
    )

    $process = $null
    $commandLine = $null

    try {
        $process = [System.Diagnostics.Process]::new()
        $startInfo = Get-CodexRpcStartInfo -CodexCommand $CodexCommand
        $commandLine = "$($startInfo.FileName) $($startInfo.Arguments)"
        $process.StartInfo = $startInfo

        [void] $process.Start()

        $session = [pscustomobject] [ordered] @{
            process = $process
            commandLine = $commandLine
            rawLines = [System.Collections.Generic.List[string]]::new()
            diagnostics = [System.Collections.Generic.List[string]]::new()
            messages = @{}
            stdoutTask = $process.StandardOutput.ReadLineAsync()
            stderrTask = $process.StandardError.ReadLineAsync()
            stdoutClosed = $false
            stderrClosed = $false
            nextId = 1
            initializeResult = $null
        }

        $initializeResponse = Invoke-CodexRpcRequest -Session $session -Method "initialize" -Params @{
                clientInfo = @{
                    name = "local_codex_quota"
                    title = "Local Codex Quota"
                    version = "0.1.0"
                }
                capabilities = @{
                    experimentalApi = $true
                }
        }

        if ($null -ne $initializeResponse.PSObject.Properties["error"]) {
            throw $initializeResponse.error.message
        }

        $session.initializeResult = $initializeResponse.result
        Send-CodexRpcNotification -Session $session -Method "initialized"
        return $session
    } catch {
        Stop-CodexProcessTree -Process $process
        $ex = [System.Exception]::new($_.Exception.Message, $_.Exception)
        if ($commandLine) { $ex.Data["CommandLine"] = $commandLine }
        throw $ex
    }
}

function Stop-CodexRpcSession {
    param([object] $Session)

    if ($null -eq $Session) { return }
    Stop-CodexProcessTree -Process $Session.process
}

function Get-CodexQuotaFromSession {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Session,
        [int] $TimeoutSeconds = 20
    )

    $checkedAt = Get-Date
    $account = $null

    try {
        $accountMessage = Invoke-CodexRpcRequest -Session $Session -Method "account/read" -TimeoutSeconds $TimeoutSeconds
        if ($null -eq $accountMessage.PSObject.Properties["error"]) {
            $account = $accountMessage.result
        }

        $rateMessage = Invoke-CodexRpcRequest -Session $Session -Method "account/rateLimits/read" -TimeoutSeconds $TimeoutSeconds
        if ($null -ne $rateMessage.PSObject.Properties["error"]) {
            return [pscustomobject] [ordered] @{
                ok = $false
                checkedAt = $checkedAt
                summary = $rateMessage.error.message
                account = $account
                rateLimits = $null
                parsed = $null
                commandLine = $Session.commandLine
                raw = @($Session.rawLines)
                diagnostics = @($Session.diagnostics)
                error = $rateMessage.error
            }
        }

        $parsed = ConvertTo-CodexQuotaSummary -Result $rateMessage.result

        return [pscustomobject] [ordered] @{
            ok = $true
            checkedAt = $checkedAt
            summary = Format-CodexQuotaOneLine -Quota ([pscustomobject] @{ ok = $true; parsed = $parsed })
            account = $account
            rateLimits = $rateMessage.result
            parsed = $parsed
            commandLine = $Session.commandLine
            raw = @($Session.rawLines)
            diagnostics = @($Session.diagnostics)
            error = $null
        }
    } catch {
        return New-CodexQuotaError -Summary $_.Exception.Message -Session $Session -ErrorObject $_.Exception.Message
    }
}

function Get-CodexQuota {
    param(
        [string] $CodexCommand = "codex",
        [int] $TimeoutSeconds = 20
    )

    $session = $null
    try {
        $session = Start-CodexRpcSession -CodexCommand $CodexCommand -TimeoutSeconds $TimeoutSeconds
        return Get-CodexQuotaFromSession -Session $session -TimeoutSeconds $TimeoutSeconds
    } catch {
        $commandLine = $null
        if ($_.Exception.Data.Contains("CommandLine")) {
            $commandLine = [string] $_.Exception.Data["CommandLine"]
        }
        return New-CodexQuotaError -Summary $_.Exception.Message -CommandLine $commandLine -ErrorObject $_.Exception.Message
    } finally {
        Stop-CodexRpcSession -Session $session
    }
}

function Format-CodexWindowOneLine {
    param([Parameter(Mandatory = $true)] [object] $Window)

    if ($null -ne $Window.remainingPercent) {
        $part = "{0} 剩余 {1}%" -f $Window.name, $Window.remainingPercent
    } elseif ($null -ne $Window.usedPercent) {
        $part = "{0} 已用 {1}%" -f $Window.name, $Window.usedPercent
    } else {
        $part = "{0} 可用" -f $Window.name
    }

    if ($Window.resetsAt) {
        $part = "{0}，重置 {1}" -f $part, $Window.resetsAt
    }
    return $part
}

function Format-CodexBucketOneLine {
    param([Parameter(Mandatory = $true)] [object] $Bucket)

    $parts = @()
    foreach ($window in @($Bucket.windows)) {
        if ($null -eq $window) { continue }
        $parts += (Format-CodexWindowOneLine -Window $window)
    }

    if ($null -ne $Bucket.credits.balance) {
        $parts += ("Credits: {0}" -f $Bucket.credits.balance)
    } elseif ($Bucket.credits.unlimited -eq $true) {
        $parts += "Credits: 不限"
    }

    if ($parts.Count -eq 0) {
        return "$($Bucket.name): 已收到响应，但没有可识别的额度字段"
    }

    return ("{0}: {1}" -f $Bucket.name, ($parts -join "，"))
}

function Format-CodexQuotaOneLine {
    param([Parameter(Mandatory = $true)] [object] $Quota)

    if (-not $Quota.ok) {
        return "Codex 额度：错误 - $($Quota.summary)"
    }

    $buckets = @($Quota.parsed.buckets)
    if ($buckets.Count -eq 0) {
        return "Codex 额度：已收到响应，但没有可识别的额度字段"
    }

    $parts = @()
    foreach ($bucket in $buckets) {
        $parts += (Format-CodexBucketOneLine -Bucket $bucket)
    }

    return ($parts -join " | ")
}

function Format-CodexQuotaText {
    param([Parameter(Mandatory = $true)] [object] $Quota)

    $lines = @()
    $lines += "Codex 额度检查时间：$($Quota.checkedAt.ToString("yyyy-MM-dd HH:mm:ss"))"

    if (-not $Quota.ok) {
        $lines += "状态：错误"
        $lines += "原因：$($Quota.summary)"
        if ($Quota.commandLine) {
            $lines += "命令：$($Quota.commandLine)"
        }
        if ($Quota.diagnostics -and $Quota.diagnostics.Count -gt 0) {
            $lines += ""
            $lines += "诊断信息："
            $lines += $Quota.diagnostics
        }
        return ($lines -join [Environment]::NewLine)
    }

    $accountObject = $Quota.account
    $nestedAccount = Get-CodexProperty $accountObject @("account")
    if ($nestedAccount) { $accountObject = $nestedAccount }

    $email = Get-CodexProperty $accountObject @("email", "userEmail", "user_email")
    $plan = Get-CodexProperty $accountObject @("planType", "plan_type", "plan")
    if ($email -or $plan) {
        $identity = "账号："
        if ($email) { $identity += " $email" }
        if ($plan) { $identity += " ($plan)" }
        $lines += $identity
    }

    foreach ($bucket in @($Quota.parsed.buckets)) {
        if ($null -eq $bucket) { continue }
        $bucketTitle = $bucket.name
        if ($bucket.limitId -and $bucket.limitId -ne $bucket.name) {
            $bucketTitle = "{0} ({1})" -f $bucket.name, $bucket.limitId
        }
        $lines += ""
        $lines += "$bucketTitle："

        foreach ($window in @($bucket.windows)) {
            if ($null -eq $window) { continue }
            $line = "  $($window.name)："
            if ($null -ne $window.remainingPercent) {
                $line += " 剩余 $($window.remainingPercent)%"
            } elseif ($null -ne $window.usedPercent) {
                $line += " 已用 $($window.usedPercent)%"
            } else {
                $line += " 可用"
            }
            if ($window.resetsAt) {
                $line += "（重置 $($window.resetsAt)）"
            }
            $lines += $line
        }

        if ($null -ne $bucket.credits.balance) {
            $lines += "  Credits：$($bucket.credits.balance)"
        } elseif ($bucket.credits.unlimited -eq $true) {
            $lines += "  Credits：不限"
        } elseif ($bucket.credits.hasCredits -eq $false) {
            $lines += "  Credits：无可用余额"
        } else {
            $lines += "  Credits：未返回"
        }
    }

    $lines += ""
    $lines += "来源：本地 Codex app-server JSON-RPC（不读取浏览器 cookies，不直接读取 auth.json）。"
    return ($lines -join [Environment]::NewLine)
}

Export-ModuleMember -Function Start-CodexRpcSession, Invoke-CodexRpcRequest, Get-CodexQuotaFromSession, Stop-CodexRpcSession, Get-CodexQuota, Format-CodexQuotaText, Format-CodexQuotaOneLine
