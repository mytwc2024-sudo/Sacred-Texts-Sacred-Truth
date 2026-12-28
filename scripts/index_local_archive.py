"""Build or search a private SQLite inventory of an AKST archive.

Build: python index_local_archive.py build ARCHIVE_PATH CATALOG.sqlite
Search: python index_local_archive.py search CATALOG.sqlite "title or path"
"""
import argparse
from contextlib import closing
from html.parser import HTMLParser
import os
from pathlib import Path
import re
import sqlite3
from tempfile import TemporaryDirectory

SUPPORTED = {".htm", ".html", ".xhtml", ".pdf", ".epub", ".txt", ".md", ".xml"}


class DocumentTitle(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.inside_title = False
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag == "title":
            self.inside_title = True

    def handle_endtag(self, tag):
        if tag == "title":
            self.inside_title = False

    def handle_data(self, data):
        if self.inside_title:
            self.parts.append(data)


def get_title(path):
    if path.suffix.lower() in {".htm", ".html", ".xhtml"}:
        parser = DocumentTitle()
        with path.open("rb") as source:
            parser.feed(source.read(32_768).decode("utf-8", errors="replace"))
        title = " ".join("".join(parser.parts).split())
        if title:
            return title[:500]
    return path.stem


def raise_scan_error(error):
    raise error


def build(root, output):
    root = root.resolve(strict=True)
    output = output.resolve()
    if not root.is_dir():
        raise ValueError("Archive path must be a directory")
    if output.suffix.lower() != ".sqlite" or output.is_relative_to(root):
        raise ValueError("Choose a .sqlite catalog outside the archive")
    if output.exists():
        raise FileExistsError(f"Catalog already exists: {output}")
    count = 0
    with TemporaryDirectory(prefix=".akst-", dir=output.parent) as temp:
        staging = Path(temp) / "catalog.sqlite"
        with closing(sqlite3.connect(staging)) as db, db:
            db.execute("CREATE TABLE archive(root TEXT NOT NULL)")
            db.execute("INSERT INTO archive VALUES (?)", (str(root),))
            db.execute("CREATE VIRTUAL TABLE works USING fts5(title, path, format, bytes UNINDEXED)")
            for directory, _, files in os.walk(root, onerror=raise_scan_error):
                for name in sorted(files):
                    source = Path(directory) / name
                    suffix = source.suffix.lower()
                    if suffix not in SUPPORTED or source.is_symlink() or not source.is_file():
                        continue
                    db.execute("INSERT INTO works VALUES (?, ?, ?, ?)", (
                        get_title(source), source.relative_to(root).as_posix(),
                        suffix[1:], source.stat().st_size,
                    ))
                    count += 1
        # Publish the completed index without overwriting an existing file.
        output.hardlink_to(staging)
    return count


def search(output, query, limit):
    tokens = re.findall(r"[^\W_]+", query)
    if not tokens:
        raise ValueError("Enter a title or path with searchable characters")
    if not 1 <= limit <= 100:
        raise ValueError("Limit must be between 1 and 100")
    expression = " AND ".join(f'"{token}"*' for token in tokens)
    with closing(sqlite3.connect(output.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        return db.execute(
            "SELECT title, path, format, bytes FROM works WHERE works MATCH ?"
            " ORDER BY rank, path LIMIT ?", (expression, limit)
        ).fetchall()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    index = commands.add_parser("build")
    index.add_argument("archive", type=Path)
    index.add_argument("catalog", type=Path)
    lookup = commands.add_parser("search")
    lookup.add_argument("catalog", type=Path)
    lookup.add_argument("query")
    lookup.add_argument("--limit", type=int, default=20)
    args = parser.parse_args()
    try:
        if args.command == "build":
            print(f"Indexed {build(args.archive, args.catalog)} local files.")
            return
        results = search(args.catalog, args.query, args.limit)
        for title, path, kind, size in results:
            print(f"{title} · {kind.upper()} · {size:,} bytes\n  {path}")
        if not results:
            print("No catalog matches.")
    except (ValueError, OSError, sqlite3.Error) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
