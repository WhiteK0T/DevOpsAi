"""Клиент внутреннего API LiteLLM. Запускается через keys.sh внутри контейнера."""

import json
import os
import sys
from urllib.error import HTTPError
from urllib.request import Request, urlopen

MASTER = os.environ["LITELLM_MASTER_KEY"]
MODELS = ["qwen2.5:0.5b"]


def api(path, body=None, token=MASTER):
    request = Request(
        "http://127.0.0.1:4000" + path,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    with urlopen(request, timeout=30) as response:
        return json.load(response)


def create_team_key(name, rpm):
    teams = api("/team/list?team_alias=" + name)
    team = next((t for t in teams if t["team_alias"] == name), None)
    if team is None:
        team = api("/team/new", {"team_alias": name, "models": MODELS})
    result = api("/key/generate", {
        "team_id": team["team_id"], "key_alias": name,
        "models": MODELS, "rpm_limit": int(rpm),
    })
    print(result["key"])


def ensure_webui_key(key):
    if not key.startswith("sk-"):
        sys.exit("Проверьте WEBUI_API_KEY в .env")
    try:
        api("/v1/models", token=key)
    except HTTPError as error:
        if error.code != 401:
            raise
        api("/key/generate", {"key_alias": "open-webui", "key": key, "models": MODELS})


try:
    if sys.argv[1] == "webui":
        ensure_webui_key(sys.stdin.read().strip())
    elif sys.argv[1] == "create":
        create_team_key(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "revoke":
        api("/key/delete", {"keys": [sys.stdin.read().strip()]})
except HTTPError as error:
    sys.exit(f"LiteLLM {error.url} вернул HTTP {error.code}. Проверьте docker compose logs litellm")
