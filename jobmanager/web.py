"""The dashboard. Local only: every change needs a token from a page this server rendered."""
import json
import secrets
import time
from datetime import datetime
from pathlib import Path
from urllib.parse import quote

from fastapi import Depends, FastAPI, Form, HTTPException, Request
from fastapi.responses import FileResponse, PlainTextResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from starlette.middleware.trustedhost import TrustedHostMiddleware

from . import adding, actions, config, db, rank

TOKEN = secrets.token_urlsafe(32)


app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])
pages = Jinja2Templates(directory=str(Path(__file__).parent / "templates"))
pages.env.filters["fromjson"] = lambda s: json.loads(s or "[]")
pages.env.filters["when"] = lambda t: datetime.fromtimestamp(t).strftime("%d %b, %H:%M") if t else "never"


def guard(token: str = Form("")):
    if not secrets.compare_digest(token, TOKEN):
        raise HTTPException(403, "This page is out of date. Go back, refresh and try again.")


def show(request, name, **data):
    badge = {"outbox": db.row("SELECT COUNT(*) n FROM outbox WHERE status IN('draft','failed','unknown')")["n"],
             "inbound": db.row("SELECT COUNT(*) n FROM inbound WHERE handled=0")["n"]}
    working = [t["kind"] for t in db.rows("SELECT kind FROM tasks WHERE status IN('queued','running') AND run_after<=?", time.time())]
    return pages.TemplateResponse(request, name, data | {
        "token": TOKEN, "badge": badge, "paused": db.get_state("paused", False), "working": working,
        "mail_ready": config.mail_ready(), "error": request.query_params.get("error")})


def back(path, error=""):
    return RedirectResponse(path + (f"?error={quote(error)}" if error else ""), status_code=303)


def attempt(path, fn, *args):
    """Run an action and go back to `path`, showing the reason if a rule refused it."""
    try:
        fn(*args)
    except ValueError as e:
        return back(path, str(e))
    return back(path)


@app.exception_handler(actions.Missing)
def missing(_, e):
    return PlainTextResponse(str(e), status_code=404)


@app.get("/")
def opportunities(request: Request, view: str = "new", track: str = ""):
    sql, args = "SELECT * FROM jobs WHERE status=?", [view]
    if track:
        sql, args = sql + " AND track=?", args + [track]
    # Unscored listings rank below scored ones of similar promise until Claude has read them.
    jobs = db.rows(sql + " ORDER BY COALESCE(score, prescore*0.6) DESC, id DESC", *args)
    counts = {r["status"]: r["n"] for r in db.rows("SELECT status, COUNT(*) n FROM jobs GROUP BY status")}
    return show(request, "jobs.html", jobs=jobs, view=view, track=track, counts=counts, tracks=list(rank.TRACKS))


@app.get("/job/{job_id}")
def job_page(request: Request, job_id: int):
    j = actions.need("jobs", job_id)
    questions = json.loads(j["questions"])
    return show(request, "job.html", j=j, questions=questions if isinstance(questions, list) else [],
                packet=json.loads(j["packet"]) if j["packet"] else None,
                drafts=db.rows("SELECT * FROM outbox WHERE job_id=? ORDER BY id DESC", job_id),
                events=db.rows("SELECT * FROM events WHERE job_id=? ORDER BY id DESC", job_id))


@app.post("/job/{job_id}/decide", dependencies=[Depends(guard)])
def decide(job_id: int, action: str = Form(), note: str = Form("")):
    return attempt("/" if action == "skip" else f"/job/{job_id}", actions.decide, job_id, action, note)


@app.post("/job/{job_id}/contact", dependencies=[Depends(guard)])
def contact(job_id: int, email: str = Form()):
    return attempt(f"/job/{job_id}", actions.set_contact, job_id, email)


@app.post("/job/{job_id}/answer", dependencies=[Depends(guard)])
def answer(job_id: int, question: str = Form(), answer: str = Form()):
    return attempt(f"/job/{job_id}", actions.save_answer, job_id, question, answer)


@app.post("/add", dependencies=[Depends(guard)])
def add(url: str = Form(""), company: str = Form(), title: str = Form(), email: str = Form(""), text: str = Form()):
    try:
        adding.begin(text, url, company, title, email)
        return back("/")
    except ValueError as e:
        return back("/", str(e))


@app.get("/outbox")
def outbox(request: Request):
    items = db.rows("SELECT o.*, j.company, j.title, j.url FROM outbox o LEFT JOIN jobs j ON j.id=o.job_id "
                    "WHERE o.status!='discarded' ORDER BY o.status='sent', o.id DESC LIMIT 200")
    return show(request, "outbox.html", items=items)


@app.post("/outbox/{outbox_id}", dependencies=[Depends(guard)])
def act(outbox_id: int, action: str = Form(), to_addr: str = Form(""), subject: str = Form(""), body: str = Form("")):
    return attempt("/outbox", actions.message, outbox_id, action, to_addr, subject, body)


@app.get("/conversations")
def conversations(request: Request):
    items = db.rows("SELECT i.*, j.company, j.title FROM inbound i LEFT JOIN jobs j ON j.id=i.job_id ORDER BY i.handled, i.received_at DESC")
    return show(request, "conversations.html", items=items)


@app.post("/conversations/{inbound_id}", dependencies=[Depends(guard)])
def respond(inbound_id: int, action: str = Form(), text: str = Form("")):
    return attempt("/outbox" if action == "draft" else "/conversations", actions.respond, inbound_id, action, text)


@app.get("/report")
def report(request: Request):
    day = time.time() - 86400
    return show(request, "report.html",
                events=db.rows("SELECT e.*, j.company, j.title FROM events e LEFT JOIN jobs j ON j.id=e.job_id WHERE e.kind!='scored' ORDER BY e.id DESC LIMIT 150"),
                funnel=db.rows("SELECT status, COUNT(*) n FROM jobs GROUP BY status ORDER BY n DESC"),
                usage=db.rows("SELECT purpose, model, COUNT(*) calls, SUM(input_tokens) tin, SUM(output_tokens) tout, SUM(list_cost) cost "
                              "FROM usage WHERE ts>? GROUP BY purpose, model", time.time() - 7 * 86400),
                today=db.row("SELECT COUNT(*) n FROM events WHERE kind='sent' AND ts>?", day)["n"],
                health=db.get_state("health", {}), last_search=db.get_state("last_search"), mail_checked=db.get_state("mail_checked"),
                tasks=db.rows("SELECT * FROM tasks WHERE status IN('queued','running','failed') ORDER BY id DESC LIMIT 20"))


@app.get("/profile")
def profile_page(request: Request):
    return show(request, "profile.html", p=config.profile(), answers=db.rows("SELECT * FROM answers ORDER BY question"))


@app.post("/control", dependencies=[Depends(guard)])
def control(action: str = Form()):
    return attempt("/report", actions.control, action)


@app.get("/resume/{track}")
def resume(track: str):
    path = config.profile()["resumes"].get(track)
    if not path:
        raise HTTPException(404, "Not found")
    return FileResponse(config.ROOT / path, media_type="application/pdf")
