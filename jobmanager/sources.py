"""Job feeds. Each source returns a list of plain dicts; one failing never stops the rest."""
import html
import re
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from urllib.parse import urljoin

import httpx
from bs4 import BeautifulSoup

from . import config, db

AGENT = "Mozilla/5.0 (compatible; personal-job-search)"
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")


def text_of(markup: str) -> str:
    soup = BeautifulSoup(html.unescape(markup or ""), "html.parser")
    for tag in soup.find_all(["p", "li", "br", "div", "h1", "h2", "h3"]):
        tag.insert_before("\n")  # Hacker News never closes its <p> tags, so a break after isn't enough
        tag.append("\n")
    return re.sub(r"\n\s*\n+", "\n\n", re.sub(r"[ \t\xa0]+", " ", soup.get_text())).strip()


def find_email(text: str):
    """Find a contact address, including 'name [at] company [dot] com' spellings."""
    plain = re.sub(r"\s*[\[({]\s*at\s*[\])}]\s*", "@", text or "", flags=re.I)
    plain = re.sub(r"\s*[\[({]\s*dot\s*[\])}]\s*", ".", plain, flags=re.I)
    match = EMAIL.search(plain)
    return re.sub(r"\.(https?|www)$", "", match.group(0)) if match else None  # "a@b.com.https://..." after joining


def get(url, **params):
    response = httpx.get(url, params=params or None, timeout=40, follow_redirects=True, headers={"User-Agent": AGENT})
    response.raise_for_status()
    return response


def job(source, url, company, title, location="", description="", pay="", posted="", **extra):
    return dict(source=source, url=url, company=(company or "").strip(), title=(title or "").strip(),
                location=(location or "").strip(), description=description, pay=pay or "", posted_at=str(posted or ""), **extra)


def greenhouse(board):
    return [job("greenhouse", j["absolute_url"], j.get("company_name") or board, j["title"],
                (j.get("location") or {}).get("name"), text_of(j.get("content")), posted=j.get("first_published"),
                ref=f"{board}/{j['id']}")
            for j in get(f"https://boards-api.greenhouse.io/v1/boards/{board}/jobs", content="true").json()["jobs"]]


def greenhouse_questions(ref):
    """The real application form, so unusual questions show up before you start."""
    board, job_id = ref.split("/")
    data = get(f"https://boards-api.greenhouse.io/v1/boards/{board}/jobs/{job_id}", questions="true").json()
    return [{"question": q["label"], "required": bool(q.get("required")),
             "options": [v["label"] for f in q["fields"] for v in f.get("values", [])][:30]}
            for q in data.get("questions", []) if q.get("label")]


def lever(board):
    out = []
    for j in get(f"https://api.lever.co/v0/postings/{board}", mode="json").json():
        cat = j.get("categories") or {}
        parts = [j.get("descriptionPlain", "")] + [f"{x['text']}\n{text_of(x['content'])}" for x in j.get("lists", [])]
        created = j.get("createdAt")
        out.append(job("lever", j["hostedUrl"], board, j["text"],
                       f"{cat.get('location', '')} ({j.get('workplaceType', '')})", "\n\n".join(parts + [j.get("additionalPlain", "")]),
                       posted=datetime.fromtimestamp(created / 1000, timezone.utc).isoformat() if created else ""))
    return out


def ashby(board):
    return [job("ashby", j["jobUrl"], board, j["title"],
                f"{j.get('location', '')} ({'Remote' if j.get('isRemote') else j.get('workplaceType') or ''})",
                j.get("descriptionPlain", ""), posted=j.get("publishedAt"))
            for j in get(f"https://api.ashbyhq.com/posting-api/job-board/{board}").json()["jobs"] if j.get("isListed", True)]


def remotive():
    return [job("remotive", j["url"], j["company_name"], j["title"], f"Remote: {j.get('candidate_required_location', '')}",
                text_of(j["description"]), j.get("salary"), j.get("publication_date"))
            for j in get("https://remotive.com/api/remote-jobs", search="intern").json()["jobs"]]


def remoteok():
    return [job("remoteok", j["url"], j.get("company"), j["position"], f"Remote: {j.get('location', '')}",
                text_of(j.get("description")), posted=j.get("date"))
            for j in get("https://remoteok.com/api").json() if "position" in j]


def weworkremotely():
    out = []
    for item in ET.fromstring(get("https://weworkremotely.com/categories/remote-programming-jobs.rss").content).iter("item"):
        company, _, title = (item.findtext("title") or "").partition(": ")
        out.append(job("weworkremotely", item.findtext("link"), company, title or company,
                       f"Remote: {item.findtext('region') or ''}", text_of(item.findtext("description")), posted=item.findtext("pubDate")))
    return out


# Openings meant for someone still studying, even when the post never says "intern".
STUDENT_ROLE = re.compile(r"\bintern(ship)?s?\b|\bworking student|\bstudent\b[^|,;]{0,30}\b(engineer|developer|programmer|analyst|researcher)|"
                          r"\bpart.?time\b", re.I)


def hackernews():
    """Founders and small teams hiring directly. Posts without an internship become outreach leads."""
    base = "https://hn.algolia.com/api/v1/"
    threads = get(base + "search_by_date", tags="story,author_whoishiring", hitsPerPage=10).json()["hits"]
    thread = next(t for t in threads if "who is hiring" in t["title"].lower())["objectID"]
    out, page, pages = [], 0, 1
    while page < pages:
        data = get(base + "search_by_date", tags=f"comment,story_{thread}", hitsPerPage=200, page=page).json()
        pages, page = data["nbPages"], page + 1
        for hit in data["hits"]:
            if str(hit.get("parent_id")) != str(thread):
                continue  # replies to a post, not hiring posts
            body = text_of(hit.get("comment_text"))
            if re.match(r"seeking work|(location|remote)\s*:", body, re.I):
                continue  # people looking for work, posted in the wrong thread
            head = [p.strip() for p in body.split("\n", 1)[0].split("|")]
            intern = re.search(r"\bintern(ship)?s?\b", body, re.I) or STUDENT_ROLE.search(" | ".join(head))
            out.append(job("hackernews", f"https://news.ycombinator.com/item?id={hit['objectID']}", head[0][:80],
                           " | ".join(head[1:])[:160] or "Hiring post", " | ".join(head)[:300], body, posted=hit.get("created_at"),
                           contact_email=find_email(body), kind="posting" if intern else "lead"))
    return out


def internshala(url):
    """Public listing pages, which the site's robots.txt allows; no login. brief.py reads the pages of roles you'd see."""
    out = []
    for card in BeautifulSoup(get(url).text, "html.parser").select(".individual_internship[internshipid]"):
        link = card.select_one("a.job-title-href")
        if not link:
            continue
        def pick(sel):
            node = card.select_one(sel)
            return re.sub(r"\s+", " ", node.get_text()).strip() if node else ""
        out.append(job("internshala", urljoin(url, link["href"]), pick(".company-name"), link.get_text(strip=True) + " internship",
                       "Remote: " + pick(".locations"), re.sub(r"\n\s*\n+", "\n", text_of(str(card))), pick(".stipend")))
    return out


def fetch_all():
    """Run every source. Returns (jobs, {source name: count or error text})."""
    cfg = config.settings()["search"]
    work = {"remotive": remotive, "remoteok": remoteok, "weworkremotely": weworkremotely, "hackernews": hackernews}
    for kind, fn in (("greenhouse", greenhouse), ("lever", lever), ("ashby", ashby)):
        for board in (cfg["company_boards"].get(kind) or []) + db.get_state("boards", {}).get(kind, []):
            work[f"{kind}: {board}"] = lambda fn=fn, board=board: fn(board)
    for url in cfg.get("internshala_pages") or []:
        work["internshala: " + url.rstrip("/").rsplit("/", 1)[-1]] = lambda url=url: internshala(url)
    jobs, health = [], {}
    with ThreadPoolExecutor(6) as pool:
        futures = {name: pool.submit(fn) for name, fn in work.items()}
        for name, future in futures.items():
            try:
                found = future.result()
                jobs += found
                health[name] = len(found)
            except Exception as e:  # feeds fail in many ways; report each and carry on
                health[name] = f"failed: {type(e).__name__}: {str(e)[:120]}"
    return jobs, health
