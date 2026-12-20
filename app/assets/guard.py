"""Checks every browser action Claude wants to take while it fills in a form. Run by Claude Code as a hook, before and after each action.

Actions are refused unless this script allows them, so nothing happens if it can't run. It keeps the form from being submitted: buttons and links
that move between pages are fine, those that submit, send, sign in, pay or delete are refused, and for any other button the app asks you first. Keys that
press a button are not allowed. Usage: guard.py FOLDER, which holds guard.json.
"""
import json
import os
import re
import sys
import time
from urllib.parse import urlsplit

LOOK = {"StructuredOutput", "tabs_context_mcp", "tabs_create_mcp", "read_page", "find", "get_page_text"}
WATCH = {"screenshot", "zoom", "scroll", "scroll_to", "wait", "hover"}
KEYS = re.compile(r"(tab|shift\+tab|escape|backspace|delete|home|end|arrow(up|down|left|right)|(up|down|left|right)|ctrl\+a)", re.I)
FINAL = re.compile(r"submit|\bsend|confirm|\bagree|accept|\b(sign|log)[ -]?(in|up|on|out|off)\b|continue with|register|create (an |my |your )?account|\bpay|\bbuy|purchase|"
                   r"checkout|reset|clear (all|form)|delete|remove|deactivate|withdraw|cancel|unsubscribe|\bapply\b", re.I)
ASK = re.compile(r"save|update|finish|complete|\bdone\b|create|publish|post|upload|start|take", re.I)
PICKER = re.compile(r"\b(choose|select|browse|upload|attach)\b.*\b(file|files|cv|resume|document)\b|browse", re.I)
ONWARD = re.compile(r"(next|continue|proceed|start|begin|get started|save (and|&) (continue|next)|next (step|page|section)|go to next.*|(add|add another|\+ ?add)\b.*|"
                    r"(select|choose)\b(?!.*\b(file|cv|resume)\b).*|open|show (more|options).*|toggle flyout|enter manually|fill (in )?manually|previous|back|clear selection)\W*", re.I)
APPLY = re.compile(r"(apply|apply now|apply here|start application|begin application|apply (for|to) this (job|role|position|internship)|apply manually)\W*", re.I)
ELEMENT = re.compile(r'^( *)([\w-]+)(?: "((?:[^"\\]|\\.)*)")? \[(ref_\w+)\](?: href="((?:[^"\\]|\\.)*)")?(?: type="(\w+)")?', re.M)
TEXT = {"textbox", "searchbox", "combobox", "spinbutton"}
CHOICE = {"radio", "checkbox", "switch", "option", "menuitemradio", "menuitemcheckbox"}
OTHER = {"generic", "listitem", "label", "gridcell", "menuitem", "listbox"}  # clickable unless something that could submit is inside


def text_of(response):
    if isinstance(response, str):
        return response
    if isinstance(response, dict):
        return text_of(response.get("content") or response.get("text") or "")
    return "\n".join(text_of(r) for r in response) if isinstance(response, list) else ""


def clean(name):
    return re.sub(r"\W+", " ", name.lower()).strip()


def read(page):
    """What each element is called, what's inside it, and the question it belongs to."""
    # The browser calls picture and reset buttons text boxes.
    lines = [(len(i), "button" if kind in ("image", "reset", "submit", "button") else role, re.sub(r"\\(.)", r"\1", name).strip(), ref, href) for i, role, name, ref, href, kind in ELEMENT.findall(page)]
    seen = {}
    for n, (depth, role, name, ref, href) in enumerate(lines):
        inside = []
        for d, _, text, *_ in lines[n + 1:]:
            if d <= depth:
                break
            inside.append(text)
        passed = TEXT | CHOICE | {"button", "link"} | ({"label"} if role in CHOICE else set())
        question = next((text for _, r, text, *_ in reversed(lines[:n]) if text and r not in passed), "")
        label = next((text for _, r, text, *_ in reversed(lines[:n]) if text and r == "label"), "") if role in CHOICE else ""
        seen[ref] = {"role": role, "name": name, "inside": " ".join(t for t in inside if t), "asks": [t for t in (name, label, question) if t], "href": href}
    return seen


class Ask(str):
    """Not refused, but only with your word."""


def same_site(href, url):
    if href.startswith("/") and not href.startswith("//"):
        return True
    to, home = (urlsplit(u).hostname or "" for u in (href, url))
    home = home.removeprefix("www.")
    return href.startswith("http") and (to == home or to.endswith("." + home))


def judge(tool, given, rules, state):
    """Why this action is refused, an Ask if you have to decide, or None if it's fine."""
    if tool in LOOK:
        return None
    if tool == "navigate":
        return None if not rules.get("carry_on") and given.get("url") in (rules["url"], rules["url"].rstrip("/")) and not state["typed"] else "Only the form's own address can be opened, once, before filling anything."
    if tool == "file_upload":
        return None if given.get("paths") == [rules["resume"]] else "Only the resume can be uploaded."
    action = given.get("action")
    if tool == "computer" and action in WATCH:
        return None
    if tool == "computer" and action == "key":
        ok = all(KEYS.fullmatch(k) for k in str(given.get("text", "")).split())
        return None if ok else "That key isn't allowed. Enter and space could submit the form: click an option by its ref instead."
    if tool == "computer" and action == "type":
        if not state["writing"]:
            return "Click the text field by its ref first, then type."
        return "Line breaks can submit a form. Use form_input for text with several lines." if re.search(r"[\x00-\x1f]", given.get("text", "")) else None
    if tool == "form_input" or tool == "computer" and action == "left_click":
        if given.get("ref") not in state["seen"]:
            return "Use read_page first, then give the ref of an element from its answer. Clicking by position isn't possible."
        it = state["seen"][given["ref"]]
        if it["role"] in TEXT | CHOICE and given["ref"] not in state["asked"]:
            return 'Its question isn\'t known yet. Use read_page with filter "all" first.'
        if it["role"] in TEXT and given["ref"] not in state["shown"]:
            return ('The student can\'t see this field, or you haven\'t checked. Use read_page with filter "interactive" and the form\'s ref as ref_id to list the visible '
                    "fields. If it isn't there, its section has to be opened first, usually with an Add button.")
        role, name = it["role"], it["name"] or it["inside"]
        if role in TEXT | CHOICE:
            personal = any(re.search(rules["personal"], t, re.I) for t in it["asks"]) and not any(clean(t) in rules["saved"] for t in it["asks"])
            return f"'{' / '.join(it['asks'])[:120]}' is for the student to answer. Leave it and list it as left." if personal else None
        if tool == "form_input":
            return None
        if ONWARD.fullmatch(name) or APPLY.fullmatch(name) and not state["typed"]:
            return None
        if PICKER.search(name):
            return "That opens a file window nobody can see. Use file_upload with the ref of the file input."
        if role not in OTHER | {"button", "link", "tab"} or not name or FINAL.search(f"{name} {it['inside']}") or "linkedin.com" in it["href"].lower():
            return f"The {role} '{name[:80]}' is for the student to press. If nothing else is left, you're done."
        if role == "link" and same_site(it["href"], rules["url"]) and not state["unsaved"] or role == "tab" or role in OTHER and not ASK.search(name):
            return None
        return Ask(name[:80])
    return "That isn't possible here."


def allowed(folder, name, wait=300):
    """Asks in the app, which shows the question and leaves the answer next to it."""
    ask, answer = (os.path.join(folder, f"{kind}-{os.getpid()}.json") for kind in ("ask", "answer"))
    with open(ask + ".new", "w") as f:
        json.dump({"button": name}, f)
    os.rename(ask + ".new", ask)
    end = time.time() + wait
    while time.time() < end:
        if os.path.exists(answer):
            with open(answer) as f:
                return json.load(f).get("ok") is True
        time.sleep(0.2)
    return False


def main(folder):
    event = json.load(sys.stdin)
    with open(os.path.join(folder, "guard.json")) as f:
        rules = json.load(f)
    path = os.path.join(folder, "state.json")
    state = {"seen": {}, "asked": [], "shown": [], "typed": False, "unsaved": False, "writing": False}
    if os.path.exists(path):
        with open(path) as f:
            state = json.load(f)
    tool, given = event["tool_name"].rsplit("__", 1)[-1], event.get("tool_input") or {}
    if event["hook_event_name"] == "PreToolUse":
        why = judge(tool, given, rules, state)
        if isinstance(why, Ask):
            why = None if allowed(folder, why) else f"The student said no to '{why}', or didn't answer. Leave it, and do what you can without it."
        out = {"hookEventName": "PreToolUse", "permissionDecision": "deny" if why else "allow"}
        if why:
            out["permissionDecisionReason"] = why
        if not why and (tool in ("form_input", "file_upload") or given.get("action") == "type"):
            state["typed"] = state["unsaved"] = True
        if not why and given.get("action") in ("left_click", "key"):  # typing may only go where the last click put it
            state["writing"] = given["action"] == "left_click" and state["seen"][given["ref"]]["role"] in TEXT or \
                state["writing"] and not re.search("tab|escape", given.get("text", ""), re.I)
        # A pressed button can change the page, and refs then belong to other elements.
        if not why and (tool == "navigate" or given.get("action") == "left_click" and state["seen"][given["ref"]]["role"] not in TEXT | CHOICE):
            state["shown"], state["unsaved"] = [], False
            if not re.match(r"\W*add\b", state["seen"][given["ref"]]["name"] if tool != "navigate" else "", re.I):  # adding a section leaves the rest as it was
                state["seen"], state["asked"] = {}, []
        print(json.dumps({"hookSpecificOutput": out}))
    elif tool == "read_page":
        # "all" gives every question, with fields hidden from view. "interactive" gives only what's visible, with fewer labels.
        found = read(text_of(event.get("tool_response")))
        for ref, it in found.items():
            before = state["seen"].get(ref, {"asks": [], "inside": ""})
            state["seen"][ref] = it | {"asks": list(dict.fromkeys(it["asks"] + before["asks"])), "inside": it["inside"] or before["inside"]}
        kind = {"all": "asked", "interactive": "shown"}.get(given.get("filter"))
        if kind:
            state[kind] = sorted({*state[kind], *found})
    with open(path, "w") as f:
        json.dump(state, f)


if __name__ == "__main__":
    main(sys.argv[1])
