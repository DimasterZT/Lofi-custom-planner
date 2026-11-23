$ErrorActionPreference = 'Stop'
$Invariant = [Globalization.CultureInfo]::InvariantCulture
$Utf8 = [Text.UTF8Encoding]::new($false)

function Write-PlannerText {
    param([string]$Path, [AllowEmptyString()][string]$Text, [string]$BackupPath)

    $Path = [IO.Path]::GetFullPath($Path)
    $temp = Join-Path ([IO.Path]::GetDirectoryName($Path)) ('.lofi-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
        try {
            $bytes = $Utf8.GetBytes($Text)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
        if ([IO.File]::Exists($Path)) {
            if ($BackupPath) { [IO.File]::Replace($temp, $Path, $BackupPath) }
            else { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        } else { [IO.File]::Move($temp, $Path) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Get-PlannerDateKey([DateTimeOffset]$Now) { $Now.ToString('yyyy-MM-dd', $Invariant) }

function New-PlannerDay([string]$Date) {
    [pscustomobject]@{ Date = $Date; ArchivedAt = $null; Tasks = @(); Notes = @() }
}

function New-PlannerEvent {
    param([string]$Type, $Task, [string]$PlanDate, [DateTimeOffset]$Now, $PreviousState, $NewState)

    [pscustomobject]@{
        Id = [guid]::NewGuid().ToString('N'); Type = $Type; TaskId = $Task.Id; Text = $Task.Text
        PlanDate = $PlanDate; OccurredAt = $Now.ToString('o', $Invariant)
        PreviousState = $PreviousState; NewState = $NewState
    }
}

function Save-PlannerStore([string]$Root, [hashtable]$State) {
    $path = Join-Path $Root 'state.json'
    $json = ConvertTo-Json -InputObject $State -Depth 10 -Compress
    Write-PlannerText -Path $path -Text $json -BackupPath ($path + '.bak')
}

function Read-PlannerStore([string]$Path) {
    $source = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($source.SchemaVersion -ne 1 -or $source.Days -isnot [pscustomobject] -or $source.Events -isnot [array]) {
        throw 'Invalid or unsupported planner data.'
    }
    $days = @{}
    foreach ($entry in $source.Days.PSObject.Properties) {
        $day = $entry.Value
        if ($entry.Name -notmatch '^\d{4}-\d{2}-\d{2}$' -or $day.Date -cne $entry.Name -or
            $day.Tasks -isnot [array] -or $day.Notes -isnot [array] -or
            ($null -eq $day.ArchivedAt) -ne ($entry.Name -eq $source.ActiveDate)) {
            throw 'Invalid planner day.'
        }
        [void][datetime]::ParseExact($entry.Name, 'yyyy-MM-dd', $Invariant)
        if ($day.ArchivedAt) { [void][DateTimeOffset]::ParseExact($day.ArchivedAt, 'o', $Invariant) }
        foreach ($task in $day.Tasks) {
            if (-not $task.Id -or $task.Text -isnot [string] -or $task.IsCompleted -isnot [bool]) { throw 'Invalid planner task.' }
        }
        foreach ($note in $day.Notes) {
            if (-not $note.Id -or $note.Text -isnot [string]) { throw 'Invalid planner note.' }
        }
        $days.Add($entry.Name, $day)
    }
    if (-not $source.ActiveDate -or -not $days.ContainsKey([string]$source.ActiveDate)) { throw 'Missing active planner day.' }
    foreach ($event in $source.Events) {
        if (-not $event.Id -or -not $event.TaskId -or $event.Text -isnot [string] -or -not $event.Type -or
            -not $event.OccurredAt -or -not $event.PlanDate -or -not $days.ContainsKey([string]$event.PlanDate)) { throw 'Invalid planner event.' }
        [void][DateTimeOffset]::ParseExact($event.OccurredAt, 'o', $Invariant)
    }
    @{ SchemaVersion = 1; ActiveDate = [string]$source.ActiveDate; Days = $days; Events = $source.Events }
}

function Import-PlannerLegacy([string]$Root, $Day, [DateTimeOffset]$Now, [array]$LegacyTasks) {
    $legacyRoot = Split-Path -Path $Root -Parent
    $files = @('completed.json', 'notes.json', 'appearance.json') | Where-Object {
        Test-Path -LiteralPath (Join-Path $legacyRoot $_) -PathType Leaf
    }
    if (-not $files) { return }

    $backup = Join-Path $Root 'legacy'
    [void][IO.Directory]::CreateDirectory($backup)
    foreach ($file in $files) {
        $target = Join-Path $backup $file
        if (-not [IO.File]::Exists($target)) { [IO.File]::Copy((Join-Path $legacyRoot $file), $target) }
    }

    $completed = @()
    if ($files -contains 'completed.json') {
        $json = Get-Content -LiteralPath (Join-Path $legacyRoot 'completed.json') -Raw -Encoding UTF8
        if ($json -notmatch '^\s*\[') { throw 'Invalid legacy completion data.' }
        $completed = $json | ConvertFrom-Json
        foreach ($id in $completed) { if ($id -isnot [string]) { throw 'Invalid legacy task ID.' } }
    }
    if ($files -contains 'notes.json') {
        $json = Get-Content -LiteralPath (Join-Path $legacyRoot 'notes.json') -Raw -Encoding UTF8
        if ($json -notmatch '^\s*\[') { throw 'Invalid legacy note data.' }
        $legacyNotes = $json | ConvertFrom-Json
        $Day.Notes = @(foreach ($note in $legacyNotes) {
            if ($note.Id -isnot [string] -or $note.Text -isnot [string] -or [string]::IsNullOrWhiteSpace($note.Text)) { throw 'Invalid legacy note.' }
            [pscustomobject]@{ Id = $note.Id; Text = $note.Text; CreatedAt = $note.Created }
        })
    }
    $Day.Tasks = @(foreach ($item in $LegacyTasks) {
        [pscustomobject]@{ Id = $item.Id; Text = $item.Text; IsCompleted = $completed -contains $item.Id; CreatedAt = $null; Origin = 'demo' }
    })
    foreach ($task in $Day.Tasks) {
        $status = if ($task.IsCompleted) { 'completed' } else { 'open' }
        New-PlannerEvent -Type 'imported' -Task $task -PlanDate $Day.Date -Now $Now -NewState $status
    }
}

function Open-PlannerStore {
    param([string]$Root, [DateTimeOffset]$Now, [array]$LegacyTasks)

    $path = Join-Path $Root 'state.json'
    if (Test-Path -LiteralPath $path) { return (Read-PlannerStore $path) }
    if (Test-Path -LiteralPath ($path + '.bak')) { throw 'Planner data is missing. The backup was preserved.' }

    [void][IO.Directory]::CreateDirectory($Root)
    $date = Get-PlannerDateKey $Now
    $day = New-PlannerDay $date
    $events = @(Import-PlannerLegacy $Root $day $Now $LegacyTasks)
    $state = @{ SchemaVersion = 1; ActiveDate = $date; Days = @{}; Events = $events }
    $state.Days.Add($date, $day)
    Save-PlannerStore $Root $state
    $state
}

function Invoke-PlannerChange {
    param(
        [string]$Root, [hashtable]$State, [string]$ExpectedDate,
        [ValidateSet('create_task','complete_task','reopen_task','delete_task','create_note')][string]$Action,
        [DateTimeOffset]$Now, [string]$Text, [string]$TaskId
    )

    if ($ExpectedDate -cne $State.ActiveDate) { return $State }
    $day = $State.Days[$ExpectedDate]
    $updated = [pscustomobject]@{ Date = $day.Date; ArchivedAt = $null; Tasks = $day.Tasks; Notes = $day.Notes }
    $event = $null
    if ($Action -in @('create_task', 'create_note')) {
        if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Length -gt 10000) { throw 'Invalid text length.' }
        $id = [guid]::NewGuid().ToString('N')
        $created = $Now.ToString('o', $Invariant)
        if ($Action -eq 'create_note') {
            $updated.Notes = @($day.Notes) + [pscustomobject]@{ Id = $id; Text = $Text.Trim(); CreatedAt = $created }
        } else {
            $task = [pscustomobject]@{ Id = $id; Text = $Text.Trim(); IsCompleted = $false; CreatedAt = $created; Origin = 'user' }
            $updated.Tasks = @($day.Tasks) + $task
            $event = New-PlannerEvent -Type 'created' -Task $task -PlanDate $day.Date -Now $Now -NewState 'open'
        }
    } else {
        $task = $day.Tasks | Where-Object Id -CEQ $TaskId | Select-Object -First 1
        if ($null -eq $task) { return $State }
        $previous = if ($task.IsCompleted) { 'completed' } else { 'open' }
        if ($Action -eq 'delete_task') {
            $updated.Tasks = @($day.Tasks | Where-Object Id -CNE $TaskId)
            $event = New-PlannerEvent -Type 'deleted' -Task $task -PlanDate $day.Date -Now $Now -PreviousState $previous -NewState 'deleted'
        } else {
            $done = $Action -eq 'complete_task'
            if ($task.IsCompleted -eq $done) { return $State }
            $replacement = [pscustomobject]@{ Id = $task.Id; Text = $task.Text; CreatedAt = $task.CreatedAt; Origin = $task.Origin; IsCompleted = $done }
            $updated.Tasks = @(foreach ($item in $day.Tasks) { if ($item.Id -ceq $TaskId) { $replacement } else { $item } })
            $type = if ($done) { 'completed' } else { 'reopened' }
            $status = if ($done) { 'completed' } else { 'open' }
            $event = New-PlannerEvent -Type $type -Task $task -PlanDate $day.Date -Now $Now -PreviousState $previous -NewState $status
        }
    }
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$day.Date] = $updated
    if ($null -ne $event) { $next.Events = @($State.Events) + $event }
    Save-PlannerStore $Root $next
    $next
}

function Sync-PlannerDay {
    param([string]$Root, [hashtable]$State, [DateTimeOffset]$Now)

    $date = Get-PlannerDateKey $Now
    $active = $State.ActiveDate
    if ([string]::CompareOrdinal($date, $active) -le 0) { return $State }
    $day = $State.Days[$active]
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$active] = [pscustomobject]@{
        Date = $active; Tasks = $day.Tasks; Notes = $day.Notes; ArchivedAt = $Now.ToString('o', $Invariant)
    }
    $next.Days.Add($date, (New-PlannerDay $date))
    $next.ActiveDate = $date
    Save-PlannerStore $Root $next
    $next
}

function Get-PlannerCompletedTotal([hashtable]$State) {
    $count = 0
    foreach ($day in $State.Days.Values) {
        foreach ($task in $day.Tasks) { if ($task.IsCompleted) { $count++ } }
    }
    $count
}

function Export-PlannerJournal {
    param([hashtable]$State, [string]$Path)

    if ([IO.Path]::GetExtension($Path) -ine '.jsonl') { throw 'The journal requires a .jsonl file.' }
    $lines = [Text.StringBuilder]::new()
    foreach ($event in $State.Events) {
        [void]$lines.AppendLine((ConvertTo-Json -InputObject $event -Compress -Depth 5))
    }
    Write-PlannerText -Path $Path -Text $lines.ToString()
}

Export-ModuleMember -Function Open-PlannerStore, Invoke-PlannerChange, Get-PlannerDateKey, Write-PlannerText, Sync-PlannerDay, Get-PlannerCompletedTotal, Export-PlannerJournal
