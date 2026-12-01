param(
    [int]$Port = 7890,
    [ValidateSet("http", "https", "socks", "socks5")]
    [string]$Scheme = "http",
    [string]$EnvPath,
    [string]$NoProxy = "localhost,127.0.0.1,::1",
    [int]$TimeoutMs = 300,
    [int]$ThrottleLimit = 256,
    [switch]$Local,
    [switch]$Disable
)

$ErrorActionPreference = "Stop"

function Get-DefaultCodexEnvPath {
    if ($env:CODEX_HOME) {
        return (Join-Path $env:CODEX_HOME ".env")
    }

    return (Join-Path $env:USERPROFILE ".codex\.env")
}

function Read-YesNo {
    param(
        [string]$Prompt,
        [bool]$Default = $true
    )

    $suffix = if ($Default) { "[Y/n]" } else { "[y/N]" }

    while ($true) {
        $answer = Read-Host "$Prompt $suffix"
        if ($null -eq $answer) {
            $answer = ""
        }
        $answer = $answer.Trim()
        if ([string]::IsNullOrWhiteSpace($answer)) {
            return $Default
        }

        switch -Regex ($answer) {
            "^(y|yes|1)$" { return $true }
            "^(n|no|0)$" { return $false }
            default { Write-Host "Please enter y or n." -ForegroundColor Yellow }
        }
    }
}

function Read-Text {
    param(
        [string]$Prompt,
        [string]$Default
    )

    $answer = Read-Host "$Prompt [$Default]"
    if ($null -eq $answer) {
        $answer = ""
    }
    if ([string]::IsNullOrWhiteSpace($answer)) {
        return $Default
    }

    return $answer.Trim()
}

function Read-ActionChoice {
    Write-Host ""
    Write-Host "Select action:"
    Write-Host "[1] Scan LAN and set proxy"
    Write-Host "[2] Quick setup: local loopback proxy (127.0.0.1)"
    Write-Host "[3] Clear proxy"

    while ($true) {
        $choice = Read-Host "Action [1]"
        if ([string]::IsNullOrWhiteSpace($choice)) {
            return "scan"
        }

        switch ($choice.Trim()) {
            "1" { return "scan" }
            "2" { return "local" }
            "3" { return "clear" }
            default { Write-Host "Please enter 1, 2, or 3." -ForegroundColor Yellow }
        }
    }
}

function Test-LocalProxyPort {
    param(
        [int]$TcpPort,
        [int]$Timeout
    )

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync("127.0.0.1", $TcpPort)
        if (-not $task.Wait($Timeout)) {
            return $false
        }

        return $client.Connected
    }
    catch {
        return $false
    }
    finally {
        $client.Dispose()
    }
}

function Resolve-LocalProxyHost {
    param(
        [int]$TcpPort,
        [int]$Timeout
    )

    Write-Host ""
    Write-Host "Using local loopback proxy: 127.0.0.1:$TcpPort" -ForegroundColor Cyan

    if (Test-LocalProxyPort -TcpPort $TcpPort -Timeout $Timeout) {
        Write-Host "Port $TcpPort is open on 127.0.0.1." -ForegroundColor Green
        return "127.0.0.1"
    }

    Write-Host "Port $TcpPort is not reachable on 127.0.0.1." -ForegroundColor Yellow
    if (Read-YesNo -Prompt "Continue anyway" -Default $true) {
        return "127.0.0.1"
    }

    return $null
}

function Complete-ProxySetup {
    param(
        [string]$ProxyHost,
        [int]$ProxyPort,
        [string]$ProxyScheme,
        [string]$EnvFilePath,
        [string]$BypassList
    )

    $proxyUrl = ConvertTo-ProxyUrl -ProxyHost $ProxyHost -ProxyPort $ProxyPort -ProxyScheme $ProxyScheme
    $lanBypass = @(Get-LanBypassEntries -ProxyHost $ProxyHost)
    if ($lanBypass.Count -gt 0) {
        $BypassList = Add-BypassListEntries -BypassList $BypassList -Entries $lanBypass
        Write-Host "Same-LAN bypass: $($lanBypass -join ', ')" -ForegroundColor Cyan
    }
    $BypassList = Read-Text -Prompt "NO_PROXY bypass list" -Default $BypassList

    Write-Host ""
    Write-Host "Selected proxy: $proxyUrl" -ForegroundColor Cyan

    if (Read-YesNo -Prompt "Add it to Windows system proxy" -Default $true) {
        Set-WindowsProxy -ProxyHost $ProxyHost -ProxyPort $ProxyPort -ProxyScheme $ProxyScheme -BypassList $BypassList
    }
    else {
        Write-Host "Skipped Windows system proxy."
    }

    if (Read-YesNo -Prompt "Set Windows user HTTP_PROXY and HTTPS_PROXY" -Default $true) {
        Set-UserProxyEnvironment -ProxyUrl $proxyUrl
    }

    if (Read-YesNo -Prompt "Update Codex .env file" -Default $true) {
        $EnvFilePath = Read-Text -Prompt "Codex .env path" -Default $EnvFilePath
        Set-CodexEnvProxy -Path $EnvFilePath -ProxyUrl $proxyUrl -BypassList $BypassList
    }
    else {
        Write-Host "Skipped Codex .env."
    }

    Write-Host ""
    Write-Host "Done. Restart Codex or reopen the terminal so new .env values are loaded." -ForegroundColor Green
}

function ConvertTo-UInt32Ip {
    param([string]$IpAddress)

    $bytes = [System.Net.IPAddress]::Parse($IpAddress).GetAddressBytes()
    [Array]::Reverse($bytes)
    return [BitConverter]::ToUInt32($bytes, 0)
}

function ConvertFrom-UInt32Ip {
    param([uint32]$IpNumber)

    $bytes = [BitConverter]::GetBytes($IpNumber)
    [Array]::Reverse($bytes)
    return ([System.Net.IPAddress]::new($bytes)).ToString()
}

function Get-SubnetRange {
    param(
        [string]$IpAddress,
        [int]$PrefixLength
    )

    $ip = ConvertTo-UInt32Ip -IpAddress $IpAddress
    if ($PrefixLength -eq 0) {
        $mask = [uint32]0
    }
    else {
        $hostBits = 32 - $PrefixLength
        $hostMask = ([uint64]1 -shl $hostBits) - 1
        $mask = [uint32](([uint64][uint32]::MaxValue) - $hostMask)
    }

    $network = [uint32]($ip -band $mask)
    $wildcard = [uint32](([uint64][uint32]::MaxValue) - $mask)
    $broadcast = [uint32]($network -bor $wildcard)

    return [pscustomobject]@{
        Network = $network
        First = [uint32]($network + 1)
        Last = [uint32]($broadcast - 1)
        Broadcast = $broadcast
        Count = [uint32]([Math]::Max(0, $broadcast - $network - 1))
    }
}

function Add-BypassListEntries {
    param(
        [string]$BypassList,
        [string[]]$Entries
    )

    $items = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($BypassList)) {
        foreach ($item in ($BypassList -split "[;,]")) {
            $trimmed = $item.Trim()
            if ($trimmed -and -not $items.Contains($trimmed)) {
                $items.Add($trimmed)
            }
        }
    }

    foreach ($entry in $Entries) {
        $trimmed = if ($null -eq $entry) { "" } else { $entry.Trim() }
        if ($trimmed -and -not $items.Contains($trimmed)) {
            $items.Add($trimmed)
        }
    }

    return ($items -join ",")
}

function Get-WindowsLanPatterns {
    param(
        [string]$Network,
        [int]$PrefixLength
    )

    $octets = @($Network.Split(".") | ForEach-Object { [int]$_ })
    $patterns = New-Object System.Collections.Generic.List[string]

    if ($PrefixLength -ge 24) {
        $patterns.Add(("{0}.{1}.{2}.*" -f $octets[0], $octets[1], $octets[2]))
        return @($patterns)
    }

    if ($PrefixLength -ge 16) {
        $count = [int][Math]::Pow(2, 24 - $PrefixLength)
        for ($i = 0; $i -lt $count; $i++) {
            $patterns.Add(("{0}.{1}.{2}.*" -f $octets[0], $octets[1], ($octets[2] + $i)))
        }
        return @($patterns)
    }

    if ($PrefixLength -ge 8) {
        $count = [int][Math]::Pow(2, 16 - $PrefixLength)
        if ($count -gt 32) {
            $patterns.Add("$($octets[0]).*")
            return @($patterns)
        }

        for ($i = 0; $i -lt $count; $i++) {
            $patterns.Add(("{0}.{1}.*" -f $octets[0], ($octets[1] + $i)))
        }
        return @($patterns)
    }

    $patterns.Add("*")
    return @($patterns)
}

function Get-LanBypassEntries {
    param([string]$ProxyHost)

    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($ProxyHost, [ref]$parsed)) {
        return @()
    }
    if ($parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        return @()
    }

    $proxyText = $parsed.ToString()
    if ($proxyText -match "^(127\.|169\.254\.)") {
        return @()
    }

    $prefix = 24
    $proxyNumber = ConvertTo-UInt32Ip -IpAddress $proxyText
    try {
        $addresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object {
                $_.PrefixLength -ge 1 -and
                $_.PrefixLength -le 30 -and
                $_.IPAddress -match "^\d+\.\d+\.\d+\.\d+$"
            })
    }
    catch {
        $addresses = @()
    }

    foreach ($address in $addresses) {
        $candidatePrefix = [int]$address.PrefixLength
        $candidateRange = Get-SubnetRange -IpAddress $address.IPAddress -PrefixLength $candidatePrefix
        if ($proxyNumber -ge $candidateRange.Network -and $proxyNumber -le $candidateRange.Broadcast) {
            $prefix = $candidatePrefix
            break
        }
    }

    $range = Get-SubnetRange -IpAddress $proxyText -PrefixLength $prefix
    $network = ConvertFrom-UInt32Ip -IpNumber $range.Network
    $entries = New-Object System.Collections.Generic.List[string]
    foreach ($pattern in @(Get-WindowsLanPatterns -Network $network -PrefixLength $prefix)) {
        $entries.Add($pattern)
    }
    $entries.Add("$network/$prefix")
    return @($entries | Select-Object -Unique)
}

function Get-LanSubnets {
    $addresses = Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object {
            $_.IPAddress -notmatch "^(127\.|169\.254\.)" -and
            $_.PrefixLength -ge 1 -and
            $_.PrefixLength -le 32 -and
            $_.IPAddress -match "^\d+\.\d+\.\d+\.\d+$"
        } |
        Sort-Object InterfaceAlias, IPAddress

    foreach ($address in $addresses) {
        $prefix = [int]$address.PrefixLength
        $manualOnly = $prefix -lt 24 -or $prefix -gt 30
        $note = ""
        $range = $null

        if ($prefix -lt 24) {
            $note = "Subnet /$prefix has too many addresses. Enter the proxy IP manually."
        }
        elseif ($prefix -gt 30) {
            $note = "Subnet /$prefix is not a scannable LAN. Enter the proxy IP manually."
        }
        else {
            $range = Get-SubnetRange -IpAddress $address.IPAddress -PrefixLength $prefix
        }

        [pscustomobject]@{
            InterfaceAlias = $address.InterfaceAlias
            LocalIp = $address.IPAddress
            PrefixLength = $prefix
            ScanPrefixLength = $prefix
            Range = $range
            ManualOnly = $manualOnly
            Note = $note
        }
    }
}

function Select-LanSubnet {
    param([object[]]$Subnets)

    if ($Subnets.Count -eq 0) {
        throw "No LAN IPv4 address was found."
    }

    if ($Subnets.Count -eq 1) {
        return $Subnets[0]
    }

    Write-Host ""
    Write-Host "Multiple LAN subnets were found:"
    for ($i = 0; $i -lt $Subnets.Count; $i++) {
        $subnet = $Subnets[$i]
        if ($subnet.ManualOnly) {
            Write-Host ("[{0}] {1}  local {2}/{3}  manual IP - {4}" -f ($i + 1), $subnet.InterfaceAlias, $subnet.LocalIp, $subnet.PrefixLength, $subnet.Note)
        }
        else {
            $first = ConvertFrom-UInt32Ip -IpNumber $subnet.Range.First
            $last = ConvertFrom-UInt32Ip -IpNumber $subnet.Range.Last
            Write-Host ("[{0}] {1}  local {2}/{3}  scan {4}-{5}" -f ($i + 1), $subnet.InterfaceAlias, $subnet.LocalIp, $subnet.PrefixLength, $first, $last)
        }
    }

    while ($true) {
        $choice = Read-Host "Select subnet number [1]"
        if ([string]::IsNullOrWhiteSpace($choice)) {
            return $Subnets[0]
        }

        $index = 0
        if ([int]::TryParse($choice, [ref]$index) -and $index -ge 1 -and $index -le $Subnets.Count) {
            return $Subnets[$index - 1]
        }

        Write-Host "Please enter a number from 1 to $($Subnets.Count)." -ForegroundColor Yellow
    }
}

function Test-TcpPortAsync {
    param(
        [string[]]$IpAddresses,
        [int]$TcpPort,
        [int]$Timeout,
        [int]$Limit
    )

    $pending = New-Object System.Collections.Generic.List[object]
    $openHosts = New-Object System.Collections.Generic.List[string]
    $total = $IpAddresses.Count
    $started = 0
    $completed = 0

    while ($completed -lt $total) {
        while ($started -lt $total -and $pending.Count -lt $Limit) {
            $ip = $IpAddresses[$started]
            $client = [System.Net.Sockets.TcpClient]::new()
            $task = $client.ConnectAsync($ip, $TcpPort)
            $pending.Add([pscustomobject]@{
                Ip = $ip
                Client = $client
                Task = $task
                StartedAt = [DateTime]::UtcNow
            })
            $started++
        }

        for ($i = $pending.Count - 1; $i -ge 0; $i--) {
            $item = $pending[$i]
            $elapsed = ([DateTime]::UtcNow - $item.StartedAt).TotalMilliseconds

            if ($item.Task.IsCompleted -or $elapsed -ge $Timeout) {
                if ($item.Task.IsCompleted -and -not $item.Task.IsFaulted -and -not $item.Task.IsCanceled -and $item.Client.Connected) {
                    $openHosts.Add($item.Ip)
                }

                $item.Client.Dispose()
                $pending.RemoveAt($i)
                $completed++
            }
        }

        $percent = if ($total -eq 0) { 100 } else { [int](($completed / $total) * 100) }
        Write-Progress -Activity "Scanning LAN port $TcpPort" -Status "$completed / $total" -PercentComplete $percent
        Start-Sleep -Milliseconds 20
    }

    Write-Progress -Activity "Scanning LAN port $TcpPort" -Completed
    return $openHosts | Sort-Object { [version]$_ }
}

function Read-ManualProxyIp {
    param([object]$Subnet)

    Write-Host ""
    Write-Host "Skipping scan for $($Subnet.InterfaceAlias) $($Subnet.LocalIp)/$($Subnet.PrefixLength)." -ForegroundColor Yellow
    Write-Host $Subnet.Note

    while ($true) {
        $value = Read-Host "Proxy IP"
        if ($null -eq $value) {
            $value = ""
        }
        $value = $value.Trim()

        $parsed = $null
        if ([System.Net.IPAddress]::TryParse($value, [ref]$parsed) -and $parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            return $parsed.ToString()
        }

        Write-Host "Please enter a valid IPv4 address." -ForegroundColor Yellow
    }
}

function Find-ProxyHosts {
    param(
        [object]$Subnet,
        [int]$TcpPort,
        [int]$Timeout,
        [int]$Limit
    )

    $ips = for ($n = $Subnet.Range.First; $n -le $Subnet.Range.Last; $n++) {
        ConvertFrom-UInt32Ip -IpNumber $n
    }

    $first = ConvertFrom-UInt32Ip -IpNumber $Subnet.Range.First
    $last = ConvertFrom-UInt32Ip -IpNumber $Subnet.Range.Last
    Write-Host ""
    Write-Host "Scanning $($Subnet.InterfaceAlias): $first - $last, port $TcpPort ..."
    if ($Subnet.Note) {
        Write-Host $Subnet.Note -ForegroundColor DarkYellow
    }

    return Test-TcpPortAsync -IpAddresses $ips -TcpPort $TcpPort -Timeout $Timeout -Limit $Limit
}

function Select-ProxyHost {
    param(
        [string[]]$Hosts,
        [int]$TcpPort
    )

    if ($Hosts.Count -eq 0) {
        Write-Host ""
        Write-Host "No device with open port $TcpPort was found." -ForegroundColor Yellow
        if (Read-YesNo -Prompt "Enter proxy IP manually" -Default $true) {
            return Read-Text -Prompt "Proxy IP" -Default "127.0.0.1"
        }

        return $null
    }

    Write-Host ""
    Write-Host "Devices with open port ${TcpPort}:"
    for ($i = 0; $i -lt $Hosts.Count; $i++) {
        Write-Host ("[{0}] {1}:{2}" -f ($i + 1), $Hosts[$i], $TcpPort)
    }

    while ($true) {
        $choice = Read-Host "Select device number, or type another IP [1]"
        if ([string]::IsNullOrWhiteSpace($choice)) {
            return $Hosts[0]
        }

        $index = 0
        if ([int]::TryParse($choice, [ref]$index) -and $index -ge 1 -and $index -le $Hosts.Count) {
            return $Hosts[$index - 1]
        }

        $parsedIp = $null
        if ([System.Net.IPAddress]::TryParse($choice, [ref]$parsedIp)) {
            return $choice
        }

        Write-Host "Please enter a list number or a valid IP address." -ForegroundColor Yellow
    }
}

function Notify-ProxyChanged {
    $signature = @"
using System;
using System.Runtime.InteropServices;

public static class WinInetNotify {
    [DllImport("wininet.dll", SetLastError = true)]
    public static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
}
"@

    if (-not ("WinInetNotify" -as [type])) {
        Add-Type -TypeDefinition $signature
    }

    # INTERNET_OPTION_SETTINGS_CHANGED = 39, INTERNET_OPTION_REFRESH = 37
    [void][WinInetNotify]::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
    [void][WinInetNotify]::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
}

function Set-WindowsProxy {
    param(
        [string]$ProxyHost,
        [int]$ProxyPort,
        [string]$ProxyScheme,
        [string]$BypassList
    )

    $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    $proxyAddress = "${ProxyHost}:${ProxyPort}"

    $proxyServer = $proxyAddress

    Set-ItemProperty -Path $regPath -Name ProxyEnable -Value 1
    Set-ItemProperty -Path $regPath -Name ProxyServer -Value $proxyServer
    Set-ItemProperty -Path $regPath -Name ProxyOverride -Value $BypassList
    Notify-ProxyChanged

    Write-Host "Windows proxy enabled: $proxyServer" -ForegroundColor Green
}

function Disable-WindowsProxy {
    $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"

    Set-ItemProperty -Path $regPath -Name ProxyEnable -Value 0
    Notify-ProxyChanged

    Write-Host "Windows proxy disabled." -ForegroundColor Green
}

function Set-UserProxyEnvironment {
    param([string]$ProxyUrl)

    $value = if ($ProxyUrl) { $ProxyUrl } else { [NullString]::Value }
    foreach ($name in @("HTTP_PROXY", "HTTPS_PROXY")) {
        [Environment]::SetEnvironmentVariable($name, $value, "User")
    }

    if ($ProxyUrl) {
        Write-Host "Windows user HTTP_PROXY and HTTPS_PROXY set: $ProxyUrl" -ForegroundColor Green
    }
    else {
        Write-Host "Windows user HTTP_PROXY and HTTPS_PROXY removed." -ForegroundColor Green
    }
}

function ConvertTo-ProxyUrl {
    param(
        [string]$ProxyHost,
        [int]$ProxyPort,
        [string]$ProxyScheme
    )

    if ($ProxyScheme -eq "socks") {
        $ProxyScheme = "socks5"
    }

    return "${ProxyScheme}://${ProxyHost}:${ProxyPort}"
}

function Read-EnvFile {
    param([string]$Path)

    $map = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    $order = New-Object System.Collections.Generic.List[string]

    if (-not (Test-Path -LiteralPath $Path)) {
        return @{ Map = $map; Order = $order }
    }

    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8) {
        if ($line -match "^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=") {
            $key = $Matches[1]
            if (-not $map.ContainsKey($key)) {
                $order.Add($key)
            }
            $map[$key] = $line
        }
        else {
            $placeholder = "__RAW_LINE_$($order.Count)__"
            $order.Add($placeholder)
            $map[$placeholder] = $line
        }
    }

    return @{ Map = $map; Order = $order }
}

function Write-EnvFile {
    param(
        [string]$Path,
        [object[]]$Values
    )

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir | Out-Null
    }

    $envData = Read-EnvFile -Path $Path
    $map = $envData.Map
    $order = $envData.Order

    foreach ($item in $Values) {
        $key = $item.Key
        $line = "$key=$($item.Value)"
        if (-not $map.ContainsKey($key)) {
            $order.Add($key)
        }
        $map[$key] = $line
    }

    $lines = foreach ($key in $order) {
        $map[$key]
    }

    Set-Content -LiteralPath $Path -Value $lines -Encoding UTF8
    Write-Host "Codex .env updated: $Path" -ForegroundColor Green
}

function Remove-EnvProxyValues {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Host "Codex .env was not found, nothing to update: $Path"
        return
    }

    $proxyKeys = @(
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "NO_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
        "no_proxy"
    )

    $lines = Get-Content -LiteralPath $Path -Encoding UTF8 |
        Where-Object {
            $line = $_
            -not ($proxyKeys | Where-Object { $line -match "^\s*$($_)\s*=" })
        }

    Set-Content -LiteralPath $Path -Value $lines -Encoding UTF8
    Write-Host "Proxy values removed from Codex .env: $Path" -ForegroundColor Green
}

function Set-CodexEnvProxy {
    param(
        [string]$Path,
        [string]$ProxyUrl,
        [string]$BypassList
    )

    $envValues = @(
        [pscustomobject]@{ Key = "HTTP_PROXY"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "HTTPS_PROXY"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "ALL_PROXY"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "NO_PROXY"; Value = $BypassList }
        [pscustomobject]@{ Key = "http_proxy"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "https_proxy"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "all_proxy"; Value = $ProxyUrl }
        [pscustomobject]@{ Key = "no_proxy"; Value = $BypassList }
    )

    Write-EnvFile -Path $Path -Values $envValues
}

if (-not $EnvPath) {
    $EnvPath = Get-DefaultCodexEnvPath
}

Write-Host ""
Write-Host "Codex / Windows proxy setup" -ForegroundColor Cyan
Write-Host "Port: $Port, scheme: $Scheme"

$action = if ($Disable) {
    "clear"
}
elseif ($Local) {
    "local"
}
else {
    Read-ActionChoice
}

if ($action -eq "clear") {
    if (Read-YesNo -Prompt "Disable Windows system proxy" -Default $true) {
        Disable-WindowsProxy
    }

    if (Read-YesNo -Prompt "Remove Windows user HTTP_PROXY and HTTPS_PROXY" -Default $true) {
        Set-UserProxyEnvironment -ProxyUrl ""
    }

    if (Read-YesNo -Prompt "Remove proxy variables from Codex .env" -Default $true) {
        $EnvPath = Read-Text -Prompt "Codex .env path" -Default $EnvPath
        Remove-EnvProxyValues -Path $EnvPath
    }

    exit 0
}

if ($action -eq "local") {
    $Port = [int](Read-Text -Prompt "Local proxy port" -Default "$Port")
    $proxyHost = Resolve-LocalProxyHost -TcpPort $Port -Timeout $TimeoutMs

    if (-not $proxyHost) {
        Write-Host "Local loopback proxy setup cancelled." -ForegroundColor Yellow
        exit 1
    }

    Complete-ProxySetup -ProxyHost $proxyHost -ProxyPort $Port -ProxyScheme $Scheme -EnvFilePath $EnvPath -BypassList $NoProxy
    exit 0
}

$subnets = @(Get-LanSubnets)
$subnetToScan = Select-LanSubnet -Subnets $subnets
if ($subnetToScan.ManualOnly) {
    $proxyHost = Read-ManualProxyIp -Subnet $subnetToScan
}
else {
    $hosts = @(Find-ProxyHosts -Subnet $subnetToScan -TcpPort $Port -Timeout $TimeoutMs -Limit $ThrottleLimit)
    $proxyHost = Select-ProxyHost -Hosts $hosts -TcpPort $Port
}

if (-not $proxyHost) {
    Write-Host "No proxy host selected. Exit." -ForegroundColor Yellow
    exit 1
}

Complete-ProxySetup -ProxyHost $proxyHost -ProxyPort $Port -ProxyScheme $Scheme -EnvFilePath $EnvPath -BypassList $NoProxy
