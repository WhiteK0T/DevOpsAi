"""Управляет командами и ключами через внутренний API LiteLLM.

Запускайте из корня проекта через обёртку на хосте.
    ./scripts/keys.sh init
    ./scripts/keys.sh create
    ./scripts/keys.sh revoke team-a

Обёртка выполняет этот код внутри контейнера LiteLLM. Мастер-ключ берётся
из окружения контейнера. В stdout выводится только выданный ключ команды,
чтобы обёртка могла записать его в .secrets.
"""

import json
import math
import os
import re
import sys
from datetime import date
from urllib.error import HTTPError
from urllib.request import Request, urlopen

MASTER = os.environ["LITELLM_MASTER_KEY"]
MODELS = ["qwen2.5:0.5b"]
INITIAL_RPM = {"team-a": 5, "team-b": 20}
BUDGET_PERIODS = {
    "1": ("Ежедневно", "1d"),
    "2": ("Еженедельно", "7d"),
    "3": ("Ежемесячно", "1mo"),
    "4": ("Без сброса", None),
}


def api(path, body=None, token=MASTER):
    """Возвращает JSON-ответ LiteLLM. Без тела отправляет GET, с телом — POST."""
    request = Request(
        "http://127.0.0.1:4000" + path,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    with urlopen(request, timeout=30) as response:
        return json.load(response)


def ask(prompt):
    """Пишет вопрос в stderr и возвращает ответ без пробелов по краям."""
    print(prompt, end=" ", file=sys.stderr, flush=True)
    return input().strip()


def positive_int(label, maximum):
    """Повторяет вопрос, пока не получит целое число от 1 до maximum включительно."""
    while True:
        value = ask(label).lstrip("0")
        if not re.fullmatch(r"[0-9]+", value):
            print("Введите целое число больше нуля.", file=sys.stderr)
        elif len(value) > len(str(maximum)) or int(value) > maximum:
            print(f"Максимальное значение — {maximum}.", file=sys.stderr)
        else:
            return int(value)


def budget():
    """Возвращает сумму в USD и пару (название периода, код). Без сброса код равен None."""
    while True:
        value = ask("Бюджет в USD:").replace(",", ".")
        if re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", value) and 0 < float(value) < math.inf:
            break
        print("Введите положительную сумму, например 2.50.", file=sys.stderr)
    for number, (label, _) in BUDGET_PERIODS.items():
        print(f"{number}. {label}", file=sys.stderr)
    while (period := ask("Когда сбрасывать бюджет (1–4)?")) not in BUDGET_PERIODS:
        print("Выберите один вариант.", file=sys.stderr)
    return value, BUDGET_PERIODS[period]


def confirm(prompt):
    """Принимает явное согласие на русском или английском. Пустой ответ означает отказ."""
    return ask(prompt + " [д/Н]").lower() in {"да", "д", "yes", "y"}


def prompt_limits(team):
    """Собирает ограничения ключа и запрашивает подтверждение выдачи.

    Возвращает None при отмене и пустой словарь при двойном подтверждении
    выдачи без ограничений.
    """
    print("""Выберите ограничения для ключа
1. Запросы в минуту (RPM)
2. Токены в минуту (TPM)
3. Бюджет в USD
4. Срок действия
5. Без ограничений""", file=sys.stderr)
    while True:
        choices = [item.strip() for item in ask("Номера через запятую, например 1,3:").split(",")]
        selected = set(choices)
        if choices == ["5"]:
            break
        if selected <= {"1", "2", "3", "4"} and len(selected) == len(choices):
            break
        print("Укажите номера 1–4 без повторов или только 5.", file=sys.stderr)

    limits = {}
    summary = [f"Команда — {team}"]
    for number, field, label in (("1", "rpm_limit", "RPM"), ("2", "tpm_limit", "TPM")):
        if number in selected:
            limits[field] = positive_int(f"{label}:", 2**63 - 1)
            summary.append(f"{label} — {limits[field]}")
    if "3" in selected:
        amount, (label, period) = budget()
        limits.update(max_budget=float(amount), budget_duration=period)
        summary.append(f"Бюджет — ${amount}, {label.lower()}")
    if "4" in selected:
        days = positive_int("Срок действия в днях:", (date.max - date.today()).days - 1)
        limits["duration"] = f"{days}d"
        summary.append(f"Срок действия — {days} дн.")
    if not limits:
        summary.append("Без ограничений по частоте, токенам, бюджету и сроку действия.")

    print("\nПараметры ключа", *summary, sep="\n", file=sys.stderr)
    if "max_budget" in limits:
        print("При нулевой цене модели бюджет не расходуется. Проверьте тариф в litellm/config.yaml.", file=sys.stderr)
    if not confirm("Создать ключ?"):
        return None
    if not limits and not confirm("Подтверждаете выдачу бессрочного ключа без лимитов?"):
        return None
    return limits


def create_team_key(name, limits):
    """Находит или создаёт команду и выпускает ключ с выбранными для него лимитами."""
    teams = api("/team/list?team_alias=" + name)
    team = next((t for t in teams if t["team_alias"] == name), None)
    if team is None:
        team = api("/team/new", {"team_alias": name, "models": MODELS})
    result = api("/key/generate", {
        "team_id": team["team_id"], "key_alias": name,
        "models": MODELS, **limits,
    })
    print(result["key"])


def ensure_webui_key(key):
    """Проверяет ключ Open WebUI через список моделей и регистрирует его только при HTTP 401."""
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
    elif sys.argv[1] == "init":
        name = sys.argv[2]
        create_team_key(name, {"rpm_limit": INITIAL_RPM[name]})
    elif sys.argv[1] == "create":
        name = sys.argv[2]
        limits = prompt_limits(name)
        if limits is None:
            print("Выдача отменена.", file=sys.stderr)
        else:
            create_team_key(name, limits)
    elif sys.argv[1] == "revoke":
        api("/key/delete", {"keys": [sys.stdin.read().strip()]})
except (EOFError, KeyboardInterrupt):
    sys.exit("\nВвод прерван.")
except HTTPError as error:
    sys.exit(f"LiteLLM {error.url} вернул HTTP {error.code}. Проверьте docker compose logs litellm")
