#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Roll out sem-assistant on the server.

Run from the repository root on the server after `git pull`:

    python3 dev/rollout.py rollout    # build, test, restart, verify
    python3 dev/rollout.py rollback   # previous emacs image back into service
    python3 dev/rollout.py status     # deployed vs checked-out commit
    python3 dev/rollout.py orgnote-sync   # run the orgnote sync cycle now

Rollout steps:
  1. Preflight: .env present, compose available, warn on local changes.
  2. Keep the running emacs image as sem-emacs:previous.
  3. Build the emacs image.
  4. Run the ERT suite inside the NEW image (no network, repo mounted
     read-only, data/ hidden). On failure the old image is restored and
     nothing is restarted.
  5. Rebuild org-ui/dist when org-ui sources or the local config changed
     (node:22 container, no node needed on the host).
  6. `compose up -d`: recreates only services whose image or config changed.
  7. Restart webdav when webdav/ changed (its config files are bind mounts).
  8. Wait for the daemon readiness probe; check https://WEBDAV_DOMAIN/ui/.
  9. Record the deployed state in .rollout-state.json.

Stdlib only. Override the tools with COMPOSE="podman-compose" and
CONTAINER="podman" when auto-detection picks the wrong ones.
"""

import argparse
import hashlib
import json
import os
import shlex
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STATE_FILE = ROOT / ".rollout-state.json"
IMAGE = "sem-emacs"
LATEST = f"{IMAGE}:latest"
PREVIOUS = f"{IMAGE}:previous"
NODE_IMAGE = "docker.io/library/node:22-alpine"
SOCKET = "sem-server"
READINESS_EXPR = (
    "(if (and (fboundp 'sem-init-readiness-probe) (sem-init-readiness-probe)) t nil)"
)
READINESS_TIMEOUT_SEC = 300
ORGNOTE_RUNNING_EXPR = "(if (sem-orgnote-running-p) t nil)"
ORGNOTE_TIMEOUT_SEC = 900
TEST_COMMAND = [
    "emacs", "-Q", "--batch",
    "--eval",
    '(progn (setq package-user-dir (car (file-expand-wildcards "/app/.eask/*/elpa")))'
    " (package-initialize))",
    "-l", "/src/app/elisp/tests/sem-test-runner.el",
]

DRY_RUN = False


class RolloutError(Exception):
    """A step failed; the message says what to do next."""


def log(msg):
    print(f"==> {msg}", flush=True)


def warn(msg):
    print(f"WARNING: {msg}", file=sys.stderr, flush=True)


def run(cmd, check=True, capture=False, mutating=True, **kw):
    """Run CMD (a list). In dry-run mode mutating commands are only printed."""
    print("   $ " + " ".join(shlex.quote(c) for c in cmd), flush=True)
    if DRY_RUN and mutating:
        return subprocess.CompletedProcess(cmd, 0, "", "")
    result = subprocess.run(
        cmd, cwd=ROOT, text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None, **kw)
    if check and result.returncode != 0:
        detail = (result.stderr or "").strip() if capture else ""
        raise RolloutError(f"command failed (exit {result.returncode}): {cmd[0]} {detail}")
    return result


def works(cmd):
    try:
        return subprocess.run(cmd, cwd=ROOT, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


def detect_tools():
    """Return (compose argv prefix, container runtime binary)."""
    compose = os.environ.get("COMPOSE")
    container = os.environ.get("CONTAINER")
    if compose:
        compose = shlex.split(compose)
    else:
        for cand in (["docker", "compose"], ["podman", "compose"],
                     ["docker-compose"], ["podman-compose"]):
            if shutil.which(cand[0]) and works(cand + ["version"]):
                compose = cand
                break
    if not compose:
        raise RolloutError("no compose tool found; set COMPOSE=...")
    if not container:
        container = "podman" if "podman" in compose[0] else "docker"
    if not shutil.which(container):
        raise RolloutError(f"container runtime '{container}' not found; set CONTAINER=...")
    return compose, container


def read_env():
    env_file = ROOT / ".env"
    values = {}
    for line in env_file.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, val = line.partition("=")
        values[key.strip()] = val.strip().strip('"').strip("'")
    return values


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, text=True,
                          capture_output=True).stdout.strip()


def tree_hash(path):
    """Git tree hash of PATH at HEAD ('' when absent)."""
    return git("rev-parse", f"HEAD:{path}")


def file_hash(path):
    p = ROOT / path
    return hashlib.sha256(p.read_bytes()).hexdigest() if p.exists() else ""


def current_inputs():
    """Fingerprints of the parts that need explicit handling on change."""
    return {
        "org-ui": tree_hash("org-ui") + ":" + file_hash("org-ui/public/config.json"),
        "webdav": tree_hash("webdav"),
    }


def load_state():
    try:
        return json.loads(STATE_FILE.read_text())
    except (OSError, ValueError):
        return {}


def save_state(state):
    if DRY_RUN:
        return
    STATE_FILE.write_text(json.dumps(state, indent=2) + "\n")


def image_exists(container, ref):
    return works([container, "image", "inspect", ref])


def image_id(container, ref):
    r = subprocess.run([container, "image", "inspect", "--format", "{{.Id}}", ref],
                       cwd=ROOT, text=True, capture_output=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def preflight():
    if not (ROOT / ".env").exists():
        raise RolloutError(".env not found in the repository root")
    dirty = git("status", "--porcelain", "--untracked-files=no")
    if dirty:
        warn("tracked files have local changes; they will be deployed as is:\n" + dirty)
    log(f"commit {git('rev-parse', '--short', 'HEAD')}: {git('log', '-1', '--format=%s')}")


def run_tests(container):
    log("running the ERT suite inside the new image")
    cmd = [container, "run", "--rm", "--network", "none",
           "-v", f"{ROOT}:/src:ro,z", "--tmpfs", "/src/data",
           "--entrypoint", TEST_COMMAND[0], LATEST, *TEST_COMMAND[1:]]
    if run(cmd, check=False).returncode != 0:
        raise RolloutError("tests failed in the new image")


def build_ui(container):
    log("building org-ui/dist")
    ui = ROOT / "org-ui"
    if not (ui / "public" / "config.json").exists():
        warn("org-ui/public/config.json missing: the UI will use built-in defaults")
    user = (["--userns=keep-id"] if container == "podman"
            else ["--user", f"{os.getuid()}:{os.getgid()}"])
    run([container, "run", "--rm", *user,
         "-v", f"{ui}:/w:z", "-w", "/w",
         "-e", "npm_config_cache=/tmp/npm", "-e", "HOME=/tmp",
         NODE_IMAGE, "sh", "-c", "npm ci --no-fund --no-audit && npm run build"])


def emacs_eval(compose, expr):
    """Evaluate EXPR in the running daemon; return its printed value or None."""
    r = subprocess.run(
        [*compose, "exec", "-T", "emacs", "emacsclient", "-s", SOCKET, "--eval", expr],
        cwd=ROOT, text=True, capture_output=True)
    return r.stdout.strip() if r.returncode == 0 else None


def wait_ready(compose):
    log(f"waiting for the daemon readiness probe (up to {READINESS_TIMEOUT_SEC}s)")
    if DRY_RUN:
        return
    deadline = time.monotonic() + READINESS_TIMEOUT_SEC
    while time.monotonic() < deadline:
        if emacs_eval(compose, READINESS_EXPR) == "t":
            log("daemon is ready")
            return
        time.sleep(5)
    run([*compose, "logs", "--tail", "60", "emacs"], check=False, mutating=False)
    raise RolloutError("daemon not ready in time; inspect the logs above, "
                       "then `make rollback` to return to the previous image")


def check_ui(env, compose):
    domain = env.get("WEBDAV_DOMAIN")
    if not domain or domain == "example.com":
        return
    url = f"https://{domain}/ui/"
    log(f"checking {url}")
    if DRY_RUN:
        return
    for _ in range(6):
        try:
            with urllib.request.urlopen(url, timeout=10) as resp:
                if resp.status == 200:
                    log("org-ui is served")
                    return
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(5)
    warn(f"{url} did not answer 200; check `{' '.join(compose)} logs webdav`")


def cmd_rollout(args):
    preflight()
    compose, container = detect_tools()
    env = read_env()
    state = load_state()
    inputs = current_inputs()
    first = not state

    had_image = image_exists(container, LATEST)
    if had_image:
        run([container, "tag", LATEST, PREVIOUS])
    old_id = image_id(container, LATEST)

    log("building the emacs image")
    run([*compose, "build", "emacs"])

    if args.skip_tests:
        warn("tests skipped")
    else:
        try:
            run_tests(container)
        except RolloutError:
            if had_image:
                run([container, "tag", PREVIOUS, LATEST])
                log("old image restored; nothing was restarted")
            raise

    if (args.force_ui or first or state.get("org-ui") != inputs["org-ui"]
            or not (ROOT / "org-ui" / "dist" / "index.html").exists()):
        build_ui(container)
    else:
        log("org-ui unchanged, skipping its build")

    log("starting services (only changed ones are recreated)")
    run([*compose, "up", "-d"])

    if first or state.get("webdav") != inputs["webdav"]:
        log("webdav config changed, restarting webdav")
        run([*compose, "restart", "webdav"])

    if old_id and old_id == image_id(container, LATEST):
        log("emacs image unchanged")
    wait_ready(compose)
    check_ui(env, compose)

    save_state({**inputs, "commit": git("rev-parse", "HEAD"),
                "deployed_at": time.strftime("%Y-%m-%dT%H:%M:%S%z")})
    log("rollout complete")


def cmd_rollback(_args):
    compose, container = detect_tools()
    if not image_exists(container, PREVIOUS):
        raise RolloutError(f"no {PREVIOUS} image to roll back to")
    log(f"putting {PREVIOUS} back into service")
    run([container, "tag", PREVIOUS, LATEST])
    run([*compose, "up", "-d", "--no-build", "emacs"])
    wait_ready(compose)
    warn("only the emacs image was rolled back; org-ui and webdav config follow "
         "the checked-out commit (git checkout <commit> && make rollout to revert them)")


def cmd_status(_args):
    state = load_state()
    head = git("rev-parse", "HEAD")
    deployed = state.get("commit", "")
    print(f"checked out: {head[:12]}")
    print(f"deployed:    {deployed[:12] or '(never via rollout)'}"
          f"{'  ' + state['deployed_at'] if 'deployed_at' in state else ''}")
    if deployed and deployed != head:
        print("pending commits:")
        print(git("log", "--oneline", f"{deployed}..{head}") or "  (none, HEAD is behind)")
    compose, _ = detect_tools()
    run([*compose, "ps"], check=False, mutating=False)


def cmd_orgnote_sync(_args):
    """Run the cron sync cycle (git pre-pull + orgnote-cli) and wait for it."""
    compose, _ = detect_tools()
    enabled = emacs_eval(compose, "(if (sem-orgnote-enabled-p) t nil)")
    if enabled is None:
        raise RolloutError("cannot reach the daemon (is the emacs container running?)")
    if enabled != "t":
        raise RolloutError("orgnote sync is disabled: set ORGNOTE_API_TOKEN in .env "
                           "and roll out, or orgnote-cli is missing in the image")
    if emacs_eval(compose, ORGNOTE_RUNNING_EXPR) == "t":
        log("a sync is already running, waiting for it")
    else:
        log("starting the sync cycle (git pre-pull, then orgnote-cli)")
        if emacs_eval(compose, "(progn (sem-orgnote-sync-cycle) t)") != "t":
            raise RolloutError("sync cycle did not start; see logs/ and errors.org")
    deadline = time.monotonic() + ORGNOTE_TIMEOUT_SEC
    while emacs_eval(compose, ORGNOTE_RUNNING_EXPR) == "t":
        if time.monotonic() > deadline:
            raise RolloutError(f"sync still running after {ORGNOTE_TIMEOUT_SEC}s")
        time.sleep(2)
    log("sync finished; tail of logs/orgnote-cli.log:")
    log_file = ROOT / "logs" / "orgnote-cli.log"
    if log_file.exists():
        print("\n".join(log_file.read_text(errors="replace").splitlines()[-15:]))
    else:
        warn(f"{log_file} not found")


def main():
    global DRY_RUN
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("rollout", help="build, test, restart, verify")
    p.add_argument("--skip-tests", action="store_true",
                   help="do not run the ERT suite in the new image")
    p.add_argument("--force-ui", action="store_true", help="rebuild org-ui even if unchanged")
    p.add_argument("--dry-run", action="store_true",
                   help="print mutating commands instead of running them")
    sub.add_parser("rollback", help="return to the previous emacs image")
    sub.add_parser("status", help="show deployed vs checked-out commit")
    sub.add_parser("orgnote-sync", help="run the orgnote sync cycle now and wait for it")
    args = parser.parse_args()
    DRY_RUN = getattr(args, "dry_run", False)
    handler = {"rollout": cmd_rollout, "rollback": cmd_rollback, "status": cmd_status,
               "orgnote-sync": cmd_orgnote_sync}
    try:
        handler[args.command](args)
    except RolloutError as err:
        print(f"ROLLOUT FAILED: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
