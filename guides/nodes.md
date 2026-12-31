# Machines, pools and their keys

A machine posts its runs to a workspace with an access key, and every access key belongs to a
machine, a pool or a gateway of the workspace. This page covers what each one is, the two ways
one gets its key, and what to do when a key has to go. The owners and admins of the
organisation do all of it; everyone in the workspace reads the machines, pools and gateways
and their keys.

## Machines and pools

**Machines**, in the workspace's sidebar, lists them, with **New machine**, **New pool**
and **New gateway**. Machines and pools come first; under the heading **Gateways** follow
the workspace's gateways, the organisation's gateways and the Qory Gateway.

- A **machine** is one computer that stays registered, `build-01` say.
- A **pool** is one or more machines that use the pool's access key, such as the
  runners of a CI, `spot-runners` say. Its **Machine limit** is how many of its machines may
  run at once, up to 10,000; empty means no limit.

The kind is fixed when one is made. A new machine or pool opens on its **Access key** tab, where its
machine gets its key. Its **Overview** shows the machine as Forager reports it, or a pool's running machines,
and its recent runs; its **Settings** change its name and a pool's limit, and delete it.

## Gateways

A **gateway** is a machine of yours that the runs of your machines and pools go through:
the machine where you run `qory gateway`. On **Machines** it is a separate kind, under the
heading **Gateways**, `edge-01` say. Its key enrols the gateway and registers no run.
<!-- feature: factory, secrets -->
A gateway receives the model keys, repository access and stored secrets of its
workspace's runs, or of its organisation's. Whoever controls its machine can read them.
Removing a person doesn't end that: revoke the gateway's key, then replace the model keys
and stored secrets it received.
<!-- /feature -->

To add one:

1. **Choose the machine and its address.** The machine runs `qory gateway` and reaches
   Qory Apiary directly. Its address is where your machines and pools will reach it: `https://`, a
   host, and a port if needed, nothing more. The host is a DNS name, such as
   `edge.example.com`, an IPv4 address, such as `10.0.0.5`, or an IPv6 address in
   brackets, such as `[2001:db8::1]`; a port is 1 to 65535. With
   `gateway.listen: 0.0.0.0:8443` on the machine, the address is
   `https://edge.example.com:8443`.
2. **Add the gateway.** On **Machines**, select **New gateway**, give its **Name** and that
   address as its **URL**, and select **Add gateway**. It opens on its **Access key** tab.
3. **Give the machine its key.** On the **Access key** tab, select **Get the command** and
   run the command on the gateway's machine, or select **Generate a key**
   ([The access key](#the-access-key)). The command writes the `gateway.server` section
   of `~/.config/qory/forager.yaml` there.
4. **Start the gateway.** On the machine, set `gateway.listen` and `gateway.tls`, its
   certificate and key, in `forager.yaml`, then run `qory gateway`.

   <!-- feature: security -->
   If the instance sets `QORY_REGISTRY`, and the gateway runs on Qory Apiary's machine or
   reaches it at a private address, list the hosts of `PUBLIC_URL` and `QORY_REGISTRY` in
   `gateway.egress.allow`, by name and without a port. Otherwise no run can install its
   agent, such as Claude Code:

   ```yaml
   gateway:
     egress:
       mode: observe
       allow: [qory.example, registry.qory.example]
   ```

   With `mode: observe`, the list closes no other host. With `mode: enforce`, runs reach
   only the hosts on the list. See [The gateway's machine and private
   addresses](https://github.com/qoryai/qory/blob/main/docs/gateway.md#the-gateways-machine-and-private-addresses).
   <!-- /feature -->

You can change the URL later in the gateway's **Settings**. A machine connected through
the gateway with `--via` keeps reaching it at the address in its Forager file,
`gateway.server.via.url`, until you change it there.

On the list the gateways are under the heading **Gateways**, and **Gateway** under
**Kind** in the Filter menu keeps them alone.

The workspace's first gateway is its **default**, marked **Default** on the list and on
its page. A second one moves nothing: its **Overview** shows its URL, says "Not the
default.", and offers **Make default**, which moves the mark to it. Its **Settings**
change its name and its URL.

Each machine and pool chooses its **Gateway**, as it is made and in its **Settings**,
once the workspace has a gateway: **Default gateway**, whichever gateway is the
workspace's default; **Direct**, through no gateway; or a gateway by name. A new one
starts on **Default gateway**. The choice decides where its runs go. Its **Overview**'s
About says where its choice leads, and its **Access key** tab, the command's page and its
Forager file say that its runs go through that gateway, at its URL, and, while the
gateway has no active key, that the gateway isn't connected. The command and the Forager
file point at Qory Apiary, through that gateway: the command carries `--via` and the
gateway's URL, and the Forager file a `via` line ([Behind a gateway](#behind-a-gateway)).

Behind a gateway, a machine has its key, as any machine does, and a pool's runners
have none: the pool's key is with the run's starter, the system that starts its runs.

**Delete gateway…**, in a gateway's **Settings**, is confirmed in place. A gateway that a
machine or a pool still points to, by name or as the default, isn't deleted: the page
shows "Machines and pools use this gateway: build-01, spot-runners. Point them to another
gateway or to direct, then delete it.", naming the first five of the workspace and then how many more.
Nor is one that runs still go through, live or waiting for the gateway to attach them:
the page says "Runs are going through this gateway:", the first five to register, named
by their `rn_` id, then how many more, and "Delete it once they end."; both in one notice when
both hold.
When the default goes and other gateways remain, the oldest of them becomes the default.

## The access key

A machine signs every request with its key, an Ed25519 key. Made by `qory` on the
machine, its secret stays there, in `~/.config/qory/access-key-secret`; made in a browser,
it goes into a CI's secret store. Qory Apiary keeps only the public half, so nothing Qory
Apiary holds can sign for the machine. Every answer of Qory Apiary is signed too, with
Qory Apiary's key, which the machine pins as `apiary_public_key` and checks every
answer under. Qory Apiary's key and its address are set once for the instance, the same
for every organisation, workspace and machine: the address is its `PUBLIC_URL`, and the key is made
from its `APIARY_SIGNING_SECRET`. Only a key's ID and its secret belong to the access
key of the machine or pool.

A key is active from the moment it arrives until it is revoked. A machine or pool has two keys at a
time, so that a machine can move to a new key before the old one is revoked.
A key is never rotated: a new one is made, and the old one revoked.

There are two ways to connect a machine or pool, both on its **Access key** tab, for
owners and admins. While it has no active key, the tab asks "How do you want to
connect build-01?": "build-01 connects to Qory Apiary with a key. Choose one of two ways
to give it one." The two ways are two options side by side, each saying when to choose
it, what happens, and the same four facts, with one button:

- **Connect with a command**: "Choose it when you can open a terminal on build-01: a
  laptop, or your server." You get one command to run on build-01. It carries a
  one-time code, not a key, which works once within 15 minutes. `qory` makes the key on
  build-01, sends Qory Apiary only its public half, and saves everything else there
  itself. Key made: on build-01, by `qory`. Secret: stays on build-01; it is never shown.
  By hand: nothing. Needs: a terminal on build-01. The button is **Get the command**.
- **Generate a key in the browser**: "Choose it when build-01 runs in a CI job, or on a
  machine you can't open a terminal on." This browser makes the key, and Qory Apiary
  receives only its public half. The next page shows the secret once, with everything
  else the machine needs, for you to set where build-01 runs. Key made: in this browser.
  Secret: shown to you once, for the machine's or the CI's secret store. By hand: the
  key's ID, its secret, Qory Apiary's public key and address. Needs: this page open over
  HTTPS. The button is **Generate a key**.

A machine lists **Connect with a command** first, its button primary; a pool lists **Generate
a key in the browser** first. A member reads "build-01 has no key yet, so it can't start
runs. An owner or admin connects it."

Once the machine or pool has a key, the tab lists it under **Keys**, one card per key, headed by
its label and **Active**: its **Key ID**, with **Copy**, which can always be seen again;
how it was added ("Connected with a command by …" or "Generated in a browser by …");
where its secret is; when it was last used ("Not yet" while unused); its **Fingerprint**;
with **Forager file** and **Revoke…**. Under the keys, **Add a
key** offers the same two ways, in the same order, to move the machine or pool to a new key: add it
either way, then revoke the old one. At two keys it offers neither, and shows "build-01
has two keys, the most a machine can have. Revoke the one it no longer uses to add another." A
member sees the keys and none of the buttons.

At the foot, **Configure a machine**, for everyone, at two keys too: "A machine connected
with the command needs nothing more: qory saved all of this on it. Don't set these again
there; qory refuses a key ID or a public key set twice. With a generated key, set these
where the machine runs qory." Then four numbered steps:

1. **Point the machine at Qory Apiary.** In the Forager file, with **Copy lines**. It is
   required: without it, `qory` ignores the three variables below. A pool's reads
   **Point the pool at Qory Apiary.**, a gateway's **Point the gateway at Qory
   Apiary.** Behind a gateway it reads **Point the machine at Qory Apiary, through
   edge-01.**, the lines carry `via` and its `url`, and it adds "via sends every request
   to Qory Apiary through edge-01."; a pool's adds "A starter that reaches Qory Apiary
   directly can leave via out."
2. **Set Qory Apiary's public key.** `QORY_APIARY_PUBLIC_KEY`, with **Copy**. The
   same for every machine connected to this Qory Apiary.
3. **Set the key's ID.** `QORY_ACCESS_KEY_ID`: with one active key, its ID, with
   **Copy**; with two, the ID of the key the machine uses, on its card above.
4. **Keep the key's secret in a secret store.** `QORY_ACCESS_KEY_SECRET`. It was shown
   once, when the key was generated, and is never shown here. If it is lost, generate a
   new key and revoke the old one.

### Connect with a command

1. On the **Access key** tab of the machine or pool, select **Get the command**. There is nothing to fill
   in.
2. The page **Connect build-01 with a command** shows the whole command to run on the
   machine, with Qory Apiary's address and a one-time code in it, and **Copy command**:

   ```sh
   qory access-key enrol https://apiary.example.com qecn_…
   ```

   It works once, for 15 minutes, and the page gives the time it stops working. This is
   the only time it is shown: only a hash of the code is kept.
3. On the machine, the command makes the key, keeps its secret and prints its fingerprint.
   The code carries the fingerprint of Qory Apiary's key, so `qory` checks Qory Apiary's
   signed answer against it and pins that key, and it writes the `gateway.server` section of
   `~/.config/qory/forager.yaml` itself: `url`, `access_key_id` and `apiary_public_key`.
4. The page reads "Waiting for build-01 to run it." until the key arrives, then "build-01
   is connected. Its key arrived at 14:20 and is active.", with the key and its
   **Fingerprint**. The code is the approval: the key needs nothing more. Its fingerprint
   is the one `qory` printed on the machine; if it is not, revoke the key on the **Access
   key** tab. The key is named after the machine's host name (`-2`, `-3` and on when the
   machine or pool has a key of that name already).

A command not yet run shows on the tab, in the **Connect with a command** card's first step
or row: "A
command is waiting to be run on build-01.", who got it and when, and until when it works.
**Cancel the command…** cancels it, confirmed in place, and the button then reads **Get a
new command**. A lost command can't be shown again: cancel it and get a new one.

A command works only while the person who got it is still an owner or an admin of the
workspace: once they are not, a machine that runs it is refused, and an owner or an admin
gets a new command.

The command carries Qory Apiary's address, its `PUBLIC_URL`. When that is an address only
Qory Apiary's computer can reach, such as `http://localhost:4100`, the page says
"Machines can't reach this address." and asks you to set `PUBLIC_URL` to the address
machines use.

#### Behind a gateway

A machine or a pool whose choice leads to a gateway, `edge-01` at
`https://edge.example.com` say, enrols through that gateway, on the command's page and in
the overview's first-run box alike. The page says "The command connects build-01 by
itself, through the gateway edge-01: …", and the command carries `--via` and the
gateway's URL, before Qory Apiary's address:

```sh
qory access-key enrol --via https://edge.example.com https://apiary.example.com qecn_…
```

A gateway's address holds no character a shell acts on except the brackets of an IPv6
address, which some shells read as a pattern, so such an address is in single quotes in
the command, `--via 'https://[2001:db8::1]:8443'`, and pasting it runs `qory` as shown.

`qory` sends the enrolment to the gateway, which passes it to Qory Apiary unchanged and
passes Qory Apiary's signed answer back unchanged: the answer is signed for the machine's
proof, so the gateway can't alter it. So a machine that reaches Qory Apiary only through
the gateway is connected all the same. `qory` writes the gateway's address into the
Forager file as `gateway.server.via.url`, beside the other lines, and sends every request
to Qory Apiary through it.

`qory` checks the gateway's certificate against the machine's system certificate
authorities. Under the command, the page says "If edge-01's certificate is signed by a
private certificate authority, add --via-ca-file and that authority's PEM file."
`--via-certificate-sha256`, the SHA-256 of the gateway certificate's public key in
standard base64, accepts only a certificate with that key, its chain still checked. Both
go on the machine: Qory Apiary keeps neither.

A pool's starter that reaches Qory Apiary only through the gateway enrols with `--print`
and `--via` together, and its `forager.yaml` then needs `gateway.server.via.url` beside
`gateway.server.url`. A starter that reaches Qory Apiary directly can leave `via` out.

Qory Apiary counts enrolments per address, 1 a second and 10 at once, and an enrolment
through a gateway comes from the gateway's address. So every machine behind one gateway
shares that gateway's limit, and enrolling many machines at once through one gateway may
need a retry. Past the limit the answer is an unsigned `429`: `qory` keeps the key it
made, and the same command, run again within the code's 15 minutes, retries with it
(with `--print`, `qory` keeps nothing, so it asks for a new code instead). The audit log
records the gateway's address for the key's arrival.

### The Forager file

**Forager file**, on an active key's card, opens the page **Forager file for build-01**:
"The Forager file's lines for this key. Nothing here is secret." (for a generated key, the
description below). What it shows depends on how the key came:

- A key connected with a command: the `server` lines the command wrote to
  `~/.config/qory/forager.yaml`, each marked whose it is: `url` (`# Qory Apiary`),
  `access_key_id` (`# this key`) and `apiary_public_key` (`# Qory Apiary's public key`).
  Behind a gateway, the lines end with `via` and its `url`, marked `# the gateway
  edge-01`. Only the key ID is the key's; the address and the public key are Qory
  Apiary's, the same for every machine connected to it. The page says the key's secret
  is on the machine, in `~/.config/qory/access-key-secret`, where the command saved it.
  It has never been on a screen.
- A generated key: "What build-01 needs, besides the secret. Nothing here is secret." Four
  numbered steps. **Keep the secret in a secret store**: it was shown once, when the key
  was generated, and belongs in `QORY_ACCESS_KEY_SECRET` in the secret store of the
  system that runs `qory`; if it is lost, generate a new key and revoke this one. **Set
  the key's ID**, `QORY_ACCESS_KEY_ID`. **Set Qory Apiary's public key**,
  `QORY_APIARY_PUBLIC_KEY`: the same for every machine connected to this Qory Apiary.
  **Point the machine at Qory Apiary**: the lines the Forager file needs,
  `gateway.server.url`, and, behind a gateway, `gateway.server.via.url`, under **Point
  the machine at Qory Apiary, through edge-01.**

### For a CI

A CI keeps the key in its settings rather than in a machine's files. **Generate a key
in the browser** is the way for it, and a pool's **Access key** tab lists it first.
`qory access-key enrol` takes `--print` too: it keeps nothing on the machine and prints
the settings, one `NAME=value` line each.

- `qory access-key enrol --print <server> <code>` prints `QORY_ACCESS_KEY_ID`,
  `QORY_ACCESS_KEY_SECRET` and `QORY_APIARY_PUBLIC_KEY`. The key is active at once.

Only `QORY_ACCESS_KEY_SECRET` belongs in the CI's secret store; the CI's `forager.yaml`
then needs `gateway.server.url` alone.
`QORY_APIARY_PUBLIC_KEY` is JSON: in a shell, put its value in single quotes
([The Forager file's `server` section](forager-file.md#the-id-and-the-pin-in-the-environment)).
A fleet of short-lived CI runners is a pool with one key.

#### Generate a key in the browser

1. On the pool's **Access key** tab, select **Generate a key**. The page **Generate a key
   for spot-runners** has one field, **Name of the key**, filled in with the pool's name
   (`spot-runners-2` when a key has that name already). Select **Generate key**.
2. Your browser makes the Ed25519 key and sends Qory Apiary only its name and its public
   half. The key is active as soon as it arrives.
3. The page **Key for spot-runners** says "Do these where spot-runners runs. Only the
   secret can't be seen again." Under the notice "The secret is shown once.", four
   numbered steps, each value with **Copy**:
   1. **Store the secret.** In the secret store of the system that runs spot-runners,
      such as your CI's: `QORY_ACCESS_KEY_SECRET`, which is `qak_` and the key's secret,
      tagged "secret · shown once".
   2. **Set the key's ID.** `QORY_ACCESS_KEY_ID`. It stays on the **Access key** tab.
   3. **Set Qory Apiary's public key.** `QORY_APIARY_PUBLIC_KEY`. The same for
      every machine connected to this Qory Apiary. It stays on the **Access key** tab.
   4. **Point the pool at Qory Apiary.** In the Forager file. It is required:
      without it, `qory` ignores the three variables. With **Copy lines**:

      ```yaml
      gateway:
        server:
          url: https://apiary.example.com
      ```

      Behind a gateway, the step is **Point the pool at Qory Apiary, through
      edge-01.**, its lines end with `via:` and `url: https://edge.example.com`, and it
      adds "via sends every request to Qory Apiary through edge-01." and, for a pool, "A
      starter that reaches Qory Apiary directly can leave via out."

   Only the secret is shown once: it was made in your browser, Qory Apiary never received
   it, and it can't be shown again. Copy it into the secret store before you select
   **Done**.

Opened again, the page has no notice and nothing to copy for the secret: where it was, it
says "Not shown: only the page that made the key held its secret, and this one was opened
again. If you didn't copy it, revoke spot-runners and generate another key." The other
steps stay. The key's card says **Generated in a browser by** you, and when.

The browser makes keys only on a page served over HTTPS (a browser counts
`http://localhost` as one too) and only if it can make an Ed25519 key: a current Chrome,
Edge, Firefox or Safari. Where it can't, the page says why, and **Generate key** stays
off; connect the machine with a command instead.

## Running machines and the machine limit

Each running copy of `qory` with the key of a pool is one machine of that pool; with the
key of a machine, it is that machine. `qory` keeps
its id in the file `instance-id` beside `forager.yaml`, and its name is
`session.instance.name` in `forager.yaml`, else the host name. The pages show that name
and id as the machine. They are a claim, for display, the audit and the machine limit:
what a request is allowed rests on the key alone.

A machine counts as running while one of its runs is alive. A machine added alone runs
one copy at a time, and a pool up to its limit: the registration that starts a run, from a
machine beyond the limit, is refused, `instance_limit`, the run does not start, and the
**Overview** of the machine or pool counts the runs that did not start. Lowering a limit stops
nothing that runs; new machines wait until fewer run.

A machine that stopped without reporting that it stopped keeps its place until its runs are found lost.
**Clear machine…** on the **Overview** of the machine or pool marks its open runs lost at once, so another
machine can start.

Every run records its machine or pool and the machine that ran it, its **Machine id**. A run's page shows both, beside its
access key; the **Overview** of the machine or pool lists its recent runs; and on **Runs**,
`machine:build-01` in the filter, or **Machine or pool** in the Filter menu, keeps the runs
of a machine or pool alone. The filter `node:build-01` works too.

## After an outage

When the machines could not reach Qory Apiary for a while, each gateway keeps what its
runs recorded and sends it once Qory Apiary answers again. Qory Apiary reads a heartbeat
by when it was recorded, not when it arrived, so the catch-up shows what happened:

- A run that ended during the outage stays **Lost** until its end arrives; then it shows
  how it ended. A run that is still alive comes back as soon as its recent heartbeats
  arrive.
- The number beside **Runs** in the sidebar counts only the runs alive now.
- An access key's **Last heartbeat** is when its newest heartbeat was recorded, allowing 5
  minutes for the machine's clock, and never later than it arrived.
- A new run opens during a catch-up, on a machine or pool the catching-up runs had filled
  too: old heartbeats hold no instance's place. Its registration has a separate rate limit,
  which a catch-up never spends.
- Every event is kept, however late it arrives, while its run is: retention keeps a lost
  run for 7 days after it was lost, however short its settings
  ([Retention](retention.md)).

Three limits stay:

- After an outage shorter than about 6½ minutes, a run that ended during it can look alive
  again for a moment, at most three heartbeat intervals, 90 seconds.
- A session's run whose heartbeats all arrive late, because the outage began before its
  first one, comes back while they arrive, and is lost again three heartbeat intervals
  after the last, unless its end arrives first. Its heartbeats move its key's **Last
  heartbeat** to their arrival.
- A run whose machine's clock ran more than about 6½ minutes ahead and was then set back
  reads **Lost** until its end arrives; a little less, and it can read Lost between its
  heartbeats.

## Revoking a key

**Revoke…** on an active key's card revokes it at once: the machine's next request is
refused, `401`, and it starts no new run. Its public key can never be used again. To move a
machine to a new key without a gap, give it the new key first, under **Add a key**, and
revoke the old one once the machine uses the new one. For a machine or pool that has or had a key,
the command page adds `--replace` by itself, so a machine that already has a key moves to
the new one; you add it only when you type the command yourself:
`qory access-key enrol --replace <server> <code>`. The old key stays in use until the new
one is active; then revoke the old key on the page of the machine or pool.

Deleting a machine or pool revokes its keys and cancels a command not yet run. Suspending
a member revokes nothing: a key belongs to its machine or pool, not to the person who added it, so revoke the
keys that should stop too.

The machine's **Access key** tab marks an active key that nobody has used for 30 days, such
as "Not seen for 45 days". A key nobody uses is a key to revoke.
