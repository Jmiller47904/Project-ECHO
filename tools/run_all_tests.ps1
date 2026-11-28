# Runs every automated check and prints a transcript suitable for TEST_RESULTS.txt.
#   powershell -ExecutionPolicy Bypass -File tools\run_all_tests.ps1 -Godot "C:\path\to\Godot_v4.7.2-stable_win64_console.exe"
# Uses a throwaway SQLite database and port 8799; never touches server\echo.sqlite3
# or the Godot user saves (all Godot runs use --fresh --no-autosave).
param(
    [Parameter(Mandatory = $true)][string]$Godot,
    [int]$SurvivalMinutes = 60
)
$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $PSScriptRoot
$work = Join-Path ([IO.Path]::GetTempPath()) ("echo-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force $work | Out-Null
$db = Join-Path $work "it.sqlite3"
$url = "http://127.0.0.1:8799"
$pattern = 'PASS|FAIL|SCRIPT ERROR|survival:|peaks:|animations:|cognition:|SUMMARY|DIAG'

function Start-Brain { Start-Process py -ArgumentList "-3", "$root\server\cognition.py", "--db", $db, "--port", "8799" -PassThru -WindowStyle Hidden }
function Show-Godot($file) { Select-String -Path $file -Pattern $pattern | ForEach-Object { "  " + $_.Line } }

"Project ECHO test transcript - $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
"Godot: $(& $Godot --version)"
"Python: $(py -3 --version)"
""
"== 1. Python unit tests =="
Push-Location $root
py -3 -m unittest discover -s tests -v 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch 'HTTP/1.1|RemoteException' } | ForEach-Object { "  $_" }
Pop-Location

"", "== 2. Godot scenario tests, offline, $SurvivalMinutes sim-minute survival =="
& $Godot --headless --path "$root\godot" --fixed-fps 60 res://tests/test_runner.tscn -- --offline --fresh --no-autosave "--survival-minutes=$SurvivalMinutes" *> "$work\offline.out"
Show-Godot "$work\offline.out"

"", "== 3. Godot scenario tests with Python online throughout (4 sim-minutes) =="
$srv = Start-Brain; Start-Sleep -Seconds 2
& $Godot --headless --path "$root\godot" --fixed-fps 60 res://tests/test_runner.tscn -- --fresh --no-autosave --online "--python=$url" --survival-minutes=4 *> "$work\online.out"
Show-Godot "$work\online.out"
$m = Invoke-RestMethod "$url/memory?agent=echo-01"
"  SQLite after run: $($m.counts | ConvertTo-Json -Compress)"
"  Sample persisted memories:"
$m.episodes | Select-Object -First 5 | ForEach-Object { "    [$($_.kind)] $($_.action) $($_.target): $($_.note)" }
Stop-Process -Id $srv.Id -Force

"", "== 4. SQLite persistence across a service restart =="
$srv = Start-Brain; Start-Sleep -Seconds 2
$after = (Invoke-RestMethod "$url/memory?agent=echo-01").counts
"  counts after restart: $($after | ConvertTo-Json -Compress) (expected equal to the counts above)"

"", "== 5. Python killed mid-run ($SurvivalMinutes sim-minutes) =="
$gd = Start-Process $Godot -ArgumentList "--headless", "--path", "$root\godot", "--fixed-fps", "60", "res://tests/test_runner.tscn", "--", "--fresh", "--no-autosave", "--python=$url", "--survival-minutes=$SurvivalMinutes" -PassThru -WindowStyle Hidden -RedirectStandardOutput "$work\disc.out" -RedirectStandardError "$work\disc.err"
Start-Sleep -Seconds 6
Stop-Process -Id $srv.Id -Force
"  Python service stopped 6 s into the run"
$gd.WaitForExit()
Show-Godot "$work\disc.out"
"", "Transcript files: $work"
