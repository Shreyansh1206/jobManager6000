# Reaching Job Manager from your phone

The phone app talks to the API on port 8766. It listens on this computer only, so put HTTPS in front of it.
Never expose port 8765: the dashboard has no login.

## On your own computer, with Tailscale
1. Install Tailscale on the computer and the phone, and sign in to the same account on both.
2. On the computer: `tailscale serve --bg 8766`. It prints an address like `https://my-pc.example.ts.net`.
3. `uv run jobs pair`, then enter that address and the code in the app.

Only your own Tailscale devices can reach it. Don't use `tailscale funnel`, which makes it public.

## On AWS (always on)
1. Create a small Ubuntu 24.04 server. Allow incoming SSH (port 22) from your own IP only, and nothing else.
2. Stop Job Manager on this computer, then run `deploy/push.sh ubuntu@ADDRESS --with-data`.
3. On the server, run `~/Documents/jobManager6000/deploy/setup-server.sh` and follow the steps it prints.
4. Later updates: `deploy/push.sh ubuntu@ADDRESS`. This also copies `.env` and `config/`, so edit those here.

Run only one copy at a time: two copies would both search, and both could act on the same list.

## On a Linux computer
`deploy/install-desktop.sh` builds the app and adds it to your app menu; run it again to update. The computer needs Tailscale too, and its own code from `jobs pair`.
Forms open in your normal browser there. Filling them in, notifications and self-updating are phone only.

## Lost phone
`uv run jobs devices`, then `uv run jobs unpair ID`.
