# forever-gold-printer

Addon to help make gold in WoW: Forever. It builds on
[Auctionator](https://www.curseforge.com/wow/addons/auctionator) (required): Auctionator scans,
buys and posts; this addon finds the opportunities and tracks profit. It never trades by itself.
Every buy and post is your own click.

Status: **probe build**. It makes no trades and only checks what the Forever client and
Auctionator allow, so the real addon is built on facts.

## Install once, update with git (no zips)

1. Clone this repo anywhere outside the game folder:
   `git clone https://github.com/WesleyT4N/forever-gold-printer`
2. Link the addon folder into the game. The AddOns folder is the one that already contains
   `Auctionator`.
   - Windows (PowerShell): `.\scripts\link-addon.ps1`
   - macOS / Linux: `./scripts/link-addon.sh`
   - If it cannot find the folder, pass the path: see the top of each script.
3. Start the game and enable **Forever Gold Printer** in the AddOns list.

To update after that: `git pull`, then type `/reload` in game. Lua changes load on `/reload`.
Only a change to the `.toc` file or a brand-new file needs a full game restart.

## Running the probe

1. Log in. The probe prints its checks to chat a few seconds later. Type `/reload` once so it
   can confirm saved data works.
2. Open the auction house. A small test panel should appear to its right.
3. Press Auctionator's **Full Scan**. The probe reads the listings when the scan finishes.
4. Type `/fgp price `, shift-click any item to add its link, press Enter.
5. A few hours later (at least 15 minutes), run Full Scan again. The probe compares the two
   scans and prints which items lost stock.
6. Type `/reload` or log out. The results are saved in
   `WTF/Account/<account>/SavedVariables/ForeverGoldPrinter.lua` under `log`.

Commands: `/fgp` (run checks), `/fgp price <item link>`, `/fgp diff`, `/fgp clear`.

## Layout

- `ForeverGoldPrinter/` is the addon folder the game loads.
- `scripts/` holds the link scripts.
