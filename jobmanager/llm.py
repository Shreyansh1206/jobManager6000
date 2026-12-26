"""Claude through the signed-in Claude Code CLI (your Pro plan).

Runs with no tools, no MCP servers and no project settings: job posts and emails
are untrusted text, so the model that reads them must be unable to act.
Company research may search the web (web=True); never put personal details in those prompts.
"""
import json
import os
import subprocess
import tempfile
import time

from . import config, db


class LLMError(RuntimeError):
    pass


class LimitReached(LLMError):
    """The plan's usage limit was hit; try again later."""


def spare() -> bool:
    """Whether enough of the Pro allowance is left for background scoring, going by what Claude last reported."""
    cfg, usage, now = config.settings()["claude"], db.get_state("claude_usage", {}), time.time()
    limits = {"five_hour": cfg["score_until_session"], "seven_day": cfg["score_until_week"]}
    windows = usage.get("windows") or {}
    if not all("utilization" in windows.get(k, {}) for k in limits):
        return now - usage.get("ts", 0) > 1800  # no reading: go slowly, one batch each half hour
    # Usage only falls when a window resets, so a reading over the limit holds until then.
    return all(windows[k]["utilization"] < limit or now >= windows[k].get("resetsAt", 0) for k, limit in limits.items())


def ask(purpose: str, system: str, prompt: str, schema: dict, effort: str = "low", web: bool = False, seen: list | None = None,
        images: list[str] | None = None) -> dict:
    """Returns the structured answer. With web=True, `seen` collects the raw search results, to check links against.
    images: base64 JPEGs, read before the prompt."""
    cfg = config.settings()["claude"]
    # A stray API key would silently bill the API instead of using the plan.
    env = {k: v for k, v in os.environ.items() if k not in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_PROFILE")}
    cmd = ["claude", "-p", "--safe-mode", "--tools", *(["WebSearch", "--allowedTools", "WebSearch"] if web else [""]), "--strict-mcp-config", "--no-session-persistence",
           "--model", cfg["model"], "--effort", effort, "--system-prompt", system,
           *(["--input-format", "stream-json"] if images else []), "--output-format", "stream-json" if images else "json", "--verbose", "--json-schema", json.dumps(schema)]
    if images:
        shown = [{"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": i}} for i in images]
        prompt = json.dumps({"type": "user", "message": {"role": "user", "content": shown + [{"type": "text", "text": prompt}]}}) + "\n"
    try:
        proc = subprocess.run(cmd, input=prompt, capture_output=True, text=True, env=env,
                              cwd=tempfile.gettempdir(), timeout=cfg["timeout_seconds"])
    except FileNotFoundError as e:
        raise LLMError("The claude command is not installed or not on PATH") from e
    except subprocess.TimeoutExpired as e:
        raise LLMError("Claude took too long to answer") from e
    try:
        out = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()] if images else json.loads(proc.stdout)
        if out == []:
            raise json.JSONDecodeError("empty", "", 0)
    except json.JSONDecodeError as e:
        raise LLMError((proc.stderr or proc.stdout or "Claude returned nothing")[:300]) from e
    if isinstance(out, list):  # --verbose returns the whole conversation
        if seen is not None:
            blocks = [b for m in out if m.get("type") == "user" for b in (m.get("message") or {}).get("content") or [] if isinstance(b, dict)]
            seen += [b["content"] if isinstance(b["content"], str) else json.dumps(b["content"]) for b in blocks if b.get("content")]
        windows = [(m.get("rate_limit_info") or {}).get("unifiedWindows") for m in out if m.get("type") == "rate_limit_event"]
        db.set_state("claude_usage", {"ts": time.time(), "windows": next((w for w in reversed(windows) if w), {})})
        out = out[-1]
    for model, u in (out.get("modelUsage") or {}).items():
        tokens_in = sum(u.get(k, 0) for k in ("inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens"))
        db.insert("usage", ts=time.time(), purpose=purpose, model=model, input_tokens=tokens_in,
                  output_tokens=u.get("outputTokens", 0), list_cost=u.get("costUSD", 0))
    if out.get("is_error"):
        message = str(out.get("result") or out.get("subtype"))[:300]
        if out.get("api_error_status") == 429 or "limit" in message.lower():
            raise LimitReached(message)
        raise LLMError(message)
    if not isinstance(out.get("structured_output"), dict):
        raise LLMError("Claude did not return the expected structure")
    return out["structured_output"]
