"""Email: prepares only what you approved, and reads your inboxes without changing them.

The server reads your Gmail itself. Your college mailbox is signed in to on your phone and computer only: they send
the finished email, and pass on the emails that match your applications. The college password never comes here.
"""
import base64
import email
import email.policy
import hashlib
import imaplib
import re
import smtplib
import threading
import time
from datetime import datetime, timedelta, timezone
from email.header import decode_header, make_header
from email.message import EmailMessage
from email.utils import formatdate, make_msgid, parseaddr, parsedate_to_datetime
from urllib.parse import parse_qs, unquote, urlsplit

from bs4 import BeautifulSoup

from . import config, db, rank, sources, track

JOB_LINK = re.compile(r"linkedin\.com/(comm/)?jobs/view|unstop\.com/(internships?|jobs?|o)/|internshala\.com/(internship|job)/detail|"
                      r"wellfound\.com/jobs|indeed\.com/(viewjob|rc/clk)|cutshort\.io/job|instahyre\.com/job", re.I)

MAX_EMAIL = 1_000_000  # bytes; the text comes before any attachments
taking = threading.Lock()


class NotAllowed(ValueError):
    """A safety rule refused this send. The text is shown to you."""


def digest(m):
    parts = (m["to_addr"], m["subject"], m["body"], m["attachment"], m["in_reply_to"])
    return hashlib.sha256(repr(parts).encode()).hexdigest()


def from_phone():
    """Whether you send emails yourself, from the mail app on your phone."""
    return config.settings()["email"]["send_from"] == "phone"


def sent_today():
    return db.row("SELECT COUNT(*) n FROM outbox WHERE status='sent' AND sent_at>?", time.time() - 86400)["n"]


def check(m):
    """The rules every email has to pass, whoever sends it."""
    if m["status"] != "draft" or m["channel"] != "email":
        raise NotAllowed("Only an email draft can be sent")
    if "[[" in m["subject"] + m["body"]:
        raise NotAllowed("Fill in the [[placeholders]] first")
    if not sources.EMAIL.fullmatch(m["to_addr"] or ""):
        raise NotAllowed("The recipient address isn't valid")
    if not m["inbound_id"] and not m["follow_up"] and db.row("SELECT 1 x FROM outbox WHERE lower(to_addr)=lower(?) AND status IN('approved','sending','sent','unknown')", m["to_addr"]):
        raise NotAllowed("You've already contacted this address")


def hand_over(m):
    """Check an email before it opens in your own mail app. It stays a draft until you say it was sent."""
    check(m)
    if db.get_state("paused", False):
        raise NotAllowed("Sending is paused. Resume it under Report first")
    if sent_today() >= config.settings()["email"]["daily_cap"]:
        raise NotAllowed("You've reached today's limit on emails. Try again tomorrow")


def approve(outbox_id):
    """Record your approval of this exact text. Any later edit cancels it."""
    m = db.row("SELECT * FROM outbox WHERE id=?", outbox_id)
    if from_phone():
        raise NotAllowed("Emails now go out from the mail app on your phone. Update Job Manager and open this draft there")
    if not config.mail_ready():
        raise NotAllowed("Gmail isn't connected yet. Add your app password to .env first")
    check(m)
    if not db.run("UPDATE outbox SET status='approved', approved_hash=? WHERE id=? AND status='draft'", digest(m), outbox_id):
        raise NotAllowed("This draft was already handled")
    db.event("approved", f"You approved message #{outbox_id} to {m['to_addr']}", m["job_id"])
    db.enqueue("send", outbox_id=outbox_id)


def send(outbox_id):
    m = db.row("SELECT * FROM outbox WHERE id=?", outbox_id)
    if m["status"] != "approved":
        return
    if digest(m) != m["approved_hash"]:
        db.run("UPDATE outbox SET status='draft', approved_hash=NULL WHERE id=?", outbox_id)
        raise NotAllowed("The text changed after approval, so it went back to drafts")
    if sent_today() >= config.settings()["email"]["daily_cap"]:
        db.enqueue("send", run_after=time.time() + 3600, outbox_id=outbox_id, after_cap=int(time.time() // 3600))
        return
    msg = written(m, config.secret("GMAIL_ADDRESS"))
    message_id = msg["Message-ID"]
    # Claimed before sending: after a crash it is never sent twice.
    if not db.run("UPDATE outbox SET status='sending', message_id=? WHERE id=? AND status='approved'", message_id, outbox_id):
        return
    handed_over = False
    try:
        with smtplib.SMTP_SSL("smtp.gmail.com", 465, timeout=60) as smtp:
            smtp.login(config.secret("GMAIL_ADDRESS"), config.mail_password())
            handed_over = True
            smtp.send_message(msg)
    except (smtplib.SMTPException, OSError) as e:
        certain = not handed_over or isinstance(e, (smtplib.SMTPRecipientsRefused, smtplib.SMTPSenderRefused, smtplib.SMTPDataError))
        db.run("UPDATE outbox SET status=?, error=? WHERE id=?", "failed" if certain else "unknown", str(e)[:300], outbox_id)
        db.event("send failed", f"Message #{outbox_id}: {str(e)[:200]}", m["job_id"])
        db.notify("Couldn't send your email" if certain else "Your email may not have gone out", f"To {m['to_addr']}. Open Drafts to check.", "drafts")
        return
    went_out(m)
    db.event("sent", f"Message #{outbox_id} to {m['to_addr']}: {m['subject']}", m["job_id"])


def written(m, sender):
    """The finished email, with your resume if it's attached."""
    msg = EmailMessage(policy=email.policy.SMTP.clone(cte_type="7bit"))
    msg["From"] = f"{config.profile()['identity']['name']} <{sender}>"
    msg["To"], msg["Subject"] = m["to_addr"], re.sub(r"[\r\n]+", " ", m["subject"])
    msg["Date"], msg["Message-ID"] = formatdate(), make_msgid(domain=sender.split("@")[1])
    if m["in_reply_to"]:
        msg["In-Reply-To"] = msg["References"] = re.sub(r"\s+", "", m["in_reply_to"])
    msg.set_content(m["body"])
    if m["attachment"]:
        pdf = config.ROOT / m["attachment"]
        msg.add_attachment(pdf.read_bytes(), maintype="application", subtype="pdf", filename=resume_name())
    return msg


def release(m):
    """Give the device you're holding the finished email to send from your college address. It can only be taken once."""
    hand_over(m)
    msg = written(m, college())
    raw = msg.as_bytes()
    if not db.run("UPDATE outbox SET status='sending', message_id=?, claimed_at=?, error=NULL WHERE id=? AND status='draft'", msg["Message-ID"], time.time(), m["id"]):
        raise NotAllowed("This draft was already handled")
    db.event("approved", f"You approved message #{m['id']} to {m['to_addr']}", m["job_id"])
    return {"raw": base64.b64encode(raw).decode(), "from": college(), "to": m["to_addr"]}


def reported(m, result, error=""):
    """What became of an email a device sent. Anything short of certain is left for you to check."""
    if result == "sent":
        if m["status"] in ("sending", "unknown"):
            db.run("UPDATE outbox SET error=NULL WHERE id=?", m["id"])
            went_out(m)
            db.event("sent", f"Message #{m['id']} to {m['to_addr']}: {m['subject']}", m["job_id"])
        elif m["status"] != "sent":
            raise NotAllowed("This message wasn't being sent")
    elif result == "not_sent":
        db.run("UPDATE outbox SET status='draft', error=? WHERE id=? AND status='sending'", f"It wasn't sent: {error}"[:300], m["id"])
    else:
        db.run("UPDATE outbox SET status='unknown', error=? WHERE id=? AND status='sending'", "The connection dropped while sending. Check your Sent folder.", m["id"])


def stalled():
    """Emails a device took and never reported on."""
    for m in db.rows("SELECT * FROM outbox WHERE status='sending' AND claimed_at<?", time.time() - 600):
        if db.run("UPDATE outbox SET status='unknown', error='Your device stopped while sending. Check your Sent folder.' WHERE id=? AND status='sending'", m["id"]):
            db.notify("Your email may not have gone out", f"To {m['to_addr']}. Open Drafts to check.", "drafts")


def resume_name():
    return config.profile()["identity"]["name"].replace(" ", "_") + "_Resume.pdf"


def went_out(m):
    db.run("UPDATE outbox SET status='sent', sent_at=? WHERE id=?", time.time(), m["id"])
    if m["job_id"]:
        db.run("UPDATE jobs SET status='applied' WHERE id=? AND status IN('new','preparing','filtered','doing myself','skipped')", m["job_id"])
        track.started(m["job_id"])
    db.run("UPDATE steps SET status='done' WHERE outbox_id=? AND status='open'", m["id"])
    if m["job_id"]:
        track.settle(m["job_id"])
    if m["inbound_id"]:
        db.run("UPDATE inbound SET handled=1 WHERE id=?", m["inbound_id"])


def header(msg, name):
    return str(make_header(decode_header(msg.get(name, ""))))


def body_of(msg, kind="plain"):
    for part in msg.walk():
        if part.get_content_type() == f"text/{kind}" and not part.get_filename():
            return (part.get_payload(decode=True) or b"").decode(part.get_content_charset() or "utf-8", "replace")
    return "" if kind == "html" else sources.text_of(body_of(msg, "html"))


def with_links(msg):
    """The text of an email followed by where its buttons lead, so a step can open the right page."""
    links = {}
    for a in BeautifulSoup(body_of(msg, "html"), "html.parser").find_all("a", href=re.compile("^https?://")):
        label = a.get_text(" ", strip=True)[:80]
        if label and not re.search(r"unsubscribe|privacy|facebook|instagram|youtube|play store|app store", label, re.I):
            links.setdefault(a["href"], label)
    return body_of(msg)[:5000] + ("\n\nLinks:\n" + "\n".join(f"{label}: {url}" for url, label in list(links.items())[:10] if len(url) < 600) if links else "")


def alert_jobs(markup, sender):
    """Job links inside a LinkedIn, Unstop, Internshala or similar alert email."""
    out = {}
    for a in BeautifulSoup(markup, "html.parser").find_all("a", href=True):
        url = a["href"]
        wrapped = urlsplit(url)
        # Tracking links carry the real address in a parameter (LinkedIn, Indeed) or encoded in the path (Unstop).
        for value in [v for vs in parse_qs(wrapped.query).values() for v in vs] + [unquote(x) for x in wrapped.path.split("/")]:
            if JOB_LINK.search(value) and value.startswith("http"):
                url = value  # unwrap a tracking redirect that carries the real link
        if not JOB_LINK.search(url):
            continue
        parts = urlsplit(url)
        keep = f"?{parts.query}" if "indeed." in parts.netloc else ""
        clean = f"https://{parts.netloc}{parts.path}{keep}"
        lines = [x.strip() for x in a.get_text("\n").split("\n") if x.strip()]
        title = lines[0][:160] if lines else ""
        if len(title) > len(out.get(clean, {}).get("title", "")) and not re.match(r"(view|apply|see)\b", title, re.I):
            around = a.find_parent(["td", "li", "div"])
            text = around.get_text(" ", strip=True)[:1500] if around else title
            company = lines[1].split("·")[0].strip()[:80] if len(lines) > 1 else ""
            place = "Remote" if re.search(r"remote|work from home", text, re.I) else ""
            out[clean] = sources.job("alert: " + sender, clean, company, title, place, text)
    return list(out.values())


def poll():
    """Pick up job alerts, and replies to messages the bot sent."""
    if not config.mail_ready():
        return
    senders = config.settings()["search"]["alert_senders"]
    ids, people = written_to()
    if not db.get_state("forwards_from"):
        db.set_state("forwards_from", time.time())  # older forwards were never meant for this
    since = (datetime.now() - timedelta(days=db.get_state("mail_days", 14))).strftime("%d-%b-%Y")
    with imaplib.IMAP4_SSL("imap.gmail.com", timeout=60) as box:
        box.login(config.secret("GMAIL_ADDRESS"), config.mail_password())
        box.select("INBOX", readonly=True)  # never marks mail as read
        for query in [f'FROM "{s}"' for s in senders] + [f'FROM "{p}"' for p in people] + [f'HEADER References "{i}"' for i in ids] + track.searches() + [f'FROM "{college()}"']:
            _, found = box.uid("search", None, f"(SINCE {since} {query})")
            for uid, msg in fresh(box, found, "mail"):
                take(msg, senders, ids, people)
                db.set_state(f"mail:{uid}", 1)
    db.set_state("mail_checked", time.time())
    alerts(senders, since)


def fresh(box, found, kind):
    """The messages from a search that weren't read before."""
    for uid in (found[0] or b"").split():
        if not db.get_state(f"{kind}:{uid.decode()}"):
            _, data = box.uid("fetch", uid, "(BODY.PEEK[])")
            yield uid.decode(), email.message_from_bytes(next(d[1] for d in data if isinstance(d, tuple)))


def alerts(senders, since):
    """Read job alerts from your second Gmail. Only mail from the job sites is looked at, and nothing is ever sent from there."""
    account = config.alerts_mail()
    if not account:
        return
    with imaplib.IMAP4_SSL("imap.gmail.com", timeout=60) as box:
        try:
            box.login(*account)
        except imaplib.IMAP4.error:
            if not db.get_state("alerts_refused"):
                db.set_state("alerts_refused", True)
                db.notify("Your second Gmail can't be read", "Google refused its app password, so job alerts sent there are missed. Make a new one and add it again.", "report")
            return
        db.set_state("alerts_refused", False)
        box.select("INBOX", readonly=True)
        for s in senders:
            _, found = box.uid("search", None, f'(SINCE {since} FROM "{s}")')
            for uid, msg in fresh(box, found, "alerts"):
                take(msg, senders, {}, {})
                db.set_state(f"alerts:{uid}", 1)
    db.set_state("alerts_checked", time.time())


def written_to():
    """Emails that went out, by their ID and by who they went to."""
    sent = db.rows("SELECT * FROM outbox WHERE status IN('sent','unknown') AND channel='email'")
    return {m["message_id"]: m for m in sent if m["message_id"]}, {m["to_addr"].lower(): m for m in sent if m["to_addr"]}


def watched():
    """What a device should look for in your college inbox. It ignores everything else."""
    ids, people = written_to()
    return {"people": sorted(people)[-100:], "refs": list(ids)[-100:], "names": track.names(6)[:100], "sites": track.sites(), "days": 14}


def unseen(box, uids):
    db.set_state("college_checked", time.time())
    return [u for u in uids if not db.get_state(f"college:{box}:{u}")]


def receive(box, uid, raw):
    """An email a device found in your college inbox. Your phone and computer may both find it; it counts once."""
    with taking:
        key = f"college:{box}:{uid}"
        if db.get_state(key):
            return
        msg = email.message_from_bytes(raw)
        addr = parseaddr(header(msg, "From"))[1].lower()
        if addr not in (college(), config.secret("GMAIL_ADDRESS").lower()) and not already_added(msg, addr):
            take(msg, [], *written_to())
        db.set_state(key, 1)


def already_added(msg, addr):
    """Whether you pasted or forwarded this one before. Then the real email only fills in what's needed to answer in the same thread."""
    text = track.words(body_of(msg)).strip()[:160]
    if len(text) < 25:
        return False
    for m in db.rows("SELECT id, body FROM inbound WHERE message_id LIKE 'pasted-%' AND received_at>?", time.time() - 30 * 86400):
        before = track.words(m["body"])
        if text in before or (len(before) > 60 and before.strip()[:160] in track.words(body_of(msg))):
            message_id = (msg.get("Message-ID") or "").strip()
            if message_id and not db.row("SELECT 1 x FROM inbound WHERE message_id=?", message_id):
                db.run("UPDATE inbound SET message_id=?, from_addr=? WHERE id=?", message_id, addr, m["id"])
                db.run("UPDATE outbox SET in_reply_to=?, to_addr=COALESCE(to_addr, ?) WHERE inbound_id=? AND status='draft'", message_id, addr, m["id"])
            return True
    return False


def college():
    return config.profile()["identity"]["email"].lower()


def sent_at(msg):
    try:
        when = parsedate_to_datetime(msg["Date"])
        return (when if when.tzinfo else when.replace(tzinfo=timezone.utc)).timestamp()  # "-0000" means UTC too
    except (TypeError, ValueError):
        return time.time()


def take(msg, senders, ids, people):
    addr = parseaddr(header(msg, "From"))[1].lower()
    if addr == college():  # yours: only what you forward here counts
        subject, body = header(msg, "Subject"), body_of(msg)
        attached = any(p.get_content_type() == "message/rfc822" for p in msg.walk())
        if (attached or re.match(r"\s*(fwd?|fw)\s*:", subject, re.I) or re.search(r"forwarded message|original message", body, re.I)) \
                and sent_at(msg) >= db.get_state("forwards_from", 0):
            inner = next((p.get_payload(0) for p in msg.walk() if p.get_content_type() == "message/rfc822"), None)
            if inner:
                body += f"\n\nFrom: {header(inner, 'From')}\n{body_of(inner)}"
            db.enqueue("forwarded", text=f"Subject: {subject}\n\n{body[:8000]}")
        return
    refs = (msg.get("References", "") + " " + msg.get("In-Reply-To", "")).split()
    original = next((ids[r] for r in refs if r in ids), None) or people.get(addr)
    if original:
        when = sent_at(msg)
        message_id = msg.get("Message-ID", f"<{addr}-{when}>").strip()
        if addr != config.secret("GMAIL_ADDRESS").lower() and not db.row("SELECT 1 x FROM inbound WHERE message_id=?", message_id):
            inbound_id = db.insert("inbound", message_id=message_id, job_id=original["job_id"], from_addr=addr,
                      subject=header(msg, "Subject"), body=body_of(msg)[:20000], received_at=when)
            if original["job_id"]:
                db.run("UPDATE jobs SET status='in conversation' WHERE id=?", original["job_id"])
            about = db.row("SELECT company FROM jobs WHERE id=?", original["job_id"]) if original["job_id"] else None
            db.notify(f"Reply from {about['company'] if about else addr}", header(msg, "Subject"), "replies")
            db.event("reply received", f"From {addr}: {header(msg, 'Subject')}", original["job_id"])
            if original["job_id"]:
                db.enqueue("next", job_ids=[original["job_id"]], text=body_of(msg)[:12000], quiet=True, inbound_id=inbound_id)  # already notified as a reply
        return
    domain = next((s for s in senders if addr.endswith("@" + s) or addr.endswith("." + s)), None)
    if domain:
        when = min(sent_at(msg), time.time())  # an old alert read late isn't a new role
        rank.store([j | {"found_at": when} for j in alert_jobs(body_of(msg, "html"), domain)])
    if addr != config.secret("GMAIL_ADDRESS").lower():
        track.noticed(addr, parseaddr(header(msg, "From"))[0], header(msg, "Subject"), with_links(msg) if track.site_of(addr) else body_of(msg))
