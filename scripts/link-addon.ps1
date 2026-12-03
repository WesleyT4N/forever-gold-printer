# Links this repo's addon folder into your WoW AddOns folder, so the game
# always loads the files straight from your git checkout. Run it once.
# After that, updating is: git pull, then /reload in game.
#
# Usage (PowerShell, from the repo root):
#   .\scripts\link-addon.ps1 -AddOnsPath "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
#
# The AddOns folder is the one that already contains your Auctionator folder.
# If you leave -AddOnsPath out, the script looks for it in the usual places.

param([string]$AddOnsPath)

$ErrorActionPreference = "Stop"
$source = Join-Path (Split-Path $PSScriptRoot -Parent) "ForeverGoldPrinter"

if (-not $AddOnsPath) {
    $roots = @(
        "C:\Program Files (x86)\World of Warcraft",
        "C:\Program Files\World of Warcraft",
        "D:\World of Warcraft",
        "D:\Games\World of Warcraft"
    )
    $found = @()
    foreach ($root in $roots) {
        if (Test-Path $root) {
            $found += Get-ChildItem $root -Directory |
                ForEach-Object { Join-Path $_.FullName "Interface\AddOns" } |
                Where-Object { Test-Path (Join-Path $_ "Auctionator") }
        }
    }
    # This addon is for WoW: Forever, so prefer its folder when several versions have Auctionator.
    $forever = @($found | Where-Object { $_ -like "*\_forever_\*" })
    if ($forever.Count -eq 1) { $found = $forever }
    if ($found.Count -eq 1) {
        $AddOnsPath = $found[0]
    } elseif ($found.Count -gt 1) {
        Write-Host "Found Auctionator in more than one game version. Run again with -AddOnsPath set to the Forever one:"
        $found | ForEach-Object { Write-Host "  $_" }
        exit 1
    } else {
        Write-Host "Could not find an AddOns folder containing Auctionator. Run again with -AddOnsPath."
        exit 1
    }
}

if (-not (Test-Path $AddOnsPath)) {
    Write-Host "AddOns folder not found: $AddOnsPath"
    exit 1
}

$target = Join-Path $AddOnsPath "ForeverGoldPrinter"
if (Test-Path $target) {
    Write-Host "Already exists: $target"
    Write-Host "Remove or rename it first if it is an old copy, then run this again."
    exit 1
}

# A junction needs no administrator rights, unlike a symbolic link.
New-Item -ItemType Junction -Path $target -Target $source | Out-Null
Write-Host "Linked $target"
Write-Host "    -> $source"
Write-Host "Start the game (or type /reload) and enable Forever Gold Printer in the AddOns list."
