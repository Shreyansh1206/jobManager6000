import hashlib
import base64
import json
import time

import pytest
from fastapi.testclient import TestClient

from jobmanager import adding, actions, api, ask, brief, config, db, discover, draft, evidence, flow, forms, llm, mail, rank, sources, track, web, worker

PLACES = ["us", "europe", "uk"]


@pytest.fixture(autouse=True)
def fresh(tmp_path, monkeypatch):
    monkeypatch.setenv("JOBMANAGER_DATA", str(tmp_path))
    monkeypatch.setenv("GMAIL_ADDRESS", "me@gmail.com")
    monkeypatch.setenv("GMAIL_APP_PASSWORD", "abcd efgh ijkl mnop")
    def blocked(*a, **k):
        raise AssertionError("a test tried to reach the network or Claude")
    monkeypatch.setattr(mail.smtplib, "SMTP_SSL", blocked)
    monkeypatch.setattr(mail.imaplib, "IMAP4_SSL", blocked)
    monkeypatch.setattr(llm.subprocess, "run", blocked)
    monkeypatch.setattr(sources.httpx, "get", blocked)
    real = config.settings()
    monkeypatch.setattr(config, "settings", lambda: real | {"email": real["email"] | {"send_from": "gmail"}})
    db.init()


@pytest.fixture
def from_phone(monkeypatch):
    real = config.settings()
    monkeypatch.setattr(config, "settings", lambda: real | {"email": real["email"] | {"send_from": "phone"}})


@pytest.fixture
def smtp(monkeypatch):
    sent = []
    class Fake:
        def __init__(self, *a, **k): pass
        def __enter__(self): return self
        def __exit__(self, *a): return False
        def login(self, *a): pass
        def send_message(self, m): sent.append(m)
    monkeypatch.setattr(mail.smtplib, "SMTP_SSL", Fake)
    return sent


def make_job(**kw):
    base = dict(fingerprint=str(time.time_ns()), source="t", company="Acme", title="Backend Intern", track="sde",
                description="Python backend", found_at=1, contact_email="f@acme.com", url="https://acme.com/1")
    return db.insert("jobs", **(base | kw))


def make_draft(**kw):
    base = dict(job_id=make_job(), channel="email", to_addr="f@acme.com", subject="Hi", body="Hello", created_at=1)
    return db.insert("outbox", **(base | kw))


def status(i):
    return db.row("SELECT status FROM outbox WHERE id=?", i)["status"]


# --- resume weighting

def facts_for(**kw):
    return draft.context(db.row("SELECT * FROM jobs WHERE id=?", make_job(**kw)))[1]


def test_writer_sees_all_experience_with_no_preset_preference():
    p = config.profile()
    assert all(set(i) == {"id", "name", "aliases", "facts"} for i in p["evidence"])
    assert [i["name"] for i in facts_for(track="ml")["experience"]] == [i["name"] for i in p["evidence"]]


def test_balance_rule_is_the_same_for_every_item():
    p = config.profile()
    for item in p["evidence"]:
        name = item["aliases"][0]
        heavy = f"I spent months on {name} and learned a great deal about it. {name} taught me more again. Thanks for reading."
        assert any("more than half" in x for x in evidence.check(heavy, p, "")), name
        fair = f"I worked on {name}. Your team builds tools I use every week, and I would like to help with the backend. I am free from January."
        assert evidence.check(fair, p, "") == [], name


def test_invented_number_is_rewritten_once_then_flagged(monkeypatch):
    calls = []
    def ask(purpose, system, prompt, schema, effort):
        calls.append(prompt)
        return {"subject": "Hi", "body": "I led 900 people. I like your product and want to help.", "choice": "c"}
    monkeypatch.setattr(llm, "ask", ask)
    out = draft.write_message(make_job())
    assert len(calls) == 2 and "Fix these problems" in calls[1]
    assert "900" in db.row("SELECT warnings FROM outbox WHERE id=?", out)["warnings"]


def test_first_messages_open_with_who_and_why(monkeypatch):
    systems = []
    def ask(purpose, system, prompt, schema, effort):
        systems.append(system)
        return {"subject": "Hi", "body": "I like your product and want to help.", "note": "I want to help.", "answers": [], "plan": "", "choice": "c"}
    monkeypatch.setattr(llm, "ask", ask)
    j = make_job()
    draft.write_message(j); draft.write_message(j, channel="dm"); draft.write_packet(j)
    assert len(systems) == 3 and all(draft.OPENING in s for s in systems)
    assert "{" not in draft.OPENING and not any("Open with one specific" in s for s in systems)


def test_writer_knows_about_uber_but_never_your_minimum_stipend():
    text = json.dumps(facts_for()).lower()
    assert "uber" in text and "stipend" not in text and "5000" not in text


# --- filtering

@pytest.mark.parametrize("title,place,expected", [
    ("Software Engineering Intern", "Remote: India", "new"),
    ("Data Analyst Intern", "Remote: Worldwide", "new"),
    ("Software Engineer Intern", "Remote: US", "filtered"),
    ("Software Engineer Intern", "Bengaluru (onsite)", "filtered"),
    ("Software Engineer Intern", "Toronto", "filtered"),
    ("Software Engineer Intern", "", "new"),
    ("Software Engineer Intern", "Australia, Remote", "new"),
    ("Talent Acquisition Intern", "Remote: India", "drop"),
    ("Product Design Intern", "Remote: India", "drop"),
    ("Senior Software Engineer", "Remote: India", "drop"),
    ("Internal Tools Software Engineer", "Remote: India", "drop"),
])
def test_filter(title, place, expected):
    assert rank.judge(sources.job("x", "https://a.b/c", "A", title, place), PLACES)[0] == expected


@pytest.mark.parametrize("pay,expected", [
    ("Unpaid", "filtered"), ("₹ 1,000 - 2,000 /month", "filtered"), ("₹ 4,000 - 5,000 /month", "new"),
    ("₹ 20,000 /month", "new"), ("", "new"), ("$75k - $95k", "new"), ("₹ 3,000 lump sum", "new")])
def test_minimum_stipend(pay, expected):
    assert rank.judge(sources.job("x", "https://a.b/c", "A", "Software Intern", "Remote: India", pay=pay), PLACES)[0] == expected


def test_clash_with_commitment_is_filtered(monkeypatch):
    ids = {make_job(fingerprint=c): c for c in ("no", "possible", "yes")}
    monkeypatch.setattr(llm, "ask", lambda *a, **k: {"jobs": [
        dict(id=i, score=70, track="sde", why="", red_flags=[], unusual_requirements=[], clash=c) for i, c in ids.items()]})
    rank.score_new()
    assert {r["fingerprint"]: r["status"] for r in db.rows("SELECT * FROM jobs")} == {"no": "new", "possible": "new", "yes": "filtered"}


def test_same_role_is_stored_once_and_bad_links_are_dropped():
    a = sources.job("greenhouse", "https://a.com/1", "Acme", "Software Intern", "Remote")
    b = a | {"url": "https://b.com/2", "source": "lever"}
    bad = a | {"url": "javascript:alert(1)", "company": "Evil"}
    assert rank.store([a, b, bad]) == {"new": 1, "filtered": 0, "drop": 1, "seen": 1}


def test_unusual_requirement_is_detected():
    text = "Apply by email. Share a document listing any 2 flaws you find in our app. Thanks."
    rank.store([sources.job("x", "https://a.b/c", "Rido", "Software Intern", "Remote", text)])
    assert "flaws" in db.row("SELECT unusual FROM jobs")["unusual"]


def test_obfuscated_email():
    assert sources.find_email("write to jobs [at] acme [dot] dev.") == "jobs@acme.dev"
    assert sources.find_email("a@b.com.https://b.com") == "a@b.com"


def usage(session, week, resets=9e9):
    db.set_state("claude_usage", {"ts": time.time(), "windows": {"five_hour": {"utilization": session, "resetsAt": resets}, "seven_day": {"utilization": week, "resetsAt": 9e9}}})


def test_scoring_follows_the_allowance_not_a_daily_count(monkeypatch):
    for n in range(60):
        make_job(fingerprint=f"big{n}", source="big", prescore=90)
    small = make_job(fingerprint="small", source="small", prescore=40)
    seen = []
    def ask(purpose, system, prompt, schema, effort="low"):
        ids = [x["id"] for x in json.loads(prompt)["listings"]]
        seen.extend(ids)
        usage(0.1 * len(seen) / 10, 0.1)  # each batch uses another tenth
        return {"jobs": [dict(id=i, score=50, track="sde", why="", red_flags=[], unusual_requirements=[], clash="no") for i in ids]}
    monkeypatch.setattr(llm, "ask", ask)
    assert rank.score_new() == 60 and small in seen[:10]  # stops on reaching 60% of the session
    assert rank.score_new() == 0
    usage(0.9, 0.1, resets=time.time() - 1)  # the session has reset
    assert rank.score_new() == 1


def test_allowance_check():
    assert llm.spare()  # nothing known yet, so one try is fine
    db.set_state("claude_usage", {"ts": time.time(), "windows": {}})
    assert not llm.spare()
    db.set_state("claude_usage", {"ts": time.time() - 2000, "windows": {}})
    assert llm.spare()
    usage(0.3, 0.9)
    assert not llm.spare()
    usage(0.3, 0.3)
    assert llm.spare()


def test_scoring_makes_way_for_other_work(monkeypatch):
    for n in range(30):
        make_job(fingerprint=f"j{n}")
    def ask(purpose, system, prompt, schema, effort="low"):
        db.enqueue("message", job_id=1)
        return {"jobs": [dict(id=x["id"], score=50, track="sde", why="", red_flags=[], unusual_requirements=[], clash="no") for x in json.loads(prompt)["listings"]]}
    monkeypatch.setattr(llm, "ask", ask)
    assert rank.score_new() == 10


# --- sending

def test_unapproved_message_is_never_sent(smtp):
    i = make_draft()
    mail.send(i)
    assert smtp == [] and status(i) == "draft"


def test_approved_message_sends_exactly_once(smtp):
    i = make_draft()
    mail.approve(i)
    mail.send(i)
    mail.send(i)
    assert len(smtp) == 1 and smtp[0]["To"] == "f@acme.com" and status(i) == "sent"


def test_change_after_approval_blocks_sending(smtp):
    i = make_draft()
    mail.approve(i)
    db.run("UPDATE outbox SET body='changed' WHERE id=?", i)
    with pytest.raises(mail.NotAllowed):
        mail.send(i)
    assert smtp == [] and status(i) == "draft"


def test_placeholders_and_repeat_contacts_are_refused(smtp):
    with pytest.raises(mail.NotAllowed, match="placeholders"):
        mail.approve(make_draft(body="I can work [[hours]]"))
    mail.approve(make_draft())
    with pytest.raises(mail.NotAllowed, match="already contacted"):
        mail.approve(make_draft(to_addr="F@acme.com"))


def test_daily_cap_delays_sending(smtp):
    for _ in range(config.settings()["email"]["daily_cap"]):
        make_draft(status="sent", sent_at=time.time(), to_addr="other@x.com")
    i = make_draft()
    mail.approve(i)
    mail.send(i)
    assert smtp == [] and status(i) == "approved"
    assert db.row("SELECT 1 x FROM tasks WHERE kind='send' AND run_after>?", time.time())


def test_pause_holds_sends(smtp):
    i = make_draft()
    mail.approve(i)
    db.set_state("paused", True)
    assert worker.step() is False and smtp == []
    db.set_state("paused", False)
    assert worker.step() is True and len(smtp) == 1


def test_crash_while_sending_is_not_resent(smtp):
    i = make_draft(status="sending")
    worker.recover()
    mail.send(i)
    assert smtp == [] and status(i) == "unknown"


def test_a_normal_password_is_never_used(monkeypatch):
    assert config.mail_password() == "abcdefghijklmnop"
    monkeypatch.setenv("GMAIL_APP_PASSWORD", "MyRealPassw0rd!")
    assert config.mail_password() == "" and not config.mail_ready()
    mail.poll()  # would fail the test if it tried to connect
    with pytest.raises(mail.NotAllowed, match="isn't connected"):
        mail.approve(make_draft())


# --- inbox

def test_reply_is_linked_and_goes_back_in_the_same_thread():
    from email.message import EmailMessage
    sent = make_draft(status="sent", message_id="<a@gmail.com>")
    m = db.row("SELECT * FROM outbox WHERE id=?", sent)
    msg = EmailMessage()
    msg["From"], msg["Subject"], msg["Message-ID"], msg["References"] = "Founder <other@acme.com>", "Re: Hi", "<b@acme.com>", "<a@gmail.com>"
    msg.set_content("Can we talk?")
    for _ in range(2):
        mail.take(msg, [], {"<a@gmail.com>": m}, {})
    got = db.rows("SELECT * FROM inbound")
    assert len(got) == 1 and got[0]["job_id"] == m["job_id"]
    out = db.row("SELECT * FROM outbox WHERE id=?", draft.reply(got[0]["id"], "Yes"))
    assert out["in_reply_to"] == "<b@acme.com>" and out["to_addr"] == "other@acme.com" and out["subject"] == "Re: Hi"


def test_alert_email_links_are_extracted():
    markup = ('<table><tr><td><a href="https://www.linkedin.com/comm/jobs/view/123/?trackingId=z">Software Intern<br>Acme · India (Remote)</a></td></tr></table>'
              '<a href="https://www.linkedin.com/help">Help</a>')
    found = mail.alert_jobs(markup, "linkedin.com")
    assert [(j["url"], j["title"], j["company"], j["location"]) for j in found] == \
        [("https://www.linkedin.com/comm/jobs/view/123/", "Software Intern", "Acme", "Remote")]


def test_unstop_tracking_links_are_unwrapped():
    markup = ('<a href="https://mstats.dare2compete.com/CL0/https:%2F%2Funstop.com%2Finternships%2Fsoftware-intern-acme-123%3Futm=x/1/0100-a/b=1">Software Intern</a>'
              '<a href="https://mstats.dare2compete.com/CL0/https:%2F%2Funstop.com%2F/1/0100-a/b=1">Home</a>')
    assert [(j["url"], j["title"]) for j in mail.alert_jobs(markup, "unstop.com")] == \
        [("https://unstop.com/internships/software-intern-acme-123", "Software Intern")]


# --- briefs

PAGE = """<div class="detail_view"><div>Data Analytics</div><div>Start Date</div><div>Starts immediately</div><div>Duration</div><div>2 Months</div>
<div>Stipend</div><div>₹ 20,000 - 30,000 /month</div><div>APPLY BY</div><div>16 Jan' 27</div><div>1000+ applicants</div><div>Part time</div>
<div>About the work from home job/internship</div><div>Clean data.</div><div>Fixed pay:</div><div>₹ 15,000 /month</div>
<div>About Acme</div><div class="company_info"><a href="https://acme.in/">Website</a></div><div>Hiring since September 2026</div>
<div>150 opportunities posted</div><div>110 candidates hired</div><div>Apply now</div><div>Sign up to continue</div></div>"""
INFO = {"about": "x", "facts": [], "confidence": "medium", "outside_evidence": False, "concerns": [], "sources": ["https://ok.in/a", "javascript:alert(1)"]}


def brief_of(i):
    return {"id": i, "summary": "s", "company": "c", "role": [], "wants": [], "apply": ["Open it"], "watch": [], "not_open_to_student": ""}


def test_internshala_page_facts():
    facts, text = brief.read_internshala(PAGE)
    assert facts == {"duration": "2 Months", "start": "Starts immediately", "pay": "₹ 20,000 - 30,000 /month", "fixed_pay": "₹ 15,000 /month",
                     "apply_by": "2027-01-16", "applicants": "1000+", "part_time": True, "website": "https://acme.in/",
                     "hiring_since": "September 2026", "roles_posted": "150", "people_hired": "110"}
    assert "Clean data." in text and "Sign up" not in text
    assert brief.trust(facts, INFO) == "caution" and brief.trust({}, INFO) == "unconfirmed"
    assert brief.trust(facts, INFO | {"outside_evidence": True}) == "confirmed"


def test_briefs_research_each_company_once_without_your_details(monkeypatch):
    calls = []
    def ask(purpose, system, prompt, schema, web=False, **k):
        calls.append((purpose, web, prompt))
        return json.loads(json.dumps(INFO)) if web else {"briefs": [brief_of(r["id"]) for r in json.loads(prompt)["roles"]] + [brief_of(999)]}
    monkeypatch.setattr(llm, "ask", ask)
    first, second = make_job(company="Acme Pvt Ltd"), make_job(company="Acme", contact_email=None)
    assert brief.write_briefs() == 2 and not brief.due()
    assert [c[:2] for c in calls] == [("company research", True), ("briefs", False)]
    person = config.profile()["identity"]
    assert not any(str(person[k]) in calls[0][2] for k in ("name", "email", "college"))
    shown = api.job(first)
    assert shown["brief"]["apply"] == ["Open it"] and shown["research"]["sources"] == ["https://ok.in/a"] and shown["channel"] == "email"
    assert api.job(second)["channel"] == "site"
    assert len(api.jobs(view="new,skipped")) == 2


def test_failed_briefs_stop_retrying_but_limits_dont_count(monkeypatch):
    make_job()
    def limited(*a, **k): raise llm.LimitReached("limit")
    def broken(*a, **k): raise llm.LLMError("bad")
    monkeypatch.setattr(llm, "ask", limited)
    for _ in range(3):
        with pytest.raises(llm.LimitReached): brief.write_briefs()
    assert brief.due()
    monkeypatch.setattr(llm, "ask", broken)
    for _ in range(2):
        with pytest.raises(llm.LLMError): brief.write_briefs()
    assert not brief.due()


def test_closed_roles_leave_the_list():
    old, fresh_one = make_job(apply_by="2020-01-01"), make_job(apply_by="2999-01-01")
    brief.close_expired()
    assert db.row("SELECT status s FROM jobs WHERE id=?", old)["s"] == "filtered"
    assert db.row("SELECT status s FROM jobs WHERE id=?", fresh_one)["s"] == "new"


def test_unclosed_paragraphs_keep_their_breaks():
    assert sources.find_email(sources.text_of("Kaida | Remote<p>Email: max@kaida.dev<p>LLM note")) == "max@kaida.dev"


# --- scoring order and notifications

def scorer(monkeypatch, score=80):
    seen = []
    def ask(purpose, system, prompt, schema, **k):
        jobs = json.loads(prompt)["listings"]
        seen.extend(j["id"] for j in jobs)
        return {"jobs": [{"id": j["id"], "score": score, "track": "sde", "why": "w", "red_flags": [], "unusual_requirements": [], "clash": "no"} for j in jobs]}
    monkeypatch.setattr(llm, "ask", ask)
    return seen


def checked_job(company, outside, posted="1", **kw):
    db.run("INSERT INTO companies VALUES(?,?,?,?)", brief.company_key(company), company, json.dumps(INFO | {"outside_evidence": outside}), time.time())
    return make_job(company=company, facts=json.dumps({"roles_posted": posted}), brief="{}", **kw)


def test_real_companies_are_scored_first_and_mass_posters_stay_quiet(monkeypatch):
    bulk = checked_job("Bulk", False, "300", prescore=99)
    small = checked_job("Small", False, prescore=50)
    real = checked_job("Real", True, prescore=10)
    seen = scorer(monkeypatch)
    assert rank.score_new() == 3 and seen == [real, small, bulk]
    [n] = api.notices(after=0)["items"]
    assert n["title"] == "2 strong matches" and n["body"] == "Real, Small"


def test_weak_matches_do_not_notify(monkeypatch):
    make_job()
    scorer(monkeypatch, 60)
    rank.score_new()
    assert api.notices(after=0)["items"] == []


def test_a_new_phone_starts_from_now():
    db.notify("old", "b", "roles")
    first = api.notices()
    assert first["items"] == []
    db.notify("new", "b", "roles")
    assert [n["title"] for n in api.notices(after=first["last"])["items"]] == ["new"]


def test_scoring_waits_for_briefs_and_does_not_repeat_at_once(monkeypatch):
    monkeypatch.setattr(config, "mail_ready", lambda: False)
    db.set_state("last_search", time.time())
    queued = lambda: [t["kind"] for t in db.rows("SELECT kind FROM tasks WHERE status='queued'")]  # noqa: E731
    i = make_job()
    worker.schedule()
    assert queued() == ["brief"]
    db.run("UPDATE tasks SET status='done'")
    db.run("UPDATE jobs SET brief='{}' WHERE id=?", i)
    worker.schedule()
    assert queued() == ["score"]
    db.run("UPDATE tasks SET status='failed'")
    worker.schedule()
    assert queued() == []


def test_student_roles_count_as_openings():
    hit = sources.STUDENT_ROLE.search
    assert hit("Taskdesk | Software Engineer, Student Software Engineer (part-time) | REMOTE") and hit("Working student, data")
    assert not hit("Acme | Senior Engineer | Remote | tools for students, Full-time")


def test_only_a_complete_build_is_offered_to_the_phone():
    folder = config.data_dir() / "app"
    folder.mkdir()
    good = hashlib.sha256(b"apk").hexdigest()
    with pytest.raises(actions.Refused): actions.publish("0.4.0+4", good)
    (folder / f"{good}.apk").write_bytes(b"cut")
    with pytest.raises(actions.Refused): actions.publish("0.4.0+4", good)
    (folder / f"{good}.apk").write_bytes(b"apk")
    actions.publish("0.4.0+4", good)
    assert api.summary()["app"] == {"version": "0.4.0", "build": 4, "sha256": good}


# --- web search, sharing and eligibility

def unstop_role(n, **kw):
    return {"url": f"https://unstop.com/internships/backend-internship-acme{n}-{n}", "company": f"Acme{n}", "title": "Backend internship", "remote": True,
            "pay": "₹ 15,000 /month", "duration": "3 Months", "apply_by": "", "closed": False, "details": "Python APIs."} | kw


def test_only_real_open_remote_unstop_roles_are_kept(monkeypatch):
    roles = [unstop_role(1850001, apply_by="2999-01-10"), unstop_role(1850002), unstop_role(1700000), unstop_role(1850003, closed=True),
             unstop_role(1850004, apply_by="2020-01-01"), unstop_role(1850005, remote=False)]
    def ask(*a, seen=None, **k):
        seen.append(" ".join(r["url"] for r in roles))
        return {"roles": roles + [unstop_role(1850006)]}  # the last was never in the results
    monkeypatch.setattr(llm, "ask", ask)
    assert discover.unstop()["new"] == 2
    kept = db.rows("SELECT * FROM jobs ORDER BY id")
    assert [j["company"] for j in kept] == ["Acme1850001", "Acme1850002"]
    assert kept[0]["apply_by"] == "2999-01-10" and brief.channel(kept[0]) == "unstop" and "still open" in kept[1]["description"]
    assert discover.unstop()["new"] == 0


def test_useful_company_boards_are_followed(monkeypatch):
    def ask(*a, seen=None, **k):
        seen.append("https://jobs.ashbyhq.com/good/1 https://jobs.ashbyhq.com/good/2 https://jobs.lever.co/gone/1 https://jobs.ashbyhq.com/far/1")
        return {"companies": 3}
    monkeypatch.setattr(llm, "ask", ask)
    monkeypatch.setattr(sources, "ashby", lambda b: [sources.job("ashby", f"https://jobs.ashbyhq.com/{b}/1", b, "Backend Intern", "India (Remote)" if b == "good" else "Berlin")])
    def gone(b): raise ValueError("404")
    monkeypatch.setattr(sources, "lever", gone)
    assert discover.boards() == ["good"] and db.get_state("boards") == {"ashby": ["good"]}
    assert discover.boards() == []


def test_roles_missing_from_a_fully_read_feed_are_closed():
    gone, kept = make_job(source="lever", url="https://l/1"), make_job(source="lever", url="https://l/2")
    feed = [{"source": "lever", "url": "https://l/2"}]
    state = lambda i: db.row("SELECT status s FROM jobs WHERE id=?", i)["s"]  # noqa: E731
    worker.close_removed(feed, {"lever: a": 1, "lever: b": "failed: x"})
    assert state(gone) == "new"
    worker.close_removed(feed, {"lever: a": 1, "lever: b": 0})
    assert state(gone) == "filtered" and state(kept) == "new"


def test_wrong_graduation_year_is_filtered_unless_you_added_it(monkeypatch):
    def ask(purpose, system, prompt, schema, web=False, **k):
        if web:
            return dict(INFO)
        sent = json.loads(prompt)
        assert sent["student"]["graduates"] == 2028
        return {"briefs": [brief_of(r["id"]) | {"not_open_to_student": "only for 2027 graduates"} for r in sent["roles"]]}
    monkeypatch.setattr(llm, "ask", ask)
    found, mine = make_job(), make_job(source="added by you")
    brief.write_briefs()
    assert db.row("SELECT status s, filter_reason r FROM jobs WHERE id=?", found) == {"s": "filtered", "r": "only for 2027 graduates"}
    assert db.row("SELECT status s FROM jobs WHERE id=?", mine)["s"] == "new"


OPENING = {"is_opening": True, "instead": "", "company": "Isomorph", "title": "FDE internship", "location": "Remote", "pay": ""}


def added(a):
    return next(x for x in adding.recent() if x["id"] == a)


def test_a_link_alone_is_opened_and_followed(monkeypatch):
    with pytest.raises(actions.Refused): adding.begin()
    with pytest.raises(actions.Refused): adding.begin("", "ftp://x.com/a")
    asked = []
    monkeypatch.setattr(llm, "ask", lambda p, s, text, *a, **k: asked.append(text) or dict(OPENING))
    monkeypatch.setattr(adding, "fetch", lambda url: ("<title>FDE at Isomorph</title><body><nav>Menu</nav><p>" + "We need interns. " * 30 + "a@iso.ai</p></body>", url))
    a = adding.begin("https://jobs.lever.co/iso/1?utm_source=x")
    assert added(a)["status"] == "reading" and api.summary()["adding"] == 1 and "adding" in api.summary()["working"]
    assert adding.begin(url="https://jobs.lever.co/iso/1") == a  # tapped twice
    assert adding.step() and not adding.step()
    got = added(a)
    assert got["status"] == "added" and got["job"]["company"] == "Isomorph" and "We need interns" in asked[0] and "Menu" not in asked[0]
    j = db.row("SELECT * FROM jobs")
    assert (j["url"], j["contact_email"], j["source"]) == ("https://jobs.lever.co/iso/1", "a@iso.ai", "added by you")
    again = added(adding.begin(url="https://jobs.lever.co/iso/1/apply?lever-source=li"))
    assert again["status"] == "known" and again["job"]["id"] == j["id"] and len(db.rows("SELECT * FROM jobs")) == 1


def test_a_link_that_cant_be_read_is_kept_until_you_paste_the_text(monkeypatch):
    monkeypatch.setattr(adding, "public", lambda url: None)
    monkeypatch.setattr(llm, "ask", lambda *a, **k: dict(OPENING))
    a = adding.begin("Linkedin", "https://www.linkedin.com/jobs/search-results/?currentJobId=4503389961&eBP=x")
    adding.step()
    got = added(a)
    assert got["status"] == "needs_text" and "LinkedIn" in got["note"] and got["url"] == "https://www.linkedin.com/jobs/view/4503389961/"
    assert api.summary()["adding_stuck"] == 1
    with pytest.raises(actions.Refused): adding.change(a, "text", "short")
    adding.change(a, "text", "We are hiring an FDE intern at Isomorph.")
    adding.step()
    assert added(a)["status"] == "added" and api.summary()["adding_stuck"] == 0
    assert added(adding.begin(url="https://in.linkedin.com/jobs/view/fde-intern-at-iso-4503389961?trk=a"))["status"] == "known"


def test_a_short_post_is_enough_when_the_page_is_closed(monkeypatch):
    monkeypatch.setattr(adding, "public", lambda url: None)
    monkeypatch.setattr(llm, "ask", lambda *a, **k: dict(OPENING))
    a = adding.begin("Isomorph is hiring FDE interns, remote. Write to us if you like hard problems.", "https://www.linkedin.com/posts/x")
    adding.step()
    assert added(a)["status"] == "added"


def test_what_isnt_a_role_says_so_and_can_be_removed(monkeypatch):
    monkeypatch.setattr(llm, "ask", lambda *a, **k: OPENING | {"is_opening": False, "instead": "a list of many internships"})
    a = adding.begin("internships " * 30)
    adding.step()
    assert added(a)["note"] == "This looks like a list of many internships."
    adding.change(a, "remove")
    assert adding.recent() == []
    def broken(*a, **k): raise RuntimeError("x")
    monkeypatch.setattr(llm, "ask", broken)
    a = adding.begin("internships " * 30)
    adding.step(); adding.step()
    assert added(a)["status"] == "failed"


def test_you_are_notified_only_when_you_werent_watching(monkeypatch):
    monkeypatch.setattr(llm, "ask", lambda *a, **k: dict(OPENING))
    a = adding.begin("We are hiring. " * 30)
    assert adding.waiting() == 1
    adding.step()
    db.run("UPDATE additions SET done_at=done_at-10")
    adding.announce(); adding.announce()
    assert [n["title"] for n in db.rows("SELECT * FROM notices")] == ["Added: Isomorph"] and adding.waiting() == 0
    b = adding.begin("We are hiring too. " * 30)
    adding.step()
    added(b)  # on screen
    db.run("UPDATE additions SET done_at=done_at-10 WHERE id=?", b)
    adding.announce()
    assert len(db.rows("SELECT * FROM notices")) == 1 and added(b)["status"] == "known" and a != b


def test_only_public_pages_are_opened():
    for url in ("http://127.0.0.1:8765/", "http://169.254.169.254/latest/meta-data/", "http://[::1]/", "http://10.0.0.1/"):
        with pytest.raises(adding.Unreadable): adding.public(url)


def test_web_answers_expose_the_raw_results(monkeypatch):
    out = [{"type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {"five_hour": {"utilization": 0.4}}}}, {"type": "user", "message": {"content": [{"type": "tool_result", "content": "https://real.link"}]}},
           {"type": "result", "structured_output": {"a": 1}}]
    monkeypatch.setattr(llm.subprocess, "run", lambda *a, **k: type("P", (), {"stdout": json.dumps(out), "stderr": ""}))
    seen = []
    assert llm.ask("p", "s", "x", {}, web=True, seen=seen) == {"a": 1} and seen == ["https://real.link"]
    assert db.get_state("claude_usage")["windows"]["five_hour"]["utilization"] == 0.4


# --- sending from your own mail app

def test_phone_mail_is_checked_then_marked_sent_by_you(smtp, from_phone):
    i = make_draft()
    text = dict(to_addr="f@acme.com", subject="Hi", body="Hello")
    with pytest.raises(mail.NotAllowed): actions.message(i, "send", **text)  # the server no longer sends
    with pytest.raises(mail.NotAllowed): actions.message(i, "hand_over", **text | {"body": "[[x]]"})
    db.set_state("paused", True)
    with pytest.raises(mail.NotAllowed): actions.message(i, "hand_over", **text)
    db.set_state("paused", False)
    actions.message(i, "hand_over", **text)
    assert status(i) == "draft" and smtp == []  # opening the mail app isn't proof it went out
    actions.message(i, "sent_by_me", **text)
    assert status(i) == "sent" and db.row("SELECT status FROM jobs")["status"] == "applied"
    again = make_draft()
    with pytest.raises(mail.NotAllowed): actions.message(again, "hand_over", **text)
    db.run("UPDATE outbox SET to_addr='x@y.com'")
    for _ in range(config.settings()["email"]["daily_cap"]):
        make_draft(status="sent", sent_at=time.time(), to_addr="z@y.com")
    with pytest.raises(mail.NotAllowed): actions.message(again, "hand_over", **text)


def test_pasted_reply_can_be_answered_from_the_phone(from_phone):
    j = make_job(contact_email=None, status="applied")
    inbound = actions.add_reply(j, f"To: {config.profile()['identity']['email']}\nFrom: Ann <ann@acme.com>\nCan we talk?")
    m = db.row("SELECT * FROM inbound WHERE id=?", inbound)
    assert m["from_addr"] == "ann@acme.com" and db.row("SELECT status FROM jobs")["status"] == "in conversation"
    i = actions.respond(inbound, "exact", "Yes, Monday works.")
    reply = db.row("SELECT * FROM outbox WHERE id=?", i)
    assert reply["status"] == "draft" and reply["in_reply_to"] is None
    actions.message(i, "sent_by_me", "ann@acme.com", reply["subject"], reply["body"])
    assert db.row("SELECT handled FROM inbound")["handled"] == 1 and db.row("SELECT status FROM jobs")["status"] == "in conversation"
    with pytest.raises(actions.Refused): actions.add_reply(j, " ")


def test_inbox_check_copes_with_mail_sent_from_the_phone(monkeypatch):
    make_draft(status="sent", sent_at=1)
    queries = []
    class Box:
        def __init__(self, *a, **k): pass
        def __enter__(self): return self
        def __exit__(self, *a): return False
        def login(self, *a): pass
        def select(self, *a, **k): pass
        def uid(self, kind, _, query): queries.append(query); return "OK", [b""]
    monkeypatch.setattr(mail.imaplib, "IMAP4_SSL", Box)
    mail.poll()
    assert queries and not any("None" in q for q in queries)


# --- application forms and tracking

def field(i, label, kind="text", options=(), filled=False):
    return dict(id=i, kind=kind, label=label, options=list(options), filled=filled, required=True)


def test_form_basics_are_instant_and_personal_questions_are_left(monkeypatch):
    who = config.profile()["identity"]
    db.run("INSERT INTO answers VALUES('Are you a citizen of India?','Yes',1)")
    j = make_job(contact_email=None, packet=json.dumps({"note": "My note", "answers": [{"question": "Why us?", "answer": "Because.", "needs_student": False}]}))
    fields = [field(0, "Full name"), field(1, "Email"), field(2, "LinkedIn URL"), field(3, "Resume", "file"), field(4, "Gender", "select", ["Male", "Female"]),
              field(5, "Do you need visa sponsorship?", "radio", ["Yes", "No"]), field(6, "Why us?", "long"), field(7, "Cover letter", "long"),
              field(8, "I agree to the privacy policy", "checkbox", ["Yes"]), field(9, "Current company"), field(10, "Phone", filled=True),
              field(11, "Are you a citizen of India?", "radio", ["yes ", "no"]), field(12, "WhatsApp updates", "radio", ["Yes - I consent", "No"])]
    r = forms.fill(j, fields)
    got = {a["id"]: a["value"] for a in r["answers"]}
    assert got == {0: who["name"], 1: who["email"], 2: who["linkedin"], 6: "Because.", 7: "My note", 11: "yes "}
    assert r["left"] == [4, 5, 8, 12] and r["todo"] == [9]
    assert db.row("SELECT status FROM jobs")["status"] == "doing myself"


def test_claude_writes_only_what_fits_the_form(monkeypatch):
    j, sent = make_job(), {}
    def ask(purpose, system, prompt, schema, **k):
        sent.update(json.loads(prompt))
        return {"answers": [dict(id=1, answer="Weekdays", needs_student=False), dict(id=2, answer="Maybe", needs_student=False),
                            dict(id=3, answer="", needs_student=True), dict(id=99, answer="x", needs_student=False)]}
    monkeypatch.setattr(llm, "ask", ask)
    r = forms.fill(j, [field(1, "When can you work?"), field(2, "Full time?", "radio", ["Yes", "No"]), field(3, "Where do you live?"), field(4, "Race")], write=True)
    assert r["answers"] == [{"id": 1, "value": "Weekdays"}] and sorted(r["left"]) == [2, 3, 4] and r["todo"] == []
    assert [q["id"] for q in sent["form"]] == [1, 2, 3]


def test_college_address_is_used_unless_a_gmail_is_asked_for():
    college = config.profile()["identity"]["email"]
    r = forms.fill(make_job(), [field(0, "Email"), field(1, "Gmail address"), field(2, "Google account email"), field(3, "Personal email")])
    assert [a["value"] for a in r["answers"]] == [college, "me@gmail.com", "me@gmail.com", college]
    assert "me@gmail.com" not in json.dumps(facts_for())
    assert facts_for(description="Send your resume and Gmail ID")["gmail_because_they_asked"] == "me@gmail.com"


def test_form_addresses():
    site = lambda url: forms.url_of({"url": url}, "site")  # noqa: E731
    assert site("https://jobs.lever.co/acme/1-a?x=1") == "https://jobs.lever.co/acme/1-a/apply"
    assert site("https://jobs.ashbyhq.com/acme/1-a") == "https://jobs.ashbyhq.com/acme/1-a/application"
    assert site("https://jobs.ashbyhq.com/acme/1-a/application") == "https://jobs.ashbyhq.com/acme/1-a/application"
    assert forms.url_of({"url": "https://internshala.com/x"}, "internshala") is None and site("http://a.b") is None
    assert site("https://news.ycombinator.com/item?id=1") is None


def test_status_follows_emails_and_never_goes_backwards(monkeypatch):
    a, b = make_job(company="interview-kickstart", contact_email=None), make_job(company="Other Co", contact_email=None)
    assert track.searches() == []
    actions.decide(a, "applied"); actions.decide(b, "applied")
    assert db.row("SELECT stage FROM jobs WHERE id=?", a)["stage"] == "applied" and 'SUBJECT "interview kickstart"' in track.searches()
    track.noticed("news@shop.com", "Shop", "Big sale", "x")
    assert not db.rows("SELECT * FROM tasks WHERE kind='track'")
    track.noticed("hr@ik.com", "HR", "Your Interview Kickstart application", "Call on Monday")
    track.noticed("no-reply@ashbyhq.com", "Hiring", "Thanks", "x")
    assert [json.loads(t["payload"])["job_ids"] for t in db.rows("SELECT payload FROM tasks WHERE kind='track'")] == [[a], [b, a]]
    reply = heard(a, "interview", "Call on Monday.")
    monkeypatch.setattr(llm, "ask", lambda *x, **k: dict(reply))
    assert flow.read([a], "x") == a
    assert db.rows("SELECT title FROM notices") == [{"title": "interview-kickstart: Interview"}]
    reply["stage"] = "received"
    flow.read([a], "x")
    reply |= {"job_id": 999, "stage": "offer"}
    assert flow.read([a], "x") is None and db.row("SELECT stage FROM jobs WHERE id=?", a)["stage"] == "interview"


def test_job_site_emails_are_matched_by_their_text(monkeypatch):
    url = "https://internshala.com/internship/detail/x"
    a = make_job(company="Mariox Software Private Limited", url=url + "1", status="preparing", found_at=time.time())
    make_job(company="Elsewhere", url="https://jobs.lever.co/a", status="applied", found_at=time.time())
    m = mail.EmailMessage()
    m["From"], m["Subject"] = "Internshala <student@updates.internshala.com>", "You have a new message"
    m.set_content("x")
    m.add_alternative('<p>Mariox wants to talk.</p><a href="https://internshala.com/chat/1">Reply now</a><a href="https://i.com/u">Unsubscribe</a>', subtype="html")
    m = mail.email.message_from_bytes(m.as_bytes())
    mail.take(m, ["internshala.com"], {}, {})
    p = json.loads(db.row("SELECT payload FROM tasks WHERE kind='track'")["payload"])
    assert p["job_ids"] == [a] and "Reply now: https://internshala.com/chat/1" in p["text"] and "Unsubscribe" not in p["text"]
    reply = heard(a, "interview", "They want to talk.", [dict(kind="other", title="Answer in the chat", url="https://internshala.com/chat/1")])
    monkeypatch.setattr(llm, "ask", lambda *x, **k: dict(reply))
    assert worker.step()
    assert db.row("SELECT status, stage FROM jobs WHERE id=?", a) == {"status": "applied", "stage": "interview"} and flow.open_steps(a)[0]["url"]
    n = len(db.rows("SELECT * FROM notices"))
    reply = heard(0)
    flow.read([a], "advert", site="internshala.com")
    reply = heard(0, "received", "Got it.")
    flow.read([a], "confirmation", site="internshala.com")
    assert len(db.rows("SELECT * FROM notices")) == n
    reply = heard(0, "rejected", "Not selected.")
    flow.read([a], "unclear", site="internshala.com")
    assert db.rows("SELECT title FROM notices ORDER BY id")[-1]["title"] == "Internshala wrote about an application"
    assert db.row("SELECT stage FROM jobs WHERE id=?", a)["stage"] == "interview"
    assert track.core("Mariox Software Private Limited") == " mariox software " and not track.site_of("a@notinternshala.com")


def heard(job_id, stage="none", note="", steps=(), warning="", finished=()):
    return {"job_id": job_id, "stage": stage, "note": note, "warning": warning, "finished": list(finished), "steps": [
        {"kind": "other", "title": "Do it", "detail": "", "due": "", "url": "", "reply": ""} | s for s in steps]}


def test_a_message_becomes_steps_and_the_work_carries_on(monkeypatch):
    j = make_job(status="applied", stage="applied")
    text = "Please fill https://forms.gle/abc by Friday, and tell us if Monday works."
    answers = [heard(j, "task", "Form due Friday.", [dict(kind="form", title="Fill their form", due="2999-01-01", url="https://forms.gle/abc"),
                     dict(kind="form", title="Invented link", url="https://evil.example/x"), dict(kind="reply", title="Answer about Monday", reply="Say [[yes or no]]"),
                     dict(kind="task", title="Do the test")]),
               {"subject": "x", "body": "Monday [[works]].", "choice": ""}, {"plan": "- Practise"}]
    monkeypatch.setattr(llm, "ask", lambda *a, **k: answers.pop(0))
    actions.add_reply(j, text)
    assert flow.working(j)
    while worker.step(): pass
    steps = {s["title"]: s for s in flow.open_steps(j)}
    assert steps["Fill their form"]["url"] and steps["Invented link"]["url"] is None and steps["Do the test"]["plan"] == "- Practise"
    made = steps["Answer about Monday"]["outbox_id"]
    assert db.row("SELECT status, inbound_id FROM outbox WHERE id=?", made) == {"status": "draft", "inbound_id": 1}  # drafted, never sent
    moves = flow.moves(db.row("SELECT * FROM jobs"))
    assert [m["key"] for m in moves][:3] == ["draft", "fill", "update"] and not {"prepare", "applied", "email"} & {m["key"] for m in moves}
    mail.went_out(db.row("SELECT * FROM outbox WHERE id=?", made))
    assert "Answer about Monday" not in [s["title"] for s in flow.open_steps(j)]
    answers.append(heard(0, finished=[steps["Do the test"]["id"], 999]))
    actions.update(j, "I finished the test")
    while worker.step(): pass
    assert "Do the test" not in [s["title"] for s in flow.open_steps(j)]
    for s in flow.open_steps(j):
        actions.step(s["id"], "done")
    assert db.row("SELECT stage FROM jobs")["stage"] == "waiting"
    answers.append(heard(j, "rejected", "No."))
    flow.read([j], "x")
    assert flow.open_steps(j) == [] and "skip" in [m["key"] for m in flow.moves(db.row("SELECT * FROM jobs"))]


def test_suspicious_requests_are_flagged_and_not_worked_on(monkeypatch):
    j = make_job(status="applied", stage="applied")
    monkeypatch.setattr(llm, "ask", lambda *a, **k: heard(j, "offer", "Pay to join.", [dict(kind="reply", title="Confirm", url="")], warning="They ask for a deposit."))
    flow.read([j], "Pay 999")
    assert flow.open_steps(j)[0]["warning"] and not db.rows("SELECT * FROM tasks")
    assert "deposit" in db.row("SELECT body FROM notices")["body"]


def test_choices_follow_the_state_of_the_application():
    keys = lambda **k: [m["key"] for m in flow.moves(db.row("SELECT * FROM jobs WHERE id=?", make_job(**{"url": "https://internshala.com/x"} | k)))]  # noqa: E731
    assert keys()[0] == "email" and keys(contact_email=None)[0] == "prepare" and keys(contact_email=None, packet="{}")[0] == "applied"
    assert keys(contact_email=None, url="https://jobs.lever.co/a/1")[0] == "fill"
    assert keys(status="applied", stage="applied") == ["update", "follow_up", "new"] and keys(status="applied", contact_email=None) == ["update", "new"]


def test_follow_up_may_go_to_the_same_person(monkeypatch, from_phone):
    j = make_job(status="applied", stage="applied", stage_at=1)
    make_draft(job_id=j, status="sent", sent_at=1, subject="Backend role")
    monkeypatch.setattr(llm, "ask", lambda *a, **k: {"subject": "x", "body": "Any news?", "choice": ""})
    track.nudge()
    assert worker.step()
    m = db.row("SELECT * FROM outbox ORDER BY id DESC LIMIT 1")
    assert (m["subject"], m["to_addr"], m["status"]) == ("Re: Backend role", "f@acme.com", "draft")
    mail.hand_over(m)


def test_deadlines_are_mentioned_once():
    db.insert("steps", job_id=make_job(), kind="task", title="Test", detail="", due=time.strftime("%Y-%m-%d"), created_at=1)
    flow.remind(); flow.remind()
    assert [n["title"] for n in db.rows("SELECT * FROM notices")] == ["Today: Test"]


def forward(body, subject="Fwd: Next steps", date=None, attach=None):
    m = mail.EmailMessage()
    m["From"], m["To"], m["Subject"] = f"Me <{config.profile()['identity']['email']}>", "me@gmail.com", subject
    m["Date"] = mail.email.utils.formatdate(date or time.time())
    m.set_content(body)
    if attach:
        m.add_attachment(attach)
    return mail.email.message_from_bytes(m.as_bytes())


def test_forwarded_email_updates_the_application(monkeypatch):
    j = make_job(company="Acme", status="doing myself", found_at=time.time())
    reply = heard(j, "interview", "Call on Monday at 5.")
    monkeypatch.setattr(llm, "ask", lambda *a, **k: dict(reply))
    db.set_state("forwards_from", time.time() - 100)
    mail.take(forward("Lunch tomorrow?", "Hello"), [], {}, {})
    mail.take(forward("---------- Forwarded message\nold", date=1), [], {}, {})
    assert not db.rows("SELECT * FROM tasks")
    mail.take(forward(f"---------- Forwarded message ---------\nFrom: Ann <ann@acme.com>\nTo: <{config.profile()['identity']['email']}>\n\nCan we talk?"), [], {}, {})
    assert worker.step()
    job, m = db.row("SELECT status, stage FROM jobs"), db.row("SELECT * FROM inbound")
    assert job == {"status": "in conversation", "stage": "interview"}
    assert (m["from_addr"], m["subject"]) == ("ann@acme.com", "Next steps") and "Can we talk?" in m["body"]
    original = mail.EmailMessage()
    original["From"], original["Subject"] = "no-reply@acme.com", "Update"
    original.set_content("We won't be moving forward.")
    reply |= {"stage": "rejected", "note": ""}
    mail.take(forward("", "Update", attach=original), [], {}, {})
    assert "moving forward" in db.rows("SELECT payload FROM tasks ORDER BY id DESC")[0]["payload"]
    worker.step()
    assert db.row("SELECT stage FROM jobs")["stage"] == "rejected" and len(db.rows("SELECT * FROM inbound")) == 1
    reply["job_id"] = 0
    assert flow.forwarded("x") is None and db.rows("SELECT title FROM notices")[-1]["title"] == "Which application is this about?"


def test_quiet_applications_are_mentioned_once():
    j = make_job()
    actions.set_stage(j, "received")
    track.nudge()
    assert not db.rows("SELECT * FROM notices")
    db.run("UPDATE jobs SET stage_at=1")
    track.nudge(); track.nudge()
    assert len(db.rows("SELECT * FROM notices")) == 1
    with pytest.raises(actions.Refused): actions.set_stage(j, "hired")


# --- questions about a role

def questions(monkeypatch, *replies):
    calls, left = [], list(replies)
    def reply(purpose, system, prompt, schema, web=False, seen=None, **k):
        calls.append((web, json.loads(prompt)))
        r = left.pop(0)
        if isinstance(r, Exception):
            raise r
        if seen is not None:
            seen.append("https://real.link/a")
        return r
    monkeypatch.setattr(llm, "ask", reply)
    return calls


def asked(i):
    return db.row("SELECT * FROM role_questions WHERE id=?", i)


def test_question_is_answered_from_the_listing(monkeypatch):
    j = make_job(description="Stipend:  20k per\nmonth. Remote.")
    calls = questions(monkeypatch, {"answer": "Yes, 20k a month.", "quote": "Stipend: 20k per month", "search": ""},
                      {"answer": "Yes.", "quote": "made up words", "search": ""})
    a = actions.ask_about(j, " Is the stipend mentioned? ")
    assert actions.ask_about(j, "Is the stipend mentioned?") == a  # a double tap doesn't ask twice
    b = actions.ask_about(j, "Remote?")
    assert ask.step() and ask.step() and not ask.step()
    assert asked(a)["status"] == "done" and asked(a)["quote"] == "Stipend: 20k per month" and asked(b)["quote"] == ""
    assert calls[1][1]["earlier"] == [{"question": "Is the stipend mentioned?", "answer": "Yes, 20k a month."}]
    with pytest.raises(actions.Refused): actions.ask_about(j, " ")
    with pytest.raises(actions.Missing): actions.ask_about(999, "x")


def test_web_is_searched_only_when_needed_and_without_you(monkeypatch):
    j = make_job()
    calls = questions(monkeypatch, {"answer": "Not stated.", "quote": "", "search": "Who founded Acme?"},
                      {"found": True, "answer": "Ann Lee.", "sources": ["https://real.link/a", "https://invented.link"]},
                      {"answer": "Not stated.", "quote": "", "search": f"Does Acme hire {config.profile()['identity']['name']}?"})
    a, b = actions.ask_about(j, "Who founded it?"), actions.ask_about(j, "Would they hire me?")
    ask.step(); ask.step()
    assert asked(a)["answer"] == "Ann Lee." and json.loads(asked(a)["sources"]) == ["https://real.link/a"]
    assert [web for web, _ in calls] == [False, True, False] and set(calls[1][1]) == {"today", "company", "website", "question"}
    assert asked(b)["answer"] == "Not stated."


def test_unread_answers_are_notified_and_failures_retried(monkeypatch):
    j = make_job()
    questions(monkeypatch, llm.LimitReached("limit"), {"answer": "A.", "quote": "", "search": ""}, llm.LLMError("x"), llm.LLMError("x"))
    a = actions.ask_about(j, "One?")
    ask.step()
    assert not ask.step() and ask.listed(j)[0]["delayed"] and ask.waiting() == 0  # tried again later
    db.run("UPDATE role_questions SET run_after=0")
    assert ask.waiting() == 1
    ask.step(); ask.announce()
    assert not db.rows("SELECT * FROM notices") and ask.waiting() == 1  # a moment to read it in the app first
    db.run("UPDATE role_questions SET answered_at=answered_at-10")
    ask.announce(); ask.announce()
    assert [(n["title"], n["screen"], n["job_id"]) for n in db.rows("SELECT * FROM notices")] == [("Acme: One?", "ask", j)] and ask.waiting() == 0
    b = actions.ask_about(j, "Two?")
    ask.step(); ask.step()
    assert asked(b)["status"] == "failed" and asked(a)["status"] == "done"
    ask.listed(j)
    db.run("UPDATE role_questions SET answered_at=1")
    ask.announce()
    assert len(db.rows("SELECT * FROM notices")) == 1  # read in the app, so not notified


# --- Claude wrapper and dashboard

def test_claude_runs_without_tools_or_api_key(monkeypatch):
    seen = {}
    class Done:
        stdout = json.dumps({"is_error": False, "structured_output": {"ok": 1}, "modelUsage": {"m": {"inputTokens": 5, "outputTokens": 2, "costUSD": 0.1}}})
        stderr = ""
    def run(cmd, **kw):
        seen.update(cmd=cmd, env=kw["env"])
        return Done
    monkeypatch.setattr(llm.subprocess, "run", run)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "secret")
    assert llm.ask("t", "s", "p", {}) == {"ok": 1}
    assert "ANTHROPIC_API_KEY" not in seen["env"] and seen["cmd"][seen["cmd"].index("--tools") + 1] == ""
    Done.stdout = json.dumps({"is_error": True, "result": "You've hit your limit", "api_error_status": 429})
    with pytest.raises(llm.LimitReached):
        llm.ask("t", "s", "p", {})


def test_dashboard_pages_render_and_reject_forged_requests():
    i = make_draft(body="<script>alert(1)</script>")
    db.insert("inbound", message_id="<x>", job_id=1, from_addr="a@b.c", subject="s", body="b", received_at=1)
    packet = {"note": "n", "plan": "p", "warnings": [], "resume": "docs/r.pdf", "answers": [{"question": "Phone?", "answer": "", "needs_student": True}]}
    db.run("UPDATE jobs SET packet=?", json.dumps(packet))
    client = TestClient(web.app, base_url="http://127.0.0.1")  # no "with": the worker stays off
    for path in ("/", "/?view=filtered&track=sde", "/job/1", "/outbox", "/conversations", "/report", "/profile"):
        page = client.get(path)
        assert page.status_code == 200 and "<script>" not in page.text
    assert client.post(f"/outbox/{i}", data={"action": "send"}).status_code == 403
    assert TestClient(web.app, base_url="http://evil.com").get("/").status_code == 400
    client.post("/job/1/answer", data={"token": web.TOKEN, "question": "Phone?", "answer": "123"})
    assert db.row("SELECT answer FROM answers")["answer"] == "123"


def test_send_button_approves_the_text_on_screen(smtp):
    i = make_draft()
    client = TestClient(web.app, base_url="http://127.0.0.1")
    client.post(f"/outbox/{i}", data={"token": web.TOKEN, "action": "send", "to_addr": "f@acme.com", "subject": "New", "body": "Edited\r\ntext"})
    assert worker.step() and smtp[0]["Subject"] == "New" and smtp[0].get_body().get_content() == "Edited\ntext\n"


def test_a_reply_that_promises_the_resume_carries_it():
    j = make_job(status="applied")
    i = db.insert("inbound", message_id="pasted-1", job_id=j, from_addr="a@acme.com", subject="Hi", body="Send your resume", received_at=1)
    attached = lambda body: db.row("SELECT attachment FROM outbox WHERE id=?", draft.reply(i, body))["attachment"]  # noqa: E731
    assert attached("My updated resume is attached.") and attached("I've attached my CV.") and attached("Monday works.") is None


def test_a_second_gmail_is_only_read_for_alerts(monkeypatch):
    monkeypatch.setenv("ALERTS_GMAIL_ADDRESS", "other@gmail.com")
    monkeypatch.setenv("ALERTS_GMAIL_APP_PASSWORD", "abcd efgh ijkl mnop")
    make_draft(status="sent", sent_at=1)
    alert = (b"From: LinkedIn <jobalerts-noreply@linkedin.com>\r\nSubject: New jobs\r\nMessage-ID: <a1>\r\nContent-Type: text/html\r\n\r\n"
             b'<a href="https://www.linkedin.com/comm/jobs/view/123/">Software Intern<br>Acme \xc2\xb7 India (Remote)</a>')
    seen, refuse = [], []
    class Box:
        def __init__(self, *a, **k): pass
        def __enter__(self): return self
        def __exit__(self, *a): return False
        def login(self, who, password):
            self.who = who
            if refuse and who == "other@gmail.com": raise mail.imaplib.IMAP4.error("no")
        def select(self, box, readonly=False): assert readonly
        def uid(self, kind, uid, query):
            seen.append((self.who, kind, query))
            if kind == "fetch": return "OK", [(b"1", alert)]
            return "OK", [b"7" if self.who == "other@gmail.com" and "linkedin.com" in query else b""]
    monkeypatch.setattr(mail.imaplib, "IMAP4_SSL", Box)
    mail.poll()
    assert db.row("SELECT company, source FROM jobs WHERE url LIKE '%linkedin%'") is not None
    second = [q for who, kind, q in seen if who == "other@gmail.com" and kind == "search"]
    senders = config.settings()["search"]["alert_senders"]
    assert len(second) == len(senders) and all(f'FROM "{s}"' in q for s, q in zip(senders, second))  # nothing else in there is looked at
    seen.clear(); mail.poll()
    assert not [1 for _, kind, _ in seen if kind == "fetch"]  # read once
    refuse.append(1); mail.poll(); mail.poll()
    assert len(db.rows("SELECT 1 x FROM notices WHERE title LIKE 'Your second Gmail%'")) == 1 and db.get_state("mail_checked")


def test_adding_the_second_gmail_keeps_the_rest_of_env():
    import importlib.util
    spec = importlib.util.spec_from_file_location("add_gmail", config.ROOT / "deploy/add-alerts-gmail.py")
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    one = m.with_account("# note\nGMAIL_ADDRESS=a@gmail.com\nGMAIL_APP_PASSWORD=x\n", "b@gmail.com", "p" * 16)
    two = m.with_account(one, "c@gmail.com", "q" * 16)
    assert two == "# note\nGMAIL_ADDRESS=a@gmail.com\nGMAIL_APP_PASSWORD=x\nALERTS_GMAIL_ADDRESS=c@gmail.com\nALERTS_GMAIL_APP_PASSWORD=" + "q" * 16 + "\n"


def test_sources_are_read_every_hour(monkeypatch):
    monkeypatch.setattr(config, "mail_ready", lambda: False)
    searches = lambda: db.row("SELECT COUNT(*) n FROM tasks WHERE kind='search'")["n"]  # noqa: E731
    db.set_state("last_search", time.time() - 3500)
    worker.schedule()
    assert searches() == 0
    db.set_state("last_search", time.time() - 3700)
    worker.schedule()
    db.run("UPDATE tasks SET status='failed'")
    worker.schedule()
    assert searches() == 1  # a failed one waits for the next hour


def test_a_quiet_search_leaves_no_line(monkeypatch):
    monkeypatch.setattr(worker.sources, "fetch_all", lambda: ([], {"remotive": 0}))
    db.set_state("last_discover", time.time())
    worker.search()
    assert not db.row("SELECT id FROM events WHERE kind='search'") and db.get_state("last_search")
    monkeypatch.setattr(worker.sources, "fetch_all", lambda: ([], {"remotive": "failed: x"}))
    worker.search()
    assert db.row("SELECT id FROM events WHERE kind='search'")


def test_an_alert_role_is_as_old_as_its_email():
    from email.message import EmailMessage
    m = EmailMessage()
    m["From"], m["Subject"], m["Date"] = "jobalerts-noreply@linkedin.com", "New jobs", "Thu, 24 Dec 2026 10:00:00 +0530"
    m.set_content('<a href="https://www.linkedin.com/comm/jobs/view/77/">Software Intern<br>Acme · India (Remote)</a>', subtype="html")
    mail.take(m, ["linkedin.com"], {}, {})
    assert db.row("SELECT found_at FROM jobs WHERE url LIKE '%/77/'")["found_at"] == min(mail.sent_at(m), time.time())


def test_linkedin_searches_are_remote_and_newest_first():
    from jobmanager import discover
    found = discover.linkedin()
    assert found and all(s["url"].startswith("https://www.linkedin.com/jobs/search/?keywords=") and "f_WT=2" in s["url"] and "sortBy=DD" in s["url"] for s in found)


JPEG = base64.b64encode(b"\xff\xd8\xff" + b"x" * 50).decode()


def test_screenshots_are_read_and_then_deleted(monkeypatch):
    asked = []
    def read(purpose, system, prompt, schema, images=None):
        asked.append(images)
        return OPENING | {"text": "FDE internship at Isomorph. " * 20}
    monkeypatch.setattr(llm, "ask", read)
    a = adding.begin(images=[JPEG, JPEG])
    assert len(adding.shots(a)) == 2 and added(a)["status"] == "reading"
    adding.step()
    got = added(a)
    assert got["status"] == "added" and asked == [[JPEG, JPEG]] and not adding.shots(a)
    assert "FDE internship at Isomorph" in db.row("SELECT description FROM jobs WHERE id=?", got["job"]["id"])["description"]
    with pytest.raises(actions.Refused): adding.begin(images=["bm90IGEgcGljdHVyZQ=="])
    with pytest.raises(actions.Refused): adding.begin(images=[JPEG] * 13)


def test_screenshots_complete_a_waiting_link_and_a_thin_alert(monkeypatch):
    monkeypatch.setattr(adding, "public", lambda url: None)
    monkeypatch.setattr(llm, "ask", lambda *a, **k: OPENING | {"pay": "15,000", "text": "The whole listing. " * 30})
    link = "https://www.linkedin.com/jobs/view/4503389961/"
    first = adding.begin(url=link)
    adding.step()
    assert added(first)["status"] == "needs_text"
    a = adding.begin(url=link, images=[JPEG])
    adding.step()
    assert added(a)["status"] == "added" and first not in [x["id"] for x in adding.recent()]
    alert = make_job(company="Thin", url="https://www.linkedin.com/comm/jobs/view/77777777/", description="Intern", score=40, brief="{}")
    b = adding.begin(url="https://www.linkedin.com/jobs/view/77777777/?trk=x", images=[JPEG])
    adding.step()
    j = db.row("SELECT * FROM jobs WHERE id=?", alert)
    assert added(b)["status"] == "known" and added(b)["job"]["id"] == alert and "whole listing" in j["description"] and j["score"] is None and j["brief"] is None


def test_a_page_read_on_the_phone_completes_a_thin_alert(monkeypatch):
    monkeypatch.setattr(llm, "ask", lambda *a, **k: dict(OPENING))
    alert = make_job(company="Thin", url="https://www.linkedin.com/comm/jobs/view/88888888/", description="Intern", score=40)
    link = "https://www.linkedin.com/jobs/view/88888888/?trk=x"
    a = adding.begin("The page text. " * 60, link)
    adding.step()
    assert added(a)["job"]["id"] == alert and "page text" in db.row("SELECT description FROM jobs WHERE id=?", alert)["description"]
    assert added(adding.begin("Another long text. " * 90, link))["status"] == "known"  # complete now, so nothing is read again


def test_failed_screenshots_can_be_tried_again(monkeypatch):
    def broken(*a, **k): raise RuntimeError("x")
    monkeypatch.setattr(llm, "ask", broken)
    a = adding.begin(images=[JPEG])
    adding.step(); adding.step()
    assert added(a)["status"] == "failed" and adding.shots(a)
    adding.change(a, "remove")
    assert not adding.shots(a)


def test_pictures_go_to_claude_as_pictures(monkeypatch):
    sent = {}
    def run(cmd, input, **k):
        sent.update(cmd=cmd, input=json.loads(input))
        return type("P", (), {"stdout": '{"type":"system"}\n{"type":"result","structured_output":{"a":1}}\n', "stderr": ""})
    monkeypatch.setattr(llm.subprocess, "run", run)
    assert llm.ask("p", "s", "x", {}, images=[JPEG]) == {"a": 1}
    assert [c["type"] for c in sent["input"]["message"]["content"]] == ["image", "text"] and sent["cmd"][sent["cmd"].index("--tools") + 1] == ""
