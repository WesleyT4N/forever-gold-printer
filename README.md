# forever-gold-printer

Addon to help make gold in WoW: Forever. It builds on
[Auctionator](https://www.curseforge.com/wow/addons/auctionator) (required): Auctionator scans,
buys and posts; this addon finds the opportunities and tracks profit. It never trades by itself.
Every buy and post is your own click.

Status: **first full build (0.1.0)**. Not yet tried in game, so expect rough edges.

What it does:

- **Records prices.** After each Auctionator Full Scan it keeps one small summary per item per
  day (lowest price, quantity listed, how many units left the listings).
- **Finds picks** from the last scan: listed below vendor price, gear worth more disenchanted,
  flips (well under the usual price) and price cycles (near the low end of a swing). Each pick
  shows a "buy up to" price, expected profit and how fast the item sells.
- **Sends picks to Auctionator.** Tick picks, press *Search ticked in Auctionator*, and buy in
  its Shopping tab.
- **Tracks profit.** A ledger and a holdings list built from your auction mail invoices, with a
  sell signal when a holding is up.
- **Advises when selling.** A panel beside Auctionator's Selling tab says whether today's price
  is low, normal or high for the item you clicked.
- **Watchlist** for longer-term buys, and a line in item tooltips with the usual price.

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

## Using it

1. At the auction house, open the **Auctionator** tab and press **Full Scan**. When it finishes,
   chat says how many picks were found.
2. Press the **Gold Printer** button above the auction house window (or type `/fgp`).
3. On **Opportunities**, tick the picks you want (the most profitable ones within your budget
   are ticked for you) and press **Search ticked in Auctionator**. Check the real listings and
   buy there. Only the cheapest listing of each item is known from a scan.
4. Open your mailbox when auction mail arrives. Purchases and sales are logged from the invoices.
5. When selling, click an item in Auctionator's **Selling** tab and read the panel on the right.

Below-vendor and disenchant picks work from the first scan. Flips need 3 earlier days of scans and
price cycles need 7. Sell speed needs two scans less than 36 hours apart.

Commands: `/fgp` (open the window), `/fgp watch <item link>`, `/fgp unwatch <item link>`,
`/fgp ruleset <name>`, `/fgp status`, `/fgp debug`.

Gold limits, thresholds and which strategies run are on the **Settings** tab. Forever has
rulesets instead of realms and the game does not report which one a character is on, so the
ruleset label is a setting too; history is kept per region, ruleset and faction.

## Long-term history

The game keeps 30 days of history by default. To keep more, run the exporter now and then:

    python scripts/export.py

It copies the saved data into `data/gold-printer.sqlite` (needs Python 3, nothing else).
Running it again only adds what is new.

## Tests

    pip install lupa
    python3 tests/run.py

Loads the addon into Lua 5.1 with a simulated game client: ten days of scans, mailbox invoices,
the window and the hand-off to Auctionator.

## Layout

- `ForeverGoldPrinter/` is the addon folder the game loads.
- `scripts/` holds the link scripts and the exporter.
- `tests/` holds the offline test.
