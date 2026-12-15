#!/usr/bin/env python3
"""End-to-end checks for margins-cli against a local fake OpenAI-compatible server (no network, no API key)."""

import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLAN = {
    "slug": "tighten intro",
    "summary": "Tightened the opening sentence.",
    "notes": [],
    "edits": [{"op": "replace", "blockId": "b1", "html": "<p>Short intro.</p>"}],
    "reply": "",
}


class FakeOpenAI(BaseHTTPRequestHandler):
    requests = []
    # Replies served to successive chat completions; the last one repeats.
    replies = [json.dumps(PLAN)]

    def log_message(self, *_args):
        pass

    def send_json(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        FakeOpenAI.requests.append(("GET", self.path, self.headers.get("Authorization"), None))
        if self.path == "/v1/models":
            self.send_json(200, {"data": [{"id": "zeta-model"}, {"id": "alpha-model"}]})
        else:
            self.send_json(404, {"error": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(length) or b"{}")
        FakeOpenAI.requests.append(("POST", self.path, self.headers.get("Authorization"), body))
        if self.path != "/v1/chat/completions":
            self.send_json(404, {"error": "not found"})
            return
        index = min(sum(1 for r in FakeOpenAI.requests if r[0] == "POST") - 1, len(FakeOpenAI.replies) - 1)
        self.send_json(200, {"choices": [{"message": {"role": "assistant", "content": FakeOpenAI.replies[index]}}]})


def cli_path():
    subprocess.run(["swift", "build", "--product", "margins-cli"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    bin_dir = subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, check=True,
                             capture_output=True, text=True).stdout.strip()
    return Path(bin_dir) / "margins-cli"


def run(cli, *args, env=None):
    full_env = dict(os.environ)
    full_env.pop("OPENAI_API_KEY", None)
    full_env.update(env or {})
    return subprocess.run([str(cli), *args], capture_output=True, text=True, timeout=60, env=full_env)


def expect(cond, message):
    if not cond:
        raise AssertionError(message)


def check_usage_errors(cli):
    for args in ([], ["models"], ["models", "nonsense"], ["frobnicate", "openai"]):
        result = run(cli, *args)
        expect(result.returncode == 2, f"{args} exits 2 (got {result.returncode})")
        expect("usage: margins-cli" in result.stderr, f"{args} prints usage")
    result = run(cli, "edit", "openai", "--base-url", "http://127.0.0.1:9/v1")
    expect(result.returncode == 2, "edit without an instruction exits 2")


def check_models(cli, base):
    FakeOpenAI.requests.clear()
    result = run(cli, "models", "openai", "--base-url", base, env={"OPENAI_API_KEY": "sk-test"})
    expect(result.returncode == 0, f"models succeeds: {result.stderr}")
    ids = [line.split()[0] for line in result.stdout.splitlines() if line.strip()]
    expect(ids == ["alpha-model", "zeta-model"], f"models sorted by id: {ids}")
    expect(FakeOpenAI.requests[0][2] == "Bearer sk-test", "API key sent from OPENAI_API_KEY")


def check_edit(cli, base, workdir):
    blocks = workdir / "blocks.json"
    blocks.write_text(json.dumps([{"id": "b1", "html": "<p>A long and winding intro.</p>"}, {"id": "b2", "html": "<p>Body.</p>"}]))
    FakeOpenAI.requests.clear()
    FakeOpenAI.replies = [json.dumps(PLAN)]
    result = run(cli, "edit", "openai", "--base-url", base, "--model", "fake-model", "--blocks", str(blocks), "Tighten the intro")
    expect(result.returncode == 0, f"edit succeeds: {result.stderr}")
    expect(json.loads(result.stdout) == PLAN, f"edit prints the decoded plan: {result.stdout}")
    expect("via OpenAI" in result.stderr or "s via " in result.stderr, f"timing line on stderr: {result.stderr}")
    posts = [r for r in FakeOpenAI.requests if r[0] == "POST"]
    expect(len(posts) == 1, "one completion request")
    body = posts[0][3]
    expect(body["model"] == "fake-model", "model passed through")
    expect(posts[0][2] is None, "no Authorization header without a key")
    expect(body["response_format"]["type"] == "json_schema", "structured output requested")
    prompt = body["messages"][1]["content"]
    expect("Tighten the intro" in prompt and "[b1]" in prompt and "[b2]" in prompt, "prompt carries instruction and block ids")

    FakeOpenAI.requests.clear()
    FakeOpenAI.replies = [json.dumps(PLAN)]
    result = run(cli, "edit", "openai", "--base-url", base, "--model", "m", "--blocks", str(blocks),
                 "--quote", "winding", "Is this clear?")
    expect(result.returncode == 0, f"discussion succeeds: {result.stderr}")
    prompt = [r for r in FakeOpenAI.requests if r[0] == "POST"][0][3]["messages"][1]["content"]
    expect("winding" in prompt and "Is this clear?" in prompt, "discussion prompt carries the quote and message")

    FakeOpenAI.requests.clear()
    FakeOpenAI.replies = ["Sorry, no JSON here.", "```json\n" + json.dumps(PLAN) + "\n```"]
    result = run(cli, "edit", "openai", "--base-url", base, "--model", "m", "Tighten")
    expect(result.returncode == 0 and json.loads(result.stdout)["slug"] == "tighten intro", "invalid output is retried once")
    posts = [r for r in FakeOpenAI.requests if r[0] == "POST"]
    expect(len(posts) == 2 and "not a valid edit plan" in posts[1][3]["messages"][1]["content"], "retry explains the problem")

    FakeOpenAI.replies = ["still not json"]
    result = run(cli, "edit", "openai", "--base-url", base, "--model", "m", "Tighten")
    expect(result.returncode == 1 and result.stderr.startswith("error:"), "a second invalid reply fails with exit 1")

    result = run(cli, "edit", "openai", "--base-url", base, "Tighten")
    expect(result.returncode == 1 and "Choose a model" in result.stderr, "OpenAI-compatible edit needs a model")
    result = run(cli, "edit", "openai", "--base-url", base, "--model", "m", "--blocks", str(workdir / "missing.json"), "x")
    expect(result.returncode == 1 and result.stderr.startswith("error:"), "missing blocks file reports an error")


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), FakeOpenAI)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_address[1]}/v1"
    try:
        cli = cli_path()
        with tempfile.TemporaryDirectory(prefix="margins-cli-test-") as tmp:
            check_usage_errors(cli)
            check_models(cli, base)
            check_edit(cli, base, Path(tmp))
    finally:
        server.shutdown()
    print("margins-cli checks passed")


if __name__ == "__main__":
    try:
        main()
    except AssertionError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
