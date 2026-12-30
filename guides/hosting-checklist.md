# Hosting checklist

Notes for whoever puts an instance in front of other people. The
[quickstart](quickstart.md) is a trial on one machine; this is what changes when it stops
being one. Every variable named here is described in [Install and configure](install.md).

## Before anybody signs up

- **An `https` address.** `PUBLIC_URL` is the address people and machines use, with its
  scheme, for example `https://qory.example`. Terminate TLS at a reverse proxy in front of
  the release's port and have it send `X-Forwarded-Proto: https`; without the header every
  request is redirected to the `https` address again. Forager refuses a `gateway.server.url` over
  plain `http` unless it is an address of the machine Forager runs on, and one with a path, so serve
  the instance at the root of its host name.
- **Mail, or none.** Mail is optional. Without it the instance sends no email: people log
  in with a password, whoever invites copies the invitation's link and sends it, and a
  forgotten password is a link an instance admin makes on **People** and sends by hand.
  With mail, set `SMTP_RELAY` and the variables beside it, send yourself a log-in link
  before inviting anybody, and check that `MAIL_FROM` is an address your relay may send
  from: [Install and configure](install.md#mail). An instance admin can set mail in
  **Instance settings › Mail** instead.
- **The three keys, kept.** With `compose.yaml` the service `keys` generates
  `SECRET_KEY_BASE`, `APIARY_ENCRYPTION_SECRET` and `APIARY_SIGNING_SECRET` at first
  start, each separately, into the volume `keys`. Copy them out once
  ([Backup and restore](backup.md#the-keys)) and store the copy where the database backups
  are stored, not only in the volume, which `docker compose down --volumes` deletes.
  `APIARY_ENCRYPTION_SECRET` never changes once an access key exists: without it, no
  access key is trusted, and the instance does not start with another.
  <!-- feature: secrets -->
  Losing it also loses every stored secret value.
  <!-- /feature -->
  Every machine pins the key of
  `APIARY_SIGNING_SECRET`, so changing or losing it means pinning every machine again.
  [Backup and restore](backup.md) says what each loss costs.
- **The features.** If `QORY_FEATURES` is set and not empty, its features apply and
  **Instance settings › Features** is read only. If it is not set or is empty, the
  features saved on that page apply. A feature that is off is absent for everybody on
  the instance, so decide before they arrive:
  [Install and configure](install.md#features).
- **Postgres and the artifact store, backed up.** The database and the artifact store
  (the volume `artifacts`, or the folder `QORY_ARTIFACTS_DIR` is set to) are the state.
  Schedule the dump and a copy of the store after it, and restore both once, into an
  empty database and an empty store, before they are needed.
- **Set the instance up.** Until it is set up, every start logs its set-up link, "Set up
  Qory Apiary at …/setup/<code>.", the same each time; `docker compose logs apiary` shows
  it with `compose.yaml`. Open it as soon as the instance is up, since anyone who reads
  the log can use it first. Its page asks for your email address, a password and your
  organisation's name, and makes your account, the instance's organisation and its admin.
  From a shell, `Apiary.Release.grant_instance_admin/2` with your address and your
  organisation's name does the same. An install that makes the code and prints the link
  sets `QORY_SETUP_CODE_SHA256` to the code's SHA-256, and the log then shows no link.
  [Install and configure](install.md#set-up-a-new-instance) has all three.
<!-- feature: secrets -->
- **Where integrations come from.** An organisation adds an integration from a release on
  `github.com`, `gitlab.com` or `codeberg.org`, or from an https address of its
  `description.json`, which may be on any host; Qory Apiary fetches it from public addresses
  only. On an instance open to people you do not know, set
  `INTEGRATION_URL_SOURCES=false` so that they are added from forges' releases alone; a
  release's download links, which its author chooses on GitLab and Codeberg, are still
  followed to any public https host: [Install and configure](install.md#integrations).
<!-- /feature -->
<!-- feature: factory -->
- **Where public harnesses come from.** Qory Apiary reads a public harness repository
  from its host over HTTPS, from public addresses only. Allow the Qory Apiary server
  outbound HTTPS to each host your harnesses use, such as `github.com:443`.
<!-- /feature -->
<!-- feature: factory, secrets -->
- **Where an OpenAI subscription signs in and refreshes its sign-in.** When an
  organisation uses an OpenAI subscription, Qory Apiary requests the sign-in code, polls for
  the approval and refreshes the sign-in at the addresses of the provider's description,
  such as `auth.openai.com`. Allow the Qory Apiary server outbound HTTPS to
  `auth.openai.com:443`. The person's browser opens the page that shows the code, not the
  server.
- **Where the list of models comes from.** Qory Apiary reads the models of each model
  provider from `https://models.dev/api.json` once a day. Allow the Qory Apiary server
  outbound HTTPS to `models.dev:443`. Without that access it keeps the list it has.
<!-- /feature -->
- **The proxy's address.** Behind a reverse proxy, set `TRUSTED_PROXIES` to the address
  the proxy's connections come from; unset, every client counts as the proxy, and they
  share its limits on signing in. With `compose.yaml` and a proxy on the same machine,
  that is the gateway of the network `qory_default`, which `docker network inspect
  qory_default` shows: [Install and configure](install.md#tls-and-the-reverse-proxy).
- **The port is not public.** Publish the release's port to the reverse proxy only.
  `compose.yaml` publishes it on `127.0.0.1:4100` alone, for a proxy on the same machine;
  for a proxy elsewhere, publish it in a `compose.override.yaml` on an address only that
  proxy reaches ([Install and configure](install.md#compose-only)).

## When it is up

- **Health.** Point the load balancer or the monitor at `GET /health`: `200` with
  `"status":"ok"` when the database answers, `503` when it does not, both with the
  release's `version` and `revision`. The `200` also has `set_up`, `false` until the
  instance's first set-up and `true` after it. `GET /health` needs no secret and returns
  nothing about any workspace.
- **Logs.** The release writes one JSON object per line on stdout. Ship them as they are.
  A line never holds a request's headers or body, and the paths that carry a secret
  are rewritten before they are logged. The set-up link is written whole, by each start
  until the instance is set up: that line is how you get it.
- **Sign-up.** Once the instance is set up, nobody signs up without an invitation: people
  join by invitation from an owner or an admin on the organisation's **People** page, as
  members. An instance admin sets how many invitations the organisation makes a day in
  **Instance settings › Configuration**, unless `INVITATIONS_PER_DAY` is set.
  [Install and configure](install.md#sign-up-and-invitations) has the details.
- **Stopping someone.** An owner suspends an admin or a member on the organisation's
  **People** page, and an admin a member, and activates them again; nothing is removed.
  A suspended person acts in the organisation no more, but the access keys they added
  keep working, since they belong to their machines and pools: revoke those too if they
  should stop.
  [Install and configure](install.md#the-instance-admins) says more.
- **Retention.** Decide it per workspace before the database decides it for you:
  [Retention](retention.md). Log output is most of what a run stores.
- **The size of a request.** The receiver takes batches of up to 2 MiB; a proxy with a
  smaller limit on request bodies turns them into errors the gateway retries for ever.
  Allow at least 2 MiB on `/v1/events`.
- **WebSockets.** The console is LiveView: the proxy has to pass the `Upgrade` header on
  `/live`, and should not cut idle connections before 60 seconds.
- **The security headers.** Every page carries a `Content-Security-Policy` that lets only
  the console's scripts run. The proxy must pass it on as it is: not strip it, not
  replace it with another, and not add a second.

## Upgrades

An upgrade is a restart of the new image, which migrates before it serves:
[Upgrading](upgrading.md). First read the release's section of the changelog,
`CHANGELOG.md` at the root of the repository, then back up, and upgrade one minor version
at a time before 1.0. Two instances must not boot the same release at the same moment when
its changelog says a migration builds an index `CONCURRENTLY`: start one, wait for
`/health`, then the others.

## Several nodes

One node is enough for a workspace of any size this release was tested with. With more
than one, set `DNS_CLUSTER_QUERY` so the nodes find each other and a page on one node
hears of a run received on another, and set the same `RELEASE_COOKIE` on every node. The
lost-run check and the retention job are safe on several nodes: each change is one
statement or under a lock, and one node does the work.
