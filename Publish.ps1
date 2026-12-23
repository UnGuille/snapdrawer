# Publishes a new SnapDrawer version: checks the script, pushes the changes to GitHub and creates the release
# that every other computer finds in its daily check. Open it with Publish.cmd.
param([string]$Version, [string]$Changes)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$utf8 = New-Object Text.UTF8Encoding($true)
$utf8Plain = New-Object Text.UTF8Encoding($false)

function Invoke-Step([string]$what, [scriptblock]$command) {
    & $command
    if ($LASTEXITCODE -ne 0) { throw "Failed: $what" }
}

$app = Join-Path $PSScriptRoot 'SnapDrawer.ahk'
$original = [IO.File]::ReadAllText($app)
$pattern = 'APP_VERSION := "(\d+)\.(\d+)\.(\d+)"'
$m = [regex]::Match($original, $pattern)
if (-not $m.Success) { throw 'APP_VERSION was not found in SnapDrawer.ahk' }
$current = "$($m.Groups[1]).$($m.Groups[2]).$($m.Groups[3])"

Invoke-Step 'GitHub session (run: gh auth login)' { gh auth status | Out-Null }
$published = @(gh release list --limit 100 --json tagName --jq '.[].tagName')
if ($LASTEXITCODE -ne 0) { throw 'Could not read the published versions from GitHub' }

# The first time it publishes the version already in the file; after that it suggests the next one.
$suggested = if ($published -contains "v$current") { "$($m.Groups[1]).$($m.Groups[2]).$([int]$m.Groups[3].Value + 1)" } else { $current }
if (-not $Version) {
    $Version = Read-Host "New version (Enter = $suggested)"
    if (-not $Version) { $Version = $suggested }
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw 'Write the version like 1.2.3' }
if ([version]$Version -lt [version]$current) { throw "The version must be $current or higher" }
if ($published -contains "v$Version") { throw "Version $Version is already published" }
if (-not $Changes) { $Changes = Read-Host 'What changed? (one sentence)' }
if (-not $Changes) { throw 'Write what changed' }

[IO.File]::WriteAllText($app, [regex]::Replace($original, $pattern, "APP_VERSION := `"$Version`""), $utf8)
$notes = [IO.Path]::GetTempFileName()
try {
    # A script that doesn't open is never published.
    $ahk = Join-Path $env:ProgramFiles 'AutoHotkey\v2\AutoHotkey64.exe'
    $p = Start-Process $ahk -ArgumentList '/ErrorStdOut', '/validate', "`"$app`"" -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) { throw 'SnapDrawer.ahk has an error; open it to see which one. Nothing was published.' }

    [IO.File]::WriteAllText($notes, $Changes, $utf8Plain)
    Invoke-Step 'git add' { git add -- SnapDrawer.ahk README.md Publish.ps1 Publish.cmd .gitignore }
    git diff --cached --quiet
    if ($LASTEXITCODE -ne 0) { Invoke-Step 'git commit' { git commit --quiet -F $notes } }
    Invoke-Step 'git push' { git push --quiet origin HEAD }
    $branch = git rev-parse --abbrev-ref HEAD
    Invoke-Step 'create the GitHub release' { gh release create "v$Version" SnapDrawer.ahk --target $branch --title "SnapDrawer $Version" --notes-file $notes }
    Write-Host "`nDone: SnapDrawer $Version is published. Other computers will find it within a day." -ForegroundColor Green
} catch {
    # If the commit was not made, the version goes back to what it was.
    git diff --quiet HEAD -- SnapDrawer.ahk
    if ($LASTEXITCODE -ne 0) {
        [IO.File]::WriteAllText($app, $original, $utf8)
        git reset --quiet
    }
    throw
} finally {
    Remove-Item $notes -ErrorAction SilentlyContinue
}
