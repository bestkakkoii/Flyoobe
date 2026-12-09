# Portable contract tests. -Network reads one official HTML page; no ISO or OS operations are performed.
param([switch]$Network)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/media_source.ps1"
. "$PSScriptRoot/hardware_policy.ps1"
$script:passed = 0

function Assert-SourceCondition([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:passed++
}

function Get-SourceFailure([scriptblock]$Action, [string]$Contains = '') {
    $record = $null
    try { $null = & $Action 6>$null } catch { $record = $_ }
    Assert-SourceCondition ($null -ne $record) 'Expected an attributable failure.'
    if ($Contains) { Assert-SourceCondition ($record.Exception.ToString().Contains($Contains)) ("Failure did not retain '$Contains': " + $record.Exception.ToString()) }
    return $record
}

function Get-SourceFixture([string]$Release = '26H2', [string]$ProductId = '3813') {
    $rows = @()
    foreach ($entry in @(@('Chinese Simplified 64-bit', 'A'), @('Chinese Traditional 64-bit', 'B'), @('English 64-bit', 'C'), @('English International 64-bit', 'D'))) {
        $rows += '<tr><td>' + $entry[0] + '</td><td>' + ($entry[1] * 64) + '</td></tr>'
    }
    return '<html><h1>Download Windows 11<p>(Current release: Windows 11 2026 Update l Version ' + $Release + ')</p></h1><select aria-label="Select x64" id="product-edition"><option selected="selected" value="null">Select Download</option><option value="' + $ProductId + '">Windows 11 (multi-edition ISO for x64 devices)</option></select><table>' + ($rows -join '') + '</table><input type="hidden" value="https://www.microsoft.com/software-download-connector/api/" id="endpoint-svc"/></html>'
}

$page = Get-SourceFixture
foreach ($entry in @(@('0804', 'A'), @('0404', 'B'), @('0409', 'C'), @('0809', 'D'))) {
    $language = Get-LanguageProfile $entry[0]
    $descriptor = ConvertFrom-OfficialMediaPage $page $language
    Assert-SourceCondition ($descriptor.release -ceq '26H2' -and $descriptor.product_id -ceq '3813' -and $descriptor.sha256 -ceq ($entry[1] * 64)) 'Release, product and selected-language hash were not bound to one page.'
    Assert-SourceCondition ($descriptor.culture -ceq $language.culture -and $descriptor.architecture -ceq 'x64' -and $descriptor.page_sha256 -ceq (Get-MediaSha256 ([Text.Encoding]::UTF8.GetBytes($page)))) 'Page identity or language was lost.'
}
$language = Get-LanguageProfile '0409'
$future_page = Get-SourceFixture '27H2' '4251'
$descriptor = ConvertFrom-OfficialMediaPage $future_page $language
Assert-SourceCondition ($descriptor.release -ceq '27H2' -and $descriptor.product_id -ceq '4251') 'An illustrative future official release still requires a catalog edit.'
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page + $future_page) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('Current release:', 'Old release:')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('Version 27H2', 'Version 27H3')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('value="4251"', 'value="not_numeric"')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('x64 devices', 'Arm64 devices')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('</select>', '<option value="4252">Windows 11 (multi-edition ISO for x64 devices)</option></select>')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace(('C' * 64), 'not_a_hash')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('<td>English 64-bit</td>', '<td>Other 64-bit</td>')) $language }
$duplicate_hash = '<tr><td>English 64-bit</td><td>' + ('C' * 64) + '</td></tr>'
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('</table>', $duplicate_hash + '</table>')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('https://www.microsoft.com/software-download-connector/api/', 'https://example.test/api/')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('id="endpoint-svc"', 'id="missing"')) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage ($future_page.Replace('value="4251"', ('value="4251' + [char]10 + '"'))) $language }
$null = Get-SourceFailure { ConvertFrom-OfficialMediaPage $future_page $language -PageSha256 (('A' * 64) + [char]10) }
$whitespace_page = $future_page.Replace('<td>English 64-bit</td>', '<td><span>English&#32;64-bit</span></td>').Replace('id="product-edition"', "id='product-edition'")
Assert-SourceCondition ((ConvertFrom-OfficialMediaPage $whitespace_page $language).sha256 -ceq ('C' * 64)) 'Safe HTML whitespace, entities or attribute quotes changed the selected hash.'

$skus = ConvertFrom-Json '{"Skus":[{"Id":100,"Language":"English International"},{"Id":101,"Language":"English"}],"Errors":[]}'
Assert-SourceCondition ((Select-MediaSku $skus $language $descriptor) -ceq '101') 'Language matching used a substring or first-SKU fallback.'
$null = Get-SourceFailure { Select-MediaSku (ConvertFrom-Json '{"Skus":[{"Id":100,"Language":"English International"}]}') $language $descriptor }
$null = Get-SourceFailure { Select-MediaSku (ConvertFrom-Json '{"Skus":[{"Id":100,"Language":"English"},{"Id":101,"Language":"English"}]}') $language $descriptor }
$null = Get-SourceFailure { Select-MediaSku (ConvertFrom-Json '{"Skus":[{"Id":"101&SKU=evil","Language":"English"}]}') $language $descriptor }

$script:url_guard_calls = 0
function Assert-OfficialUrl([string]$Value) {
    # The worker owns the complete CDN policy. This test double checks that selection invokes that boundary.
    $script:url_guard_calls++
    if ($Value -notlike 'https://software.download.prss.microsoft.com/*') { throw [Security.SecurityException]::new('fixture official URL guard rejected the source') }
    return [uri]$Value
}
$downloads = ConvertFrom-Json '{"ProductDownloadOptions":[{"DownloadType":2,"Uri":"https://software.download.prss.microsoft.com/Win11_27H2_arm64.iso"},{"DownloadType":1,"Language":"English","Uri":"https://software.download.prss.microsoft.com/Win11_27H2_English_x64.iso?token=private"}],"DownloadExpirationDatetime":"2099-01-01T00:00:00Z","Errors":[]}'
$uri = Select-MediaDownload $downloads $language $descriptor
Assert-SourceCondition ($uri.AbsolutePath.EndsWith('_x64.iso') -and $script:url_guard_calls -eq 1) 'The x64 result did not pass through the worker URL guard.'
$downloads.ProductDownloadOptions[1].DownloadType = 'IsoX64'
Assert-SourceCondition ((Select-MediaDownload $downloads $language $descriptor).AbsolutePath -ceq $uri.AbsolutePath) 'Official IsoX64 string encoding was rejected.'
$downloads.ProductDownloadOptions[1].Language = 'en-US'
Assert-SourceCondition ((Select-MediaDownload $downloads $language $descriptor).AbsolutePath -ceq $uri.AbsolutePath) 'Canonical requested-language encoding was rejected.'
$downloads.ProductDownloadOptions[1].Language = 'English International'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor }
$downloads.ProductDownloadOptions[1].Language = 'English'
$downloads.ProductDownloadOptions[1].Uri = 'https://example.test/Win11_27H2_x64.iso'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor } 'URL guard'
$downloads.ProductDownloadOptions[1].Uri = 'https://software.download.prss.microsoft.com/Win11_26H2_x64.iso'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor } 'release'
$downloads.ProductDownloadOptions[1].Uri = 'https://software.download.prss.microsoft.com/Win11_27H2_x64.exe'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor } 'non-ISO'
$downloads.ProductDownloadOptions[1].Uri = $uri.AbsoluteUri
$downloads.DownloadExpirationDatetime = '2000-01-01T00:00:00Z'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor } 'expired'
$downloads.DownloadExpirationDatetime = 'not_a_date'
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor }
$downloads.DownloadExpirationDatetime = '2099-01-01T00:00:00Z'
$downloads.ProductDownloadOptions[0].DownloadType = 1
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor } 'exactly one'
$downloads.ProductDownloadOptions[0].DownloadType = 2
$downloads.ProductDownloadOptions[1].DownloadType = 2
$null = Get-SourceFailure { Select-MediaDownload $downloads $language $descriptor }

$api_error = '{"Errors":[{"Key":"ErrorSettings.SentinelReject","Type":9,"Value":"refused by server"},{"Key":"second_reason","Type":17,"Value":"details https://software.download.prss.microsoft.com/x.iso?secret=hidden"}]}'
$failure = Get-SourceFailure { ConvertFrom-MediaApiText $api_error 'resolve_download_link' } 'refused by server'
Assert-SourceCondition ($failure.Exception.Data['media_source_restriction'] -eq $true -and $failure.Exception.Data['media_source_api_errors'].Contains('second_reason')) 'API sibling errors or actual restriction evidence were lost.'
Assert-SourceCondition (!$failure.Exception.Data['media_source_response'].Contains('secret=hidden') -and $failure.Exception.Data['media_source_response'].Contains('[redacted]')) 'Signed URL query data leaked into failure evidence.'
foreach ($escaped in @('https:\/\/software.download.prss.microsoft.com\/x.iso?secret=hidden', 'https:\\/\\/software.download.prss.microsoft.com\\/x.iso?secret=hidden')) {
    $protected = Protect-MediaSourceText ('{"Value":"' + $escaped + '"}')
    Assert-SourceCondition (!$protected.Contains('secret=hidden') -and $protected.Contains('[redacted]')) 'JSON-escaped URL query data leaked into failure evidence.'
}
$failure = Get-SourceFailure { ConvertFrom-MediaApiText '{"Errors":[{"Key":"ErrorSettings.GenericError","Type":3,"Value":"generic_failure"}]}' 'resolve_language_sku' }
Assert-SourceCondition ($failure.Exception.Data['media_source_restriction'] -eq $false) 'A generic API error was misreported as Sentinel.'
$failure = Get-SourceFailure { ConvertFrom-MediaApiText '{broken json' 'resolve_language_sku' }
Assert-SourceCondition ($failure.Exception.Data['media_source_response'] -ceq '{broken json') 'Malformed JSON evidence was discarded.'
$null = Get-SourceFailure { ConvertFrom-MediaApiText '[]' 'resolve_language_sku' }
$null = Get-SourceFailure { ConvertFrom-MediaApiText '"unexpected string"' 'resolve_language_sku' }

$session_data = Get-MediaSessionData 'url="https://ov-df.microsoft.com/?w=A1B2"; iframe="https://ov-df.microsoft.com/?w=A1B2&test=1";rticks="+12345;'
Assert-SourceCondition ($session_data.w -ceq 'A1B2' -and $session_data.rticks -ceq '12345') 'Identical repeated server-issued session fields were rejected or changed.'
$failure = Get-SourceFailure { Get-MediaSessionData '?w=A1B2&rticks="12345;?w=C3D4' } 'session data'
Assert-SourceCondition ($failure.Exception.Data['media_source_session_fields'].distinct_w -eq 2) 'Conflicting server session fields were not diagnosed.'
$null = Get-SourceFailure { Get-MediaSessionData '?w=A1B2&rticks="12345;rticks="67890' }
$null = Get-SourceFailure { Get-MediaSessionData '?w=A1B2oops&rticks="12345' }
$null = Get-SourceFailure { Get-MediaSessionData '?w=A1B2&rticks="123456789012345678901' }

# These in-memory WebResponse fixtures exercise the actual error/cleanup boundary without opening sockets.
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Net;
public sealed class media_response_fixture : WebResponse
{
    private readonly byte[] bytes;
    private readonly WebHeaderCollection headers = new WebHeaderCollection();
    public int StatusCode { get; set; }
    public bool Closed { get; private set; }
    public bool FailClose { get; set; }
    public override long ContentLength { get; set; }
    public override WebHeaderCollection Headers { get { return headers; } }
    public media_response_fixture(byte[] value, int status)
    { bytes = value; StatusCode = status; ContentLength = bytes.Length; }
    public override Stream GetResponseStream() { return new MemoryStream(bytes, false); }
    public override void Close()
    { Closed = true; if (FailClose) throw new IOException("fixture response close failure"); }
    protected override void Dispose(bool disposing) { if (disposing) Close(); }
}
'@
$clock = [Diagnostics.Stopwatch]::StartNew()
$response = [media_response_fixture]::new([Text.Encoding]::UTF8.GetBytes('response body'), 200)
$body = Read-MediaResponseBody $response $clock 30 128
Assert-SourceCondition ($body.content -ceq 'response body' -and $body.bytes -eq 13) 'Bounded UTF8 body reading changed the bytes.'
$response.ContentLength = -1
$null = Get-SourceFailure { Read-MediaResponseBody $response ([Diagnostics.Stopwatch]::StartNew()) 30 8 } 'byte limit'
$response.ContentLength = 13
$null = Get-SourceFailure { Read-MediaResponseBody $response ([Diagnostics.Stopwatch]::StartNew()) 30 8 } 'byte limit'
$response = [media_response_fixture]::new([byte[]]@(195, 40), 200)
$null = Get-SourceFailure { Read-MediaResponseBody $response ([Diagnostics.Stopwatch]::StartNew()) 30 128 }
Assert-SourceCondition ((Read-MediaResponseBody $response ([Diagnostics.Stopwatch]::StartNew()) 30 128 $false).bytes -eq 2) 'Binary session responses were forced through UTF8 decoding.'
$expired_clock = [pscustomobject]@{ Elapsed = [TimeSpan]::FromSeconds(181) }
$null = Get-SourceFailure { Read-MediaResponseBody $response $expired_clock 30 128 } 'time limit'
$null = Get-SourceFailure { Invoke-MediaResolverRequest 'https://www.microsoft.com/en-us/software-download/windows11' 'fixture' $expired_clock } '180 second'

$original_factory = (Get-Item Function:Get-MediaHttpRequest).ScriptBlock
$script:fixture_request = $null; $script:factory_calls = 0
function Get-MediaHttpRequest([uri]$Url, [int]$TimeoutSeconds) {
    $script:factory_calls++
    Assert-SourceCondition ($Url.Scheme -eq 'https' -and $TimeoutSeconds -in 1..30) 'The request boundary lost HTTPS or its timeout.'
    return $script:fixture_request
}
try {
    foreach ($bad_endpoint in @('https://example.test/api/', 'http://www.microsoft.com/en-us/software-download/windows11', 'https://www.microsoft.com:444/en-us/software-download/windows11', 'https://attacker@www.microsoft.com/en-us/software-download/windows11', 'https://www.microsoft.com/en-us/software-download/windows11#fragment', 'https://www.microsoft.com/unexpected')) {
        $null = Get-SourceFailure { Invoke-MediaRequest -Url $bad_endpoint -Operation 'test' }
    }
    Assert-SourceCondition ($script:factory_calls -eq 0) 'An untrusted endpoint reached the transport.'
    $script:transport_response = [media_response_fixture]::new([Text.Encoding]::UTF8.GetBytes('{"error":"blocked"}'), 403)
    $script:transport_response.Headers['X-Azure-Ref'] = 'fixture-trace'
    $script:transport_failure = [Net.WebException]::new('fixture HTTP403', $null, [Net.WebExceptionStatus]::ProtocolError, $script:transport_response)
    $script:fixture_request = [pscustomobject]@{ aborted = $false }
    $script:fixture_request | Add-Member ScriptMethod GetResponse { throw $script:transport_failure }
    $script:fixture_request | Add-Member ScriptMethod Abort { $this.aborted = $true }
    $failure = Get-SourceFailure { Invoke-MediaRequest -Url 'https://www.microsoft.com/en-us/software-download/windows11' -Operation 'discover_official_release' } 'fixture HTTP403'
    $cause = $failure.Exception; $retained = $false; $http_detail = $null
    while ($null -ne $cause) {
        if ([object]::ReferenceEquals($cause, $script:transport_failure)) { $retained = $true }
        if ($cause.Data.Contains('media_source_request')) { $http_detail = $cause.Data['media_source_request'] }
        $cause = $cause.InnerException
    }
    Assert-SourceCondition ($retained -and $http_detail.http_status -eq 403 -and $http_detail.azure_reference -ceq 'fixture-trace') 'Original HTTP cause/status/reference were lost.'
    Assert-SourceCondition ($script:fixture_request.aborted -and $script:transport_response.Closed) 'A failed request leaked its response.'
    $script:transport_response.FailClose = $true
    $failure = Get-SourceFailure { Invoke-MediaRequest -Url 'https://www.microsoft.com/en-us/software-download/windows11' -Operation 'discover_official_release' } 'fixture HTTP403'
    $cause = $failure.Exception; $secondary = $false
    while ($null -ne $cause) {
        if ($cause.Data.Contains('media_source_secondary_errors')) { $secondary = $true }
        $cause = $cause.InnerException
    }
    Assert-SourceCondition ($secondary) 'Response cleanup failure replaced or disappeared behind the HTTP failure.'
} finally { Set-Item Function:Get-MediaHttpRequest $original_factory }

$original_transport = (Get-Item Function:Invoke-MediaRequest).ScriptBlock
$script:request_trace = @(); $script:responses = @()
function Invoke-MediaRequest([uri]$Url, [string]$Operation, [int]$TimeoutSeconds = 30, [int]$MaximumBytes = 2MB) {
    $script:request_trace += [pscustomobject]@{ url = $Url.AbsoluteUri; operation = $Operation; timeout = $TimeoutSeconds; limit = $MaximumBytes }
    if ($script:responses.Count -eq 0) { throw 'Unexpected extra network request.' }
    $response_text = $script:responses[0]
    $script:responses = @($script:responses | Select-Object -Skip 1)
    return [pscustomobject]@{ content = $response_text; sha256 = Get-MediaSha256 ([Text.Encoding]::UTF8.GetBytes($response_text)) }
}
try {
    $script:responses = @($future_page)
    $discovered = Get-OfficialMediaDescriptor $language 6>$null
    Assert-SourceCondition ($discovered.product_id -ceq '4251' -and $script:request_trace.Count -eq 1) 'Descriptor discovery fetched or mixed multiple page snapshots.'
    $broken_page = $future_page.Replace(('C' * 64), 'not_a_hash')
    $script:responses = @($broken_page)
    $failure = Get-SourceFailure { Get-OfficialMediaDescriptor $language }
    Assert-SourceCondition ($failure.Exception.Data['media_source_page_sha256'] -ceq (Get-MediaSha256 ([Text.Encoding]::UTF8.GetBytes($broken_page))) -and $failure.Exception.Data['media_source_response'].Contains('not_a_hash')) 'Failed page parsing lost its source snapshot evidence.'
    $script:request_trace = @()
    $script:responses = @('', '?w=A1B2&rticks="12345', '', '{"Skus":[{"Id":101,"Language":"English"}],"Errors":[]}', '{"ProductDownloadOptions":[{"DownloadType":1,"Language":"English","Uri":"https://software.download.prss.microsoft.com/Win11_27H2_English_x64.iso"}],"Errors":[]}')
    $resolved = Resolve-OfficialIso $language $discovered 6>$null
    Assert-SourceCondition ($resolved.AbsolutePath -ceq '/Win11_27H2_English_x64.iso' -and $script:request_trace.Count -eq 5) 'The bounded resolver failed or issued extra architecture requests.'
    Assert-SourceCondition (($script:request_trace[3].url -match 'productEditionId=4251(?:&|$)') -and ($script:request_trace[4].url -match 'SKU=101(?:&|$)')) 'Page product and exact-language SKU were not propagated.'
    Assert-SourceCondition (@($script:request_trace | Where-Object { $_.timeout -lt 1 -or $_.timeout -gt 30 -or $_.limit -gt 2MB }).Count -eq 0) 'A request escaped its size/time budget.'
    $script:request_trace = @()
    $script:responses = @('', '?w=A1B2&rticks="12345', '', $api_error)
    $null = Get-SourceFailure { Resolve-OfficialIso $language $discovered } 'refused by server'
    Assert-SourceCondition ($script:request_trace.Count -eq 4) 'An explicit service refusal was retried or bypassed.'
    $script:request_trace = @(); $script:responses = @('', 'changed server protocol')
    $null = Get-SourceFailure { Resolve-OfficialIso $language $discovered } 'session data'
    Assert-SourceCondition ($script:request_trace.Count -eq 2) 'Unknown session data was fabricated or sent to the API.'
    $script:request_trace = @(); $script:responses = @()
    $invalid_descriptor = $discovered.PSObject.Copy(); $invalid_descriptor.culture = 'zh-TW'
    $null = Get-SourceFailure { Resolve-OfficialIso $language $invalid_descriptor }
    $invalid_descriptor = $discovered.PSObject.Copy(); $invalid_descriptor.product_id += [char]10
    $null = Get-SourceFailure { Resolve-OfficialIso $language $invalid_descriptor }
    $null = Get-SourceFailure { Resolve-OfficialIso $language $null }
    Assert-SourceCondition ($script:request_trace.Count -eq 0) 'A mismatched descriptor reached session or network initialization.'
} finally { Set-Item Function:Invoke-MediaRequest $original_transport }

if ($Network) {
    $live = Invoke-MediaRequest -Url 'https://www.microsoft.com/en-us/software-download/windows11' -Operation 'verify_official_page'
    foreach ($language_id in @('0804', '0404', '0409', '0809')) {
        $live_descriptor = ConvertFrom-OfficialMediaPage $live.content (Get-LanguageProfile $language_id) -PageSha256 $live.sha256
        Assert-SourceCondition ($live_descriptor.product_id -match '^[1-9][0-9]*\z' -and $live_descriptor.sha256 -match '^[A-F0-9]{64}\z') 'Live official product/hash metadata could not be verified.'
        Write-Output ("Official page verified: release=$($live_descriptor.release); product=$($live_descriptor.product_id); language=$($live_descriptor.culture); sha256=$($live_descriptor.sha256)")
    }
}
Write-Output ("PASS: $script:passed media source checks. No ISO download or Windows mutation was performed.")
