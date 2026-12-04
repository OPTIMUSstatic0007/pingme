# Copy the Moto server's encrypted backups to this PC, then prove the newest
# one decrypts with the key kept here. Run daily by the "PingMe backups"
# scheduled task (see docs/backups.md). Safe to run by hand.
#
# Copies only, never deletes on the phone. Locally keeps daily copies for
# 30 days; weekly and monthly copies for a year.

$ErrorActionPreference = 'Stop'
$Dest = Join-Path $env:USERPROFILE 'PingMe-backups\moto'
$Key = Join-Path $env:USERPROFILE 'PingMe-secrets\pingme-backup-key.txt'
$Log = Join-Path $Dest 'pull.log'
$Age = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\age.exe'
New-Item -ItemType Directory -Force $Dest | Out-Null

function Write-Log($text) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $text" | Add-Content -Encoding utf8 $Log }

try {
    foreach ($kind in 'daily', 'weekly', 'monthly') {
        $dir = Join-Path $Dest $kind
        New-Item -ItemType Directory -Force $dir | Out-Null
        $names = & ssh -o BatchMode=yes -o ConnectTimeout=20 moto "ls ~/pingme/backups/$kind 2>/dev/null | grep '\.tar\.age$'"
        if ($LASTEXITCODE -gt 1) { throw "could not reach the phone (ssh exit $LASTEXITCODE)" }
        foreach ($name in $names) {
            $target = Join-Path $dir $name
            if (Test-Path $target) { continue }
            & scp -q -o BatchMode=yes "moto:pingme/backups/$kind/$name" "$target.part"
            if ($LASTEXITCODE -ne 0) { throw "scp failed for $kind/$name" }
            Move-Item -Force "$target.part" $target
            Write-Log "copied $kind/$name"
        }
    }

    # The newest copy must decrypt and contain the database dump.
    $newest = Get-ChildItem (Join-Path $Dest 'daily') -Filter 'pingme-*.tar.age' | Sort-Object Name | Select-Object -Last 1
    if (-not $newest) { throw 'no backups found' }
    $check = Join-Path $env:TEMP "pingme-check-$([guid]::NewGuid()).tar"
    try {
        & $Age -d -i $Key -o $check $newest.FullName
        $ok = $LASTEXITCODE -eq 0
        $listing = if ($ok) { & "$env:WINDIR\System32\tar.exe" -tf $check } else { @() }
    } finally {
        Remove-Item -Force -ErrorAction SilentlyContinue $check
    }
    if (-not $ok -or -not ($listing -match 'pingme/pingme_db.dump')) { throw "$($newest.Name) did not decrypt or has no database dump" }
    Write-Log "ok newest=$($newest.Name) decrypts"

    # Local retention.
    Get-ChildItem (Join-Path $Dest 'daily') -Filter '*.tar.age' | Where-Object LastWriteTime -lt (Get-Date).AddDays(-30) | Remove-Item
    foreach ($kind in 'weekly', 'monthly') {
        Get-ChildItem (Join-Path $Dest $kind) -Filter '*.tar.age' | Where-Object LastWriteTime -lt (Get-Date).AddDays(-366) | Remove-Item
    }
    if ($newest.Name -notmatch (Get-Date).AddDays(-2).ToString('yyyy-MM-dd') -and $newest.Name -notmatch (Get-Date).AddDays(-1).ToString('yyyy-MM-dd') -and $newest.Name -notmatch (Get-Date).ToString('yyyy-MM-dd')) {
        Write-Log "WARN newest backup is $($newest.Name): the phone may have stopped backing up"
    }
} catch {
    Write-Log "FAILED: $_"
    exit 1
}
