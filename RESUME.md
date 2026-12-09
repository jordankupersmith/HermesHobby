# RESUME.md — start here after clearing the chat

One-screen handoff. Updated 2026-12-09.

## Where things stand

- **Phases 0–7 done.** Phase 5 (KVM `media-vm` + media stack) and Phase 7
  (verification + runbook) are live. Phase 6 (Telegram assistant) is live.
- **Phase 8 in progress:** documentation truth pass, Apache-2.0 licence
  (decided 2026-12-04, repo stays public), encrypted weekly backup
  (`phase8_backup.sh`), digest-pinned images (P8-A5), Phase 8 gates
  (`phase8_guardrail_test.sh`, `phase8_diag.sh`), CI, the redaction + history
  rewrite (M4) and the `v1.0.0` tag. Security audit: H1, H2, M1, M3, M5, L1–L3
  fixed; M2 (digest pinning) is done — all nine images are pinned by `@sha256:`.
- **Baseline:** commit `fe7fe86`. The working tree has uncommitted Phase 8
  changes; check `git status` before assuming a clean tree. Nothing is pushed.

## Live pins and next commands

- **Live pins (of record):** `jellyfin/jellyfin:12.4` (digest-pinned) ↔
  `Jellyfin-12.z.wgt` client; `bazarr` `1.5.6`; qBittorrent listens on the
  AirVPN reserved port `37686` inside gluetun's netns. Bazarr reports a
  per-movie `missing=[…]` subtitle list; `missing=[]` is the goal.
- **Next commands (owner-run, needs sudo):**

  ```bash
  cd /home/USERNAME/Documents/SystemBuild
  sudo bash phase5_step1_install.sh                       # canonical root-owned copies
  sudo bash /usr/local/sbin/phase5/phase5_apply.sh        # want VERIFY_FAILS=0
  sudo bash /usr/local/sbin/phase5/phase5_diag.sh         # want VERIFY_FAILS=0
  sudo bash bazarr_status.sh --assign <radarrId|title>    # give a movie the language profile
  ```

- Phase 8 backup first run and install: `phase5_manual_steps.md` Step 11
  (`sudo bash phase8_step1_install.sh`, then `--plan` → `--apply` → `--verify`
  → `--restore-check`).

## Normalizer fix 61 — trust the stream, not the container

Library files are rewritten once by `media-normalize` (`phase5_apply.sh`).
**fix 61 (2026-11-18):** never compare `format=duration` (a container's
duration is its longest stream, so a longer German dub makes a correct remux
look truncated). The film is the largest non-cover-art video stream, mapped by
its absolute index (a remux's first video stream may be mjpeg cover art), and
its runtime is verified against the source's own video stream (±5 s). If the
runtime cannot be probed the file is skipped, not remuxed blind (fix 89 adds the
packet-count fallback). Details: `AGENTS.md` Rule 2b, `PROJECT_MEMORY.md`
FIX 61, `phase5_manual_steps.md` §10i.

## Read in this order

1. `~/.opencode/plan/2026-12-04-phase8-build-plan.md` — the active plan (§2 remaining milestones, §3 routed table).
2. `TODO.md` — backlog and the Phase 8 section.
3. `OPERATIONS.md` §1 — day-2 operations and post-reboot checks.
4. `PROJECT_MEMORY.md` — decision log. §2a is the version-pairing invariant.
5. `AGENTS.md` — agent rules. Read before touching the media stack.

## Constraints that bite

- **Rule 0 — match the client and server first.** If a TV app shows the library
  but every play fails, check the Jellyfin major (12.x) against the client
  before anything else. See `PROJECT_MEMORY.md` §2a.
- **Rule 2b — normalizer policy (fix 78).** One audio track; Spanish subtitle
  tracks are kept; other subtitle languages are dropped; video is copied
  byte-for-byte. A ~32 GB result from a 43 GB remux is expected.
- **Rule 3 — change protocol.** `bash -n` → guardrail `VERIFY_FAILS=0` →
  mutation-test each new assertion → `phase*_step1_install.sh` → apply → diag →
  update `PROJECT_MEMORY.md`, `TODO.md` and `phase5_manual_steps.md`.
- **Secrets never leave the process.** No secret in logs, chat, argv or
  `/tmp`. The repo is public: read `git diff --cached` before every push.

## Quick checks

```bash
cd /home/USERNAME/Documents/SystemBuild
git status --short
bash phase5_guardrail_test.sh          # want VERIFY_FAILS=0
bash phase7_guardrail_test.sh          # want VERIFY_FAILS=0
bash phase8_guardrail_test.sh          # want VERIFY_FAILS=0 (LAN-identifier gate fails until the M4 rewrite)
bash phase8_diag.sh                    # read-only; FAIL/SKIP lines are the to-do list
sudo bash /usr/local/sbin/phase7/phase7_diag.sh   # want VERIFY_FAILS=0
```
