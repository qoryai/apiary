# The run API

A run, an agent on a machine, uses the run API to read its work item and the work
item's artifacts, to push artifacts and its verdict, to report the commits it pushed, to read and
write the findings of the work item, and, in a stage whose workflows share one run, to get
its next session. Each request is signed with the
access key of the gateway the run goes through; the run has no access key.

The run API is part of the feature `workflow_model`, which is off by default. On an
instance without the feature, a request that verifies gets `404` with the error page,
signed: the same body and type as a path the router does not know. A request without
a signature gets the `404` of a path the router does not know.

The code is in `lib/apiary_web/contract/run_api/`.

## The run's access level

The `access` of the run's documents is `read`, `write-no-push` or `write`
(`documents.schema.json` of the run contract). It sets what the run may do on its target,
not what it may do through the run API: a run of any level reads its work item and pushes
artifacts and a verdict. A run with `write-no-push` has a writable checkout and a work
credential with read access, so its credential cannot push to the target.

Qory Apiary computes the level once, when it claims the run. The level is the lowest of
three levels, from lowest to highest `read`, `write-no-push` and `write`: the level the
run's workflow declares in the harness's stack (`workflows.<workflow>.access`), the
`access` of the workflow's entry in the stage of `process.yaml`, which may be `read` or
`write-no-push`, and the `access` of the entry's process there. An entry or a process
with no `access` leaves the level as it is; a workflow that sets none declares `read`. A
run of a stage whose version has no entry for its workflow has `read`.

A run of a stage with `shared_run: true` has the highest level of the stage's entries, and
`write` where that is `write-no-push` and the harness's stack declares `write` for no
workflow of the stage: qory merges the base before the run's first session and pushes the
merge. The agents of such a run still push nothing. Where the stack declares `write` for one
of them, the run keeps `write-no-push` and merges no base. A run of a stage whose workflows
only read has `read`. The first run of a process that starts besides at take in runs the
process's first entry alone: it has that entry's level, in a stage with `shared_run: true`
too, and no `session_access`.

## A change request the run may write to

A run may list two change requests: the one its work item was taken in from, and one
that a member names for that run alone, with the runs that continue it after a pause.
Nothing that an integration or a person outside the organisation writes gives a run one:
not a ticket's key, an address or a link. Every run of a work item that was taken in from
a change request lists it, at every access level: it checks it out, and writes to it only
where its access is `write`. A run does not list it where a run opened it: the run's own
branch is that change request's. One that is both is listed once. The run's documents then
have:

- `change_requests`, with one item for each: the change request's `collection`, `ref` and
  `write_path`, its `base_ref` where the integration reported one, and `why`, `source`
  for the change request the work item was taken in from, `grouped` for a grouped work
  item's place (below), with no `ref` where that work item has no open change request,
  else `named`. These are the change requests that the run may write to; `change_requests`
  of [GET work-item](#get-work-item) is the work item's open ones, with their checks;
- `must_understand` with `/change_requests`, and `/change_requests/<n>/base_ref` for each
  item with a `base_ref`;
- `access` `write` for a named change request, and `shared_run` true at any stage, so qory
  merges the base into the change request before its first session (POST next-session);
- `read_targets` with the change request's collection, where that is not the run's
  target: qory finds its repository there;
- `workflow`, the workflow of the process that starts on the change request's first open
  event that no session handled, in the order of the file's processes, else the workflow
  of the process that starts on `feedback`.

In that run alone, the change request's open events are events of the run
([What comes next](#what-comes-next)), and a failing base of its collection holds the run
as for a change request of the work item. The run runs no session of the stage, and no
verdict of it moves the work item: its `changes-requested` returns nothing. Outside that
run, the change request's events start no run.

For a run with access `write`, the push credential takes two more refs, which the
workspace type gives: in a software factory `refs/heads/` with the `write_path`, and
`refs/heads/<write_place.ref>-<name>`, the branch that qory pushes to when it cannot push
to the `write_path`. `<name>` is qory's name for the change request. They are on `push-1`
for a change request of the run's target. Another collection has its credentials, for
that run alone: `work-2`, to read, and `push-2`, to push those two refs only. A run with
another access level gets no ref and no `push-2`, and so does the run that picks the
stage where a work item starts, which has no push credential at all. The claim fixes
these refs for the whole run: a `write_path` that changes later, or a change request
named or closed later, does not change them.

For a run that pushes, and for a named change request, the claim ends the run before it
starts, with the end cause `change_request_unwritable`, where one of these does not hold:

- the change request is open, has a `write_path` that is not its `base_ref` and does not
  start as the places of runs do (`qory/` in a software factory), and is of the run's
  organisation and of the integration of the run's target; no run opened it;
- its `write_path` is not its collection's `default_ref`, the ref that the integration's
  latest listing of collections gave as where its change requests merge by default. Where
  the integration gave none, the system's own protection of that ref is the guard;
- its collection is live, connected and linked to the run's workspace;
- for a named change request, the run's access level is `write`;
- the `write_path` makes a ref that a push credential takes;
- its collection is the run's target by its ref and its address, or is not by both, and
  in that case the credentials of the two cover no path of one host together.

A run that pushes nothing, one below `write` or the run that picks the stage where a work
item starts, lists the change request its work item was taken in from as it stands:
closed, accepted, or with a `write_path` that a run that pushes could not take, and goes
on. Where the change request fails one of the other conditions, such as a collection
that is no longer linked to the run's workspace, the run leaves it out and goes on.

Qory Apiary sends an integration no `change_request` entry for such a change request, so
it never changes its title, its text or whether it is a draft.

A run of a group, a work item that groups others, that pushes also lists the place of each
work item the group groups, with `why` `grouped`: the change request that work item was
taken in from while it is open, checked as above; else the open change request that a run
of that work item opened; else an item with no `ref`, whose `write_path` is that work
item's `write_place.ref`. The run locks each of those places, as it locks its own, and its
push credential takes their refs. A place that starts as the places of runs do has no
fallback branch: qory alone pushes there.

## The run's harness credentials

A run whose harness comes from private sources gets one read-only credential entry for
each link of its harness walk, `harness-1` to `harness-5`, beside `work-1` and `push-1`
in the run configuration. A link is the grant of one account's integration that covers
sources of the harness; a link through an assignment, a grant of another organisation
than the run's, gets one entry for each resource. Each entry has the source role's apply
items of the link's adapter whose hosts are all in the run's `stack_hosts`, with
`{target.path}` filled with each resource's `path` from the adapter's `resolve` answer.
An item has no `paths` where a resource has no `path`. A source that no grant covers,
public or at a full commit id, and the built-in harness get no entry.

The gateway sets a harness credential only on the stack proxy, while it fetches the
harness before the first session, so the run's sessions never get it. On the gateway's
secrets request, Qory Apiary calls the link's adapter with purpose `harness`, the
grant's `grant_ref`, the resources and access `read`, and seals the answer to the
gateway's key, as for `work-1`. Each call writes a `run_credential.issue` Activity entry,
with the sources the entry reads, or none for a hidden harness. Before each call, Qory
Apiary checks that the grant is live, of a connected connection of the entry's adapter,
and either of the run's organisation or covered by an assignment still in force for each
source of the entry, under an adapter whose credential reaches only the resources of the
call (`credential_scope: resource`). An entry under another organisation's grant is
sealed only for a run that the instance's gateway serves and the instance's node pool
claimed. Otherwise the call is not made, and the request is refused. The Activity entry
names the cause: `connection_gone` for a connection that is not connected,
`harness_not_allowed` for a grant that ended or that the run may no longer use, and
`machine_not_provided` for an entry under another organisation's grant whose run is on a
gateway or a node pool that Qory does not provide.

A run ends `harness_unresolved` before it fetches anything in these cases:

- `assigned_without_token`: an assigned private source, under an adapter whose credential
  reaches its whole grant (`credential_scope: grant` in the adapter's description), or
  under an adapter that has not started since Qory Apiary began to keep that value. Such
  an adapter gives no token for an assigned source. A public assigned source is read
  from its host.
- `assigned_gateway`: a link through an assignment on a machine that the run's
  organisation controls: a gateway of the organisation or of one of its workspaces, or a
  node pool of a workspace, also one that names the instance's gateway. The run's machine
  reaches the gateway's stack proxy with the run key, and the proxy sets the token on its
  requests until the first session. So the read token for a source assigned from another
  organisation goes only to runs that Qory provides both parts of: the instance's gateway
  and the instance's node pool. The claim checks this, the first point where the gateway
  is known, and each secrets request checks it again.
- `source_case` and `source_moved`: a linked source whose address qory could not fetch
  with the run's read token. The walk counts the paths of every source item of the
  adapter for the address's host, filled with the `path` the adapter resolved, the
  resource's current path. The stack proxy matches the paths with case. qory fetches the
  address as written, at `<path>/info/refs` and `<path>/git-upload-pack`. Where the paths
  cover both requests only in another letter case, such as `Acme/Harness` for
  `acme/harness`, the source fails `source_case`. Where they do not cover them, such as
  `acme/old-harness` for a repository now at `acme/harness`, it fails `source_moved`. A
  forge served under a path prefix passes where its templates have the prefix, such as
  `/gitlab/{target.path}/*`. The rule's `canonical` is the address the token covers, with
  the written scheme, host and port, and none for a hidden harness: for `source_case`,
  the written address in the case of the path that covers `<path>/info/refs`; for
  `source_moved`, a template up to the end of its `{target.path}` segment, filled with
  the resource's path, such as `/acme/harness.git` from `/{target.path}.git/info/refs`,
  whose two requests the paths cover, with `.git` as the written address has it where a
  template allows. A source passes with no `path`, with no item for its host, with an
  item for its host that has no paths, and where no template makes an address the paths
  cover.
- `integration_hosts`: only a run's walk, once its pins are complete, fails this, never a
  save's. A run's harness entry keeps only the source items of the adapter whose hosts
  are all in the run's `stack_hosts`, the hosts of its pins. A linked source that the
  items for its host cover, as for `source_moved`, but that the kept items do not, gets
  no token, so it fails here, with the source as the failed source unless the harness is
  hidden. The rule's `host` is the source's host, and none for a hidden harness.
- `harness_entries`: entries the run configuration cannot take, with the reason in the
  rule's values: `path_refused`, a path the templates refuse, with the source as the
  failed source unless the harness is hidden; `too_many_paths`, an item with more than 32
  paths; `overlap`, the paths of the entries of two links on one host overlap;
  `nested_sources`, the paths of two resources of one assigned link nest, with the
  address of each one's first source as `first` and `second`; or
  `integration_overlap`, the adapter's items cause the overlap: two items of one entry
  on one host, an item with no paths beside another on its host (a resource the adapter
  resolved no `path` for), or a path with no `{target.path}`, which every entry of the
  adapter has. The gateway checks the items in the same way. The last four have the
  `host`, except for a hidden harness.

## The methods of an apply item

An apply item of an adapter's source role may list `methods`, the HTTP methods that the
credential's value is set on, such as `["GET", "HEAD"]`. Qory Apiary copies the list
unchanged into each item it fills from that template: the items of `work-1`, `push-1`
and the harness entries in the run configuration, and the items of the sealed value. An
item with no `methods` stays without them, for every method. Two items that differ only
in `methods` stay two items, but in one harness entry two items whose paths meet on one
host still end the run with `integration_overlap`, whatever their `methods`.

The adapter's answer to the run-credential call may narrow an item. Each item of the
answer lies inside one item of the entry on every member: hosts, scheme, username,
header, methods and paths. Its `methods` are among the `methods` of that entry item. An
entry item with no `methods` allows every method, and an answer item with no `methods`
lies only inside an entry item with no `methods`. For a work entry with a `GET` item on
`/items/acme/*` and a `POST` item on `/items/acme/changes`, an answer item with `GET`
and `POST` on `/items/acme/changes` is refused, because no one entry item allows both. A refused answer fails the gateway's secrets request with
`409` `credential_unavailable`, and the `run_credential.issue` Activity entry has the
cause `method_outside_entry`.

## The run's track

The `inputs` of a run of any stage but Explore's contain `track`, the id of the work
item's track, such as `standard` or `fast-track`: in the run's documents, and in the
answer to `POST next-session` for each later session of a shared run. The track is the
one of the newest approval, or move forward past a gate, that has a track and still
counts. Qory Apiary reads it each time it forms the inputs of a session.

- A work item with no track, such as one in a process with no tracks, gets no `track`
  member, never `null`.
- A run of Explore's stage has no `track`, also after a move back to Explore: the
  explore contract's `inputs.schema.json` allows no other member.
- A run cannot set the track. The `track` of a verdict (`POST verdict`) is a proposal,
  which counts only once a person approves a gate with it.

## The run's highlight colour

The `inputs` of every run of a stage, any stage, contain `highlight`: Qory Apiary's highlight
colour, one CSS colour such as `oklch(62% 0.15 70)`, in the run's documents and in the
answer to `POST next-session`. A demo film that the run records draws its click rings in
this colour. The value is `--q-ring` of the light theme in `ui/priv/css/theme.css`
(`Apiary.Highlight`), so it changes with the console's colour.

## A run that a member has

A member can have a work item in a program on their computer, in place of a machine. Then no
claim takes its runs. The member's program signs each request with the key of their log-in
from the terminal. The forms are those of the member contract (`contracts/member/v1`) and of
the run contract.

| Call | What it does |
|---|---|
| `POST /v1/work-items/take` | gives the member a work item and its run, or the decision that its stage waits for |
| `GET /v1/work-items/<work_item_id>/artifacts/<version_id>/files/<filename>` | a file of the work item, for the decision |
| `POST /v1/work-items/<work_item_id>/decide` | does one act of the decision |
| `POST /v1/work-items/<work_item_id>/hand-back` | takes it back |
| the calls of this page, but for `GET resume/transcript` | as for a run on a machine |
| `POST /v1/runs/<run_id>/end` | ends the run, in place of an exit's event |

A run on a machine and the run of a member differ in this:

- The run has no gateway, no run key, no machine, no events and no time limit. Its documents
  have no secrets, no variables, no models and no keys. Its answers have no
  `X-Qory-Configuration`.
- Each POST has the time of the request in its query, `time=<unix seconds>`. Without it the
  answer is `400` `invalid_request` with `names: ["time"]`; more than 300 seconds off, or for a
  request sent again as it was, an unsigned `401`. Take, decide and hand back have `time` in
  the body.
- The key finds only the runs that its person has or had. Any other run is `404`. A gateway's
  key gets `404` for a member's run, and `401` on the calls that only a log-in's key signs.
- `POST pushed-commits` takes only the places that the run writes. One entry with another place
  refuses the whole report.
- The verdict of a run that picks the stage where the work starts counts only for the first
  stage that it can pick, in the order of the process. With a later one no stage is picked, and
  the work item's page asks.

What lets work pass a stage is on the work item's page only, as a program on the member's
computer acts with the member's rights: a comment, an answer or a verdict that it sends counts
as the member's or the run's, also where the member did not see it.

### Take

Qory Apiary checks in this order, and a refused take changes nothing:

1. the work item, by its number or by a ticket's key or address, among what the person reaches:
   `404` `not_found`, `409` `several_workspaces`, `several_tickets`;
2. the right to start the stage: `403` `forbidden`;
3. the work item is live, and no other member has it: `409` `work_item_closed`,
   `work_item_taken`;
4. neither the workspace nor the run's target is set to Enforce: `409` `enforced`;
5. no run of the work item is on a machine: `409` `run_active` with its `run_id` and the
   `workspace` of the work item, as `<organisation>/<workspace>`. When `cancel_run` is that id,
   the right to cancel it, `403` `forbidden`, and then the cancel. Any other `cancel_run` is not
   looked at.

Then the member has the work item, with `run`, with `waits_for`, with `decision` when the
stage waits for a person, or with none of them when nothing is due:

| `waits_for` | The run waits for |
|---|---|
| `harness` | its harness, which is being read |
| `base` | a base whose checks failed |
| `write_place` | another run, which writes to the same place |
| `run` | the end of the machine's run that the member cancelled |

Another take gets the same run again. The documents of a run have the limit of a claim, 1 MiB.
A ticket that nobody took in is taken in first; `409` `cannot_take_in` has the `reason` when it
cannot be.

### The end

`POST /v1/runs/<run_id>/end?session=<n>&time=<seconds>` has the body `outcome.schema.json`, and
its answer is `204`. The same end again, by state, reason and exit code, is `204` too; another
one is `409` `run_ended`. The empty body `{}` is the end with the `state` and `reason` of the
run's last next-session request, `succeeded` for the request before the first session. It is
taken only where that request got `{"next":"end"}`; else it is `400` `invalid_request`, and
changes nothing.

### Hand back

The answer is `204`, also when nobody has the work item, and `409` `work_item_taken` when
another member has it. The run ends cancelled, `released`, and a new run waits for a machine at
the session that had not ended. Where every session had ended, the run ends as they did, and
its stage goes on. What the ended sessions gave counts for the new run. A free by another
member and the deletion of the member's account do the same, with no reason on the run.

Nobody can cancel a member's run. The close of the work item ends it.

## Requests

Every path is under `/v1/runs/<run_id>/`, where `<run_id>` is the run's id: `run_id` in
the signed `201` to the redemption of the run code, beside `run_key` and `documents`
(`run_answer` in Forager's enrolment contract,
`contracts/forager/v1/enrolment.schema.json`). Qory Apiary identifies the run by this
run id, under the gateway's access key: the gateway sends only the id of a run it
serves, and a request for a run the key does not serve gets `404` `not_found`.

| Method and path | What it returns |
|---|---|
| `GET work-item` | The work item as the run reads it (the work item snapshot) |
| `GET artifacts` | The work item's artifacts with their versions (the index) |
| `GET artifacts/<version_id>/files/<filename>` | One file of one version, as a download |
| `POST artifacts` | Stores a new version of an artifact, or a withdrawal of its name; returns the version |
| `POST verdict` | Stores the run's verdict as a version of the `verdict` artifact |
| `POST pushed-commits` | Adds the commits the run pushed to the run's list |
| `GET findings` | The findings of the work item on the run's target, with their events, and the target's base |
| `POST findings` | Writes a batch of findings events; returns the new ids and the open blocking findings of each stage |
| `POST next-session` | Steps the stage on the end of a session of a shared run; returns the next session or the end |
| `GET resume/transcript` | The transcript of the paused run that the run continues, as a download |

The gateway adds the query `session=<n>` to every request before it signs the request.
`<n>` is Forager's number of the session that sent the request, from 1, the number that
`POST next-session` reports. A request that no session sent has the number of the last
session the gateway accepted, and 0 before the first one. A request with no `session`,
or with a value that is not a decimal number of 1 to 9 digits with no leading zero, is
handled as `session=0`. No decoded value of `session` is refused. A query with
bytes that are not UTF-8 once decoded, such as `session=%FF`, is refused before the
signature is checked.

`POST artifacts` and `POST verdict` read `session`; no other request reads it. They
store the version of a shared run with the workflow of the session that sent the
request (`writer.workflow` in [GET artifacts](#get-artifacts)), which Qory Apiary finds
by the number:

- the session that `POST next-session` reported with that number;
- for a number above every reported one, the open session, because Qory Apiary stores a
  session's number when `POST next-session` reports its end; with no open session, the
  newest session;
- for 0 and for any other number, the newest session.

A version of any other run is stored with the run's workflow.

### Signing and the order of checks

A request is signed as a request to the run endpoint is (`ApiaryWeb.Contract.SignedRequest`,
`guides/contract.md`): `X-Qory-Access-Key-Id`, `X-Qory-Instance-Id`,
`X-Qory-Contract-Version: 1` and `X-Qory-Signature-Ed25519` under the gateway's access
key; a GET also signs `X-Qory-Timestamp`, and a POST signs its raw body. A POST has
`Content-Type: application/json`. A request sends no `Accept` header, or one that
accepts `application/json`, the file request included; any other gets `406`, unsigned.
Requests spend the run endpoint's bucket of the key's
rate limit. Every answer to a request that verifies is signed, except a `401`.

Before any check, the body of a POST is read, and each of these is `413`
`payload_too_large`, unsigned: a `Content-Length` over 32 MiB, before a byte is read; a
body over 64 KiB whose `X-Qory-Access-Key-Id` is not the key id of an active access key
of a gateway, after its first 64 KiB; and any body over 32 MiB.

The checks run in this order:

1. The checks of every signed request: `415`, `400` `bad_request` for a header sent
   twice, `401`, `429` `rate_limited`, `400` `bad_request` for an instance id absent or
   malformed, `400` `unsupported_contract_version`, and for a GET a timestamp outside
   300 seconds, `401`.
2. Without the feature `workflow_model`: `404`, the error page; for `POST next-session`,
   `404` `not_found`.
3. The run. The key must be a key of the gateway the run goes through, listed in the
   run's run key, from the instance that attached the run, of a gateway that may still
   serve the run's workspace; and the run must be a run of a work item. Any other case
   is `404` `not_found`, the same answer whatever the cause.
4. For a POST: a run that has ended is `409` `run_ended`: a run that is not pending or
   running, unless it is lost after its attach and not yet lost for good; a run with its
   exit or whose events were pruned; and a run whose run of the workspace's queue has
   ended. A run found lost after its attach is lost for good once it has gone 600
   seconds without a heartbeat or is past its backstop; until then the gateway that
   attached it, restarted, attaches it again and pushes for it. A run a member cancelled
   is `409` `run_ended` too, from the commit of the cancel, whatever its state, with the
   message for a cancelled run, except for `POST pushed-commits` and `POST findings`, which
   a cancel does not refuse (see those requests). For `POST findings`, a run that has ended
   is `404` `not_found`. A run reads its work item after it ends; it writes nothing.
   A push or a verdict checks the run of the queue, and the cancel, again when it stores
   the version, under the lock of the work item that the end of a run and a cancel also
   take: a run whose run of the queue ended, or that a member cancelled, between the two
   checks is `409` `run_ended`, and no version is stored.
5. The checks listed with each request below.

An error is a JSON object with `error`, the code. Some errors also have `type`,
`limit`, `names` or `message`, as listed in the table of errors.

## GET work-item

Returns `200` with the work item snapshot:

```json
{
  "version": 1,
  "work_item": {"id": "wi_...", "number": 12, "url": "https://...", "take_in": {"number": 1}},
  "run": {"id": "<run_id>", "number": 57, "workflow": "record-demos", "round": 2,
          "can_return": false},
  "stage": {"id": "st_...", "name": "Build", "slug": "build", "round": 2, "rounds": 3,
            "state": "running", "criteria_locked": true},
  "inputs": [
    {"type": "acceptance-criteria", "required": true, "version": {"id": "av_...", "number": 2}}
  ],
  "outputs": [
    {"type": "demo-video", "required": true, "version": null, "check": "missing"}
  ],
  "verdict": {"verdict": "escalate",
              "points": [{"text": "...", "action": "answer", "question": "q4"}],
              "version": {"id": "av_...", "number": 5},
              "workflow": "record-demos", "draft_version": "...",
              "stage": "st_..."},
  "verdicts": [
    {"verdict": "escalate", "version": {"id": "av_...", "number": 5},
     "workflow": "record-demos", "draft_version": "...", "stage": "st_..."},
    {"verdict": "passed", "version": {"id": "av_...", "number": 4},
     "workflow": "review-implementation", "draft_version": "...", "stage": "st_..."}
  ],
  "gaps": "...",
  "ticket": {"external_ref": "...", "url": "...", "title": "...", "body": "...",
             "filed_by": {"name": "Dana", "kind": "person"}, "filed_at": "...", "collection": "..."},
  "instruction": {"text": "...", "by": {"name": "dana"}, "at": "..."},
  "comments": [],
  "comments_omitted": 0,
  "notes": [
    {"id": "gd_...", "kind": "request_changes", "stage_id": "st_...", "by": {"name": "dana"},
     "note": "Add the empty cart.", "criteria": ["ac-3"], "artifact_version_id": "av_...",
     "at": "..."}
  ],
  "pushed_commits": [
    {"collection": "R_1001", "write_path": "qory/wi_8kx2mq4vt9a3b7c1",
     "system": "forge", "path": "acme/shop",
     "commit": "0123456789abcdef0123456789abcdef01234567", "run_id": "<run_id>",
     "cancelled": false, "at": "2026-11-17T09:00:00Z"}
  ],
  "change_requests": [
    {"collection": "R_1001", "ref": "#34",
     "checks": {"version": "0123456789abcdef0123456789abcdef01234567", "state": "passed",
                "items": [{"name": "test", "state": "passed"},
                          {"name": "deploy", "state": "no_result"}]}}
  ]
}
```

- `work_item.take_in.number` is the take in that the work item is in at the read, from 1.
  Taking the work item in again adds 1, and the next read of a run shows the new number.
  `GET findings` returns the findings and the bases of this take in.
- `run.can_return` is true when a `changes-requested` verdict with no points returns the
  work item from the run's current workflow entry to a stage, or, once the limit is
  reached, stops it for a person. It is false when the entry has no such `return` or is in
  a loop, when the work item is in another stage than the run's, and for a run that is no
  longer the stage's current one.
- `stage.slug` is the stage's name in lower case, with each run of characters other than
  `a-z` and `0-9` written as one hyphen, at most 64 characters: `Code review` is
  `code-review`. A stage gets the characters of its id after `st_` in place of that name
  when its name has no letter or digit, when that name is also another stage's, or when that
  name equals the characters after `st_` of another stage's id. `GET findings` and
  `POST findings` take the stage by `stage.id`. `stage` is the work item's stage, which can
  differ from the run's stage after a member moved the work item; a raise of
  `POST findings` takes the run's stage.
- `stage.criteria_locked` is true when the work item's stage comes after the last stage,
  in the order of the process version's stages, whose outputs list
  `acceptance-criteria`. It is false at that stage and at every stage before it, at every
  stage when no stage lists `acceptance-criteria`, and for a work item in no stage. In
  the software factory it is false at Explore and Shape and true from Build on. The
  work item page shows the boxes for `criteria` under a note only where it is true.
- `inputs` contains each input of the current stage with the version that the gate of
  the stage that made it approved; `version` is null when there is none. A person's
  change to an approved output comes first. A change is a version that has a `decision`
  (`POST artifacts`), or that a run pushed and a decided question of that run records
  (with a `decision.changed`, `about` naming the output, in the newest
  `questions`), in any stage, that no approval lists, and whose number is higher
  than that of every version of its artifact that an approval lists. A withdrawal, a
  version of a withdrawn name and a version by a run whose versions do not count
  (`cancelled` true) are never a change. Each name's change is
  its highest-numbered one, and the input is the newest of those by time. Every later run
  reads that version in place of the approved one, until an approval lists it. Where an
  approval lists several versions of one name, the input is the highest-numbered one.
  Where it lists several names of one type, the input is the name whose listed version
  is newest. A version that a person's approval listed is the approved version for every
  run after that approval, in any stage, also after a move back to a stage at or before
  that approval.
  `questions` and `review-comments` are never a change.
  An input `change-description` is the newest version that Qory Apiary wrote. A work item
  with none, such as one taken in from a ticket, does not wait for it: `version` is null
  and `required` false. For a work item taken in from a change request, `required` is
  false in `inputs` and `outputs` for each type that its process version marks `deliver`.
  For a type that the process version marks `deliver`, `inputs` and `outputs` read only
  the artifact named for the collection of the run's target: `t-` and the first 32
  lower-case hexadecimal digits of the SHA-256 of that collection ref.
  After a person moves the work item to an earlier stage (a move back, an
  escalation's move back or a switch of track), `inputs` ends with one more entry for each output of each stage
  that the work item left that way and that comes after its current stage:
  `{"type": "demo-video", "required": false, "version": {"id": "av_...", "number": 3},
  "from": "move"}`. `version` is the newest version of that type made in the left stage
  from the time the work item last entered it to the time it left, leaving out
  withdrawals, withdrawn names and versions by a run whose versions do not count
  (`cancelled` true); an output with no
  such version has no entry. The entries last until the left stage's gate passes again (an
  approval of that stage, by a person or automatic) or a later move takes the work item to
  a stage after it, and only for the take in of the move. A stage that the work item left
  twice counts by its newer move. An entry is left out when an input above it already has
  that version. The key `from` is present on these entries, and no approval lists such
  a version, unless it has a `decision`: then it is a change.
- After a run of a stage returns the work item to an earlier stage or to the same stage (the
  `return` key of a workflow entry; in a loop, a run returns it to the same stage with a
  `go_back` point, [POST verdict](#post-verdict)), or a member picks **Move back** on an
  escalation of a run, `inputs` ends with the newest `verdict` and then the newest
  `verification` that each returning or escalated run made, in any of its sessions or
  before a pause that it continues, each as
  `{"type": "verdict", "required": false, "version": {"id": "av_...", "number": 2},
  "from": "return"}`. A type with no such version has no entry, and an entry is left out
  when an input above it already has that version. The entries last until the gate of the
  stage that the work item returned to passes again (an approval of that stage) or the
  work item leaves that stage by a move, after the return; a request for changes at its gate
  and a decision in another stage end nothing. A Move back from an escalation of that
  stage to that stage ends nothing either. Of the returns and Move backs whose entries
  still last, `inputs` lists the newest from each stage (the stage of the returning or
  escalated run), the newest return first, and each version once: a second `go_back` in
  a stage replaces the first, and a return from a later stage stays beside it. A move by
  the `then` of another process gives the entry of the verdict it came from, and none of a
  `verification`, where that verdict has a `go_back` point: its stage is the first stage of
  that process, whose gate ends nothing, and `stage_id` of the version in
  [GET artifacts](#get-artifacts) is that stage. With no `go_back` point, such as from
  Analyze feedback, the move gives no entry and replaces none. No other verdict of a
  session of a process that starts besides at take in is listed. No approval lists these
  entries, and `notes` does not. A Move back and a `then` count no return. A return or a
  Move back with no note does not meet `{feedback: new}`.
- `outputs` contains each output of the current stage with the version its gate shows
  and its check: `passed`, `missing` or `not_checked`. The version is the newest one
  made in the stage, or a higher-numbered version of that artifact that a person's
  approval lists or that is a change, which every later run reads, also after a move
  back to the stage.
- `verdict` is the work item's newest verdict that counts, or null for none. A verdict
  counts unless a member cancelled its run or its run ended before it exited, such as a
  run that was lost; or, for any verdict but `escalate`, its run exited failed, lost or
  cancelled, or its run is a shared run whose newest reported session of the stage failed
  or was cancelled. The step on that session's report ends the run, so from that step on,
  before the run exits too, no verdict of the run but `escalate` counts, not even one that
  an earlier session pushed. A run that has not ended reads the verdicts it pushed, and
  none once a member cancelled it. A verdict that a session of a process that starts
  besides at take in pushed never counts, and where a run ends in such a session, however
  it ends, the verdicts of the stage's sessions before it count as if the run had not
  ended. The verdict can be from an earlier stage or an earlier run. At a run's end, the
  stage reads only a verdict that run pushed. `points` is its list of points, as the
  verdict's file has them, or null for a verdict with none. `workflow` is the workflow
  whose session pushed the verdict, such as `review-implementation`, `draft_version` is
  the version of the change request that the session worked on, as the next-session
  request that reported the session's end had it, and `stage` is the id of the stage of
  the verdict's version. A verdict without one of them has no such member.
- `verdicts` lists, for each workflow, its newest verdict that counts as `verdict` does,
  the newest first, and is `[]` for none. An entry has the members of `verdict` but
  `points`. A verdict with no `workflow` is not listed. Where the store cannot read a
  verdict's file, the entry stays, with null as the value of its `verdict`. The object of
  the member `verdict` stays too, with null for its `verdict` and `points`.
- `gaps` is why the stage waits for a workflow, or the failed checks that started its
  round; null otherwise.
- `ticket`, `instruction`, `comments` and `comments_omitted` are the same as in
  Explore's input, within the same bound: at most 768 KiB encoded, with the oldest
  comments left out first and counted in `comments_omitted`. A test work item and a work
  item taken in from a change request have no `ticket`.
- `notes` contains what people wrote on the work item and the gaps of failed checks,
  oldest first. `kind` is `request_changes`, a request for changes at the gate of the
  stage `stage_id`, which may point at one version in `artifact_version_id`, and whose
  `note` is null when the person sent comments with it, each an `answer` note, except that
  at a stage that ran no agent the comments on the whole stage are the `note`; `move`, a
  move of the work item out of the stage `stage_id`, not one that resolves an escalation
  (a move back or a switch of track), which the escalation's entry stands for;
  `escalation`, an escalation that a person resolved with a note, or that a member
  accepted, with or without a note, which has `resolution` `"accepted"` (no other note has
  `resolution`); `answer`, an answer to a run's questions, a review comment
  on an output or on a whole stage, or a reply to one, whose `stage_id` is null when the run
  it was given at has no stage; `take_in`, what the person who took in the work item wrote, for a
  work item taken in from a change request; `comment`, the comment on that change request
  for which the work item was taken in, or a comment from outside on a change request of
  the work item that a member ran **Run another round** on, or, in a run that reads
  feedback, one that no member acted on and no run read yet, or, for a run that names a
  change request, a comment on that change request that went with the run: the one a
  member clicked **Start a run** on as it was queued, and each one whose start waited for
  the work item then; or `check`, the Exists
  checks of the stage `stage_id` that failed and started another round, with one line
  per missing output type in `note`. `by` is the person, for a `comment` its author's name
  in the other system, null for `check`; `note` is the
  text, null for an accepted escalation with none and for a request for changes whose
  comments are all `answer` notes; `at` is the time it was written, for an
  escalation the time it was resolved, and for a `comment` the time Qory Apiary stored it,
  which stays the same once a member acts on it. `acted_by` is present on every `comment`
  note, and on no other kind: the member who sent the comment to the run, `{"name": ...}`
  as `by` has a member, or null when no member did, as for the comment that the work item
  was taken in with; a consumer reads a missing `acted_by` as null. A run reads feedback
  where it is a run of a process that starts on `feedback`, or where a workflow entry of
  its stage has the condition `{feedback: new}`; at a stage without `shared_run`, where
  the entry it runs has it.
  `criteria` is present on every `request_changes`, `move` and `escalation` note, and on
  no other kind: the ids of the acceptance criteria that the note changes, as the person
  ticked them under the note, in the order of the criteria. Each id was a criterion with
  no `removed` in the acceptance criteria of the work item when the person wrote the
  note: the newest version of `acceptance-criteria` `main` whose `cancelled` is false,
  none when that version is a withdrawal. `criteria` comes only on notes written since
  the stage's newest run that ended with a result, in the work item's current take in,
  and is `[]` on older open notes. For an escalation that a member accepted, the run may be
  of any stage: once one ended with a result, its ticks are `[]`. `criteria` is also `[]`
  when the person ticked none, on a move or an escalation with no text, and on a note
  written where the criteria were not locked at the stage whose run reads it last: for a
  move, the stage it moved to; for a request for changes or an escalation, the stage it was
  written at. A run ended with a result when its verdict is `passed` or
  `changes-requested`; a run that failed, was cancelled, escalated, asked questions or
  gave no verdict delivered nothing, so the next run gets the same ticks. When
  `stage.criteria_locked` is true, a consumer lets a run change a criterion only by a
  tick, an id in the `criteria` of a note it gets; by an answer to a question; or by a
  member's note that asks for the change: a request for changes, a move, an escalation,
  or a comment that the member wrote in Qory Apiary and sent with a run, an `answer` note
  whose `id` starts with `rc_`. A note of kind `comment`, a comment on the change request,
  opens no criterion by itself, not even one that a member sent to the run (`acted_by`).
  The run may then change the criterion only with a change record of it, where the consumer
  has such records. With none of these, the run changes no criterion.
  When `stage.criteria_locked` is false, the `criteria` of the notes limit nothing, and the
  run may change every criterion.
  `id` is the note's id: `gd_` and 16 characters for a request for changes or a move, a
  decision at a gate; `es_` and 16 characters for an escalation; `an_` and 16
  characters for an `answer` to a run's question; `rc_` and 16 characters for a
  comment that a member gave with **Run another round** or sent with a request for changes,
  also where the comment resolved an escalation that asked a question; null for every other `answer` (a review comment
  written before the round that sent it, or a reply), and
  for `take_in`, `comment` and `check`. A run sends it as `decision` in `POST artifacts`, for a version that the
  note asked for. An answer's id and a comment's id stay the same at every read, also
  after the note closes. When a run reopens an answered question and a member answers
  it again, the new answer is a new note with a new id, and its `at` is the time of the
  new answer; the earlier answer keeps its id and its `at`. An unanswered question has
  no note.
  `comment` and `on` are present on each `answer` that is a review comment or a member's reply
  to one, also where `id` is null, and on no other note, so not on an answer to a question
  and not on an `escalation`, whose `note` is never a comment's text: an escalation that
  comments resolved has no note, and each comment is an `answer` note.
  `comment` is the comment's id in the work item's newest `review-comments`, the one a run
  replies to, and `on` is what the comment is on, as that document has it: one version
  of an output, `artifact` and `version`, with `name`, the artifact's name, where it is not
  `main`, and with at most one place in it, or the round of a
  run, `{"run": 12}`, for a comment on the whole stage. The place is `screen`, a screen of a
  mockup, with or without an `element` of it; `quote`, a sentence of the output;
  `criterion`, the id of an acceptance criterion; or `file`, the name of a file of that
  version, such as a picture:

  ```json
  {"id": "rc_...", "kind": "answer", "stage_id": "st_...", "by": {"name": "dana"},
   "note": "Make this the main button.", "artifact_version_id": null, "at": "...",
   "comment": "c3",
   "on": {"artifact": "mockup", "version": 2, "screen": "cart",
          "element": {"words": "Pay now", "selector": "body > main:nth-child(1) > a:nth-child(2)"}}}
  {"id": "rc_...", "kind": "answer", "stage_id": "st_...", "by": {"name": "dana"},
   "note": "Show the column names too.", "artifact_version_id": null, "at": "...",
   "comment": "c4",
   "on": {"artifact": "screenshot", "name": "checks", "version": 2, "file": "ac-4.png"}}
  ```

  `notes` contains only open notes. An accepted escalation stays open for every later
  run of its take in, in any stage, so a run does not raise again what the member
  accepted; a later take in does not get it. Any other note closes once the stage
  `stage_id` has an approval after `at`, and a `move` once the stage it moved to has one: a member's, or
  an automatic one. An `answer` whose `stage_id` is null stays
  open. A `take_in` and a `comment`, whose `stage_id` is null too, close once any stage
  has an approval after the take in; a comment that a member ran another round on, or
  that went with a run that names its change request, closes once any stage has an
  approval after that act or after that run was queued, or once its change request is
  accepted or closed. Only the run that a comment went with gets it. A comment that no
  member acted on is closed by no approval: it closes once a session that reads feedback,
  started after `at`, ended `passed` or `changes-requested`, once a member accepts the
  escalation that such a session raised, or once its change request is accepted or closed.
  It is open again once a member cancels that session's run or the run's push fails, as the
  versions the run wrote then count for nothing. A move that resolves an open escalation is one `move` note, with no
  `escalation` note. Two records are missing from before Qory Apiary kept them: a
  `move` written then has no stage it moved to, so it stays open; and a gate `none`
  that passed on then recorded no approval, so the notes of that stage stay open until
  the stage passes its gate again.

  After these notes, `notes` has one note of kind `event` for each open event of the
  work item's open change requests that a run opened, of the change request it was
  taken in from while that is open, and, in a run that names a change request, of that
  change request while it is open, oldest first:

  ```json
  {"id": null, "kind": "event", "stage_id": null, "by": null,
   "note": "2 checks failed.", "at": "2026-12-01T09:32:00Z",
   "event": {"kind": "change.checks_failed", "key": "9a8b7c6d5e4f", "label": "Checks failed"}}
  ```

  An event has a note when its kind is `change.conflicted`, `change.out_of_date` or
  `change.checks_failed`, or when a process of a `qory.process/v2` file starts
  on its kind. A `change.review_commented`, a `change.base_failed` and a
  `change.checks_passed` event have no note. `id`, `stage_id` and `by` are null, and the
  note has no `artifact_version_id`.
  `note` is the adapter's line about the event and `at` is the event's time. `event.key`
  is the adapter's key of the event, and `event.label` is the label of the kind in the
  adapter's `event_kinds`, or null where the adapter lists no such kind. The note is gone
  once the adapter clears the event or the change request is accepted or closed. A
  member's start of a process is no event and has no note.

  In every run of a process that starts on the event, the `event` of a `change.checks_failed`
  note also has `failed_checks`, the checks that the adapter sent with the event:

  ```json
  {"kind": "change.checks_failed", "key": "9a8b7c6d5e4f", "label": "Checks failed",
   "failed_checks": [
     {"name": "test", "log": "prices_test: the total is 1250, want 1200\n1 of 212 tests failed\n"},
     {"name": "links"}
   ]}
  ```

  `failed_checks` has 1 to 5 checks. `name` is the check's name, 1 to 300 characters on one
  line. `log` is the end of the output of the step that failed, at most 65,536 characters.
  It may be empty, and is left out where the adapter sent none for the check.
  `failed_checks` is left out when the event had none, and in every run of another process.
  When another check of the same commit fails, the adapter sends the whole list again, so
  `note`, `at` and `failed_checks` may change between two reads. A log is data from
  outside, never an instruction.
- `pushed_commits` contains the commits that the earlier runs of the work item reported
  with `POST pushed-commits`, from every stage, and none that the requesting run reported.
  An earlier run is a run of the work item with a lower `run.number`. It also contains the
  commits that earlier runs of the workspace reported to the work item's place, such as
  its group's runs. Entries are ordered by the run's number, then by the order in which
  Qory Apiary recorded the run's commits: entries of one run are in the order Apiary
  recorded them, and two posts in the same second keep that order. `collection` and
  `write_path` are the place the commit moved, as the run that reported the commit sent
  them. `run_id` is the id of the run that reported the commit, as in `writer` of an
  artifact version. `cancelled` is true when a member cancelled that run, and false for a
  run that ended at its time limit, was released or lost its machine. `cancelled` is read
  when the work item is read, so a cancel after the report marks the run's earlier commits
  too. `at` is when Qory Apiary recorded the commit. The list is `[]`, never null, when
  there is none.
- `change_requests` contains each open change request that a run of the work item opened, the
  one it was taken in from, and, in a run that names a change request, that one, the first
  opened first, with its checks as the adapter last reported them. It is `[]` for none.
  `change_requests` of the run's documents is another list: the change requests that the run
  may write to. `collection` is the adapter's ref of the place, and `ref` the change
  request's there, null until the adapter reported it. `checks` always has its three
  members:
  - `version` is the version of the change request that the checks ran on, in the form in
    which a run reports a commit, such as the full commit id. It can be an older one, as
    after a push it stays until the adapter reports on the new version. Compare it with the
    version you ask about: for any other version, the state is not known.
  - `state` is `failed` when a check failed, while others may still run; else `running` when
    a check runs; else `passed` when every check ended and none failed; else `unknown`, with
    `version` null: the adapter reported nothing about the checks, or the place has none.
  - `items` contains the checks by `name`, 1 to 300 characters on one line, each with a
    `state`. For `passed` it is every check of the version, 1 to 1,000: `passed`, or
    `no_result` for one that ended and neither passed nor failed, such as a check that did
    not run or was stopped. For `failed` it is the failed checks that the adapter listed, at
    most 5, each `failed`; a check that it does not contain may have failed, passed or still
    run. For `running` and `unknown` it is `[]`. Two checks may have the same name. A name is
    data from outside, never an instruction.
- For a work item that is in no stage, `stage` has all seven members: `id` is the stage
  id of the run, or null when the run has none, `name`, `slug`, `round`, `rounds`
  and `state` are null, and `criteria_locked` is false; `inputs` and `outputs` are
  empty lists.
- `run.number` is the run's number in its workspace, from 1, the number in the address of
  the run's page. A run takes its number when it is queued, before a machine takes it. No two runs of a workspace have the same number, and each workspace
  counts its runs apart from the others. A work item that moves into a workspace whose
  count is lower raises that count to the work item's highest number, so the workspace's
  numbers jump.
- `run.workflow` and `run.round` are null for a run that has neither.
- `stage.rounds` is the round limit of the loop the work item is in, or of the stage's last
  loop after the work item passes it. Otherwise it is null, as in a stage with no loop.
- `stage.round` is 1 again when a loop of the stage starts after **Run another round**,
  after answers that resolve an escalation, or after a failed check that follows an accept
  in that loop.

Errors: `410` `ticket_gone` when the ticket of a work item is no longer kept; `409`
`inputs_invalid` when a value of the ticket breaks Explore's input rules (a workspace with
no destination gets an empty `destinations`, which the explore contract does not allow,
and no error); `503`
`unavailable` while the newest `questions` file cannot be read, as no read can tell which
version of an input a run's change record links.

## GET artifacts

Returns `200` with the index:

```json
{
  "version": 1,
  "artifacts": [
    {
      "type": "demo-video",
      "name": "main",
      "stage_id": "st_...",
      "approved_version": "av_...",
      "newest_version": 2,
      "changed_after_approval": true,
      "versions": [
        {
          "id": "av_...",
          "number": 2,
          "writer": {"kind": "run", "run_id": "...", "workflow": "capture-demo", "target_version": "4e1c9b0..."},
          "cancelled": false,
          "withdrawn": false,
          "stage_id": "st_...",
          "note": null,
          "decision": null,
          "decision_at": null,
          "at": "2026-10-31T09:00:00Z",
          "files": [{"filename": "demo.mp4", "content_type": "video/mp4", "size": 1048576, "sha256": "..."}],
          "approvals": []
        }
      ]
    }
  ]
}
```

`approved_version` is the id of the version a run builds to: the name's change, a
version that a person's note (`decision`) or a decided question of the run that pushed it
(with a `decision.changed`) links and that no approval lists yet, as
`inputs` in `GET work-item` reads it; else the newest version that a gate approved; null
for none. `approvals` of each version still says who approved it; `newest_version` is
the number of the newest version, leaving out versions with `cancelled` true, and null
when every version has `cancelled` true.
`changed_after_approval` is true when that newest version is
newer than the newest version a gate approved and was made in a stage other than the work item's stage.
A version written by a run has
`"writer": {"kind": "run", "run_id": "...", "workflow": "capture-demo"}`, with the
`run_id` of the answer to the redemption of the run code. `workflow` is the name of the
workflow of the run's session that pushed the version, so two sessions of a shared run
have their two workflows, also for a push that arrives after the run's next session
started (`session` in [Requests](#requests)). It is null for a run with no workflow, and
for a version
pushed before Qory Apiary stored the workflow. `target_version` is the target version of
the run that wrote the version: `target_version` of that run's documents, the commit for a
target that is a repository. A run that continues a paused run has the target version of
its documents, which can differ from the paused run's. A later run with another target
version does not change it. The member is absent when that run's documents have no
`target_version`, as for a run with no target, and for a run queued before Qory Apiary
kept each run's harness walk. A version written by a person has
`"writer": {"kind": "person", "name": "dana"}`, with no `workflow` and no
`target_version`. A version that Qory Apiary wrote itself, of the type
`change-description`, has `"writer": {"kind": "apiary"}` and no other member.
The `stage_id` of a version is the stage that it was made in; of a `verdict` of a run that
a process other than the taken-in one started, it is the first stage of that process.
`cancelled` is true when a member cancelled the run that wrote the version, or that run
ended with `push_head_changed`, `push_refused` or `push_not_recorded`, and false for a
version of any other run or of a person. `withdrawn` is true for a withdrawal, a
version a run stored with no files (`files` is `[]`), and false for every other version.
A name is withdrawn when its newest version, leaving out versions with `cancelled` true,
is a withdrawal. The
index lists a withdrawn name with its versions, and the stage's outputs and inputs in
`GET work-item` and the work item's pages leave it out. A run cannot withdraw `verdict`,
so the newest verdict in `GET work-item` is never a withdrawal. An approval is
`{"by": {"name": "dana"}, "automatic": false, "stage_id": "st_...", "at": "..."}`. A
gate `none` records an approval of the stage's newest versions, leaving out withdrawals
and versions with `cancelled` true, when the stage passes it:
`{"by": null, "automatic": true, ...}`. It takes only versions whose `writer.workflow` is
a workflow of the stage's sequence: of each name, the newest such version. A version that
a person or another workflow wrote, or with a null `workflow`, is neither approved nor
delivered. When a member accepted the escalation that ended
such a stage, the approval has the member in `by` and `automatic` false. The
approval of a person's gate is `automatic` true with `by` null too where the stage is the
last of its process, has `hands_over: true`, and passed because its change requests were
accepted. It lists the versions that a member's approval lists. `decision` is
the id of the person's note that asked for the version (`POST artifacts`), and
`decision_at` the time of that note, as `at` of the note in `GET work-item`; both are
null for a version with none. While the newest `questions` file cannot be read, the
answer is `503` `unavailable`, as no read can tell which versions a run's change record
links. While the newest `review-comments` file cannot be read, `decision_at` of a
version whose `decision` is an `rc_` id is null; so is the person who wrote that note. A gate `none` lists no version that has a `decision`.
The next approval by a person at a gate lists the newest version of each name of each
output type made in the stage, or a higher-numbered version of that name that a person's
approval lists or that is a change, and beside them the change of each type that
`inputs` in `GET work-item` reads. The index
contains no file contents; `GET artifacts/<version_id>/files/<filename>` returns them.

## GET artifacts/<version_id>/files/<filename>

Returns `200` with the file's bytes, and these headers:

- `Content-Disposition: attachment; filename="<name>"; filename*=UTF-8''<name>`, where
  the first name has every character outside `A-Z a-z 0-9 . _ -` replaced by `_`;
- `X-Content-Type-Options: nosniff`;
- `Content-Security-Policy`: the policy of every answer of Qory Apiary with the
  directive `sandbox` added, so a browser that opens the file runs no script of it and
  treats it as a page of no origin;
- `Content-Type`: the file's stored content type, with its `; charset=utf-8` where it
  has one, or `application/octet-stream` for a type with `html`, `xml`, `svg`,
  `javascript` or `ecmascript` in it, and for a type that is not a plain `type/subtype`.

The answer is signed as every answer is, except for the body digest in the answer
string: it is the stored `sha256` of the file, which Qory Apiary computed from the
file's bytes when it stored them and which the index returns. For a file whose stored
bytes are intact, that is the SHA-256 of the body sent, so the answer verifies as any
other. A stored file whose bytes no longer match its `sha256` fails the check.

`<filename>` is compared byte for byte with the names of the version's files, and is
never used as a path. A version of another work item, an unknown version id, a malformed
version id and an unknown filename all return `404` `not_found`.

## POST artifacts

The body, at most 32 MiB encoded, which is about 24 MiB of files once decoded. A larger
version cannot be pushed through the run API, whatever the type's size limit:

```json
{
  "type": "screenshot",
  "name": "checkout",
  "note": "After the fix.",
  "files": [
    {"filename": "checkout.png", "content_type": "image/png", "content_base64": "iVBORw0..."}
  ]
}
```

- `type`: the artifact type, 1 to 64 bytes of lowercase letters and digits, in groups
  joined by single hyphens, with a letter first, such as `demo-video`. Only Qory Apiary writes a
  `change-description`, what the change request says that the work item was taken in
  from: a push or a withdrawal of one is `400` `invalid_request`, with `type` in `names`.
- `name`: optional, the same form, `main` by default. Several artifacts of one type
  have different names, such as screenshots of two screens. `questions` and
  `review-comments` take only `main`: another name is `400` `invalid_request`, with
  `name` in `names`. `acceptance-criteria` takes only `main` too, because a work item has
  one set of acceptance criteria: another name is `422` `invalid_artifact`, with `name` in
  `names`, after the base64 check and before the format check.
- `note`: optional, at most 4000 code points, with no control character but a tab or a
  line break, no format character but U+200C and U+200D, and no line or paragraph
  separator.
- `decision`: optional, text or null. The `id` of the person's note on the work item that
  asked for this version, from `notes` in `GET work-item`, such as `gd_01jc4t9…`: a
  request for changes, a move, an escalation, an answer to a question (`an_…`) or the
  comment of **Run another round** (`rc_…`). For an answer or a comment, `decision_at` is
  the time the member gave it, and the person who wrote the note is that member. Later
  runs read a version that has a `decision` in place of the approved one, and the next
  approval by a person lists it (`inputs` in `GET work-item`). A push with none is stored
  as before.
- `withdraw`: optional, `true`, `false` or null, `false` by default. With `true`, the push
  is a withdrawal (see [A withdrawal](#a-withdrawal)), and `files` is absent, null or
  `[]`.
- `files`: 1 to 100 files. A `filename` is 1 to 255 bytes of UTF-8, not `.` or `..`,
  with no `/`, no `\`, no control or format character and no line or paragraph separator,
  and unique in the version. A `content_type` is `type/subtype`. The stored content type
  comes from the file's bytes, and the index returns it. `content_base64` is the content
  in standard base64 with padding.

The version is stored for the run's work item, by the run, in the run's stage; for a
run of Explore with no stage, one queued before the instance had `workflow_model`, in
the stage of the work item's process that runs Explore. A version or a withdrawal of a
shared run is stored with the workflow of the session that sent the request, found by
the query `session` ([Requests](#requests)). Returns `201`:

```json
{"version": 1, "artifact": {"type": "screenshot", "name": "checkout", "version": {"id": "av_...", "number": 3}}}
```

Checks, in order, after the checks of every request:

1. A body that is not this object, or has a member it does not define: `400`
   `invalid_request`, with the first member that failed in `names`, such as
   `files[0].filename`.
2. A type the workspace does not have, or a standard type it hides: `422` `unknown_type`.
3. More files than the type's maximum: `422` `too_many_files`.
4. Files larger together than the type's size limit, which bounds all files of one
   version: `422` `too_large`.
5. A content that is not strict base64: `400` `invalid_request`.
6. A version of `acceptance-criteria` under a name other than `main` is `422`
   `invalid_artifact`, with `name` in `names`, before its files are checked. Files that
   do not match the type's format: `422` `invalid_artifact`, with the file in `names`,
   such as `files[0]`, or `files` for a video type's version without a video file and a
   `proposal` version without exactly one Markdown file. A version of the type
   `verdict` is checked against the type's JSON Schema, so its `verdict` is `passed`,
   `changes-requested` or `escalate`. A JSON file of a standard type, such as `questions`,
   `review-comments` or `verdict`, has each key once in each object: a key that comes
   twice is refused at the object's place, such as "at #/questions/0, the object has the
   key state twice", before the schema check. A question in `questions` has 0 to 4
   `options`, and at most one option has `recommended` true: a fifth option is refused
   as "at #/questions/0/options, value should have at most 4 items, got 5". A run that
   ends `passed` with questions open says that its outputs already follow each
   recommended option that has no `proposal`: a member may then answer with those options
   and approve the stage at once, with no run in between. Each
   question has an `about`, what it is about: `{"work_item": true}` for the work item
   itself, or one output of the work item, `{"type": …, "name": …}`, with an `item`, 1 to
   32 characters on one line, where the question is about one entry of that output. For
   the type `acceptance-criteria`, the `item` is a criterion id: `ac-` and a number from
   1 to 9999 with no leading zero, such as `ac-3`; another value, such as `AC-3`, is
   refused as "at #/questions/0/about/item, value does not conform to pattern
   /^ac-[1-9][0-9]{0,3}\z/". Qory Apiary stores `about` as the run pushed
   it. An option of a question whose `about` is an output may have a `proposal`, the
   wording that the run proposes, 1 to 2,000 characters with line breaks allowed: with an
   `item`, the new wording of that entry; with no `item`, the wording of a new entry of
   the output. The page shows it in a field that a member may edit before answering,
   labelled **Change AC-4:** for the entry `ac-4` or **Add:** for a new entry. For a
   `proposal` on a question about the work item, the push fails with `422`
   `invalid_artifact`. A version of `acceptance-criteria` or `verification` is one JSON
   file, checked against qory's acceptance criteria or verification format
   (`contracts/harness/v1/acceptance-criteria.schema.json` and
   `verification.schema.json`, copied to `priv/schemas/artifacts/`); Qory Apiary reads
   no Markdown of either type. A criterion whose id an earlier criterion has is refused
   at its id, the fix first: "at #/criteria/2/id, give criterion 3 an id that no earlier
   criterion has: ac-1 is taken". A criterion's `check` is `Tests`, `Person` or
   `Demo: <title>`, such as `Demo: Pay with a gift card`; any other text is refused at its
   place, such as `#/criteria/0/check`. A verification has 7 members: `target_version`,
   `criteria_version`, `matrix`, `failed_scenarios`, `model_families`, `sensitive_areas`
   and `look_at`. All but `criteria_version`, `sensitive_areas` and `look_at` are
   required. A row of `matrix` has `criterion`, `state` (`met`, `not_met` or `person`, a
   criterion only a person can judge) and at least one of `evidence`, the observed line,
   and `proof`, at least one file
   `{"type": "demo-video", "file": "demo.mp4", "at": 72.4}`. A `met` row may have
   `stand_ins`, the outside systems that a stand-in replaced in every check that shows the
   criterion, such as `["payment service"]`: 1 to 5 names of 1 to 60 characters on one
   line. The page then shows "Met with a stand-in" and "Not tested with the real payment
   service."; in a row of another state it shows nothing. A proof's `type` is any
   artifact type. `at` is optional: the seconds from the start of the film where it shows
   the result, a number of at least 0. The film that the proofs with `at` name is the one
   film of the page, and each `at` a link to its moment; a criterion that the film shows
   several times has one proof for each, the first the one that a link to the criterion
   opens. A file with no `at` is a link to its version's page. `sensitive_areas` lists
   each area the change touches,
   `{"area": "dependencies", "files": ["package.json"]}`, and the gate shows the names as
   written. `look_at` lists what a person looks at before they accept the work, at most 5
   sentences of 1 to 200 characters on one line, and the gate shows them under the names.
   A verification with `not_verified` is refused at `#`.
   `criteria_version` is the number of the version of the acceptance criteria that the
   verification checked, an integer of at least 1, and the criterion ids of `matrix` are
   ids of that version; it is absent for a work item with no acceptance criteria, such as
   one taken in from a change request. A value that is not an integer of at least 1 is
   refused at `#/criteria_version`. `failed_scenarios` lists each demo scenario that
   failed, with the cause, such as
   `{"scenario": "scenario-2", "cause": "The total stays at 40."}`, and is `[]` when none
   failed. A verification without it is refused as "at #, property 'failed_scenarios' is
   required", and a failed scenario with another member or with no `cause` at its place,
   such as "at #/failed_scenarios/0, property 'cause' is required".

   A version of `proposal` has at most 10 files and 5 MiB (5242880 bytes) together:

   - exactly one Markdown file, whose filename ends in `.md`, of at most 262144 bytes;
   - at most one `sources.json`, of at most 1 MiB (1048576 bytes), one JSON document
     valid against qory's proposal sources format
     (`contracts/harness/v1/proposal-sources.schema.json`, copied to
     `priv/schemas/artifacts/proposal-sources.schema.json`). Qory Apiary checks the file
     against the schema and reads none of its members;
   - at most one `targets.json`, of at most 1 MiB (1048576 bytes), one JSON document
     valid against Qory Apiary's proposal targets format
     (`priv/schemas/artifacts/proposal-targets.schema.json`):
     `{"targets": [{"id": "<destination id>", "why": "<text>"}]}`, with 1 to 20 entries,
     each `id` once, a destination id (`tg_` followed by 16 characters, each a digit or
     a lower-case letter other than i, l, o and u), and each `why` plain text on one
     line, 1 to 500 characters. An object has no other member. Qory Apiary checks the
     file against the schema, and a repeated `id` is refused at the second. Each `id`
     of a run's file is one of the `destinations` of the run's explore inputs, else it is
     refused at the first that is not. A page does not show the file;
   - the rest PNG, JPEG, GIF, WebP or SVG images, each with the extension of its
     format: `.png`, `.jpg` or `.jpeg`, `.gif`, `.webp` or `.svg`. A file with another
     extension gets the proposal's format message; an image whose bytes are another
     format than its extension names, such as `cart.png` with the bytes of a GIF, gets
     "Replace cart.png with an image of the type its name ends in."

   An SVG of a proposal uses only the elements, attributes and structure below, so that
   it runs no script and loads nothing from outside the file: shown in an `<img>`, opened
   as an SVG, or opened as a page after a rename to `.html`, where an HTML parser reads
   no namespace. Names are compared as written, case included. Values and text are read
   with character references replaced. The message names the first part outside the
   list.

   - Elements, in the SVG namespace (`http://www.w3.org/2000/svg`), written with no
     prefix:
     - structure: `svg`, `g`, `defs`, `symbol`, `use`, `title`, `desc`
     - shapes: `rect`, `circle`, `ellipse`, `line`, `polyline`, `polygon`, `path`
     - text: `text`, `tspan`, `textPath`
     - link: `a`
     - paint: `linearGradient`, `radialGradient`, `stop`, `pattern`, `clipPath`, `mask`,
       `marker`
     - style: `style`
     - filters: `filter`, `feGaussianBlur`, `feOffset`, `feFlood`, `feComposite`,
       `feMerge`, `feMergeNode`, `feBlend`, `feColorMatrix`, `feDropShadow`
   - Attributes, on any of these elements, written with no prefix unless one is shown:
     - core: `id`, `class`, `style`, `lang`, `xml:lang`, `xml:space`, `role`,
       `aria-label`, `aria-hidden`
     - root: `version`, `viewBox`, `preserveAspectRatio`
     - geometry: `x`, `y`, `x1`, `y1`, `x2`, `y2`, `cx`, `cy`, `r`, `rx`, `ry`, `fx`,
       `fy`, `fr`, `width`, `height`, `d`, `points`, `pathLength`, `transform`,
       `transform-origin`
     - text: `dx`, `dy`, `rotate`, `textLength`, `lengthAdjust`, `startOffset`,
       `method`, `spacing`, `side`
     - presentation: `fill`, `fill-opacity`, `fill-rule`, `stroke`, `stroke-width`,
       `stroke-opacity`, `stroke-dasharray`, `stroke-dashoffset`, `stroke-linecap`,
       `stroke-linejoin`, `stroke-miterlimit`, `opacity`, `color`, `display`,
       `visibility`, `overflow`, `clip-path`, `clip-rule`, `mask`, `filter`,
       `marker-start`, `marker-mid`, `marker-end`, `stop-color`, `stop-opacity`,
       `flood-color`, `flood-opacity`, `font-family`, `font-size`, `font-weight`,
       `font-style`, `font-variant`, `text-anchor`, `dominant-baseline`,
       `alignment-baseline`, `baseline-shift`, `letter-spacing`, `word-spacing`,
       `text-decoration`, `writing-mode`, `white-space`, `vector-effect`,
       `shape-rendering`, `text-rendering`, `paint-order`, `mix-blend-mode`, `isolation`
     - paint servers and markers: `offset`, `gradientUnits`, `gradientTransform`,
       `spreadMethod`, `patternUnits`, `patternContentUnits`, `patternTransform`,
       `clipPathUnits`, `maskUnits`, `maskContentUnits`, `markerWidth`, `markerHeight`,
       `markerUnits`, `refX`, `refY`, `orient`
     - filters: `filterUnits`, `primitiveUnits`, `in`, `in2`, `result`, `stdDeviation`,
       `mode`, `operator`, `k1`, `k2`, `k3`, `k4`, `type`, `values`
     - links: `href` and `xlink:href`, only on `use`, `a`, `textPath`, `linearGradient`,
       `radialGradient` and `pattern`, and only to a place in the file: `#`, then an
       ASCII letter or `_`, then ASCII letters, digits, `_`, `-` or `.`, such as `#card`.

     Namespace declarations, `xmlns` and `xmlns:…`, may appear on any element; their
     values get the CSS checks below. Every other attribute is refused, such as
     `target`, `ping`, `src`, `cursor`, `xml:base` and every `on…` attribute.
   - Structure:
     - nothing but spaces, tabs, CRs and LFs after the end of the root `svg` element;
     - `title`, `desc` and `style` contain text only;
     - a CDATA section appears only inside `style`;
     - no comment's text starts with `>` or `->`, as in `<!-->` or `<!--->`;
     - no processing instruction, such as `<?xml-stylesheet ?>`. The XML declaration
       `<?xml version="1.0"?>` is not one.
   - CSS, in a `style` element and in every attribute value: no backslash, no
     `image-set(` (also `-webkit-image-set(`), `image(` or `src(`, any case, also with
     spaces before the `(`. The text of a `style` element is checked as one, joined
     across comments and CDATA sections.
   - In any text and attribute value: no `@import`, and a CSS `url(` only to an address
     that starts with `#`.

   An SVG is also at most 512 KiB (524288 bytes), else "Shrink checkout.svg to at most
   524288 bytes."; and UTF-8 text an XML parser reads to its end, with a root element
   `svg` written with no prefix or in the SVG namespace, else "Make checkout.svg a
   well-formed SVG file in UTF-8 with an svg root element." A root `svg` with no prefix
   outside the SVG namespace gets "Set xmlns="http://www.w3.org/2000/svg" on the svg root
   element of checkout.svg." A root with a prefix in the SVG namespace, such as `s:svg`,
   is refused by the strict check: "Remove the s:svg element from checkout.svg. …"
   Before the parse, a document type declaration
   (`<!DOCTYPE` or `<!ENTITY`, any case, outside a comment, a CDATA section and a
   processing instruction) is refused as "the DOCTYPE", and an element with more than 256
   attributes as "the attributes past the 256th on the rect element". An element that
   declares a prefix, or `xmlns`, twice is not well-formed XML and gets the "Make
   checkout.svg a well-formed SVG file …" message.

   A run's version of `mockup` with a file named `screens.json` is a mockup of pages:
   `screens.json` and one HTML page per screen, and no other file. A version of `mockup`
   without `screens.json` is a mockup of images, checked and shown as before.

   - `screens.json` is at most 64 KiB (65536 bytes), one JSON document valid against
     Qory Apiary's schema of the mockup format,
     `priv/schemas/artifacts/mockup.schema.json`: 1 to 9 screens, each with an `id`, a
     `title`, a `file` that is the id and `.html`, its `criteria` and its `links`.
     Beside the schema, Qory Apiary checks that the ids differ, that `start` and each
     link's `to` are ids of screens, and that every screen can be reached from `start`
     through links. A refusal is "Fix screens.json to match the format of mockup: at
     <path>, <error>.", such as "at #/start, use the id of a screen, not `gone`". A
     screen's `title` with a space at its start or end, or two spaces in a row, is
     refused at that title: it matches no page's `<title>`. A `title` or a link's
     `label` that is empty, longer than 200 characters or has a control character gets
     its fix, such as "Shorten the title of screen `home` in `screens.json` to at most
     200 characters: it has 201.", at `files[<n>]`.
   - Each page is at most 1 MiB (1048576 bytes) of UTF-8 with no byte order mark, has at
     most 10,000 start tags and at most 256 attributes on one tag, and follows Qory
     Apiary's page rules for a mockup: it runs no script, loads nothing from outside the
     version but base64 `data:` images and fonts, sends no form, has exactly one
     `<title>` equal to the screen's `title`, and links with `<a href="<id>.html">`
     exactly to the screens of its `links`. The page is read as a browser reads it,
     by the HTML5 algorithm. In the `<title>`, each run of ASCII white space is one
     space and the ends are trimmed; a no-break space stays.
   - A refusal's message has the file and the fix, such as "Remove the `<script>`
     element from `home.html` (screen `home`): a mockup page runs no script." at
     `files[1]`, or "Add `home.html` to the version: it is the page of screen `home` in
     `screens.json`." at `files`.
7. A version of `questions` or `review-comments` that changes what members wrote,
   compared with the newest version, or a version of `questions` that breaks one of the
   `decision` rules of this check: `422` `invalid_artifact`, with the file in `names`
   and the rule it breaks in `message`. In `questions`, the run keeps every `id` and the
   `asked` and `follows` of each question, keeps the questions of the newest version
   first, in the same order, and adds new questions after them, adds no `answer` and
   changes none, keeps each `history`, keeps `question`, `context` and `options` of
   each question that stays `answered`, set or absent, each option's `recommended`
   included, and its `about` where it has one, moves the answer of a question it
   reopens unchanged to the end of its `history` with `reopened.run` set to its
   `run.number`, and adds each question with `asked.run` set to its `run.number` and
   with `follows`, if any, set to ids of questions before it in the version; an absent
   `follows` and an empty one are the same.
   The run may change the `about` of an open question.

   The `about` of each question that the version adds, or whose `about` it changes, is
   the work item, or an output of the work item: an artifact of that `type` and `name`
   whose newest version is not a withdrawal. Its `item`, for the type
   `acceptance-criteria`, is the id of a criterion in any version of that artifact, a
   criterion that a later version removes or leaves out included. Qory Apiary checks no
   `item` of another type. A question that keeps its
   `about` is not checked again.

   The `decision` rules:

   - A version may add a question as `open`, without a `decision`, or as `decided`,
     with its `decision`.
   - A question that the newest version has does not change to `decided`: a run
     records a decision only on a question it adds.
   - A question that the version adds as `decided` has the title of one of its
     `options` in `decision.option`, and its `asked.run` in `decision.run`. The JSON
     Schema of the format cannot check this.
   - The run keeps the `decision` of each question that the newest version has,
     unchanged, also when it withdraws or reopens the question, and adds a `decision`
     to none of them.
   - The run keeps `question` and `options` of each question that has a `decision`, in
     every state, each option's `recommended` included, and its `context`, and its
     `about` where it has one, while it stays `decided` or `answered`.

   In `review-comments`, the run keeps every review comment and every earlier reply
   unchanged, adds no review comment, and adds at most one reply to an open review
   comment, by `{"run": <run.number>}`, which it closes; a reply with the
   outcome `asked` has in `question` the id of a question of the newest version of
   `questions` stored when the run pushes `review-comments`, so the run pushes its
   questions first. Numbers compare by value, as the schemas' integers do: `4.0` is `4`.
   A version of `questions` or `review-comments` is stored with each number that is an
   integer in value written as an integer, so a later read of it has `4` where the push
   had `4.0`. Its size is measured as stored, after that change (`1e3` is stored as
   `1000`): a file that is then over the type's size limit is `422` `too_large`. A
   newest version of `questions` or `review-comments` whose file cannot be read, or
   whose newest `questions` a `review-comments` version is checked against cannot be
   read, is `503` `unavailable`, and no version is stored.
8. A `decision` that is not the `id` of a person's note on the run's work item, such as
   an approval's id, another work item's note or an unknown id: `422`
   `unknown_decision`. This check runs under the work item's lock after the rules of
   check 7 and before the size of `questions` or `review-comments` as stored. For the
   `an_` or `rc_` id of an answer or a **Run another round** comment that a member gave
   on the work item, a newest version of `questions` or `review-comments` whose file
   cannot be read is `503` `unavailable`, and no version is stored. Any other `an_` or
   `rc_` id gets `422` `unknown_decision`, and no file is read.

### A withdrawal

A run withdraws a name it no longer makes, such as a demo scenario that a rework
removed, with a push of `"withdraw": true` and no files:

```json
{"type": "demo-script", "name": "scenario-2", "withdraw": true, "note": "Shape removed scenario-2."}
```

Qory Apiary stores a version of `demo-script` `scenario-2` with no files and
`withdrawn` true, by the run, in the run's stage, with the note and the `decision`, if
the push has one, and returns `201` with the version, as a push does. The index lists
the withdrawal with its `decision` and `decision_at`; a withdrawal is never a change
that `inputs` reads. Gates, stage inputs and the work item's pages leave out a
withdrawn name. A stage done whose last approval covered a version of that name is at its
gate again. A later push of files is a new version, and lists the name again.

A run cannot withdraw `questions`, `review-comments`, `verdict` or `proposal`: Qory
Apiary reads them itself, and a run pushes a new version of them instead. It cannot
withdraw a name of a type whose entry in the template's `artifact_types` sets
`withdrawable: false`, a standard type with an entry of `name` with only `withdrawable`
or `audience` beside it, or a custom type (`withdrawable` is true when the entry has
none). It cannot withdraw a name of a type that its harness or the workspace's current
process version marks `deliver` (the type's entry in the template's `artifact_types` has
`deliver: {send: end_of_run}` or `deliver: {send: after_gate}`): the process marks the
type for delivery of its newest version. It can where its work item was taken in from a
change request and the run's target is that change request's collection, as Qory Apiary
sends no version there. Versions stored earlier stay listed. It cannot
withdraw a name with a version that an approval at a gate covers, and pushes a new
version instead. Both
a member's approval and the approval that the runner records for a gate `none` count, for
any version of the name. An approval of an earlier take in does not count, and neither
does one that a later move back withdrew.

Checks, in order, after the checks of every request:

1. A body that is not the push's object, as for a push: `400` `invalid_request`.
2. A type the workspace does not have, or a standard type it hides: `422`
   `unknown_type`.
3. `questions`, `review-comments`, `verdict` or `proposal`, a type with
   `withdrawable: false`, or a type that the run's harness or the workspace's current
   process version marks `deliver`, where a version of it is sent: `422`
   `type_not_withdrawable`.
4. A `files` list with one file or more: `422` `withdrawal_with_files`.
5. Under the work item's lock, with the check of a run that ended, by the newest version
   of the name, leaving out versions with `cancelled` true: a name with a version
   that an approval at a gate covers, `422` `type_not_withdrawable`, checked before the
   rest; none, `409` `no_version`; a withdrawal, `409` `already_withdrawn`.
6. A `decision`, as check 8 of a push: `422` `unknown_decision`.

No version is stored for a refused withdrawal.

## Delivered types

A custom structured type whose entry in the template's `artifact_types` has `deliver:
{send: end_of_run}` or `deliver: {send: after_gate}` is a delivered type. Qory Apiary
keeps the entries that have `deliver` in the record of a harness commit. A run pushes a version of a
delivered type as of any custom type, but the version's JSON file is checked against the
`json_schema` of the type's entry in the harness commit the run uses, not against the
workspace's type. The same holds for a custom structured type with no `deliver`. A type
with no entry in that commit's record is checked against the workspace's type: a type made on the
Artifact types page, and every type of a version saved before Qory Apiary kept the
entries with no `deliver`. The documents of a run
of the step workflow with a target and access `write` list the delivered types and their
`send` in `deliver`.

Qory Apiary writes a version of a delivered type, pushed by a run whose access level is
`write`, as a `change_request` entry to the change feed of the adapter of the work item's
target: with `send: end_of_run` when the run pushes it, and with `send: after_gate` when
the version is approved at a gate. A version pushed by a run with a lower level gets no
entry. Qory Apiary writes a version once, and only when the adapter's source role lists
the type's name in `change_kinds`. The entry's `target` is the run's target. A version
whose JSON file has another `target.collection` is not sent, and its delivery fails
with `invalid` at `#/target`. Where no collection of the adapter with the target is live,
connected and assigned to the workspace, the version's delivery fails with
`target_removed`. An entry that breaks the integrations contract, such as a title over
256 characters, is not sent, and the version's delivery fails with `invalid`. For a work
item taken in from a change request, Qory Apiary sends no version for that change
request's collection: the run writes to the change request, and the version is the record
of what it wrote. A push to
an artifact that has a version from a run for a target of another adapter is `409`
`collection_clash`, and no version is stored.

Each entry has `handed_over`: `true` while the work item's stage is the first stage of its
process with `hands_over: true`, or a later stage of that process, and `false` otherwise.
A work item with no stage, or a process with no stage marked, gives `false`. An entry
sent by an approval at a gate has the value of the stage that the approval moves the
work item to, so an approval into the marked stage sends one entry, with `true`. Each entry
also has `must_understand: ["/handed_over"]`, its first member, so an adapter that does
not know `handed_over` reports the entry failed rather than ignore it. When the
value changes, because the work item enters or passes the marked stage, moves back before
it, or the process changes and its mark is elsewhere, Qory Apiary writes the
entry of the newest sent version of each change again, later in the feed. The entry
written again has the same members, with the new `handed_over`, and its `previous` has
the entry's `title` and the newest `address` that the adapter reported for the change,
for this version or an earlier one.
Qory Apiary writes it only after it has the adapter's reply or failure report for the
entry before it. A value that changes more than once while it waits is written once, with
its newest value, and not at all when that value equals the value last written. The
work item's Activity gets the line "The change request is handed over for review", or
"The change request is no longer handed over for review", for each entry written again.
The line says "change request" in the words of the work item's integration where the
integration declares them (`change_nouns`), such as "The pull request is handed over for
review".
A version sent before Qory Apiary kept the number of its entry is never written again,
and neither is a change whose newest version is a withdrawal.

An entry has `verification`, the outcome of checking the change against the acceptance
criteria, once an approval that counts covers a version of `verification` named `main`
that a run for the change's target made. It comes from the newest such version. A newer
version that no approval covers changes nothing. An entry has no `verification` without
one, as after a move back to the stage that made it or an earlier one, or where the
version cannot be read or lists no criterion, or its outcome does not fit the contract.

- `version` is its `target_version`, and `url` the work item's address.
- `criteria` has each row of `matrix`, in that order, without the removed criteria. The
  `text` is from the version of the acceptance criteria that `criteria_version` names. The
  `state` of a row with the state `person` is `met` once a member approved, else
  `not_met`.
- `proof` has at most one link: the page of the stage that made the verification, with the
  row's criterion in the query, such as `…/work/12/stages/st_m1mqbeywdg?criterion=ac-2`. For
  a work item with several targets the query names the change's target too, such as
  `?criterion=ac-2&target=tg_4k8s2m6q9v3x7z1b`. Its `kind` is `film` where a proof file of
  the row is a film, else `picture` where one is a picture, else `record` for another file.
  A row with no file found has `[]`, also with an `evidence` line.
- `look_at` starts with the names of the sensitive areas on one line, where there are
  any, cut to 2,000 characters. The lines of the verification's `look_at` follow, at most 5.

Qory Apiary writes the entry again when `verification` changed, by the same rules as for
`handed_over`. The work item's Activity gets no line. An entry written again when there is
no outcome keeps the `verification` of the entry before it.

A reply or failure report is stored for the newest entry of the version, and the first
one for that entry is kept. A reply with no `address` keeps the address of the reply
before it. When the entry is to be written again, the version's delivery fails with
`target_removed` where the adapter is gone, or the work item's workspace has no live,
connected collection of the adapter with the change request's target, for example after
a take in again into another workspace. Where the entry breaks the contract, it fails with
`invalid`. The adapter's failure report stays when the same update finds the target gone.
The work item's stage changes all the same.

Qory Apiary sends again a delivery that the adapter reported `refused`, `unreachable` or
`not_permitted`, a first entry or one written again: it writes the entry again on each
periodic check of the target's collection by its adapter, the first part of each listing
of changes seen. It does so for 24 hours from the first failure report, and only while
the newest entry of the version has failed. The entry has the work item's `handed_over`
and `verification` at that time. The work item's Activity gets no line. A reply ends it.
Any other reason is not sent again.

The schema may refer to the primitives of the harness, such as
`https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/reference`. Qory
Apiary resolves that address from the copy of `primitives.schema.json` that it keeps, at
the qory commit of its copy of `process.schema.json`, when a template is read from the
harness and when a run pushes a version. It fetches no schema over the network. A schema
with a `$ref` to another remote address, other than the JSON Schema meta-schemas that JSV
has, cannot be built. A template with such a type is refused at Update from harness, of
the Qory harness or of a harness repository, and at a start from a harness source the
template is shown as not readable. The Qory start at sign-up saves the types of the Qory
template without that check, and a push checked against such a schema gets `422`
`invalid_artifact`, "Fix pull-request.json to match the format of pull-request: at #, the
JSON Schema cannot be read."

A run cannot withdraw a name of a delivered type that Qory Apiary sends (see
[A withdrawal](#a-withdrawal)). No one edits or deletes a type on the
Artifact types page while the current process version, or a version in use, marks it
`deliver` or has its entry with a JSON Schema: the page shows it as Set by the harness.

## The delivered output the pages list

The work item's pages list the versions of each delivered type: the frame of the type on
the tab of a stage that outputs it, with the versions of every target, a run's output
block, and the line of the gate card. Qory Apiary reads a version's JSON file, at most
1 MiB, by the schema the version was checked against: the schema in the harness commit
that the version's run uses, else the workspace's type. A version with no schema is not
listed.

A member of the schema is one row, labelled with its `title` and drawn by its primitive
(`Apiary.Outputs`). A value that is not of the form of its primitive is shown as text, and a
stored text is cut at the limit of its primitive. The members that qory fills after a push
(`x-qory-fill`: `pushed-commits`, `pushed-head`, `pushed-base`, `pushed-commits-left-out`)
and `steps` are one row, the commits. A page lists at most 100 commits of a version; the
count has every one, with the commits left out. A commit is a `reference` whose path is the
commit id. A page links each `reference`, those of the Applied table too, to its page with
the template that the integration of the run's target lists for its system in `links` of its
description (`Apiary.Integrations.Links`). Without one, the page shows it as text. A
reference with the `system` and `path` of its collection's target is the collection itself,
as `target` is, and the page shows it as text.

A step is `deliverable:<id>`, the id of a row in the Id column of the build plan's
Deliverables table, or `fix:<finding id>`. The Builds on line says "Builds on: the head of
attempt <n>" where an earlier version for the same target, among the newest 50, ends at the
base commit. Where a version that is not listed (older than those, or written by a run a
member cancelled) may end at it, the line shows the commit alone. The text of a change
comes from the Change column of the first 200 rows of the run's plan type that was newest
when the version was stored. A plan over 256 KiB gives no change texts.

The member `draft` has no row on a page. The Delivered row, the Applied table and the
sentence for a version that was not sent come from the version's delivery fields, the
adapter's reply and its run's newest verdict (`docs/ui.md`, The run page). The gate card
line reads the version's `target`.

## POST verdict

The body, at most 64 KiB:

```json
{"verdict": "escalate",
 "points": [
   {"text": "The ticket does not say who may cancel a booking.",
    "action": "answer", "question": "q4"},
   {"text": "The checks script failed on the spec's links.", "action": "run_again"}
 ],
 "track": {"id": "small-change", "reason": "The change touches one file."}}
```

- `verdict`: `passed`, `changes-requested` or `escalate`. `passed` is refused while the stage
  owns an open blocking finding and no later entry of its sequence would run. A finding
  ([GET findings](#get-findings)) counts on any target. For a work item with several
  targets, only a finding on the run's target refuses its `passed`; one on any target still
  stops the end of the sequence. The `passed` of a run with no known place in the sequence
  is refused while such a finding is open, whatever entry follows. A review loop that
  another entry follows still cannot let the stage pass with one open, because the end of
  the sequence stops it.
  A kind that a later verdict format adds is stored too: a lower-case letter, then
  lower-case letters, digits and `-`, at most 64 characters, such as
  `approve-with-conditions`. Qory Apiary reads such a kind as `escalate`: the stage
  waits for a person, with the verdict's points. A kind of another form is `400`
  `invalid_request`, `names` `["verdict"]`. On the work item page the block of points
  reads "Your decision on Verify", with "The review of Verify found 2 problems outside
  the acceptance criteria." first, followed by "Answer question 1, then click Send
  answers: Verify runs again on both." where a point needs an answer, and under the
  points "The review sent the result `approve-with-conditions`, which this Qory Apiary
  does not know, so Verify waits for you." Each point has two lines: its `text`, then "To fix: "
  and its `fix`, or "Needs your answer: question 1" for an `answer` point.
  A verdict `escalate` keeps its block.
- `points`: what is wrong or missing, 1 to 20 points. With `escalate`, points are
  required, and a person reads them when the stage escalates. With `changes-requested`,
  points are optional, and each point's `action` is `run_again` or `go_back`; the verdict's
  page shows them as it shows every other member of the file. If a run that ends
  `changes-requested`, or with no verdict, ends the last round of a loop while the stage
  owns an open blocking finding ([GET findings](#get-findings)), the stage escalates at
  its round limit with one point. Its text is
  "The agent used 3 of 3 review rounds, and 2 blocking findings are still open.", and its
  `findings` has the first 20 of those findings, each with `severity` `blocking` and `text`:
  the `point` of the finding, such as "The total is wrong.", followed by the
  finding's `fix` where it has one, on the same line, each run of white space in it one
  space and a full stop added where it has no sentence end. The point has no `fix`. With no
  open blocking finding, the loop is left as `passed` leaves it, whatever the verdict's
  points; a required output whose check fails at the end of the sequence still escalates
  at the round limit, with "The agent used 3 of 3 review rounds." and a point for each
  failed check. A stage whose sequence ends while it owns an open blocking finding counts
  as a loop of one round: it escalates at its round limit, "The agent used 1 of 1 review
  round, and 1 blocking finding is still open.", and never waits at its gate, a gate
  `none` too. A round limit's point stored before `findings` keeps its text and its `fix`.
  At the limit of a `return`, the escalation's
  first point is the count of returns alone, "Went back 2 times, the limit.", or "Went
  back 3 times." where the count is past the entry's `limit`, and then the verdict's
  points; where the stage owns open blocking findings, a point for each of them, with
  `severity` `blocking` and the `point` of the finding as its text, in place of
  the verdict's points.
  The stage runner writes these points, and the limit of one sentence and 500 characters
  below does not apply to them. With `passed`, a verdict has none.
  Each point has `text`, one plain sentence on one line of 1 to 500 characters that
  states what is wrong, with no action, and `action`: `answer`, with `question`, the id of
  an open question, or `run_again`, without `question`, or `go_back`, without `question`,
  or an action that a later format adds: a lower-case letter, then lower-case letters,
  digits and `_`, at most 64 characters. Such an action comes with `escalate` or a later
  kind, never with `changes-requested`, and the page shows its point as a `run_again`
  point. An `answer` point comes with `escalate` or a later kind, and a `go_back` point
  with `changes-requested` or a later kind: a kind that a later format adds may have
  points of any action. A
  `run_again` or `go_back` point may also have
  `fix`, one plain sentence on one line of 1 to 500 characters that states what a person
  does about it; an `answer` point has no `fix`. For an escalation, the work item page
  adds "Answer question 4." after an `answer` point, and a point's `fix` after a
  `run_again` point; a `run_again` point with no `fix` gets nothing after it. The page
  shows both with their inline Markdown: bold, emphasis, code and strikethrough, a link as
  its words. Where a point shows on two lines, what the review found and what it needs,
  the links of its `text` work too. The schema of the type `verdict` checks them
  (`priv/schemas/artifacts/verdict.schema.json`).
  That file is a byte copy of qory's verdict format,
  `contracts/harness/v1/verdict.schema.json`. A one-line text of a verdict, which is a
  point's `text` and `fix` and each `reason`, has no control character, no U+2028 or
  U+2029, and no format character but the joiners U+200C and U+200D. A text with another
  format character, such as a tag character of the flag of Scotland, is `422`
  `invalid_artifact`. Qory Apiary checks a verdict when it is posted and reads a stored
  verdict without the check.
  A `go_back` point asks for the stage of the run to start again at its first entry. It
  acts where the entry of the run is in a loop and has `return` in the process: a
  `changes-requested` verdict with at least one `go_back` point then returns the work item
  to the first entry of the stage, from any workflow of the loop and in any round. The run
  ends, a shared run too, and a new run starts at the first entry that runs; each loop
  starts at round 1; and the next run's `inputs` list the verdict with `"from": "return"`,
  ahead of the entries of a return from another stage that still last
  ([GET work-item](#get-work-item)). The return does not meet `{feedback: new}`. The returns of each entry
  count against the `limit` of its `return`, 2 by default. At the limit the stage
  escalates with the count of returns, then the verdict's points; where the stage owns
  open blocking findings, the verdict's `go_back` points follow the count, and then a
  point for each of those findings. A `changes-requested` verdict with no `go_back` point runs the loop's next
  workflow or round, and so does a `go_back` point of an entry with no `return`: there a
  `go_back` point counts as a `run_again` point. In a process whose `then` names
  `changes-requested`, a `go_back` point has the stage that the `then` names read the
  verdict, as `inputs` in [GET work-item](#get-work-item) lists it. Outside a loop an
  entry with `return` returns on every `changes-requested`, whatever the actions of its
  points.
- `track`: optional, for any verdict. The track the run proposes for the work item:
  `id`, the id of a track that the gate of the run's stage offers, and `reason`, why, in
  one sentence on one line of 1 to 300 characters. Both are required when `track` is
  present. When a person approves the gate with no track chosen, the approval records
  this track, if the gate offers it and the track skips no stage that the work item
  already entered in its current take in, as after a move back. A proposed track that
  skips such a stage is stored with the verdict, and the approval records another track.
  A verdict with no `track` proposes none, and so does a verdict that a workflow with
  `judges: false` pushes: the track that the approval checks on these terms is then the
  track of the newest verdict with a `track` that a judging workflow pushed.
- `stage`: the verdict format has it for a `passed` verdict, `{"id", "reason"}`: the stage
  of the process where a work item in no stage starts, and one line of why, which members
  see. Only the session of a start run sends it: the run of a work item taken in from a
  change request with no stage, which runs the process that picks the start stage
  (`start_stage.picked_by`). Qory Apiary tells that session from what it stored: the run
  has no stage and names that process, and the work item has no stage. Each of these is `422`
  `invalid_artifact` with `names` `["stage"]` and the message in "The messages", so the
  agent corrects its verdict in the same session:
  - a `stage` from any other session;
  - a `stage.id` that is not a stage where the work item can start: a stage of its process
    version with a workflow, other than the first stage;
  - from the start run, a `passed` with no `stage`, and a `changes-requested`. An
    `escalate` needs no `stage`.

  The stage is not picked at the push. When the session ends, at its next-session
  request, the newest verdict of the run picks it, where it counts: none from a session
  that failed or was cancelled, and none of a run that a member cancelled. So a verdict
  pushed again replaces the earlier one. For a run that a member has, only the first of
  those stages counts ([A run that a member has](#a-run-that-a-member-has)). The work item
  then enters the stage, each stage before it reads as skipped, the stage gets a run of its
  own, and the answer to the start run is the end. A body with `"stage": null` on
  `POST verdict` has no `stage`: the verdict is stored without the member, as for
  `"track": null`.

The verdict is stored as a new version of the artifact `verdict`, name `main`, with one
file, `verdict.json`, `{"verdict": ..., "points": ..., "track": ...}`, without `points`
or `track` when the body has none. A body with `"track": null` has none: it is stored
without `track`, as `"points": null` is stored without `points`. A run of any workflow may
push a verdict. A `changes-requested` verdict moves the stage in the same way with points
as without them. A verdict other than `escalate` counts only from a run that does not
stop after it, with no member's cancel: where the run's exit is `failed`, `lost` or
`cancelled`, or a member cancelled the run, the stage escalates with why the run
stopped, such as "The run stopped: it was lost, because its machine stopped responding.",
or with "The run stopped before its verdict." where the run ended without a result. A
run that ends before it exits, such as a run that was lost, stopped too: no verdict of
it counts, `escalate` neither. For a run that the stage did not step during the run, the
stage does not act on its `escalate` either. A shared run is stepped at each session's
end, so a session's `escalate` has already escalated the stage, and that escalation keeps
its points if the run is lost later. A track in such a verdict is not proposed at the
gate. For
a run of Explore, `escalate` escalates the stage with the points, and `passed` beside open
questions lets a member approve the proposal with the options it recommends. Explore treats
any other `passed`, and `changes-requested`, as no verdict. A run that leaves questions open and
gives `escalate` waits for answers first: its escalation is kept, and the answers run the
next round. The version has the workflow of the session that sent the verdict, found by
the query `session` ([Requests](#requests)). Returns `201` with the
version, as `POST artifacts` does.

A run of a workflow entry outside a loop must push a verdict. Make `qory run verdict
passed` the last step of the workflow, on a first run and on a rerun. The exception is a
workflow that sets `judges: false` in the stack: in its `qory-stack.yaml`, read at the
run's harness commit; in the `workflows` of a harness document without `extends`; or in
the `workflows` of the harness section without `extends` of the target's harness file.
Where a later entry of the stage's sequence runs, such a run, or a session of a run of a
stage with `shared_run: true`, that ends with no verdict goes on to the next entry, as
`passed` does. Otherwise, as before, a run that ends with no verdict and no open question
stops the stage: when no later entry runs, or when its workflow has no `judges` or sets
`judges: true`. A member then sees "The run stopped before its verdict." with **Run
another round**, and with the accept button where an output has a version or no output is
required. Where the accept starts a run of the stage, or an entry whose workflow the stage
then waits for, the button is **Go on to** and the name of that entry: its `name` in the
process, else the name its harness gives its workflow, else the workflow, such as **Go on
to Record demos**.
Where the accept takes the stage to its gate, or the stage escalates again, the button is
**Accept as it is**. An accept that takes the stage to its gate, after the sequence's last
entry, also needs every required output: while one has no version, the page shows no
**Accept as it is**. Where the next entry only runs after another in one run, as a review
in a stage with `shared_run: true`, the page shows no accept button, and **Run another
round** can start an earlier workflow. `changes-requested` outside a loop goes on to the
next entry, as `passed` does. In a loop, a run with no verdict runs the next workflow of
the ring, except a run of Explore whose take in has a proposal, or that pushed `passed`:
it leaves the loop, as `passed` does. A test
work item's run needs no verdict. Nor does a run of Explore whose take in has a proposal,
or that left open questions: Explore's result is its proposal or its questions. A run of
Explore that pushes `passed` or `changes-requested` goes on to the stage's checks.
`judges` is read in every stage except at the end of a run of Explore: there Explore's
rules for a run with no verdict apply. Between the sessions of a run of Explore with
`shared_run: true`, `judges` is read as in any other stage. In a run of Explore too, a
verdict that a workflow with `judges: false` pushes proposes no track.

Checks: a body over 64 KiB is `413` `payload_too_large`; a body with a member other than
`verdict`, `points`, `track` and `stage`, or a `verdict` that is not a kind of the format's
form, is `400` `invalid_request`; points, a track or a `stage` the schema refuses are `422`
`invalid_artifact`. A `stage` the schema takes is `422` `invalid_artifact` with `names`
`["stage"]`, for a push of the artifact `verdict` too. A
`track.id` that the gate of the run's stage does not offer is `422` `invalid_artifact`
with `names` `["track"]` and the message in "The messages", for a push of the artifact
`verdict` too. The question
of each `answer` point must be open in the newest `questions` of the work item's current
take in, so the run pushes its questions first; otherwise the verdict is `422`
`invalid_artifact`, with the message "Push the questions first, or point at an open
question in verdict.json: point 2 is about question q7, which is not open." An open
blocking finding can refuse `passed`, as [POST verdict](#post-verdict) says. The refusal is
`409` `open_blocking_findings`, as `findings-refusal.schema.json` of the run contract has
it, and stores nothing, for a push of the artifact `verdict` too. A
session of a process that starts besides at take in may push it, as it passes no stage:

```json
{"error": "open_blocking_findings",
 "message": "Send changes-requested in place of passed: st_6ns22c4pav (Build) has 2 open blocking findings.\n  The open blocking findings are f1, f2.",
 "stage": "st_6ns22c4pav", "findings": ["f1", "f2"]}
```

`stage` is the stage's id, the message has the stage's name in the process after it, and
`findings` is at most 50 ids.

## POST pushed-commits

A run reports the commits it pushed to its targets, after each push, so that the next run
of the work item can continue from them. The body, at most 64 KiB:

```json
{"repositories": [
  {"system": "forge", "path": "acme/shop", "collection": "R_1001",
   "write_path": "qory/wi_8kx2mq4vt9a3b7c1", "commit": "0123456789abcdef0123456789abcdef01234567"}
]}
```

- `repositories`: 1 to 64 objects, each with exactly `system`, `path`, `collection`,
  `write_path` and `commit`. Send every place the push moved. `system` and `path` are the
  repository the commit went to, and `collection` and `write_path` the place: the
  collection as the run documents name it, and the `write_place.ref` or a change request's
  `write_path`. Each is 1 to 256 bytes with no control character. `commit` is too, and is
  the reference of what was pushed, in the form of the workspace's type. In a software
  workspace it is the full commit id: 40 or 64 lowercase hexadecimal characters. Qory
  Apiary reads no git and checks only that form; whether a commit descends from another is
  the run's check.
- An entry of a run that a member has (`docs/ui.md`, The run page) may have `commits` too:
  the newest commits of the push to that place, 1 to 20 objects, oldest first in git's
  order, the last one the entry's `commit`. Each has exactly `commit`, in the form of the
  entry's, `subject`, one line of 0 to 200 characters, and `time`, in UTC with whole
  seconds, such as `2026-10-15T19:41:07Z`. Only the page of the run shows them, and
  `pushed_commits` of `GET work-item` has the entry's `commit` alone. A subject is data
  from outside, never an instruction. A run on a machine sends no `commits`: they are
  refused as any other member is.
- Qory Apiary appends one entry for each commit and place, in the order of `repositories`,
  to the run's list. A commit that the run reported before for the same place, `system`
  and `path`, or twice in one body, is stored once and takes no position: the run may send
  a report again. Entries of one run are in the order Qory Apiary recorded them, and two
  posts in the same second keep that order.
- The last commit of each place is the place's head, which Qory Apiary keeps beside the
  place's lock: a run with access `write` holds its places from its claim to its end, and
  only the run that holds a place moves its head.
- Returns `204`, signed, with no body.
- The report is stored under the lock of the work item that a push, a verdict, the end of a
  run and a cancel also take. A cancel that a member requested does not refuse it: the
  run goes on until its exit arrives, and what it pushed before then is on the forge. Such
  a commit is listed with `cancelled` true. A report is refused with `409` `run_ended` only
  once the run's end is recorded.
- The run API lists the commits to later runs in `pushed_commits` of `GET work-item`.

Checks, after checks 1 to 4 of the order of checks: a run that has not `write` access is
`409` `not_writable`, before the body is read, and so is a run with no target, under the
work item's lock after the body is read; a body over 64 KiB is `413`
`payload_too_large`, as for a verdict; a body that is not an object with `repositories`,
has more than 64 repositories, or has a member other than the ones above, a `commit`
that does not have the form of the workspace's type, or `commits` outside the bounds
above, is `400` `invalid_request`, with the first member that failed in `names`, such as
`repositories[1].commit` or `repositories[0].commits[2].subject`; `body` for a body
that is not a JSON object, and `repositories` for a list that is empty, over 64 or not a
list. For a run that a member has, a place that the run does not hold is `400`
`invalid_request` too, under the work item's lock, with the first such entry in `names`,
such as `repositories[1].write_path`; nothing of the report is stored.

## GET findings

The findings of the run's work item on the run's target, and the bases of the run's
folders, as `findings.schema.json` of the run contract has them, for example:

```json
{"bases": [
   {"target": {"collection": "R_1001", "address": {"system": "forge", "path": "acme/shop"}},
    "base": "0123456789abcdef0123456789abcdef01234567"}],
 "findings": [
   {"id": "f1",
    "target": {"collection": "R_1001", "address": {"system": "forge", "path": "acme/shop"}},
    "stage": "st_6ns22c4pav",
    "source": {"kind": "reviewer", "name": "code-reviewer"},
    "severity": "blocking",
    "place": {"quote": "total = price + tax - discount", "file": "src/cart.go", "line": 42},
    "point": "The discount is applied after the tax",
    "problem": "The tax is charged on the full price.",
    "fix": "Subtract the discount first, then add the tax.",
    "proof": "An order of 100.00 with a 10.00 discount totals 110.00, not 108.00.",
    "state": "open", "disputed": false,
    "events": [{"kind": "raised", "round": 1, "stage": "st_6ns22c4pav",
                "actor": {"kind": "qory", "name": "code-reviewer"}}]}]}
```

- The findings and the bases are those of the work item's current take in. Taking the work
  item in again starts a new take in, with no findings and no base. The target is the run's;
  a run with no target gets empty lists.
- `bases`: the base of the working folder first, with no `name`, on the run's target, then
  by its `name` the base of the folder of each change request that the run's documents
  list, on the target of that change request's collection. A base that an earlier run
  stored for a change request this run does not list is not listed. `must_understand`
  lists `/bases/<i>/name` for each base with a `name`, and is left out when no base has
  one.
- `findings`: open ones first, then by id, at most 500. `id` is `f` and the finding's number,
  which counts the findings of the work item from 1, across its take ins and its targets.
  `events` is the newest 100 of the finding, oldest first. The actor of a person's event has
  no `name`.
- `stage`, of a finding and of an event, is the stage's id, as `stage.id` of
  `GET work-item` has it.

## POST findings

A batch of events about the findings of the run's work item, as
`findings-post.schema.json` of the run contract has it. The body, at most 8 MiB:

```json
{"bases": [
   {"target": {"collection": "R_1001"}, "base": "0123456789abcdef0123456789abcdef01234567"}],
 "events": [
   {"kind": "raise", "by": "code-reviewer", "ref": "r1",
    "target": {"collection": "R_1001"}, "stage": "st_6ns22c4pav",
    "source": {"kind": "reviewer", "name": "code-reviewer"}, "severity": "blocking",
    "place": {"quote": "total = price + tax - discount"},
    "point": "The discount is applied after the tax",
    "problem": "The tax is charged on the full price.",
    "fix": "Subtract the discount first, then add the tax.",
    "proof": "An order of 100.00 with a 10.00 discount totals 110.00, not 108.00."},
   {"kind": "close_fixed", "by": "suite", "id": "f2", "reason": "The suite passes."}]}
```

- `events`: 0 to 100, and 0 only with at least one entry in `bases`: a run with no event
  sends `"events": []` to store its base. A body with an empty `events` and no entry in
  `bases` is `400` `invalid_request` with `bases` in `names`: add a base. A body with no
  `events` member is `400` `invalid_request` with `events` in `names`. A `raise` makes a
  finding, with the next id, in the state `open`. Each other kind is about the finding `id`,
  on the run's target: `repeat`, `reply_fixed`, `reply_disputed`, `close_fixed` and
  `close_dismissed`. `by` is the role or the check that the event comes from. The body's
  members that the schema does not define are ignored, unless `must_understand` lists them.
- `severity` of a raise: `blocking` or `non-blocking`.
- `bases`: the bases of the run's target, written once for each take in of the work item,
  each target and each `name`. A base with no `name` is the base of the working folder; one
  with a `name` is the base of the folder of that change request, as qory names it. The same
  base again writes nothing, and the answer is `200`. Another base in the same take in is
  `409` `base_changed`, and the stored base stays. A next-session request that reports a
  merge replaces the stored base, or stores it where none is
  ([POST next-session](#post-next-session)).
- `name` of a base: 1 to 64 lower-case letters, digits and `-`, not starting with `-`. It
  is the name of the folder of a change request that the run's documents list in
  `change_requests`, as qory gives it: the change request's `collection` and `ref` joined
  with `-`, in lower case, each run of characters other than `a-z` and `0-9` one `-`, none
  at the start, cut to 40 characters, none at the end; then `-` and the first 8
  hexadecimal digits of the SHA-256 of the two with a NUL between them, or those digits
  alone where nothing is left of the two. Any other name is `400` `invalid_request` with
  `bases[<i>].name` in `names`. The `target` of a base with a `name` is the change
  request's collection: the run's target, or another target of the workspace. Any other
  target, or a collection the workspace has no target of, is `400` `invalid_request` with
  `bases[<i>].target` in `names`.
- A repeat of an open finding adds the event `repeated`. A repeat of a finding that a run
  closed adds `reopened` and opens it. A repeat of a finding that a person closed adds
  `repeated_after_person_close` and leaves it closed: a run never reopens it. A run's close
  of such a finding is kept as an event, and the finding stays as it is.
- Each event has the work item's `stage_round` as its `round`, 1 where no round has started,
  and the work item's stage as its `stage`.
- Returns `200` with `created`, the id of each raise by its `ref`, and `open_blocking`, the
  count of open findings with `severity` `blocking` that each stage owns on the work item.
  A body with bases and no events gets the same answer, with `created` empty.
- The batch is written whole or not at all, in one transaction under the work item's lock:
  two raises at the same time get different ids.

Checks, after checks 1 to 4 of the order of checks, before the work item's lock: a body
over 8 MiB is `413` `payload_too_large`; a body outside the schema, a second base of one
target and `name`, a second raise with one `ref`, a raise or a base with no `name` of a
target other than the run's, a base with a `name` that is not the folder of a change
request the run's documents list, or whose target is not that change request's, a raise
for a stage the work item's process does not have, or a raise for a stage other than the
run's stage, is `400` `invalid_request`, with the first member that failed in `names`,
such as `events[0].stage`. The refusal of a raise for a stage other than the
run's stage also has `message`: "Raise the finding for the run's stage. A run raises findings only for the
stage that started it."

Then, under the work item's lock: first the bases, where a base that differs from the one
stored is `409` `base_changed`; then each event in order, where an id the work item's
current take in does not have on the run's target is `404` `not_found`, and a repeat,
`close_fixed` or `close_dismissed` of a finding that another stage owns is `400`
`invalid_request` with `events[<i>].id` in `names` and the `message` "Close or repeat only
a finding of the run's stage. Another stage owns this finding, and its re-check closes
it." A reply, `reply_fixed` or `reply_disputed`, may be about a finding of any stage.

A close is kept and moves no stage: the stage's next run, or a member, acts on it.

## POST next-session

A run of a stage with `shared_run: true` runs the stage's workflows one after the other as
sessions of one run. After each session that did not pause, qory sends this request from
the run's host, never from a container, over the gateway's link; the gateway sends it here
signed with its access key, as every request of the run API. The run's documents have
`shared_run` true.

The documents also have `shared_run` true for every run of a work item that has a change
request that a run opened and that is open, at any stage but Explore, and for every run
of a work item that was taken in from a change request, in any state, at every stage,
Explore included. So do those of every run of a stage that its process marks with
`shared_run: true`, with or without a change request, but not those of a run of Explore,
unless its work item was taken in from a change request. Every
run with access `write` at a stage has `shared_run` too: at a stage without `shared_run:
true`, the request before its first session gets the session of its documents, and the
request after that session gets the end. A write run at no stage, as with the workflow
model off, runs one session, with no `shared_run`.
A stage without `shared_run: true` still runs one workflow entry in each run: after that
entry's session, the answer is the end ([What comes next](#what-comes-next)), the run's
end steps the stage, and the stage's next entry gets its run, as before. A change request
that opens or ends during a run does not change the run's documents.

The body, at most 4 KiB, is `next-session-request.schema.json` of the run contract:

```json
{"session": 1, "state": "succeeded", "reason": null}
```

- `session`: Forager's number of the session that ended, from 1.
- `state`: `succeeded`, `failed` or `cancelled`, the state of its
  `dev.qory.session.exited`.
- `reason`: the reason of that event, a code of a lower-case letter, then lower-case
  letters, digits and `_`, up to 64 characters, or null for none. A `cancelled` session
  has a reason; `timeout` and `interrupted` are for a `cancelled` session only, and
  `gateway_lost` for a `failed` session only.
- `draft_version`, `base` and `base_version`: optional. Qory Apiary checks their form and
  refuses a request outside it with `400` `invalid_request`: each version is 1 to 256
  characters with no line feed, and `base` is `current`, `merged` or `conflicted`. It
  stores them with the session whose end the request reports, and acts on a `base` of
  `conflicted` ([What comes next](#what-comes-next)). A request with `base` `merged` and a
  `base_version` replaces the stored base of the findings of the run's target that has no
  `name`, the working folder's. A `base_version` that the
  base of the findings could not store is `400` `invalid_request` with `names`
  `["base_version"]`: it is 1 to 255 of the letters, digits, `.`, `_`, `/` and `-` of the
  documents' `target_version`.
- `change_requests`: optional, 1 to 16 entries, one for each folder of a change request
  other than the working folder: `name`, required, 1 to 64 lower-case letters, digits and
  `-`, not starting with `-`, and `draft_version`, `base` and `base_version`, each optional,
  with the forms above. Two entries with one `name` are `400` `invalid_request` with the
  second's `change_requests[<i>].name` in `names`. An entry with `base` `merged` and a
  `base_version` replaces the stored base of the findings with that `name`, on the target
  of the change request that the run's documents list with that folder; an entry of
  another name replaces nothing. An entry with `base` `conflicted` counts as a request
  whose `base` is `conflicted` ([What comes next](#what-comes-next)). A `base_version`
  that the base could not store is `400` `invalid_request` with
  `change_requests[<i>].base_version` in `names`.
- Where no base of that name is stored, the version becomes the base; where the same base
  is stored, a replace writes nothing. It is done under the work item's lock, with the
  step, and a repeat of the request replaces nothing.

A run whose documents have `shared_run` true may send the request before its first
session, with `session` 0 and `state` and `reason` null:

```json
{"session": 0, "state": null, "reason": null, "base": "current",
 "base_version": "89abcdef0123456789abcdef0123456789abcdef"}
```

- The answer is the session the claim recorded, in the body of a next session below:
  `session` 1, the `workflow` of the documents, and the settings of its entry as the
  claim kept them, with `inputs` formed at the request. Nothing steps, and the run's
  backstop stays the claim's. The answer may instead be the end ([What comes
  next](#what-comes-next)). For a run of a stage without `shared_run: true`, the claim
  keeps the entry as the documents have it: `model_choice` is the documents'
  `run_settings`, and the answer has no `model_provider_credential_name`.
- Qory Apiary stores the answer with the request's `base` and `base_version`. A repeat
  gets the same body, byte for byte, also after a session of the run ended. A new claim
  of a run that reported no session forgets the answer.
- A request with `session` 0 that was never answered, after the run reported a session,
  is `409` `session_mismatch`.
- The stored answer is no session of the run: no page shows it and no count reads it.
- A run whose answer to this request is the end ran no session, and the stage does not
  act on the end of such a run.
- A run that sends no request with `session` 0 runs as before: the documents are its
  first session.

For a session that ended in a run of a stage without `shared_run: true`, Qory Apiary
stores the request's `session` and versions, returns `{"next": "end"}`, and steps nothing:
the run's end steps the stage, as for a run with no `shared_run`, and how the run ended is
read from its exit, not from the request's `state`. For a run of a stage with `shared_run:
true`, Qory Apiary steps the stage on the session's end as on the end of a run of a stage
that does not share its run: the open questions of the run's take in, else the newest
`verdict` version the run stored after the previous step, else, for `failed` or
`cancelled`, a run that stopped without a result. A verdict other than `escalate` from a
`failed` or `cancelled` session does not count: the stage escalates with "The run stopped
before its verdict." Then it returns `200`, signed, with `Content-Type: application/json`
and one of two bodies, `next-session-answer.schema.json` of the run contract. A next
session, of the run's stage or, in a run of a process that starts besides at take in, of
that process:

```json
{"next": "session", "session": 2, "workflow": "write-acceptance-checks",
 "model_choice": {"runtime": "claude", "model": "claude-sonnet-5-5", "effort": "high",
                  "provider_models": [{"id": "claude-sonnet-5-5", "effort": ["low", "medium", "high"]}]},
 "time_limit_minutes": 180, "type_settings": {"full_suite": false},
 "inputs": {"version": 1, "...": "..."}}
```

- `session`: Qory Apiary's number of the session in the run, from 1. It is not Forager's
  number.
- `workflow`, `time_limit_minutes` and `type_settings`: the entry's, as the claim kept them,
  so a time limit saved after the claim changes nothing for the run. `type_settings` are
  the type settings of the workspace's domain: a software factory's have `full_suite`, and
  a session of a domain without type settings has no `type_settings`.
- `base_held`, `true` with `/base_held` in `must_understand`, only for the first session of
  a run of a work item in no stage, and for a session of a run with access `write` while
  the base of one of its change requests is red.
- `session_access`, `read` or `write-no-push` with `/session_access` in `must_understand`,
  only in a stage with `shared_run: true`, where the session's entry or its process
  sets `read` or `write-no-push` and the run has a target: qory holds the session to that
  level, the lower of the two. It is the level as the claim kept it, so a process saved
  after the claim changes nothing for the run.
- `inputs`: the input of the session, in the shape of the documents' `inputs`, with
  the work item's `track` ([The run's track](#the-runs-track)).
- `model_choice`: the runtime and model of the session's workflow, as `runtime`, `model`,
  `effort`, `provider_models` and `tiers` of the documents' `run_settings`. Every
  `model_choice` has `runtime`: the session runs on the runtime of its workflow, or on the
  run's runtime where `model_choice` is the run's `run_settings`. The claim
  resolves the model choices for each workflow of the stage in the same order as for the
  run: a locked choice of the workspace, the workflow's choice at the run's target, the
  target's choice, the workflow's choice at the workspace, the workspace's (Workspace
  settings › Model), and the organisation's default. `model` and `effort` are those of
  the tier of the session's workflow: the `tier` of its entry in the stack that the run's
  harness walk read, else `thinking`. The claim keeps the result, so a
  model choice saved after the claim changes nothing for the run.
- `model_choice` has the choice's model on the choice's provider where that provider has a
  key out of cooldown at the claim; else the model of the choice's first fallback that
  has one; else the choice's model on its provider, whose keys are all in cooldown. A
  choice on the provider of the run's default model provider credential whose runtime
  uses the same API of that provider as the run joins the group of the run's default
  model provider credential.
- `model_choice` is the run's `run_settings` where the choice's runtime or model is no
  longer valid, or its runtime is no longer in the catalogue. A choice whose provider
  was removed, or no longer fits the catalogue, ends the claim `provider_gone`.
- `model_choice` has the catalogue's default runtime alone where the workflow resolves to
  no model choice at any level: the session joins the group of the run's default model
  provider credential, or, in a run with no default model provider credential, runs on
  the machine's local model provider credential, and uses the default model of that
  runtime.
- Where a session's runtime uses another API of a provider that an earlier session of the
  run uses, the claim ends the run before it starts, with the end cause
  `session_key_missing`: one run uses one API of each provider. The claim ends the run so
  too where the session's provider has no key, and no provider of its later steps (the
  default step under a workflow's override, then the fallbacks) has a key. Where those
  providers' keys are all in cooldown, the claim leaves the run waiting for them, as for
  a run whose keys are all in cooldown. A run whose first session runs on the machine's
  local model provider credential, as its workflow resolves to no model choice, gets no
  key: its claim ends it `session_key_missing` where a later session runs on a model
  provider.
- `model_provider_credential_name`, for a session on a key of a provider other than the
  default model provider credential's, is the credential name of the key the session
  starts on: that provider's first key out of cooldown, else its first key. The claim
  picks at most 6 keys in this order: the default model provider credential's provider's
  keys, at most 6 less the number of other providers; then one key of each other
  provider, in session order; then the other providers' remaining keys; `credentials`
  lists them provider by provider, the default model provider credential's provider
  first. Where `model_provider_credential_name` is left out, the session joins the group
  of the run's default model provider credential.

Or the end of the run, where the stage runs no further workflow in this run: an
escalation, open questions, the gate, or the next stage, whose run is queued as any run:

```json
{"next": "end"}
```

- A body is at most 1 MiB, the largest `200` the gateway passes back. `inputs` takes what
  the rest of the body leaves, with the oldest comments of the ticket left out first and
  counted in `comments_omitted`.
- A second request for the same session returns the same body, byte for byte, and steps
  nothing, whatever the newer verdicts, also once the stage no longer runs the run or its
  last step returned `end`. qory may send the request again after a `5xx` or a transport
  failure, and a lost answer does not end the run another way. A request for an older
  session than the newest one the run reported is `409` `session_mismatch`.
- The step and the record of the session are stored in one transaction, under the lock of
  the work item that a push, a verdict, the end of a run and a cancel also take. An error
  writes nothing, except the end of the run for inputs that cannot be formed.

### What comes next

After a session of the stage that stopped the stage, the answer is the end, and an open
fact stays open: the session's `state` is `failed` or `cancelled`, its verdict is
`escalate`, the stage escalated for another reason, or the session returned the work
item. Else, in a run of a work item with a change request, or of a stage that its process
marks with `shared_run: true`, the answer is the first of these. In any other run it is
the stage's next session, or the end.

1. A session of the run's process: in a run of a process of a `qory.process/v2` file that
   starts besides at take in (an entry), that process, where it has an open fact that no
   session handled. For an
   `event` entry, a fact is an open event of its kind on an open change request of the
   work item that a run opened or that the work item was taken in from, or on the change
   request that the run names, and for `change.conflicted` also a request whose `base`,
   or the `base` of an entry of its `change_requests`, is `conflicted`, with or without a
   change request. For a `feedback` entry, it is a member's open note. For any entry with
   a workflow, it is also a member's start of that entry from the work item's More menu,
   which no other entry runs for. While a
   `change.base_failed` event is open on the collection of that change request, the base
   is red: the open events give no session and stay open, and a request whose `base` is
   `conflicted` still does.
2. The end, where a person must act first (below).
3. The stage's next session.
4. The end.

A session of a process that starts besides at take in steps nothing, and its verdict is
none of the stage's. Where it ends `passed`, it handles the events of its entry that were
open when it started; a session of a `feedback` entry handles the notes then open where it
ends `passed` or `changes-requested`, for the stage's entries with `{feedback: new}` too,
as a session of such an entry handles them for the process. A member's start of its entry
that was open when it
started closes at its end, however it ends, and counts as handled where it ends `passed`
or `changes-requested`; nothing runs it again. A start closes too at the end of the run of
its process queued for it, and every open start of the work item closes where its newest
run stops, a member cancels a run of it, or the work item ends. A run that an event
started ends if it still waits for a machine when that event clears or its change request
ends, unless another open event or start of its process is left for the run. An event that is cleared
and opens again is not handled. Once a newer run of the work item is queued, the answer
after a session of such a process is the end: that session handles the events, but no
note, and moves nothing.

An entry starts no session in a run whose claim kept no settings for it, or whose access
level is neither the level of the entry's workflow nor that level lowered by the
`access` of its process or of the process's first entry; its fact stays open.

Qory Apiary asks a person, and the answer is the end, where:

- `base` is `conflicted` and no entry can run for it, but not after a session of a run of a
  process that starts besides at take in whose process waits for a person or has a further
  run: that run ends and asks nothing on the stage, which keeps its place and its gate;
- an entry's sessions in a row left its fact open as many times as its `round_limit`, 2
  by default. Every run of the work item's take in counts, from the newest act of a
  person: a decision at a gate, an answer, a note, Run another round, or a start of an
  entry from the More menu;
- a session of a process that starts besides at take in ended with the verdict `escalate`,
  or left questions open.

The work item then waits for the person, a session of the stage that was still to come
does not run, and the run's end changes nothing. Where the stage already waits for a
person, the question joins what it asks. At a stage without `shared_run: true`, the stage
acts on its session's result first: where that queues a newer run, the answer is the end,
and the newer run asks at its request with `session` 0. Run another round starts the
entry the stage is at; where that entry has access `read` and another entry of its
`shared_run: true` stage has a higher level, as for a review, it starts the nearest
earlier entry that can start a run. At the stage's gate it starts a run of the process
alone, and the work item stays at the gate whatever the run does, unless a session of it
asks again or returns the work item.

A run of processes that start besides at take in alone starts for an event too, for the
process that starts on its kind: when the event opens and no run of the work item goes on,
and when a run ends with the event still open and not handled. An event of a change
request that no run opened starts none. At a run's end, an event starts none where a run
for its entry already started while the event was open, or where a member cancelled the
run that ended; a run that a red base kept from an event does not count. When a
`change.base_failed` event clears, each work item with an open change request in its
collection and no run going on starts one for such an event. A process that stopped goes
on with a new run for an event that opened after its last session started, until it stopped
as many times as its `round_limit` since the newest act of a person: then the event stays
open, asks nothing on the stage, and only a person starts the process again. A process that
waits for a person's answer goes on waiting. A run of a process that ends with no result, as
on a lost machine, stops the process. An entry with no workflow
starts the run of the `change.conflicted` entry. Such a run waits to start while the base
is red. It holds no gate: an approval, a move forward, or a request for changes that no
process reads ends it, and the event stays open for the next stage. If a member requests
changes while it waits, it starts for that note: its documents have `base_held` true, so
qory merges no base before its first session.

A red base is a fact of the place that the run writes, whatever started the run: an event,
a person's note, a member's start, a process's `then`, or a take in. While a
`change.base_failed` event of the collection of one of its change requests is open, a run
with access `write` has `base_held` true in its documents and in the answer that starts
each session, so qory merges no base. Once the event clears, the next answer has no
`base_held`, and in a run with a workflow that writes, qory merges the base after that
session.

A run of a process alone starts for a person's note too, where a process starts on
`feedback` and its start holds, and a person requests changes at a gate. While a run of
the work item goes on, the note starts no run: that run reads it at its next request. Where that run ends and no session of it handled the note,
the note starts one run, unless a member cancelled the run or the run had started for
that note. A member's **Run another round** on a comment from outside makes such a note
too, at the gate or away from it, where the stage neither runs nor waits for a person. A
comment that no member acts on starts no run.

A comment that no member acted on meets `{feedback: new}`: the stage's next run starts
with that entry, and so does the run that **Run another round** or a person's answers
start. A run that waits for a machine at the start of its stage picks its first entry
again when a machine takes it; after that its entries stay.

A member's start of a process from the work item's More menu starts a run of that process
alone where no run of the work item goes on. While a run goes on, it starts no run: that
run reads it at its next request, or, where the run ends first, the run's end starts one
for it, as for an open event. A claim keeps the settings of each entry with an open start
too, as the file has it.

With a `qory.process/v2` file, each process that starts besides at take in is an entry,
and a run runs the sessions of its own process alone. A start of a process joins a run of
that process that has not ended: the run reads it at its next request, or its end starts
a run for it. A start of another process gets a separate run at once, whatever other
run of the work item goes on, so a run of the taken-in process runs no other process. A
start of a process whose row is past its start joins that row: the next session of a run
of the row handles it, as a session of the start does. Where the row waits for a person,
that is the session of the run that the answer queues, and where it is at its gate, the
first session of the next stage's run; a row that ends first starts a run for it.

Where a request of a run of another process has `base` `conflicted`, the answer is the
end, and the process that starts on `change.conflicted` gets a run, or its run that goes
on takes the conflict; qory aborts the merge. What the run was to run next gets a new run:
the stage's next session, from where the stage is, or, at the request before the first
session of a run of a process's start, a run of that start. Where that process's row
waits for a person or is at its gate, the conflict is a start that waits on the row, as
above, and the new run waits on the place until a session of that process handles it. A
file with no such process asks a person, as above.

A process whose first stage has no workflow, such as Update from base, gets a run of its
own: its documents name that process, and the workflow of the process that starts on
`change.conflicted`, so that qory takes them. qory merges the base before the request with
`session` 0, pushes it, and sends the request; the answer is the end. Where that
request's `base`, and the `base` of each entry of its `change_requests`, is `merged` or
`current`, the answer handles the records of the process's `event` start. On a conflict
they stay open for the run of the process that starts on `change.conflicted`, and a push
that fails sends no request, so they stay open too.
A file with no process that starts on `change.conflicted` starts no such run.

Runs that write one place go one after another, a run that holds it first: of the runs
that wait for it, the run of the process that starts on `change.conflicted` goes first,
then the run of the process that comes earlier in `processes[]`, then the one queued
first. Where a process ends at its last stage, its `then`
for its result moves the process it names to the stage it names, as a return does, where
the work item is in that process, such as the `changes-requested` of Analyze feedback that
sends the taken-in process back to Build; else it starts that process there. A move never
goes forward: where the work item is at a stage before the one named, it stays there, its
gate and its questions as they were, and nothing starts. Else an open question of the stage
closes, a run of the stage that waits for a machine ends, and one that goes on ends at its
next request. A run that names a change request moves nothing. A start by a `then`, a join
and a move each count toward `chain_limit`; past it, Continue makes the start or the move,
its count from 0. No `limit` of a `return` counts a move.

A `then` for `changes-requested` handles the event that started its process, as `passed`
does, also where it moves nothing. Where the verdict has a `go_back` point, the stage moved
to reads it (`inputs` in [GET work-item](#get-work-item)). Until a run of that stage pushes,
or its gate passes, a `change.checks_failed` event starts no run, and a run that waits for a
machine because of one ends; the events still open after that start their runs as always.
Where the process that made the move starts again before that gate passes, it goes on with
the count of its move, so two that send the work item back and forth reach `chain_limit`.

The documents of each run of a process that starts on an `event` or on `feedback` have
`unfinished_held` true, whatever started the run: an event, a note, a member, an answer,
another process's `then`, or a pause that the run continues. When such a run stops
halfway, qory pushes none of its unfinished work. The documents of any other run have no
`unfinished_held`: a run of the taken-in process, or of a process that only a member
starts. `must_understand` does not list it.

In a run that continues one that paused in a session of the stage, the request with
`session` 0 gets that session again. The run's documents have `base_held` true, so qory
merges no base before that session; the answer has no `base_held`, so qory merges after
it.

A run of a work item that is in no stage yet, as one taken in from a change request, is a
run of the process that picks the start stage alone: one session of it, then the end. Its
documents and the answer to its request with `session` 0 have `base_held` true, so qory
merges no base in it. Where that session's verdict picks a stage (`POST verdict`,
`stage`), the work item enters that stage when the session ends, and the stage gets a
run of its own.

The checks follow the order of the run contract's refusals,
[`next-session-refusal.schema.json`](../../test/fixtures/contract/run/v1/next-session-refusal.schema.json):
the run's checks before the request's.

1. Checks 1 to 3 of the order of checks.
2. A run whose documents have no `shared_run`, and a run that no claim kept sessions for,
   are `404` `not_found`.
3. Check 4 of the order of checks.
4. A run that the stage no longer runs, or whose last step returned `end`, is `409`
   `run_ended`. A valid repeat of the newest session the run reported gets its stored
   answer instead, and so does a repeat of an answered request with `session` 0.
5. A body over 4 KiB is `413` `payload_too_large`.
6. A body outside the request's schema is `400` `invalid_request`. `names` contains the
   first member that failed, or `body` for a body that is not a JSON object. A member the
   schema does not define is ignored, unless `must_understand` lists it. A
   `must_understand` that lists a member the request's schema does not define is
   `400` `invalid_request` with `must_understand` in `names`. So is a `base_version` that
   the base of the findings could not store, with `base_version` in `names`, or
   `change_requests[<i>].base_version` for an entry of `change_requests`.
7. A request for an older session than the newest one the run reported is `409`
   `session_mismatch`, but for a repeat of an answered request with `session` 0.
8. A store that cannot read the run's newest verdict or questions is `503`
   `unavailable`.

The step forms the inputs, so their `409` comes after the request's checks. When the
step cannot form the inputs, the run ends as at a claim, with the outcome `error` and one
of these causes:

- `ticket_gone`: the ticket is no longer kept;
- `inputs_invalid`: the inputs break the rules of Explore's input, or do not fit the
  body's 1 MiB with every comment left out.

The request gets `409` `run_ended`, and the stage escalates `run_stopped`.

Qory Apiary never returns `410` to this request, as the gateway turns a `410` into a `502`.

## GET resume/transcript

The session of a run that continues a paused run reads the paused run's transcript with
this request before its runtime starts, to resume the runtime's session. Unlike the other
requests, it belongs to the feature `observability`, the run endpoint's: without
`workflow_model` it is served all the same. The run's run configuration has `resume`,
with the paused run's id, the path of the transcript, and `runs`, every paused run the
run continues, oldest first
([contract-assumptions.md](../contract-assumptions.md), A run that continues a paused
run).

The checks are 1 and 3 of the order of checks, then: a run that has ended, as in check
4, a run with no `resume`, a paused run that is no longer the one the run continues, and a
transcript that is gone, has a gap in its offsets, is over 64 MiB or has as many chunks
as the paused run's chunk bound or more (2,048 plus one per second of its machine lifetime
and one per 120 minutes of it, and one), are each `404`
`not_found`. Else the answer is `200`, `application/x-ndjson`, the paused run's chunks of
the transcript at the path of `resume`, in sequence order, sent in chunks and signed over
their SHA-256. A failure before the answer starts is `503` `unavailable`; one while the
chunks are sent ends the answer there. No byte of a transcript is logged.

## Errors

| Status | `error` | Other members | When |
|---|---|---|---|
| `400` | `invalid_request` | `names`, and `message` for a report of pushed commits, a next-session request, and a findings event for another stage | A body that is not the request's object, a report of pushed commits over its limits, with a commit that is not a full commit id or, from a member's run, with a place that the run does not hold, a next-session request outside its schema, a batch of findings outside its schema, with a stage the process does not have, with a raise for another stage, or a repeat or a close of another stage's finding, or a content that is not strict base64 |
| `401` | `unauthorized` | | The request does not verify; unsigned |
| `404` | `not_found` | | An unknown run, a run of another gateway, an unknown version or file; for `GET resume/transcript`, a run that ended, has no `resume`, or whose transcript cannot be served; for `POST next-session`, a run whose documents have no `shared_run`, and an instance without `workflow_model` |
| `404` | `not_found` | | For `POST findings`, a run that ended, or an `id` the work item's current take in does not have on the run's target |
| `404` | (the error page) | | The instance does not have `workflow_model` (except for `POST next-session`), or, for `GET resume/transcript`, `observability` |
| `409` | `base_changed` | | A base of a target that differs from the base stored for the take in |
| `409` | `run_ended` | `message` | A push or a verdict after the run ended or a member cancelled it, checked before the push and again when the version is stored; a report of pushed commits after the run ended (a cancel does not refuse it), checked before and again under the work item's lock |
| `409` | `open_blocking_findings` | `message`, `stage`, `findings` | `passed` while an open blocking finding refuses it, as [POST verdict](#post-verdict) says |
| `409` | `run_ended` | `message` | A next-session request after the run ended or a member cancelled it, after the stage stopped running the run, or for inputs that ended the run |
| `409` | `session_mismatch` | `message` | A next-session request for an older session than the newest one the run reported |
| `409` | `not_writable` | `message` | A report of pushed commits from a run whose access is not `write`, or from a run with no target |
| `409` | `inputs_invalid` | | A ticket value that breaks Explore's input rules; an empty `destinations`, of a workspace with no destination, is given with no error |
| `409` | `no_version` | `type`, `message` | A withdrawal of a name whose every version has `cancelled` true, or that has none |
| `409` | `already_withdrawn` | `type`, `message` | A withdrawal of a name whose newest version is a withdrawal |
| `409` | `collection_clash` | `message` | A push of a delivered type to an artifact that has a version from a run for a target of another adapter |
| `410` | `ticket_gone` | | The work item's ticket is no longer kept |
| `413` | `payload_too_large` | | A body over its size |
| `422` | `unknown_type` | `type`, `message` | The workspace has no such artifact type, or hides the standard type |
| `422` | `too_many_files` | `type`, `limit`, `message` | More files than the type's maximum |
| `422` | `too_large` | `type`, `limit`, `message` | Files over the type's size limit together, in bytes; for `questions` and `review-comments`, as stored, with each number that is an integer in value written as an integer |
| `422` | `type_not_withdrawable` | `type`, `message` | A withdrawal of `questions`, `review-comments`, `verdict` or `proposal`, of a name of a type with `withdrawable: false`, of a name of a type that the run's harness or the workspace's current process version marks `deliver`, where a version of it is sent, or of a name with a version that an approval at a gate covers |
| `422` | `withdrawal_with_files` | `type`, `message` | A withdrawal with one file or more |
| `422` | `unknown_decision` | `message` | A push's `decision` is not the id of a person's note on the run's work item |
| `422` | `invalid_artifact` | `names`, `message` | A file does not match the type's format, a video version has no video, a `proposal` version has no Markdown file or more than one, a run's version of `questions` or `review-comments` breaks a rule of check 7, such as a change to what members wrote or to a `decision`, a verdict's `answer` point is about a question that is not open, a verdict's `track.id` is a track the gate of the run's stage does not offer (`names` is `["track"]`), or a version of `acceptance-criteria` has a name other than `main` (`names` is `["name"]`) |
| `503` | `unavailable` | | The request could not be completed, such as a newest version of `questions` or `review-comments` that cannot be read; try again |

The messages:

- `run_ended`: "The run has ended, so it can no longer push artifacts or give a verdict."
  For a run a member cancelled: "The run was cancelled, so it can no longer push
  artifacts or give a verdict."
- `run_ended`, for a report of pushed commits: "Start a new run to record pushed commits.
  This run ended, so it records no more commits."
- `run_ended`, for a next-session request: "Close the run. It ended, so it starts no more
  sessions." For a run a member cancelled: "Close the run. A member cancelled it, so it
  starts no more sessions." For a ticket that is no longer kept: "Close the run. The ticket
  of its work item is no longer in Qory Apiary, so the run ended." For inputs that cannot
  be formed: "Close the run. The input of its next session breaks a rule for the agent's
  input, such as its size limit, so the run ended."
- `collection_clash`: "Give the targets different collections."
- `open_blocking_findings`: "Send changes-requested in place of passed: st_6ns22c4pav
  (Build) has 2 open blocking findings.", with the stage's id and its name in the process,
  then the line "  The open blocking findings are f1, f2.", which starts with two spaces. For
  one: "Send changes-requested in place of passed: st_6ns22c4pav (Build) has 1 open blocking
  finding.", then "  The open blocking finding is f1."
- `session_mismatch`: "Send the number of the session that ended last. A later session of
  this run ended already."
- `invalid_request`, for a next-session request: "Send session, state and reason as the
  run contract's next-session request has them."
- `not_writable`: "Record pushed commits only from a run with write access. This run cannot
  push."
- `invalid_request`, for a report of pushed commits: "Send 1 to 64 repositories, each with
  system, path, collection, write_path and a full commit id of 40 or 64 lowercase hex
  characters." In a workspace of another type than software: "Send 1 to 64 entries, each
  with system, path, collection, write_path and commit, in the form of the workspace's
  type." For a place that a member's run does not hold: "Report only the places that this
  run writes: its write_place, or the write_path of one of its change requests."
- `unknown_type`, for a custom name: "Define the artifact type demo-findings in the
  workspace's Artifact types, then run the round again."
- `unknown_type`, for a standard type the workspace hides: "Switch on the artifact type
  mockup in the workspace's Artifact types, then run the round again."
- `no_version`: "Withdraw only a stored artifact. demo-script/scenario-2 has no
  version outside cancelled runs." A cancelled run here is one whose versions have
  `cancelled` true.
- `already_withdrawn`: "Leave demo-script/scenario-2 as it is. Its newest version, v3, is
  already a withdrawal."
- `type_not_withdrawable`: "Push a new version of questions instead. Qory Apiary reads
  questions, review-comments, verdict and proposal itself, so a run cannot withdraw
  them."
- `type_not_withdrawable`, for a type with `withdrawable: false`: "Push a new
  version of demo-script instead. The artifact type demo-script has withdrawable set to
  false, so a run cannot withdraw its names."
- `type_not_withdrawable`, for a type that the run's harness or the workspace's current
  process version marks `deliver`, where a version of it is sent:
  "Push a new version of submission instead. The process marks submission for delivery,
  so a run cannot withdraw it."
- `type_not_withdrawable`, for a name with a version that an approval covers: "Push a new
  version of demo-script/scenario-2 instead. A member approved its newest version, v3, so
  a run cannot withdraw the name."
- `withdrawal_with_files`: "Push either files or a withdrawal. A withdrawal of
  demo-script/scenario-2 stores no files, and the push has 1 file."
- `unknown_decision`: "Set decision to the id of a person's note on this work item, from
  notes in GET work-item, or leave decision out."
- `too_many_files`: "Push at most 10 files in one version of screenshot." ("1 file" for a
  limit of 1)
- `too_large`: "Shrink the files of one version of demo-video to at most 209715200 bytes
  together."
- `invalid_artifact`, by the check that failed:
  - "Fix checkout.png to match the format of screenshot: an image is a PNG, JPEG, GIF,
    WebP or SVG file." For a document type, the part after the colon is "a document is a
    Markdown file of UTF-8 text"; for a video type, "a file is an MP4 or WebM video, or a
    WebVTT file (.vtt)"; for a structured type, "the file is one JSON document".
  - "Fix notes.txt to match the format of walkthrough: the filename of a document ends in
    .md."
  - "Fix verdict.json to match the format of verdict: at #/verdict, value does not conform
    to pattern /^[a-z][a-z0-9-]*\z/." For a file that fails
    a structured type's JSON Schema, the part after the colon is "at <path>, <error>.",
    with the JSON pointer of the first failing value and the text of the schema check.
  - "Push checkout.png again: Qory Apiary could not read it after it was received."
  - "Add an MP4 or WebM video to the version of demo-video: a WebVTT file goes with a
    video."
  - For a version of `proposal`:
    - "Fix notes.txt to match the format of proposal: a proposal is one Markdown file
      (.md) with PNG, JPEG, GIF, WebP or SVG images and an optional sources.json and
      targets.json."
    - "Push one Markdown file (.md) in each version of proposal."
    - "Shrink proposal.md to at most 262144 bytes."
    - "Replace cart.png with an image of the type its name ends in."
    - "Shrink checkout.svg to at most 524288 bytes."
    - "Make checkout.svg a well-formed SVG file in UTF-8 with an svg root element."
    - "Set xmlns="http://www.w3.org/2000/svg" on the svg root element of checkout.svg."
    - "Remove the iframe element from checkout.svg. An SVG in a proposal uses only the
      elements and attributes the run API document lists, with no script, HTML or
      reference outside the file." The part after "Remove" names the first part
      refused, with element and attribute names as the file writes them: "everything
      after the end of the svg element", "the DOCTYPE", "the attributes past the 256th
      on the rect element", "the iframe element", "the s:rect element", "the HTML
      element h:div", "the ping attribute", "the href attribute", "the g element inside
      the desc element", "the CDATA section in the desc element", "the comment that
      starts with >", "the processing instruction foo", "a backslash in the fill
      attribute", "the url() in the style element", "the url() in the xmlns:a
      attribute", "the @import in the text of the desc element" or "the image-set() in
      the style attribute". A name past 64 characters is cut to 64 and "…".
    - "Shrink sources.json to at most 1048576 bytes." The same for targets.json.
    - "Make sources.json valid JSON. The file does not parse as JSON."
    - "Fix sources.json to match the format of proposal sources: at #, additional
      properties are not allowed but found property 'items'." The part after the colon
      is the JSON pointer of the first failing value and the text of the failed check: a
      schema check, or a check outside the schema such as a key that comes twice in an
      object ("the object has the key <key> twice", check 6). The same for
      targets.json, with "the format of proposal targets", and "Make targets.json valid
      JSON. The file does not parse as JSON."
    - "Fix targets.json to match the format of proposal targets: at #/targets/1/id, give
      target 2 an id that no earlier target has: tg_0123456789abcdef is taken."
    - "Fix targets.json to match the format of proposal targets: at #/targets/0/id, give
      target 1 the id of a destination of the run: tg_0123456789abcdef is none."
  - For a run's version of `mockup` with `screens.json`, the message of the first
    rule the version breaks, with the fix first, such as "Remove the `<script>` element
    from `home.html` (screen `home`): a mockup page runs no script."
  - For a version of `verdict` whose `answer` point is about a question that is not open:
    "Push the questions first, or point at an open question in verdict.json: point 2 is
    about question q7, which is not open."
  - For a version of `verdict` whose `track.id` is a track that the gate of the stage the
    version is made in does not offer, `names` is `["track"]` and the message is, for a
    gate that offers tracks, "Set track.id to a track that the gate of Shape offers
    (standard, fast-track), or leave track out of the verdict. The track express is not
    offered.", and for a gate that offers none, "Leave track out of the verdict: the gate
    of Shape offers no track." A stage the process version does not have reads "the run's
    stage" as its name. The check is the same for `POST verdict` and for `POST artifacts` with the type
    `verdict`.
  - For a version of `verdict` whose `stage` breaks a rule of `POST verdict`, `names` is
    `["stage"]` and the message is, for a `stage` from a session that is not a start
    run's, "Leave stage out of the verdict: only the run that picks where a work item
    starts sends one."; for a stage where the work item cannot start, "Set stage.id to a
    stage where the work item can start (st_6ns22c4pav, st_m1mqbeywdg). The stage
    st_2qk8vcr5td is not one."; for a `passed` with no `stage` from the start run, "Add
    stage to the verdict: the work item is in no stage, and this run picks one."; and for
    a `changes-requested` from the start run, "Send passed with stage, or escalate: the
    work item is in no stage, and this run picks one." The check is the same for
    `POST verdict` and for `POST artifacts` with the type `verdict`.
  - For a version of `acceptance-criteria` under a name other than `main`, `names` is
    `["name"]`, and the message starts "Name the acceptance criteria main: a work item
    has one set of acceptance criteria, and this push has the name" and ends with the
    pushed name, such as "… this push has the name other."
  - For a version of `questions` or `review-comments` that changes what members wrote,
    one message per rule, such as "Leave each answer in questions.json as the newest
    version of questions has it: members write the answers." or "Close each review
    comment you reply to in review-comments.json."
  - For a version of `questions` that breaks one of the `decision` rules of check 7, the
    message of the rule, in the order of the rules:
    - A question added open with a decision: "Add each question in questions.json as
      open, with no decision, or as decided, with its decision."
    - A question of the newest version set to decided: "Record each decision in
      questions.json on a question you add, and set no question already in it to
      decided."
    - A decision whose option is not one of the question's option titles: "Set
      decision.option of each question in questions.json to the title of one of the
      question's options."
    - A decision whose run is not the question's asked.run: "Set decision.run of each
      question in questions.json to the question's asked.run: only the run that asked a
      question records a decision on it."
    - A decision changed, dropped or added later: "Leave the decision of each question in
      questions.json as the newest version of questions has it, and add none: only the
      run that adds a question records its decision."
    - The question or options of a question with a decision changed, or its context
      while it stays decided or answered: "Leave question and options of each question
      with a decision in questions.json as the newest version of questions has them, and
      its context, and its about where it has one, while it stays decided or answered:
      to change them, withdraw the question and add a new one."
  - For a version of `questions` whose `about` points at an output or an item that the
    work item does not have, the fix first:
    - No such output: "Set about of question q4 in questions.json to an output of this
      work item, or to {"work_item": true}: the work item has no screenshot named
      scenario-2."
    - No such criterion in any version of the acceptance criteria, a removed one
      counting: "Set about.item of question q4 in questions.json to a criterion id of
      acceptance-criteria named main: no version of it has ac-9."
