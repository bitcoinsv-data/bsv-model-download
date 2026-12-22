# SPDX-License-Identifier: MIT
param(
    [Parameter(Position = 0)][string]$Command,
    [Parameter(Position = 1)][string]$Model,
    [Parameter(Position = 2, ValueFromRemainingArguments = $true)][string[]]$Files,
    [string]$LocalDir,
    [string]$Sha256,
    [string[]]$Server,
    [switch]$DryRun,
    [switch]$VerifySource,
    [switch]$Version,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Write-Host 'error: this script cannot run in PowerShell Constrained Language mode, which this computer uses'
    exit 1
}
$script:Writing = $false
$script:Own = $false
foreach ($x in @([Environment]::GetCommandLineArgs() | Select-Object -Skip 1)) {
    if ($x -match '\A[-/\u2013\u2014\u2015](.+)\z') {
        $k = $Matches[1].ToLowerInvariant()
        if ($k.Length -ge 3 -and 'noexit'.StartsWith($k)) { break }
        if ('file'.StartsWith($k)) { $script:Own = $true; break }
    }
}
$script:Top = $false
$cl = @([Environment]::GetCommandLineArgs() | Select-Object -Skip 1)
for ($i = 0; $i -lt $cl.Count - 1; $i++) {
    if ($cl[$i] -match '\A[-/\u2013\u2014\u2015](.+)\z' -and 'file'.StartsWith($Matches[1].ToLowerInvariant())) {
        try { $script:Top = [IO.Path]::GetFullPath($cl[$i + 1]) -eq $PSCommandPath } catch { }
        break
    }
}
if ([AppDomain]::CurrentDomain.GetData('bsv-model-download-ran')) { $script:Top = $false }
[AppDomain]::CurrentDomain.SetData('bsv-model-download-ran', $true)

$AppVersion = '1.1.1'
$Usage = @"
bsv-model-download $AppVersion
Download an open-weight AI model stored on the BSV blockchain.

Usage:
  powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 list
  powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download MODEL [FILE ...] [options]

  MODEL   a model from the list, e.g. Qwen/Qwen3-0.6B-GGUF, or a manifest ID (TXID_VOUT)
  FILE    only these files (paths as in the model)

Options:
  -LocalDir DIR      folder for the files (default: the model name)
  -Sha256 HASH       SHA-256 of the manifest, to check a manifest ID that is not in the list
  -Server "URL,URL"  use these servers instead of the built-in list: ordinals servers, or URLs
                     with {txid} that return raw transactions, e.g. a BSV node:
                     "http://127.0.0.1:8332/rest/tx/{txid}.bin"
  -DryRun            list the files, sizes and SHA-256, then stop
  -VerifySource      also compare every file with the source repository
  -Version           print the version

The script reads the model's manifest from the BSV blockchain. It downloads
the file pieces from the blockchain over HTTPS through public BSV gateways and
APIs. It requests pieces from several services in parallel and tries another
service if one fails. It checks each piece and each complete file against the
SHA-256 hashes in the manifest. Files keep their original names and folder
structure from the source repository. Run the same command again to resume an
interrupted download.
Windows 10 (version 1803 or later) or Windows 11, nothing to install.
"@

$Servers = @(
    'https://ordinals.gorillapool.io/content/{outpoint}',
    'https://ordfs.network/content/{outpoint}',
    'https://api.1sat.app/content/{outpoint}',
    'https://app.reactonchain.com/content/{outpoint}',
    'https://anvil.sendbsv.com/content/{outpoint}',
    'https://ord-rtr-bsv.com/content/{outpoint}',
    'https://api.whatsonchain.com/v1/bsv/main/tx/{txid}/bin',
    'https://satoshi.io/v1/tx/{txid}/download',
    'https://api.ordnet.io/v1/bsv/tx/{txid}/raw',
    'https://junglebus.gorillapool.io/v1/transaction/get/{txid}/bin'
)
$MinGap = @{ 'api.whatsonchain.com' = 1.0 }
$Models = [ordered]@{
    'Qwen/Qwen3-0.6B-GGUF' = @('c1a089345d1376c9fb946a8fb84b2174dda8f069f9ae838de962f395f0efa50e_0', '35531a2bbea14843366100646a41323d6fe3f48921620cd01aa54b4dbe9039a2')
    'LiquidAI/LFM3-1.7B-GGUF' = @('113f2d275721c3c6ef8d3b7d55dccdf35aeb92ac4c6322abb52177db69116fdf_0', 'eca2f33c8251e3ab453e5928b09c1476e6ae050ccd94a6b7183c12fbfe73b443')
    'tencent/Hy-MT3-1.8B-GGUF' = @('ef91c0e970c383f7950ca1559a97a41a2aca6d1d7048adbdee590d263d6d5292_0', 'dc7b5b77282a44839f361b45f910dc55f437aa4e552e5e5a976ba400f84a7b24')
    'openbmb/MiniCPM5-2B-GGUF' = @('3b6ff3df2b059c3438a2db8c716e0186c2f4fad576e060138e484245fbbe98f4_0', '7fd45b1b7012a267606874a596b8438e625da4ad07238af48472421a631a7da4')
    'google/gemma-4-E2B-it-qat-q4_0-gguf' = @('69685adac4d7778982e4e05ec79c16e287cfb16e2ae5849af16b4ba49d06140e_0', 'ade0e82c7da6264be87b6d1cbaf1df427dbae2c8ecda9848340c760c6a5f94bf')
    'mistralai/Ministral-3-3B-Instruct-2512-GGUF' = @('e18862ca94a080377d22d9c680d44bd9d321c0788d976de348d3231aa62be363_0', '2d1381d40f879e67e53197e2da14c86a22902c7cd9e7efc791197193e69b0a93')
    'ibm-granite/granite-4.2-3b-GGUF' = @('d13f5d6844ac8d69360be19d83cced496f24b63f125a81657960ae1e62bcd863_0', 'c4d51d2e1876095ddd6a6d5f9649ad968dd09ab92d1e8d2159720d01d73686a8')
    'Nanbeige/Nanbeige4.3-3B-GGUF' = @('99880a0a31bf485ca7b322f850c47372a655415d19dfe3543b3e50fcd7559c5c_0', '46d86d1a86a522fb1a59f997e0523ec11f46f5db2f38a1879604f43dd659e793')
    'AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF' = @('52f6819430019c62e092486b025dab3c82407541431f0d3296b7b1e387eacd2d_0', '3b340996ef15fca286ee40d247ef191d5809e6d400e668d99209049970110b33')
}
$InARow = 5
$SecondCopyAfter = 60
$NoData = 300
$NoPiece = 1800
$OneRequest = 300
$ManifestMax = 16MB
$UserAgent = "bsv-model-download/$AppVersion"
$OutpointPattern = '\A[0-9a-f]{64}_\d+\z'
$HashPattern = '\A[0-9a-f]{64}\z'
$RepoPattern = '\A[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}\z'
$WordPattern = '\A[A-Za-z0-9._-]{1,100}\z'
$TextPattern = '\A[ -~]{1,100}\z'
$ReservedPattern = '\A(con|prn|aux|nul|com[0-9\u00b9\u00b2\u00b3]|lpt[0-9\u00b9\u00b2\u00b3])(\..*)?\z'

$Sha = [System.Security.Cryptography.SHA256]::Create()
$script:Cmdlet = $PSCmdlet
$script:Line = ''
$script:Tty = -not [Console]::IsOutputRedirected
$script:Curl = $null
$script:TempDir = $null

$script:Clock = [Diagnostics.Stopwatch]::StartNew()
function Get-Now { return [DateTime]::MinValue + $script:Clock.Elapsed }

function Write-Line([string]$Message) {
    Clear-Line
    $script:Writing = $true
    $script:Cmdlet.WriteObject($Message)
    $script:Writing = $false
}

function Write-Status([string]$Message) {
    if (-not $script:Tty) { return }
    [Console]::Out.Write("`r" + $Message.PadRight($script:Line.Length))
    $script:Line = $Message
}

function Clear-Line {
    if ($script:Line) {
        [Console]::Out.Write("`r" + (' ' * $script:Line.Length) + "`r")
        $script:Line = ''
    }
}

function Get-Hex([byte[]]$Bytes) {
    return ([BitConverter]::ToString($Bytes) -replace '-', '').ToLowerInvariant()
}

function Get-Sha256Hex([byte[]]$Bytes) {
    return Get-Hex $Sha.ComputeHash($Bytes)
}

function Get-SizeText([double]$N) {
    $c = [Globalization.CultureInfo]::InvariantCulture
    if ($N -ge 1e9) { return [string]::Format($c, '{0:F2} GB', $N / 1e9) }
    if ($N -ge 1e6) { return [string]::Format($c, '{0:F2} MB', $N / 1e6) }
    if ($N -ge 1e3) { return [string]::Format($c, '{0:F2} kB', $N / 1e3) }
    return [string]::Format($c, '{0:F0} B', $N)
}

function Get-FilesText([int]$N) {
    if ($N -eq 1) { return '1 file' }
    return "$N files"
}

function Find-Curl {
    $path = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $path) { return $path }
    $cmd = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    throw 'curl.exe was not found. Windows 10 version 1803 or later includes it.'
}

function Start-Get([string]$Url, [string]$Name, [long]$Limit) {
    if ($Url -match '[\x00-\x20"]' -or $Name -notmatch '\A[A-Za-z0-9._-]+\z') { throw "not a valid request: $Url" }
    $target = Join-Path $script:TempDir $Name
    if ([IO.File]::Exists($target)) { [IO.File]::Delete($target) }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:Curl
    $psi.WorkingDirectory = $script:TempDir
    $psi.Arguments = '-q -f -s -S -L --proto =http,https --proto-redir =http,https --connect-timeout 30 --speed-time 60 --speed-limit 1 --max-filesize ' + $Limit + ' -A "' + $UserAgent + '" -w "%{http_code}" -o "' + $Name + '" "' + $Url + '"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    return [System.Diagnostics.Process]::Start($psi)
}

function Get-Url([string]$Template, [string]$Outpoint) {
    $txid = $Outpoint.Split('_')[0]
    return $Template.Replace('{outpoint}', $Outpoint).Replace('{txid}', $txid)
}

function Get-Limit([string]$Template, [long]$Size) {
    if ($Template.Contains('{txid}')) { return 2 * $Size + 1MB }
    return $Size
}

function Get-PartLength([string]$Path) {
    $fi = New-Object System.IO.FileInfo $Path
    if ($fi.Exists) { return $fi.Length }
    return [long]0
}

function Read-VarInt([byte[]]$B, [long]$I) {
    if ($I -ge $B.Length) { throw 'transaction is cut short' }
    $x = $B[$I]
    if ($x -lt 0xfd) { return @([long]$x, ($I + 1)) }
    $w = 8
    if ($x -eq 0xfd) { $w = 2 } elseif ($x -eq 0xfe) { $w = 4 }
    if ($I + $w -ge $B.Length) { throw 'transaction is cut short' }
    if ($w -eq 2) { return @([long][BitConverter]::ToUInt16($B, $I + 1), ($I + 3)) }
    if ($w -eq 4) { return @([long][BitConverter]::ToUInt32($B, $I + 1), ($I + 5)) }
    $v = [BitConverter]::ToUInt64($B, $I + 1)
    if ($v -gt [long]::MaxValue) { throw 'transaction is not valid' }
    return @([long]$v, ($I + 9))
}

function Get-OutputScript([byte[]]$Tx, [int]$Vout) {
    $ef = $Tx.Length -gt 10 -and $Tx[4] -eq 0 -and $Tx[5] -eq 0 -and $Tx[6] -eq 0 -and $Tx[7] -eq 0 -and $Tx[8] -eq 0 -and $Tx[9] -eq 0xef
    $i = [long]4
    if ($ef) { $i = [long]10 }
    $v = Read-VarInt $Tx $i; $n = $v[0]; $i = $v[1]
    if ($n -gt $Tx.Length) { throw 'transaction is not valid' }
    for ($k = 0; $k -lt $n; $k++) {
        $i += 36
        $v = Read-VarInt $Tx $i; $i = $v[1] + $v[0] + 4
        if ($ef) {
            $i += 8
            $v = Read-VarInt $Tx $i; $i = $v[1] + $v[0]
        }
    }
    $v = Read-VarInt $Tx $i; $n = $v[0]; $i = $v[1]
    if ($n -gt $Tx.Length) { throw 'transaction is not valid' }
    for ($k = 0; $k -lt $n; $k++) {
        $i += 8
        $v = Read-VarInt $Tx $i; $len = $v[0]; $i = $v[1]
        if ($k -eq $Vout) {
            if ($i + $len -gt $Tx.Length) { throw 'transaction is cut short' }
            return @($i, $len)
        }
        $i += $len
    }
    throw "transaction has no output $Vout"
}

function Get-Pushes([byte[]]$Tx, [long]$Start, [long]$Length) {
    $list = New-Object 'System.Collections.Generic.List[object]'
    $i = $Start
    $end = $Start + $Length
    while ($i -lt $end) {
        $op = $Tx[$i]
        $i += 1
        $n = [long]-1
        if ($op -ge 1 -and $op -le 75) { $n = $op }
        elseif ($op -eq 76 -and $i + 1 -le $end) { $n = $Tx[$i]; $i += 1 }
        elseif ($op -eq 77 -and $i + 2 -le $end) { $n = [BitConverter]::ToUInt16($Tx, $i); $i += 2 }
        elseif ($op -eq 78 -and $i + 4 -le $end) { $n = [BitConverter]::ToUInt32($Tx, $i); $i += 4 }
        elseif ($op -ge 76 -and $op -le 78) { break }
        if ($n -lt 0) {
            $list.Add(@($op, $i, [long]0)) | Out-Null
            continue
        }
        if ($i + $n -gt $end) { $n = $end - $i }
        $list.Add(@($op, $i, [long]$n)) | Out-Null
        $i += $n
    }
    return , $list
}

function Get-Inscription([byte[]]$Tx, [int]$Vout) {
    $o = Get-OutputScript $Tx $Vout
    $p = Get-Pushes $Tx $o[0] $o[1]
    for ($k = 0; $k -lt $p.Count - 2; $k++) {
        if ($p[$k][0] -ne 0 -or $p[$k + 1][0] -ne 0x63 -or $p[$k + 2][2] -ne 3) { continue }
        $s = $p[$k + 2][1]
        if ($Tx[$s] -ne 0x6f -or $Tx[$s + 1] -ne 0x72 -or $Tx[$s + 2] -ne 0x64) { continue }
        $j = $k + 3
        while ($j -lt $p.Count -and $p[$j][0] -ne 0x68) {
            if ($p[$j][0] -eq 0) {
                $j += 1
                $ms = New-Object System.IO.MemoryStream
                while ($j -lt $p.Count -and $p[$j][0] -ne 0x68) {
                    $ms.Write($Tx, [int]$p[$j][1], [int]$p[$j][2])
                    $j += 1
                }
                return , $ms.ToArray()
            }
            $j += 2
        }
    }
    throw 'no inscription in this output'
}

function Get-TxId([byte[]]$Tx) {
    $h = $Sha.ComputeHash($Sha.ComputeHash($Tx))
    [Array]::Reverse($h)
    return Get-Hex $h
}

function Get-RawTx([byte[]]$Bytes, [string]$TxId) {
    if ((Get-TxId $Bytes) -eq $TxId) { return , $Bytes }
    $text = [Text.Encoding]::ASCII.GetString($Bytes).Trim()
    $hex = ''
    if ($text.StartsWith('{')) {
        foreach ($x in [regex]::Matches($text, '"hex"\s*:\s*"([0-9a-fA-F]{120,})"')) {
            if ($x.Groups[1].Length -gt $hex.Length) { $hex = $x.Groups[1].Value }
        }
    }
    elseif ($text -match '\A[0-9a-fA-F]+\z') { $hex = $text }
    if ($hex -and $hex.Length % 2 -eq 0) {
        $tx = [System.Runtime.Remoting.Metadata.W3cXsd2001.SoapHexBinary]::Parse($hex).Value
        if ((Get-TxId $tx) -eq $TxId) { return , $tx }
    }
    throw 'transaction does not match its ID'
}

function Read-Answer([string]$Template, [string]$Outpoint, $Proc, [string]$Part, $Size, [long]$Limit, [bool]$Over) {
    $code = $Proc.StandardOutput.ReadToEnd().Trim()
    $err = $Proc.StandardError.ReadToEnd().Trim()
    $a = & {
        if ($code -eq '404') { return @{ Kind = 'missing'; Why = 'HTTP 404' } }
        if ($code -eq '429' -or $code -eq '503') { return @{ Kind = 'busy'; Why = "HTTP $code" } }
        if ($code -match '\A5\d\d\z') { return @{ Kind = 'unreachable'; Why = "HTTP $code" } }
        if ($code -match '\A4\d\d\z') { return @{ Kind = 'bad'; Why = "HTTP $code" } }
        if ($Over -or $Proc.ExitCode -eq 63) { return @{ Kind = 'bad'; Why = 'answer too long' } }
        if ($Proc.ExitCode -ne 0) {
            if (-not $err) { $err = "curl exit code $($Proc.ExitCode)" }
            return @{ Kind = 'unreachable'; Why = $err }
        }
        if ($code -ne '200') { return @{ Kind = 'bad'; Why = "HTTP $code" } }
        try {
            if ((Get-PartLength $Part) -gt $Limit) { throw 'answer too long' }
            $bytes = [IO.File]::ReadAllBytes($Part)
            if ($Template.Contains('{txid}')) {
                $txid, $vout = $Outpoint.Split('_')
                $bytes = Get-Inscription (Get-RawTx $bytes $txid) ([int]$vout)
            }
            if ($null -ne $Size -and $bytes.Length -ne $Size) { throw 'wrong length' }
            return @{ Kind = 'ok'; Data = $bytes }
        }
        catch {
            return @{ Kind = 'bad'; Why = $_.Exception.Message }
        }
    }
    $a.Code = $code
    return $a
}

function Invoke-Once([string]$Url, [string]$Name, [long]$Limit) {
    $part = Join-Path $script:TempDir $Name
    $proc = Start-Get $Url $Name $Limit
    $end = (Get-Now).AddSeconds($OneRequest)
    $over = $false
    $late = $false
    while (-not $proc.WaitForExit(500)) {
        if ((Get-PartLength $part) -gt $Limit + 1MB) { $over = $true }
        elseif ((Get-Now) -gt $end) { $late = $true }
        if ($over -or $late) {
            try { $proc.Kill() } catch { }
            $proc.WaitForExit()
            break
        }
    }
    return @{ Proc = $proc; Part = $part; Over = $over; Late = $late }
}

function Get-Once([string]$Template, [string]$Outpoint) {
    $limit = Get-Limit $Template $ManifestMax
    $r = Invoke-Once (Get-Url $Template $Outpoint) 'manifest.part' $limit
    if ($r.Late) { $a = @{ Kind = 'unreachable'; Why = 'timed out' } }
    else { $a = Read-Answer $Template $Outpoint $r.Proc $r.Part $null $limit $r.Over }
    $r.Proc.Dispose()
    return $a
}

function Test-SafePath([string]$Path) {
    $parts = $Path.Split('/')
    foreach ($p in $parts) {
        if ($p -eq '' -or $p -eq '.' -or $p -eq '..' -or $p -ne $p.TrimEnd(' .') -or $p -match '[\\:*?"<>|\x00-\x1f\x7f-\x9f]' -or $p -match $ReservedPattern -or $p.EndsWith('.incomplete', [StringComparison]::OrdinalIgnoreCase)) {
            throw "unsafe path in the manifest: $Path"
        }
    }
    return , $parts
}

function Test-Manifest($M) {
    foreach ($k in 'repo_id', 'revision', 'license', 'files') {
        if ($M.PSObject.Properties.Name -notcontains $k) { throw "$k is missing" }
    }
    if (-not ($M.repo_id -is [string] -and $M.repo_id -cmatch $RepoPattern -and -not $M.repo_id.Contains('..') -and
              $M.revision -is [string] -and $M.revision -cmatch $WordPattern -and $M.license -is [string] -and $M.license -cmatch $TextPattern)) {
        throw 'repo_id, revision or license is not valid'
    }
    $seen = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($f in @($M.files)) {
        $key = ((Test-SafePath $f.path) -join '/').ToLowerInvariant()
        if ($seen.ContainsKey($key)) { throw "two files with the same name: $($seen[$key]) and $($f.path)" }
        $seen[$key] = $f.path
        $sum = [long]0
        foreach ($c in @($f.chunks)) {
            if ($c.outpoint -notmatch $OutpointPattern -or $c.sha256 -notmatch $HashPattern -or -not ($c.size_bytes -is [int] -or $c.size_bytes -is [long]) -or [long]$c.size_bytes -le 0 -or [long]$c.size_bytes -gt $ManifestMax) {
                throw "the entry for $($f.path) is not valid"
            }
            $sum += [long]$c.size_bytes
        }
        if (-not ($f.size_bytes -is [int] -or $f.size_bytes -is [long]) -or $sum -ne [long]$f.size_bytes -or $f.sha256 -notmatch $HashPattern) { throw "the entry for $($f.path) is not valid" }
    }
    $keys = New-Object string[] $seen.Count
    $seen.Keys.CopyTo($keys, 0)
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    foreach ($key in $keys) {
        $i = [Array]::BinarySearch($keys, $key + '/', [StringComparer]::Ordinal)
        if ($i -lt 0) { $i = -bnot $i }
        if ($i -lt $keys.Length -and $keys[$i].StartsWith($key + '/', [StringComparison]::Ordinal)) { throw "$($seen[$key]) is both a file and a folder" }
    }
}

function Get-Manifest([string]$Outpoint, $Hash, $List) {
    $raw = @($List | Where-Object { $_.Contains('{txid}') })
    $other = @($List | Where-Object { -not $_.Contains('{txid}') })
    if ($null -eq $Hash -and $raw.Count -eq 0) {
        throw "these servers cannot prove the manifest is genuine: add -Sha256 with the manifest's SHA-256"
    }
    $order = $raw
    if ($null -ne $Hash) { $order = $raw + $other }
    $why = ''
    $final = ''
    $t0 = Get-Now
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        if ($attempt -gt 0) { Start-Sleep -Seconds (5 * $attempt) }
        $retry = @()
        foreach ($s in $order) {
            $a = Get-Once $s $Outpoint
            if ($a.Kind -ne 'ok') {
                $why = $a.Why
                if ($a.Kind -eq 'unreachable' -or $a.Kind -eq 'busy') { $retry += $s }
                elseif (-not $final) { $final = $a.Why }
                continue
            }
            $bad = ''
            if ($a.Data.Length -gt $ManifestMax) { $bad = 'answer too long' }
            elseif ($null -ne $Hash -and (Get-Sha256Hex $a.Data) -ne $Hash) { $bad = 'SHA-256 does not match' }
            else {
                try {
                    $m = [Text.Encoding]::UTF8.GetString($a.Data) | ConvertFrom-Json
                    Test-Manifest $m
                    return $m
                }
                catch {
                    $msg = $_.Exception.Message
                    if ($msg.Length -gt 150) { $msg = $msg.Substring(0, 150) }
                    $bad = "this ID is not a valid model manifest ($msg)"
                }
            }
            if (-not $final) { $final = $bad }
        }
        $order = $retry
        if ($order.Count -eq 0 -or ((Get-Now) - $t0).TotalSeconds -gt $OneRequest) { break }
    }
    if ($final) { $why = $final }
    throw "the manifest could not be downloaded ($why)"
}

function Select-Files($M, $Names) {
    $all = @($M.files)
    if (-not $Names -or @($Names).Count -eq 0) { return , $all }
    $known = @($all | ForEach-Object { $_.path })
    $bad = @($Names | Where-Object { $known -cnotcontains $_ })
    if ($bad.Count -gt 0) {
        $sorted = [string[]]$known
        [Array]::Sort($sorted, [StringComparer]::Ordinal)
        throw "not in this model: $($bad -join ', '). Files: $($sorted -join ', ')"
    }
    return , @($all | Where-Object { $Names -ccontains $_.path })
}

function Get-FileSha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-Usable($P, [int]$S, [bool]$Second) {
    return ($Second -or -not $P.Failed.Contains($S)) -and -not $P.Missing.Contains($S) -and -not $P.Bad.Contains($S)
}

function Get-NextPiece([int]$S) {
    $st = $script:State[$S]
    if ($st.Scanned -ne $script:QueueVer) {
        for ($k = 0; $k -lt $script:Queue.Count; $k++) {
            $p = $script:Queue[$k]
            if (-not $p.Failed.Contains($S) -and -not $p.Missing.Contains($S) -and -not $p.Bad.Contains($S)) {
                $script:Queue.RemoveAt($k)
                return $p
            }
        }
        $st.Scanned = $script:QueueVer
    }
    $now = Get-Now
    foreach ($p in $script:Flight) {
        if (-not $p.Done -and $p.Fetchers.Count -eq 1 -and -not $p.Fetchers.ContainsKey($S) -and ($now - $p.Started).TotalSeconds -gt $SecondCopyAfter -and (Test-Usable $p $S $true)) {
            return $p
        }
    }
    return $null
}

function Set-Fatal([string]$Message) {
    if (-not $script:Fatal) { $script:Fatal = $Message }
}

function Update-Piece($P) {
    $every = 0..($script:List.Count - 1)
    $live = @($every | Where-Object { -not $script:State[$_].Down -or $script:State[$_].Heard })
    $gone = $every.Count - $live.Count
    $note = ''
    if ($gone -eq 1) { $note = '; 1 server could not be reached' }
    elseif ($gone -gt 1) { $note = "; $gone servers could not be reached" }
    if ($live.Count -gt 0) {
        $allMissing = $true
        $allBad = $true
        foreach ($s in $live) {
            if (-not $P.Missing.Contains($s)) { $allMissing = $false }
            if (-not $P.Missing.Contains($s) -and -not $P.Bad.Contains($s)) { $allBad = $false }
        }
        if ($allMissing) { Set-Fatal "piece $($P.I + 1) of $($P.Job.Path) was not found on any server$note"; return }
        if ($allBad) {
            $what = 'every server sent wrong data'
            if ($P.Missing.Count -gt 0) { $what = 'the servers sent wrong data or do not have it' }
            Set-Fatal "piece $($P.I + 1) of $($P.Job.Path): $what ($($P.BadWhy))$note"
            return
        }
    }
    else { $live = $every }
    foreach ($s in $live) {
        if (-not $P.Missing.Contains($s) -and -not $P.Failed.Contains($s) -and -not $P.Bad.Contains($s)) { return }
    }
    if ($P.Failed.Count -gt 0) {
        $P.Failed.Clear()
        $script:QueueVer += 1
    }
}

function Start-Piece([int]$S, $P) {
    $st = $script:State[$S]
    $st.Limit = Get-Limit $script:List[$S] $P.Size
    $st.Proc = Start-Get (Get-Url $script:List[$S] $P.Op) "$S.part" $st.Limit
    $st.Piece = $P
    $st.Part = Join-Path $script:TempDir "$S.part"
    $st.Seen = [long]0
    $st.Over = $false
    $st.Next = (Get-Now).AddSeconds($st.Gap)
    if ($P.Fetchers.Count -eq 0) {
        $P.Started = Get-Now
        $script:Flight.Add($P) | Out-Null
    }
    $P.Fetchers[$S] = $st.Proc
}

function Measure-Part($St) {
    $len = Get-PartLength $St.Part
    if ($len -gt $St.Seen) {
        $script:Bytes += $len - $St.Seen
        $St.Seen = $len
        $script:LastData = Get-Now
    }
    return $len
}

function Watch-Piece([int]$S) {
    $st = $script:State[$S]
    $len = Measure-Part $st
    if ($len -gt $st.Limit + 1MB -and -not $st.Over) {
        $st.Over = $true
        try { $st.Proc.Kill() } catch { }
    }
}

function Complete-Piece([int]$S) {
    $st = $script:State[$S]
    Measure-Part $st | Out-Null
    $p = $st.Piece
    $proc = $st.Proc
    $st.Proc = $null
    $st.Piece = $null
    $p.Fetchers.Remove($S)
    if ($p.Fetchers.Count -eq 0) { $script:Flight.Remove($p) | Out-Null }
    if ($p.Done) { $proc.Dispose(); return }
    $a = Read-Answer $script:List[$S] $p.Op $proc $st.Part $p.Size $st.Limit $st.Over
    $proc.Dispose()
    if ($a.Kind -ne 'unreachable' -or ($a.Code -match '\A[1-9]\d\d\z' -and $a.Code -notmatch '\A5')) { $st.Heard = $true }
    if ($a.Kind -eq 'ok' -and (Get-Sha256Hex $a.Data) -ne $p.Hash) { $a = @{ Kind = 'bad'; Why = 'SHA-256 does not match' } }
    if ($a.Kind -eq 'ok') {
        $p.Done = $true
        $st.Row = 0
        $st.Down = $false
        $script:LastOk = Get-Now
        $script:LastData = $script:LastOk
        $script:BytesOk = $script:Bytes
        $script:Peak = [long]0
        $script:Touched.Remove($p) | Out-Null
        foreach ($other in @($p.Fetchers.Keys)) {
            try { $p.Fetchers[$other].Kill() } catch { }
        }
        $p.Job.Stream.Seek($p.Offset, [IO.SeekOrigin]::Begin) | Out-Null
        $p.Job.Stream.Write($a.Data, 0, $a.Data.Length)
        $p.Job.Left -= 1
        $script:Got += $a.Data.Length
        return
    }
    $script:Why = $a.Why
    $wentDown = $false
    if ($a.Kind -eq 'missing') { $p.Missing.Add($S) | Out-Null }
    else {
        $p.Failed.Add($S) | Out-Null
        if ($a.Kind -eq 'busy') { $st.Next = (Get-Now).AddSeconds(5) }
        else {
            if ($a.Kind -eq 'bad') {
                $p.Bad.Add($S) | Out-Null
                $p.BadWhy = $a.Why
            }
            $st.Row += 1
            if ($st.Row -ge $InARow -and -not $st.Down) {
                $st.Down = $true
                $wentDown = $true
            }
            $rest = [Math]::Min($st.Row, 10)
            if ($st.Down) { $rest = 30 }
            $st.Next = (Get-Now).AddSeconds($rest)
        }
    }
    if ($p.Fetchers.Count -eq 0 -and -not $script:Queue.Contains($p)) {
        $script:Queue.Add($p)
        $sorted = @($script:Queue | Sort-Object { $_.Job.Path }, { $_.I })
        $script:Queue.Clear()
        foreach ($q in $sorted) { $script:Queue.Add($q) }
        $script:QueueVer += 1
    }
    if (-not $script:Touched.Contains($p)) { $script:Touched.Add($p) | Out-Null }
    if ($wentDown) {
        foreach ($q in $script:Touched.ToArray()) {
            if (-not $q.Done -and $q.Fetchers.Count -eq 0) { Update-Piece $q }
        }
    }
    elseif ($p.Fetchers.Count -eq 0) { Update-Piece $p }
}

function Initialize-Job($Job) {
    $f = $Job.File
    $dir = Split-Path -Parent $Job.Dest
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if ((Test-Path -LiteralPath $Job.Dest -PathType Leaf) -and (Get-Item -LiteralPath $Job.Dest).Length -eq [long]$f.size_bytes -and (Get-FileSha256 $Job.Dest) -eq $f.sha256) {
        Write-Line "$($Job.Path): already downloaded, OK"
        return , @()
    }
    $have = New-Object 'System.Collections.Generic.HashSet[int]'
    $old = Test-Path -LiteralPath $Job.Tmp -PathType Leaf
    $inUse = "$($Job.Path).incomplete is being used by another process, such as another download of the same file. Wait for that process to finish, then run the same command again"
    try { $fs = [IO.File]::Open($Job.Tmp, 'OpenOrCreate', 'ReadWrite', 'Read') }
    catch [IO.IOException] {
        if ($_.Exception.HResult -eq -2147024864 -or $_.Exception.HResult -eq -2147024863) { $script:InUse = $true; throw $inUse }
        throw
    }
    try { $fs.Lock(4611686018427387904, 1) }
    catch [IO.IOException] {
        if ($_.Exception.HResult -eq -2147024864 -or $_.Exception.HResult -eq -2147024863) { $fs.Close(); $script:InUse = $true; throw $inUse }
    }
    $Job.Stream = $fs
    if ($old) {
        Write-Line "$($Job.Path): checking the part already downloaded"
        $off = [long]0
        $i = 0
        foreach ($c in @($f.chunks)) {
            $size = [int]$c.size_bytes
            if ($fs.Length -ge $off + $size) {
                $buf = New-Object byte[] $size
                $fs.Seek($off, [IO.SeekOrigin]::Begin) | Out-Null
                $read = 0
                while ($read -lt $size) {
                    $r = $fs.Read($buf, $read, $size - $read)
                    if ($r -le 0) { break }
                    $read += $r
                }
                if ($read -eq $size -and (Get-Sha256Hex $buf) -eq $c.sha256) { $have.Add($i) | Out-Null }
            }
            $off += $size
            $i += 1
        }
    }
    $list = New-Object 'System.Collections.Generic.List[object]'
    $off = [long]0
    $i = 0
    foreach ($c in @($f.chunks)) {
        if (-not $have.Contains($i)) {
            $list.Add([pscustomobject]@{
                Job = $Job; I = $i; Op = $c.outpoint; Size = [long]$c.size_bytes; Hash = $c.sha256; Offset = $off
                Done = $false; Failed = (New-Object 'System.Collections.Generic.HashSet[int]')
                Missing = (New-Object 'System.Collections.Generic.HashSet[int]'); Bad = (New-Object 'System.Collections.Generic.HashSet[int]')
                Fetchers = @{}; Started = (Get-Now); BadWhy = ''
            })
        }
        $off += [long]$c.size_bytes
        $i += 1
    }
    $Job.Left = $list.Count
    if ($have.Count -gt 0) { Write-Line "$($Job.Path): resuming, $($have.Count) of $(@($f.chunks).Count) pieces already there" }
    return , $list
}

function Complete-Job($Job) {
    $Job.Stream.SetLength([long]$Job.File.size_bytes)
    $Job.Stream.Flush()
    $Job.Stream.Seek(0, [IO.SeekOrigin]::Begin) | Out-Null
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = Get-Hex ($sha.ComputeHash($Job.Stream)) } finally { $sha.Dispose() }
    $Job.Stream.Close()
    $Job.Stream = $null
    if ($hash -ne $Job.File.sha256) { return $false }
    if (Test-Path -LiteralPath $Job.Dest -PathType Container) { throw "$($Job.Path) is a folder" }
    if (Test-Path -LiteralPath $Job.Dest -PathType Leaf) { Remove-Item -LiteralPath $Job.Dest -Force }
    [IO.File]::Move($Job.Tmp, $Job.Dest)
    return $true
}

function Invoke-Download($M, [string]$Root, $Names, $List) {
    $files = Select-Files $M $Names
    $total = [long]0
    foreach ($f in $files) { $total += [long]$f.size_bytes }
    Write-Line "$($M.repo_id) (revision $($M.revision.Substring(0, [Math]::Min(7, $M.revision.Length))), $($M.license)): $(Get-FilesText $files.Count), $(Get-SizeText $total) -> $Root"
    $rootFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root)
    $jobs = @()
    $need = [long]0
    foreach ($f in $files) {
        $dest = $rootFull
        foreach ($part in (Test-SafePath $f.path)) { $dest = Join-Path $dest $part }
        $job = [pscustomobject]@{ File = $f; Path = $f.path; Dest = $dest; Tmp = "$dest.incomplete"; Stream = $null; Left = 0; Todo = $false }
        $jobs += $job
        if (-not ((Test-Path -LiteralPath $dest -PathType Leaf) -and (Get-Item -LiteralPath $dest).Length -eq [long]$f.size_bytes)) {
            $job.Todo = $true
            $need += [long]$f.size_bytes
            if (Test-Path -LiteralPath $job.Tmp) { $need -= (Get-Item -LiteralPath $job.Tmp).Length }
        }
    }
    $fsName = ''
    try { $fsName = [string](New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot($rootFull))).DriveFormat } catch { }
    if ($fsName -match '^FAT') {
        foreach ($j in $jobs) {
            if ([long]$j.File.size_bytes -gt 4294967295 -and $j.Todo) {
                throw "$($j.Path) ($(Get-SizeText $j.File.size_bytes)) is too large for $($rootFull): its file system ($fsName) cannot hold files larger than 4 GB. Choose a folder on another drive with -LocalDir"
            }
        }
    }
    if (-not (Test-Path -LiteralPath $rootFull)) { New-Item -ItemType Directory -Path $rootFull -Force | Out-Null }
    $free = $null
    try { $free = (New-Object System.IO.DriveInfo ([IO.Path]::GetPathRoot($rootFull))).AvailableFreeSpace } catch { }
    if ($null -ne $free -and $need -gt $free) { throw "not enough disk space: $(Get-SizeText $need) needed, $(Get-SizeText $free) free" }
    $script:List = $List
    $script:Queue = New-Object 'System.Collections.Generic.List[object]'
    $script:Flight = New-Object 'System.Collections.Generic.List[object]'
    $script:Touched = New-Object 'System.Collections.Generic.List[object]'
    $script:Fatal = $null
    $script:InUse = $false
    $script:Why = ''
    $script:Got = [long]0
    $script:Bytes = [long]0
    $script:BytesOk = [long]0
    $script:Peak = [long]0
    $script:QueueVer = 0
    $script:State = @()
    foreach ($s in $List) {
        $gap = 0.0
        $h = $s.Split('/')[2]
        if ($MinGap.Contains($h)) { $gap = $MinGap[$h] }
        $script:State += [pscustomobject]@{ Proc = $null; Piece = $null; Part = $null; Next = (Get-Now); Gap = $gap; Row = 0; Down = $false; Heard = $false; Scanned = -1; Limit = [long]0; Seen = [long]-1; Over = $false }
    }
    $failed = @()
    try {
        $todo = [long]0
        foreach ($job in $jobs) {
            foreach ($p in (Initialize-Job $job)) {
                $script:Queue.Add($p)
                $todo += $p.Size
            }
        }
        $active = New-Object 'System.Collections.Generic.List[object]'
        foreach ($job in $jobs) { if ($null -ne $job.Stream) { $active.Add($job) } }
        $t0 = Get-Now
        $script:LastData = Get-Now
        $script:LastOk = $script:LastData
        $tick = $script:LastData
        while ($active.Count -gt 0) {
            $tickNow = Get-Now
            if (($tickNow - $tick).TotalSeconds -gt 30) {
                $lost = $tickNow - $tick
                $script:LastData += $lost
                if ($script:LastData -gt $tickNow) { $script:LastData = $tickNow }
                $script:LastOk += $lost
                if ($script:LastOk -gt $tickNow) { $script:LastOk = $tickNow }
            }
            $tick = $tickNow
            for ($s = 0; $s -lt $List.Count; $s++) {
                $st = $script:State[$s]
                if ($null -eq $st.Proc) { continue }
                if ($st.Proc.HasExited) { Complete-Piece $s } else { Watch-Piece $s }
            }
            $sizes = [long]0
            foreach ($p in $script:Flight) { foreach ($k in $p.Fetchers.Keys) { $sizes += $script:State[$k].Limit } }
            if ($sizes -gt $script:Peak) { $script:Peak = $sizes }
            if (-not $script:Fatal -and ($script:Queue.Count -gt 0 -or $script:Flight.Count -gt 0)) {
                $why = ''
                if ($script:Why) { $why = " ($($script:Why))" }
                if (((Get-Now) - $script:LastData).TotalSeconds -gt $NoData) {
                    Set-Fatal "no data from any server for $($NoData / 60) minutes$why"
                }
                elseif (((Get-Now) - $script:LastOk).TotalSeconds -gt $NoPiece) {
                    $wait = ((Get-Now) - $script:LastOk).TotalSeconds
                    $since = $script:Bytes - $script:BytesOk
                    if ($since -lt $wait * 1024 -or $since -gt 2 * $script:Peak) {
                        Set-Fatal "no piece could be downloaded for $([Math]::Floor($wait / 60)) minutes$why"
                    }
                }
            }
            if ($script:Fatal) { throw $script:Fatal }
            $now = Get-Now
            for ($s = 0; $s -lt $List.Count; $s++) {
                $st = $script:State[$s]
                if ($null -eq $st.Proc -and $now -ge $st.Next) {
                    $p = Get-NextPiece $s
                    if ($null -ne $p) { Start-Piece $s $p }
                }
            }
            foreach ($job in $active.ToArray()) {
                if ($job.Left -eq 0) {
                    $active.Remove($job) | Out-Null
                    if (Complete-Job $job) { Write-Line "$($job.Path): OK" }
                    else {
                        $failed += $job.Path
                        Write-Line "$($job.Path): FAILED (SHA-256 does not match)"
                    }
                }
            }
            if ($active.Count -gt 0 -and $todo -gt 0) {
                $rate = $script:Got / [Math]::Max(((Get-Now) - $t0).TotalSeconds, 0.001)
                Write-Status ("Downloading: {0}% of {1}, {2}/s" -f [Math]::Floor($script:Got * 100 / $todo), (Get-SizeText $todo), (Get-SizeText $rate))
            }
            Start-Sleep -Milliseconds 100
        }
    }
    catch {
        $msg = $_.Exception.Message
        foreach ($job in $jobs) {
            if ($null -ne $job.Stream) { $job.Stream.Close(); $job.Stream = $null }
        }
        if (-not $script:InUse -and @($jobs | Where-Object { Test-Path -LiteralPath $_.Tmp }).Count -gt 0) { $msg = "$msg. Run the same command again to resume" }
        throw $msg
    }
    finally {
        foreach ($st in $script:State) {
            if ($null -ne $st.Proc) { try { $st.Proc.Kill(); $st.Proc.WaitForExit(5000) | Out-Null } catch { } }
        }
        foreach ($job in $jobs) {
            if ($null -ne $job.Stream) { $job.Stream.Close(); $job.Stream = $null }
        }
    }
    if ($failed.Count -gt 0) { throw "$(Get-FilesText $failed.Count) did not match the SHA-256. Run the same command again to repair" }
    if ($VerifySource) { Invoke-VerifySource $M $rootFull $files }
    Write-Line "Done: $(Get-FilesText $files.Count) in $Root"
}

function Invoke-VerifySource($M, [string]$RootFull, $Files) {
    $url = "https://huggingface.co/api/models/$($M.repo_id)/tree/$($M.revision)?recursive=1"
    $note = '. The downloaded files match the manifest'
    $t0 = Get-Now
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        if ($attempt -gt 0) { Start-Sleep -Seconds (5 * $attempt) }
        $r = Invoke-Once $url 'tree.json' $ManifestMax
        $code = $r.Proc.StandardOutput.ReadToEnd().Trim()
        $err = $r.Proc.StandardError.ReadToEnd().Trim()
        $why = ''
        if ($r.Late) { $why = 'timed out' }
        elseif ($r.Over -or $r.Proc.ExitCode -eq 63 -or (Get-PartLength $r.Part) -gt $ManifestMax) { $why = 'answer too long' }
        elseif ($code -match '\A[1-9]\d\d\z' -and $code -ne '200') { $why = "HTTP $code" }
        elseif ($r.Proc.ExitCode -ne 0) {
            $why = $err
            if (-not $why) { $why = "curl exit code $($r.Proc.ExitCode)" }
        }
        $r.Proc.Dispose()
        if (-not $why) { break }
        if ($why -eq 'answer too long' -or ($why -like 'HTTP *' -and $code -notmatch '\A(429|5\d\d)\z')) { break }
        if (((Get-Now) - $t0).TotalSeconds -gt $OneRequest) { break }
    }
    if ($why -like 'HTTP *') { throw "the source repository answered $why$note" }
    if ($why) { throw "the source repository could not be reached ($why)$note" }
    $tree = New-Object 'System.Collections.Generic.Dictionary[string,object]'
    try {
        $items = ConvertFrom-Json ([IO.File]::ReadAllText($r.Part))
        if ($null -eq $items) { throw 'not a list' }
        foreach ($x in $items) { if ($x.type -ceq 'file') { $tree[[string]$x.path] = $x } }
    }
    catch { throw "the source repository sent an answer that is not a file list$note" }
    Write-Line 'Comparing with the source repository:'
    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    foreach ($f in $Files) {
        if (-not $tree.ContainsKey($f.path)) { throw "$($f.path) is not in the source repository" }
        $x = $tree[$f.path]
        if ($x.PSObject.Properties.Name -contains 'lfs' -and $null -ne $x.lfs) {
            $same = $x.lfs.oid -eq $f.sha256 -and [long]$x.lfs.size -eq [long]$f.size_bytes
        }
        else {
            $dest = $RootFull
            foreach ($p in (Test-SafePath $f.path)) { $dest = Join-Path $dest $p }
            $b = [IO.File]::ReadAllBytes($dest)
            $head = [Text.Encoding]::ASCII.GetBytes("blob $($b.Length)`0")
            $all = New-Object byte[] ($head.Length + $b.Length)
            [Buffer]::BlockCopy($head, 0, $all, 0, $head.Length)
            [Buffer]::BlockCopy($b, 0, $all, $head.Length, $b.Length)
            $same = (Get-Hex $sha1.ComputeHash($all)) -eq $x.oid
        }
        if ($same) { Write-Line "$($f.path): same" }
        else {
            Write-Line "$($f.path): DIFFERENT"
            throw "$($f.path) differs from the source repository"
        }
    }
}

function Invoke-Main {
    if ($Version) { Write-Line "bsv-model-download $AppVersion"; return }
    if ($Help -or -not $Command -or $Command -eq 'help') { Write-Line $Usage; return }
    if ($Command -eq 'list') {
        foreach ($k in $Models.Keys) { Write-Line "$k  $($Models[$k][0])" }
        return
    }
    if ($Command -ne 'download') { throw "unknown command: $Command. Run with -Help" }
    if (-not $Model) { throw 'name a model. Run: list' }
    foreach ($n in @($Files)) { if ($n -and $n.StartsWith('-')) { throw "unknown option: $n. Run with -Help" } }
    $script:Curl = Find-Curl
    $list = $Servers
    if ($Server) {
        $list = @()
        foreach ($entry in $Server) {
            foreach ($s in $entry.Split(',')) {
                $s = $s.Trim()
                if (-not $s) { continue }
                if (-not $s.Contains('{')) { $s = $s.TrimEnd('/') + '/content/{outpoint}' }
                if ($s -notmatch '\Ahttps?://[^/\s"]+') { throw "not a server URL: $s" }
                $list += $s
            }
        }
    }
    $hash = $null
    $outpoint = $null
    foreach ($k in $Models.Keys) { if ($k -ceq $Model) { $outpoint = $Models[$k][0]; $hash = $Models[$k][1] } }
    if ($null -eq $outpoint) {
        if ($Model -cnotmatch $OutpointPattern) { throw "$Model is not in the list. Run: list" }
        $outpoint = $Model
        foreach ($v in $Models.Values) { if ($v[0] -ceq $outpoint) { $hash = $v[1] } }
    }
    if ($Sha256) {
        if ($null -ne $hash -and $Sha256.ToLowerInvariant() -ne $hash) { throw '-Sha256 does not match this manifest' }
        $hash = $Sha256.ToLowerInvariant()
    }
    $old = (Get-Date).AddHours(-1)
    Get-ChildItem ([IO.Path]::GetTempPath()) -Directory -Filter 'bsv-model-download-*' -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationTime -lt $old -and -not (Get-ChildItem -LiteralPath $_.FullName -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $old }) } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    $script:TempDir = Join-Path ([IO.Path]::GetTempPath()) ("bsv-model-download-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:TempDir -Force | Out-Null
    $m = Get-Manifest $outpoint $hash $list
    $chosen = Select-Files $m $Files
    if ($DryRun) {
        foreach ($f in $chosen) { Write-Line ('{0}  {1,14}  {2}' -f $f.sha256, $f.size_bytes, $f.path) }
        return
    }
    $here = (Get-Location).ProviderPath.TrimEnd('\')
    if ($script:Top -or ($here -eq $PSHOME.TrimEnd('\') -and [Environment]::CurrentDirectory.TrimEnd('\') -ne $here)) {
        Set-Location -LiteralPath ([Environment]::CurrentDirectory)
    }
    $root = $LocalDir
    if (-not $root) { $root = $m.repo_id.Split('/')[-1] }
    Invoke-Download $m $root $Files $list
}

$code = 0
$done = $false
try {
    Invoke-Main
    $done = $true
}
catch {
    $done = $true
    Clear-Line
    [Console]::Error.WriteLine("error: " + ($_.Exception.Message -replace '[\x00-\x1f\x7f-\x9f]', '?'))
    $code = 1
}
finally {
    if ($script:TempDir -and (Test-Path -LiteralPath $script:TempDir)) {
        Remove-Item -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not $done -and -not $script:Writing) {
        Clear-Line
        [Console]::Error.WriteLine('Stopped. Run the same command again to resume.')
        if ($script:Own) { [Environment]::Exit(1) }
    }
}
exit $code
