# test_motion_rules.ps1 - thin test of motion_rules.ps1 (/weekly_Motion_report) on real Asana data.
# Offline. Fixtures in fixtures\motion\ (local only, .gitignore - real names and hours):
#   motion_2026-11.json                 team, sections, 8 tasks with raw time entries + memberships, frozen 07.12.2026
#   motion_time_data_2026-11_run2.json  November as built by the run of 07.12.2026 15:16 (with exclusions)
#   Motion_report_2026-11_run1.html     page of the first run (before exclusions) - names the three excluded people
#   Motion_report_2026-11_run2.html     the same month rebuilt with the exclusions
# A rule changes like this: first a real example here (red), then the code.
# People are user gids here, never names: the repository is public (names_guard.py in the git hooks
# blocks a name). N <gid> gives the name from the frozen team and time entries of the fixtures.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'motion_rules.ps1')
$FX = Join-Path $PSScriptRoot 'fixtures\motion'
$fail = 0
function Check([string]$Name, [bool]$Ok) { if ($Ok) { Write-Host "PASS  $Name" } else { Write-Host "FAIL  $Name"; $script:fail++ } }
function Throws([scriptblock]$Block) { try { & $Block | Out-Null; $false } catch { $true } }
function Same($Hash, [hashtable]$Expected) {   # hashtable equality: same keys, same values
    if ($Hash.Count -ne $Expected.Count) { return $false }
    foreach ($k in $Expected.Keys) { if (-not $Hash.ContainsKey($k) -or [int]$Hash[$k] -ne [int]$Expected[$k]) { return $false } }
    $true
}

$frozen = Get-Content (Join-Path $FX 'motion_2026-11.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$task = @{}; foreach ($p in $frozen.tasks.PSObject.Properties) { $task[$p.Name] = $p.Value }
$live = @{}; foreach ($p in $frozen.team.PSObject.Properties) { $live[$p.Name] = [string]$p.Value }
# PowerShell names are case-insensitive: $frozen, not $fx, or the data overwrites the folder path $FX
$MOTION_GID = '1213598068805302'; $MOTION_NAME = 'Motion Design: Backlog'
$NAME = @{}; foreach ($k in $live.Keys) { $NAME[$k] = $live[$k] }
function Add-EntryNames($Obj) {
    foreach ($x in @($Obj)) {
        if ($x -is [System.Array]) { Add-EntryNames $x }
        elseif ($x -and $x.created_by -and $x.created_by.gid) { $NAME[[string]$x.created_by.gid] = [string]$x.created_by.name }
    }
}
foreach ($t in $task.Values) { Add-EntryNames $t.entries }
function N([string]$Gid) { if (-not $NAME.ContainsKey($Gid)) { throw "user $Gid is not in fixtures\motion" }; $NAME[$Gid] }
$COUNTED_A = '1213557261904525'; $COUNTED_B = '1213557263881245'   # two counted members of 07.12.2026
$MOTION_EXCLUDED = ConvertTo-MotionExcluded $MOTION_EXCLUDED_GIDS $NAME

# --- month argument -------------------------------------------------------------------------------------
foreach ($bad in '2026-11', '13.2026', '11.26', '1.2026', '00.2026', '11/2026', '') {
    Check "blocks month '$bad'" (Throws { ConvertFrom-MotionMonth $bad })
}
$p = ConvertFrom-MotionMonth '11.2026'
Check "11.2026 -> 2026-11-01..2026-11-30, November 2026" ($p.Start -eq '2026-11-01' -and $p.End -eq '2026-11-30' -and $p.Key -eq '2026-11' -and $p.Label -eq 'November 2026')
$p = ConvertFrom-MotionMonth '02.2028'
Check "02.2028 -> ends 2028-02-29 (leap year)" ($p.End -eq '2028-02-29')
$p = ConvertFrom-MotionMonth '12.2026'
Check "12.2026 -> ends 2026-12-31" ($p.End -eq '2026-12-31' -and $p.EndDisp -eq '31.12.2026')

# --- month state ----------------------------------------------------------------------------------------
$d7 = [datetime]'2026-12-07'
Check "01.2027 on 07.12.2026 -> future (refused)"  ((Get-MotionMonthState (ConvertFrom-MotionMonth '01.2027') $d7) -eq 'future')
Check "12.2026 on 07.12.2026 -> partial (flagged)" ((Get-MotionMonthState (ConvertFrom-MotionMonth '12.2026') $d7) -eq 'partial')
Check "11.2026 on 07.12.2026 -> complete"          ((Get-MotionMonthState (ConvertFrom-MotionMonth '11.2026') $d7) -eq 'complete')
Check "11.2026 on 30.11.2026 -> partial (last day not over)" ((Get-MotionMonthState (ConvertFrom-MotionMonth '11.2026') ([datetime]'2026-11-30')) -eq 'partial')
Check "11.2026 on 01.12.2026 -> complete"          ((Get-MotionMonthState (ConvertFrom-MotionMonth '11.2026') ([datetime]'2026-12-01')) -eq 'complete')

# --- excluded gids -> names (the run: team read + /users/<gid>; here: the fixtures) ---------------------
Check "the three excluded gids get their names from the source" ($MOTION_EXCLUDED.Count -eq 3 -and -not (@($MOTION_EXCLUDED.Values) | Where-Object { -not $_ }))
$noName = @{}; foreach ($k in $NAME.Keys) { if ($k -ne $MOTION_EXCLUDED_GIDS[0]) { $noName[$k] = $NAME[$k] } }
Check "blocks an excluded gid with no name in the source (the page check would be blind)" (Throws { ConvertTo-MotionExcluded $MOTION_EXCLUDED_GIDS $noName })

# --- who counts: the live team of 07.12.2026 minus the excluded -----------------------------------------
$res = Resolve-MotionTeam $live $MOTION_EXCLUDED
Check "real team 18 -> 15 counted, 3 excluded, 0 missing" ($live.Count -eq 18 -and $res.Team.Count -eq 15 -and $res.Excluded.Count -eq 3 -and $res.Missing.Count -eq 0)
Check "blocks the three excluded members in the counted team" (-not (@($res.Team.Keys) | Where-Object { $_ -in $MOTION_EXCLUDED_GIDS }))
Check "passes two other members in the counted team" ((@($res.Team.Values) -contains (N $COUNTED_A)) -and (@($res.Team.Values) -contains (N $COUNTED_B)))
$left = @{}; foreach ($k in $live.Keys) { if ($k -ne $MOTION_EXCLUDED_GIDS[1]) { $left[$k] = $live[$k] } }   # an excluded member leaves the team
$res2 = Resolve-MotionTeam $left $MOTION_EXCLUDED
Check "an excluded member who left the team -> Missing (WARNING), not an error" ($res2.Missing.Count -eq 1 -and $res2.Missing.ContainsKey($MOTION_EXCLUDED_GIDS[1]) -and $res2.Team.Count -eq 15)

# --- whose entries, which days (real entries of November tasks) -----------------------------------------
$T = $res.Team; $X = $res.Excluded
$s = Select-MotionEntries $task['1219348932281281'].entries $T '2026-11-01' '2026-11-30' $X
Check "blocks a person not in the team (240 min on 05.11) from the count -> left out" ($s.Team.Count -eq 0 -and (Same $s.Outside @{ (N '1220935232742233') = 240 }))
$s = Select-MotionEntries $task['1219770626156990'].entries $T '2026-11-01' '2026-11-30' $X
Check "blocks another person not in the team (1920 min on 09.11) -> left out" ($s.Team.Count -eq 0 -and (Same $s.Outside @{ (N '1221174591209607') = 1920 }))
$s = Select-MotionEntries $task['1219770626157015'].entries $T '2026-11-01' '2026-11-30' $X
Check "passes a team member (720 min on 04.11)" ((Same $s.Team @{ (N '1213544697116545') = 720 }) -and $s.Outside.Count -eq 0)
$s = Select-MotionEntries $task['1220563380704710'].entries $T '2026-11-01' '2026-11-30' $X
Check "passes the last day: a team member, 1920 min on 30.11" (Same $s.Team @{ (N '1213557255214719') = 1920 })
$s = Select-MotionEntries $task['1220563380704710'].entries $T '2026-11-01' '2026-11-29' $X
Check "blocks the day after End: 30.11 outside 01.11-29.11" ($s.Team.Count -eq 0 -and $s.Outside.Count -eq 0)
$s = Select-MotionEntries $task['1220007859199929'].entries $T '2026-11-02' '2026-11-30' $X
Check "passes the first day: a team member, 240 min on 02.11 in 02.11-30.11" (Same $s.Team @{ (N '1213557263905289') = 240 })
$s = Select-MotionEntries $task['1220007859199929'].entries $T '2026-11-03' '2026-11-30' $X
Check "blocks the day before Start: 02.11 outside 03.11-30.11" ($s.Team.Count -eq 0)
$s = Select-MotionEntries $task['1220563380704710'].entries $T '2026-12-01' '2026-12-31' $X
Check "blocks another month: November entries in a December report" ($s.Team.Count -eq 0 -and $s.Outside.Count -eq 0)
# None of the three logged on the project in November 2026: a real entry with its author set to an excluded gid
$e = $task['1219770626157015'].entries[0] | ConvertTo-Json -Depth 5 | ConvertFrom-Json
$ex0 = $MOTION_EXCLUDED_GIDS[0]
$e.created_by.gid = $ex0; $e.created_by.name = (N $ex0)
$s = Select-MotionEntries @($e) $T '2026-11-01' '2026-11-30' $X
Check "blocks an excluded member's entry (real entry, author = an excluded gid) from Team and from the left-out note" ($s.Team.Count -eq 0 -and $s.Outside.Count -eq 0 -and (Same $s.Excluded @{ (N $ex0) = 720 }))

# --- section of a task (real memberships) ----------------------------------------------------------------
function Sec($gid) { Get-MotionSection (ConvertTo-MotionMemberships $task[$gid].top_level_memberships) $MOTION_GID }
Check "Motion + DriveCSX -> section Video UA" ((Sec '1219348932281281') -eq 'Video UA')
Check "section Video ASO" ((Sec '1220464903241517') -eq 'Video ASO')
Check "subtask carries its top-level parent's section (Playables)" ($task['1220007859199929'].is_subtask -and (Sec '1220007859199929') -eq 'Playables')

# --- game of a task (real November tasks, fields, parents, memberships; workspace projects) -------------
# Problem class: hours go to a bucket that is not a game - the collective project itself (73 of 122 tasks,
# 1025 h in November under "Motion Design: Backlog") or a service project the task is also in ("ASO Video").
# the 13 fields of the Motion project, live 07.12.2026
$fields = @{ '1213662867778714' = 'Status Motion'; '1213520129145032' = 'Priority'; '1213529841611701' = 'Status'; '1213960999611632' = 'Difficulty'
             '1213962128359862' = 'Bundle ID (motion design)'; '1213962128359864' = 'Bundle IOS (motion design)'; '1213962128359866' = 'From whom'
             '1213962128359877' = 'Project (text)'; '1214570421264192' = 'Count Creative'; '1214605524633498' = 'Name project'
             '1212899700957799' = 'Estimated time'; '1213835362179411' = 'Responsible'; '1220951010691512' = 'From whom (people)' }
Check "passes the project's real fields (Bundle ID (motion design) is there)" (-not (Throws { Assert-MotionBundleField $fields 'Motion Design: Backlog' }))
$gone = @{} + $fields; $gone.Remove('1213962128359862')
Check "blocks the run when Bundle ID (motion design) is gone from the project (the rest of the real fields stay)" (Throws { Assert-MotionBundleField $gone 'Motion Design: Backlog' })
$games = Get-Content (Join-Path $FX 'motion_games_2026-11.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$gt = @{}; foreach ($p in $games.tasks.PSObject.Properties) { $gt[$p.Name] = $p.Value }
$ix = ConvertTo-MotionGameIndex $games.projects
Check "index: 64 game projects (bundle in [...] or <...> of the name) out of 315" ($games.projects.Count -eq 315 -and $ix.Games.Count -eq 64)
Check "index: Sniper Area, not the archived 'Sniper Area: Backlog' with the same bundle" ($ix.ByBundle['com.goplaytoday.sniper3d'].Name -eq 'Sniper Area' -and $ix.ByBundle['com.goplaytoday.sniper3d'].Project -eq 'Sniper Area: [com.goplaytoday.sniper3d / 1670132766]')
Check "index: '<bundle>' and a name glued to '[': AI Prototype 2 Delivery Empire / ArrowRush" ($ix.ByBundle['com.psv.idle_tycoon.delivery_empire'].Name -eq 'AI Prototype 2 Delivery Empire: Idle Tycoon' -and $ix.ByBundle['com.glowfallllc.arrowrush'].Name -eq 'ArrowRush: Tap & Clear Game')
Check "index: blocks Motion Design: Backlog and ASO Video as games" (-not $ix.ByGid.ContainsKey($MOTION_GID) -and -not ($ix.Games | Where-Object { $_.Name -match 'ASO Video|Motion Design' }))
function G($gid) { Get-MotionGame $gt[$gid] $ix }
$g = G '1216617218384538'
Check "blocks 'Motion Design: Backlog' for Warzone Commander (only in Motion) -> its Bundle ID com.KhoGames.WarzoneCommander" ($g.Key -eq 'com.khogames.warzonecommander' -and $g.Source -eq 'bundle' -and -not $g.Project)
$g = G '1220866385219794'
Check "blocks 'ASO Video' for '8303 8304 DriveCSX Video Task - Youtube' (ASO Video + Motion) -> DriveCSX by Bundle ID" ($g.Name -eq 'DriveCSX' -and $g.Source -eq 'bundle')
$g = G '1220294258486509'
Check "passes a task without Bundle ID -> its parent's (Gothic Story RPG, source parent_bundle)" ($g.Key -eq 'com.nevel.gothicstoryrpg' -and $g.Source -eq 'parent_bundle')
$g = G '1220847337054303'
Check "passes a subtask's own Bundle ID over its parent's (Arrow Traffic, parent ArrowRush)" ($g.Name -eq 'Arrow Traffic: Clear the Grid' -and $g.Source -eq 'bundle' -and -not $g.Conflict)
$g = G '1219218876469749'
Check "passes no Bundle ID, in game project Stranger School + ASO Video -> Stranger School (source project)" ($g.Name -eq 'Stranger School' -and $g.Source -eq 'project')
$g = G '1219496048327910'
Check "passes no Bundle ID, only Motion + ASO Video, 'Sniper Area' in the title -> Sniper Area (source title)" ($g.Name -eq 'Sniper Area' -and $g.Source -eq 'title')
foreach ($id in '1220160570345328', '1220160570345346', '1220792164474769', '1220582306586576') {
    $g = G $id
    Check "no game for '$($gt[$id].name.Substring(0, [math]::Min(40, $gt[$id].name.Length)))' - no Bundle ID up the chain, no game project, no game name in the title" ($g.Source -eq 'none' -and -not $g.Key)
}
$noBundle = $gt['1220847337054303'] | ConvertTo-Json -Depth 6 | ConvertFrom-Json; $noBundle.bundle = ''; $noBundle.ancestors = @(); $noBundle.memberships = @()
Check "blocks a too short game name from the title: 'Arrow Traffic Clear the Grid' without bundles is not the game 'Arrow'" ((Get-MotionGame $noBundle $ix).Source -eq 'none')
$g = G '1219563327605270'
Check "flags '13224_13225 V004-006 Arrow Traffic: Clear the Grid': Bundle ID -> ArrowRush, title -> Arrow Traffic" ($g.Name -eq 'ArrowRush: Tap & Clear Game' -and $g.Conflict -eq 'Arrow Traffic: Clear the Grid')
$g = G '1219630192845180'
Check "flags '7040 12512 Gugu Gaga Penguin: Obby Games': Bundle ID mega.easy.obby -> Obby Online Parkour" ($g.Name -eq 'Obby Online Parkour' -and $g.Conflict -eq 'Gugu Gaga Penguin: Obby Games')
Check "passes 'Gugugaga Escape' (bundle gugugaga.escape -> Gugu Gaga Penguin: Escape) without a flag" ((G '1220512718516846').Name -eq 'Gugu Gaga Penguin: Escape' -and -not (G '1220512718516846').Conflict)
Check "passes 'Obby Online Parkour World' without a flag" (-not (G '1220700907773808').Conflict)
$g = G '1220563380704710'
Check "blocks a guess: Bundle ID 'block.magic_blast' is not matched to com.psv.color_block.magic_blast (exact only)" ($g.Key -eq 'block.magic_blast' -and -not $g.Project)
Check "near project for 'block.magic_blast' -> Color Block (WARNING to fix the field)" ((@(Find-MotionNearProjects 'block.magic_blast' $ix) -join '|') -eq 'Color Block: Magic Blast [com.psv.color_block.magic_blast]')
Check "no near project for 'sand.box' and for a partner game without a project (Hidden Objects)" (@(Find-MotionNearProjects 'sand.box' $ix).Count -eq 0 -and @(Find-MotionNearProjects 'com.morionstudio.hiddenobject' $ix).Count -eq 0)
# whole November: names of games without an Asana project come from their tasks' titles
$all = Resolve-MotionGames $gt $ix
Check "title name: Gothic Story RPG / Creauctopus, Hidden Objects Games, Warzone Commander, Color Block: Magic Blast, Ragdoll Chaos: Physics Sandbox" ($all['1220294258486509'].Name -eq 'Gothic Story RPG / Creauctopus' -and $all['1219770626156974'].Name -eq 'Hidden Objects Games' -and $all['1216617218384538'].Name -eq 'Warzone Commander' -and $all['1220563380704710'].Name -eq 'Color Block: Magic Blast' -and $all['1220199002764972'].Name -eq 'Ragdoll Chaos: Physics Sandbox')
Check "title name keeps the name's own numbers: 'Block Spirit - 3D Puzzle Quest', 'Simple Sandbox 2' (blocks 'Block Spirit - Puzzle Quest', 'Simple Sandbox')" ($all['1220294115301252'].Name -eq 'Block Spirit - 3D Puzzle Quest' -and $all['1220512718516868'].Name -eq 'Simple Sandbox 2')
Check "title name, a tie -> the shorter: 'Simple Sandbox 3: Pixel Craft' (not '... gugu-gaga'), 'Mechanic 3D' (the em-dash tail cut)" ($all['1220724411183065'].Name -eq 'Simple Sandbox 3: Pixel Craft' -and $all['1219770626157006'].Name -eq 'Mechanic 3D')
Check "passes the partner game 'Cat Logic: Brain Puzzle Games' without a flag ('Brain Puzzle' is a project, but inside its own name)" ($all['1219967580708567'].Name -eq 'Cat Logic: Brain Puzzle Games' -and -not $all['1219967580708567'].Conflict)
Check "Color Block with 'block.magic_blast' is not a title conflict (it is the near-project WARNING)" (-not $all['1220563380704710'].Conflict)
$flagged = @($gt.Keys | Where-Object { $all[$_].Conflict } | ForEach-Object { $all[$_].Conflict } | Sort-Object)
Check "November: exactly 2 tasks where the title names another game (Arrow Traffic, Gugu Gaga Penguin: Obby Games)" (($flagged -join '|') -eq 'Arrow Traffic: Clear the Grid|Gugu Gaga Penguin: Obby Games')
$bySrc = @{}; $tot = 0
foreach ($k in $gt.Keys) { $m = [int]$gt[$k].minutes; $tot += $m; $bySrc[$all[$k].Source] = [int]$bySrc[$all[$k].Source] + $m }
Check "November 1689 h: no game is 'Motion Design: Backlog' or 'ASO Video'" ([math]::Round($tot / 60) -eq 1689 -and -not ($all.Values | Where-Object { $_.Name -in 'Motion Design: Backlog', 'ASO Video' }))
$noneTasks = @($gt.Keys | Where-Object { $all[$_].Source -eq 'none' -and [int]$gt[$_].minutes -gt 0 })
Check "November: 44 h without a game (4 tasks with the team's time), the rest with one" ([math]::Round([int]$bySrc['none'] / 60) -eq 44 -and $noneTasks.Count -eq 4)
Check "November: no two games share a name" (@(Find-MotionSameNameGames $all).Count -eq 0)

# --- section plates --------------------------------------------------------------------------------------
$cards = @(Get-MotionSectionCards @{ 'Video UA' = 1345.0; 'Video ASO' = 16.0; 'Playables' = 328.0; 'Video Youtube' = 0.0 } @($frozen.sections))
Check "November plates: Video UA, Video ASO, Playables in project order; no plate for Video Youtube (0 h)" ((($cards | ForEach-Object { $_.Name }) -join '|') -eq 'Video UA|Video ASO|Playables')
$cards = @(Get-MotionSectionCards @{ 'Video UA' = 10.0; '' = 5.0; 'Renamed' = 7.0 } @($frozen.sections))
Check "a section not in the project order (renamed, or none) goes after the listed ones, by hours" ((($cards | ForEach-Object { $_.Name }) -join '|') -eq 'Video UA|Renamed|' -and -not $cards[1].Listed)

# --- rows of a built month ------------------------------------------------------------------------------
$run2 = Get-Content (Join-Path $FX 'motion_time_data_2026-11_run2.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$rows = Get-MotionRows $run2 @($MOTION_EXCLUDED.Values)
$h = 0.0; foreach ($r in $rows) { $h += $r.hours }
Check "November: 141 tasks in the file, 122 rows (19 with outsiders' time only are not rows), 1689 h" (@($run2.PSObject.Properties).Count -eq 141 -and $rows.Count -eq 122 -and [math]::Round($h) -eq 1689)
$later = N '1213557255214719'   # a team member, as if excluded after the month was built
$oks = 0; foreach ($p in $run2.PSObject.Properties) { if ($p.Value.by_logger.$later) { $oks += [int]$p.Value.by_logger.$later } }
$rowsX = Get-MotionRows $run2 @($later)
$hX = 0.0; foreach ($r in $rowsX) { $hX += $r.hours }
Check "exclusion applies to an already built month: that person's $([math]::Round($oks / 60)) h drop out, nobody else's" ($oks -gt 0 -and -not ($rowsX | Where-Object { $_.people.ContainsKey($later) }) -and [math]::Abs(($h - $hX) - $oks / 60.0) -lt 0.001)

# --- re-read of the written page ------------------------------------------------------------------------
$page1 = [IO.File]::ReadAllText((Join-Path $FX 'Motion_report_2026-11_run1.html'))
$page2 = [IO.File]::ReadAllText((Join-Path $FX 'Motion_report_2026-11_run2.html'))
Check "blocks the first run's page: it names all three excluded people" ((@(Find-MotionExcludedInPage $page1 @($MOTION_EXCLUDED.Values)) -join '|') -eq (@($MOTION_EXCLUDED.Values) -join '|'))
Check "passes the rebuilt page: no excluded name" (@(Find-MotionExcludedInPage $page2 @($MOTION_EXCLUDED.Values)).Count -eq 0)
Check "passes a page that names counted people (a counted member is on the rebuilt page)" ($page2.Contains((N $COUNTED_A)) -and @(Find-MotionExcludedInPage $page2 @((N $COUNTED_A))).Count -eq 1)

if ($fail) { Write-Host "`n$fail check(s) FAILED"; exit 1 } else { Write-Host "`nAll checks passed"; exit 0 }
