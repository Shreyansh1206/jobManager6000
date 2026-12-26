import base64
import email
import email.policy
from email.message import EmailMessage
import json
import time

import pytest
from fastapi.testclient import TestClient

from jobmanager import actions, api, config, db, worker
from jobmanager import llm, mail
from test_app import from_phone, fresh, make_draft, make_job, smtp, status  # noqa: F401  (fixtures)


@pytest.fixture
def anon():
    return TestClient(api.app)


@pytest.fixture
def phone(anon):
    token = anon.post("/api/v1/pair", json={"code": api.new_pair_code(), "device": "Phone"}).json()["token"]
    return TestClient(api.app, headers={"Authorization": f"Bearer {token}"})


def test_every_route_except_pairing_needs_a_paired_device(anon):
    checked = 0
    for path, methods in api.app.openapi()["paths"].items():
        for method in methods:
            if path != "/api/v1/pair":
                url = path.replace("{track}", "sde")
                for name in ("job_id", "outbox_id", "inbound_id"):
                    url = url.replace("{%s}" % name, "1")
                assert anon.request(method, url, json={}).status_code == 401, path
                assert anon.request(method, url, json={}, headers={"Authorization": "Bearer wrong"}).status_code == 401
                checked += 1
    assert checked >= 14


def test_dashboard_is_not_served_by_the_phone_api(phone):
    assert phone.get("/").status_code == 404 and phone.get("/outbox").status_code == 404


def test_pair_code_works_once(anon):
    code = api.new_pair_code()
    assert anon.post("/api/v1/pair", json={"code": code[:4] + " " + code[4:], "device": "A"}).status_code == 200
    assert anon.post("/api/v1/pair", json={"code": code, "device": "B"}).status_code == 403


def test_pair_code_expires_and_locks_after_wrong_tries(anon, monkeypatch):
    code = api.new_pair_code()
    wrong = "x" * 8
    for _ in range(api.PAIR_TRIES):
        assert anon.post("/api/v1/pair", json={"code": wrong, "device": "A"}).status_code == 403
    assert anon.post("/api/v1/pair", json={"code": code, "device": "A"}).status_code == 403
    code = api.new_pair_code()
    later = time.time() + api.PAIR_SECONDS + 1
    monkeypatch.setattr(api.time, "time", lambda: later)
    assert anon.post("/api/v1/pair", json={"code": code, "device": "A"}).status_code == 403


def test_token_is_stored_hashed_and_unpairing_revokes_it(phone):
    token = phone.headers["Authorization"].split()[1]
    assert token not in str(db.rows("SELECT * FROM devices"))
    assert phone.get("/api/v1/summary").status_code == 200
    db.run("DELETE FROM devices")
    assert phone.get("/api/v1/summary").status_code == 401


def test_phone_can_browse_decide_and_send(phone, smtp):  # noqa: F811
    draft = make_draft()
    other = make_job(title="Other", score=90)
    assert [j["title"] for j in phone.get("/api/v1/jobs").json()] == ["Other", "Backend Intern"]
    assert phone.get(f"/api/v1/jobs/{other}").json()["description"]
    assert phone.post(f"/api/v1/jobs/{other}/decide", json={"action": "skip", "note": "far"}).status_code == 200
    assert phone.get("/api/v1/summary").json()["counts"] == {"new": 1, "skipped": 1}
    text = {"action": "send", "to_addr": "f@acme.com", "subject": "S", "body": "From my phone"}
    assert phone.post(f"/api/v1/outbox/{draft}", json=text).status_code == 200
    assert phone.post(f"/api/v1/outbox/{draft}", json=text).status_code == 409  # double tap
    while worker.step():
        pass
    assert len(smtp) == 1 and "From my phone" in smtp[0].get_body().get_content() and status(draft) == "sent"


def test_refusals_explain_themselves(phone):
    draft = make_draft()
    r = phone.post(f"/api/v1/outbox/{draft}", json={"action": "send", "to_addr": "f@acme.com", "subject": "S", "body": "[[hours]]"})
    assert r.status_code == 409 and "placeholders" in r.json()["detail"] and status(draft) == "draft"
    assert phone.get("/api/v1/jobs/999").status_code == 404
    assert phone.post("/api/v1/jobs", json={"company": "A", "title": "B", "text": "C", "url": "javascript:x"}).status_code == 409


def test_reading_pages(phone):
    job = make_job()
    db.insert("inbound", message_id="<x>", job_id=job, from_addr="a@b.c", subject="s", body="b", received_at=1)
    for path in ("outbox", "conversations", "report", "resume/sde"):
        assert phone.get(f"/api/v1/{path}").status_code == 200


def test_phone_gets_the_resume_to_attach(phone):
    i = make_draft(attachment="docs/Resume_SDE_301126.pdf")
    r = phone.get(f"/api/v1/outbox/{i}/attachment")
    assert r.status_code == 200 and r.content[:4] == b"%PDF" and "_Resume.pdf" in r.headers["content-disposition"]
    assert phone.get(f"/api/v1/outbox/{make_draft()}/attachment").status_code == 404
    assert phone.get("/api/v1/summary").json()["my_email"].endswith("@iitk.ac.in")


def test_phone_fills_a_form_and_sets_the_status(phone):
    j = make_job(contact_email=None, url="https://jobs.lever.co/acme/1-a")
    assert phone.get(f"/api/v1/jobs/{j}").json()["form_url"].endswith("/apply")
    r = phone.post(f"/api/v1/jobs/{j}/fill", json={"fields": [{"id": 0, "kind": "text", "label": "Email"}]})
    assert r.json()["answers"][0]["value"].endswith("@iitk.ac.in")
    assert phone.get(f"/api/v1/jobs/{j}/resume").content[:4] == b"%PDF"
    phone.post(f"/api/v1/jobs/{j}/stage", json={"stage": "interview", "note": "Monday"})
    seen = phone.get(f"/api/v1/jobs/{j}").json()
    assert (seen["status"], seen["stage"], seen["stage_note"]) == ("applied", "interview", "Monday")


def test_phone_sees_what_to_do_next(phone):
    j = make_job(status="applied", stage="task")
    s = db.insert("steps", job_id=j, kind="form", title="Fill their form", url="https://forms.gle/a", created_at=1)
    seen = phone.get(f"/api/v1/jobs/{j}").json()
    assert seen["steps"][0]["title"] == "Fill their form" and seen["moves"][0]["key"] == "fill" and seen["next"]["kind"] == "form" and not seen["working"]
    assert phone.post(f"/api/v1/jobs/{j}/update", json={"text": "They called"}).status_code == 200
    assert phone.get(f"/api/v1/jobs/{j}").json()["working"]
    phone.post(f"/api/v1/steps/{s}", json={"action": "done"})
    assert phone.get(f"/api/v1/jobs/{j}").json()["stage"] == "waiting"


def test_a_draft_is_corrected_as_asked_and_stays_a_draft(phone, monkeypatch, smtp):
    asked = []
    def claude(purpose, system, prompt, *a, **k):
        asked.append(json.loads(prompt))
        return {"subject": "Hi", "body": "Hello. I can start on 4 January. I led 77 people. Budget 31.", "note": "Added your start date."}
    monkeypatch.setattr(llm, "ask", claude)
    i = make_draft()
    text = {"instruction": "say I can start on 4 January", "to_addr": "f@acme.com", "subject": "Hi", "body": "Hello, my edit. Budget 31."}
    r = phone.post(f"/api/v1/outbox/{i}/revise", json=text)
    assert r.status_code == 200 and r.json()["note"] == "Added your start date." and "4 January" in r.json()["body"]
    assert asked[0]["draft"]["body"] == "Hello, my edit. Budget 31." and asked[0]["student_instruction"] == text["instruction"]
    assert r.json()["warnings"] == ["contains numbers not found in your profile or the listing: 77"]  # yours aren't questioned, Claude's are
    assert status(i) == "draft" and not smtp
    # A flagged number stays flagged on the next correction.
    again = phone.post(f"/api/v1/outbox/{i}/revise", json=text | {"instruction": "start 4 January", "body": r.json()["body"]})
    assert "77" in again.json()["warnings"][0]


def test_a_correction_never_overwrites_newer_text_or_sent_mail(phone, monkeypatch):
    i = make_draft()
    text = {"instruction": "shorter", "to_addr": "f@acme.com", "subject": "Hi", "body": "Hello"}
    def edited_meanwhile(*a, **k):
        db.run("UPDATE outbox SET body='Newer' WHERE id=?", i)
        return {"subject": "Hi", "body": "Old idea", "note": ""}
    monkeypatch.setattr(llm, "ask", edited_meanwhile)
    assert phone.post(f"/api/v1/outbox/{i}/revise", json=text).status_code == 409
    assert db.row("SELECT body FROM outbox WHERE id=?", i)["body"] == "Newer"
    def limited(*a, **k):
        raise llm.LimitReached("x")
    monkeypatch.setattr(llm, "ask", limited)
    r = phone.post(f"/api/v1/outbox/{i}/revise", json=text)
    assert r.status_code == 409 and "usage limit" in r.json()["detail"]
    db.run("UPDATE outbox SET status='sent' WHERE id=?", i)
    assert phone.post(f"/api/v1/outbox/{i}/revise", json=text).status_code == 409
    assert phone.post(f"/api/v1/outbox/{i}/revise", json=text | {"instruction": " "}).status_code == 409


def test_a_prepared_application_is_corrected_and_can_be_put_back(phone, monkeypatch):
    ask = lambda q: {"question": q, "answer": "", "needs_student": True}  # noqa: E731
    i = make_job(packet=json.dumps({"note": "Long note.", "plan": "1. Sign in", "answers": [ask("Pay?"), ask("Phone?")], "warnings": [], "resume": "docs/R.pdf"}))
    url = f"/api/v1/jobs/{i}/packet"
    packet = lambda: phone.get(f"/api/v1/jobs/{i}").json()["packet"]  # noqa: E731
    def claude(purpose, system, prompt, *a, **k):
        assert json.loads(prompt)["draft"]["note"] == "Long note."
        return {"note": "Short, 77.", "plan": "1. Sign in", "said": "Cut it.", "answers": [{"question": "Pay?", "answer": "15k", "needs_student": False}, ask("Made up?")]}
    monkeypatch.setattr(llm, "ask", claude)
    assert phone.post(url, json={"instruction": "shorter, and pay is 15k"}).status_code == 200
    p = packet()
    assert (p["note"], p["said"], p["can_undo"], p["resume"]) == ("Short, 77.", "Cut it.", True, "docs/R.pdf") and "before" not in p and "77" in p["warnings"][0]
    assert [(a["question"], a["answer"]) for a in p["answers"]] == [("Pay?", "15k"), ("Phone?", "")]
    phone.post(f"/api/v1/jobs/{i}/answer", json={"question": "Phone?", "answer": "123"})
    assert phone.post(url, json={"undo": True}).status_code == 200
    p = packet()
    assert (p["note"], p["said"], p["can_undo"], p["warnings"]) == ("Long note.", "", False, []) and [a["answer"] for a in p["answers"]] == ["", "123"]
    assert phone.post(url, json={"undo": True}).status_code == 409 and phone.post(url, json={"instruction": " "}).status_code == 409
    assert phone.post(f"/api/v1/jobs/{make_job()}/packet", json={"instruction": "x"}).status_code == 409
    def broken(*a, **k):
        raise llm.LLMError("x")
    monkeypatch.setattr(llm, "ask", broken)
    assert phone.post(url, json={"instruction": "x"}).status_code == 409 and packet()["note"] == "Long note."


# --- sending from, and reading, your college mailbox on your own devices

def test_a_device_sends_the_finished_email_once(phone, from_phone, smtp):
    i = make_draft(in_reply_to="<a@acme.com>", attachment="docs/Resume_SDE_301126.pdf")
    text = {"action": "send_here", "to_addr": "f@acme.com", "subject": "Héllo", "body": ".Dot line\nRésumé attached, " + "long " * 300}
    assert phone.post(f"/api/v1/outbox/{i}", json=text | {"body": "[[x]]"}).status_code == 409 and status(i) == "draft"
    r = phone.post(f"/api/v1/outbox/{i}", json=text)
    assert r.status_code == 200 and status(i) == "sending" and not smtp
    raw = base64.b64decode(r.json()["raw"])
    assert raw.isascii() and b"\n" not in raw.replace(b"\r\n", b"") and max(map(len, raw.split(b"\r\n"))) < 998
    msg = email.message_from_bytes(raw, policy=email.policy.default)
    college = config.profile()["identity"]["email"]
    assert college in msg["From"] and msg["To"] == "f@acme.com" and msg["Subject"] == "Héllo" and msg["In-Reply-To"] == "<a@acme.com>" and msg["Date"]
    assert msg.get_body().get_content().replace("\r", "").startswith(".Dot line\nRésumé") and next(msg.iter_attachments()).get_content()[:4] == b"%PDF"
    assert r.json()["from"] == college and r.json()["to"] == "f@acme.com"
    assert phone.post(f"/api/v1/outbox/{i}", json=text).status_code == 409  # a second tap, or your other device
    for _ in range(2):  # the report may be repeated if its answer got lost
        assert phone.post(f"/api/v1/outbox/{i}/sent", json={"result": "sent"}).status_code == 200
    assert status(i) == "sent" and db.row("SELECT status FROM jobs")["status"] == "applied"
    assert db.row("SELECT COUNT(*) n FROM events WHERE kind='sent'")["n"] == 1
    assert phone.post(f"/api/v1/outbox/{make_draft()}/sent", json={"result": "sent"}).status_code == 409


def test_a_failed_or_interrupted_send_is_never_guessed(phone, from_phone):
    text = {"action": "send_here", "to_addr": "f@acme.com", "subject": "Hi", "body": "Hello"}
    i = make_draft()
    phone.post(f"/api/v1/outbox/{i}", json=text)
    phone.post(f"/api/v1/outbox/{i}/sent", json={"result": "not_sent", "error": "no such user"})
    m = db.row("SELECT * FROM outbox WHERE id=?", i)
    assert m["status"] == "draft" and "no such user" in m["error"]
    phone.post(f"/api/v1/outbox/{i}", json=text)  # it can be tried again
    mail.stalled()
    assert status(i) == "sending"
    db.run("UPDATE outbox SET claimed_at=1 WHERE id=?", i)
    mail.stalled()
    assert status(i) == "unknown" and len(db.rows("SELECT * FROM notices")) == 1
    phone.post(f"/api/v1/outbox/{i}/sent", json={"result": "sent"})  # the report got through late
    assert status(i) == "sent"


def incoming(sender="Ann <f@acme.com>", subject="Re: Hi", body="Can we talk on Monday at five about the backend internship?", **headers):
    m = EmailMessage()
    m["From"], m["Subject"], m["Message-ID"], m["Date"] = sender, subject, headers.pop("id", "<r1@acme.com>"), "Sat, 19 Dec 2026 10:00:00 +0530"
    for k, v in headers.items():
        m[k.replace("_", "-")] = v
    m.set_content(body)
    return base64.b64encode(bytes(m)).decode()


def test_college_replies_update_the_application_once(phone, from_phone):
    i = make_draft(status="sent", sent_at=1, message_id="<mine@iitk.ac.in>")
    job = db.row("SELECT job_id FROM outbox WHERE id=?", i)["job_id"]
    db.run("UPDATE jobs SET status='applied', stage='applied', stage_at=? WHERE id=?", time.time(), job)
    w = phone.get("/api/v1/mailbox").json()
    assert w["people"] == ["f@acme.com"] and w["refs"] == ["<mine@iitk.ac.in>"] and "lever.co" in w["sites"] and "unstop.com" not in w["sites"]
    assert phone.post("/api/v1/mailbox/new", json={"box": 7, "uids": [1, 2]}).json() == {"uids": [1, 2]}
    other = incoming("Colleague <hr@acme.com>", References="<mine@iitk.ac.in>")  # someone else answering in the same thread
    for _ in range(2):  # the phone and the computer may both pass it on
        assert phone.post("/api/v1/mailbox/message", json={"box": 7, "uid": 1, "raw": other}).status_code == 200
    assert phone.post("/api/v1/mailbox/new", json={"box": 7, "uids": [1, 2]}).json() == {"uids": [2]}
    found = db.rows("SELECT * FROM inbound")
    assert len(found) == 1 and found[0]["from_addr"] == "hr@acme.com" and found[0]["job_id"] == job
    assert db.row("SELECT status FROM jobs WHERE id=?", job)["status"] == "in conversation"
    assert len(db.rows("SELECT * FROM tasks WHERE kind='next'")) == 1 and phone.get("/api/v1/summary").json()["college_checked"]
    reply = actions.respond(found[0]["id"], "exact", "Yes.")
    assert db.row("SELECT in_reply_to FROM outbox WHERE id=?", reply)["in_reply_to"] == "<r1@acme.com>"
    college = config.profile()["identity"]["email"]
    phone.post("/api/v1/mailbox/message", json={"box": 7, "uid": 3, "raw": incoming(college, "Fwd: x", "---- forwarded message ----", id="<z@x>")})
    phone.post("/api/v1/mailbox/message", json={"box": 7, "uid": 4, "raw": incoming("Friend <a@b.com>", "Lunch", id="<y@x>")})
    assert len(db.rows("SELECT * FROM inbound")) == 1 and len(db.rows("SELECT * FROM tasks WHERE kind!='next'")) == 0
    assert phone.post("/api/v1/mailbox/message", json={"box": 7, "uid": 5, "raw": "not base64!"}).status_code == 409


def test_a_reply_you_already_pasted_isnt_counted_twice(phone, from_phone):
    i = make_draft(status="sent", sent_at=1)
    job = db.row("SELECT job_id FROM outbox WHERE id=?", i)["job_id"]
    pasted = actions.add_reply(job, "Can we talk on Monday at five about the backend internship?")
    answer = actions.respond(pasted, "exact", "Yes, five works.")
    tasks = len(db.rows("SELECT * FROM tasks"))
    phone.post("/api/v1/mailbox/message", json={"box": 7, "uid": 1, "raw": incoming()})
    assert len(db.rows("SELECT * FROM inbound")) == 1 and len(db.rows("SELECT * FROM tasks")) == tasks
    assert db.row("SELECT in_reply_to FROM outbox WHERE id=?", answer)["in_reply_to"] == "<r1@acme.com>"  # your answer now joins their thread


def test_computer_gets_what_it_needs_to_fill_a_form(phone):
    j = make_job(contact_email=None, url="https://jobs.lever.co/acme/1-a")
    phone.post(f"/api/v1/jobs/{j}/answer", json={"question": "Notice period?", "answer": "None"})
    r = phone.post(f"/api/v1/jobs/{j}/form", json={}).json()
    assert r["facts"]["contact"]["email"].endswith("@iitk.ac.in") and r["saved"] == ["notice period"] and r["model"]
    assert "minimum" not in json.dumps(r["facts"])  # your lowest acceptable pay never reaches a form
    assert phone.get(f"/api/v1/jobs/{j}").json()["status"] == "doing myself"
    assert phone.post(f"/api/v1/jobs/{j}/form/check", json={"written": [{"question": "Why?", "answer": "I like your work."}]}).json() == {"warnings": []}


def test_a_step_without_a_link_can_still_be_done_in_the_browser(phone, monkeypatch):
    j = make_job(status="applied", contact_email=None)
    incoming_id = db.insert("inbound", message_id="m1", job_id=j, from_addr="hr@acme-portal.in", subject="Hi", body="Use our portal", received_at=1)
    s = db.insert("steps", job_id=j, inbound_id=incoming_id, kind="form", title="Complete your portal profile", detail="", created_at=1)
    asked = []

    def ask(purpose, system, prompt, schema, web=False, seen=None, **_):
        asked.append(prompt)
        seen.append("Portal https://acme-portal.in/login")
        return {"url": answers.pop(0), "why": "Their portal"}
    monkeypatch.setattr("jobmanager.llm.ask", ask)
    answers = ["https://acme-portal.in/login", "https://made-up.example/"]
    link = lambda: phone.post(f"/api/v1/jobs/{j}/link", json={"step_id": s}).json()["url"]
    assert link() == "https://acme-portal.in/login"
    assert link() == "https://acme-portal.in/"  # not in the results, so their own domain instead
    who = config.profile()["identity"]
    assert not any(w in "".join(asked) for w in (who["name"].split()[0], who["email"], "Use our portal"))
    r = phone.post(f"/api/v1/jobs/{j}/form", json={"task": "Complete the profile", "step_id": s, "url": "https://acme-portal.in/login"}).json()
    assert r["facts"]["task"] == "Complete the profile" and "test or assessment" in r["system"]
    seen = phone.get(f"/api/v1/jobs/{j}").json()
    assert seen["status"] == "applied" and seen["steps"][0]["url"] == "https://acme-portal.in/login"
    assert phone.post(f"/api/v1/jobs/{j}/form", json={"url": "http://x"}).status_code == 422


def test_an_assignment_becomes_a_folder_without_your_details(phone):
    j = make_job(status="applied", company="Gemini / Edu ../", title="AI Intern")
    m = db.insert("inbound", message_id="m9", job_id=j, from_addr="a@b.in", subject="Task", body="Build a voice prototype. Submit code.", received_at=1)
    s = db.insert("steps", job_id=j, inbound_id=m, kind="task", title="Build Margaret", detail="A voice app.", due="2026-12-28", created_at=1)
    r = phone.post(f"/api/v1/jobs/{j}/work", json={"step_id": s}).json()
    assert r["name"] == f"gemini-edu-build-margaret-{j}-{s}" and set(r["files"]) == {"TASK.md", "CLAUDE.md", ".gitignore"}
    assert "Build a voice prototype" in r["files"]["TASK.md"] and "2026-12-28" in r["files"]["TASK.md"]
    assert "@iitk.ac.in" not in json.dumps(r)
    r = phone.post(f"/api/v1/jobs/{j}/work", json={"text": "Pasted task"}).json()
    assert r["name"].endswith(f"-{j}") and "Pasted task" in r["files"]["TASK.md"]
    assert phone.post("/api/v1/jobs/999/work", json={}).status_code == 404
    s = db.insert("steps", job_id=j, kind="task", title="Do their task", detail="On Internshala.", created_at=1)
    assert phone.post(f"/api/v1/jobs/{j}/work", json={"step_id": s}).status_code == 409
