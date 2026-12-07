[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    # The month as mm.yyyy, e.g. 11.2026 - parsed by ConvertFrom-MotionMonth (motion_rules.ps1), never in chat.
    [Parameter(Mandatory = $true, Position = 0, ParameterSetName = 'Run')] [string]$Month,
    # Same start as a real run (token, project, sections, team), then stops and writes nothing. ~5 s.
    [Parameter(Mandatory = $true, ParameterSetName = 'Check')] [switch]$CheckSetup
)
# /weekly_Motion_report - hours of the Motion Design team on the project "Motion Design: Backlog" for one month.
# Rules (period, who counts, section, game attribution) live in motion_rules.ps1, tested by test_motion_rules.ps1.
# Russian text below is written as HTML entities: Windows PowerShell 5.1 reads a BOM-less .ps1 as ANSI.

$ErrorActionPreference = "Stop"
$BASE       = $PSScriptRoot   # the script's own folder: a copy of the repo works on itself, never on the original
$GUARDRAILS = Join-Path (Split-Path $BASE -Parent) 'guardrails'
$engine     = Join-Path $GUARDRAILS 'asana_http.ps1'
$patFile    = Join-Path $BASE 'asana_pat.txt'
if (-not (Test-Path -LiteralPath $engine))  { throw "Shared engine not found: $engine - put the folder 'guardrails' next to the repo folder" }
if (-not (Test-Path -LiteralPath $patFile)) { throw "Asana token not found: $patFile - one line, your own Personal Access Token" }
. (Join-Path $BASE 'motion_rules.ps1')

$MOTION_PROJECT_GID = '1213598068805302'   # Motion Design: Backlog
$MOTION_TEAM_GID    = '1213529841611676'   # Motion Design (team)

if ($CheckSetup) {
    Write-Host "=== Motion Report: setup check (writes nothing) ==="
} else {
    $period = ConvertFrom-MotionMonth $Month   # a wrong format stops here, before any API call
    $state  = Get-MotionMonthState $period (Get-Date)
    if ($state -eq 'future') { throw "Month $Month has not started yet - nothing to report, nothing written" }
    $Start = $period.Start; $End = $period.End; $periodKey = $period.Key; $Label = $period.Label
    $StartDisp = $period.StartDisp; $EndDisp = $period.EndDisp
    # motion_time_data_*, not time_data_*: this repo also holds the ART report's time_data_*.json, and the
    # comparison / trend sections must never read another report's months.
    $jsonFile = Join-Path $BASE "motion_time_data_$periodKey.json"
    $htmlFile = Join-Path $BASE "Motion_report_$periodKey.html"
    Write-Host "=== Motion Report: $Label ($StartDisp - $EndDisp) ==="
    if ($state -eq 'partial') { Write-Host "  WARNING: $Month is not over yet - the report is PARTIAL; rebuild it after $EndDisp" }
    Write-Host "JSON: $jsonFile"
    Write-Host "HTML: $htmlFile"
}

$PAT = (Get-Content -LiteralPath $patFile -Raw)
if (-not $PAT -or -not $PAT.Trim()) { throw "Asana token file is empty: $patFile" }
$headers = @{ Authorization = "Bearer $($PAT.Trim())" }
$PAT = $null
$apiBase = "https://app.asana.com/api/1.0"

# Every GET goes through the shared retry engine: a network drop is retried ~2 min, then the run aborts
# BEFORE writing JSON/HTML, so the previous report stays. 404 = deleted during the run, counted.
. $engine
function Invoke-AsanaGet([string]$url, [switch]$AllowNotFound) {
    Invoke-AsanaGetWithRetry -Url $url -RequestHeaders $headers -AllowNotFound:$AllowNotFound
}
# All pages of a list endpoint -> { Gone; Items }. Gone = the parent object was deleted (404); a failed
# page throws. An object, not a bare array: PS 5.1 wraps/unrolls returned arrays, and @(...) around a
# comma-returned array made one element of the whole list (07.12.2026: "team: 1 member" for 18).
function Get-AsanaAll([string]$url, [switch]$AllowNotFound) {
    $items  = New-Object System.Collections.Generic.List[object]
    $offset = $null
    do {
        $u = if ($offset) { "$url&offset=$offset" } else { $url }
        $resp = Invoke-AsanaGet $u -AllowNotFound:$AllowNotFound
        if ($null -eq $resp) { return [pscustomobject]@{ Gone = $true; Items = @() } }
        foreach ($d in @($resp.data)) { $items.Add($d) }
        $offset = if ($resp.next_page -and $resp.next_page.offset) { $resp.next_page.offset } else { $null }
    } while ($offset)
    [pscustomobject]@{ Gone = $false; Items = $items.ToArray() }
}
$script:goneTasks = 0

if ($CheckSetup) { Write-Host "Asana user: $((Invoke-AsanaGet "$apiBase/users/me?opt_fields=name").data.name)" }

# Project, its sections and the team - read live on every run, nothing listed by hand
$proj = (Invoke-AsanaGet "$apiBase/projects/${MOTION_PROJECT_GID}?opt_fields=name,archived,workspace.gid").data
$MOTION_NAME = [string]$proj.name
if ([bool]$proj.archived) { Write-Host "  WARNING: project $MOTION_NAME is archived" }
$sectionOrder = @((Get-AsanaAll "$apiBase/projects/$MOTION_PROJECT_GID/sections?opt_fields=name&limit=100").Items | ForEach-Object { [string]$_.name })
Write-Host "  Project: $MOTION_NAME ($MOTION_PROJECT_GID); sections: $($sectionOrder -join ' | ')"
# The game of a task comes from the field "Bundle ID (motion design)" (motion_rules.ps1). Gone from the
# project -> every task would silently become "no game": stop here instead.
$fieldNames = @{}
foreach ($cs in @((Get-AsanaAll "$apiBase/projects/$MOTION_PROJECT_GID/custom_field_settings?opt_fields=custom_field.gid,custom_field.name&limit=100").Items)) {
    if ($cs.custom_field) { $fieldNames[[string]$cs.custom_field.gid] = [string]$cs.custom_field.name }
}
Assert-MotionBundleField $fieldNames $MOTION_NAME
Write-Host "  Game field: $($fieldNames[$MOTION_BUNDLE_FIELD_GID]) ($MOTION_BUNDLE_FIELD_GID)"
# Game projects = workspace projects with a bundle in the name, archived included (a game's project can be
# archived while its creatives are still made)
$wsProjects = Get-AsanaAll "$apiBase/workspaces/$([string]$proj.workspace.gid)/projects?opt_fields=name,archived&limit=100"
$gameIndex  = ConvertTo-MotionGameIndex $wsProjects.Items
if ($gameIndex.Games.Count -eq 0) { throw "No game projects found among $(@($wsProjects.Items).Count) workspace projects (bundle in [...] or <...> of the name) - refusing to build a report without games" }
Write-Host "  Game projects in Asana (bundle in the name): $($gameIndex.Games.Count) of $(@($wsProjects.Items).Count) projects"
$liveByGid = @{}
foreach ($u in @((Get-AsanaAll "$apiBase/teams/$MOTION_TEAM_GID/users?opt_fields=name&limit=100").Items)) { $liveByGid[[string]$u.gid] = [string]$u.name }
if ($liveByGid.Count -eq 0) { throw "Motion Design team returned 0 members - refusing to build a report with nobody in it" }
# Excluded members ($MOTION_EXCLUDED_GIDS, motion_rules.ps1) are not shown anywhere in the report. The repo
# keeps their gids only (it is public); names, to re-read the page for them, come from the team read or,
# for one who left the team, from /users/<gid>.
$nameByGid = @{}; foreach ($k in $liveByGid.Keys) { $nameByGid[$k] = $liveByGid[$k] }
foreach ($g in $MOTION_EXCLUDED_GIDS) {
    if (-not $nameByGid.ContainsKey($g)) {
        $u = Invoke-AsanaGet "$apiBase/users/${g}?opt_fields=name" -AllowNotFound
        if ($u) { $nameByGid[$g] = [string]$u.data.name }
    }
}
$MOTION_EXCLUDED = ConvertTo-MotionExcluded $MOTION_EXCLUDED_GIDS $nameByGid
$resolved      = Resolve-MotionTeam $liveByGid $MOTION_EXCLUDED
$teamByGid     = $resolved.Team
$excludedByGid = $resolved.Excluded
$excludedNames = @(@($MOTION_EXCLUDED.Values) + @($excludedByGid.Values) | Sort-Object -Unique)
if ($teamByGid.Count -eq 0) { throw "Every Motion Design member is excluded - nobody left to report" }
if ($resolved.Missing.Count) { Write-Host "  WARNING: excluded but no longer in the Motion Design team - review `$MOTION_EXCLUDED_GIDS in motion_rules.ps1: $(($resolved.Missing.GetEnumerator() | ForEach-Object { "$($_.Value) ($($_.Key))" }) -join ', ')" }
$dupNames = @($teamByGid.Values | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
if ($dupNames.Count) { Write-Host "  WARNING: two team members share a name, their hours would merge: $($dupNames -join ', ')" }
Write-Host "  Motion Design team: $($liveByGid.Count) members, $($teamByGid.Count) counted, $($excludedByGid.Count) excluded by decision ($(@($excludedByGid.Values | Sort-Object) -join ', '))"

if ($CheckSetup) {
    $history = @(Get-ChildItem -LiteralPath $BASE -Filter 'motion_time_data_*.json' | ForEach-Object { $_.BaseName -replace '^motion_time_data_', '' } | Sort-Object)
    Write-Host "  Months already built (comparison / trend): $($history.Count)$(if ($history) { ' (' + ($history -join ', ') + ')' })"
    Write-Host "`nSetup OK: token, project, sections and team are readable. Nothing was written."
    exit 0
}

# Names of the team, excluded members included, for the check that keeps people's names out of the public
# repo (names_guard.py in the git hooks). Local only (*.json is not in git), rewritten on every run.
$knownNames = @($nameByGid.Values | Where-Object { $_ } | Sort-Object -Unique)
$knownFile  = Join-Path $BASE 'known_people.json'
[IO.File]::WriteAllText($knownFile, (ConvertTo-Json -InputObject $knownNames), (New-Object System.Text.UTF8Encoding($false)))
$knownBack = Get-Content -LiteralPath $knownFile -Raw -Encoding UTF8 | ConvertFrom-Json
if (@($knownBack).Count -ne $knownNames.Count) { throw "known_people.json: re-read gives $(@($knownBack).Count) names, written $($knownNames.Count)" }
Write-Host "  Saved and re-read: known_people.json ($($knownNames.Count) names, for the git hooks)"

# ============================================================
# STEP 1 - tasks of the project + all their subtasks (any depth)
# ============================================================
Write-Host "`n[1/3] Collecting tasks of $MOTION_NAME (+ subtasks, any depth)..."
$allTasks = @{}
# The task's own value of the Bundle ID field ('' when empty or not on the task)
function Get-BundleField($Task) {
    if (-not $Task.PSObject.Properties['custom_fields']) { return '' }
    foreach ($c in @($Task.custom_fields)) { if ($c -and [string]$c.gid -eq $MOTION_BUNDLE_FIELD_GID) { return [string]$c.display_value } }
    ''
}
# Subtasks are not project members (/projects/{gid}/tasks never returns them): each one is expanded
# recursively and carries its top-level parent's memberships (section, game project); its own Bundle ID and
# its parent are kept for the game (motion_rules.ps1 Get-MotionGame).
function Add-SubtasksRecursive([string]$parentGid, $inheritedMems) {
    $subs = Get-AsanaAll "$apiBase/tasks/$parentGid/subtasks?opt_fields=gid,name,permalink_url,custom_fields.gid,custom_fields.display_value&limit=100" -AllowNotFound
    if ($subs.Gone) { $script:goneTasks++; return }
    foreach ($st in @($subs.Items)) {
        if ($allTasks.ContainsKey([string]$st.gid)) { continue }
        $allTasks[[string]$st.gid] = @{
            name          = [string]$st.name
            permalink_url = if ($st.PSObject.Properties['permalink_url']) { [string]$st.permalink_url } else { '' }
            memberships   = $inheritedMems
            isSub         = $true
            bundle        = Get-BundleField $st
            parent        = $parentGid
        }
        Add-SubtasksRecursive ([string]$st.gid) $inheritedMems
    }
}
$top = @((Get-AsanaAll "$apiBase/projects/$MOTION_PROJECT_GID/tasks?opt_fields=gid,name,permalink_url,parent.gid,custom_fields.gid,custom_fields.display_value,memberships.project.gid,memberships.project.name,memberships.section.name&limit=100").Items)
Write-Host "  Top-level tasks: $($top.Count)"
$k = 0
foreach ($task in $top) {
    $k++
    if ($k % 100 -eq 0) { Write-Host "  [$k / $($top.Count)] expanded, $($allTasks.Count) incl. subtasks  $(Get-Date -Format 'HH:mm:ss')" }
    if ($allTasks.ContainsKey([string]$task.gid)) { continue }
    $mems = ConvertTo-MotionMemberships $task.memberships
    $allTasks[[string]$task.gid] = @{
        name          = [string]$task.name
        permalink_url = if ($task.PSObject.Properties['permalink_url']) { [string]$task.permalink_url } else { '' }
        memberships   = $mems
        isSub         = $false
        bundle        = Get-BundleField $task
        # a project task can itself be a subtask of a task outside the project ("14092 <creative request>")
        parent        = if ($task.PSObject.Properties['parent'] -and $task.parent) { [string]$task.parent.gid } else { '' }
    }
    Add-SubtasksRecursive ([string]$task.gid) $mems
}
Write-Host "Total tasks incl. subtasks: $($allTasks.Count)"

# ============================================================
# STEP 2 - time entries in the month; only the team's count (Select-MotionEntries)
# ============================================================
Write-Host "`n[2/3] Time entries $StartDisp - $EndDisp ..."
$processed    = @{}
$gameInput    = @{}   # gid -> what Get-MotionGame reads: name, own Bundle ID, ancestors, memberships
$outerTasks   = @{}   # parents outside the project, read once: gid -> @{name; bundle; parent} ($null = deleted)
# Parents of a task, nearest first, with their Bundle ID - read only for a task without its own. Parents in the
# project come from step 1; a parent outside it is one GET (cached).
function Get-TaskAncestors([string]$parentGid) {
    $chain = New-Object System.Collections.Generic.List[object]
    $g = $parentGid; $depth = 0
    while ($g -and $depth -lt 20) {
        $depth++
        if ($allTasks.ContainsKey($g)) { $p = $allTasks[$g] }
        else {
            if (-not $outerTasks.ContainsKey($g)) {
                $d = Invoke-AsanaGet "$apiBase/tasks/${g}?opt_fields=name,parent.gid,custom_fields.gid,custom_fields.display_value" -AllowNotFound
                $outerTasks[$g] = if ($null -eq $d) { $null } else {
                    @{ name = [string]$d.data.name; bundle = (Get-BundleField $d.data); parent = $(if ($d.data.parent) { [string]$d.data.parent.gid } else { '' }) } }
            }
            $p = $outerTasks[$g]
            if ($null -eq $p) { break }
        }
        $chain.Add(@{ gid = $g; name = [string]$p.name; bundle = [string]$p.bundle })
        $g = [string]$p.parent
    }
    , $chain.ToArray()   # caller assigns it as is, no @(): @() around a comma-returned array nests it
}
$outsideMin   = @{}   # name -> minutes on the project's tasks by people outside the team (left out, printed)
$excludedMin  = @{}   # name -> minutes of excluded members (not shown in the report, one console line)
$teamMinTotal = 0
$i = 0
foreach ($gid in @($allTasks.Keys)) {
    $i++
    if ($i % 100 -eq 0) { Write-Host "  [$i / $($allTasks.Count)] $(Get-Date -Format 'HH:mm:ss')" }
    $entries = Get-AsanaAll "$apiBase/tasks/$gid/time_tracking_entries?opt_fields=duration_minutes,entered_on,created_by.name,created_by.gid&limit=100" -AllowNotFound
    if ($entries.Gone) { $script:goneTasks++; continue }
    $sel = Select-MotionEntries $entries.Items $teamByGid $Start $End $excludedByGid
    foreach ($kv in $sel.Excluded.GetEnumerator()) { $excludedMin[$kv.Key] = [int]$excludedMin[$kv.Key] + [int]$kv.Value }
    if ($sel.Team.Count -eq 0 -and $sel.Outside.Count -eq 0) { continue }
    foreach ($kv in $sel.Outside.GetEnumerator()) { $outsideMin[$kv.Key] = [int]$outsideMin[$kv.Key] + [int]$kv.Value }
    # A task with only outsiders' time is kept in the JSON with minutes 0 - so "left out" can be traced to
    # tasks (07.12.2026: 274 h by 5 people outside the team, visible only as one console line). It never
    # reaches the page: Get-MotionRows drops rows without counted minutes.
    $t  = $allTasks[$gid]
    $min = 0; foreach ($v in $sel.Team.Values) { $min += [int]$v }
    $teamMinTotal += $min
    $anc = if (Get-MotionBundle $t.bundle) { @() } else { Get-TaskAncestors $t.parent }
    $gameInput[$gid] = @{ name = $t.name; bundle = $t.bundle; ancestors = $anc; memberships = $t.memberships }
    $processed[$gid] = @{
        name               = $t.name
        permalink_url      = $t.permalink_url
        is_subtask         = [bool]$t.isSub
        section            = Get-MotionSection $t.memberships $MOTION_PROJECT_GID
        minutes            = $min
        by_logger          = $sel.Team      # team members only, minutes
        outside_by_logger  = $sel.Outside   # left out of the report, kept for the record
    }
}
$teamTasks = @($processed.Values | Where-Object { $_.minutes -gt 0 }).Count
Write-Host "Tasks with the team's time in period: $teamTasks  ($([math]::Round($teamMinTotal / 60, 1)) h); with outsiders' time only: $($processed.Count - $teamTasks)"

# Game of every task (motion_rules.ps1): Bundle ID -> parent's Bundle ID -> game project -> game name in the title
$gameOf = Resolve-MotionGames $gameInput $gameIndex
foreach ($gid in @($processed.Keys)) {
    $g = $gameOf[$gid]
    $processed[$gid].game_key      = $g.Key
    $processed[$gid].game          = $g.Name
    $processed[$gid].bundle        = $g.Bundle
    $processed[$gid].game_project  = $g.Project
    $processed[$gid].game_source   = $g.Source
    $processed[$gid].game_conflict = $g.Conflict
}
$counted = @($processed.GetEnumerator() | Where-Object { $_.Value.minutes -gt 0 })
function HoursOf($items) { $m = 0; foreach ($x in @($items)) { $m += [int]$x.Value.minutes }; [math]::Round($m / 60, 1) }
$srcLine = foreach ($s in 'bundle', 'parent_bundle', 'project', 'title', 'none') {
    $it = @($counted | Where-Object { $_.Value.game_source -eq $s }); "$s $($it.Count) ($(HoursOf $it) h)" }
Write-Host "  Game of a task (Bundle ID / parent's Bundle ID / game project / title / none): $($srcLine -join ', ')"
$noGame   = @($counted | Where-Object { $_.Value.game_source -eq 'none' })
$conflict = @($counted | Where-Object { $_.Value.game_conflict })
if ($noGame.Count) { Write-Host "  WARNING: no game for $($noGame.Count) tasks ($(HoursOf $noGame) h) - empty Bundle ID on the task and its parents, no game project, no game name in the title: $(($noGame | ForEach-Object { "'$($_.Value.name)' $(HoursOf $_) h" }) -join '; ')" }
if ($conflict.Count) { Write-Host "  WARNING: the title names another game than Bundle ID ($($conflict.Count) tasks, counted by Bundle ID): $(($conflict | ForEach-Object { "'$($_.Value.name)' -> $($_.Value.game), title: $($_.Value.game_conflict)" }) -join '; ')" }
$nearList = foreach ($grp in @($counted | Where-Object { $_.Value.game_key -and -not $_.Value.game_project } | Group-Object { $_.Value.game_key })) {
    $near = @(Find-MotionNearProjects $grp.Name $gameIndex)
    if ($near.Count) { [pscustomobject]@{ Bundle = $grp.Group[0].Value.bundle; Game = $grp.Group[0].Value.game; Near = ($near -join ', '); Hours = (HoursOf $grp.Group) } }
}
$nearList = @($nearList)
if ($nearList.Count) { Write-Host "  WARNING: Bundle ID matches no Asana project but looks like a project's bundle (counted as its own game): $(($nearList | ForEach-Object { "$($_.Bundle) ($($_.Game), $($_.Hours) h) ~ $($_.Near)" }) -join '; ')" }
$sameName = @(Find-MotionSameNameGames $gameOf)
if ($sameName.Count) { Write-Host "  WARNING: two games (different bundles) share a name - one game may be split in two rows: $($sameName -join ', ')" }
Write-Host "Tasks deleted during the run (404, skipped): $($script:goneTasks)"
$outsideTotal = 0; foreach ($v in $outsideMin.Values) { $outsideTotal += $v }
if ($outsideMin.Count) {
    Write-Host "  Left out: $([math]::Round($outsideTotal / 60, 1)) h on the project by people outside the Motion Design team: $(($outsideMin.GetEnumerator() | Sort-Object { -$_.Value } | ForEach-Object { "$($_.Key) $([math]::Round($_.Value / 60, 1)) h" }) -join ', ')"
}
if ($excludedMin.Count) {
    $excTotal = 0; foreach ($v in $excludedMin.Values) { $excTotal += $v }
    Write-Host "  Excluded by decision (not in the report): $([math]::Round($excTotal / 60, 1)) h - $(($excludedMin.GetEnumerator() | Sort-Object { -$_.Value } | ForEach-Object { "$($_.Key) $([math]::Round($_.Value / 60, 1)) h" }) -join ', ')"
}
# 0 h for a whole month is not a report: refuse rather than overwrite a good one with an empty page
if ($teamMinTotal -le 0) { throw "0 h by the Motion Design team on $MOTION_NAME in $Label - nothing written (wrong month, or the team does not log here)" }

$processed | ConvertTo-Json -Depth 10 | Out-File -LiteralPath $jsonFile -Encoding utf8
# Re-read what was written: same tasks, same minutes - a mismatch stops before the HTML is touched
$data = Get-Content -LiteralPath $jsonFile -Raw -Encoding UTF8 | ConvertFrom-Json
$backCount = @($data.PSObject.Properties).Count
$backMin = 0; foreach ($p in $data.PSObject.Properties) { $backMin += [int]$p.Value.minutes }
if ($backCount -ne $processed.Count -or $backMin -ne $teamMinTotal) {
    throw "REREAD MISMATCH in $jsonFile - $backCount tasks / $backMin min written, $($processed.Count) / $teamMinTotal expected"
}
Write-Host "Saved and re-read: $jsonFile  ($backCount tasks, $backMin min)"

# ============================================================
# STEP 3 - HTML
# ============================================================
Write-Host "`n[3/3] Generating HTML..."

function Esc([string]$s) { $s -replace '&','&amp;' -replace '<','&lt;' -replace '>','&gt;' -replace '"','&quot;' }
function Fmt([double]$h) {
    if ($h -eq [math]::Floor($h)) { "$([int]$h)" } else { "$([math]::Round($h,2))" }
}
function Section-Label([string]$s) { if ($s) { $s } else { '&#1041;&#1077;&#1079; &#1089;&#1077;&#1082;&#1094;&#1080;&#1080;' } }
$pillColors = @(@('#feebc8','#7b341e'), @('#bee3f8','#2a69ac'), @('#e9d8fd','#553c9a'), @('#c6f6d5','#276749'), @('#fed7e2','#97266d'), @('#e2e8f0','#4a5568'))
function Section-Pill([string]$s) {
    $ix = [array]::IndexOf($sectionOrder, $s)
    $c  = if ($ix -ge 0) { $pillColors[$ix % ($pillColors.Count - 1)] } else { $pillColors[-1] }
    '<span class="art-pill" style="background:' + $c[0] + ';color:' + $c[1] + ';">' + (Esc (Section-Label $s)) + '</span>'
}
function Build-TrendSvg([array]$points) {
    $W = 1000; $H = 260
    $padL = 50; $padR = 30; $padT = 20; $padB = 40
    $plotW = $W - $padL - $padR
    $plotH = $H - $padT - $padB
    $vmax = ($points | ForEach-Object { $_.Value } | Measure-Object -Maximum).Maximum
    if ($vmax -le 0) { $vmax = 1 }
    $top = 50 * ([math]::Floor($vmax / 50) + 1)
    $n = $points.Count
    $step = if ($n -gt 1) { $plotW / ($n - 1) } else { 0 }
    $svg = [System.Collections.Generic.List[string]]::new()
    [void]$svg.Add('<svg viewBox="0 0 ' + $W + ' ' + $H + '" width="100%" height="' + $H + '" role="img" aria-label="&#1044;&#1080;&#1085;&#1072;&#1084;&#1080;&#1082;&#1072; &#1079;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084; &#1087;&#1086; &#1084;&#1077;&#1089;&#1103;&#1094;&#1072;&#1084;">')
    for ($g = 0; $g -le 4; $g++) {
        $val = [math]::Round($top * $g / 4)
        $y = $padT + $plotH - ($val / $top * $plotH)
        [void]$svg.Add('<line x1="' + $padL + '" y1="' + [math]::Round($y,1) + '" x2="' + ($W-$padR) + '" y2="' + [math]::Round($y,1) + '" stroke="#e2e8f0" stroke-width="1"/>')
        [void]$svg.Add('<text x="' + ($padL-10) + '" y="' + [math]::Round($y+4,1) + '" font-size="11" fill="#a0aec0" text-anchor="end" font-family="-apple-system,Segoe UI,sans-serif">' + $val + '</text>')
    }
    $pts = @()
    for ($i = 0; $i -lt $n; $i++) {
        $px = $padL + $step * $i
        $py = $padT + $plotH - ($points[$i].Value / $top * $plotH)
        $pts += @{x=$px; y=$py; label=$points[$i].Label; v=$points[$i].Value}
    }
    $pathD = 'M ' + (($pts | ForEach-Object { [string][math]::Round($_.x,1) + ',' + [string][math]::Round($_.y,1) }) -join ' L ')
    [void]$svg.Add('<path d="' + $pathD + '" fill="none" stroke="#667eea" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round"/>')
    foreach ($p in $pts) {
        $xr = [math]::Round($p.x,1); $yr = [math]::Round($p.y,1)
        [void]$svg.Add('<circle cx="' + $xr + '" cy="' + $yr + '" r="5" fill="#667eea" stroke="white" stroke-width="2"><title>' + $p.label + ': ' + $p.v + ' &#1079;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084;</title></circle>')
        [void]$svg.Add('<text x="' + $xr + '" y="' + [math]::Round($p.y-14,1) + '" font-size="13" font-weight="700" fill="#2d3748" text-anchor="middle" font-family="-apple-system,Segoe UI,sans-serif">' + $p.v + '</text>')
        [void]$svg.Add('<text x="' + $xr + '" y="' + ($H-10) + '" font-size="12" fill="#718096" text-anchor="middle" font-family="-apple-system,Segoe UI,sans-serif">' + $p.label + '</text>')
    }
    [void]$svg.Add('</svg>')
    ($svg -join '')
}

$rows = Get-MotionRows $data $excludedNames   # no @(): the function returns the array whole (comma), @() would nest it

# Aggregate - one row per game (key = bundle; '' = no game, always shown last, never under a project)
$NO_GAME = '&#1048;&#1075;&#1088;&#1072; &#1085;&#1077; &#1086;&#1087;&#1088;&#1077;&#1076;&#1077;&#1083;&#1077;&#1085;&#1072;'
$byProject = @{}; $bySection = @{}; $byPerson = @{}
foreach ($r in $rows) {
    $gk   = [string]$r.gameKey
    $gameHtml = if ($gk) { Esc $r.project } else { $NO_GAME }
    $who  = (@($r.people.GetEnumerator() | Sort-Object { $_.Value } -Descending | ForEach-Object { $_.Key })) -join ', '
    if (-not $byProject.ContainsKey($gk)) { $byProject[$gk] = @{ tasks = [System.Collections.Generic.List[object]]::new(); hours = 0.0; sections = @{}; nameHtml = $gameHtml; bundle = [string]$r.bundle; hasProject = $false } }
    $byProject[$gk].tasks.Add(@{ name = $r.name; url = $r.url; isSub = $r.isSub; who = $who; section = $r.section; hours = $r.hours; source = $r.source; conflict = $r.conflict })
    $byProject[$gk].hours += $r.hours
    $byProject[$gk].sections[$r.section] = 1
    if ($gk -and $gameIndex.ByBundle.ContainsKey($gk)) { $byProject[$gk].hasProject = $true }
    $bySection[$r.section] = [double]$bySection[$r.section] + $r.hours
    foreach ($p in @($r.people.Keys)) {
        if (-not $byPerson.ContainsKey($p)) { $byPerson[$p] = @{ tasks = [System.Collections.Generic.List[object]]::new(); hours = 0.0 } }
        $byPerson[$p].tasks.Add(@{ name = $r.name; url = $r.url; isSub = $r.isSub; section = $r.section; projHtml = $gameHtml; hours = [double]$r.people[$p] })
        $byPerson[$p].hours += [double]$r.people[$p]
    }
}
$totalH = 0.0; foreach ($r in $rows) { $totalH += $r.hours }
$totalT = $rows.Count
$totalP = @($byProject.Keys | Where-Object { $_ }).Count   # games; "no game" is not one
$totalE = $byPerson.Count
$totalHInt = [math]::Round($totalH)
$secCards = @(Get-MotionSectionCards $bySection $sectionOrder)
$sortedProj   = @($byProject.GetEnumerator() | Sort-Object { if ($_.Key) { 0 } else { 1 } }, { -$_.Value.hours })
$sortedPeople = @($byPerson.GetEnumerator()  | Sort-Object { $_.Value.hours } -Descending)
$maxH = 0.0; foreach ($v in $byProject.Values) { if ($v.hours -gt $maxH) { $maxH = $v.hours } }
$barColors = @('#667eea','#764ba2','#f093fb','#4facfe','#f5576c','#fd746c','#43e97b',
               '#fa709a','#30cfd0','#a8edea','#feb692','#96fbc4','#5ee7df','#b490ca','#fda085')

$L = [System.Collections.Generic.List[string]]::new()
[void]$L.Add('<!DOCTYPE html>')
[void]$L.Add('<html lang="ru">')
[void]$L.Add('<head>')
[void]$L.Add('<meta charset="UTF-8">')
[void]$L.Add('<title>Motion Design Report &#8212; ' + $Label + '</title>')
[void]$L.Add('<style>')
[void]$L.Add('* { box-sizing:border-box; margin:0; padding:0; }')
[void]$L.Add('body { font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; background:#f5f6fa; color:#2d3748; font-size:14px; }')
[void]$L.Add('.container { max-width:1200px; margin:0 auto; padding:24px; }')
[void]$L.Add('.header { background:linear-gradient(135deg,#667eea 0%,#764ba2 100%); color:white; border-radius:12px; padding:28px 32px; margin-bottom:24px; }')
[void]$L.Add('.header h1 { font-size:24px; font-weight:700; margin-bottom:6px; }')
[void]$L.Add('.header .meta { opacity:.85; font-size:13px; }')
[void]$L.Add('.header .stats { display:flex; gap:32px; margin-top:20px; flex-wrap:wrap; }')
[void]$L.Add('.stat { text-align:center; }')
[void]$L.Add('.stat-val { font-size:28px; font-weight:700; }')
[void]$L.Add('.stat-lbl { font-size:12px; opacity:.8; margin-top:2px; }')
[void]$L.Add('.notice-g { background:#f0fff4; border-left:4px solid #38a169; padding:12px 16px; border-radius:6px; margin-bottom:24px; font-size:13px; color:#276749; }')
[void]$L.Add('.notice-y { background:#fffff0; border-left:4px solid #d69e2e; padding:12px 16px; border-radius:6px; margin-bottom:24px; font-size:13px; color:#744210; }')
[void]$L.Add('.section-title { font-size:16px; font-weight:700; color:#4a5568; margin-bottom:12px; display:flex; align-items:center; gap:8px; }')
[void]$L.Add('.section-title::before { content:""; display:block; width:4px; height:18px; background:#667eea; border-radius:2px; }')
[void]$L.Add('.section-title a { color:inherit; text-decoration:none; }')
[void]$L.Add('.section-title a:hover { text-decoration:underline; }')
[void]$L.Add('.card { background:white; border-radius:12px; padding:20px 24px; margin-bottom:24px; box-shadow:0 1px 3px rgba(0,0,0,.08); }')
[void]$L.Add('.badge { display:inline-block; padding:2px 8px; border-radius:10px; font-size:11px; font-weight:600; }')
[void]$L.Add('.rank-1 { color:#744210; background:#fefcbf; } .rank-2 { color:#1a365d; background:#bee3f8; } .rank-3 { color:#22543d; background:#c6f6d5; }')
[void]$L.Add('.hours { font-weight:700; font-size:15px; color:#2d3748; }')
[void]$L.Add('.pct { font-weight:600; color:#718096; font-size:13px; }')
[void]$L.Add('.art-types { display:flex; flex-wrap:wrap; gap:4px; }')
[void]$L.Add('.art-pill { display:inline-block; padding:1px 7px; border-radius:8px; font-size:11px; font-weight:500; }')
[void]$L.Add('details.proj-row { margin-bottom:8px; border:1px solid #e2e8f0; border-radius:8px; overflow:hidden; }')
[void]$L.Add('details.proj-row > summary { cursor:pointer; padding:10px 14px; background:#f7f8fc; list-style:none; display:flex; align-items:center; gap:14px; }')
[void]$L.Add('details.proj-row > summary::-webkit-details-marker { display:none; }')
[void]$L.Add('details.proj-row > summary::after { content:"\25B8"; color:#a0aec0; font-size:12px; }')
[void]$L.Add('details.proj-row[open] > summary { border-radius:8px 8px 0 0; }')
[void]$L.Add('details.proj-row[open] > summary::after { content:"\25BE"; }')
[void]$L.Add('.proj-row-rank { flex-shrink:0; width:22px; }')
[void]$L.Add('.proj-row-name { flex:1; min-width:160px; display:flex; align-items:center; gap:8px; flex-wrap:wrap; }')
[void]$L.Add('.proj-row-tasks { flex-shrink:0; width:64px; text-align:center; color:#718096; font-size:13px; }')
[void]$L.Add('.game-name { display:flex; flex-direction:column; }')
[void]$L.Add('.bundle-tag { font-size:11px; color:#a0aec0; font-weight:400; }')
[void]$L.Add('.game-how { font-size:11px; color:#a0aec0; }')
[void]$L.Add('.game-warn { font-size:11px; color:#c05621; }')
[void]$L.Add('.proj-row-bar-wrap { flex-shrink:0; width:180px; background:#edf2f7; border-radius:4px; height:20px; }')
[void]$L.Add('.proj-row-bar { height:20px; border-radius:4px; display:flex; align-items:center; padding-left:8px; font-size:11px; color:white; font-weight:600; white-space:nowrap; min-width:32px; }')
[void]$L.Add('.proj-row-hours { flex-shrink:0; width:80px; text-align:right; font-weight:700; font-size:15px; color:#2d3748; }')
[void]$L.Add('.proj-row-summary-line { font-size:13px; color:#718096; margin-top:12px; }')
[void]$L.Add('.proj-dir-groups { padding:10px; }')
[void]$L.Add('.proj-dir-groups details { border:1px solid #e2e8f0; border-radius:8px; overflow:hidden; }')
[void]$L.Add('.proj-dir-groups details summary { background:#eef1f8; }')
[void]$L.Add('.proj-dir-total { padding:10px 14px; font-weight:700; background:#f7f8fc; border-top:1px solid #e2e8f0; font-size:13px; }')
[void]$L.Add('.cmp-header { display:flex; align-items:center; gap:8px; padding:0 14px 8px; }')
[void]$L.Add('.cmp-header .cmp-col { font-size:11px; font-weight:600; color:#718096; text-transform:uppercase; letter-spacing:.5px; }')
[void]$L.Add('.cmp-header .cmp-col small { font-weight:400; text-transform:none; letter-spacing:normal; }')
[void]$L.Add('.cmp-row summary { gap:8px; }')
[void]$L.Add('.cmp-col { flex:1; text-align:center; font-size:13px; }')
[void]$L.Add('.cmp-col.cmp-name { flex:1.6; text-align:left; }')
[void]$L.Add('.dept-grid { display:grid; grid-template-columns:repeat(5,1fr); gap:12px; }')
[void]$L.Add('.dept-card { background:#f7f8fc; border-radius:8px; padding:16px; text-align:center; border:1px solid #e2e8f0; }')
[void]$L.Add('.dept-card .dept-name { font-size:12px; font-weight:600; color:#718096; text-transform:uppercase; letter-spacing:.5px; margin-bottom:8px; }')
[void]$L.Add('.dept-card .dept-pct-big { font-size:24px; font-weight:700; color:#2d3748; }')
[void]$L.Add('.dept-card .dept-hours-small { font-size:12px; color:#a0aec0; margin-top:2px; }')
[void]$L.Add('details { margin-bottom:8px; }')
[void]$L.Add('details summary { cursor:pointer; padding:10px 14px; background:#f7f8fc; border-radius:8px; font-weight:600; font-size:13px; list-style:none; display:flex; align-items:center; justify-content:space-between; border:1px solid #e2e8f0; }')
[void]$L.Add('details summary::-webkit-details-marker { display:none; }')
[void]$L.Add('details summary::after { content:"\25B8"; color:#a0aec0; font-size:12px; }')
[void]$L.Add('details[open] summary::after { content:"\25BE"; }')
[void]$L.Add('details[open] summary { border-radius:8px 8px 0 0; }')
[void]$L.Add('.detail-content { border:1px solid #e2e8f0; border-top:none; border-radius:0 0 8px 8px; overflow:hidden; }')
[void]$L.Add('.detail-table { width:100%; border-collapse:collapse; }')
[void]$L.Add('.detail-table th { background:#f0f4f8; padding:8px 12px; text-align:left; font-size:11px; color:#718096; text-transform:uppercase; letter-spacing:.4px; }')
[void]$L.Add('.detail-table td { padding:8px 12px; border-bottom:1px solid #f0f2f7; font-size:13px; }')
[void]$L.Add('.detail-table tr:hover td { background:#f7f8fc; }')
[void]$L.Add('.task-link { color:#5a67d8; text-decoration:none; }')
[void]$L.Add('.task-link:hover { text-decoration:underline; }')
[void]$L.Add('.total-row td { font-weight:700; background:#f7f8fc; }')
[void]$L.Add('.artist-stat { font-size:12px; color:#718096; font-weight:400; }')
[void]$L.Add('@media(max-width:900px){ .dept-grid{ grid-template-columns:repeat(3,1fr); } }')
[void]$L.Add('@media(max-width:600px){ .dept-grid{ grid-template-columns:repeat(2,1fr); } }')
[void]$L.Add('</style>')
[void]$L.Add('</head>')
[void]$L.Add('<body><div class="container">')

# Header - data-total-minutes is re-read after writing
[void]$L.Add('<div class="header" data-total-minutes="' + $teamMinTotal + '">')
[void]$L.Add('  <h1>Motion Design &#8212; &#1054;&#1090;&#1095;&#1105;&#1090; &#1087;&#1086; &#1079;&#1072;&#1076;&#1072;&#1095;&#1072;&#1084;</h1>')
[void]$L.Add('  <div class="meta">&#1055;&#1077;&#1088;&#1080;&#1086;&#1076;: ' + $StartDisp + ' &#8212; ' + $EndDisp + ' &nbsp;|&nbsp; &#1055;&#1088;&#1086;&#1077;&#1082;&#1090;: ' + (Esc $MOTION_NAME) + ' &nbsp;|&nbsp; &#1050;&#1086;&#1084;&#1072;&#1085;&#1076;&#1072;: Motion Design &nbsp;|&nbsp; &#1048;&#1089;&#1090;&#1086;&#1095;&#1085;&#1080;&#1082;: Asana time_tracking_entries</div>')
[void]$L.Add('  <div class="stats">')
[void]$L.Add('    <div class="stat"><div class="stat-val">' + $totalHInt + '</div><div class="stat-lbl">&#1063;&#1072;&#1089;&#1086;&#1074; (' + $Label + ')</div></div>')
[void]$L.Add('    <div class="stat"><div class="stat-val">' + $totalT + '</div><div class="stat-lbl">&#1047;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084;</div></div>')
[void]$L.Add('    <div class="stat"><div class="stat-val">' + $totalP + '</div><div class="stat-lbl">&#1048;&#1075;&#1088;</div></div>')
[void]$L.Add('    <div class="stat"><div class="stat-val">' + $totalE + '</div><div class="stat-lbl">&#1057;&#1086;&#1090;&#1088;&#1091;&#1076;&#1085;&#1080;&#1082;&#1086;&#1074;</div></div>')
[void]$L.Add('  </div>')
[void]$L.Add('</div>')

# Notices
if ($state -eq 'partial') {
    [void]$L.Add('<div class="notice-y">&#9888; <strong>&#1052;&#1077;&#1089;&#1103;&#1094; &#1077;&#1097;&#1105; &#1085;&#1077; &#1079;&#1072;&#1082;&#1086;&#1085;&#1095;&#1080;&#1083;&#1089;&#1103;</strong> &#8212; &#1086;&#1090;&#1095;&#1105;&#1090; &#1085;&#1077;&#1087;&#1086;&#1083;&#1085;&#1099;&#1081;, &#1076;&#1072;&#1085;&#1085;&#1099;&#1077; &#1085;&#1072; ' + (Get-Date -Format 'dd.MM.yyyy HH:mm') + '. &#1055;&#1077;&#1088;&#1077;&#1089;&#1086;&#1073;&#1088;&#1072;&#1090;&#1100; &#1087;&#1086;&#1089;&#1083;&#1077; ' + $EndDisp + '.</div>')
}
$outsideNote = ''
if ($outsideMin.Count) {
    $outsideNote = ' &#1053;&#1077; &#1074;&#1086;&#1096;&#1083;&#1080;: ' + (Fmt ([math]::Round($outsideTotal / 60.0, 2))) + ' &#1095;, &#1079;&#1072;&#1083;&#1086;&#1075;&#1080;&#1088;&#1086;&#1074;&#1072;&#1085;&#1085;&#1099;&#1077; &#1085;&#1072; &#1079;&#1072;&#1076;&#1072;&#1095;&#1072;&#1093; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; &#1083;&#1102;&#1076;&#1100;&#1084;&#1080; &#1074;&#1085;&#1077; &#1082;&#1086;&#1084;&#1072;&#1085;&#1076;&#1099; Motion Design (' + (Esc (($outsideMin.GetEnumerator() | Sort-Object { -$_.Value } | ForEach-Object { $_.Key }) -join ', ')) + ').'
}
[void]$L.Add('<div class="notice-g">&#9989; <strong>&#1044;&#1072;&#1085;&#1085;&#1099;&#1077; &#1086;&#1090;&#1092;&#1080;&#1083;&#1100;&#1090;&#1088;&#1086;&#1074;&#1072;&#1085;&#1099; &#1095;&#1077;&#1088;&#1077;&#1079; Asana time_tracking_entries API.</strong> &#1060;&#1080;&#1083;&#1100;&#1090;&#1088; &#1087;&#1086; <em>entered_on</em>: ' + $StartDisp + ' &#8212; ' + $EndDisp + '. &#1047;&#1072;&#1076;&#1072;&#1095;&#1080; &#1080; &#1087;&#1086;&#1076;&#1079;&#1072;&#1076;&#1072;&#1095;&#1080; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; ' + (Esc $MOTION_NAME) + '; &#1091;&#1095;&#1090;&#1077;&#1085;&#1099; &#1079;&#1072;&#1087;&#1080;&#1089;&#1080; &#1074;&#1088;&#1077;&#1084;&#1077;&#1085;&#1080; &#1091;&#1095;&#1072;&#1089;&#1090;&#1085;&#1080;&#1082;&#1086;&#1074; &#1082;&#1086;&#1084;&#1072;&#1085;&#1076;&#1099; Motion Design (' + $teamByGid.Count + ' &#1095;&#1077;&#1083;. &#1085;&#1072; &#1084;&#1086;&#1084;&#1077;&#1085;&#1090; &#1089;&#1073;&#1086;&#1088;&#1082;&#1080;). &#1048;&#1075;&#1088;&#1072; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080; &#8212; &#1087;&#1086; &#1087;&#1086;&#1083;&#1102; Bundle ID (motion design); &#1087;&#1091;&#1089;&#1090;&#1086;&#1077; &#8212; &#1087;&#1086; &#1073;&#1072;&#1085;&#1076;&#1083;&#1091; &#1088;&#1086;&#1076;&#1080;&#1090;&#1077;&#1083;&#1100;&#1089;&#1082;&#1086;&#1081; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080;, &#1079;&#1072;&#1090;&#1077;&#1084; &#1087;&#1086; &#1080;&#1075;&#1088;&#1086;&#1074;&#1086;&#1084;&#1091; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1091; Asana, &#1074; &#1082;&#1086;&#1090;&#1086;&#1088;&#1099;&#1081; &#1076;&#1086;&#1073;&#1072;&#1074;&#1083;&#1077;&#1085;&#1072; &#1079;&#1072;&#1076;&#1072;&#1095;&#1072;, &#1079;&#1072;&#1090;&#1077;&#1084; &#1087;&#1086; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1102; &#1080;&#1075;&#1088;&#1099; &#1074; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1080; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080;. &#1053;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1077; &#1080;&#1075;&#1088;&#1099; &#8212; &#1080;&#1079; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; Asana &#1089; &#1101;&#1090;&#1080;&#1084; &#1073;&#1072;&#1085;&#1076;&#1083;&#1086;&#1084;, &#1091; &#1080;&#1075;&#1088;&#1099; &#1073;&#1077;&#1079; &#1089;&#1074;&#1086;&#1077;&#1075;&#1086; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; &#8212; &#1080;&#1079; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1081; &#1077;&#1105; &#1079;&#1072;&#1076;&#1072;&#1095;.' + $outsideNote + '</div>')
# Data to fix in Asana (the person running the report fixes it there, the report never guesses)
$issues = New-Object System.Collections.Generic.List[string]
if ($noGame.Count)   { $issues.Add('&#1080;&#1075;&#1088;&#1072; &#1085;&#1077; &#1086;&#1087;&#1088;&#1077;&#1076;&#1077;&#1083;&#1077;&#1085;&#1072; (&#1079;&#1072;&#1076;&#1072;&#1095;: ' + $noGame.Count + ', ' + (Fmt (HoursOf $noGame)) + ' &#1095;) &#8212; &#1091; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080; &#1080; &#1077;&#1105; &#1088;&#1086;&#1076;&#1080;&#1090;&#1077;&#1083;&#1077;&#1081; &#1087;&#1091;&#1089;&#1090;&#1086;&#1077; &#1087;&#1086;&#1083;&#1077; Bundle ID, &#1080;&#1075;&#1088;&#1086;&#1074;&#1086;&#1075;&#1086; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; &#1080; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1103; &#1080;&#1075;&#1088;&#1099; &#1085;&#1077;&#1090; (' + (($noGame | ForEach-Object { Esc $_.Value.name }) -join '; ') + ')') }
if ($conflict.Count) { $issues.Add('&#1074; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1080; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080; &#1076;&#1088;&#1091;&#1075;&#1072;&#1103; &#1080;&#1075;&#1088;&#1072;, &#1095;&#1077;&#1084; &#1074; Bundle ID (&#1095;&#1072;&#1089;&#1099; &#1087;&#1086; Bundle ID): ' + (($conflict | ForEach-Object { (Esc $_.Value.name) + ' &#8594; ' + (Esc $_.Value.game) }) -join '; ')) }
if ($nearList.Count) { $issues.Add('Bundle ID &#1085;&#1077; &#1089;&#1086;&#1074;&#1087;&#1072;&#1076;&#1072;&#1077;&#1090; &#1085;&#1080; &#1089; &#1086;&#1076;&#1085;&#1080;&#1084; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1086;&#1084;, &#1085;&#1086; &#1087;&#1086;&#1093;&#1086;&#1078; &#1085;&#1072; &#1073;&#1072;&#1085;&#1076;&#1083; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072;: ' + (($nearList | ForEach-Object { (Esc $_.Bundle) + ' &#8594; ' + (Esc $_.Near) }) -join '; ')) }
if ($sameName.Count) { $issues.Add('&#1076;&#1074;&#1077; &#1080;&#1075;&#1088;&#1099; (&#1088;&#1072;&#1079;&#1085;&#1099;&#1077; &#1073;&#1072;&#1085;&#1076;&#1083;&#1099;) &#1089; &#1086;&#1076;&#1085;&#1080;&#1084; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1077;&#1084;: ' + (($sameName | ForEach-Object { Esc $_ }) -join ', ')) }
if ($issues.Count) {
    [void]$L.Add('<div class="notice-y"><strong>&#1055;&#1088;&#1086;&#1074;&#1077;&#1088;&#1080;&#1090;&#1100; &#1074; Asana:</strong><ul style="margin:6px 0 0 18px;">' + (($issues | ForEach-Object { '<li>' + $_ + '</li>' }) -join '') + '</ul></div>')
}

# Section plates
[void]$L.Add('<div class="card">')
[void]$L.Add('  <div class="section-title" id="sections"><a href="#sections">&#1056;&#1072;&#1079;&#1073;&#1080;&#1074;&#1082;&#1072; &#1087;&#1086; &#1089;&#1077;&#1082;&#1094;&#1080;&#1103;&#1084; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072;</a></div>')
[void]$L.Add('  <div class="dept-grid">')
foreach ($card in $secCards) {
    $dpct = [math]::Round($card.Hours / $totalH * 100, 1)
    [void]$L.Add('    <div class="dept-card"><div class="dept-name">' + (Esc (Section-Label $card.Name)) + '</div><div class="dept-pct-big">' + $dpct + '%</div><div class="dept-hours-small">' + (Fmt $card.Hours) + ' &#1095; &#1086;&#1090; &#1086;&#1073;&#1097;&#1077;&#1075;&#1086;</div></div>')
}
[void]$L.Add('  </div>')
[void]$L.Add('</div>')

# Projects (games) - expandable, second level = sections, third = tasks
[void]$L.Add('<div class="card">')
[void]$L.Add('  <div class="section-title" id="summary"><a href="#summary">&#1057;&#1074;&#1086;&#1076;&#1085;&#1072;&#1103; &#1090;&#1072;&#1073;&#1083;&#1080;&#1094;&#1072; &#1087;&#1086; &#1080;&#1075;&#1088;&#1072;&#1084;</a></div>')
$ri = 0; $ci = 0; $sumT = 0; $sumH = 0.0
foreach ($kv in $sortedProj) {
    $ri++
    $ph = $kv.Value.hours; $ptasks = $kv.Value.tasks.Count
    $sumT += $ptasks; $sumH += $ph
    $ppct = [math]::Round($ph / $totalH * 100, 1)
    $barW = [math]::Round($ph / $maxH * 100)
    $col  = if ($kv.Key) { $barColors[$ci % $barColors.Count] } else { '#a0aec0' }; $ci++
    $rankBadge = if (-not $kv.Key) { '&#8212;' } else { switch ($ri) { 1 { '<span class="badge rank-1">1</span>' } 2 { '<span class="badge rank-2">2</span>' } 3 { '<span class="badge rank-3">3</span>' } default { "$ri" } } }
    $pills = (@($kv.Value.sections.Keys) | Sort-Object { $ix = [array]::IndexOf($sectionOrder, $_); if ($ix -lt 0) { 99 } else { $ix } } | ForEach-Object { Section-Pill $_ }) -join ' '
    # under the name: the bundle; a game without its own Asana project (partner game) says so on hover
    $bundleTag = if ($kv.Key) { '<span class="bundle-tag"' + $(if (-not $kv.Value.hasProject) { ' title="&#1089;&#1074;&#1086;&#1077;&#1075;&#1086; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; &#1074; Asana &#1085;&#1077;&#1090;"' } else { '' }) + '>' + (Esc $kv.Value.bundle) + '</span>' } else { '' }
    [void]$L.Add('  <details class="proj-row">')
    [void]$L.Add('    <summary>')
    [void]$L.Add('      <span class="proj-row-rank">' + $rankBadge + '</span>')
    [void]$L.Add('      <span class="proj-row-name"><span class="game-name"><strong>' + $kv.Value.nameHtml + '</strong>' + $bundleTag + '</span><span class="art-types">' + $pills + '</span></span>')
    [void]$L.Add('      <span class="proj-row-tasks">' + $ptasks + ' &#1079;&#1072;&#1076;.</span>')
    [void]$L.Add('      <span class="proj-row-bar-wrap"><span class="proj-row-bar" style="display:flex;width:' + $barW + '%;background:' + $col + ';">' + $ppct + '%</span></span>')
    [void]$L.Add('      <span class="proj-row-hours">' + (Fmt $ph) + ' &#1095;</span>')
    [void]$L.Add('    </summary>')
    [void]$L.Add('    <div class="detail-content">')
    $groups = @{}
    foreach ($tk in $kv.Value.tasks) {
        if (-not $groups.ContainsKey($tk.section)) { $groups[$tk.section] = @{ tasks = [System.Collections.Generic.List[object]]::new(); hours = 0.0 } }
        $groups[$tk.section].tasks.Add($tk); $groups[$tk.section].hours += $tk.hours
    }
    [void]$L.Add('      <div class="proj-dir-groups">')
    foreach ($g in ($groups.GetEnumerator() | Sort-Object { $_.Value.hours } -Descending)) {
        $gh = $g.Value.hours
        $gpct = if ($ph -gt 0) { [math]::Round($gh / $ph * 100, 1) } else { 0 }
        [void]$L.Add('        <details>')
        [void]$L.Add('          <summary>' + (Section-Pill $g.Key) + '&nbsp;&nbsp;<span class="artist-stat">' + (Fmt $gh) + ' &#1095; &mdash; ' + $gpct + '% &#1086;&#1090; &#1080;&#1075;&#1088;&#1099; &mdash; ' + $g.Value.tasks.Count + ' &#1079;&#1072;&#1076;&#1072;&#1095;</span></summary>')
        [void]$L.Add('          <div class="detail-content"><table class="detail-table">')
        [void]$L.Add('            <thead><tr><th>&#1047;&#1072;&#1076;&#1072;&#1095;&#1072;</th><th>&#1050;&#1090;&#1086; &#1083;&#1086;&#1075;&#1080;&#1088;&#1086;&#1074;&#1072;&#1083;</th><th>&#1063;&#1072;&#1089;&#1086;&#1074;</th></tr></thead>')
        [void]$L.Add('            <tbody>')
        foreach ($tk in ($g.Value.tasks | Sort-Object { $_.hours } -Descending)) {
            $tName = if ($tk.isSub) { '&#8618; ' + (Esc $tk.name) } else { Esc $tk.name }
            # how the game was found, when not by the task's own Bundle ID; a title naming another game is flagged
            $how = switch ($tk.source) {
                'parent_bundle' { '&#1073;&#1072;&#1085;&#1076;&#1083; &#1088;&#1086;&#1076;&#1080;&#1090;&#1077;&#1083;&#1100;&#1089;&#1082;&#1086;&#1081; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080;' }
                'project'       { '&#1087;&#1086; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1091; Asana' }
                'title'         { '&#1087;&#1086; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1102; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080;' }
                default         { '' } }
            $mark = ''
            if ($how) { $mark += ' <span class="game-how">(' + $how + ')</span>' }
            if ($tk.conflict) { $mark += ' <span class="game-warn">&#9888; &#1074; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1080; &#1076;&#1088;&#1091;&#1075;&#1072;&#1103; &#1080;&#1075;&#1088;&#1072;: ' + (Esc $tk.conflict) + '</span>' }
            [void]$L.Add('              <tr><td><a class="task-link" href="' + (Esc $tk.url) + '" target="_blank">' + $tName + '</a>' + $mark + '</td><td>' + (Esc $tk.who) + '</td><td class="hours">' + (Fmt $tk.hours) + '</td></tr>')
        }
        [void]$L.Add('            <tr class="total-row"><td colspan="2">&#1048;&#1090;&#1086;&#1075;&#1086;: ' + (Section-Pill $g.Key) + '</td><td>' + (Fmt $gh) + '</td></tr>')
        [void]$L.Add('            </tbody></table></div>')
        [void]$L.Add('        </details>')
    }
    [void]$L.Add('      </div>')
    [void]$L.Add('      <div class="proj-dir-total">&#1048;&#1090;&#1086;&#1075;&#1086;: ' + $kv.Value.nameHtml + ' &mdash; ' + (Fmt $ph) + ' &#1095;</div>')
    [void]$L.Add('    </div>')
    [void]$L.Add('  </details>')
}
[void]$L.Add('  <div class="proj-row-summary-line">&#1048;&#1058;&#1054;&#1043;&#1054;: ' + $totalP + ' &#1080;&#1075;&#1088;' + $(if ($byProject.ContainsKey('')) { ' + &#1080;&#1075;&#1088;&#1072; &#1085;&#1077; &#1086;&#1087;&#1088;&#1077;&#1076;&#1077;&#1083;&#1077;&#1085;&#1072;' } else { '' }) + ' &mdash; ' + $sumT + ' &#1079;&#1072;&#1076;&#1072;&#1095; &mdash; ' + (Fmt $sumH) + ' &#1095; &mdash; 100%. &#8618; &mdash; &#1087;&#1086;&#1076;&#1079;&#1072;&#1076;&#1072;&#1095;&#1072;. &#1055;&#1086;&#1076; &#1085;&#1072;&#1079;&#1074;&#1072;&#1085;&#1080;&#1077;&#1084; &#1080;&#1075;&#1088;&#1099; &#8212; &#1073;&#1072;&#1085;&#1076;&#1083; &#1080;&#1079; &#1087;&#1086;&#1083;&#1103; Bundle ID.</div>')
[void]$L.Add('</div>')

# People
[void]$L.Add('<div class="card">')
[void]$L.Add('  <div class="section-title" id="employees"><a href="#employees">&#1056;&#1072;&#1089;&#1087;&#1088;&#1077;&#1076;&#1077;&#1083;&#1077;&#1085;&#1080;&#1077; &#1088;&#1072;&#1073;&#1086;&#1090; &#1087;&#1086; &#1089;&#1086;&#1090;&#1088;&#1091;&#1076;&#1085;&#1080;&#1082;&#1072;&#1084;</a></div>')
[void]$L.Add('  <div style="font-size:12px;color:#718096;margin-bottom:12px;">&#1048;&#1089;&#1090;&#1086;&#1095;&#1085;&#1080;&#1082; &#1089;&#1087;&#1080;&#1089;&#1082;&#1072; &#1089;&#1086;&#1090;&#1088;&#1091;&#1076;&#1085;&#1080;&#1082;&#1086;&#1074; &#8212; &#1082;&#1086;&#1084;&#1072;&#1085;&#1076;&#1072; Motion Design. &#1059; &#1082;&#1072;&#1078;&#1076;&#1086;&#1075;&#1086; &#8212; &#1079;&#1072;&#1076;&#1072;&#1095;&#1080;, &#1075;&#1076;&#1077; &#1086;&#1085; &#1089;&#1072;&#1084; &#1083;&#1086;&#1075;&#1080;&#1088;&#1086;&#1074;&#1072;&#1083; &#1074;&#1088;&#1077;&#1084;&#1103; &#1074; &#1087;&#1077;&#1088;&#1080;&#1086;&#1076;&#1077;, &#1089; &#1077;&#1075;&#1086; &#1076;&#1086;&#1083;&#1077;&#1081; &#1095;&#1072;&#1089;&#1086;&#1074;.</div>')
foreach ($kv in $sortedPeople) {
    $ah = $kv.Value.hours
    $apct = if ($totalH -gt 0) { [math]::Round($ah / $totalH * 100, 1) } else { 0 }
    [void]$L.Add('  <details>')
    [void]$L.Add('    <summary>' + (Esc $kv.Key) + '&nbsp;&nbsp;<span class="artist-stat">' + (Fmt $ah) + ' &#1095; &mdash; ' + $apct + '% &mdash; ' + $kv.Value.tasks.Count + ' &#1079;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084;</span></summary>')
    [void]$L.Add('    <div class="detail-content"><table class="detail-table">')
    [void]$L.Add('      <thead><tr><th>&#1047;&#1072;&#1076;&#1072;&#1095;&#1072;</th><th>&#1057;&#1077;&#1082;&#1094;&#1080;&#1103;</th><th>&#1048;&#1075;&#1088;&#1072;</th><th>&#1063;&#1072;&#1089;&#1086;&#1074;</th><th>%</th></tr></thead>')
    [void]$L.Add('      <tbody>')
    foreach ($tk in ($kv.Value.tasks | Sort-Object { $_.hours } -Descending)) {
        $tName = if ($tk.isSub) { '&#8618; ' + (Esc $tk.name) } else { Esc $tk.name }
        $tpct = [math]::Round($tk.hours / $ah * 100, 1)
        [void]$L.Add('        <tr><td><a class="task-link" href="' + (Esc $tk.url) + '" target="_blank">' + $tName + '</a></td><td>' + (Section-Pill $tk.section) + '</td><td>' + $tk.projHtml + '</td><td class="hours">' + (Fmt $tk.hours) + '</td><td class="pct">' + $tpct + '%</td></tr>')
    }
    [void]$L.Add('        <tr class="total-row"><td colspan="3">&#1048;&#1090;&#1086;&#1075;&#1086;: ' + (Esc $kv.Key) + '</td><td>' + (Fmt $ah) + '</td><td>100%</td></tr>')
    [void]$L.Add('      </tbody></table></div>')
    [void]$L.Add('  </details>')
}
$inactive = @($teamByGid.Values | Where-Object { -not $byPerson.ContainsKey($_) } | Sort-Object)
if ($inactive.Count -gt 0) {
    [void]$L.Add('  <div style="margin-top:14px;font-size:12px;color:#718096;">&#1041;&#1077;&#1079; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1072; &#1074; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1077; &#1079;&#1072; &#1087;&#1077;&#1088;&#1080;&#1086;&#1076;:</div>')
    [void]$L.Add('  <div style="display:flex;flex-wrap:wrap;gap:4px;margin-top:6px;">')
    foreach ($nm in $inactive) { [void]$L.Add('    <span style="background:#edf2f7;color:#718096;padding:2px 10px;border-radius:10px;font-size:12px;">' + (Esc $nm) + '</span>') }
    [void]$L.Add('  </div>')
}
[void]$L.Add('</div>')

# History: every built month up to this one (motion_time_data_*.json), same row definition
$ruMonths = @('&#1071;&#1085;&#1074;&#1072;&#1088;&#1100;','&#1060;&#1077;&#1074;&#1088;&#1072;&#1083;&#1100;','&#1052;&#1072;&#1088;&#1090;','&#1040;&#1087;&#1088;&#1077;&#1083;&#1100;','&#1052;&#1072;&#1081;','&#1048;&#1102;&#1085;&#1100;','&#1048;&#1102;&#1083;&#1100;','&#1040;&#1074;&#1075;&#1091;&#1089;&#1090;','&#1057;&#1077;&#1085;&#1090;&#1103;&#1073;&#1088;&#1100;','&#1054;&#1082;&#1090;&#1103;&#1073;&#1088;&#1100;','&#1053;&#1086;&#1103;&#1073;&#1088;&#1100;','&#1044;&#1077;&#1082;&#1072;&#1073;&#1088;&#1100;')
$monthlyHistory = [System.Collections.Generic.List[object]]::new()
foreach ($f in @(Get-ChildItem -LiteralPath $BASE -Filter 'motion_time_data_*.json' | Sort-Object Name)) {
    $mk = $f.BaseName -replace '^motion_time_data_', ''
    if ($mk -notmatch '^\d{4}-\d{2}$' -or $mk -gt $periodKey) { continue }
    if ($mk -eq $periodKey) { $mRows = $rows } else { $mRows = Get-MotionRows (Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json) $excludedNames }
    $byA = @{}
    foreach ($r in $mRows) { foreach ($p in @($r.people.Keys)) { $byA[$p] = [int]$byA[$p] + 1 } }
    $md = [datetime]::ParseExact("$mk-01", 'yyyy-MM-dd', $null)
    $monthlyHistory.Add(@{ Key = $mk; Label = $ruMonths[$md.Month - 1]; Total = @($mRows).Count; ByPerson = $byA; Rows = $mRows })
}

# Comparison with the previous month (only if that month was built)
$prevKey = ([datetime]::ParseExact($Start, 'yyyy-MM-dd', $null)).AddMonths(-1).ToString('yyyy-MM')
$prevMonth = @($monthlyHistory | Where-Object { $_.Key -eq $prevKey }) | Select-Object -First 1
if ($prevMonth) {
    $mnEn = @('January','February','March','April','May','June','July','August','September','October','November','December')
    $pd = [datetime]::ParseExact("$prevKey-01", 'yyyy-MM-dd', $null)
    $prevLbl = "$($mnEn[$pd.Month - 1]) $($pd.Year)"
    function PersonStats($mRows) {
        $s = @{}
        foreach ($r in $mRows) { foreach ($p in @($r.people.Keys)) {
            if (-not $s.ContainsKey($p)) { $s[$p] = @{ tasks = 0; hours = 0.0 } }
            $s[$p].tasks++; $s[$p].hours += [double]$r.people[$p]
        } }
        $s
    }
    function DSN([double]$v) { if ($v -ge 0) { '+' } else { '' } }
    function DCol([double]$v, [bool]$inv = $false) { $pos = if ($inv) { $v -le 0 } else { $v -ge 0 }; if ($pos) { '#38a169' } else { '#e53e3e' } }
    $prevPP = PersonStats $prevMonth.Rows
    $currPP = PersonStats $rows
    $joined = @($currPP.Keys | Where-Object { -not $prevPP.ContainsKey($_) } | Sort-Object)
    $left   = @($prevPP.Keys | Where-Object { -not $currPP.ContainsKey($_) } | Sort-Object)
    [void]$L.Add('<div class="card">')
    [void]$L.Add('  <div class="section-title" id="comparison"><a href="#comparison">&#1057;&#1088;&#1072;&#1074;&#1085;&#1077;&#1085;&#1080;&#1077; &#1089; ' + (Esc $prevLbl) + '</a></div>')
    if ($joined.Count -gt 0 -or $left.Count -gt 0) {
        [void]$L.Add('  <div style="display:flex;gap:16px;margin-bottom:20px;flex-wrap:wrap;">')
        if ($joined.Count -gt 0) {
            [void]$L.Add('    <div style="flex:1;min-width:220px;"><div style="font-size:12px;font-weight:600;color:#276749;margin-bottom:6px;">+ &#1042;&#1087;&#1077;&#1088;&#1074;&#1099;&#1077; &#1074; ' + (Esc $Label) + ':</div><div style="display:flex;flex-wrap:wrap;gap:4px;">')
            foreach ($nm in $joined) { [void]$L.Add('      <span style="background:#c6f6d5;color:#276749;padding:2px 10px;border-radius:10px;font-size:12px;">' + (Esc $nm) + '</span>') }
            [void]$L.Add('    </div></div>')
        }
        if ($left.Count -gt 0) {
            [void]$L.Add('    <div style="flex:1;min-width:220px;"><div style="font-size:12px;font-weight:600;color:#c53030;margin-bottom:6px;">&#8722; &#1053;&#1077; &#1072;&#1082;&#1090;&#1080;&#1074;&#1085;&#1099; &#1074; ' + (Esc $Label) + ':</div><div style="display:flex;flex-wrap:wrap;gap:4px;">')
            foreach ($nm in $left) { [void]$L.Add('      <span style="background:#fed7d7;color:#c53030;padding:2px 10px;border-radius:10px;font-size:12px;">' + (Esc $nm) + '</span>') }
            [void]$L.Add('    </div></div>')
        }
        [void]$L.Add('  </div>')
    }
    [void]$L.Add('  <div class="cmp-header">')
    [void]$L.Add('    <span class="cmp-col cmp-name">&#1057;&#1086;&#1090;&#1088;&#1091;&#1076;&#1085;&#1080;&#1082;</span>')
    [void]$L.Add('    <span class="cmp-col">' + (Esc $prevLbl) + '<br><small>&#1095; / &#1079;&#1072;&#1076;.</small></span>')
    [void]$L.Add('    <span class="cmp-col">' + (Esc $Label) + '<br><small>&#1095; / &#1079;&#1072;&#1076;.</small></span>')
    [void]$L.Add('    <span class="cmp-col">&#916; &#1063;&#1072;&#1089;&#1086;&#1074;</span>')
    [void]$L.Add('    <span class="cmp-col">&#916; &#1047;&#1072;&#1076;&#1072;&#1095;</span>')
    [void]$L.Add('    <span class="cmp-col">&#1063;&#1072;&#1089;/&#1079;&#1072;&#1076;. (&#1101;&#1092;&#1092;.)</span>')
    [void]$L.Add('  </div>')
    $allP = @{}; foreach ($n in $currPP.Keys) { $allP[$n] = 1 }; foreach ($n in $prevPP.Keys) { $allP[$n] = 1 }
    foreach ($nm in ($allP.Keys | Sort-Object { if ($currPP[$_]) { -$currPP[$_].hours } else { 9999 } })) {
        $cH = if ($currPP[$nm]) { $currPP[$nm].hours } else { 0.0 }; $cT = if ($currPP[$nm]) { $currPP[$nm].tasks } else { 0 }
        $pH = if ($prevPP[$nm]) { $prevPP[$nm].hours } else { 0.0 }; $pT = if ($prevPP[$nm]) { $prevPP[$nm].tasks } else { 0 }
        $cEff = if ($cT -gt 0) { [math]::Round($cH / $cT, 1) } else { 0.0 }
        $pEff = if ($pT -gt 0) { [math]::Round($pH / $pT, 1) } else { 0.0 }
        $dEff = if ($cEff -gt 0 -and $pEff -gt 0) { [math]::Round($cEff - $pEff, 1) } else { 0.0 }
        $dH = $cH - $pH; $dHp = if ($pH -gt 0) { [math]::Round($dH / $pH * 100, 1) } else { 0 }
        $dT = $cT - $pT; $dTp = if ($pT -gt 0) { [math]::Round($dT / $pT * 100, 1) } else { 0 }
        $prevC = if ($pT -gt 0) { (Fmt $pH) + ' / ' + $pT } else { '&mdash;' }
        $currC = if ($cT -gt 0) { (Fmt $cH) + ' / ' + $cT } else { '&mdash;' }
        $effC = if ($pEff -gt 0 -and $cEff -gt 0) { [string]$pEff + ' &#8594; <strong style="color:' + (DCol $dEff $true) + '">' + [string]$cEff + '</strong> <small style="color:#a0aec0">(' + (DSN $dEff) + [string]$dEff + ')</small>' } elseif ($cEff -gt 0) { '&#8594; ' + [string]$cEff } else { '&mdash;' }
        $dHh = if ($pH -gt 0) { '<span style="color:' + (DCol $dH) + ';font-weight:600">' + (DSN $dH) + (Fmt $dH) + '</span><br><small style="color:#a0aec0">' + (DSN $dH) + $dHp + '%</small>' } else { '<small style="color:#a0aec0">&#1085;&#1086;&#1074;&#1099;&#1081;</small>' }
        $dTh = if ($pT -gt 0) { '<span style="color:' + (DCol $dT) + ';font-weight:600">' + (DSN $dT) + $dT + '</span><br><small style="color:#a0aec0">' + (DSN $dT) + $dTp + '%</small>' } else { '<small style="color:#a0aec0">&#1085;&#1086;&#1074;&#1099;&#1081;</small>' }
        $empPoints = @($monthlyHistory | ForEach-Object { @{ Label = $_.Label; Value = $(if ($_.ByPerson.ContainsKey($nm)) { $_.ByPerson[$nm] } else { 0 }) } })
        [void]$L.Add('  <details class="cmp-row">')
        [void]$L.Add('    <summary><span class="cmp-col cmp-name"><strong>' + (Esc $nm) + '</strong></span><span class="cmp-col" style="color:#718096;">' + $prevC + '</span><span class="cmp-col" style="font-weight:700;">' + $currC + '</span><span class="cmp-col">' + $dHh + '</span><span class="cmp-col">' + $dTh + '</span><span class="cmp-col" style="font-size:13px;">' + $effC + '</span></summary>')
        [void]$L.Add('    <div class="detail-content" style="padding:14px;"><div style="font-size:12px;color:#718096;margin-bottom:6px;">&#1047;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084; &#1087;&#1086; &#1084;&#1077;&#1089;&#1103;&#1094;&#1072;&#1084; &mdash; ' + (Esc $nm) + '</div>' + (Build-TrendSvg $empPoints) + '</div>')
        [void]$L.Add('  </details>')
    }
    [void]$L.Add('</div>')
}

# Trend (from the second built month on)
if ($monthlyHistory.Count -ge 2) {
    $trendPoints = @($monthlyHistory | ForEach-Object { @{ Label = $_.Label; Value = $_.Total } })
    [void]$L.Add('<div class="card">')
    [void]$L.Add('  <div class="section-title" id="trend"><a href="#trend">&#1044;&#1080;&#1085;&#1072;&#1084;&#1080;&#1082;&#1072; &#1087;&#1086; &#1084;&#1077;&#1089;&#1103;&#1094;&#1072;&#1084; &#8212; &#1079;&#1072;&#1076;&#1072;&#1095; &#1089; &#1090;&#1088;&#1077;&#1082;&#1080;&#1085;&#1075;&#1086;&#1084;</a></div>')
    [void]$L.Add('  ' + (Build-TrendSvg $trendPoints))
    [void]$L.Add('  <div style="color:#a0aec0;font-size:12px;margin-top:8px;">&#1052;&#1077;&#1090;&#1088;&#1080;&#1082;&#1072; &#8212; &#1090;&#1072; &#1078;&#1077;, &#1095;&#1090;&#1086; &#1074; &#1096;&#1072;&#1087;&#1082;&#1077; &#1082;&#1072;&#1078;&#1076;&#1086;&#1075;&#1086; &#1084;&#1077;&#1089;&#1103;&#1095;&#1085;&#1086;&#1075;&#1086; &#1086;&#1090;&#1095;&#1105;&#1090;&#1072;: &#1079;&#1072;&#1076;&#1072;&#1095;&#1080; &#1087;&#1088;&#1086;&#1077;&#1082;&#1090;&#1072; &#1089; &#1074;&#1088;&#1077;&#1084;&#1077;&#1085;&#1077;&#1084;, &#1079;&#1072;&#1083;&#1086;&#1075;&#1080;&#1088;&#1086;&#1074;&#1072;&#1085;&#1085;&#1099;&#1084; &#1082;&#1086;&#1084;&#1072;&#1085;&#1076;&#1086;&#1081; Motion Design &#1074; &#1101;&#1090;&#1086;&#1084; &#1084;&#1077;&#1089;&#1103;&#1094;&#1077;.</div>')
    [void]$L.Add('</div>')
}

$genDate = Get-Date -Format 'dd.MM.yyyy HH:mm'
[void]$L.Add('<div style="text-align:center;color:#a0aec0;font-size:12px;padding:24px 0">&#1057;&#1075;&#1077;&#1085;&#1077;&#1088;&#1080;&#1088;&#1086;&#1074;&#1072;&#1085;&#1086;: ' + $genDate + ' &nbsp;|&nbsp; Asana time_tracking_entries &nbsp;|&nbsp; ' + $StartDisp + ' &#8212; ' + $EndDisp + '</div>')
[void]$L.Add('</div></body></html>')

$utf8 = New-Object System.Text.UTF8Encoding $false
# Written to a .tmp first and re-read there; only a page that passes replaces the report (a failed check
# leaves the previous Motion_report_<month>.html as it was)
$tmpFile = "$htmlFile.tmp"
[System.IO.File]::WriteAllLines($tmpFile, $L, $utf8)
$html = [System.IO.File]::ReadAllText($tmpFile, $utf8)
# it must carry this run's total and end with </html> (a cut file or a stale page fails)
if ($html -notmatch ('data-total-minutes="' + $teamMinTotal + '"') -or $html.TrimEnd() -notmatch '</html>$') {
    throw "REREAD MISMATCH in $tmpFile - the written page does not carry this run's total ($teamMinTotal min); report not replaced"
}
$leaked = @(Find-MotionExcludedInPage $html $excludedNames)
if ($leaked.Count) { throw "EXCLUDED NAME ON THE PAGE $tmpFile - $($leaked -join ', ') must not appear (motion_rules.ps1 `$MOTION_EXCLUDED_GIDS); report not replaced" }
Move-Item -LiteralPath $tmpFile -Destination $htmlFile -Force
Write-Host "=== DONE ==="
Write-Host "HTML: $htmlFile  ($($L.Count) lines, re-read OK)"
Write-Host "Stats: $totalHInt h / $totalT tasks / $totalP games$(if ($byProject.ContainsKey('')) { ' + no game ' + [math]::Round($byProject[''].hours, 1) + ' h' }) / $totalE people; sections: $(($secCards | ForEach-Object { "$(if ($_.Name) { $_.Name } else { '(no section)' }) $([math]::Round($_.Hours, 1)) h" }) -join ', ')"
