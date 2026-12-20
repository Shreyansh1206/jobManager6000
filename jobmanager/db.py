"""SQLite storage. Every outward action and state change also writes an event."""
import json
import sqlite3
import time
from contextlib import contextmanager

from . import config

SCHEMA = """
CREATE TABLE IF NOT EXISTS jobs(
  id INTEGER PRIMARY KEY, fingerprint TEXT UNIQUE NOT NULL, source TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'posting', url TEXT, company TEXT, title TEXT, location TEXT,
  pay TEXT, description TEXT, contact_email TEXT, posted_at TEXT, found_at REAL NOT NULL,
  status TEXT NOT NULL DEFAULT 'new', filter_reason TEXT, track TEXT, prescore INTEGER DEFAULT 0,
  score INTEGER, why TEXT, red_flags TEXT DEFAULT '[]', unusual TEXT DEFAULT '[]',
  questions TEXT DEFAULT '[]', packet TEXT, skip_reason TEXT, decided_at REAL);
CREATE TABLE IF NOT EXISTS outbox(
  id INTEGER PRIMARY KEY, job_id INTEGER REFERENCES jobs(id), inbound_id INTEGER, channel TEXT NOT NULL,
  to_addr TEXT, subject TEXT, body TEXT NOT NULL, attachment TEXT, warnings TEXT DEFAULT '[]',
  status TEXT NOT NULL DEFAULT 'draft', approved_hash TEXT, message_id TEXT UNIQUE,
  in_reply_to TEXT, error TEXT, created_at REAL NOT NULL, sent_at REAL);
CREATE TABLE IF NOT EXISTS inbound(
  id INTEGER PRIMARY KEY, message_id TEXT UNIQUE, job_id INTEGER, from_addr TEXT, subject TEXT,
  body TEXT, received_at REAL, handled INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS answers(question TEXT PRIMARY KEY, answer TEXT NOT NULL, updated_at REAL);
CREATE TABLE IF NOT EXISTS tasks(
  id INTEGER PRIMARY KEY, kind TEXT NOT NULL, payload TEXT DEFAULT '{}', status TEXT DEFAULT 'queued',
  run_after REAL DEFAULT 0, error TEXT, created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, ts REAL NOT NULL, job_id INTEGER, kind TEXT, detail TEXT);
CREATE TABLE IF NOT EXISTS usage(ts REAL, purpose TEXT, model TEXT, input_tokens INTEGER, output_tokens INTEGER, list_cost REAL);
CREATE TABLE IF NOT EXISTS devices(id INTEGER PRIMARY KEY, name TEXT, token_hash TEXT UNIQUE NOT NULL, created_at REAL, last_seen REAL);
CREATE TABLE IF NOT EXISTS notices(id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, title TEXT, body TEXT, screen TEXT, job_id INTEGER);
CREATE TABLE IF NOT EXISTS role_questions(
  id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL REFERENCES jobs(id), question TEXT NOT NULL, answer TEXT, quote TEXT DEFAULT '',
  sources TEXT DEFAULT '[]', search TEXT, status TEXT NOT NULL DEFAULT 'thinking', tries INTEGER DEFAULT 0, seen INTEGER DEFAULT 0,
  run_after REAL DEFAULT 0, created_at REAL NOT NULL, answered_at REAL);
CREATE TABLE IF NOT EXISTS steps(
  id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL REFERENCES jobs(id), inbound_id INTEGER, outbox_id INTEGER, kind TEXT NOT NULL, title TEXT NOT NULL,
  detail TEXT, due TEXT, url TEXT, reply TEXT, warning TEXT, plan TEXT, status TEXT NOT NULL DEFAULT 'open', reminded INTEGER DEFAULT 0, created_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS additions(
  id INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT DEFAULT '', url TEXT DEFAULT '', company TEXT DEFAULT '', title TEXT DEFAULT '', email TEXT DEFAULT '',
  status TEXT NOT NULL DEFAULT 'reading', note TEXT DEFAULT '', job_id INTEGER, tries INTEGER DEFAULT 0, run_after REAL DEFAULT 0,
  watched_at REAL, told INTEGER DEFAULT 0, created_at REAL NOT NULL, done_at REAL);
CREATE TABLE IF NOT EXISTS companies(key TEXT PRIMARY KEY, name TEXT, info TEXT NOT NULL, researched_at REAL NOT NULL);
CREATE TABLE IF NOT EXISTS state(key TEXT PRIMARY KEY, value TEXT);
"""

ADDED = {"brief": "TEXT", "briefed_at": "REAL", "brief_tries": "INTEGER DEFAULT 0", "facts": "TEXT", "apply_by": "TEXT",
         "stage": "TEXT", "stage_at": "REAL", "stage_note": "TEXT", "nudged": "INTEGER DEFAULT 0"}  # jobs columns newer than the first release


@contextmanager
def connect():
    con = sqlite3.connect(config.data_dir() / "jobs.db", timeout=30)
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA foreign_keys=ON")
    try:
        with con:
            yield con
    finally:
        con.close()


def init():
    with connect() as con:
        con.execute("PRAGMA journal_mode=WAL")
        con.executescript(SCHEMA)
        have = {r["name"] for r in con.execute("PRAGMA table_info(jobs)")}
        for name, kind in ADDED.items():
            if name not in have:
                con.execute(f"ALTER TABLE jobs ADD COLUMN {name} {kind}")
        if "follow_up" not in {r["name"] for r in con.execute("PRAGMA table_info(outbox)")}:
            con.execute("ALTER TABLE outbox ADD COLUMN follow_up INTEGER DEFAULT 0")
        if "claimed_at" not in {r["name"] for r in con.execute("PRAGMA table_info(outbox)")}:
            con.execute("ALTER TABLE outbox ADD COLUMN claimed_at REAL")


def rows(sql, *args):
    with connect() as con:
        return [dict(r) for r in con.execute(sql, args)]


def row(sql, *args):
    found = rows(sql, *args)
    return found[0] if found else None


def run(sql, *args) -> int:
    """Execute a write; returns the number of rows changed."""
    with connect() as con:
        return con.execute(sql, args).rowcount


def insert(table, **values) -> int:
    cols = ",".join(values)
    marks = ",".join("?" * len(values))
    with connect() as con:
        return con.execute(f"INSERT INTO {table}({cols}) VALUES({marks})", tuple(values.values())).lastrowid


def event(kind, detail="", job_id=None):
    insert("events", ts=time.time(), kind=kind, detail=detail, job_id=job_id)


def notify(title, body, screen, job_id=None):
    """Something worth interrupting you for. The phone picks these up and shows them."""
    insert("notices", ts=time.time(), title=title[:80], body=body[:200], screen=screen, job_id=job_id)


def get_state(key, default=None):
    found = row("SELECT value FROM state WHERE key=?", key)
    return json.loads(found["value"]) if found else default


def set_state(key, value):
    run("INSERT INTO state VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, json.dumps(value))


def enqueue(kind, run_after=0.0, **payload) -> None:
    """Queue background work; an identical queued or running task is not duplicated."""
    body = json.dumps(payload, sort_keys=True)
    if not row("SELECT id FROM tasks WHERE kind=? AND payload=? AND status IN('queued','running')", kind, body):
        insert("tasks", kind=kind, payload=body, run_after=run_after, created_at=time.time())
