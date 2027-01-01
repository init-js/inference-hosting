"""Run with ./smoke-test.sh. Override PORT, MODEL or TIMEOUT (seconds) as needed."""

import json
import os
import re
import sys
from http.client import HTTPException
from urllib.error import HTTPError
from urllib.request import Request, urlopen

HOST = f"http://127.0.0.1:{os.getenv('PORT') or '8080'}"
MODEL = os.getenv("MODEL") or "coder"
TIMEOUT = int(os.getenv("TIMEOUT") or "180")


def request(path, **payload):
    req = Request(HOST + path, headers={"Content-Type": "application/json"})
    if payload:
        req.data = json.dumps({"model": MODEL, **payload}).encode()
    return urlopen(req, timeout=TIMEOUT)


def check_model():
    with request("/v1/models") as response:
        models = [item["id"] for item in json.load(response)["data"]]
    if MODEL not in models:
        raise ValueError(f"Available models: {', '.join(models)}")


def check_stream():
    messages = [{"role": "user", "content": "What is 17 * 23? Reply with only the number."}]
    chunks = []
    with request("/v1/chat/completions", messages=messages, stream=True, max_tokens=512) as response:
        for line in response:
            if not line.startswith(b"data:"):
                continue
            data = line[5:].strip()
            if data == b"[DONE]":
                break
            event = json.loads(data)
            if "error" in event:
                raise ValueError(event["error"])
            for choice in event["choices"]:
                chunks.append(choice["delta"].get("content") or "")
        else:
            raise ValueError("Stream ended without [DONE]")
    answer = "".join(chunks).strip()
    if re.fullmatch(r"391[.]?", answer.strip("*` ")) is None:
        raise ValueError(f"Expected 391, got {answer[:200]!r}")


def check_running():
    # Check after inference so llama-swap has had a chance to load the model.
    with request("/running") as response:
        states = {item["model"]: item["state"] for item in json.load(response)["running"]}
    if states.get(MODEL) != "ready":
        raise ValueError(f"Expected {MODEL} to be ready, got {states}")


def responses_text(items):
    with request("/v1/responses", input=items, stream=False, max_output_tokens=512) as response:
        result = json.load(response)
    if result.get("status") != "completed":
        raise ValueError(result.get("error") or result.get("incomplete_details") or result.get("status") or "Missing response status")
    return "".join(
        part["text"] for item in result["output"] if item["type"] == "message"
        for part in item["content"] if part["type"] == "output_text"
    )


def check_responses():
    answer = responses_text([
        {"type": "message", "role": "user", "content": "Reply with just the word PONG."}
    ])
    if "PONG" not in answer.upper():
        raise ValueError(f"Expected PONG, got {answer[:200]!r}")


def check_ide_context():
    # PR #35282: Codex sends standalone context before the user message, without call_id.
    filename = "orchid-731.txt"
    items = [
        {"type": "function_call_output", "name": "ide_context",
         "output": f"Active file: {filename}"},
        {"type": "message", "role": "user",
         "content": "What is the active filename? Reply with just the filename."},
    ]
    answer = responses_text(items)
    if filename not in answer:
        raise ValueError(f"Expected {filename}, got {answer[:200]!r}")


def main():
    tests = [
        ("Model listed", check_model),
        ("Streaming chat returns 391", check_stream),
        ("llama-swap reports the model ready after inference", check_running),
        ("Responses API replies without IDE context", check_responses),
        ("Responses uses IDE context without call_id (#35282)", check_ide_context),
    ]
    print(f"Testing {MODEL} at {HOST}", flush=True)
    failures = 0
    for label, check in tests:
        try:
            check()
        except HTTPError as exc:
            error = f"HTTP {exc.code} {exc.read(500).decode(errors='replace').strip()}"
        except (HTTPException, OSError, ValueError, KeyError, TypeError) as exc:
            error = str(exc)
        else:
            print(f"✅ {label}", flush=True)
            continue
        failures += 1
        print(f"❌ {label} — {error}", flush=True)
    print(f"{len(tests) - failures}/{len(tests)} passed")
    return int(failures > 0)


if __name__ == "__main__":
    sys.exit(main())
