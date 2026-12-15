# TODO — SystemBuild

Backlog of record. The operator runbook stays `phase5_manual_steps.md`; this file
only tracks *what is left*, so nothing depends on a chat scrollback.

> **Handing this build to someone else (or to another AI agent)?** Read
> `PROJECT_MEMORY.md` **§2a "Version-pairing invariant"** first. If a TV/console
> app shows the library but fails every play request, check
> `jellyfin/<server pin>` against the client's compile line
> (`Dashboard → Devices`) *before* touching codecs, transcoding, discovery or
> firewall rules — that mismatch is silent in the server log.

Last updated: **2026-12-10**.

---

## P1 — media stack, first-run (open now)

Details: manual **Step 10** (10a–10i).

- [x] **Apply fix 58 — DONE 2026-11-18 16:31Z** (`apply VERIFY_FAILS=0`,
      `diag VERIFY_FAILS=0`): backup `jellyfin-backup-20261118T163106Z-pre-10.10.6.tar.gz`
      (14M), stepped `10.10.7 → 12.4`, V6 `12.4 image` + `12.4.0`, S5 `12.4.0`.
- [x] **After the 12.4 upgrade (manual 10h):** scan run 2026-11-24 (`jellyfin_admin.sh --scan` → HTTP 204, state Idle), TV playback confirmed on 12.1.wgt, `.wgt` version recorded.
- [x] **Rename the server** — done: `ServerName` = "Family Media" (diag S5).
- [x] **Re-check Jellyseerr on 12.4:** works (user-confirmed 2026-11-24).
- [x] **Family-facing (10e):** done — CA import, Jellyfin users, Jellyseerr user import + permissions, TV + Music libraries, TV playback on 12.1.wgt verified.

- [x] **Finish Prowlarr → Radarr sync.** Done 2026-11-24 (inferred from the three
      successful grabs through Radarr; indexer count not separately verified, but
      search + download worked for all three films).
      application test, cannot connect to Radarr. Connection refused
      (localhost:7878)` → the *Radarr Server* field still holds the pre-filled
      default. Set Prowlarr Server `http://prowlarr:9696`, Radarr Server
      `http://radarr:7878`, Radarr API key, Sync Level `Full Sync` → Test → Save.
      Expect: `api/v1/applications` shows `"implementation":"Radarr"` +
      `"syncLevel":"fullSync"`, and Radarr's indexer count becomes `1` (YTS).
- [x] **qBittorrent WebUI password** permanently set (10b) — diag S9 PASSes the
      600 root-only store; apply recreates the container but the password lives
      in the config, so it survives.
      credentials in Radarr's download client.
      **Scripted (fix 71, 2026-11-20):** `sudo bash qbt_admin.sh --set-password`
      — one atomic run (set + fresh-login proof + 600 root-only store + Radarr
      PUT + ban-clearing restart + `testall`). Needed because qBittorrent's
      temporary password is **regenerated on every container start**, so each
      apply re-created the "Authentication Failure" incident.
- [x] **qBt category** `radarr` → `/data/torrents/movies` **and** the manual-mode
      path switch (10c). On-disk gate passed 2026-11-24: `savePath=/data/torrents/movies`,
      `UseCategoryPathsInManualMode=true` on disk. Functional proof (next grab lands
      in `/data/torrents/movies/`) is still pending — that's the passive first-real-grab
      test.
      path switch (10c).
      **Confirmed 2026-11-19:** the category exists but its `savePath` is
      **empty**, and Radarr already tags the torrent `cat=radarr` — so the name
      is right and the path falls back to the default `/data/torrents`.
      Looking under `torrents/movies/` therefore finds nothing and the 41 GiB
      looks like a leak. `createCategory` returns 409 for an existing name and
      does not change the path; the helper falls back to `editCategory`.
      Scripted: `sudo bash qbt_admin.sh --create-category radarr /data/torrents/movies`
      then `sudo bash qbt_admin.sh --set-radarr-category radarr` (manual 10j).
      **Done 2026-11-19:** category `savePath` = `/data/torrents/movies`
      (`createCategory` 409 → `editCategory` 200). Radarr's client field is
      **`movieCategory`**, not `category` — writing `category` returns HTTP 202
      and is silently ignored (verified against a schema-faithful mock).
      **Still open (fix 69, 2026-11-20):** the path is not used at all until
      `Session\UseCategoryPathsInManualMode` is on — Radarr's add is manual-mode
      (category only, no `savepath`/`autoTMM`), and the switch defaults off, so
      the torrent still landed in `/data/torrents`. Run
      `sudo bash qbt_admin.sh --fix-category-paths` (live, no restart) and
      confirm the next grab's `save_path`.
      **fix 70/72:** it was never applied — the key was written to a
      `qBittorrent.conf` **outside** the `qBittorrent/` subdirectory, which the
      app never reads (fix 72). `phase5_apply.sh` now writes it to
      `/data/config/qbittorrent/qBittorrent/qBittorrent.conf` while qBt is
      stopped and retires the ignored duplicate; `phase5_diag.sh` S3 fails if
      the key is absent/`false` or the duplicate exists. Gate: after an apply,
      `qbt_admin.sh --status` must show the real path and
      `on disk: UseCategoryPathsInManualMode=true`.
- [ ] **`Session\Interface=tun0` is now live on this VM too — verify it can't
      bite.** The fix-72 migration carried `Session\Interface(+Name)=tun0` from
      the retired duplicate into the real conf, so after the 11:1x restart the
      app-level bind is in effect (diag S3 now PASSes it). It is correct while
      gluetun's netns uses `tun0` for both OpenVPN and WireGuard, but a name
      change would leave qBittorrent bound to nothing (`--status` would show
      `disconnected`). Either pin it deliberately with a startup check that the
      interface exists in the netns, or drop it and rely on the netns alone
      (which is the actual boundary). Do not remove it while the client is mid
      download.
- [x] **Both titles imported (2026-11-20 10:33Z / later).** *The Breakfast Club*
      `hasFile True`, `downloadFolderImported 10:33Z`, Jellyfin sees it as 97 min;
      *Ferris Bueller's Day Off* at 100% and importing. Verdict **YES**.
- [x] **Reclaim the pre-remux copies (done — 2026-11-24).** `/data` is 46 G used / 38 G free,
      matching the library-only size (~45 G for the three remuxes + config), so the
      duplicated torrent inodes are gone. `qbt_admin.sh --remove-torrent` is still
      the correct tool if a future reclaim is needed; `--status` confirms it.
- [ ] **Subtitle policy reversed (fix 78) — new titles keep their Spanish subs.**
      Owner decision 2026-11-20: embedded `spa`/`es`/`es-XX` subtitle tracks are
      KEPT (a possibly-Castilian track beats none); every other language is still
      dropped, and Bazarr's es-LA `.srt` stays the preferred file. The normalizer,
      its verify gate, diag S11, AGENTS.md Rule 2b, manual 10i and G21 were all
      re-pinned. **The three existing films stay at 0 embedded subtitles** (owner:
      do not redownload) — Bazarr covers them, which is exactly why the fix-77
      check matters. Next real import is the first proof the new rule runs.
- [x] **Reversed subtitle rule installed** (apply + diag `VERIFY_FAILS=0`,
      17:57Z) — `subs:2->0` in the log is now the *old* entries only; the next
      import is the first proof the normalizer keeps `spa`.
- [x] **All three films have a Spanish subtitle on disk** (2026-11-20 19:49Z):
      Ferris `.es-MX.srt` + `.es.srt`; Breakfast Club the same pair after
      `--search` (the first attempt wrote nothing — transient provider miss);
      Project Hail Mary `.es-MX.hi.srt` (row 3, cutoff satisfied).
- [x] **Jellyfin indexing verified — and it exposed a naming bug (fix 83).**
      `--subs` reports `.es.srt` as `spa Spanish`, `.es-MX.srt` as
      `? Indefinido`, and `.es-MX.hi.srt` as **`hin Hindi`**: Jellyfin resolves
      the rightmost filename token as a culture, and the HI repair only fires
      when the token to its left is a real culture (`es`, not `es-MX`).
- [x] **3-row profile applied** (`ea, es, es.hi`, cutoff on `es.hi`).
- [x] **PHM's LatAm-HI file removed** (Jellyfin read it as Hindi).
- [x] **PHM recompute (fix 84)** — `--rescan` now syncs, scans and recomputes.
- [x] **Root cause found (fix 85): Bazarr trusted Radarr's import-time language list.**
      Bazarr's `audio_language` came from `movieFile.languages`, which still
      named Spanish/French/German/... after the normalizer left one English
      track, and `audio_exclude=True` then dropped every Spanish row — so
      `missing_subtitles` was `[]` and the search job exited in 0.13 s.
      **Done 2026-11-21:** `--fix-audio-source` live (`parse_embedded_audio_track=True`),
      PHM's list rebuilt to `ea, es, es.hi`, and the search then downloaded one.
- [x] **PHM's subtitle is plain Castilian, mislabelled `.hi` (fix 86).** The
      text has 1 HI-regex hit in 2445 cues (the year in the title card), so
      Bazarr named it `.es.hi.srt` and Jellyfin showed *HI Spanish*.
      **Done 2026-11-21:** renamed to `.es.srt`, `--rescan 1`, `--scan`, `--subs`
      → `spa external Spanish`, no `HI`, no `hin`. All three films now carry a
      plain non-HI Spanish track.
- [ ] **`missing: ea, es.hi` is expected on all three films, not a fault.**
      The `es.hi` row is the last resort and the providers have no HI match for
      these releases; the `ea` row can never be matched at all
      (`Subliminal` filters on `language.basename`, `spl` vs `es-MX`, fix 86), so
      it stays missing until a Castilian search happens to return an MX-tagged
      file — which is how Ferris/Breakfast got theirs. Bazarr retries both every
      6 h harmlessly. **Do not delete the `ea` row** to silence it: it is what
      ranks a `.es-MX.srt` as *best*, and dropping rows risks the LatAm sidecar
      being treated as unwanted.
- [ ] **Re-install + diag to verify fix 79 live**: `phase5_step1_install.sh`
      then `phase5_diag.sh`; S11 must print audio/subs **and languages** for the
      newest file with no `audio=?`.
- [ ] **`check_normalize.sh` does not yet print subtitle languages.** It reports
      audio/subs counts, which under fix 78 can read `subs:2` without saying
      whether both are `spa` (diag S11 does check languages). Low priority; add
      if a title with mixed-language subs shows up.
- [ ] **Install the reversed rule into media-vm.** The scripts live in the repo
      and the *units* come from `phase5_apply.sh`; the normalizer binary itself is
      rewritten by an apply:
      `sudo bash phase5_step1_install.sh` then
      `sudo bash /usr/local/sbin/phase5/phase5_apply.sh` (VERIFY_FAILS=0), then
      `sudo bash /usr/local/sbin/phase5/phase5_diag.sh` (S11 now reports subtitle
      languages).
- [ ] **Confirm the normalizer handled both new titles.** The library file is
      still exactly the torrent's size (6.68 GiB) and its mtime is 11 min after
      the import, which is consistent with a remux that had nothing to drop (a
      release already carrying 1 audio + 0 subs is copied, not shrunk). That is
      a *guess* until `sudo bash check_normalize.sh` (now: newest file by
      default, with inode/link count) shows `audio 1 subs 0` **and** a
      `done:`/`remux:` line for each title in the log.
- [ ] **Let both titles finish, then prove the hardlink (2026-11-20 11:3xZ).**
      The stall diagnosis came back clean: `connection_status=connected`,
      ~1.3 MiB/s combined, 27 seeds, DHT 226 — the earlier `stalledDL` was swarm
      timing, not the stack, and the live `Session\Interface=tun0` pin is not
      hurting (this is the check that had to be made before trusting it).
      *The Breakfast Club* ~20 min, *Ferris Bueller's Day Off* ~2 h 20 min.
      **Both are in Radarr's queue again** (`downloading / downloading`), i.e. the
      credential repair let Radarr re-adopt them — so Radarr imports both by
      itself and `--import-downloads` is NOT needed (fix 75 makes it refuse while
      a download is tracked). After each import: the normalizer rewrites the file
      (new inode), then Jellyfin scan, then `library_status.sh <title>` = YES.
      Hardlink proof *before* the normalizer runs: same inode, `n=2`.
- [ ] **End-to-end request** + hardlink proof (`n=2`, same inode) (10d).
- [ ] **Family-facing** (10e): CA import, Jellyfin users, Jellyseerr user import
      + permissions (Request on / Auto-Approve off), Application URL
      `https://HOST_LAN_IP:8443`, Jellyfin server name, TV + Music libraries.
- [x] **§5 peer-health check** (`phase5_fix52_plan.md`): AirVPN test-open **green** on
      port 37686 (2026-11-26), qBt `Connected` (not `Firewalled`), DHT 300 nodes,
      listening port 37686, UPnP/NAT-PMP off, category path on disk. Established-peer
      proof remains passive (next real download). Closed.
- [x] **Add more torrent trackers (indexer coverage).** **Done 2026-12-04 (item 3; offline green, Knaben live).**
      `prowlarr_admin.sh` (root, plan by default) added **Knaben** (Prowlarr id 3,
      `https://knaben.org/`, enabled); ApplicationIndexerSync done; Radarr now sees
      3 indexers (The Pirate Bay, YTS, Knaben). Torrent9 tested green, not added
      (owner: `prowlarr_admin.sh --add torrent9 --apply`). Findings: Prowlarr 1.32.2
      has **no** Spanish definitions (MejorTorrent, DonTorrent, EliteTorrent,
      DivxTotal); arthouse trackers need **owner accounts** (RuTracker, CinemaZ,
      Secret Cinema, Cinematik, Karagarga, PTP); FlareSolverr **deferred** (P2).
      Gates: `tests/test_prowlarr_admin.py` 95 checks, 0 XFAIL. Manual 10a.2.
      Original scope note retained:
      Prowlarr currently feeds Radarr/Sonarr from only two public indexers:
      The Pirate Bay and YTS. A brand-new 2026 Spanish title
      (*LA BOLA NEGRA*, TMDb 1422041) returned **0 releases** from that pair,
      at the first interactive search. That is a snapshot, not a verdict: the same
       title appeared on YTS the next day and was grabbed automatically at
       2026-12-03T18:37Z (see fix 92 below). Coverage is still only The Pirate Bay
       and YTS, so a new title may still need another indexer.
      Add additional indexers in Prowlarr and confirm Radarr's interactive
      search (`/api/v3/release?movieId=<id>`) starts returning non-rejected
      candidates. Keep the VPN kill-switch and LAN isolation unchanged:
      indexers are reached from Prowlarr inside `media-vm`, never by exposing
      a new port.
- [x] **Daily 04:00 UTC re-search for missing movies, with a Telegram notice when one lands.**
      Today a movie that returns 0 releases (e.g. *LA BOLA NEGRA* 2026) is only
      retried by hand: the assistant expires it after 48 h and stops looking, so a
      title that appears on an indexer a week later is never picked up. Add a
      `systemd` timer pair (repo convention is `.timer` + `.service` installed by
      `phase5_apply.sh`, not `cron` — same shape as `media-normalize.timer`, with
      `Persistent=true` so a missed 04:00 runs after boot, and `flock` so runs
      cannot overlap) that at **04:00 UTC** asks Radarr to search everything still
      missing a file: `/api/v3/movie` filtered to `hasFile=false` and
      `monitored=true`, then prefer Radarr's single `MissingMoviesSearch` command
      over N per-movie `MoviesSearch` calls.
      The notification half already exists: fix 92B reconciles an `expired` request
      to `ready` — and sends "Lista para ver" — as soon as Radarr reports `hasFile`.
      So the timer only has to kick the search; the assistant turns the landing into
      the Telegram message. Decide how to handle movies added straight into Radarr
      (no `media_requests` row, so no chat to notify): skip them or report to the
      operator chat — do not silently invent a recipient.
      Constraints: one miss per title per day (never hammer indexers), log every
      attempt with the count searched/found, expose no new port, and add a diag or
      guardrail assertion that the timer is enabled, `Persistent=true`, and scheduled
      for `04:00`. Send the notice only when a file is actually downloaded — not when
      a release is merely queued.
      Evidence it is needed: the exact case already happened. *LA BOLA NEGRA* had 0
      releases on 2026-12-02 and was on YTS about 19 h later, on 2026-12-03, where
      Radarr found it with no human action.
      **Done 2026-12-04 — fix 93 (built; offline tests green; live apply/diag pending the owner).**
      `media-research` (stdlib Python, in `media-vm`) runs from `media-research.timer`
      at 04:00 UTC (`Persistent=true`, `flock`). It lists `/api/v3/movie`, keeps only
      `hasFile=false` and `monitored=true`, and issues ONE `MoviesSearch` with the exact
      sorted ids (D1: not `MissingMoviesSearch`). Radarr-only titles are logged only (D2):
      no Telegram notice and no bot token copied into the VM; the fix-92B reconciler still
      announces `media_requests` rows. The API key is read at runtime from Radarr's
      `config.xml`, never stored. State in `/var/lib/media-research/state.json` gives
      `landed`/`still` counts per run. Gates: `tests/test_media_research.py` (57 checks),
      guardrail G40 (22 mutations), `phase5_diag.sh` S11 timer checks.
- [x] **A supported deletion path, so removing a title cannot leave the stack lying to itself.**
      **Done 2026-12-04 — built (offline green; live apply/diag pending the owner).**
      `media_remove.sh` (root-only, plan by default) resolves exactly one Radarr movie
      (`--id` disambiguates) and prints a sha256 plan fingerprint. `--apply` needs a literal
      `yes` at /dev/tty, or `--yes` AND `--plan <fingerprint>`; a changed fingerprint refuses
      with zero writes. D6 default deletes the whole Radarr entry with files + import
      exclusion; `--file-only` deletes the file and unmonitors. Apply order: Radarr queue ->
      qBittorrent torrent with files -> Radarr delete -> Jellyfin item (`jellyfin_admin.sh
      --remove-item`) -> assistant row `removed` (terminal). D3: `/remove` in Telegram only
      relays the operator commands; no sudo in the assistant. Gates:
      `tests/test_media_remove.py` (111 checks), `tests/test_media_assistant.py` (107),
      guardrail G15 (22 mutations).
      Owner request 2026-12-03, after deleting *Ferris Bueller's Day Off* (Radarr
      id 2) and *The Breakfast Club* (id 3) by hand to free space: the files went
      away, Radarr logged `movieFileDeleted` and reported `hasFile=false` but left
      both `monitored=true`, Jellyfin kept stale entries until a scan, the assistant
      still had no idea, and the planned daily 04:00 search would have quietly
      re-downloaded both. The manual repair was a single
      `PUT /api/v3/movie/editor {"movieIds":[2,3],"monitored":false}` (202, then a
      read-back) — one API call plus a mental note, which is exactly the kind of
      state drift a script should own.
      Add `media_remove.sh "<title>"`, plan by default and `--apply` to write:
      resolve the Radarr/Sonarr id, print what will change (size on disk,
      monitored/hasFile, matching qBittorrent torrent, assistant `media_requests`
      row, Jellyfin item), then on apply — stop and delete the torrent with its
      files, delete the movie file through Radarr (`DELETE /api/v3/moviefile/<id>`)
      or the whole entry (`DELETE /api/v3/movie/<id>?deleteFiles=true&
      addImportExclusion=true`, so lists and a future search cannot re-add it),
      unmonitor when only the file goes, remove or hide the Jellyfin item, and mark
      the assistant row so a `ready` request is not re-announced and a reconciler
      cannot flip it back.
      Expose it to Hermes as one tool with an explicit confirmation step: a cheap
      model may *propose* a deletion by printing the plan, but the write happens
      only on an operator `--apply`/yes, and the script — never the model — resolves
      and prints the ids it matched.
      Pin the end state in the script's own offline suite rather than in diag: a
      file-only delete must leave `monitored=false`, a full delete must leave no
      movie entry plus an import exclusion, and a torrent must be gone. A diag rule
      "hasFile=false implies monitored=false" would be wrong — a legitimately wanted
      movie is exactly that state while it waits.
      Deletion must never be a bare `rm`: that is what produced this item.
- [x] **Store all media files in camelCase with no spaces (naming policy).**
      DONE 2026-12-04 (item 4): Radarr cannot strip spaces natively
      (`{Movie CleanTitle}` keeps them), so the owner chose a post-processing
      renamer, `media-rename`, instead of Radarr naming. Live migration of the
      5 films is done (no library path has a space; Radarr, Bazarr sidecars and
      Jellyfin updated; normalizer did not re-remux). Host `phase5_apply.sh` and
      `phase5_diag.sh` are pending the owner.
      Owner request 2026-12-02: library files and folders should use camelCase
      with no spaces instead of today's `Title Case (Year)` + ` Bluray-1080p`
      form (e.g. `Broken Flowers (2005)/Broken Flowers (2005) Bluray-1080p.mp4`).
      This is a policy change, not a rename: every component that constructs or
      parses a library path has to agree, or titles silently stop resolving.
      Surfaces that must change together:
      - Radarr `MovieFolderFormat` / `MovieFileFormat` (and the Sonarr equivalents);
      - the `media-normalize` unit pair, which writes the final path itself and
        would otherwise undo the convention on the next rewrite;
      - Bazarr's external Latin-American-Spanish sidecar naming (it follows the
        video filename);
      - every script that matches the current shape — `library_status.sh`,
        `phase5_diag.sh` S11 newest-file checks, and the normalizer's own verify
        and `skip(...)` reason strings;
      - Jellyfin's library paths, which need a full rescan after a move.
      Decide the exact scheme before touching files (e.g. how year, quality and
      release group are encoded without spaces — `brokenFlowers2005` vs
      `brokenFlowers.2005.1080p`), because it is not reversible once titles are
      renamed and re-imported. Add a `camelCase` assertion to the diag/guardrail
      in the same change so the old shape cannot creep back.

## P2 — FlareSolverr (deferred by choice, apply-tracked)

Added 2026-11-18. **Why:** EZTV (and most other Cloudflare-fronted Prowlarr
definitions) fail with `blocked by CloudFlare Protection`. YTS works without it,
so nothing is currently blocked — this is coverage, not a fix.

- [ ] Add a pinned `flaresolverr` service to `phase5_compose.yaml`.
- [ ] **No published port**: Prowlarr reaches it as `http://flaresolverr:8191`
      over the compose network. (If a debug port is ever published it must bind
      `VM_IP:8191`, gain a `ufw` row and the `DOCKER-USER` inbound
      guard, and be added to the guardrail's port list — more moving parts for
      no benefit.)
- [ ] Image pinned to an explicit release tag (never `:latest`), recorded in the
      compose header's image-pin line and added as a 10th entry in guardrail
      **G2** (mutation-test: drop the pin → must fail).
- [ ] Compose / apply / diag / guardrail edited **together**; every `.sh` passes
      `bash -n`; guardrail `VERIFY_FAILS=0`; new assertions mutation-tested.
- [ ] Re-run apply (does not need the `vpn` profile — FlareSolverr is clearnet).
- [ ] Prowlarr side: *Settings → Indexers → Indexer Proxies → + → FlareSolverr*
      (`http://flaresolverr:8191`), then tag the EZTV definition with that proxy
      and re-Test.
- [ ] Docs: manual 10a.2 (drop the "stack does not run FlareSolverr" note),
      `PROJECT_MEMORY.md` fix entry.
- [ ] Not a `docker run` side-car: it would be invisible to the next apply and
      fail the canonical-copy discipline.

## P2 — library policy: TV-compatible releases (added 2026-11-18)

**Why:** the first imported film (`Project Hail Mary (2026) Remux-1080p.mkv`,
43 GB) carries **1 video + 11 audio + 36 SubRip subtitle tracks + cover art**.
It plays in the browser (server-side software transcode, ~1.9× realtime). The
Tizen app also failed on it, but the *cause* of that failure turned out to be a
**client/server version mismatch** (fix 58), not the file: the sideloaded client
is `Jellyfin for Tizen 0.1.0 … with Jellyfin-12.z` while the server was pinned
to `10.10.6`. The policy below is still worth doing — it keeps the household on
files that direct-play and stops a 43 GB remux from pinning a CPU core per
stream — but it is no longer the blocker.

- [ ] **Preferred shape for household media:** 1080p **H.264 High** + **AC3 5.1**
      (or AAC 5.1), **one** audio track, **at most two** subtitle tracks
      (English + English SDH). MP4 or MKV. That combination direct-plays on
      Tizen/webOS/Android TV, so no HLS/fMP4 transcode is involved at all.
- [ ] **Reject** in Radarr's quality profile: `Remux`, `Bluray-2160p`, and
      anything tagged multi-audio/multi-sub (`MULTi`, `DUAL`, 10+ languages).
      Prefer `WEBDL-1080p` / `Bluray-1080p` with a sane size cap.
- [x] **Proof test before re-adding this title (ran 2026-11-18):** cut a 2-minute
      clip and remuxed to MP4 (`make_playback_test.sh`: `-map 0:0 -map 0:2 -c copy -map_metadata -1`,
      H.264 + English AC3 5.1, faststart). **Result:** visible on both Mac and TV;
      **plays on Mac, fails with the same playback error on the Tizen TV**. This
      proves the blocker was **not** the 43 GB remux — see the fix-58 root cause
      below (client built for jellyfin-web 12.z, server pinned to 10.10.6).
      (Keep the library policy anyway for sane storage and transcode load.)
- [ ] **Subtitles: the 43 GB remux costs ~10 min on first use.** With
      `EnableSubtitleExtraction=true` (Jellyfin default, and correct), the first
      request for *any* embedded track makes ffmpeg demux the **whole** file and
      write an `.srt` into `/config/data/subtitles/`; the TV blocks on that
      request. Confirmed on the TV 2026-11-18 (playback OK, ~10 min for subs).
      Once a track is cached the same track is instant — but the 12.4 upgrade +
      library scan cold-started the cache, and each *different* track costs
      another full pass. Two cheap mitigations: (a) keep two external
      `Movie (2026).en.srt` / `Movie (2026).en.sdh.srt` files next to the media
      (served as plain text, no demux pass, survives rescans); (b) slim the file
      so fewer tracks exist to extract. The library policy above is the durable
      fix. Do **not** set `EnableSubtitleExtraction=false` — that forces burn-in
      transcodes.
- [x] **Slimming is now automatic (fix 59).** A `media-normalize` timer +
      path unit in `media-vm` rewrites every title to one original-language
      audio track (never TrueHD/Atmos — re-encoded to AC3 5.1) and zero
      embedded subtitles. **For the existing film:** the gate is
      `1.05 × size + 256 MiB` (~42.4 GiB) and `/data` has ~43.2 GiB, so it fits
      (~0.8 GiB spare) and will run on the next sweep. The first sweep refused
      it under the old 1.1× gate (1 GiB short). Pause with
      `sudo systemctl stop media-normalize.timer` if you want to pick the time.
      **Result size: ~32 GB, not ~12 GB** — the video stream is copied.
- [x] **Install + apply fix 61 (2026-11-18), then let the film remux once —
      DONE 2026-11-18 22:59Z.** `apply`/`diag VERIFY_FAILS=0`, then a manual
      `systemctl start media-normalize.service` produced
      `done: … (audio:1 subs:0 video:1 dur:9391s->9391s)` in 3 m 53 s and a
      **32 GB** file (was 41 GB) with `audio 1 / subtitle 0 / video 1`.
      The bug it replaced: the first live sweep logged
      `fail(verify … dur=9654->9391): kept original` on a **correct** remux —
      `format=duration` is the container's longest stream, and this title
      carries a `02:40:54` German dub plus an mjpeg cover-art still next to the
      `02:36:31` film. The same code mapped `0:v:0`, which would have written
      the cover art as the "movie" and still passed the `1 video` check.
- [x] **fix 89 — normalizer packet-count/format duration fallback for MKVs with
      no per-stream duration.** *Natural Born Killers (1994)* logged
      `skip(no duration)` on **every** sweep: its HEVC stream reports
      `duration=N/A` / `nb_frames=N/A` (the container says 7315.875 s), and the
      fix-61 probe only knew the stream duration and the MKV `DURATION` tag.
      `probe_vdur` now falls back to **packet counting**
      (`nb_read_packets ÷ frame rate`, taken from the film by absolute index so
      a cover-art still cannot be counted instead) and only then to the
      container duration; the ±5 s verify gate is untouched. Offline suite
      `tests/test_norm_vdur.py`, guardrail **G39** + the **G24** re-pin.
- [x] **fix 89 verified live (2026-12-02)** — *Natural Born Killers (1994) Bluray-1080p Proper.mkv*
      (video stream `duration=N/A`, container `duration=7315.875`) was finally remuxed by the packet-count fallback:
      `remux: … (orig_lang=eng audio=eac3 copy=1 audio_tracks:2->1 subs:21->1 es; dropped=20 uncarryable=0)` and
      `done: … (audio:1 subs:1 video:1 dur:7315s->7315s)`. `phase5_diag.sh` S11 now PASSes on the newest file.
- [x] **fix 90 — S11 double-zero counter bug (2026-12-02).** `phase7_diag.sh` printed `[: 0\n0: integer expected`
      on the live run: `X="$(grep -c … || echo 0)"` — grep already prints `0` and exits 1, so the fallback appended a second `0`.
      Fixed with `| head -n1 || true`. The same defect class at 9 `curl -w '%{http_code}' … || echo 000` sites was a
      **latent false PASS** (`"000000" != "000"` reported an unreachable service as reachable); fixed too, with
      `C="${C:-000}"` on the mediabot reachability probe. Guardrail **G13** (`S11 counters are double-zero-safe`) prevents
      reintroduction; mutation-tested (both `[FAIL]` branches observed, restore verified byte-identical by sha256).
      **Still open:** the working-tree fix needs `sudo bash phase7_step1_install.sh` before the installed
      `/usr/local/sbin/phase7/phase7_diag.sh` carries it; until then the cosmetic S11 error may still print.
- [x] **Reclaim the hardlinked original (~41 GiB) — DONE 2026-11-19.**
      Removed the film's torrent **with data** (`c517e636…`): `/data` went from
      72 G used / 13 G free to **32 G used / 53 G free (38%)**, and the library
      remux was left untouched (`nlink=1`, `check_normalize.sh` still reports
      audio 1 / subtitle 0 / video 1).
- [x] **Decide the es-LA policy for the existing film — DECIDED 2026-11-19.**
      `…es-MX.hi.srt` (117 KB, Latin American, hearing-impaired) is accepted
      because the profile now carries HI fallback rows; `missing` went from
      `['ea']` to `[]` once the cutoff included them (see the policy item).
- [x] **Bazarr pin bumped 1.5.1 -> 1.5.6 (fix 60)** — OpenSubtitles.com rejects
      any Bazarr below 1.5.4 with HTTP 426, so the provider was throttled on
      every search. Apply V6 + diag S4 now assert the running image.
      **Verified live 2026-11-18:** last 426 at `22:29:44` (old container),
      `22:41:50 Using opensubtitlescom again`, status `Good`, `.srt` written.
- [x] **Subtitle policy — APPLIED 2026-11-19T17:56Z (order corrected by the
      owner): LatAm first, Castilian second, then the two HI fallbacks**
      (manual 10j). `sudo bash bazarr_policy.sh --apply` wrote the four rows
      below and the read-back verified order + HI flags + cutoff item id 4;
      movie `radarrId 1` now reports `missing: []` with
      `…es-MX.hi.srt` under `have`.
      1. `Spanish (Latino)` (`ea`) non-HI — **preferred**
      2. `Spanish` (`es`) non-HI — Castilian
      3. `Spanish (Latino)` (`ea`) HI — accepted
      4. `Spanish` (`es`) HI — accepted (**`es-MX.hi` counts as row 3**; it
      never satisfied a non-HI item, which is why `missing=['ea']` persisted
      with the file on disk)
      Cutoff on row 4 so any of the four satisfies. **Follow-up (tested
      2026-11-19, fix 66):** `sudo bash bazarr_status.sh --upgrade` ran the
      *Upgrade Previously Downloaded Subtitles* task and it **did** search this
      film (job #33 completed, progress `Project Hail Mary`) — and left the
      file alone, because the task is **HI-preserving** (it searches with the
      subtitle's own hi flag, forced to `force HI` by the new HI rows) and needs
      `score + 2`. It cannot convert HI → non-HI. Only a *fresh* search
      (backup + delete `.srt` + `scan-disk` + `search-missing`) can try, with a
      real risk of ending at `missing` if no non-HI exists. HI is an accepted
      row, so the applied profile + this file is a valid end state.
- [x] **Configure Bazarr: languages enabled, Radarr wired** (manual 10i):
      `Spanish (Latino)` + `Spanish` enabled, profile `id=1`, providers
      `opensubtitlescom` + `subf2m` both `Good`, embedded subs stripped by the
      normalizer so every new title is a fresh fetch.
- [x] **Radarr Custom Formats (fix 87, scripted 2026-11-21)** —
      `radarr_admin.sh --custom-formats` / `--quality-profile` (plan first,
      `--apply` to write, backup + read-back). Six **release-title** regexes:
      `-10000` for TrueHD/Atmos, DTS-HD/DTS-X, Remux, MULTi/DUAL; `+50` H.264,
      `+25` AC3. A MediaInfo condition would be **unknown at grab time** and
      could never block the download, which is the whole point.
      **Live facts (2026-11-21, Radarr 5.20.2.9777):** six stock profiles
      (`Any`, `SD`, `HD-720p`, `HD-1080p`, `Ultra-HD`, `HD - 720p/1080p`), 0
      custom formats, and the remux tier is spelled **`Remux-1080p`**. The
      script now reads the target profile from `/api/v3/movie` instead of
      guessing, and resolves the remux slot in either spelling (fix 87b).
      **Still to run:** `sudo bash radarr_admin.sh --status` to see which
      profile the three films are on, then `--custom-formats --apply` and
      `--quality-profile --apply` (add `--profile <id>` only if the films are
      split). Keep the remux tier allowed — owner ruling 2026-11-21: the
      Breakfast Club picture was good, and `upgradeAllowed=False` everywhere.

      **Applied 2026-11-21 10:29Z:** 6 formats created, `HD-1080p` (id=4)
      restricted to `WEBDL-1080p, Bluray-1080p, Remux-1080p`, cutoff 7;
      read-backs OK. Backup of record
      `/var/backups/phase5/radarr-qualityprofile-4-20261121T102928Z.json`
      (fix 87c: the second apply reused that name, so it holds the post-CF
      profile — a revert is `--restore` **plus** deleting the six formats).
      **Rule-3 chain done 2026-11-21 10:44Z:** `phase5_step1_install.sh`
      (canonical copies match), `phase5_apply.sh` → `VERIFY_FAILS=0`,
      `phase5_diag.sh` → `VERIFY_FAILS=0` (qBittorrent's restart is the VPN
      profile being re-created, not a fault).
      **Deferred on purpose (owner, 2026-11-21):** proving that a *new* search
      rejects a remux is not worth a forced search now. The scores are verified
      by the script's read-back, which is the failure mode that is silent; when
      the next film is added, read the queue/history and expect the
      `NO Remux` / `NO TrueHD / Atmos` rows to appear as rejected. No action
      needed until then — a forced search would only re-prove what the
      read-back already shows.
- [x] **Diag false alarms (fix 88, 2026-11-21)** — S11 counted every `fail(`
      line ever written, so the two pre-fix-61 verify retries for *Project Hail
      Mary* (`dur=9654->9391`, later `done` at 22:59) warned forever; the journal
      scan counted boot-time bind failures that a later `Started` superseded
      (2026-11-19: `network-online` at 02:14:00.4, DHCP address at ~02:14:26 →
      discovery 5 exits, Caddy 8 bind attempts, both then healthy).
      S11 now pairs a failure with a **later** success for the same path and
      reports only unpaired ones; the journal scan reads only the unit's
      **current run**; the documented Caddy local-CA line is ignored by exact
      message; discovery + Caddy get `StartLimitIntervalSec=0` so a slow DHCP
      lease cannot leave them dead until reboot.
      Offline: `tests/test_norm_log.py` (24 checks), guardrail **G38**,
      mutations **9/9**. **Rule-3 chain done 2026-11-21 12:59Z:** install
      copies match, apply `VERIFY_FAILS=0`, diag `VERIFY_FAILS=0`; live
      `StartLimitIntervalUSec=0` on both units, and S11 now reports the two
      historical rows as `(2 resolved — fix 61 retries)` instead of a note.
- [ ] **Client side — ROOT CAUSE FOUND (fix 58, 2026-11-18):** the sideloaded
      build reports `Jellyfin for Tizen 0.1.0 compiled 2026/11/06 @ 00h56 with
      Jellyfin-12.z` (jellyfin-web 12.z) while the stack was pinned to server
      `10.10.6`. The library renders (API works) and **every** play request dies
      before `PlaybackInfo`. Upstream moved `10.11.x → 12.0 → 12.4`, and
      `jeppevinkel/jellyfin-tizen-builds` no longer ships `10.10.z`; the stack is
      now pinned to `jellyfin/jellyfin:12.4` with a stepped, backed-up DB
      migration in `phase5_apply.sh`. **Remaining check:** after the apply,
      confirm playback on the TV (and a full library scan, manual 10h). If it
      still fails, capture the wire with `diagnose_tv_playback.sh` before
      changing anything else — do **not** re-pin the server backwards.

## P4 — request workflow (Jellyseerr/Seerr)

- [ ] **Partial series requests for South Park (and ongoing shows).** User wants only
      the latest season now, then individual episodes as they air — not the whole
      series. Seerr/Jellyseerr supports this:
      - `Settings → General → Allow Partial Series Requests` must be ON (default).
      - In the request dialog, tick only the desired season(s)/episode(s) before
        submitting; Seerr tells Sonarr to monitor only those.
      - Admin-only "first season only" restriction is available if that policy is
        wanted; JellyBridge plugin adds "Request Only First Season"; Shortlist can
        cap seasons. Manual selection is the simplest and matches the request.
      - Note: Sonarr must be wired up first (P3 item) for any of this to grab.


- [ ] **Deployment topologies — a non-VM install is allowed (owner, 2026-11-20).**
      `media-vm` must stop being mandatory: a single host running the same
      Compose stack is acceptable **provided torrent traffic still cannot leave
      without the tunnel**. The VM is defence-in-depth (boundary, snapshots,
      deploy key); the security property is the netns + gluetun firewall.
      Acceptance for a flat install:
      - qBittorrent in gluetun's namespace — no `network_mode: host`, no second
        interface, no re-added default route;
      - gluetun firewall **on** (the kill switch); `FIREWALL_OUTBOUND_SUBNETS`
        names only LANs that truly need direct access;
      - kill-switch proof: with the tunnel down, `docker exec qbittorrent curl
        -s ifconfig.me` fails and the client still reports `tun0`;
      - host firewall backstop replaces the VM's ufw rules: `DOCKER-USER`
        egress guard for 6881–6889 + inbound source guard, admin UIs bound to
        loopback/private address and **never** `0.0.0.0`;
      - `phase5_diag.sh` S6 re-expressed as "admin ports are not on the LAN
        interface" (the `VM_IP` literals become placeholders);
      - no guest→RFC1918 pivot guard on a flat host, so container→LAN is denied
        by the host firewall except for the services that need it;
      - same `PUID/PGID`, one ext4 filesystem, normalizer units run on the host.
      Do not relax the kill switch, port bindings or guards to make it pass.
- [ ] **Sonarr** — skipped by choice; blocked on the Jellyseerr `fetch failed`
      (URL field, not the key — see manual 10f introspection snippet). Then:
      root folder `/data/media/tv`, download client `gluetun:8080` category
      `sonarr`, Prowlarr app entry, qBt category `/data/torrents/tv`.
- [ ] **Lidarr** — music, owner-only; nothing in the request flow uses it.
- [ ] **Jellyfin Connect hook** from Radarr (`jellyfin:8096`) — instant library
      update on import instead of the scheduled scan.
- [ ] Extra indexers for coverage (1337x is a dead domain — `1337x.to` NXDOMAIN;
      don't chase mirrors).

## Phase 7 — DONE (2026-11-30)

- [x] **P7-1 — offline E2E suite** (`tests/test_phase7_e2e.py`, run by `phase7_guardrail_test.sh` G3).
- [x] **P7-2 — read-only diagnostics** (`phase7_diag.sh` S1–S11; S10 split-host audit, S11 live-secret leak check).
- [x] **P7-3 — operator artifacts**: `vpn.env.example`, `media-assistant.env.example`,
      `litellm-hermes.env.example` (placeholders only), `OPERATIONS.md` (day-2 runbook, §1–§8).
- [x] **Guardrail** `phase7_guardrail_test.sh` G0–G12 (G8 template key counts, G9 runbook sections, G12 public-repo secret scan).
- [x] **P7-5 — reconciled media-assistant key count** (19 auto-harvested +
      2 operator-supplied Telegram + 2 optional best-effort = 21 active keys);
      `phase7_diag.sh` S8, `media-assistant.env.example`, `OPERATIONS.md` §3.8/§8
      and `PROJECT_MEMORY.md` updated (see OPERATIONS.md §3.8).
- [x] **Live Phase 7 run GREEN — DONE 2026-12-02 (HOSTNAME, 07:19Z).** `sudo bash /usr/local/sbin/phase7/phase7_apply.sh` → `VERIFY_FAILS=0` (V1–V10 PASS, 16/16 offline suites green); `sudo bash /usr/local/sbin/phase7/phase7_diag.sh` → `VERIFY_FAILS=0` (S1–S11 PASS).
- [x] **Investigate why the two movies requested through Telegram have not downloaded — DONE 2026-12-02 (HOSTNAME).**
      Requests in `/var/lib/media-assistant/requests.db`, both `movie`, both stuck in `requested` with `release_name` NULL:
      - id 1 — `a poet` → **A Poet (2025)**, `radarr_id=5`, TMDb 1465563 (last update = the 6 h `timeout_6h_sent` notice, not progress).
      - id 2 — `La bola negra` → **LA BOLA NEGRA (2026)**, `radarr_id=6`, TMDb 1422041 (same 6 h notice).
      Radarr had metadata but no file, nothing queued, and empty history for both; qBittorrent held no matching torrent. The download client is healthy (`testall` `isValid=True`, `http://gluetun:8080` → 200 from the radarr container). Control: *Broken Flowers (2005)*, requested as a new request, downloaded normally, so the media-assistant → Radarr → qBittorrent → import chain works.
      - **A Poet — failing stage: Radarr release rejection.** Interactive search returns 12 releases, all rejected with `English is wanted, but found Spanish`. Every quality profile (ids 1–6, including `HD-1080p`) has `language` pinned to English (id 1), so every non-English film is undownloadable through this stack. Movie metadata is correct (`originalLanguage` Spanish id 3), so the fault is the profile, not the add payload or the indexers. See fix 91.
      - **LA BOLA NEGRA — failing stage: no releases.** Interactive search returns 0 releases from The Pirate Bay and YTS. No profile change can fix that; see *Add more torrent trackers*.
      Do not open LAN ports or loosen the VPN kill-switch to force a download.
- [x] **fix 91 — set Radarr quality-profile language to `Original` (-2) so non-English films can download.** Implemented and verified offline 2026-12-02.
      All six profiles were pinned to English, which rejected 12/12 releases
      for *A Poet* with `English is wanted, but found Spanish`. Root cause: Radarr
      compares the release title language with the profile `language`; `Original`
      (-2) makes it judge each release against the movie's own `originalLanguage`.
      - Implemented: `radarr_admin.sh --language <any|original|name>` (plan by
        default; `--apply` = 0600 backup per profile to
        `/var/backups/phase5/radarr-qualityprofile-<id>-<stamp>.json`, PUT, then a
        read-back of every target profile, mismatch exits 3; a second `--apply`
        writes nothing). Targets all profiles unless `--profile <id|name>`; placed
        before `pick()` so a split library can still be fixed.
      - Guardrail: `phase7_diag.sh` S6 language-policy audit (fails on any profile
        not `Original`, and on `Any`, which lets a dub win); `phase7_guardrail_test.sh`
        G14, mutation-tested. New offline suite `tests/test_radarr_lang.py` (17th).
      - Live-verified 2026-12-02 (HOSTNAME): `radarr_admin.sh --language original --apply`
        wrote six 0600 backups (`/var/backups/phase5/radarr-qualityprofile-{1..6}-20261202T211138Z.json`)
        and read back `verify: OK — 6 profile(s) on Original`; a second `--apply` printed
        `already in the planned state`. After the Phase 7 re-install, `phase7_diag.sh` S6
        PASSes on all six profiles. Re-search of Radarr movie ids 5 and 6 returned HTTP 201.
        ***A Poet (2025)* then ran end to end**: grabbed 21:17Z (`Un poeta (2025) 1080p BRRip 5.1 x264 -YTS`,
        indexer YTS via Prowlarr), imported 21:42Z (2.28 GiB), normalizer `ok(already normalized)`
        at 21:52Z (1 audio, 0 subs, hardlink to `/data/torrents` intact), and Jellyfin indexed it
        automatically (trickplay 22:01). The 12/12 `English is wanted, but found Spanish` rejections are gone.
        `LA BOLA NEGRA` still returns 0 releases — that is indexer coverage, tracked by the
        "Add more torrent trackers" item.
- [x] **fix 92 — the request trace misread a foreign-title download, and an `expired` request never recovered when Radarr got the file later (2026-12-02).**
      Found by the *A Poet* run (fix 91). Implemented and verified offline 2026-12-02; live-verified 2026-12-03 (see the live notes after the gates line).
      - **A. `library_status.sh`** (diagnostic tracer; no installed copy under `/usr/local/sbin/`, so no install step).
        It matched the qBittorrent torrent by display title, so `A Poet` never matched the release `Un Poeta`
        and a downloading film reported `no torrent matching`. It now matches in priority order: the queue row's
        `downloadId` (qBittorrent infohash, prefix and case tolerant), then the queue row's release name, then the
        old title substring. `matched by :` prints which one hit. Verdict: `errored = errorMessage or
        downloadClientUnavailable`, `alive = downloading|queued|paused`, `stuck = errored or (no torrent and not alive)`,
        so a live queue row is never `STUCK`; a live row with no torrent prints `NOT YET` plus a hint.
        `tests/test_library_status.py`: 7 new scenarios, 25 new assertions, all existing scenarios unchanged;
        9 deliberate mutations, all detected.
      - **B. `media_assistant.py`** (state machine). `db_active()` only polled `state NOT IN ('ready','expired')`, so a
        film recovered by a manual re-search never re-entered the lifecycle. `reconcile_expired_movies()` runs once
        per sweep after the active pass, in its own `try/except`: for each `expired` movie row with a `radarr_id` it
        reads `GET /api/v3/movie/<id>`; when `hasFile` is true it fills `title`, `year`, `media_path`, `import_at` and
        sets `state="ready"`, and the existing `mark_ready()` announces it exactly once (`announced_ready` guard
        unchanged). Rows without a file, without `radarr_id`, or of a non-movie type are never touched; a Radarr error
        only logs a warning. `tests/test_media_assistant.py`: 4 new scenarios (announce once, second pass silent,
        `hasFile=False` stays expired, `radarr_id NULL` never queried).
      - Gates: suite 92 tests green; `bash -n` clean on every `.sh`; `phase5_guardrail_test.sh` and
        `phase7_guardrail_test.sh` `VERIFY_FAILS=0`; all `tests/test_*.py` suites green.
      - **Live verification 2026-12-03** (`phase6_step1_install.sh` + `phase6_apply.sh`, `VERIFY_FAILS=0`).
        The first sweep logged `reconciled expired request 1 (a poet) — Radarr hasFile` and
        `reconciled expired request 2 (La bola negra) — Radarr hasFile` at 2026-12-03T20:18:23. Both rows
        went to `state='ready'`, `announced_ready=1`, with real `media_path`. No `Telegram sendMessage failed`
        warning was logged, so both "Lista para ver" notices were delivered.
      - **LA BOLA NEGRA downloaded by itself** (UTC, 2026-12-03): `grabbed 18:37:22Z`
        (`La bola negra (2026) 1080p WEBRip 5.1 x264 -YTS`, indexer YTS via Prowlarr);
        `downloadFolderImported 18:55:00Z` → `/data/media/movies/LA BOLA NEGRA (2026)/LA BOLA NEGRA (2026) WEBRip-1080p.mp4`
        (2.94 GiB); Bazarr sidecar `...es.hi.srt` (Castilian HI; no LatAm non-HI subtitle was available);
        normalizer `ok(already normalized)` at 19:05:15Z; Jellyfin trickplay at 19:19. Radarr's own automatic
        search found it, not us: interactive search had returned 0 about 19 h earlier.
      - **`import_at` follow-up.** `reconcile_expired_movies()` read `import_at` from `movieFile.dateCreated`,
        which this Radarr does not populate, so both reconciled rows got the reconcile instant. The chain is now:
        existing `import_at` → `movieFile.dateCreated` → `movieFile.dateAdded` → now. This matters because
        `import_at` drives the ready gate's 15-minute grace window (`READY_GRACE_SECONDS`). `tests/test_media_assistant.py`
        gained 4 tests (`dateAdded` used verbatim; `dateCreated` preferred when both exist; neither field reconciles
        with a current timestamp; existing `import_at` preserved).

## Phase 6 — IMPLEMENTED & LIVE (2026-11-30)

Spec of record for the Hermes request notifications, now implemented and live.

Recorded 2026-11-18 at the owner's request. Scope: when a movie is **requested**,
the assistant must report three milestones — **found on qBittorrent**,
**download actually started** (not merely "torrent added"), and **ready** — to the
chat that made the request. Written now so the Phase 6 design does not depend on
a chat scrollback.

**State machine (one row per request, persisted in SQLite):**

```
requested ──found──▶ downloading ──imported──▶ preparing ──normalized──▶ ready
                 └─(no progress 10 min)─▶ stalled ──resumed──▶ downloading
```

| State | Detect with | Message |
| --- | --- | --- |
| `requested` | the request itself | "Buscando *<title> (<year>)*…" |
| `found` | Radarr `GET /api/v3/queue` (or history `grabbed`) gains the movie, **or** qBt `/api/v2/torrents/info` shows a hash whose name matches | "Encontrada en qBittorrent: *<release name>*" |
| `downloading` | **must be proven, not assumed:** sample qBt `progress` (or `downloaded`) at t0, +45 s, +90 s; require `Δ > 0` across two consecutive samples **and** `dlspeed > 0` | "Descarga iniciada — <pct>% (<size>)" |
| `stalled` | 10 min with `Δ == 0` or `dlspeed == 0` after the torrent exists | once only: "Descarga detenida/sin seeds — reintentando" |
| `preparing` | Radarr history `downloadFolderImported` (file present in `/data/media/movies`), but `media-normalize` has not logged `done:` for that path yet | "Descargada — optimizando para la TV" |
| `ready` | `media-normalize` log has `done: <path>` **or** 15 min elapsed since import (then say "lista (aún optimizando)") **plus** Bazarr status for es-LA | "Lista para ver: *<title>* — subtítulos es-LA: sí/pendiente" |

**Rules that matter more than the text:**

1. **Never send `downloading` on "torrent added" alone** — that is the stall case
   the owner explicitly flagged. Two advancing samples is the gate.
2. **Exactly one message per (request, state).** Persist `last_notified_state`;
   a restart must not replay notifications. No percentage spam.
3. **"Ready" means playable on the TV** — i.e. after normalization, not merely
   after import, otherwise the first play hits a 10-minute remux.
4. **Deliver to the requesting chat**, not the admin, unless the request came
   from the owner. One message per state per chat.
5. **Timeouts**: no `found` in 6 h → "sin resultados aún"; no `ready` in 48 h →
   one summary, then stop (no daily nagging).
6. **Subtitle status is part of "ready"** — Bazarr es-LA presence is the
   household's actual requirement.

**APIs/keys already available** (harvested into `/opt/media-assistant/.env` by
apply): `RADARR_URL` / `RADARR_API_KEY`, `BAZARR_URL` / `BAZARR_API_KEY`,
`QBITTORRENT_URL`. **Missing:** qBt WebUI credentials/API key for
`/api/v2/torrents/info` — add a `QBITTORRENT_USER`/`QBITTORRENT_PASS` pair (or a
qBt API key) to that same harvest when Phase 6 starts. Never echo values.

## Open — media stack (fixes 103–107, 2026-12-15)

- [x] **fix 103 — empty `VM_IP` inside the media-rename heredoc (2026-12-15).** The quoted heredoc that runs in `media-vm` used the host-only `${VM_IP}`, so `/etc/media-research.env` was written as `RADARR_URL=http://:7878`. **Fix:** the embedded script reads `VM_IP` from `/opt/media-stack/.env`, fails closed if it cannot determine it, and validates both consumers. **Evidence:** guardrail **G40** (7 mutations verified); live apply and diag both `VERIFY_FAILS=0`.
- [x] **fix 104 — media-rename reconciles Radarr before renaming on disk (2026-12-15).** Incident: *Paper Tiger* (Radarr id 13) had a stale file record, so the rename was rolled back and `hasFile` stayed `false` until an operator rescanned. **Fix:** in `--apply` mode the renamer checks `radarr_file_ok(m)` and, if it fails, runs `RescanMovie`, polls up to 120 s and re-reads the movie. A record that is still inconsistent is skipped with `reason=radarr-no-file radarr=rescan` and the disk is not touched. **Evidence:** `tests/test_media_rename.py` 134 checks; guardrail **G41** (6 mutations verified).
- [x] **fix 105 — Jellyfin upgrade block: tag-based version check, SIGPIPE readiness check, no free-space preflight (2026-12-15).** Found when `/data` ran out of space (396 MiB free) and Jellyfin 12.4 restart-looped (exit 139) on `insufficient free space ... Required: 2GiB`. **Fix:** (1) compare the running image reference with the digest pin in `/opt/media-stack/docker-compose.yml` (tag comparison kept as fallback), so a healthy Jellyfin is no longer stopped for 300 s on every apply; (2) `grep -E ... >/dev/null` replaces `docker logs | grep -q`, which failed under `pipefail` with SIGPIPE (141); (3) require 2 GiB plus the backup space before the tarball and before `docker stop jellyfin`. **Evidence:** guardrail **G44** (9 mutations verified); YAML and no-PyYAML runs `VERIFY_FAILS=0`.
  - [ ] **Live verification pending — re-run the Rule 3 cycle for fix 105:** `sudo bash phase5_step1_install.sh`, `sudo bash /usr/local/sbin/phase5/phase5_apply.sh`, `sudo bash /usr/local/sbin/phase5/phase5_diag.sh`. Done when apply and diag both report `VERIFY_FAILS=0` and apply does not stop a healthy Jellyfin.
- [x] **fix 106 — media-normalize defers files shared with a seeding torrent (2026-12-15).** Hardlink doubling: the atomic rewrite gave the library path a new inode, so a seeding title cost its size twice (36G of seeds duplicated 48G of media; `/data` hit 100 %). **Owner decision: DEFER, never delete a seed automatically.** A file with `nlink > 1` that still has a counterpart under `/data/torrents` is logged `skip(seeding)` and retried every sweep; it normalizes once the torrent is removed. **Evidence:** `tests/test_norm_seed.py` 19 checks; guardrail **G45** (8 assertions, 10 mutations verified); `VERIFY_FAILS=0` with and without PyYAML.
- [x] **fix 107 — caddy backtick in an unquoted heredoc (2026-12-15).** A backtick comment in the unquoted `<<CADDYUNITEOF` heredoc made every apply print `caddy.service: command not found`. Cosmetic only. **Fix:** single quotes in the comment; a guardrail scans every unquoted heredoc body in `phase5_apply.sh` for an unescaped backtick.
- [ ] **Keep until verified (opened 2026-12-15).** Keep the Jellyfin backup tarballs (`/data/config/jellyfin-backup-*.tar.gz`) until a title plays on the TV. A full library scan is still required after the 12.x upgrade (manual Step 10h).

## Open — assistant / notifications

- [x] **`media_remove.sh` Radarr import-exclusion endpoint fix — done offline (FIX 102, 2026-12-14).**
      - **Defect:** the plan read and the post-delete read-back used `/api/v3/importlist/exclusion`, which returns HTTP 404 on the live Radarr. **Fix:** one `EXCLUSION_PATH = "/api/v3/importlistexclusion"` constant, used for both reads. The DELETE (`/api/v3/movie/<id>?deleteFiles=true&addImportExclusion=true`) was already correct and is unchanged. The failed run wrote nothing; the 404 came from the read.
      - **Evidence (offline):** `tests/test_media_remove.py` mocks the real path, 404s the legacy path and asserts it is never called, and covers a forced 404 with zero writes. **122 checks green.**
      - **Still owed:** a live plan-only run of `sudo bash media_remove.sh "<title>"` (no `--apply`) on the host, owner-run. Not run in this session.
- [ ] **Owner deploy pending — FIX 102 (media_remove endpoint fix + second Telegram bot).** Opened 2026-12-14. Nothing below was run live.
      - **Not run:** `sudo bash phase6_step1_install.sh`, `sudo bash /usr/local/sbin/phase6/phase6_apply.sh` (V11), `sudo bash /usr/local/sbin/phase6/phase6_diag.sh` (S11, `getMe` per bot), a `media-assistant.service` restart, and `sudo bash /usr/local/sbin/phase7/phase7_apply.sh`. `sudo` needs interactive auth in this session.
      - **Offline evidence:** `tests/test_media_assistant.py` 151 tests green; `phase6_guardrail_test.sh` G4 extended and G14 added, 7/7 mutations caught; `tests/test_media_remove.py` 122 checks green.
      - **Operator steps for the second bot:** QUICKSTART.md, Phase 6, "Adding a second bot". The service stays gated on the primary pair.
      - **Done when:** the owner runs the steps above, and apply and diag both report `VERIFY_FAILS=0`.
- [x] **Telegram second bot — implemented offline (FIX 102, 2026-12-14).** Bot registry from `TELEGRAM_BOT_TOKEN`/`TELEGRAM_ALLOWED_IDS` (primary, `owner`) plus indexed extras `TELEGRAM_BOT_TOKEN_<N>`/`TELEGRAM_ALLOWED_IDS_<N>`/`TELEGRAM_BOT_LABEL_<N>`. Per-bot poller, offset, allowlist and sending token; `media_requests.bot_key` (forward-only). Live deployment is the open item above.
- [x] **Delay the Telegram ready notice until subtitle processing finishes** — added 2026-12-09, owner-requested. **Implemented as FIX 101 (2026-12-11).**
      - **Behaviour:** `bazarr_subtitles_finished(req)` is a `missing_subtitles`-based helper. It is True when Bazarr's `missing_subtitles` is empty or absent, or when Bazarr has no record or the call fails. It is False only for a non-empty `missing_subtitles` list. It deliberately does not gate on the es-LA present list (*La bola negra*: Bazarr can list es-LA as present for a file it did not write).
      - **Grace:** `SUBTITLE_GRACE_SECONDS` = 3600 s by default, env-overridable, measured from `import_at`. Once the grace has elapsed the notice is sent even if subtitles are still pending.
      - **Deferral:** while subtitles are pending and the grace is not spent, `mark_ready()` writes `subtitle_status` and `state="preparing"` and returns without announcing or setting `announced_ready`. The row stays in `db_active()` and is re-checked each sweep, so it is announced exactly once when Bazarr finishes or the grace expires.
      - `reconcile_expired_movies()` no longer forces `state="ready"` before `mark_ready`.
      - **Tests:** 8 new cases in `tests/test_media_assistant.py` (139 total, all pass): deferral, exactly-once after subs clear, grace expiry, no-record-no-delay, Bazarr-500-no-delay, TV deferral, reconcile defer then announce once, and the helper semantics.
      - **Owner-run deploy:** `media_assistant.py` changed, so re-run `sudo bash phase6_step1_install.sh`, restart `media-assistant.service`, and re-run `sudo bash /usr/local/sbin/phase7/phase7_apply.sh` (V1 checks the canonical copy).
- [ ] **Unreleased / future-dated title (e.g. *Consumidor Final*, theatrical 2027) — make the request addable once TMDB lists it. Do NOT change the automation now.** — added 2026-12-10, corrected 2026-12-10 (live evidence). **Decision recorded; no code change.**
      - **Status (verified 2026-12-10):** the request was accepted and stored (`media_requests` id=10, movie, `consumidor final`, year 2027, `state=requested`, `radarr_id=NULL`). The Radarr add never happened: journal `WARN Radarr lookup for 'consumidor final' -> 200 (no result)`, i.e. TMDB has no record of the title yet. Nothing is monitored. The stored row is not retried by `media-research`, which only searches movies already in Radarr. When TMDB lists the title, the request must be re-made.
      - **What would then apply:** once the title is in Radarr with `monitored=true`, the daily `media-research.timer` `MoviesSearch` (`phase5_apply.sh:2038-2051`) and Radarr's own RSS/Refresh tasks grab it. No expiry; nothing auto-unmonitors.
      - **[x] Defect — duplicate add (FIX 98, 2026-12-10):** `radarr_add()` read the library (`GET /api/v3/movie`) after a successful lookup and reuses the existing `radarrId` when the `tmdbId` matches — nothing is POSTed, the existing id becomes the row's `radarr_id`, and the journal logs `Radarr already has %r (radarrId=%s) — not re-adding`. The `monitored` flag of an existing movie is **never** changed (a deliberately un-monitored film is reported as "in the library but not watched" and left alone). The return contract is now `(radarr_id, status)` with `status ∈ {added, existing, existing_unmonitored, notfound, failed}`, and a non-2xx POST logs Radarr's rejection body tail (≤300 chars, one line, no headers, no key). *Was:* `radarr_add()` POSTed without checking `/api/v3/movie` for an existing `tmdbId` and dropped Radarr's error body, so a re-request of a title already in the library failed silently (evidence: `un novio para mi mujer` returned 400 on row 9, while row 6 / `radarr_id=9` already holds it) and expired without explanation.
      - **[x] Improvement — no-result reply (FIX 98, 2026-12-10):** a lookup with no result now answers «No encontré «X» en TMDB todavía. Vuelve a pedirla cuando esté publicada.» and the row becomes the terminal state `notfound` (kept, so the operator can see what was asked for). `notfound` is excluded from `db_active()`, the 6 h "sin resultados" nudge, the 48 h expiry sweep and the expired-movie reconciler.
      - **[x] Automatic re-lookup — weekly cadence (FIX 99, 2026-12-10):** the daemon now retries every `notfound` **movie** row once a week through the same lookup+add path an interactive request uses (`sweep_notfound()`; schedule persisted in `app_meta.last_notfound_sweep`, `NOTFOUND_SWEEP_DAYS` default 7, operator CLI `--sweep-notfound [--force]`). On a hit the row flips back to `requested` and the original chat is told; on a miss it stays `notfound` and nothing is sent (no weekly spam). `tv`/`music` rows are skipped and logged until a TV/music re-lookup path exists. So when TMDB publishes *Consumidor Final* the stored row is retried automatically; the owner-run re-request is no longer required (though it still works).
      - **Owner check:** after re-requesting once TMDB shows the title, run `sudo bash library_status.sh "consumidor final"` and confirm the movie is in Radarr with `monitored=true`.
      - Decision: three follow-ups recorded (TMDB retry, idempotent add, explicit not-found reply) — the last two were **done** in FIX 98 (2026-12-10); the TMDB retry is now **automated weekly** in FIX 99 (2026-12-10), so no manual re-request is needed.
- [ ] **Un novio para mi mujer (Radarr id 9) — stuck grab, investigated 2026-12-14.**
      - **Evidence:** `library_status.sh` verdict STUCK (metadata, no file, empty queue, no torrent). Interactive search returned only **2 releases, both WEBRip-480p**, rejected with `WEBRip-480p is not wanted in profile`: quality profile 4 (`HD-1080p`) allowed only the WEB 1080p group, Bluray-1080p and Remux-1080p. Download client test passed; qBittorrent login OK. The claimed "stuck grab" was therefore never a grab at all — nothing was ever handed to a client.
      - **Action (owner-approved option A, 2026-12-14):** the WEB 480p group was allowed in profile 4 **in addition to** everything already allowed (480p is last in quality order, so it is only a fallback). Backup: `/var/backups/radarr/qualityprofile-4-20261214T103101.json`. MoviesSearch then grabbed `Un.novio.para.mi.mujer.2022.WEBRip.x264-YG` at 09:31Z.
      - **Current state:** the torrent is `forcedDL` at ~99.9% with ~1 MB missing; trackers report 3 seeds but none connect, and `qbt_admin.sh --status` says `connection status: connected` (so the swarm is dead, not the VPN). A recheck found the missing pieces, and force-start keeps retrying.
      - **If it completes:** Radarr imports it, then the assistant reconciles the two `expired` rows (ids 6 and 9) to `ready` and sends one *Lista para ver* notice (subtitle gate may delay it). **If it never completes:** blocklist the queue row and accept that the title has no healthy source, or find another release.
      - **Upgrade hunting enabled (2026-12-14):** profile 4 now has `upgradeAllowed=true` (backup: `/var/backups/radarr/qualityprofile-4-20261214T174450.json`), cutoff `Bluray-1080p` (id 7). A 480p file is below cutoff, so Radarr searches for a 1080p upgrade on its own and stops at Bluray-1080p. Side effect: every profile-4 movie below cutoff is now upgrade-searched (existing 1080p/Remux files are at/above cutoff and untouched).
      - **Check on 2026-12-16 (2 days):** if the torrent is still ~99.9%, blocklist it and decide whether to accept the title as unavailable; if it completed, confirm the Radarr import and the assistant's single *Lista para ver* notice.
      - **Status 2026-12-14 (end of session): OPEN.** Live triage still needs root (`sudo` needs interactive auth in this session), so the torrent state and the 2026-12-16 check have not been re-read here. Nothing in this item has been re-verified since the 09:31Z grab.

## Phase 8 — DONE (2026-12-10, released as `v1.0.0`)

Plan of record: `/home/USERNAME/.opencode/plan/2026-12-04-phase8-plan.md`.

- [x] **Release `v1.0.0` — 2026-12-10.** Live gates green on the production host:
      `phase5_diag.sh`, `phase7_apply.sh` and `phase7_diag.sh` (incl. no live secret
      in tracked files or history), and `phase8_diag.sh` → `VERIFY_FAILS=0`. First
      encrypted backup archived, `--verify` and `--restore-check` passed, and the
      offsite copy on the Mac verified. Repo renamed to `HermesHobby`; history
      redacted (M4).
- [x] **Phase 8 build items are closed** (P8-A6 as written, P8-A7, P8-C1, P8-D3,
      P8-M2 batches A/B1/B2/B3, M5 regressions and the diag sudo fix). P8-A5's
      registry digest re-check (manual §12c) was run on 2026-12-14: all nine tags
      resolved to the pinned digests (MATCH), so no re-pin was needed.
- [x] **Post-1.0.0 — `test_rd_hardlinks.py` private work dir (2026-12-10, FIX 95).**
      The test wrote its helper into the tracked `tests/` tree at a fixed path,
      which made concurrent guardrail runs collide and left an untracked file
      that broke `phase8_diag` D1 after a crash. It now uses a per-run
      `mkdtemp` dir removed on exit. Verified: parallel runs both exit 0; tree
      clean afterwards; guardrails PASS.
      - **Open note:** guardrail scripts are designed to run sequentially.
        Concurrent runs are safe for the `test_rd_hardlinks` suite only; do not
        assume that holds for the other suites or the guardrails themselves.
- [x] **Post-1.0.0 follow-up: VM-side backup coverage (2026-12-10, FIX 96).**
      `/var/lib/media-rename`, `/var/lib/media-research` and
      `/etc/media-research.env` live inside `media-vm`, so the host-side
      collector recorded them as "source absent". The two host collector lines
      are gone; a new `collect_vm_state()` pulls the VM-side state in ONE ssh
      round trip (`tar -C / --ignore-failed-read`) and archives it under
      `vm-state/` (so it can never collide with the host `var/lib/...` tree).
      An absent member is a warning, not a failure. Offline suite
      `tests/test_phase8_backup.py` grew a mutation-proof test for it
      (13/13 PASS); phase 4/7/8 guardrails `VERIFY_FAILS=0`.
      - **Proven live:** the encrypted archive
        `2026-12-10T2017-systembuild.tar.gz.gpg` (96 MB, sha256
        `748d2ce4…14db`, 1344 members) contains `collected vm-state: 4 files`.
        `--verify`, `--restore-check` and the offsite Mac copy all passed. The
        canonical `/usr/local/sbin/phase8/phase8_backup.sh` is byte-identical
        to the repo copy (sha256 `671272f5…b872d`), so `phase8_step1_install.sh`
        is already in sync.
- [x] **fix 97 — the VM probe was handed an empty base-URL list (2026-12-10).**
      `library_status.sh` and `jellyfin_admin.sh` built the Jellyfin base list
      as a bash **prefix assignment** on the `ssh` line; bash expands the
      command line before it applies such an assignment, so the
      `"$LS_BASES"` / `"$JF_PROBE_BASES"` in the argument list were expanded in
      the parent shell where the variable did not exist yet. Under `set -u`
      that printed `unbound variable` and handed the remote python an EMPTY
      list, so the script reported a "Jellyfin is not answering" that was
      never actually asked. Both assignments are hoisted onto their own
      statement; `library_status.sh` now also says
      `[note] media-vm probe returned no data (ssh/root prerequisites?) — Jellyfin was NOT probed`
      when the probe produced no data at all, instead of blaming the
      container. Guarded by `tests/test_library_status.py` and
      `tests/test_jf.py` (mutation-tested: restoring the trailing backslash
      fails both suites). **Owner-run:** re-run
      `sudo bash library_status.sh "<title>"` on the live host — the
      media-vm/Jellyfin section now actually probes and reports the real
      file/library state instead of a false "not answering".
- [x] **Move the pre-rewrite git bundle to the backup destination.** Moved 2026-12-14
      to `/var/backups/systembuild/pre-rewrite-2026-12-09-2100.bundle` (root:root 0600)
      with `install`, sha256 verified as `30800b2f…b564` before the
      `/tmp/opencode/pre-rewrite/` source was deleted.
- [x] **Confirm the backup passphrase is in the password manager.** The archive is
      unrecoverable without it. Confirmed by the owner 2026-12-14.
- [x] **CI — offline workflow failure reported 2026-12-14 (root cause found and fixed 2026-12-14).**
      The `offline` GitHub Actions workflow (`.github/workflows/offline.yml`,
      runs all `tests/test_*.py` plus every `phase*_guardrail_test.sh`) was
      reported RED by the owner. **Root cause:** the runner's setup-python has
      no PyYAML, so `phase5_guardrail_test.sh` took its bash/grep fallback;
      that path had drifted (G3's fixed `grep -A3/-A2` offsets no longer
      reached the `profiles: ["vpn"]` lines in `phase5_compose.yaml`) and the
      G4/G5/G6 embedded Python printed `ERR:No module named 'yaml'` but exited
      0, so the `|| echo nopy` grep fallbacks never ran. Reproduced in a clean
      clone of the failing commit with a `python3 -S` shim: `VERIFY_FAILS=5`
      (the guardrail step ran 40 s and died, matching phase5's ~40 s runtime).
      **Fix:** `.github/workflows/offline.yml` installs PyYAML (the strict
      path) and re-runs phase5 with the shim to pin the fallback;
      `phase5_guardrail_test.sh` extracts the service block with awk and
      exits non-zero on a missing `yaml` module. Mutation-tested 4/4; the whole
      offline stack (phase3–8 plus the no-PyYAML phase5 run) is green.
- [x] **Telegram "movie ready" notice waits for subtitle processing** — implemented
      as FIX 101 (2026-12-11); see *Open — assistant / notifications*.

- [x] **P8-A7 — repo-level hardening: M5 + L1/L2/L3 (offline).**
      - **M5** — `phase1_apply.sh` step 1 (`cp ~/.opencode/plan/PROJECT_MEMORY.md`)
        **deleted**: it would overwrite the repo's live 190 KB log with a stale
        snapshot. `PROJECT_MEMORY.md` is now maintained in the repo only. The
        remaining steps were renumbered 1–7 (verification 7a–7f).
      - **L1/L2** — `jellyfin_admin.sh` and `library_status.sh` no longer use
        `tempfile.mktemp()` for the Jellyfin DB copy (a predictable name in a
        shared directory, holding an API key). Both use
        `tempfile.mkdtemp(prefix="jellyfin-db-")` and `shutil.rmtree` the whole
        directory in `finally`. The token is still never printed.
      - **L3** — `make_playback_test.sh` no longer uses the fixed `/tmp/dbchk`;
        it uses `mktemp -d /tmp/dbchk.XXXXXX` + `trap ... EXIT`, and the path
        reaches python via `DB=... python3` instead of a hard-coded string.
      - **`.gitignore`** — added `*.db`, `*.db-*`, `*.sqlite*`, `*.tar.gz`,
        `*.crt`, `*.p12`, `*.bak` and backup-only JSON patterns (a plain
        `*.json` is deliberately not ignored). No tracked file became ignored.
      - Gates: `bash -n` on all four scripts; all embedded python heredocs
        `ast.parse` clean; `phase5_guardrail_test.sh` and
        `phase7_guardrail_test.sh` → `VERIFY_FAILS=0`; all 23 offline suites in
        `tests/` pass. No apply/diag/install was run (offline parts only).

- [x] **P8-A6 — audit M3: credentials never in curl argv (offline).**
      - `qbt_admin.sh` `qb_login` no longer passes the WebUI password as
        `--data-urlencode "password=$pass"` (world-readable in `ps`): python3
        reads it from the environment, urlencodes it, and feeds curl a
        `data = "..."` config on a pipe (`qb ... -K -`). The POST body is
        byte-identical to the old form-field trio
        (`username=admin`, `password=<pass>`, `referer=localhost:8080`) —
        verified against a loopback echo server.
      - `qbt_admin.sh`'s two Radarr queue probes use a new `rd_curl` helper
        (`X-Api-Key` header via `curl -K -` stdin config, never argv).
      - `phase7_diag.sh`: new `scurl` helper; all 8 secret-bearing probes
        converted — 3x Radarr `X-Api-Key`, 2x Bazarr `X-API-KEY`, 3x
        `Authorization: Bearer` (Hermes models, LiteLLM models, LiteLLM
        forbidden-model). The literal `diag-garbage-key` negative probe is
        untouched (not a secret).
      - `phase5_diag.sh` needed **no** change — every curl probe there is a
        keyless public endpoint; a regression assertion now guards it.
      - Guardrails: `phase7_guardrail_test.sh` **G17** (no secret-bearing
        `-H "…: $…"` pattern, no bare `curl` naming a secret variable,
        `scurl` helper + `-K -` pipe present) and `phase5_guardrail_test.sh`
        **G43** (no `--data…password=$` / `-H "X-Api-Key: $…"` in
        `qbt_admin.sh`, safe replacements present, `phase5_diag.sh` stays
        keyless). 5 mutation runs (11 assertion tags) all caught; files
        restored hash-identical.
      - Proven with `/proc/<pid>/cmdline` during a live `-K -` request: argv
        is `curl -s -K - <url>`, the secret value absent from the entire
        `ps` table.
      - Gates: `bash -n` on all touched scripts; both guardrails
        `VERIFY_FAILS=0`. No apply/diag/install run (offline parts only).

- [x] **P8-A6 follow-up — same argv-leak class closed (FIX 100, 2026-12-11).**
      - Five files that passed secrets as curl arguments now use a local
        `scurl()` helper (`printf 'header = "%s"\n' | curl -K - "$@"`), the same
        pattern as `phase7_diag.sh`: `library_status.sh` (the `X-Api-Key`
        headers and the qBittorrent login password, now a `data-urlencode`
        line on the `-K -` stdin config), `bazarr_status.sh`, `phase3_diag.sh`,
        `phase3_guardrail_test.sh` and `phase4_diag.sh` (`Bearer` headers).
      - `phase7_guardrail_test.sh` **G17** now scans all six files and also
        bans `--data-urlencode` / bare-curl `$1` password forms, and requires
        `data-urlencode = "password=%s"` in `library_status.sh`.
      - Mutation-tested 6/6 (each mutation caught; each file restored
        hash-identical). `bash -n` clean on all five. No live run.

- [x] **FIX 94 follow-up — one-time deletion of the pre-fix
      `/tmp/opencode/p4_*.json` files, then D6 stays green (closed 2026-12-11).**
      - **Done:** the five probe payloads written by the pre-fix
        `phase4_diag.sh` (`p4_health.json`, `p4_models.json`,
        `p4_chat.json`, `p4_sessions.json`, `p4_litellm_models.json`) were
        left world-readable in the shared `/tmp/opencode` (0775) after every
        run. The owner deleted the current five, and `/tmp/opencode/p4_*.json`
        was confirmed absent on the host (no other host run is outstanding).
        D6 stays green; nothing is left to do.
      - **Why it mattered:** `phase8_diag.sh` check D6 flags `p*.json` /
        `*secret*` file **names** in `/tmp/opencode`, and `phase7_apply.sh`
        V5 re-runs the working-tree `phase4_diag.sh` — so every full audit
        re-created exactly the files D6 flagged. D6 was right; the writer
        was wrong.
      - **Fixed (2026-12-10, offline):** `phase4_diag.sh` now writes its
        probe payloads into a private `umask 077` + `mktemp -d` dir
        (0700) that an `EXIT` trap removes — the same pattern as fix H2 in
        `phase7_diag.sh`. Guardrail `phase4_guardrail_test.sh` **G12**
        (`G-DIAG1`/`G-DIAG2`/`G-DIAG3`), mutation-tested 3/3.
      - **Expected after the next live apply:** D6 stays green, because
        nothing recreates `p4_*.json` in the shared dir any more. The live
        apply of the change is owner-run.

- [x] **P8-C1 — scripted encrypted weekly backup (offline; live steps owner-run).**
      - **New files:** `phase8_backup.sh`, `systembuild-backup.service`,
        `systembuild-backup.timer`, `phase8_step1_install.sh`.
      - **`phase8_backup.sh`** — modes `--plan` (default; unprivileged, offline,
        writes nothing, reads no secrets), `--apply`/`--run`, `--verify
        <archive>`, `--restore-check <archive>`, `--help`. `umask 077`, private
        `mktemp -d` + trap cleanup, `flock -n` on
        `/run/lock/systembuild-backup.lock`. Dest `BACKUP_DEST`
        (default `/var/backups/systembuild`, dir 0700, archive 0600 + `.sha256`).
        GPG `--batch --yes --pinentry-mode loopback --passphrase-file
        <path> --symmetric --cipher-algo AES256` with `GNUPGHOME` inside the
        private workdir; the passphrase file (`/etc/systembuild/
        backup.passphrase`, env-overridable) is never echoed and its value
        never touches argv.
      - **Scope (config+secrets, NOT media):** `/data/config` pulled from
        media-vm via the deploy key with cache/transcodes/logs excluded;
        `/etc/media-vm`, `/etc/litellm`, `/etc/hermes`,
        `/opt/media-assistant`, `/var/lib/media-assistant`,
        `/var/backups/phase5`, plus a `git bundle --all` of the repo. Every
        `*.db`/`*.sqlite*` is copied with `sqlite3 .backup` (python3 sqlite3
        backup API fallback — `sqlite3` CLI is absent on the host) and
        `PRAGMA integrity_check`-gated, VM-side and again locally; a live DB
        is never `cp`'d.
      - **Order of operations:** collect → manifest (paths + sha256 + counts,
        no secret values) → tar.gz → GPG → `.sha256` → **verify the new
        archive** → prune `*-systembuild.tar.gz.gpg` older than 28 days (only
        after verify; the name filter spares other files such as the
        pre-rewrite bundle) → scp to the Mac.
      - **Mac offsite:** `BACKUP_MAC=USERNAME@MAC_HOST`,
        `BACKUP_MAC_DIR=/Users/USERNAME/Documents`; `ssh -o BatchMode=yes`
        precheck, then `scp -o BatchMode=yes` of archive + `.sha256`, then a
        remote `shasum -a 256 -c`. A Mac failure exits non-zero (backup
        failure → hourly retry).
      - **Units:** service `Type=oneshot`, `Restart=on-failure`,
        `RestartSec=3600`, `StartLimitIntervalSec=0` (hourly retry forever),
        sandboxing documented in-file (`ProtectSystem=strict`,
        `ProtectHome=read-only`, `PrivateTmp`, `ReadWritePaths`; network left
        unsandboxed because SSH to media-vm and the Mac is the point). Timer
        weekly, `Persistent=true`, `WantedBy=timers.target`.
      - **Installer** (`phase8_step1_install.sh`, phase7-style): root-only
        canonical copies under `/usr/local/sbin/phase8/`, units into
        `/etc/systemd/system/`, `daemon-reload`, enables the timer **without
        starting a backup**; creates `/etc/systembuild` 0700 and
        `/var/backups/systembuild` 0700; **never overwrites** the passphrase
        and creates it only from an owner-supplied `PASSPHRASE_SOURCE` file
        (no value generated/echoed).
      - **Gates run:** `bash -n` on all four files; the 3 embedded python
        heredocs pass `ast.parse`; `--help` and `--plan` succeed
        unprivileged (`--plan` touches neither `/var/backups` nor secrets);
        functional smoke tests of the core pipeline from functions-only
        sourcing — safe DB copy (incl. non-SQLite `*.db` magic fallback and
        symlink/dir handling), manifest (no secret values), tar+GPG+sha256,
        `--restore-check` (integrity checks + `git bundle verify`), and
        failure gates: tampered archive (sha256 mismatch), mode ≠ 0600,
        truncated archive, retention pruning (only old `*-systembuild*`,
        spares other files), Mac precheck failure → non-zero, unknown option,
        missing passphrase. `systemd-analyze verify` clean except the
        expected pre-install ExecStart note. **Not run here:** the real
        install (no sudo on this host), `--apply`, timer start.
      - **Owner-run remainder:** `sudo bash phase8_step1_install.sh`; place
        `/etc/systembuild/backup.passphrase` (owner-supplied value + LastPass
        copy); enable Mac Remote Login + authorize the HOSTNAME key;
        `--plan` → `--apply` → `--verify` → `--restore-check` on the real
        archive; confirm the copy lands on the Mac; `systemctl start
        systembuild-backup.timer` (or reboot). Details:
        `phase5_manual_steps.md` Step 11, `OPERATIONS.md` §9.

- [x] **P8-A5 — digest-pin the nine images (offline).**
      - Every `image:` in `phase5_compose.yaml` is `<repo>@sha256:<digest>`; the
        tag of record stays as a comment on the same line. Gate: `phase8_guardrail_test.sh`
        G6 (9/9 pinned) and the phase 5 guardrail's digest assertions.
      - **Re-verified live 2026-12-14:** every one of the nine tags was resolved with
        `docker buildx imagetools inspect` inside `media-vm` and MATCHED its
        `@sha256:` pin of record (gluetun v3.40.0, qbittorrent 5.0.4, prowlarr 1.32.2,
        radarr 5.20.2, lidarr 2.9.6, sonarr 4.0.11, bazarr 1.5.6, jellyfin 12.4,
        jellyseerr 2.1.0). No re-pin was needed; method: `phase5_manual_steps.md` §12c.

- [x] **P8-D3 — Phase 8 gates (offline + live read-only).**
      - `phase8_guardrail_test.sh` G0–G10 (licence, fix 78 subtitle policy,
        no stale status, `.gitignore`, backup wiring, digest pins, LAN/VPN
        identifiers, backup docs + P8-C2 suite, diag read-only).
      - `phase8_diag.sh` D1–D8 (repo clean/pushed/origin/LICENSE, newest archive
        age/mode/members, `/tmp/opencode` secret names, canonical install drift,
        timer enabled, Mac reachability). Root-only checks SKIP without root.
      - **Resolved (2026-12-09):** G7 and D3 now pass — the M3 rename
        (`hermes_agent` → `jordankupersmith/HermesHobby`) and the M4 history
        rewrite both landed, and the rewritten history was force-pushed to
        `origin/main` on 2026-12-09. A clean remote clone passes phase 5/7/8
        guardrails and all 22 `tests/test_*.py` suites. **Remaining (M5,
        owner-run):** live convergence on the host and the `v1.0.0` tag.
      - **Phase 5 guardrail fixed in the same change:** RESUME.md lost the live
        pins, next commands and fix 61 pointer in the Phase 8 rewrite; restored
        (G23/G24 pass). No assertion was weakened.
      - Manual: `phase5_manual_steps.md` Step 12.

- [x] **M5 live-run regressions — fixed (offline; 2026-12-10).** Four issues
      found during the M5 live convergence run:
      - `phase8_backup.sh` sourced the hardcoded `/etc/systembuild/site.env`,
        letting production values override the test's fake `VM_IP`/`SITE_USER`;
        it is now overridable (`SITE_ENV="${SITE_ENV:-…}"`) and
        `tests/test_phase8_backup.py` points `SITE_ENV` at a nonexistent path.
      - `phase7_diag.sh` Bazarr image check accepted only `*bazarr:1.5.6`; it
        now also accepts that tag's exact digest pin
        (`sha256:047222…aa5a`) — no wildcard digest.
      - `phase8_step1_install.sh` now installs `phase8_diag.sh`,
        `phase8_guardrail_test.sh` and `phase8_site_env.sh` (0755) alongside
        `phase8_backup.sh`, and `bash -n`s every `.sh` in `FILES`.
      - `phase5_diag.sh` S11 no-space find prunes the `.trickplay` directory
        itself (Jellyfin cache), not just its subtree; real library paths
        with spaces still FAIL. `phase5_guardrail_test.sh` assertion updated
        in lockstep.
      - Gates: `bash -n` clean; both offline suites PASS (11 + 102 checks);
        phase 5/7/8 guardrails `VERIFY_FAILS=0`; mutation tests on the Bazarr
        digest acceptance (tag-only and `@sha256:*` wildcard both caught) and
        the trickplay prune (old string caught) passed and restored.

- [x] **M5 diag repo-resolution under sudo — fixed (offline; 2026-12-10).**
      `phase8_diag.sh` under `sudo su` + `sudo bash` resolved
      `repo=/root/Documents/SystemBuild` (`${SUDO_USER:-${USER}}` → `root`,
      `$HOME=/root`) and D1 failed. site.env is now sourced **before** the repo
      is resolved (single sourcing, block moved, not duplicated) and
      `SITE_HOME` wins over `OWNER_HOME`/`$HOME` — but only when it is not the
      tracked placeholder `/home/USERNAME` (offline example fallback keeps the
      old fallback). `PHASE8_REPO_DIR` override and the
      `$SCRIPT_DIR/phase5_apply.sh` local-checkout branch keep priority; D1's
      failure message now names the override
      (`PHASE8_REPO_DIR=/home/<user>/Documents/SystemBuild`).
      - Gates: `bash -n` clean; unprivileged run still works (local-checkout
        branch); `PHASE8_REPO_DIR` override beats `SITE_HOME`; phase 8
        guardrail `VERIFY_FAILS=0`; mutation (placeholder guard removed →
        `/home/USERNAME/Documents/SystemBuild`, D1 fails) caught and restored
        byte-identical. Before/after proven with `SUDO_USER=root HOME=/root`
        against a fake site.env: old code → `/root/...` D1 FAIL, new code →
        owner repo D1 PASS.
      - Owner follow-up: rerun `sudo bash phase8_step1_install.sh` so the
        canonical `/usr/local/sbin/phase8/phase8_diag.sh` matches (D7 would
        flag the drift on the next root run).

- [x] **P8-M2 batch A — site-config refactor of the phase 5 core (offline; 2026-12-09).**
      LAN/VPN identifiers are gone from the three phase 5 core scripts; the real
      values now come from `/etc/systembuild/site.env` (root:root 0600, gitignored).
      - **New `site.env.example`** (tracked, placeholders only; `*.env` is
        gitignored with an explicit `!*.env.example` allow) and **new
        `phase8_site_env.sh`** — root helper that installs `site.env` (dir 0700,
        file 0600 root:root) from `--from-env` / `--interactive` / key=value
        args; `--plan` prints the target path and key names only (never values);
        refuses to overwrite without `--force`; rejects placeholder values
        (`HOST_LAN_IP`, `USERNAME`, …) so a half-filled file cannot be installed.
      - **`phase5_apply.sh` / `phase5_diag.sh`** source `/etc/systembuild/site.env`
        near the top and **fail closed** when it is missing or still carries
        placeholders (`FATAL: site config not found … run phase8_site_env.sh as
        root`). They never fall back to the example (operational scripts). Every
        operational literal was replaced: `HOST_LAN_IP`→`$LAN_IP`,
        `192.168.1.0/24`→`$LAN_SUBNET`, `VM_IP`→`$VM_IP`,
        `HOSTNAME`→`$HOST_NAME`, `/home/USERNAME`→`$SITE_HOME`,
        `USERNAME`-as-username→`$SITE_USER` (`jordankupersmith` / the GitHub URL
        untouched; `192.168.122.0/24` (libvirt subnet) and `192.168.1.1`
        (gateway probe) are not redaction targets and stay).
      - Single-quoted remote SSH commands were converted to double quotes so the
        variables expand (`sudo bash /home/${SITE_USER}/p5_vm_setup.sh`, etc.).
        The two quoted Python heredocs could NOT be safely unquoted (they carry
        `\`-line continuations), so `media-rename`'s default URL uses a
        `__SITE_VM_IP__` token substituted at write time by the apply
        (`sed -i "s/__SITE_VM_IP__/${VM_IP}/g"` + a fail-closed check that no
        token survived). The clean heredocs (Caddyfile, socket/service units,
        `media-research.env`) were unquoted and use `${VAR}` directly.
      - **`phase5_guardrail_test.sh`** sources `site.env` with a
        `site.env.example` fallback (offline structural mode) and every
        value-grep became a strict structural grep for the `${VAR}` reference in
        context — the Caddyfile/socket/service pins are scoped to their heredoc
        bodies (extraction via `<<CADDYEOF` / `<<SOKEOF` / `<<SVCEOF`, which are
        now unquoted) so a mutation of the unit text cannot be masked by the
        similarly spelled runtime check line. Compose-facing checks (ports scan,
        fix-57 7359 publish) are value-agnostic structural (single pinned
        dotted-quad address, never wildcard) until the compose file itself is
        converted in batch B; no assertion was deleted.
      - **Gates:** `bash -n` clean on all four scripts; phase 5 guardrail
        `VERIFY_FAILS=0` (385 PASS); `SITE_ENV=/nonexistent bash phase5_diag.sh`
        prints the documented fail-closed message; 4 mutations (Caddy `bind`,
        `ListenStream`, socat pin, ufw 8443 row) each FAILed the guardrail and
        were restored hash-identical (sha256); runtime expansion of every
        converted remote command / heredoc / ufw-row regex verified with
        RFC 5737 test values (test harness, not committed).
      - **Batch B (next):** the remaining tracked files (compose, phase1–4/6/7,
        helpers, docs, logs) + creating the real `/etc/systembuild/site.env` on
        the host before any apply is run. Batch B1 (below) covers the 23
        operational scripts.

    - [x] **P8-M2 batch B1 — site-config refactor of the remaining operational
          scripts (offline; 2026-12-09).** All 23 batch-B1 scripts carry no
          LAN/VPN/host/user literals; the exact batch-A pattern (fail-closed
          `site.env` sourcing for operational scripts, `site.env.example`
          fallback for guardrails/read-only tests, structural guardrail greps).
        - **Converted (operational, fail-closed):** `phase1_apply.sh` (unquoted
          `SSHEOF`/`SOCKEOF` heredocs carry `${LAN_IP}`; ufw row `${LAN_SUBNET}`),
          `phase2_apply.sh`, `phase3_apply.sh`, `phase3_env_fix.sh`,
          `phase4_apply.sh` (SSH-listener case patterns are `"${LAN_IP}:22"`),
          `phase5_fix50_apply.sh` (unquoted `SOKEOF`/`SVCEOF` units:
          `ListenStream=${LAN_IP}:8096`, `ExecStart=… ${VM_IP}:8096`,
          `IPAddressAllow=${LAN_SUBNET} ${VM_IP}`), `phase5_step1_install.sh`,
          `phase6_apply.sh` (unquoted unit heredoc: media-normalize-sync
          `ExecStart` ssh `${SITE_USER}@${VM_IP}`; harvest URLs
          `http://${VM_IP}:$PORT`; the four harvest ssh addresses),
          `phase6_step1_install.sh`, `phase7_apply.sh` (`VM_USER="$SITE_USER"`,
          VM IP from site.env; the migration touch-list grep is
          `grep -E "…${VM_IP//./\\.}"`), `phase7_diag.sh` (same sourcing; S2
          exact-listener string uses `${LAN_IP}`; the ufw row EREs are built
          from `LAN_SUBNET_RE="${LAN_SUBNET//./\\.}"`), `phase7_step1_install.sh`,
          `phase8_step1_install.sh`.
        - **Converted (read-only, `site.env.example` fallback):**
          `phase5_fix50_verify.sh` (`grep -qF "ListenStream=${LAN_IP}:8096"`;
          placeholder config prints a loud note), `phase8_diag.sh`
          (`BACKUP_MAC` defaults from `${SITE_USER}@${MAC_HOST}`; D8 SKIPs
          cleanly when the target is unset).
        - **Guardrails:** `phase4_guardrail_test.sh` G9 chown audit is now
          structural (flags `chown` lines carrying `${SITE_USER}` outside the
          exempted log-handback line); `phase7_guardrail_test.sh` G7/G11 scan
          `media_assistant.py` for the site literals built from the sourced
          values (placeholder tokens offline, real values as root) and the
          repo fallback path comes from `${SITE_HOME}`;
          `phase8_guardrail_test.sh` G7 no longer embeds the identifier regex —
          with a real site.env it value-scans the tree from the sourced values,
          offline it runs a structural mode (no `*.sh` hard-assigns a literal
          identifier; 16 site-aware scripts must reference the `${VAR}` form);
          `PHASE8_ALLOW_PRE_REWRITE` semantics preserved for the value scan.
        - **`phase8_backup.sh`:** defaults come from the site.env layer it
          already sources (`VM_IP`, `SITE_USER`, `MAC_HOST`, `MAC_DIR`,
          `SITE_HOME`); an explicit env override still wins; there is NO
          hardcoded fallback — `--apply` fails closed listing the missing
          keys, `--plan` prints `(unset — install /etc/systembuild/site.env)`
          and still works unprivileged; `--help` documents the site.env keys.
        - `phase3_diag.sh` / `phase4_diag.sh` / `phase6_diag.sh` carried
          comment-only hits (run paths, host name) — reworded, no sourcing
          needed; `phase3_guardrail_test.sh` had zero hits and is untouched.
        - **Gates:** `bash -n` clean ×23; `grep -RInE` for the banned literals
          over the 23 files → 0 hits (also 0 bare `USERNAME`,
          `192.168.1.0/24`, `MAC_HOST`, `/Users/USERNAME`, `USERNAME@`);
          guardrails `VERIFY_FAILS=0`: phase3, phase4, phase5, phase7 (all
          offline green), phase8 with `PHASE8_ALLOW_PRE_REWRITE=1`; remote
          command / heredoc / ufw-row expansion verified with RFC 5737 values
          in a local echo harness (not committed). 5 mutations each caught
          and restored hash-identical: (1) `LAN_IP=<literal>` assignment in
          `phase7_diag.sh` → phase8 G7 hard-assignment fail; (2) stripping all
          `${VAR}` references from `phase1_apply.sh` → phase8 G7
          no-reference fail; (3) an extra `${SITE_USER}` chown in
          `phase4_apply.sh` → phase4 G9 fail; (4) the VM IP injected into
          `media_assistant.py` → phase7 G7+G11 fail (value mode); (5) the
          phase8 `--apply` site-gap die verified functionally.
        - **Remaining for batch B2:** ~~`phase5_compose.yaml`, remaining
          helpers/docs/logs~~ (done below); the git-history redaction and
          creating the real `/etc/systembuild/site.env` on the host before any
          apply is run.

    - [x] **P8-M2 batch B2 — compose + helpers + CI + tests (offline;
          2026-12-09).** The remaining tracked carrier files are
          identifier-free; the batch-A/B1 patterns extended to the last
          consumers of the site values.
        - **Shell helpers (14):** `bazarr_policy.sh`, `bazarr_status.sh`,
          `check_normalize.sh`, `diagnose_subtitles.sh`,
          `diagnose_tv_playback.sh`, `inspect_bazarr.sh`,
          `jellyfin_admin.sh`, `library_status.sh`, `make_playback_test.sh`,
          `media_remove.sh`, `phase0_inspect.sh`, `prowlarr_admin.sh`,
          `qbt_admin.sh`, `radarr_admin.sh`. VM-touching ones source
          `/etc/systembuild/site.env` and FAIL CLOSED when it is absent and
          `VM_IP`/`SITE_USER` are not exported; an exported value (tests,
          wrappers) wins over the file. `phase0_inspect.sh` is the phase-0
          preflight and must work before site.env exists, so it degrades to
          "(not set)" output instead of failing. Quoted Python heredocs got
          their site values via env instead of text: `jellyfin_admin.sh` /
          `library_status.sh` build `JF_PROBE_BASES` / `LS_BASES`
          (`http://${VM_IP}:8096,http://127.0.0.1:8096`) in the shell and
          pass them through `sudo env` (localhost-only defaults inside the
          quoted heredocs); `media_remove.sh` passes `VM_SSH_TARGET`
          (`${SITE_USER}@${VM_IP}`) to its embedded Python and derives
          `RD_BASE`/`QB_BASE` from `${VM_IP:-127.0.0.1}`.
        - **`phase5_compose.yaml`:** all 9 published ports bind
          `"${VM_IP}:…"` and the Jellyfin discovery URL is
          `http://${LAN_IP}:8096` (compose variable interpolation — the
          192.168.122.0/24 FIREWALL_OUTBOUND_SUBNETS and the 192.168.122.1
          gateway comment stay literal by design). Header documents the
          interpolation contract. **Because the spec is pushed verbatim into
          media-vm and `docker compose` runs there, host-side exports alone
          cannot feed it:** `phase5_apply.sh` now (a) exports
          `VM_IP LAN_IP LAN_SUBNET` after sourcing site.env (host-side
          `docker compose config` dry-checks) and (b) writes
          `/opt/media-stack/.env` (root 0600, via the same staging path as
          the compose push) with the three values, which both compose v1 and
          v2 read automatically from the project directory; a read-back
          mismatch or a non-numeric/empty value aborts before compose starts
          (an unset variable would interpolate empty → wildcard publish).
        - **`phase3_config.yaml` / `phase4_config.yaml`:** comment identifiers
          → `${HOST_NAME}` / `${SITE_HOME}` tokens; the LiteLLM
          identification headers were de-personalized to site-neutral stable
          labels (`litellm-proxy/1.0`, `local-agent-stack`,
          `litellm-proxy-01`) so the file still installs verbatim (the
          hostname was a label, not a functional value; the header notes a
          deployer may re-prefix `${HOST_NAME}` at install time).
        - **`.github/workflows/offline.yml`:** the `/home/USERNAME/Documents`
          checkout symlink is gone (the three tests that hardcoded it now
          derive the repo root from `__file__`); the phase8 guardrail runs
          with `PHASE8_ALLOW_PRE_REWRITE=1` and a comment documents that G7
          is expected red on a site.env machine until the M4 history rewrite
          is pushed (CI runs the structural mode, where the flag is a no-op
          and no structural assertion — e.g. the 9/9 `@sha256:` pins — is
          weakened).
        - **Tests (7 suites + README):** every fixture/assertion now derives
          the VM IP / user / host / LAN IP from `os.environ` with neutral
          loopback defaults (`test_bz.py` + `test_jf.py` also derive the repo
          root from `__file__`); no suite reads `/etc/systembuild/site.env`.
          `test_media_remove.py` sets `VM_IP`/`SITE_USER` explicitly and
          PATH-shims `ssh` (exit 255) so the password-discovery hop stays
          hermetic; `test_jf.py`/`test_media_remove.py` set `JF_PROBE_BASES`
          instead of text-replacing a hardcoded IP. The only remaining
          literal is `tests/test_phase7_e2e.py`'s negative assertion
          (`"VM_IP" not in src`, lines 18/597/617) — a leak canary
          that must keep the literal.
        - **Guardrails:** the phase-5 ports scan and the fix-57 7359 publish
          check are now strict structural on the `"${VM_IP}:"` token — a
          baked-in dotted quad or a wildcard both FAIL.
        - **Gates:** `bash -n` clean on all 16 touched shell files;
          `py_compile` clean on the touched tests; PyYAML parse OK on
          `phase5_compose.yaml`, `phase3_config.yaml`, `phase4_config.yaml`
          and the workflow; all 22 `tests/test_*.py` suites PASS; guardrails
          `VERIFY_FAILS=0` for phase3/4/5/6/7 and phase8 (with
          `PHASE8_ALLOW_PRE_REWRITE=1`; CI structural mode green without
          it). 3 mutations each caught and restored hash-identical:
          (1) compose `0.0.0.0:8096` wildcard → ports scan FAIL;
          (2) compose `VM_IP:7359` dotted quad → ports scan + fix-57
          FAIL; (3) `jellyfin_admin.sh` probe reverted to the hardcoded tuple
          → `test_media_remove.py` (structural probe check) + `test_jf.py`
          (25 FAILs). A 4th probe (dropping `VM_SSH_TARGET` from the
          `media_remove.sh` env pass) is NOT caught by any current test
          (the password-discovery hop is never reached in test flows) — it
          was restored unchanged and noted here as coverage debt.
    - [x] **P8-M2 batch B3 — doc/env templates de-personalized (offline;
          2026-12-09).**
        - `media-assistant.env.example`: every real VM IP → `http://${VM_IP}:…`
          placeholder; `HOSTNAME` → `${HOST_NAME}`; header added stating the
          template is public, must stay placeholder-only, and live values come
          from `/etc/systembuild/site.env` on the host. `127.0.0.1` loopback
          defaults kept.
        - `litellm-hermes.env.example` / `vpn.env.example`: `HOSTNAME` →
          `${HOST_NAME}`; `/etc/systembuild/site.env` sourcing note added;
          both remain placeholder-only safe templates (no secrets).
        - `systembuild-backup.service`: comment line 20 `/home/USERNAME/Documents`
          → `${SITE_HOME}/Documents`; no real path/host remains.
        - **M4 redaction policy (decision):** the tracked docs
          (`AGENTS.md`, README/QUICKSTART/OPERATIONS/RESUME,
          `docs/ARCHITECTURE.md`, `phase5_manual_steps.md`,
          `PROJECT_MEMORY.md`, `TODO.md`, `phase5_fix50/52_*.md`) are NOT
          hand-rewritten — they are redacted by the M4
          `git filter-repo --replace-text` map before publication. `.out`/`.log`
          run transcripts are untracked and gitignored (verified:
          `git ls-files '*.out' '*.log'` is empty), so they are never
          published — do not `git add` them. The manual's live values then
          come from `/etc/systembuild/site.env`.


## Done (for context)

- [x] Phase 6 — COMPLETE (2026-11-30): Telegram media assistant daemon live; media-assistant.service + media-normalize-sync.timer active; VERIFY_FAILS=0 on apply/diag/guardrail; 88 offline tests pass; Telegram → Hermes → Radarr end-to-end verified.

- [x] **Phase 5 — COMPLETE (2026-11-26).** All §10g done criteria satisfied:
      requested movie downloaded, hardlinked, playable in Jellyfin; family UI
      trusted on devices; Jellyseerr requests working; peer health green
      (AirVPN test-open on 37686, Connected not Firewalled). Only passive
      proofs (next real grab) and deferred-by-choice items (FlareSolverr,
      Sonarr/Lidarr, flat-host topology, Phase 6) remain.

- [x] 2026-11-16 — fix 56 applied live; port `37686` + `Session\Port` + netns
      listener green; AirVPN forward open TCP+UDP.
- [x] 2026-11-16 — Jellyfin wizard claimed; Jellyseerr ↔ Jellyfin sign-in fixed.
- [x] 2026-11-17 — Jellyseerr ↔ Radarr wired (root folder, `HD-1080p`,
      `Released`).
- [x] 2026-11-18 — Prowlarr **YTS** indexer added and testing green.

## Change protocol (for any script-touching item above)

1. Edit the working copy in `/home/USERNAME/Documents/SystemBuild`.
2. `bash -n` on every modified `.sh`.
3. `bash phase5_guardrail_test.sh` → must print `VERIFY_FAILS=0`; mutate each new
   assertion to prove it can fail.
4. Install to `/usr/local/sbin/phase5/` (manual Step 1), then root apply, then
   `phase5_diag.sh` → `VERIFY_FAILS=0`.
5. Update `phase5_manual_steps.md` **and** `PROJECT_MEMORY.md` in the same
   change. Preserve V1–V10, S1–S10, G1–G19; additive changes carry a
   `# fix NN` comment.
