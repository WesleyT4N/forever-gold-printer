#!/usr/bin/env python3
"""Copy the addon's saved data into a local SQLite database.

The game only keeps a rolling window of price history (30 days by default).
Run this now and then, with the game closed or after a /reload, and the
database keeps everything for as long as you like.

    python scripts/export.py
    python scripts/export.py --file "D:\\World of Warcraft\\_forever_\\WTF\\Account\\NAME\\SavedVariables\\ForeverGoldPrinter.lua"
    python scripts/export.py --db my-prices.sqlite

Needs Python 3.8 or newer and nothing else. It only reads the saved file.
Running it again is safe: rows are updated in place, never duplicated.
"""
import argparse
import datetime
import glob
import os
import sqlite3
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DB = os.path.join(REPO, "data", "gold-printer.sqlite")
SEARCH_ROOTS = [
    r"C:\Program Files (x86)\World of Warcraft",
    r"C:\Program Files\World of Warcraft",
    r"D:\World of Warcraft",
    r"E:\World of Warcraft",
    "/Applications/World of Warcraft",
    os.path.expanduser("~/Games/World of Warcraft"),
]


class LuaParser:
    """Reads the table literal the game writes to a SavedVariables file."""

    def __init__(self, text):
        self.text = text
        self.pos = 0

    def skip(self):
        text = self.text
        while self.pos < len(text):
            char = text[self.pos]
            if char in " \t\r\n,;":
                self.pos += 1
            elif text.startswith("--", self.pos):
                end = text.find("\n", self.pos)
                self.pos = len(text) if end < 0 else end
            else:
                break

    def value(self):
        self.skip()
        text = self.text
        char = text[self.pos]
        if char == "{":
            return self.table()
        if char in "\"'":
            return self.string()
        for word, result in (("true", True), ("false", False), ("nil", None)):
            if text.startswith(word, self.pos):
                self.pos += len(word)
                return result
        start = self.pos
        while self.pos < len(text) and text[self.pos] in "+-0123456789.eExXabcdefABCDEF":
            self.pos += 1
        token = text[start:self.pos]
        if not token:
            raise ValueError(f"unexpected character {char!r} at {start}")
        try:
            return int(token, 0)
        except ValueError:
            return float(token)

    def string(self):
        text = self.text
        quote = text[self.pos]
        self.pos += 1
        parts = []
        escapes = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "\n": "\n"}
        while text[self.pos] != quote:
            char = text[self.pos]
            if char == "\\":
                self.pos += 1
                char = text[self.pos]
                if char.isdigit():
                    digits = char
                    while len(digits) < 3 and text[self.pos + 1].isdigit():
                        self.pos += 1
                        digits += text[self.pos]
                    parts.append(chr(int(digits)))
                else:
                    parts.append(escapes.get(char, char))
            else:
                parts.append(char)
            self.pos += 1
        self.pos += 1
        raw = "".join(parts)
        try:  # the file is UTF-8; decimal escapes are single bytes
            return raw.encode("latin-1").decode("utf-8")
        except (UnicodeEncodeError, UnicodeDecodeError):
            return raw

    def table(self):
        text = self.text
        self.pos += 1
        result = {}
        index = 1
        while True:
            self.skip()
            if text[self.pos] == "}":
                self.pos += 1
                return result
            if text[self.pos] == "[":
                self.pos += 1
                key = self.value()
                self.skip()
                assert text[self.pos] == "]", f"expected ] at {self.pos}"
                self.pos += 1
                self.skip()
                assert text[self.pos] == "=", f"expected = at {self.pos}"
                self.pos += 1
                result[key] = self.value()
            else:
                # a bare name key (name = value) or a list item
                start = self.pos
                while self.pos < len(text) and (text[self.pos].isalnum() or text[self.pos] == "_"):
                    self.pos += 1
                name = text[start:self.pos]
                self.skip()
                if name and not name[0].isdigit() and name not in ("true", "false", "nil") and text[self.pos] == "=":
                    self.pos += 1
                    result[name] = self.value()
                else:
                    self.pos = start
                    result[index] = self.value()
                    index += 1


def load_saved_variables(path):
    with open(path, encoding="utf-8", errors="surrogateescape") as handle:
        text = handle.read()
    marker = "ForeverGoldPrinterDB"
    start = text.find(marker)
    if start < 0:
        raise SystemExit(f"{path} has no {marker} in it. Has the addon run and the game been reloaded?")
    parser = LuaParser(text)
    parser.pos = text.index("=", start) + 1
    return parser.value()


def find_saved_file():
    found = []
    for root in SEARCH_ROOTS:
        pattern = os.path.join(root, "_forever_", "WTF", "Account", "*", "SavedVariables", "ForeverGoldPrinter.lua")
        found.extend(glob.glob(pattern))
    if not found:
        raise SystemExit(
            "Could not find ForeverGoldPrinter.lua. Pass it with --file. It is in your game folder under\n"
            "_forever_/WTF/Account/<account>/SavedVariables/ForeverGoldPrinter.lua"
        )
    return max(found, key=os.path.getmtime)


SCHEMA = """
CREATE TABLE IF NOT EXISTS items (
  item_id INTEGER PRIMARY KEY, name TEXT, vendor_price INTEGER, quality INTEGER, class_id INTEGER
);
CREATE TABLE IF NOT EXISTS prices (
  market TEXT, item_id INTEGER, day INTEGER, date TEXT,
  price INTEGER,      -- mean of the lowest price over the day's scans, copper; 0 = none listed
  quantity INTEGER,   -- listed at the day's last scan
  turnover INTEGER,   -- units that left the listings between scans (sales + expiries + cancels)
  scans INTEGER,
  PRIMARY KEY (market, item_id, day)
);
CREATE TABLE IF NOT EXISTS ledger (
  market TEXT, time INTEGER, kind TEXT, name TEXT, item_id INTEGER, quantity INTEGER,
  amount INTEGER,     -- copper; negative = spent
  seq INTEGER,        -- position among entries with the same time
  PRIMARY KEY (market, time, kind, name, seq)
);
CREATE TABLE IF NOT EXISTS exports (time TEXT, source TEXT, price_rows INTEGER, ledger_rows INTEGER);
CREATE VIEW IF NOT EXISTS price_history AS
  SELECT p.market, p.date, i.name, p.item_id, p.price / 10000.0 AS gold, p.quantity, p.turnover, p.scans
  FROM prices p LEFT JOIN items i USING (item_id);
"""


def export(data, db_path, source):
    os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
    connection = sqlite3.connect(db_path)
    connection.executescript(SCHEMA)
    for item_id, packed in (data.get("items") or {}).items():
        parts = str(packed).split(";", 3)
        if len(parts) == 4:
            connection.execute(
                "INSERT OR REPLACE INTO items VALUES (?, ?, ?, ?, ?)",
                (int(item_id), parts[3], int(parts[0]), int(parts[1]), int(parts[2])),
            )
    price_rows = ledger_rows = 0
    epoch = datetime.date(1970, 1, 1)
    for market, content in (data.get("markets") or {}).items():
        for item_id, history in (content.get("history") or {}).items():
            for entry in str(history).split(";"):
                fields = entry.split(":")
                if len(fields) != 5:
                    continue
                day, price, quantity, turnover, scans = (int(field) for field in fields)
                connection.execute(
                    "INSERT OR REPLACE INTO prices VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    (market, int(item_id), day, (epoch + datetime.timedelta(days=day)).isoformat(),
                     price, quantity, turnover, scans),
                )
                price_rows += 1
        counts = {}
        ledger = content.get("ledger") or {}
        for index in sorted(key for key in ledger if isinstance(key, int)):
            entry = ledger[index]
            key = (entry.get("t"), entry.get("kind"), entry.get("name"))
            counts[key] = counts.get(key, 0) + 1
            connection.execute(
                "INSERT OR REPLACE INTO ledger VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (market, entry.get("t"), entry.get("kind"), entry.get("name"), entry.get("id"),
                 entry.get("qty"), entry.get("amount"), counts[key]),
            )
            ledger_rows += 1
    connection.execute(
        "INSERT INTO exports VALUES (?, ?, ?, ?)",
        (datetime.datetime.now().isoformat(timespec="seconds"), source, price_rows, ledger_rows),
    )
    connection.commit()
    total = connection.execute("SELECT COUNT(*), COUNT(DISTINCT date) FROM prices").fetchone()
    connection.close()
    return price_rows, ledger_rows, total


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--file", help="path to SavedVariables/ForeverGoldPrinter.lua")
    parser.add_argument("--db", default=DEFAULT_DB, help=f"SQLite file to write (default: {DEFAULT_DB})")
    arguments = parser.parse_args()
    source = arguments.file or find_saved_file()
    data = load_saved_variables(source)
    price_rows, ledger_rows, total = export(data, arguments.db, source)
    print(f"Read {source}")
    print(f"Wrote {price_rows} daily prices and {ledger_rows} ledger entries to {arguments.db}")
    print(f"The database now holds {total[0]} daily prices over {total[1]} days.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
