# Invoices (`invoices.alexmayers.co.za`)

Makes PDF invoices from a form and keeps each one, in the [proxmox
container](proxmox-container.md): our own image (`podman-invoices`, `:8101`),
rootless Podman as `invoices` (uid 2004). Code, releases and what an update
changes: `gitlab.alexmayers.co.za/alex.mayers/invoices`.

- **Data:** DB `invoices` (socket, peer auth), the PDF files included. Nothing on disk.
  The app never changes or deletes an invoice, and the table refuses both.
- **Sign-in:** the edge's oauth2-proxy (group `invoices user`). Each person has
  their own invoices, details and customers, by Keycloak user id
  (`X-Auth-Request-User`). A new Keycloak user, also with the same name, starts
  empty. The app believes that header, so it listens on loopback, and
  compress-proxy answers 403 to every tailnet peer but xcloud-caddy.
- **Update:** change the version and digest in `services/invoices.nix`; both
  are on the project's release page. Going back to an older version isn't
  supported once a new one has changed the tables: restore the dump from before.
- **Restore:** [restore-postgres.md](../runbooks/restore-postgres.md). An old
  invoice then downloads as the very same file.
- **Metrics:** `127.0.0.1:8101/metrics`, not served to the edge. `/healthz` says
  nothing about the database: without it the pages answer 503.

Gotchas:
- The first start pulls the image from our own GitLab, so GitLab must be up.
- A session that ended while the form was open: *Download PDF* fails until you
  sign in again in another tab.
- Search text is redacted from the logs (`config/vector/journal-remap.vrl`): it
  holds customers' names.
