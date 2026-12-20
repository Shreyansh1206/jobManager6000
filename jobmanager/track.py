"""Where each application stands after you've applied: from emails the server can see, replies you paste, or your own word."""
import re
import time

from . import db, draft

STAGES = {"applied": "Applied", "received": "Application received", "task": "Task or test to do", "interview": "Interview", "waiting": "Waiting for their answer",
          "offer": "Offer", "rejected": "Turned down"}
HIRING_MAIL = ("ashbyhq.com", "lever.co", "greenhouse.io", "greenhouse-mail.io")  # send updates on behalf of companies
JOB_SITES = ("internshala.com", "unstop.com")  # you apply on these, and they write about every application; the company is often only named inside
LEGAL = re.compile(r"\b(private|pvt|public|limited|ltd|llp|llc|inc|incorporated|corporation|corp|co|opc|gmbh)\b")
OPEN = "status IN('applied','in conversation')"
QUIET_DAYS = 10


def set_stage(job_id, stage, note=""):
    db.run("UPDATE jobs SET stage=?, stage_at=?, stage_note=?, nudged=0 WHERE id=?", stage, time.time(), note[:300], job_id)
    db.event("status", STAGES[stage] + (f": {note[:200]}" if note else ""), job_id)


def settle(job_id):
    """Once everything a company asked for is done, the next move is theirs."""
    j = db.row("SELECT stage FROM jobs WHERE id=?", job_id)
    if db.row("SELECT 1 x FROM steps WHERE job_id=? AND status='open'", job_id):
        return
    if j["stage"] == "task" or (j["stage"] == "interview" and db.row("SELECT 1 x FROM steps WHERE job_id=? AND kind='interview' AND status='done'", job_id)):
        set_stage(job_id, "waiting")


def started(job_id):
    """Called when an application goes out. Keeps a later stage that's already known."""
    if db.row("SELECT 1 x FROM jobs WHERE id=? AND stage IS NULL", job_id):
        set_stage(job_id, "applied")


def words(text):
    return f" {re.sub(r'[^a-z0-9]+', ' ', (text or '').lower()).strip()} "


def core(company):
    """The name people use: "Mariox Software Private Limited" is written as "Mariox Software"."""
    return words(LEGAL.sub(" ", words(company)))


def site_of(sender):
    return next((d for d in JOB_SITES if sender.endswith(("@" + d, "." + d))), None)


def open_jobs(which=OPEN):
    return db.rows(f"SELECT id, company, title, url FROM jobs WHERE {which} AND COALESCE(stage_at, decided_at, found_at)>? ORDER BY id DESC LIMIT 60", time.time() - 150 * 86400)


def names(shortest=4):
    return sorted(n for n in {core(j["company"]).strip() for j in open_jobs()} if len(n) >= shortest)


def searches():
    """Inbox searches that find news about your applications."""
    return [f'{part} "{n}"' for n in names() for part in ("SUBJECT", "FROM")] + ([f'FROM "{d}"' for d in HIRING_MAIL] if open_jobs() else [])


def sites():
    """Hiring systems and job sites worth watching, given what you've applied to."""
    urls = " ".join(j["url"] or "" for j in open_jobs("status IN('applied','in conversation','doing myself','preparing')"))
    return (list(HIRING_MAIL) if open_jobs() else []) + [d for d in JOB_SITES if d in urls]


def noticed(sender, name, subject, body):
    """An email that may be about an application. Claude reads it later, as a task."""
    if site := site_of(sender):  # Claude tells news from adverts, and works out which application it's about
        jobs = [j for j in open_jobs("status IN('applied','in conversation','doing myself','preparing')") if site in (j["url"] or "")]
        if jobs:
            db.enqueue("track", job_ids=[j["id"] for j in jobs], text=f"From: {name} <{sender}>\nSubject: {subject}\n\n{body[:11000]}", site=site)
        return
    jobs = open_jobs()
    if not any(sender.endswith(("@" + d, "." + d)) for d in HIRING_MAIL):
        about = words(f"{name} {subject}")
        jobs = [j for j in jobs if core(j["company"]) in about and len(core(j["company"])) >= 6]
    if jobs:
        db.enqueue("track", job_ids=[j["id"] for j in jobs], text=f"From: {name} <{sender}>\nSubject: {subject}\n\n{body[:6000]}")


def nudge():
    """Applications that have gone quiet, once each. Where there's an address, a follow-up is drafted for you."""
    due = db.rows(f"SELECT * FROM jobs WHERE {OPEN} AND stage IN('applied','received','waiting') AND nudged=0 AND stage_at<? "
                  "AND NOT EXISTS(SELECT 1 FROM steps WHERE job_id=jobs.id AND status='open')", time.time() - QUIET_DAYS * 86400)
    for j in due:
        db.run("UPDATE jobs SET nudged=1 WHERE id=?", j["id"])
        if draft.address(j):
            db.enqueue("follow_up", job_id=j["id"])
    if len(due) == 1:
        db.notify(f"No news from {due[0]['company']}", f"It's been {QUIET_DAYS} days. Heard anything? Open the role to add an update or check the follow-up.", "roles", due[0]["id"])
    elif due:
        db.notify(f"No news from {len(due)} companies", ", ".join(j["company"] for j in due[:5]) + f". It's been {QUIET_DAYS} days.", "roles")
