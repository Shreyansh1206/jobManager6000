"""One background thread: scheduled searches, mail checks, and the work you asked for."""
import json
import threading
import time
import traceback
from datetime import datetime

from . import adding, ask, brief, config, db, discover, draft, flow, llm, mail, rank, sources, track


def search():
    jobs, health = sources.fetch_all()
    counts = rank.store(jobs)
    db.set_state("health", health)
    db.set_state("last_search", time.time())
    close_removed(jobs, health)
    if time.time() - db.get_state("last_discover", 0) > 20 * 3600:
        db.enqueue("discover")
    failed = [n for n, v in health.items() if isinstance(v, str)]
    if counts["new"] or failed:  # an hourly line saying nothing happened would bury the rest
        db.event("search", f"Read {len(jobs)} listings: {counts['new']} new matches, {counts['filtered']} filtered out, "
                           f"{counts['drop']} irrelevant, {counts['seen']} already known. {len(failed)} sources failed.")


def close_removed(jobs, health):
    """A role missing from its company's own feed is closed. Only trusted when every feed of that kind was read."""
    for kind in ("greenhouse", "lever", "ashby"):
        read = [v for k, v in health.items() if k.startswith(kind + ":")]
        if read and all(isinstance(v, int) for v in read):
            live = {j["url"] for j in jobs if j["source"] == kind}
            for j in db.rows("SELECT id, url FROM jobs WHERE source=? AND status='new'", kind):
                if j["url"] not in live:
                    db.run("UPDATE jobs SET status='filtered', filter_reason='listing removed' WHERE id=?", j["id"])


HANDLERS = {
    "search": search, "score": rank.score_new, "poll": mail.poll,
    "brief": brief.write_briefs, "discover": discover.discover, "track": flow.read, "next": flow.read, "forwarded": flow.forwarded, "step_reply": flow.step_reply, "step_plan": flow.step_plan,
    "follow_up": draft.write_follow_up, "message": draft.write_message, "packet": draft.write_packet, "reply": draft.write_reply,
    "send": lambda outbox_id, **_: mail.send(outbox_id),
}
OUTWARD = {"send"}


def schedule():
    now, cfg = datetime.now(), config.settings()
    if time.time() - max(db.get_state("last_search", 0), db.get_state("search_started", 0)) > cfg["search_minutes"] * 60:
        db.set_state("search_started", time.time())
        db.enqueue("search")
    if db.get_state("nudged") != str(now.date()) and now.hour >= 10:
        db.set_state("nudged", str(now.date()))
        track.nudge()
        flow.remind()
    mail.stalled()
    if config.mail_ready() and time.time() - db.get_state("mail_tried", 0) > cfg["mail_poll_minutes"] * 60:
        db.set_state("mail_tried", time.time())
        db.enqueue("poll")
    # Research first, then scoring, so companies that check out are scored before the rest.
    if not db.row("SELECT id FROM tasks WHERE kind IN('brief','score') AND status IN('queued','running')"):
        if brief.due():
            db.enqueue("brief")
        elif llm.spare() and rank.unscored() and not db.row("SELECT id FROM tasks WHERE kind='score' AND status='failed' AND created_at>?", time.time() - 1800):
            db.enqueue("score")  # waits half an hour after a failure, so it can't burn through your allowance


def step() -> bool:
    """Run one due task. Returns False when there was nothing to do."""
    paused = db.get_state("paused", False)
    due = db.rows("SELECT * FROM tasks WHERE status='queued' AND run_after<=? ORDER BY "
                  "CASE kind WHEN 'send' THEN 0 WHEN 'search' THEN 2 WHEN 'discover' THEN 2 WHEN 'score' THEN 3 WHEN 'brief' THEN 4 ELSE 1 END, id", time.time())
    task = next((t for t in due if not (paused and t["kind"] in OUTWARD)), None)
    if not task:
        return False
    db.run("UPDATE tasks SET status='running' WHERE id=?", task["id"])
    payload = json.loads(task["payload"])
    try:
        HANDLERS[task["kind"]](**payload)
        db.run("UPDATE tasks SET status='done', error=NULL WHERE id=?", task["id"])
    except llm.LimitReached as e:
        db.run("UPDATE tasks SET status='queued', run_after=?, error=? WHERE id=?", time.time() + 1800, str(e), task["id"])
        db.event("waiting", f"Claude limit reached, retrying in 30 minutes: {e}", payload.get("job_id"))
    except Exception as e:  # one broken task must not stop the worker
        traceback.print_exc()
        db.run("UPDATE tasks SET status='failed', error=? WHERE id=?", f"{type(e).__name__}: {e}"[:400], task["id"])
        db.event("failed", f"{task['kind']}: {str(e)[:300]}", payload.get("job_id"))
    return True


def recover():
    """After a crash: finish safe work, but never resend a message that may have gone out."""
    db.run("UPDATE outbox SET status='unknown', error='The app stopped while sending. Check your Sent folder.' WHERE status='sending'")
    db.run("UPDATE tasks SET status='queued' WHERE status='running'")


def start():
    recover()

    def loop():
        while True:
            try:
                schedule()
                busy = step()
            except Exception:
                traceback.print_exc()
                busy = False
            if not busy:
                time.sleep(2)

    threading.Thread(target=loop, daemon=True, name="worker").start()
    ask.start()
    adding.start()
