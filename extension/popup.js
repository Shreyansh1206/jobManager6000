// Opening this popup is the click that adds the page. Nothing runs at any other time.
const SERVER = new URL(chrome.runtime.getManifest().host_permissions[0].slice(0, -1)).origin;
const $ = (id) => document.getElementById(id);

function show(title, detail = "", look = "") {
  $("title").textContent = title;
  $("title").className = look;
  $("detail").textContent = detail;
}

class Problem extends Error {}

async function call(path, body) {
  const { token } = await chrome.storage.local.get("token");
  let r;
  try {
    r = await fetch(`${SERVER}/api/v1/${path}`, {
      method: body ? "POST" : "GET", redirect: "error", signal: AbortSignal.timeout(20000),
      headers: { ...(token && { Authorization: `Bearer ${token}` }), ...(body && { "Content-Type": "application/json" }) },
      body: body && JSON.stringify(body),
    });
  } catch {
    throw new Problem("Can't reach your server. Check that Tailscale is on.");
  }
  const data = await r.json().catch(() => ({}));
  if (r.status === 401) {
    await chrome.storage.local.remove("token");
    askForCode();
    throw null;
  }
  if (!r.ok) throw new Problem(typeof data.detail === "string" ? data.detail : `The server refused this (${r.status}).`);
  return data;
}

// Runs inside the page. Uses what you selected, or else the part of the page showing the job.
function readPage() {
  const chosen = String(getSelection()).trim();
  const onLinkedIn = /(^|\.)linkedin\.com$/.test(location.hostname);
  const places = [...(onLinkedIn ? [".jobs-search__job-details--container", ".jobs-search__job-details", ".jobs-details", ".job-view-layout"] : []), "main", "[role=main]", "body"];
  const text = chosen.length >= 200 ? chosen : places.map((p) => (document.querySelector(p)?.innerText || "").trim()).find((t) => t.length >= 200) || (document.body?.innerText || "").trim();
  return { text: `${document.title}\n\n${text}`.slice(0, 30000), length: text.length, url: location.href };
}

function shortLink(link) {
  if (link.length <= 2000) return link;
  const u = new URL(link), job = u.searchParams.get("currentJobId");
  return `${u.origin}${u.pathname}${job ? `?currentJobId=${job}` : ""}`.slice(0, 2000);
}

const wait = (ms) => new Promise((done) => setTimeout(done, ms));

async function follow(id) {
  show("Sent", "Claude is reading it. You can close this.", "good");
  for (let i = 0; i < 60; i++) {
    const a = (await call("additions")).find((x) => x.id === id);
    if (!a) return;
    const job = a.job ? `${a.job.title} at ${a.job.company}` : "";
    if (a.status === "added") return show("Added", `${job}. The fit is being worked out.`, "good");
    if (a.status === "known") return show("Already on your list", job, "good");
    if (a.status !== "reading") return show("Not added", a.note, "warn");
    if (a.note) return show("Saved for later", a.note, "warn");
    await wait(1000);
  }
}

async function add() {
  $("again").hidden = true;
  try {
    if (!(await chrome.storage.local.get("token")).token) return askForCode();
    show("Reading this page");
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    let page;
    try {
      page = (await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: readPage }))[0].result;
    } catch {
      throw new Problem("The browser doesn't let extensions read this page. Open a job page and click again.");
    }
    if (!page || page.length < 200) throw new Problem("There's hardly any text here yet. Wait for the job to load, or select its text first.");
    await follow((await call("jobs", { url: shortLink(page.url), text: page.text })).id);
  } catch (e) {
    if (!e) return; // the pairing form is showing
    show("Not added", e instanceof Problem ? e.message : "Something went wrong. Try again.", "warn");
    $("again").hidden = false;
  }
}

function askForCode() {
  show("Connect to Job Manager", "You only do this once. Enter a pairing code from your server.");
  $("pair").hidden = false;
  $("code").focus();
}

$("again").addEventListener("click", add);
$("pair").addEventListener("submit", async (e) => {
  e.preventDefault();
  const button = $("pair").querySelector("button");
  button.disabled = true;
  try {
    const { token } = await call("pair", { code: $("code").value.replace(/\s/g, ""), device: "Browser extension" });
    await chrome.storage.local.set({ token });
    $("pair").hidden = true;
    await add();
  } catch (e) {
    if (e) show("Not connected", e.message, "warn");
  } finally {
    button.disabled = false;
  }
});

add();
