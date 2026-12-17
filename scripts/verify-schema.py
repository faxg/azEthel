#!/usr/bin/env python3
"""Verify the database is at every migration head shipped in the release image."""

import sys
from pathlib import Path

import psycopg
from alembic.config import Config
from alembic.script import ScriptDirectory


def main():
    if len(sys.argv) != 2:
        print("Usage: verify-schema.py <alembic.ini>", file=sys.stderr)
        return 2
    try:
        heads = set(ScriptDirectory.from_config(Config(sys.argv[1])).get_heads())
        with psycopg.connect(Path("/mnt/credentials/database-url").read_text().strip(), connect_timeout=10) as connection:
            versions = {row[0] for row in connection.execute("SELECT version_num FROM alembic_version")}
        if not heads or heads != versions:
            print("Database migration heads do not match the release image.", file=sys.stderr)
            return 1
    except (OSError, psycopg.Error) as error:
        print(f"Could not verify schema heads ({type(error).__name__}).", file=sys.stderr)
        return 1
    print("Verified schema heads: " + ", ".join(sorted(heads)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
