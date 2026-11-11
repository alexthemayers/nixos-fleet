---
status: accepted
date: 2026-08-29
---

# WAF stays DetectionOnly

## Context and Problem Statement

Coraza + OWASP CRS is loaded on the edge Caddy. `SecRuleEngine DetectionOnly`
means matches are logged and never blocked. The body is still
scanned. Media paths (`/api/media/*`, `/socket*`, WebSocket upgrades)
and Git smart HTTP omit the WAF snippet entirely. On 2026-11-11 a 5 MB
`git-receive-pack` sat in Coraza `ProcessRequestBody` and never reached
GitLab.

## Decision Outcome

Keep DetectionOnly. Blocking mode is a product change with false-positive
cost (Grafana, GitLab, Immich) that this fleet has not taken.

### Consequences

Do not describe the edge as a blocking WAF. Rate limits and oauth2-proxy (where
actually wired) are the enforcement that exists. See
[caddy.md](../services/caddy.md). The shared `:443` listener allows a request
body to stay open for an hour so a registry layer can finish uploading.
Rate limits are what bound a slow body on the other vhosts.

Git smart HTTP on `gitlab.alexmayers.co.za` skips Coraza via
`edge.wafBypassPaths` in `fleet/apps/gitlab.nix`. A leading `*` is a
suffix match, so the three patterns cover every project:
`git-receive-pack`, `git-upload-pack`, and `info/refs`.
