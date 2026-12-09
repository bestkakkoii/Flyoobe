# Windows PowerShell 5.1. Resolve one official x64 product, independently of Fido's release catalog.
# Protocol evidence: Microsoft's Windows 11 page and its linked sdsbase client script, 2026-12-09.
# The page binds the release, product ID and language hash. The descriptor is never refreshed in a run.
# Session initialization sends only server-issued values; a refusal is terminal, not an evasion trigger.
# Verified client: https://www.microsoft.com/foxtrot/etc.clientlibs/sds/components/content/sdsbase/v1/sdsbase/clientlibs/site.ACSHASHc7397f5ac1fa8aca922e7809bb92ef4d.min.js
# Client SHA256: C1D4DB9AFE6901968D45425B757CA37A4549075C27411599D99286AFB5F52C8F.
Set-StrictMode -Version Latest

function Get-MediaField($Value, [string]$Name) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [Collections.IDictionary]) { return $Value[$Name] }
    $property = $Value.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Protect-MediaSourceText([string]$Text) {
    # JSON may escape slashes, including another escaping layer inside an error string.
    $text_value = [regex]::Replace($Text, '\\+/', '/')
    return [regex]::Replace($text_value, '(?i)(https://[^\s?<>"'']+)\?[^\s<>"'']+', '$1?[redacted]')
}

function Write-MediaSourceProgress([string]$Operation, [string]$Message) {
    $run_state = Get-Variable -Name run_state -Scope Script -ErrorAction SilentlyContinue
    $progress_clock = Get-Variable -Name progress_clock -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $run_state -and $null -ne $run_state.Value -and $null -ne $progress_clock -and $null -ne $progress_clock.Value -and
        $null -ne (Get-Command -Name Write-UpgradeProgress -CommandType Function -ErrorAction SilentlyContinue)) {
        Write-UpgradeProgress -Kind indeterminate -Activity $Operation -Message $Message -Force
    } else { Write-Information -InformationAction Continue -MessageData $Message }
}

function Add-MediaSecondaryError([Exception]$Primary, $Record, [string]$Operation) {
    $entry = [pscustomobject]@{ operation = $Operation; error = Protect-MediaSourceText $Record.Exception.ToString() }
    $existing = @()
    if ($Primary.Data.Contains('media_source_secondary_errors')) { $existing = @($Primary.Data['media_source_secondary_errors']) }
    $Primary.Data['media_source_secondary_errors'] = @($existing) + $entry
}

function Get-MediaSha256([byte[]]$Bytes) {
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($algorithm.ComputeHash($Bytes)).Replace('-', '') }
    finally { $algorithm.Dispose() }
}

function Read-MediaResponseBody($Response, $Clock, [int]$TimeoutSeconds, [int]$MaximumBytes, [bool]$DecodeText = $true) {
    $stream = $null; $memory = $null; $primary_error = $null
    try {
        if ($Response.ContentLength -gt $MaximumBytes) { throw [IO.InvalidDataException]::new("Official response exceeds the $MaximumBytes byte limit.") }
        $stream = $Response.GetResponseStream()
        if ($null -eq $stream) { throw [IO.InvalidDataException]::new('The official response has no readable body.') }
        $memory = New-Object IO.MemoryStream
        $buffer = New-Object byte[] 8192
        while ($true) {
            $remaining = [int][Math]::Floor($TimeoutSeconds * 1000 - $Clock.Elapsed.TotalMilliseconds)
            if ($remaining -le 0) { throw [TimeoutException]::new('The official response exceeded its total request time limit.') }
            $read_task = $stream.ReadAsync($buffer, 0, $buffer.Length)
            if (!$read_task.Wait($remaining)) { throw [TimeoutException]::new('Reading the official response exceeded its total request time limit.') }
            $count = $read_task.GetAwaiter().GetResult()
            if ($count -eq 0) { break }
            if ($memory.Length + $count -gt $MaximumBytes) { throw [IO.InvalidDataException]::new("Official response exceeds the $MaximumBytes byte limit.") }
            $memory.Write($buffer, 0, $count)
        }
        $bytes = $memory.ToArray()
        $content = ''
        if ($DecodeText) {
            $encoding = New-Object Text.UTF8Encoding($false, $true)
            $content = $encoding.GetString($bytes).TrimStart([char]0xFEFF)
        }
        return [pscustomobject]@{ content = $content; sha256 = Get-MediaSha256 $bytes; bytes = $bytes.Length }
    } catch { $primary_error = $_; throw }
    finally {
        $cleanup_failure = $null
        foreach ($resource in @($memory, $stream)) {
            if ($null -ne $resource) {
                try { $resource.Dispose() }
                catch {
                    if ($null -ne $primary_error) { Add-MediaSecondaryError $primary_error.Exception $_ 'response_stream_dispose' }
                    elseif ($null -eq $cleanup_failure) { $cleanup_failure = $_ }
                    else { Add-MediaSecondaryError $cleanup_failure.Exception $_ 'response_stream_dispose' }
                }
            }
        }
        if ($null -ne $cleanup_failure) { throw $cleanup_failure }
    }
}

function Get-MediaHttpRequest([uri]$Url, [int]$TimeoutSeconds) {
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.AllowAutoRedirect = $false
    $request.Timeout = $TimeoutSeconds * 1000
    $request.ReadWriteTimeout = $TimeoutSeconds * 1000
    $request.Referer = 'https://www.microsoft.com/en-us/software-download/windows11'
    return $request
}

function Invoke-MediaRequest {
    [CmdletBinding()]
    param([uri]$Url, [string]$Operation, [ValidateRange(1, 30)][int]$TimeoutSeconds = 30, [ValidateRange(1, 2097152)][int]$MaximumBytes = 2MB)
    $allowed = ($Url.DnsSafeHost -eq 'www.microsoft.com' -and $Url.AbsolutePath -in @(
        '/en-us/software-download/windows11',
        '/software-download-connector/api/getskuinformationbyproductedition',
        '/software-download-connector/api/GetProductDownloadLinksBySku')) -or
        ($Url.DnsSafeHost -eq 'vlscppe.microsoft.com' -and $Url.AbsolutePath -eq '/tags') -or
        ($Url.DnsSafeHost -eq 'ov-df.microsoft.com' -and $Url.AbsolutePath -in @('/mdt.js', '/'))
    if (!$Url.IsAbsoluteUri -or $Url.Scheme -ne 'https' -or $Url.Port -ne 443 -or $Url.UserInfo -or $Url.Fragment -or !$allowed) {
        throw [Security.SecurityException]::new('The media request endpoint is outside the verified Microsoft protocol.')
    }
    $request = Get-MediaHttpRequest $Url $TimeoutSeconds
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $response = $null; $primary_error = $null
    try {
        $response = $request.GetResponse()
        if ([int]$response.StatusCode -ne 200) {
            $failure = [IO.InvalidDataException]::new("Microsoft $Operation returned HTTP $([int]$response.StatusCode); redirects are not followed.")
            $failure.Data['media_source_http_status'] = [int]$response.StatusCode
            throw $failure
        }
        $decode_text = $Operation -notin @('initialize_download_session', 'confirm_server_session_data')
        return Read-MediaResponseBody $response $clock $TimeoutSeconds $MaximumBytes $decode_text
    } catch {
        $primary_error = $_
        $cause = $primary_error.Exception
        while ($null -ne $cause.InnerException -and $cause -isnot [Net.WebException]) { $cause = $cause.InnerException }
        $context = [ordered]@{ operation = $Operation; endpoint = $Url.GetLeftPart([UriPartial]::Path); timeout_seconds = $TimeoutSeconds }
        if ($cause -is [Net.WebException]) {
            $context.web_status = [string]$cause.Status
            if ($null -ne $cause.Response) {
                $response = $cause.Response
                $context.http_status = [int]$response.StatusCode
                $context.azure_reference = $response.Headers['X-Azure-Ref']
                try {
                    $body = Read-MediaResponseBody $response $clock $TimeoutSeconds $MaximumBytes
                    $primary_error.Exception.Data['media_source_response'] = Protect-MediaSourceText $body.content
                } catch { Add-MediaSecondaryError $primary_error.Exception $_ 'read_http_error_body' }
            }
        }
        $primary_error.Exception.Data['media_source_request'] = [pscustomobject]$context
        $message = "微软官方媒体请求失败（$Operation；$($context.endpoint)）：$($primary_error.Exception.Message)"
        if ($context.Contains('http_status') -and $context.http_status -in @(403, 429)) {
            if ($Operation -in @('discover_official_release', 'verify_official_page')) {
                $message += '。官方版本及哈希页面拒绝或限制了此请求，已停止自动重试。指定下载链接或本地 ISO 也必须先取得此页的官方校验值，请恢复官方页面访问后重试。'
            } else { $message += '。服务拒绝或限制了此请求，已停止自动重试。可在微软下载页取得官方链接或 ISO，再使用指定来源功能；仍会核对官方哈希及媒体内容。' }
        }
        throw [InvalidOperationException]::new($message, $primary_error.Exception)
    } finally {
        $cleanup_failure = $null
        try { $request.Abort() }
        catch {
            if ($null -ne $primary_error) { Add-MediaSecondaryError $primary_error.Exception $_ 'request_abort' }
            else { $cleanup_failure = $_ }
        }
        if ($null -ne $response) {
            try { $response.Dispose() }
            catch {
                if ($null -ne $primary_error) { Add-MediaSecondaryError $primary_error.Exception $_ 'response_dispose' }
                elseif ($null -eq $cleanup_failure) { $cleanup_failure = $_ }
                else { Add-MediaSecondaryError $cleanup_failure.Exception $_ 'response_dispose' }
            }
        }
        if ($null -ne $cleanup_failure) { throw $cleanup_failure }
    }
}

function Get-MediaHtmlAttribute([string]$Attributes, [string]$Name) {
    $pattern = '(?is)(?:^|\s)' + [regex]::Escape($Name) + '\s*=\s*(?:"(?<double>[^"]*)"|''(?<single>[^'']*)'')'
    $found = [regex]::Matches($Attributes, $pattern, [Text.RegularExpressions.RegexOptions]::None, [TimeSpan]::FromSeconds(2))
    if ($found.Count -gt 1) { throw [IO.InvalidDataException]::new("Duplicate official HTML attribute: $Name.") }
    if ($found.Count -eq 0) { return $null }
    return [Net.WebUtility]::HtmlDecode($found[0].Groups['double'].Value + $found[0].Groups['single'].Value)
}

function ConvertFrom-MediaHtmlText([string]$Html) {
    $text_value = [regex]::Replace($Html, '<[^>]*>', ' ', [Text.RegularExpressions.RegexOptions]::None, [TimeSpan]::FromSeconds(2))
    return [regex]::Replace([Net.WebUtility]::HtmlDecode($text_value), '\s+', ' ').Trim()
}

function ConvertFrom-OfficialMediaPage {
    [CmdletBinding()]
    param([string]$Html, $Language, [string]$ObservedUtc = ([DateTime]::UtcNow.ToString('o')), [string]$PageSha256 = '')
    if ([string]::IsNullOrWhiteSpace($Html) -or $Html.Length -gt 2MB) { throw [IO.InvalidDataException]::new('The official download page is empty or exceeds the parser limit.') }
    foreach ($field in @('culture', 'hash_label', 'fido_language')) {
        if ([string]::IsNullOrWhiteSpace([string](Get-MediaField $Language $field))) { throw [ArgumentException]::new("Missing media language field: $field.") }
    }
    $timeout = [TimeSpan]::FromSeconds(2)
    $plain = ConvertFrom-MediaHtmlText $Html
    $release_matches = [regex]::Matches($plain, '(?i)\bCurrent\s+release\s*:\s*(?<title>Windows\s+11\b.{0,160}?\bVersion\s+(?<release>[0-9]{2}H[12]))(?=[\s)]|$)', [Text.RegularExpressions.RegexOptions]::None, $timeout)
    if ($release_matches.Count -ne 1) { throw [IO.InvalidDataException]::new('微软下载页未提供唯一可识别的 Windows 11 最新版本，已停止版本猜测。') }
    $selections = @()
    foreach ($select in [regex]::Matches($Html, '(?is)<select\b(?<attributes>[^>]*)>(?<content>.*?)</select>', [Text.RegularExpressions.RegexOptions]::None, $timeout)) {
        if ((Get-MediaHtmlAttribute $select.Groups['attributes'].Value 'id') -eq 'product-edition') { $selections += $select }
    }
    if ($selections.Count -ne 1) { throw [IO.InvalidDataException]::new('The official page must contain exactly one x64 product selector.') }
    $products = @()
    foreach ($option in [regex]::Matches($selections[0].Groups['content'].Value, '(?is)<option\b(?<attributes>[^>]*)>(?<label>.*?)</option>', [Text.RegularExpressions.RegexOptions]::None, $timeout)) {
        $id = Get-MediaHtmlAttribute $option.Groups['attributes'].Value 'value'
        if (!$id -or $id -eq 'null') { continue }
        $name = ConvertFrom-MediaHtmlText $option.Groups['label'].Value
        if ($id -notmatch '^[1-9][0-9]{0,9}\z' -or $name -notmatch '(?i)^Windows\s+11\s*\(multi-edition\s+ISO\s+for\s+x64\s+devices\)\z') {
            throw [IO.InvalidDataException]::new('The official product selector contains an unexpected product or architecture.')
        }
        $products += [pscustomobject]@{ id = $id; name = $name }
    }
    if ($products.Count -ne 1) { throw [IO.InvalidDataException]::new('The official page must identify exactly one x64 multi-edition product.') }
    $hashes = @()
    foreach ($row in [regex]::Matches($Html, '(?is)<tr\b[^>]*>(?<content>.*?)</tr>', [Text.RegularExpressions.RegexOptions]::None, $timeout)) {
        $cells = [regex]::Matches($row.Groups['content'].Value, '(?is)<td\b[^>]*>(?<content>.*?)</td>', [Text.RegularExpressions.RegexOptions]::None, $timeout)
        if ($cells.Count -lt 1 -or (ConvertFrom-MediaHtmlText $cells[0].Groups['content'].Value) -cne $Language.hash_label) { continue }
        if ($cells.Count -ne 2) { throw [IO.InvalidDataException]::new('The selected language hash row has an unexpected column count.') }
        $hash = ConvertFrom-MediaHtmlText $cells[1].Groups['content'].Value
        if ($hash -notmatch '^[A-Fa-f0-9]{64}\z') { throw [IO.InvalidDataException]::new('The selected language SHA256 is malformed.') }
        $hashes += $hash.ToUpperInvariant()
    }
    if ($hashes.Count -ne 1) { throw [IO.InvalidDataException]::new("微软下载页未提供唯一可识别的 $($Language.culture) 官方 SHA256。") }
    $endpoints = @()
    foreach ($input_tag in [regex]::Matches($Html, '(?is)<input\b(?<attributes>[^>]*)>', [Text.RegularExpressions.RegexOptions]::None, $timeout)) {
        if ((Get-MediaHtmlAttribute $input_tag.Groups['attributes'].Value 'id') -eq 'endpoint-svc') {
            $endpoints += Get-MediaHtmlAttribute $input_tag.Groups['attributes'].Value 'value'
        }
    }
    if ($endpoints.Count -ne 1 -or $endpoints[0] -cne 'https://www.microsoft.com/software-download-connector/api/') {
        throw [Security.SecurityException]::new('The official download connector differs from the verified Microsoft endpoint.')
    }
    if (!$PageSha256) { $PageSha256 = Get-MediaSha256 ([Text.Encoding]::UTF8.GetBytes($Html)) }
    if ($PageSha256 -notmatch '^[A-Fa-f0-9]{64}\z') { throw [ArgumentException]::new('The page snapshot SHA256 is malformed.') }
    return [pscustomobject][ordered]@{
        schema_version = 1; release = $release_matches[0].Groups['release'].Value.ToUpperInvariant()
        release_label = $release_matches[0].Groups['title'].Value
        product_id = $products[0].id; product_name = $products[0].name
        culture = $Language.culture; architecture = 'x64'; hash_label = $Language.hash_label; sha256 = $hashes[0]
        source = 'https://www.microsoft.com/en-us/software-download/windows11'; api_endpoint = $endpoints[0]
        observed_utc = $ObservedUtc; page_sha256 = $PageSha256.ToUpperInvariant()
        protocol_profile = '606624d44113'; protocol_verified_utc = '2026-12-09'
    }
}

function Get-OfficialMediaDescriptor($Language) {
    Write-MediaSourceProgress 'discover_official_release' '正在查询微软官方最新 Windows 11 版本、x64 产品及语言哈希…'
    $page = Invoke-MediaRequest -Url 'https://www.microsoft.com/en-us/software-download/windows11' -Operation 'discover_official_release'
    try { $descriptor = ConvertFrom-OfficialMediaPage -Html $page.content -Language $Language -PageSha256 $page.sha256 }
    catch {
        $_.Exception.Data['media_source_operation'] = 'parse_official_page'
        $_.Exception.Data['media_source_page_sha256'] = $page.sha256
        $_.Exception.Data['media_source_response'] = Protect-MediaSourceText $page.content
        throw
    }
    Write-MediaSourceProgress 'official_release_resolved' ("已确认官方最新版本：Windows 11 $($descriptor.release)；$($descriptor.culture)；x64。")
    return $descriptor
}

function Get-OfficialHash($Language = (Get-LanguageProfile '0804')) { return (Get-OfficialMediaDescriptor $Language).sha256 }

function Assert-MediaApiResponse($Response, [string]$Operation) {
    if ($null -eq $Response -or $Response -is [array] -or $Response -is [string] -or $Response -is [ValueType]) { throw [IO.InvalidDataException]::new("Microsoft $Operation did not return a JSON object.") }
    $errors = Get-MediaField $Response 'Errors'
    if ($null -eq $errors) { return }
    $restriction = $false; $summary = @()
    foreach ($entry in @($errors)) {
        $key = [string](Get-MediaField $entry 'Key'); $type = [string](Get-MediaField $entry 'Type'); $value = [string](Get-MediaField $entry 'Value')
        if ($key -eq 'ErrorSettings.SentinelReject' -or $type -eq '9') { $restriction = $true }
        $summary += "$key [Type=$type]: $value"
    }
    $message = Protect-MediaSourceText ($summary -join '; ')
    if ($message.Length -gt 4096) { $message = $message.Substring(0, 4096) + ' [完整错误保留于诊断资料]' }
    if ($restriction) { $message += '。微软服务已明确拒绝自动请求；请从微软下载页复制官方链接或选择已下载的官方 ISO，系统仍会核对官方哈希及媒体内容。' }
    $failure = [InvalidOperationException]::new("Microsoft $Operation 响应失败：$message")
    $failure.Data['media_source_operation'] = $Operation
    $failure.Data['media_source_api_errors'] = Protect-MediaSourceText (ConvertTo-Json -InputObject @($errors) -Depth 16 -Compress)
    $failure.Data['media_source_restriction'] = $restriction
    throw $failure
}

function ConvertFrom-MediaApiText([string]$Content, [string]$Operation) {
    try {
        $value = ConvertFrom-Json -InputObject $Content -ErrorAction Stop
        Assert-MediaApiResponse $value $Operation
        return $value
    } catch {
        $_.Exception.Data['media_source_operation'] = $Operation
        $_.Exception.Data['media_source_response'] = Protect-MediaSourceText $Content
        throw
    }
}

function Select-MediaSku($Response, $Language, $Descriptor) {
    Assert-MediaApiResponse $Response 'resolve_language_sku'
    $selected = @()
    foreach ($sku in @(Get-MediaField $Response 'Skus')) {
        if ([string](Get-MediaField $sku 'Language') -ieq $Language.fido_language) { $selected += $sku }
    }
    if ($selected.Count -ne 1) { throw [IO.InvalidDataException]::new("Microsoft product $($Descriptor.product_id) did not provide one exact $($Language.culture) language SKU.") }
    $id = [string](Get-MediaField $selected[0] 'Id')
    if ($id -notmatch '^[1-9][0-9]{0,9}\z') { throw [IO.InvalidDataException]::new('The Microsoft language SKU identifier is malformed.') }
    return $id
}

function Select-MediaDownload($Response, $Language, $Descriptor) {
    Assert-MediaApiResponse $Response 'resolve_download_link'
    $selected = @()
    foreach ($option in @(Get-MediaField $Response 'ProductDownloadOptions')) {
        if ([string](Get-MediaField $option 'DownloadType') -match '^(?:1|IsoX64)\z') { $selected += $option }
    }
    if ($selected.Count -ne 1) { throw [IO.InvalidDataException]::new('Microsoft did not provide exactly one x64 download link for the selected language SKU.') }
    $language_name = [string](Get-MediaField $selected[0] 'Language')
    if ($language_name -and $language_name -ine $Language.fido_language -and $language_name -ine $Language.culture) { throw [IO.InvalidDataException]::new('The download link language differs from the selected system language.') }
    $uri = Assert-OfficialUrl ([string](Get-MediaField $selected[0] 'Uri'))
    if ($uri.AbsolutePath -notmatch '(?i)\.iso\z') { throw [IO.InvalidDataException]::new('Microsoft returned a non-ISO download path.') }
    $release_parts = [regex]::Matches($uri.AbsolutePath, '(?i)(?:^|[_/-])(?<release>[0-9]{2}H[12])(?=[_./-]|$)')
    foreach ($part in $release_parts) {
        if ($part.Groups['release'].Value -ine $Descriptor.release) { throw [IO.InvalidDataException]::new('The download URL release conflicts with the captured official page.') }
    }
    $expires = [string](Get-MediaField $Response 'DownloadExpirationDatetime')
    if ($expires) {
        $expiry = [DateTimeOffset]::MinValue
        if (![DateTimeOffset]::TryParse($expires, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$expiry) -or $expiry -le [DateTimeOffset]::UtcNow) {
            throw [IO.InvalidDataException]::new('Microsoft returned an invalid or already-expired download link.')
        }
    }
    return $uri
}

function Invoke-MediaResolverRequest([uri]$Url, [string]$Operation, $Clock) {
    $remaining = [int][Math]::Floor(180 - $Clock.Elapsed.TotalSeconds)
    if ($remaining -lt 1) { throw [TimeoutException]::new('The official media resolver exceeded its 180 second budget.') }
    $message = switch ($Operation) {
        'initialize_download_session' { '正在建立微软下载会话…' }
        'read_server_session_data' { '正在读取微软下载会话资料…' }
        'confirm_server_session_data' { '正在确认微软下载会话…' }
        'resolve_language_sku' { '正在读取官方系统语言选项…' }
        'resolve_download_link' { '正在获取官方系统下载链接…' }
        default { '正在请求微软官方媒体资料…' }
    }
    Write-MediaSourceProgress $Operation $message
    return Invoke-MediaRequest -Url $Url -Operation $Operation -TimeoutSeconds ([Math]::Min(30, $remaining))
}

function Get-MediaSessionData([string]$Content) {
    # The official script repeats the same server nonce in its URL and iframe URL.
    # Multiple identical references are expected; conflicting server values are not guessed.
    $tokens = [regex]::Matches($Content, '[?&]w=([A-Fa-f0-9]+)(?=[&"'']|\z)')
    $ticks = [regex]::Matches($Content, 'rticks="\+?([0-9]+)')
    $token_values = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $tick_values = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($token in $tokens) { $null = $token_values.Add($token.Groups[1].Value) }
    foreach ($tick in $ticks) { $null = $tick_values.Add($tick.Groups[1].Value) }
    if ($token_values.Count -ne 1 -or $tick_values.Count -ne 1 -or @($token_values)[0].Length -gt 4096 -or @($tick_values)[0].Length -gt 20) {
        $failure = [IO.InvalidDataException]::new('Microsoft session data no longer matches the verified protocol; use the official download page to obtain a URL or ISO.')
        $failure.Data['media_source_operation'] = 'read_server_session_data'
        $failure.Data['media_source_response'] = Protect-MediaSourceText $Content
        $failure.Data['media_source_session_fields'] = [pscustomobject]@{ w_occurrences = $tokens.Count; distinct_w = $token_values.Count; rticks_occurrences = $ticks.Count; distinct_rticks = $tick_values.Count }
        throw $failure
    }
    return [pscustomobject]@{ w = @($token_values)[0]; rticks = @($tick_values)[0] }
}

function Resolve-OfficialIso($Language, $Descriptor) {
    if ($null -eq $Descriptor -or $Descriptor.culture -cne $Language.culture -or $Descriptor.hash_label -cne $Language.hash_label -or
        $Descriptor.architecture -cne 'x64' -or $Descriptor.product_id -notmatch '^[1-9][0-9]{0,9}\z' -or $Descriptor.release -notmatch '^[0-9]{2}H[12]\z' -or
        $Descriptor.sha256 -notmatch '^[A-F0-9]{64}\z' -or $Descriptor.page_sha256 -notmatch '^[A-F0-9]{64}\z' -or
        $Descriptor.api_endpoint -cne 'https://www.microsoft.com/software-download-connector/api/' -or $Descriptor.protocol_profile -cne '606624d44113') {
        throw [ArgumentException]::new('A matching, captured official media descriptor is required; the resolver will not select another release or language.')
    }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $session = [Guid]::NewGuid().ToString()
    $null = Invoke-MediaResolverRequest -Url ("https://vlscppe.microsoft.com/tags?org_id=y6jn8c31&session_id=$session") -Operation 'initialize_download_session' -Clock $clock
    $challenge = Invoke-MediaResolverRequest -Url ("https://ov-df.microsoft.com/mdt.js?instanceId=560dc9f3-1aa5-4a2f-b63c-9e18f8d0e175&PageId=si&session_id=$session") -Operation 'read_server_session_data' -Clock $clock
    $session_data = Get-MediaSessionData $challenge.content
    $epoch = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $reply = "https://ov-df.microsoft.com/?session_id=$session&CustomerId=560dc9f3-1aa5-4a2f-b63c-9e18f8d0e175&PageId=si&w=$($session_data.w)&mdt=$epoch&rticks=$($session_data.rticks)"
    $null = Invoke-MediaResolverRequest -Url $reply -Operation 'confirm_server_session_data' -Clock $clock
    $query = "profile=$($Descriptor.protocol_profile)&friendlyFileName=undefined&Locale=en-US&sessionID=$session"
    $language_response = Invoke-MediaResolverRequest -Url ($Descriptor.api_endpoint + 'getskuinformationbyproductedition?' + $query + '&productEditionId=' + $Descriptor.product_id + '&SKU=undefined') -Operation 'resolve_language_sku' -Clock $clock
    $languages = ConvertFrom-MediaApiText $language_response.content 'resolve_language_sku'
    try { $sku_id = Select-MediaSku $languages $Language $Descriptor }
    catch { $_.Exception.Data['media_source_response'] = Protect-MediaSourceText $language_response.content; throw }
    $link_response = Invoke-MediaResolverRequest -Url ($Descriptor.api_endpoint + 'GetProductDownloadLinksBySku?' + $query + '&productEditionId=undefined&SKU=' + $sku_id) -Operation 'resolve_download_link' -Clock $clock
    $downloads = ConvertFrom-MediaApiText $link_response.content 'resolve_download_link'
    try { $uri = Select-MediaDownload $downloads $Language $Descriptor }
    catch { $_.Exception.Data['media_source_response'] = Protect-MediaSourceText $link_response.content; throw }
    Write-MediaSourceProgress 'official_iso_resolved' ("已获取 Windows 11 $($Descriptor.release) $($Descriptor.culture) 的官方 x64 媒体链接。")
    return $uri
}
