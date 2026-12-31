# The server contract as Qory Apiary implements it

What discovery, a run's registration and reload, the events endpoint and enrolment expect
and return. The contract is `contracts/forager/v1` of the `qoryai/forager` repository, revision
1; this page is Qory Apiary's reading of it, and where the two disagree the contract wins.
Anything the contract has not fixed is listed under "Assumed" at the end.

## Signed requests

Every request to discovery, the run endpoint and the events endpoint names a node's
access key and is signed with its secret, an Ed25519 key the server holds the public half
of (`ApiaryWeb.Contract.SignedRequest`). The headers on every request:

| Header | Value |
|---|---|
| `X-Qory-Access-Key-Id` | the key id, `ak_` and 16 lowercase Crockford base32 characters |
| `X-Qory-Instance-Id` | the instance id, `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$` |
| `X-Qory-Instance-Name` | the instance's display name, unsigned, kept for display |
| `X-Qory-Contract-Version` | `1`, the revision Forager sends on every request |
| `X-Qory-Signature-Ed25519` | the Ed25519 signature of the request string, 64 bytes in base64url without padding |
| `User-Agent` | `qory-forager/<version>`; the version is recorded on the key |

A GET carries `X-Qory-Timestamp` beside them, the Unix time in seconds, UTC, as a decimal
integer with no fraction. A run's registration carries its `time` in its signed body
instead (The run endpoint, below).

The request string is six lines joined by `\n` with no trailing newline
(`Apiary.Contract.SignedMessage.request/5`):

```
qory-request-ed25519-v1
ak_f1xt0re000000000
i_gYKDhIWGh4iJiouMjY6PkA
GET
/.well-known/qory-configuration?x=1
1700000000
```

1. `qory-request-ed25519-v1`;
2. the access key id, exactly as its header carries it;
3. the instance id, exactly as its header carries it, or an empty line when it is absent;
4. the method, upper case;
5. the request target: the path, followed by `?` and the query string only when the query
   string is non-empty, both exactly as sent on the wire (no decoding, no re-ordering, no
   trailing slash added or removed);
6. for a GET the value of `X-Qory-Timestamp` as sent, for a POST the raw request body.

The known answers are the contract's `fixtures/known-answers/signatures.json`, under the
fixture key `ak_f1xt0re000000000` (`fixtures/known-answers/keys.json`), and the contract's
`fixtures/signed/*` are replayed against the endpoints with the status each must get. The
signature is verified cofactorless, as RFC 8032 defines it (`Apiary.Contract.Ed25519`).

A GET's timestamp is accepted when `|server now - timestamp| <= 300` seconds, and so is a
registration's `time`. A request that verifies but whose `X-Qory-Contract-Version` is not
`1`, absent or sent twice included, is `400` with
`{"error":"unsupported_contract_version","supported":[1]}` on every endpoint, discovery and
the run endpoint as the events endpoint; nothing is served. One check decides it for the three (`ApiaryWeb.Contract.ContractVersion`), after
the signature: a request that does not verify is `401` whatever the header says.

A request that verifies records its instance as seen on the key's node
(`Apiary.Nodes.seen/3`), with its name, the Forager version and the contract version, once
the instance id passes and, on a GET, only when its timestamp is within the window: a GET
outside it, stale or replayed after the window closes, records nothing before its `401`.

**Signed answers.** Every answer to a request that verified is signed with the server's
Ed25519 key, the key every machine pins as `apiary_public_key`
(`ApiaryWeb.Contract.SignedAnswer`, `Apiary.SigningKey`), whatever its status but `401`:
`X-Qory-Signature-Ed25519` over six lines (`Apiary.Contract.SignedMessage.answer/5`),
`qory-answer-ed25519-v1`, the status, the request's `X-Qory-Signature-Ed25519` exactly as
sent, the lowercase hex SHA-256 of the body, the answer's `X-Qory-Configuration` and its
`X-Qory-Run-Configuration` (each empty when absent), with `Cache-Control: no-store,
no-transform`. A refusal after verification is coded, `application/json`,
`{"error":"<code>"}`. Every `401` goes out unsigned, and so does a refusal before
verification: the `413`, the `415` and the `400` of a header sent twice. An answer to an
enrolment is signed under a separate first line, `qory-enrol-answer-ed25519-v1`
(`Apiary.Contract.SignedMessage.enrolment_answer/3`), with the request's `proof` as line 3
and lines 5 and 6 empty, so it never verifies as the answer to a signed request, nor the
reverse (see "Enrolment"). The server's key
comes from `APIARY_SIGNING_SECRET`, which is refused at boot when it is one of the
contract's fixture seeds.

## The discovery document

`GET /.well-known/qory-configuration`, signed as above, answers `200` with
`Content-Type: application/json` and the header `X-Qory-Configuration: sha256=<lowercase hex>`,
the SHA-256 of the body as sent, or `400 unsupported_contract_version` to a contract version
other than `1`:

```json
{
  "version": 1,
  "node_id": "nd_f1xt0re000000000",
  "workspaces": ["ws_f1xt0re000000000"],
  "events": {"url": "https://<public host>/v1/events", "types": ["*"]},
  "run": {"url": "https://<public host>/v1/runs"},
  "apiary_public_key": [{"alg": "ed25519", "public_key": "<the server's public key>"}]
}
```

`<public host>` is the application's public base URL (`PUBLIC_URL`). `node_id` is the
public id of the key's node, node pool or gateway (`ng_`). For a node or a node pool,
`workspaces` holds exactly one id, the public id of the workspace it belongs to
(`workspaces.public_id`, `ws_` and 16 characters, `Apiary.Organisations.Workspace`). A
gateway's document, whether the gateway is a workspace's or an organisation's, lists no
workspaces: which workspaces a gateway serves follows from the nodes that use it, and
Qory Apiary decides at each registration and attach whether it may serve the run's
workspace (`Apiary.Access.may_serve?/2`). Discovery has no
member naming the kind: the prefix of `node_id` says it. The `events` URL is the events endpoint below,
and the `run` URL the run endpoint after it, with no trailing slash, no query and no
fragment: a reload appends `/` and the run's id. `apiary_public_key` lists the
server's signing key, for information: the gateway verifies answers under the key it pinned.
The members are in the contract's order (`ApiaryWeb.Contract.Configuration`).

The `run` section is always there, so the document differs by node and, for a node or a
node pool, by workspace, never by the workspace's policy, and so does its digest, here and
in every answer to a batch. A gateway's digest changes only when the members it has
change.
Whether a workspace has a policy shows in the answer to a run's registration instead (The
run endpoint, below). Every workspace has version 1 from its creation
(`Apiary.Policy.first_version/1`), and each start that migrates, after the migrations, and
`bin/migrate` write it for each workspace with none (`Apiary.Policy.first_versions/0`), so
every target of a workspace is served: the target's version, or the workspace's baseline.
A workspace has no row only until that write, when the previous release created it during
an upgrade, or when its render fails. Such a workspace answers every registration
`{"version":1}`, no policy, and its machines run under the policy of their `forager.yaml`,
as the contract has it for a server with no policy. From its first version the answers to
a run's batches carry `X-Qory-Run-Configuration`: a run in flight that was registered with
no policy holds another digest, reloads its run configuration and applies it, narrowed by
the machine's local policy. A workspace whose rules were all removed again still serves
its (empty) policy. Sections the gateway does not know are to be ignored.

## Signed POST: the events endpoint

`POST /v1/events`, one batch of one run's events per request, with these headers:

| Header | Value |
|---|---|
| the headers of every request | above, `X-Qory-Signature-Ed25519` over the request string whose last line is the raw body |
| `Content-Type` | `application/cloudevents-batch+json` |
| `X-Qory-Delivery` | a UUID per batch; a retry of the batch carries the same one |
| `X-Qory-Run-Configuration` | optional; the digest of the run configuration the run holds, `sha256=<hex>` |

No timestamp is signed and no window is checked; a `X-Qory-Timestamp` on a POST is not
read. The signature is verified over the bytes as received, before anything parses them,
and covers the path, so a body signed for one endpoint fails at every other.

A request is refused in this order, the order of the contract's reference receiver, and the
first refusal that applies is the answer:

| Status | When | Body |
|---|---|---|
| `413` | the body is over 2 MiB (2 097 152 bytes), or cannot be read; unsigned | `{"error":"payload_too_large"}` |
| `415` | the media type is not `application/cloudevents-batch+json`, compared exactly (its case and any parameters are ignored, so `application/cloudevents-batch+jsonx` is refused); unsigned | `{"error":"unsupported_media_type"}` |
| `400` | `X-Qory-Access-Key-Id`, `X-Qory-Instance-Id`, `X-Qory-Signature-Ed25519` or `X-Qory-Timestamp` sent twice; unsigned | `{"error":"bad_request"}` |
| `401` | any failure of authentication (see Failure); unsigned | `{"error":"unauthorized"}` |
| `429` | the key has delivered more than its rate; `Retry-After` says how many seconds to wait | `{"error":"rate_limited"}` |
| `400` | the instance id is absent or outside its pattern | `{"error":"bad_request"}` |
| `400` | `X-Qory-Contract-Version` is not `1`, absent or sent twice included | `{"error":"unsupported_contract_version","supported":[1]}` |
| `400` | the body is not a batch, is over a limit below, holds `dev.qory.ping` or `dev.qory.run.registered`, or a `dev.qory.run.started` whose `opened_by` is absent or not `run`, or that carries `credential` | `{"error":"invalid_request"}` |
| `404` | the key may not post events (`run.post_events`), as a path that does not exist | `{"error":"not_found"}` |
| `409` | the subject is the `run_id` of a run of a workspace's queue, on the whole instance, in any state, and the key reaches no run under it: before the claim no key does; after it, a key reaches the run when it is a key of the run's workspace, or a gateway's that may serve the run's workspace (`Apiary.Access.may_serve?/2`), and keeps the answer it had. Such a run is opened only by its claim (A run of the queue, under The run endpoint); refused whole, and nothing of it, the delivery included, is stored | `{"error":"run_id_used"}` |
| `409` | the run is bound to another node than the key's (`Apiary.Runs.Sender`): a batch is one run's, so the whole batch is refused, and nothing of it, the delivery included, is stored | `{"error":"wrong_node"}` |
| `409` | the run goes through a gateway and the key is not one of the gateway's that attached it, or the instance id is not the one that attached it while the run's sending has not ended, or the key is a gateway's and the run is not one it attached; refused whole, as above | `{"error":"wrong_gateway"}` |
| `401` | the run goes through a gateway and the run's workspace or organisation is out of use, as a key of it would be; unsigned | `{"error":"unauthorized"}` |
| `404` | the run goes through a gateway and `Apiary.Access` does not let the run's workspace post (`run.post_events`), as a path that does not exist | `{"error":"not_found"}` |
| `410` | the run goes through a gateway and the gateway that attached it may no longer serve the run's workspace (`Apiary.Runs.Sender.serves?/2`, `Apiary.Access.may_serve?/2`), decided as at the attach; before deduplication, so a delivery already recorded is refused too; no digest header, nothing of the batch, the delivery included, is stored, and the run goes lost by liveness | `{"error":"workspace_not_served"}` |
| `410` | retention has pruned the run's events: the delivery is recorded, no event is stored | empty |
| `503` | the batch could not be stored; nothing of it was | `{"error":"unavailable"}` |
| `202` | stored | empty, or the run's `end` (below) |

Every answer after the `401` is signed.

Every `202`, and the `410` of a run whose events were pruned, carries the digests in force: `X-Qory-Configuration`, the digest the
workspace's discovery answer carries, and, for a workspace whose policy somebody has made,
`X-Qory-Run-Configuration`, the digest of the run configuration for the target the
run registered with, composed for the run as its reload is (The image, under The run
endpoint) (see "Assumed" for a run that did not register). A workspace nobody has
given a policy is never answered the second. No other status carries it. No error body
repeats anything that was sent.

A run is bound to one node: the node or node pool whose key registered it, or whose key's
batch opened it (`runs.node_id`). Its batches, a heartbeat's among them, are taken from
that node's active keys alone, whichever of them signs, so a second key of the node, while
one is replaced, keeps the run going (`Apiary.Runs.Sender`). The binding is to the node,
never to the key that registered it: once that key is revoked it verifies under no key,
`401`, and a second active key of the node carries the run on. A key of another node or
node pool of the workspace, a gateway's included, is `409 wrong_node` for a batch and
`404` for a reload or an outcome.

A run through a gateway (The run endpoint, below) takes its batches from the active keys
of the gateway that attached it (`runs.gateway_id`, once `attached_at` is set), signed
with the instance id that attached it (`runs.gateway_instance_id`), and from nobody before
the attach, the run's node included: another instance of the gateway is `409 wrong_gateway`,
under any of its keys, while the run's sending has not ended. A run whose starter gave its
outcome has not ended here: its gateway still sends its last events and its exit. A run
attached before its instance was kept takes the instance of the next attach, batch or
heartbeat its gateway sends while its sending has not ended, written under the run's row
lock and only while it has none, so of two instances one holds it. A gateway's key finds
its run by the gateway and the run's id, whatever workspace the run is in, and never opens
one: a batch for a run it did not attach is `409 wrong_gateway`, and nothing is stored.
The run's workspace, node and instance stay the registration's. What is read for it, the
run configuration its answers carry and the features its events are kept under, is read
under the run's workspace and organisation (`Apiary.Runs.Sender.place_key/2`), and the
delivery is recorded in the run's workspace. Events after the run's end are taken from any
instance of the gateway that attached it, under any of its active keys, as from the
attaching instance: once the run's `dev.qory.run.exited` arrived, it was lost after its
attach, or its events were pruned (`Apiary.Runs.Sender.sending_ended?/1`), a resend from
any of them is deduplicated, only the attaching instance's heartbeat makes a lost run live
again once that instance is known (Liveness, below), a run whose events were pruned is `410` to each, and none of
them gives the run its instance. Another gateway node is still `409 wrong_gateway`, and a
reload stays the attaching instance's.

Once the run's starter has given its outcome (The run endpoint, below), every `2xx` to the
run's batches has a body, `application/json`,
`{"end":{"state":"succeeded","reason":"all_checks_passed"}}`, `reason` left out when the
outcome gave none, until the run's `dev.qory.run.exited` arrives: in the batch, or among
the events the run holds. The answer to the batch that carries the exit, and to every
batch after, has an empty body, as every answer had before. The answer signature's line 4,
the SHA-256 of the body as sent, covers it.

A batch is a non-empty JSON array of at most 1000 objects (the gateway cuts a batch at a
hundred), each with `id` and `subject` (lowercase UUIDs), `type` (beginning `dev.qory.`),
`sequence` (ten digits, from `0000000001`: `0000000000` is no sequence), `source`
(`urn:qory:run:` and the subject), `time` (RFC 3339, in the years 1970 to 9999) and `data`
(an object, nested no deeper than 64 levels), all of one subject. The limits are what the
tables hold: what passes them is stored, and no batch is answered `500`. Only this envelope is
checked: `data` is not validated against the schema of its type, and a type this release does
not know is stored like any other, so a newer Forager's events are kept until a release reads
them. A type outside `dev.qory.` fails the envelope, and the batch is answered
`400 invalid_request`. So is a batch that holds `dev.qory.ping` or
`dev.qory.run.registered`: a run opens with its registration, never with an event, and the
gateway keeps `dev.qory.run.registered` in its record (`Apiary.Runs.Batch`).

What is stored, in one transaction, before the answer:

- the run: the row its registration stored (The run endpoint, below). A batch of a
  subject the key's workspace holds no run of creates one on its first event, in that
  workspace, in state `pending`, with the key that delivered it, the key's node and the
  instance id the request claimed (`Apiary.Nodes.placement/2`), both fixed from then on,
  and the versions the request named; no instance limit holds it, since only a
  registration is admitted. The same subject under another workspace is another run. Two
  first batches at once make one run. The run's row is locked while its batch is stored;
- nothing, for a run retention has pruned. Deduplication is against the events the
  workspace holds, and a pruned run holds none, so a batch delivered again after the prune
  could not be told from a new one and would be folded a second time. The workspace
  therefore wants nothing more of a run whose events it pruned, and says so: `410`, the
  delivery recorded, no event stored. A run that lost
  only its log output (the log's days are shorter than the events') still takes events,
  deduplicated against the ones it keeps, but no `dev.qory.run.log` event: its log events
  are gone, so a replayed one could not be recognised, and one that is new would be older
  than the workspace keeps log output. Such events are answered like duplicates, within a
  `202`. Neither case arises for a run that is alive: retention only prunes a run that has
  ended, and a run marked lost no sooner than 7 days after it was lost
  (`Apiary.Runs.Run.lost_days/0`), so a gateway's record sent after a shorter outage is
  stored;
- each event, as received: `id`, `sequence` as an integer, `type`, `time`, `data`, and when it
  was received. An event already held (the same `id`) is skipped: delivery is at least once.
  An event whose `id` is held by another run of the workspace, or whose `sequence` in its
  run is held under another `id`, is dropped and counted in a log line; it is never an
  error, since sending it again could not help. Events are read back by `sequence`, never
  by arrival;
- the delivery: the key, the instance id, `X-Qory-Delivery`, the subject, how many events it held, how many were
  new, the status answered, and the batch's `X-Qory-Run-Configuration` when it had the shape
  of a digest. A delivery id the key has delivered before is answered `202` again, or `410`
  for a run retention has pruned, and nothing is stored; a run behind a gateway that may no
  longer serve its workspace is refused `410` `workspace_not_served` before this, a
  delivery recorded before included;
- on the run: the count of events, when the last one was received, and the last
  `X-Qory-Run-Configuration` that had the shape `sha256=` and 64 lowercase hex digits.

After the commit, and never failing the request: the key records the time, and the Forager
version and the contract version when the request named them (a request that names none
leaves what is recorded). A repeated delivery
records nothing on the key. The run's events are projected into the run, its connections and its log,
asynchronously; a projection that moves the run's last heartbeat records it as the key's last
heartbeat too, never moving that backwards (Liveness, below). Nothing of a request's headers beyond the above is stored, and neither the signature nor
the body is logged.

## The run endpoint: registration and reload

`POST /v1/runs` registers a run before it starts, and `GET /v1/runs/<run_id>` reloads its
run configuration (`ApiaryWeb.Contract.RegistrationController`,
`Apiary.Runs.Registration`). Both are signed as above. A run that goes through a gateway is
attached by it with `POST /v1/runs/<run_id>/attach` (The attach, below).

**The registration.** `Content-Type: application/json`, the media type compared exactly,
whatever its case and parameters (`415` otherwise), a body of at most 64 KiB, the
contract's `run-registration.schema.json`:

```json
{"version":1,"run_id":"0192f0c1-7d4e-7a2b-8c3d-4e5f6a7b8c9d","labels":{"forge":"git.example","repository":"acme/shop"},"about":{"title":"Fix the failing build"},"forager_version":"0.7.0","contract_version":1,"interval_seconds":30,"events":["*"],"time":"2026-10-10T12:00:00Z"}
```

The body is read strictly (`Apiary.Runs.Registration.parse/1`). Each rule it breaks is
`400` `{"error":"invalid_request","names":["<member>"]}`, which names the member and never
repeats a value, `"body"` for a member the contract does not name and a body that is not a
JSON object (the events endpoint's `400` carries no `names`): a member the contract does
not name; a `version` other than `1`; a `run_id` that is not a lower-case
UUID; `labels` that are not an object of at most 16, each key 1 to 64 of `a-z`, `0-9`,
`_`, `.` and `-`, each value a string of at most 256 bytes of UTF-8 with no NUL; an
`about` that breaks any rule of `about` (`Apiary.Runs.About.validate/1`, the rules under
"Assumed"), refused whole here where the fold drops the part that breaks one; a `time`
that is not a date and time in UTC to the whole second, `2026-10-10T12:00:00Z`; a
`forager_version` that is empty or holds a NUL; a `contract_version` that is not an
integer from 1; an `interval_seconds` that is not an integer from 1 to 300; `events` that
are not a list of strings that are not empty. `labels` and `about` may be left out, and
everything else is required. A `time` more than 300 seconds from the server's clock,
either way, is `401`, unsigned, as a GET's stale timestamp is.

The body has one of two shapes, told apart by its members alone. The direct shape is the
one above. The shape through a gateway has `version`, `run_id`, `time`, and optionally
`labels`, `about` and `attach_seconds`, and none of `forager_version`, `contract_version`,
`interval_seconds` and `events`. A body with any of those four is read as the direct
shape, so it must have all four and no `attach_seconds` (`"attach_seconds"` is the member
named then). `attach_seconds` is an integer from 1; left out it is the server's default,
and above the server's ceiling it is the ceiling
(`Apiary.Runs.Registration.attach_window/1`: `config :apiary, Apiary.Runs.Registration`,
`attach_seconds`, 600 unless set, and `max_attach_seconds`, 3600 unless set).

Which shape a key's node may send is decided by its recorded choice of gateway, resolved
as the records are now (`Apiary.Gateways.resolve/1`), never by the body: a node that goes
directly sends the direct shape, and a node whose choice resolves to a gateway the shape
through a gateway.
After the refusals every signed request gets, in the order of the events endpoint's table
(`413`, `415`, a header sent twice, `401`, `429`, the instance id, the contract version,
the body, the `time`), the first of these that applies is the answer:

| Status | When | Body |
|---|---|---|
| `409` | the `run_id` is that of a run of a workspace's queue, on the whole instance, in any state (waiting, claimed, handed over or ended), under any key (A run of the queue, below) | `{"error":"run_id_used"}` |
| `404` | the key may not open a run (`run.post_events`) | `{"error":"not_found"}` |
| `200` | a repeat: a run of this id that registered with the same bytes, by their SHA-256, under any active key of the node that registered it is given the answer it was given, and nothing is stored or admitted again | the run configuration |
| `410` | a run of this id whose events retention has pruned | empty |
| `409` | the key is a gateway's: a gateway registers no run, whatever the shape | `{"error":"gateway_key"}` |
| `409` | the shape through a gateway, from a node whose choice is direct | `{"error":"node_is_direct"}` |
| `409` | the direct shape, from a node whose choice is not direct | `{"error":"node_uses_gateway"}` |
| `409` | the node's choice is its workspace's default, and no default resolves | `{"error":"no_default_gateway"}` |
| `409` | the node names a gateway that may no longer serve its workspace (`Apiary.Access.may_serve?/2`) | `{"error":"gateway_not_serving"}` |
| `409` | the gateway the choice resolves to has no active access key | `{"error":"gateway_without_key"}` |
| `409` | a new instance beyond its node's instance limit (`Apiary.Nodes.admit/4`); the refusal is counted on the node | `{"error":"instance_limit"}` |
| `409` | any other run of this id: registered with other bytes, or by another node even with the same bytes, or created by events that came without a registration | `{"error":"run_id_used"}` |
| `503` | a managed workspace whose run configuration cannot be read, a run key that cannot be made for the gateway, or a run that cannot be stored: never a run without its policy | `{"error":"unavailable"}` |
| `200` | the run is stored | the run configuration, or for a run through a gateway its run key |

**A run of the queue.** A node pool's starter claims the runs a workspace queues (the
provisioner contract, `contracts/provisioner/v1` of `qoryai/integrations`). Qory Apiary
serves revision 1 of that contract alone: a request whose `X-Qory-Contract-Version` names
any other revision is refused `400` `unsupported_contract_version`, and each claim answer
has `revision` 1. Qory Apiary ignores a member of a request that the contract does not
define, at any depth, and keeps nothing of it: an offer is kept with its five members
alone. Qory Apiary reads every member that the contract defines. A request whose
`must_understand` lists any other member gets `400` `invalid_request`, and so does a list
that breaks the contract's bounds (Members a reader does not define). A claim answer is a request for a machine: `version`, `revision`,
`dispatch_id`, `pool_id` (the claiming key's node pool), `lease_until`, `run_code`,
`gateway_url` and `max_lifetime_minutes`, sent with `Cache-Control: no-store`, and nothing of the run, neither its `run_id`, its
`step`, its `access`, its `target`, its `subject` nor its `trigger`. The machine lifetime,
`max_lifetime_minutes`, is the most the run's sessions can take, from the time limits the
claim reads: the attach window of 25 minutes (the run code's 15 minutes from the claim,
then the run key's 600 seconds from the redemption), then for each session 30 minutes of
setup, its time limit and a margin of 90 minutes, over the most sessions the run's stage
can run, and one session more for the process that the run is of, where it starts
besides at take in and the claim kept it, at most the most the contract allows. A failed output
check starts another round
of the last loop that conditions do not pass over, and a later loop whose condition a
session meets starts at round 1, so the count takes each loop in turn as the loop that
restarts: the entries before it once, an earlier loop's body once per round, then, once per
round of that loop, its body and the longest count of the entries after it, counted the same
way. A restart counts as a round of the loop it restarts, also after a later loop ran again on
a new version of its input, so a loop runs at most its round limit of rounds and this count
covers every run. The count whose sessions take the longest is the run's. A run of one
Explore session of 15 minutes has 25 + 30 + 15 + 90 = 160 minutes. A run with no time
limit has 1480: the attach window and the backstop the attach sets, so a run that
attaches at the end of the window keeps its whole backstop. A run the claim gives the
build of its target's environment image (A run that builds its environment image, below)
has 4500 seconds more for the build (`Apiary.Dispatches.RunEnd.build_seconds/0`), at most
the contract's most, 10080: 235 minutes for that Explore run, and 1555 with no time
limit. The dispatch keeps it (`dispatches.machine_lifetime_minutes`). A claim may have
`offers`, 1 to 64 `machine_spec`s: the machines the pool can start. Qory Apiary keeps the
offers of the pool's latest claim (`nodes.offers`, null for a claim without them). A pool
that sends offers takes only a run whose machine type one of them fits (each number at least the
type's, the same `arch`, and `virtualization` for a type that needs it), and the answer
adds `machine` and `machine_spec`, the run's type and its spec, after `lease_until`. A
pool that sends no offers takes only a run of the instance's default type, a run queued on
the type that was the default then (`dispatch_runs.machine_type_was_default`), or a run
queued before machine types, and the answer has neither, so the starter uses its default
machine type. A run queued before machine types has no spec and is of the default type.
A claim may have `prebuild_image`, the prebuild image of the pool's machines, pinned by its
digest: at most 327 characters, ending in `@sha256:` and 64 lower-case hexadecimal digits.
Qory Apiary compares it as it is and never parses it. Only
a claim with `prebuild_image` is given a build (A run that builds its environment image,
below).
The documents of every run of the step `workflow` have `run_settings`, a stage's runs among
them, as the run contract requires (`documents.schema.json`).
`runtime` and `model` come from the first model choice in this order
(`Apiary.ModelChoices.Resolution`): a locked choice of the workspace, the workflow's choice
at the run's target, the target's choice, the workflow's choice at the workspace, the
workspace's (Workspace settings › Model), and the organisation's default. `model` and
`effort` are those of the session's tier: the `tier` of the workflow's entry in the stack
that the run's harness walk read, else `thinking`. A tier that chooses the newest model of
a family has that model's id, resolved once, at the claim: every later session of the run
has the ids of the claim, and no document names a family. `effort` is the chosen one, or the
model's highest value below it where the model lacks it, and is absent where there is none.
With no choice,
`run_settings` has `runtime` alone, the catalogue's default, and the run uses the machine's
local model provider credential. Each later session of a run of a stage with
`shared_run: true` gets its workflow's runtime and model in the next-session answer's
`model_choice`, which always has `runtime`, and, for a session on a provider other than
that of the run's default model provider credential, `model_provider_credential_name`,
the key the session starts on (`docs/contract/run-api.md`). A pool claims a run only with
the feature `factory` on (`dispatch.claim`), and `factory` needs `secrets`. The code that
builds `run_settings` runs with either feature off too: with `factory` or `secrets` off,
it builds the choice's `runtime`, `model`, `effort`, `provider_models` and `tiers` and no
key, and checks neither the chosen key nor the provider's endpoint. The documents of a
run of the step `workflow` have `time_limit_minutes`, an integer from 15 to 1440, after
`run_settings`, for a run with a workflow (`Apiary.Stacks.workflow/2`, or, with the workflow model, the
workflow of its stage entry) and `factory` on: the limit set for that workflow at the
run's target, else the one set at its workspace (`Apiary.TimeLimits`), else 180 minutes.
A run with no workflow, queued before such runs ended at the queue, has no
`time_limit_minutes`: Qory Apiary sets no time limit for session 1. After
`time_limit_minutes` come `shared_run`, `true` for a run of a stage with `shared_run: true`
and absent where it would be `false`, `base_held`, `true` for such a run that continues one
that paused in a session of its stage, and for a run of a work item in no stage yet, and
absent for any other, with `/base_held` in
`must_understand`, `unfinished_held`, `true` for a run of a process that starts besides at
take in, on an `event` or on `feedback`, and absent for any other, `session_access`, the
lower `access` of the run's entry and its process,
`read` or `write-no-push`, for a run of a stage with `shared_run: true` that has a target,
with `/session_access` in `must_understand`, and `type_settings`, the type settings of the
workspace's domain (`Apiary.Lingo.Domain.type_settings/2`). A software factory's run of a
stage entry of its process has `type_settings` with `full_suite`, `true` for a run
with a workflow that writes, of an entry in a loop or with `first_attempt: true`, else
`false`, and `false` for an entry with `full_suite: false`, in a loop's body too. A run of
no stage entry, and a run of a domain without type settings, have no `type_settings`. The
claim registers the run, and the run endpoint refuses, under any
key, a registration whose `run_id` is that of such a run, waiting, claimed, handed over or
ended, with the signed `409` `run_id_used`, decided first: before the stored answer to a
repeat and before the instance limit, the Forager contract giving the other causes and
their order. Qory Apiary reads "first" as the first of the run endpoint's checks, so the
lookup (`dispatch_runs.run_id`, unique on the instance, read across every workspace and
organisation) comes after the refusals every signed request gets, the body's `400` and the
`time`'s `401` included, so nothing is looked up for a request that does not verify or is
not fresh, and before every answer that depends on the key: the `404` of a key that may
not open a run, the repeat, the `410`, the resolution's `409`s and the instance limit. A
node's key, a node pool's and a gateway's, one of a workspace or of an organisation, are
given that one answer for such an id, and the answer never tells which kind of key asked
or what the key may do. The refusal stores nothing beyond what every verified request
leaves, the spent token of the key's rate and the instance's sighting
(`Apiary.Nodes.seen/3`): no run, no count of the node's instance limit, no use recorded on
the key. A lookup the database cannot answer is `503` `unavailable`. A run of the queue is
given its `run_id`, a fresh UUID, when it is queued, before anyone outside the instance
learns it, and the id never changes, so no registration can come between the queue and the
lookup.

The events endpoint holds such a run the same way. A batch whose subject is its `run_id`,
from a key that does not reach a run under that id, is `409` `run_id_used`, before or
after the claim, decided inside the batch's transaction after the `404` of a key that
may not post and before anything of the batch is stored. A key reaches the run when it is
a key of the run's workspace, or a gateway's that may serve the run's workspace
(`Apiary.Access.may_serve?/2`), at the workspace's level or the organisation's. Before
the claim (the run waiting, or ended before a claim) there is no run, so no key reaches
one, and every key is refused. After it the run is registered, and a key that
reaches it keeps the answer it had: the gateway that attached it is taken, another key of
its workspace, the pool's included, and another gateway that may serve its workspace are
`409` `wrong_gateway`, and a run whose events were pruned is `410`. A key of another
workspace, and a gateway that may not serve the run's workspace, are refused
`run_id_used`, and open no run under that id.

Qory Apiary sets `shared_run` true in the documents of every run of a work item with an
open change request, at any stage but Explore, and also for every run of a stage with
`shared_run: true`, with or without a change request, and for every run with access
`write` at a stage. It answers a next-session request with `session` 0 with `session` 1,
the claim's session, or with the end, and stores that answer for a repeat. At a stage
without `shared_run: true` the answer after the run's session is the end. It stores
`draft_version`, `base` and `base_version` and acts on a `base` of `conflicted` alone, and
it refuses with `400` `invalid_request` a `base_version` outside the form of a stored
findings base.

The claim registers the run, in the claim's transaction, with the run of the queue and
its dispatch held, through the gateway the pool's choice resolves to: the run's `run_id`
is the one the run of the queue was given, and so is its instance id; its labels and its
run variables come from the work item's target, with the variables its workspace and
target resolve to when the claim registers it (`Apiary.Variables.for_run_with_secrets/2`), a run that
builds its environment image included. Every variable reaches a walled run's agent under
its name, whichever level set it: the claim sends each under the name as typed and again
under its `AGENT_` name (`Apiary.Variables.Agent`), and in a walled run Forager gives the
agent the names that begin with `AGENT_`, with the prefix removed once (`AGENT_TEST_USER`
reaches the agent as `TEST_USER`). Forager gives the setup container every variable, with
`AGENT_` removed and a variable without the prefix of the same name winning; a setup
inside the agent's container receives only the agent's variables, and `QORY_RUN_SYSTEM`
and `QORY_RUN_REPOSITORIES` reach both, unprefixed (the description of `variables` in the
contract's `run-configuration.schema.json`, at Forager's commit `42f0a413`). The run
takes what it is about from the step and the work item, never from the
request. The claim encodes the run's documents once (the run contract's
`documents.schema.json`) and keeps the bytes on the registered run (`runs.run_documents`);
every redemption of the run code answers them as they are. The 201 of that redemption takes at
most 1 MiB, what the gateway's relay passes back: the claim measures the rest of the 201
with a run key of the run's grant and the server's keys, keeps 1,024 bytes free for a
second server key, and gives the documents the rest; the input of a run of the step
`workflow` leaves out its oldest comments to fit, and a claim whose documents cannot fit is
`503` `unavailable`. The registered run has no run key. The claim answers `run_code`: a run code, `qecr_` and 26 characters,
then `.` and the fingerprint of the instance's key, which the machine redeems once at
enrolment for the run key, within 15 minutes of the claim (Enrolment). The registered
run keeps the gateway the pool's choice resolved to (`runs.gateway_id`): the code is
bound to that gateway, and is redeemed only through its relay. The run key names the
gateway and the pool. It is made at the first redemption, issued then, with its attach
window of 600 seconds from then; until the redemption the run's attach window is the
code's 15 minutes, so a run whose code is never redeemed is lost at the code's expiry. A
claim is `409` `no_gateway` when the pool's choice of gateway resolves to none, and
claims nothing. A claim Qory Apiary cannot make, a run key that cannot be made for the
gateway's address among the causes, is `503` `unavailable`, after which nothing was
written. Both callers of the claim, qory and hive, send it again after a signed `503`
`unavailable`. When what the run is made from can no longer be formed, Qory Apiary ends the
run of the queue and its dispatch in the claim's transaction and claims the next run
that waits: run variables that break their rules for the target, or more variables of
its workspace and target than a run takes, 63 variables and secrets or 64 KiB (`variables_invalid`), a
work item whose ticket is no longer kept (`ticket_gone`), or an input that breaks the
explore contract's rules for it, or a run of a stage after Explore whose work item has
no target in a domain that requires one (`inputs_invalid`). A run of Explore needs no
target.

**A run that builds its environment image.** No run is queued to build an image ahead of
the runs that need it: a listing, an assign and a new node pool queue no run.
A run needs an environment image when it is a run of a work item whose target a live
collection of the workspace names with an `environment_ref`, in a workspace whose domain
has environment images (`Apiary.Lingo.Domain.prebuilds?/1`, the software domain), on an
instance with a registry. Images are kept per CPU architecture of the run's machine,
`amd64` or `arm64`: the run's machine spec's `arch`, or the default machine type's for a
run queued without a spec, read once per claim; none on an instance with no default type
(`Apiary.Dispatches.DispatchRun.arch/2`). The first such run of an architecture that a
claim of any pool takes while no image serves its target on that architecture and no
other run builds it is given the build (`Apiary.Environments.claim_image/4`). An image
serves a target on an architecture when a record of the workspace of that architecture
for a live collection of the workspace with that target has a `built_ref` that is the
collection's `environment_ref`. For a claim with `prebuild_image`, the record's
`prebuild_image`, the value of the claim whose run built the image, must also equal the
claim's, so a pool whose prebuild image changed builds the image again; a record stored
before the field existed has none, and is built again at the first claim with a value. A
claim without `prebuild_image` is given an image whatever value its record has, and never
the build: the run waits for a claim with a value. A collection moved to another workspace, or to
none, loses its records of other workspaces (`Apiary.Environments.forget_moved/2`), and
a record left behind in a workspace serves only that workspace, so the next run of its
target in the new workspace builds again. Every pool reads the same records, the
instance's pool included, so the pools of one architecture share a target's image and a
second pool builds nothing. Any run of the step `workflow` may be given the build,
whatever its stage; it keeps the machine type it was queued on. The claim writes on its
run of the queue the collection it builds for, the
first named collection of the target by id (`source_collection_id`), the pool that
claimed it (`pool_id`), the architecture (`environment_arch`), the claim's
`prebuild_image` (`environment_prebuild_image`) and the collection's
`environment_ref`, with `environment_ref_at`, the claim's time: these mark the run as one
that builds (`Apiary.Dispatches.DispatchRun.builds?/1`). The record, the environment
image's name and the run's end read the stored architecture, so a default machine type
an instance admin sets after the claim changes none of them. Every claim clears
`build_over_at`, and a claim of a run that builds nothing clears those columns.

**An image a week old.** A build updates every package of the image, so an image that
serves is built again once a week. The first claim that would give a run an image whose
`built_at` is more than 7 days ago gives it the build in its place, while no run builds an
image of that target and architecture and no build of it failed in the last day
(`failed_at`). The image stays on its record and serves every other run meanwhile: no run
is held on that build, and a claim that finds the build lock (below) taken, or that sends
no `prebuild_image`, gives the image. When the build lands, its image takes the old one's
place. When it fails, whether the exit has a reason of a build, the build passed its
limit, the run is lost or it passes its backstop, the record keeps the image beside the
failure, and the end of the run queues it again as after an image the registry lost
(below): with the attempt total raised by one, so the work item loses no attempt and its
stage does not stop, and once. The next claim gives that run the old image. A run that a
member cancelled is not queued again. A build that ended with no failure recorded, such
as a cancelled one, waits for no day: the next claim builds. A run that was queued again
for its image already, or that continues another run, is given the old image and never
that build, as it could not be queued again at its place.

Before a claim gives a run the build, it takes the build lock of the run's workspace,
its target and architecture, a transaction-level advisory lock, without waiting
(`Apiary.Environments.claim_image/4`): a collection listed with the target between two
claims leaves them one lock. Where a claim of another pool holds it, that claim
may be giving the build: the claim leaves the run waiting and passes it, and a later
claim takes it. With the lock, the claim reads the live builds again, in a new
statement, which sees a build that another claim committed meanwhile: the run is held,
and the claim leaves it waiting. So a claim never waits on another for a build. When it
gives the build, it makes the environment record of that collection and architecture
where there is none (`Apiary.Environments.make_record/2`), so the run's end can record
a failure on it, and keeps its lock on the record until it commits, whether it registers
the run or not. A claim locks one record at most: once it holds one, it passes every
later run that would build, and a later claim gives that build. The claim's lock on the
pool's row `FOR NO KEY UPDATE` makes two claims of one pool take turns. The unique index
`dispatch_runs_live_build_index` allows one run claimed or handed over whose build is not
over per workspace, collection, architecture and `environment_ref`, and
`environments_source_collection_id_arch_workspace_id_index` one record per collection,
architecture and workspace; both count a missing architecture as one value
(`NULLS NOT DISTINCT`). Every read and lock of the records and the live builds that a
run or a member makes names the run's or the target's workspace.

A run's build is over once the record of its `dev.qory.run.built` report has committed,
whether the report was stored on the environment record or refused
(`Apiary.Dispatches.Built`); at its first stored `dev.qory.session.started` event when it
has no stored report; or at the end of a run whose report is stored and not yet
recorded. The run's
`dispatch_runs.build_over_at` is set once: by the transaction that writes the report's
record, which stores the image in the same commit, so a held run waits until the image
is stored and is then given the stored image, or the build where no image serves it; or
by the receiver, in the transaction that stores the first session start of a run with
no stored report (`Apiary.Runs.Ingest`), where it locks the run of the queue
`FOR NO KEY UPDATE` before the run's row, and a duplicate or a conflicting event sets
nothing. The lost-run check records a stored report that no projection recorded once it
was received more than 10 seconds before. A run that ends with a stored report and no
record of it yet has the report recorded by its end, in the end's transaction
(`Apiary.Dispatches.RunEnd`); where that record raises, the end rolls it back and sets
`build_over_at` alone. Its push ends at the stored event (below), at or before
the moment `build_over_at` is set. The run goes on, and builds for no other run from
then on. A run whose lease lapses, or that a release gives back, waits again and records
no failure: waiting, it holds no run, and the next claim gives the build again.

The documents of a run that builds have `build`, after `deliver` and before `inputs`
(`ApiaryWeb.Contract.DispatchAnswer`): `environment_ref`, the ref it builds;
`image_destination`, `<QORY_REGISTRY>/<instance>/<organisation>/targets/<target>`; and
`environment_destination`, `<QORY_REGISTRY>/<instance>/<organisation>/environments/<key>`,
or, where an environment record of the run's workspace has an environment image under
that name (`environments.environment_image`), `environment_image`, that image by its
digest (`Apiary.Registry.RunAccess.destinations/1`). `<key>` depends only on what goes
into the environment image and where it is kept: the organisation, the workspace, the
`environment_ref` and the CPU architecture the claim wrote
(`dispatch_runs.environment_arch`), so the runs of one workspace on one architecture
share it, and two workspaces never share one (`Apiary.Registry.Names.environment_key/4`).
A build of another target of the workspace, by any pool, with the same `environment_ref`
and architecture is sent the `environment_image` that an earlier build reported, and
builds only its target's layer on it. Each record keeps the environment image that its
last good build reported, and any record of the workspace, of any collection or
architecture, counts; where several have one, the one built last. Once a build's report
is recorded, its environment image is the one built last, and the claims after it send
that one.
They are the names the run's registry tokens grant and its path rules list: the claim
computes them once, and the token route, the run configuration and the check of the
run's `dev.qory.run.built` read them from the documents, so a change after the claim
moves none of them. A run whose documents have no `build` has them computed as the claim
computes them. Where an instance admin saved a
largest prebuilt image in Instance settings › Configuration, `build` also has
`largest_prebuilt_image_bytes`, that number of GB at the claim times 1,000,000,000; with
none saved the member is absent. With `build`, the documents have `must_understand`
listing `/build`, so a machine that cannot build refuses the run instead of starting it
without its image. No other run has `build`. The run's target is made in its
workspace where the workspace has no row of it, as the target image's name is made from
the target's public id. The instance's registry name, the `<instance>` part, is made at
the first claim that gives a build where it is not made yet; a claim where it cannot be
made, or where the run builds no image for its target as its registry rights read it, is
`503` `unavailable`. The registered run is given no image (`runs.configured_image` nil)
and its run configuration names none: its gateway switches the run to the image it
built. A run that builds in a workspace that serves no run configuration is given, at its
attach and on its reloads, the workspace's default policy, in `observe` with no rules,
composed with the registry's members; where that document cannot be composed, its attach
is `503` `unavailable`. Its attach adds 4500 seconds to its backstop
(`Apiary.Dispatches.RunEnd.build_seconds/0`, Liveness), and its claim adds them to its
machine's lifetime (`max_lifetime_minutes`, above).

A run builds only on an instance with a registry (`Apiary.Registry.configured?/0`): the
`registry` feature on, and `QORY_REGISTRY` set to an address whose host has a dot or a
port, or is `localhost`. On any other instance no claim gives a build, no run is held for
one, and a run of the step `workflow` starts in its pool's default image.

**A run's registry credentials.** A run through a gateway on an instance with the
`registry` feature has the host credential `registry` in its run configuration
(`Apiary.Registry.RunAccess`, `Apiary.Registry.Credential`): `scheme` `basic`, the run's
public id as `username`, the host of the instance's public URL and the path
`/registry/token`. Its tokens may pull its target's image name. A run that builds also has
`registry_build`, with `build_only: true` and the user name `<public id>.build`, whose
secret is made and sealed apart from the first and stored as its SHA-256 in
`runs.registry_build_credential_sha256`. Only `registry_build` tokens may push: to the
target's image name, and to the environment image's name where the run's documents have
`environment_destination`, whatever another build records under that name meanwhile;
where they have `environment_image`, they may only pull it. Its push ends once the run has a stored `dev.qory.run.built` or
`dev.qory.session.started` event, whichever comes first; it then
may pull its target's image name alone. The `registry_build` entry comes from the claim alone, never from the
run's events or its target's names, so it stays in the run's configuration for the whole
run, a reload after `dev.qory.run.built` included: Forager refuses a reload whose
credentials differ from the run's start, and leaves the entry out of its proxy from the
run's image switch on. Every run with the `registry` credential and a target has the
path rules `/v2/T/manifests/sha256:*`,
`/v2/T/blobs/*` and `/v2/T/referrers/*` for its target's image name `T`. A run that builds
also has `/v2/T/manifests/<run id>`, the tag it pushes, and the same four rules for its
environment image's name, whether it may push there or only pull.
A token that grants push has an `exp` 120 seconds after its issue, and a token that grants
no push 900 seconds after (`Apiary.Registry.Token.lifetime_seconds/1`), so a push right
that ends during the run lasts at most 120 seconds more. `/registry/token` answers
`expires_in` 10 seconds less, 110 and 890 (`Apiary.Registry.Token.expires_in_seconds/1`):
the client counts `expires_in` from when it receives the token, and the registry checks
`exp` with no leeway and refuses an expired token with `401` and no challenge, which the
client does not retry. With the margin, the client fetches a new token before the
registry treats the one it has as expired.

**The run's harness.** The documents of a run of the step `workflow` have `workflow` and
`harness_hidden` together, or neither. A test work item's run has the workflow of the built-in
harness (`Apiary.Harnesses.Builtin`), whatever the stacks. With the workflow model on, a
run of a stage has the workflow of its stage entry (`Apiary.Stages.run_workflow/1`),
whatever the stacks. For any other run, `workflow` is the workflow of the one stored
stack with a workflow at the run's places: its workspace, and its target when it has one
(`Apiary.Stacks.workflow/2`). With no such stack and the workflow model off, it is the
first workflow of the first stage of the workspace's current process version. Any other
run has no workflow, and the run contract requires one, so the run ends when it is
queued, before it starts, with the end cause `harness_unresolved` and the case's code,
and no claim takes it (`Apiary.Harnesses.WalkJob.queue/2`,
`Apiary.Stacks.workflow_or_cause/2`): `many_stacks` for two or more such stacks;
`no_stage_run` for no such stack with the workflow model on; `no_process` for no such
stack with the workflow model off and no process version; and `no_first_workflow` for
no such stack with the workflow model off and a version with no first stage with a
workflow. A run with no workflow queued before such a run ended at its queue has a walk
resolved with no workflow, and its documents have none of the four members. A run with
a workflow waits
until a job has walked its harness (`Apiary.Harnesses.Walk`); a claim takes no run whose
walk has not resolved, and a walk that fails ends the run before it starts, with the end
cause `harness_unresolved` and the failure's code. The walk takes the first of four.
First, the target's harness file, under every harness choice. Second, a stack chosen for
the run's target (`Apiary.Stacks.chosen_for/4`): its stored document applies and is the
documents' `harness`. Third, the workspace's harness choice, else the harness its
organisation shares with every workspace: its document applies the same way. Last, the
Qory harness: the repository the instance sets (`QORY_HARNESS_URL`) on the branch
`main` (`Apiary.Lingo.Domain.Definition`), at the stack
the workspace recorded, else `core` (`Apiary.Organisations.Workspace.qory_stack/1`). A
workspace records its stack when it is made from the Qory template. A workspace of the
software domain made before the stack was recorded gets `software` on the upgrade,
unless it was made from a template of a harness repository. A stored
document's base is read at the `ref` of its row's version (`Apiary.Stacks.version_ref/3`):
the Qory harness and a harness repository at the branch, tag or commit saved. The
documents' `harness` has the commit of that `ref`, never a branch or a tag: for the Qory
harness and the built-in harness of a test work item, the commit the claim reads (a ref
at a full commit id needs no read); for a harness repository, the commit the walk read
when the run was queued, which the run's pin records. A claim's read that times out,
finds no address or connection, or gets `429`, `500`, `502`, `503` or `504` leaves the
run queued, and the run ends if the reads still fail 10 minutes after the first failure.
If the claim has no time or requests left for the read (`late`, `no_calls`), the run
stays queued with no failure recorded. Any other failed read ends the run before it
starts, `harness_unresolved`, with the code `ref_missing` for a ref the repository does
not have, else `harness_unreadable`. The walk reads the target's harness file at the
target's head, in a workspace whose domain has harness files and for a target that a live
collection of the workspace has; the version that read returned is the run's
`target_version`, whichever harness then applies. A file whose harness section has
`extends`, or lists modules without it, applies, and the documents have no `harness`: the
machine composes the file at `target_version`. A file with neither is passed over. A
stored document or the Qory harness is the documents' `harness`, as `{"harness": <section>}`. The owner of a stored
document is the organisation of the person who saved it, when that person saved it as a
member acting in that organisation; for an instance admin who saved it with no such
membership, it is the instance's organisation; it is unknown once the owner organisation
is deleted. `harness_hidden` is `true` when a stored document applies and its owner is not
the run's organisation. A document the instance's organisation owns is hidden from the
runs of every other organisation, whether the instance has one organisation or several,
and an unknown owner is never the run's organisation. Workspace settings › Harness and the
set-up's Harness step write a stored stack at the workspace's level, and so do tests and
the demo (`mix apiary.demo.console`, which stores one for the workspace Main); no
endpoint sets one. A stored document's `bind` is set by kind, then by role, as the run
contract's `harness_section` has it: `agents`, `commands` or `skills`, each with its roles
set to the name of one entry of that kind, such as
`bind: {agents: {developer: web-developer}}`. An `agents` role may be set instead to a
list of 1 or more agents, for a group role, such as
`reviewers: [copy-reviewer, legal-reviewer]`. The save fails for a list on a `commands`
or `skills` role, and for an empty list. A flat key such as `agents/developer`, and
another kind, pass the save: the run contract's schema does not refuse a member that it
does not define. A list on an `agents` role that is not a group passes the save and
fails when the machine composes the harness: only the module manifests define which
roles are groups.

The starter says it started the machine for the dispatch (`dispatched.schema.json`)
before the dispatch's `lease_until`, and that hands the dispatch over; so does the first
redemption of the run code before `lease_until`. The optional `machine_type` of
`dispatched` is the vendor's type of the machine the starter started, 1 to 64 printable
ASCII characters without a space. The first `dispatched` stores it on the dispatch
(`dispatches.vendor_machine_type`), and the run's page shows it to instance admins only.
A body with any other value gets `400` `invalid_request`. A dispatch handed over keeps no
lease: it never goes stale, and its slot stays held until its run ends. The refusals of
`dispatched` come in the contract's order: `403` `forbidden` for an unknown dispatch,
another pool's, or a key the action is refused to, one answer; `410` `gone` for a
dispatch that ended; `409` `lease_expired` for a dispatch not handed over that is stale
or past its `lease_until`; and `503` `unavailable` last, after which nothing was written.
A lease that lapsed unswept is freed first, and that is committed: the run waits in its
queue again, and is answered `410` `gone`. A dispatch handed over accepts `dispatched`
whatever its `lease_until`, and records only the first one: its time, its `external_*` and its
`machine_type`. When a run
leaves the claim other than by its handover, its lease lapsing or a release ends its
registered run `failed`, with the reason `lease_lapsed` or `machine_not_made`, and the
close of its work item ends it `cancelled`, with the reason `closed`; either way the code
redeems nothing from then on, and a machine that redeems it is a late machine. The run
keeps its id, its number and its page. A failed run leaves the run of the queue, which
waits again as a new queued run with the next number.

Once handed over, such a run ends with its registered run, in one of three ways, the first
to come deciding (`Apiary.Dispatches.RunEnd`): its `dev.qory.run.exited` once folded,
whatever its state, ends it `run_ended`; a `dev.qory.run.refused` once folded ends it
`run_refused`; and the lost-run check ends it `lost`
when its gateway never attached it by its `attach_by`, when it has no exit by its
backstop (Liveness), or when it went
600 seconds without a heartbeat after its attach and before an exit: with the gateway
down, no exit reaches Qory Apiary, and that end frees the slot. A heartbeat stored and
not yet folded counts by its arrival. Such a silent run is `lost` for good: its registered
run is set `lost` and its backstop moved back to the end of its silence, and no heartbeat
or start folded after that end brings it back, whenever it arrived; its exit still changes
the record.

A run that builds its environment image and whose image was not recorded ends as any run
does, and records its end as its last build's failure on the environment record of its
collection and of the architecture its claim wrote (`Apiary.Environments.record_end_failure/3`),
with no reason: `lost` when the lost-run check ends it at its `attach_by`, after its
silence, or when its machine stopped before it redeemed the run's code, and `timed_out`
at its backstop; for an exit, `lost` when the exit is `lost`, and `failed` when it is
`failed` with a reason of a build: `build_config_missing`, `build_config_refused`,
`build_commands_failed`, `build_platform_failed`, `prebuilt_image_too_large`,
`environment_image_missing` or `prebuild_failed`, the code of builds recorded before the
four that say on whose side the cause is. qory ends a run whose build passed the build's
limit `cancelled` with `timeout`: that is `timed_out` where an image still serves the
target. Any other exit, a build past its limit where no image serves, a refusal, a run
whose image was recorded, a run whose build was over before its end and a run that
stored its report before its end record no failure. The record keeps its last good
build. A run whose `environment_ref` is older than the record's image's
(`Apiary.Environments.newer_build?/2`) records no failure, and so does a run
whose reported image is the record's (`Apiary.Environments.built_by?/2`), whether its
report came before its end or after it.
While the run's `environment_ref` is still its collection's and no image serves the target
on that architecture, the runs held on the build
then go on (`Apiary.Environments.build_failed/6`): after the first loss of that ref,
`lost`, while a live pool that serves the workspace runs machines of that architecture,
whether or not the pool that claimed the run is deleted, the record keeps the ref as
`lost_ref`, no run ends, and the next claim of such a pool gives one of the held runs
the build again. A failure (`failed` or `timed_out`), a second loss of the ref, or a
loss while no live pool serves the workspace on that architecture clears `lost_ref`, and
the waiting runs of that architecture held for the target end `build_failed`, with the
outcome `error` (`Apiary.Dispatches.end_held/5`). Where a record of the target's
collections for that architecture keeps an image of the target from its collection's
`environment_ref`, no run is held, and the run that built is queued again (An image a week
old, above). A waiting run of the other architecture is left as
it is. A run that comes to wait later gives the next claim of a pool of its architecture
a build again. After an end that records no failure, the runs that were held wait on no
run: the next claim gives them the image where one was recorded, else gives one of them
the build. The check and the projection's end of a run that builds
hold the connections and then the collections of its target that name an
`environment_ref` `FOR SHARE`, by id; then the run's work item and the work items in
Explore whose runs wait on its build, `FOR UPDATE`, by id, in one statement; then that
record `FOR UPDATE`, before the run of the queue (`Apiary.Environments.hold_build/4`). So
the end and the record of a build's report take turns at the record.

A build whose claim sent it `environment_image`, and whose exit is `failed` with the
reason `environment_image_missing`, records that failure as above; in the same
transaction, the environment image is cleared on every record of the run's workspace
whose environment image has that image's registry name, at any digest
(`Apiary.Environments.forget_environment_image/3`); records of other workspaces keep
theirs. The next claim of a build with that name then sends `environment_destination`,
and that build pushes the image again. The end locks those records last, after the run
counter, `FOR UPDATE SKIP LOCKED`, in one statement, so it waits on no path: a record
another transaction holds keeps the image until a build sent it from there ends the same
way.

A claim takes its workspace's run counter in its free, for a lapsed run that waits again
(`Apiary.Dispatches.Queued.requeue!/2`), before it makes the record of a build, while
two ends take a record before that counter: the end of a run whose exit says its image
was missing, for the next run of its take in; and the end of a run that builds, for the
run queued again after it, or, with the workflow model, for the next run of its stage.
While a run's build is not over and its `environment_ref` is still its collection's, no
claim of any pool of its architecture makes its record; once its build is over or the
collection's ref moved on, a claim may give another run the build there. So a claim and
one of these ends can wait on each other, and Postgres refuses one of them
(`deadlock_detected`). The records that the end of an `environment_image_missing` build
clears come after its counter and wait on nothing, and a claim takes the build lock
without waiting and locks one record at most, so neither adds a cycle. The refused side
writes nothing and is tried again: a refused claim is `503` `unavailable`, and its
caller claims again; a refused end is logged, and the lost-run check ends the run at its
next tick, about 15 seconds later, by the exit that is stored
(`Apiary.Dispatches.RunEnd.lose/3`). The lost-run check runs on every
instance; a configuration that turns it off leaves such a run handed over.

When a run of the queue that was handed over ends, its dispatch ends with it,
with the same end cause, a stale dispatch of it with `run_ended`, and the slot the
dispatch took at its claim is freed once (`dispatches.slot_freed_at`, set only where it is
empty). An end after the first changes none of them. A run of the queue takes no outcome:
the outcome endpoint answers a pool's key for a run the pool claimed `404`, as it answers
a key for a run the key is not bound
to, and stores nothing (`Apiary.Runs.Outcome`). A node's keys keep the outcome endpoint
for the runs the node registers itself. Each end locks the run of the queue, then the
registered run, then writes the dispatches; an end by an exit or by the lost-run check
first locks the run's work item `FOR KEY SHARE`, or, for a run that builds, its target's
collections, the work items and the environment record as the paragraph on a run that
builds its environment image says; the end of a run whose
exit reason is `image_missing` holds the collections of its image, its work item
`FOR UPDATE` and the environment records of its image first. So two ends of one run take
turns, and an exit that comes as the check
loses the run is either taken first, its end cause `run_ended`, or after it, the end cause
staying `lost`.

A run that builds reports the image it built in its record, `dev.qory.run.built`, with
`image`, pinned by its digest, `size`, `commit` and `environment_ref`, and
`environment_image` where it has one (`Apiary.Dispatches.Built`). The projection that
folds it stores the image on the environment record of the run's collection and of the
architecture its claim wrote, after its pass has committed and before the run's end, in a
transaction that holds that record: the image, its size, its commit, the
`environment_ref` reported, as it is, the `environment_image` reported, or none, the
`environment_ref` its claim gave the run to build (`built_ref`), when it was recorded, the
target the run was registered for, and when the run took the `environment_ref` it built
(`built_queued_at`). The last failure and the lost ref (`lost_ref`) are cleared, nothing
is queued, and the workspace's waiting claims are told,
so the later claims give the runs held on that build the image. The run that built the
image is not given it here: its gateway switches it to the image. Only the event of a run
registered for a run of the queue that builds and was handed over is stored, whether its
run of the queue has ended or not, so an event that arrives after the exit, or after the
lost-run check ended the run, is stored as one that arrives before it. The event of
any other run is kept with the run's other events, and records nothing; so does an event
whose `image` is not a lower-case name of at most 255 characters with `@sha256:` and 64
lower-case hexadecimal digits, whose `size` is not an integer from 1 to 2^53 - 1, whose
`commit` is not 40 or 64 lower-case hexadecimal characters, or whose `environment_ref`
is not 1 to 200 characters or contains U+0000, or whose `environment_image` breaks the
rule of `image`. So does an event whose `image` is not at the run's `image_destination`:
its name before `@sha256:` must be exactly the `image_destination` of the `build` of the
documents the registered run keeps; and one whose `environment_image` is not at exactly
its `environment_destination`, or is not exactly its `environment_image`. Such an event is
logged as a warning with the run's public id. Of two such events of one run, the lower
sequence counts, and only the projection that folds it stores it: a later projection of
the run, and a rebuild of its projection, store nothing. A build whose run took its
`environment_ref` before the run that made the record's image took its, and the build
already on the record, change nothing.

A run of a work item that started in the image an environment record gave it, whose
`dev.qory.run.exited` is `failed` with the reason `image_missing`, ends `run_ended` as
any exit ends it, and in the same transaction the image is cleared from the records of
the run's workspace, of any architecture, built for the run's target with that image,
so no run is given it again. No build is queued: the next run of the work item's take in
is queued with the attempt total raised by one, so the work item loses no attempt:
attempt 2 of 3 ends, attempt 3 of 4 waits (`dispatch_runs.image_requeue`), and the next
claim of a pool of its architecture gives it, or the run it is held on, the build of that
image. The next run keeps the change request that a member named for the run, and the
comments that went with it. The run's explore input counts only the runs of the take in
that started, so that run's `run` is `{"attempt": 2, "of": 3}`, within the explore
contract's 1 to 3 of 3. A second `image_missing` on a run queued so ends it with no
requeue. No run is queued while the work item is not in Explore, is in another workspace
or at another take in, for a run of a stage while its stage waits for a person, or where
the same process has a newer run in the same target. A run of another process, such as one
for a conflict, runs beside it and stops no requeue. That end first holds the connections
and then the collections of those records `FOR SHARE`, by id, then the run's work item
`FOR UPDATE`, then those records `FOR UPDATE`, by collection and then architecture, before
the run of the queue. An end by the lost-run check that read the run before its exit was
folded, and so holds none of them, ends nothing; the projection's end, or the next check,
ends it.

A run its gateway refused before it started (`dev.qory.run.refused`, with a code such as
`model_key_missing`) ends `run_refused` at its first refusal and is not queued again. The
projection that folded the refusal ends the run of the queue after its pass has committed,
in a transaction that locks the run of the queue, then the registered run, and nothing
before them: it writes the run of the queue once. The run of the queue keeps the refusal's
code as `end_detail` (nil when the event's code is not a code), and its dispatch ends with the same end cause; the slot is
freed once. The registered run stays failed with the code as its reason and `refused_at`. The starter's
release of the dispatch after this end is `410` `gone` and queues nothing, and the claim
never offers the run again. A refusal that comes after any other end, or while an exit
decides over it, changes nothing: the run keeps the end cause that came first. A
refusal folded whose end the projection did not write is ended by the lost-run check at its
next tick. A work item's Explore reads a
run ended `run_refused` as a run with no result and the outcome `error`, as it reads the
end causes of a claim that cannot form a run (`Apiary.WorkItems.Explore`).

The stage's lines and Explore's tab read three codes further (`Apiary.Runs.StartRefusal`):
`wall_required`, by where the run's pool is; `internal`; and `credential_conflict`, whose
`names` are the credentials of the run configuration that claim one host together. Each
name is read back from the rows the claim wrote for the refused run: `secret-N` as its
secret's name (`run_secrets`), a model key's credential as the Model keys page names the
key (`run_model_keys`), and a work, push or harness entry as the title of its integration
(`run_credentials`). Two names of which one is a secret are named in the line; any other
conflict reads as a code Qory Apiary does not know, the conflict of one credential's two
apply items too, whose `names` hold that credential alone. The gateway writes the three
in its own `run.refused` for a run the server registered, with no `status`
(`events/run.refused.schema.json`, at the commit in `.forager-contract-ref`).

The release gives a run back (`release.schema.json`), with the starter's `reason`, in one
transaction (`Apiary.Dispatches.Release`). A release is accepted only before the
handover: before `dispatched` and while the run code is unredeemed. The refusals come in
the contract's order: `403` `forbidden` for an unknown dispatch, another pool's, or a key
the action is refused to, one answer, decided before any lock and writing nothing; then a
lease that lapsed unswept is freed, and that is committed whatever follows; `410` `gone`
for a dispatch that ended, or of a run that ended; `409` `machine_exists` for a dispatch
handed over, by its `dispatched` or by the redemption of its run code; `409`
`lease_expired` for a dispatch that is stale or past its `lease_until`; and `503`
`unavailable` last, after which nothing was written. Else the signed `204`, with no body:
the dispatch ends `released`, its slot is freed, its registered run ends `failed` with
the reason `machine_not_made`, and the run waits again, as when its lease lapses: a run of
the step `workflow` with the same `run_id` and `queued_at`, its work item left exploring.
A release of a run that builds records no failure on its environment record: the next
claim gives the build again. Qory Apiary keeps every release's reason in its audit entry
and on the dispatch, and the page of the failed run shows it. A release holds its run's
work item before anything of the queue, then locks as `dispatched` does; a work item is never locked after
a run of the queue, so a release, a close, `dispatched`, a redemption and the sweep take
turns, and of two releases at once one acts and the other is `410` `gone`.

The machine log is what the machine a starter created for a dispatch wrote, uploaded once
per dispatch, before or after the dispatch ends, whether or not a run opened
(`machine-log.schema.json`, `Apiary.Dispatches.MachineLogs`). The body is `version` 1,
`time`, `log`, text of at most 786,432 characters with no U+0000, and an optional
`truncated`; a body without one of the first three, or with a value of the wrong form, is
`400` `invalid_request`, and a body over 1 MiB is `413`. The refusals come in the
contract's order: `403` `forbidden` for an unknown dispatch, another
pool's, or a key the action is refused to, one answer; `409` `machine_log_exists` for a
dispatch with a machine log already; and `503` `unavailable` last, for a file that could
not be written, after which nothing was kept. It is never `410` `gone` or `409`
`lease_expired`. Else the signed `204`, with no body. The text is kept as sent, as a file
named by the dispatch id alone, mode 0600, in the folder `APIARY_MACHINE_LOGS_DIR` names
(`Apiary.Dispatches.MachineLogStore`), and a row of `dispatch_machine_logs` keeps its size
in bytes, `truncated` and when it was uploaded, linked to the dispatch and through it to
the run. With no folder set, every upload is `503` `unavailable` and one log line says the
variable is not set: nothing is kept and nothing is dropped unseen, so the starter's next
upload succeeds once the folder is set. The starter replaces each line that contains
`qak_`, `qrk_` or `qecr_` before the upload; Qory Apiary keeps the text as sent. Only an instance admin reads a
machine log (`Apiary.Dispatches.machine_log/2`). The retention job deletes a machine log
`MACHINE_LOG_RETENTION_DAYS` days after its upload, 30 unless set, from 1 to 365, or the
value an instance admin saved, file then row, and an hour-old file whose row is gone; the
purge of an organisation or a workspace deletes the files of its machine logs before its
rows. No audit entry is written for an upload. Once the log is kept, a dispatch handed over
whose run has not redeemed its run code ends that run at once: the run is `failed`, with
the reason `machine_stopped`, and its run of the queue and the dispatch end `lost`, as the
lost-run check ends them at the code's expiry (`Apiary.Dispatches.RunEnd.machine_stopped/1`).

The machine end is what the starter reports about the removal of the machine it created for
a dispatch (`machine-end.schema.json`, `Apiary.Dispatches.MachineEnds`): `deleting`, the
removal was requested and the machine may still exist; `gone`, the starter confirmed that
the machine no longer exists; `delete_failed`, the removal failed and the machine still
exists. The body is `version` 1, `time` and `state`; a body without one of them, or with a
value of the wrong form, is `400` `invalid_request`. The refusals come in the contract's
order: `403` `forbidden` for an unknown dispatch, another pool's, or a key the action is
refused to, one answer; and `503` `unavailable` for a report that could not be stored,
after which nothing was written. It is never `410` `gone` or `409` `lease_expired`. Else
the signed `204`, with no body. Every accepted report replaces the state on the dispatch,
`machine_end_state`, and its time, `machine_end_at`, in the order the reports take the dispatch's row lock; `gone` is final,
and a later report changes nothing and is still `204`. The trail keeps three entries of
`dispatch.machine_end` for a dispatch at most, about the pool: its first report, its first
`delete_failed` and its `gone`. After each accepted report that the dispatch does not keep
as `gone`, Qory Apiary broadcasts a message on the topic of the run registered at the claim,
and the run's page shows the state in the Stop machine row
([ui.md](ui.md), The run page). The access action reaches every node pool's key, enrolled
before or after, through the role `pool_key`.

No run is stored on any refusal. The run configuration is read before the transaction,
outside the node's lock; the instance limit is checked inside it, first, under the node's
row lock, so a request both refuse is refused by the limit. A node runs one instance at a
time, a pool up to its limit, and an instance counts while one of its runs is alive. Two
registrations of one run
at once store it once: the other is a repeat when its bytes and key are the first's, and
`run_id_used` otherwise. A repeat whose run configuration is no longer stored, because its
target was deleted, is given the configuration in force now for its labels. An
exception while the registration is read or stored is logged as "a registration could not
be stored: <Module>", the exception's module and nothing of the request; a `503` because
the run configuration could not be read logs nothing.

What is stored, in one transaction, before the answer: the run, in the key's workspace, in
state `pending`, under the key, on its node and the instance the request claimed
(`Apiary.Nodes.placement/2`), with `registered_at`, when this server took it, the
registration's labels, `about` and `interval_seconds` (`registration_labels`,
`registration_about`, `registration_interval_seconds`), the SHA-256 of its bytes (`registration_digest`), by which a repeat
is told from another registration, and the digest of the run configuration it was given
(`registration_answer_digest`). Its `forager_version` is the one `User-Agent` names, else
the body's, and its `contract_version` the header's. The projector never writes these
fields, so a rebuild keeps them. The run's projection starts at sequence 1: the registration stands
for the record's sequence 1, `dev.qory.run.registered`, which is never posted
(`Apiary.Runs.Run.projected_from/1`), so its events count from sequence 2; a run its
batches created starts at 0. Until an event is projected, whichever start the run has,
the run page's Details give the count of its events alone, with no time it is projected
through. After the
commit, and never failing the
request, the key records the time and the versions, and the run is broadcast as changed.
The run's batches are stored on the same row, and its `run.started` moves it to
`running`.

**The answer** to a registration and to a reload is a signed `200`,
`Content-Type: application/json`, whose body is the run's run configuration, with
`X-Qory-Run-Configuration: sha256=<lowercase hex>` and `ETag: "sha256=<hex>"` (the same
string, quoted), always, `X-Qory-Configuration`, and `Cache-Control: no-store,
no-transform`:

```json
{"version":1,"security_policy":{"version":1,"egress":{"mode":"enforce","allow":["api.example"]}}}
```

With deny rules the `egress` section carries `deny` after `allow`, the hosts the gateway denies
before it consults `allow` or the mode:

```json
{"version":1,"security_policy":{"version":1,"egress":{"mode":"observe","allow":["*.example"],"deny":["tracker.example"]}}}
```

The body is the bytes that were stored when the policy was last changed; nothing is rendered
for a request, so the digest is of exactly what is sent. It is the configuration of the
key's workspace for the target the registration's labels name, by the workspace's
domain (`Apiary.Lingo.Domain`), whose software domain reads `forge` and `repository`. A
target the workspace has not seen, one with neither rules nor a mode override, and
labels that name none (or one label of the two) get the workspace's baseline.
`egress.mode` is the workspace's, unless the target overrides it, with `observe` or
`enforce`; a target that does not follows the workspace, later changes of the
workspace's mode included, and a target the workspace has not seen gets the
workspace's. The rules resolve the same under either mode: a locked rule of the workspace
holds in a target's document whatever its mode, and a deny holds in either mode, since
`egress.deny` is decided first: under `observe` the gateway denies what `deny` names and
nothing else, and `allow` says what `enforce` would reach. `about` never selects a policy:
the policy is chosen by the registration's labels alone.

A workspace with no version yet, or any workspace on an instance without the
`security` feature, and a key `Apiary.Access` refuses `run_configuration.fetch` serve no
run configuration: a registration is answered `{"version":1}`, the document of no policy
(`Apiary.Policy.Render.no_policy_document/0`), with its digest, and nothing is rendered.

**The image.** A run of a workspace's queue that does not build (A run of the queue,
above) is given the image recorded for the run's target and the CPU architecture of its
machine, whichever pool claimed it (`Apiary.Environments.image_for/3`): of the builds for
that target and architecture, the newest whose
`environment_ref` (`built_ref`) is its collection's `environment_ref`; with none, no
image, and the run starts in the pool's default, the machine's default image. A
machine type sets the size of the machine and, by its architecture, which image a run
is given, never an image by name. The claim chooses the
image and keeps it on the registered run (`runs.configured_image`), and the attach gives
the run that image; a run claimed before that rule has it chosen at the attach. A run
that builds is given no image (A run that builds its environment image, above). A run whose `run.exited` has
the reason `image_access_denied`, `image_rate_limited` or `image_registry_unreachable`
ends as any exit does: a build or a new run pulls from the same registry, so no build is
cleared, and nothing is queued again.

**A run held for its build.** In a workspace whose domain has environment images, a
waiting run of a work item whose target a live collection names with an
`environment_ref` is held on the run that builds that `environment_ref` for the CPU
architecture of its machine, while that run is claimed or handed over, its build is not
over, and no image of that architecture serves the target
(`Apiary.Environments.held/2`): no claim of any pool takes it, and a claim that reads it
before the build starts and finds it held after leaves it waiting
(`Apiary.Environments.claim_image/4`, `:held`). A waiting run of the other architecture
is not held on that build. Once the build is over, the held runs are let go while that
run goes on: the next claims give them the image where one was recorded. With no live run
that builds, a waiting run is not held: the next claim of a pool of its architecture
gives it the build (A run that builds its environment image, above), so a key change
while runs wait is built by the next run of each architecture that a claim takes, and so
is an image that serves no run once a build is over: one the registry lost, or none, for
a run that started its session with no report. The instance's pool does the same for the
runs of every workspace it serves, and reads the same records as the workspace's pools. A
run whose target no collection names, or of a workspace whose domain has no environment
images, is never held and starts in the pool's default. A run is held whatever image the
`security_policy` of its target's run configuration sets.

A run given an image has its configuration composed for it
(`Apiary.Policy.ComposedConfiguration`), `image` beside `security_policy` and never
inside it, the workspace's document otherwise unchanged:

```json
{"version":1,"image":"registry.example.com/acme/shop-env@sha256:<64 hex>","security_policy":{"version":1,"egress":{"mode":"enforce","allow":["api.example"]}}}
```

and `{"version":1,"image":"…"}` where the workspace serves no run configuration. Its bytes
are canonical, as a stored document's are, and its digest is theirs. A composed document is
kept by its digest and the configuration it was composed from, one row per document and
configuration of a workspace (`composed_run_configurations`), since leaving a policy's
`image` out can make two configurations give the same bytes; a row goes with its
configuration and with the workspace. Where the workspace's policy sets an image
(`security_policy.image`), every run, a run that builds and a run a node registered
itself among them, is given that policy without its `image`, the rest as stored, beside the
image it is given at the top level where it is given one: no run starts in an image a
policy sets, and the document never sets an image in both places. The attach keeps what
the run started in (`runs.started_image_from` and `runs.started_image`): the image given
at the top level, or none; `policy`, the image the `security_policy` set, is only on runs
that attached while a run could start in its policy's image. Forager
fixes the image when the run starts: it takes a reload only when the reload sets, at the
top level, the image the start set there, or none as the start did, and selects the
image the run started in. A run given an image at the top level keeps it there, beside the
policy in force without its `image`. A run that started in no image is given the policy in
force without its `image`. The rest of the policy applies at once. A run that attached
before the start was kept, and one that started in its policy's image, is given the policy
in force without its `image`, and nothing at the top level. Every other run, a run with no
recorded image under a policy that sets none among them, is given the stored bytes, under
their digest, as above. A
run is behind when the digest it reported is not the one it would be answered now, the
configuration in force composed for it as its reload would be. A page that names the
version a digest stands for reads a composed digest as the configuration it was composed
from, the one in force when the same bytes came from several; a digest a configuration was
stored under always names that configuration. The events endpoint takes a reported digest
as in force only when it is what the run would be answered now.

**A model provider and the catalogue.** A model provider is read with the catalogue entry
of its kind in the running release (`Apiary.Connections.provider/1`): its APIs, its hosts,
its models and its limit windows. The digest of the entry it was added from
(`description_sha256`) stays on its row, under its integrity code, and is not compared, so
a release that changes an entry changes every provider of that kind at the upgrade. For a
provider whose saved settings no longer pass the entry's settings schema and the endpoint
rule, as an add or an edit checks them, `provider/1` returns `provider_changed`: its runs
have no run configuration, and it is to be added again. A check that runs out of time or
crashes depends on the instance, not on the settings: `provider/1` returns
`provider_unchecked`. For a run whose choice's provider it is, a claim then leaves the run
waiting, logs a warning with the run, the provider's public id, its kind and the reason,
and takes the next waiting run; a later claim tries the run again, and the next read
checks the settings again. A run that has the provider only as a fallback is not skipped
and has no log line: that fallback alone is passed over. The run forms on its choice's
provider when one of that provider's keys is not in cooldown, else on the first other
fallback with such a key. Else the run waits for its keys, and the fallback whose check
stopped stays among the providers the run waits for (`model_provider_ids`), so a later
claim checks that fallback again. Within one claim, a provider whose check stopped is not
checked again (`Apiary.Connections.within_claim/1`): a fallback of a later run is passed
over without a check. The claim's query also leaves out every waiting run that the claim
would leave waiting for such a provider, so those runs take none of the claim's 100
tries: a run whose choice's provider it is, the first of its `model_provider_ids`, and a
run whose other providers are all cooling, as `Apiary.ModelKeys.claimable/2` reads them
with such a provider counted as cooling. Before its transaction, the claim reads the
harness of at most 100 waiting runs that need a read, the first of the query without
that exclusion (`Apiary.Dispatches.HarnessReads.prefetch/3`). Where 100 such runs left
out for a stopped provider come first, a later run whose harness address and ref are not
among those reads stays queued for a later claim, as a run the claim did not read.
The check returns the same result for the same settings and entry, so a table on each node
keeps the results fit and no longer fit by the SHA-256 of the settings and of the entry
(`Apiary.Connections.SettingsFit`). The check runs once for each stored settings and entry
on each node, until the node restarts or the table, at 4,096 results, empties.

**A run's model keys.** A run of the step `workflow` whose model choice resolves to a
model provider gets the keys of that provider's key group at its claim
(`Apiary.Dispatches.RunSettings`, `Apiary.ModelKeys.Order`), at most 6, so that the 16
`credentials` of a run configuration hold them, the registry's credentials (two for a run
that builds its environment image), the work and push credentials, and the harness
links. A key group (`Apiary.ModelKeys.Group`) is every
model provider of the organisation with the provider's kind, chain and settings (its
address) that serves the run's workspace; its head is the provider the choice points at.
A run of a stage with `shared_run: true` also gets the keys of the key group of each
provider its later sessions run on, one group per session. The claim picks at most 6
keys in this order: the keys of the key group of the default model provider credential,
at most 6 less the number of other groups; then one key of each other group, in session
order; then the other groups' remaining keys; `credentials` lists them group by group,
the group of the default model provider credential first. A run whose first session
runs on the machine's local model provider credential, as its workflow resolves to no
model choice, gets no key. The run keeps its keys in `run_model_keys`, one row per key.
Each key is an API credential named `<its provider's public id>-<n>`, `n` from 1 for each
provider of the group, with the group's `format`, `endpoint` and `auth`, and `group`, the
public id of the group's head, so the keys of one key group, across its providers, form
one group, which the gateway rotates, cools and stops apart from every other group (the
Forager contract, Several model keys). Where the workflows of a stage with
`shared_run: true`, their later steps included (the default step under a workflow's
override, then the fallbacks), use more than 6 key groups, a save of the stage fails,
and a claim of a run of the stage ends `too_many_providers`. A save of the stage
also fails, and a claim of a run of the stage ends `session_key_missing`, in three
cases. First, a later workflow's provider has no key, nor another provider of its key
group, and neither has a provider of its later steps. Second, a workflow's runtime uses
another API of a key group that an earlier workflow uses: one run uses one API of each
key group. Third, the first workflow has no
model choice, and a later workflow's choice is on a model provider. A later workflow
with no model choice, which runs on the default runtime, never fails the save. The claim
orders the keys of the key group, across its providers, at its clock: the keys with no
known reset, or one already passed; then the keys by their known reset, the closest
minute first; then the keys in cooldown, the earliest `cooldown_until` first. Ties go
in tie order: the default key of the group's head first, then the other keys by when
each was added. A key's known reset is the earliest `resets_at` that a gateway
reported, else the next reset of its weekly schedule; a key is in cooldown while one of
its windows has a `cooldown_until` after the claim's clock, or while one of its
provider's limit windows has a reported `utilization` at or above the key's Use up to
percentage and a `resets_at` after the claim's clock (`Apiary.ModelKeys.cooldown/4`).
The limit windows are `limit_windows` of the provider's model provider role in the
integrations contract's description, vendored with the catalogue: `five_hour` and
`seven_day` for the Claude subscription, none for an API key. The first key of that
order is the default model provider credential, `default_model_provider_credential_name`,
never a key in cooldown.
`credentials` lists the keys in the order the contract has the server send
them: the keys out of cooldown in tie order, then the keys in cooldown in tie order.
Each entry has `pause_for_s`, the key's Pause for, else 60 for an API key and 3600 for a
subscription, written into the run once: by its claim, or, for a run claimed before runs
kept several keys, by the upgrade (20261111100000). Where the claim had them, an entry
also has `resets_at`, `schedule_resets_at` and `cooldown_until`. The contract has no
member for the key of a model choice, since a model choice chooses a provider, not one
of its keys. A key's `cooldown_until` is
the latest end of its cooldown: a window's `cooldown_until`, or the `resets_at` of a limit
window at the key's Use up to percentage. A key with a Use up to percentage, of a provider
with limit windows, also has `use_up_to_percent` and `use_up_to_windows`, the provider's
limit windows. Each key keeps its percentage and its provider's windows in its row of
`run_model_keys`, from the catalogue entry at the claim, so a later release does not
change a live run's windows. An entry has both or neither. The entries are fixed for the
run: a later state reaches the gateway in the answer to its model keys report (The model
keys report, below). Where every key of the provider is in cooldown, the claim takes the
first of the choice's fallbacks, in their order, with a key out of cooldown, and the
fallback's runtime and tiers: the run's `runtime` is the fallback's, and its
`provider_api` the API of the fallback's provider for that runtime. Where every key of the
provider and of each fallback is in cooldown, the claim registers nothing and the run of
the queue waits again, its `dispatch_runs.model_provider_ids` set to those providers; no
claim takes a run of the queue while every key of each of its providers is in cooldown
(`Apiary.ModelKeys.claimable/1`). A change of a model choice, of its fallbacks, or of a
model provider sets the providers of each waiting run it may change again, from the choice
in effect, once the change has committed (`Apiary.Dispatches.refresh_model_providers/1`).
A key that needs a new value (its sign-in needs a new one, or a gateway's model keys
report listed it in `unauthorized`, which stays until a new value; a key that no secrets
request sent to the run is not marked, and a run marks a key once for a value) is a key in
cooldown with no end for the claim: the run waits while every key of the provider and of
each fallback is in cooldown or needs a new value, and the paused run's `paused_until` has
no time for such a key. A sign-in whose access token expires before the end of the run's
longest time limit, counted from the claim, is not given to the run: a job refreshes it,
and the run waits for the job. The claim calls no provider. A gateway's secrets request
reveals each key in the request by the key's row id, from the secret of that key's
provider alone, under the value id the key has at the request: a key renamed since the
claim is revealed, and a request for a key deleted since fails. For a key of a provider
with an `oauth_refresh` it seals the key's access token with `expires_at`, and, for a key
the request lists in `unauthorized`, renews it first with the refresh reason
`unauthorized_recovery`, at most once in 5 minutes per sign-in. From that request until a
refresh stores a new token or the sign-in needs a new one, the sign-in is renewing and a
claim gives the key to no run: a queued run starts on another key, or waits, and its
claim starts the refresh once the 5 minutes have passed
(`Apiary.ModelKeys.Login`, `renewal_asked_at`). An access token with no
account id, the claim named by the API's `auth.account_claim`, is refused as
`credential_unavailable`. The checks of a provider run for each provider of the keys in
the request, and one failure fails the whole request. A run claimed before runs kept their
keys in `run_model_keys` has no key rows: its run configuration no longer has its model
keys, and its gateway's secrets request is refused `410` `run_configuration_superseded`.

**Stored secrets.** With the features `factory` and `secrets`, a run receives each stored
secret in force for its target (`Apiary.Variables.for_run_with_secrets/2`): the winning
entry of its name among the organisation's, where the edition seals them, the
workspace's and the target's, with one value. A model provider's keys and a secret with
several values are not sent; nor is a name that is also a variable the run receives. A
secret may have hosts (`Apiary.Secrets.PackageSource`): 1 to 16 exact hosts, none or 1 to
32 paths on them, how the value is set, `bearer`, `basic` with a `username`, or `header`
with a `header`, and `reads_only`, which needs paths. The claim of a run stores one row in
`run_secrets` for each secret it receives, those with hosts first, each in the order of
the names, compared in lower case: the secret, the target it was read for, and the
fingerprint of the value, the SHA-256 of the value's nonce and ciphertext. No row has a
value. A change of a secret or of its hosts after the claim changes no run that is
already claimed.

A secret with hosts is a host credential of `credentials`, after the harness entries, named
`secret-1` to `secret-N`, with no `purpose`, one `apply` item, the secret's name as its one
placeholder, and `steps` `read` for `reads_only`:

```json
{"name":"secret-1","apply":[{"hosts":["npm.example.com"],"scheme":"bearer","paths":["/npm/*"]}],"placeholders":["NPM_TOKEN"],"steps":"read"}
```

The gateway sets the value for the run's sessions as it sets a work credential's and, with
`steps`, on a GET or HEAD from a step's container to those hosts and paths. Its hosts go
into `egress.allow_first`, and into `egress.allow` only when `egress.mode` is `enforce`,
as the work entry's hosts do. A name Forager refuses as a placeholder (the deny list's
names and patterns, and its model keys) is not sent.

A secret without hosts is a name of `session_secrets`, after
`default_model_provider_credential_name`. A walled run gives its value to the agent's and
the setup containers under that name. A name on the deny list, its forge tokens and model
keys included, is not sent. An unwalled run with session secrets is refused by Forager,
`wall_required`.

The claim ends the run `variables_invalid` when its secrets with hosts are more than the
credentials left of the 16 `credentials` takes, `hosts_<count>_<room>`. It ends the run
`secrets_not_allowed` when the gateway may not receive the run's secrets, as for a run with
a work entry. A gateway made in a workspace receives the secrets of that workspace's runs,
one made at an organisation those of its workspaces' runs, and the instance's gateway
those of every run (`Apiary.Gateways.receives_secrets?/2`).

A secrets request that names `secret-N` in `credentials`, or a name in `session_secrets`,
is answered the value of that row's secret, read in the chain of the run's workspace and
the row's target, sealed with the other values: a credential's with no `apply` and no
`expires_at`, a session secret's in `session_values`. It is refused `409`
`credentials_differ` for session secrets that are not the run's in its order, `409`
`secrets_not_allowed` for a key that is no gateway's, and `409`
`credential_unavailable` when the secret is gone, is outside that chain, has a value that
fails its integrity check, or has a value written after the claim: the request compares
the fingerprint of the value it reads with the one the claim stored. It is refused
`credential_unavailable` too for a gateway that may not receive the run's secrets
(`Apiary.Gateways.receives_secrets?/2`). The seal of a stored secret writes no
Activity entry.

**A run that continues a paused run.** The end of a run of a workspace's queue whose exit
paused it (How a run ends) queues, in the same transaction, the run that continues it
(`Apiary.Dispatches.requeue_for_pause/3`): of the same work item, take in and stage, at
the paused run's place in the queue, its `continues_id` the paused run. After an exit
`paused` with `model_key_switch`, which has no key, a claim takes the continuation only
once 60 seconds have passed after the exit (`dispatch_runs.report_wait_until`), the time
in which Qory Apiary still records the run's model keys report, so the report is recorded
before the claim orders the keys; the claim takes it earlier when that report marked a
key in `unauthorized` since the window opened, and it then starts on the next key. A mark
from an earlier pause of the run does not count. The end of a paused run queues no
continuation for a work item no longer in Explore, at another take in or
placed at another stage, when the work item's stage does not run, such as one that waits
for a person, or while another run of the same process in the same target has not ended.
The paused run keeps `paused_until`, the earliest end of a cooldown among the keys of the
provider of the session that paused (`Apiary.Runs.Run.session_provider_ids/2`), when
every one of them is in cooldown then. The session that paused is the one whose
`dev.qory.session.exited` is `paused` with `model_key_limit` or `model_key_switch`, or
`cancelled` with `model_key_limit` from a gateway of the earlier contract, which the
projection folds into the run (`runs.paused_session`);
Forager pauses only the last session of a run. The claim of the
continuation stores its `resume` (`Apiary.Runs.Transcript.resume_at_claim/2`): the paused
run's id, and `session_id` and `path` of the last `dev.qory.session.transcript` by
sequence of the session that paused, whatever chunks of other sessions arrived after it.
If the session that paused sent no chunk, the continuation has no `resume` and starts a
new session. A paused run with no such `dev.qory.session.exited` resumes its last chunk
of any session.
`resume.runs` contains every paused run the continuation continues, found through each
run's `continues_id`, oldest first: the last is `run_id`, the continuation is not among
them, and of a chain of more than 256 runs only the newest 256 are listed. The registration
stores it once, so every run configuration of the run has the same `resume`, however
the chain changes later. A continuation registered before `resume` was stored, or of a
paused run whose transcript is absent or cannot be restored, has none, and its session
starts a new session. So does a continuation whose run settings have another `runtime`
than the session that paused, as one that takes a fallback on another runtime, because a
runtime cannot resume another runtime's transcript. That session's runtime is the
paused run's `runs.runtime`, the `runtime` of its last `dev.qory.session.started` that
is not bare, as Forager pauses only the last session; a paused run with no such event has
none, and its continuation starts a new session too. A new session continues from the
commits the paused run pushed (`Apiary.Runs.PushedCommit.for_run/2`). A continuation
registered before `runs` was stored has a `resume` without `runs`.

**A run that continues a run that asked for variables.** The end of a run whose agent
ended it with the verdict `escalate`, with a `run_again` point whose `variables` names
variables the agent does not receive (`Apiary.Stages.variables_asked/1`),
queues, in the same transaction, the run that continues it, as for a paused run
(`Apiary.Dispatches.requeue_for_variables/2`), with the workflow model and the `secrets`
feature on. It keeps those names (`dispatch_runs.waits_for_variables`), and a claim
takes it only once a write of the variables gives the agent each of them: a value of the
name or of its `AGENT_` name, at any level
(`Apiary.Variables.not_for_agent/3`, `Apiary.Dispatches.release_variables/1`). While it
waits, it goes before no other run on a place and counts in no run's place in the queue.
It has no `resume`, as the run it continues did not pause: its session starts new, at the
same stage, with the work item's artifacts and the commits that run pushed. A run whose
agent receives every name already queues no continuation, and its stage escalates.

**Through a gateway.** A registration whose node's choice resolves to a gateway is
answered with no run configuration: a signed `200`, `application/json`,
`{"version":1,"run_id":"<run_id>","run_key":"qrk_…"}`, with `X-Qory-Configuration` and
neither `X-Qory-Run-Configuration` nor `ETag`. The run key (`Apiary.Runs.RunKey`) is
`qrk_`, the payload in base64url without padding, `.`, and the 64-byte Ed25519 signature
in base64url without padding, under the instance's signing key (`Apiary.SigningKey`),
over `qory-run-key-ed25519-v1`, a line feed and the payload's bytes
(`Apiary.Contract.SignedMessage.run_key/1`); at most 2048 characters. The payload's
members, in order: `version` 1, `signer` (the signing key's fingerprint), `run_id`,
`workspace` (`ws_`), `node_id` (the registering node or pool, `nd_` or `np_`), `gateway`
(`ng_`), `gateway_url` (the gateway's `https` origin), `gateway_public_key` (the gateway's
active keys, at most two, oldest first, each `{"alg":"ed25519","public_key":…}`),
`instance_id` (the registration's), `issued` and `attach_by` (UTC, whole seconds;
`attach_by` is `issued` and the window granted). A gateway's address is the contracts'
`gateway_url` (`Apiary.Contract.GatewayUrl`): `https://`, a host of DNS labels or an IPv6
address in brackets, and an optional port from 1 to 65535, with no user information,
percent-encoding, underscore, trailing dot, path or query, at most 300 characters. A
gateway's form checks it (`Apiary.Nodes.Node.validate_url/1`), the database holds every
gateway to it (`nodes_url_check`, validated: the migrations stop while a gateway's
address is outside it), and a run key is made only for such an address. A run key that
cannot be made is `503`, logged as "no run key could be made for a run through a
gateway: invalid".

The run is stored as a direct one is, on the registering key's node and instance, but
with no interval, no answer digest and no Forager version unless `User-Agent` names one,
and with the gateway (`gateway_id`), the payload's exact bytes (`run_key_payload`) and
its signature (`run_key_signature`), when it was made (`run_key_issued_at`) and the end of
its window (`attach_by`). A repeat is given the same run key, byte for byte, from the
stored payload and signature, whatever key the instance signs under by then. A run id is unique per workspace, and per gateway among the runs that go
through it.

**The attach.** `POST /v1/runs/<run_id>/attach`, signed by the gateway's key,
`application/json`, its body read raw up to 64 KiB, is how the gateway a run key names
takes the run on (`Apiary.Runs.Attach`, `ApiaryWeb.Contract.AttachController`):
`{"version":1,"run_key","interval_seconds","events","forager_version","contract_version","time"}`,
every member required, read as a registration's same members are; a member the contract
does not name is `400 invalid_request` with `"body"`, and a `time` more than 300 seconds
from the server's clock `401`, unsigned. Then, the first that applies:

| Status | When | Body |
|---|---|---|
| `409` | the key's node is not a gateway | `{"error":"not_a_gateway"}` |
| `400` | the run key does not verify under the instance's signing key, its `run_id` is not the path's, or it is not, byte for byte, the run key the run was given | `{"error":"run_key_invalid"}` |
| `401` | the run's workspace or organisation is out of use (`Apiary.AccessKeys.place_in_use?/2`); unsigned | `{"error":"unauthorized"}` |
| `404` | `Apiary.Access` does not let the run's workspace post (`run.post_events`) | `{"error":"not_found"}` |
| `409` | a repeat, as below, while the gateway may no longer serve the run's workspace (`Apiary.Access.may_serve?/2`) | `{"error":"workspace_not_served"}` |
| `200` | a repeat: the gateway node and the instance id that attached the run, under any of the node's active keys, while the run is live, whatever the body: a run lost after its attach is live until it is lost for good (`Apiary.Runs.Run.lost_for_good?/2`) | the answer it was given, by its stored digest |
| `410` | the run has ended: an exit, an outcome, a release after its handover for a run of a workspace's queue before such a release was refused (A run of the queue, under The run endpoint), lost after its attach and lost for good, or its events pruned; or its record is gone; or it is a run of the step `prebuild` from before whose run of the queue ended `prebuilt`, as a report of the image it built ended one before that report left the provisioner contract | empty |
| `409` | never attached, and past `attach_by` on the clock read once the run's row is locked, or already `lost` (the lost-run check at `attach_by`, or its instance cleared) | `{"error":"run_key_expired"}` |
| `409` | the run key names another gateway | `{"error":"wrong_gateway"}` |
| `409` | the gateway may no longer serve the run's workspace (`Apiary.Access.may_serve?/2`) | `{"error":"workspace_not_served"}` |
| `409` | another gateway node attached the run, or another instance of this one, while the run is live | `{"error":"run_attached"}` |
| `503` | the run configuration cannot be read, or the attach cannot be stored | `{"error":"unavailable"}` |
| `200` | attached | the run configuration, with `labels` and `about` |

The checks after the run key run under the run's projection lock and its row lock, so two
attaches of one run take turns. The run key names the gateway the run was registered for,
so another gateway node is refused `wrong_gateway` before `run_attached`; `run_attached`
is reached by another instance of the gateway that attached the run, the instance id its
`X-Qory-Instance-Id` names. A gateway that restarts keeps its instance id, so it takes its
run on again, a lost run included until it is lost for good: its `silenced_at` is set,
when the lost-run check ended a run of a workspace's queue after 600 seconds with no
heartbeat, or the clock read once the run's row is locked is past its `backstop_at`. The
same rule (`Apiary.Runs.Sender.live?/2`) applies to the run's secrets request and the work
entry it issues, its registry credentials, its model keys report, the run API and the
transcript: each serves a run that is pending or running, or lost after its attach and
not lost for good, with no exit and no pruned events. A run with no `backstop_at`, one
that is not of a workspace's queue, stays live while lost until its exit arrives or its
events are pruned. A provider's deletion is refused while such a lost run uses it, as
while a pending or running run does. A run attached before the instance was kept has
none, and the first instance of its gateway that attaches it again is given the answer
and holds it from then on. The answer is the run configuration in force for the run's labels, read under the run's
workspace and organisation, its bytes with `,"labels":…` and `,"about":…` added before the
closing brace, each only when the registration had some, with `X-Qory-Run-Configuration`
and `ETag` of the configuration's digest, not the body's, so that a reload and the run's
batches carry the same digest, and `X-Qory-Configuration`. For a run given an image, and a
run under a policy that sets one, the configuration is the composed document and the
digest is the composed document's (The image, above); a repeat is given it by the stored digest. The run keeps
`attached_at`, `attach_interval_seconds`, the digest given (`attach_answer_digest`), the
instance id the attach was signed with (`gateway_instance_id`), the attach's Forager
version (the `User-Agent`'s first) and contract version, the image it was given at the top
level (`configured_image`), nil for none, and what it started in (`started_image_from`:
`top_level` or `none`, and `policy` on a run that attached while a policy's image could
start one; `started_image`, nil for none).

**The reload.** `GET /v1/runs/<run_id>`, signed with `X-Qory-Timestamp`, is answered only
to the active keys of the node that registered the run, or, for a run through a gateway,
of the gateway that attached it and from the instance that attached it
(`Apiary.Runs.Sender`), under the run's workspace: a run through a gateway not
attached yet is `404` to everyone, and so is a reload from another instance of its
gateway; a run id the
key's workspace does not hold, a run another node registered, a run its batches created
without a registration, even for the key they came with, and a `run_id` that is not a lower-case UUID are `404`
`{"error":"not_found"}`. Its `200` is the run configuration in force now for the labels the
run registered with, and no others, with the headers above. A run whose events retention
has pruned is reloaded all the same: `200`, never `410`. A run through a gateway that may no
longer serve the run's workspace (`Apiary.Runs.Sender.serves?/2`) is `410`
`{"error":"workspace_not_served"}`, never its policy, before any `404` below. A run whose
attach composed its configuration is given the configuration in force now composed the
same way, with the image it was given at its attach, under the composed digest: Forager
fixes the image when the run starts, so every reload names the same one, and a policy
change is the only reason the digest moves. A policy in force that sets an image is
composed without it, beside the start's image (The image, above), under a digest that
maps back to the policy's, so the run is not shown behind it. A reload on a workspace
with no policy, or a
policy removed mid-run, answers `404`, a run given an image included; only a run whose
attach was answered `{"version":1,"image":"…"}`, its image where the workspace served no
run configuration, is answered that again there, and only while the workspace has never
stored a run configuration: once the workspace has a policy, a run may have taken it on a
reload, so a reload that finds it no longer served answers `404` for that run too. A policy
removed mid-run never loosens a run that has already started, and the next run gets the new state when it registers. When the
configuration cannot be read the answer is `503 {"error":"unavailable"}`. To the gateway,
any answer but `200` is a reload that failed: the policy in force stays, and it is tried
again on the next answer.

**The outcome.** `POST /v1/runs/<run_id>/outcome`, signed, `application/json`, its body
read raw up to 4 KiB (`ApiaryWeb.Contract.RawBody`), is how a run's starter says how the
run went (`Apiary.Runs.Outcome`, `ApiaryWeb.Contract.OutcomeController`):
`{"version":1, "state"?, "reason"?, "time"}`. `state` is `succeeded`, `failed` or
`cancelled`, and none is `cancelled` with the reason `stopped`. `reason` follows the rule of
an exit's reason (How a run ends), and one that breaks it, is one of Forager's reserved
codes, or is `released`, a reason Qory sets itself (A run of the queue), is dropped, the
outcome kept. `time` is held to 300 seconds of the server's clock,
outside of which the answer is `401`, unsigned. A member the contract does not name is
`400 invalid_request` with `"body"`. After the refusals every signed request gets, and the
body's: a key `Apiary.Access` does not let post is `404`, and so is a run of a
workspace's queue, which a node pool claimed, whatever the key (A run of the queue);
the same outcome again under any
active key of the run's node is `200` again, nothing stored or changed: the same state and
reason as stored, after the rules above, whatever the bytes, so a new `time`, a reason the
rules drop and no state at all (cancelled, `stopped`) are the same outcome, and the first
outcome's `time`, arrival and digest stay; a run id the workspace does not hold, a run of
another node and a run whose events retention has pruned are `404 {"error":"not_found"}`;
a run that was given another outcome, another state or reason, is
`409 {"error":"outcome_given"}`; else the outcome is stored on the run, under the run's
projection lock, and the answer is `200 {"version":1}` with `X-Qory-Configuration`. A run
through a gateway takes its outcome from its registering node's keys, as a direct run
does, never from the gateway's. The
outcome is not folded: a rebuild keeps it, and the fold applies it after every pass, so it
decides the run's state and reason whenever it arrives (How a run ends). An outcome spends
a token of the run endpoint's bucket of the key's rate, as a registration does.

**The model keys report.** `POST /v1/runs/<run_id>/model-keys`, signed, `application/json`,
its body read raw up to 32 KiB (`ApiaryWeb.Contract.RawBody`; a longer one is `413`), is
how a run's gateway reports the state of the run's model keys in each limit window
(`Apiary.ModelKeys.Report`, `ApiaryWeb.Contract.ModelKeysController`), as the contract's
`model-keys-report.schema.json` has it: `{"version":1, "run_id", "time", "keys":[…]}`, at
most 66 items, each `credential`, `window`, `status`, `resets_at`?, `utilization`?,
`cooldown_until`?, `source` and `observed_at`, with `cooldown_until` when `status` is
`rejected` and without it otherwise, and `session`?, the number of the session open when
the gateway made the report, which is also counted into that session's key windows
(Assumed, below). After the refusals every signed request gets, in
order: a body the schema does not match, a member twice, or an `observed_at` more than 300
seconds after the server's clock is `400 invalid_request`, with the member in `names` and
never a value; a `time` more than 300 seconds from the server's clock is `401`, unsigned;
without the features `factory` and `secrets`, and for any run but one that goes through
the key's gateway, whose run key lists the key, that the key and the request's instance
may reload, of a workspace the gateway may still serve, and whose events `Apiary.Access`
lets the key post, `404 {"error":"not_found"}`. A run that
has ended, a lost run once it is lost for good (`Apiary.Runs.Sender.live?/2`), is `410`,
empty, but a report that arrives at most 60 seconds after the run ended is recorded
first. The run ended, by this server's clock, at the first of: when
this server received the run's first `dev.qory.run.exited` or `dev.qory.run.refused`,
and when it ended the run by another path, such as the lost-run check. The times the
gateway gives those events are not read, and an event that arrives later does not move
the end. A report that cannot be stored is
`503 {"error":"unavailable"}`. Else Qory Apiary records each item of a credential the run
has, by the key's row and not its name, for a window of the contract's list:
`five_hour`, `seven_day`, `seven_day_opus`, `seven_day_sonnet`, `overage`, `requests`,
`tokens`, `input_tokens`, `output_tokens`, `spend_limit` and `key`. An item of any other
credential or window is left out, and the report is taken. A `resets_at` or a
`cooldown_until` more than 31 days after its `observed_at` is stored as that bound. A row
is replaced only by an item with a later `observed_at` (`Apiary.ModelKeys.record/4`), so
an earlier state never overwrites a later one, whichever gateway sent it. The answer is
`200`, `{"version":1,"keys":[…]}` with `X-Qory-Configuration`: the newest state of each
of the run's keys in each window, from every gateway, under the run's credential names,
without the utilization of a window whose `resets_at` has passed. A report spends a token
of the run endpoint's bucket of the key's rate, as an outcome does.

**The transcript of a paused run.** `GET /v1/runs/<run_id>/resume/transcript`, signed as
every GET, is how the session of a run that continues a paused run reads the paused run's
transcript before its runtime starts (`ApiaryWeb.Contract.TranscriptController`,
`Apiary.Runs.Transcript`). `<run_id>` is the continuation's id. The route is the run
endpoint's, with its feature `observability`, and finds the run as the run API does
([contract/run-api.md](contract/run-api.md), Signing and the order of checks, check 3).
Each of these is `404 {"error":"not_found"}`: a run the run API would not find, a run
that ended, a lost run once it is lost for good, a run with no `resume`, a paused run
that is no longer the one the run continues (of the same organisation, workspace, work
item and stage, registered, and ended with `model_key_limit`), and a transcript that is gone, has a gap in its offsets,
is over 64 MiB, or has as many chunks as the paused run's chunk bound or more (The log
and the terminal, below). Else the answer is `200`,
`application/x-ndjson`, the paused run's
chunks of the path in the run's `resume`, in sequence order, sent in chunks and signed
over their SHA-256. An exception before the answer starts is
`503 {"error":"unavailable"}`; one while the chunks are sent ends the answer there. No
transcript byte is logged or put in an error.

**The rate.** A registration and a reload spend a token of the key's rate for the run
endpoint, a bucket separate from the events endpoint's, so a gateway flushing a
backlog of events still registers a new run: `429 {"error":"rate_limited"}` with
`Retry-After` beyond it. As a run opens, the gateway tries the registration up to 3 times,
the second try 1 second after the first ends and the third 2 seconds after the second,
none starting more than 6 seconds after the run was asked for (the contract, The gateway's
link: Tries as a run opens), with the same bytes each time. It asks again after no answer,
a `5xx` and a signed `429` `rate_limited`, and does not read `Retry-After`; every other
answer is final, and a run whose registration is refused on every try does not open.

Rendering is canonical: members in a fixed order (`mode`, `allow`, `deny`, `paths`), no
whitespace, `allow` and `deny` sorted with names before `*.` suffixes (so the rule the gateway
reports for a connection is the most exact one), `paths` by host with each list sorted;
`allow` is always present, `deny` and `paths` only when they hold something, so a policy
without a deny renders the bytes it always did. The document never has `credentials`: the
contract's policy may select credentials of the machine's, and this one selects none. The
same rules give the same bytes and the same digest, a change that renders the same bytes makes no new version, and every
document is validated against the contract's `run-configuration.schema.json` and
`policy.schema.json` (vendored under `priv/contract/`) before it is stored: a change whose
render the schema refuses is not made, and neither is one whose render is over 1 MiB, the
most the gateway reads of a document (`MaxDocument`). A list holds at most 500 rules and a rule
at most 100 paths.

## Enrolment

`POST /.well-known/qory-enrolment` (`ApiaryWeb.Contract.EnrolmentController`): a machine
enrols a new access key with an enrolment code made on a node, by the contract's
`enrolment.schema.json`. No access key id and no request signature: the code and the
proof authenticate it. Nothing is signed until the code is accepted, the key passes the key
checks and the proof verifies under it. The answers, in order:

| Status | Signed | When |
|---|---|---|
| `413` | no | a body over 8 KiB |
| `415` `unsupported_media_type` | no | a `Content-Type` absent, or one of its values not `application/json` (any case, parameters allowed) |
| `400` `bad_request` | no | `Content-Type` or `X-Qory-Contract-Version` sent twice |
| `429` `rate_limited` | no | over the limit of the address it came from, with `Retry-After` |
| `400` `unsupported_contract_version` | no | `X-Qory-Contract-Version` absent or not `1` |
| `400` `invalid_request` | no | a body the schema refuses, naming the members at fault: a member unknown or twice, a code not in its normal form, a timestamp with a fraction or an exponent |
| `401` `unauthorized` | no | the code is used, expired, cancelled or unknown, carries another fingerprint than the instance's key's, or was made by someone who is no longer an owner or an admin of its workspace; or the timestamp is more than 300 seconds from the server's clock |
| `409` `key_invalid` | no | the key checks refuse the key (`Apiary.Contract.Ed25519.decode_public_key/1`: a canonical encoding, on the curve, y ≠ 1, not of small order, of prime order, not a published fixture key), checked first, or the proof does not verify under it |
| `429` `rate_limited` | yes | over the code's limit, with `Retry-After` |
| `409` `key_invalid` | yes | the ledger holds the key: another access key's, a revoked one included |
| `409` `key_limit` | yes | the node holds two keys |
| `201` | yes | the key is made, and active |

A signed answer is signed under `qory-enrol-answer-ed25519-v1`; its line 3 is the request's
`proof`, and its body lists `apiary_public_key`. The `201` carries `version`,
`access_key_id`, `node_id`, `node_kind`, `stored_secrets` and `apiary_public_key`. An
unsigned answer lists no key. A refusal changes nothing: the code stays outstanding.

A run code (`qecr_`, `Apiary.Runs.RunCode`), which a claim answers in place of its run's
run key, is answered in the same order, and the two `409`s of the ledger and the limit
never apply to it: no access key is made, and its public key enters no ledger. Its `401`
is also a code at or past its 15 minutes from the claim, a code of a run that has
ended (no longer pending or running, released, given its outcome, its events pruned, or
its run of the queue ended), a code whose registered run was deleted because its work
item was closed before its handover, and a code redeemed before by another public key. Its `201`
carries `version`, `run_id`, `run_key`, `apiary_public_key` and `documents`, in that
order, `documents` the run's documents as its claim encoded them (A run of the queue):
the run key is made at the
first redemption, its `issued` that time and its `attach_by` 600 seconds after, and the
run keeps it with the public key that redeemed the code and the timestamp of its proof.
A retry by the same public key, with a proof whose timestamp is newer than the one the
run keeps, is given the same `run_id`, `run_key` and `documents` again while the code's
15 minutes last, with `apiary_public_key` as the server's keys are at that moment, signed
over the retry's proof, and the run keeps the retry's timestamp in place of the one
before: the run keeps the timestamp of the newest accepted redemption. A proof with that
timestamp or an older one, the same retry sent again among them, is a replayed proof,
`401`, unsigned, and changes nothing.

A run code is redeemed only through the relay of the gateway the claim bound it to. The
relay signs the enrolment as a POST under the gateway's access key: `X-Qory-Access-Key-Id`,
`X-Qory-Instance-Id` and `X-Qory-Signature-Ed25519`, over the request string of
`qory-request-ed25519-v1`, the key id, the instance id, `POST`,
`/.well-known/qory-enrolment` as sent, and the raw body byte for byte, the lines joined
by a line feed and none after the body. The three headers are required, each once, the
instance id of the signed requests' form, and the signature verifies as a signed
request's (`ApiaryWeb.Contract.SignedRequest.relayed/1`) under a live key of the
gateway's node: any of its keys, so the key in use and the one that replaces it both
pass. A header missing or sent twice, a signature that does not verify, or a key of
another node, another gateway of the organisation among them, is the unknown code's
`401`, the same status, body and headers, checked before the proof and before the
code's state, and nothing is written: the code stays outstanding for the bound gateway.
The body's timestamp window, the single use and the retry stay as they are, and the
relay's signature adds no timestamp: a POST signs none. For any other code the three
headers are not read.

## The log and the terminal

`dev.qory.run.log` is stored like any event and its bytes, decoded, are the run's
`log_chunks`, one row a chunk, keyed by the event's sequence; `output.log` is their
concatenation in sequence order, which is what the log endpoint of the console streams. How
the session cuts the chunks is the session's affair and Qory Apiary reads nothing into a boundary:
on pipes a chunk is one line or 4096 bytes and may end inside a multibyte character, on a
pseudo-terminal it is one redraw, 4096 bytes or a quiet gap of 50 ms after the runtime's
last write, never inside a character. The terminal of the run page hands the bytes to
xterm.js as bytes, so a character cut in two is still one character.

The size of the pseudo-terminal is in the record: `terminal` of each
`dev.qory.session.started` (`cols`, `rows`, present exactly when `interactive` is true) and
one `dev.qory.run.resized` per change, at the sequence where the new size took effect, so
the chunks before it were written to the old size and the chunks after it to the new. A
session's start sets the size the same way for the chunks after it. The projection keeps
one size, `runs.terminal_cols` and `runs.terminal_rows`: the later by sequence of the
session's start that the projection takes the run's runtime from (see What opened a run)
and the last resize that counts. A resize counts unless its `session` is a bare session
other than that one, so a helper session's resize leaves the agent's size; a resize with
no `session` counts. A resize whose data is not a size (an integer in 1 to 65535 each)
changes nothing. The run page's Details shows the size. A resize is not an item of the
timeline: the terminal is where it matters. The replay below reads every session's start
and resize, a helper's included, for the size of its chunks.

The terminal tab replays at the recorded size. The bytes never cross the LiveView socket,
so the sequence of the sizes has to reach the reader beside the bytes: the log endpoint
answers one size at a time. `x-qory-log-size` (`<cols>x<rows>`) is the size in force right
after `after`: of the later of the last resize and the last session's start at or below
it, else of the run's first session's start, and absent inside a session on pipes. An
answer stops short of the next resize or the next session's start, and once every chunk
before it is sent, `x-qory-log-through` is that event's sequence, so the next question is
answered at the new size. The reader sets the screen to each answer's size before writing
its bytes, and xterm.js reflows as a terminal does. A resize that arrives after the chunks
past it (delivery is in any order) is applied on the next load, not to what is already on
the screen.

A run without a size is a run where the session the projection takes the runtime from is on
pipes: the endpoint sends no size header and the page fits the screen to the box, with the
wrap toggle. On pipes `stream` is `stdout` or `stderr`, never `terminal`, and a single stream
of such a run, or a download, is never sized. An agent on pipes followed by a helper session
on a pseudo-terminal is such a run: the helper's chunks have `stream` `terminal`, and they
too are fitted to the box, not replayed at the helper's size.

`dev.qory.session.transcript` is stored like any event, and its chunk, decoded, is a row of
the run's `session_chunks`, keyed by the event's sequence (`Apiary.Runs.Transcript`,
`Apiary.Runs.SessionChunk`): its `session`, `session_id`, `path`, `offset` and bytes, as
`events/session.transcript.schema.json` has them. A chunk whose `path` is not the
contract's template for a transcript, a directory under `~/` as `resume.prefix`, a slug,
`/`, the chunk's `session_id` and `.jsonl`, with no empty, `.` or `..` segment and no
whitespace, is refused and not stored, as a continuation's machine writes the file at
that path; the projection logs one line per pass with their count. A run's transcript of
a path is its chunks of that path in sequence order, and it can be restored only when
they start at offset 0, each starts where the one before it ends, they are at most 64 MiB
together, and they are fewer than the run's chunk bound: 2,048, the chunks of a full
file, plus one per second of the machine lifetime its dispatch keeps, one per 120 minutes
of it, and one, so 90,861 for a lifetime of 1,480 minutes (`Apiary.Runs.Transcript`). A
run with no handed-over dispatch, such as one no queue handed over, has the bound of
100,000 chunks. The projection keeps no
more chunks of a path once the stored ones pass 64 MiB, once the bound is stored, or once the chunks up to the
run's projected sequence have a gap in `offset`, and logs the chunks it left out, one
line per pass and path. It checks each stored chunk for a gap once, when the projected
sequence passes it, against a row per run and path (`transcript_paths`,
`Apiary.Runs.TranscriptPath`): the chunks and bytes kept, the sequence checked up to, the
offset at which the next chunk has to start, and `gap`, whether a checked chunk did not
start there. Qory Apiary scans each chunk for keys of a known form, a key cut across two
chunks of the file included. The diagnostics leave the transcript events out. Log
retention leaves `session_chunks` in place: when a phase deletes the run's events, the
chunks stay. The daily retention job deletes the chunks of a run that is due by the
workspace's `log_retention_days`, with the age test of the log phase, at most 10,000 runs
a job, and a workspace with no such setting keeps them. A paused run keeps its chunks
while the run that continues it has not ended (`Apiary.Retention`).

## What opened a run

Every run is opened once, by Forager's open of the run, before any session joins it.
`dev.qory.run.started` says so, in `opened_by`, which the contract requires and holds
to `run`, and carries the host, the wall where there is one, the labels and `about`. Its
optional `qory_version`, the version of qory that opened the run, is kept beside
`forager_version` in `runs.qory_version`, cut to 255 bytes. The same member on
`dev.qory.run.registered` never reaches Qory Apiary: that event is in the gateway's record
alone, and a batch that holds one is refused. A
start whose `opened_by` is absent or anything else, `session` included, or that carries a
`credential` member, which the contract's schema refuses, is refused with its whole batch,
a signed `400` `invalid_request` (`Apiary.Runs.Batch`).

Each session that joins the run has a `dev.qory.session.started`, numbered from 1 in
`session`, with the runtime, the command, its arguments, the directory and whether it is
interactive, with the terminal's size and the image where they apply, and a
`dev.qory.session.exited`, how the session ended. A join that was refused has a
`dev.qory.session.exited` alone. Both types are stored like every other. A session's
start with `bare` set to `true`, Forager's mark of a session started with
`SessionSpec.Runtime` nil, whose event still has a `runtime` name, is bare; any other value
of `bare` is no mark. The projection reads the runtime, its version, the
command, its arguments, the directory, whether it is interactive and the image from one
`dev.qory.session.started`: the one with the highest sequence of those that are not bare,
else, in a run whose sessions are all bare, the one with the lowest sequence. So a helper
session such as a git step leaves the agent's values on the run, in any order of arrival.
Its log chunks are projected as any session's, and its number is stored with the event. The
projection reads the optional `peak_memory_bytes` and `cpu_time_ms` from each
`dev.qory.session.exited` (`Apiary.Runs.Fold`), and the `session` of one that is `paused`
with `model_key_limit`, or `cancelled` with `model_key_limit` from a gateway of the earlier
contract: the session where the run paused. The run's `dev.qory.run.exited`, one per
run, has `state` and `exit_code`. A session's
`dev.qory.run.log`, `dev.qory.run.resized` and runtime events carry its number as
`session`, which is stored with the event; the projection reads it on a resize alone, to
tell whether the resize counts.

## The steps of a run

A step is one named unit of a run's host work or of a session's join, such as a fetch, a
compose, the fetch of an image, the start of a wall or a push. A host step runs before the
first join, between joins, or after the last join and before the run's exit. Each step is a
`dev.qory.run.step_started`, with `step`, its number in the run from 1, `name` and
`kind`, then a `dev.qory.run.step_exited` with the same `step`, `state`, `exit_code` and
`duration_ms`; the step's log lines are the `dev.qory.run.log` events with its number as
`step`. Both types are stored like every other, and the projection folds them into
`run_steps`, one row per number of a run (`Apiary.Runs.Step`), and keeps each log chunk's
`step` (`Apiary.Runs.LogChunk`). `Apiary.Runs.Record.steps/2` reads a run's steps and
`Apiary.Runs.Record.step_log/4` the log lines of one.

What the projection reads:

- `step` is an integer from 1 to 2147483647; a step event whose `step` is anything else
  is stored and folded into nothing, and a log chunk with such a `step` has none.
- A step's `started_at` is the `started_at` of its `dev.qory.run.step_started`, when that
  is an RFC 3339 time from 1970 to 9999, else the event's `time`. Forager writes
  `started_at` for a step that began before its event was written, such as the start of
  the machine, and counts the step's `duration_ms` from it. The run's first step may start
  before the run's `dev.qory.run.started`.
- `name` is cut to 1024 bytes on a character boundary. `kind` is `fetch`, `compose`,
  `image`, `build`, `setup`, `join`, `wall`, `push`, `machine`, `copy`, `build_join`,
  `merge`, `commit`, `after`, `app` or `host`, and any other value is absent
  (`Apiary.Runs.Step.kinds/0`). `after` is a session's After, the command that runs
  once the agent's runtime exits, such as the full test suite. `qory run` runs it outside
  every session, between a merge and the push; an earlier Forager ends its step before the
  session's `dev.qory.session.exited`. A failed one is no failed preparation.
  `app` is the start of the run's app container between sessions, with the pulls of its
  images; a failed one is no failed preparation, as qory goes on to the next pass.
  Forager's contract has a fixture of it (`link-batch-app-step.json`), which
  `Apiary.Contract.RecordedRunStepsTest` projects with its kind kept.
  `host` is any other host work of `qory run` outside the sessions, such as its stop
  before a session ("start session 1") or a hook; its name says what it does, and the run
  page shows that name, as for a step with no kind. Forager's contract has a fixture of it
  (`link-batch-host-step.json`), which `Apiary.Contract.RecordedRunStepsTest` projects
  with its kind kept.
  `machine` is the start of the run's machine, which `qory run` sends after it redeems
  the run's code, one log line per part of the start; Forager's contract has a fixture
  of it (`link-batch-machine-step.json`), which no test here reads, and the tests use a
  local one (`Apiary.RunEventsFixtures.machine_step_events/4`). `copy` is the copy of
  the run's work back from the wall after its last agent session. `build_join` is the
  build of the run's environment image, which Forager writes before the run's first
  agent session, at most one in a run; it is no session, so it writes no
  `session.started` and the agent's session is session 1.
  `merge` brings the run's work up to date with its base: `qory run` may send one before
  the first agent session, followed by a `push` of qory's merge commit, and one after
  each. A merge that stops on a conflict ends with exit code 0 and leaves it for the next
  session, its output naming the files. A `commit` step that fails with a merge left open
  also undoes that merge; qory aborts any other open merge with no step, so no step of
  the run page is an abort. `commit` records what an agent session left and checks it;
  after each agent session the order is commit, merge, push. When the commit step fails,
  no merge or push step follows it, and the run ends with qory's code in
  `dev.qory.run.exited`'s `reason`, such as `push_scope_refused`, with no reason text:
  the run page and the work item read the code (`ApiaryWeb.RunComponents`,
  `Apiary.Stages.StopCause`). qory names a commit step as its push and a merge step by
  its branches, so the run page shows neither name
  (`Apiary.Runs.Preparation.step_detail/1`). Like `push` and `copy`, neither is a step of
  the preparation: a failed one fails no preparation (`Apiary.Runs.Preparation`).
- The exit's `state` is `succeeded`, `failed` or `cancelled`; any other value, or none, is
  `failed`, as for a run's exit. A `cancelled` exit with the `reason` `out_of_disk` is read
  as `failed`: Forager stopped the step for disk space, and the run ends for that cause.
  No other `reason` of a step is read. `exit_code` outside -2147483647 to 2147483647 and a
  negative `duration_ms` are absent.
- A step is `running` from its start until its exit is folded.
- The contract writes each number once and one exit after its start. Should a run send
  two starts or two exits with one number, the one with the lower sequence decides, in any
  order of arrival; an exit folded before its start is kept, and the start fills the rest.
- A run the gateway ends during a step has no `dev.qory.run.step_exited` for it: Forager
  writes that exit in the session's record alone, which a server never receives. Once the
  run's `dev.qory.run.exited` is folded, every step of the run without an exit is
  `cancelled`, the contract's state of a step stopped before it ended, and keeps no exit
  code, duration or exit sequence. An exit that arrives after that sets the step's state
  as it says. A run that Qory marks lost without a `dev.qory.run.exited` leaves its open
  step `running`.

Retention deletes a run's steps with its events, and a step's log lines with the log
(`Apiary.Retention`).

A run through a gateway belongs to the node that registered it, with that node's instance
and key: a gateway is a separate kind of node, whose key is refused at registration
(`gateway_key`), and no gateway opens a run. The gateway that attached the run delivers its
events under the gateway's keys (`Apiary.Runs.Sender`), and the run's workspace, node
and instance stay the registration's. `host` is the machine the runtime runs on, so the
run's Node is the node that registered it and its Host that machine.

## The end of a connection

The gateway writes one `dev.qory.run.egress_ended` for each `dev.qory.run.egress` with the
outcome `connected`, after it and before the run's `dev.qory.run.exited`: `request_id`, the
`request_id` of that `dev.qory.run.egress`, which a CONNECT's has too; `sent_bytes` and
`received_bytes`, counted from the session's side; `duration_ms`; and `state`, `closed` or
`cut`. A connection still open at the run's end is `cut`, with the bytes until then. The
event is stored like every other, as received, and the projection folds nothing from it,
so it is read from the run's events alone: the run's diagnostics have it among the events.
A lost gateway writes none. A `connected` egress with no end has unknown bytes, never zero,
and Qory Apiary writes no count for it.

## What a run wrote to its targets

A run's gateway reports each write the run sends through its proxy to a place in another
system: a `dev.qory.run.target_write` with `system`, `path`, `state` and an optional
`request_id`, the `request_id` of the request's `dev.qory.run.egress`. One write has a
`started`, then one end with the same `request_id`: `changed`, `refused` or `cut`. The
gateway recognises one kind of write, a git push over HTTP: `system` is the request's
host, lower case and without the port, and `path` the repository's path, without
`/git-receive-pack`, its leading and trailing slashes and a trailing `.git`. That is the
rule by which `qory run` labels a run from its origin remote, so in a software workspace
`system` and `path` are the forge and repository labels of the target
(`Apiary.Lingo.Domain.Software`).

The states of a git push, as the gateway sends them:

- `changed`: the push had at least one ref accepted.
- `refused`: the unpack failed, every ref was refused, or the answer was a `4xx`.
- `cut`: the answer was a `5xx`, the transport failed, the answer went past 4 MiB, or the
  run ended during the push. The system may have applied the push.

The projection folds each event into `run_target_writes`, one row per event, in every
workspace (`Apiary.Runs.TargetWrite`), with the workspace's one target at that system and
path, or none. A target is keyed on its adapter and the adapter's ref of its collection,
so two collections at one address are two targets, and a write at that address has none.
A write creates no target. An event whose `system` or `path` cannot name a target
(`Apiary.Runs.Target.label/1`), or whose `state` is none of the four, is stored and folded
into nothing; a `request_id` that is not 32 lower-case hexadecimal digits is absent.

`Apiary.Runs.TargetWrite.writes/2` reads a run's rows by place. The rows with one
`request_id` are one write, in the state of the row with the highest sequence; a row
without a `request_id` is a write alone. A `started` with no later state in a run that has
ended reads as `cut`: the gateway ends every open write before the run's
`dev.qory.run.exited`, unless the gateway stops first.

In a software workspace, the page of a run a member cancelled during its push shows these
lines after "while the run was pushing its changes.", for the run's repositories alone:
its target's and the further ones its `repositories` label lists, in the target's forge
(`Apiary.Runs.TargetWrite.of_run_targets/3`). A write to any other place has no line,
such as a path the gateway could not clean and kept as sent.

- `<repository> was pushed.` for each repository with a `changed` write;
- `<repository> may have been pushed.` for each one with a `started` or `cut` write and
  no `changed` one;
- nothing for a repository whose every write was `refused`;
- `No push to this run's repositories was recorded.` when the run has no write, or only
  refused ones. A push can leave no write, such as one the proxy cannot read inside its
  connection, a push over SSH, or a write through a forge's API.

The line shows once the run's push step has started, or once it has a write to one of its
repositories that is not refused. Retention deletes a run's writes with its events (`Apiary.Retention`).

## How a run ends

Every `dev.qory.run.exited` carries `state`, how the run ended: `succeeded`, it ended well; `failed`, it ended badly;
`cancelled`, it was stopped before it said how it went. It may carry `reason`, why: an open
code, a lower-case letter and then up to 63 lower-case letters, digits and `_`
(`^[a-z][a-z0-9_]{0,63}$`, matched from `\A` to `\z`). Forager's codes are reserved:
`timeout`, `interrupted`, `no_session`, `stopped`, `session_lost`, `gateway_lost`,
`batch_refused`, `run_closed`, `image_missing`, `image_access_denied`, `image_rate_limited`,
`image_registry_unreachable`, `model_key_limit`, `model_key_switch` and
`model_key_unauthorized`, and so are old names Forager no longer
writes, which records written before may hold: `quiet`, `credential_expired`, `credential_check_unreachable`,
`credential_check_invalid`, `run_ended_at_issuer`, `issuer_unreachable` and
`issuer_answer_invalid`. Any other code is the one the run's
starter gave, carried as given. qory gives `workflow_not_in_harness` when the harness it
composed for a run has no skill or command for the run's workflow: it closes
the run failed before the runtime starts. Qory Apiary reads the code and shows the
workflow and where the run's harness came from (`ApiaryWeb.RunComponents.reason_words/1`,
`Apiary.Harnesses.WorkflowGap`). qory gives `runtime_install_failed` when its `compose`
step could not install the runtime's program, such as Claude Code: Qory Apiary reads the
cause of that step as the pool's machine's (`Apiary.Runs.Preparation`). qory gives
`step_out_of_disk` when Forager stopped a step's container because the machine was almost
out of disk space, or because the step wrote more than it may. Events are read as
untrusted, so a `state` other than the three, or a `reason` that breaks the pattern, is
read as absent (`Apiary.Runs.Fold`).

A run is in one of seven states, in five families (`Apiary.Runs.Run.states/0`,
`Apiary.Runs.Filters.families/0`):

| State | Word | Family | Final |
|---|---|---|---|
| `pending` | Pending | Alive | no |
| `running` | Running | Alive | no |
| `completed` | Completed | Ended well | yes |
| `cancelled` | Cancelled | Cancelled | yes |
| `paused` | Stopped | Stopped | yes |
| `failed` | Failed | Ended badly | yes |
| `lost` | Lost | Ended badly | from an exit, yes; from the lost-run check, no (Liveness) |

A run stored `failed` that stopped on a fault in Qory (`Apiary.Stages.StopCause.paused?/1`)
reads Stopped too, in the Stopped family, and keeps its stored state `failed`. So does a
run that exited `failed` with `model_key_unauthorized`, as the provider refused every
model key it had: it reads "Stopped · key not valid", no run continues it, and its
stage does not pause (`Apiary.Stages.StopCause.paused_condition/0`).

The fold maps an exit to a state by the first rule that applies
(`Apiary.Runs.Fold.exit_state/2`):

1. `paused` with `model_key_limit` is stored `paused` and reads Stopped: the run's gateway
   ended it because every model key of the run was at its limit (A run's model keys, under
   The run endpoint), and it is never a person's cancel. The state is final, and the end
   of a paused run of a workspace's queue queues the run that continues it (A run that
   continues a paused run, under The run endpoint). `cancelled` with `model_key_limit`, the
   shape a gateway sent before the contract had `paused` (a gateway built with
   qoryai/forager#53 and before #54), is Stopped too, while such gateways run. The
   contract allows `model_key_limit` with `paused` alone, and `paused` with
   `model_key_limit` or `model_key_switch` alone: with any other `state`, or none, the
   reason changes nothing, as an unknown reason does, and `paused` with a reason other
   than `model_key_limit` or `model_key_switch`, or none, is read as an unknown `state`;
   the rules below apply, and the fold logs one line. `paused` with `model_key_switch` is
   Stopped too: the gateway ended a session whose key the provider refused, while another
   key of the run is usable or the key's sign-in is renewing, and the run that continues
   it resumes that session.

   A run of a workspace's queue that pushed its questions or a proposal during the run,
   not during an earlier attempt, and then paused, is Completed instead, with no reason:
   it finished with its result, and no run continues it (`Apiary.Runs.Fold.settle/1`).
2. `failed` with `session_lost` or `gateway_lost` is Lost: nobody knows how the run ended.
   An exit came, so the state is final, and `lost_at` is the exit's time: no start or
   heartbeat folded after it revives the run.
3. `state` decides: `succeeded` is Completed, `failed` Failed and `cancelled` Cancelled.

   A run of a workspace's queue that exited `succeeded` is Failed instead, with no reason,
   when the newest verdict of its run of the queue was posted with the kind `escalate`:
   its agent stopped without finishing its work (`Apiary.Runs.Fold.settle/1`,
   `Apiary.Stages.escalated_at_exit?/1`). A verdict of a kind Qory Apiary does not know
   does not count. The run stays Completed when a question it asked or reopened is open
   in the questions it pushed, as it waits on the answer, when a member cancelled it, and
   when its run of the queue ended another way before its exit. Its exit stays as
   recorded, and its end reason is the verdict's first point.
4. Without a `state`, which the contract requires, `session_lost` and `gateway_lost` are
   Lost, and any other reason, or none, Failed.

A run whose `dev.qory.run.refused` reaches Qory Apiary did not start: it is Failed, with the
refusal's `code` as its reason and no exit time. For a code of a check of the run's
settings on the machine (`run_configuration_invalid`, `tool_unknown`, `image_unknown`,
`image_not_allowed`, `image_user_root`, `variable_reserved`, `placeholder_conflict`,
`mount_mode_conflict` and `mount_contains_forager_files`) its page says "The run's settings
did not pass a check on the machine (image_unknown).". For `engine_unreachable` it says "The
machine could not check an earlier run's container (engine_unreachable).", and for any other
code "did not start" with the code ("did not start: image_missing"). An exit decides over the refusal, in whichever order the
two are folded; no start or heartbeat folded after either changes the state. The refusal's
time is kept as `refused_at`, nil once an exit decides over it; the starter's outcome
leaves it as it is.

Forager's codes, and the words Qory Apiary says for each
(`ApiaryWeb.RunComponents.reason_words/1`):

| `reason` | What Qory saw | State | Words |
|---|---|---|---|
| `timeout` | the run's time limit was reached, and the session stopped the runtime | Cancelled | time limit reached |
| `stopped` | the run was stopped, and its starter gave no outcome | Cancelled | stopped, no outcome given |
| `interrupted` | a session's run was stopped from where it was started (a Ctrl-C, or a signal to `qory run`) before its program ended by itself, and neither the run's starter, the gateway nor the time limit had ended it first | Cancelled | interrupted |
| `session_lost` | the gateway heard nothing from the session for three of its heartbeat intervals | Lost | stopped responding |
| `gateway_lost` | the gateway was lost before the run's exit was recorded; the exit is written when the record is sent again | Lost | end unknown |
| `batch_refused` | the gateway refused a batch of the session's, and ended the run | Failed | events refused |
| `run_closed` | nothing: the session's record alone holds it, the gateway's `410` to a run already ended there | by its `state` | none |
| `no_session` | the run was closed with no session started, after its host work failed, such as a fetch or a compose; `exit_code` is `-1` | Failed | no session: the code, its `_` read as a space |
| `model_key_limit` | every model key of the run was at its limit, and the session stopped the runtime; written on `dev.qory.session.exited` and on `dev.qory.run.exited`, with `paused` | Stopped with `paused`, and with `cancelled` from a gateway of the earlier contract; by its `state` with another | usage limit |
| `model_key_switch` | the provider refused a key of the session with 401 while another key of the run was usable or the key's sign-in was renewing, and the gateway ended the session; the run that continues it resumes that session, and waits while the key's sign-in is renewing; written with `paused` | Stopped with `paused`; by its `state` with another | key not valid |
| `model_key_unauthorized` | the provider refused every model key of the run with 401, and none can be renewed; written with `failed`, and no run continues it | Stopped with `failed`; by its `state` with another | key not valid |

A record written before may hold an old name, read in these words:

| Old `reason` | Words | State |
|---|---|---|
| `credential_expired` | permission to run expired | by its `state` |
| `credential_check_unreachable` | couldn't check whether the run may go on: no answer | Failed |
| `credential_check_invalid` | couldn't check whether the run may go on: unreadable answer | Failed |

`quiet` reads as given: "quiet". `stopped` beside Completed or Failed, which Forager does
not write, reads "stopped". `interrupted` comes only with `cancelled`, in the exit the session writes: a local
link's record holds it, and a gateway's holds the same exit, which it accepted from the
session and never writes itself. The exit's code and signal are as the session observed
them: exit 0 when the program shut down cleanly on the signal, 130 from a SIGINT, or
a signal such as SIGTERM when the session stopped it. The run is Cancelled whatever they
are, and the session run's Exit shows them as recorded.

An exit stored under an old name reads in the words of its new one: `run_ended_at_issuer` as
`stopped`, "stopped, no outcome given" whatever its state; `issuer_unreachable` as
`credential_check_unreachable`; `issuer_answer_invalid` as `credential_check_invalid`. A
refusal's code under an old name is shown under its new one.

Any other code is the starter's, and Qory Apiary keeps no list of them: it is shown as
given, with spaces for underscores. `all_checks_passed` beside Completed reads "all checks
passed", `checks_failed` beside Failed "checks failed", `no_longer_needed` beside Cancelled
"no longer needed".

The words stand after the state in the run page's meta line, under State in its Details
rail, in its timeline's last item, after the state in the runs list's preview, and in what
the page announces when a run is cancelled or ends Lost ([ui.md](ui.md), The run page).
The timeline's last item says the exit's reason: for a run given an outcome, whose
reason is the outcome's, it can differ from the others.

A session's run carries `exit_code`: the runtime's exit status, with `signal` when one
killed it, and `-1` with `gateway_lost` and in every exit the gateway writes for it, which
holds no exit status of the runtime's. A record written before may hold an exit with no
`exit_code`, of a run with no process. The rail's Exit
row shows the value as recorded, whatever the state: the signal, else the code, and "not
recorded" for `-1` without a signal. The state comes from `state` and `reason`, never from
the exit code: a run its starter judged a failure can show Exit 0.

The check on `runs.state` allows the seven states and no other value.

A run's starter may give its outcome (The run endpoint). It is stored on the run, not
folded, and it sets the run's state and reason whenever it arrives, before the exit or
after it: `succeeded` is Completed, `failed` Failed, `cancelled` Cancelled, and the run is
not lost (`Apiary.Runs.Fold.outcome/1`). The exit's state and reason are kept beside it
as `exit_state` and `exit_reason`, with its exit code and signal, and, for an exit with
the reason `outputs_invalid`, its `outputs` as `exit_outputs`, and its `fault`'s `from`,
`qory` or `workspace`, as `exit_fault_from`. A rebuild gives the same
run, since the fold applies the outcome after every pass and a rebuild's reset starts from
it. Where the outcome's state differs from the exit's, the run page says both: "Succeeded,
as its starter said; the runtime exited 1". A run refused at its start (`refused_at`)
never started a runtime: it says the outcome's state alone, "Succeeded, as its starter
said". An outcome sent with no state,
stored as Cancelled with the reason `stopped`, has no such sentence: the run reads as any
Cancelled run, with the words "the starter gave no outcome"; the `stopped` Forager writes, with
no outcome, keeps "stopped, no outcome given".

Qory Apiary records what a run reports and starts no run. Once a run's starter has given
its outcome, until the run's `dev.qory.run.exited` arrives, each signed `2xx` to its
batches carries `end` with the outcome's state and reason (Signed POST: the events
endpoint). A run ends by its runtime's exit or at the gateway.

## Liveness

A run is alive from its registration until its `dev.qory.run.exited` or its
`dev.qory.run.refused`, or until it goes silent. Qory Apiary's lost-run check
(`Apiary.Runs.Liveness`) marks a run `lost` when nothing has been heard of it for more than
three of its heartbeat intervals: the `interval_seconds` its registration stated, or for a
run through a gateway its attach, else its heartbeats', else 30 seconds, so 90 seconds in
all. A `running` run is measured from its last heartbeat, else from the arrival of its
`run.started`, and a `pending` run from its attach, for a run through a gateway, else from
when the workspace first heard of it, its registration for a run that registered. A run
through a gateway that is never attached is lost at its `attach_by`, and not before; until
then it holds its node's instance. A run a workspace's queue handed over is also lost at
its backstop (`runs.backstop_at`), should it have no exit by then, however recently it
beat. Its attach sets the backstop to the attach and its first session's 30 minutes of
setup, time limit and 90 minutes of margin, and a run's with no time limit to 87,300
seconds (24 hours and 15 minutes) after it. A run that builds its environment image has
4500 seconds more, for the build before its first session
(`Apiary.Dispatches.RunEnd.build_seconds/0`). Each
next-session answer of a run of a stage with `shared_run: true` moves it to the answer
and the next session's setup, time limit and margin, where that is later, unless the run
is past its backstop or went silent. Neither sets it past the end of the machine lifetime
the claim gave, from the claim. No heartbeat or start that arrives after the backstop
brings the run back, and only its exit changes its state: a run of the queue takes no outcome. A run of the
queue that went 600 seconds without a heartbeat after its attach, before an exit, has its
backstop moved back to the end of that silence when the lost-run check ends its dispatch,
so it is lost from then on in the same way. A heartbeat
counts by the `time` it carries, corrected by the run's clock offset (the smallest arrival less
`time` over the run's heartbeats), plus 300 seconds, and never after its arrival, as the
contract's liveness for the server says; a run's first heartbeat with no offset before it
counts at its arrival. Only the server's clock is compared.

Every event of a run reaches the server from one gateway: Forager's gateway on the node,
under the node's keys, for a run that goes directly, or the gateway that attached it,
for a run through a gateway; a session's heartbeats come through it. So `lost`
means the gateway sent nothing recent for the run. A session that falls silent is the
gateway's to notice, and it ends the run `failed` with `session_lost`, an exit the server
reads as Lost, and final (How a run ends). The lost-run check's `lost` is not final: a
later heartbeat that counts within three intervals of its arrival brings the run back,
and the run's `dev.qory.run.exited` decides its state by How a run ends. For a run
through a gateway, after a loss, only the attaching instance's heartbeat makes the run
live again: each event is stored with the instance id of the request that delivered it
(`events.node_instance_id`), and the fold counts the starts and heartbeats of the instance
that attached the run alone (`Apiary.Runs.Fold.liveness_instance/1`). Another instance's
heartbeat is stored and answered, and moves neither the run's state, nor `lost_at`, nor
its last heartbeat, and a rebuild folds it the same. An event stored before its instance
was kept, and every event of a run whose attaching instance is not known, count as any
heartbeat does. An exit `failed`
with `gateway_lost`, sent later with the run's record, or with `session_lost` keeps the
run Lost, now final, with `lost_at` the exit's time; any other exit sets the state it maps
to.

**After an outage.** A gateway that could not reach the server keeps the run's record and
sends it once the server answers again, oldest first. Its heartbeats arrive late, and each
counts by the `time` it carries, so the record reads as it happened: a run that ended during the
outage stays `lost` until its `dev.qory.run.exited` arrives, and a run still alive runs
again once one of its recent heartbeats arrives, one that counts within three intervals of
its arrival. The access key's last heartbeat is the latest time its runs' heartbeats count
at (the events endpoint, above), never later than their arrival, so a backlog's old
heartbeats do not move it to the backlog's arrival. A run that a backlog's old heartbeats
would hold alive is not counted alive and holds no instance of its node
(`Apiary.Runs.Liveness.alive/2`). Every event of the record is stored however late it
arrives, and a lost run is kept from retention for 7 days after it was lost (the events
endpoint, above). Three limits stay, by the 300 seconds and three intervals, 90 seconds at
Forager's default of 30:

- A heartbeat that arrives within 300 seconds and three intervals of the `time` it carries,
  corrected, still brings a run back, for at most three intervals after its arrival,
  until the next check after them. So after an outage shorter than 390 seconds at
  30-second intervals, a run that ended during it can be alive again for up to 90
  seconds.
- A session's run whose heartbeats all arrive late, because the outage began before its
  first one, has no offset before them: its first heartbeat counts at its arrival and sets
  an offset as late as the backlog, so the run runs again while its heartbeats arrive,
  until its `dev.qory.run.exited` arrives or three intervals after the last of them.
- A run whose machine's clock ran ahead and was then set back keeps the offset the clock
  ahead gave, the smallest, so each heartbeat after it counts the clock's lead less 300
  seconds before its arrival. More than 300 seconds and two intervals ahead, 360 seconds
  at 30, the run is found lost between its heartbeats; more than 300 seconds and three,
  390, no heartbeat brings it back, and it reads `lost` until its `dev.qory.run.exited`
  arrives.

## Failure

Every failure of authentication is `401` with the body `{"error":"unauthorized"}` and
nothing else, unsigned, whether the cause is a missing or empty `X-Qory-Access-Key-Id` or
`X-Qory-Signature-Ed25519`, a key id that is not of the exact form `ak_` and 16 lowercase
Crockford base32 characters (including one that is not valid UTF-8; such a value is refused
before any lookup), a key id that does not exist, a revoked key, a key of a node that was
deleted, a key whose row does not match its integrity code, a signature that is not 64
bytes of base64url or does not verify, or, after the version's `400`, a GET's timestamp
that is not an integer or is outside the window, or, after the body's `400`, a
registration's `time` outside it. The body
never says which. A request under a key id the server does not hold is verified under a
fixed public key all the same, so that it costs what a known one does. Nothing about the
request's headers is logged.

On a GET that verifies, the key records the time, the Forager version from `User-Agent` (when
it is of the form `qory-forager/<version>`) and the contract version from
`X-Qory-Contract-Version` when it is `1`; a request with any other is refused and leaves the
recorded contract version as it is. The Forager version never decides the answer:

- the Forager version is kept to its first 80 characters; a `User-Agent` that is not valid
  UTF-8, or a version with non-printable characters, records no version;
- if recording the use fails, the request still succeeds.

No header value makes the endpoint answer `500`.

## An adapter's work item events

An adapter reports that something changed, or ended, at a system it works with, with the
signed `POST /v1/work-item-events` of the integrations contract
(`work-item-events.schema.json`), of the feature `factory`. The body is at most 1 MiB.
Qory Apiary answers in this order:

1. `400` `invalid_request` for a body that breaks the schema, a member twice included.
2. `401`, unsigned, for a `time` more than 300 seconds from the clock, either way, and for
   a request whose signature was accepted before.
3. `403` `forbidden` for a key that may not report an event (`work_item_event.report`).
4. For a `collection_ref` alone, `409` `connection_ended`, then `connection_suspended`,
   then `collection_not_linked`, decided as for `POST /v1/source-items`. No other subject
   gets a `409`. A `cleared` event gets no `collection_not_linked` where the adapter's
   collection with that ref has a record of the event's kind and key.
5. `400` `invalid_request` for a kind that no item of `event_kinds` in the adapter's
   description has. The kinds are those of the adapter's latest start.
6. A signed `204` with no body.

Qory Apiary keeps one record for each subject, kind and key. The subject is:

- for `change_request_id` with `target`, the change request of the version with that id
  that Qory Apiary sent to the adapter and to `target.collection`, where the change
  request is of that adapter and collection too. Every version of one change request is
  the same subject;
- for `change_ref`, the change request of the adapter with that `collection` and with
  that `ref` as the ref it holds, one that a run opened or one that no run opened and
  Qory Apiary keeps. Refs are compared as given;
- for `work_item_id`, the work item with that id that was taken in from the adapter;
- for `collection_ref`, the adapter's linked collection with that ref.

A `cleared` event of a subject that has a record of its kind and key clears it, whether
or not the collection is still linked or has an open item.

The `204` changes nothing for:

- a `change_request_id` and `target.collection` of no version that Qory Apiary sent to the
  adapter, and a version with no change request;
- a `change_ref` with no change request, and one of a change request that a run opened
  whose `collection` no workspace of its organisation links: no live collection of the
  organisation and the adapter with that ref, or with that ref as its target, is assigned
  to a workspace;
- a `change_ref` of a change request that no run opened, while no workspace has its
  collection: the live collection with that ref is linked to no workspace, and no
  workspace has a target with the adapter and that ref;
- a `work_item_id` of no work item, of a work item taken in from another adapter, and of
  one whose take in was undone;
- a change request or a work item of an organisation whose connection to the adapter
  ended, or that is out of use. No `409` says so;
- an `open` event of a `collection_ref` of a linked collection that has no open item;
- a `cleared` event with no record of its subject, kind and key;
- an event whose state is the record's state, and an event whose `time` is not later
  than the record's `time`. One exception: an `open` `change.checks_failed` or
  `change.checks_passed` event with a later `time` than its open record replaces the
  record's `summary`, checks and `time`, and starts no run.

Three kinds change the change request as well as the record:

- `change.accepted` sets its state to `accepted` and clears every other open record of
  it. Accepted is final: a later `change.closed` is kept as a record and changes no state.
- `change.closed` with `open` sets an open change request to `closed` and clears every
  other open record of it. With `cleared`, it sets a closed change request to `open`,
  once no `change.closed` record of it is open, whichever key each has.
  The records that the close cleared stay cleared, and the adapter sends again those that
  still apply. If the work item's `handed_over` or the outcome of its verification then
  differs from the value in the last entry, Qory Apiary writes the entry of the newest
  version again.
- `change.handed_over` sets what the adapter reported for the change request: handed over
  while any `change.handed_over` record of it is open, whichever key each has. A close or
  an accept clears those records, so it is then not handed over until the adapter reports
  it again. It changes no `handed_over` of an entry and writes no entry.

An `open` `change.checks_failed` event may have `failed_checks`: 1 to 5 checks, each with
its `name` and, optionally, its `log`. The schema refuses it for `cleared` and for every
other kind. Qory Apiary keeps it on the record until the record is cleared, by an event or
by the close or the accept of the change request. Only a run of a process that starts on
the event gets it, in the event's note ([run-api.md](contract/run-api.md)). Every run gets
the names, without the logs, in `change_requests` of `GET work-item`. It is on no page and
in no log line.

An `open` `change.checks_passed` event has `checks`: 1 to 1,000 checks, each with its `name`
and its `state`, `passed` or `no_result`. Qory Apiary keeps it on the record as long as
`failed_checks`, shows it on no page and starts no run for the kind, also where a process
starts on it. Every run gets it in `change_requests` of `GET work-item`. Two versions of one
change request can have an open event at once, as a `cleared` can come late or never. A run
then gets the checks of one version: the `key` of the open event with the latest `time`,
among `change.checks_failed`, `change.checks_running` and `change.checks_passed`.

A `ticket.change_linked` event has `url`, the https address of a change request, and
`work_item_id` as its subject. The schema refuses the kind without `url`, with another
subject, or with a `key` that is not 64 lower-case hexadecimal characters, and refuses
`url` for every other kind: each is `400` `invalid_request` (answer 1). Qory Apiary does
not check that `key` is the SHA-256 of `url`. It keeps `url` on the record of the event,
replaced by a later event that changes the record. Each event of a work item matches the
change requests with its `url` again, one that changes no record included (How Qory Apiary
links a change request to a work item).

An event of a change request that a run opened starts a run where a process of the
workspace's `qory.process/v2` file starts on its kind
([run-api.md](contract/run-api.md), What comes next). So does a `change.base_failed`
event that clears, for each work item with an open change request in its collection. No
other event starts one. Qory
Apiary logs no body, summary or comment.

Where Qory Apiary reads more into a member of the run contract than its schema says:

- `name` of a folder, in a base of the findings and in `change_requests` of a
  next-session request: the schema says Qory Apiary reads no meaning into it beyond
  telling the folders apart, and gives no rule for it. Qory Apiary computes the name of
  the folder of each change request that the run's documents list by qory's rule
  (`Apiary.Runs.RunCredentials.folder_name/1`), takes a base in a findings post only with
  one of those names, and finds by it the target of the base that a merge replaces
  (run-api.md, POST findings and POST next-session).

## The change requests an adapter reports

An adapter reports the change requests of a collection with the signed
`POST /v1/changes-seen` of the integrations contract (`changes-seen.schema.json`), of the
feature `factory`. The body is at most 1 MiB. Qory Apiary answers in this order:

1. `413` `payload_too_large`, unsigned, for a body over 1 MiB.
2. `400` `invalid_request` for a body that breaks the schema, a member twice included.
3. `401`, unsigned, for a `time` more than 300 seconds from the clock, either way, and for
   a request whose signature was accepted before.
4. `403` `forbidden` for a key that may not post change requests (`changes_seen.post`).
5. `409` `connection_ended`, then `connection_suspended`, then `collection_not_linked`.
   The last is for a collection that no workspace has: no live collection with that ref
   is linked to a workspace, and no workspace has a target with the adapter and that ref.
6. `400` `invalid_request` for a part of a listing that disagrees with the parts before it:
   another `started_at`, a second last part, or a part after the last.
7. A signed `204` with no body, or `503` `unavailable` when the report cannot be stored.

For each change, Qory Apiary finds the change request of the adapter with that collection
and `ref`:

- With none, it keeps a new one, open, that no run opened.
- One that it holds takes the `title`, `change_kind`, `links`, `urls`, `texts`,
  `write_path`, `base_ref`, `author_name`, `created_at`, `body` and `body_format`, and the
  `url` where no run opened it. A run's change request keeps the `url` of the adapter's
  reply. An absent optional member removes the one it held, and an empty `body` counts as
  absent. A `time` older than the one it holds for that `ref` changes nothing.
- One that another organisation holds, from when the collection was that organisation's,
  is not changed, and the answer is still the `204`.

A `created_at` on a day that no month has, such as 30 February, breaks the schema (answer
2). Qory Apiary looks for no key and no address in a `body`, and logs none.

A report changes no change request's state, and a listing, complete or not, closes and
removes none. The bookkeeping of a listing goes a day after its first part. Of two changes
with one `ref` in a body, the last is kept. Qory Apiary then links each change request that
the report changed to work items again (How Qory Apiary links a change request to a work
item).

## The keys of a connection

The `application_adapter` role of an adapter's description may list the names of keys that
an organisation enters on the adapter's page (`connection_secrets`). The adapter keeps them
in Qory Apiary, one set for each connection, with the signed
`POST /v1/connections/{connection_id}/secrets` of the integrations contract
(`connection-secrets.schema.json`), and reads them back with the `GET` of the same path.
Both are of the feature `factory`. Qory Apiary answers the `POST` in this order:

1. `413` `payload_too_large`, unsigned, for a body over 1 MiB.
2. `404` `not_found` for an adapter installed with Qory Apiary that
   `QORY_INSTALLED_ADAPTERS` no longer lists, whatever its body.
3. `400` `invalid_request` for a body that breaks the schema.
4. `401`, unsigned, for a `time` more than 300 seconds from the clock, either way, and for
   a request whose signature was accepted before.
5. `403` `forbidden` for a key that may not store them (`adapter.connection_secrets_set`),
   then `403` `connection_unknown`, `409` `connection_ended` and `409`
   `connection_suspended`. A pending connection is taken, because the keys come before the
   return that connects it.
6. `400` `unknown_server_key` for an envelope sealed to a key that the instance does not
   hold. `400` `invalid_request` for one that does not open for this adapter, access key and
   connection, for a plaintext that breaks the contract, and for a name that the adapter's
   latest description does not list in `connection_secrets`.
7. A signed `204` with no body, or `503` `unavailable`.

The keys replace the whole set of that connection. A refused request leaves the set as it
was. The `GET` answers a signed `200` with the set, sealed to the access key that signed the
request and bound to the connection. With no key stored, it is an empty list. It refuses as
in 2 and 5, and a pending connection is `connection_unknown` to it.

Qory Apiary deletes a set:

- in the transaction that ends its connection, whatever ends it: Uninstall, the adapter's
  report, the removal of the adapter or the deletion of the organisation;
- when it was stored more than an hour ago and its connection has no live grant, so a set
  that never came into use does not stay. A job looks every ten minutes.

While the organisation is out of use, its sets stay and both requests answer
`connection_suspended`. No list of secrets names these keys, and no run gets them.

The name of the organisation is in the connect pass of every adapter, as
`organisation_name`, without the characters that the contract refuses and at most 120
characters long. `GET /v1/grants` gives the `organisation_id` of each grant.

## How Qory Apiary links a change request to a work item

Qory Apiary applies the rules of the integrations contract (its README, How the control
plane links a change request to a work item), and its tests run every case of
`fixtures/key-match/key-match-cases.json`. Where the rules leave a choice:

- An open work item is a live one, and a closed one is finished. An undone one is linked
  by nothing until it is taken in again.
- A workspace uses a collection as a target while it has a target with the adapter and the
  collection's ref.
- The ticket of the run that opened a change request counts among the tickets with its
  key, so a key that another open ticket has too matches neither. The run's work item gets
  no link of this kind, as the run links it.
- Each open ticket with a key counts, whatever its source declares. The one ticket of a
  key is linked only where its source declares `keys_unique`.
- The links of a change request that was accepted or closed are only added to.
- An undo that leaves a work item undone removes its links. A link that a member removed
  stays removed after a later take in.
- The end of a work item, and a change of a ticket's `key` or `url`, of a collection's
  workspace or of `keys_unique`, change no link until the next report, event or take in.

## Members a reader does not define

These readers of Qory Apiary ignore a member that their schema does not define, at any
depth: a node pool's requests (A run of the queue), the next-session request
([run-api.md](contract/run-api.md)), an adapter's declaration, listing of collections,
sources disconnect, grant report, grant end and both secrets uploads, the plaintext of its
sealed secrets, its connect return token, its answers to `resolve`, `run-credential`,
`read` and `read-public`, its reply to a change request, its work item events and its
reports of change requests, and a source's items, comments and failure reports. A sender that needs a member acted on lists the
member's JSON Pointer in the document's `must_understand`, above all a member that
narrows something, such as an expiry, a limit or a restriction, since a reader that
ignored it would allow more than the sender meant. The reader refuses a document whose
`must_understand` lists a member that the reader does not read, with the refusal it gives
a document of the wrong form, `400` `invalid_request` for a request. It refuses a list that
breaks the bounds too: at most 32 pointers, none twice, each at most 256 characters (and
1,024 bytes), with no line feed, and with `~` only as `~0` or `~1`.

The credential of an answer to `run-credential`, the Forager contract's credential
document, and each of its apply items may have a `must_understand` too, counted from the
credential or the item. Qory Apiary refuses the answer when one lists a member it does not
read. It reads a credential's `version`, `token`, `expires_at` and `apply`, and an item's
`hosts`, `scheme`, `username`, `header`, `methods` and `paths`. It still refuses a
credential with `placeholders` and an item with `token`, `push_refs` or `push_ref`. It
keeps, seals to the gateway and records only the members it reads: no other member of the
answer is stored, logged or passed on to the run.

A run's `dev.qory.run.exited` follows the same rule. Qory Apiary reads its `state`,
`exit_code`, `signal`, `reason`, `duration_ms`, `outputs` and `fault`, and ignores any
other member. A `fault` whose `from` is neither `qory` nor `workspace`, or whose `module`
is not 1 to 64 code points, reads as no fault. An exit whose `must_understand` lists any other member is stored, as every event
is, and read for none of them: the run ends `failed` with the reason `batch_refused`, at
the exit's time, so it does not wait for its backstop.

The Forager contract's `runtimes.json` is read when Qory Apiary is built
(`Apiary.Kinds.Runtime.read!/1`). A member of a runtime that Qory Apiary does not read is
ignored. The build fails for a runtime, or an `auth` of it, whose `must_understand` lists
a member Qory Apiary does not read, and for a `scheme` or a `format` outside the
contract's lists.

The `auth` of a model provider's API in an integration's description is the Forager
contract's `auth.schema.json`, open at its root. Qory Apiary reads a description whose
auth has a member that the contract does not define, and leaves the member out of the
run's configuration, as it leaves out the auth's `must_understand`: the configuration's
auth has only `scheme`, `header`, `username`, `oauth`, `account_header` and
`account_claim` (`Apiary.Runs.ProviderCredential`). An auth whose `must_understand` lists
any other member, `/must_understand` included, breaks the schema, so the description is
refused (`description_invalid`): a release with it does not become ready, and an
adapter's declaration with it gets `400` `invalid_request`. A service definition's auth
is a separate schema of Qory Apiary, closed to any member it does not define, and takes
no `must_understand`.

## Assumed

The contract has not fixed these; Qory Apiary chose, and Forager should match:

- The signature is decoded strictly: base64url without padding, 86 characters for 64
  bytes. Padding, the standard alphabet or another length is `401`, like a signature that
  does not verify.
- The query string joins the path with `?` only when non-empty, so `/path` and `/path?`
  sign differently.
- `X-Qory-Instance-Name` is kept as the instance's display name and decides nothing; the
  instance id is a signed line, and authorisation rests on the access key alone.
- `User-Agent` that is not `qory-forager/<version>` is accepted; only the recorded Forager
  version is left empty. The same holds for a version that is not printable text, and a
  version longer than 80 characters is recorded truncated.
- The discovery path is `/.well-known/qory-configuration`, without a trailing slash, and
  answers JSON only (no content negotiation on `Accept`).
- The public base URL of the document comes from the application's URL configuration,
  not from the request's `Host` header.
- On every signed endpoint, a `X-Qory-Contract-Version` that is not the integer `1`
  (absent, another number, not a number, sent twice) is `400` with the versions served,
  once the request has verified, after the `429` and the instance id's `400`. At
  enrolment the header is read before the code, unsigned: sent twice it is `400`
  `bad_request`, and any other value that is not `1` is `400` with the versions served,
  after the per-address `429`.
- The body limit is 2 MiB for a batch, twice the mebibyte the gateway cuts a batch at, and
  64 KiB for a registration; it is checked before the signature.
- The rate limit is per access key and per node: 50 batches a second, 100 at once
  (`config :apiary, Apiary.Runs.RateLimit, rate: 50, burst: 100`). Every request that passed
  the `413`, the `415`, the `400` of a header sent twice and the `401` spends a token,
  whatever it is answered after that: a `400`, a `409` and a `410` count like a `202`, so a
  key that keeps sending what is refused is slowed like any other. What is refused before,
  and so an unauthenticated request, spends nothing. Discovery spends none. A run's
  registration and its reloads spend a separate bucket, per access key and per node,
  the same 50 a second and 100 at once
  (`config :apiary, ApiaryWeb.Contract.RegistrationController, rate: 50, burst: 100`): a
  gateway registers a run as it opens, within its tries, and reloads it on a new digest,
  and a flush of events never spends it.
- A batch holds at most 1000 events, `data` nests at most 64 levels, `time` is in the years
  1970 to 9999, and `sequence` starts at `0000000001`; anything else is `400`
  `invalid_request`.
- Events are stored as received and unknown types are kept. The one exception: a NUL
  character inside `data`, which Postgres cannot hold, is stored as U+FFFD; a `type` with one
  is not a batch.
- `time` may carry any RFC 3339 offset and is stored in UTC, to the microsecond.
- `X-Qory-Delivery` that is absent or not a UUID does not fail the delivery: the batch is
  stored and its delivery is recorded with no delivery id (null), so such a delivery is
  deduplicated by event id only.
- `X-Qory-Timestamp` sent twice on a POST is `400` `bad_request`, as on a GET, though a
  POST's timestamp is not read.
- A `POST` answers `503 {"error":"unavailable"}` when the database refuses the batch or
  cannot be reached: the transaction is rolled back, the log names the kind of the failure and
  nothing of the batch, and no `X-Qory-Configuration` is sent. The gateway retries anything that
  is not `2xx` or `410`.
- The path is matched after percent-decoding, as the router matches it: `/v1/%65vents` is the
  events endpoint, signed and verified like it.
- The run endpoint never answers `304`, whatever `If-None-Match` says: to the gateway any
  answer to a registration but `200` is no run, a `5xx` or a `429` once its tries are
  spent, and any answer to a reload but `200` a reload that failed. The `ETag` is there
  for a person with `curl`.
- A label that names a target (`forge` or `repository` in the software domain) names one
  when it is a string of valid UTF-8, not empty, at most 256 bytes, with no control character: C0, DEL, C1 (U+0085 among them),
  U+2028 and U+2029, anything that ends a line somewhere. A label that fails this is neither
  cleaned nor cut, since either would file the run under a target it did not name. The
  run is kept with its labels as sent, belongs to no target (the console lists it as
  unassigned), and is served the workspace's baseline. One function decides this for the
  projector and for the wire. A target is keyed on its adapter and the adapter's ref of
  its collection, and has the address as `system` and `path`. A run of a workspace's queue
  takes the target of its work item, or, for a run of the step `prebuild` from before, of
  its collection, by adapter and ref. Any
  other run takes the one target of the workspace at the address in its labels, or none
  where no target or several have it: labels never make a target. So a registration, a
  reload and the digest in an answer pick the same target as the projector, or none. On the wire the labels are the registration's, compared to the
  stored ones byte for byte; labels the contract's rules refuse are `400
  invalid_request`, and a target's label that passes them but cannot name a
  target, one with a control character, is the baseline and not an error. Nothing of
  the labels is logged.
- The run's other labels are kept as sent. A `task` label is an ordinary label, shown
  under Labels with the others; it neither titles nor filters a run.
- What a run is about is `about` of `dev.qory.run.started`, optional, read member by member
  (`Apiary.Runs.Fold`). No string of it, key or value, may hold a control character (U+0000
  to U+001F, U+007F to U+009F, U+2028, U+2029). `kind` (1 to 64 bytes), `title` (1 to 256
  bytes) and `details` are each kept whole or dropped whole when they break a rule.
  `details` is a JSON object of at most 8192 bytes as the event carries it (compact, with
  `<`, `>` and `&` written as `\u003c`, `\u003e` and `\u0026`), at most 4 levels deep
  (`details` itself the first, an array a level like an object), each key at any level 1 to
  64 bytes; one bad key or string anywhere drops it whole. A member name given twice in
  `details` cannot be seen once the event is decoded, which keeps the last: Forager
  refuses it. `subjects` is a list of `{type, ref, url?, title?}`: a subject whose `type`
  does not match `^[a-z0-9]+([ _.-][a-z0-9]+)*$` in at most 64 bytes, or whose `ref` is not
  1 to 256 bytes, is dropped alone; its `title` (1 to 256 bytes) and `url` (at most
  2048 bytes) are dropped from it alone when they break theirs. A `url` is kept only when it
  is absolute `http` or `https` with a host and no user name or password. Subjects are
  de-duplicated by type and ref, the first kept, and more than 16 are cut to the first 16.
  Forager refuses a run whose `about` breaks any of these; the fold drops the part that
  breaks one, for whatever reaches it. A type is shown as given: Qory Apiary knows no
  subject types. A later `run.started` replaces all of it, like every other field. A run's
  title is its `about` title, shown under the run page's heading, which says `Run` and its
  number, as its breadcrumb and the lists do; the Overview shows the title, else its
  command line, else `Run` and its number. The
  registration carries `about` beside the labels, held to these rules whole
  (`Apiary.Runs.About.validate/1`: a registration whose `about` breaks one is
  `400 invalid_request`), and kept on the run as `registration_about`. It never selects a
  policy: the policy is chosen by the registration's labels.
- An exit without a `state`, which the contract requires, is Lost with the reason
  `session_lost` or `gateway_lost`, and Failed with any other reason, or none
  (`Apiary.Runs.Fold.exit_state/2`).
- When the run configuration cannot be read, a registration is answered `503
  {"error":"unavailable"}` and nothing is stored, which the gateway asks again within its
  tries as a run opens (The run endpoint, above). To the last try it is no run: the run
  fails closed, as it does on any answer but `200`. A managed workspace is never answered
  `{"version":1}` for a read that failed, which would start the run without its policy.
- The digests in an answer to a batch are read after the commit, never rendered: one read
  that says whether the workspace's policy is managed (an index on `run_configurations`),
  then, for a managed workspace, the newest configuration of the run's target (one
  read of an index), and the baseline's after it when the target has none;
  while the run's target is not known yet, a lookup of the target by its labels or
  of the reported digest comes before. Three to four small reads, not one. If a read fails
  the header it decides is absent, which means nothing to the gateway, and the delivery is
  still `202`.
- A run of a workspace's queue is answered the digest for its work item's or its
  collection's target, by adapter and collection ref, the baseline's when it has none.
  Any other run that registered is answered the digest for the target its
  registration's labels name, the baseline's when they name none, whatever its events
  say (`Apiary.Policy.Serving.digest_for/4`). A run that did not register has its target
  known to the server once its `run.started` is projected, which is after the receiver
  answers. Until then the answer's digest is, in this order: that of the target the
  batch's `run.started` labels name; else, when the request's
  `X-Qory-Run-Configuration` is a digest in force in the workspace (the baseline's newest,
  or any target's newest), that digest; else the baseline's. A gateway told a digest it
  does not hold reloads once and remembers the answer it tried, so the worst case is one
  reload that changes nothing.
- A launch of Claude Code can write several `dev.qory.runtime.result` lines: a subagent that
  runs in the background adds one when it hands back and one when it notifies. The
  `cost_usd` and the `usage` of each line count the launch so far, subagents included, so
  they are totals and not parts: Forager's descriptor sums `usage` from `modelUsage`, and
  `cost_usd` is `total_cost_usd`. `dev.qory.runtime.subagent_finished` carries no cost. So
  Qory Apiary takes a session's cost and tokens from the last line that has them, and never
  adds those of the lines of one session together. The last line is the
  one with the highest `line`, the number of the line of the session's standard output; the
  lines with no `line` come after those with one, and lines with the same `line`, or none,
  are ordered by event sequence. A session is a `session` number, from 1; a result with no
  `session` is of session 1. `turns` and `duration_ms` are summed over the lines, up to the
  bound of the column, because each line counts its own turns and its own time (the three
  lines of one fixture have 9501, 1490 and 3 ms); and the session is an error when any line
  has `is_error` true. A run's cost (`runs.cost_usd`) is the sum, over its sessions, of each
  session's cost: a second session is a second total. A line without a cost leaves the cost
  of the line before it, and a run whose results carried none has no cost (null), which the
  console reads as unrecorded, not as free. A value that is not a JSON number, negative or
  absurd (a billion dollars or more) is read as absent, and so is a count that is not an
  integer of 0 or more. The fold reads all the run's results again at each pass that has
  one, the ones already projected included, so a rebuild and a run projected in many passes
  have the same cost (`Apiary.Runs.Sessions`). Runs projected while the fold still summed
  the lines of a session keep that sum as their cost until they are rebuilt.
- A session's record (`session_records`, `Apiary.Runs.SessionRecord`) is written, one for
  each session number of a run, after the pass that projected one of the session's
  `dev.qory.session.started`, `dev.qory.runtime.started`, `dev.qory.runtime.result` or
  `dev.qory.session.exited` has committed, in a separate transaction, and again after every
  later such pass, to the same row. For a run that a workspace's queue handed over, the
  records are written once more after the end of its run of the queue has committed,
  whichever end it is: its exit or refusal folded by the projector, the lost-run check, a
  machine that stopped, or an input that could not be formed. The write runs outside the
  end's transaction, so the end's locks are not held, and a write that failed before the end
  is made good; it writes nothing for a run with no session event. A failure of a write is
  logged and the records stay as they are. The write holds the run's projection lock and,
  `FOR KEY SHARE`, the run's work item, run of the queue and run, in the order the end of a
  run locks them, so the end and the write lock in one order. It has a row for a session
  with a start that is not `bare` or with a result; a session with no runtime, and a refused
  join, which has an exit and no start, have none. Its work item, target, stage, workflow
  and attempt come from Qory Apiary, not from the events: the attempt is
  `dispatch_runs.attempt`, so the run that continues a paused run has the paused run's
  attempt plus 1, while the paused run keeps its record as attempt 1; the stage and workflow
  are those of the run of the queue, and, for a shared run, those of the row of
  `shared_run_sessions` that Forager's session number is: the row whose reported
  `forager_session` is the number, else, for a session that no report ended, such as the one
  open when a run paused, the newest row with none, else the row of that sequence. A run the
  queue did not start has none of the five. The model is that of the session's
  `dev.qory.runtime.started` in the main conversation, and none when no such event says it:
  the run's `run_settings` are not proof of what ran. A step that a rerun keeps is not run
  again, so it has no session and no record; its record stays on the run where it ran. The
  records stay when `Apiary.Retention` deletes the run's events, and a run whose events
  retention has deleted or is due to delete is not written to: its records, and its cost,
  are what is left.
- A key report that has a `session` (`model-keys-report.schema.json`) is also counted into
  that session's key windows (`session_key_windows`, `Apiary.Runs.SessionKeyWindow`): one
  row for each session, key and window, with the utilization of the report with the earliest
  `observed_at` of the session, the one with the latest, and their difference, `share`. A
  report that Qory Apiary does not store as a key's state, for a window or a key it does not
  keep or a value the run no longer has, is not counted, and neither is an item with no
  utilization. A report with no `session`, or with one above 2,147,483,647, changes no
  session's windows. So does a report for a run that retention has deleted the events of, or
  is due to delete, which the report finds out under the run's projection lock; the write
  takes the same locks as the records' write. A report that names a session the run never
  started makes an empty record for it, with its windows, and the session's events fill the
  record when they come. The gateway sends a report when a session starts and when it ends,
  so the first and the last are the utilization at the start and at the end, and the reports
  between them can only move the last. A report that arrives after the run ended is counted
  as for the states, within 60 seconds of the end. A share is only comparable within one
  key: one percent of a large subscription is more than one percent of a small one.
- The optional `peak_memory_bytes` and `cpu_time_ms` of `dev.qory.session.exited` are
  the enclosure's peak memory, in bytes, and its CPU time, in milliseconds, measured
  inside the enclosure, and Forager's contract marks them as not for limits or billing.
  The enclosure is everything behind the session's wall: the agent, a nested Docker
  daemon, the containers the agent starts, and the setup commands that run inside it.
  Forager sends them only when the runtime exited behind a wall. Qory Apiary assumes one
  `dev.qory.session.exited` per session. The run keeps the highest peak of its sessions
  (`runs.peak_memory_bytes`) and the sum of their CPU time (`runs.cpu_time_ms`), each
  event once by its id; the sum stops at the bigint maximum. A second
  `dev.qory.session.exited` for the same session, with a new event id, is counted twice:
  its CPU time is added again. A value that is not an integer from 0 to the bigint
  maximum is read as absent, so a value above Forager's maximum of 2^53-1 is still read.
  A run whose sessions reported neither value has null in both, which the run's page
  leaves out.
- Tool invocations are read by the same pipeline as any egress: a `dev.qory.run.egress`
  with `tool` is a connection keyed like any request, by host, port and path, and the
  tool is not part of the key, since the contract refuses a host two tools serve. The
  projection keeps the last attempt's `tool` (a non-empty string, cut at 255 bytes) and
  `status` (an integer from 100 to 599; anything else is absent) in `connections.last_tool`
  and `last_status`, last by sequence like the other `last_*` columns: an attempt without
  `tool` clears it. Only a request decided on its path names its tool; a connection
  refused on its host (deny list, the wall's guard, the allow list) carries none and is a
  plain connection. A request a path rule refused names its tool as well, and never
  reached it: a tool invocation is an egress event that names a `tool` and whose
  `decision` is `allowed`, and nothing else (`Apiary.Runs.tool_invocation?/2`, and its
  SQL twin on `last_tool` and `last_decision`). The fold keeps the tool of a refused
  request as of any other, and the pages read the decision with it. The fold reads
  `tool` and `status` from any egress event that carries them. `request_id` is not projected: the timeline reads it from the event, where one
  request is shown. The `tools` of `dev.qory.run.policy_applied` are read like its
  `credentials`: twenty at most, each with ten hosts at most. A credential use and a tool
  may contain `argument`, the argument the policy passed to it (up to 4096 code points in
  the contract). The policy in force in a run's Details reads it whole, cut only past
  4096 code points; the timeline's policy applied item reads a tool's cut at 256
  (`Apiary.Runs.Record.Timeline.max_argument/0`), and its one-line summary shows the first 64 of them, with the 256 in the argument's title. A
  cut argument ends in `…`. Lengths are code points, as the schemas' `maxLength` and the
  database's `left` count them, in the query and in `Timeline.slim/1` alike. The event
  lists each use of a credential, all with the same name and argument; Details
  shows them as one entry with the hosts of every use. It reads the first twenty uses and
  the first twenty tools, and counts the different names and arguments among all of them,
  so "and N more" is the number of entries, grouped, that it does not show. The vendored
  policy schema at the pinned ref also lets a policy select `tools` and an `image`, which
  Qory Apiary does not render; the tests of tool invocations and of arguments use separate
  fixtures beside the contract's.
- What the gateway does with the policy document, read from `gateway/internal/proxy`,
  `policy` and `session` of Forager at the pinned ref, and what Qory Apiary
  renders for it:
  - A connection whose host equals an entry of `egress.allow_first` is allowed first, in
    either mode. Any other connection is decided by `egress.deny`
    (`Proxy.decide`), in either mode and with the first matching deny entry as the rule,
    then by `egress.allow` and the mode. Only a connection that was allowed is
    terminated and held to `egress.paths`. A host that is only in `paths` is denied under
    `enforce`. So a host held to paths is rendered in **both** `allow` and `paths`, or,
    for an integration's host, in `allow_first` and `paths`. A runtime's host is in
    `allow_first`, and in `paths` only with `/*`, where a `*.` key of `paths` covers it.
    A denied host is never in `paths`: it is never reached.
  - A host several keys of `paths` cover is held to the most specific one: its name
    itself, else the `*.` key with the longest suffix (`policy.HostPaths`). A `*.` key of
    `paths` also holds every allowed host below it that no more specific key names. Qory
    Apiary still refuses, at write time and with a sentence, a `*.` suffix held to paths
    above any other allowed entry; a name held to paths under a `*.` suffix that is free of
    paths is fine and rendered.
  - `deny` beats `allow` whatever the shapes, so a deny of a host below an allowed `*.`
    suffix is said as it is: `allow: ["*.example"]`, `deny: ["tracker.example"]`. A `*.`
    deny still takes the allow entries it covers out of `allow` (the gateway would deny
    those hosts by the deny anyway), so the document lists what is reachable and nothing
    else, and a policy's count of hosts allowed is the truth. The one shape the document
    cannot say is a `*.` deny with an allow below it that outranks the deny (the workspace's
    unlocked `*.example`, a target's rule allowing `api.example`): the allow wins by precedence
    and is rendered, and the deny is not written to `deny`, since an entry there would
    deny the winning host too; it still takes out the allow entries it outranks, so under
    `enforce` those hosts are denied by having no allow, and under `observe` they are
    reached and recorded with no rule (`Apiary.Policy.Resolution`). Nothing is ever
    rendered that allows more than the page shows, or denies what the page says is
    allowed.
  - A policy with `paths` or `credentials` needs a wall: without one Forager refuses to
    start the run, in either mode, and on a reload it takes the hosts held to paths out of
    `allow` and refuses a configuration that selects credentials. Qory Apiary renders what
    the rules say and selects no credential; the page and the export say that paths need
    a wall.
- Enrolment: the same code posted again with the same public key, a proof that verifies and
  a fresh timestamp, while the code's 15 minutes last and the key is not revoked, is the
  same `201` for the same key, as it is now, once within the code's limit; the contract
  says a used code is `401`, and says nothing of a repeat. Any other key on a used code is
  `401`.
- Enrolment: the published fixture keys are among the key checks, so a fixture key is the
  unsigned `409` `key_invalid`; the contract has every side refuse them, and names no step.
- Enrolment: the instance's key does not rotate, so a code it issues carries one
  fingerprint; a code that carries two, or another, is `401`.
- Enrolment: the key's label is the code's label hint, else the name the machine sent,
  with `-2`, `-3` and on when a key of the node in use has it already.
- Enrolment: the contract names no content type for the request; Forager sends
  `application/json`, so that is the one accepted: the media type, whatever its case and
  whatever parameters follow, in each value sent. The contract's `400` `bad_request` for "a header
  sent twice" names no headers at enrolment, and the four it names for a signed request are
  not in one; the headers counted are the two the enrolment reads, `Content-Type` and
  `X-Qory-Contract-Version`, so a header a proxy repeats, such as `X-Forwarded-For`, is no
  refusal. A `Content-Type` sent twice, each `application/json`, is that `400`; with one
  value of another type it is the `415` before it.
- Enrolment: the rate limit is per address, 1 a second and 10 at once
  (`config :apiary, ApiaryWeb.Contract.EnrolmentController, rate: 1, burst: 10`), counted
  once the content type and the headers pass, before the version or the body is looked at,
  so a request refused at `413`, `415` or a header sent twice spends none of it; the
  contract does not mention `Retry-After`, which the `429` carries all the same; and per
  code, 1 a second and 5 at once (`code_rate`, `code_burst`), counted only once the code
  is accepted and the key proven, so a refused code or an unproven key spends none of it. The contract fixes the order, not the numbers.
- Enrolment through a gateway: the gateway relays the body unchanged (the Forager
  contract's relay), strips `X-Forwarded-For`, `Forwarded` and `X-Real-Ip`, and signs the
  request under its access key, so it arrives from the gateway's address, which
  `ApiaryWeb.Origin` gives as any peer's. A node's code is accepted as a direct one, with
  no check of which gateway relayed it: the code decides the node, and the relay's
  headers are not read. A run code is redeemed only through the gateway the claim bound
  it to (Enrolment). The signed answer is bound to the machine's `proof`, which the
  gateway passes back unchanged. Every machine behind one gateway shares that address's limit, 1
  a second and 10 at once, which is not raised for a gateway's address, and the audit
  entry of the key's arrival records the gateway's address as `remote_ip`.
- Model keys: the contract writes `model_key_limit` with `paused` alone, on
  `dev.qory.session.exited` and on `dev.qory.run.exited`, and `paused` with
  `model_key_limit` or `model_key_switch` alone; a step never ends `paused`. Qory Apiary reads that pair as
  Stopped (How a run ends), so a run that paused is never read as a person's cancel or a
  failure, and reads `cancelled` with `model_key_limit`, which a gateway of the earlier
  contract sends, the same way. With another `state`, or none, Qory Apiary reads the
  exit by its state, with no pause and no continuation, and logs one line; an exit
  `paused` with a reason other than `model_key_limit` or `model_key_switch`, or none, is
  read as one of an unknown state, with one
  line too. The contract also writes `model_key_switch` with `paused`, for a run whose
  provider refused a key while another key is usable or the key's sign-in is renewing;
  Qory Apiary reads that pair as Stopped as well.
- Model keys: the contract has the gateway send its last report within 10 seconds of the
  run's end. Qory Apiary records a report that arrives at most 60 seconds after the run
  ended, by the server's clock, at the first arrival of its `dev.qory.run.exited` or
  `dev.qory.run.refused` or by another path of the server, then returns `410`, so a
  report that a gateway sent as the run ended is not lost.
- The transcript of a paused run: the contract lists `GET /resume/transcript` among the
  run API's requests. Qory Apiary serves it with the feature `observability`, the run
  endpoint's, not `workflow_model`, the other run API requests' feature: a run
  configuration has `resume` only where a run started, and a run starts only where the
  run endpoint is served.
