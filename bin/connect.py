"""isle connect [--remove] [--dry-run]: add or remove Isle's hooks in Claude Code, Antigravity and Freebuff."""
import json, os, shutil, sys, time

HOOK = "/Applications/Isle.app/Contents/MacOS/Isle agent"
remove, dry = "--remove" in sys.argv, "--dry-run" in sys.argv


def command(app, state):
    # Never fail the AI app, even if Isle is uninstalled.
    fallback = """echo '{"decision":""}'""" if (app, state) == ("antigravity", "done") else "echo '{}'" if app == "antigravity" else "true"
    return f"{HOOK} {app} {state} 2>/dev/null || {fallback}"


def merge(hooks, app, events, matcher):
    """Claude-style {event: [{matcher, hooks: [...]}]}; only touches entries that call Isle."""
    for event in list(hooks):
        groups = hooks[event]
        for g in groups:
            g["hooks"] = [h for h in g.get("hooks", []) if HOOK not in h.get("command", "")]
        hooks[event] = [g for g in groups if g["hooks"]]
        if not hooks[event]:
            del hooks[event]
    if not remove:
        for event, state in events.items():
            group = {"hooks": [{"type": "command", "command": command(app, state), "timeout": 5}]}
            if matcher is not None:
                group["matcher"] = matcher
            hooks.setdefault(event, []).append(group)


def edit(path, change):
    path = os.path.expanduser(path)
    data = json.load(open(path)) if os.path.exists(path) else {}
    change(data)
    if dry:
        print(f"--- {path}\n{json.dumps(data.get('hooks', data.get('isle')), indent=2)}")
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        shutil.copy2(path, f"{path}.before-isle-{int(time.time())}")
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    print(("Removed from " if remove else "Connected ") + path)


def claude(d):
    merge(d.setdefault("hooks", {}), "claude",
          {"UserPromptSubmit": "working", "PostToolUse": "tool", "Notification": "waiting", "Stop": "done"}, None)


def antigravity(d):
    d.pop("isle", None)
    if not remove:
        d["isle"] = {e: [{"type": "command", "command": command("antigravity", s), "timeout": 5}]
                     for e, s in (("PreInvocation", "working"), ("Stop", "done"))}


def freebuff(d):
    merge(d.setdefault("hooks", {}), "freebuff", {"PreToolUse": "tool", "PostToolUse": "tool"}, "")


edit("~/.claude/settings.json", claude)
edit("~/.gemini/config/hooks.json", antigravity)
edit("~/.agents/hooks.json", freebuff)
