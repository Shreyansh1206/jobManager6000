"""Every decision you can make. The dashboard and the phone app both go through here, so the same rules apply."""
import hashlib
import json
import time
import uuid

from . import ask, config, db, draft, llm, mail, rank, sources, track


class Refused(ValueError):
    """The action isn't allowed. The text is shown to you."""


class Missing(LookupError):
    pass


def need(table, item_id):
    found = db.row(f"SELECT * FROM {table} WHERE id=?", item_id)  # table is always a literal in this package
    if not found:
        raise Missing("Not found")
    return found


def decide(job_id, action, note=""):
    j = need("jobs", job_id)
    if action in ("email", "dm"):
        if action == "email" and not j["contact_email"]:
            raise Refused("No contact email is known for this one")
        status, said = "preparing", "You asked for an email draft" if action == "email" else "You asked for a DM draft"
        db.enqueue("message", job_id=job_id, instruction=note, channel=action)
    elif action == "follow_up":
        db.enqueue("follow_up", job_id=job_id, instruction=note)
        db.event("decision", "You asked for a follow-up", job_id)
        return
    elif action == "prepare":
        status, said = "preparing", "You asked for the application to be prepared"
        db.enqueue("packet", job_id=job_id)
    else:
        choices = {"self": ("doing myself", "You're handling this one"), "skip": ("skipped", "You skipped it"),
                   "applied": ("applied", "You marked it as applied"), "new": ("new", "You moved it back to the list")}
        if action not in choices:
            raise Refused("Unknown choice")
        status, said = choices[action]
    db.run("UPDATE jobs SET status=?, decided_at=?, skip_reason=? WHERE id=?", status, time.time(), note if action == "skip" else None, job_id)
    if status == "applied":
        track.started(job_id)
    elif status in ("new", "skipped"):
        db.run("UPDATE jobs SET stage=NULL, stage_at=NULL, stage_note=NULL WHERE id=?", job_id)
    db.event("decision", said + (f": {note}" if note else ""), job_id)


def set_stage(job_id, stage, note=""):
    """Your own word on where an application stands."""
    need("jobs", job_id)
    if stage not in track.STAGES:
        raise Refused("Unknown status")
    db.run("UPDATE jobs SET status='applied' WHERE id=? AND status!='in conversation'", job_id)
    track.set_stage(job_id, stage, note.strip())


def update(job_id, text):
    """Something you say about an application: what happened, or what to do next."""
    need("jobs", job_id)
    if not text.strip():
        raise Refused("Say what happened first")
    db.event("update", f"You said: {text.strip()[:300]}", job_id)
    db.enqueue("next", job_ids=[job_id], text=text.strip()[:12000], quiet=True, who="student")


def step(step_id, action):
    s = need("steps", step_id)
    if action == "draft":
        db.enqueue("step_reply", step_id=step_id)
    elif action in ("done", "drop", "open"):
        db.run("UPDATE steps SET status=? WHERE id=?", {"done": "done", "drop": "dropped", "open": "open"}[action], step_id)
        if action != "open":
            db.event("step", f"{'Done' if action == 'done' else 'Not needed'}: {s['title']}", s["job_id"])
            track.settle(s["job_id"])
    else:
        raise Refused("Unknown choice")


def set_contact(job_id, email):
    need("jobs", job_id)
    if not sources.EMAIL.fullmatch(email.strip()):
        raise Refused("That isn't a valid email address")
    db.run("UPDATE jobs SET contact_email=? WHERE id=?", email.strip(), job_id)


def ask_about(job_id, question):
    """Put a question about a role to Claude. Nothing is sent to the company."""
    need("jobs", job_id)
    if not question.strip():
        raise Refused("Type a question first")
    return ask.ask(job_id, question)


def save_answer(job_id, question, answer):
    """Save your answer for this and every later form that asks the same thing."""
    j = need("jobs", job_id)
    db.run("INSERT INTO answers VALUES(?,?,?) ON CONFLICT(question) DO UPDATE SET answer=excluded.answer, updated_at=excluded.updated_at",
           question, answer, time.time())
    packet = json.loads(j["packet"] or "{}")
    for a in packet.get("answers", []):
        if a["question"] == question:
            a.update(answer=answer, needs_student=False)
    if packet:
        db.run("UPDATE jobs SET packet=? WHERE id=?", json.dumps(packet), job_id)


def add(company, title, text, url="", email="", location="", pay="", facts=None):
    """Put a role you found on the list. Returns its id and whether it's new."""
    email = email or sources.find_email(text)
    item = sources.job("added by you", url, company, title, location, text)
    fp = rank.fingerprint(item)
    known = db.row("SELECT id FROM jobs WHERE fingerprint=?", fp)
    if known:
        return known["id"], False
    job_id = db.insert("jobs", fingerprint=fp, source="added by you", facts=json.dumps(facts) if facts else None, apply_by=(facts or {}).get("apply_by"), kind="posting" if rank.INTERN.search(title + " " + text) else "lead",
                       url=url, company=company.strip(), title=title.strip(), location=location, pay=pay, description=text[:30000], contact_email=email,
                       found_at=time.time(), track=rank.track_of(title, text) or "sde", prescore=100,
                       unusual=json.dumps([m.group(0).strip()[:250] for m in rank.UNUSUAL.finditer(text)][:4]))
    db.event("added", "You added this", job_id)
    db.enqueue("score")
    return job_id, True


def message(outbox_id, action, to_addr="", subject="", body=""):
    """Returns the finished email when a device is about to send it."""
    m = need("outbox", outbox_id)
    if action == "discard":
        db.run("UPDATE outbox SET status='discarded' WHERE id=? AND status IN('draft','failed','unknown')", outbox_id)
    elif action == "retry":
        db.run("UPDATE outbox SET status='draft', error=NULL, message_id=NULL WHERE id=? AND status='failed'", outbox_id)
    elif action not in ("save", "send", "send_here", "hand_over", "sent_by_me"):
        raise Refused("Unknown choice")
    else:
        # What gets approved is exactly the text on your screen.
        if not db.run("UPDATE outbox SET to_addr=?, subject=?, body=? WHERE id=? AND status='draft'",
                      to_addr.strip() or None, subject, body.replace("\r\n", "\n"), outbox_id):
            raise Refused("This message is no longer a draft")
        if action == "send":
            mail.approve(outbox_id)
        elif action == "send_here":
            return mail.release(need("outbox", outbox_id))
        elif action == "hand_over":
            mail.hand_over(need("outbox", outbox_id))
        elif action == "sent_by_me":
            mail.went_out(m)
            db.event("sent", f"You sent the {m['channel']} yourself", m["job_id"])
    return None


def revise(outbox_id, instruction, to_addr, subject, body):
    """Claude corrects the text on your screen as you ask. It stays a draft."""
    if not instruction.strip():
        raise Refused("Say what to change first")
    if not body.strip():
        raise Refused("The message is empty")
    message(outbox_id, "save", to_addr, subject, body)
    return corrected(draft.revise, outbox_id, instruction)


def revise_packet(job_id, instruction="", undo=False):
    """Claude corrects a prepared application as you ask, or the last correction is taken back."""
    packet = json.loads(need("jobs", job_id)["packet"] or "null")
    if not packet:
        raise Refused("Nothing has been prepared for this role yet")
    if undo:
        if not packet.get("before"):
            raise Refused("There's nothing to undo")
        return draft.undo_packet(job_id)
    if not instruction.strip():
        raise Refused("Say what to change first")
    return corrected(draft.revise_packet, job_id, instruction)


def corrected(correct, item_id, instruction):
    try:
        note = correct(item_id, instruction.strip())
    except llm.LimitReached as e:
        raise Refused("Claude's usage limit is reached for now. Your draft is unchanged") from e
    except llm.LLMError as e:
        raise Refused("Claude couldn't make the correction just now. Your draft is unchanged") from e
    if note is None or note is False:
        raise Refused("This draft changed in the meantime, so the correction wasn't used")
    return note


def respond(inbound_id, action, text=""):
    need("inbound", inbound_id)
    if action == "done":
        db.run("UPDATE inbound SET handled=1 WHERE id=?", inbound_id)
    elif action not in ("draft", "exact"):
        raise Refused("Unknown choice")
    elif not text.strip():
        raise Refused("Write your reply or instruction first")
    elif action == "draft":
        db.enqueue("reply", inbound_id=inbound_id, instruction=text)
    else:
        outbox_id = draft.reply(inbound_id, text.replace("\r\n", "\n"))
        if not mail.from_phone():
            mail.approve(outbox_id)
        return outbox_id
    return None


def add_reply(job_id, text):
    """A reply that reached a mailbox this app can't read, such as your college one."""
    j = need("jobs", job_id)
    if not text.strip():
        raise Refused("Paste their reply first")
    last = db.row("SELECT to_addr, subject FROM outbox WHERE job_id=? AND channel='email' AND status='sent' ORDER BY id DESC LIMIT 1", job_id) or {}
    mine = {config.profile()["identity"]["email"].lower(), config.secret("GMAIL_ADDRESS").lower()}
    found = next((a for a in sources.EMAIL.findall(text) if a.lower() not in mine), None)
    inbound_id = db.insert("inbound", message_id=f"pasted-{uuid.uuid4()}", job_id=job_id, from_addr=last.get("to_addr") or j["contact_email"] or found,
                           subject=last.get("subject") or f"{j['title']}", body=text.strip()[:20000], received_at=time.time())
    db.run("UPDATE jobs SET status='in conversation' WHERE id=?", job_id)
    db.event("reply received", "You added their reply", job_id)
    track.started(job_id)
    db.enqueue("next", job_ids=[job_id], text=text.strip()[:12000], quiet=True, inbound_id=inbound_id)
    return inbound_id


def publish(version, sha256):
    """Offer a new build of the phone app. The file must already be in data/app."""
    name, _, build = version.partition("+")
    path = config.data_dir() / "app" / f"{sha256}.apk"
    if not build.isdigit() or not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != sha256:
        raise Refused("That build is missing, damaged or has no build number")
    db.set_state("app", {"version": name, "build": int(build), "sha256": sha256})
    db.notify("App update ready", f"Open Job Manager to install version {name}.", "roles")


def control(action):
    if action == "pause":
        db.set_state("paused", True)
        db.event("paused", "Sending paused")
    elif action == "resume":
        db.set_state("paused", False)
        db.event("resumed", "Sending resumed")
    elif action == "test_notice":
        db.notify("Notifications work", "You'll hear about replies and strong matches here.", "report")
    elif action == "search":
        db.enqueue("search")
    else:
        raise Refused("Unknown choice")
