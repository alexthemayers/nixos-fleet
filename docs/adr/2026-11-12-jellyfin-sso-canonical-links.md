---
status: accepted
date: 2026-11-12
---

# Jellyfin SSO canonical links are pulled on deploy

## Context and Problem Statement

SSO-Auth stores each Keycloak username's Jellyfin user id in
`CanonicalLinks` inside `SSO-Auth.xml`. The rest of that file (endpoint,
client id, roles, secret placeholder) is fleet config. The rendered file
was mounted read-only, so a first login for a user who was not already
listed could not save the link and the callback page never finished.
How should new links get back into git without taking the OIDC client
secret or letting a server-side edit of roles replace the repo?

## Decision Drivers

* A new SSO user must be able to sign in before anyone edits git.
* The client secret is substituted at render time and must not enter git.
* Roles, scopes, and the endpoint stay fleet config.

## Considered Options

* On deploy, union CanonicalLinks that exist only on the server into the
  repo file, then push the rest of the SSO config from the repo
* Copy the live SSO file back into git
* Keep the file read-only and add every user by hand

## Decision Outcome

Chosen option: "On deploy, union CanonicalLinks that exist only on the
server into the repo file, then push the rest of the SSO config from the
repo", because the link is runtime identity and every other field is
not. The mount is read-write and mode `0640` so the plugin can append a
link. `scripts/merge_jellyfin_sso_links.py` runs on the controller before
the managed config is copied. An existing username keeps the repo guid.
The operator commits the checkout diff.

### Consequences

* Good, because a first login can record a user and the next deploy keeps
  that user without copying `OidSecret`.
* Good, because a server-side change to roles or the endpoint is replaced
  from the repo on the next deploy.
* Bad, because removing a link on the server does not remove it from the
  repo. Delete the entry in git.

## Validation

`make test-merge-jellyfin-sso-links` refuses a result that contains the
live secret or drops `@OID_SECRET@`. The Jellyfin task calls that script
only outside check mode.

## Pros and Cons of the Options

### On deploy, union CanonicalLinks that exist only on the server into the repo file, then push the rest of the SSO config from the repo

* Good, because new users survive the next render and the secret stays in
  sops.
* Bad, because the checkout is dirty after deploy until the operator
  commits.

### Copy the live SSO file back into git

* Good, because one fetch would capture every server edit.
* Bad, because the live file contains the OIDC client secret.

### Keep the file read-only and add every user by hand

* Good, because the repo stays the only writer.
* Bad, because a user who is not listed cannot finish SSO.

## More Information

[jellyfin.md](../services/jellyfin.md). The rest of the Jellyfin XML stays
repo-managed
([2026-09-04-jellyfin-declarative-config](2026-09-04-jellyfin-declarative-config.md)).
