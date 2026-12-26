"""JSON API for the phone app. This is the only part meant to be reachable from outside this computer.

Every request needs the token of a paired device. Pairing uses a short-lived, one-time code shown by `jobs pair`.
Put HTTPS in front of it (Tailscale Serve, Caddy); it listens on 127.0.0.1 only.
"""
import base64
import binascii
import hashlib
import hmac
import json
import secrets
import threading
import time
from typing import Annotated

from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field

from . import adding, actions, ask, brief, config, db, discover, draft, flow, forms, llm, mail, rank, work

PAIR_SECONDS, PAIR_TRIES = 600, 5
pair_lock = threading.Lock()


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def new_pair_code():
    code = f"{secrets.randbelow(10**8):08d}"
    db.set_state("pairing", {"hash": sha(code), "expires": time.time() + PAIR_SECONDS, "tries": PAIR_TRIES})
    return code


def device(authorization: str = Header("")):
    scheme, _, token = authorization.partition(" ")
    found = db.row("SELECT * FROM devices WHERE token_hash=?", sha(token)) if scheme.lower() == "bearer" and token else None
    if not found:
        raise HTTPException(401, "This device isn't paired")
    if time.time() - (found["last_seen"] or 0) > 60:
        db.run("UPDATE devices SET last_seen=? WHERE id=?", time.time(), found["id"])
    return found


app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
v1 = APIRouter(prefix="/api/v1", dependencies=[Depends(device)])


@app.exception_handler(actions.Missing)
def missing(_, e):
    return JSONResponse({"detail": str(e)}, 404)


@app.exception_handler(ValueError)
def refused(_, e):
    return JSONResponse({"detail": str(e)}, 409)


class Pair(BaseModel):
    code: str = Field(max_length=20)
    device: str = Field(max_length=80)


class Choice(BaseModel):
    action: str
    note: str = Field("", max_length=5000)


class Update(BaseModel):
    text: str = Field(max_length=30000)


class Stage(BaseModel):
    stage: str = Field(max_length=20)
    note: str = Field("", max_length=300)


class FormField(BaseModel):
    id: int
    kind: str = Field(max_length=20)
    label: str = Field("", max_length=1000)
    required: bool = False
    filled: bool = False
    options: list[str] = Field([], max_length=300)


class Task(BaseModel):
    task: str = Field("", max_length=3000)
    step_id: int | None = None
    url: str = Field("", max_length=2000, pattern=r"^(https://\S+)?$")


class Work(BaseModel):
    step_id: int | None = None
    text: str = Field("", max_length=30000)


class Written(BaseModel):
    class One(BaseModel):
        question: str = Field(max_length=2000)
        answer: str = Field(max_length=10000)
    written: list[One] = Field(max_length=100)


class Form(BaseModel):
    fields: list[FormField] = Field(max_length=200)
    write: bool = False


class Contact(BaseModel):
    email: str = Field(max_length=300)


class Answer(BaseModel):
    question: str = Field(max_length=5000)
    answer: str = Field(max_length=10000)


class Question(BaseModel):
    question: str = Field(max_length=1000)


class Addition(BaseModel):
    action: str
    text: str = Field("", max_length=30000)


class Found(BaseModel):
    company: str = Field("", max_length=200)
    title: str = Field("", max_length=300)
    text: str = Field("", max_length=30000)
    url: str = Field("", max_length=2000)
    email: str = Field("", max_length=300)
    images: list[Annotated[str, Field(max_length=3_000_000)]] = Field([], max_length=adding.MAX_SHOTS)


class Message(BaseModel):
    action: str
    to_addr: str = Field("", max_length=300)
    subject: str = Field("", max_length=500)
    body: str = Field("", max_length=30000)


class SentReport(BaseModel):
    result: str = Field(pattern="^(sent|not_sent|unsure)$")
    error: str = Field("", max_length=300)


class Uids(BaseModel):
    box: int
    uids: list[int] = Field(max_length=5000)


class Email(BaseModel):
    box: int
    uid: int
    raw: str = Field(max_length=mail.MAX_EMAIL * 4 // 3 + 100)


class Revision(BaseModel):
    instruction: str = Field(max_length=3000)
    to_addr: str = Field("", max_length=300)
    subject: str = Field("", max_length=500)
    body: str = Field("", max_length=30000)


class PacketRevision(BaseModel):
    instruction: str = Field("", max_length=3000)
    undo: bool = False


class Received(BaseModel):
    job_id: int
    text: str = Field(max_length=30000)


class Reply(BaseModel):
    action: str
    text: str = Field("", max_length=30000)


@app.post("/api/v1/pair")
def pair(p: Pair):
    with pair_lock:
        state = db.get_state("pairing")
        if not state or state["expires"] < time.time() or state["tries"] <= 0:
            raise HTTPException(403, "No pairing code is active. Run: jobs pair")
        if not hmac.compare_digest(state["hash"], sha(p.code.replace(" ", ""))):
            db.set_state("pairing", state | {"tries": state["tries"] - 1})
            raise HTTPException(403, "That code isn't right")
        db.set_state("pairing", None)
    token = secrets.token_urlsafe(32)
    db.insert("devices", name=p.device, token_hash=sha(token), created_at=time.time(), last_seen=time.time())
    db.event("device paired", p.device)
    return {"token": token}


def view_job(j, companies, full=False):
    keys = ["id", "kind", "source", "url", "company", "title", "location", "pay", "contact_email", "posted_at", "status",
            "filter_reason", "track", "score", "why", "stage", "stage_at", "stage_note"]
    out = {k: j[k] for k in keys} | {"red_flags": json.loads(j["red_flags"]), "unusual": json.loads(j["unusual"])}
    facts, written = json.loads(j["facts"] or "{}"), json.loads(j["brief"] or "null")
    out |= {"channel": brief.channel(j), "form_url": forms.url_of(j, brief.channel(j)), "apply_by": j["apply_by"], "found_at": j["found_at"], "facts": facts,
            "next": next(({k: s[k] for k in ("kind", "title", "due")} for s in flow.open_steps(j["id"])), None),
            "summary": written["summary"] if written else None, "trust": brief.trust(facts, companies.get(brief.company_key(j["company"])))}
    if full:
        out |= {"brief": written, "research": companies.get(brief.company_key(j["company"]))}
        packet = json.loads(j["packet"]) if j["packet"] else None
        if packet:
            packet["can_undo"] = bool(packet.pop("before", None))
        out |= {"description": j["description"], "packet": packet}
    return out


def researched():
    return {r["key"]: json.loads(r["info"]) for r in db.rows("SELECT key, info FROM companies")}


def view_message(m):
    return {k: m[k] for k in ("id", "job_id", "channel", "to_addr", "subject", "body", "attachment", "status", "error", "sent_at")} | {
        "reply": bool(m["inbound_id"]), "threaded": bool(m["in_reply_to"]), "warnings": json.loads(m["warnings"]), "company": m.get("company"), "title": m.get("title")}


@v1.get("/summary")
def summary():
    count = lambda sql, *a: db.row(sql, *a)["n"]  # noqa: E731
    return {
        "counts": {r["status"]: r["n"] for r in db.rows("SELECT status, COUNT(*) n FROM jobs GROUP BY status")},
        "tracks": list(rank.TRACKS), "paused": db.get_state("paused", False), "mail_ready": config.mail_ready(),
        "from_phone": mail.from_phone(), "college_checked": db.get_state("college_checked"), "my_email": config.profile()["identity"]["email"], "my_name": config.profile()["identity"]["name"],
        "drafts": count("SELECT COUNT(*) n FROM outbox WHERE status IN('draft','failed','unknown')"),
        "replies": count("SELECT COUNT(*) n FROM inbound WHERE handled=0"),
        "sent_today": count("SELECT COUNT(*) n FROM outbox WHERE status='sent' AND sent_at>?", time.time() - 86400),
        "working": sorted({t["kind"] for t in db.rows("SELECT kind FROM tasks WHERE status IN('queued','running') AND kind!='brief' AND run_after<=?", time.time())} | ({"adding"} if adding.count("status='reading' AND note=''") else set())),
        "adding": adding.count("status='reading'"), "adding_stuck": adding.count(adding.STUCK),
        "briefs_left": count(f"SELECT COUNT(*) n FROM jobs WHERE {brief.WANTED}"),
        "app": db.get_state("app"), "last_search": db.get_state("last_search"),
        "failed_sources": [k for k, v in db.get_state("health", {}).items() if isinstance(v, str)]}


@v1.get("/jobs")
def jobs(view: str = "new", track: str = "", offset: int = 0, limit: int = 50):
    sql, args = "SELECT * FROM jobs WHERE status IN(SELECT value FROM json_each(?))", [json.dumps(view.split(","))]
    if track:
        sql, args = sql + " AND track=?", args + [track]
    found = db.rows(sql + " ORDER BY COALESCE(score, prescore*0.6) DESC, id DESC LIMIT ? OFFSET ?", *args, max(1, min(limit, 200)), max(0, offset))
    companies = researched()
    return [view_job(j, companies) for j in found]


@v1.get("/linkedin")
def linkedin():
    return discover.linkedin()


@v1.post("/jobs")
def add(f: Found):
    return {"id": adding.begin(f.text, f.url, f.company, f.title, f.email, f.images)}


@v1.get("/additions")
def additions():
    return adding.recent()


@v1.post("/additions/{addition_id}")
def change_addition(addition_id: int, c: Addition):
    adding.change(addition_id, c.action, c.text)
    return {}


@v1.get("/jobs/{job_id}")
def job(job_id: int):
    j = actions.need("jobs", job_id)
    return view_job(j, researched(), full=True) | {
        "moves": flow.moves(j), "steps": [flow.view_step(s) for s in flow.open_steps(job_id)], "working": flow.working(job_id),
        "received": db.rows("SELECT id, from_addr, body, received_at FROM inbound WHERE job_id=? ORDER BY id DESC LIMIT 5", job_id),
        "messages": [view_message(m) for m in db.rows("SELECT * FROM outbox WHERE job_id=? AND status!='discarded' ORDER BY id DESC", job_id)],
        "events": db.rows("SELECT ts, kind, detail FROM events WHERE job_id=? ORDER BY id DESC LIMIT 50", job_id)}


@v1.post("/jobs/{job_id}/decide")
def decide(job_id: int, c: Choice):
    actions.decide(job_id, c.action, c.note)
    return {}


@v1.post("/jobs/{job_id}/update")
def update(job_id: int, u: Update):
    actions.update(job_id, u.text)
    return {}


@v1.post("/steps/{step_id}")
def step(step_id: int, c: Choice):
    actions.step(step_id, c.action)
    return {}


@v1.post("/jobs/{job_id}/stage")
def stage(job_id: int, s: Stage):
    actions.set_stage(job_id, s.stage, s.note)
    return {}


@v1.post("/jobs/{job_id}/fill")
def fill(job_id: int, f: Form):
    """Answers for the application form open on the phone. Nothing is submitted from here."""
    actions.need("jobs", job_id)
    try:
        return forms.fill(job_id, [x.model_dump() for x in f.fields], f.write)
    except llm.LLMError as e:
        raise actions.Refused("Claude couldn't write the remaining answers just now. Fill them in yourself, or tap Fill again later") from e


@v1.post("/jobs/{job_id}/form")
def form_for_browser(job_id: int, t: Task):
    """What Claude needs on your computer to work in the browser there. Nothing is submitted."""
    actions.need("jobs", job_id)
    return forms.for_browser(job_id, t.task.strip(), t.step_id, t.url)


@v1.post("/jobs/{job_id}/work")
def work_folder(job_id: int, w: Work):
    """The files for working on an assignment with Claude Code on your computer."""
    actions.need("jobs", job_id)
    return work.folder(job_id, w.step_id, w.text.strip())


@v1.post("/jobs/{job_id}/link")
def find_link(job_id: int, t: Task):
    actions.need("jobs", job_id)
    return forms.find_link(job_id, t.step_id)


@v1.post("/jobs/{job_id}/form/check")
def check_form(job_id: int, w: Written):
    actions.need("jobs", job_id)
    return {"warnings": forms.check(job_id, [a.model_dump() for a in w.written])}


@v1.get("/jobs/{job_id}/resume")
def job_resume(job_id: int):
    return FileResponse(config.ROOT / draft.resume_for(actions.need("jobs", job_id)), media_type="application/pdf", filename=mail.resume_name())


@v1.post("/jobs/{job_id}/contact")
def contact(job_id: int, c: Contact):
    actions.set_contact(job_id, c.email)
    return {}


@v1.post("/jobs/{job_id}/answer")
def answer(job_id: int, a: Answer):
    actions.save_answer(job_id, a.question, a.answer)
    return {}


@v1.post("/jobs/{job_id}/packet")
def revise_packet(job_id: int, r: PacketRevision):
    actions.revise_packet(job_id, r.instruction, r.undo)
    return {}


@v1.get("/jobs/{job_id}/questions")
def questions(job_id: int):
    actions.need("jobs", job_id)
    return ask.listed(job_id)


@v1.post("/jobs/{job_id}/questions")
def question(job_id: int, q: Question):
    return {"id": actions.ask_about(job_id, q.question)}


@v1.get("/outbox")
def outbox():
    return [view_message(m) for m in db.rows(
        "SELECT o.*, j.company, j.title FROM outbox o LEFT JOIN jobs j ON j.id=o.job_id WHERE o.status!='discarded' "
        "ORDER BY o.status='sent', o.id DESC LIMIT 100")]


@v1.post("/outbox/{outbox_id}")
def message(outbox_id: int, m: Message):
    return actions.message(outbox_id, m.action, m.to_addr, m.subject, m.body) or {}


@v1.post("/outbox/{outbox_id}/sent")
def sent_from_device(outbox_id: int, r: SentReport):
    mail.reported(actions.need("outbox", outbox_id), r.result, r.error)
    return {}


@v1.get("/mailbox")
def mailbox():
    """Your college inbox is read on your devices. These three say what to look for, what's new, and take in what matched."""
    return mail.watched()


@v1.post("/mailbox/new")
def mailbox_new(u: Uids):
    return {"uids": mail.unseen(u.box, u.uids)}


@v1.post("/mailbox/message")
def mailbox_message(e: Email):
    try:
        raw = base64.b64decode(e.raw, validate=True)
    except binascii.Error as x:
        raise actions.Refused("That isn't an email") from x
    mail.receive(e.box, e.uid, raw)
    return {}


@v1.post("/outbox/{outbox_id}/revise")
def revise(outbox_id: int, r: Revision):
    note = actions.revise(outbox_id, r.instruction, r.to_addr, r.subject, r.body)
    return view_message(actions.need("outbox", outbox_id)) | {"note": note}


@v1.get("/outbox/{outbox_id}/attachment")
def attachment(outbox_id: int):
    path = actions.need("outbox", outbox_id)["attachment"]
    if not path:
        raise actions.Missing("Nothing is attached")
    return FileResponse(config.ROOT / path, media_type="application/pdf", filename=mail.resume_name())


@v1.post("/conversations")
def received(r: Received):
    return {"id": actions.add_reply(r.job_id, r.text)}


@v1.get("/conversations")
def conversations():
    return db.rows("SELECT i.id, i.job_id, (SELECT MAX(id) FROM outbox WHERE inbound_id=i.id AND status='draft') draft_id, i.from_addr, i.subject, i.body, i.received_at, i.handled, j.company, j.title "
                   "FROM inbound i LEFT JOIN jobs j ON j.id=i.job_id ORDER BY i.handled, i.received_at DESC LIMIT 100")


@v1.post("/conversations/{inbound_id}")
def respond(inbound_id: int, r: Reply):
    return {"outbox_id": actions.respond(inbound_id, r.action, r.text)}


@v1.get("/notices")
def notices(after: int = -1):
    """New notifications since the last one the phone saw. A phone that has seen none starts from now, not from history."""
    last = db.row("SELECT COALESCE(MAX(id), 0) n FROM notices")["n"]
    found = db.rows("SELECT * FROM notices WHERE id>? AND ts>? ORDER BY id DESC LIMIT 10", after, time.time() - 3 * 86400) if after >= 0 else []
    return {"last": last, "items": found[::-1], "waiting": ask.waiting() + adding.waiting()}


@v1.get("/report")
def report():
    return {"events": db.rows("SELECT e.ts, e.kind, e.detail, e.job_id, j.company, j.title FROM events e LEFT JOIN jobs j ON j.id=e.job_id "
                              "WHERE e.kind!='scored' ORDER BY e.id DESC LIMIT 100"),
            "failed_tasks": db.rows("SELECT kind, error FROM tasks WHERE status='failed' AND created_at>? ORDER BY id DESC LIMIT 10", time.time() - 7 * 86400)}


@v1.post("/control")
def control(c: Choice):
    actions.control(c.action)
    return {}


@v1.get("/app/file")
def app_file():
    offered = db.get_state("app")
    if not offered:
        raise actions.Missing("No app version has been published")
    return FileResponse(config.data_dir() / "app" / f"{offered['sha256']}.apk", media_type="application/vnd.android.package-archive")


@v1.get("/resume/{track}")
def resume(track: str):
    path = config.profile()["resumes"].get(track)
    if not path:
        raise actions.Missing("Not found")
    return FileResponse(config.ROOT / path, media_type="application/pdf")


app.include_router(v1)
