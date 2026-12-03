#!/usr/bin/env bash
# Links this repo's addon folder into your WoW AddOns folder, so the game
# always loads the files straight from your git checkout. Run it once.
# After that, updating is: git pull, then /reload in game.
#
# Usage (macOS or Linux, from the repo root):
#   ./scripts/link-addon.sh "/Applications/World of Warcraft/_forever_/Interface/AddOns"
#
# The AddOns folder is the one that already contains your Auctionator folder.
# If you leave the path out, the script looks under /Applications.

set -euo pipefail

source_dir="$(cd "$(dirname "$0")/.." && pwd)/ForeverGoldPrinter"
addons_path="${1:-}"

if [ -z "$addons_path" ]; then
  found=()
  for dir in "/Applications/World of Warcraft"/*/Interface/AddOns; do
    if [ -d "$dir/Auctionator" ]; then
      found+=("$dir")
    fi
  done
  # This addon is for WoW: Forever, so prefer its folder when several versions have Auctionator.
  for dir in "${found[@]:-}"; do
    if [[ "$dir" == */_forever_/* ]]; then
      found=("$dir")
      break
    fi
  done
  if [ "${#found[@]}" -eq 1 ]; then
    addons_path="${found[0]}"
  elif [ "${#found[@]}" -gt 1 ]; then
    echo "Found Auctionator in more than one game version. Run again with the Forever one as the argument:"
    printf '  %s\n' "${found[@]}"
    exit 1
  else
    echo "Could not find an AddOns folder containing Auctionator. Pass its path as the argument."
    exit 1
  fi
fi

if [ ! -d "$addons_path" ]; then
  echo "AddOns folder not found: $addons_path"
  exit 1
fi

target="$addons_path/ForeverGoldPrinter"
if [ -e "$target" ] || [ -L "$target" ]; then
  echo "Already exists: $target"
  echo "Remove or rename it first if it is an old copy, then run this again."
  exit 1
fi

ln -s "$source_dir" "$target"
echo "Linked $target"
echo "    -> $source_dir"
echo "Start the game (or type /reload) and enable Forever Gold Printer in the AddOns list."
