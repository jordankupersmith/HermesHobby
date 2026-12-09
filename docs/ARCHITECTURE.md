# Architecture

Single Ubuntu host (`HOSTNAME`) with one KVM guest (`media-vm`, libvirt address
`VM_IP`). The host runs the LAN-facing edge, the AI services and the
Telegram assistant. The guest runs the Docker Compose media stack.

```mermaid
flowchart LR
    LAN["LAN clients<br/>(TV, phones, browsers)"]
    TG["Telegram"]

    subgraph HOST["HOSTNAME (Ubuntu host)"]
        CADDY["Caddy<br/>:8443 (LAN)"]
        LITELLM["LiteLLM proxy"]
        HERMES["Hermes agent"]
        MA["media-assistant<br/>(Telegram daemon)"]

        subgraph VM["media-vm (KVM guest, VM_IP)"]
            JF["Jellyfin<br/>:8096 (LAN), :7359/udp (discovery)"]
            JS["Jellyseerr"]
            ARR["Radarr · Sonarr · Lidarr<br/>Prowlarr · Bazarr"]
            subgraph VPN["gluetun network namespace (kill switch)"]
                GT["gluetun VPN"]
                QBT["qBittorrent"]
            end
            NORM["media-normalize<br/>media-rename · media-research<br/>(systemd units)"]
        end
    end

    LAN -->|":8096, :7359/udp"| JF
    LAN -->|":8443"| CADDY
    CADDY --> JS
    TG --> MA
    MA -->|"NL extraction"| HERMES
    HERMES --> LITELLM
    MA -->|"admin APIs, SSH tunnel"| ARR
    ARR --> QBT
    QBT --> GT
    NORM --> JF
    ARR --> NORM
```

## Exposure

Only these services are reachable from the LAN:

| Port | Service |
| --- | --- |
| `:8096` | Jellyfin web and API |
| `:7359/udp` | Jellyfin client discovery |
| `:8443` | Jellyseerr, through Caddy on the host |

Every admin UI (qBittorrent, Radarr, Sonarr, Prowlarr, Lidarr, Bazarr, and
Jellyseerr's own port) is published only on `VM_IP` and is reached
through an SSH tunnel.

## Media pipeline

1. A request is made in Jellyseerr or through the Telegram assistant.
2. Prowlarr supplies indexers; Radarr or Sonarr sends the download to
   qBittorrent.
3. qBittorrent runs inside gluetun's network namespace. If the VPN drops, the
   firewall blocks all egress.
4. On completion, `media-normalize` rewrites the file (one audio track, Spanish
   subtitle tracks kept, others dropped, video copied byte-for-byte). It verifies
   the output before an atomic rename.
5. `media-rename` keeps library names consistent. Jellyfin serves the result.

See the normalizer policy in `README.md` and `PROJECT_MEMORY.md` fix 78.
