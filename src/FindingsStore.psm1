$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'PlannerStore.psm1') -ErrorAction Stop
$Invariant = [cultureinfo]::InvariantCulture
$FindingKinds = @('project', 'event')
$FindingImagePattern = '^[a-f0-9]{32}\.(png|jpg|ico|gif)$'
$FindingLimits = @{ Title = 120; Summary = 300; Url = 2000 }
$FindingImageMaxBytes = 10MB

# Projects and events live beside state.json: findings.json holds the cards and findings\ holds copied pictures.
function Get-PlannerFindingsPath([string]$Root) { Join-Path $Root 'findings.json' }
function Get-PlannerFindingImageRoot([string]$Root) { Join-Path $Root 'findings' }

function ConvertTo-PlannerFindingUrl([string]$Text) {
    $value = ([string]$Text).Trim()
    if (-not $value) { return '' }
    if ($value.Length -gt $FindingLimits.Url) { throw 'The link is too long.' }
    # A bare address such as "github.com/user/repo" opens as a web page.
    if ($value -notmatch '^[a-zA-Z][a-zA-Z0-9+.-]*:') { $value = 'https://' + $value }
    $uri = $null
    if (-not [Uri]::TryCreate($value, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -notin @('http', 'https') -or -not $uri.Host -or $value -match '\s') {
        throw 'Only http and https links can be opened.'
    }
    $uri.AbsoluteUri
}

function ConvertTo-PlannerFinding($Item) {
    $id = [string]$Item.Id
    $kind = [string]$Item.Kind
    $title = ([string]$Item.Title).Trim()
    $summary = (([string]$Item.Summary) -replace "`r`n", "`n").Trim()
    $date = [string]$Item.Date
    $image = [string]$Item.Image
    if ($id -notmatch '^[a-f0-9]{32}$') { throw 'A finding has no valid ID.' }
    if ($kind -notin $FindingKinds) { throw 'A finding must be a project or an event.' }
    if (-not $title) { throw 'A finding needs a title.' }
    if ($title.Length -gt $FindingLimits.Title -or $title -match '[\r\n]') { throw 'The finding title must be one short line.' }
    if ($summary.Length -gt $FindingLimits.Summary) { throw 'The short info is too long.' }
    if ($date) {
        $parsed = [datetime]::MinValue
        if ($kind -ne 'event' -or -not [datetime]::TryParseExact($date, 'yyyy-MM-dd', $Invariant, 'None', [ref]$parsed)) { throw 'Only an event can have a date, written as YYYY-MM-DD.' }
    }
    if ($image -and $image -cnotmatch $FindingImagePattern) { throw 'The finding picture name is invalid.' }
    @{
        Id = $id; Kind = $kind; Title = $title; Summary = $summary
        Url = ConvertTo-PlannerFindingUrl ([string]$Item.Url)
        Date = $date; Image = $image; Pinned = $Item.Pinned -eq $true
        CreatedAt = [string]$Item.CreatedAt; UpdatedAt = [string]$Item.UpdatedAt
    }
}

function Read-PlannerFindings([string]$Root) {
    $path = Get-PlannerFindingsPath $Root
    if (-not [IO.File]::Exists($path)) { return ,@() }
    # A damaged file stops here, so the planner never overwrites cards it could not read.
    $data = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($data.SchemaVersion -ne 1 -or $null -eq $data.PSObject.Properties['Items']) { throw 'findings.json has an unknown format.' }
    $items = @(foreach ($item in @($data.Items)) { if ($null -ne $item) { ConvertTo-PlannerFinding $item } })
    if (@($items.Id | Select-Object -Unique).Count -ne $items.Count) { throw 'findings.json repeats a card ID.' }
    ,$items
}

function Save-PlannerFindings([string]$Root, [array]$Items) {
    [void][IO.Directory]::CreateDirectory($Root)
    $path = Get-PlannerFindingsPath $Root
    $json = ConvertTo-Json -InputObject ([ordered]@{ SchemaVersion = 1; Items = @($Items) }) -Depth 5
    Write-PlannerText -Path $path -Text $json -BackupPath "$path.bak"
}

function Get-PlannerFindingImageFormat([string]$Path) {
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
    try {
        $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create($stream, 'None', 'OnLoad')
        if ($decoder.Frames.Count -lt 1 -or $decoder.Frames[0].PixelWidth -lt 1) { throw 'The picture is empty.' }
        if ($decoder -is [Windows.Media.Imaging.PngBitmapDecoder]) { 'png' }
        elseif ($decoder -is [Windows.Media.Imaging.JpegBitmapDecoder]) { 'jpg' }
        elseif ($decoder -is [Windows.Media.Imaging.IconBitmapDecoder]) { 'ico' }
        elseif ($decoder -is [Windows.Media.Imaging.GifBitmapDecoder]) { 'gif' }
        else { throw 'The picture must be PNG, JPEG, ICO or GIF.' }
    } finally { $stream.Dispose() }
}

function Import-PlannerFindingImage([string]$Root, [string]$SourcePath) {
    if ((Get-Item -LiteralPath $SourcePath).Length -gt $FindingImageMaxBytes) { throw 'The picture is larger than 10 MB.' }
    $folder = Get-PlannerFindingImageRoot $Root
    [void][IO.Directory]::CreateDirectory($folder)
    $key = [guid]::NewGuid().ToString('N')
    $temp = Join-Path $folder ('.lofi-' + $key + '.tmp')
    try {
        # The planner keeps its own copy, so moving or deleting the original never breaks the card.
        [IO.File]::Copy($SourcePath, $temp)
        $name = "$key.$(Get-PlannerFindingImageFormat $temp)"
        [IO.File]::Move($temp, (Join-Path $folder $name))
        $name
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Remove-PlannerFindingImage([string]$Root, [string]$Name) {
    if (-not $Name -or $Name -cnotmatch $FindingImagePattern) { return }
    try { [IO.File]::Delete((Join-Path (Get-PlannerFindingImageRoot $Root) $Name)) }
    catch { Write-Verbose "Could not remove an unused finding picture: $($_.Exception.Message)" }
}

function Set-PlannerFinding {
    param([string]$Root, [array]$Items, [hashtable]$Finding, [DateTimeOffset]$Now)
    $stamp = $Now.ToString('o', $Invariant)
    $next = @{} + $Finding
    $existing = $null
    if ($next.Id) { $existing = @($Items | Where-Object { $_.Id -ceq $next.Id }) | Select-Object -First 1 }
    if ($next.Id -and -not $existing) { throw 'The finding no longer exists.' }
    if (-not $existing) { $next.Id = [guid]::NewGuid().ToString('N'); $next.CreatedAt = $stamp }
    else { $next.CreatedAt = $existing.CreatedAt }
    if ($next.Kind -ne 'event') { $next.Date = '' }
    $next.UpdatedAt = $stamp
    $finding = ConvertTo-PlannerFinding $next
    $result = @(if ($existing) { foreach ($item in $Items) { if ($item.Id -ceq $finding.Id) { $finding } else { $item } } } else { @($Items) + $finding })
    Save-PlannerFindings $Root $result
    @{ Items = $result; Finding = $finding; Previous = $existing }
}

function Remove-PlannerFinding([string]$Root, [array]$Items, [string]$Id) {
    $removed = @($Items | Where-Object { $_.Id -ceq $Id }) | Select-Object -First 1
    if (-not $removed) { return @{ Items = $Items; Removed = $null } }
    $result = @($Items | Where-Object { $_.Id -cne $Id })
    Save-PlannerFindings $Root $result
    Remove-PlannerFindingImage $Root $removed.Image
    @{ Items = $result; Removed = $removed }
}

# Pinned cards come first, then the newest ones, both in the tab and on the home page.
function Get-PlannerFindingsOrder([array]$Items) {
    @($Items | Sort-Object @{ Expression = { $_.Pinned }; Descending = $true }, @{ Expression = { $_.CreatedAt }; Descending = $true })
}

Export-ModuleMember -Function ConvertTo-PlannerFindingUrl, Read-PlannerFindings, Save-PlannerFindings, Import-PlannerFindingImage, Remove-PlannerFindingImage, Set-PlannerFinding, Remove-PlannerFinding, Get-PlannerFindingsOrder, Get-PlannerFindingImageRoot, Get-PlannerFindingsPath
