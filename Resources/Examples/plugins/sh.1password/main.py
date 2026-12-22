#!/usr/bin/env python3
"""Third-party example Palette plugin: 1Password (passwords capability).

Speaks NDJSON JSON-RPC 2.0 over stdio. The API token comes from the host's
permission-gated `secret` service and reaches `op` only through
OP_SERVICE_ACCOUNT_TOKEN in the environment, never argv.
"""

import json
import os
import shutil
import subprocess
import sys
import threading
import time

PLUGIN_ID = "sh.1password"
PLUGIN_NAME = "1Password"
PLUGIN_VERSION = "1.0.0"
SECRET_KEY = "api_token"
TRIGGER = "pw"
CLIPBOARD_CLEAR_MS = 30000

_write_lock = threading.Lock()
_rpc_lock = threading.Lock()
_rpc_events = {}
_rpc_sequence = 0


class PluginError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


class RPCError(PluginError):
    pass


def log(message):
    sys.stderr.write("sh.1password: " + message + "\n")
    sys.stderr.flush()


def send(message):
    line = json.dumps(message, separators=(",", ":"), ensure_ascii=False) + "\n"
    with _write_lock:
        sys.stdout.write(line)
        sys.stdout.flush()


def rpc_call(method, params=None, timeout=20):
    global _rpc_sequence
    with _rpc_lock:
        _rpc_sequence += 1
        request_id = "p" + str(_rpc_sequence)
        slot = [threading.Event(), None]
        _rpc_events[request_id] = slot
    message = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        message["params"] = params
    send(message)
    if not slot[0].wait(timeout):
        with _rpc_lock:
            _rpc_events.pop(request_id, None)
        raise RPCError(-32005, method + " timed out")
    with _rpc_lock:
        _rpc_events.pop(request_id, None)
    kind, payload = slot[1] or ("error", {"code": -32603, "message": "no response"})
    if kind == "error":
        payload = payload if isinstance(payload, dict) else {}
        raise RPCError(int(payload.get("code", -32603)), str(payload.get("message", "host error")))
    return payload if isinstance(payload, dict) else {}


def resolve_response(message):
    request_id = message.get("id")
    with _rpc_lock:
        slot = _rpc_events.get(request_id)
    if slot is None:
        return
    if "error" in message:
        slot[1] = ("error", message["error"])
    else:
        slot[1] = ("result", message.get("result"))
    slot[0].set()


def send_action(correlation_id, state, message=None):
    params = {"id": correlation_id, "state": state}
    if message:
        params["message"] = message
    send({"jsonrpc": "2.0", "method": "action", "params": params})


# MARK: - 1Password CLI


def onepassword_binary():
    return shutil.which("op")


def run_op(args, token, timeout=15):
    op = onepassword_binary()
    if not op:
        raise PluginError(-32603, "1Password CLI (op) is not installed")
    env = os.environ.copy()
    env["OP_SERVICE_ACCOUNT_TOKEN"] = token
    try:
        return subprocess.run(
            [op] + args,
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        raise PluginError(-32005, "1Password CLI timed out")
    except OSError as error:
        raise PluginError(-32603, "Could not run 1Password CLI: " + str(error))


def first_line(text):
    for line in (text or "").strip().splitlines():
        line = line.strip()
        if line:
            return line
    return ""


def op_failure(proc, fallback):
    line = first_line(proc.stderr)
    if line:
        return "1Password CLI error: " + line
    return fallback + " (op exited with status " + str(proc.returncode) + ")"


def token_from_host():
    result = rpc_call("secret", {"op": "get", "key": SECRET_KEY})
    value = result.get("value")
    return value.strip() if isinstance(value, str) else ""


def list_items(token):
    proc = run_op(["item", "list", "--format=json"], token)
    if proc.returncode != 0:
        raise PluginError(-32603, op_failure(proc, "Could not list 1Password items"))
    raw = (proc.stdout or "").strip()
    if not raw:
        return []
    try:
        parsed = json.loads(raw)
    except ValueError:
        raise PluginError(-32603, "Could not read the 1Password item list")
    if isinstance(parsed, dict):
        if isinstance(parsed.get("items"), list):
            parsed = parsed["items"]
        else:
            parsed = [parsed]
    if not isinstance(parsed, list):
        raise PluginError(-32603, "Could not read the 1Password item list")
    return [item for item in parsed if isinstance(item, dict)]


def field_value(details, *names):
    wanted = {name.lower() for name in names}
    fields = details.get("fields")
    if isinstance(fields, list):
        for field in fields:
            if not isinstance(field, dict):
                continue
            keys = {
                str(field.get("id") or "").lower(),
                str(field.get("label") or "").lower(),
            }
            if keys & wanted and isinstance(field.get("value"), str):
                return field["value"]
    for name in names:
        if isinstance(details.get(name), str):
            return details[name]
    return ""


def fetch_field(item_id, field, token):
    if field == "notes":
        proc = run_op(["item", "get", item_id, "--format=json"], token)
        if proc.returncode == 0 and (proc.stdout or "").strip():
            try:
                details = json.loads(proc.stdout)
            except ValueError:
                details = None
            if isinstance(details, dict):
                notes = details.get("notes")
                if isinstance(notes, str) and notes:
                    return notes
                value = field_value(details, "notes", "notesPlain")
                if value:
                    return value
        proc = run_op(["item", "get", item_id, "--fields", "notes", "--reveal"], token)
    elif field == "username":
        proc = run_op(["item", "get", item_id, "--fields", "username"], token)
    else:
        proc = run_op(["item", "get", item_id, "--fields", "password", "--reveal"], token)
    if proc.returncode != 0:
        raise PluginError(-32603, op_failure(proc, "Could not read the 1Password " + field))
    return (proc.stdout or "").rstrip("\r\n")


# MARK: - Items and rows


def item_username(item):
    if isinstance(item.get("username"), str) and item["username"]:
        return item["username"]
    if isinstance(item.get("additional_information"), str) and item["additional_information"]:
        return item["additional_information"]
    login = item.get("login")
    if isinstance(login, dict) and isinstance(login.get("username"), str) and login["username"]:
        return login["username"]
    fields = item.get("fields")
    if isinstance(fields, list):
        for field in fields:
            if not isinstance(field, dict):
                continue
            ident = str(field.get("id") or field.get("label") or "").lower()
            if ident in ("username", "user name") and isinstance(field.get("value"), str):
                return field["value"]
    return ""


def item_url(item):
    urls = item.get("urls")
    if isinstance(urls, list):
        candidates = []
        for entry in urls:
            if isinstance(entry, dict):
                href = entry.get("href") or entry.get("url")
                if isinstance(href, str) and href:
                    candidates.append((bool(entry.get("primary")), href))
            elif isinstance(entry, str) and entry:
                candidates.append((False, entry))
        for primary, href in candidates:
            if primary:
                return href
        if candidates:
            return candidates[0][1]
    if isinstance(item.get("url"), str) and item["url"]:
        return item["url"]
    login = item.get("login")
    if isinstance(login, dict):
        uris = login.get("uris")
        if isinstance(uris, list):
            for entry in uris:
                if isinstance(entry, dict) and isinstance(entry.get("uri"), str):
                    return entry["uri"]
    return ""


def item_vault(item):
    vault = item.get("vault")
    if isinstance(vault, dict) and isinstance(vault.get("name"), str):
        return vault["name"]
    if isinstance(item.get("vault_name"), str):
        return item["vault_name"]
    return ""


def item_kind(item):
    category = str(item.get("category") or "").upper()
    if "NOTE" in category:
        return "note"
    if "KEY" in category:
        return "key"
    return "password"


def base_row(item):
    raw_id = item.get("id") or item.get("uuid")
    if not isinstance(raw_id, str) or not raw_id:
        return None
    title = item.get("title") or item.get("name") or raw_id
    username = item_username(item)
    url = item_url(item)
    kind = item_kind(item)
    vault = item_vault(item)
    subtitle = " · ".join(part for part in (username, url or vault) if part)
    copyable = ["notes"] if kind == "note" else ["password"]
    if username:
        copyable.append("username")
    row = {
        "id": "1p:" + raw_id,
        "title": str(title),
        "subtitle": subtitle,
        "icon": {"type": "symbol", "value": "note.text" if kind == "note" else "key.fill"},
        "badge": PLUGIN_NAME,
        "group": vault or PLUGIN_NAME,
        "username": username,
        "url": url,
        "secretKind": kind,
        "copyable": copyable,
        "payload": {"itemId": raw_id, "vault": vault},
    }
    return row


def search_row(item):
    row = base_row(item)
    if row is None:
        return None
    kind = row["secretKind"]
    actions = []
    if kind == "note":
        copyable = ["notes"]
        actions.append({
            "id": "copy-notes",
            "title": "Copy Note",
            "kind": "custom",
            "value": "copy-notes",
            "concealed": True,
            "clear_after_ms": CLIPBOARD_CLEAR_MS,
        })
    else:
        copyable = ["password"]
        actions.append({
            "id": "copy-password",
            "title": "Copy Password",
            "kind": "custom",
            "value": "copy-password",
            "concealed": True,
            "clear_after_ms": CLIPBOARD_CLEAR_MS,
        })
    if row["username"]:
        copyable.append("username")
        actions.append({
            "id": "copy-username",
            "title": "Copy Username",
            "kind": "custom",
            "value": "copy-username",
        })
    if row["url"]:
        actions.append({
            "id": "open-url",
            "title": "Open Website",
            "kind": "open_url",
            "value": row["url"],
        })
    row["copyable"] = copyable
    row["actions"] = actions
    return row


def match_items(items, query):
    text = (query or "").strip().lower()
    if not text:
        return list(items)
    tokens = text.split()
    scored = []
    for index, item in enumerate(items):
        title = str(item.get("title") or item.get("name") or "").lower()
        haystack = " ".join(str(value or "") for value in (
            item.get("title"), item.get("name"), item_username(item),
            item_url(item), item_vault(item),
        )).lower()
        if all(token in haystack for token in tokens):
            score = sum(2 if token in title else 1 for token in tokens)
            scored.append((-score, index, item))
    scored.sort(key=lambda entry: (entry[0], entry[1]))
    return [item for _, _, item in scored]


def setup_row():
    return {
        "id": "setup-token",
        "title": "Set 1Password service account token",
        "subtitle": "Store the token as secret api_token for " + PLUGIN_ID + " in Settings → Plugins",
        "icon": {"type": "symbol", "value": "key.horizontal"},
        "badge": "SETUP",
        "group": PLUGIN_NAME,
        "trouble": {
            "title": "1Password is not configured",
            "detail": "Add a 1Password service account token as the plugin secret api_token.",
            "settingsAnchor": "plugins",
        },
        "actions": [{
            "id": "open-settings",
            "title": "Open Settings",
            "kind": "custom",
            "value": "plugins",
        }],
    }


def install_row():
    command = "brew install 1password-cli"
    return {
        "id": "install-op",
        "title": "Install 1Password CLI",
        "subtitle": command,
        "icon": {"type": "symbol", "value": "arrow.down.circle"},
        "badge": "SETUP",
        "group": PLUGIN_NAME,
        "copyable": [command],
        "actions": [{
            "id": "copy-command",
            "title": "Copy install command",
            "kind": "custom",
            "value": command,
        }],
    }


def error_row(message):
    text = first_line(message) or "Could not read 1Password items"
    return {
        "id": "error",
        "title": "1Password CLI error",
        "subtitle": text[:200],
        "icon": {"type": "symbol", "value": "exclamationmark.triangle"},
        "badge": "ERROR",
        "group": PLUGIN_NAME,
        "trouble": {"title": "1Password request failed", "detail": text[:200]},
    }


def strip_prefix(raw):
    if not isinstance(raw, str):
        return ""
    return raw[3:] if raw.startswith("1p:") else raw


def extract_item_id(item):
    payload = item.get("payload")
    if isinstance(payload, dict):
        candidate = payload.get("itemId") or payload.get("id")
        if isinstance(candidate, str) and candidate:
            return candidate
    return strip_prefix(item.get("id"))


# MARK: - Host requests


def do_search(params):
    query = params.get("query") if isinstance(params.get("query"), str) else ""
    limit = params.get("limit")
    limit = max(1, limit) if isinstance(limit, int) else 20
    token = token_from_host()  # permission errors (-32001) propagate to the host
    if not token:
        return {"items": [setup_row()], "partial": False}
    if not onepassword_binary():
        return {"items": [install_row()], "partial": False}
    try:
        items = list_items(token)
    except PluginError as error:
        return {"items": [error_row(error.message)], "partial": False}
    rows = []
    for item in match_items(items, query)[:limit]:
        row = search_row(item)
        if row:
            rows.append(row)
    return {"items": rows, "partial": False}


def do_invoke(params, request_id):
    action = params.get("action") if isinstance(params.get("action"), dict) else {}
    item = params.get("item") if isinstance(params.get("item"), dict) else {}
    correlation = params.get("id", request_id)
    action_id = action.get("id") or ""
    value = action.get("value")
    known_actions = ("copy-password", "copy-username", "copy-notes", "copy-command")
    effective = action_id
    if effective not in known_actions and isinstance(value, str) and value in known_actions:
        effective = value

    if effective == "copy-command":
        command = value if isinstance(value, str) and value else "brew install 1password-cli"
        send_action(correlation, "running", "Copying install command…")
        rpc_call("writeClipboard", {"text": command, "concealed": False})
        send_action(correlation, "done")
        return {"ok": True, "message": "Copied install command"}

    if effective not in ("copy-password", "copy-username", "copy-notes"):
        return {"ok": False, "message": "Unknown action: " + (effective or "none")}

    token = token_from_host()
    if not token:
        return {"ok": False, "message": "Set the 1Password service account token (api_token) in Settings → Plugins first"}
    if not onepassword_binary():
        return {"ok": False, "message": "Install 1Password CLI: brew install 1password-cli"}
    item_id = extract_item_id(item)
    if not item_id:
        return {"ok": False, "message": "Missing 1Password item id"}

    field = {"copy-password": "password", "copy-username": "username", "copy-notes": "notes"}[effective]
    send_action(correlation, "running", "Reading " + field + " from 1Password…")
    try:
        text = fetch_field(item_id, field, token)
    except PluginError as error:
        send_action(correlation, "failed", error.message)
        return {"ok": False, "message": error.message}
    if not text and field == "username":
        payload = item.get("payload")
        if isinstance(payload, dict) and isinstance(payload.get("username"), str):
            text = payload["username"]
    if not text:
        send_action(correlation, "failed", "Empty value")
        return {"ok": False, "message": "1Password returned an empty " + field}

    concealed = field != "username"
    clip = {"text": text, "concealed": concealed}
    if concealed:
        clip["clearAfterMs"] = CLIPBOARD_CLEAR_MS
    rpc_call("writeClipboard", clip)
    send_action(correlation, "done")
    if effective == "copy-password":
        return {"ok": True, "message": "Copied password; clipboard clears in 30 seconds"}
    if effective == "copy-username":
        return {"ok": True, "message": "Copied username"}
    return {"ok": True, "message": "Copied note; clipboard clears in 30 seconds"}


# MARK: - passwords capability ops


def require_ready():
    token = token_from_host()
    if not token:
        raise PluginError(-32003, "Set the 1Password service account token (api_token) first")
    if not onepassword_binary():
        raise PluginError(-32603, "1Password CLI (op) is not installed. Run: brew install 1password-cli")
    return token


def whoami(token):
    proc = run_op(["whoami", "--format=json"], token)
    if proc.returncode != 0:
        return None
    raw = (proc.stdout or "").strip()
    if not raw:
        return {}
    try:
        return json.loads(raw)
    except ValueError:
        return {}


def capability_status():
    token = token_from_host()
    if not token or not onepassword_binary():
        return {"state": "missing"}
    info = whoami(token)
    if info is None:
        return {"state": "signedOut"}
    account = ""
    if isinstance(info, dict):
        for key in ("email", "user_email", "account"):
            if isinstance(info.get(key), str) and info[key]:
                account = info[key]
                break
    result = {"state": "ok"}
    if account:
        result["account"] = account
    return result


def capability_unlock():
    return {"state": capability_status()["state"]}


def capability_list(params):
    token = require_ready()
    query = params.get("query") if isinstance(params.get("query"), str) else ""
    try:
        limit = int(params.get("limit", 100))
    except (TypeError, ValueError):
        limit = 100
    limit = max(1, limit)
    kinds = params.get("kinds")
    kinds = [k for k in kinds if isinstance(k, str)] if isinstance(kinds, list) else []
    rows = []
    for item in match_items(list_items(token), query):
        row = base_row(item)
        if row is None:
            continue
        if kinds and row["secretKind"] not in kinds:
            continue
        rows.append(row)
        if len(rows) >= limit:
            break
    return {"items": rows}


def capability_get(params):
    item_id = strip_prefix(params.get("id"))
    field = params.get("field")
    if not item_id:
        raise PluginError(-32602, "passwords.get needs an id")
    if field not in ("password", "username", "notes"):
        raise PluginError(-32602, "passwords.get field must be password, username or notes")
    token = require_ready()
    return {"value": fetch_field(item_id, field, token)}


def capability_totp(params):
    item_id = strip_prefix(params.get("id"))
    if not item_id:
        raise PluginError(-32602, "passwords.totp needs an id")
    token = require_ready()
    proc = run_op(["item", "get", item_id, "--otp"], token)
    code = (proc.stdout or "").strip()
    if proc.returncode != 0 or not code:
        raise PluginError(-32603, op_failure(proc, "Could not read the TOTP code"))
    period = 30
    expires_in = period - int(time.time()) % period
    return {"code": code, "expiresIn": expires_in}


def capability_open(params):
    item_id = strip_prefix(params.get("id"))
    if not item_id:
        raise PluginError(-32602, "passwords.open needs an id")
    token = require_ready()
    url = ""
    proc = run_op(["item", "get", item_id, "--format=json"], token)
    if proc.returncode == 0 and (proc.stdout or "").strip():
        try:
            details = json.loads(proc.stdout)
        except ValueError:
            details = None
        if isinstance(details, dict):
            url = item_url(details)
    if not url.lower().startswith(("http://", "https://")):
        return {"ok": False}
    opener = shutil.which("open")
    if not opener:
        return {"ok": False}
    try:
        subprocess.Popen(
            [opener, url],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        return {"ok": False}
    return {"ok": True}


def handle_request(message):
    request_id = message.get("id")
    method = message.get("method")
    params = message.get("params")
    if not isinstance(params, dict):
        params = {}
    try:
        if method == "search":
            result = do_search(params)
        elif method == "invoke":
            result = do_invoke(params, request_id)
        elif method == "reload":
            result = {"ok": True}
        elif method == "passwords.status":
            result = capability_status()
        elif method == "passwords.unlock":
            result = capability_unlock()
        elif method == "passwords.list":
            result = capability_list(params)
        elif method == "passwords.get":
            result = capability_get(params)
        elif method == "passwords.totp":
            result = capability_totp(params)
        elif method == "passwords.open":
            result = capability_open(params)
        elif method == "initialize":
            raise PluginError(-32600, "duplicate initialize")
        else:
            raise PluginError(-32601, "Method not found: " + str(method))
        send({"jsonrpc": "2.0", "id": request_id, "result": result})
    except PluginError as error:
        send({"jsonrpc": "2.0", "id": request_id, "error": {"code": error.code, "message": error.message}})
    except Exception as error:  # never leave the host waiting on an unhandled error
        log("internal error: " + str(error))
        send({
            "jsonrpc": "2.0",
            "id": request_id,
            "error": {"code": -32603, "message": str(error)},
        })


def declaration_params():
    return {
        "protocol": 1,
        "plugin": {"id": PLUGIN_ID, "name": PLUGIN_NAME, "version": PLUGIN_VERSION},
        "capabilities": ["passwords"],
        "triggers": [{"trigger": TRIGGER, "capability": "passwords", "label": PLUGIN_NAME}],
    }


def main():
    send({"jsonrpc": "2.0", "method": "initialize", "params": declaration_params()})
    first = sys.stdin.readline()
    if not first:
        return 0
    try:
        message = json.loads(first)
    except ValueError:
        send({
            "jsonrpc": "2.0",
            "id": None,
            "error": {"code": -32700, "message": "Parse error: invalid JSON"},
        })
        return 1
    if message.get("method") != "initialize" or "id" not in message:
        send({
            "jsonrpc": "2.0",
            "id": message.get("id"),
            "error": {"code": -32006, "message": "initialize must be the first request"},
        })
        return 1
    params = message.get("params") if isinstance(message.get("params"), dict) else {}
    if params.get("protocol") != 1:
        send({
            "jsonrpc": "2.0",
            "id": message["id"],
            "error": {
                "code": -32007,
                "message": "unsupported protocol version " + str(params.get("protocol")),
            },
        })
        return 1
    send({"jsonrpc": "2.0", "id": message["id"], "result": {"protocol": 1, "ok": True}})

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            incoming = json.loads(line)
        except ValueError:
            send({
                "jsonrpc": "2.0",
                "id": None,
                "error": {"code": -32700, "message": "Parse error: invalid JSON"},
            })
            continue
        if not isinstance(incoming, dict):
            continue
        if "method" in incoming:
            if "id" in incoming:
                threading.Thread(target=handle_request, args=(incoming,), daemon=True).start()
            elif incoming.get("method") == "cancel":
                continue
        else:
            resolve_response(incoming)
    return 0


if __name__ == "__main__":
    sys.exit(main())
