# Job Manager

Finds remote SDE and analytics internships, ranks them, and drafts applications and replies. You make every decision.

    uv run jobs serve     # dashboard at http://127.0.0.1:8765; searches every hour while running
    uv run jobs search    # search now
    uv run jobs score     # let Claude read the best new listings
    uv run jobs pair      # connect the phone app; see deploy/README.md
    uv run pytest         # tests (no network, no Claude)
    cd app && flutter test

## Rules built into the code
- No email goes out until you press Send on that exact text. Editing it cancels the approval.
- Placeholders like `[[hours per week]]`, repeat contacts and anything over the daily cap are blocked.
- If the app stops mid-send, the message is marked "unknown" and never resent automatically.
- Claude runs with no tools, through your Claude login, and any API key is ignored.
- Your inbox is opened read-only.

## Setup
- `config/profile.yaml`: your facts, commitments and minimum stipend. `config/settings.yaml`: sources, limits, model.
- Gmail (job alerts): copy `.env.example` to `.env`, then add your address and an app password. If LinkedIn or another site knows a different Gmail, `python3 deploy/add-alerts-gmail.py ubuntu@ADDRESS` adds that one too; it's only read for job alerts.
- On the computer, **Fill in browser** on a role has Claude fill in the company's form, or any form you paste the link of, through the Claude extension in your own browser. It needs Claude Code and the extension signed in to the same account. **Use the browser** and **Do in browser** do the same for any other task on a role, such as a portal profile or checking your status. `app/assets/guard.py` checks every click: anything that could submit, send, sign in, pay or delete is refused, and you're asked before other buttons such as Save. Answers you type under **Left for you** are saved and filled into the tab that's still open. The last run is recorded in `~/.local/state/jobmanager/last-browser-run.jsonl`, on this computer only, to find out what went wrong.
- On the computer, **Work on it** on a task (or **Work on an assignment** in a role's menu) makes a folder in `~/JobManager/work` with the assignment and opens Claude Code there in a terminal. It plans, asks, and makes a first draft, whatever kind of work it is, and **Continue work** goes back to the same chat.
- Sign in to your college mail under Report, on each device you want to use it from. Emails then go out from that device when you press Send, and replies from companies update your applications. The password stays in that device's secure storage (Android Keystore or the desktop keyring) and never reaches the server. The phone checks the inbox in the background; the desktop app checks while it's open. Without signing in, emails open in your mail app instead. See `send_from` in `config/settings.yaml`.
- **Browser extension**: `deploy/install-extension.sh https://ADDRESS`, then load the folder it prints as an unpacked extension and enter a code from `jobs pair`. Clicking it (or Alt+J) on a job page sends that page's text and link. It can't read a page without a click.

## Layout
`sources.py` feeds → `rank.py` filters and scoring → `evidence.py` checks balance and invented numbers → `draft.py` writing →
`mail.py` sending and inbox. `worker.py` runs the queue, `actions.py` holds every decision you can make, `web.py` is the local dashboard, `api.py` serves the phone app in `app/`, `db.py` is storage (`data/jobs.db`).

## Not built yet
Sending on LinkedIn or X, and carrying out custom tasks outside the browser (currently flagged and planned only).
