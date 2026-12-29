# Run contract, v1

What Qory Apiary tells qory about a run, and what qory reports back. The files in this
directory are the schemas and the fixtures that a writer and a reader are tested against.
The folder `fixtures/check` has documents that the schema accepts and that the `Check`
method of their Go type refuses, because the schema cannot express the rule they break:
`Documents.Check`, `Findings.Check`, `FindingsPost.Check` and `FindingsPostAnswer.Check`.

| Schema | Document |
|---|---|
| `documents.schema.json` | the run's documents, which the machine receives with the run key, or a member's qory with the work item |
| `next-session-request.schema.json` | the request that qory sends before the first session and after a session ends |
| `next-session-answer.schema.json` | the next session of the run, or the end of the run |
| `next-session-refusal.schema.json` | Qory Apiary's coded refusal of the request |
| `outcome.schema.json` | how the run ended |
| `findings.schema.json` | the findings of the run's work item, with their events, and the base of each target and name |
| `findings-post.schema.json` | the batch of events that qory writes about the findings |
| `findings-post-answer.schema.json` | the id of each new finding, and the open blocking findings of each stage |
| `findings-refusal.schema.json` | Qory Apiary's coded refusal of a findings request, or of a verdict |

## Settings of the workspace type

`type_settings` in the run documents and in the next-session answer contains the settings
that belong to the type of the workspace. This contract lists none of its members. The
process of the workspace type registers the schema of `type_settings`, and the schema of
the software factory requires `full_suite` in it.

## Build in a run

A run whose documents have `build` builds the environment image of its target in the run
and reports the result with Forager's `dev.qory.run.built`. Forager's contract defines
that event, not this one.

## Session numbers

A workflow session after session 1 starts only after a next-session answer with `next`
set to `session`. qory can run an agent hook as a session between two workflow sessions.
The hook session takes the next Forager session number, and qory sends no next-session
request for it, so the `session` numbers in the requests from 1 up can have gaps. The `session`
numbers in the answers are Qory Apiary's sequence numbers and have none.

## Session 0

Qory Apiary sets `shared_run` to `true` in the run documents for every run with `access`
`write` at a stage (a run whose run documents have `process`), for a run of a stage that its
process marks for it, for a run of a work item that has a change request, and for every run
whose run documents have `change_requests`, an Explore run included. For such a run, qory
sends the next-session request with `session` 0 before session 1. The request asks which
session runs first. `state` and `reason` are `null` when `session` is 0, and only then. The
answer is the next-session answer, and its schema does not change. Qory Apiary sets no
`shared_run`, or sets it to `false`, for every other run.

- When the answer to the session-0 request sets a first session whose `workflow` is not the
  `workflow` of the run documents, the `workflow` of the run documents does not run, and the
  `session` of the answer is session 1.
- An answer to the session-0 request that is the end means that no session ran.
- A request with `session` 0 after the run reported a session gets 409 `session_mismatch`,
  unless it repeats a session-0 request that was answered. Then it gets the answer that was
  stored.

## The access of a session

`access` of the run documents is the level of the run. `session_access`, optional, is the
most that one session may do on the target: `read` or `write-no-push`. With it, a session
that changes the target and a session that only checks the change can be in one run.

- The run documents have `session_access` for session 1, only with `access` and with
  `shared_run` `true`. A next-session answer that has `next` `session` has it for the session
  that the answer starts, session 1 included. An answer with `next` `end` and
  `session_access` is refused.
- `session_access` only lowers a session, so `write` is no value.
- Without `session_access`, only the level of its workflow in the harness can lower the
  session below `access`. An answer without it clears the one before.
- Qory Apiary lists `/session_access` in `must_understand` whenever it sends
  `session_access`, so a qory that does not define the member refuses the session. The schema
  cannot check that Qory Apiary lists it.

## The change request and the base in the request

The request can say what the merge of the base into the change request did. qory makes a
merge before session 1 or after a session, and can push it after a later session. This
section and its three members are about the working folder `.`. For the other folders, see
[Change requests in other folders](#change-requests-in-other-folders).

- `draft_version` is the version of the change request that the session worked on. For a
  repository, it is the head commit at the end of the session, before the merge. While a
  merge is not pushed, it is the pushed head commit. It is for a session that ended, so a
  request with `session` 0 has none.
- `base` is the result of the merge: `current` when the change request already has the base,
  `merged` when qory merged the base into the change request and pushed the merge, and
  `conflicted` when the merge stopped on a conflict and qory leaves it in progress.
- While a merge with no conflict is not pushed, because its tests failed or no session has
  committed yet, qory leaves out `base` and `base_version`: Qory Apiary would else store a
  base that is on no branch. After the push, the first request without `conflicted` has
  `base` `merged`, with the `base_version` of the pushed merge, also when it is the request
  of a later session or a newer merge is not pushed yet.
- `base_version` is the version of the base that qory merged, or tried to merge. When
  `base` is `merged`, Qory Apiary replaces the stored base of the findings with it (the
  entry of `bases` that has no `name`), so checks of scope and freeze measure from the new
  merge base, and `POST findings` no longer answers 409 `base_changed`. A `merged` request
  with no `base_version` replaces nothing. Qory Apiary refuses a `base_version` that does
  not fit the stored base of the target's kind with 400 `invalid_request`: for a
  repository, the base follows the grammar of `target_version` in `documents.schema.json`.
- For a target that is not a repository, qory leaves out `draft_version`, `base` and
  `base_version`.
- When the request has `session` 0 and the run documents have `base_held` `true`, or when the
  answer that started the session that ended has `base_held` `true`, qory made no merge, in
  any folder, and leaves out `base` and `base_version` of the request and of each entry of
  `change_requests`, except where it pushed an earlier merge.
  `draft_version` stays for a session that ended. See
  [Holding the base merge](#holding-the-base-merge).

## Change requests in other folders

A run can work on change requests in several folders: the working folder `.`, and for each
other change request in the run documents the folder `.qory/change-requests/<name>`. The
working folder `.` is the folder where the run works. qory merges the base into each folder
separately. `draft_version`, `base` and `base_version` of the request are for the working
folder. The request may have `change_requests`, which says what the merge did in each other
folder.

- `change_requests` is a list of 1 to 16 entries. qory leaves it out when the run has no other
  folder: absent means none, and an empty list is refused, so there is one way to say none.
- An entry has `name`, required, and optionally `draft_version`, `base` and `base_version`.
- `name` is the folder's name, as qory gives it in the `qory.change_requests` member of the
  run's inputs: 1 to 64 characters, lower-case letters, digits and `-`, not starting with
  `-`. Qory Apiary reads no meaning into it beyond telling the folders apart.
- `draft_version`, `base` and `base_version` of an entry have the limits and the left-out
  cases of the members of the request with the same names, for that folder. An entry of a
  request with `session` 0 has no `draft_version`. For a target that is not a repository, an
  entry has none of the three.
- No two entries have the same `name`. The schema cannot check that: a reader refuses a
  request that breaks it.
- qory lists `/change_requests` in `must_understand` whenever it sends `change_requests`,
  because a version of Qory Apiary that dropped the list would not see what the merge did
  in the other folders. A version of Qory Apiary that does not define the list refuses the
  request with 400 `invalid_request`, by the rule in [Members a reader does not
  define](#members-a-reader-does-not-define). The schema cannot check that qory lists it.
- When `base` of an entry is `merged`, Qory Apiary replaces the stored base of the
  findings of that folder with its `base_version`: the entry of `bases` with the same
  `name`. See [Findings](#findings).
- `must_understand` accepts `/change_requests`, `/change_requests/N`, and the members `name`,
  `draft_version`, `base` and `base_version` of an entry, where N is the entry's index.

An example, for a run with two other folders, after session 2: the merge in the first folder
brought in the base, and the second folder had it already.

```json
{
  "session": 2,
  "state": "succeeded",
  "reason": null,
  "draft_version": "0123456789abcdef0123456789abcdef01234567",
  "base": "current",
  "change_requests": [
    {
      "name": "r-1001-34-5d41402a",
      "draft_version": "fedcba9876543210fedcba9876543210fedcba98",
      "base": "merged",
      "base_version": "89abcdef0123456789abcdef0123456789abcdef"
    },
    {
      "name": "r-1001-35-7c6a180b",
      "draft_version": "0123456789abcdef0123456789abcdef01234567",
      "base": "current"
    }
  ],
  "must_understand": ["/change_requests"]
}
```

## Holding the base merge

qory merges the base into the change request before session 1 and after each workflow
session. Qory Apiary can tell qory to make no merge: `base_held`, an optional boolean. For
example, Qory Apiary sets it to `true` while the checks of the base fail. It matters for a
run whose run documents have `shared_run` `true`: a run with no `shared_run` gets no
answers.

- `base_held` is a member of the run documents and of a next-session answer that has `next`
  `session`. The answer that has `next` `end` has no `base_held`: an answer with `next`
  `end` and `base_held` is refused, as any answer with the members of both shapes is.
- With `true`, qory makes no merge, in the working folder and in every other folder. `false`
  and absent mean the same: qory merges the base as before.
- Each merge follows one `base_held`:
  - The merge before session 1 follows `base_held` of the run documents. It runs before qory
    sends the session-0 request.
  - The merge after a session follows `base_held` of the answer that started that session.
    The answer to the session-0 request starts session 1, whether or not its `workflow` is
    the `workflow` of the run documents.
  - The merge after a session is also the merge before the next session, because qory sends
    the next-session request after it.

  To hold the merge before session 1 and after it, the run documents and the answer to the
  session-0 request both set `base_held`.
- When qory makes no merge, it sends the next-session request without `base` and
  `base_version`, and each entry of `change_requests` without `base` and `base_version`,
  except where it pushed an earlier merge: there `base` is `merged`. The request and each
  entry have `draft_version` for a session that ended.
- Each answer sets `base_held` anew: an answer without `base_held` means qory merges after
  its session, whatever the earlier answers set. `base_held` is the fact when Qory Apiary
  answered. qory does not ask again at the end of the session.
- `must_understand` of the run documents and of the answer accepts `/base_held`.

## Unfinished work of a run

When a run ends in a `state` other than `succeeded`, or with a `fault`, qory may push what the
agent left and the commits since its last tested push. With `unfinished_held` `true` in the
run documents, qory pushes neither. `false` and absent mean the same: qory does not hold them
back. Qory Apiary chooses which runs have it, for example a run that an event started. A
next-session answer has no `unfinished_held`.

## Change requests of a run

The run documents may have `change_requests`: the change requests that the run checks out,
and with `access` `write` may write to, besides what it delivers. It is a list of 1 to 16
items. A run that has none leaves the member out: absent means none, and an empty list is
refused, so there is one way to say none. Each item has `collection`, `write_path` and
`why`, all required, `ref`, required unless `why` is `grouped`, and `base_ref`, optional.
`$defs/change_request` in `documents.schema.json` has the rules of an item of `why`
`grouped`.

| Member | |
|---|---|
| `collection` | the ref of the collection that has the change request, with the rule of `target.collection` |
| `ref` | the change request's ref in that collection, 1 to 200 characters, the `ref` that a change in `POST /v1/changes-seen` and the `change_ref` of a work item event have. |
| `write_path` | the path inside the collection where the run writes to update the change request, with the rule of `$defs.write_path` in the integration contract's `definitions.schema.json`: 1 to 255 characters (code points), with no control character, no U+2028 or U+2029, and no format character other than U+200C and U+200D. Qory Apiary takes it from the `write_path` of the change in changes seen. For a pull request it is the head branch. |
| `why` | `source` when the work item came from this change request, `named` when a member named it for this run, `grouped` when the run's subject groups the work item whose place this is |
| `base_ref` | optional: the ref that the change request merges into, with the rule of `write_path`. Qory Apiary takes it from the `base_ref` of the change in changes seen, and leaves it out when the change has none. For a pull request it is the branch that the pull request targets. qory merges the base into the change request before session 1 and after sessions, as `base_held` describes. When `base_ref` is absent, the base is the default of the collection. |

- Besides `write_place`, qory writes only to the `write_path` of a listed item. It opens or
  updates no `change_request` entry for it.
- No two items with a `ref` have the same `collection` and `ref`. An item with no `ref` has a
  `collection` and `write_path` that no other item has. The schema cannot check that: a reader
  calls `Documents.Check` after it decodes the documents, and refuses documents that break it.
  Qory Apiary writes no two such items.
- Qory Apiary lists `/change_requests` in `must_understand` whenever it sets
  `change_requests`. A qory that does not define the list refuses documents that list it, by
  the rule in [Members a reader does not define](#members-a-reader-does-not-define). The
  schema cannot check that Qory Apiary lists it.
- Qory Apiary lists `/change_requests/N/base_ref` in `must_understand` whenever it sets
  `base_ref` for item N, because a qory that does not define the member would merge the wrong
  base. The schema cannot check that.
- `must_understand` accepts `/change_requests`, `/change_requests/N`, and the members
  `collection`, `ref`, `write_path`, `why` and `base_ref` of an item, where N is the item's
  index.

An example, for a run that works on a pull request that a person opened: the pull request is
`#34` in the collection `R_1001`, its head branch is `shop-12-delivery-date`, and it targets
the branch `release-2`.

```json
"change_requests": [
  {
    "collection": "R_1001",
    "ref": "#34",
    "write_path": "shop-12-delivery-date",
    "why": "source",
    "base_ref": "release-2"
  }
],
"must_understand": ["/change_requests", "/change_requests/0/base_ref"]
```

## Processes and the place written

A work item can be in several processes at once. A process is one chain of stages in the
process file of the workspace. Each run is for one process and one stage, and the run
documents say which, what started the process, and which place the run writes.

| Member | |
|---|---|
| `process` | `id`, the process's id, `pr_` and 10 characters, and `stage`, the stage's id, `st_` and 10 characters. Each is made of 0-9 and a-z but i, l, o and u, such as `pr_6t2m9k4v0q` and `st_8w3k0q9t2v`. Qory Apiary sets it on every run that it starts for a stage of a process. |
| `trigger` | `take_in`, `event`, `feedback`, `process` or `member`, when a member of the workspace started the process. The set is open: a value that this contract does not list is valid. |
| `started_by` | `event`, the kind of the event, with `trigger` `event`. `run`, the `run_id` of the run whose result started the process, and `process`, that run's process id, both with `trigger` `process`. Qory Apiary sets no `started_by` with `take_in`, `feedback` and `member`. |
| `write_place` | the place that the run writes, with `collection`, `kind` and `ref`. `$defs/write_place` in `documents.schema.json` has its rules. |

- qory writes `process` and `started_by` to the run's log, and `process.stage` is the
  `stage` of each finding that the run raises. Qory Apiary does not list them in
  `must_understand`.
- A next-session answer may have `process`, `subject`, `trigger` and `started_by`. A session
  that the answer starts is for the same process and subject as the run, so Qory Apiary sends
  each equal to the run documents. Absent means the value of the run documents.

```json
"subject": {"kind": "work_item", "id": "wi_8Kx2mQ4vT9"},
"trigger": "process",
"process": {"id": "pr_6t2m9k4v0q", "stage": "st_8w3k0q9t2v"},
"started_by": {"run": "0192f0c1-7d4e-7a2b-8c3d-4e5f6a7b8c9d", "process": "pr_3h7d2n5r9s"},
"write_place": {"collection": "R_1001", "kind": "work_branch", "ref": "qory/wi_8Kx2mQ4vT9"},
"must_understand": ["/write_place"]
```

## The work item of a next session

For a run whose subject is a work item, `inputs.work_item.id` of each next-session answer
that has a next session is the id of that work item. qory stops the run and asks the person
to report the run to their Qory Apiary admin, when the answer has another id or has no
`inputs.work_item`.

## Members a reader does not define

A reader ignores a member that the schema of a document does not define, at any depth.
The rule covers the run documents, the next-session answer, the next-session request and
the three findings documents `findings`, `findings-post` and `findings-post-answer`. The
findings refusal has no `must_understand`.
It applies at the top level, and in `subject`, `build`, `run_settings`, `process`,
`started_by`, `write_place`, each entry of `deliver` and each item of `change_requests` of the
run documents, in `process`, `subject` and `started_by` of the next-session answer, in each
entry of `change_requests` of the next-session request, and in `harness`, `model_choice` and
each other object inside them.

- `must_understand` lists the members that the reader must understand. Each is a JSON
  Pointer ([RFC 6901](https://www.rfc-editor.org/rfc/rfc6901)) counted from the document,
  such as `/run_settings/runtime` or `/subject/kind`. Write a pointer once.
- A reader refuses a document whose `must_understand` lists a pointer to a member that
  it does not define. The schema accepts a pointer to a member that the schema defines.
- Another schema defines the members below `inputs`, below `type_settings` and below
  `harness.harness.extensions`. The schema accepts any pointer there. No Go reader
  refuses a pointer such as `/inputs/zz` or `/type_settings/zz`, because both are free
  maps of the run.
- Qory Apiary refuses a request whose `must_understand` lists a pointer that it does not
  define, with 400 `invalid_request`. A batch's `dev.qory.run.exited` can have an outcome
  whose `must_understand` lists a pointer that the outcome schema does not define.
  Qory Apiary answers that batch with `400 invalid_request`, as Forager defines for a body
  its contract refuses. This contract defines no body for that refusal.
- The outcome has the members `state`, `reason`, `exit_code`, `outputs` and `fault` of
  Forager's `dev.qory.run.exited`. `outputs` is valid only with the reason
  `outputs_invalid`. A reader of the data of that event ignores a member that Forager's
  schema does not define, unless the data's `must_understand` lists it. The outcome schema
  accepts a member that it does not define. Qory Apiary reads `state`, `reason`,
  `exit_code`, `outputs` and `fault` from the event.
- A reader refuses a bad value of a member that it defines.
- `minProperties` counts members, defined or not. A harness selection with only an
  undefined member reads as empty. `exclude: {"zz": 1}` leaves nothing out. `only: {"zz": 1}`
  takes nothing, because `only` leaves out everything it does not list.
  Go writes such a selection back as `{}`, which the schema refuses, because
  `minProperties` is 1.

Examples:

- A run document has a top-level member that an older qory does not define. The older
  qory ignores the member and runs as before.
- A run document has `/subject/language`, a member of the `subject` that an older machine
  does not define. The older machine ignores it.
- The run document lists `/subject/language` in `must_understand`. The older qory refuses
  the run documents, and the run ends with `run_documents_invalid`.

Qory Apiary's tests check its documents against a closed copy of the schema. The closed
copy refuses a member that the schema does not define, so a misspelled member fails the
test. It covers each object of the schema and of the integration contract that it reaches
by reference. `contracts.CompileRunClosed` returns the closed copy of
`documents.schema.json`, `findings.schema.json`, `findings-post.schema.json`,
`findings-post-answer.schema.json`, `next-session-answer.schema.json`,
`next-session-request.schema.json` or `outcome.schema.json`.

`contracts.CheckMustUnderstand` applies the rule to a document that a reader decodes into
a Go type. It resolves each pointer through the `json` tags of the type.

## Next-session refusals

`next-session-refusal.schema.json` has nine codes. An unsigned 401 or 415 from Qory
Apiary is outside them, because the gateway always signs its requests and sends JSON.

`session_mismatch` (409) covers a `session` lower than the newest session that the run
reported. It also covers a request with `session` 0 after the run reported a session,
unless that request repeats a session-0 request that was answered. Then it gets the answer
that was stored.

## A run that a member has

A member can work on a stage in a program on the member's computer, such as Claude Code. qory
then gets the run and its documents from `POST /v1/work-items/take` of the
[member contract](../../member/v1/README.md), not with a run code. The run has no machine, no
gateway and no time limit. The rules of this contract hold for it, except where this section
says otherwise.

qory sends the calls of the run to Qory Apiary, signed with the member key as take is, at the
addresses and with the bodies of a run on a machine, except `commits` of `pushed-commits`:

- `GET /v1/runs/<run_id>/work-item`, `artifacts`,
  `artifacts/<version_id>/files/<filename>` and `findings`;
- `POST /v1/runs/<run_id>/artifacts`, `verdict`, `pushed-commits`, `findings` and
  `next-session`. `pushed-commits` is for a target whose changes are commits, such as a
  repository.

No other call of a run applies.

- **Query.** Every call has the query `session=<n>`, the number of the session, which the
  gateway adds for a run on a machine. The first session has the `session` of the answer to
  take, and qory adds 1 for each later session. A call before the first session of the run has
  `session=0`. A `POST` also has `time=<seconds>`, the Unix time in whole seconds, because
  these bodies have no `time`: `?session=3&time=1798452000`. The signature covers the query.
  The same request sent again gets `401`, so a repeat needs a new `time`. A `time` more than
  300 seconds from Qory Apiary's clock, either way, gets an unsigned `401`. A `POST` with no
  `time` gets `400` `invalid_request`.
- **`commits`.** An entry of the body of `pushed-commits` may have `commits`: the newest
  commits of this push to that place, 1 to 20, in git's order, a parent before its child, so
  `time` does not always rise. The last one is `commit` of the entry, which stays required.
  Commits that came in with the base branch are left out, and the merge commit that brought
  them in is there. A run on a machine does not send `commits`. Each item has:
  - `commit`, in the form of `commit` of the entry;
  - `subject`, the first line of the commit's message, 0 to 200 characters on one line, cut by
    qory and with keys masked. It is untrusted text from the repository: show it as data;
  - `time`, the commit's committer time, RFC 3339 in UTC with whole seconds.
- **A lost answer.** qory may send `next-session` and `pushed-commits` again, with a new
  `time`, and a repeat changes nothing. While the run is live, a repeat of `pushed-commits`
  gets the same answer, and so does a repeat of `next-session` for the newest session of the
  run. Otherwise the answer is `409`: `run_ended`, or for `next-session` also
  `session_mismatch`. qory sends `artifacts`, `verdict` and `findings` once.
- **`401` `unauthorized`,** unsigned: also for a member key that no log-in from the terminal
  made.
- **`404` `not_found`:** also for a run on a machine, a run of another member, and a run of a
  workspace that the member may no longer work in. A gateway's access key gets it on every
  call but the end for a run that a member has.
- **`409` `run_ended`:** only for a `POST`: the run ended, also when another member freed the
  work item. As on a machine, `POST findings` gets `404` `not_found` in its place.
- **Absent members.** A next-session answer has no `time_limit_minutes`, `model_choice` or
  `model_provider_credential_name`: the session runs on the member's program and model. A
  refusal has no `from`. For a run on a machine, `time_limit_minutes` and `from` are required,
  which the schemas cannot check.

### The end of the run

qory sends `POST /v1/runs/<run_id>/end`, with the same query, whose `session` is the number of
the last session, and `outcome.schema.json` as the body. The call takes the place of
`dev.qory.run.exited`, and the stage steps as after that event. qory sends it also after a
next-session answer with `next` `end`. qory leaves out `exit_code`, because it does not start
the program, and sends none of Forager's reserved reasons.

The body is `{}` in one case: `next_session` of the answer to take has `next` `end`, and the
computer has no state of the run, because the member went on at another computer. Qory Apiary
then uses the `state` and `reason` of the run's last next-session request, and `succeeded`
when that request had `session` 0. When the run's last next-session answer was not `end`, `{}`
gets `400` `invalid_request` and changes nothing.

- `204`: the run has ended. The same end again, with the same `state`, `reason` and
  `exit_code`, gets `204` too. So does a repeat of `{}`, when the run ended with the `state`
  and `reason` that Qory Apiary used for it.
- `409` `run_ended`: the run ended in another way before.
- `401` and `404`, as for the other calls. Any key but a member key gets `401`.

## Findings

A finding is one problem that a reviewer, a check, a criterion, a scenario or a hook
raised about a target of the run's work item. Qory Apiary keeps the findings and mints
their ids. qory reads them with `GET /v1/runs/<id>/findings` and writes them with
`POST /v1/runs/<id>/findings`.

- A finding has a `state`: `open`, `fixed`, `dismissed` or `accepted`. Its `stage` is the
  id of the stage that owns it, the `stage` of `process` in the run documents. Only an open
  finding with `severity` `blocking` refuses the verdict `passed` of its stage, and only
  while no later entry of the stage's sequence would run. A finding of another stage, and a
  `non-blocking` finding, never does.
- An event is one line of the history of a finding. Events are only added. The `round` of
  an event is the `stage_round` of the work item when the event was written, and the
  `stage` is the stage that counts the round.
- qory writes `raised`, `repeated`, `replied_fixed`, `replied_disputed`, `closed_fixed`,
  `closed_dismissed` and `repeated_after_person_close`, and `reopened` when a reviewer
  repeats a finding that a run closed or a check fails again after `closed_fixed`. A person writes `dismissed_by_person`, `accepted`,
  `sent_back` and `reopened`. The run API does not write a person's events. Each event of
  a POST has `by`: the agent or the workflow of the session whose report the event comes from,
  such as `code-reviewer` or `implement-plan`, or the name of the check, such as
  `suite`. For a criterion, `by` is
  `locked-checks`, and for a scenario it is `demo-evidence`. Qory Apiary copies `by` to
  the `name` of the actor of the event that it writes. The actor of a person has no
  `name`.
- A finding that a person closed with `dismissed_by_person` or `accepted` cannot be
  reopened through the run API. A run that repeats it adds `repeated_after_person_close`,
  and the finding stays closed. `sent_back` keeps a finding open.
- A take in is one start of the work item in Qory Apiary. Taking the work item in again
  starts a new take in, and `findings` and `bases` are those of the current one.
- The work item snapshot is the answer to `GET /v1/runs/<id>/work-item`: the work item as
  the run reads it. This contract has no schema for the snapshot. Its `work_item` has
  `take_in`, an object with one member, `number`: the number of the take in that the work
  item is in when the run reads the snapshot, an integer from 1. Qory Apiary writes `take_in` on
  every read of the snapshot, and qory reads it. `take_in` is an object, so that a later
  member, such as an id, can be added without a breaking change.
- The base of a target is the commit where the work branch of the take in was cut from the
  target's history. A take in that continues the branch of an earlier take in keeps that
  branch's cut, so the review after Verify shows what the branch adds that the target does
  not yet have, both take ins included. Qory Apiary stores it for each take in and each
  target and name from the first POST that has it. The same base again is accepted and
  changes nothing. A next-session request that reports `base` `merged` with a
  `base_version` replaces the stored base of the working folder, the entry with no `name`.
  The next item says the other folders. A POST with any other base that differs from the
  stored base is refused with 409 `base_changed`. A target with no earlier version has no
  entry in `bases`.
- A change request in a folder other than the working folder `.` has a base in `bases`:
  an entry with the same `target` and a `name`, the folder's name as qory gives it in the
  `qory.change_requests` member of the run's inputs (1 to 64 characters, lower-case
  letters, digits and `-`, not starting with `-`). An entry for the working folder has no
  `name`. No two entries have the same `target` and `name`. A `base_version`
  of an entry of `change_requests` in a next-session request replaces the stored base of the
  entry with that `name`, and the `base_version` of the request replaces the one that has
  no `name`. A writer lists `/bases/N/name` in `must_understand` whenever it sets `name`
  for entry N, so a reader that does not define it refuses the document instead of
  merging the bases of two folders. The schema cannot check that a writer lists it. For
  two folders of one repository:

  ```json
  "bases": [
    {
      "target": {"collection": "R_1001", "address": {"system": "code.example.com", "path": "acme/shop"}},
      "base": "0123456789abcdef0123456789abcdef01234567"
    },
    {
      "target": {"collection": "R_1001", "address": {"system": "code.example.com", "path": "acme/shop"}},
      "name": "r-1001-34-5d41402a",
      "base": "fedcba9876543210fedcba9876543210fedcba98"
    }
  ]
  ```
- `events` may be empty only when `bases` has at least one entry. For such a POST, Qory
  Apiary stores the bases and writes no event. A POST with no event and no base is
  invalid, and Qory Apiary refuses it with 400 `invalid_request`, with `bases` in `names`:
  add a base.

`POST` answers with `findings-post-answer.schema.json`. For a POST with no event,
`created` is empty. A stage with no open blocking finding has the count 0 in
`open_blocking`, or is not listed. After a review round or a check, qory sends the verdict
`passed` only then.

### Findings refusals

`findings-refusal.schema.json` has four codes: `invalid_request` (400, with `names`),
`not_found` (404), `base_changed` (409) and `open_blocking_findings` (409). The other
members are as in Forager's link refusal. Qory Apiary answers a verdict `passed` of a stage
with `open_blocking_findings` while the stage owns an open blocking finding and no later
entry of its sequence would run, at `POST /v1/runs/<id>/verdict`. `stage` is the stage, and
`findings` has the ids of up to 50 of the findings, and `message` is required. A verdict
`changes-requested` or `escalate` is not refused for this cause. The `message` has two
lines. The first line has the stage id, then the name of the stage in brackets: the
findings do not hold the name, and Qory Apiary adds it from the process file. For two ids,
they are:

```
Send changes-requested in place of passed: st_8w3k0q9t2v (build) has 2 open blocking findings.
  The open blocking findings are f1, f2.
```

For one id, they are:

```
Send changes-requested in place of passed: st_8w3k0q9t2v (build) has 1 open blocking finding.
  The open blocking finding is f1.
```

The schema cannot check that no two events of a batch have the same `ref`, that no two
findings have the same id, that no list of bases repeats a target and name, or that no list
of created ids or stages repeats an entry. `FindingsPost.Check`, `Findings.Check` and
`FindingsPostAnswer.Check` check them.
