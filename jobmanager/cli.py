"""Commands:
  jobs serve          dashboard, phone API and background worker
  jobs pair           show a one-time code for connecting a phone
  jobs devices        list connected devices
  jobs unpair ID      disconnect one
  jobs search         search now
  jobs discover       search the web for Unstop roles and more companies now
  jobs score          let Claude read the best new listings
  jobs publish V SHA  offer a phone app build (used by deploy/publish-app.sh)
  jobs status         count listings by status"""
import sys
import threading
import time

from . import config, db


def serve():
    import uvicorn
    from . import worker
    cfg = config.settings()
    servers = [uvicorn.Server(uvicorn.Config(f"jobmanager.{name}:app", host="127.0.0.1", port=port, log_level="warning"))
               for name, port in (("web", cfg["port"]), ("api", cfg["api_port"]))]
    api = threading.Thread(target=servers[1].run, daemon=True)
    api.start()
    while not servers[1].started and api.is_alive():
        time.sleep(0.05)
    if not api.is_alive():
        sys.exit("The phone API could not start. Is Job Manager already running?")
    # Started only once the ports are ours, so two copies never work the same queue.
    original = servers[0].startup

    async def startup(sockets=None):
        await original(sockets)
        if servers[0].started:
            worker.start()
            print(f"Dashboard: http://127.0.0.1:{cfg['port']}   Phone API: 127.0.0.1:{cfg['api_port']}", flush=True)

    servers[0].startup = startup
    servers[0].run()


def main():
    command, args = (sys.argv[1] if len(sys.argv) > 1 else "serve"), sys.argv[2:]
    db.init()
    if command == "serve":
        serve()
    elif command == "pair":
        from . import api
        code = api.new_pair_code()
        print(f"Pairing code: {code[:4]} {code[4:]}   (works once, for 10 minutes)")
    elif command == "devices":
        for d in db.rows("SELECT * FROM devices"):
            print(f"{d['id']}: {d['name']}, last seen {time.strftime('%d %b %H:%M', time.localtime(d['last_seen']))}")
    elif command == "unpair" and args:
        print("Disconnected" if db.run("DELETE FROM devices WHERE id=?", args[0]) else "No such device")
    elif command == "search":
        from . import worker
        worker.search()
        print(db.row("SELECT detail FROM events WHERE kind='search' ORDER BY id DESC")["detail"])
        for name, result in db.get_state("health").items():
            print(f"  {name}: {result}")
    elif command == "discover":
        from . import discover
        discover.discover()
        print(db.row("SELECT detail FROM events WHERE kind='search' ORDER BY id DESC")["detail"])
    elif command == "score":
        from . import rank
        print(f"Scored {rank.score_new()} listings")
    elif command == "publish" and len(args) == 2:
        from . import actions
        actions.publish(*args)
        print(f"Offered {args[0]} to your phone")
    elif command == "status":
        for r in db.rows("SELECT status, COUNT(*) n FROM jobs GROUP BY status"):
            print(f"{r['status']}: {r['n']}")
    else:
        sys.exit(__doc__)
