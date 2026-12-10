# SystemBuild — a reproducible home media + local-AI stack

## What this is

A reproducible build of a self-hosted home server on a single Ubuntu host
(`HOSTNAME`). It has two parts:

- a KVM guest, `media-vm`, running a Docker Compose media stack (Jellyfin,
  Jellyseerr, Radarr, Sonarr, Prowlarr, Lidarr, Bazarr, and qBittorrent behind a
  gluetun VPN kill switch);
- a local AI service on the host (LiteLLM proxy, Hermes agent) and a Telegram
  media assistant that drives the media stack.

It is written as runbooks plus fail-closed scripts. Each phase has an apply
script, a read-only diagnostic script and an offline guardrail test. Mistakes
found on the live system are recorded with their cause and a regression test.

The goal is that someone else can follow the same phases on their own hardware
and get the same result, including the reasons behind the awkward decisions.

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the diagram and
[`PROJECT_MEMORY.md`](PROJECT_MEMORY.md) for the decision log.

## Status

| Phase | Scope | State |
| --- | --- | --- |
| 0 | Host inspection / inventory (`phase0_inspect.sh`) | done |
| 1 | Host hardening and storage baseline (`phase1_apply.sh`) | done |
| 2 | Service-user isolation and secret skeleton (`phase2_apply.sh`) | done |
| 3 | Local AI service: LiteLLM proxy and model routing (`phase3_apply.sh`) | done |
| 4 | Hermes agent, pinned commit and manifest (`phase4_apply.sh`) | done |
| 5 | Media VM (KVM `media-vm`) and Docker Compose media stack, VPN kill switch, normalizer (`phase5_apply.sh`) | done |
| 6 | Telegram media assistant (`phase6_apply.sh`, `/opt/media-assistant`) | done |
| 7 | End-to-end integration tests and operations runbook (`phase7_apply.sh`) | done |
| 8 | Documentation truth pass, licensing, backup, public release | done |

The build is complete and released as **`v1.0.0`** (2026-12-10):

- Phases 0–8 are delivered, and the live gates are green on the production host
  (`phase5_diag.sh`, `phase7_apply.sh`, `phase7_diag.sh`, `phase8_diag.sh`, each
  `VERIFY_FAILS=0`).
- Backups are encrypted and copied offsite, and the first archive passed its
  verify and restore checks.

Phase 5 includes the Jellyfin 12.4 upgrade (for the Tizen TV client),
Bazarr for Latin-American Spanish subtitles, and the media normalizer, which
rewrites each title before it is served (see *Normalizer policy* below).
Day-to-day operation is covered in [`OPERATIONS.md`](OPERATIONS.md).

## Layout

| File / directory | Role |
| --- | --- |
| `QUICKSTART.md` | Step-by-step deployment guide. |
| `PROJECT_MEMORY.md` | Decision log: numbered fixes with symptom, root cause, evidence and lesson, plus the version-pairing invariant (§2a). |
| `OPERATIONS.md` | Day-2 runbook: post-reboot check, playback triage, helper reference, failure playbooks, change protocol, secret hygiene. |
| `phase5_manual_steps.md` | Operator runbook for phase 5 (Step 10 is the first-run and day-2 book). |
| `TODO.md` | Backlog. |
| `phase1_apply.sh`, `phase2_apply.sh`, `phase3_apply.sh`, `phase4_apply.sh` | Host baseline, user isolation, LiteLLM and Hermes applies. Each has a matching `*_diag.sh` (phases 3, 4) or guardrail. |
| `phase3_config.yaml`, `phase4_config.yaml` | LiteLLM and Hermes configuration. |
| `phase5_apply.sh` | Idempotent, fail-closed apply for the media stack: compose, normalizer units, re-search and rename timers, permissions, pins. |
| `phase5_diag.sh` | Read-only diagnostics (`VERIFY_FAILS=0` or it says why). |
| `phase5_guardrail_test.sh` | Regression suite for the phase-5 scripts. |
| `phase5_compose.yaml` | Stack definition: pinned images, VM-only port publishing, VPN kill switch. |
| `phase5_step1_install.sh` | Installs root-owned canonical copies under `/usr/local/sbin/phase5/`. |
| `media_assistant.py` | Phase 6 Telegram daemon (stdlib only): allowlisted chats, LLM request extraction, Radarr/Sonarr/qBittorrent state machine. |
| `phase6_apply.sh`, `phase6_diag.sh`, `phase6_guardrail_test.sh`, `phase6_step1_install.sh` | Phase 6 apply, diagnostics, guardrail and canonical install. |
| `phase7_apply.sh`, `phase7_diag.sh`, `phase7_guardrail_test.sh`, `phase7_step1_install.sh` | Phase 7 end-to-end verification, read-only diagnostics, offline guardrail (including public-repo secret checks), canonical install. |
| `vpn.env.example`, `media-assistant.env.example`, `litellm-hermes.env.example` | Sanitized env templates with placeholders only. Copy and fill on the host; never commit the real file. |
| `qbt_admin.sh`, `prowlarr_admin.sh`, `jellyfin_admin.sh`, `radarr_admin.sh`, `bazarr_policy.sh`, `bazarr_status.sh`, `library_status.sh`, `check_normalize.sh`, `make_playback_test.sh`, `diagnose_*.sh` | Day-2 helpers. Each has a header that says what it will and will not touch. |
| `media_remove.sh` | Safe removal of one movie through Radarr, qBittorrent, Jellyfin and the assistant. Plans by default; never a bare `rm`. See `OPERATIONS.md`. |
| `media-rename` (in `phase5_apply.sh`) | Keeps library names PascalCase with no spaces and updates Radarr's paths. Plans by default; runs on a timer. |
| `media-research` (in `phase5_apply.sh`) | Daily re-search for missing movies. |
| `tests/` | **Offline** suites for the helpers and the assistant. No VM, no network, no credentials. |
| `.github/workflows/offline.yml` | CI that runs the offline suites. |
| `LICENSE`, `NOTICE` | Apache-2.0 license and notice. |

The `go-model-router` skill used for AI-assisted development lives in the
global OpenCode config, not in this repository.

## Quick start

> **Using an LLM?** Ask your agent to read `QUICKSTART.md` and execute it in
> planning mode. It is written as a top-to-bottom runbook.

The full guide is **`QUICKSTART.md`**. The short version:

```bash
git clone git@github.com:jordankupersmith/HermesHobby.git SystemBuild
cd SystemBuild
# Phases 0-4: host baseline, user isolation, LiteLLM, Hermes
sudo bash phase1_apply.sh
sudo bash phase2_apply.sh
sudo bash phase3_apply.sh && sudo bash phase3_diag.sh
sudo bash phase4_apply.sh && sudo bash phase4_diag.sh
# Phase 5: media VM and stack
bash phase5_guardrail_test.sh && sudo bash phase5_step1_install.sh
sudo bash /usr/local/sbin/phase5/phase5_apply.sh && sudo bash /usr/local/sbin/phase5/phase5_diag.sh
# Phase 6: Telegram media assistant
bash phase6_guardrail_test.sh && sudo bash phase6_step1_install.sh
# fill TELEGRAM_BOT_TOKEN and TELEGRAM_ALLOWED_IDS in /opt/media-assistant/.env
sudo bash /usr/local/sbin/phase6/phase6_apply.sh && sudo bash /usr/local/sbin/phase6/phase6_diag.sh
# Phase 7: end-to-end verification
bash phase7_guardrail_test.sh && sudo bash phase7_step1_install.sh
sudo bash /usr/local/sbin/phase7/phase7_apply.sh && sudo bash /usr/local/sbin/phase7/phase7_diag.sh
```

Then follow `phase5_manual_steps.md` Step 10 for the steps that need a person
(TV client, Jellyfin users, Jellyseerr).

**Repository name:** the repository was renamed from `hermes_agent` to
**`jordankupersmith/HermesHobby`** on 2026-12-09. GitHub redirects the old URL,
but the clone line above already points at the new name. The pre-rename
mentions elsewhere in the docs are historical records, not live URLs.

## Normalizer policy

The media normalizer rewrites each title once so it matches the household
policy:

- **one audio track**: the best non-commentary track in the film's original
  language. TrueHD, Atmos and DTS-HD tracks are re-encoded to AC3 5.1;
- **Spanish subtitle tracks are kept**, and every other subtitle language is
  dropped. An MKV tags both es-ES and es-419 as `spa`, so a kept track may be
  Castilian. Bazarr also supplies a Latin-American Spanish `.srt`, which Jellyfin
  prefers;
- the video stream is copied byte-for-byte.

A file shrinking from about 43 GB to about 32 GB is expected. Older files
normalized under the previous rule may have fewer subtitle tracks; do not
re-download or re-remux them to add tracks. See `AGENTS.md` Rule 2b and
`PROJECT_MEMORY.md` fix 78.

## Architecture

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the full diagram. In
short: `HOSTNAME` (host) runs Caddy, LiteLLM, Hermes and the media assistant, and
hosts the `media-vm` KVM guest. The guest runs the Docker Compose media stack
behind the VPN kill switch.

## Engineering highlights

- **Fail-closed scripts.** Every apply and diagnostic script stops on the first
  error and reports `VERIFY_FAILS=0` or the reason it did not reach zero.
- **Read-only diagnostics** separate "what is true now" from "what to change".
- **Offline suites.** 21+ suites in `tests/` and the guardrail scripts run with
  no VM, no network and no credentials. CI runs them on every push.
- **Mutation-tested assertions.** Every new guardrail assertion is broken on
  purpose, shown to fail, restored, and checked by hash.
- **Numbered decision log.** `PROJECT_MEMORY.md` records each live-system fix
  with symptom, root cause, evidence and the regression test it produced.
- **Security model** (below): few exposed ports, a VPN kill switch enforced by
  the network namespace, pinned versions, and secrets kept out of the tree.

## Safety model (do not "fix" these)

- **Ports.** Only Jellyfin `:8096`, discovery `:7359/udp` and Jellyseerr via
  Caddy `:8443` face the LAN. Every admin UI (qBittorrent, Radarr, Sonarr,
  Prowlarr, Lidarr, Bazarr, Jellyseerr's own port) is published only on the VM's
  libvirt address `VM_IP` and reached through an SSH tunnel.
- **VPN kill switch.** qBittorrent has no network interface of its own. It shares
  gluetun's network namespace, and gluetun's firewall drops all egress when the
  tunnel is down. Do not add a second route "to make it work".
- **Version pairing** (`PROJECT_MEMORY.md` §2a). The Jellyfin server and the TV
  client must share a major version. The 12.x database migration is one-way.
- **Secrets never enter this tree.** `/opt/media-assistant/.env`,
  `/opt/media-stack/vpn.env`, the deploy key and API keys are root-only and are
  referenced by name only.

## Verification

```bash
# offline suites (no VM, no network, no credentials)
for t in tests/test_*.py; do python3 "$t" || echo "FAIL $t"; done

# phase guardrails (offline)
bash phase5_guardrail_test.sh        # want VERIFY_FAILS=0
bash phase6_guardrail_test.sh
bash phase7_guardrail_test.sh

# live checks on the host (need sudo)
sudo bash /usr/local/sbin/phase5/phase5_diag.sh
sudo bash /usr/local/sbin/phase7/phase7_diag.sh
```

Any edit to `phase5_compose.yaml`, `phase5_apply.sh`, `phase5_diag.sh` or
`phase5_guardrail_test.sh` follows the change protocol in `AGENTS.md` Rule 3:
`bash -n`, guardrail, mutation-test each new assertion, install, apply, diag,
then update the docs in the same change.

## Publishing and secrets

This repository is **public**. Every push is a publication.

1. Before pushing, read `git diff --cached` and run the public-repo secret
   guardrail (`phase7_guardrail_test.sh`).
2. Captured `*.out` transcripts are ignored on purpose. They can contain service
   output; read them before adding one.
3. LAN addresses in the docs (`HOST_LAN_IP`, `VM_IP`) are examples
   and public identifiers. They are not secrets. No credentials, tokens, API
   keys or passwords belong in the tree.
4. The offline suites must pass from a clean clone.

## Further reading

- `PROJECT_MEMORY.md` §2a: the version-pairing invariant.
- `PROJECT_MEMORY.md` fixes 58–66: the phase-5 history and the mistakes behind
  each guardrail assertion.
- `phase5_manual_steps.md` Step 10: the operator runbook.

## License

Apache-2.0. See `LICENSE` and `NOTICE`. The license covers the first-party code
and documentation. Deployed container images keep their own licenses.
