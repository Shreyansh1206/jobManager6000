"""Checks that a draft keeps your experience in proportion and invents nothing.

Claude sees all of your experience and chooses by what the listing needs. The same rules apply to every item.
"""
import re

MAX_SHARE = 0.5  # no single item may fill more than half of a message


def sentences(text):
    return [s for s in re.split(r"(?<=[.!?])\s+|\n+", text) if s.strip()]


def mentions(item, text):
    return any(re.search(rf"(?<!\w){re.escape(a)}(?!\w)", text, re.I) for a in item["aliases"])


def numbers(text):
    return {n.replace(",", "") for n in re.findall(r"\d[\d,]*(?:\.\d+)?", text)}


def check(body, profile, allowed_text):
    """List every way a draft breaks the rules. Empty means it passed."""
    problems = []
    lines, total = sentences(body), len(body.split())
    for item in profile["evidence"]:
        if sum(len(s.split()) for s in lines if mentions(item, s)) > MAX_SHARE * total:
            problems.append(f"spends more than half the message on {item['name']}")
    unknown = numbers(body) - numbers(allowed_text)
    if unknown:
        problems.append("contains numbers not found in your profile or the listing: " + ", ".join(sorted(unknown)))
    return problems
