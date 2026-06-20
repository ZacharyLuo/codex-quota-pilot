while ($true) {
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) { break }
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    try {
        $message = $line | ConvertFrom-Json -ErrorAction Stop
    } catch {
        continue
    }

    if ($null -eq $message.id) { continue }

    if ($message.method -eq "initialize") {
        @{
            id = $message.id
            result = @{
                userAgent = "fake"
                codexHome = "fake"
                platformFamily = "windows"
                platformOs = "windows"
            }
        } | ConvertTo-Json -Depth 20 -Compress
        continue
    }

    if ($message.method -eq "account/read") {
        @{
            id = $message.id
            result = @{
                account = @{
                    type = "chatgpt"
                    email = "test@example.com"
                    planType = "plus"
                }
                requiresOpenaiAuth = $false
            }
        } | ConvertTo-Json -Depth 20 -Compress
        continue
    }

    if ($message.method -eq "account/rateLimits/read") {
        $now = [DateTimeOffset]::Now
        $primaryReset = $now.AddHours(2).ToUnixTimeSeconds()
        $secondaryReset = $now.AddDays(3).ToUnixTimeSeconds()

        $codex = @{
            limitId = "codex"
            limitName = "Codex"
            planType = "plus"
            primary = @{
                usedPercent = 37
                resetsAt = $primaryReset
                windowDurationMins = 300
            }
            secondary = @{
                usedPercent = 52
                resetsAt = $secondaryReset
                windowDurationMins = 10080
            }
            credits = @{
                balance = "123"
                hasCredits = $true
                unlimited = $false
            }
        }

        $spark = @{
            limitId = "codex_spark"
            limitName = "Codex Spark"
            planType = "plus"
            primary = @{
                usedPercent = 10
                resetsAt = $primaryReset
                windowDurationMins = 300
            }
            secondary = @{
                usedPercent = 20
                resetsAt = $secondaryReset
                windowDurationMins = 10080
            }
            credits = $null
        }

        @{
            id = $message.id
            result = @{
                rateLimits = $codex
                rateLimitsByLimitId = @{
                    codex = $codex
                    codex_spark = $spark
                }
            }
        } | ConvertTo-Json -Depth 20 -Compress
        continue
    }

    @{
        id = $message.id
        error = @{
            code = -32601
            message = "unknown method"
        }
    } | ConvertTo-Json -Depth 20 -Compress
}
