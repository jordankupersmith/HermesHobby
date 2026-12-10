#!/usr/bin/env python3
"""Shared helper: run a helper script's OWN VM probe under `set -u`.

THE BUG THIS GUARDS (fix 97, live on 2026-12-10)
------------------------------------------------
`library_status.sh` and `jellyfin_admin.sh` built the Jellyfin base-URL list
like this:

    LS_BASES="http://${VM_IP}:8096,http://127.0.0.1:8096" \\
    ssh ... "sudo env LS_BASES=$(printf %q "$LS_BASES") ..."

That is a PREFIX ASSIGNMENT: the value belongs to the `ssh` command's
environment. But bash expands the command line -- the argument list included
-- BEFORE it applies a prefix assignment to the command's environment. So
`"$LS_BASES"` in the argument list was expanded in the PARENT shell, where
`LS_BASES` did not exist yet. Under `set -u` that printed

    library_status.sh: line 745: LS_BASES: unbound variable

inside the command substitution (the substitution then yielded the empty
string, so the parent kept going), and the remote python was handed an EMPTY
base list. The probe found no Jellyfin and the script reported the
misleading "Jellyfin is not answering on <ip>:8096 -- check the container".

The fix hoists the assignment onto its own statement, so the argument list is
expanded with the value already in place.

WHAT THIS MODULE DOES
---------------------
It extracts the probe command FROM THE SCRIPT UNDER TEST (no copy is kept
here -- a copy could drift), runs it with a stub `ssh` first on PATH, and
reports what the remote command actually received. The stub `ssh` writes its
argv to a file; the remote command string is one of those argv entries.

Stdlib only. No VM, no network, no root. This module is a helper, not a
suite: it is not named test_*.py, so the guardrails do not run it directly.
"""
import os
import re
import subprocess
import tempfile

HEREDOC = "<<'PY'"


def extract_probe(src, var):
    """Return the shell text of the script's own VM probe for `var`.

    That is the line that assigns `var` through the line that opens the
    quoted heredoc, with the heredoc marker removed (the body is python that
    runs on the VM; the stub `ssh` never executes it).
    """
    lines = src.split("\n")
    start = None
    for i, ln in enumerate(lines):
        if re.match(r"^%s=" % re.escape(var), ln):
            start = i
            break
    if start is None:
        raise SystemExit("no %s= assignment found in the script" % var)
    end = None
    for j in range(start, len(lines)):
        if HEREDOC in lines[j]:
            end = j
            break
    if end is None:
        raise SystemExit("no %s heredoc found after the %s assignment" % (HEREDOC, var))
    body = list(lines[start:end + 1])
    body[-1] = body[-1].replace(" " + HEREDOC, "")
    return "\n".join(body)


def run_probe(src, var, setup):
    """Run the script's own probe with a stub `ssh` on PATH.

    `setup` is shell text (variable definitions) prepended to the probe.
    Returns (rc, stdout, stderr, ssh_argv_string).
    """
    d = tempfile.mkdtemp(prefix="prefix-probe-")
    stubdir = os.path.join(d, "bin")
    os.makedirs(stubdir)
    rec = os.path.join(d, "ssh-args")
    stub = os.path.join(stubdir, "ssh")
    with open(stub, "w") as f:
        f.write("#!/bin/sh\nprintf '%s\\n' \"$*\" > " + rec + "\nexit 0\n")
    os.chmod(stub, 0o755)
    script = os.path.join(d, "probe.sh")
    with open(script, "w") as f:
        f.write("#!/usr/bin/env bash\nset -u\n")
        f.write(setup)
        f.write(extract_probe(src, var))
        f.write("\n")
    env = dict(os.environ)
    env["PATH"] = stubdir + os.pathsep + env.get("PATH", "")
    r = subprocess.run(["bash", script], capture_output=True, text=True, env=env)
    args = ""
    if os.path.exists(rec):
        with open(rec) as f:
            args = f.read()
    return r.returncode, r.stdout, r.stderr, args


def env_value(args, name):
    """The value `name` was given inside the remote command string."""
    m = re.search(r"(?:^|\s)%s=(\S*)" % re.escape(name), args)
    return m.group(1) if m else ""
