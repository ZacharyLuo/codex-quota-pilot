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
                userAgent = "fake-broken"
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
        Start-Sleep -Seconds 60
    }
}
