# motion_rules.ps1 - the rules of /weekly_Motion_report, next to the decision points. Dot-sourced by
# run_motion_report.ps1; checked by test_motion_rules.ps1 on real Asana data (fixtures\motion\).
# ASCII only: Windows PowerShell 5.1 reads a BOM-less .ps1 as ANSI.

# Month argument "mm.yyyy" -> the period. The month is parsed here, never computed in chat.
#   blocks: "2026-11", "13.2026", "11.26", "1.2026", "00.2026", "11/2026", ""
#   passes: "11.2026" -> 2026-11-01..2026-11-30 ; "02.2028" -> 2028-02-01..2028-02-29 ; "12.2026" -> ..2026-12-31
function ConvertFrom-MotionMonth([string]$Month) {
    if ($Month -notmatch '^(0[1-9]|1[0-2])\.(20\d\d)$') {
        throw "Month must be mm.yyyy, e.g. 11.2026 - got '$Month'"
    }
    $m = [int]$Matches[1]; $y = [int]$Matches[2]
    $first = [datetime]::new($y, $m, 1)
    $last  = $first.AddMonths(1).AddDays(-1)
    $names = @('January','February','March','April','May','June','July','August','September','October','November','December')
    [ordered]@{
        Start     = $first.ToString('yyyy-MM-dd')
        End       = $last.ToString('yyyy-MM-dd')
        Key       = $first.ToString('yyyy-MM')
        Label     = "$($names[$m - 1]) $y"
        StartDisp = $first.ToString('dd.MM.yyyy')
        EndDisp   = $last.ToString('dd.MM.yyyy')
    }
}

# Is the month over? A report for a month that has not started is refused; a month still running is
# built but flagged as partial (the file name alone would make it look final).
#   'future'   blocks: 01.2027 on 07.12.2026
#   'partial'  passes with a warning: 12.2026 on 07.12.2026 ; 11.2026 on 30.11.2026 (last day not over)
#   'complete' passes: 11.2026 on 07.12.2026 ; 11.2026 on 01.12.2026
function Get-MotionMonthState($Period, [datetime]$Today) {
    $t = $Today.ToString('yyyy-MM-dd')
    if ($Period.Start -gt $t) { return 'future' }
    if ($Period.End -ge $t)   { return 'partial' }
    'complete'
}

# Members of the Motion Design team who are NOT shown in the report anywhere - hours, people, "no tracking"
# chips, the "left out" note (decision 07.12.2026: in the team, not part of the report). By user gid: a
# renamed account stays excluded. Change this list only on the word of whoever runs the skill.
# Gids only: the repository is public, names of people are never written in it. The run takes the names
# from Asana (ConvertTo-MotionExcluded below), the test - from its local fixtures.
$MOTION_EXCLUDED_GIDS = @('1213517570729405', '1213650858913580', '1213655601483336')

# Excluded gids -> ordered gid = name, from a live name source (the team read, /users/<gid>). The names
# are needed to re-read the written page for them (Find-MotionExcludedInPage).
#   blocks: an excluded gid with no name in the source -> throws (the page check would be blind to it)
#   passes: the three gids of 07.12.2026 with names from the team read
function ConvertTo-MotionExcluded([string[]]$Gids, [hashtable]$NameByGid) {
    $out = [ordered]@{}
    foreach ($g in $Gids) {
        $n = [string]$NameByGid[$g]
        if (-not $n) { throw "Excluded user $g has no name in Asana - check `$MOTION_EXCLUDED_GIDS in motion_rules.ps1" }
        $out[$g] = $n
    }
    $out
}

# Live team read -> who counts. Problem class: a live team read brings in members who are not the report's
# subject, and a hand-kept exclusion list drifts from the team without anyone noticing.
#   Team     = live members minus the excluded (these are counted and listed)
#   Excluded = excluded gids present in the team (dropped silently from the page, one console line)
#   Missing  = excluded gids no longer in the team -> the run prints a WARNING (list to review)
#   blocks: any of the three excluded gids in Team
#   passes: the other 15 members of 07.12.2026 in Team ; an excluded gid that left the team -> Missing, not an error
function Resolve-MotionTeam([hashtable]$LiveByGid, $Excluded) {
    $team = @{}; $exc = @{}; $missing = @{}
    foreach ($g in @($LiveByGid.Keys)) {
        if ($Excluded.Contains([string]$g)) { $exc[[string]$g] = [string]$LiveByGid[$g] } else { $team[[string]$g] = [string]$LiveByGid[$g] }
    }
    foreach ($g in @($Excluded.Keys)) { if (-not $LiveByGid.ContainsKey([string]$g)) { $missing[[string]$g] = [string]$Excluded[$g] } }
    @{ Team = $team; Excluded = $exc; Missing = $missing }
}

# Time entries of one task -> minutes in the period, split into the counted team, the excluded members and
# everyone else. Matched by user gid (the live team read), never by name; the name shown is the team's.
# Only Team reaches the report; Outside is printed as "left out" so it is never silent; Excluded is not shown.
#   counts:   an entry by a counted team member with entered_on inside the period (first and last day included)
#   excluded: an entry by one of $MOTION_EXCLUDED_GIDS -> Excluded (not Team, not Outside)
#   left out: an entry by someone outside the team -> Outside ; no author -> Outside as '(unknown)'
#   ignored:  an entry with entered_on outside the period (the day before Start, the day after End) or none
function Select-MotionEntries($Entries, [hashtable]$TeamByGid, [string]$Start, [string]$End, [hashtable]$ExcludedByGid = @{}) {
    $team = @{}; $outside = @{}; $excluded = @{}
    foreach ($e in @($Entries)) {
        if ($null -eq $e -or -not $e.entered_on) { continue }
        $d = ([string]$e.entered_on).Substring(0, 10)
        if ($d -lt $Start -or $d -gt $End) { continue }
        $min = [int]$e.duration_minutes
        if ($min -le 0) { continue }
        $gid  = if ($e.created_by -and $e.created_by.gid)  { [string]$e.created_by.gid }  else { '' }
        $name = if ($e.created_by -and $e.created_by.name) { [string]$e.created_by.name } else { '(unknown)' }
        if ($gid -and $TeamByGid.ContainsKey($gid)) {
            $who = [string]$TeamByGid[$gid]
            $team[$who] = [int]$team[$who] + $min
        } elseif ($gid -and $ExcludedByGid.ContainsKey($gid)) {
            $who = [string]$ExcludedByGid[$gid]
            $excluded[$who] = [int]$excluded[$who] + $min
        } else {
            $outside[$name] = [int]$outside[$name] + $min
        }
    }
    @{ Team = $team; Outside = $outside; Excluded = $excluded }
}

# Re-read of the written page: no excluded name may appear anywhere in it (hours, people, the
# "no tracking" chips, the "left out" note). Returns the names found; empty = the page is clean.
#   blocks: Motion_report_2026-11 of the first run 07.12.2026 - the three were listed under "no tracking"
#   passes: the same month rebuilt with the exclusions ; a page naming only counted people
function Find-MotionExcludedInPage([string]$Html, [string[]]$Names) {
    @($Names | Where-Object { $_ -and $Html.IndexOf([string]$_, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
}

# One definition of "a row" for this month, the previous month and the trend: a task with counted minutes
# in that month's motion_time_data file; hours per person = that person's own minutes. Excluded names are
# dropped here too, so a month built before an exclusion obeys it (by name: old files store names).
#   blocks: by_logger {<excluded>: 60, <counted>: 120} -> the counted person's 2 h only ; only <excluded> -> no row
#   passes: by_logger {<counted>: 90} -> one row, 1.5 h
function Get-MotionRows($DataObj, [string[]]$ExcludedNames = @()) {
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($p in $DataObj.PSObject.Properties) {
        $v = $p.Value
        $people = @{}; $h = 0.0
        if ($v.by_logger) {
            foreach ($q in $v.by_logger.PSObject.Properties) {
                if ($ExcludedNames -contains [string]$q.Name) { continue }
                $ph = [double]$q.Value / 60.0
                if ($ph -gt 0) { $people[[string]$q.Name] = $ph; $h += $ph }
            }
        }
        if ($h -le 0) { continue }
        # game_* since 07.12.2026 (game by Bundle ID); a file without them is read as before (attributed_project)
        $hasGame = [bool]$v.PSObject.Properties['game_source']
        $rows.Add(@{
            gid = [string]$p.Name; name = [string]$v.name; url = [string]$v.permalink_url
            isSub = [bool]$v.is_subtask; section = [string]$v.section
            gameKey  = if ($hasGame) { [string]$v.game_key } else { [string]$v.attributed_project }
            project  = if ($hasGame) { [string]$v.game } else { [string]$v.attributed_project }
            bundle   = if ($hasGame) { [string]$v.bundle } else { '' }
            source   = if ($hasGame) { [string]$v.game_source } else { 'project' }
            conflict = if ($hasGame) { [string]$v.game_conflict } else { '' }
            people = $people; hours = $h
        })
    }
    , $rows.ToArray()
}

# Asana memberships of a task -> @{ gid; name; section } per project (what Get-MotionPlacement reads).
#   passes: {project:{gid,name}, section:{name}} -> section name ; a membership without section -> section ''
#   skips:  a membership without a project gid
function ConvertTo-MotionMemberships($Memberships) {
    $mems = @()
    foreach ($m in @($Memberships)) {
        if ($m -and $m.PSObject.Properties['project'] -and $m.project -and $m.project.gid) {
            $sec = if ($m.PSObject.Properties['section'] -and $m.section -and $m.section.name) { [string]$m.section.name } else { '' }
            $mems += @{ gid = [string]$m.project.gid; name = [string]$m.project.name; section = $sec }
        }
    }
    , $mems
}

# Section of a task in the Motion project ('' when it has none - the report labels it). Subtasks carry their
# top-level parent's memberships.
#   passes: section "Video UA" -> "Video UA" ; a subtask under a Playables task -> "Playables"
function Get-MotionSection($Memberships, [string]$MotionGid) {
    foreach ($m in @($Memberships)) {
        if ($m -and [string]$m.gid -eq $MotionGid -and $m.section) { return [string]$m.section }
    }
    ''
}

# ==========================================================================================================
# GAME OF A TASK. Motion Design: Backlog is a collective project: every task is made for one game, named by
# the field "Bundle ID (motion design)" and by the game's name in the task title (decision 07.12.2026).
# Problem class: hours land in a bucket that is not a game - the collective project itself (November 2026:
# 73 of 122 tasks, 1025 h under "Motion Design: Backlog") or a service project the task is also in
# ("ASO Video": the old rule took the first other project). Where else the same can happen: any report that
# attributes by "first other project" - weekly_ART_report (Clean-Project/first non-portfolio membership).
# ==========================================================================================================

# The Motion project's field with the game's bundle; the run stops if it is gone from the project (every
# task would silently become "no game").
$MOTION_BUNDLE_FIELD_GID = '1213962128359862'   # Bundle ID (motion design), text
$MOTION_BUNDLE_RE = '[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+'

# The project's fields (gid -> name, read live) must hold the Bundle ID field, or the run stops before Step 1.
#   blocks: the 13 real fields of 07.12.2026 without 1213962128359862 (field removed or replaced by a new one)
#   passes: the 13 real fields of 07.12.2026
function Assert-MotionBundleField([hashtable]$FieldNames, [string]$ProjectName) {
    if ($FieldNames.ContainsKey($MOTION_BUNDLE_FIELD_GID)) { return }
    $similar = @($FieldNames.GetEnumerator() | Where-Object { $_.Value -match 'bundle' } | ForEach-Object { "$($_.Value) ($($_.Key))" })
    throw "Field $MOTION_BUNDLE_FIELD_GID (Bundle ID (motion design)) is not on $ProjectName any more - the game of a task is unknown. Fields with 'bundle' in the name now: $($similar -join ', ') - set `$MOTION_BUNDLE_FIELD_GID in motion_rules.ps1"
}

# A field value -> the bundle in it ('' when there is none).
#   passes: 'com.honanStudio.driveX' ; ' com.x.y / 123 ' -> 'com.x.y' ; 'block.magic_blast' (two segments)
#   blocks: '' ; 'Sniper' (no dot) ; '6759480025'
function Get-MotionBundle([string]$Value) {
    if (-not $Value) { return '' }
    $m = [regex]::Match($Value, $MOTION_BUNDLE_RE)
    if ($m.Success) { $m.Value } else { '' }
}

# Game name of an Asana game project: the name without the bundle part and a trailing colon.
#   'Sniper Area: [com.goplaytoday.sniper3d / 1670132766]' -> 'Sniper Area'
#   'ArrowRush: Tap & Clear Game[com.glowfallllc.arrowrush]' -> 'ArrowRush: Tap & Clear Game'
#   'AI Prototype 2 Delivery Empire: Idle Tycoon <com.psv.idle_tycoon.delivery_empire>' -> 'AI Prototype 2 Delivery Empire: Idle Tycoon'
function Get-MotionProjectGameName([string]$Name) {
    (($Name -replace '\s*:?\s*[\[<][^\]>]*[\]>]', '') -replace '[\s:]+$', '').Trim()
}

# Workspace projects -> the game projects: a project is a game when its name carries a bundle in [...] or <...>
# (the studio's naming; prototypes without a bundle are not told apart from "AI UI Prototype Pipeline", so
# they are not games here). One bundle in several projects ("Sniper Area" + archived "Sniper Area: Backlog"):
# the live one wins, then the one without "Backlog" in the name. Every project of the bundle maps to that game.
#   ByBundle: lower-case bundle -> game @{Key; Bundle; Name; Project; Gid} ; ByGid: project gid -> game ; Games
#   blocks: "Motion Design: Backlog", "ASO Video" (no bundle in the name)
#   passes: 'Sniper Area: [com.goplaytoday.sniper3d / 1670132766]' -> key com.goplaytoday.sniper3d, name 'Sniper Area'
function ConvertTo-MotionGameIndex($Projects) {
    $cand = @{}
    foreach ($p in @($Projects)) {
        if ($null -eq $p) { continue }
        $name = [string]$p.name
        foreach ($grp in [regex]::Matches($name, '[\[<]([^\]>]*)[\]>]')) {
            foreach ($b in [regex]::Matches($grp.Groups[1].Value, $MOTION_BUNDLE_RE)) {
                $k = $b.Value.ToLowerInvariant()
                if (-not $cand.ContainsKey($k)) { $cand[$k] = New-Object System.Collections.Generic.List[object] }
                $cand[$k].Add(@{ Bundle = $b.Value; Name = $name; Gid = [string]$p.gid; Archived = [bool]$p.archived })
            }
        }
    }
    $byBundle = @{}; $byGid = @{}; $games = New-Object System.Collections.Generic.List[object]
    foreach ($k in @($cand.Keys | Sort-Object)) {
        $best = @($cand[$k] | Sort-Object { $_.Archived }, { $_.Name -match 'backlog' }, { $_.Name.Length }, { $_.Name })[0]
        $game = @{ Key = $k; Bundle = $best.Bundle; Name = (Get-MotionProjectGameName $best.Name); Project = $best.Name; Gid = $best.Gid }
        $byBundle[$k] = $game; $games.Add($game)
        foreach ($c in $cand[$k]) { if (-not $byGid.ContainsKey($c.Gid)) { $byGid[$c.Gid] = $game } }
    }
    @{ ByBundle = $byBundle; ByGid = $byGid; Games = $games.ToArray() }
}

# Games of the index whose name stands in the title as whole words, longest name first. A name shorter than
# 6 characters does not identify a game ('Arrow' is a project, and a word in 'Arrow Traffic ...').
#   passes: 'Sniper Area - video task - Youtube' -> Sniper Area
#   blocks: 'Arrow Traffic Clear the Grid' -> not 'Arrow' ; 'Car Crash Simulator' -> not 'Car Crush'
function Find-MotionGamesInTitle([string]$Title, $Index) {
    $hits = foreach ($g in @($Index.Games)) {
        $n = [string]$g.Name
        if ($n.Length -lt 6) { continue }
        if ([regex]::IsMatch($Title, '(?<![A-Za-z0-9])' + [regex]::Escape($n) + '(?![A-Za-z0-9])', 'IgnoreCase')) { $g }
    }
    @($hits | Sort-Object { -([string]$_.Name).Length })
}

# The title names another game project than the chosen game -> that project's name, else ''. Not another game:
# the chosen game's own project, or a name inside the chosen game's name ('Brain Puzzle' in the partner game
# 'Cat Logic: Brain Puzzle Games', 'Color Block: Magic Blast' for the field 'block.magic_blast' - that one is
# Find-MotionNearProjects' WARNING).
#   flags:  '13224_13225 V004-006 Arrow Traffic: Clear the Grid' chosen ArrowRush -> 'Arrow Traffic: Clear the Grid'
#   passes: '13933 V001-003 Cat Logic: Brain Puzzle Games' chosen 'Cat Logic: Brain Puzzle Games' -> ''
function Get-MotionConflict([string]$Title, [string]$Key, [string]$Name, $Index) {
    $hits = @(Find-MotionGamesInTitle $Title $Index)
    if (@($hits | Where-Object { $_.Key -eq $Key }).Count) { return '' }
    $other = @($hits | Where-Object { $_.Key -ne $Key -and -not ($Name -and $Name.IndexOf([string]$_.Name, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) })
    if ($other.Count) { [string]$other[0].Name } else { '' }
}

# The game of one task. $Task: name, bundle (its own field value), ancestors (nearest parent first, each with
# bundle), memberships (gid, name - for a subtask its top-level parent's). First source that gives a game:
#   1 'bundle'        - its own Bundle ID ;  2 'parent_bundle' - the nearest parent's Bundle ID
#   3 'project'       - a game project it is in (multi-home) ;  4 'title' - a game project's name in its title
#   'none'            - none of these: the report shows it as "game not set", never under a project
# A Bundle ID without an Asana project is still a game (partner games have none): key = the bundle, the name
# comes from the titles later (Resolve-MotionGames). Matching is exact - a bundle that only looks like a
# project's ('block.magic_blast' vs com.psv.color_block.magic_blast) is not guessed, Find-MotionNearProjects
# names it for a WARNING.
# Conflict = the title names another game project than the one chosen (Bundle ID and title disagree: data
# to fix in Asana); a name contained in the chosen game's name is not another game.
#   blocks: Warzone Commander under "Motion Design: Backlog" ; DriveCSX Video Task under "ASO Video"
#   passes: no Bundle ID anywhere, in Stranger School -> Stranger School ; 'Sniper Area - video task' -> Sniper Area
#   flags:  '13224_13225 V004-006 Arrow Traffic: Clear the Grid' with ArrowRush's bundle
function Get-MotionGame($Task, $Index) {
    $title = [string]$Task.name
    $src = 'bundle'; $b = Get-MotionBundle ([string]$Task.bundle)
    if (-not $b) {
        foreach ($a in @($Task.ancestors)) { if ($a) { $b = Get-MotionBundle ([string]$a.bundle); if ($b) { $src = 'parent_bundle'; break } } }
    }
    $game = $null
    if ($b) {
        $k = $b.ToLowerInvariant()
        $game = if ($Index.ByBundle.ContainsKey($k)) { $Index.ByBundle[$k] } else { @{ Key = $k; Bundle = $b; Name = ''; Project = ''; Gid = '' } }
    } else {
        foreach ($m in @($Task.memberships)) {
            if ($m -and $Index.ByGid.ContainsKey([string]$m.gid)) { $game = $Index.ByGid[[string]$m.gid]; $src = 'project'; break }
        }
        if (-not $game) {
            $hits = @(Find-MotionGamesInTitle $title $Index)
            if ($hits.Count) { $game = $hits[0]; $src = 'title' }
        }
    }
    if (-not $game) { return @{ Key = ''; Bundle = ''; Name = ''; Project = ''; Source = 'none'; Conflict = '' } }
    $conflict = if ($src -ne 'title' -and $game.Name) { Get-MotionConflict $title ([string]$game.Key) ([string]$game.Name) $Index } else { '' }
    @{ Key = [string]$game.Key; Bundle = [string]$game.Bundle; Name = [string]$game.Name; Project = [string]$game.Project; Source = $src; Conflict = $conflict }
}

# Name of a game without an Asana project, from its tasks' titles. A title is ids and work words, then the game:
# '13249 13250 P002-003 <work words> Gothic Story RPG / Creauctopus'. Dropped: (...), {...}, [...], quotes, the
# tail from an em/en dash; then the leading run of app ids (5965, 9090_9883), creative numbers (V001-003,
# V035-037NY, P010-012, 088-108), work words (Cyrillic) and AI / NY / long; the name runs up to the next work
# word; trailing creative numbers go too. Numbers inside the name stay ('Block Spirit - 3D Puzzle Quest',
# 'Simple Sandbox 2'). The most frequent result wins, a tie -> the shorter one (extra words are noise).
#   '13249 13250 P002-003 <work words> Gothic Story RPG / Creauctopus' -> 'Gothic Story RPG / Creauctopus'
#   '2624 7079 V056-058 Mechanic 3D <em dash> <work words>' + '2624_7079 V053-055 Mechanic 3D My Favorite Car' -> 'Mechanic 3D'
function Test-MotionTitleJunk([string]$Word) {
    $Word -match '\p{IsCyrillic}' -or $Word -match '^[\d_]+$' -or $Word -match '^[VvPp]?\d+(-\d+)?[A-Za-z]{0,3}$' -or $Word -match '^(AI|NY|long)$'
}
function Get-MotionTitleGameName([string[]]$Titles) {
    $count = @{}
    foreach ($t in @($Titles)) {
        $s = [string]$t -replace '\([^)]*\)', ' ' -replace '\{[^}]*\}', ' ' -replace '\[[^\]]*\]', ' ' -replace '[\u00AB\u00BB"]', ' '
        $s = $s -replace '\s[\u2013\u2014]\s.*$', ''
        $words = @($s -split '\s+' | Where-Object { $_ })
        $i = 0
        while ($i -lt $words.Count -and (Test-MotionTitleJunk $words[$i])) { $i++ }
        $name = New-Object System.Collections.Generic.List[string]
        for (; $i -lt $words.Count; $i++) { if ($words[$i] -match '\p{IsCyrillic}') { break }; $name.Add($words[$i]) }
        while ($name.Count -and $name[$name.Count - 1] -match '^([VvPp]\d+(-\d+)?[A-Za-z]{0,3}|AI|NY|long)$') { $name.RemoveAt($name.Count - 1) }
        $n = (($name -join ' ') -replace '[\s\-/:,.|]+$', '').Trim()
        if ($n) { $count[$n] = [int]$count[$n] + 1 }
    }
    if ($count.Count -eq 0) { return '' }
    @($count.GetEnumerator() | Sort-Object { -$_.Value }, { $_.Key.Length }, { $_.Key })[0].Key
}

# Games of all tasks (gid -> task as in Get-MotionGame) -> gid -> game, with a name for every game: a game
# without an Asana project is named from all its tasks' titles (one name per bundle, not per task); no name
# from the titles -> the bundle itself.
function Resolve-MotionGames([hashtable]$Tasks, $Index) {
    $res = @{}; $titles = @{}
    foreach ($gid in @($Tasks.Keys)) {
        $g = Get-MotionGame $Tasks[$gid] $Index
        $res[$gid] = $g
        if ($g.Key -and -not $g.Name) {
            if (-not $titles.ContainsKey($g.Key)) { $titles[$g.Key] = New-Object System.Collections.Generic.List[string] }
            $titles[$g.Key].Add([string]$Tasks[$gid].name)
        }
    }
    $names = @{}
    foreach ($k in @($titles.Keys)) {
        $n = Get-MotionTitleGameName $titles[$k].ToArray()
        $names[$k] = if ($n) { $n } else { [string]@($res.Values | Where-Object { $_.Key -eq $k })[0].Bundle }
    }
    foreach ($gid in @($res.Keys)) {
        $g = $res[$gid]
        if ($g.Key -and -not $g.Name) {
            $g.Name = $names[$g.Key]
            $g.Conflict = Get-MotionConflict ([string]$Tasks[$gid].name) $g.Key $g.Name $Index
        }
    }
    $res
}

# A Bundle ID without an Asana project that is the tail of a project's bundle, or the other way round - a field
# filled in short or with a typo. Named in a WARNING, never matched by itself.
#   flags:  'block.magic_blast' -> 'Color Block: Magic Blast [com.psv.color_block.magic_blast]'
#   passes: 'sand.box', 'com.morionstudio.hiddenobject' (partner game, no project) -> nothing
function Find-MotionNearProjects([string]$Bundle, $Index) {
    $b = $Bundle.ToLowerInvariant()
    if (-not $b -or $Index.ByBundle.ContainsKey($b)) { return @() }
    @($Index.Games | Where-Object { $_.Key.EndsWith($b) -or $b.EndsWith($_.Key) } |
      ForEach-Object { [string]$_.Project } | Sort-Object -Unique)
}

# Two different games (bundles) with one name would read as one game split in two rows -> WARNING.
#   passes: November 2026 - every name is one bundle
function Find-MotionSameNameGames([hashtable]$Games) {
    $keysByName = @{}
    foreach ($g in @($Games.Values)) {
        if (-not $g.Key) { continue }
        if (-not $keysByName.ContainsKey($g.Name)) { $keysByName[$g.Name] = @{} }
        $keysByName[$g.Name][$g.Key] = 1
    }
    @($keysByName.Keys | Where-Object { $keysByName[$_].Count -gt 1 } | Sort-Object)
}

# Section plates: only sections with hours, in the project's own section order (read live each run);
# a section missing from that order (renamed mid-month, or '' = no section) goes after them, by hours.
#   blocks: a plate for a section with 0 h ; plates in alphabetical instead of project order
#   passes: order Video UA, Video ASO, Playables, Video Youtube with hours 10/0/5/0 -> Video UA, Playables
function Get-MotionSectionCards([hashtable]$BySection, [string[]]$Order) {
    $cards = New-Object System.Collections.Generic.List[object]
    foreach ($s in @($Order)) {
        if ($BySection.ContainsKey($s) -and [double]$BySection[$s] -gt 0) {
            $cards.Add([pscustomobject]@{ Name = $s; Hours = [double]$BySection[$s]; Listed = $true })
        }
    }
    $rest = @($BySection.Keys | Where-Object { @($Order) -notcontains $_ -and [double]$BySection[$_] -gt 0 } |
              Sort-Object { -[double]$BySection[$_] })
    foreach ($s in $rest) { $cards.Add([pscustomobject]@{ Name = $s; Hours = [double]$BySection[$s]; Listed = $false }) }
    $cards.ToArray()
}
