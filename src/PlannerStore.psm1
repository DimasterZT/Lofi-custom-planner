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
    [pscustomobject]@{ Date = $Date; ArchivedAt = $null; Tasks = @(); Notes = @(); Blocks = @() }
}

function New-PlannerEvent {
    param([string]$Type, $Task, [string]$PlanDate, [DateTimeOffset]$Now, $PreviousState, $NewState,
        [string]$BlockId, [string]$PreviousText)

    $event = [pscustomobject]@{
        Id = [guid]::NewGuid().ToString('N'); Type = $Type; TaskId = $Task.Id; Text = $Task.Text
        PlanDate = $PlanDate; OccurredAt = $Now.ToString('o', $Invariant)
        PreviousState = $PreviousState; NewState = $NewState
    }
    if ($BlockId) { $event | Add-Member -NotePropertyName BlockId -NotePropertyValue $BlockId }
    if ($PSBoundParameters.ContainsKey('PreviousText')) { $event | Add-Member -NotePropertyName PreviousText -NotePropertyValue $PreviousText }
    if ($Task.Recommendation) {
        $event | Add-Member -NotePropertyName RecommendationKey -NotePropertyValue $Task.Recommendation.Key
    }
    $event
}

function Save-PlannerStore([string]$Root, [hashtable]$State, [int]$PreviousVersion = 0) {
    if ($PreviousVersion -eq 2 -and $State.SchemaVersion -eq 3) { Backup-PlannerSchema $Root 2 }
    $path = Join-Path $Root 'state.json'
    $json = ConvertTo-Json -InputObject $State -Depth 10 -Compress
    Write-PlannerText -Path $path -Text $json -BackupPath ($path + '.bak')
}
function Backup-PlannerSchema([string]$Root, [int]$Version) {
    $name = "state.schema-v$Version." + [guid]::NewGuid().ToString('N') + '.bak'
    [IO.File]::Copy((Join-Path $Root 'state.json'), (Join-Path $Root $name))
}

function Read-PlannerStore([string]$Path) {
    $source = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($source.SchemaVersion -notin @(1, 2, 3) -or $source.Days -isnot [pscustomobject] -or $source.Events -isnot [array]) {
        throw 'Invalid or unsupported planner data.'
    }
    $days = @{}
    $usedIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $liveBlockIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    if ($source.SchemaVersion -ge 2) {
        if ($source.BlockIds -isnot [array]) { throw 'Missing block ID history.' }
        foreach ($id in $source.BlockIds) {
            if ($id -isnot [string] -or $id -cnotmatch '\A[a-z0-9][a-z0-9_-]{0,79}\z' -or -not $usedIds.Add($id)) { throw 'Invalid block ID history.' }
        }
    }
    foreach ($entry in $source.Days.PSObject.Properties) {
        $day = $entry.Value
        $relativeDate = [string]::CompareOrdinal($entry.Name, [string]$source.ActiveDate)
        $shouldBeArchived = if ($source.SchemaVersion -ge 3) { $relativeDate -lt 0 } else { $relativeDate -ne 0 }
        if ($entry.Name -notmatch '^\d{4}-\d{2}-\d{2}$' -or $day.Date -cne $entry.Name -or
            $day.Tasks -isnot [array] -or $day.Notes -isnot [array] -or
            ($null -ne $day.ArchivedAt) -ne $shouldBeArchived) {
            throw 'Invalid planner day.'
        }
        [void][datetime]::ParseExact($entry.Name, 'yyyy-MM-dd', $Invariant)
        if ($day.ArchivedAt) { [void][DateTimeOffset]::ParseExact($day.ArchivedAt, 'o', $Invariant) }
        foreach ($task in $day.Tasks) {
            if (-not $task.Id -or $task.Text -isnot [string] -or $task.IsCompleted -isnot [bool]) { throw 'Invalid planner task.' }
            if ($task.Origin -eq 'orca') { Assert-PlannerRecommendation $task.Recommendation }
        }
        foreach ($note in $day.Notes) {
            if (-not $note.Id -or $note.Text -isnot [string]) { throw 'Invalid planner note.' }
        }
        if ($source.SchemaVersion -eq 1) { $day | Add-Member -NotePropertyName Blocks -NotePropertyValue @() -Force }
        if ($day.Blocks -isnot [array]) { throw 'Invalid planner blocks.' }
        $dayBlockIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($block in $day.Blocks) {
            if ($block.Id -isnot [string] -or -not $usedIds.Contains($block.Id) -or -not $dayBlockIds.Add($block.Id) -or
                ($null -eq $day.ArchivedAt -and -not $liveBlockIds.Add($block.Id)) -or
                $block.Title -isnot [string] -or [string]::IsNullOrWhiteSpace($block.Title) -or $block.Subtasks -isnot [array] -or $block.IsCollapsed -isnot [bool]) { throw 'Invalid planner block.' }
            $subtaskIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($task in $block.Subtasks) {
                if ($task.Id -isnot [string] -or -not $task.Id -or -not $subtaskIds.Add($task.Id) -or
                    $task.Text -isnot [string] -or [string]::IsNullOrWhiteSpace($task.Text) -or $task.IsCompleted -isnot [bool]) { throw 'Invalid planner subtask.' }
            }
        }
        $days.Add($entry.Name, $day)
    }
    if (-not $source.ActiveDate -or -not $days.ContainsKey([string]$source.ActiveDate)) { throw 'Missing active planner day.' }
    foreach ($event in $source.Events) {
        if (-not $event.Id -or -not $event.TaskId -or $event.Text -isnot [string] -or -not $event.Type -or
            -not $event.OccurredAt -or -not $event.PlanDate -or -not $days.ContainsKey([string]$event.PlanDate)) { throw 'Invalid planner event.' }
        [void][DateTimeOffset]::ParseExact($event.OccurredAt, 'o', $Invariant)
    }
    @{ SchemaVersion = $source.SchemaVersion; ActiveDate = [string]$source.ActiveDate; Days = $days; Events = $source.Events; BlockIds = @($usedIds | ForEach-Object { $_ }) }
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
    if (Test-Path -LiteralPath $path) {
        $state = Read-PlannerStore $path
        if ($state.SchemaVersion -eq 1) {
            Backup-PlannerSchema $Root 1
            $state.SchemaVersion = 2
            Save-PlannerStore $Root $state
        }
        return $state
    }
    if ((Test-Path -LiteralPath ($path + '.bak')) -or
        ([IO.Directory]::Exists($Root) -and (Get-ChildItem -LiteralPath $Root -File -Filter 'state.schema-v*.*.bak' | Select-Object -First 1))) {
        throw 'Planner data is missing. The backup was preserved.'
    }

    [void][IO.Directory]::CreateDirectory($Root)
    $date = Get-PlannerDateKey $Now
    $day = New-PlannerDay $date
    $events = @(Import-PlannerLegacy $Root $day $Now $LegacyTasks)
    $state = @{ SchemaVersion = 2; ActiveDate = $date; Days = @{}; Events = $events; BlockIds = @() }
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

    $needsToday = $Action -in @('complete_task', 'reopen_task')
    if (-not (Test-PlannerDayWritable $State $ExpectedDate $Now $needsToday)) { return $State }
    $day = $State.Days[$ExpectedDate]
    $updated = [pscustomobject]@{ Date = $day.Date; ArchivedAt = $null; Tasks = $day.Tasks; Notes = $day.Notes; Blocks = $day.Blocks }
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
            $replacement = $task.PSObject.Copy()
            $replacement.IsCompleted = $done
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

function Edit-PlannerTask {
    param([string]$Root, [hashtable]$State, [string]$Date, [DateTimeOffset]$Now,
        [string]$TaskId, [string]$Text, [string]$BlockId)

    if (-not (Test-PlannerDayWritable $State $Date $Now)) { throw 'The planner day is no longer writable.' }
    $textLimit = if ($BlockId) { 1000 } else { 10000 }
    if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Length -gt $textLimit) { throw 'Invalid text length.' }

    $day = $State.Days[$Date]
    $block = if ($BlockId) { $day.Blocks | Where-Object Id -CEQ $BlockId | Select-Object -First 1 }
    $tasks = if ($BlockId) { $block.Subtasks } else { $day.Tasks }
    $task = $tasks | Where-Object Id -CEQ $TaskId | Select-Object -First 1
    if ($null -eq $task) { throw 'The planner task no longer exists.' }
    $text = $Text.Trim()
    if ($task.Text -ceq $text) { return $State }

    $updatedTask = $task.PSObject.Copy()
    $updatedTask.Text = $text
    $updatedTasks = @(foreach ($item in $tasks) {
        if ($item.Id -ceq $TaskId) { $updatedTask } else { $item }
    })
    $updatedDay = $day.PSObject.Copy()
    if ($BlockId) {
        $updatedBlock = $block.PSObject.Copy()
        $updatedBlock.Subtasks = $updatedTasks
        $updatedDay.Blocks = @(foreach ($item in $day.Blocks) {
            if ($item.Id -ceq $BlockId) { $updatedBlock } else { $item }
        })
    } else { $updatedDay.Tasks = $updatedTasks }

    $status = if ($task.IsCompleted) { 'completed' } else { 'open' }
    $event = New-PlannerEvent -Type 'edited' -Task $updatedTask -PlanDate $Date -Now $Now -BlockId $BlockId `
        -PreviousText $task.Text -PreviousState $status -NewState $status
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$Date] = $updatedDay
    $next.Events = @($State.Events) + $event
    Save-PlannerStore $Root $next
    $next
}

function Move-PlannerTask {
    param([string]$Root, [hashtable]$State, [string]$Date, [DateTimeOffset]$Now, [string]$TaskId, [int]$Index, [string]$BlockId)

    if (-not (Test-PlannerDayWritable $State $Date $Now $true)) { return $State }
    $day = $State.Days[$Date]
    $existing = $day.Tasks
    if ($BlockId) {
        $block = $day.Blocks | Where-Object Id -CEQ $BlockId | Select-Object -First 1
        if (-not $block) { return $State }
        $existing = $block.Subtasks
    }
    if ($Index -lt 0 -or $Index -ge $existing.Count) { return $State }
    $tasks = [Collections.Generic.List[object]]::new()
    $tasks.AddRange([object[]]$existing)
    $from = -1
    for ($i = 0; $i -lt $tasks.Count; $i++) {
        if ($tasks[$i].Id -ceq $TaskId) { $from = $i; break }
    }
    if ($from -lt 0 -or $from -eq $Index) { return $State }
    $task = $tasks[$from]
    $tasks.RemoveAt($from)
    $tasks.Insert($Index, $task)

    $updated = $day.PSObject.Copy()
    if ($BlockId) {
        $movedBlock = $block.PSObject.Copy()
        $movedBlock.Subtasks = $tasks.ToArray()
        $updated.Blocks = @(foreach ($item in $day.Blocks) { if ($item.Id -ceq $BlockId) { $movedBlock } else { $item } })
    } else { $updated.Tasks = $tasks.ToArray() }
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$Date] = $updated
    Save-PlannerStore $Root $next
    $next
}

function Assert-PlannerRecommendation($Item) {
    if ($Item.Key -isnot [string] -or $Item.Key -cnotmatch '\A[a-z0-9][a-z0-9_.:-]{0,119}\z' -or
        $Item.Priority -cnotin @('urgent','high','medium','low')) {
        throw 'Invalid recommendation identity or priority.'
    }
    $limits = @{ Title = 220; Reason = 280; Source = 350; Project = 80 }
    foreach ($field in $limits.Keys) {
        $value = $Item.$field
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value) -or $value.Length -gt $limits[$field] -or $value -match '[\x00-\x1f]') {
            throw "Invalid recommendation field $field."
        }
    }
}

function Get-PlannerRecommendationKeys([hashtable]$State, [string]$Date) {
    foreach ($event in $State.Events) {
        if ($event.PlanDate -ceq $Date -and $event.Type -eq 'created' -and $event.RecommendationKey) {
            $event.RecommendationKey
        }
    }
}

function Add-PlannerRecommendations {
    param([string]$Root, [hashtable]$State, [string]$Date, [DateTimeOffset]$Now, [array]$Items)

    if (-not (Test-PlannerDayWritable $State $Date $Now $true)) { throw 'The planner date has changed.' }
    if (-not $Items.Count) { return $State }
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($key in (Get-PlannerRecommendationKeys $State $Date)) { [void]$keys.Add($key) }
    if ($keys.Count + $Items.Count -gt 5) { throw 'The Orca daily limit is five tasks.' }

    $events = @()
    $tasks = @(foreach ($item in $Items) {
        Assert-PlannerRecommendation $item
        if (-not $keys.Add($item.Key)) { throw 'This recommendation has already been added today.' }
        $task = [pscustomobject]@{
            Id = [guid]::NewGuid().ToString('N'); Text = $item.Title; IsCompleted = $false
            CreatedAt = $Now.ToString('o', $Invariant); Origin = 'orca'; Recommendation = $item
        }
        $events += New-PlannerEvent -Type 'created' -Task $task -PlanDate $Date -Now $Now -NewState 'open'
        $task
    })
    $day = $State.Days[$Date].PSObject.Copy()
    $day.Tasks = @($day.Tasks) + $tasks
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$Date] = $day
    $next.Events = @($State.Events) + $events
    Save-PlannerStore $Root $next
    $next
}

function Test-PlannerDayWritable([hashtable]$State, [string]$Date, [DateTimeOffset]$Now, [bool]$NeedsToday = $false) {
    $today = Get-PlannerDateKey $Now
    $today -ceq $State.ActiveDate -and $State.Days.ContainsKey($Date) -and
        $null -eq $State.Days[$Date].ArchivedAt -and (-not $NeedsToday -or $Date -ceq $today)
}

function New-PlannerFutureDay {
    param([string]$Root, [hashtable]$State, [string]$Date, [DateTimeOffset]$Now)
    [void][datetime]::ParseExact($Date, 'yyyy-MM-dd', $Invariant)
    $today = Get-PlannerDateKey $Now
    if ($today -cne $State.ActiveDate -or [string]::CompareOrdinal($Date, $today) -le 0) {
        throw 'Select a date after today.'
    }
    if ($State.Days.ContainsKey($Date)) { return $State }
    $next = Copy-WithPlannerFutureDay $State $Date
    Save-PlannerStore $Root $next $State.SchemaVersion
    $next
}

function Copy-WithPlannerFutureDay([hashtable]$State, [string]$Date) {
    $next = $State.Clone()
    $next.SchemaVersion = 3
    $next.Days = $State.Days.Clone()
    $next.Days.Add($Date, (New-PlannerDay $Date))
    $next
}

function Sync-PlannerDay {
    param([string]$Root, [hashtable]$State, [DateTimeOffset]$Now)

    $date = Get-PlannerDateKey $Now
    $active = $State.ActiveDate
    if ([string]::CompareOrdinal($date, $active) -le 0) { return $State }
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $today = if ($State.Days.ContainsKey($date)) { $State.Days[$date].PSObject.Copy() } else { New-PlannerDay $date }
    $dueDays = $State.Days.Values | Where-Object {
        $null -eq $_.ArchivedAt -and [string]::CompareOrdinal($_.Date, $date) -lt 0
    } | Sort-Object Date
    $taskIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($task in $today.Tasks) { [void]$taskIds.Add($task.Id) }
    $carriedTasks = [Collections.Generic.List[object]]::new()
    $carriedBlocks = [Collections.Generic.List[object]]::new()
    $archivedAt = $Now.ToString('o', $Invariant)
    foreach ($day in $dueDays) {
        $archive = $day.PSObject.Copy()
        $archive.ArchivedAt = $archivedAt
        $next.Days[$day.Date] = $archive

        foreach ($task in $day.Tasks) {
            if (-not $task.IsCompleted -and $taskIds.Add($task.Id)) { $carriedTasks.Add($task) }
        }
        foreach ($block in $day.Blocks) {
            $remaining = @($block.Subtasks | Where-Object { -not $_.IsCompleted })
            if ($remaining.Count -gt 0) {
                $carriedBlock = $block.PSObject.Copy()
                $carriedBlock.Subtasks = $remaining
                $carriedBlocks.Add($carriedBlock)
            }
        }
    }
    $today.Tasks = @($today.Tasks) + $carriedTasks.ToArray()
    $today.Blocks = @($today.Blocks) + $carriedBlocks.ToArray()
    $next.Days[$date] = $today
    $next.ActiveDate = $date
    Save-PlannerStore $Root $next
    $next
}

function Get-PlannerCarryover([hashtable]$State, [string]$Date) {
    # Carryover copies an unfinished task (same Id) into the next day and leaves the original in the
    # archived day. A task of $Date that also exists in an earlier day was therefore planned before
    # and left unfinished. The earliest such day is the date it has been waiting since.
    $origins = @{}
    if (-not $State.Days.ContainsKey($Date)) { return $origins }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($task in $State.Days[$Date].Tasks) { [void]$ids.Add([string]$task.Id) }
    foreach ($day in $State.Days.Values) {
        if ([string]::CompareOrdinal($day.Date, $Date) -ge 0) { continue }
        foreach ($task in $day.Tasks) {
            $id = [string]$task.Id
            if ($ids.Contains($id) -and (-not $origins.ContainsKey($id) -or [string]::CompareOrdinal($day.Date, $origins[$id]) -lt 0)) {
                $origins[$id] = $day.Date
            }
        }
    }
    $origins
}

function Get-PlannerCompletedTotal([hashtable]$State) {
    $count = 0
    foreach ($day in $State.Days.Values) {
        if ([string]::CompareOrdinal($day.Date, $State.ActiveDate) -gt 0) { continue }
        foreach ($task in $day.Tasks) { if ($task.IsCompleted) { $count++ } }
        foreach ($block in $day.Blocks) {
            foreach ($task in $block.Subtasks) { if ($task.IsCompleted) { $count++ } }
        }
    }
    $count
}

function Read-PlannerBlockRequest([string]$Path, [switch]$FromInbox) {
    $file = Get-Item -LiteralPath $Path
    if ($file.PSIsContainer -or $file.Length -gt 1MB) { throw 'Expected a JSON file of at most 1 MiB.' }
    $block = [IO.File]::ReadAllText($file.FullName, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json
    if ($block -isnot [pscustomobject] -or $block.Id -isnot [string] -or
        $block.Id -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}\z' -or $block.Title -isnot [string] -or
        [string]::IsNullOrWhiteSpace($block.Title) -or $block.Title.Trim().Length -gt 160 -or
        $block.Subtasks -isnot [array] -or $block.Subtasks.Count -gt 200) {
        throw 'Expected Id (1–80 ASCII letters, digits, hyphens or underscores), Title (1–160 characters) and Subtasks (up to 200 entries).'
    }
    $subtasks = @(foreach ($item in $block.Subtasks) {
        if ($item -isnot [pscustomobject] -or $item.Text -isnot [string] -or [string]::IsNullOrWhiteSpace($item.Text) -or
            $item.Text.Trim().Length -gt 1000 -or ($item.PSObject.Properties['IsCompleted'] -and $item.IsCompleted -isnot [bool])) {
            throw 'Each subtask needs Text (1–1000 characters) and optionally a boolean IsCompleted.'
        }
        [pscustomobject]@{ Text = $item.Text.Trim(); IsCompleted = $item.IsCompleted -eq $true }
    })
    $request = [pscustomobject]@{ Id = $block.Id.ToLowerInvariant(); Title = $block.Title.Trim(); Subtasks = $subtasks }
    if ($FromInbox -and $block.PSObject.Properties['PlanDate']) {
        $request | Add-Member -NotePropertyName PlanDate -NotePropertyValue $block.PlanDate
    }
    $request
}

function Resolve-PlannerBlockTarget($Block, [DateTimeOffset]$Now) {
    $today = Get-PlannerDateKey $Now
    if (-not $Block.PSObject.Properties['PlanDate']) { return $today }
    $date = $Block.PlanDate
    $parsed = [datetime]::MinValue
    if ($date -isnot [string] -or $date -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z' -or
        -not [datetime]::TryParseExact($date, 'yyyy-MM-dd', $Invariant, [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
        throw 'Invalid date. Use a real date in YYYY-MM-DD format.'
    }
    $order = [string]::CompareOrdinal($date, $today)
    if ($order -lt 0) { throw "Date $date is in the past. Choose today ($today) or a future date." }
    if ($order -gt 0 -and ($Block.Subtasks | Where-Object IsCompleted | Select-Object -First 1)) {
        throw 'Future subtasks can be completed on their planned date. Remove IsCompleted: true from this request.'
    }
    $date
}

function Submit-PlannerBlock {
    param([string]$Root, [string]$File, [string]$Date)
    $block = Read-PlannerBlockRequest $File
    if ($PSBoundParameters.ContainsKey('Date')) {
        $block | Add-Member -NotePropertyName PlanDate -NotePropertyValue $Date
        [void](Resolve-PlannerBlockTarget $block ([DateTimeOffset]::Now))
    }
    $inbox = Join-Path $Root 'block-inbox'
    [void][IO.Directory]::CreateDirectory($inbox)
    # Older app versions only consume *.json and would ignore the requested date.
    $extension = if ($PSBoundParameters.ContainsKey('Date')) { '.dated' } else { '.json' }
    $pendingPath = Join-Path $inbox ('block-' + $block.Id + $extension)
    $temp = Join-Path $inbox ('.lofi-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        Write-PlannerText $temp (ConvertTo-Json -InputObject $block -Depth 5 -Compress)
        # Move publishes a complete request and never overwrites an earlier submission.
        try { [IO.File]::Move($temp, $pendingPath); "Queued block $($block.Id)." }
        catch [IO.IOException] {
            # Win32 ERROR_FILE_EXISTS / ERROR_ALREADY_EXISTS also covers a file
            # consumed by the planner between the failed move and this catch.
            if (($_.Exception.HResult -band 0xFFFF) -notin @(80,183)) { throw }
            "Block $($block.Id) was already queued."
        }
    } finally { [IO.File]::Delete($temp) }
}

function New-PlannerSubtask([string]$Text, [bool]$Completed, [DateTimeOffset]$Now) {
    [pscustomobject]@{ Id = [guid]::NewGuid().ToString('N'); Text = $Text; IsCompleted = $Completed; CreatedAt = $Now.ToString('o', $Invariant) }
}

function Set-PlannerBlock {
    param([string]$Root, [hashtable]$State, [string]$Date, [DateTimeOffset]$Now,
        [ValidateSet('create','add','complete','uncomplete','delete_subtask','delete_block','toggle')][string]$Action,
        [string]$BlockId, [string]$TaskId, [string]$Text, $Request)

    $originalState = $State
    if ($null -ne $Request -and $Action -eq 'create') {
        if ($State.BlockIds -contains $Request.Id) { return $State }
        if (-not $State.Days.ContainsKey($Date) -and $State.ActiveDate -ceq (Get-PlannerDateKey $Now) -and
            [string]::CompareOrdinal($Date, $State.ActiveDate) -gt 0) {
            # Prepare the future date in memory. The block, events and date are saved together below.
            $State = Copy-WithPlannerFutureDay $State $Date
        }
    }
    $needsToday = ($Action -in @('complete', 'uncomplete')) -or
        ($null -ne $Request -and ($Request.Subtasks | Where-Object IsCompleted | Select-Object -First 1))
    if (-not (Test-PlannerDayWritable $State $Date $Now $needsToday)) { return $originalState }
    $day = $State.Days[$Date]
    $blocks = $day.Blocks
    $ids = $State.BlockIds
    $events = @()
    if ($Action -eq 'create') {
        if ($Request) { $BlockId = $Request.Id; $Text = $Request.Title }
        else { $BlockId = [guid]::NewGuid().ToString('N') }
        if ($ids -contains $BlockId) { return $State }
        if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Trim().Length -gt 160) { throw 'Invalid block title.' }
        $tasks = @(foreach ($item in $Request.Subtasks) { New-PlannerSubtask $item.Text $item.IsCompleted $Now })
        $blocks = @($blocks) + [pscustomobject]@{ Id = $BlockId; Title = $Text.Trim(); Subtasks = $tasks; IsCollapsed = $false }
        $ids = @($ids) + $BlockId
        $events = @(foreach ($task in $tasks) {
            New-PlannerEvent -Type 'created' -Task $task -PlanDate $Date -Now $Now -NewState 'open' -BlockId $BlockId
            if ($task.IsCompleted) {
                New-PlannerEvent 'completed' $task $Date $Now 'open' 'completed' $BlockId
            }
        })
    } else {
        $block = $blocks | Where-Object Id -CEQ $BlockId | Select-Object -First 1
        if (-not $block) { return $State }
        $replacement = [pscustomobject]@{ Id = $block.Id; Title = $block.Title; Subtasks = $block.Subtasks; IsCollapsed = $block.IsCollapsed }
        switch ($Action) {
            toggle { $replacement.IsCollapsed = -not $block.IsCollapsed }
            add {
                if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Trim().Length -gt 1000 -or $block.Subtasks.Count -ge 200) { throw 'Invalid text or too many subtasks.' }
                $task = New-PlannerSubtask $Text.Trim() $false $Now
                $replacement.Subtasks = @($block.Subtasks) + $task
                $events = @(New-PlannerEvent -Type 'created' -Task $task -PlanDate $Date -Now $Now -NewState 'open' -BlockId $BlockId)
            }
            delete_block {
                $events = @(foreach ($task in $block.Subtasks) {
                    $previous = if ($task.IsCompleted) { 'completed' } else { 'open' }
                    New-PlannerEvent 'deleted' $task $Date $Now $previous 'deleted' $BlockId
                })
                $replacement = $null
            }
            default {
                $task = $block.Subtasks | Where-Object Id -CEQ $TaskId | Select-Object -First 1
                if (-not $task) { return $State }
                $previous = if ($task.IsCompleted) { 'completed' } else { 'open' }
                if ($Action -eq 'delete_subtask') {
                    $replacement.Subtasks = @($block.Subtasks | Where-Object Id -CNE $TaskId)
                    $events = @(New-PlannerEvent 'deleted' $task $Date $Now $previous 'deleted' $BlockId)
                } else {
                    $completed = $Action -eq 'complete'
                    if ($task.IsCompleted -eq $completed) { return $State }
                    $updated = [pscustomobject]@{ Id = $task.Id; Text = $task.Text; CreatedAt = $task.CreatedAt; IsCompleted = $completed }
                    $replacement.Subtasks = @(foreach ($item in $block.Subtasks) { if ($item.Id -ceq $TaskId) { $updated } else { $item } })
                    $type = if ($completed) { 'completed' } else { 'uncompleted' }
                    $status = if ($completed) { 'completed' } else { 'open' }
                    $events = @(New-PlannerEvent $type $task $Date $Now $previous $status $BlockId)
                }
            }
        }
        $blocks = @(foreach ($item in $blocks) {
            if ($item.Id -cne $BlockId) { $item } elseif ($null -ne $replacement) { $replacement }
        })
    }
    $next = $State.Clone()
    $next.Days = $State.Days.Clone()
    $next.Days[$Date] = [pscustomobject]@{ Date = $Date; ArchivedAt = $null; Tasks = $day.Tasks; Notes = $day.Notes; Blocks = $blocks }
    $next.BlockIds = $ids
    $next.Events = @($State.Events) + $events
    Save-PlannerStore $Root $next $originalState.SchemaVersion
    $next
}

function Receive-PlannerBlock {
    param([string]$Root, [hashtable]$State, [DateTimeOffset]$Now)
    $result = @{ State = $State; Imported = 0; ImportedDates = @(); Rejected = 0; Rejection = ''; Error = $false }
    $inbox = Join-Path $Root 'block-inbox'
    if (-not [IO.Directory]::Exists($inbox) -or $State.ActiveDate -cne (Get-PlannerDateKey $Now)) { return $result }
    $pending = Get-ChildItem -LiteralPath $inbox -File | Where-Object { $_.Extension -in @('.json', '.dated') }
    foreach ($file in ($pending | Sort-Object LastWriteTimeUtc, Name | Select-Object -First 10)) {
        try {
            try {
                $block = Read-PlannerBlockRequest $file.FullName -FromInbox
                if ($file.BaseName -cne ('block-' + $block.Id)) { throw 'Request filename does not match its ID.' }
                if (($file.Extension -eq '.dated') -ne [bool]$block.PSObject.Properties['PlanDate']) {
                    throw 'Dated import file does not match its contents.'
                }
                $date = Resolve-PlannerBlockTarget $block $Now
            } catch {
                $result.Rejection = $_.Exception.Message
                [IO.File]::Move($file.FullName, ($file.FullName + '.' + [guid]::NewGuid().ToString('N') + '.rejected'))
                $result.Rejected++
                continue
            }
            $next = Set-PlannerBlock -Root $Root -State $result.State -Date $date -Now $Now -Action create -Request $block
            if (-not [object]::ReferenceEquals($result.State, $next)) {
                $result.State = $next
                $result.Imported++
                $result.ImportedDates += $date
            }
            [IO.File]::Delete($file.FullName)
        } catch {
            $result.Error = $true
            break
        }
    }
    $result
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

Export-ModuleMember -Function Open-PlannerStore, Invoke-PlannerChange, Edit-PlannerTask, Move-PlannerTask, Get-PlannerDateKey, Write-PlannerText, Sync-PlannerDay, Get-PlannerCarryover, Get-PlannerCompletedTotal, Export-PlannerJournal, Set-PlannerBlock, Submit-PlannerBlock, Receive-PlannerBlock, New-PlannerFutureDay, Test-PlannerDayWritable, Assert-PlannerRecommendation, Get-PlannerRecommendationKeys, Add-PlannerRecommendations
