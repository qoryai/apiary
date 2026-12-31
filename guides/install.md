# Install and configure

Qory Apiary is one container image. Postgres is its only dependency and holds all of its state.
Configuration is by environment variables, read once at boot; an instance admin changes
some settings in **Instance settings** as well, where a variable that is set wins. Pending
database migrations run at boot, before the server accepts a request, so an upgrade is a restart
([Upgrading](upgrading.md)).

[From nothing to a first run](quickstart.md) is the shortest way to a running trial. This
page is the reference for an installation that stays.

## The pieces

- **The image**, `ghcr.io/qoryai/apiary`, is built from the `Dockerfile` of the repository.
  CI builds it on every proposed change and every push and publishes nothing; only a release
  publishes it, tagged with its version without the `v` (`X.Y.Z`), `X.Y` and `latest`, for
  `linux/amd64` and `linux/arm64`. It holds the release and nothing else, runs as uid and
  gid 65532, listens on port 4100, and its command is `bin/server`, which migrates and
  serves. `bin/migrate` runs the same migrations by hand, `bin/apiary version` prints the
  release's version, and `bin/keys` generates the keys
  ([The keys generated at first start](#the-keys-generated-at-first-start)). The commit it
  was built from is its label `org.opencontainers.image.revision` and `revision` at
  [`GET /health`](#health).
- **`compose.yaml`** and **`env.example`**, which every release attaches, run it as four
  services. `env.example` is the repository's `.env.example` with the release's version in
  `APIARY_VERSION`, and becomes `.env`. `keys-owner` runs once at every start and exits:
  it gives the volume `keys` and everything in it to uid 65532
  ([The keys generated at first start](#the-keys-generated-at-first-start)). `keys` runs
  once at every start, after `keys-owner`, and exits: it generates the keys the volume
  `keys` does not hold yet. `postgres`, in the profile `postgres` that `.env` turns on
  with `COMPOSE_PROFILES=postgres`, is Postgres 18 with the role `apiary`, the database
  `apiary` and the volume `postgres-data`. `apiary` starts once `keys` has finished and
  the database is healthy, and publishes port 4100 on `127.0.0.1` only. An external
  Postgres is one `DATABASE_URL` away, with the line `COMPOSE_PROFILES=postgres` taken out
  of `.env` ([Postgres over TLS](#postgres-over-tls)); the role needs the right to create
  and alter tables in its database, since the release migrates it.
- **A reverse proxy** that terminates TLS, in front of the port.
- **An SMTP relay, optional.** Without one the release starts all the same, sends no
  email, and says so in its log: people sign up and log in with a password, an invitation
  is a link that whoever invites copies and sends themselves, and a forgotten password is a
  link an instance admin makes ([Mail](#mail)). With `SMTP_RELAY` set, people log in with
  a link sent by email, or with a password, and are invited by email.

Download the two files into an empty directory, and rename `env.example` to `.env`:

```sh
curl -fLO https://github.com/qoryai/apiary/releases/latest/download/compose.yaml
curl -fLO https://github.com/qoryai/apiary/releases/latest/download/env.example
mv env.example .env
```

A given release's files are under `releases/download/vX.Y.Z/` in place of
`releases/latest/download/`. With `compose.yaml` and its `.env` in one directory,
`docker compose up -d` starts the four services, and `docker compose logs apiary` shows
the boot. [From nothing to a first run](quickstart.md) does the same for a trial on one
machine.

## TLS and the reverse proxy

The release listens on plain HTTP, on every interface, IPv4 and IPv6, on `PORT`. TLS is
terminated by a reverse proxy in front of it.

- With a `PUBLIC_URL` that starts with `https://`, a request that arrives over plain HTTP is
  redirected to HTTPS and answers carry HSTS. The proxy must send
  `X-Forwarded-Proto: https` with every request it passes on; without it every request is
  redirected, for ever.
- With a `PUBLIC_URL` that starts with `http://`, for a trial on one machine, nothing is
  redirected. Browsers keep the sign-in cookies over plain HTTP only on `localhost`, a name
  under `.localhost`, and loopback addresses such as `127.0.0.1` and `::1`. On any other
  host nobody can sign in, and Qory Apiary logs a warning at boot.
- `GET /health` is never redirected, so a load balancer can probe it over plain HTTP, and
  neither are requests to the hosts `localhost` and `127.0.0.1`.

The console's pages are live over a WebSocket: let the proxy pass WebSocket upgrades
through. Without them the pages fall back to long polling. Where the proxy gives no
answer to them, each full page load then takes up to 2.5 s longer to connect.

Links in emails, the Forager file lines and the command the console shows to connect a
machine, and the URLs in the discovery document are all built from `PUBLIC_URL`, never
from the request's `Host` header. A `PUBLIC_URL` that is not the address machines and
people use gives them links that do not work.

The audit trail records the address each change came from, and the limits on signing in
count attempts by it, an IPv6 address with the rest of its /64; the tries at one email
address are counted per client network, an IPv4 /24 or an IPv6 /48, under a larger limit
for that email address from all networks. Behind a proxy that is the proxy's, unless
`TRUSTED_PROXIES` names it: addresses or CIDR ranges of the proxies in front of the
release, separated by commas.
For a request from one of them the release reads `X-Forwarded-For` from its right-most
hop leftwards, passes over the hops the trusted proxies added, and takes the first address
that is not one of them. What the client wrote to the left of that is never read, so a
client cannot choose the address recorded. Name only the proxies that set the header
themselves, and leave it unset when nothing is in front of the release: a proxy the
release trusts is believed about every address it passes on. A range of every address, `0.0.0.0/0` or `::/0`, stops the boot,
since it would believe whatever address a request claims. A hop's port is left out.
Behind a proxy the release does not trust, every client counts as the proxy, and they
share its limits on signing in.

```sh
TRUSTED_PROXIES=10.0.0.0/8,192.0.2.7
```

## Health

`GET /health` needs no authentication and no session, and is never cached
(`Cache-Control: no-store`). It asks the database `SELECT 1`, with five seconds to answer.

| Status | Body | When |
|---|---|---|
| `200` | `{"status":"ok","database":"ok","version":"0.1.0","revision":"4f2a9c1e0b…","set_up":true}` | the database answered; `version` is the release's, `revision` the commit its image was built from, `null` in a build without one; `set_up` is `false` until the instance's first set-up and `true` after it |
| `503` | `{"status":"degraded","database":"error","version":"0.1.0","revision":"4f2a9c1e0b…"}` | the database did not answer |

The `503` has no `set_up`, because the release reads `set_up` from the database. A `200`
has no `set_up` either when that read fails after `SELECT 1` succeeded, or takes more than
five seconds; the log then has a warning with the cause.

## Logs

In production the release writes one JSON object per line to standard output, at level
`info` and above. Any log shipper that reads a container's output can take the lines as
they are.

| Member | Holds |
|---|---|
| `time` | when, UTC, ISO 8601 |
| `severity` | the level: `info`, `warning`, `error` and so on |
| `message` | the line's text |
| `metadata` | of an explicit list and nothing else: `request_id`, `organisation_id`, `workspace_id`, `user_id`, `duration_us`, `application`, `domain`, `mfa`, `module`, `function`, `file`, `line`, `pid`, `crash_reason`, `initial_call`, `registered_name` |
| `request` | on the one line written per request: `connection` with `protocol`, `method`, `path` and `status`, and `client` with `user_agent` and `ip` |

A line written while Qory Apiary works for an organisation carries its id as
`metadata.organisation_id`, and `metadata.workspace_id` when the work is in a workspace: a
page under `/:org/…` and its reads, a gateway's request, the projection of a run's events,
a background job, and the line that says a job failed, was cancelled or was discarded. A
line written for a signed-in person carries their id as `metadata.user_id`: every page
they open, and a job their action enqueued. A person's pages outside any organisation, their
account settings and their organisations page, carry `user_id` and no organisation or workspace. A gateway's
request is an access key's and carries no `user_id`.

The ids are never a name, a slug or an email address, so a search by any of them finds
everything that happened for it without the log holding a customer's or a person's names.
`user_id` is a pseudonymous id: the log alone does not say who it is. A job's line names
the job, its attempt and the kind of error, never its arguments or the error's message.

A request line's duration is `metadata.duration_us`, in microseconds. No header and no
body is ever logged, and neither is anything a gateway signed or sent. Five routes carry a
secret in their path, an invitation, its continuation, a log-in link, an email change and
a password link; their secret segment is logged as `:token`, so a reader of the log cannot
sign in, set a password or join an organisation with what it finds there. The set-up
link's code is logged as `:code` in a request's line; the log holds the code only in the
line each start writes until the instance is set up
([Set up a new instance](#set-up-a-new-instance)).

The test link of **Instance settings › Mail** is logged the same way, its token as
`:token`.

## Environment variables

Every variable the release reads in production. "Required" means the release does not boot
without it and exits with the message shown.

### Database

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `DATABASE_URL` | required; with `compose.yaml`, `postgres://apiary@postgres/apiary` | The connection URL, `postgres://USER:PASS@HOST/DATABASE` (`postgresql://` and `ecto://` work as well), with TLS as its `sslmode` says ([Postgres over TLS](#postgres-over-tls)). `compose.yaml` gives the bundled Postgres's URL unless `.env` sets another; a `DATABASE_URL` set in the shell that runs `docker compose` wins over `.env`'s. A password with characters that mean something in a URL has to be percent-encoded. |
| `DATABASE_PASSWORD` | none; with `compose.yaml`, generated at first start | The password when `DATABASE_URL` carries none; an empty one in the URL counts as none. Passed as it is, so it needs no percent-encoding. With `compose.yaml` the service `keys` generates it, and the bundled Postgres takes it as the password of the role `apiary` ([The keys generated at first start](#the-keys-generated-at-first-start)). |
| `POOL_SIZE` | `10` | Connections in the pool. An integer. |
| `ECTO_IPV6` | off | `true` or `1` connects to the database over IPv6. Anything else is off. |
| `MIGRATE_ON_BOOT` | `true` | `false`, `0` or `no` leaves pending migrations to `bin/migrate`. Anything else runs them at boot. |

```text
environment variable DATABASE_URL is missing.
For example: postgres://USER:PASS@HOST/DATABASE
```

### Postgres over TLS

`DATABASE_URL` takes libpq's `sslmode` and `sslrootcert`, as managed Postgres services
print them, so a pasted URL connects with TLS as it says:

```text
postgres://USER:PASS@HOST:5432/DATABASE?sslmode=verify-full
```

| `sslmode` | The connection |
|---|---|
| none | Not encrypted, unless Ecto's `ssl=true` option asks for TLS, checked against the system's CAs. |
| `disable` | Not encrypted. |
| `verify-full` | Encrypted; the server's certificate and host name are checked, against the system's CAs, or against the file `sslrootcert=/path/to/ca.pem` names. `sslrootcert=system` is the system's CAs. |
| `require` | Encrypted; the server's certificate is not checked, with or without `sslrootcert`. Said once at boot, as a warning. |

Two differences from libpq. An `sslrootcert` without an `sslmode` is not read here, and
the connection is as with no `sslmode` (the first row above), where libpq takes
`sslrootcert=system` alone as `verify-full`. And `require` with an `sslrootcert` checks
nothing here, where libpq checks the certificate against that file. Write
`sslmode=verify-full` for a checked connection.

`channel_binding` is read as libpq reads it: `require`, `prefer` or `disable`. `require`
needs TLS. Any other value stops the boot.

A CA your provider does not publish to the system's store is a file you mount into the
container, with a `compose.override.yaml` beside `compose.yaml`, and name with
`sslrootcert`. Written as `postgres://`, the same URL serves `pg_dump` and `psql` too
([Backup and restore](backup.md)).

```text
The database connection is encrypted, and the server's certificate is not checked (sslmode=require).
```

Any other `sslmode`, `prefer`, `allow` and `verify-ca` among them, stops the boot, and so
does an `sslrootcert` file that cannot be read under `verify-full`:

```text
environment variable DATABASE_URL asks sslmode=prefer, which Qory does not take.
Use sslmode=verify-full, which checks the server's certificate, or sslmode=require, which encrypts without checking it.
```

```text
environment variable DATABASE_URL names sslrootcert=/certs/ca.pem, which cannot be read.
```

### Secrets

With `compose.yaml` the service `keys` generates the three at first start, with
`DATABASE_PASSWORD` ([The keys generated at first start](#the-keys-generated-at-first-start)).
Set one in `.env` only for a value you choose, such as one restored from a backup: a
value set in the environment always wins. A variable left blank counts as not set.

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `SECRET_KEY_BASE` | required; with `compose.yaml`, generated at first start | Signs the session cookie and the "Keep me signed in" cookie. At least 64 bytes. Generate one with `openssl rand -base64 48`, or with `mix phx.gen.secret` where there is Mix. |
| `APIARY_ENCRYPTION_SECRET` | required; with `compose.yaml`, generated at first start | Keys the integrity codes of stored rows, access keys among them. Exactly 32 bytes, in base64 (44 characters) or in hex (64 characters, either case): `openssl rand -base64 32`. It must never change once an access key exists, or no access key verifies. Keep it with the database backups, not in them ([Backup and restore](backup.md)). |
| `APIARY_SIGNING_SECRET` | required; with `compose.yaml`, generated at first start | The seed of the Ed25519 key the instance signs its answers to gateways with; every machine pins its public key. Exactly 32 bytes, in base64 (44 characters) or in hex (64 characters, either case): `openssl rand -base64 32`. A separate value, never derived from `APIARY_ENCRYPTION_SECRET` and never the same. There is no fallback, and the boot refuses the same value as `APIARY_ENCRYPTION_SECRET`, the fixture seeds Forager's contract publishes and the development and test seeds this repository publishes. Changing it, or losing it, means pinning every machine again. Keep it with `APIARY_ENCRYPTION_SECRET` ([Backup and restore](backup.md)). |
| `APIARY_ACCEPT_SIGNING_FINGERPRINT` | none | Empty, except to change the signing key on purpose: the fingerprint the key check names as the new key's, which the next boot records as the instance's ([The keys generated at first start](#the-keys-generated-at-first-start)). Any other value changes nothing. A fingerprint is public, not a secret. |
<!-- feature: secrets -->

`APIARY_ENCRYPTION_SECRET` also encrypts the stored secret values, under keys derived from
it: it must never change once one exists, and losing it loses every stored value, for good.
<!-- /feature -->

```text
environment variable SECRET_KEY_BASE is missing.
You can generate one by calling: mix phx.gen.secret
With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
```

```text
environment variable APIARY_ENCRYPTION_SECRET is missing.
It is 32 random bytes in base64. Generate one with: openssl rand -base64 32
With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
```

```text
environment variable APIARY_ENCRYPTION_SECRET is not 32 bytes in base64 (44 characters) or in hex (64 characters).
Generate one with: openssl rand -base64 32
```

```text
environment variable APIARY_SIGNING_SECRET is missing.
It is 32 random bytes in base64, generated apart from APIARY_ENCRYPTION_SECRET.
Generate one with: openssl rand -base64 32
With compose.yaml, the service keys generates it at first start, in /var/lib/apiary/keys/apiary.env.
```

```text
environment variable APIARY_SIGNING_SECRET is not 32 bytes in base64 (44 characters) or in hex (64 characters).
Generate one with: openssl rand -base64 32
```

```text
environment variable APIARY_SIGNING_SECRET is the same value as APIARY_ENCRYPTION_SECRET.
It must be a separate secret. Generate one with: openssl rand -base64 32
```

```text
environment variable APIARY_SIGNING_SECRET is the development or test seed this repository publishes.
Generate one with: openssl rand -base64 32
```

```text
APIARY_SIGNING_SECRET is a value the Forager contract publishes in its fixtures, so anyone could sign as this instance. Generate one with: openssl rand -base64 32
```

### The keys generated at first start

`bin/keys`, which the service `keys` of `compose.yaml` runs at every start before Postgres
and the server, keeps the instance's keys in the volume `keys`, in the file
`/var/lib/apiary/keys/apiary.env`: `SECRET_KEY_BASE`, `APIARY_ENCRYPTION_SECRET`,
`APIARY_SIGNING_SECRET` and `DATABASE_PASSWORD`, one `NAME=value` line each, mode 0600,
owned by uid 65532, the user the image runs as. Before it, the service `keys-owner` gives
the volume `keys` and everything in it to uid 65532, without following a symbolic link,
since earlier images ran as `nobody` (65534). For each name:

- set in the environment, that is in `.env`: it is not generated, and the file does not
  keep it;
- held by the file: it is kept, never changed;
- else: it is generated with `openssl`, `SECRET_KEY_BASE` from 48 random bytes, each of the
  two 32-byte keys from a separate 32 random bytes, in base64, and the database password from 24
  bytes, in hex.

It also writes the database password to `/var/lib/apiary/keys/postgres-password`, mode
0644, which the bundled Postgres reads as `POSTGRES_PASSWORD_FILE`. Postgres sets it when
its volume is first created. Each file is written whole to a temporary file and renamed,
so a crash leaves no half file. `bin/keys` prints names and paths, never a value:

```text
Generated SECRET_KEY_BASE, APIARY_ENCRYPTION_SECRET, APIARY_SIGNING_SECRET and DATABASE_PASSWORD in /var/lib/apiary/keys/apiary.env.
Keep a copy apart from the database backups: without APIARY_ENCRYPTION_SECRET no access key is trusted. To print the file: docker compose exec apiary cat /var/lib/apiary/keys/apiary.env
```

```text
The keys in /var/lib/apiary/keys/apiary.env are kept; none was generated.
```

A name set in the environment, which the file does not hold, and one the file holds:

```text
APIARY_SIGNING_SECRET is set in the environment: not generated, not kept here.
```

```text
APIARY_SIGNING_SECRET is set in the environment, which wins; the file keeps its value.
```

When it cannot write, it exits non-zero, and nothing that depends on it starts:

```text
Cannot write /var/lib/apiary/keys: Permission denied. The volume keys has to be writable by the user 65532.
```

The release reads the file at boot, from the directory `APIARY_KEYS_DIR` names, which the
image sets to `/var/lib/apiary/keys`, for each of the four names the environment does not
set: the environment always wins. The two 32-byte keys may be in base64 (44 characters)
or in hex (64 characters, either case); both are decoded to the same bytes.

Keep a copy of the keys apart from the database backups ([Backup and restore](backup.md)).
`docker compose down --volumes` deletes the volume `keys` with the database's: with the
bundled Postgres the two go together. With an external Postgres, a start on a new volume
generates new keys against the old database, and the key check below stops it.

**The key check at boot.** At its first boot the instance records a check value of
`APIARY_ENCRYPTION_SECRET`, which tells nothing of the secret, and the fingerprint of its
signing key, in a row of `instance_settings`. At every boot, once the migrations
have run and before it serves, it compares both with the keys it runs with; before it
records the check value on a database that already holds data, the oldest row made under
an `APIARY_ENCRYPTION_SECRET` must have been made under this one, so a wrong secret is
not recorded as the right one. A boot with another `APIARY_ENCRYPTION_SECRET` stops, and
the log says first:

```text
APIARY_ENCRYPTION_SECRET is not the one this instance first started with.
```

and then to put back the value kept with your backups. A boot with another
`APIARY_SIGNING_SECRET` stops with both fingerprints, which are public: they are what
every machine pins.

```text
APIARY_SIGNING_SECRET is not the one this instance's machines pinned: its key's fingerprint is <new>, the pinned one is <recorded>.
Put back the value kept with your backups. To change it on purpose, and pin every machine again, set APIARY_ACCEPT_SIGNING_FINGERPRINT=<new> and start Qory Apiary again.
```

To change the signing key on purpose, which means pinning every machine again, set
`APIARY_ACCEPT_SIGNING_FINGERPRINT` to the new key's fingerprint, the `<new>` the message
names. With `compose.yaml`, put it in `.env`, then:

```sh
docker compose up -d
```

The boot records the new key's fingerprint as the instance's, says so in the log, and
starts:

```text
The signing key with fingerprint <new> is now the instance's. Pin it on every machine again.
```

Any other value changes nothing, and the boot stops as before. The variable names one key,
so it needs no reset: left set, it matches the key it named, and should the key change
again, the boot stops again with the next fingerprint. Taking the line out of `.env` later
is tidy, not required. The boot reads it only once `APIARY_ENCRYPTION_SECRET` is the one
the instance first started with. `APIARY_ENCRYPTION_SECRET` has no such variable: it never
changes once an access key exists.

### Public address and port

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `PUBLIC_URL` | required | The address people and machines use to reach this instance, `https://qory.example`, or `http://localhost:4100` for a trial on one machine. `http` or `https`, a host and optionally a port, and nothing after: a path, a query or a user is refused at boot, because Forager refuses a server URL that has one. It decides the links in emails, the discovery document and whether plain HTTP is redirected. Forager accepts plain `http` only to an address of the machine it runs on, so for other machines the public URL is `https`. |
| `PHX_HOST` | none | Read only when `PUBLIC_URL` is not set: the public address is then `https://` and this host. `.env.example` does not list it; set `PUBLIC_URL`. |
| `PORT` | `4100` | The port the release listens on inside the container. An integer. `compose.yaml` publishes 4100, on `127.0.0.1`, so change both or neither. |
| `PHX_SERVER` | set by `bin/server` | Any value makes the release serve HTTP. `bin/server` sets it; whoever starts `bin/apiary start` directly sets it too. |

```text
environment variable PUBLIC_URL is missing.
It is the address of this instance, for example: https://qory.example
```

```text
environment variable PUBLIC_URL must start with http:// or https://.
For example: https://qory.example
```

```text
environment variable PUBLIC_URL has no host.
For example: https://qory.example
```

```text
environment variable PUBLIC_URL must be a scheme and a host, with a port when it has one,
and nothing after: no path, no query. Forager refuses a server URL that has more.
For example: https://qory.example
```

### Mail

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `SMTP_RELAY` | none | The host of the SMTP relay. Empty counts as not set. Not set, and with no other mail settings, the release sends no email, and says so in one line of its log at each start, at level `info`. |
| `SMTP_PORT` | `587` | The relay's port. An integer. `465` means implicit TLS on connect; any other port uses STARTTLS as `SMTP_TLS` says. TLS checks the relay's certificate against the system's certificate authorities and the relay's host name; a relay given as an IP address needs a certificate that names that address. |
| `SMTP_USERNAME` | none | The relay's user. Not set, or left empty as `.env.example` has it, means no authentication; set means the release always authenticates. |
| `SMTP_PASSWORD` | none | The relay's password. |
| `SMTP_TLS` | `always` | The STARTTLS policy: `always`, `if_available` or `never`. Not read on port 465. `if_available` sends in plain text when the relay offers no STARTTLS, which anyone on the way can hide, and `never` always does, `SMTP_PASSWORD` included: with a username, use `always` or port 465. |
| `MAIL_FROM` | `qory@` and the host of `PUBLIC_URL` | The sender address of every email. |

An instance admin can set mail in **Instance settings › Mail** instead: the relay, its
port, TLS, username and password, and the sender, kept in the database with the password
encrypted under a key derived from `APIARY_ENCRYPTION_SECRET`. With a username, TLS is
**Always**, but on port 465. The page asks for a recent sign-in, as **Account** settings
do. Saving sends a test link to that admin, and mail from those settings is on once they
follow it, signed in as themselves. With `SMTP_RELAY` set, these variables win whole, and
that page shows them read only.

**Logging in.** Without mail, the log-in page asks for the email address and the
password, and says to ask an admin of the instance for a password link when the password
is forgotten. With mail, it emails a log-in link by default, which works once, for 15
minutes; **Use a password instead** asks for the password of an account that has one, and
there **Email me a link** sends a log-in link to the address typed.

Without mail, the sign-up page asks for a password, 12 to 72 characters, and signs the
person in as soon as the account is made. An invited person's address is the invitation's
and cannot be changed there. Such an account is unconfirmed: the first log-in link it
follows, once mail is set, confirms its address and removes the password set before,
which can be set again in **Account** settings, and signs the account out everywhere
else. Until then, **Account** settings do not change the email address, since a link sent
to the new address confirms it.

**A forgotten password, without mail.** An instance admin opens **People** in the
instance's organisation's settings and, in the ⋯ menu of the person's row, selects
**Make a password link**. It needs a recent sign-in: an admin who signed in more than 20
minutes ago logs in again first. The page shows the link once,
to copy and send to the person; it works once, for 24 hours, and a new one ends the one
before; once mail is set, by **Instance settings › Mail** or a start with `SMTP_RELAY`,
every such link ends. Following it, the person sets a new password, and every session of
the account ends. Each link is an entry in the organisation's activity. Once mail is set,
the menu has no such item: the person asks for
a log-in link on the log-in page. Whoever has a shell on the release prints such a link,
mail or not, for an hour:

```sh
bin/apiary eval 'Apiary.Release.password_link("dana@example.com")'
```

It prints the link and until when it works, and never the address. Whoever has the link
may set the account's password, so send it to that person alone.

```text
environment variable SMTP_TLS must be always, if_available or never
```

### Clustering

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `DNS_CLUSTER_QUERY` | none | A DNS name whose A and AAAA records list the other nodes to cluster with. Not set means one node, with Erlang distribution off. |
| `RELEASE_COOKIE` | required with `DNS_CLUSTER_QUERY` | The secret the nodes connect with: a long random value, the same on every node. With `DNS_CLUSTER_QUERY` set and no `RELEASE_COOKIE`, Qory Apiary stops at start. The release writes it to a file only the release user can read, in a new directory under `RELEASE_TMP`, and never puts it on a command line. Use printable ASCII on one line only, such as the output of `openssl rand -base64 32`. Every release command but `version`, `bin/migrate` included, writes there, so `RELEASE_TMP` (by default `tmp` in the release) has to be writable by the release user. |
| `RELEASE_NODE` | `apiary@` and the first IPv4 address, other than a loopback address, that the container's host name resolves to | The node's name, read only with `DNS_CLUSTER_QUERY`. Set it to `apiary@<address>` when the other nodes reach this one at another address. |

### Features

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `QORY_FEATURES` | none | The features this instance has: `all`; `all-` followed by the features to leave out, separated by commas; or the features to turn on, separated by commas. If it is set and not empty, its features apply and **Instance settings › Features** is read only. If the server's config turns on `feature_visibility`, that feature also applies as if `QORY_FEATURES` listed it. If it is not set or is empty, the features saved on that page apply. |

An instance admin turns features on and off in **Instance settings › Features**. **Save**
takes effect at once on every node, with no restart. A run that is already running
finishes with the features it started with; queued and new runs take the saved features
when they start.

The features in force come from the first of these that is there:

1. `QORY_FEATURES`, if it is set and not empty. Each start of Qory Apiary also saves these
   features, so the instance keeps them after you remove the variable, and you then change
   them on the page.
2. The features saved in **Instance settings › Features**.
3. The defaults: every feature but `registry` and the ones marked off by default below.
   `registry` is on where `QORY_REGISTRY` is set.

A feature that a later release adds starts at its default, even on an instance whose
features were saved: on, or off for a feature that is off by default.

`observability` is on whatever `QORY_FEATURES` or the saved features say. A saved feature
that this release does not have is skipped, with this log line:

```text
Features: skipped the saved feature <name>, which this release does not have.
```

- `observability`: the record, the runs with their terminals and timelines, the
  connections, and retention. Every instance has it.
<!-- feature: security -->
- `security`: the security policy, and the run configuration served to gateways. Needs
  `observability`.
<!-- /feature -->
<!-- feature: secrets -->
- `secrets`: stored secrets and variables, and the organisation's integrations. Needs
  `security`.
<!-- /feature -->
<!-- feature: security -->
- `path_rules`: the Paths field of a policy rule's form. Needs `security`.
<!-- /feature -->
<!-- feature: factory -->
- `factory`: the work items of a workspace and what they are taken in from: the adapters'
  steps of the instance's set-up, every step of the workspace set-up but **Name**, the
  test run among them, model providers and model, and workflow. Needs
  `observability`, `security` and `secrets`.
<!-- /feature -->
<!-- feature: security -->
- `registry`: the private image registry's tokens and each run's registry credential. If
  it is on and `QORY_REGISTRY` is not set, the boot stops. Needs `security`.
<!-- /feature -->
<!-- feature: factory -->
- `model_proxies`: the model providers whose description lists no models, such as
  LiteLLM, in the lists where you choose a provider. Off by default. Needs
  `observability`, `security`, `secrets` and `factory`.
<!-- /feature -->
<!-- feature: workflow_model -->
- `workflow_model`: changes to the process of each workspace, its stages in order, each
  with its workflows and its gate. Owners and admins save numbered versions, and trial
  versions that they pick for chosen runs. With the switch off, each workspace
  keeps version 1 of its process, a copy of its type's default. Needs
  `observability`, `security`, `secrets` and `factory`.
<!-- /feature -->
<!-- feature: managed_organisations -->
- `managed_organisations`: operators, and the workspaces of other organisations they
  operate. Needs `observability`.
<!-- /feature -->
<!-- feature: organisation_policy -->
- `organisation_policy`: the organisation's policy above its workspaces' security policy:
  its host rules, the mode floor and the switch. Needs `security`.
<!-- /feature -->
<!-- feature: organisation_variables -->
- `organisation_variables`: the organisation's secrets, beside each workspace's secrets,
  and the organisation's variables, which every workspace inherits, above each
  workspace's variables. Needs `security` and `secrets`.
<!-- /feature -->
- `feature_visibility`: what a person is shown depends on who they are, not only on the
  organisation they are in. It can also show more than the organisation has: an instance
  admin sees every feature. Off by default. Needs
  `observability`.

A feature that is off is absent, not disabled: its pages answer not found, the console and
the discovery document leave it out, and the documentation at `/docs` does not describe
it.

An organisation has the features the instance has, except those that an instance admin
takes away from it with [**Features**](admin.md#features) under **Instance settings ›
Organisations**. Its workspaces have the organisation's features. A feature
taken away is hidden from the organisation's people; its machines and runs keep every
feature the instance has. The instance owner, the organisation created with the set-up link
([Sign-up and invitations](#sign-up-and-invitations)), has every feature the instance has.
<!-- feature: managed_organisations -->
Of the features that can be granted, an operator other than the instance owner has only
those granted to it ([Operators](operators.md)).
<!-- /feature -->

An instance with the record alone:

```sh
QORY_FEATURES=observability
```
<!-- feature: security -->

The record and the security policy, and nothing else:

```sh
QORY_FEATURES=observability,security
```
<!-- /feature -->
<!-- feature: factory -->

The work items and their set-up, with the features they need:

```sh
QORY_FEATURES=observability,security,secrets,factory
```
<!-- /feature -->
<!-- feature: workflow_model -->

Every feature but changes to the process:

```sh
QORY_FEATURES=all-workflow_model
```
<!-- /feature -->

The two forms differ when an upgrade brings a feature. `all` and `all-…` switch it on with
the upgrade; a list leaves it off until you add it to the list.

Every feature in this list is on by default, unless its entry has a condition.

The value is read once, at boot. A name that is not a feature, or a feature without one it
needs, stops the boot:

```text
environment variable QORY_FEATURES is not valid: unknown feature obsevability; the Install guide at /docs lists the features.
Remove it to use the saved features, set it to all, or name the features, for example:
QORY_FEATURES=observability
```

Every instance has the whole database schema whatever its features, so nothing is
migrated.

<!-- feature: factory -->
### Instance pool and gateway

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `QORY_INSTALLED_POOL` | none | The name of the instance's pool: a lower-case letter, then lower-case letters, digits and hyphens, 32 characters at most. Not set, or empty, declares none. |
| `QORY_INSTALLED_GATEWAY` | none | The name of the instance's gateway, by the same rule. Not set, or empty, declares none. |
| `QORY_INSTALLED_GATEWAY_URL` | required with `QORY_INSTALLED_GATEWAY` | The address pools reach the gateway at: `https://`, a host, and a port if needed, nothing more. Set without `QORY_INSTALLED_GATEWAY`, it stops the boot. |

The instance's pool and gateway run beside Qory Apiary, with no organisation and no
workspace; `compose.yaml` runs neither. Once the instance is set up, Qory Apiary adds each
one declared and, while it has no key in use, writes a one-time code for it to
`<name>/code` in `QORY_ENROLMENT_DIR`, `/run/qory/enrolment` when not set. The pool or
the gateway makes its key from that code: no person runs a command for them. The pool
takes the runs of every workspace with no pool in use, and the gateway serves every
organisation.

For a workspace with no pool in use, the set-up's step **Machines** shows the instance's
pool as ready once the pool and the gateway each have a key in use. An instance admin
checks them in **Instance settings › Pool and gateway**: each is ready when **State**
shows **Running** or **Last seen**. If one shows
**Never seen**, open the logs of the pool and the gateway on the instance's host.

The variables are read at boot. A malformed value, the same name for the pool and the
gateway, a name that an adapter installed with Qory Apiary has, or a pool or gateway
declared on an instance without `factory`, stops the boot.
<!-- /feature -->

<!-- feature: factory -->
### Adapter calls

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `SSL_CERT_FILE` | none | A PEM file of CA certificates that adapter calls trust in addition to the operating system's certificate authorities. Not set, or empty, adds none. |

Set `SSL_CERT_FILE` when your adapters run behind a reverse proxy whose certificate a
private certificate authority signed: mount the authority's certificate into the
container and set the variable to its path. Point it at a bundle that also contains the
operating system's certificate authorities: other tools in the container, such as curl,
read SSL_CERT_FILE as their only bundle. Adapter calls still check the adapter's
certificate against the trusted authorities and against the adapter's host name. Qory
Apiary reads the file at boot, so a change takes a restart. A file that is missing, or
contains no PEM certificate, stops the boot:

```text
Set SSL_CERT_FILE to a PEM file of CA certificates, or unset it. Reading /certs/ca.pem failed: no such file or directory.
Adapter calls trust the operating system's certificate authorities and every certificate in that file.
```
<!-- /feature -->

### Audit trail

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `AUDIT_RETENTION_DAYS` | `90` | How many days the audit trail keeps an entry: a whole number from `30` to `90`. Not set, or empty, is the value saved in **Instance settings › Configuration**, else `90`. |
| `AUDIT_ADDRESS_RETENTION_DAYS` | `90` | How many days an entry keeps the address and the client (the browser's user agent) it came from, after which they are cleared and the rest of the entry stays: a whole number from `1` to the value of `AUDIT_RETENTION_DAYS`. Not set, or empty, is the value saved in **Instance settings › Configuration**, else `90`; either way never longer than the entries are kept. |
| `TRUSTED_PROXIES` | none | The reverse proxies whose `X-Forwarded-For` gives the address a change came from, and the address the limits on signing in count by: addresses or CIDR ranges, separated by commas ([TLS and the reverse proxy](#tls-and-the-reverse-proxy)). Not set, or empty, trusts none. An entry that is neither, or a range of every address (a prefix of `0`), stops the boot. |

Every change made to what an organisation holds leaves an entry in its audit trail, which
its owners and admins read on its Audit log page, `/:org/audit-log`, in the organisation's sidebar: who made it (a person, an access
key, or Qory Apiary itself, for its scheduled jobs), when, from which address and client, and
what it changed. An entry never holds a secret, nor a person's name or email address: it
names a person by their account, and the page looks the address up when it shows it.
<!-- feature: security -->
The security policy's history is part of the trail.
<!-- /feature -->

Once a day, at 02:40 UTC, a job deletes every organisation's entries older than the
trail's period, and each deletion is itself an entry. The address and the client are
personal data, kept no longer than the entry and for less if you choose: the same job
clears them from the entries older than their period, 90 days unless set, and leaves the
rest of each entry for the trail's period. The clearing writes no separate entry; a
deletion's entry says how many it cleared beside. A variable set outside the bounds stops
the boot:

```text
environment variable AUDIT_RETENTION_DAYS is not valid: it is a number of days from 30 to 90, got: "365"; 90 days is the most Qory Apiary keeps.
Leave it unset for 90 days, or set it, for example:
AUDIT_RETENTION_DAYS=60
```

An `AUDIT_ADDRESS_RETENTION_DAYS` longer than `AUDIT_RETENTION_DAYS` stops the boot too,
since an address is not kept longer than its entry. An instance admin sets both periods
in **Instance settings › Configuration**, under Retention, after a recent sign-in; a
variable that is set wins, and the page shows it read only. Wherever each period comes
from, an address is not kept longer than its entry. The variables are read at boot, so a
change to them takes a restart; a change on the page applies from the next day's job. A
shorter period deletes or clears what it no longer keeps at the next day's job; setting it
longer again does not bring it back.

<!-- feature: secrets -->
### Integrations

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `INTEGRATION_URL_SOURCES` | `true` | Whether an integration may be added from an https address of its `description.json`: `true`, `1` or `yes`, or `false`, `0` or `no`. Not set, or empty, is `true`. Any other value stops the boot. |

When an organisation adds an integration from a release, Qory Apiary reads the release's
`description.json` and `checksums.txt` from the forge or the address it names. A release
is on `github.com`, `gitlab.com` or `codeberg.org`, found by the repository's path and
the version at the download address that forge gives it (on GitLab, the API's download
route, `/api/v4/projects/…/releases/…/downloads/…`, which redirects to where the
release's link points), or at an https address of its `description.json`. A repository
on any other host is refused: self-hosted forges are not supported.

Qory Apiary connects only to public addresses: it resolves the host, refuses the fetch when any
address is private, loopback, link-local or a cloud metadata address, and connects to the
address it checked, each redirect checked again, at most five, within 15 seconds and
1 MiB. This holds for every host, and no setting allows a private address. A fetch that
fails says only that it failed; the reason is in the log, with the address it was
fetching.

An address of a `description.json` may be on any host, so an instance open to people you
do not know, such as a cloud service, sets `INTEGRATION_URL_SOURCES=false`: integrations
are then added from forges' releases alone. A workspace that asks for one from an address
is told so, and a release already asked for from an address is not fetched, nor added.
Even so, Qory Apiary follows a forge release's download links where they lead, to any public
https host: on GitLab a release's links, and on Codeberg its attachments, may be addresses
the release's author chose.

Qory Apiary fetches every release without a secret, as anyone could: no request carries a
token, so private releases are not supported.

The value is read at boot, so a change takes a restart. A release asked for from an
address once `INTEGRATION_URL_SOURCES` is off is not fetched; it fails with
`integration_source_refused`, and a release found before is not added.
<!-- /feature -->
<!-- feature: factory -->

Qory Apiary reads a public harness repository from its host over HTTPS, from public
addresses only. Allow the Qory Apiary server outbound HTTPS to each host your harnesses
use, such as `github.com:443`.
<!-- /feature -->
<!-- feature: factory -->

### The Qory harness

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `QORY_HARNESS_URL` | `https://github.com/qoryai/harness` | The https address of the Qory harness's git repository, which a workspace of a Qory type starts with. Its host must serve it to anyone. Not set, or empty, is the default. |
| `QORY_BUILTIN_HARNESS_URL` | `https://github.com/qoryai/qory` | The https address of the git repository of the built-in harness, whose `examples/hello` on `main` the run of a test work item composes. Its host must serve it to anyone. Not set, or empty, is the default. |

The Qory Apiary release contains no copy of the Qory harness. Qory Apiary reads the
repository over git's HTTPS protocol, as `git ls-remote` and `git fetch` read it, from
public addresses only:

- At boot and every 5 minutes, it reads the newest commit of `main`, and of each branch
  that a workspace's harness settings follow, and keeps that commit's files in the
  database. The pages read only the kept files, so a restart or an outage of the host
  leaves them as they were.
- A new workspace reads `main`. If the read fails, the workspace is not made.
- After a run on the Qory harness is queued, Qory Apiary reads the harness once. If the
  host is out of reach or returns `502`, `503` or `504`, the read runs again after 10 s
  and after 30 s, and the third failure ends the run before it starts. Any other failure
  ends the run at once.
- When a machine claims a run of a workspace on the Qory harness, Qory Apiary reads the
  commit that the branch, tag or commit in the workspace's harness settings is at, and
  the machine composes the harness at that commit. With none set, the branch is `main`.
  The run of a test work item reads `main` of `QORY_BUILTIN_HARNESS_URL` the same way.
  A run at a full commit id makes no read at claim.
  - If the branch, tag or commit does not exist, the run ends before it starts.
  - If the read times out, finds no address or connection, or the host returns `429`,
    `500`, `502`, `503` or `504`, the run stays queued, and it ends if the reads still
    fail 10 minutes after the first failure.
  - If the read fails for another cause, the run ends before it starts.

Allow the Qory Apiary server outbound HTTPS to the hosts of both repositories. The values
are read at boot, so a change takes a restart. After a change of `QORY_HARNESS_URL`, the
saved harness settings read the new address too.
<!-- /feature -->
<!-- feature: factory, secrets -->

### The list of models

Qory Apiary reads the models of each model provider from `https://models.dev/api.json` once
a day, for the **Model** fields. Allow the Qory Apiary server outbound HTTPS to
`models.dev:443`. Without that access, or when a download fails, it keeps the list it has;
a new instance starts with the list in its release.
<!-- /feature -->

### Sign-up and invitations

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `INVITATIONS_PER_DAY` | `20` | How many invitations the organisation makes in 24 hours, emailed or copied: a whole number from `1`. Not set, or empty, is the value saved in **Instance settings › Configuration**, else `20`. |

A new instance is set up with its **set-up link**
([Set up a new instance](#set-up-a-new-instance)): the person who opens it creates the
instance's organisation and is its owner, then creates its workspace on the kind cards of
the organisation's overview. An owner adds more workspaces ([Workspaces and deleting an
organisation](organisations.md)), and an instance admin more organisations ([Instance
admins](admin.md#instance-settings)).
The organisation is the instance owner, and its owners are the instance's **instance
admins** ([The instance admins](#the-instance-admins)); to everyone in it, it is an
organisation like any other. Until the link is used nobody signs up: the sign-up and
log-in pages show "This Qory Apiary is not set up yet: use the set-up link from its
install."

After it, nobody signs up without an invitation: the sign-up page shows that sign-up is by
invitation, and the landing and log-in pages offer none. People join through an invitation
from an owner or an admin of the organisation, sent from its **People** page. Someone with
an invitation signs up without being asked for an organisation's name, and joins the
organisation.

An invitation is an email address and nothing else: the invited person joins as a member,
and an owner makes them an admin or an owner afterwards. The email names the organisation
only inside a sentence the instance writes, never in its subject or as a heading, and does
not name the person who sent it; only someone whose account is confirmed can send one. The
organisation's name cannot hold a web address (`://` or `www.`), quotation marks other
than an apostrophe, straight or curly, control characters or invisible Unicode characters;
a name like `Acme.io` or `Dana’s` is fine, though a mail client may turn a bare domain into
a link. Once the organisation has made as many invitations in the last 24 hours as the
instance allows a day, whoever makes the next is told so, and it makes no more until the oldest of them is
a day old; an invitation that was accepted, revoked or deleted since still counts, and one
whose email could not be delivered does not. Every invitation tried, delivered or not, counts against three times
that number, so the organisation cannot keep sending to addresses that bounce.

Without mail, nothing is sent: the invite page shows the invitation's link once, for
whoever invites to copy and send themselves, and their account need not be confirmed.
Only the link's hash is kept, so it cannot be shown again; **Make a new link** on the
pending invitation makes another, which works for seven days again, and the old one stops
working at once. A link copied, and each new link made, count against
that number as an emailed invitation does.

An instance admin sets the number in **Instance settings › Configuration**, under
Invitations, after a recent sign-in, and it applies at once. With `INVITATIONS_PER_DAY`
set, the variable wins, and the page shows it read only.

A value of `INVITATIONS_PER_DAY` it does not accept stops the boot:

```text
environment variable INVITATIONS_PER_DAY is not valid: it is a whole number of invitations from 1, got: "0".
Leave it unset for 20 a day, or set it, for example:
INVITATIONS_PER_DAY=50
```

### Support address

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `SUPPORT_ADDRESS` | none | Where “Contact support” leads for people in an organisation: an https address, such as `https://help.example.com`, or an email address, such as `support@example.com`. Not set, or empty, is the address saved in **Instance settings › General**, else none. |

An instance admin sets the address in **Instance settings › General**, under Support, and
it applies at once. Every “Contact support” on the pages and in the emails people in an
organisation read then links to it: an email address opens their mail program. With no
address, “Contact support” shows as plain text, with no link and no address beside it. With
`SUPPORT_ADDRESS` set, the variable wins, and General and **Instance settings ›
Configuration** show it read only. Each change on General is an entry in the activity of
the instance's organisation.

A value of `SUPPORT_ADDRESS` that is neither an https address nor an email address stops
the boot:

```text
Set SUPPORT_ADDRESS to an https address or an email address, or leave it unset: it is neither an https address nor an email address. For example:
SUPPORT_ADDRESS=https://help.example.com
SUPPORT_ADDRESS=support@example.com
```

### Last backup

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `QORY_LAST_BACKUP_FILE` | none | The path of a file with the time of the last good backup: one line in UTC, such as `2026-12-27T02:14:05Z`. |

Let your backup write the file after each good backup:

```sh
date -u +%Y-%m-%dT%H:%M:%SZ > /var/backups/qory/last-backup
```

When that time is more than 48 hours ago, **Instance settings › General** shows the date
of the last backup. It shows nothing for a newer backup, or when the file is missing,
empty or has no such time. With `compose.yaml`, mount the file's folder into the service
`apiary` with a `compose.override.yaml`, and set the path inside the container.

### Deletion

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `DELETION_GRACE_DAYS` | `30` | How many days a deleted workspace or organisation is kept, and can be restored, before it is purged: a whole number from `1` to `90`. Not set, or empty, is the value saved in **Instance settings › Configuration**, else `30`. |

The instance's organisation is not deleted, since its owners run the instance, and neither
is its only workspace: the organisation's settings say so.
`DELETION_GRACE_DAYS` is checked at boot all the same, and a value outside the bounds
stops the boot:

```text
environment variable DELETION_GRACE_DAYS is not valid: it is a number of days from 1 to 90, got: "0".
Leave it unset for 30 days, or set it, for example:
DELETION_GRACE_DAYS=14
```

An instance admin sets the grace period in **Instance settings › Configuration**, under
Deletion, after a recent sign-in. With `DELETION_GRACE_DAYS` set, the variable wins, and
the page shows it read only. A change applies to what is deleted after it; what is already
deleted keeps its purge date.

A person deletes their account on **Account settings**; it is deleted at once, and its
row stays without the address, the password or the preferences, so what the person did
keeps naming them, as "Former member". Invitations are deleted when they are accepted,
and 30 days after they expired. One command, for whoever runs the instance with a shell on
the release, answers a request made in writing:

```sh
bin/apiary eval 'Apiary.Release.delete_account("dana@example.com")'
```

It deletes an account by its address, as the person would, and refuses while the person is
the organisation's only owner: make another member an owner first.

### Set up a new instance

Until it is set up, every start of a new instance writes one line to its log, the same
link every time:

```text
Set up Qory Apiary at https://qory.example.com/setup/<code>.
```

With `compose.yaml`, `docker compose logs apiary | grep 'Set up Qory Apiary'` finds it:
the log is one JSON object per line ([Logs](#logs)), and the sentence above is the line's
`message`. Open the link. Its page, **Set up Qory Apiary**, has the fields **Email**,
**Password**, **Confirm password** and **Organisation name**. **Set up** creates the
instance's organisation and your account as its owner, an instance admin, and signs you
in. It creates no workspace.

The set-up has two progresses. The instance's progress, set up once by an instance
admin, is **Your account** and the steps under **Connect Qory Apiary**. Each of its
pages lists those steps, with a mark on each step done and **Skipped** under each step
skipped. On a window narrower than 1280 px, the list is a bar with **Step 2 of 3** and
**All steps**, which opens the list, counted from step 1. Once you are signed in, each
step done or skipped is a link to that step where it has a page; **Your account** is
not. The organisation's progress sets up a workspace, from its step **Name**. With the
`factory` feature, the group **Set up** at the top of the workspace's sidebar lists its
steps, with a check mark on each one done. **Back**, at the foot of a step's form, opens
the step before it in the same progress, so the first step with a page in each progress
has no **Back**. A step you open again shows what you saved there, and you can change
it. The step **Name**, opened again, shows the workspace's name, which an owner or admin
can change, and its type, which can't be changed. A column headed “About” and the
step's topic, such as **About mail**, beside the form or under it on a window narrower
than 1024 px, shows what the step does.
Two pages come after the set-up link's page:

1. **Connect Qory Apiary**, at `/instance/set-up`, has a **Mail** step at
   `/instance/set-up?step=mail`, with the form of **Instance settings › Mail**. **Save
   and send a test** saves the mail server and emails you a test link; mail turns on
   when you follow that link while signed in. **Skip** leaves mail for later. Where the
   server's environment sets mail (`SMTP_RELAY`), the page has no **Mail** step, because
   there is nothing to configure. Until an instance admin finishes or skips the page's
   last step, each sign-in of an instance admin opens this page first. Where the page has
   no step, the set-up link's page leads to the organisation's overview.
2. **The organisation's overview**, at `/<organisation>`, creates the organisation's
   workspace. Under **What will your first workspace do?**, it shows one card for each
   type of workspace: **Software factory**, where agents change code in your
   repositories. Select the card, then **Create workspace** on its page. It creates the
   workspace, named after the type: *Software factory*, at `/acme/software-factory` for an
   organisation named `Acme`. The type can't be changed after. **Create workspace** then
   opens the workspace's step **Name**: keep the name or type another, such as `Main`, and select **Save and next**.
   The workspace's address follows its name, so `Main` moves it to `/acme/main`, and the
   step opens the workspace's overview there. Until the workspace exists, a sign-in of a
   member of the organisation opens the overview, and only an owner creates the
   workspace; anyone else sees "An owner of Acme creates the first workspace." If
   another owner creates the workspace while the page is open, the overview lists it
   without a reload.

<!-- feature: factory -->
With the `factory` feature, both pages have more steps:

- **Connect Qory Apiary** has one step for each adapter that **Instance settings ›
  Adapters** lists, at `/instance/set-up?step=<adapter id>`, then **Mail** where the page
  has that step. An adapter's step shows **State:** with **Set up** or **Not set up**.
  While **Set up** shows, the column **About adapters** lists, under **In the new tab**,
  the adapter's steps for its set-up, where the adapter has some. Select **Set up**: the
  adapter's set-up page opens in a new tab. Follow those steps there. Back on the set-up
  page, once the state shows **Set up**, select **Continue**. The step of an adapter
  without a key in use, or of one that has not sent the address where it is set up, shows
  what to do in place of **Set up**. **Skip**, on a step that is not set up, leaves that
  connection for later, in **Instance settings**.
- **The workspace set-up** has 7 steps, each a page of the workspace once it exists, at
  `/<organisation>/<workspace>/set-up/<step>`, such as `/acme/main/set-up/sources`:
  **Name**, **Work sources**, **Destinations**, **Model**, **Harness**, **Machines** and
  **Test run**. The group **Set up** at the top of the workspace's sidebar lists them,
  with a check mark on each step done, and they open in any order. **Save and next** on
  **Name**, and **Continue** on the other steps, open the next step.
  - **Work sources** and **Destinations** show a card for each account that the
    organisation's connections reach, such as “GitHub · acme”, with **Choose**. To
    connect an adapter, select **Connect** beside it on the step, or, once one is
    connected, on the page that **Connect another source**, or **Connect another
    destination**, opens, and follow the steps that the column **About work sources**, or
    **About destinations**, lists under its name. **Back** returns to the step.
    **Choose** opens the account's collections: choose **All repositories, including
    new ones**, in the adapter's word
    for its collections, or **Only selected** and tick them, then **Save**. All also
    assigns to the workspace each collection that the adapter lists for the account
    later. A new collection joins a workspace only through All or a tick, also in an
    organisation with one workspace. A connection to an adapter serves every workspace of the
    organisation. **Skip** leaves the step for later: connect in **Organisation settings
    › Integrations**, and choose in **Workspace settings › Work sources** and
    **› Destinations**, which show the same cards and chooser. Only owners and admins
    connect an adapter and choose.
  - On **Model** you choose a model provider's key, the runtime and the workspace's
    default model. A key added there is a secret of the workspace, which **Workspace
    settings › Secrets and variables** lists. Only owners and admins add a model key.
  - On **Harness** you choose the harness of the workspace's runs, and a stack for each
    repository that needs another. On **Machines** you choose the instance's pool or a
    pool for the workspace, and for a pool of the workspace you get the command that
    enrols a machine in it. On **Test run** you run a test.

  A workspace added later goes through the same 7 steps. There, **Model** and
  **Harness** list first the model keys and the harness that the organisation shares
  with the setting “Available to every workspace in Acme”, under **Shared in Acme**,
  each marked **every workspace**: choose one to reuse it.

  [Set up Main and run the test](quickstart.md#8-set-up-main-and-run-the-test) has the
  steps. Until the test run passes, Main's overview lists the steps, with **Continue**
  to the first step that is not done.
<!-- /feature -->

The code is 32 random bytes, kept in the database until it is used; it does
not expire before, and it works once: after it, any set-up link shows "This Qory Apiary is
already set up." and leads to the log-in page. Anyone who can read the log can use the
link before you do, so open it as soon as the instance is up. On an instance that is set
up, a restored one included, a start writes no such line. The address in the link is the
instance's address (`PUBLIC_URL`).

**A set-up code that your install makes.** An install that prints the set-up link itself
gives Qory Apiary the hash of its code, and the link never appears in the log.

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `QORY_SETUP_CODE_SHA256` | none | The SHA-256 of the set-up code: 64 hexadecimal characters, in either case. When it is not set, or empty, Qory Apiary makes the code and writes the set-up link to its log. |

Make the code from 32 random bytes, in base64url without padding, 43 characters, as Qory
Apiary makes it, then its hash:

```sh
code=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=')
printf %s "$code" | sha256sum | cut -d ' ' -f 1
```

On macOS, use `shasum -a 256` in place of `sha256sum`.

Set `QORY_SETUP_CODE_SHA256` to the hash, and give the link
`https://qory.example.com/setup/<code>`, on your `PUBLIC_URL`, to the person who sets the
instance up. Qory Apiary cannot check how the code was made: take its 32 bytes from a
random source, as `openssl rand` does. Qory Apiary accepts only a code of 43 base64url
characters.

With the variable set, a start makes, stores and logs no code. It also removes a code that
an earlier start stored, so a link already in the log works no more. Until the instance is
set up, every start logs:

```text
Qory Apiary is not set up yet. Open the set-up link that your install printed; this log does not show it.
```

The link works once, as a logged link does. Once the instance is set up, by the link or
by `Apiary.Release.grant_instance_admin/2`, Qory Apiary keeps the code's hash and refuses
the same code, also after the instance's organisation is purged. A start after that purge,
with the same hash set, logs:

```text
Set QORY_SETUP_CODE_SHA256 to the hash of a new set-up code, or unset it to get a set-up link in this log. The code it gives has set up this instance before.
```

An empty or blank value of `QORY_SETUP_CODE_SHA256` counts as unset. Any other value that
is not 64 hexadecimal characters, with whitespace around them ignored, stops the boot:

```text
Set QORY_SETUP_CODE_SHA256 to 64 hexadecimal characters, the SHA-256 of the set-up code, or leave it unset. The value set is not that.
```

### The instance admins

The instance admins are the owners of the instance's organisation, the one its set-up
created. Inside the organisation they act at their level, as any owner does. Two
commands, for whoever has a shell on the release, make an account one and take it away,
for an install that is scripted and for recovery when no admin is left:

```sh
bin/apiary eval 'Apiary.Release.grant_instance_admin("dana@example.com")'
bin/apiary eval 'Apiary.Release.revoke_instance_admin("dana@example.com")'
```

**Set up a new instance from a shell** with the first command too, in place of the
set-up link, given the name of your organisation:

```sh
bin/apiary eval 'Apiary.Release.grant_instance_admin("dana@example.com", "Acme")'
```

On an instance that is not set up, it sets it up: it creates the organisation and
the account as its owner, with no workspace, makes the set-up link work no more, and
emails the account its log-in link. As after the set-up link, the owner creates the first
workspace on the kind cards of the organisation's overview.
Without the name it is refused and says so. Should the email not go out, the instance is
set up all the same, and the command says to ask for a link at `/users/log-in` once the
mail settings work; it never prints the address or the link. Without mail it prints a
password link for the account instead, which works once, for an hour, and never the
address: open it to set your password. Should the set-up link be used a moment before,
the command does what it does on any instance.

Otherwise the first command makes the account an owner of the instance's organisation,
adding it to the organisation when it is not there yet; the account must exist, so the
person signs up with an invitation first. The second makes an instance admin a member of
the organisation: they stay in it, where an owner removes them if they should leave. It
refuses the last instance admin: grant another first. Each is an entry in the
organisation's activity, by Qory Apiary rather than by a person.

**Suspending** a member pauses and removes nothing, and **Activate** undoes it; each is an
entry in the activity. On the organisation's **People** page an owner suspends an admin or
a member, and an admin a member, and nobody suspends themselves. A suspended person acts in
the organisation no more, and is told so when they open it, until they are activated; their
open pages follow. **The access keys they added keep working**: an access key belongs to
its machine or pool, not to a person, so an owner or an admin revokes it on the machine's or
pool's **Access key** tab if it should stop.

The last owner of the organisation who may act is not suspended, made an admin or a member,
or removed. Should every instance admin be locked out, `grant_instance_admin` is the way
back.

**The name.** An instance admin can rename the product in **Instance settings › General**.
The name replaces Qory Apiary in the browser tab, the sidebar, the log-in pages and every
email, and those places then also say “Powered by Qory Apiary”. Empty the field to go back
to Qory Apiary. The docs keep the name Qory Apiary.

**The configuration.** In **Instance settings › Configuration** an instance admin changes
how long the audit trail keeps an entry and its address, the grace period before a purge,
and the invitations a day, after a recent sign-in. A variable that is set wins, and the
page shows it read only. Each change is an entry in the activity of the instance's
organisation. Each node of a cluster reads the change at once; a node that misses it keeps
the values it had until it starts again.

### Compose only

`docker compose` reads these, and the release does not. Compose takes a variable from the
shell that runs it before `.env`: a value exported in the shell wins over the line in
`.env`.

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `APIARY_VERSION` | required by `docker compose` | The tag of the image to run: a release's version, without the `v`. A release's `env.example` names that release. The repository's `.env.example` leaves it empty, and compose refuses to start without it and says `set APIARY_VERSION in .env`. |
| `APIARY_IMAGE` | `ghcr.io/qoryai/apiary` | The image, without its tag. |
| `COMPOSE_PROFILES` | `postgres` in `.env.example` | `postgres` runs the bundled Postgres. Take the line out, or leave it empty, with an external Postgres in `DATABASE_URL`. |

<!-- feature: factory -->
The profile `github` runs the GitHub adapter: [Connect GitHub](github.md).

For adapters that receive webhooks through a proxy, `compose.yaml` reads one more variable:

| Variable | Required or default | Meaning and accepted values |
|---|---|---|
| `WEBHOOK_URL` | none | The public address for webhooks, such as `https://hooks.example.com`: `https`, with no path and no slash at the end. Each adapter receives its webhooks at a path under it, the GitHub adapter at `/webhooks/github` ([Receive webhooks through a proxy](webhook-proxy.md)). Not set, or empty: each adapter receives them at its public address. |
<!-- /feature -->

`compose.yaml` publishes the release's port on `127.0.0.1:4100` only, for a reverse proxy
on the same machine. For a proxy elsewhere, a `compose.override.yaml` beside it publishes
the port on an address that proxy reaches, as well:

```yaml
services:
  apiary:
    ports:
      - "10.0.0.5:4100:4100"
```

`POOL_SIZE`, `PORT` and `SMTP_PORT` have to be integers. A value that is not one stops the
boot with an error that does not name the variable.

## Load the demo into a test instance

To try Qory Apiary with data in it, load the demo into a new instance: synthetic runs,
people and machines, all under `example.com` and other example names. Never load it into an
instance people work in.

1. Set up the instance with the organisation name **Acme**. On Acme's overview, `/acme`,
   select **Software factory**, then **Create workspace**, and at the step **Name** type `Main`
   ([Set up a new instance](#set-up-a-new-instance)). The demo fills the workspace at
   `/acme/main`.
2. Run on the release:

   ```sh
   bin/apiary eval 'Apiary.Release.demo()'
   ```

The command fills Acme and its workspace Main: about 6,000 runs over the last 56 days in
about 150 repositories, 11 more people at every level and two invitations pending, and
machines and pools with their access keys. Dana (`dana@example.com`) is an owner of Acme, the instance's
organisation, so an instance admin.
With mail set, each person the demo adds gets a log-in email, and each person it invites
gets an invitation email, at their example address. The runs take the longest to write;
`Apiary.Release.demo(runs: 1000)` writes 1,000 instead.

Nobody knows the password of an account the demo makes. To sign in as Dana, print a link
that sets the password:

```sh
bin/apiary eval 'Apiary.Release.password_link("dana@example.com")'
```

The command makes nothing and stops when the instance is not set up, its organisation is
not Acme, Acme has no workspace Main yet, or Main already has runs or machines. Otherwise it
prints what it made, and last the address to open.

## Backups

Postgres and the artifact store are the state: a `pg_dump` of the database and a copy of
the store taken after it, the volume `artifacts` or the folder `QORY_ARTIFACTS_DIR` is set
to, are a complete backup. The three values to keep beside them are
`APIARY_ENCRYPTION_SECRET`, `APIARY_SIGNING_SECRET` and `SECRET_KEY_BASE`, which
`compose.yaml` keeps in the volume `keys`. [Backup and restore](backup.md) has the
commands for the compose installation, its keys, its artifact store and an external
Postgres, what is lost without each key, and a restore drill. A deleted account
does not reach the backups taken before it: those hold its address until they expire, so
how long you keep dumps bounds how long a deletion takes to be complete. What the server
deletes with age, and how to keep less or more, is in [Retention](retention.md).

## Before other people sign in

Go through the [hosting checklist](hosting-checklist.md).
