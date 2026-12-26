#!/usr/bin/env python3
"""Add a second Gmail that is only read for job alerts:  python3 deploy/add-alerts-gmail.py [ubuntu@ADDRESS]

Run it in your own terminal. What you type for the password isn't shown, and goes only to Google, .env and your server.
"""
import getpass
import imaplib
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NAMES = "ALERTS_GMAIL_ADDRESS", "ALERTS_GMAIL_APP_PASSWORD"


def with_account(text, address, password):
    """The .env text with this account in it, everything else unchanged."""
    kept = [line for line in text.splitlines() if line.partition("=")[0].strip() not in NAMES]
    return "\n".join([*kept, f"{NAMES[0]}={address}", f"{NAMES[1]}={password}"]) + "\n"


def main():
    address = input("The other Gmail address: ").strip().lower()
    if not re.fullmatch(r"[^@\s=]+@[^@\s=]+\.[a-z]+", address):
        sys.exit("That doesn't look like an email address.")
    password = "".join(getpass.getpass("Its 16-letter app password (not shown as you type): ").split())
    if not (len(password) == 16 and password.isascii() and password.isalpha()):
        sys.exit("An app password is exactly 16 letters. Never use your normal password here.")
    try:
        with imaplib.IMAP4_SSL("imap.gmail.com", timeout=30) as box:
            box.login(address, password)
            box.select("INBOX", readonly=True)
            _, found = box.uid("search", None, '(FROM "linkedin.com")')
    except imaplib.IMAP4.error:
        sys.exit("Google refused it. Check that the app password was made in this account. Nothing was saved.")
    except OSError as e:
        sys.exit(f"Couldn't reach Gmail ({e}). Check your internet and run this again. Nothing was saved.")
    print(f"Signed in. {len((found[0] or b'').split())} emails from LinkedIn are in that inbox.")
    env, new = ROOT / ".env", ROOT / ".env.new"
    text = with_account(env.read_text() if env.exists() else "", address, password)
    with os.fdopen(os.open(new, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(text)
    new.replace(env)
    if len(sys.argv) > 1:
        print("Saved here. Copying it to your server.")
        for _ in range(3):
            if subprocess.run([ROOT / "deploy/push.sh", sys.argv[1]]).returncode == 0:
                return print("Done. New alerts are picked up within about 10 minutes.")
        sys.exit("It's saved here but didn't reach the server. Run deploy/push.sh with the same address to try again.")
    print("Saved.")


if __name__ == "__main__":
    main()
