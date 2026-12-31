# Changelog

Every release of Qory Apiary, newest first, in the shape of
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). The version numbers follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html); before 1.0 a minor release may
change what an existing installation does, and says so under Upgrading. A section whose
migrations change an existing database says what they do under Migrations, so a
self-hoster knows what a restart does before doing it (the Upgrading guide,
`guides/upgrading.md`).

## [Unreleased]

### Added

<!-- feature: factory -->
- An adapter can keep the keys of each organisation that connected it in Qory Apiary, such
  as an API key, encrypted under the organisation's data key. Only the adapter reads them.
  They are deleted when the connection ends, or an hour after they came if no account is
  connected with them.
- The page of such an integration has the account, and **Change keys** and **Uninstall…**
  for owners and admins. It says "Connecting…" until the account is there.
- An adapter of a connected application (the role `application_adapter` of its description)
  shows in Integrations and in none of the lists of work.
- The connect pass has the organisation's name, so an adapter's page can say who connects.
  `GET /v1/grants` has the organisation's id of each grant.
- A new guide for instance admins, Connect GitHub (`guides/github.md`), shows how to set up
  the GitHub adapter and choose the repositories of a workspace.
<!-- /feature -->
<!-- feature: factory, secrets -->
- **Model** has "Claude Opus (latest)" and the same for every model family of a provider: a
  run uses the newest model of the family when it starts, and every session of the run keeps
  it. A family has this choice once its newest model is clear. If the provider refuses the
  newest model, the run ends with that error.
- Qory Apiary reads the models of each provider from `https://models.dev/api.json` once a
  day. Without that access it keeps the list it has. Allow the server outbound HTTPS to
  `models.dev:443`.
<!-- /feature -->
- The **Model** lists of Anthropic, Claude subscription and OpenRouter have Claude Opus
  5.6 and Claude Sonnet 5.6. Anthropic and Claude subscription have their **Effort** too.
- A mockup of pages has **Show clickable areas**, on when the page opens: every link and
  button that leads to a screen has a ring that shows on any colour and pulses, and stands
  still with reduced motion.
- A mockup's screens are listed beside the frame, with "5 screens · 2 of 5 seen", a check
  mark on each one you opened and a mark on the screen shown. Each new version starts
  unseen.
- A mockup has **Full screen**: the list of the screens and the frame fill the browser's
  window. Escape or **Leave full screen** leaves.
- The inputs of every run of a stage have `highlight`, Qory Apiary's highlight colour,
  for the click rings of the demo films a run records.
<!-- feature: factory, workflow_model -->
- A run of a process that starts on failed checks gets the name and the log of each failed
  check, where the adapter sends them. When another check of the same commit fails, the
  adapter sends the whole list again, and the run reads the new list.
- A run reads the checks of its work item's open change requests in `change_requests` of
  `GET work-item`: the version they ran on, whether they passed, failed or still run, and
  the names of the checks that passed or failed. An adapter reports checks that passed with
  the event `change.checks_passed`, which starts no run.
- Each commit and other reference of a change, on a stage's tab and a run's page, links to
  its page where the integration has a link template for its system. The target of the
  change stays text. An integration's `links` are read at its next start.
- Verify shows one film and one list: each acceptance criterion with its state, those
  that are not met first, and **Watch at 1:12**, which plays the film from the moment that
  shows it. The line under the film names the current step. A criterion only a person can
  judge reads "Yours to judge", and one that is not met or not in the film has a sentence.
  A work item in several repositories has a film and a list for each, and one film plays at
  a time. **Picture** opens the picture that shows a criterion. A result from before this
  release has the list, with **Watch** or **Picture** to the page of each file.
- A criterion that a demo showed only with a stand-in for an outside system reads "Met with
  a stand-in" on Verify, with "Not tested with the real payment service." in its row. The
  verification names the systems in `stand_ins` of the criterion's row.
- At a gate you read on the stage's tab and decide in the card. The tab starts with what
  changed since you last looked, **Look at this before you accept the work** ("before you
  merge" in a software workspace) with "Sensitive areas: <names>" and links to the changed
  criteria, **What Qory changed** and **Findings left unfixed**. Then come the outputs,
  each with its version and how its check went. On another tab, the card links to the
  first of them.
- The card has the field of your comment, **Approve** and **Send** first, and under them
  the links to the questions and your comments, the newest first. In a window under 1007
  px they are a bar at the bottom of the window, with the comments folded, and **Details**
  is under the tab. **Details** has the work item's track.
- A change that the destination refused, did not answer or did not permit is sent again
  on each periodic check of its integration, for 24 hours from its first failure. So is a
  change written again because its work item was handed over for review. Its row on
  Verify's gate reads "pull request v1 · not delivered yet" meanwhile, and "pull request
  v1 · not delivered" after that. Its Delivered row reads "Not delivered yet" while a
  change the destination did not answer is sent again, and "Not delivered yet.
  Give <integration> write access to <target>." while one it did not permit is.
- An adapter gets the outcome of an approved verification with the change request:
  each acceptance criterion with its result and proof, the sensitive areas, and what to
  look at. It gets the change request again when the outcome changes.
- Each link in a pull request's comment opens Verify at its criterion and plays the film
  from its moment, with several repositories the film of the pull request's repository.
- Verify shows a criterion's observed line on the lines it was written with.
- You comment on a stage's outputs where you read them: click a sentence, a criterion's
  comment button, the comment button of an output, or, with **Comment** on, a place in a
  mockup. The card at the right lists your comments by number, and a click on one shows its
  place. **Send** sends them all together, with what you typed and did not add or save.
  Until then you can change or delete them, they stay after a reload, and only you see
  them.
- When a stage is finished but for its questions and you may approve it, pick the recommended
  option of each question and **Approve** takes the place of **Send**: it saves your answers,
  approves the stage and starts the next one at once. With another option, a note or a
  comment, **Send** runs the stage again, as before.
- The menu in **Comment on Verify** puts a comment on the film, on one picture or on the
  pull request.
- A comment on a locked acceptance criterion has **Let the run change AC-4**. The next run
  changes only the criteria you ticked or asked to change in your comments. The card of a
  gate whose tab does not show the criteria, such as Release's, links them: **Acceptance
  criteria**.
- A run reads in `run.can_return` whether `changes-requested` from its current workflow
  returns the work item to a stage or, once the limit is reached, stops it for a person.
- A run reads in `verdicts` each workflow's newest verdict that counts, without its
  points, beside `verdict`, the newest of all that count.
<!-- /feature -->

<!-- feature: secrets -->
- You log in from the terminal of a computer with `qory apiary login <address>`, with your
  password or with a code sent to your email. `qory` then acts as you there. The computer
  makes a key and sends Qory Apiary only its public half.
- Your account page has **Computers**: the command, and each computer you logged in from,
  with when you logged in, when it was last used, and **Log out…**. You have at most 20
  computers. A computer is logged out when you log it out, when you change or reset your
  password, and when your account is suspended or deleted. The audit log records each
  log-in and each log-out.
- An instance admin logs out all of a person's computers from **Instance settings ›
  Accounts**, with **Log out computers…** in the account's menu.
- A computer you logged in from sets and removes variables and secrets as you:
  `POST /v1/variables/<name>?scope=example-org/example` and `…/<name>/unset?scope=…`.
- A target's **Secrets and variables** tab has the Secrets view too: the target's secrets,
  with New secret and their changes as pages, as on the workspace's page.
- The workspace's and the organisation's secrets have a lock, as their variables do:
  **Lock** and **Unlock** in a secret's menu, a Lock column and a Lock filter.
<!-- /feature -->
- A run whose agent stopped for missing variables reads which to add, from the verdict's
  `variables`: "Add SITE_URL to example/site's variables.", the target linked to a new
  tab of the target's page that adds, changes and deletes the target's variables. The
  stage goes on by itself once the agent gets each
  name: the run that continues it waits in the queue with the same line.
- A long step output on the run page shows its first lines too, with the number of lines
  hidden between. Show all opens the step's whole output as plain text.
- A run page names the start of the app container between sessions, with the pulls of
  its images, Start the app. A failed one no longer shows as a failed preparation.
- A run's diagnostics name the versions of qory and Forager it ran, as `qory_version` and
  `forager_version` of `run`.
- A run's diagnostics name the variables a waiting run still needs, in
  `queue.waits_for_variables`, the run it continues, in `queue.continues`, and the run's
  target as a scope of `GET /v1/variables`, in `run.target.scope`. When a run has no target
  recorded, such as a queued run, `run.target` (its collection and scope) comes from the
  target it was queued for.
- A run's diagnostics list the versions the run stored, in `outputs`, oldest first and
  without withdrawn versions: each with its `id`, its `type`, and how far its `delivery`
  went (`sent`, `delivered` or `failed`, absent when Qory Apiary has not tried to send
  it). A failed delivery has its `reason`, and its `detail` where there is one.
  `run.target.change_kinds` lists the kinds of change that the target's adapter lists.

<!-- feature: workflow_model -->
- A stage that stops after a later stage returned the work item to it lists, under the
  points, the open blocking findings that sent it back, each with the name of that stage.
  Findings that the stage answered as fixed are not listed: the later stage checks them.
  **Go on to** and **Accept as it is** accept the listed ones too, and no other finding of
  that stage, so they do not return the work item again.
- A stage that runs again because a later stage returned the work item to it says so on its
  tab: "Build is running again, sent back by Verify.", and below it the blocking findings
  that sent it back, or the points of the verdict where the run stored no finding. The
  later stage's tab says "Verify sent it back to Build." until that stage runs again, and
  the page of the run that returned the work item says "Sent back to Build." with what the
  run found.
- At the gate of every stage after the first, a work item's **More** menu has
  **Move back…**, which moves the work item back to an earlier stage, with a note, for a
  member who may decide at the gate.
- A process entry can turn off the full suite with `full_suite: false`, in a loop too,
  for a workflow whose checks fail by design.
- A process file can be `qory.process/v2`: it holds several processes, in rank order, each
  with its id, what starts it, its stages and what its result starts next. Qory Apiary
  reads, stores and exports such a file as read, and checks it against qory's schema of
  `process.yaml` at `6796ee1c`. A v1 file reads as one process that starts at take in. A
  run's `process.id` is the id of the process that has its stage.
- Qory Apiary keeps where a work item is in its process.
- A work item can be in several processes of a `qory.process/v2` file at once. Take in
  starts the process that starts at take in, at the stage its picker chooses, and taking
  a ticket in again brings back its done work item there. Each other process starts on
  the start that the file gives it: an event starts each process it names, once the work
  item is taken in, feedback from a person starts a process that starts on feedback, a
  member starts one that allows it, and a process's result starts the process its `then`
  names. After
  `chain_limit` such starts in a row (5 unless set), the work item asks "Fix failed
  checks started 5 runs in a row.", and Continue starts the next one. Each process runs
  its stages, gates, loops and rounds, with its runs and its questions, apart from the
  others, while the taken-in process stays where it is; a run of it that stops asks a
  person. A start of a process joins a run of that process that goes on, at its next
  session; a start of another process gets a separate run, and a conflict with the base
  gets a run of the process that starts on one. Runs that write one place go one after
  another: the run that resolves a conflict first, then the process that comes first in
  the file. A process's `then` moves a process the
  work item is in to the stage it names, such as Analyze feedback's `changes-requested`
  sending Deliver back to Build, and never forward. Build's next runs read the verdict
  that sent it back where that has a `go_back` point, such as from Resolve conflicts, and
  failed checks start no run until Build pushed. A member's Start a run on a comment that
  joins a run says "It joins Run 12.". A run's documents have its `trigger` and `started_by`. When
  the taken-in process ends at its last stage, or a work item is closed, its other
  processes end with it: their waiting runs end, a running run's end changes nothing,
  and their questions no longer ask.
- The Work items board shows a line under a work item's row for each of its other running
  processes. With a `qory.process/v2` file, the board, the stage page and the start panel
  show the stages of the process that starts at take in.
- A work item's page shows the same line under its header for each of its other running
  processes, such as "Fix failed checks · Running".
- At a gate, a track's `hint` and Explore's reason are behind an icon; a track needs a
  `description` of at most 80 characters. A document shows a target's name, not its id.
<!-- /feature -->

<!-- feature: factory -->
- A work item can group others: **Add work item** on Details of a work item in no group
  links one, and Details shows a group's work items and the group a work item is in. A
  group run that writes lists each grouped work item's place in `change_requests`, with
  `why` `grouped`, locks it and may push there. `pushed_commits` of `GET work-item` of a grouped
  work item also lists what its group's runs pushed to its place.
<!-- /feature -->

- A run's documents have `process`, the process and the stage the run is for, and every run
  of a work item with a target has `write_place`, the place it writes, which
  `must_understand` lists. The workspace type sets the place's kind and ref: in a software
  factory a branch whose name starts with `qory/`, and a write run's push credential
  allows that branch and the branches of its change requests alone. A run that a member
  starts from a work item's "..." menu has the trigger `member`, and every run with access
  `write` at a stage has `shared_run`. The run, provisioner, diagnostics, explore and
  integration contracts are copies of integrations main at `36ff3431`.

<!-- feature: workflow_model -->
- A run can name one change request that no run opened, which a member chose for it. Its
  documents list the change request in `change_requests`, with `why` `named`, and the run
  may push to its `write_path`, also in a collection of the workspace that is not the
  run's target: that collection then has the credentials `work-2` and `push-2` in that
  run. A claim ends the run `change_request_unwritable` where it may not write there,
  such as once the change request is closed, and the page says "Qory can't change this
  pull request.", with the integration's word. A run that continues a paused run names
  the same change request, and no other run does. No page starts such a run yet.
- In a run that names a change request, that change request's open events count as events
  of that run: each starts the session of the process that starts on its kind, and a
  session that passes handles them. The run starts with the process of its first open
  event in the order of the file's processes, or with the `feedback: new` one when none is
  open. A failing base of its collection holds the run as it holds a run of the work
  item's change request. The run moves no work item: a `changes-requested` from it returns
  nothing, also once a person answers its question. Outside that run, the change request's
  events start nothing, for every work item that links it.
- A next-session request whose `change_requests` has an entry with `base` `conflicted`
  starts the session of the process that starts on `change.conflicted`, as a `conflicted`
  working folder does, and counts for its round limit.
- A member who may decide at a work item's stage starts a process of a `qory.process/v2`
  file that allows it from the work item's More menu, by the process's name, such as
  "Run Fix failed checks". With no run of the work item going on, the spend dialog asks
  first. A run of that process that goes on starts it after its current session; else a
  run of that process starts for it. The start counts as a person's act for the round
  limit. It stays open, its item off, reading "Queued" while its run waits, nothing
  while its session runs, else "Starts next.", until a session of the process that began
  after it ends, the run started for it ends, the work item's run fails or is cancelled,
  or the work item ends; nothing runs it again. There is no item on an ended work item,
  while an escalation or questions wait, or while a member's cancel of a run winds down.
  An adapter's event of kind `member.start` is refused as a kind it does not list.
<!-- /feature -->
- A base in `POST findings` of the run API may have `name`, the folder of a change request
  other than the working folder: a target has one base for each name, each written once.
  Qory Apiary takes a base with a name only where it is the name qory gives the folder
  of a change request that the run's documents list, with that change request's
  collection as its target, and refuses two bases with one target and name. `GET
  findings` returns each base of the run's folders, a named one with its `name`, and
  lists `/bases/<i>/name` in `must_understand`; a base stored for a change request the
  run does not list is not listed.
- A next-session request can have `change_requests`, what the merge did in each other
  folder. Qory Apiary reads it and refuses two entries with one name. A request, or an
  entry, with `base` `merged` and a `base_version` replaces the stored base of the
  findings of its folder: the request's the base with no name, an entry's the base with
  its name on the target of the change request that the run lists with that folder. A
  folder with no stored base gets the version as its base; one with that base stored
  writes nothing.
- The run page shows the commit and merge steps around each session.
- A run's diagnostics list the model keys the run was given, in `run.model_keys`: each
  key's credential name, as the run's events have it, and whether it is the default,
  with the provider's name and the label a person gave the key. The provider's name
  stays after its key is deleted. A person's copy has the name and the label only for a
  provider of the run's organisation. Qory Apiary writes no part of a key's value into
  the list.
- Qory Apiary keeps each `dev.qory.run.egress_ended` a run's gateway sends, the bytes
  each way and the time of one connection, and a run's diagnostics list it among the
  events. A connection with no end has unknown bytes, never zero. Each run keeps the
  version of qory that opened it, `qory_version` of its `dev.qory.run.started`. A step
  that began before its event was written, such as the start of the machine, keeps the
  start Forager gives it in `started_at`, on the run page and in the diagnostics.
<!-- feature: workflow_model -->
- Workspace settings › Workflows reads a `qory.process/v1` file as v2: one process,
  Deliver, with its stages, which starts at take in. Any Save stores v2. Instance
  settings › Workspace types reads a type's v1 file the same way, and saves v2.
- The documents of every run of a work item that has a change request have `shared_run`
  true, at any stage but Explore, and so do those of every run of a stage that its process
  marks with `shared_run: true`. Such a run may send the next-session request before its
  first session, with `session` 0: the answer is the session the claim recorded, with the
  workflow of the documents, and a repeat gets the same answer. At a stage without
  `shared_run: true`, the run still runs one workflow entry, and the stage's next entry
  gets its run as before. Qory Apiary keeps `draft_version`, `base` and `base_version` of
  each next-session request with the session. It refuses a `base_version` that the base of
  the findings could not store, with `400` `invalid_request`. A run that sends none of
  this works as before. The migrations add three columns to `shared_run_sessions` and let
  its `sequence` and `forager_session` be 0 for the stored answer (20261209120000), and
  add `artifact_versions.draft_version`, which a session's verdict fills (20261209120500).
  They change no row. Rolled back, the first deletes the stored answers and the rows of
  the runs of a stage without `shared_run: true`, so each such run is read by its end
  again.
- `GET work-item` of the run API reports more about a change request. `verdict` has
  `workflow`, the workflow whose session pushed the verdict, and `draft_version`, the
  version of the change request that the session worked on, each left out where the
  verdict has none. A verdict of a session of a process that starts besides at take in is
  never the `verdict`. `notes` ends with one note of kind `event` for each open
  `change.conflicted`, `change.out_of_date` and `change.checks_failed` event of the work
  item's open change requests, and for each open event of another kind that a process of a
  `qory.process/v2` file starts on; a `change.review_commented` event has none.
  `docs/contract/run-api.md` has the shape of the note.
- A run of a process that starts besides at take in runs that process. At each
  next-session request, the process gets a session where it has an open fact that no
  session handled: an open event of its kind on the change request, a merge of the base
  that stopped on conflicts, or a member's note. Its end steps nothing, and its verdict
  is none of the stage's. `passed` marks the fact as handled. `changes-requested` on a
  member's note adds no entry to the `inputs` of `GET work-item`. A person must act where
  no process can take a run's conflict, where a process reached its `round_limit`,
  counted over the runs of the take in since a person last acted, and where such a process
  escalates or asks questions: the run ends, and the work item waits. **Run another
  round** starts the work again; at a gate it runs the process alone, and the work item
  stays at its gate. The database migration adds a column to the runs of the queue.
- The gate of a stage waits for a run of the work item. While one waits for a machine or
  runs, **Approve** is off, and the gate says when it is on again: “You can approve when
  Run 69 ends. If you send comments now, Analyze feedback reads them in that run.”
  Where that run cannot read comments, **Send** is off too. A move forward is
  refused; a move back and **Close work item** work as before. With no run going on, and a
  process that starts on `feedback` whose start holds, **Send** with comments starts a run of
  that process and the work item stays at its gate, where it started the stage again or
  returned the work item before. A run that still waits for a machine ends when its work
  item leaves the run's stage. Comments that no session read when the run ended start such
  a run. **Approve** also covers the changes that processes that start besides at take in
  made in the stage, and the gate lists those made since the reader last saw it asking,
  under “Changed since you last looked”, with a link to each new version; a reader who
  never saw it asking gets those since the last approval, under “Changed since Verify was
  last approved” unless they gave it.
- An adapter's event starts a run of the process that starts on its kind: when it opens on
  an open change request that a run opened and no run of the work item goes on, or at that
  run's end. A run that fails does not start again for an event that was open when it
  started.
- A member's **Run another round** on a comment from outside, an adapter's
  `change.review_commented` event on a change request of the work item, makes the comment
  a note of kind `comment` for the next run, with its author's name in the other system.
  The note goes where comments sent at a gate go: to the run that goes on, at its
  next session; to a run of the process that starts on `feedback`; or, at a gate with no
  such process, to the stage. With an open escalation, the act is that escalation's **Run
  another round**. A second act on the comment, and an act while the stage waits for
  answers, are refused. The act starts the round count of the processes again.
- A comment from outside on a work item's change request shows in the work item's Thread,
  and counts beside the Thread's tab, with **Open on GitHub**, the integration's name. A
  member who may decide at the stage gets **Run another round** under it, with a line that
  says which stage or process reads the comment, or that nothing runs for the comment
  until then. The button is off while the stage waits for answers, or while a run that
  reads no note goes on, and the line says when it turns on. Once a member acted, the line
  says who did and which run reads the comment.
- The next run that reads feedback also reads each open comment on the work item's change
  requests that no member clicked, once. The comment starts no run by itself. A `comment`
  note in the run API has `acted_by`, the member who sent it to the run or null, and its
  `at` is the time Qory Apiary stored the comment.
- A comment from outside on a change request that no run opened and that is linked to a
  work item shows in the work item's Thread, and counts, with the change request in its
  head. A member who may decide at the stage gets **Start a run on #8** under it, asked in
  the spend dialog. The click starts one run of processes that start besides at take in
  that names the change request; only that run reads the comment. While a run of the work
  item goes on, the run starts once that run ends, or once a member resolves the
  escalation or answers the questions the stage then waits for, after the click's checks
  again. The clicks on one change request that wait go with one run, which reads them all.
  Where Qory can't change the change request, the reason shows in place of the button. A
  second click, also from another work item that links the change request, is refused.
  Once the run ended wanting changes, **Take in #8** leads to the change request's Take in
  page.
- While a `change.base_failed` event is open on the collection of a work item's change
  request, a run for an event waits, and its page says “Waiting for checks to pass on the
  base of acme/shop.” In a run that goes on, the processes that start on an event get no
  session. When the event clears, each work item with an open event and no run going on
  starts a run for it. **Send** at a gate starts the run that waits, to read the comments;
  its documents have `base_held` true. Such a run holds no gate: **Approve**, a move
  forward, and **Send** where no process reads the comments, end it.
- The newest verdict in `GET work-item` has `workflow`, the workflow whose session pushed
  it, `draft_version`, the version of the change request that the session worked on, as
  the request that reported the session's end had it, and `stage`, each where it has one.
- A run that qory closes with `next_session_failed` before its first session started
  reads “The run stopped: its first session did not start.”
<!-- /feature -->
<!-- feature: factory -->
- A stage of a process can have `hands_over: true`. From the first stage with it on, a
  work item's change request is handed over for people to review. Every `change_request`
  entry of an adapter's change feed has `handed_over`, `true` while the work item is at
  that stage or a later one, and `must_understand: ["/handed_over"]`. An approval that
  moves the work item into that stage sends `true`. When the value changes, for example
  after a move back before the stage, Qory Apiary writes the entry of the change request
  again with the new value, once the adapter has replied or reported a failure for the
  entry before it, and the work item's Activity gets "The change request is handed over
  for review" or "The change request is no longer handed over for review". A reply with
  no address keeps the address of the reply before it. When the entry is to be written
  again, the delivery fails with `target_removed` where the adapter is gone, or the work
  item's workspace has no live, connected collection of the adapter with the change
  request's target, for example after a take in again into another workspace; it fails
  with `invalid` where the entry breaks the contract. The adapter's failure report stays
  when the same update finds the target gone. The work item's stage changes all the
  same. The Activity filter has **Change request handover**. The process schema copy
  moves to qory `bedd06bccf`, which adds `hands_over` to a stage of a harness's process.
- An integration's description can list `event_kinds` in its source role: the kinds of
  work item event that its adapter sends. Qory Apiary accepts such a description, and
  refuses one that lists the same kind in two items. It reads the kinds, so a description
  whose `must_understand` lists `event_kinds` is accepted. The integration contract copy
  moves to integrations `25f0a6aed2`.
- An adapter reports that something changed, or ended, at a system it works with, with
  the signed `POST /v1/work-item-events` of the integrations contract. Qory Apiary keeps
  one record for each subject, kind and key, with the state `open` or `cleared`, the
  adapter's line and, for a comment on a change request, the comment. The subject is a
  change request, by a version's id with its target or by its collection and ref
  (`change_ref`), a work item taken in from the adapter, or one of the adapter's linked
  collections. The answers, in order: `400` `invalid_request` for a body that breaks the
  schema; `403` `forbidden` for a key without the new action `work_item_event.report`,
  which an adapter's key has; for a `collection_ref`, `409` `connection_ended`,
  `connection_suspended` or `collection_not_linked`; `400` `invalid_request` for a kind
  that the adapter's `event_kinds` does not list; else a signed `204`. The `204` changes
  nothing for a subject that Qory Apiary does not hold, a `change_ref` whose collection
  no workspace links, a change request or a work item of an organisation that is out of
  use or whose connection to the adapter ended, a repeat, an event older than the record,
  and a `cleared` event with no record. A `cleared` event of a subject with a record
  clears it, also once its collection is not linked or has no open item.
  `change.accepted` marks the change request accepted and `change.closed` marks it
  closed, and each clears its other open records;
  `change.closed` with `cleared` opens it again, once no close of it is open.
  `change.handed_over` sets what the adapter reported, handed over while any such record
  is open, and writes no entry. An adapter's kinds are stored at its next start; until
  then its events get `400`. `docs/contract-assumptions.md`, An adapter's work item
  events, has every answer.
- Qory Apiary can keep a change request that no run opened, and a work item's links to
  change requests. A row of
  `change_requests` has the origin `run` or `seen`: a seen row has no work item and no
  workspace, and has the ref, url, title, kind, linked addresses, addresses and texts
  that an adapter reported last. `change_request_links` has one row for each work item
  linked to a change request, with its evidence and the mark of a member's removal. A
  work item event with a `change_ref` of a seen change request keeps its record with no
  work item, and ends the change request or opens it again; it changes nothing while no
  workspace has the change request's collection, which is linked to the workspace or is
  the collection of one of its targets.
- An integration's description can have `change_nouns` in its source role: its words for
  a change request of each kind in `change_kinds`. Qory Apiary accepts such a
  description and refuses one with a key that `change_kinds` does not list.
- An integration's description can have `keys_unique` in its source role: whether the key
  of an item, such as SHOP-12, is unique among all the source's collections. Each start
  of an adapter stores it, true only for a source that reports items and has
  `keys_unique: true`. A description whose `must_understand` lists
  `/roles/source/keys_unique` is accepted.
- An adapter's work item event can have the kind `ticket.change_linked`: the ticket's
  system records a link between a work item and a change request. The event has `url`,
  the https address of the change request, `work_item_id` as its subject, and a `key` of
  64 lower-case hexadecimal characters. Qory Apiary answers `400` `invalid_request` for
  the kind without `url`, with another subject or with another form of `key`, and for
  `url` on any other kind. It keeps the record of the event with its `url`. A
  `must_understand` that lists `/url` is accepted.
- Qory Apiary links change requests to work items, by the integrations contract's rules.
  It links a work item when the ticket's system or the change request's system records
  the link, when the change request's text has the ticket's address, or when its title or
  one of its texts has the ticket's key, in a source with `keys_unique`. The strongest of
  these is kept. A link to an open work item goes once nothing gives evidence for it. A
  link to a finished work item, one that a member made and one that a member removed stay
  as they are, and an undo removes the links of the work item. The links are made again
  after an adapter's report of change requests, after a `ticket.change_linked` event and
  after a take in. A link starts no run.
- Qory Apiary answers an adapter's signed `POST /v1/changes-seen`, with which it reports
  the change requests of a collection, whether a run opened them or not. Qory Apiary
  keeps each one, and the newest report of one replaces the one before, with its
  `write_path`, `base_ref`, `author_name`, `created_at`, `body` and `body_format`, each
  removed by a report that has none. Nothing shows `base_ref` yet, and no key or
  address is looked for in `body`. A report changes no state, and a listing closes none. The access key needs
  `changes_seen.post`. The answers are `400` `invalid_request`; `401`; `403` `forbidden`;
  `409` `connection_ended`, `connection_suspended` or `collection_not_linked`, the last
  for a collection that is linked to no workspace and is no workspace's target; else a
  signed `204`. `docs/contract-assumptions.md`, The change requests an adapter reports,
  has every answer.
- A workspace has a **Change requests** page under Work, after the Backlog, for each
  person who may read its work items. It lists the open change requests of the
  workspace's collections, whether a run opened them or not, the newest first, with the
  work items each is linked to. It filters them by collection, by whether they are linked
  and by state, and it updates as they change. A change request that no run opened shows
  the newest comment on it while no work item is linked to it, and a member can link it to
  one by the work item's number. One that Qory Apiary cannot change says so.
- When a run's change request gets an address that a change request no run opened already
  has, the two become one: the run's takes the other's records and links, and keeps the
  more final state. Before, the run's change request got no address.
- Details on a work item's page lists the change requests that its runs opened and those
  that it is linked to, under **Change requests**, after the ticket. Only a change request
  whose adapter reported an address is listed. They are grouped by the place they were
  sent to, under its path or its collection's title, newest first, and accepted and closed
  ones stay. Each line has an icon for its state (open, handed over, has conflicts,
  accepted or closed), a link that opens the change request in a new tab, a mark while its
  checks run or fail, and a mark while it is behind its base. A hint on the line, and the
  link's words for a screen reader, say the same in words, such as "Open and handed over
  for review" and "Checks are running"; a software factory reads "Merged", "Closed without
  merging" and "base branch". A software factory shows git icons, and every other kind of
  workspace general ones. The line changes when the adapter reports a change, with no
  reload.
  Handed over is what Qory Apiary last wrote to the change request; for one that no run
  opened it is what the adapter reported.
- A member links a change request to a live work item by its address, with **Link a change
  request** in Details, and removes a link with **Remove link** in the "…" menu of its
  line. A change request that a run of the work item opened has no such menu. A removed link
  stays removed until a member links the change request again. Owners, admins and members
  have the new permission `work_item.link_change`, and each act is in Activity.
<!-- /feature -->
<!-- feature: factory, workflow_model -->
- **Take in** on a row of Change requests makes a work item of a change request that no
  run opened, with the `workflow_model` feature, for a member who may take an item in. Its
  page shows the change request, the newest open comment on it and **Instructions**. With
  no process that picks the start stage (`start_stage.picked_by`), the member picks the
  stage where the work starts under **Start at**; with one, the page names its workflow
  by the `name` its stack declares, else by its id. Take in writes the change request's title and
  text as the work item's first `change-description`, takes the comment with it, and
  starts that process's run, or the stage picked. It writes nothing for a change request that
  is no longer open, one taken in already, or one Qory Apiary cannot change, and says why.
  A row that a work item holds shows that work item and no Take in. A member's Close lets
  it be taken in again, as the same work item.
- Until it is in a stage, a work item taken in from a change request lists its stages
  none reached, has no Explore, and shows its start run on the rail. Its status reads
  Queued or Running, and Waits for a person once that run ends with no stage picked, when
  the card says why and has **Start at**. Executions shows the start run in its process's
  lane, after the file's processes if the file no longer has that process. The stage the
  run picked says why on its card and on Executions, where each stage before it reads
  Skipped.
- For a work item taken in from a change request, Qory Apiary sends no change to that
  change request's collection: a run's version of a delivered type is kept as the record
  of what the run wrote, and the run may withdraw it. No stage of the work item requires
  an input or an output of such a type.
<!-- /feature -->
<!-- feature: workflow_model -->
- `change-description` is a new standard artifact type: one Markdown file of up to 256 KiB,
  `change-description.md`, with the title and the text of the change request that a work
  item was taken in from. It is always on, and only Qory Apiary writes it: a run's push or
  withdrawal of it returns `400` `invalid_request`, and a process that has it as an output
  is refused. A stage that requires it as an input does not wait for one on a work item
  taken in from a ticket. In `GET artifacts` of the run API, a version that Qory Apiary wrote has
  `"writer": {"kind": "apiary"}`. Take in from a change request writes the first one.
- A run of a work item in no stage, as one taken in from a change request starts, is a run
  of the process that picks the start stage alone: one session of it, then the end. Its
  documents and its answer to the next-session request with `session` 0 have `base_held`
  true. The input of a work item taken in from a change request has no `ticket`, and its
  `notes` have `take_in`, what the person who took it in wrote, and `comment`, the comment
  it was taken in for.
- That session picks the stage where the work item starts, in its `passed` verdict's
  `stage`, with one line of why. When the session ends, the work item enters that stage,
  which gets a run of its own, and each stage before it reads "Skipped" on its tab. Only
  that session may send a `stage`, and it must send one with `passed`: `POST verdict` and
  a push of a verdict refuse a `stage` from any other session, a stage with no workflow
  or the first stage, and from that session a `passed` with no `stage` and a
  `changes-requested`, each `422` `invalid_artifact` at `stage`. A stage that reads an
  output only of the stages before the start does not require it.
- A work item's processes that start besides at take in also start on what the adapter
  reports about the change request it was taken in from, while that change request is
  open.
- Every run of a work item taken in from a change request lists that change request in
  its documents' `change_requests`, with `why` `source`, at every access level. A run
  with write access may push to its `write_path`, as for a change request a member names,
  and a claim ends it `change_request_unwritable` where it may not, such as once the
  change request is closed, where its `write_path` starts with `qory/`, the branches of
  work items, or where it is its collection's `default_ref`. An integration's listing of
  collections may give a collection's `default_ref`, the ref that its change requests
  merge into by default; the latest listing that names the collection sets it, and one
  without it clears it. A run that pushes nothing, with `read` or `write-no-push` access or the
  start run, gets no push ref and lists the change request as it stands, closed or not;
  it leaves it out where its collection is no longer the workspace's. Such a run of every
  stage, Explore included, has `shared_run` true, as a run of a work item with a change
  request that a run opened does.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A model provider key can have a name. **New model provider key**, **Edit key** and
  **Add a key** on the set-up's **Model** step have **Name (optional)**, with the hint
  “Tell keys apart by name, for example Team subscription or Night runs.” A name has at
  most 60 characters, loses the spaces at its ends, and need not be unique; an empty name
  removes it. Every place that shows a key shows its name: the list's Key column, with the
  key's identity line under it; the title of **Edit key**, with the identity line under
  it; the key's line under its secret on both **Secrets and variables** pages, whose
  search matches the name; “Team subscription is added.”, “Night runs is saved.”, the
  **Remove** question and its refusals, the refusals of a change of a key's workspaces,
  a run's waiting lines and new Activity lines. A key without a name shows its identity
  line, as before. A key keeps its name when it moves to other workspaces.
- **Edit key** shows the day the key was added under its title, such as “Added 4 Dec
  2026”. A move to other workspaces keeps the day.
<!-- /feature -->
<!-- feature: factory, workflow_model -->
- An artifact type in a harness's `artifact_types` can set `audience: agents` (or
  `people`, the default). A stage's tab on the work item page shows the outputs of such
  types after the outputs for people, in one folded section, "Agents' working documents",
  that every reader can open. The process schema copy moves to qory `86a40e85af`, which
  adds the key; a version's harness record keeps it, and Export writes it.
- The work item page has an **Executions** tab, after the stage tabs. It shows the stages
  of the work item's process as on Workspace settings › Workflows, with only the work
  item's track. Each workflow shows its state: Done, Running, Queued, Paused, Waits for
  a person, Did not pass or Not started. After comments sent at its gate, feedback or
  another round, a stage shows its newest pass, and the stages after the current one,
  also after a move back, read Not started. A loop shows its round, such as “Round 2
  of 3”. The current stage has “Now”, and the workflow that runs or waits has a ring; a
  finished or closed work item has no “Now” and keeps its last states. A workflow whose
  condition is not met yet is hidden until it is, and one the runner passed over, such as
  after a first attempt that passed, is hidden in the current stage. A work item that was
  in more than one process has a lane for each, the taken-in process first, then the
  others in the file's order. A process the file no longer has keeps its lane after them,
  with the name and stages of its start run's version. Each lane has its stages and their
  states. A run of another process, such as Analyze feedback, shows in that process's
  lane, as do the start run and the run a comment's Run another round queues. Every run of
  a stage's entry stays on its stage. A click on a workflow that ran lists each of its
  runs, such as “Run 10 · round 1”, with a link to its place on the run page.
<!-- /feature -->
<!-- feature: factory -->
- A run that composes a harness from private sources gets a read-only token for each linked
  account, from that account's integration. The run's gateway sets the token only while it
  fetches the harness, before the first session. Each token sent or refused has an Activity
  entry. A private harness source assigned to an organisation gives a run a read token only
  when Qory Apiary provides both the run's gateway and its machine.
<!-- /feature -->
<!-- feature: factory -->
- An adapter's apply item may list `methods`, the HTTP methods that the credential's value
  is set on, such as `GET` and `HEAD`. Qory Apiary copies the list unchanged into the items
  of `work-1`, `push-1` and the harness entries in the run configuration, and into the
  sealed value. An item of the adapter's answer to the run-credential call must lie inside
  one item of the entry on every member, its methods included: an answer item with a
  method that the entry item does not list, or with no `methods` where the entry item has
  some, is refused (`method_outside_entry`). The integration and run contract copies move
  to `f00e38a`, and the copy of Forager's contract to `42f0a41`, whose run configuration
  and sealed value take `methods` on an apply item, written after `paths`.
<!-- /feature -->
<!-- feature: factory -->
- An organisation's connection to an adapter has one external account. The server returns
  409 `connection_held` for a grant report with another ref than the connection's grant
  that has not ended, and nothing changes: no grant, no pass spent, no feed entry. A report
  of the same ref replaces the grant, and once that grant ends, a report of another ref is
  accepted. The check comes after `pass_unknown` and `grant_taken`. A unique index allows
  one grant that has not ended per connection; its migration fails on a database where a
  connection has two. When a connect return has the outcome `refused` and the reason
  `connection_held`, the page shows: “Uninstall the app from the account you just chose, in
  that account's Acme settings. To use that account here, disconnect the connected account
  first, then install again.”
<!-- /feature -->
- Each session of a run has a record, which Qory Apiary keeps when the run's events are
  deleted. The record has the session's work item, target, stage, workflow, attempt,
  session number, start and end, duration, turns, tokens in and out with cache reads and
  writes, cost and model, and whether a result line was an error. The attempt is that of the
  run of the queue: a run that continues a paused run has the paused run's attempt plus 1,
  and the paused run keeps its record as attempt 1. A value that the runtime did not report
  is empty, never 0. No page shows the records yet. A run's events written before this
  change have no record until the run is projected again. A record is written after the
  run's events are projected, and once more after the end of the run of the queue it belongs
  to is committed, whichever end it is (exit, refusal, lost, machine stopped, or an input
  that could not be formed), so a write that failed before the end is made good. A run whose
  events are deleted, or are due to be, gets no new record and keeps its cost.
<!-- feature: factory, secrets -->
- A key report that names a session also counts into that session's record, for each key and
  limit window, the first and the last utilization that the gateway reported and their
  difference, the share. A report with no session changes no record. The key states that
  decide which key a run uses are as before.
<!-- /feature -->
<!-- feature: workflow_model -->
- On **Workspace settings › Artifact types**, a type that the process marks `deliver` has
  the mark **Set by the harness** and no **Edit** and no **Delete**. The page shows a line
  under the table with the reason and the step to change the schema, which is a link to
  **Harness settings**. With the `operator_infrastructure` flag on, the step for the
  organisation's owners and admins in a workspace that an operator operates is to ask the
  operator. With the flag off, the link shows. The change and the delete are refused on
  the server too. A type that an older process version in use marks `deliver` stays
  locked. A run cannot withdraw a name of a type that its harness or the workspace's
  current process version marks `deliver`: the run API returns `422`
  `type_not_withdrawable`. No version saved earlier is changed: a version saved before
  this change has `submit` and no delivered entries in its template record, so it locks
  no type. A type is locked only by a version saved later from a template whose entry of
  that type has `deliver`. A run's version of a delivered type is checked against the
  `json_schema` of the type's entry in the run's harness, not against the workspace's
  type, so two runs on two harness versions each use their version's schema.
- The JSON Schema of a custom structured type may refer to the primitives of the harness,
  `https://qory.dev/contracts/harness/v1/primitives.schema.json#/$defs/<name>`, as the
  type `pull-request` of the Qory harness does. Qory Apiary keeps a copy of qory's
  `primitives.schema.json` in `priv/contract/harness/v1/`, at the qory commit of its copy
  of `process.schema.json`, and resolves that address from the copy: at **Update from
  harness**, at a start from a harness source, on the Artifact types page and at each
  push. No schema is fetched over the network. A `$ref` to a name that the primitives
  lack, or to another remote address, other than the JSON Schema meta-schemas that JSV
  has, cannot be built. A template with such a type is refused at **Update from
  harness** and at a start from a harness source; the Qory start at sign-up saves the
  types of the Qory template without that check.
<!-- /feature -->
<!-- feature: factory -->
- **OpenAI API key** and **OpenAI subscription** are model providers, and **Codex** is a
  runtime. Under **Organisation settings › Model providers › New model provider**, the
  provider choice lists both, and the API key's help reads “Get the key from the provider
  first: create an API key in the OpenAI Platform.” **OpenAI API key** lists 6 models and
  **OpenAI subscription** 10, each with its effort values, which Workspace settings › Model
  offers in the tiers when **Provider** is one of them. **Runtime** then shows **Codex**,
  with the line “Codex is the only runtime that works with OpenAI API key.” A run with an
  OpenAI subscription key sets the key only under `/backend-api/codex/*` on `chatgpt.com`,
  and with the header `chatgpt-account-id`, as the entries below say.
- The link to a vendor's terms in a provider's help names that provider's vendor, such as
  “Anthropic's terms”.
<!-- /feature -->
<!-- feature: secrets -->
- **Add an integration** has a card for **Codex**, “OpenAI's coding agent.”, beside
  **Claude Code**. A custom service's declaration may no longer use `OPENAI_API_KEY` as a
  placeholder name, as Codex reads its key from that variable (`placeholder_conflict`).
- A workspace variable named `OPENAI_API_KEY` or `CODEX_API_KEY` is left out of every run,
  as Forager's deny list names both as model keys. The save works, and the variable form
  and list say “OPENAI_API_KEY is on Forager's deny list.”
- A workspace variable named `IS_SANDBOX` or `CLAUDE_CODE_BUBBLEWRAP` is left out of every
  run, as both names are on Forager's deny list. The save works, and the variable form and
  list warn, as for any name on the list.
<!-- /feature -->
<!-- feature: observability -->
- On a run's page, a Codex session shows its session events and the version it started
  with, and no note that it sends none. The note “Only Claude Code and Codex send session
  events.” stays for a program that is no runtime of the catalogue, and names the runtimes
  of the catalogue.
- A Codex run's page shows its steps: prompts, commands and other tool calls, and subagents,
  each call with how long it took.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A key of an **OpenAI subscription** is made with a device sign-in. Each key form
  (**Add key**, **Edit key**, **New model provider**, the set-up's Model step, and a
  secret's **Add value** and **Change value**) has the button **Sign in with ChatGPT**. The
  form shows the page to open, the code with **Copy**, the time it works until, the line
  “Approve only a code you started yourself.”, and **Cancel**. Qory Apiary polls, at most
  once every 5 seconds whatever interval OpenAI sends, until the person approves, cancels
  or leaves, or the code expires, and **Save** stores the tokens encrypted. A code of more
  than 64 characters is a bad response from OpenAI and fails the sign-in. A failed sign-in
  (an expired code, device code sign-in off, a failed call to OpenAI, a response with no
  account id, a sign-in that cannot be saved) shows a fix line and a cause line. A save
  before the sign-in shows what to click. A key that needs a new sign-in has the button in
  **Edit key** and in its row. An entry without `oauth_device` has no button. No token or
  code appears in a page, a log line or an audit entry. A run that claims the key gets its
  access token, as a later entry says.
- The description of the **OpenAI subscription** provider says “Runs use your ChatGPT
  subscription through a sign-in that Qory Apiary makes with OpenAI's device code.” in
  place of “… through the sign-in that `codex login` creates.” The rest of the text is as
  before.
- Qory Apiary refreshes the sign-in of an **OpenAI subscription** key, one refresh at a
  time for each key, in the way `codex` does: when the access token's `exp` is near, or,
  for a token whose `exp` cannot be read, 8 days after the last refresh. A run's request
  refreshes within 330 seconds of `exp`, and one that the schedule starts within 300
  seconds, as `codex` does. The run's lead is 30 seconds longer because the gateway renews
  a run's token 5 minutes before it expires, and a request a few seconds earlier would get
  the same token and make the gateway call again 30 seconds later. A separate job, every 6
  hours, refreshes each sign-in that has not been refreshed for 7 days; a pass reads at
  most 20 pages of 50 sign-ins and starts after the last sign-in that the previous pass
  read; at the end of the list it goes on from the oldest sign-in. The position is per
  node, kept in memory, and lost when the node restarts: the next pass then starts at the
  oldest sign-in. A sign-in is not refreshed again within 60 seconds of a refresh. The
  refresh is one HTTPS call to the token address of the provider's catalogue entry,
  `https://auth.openai.com/oauth/token`, with the refresh token, the client id of the
  entry and the reason (`proactive_expiry` or `scheduled`); the server needs outbound
  HTTPS to `auth.openai.com`. A refresh keeps the key's states and the copies that runs
  hold. The call and the write of its result run in a task that is linked to no caller, so
  the new refresh token is stored even when the caller stops waiting; a caller that stops
  waiting gets the old access token while it is valid. A key renamed while a call is in
  flight keeps the result under its new name. A new sign-in, or a key deleted, while a
  call is in flight keeps what the key has, and the result is dropped. A new refresh token
  that the key cannot store, such as one past the size of a value, is written once more at
  once; if that fails too, the key shows **Needs a new sign-in** with the cause
  `token_not_stored` and the line “Qory Apiary could not save the new sign-in on <time>.”,
  because the stored refresh token is replaced. A refresh whose new access token has no
  account id keeps the stored sign-in, drops the new tokens and shows **Needs a new
  sign-in** with the cause `no_account` and the line “OpenAI returned no account id on
  <time>.”; a run that needs the key waits with the sign-in line until a new sign-in is
  made with the device sign-in. The check of the `model_key_logins` table lists the
  seventh cause. A node that is stopping starts no refresh and takes no lease, and a
  caller gets the stored token while it is valid, else no token. A refresh that is already
  running when the node stops has 40 seconds from the SIGTERM with the grace that a deploy
  has (the endpoint stops for 20 seconds, Oban for 15, then the process is killed); the 75
  seconds that the write is allowed apply only with a longer grace. The call ends within
  20 seconds. A call that is ended before OpenAI returns a response counts as no failure,
  writes no Activity line and leaves the key as it was. After a stop between OpenAI's
  response and the write, the next refresh uses the stored, replaced refresh token; OpenAI
  accepted it in a check on 2026-11-18, and if it no longer does, the key shows **Needs a
  new sign-in** with the cause `refresh_token_reused`. The deploy recipe is not changed.
  When OpenAI rejects the refresh token for good (an expired, used or revoked token,
  `invalid_grant`, or a 401), the key shows **Needs a new sign-in**, with the time of the
  rejection, and no further call is made until a new sign-in is made. When a call fails
  for a reason that may pass (a 5xx or 429 answer, a timeout, a network error or an answer
  that is no refresh), the next call is made 30 seconds later at the earliest, then twice
  as long for each failure in a row, up to 10 minutes, and the key keeps its access token
  while that token is valid. The organisation's Activity has one line when a key's refresh
  starts to fail and one when it works again: “Qory Apiary refreshed the sign-in of Night
  runs”, the key's name, else its identity line (the provider's name for a line written
  before identity lines). The failure line has the cause in words and the code in
  brackets: “Sign in again on Night runs” for a refusal that stays, and, for a failure
  that may pass, the time of the next call. The failed calls between the two leave no
  line. An organisation without the `secrets` feature, or marked for deletion, makes no
  call. No Activity line contains a token or a part of OpenAI's answer.
- A run that uses an **OpenAI subscription** key gets the key's access token, not the
  stored sign-in, and its refresh token never leaves the vault. A run's secrets request is
  answered the access token with the time it expires, and the gateway asks again 5 minutes
  before. A refresh that is due at the request is made first, and the request waits for it
  until 2 seconds before its 8-second deadline, which leaves that time for the seal and the
  answer. When the provider returns 401 to the token, the
  gateway lists the key in `unauthorized` of its next request, and the request refreshes
  the token with the reason `unauthorized_recovery`, at most once in 5 minutes for each
  key; inside those 5 minutes the answer is `unavailable` (503) and the gateway asks again.
  When the 401 was for a token older than the one the key holds now, because a refresh
  came between, the answer is the newer token, with no refresh. A key that needs a new
  sign-in, or a new value, is answered `credential_unavailable` (409), with no call.
  The run keeps `paths` from the provider's catalogue entry (up to 32) and the header and
  the claim of the account id in its API, once for the run; the claim is a JSON pointer
  into the access token. The server reads the account id and the expiry from the access
  token with no call to OpenAI: a stored access token with no account id counts as a
  sign-in that needs a new one. The account id is read by the rules of the Forager
  gateway, so a run waits where its gateway would refuse the token: a payload over 8 KiB,
  a member name twice on the way to the account id, and an account id that is empty, has a
  space or a tab at either end, or has a control character count as no account id; a
  padded base64 payload is read.
- A claim treats a key that needs a new sign-in as a cooldown with no end: the run waits,
  and starts on another key of its provider or a fallback, if it has one that is free. A
  sign-in whose access token expires before the end of the run's longest time limit,
  counted from the claim, is refreshed in the background (a job, refresh reason
  `proactive_expiry`), and the run waits until the refresh ends; the claim makes no call to
  OpenAI. While the run waits, its page says “Waiting for a model key: sign in to ChatGPT
  again on the page of <key>.”, “Waiting for a model key: refreshing the ChatGPT sign-in of
  <key>.”, or, while the server stops, “Waiting for a model key: the server is restarting;
  the ChatGPT sign-in of <key> refreshes after it starts.”; the key's name links to the
  key's page. A run that waits because every API key needs a new value says “Waiting for a
  model key: enter a new value for <key>.”, with the key's name linked to its **Edit key**
  page. When keys wait for a sign-in and for a new value, the line is that of the first of
  them in the order the claim sends the keys, the model providers in the run's order. A run that is already running and loses its only sign-in pauses as for any
  key at its limit, and its continuation waits until the key has a new sign-in.
<!-- /feature -->
<!-- feature: factory, secrets -->
- When a gateway's model keys report lists a key in `unauthorized`, because the model
  provider returned 401 to the key's value, the key needs a new value. Runs skip it, as a
  key in cooldown with no end, until a member saves a new value for it: also a value
  equal to the stored one. If the provider rejects the new value, the key needs a new value
  again. On the provider's page the key's row and the key's **Edit key** page show **Needs
  a new key**, “Anthropic rejected it on <time>.” (the provider's vendor) and the provider's
  help to get a key; **Edit key** says under **New value**: “Enter a new value: the stored
  one no longer works.” A key of an OpenAI subscription shows **Needs a new sign-in**, as
  when OpenAI rejects its refresh, unless a refresh can still renew its token: the gateway
  lists such a key while its renewal is pending. The key is marked only when the run has the
  key's current token and that token is less than 5 minutes old by the database's clock; a
  401 for an older token marks nothing. The report's `unauthorized` list is checked
  as the contract has it: 1 to 6 entries with `credential` and `at`, each credential once;
  an entry for a credential that is not one of the run's is ignored, as is one whose `at` is
  more than 5 minutes before the run was registered, and one for a key that no secrets
  request sent to the run. A run marks a key once for each value: a second entry for the key
  from the same run, in the same report or a later one, is ignored and does not change the
  time that the key's page shows, and a request that seals a new value of the key for the
  run lets the run mark that value. The report is answered the same way when an entry is
  ignored. A run's gateway can mark any key sent to its run, and a key belongs to the whole
  organisation (or the provider), so one run marks the key for every run that uses it. The
  run that continues a run after such a 401 starts on the next key of the provider.
<!-- /feature -->
<!-- feature: factory -->
- A work item has a **Questions** tab, before **Thread**, once an agent has asked a
  question that is not a decision. The tab label shows the number of open questions. The
  frame **Open questions** comes first. Each question shows “Asked in Verify, Run 9”,
  with the run linked where the reader may open it; “Asked in” names the run that
  reopened a question, and that run's stage. A member who may answer picks an option or
  writes an answer there, or in the same frame on the tab of the stage that waits. The
  frame **Answered questions** follows, its questions in the order asked, each with the
  name of its stage as a muted label, “Explore” where there is no stage card. A
  withdrawn question has the badge “Withdrawn”. The card at the right shows the stage
  that waits, with **Send** and its confirmation dialog, such as “Send 2 answers?”. While
  a question is open, the decisions of the stage that waits, which a member may change,
  are in the frame **Open questions**.
- The tab of the stage that waits for answers, and Explore's tab at Explore, have the
  frame **Open questions** of the Questions tab below the stage's outputs, its decisions
  and its gate, with the same form. Both forms show one draft: an answer picked or
  written on one tab shows on the other until the page loads again, and **Send** sends it
  from either tab. The tab of another stage shows that stage's
  open questions as text. A work item that needs answers opens on the tab of the stage
  that waits, and the stage card's “Answer the questions” and the step card's link go to
  that tab's frame **Open questions**. The tab of a stage lists the output **Questions**
  again, in the process's output order. Where agents of a stage asked questions and none
  is open, its tab shows one line: “The agents of this stage asked 3 questions. See them
  on the Questions tab.”, or “The agents of this stage asked 1 question. See it on the
  Questions tab.”, which counts only the questions of that stage. The runs fold does not
  list “questions v5”; the list of **Artifacts** lists the questions artifact. “Answer
  question 4.” in the wait block and “Asked as question 2” go to the Questions tab. “Follows
  question 1” goes to that question on the same tab, so in a stage tab's frame **Open
  questions** to the question on that tab, or to the Questions tab where that frame does not
  show it. “Follows question 1” and “Asked as question 2” are links only where the tab shows
  that question, else plain text.
- An option of a question about an acceptance criterion (its `criterion`, such as `ac-4`)
  may have a `proposal`, the new wording of the criterion that the agent proposes, 1 to
  2,000 characters. The questions format, as qory's harness contract v1 has it since qory
  `006a194`, allows it only on a question with a `criterion`; for a `proposal` elsewhere,
  the push fails with `422` `invalid_artifact`. The first option with a `proposal` shows
  as “Change AC-4:”, which Qory Apiary builds from the question's `criterion`, not from
  the option's title, with the proposal in a field the member may edit. An edit of the
  field with no option picked picks that option. Other options, with a `proposal` or not,
  have no field. An answer with another wording keeps the option, and its note starts
  with “Change AC-4: ” and that wording. Where that note would pass 2,000 characters, the
  field shows “Shorten the new wording to at most 1,885 characters, or shorten your
  note.”, with the number that the note leaves, and the round does not start. Where that
  option is picked with the field empty, the field shows “Write the new wording of AC-4,
  or pick another option.”, and the round does not start.
<!-- /feature -->
<!-- feature: workflow_model -->
- A condition in `when` or `unless` on a workflow entry, in a loop's body too, can be
  `{input: <type>, changed: true}`. It is met when the type has a version and the entry has no
  run on the work item that ended `passed`, or that version was stored after the newest such
  run was queued. The entry's runs are the runs of its workflow at its position in the stage
  (and in the loop's body). The version is the one the stage reads, whatever the size of its
  files, and a version that a run of the stage stored, for example triage-review's, counts
  too, except one that a run of the entry stored. A save refuses `changed` with any value but
  `true`, refuses the type like any input condition (no earlier stage outputs it), and
  refuses `changed: true` on a stage, a loop, an input and an output: "Move `changed: true`
  to a workflow entry: only an entry has runs to compare with." `stage_skips.changed` is true
  for the record of such an entry.
- A condition in `when` or `unless` on a workflow entry, in a loop's body too, can be
  `{feedback: new}`. It is met while a member's feedback on the work item is open and no
  run handled it. Feedback is a comment or a reply, an answer or a changed decision, the
  note of a move, and the note of an escalation that a member resolved by any choice but
  Accept as it is. A move with no note is no feedback, and neither is a run's return of
  the work item to the stage or a **Move back** on an escalation with no note. A run of
  the stage handles the feedback that is older than its start when it runs an entry with
  `{feedback: new}` and ends with a verdict `passed` or `changes-requested`; in a stage
  with `shared_run: true`, the session of that entry handles it. An answer given while
  no escalation is open is handled by any run of the stage, or session, that starts
  after it and ends with such a verdict. A member's accept of an escalation of the stage
  handles the feedback older than the accept, in the same take in, so another round
  after it starts no triage. A run that stops, escalates or ends with no verdict handles
  nothing. Saving a process fails with any value but `new`, and with
  `{feedback: new}` on a stage, a loop, an input or an output, where the error is "Move
  `feedback: new` to a workflow entry: only an entry starts a run."
- In a stage with an entry that has `{feedback: new}`, feedback starts the stage again
  at its first entry, round 1: another round while feedback other than an answer given
  while no escalation is open is unhandled, a comment, a member's answer to the question
  of an open escalation, and a move into the stage with a note. An answer given while no
  escalation is open starts nothing again: it stays unhandled until a run of the stage
  handles it. The stage starts with no check that its workflows are listed first: if the
  harness does not list the first workflow, the member's feedback is kept and the stage
  waits for the workflow. Another round with no such feedback runs as before: the
  workflow of a run that stopped, in a loop as the loop's next round; after another
  escalation in a loop, the loop's next round from its first workflow; at the end of the
  sequence, its last loop again, or with no loop its start. Each reads the condition of
  the entry it starts again, as before. A comment sent at the gate of a stage whose entry
  has a `return` key returns the work item to that key's stage, and stays
  open feedback for the stage the work item returns to. A stage with no such entry runs
  as before. These rules hold in a stage with `shared_run: true` too, where
  `changes-requested` in a loop starts the loop's next round as the run's next session.
  The confirmation of **Send**, a move, a switch and another round
  shows the workflow that starts: with a note or a comment, the first workflow of the
  stage that the act starts; the line changes as the member types the note in the
  confirmation. Entering a stage again keeps the records of entries
  passed over for a condition, for `{feedback: new}` too.
- A comment of only spaces is not sent, at any stage. **Send** is off while there is
  nothing to send.
- When a loop's last round ends with open blocking findings, the round-limit point reads
  "The agent used 3 of 3 review rounds, and 2 blocking findings are still open." and
  lists each of those findings with its fix, marked **Blocking**. With 1 finding: "The
  agent used 3 of 3 review rounds, and 1 blocking finding is still open." The points of
  the run's verdict are not part of it.
<!-- /feature -->
- With the `registry` feature, Instance settings › Configuration has a part Environment
  images, between Retention and Deletion, with the setting Largest environment image: how
  large an image a run that builds its target's environment image may keep, a whole
  number of GB from 1 to 10,000, or empty for no limit, the default. A change applies to
  builds that start after it. The `build` member of such a run's documents has
  `largest_prebuilt_image_bytes`, the setting at the claim times 1,000,000,000. When the
  setting is empty, the member is absent. No other run has the member. The run contract
  is vendored at integrations `f00e38a`.
<!-- feature: factory -->
- Providers whose description lists no models, such as LiteLLM, are hidden where a
  provider is offered, unless the feature `model_proxies` is on (off by default). With
  it off, a request that adds one is refused with "Turn on the feature Model proxies to
  add LiteLLM: it lists no models."; a provider added before stays, and its edits are
  not refused.
<!-- /feature -->
<!-- feature: workflow_model -->
- On **Workspace settings › Workflows**, each workflow's settings fold has a **Provider**
  after the time limit. "Use workspace default", the default, shows the line "Uses the
  workspace default: <Provider>.", or the organisation's default, or "No default is set.
  Set one in Workspace settings › Model." **Provider** lists every model provider, by its
  name. A provider that works with no runtime shows “<Provider> works with no runtime
  in this version of Qory. Pick another provider.” under **Provider**, and **Save
  model choice** stays disabled. A model provider shows **Model and effort per tier**, as
  on Workspace settings › Model, then **Runtime**, as there, and **Save model choice**,
  enabled once every tier has a model and something changed. "Use workspace default"
  shows no **Runtime**: the default's runtime applies. A new override starts from the
  default's runtime: a change of **Provider** from the default to a provider keeps it
  while the provider works with it. The save writes
  the workflow's model choice at once, with no fallbacks, and makes no version of the
  process; "Use workspace default" saved removes it. A refusal shows under its field, and
  the button is enabled again for the next save. A workflow the saved process does not
  have yet has **Provider** disabled, with "Save the stage first to set this workflow's
  model choice." Whoever may not change model choices sees the fields disabled and no button.
  This needs the features `factory` and `secrets`.
- A workflow's model choice and time limit in a workspace are deleted when neither the
  workspace's current process version nor a trial has the workflow, and no run of the
  workflow is left that has not ended. A save of the process and a trial made current or
  dropped delete them at once; a run that ends deletes them right after. So a running run
  keeps its workflow's model choice and time limit until it ends. Each delete is in the
  audit trail, with the cause `workflow_not_in_use`. A model provider that only such a
  choice used can be deleted, and the choice goes with it. A save checks what is kept
  after it writes the new version, so a choice or limit for a workflow the save adds
  stays. Such choices and limits made before this change stay until the next save of the
  process without their workflow, a close, or deletion of their provider. With `workflow_model` off, none is deleted.
- A stage of a process takes `shared_run`, default `false`: with `true`, its workflows run
  one after the other as sessions of one run, on one machine. A save of such a stage fails
  when two of its workflows, those in a loop included, differ in access level or machine
  type.
- After each session of such a run, its gateway sends `POST /v1/runs/<run_id>/next-session`
  with `{"session", "state", "reason"}`. Qory Apiary steps the stage and returns `200` with
  the next session's `workflow`, `time_limit_minutes`, `type_settings` and `inputs`, or
  `{"next": "end"}`, at most 1 MiB; a repeat for the same session returns the same body.
- A save of a stage with `shared_run: true` compares the access each workflow runs with:
  the lower of the entry's `access` and the level the workflow's harness sets. When they
  differ, the save fails with "Move plan-the-build to a separate stage in Workspace
  settings › Workflows, or ask whoever keeps the harness to give it write access.
  plan-the-build runs with read access, because its harness sets read." Update from
  harness reads the levels at the commit it updates to and, before a save, shows "Ask
  whoever keeps the harness to give plan-the-build write access, or to move it to a
  separate stage. plan-the-build runs with read access, because its harness sets read."
  It saves nothing then. If that read of the levels fails, the update goes on without
  them. Keep the process at the latest, a change of a level in the harness alone, or a
  failed read of the levels can still make the levels differ after a save. The claim
  then compares the levels again and ends such a run before it starts, with the end
  cause `shared_access_differs` and the outcome error. Owners and admins see
  an escalation with the save's fix and "then run the round again" after it.
- A save of a stage with `shared_run: true` fails when its workflows, their later steps
  included (the default step under a workflow's override, then the fallbacks), use more
  than 6 model providers, as one run takes keys of at most 6. The error is "Use at most
  6 model providers in one stage. Its workflows use 7: Northwind, …". The save also
  fails when a workflow has no model choice and the stage's runs can start on a provider
  that the default runtime cannot use. That error is "Choose a model for workflow
  review. Without one it runs on Claude Code, and this stage's runs can start on
  Northwind, which Claude Code cannot use." Update from harness shows the same lines.
  Making a workspace from a template shows the line alone, checked against the
  organisation's default. The claim checks both again, as a changed default provider, a
  cleared model choice or a harness change can break them after the save. It ends such a
  run before it starts, with the end cause `too_many_providers` or
  `model_choice_missing` and the outcome error. The work item and the stop line show the
  same fix while the fault remains, and "Run the round again." once it is gone.
- A save of a stage with `shared_run: true` also fails, in three cases, where a later
  session would get no model key in the run. First, a later workflow's provider has no
  model key, and neither has a provider of its later steps (the default step under a
  workflow's override, then the fallbacks). The error is "Add a model key to Checkout,
  or choose a model of another provider for workflow review. Checkout has no model key."
  Second, a workflow's runtime uses another API of a provider that an earlier workflow
  uses, as one run uses one API of each provider. The error is "Choose a model for
  workflow review that uses the Anthropic Messages API of Northwind, as workflow plan
  does, or a model of another provider. One run uses one API of each provider." Third,
  the first workflow has no model choice, and a later workflow's choice is on a model
  provider. The error is "Choose a model for workflow plan, or remove the model choices
  of the later workflows. Without a model, plan runs on the machine's local model
  provider credential, so later workflows get no model provider credential." A later
  workflow with no model choice, which runs on the default runtime, never fails the
  save. The claim checks all three again and ends such a run before it starts, with the
  end cause `session_key_missing` and the outcome error. The work item and the stop line
  show the same fix while the fault remains, and "Run the round again." once it is gone.
- The run documents and the next-session answer have `type_settings`, the type settings
  of the workspace's domain. Only a software factory has them: `{"full_suite": ...}`,
  `true` for a run with access `write` of an entry in a loop's body, of a loop, or of an
  entry with `first_attempt: true`, whether the stage has `shared_run` or not, and `false`
  for every other run. A run with access `read` or `write-no-push` gets `false` for every
  session. A workspace of another domain gets no `type_settings`.
- A save of a process whose `type_settings.json_schema` in process.yaml fails a value the
  workspace's runs can have is refused: a workspace made from a template, Update from
  harness of a harness repository, and a save on the Workflows page. The error is
  "Change type_settings.json_schema in process.yaml so that it accepts {"full_suite":
  false}. The schema fails it: value should be true.", with the value that failed and
  why. On the Qory harness, Update from harness and the Workflows page show "Contact
  support. The Qory harness has a process that Qory Apiary cannot use, so you cannot save
  changes until support fixes it." A process with no such schema saves.
<!-- /feature -->
<!-- feature: workflow_model -->
- The gate card of a stage starts with a line for the work item's newest version of each
  delivered type: the type's name and the version's target, as text, such as "Pull
  request: northwind/storefront". For a version that Qory Apiary will not send, the line
  ends "· not sent: <member> has a value that the output type does not allow". A version
  with no target shows no line.
- On the tab of a stage that outputs a delivered type, one frame, headed with the type's
  name and captioned "Newest first", replaces the type's frames. It has a row for each
  version of every target: "Attempt 3" as a link to the run's page, the stage and the time
  the run ended, the badge Approved where a gate approved the version, then one line for
  each member of the type's schema, labelled with its `title` and drawn by its primitive.
  The member `draft` has no line.
- A run's page has the same lines under the version list of Save the outputs, one block
  for each delivered version the run stored, headed "<Type> v<number>".
- Commits: the members that qory fills after a push and the steps are one line, a fold
  "<n> commits" with "Builds on: the head of attempt <n>", or, with no earlier version,
  "Builds on: where the branch starts" ("the starting point" outside a software
  workspace), "<n> earlier commits" where some are left out, then each commit with its
  step, and Head on the head. A fold lists at most 100 commits: over 100, the newest 99
  and the head.
- The line Delivered follows: the reply's action ("Created", "Updated"), or a sentence for
  a version sent, not delivered or not sent, such as "Not delivered: the destination was
  removed.". Where the adapter's reply lists what it applied, the table Applied follows,
  with the adapter's title for the things (else "Item"), Before and Now.
- When a member accepted a stage's escalation as it is after the run wrote the
  verification, the verification's frame starts with “Accepted as it is by dana”; the
  criteria keep the states the run wrote. A verification with no list of the acceptance
  criteria shows as its Markdown, after the same line.
- The page of a scenario's film or pictures is a player page. Under the player it shows the
  scenario's title and each step with its expected result, and the right column starts with
  the work item's scenarios, “Scenarios 1 of 3”, in scenario order. Each scenario has a
  thumbnail, its title, and “Demo video · 0:10” or “3 pictures”; a click opens that
  scenario's page, and the scenario you are on is marked. A film has **Cinema**, which puts
  the player above both columns at the width of the page and stays on from one page to the
  next, and **Full screen**, which shows the player alone until you press **Esc** or **Leave
  full screen**. A scenario's pictures show one at a time, with **Previous picture**,
  “Picture 2 of 3”, **Next picture**, then the step, its expected result and the file name.
  No film starts by itself, and the next scenario does not start when a film ends. A film or
  pictures that no scenario has show no queue, and a set of pictures that no scenario has
  stays a stack of pictures.
- On the tab of a stage with a `verification` output, such as Verify, every output frame
  is open, and the other outputs' frames, such as Demo evidence and Walkthrough, show the
  version and a link to each artifact only, such as “demo evidence scenario-1 v1”.
- On that tab, an output frame links the artifact of each name of its type, `main`
  first, and an output with only other names has a frame too.
- A run's page shows a withdrawal as “Withdrew demo script scenario-2 (version 3)” in
  place of “Pushed”, and a version page's History shows it in place of “Version 3”,
  with the artifact in the plain form of the gate card (the type with spaces, then the
  name). The page of a withdrawn version shows that line in place of an empty view and
  an empty list of files.
- An escalation of a work item on a track that is not the first track of the gate that
  recorded it offers the gate's other tracks by name, as **Switch to `<track>`**. A switch
  records the track as a move at that gate, so `Stages.track/1` stays the only reader of the
  track, and enters the stage after that gate: the runner passes over each stage that does
  not run on the new track and starts the first one that does. Its dialog names the run it
  starts. The card then offers only the switches and Run another round: Accept as it
  is and Move back are refused (`Stages.resolve_escalation/5`, `:invalid`). A track that the
  gate does not offer, or the track the work item is on, is refused and nothing is written.
  A work item on the gate's first track, or on none, keeps the card as it was. The
  resolution is `switch`, and the audit entry `escalation_switch` has the track.
- On an escalation that offers a switch, a line under **Switch to `<track>`** names the
  stage it starts and the stages after it that run on the track. A refused switch to a
  track that the gate does not offer names the gate that recorded the track.
- A `diff` code block in a run's Markdown shows as a diff box with the file and the count of
  changed lines, on every page that renders a run's Markdown.
- After a person moves a work item to an earlier stage, `inputs` in `GET work-item` also
  lists, for each output of the stage the work item left, the newest version made in that
  stage from the time the work item last entered it to the time it left, with
  `"from": "move"` and `"required": false`. A person's move back and an escalation's move
  back count (the escalation's move back now also writes a `move` decision with no note and
  the id of the escalation, `gate_decisions.escalation_id`; `notes` lists the escalation and
  leaves that decision out). The entries stay until the left stage's gate
  passes again (an approval of the stage, by a person or automatic) or a later move goes
  to a stage after it, and are scoped to the take in. No approval lists such a version,
  unless it has a `decision`: then it is a change. The page's missing inputs, the stage's checks
  and the other entries of `inputs` stay as they were. A `move` decision keeps the stage it
  moved to and when the work item last entered the stage it left
  (`gate_decisions.to_stage_id`, `left_stage_entered_at`).
- A run reports the commits it pushed with `POST /v1/runs/<run_id>/pushed-commits`, a body
  of `{"repositories": [{"system", "path", "commit"}]}` with 1 to 64 repositories and a
  full 40 or 64 character commit id each. Qory Apiary keeps them in the order it recorded
  them, stores a repeated commit once, and answers `204`. A run that ended gets `409`
  `run_ended`, a run that has no write access or no target `409` `not_writable`, a body
  over 64 KiB `413` `payload_too_large`, and a body outside the contract `400`
  `invalid_request`. A cancel that a member requested does not refuse a report; the report
  is refused once the run has ended. `GET work-item` has a new member, `pushed_commits`:
  the commits that the work item's earlier runs reported, from every stage, ordered by run
  number and then by when they were recorded, each with `collection`, `run_id`,
  `cancelled` and `at`. `collection` is the collection of the target of the run that
  reported the commit, as it was when the run reported it. `cancelled` is true only when a
  member cancelled that run, not when it ended at its time limit, was released or lost its
  machine. The migration adds the table `run_pushed_commits`.
- A run of any stage but Explore's has the work item's track in its inputs, such as
  `standard` or `fast-track`, at the claim and in each later session of a shared run. A
  work item with no track gets no `track` member, and a run of Explore's stage has none.
  A run cannot set the track: the track in a verdict takes effect only when a person
  approves a gate with it.
<!-- /feature -->
- A question in a run's questions may have a `criterion`: the id of the acceptance
  criterion it is about, such as `ac-3`. Qory Apiary stores it with the question and
  refuses a value that is not such an id. A run can change the criterion of an open
  question. While a question stays answered, its criterion stays as it was, set or absent.
<!-- feature: workflow_model -->
- A run of a later stage can store a new version of an approved output, and every later
  run reads that version in place of the approved one. A run's
  `POST artifacts` takes an optional `decision`: the `id` of the person's note that asked
  for the version, also on a withdrawal. In `notes` of `GET work-item`, a request for
  changes and a move have an `id` `gd_…`, an escalation an `id` `es_…`, an answer to a
  run's question an `id` `an_…`, and the comment of **Run another round** an `id` `rc_…`
  unless it is an escalation's note; another review comment, a reply and a check have
  `id` null and cannot be a `decision`. An answer's or a comment's `id` is the same at
  every read, also after its note closes, and a new answer to a reopened question has a
  new `id`. For an answer or a comment, `decision_at` is the time the member gave it. A
  `decision` that is not one of these ids on the run's work item is `422`
  `unknown_decision`. The next approval by a person at
  a gate lists the new version; a gate `none` lists no version that has a `decision`. Once
  a person's approval lists it, it is the approved version for every later run, also after
  a move back to a stage at or before that approval; the gate of that stage then shows and
  approves it, in `outputs` of `GET work-item` and on the stage's tab of the work item
  page. An approval at a gate records a version of each name of each output type, and
  the tab has a frame for each name. The tab of a stage with no
  `verification` output has a frame for every version that an approval at its gate
  records: one for each name of a type, one of an earlier take in, and a change. A frame
  of an artifact not named `main` has the name after the type in its heading. Once the
  work item has left a stage that a person approved, the stage's tab shows a frame for
  each version that approval recorded. The tab of a stage
  with a `verification` output keeps the frames of the Verify tab, which show only the
  versions that the take in's runs wrote. In a stage that started no run, the input frames
  follow the output frames, folded; with no output frame, the first input frame is open.
  An input version that a run made has the caption "Version <n> · from <stage>, attempt
  <a>"; another input version has "Version <n>".
  When another input remains, the version of the type in `submit.type` of a process
  version saved with a submit step has no frame in this tab; it stays in the stage's
  artifacts. Where it is the only input, it has the frame. In `GET artifacts`, each version
  has `decision` and `decision_at`, the time of that note.
- The work item page marks a version that a run stored with a `decision` until a person's
  approval lists it: "Changed on your request" for the person who wrote the note, "Changed
  on sam's request" for any other reader, with the part of the writer's email before "@",
  and "Changed on a member's request" where the writer's account is gone. The mark shows
  on the caption of the version's frame on the stage's tab ("Version 2 · Changed on your
  request").
- At a gate, the row of each acceptance criterion that differs from the version a person
  approved, else from the one that a gate `none`'s approval lists, shows its text or check
  once: the words that went struck through in red, the new ones in green, and the mark of
  the request, answer or comment that changed it, or "Changed by Qory". Where less than
  half of the words stayed, the new text is there with the old one under **Earlier**. A
  new criterion reads "New", a removed one "Removed" with its reason. The changed rows
  come first, after those yours to judge. Where the tab has no list of the criteria, the
  changed ones are in a list above the outputs.
- A reader who may not approve sees who decides, such as "An approver of Build decides:
  sam and alex.", in place of "Only the members this stage lists can approve."
- The mark of a change reads "Changed after sam's answer" or "Changed after sam's comment"
  for a version made after a member's answer or comment. When the member's account is gone,
  the mark reads "Changed after a member's answer" or "…comment".
- On the **Explore** tab, the step card lists the tracks that Explore's gate offers, right
  above **Approve**, each with its description, in the gate's order, under "Track to run
  after you approve". The track that the stage's runs proposed is selected and has the badge
  "Proposed by <stage>" and, where the run gave a reason, the line "<stage>'s reason:
  <reason>"; with none proposed, the track the work item is on is selected, else the gate's
  first. The member keeps it or picks another, and
  Approve records the track that is selected on the page when the member confirms, never a
  value an earlier click carried. A pick ends when the gate's stage or the take in changes,
  and after **Approve** or **Send**. Typing a comment is no pick. The line on the step
  card reads "Pick a track and approve the proposal." A gate that offers no track is as
  before.
- The stage track under the work item's title marks a stage that a track passed over whole
  with "not run", in place of its number. The card's line "Read the inputs below, then
  approve." (the build report line in a software workspace) is small and muted.
- The tab of a stage of a work item on a track has, with the stage's outputs, the line
  "Track: <track>, approved at <stage>'s gate", where an approval chose the track, and,
  once a gate that needs no member has passed, "Approved without a member: <stage>'s gate
  needs no member." The runs fold of a stage's tab, its shared runs and the folds of earlier
  take ins list no entry the runner passed over; the work item's Executions tab shows each
  stage's workflows.
- The gate of a later stage offers no track. For a stage of a work item on a track that started no run,
  the card reads "Read the inputs below, then approve." (in a software workspace, "Read the
  build report below, then approve.") and leaves out the list of outputs, and the stage's tab
  shows the newest version of each of the stage's inputs. A work item on no track keeps both
  as before.
- A gate card that every member may decide has no line about who approves; for a stage that
  lists its approvers it reads "Only the members this stage lists can approve."
- On the current stage's tab, a refused move's error always shows. The runs fold shows
  where the stage has a run, a skipped entry that the table does
  not list, or an artifact. The table of entries stays.
- A table in the text of a frame of a stage's tab, a run's report among them, spans the
  width of its frame. A table with columns too wide for the frame scrolls sideways in the
  frame, and its words stay whole. Tables in Markdown on other pages, and in the tab's
  question context, review comments and option proposals, keep their width.
- A link in a run's Markdown to a page of this Qory Apiary shows as a plain link in the
  same tab, with no icon for a link out. A page of this Qory Apiary is a path that starts
  with one `/`, or an `http` or `https` address of this instance's host and port, with no
  user name or password. A path with a character outside letters, digits and
  `-._~!$&()*+,;=:@%/?#`, with an encoded `/` or `\`, or with a `.` or `..` segment stays
  text, as do other relative links and `javascript:` and `data:` links. Links to other
  sites keep the icon and open in a new tab.
- A workflow entry outside a loop takes `first_attempt: true`, default false. When the
  run of that entry ends `passed`, the stage passes over the rest of its sequence and goes
  on to its output checks and its gate. Another verdict acts as for any entry. A save is
  refused when a loop's body has the key. Each workflow after the first attempt that passed
  gets a record of being passed over, with the reason `first_attempt_passed` and the name of
  the first attempt's entry, else its workflow (`stage_skips.reason` and `cause_entry`).
  The records go when the stage is entered again, and when comments sent at its gate run
  its sequence again. Another round after a failed check runs only the last loop, so it
  deletes the records of the entries in that loop and keeps the others.
- An output takes `when` and `unless` with `{track: <id>}` or `{input: <type>}`, as an
  input does, and the stage runner evaluates it the way it does any other condition. An
  output whose condition holds it back is not required: its Exists check does not fail the
  stage, so the stage goes on to its gate. The work item page shows such an output as
  "Optional, none" while it has no version, and "Passed" once it has one; the Run API gives
  it `required: false`. A save is refused for a track that no earlier gate offers, a type
  that no earlier stage makes, and both keys on one output. A Verify stage whose entries
  are all passed over on the fast track, with `verification` set to
  `unless: {track: fast}`, starts no run and opens its gate without `verification`; on the
  standard track `verification` is still required.
- The tab of a stage that a track passed over whole reads "<stage> did not run", with the
  reason: "You approved <track> at <stage>'s gate on <date>. <track> skips <stage>."; for a
  track that a person's move recorded, "You moved the work item past <stage>'s gate on
  <date>, so it runs <track>. <track> skips <stage>." Another reader sees the member's
  name in place of "You". On Shape's tab, where Explore's approval lists a proposal version,
  a second line reads "Proposal v<n>, as approved, is what the next stages work to." (in a
  software workspace, "The exact change in proposal v<n> is the work item's one
  criterion."); with no version listed, there is no second line.
- A verdict can propose a track: `POST verdict` takes `track`, with `id` and `reason`, and
  the verdict's schema checks it. A `track.id` that the gate of the run's stage does not
  offer is `422` `invalid_artifact` with `names` `["track"]`, also for a push of the artifact
  `verdict` with `POST artifacts`. A body with `"track": null` has none.
- An approval at a gate records a track. `gate_decisions.track` is the id, and only an
  approval or a move has one. With no track chosen, the approval records the track that the runs of
  the stage proposed in their verdicts, if the gate offers it, else the track the work
  item is on, if the gate offers it, else the gate's first track, else none. An approval
  with a track that the gate does not offer is refused. A process with no tracks records
  none. A person's move forward past a gate that offers tracks records the track the same
  way, on the move. The runs that propose a track are the runs since the work item last
  entered the stage. `Stages.track/1` is the track of a work item: the track of its newest
  approval or move that has one, made in its current take in, so a work item taken in again
  starts with none. `gate_decisions.take_in` is the take-in. An approval is refused when a
  verdict of the stage cannot be read from the artifact store, and no track is guessed.
  `stage_skips` can record the condition that
  passed an entry or a whole stage over as `input` or `track`, with `negated` for an
  `unless`; the record of a stage goes when the stage is entered again.
- A process can declare `tracks`, each with an `id`, a `name` and a `description`, for
  example Standard and Fast track. A gate lists the track ids it offers in `tracks`, and
  a gate of kind `none` offers none. A stage, a loop, a workflow entry and an input take
  `when` and `unless`, each with one condition: `{input: <type>}` or `{track: <id>}`. A
  save is refused for a track id twice, a gate that offers an undeclared track, a `{track}`
  condition that no earlier gate offers, an item with both `when` and `unless`, and any other
  key on an input or a loop. A process
  without `tracks` is saved as before. The stage runner follows the conditions: a stage whose
  condition holds it back is passed over when the work item enters it, before it waits for
  anything, with no run and no gate, and a record of the condition. A loop or an entry held
  back starts no run. A required input held back is not waited for. A person's move into
  a stage runs it whatever its condition. A later approval with another track changes the
  stages that come after it.
- The Workflows page shows the tracks and conditions of a process, read-only. A stage's card
  and its Gate section show `Offers: ...` when its gate offers tracks. A stage, a loop or a
  workflow entry with a condition on a track shows it on its card and in its panel (`Skipped
  on Fast track`, `Runs on Fast track.`, `Runs on Standard only.`, `Runs on Standard or Slow
  only.`), and so does a workflow in a loop. A workflow entry takes an optional `name` of 1 to
  60 characters with at least one letter or sign, shown as `Name: ...` under its row in the
  stage panel. The Details tab lists the tracks, and for a process that declares tracks its
  line reads "Every work item of <workspace> goes through these stages in order, except a
  stage that its track skips. Each save makes a new version." The History says `Tracks
  changed.` when the tracks change, `<stage>: condition changed.` when the `when` or
  `unless` of a stage changes, and `Changed the gate of <stage>: ... Offers: ...` when a gate's tracks
  change, or `... Offers no track.` when a gate stops offering tracks. A change to the
  condition of an input, a loop or an entry shows as a change of the inputs or the sequence.
<!-- /feature -->
- An artifact page that shows videos has a Speed row under each video, with the buttons
  0.5x, 1x, 1.5x and 2x: a click plays the video at that speed, and the pressed button
  shows the speed.
- A test run with `MIX_TEST_PARTITION` set drops its database when it ends, also after a
  failed migration. `scripts/test-run.sh` runs the tests on a new database and drops it
  after a pass, a failure or an interrupt.
- A changes-requested verdict may list run_again points for the next round, and a
  continuation's run configuration lists the paused runs it continues in `resume.runs`.
- A run_again point of a run's verdict may have `fix`, one line on what a person does
  about it: the work item page shows it in place of "Run another round."
- After a gateway restarts, its runs continue: while a run shows Lost and has not ended,
  Qory Apiary accepts requests for it from the gateway that started it, on the same node
  and instance. A run of a workspace's queue still ends 600 seconds after its last
  heartbeat.
- **Cancel run** on the page of a running run, or of a lost run that may still reconnect,
  and on its work item, stops the run: the agent stops at its next report to Qory Apiary.
  What the run already sent stays, is marked as from a cancelled run, and does not count
  for its stage. In a software workspace, a cancelled run's page says which repositories
  the run pushed, or that no push to them was recorded.
- Qory Apiary is one product, under the Apache License 2.0: every instance has what
  was available only under a separate licence before.
  - An instance has any number of organisations, and an organisation any number of
    workspaces: a second workspace no longer stops at “This instance allows one
    workspace per organisation”.
  - Owners and admins reach every workspace of their organisation. A member reaches the
    workspaces they were invited to or added to. An owner or an admin adds a member to
    a workspace, or removes them from one, in **Organisation settings › People**, on
    the member's **Workspaces** page.
  - **Instance settings › Organisations** lists every organisation of the instance, and
    **Instance settings › Accounts** every account, for the instance admins.
  - **Instance settings › Configuration** has **Sign-up**: whether someone without an
    invitation may sign up and create an organisation or an operator. Both are closed
    by default. `SIGNUP_ORGANISATIONS` and `SIGNUP_OPERATORS`, set to `open` or
    `closed`, override the page.
<!-- feature: managed_organisations -->
  - Operators, with the feature `managed_organisations`: an operator's people reach the
    workspaces it operates. Where the feature is on, the organisation that a new instance
    is set up with is an operator.
<!-- /feature -->
<!-- feature: organisation_policy -->
  - The organisation's **Policy**, with the feature `organisation_policy`: rules that
    every workspace of the organisation follows, above each workspace's security
    policy.
<!-- /feature -->
<!-- feature: organisation_variables -->
  - The organisation's secrets and variables, in **Organisation settings › Secrets and
    variables**, with the feature `organisation_variables`: values that every workspace
    of the organisation shares.
<!-- /feature -->

  The three features are on by default: `QORY_FEATURES` set to `all` or `all-…` turns
  them on, and so do the defaults, which apply where it is not set or is empty and no
  features are saved.
  `managed_organisations` needs `observability`, `organisation_policy` needs `security`,
  and `organisation_variables` needs `security` and `secrets`. The guides at `/docs`
  describe each one, and the Instance admins guide describes Instance settings.
- A run's version of the artifact type `mockup` with a `screens.json` is a mockup of
  HTML pages: the version's page shows it under “Mockup”, with the start screen in a
  frame and the list of screens beside it, each a link that opens its screen in the
  frame. The frame has the sandbox with no permission, and each screen is served with
  a policy that lets it run no script and load nothing but `data:` images and fonts.
  The frame's address has a token that Qory Apiary signs for the reader, valid for an
  hour, so the links between screens work inside the sandbox, which sends no session
  cookie. Qory Apiary checks on each request that the reader's session lasts, so
  signing out ends the token, and that the reader may read the work item. The logs
  show `:token` in the token's place. After an hour, reload the page.
  A run's push of a mockup page that runs a script, loads an outside address, sends a
  form or links to a page that is not a screen fails with `422` `invalid_artifact`,
  and its message has the file and the fix. A version of pictures shows as before, under
  “Image”.
- On an integration's page in **Organisation settings › Integrations**, each collection
  assigned to a workspace, such as a repository, has **Unassign** for owners and admins.
  **Unassign** shows a confirmation in the row's place, then unassigns the collection:
  its tickets leave the workspace's Backlog, and work items taken in from it stay where
  they are. After **Unassign**, the row keeps its place until the list sorts again: when
  the page loads again, when you open another page, view, search or filter, or after
  **Assign to workspace**. In a list filtered by workspace, the row leaves the list. A row
  on a deleted workspace shows “Deleted, purged on” and the day under the workspace's
  name, and has **Unassign** too.
- An organisation with no workspace shows the kind cards on its overview,
  `/<organisation>`, under “What will your first workspace do?”, and
  `/<organisation>/workspaces/new` shows them under “What will this workspace do?”.
  Each card is a link to the kind's page, such as `/acme/workspaces/new/qory.software`,
  which shows the kind's stages, its summary and how it works. **Create workspace** on
  that page creates the workspace, named after its kind, such as “Software factory” at
  `/acme/software-factory`, then “Software factory 2”, and opens its step **Name**. A
  workspace's address follows its name: a rename, on **Name** or in
  Workspace settings, changes it, and links to the old address stop working, with no
  redirect. A name whose address another workspace has, or Qory Apiary keeps, is
  refused, never numbered: “Choose another name. Another workspace already has the
  address /acme/payments.”
<!-- feature: factory -->
- `/<organisation>/workspaces/new` shows one card for each template, in groups: the Qory
  harness, the organisation's shared harness, the sources assigned to it, and its connected
  repositories. A card opens the template's page, `/<organisation>/workspaces/new/<key>`,
  with the harness the template is read from. **Create workspace** on that page makes
  the workspace from that template.
<!-- /feature -->
- An instance admin can change the name, summary and “How it works” of each workspace
  type in Instance settings › Workspace types › **Details**. Each save makes a new version
  and an audit entry. A blank field shows the text that Qory Apiary ships.
<!-- feature: workflow_model -->
- The stages canvas lays the stages out from top to bottom on a dotted background, and
  fills the window beside its side panel. **Focus** (`f`) and **Full screen** enlarge it.
  On a workspace type's page the canvas is view-only. Workspace settings › Workflows and
  Instance settings › Workspace types show the canvas on a **Stages** tab and the other
  settings on a **Details** tab.
- With this feature on, the settings menu lists **Workflows**, at `/settings/workflows`, the
  page that sets the stages. It replaces **Stages** at `/settings/stages`, which is gone,
  with no redirect. The settings menu lists **Harness** with this feature on or off.
- With this feature on, the Harness page shows the commit in use and the process version
  under **Version**, and “main is now at 4960195” where the branch the harness follows
  is at another commit. For a harness that follows a branch, it has the switch **Keep
  the process at the latest**: on by default, and off by default for a workspace whose
  first process version is a version of its workspace type that an instance admin saved.
  With the switch on, each new
  commit on that branch is saved as a new version of the stages. Edits saved on the
  Workflows page turn the switch off.
- **Update from harness** on the Harness page compares the current version of the
  stages with the process at the version the workspace follows: the changed stages,
  the artifact types it adds and a changed stack. **Save** saves it as the current
  version, copies the stack and turns the switch on again. **Try first** saves it as a
  trial with the artifact types, and copies no stack; making that trial current copies
  the stack and turns the switch on.
  Where the process came from another harness, the comparison takes the one template
  of the workspace's type that the harness repository has.
- A work item is always in its workspace's current process. A save, a version made
  current and an update from the harness apply to every open work item at once: it keeps
  its stage, approvals, outputs, rounds and track, and its next run uses the newest
  process. A waiting run moves to it too. A run that a machine has finishes with what it
  started with, and its page's Details show the version of its process. Where an update
  removes the stage a work item is in, the work item reads
  “Its stage was removed. Move it to another stage.”
- A run on a harness that follows a branch uses the branch's newest commit, read when a
  machine claims the run, also where the workspace's process is fixed. For a workspace
  with **Keep the process at the latest** on, that commit's process is saved first. A
  harness fixed to a tag or a commit stays there. The Workflows page lists the workflows
  of the newest commit. Where a harness repository cannot be read then, the run starts at
  the commit read in the 10 minutes before.
- While a workspace has a trial process version, the dialog that starts a run has the
  field **Process version**, for owners and admins: **Current** or **Trial 4**. The runs
  that Qory Apiary starts after a trial run use the same trial, until a member starts a
  run. This replaces the form that assigned work items to a trial.
- Workflows › **Details** shows the harness with the commit the current version came
  from, and **Open Harness**. Its History lists a version saved from the harness as
  “Updated from main at 4960195”, with a person's name before it when a person saved
  it, and the stages and artifact types it changed.
- Each stage has an optional **Description** under its name in the stage editor: plain
  text of at most 500 characters, with line breaks. A stage's card on the canvas shows it
  under the name, cut to three lines. A template's `process.yaml` may set `description` on
  a stage.
- A run's `notes` in `GET work-item` list an escalation that a member accepted, also
  with no note, with `resolution: "accepted"` and its `note` or null. Before, an accepted
  escalation reached the run only with a note, and the note did not say it was accepted.
- A workflow entry may have a `return` key: `stage`, an earlier stage or
  the entry's stage, in a stage with `shared_run: true` too, and `limit`, 1 to 10, 2 by
  default. Outside a loop, when the entry's run asks for changes, the work item returns to
  that stage and starts at its first entry; in a shared run, the run ends and a new run starts there.
  After `limit` returns of the entry's runs in one take in, the next run that asks for
  changes escalates to a member, with the count of returns, "Went back 2 times, the
  limit.", then the run's points; the escalation's **Move back** stands for the return's
  stage: an earlier stage, or the entry's stage, which the list names "Build, from its
  first step" and which a Move back enters again at its first entry. A return goes ahead
  whatever a member approved or accepted.
  Comments sent at the gate of the entry's stage also return the work item to that
  stage's first entry, where it is an earlier stage, and are not counted. The stage
  editor shows the return under every workflow outside a loop, in every stage: **On
  changes requested, return to** offers **Do not return**, each earlier stage by name,
  and **This stage, from the start**, the only stage to return to in the first stage.
  With **Do not return** the fold shows only the select (`On changes requested: do not
  return`); picking a stage sets **Returns at most** to 2. The editor shows an error for
  a number outside 1 to 10 and, for a later or a removed stage, "Pick this stage or an
  earlier one." The card on the canvas of a workflow with a return has the line `Returns
  to <stage>, at most <n> times`, or `Returns to this stage, from the start, at most <n>
  times`, under its name.
- A workflow entry in a loop may have the `return` key too, with `stage` the entry's
  stage and `limit` as outside a loop. A point of a `changes-requested` verdict may have
  the action `go_back`, with `text` and an optional `fix`; the verdict schema refuses it
  with `escalate` and with `passed`. When a run of such an entry ends `changes-requested`
  with a `go_back` point, the work item returns to the first entry of the stage, from any
  workflow of the loop and in any round, as a return outside a loop does: the run ends, a
  new run starts, every loop starts at round 1, and the next run reads the verdict with
  `"from": "return"`. Each entry counts its returns; at its `limit` the next go-back
  escalates with "Went back 2 times, the limit.", then the run's points. A
  `changes-requested` with no `go_back` point, and a `go_back` point of an entry with no
  `return`, goes round the loop as before: such a `go_back` point counts as a `run_again`
  point. The stage editor shows the return under a workflow in a loop:
  **On a request to go back, return to** offers **Do not return** and **This stage, from
  the start**, and the line reads `On a request to go back: do not return` or `On a
  request to go back: return to this stage, from the start, at most <n> returns`; a save with another
  stage fails with "In a loop, pick this stage or Do not return." The card on the canvas
  has the return's line under the workflow in the loop.
- After a run's return (the `return` key above), or a member's **Move back** on an
  escalation of a run, which counts no return, `inputs` in `GET work-item` also lists,
  for each run of the stage the work item entered, the newest `verdict` and the newest
  `verification` that the returning or escalated run made, with `"from": "return"` and
  `"required": false`; a type with no version has no entry. The entries stay until the
  entered stage's gate passes again (an approval of that stage) or the work item leaves
  that stage by a move, after the return; comments sent at its gate and a decision in
  another stage end nothing. A later return or Move back lists its newer versions. No approval lists
  these versions, an entry is left out when an input above it already has that version,
  and the findings are not a person's note: `notes` is the same as before.
- A workflow entry or an output of a stage may set `when: {input: <type>}`. The entry
  runs only when the version of that type that the stage reads has a file of more than
  0 bytes; otherwise no run starts for it, and the stage's tab lists it in the runs fold
  with the reason, such as “No demo scenarios: capture-demos did not run.”, also in an
  earlier take in's fold. An output with the key is then not required. A loop whose every
  entry is passed over is passed over too, and a stage does not wait for an undeclared
  workflow whose entry is passed over. A save is refused where the type is no output of
  an earlier stage, with the entry or output, the stage and the type in the message.
- A workflow has a third access level, `write-no-push`: a run with a writable checkout
  and no push credential, for a workflow that starts the app and runs checks on a branch
  it must not change. A stack's `workflows.<name>.access` may be `read`, `write-no-push`
  or `write`, and the run's documents have it as `access`. The run's work credential has
  read access, as for `read`. A workflow entry of a stage in `process.yaml` may set
  `access: read` or `access: write-no-push` to lower the level the stack declares; the run
  has the lower of the two. A run of a stage whose version has no entry for its workflow
  has `read`. The run contract is vendored at integrations `f00e38a`, and the
  integration contract at `8f7e990`, whose contract files are the same.
- Workspace settings › Workflows: under the Machine type line, the row of a workflow the
  harness lists has one line with the access level of its runs, with no **Change**:
  “Access: Read only (set by the harness)”, or Write, no push or Write and push for the
  level the harness declares. Where the stage's entry in `process.yaml` has a lower level,
  the line is “Access: Read only (set for this stage; the harness allows Write and
  push)”. The row of a workflow the harness does not list has no Access line.
<!-- /feature -->
- An address under an organisation that matches no workspace the person reaches, such as
  an old address after a rename, shows inside the app's layout, with status 404: “You
  have no workspace at this address in Acme. Its address changes when the workspace is
  renamed.”, then the workspaces of Acme the person can open, as links. New workspace for
  a person who may not create one shows, the same way and with no kind cards, the line
  on the workspace limit where the organisation has as many workspaces as the instance
  allows, else who creates workspaces. An organisation the person does not reach still
  shows the plain “Not Found”.
- Organisation settings › Workspaces shows each workspace's address, `/acme/payments`,
  beside its name; with no workspace, it shows “Acme has no workspace yet.” and a link
  to the overview, in place of the empty list.
- On every page of a workspace, the sidebar's first line is the organisation's name, a
  link to the organisation's overview.
- An instance admin can rename the product in Instance settings › General: the browser
  tab, the sidebar, the log-in pages and every email show the name, with “Powered by Qory
  Apiary” beside it.
- An instance admin can change, in Instance settings › Configuration, how long the audit
  log keeps an entry and the IP address it came from, the grace period before a deleted
  workspace or organisation is purged, and the invitations an organisation makes a day:
  each part a form with its Save, after a recent sign-in. A variable of the server's
  environment that is set, `AUDIT_RETENTION_DAYS`, `AUDIT_ADDRESS_RETENTION_DAYS`,
  `DELETION_GRACE_DAYS` or `INVITATIONS_PER_DAY`, still wins, and the page shows its value
  read only; one set empty counts as not set. A shorter retention applies at the next
  daily job, a new grace period to what is deleted after it, and a new number of
  invitations at once. Each change is an `instance.configure` entry in the trail of the
  instance's organisation, with the values before and after.
- `bin/apiary eval 'Apiary.Release.demo()'` loads synthetic runs, people and nodes into a new
  instance set up with the organisation name Acme, to try Qory Apiary with data in it
  (`guides/install.md`, "Load the demo into a test instance"). It writes nothing when the
  instance is not set up, its organisation is not Acme, or its workspace Main already has
  runs or nodes.
- Qory Apiary keeps each step of a run from `dev.qory.run.step_started` and
  `dev.qory.run.step_exited`: a fetch, compose, image, setup, join or wall, with its state,
  exit code and duration, and its log lines under the step's number.
- A run's page shows **Run**, the run as one list of steps, on every pool, with its total
  time and a heading with the pool and the run's state, such as “Run on Qory Pool ·
  Failed”: **Queue run** and **Request machine**, with the pool and the machine type, for
  a run a node pool claimed; **Start machine**; **Prepare machine**, a row for each step
  that ran before the first agent session, except the joins and walls; **Start run**;
  for each agent session, **Start session: <workflow>**, such as “Start session: Plan
  implementation”, with **Prepare the session**, the session's join and wall and any step
  that ran after the start of the session before, **Run the agent**, with when the
  session started and finished, its result and its model, which opens to that session's
  events and its **Main session** row, open while the run runs and closed once it has
  ended, and **Save the outputs**, with the artifact versions the session saved and its
  push steps; **Stop the run**; and **Stop machine**.
  A session whose runtime is not Claude Code shows, above its events, that only Claude
  Code sends session events and where its output and connections are. A prebuild run
  from before prebuild runs were removed (Removed, below) has **Build the image**, its
  session, with its join as **Start the build**, and **Save the outputs**, the image it
  built, as steps of the run, with no Start session. Each top-level row shows its time
  and how long it took; the rows inside a step show no times. After a failed step, the steps that did not run show as **Skipped** until a
  step after it runs; **Stop machine** still shows its result. The step that copies the
  run's work back, and the join and wall steps of the helper session it starts, have no
  row.
  Owners, admins and members open a step's row to read its output. A
  failed step's row is open, with what happened and no advice, such as “Start the wall
  failed with exit code 125.” “How it ended” in the header shows the same line, or the
  line of a failed push; when the copy of the run's work back fails, it reads “The run's
  work did not come back from the machine.” A run that stopped before its session
  started has no note after the list. An instance admin also reads the machine log
  under **Start machine**. The list updates without a reload while the run runs.
- A run whose pull of its image ends with `image_access_denied`, `image_rate_limited` or
  `image_registry_unreachable` shows the failed step under **Pull the images** and ends
  as any failed run does: it queues no build and no run again.
- **Stop machine** shows what the node pool reported about removing the run's
  machine: "Machine removal requested" or "Removal failed: the machine still exists",
  or, once the machine is gone, how long the removal took and why: "Run ended" or
  "Keep-alive lost". With no report, a run that ended shows "Waiting for a report" for
  15 minutes, then "No removal report". A run on a permanent machine ends with **Machine
  stays registered** in place of **Stop machine**. A pool's starter reports at
  `POST /v1/dispatches/<dispatch_id>/machine-end`, and the audit log records its first
  report, its first failed removal and the removal.
- **Copy diagnostics**, in the menu of a run's page, copies the run's diagnostics as
  JSON, for owners, admins and members who may read the run's log. The diagnostics
  contain the run with its machine type and that type's name, its queue entry and
  claim, how its machine was prepared, its latest 5,000 events at most, the output that
  belongs to no step, its last 4 MiB, the output of each step, and the secrets found
  printed in the run, at most 8 MiB in all. Only an instance admin's copy contains the
  machine logs. A copy contains no key, no run code and no variable value, only the
  variables' names. Text is copied as Qory Apiary stored it, so a secret a run printed is
  in the copy. When the copy fails, the menu shows the fix first, such as “Sign in again,
  then copy again. Your session ended.”
- Instance settings › **Diagnostics keys**, for instance admins, lists the diagnostics
  keys. With a diagnostics key, a computer reads the runs on this instance, their
  diagnostics, and the names and values of variables, never a secret's value. Nothing
  else. It reads the diagnostics at `GET /v1/runs/<run id>/diagnostics`, in a
  request signed with the key. **Get the command**, after a recent sign-in, shows
  `qory apiary enrol <address> <code>` with **Copy command**: the code starts with
  `qecd_` and works once, within 15 minutes, and the computer makes the key and sends
  Qory Apiary only its public half. Each key shows who made it, when, when it was last
  used, and **Revoke…**. An instance has at most 20 diagnostics keys. The audit log
  records each code, each key added and each key revoked.
- A diagnostics key also lists the runs of the instance at `GET /v1/runs`, in a request
  signed with the key, 25 runs to a page by default and 100 at most, the last created
  first. Each run shows its id, number, organisation, workspace, state and creation time,
  and, where the run has them, its workflow, work item, reason, start time and duration.
  The query narrows the list to a workspace, such as `workspace=example-org/example`, a
  work item of that workspace, a workflow, a state, or the runs created since a time
  (`since`). `before`, set to the answer's `next`, reads the next page. A query gets
  `400` with the name of the parameter for a parameter that is unknown, given twice,
  empty or outside its rule, for `work_item` without `workspace`, for a workspace that
  does not exist, and for a `before` that is the id of no run.
  Qory Apiary records no read of a run for the list.
- A diagnostics key reads every event of a long run, page by page:
  `GET /v1/runs/<run id>/diagnostics?events_before=<sequence>` returns the latest events
  below that sequence, at most 5,000 and 8 MiB, and `events_omitted`, the number of earlier
  ones. A value that is not a whole number from 1 to 9223372036854775807, and the parameter
  given twice, get `400` `invalid_request`. The diagnostics contract is vendored at
  integrations `e1182f55`.
<!-- feature: secrets -->
- A diagnostics key lists the variables and secrets of an organisation, a workspace or a
  target at `GET /v1/variables?scope=example-org/example`, in a request signed with the
  key. Each name shows where its value is set, whether it is locked and whether it is a
  secret, and a variable's value. A secret's value is never shown.
<!-- /feature -->
- Qory Apiary scans the text a run stores, as it arrives, for keys of a known form: Qory
  Apiary's keys and codes, and Anthropic, OpenAI, GitHub and GitLab tokens. It scans the
  run's output, its events, its machine log and the reason its machine was released. It
  stores where each key is, never the key, at most 1,000 for a run's output and events,
  and 1,000 each for its machine log and release reason. In the diagnostics, each one
  found has the line “This secret is compromised: it was printed into the run's log.
  Replace it.”, or the same with the event, the machine log or the release reason as the
  place. Text stored before the upgrade is not scanned.
- `QORY_SETUP_CODE_SHA256` takes the SHA-256 of a set-up code that the install makes. With
  it set, the log shows no set-up link, and the code sets the instance up once
  (`guides/install.md`).
- **Connect Qory Apiary**, at `/instance/set-up`, opens after the set-up link, one step a
  page. Its **Mail** step has the form of Instance settings › Mail: **Save and send a
  test** saves the mail server and emails a test link, and **Skip** leaves mail for later.
  Where the server's environment sets mail, the page has no **Mail** step, because there
  is nothing to configure. Each sign-in of an instance admin opens this page until an
  instance admin finishes or skips its last step. On an instance set up before the
  upgrade, the next sign-in of an instance admin opens it too. Where the page has no
  step, a sign-in of an instance admin opens what it opens for anyone else.
- Instance settings › Mail and the **Mail** step of **Connect Qory Apiary** show the last
  test send, also after a reload: when the link was sent and until when it works, or the
  fix first, by cause, such as “Check the username and password, and that the relay allows
  this server's IP address, then send the test link again. The log-in to the relay failed
  at 30 Oct 2026, 14:02:09 UTC.” While mail waits for the link, the instance admin who
  saved the settings has **Send the test link again**, which ends the old link and sends
  another through the saved settings, with no change to a setting. Qory Apiary sends at
  most one test link a minute, for a save and a resend alike. The **Mail** step is done
  once mail is on or the last test link was sent. Qory Apiary stores the time, the result
  and the relay's reply code of the last send, never the relay's text. In Activity, a save
  is “Saved the mail settings and started a test send”.
- While an organisation has no workspace, its owners and admins invite people from
  **People** into the organisation. The invitation page and the sign-up show the
  organisation's name, and **People** lists the invitation with **None** as its workspace.
  Accepting it opens the organisation's overview. Once the organisation has a workspace,
  an invitation needs a workspace again.
- Each page of the set-up with more than one step shows a list of the steps of its part,
  with the part's count. The instance set-up, which an instance admin goes through once,
  has **Your account** and the steps under **Connect Qory Apiary**. The sign-up lists
  **Your account**, then the workspace's steps, with no heading. Above the list, “Step 1
  of 2” and a bar; below 1280 px the list is a bar with **All steps**. A step done or
  skipped is a link to it where it has a page, once you are signed in; **Your account** is
  not. **Back** at the foot of a form opens the step before in the same part, and each
  step has an address, such as `/instance/set-up?step=mail` and
  `/<organisation>/<workspace>/set-up/name`. The page of a workspace's step shows no list:
  with the `factory` feature, the workspace's sidebar lists its steps. A person who waits
  for another to create the first workspace sees no list.
- The organisation's overview moves on without a reload when another person creates the
  organisation's first workspace while it shows the kind cards or the line for a person
  who waits.
- An edition can change the set-up's steps and their notes, and, for a person who waits
  for the first workspace, the line on the organisation's overview, “An owner of Acme
  creates the first workspace.” in the core, through the callbacks `set_up_steps/2` and
  `first_workspace_waiting_line/1` of `Apiary.Edition`, and the line of New workspace
  where the organisation has as many workspaces as the edition allows, through
  `workspace_limit_line/1`. The core keeps its steps.
- The kind cards show a card for each workspace type, with what you do in that kind of
  workspace, what you connect, and **Choose**. This release has one type, **Software
  factory**: “Agents change code in your repositories. You connect: where work comes
  from, where changes go, a model.” `/<organisation>/workspaces/new` is where an owner
  adds a workspace where the instance allows another. Where the organisation has as many
  workspaces as the instance allows, that page is headed “New workspace” and shows, in an
  information notice in place of the cards, “This instance allows one workspace per
  organisation, and Acme has it.” Only owners see the cards: anyone else reads who creates
  the first workspace, and `/<organisation>/workspaces/new` is not found for them. Each
  workspace stores the type it was made from.
<!-- feature: factory -->
- **Connect Qory Apiary** has a step for each adapter that **Instance settings ›
  Adapters** lists, before **Mail** where the page has that step. Where an adapter's
  description has steps for setting it up or connecting it, that step and the workspace
  set-up's **Work sources** and **Destinations** list them in the column **About this
  step**, under **In the new tab** or **On** and the adapter's name. Qory Apiary stores
  those steps at each start of the adapter.
- After a kind's card, the workspace set-up has 7 steps: **Name**, **Work sources**,
  **Destinations**, **Model**, **Harness**, **Machines** and **Test run**. **Choose** on
  the card creates the workspace, **Name** renames it, and each later step sets up that
  workspace. Each step is a page of the workspace, such as `/acme/main/set-up/harness`,
  and opens in any order; an address with a step you do not see is not found. **Work
  sources**, **Destinations**, **Model** and **Harness** each show where you change them
  later, such as “You can change this later in Workspace settings › Harness.” Where the
  edition allows more than one workspace, a workspace added later goes through the same 7
  steps.
- Where the edition shows the setting “Available to every workspace in Acme”, **Model**,
  and **Harness** for a harness repository, list first what the organisation shares,
  under “Shared in Acme”, each marked “· every workspace”. On **Model**, **Provider** lists
  each model provider with a key that applies to every workspace, then the providers of
  the workspace alone and **Add a key**; the first is chosen while the workspace has no
  model choice. On **Harness**, a harness repository the organisation shares comes
  first, chosen while the workspace has no saved choice, with its version as text under
  it, such as “triage · acme/harness · main”. Where the organisation shares the Qory
  harness, **Harness** shows the plain **Qory harness** row, with no mark and no
  heading, and **Version** under it while **Qory harness** is chosen. **Continue** with
  the shared harness chosen removes the workspace's saved choice, so its runs use the
  shared harness. **Continue** with **Qory harness** at the version of the shared Qory
  harness does the same where the workspace has no saved choice, or its saved Qory
  harness is at the same commit. With any other choice,
  **Continue** saves the workspace's choice, also where it is the same as a shared
  harness repository, so a later change of the shared harness leaves the workspace's
  harness as it is. With nothing shared, neither step shows the heading.
- **Work sources**, “Where does work for Main come from?”, shows a card for each account
  that the organisation's connections reach, of the adapters that bring tickets for the
  workspace's type. **Destinations**, “Which repositories may runs in Main change?”,
  shows one for each account of the adapters with repositories that runs can change. A
  card shows the adapter and the account, such as “GitHub · acme”, how many of the
  account's collections the workspace has, such as “2 of 14 repositories”, or “All
  repositories”, and **Choose**. An adapter connected with no account yet shows
  **Connected**, and one whose connection is pending **Connecting…**. With nothing
  connected, owners and admins see on the step the adapters the instance has set up for
  the workspace's type, each with **Not connected**, or **Connecting…** while the
  connection is pending, and **Connect**, which returns to the step after the adapter's
  steps. Once the step has a card or a **Connected** line, **Connect another source**, or
  **Connect another destination**, opens a page of the step,
  `/acme/main/set-up/sources/connect`, with the adapters not connected yet, or “Every
  system is connected.” **Back** on that page, and on the chooser, returns to the step,
  and the breadcrumb shows the step, a link to it, then the page: “Work sources /
  Connect another source”. **About work sources** shows “Bring tickets in from a system
  such as an issue tracker. Owners and admins of Acme connect it once for the
  organisation.” and “Connect opens the system in this tab. After its steps, it sends
  you back here.”
  Anyone else sees no **Connect** and reads “Only owners and admins of Acme connect work
  sources.”, or “… connect destinations.” A connection to an adapter is the
  organisation's and serves every workspace, so its **Connect** has no setting of where
  it applies: one connection to GitHub serves both steps of every workspace. With no
  adapter to list, the step shows “No work source for this type is set up on this
  instance. An instance admin sets one up in Instance settings › Adapters.”, or the same
  for a work destination. The step updates without a reload.
- **Choose** opens “Choose repositories · GitHub · acme”, at
  `/acme/main/set-up/sources/choose?grant=<id>`, with two choices, in the
  adapter's word for its collections. **All repositories, including new ones** assigns
  to the workspace every repository of the account that no other workspace has. It also
  assigns each one the adapter lists for the account later. **Only selected** lists the
  account's repositories 50 to a page, with the search field **Find a repository** and a
  count, such as “3 selected”. Each row has a checkbox, and one in the table head
  selects every row shown. A repository of another workspace has no checkbox and shows
  “In Billing (cannot be ticked)”. The selection stays across pages and searches until
  **Save**, which saves it and returns to the step; **Back** returns without saving. The
  chooser opens on **All** while the workspace has All for the account, else on **Only
  selected**, with the workspace's repositories ticked. While another workspace has All
  for the account, the chooser shows **Only selected** alone, and “All new repositories
  of acme go to Billing.” In **Destinations**, while **Work sources** has All for the
  account, it shows **All** alone, and “Work sources is set to All for acme. Change it
  there first.” All in **Work sources** turns on the Backlog of each repository it
  assigns to the workspace. All in **Destinations** leaves it off on one that was in no
  workspace. Only where the adapter sent a line on its access, the chooser shows “Not
  listed?” and that line, with **Change access** for owners and admins. **Change
  access** opens the adapter's install for the connection, and returns to the step.
  Owners and admins choose; anyone else sees the choices disabled, no **Save**, and who
  may choose.
- A collection joins a workspace only through **All** or a tick. Qory Apiary assigns a
  collection that the adapter lists later to the workspace with All for its account,
  and leaves it in no workspace where none has All, also in an organisation with one
  workspace. The end of the account's grant or of the connection, and the purge of a
  deleted workspace, remove that All.
- **Work sources** is done once a collection is the workspace's with its Backlog on, and
  **Destinations** once a repository is the workspace's.
- **Workspace settings › Work sources**, “Which work sources does Main use?”, and
  **› Destinations**, “Which repositories may runs in Main change?”, show the same cards
  as the set-up's steps, with **Connect a source** or **Connect a destination** for
  owners and admins, which reads **Connect another …** once the page has a card or a
  **Connected** line. Anyone else reads the step's line, such as “Only owners and admins
  of Acme connect work sources.” **Choose** opens the same chooser in the workspace's settings, at
  `/acme/main/settings/choose?step=sources&grant=<id>`. Its **Save** and **Back** return
  to the settings page. **Connect** and **Change access** return to the set-up's step of
  the workspace. Under **Only selected**, ticking a work source assigns it to the
  workspace and turns its Backlog on. Unticking it turns its Backlog off, and removes it
  from the workspace unless it is a repository, which stays a destination. Ticking a
  destination assigns it to the workspace, with its Backlog off unless it is chosen as a
  work source. Unticking a destination removes it from the workspace and stops its
  tickets. Owners and admins choose; owners, admins and members read the settings pages.
- **Model**, “Which models do runs in Main use?”, has three fields. **Provider** lists each
  model provider with a key that reaches the workspace, by its name, then **Add a key**.
  A provider that works with no runtime shows “<Provider> works with no runtime in
  this version of Qory. Pick another provider.” under **Provider**, and **Continue** is
  disabled.
  **Add a key** is the one option where there is no provider to reuse. It opens
  **Kind of provider**, **Key**, and an address for a provider that needs one, as **Organisation
  settings › Model providers** does. It adds the provider for the workspace: its key is a
  secret of the workspace, and the provider reaches that workspace alone. Under **Key**:
  “Qory Apiary stores the key encrypted, and nobody can view it again. You can replace it
  in Settings › Secrets and variables.” **Model and effort per tier**, as on **Workspace
  settings › Model**, has a **Model** and an **Effort** for each of Thinking, Balanced and
  Light, from the provider's suggested models; with the feature `model_proxies` on, a
  provider whose description lists no models, such as LiteLLM, shows **Model per tier**,
  with a text field per tier and no **Effort**; a workspace's choice of such a provider
  shows the same with the feature off. **Runtime** follows the tiers, as on **Workspace
  settings › Model**. A change of provider empties the tiers. A tier whose model id or
  effort a save refuses shows the refusal under its field.
  **Continue**, enabled once every tier has a model and no tier is refused, saves the
  workspace's model choice: the provider, whose keys runs take, the runtime the step
  shows, and the tiers,
  with the Thinking tier's model and effort as the choice's; with nothing changed it saves
  nothing. Add a key adds the provider and saves the choice together: when the save of the
  choice is refused, no provider and no key are added. **Workspace settings › Model**
  shows that choice. Where the edition shows “Available to every workspace in Acme”, two
  workspaces can reuse one key and choose different models. The step is done once the
  workspace has a model choice whose provider reaches the workspace and has a key. Where
  **Continue** is refused for a fallback kept on **Workspace settings › Model**, the step
  shows one line under its form: “Change a fallback in Workspace settings › Model. Choose
  another provider: Northwind Claude is not used in this workspace.”, the place a link
  to that page. Owners and admins fill it in. For a Claude subscription, **About
  models** shows `claude setup-token` on a separate line, with **Copy command**.
- **Harness**, “Which harness do runs in Main use?”, sets the harness of the
  workspace's runs. **About harnesses** explains what a harness is, which harness a run
  uses, and the versions. The choices are two: **Qory harness**, with **Version**,
  **Always the latest on** a branch, `main` unless you change it, or **A fixed version**,
  a tag or a commit; or **A harness repository**:
  a **Repository** from a searchable list of the connected repositories, a
  **Stack** it exports, and **Version**, **Always the latest on** a branch, `main` unless
  you change it, or **A fixed version**, a tag or a commit. Where the repository exports
  no stack, “acme/tools exports no stack. Add a qory.yaml or harness.yaml at its root
  that lists the stack under exports.” takes the place of **Stack**. Where the
  organisation has no connected repository, “Acme has no connected repository. Connect a
  work source to pick one.” shows under **Repository**. Where an adapter of the connected
  repositories has no call address, or one Qory Apiary does not call, its repositories
  are not listed, and **Repository** shows, before any pick, a line for that adapter,
  such as “Qory Apiary cannot read the repositories of the GitHub adapter: the adapter
  has no call address. An instance admin sets the call address. The Qory harness needs
  no call address.”
  **Continue** saves the choice. The save reads the branch, tag or commit. Where Qory
  Apiary does not read the stacks of a harness source, or does not save it, the Harness
  step, **Workflow** and the form of **A stack of another repository…** show the cause
  and what to do, with no address, host or IP of the instance's set-up. A call to an
  adapter that fails shows its cause, such as “The GitHub adapter did not answer within
  10 seconds. Try again. If it repeats, an instance admin checks that the adapter is
  running.” The other main causes are a version the repository does not have, with
  “acme/tools has no branch, tag or commit named v9. Correct the version.”; a listed
  stack with no stack file, with “acme/tools lists the stack web under exports, but
  stacks/web has no qory-stack.yaml. Add that file.”; a file that is not valid, with
  “Correct qory.yaml in acme/tools:” and the rule; an address, folder or version in a
  form Qory Apiary does not read, with the rule it breaks, such as “A branch, tag or
  commit name has 1 to 255 letters, digits, dots, underscores, slashes and hyphens, and
  no spaces.”; a harness whose content breaks a rule, with “Correct the
  harness in acme/tools:” and the rule, such as “it has no harness file and no harness is
  set”; and an error in Qory Apiary, with “Qory Apiary could not read acme/tools because
  of an error in Qory Apiary. Try again. If it repeats, tell an instance admin.” A run on
  a branch uses the branch's newest commit when a machine claims the run. A workspace
  with no saved choice uses the Qory harness. Owners and admins choose. The test run
  keeps its built-in harness.
- Under the choices, **Repositories** lists the workspace's repositories from
  **Destinations**, each with a **Stack**: **Workspace's harness** until you choose
  another, a stack the workspace's harness exports, or **A stack of another
  repository…**, which opens **Repository**, **Stack** and **Version**, and also offers the
  harness sources an instance admin assigned and a **Public address**. A chosen stack
  shows as “review · acme/tools · main”. A stack from the workspace's harness follows the
  workspace's version; when the workspace's harness moves to another repository, the row
  keeps its repository and stack at the version it followed. Owners and admins choose.
  **Workspace's harness** or a stack of the workspace's harness saves at once; the form of
  a stack of another repository saves with **Save**.
- **Repository** narrows the connected repositories as you type. Qory Apiary reads only
  the repository you pick.
- A run's harness is the first of: the repository's root `harness.yaml`, or the
  `harness` section of its root `qory.yaml`, where it extends or defines a stack; the
  stack set for the repository; the workspace's harness choice, else the harness the
  organisation shares; the Qory harness.
- **Machines**, “Which machines run the runs in Main?”, shows the node pools that run
  the workspace's runs: the workspace's pools, or the instance's pool while it has none.
  Each shows “Ready · gateway: <gateway>”, or **Not ready** and why. The reasons are: no
  pool, no active key, a gateway choice of Direct, no gateway, a gateway the pool's runs
  may not go through, or a gateway with no active key. While the workspace has no pool,
  owners and admins choose **Qory Pool**, chosen first, or **A pool for Main**: “Runs in
  Main then wait for this pool, and the Qory Pool stops taking them.” Its **Add pool**
  adds a node pool to the workspace with the workspace's name, cut to 80 characters.
  Where another node of the workspace has that name, the step shows a line to rename
  that node first. Once the workspace has one pool, owners and admins keep the same
  choice, with the workspace's pool chosen. While the instance has no pool, **Qory Pool**
  then shows “Not ready: no pool”, cannot be chosen, and the step offers no removal.
  Otherwise, choosing **Qory Pool** shows “Remove the pool Main? Runs in Main then use
  the Qory Pool.”, with **Remove pool** and **Cancel**. For a pool with an active key, it
  also shows “The machines in Main stop taking runs, because the pool's access key is
  revoked.” **Remove pool** deletes the pool, and the instance's pool runs the
  workspace's runs again. With 2 pools or more, and for anyone else, the step shows the
  pools with no choice and offers no removal. On a pool of the workspace with fewer than
  2 active keys, **Get the command** makes an enrolment code. The step then shows “On
  the machine for the pool Main, run:” and the enrol command on a separate line with
  **Copy command**, until the code expires or a machine enrols with it; **Get a new
  command** makes another. Under the enrol command, the step shows “Run this on the
  Linux machine with Docker that runs the runs in Main. It joins that machine to the
  pool Main. Install qory there first:” and the install command on a separate line with
  **Copy command**:

  ```sh
  curl -fsSL https://raw.githubusercontent.com/qoryai/qory/main/install.sh | sh
  ```

  Under a Qory Pool that is not ready, an instance admin has **Check the Qory Pool and
  Qory Gateway**; anyone else sees no Qory Pool on this step; whoever may add a pool is
  offered only a pool for the workspace. For a pool of the workspace, owners and admins have its name as a
  link to its page. Anyone else reads who acts: “Only owners and admins add a pool and
  join a machine to it.” While the workspace has no pool, anyone who may not add one sees
  a ready Qory Pool, read only. The step is done once a pool is ready. **About
  this step** explains what a pool does, which pool takes the workspace's runs, what
  makes a pool ready, and that every run gets an isolated environment.
- **Test run**, “Run a test”, makes a test work item of the line in **Say hi to your
  agent** with **Run the test**, with no work source; owners, admins and members run it
  once a pool that serves the workspace is ready. Before that, the step shows “Runs need
  a ready pool. See Machines.”, and **See Machines** opens that step. **About test runs**
  explains when the test passes, which harness the test run uses, and that the set-up of
  the workspace is finished once the test passes. The test run uses a
  harness built into Qory Apiary: qory's `examples/hello` at a fixed commit, workflow
  `hello`, which the machine fetches from github.com without a credential. The step
  shows “The test run is queued for a machine.”, then “The test run is running.”,
  without a reload, with **See the run** once a machine has registered the run. It shows
  what to fix first when no machine takes the run within 5 minutes, the gateway has no
  model key, or the run sends nothing for 10 minutes. Once the test run passes, **Go to
  Main** opens the workspace. **Work items** lists each test work item with the mark
  **Test**.
- When the set-up's test run fails, the **Test run** step shows why and what fixes it, by
  cause, with **Run the test** above it. A test run that stopped while its machine was
  prepared shows “The test run stopped at <step>.”, the cause line of the run's steps,
  and **Open the run's steps**. A test run that ended shows how, such as “The test run
  failed after the session started: <reason>.” or “The test run failed: the run's settings
  did not pass a check on the machine (image_unknown).”, with **See the run**. A test run
  that ended before a machine started it shows the fix where the set-up has one: shorten
  the line in **Say hi to your agent**, or choose the model again on the **Model** step.
  Else the step shows “No run was recorded, so this step cannot show why.” For a missing
  model key, the line is “Add a model key on the Model step. The gateway had no model
  key for the run.”
- While a workspace's test run has not passed, every link to the workspace and a sign-in
  open its Overview, which shows “Finish setting up Main”, each step with a check once it
  is done and a link to its page, and **Continue: Model**, to the first step that is not
  done. The workspace's sidebar starts with “Set up · 3 of 7” and a link to each step, the
  page's step current, above its other pages. The organisation's list of workspaces shows
  “Set-up: 3 of 7 steps” under the workspace's name. A person who may not act on a step
  reads who may; on the Overview, “Main is being set up” and “Owners and admins of Acme
  finish the set-up.”, with no **Continue**. Under each step's name, a done step shows its
  value, such as the workspace's name, and Test run “Starts one run to check the
  set-up”. Once the test run has passed, the Overview, the sidebar and the organisation's
  list show no set-up. The workspace's other pages, such as **Backlog** and
  **Runs**, open whatever the state of its set-up.
- **Organisation settings › Model providers** lists the organisation's model providers,
  and **New model provider** adds one with its key, and an address for a provider that
  needs one, such as LiteLLM, which it lists only with the feature `model_proxies` on;
  no page shows a key once it is saved. Under **Key**: “Qory
  Apiary stores the key encrypted, and nobody can view it again.” The provider is added
  for one workspace, the one in the help beside the form: “After you save, choose the
  model for Main in Workspace settings › Model.” Its key is a secret of that workspace,
  and it reaches that workspace alone. While the organisation has no workspace, the
  page shows “Set up a workspace first, then add a model provider in its Model step.” in
  place of the form, and adds nothing. For a Claude subscription, **About model
  providers** shows `claude setup-token` on a separate line, with **Copy command**.
  **Workspace settings › Model** sets the default models of the workspace's runs under
  **Default models**: **Provider**, each model provider by its name, such as “Northwind
  Claude”, whose keys runs take, then **Model and effort per tier**, a **Model** and an
  **Effort** for each of Thinking, Balanced and Light, then **Runtime**. **Model**
  suggests the provider's models from the
  models.dev list. With the feature
  `model_proxies` on, a provider whose description lists no models, such as
  LiteLLM, shows **Model per tier**, with a text field per tier for any model id and no
  **Effort**. **Save** is enabled once every tier has a model. **Runtime** lists the
  runtimes that work with the provider. Its line has the provider's title in the
  catalogue, not the provider's name. Where one does, it shows its name and
  “Claude Code is the only runtime that works with Anthropic API key.”; where several do,
  a select, set to the saved runtime, else the first, and “These runtimes work with
  OpenRouter.”. **Provider** lists every model provider, whichever runtime is chosen,
  also one that works with no runtime. A change of **Provider** keeps the runtime while
  the new provider works with it, else takes the first that does. A change of
  **Runtime** keeps the models, and an effort the runtime does not accept goes back to
  “Not set”. A provider that works with no runtime shows “<Provider> works with no
  runtime in this version of Qory. Pick another provider.” under **Provider**, and
  **Save** writes nothing until another provider is chosen. A saved choice whose
  provider's settings no longer fit keeps its provider in **Provider**, with the line of
  why under it; no other provider is chosen in its place, and **Save** writes nothing
  until another provider is chosen. With no model provider, the page shows “Add a model provider in
  Organisation settings › Model providers.” to whoever may add one, and who adds one to
  anyone else. The catalogue of this release has two runtimes, `claude` and `codex`. When the gateway had no model key for a run, the work item page puts “Add a
  model key in Organisation settings › Model providers.” first on the step card,
  Explore's tab and the Thread, in place of “The run ended with an error.”
- **Workspace settings › Secrets and variables** lists the key of each model provider
  added for the workspace among the workspace's secrets, with the provider's name and
  “Model provider key · 1 value”, and a mask in place of each value. Owners and admins
  add, change, rename and delete a key's values there; the secret's name and note stay
  as they are. Deleting the secret fails while the provider uses it, with “Change or add
  a value instead. Model provider Anthropic API key uses this secret, so it cannot be
  deleted.” The gateway receives such a key only for a run of that workspace, its
  provider cannot be the organisation's default model, and purging the workspace deletes
  the provider with the model choices that use it.
- Where an edition shows the setting “Available to every workspace in Acme”, off, the
  **Model** step's **Add a key** and **New model provider** have it: on, the provider is
  the organisation's, reaching every workspace, with its key a secret of the
  organisation. The **Harness** step has it too, except while **Qory harness** is
  chosen: on, with **A harness repository** chosen, **Continue** saves the harness
  repository as the harness the organisation shares, which each workspace with no saved
  choice uses.
  While the organisation shares a harness repository, sharing a second fails, and the
  step shows “Choose the shared harness, or turn off “Available to every workspace in
  Acme”. Acme shares a harness already.” Where Acme shares the Qory harness, sharing a
  harness repository replaces it. The core shows the setting nowhere.
- **Workspace settings › Harness**, at `/settings/harness`, for owners and admins, replaces
  **Workflow** at `/settings/workflow`, which is gone, with no redirect. It shows
  the workspace's harness in the rows **Source**, with the harness's address as a link,
  **Stack** and **Version**, such as “Follows main” or “Tag v2.4.0”. Where the workspace
  has no saved choice, the rows show the harness the organisation shares.
  **Change** opens the two choices of the set-up's **Harness** step, with **Save** and
  **Cancel**. Under the harness, **Repositories** shows the same rows as the Harness
  step, with the same **Stack** field. **About harnesses** also has the Harness step's
  five paragraphs.
  Under it, the page sets the workflow of the workspace's runs, from a harness
  repository: **Workflow source** lists the repositories connected to the organisation, and the
  harness sources an instance admin assigned to it;
  **Enter an address** takes a **Public address**. **Save** sets the workflow the runs
  use; no run reads that source's stack as its harness. When an adapter's result
  marks a repository as public, a run reads it through that adapter with no link to the
  organisation and no credential.
- The documentation at `/docs` describes the `factory` feature: its steps in the guides,
  the variables of the instance's node pool and gateway, and its modules in the module
  reference. An instance without `factory` serves none of that text.
- A run of Explore pushes the proposal, the questions and `review-comments` as artifacts
  of its work item while it runs, through the run API, each with the name `main`.
- A run records a decision on a question it adds, as a question in the state `decided`
  of the questions format, and a member may change the decision by answering the
  question. The run API returns 422 for a push that adds an open question with a
  decision, decides a question already in the questions, changes, drops or adds a
  decision later, changes the question or options of a question with a decision, or its
  context while it stays decided, or gives a decision an option or a run that does not
  match its question.
- On a work item's **Explore** tab, the newest proposal is one Markdown text in the
  frame **Proposal**, under the caption “Version 2”, and after **Approve** “Version 2.
  You approved it 5 minutes ago.” An approved proposal has the badge **Approved**. The
  page draws the text with raw HTML dropped, links only to http, https and mailto
  addresses, and headings two levels down. It shows the PNG, JPEG, GIF, WebP and SVG
  images of the same proposal version, and a reference to a file that version does not
  have as “Image not in this version: …”. A reader not shown the `workflow_model`
  feature sees each image as its words, such as “Image: Checkout page”, with no link.
  The list under the text's last top-level `## Sources` heading is in the fold “Sources
  (3)” at the foot of the frame, closed. Mermaid diagrams of five types are drawn as
  images, in the app's colours: flowchart, state, class and ER diagrams in a hand-drawn
  look; sequence diagrams in Mermaid's classic look. Each has its source in the fold
  “Diagram source”; the settings a diagram sets, in a directive or front matter, are
  dropped. A diagram of another type, or one that would load an address, shows as
  written under “Qory Apiary does not draw this diagram, so it is shown as written.”,
  and one with an error under “This diagram has an error, so it is shown as written.”
  One fold at the foot of the tab lists each of Explore's runs in the take in; its first
  line shows how many there are and the version of the newest proposal.
  An earlier run that wrote a proposal opens to that version. The fold also lists the
  work item's artifacts under **Artifacts**, where, at the Explore stage, a version a run
  made reads “Run 14”, without its round; artifact pages keep “Run 14 · round 2”.
  At the Explore stage, the stage's runs and artifacts no longer show above the tabs; its
  notes stay there. At every stage after Explore, the runs and artifacts move to one
  closed fold at the foot of the **Ticket** tab and the **Thread**: its first line shows
  how many runs the take in has and the versions of the current stage's outputs, and
  each attempt links to its run. A stage's tab has the
  same fold for that stage's runs and outputs. Each row of the fold, on every tab, shows
  the attempt, the workflow, the round, the verdict and the time, for example
  “Attempt 2 (Run 14) · shape-a-ticket · round 1 · passed · 12 hours ago”. Until a run has
  its verdict, the row shows “queued” or “running”, or “Failed”, “Lost” or “Cancelled”
  when the run ended without one. The run's number shows where the reader may open the
  run, and “Attempt 2 (Run 14)” links to it. The notes stay above the tabs. A wide table
  on the tab scrolls in a frame with a visible bar, as on the **Document** view, and its
  words stay whole.
- An open work item whose current stage is Explore opens on the **Explore** tab from
  every link that names no tab, or on the **Questions** tab while it needs answers, and
  the **Ticket** tab has the address `/work/<number>/ticket`.
- A work item has a tab for each stage of its process that runs a workflow, once the
  stage is the current one or has a run. The tab has the stage's name and the address
  `/work/<number>/stages/<stage id>`, which stays when the stage is renamed. An open
  work item opens on its current stage's tab from every link that names no tab, and on
  the **Ticket** tab at a stage with no workflow. `/work/<number>/explore` goes to the
  tab of the first stage with a proposal output. A stage's tab shows a frame for each
  of the stage's outputs that has a version, the first one open, then the runs and
  artifacts of that stage's runs. Where agents of the stage asked questions, a line says
  so and links to the **Questions** tab.
- At the gate on the current stage's tab after Explore, **Send** works as on the
  **Explore** tab. It sends the decisions of the stage's runs that you changed and your
  comments on that stage. The stage's next run reads them and updates the outputs. Where
  the stage waits for answers, **Send** sends the answers with them. The comments of
  another stage stay on that stage's tab.
- On a work item's **Explore** tab, step card and **Details**, a text about one run
  links to that run's page, and the link ends with the run's number in the workspace: a
  line with no attempt number, such as “Explore is running again, with your comments
  (Run 14).”, as a whole, and a line with “Attempt 3 (Run 14)” on those words. While a
  run is queued or running, the top row of the step card reads “Explore”, the state and
  “Run 14”, “Run 14” is the link, and the sentence under the row has no link and no
  number. The line under the title, “Explore is running”, links to the run with no
  number. A run with no page yet, or a reader who may not read the run, sees the same
  text with no link and no number. On an earlier attempt that opens a fold, a click on
  the link opens the run's page and a click beside it opens the fold. In the wait block,
  only the heading links to the run: its sentence is plain, as “Attempt 3 reads the
  ticket…”.
- The dot of a running Explore run on the line under a work item's title and on its step
  card follows the run's page: it is blue and pulses while the run is alive, and it is
  amber with no pulse once the heartbeat is late. A queued run's dot stays still. A
  running run's badge and word on a work item's page are blue too. On its step card and
  Explore tab, those of a running Explore run are amber once the heartbeat is late, and
  so is the word of a later stage's run in the fold at the foot. The dot changes with the
  page open, as on the run's page: on each heartbeat, and within 5 seconds once the
  heartbeat is late. On the Work items list, the stages strip's “N exploring” has the
  same blue dot, still.
- The **Document** view of an artifact draws Mermaid diagrams as the **Explore** tab
  does: the same five types in the same looks, each with its source in the fold “Diagram
  source”, and any other diagram as written, under the same lines. On that view, a table
  wider than the text column scrolls in a frame, and a long word wraps, so neither runs
  under **Details**. A proposal's **Sources** on that view are a closed fold under the
  text, as on the tab.
- The frames of the **Questions** tab list the questions that a run of this take in wrote
  or reopened. Answered questions are in the frame **Answered questions**, each folded to
  one line. Each open question shows the options the run wrote as cards, up to 4, then
  the card “Give your own option”, and one field with the placeholder “Add details
  (optional)”, or “Your option” while **Give your own option** is picked. That field is
  then required: “Write your option, or pick one above.” A question with no options shows
  the field alone, with the placeholder “Give your own option”. The option a run
  recommends has the mark “Recommended by the agent” on its card, and on a closed answer
  that chose it. A reopened question shows its earlier answer under “Earlier answer”, a
  question that follows another links to it with “Follows question 1”, and a withdrawn
  one has the badge “Withdrawn”. **Send**, in the card at the right, sends every answer
  given and the member's comments to one run, at any count of runs. It is on once there
  is something to send. A question with no option and no text stays open. Questions that
  changed after the page showed them get no answer, and the page shows “Check the
  questions and your answers, then click Send. The questions changed after the page
  showed them, so nothing was sent.” While a run runs, and to a person who may not
  answer, the open questions show as text.
- Each card under **Comments** shows who wrote it and on which version (“You, on version
  1”), or, for a comment on the whole round, on which attempt (“You, on the round of
  attempt 3”). The card also has the badge “Open” or “Reopened”, the text, its replies,
  and **Reply**; the first card is open and the others are folded to their first line; a
  click on that line opens or folds it. A run's reply closes a comment with its outcome,
  “Changed in version 2”, “Answered in version 2”, “Declined in version 2” or “Asked as
  question 4”, and the card turns muted, with a tick. A member's reply opens it again. A
  reply takes up to 2,000 characters and starts no run. While a run reads an open
  comment, its card shows “Attempt 3 (Run 14) reads this comment.” From 1007 px the cards
  are in the right column beside the tabs, and the column stays in view while the page
  scrolls; below 1007 px they are at the top of the Proposal frame. A stage's tab lists
  the comments of that stage, and the **Ticket** tab and the **Thread** those of the
  current stage. Owners, admins and members write comments and replies; with the
  `workflow_model` feature, only the stage's approvers, where the stage lists them. Any
  other member has no comment field and no **Reply**, and the address of the Reply page
  goes back to the tab. A member who stopped being an approver after the Reply page
  opened sees “Ask one of this stage's approvers to write comments. Only
  approvers of the stage can write them.” under the field when they send, with the text
  kept. A text that breaks a rule shows the fix under the field: “Write your reply.”,
  “Shorten the comment to 4,000 characters or fewer.”, “Shorten the reply to 2,000
  characters or fewer.”, “Remove the invisible or control characters from the comment.”
  or “Remove the invisible or control characters from the reply.”
- At the gate, **Approve** on the step card approves the proposal, for a member who may
  approve. Beside it, a member who may write comments has the field **Comment on
  Explore** and **Send**, which sends the comments to one run. While comments are unread,
  the step card shows “Approve leaves 2 comments unread.” With the workflow model, where
  the stage lists approvers, a member who is not one of them sees none of these. Where
  the stage lists approvers, the header reads “You approve next” for
  a member who may approve; any other member reads “Dana approves next”, “Dana or Sam
  approves next” or “One of 3 approvers approves next”, and the step card “Dana approves
  the proposal or asks for a new proposal.”, “Dana or Sam approves the proposal or asks
  for a new proposal.” or “One of the stage's 3 approvers approves the proposal or asks
  for a new proposal.” A listed member who may not approve does not see their name there.
  Beside other approvers, the step card adds “You are listed as an approver, but you may
  not approve in this workspace.” When that member is the only listed approver, the
  header shows “No listed approver may approve” and the step card shows “You are the only
  listed approver, but you may not approve in this workspace.” The Work items list shows
  the same words on the row, and its **Waiting on you** view, its Approve band's count
  and the sidebar's count go to the members who may approve, not to an owner who is not
  listed. Elsewhere the header shows the owner as before, “You approve next” or “Dana
  approves next”. A member who stopped being an approver after the page showed the gate,
  and clicks **Send**, sees “Ask an approver of Explore to act on it.” under
  the gate, and no run starts. With the workflow model, where the stage lists approvers,
  only they approve a gate. Every member answers the questions. The access action
  `work_item.review_comment` covers a comment, a reply and a send of the comments.
- When **Send** or a reply sends nothing, the answers, the comment or the
  text stay, and the form shows the fix under it: “Send it again when attempt 3 ends.
  Attempt 3 (Run 14) started first, so nothing was sent.” when another run started
  first, and the Reply page stays open; “Copy your text if you need it. You can no
  longer send this reply, because the work item changed.” on that page after an
  approval, a close or an undo by another member, and that page has no button to send
  it; “Try again in a minute. The artifact store cannot be reached.”; “Check the page,
  then send again. The work item changed after the page showed it, so nothing was sent.”
  (the form on the **Questions** tab shows its changed-questions text instead); “Reload
  the page. Your access or the work item changed, so nothing was sent.”; “Send again.
  Qory Apiary could not save it.” for any other error. At the run limit, no line shows.
  **Approve** shows no line when it fails.
- Comments show in the work item's Thread as “Dana wrote 2 comments”, or “You wrote a
  comment”, with their texts, and answers sent with a comment as “You answered 1 question
  and wrote a comment”, and a reply as “Dana replied to a comment”; in Activity as “Sent
  2 comments on a work item”, “Answered 2 questions and wrote a comment on a work item”
  and “Replied to a comment on a work item's proposal”; and in the Runs list, on the run
  it started, as “Attempt 2 of 3, after a comment from Dana”. The Thread also shows
  Explore's runs: “Explore started in attempt 1”, “Explore started again, with the
  answers, in attempt 2”, “Explore started again, with the comments, in attempt 3” after
  **Send** sends comments without answers, “Explore wrote 2 questions, after 30 s”,
  “Explore wrote a proposal, after 30 s”, with who approves next, as in the header (“…
  You approve next”), only on the proposal that waits at **Approve**, and “Explore wrote
  replies to 2 comments, after 30 s”, with the icon of a run that ended well, for a run
  that wrote only replies. A run that wrote nothing shows “Attempt 2 ended without a
  result”.
- While a run that **Send** started without answers is queued, the tab
  shows “Explore is queued again, with your comments (Run 14).” to the member who sent
  them, else “…with the comments (Run 14).”, over “Attempt 3 starts when the workspace's
  pool takes it. It reads the ticket, the newest proposal and the comments.” While it
  runs: “Explore is running again, with your comments (Run 14).” over “Attempt 3 reads
  the ticket, the newest proposal and your comments, then writes the next proposal and
  questions.”; for other members both say “the comments”.
- In **Earlier take ins**, a run's questions are headed “Question” or “Questions”, or
  “Question and answer” or “Questions and answers” where answers show.
- From this release, Explore counts only the open questions that a run of the current
  take in wrote or reopened, when it decides whether a work item waits for answers. A
  work item whose Explore outcome was stored before this release shows that outcome as
  it was stored.
- A work item's permanent address, `/work-items/<id>`, opens the work item.
- A proposal's Background shows its first paragraph, **Read more** shows the
  rest, and **Read less** closes it again. The **Add review comment** page is gone; its
  address, `…/explore?review=new`, opens the **Explore** tab.
- Explore's tab shows the questions a run chose an option for without a member, as
  **Decisions**: one line each, with the question, the option the run chose and its
  reason. Opened, a decision shows the full reason, “Run 2 chose it 25 minutes ago” and
  the options, with “Chosen by the agent” on the run's option. A member who may answer
  picks another option or writes one, and **Send** sends the change as that member's
  answer; until then the change shows only to that member, and **Approve** is disabled. A
  sent change shows **Changed**, the member's option, who changed it and when, and under
  “Changed from”, the run's option and reason. A note sent with the run's option shows
  under the options, with who added it and when, and the decision shows no **Changed**.
  While a question is open, the decisions of the stage that waits sit in the frame **Open
  questions** of the **Questions** tab, among the open questions in the order asked;
  otherwise they are in a **Decisions** frame of the stage's tab or Explore's tab. A
  question's number is its place in the order the questions were asked, the same in every
  frame, and each frame shows its questions in that order; **Follows question** and
  **Asked as question** use those numbers.
<!-- /feature -->
- The Policy page's **Rules** tab lists **Allowed for every run**: the hosts Qory Apiary
  allows for every run of the workspace, by group, such as **Harness sources**,
  **Runtimes**, **Integrations** and **Model providers**, each with its source, what
  requires it, and a lock: “Host rules do not remove this host.” Anyone who reads the
  policy sees the list; an IP address shows as “Address hidden” to anyone but an instance
  admin. Network access lists, under the destinations, the hosts that runs reached to
  fetch their harness before the first session started, in a table **Harness fetch**,
  each with its source, such as “The Qory harness”, its runs, attempts and last time
  seen, and a lock: “Host rules do not apply to a harness fetch.” That table is outside
  the page's counts, views and rule options. Neither list changes which hosts a run may
  reach.
- Every security policy document that Qory Apiary serves allows the hosts that the
  runtimes need, such as `api.anthropic.com` for Claude Code, in `egress.allow_first`, on
  every path, as it allows the hosts of the integrations that reach the workspace. A rule
  saved before a host became a runtime's stays on the page: a deny of the host does not
  stop a run from reaching it, and an allow held to paths does not limit the host.
- A row of Network access, on the workspace page or a run's **Network access** tab, has a
  lock with the hint “Allowed for every run” in place of **Allow** and **Deny** when every
  run is allowed its host: a runtime's, an integration's or a model provider's host. An
  item of the Overview's **To review** list for such a host has the lock in place of
  **Allow here**. A path that no rule limits an integration's or provider's host to keeps
  **Allow** and **Deny**.
<!-- feature: secrets -->
- Where an agent, an API or a program of **Workspace settings › Integrations** applies is
  set when it is added, and never changed after. Added from a form with no setting, it
  applies to the workspace you add it in alone. Where an edition shows the setting
  “Available to every workspace in Acme”, off, on each form that adds one, it applies with
  the setting on to every workspace of the organisation, those added later included. The
  callback `scope_setting?/1` of `Apiary.Edition` returns whether an edition shows the
  setting; the core shows it nowhere. The **Workspaces** tab shows where it
  applies, with no way to add or remove a workspace, and **Settings** has no field for
  it. After an add, the page opens the **Overview** of what was added. A workspace's
  purge takes the workspace from every list.
<!-- /feature -->
<!-- feature: workflow_model -->
- A stage's workflow, in Workspace settings › **Workflows** and Instance settings ›
  **Workspace types**, is a dropdown of the workflows the harness lists, in alphabetical
  order, and of the stage's saved name when the harness does not list it.
  Each workflow on the canvas and in the stage's panel shows a check, “A stage can run
  it”, when it is a workflow the harness listed at its last read, or a workflow saved
  on the **Workflow** page; else a cross, “Not in the harness”, with
  what to do and when the stage waits. Before the first read of the harness, **Stages**
  shows “The harness has not been read yet.” and no marks.
  **Stages**, **Workflow** and **Check again** read the same harness: the workspace's
  choice, else the harness the organisation shares, else the Qory harness. The Qory
  harness is not read: its workflows are those its stack lists. On the `software` stack
  **Stages** shows “The Qory harness's workflows: explore-a-ticket.” A run that qory ends with
  `workflow_not_in_harness`, because the harness it composed has no skill for the run's
  workflow, shows that workflow and where the harness comes from on the run's page and
  on the work item.
- In Workspace settings › Artifact types, owners and admins switch each standard type on
  or off, and each change is an audit entry. The stage editor offers only the types that
  are on. A push of a type that is off returns `422 unknown_type`, and the message says
  to switch the type on. `proposal`, `questions`, `review-comments` and `verdict` are
  always on. No form adds a version: a member's answers on the **Questions** tab and
  comments on the **Explore** tab write the versions of `questions` and
  `review-comments`. A type stays on
  while an artifact of the workspace has it, or while the current process or a process
  version in use includes it. A workspace keeps every standard type until a person
  switches one off.
- A stage's workflow runs at the level its harness declares. A stage entry's `access`, or
  a **Workflow** page row with that workflow, lowers it.
- In the notes for the next run, a comment on Explore's proposal is labelled “Comment ·
  Explore”. The run API sends it as a note of kind `answer`.
- When a run of Explore fails after it pushed a proposal, its stage escalates with “The
  run failed after it wrote proposal version 2.” Questions wait for answers at any count
  of runs and in any round: a stage no longer escalates them at its last round.
- `GET work-item` returns the run's number in `run.number`.
- `GET work-item` has `stage.criteria_locked`: true when the work item's stage comes
  after the last stage whose outputs list `acceptance-criteria`, such as Build in the
  software factory, and false otherwise or in no stage. A harness limits a run to the
  criteria that the notes tick or ask to change only where it is true.
- In `GET artifacts`, the `writer` of a version that a run wrote has `workflow`: the
  workflow of the run's session that pushed the version. It is null for a run with no
  workflow and for a version stored before this change. The `writer` of a person's version
  has no `workflow`.
- In `GET artifacts`, the `writer` of a version that a run wrote has `target_version`: the
  target version of that run's documents. A later run with another target version does not
  change it. The member is absent for a run with no target version and for a person's
  version.
<!-- /feature -->
- The **Run** list on a run's page shows the run's `push` steps under **Save the
  outputs**, as they happen. A failed push opens its row with the step's output, and it does
  not count as a failed preparation.
<!-- feature: factory -->
- Qory Apiary reads a harness source's templates: `process.yaml` in each of the first 20
  modules that the root `qory.yaml` or `harness.yaml` lists under `exports`, as one of
  the 10 reads of a source a person has each minute. A module with no such file is left
  out, and a file that is not a usable template is listed with the reason. A source
  narrowed to a stack or a folder has no templates, and its modules are not read. No
  page changes.
- A factory's `process.yaml` can list `artifact_types`; a workspace made from it gets
  those types.
- **Take in** keeps the comment a member writes as a comment on the ticket, under the
  member's name, and Explore's input has it. A comment has at most 65,000 characters.
  Where an adapter sets `comments: true` on its source role, Qory Apiary writes a
  `comment` entry to the adapter's change feed. The adapter posts the comment on the item
  at the source and sends it back with its `comment_id`. An adapter that stops trying to
  post a comment reports it with `POST /v1/work-items/changes/failed`, and the comment is
  marked not posted with the reason. Posting it again writes a new entry with the same
  `comment_id`. `GET /v1/work-items/changes` ends a page before its body passes 4 MiB.
<!-- /feature -->
- **Instance settings › General** has a **Support address** under Support: an https
  address or an email address where “Contact support” leads for people in an
  organisation. `SUPPORT_ADDRESS` sets it in the server's environment and wins; General
  and Configuration then show it read only. With none, “Contact support” is plain text.
- A workspace made from the software template runs on the `software` stack of the Qory
  harness. The first workspace of an organisation starts from that template. A workspace
  with no template uses the `core` stack. Stages and Workflow show the stack: “Harness:
  Qory harness, stack software”.
- The Qory harness exports the stacks `core`, `software`, and `authoring`, and its
  `explore-a-ticket` pushes the proposal, the questions and the replies in
  `review-comments` as artifacts. On the Qory harness, the Stack select of each
  repository lists `software`.
- A workspace made from the software template gets the artifact type `branch`, and every
  standard type stays shown.
<!-- feature: factory, workflow_model -->
- Owners and admins can export a workspace's process as process.yaml from the Workflows page.
<!-- /feature -->
<!-- feature: factory -->
- A work item whose run waits in the queue while no pool of its workspace is ready
  shows “Waiting: no pool can take the run” in its header. Explore's tab shows why, with
  the step to take on the Machines page and **Open Machines**, and the step card shows
  “No pool can take the run.” The page shows the run as queued again once a machine
  enrols a key that makes a pool ready.
<!-- /feature -->
- On a run's page, **Start machine** shows an instance admin the machine type that
  the node pool started, such as “Started as (instance admins) example-type”, above the
  machine log. Nobody else sees it, and the line is absent when
  the pool reports no type. A pool's starter reports the type as the optional
  `machine_type` of `POST /v1/dispatches/<dispatch_id>/dispatched`: 1 to 64 printable
  ASCII characters with no space. Qory Apiary keeps the type from the first `dispatched`
  of a dispatch. A body with any other value gets `400` `invalid_request`.
- The **Details** of a run's page show what the run used, after **Duration**: **Peak
  memory**, the highest peak memory that a session of the run reported, such as
  “9.8 GiB”, or “9.8 of 16 GiB” for a run on a machine type with 16 GiB; and **CPU
  time**, the CPU time of the run's sessions added up, written as a duration, such as
  “12 s”, “41 m 10 s” or “5 h 00 m”. Both cover everything behind the session's wall,
  such as the agent, a nested Docker daemon and the containers the agent starts.
  A session's `dev.qory.session.exited` may have both, as the optional
  `peak_memory_bytes` and `cpu_time_ms`. A row is absent while no session reported its
  value.
<!-- feature: factory -->
- **Instance settings › Machine types** lists the machines that runs start on: each
  type's name and key, its spec, the workflows that run on it, and the pools that serve
  it. A new instance has two types: Standard (`standard`), the default, and Browser
  tests (`browser`), each 2 vCPUs, 4 GiB, 30 GiB of disk, amd64; the migration adds
  `browser` to an instance without one (Migrations, `machine_types`). An instance admin
  adds a type with **Add machine type**, edits it, makes it the default and deletes it,
  each after a recent sign-in and each an `instance.configure` entry in the instance's
  trail. A type has a name of 1 to 100 characters on one line, with no control
  character, that no other type has, ignoring case, such as Browser tests, and a key,
  such as `browser`, that process files and stages use: 1 to 64 lowercase letters,
  digits and hyphens, starting with a letter, not `default`. The default type, and a
  type that a workspace's process or a workspace type uses, cannot be deleted; the page
  shows how many workflows in how many organisations use it, such as “4 workflows in 2
  organisations use it”, how many workspaces in how many organisations have it as their
  default machine type, and the names of the workspace types that use it.
- An instance admin can change a type's key. **Save** first shows a warning: the change
  breaks every file that uses the key, the counts of what it updates, such as “3
  workspaces, 2 workspace types, 1 waiting run”, and the `process.yaml` files to fix.
  The files are those that the workspaces' current and trial processes that use the key
  were read from, where the version read from the file uses the key too, and the Qory
  harness's file where a workspace type's copy of it uses the key. The admin fixes the
  Qory harness's files, each shown with its repository, its path and its commit. Each
  organisation fixes the files in its harness, shown as one line per organisation, such
  as “2 files in Acme's harness”. The warning shows no workspace name, workflow name or
  repository address of an organisation. **Change key** saves
  the key, and saves a version of each workspace's current and trial process and of each
  workspace type's process that an instance admin saved, where it uses the key, with the
  key replaced, authored by the admin. A workspace type whose process is a copy of the
  Qory harness's keeps that copy, with the key of before: its runs start on the default
  type until the harness changes the key. A trial saved by **Update from harness** keeps
  the harness commit it was read at in its new version, so **Make current** still copies
  the template's stack and turns on **Keep the process at the latest**. Earlier
  versions, runs and dispatches keep the key they had. Afterwards the list shows the
  files to fix until the admin dismisses the message.
<!-- /feature -->
<!-- feature: factory, workflow_model -->
- A machine type's key change rewrites workspace types and processes only with the
  workflow model on. It checks the instance action `machine_type.rekey`, which only
  instance admins take.
- A workflow's **Machine type**, and the **Default machine type** of a workspace and of
  a workspace type, are lists of the instance's machine types by name. A harness's
  `process.yaml`, and a save, keep a key that no type has. Until a type has the key, the
  runs of that workflow start on the workspace's default type, else on the instance's,
  and the workflow's settings show “Pick a machine type for <workflow>.” with the key
  and the type the runs start on. **Export process.yaml** on Workflows writes each
  machine type key as the process has it.
<!-- /feature -->
<!-- feature: factory -->
- A run is queued on the type its workflow picks, else on its workspace's default, else
  on the instance's default, and keeps that type's key and spec, so a later change of
  the type changes no queued run.
- A node pool's claim may have `offers`, the machines the pool can start, each a
  `machine_spec` of the provisioner contract. A pool with offers takes only the runs
  whose type one of them fits, and its claim answer has the type as `machine` and its
  spec as `machine_spec`. A pool without offers takes only the runs of the default type,
  as before, and the runs queued on the type that was the default then, also after
  another type becomes the default; its answer has neither, as before. Qory Apiary keeps
  each pool's offers from its latest claim. While any pool has offers, a save on Machine
  types fails for a type that none of them fits.
- A work item whose queued run is on a type that no pool of its workspace can start
  shows “Waiting: no pool can start machine type <name>” in its header, with the type's
  name, or its key where no type has the key.
- The runs list reads `machine-type:<key>`: the runs queued on that type.
- On a run's page, **Request machine** shows the run's type by name and key, and its
  spec, such as “Large `large` (4 vCPUs, 16 GiB, 60 GiB disk)”, and **Details** show
  **Machine type** after **Key**, by name and key, then **Image**.
- A run that waits in the queue for a machine shows on the runs list and has its page
  from the moment it is queued, with its number. The list shows it first, newest first,
  as **Queued**, and the **State** filter and `state:queued` select it. Its page shows
  **Queue run** running, the steps to come, and why it waits, such as “Waiting for
  a machine: build-pool runs 3 of its 3 machines.” At the claim, the page becomes the
  page of the running run without a reload. A run that ends while it waits keeps its
  number.
- Every run starts in its target's environment image, else the machine's default image; a
  machine type sets the size only.
- When an instance admin changes a type's key, every run that waits in the queue on a
  version of a workspace's process that the change replaces moves to the new version,
  and the runs on the key move to the new key. A run that started keeps its key.
- A queued run on a type that no pool offer fits shows **Why it waits** in its header,
  and under **Queue run**, as “Waiting for a machine: no pool offers a machine that
  fits UI tests, large (`ui-tests-large`: 8 vCPUs, 32 GiB, 100 GiB disk).”, then, for an
  instance admin, “An instance admin makes the type fit an offer in Instance settings ›
  Machine types, or the admin of build-pool adds an offer that fits.” with the first
  pool that serves the workspace, and for anyone else, in plain text, “Contact support
  with run #128, or ask the admin of build-pool to add an offer that fits.”, or “Contact
  support with run #128.” where the instance's pool serves the workspace. **Queue the
  run** shows the run's **Machine type** by name and key.
<!-- /feature -->
<!-- feature: factory, secrets -->
- On **Organisation settings › Model providers › a provider**, each key's row shows its
  name and its state, in the reader's time zone: “Available”, then the use and the reset
  of each limit window, such as “Available · 5-hour 89%, resets 14:00 · 7-day 40%,
  resets Mon 09:00”; or “In cooldown until Fri 14:00”, then where that time comes from:
  “from the provider's response”, “from this key's schedule” or “no reset time given;
  paused for 1 hour”. The windows read “5-hour”, “7-day”, “7-day Opus”, “7-day Sonnet”,
  “Extra usage”, “Requests per minute”, “Tokens per minute”, “Input tokens per minute”,
  “Output tokens per minute”, “Spend limit” and “Limit”. The default key comes first,
  then the other keys in the order they were added. Owners and admins have **Add key**
  above the keys and **Edit** on each row, each a separate page. **Add key** has
  **Name**, **Key**, **Resets** and **Pause for**; **Edit key** has the same fields,
  with **New value** in place of **Key**. A provider with 32 keys shows
  “Northwind Claude has 32 keys, the most it can have. Delete a key to add another.”
  under **Key**, and a name that another key of the provider has shows “Another key of
  Northwind Claude has this name.” under **Name**.
- **Resets**, optional, is the day, time and time zone of each week at which a key's
  allowance resets, for a provider that sends no reset time. Set all three or
  none: “Set the day, the time and the time zone, or leave all three empty.” **Pause
  for**, optional, is how long runs skip a key after its limit error when no reset time
  is known, from 1 minute to 7 days, in minutes, hours or days: “Enter a time from 1
  minute to 7 days.” Empty, it is 1 minute for an API key and 1 hour for a
  subscription. **Workspace settings › Secrets and variables** has both fields on **Add
  value** and **Change value** of a model provider's key.
- A key's cooldown ends when **Change value** saves a new value of the key. A save with
  **New value** empty and a rename keep the cooldown.
- **Edit key** of a model provider's key, on **Organisation settings › Model providers ›
  a provider**, has the optional field **New value**: “Leave it empty to keep the
  value.” A new value replaces the key's value, for example after you rotate a
  subscription's token, and ends the key's cooldown, as **Change value** does. A new
  value has the checks of **Key** on **Add key**, and the page never shows it.
- Qory Apiary removes the spaces, tabs and newlines around a model provider's key before
  it stores the key, on **Add key**, **Edit key**, **New model provider**, the set-up's
  **Model** step, and **Add value** and **Change value** of the key on **Workspace
  settings › Secrets and variables**. The spaces inside the key stay. A key of only
  spaces, tabs or newlines is empty: **Key** shows “can't be blank”, and an empty **New
  value** keeps the key's value. The value of any other secret stays as you typed it,
  its last newline included.
- **Workspace settings › Model** has the part **Fallbacks** under Provider, the tiers and
  Runtime: “When every key of this provider is in cooldown, runs use these, in order,
  from the next run.” Each fallback has **Provider**, **Model and effort per tier**, as
  the default models have, and **Runtime**, with **Move up**, **Move down** and
  **Remove**. **Runtime** lists the runtimes that work with the fallback's provider: one
  as text, with “Claude Code is the only runtime that works with Anthropic API key.”, or
  several in a select, with “These runtimes work with OpenRouter.”. A fallback's
  **Provider** lists every provider that applies to the workspace, also one that works
  with no runtime, but the chosen provider and the other fallbacks' providers. A
  fallback whose provider works with no runtime shows “<Provider> works with no runtime
  in this version of Qory. Pick another provider.” under its **Provider**, and
  **Save** is disabled while it shows. **Add fallback** adds the first provider left that
  works with a runtime, else the first provider left. A new fallback, and a fallback
  whose provider changes, starts with no models and on the chosen runtime where its
  provider works with it, else on the first runtime that does. A change of a fallback's
  **Runtime** keeps its models, and an effort the runtime does not accept goes back to
  “Not set”. **Save** is enabled once every tier of the default models and of each
  fallback has a model and each fallback's provider works with a runtime, and saves the
  fallbacks with the model choice. With no provider left, the part shows
  “Add another model provider in Organisation settings › Model providers, then add it here
  as a fallback.” A save that changes the chosen provider to a fallback's provider drops
  that fallback.
- On **Workspace settings › Model**, **Provider** has a red border while the chosen
  provider works with no runtime, and a fallback's **Provider** while the fallback's
  provider does, as a workflow's **Provider** on **Workspace settings › Workflows** has.
  On the set-up's **Model** step, a red ring goes around the **Provider** group while the
  chosen provider works with no runtime.
- Only a run of Explore uses a model key. Such a run gets up to 6 keys of its model
  provider at its claim, each a separate credential of the run, named after the
  provider's public id: `con_…-1` to `con_…-6`. The run starts with a key with no known
  reset, the default key first, else the key whose known reset is closest. Forager's gateway moves
  to the next key when a key reaches its limit. Where every key of the provider is in
  cooldown, the run gets the keys of the first fallback with a key out of cooldown, and
  that fallback's runtime and tiers. A run that continues a paused run on another
  runtime than the session that paused, as one that takes such a fallback, starts a new
  session instead of resuming that session's transcript, and continues from the commits
  the paused run pushed. Where every key of the provider and of each
  fallback is in cooldown, the run waits in the queue, and its page shows “Waiting for a
  model key: every key of Northwind Claude is in cooldown until 14:00.”, for the
  provider whose key leaves its cooldown first. The first claim after that time takes
  the run.
- A gateway reports the state of a run's keys with a signed
  `POST /v1/runs/<run_id>/model-keys`: one entry per key and limit window, with its
  status, its reset, its use and its cooldown. Qory Apiary keeps the newest state of
  each key and window, by the time the provider's response arrived, whichever gateway
  sent it, and the `200` has that state for each key of the run. So a run on another
  machine skips a key that is in cooldown. The route returns `404` without the features
  `factory` and `secrets`, and `410` for a run that ended.
- A run whose gateway ended it at its keys' limit, with the state `paused` and the
  reason `model_key_limit`, ends **Paused**, and so does one with the state `cancelled`
  and that reason, from a gateway of the earlier contract. With another state, which the
  contract does not allow, the run ends in that state, without a pause; the state
  `paused` with another reason, or none, is read as an unknown state. A paused run
  counts as no failure and moves no stage. While its work item is still in Explore, at
  the same take in and stage, that stage runs, and its other runs have ended, a run that
  continues it is queued at once, at the paused run's place in the queue, as the next
  run of the stage. The continuation starts on a new machine, and its session reads the
  paused run's transcript with the signed `GET /v1/runs/<run_id>/resume/transcript`,
  under the feature `observability`, to resume the agent's session. **How it ended** on
  the run page, the work item's runs and the stage show “Paused: every key of Northwind
  Claude is in cooldown until Fri 14:00. It continues in run 15.”, with the run's number
  a link to its page. Once that time has passed, or with no time known, the line is
  “Paused: a key of Northwind Claude reached its limit. It continues in run 15.” A
  paused run that no run continues shows “Paused: a key of Northwind Claude reached its
  limit.” Where the provider was deleted since, the line starts “Paused: a model key
  reached its limit.” The runs list's Filter menu has the family Paused, with the state
  Paused, between Cancelled and Ended badly, and `state:paused`; a filter of that family
  alone that finds no run shows “No runs paused.”
- A run of Explore that pushed its questions or a proposal, and then reached its keys'
  limit, ends **Completed** with its result: no run continues it, its stage goes on as
  after any completed run, and it shows no Paused line. A result that an earlier run
  of the take in pushed does not count.
- The workspace overview's runs per day count paused runs: the table under the chart
  has **Paused** after **Cancelled**, and each day reads “Today: 6 runs (1 ended well, 1
  cancelled, 1 paused, 3 alive or ended badly), 0 denied attempts, open that day's
  runs”. Each day's column shows its paused runs as a part at its base, in the colour of
  a paused run's ring, with a legend “paused” beside “Runs per day”, and the day's
  tooltip reads “6 runs, 1 paused”.
- On the run page, **Run the agent** of a session that paused at its keys' limit, and
  its **Start session**, show **Paused**, with the ring of a paused run, as the run does.
- Qory Apiary stores the transcript of a run's agent session, which the gateway sends as
  `dev.qory.session.transcript` events, up to 64 MiB and fewer than 100,000 chunks for
  each file. It scans the transcript for keys of a known form, as it scans the run's
  events, and the diagnostics leave the transcript out. The daily retention job
  deletes a run's transcript with the run's log output, by **Keep a run's log output
  for**, or by **Keep a run's events for** when the log setting is empty; a paused
  run's transcript stays until the run that continues it ends.
- The run that continues a paused run resumes the transcript of the session that
  paused, also when transcript chunks of an earlier session were sent later. If the
  session that paused sent no transcript, the run that continues it starts that
  session's workflow in a new agent session.
- The page of a run that continues a paused run reads "This run started again without its
  earlier conversation." in its header when the run's last `dev.qory.session.resume` has
  the state `not_restored` or `not_asked`. The line never shows the event's `fix` or
  `cause`.
- **Use up to**, optional, on **Add key** and **Edit key** of a Claude subscription's key,
  and on **Add value** and **Change value** of such a key on **Workspace settings ›
  Secrets and variables**: a whole percentage from 1 to 99, else “Enter a percentage from
  1 to 99.” Once the key's 5-hour or 7-day use reaches it, runs skip the key until that
  window resets, so the rest of the allowance stays for your sessions outside Qory Apiary.
  The key's row then shows “In cooldown until Fri 14:00 · 5-hour at 90%, this key's Use up
  to”. Empty, runs use the key up to its limit. Only a provider whose catalogue entry
  lists limit windows has the field; an API key has none. A run keeps each key's
  percentage and the provider's windows from its claim, and the gateway checks them on
  each response of the provider, so a run may go past the percentage by the requests it
  already sent. A run claimed before the upgrade has no windows, and uses its keys up to
  their limit. The line of a paused run reads “Paused: a key of Northwind Claude reached
  its limit or its Use up to percentage.” in place of “… reached its limit.”
<!-- /feature -->
- `GET /health` returns `set_up` in its `200`: `false` until the instance's first set-up
  and `true` after it, for a deploy script or an instance admin. The `503` has no
  `set_up`, and a `200` has no `set_up` when the lookup fails.
- **Instance settings › Features**: an instance admin turns features on and off, and
  **Save** applies the change on every node without a restart. A run that is already
  running finishes with the features it started with. While `QORY_FEATURES` is set and
  not empty, its features apply and the page is read only; each start with it set also
  saves its features.
- A switch on that page, off by default: **Features by person**. Where the server's
  config turned it on, the first start after the upgrade saves it on.
- A template's `process.yaml` may have the submit step of a run, `submit: {type, send}`,
  as qory's harness contract v1 has it since qory `c0184bd`. Qory Apiary reads the
  template without it: it checks no part of it, and keeps none. A run's documents have no
  `submit`, and storing a version adds no `watch` entry to an adapter's change feed. The
  work item's pages have no Submissions list, and a run's page has no Submission block.
- An entry of a template's `artifact_types` may set `withdrawable: false`, for a custom
  type or, with `name` alone beside it, a standard type. A run cannot then withdraw a name
  of that type, and it cannot withdraw a name whose newest version a member approved at a
  gate: the run API returns `422` `type_not_withdrawable`.
- `DocumentsCheck.check/1` checks the three rules of a run's documents that the schema
  cannot check: no `deliver` type twice, no `collection` twice across `target` and
  `read_targets`, and no destination id twice in `inputs.destinations`. It returns the
  message of the integrations' `Documents.Check()`. The claim calls it on the documents
  of every run, in `lib/apiary/dispatches/handover.ex`.
- `ChangeRequest.validate/1` checks a `change_request` entry against the
  integrations contract's `changes.schema.json`, vendored under `priv/contract/integration/`.
  It refuses a title that is empty, only spaces, over 256 characters or on more than one
  line. It refuses a title with a hidden character, a text with U+0000 or over 20,000
  characters, and a `data` that is not an object or that is over 786,432 bytes serialized
  (`#/data`). A text with a `<!-- qory:start -->` line is valid.
- A version stores where its delivery to an adapter stands: `delivery` (`sent`,
  `delivered` or `failed`), the adapter's reply, the reason of a failure, a detail of 1 to
  1000 characters on one line, the target it went to, and the time.
  `previous_address/1` reads the address of the newest reply of the version's artifact,
  for the `previous.address` of the next entry.
- A delivery may fail with a second reason of Qory Apiary beside `invalid`:
  `target_removed`, when no collection of the adapter with the target is live, connected
  and assigned to the workspace, or the workspace has no row of the target, when the
  entry is sent. An adapter's report with that reason is refused.
- `record_invalid/2` stores a failed delivery with the reason `invalid` on a version whose
  entry failed `ChangeRequest.validate/1`, and sends nothing. The detail is the first
  member of the entry that failed, such as `#/title`. A version that has a delivery is
  left as it is.
- `ChangeReport.submitted/1` and `failed/1` read an adapter's reply to a change request
  and its report that one failed, by the integrations contract. A reply with a `data` over
  786432 bytes serialized, or an `address.url` off the system of its target, is refused.
  `find_sent/3`, `delivered/2` and `failed/2` find the version that a report is about and
  store the first result only.
- `POST /v1/work-items/changes/submitted` takes an adapter's reply to a change request,
  and `POST /v1/work-items/changes/failed` takes a body with `change_request_id` as its
  report that one failed. Each needs `change_request.report` and answers a signed `204`.
  The result is stored with the version, once: a report for an unknown id, another
  adapter's version, a version not sent or one with a result already changes nothing.
- `change_request.report`, an action of an adapter's key, covers the adapter's report of
  what became of a change request: its reply and its failure.
- An adapter's reply to a change request may have `applied`, the things the adapter
  changed at the target, each with its value before and now. Qory Apiary stores it with
  the version as sent, beside `action`, `address` and `data`, and accepts a reply whose
  `must_understand` lists a member of `applied`.
<!-- feature: workflow_model -->
- Qory Apiary writes a version of a delivered type, pushed by a run whose access level is
  `write`, as a `change_request` entry to the change feed of the adapter of the work
  item's target: at the push for `send: end_of_run`, and when a member or a gate `none`
  approves it at a gate for `send: after_gate`. A version pushed by a run with a lower
  level gets no entry. The entry's `target` is the run's target, never the version's
  text, and a version whose `target.collection` is another collection is stored as
  `invalid` at `#/target`. The entry's title and text are the content's members whose
  schema refers to the harness primitives `title` and `text`; without a title member,
  the title is the work item's title. Its `data` is the content, with the newest 100
  pushed commits kept and the count of the others in its left-out member. Where the
  file of the version sent before cannot be read, the entry has no previous title, and
  a warning is logged. A version is sent once, and only when the adapter's source role
  lists its kind in `change_kinds`; Qory Apiary stores the list at each start of the
  adapter. An entry that fails `ChangeRequest.validate/1`, or whose members take more
  than 1,400,000 bytes as jsonb text, is stored as `invalid` and not sent. Where the
  file of a version cannot be read when a gate `none` approves it, the approval is not
  stored, and a member's accept gets the store's error.
- The run API answers a push of a delivered type with `409` `collection_clash` when the
  artifact has a version from a run for a target of another adapter: "Give the targets
  different collections."
- The documents of a run of the step `workflow` with access `write` list in `deliver`
  each type that the run's process version delivers, with its `send`. A run with a lower
  level, a run with no target, and a run of a process that delivers no type, get no
  `deliver`. The claim checks the documents as integrations' `Documents.Check` does
  (`deliver` types, `read_targets` collections and the ids of `inputs.destinations`,
  each listed once) and is refused, `503`, with an error logged, for documents that
  fail.
- A work item keeps the findings of its reviews and checks, and a stage passes only when
  none of its blocking findings is open.
- `POST findings` of the run API takes `bases` with `"events": []`, so that a run with no
  event stores the base of its target. The answer is the usual one, with `created`
  empty. A body with no events and no bases is `400` `invalid_request` with `bases` in
  `names`. The same base again changes nothing; another base in one take in is `409`
  `base_changed`, and the stored base stays.
- `GET work-item` of the run API has `work_item.take_in.number`: the take in that the work
  item is in at the read, from 1.
- Each start of an adapter stores the `applied_titles` of its description's source role,
  the title of the things it changes for each kind of change request, as the description
  has them. A description whose `must_understand` lists `/roles/source/applied_titles`
  or a title under it is read. Nothing shows the titles yet.
- Each start of an adapter stores the `change_nouns` of its description's source role, its
  words for one change request of each kind and for many, such as "pull request". A line
  about one change request on a work item's page says it in the words of the work item's
  integration, for the kinds its process version delivers, when every such kind has the
  same words; else it says "change request". A heading or a line that can span systems,
  such as "The run opened no change request.", says "change request" in every kind of
  workspace. A software factory no longer says "pull request" where the integration
  declares no word. A description whose `must_understand` lists
  `/roles/source/change_nouns` or a pointer under it is read. The two Activity lines of
  a change request's handover say it in those words too, such as "The pull request is
  handed over for review".
<!-- /feature -->
<!-- feature: factory, secrets -->
- A stored secret reaches the runs that resolve its name. A secret with one value and no
  hosts reaches a walled run's agent and setup containers under its name: the run
  configuration lists it in `session_secrets`, and its value comes sealed in the answer
  to the gateway's secrets request. A secret of any level can have hosts: **New secret**
  and **Edit name and note** have **Hosts**, then **Paths**, **Sign-in** (**Bearer
  token**, **User name and password** with **User name**, or **Header** with **Header
  name**) and **Reads only**. The list marks the secret **Hosts**; it has one value, so
  its menu has no **Add value**. A run gives its gateway one credential per secret with
  hosts, `secret-1` to `secret-N`, with the secret's name as its placeholder and, for
  **Reads only**, `steps: read`, which also sets the value on a step's GET and HEAD
  requests to those hosts and paths. No value is in the run configuration. A run keeps
  the secrets it was claimed with: a later change reaches the next run. A secrets request
  is refused `credential_unavailable` when a secret is gone or its value was written
  after the claim. A run whose secrets with hosts take it over 16 credentials ends
  `variables_invalid`, with "The stage did not start: it has too many secrets with
  hosts." With the feature `factory`, the Secrets pages say "A run receives these
  secrets when it starts. A change reaches the next run." A run its gateway refuses at
  the start with `wall_required`, `internal` or `credential_conflict` says so on its
  stage and on Explore's tab: that it needs a wall, that its machine could not start it,
  or which two secrets, or which secret and model key or integration, sign in to the
  same host.
<!-- /feature -->
<!-- feature: factory -->
- A harness may list a module under `exports.modules` as a map of its name and its
  folder in the modules folder, such as
  `{name: nextjs, path: software-factory/plugins/nextjs}`. Qory Apiary reads that
  module's `process.yaml` from that folder. Before, with one such entry, Qory Apiary read
  no template of the harness, the software factory's included. Give a map the keys `name`
  and `path` only: a name with no `/`, `\`, `@` or leading dot, listed once in
  `exports.modules`, and a path relative to the modules folder, with one `/` between
  folders and no `.` or `..` folder. With any other map, Qory Apiary reads no template of
  the harness.
<!-- /feature -->
<!-- feature: factory -->
- At a gate, the stage's tab lists under **What Qory changed** each change runs made
  since the last approval by a member at any gate of the take in, or since the take in
  where none approved (an accept that passes a stage with no approval does not count),
  each as the sentence the run wrote for it, with a link to the row of the
  acceptance criterion it changed. Each line links to the run's decision in the
  **Decisions** frame on the tab of the stage whose run made it. A run records a change as
  a decided question with `decision.changed`, the kind of change, such as `criterion` or
  `already_met`: an optional member that the questions format now has, any kind of
  lower-case letters, digits and `_`.
<!-- /feature -->
<!-- feature: factory -->
- `Outputs` reads a delivered output by the JSON Schema of its type. It orders the members
  of a schema (`required` first, then by name), and reads each value by its primitive
  (`title`, `text`, `link`, `amount` or `reference`, referred to directly or through the
  schema's `$defs`), as a boolean, as a table or as plain text. The members marked
  `x-qory-fill` as pushed commits make one Commits entry of at most 100 commits: all of
  them up to 100, else the newest 99 and the head. It also returns the title of the member
  that a JSON pointer points into, the state of a version's delivery, and a version's
  destination from its `target`.
<!-- /feature -->
<!-- feature: factory -->
- `WEBHOOK_URL` in `.env` sets one public address for the webhooks of all adapters, for an
  install whose adapters are not public. `compose.yaml` gives the GitHub adapter
  `/webhooks/github` under it. The new guide Receive webhooks through a proxy
  (`guides/webhook-proxy.md`) sets up a proxy, with frp as the example.
<!-- /feature -->
<!-- feature: workflow_model, secrets -->
- A member takes a work item into a program on their computer, such as Claude Code, with
  the log-in of qory. While they have it, no machine starts a run for it. They hand it back,
  or a member frees it, and a machine goes on from there.
<!-- /feature -->
- An instance admin can connect other applications in Instance settings › **Applications**.
  People then sign in to them with their Qory Apiary account, by OpenID Connect
  (`docs/contract/sign-in.md`). An application reads the person's id, email address and
  organisations, and nothing else. Its sign-in ends with the person's session. "Log out" in
  an application can log the person out of Qory Apiary, and so out of every application
  (`POST /oauth/revoke`).
- The foot of the sidebar has a link to each connected application, on every page of a
  workspace and of an organisation, for the organisation's members. It opens the
  application in that organisation. A suspended organisation has no link.

### Changed

<!-- feature: factory -->
- Organisation settings › Integrations names the integrations that serve workspaces
  through collections, in place of "An integration installed here".
- Instance settings › Adapters says that adapters connect Qory Apiary to other systems.
- The page of an integration that has sent nothing offers **Install** as you open it, if
  you installed it over a minute ago. Before, the page had to be open for a minute.
<!-- /feature -->
- `DATABASE_URL` takes `channel_binding=require`, `prefer` or `disable`, as libpq does.
  Before, it had no effect.
<!-- feature: observability -->
- The workspace **Overview** is new. **Waiting on you**, **In progress**, **Stopped** and
  **Done** show the work items, each with the one thing to do or its result. Under them, the
  last 14 days: cost, runs, work items done and the time to done, and **Where the work was**
  by stage and workflow, by time, runs or cost. A column or a segment opens its runs or work
  items. **As a table** shows the figures as text. The tiles, To review, Active targets and
  Guard are gone.
- The Runs list has a filter by workflow.
<!-- /feature -->
<!-- feature: factory -->
- The number beside Work items, and the view of those that wait for you, count everything
  that waits for you: an approval at any stage, answers, a decision on a stage that
  stopped, and a missing input or workflow.
<!-- /feature -->
<!-- feature: security -->
- The Policy page lists the running runs that still follow an older policy than the one in
  force, with what changed. The list was on the Overview.
<!-- /feature -->
- A machine's **Access key** tab marks a key unused for 30 days. The reminder was on the
  Overview.
<!-- feature: workflow_model -->
- A run of a process that an event or feedback starts, such as Resolve conflicts, pushes no
  unfinished work when it stops halfway, also where a member started it. This needs a qory
  version that supports `unfinished_held`.
- A run may change a locked acceptance criterion also where your note asks for it, without
  a tick. A comment on the change request does not count.
- A stage that waits for your decision has every button that takes your note in one row
  under the note and the criteria, in "Your decision on Verify". The row stays at the bottom
  of the window while you read. Before, **Go on to**, **Accept as it is**, **Move back** and
  **Switch to** were in the box on the right, or above the note in a narrow window.
- The dialog before a run no longer repeats your note and the criteria. The dialog of **Move
  back** names the stage: "Move back to Build?". The dialog of a switch says which approvals
  no longer count. The lines under the buttons are gone.
- **Move back…** at a gate, and the form to move a work item back while an input is missing,
  open in "Your decision on Verify" too.
- **Accept as it is** and **Go on to** keep the criteria you ticked also where the accept
  passes the stage, so the next stage's run can change them. Before, the ticks were dropped.
<!-- /feature -->
<!-- feature: factory -->
- A target's environment image is built again once a week: the first run after the image is
  7 days old builds it, with every package updated, and the target's other runs start in
  the old image meanwhile. If that build fails, the run is queued again and starts in the
  old image, and a later run tries again after a day. Before, only a changed environment, a
  new prebuild image or an image the registry lost built the image again.
<!-- /feature -->
- On a run's page, **Run the checks** and a hook at a session's end are after the merge of
  the base and before the push, in the order they ran. Before, the checks were in **Save the
  outputs** and the hook in **Prepare the session**.
- A run whose machine could not install its runtime, such as Claude Code, reads "Failed ·
  runtime could not be installed". Before, it read "Failed · agent did not start". On the
  Qory Pool, its diagnostics give `instance_admin` as the `fixer`.
- A run with a step that ran out of disk space reads "Failed · a step ran out of disk
  space". Before, it read "Failed · agent did not start". The run's page shows that step as
  failed and names it in the cause.
- A run's page shows the step that composes the harness by the step's name, such as "Compose
  the harness and install Claude Code". Before, it said "Compose the harness" for each. A
  run from before reads "Compose the harness for claude".
<!-- feature: factory -->
- The work item of such a run says "The machine could not install the runtime.", and whoever
  manages the pool reads where to see the cause. Before, it said "The stage ended without a
  result."
- The work item of a run with a step that ran out of disk space says "A step ran out of disk
  space.", and whoever manages the pool reads where to see the cause. Before, it said "The
  stage ended without a result."
- An artifact's title has spaces in its type, “acceptance criteria v1” in place of
  “acceptance-criteria v1”, on its version's page and in a work item's **Artifacts**. The
  rows of a JSON artifact have the titles of its type's schema; a member without one has
  its name in words, “Acted by” in place of `acted_by`.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A gateway you add receives the model keys, repository access and stored secrets of its
  workspace's runs, or of its organisation's. Gateways you already have need no change.
<!-- /feature -->

<!-- feature: factory, workflow_model -->
- A run of a stage with `shared_run: true` whose highest access is `write-no-push`, such
  as Verify, has access `write` where the harness gives no workflow of the stage `write`:
  it can merge the base and push the merge before its first session. Its agents still push
  nothing. Other runs that write the same branch wait until it ends.
- The last stage of a process, where it hands the change over, finishes by itself once
  every change request that counts is accepted, such as each pull request merged. The work
  item then closes with "Every stage done". The change requests that count are those that
  runs sent a version to since the work item was last taken in, and the one it was taken
  in from. One that you linked does not count.
- The gate card of such a stage shows each of these change requests with its link and its
  state, in the place of **Approve**. **Approve** stays where no change request counts, and
  where nothing can report the ones left as accepted. The process editor says "Gate: change
  requests merged, or a member approves" for such a stage.
- One button, **Send**, sends your answers, the decisions you changed and your comments, at
  every stage: "Send 2 answers and 3 comments". It takes the place of **Send answers**,
  **Ask for a new proposal**, **Run Build again** and **Request changes** at a gate and
  under a stage's questions. An escalation keeps its form.
- The card at the right lists the open questions, with "1 of 2 answered". A click on a
  question shows it.
- The Thread shows everything you sent together as one entry: each comment with its place
  and the replies to it. At a stage that ran no agent, a comment on the whole stage shows
  as the note of the request for changes.
- An output on a stage's tab, such as **Pull request**, shows the newest attempt for each
  target in full and each older one as a closed line. A click on the line opens the attempt.
- An attempt that stored several versions of an output is one entry there, with the last
  version. The run's page has the earlier ones. "Builds on" no longer names the attempt it
  is shown on.
<!-- /feature -->
<!-- feature: factory -->
- The branch of a new work item has its number and the first words of its title, such as
  `qory/6-show-the-opening-hours`, in place of its id. Anyone who can read the repository
  can read those words. The branch keeps its name when the title changes. When another
  work item of the organisation has the name, `-2` or the next free number follows it. A
  work item taken in before this release keeps its branch.
- On a stop, Qory Apiary answers the waiting claims of node pools and the waiting reads of
  adapters at once, so an update can take up to 20 seconds less. Before, the stop waited
  for them.
<!-- /feature -->

<!-- feature: factory, secrets -->
- **Model** no longer lists models that call no tools. A model that models.dev no longer
  lists keeps working where it is chosen, and shows there alone. A dated version has its
  date in its name, such as "Claude Haiku 4.5 (2025-10-01)".
- **Effort** has values for each model that models.dev lists with them, such as OpenRouter's
  Claude Opus 5.6. A run whose model lacks the chosen effort uses the model's highest value
  below it, and none where there is none, in place of ending.
<!-- /feature -->
<!-- feature: workflow_model -->
- On every stage's tab, Explore's included, a frame that shows an output or an input as a
  link, such as a picture on Build's tab, has no file count, run or round under the link. The
  work item's Artifacts list has the file count and the run. A version that does not count
  keeps its mark in the frame, such as "cancelled, not counted". The tab of a stage with a
  `verification` output also shows the verification without the model families, and a film
  without its file name.
- "Your decision on <stage>" shows the reason, the note and the button, and no longer the
  outputs of the stage, which are on the stage's tab. An open finding shows without its id,
  such as "f3".
- A stage's tab shows a mockup first, open, and the next output open after it.
- Explore's tab shows Explore's other outputs under the proposal, such as the acceptance
  criteria on Fast track, so you can read all of what you approve at Explore's gate.
- A stage with a workflow waits at its gate, or for Accept as it is while escalated, only
  for the required outputs its runs were asked to make, in the process version each run
  was queued on. A process change that adds an output, or drops a track's condition on
  one, no longer blocks Approve at a gate the work item already waits at, such as
  Verify's on Fast track with no run, nor Accept as it is.
<!-- /feature -->
<!-- feature: factory -->
- The cause of a run that ended with `push_key_found` says "so not all of it was sent", as
  qory may have sent the commits before the refused one.
<!-- /feature -->
- Every text an agent wrote, such as a spec, a proposal and its sources, a question and
  its context, has one style: a large title, a lead paragraph, headings, quotes set apart,
  15px text in a column of at most 720px.
- The docs say Qory Apiary in place of "the control plane".
- A model provider's sign-in and its refresh lines in Activity name the provider's
  `vendor`, `product` and `oauth_device.setting` from its description, so the words stay
  as they were for the OpenAI subscription. A refresh's entry stores the vendor and the
  product.
- Where you add a model provider key, the help to get the key, and an address field's
  example and hint, come from the provider's description (`key_help`, and the setting's
  `examples` and `description`). The help shows each text as written, so `/v1` and the
  example address are no longer in a code font.
- Network access, on the workspace page and a run's tab, shows one row per host: its
  ports, paths and channels are one row, and the Outcome column is gone. A host's chevron
  opens its paths, grouped by pattern with their attempts, in place of the runs that
  reached it: an id in a path reads as `{name}`, such as `runs/{run}`. A run's requests to
  Qory Apiary are one row, last. On a run's tab, "First and last seen" is now "Last seen".
  The counts of the views, the run's tab and its denied line count hosts, and so do the
  denied counts of the overview, a target's page, whose rows are hosts too, and the Policy
  page.
- On Network access, a host's **Allow** and **Deny** are for the host on every path, even
  where its rule holds it to paths. Each pattern behind a host's chevron has **Allow** and
  **Deny** for the pattern's path up to its first id: `runs/{run}/artifacts` allows
  `runs/*`.
<!-- feature: secrets -->
- A stored secret and a variable of the same name are one name across the organisation,
  the workspace and a target: a lower level's secret or variable overrides a higher
  one's, whichever kind each is. The organisation and a workspace can lock a secret's
  name as they lock a variable's, and a save of a secret whose name is locked above is
  refused. A variable that a secret overrides or sets aside no longer reaches a run. A
  lock also holds against the `AGENT_` name of the name it locks, set below it. One level
  cannot set a name as both a secret and a variable, and a name spelled otherwise in the
  chain is refused whichever kind sets it. A change of an organisation secret lets go the
  runs that wait for a name it gives back.
- The agent reads every variable under its name in a walled run too, the organisation's,
  the workspace's and the target's: each is sent again as `AGENT_<name>`.
- A run takes at most 63 variables and secrets, from every level together, each counted
  once, and 64 KiB of names and values. Saves and the claim count secrets too.
<!-- /feature -->
- On a run's Steps tab, one menu, All agents, replaces the agent chips: Main session and
  each kind of agent with its count. Choosing one goes to its first step. Each step shows
  its agent in plain words, numbered when several of its kind ran: "Proposal writer 2".
- A node pool's claim may send `prebuild_image`, the prebuild image of the pool's
  machines, pinned by its digest. A target's environment image built from another prebuild image is built
  again. A claim without `prebuild_image` is given no build.
- Counts of 1,000 and more show thousands separators, as in "at most 4,096".
- A run's diagnostics give each step's whole output. A step's output is cut, keeping its
  last part, only when the document would pass 8 MiB, after the log and the machine logs.
<!-- feature: factory -->
- A run whose agent stopped without finishing its work, with the verdict `escalate`, reads
  Failed, with the agent's first point as why it ended. A run that waits on the answer to
  a question it asked or reopened still reads Completed.
<!-- /feature -->

<!-- feature: workflow_model -->
- A stage stops for you only while blocking findings are still open: at a loop's round
  limit, and at the end of a stage outside a loop, which no longer waits at its gate. The
  stop lists those findings, each marked Blocking.
- An artifact type's name, and an artifact's type and name, start with a letter: 1 to 64
  lowercase letters, digits and single hyphens, with no hyphen last, such as
  `demo-findings`. The Artifact types form says “Use 1 to 64 lowercase letters, digits
  and single hyphens, with a letter first and no hyphen last.”, and a process refuses an
  input or output type of another form.
<!-- /feature -->

<!-- feature: factory -->
- A workspace has at most 250 destinations. A save in Destinations, in Work sources or on
  an adapter's page that would give it more changes nothing and says “Remove destinations
  until the workspace has at most 250. This save would give it 251.” A save also refuses
  a destination whose path a run's access rules do not take, and says what to pick
  instead. A run's claim now also refuses a target path with a backslash, `%`, a `.`
  segment, a `/` at the start or end, or a segment that starts with `;` or `.;`, the forms
  that the integrations contract refuses in an apply path. A target with no address, such
  as a queue, counts as a destination.
- Every run's explore inputs have `destinations`: each destination of the workspace, by
  its target's id and its target, as the explore contract at `850c9b80` requires. The
  contract's objects are now open: a member it does not name is taken. A workspace with no
  destination gives an empty list, which the contract refuses.
- An Explore run reads every destination of its workspace: in place of its target's
  `work-1`, it gets one read entry for each connection of the destinations, `work-1` on,
  whose call lists each destination's collection and whose apply items are filled for each
  destination, a covered path dropped and the paths split into items of at most 32, as the
  integrations contract at `850c9b80` says for a run with no target. A destination that
  ended or is on a connection that is not connected gets no read access, as a connection
  whose entry would need more than the 16 apply items an entry takes does. A destination
  whose path the templates refuse ends the run `target_access_gone`, and the work item
  says which path and sends owners and admins to the set-up step Destinations. A
  credential's renewal refuses an entry one of whose collections ended or left the run's
  workspace since the claim (`connection_gone`). A write Explore run's push entry still
  comes from its target. The adapter call reader takes 1 to 250 resources in a read work
  call.
- Explore's tab shows why a run with no target stopped and who acts, as for a run with a
  target, without "Nothing in … needs to change.". A stop whose cause names the target
  says only that the run ended without a result.
- A proposal can have a `targets.json`: 1 to 20 targets, each the id of a destination of
  the run, `tg_…`, and why, as `priv/schemas/artifacts/proposal-targets.schema.json` says.
  A push refuses a repeated id, and an id that is no destination of the run's explore
  inputs. Confirming the proposal sets the work item's targets in its order, and each
  stage after Explore runs once for each of them. The work item's page and Activity call
  its change request by the word of the target's integration. A proposal with no
  `targets.json` keeps the work item's target.
- A take in of a ticket sets no target on its work item and refuses no ticket for its
  target, as its Explore run reads every destination of the workspace. A run of Explore
  needs no target in any domain; a run of a later stage still needs one where the domain
  requires it. A take in again keeps the work item's targets from its last confirmation.
  The Backlog offers Take in for every open ticket.
- A run that ended with an end code shows each reader the action their role allows, below
  the same cause for everyone, on the work item, on Explore's tab and on the run page.
  Whoever may change the organisation's connections checks the connection to the target;
  whoever may save the workspace's harness corrects it; a workspace admin sees the cause of
  a machine of the workspace's pool; an instance admin sees the cause of a machine of the
  Qory Pool, or raises Largest environment image. Anyone else reads whom to ask.
<!-- /feature -->

- The work item page, the Backlog and Take in speak of the stage, not the run: "The stage
  did not start, because …", "Explore failed", "Build wrote no acceptance criteria." The
  button of an escalation names the workflow it starts again, such as **Write acceptance
  checks again**, in a dialog titled "Write acceptance checks again?". A stop cause is
  the whole point, with no "The run stopped:" before it, except `next_session_failed`
  before the first session, and `outputs_invalid` unless the run's end has exactly one
  output name. The page counts attempts, not run numbers ("Asked in Build, attempt 2"),
  and a fix for a machine asks the admin of your machines to make it.
- A run that qory closes with `next_session_failed` after a session reads on its work
  item "Build stopped after the session Plan implementation (2): the next session did
  not start.", with the session's name on the
  run page.
- A run that qory closes with `run_api_failed` reads on its work item "Build stopped,
  because Qory had a fault." Before, it read "The run stopped: its machine
  lost its connection during the run."
- A run that qory closes with `outputs_invalid` reads on its work item "Build stopped:
  the output release-notes does not meet its output type.", with the
  output that failed as qory reports it. Before, the line listed the stage's outputs.
- The Forager contract is vendored at a later commit. Its `dev.qory.run.exited` has
  `outputs`, the outputs that failed qory's check, with the reason `outputs_invalid`.
- A stop cause on the work item opens with the stage, not the run: "The stage's work could
  not be sent, …", "The stage stopped: it was lost, because its machine stopped
  responding." A comment from outside offers **Run Build again**, and its lines quote
  that label.
- Each workflow's session runs on the model and effort of its tier, the `tier` of the
  workflow's entry in the stack, in place of the `thinking` tier's. A workflow with no
  tier runs on `thinking`.
- The dialogs that start a run no longer say that the run uses model tokens, and name the
  pool as the pages do: “Starts Build on the Qory Pool.”
- A run with access `write` now locks the places it writes, its `write_place` and the
  `write_path` of each change request, in place of its work item. Runs that share a place
  go one after another in queue order, whatever their work item; a run that reads locks
  nothing. The run page says "Waiting for run #14 to end.", and a gate's Approve waits only
  for a run that writes the work item's draft. Each entry of `POST pushed-commits` and of
  `pushed_commits` in `GET work-item` has the place's `collection` and `write_path`, and
  Qory Apiary keeps the last commit of each place.

- The run API takes and gives a finding's stage by its id, `st_` and 10 characters, in
  `GET findings`, `POST findings` and their answers, in place of its name in lower case.
  The `open_blocking_findings` refusal has the stage's id, and its message the id with the
  stage's name: "Send changes-requested in place of passed: st_6ns22c4pav (Build) has 1
  open blocking finding."

<!-- feature: workflow_model -->
- A loop runs at most 2 rounds by default, where it ran 3: a new loop in the Workflows
  editor starts at 2, and a loop with no number of rounds stops after 2. A loop that
  gives its own number keeps it.
<!-- /feature -->

- The runs list's first column is Run, the run's number alone ("29"), before State.

- The runs list's preview of a run shows the run's id, under Run id after Machine id.

<!-- feature: workflow_model -->
- A close of a finding by a run of processes that start besides at take in alone, also one
  that names a change request, no longer moves the work item past a gate `none`: the close
  is kept, and the stage's next run or a member acts on it.
<!-- /feature -->
- The integration and run contract copies have what integrations added after
  `ca71b8a877`. A change that an adapter reports with `POST /v1/changes-seen` may have
  `base_ref`, the ref that the change request merges into, `author_name`, `created_at`,
  `body` and `body_format`. A change request in a run's documents may have `base_ref`, a
  next-session request may have `change_requests`, and a base of the findings may have
  `name`. Qory Apiary reads the last two, and refuses run documents that list one change
  request twice.
- The integration and run contract copies move to integrations `ca71b8a877`. At that
  commit the integration contract has `POST /v1/changes-seen`, with which an adapter
  reports the change requests of a collection, `write_path` on such a change request, the
  rules by which a change request is linked to a work item, with a shared table of key
  match cases, and `change.review_commented` also for a change request that no run opened.
  The run documents may have `change_requests`, the change requests that a run may write
  to. Qory Apiary writes no `change_requests` in a run's documents.
- The integration and run contract copies move to integrations `e97975d519`. At that
  commit, an adapter's work item event can name its change request with `change_ref`, the
  collection and the adapter's ref of the change there, and the events have four more
  kinds: `change.accepted`, `change.closed`, `change.handed_over` and
  `change.checks_running`. The run contract's files are the same as before. Qory Apiary
  has no endpoint for work item events, so no request or answer changes.
<!-- feature: workflow_model -->
- The verdict schema is the copy of qory's verdict format. A one-line text of a verdict,
  which is a point's `text` and `fix` and each `reason`, refuses every format character
  but the two emoji joiners. A posted verdict with a tag
  character, such as the flag of Scotland, is now `422` `invalid_artifact`. A stored
  verdict is not checked again. The format has `stage` for a `passed` verdict, the stage
  where a work item starts. Qory Apiary does not start a work item at a stage, so it
  refuses a verdict with a `stage`, on `POST verdict` and on a push of the artifact
  `verdict`: `422` `invalid_artifact` with `names` `["stage"]`. `POST verdict` answered
  `400` `invalid_request` for `stage` before.
<!-- /feature -->
<!-- feature: workflow_model -->
- Every screen shows a workflow by the name its harness gives it, in `name` of its
  entry in `qory-stack.yaml`, where it showed the workflow's id. A workflow the harness
  does not name, or whose name is not read yet, shows its id. The accept button of an
  escalation reads **Go on to** and the entry's name, such as **Go on to Record demos**,
  where it read **Start** and the workflow. Its dialog's title reads "Go on to Record
  demos?".
- The card of a stage that waits for a person has two controls: Accept as it is or Go on
  to the workflow it starts, and one Move back, a menu of the earlier stages and last the
  stage itself, "Build, from its first step", which starts Build again at its first step
  with your note and ticked criteria; earlier stages keep their results. Close work item…
  is in the work item's More menu.
- A member who cannot edit a workspace's process sees the editor's stage panel on
  Workspace settings › Workflows, with the same boxes, rows, folds and values, every field
  disabled and no button that changes anything, where the member saw a separate panel
  with the sequence as a list of lines. The Details tab's **Default machine type** is the
  owner's select, disabled, where the member saw a line of text. Each workflow's fold has
  its model choice too, disabled, with no **Save model choice**; with no default, its line
  reads "No default is set." Under a time limit, a member reads no hint of what to enter.
  Where an editor reads a step to take, a member reads the fact: "Anthropic API key works
  with no runtime in this version of Qory." and "No machine type has the key browser.",
  and the notice beside the machine type says only "Runs of make-mockups start on the
  default type, Standard." For a workflow the harness does not list, a member reads "Build
  waits and starts no run: the harness does not list capture-demo."
- In a workflow's return fold, "Pick this stage or an earlier one." shows once, as the
  fold's line, for a return to a removed stage. Before, the field showed it too.
<!-- /feature -->
- A disabled select has a faded chevron and the not-allowed cursor, on every page.
<!-- feature: factory -->
- A loop whose round passed its limit, as after an answer to a question of the last round,
  escalates with "4 rounds ran." or "4 rounds ran, and 2 review findings are still open."
  Before, the point read "4 of 3 rounds ran." A workflow whose returns passed its limit,
  as after a later version of the process lowered the limit, escalates with the returns
  that happened, "Went back 3 times." Before, the point had the limit as the count.
- A run's `notes` in `GET work-item` keep an escalation that a member accepted for every
  later run of the take in, in any stage. Before, the note closed at the stage's next
  approval, so a run of a later stage could raise again what the member had accepted.
  The work item's page lists the same notes, so an accept with a note stays under
  **Notes for the next run** while a stage is left to run. Once the last stage is done,
  the page lists no accept.
- While the newest `questions` of a work item cannot be read, `GET work-item` and
  `GET artifacts` answer `503` `unavailable`, a gate with no approval does not pass, and
  **Approve** and **Send** write nothing and show "Try again in a minute. The
  artifact store cannot be reached.", and a run's end at any stage is stepped again later.
  Before, a version that a run's change record links read as not linked, so
  a run could get the version before the change as its input or as `approved_version`.
- Under **What Qory needs from you**, the points that name a question are listed in the
  order of the questions' numbers, so "Answer question 2." comes before "Answer question
  3." A point that names no question keeps its place. The run API keeps the run's order.
- In **Earlier take ins**, a run's questions no longer have the line "Attempt 1 (Run 13)
  wrote these questions." under the run's line, which already reads "Attempt 1 (Run 13)".
<!-- /feature -->
<!-- feature: factory -->
- A version of an output that a run pushes counts as a change when a decided question of
  that run records it, with a `decision.changed` and `about` naming the output, as a
  person's note links a version today. Later runs read that version in place of the
  approved one, and the next approval by a person records it. In
  `GET artifacts`, `approved_version` is now the version a run builds to: the name's
  change, a version a person's note or such a question links, where there is one, else
  the approved version.
<!-- /feature -->
- A run that ends on a usage limit, a refused access or a fault in Qory reads Stopped,
  with its reason, and the run that continues it. The Stopped filter and the overview
  count such a run, and a target's counts leave it out of ended badly. A queued run reads
  when it starts, or which sign-in or value it waits for. The stored state `paused` is
  unchanged. In the API, only the `created_at` of a run that continues a stopped run
  changes: it is the time the run was queued.
<!-- feature: factory -->
- On the Executions tab, a workflow whose work waits on a limit reads Paused with that
  time.
<!-- /feature -->
<!-- feature: factory -->
- Close work item's question has one line under it, "To bring it back, use Take in again
  in the Backlog.", where it said what happens to the ticket on its integration and then
  that line; for a test work item, after the integration's uninstall, or while the
  Backlog leaves the ticket out, it has no line, where it had one.
<!-- /feature -->
- A run's diagnostics name an image step Pull the images, as the run page does, where
  they gave the image's whole reference with an upper-case first letter. They give no
  exit code for a step that ran no process, or for a run with no exit status, such as
  one with no session, where they gave -1. A failed image step's cause line on the run
  page names the image by its reference as Forager sent it, with the digest cut to 12
  digits.
- Run diagnostics keep the last 4 MiB of the run log, where they kept 1 MiB.
<!-- feature: secrets -->
- The Forager contract is vendored at a later commit. `CLAUDE_CODE_BUBBLEWRAP` and
  `IS_SANDBOX` are on Forager's deny list of variables: a run receives no variable of
  either name, and the form and the list say so.
<!-- /feature -->
<!-- feature: workflow_model -->
- When a stage offers only another round, after the run's verdict, a stopped run or a
  failed check, **Run another round** under “What Qory needs from you” is the filled
  button of the page, and the card's next step, such as **Start implement-changes**, is
  plain. **Send** is plain while the stage is escalated and one of those is filled. The
  points no longer end with “Run another round.”, a failed check's point no longer opens
  with it, the card no longer repeats “Waits for you: 2 points” beside the block, and the
  note has no hint. The Thread tab's **Comment**, and the gate's **Send** or **Approve**,
  are plain where a stage action on the page is the filled button. While Close work
  item's, Delete comment's or Cancel run's red confirmation is open, its button is the
  only filled one, and opening one closes the others.
- A run that stopped because Qory's harness could not be used on the machine pauses its
  stage: the work item page shows “Paused: a problem in Qory, not in this work item.” and
  Run another round, with no note and no criteria, and the stage and the Work items list
  read Paused, and the run reads Stopped. That round starts the loop again at round 1,
  with its full rounds. Before, it asked for a note, as for a stop the work item can fix,
  and counted a round. On Qory's harness, a failed check, a run with no verdict, a run that
  ended with an error or stopped reporting, and an escalate or open questions followed by a
  fault in Qory pause the stage too. Qory's harness is also the Qory harness chosen on the
  set-up step Harness, at any version.
- More stops with a cause in Qory pause a work item: the run's settings could not be read,
  its work was sent without permission or without a record, the next session could not
  start, or a machine of a pool shared with every workspace did not start the agent or
  stopped responding. A paused work item has only the button that runs the work again, and
  **Close work item**. Its questions come back after that run, with the answers you typed.
  Work that has already stopped shows this too.
- When a run's end names the harness module that stopped it (`fault` on
  `dev.qory.run.exited`), that module decides the card: a module of Qory's pauses the
  stage, even in a target's harness file, and the workspace's module asks for its fix,
  even on the Qory harness. A run whose end names none keeps the card its harness gives.
- The dialog before an act that starts a run names the stage the run is in first: “Starts
  Build on the Qory Pool.” For Approve and Confirm that is the stage they enter, or a later
  one where that stage passes on; for Accept as it is, the same stage, or the next one
  where the stage passes on; for Send, another round and Check again, the same stage,
  unless Send returns the work item to an earlier stage, then the
  stage it returns to, or a later one where that stage passes on; for Move back, the stage
  it goes to, or a later one where that stage passes on; for Switch, the stage after the
  gate that recorded the track, or a later one where that stage passes on. Before, it read
  “Starts a run of plan-the-build on …”.
<!-- /feature -->
<!-- feature: factory -->
- A run whose agent did not start says why on its work item and in Explore: “The run
  stopped: the agent did not start, because the machine could not pull the run's image.”
  or “… the agent did not start on the run's machine.” On the Qory Pool, “Nothing in
  acme/shop needs to change.” follows; on a pool of the workspace, “An admin of Main can
  see the cause on the page of run #128.” A run whose machine stopped responding reads “The
  run stopped: it was lost, because its machine stopped responding. Nothing in acme/shop
  needs to change.” Explore's step card says “Attempt 1 (Run 16) stopped before its agent
  started …” or “… was lost when its machine stopped responding …”.
<!-- /feature -->
- The run page says “machine stopped responding” for a run whose machine went silent, in
  the header, the rail, the timeline, the runs list and the announcer, which no longer
  counts the seconds without a heartbeat. It names the image codes in words, such as
  “image not found”, and “agent did not start”. The cause line of a failed pull no longer
  shows the reference of the environment image Qory Apiary built. On the Qory Pool, the
  fix after a failed step reads “Nothing in acme/shop needs to change.” in place of
  “Contact support with run #128.”
- The overview's **To review** says “Lost, machine stopped responding” for a run whose
  machine went silent, with a tip that says what that means for the run. Any other lost
  run says “Lost, end unknown”, and its run page “end unknown”.
<!-- feature: factory -->
- A run that qory closed with an end code it knows the cause of says the cause on its
  work item and in Explore, in place of “it ended without a result”, and its run page
  names it in words, such as “Failed · target not reachable” and “The run stopped: the
  machine could not reach acme/shop.” A cause on our side adds “Nothing in acme/shop
  needs to change.”; a cause on the workspace's side gives its fix, such as “Leave the
  changes of this work item to the run, then run another round.” A run that lost its
  connection reads “The run stopped: its machine lost its connection during the run.
  Nothing in acme/shop needs to change.”, and “Failed · lost contact” on its run page.
  A run that its harness stopped reads “The run stopped: a problem in the harness.” on
  its work item, “The harness stopped this run.” in Explore, and “harness stopped the
  run” on its run page.
- A missing image to build from reads “Nothing in acme/shop needs to change.” in place of
  “Contact support with run #128.”
- The set-up's **Test run** says that a lost test run's machine stopped responding, with
  “Nothing in Shop needs to change. Press Run the test again.” on the Qory Pool in place
  of a line to contact support.
- The Thread says “Attempt 2 (Run 20) was lost when its machine stopped responding, so
  Build has no result” for such a run.
<!-- /feature -->
- A run the lost-run check ended for its silence reads “Lost · machine stopped
  responding” in its header, rail and the runs list's preview. **Stop machine** gives its
  cause as “Machine stopped responding” in place of “Keep-alive lost”.
<!-- feature: factory -->
- The environment image, the base each target's image is built on, depends only on the
  workspace, the development container configuration (`environment_ref`) and the CPU
  architecture of the run's machine type, `amd64` or `arm64`. Runs of one workspace on
  one architecture share it, whatever their node pool, egress hosts or model keys; two
  workspaces never share one. Before, the image's name also depended on the node pool
  and on the hosts of the run's configuration. A build for a second target of the
  workspace with the same development container configuration and architecture starts
  from the environment image that an earlier build pushed, and builds only the target's
  layer on it. If the registry no longer has that environment image, the build fails,
  and the next build pushes the image again. A collection moved to another workspace
  leaves its images behind: the next run of its target there builds again.
- Node pools of one architecture share a target's image, so a second pool builds
  nothing: the target's runs on any pool of that architecture wait for one build, and a
  failed build stops only the runs of its architecture. A build lost for the first time
  stops no run while a pool of that architecture still serves the workspace, even when
  the pool that ran it was deleted: the next run builds again. A target's Environment
  card shows one line per machine architecture of the instance, headed “amd64 machines”
  or “arm64 machines”, in place of one line per node pool. Images and builds with no
  architecture, left by runs from before the instance had a machine type, show on a
  last line with no heading.
- The first build after the upgrade builds the environment image again under its new
  name; the images under the old names stay in the registry. The upgrade merges the
  environment records of each collection into one per workspace and architecture,
  keeping the newest image, and drops a record that no run built, so the next run of
  that target builds the image again. The target images on the records it keeps still
  serve runs.
- A run stopped by a failed build of its environment says what that means for the
  member, by how the build ended, and no longer asks for Rebuild. The work item reads
  “The run stopped: it did not start, because Qory could not prepare the environment for
  target acme/shop. Nothing in acme/shop needs to change.”; for an image that is too
  large, “… the environment image of acme/shop is larger than Qory accepts. Make it
  smaller, for example with a smaller base image in .devcontainer/devcontainer.json, or
  ask support to accept a larger image.”; for a build that failed, “… the environment for
  acme/shop could not be built. Its development container configuration, for example
  .devcontainer/devcontainer.json, may need a change; run #15's log shows why.” The run
  that built gets the same line when its build failed, in place of “it ended without a
  result.”; a run that built and was lost keeps its line. Explore's tab shows the cause
  under “The run did not start.” Run another round builds again. The run page's header
  reads “environment image too large”.
- A failed build of a run's environment says on whose side the cause is, with one line
  for each of four end codes. Explore's tab reads, for the repository's side:
  “acme/shop has no development container configuration. Add one on its default branch,
  for example .devcontainer/devcontainer.json.”; “The development container
  configuration of acme/shop asks for something Qory does not build, for example
  dockerComposeFile. Change it; run #15's log shows what
  was refused.”; “A build command in the development container configuration of
  acme/shop failed. Fix it; run #15's log shows which command and why.” For Qory's side
  it reads “Qory could not prepare the environment for repository acme/shop. Nothing in
  acme/shop needs to change.” The work item reads the same line after “The run stopped:
  it did not start, because”. The failed build step has the same line as its fix, in the
  diagnostics and on the set-up's test run. Once retention deleted the run's log, the
  step keeps the retention line in place of the two lines that point to the log. The run
  page's header reads “no development container configuration”, “development container
  configuration not accepted”, “a build command failed” or “environment could not be
  prepared”. The runs that waited for the build end as before. A build recorded before
  these codes keeps its line. The run contract is vendored at integrations `4878906`, and
  so are the integration and diagnostics contracts, whose files are the same; it changes
  only descriptions after `a3ece79`, where these codes came in.
<!-- /feature -->
- Texts name a run by its number, such as “Contact support with run #15.”, in place of
  its run id, and the number links to the run's page where the reader may read runs. A
  gateway whose deletion runs block names them as “run #15 in Shop”, and Activity names a
  created pool or gateway by its name. The run page keeps **Run id** and **Copy run id**.
- A run's page shows the run as one list of steps, on the tab **Steps**, which was
  **Timeline**: Queue run, Request machine, Start machine, Prepare machine, Start run,
  one Start session per agent session, named by its workflow, "Start session: Plan
  implementation", and with its count when the workflow ran before in the run, "Start
  session: Plan implementation (2)", then Stop the run and Stop machine. Each event is
  under the step it happened in: under a step of Prepare machine, the connections made
  or refused while it ran; under Start run, Run started and Policy applied; under each
  Start session, that session's events; under Stop the run, Run ended. There is no
  second list of events below the steps. Each event shows its time of day, such as
  “22:14:29”, which links to the event, in place of its time since the run started and
  its number; one legend, **Time** and **Took**, labels the list. A run with no list of
  steps keeps the tab **Timeline**, and Network access keeps each connection's time
  since the run started. The keys j, k, x, g e and the others move across every list of
  steps in page order, and open a closed step when they move into it. A run Qory Apiary
  refused has **Start run** failed, with Run refused under it, and the steps after it
  Skipped; a run that ended with no Run ended, as a lost one, has **Stop the run**
  Skipped. A queued run shows its list of steps with nothing under it. From a tablet's
  width the times line up in their column, a connection's time included. A run that
  builds its environment image shows **Build the environment image** in Prepare machine,
  after Compose the harness and before Pull the images, with the build's log and the
  events made while it ran; a failed build fails Prepare machine with its cause line, and
  the first Start session is Skipped. Texts that named an event by its number name it
  by its time, such as “The run reloaded at 21:59:14.” and “Last event at 21:59:14.”; a
  test run that stopped at the machine's start says “The test run stopped at Start machine.”

<!-- feature: workflow_model -->
- On Workspace settings › Workflows, a stage's card shows a lane for each track that the
  gates before the stage offer, headed with the track's name: its workflows in order, and
  each loop as a dashed box with “at most N rounds”. Tracks with the same workflows share
  one lane, such as “Standard and Fast track”. Where the canvas has room, two or three
  lanes sit side by side on a wider card. The card no longer shows `Runs on ...` lines,
  for a stage, a loop or a workflow: the lane headings show the tracks. The stage's panel
  still shows them, and the card still shows `Skipped on ...` under the stage's name.
<!-- /feature -->
- At Explore's gate, **Approve** is on the step card, under the card's line, on every tab
  of the work item, as the stage card has it at the stages after Explore. Where Explore's
  gate offers tracks, the tracks are on the **Explore** tab, where **Approve** records
  the selected track. On another tab, **Approve** is disabled until you pick a track on
  the **Explore** tab.
- The save of a harness document checks it against the run contract's documents schema
  at integrations `36090439`. A workflow of a stack that the document defines may have
  `judges`, `review_group` or `reviewers`, not both, `before_session` and `docker`, as in
  `qory-stack.yaml`. Below the top level, the schema leaves a member that it does not
  define open, so the save no longer refuses one, such as a flat key or another kind
  under `bind`, a module's `link` or a workflow's `time_limit`.
<!-- feature: secrets -->
- The Forager contract is vendored at a later commit. `NODE_USE_ENV_PROXY` is on Forager's
  deny list of variables: a run receives no variable of that name, and the form and the
  list say so. The contract also has `dev.qory.session.resume`, whether a session restored
  the conversation of the paused run that its run continues, and `with_prefix` on a
  variable that `dev.qory.run.policy_applied` lists as lost. Qory Apiary reads neither, so
  no run changes.
<!-- /feature -->
<!-- feature: workflow_model -->
- A run outside a loop that ends with no verdict, or such a session of a run of a stage
  with `shared_run: true`, goes on to the stage's next entry when a later entry runs and
  its workflow sets `judges: false` in the stack of the run's harness: in the stack file
  at the run's harness commit, or in a harness section without `extends`.
  Before, it stopped the stage with “The run stopped before its verdict.” Otherwise, as
  before, such a run stops the stage: when no later entry runs, or when its workflow has no
  `judges` or sets `judges: true`.
- A verdict that a workflow with `judges: false` pushes proposes no track, even when it
  has a `track`. When a person approves the gate with no track chosen, the approval
  records the track of the newest verdict with a `track` that a judging workflow pushed.
  Before, it recorded the track of the newest verdict with a `track` of any workflow.
- A stage with `shared_run: true` may have `read` workflows beside `write-no-push`
  workflows, as it may beside `write` workflows. `write-no-push` beside `write` is still
  refused. The save refusal reads “Give the workflows in Build one access level, or read
  beside one other level. They run one after the other on one machine.”, and a run that
  the claim stops for the mix shows “Set one access level for the workflows of this stage
  in the harness, or read beside one other level, then run the round again.”
- An escalation that offers **Switch to `<track>`** also offers the list of earlier stages
  and **Move back**, between the switches and **Close**. The line under **Move back**
  follows the stage picked: “Shape runs again with your note. You pick the track again at
  its gate.”, or “Explore runs again with your note.” where that stage's gate offers no
  tracks. Before, the card had no **Move back** beside a switch, and the server refused a
  move back. Every other move there is still refused.
<!-- /feature -->
- A run's verdict may have a kind or a point action that a later verdict format adds: a
  kind of a lower-case letter, then lower-case letters, digits and `-`, an action of a
  lower-case letter, then lower-case letters, digits and `_`, each at most 64 characters.
  Qory Apiary stores it, and reads such a kind as `escalate`: the stage waits for a
  person, with the verdict's points. Before, `POST verdict` refused such a kind with
  `400` `invalid_request`, and the review's points were lost. The verdict schema is the
  copy of qory's at `c37c7922`; with `escalate`, a `go_back` point is still refused.
<!-- feature: workflow_model -->
- On the work item page, the points of such a verdict show under "Your decision on
  Verify": "The review of Verify found 2 problems outside the acceptance criteria.", each
  point with "To fix: …" or "Needs your answer: question 1", and the small line "The review
  sent the result `approve-with-conditions`, which this Qory Apiary does not know, so
  Verify waits for you." A line under **Accept as it is** and one under **Move back** say
  what happens to the problems. A verdict `escalate` keeps its block.
<!-- /feature -->
- A runtime of Forager's `runtimes.json` may have a member that Qory Apiary does not read,
  and Qory Apiary ignores it, at any depth. The build fails for a runtime, or an `auth` of
  it, whose `must_understand` lists a member Qory Apiary does not read, and for a `scheme`
  or a `format` that the contract's lists do not have.
- A run's `dev.qory.run.exited` whose `must_understand` lists a member Qory Apiary does not
  read ends the run failed, “events refused”, and nothing else of the exit is read. Before,
  Qory Apiary read the exit whatever its `must_understand` listed. A member Qory Apiary
  does not read is still ignored.
<!-- feature: factory -->
- A node pool's starter may send a member that the provisioner contract does not define.
  Qory Apiary ignores it, at any depth, unless the request's `must_understand` lists it. A
  request whose `must_understand` lists a member Qory Apiary does not read gets `400`
  `invalid_request`.
- An adapter, a source or a run may send a member its contract does not define in these
  bodies: an adapter's declaration, listing of collections, sources disconnect, grant
  report, grant end, secrets upload and the secrets sealed in it, connect return token and
  answers to `resolve`, `run-credential`, `read` and `read-public`; a source's items,
  comments and failure reports; and a run's next-session request. Qory Apiary ignores the
  member, at any depth. A request whose `must_understand` lists a member Qory Apiary does
  not read gets `400` `invalid_request`; a connect return token or an answer with such a
  list is refused, and so is a run credential whose `must_understand`, or an apply
  item's, lists one. A run's push, verdict and repositories bodies still refuse a member
  they do not define. Of a run credential, Qory Apiary keeps and passes on to the run only
  the members it reads, an apply item's `methods` among them.
- A description whose top-level `must_understand` lists a member Qory Apiary does not
  read, such as `/roles/source/program`, is refused.
- An API's `auth` in an integration's description may have a member that the contract
  does not define. Qory Apiary reads the description and leaves the member out of the
  run's configuration. A description whose `auth` lists such a member in
  `must_understand` is refused, and Qory Apiary sends no key for it.
<!-- /feature -->
<!-- feature: factory -->
- A run's deadline follows its session time limits: the first session's limit plus 2 hours
  from the attach, then each later session's limit plus 2 hours from the end of the session
  before. Before, every run had 24 hours and 15 minutes. The machine lifetime in the claim
  answer is the most the run's sessions can take, at most 7 days.
<!-- /feature -->
<!-- feature: secrets -->
- A save of a variable refuses `AGENT_` alone, `AGENT_` followed by a digit, and names
  beginning `AGENT_QORY_`. A name that no run receives now says “No run receives it”, in
  place of “On Forager's deny list”, and a save of a name beginning `QORY_` says “names
  beginning QORY_ are reserved for Qory”, in place of “… reserved for Forager”.
<!-- /feature -->
<!-- feature: factory, secrets -->
- **Organisation settings › Model providers** is now **Model provider keys**, a list with
  one row per key, in the order the keys were added. A row has the key's name, or its
  identity line, such as “Claude subscription token · …2222”, as a link to **Edit key**;
  its provider, such as “Claude subscription token”;
  its workspaces; its state; and **Edit** and **Remove**. Workspaces show “Every
  workspace”, “Checkout”, “Checkout, Storefront, Billing” or, for more than three, “Checkout,
  Storefront and 3 more”. A key that the provider rejected shows “Needs a new key”, and a
  sign-in that needs renewing shows “Needs a new sign-in”, in place of the state. A member
  who is not an owner or an admin sees no **New model provider key**, **Edit** or
  **Remove**, and reads “Only owners and admins add model provider keys.” With no key, the
  page shows “No model provider key yet” and “Add a model provider key, so agents can
  run.” A provider's page and its **Add key** are gone; their addresses open the list.
- **New model provider** is now **New model provider key**. It adds one key and asks for
  **Provider**; an address, for a provider that needs one, such as LiteLLM; **Key**
  (**Sign in with ChatGPT** for a provider whose keys are sign-ins); **Workspaces**;
  **Resets**; **Pause for**; and, for a provider with limit windows, **Use up to**.
  **Workspaces** shows also when the organisation has one workspace: “Every workspace in
  Northwind” or “Only these workspaces”, with a checkbox per workspace and the current
  workspace ticked. With none ticked, the save shows “Choose at least one workspace.” A
  person with access to only some workspaces sees a checkbox for each of those alone. A
  save returns to the list with “Team subscription is added.”
- A new key gets the value ID `key-<n>`, the number after the highest among the
  organisation's keys of that provider kind, which no page shows.
  **Edit key** has **Workspaces** as **New model provider key** has; a person with access to
  only some workspaces reads “Every workspace in Northwind” there for a key of every
  workspace, and cannot change it. A save with other
  workspaces moves the key, with its name, value, settings and state, to a provider of its
  key group that serves them, or to a new one, under the rules of **Remove** for a
  provider's last key. Where the keys of that provider already use the key's value ID,
  the key gets the next free one.
  The message “Northwind Claude has 32 keys, the most it can have. Delete a key to add
  another.” is gone: a 33rd key is added like the others.
- A run uses every key of its key group: the keys of the organisation's model providers
  with the same provider kind, chain and settings (such as a LiteLLM address) that serve
  the run's workspace, as one list in the order that applied to one provider's keys, with
  the default key of the provider the model choice points at first. A run gets at most 6
  keys. When every key of the choice's key group is in cooldown, the run moves to the
  first fallback that has a key outside cooldown; it waits for a model key only when no
  step has a key outside cooldown. The waiting line shows the provider whose key leaves
  its cooldown first, of any provider of those key groups. In the run configuration, every
  key of a key group has the same `group`: the public id of the provider that the choice
  points at. The gateway then rotates and cools them together. A stage whose workflows use more than 6 key groups fails to save
  with “Use at most 6 model providers in one stage. Its workflows use 7: Northwind, …”; the
  providers of one key group count as one.
- The set-up's **Model** step lists one entry per key group in one list, with no “Shared in
  Northwind” heading and no “every workspace” mark. The workspaces of each key are on
  **Model provider keys**. **Add a key** on that step adds the key as **New model provider
  key** does, for the workspace being set up, or for every workspace when “Available to
  every workspace in Northwind” is on.
- A model choice and a fallback keep their provider. **Workspace settings › Model** lists
  one entry per key group, by the title of its kind and, for LiteLLM, its address
  (“LiteLLM at https://litellm.example.com”). A fallback in the choice's key group, or in
  the key group of an earlier fallback, shows “Choose another provider:
  Checkout subscription uses the keys of Northwind subscription, which is chosen already.”
- A save on **Workspace settings › Model** that drops a fallback, because the model now uses
  the fallback's keys, says so: “Model saved. Northwind Claude is no longer a fallback,
  because it uses the same keys as the model.” Before, the page showed “Model saved.” and
  one fallback fewer.
- **Remove** on a row asks inline, “Remove Night runs? Runs in Checkout stop using it.”
  (“Runs in every workspace stop using it.” for a key of every workspace), with **Remove
  key** and **Cancel**, and removes the key. When the key is its provider's default, the
  key added first of the others becomes the default. When it is the provider's last key,
  each model choice and fallback that uses the provider moves to another provider of the
  key group that has a key and serves the choice's workspace; the organisation's default
  moves only to a provider whose keys are a secret of the organisation and that serves
  every workspace the removed provider served. A fallback that then equals its choice's
  provider or another fallback of the choice is removed. When the key group has no such
  provider, the page shows “Add another key, or choose another provider in Workspace
  settings › Model, then remove Night runs. It is the last Claude subscription token key
  for Checkout.”, or, for the organisation's default, “Add another key for every workspace
  in Northwind, then remove Night runs. The organisation's default model uses Claude
  subscription token.”, and nothing is removed. While a run uses the provider, the page
  shows “Wait until the runs that use Night runs end, then remove it.”
- A waiting run counts a sign-in that is being refreshed in the background in its reason
  only for the keys it would get, the first 6 in order and none that needs a new key or a
  new sign-in.
<!-- /feature -->

- The harness contract's `process.schema.json` is vendored at a qory commit that has
  delivered artifact types, `type_settings`, and `when`, `unless` and `check` on a stage's
  outputs, and no `submit`. An entry of `artifact_types` may have
  `deliver: {send}`, and only a custom structured type has it; such a type has a
  `size_limit` of at most 786432 bytes. A process version made from such a template keeps
  the entries that have `deliver`, as the file has them, in its template record
  (`artifact_types`). The record has no entry of a type without `deliver`, so a read of
  the record finds no schema of such a type. A stage name, a workflow and `stack` are one
  line: a template with a control character, U+2028, U+2029 or a format character other
  than U+200C and U+200D in one of them is refused. An entry of a stage's `outputs` has
  `type` and, where it has them, a boolean `required`, `when`, `unless` and `check`, with
  the values the process schema of Qory Apiary takes, and no other member: a template
  with another member, or with a `required` that is not a boolean, is refused. A
  template's artifact type name, in `artifact_types` and in an output, must now start with
  a letter: a template with a type such as `3d-model` is refused. A custom type's name may
  still start with a digit, so the export of a workspace with such a type is a file that
  Qory Apiary refuses to read back; before, it read the file. A `submit` is dropped before
  the check, as before.
- When Qory Apiary reads a template from a harness source, and at **Update from
  harness**, it refuses a template whose stage lists one type twice in its `outputs`, with
  the fix first: "list each output type of stage Answer once: mockup appears twice". qory
  refuses such a template too. No JSON Schema keyword expresses this rule. A workspace
  made from the Qory harness's template does not get this check.
- Each value once called "machine key" or "start key" is renamed for what it is. The key
  that `qory access-key enrol` makes is a machine's access key; a setting of the harness
  section of a machine's `qory.yaml`, such as `runtime` or `model`, is a machine harness
  setting; a type such as `browser` is a machine type; and a model provider credential
  in a machine's `forager.yaml` is a local model provider credential. The Access key tab
  shows "Only owners and admins add a machine's access keys.", "Only owners and admins
  manage a machine's access keys." and "Reload the page: this machine's access keys
  changed, and that access key or code is gone."
- In a run's diagnostics, the machine type is `run.machine.type`, in place of
  `run.machine.key`. A harness document without `extends` may set `plan`, which starts
  with a letter, and `tier` on a workflow, as in `qory-stack.yaml`, and a workflow with
  `plan` has `access: write`. The copies of the integrations run and diagnostics contracts
  are at the commits that make these changes; the run contract there allows a session time
  limit of 1 to 1440 minutes, and Qory Apiary still saves a time limit of 15 minutes or
  more. A save whose workflow sets `plan` without `access: write` fails with a message
  that starts with the fix and contains the workflow's name.
<!-- feature: workflow_model -->
- Qory Apiary checks a next-session request in the order of the run contract's refusals.
  A run of Explore gets `404` `not_found`, and a run whose stage no longer runs it gets
  `409` `run_ended`, before Qory Apiary reads the body. A repeat of the newest session
  still gets its stored answer. `names` contains an unknown member at any length of its
  name. Without `workflow_model`, the request gets `404` `not_found` as JSON.
- In a stage whose workflows share one run, Run another round after a run that stopped
  in a loop starts the loop's first workflow.
<!-- /feature -->
<!-- feature: factory, secrets -->
- The run configuration's `model_credential` is now
  `default_model_provider_credential_name`, the default model provider credential, as in
  Forager's contract (`contracts/forager/v1`), which Qory Apiary copies at the commit that
  renames it; an API credential there has no `chosen`.
- The same copy of Forager's contract adds the `runtime.result` event of a Codex launch,
  and `agent` under the `codex` runtime's `model` and its `effort` in `runtimes.json`,
  which Qory Apiary keeps with the runtime's `model` and does not read.
<!-- /feature -->
<!-- feature: factory -->
- The claim builds an Explore run's `run_settings`, a stage's runs among them, with the
  feature `factory` or `secrets` off too: the choice's runtime and model, no model key,
  and, with `factory` off, no `time_limit_minutes`. A pool claims a run only with
  `factory` on, and `factory` needs `secrets`, so a claimed run gets the same
  `run_settings` as before. The runtime and model come from the first model choice in
  this order: a locked choice of the workspace, the workflow's choice at the run's
  target, the target's choice, the workflow's choice at the workspace, the workspace's on
  Workspace settings › Model, and the organisation's default. With no choice,
  `run_settings` has the catalogue's default runtime alone, and the run uses the
  gateway's key.
<!-- /feature -->
<!-- feature: workflow_model -->
- The answer to a next-session request has `model_choice`, the runtime and model of the
  session's workflow, resolved in the same order at the claim. Each session runs on the
  runtime of its workflow, or on the run's runtime where `model_choice` is the run's
  `run_settings`. The claim keeps the result for each workflow of the stage, so a model
  choice saved after the claim changes nothing for the run. `model_choice` has the
  choice's model on its provider where that provider has a key out of cooldown, else on
  its first fallback with one, else on its provider; and the run's `run_settings` where
  the choice's runtime or model is no longer valid, or its runtime is no longer in the
  catalogue. It has the default runtime alone where the workflow resolves to no model
  choice at any level: the session uses that runtime's default model. A choice whose
  provider was removed ends the claim `provider_gone`. Where the session's provider has
  no key and the keys of its later steps are all in cooldown, the claim leaves the run
  waiting for those steps' providers. A run takes the keys of each provider its sessions
  run on, each kept as a row of `run_model_keys`. The claim picks at most 6 keys in this
  order: the default model provider credential's provider's keys, then one key of each
  other provider, then the rest; `credentials` lists them provider by provider, the
  default model provider credential's provider first. Each key's entry in the run
  configuration has `group`, its provider's public id, so the gateway rotates each
  provider's keys apart from the others. For a session on a key of a provider other than
  the default model provider credential's, the answer has
  `model_provider_credential_name`, the key that session starts on; without it, the
  session joins the group of the run's default model provider credential.
<!-- /feature -->
<!-- feature: workflow_model -->
- The walk of a run records the plan type that the stack entry of the run's workflow sets
  (`plan`, under `workflows` in `qory-stack.yaml`) in the column
  `run_harnesses.plan_type`, which migration 20261119162000 adds. A run walked before the
  change, or whose stack entry sets none, has no plan type.
- **Accept as it is** and **Approve** need every required output. Where an accept takes
  the stage to its gate, after the last entry of its sequence, **Accept as it is** shows,
  and works, only while every required output of the stage has a version. An accept before
  the last entry starts the next entry, as before. While a required output is missing, the
  gate of every stage shows no **Approve** and takes no approval. For a stage with a
  workflow, a sent approval then reads "Write a comment and click Send. Approve needs the
  acceptance criteria.", or, where a comment returns the work item to an earlier stage,
  "Write a comment and click Send to go back to Build. Approve needs the verification."
  The gate's line and the line of a queued or running stage put "the" before each output
  type: "Shape needs the acceptance criteria", "then writes the spec and the mockup".
  Before, a member could accept a stage whose run stored no acceptance criteria, and only
  the gate of a stage with no workflow checked its outputs. The point of a missing output
  reads "The run stored no acceptance criteria.", with the output type's words; before,
  it read "No acceptance-criteria was stored in this stage. Run another round." Where the
  page shows no **Accept as it is**, the round limit's fix reads "Read the open finding,
  then pick Run another round." The return limit's point is the count of returns alone,
  whatever buttons the page shows. An optional output never stops either action. A member
  who may not decide the escalation sees, before the return limit's count and in place of
  the round limit's fix, "An approver of Verify decides: ann and ben.", with the names of
  the stage's listed approvers who are workspace members; "A member who may approve
  Verify decides." where the stage lists no approvers; and "Nobody may approve Verify.
  Ask an admin to list its approvers in Workspace settings › Workflows." where it lists
  no workspace member. For that member, the point of a missing output is followed by that
  sentence.
- Where an accept of an escalation starts a run of the stage, or an entry whose workflow
  the stage then waits for, the escalation card's button reads Go on to and the name of
  that entry, in place of **Accept as it is**: "Go on to %{workflow}", such as **Go on to
  capture-demo**. Its dialog's title reads "Go on to %{workflow}?" in place of "Accept as
  it is?", and its button "Go on to %{workflow}". The dialog's line names the stage: "Starts
  %{stage} on %{machine}.", such as "Starts Build on the Qory Pool." The
  entry's name is its `name` in the stage's `sequence` in the process version, else its
  workflow, read when the page is drawn and again at the click, after loops and
  `when`/`unless` conditions: for a loop, its first workflow; a later entry whose
  condition is not met is passed over; where every later entry is passed over and a
  required output is missing, the first workflow of the loop that the accept starts again;
  where the harness does not list the entry's workflow, that entry, which the stage then
  waits for. Qory Apiary's code and texts contain no workflow name. Where the accept takes
  the stage to its gate, the button reads **Accept as it is**, as before, while every
  required output has a version; where the stage escalates again, as when its checks fail
  at a loop's round limit, the button stays **Accept as it is**. Where the button reads
  **Go on to** and the entry's name, the fix of a round limit's point stored with its
  count of open findings reads "Read the open finding." or "Read the 2 open findings."
  The activity log line is as before. A round limit's point stored before that count has
  none: where the button reads **Go on to** and the entry's name, its fix reads "Read the
  2 open findings, then pick Run another round."
- On the tab of a stage with `shared_run: true`, each run of the stage is a fold in the
  runs fold: "Attempt 3 (Run 3) · 4 workflows · round 2 of 3 · passed · 2 minutes ago", or
  "round 1" for a run with no loop. Inside it, one row for each session in the order it
  ran: its workflow, "round 2" for a session in a loop, and "passed", "did not pass" or
  "ended without a verdict"; a session that runs reads "running · started …". The latest
  run's fold is open, earlier ones closed. The row of a session that did not fail, in a
  run that did not stop, reads how many demo videos and pictures it wrote, such as
  "recorded 2 demo videos and 3 pictures": a demo video counts once and a picture counts
  each file. A workflow entry that the runner passed over has no row and does not count as
  one of the run's workflows. A session that reported failed or cancelled reads that
  state. The run's line and its rows show the state of a run that stopped in lower case,
  like "passed": failed, lost, cancelled, paused or "time limit reached". The Ticket tab
  and the Thread show the run as before.
- In the list of a work item's outputs and on an artifact's page, a version that a run of a
  stage with `shared_run: true` wrote shows the round of the session that wrote it, "Run 3 ·
  round 2", and "Run 3 · round 1" for a run of a stage with no loop. In a stage with a
  loop, a version written outside the loop shows "Run 3", also before the loop starts.
- `acceptance-criteria` and `verification` are structured types: a version is one JSON
  file that matches `acceptance-criteria.schema.json` or `verification.schema.json`, and
  any other file, Markdown too, is `422` `invalid_artifact`. A criterion's id is once in
  the criteria. Qory Apiary reads no output's Markdown for data.
- A verification row has the state `met`, `not_met` or `person`, a criterion only a
  person can judge, and `evidence`, the observed line, `proof`, or both. `proof` lists at
  least one file, `{"type": "demo-video", "file": "scenario-2.mp4"}`, of any artifact
  type. A verification may have `sensitive_areas`, each `{"area": "dependencies",
  "files": ["package.json"]}`. The copy of qory's verification format moves to the
  contract's current one, which has no `not_verified`, so a push of a verification with
  `not_verified` is `422` `invalid_artifact` at `#`.
- A criterion's `check` is `Tests`, `Person` or `Demo: <title>`, such as `Demo: Pay with
  a gift card`. The copy of qory's acceptance criteria format moves to the contract's
  current one, so a push of a criterion whose `check` is any other text is `422`
  `invalid_artifact` at its place, such as `#/criteria/0/check`. A version pushed before
  keeps its `check` and shows it as written.
- A verification has the member `failed_scenarios`, required: each demo scenario
  that failed, `{"scenario": "scenario-2", "cause": "The total stays at 40."}`, and `[]`
  when none failed. The copy of qory's verification format moves to the contract's
  current one, so a push of a verification without `failed_scenarios` is `422`
  `invalid_artifact`, "at #, property 'failed_scenarios' is required". With it, a text
  or a line of a verification has no format character (Unicode category Cf) other than
  U+200C and U+200D, as in the questions format.
- A verification has the member `criteria_version`, optional: the number of the
  version of the acceptance criteria that the verification checked, an integer of at
  least 1, whose criterion ids `matrix` uses. It is absent for a work
  item with no acceptance criteria. A value that is not an integer of at least 1 is
  refused at `#/criteria_version`.
- The standard artifact type `explainer` is now `walkthrough`, a document of one Markdown
  file of up to 1 MiB. A run's push of `explainer`, or a template that lists `explainer`
  by name alone, fails, as with any type that is not standard.
- A work item has one set of acceptance criteria, under the name `main`. A run's push of
  `acceptance-criteria` under another name is `422` `invalid_artifact`, with `name` in
  `names` and a message that starts "Name the acceptance criteria main: a work item has
  one set of acceptance criteria, and this push has the name" and ends with the pushed
  name, such as "… this push has the name other."
- A question has `about` in place of `criterion`: `{"work_item": true}`, or the type and
  name of an output of the work item, with an `item` such as `ac-4`. A pushed question
  whose `about` points at an output the work item lacks, or at a criterion that no version
  of the acceptance criteria has, is `422` `invalid_artifact` with the fix first. Each
  question shows an About line under its asked line: "About the ticket", "About
  screenshot scenario-1", or "About acceptance criteria, AC-4" with the criterion's text
  as a quote. The field of a proposed wording is labelled from `about.item`, such as
  **Change AC-4:**. A question about an output with no `item` may propose the wording of
  a new entry of that output, such as a new criterion: its field is labelled **Add:**,
  and an answer with another wording keeps the option, with a note that starts with
  "Add: " and that wording. Where that option is picked with the field empty, the field
  shows "Write the wording to add, or pick another option.", and the round does not
  start. A `proposal` on a question about the work item is still `422`
  `invalid_artifact`. The copy of qory's questions format also has two other rules of
  qory's: the `type` in `about` starts with a letter, and a text has no format character
  (Unicode category Cf) other than U+200C and U+200D. A member's answer, note and edited
  wording, and a review comment or a reply, are held to the same rule, so one with such a
  character, such as the tag characters in the flag of England, is not sent: an answer
  shows "Remove the control or invisible characters.", a comment "Remove the invisible or
  control characters from the comment." and a reply "Remove the invisible or control
  characters from the reply.".
- Acceptance criteria show as a table: the summary, then **Id**, **Criterion** and
  **Check**, the ids in upper case. A removed criterion is struck through, with the badge
  **Removed** and its reason.
- Verify's list of criteria shows each criterion's id and its text from the newest
  acceptance criteria, its state, and no verified commit. The caption is "Model
  families: …". A row whose criterion has an open question links to it: "Answer question
  4.".
- While a run runs, an option's proposed wording shows as a quote under its explanation.
  An answered question shows the proposed wording of the option chosen as a quote under
  the answer.
- **Findings left unfixed** on the stage's tab at its gate, Explore's too, lists
  the stage's open findings and those a person accepted as they are, each marked
  **Blocking** or **Not blocking**. Each later
  stage's tab lists, in a frame after the stage's outputs, the open findings of the
  stages before it that the work item has left, and those a person accepted. The
  findings a person accepted follow a line such as "Accepted as it is in Build by dana,
  18 Nov 2026, 10:42." Approve at a person's gate with an open blocking
  finding, which a run of another process can raise while the stage waits there, reads
  "Write a comment and click Send. 1 blocking finding is open."
<!-- /feature -->
- A run's cost, the **Cost** on the run page that every spend total reads, is the sum, over
  the run's sessions, of the `cost_usd` of each session's last result line. It was the sum of
  all the result lines. A Claude Code launch with a subagent in the background writes up to
  three result lines, and each line has the launch's total so far, so a cost of 0.0129 showed
  as 0.0387. A run projected before this change keeps its cost until it is projected again.
<!-- feature: factory, secrets -->
- The tier `fast` is now `balanced`.
- A model choice for the workspace or the organisation's default needs a provider and a
  model for each tier: Thinking, Balanced and Light. A tier's model is one of the
  provider's models or suggestions.
- A run takes its tiers from the model choice in effect alone, and its model and effort from
  the Thinking tier.
- Qory Apiary sets a model provider key's value ID to `key-<n>` (one more than the last
  number it gave the provider's secret, so a deleted key's number is not given again),
  which no page shows. A key without a name shows as its identity line: for an API key,
  the provider's name and the last 4 characters of the key, “Northwind Claude · …9c2e”, or
  the provider's name alone when the key has fewer than 12 characters, when its last 4
  characters hold a control character, a format character or a line or paragraph
  separator, or when it was saved before this change; for an OpenAI sign-in, the
  provider's name and the email of the ChatGPT account, “Northwind OpenAI ·
  dana@example.com”, or, when the sign-in has no email, the name and “account …” with the
  last 4 characters of the account ID. The line shows on the provider's page, as the title
  of **Edit key** (“Edit key” stays in the breadcrumb), in “%{identity} is added.” and
  “%{identity} is saved.”, on Workspace settings and Organisation settings › Secrets and
  variables, in the Activity and audit lines of a key, and in the four waiting lines of a
  run, where it links to the key's **Edit key** page. The page of **Edit key** is at
  `…/keys/<row id>/edit`, with the key's row id, and a value ID in that address is not
  found.
- On a model provider's secret under **Secrets and variables**, a key's line shows the
  identity line in place of the value ID and the mask. The secret's menu has no **Add
  value**, and a key's menu has no **Rename value**. **Change value** and **Delete value**
  of a key are at the key's row id. The search over the secrets matches a key's name and
  identity line as the page shows them: the name, the provider's name, the last 4
  characters or the email find it, and `key-1` does not. A secret of any other kind keeps
  its value IDs, **Add value** and **Rename value**.
- The waiting lines of a run for a model key read “Waiting for a model key: sign in to
  ChatGPT again for %{identity}.”, “…refreshing the ChatGPT sign-in of %{identity}.”, “…the
  server is restarting; the ChatGPT sign-in of %{identity} refreshes after it starts.” and
  “…enter a new value for %{identity}.” The Activity line for a refresh that OpenAI
  answered with no account ID reads “Sign in to ChatGPT again for %{identity}: Qory Apiary
  could not refresh the sign-in, because OpenAI returned no account id (%{code}).” Entries
  written before this change keep their text.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A run receives the variables of its workspace. When a claim registers a run, Qory
  Apiary resolves the variables of the organisation, the workspace, and the target (a
  repository, in a software workspace) as they are then, and sends them in the run
  configuration's `variables` and, for a run with a target, beside `QORY_RUN_SYSTEM` and
  `QORY_RUN_REPOSITORIES`. The more specific level wins, and a lock of a broader level
  holds. The organisation's level is included while the feature `organisation_variables`
  is on. A later change reaches the next run: a run keeps what it received at its start,
  and its run configuration, and the digest of it, do not change. A run registered
  outside the workspace's queue, with `qory run register`, receives none. A run that
  builds its target's environment image receives them as any run. The Variables tab of
  **Workspace settings › Secrets and variables** and its pages read “A run receives
  these variables when it starts. A change reaches the next run.” The organisation's
  **Variables** page reads “A run receives the variables that its workspace and target
  inherit from this organisation, as they are when it starts. A later change reaches the
  next run.” The Secrets tab and the integration pages still read “A run receives only
  its security policy.”
<!-- /feature -->
<!-- feature: factory, secrets -->
- Forager's deny list, `denied-variables.json`, is vendored, and a run receives no
  variable of a name on it, whatever the case: its names, such as `PATH`, `HOME` and
  `BUN_OPTIONS`, its patterns, `*_PROXY` and `QORY_*`, its forge tokens, such as
  `GH_TOKEN`, and its model keys, such as `ANTHROPIC_API_KEY`. A save of such a name still
  works, except a name beginning `QORY_`, which stays refused, and the form and the list
  say “GH_TOKEN is on Forager's deny list.” and “On Forager's deny list”, which they could
  not show before. A connection's placeholder may still take the name of a forge token.
  The names and patterns of the list are now refused on save for a placeholder, in a tool
  role's `placeholders` of an integration's description and in a service declaration's
  `name`: `PATH`, `HOME`, `DOCKER_HOST` and a name ending in `_PROXY` are examples. Before,
  only a name beginning `QORY_` was refused there.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A run takes at most 126 variables and 64 KiB of names and values, which the run
  configuration's limit of 128 names leaves after its two names. A run whose workspace and
  target set more does not start. Its stop cause reads “The run did not start: it has 129
  variables, and a run takes at most 126.” or “The run did not start: its variables take
  65 KiB, and a run takes at most 64 KiB.”, then “Owners and admins of <workspace> remove
  variables on the Variables page of the workspace or its organisation, then start the run
  again.” Its work item reads “Remove variables in the workspace or its organisation, then
  start the run again. The run has more than 126 variables.” or “... The run's variables
  take more than 64 KiB.” A save of a variable is refused where it would leave a workspace or a
  repository with more than 126 variables, all levels together, and says “Remove variables
  at any level until each repository has at most 126. A run takes at most 126 variables,
  and this change would raise a repository's variables above 126.” Before, a save allowed
  128 names. The claim still refuses a run whose variables pass either limit, such as
  variables saved before.
<!-- /feature -->
<!-- feature: workflow_model -->
- A workflow's model choice needs a provider and a model for each tier, as the workspace's
  does, and has no fallbacks. While every key of a workflow's choice is in cooldown, the
  run uses the workspace's choice, then that choice's fallbacks.
<!-- /feature -->
<!-- feature: factory -->
- The run configuration of a run with `write` access has two credentials for its target:
  `work-1`, with `purpose` `work` and read access, and `push-1`, with `purpose` `push` and
  write access. An apply item of `push-1` has `push_refs`, a list of one ref:
  the work item's branch, for example
  `["refs/heads/qory/6-show-the-opening-hours"]`, so a push through that item may create,
  update or delete only that ref. Each item of `push-1`'s value, sealed for the gateway,
  has the same `push_refs`; a sealed item's `push_refs` are 1 to 64 full refs, none twice.
  `work-1` has none. A run with `read` or `write-no-push` access has `work-1` alone, a
  read credential. The adapter's run-credential call is the same for both entries, with
  `purpose` `work` and `access` `read` for `work-1` or `write` for `push-1`. The call and
  the answer have no `push_refs`, and an answer item that has them is refused. A run
  configuration takes up to 16 credentials, where it took 8, so a run with 6 model keys,
  the registry credential, `work-1` and `push-1` is served. The adapter calls of one
  secrets request run together under one deadline of 8 seconds from its start.
<!-- /feature -->
<!-- feature: factory -->
- A secrets request for a `work` entry that has write access gets `409`
  `credential_unavailable`, with no call to the adapter. Only `push-1` has write access.
<!-- /feature -->
<!-- feature: factory -->
- When a credential of a secrets request is refused, because its adapter call or its
  check fails, the Activity entry of each other credential of the request, issued or
  cancelled, shows the text “the request failed for another credential of the run, so this
  one was not sent”. A seal or record failure shows another text. The request is refused
  as a whole, and nothing is sealed or kept.
<!-- /feature -->
<!-- feature: factory -->
- A run with `write` access and no work item ends before it starts, with the stop cause
  `write_without_work_item`, because it has no branch to limit its push credential to. The
  run's page reads: "Contact support: a run that writes needs a work item.", and in a
  software workspace: "Contact support: a run that writes needs a branch, which comes from
  its work item."
<!-- /feature -->
<!-- feature: factory -->
- A target path with `{` or `}` ends the run `target_access_gone`, as one with `*`, `?`
  or `#` does. Forager's path grammar reads a segment written `{}` as a wildcard for one
  segment, so a brace in a target path could widen a run's access. A template of an
  adapter's apply item has no brace either, but `{target.path}`. A path in an adapter's
  answer, and in a sealed item, may have a segment that is exactly `{}`, as Forager reads
  it, such as `/repos/acme/shop/pulls/{}`. Any other brace in them is refused.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A gateway's report of its model keys may have `session`, an integer of 1 or more, the
  number of the session open when the gateway made the report. The report is stored and
  answered as one without it. A `session` of 0, or one that is not an integer, is
  `400` `invalid_request` with `names` `["session"]`.
<!-- /feature -->
<!-- feature: workflow_model -->
- An approval at a stage's gate covers the newest version of each name of each output
  type, such as one demo video per scenario, in place of only the newest version of each
  type. The stage's tab has a frame for each name, such as “demo video scenario-2 v1”, in the
  order of the names.
- A version that a run a member cancelled wrote no longer counts as an artifact's newest
  version: the work item's artifact list shows the newest version that counts, and the
  approval marks show no “v2 is newer” or “Changed after approval” for it. In the run
  API's artifact index, `newest_version` and `changed_after_approval` leave such
  versions out too.
- The gate button of a stage read "Approve" and the stage's name, for example "Approve
  Shape". It reads **Approve** now. The confirmation dialog is titled "Approve this
  stage?" and its button reads **Approve**. The line about a missing output reads "In
  Workspace settings › Workflows, give this stage a workflow that writes <outputs>.
  Approve needs <outputs>." for a member who may edit the process, and "Ask an admin
  to give this stage a workflow in Workspace settings › Workflows. Approve needs
  <outputs>." for another member, where it ended with the stage's name.
<!-- /feature -->
<!-- feature: workflow_model -->
- The notes for the next run, on the work item and in `GET work-item`, list only open
  notes. A note leaves the list once its stage is approved after it, by a member or
  automatically, and a move once the stage it moved to is approved after it. A move
  that resolves an open escalation is listed once, as the move.
- A stage whose gate is **No gate** records an approval of the newest version of each
  of its outputs when its sequence ends, then the work item moves on. Up to this change
  it moved on with no approval, so a later stage's input from that stage had no version,
  and a required one stopped the later stage. The approval has no member, and the
  stage's tab shows on its first output “Approved” and “Version 2 · Approved
  automatically · 15 Nov, 14:20”. When a member accepts the escalation that ends such a
  stage, the approval has that member: “Accepted by Dana”. In the run API's artifact
  index, an approval has `automatic`, and one a gate `none` recorded with no member has
  `"by": null`. The stage form says under **No gate**: “Recorded as approved
  automatically, with the time. At the round limit, a member decides.”
<!-- /feature -->
<!-- feature: managed_organisations -->
- An operator's people reach only the workspaces the operator operates
  (`workspace_operators`). No screen starts or ends such a link. In an operated
  workspace they read everything but its secrets and variables, and change nothing. The
  organisation's owners and admins keep every action in the workspace. Of the
  organisation the operator's people reach nothing: its people, policy, trail,
  connections, secrets, variables and settings are not found for them. The owners and
  admins of an organisation that has an operator connect its systems, add its gateways,
  lock its workspaces' rules, change its policy and make its first workspace, as in any
  organisation. An operated workspace is not deleted, and an operator is not deleted,
  purged or made an organisation, while a link stands.
<!-- /feature -->
<!-- feature: managed_organisations -->
- The organisation menu lists a workspace an operator operates under the operator, after
  the operator's workspaces, as "workspace · organisation", for a person who reaches it
  through the operator alone. The group "Clients of" an operator, with its folded heading
  and count, is gone; an organisation is listed only for its members.
<!-- /feature -->
<!-- feature: managed_organisations -->
- With `feature_visibility` on, an operator's people in a workspace the operator operates
  are shown the features and parts the organisation is shown there, and hidden those
  hidden from it. Up to this change they were shown the operator's features, so they could
  see more than the organisation was granted. An instance admin who reaches an
  organisation through the instance is shown every feature.
<!-- /feature -->
<!-- feature: managed_organisations, workflow_model -->
- On the Artifact types page of a workspace an operator operates, the organisation's
  owners and admins read one line under the table for the types the harness sets: "Set by
  the harness. To change it, ask the operator of this workspace." Before, they read "To
  change the schema, ask the operator of this workspace." under the line of each such
  type.
<!-- /feature -->

<!-- feature: factory, secrets -->
- A model provider follows the catalogue entry of its kind in the Qory Apiary release it
  runs on: its APIs, hosts, models and limit windows. Up to this change, a release that
  changed the entry a provider was added from stopped every provider of that kind: runs
  got no run configuration, **Edit** failed, and **Workspace settings › Model** asked to
  add the provider again, with its keys. After the upgrade, each provider takes the new
  entry, such as the 5-hour and 7-day windows of a Claude subscription, and a new model in
  its list. Only a provider whose saved settings no longer fit the new entry stops, and
  the page shows “Add Northwind Claude again in Organisation settings › Model providers:
  its settings no longer fit this version of Qory Apiary.”
<!-- /feature -->

- The product has one name, Qory Apiary. `EDITIONS.md` and the names of the editions
  are gone from the repository and the documentation.
- `QORY_FEATURES` set to `all` or `all-…`, and the defaults, which apply where it is not
  set or is empty and no features are saved, turn on every feature that is not off by
  default: `secrets`, `factory`, `workflow_model` and the Paths field of a policy rule's form are on by
  default, and the private image registry's feature, `registry`, is on where
  `QORY_REGISTRY` is set. Up to this change, those values turned on `observability` and
  `security` alone. An instance whose `QORY_FEATURES` is a list keeps the features in the
  list. To keep an instance with an unset, empty or `all` value as it was, set
  `QORY_FEATURES=observability,security` before you upgrade. An `all-…` value stops the
  boot when it leaves out a feature that a feature it keeps needs, such as `all-security`,
  `all-secrets`, `all-factory` or `all-security,path_rules`. Where `QORY_REGISTRY` is set,
  a value that leaves out `security` but not `registry` stops the boot too. To leave out a
  feature, also leave out every feature that needs it, as in `all-factory,workflow_model`,
  or list the features you want.
- When a run escalates, the work item page shows the block “What Qory needs from
  you”, with one numbered item for each point: the run's sentence on what is wrong or
  missing, then what you can do, “Answer question 4.”, with “question 4” linked to the
  **Questions** tab, or “Run another round.” A stop cause that has a fix, such as
  “Owners and admins choose a harness.”, shows that fix in place of “Run another round.”
  The block
  takes the place of the red banner “The run ended without a result” at the top of the
  Explore tab or of the stage's area, and the stage's note field and **Run another
  round** sit in it. In the side panel, the line “Waits for you: 2 points” links to the
  block; **Accept as it is**, **Move back** and **Close** stay there and take the note
  too. The step card is hidden while the stage is escalated. For a cause Qory Apiary
  sets itself, it writes one point: “3 of 3 rounds ran.”, “No spec was stored in this
  stage.” for each failed check, both at a round limit after failed checks, “The run
  stopped: it ended without a result.”, or “The run stopped before its verdict.” An
  escalation that was open before this change shows the agent's text as its points, one
  for each line. For a cause Qory Apiary sets itself, it shows the point of that cause.
  After a failed check whose outputs were all stored since, it shows no point. An
  `answer` point whose question the run withdrew asks for another round instead. A run
  that leaves questions open and escalates waits for answers first: its escalation is
  kept, the block shows its points, the **Questions** tab shows the questions, and the
  answers run the next round and resolve it; **Accept as it is**, **Move back** and
  **Close** are refused while the answers wait. “Waiting on you” counts an escalated work
  item for the approvers its gate lists who may resolve the escalation, else for its
  owner. A work
  item that left Explore while its proposal still waits, as after Explore's gate `none`,
  is not highlighted in the Work items list and is not counted in “Waiting on you”.
  Where a run ends without a result, with an error, lost or cancelled, and a proposal of
  an earlier round shows below its banner, the banner says “The proposal below is from
  an earlier round.” in place of “There is nothing to show or approve.”, and the
  proposal shows “· from an earlier round”. A run's verdict has `points` in place of
  `gaps`: 1 to 20 points, each `{text, action, question?}`, with `action` `answer` or
  `run_again`, required with `escalate` and absent otherwise; the schema is a copy of
  qory's `contracts/harness/v1/verdict.schema.json`. The run API refuses a verdict whose
  `answer` point is about a question that is not open: “Push the questions first, or
  point at an open question in verdict.json: point 2 is about question q7, which is not
  open.” The work item's answer to a run has `verdict.points` in place of
  `verdict.gaps`.
- Making a pool needs `node.set_limit`, the action that sets a pool's machine limit,
  with a limit or without one. One who may make machines and pools but may not set the
  limit is refused the pool; before, such a pool was made with a limit of 1. That person
  sees no **New pool** on **Machines**, in the **New** menu or in the workspace
  overview's **Send your first run**, and no **Add pool** on the set-up's **Machines**
  step. On an empty **Machines**, they read “Add a machine for one computer that stays
  registered.”, and `/machines/new-pool` shows “Ask an owner or admin to add the pool.
  Adding a pool needs the right to set its machine limit.” Owners and admins hold both
  actions, so what they can do stays the same. A machine's limit stays 1.
- Every workspace has a security policy, version 1, and each machine applies it narrowed
  by the `egress` section of its Forager file. With version 1, a run gets no tools and no
  credentials from the Forager file, and a machine in observe no longer reaches a private
  host in `gateway.egress.allow`.
- At start, and from `bin/migrate`, Qory Apiary writes a new policy version for each
  workspace whose document changes, shown as “Qory Apiary changed the policy”. The same
  render runs from `bin/apiary eval "Apiary.Release.policy_rerender()"`. If the key check
  fails, none of the three renders a policy, and the log has the line “Set
  APIARY_ENCRYPTION_SECRET and APIARY_SIGNING_SECRET to the instance's keys and run
  bin/migrate again: policy version 1 is not written and no policy is rendered again,
  because the key check failed.”
- A deny rule of a runtime's host is refused: “Remove api.anthropic.com from the rule.
  Claude Code needs this host, so no rule can deny it.” A rule that holds a runtime's
  host to paths is refused too: “Remove the paths from the rule. Claude Code needs every
  path on this host, so no rule can limit it.” A `*.` rule with paths is saved, and the
  runtime's host stays on every path. The rule form shows each refusal under **What this
  rule does** before **Add rule**.
- **Export** of a policy allows each runtime's host in `allow`, in the Forager file and
  in the policy file, once, sorted in with the other names. The export leaves out a deny
  of a runtime's host and the paths that a rule holds a runtime's host to, and writes
  `/*` for a runtime's host that a `*.` entry held to paths covers, as the served
  document does. A `*.` deny written in the file still blocks the runtime's host there,
  while a run served by Qory Apiary reaches it. The **Export** panel then shows the note
  “A `*.` deny still blocks a runtime's host that the text lists as allowed.”, and shows
  no note when the text has no `*.` deny that covers a runtime's host. A saved `*.` deny
  that an allow outranks is left out of the file, as before.
- The count of attempts with no rule on the Policy page, the list when you pick
  **Enforce**, and **Enforce would deny N destinations** on the Overview leave out the
  hosts of the runtimes, the integrations and the model providers, which enforce does
  not deny. A rule's paths on an integration's or a provider's host still count, because
  the document keeps them. Before, those three counted such a host as a destination
  enforce would deny. The Policy page's mode card shows “No run has reached out in the
  last 14 days.” only when no run reached out. When runs did, it shows “Every
  destination that runs reached in the last 14 days is covered by a rule or allowed for
  every run.” in observe where that is true, and “No destination that runs reached in
  the last 14 days was denied.” in enforce where none was.
<!-- feature: secrets -->
- `mix apiary.policy.rerender` prints “Rendered N workspaces again: M new versions, R
  refused, F failed.”, with “workspace” and “version” for a count of 1, such as
  “Rendered 1 workspace again: 1 new version, 0 refused, 0 failed.”, and exits with
  status 1 when a workspace's render raised or exited.
  Before, it printed the workspaces and the new versions only, and exited with status 0.
<!-- /feature -->
- The run page's **Steps** tab shows an overview of the run: its stages, a row for each
  agent, the agents' messages, the artifact versions the run pushed, failures, denials,
  and the tool calls that were the only call running when a network connection was made.
  Each row that has a duration shows it under **Took**, and each row with a line in the
  **Terminal** links to that line. The **Terminal** lists every tool call.
- A run's page folds each subagent into one row: its agent type, how long it ran or
  that it is running, its calls, and the first line of its last message. A finished
  subagent is closed and a running one is open. The row's chevron shows or hides the
  subagent's events, which stay in time order among the other agents' events. A link to
  one of those events opens the subagent. The x and Shift+x keys move to the next and
  previous denied call, including one inside a closed subagent, and open that subagent.
- A run's page loads more rows only through **Load earlier** and **Load newer**, so j,
  k and x work on a run with more than 300 items. The buttons count only events, and show
  no count of 0. The window drops rows only past 600 rows on the page, so **Load newer**
  skips no row.
<!-- feature: factory -->
- The Qory Apiary release contains no copy of the Qory harness. Qory Apiary reads the
  repository at `QORY_HARNESS_URL`, default `https://github.com/qoryai/harness`, at boot
  and every 5 minutes, and keeps each commit's files in the database. A test work item
  reads `examples/hello` on `main` of `QORY_BUILTIN_HARNESS_URL`, default
  `https://github.com/qoryai/qory`. Allow the server outbound HTTPS to the hosts of both
  repositories (`guides/install.md`).
- After a run on the Qory harness is queued, Qory Apiary reads the harness once. If the
  host is out of reach or returns `502`, `503` or `504`, the read runs again after 10 s
  and after 30 s, and the third failure ends the run before it starts. Any other failure
  ends the run at once.
- When a machine claims a run on the Qory harness, Qory Apiary reads the commit that the
  branch, tag or commit in the workspace's harness settings is at, and the machine
  composes the harness at that commit. A run at a full commit id makes no read at claim.
  A ref the repository does not have ends the run before it starts. If the read times
  out, finds no address or connection, or the host returns `429`, `500`, `502`, `503` or
  `504`, the run stays queued, and it ends if the reads still fail 10 minutes after the
  first failure. A run on a harness repository's branch reads its newest commit at claim
  too.
- **Request machine** on a run's page shows “pool default” only for a run whose pool
  sent no offers in its claim. A run on a machine type shows the type and its spec.
- A run's page shows the run's work item first on the line under the title, such as
  “#1 Add currency to orders”, with a link to the work item's page, as the runs list
  shows it. That line no longer shows the work item's id as one of the run's subjects;
  Details still does. For a run with no work item, the line is unchanged.
<!-- /feature -->
<!-- feature: workflow_model -->
- The hint “It does not choose the machine that runs it.” under **Default machine type**
  on Workflows and on Instance settings › Workspace types is gone. On Workflows it reads
  “Workflows that pick no machine type run on this one. The people who run this Qory
  Apiary add machine types.” On Workspace types it reads “New workspaces of this type
  start with this default. Add machine types in Instance settings › Machine types.”
- The stage form shows Inputs, Sequence, Outputs, and Gate in
  separate boxes, and each workflow's machine type opens from its row. A machine type that
  a save refuses shows an error on its row.
- The software workspace type's default stages and texts come from the Qory harness that
  Qory Apiary reads from its repository. Its Explore stage runs `explore-a-ticket` once
  per run, without a loop of 3 rounds. An instance with no save on Instance settings ›
  Workspace types gets them as one more version of the type. New workspaces copy that
  version.
- A workspace on a harness repository no longer has `explore-a-ticket` added to the
  workflows it lists: a stack that does not list it gets a cross on Stages, and Explore
  waits. A workspace on the Qory harness gets the same cross when its stack does not
  list it: `core` lists no workflows, so Explore waits there.
- The copy of the diagnostics contract adds the run's machine type, `run.machine`.
  A workflow name has at most 55
  characters: a lower-case letter, then lower-case letters, digits and hyphens.
  Workflows shows “Write a workflow name of lower-case letters, digits and hyphens that
  starts with a letter, at most 55 characters.”
<!-- /feature -->
<!-- feature: factory -->
- A run's requests to the run API show the host of `PUBLIC_URL`, such as
  `qory.example.com`, with no port, in place of `run-api.qory.invalid`: on Network access,
  on a run's Network access and Timeline, in the runs list's preview, in the workspace
  overview's To review, and in a repository's “Denied, 14 days”. The `host:` filter, the
  search and the Host filter find them by either host, and **Copy** copies the host shown.
<!-- /feature -->
- An action that starts a run opens a confirmation dialog over the page first: the
  action's name as a question, what starts, the action's note where it has one, and
  Cancel. Run Explore again and the stage card's Run another round open it on every
  click. **Send** opens it where it starts a run; Run the test opens it for a line that
  is not blank while no test run is running. Approve, Accept as it is,
  Move back and Check again open it only where they start a run: a stage with no workflow
  starts none.
<!-- feature: factory -->
- Take in, Take in again and Take in here open a wide dialog before anything starts:
  the ticket's text and comments on the left, and an optional comment on the right,
  which is added to the ticket's comments and posted to the ticket at its source where
  the source takes comments. The work item's Ticket tab shows each such comment as
  “Posting to <source>”, “Posted to <source>” with a link, or “Not posted to
  <source>” with the reason and **Post again**, where <source> is the name of the
  ticket's source. The ticket over the Backlog shows which work item a ticket whose
  work item ended is, who closed it or undid the take in and when, with **Take in
  again**; for a work item in another workspace the row reads “In <workspace>” and
  the button **Take in here**; a person who may not read that workspace sees **Take in
  here** on the row too, without the workspace. Details no longer has a First
  instruction row. Beside **Undo**, the work item shows that Qory Apiary removes its
  label from the ticket, and that the comment of the person who took it in stays,
  where they wrote one.
- A person approves a proposal with **Approve**, which replaces **Confirm** on the
  gate's button, the stage name, the status lines, the Thread, the audit label and the
  permission.
<!-- /feature -->
- A harness document's `bind`, in Workspace settings › Harness and the set-up's Harness
  step, is set by kind, then by role: `bind: {agents: {developer: web-developer}}`. The
  kinds are `agents`, `commands` and `skills`. An agents role takes one name
  or a list of 1 or more; a commands or skills role takes one name. A save of a list for a
  commands or skills role fails with “Give one name per role: bind.commands.ship is a
  list.”, and of an empty agents list with “Give 1 or more agents for
  bind.agents.reviewer: the list is empty.”
- The pages people in an organisation read no longer contain “instance”, “instance admin”
  or “this server”. Where only support can fix a case, the page shows “Contact support”,
  which links to the support address where one is set, and what Qory Apiary offers is
  named “Qory Apiary”. **Add an integration**, the work source and destination lists, and
  a target's Environment card keep their old lines for an instance admin. An integration
  that cannot be installed yet shows only to an instance admin, unless the organisation
  already has a connection to it. A flash or a form error has no link, so the support
  address follows “Contact support” there. The 503 error of the registry token endpoint
  contains “contact support” in place of the instance's log.
- `Apiary.Edition` has no callback `first_workspace_line/1`, and the callback
  `machines_who_may/2` takes the scope and the workspace, with no `:instance` pool:
  organisation people no longer see a Qory Pool that is not ready on the Machines step.
  The fixer of a stopped
  preparation (`Apiary.Runs.Preparation`) is `:support` in place of `:instance_admin`; the
  diagnostics document keeps the value `instance_admin`.
  The callback `connects_line/2` of `Apiary.Edition` returns an edition's sentence on who
  connects a system, for the steps Work sources and Destinations, or nil for the core's.
- The guides Install and configure and Hosting checklist are only for signed-in instance
  admins: `/docs` leads an instance admin to `/docs/admin`, which has every guide, and
  gives anyone else 404 there. The public documentation leaves them out of its pages,
  sidebar and search, and a link to them is its words. `mix docs` builds both trees. The
  guides stay in the repository's `guides` directory.
- Each workspace counts its runs from 1, and the console shows a run by its number and
  uses the number in its address: "Run 3" at `/acme/main/runs/3`, in the run page's header
  and breadcrumb, the Runs list, the Overview, a work item's page, Activity and the search
  results. A work item that moves into a workspace whose count is lower raises that count
  to the work item's highest number, so the workspace's numbers jump. A run's title, when
  it sent one, is the line under the header. An address with the run's `rn_`
  id, such as a link built from the API, sends on to the number's address in the same
  workspace. An address with a number the workspace does not have shows not found.
  Details shows **Run id**, the `rn_` id, with Copy, the run's menu copies the `rn_` id,
  a line that sends you to support has the `rn_` id, and the file name of a downloaded log
  is that id, `rn_0123456789abcdef.log`. A run's place in a take in reads "Attempt 2 of
  3". The API keeps the `rn_` id, and the diagnostics endpoint,
  `GET /v1/runs/<run id>/diagnostics`, takes only the `rn_` id; a number is `404`
  `not_found`.
- The Runs list shows, for each run, the workflow it ran (such as `explore-a-ticket`,
  with the stage and round that placed it), its work item as a link, and how it started,
  such as "Taken in by dana". The Host column is gone, and the Target column and the
  rail show only where a run has a target. `item:3` in the query, or the Filter menu's
  Work item section, keeps the runs of work item 3. Below 640 px a run is a card.
- A run's harness, Workspace settings › Harness and the set-up's Harness step read a
  public harness repository from its host over HTTPS, with no connection and no
  adapter: a repository the host serves to anyone is public. A harness source that is
  neither linked nor public fails with “… is not public, or does not exist, and no
  connection of Acme reaches it.” A repository too large to read, a host out of reach or
  on a private address, and a host that serves no git repository each fail with a
  separate line: the fix, then the cause. An instance admin allows the Qory Apiary server outbound HTTPS to
  each host the harnesses use, such as `github.com:443`.
- The workspace's **Nodes** page is **Machines**, at `/<organisation>/<workspace>/machines`:
  machines and pools first, then the gateways under the heading **Gateways**. On every
  page a node is a machine, a node pool is a pool, and an instance of a pool is one of
  its machines: **Machine limit**, **Running machines** and **Clear machine…**.
  **Instance settings › Nodes** is
  **Pool and gateway**, a page headed **Qory Pool and Qory Gateway**, at
  `/instance/qory-pool-and-gateway`. The old `/nodes`
  addresses send on to the new ones. The runs query takes `machine:`, and `node:` still
  works.
- An organisation's address follows its name, as a workspace's does. A rename in
  Organisation settings › General changes it, the page opens at the new address, and
  links to the old one stop working, with no redirect. A sign-up, the set-up link's page
  and the release command's claim make the address from the name too. A name whose
  address another organisation has, or Qory Apiary keeps, is refused there, never
  numbered: “Choose another name. Another organisation has the address /acme.” The audit
  log records the old and the new name and address of a rename.
- A name of an organisation or a workspace with no letter or digit from A to Z or 0 to 9,
  such as “—”, is refused at a sign-up, a creation and a rename, with “Choose a name with
  at least one letter or digit from A to Z or 0 to 9. The address is made from those
  characters.”
- Where the documentation is not built, `/docs` shows `mix docs` on a separate line, in
  code font, with an icon button **Copy command** that copies the command alone.
- An enrolment code starts with the prefix of its node's kind: `qecn_` for a node, `qecp_`
  for a node pool and `qecg_` for a gateway, then its 26 characters as before. A code
  enrols a key only on a node of the kind its prefix names; a code with another kind's
  prefix is refused as an unknown code is. A code made before the upgrade, `qec_`, no
  longer enrols: get a new command.
- Network access: a destination's row that shows “Rule added”, “Rule changed” or “In
  force in this run” gives its reason in the past tense, such as “No rule matched.
  Enforce mode denied it.”
- The organisation slug `integrations` is reserved as well: a sign-up or a rename to the
  name Integrations is refused with “Choose another name. Qory Apiary keeps the address
  /integrations.”
- An account's email address, at sign-up and when it is changed, and an invitation's
  address refuse a control or format character (a right-to-left override, a zero-width
  space and the like), a Unicode space, and bytes that are not UTF-8 text. Their 160
  characters are counted in code points, so a letter's accent marks count too. An account
  whose address already holds such a character still logs in with it. An invitation to an
  address with a NUL in it is refused with the address's error, not a server error.
- The AWS CloudFormation template is removed. A Qory Apiary release no longer attaches
  `apiary.yaml`.
- Forager opens a run once, at its gateway, and each session joins it. The events endpoint
  takes `dev.qory.run.started` only with `opened_by` `run`, and each session as
  `dev.qory.session.started` and `dev.qory.session.exited`. A batch with a
  `dev.qory.run.started` whose `opened_by` is absent or `session`, as Forager 0.7.0 sends
  it, gets `400 invalid_request`. Qory Apiary reads runtime events under their
  `dev.qory.runtime.*` names, and a run's runtime, command, image and terminal size are
  those of its last session with a runtime. A run recorded before the upgrade keeps its
  runtime, cost and log, and its Timeline shows no prompts, turns or results. Do not run
  `Apiary.Release.rebuild()` after this upgrade: it clears the runtime and cost of those
  runs, and the command, arguments, folder, image and terminal size.
- A gateway's address follows the contracts' rule: `https://`, a host name or an IPv6
  address in brackets, an optional port, and nothing after them, at most 300 characters.
  Before, an address could end in a dot and be up to 2,048 characters long. Qory Apiary does
  not start while a gateway's address breaks the rule: the migration stops, lists those
  gateways' ids, deleted gateways included, and changes nothing. Give each gateway that is
  not deleted a new address in its **Settings › General** on the release before, then
  start the upgrade again.
<!-- feature: secrets -->
- An integration description is refused when it goes past the limits the integration
  contract states (1024 list entries, 1024 members in an object, 4096 values, strings of
  16 KiB, 64 levels of nesting) or when an object in it repeats a member. An integration's
  settings are checked within a time and memory limit, and schemas no longer create atoms
  or apply casts.
- An integration's settings check counts large text toward its memory limit.
- An integration's settings check refuses a schema, or settings checked as regular
  expressions, whose patterns would take more than 16 MiB of memory once compiled.
<!-- /feature -->
<!-- feature: factory, secrets -->
- The access action `connection.write` is split in three. `provider.write` covers model
  providers, their keys and models, and the organisation's default model choice;
  `runtime.write` covers runtimes; `connection.write` keeps integrations, services, an
  integration's release and the organisation's service definitions. Owners and admins hold
  all three, so what they may do is as before; an edition can grant one without the
  others. A change to a model provider or a runtime leaves an audit entry of its new
  action, and the Audit log's “Integration changed” filter finds the entries of all
  three, those written before the split included.
<!-- /feature -->
- The sign-in cookies are `__Host-` cookies with `Secure`. The upgrade signs everyone out
  once. Over plain `http://`, sign-in works only in Chrome and Firefox, on `localhost` and
  loopback addresses; for any other host, Qory Apiary logs a warning at start.
- The image runs as uid and gid 65532 in place of `nobody` (65534). The Compose service
  `keys-owner` gives the volume `keys`, and everything in it, to 65532 at every start,
  without following a symbolic link. Without Compose, give the volume `keys` and its
  contents to 65532 before the upgrade, or the release cannot read the keys.
- The set-up link creates the instance's organisation and its owner's account with no
  workspace. After **Connect Qory Apiary**, the owner creates the first workspace on the
  kind cards of the organisation's overview, `/<organisation>`. Until the organisation
  has a workspace, each sign-in of a member of the organisation opens that page.
  On a new instance, `Apiary.Release.grant_instance_admin/2`, the release command an
  instance admin runs, creates no workspace either. Where an edition offers a sign-up
  without an invitation, that sign-up creates no workspace either. Before you load the
  demo, create a workspace and name it Main: `Apiary.Release.demo()` writes nothing while
  Acme has no workspace Main.
- Where a step of the set-up needs context, its page has a column headed “About” and the
  step's topic, such as **About harnesses**, beside the form, or under it below 1024 px,
  that shows what the step does.
<!-- feature: factory -->
- **Organisation settings › Model providers**, **Workspace settings › Model** and
  **Workspace settings › Harness** have a column headed “About” and the page's topic,
  such as **About model providers**, beside the form.
  **Provider**, **Model** and **Workflow source** are choice fields.
- The `factory` feature needs `secrets` as well as `observability` and `security`: a
  `QORY_FEATURES` list with `factory` and without `secrets` stops the boot. Set
  `QORY_FEATURES=observability,security,secrets,factory`; `all` leaves `factory` off, as
  it leaves off every opt-in feature.
- A set-up pass now includes the instance organisation's short name (organisation_slug).
  An adapter may use it to suggest a name, such as the GitHub App's name.
- Pages show an adapter's title from its description, such as GitHub, in place of its
  short name, such as github. The short name stays in settings and identifiers.
- Qory Apiary calls an adapter whose host resolves to a loopback address, `127.0.0.0/8`
  or `::1`, so an adapter may run on the instance's machine. Link-local, metadata,
  unspecified, multicast and broadcast addresses stay refused, and the host must still be
  `<adapter name>.<host of PUBLIC_URL>`.
- With `SSL_CERT_FILE` set to a PEM file, adapter calls trust its certificates in
  addition to the operating system's certificate authorities, and still check the
  certificate and the host. A file that is missing or contains no certificate stops the
  boot.
<!-- /feature -->
- An organisation at the address `/work-items` moves to `/work-items-2`, because
  `/work-items` is now reserved for the addresses of work items.
- Account settings, **Connect Qory Apiary**, and Instance settings › Mail and ›
  Configuration accept a sign-in from the last 15 minutes, up from 10: the time a set-up
  pass of the GitHub adapter lasts.
- A run keeps the runtime, command, image and terminal size of its last session with a
  runtime when a helper session with no runtime starts or resizes its terminal. A run with
  only helper sessions shows the values of the first one.
- A run whose machine never started it stays as a failed run, with its page and id. The
  cause is one of: the pool made no machine, the claim lapsed before the handover, or the
  machine stopped before it started the run. The run page, its preview and the runs list
  show the cause, the pool's name and the pool's reason. A run whose machine stops before
  it starts the run ends failed at once, not 15 minutes later.
- A run that did not start because its settings did not pass a check on the machine shows,
  on its page and in the runs list's preview, “The run's settings did not pass a check on
  the machine (image_unknown).” in place of “did not start: image_unknown”, and for
  `engine_unreachable`, “The machine could not check an earlier run's container
  (engine_unreachable).” Any other code keeps “did not start: <code>”.
<!-- feature: factory -->
- With a private image registry set (`QORY_REGISTRY` and the `registry` feature), Qory
  Apiary sends each run that builds its target's environment image the image address of
  its target, under the instance and the organisation, and a run starts only in an image
  at its organisation's address. A run whose stored image is elsewhere starts in the
  pool's default image. Without a registry, no image is built, and a target's page shows
  “Ask an instance admin to set up a registry to build this target's environment image.
  Until then, runs start in the pool's default image.” A run that builds the image in a
  workspace with no policy version runs under Qory Apiary's default policy, in observe
  mode with the hosts the integrations require, and its run page shows why on **Not a
  version made in this workspace**.
<!-- /feature -->
<!-- feature: factory -->
- A work item has no Declined state. A person who does not want a work item closes it,
  and **Take in again** in the Backlog brings it back. **Decline** and its question
  “Decline work item #12?” are removed from the step card, the questions and the
  run-limit card, and the **Declined** tab from Work items and the Backlog. The tabs of
  Work items are **Open**, **Waiting on you** and **Closed**. The run-limit card shows
  “To explore again, close the work item and use Take in again in the Backlog: the run
  count starts again, without this take in's answers.”, or “Close the work item if it is
  not wanted.” where the Backlog is off, and **Close work item…** for whoever may close
  the work item. The upgrade closes every declined work item (Migrations). Activity
  still describes an earlier decline as “Declined a work item”, and its filter no longer
  offers “Work item declined”.
- At Approve, the step card shows **Approve** and **Read the proposal**, which opens the
  **Explore** tab. A reader who may not act reads “You approve next” or “Dana approves
  next”. A person changes a proposal with a comment: **Change**, the edit page with
  **Confirm changes**, **Show Qory's words**, the caption “Qory shows it as plain text”
  and the proposal's sections (Complexity, Understanding, In scope, Out of scope,
  Approach, Not chosen, Facts and sources) are removed. The edit page's address,
  `/<organisation>/<workspace>/work/<number>/explore/edit`, returns 404. A proposal
  stored before the upgrade has no Markdown text: its frame shows the caption and no
  text.
- When a ticket closes at its source, Qory Apiary closes its live work item in the same
  transaction, and the work item shows “Closed when its ticket closed”. A run not yet
  handed to a machine ends; a run already handed over goes on to its end, and its result
  moves no stage. A ticket that moved to another collection of the same adapter, and is
  open there, closes no work item. Qory Apiary writes no audit entry for this close.
- The Backlog has two tabs, **Open** and **Taken in**. A ticket closed at its source
  leaves the Backlog: it is in neither tab, and its filter values go with it. Its ticket
  page still opens at its address.
- In the copy of Explore's contract, a run of Explore returns no
  result: `result.schema.json` is removed, and the run pushes `proposal`, `questions` and
  `review-comments` through the run API, where it reads them too. The run's inputs no
  longer have `answers`, `proposal`, `changes` or `run.of`, and `attempt` has no maximum.
  `GET work-item` no longer returns `answers`; a note of kind `answer` is an answer, a
  review comment or a reply. A version of `proposal` is one Markdown file of up to
  256 KiB, PNG, JPEG, GIF, WebP or SVG images, and an optional `sources.json`, at most 10
  files and 5 MiB together; an SVG uses only the elements and attributes that
  `docs/contract/run-api.md` lists. A question in `questions` has 0 to 4 `options`, each
  a `title`, an `explanation` and an optional `recommended`, true on at most one option
  of the question. `questions` and `review-comments` take only the name `main`, and a
  run's version that changes what members wrote returns `422 invalid_artifact`. A JSON
  file of a standard type with a key twice in one object returns `422 invalid_artifact`.
  A push that the end of its run overtakes returns `409 run_ended`, and no version is
  stored. Explore needs the `workflow_model` feature: without it the run API returns 404,
  and every run of Explore ends with no result.
- The access action `work_item.decline` is removed. **Close work item…** on the run-limit
  card needs `work_item.close`.
- After a run ends, a node pool with a machine limit waits until its starter reports the
  run's machine `gone`, or up to the machine's lifetime plus 60 minutes after
  `dispatched`. A starter that never reports `gone` keeps each slot that long. The limit
  counts the machines that may still exist. A claim whose machine was made, by
  `dispatched`, by the redemption of its run code, or by a report to
  `POST /v1/dispatches/<dispatch_id>/machine-end`, keeps its slot after its run ends,
  after a release or a close, until the starter reports the machine `gone`. `deleting`
  and `delete_failed` keep the slot. A claim with no machine frees its slot when it
  ends, as before. A lapsed lease still frees the slot and puts the run back in the
  queue. A machine that shows up after the slot was freed takes the slot back, even past
  the limit, so the pool's next claims wait: after a lapse, a release, a close or an
  undo, a `dispatched` refused with `409` or `410`, or a report other than `gone`; after
  a lapse, a release or a close, a run code redemption refused because the claim is
  stale or ended. The machine's lifetime is the claim answer's `max_lifetime_minutes`,
  or 1,470 minutes for a claim that ended its run before it registered it. The time
  counts from the last `dispatched`, handover, report or late machine, or from the
  claim when there is none. The endpoints' responses do not change.
<!-- /feature -->
<!-- feature: workflow_model -->
- On **Work items**, every tab shows a box for each stage of the workspace's process,
  with the stage's name and how many live work items are in it under the search and the
  filters. A stage that the current version removed keeps its box while work items are in
  it, with “From version 2. This stage is not in the current version.” The boxes list no
  work item. **Open** groups its rows under a heading for each stage, with the stage's
  count; a stage with no row on the page has no group, and a group has nothing to fold.
  A row under its group leaves out the stage's name: “Explore · Waits for a person”
  becomes “Waits for a person”. **Open** shows “Work items at a stage of the process. A
  finished one moves to Closed.”, and **Closed** shows “Finished work items, and work
  items that stopped: a member closed one or undid its take in, its ticket closed, or its
  integration was removed. Where the ticket of a stopped one is still in the Backlog,
  Take in again brings it back.”
- A work item closes when its last stage finishes, with no person, and shows “Every stage
  done” in **Closed** and in its Thread. In **Closed**, a work item with every stage done
  has an amber ring, and one that ended any other way a grey ring. Its ticket stays in
  the Backlog's **Taken in**, with a link to the work item and no **Take in again**,
  until the ticket reopens at its source. A reopened ticket shows in **Open** with
  **Take in again**, which moves the same work item back to Explore at attempt 1 of 3;
  the work item's page offers **Take in again** too. A work item whose last stage
  finished before the upgrade stays in **Open** until a person closes it or its ticket
  closes.
- An escalation card has no **Decline**. Its other buttons stay.
- The artifact type `proposal` is a document: one Markdown file of up to 256 KiB, in
  place of structured JSON, with images and an optional `sources.json`, up to 10 files
  and 5 MiB. A `questions` artifact contains every question of a work item with its
  answers, up to 1 MiB; a question has 0 to 4 `options`, and an option has an optional
  `recommended`, at most one per question. `review-comments` is a new standard type, up
  to 1 MiB. The page of a `questions` version shows each question's `context` as
  Explore's tab does, with raw HTML dropped and links only to http, https and mailto
  addresses.
<!-- /feature -->
- In a run's **Details**, the image a run started in has an **Image** row after
  **Wall**, and **Policy** and **Policy in force** show only for a run whose policy
  event arrived.
- Only an instance admin takes the instance actions: `instance.read`,
  `instance.review_connections`, `instance.mail_save`, `instance.mail_resend`,
  `instance.mail_on`, `instance.rename`, `instance.configure`, `instance.support_save` and
  `account.password_link`. An instance admin is an owner of the instance's organisation
  whose membership is not suspended and whose account is in use. A person outside that organisation gets not
  found, and an admin or a member inside it gets forbidden. A release command still makes a
  password link.
<!-- feature: observability -->
- `instance.read_observability`, `diagnostics_key.create` and `diagnostics_key.revoke` are
  instance actions.
<!-- /feature -->
<!-- feature: factory -->
- `instance.read_factory`, `adapter.create`, `adapter.edit`, `adapter.set_interval`,
  `adapter.delete`, `adapter.setup`, `node.set_instance_limit`, `harness.assigned` and
  `harness.unassigned` are instance actions.
- A gateway's request for a run's work credential while `factory` is off returns 404, with
  no call to the adapter and no Activity entry.
<!-- /feature -->
<!-- feature: workflow_model -->
- `workspace_type.edit` is an instance action.
<!-- /feature -->
<!-- feature: observability -->
- Two access actions are added: `run.list_instance`, which a diagnostics key takes to
  list the instance's runs (`GET /v1/runs`), and the instance action
  `instance.read_machine`, which shows an instance admin **Started as (instance admins)**
  on a run's page.
<!-- /feature -->
- An instance admin who stops being one while a page of Instance settings is open moves to
  `/`. Before, the page and its buttons stayed until it was reloaded, and each save failed.
<!-- feature: factory, secrets -->
- The Keys column of **Organisation settings › Model providers** shows how many keys each
  provider has and how many of them are in cooldown, such as “3 keys, 1 in cooldown”, in
  place of a number, and, after that, how many need a new key (the provider rejected the
  key's value, or its sign-in needs a new one), such as “3 keys, 1 in cooldown, 1 needs a
  new key” or “3 keys, 2 need a new key”. A count of 0 is not shown. A provider's page
  shows each key's state in place of a mask.
- Where the keys that a run can use are each in cooldown or need a new key, with at least
  one of each, the run page says “Waiting for a model key: every key of Northwind Claude
  is in cooldown until 14:00 or needs a new key.” (“every model key”, with no name, where
  the run has the keys of several providers). A key of another organisation's provider
  that needs a new value does not count. The time is when the first key leaves its
  cooldown. A paused run says the same in its
  paused line: “Paused: every key of Northwind Claude is in cooldown until Fri 14:00 or
  needs a new key. It continues in run 15.” Where all keys are in cooldown, or all need a
  new key, the lines are as before.
<!-- /feature -->
- `observability` is always on: `QORY_FEATURES` no longer turns it off.
- A feature that a later release adds starts at its default, even on an instance whose
  features were saved.
- The integration contract and the data descriptions are vendored at integrations
  `8f7e990`. The Anthropic, Claude subscription and OpenRouter descriptions, and the Model
  lists, offer Claude Fable 5.2 in place of Claude Fable 5.1. The contract's schemas leave
  an undefined member open. A description with a `publisher`, or a data description with a
  `program`, is read. The `document` of the description keeps the member. The adapter
  declaration, the bodies of calls to an adapter and source items still refuse an
  undefined member. So do the grant end, the sources disconnect and the feed writer, and
  their tests keep that. The `openai-subscription` description has the text of `f00e38a`.
  A description may have `links`, 1 to 16 entries of a `system` and a `template` (a link
  with placeholders for a path). The schema refuses a template that is not `https`, has a
  port, a query, a fragment, an unknown placeholder or more than 2048 characters. The
  `document` of a description keeps `links`. The reply to a
  change request is checked against its `applied` list, and a source description against
  its `applied_titles`: a reply or a description whose list breaks the contract is
  refused, where before the member was not read. The run contract, with its findings
  records and the check fixtures of `DocumentsCheck`, and the integration definitions that
  it refers to are at `f00e38a`, and so are the run documents schema that the harness save
  reads, the diagnostics contract and the provisioner contract. The explore contract is at
  `4ad23d9`.
- The reply to a change request (`changes-submitted.schema.json`) and the reports of a
  change request (`changes-failed.schema.json`) are vendored with their fixtures.
  `POST /v1/work-items/changes/submitted` reads the reply.
- A `qory.yaml` or `harness.yaml` with `hooks` and no `extends` stops the run, and the run
  page shows the fix. Before, when the file listed modules, the run stopped later on the
  machine, where qory refused the hooks; when it listed none, the run took the next
  harness.
<!-- feature: factory -->
- A target's environment image is built by the run that needs it. When a pool takes the
  first waiting run of a target and no image of the target's `environment_ref` serves
  that run's machine architecture, and no other run builds it, that run builds the image
  before its work. Its documents have `build`, with the `environment_ref`, the registry
  addresses and, where one is saved, the largest prebuilt image, and `must_understand`
  lists `/build`. The target's other waiting runs on that architecture wait for that run
  until its build is over: once its report of the image is recorded, at the start of its
  first session when no report has arrived, or at its end when its report has arrived;
  they then start in the image it built while that run goes on with its work. Where no
  image serves them then, because the run started its session with no report, the next
  run builds the image again. If the build fails or runs past its time, or two runs in a
  row that build the image are lost, the waiting runs end with the cause `build_failed`,
  unless an image of the target serves them. A run whose build is over records no build
  failure when it ends. After the first loss, the next run builds again. A run that
  builds has 75 minutes more before it counts as lost, and its machine lives 75 minutes
  longer. It gets its workspace's and target's
  variables, as any run. Up to this change,
  a separate prebuild run built the image, with no work item and none of the workspace's
  variables, and the target's runs waited for it. The run contract copy moves to
  integrations `203f06b`.
- On **Instance settings › Configuration**, the part **Prebuilds** is called
  **Environment images**, its setting **Largest environment image** in place of
  **Largest prebuilt image**, in Activity too, and its note reads “A change applies to
  builds that start after it.”. A save reads “Largest environment image saved.”. The
  setting's hint reads
  “How large an environment image a run may build. A build whose image is larger fails.”
  A run's line while it waits for its target's image reads “Waiting for the environment
  image: run #128 is building it.”, the number a link to that run's page, or “Waiting for
  the environment image of northwind/storefront.”, in place of “Waiting for the
  environment image: a build of northwind/storefront is running.”. The Activity entries of images recorded
  before this change read “Recorded the image the run built”, and a run page's policy
  note reads “This run
  built the environment image under Qory Apiary's default policy, because this workspace
  had no policy version when the run started.”
- A run page's Image row reads “Built for this target” in place of “Prebuilt for this
  target”. A run that builds its environment image and fails reads, as how it ended,
  “environment image build failed”, “environment image over the size limit” or “image
  to build from not found” in place of “prebuild failed”, “prebuilt image too large” or
  “environment image missing”. For the last two, the cause line of the failed step says
  why in place of pointing at the step's output, which does not show it: “The image is
  larger than the size limit. Make the image smaller, or contact support to raise the
  limit.” and “The image this build starts from is no longer in the registry. Contact
  support with run #128.”. The report of an image is checked on the page of any run
  that sent one, not only of a prebuild, and where the image was not saved, How it
  ended in the header says what happened. A report from a run that was not asked to
  build reads “The environment image was not saved, because this run was not asked to
  build it. Later runs are not affected.”
<!-- /feature -->
<!-- feature: factory -->
- No document composed from this version on has `push_ref`, the one ref that a push
  credential's apply item had before `push_refs`, so a run needs a Forager and a qory
  that read `push_refs`. A run with `write` access that is open across the upgrade is
  refused its next secrets request, `run_configuration_superseded`: the document
  composed for it after the upgrade has `push_refs`, so its digest is not the one the
  run started with. The Forager contract is pinned at the commit where it has
  `push_refs` (`.forager-contract-ref`).
<!-- /feature -->
<!-- feature: workflow_model -->
- Verify shows a delivered change, such as a pull request, by its title: at the gate and
  in its input frame, linked once delivered, else "· not delivered yet". The change's page
  shows only the title, the link and the description, formatted.
- A gate no longer says "Read the inputs below, then approve."
<!-- /feature -->
- The organisation slug `oauth` is reserved, for the addresses that sign people in to
  connected applications.

### Removed

- The kind `watch` of an adapter's change feed, which Qory Apiary no longer wrote.
<!-- feature: workflow_model -->
- The finding severity `needs-approval`, and the list of findings that need your approval
  on the gate card. A run that raises such a finding gets `400` `invalid_request`, and a
  finding stored with it becomes `non-blocking`.
- `stages`, and `stage_id` of each entry of `pushed_commits`, in `GET work-item` of the run
  API. Use qory at `1f6ca9ee` or later, which does not read them: an older qory starts a run
  at the approved version's commit, without the commits that a later stage pushed after it.
<!-- /feature -->

- The verdict's `full_suite` member in the run API, and the full test suite's line on a
  work item that showed it. A verdict with `full_suite` gets `400` `invalid_request`. The
  workspace type setting `full_suite`, which says when the suite runs, stays.

- The standard artifact type `change`, with its JSON Schema and its view, which showed a
  change's `url` as a link. The type `submission` of the software factory template
  replaces it. A run's push of `change` now gets `422` `unknown_type`, as any type the
  workspace does not have, and **Artifact types** no longer lists `change`. Stored
  versions of `change` stay, and their page has a download link for the file.

<!-- feature: managed_organisations -->
- An operator relates only to the workspaces it operates (under Changed), not to whole
  organisations. These parts of the earlier model are gone:
  - the operator's pages of the organisations it managed ("Clients"), with their sidebar
    entry, the creation of such an organisation and the invitation of its first owner,
    and the Clients view, the Operator column and the filter by operator on
    **Instance settings › Organisations**;
  - policy requests: an operator's requests for changes to the security policy of an
    organisation it managed, with their pages and notices;
  - transfers to an operator, an organisation leaving its operator, and an operator
    dropping an organisation;
  - an operator's grants of features to the organisations it managed;
  - an operator's assignments of harness sources to the organisations it managed;
  - the operator's chain of model providers and choices for the organisations it
    managed, and the operator's gateways serving those organisations' workspaces;
  - the callbacks of `Apiary.Edition` that only that model used:
    `model_choice_chain/1`, `operator_chain_organisation/1`, `operator_chain_writer?/1`,
    `operated?/1`, `harness_owner/1`, `harness_source_allowed?/3`, `client_reads/4`,
    `serving_organisations/1` and `served_organisations/1`.
<!-- /feature -->

<!-- feature: factory -->
- Prebuild runs: the run of the step `prebuild` that a claim, a Rebuild or a missing image
  queued for each pool, its 100-minute machine and 75-minute limit, the end of waiting
  prebuilds of a deleted pool, and their requeue after a lapsed lease or a release. On a
  target's page, the pool line “A build is waiting.” is gone, and so is the waiting line
  “Waiting for the environment image: a build of northwind/storefront is queued.”. In
  the runs list, the Workflow cell no longer shows “Prebuild” or “n/a”: it is empty for a
  run with no workflow. A prebuild run that ended keeps its run page.
- A target's page no longer has **Rebuild**, and a run page no longer says to rebuild a
  target whose image was not saved: images build again by themselves, for a new
  `environment_ref`, an image the registry lost, and a new prebuild image of the pool.
  Activity keeps the entries of earlier Rebuilds.
<!-- /feature -->

### Fixed

- The organisation menu no longer shows the button **Organisations**, a phone's way back, on
  wide screens.
<!-- feature: factory, workflow_model -->
- The page of a run of several workflows shows the workflow that runs now, or ran last, in
  its header and as **Kind** in Details. Before, it showed the first one.
- `workflow` of a run in `GET /v1/runs` is the workflow that runs now, or ran last, and
  `?workflow=` finds the runs that run or ran that workflow, or will start with it. Before,
  both read the first workflow alone.
- The Runs page shows `hello` for the run of a test work item, and its Workflow filter and
  `?workflow=` find the run by `hello`. Before, the page showed the workflow of the item's
  stage once the session started, and the filter found the run by that one.
- A run that a member has in a program on their computer shows the workflow that runs now, or
  ran last, on the Runs page, in `GET /v1/runs` and in the header of its page, and is found by
  each workflow it ran. **Where the work was** on the Overview counts its time. Before, the
  lists had its first workflow alone, its page had none, and the Overview left its time out.
- When a new version of the process is saved while a run of a process beside a stage, such
  as Fix failed checks, is queued, that run stays queued and the stage goes on as it was.
  The run starts under the new version. It ends only where that version no longer has its
  process, the stage it was queued at or the work item's stage, or, for Update from base, a
  Resolve conflicts with a workflow. Before, it ended, and the stage ran a second time
  beside its run. Such a run queued again after the work item moved on, and the run that
  picks the stage where a pull request's work starts, start after a save too: before, they
  stayed queued for good.
- When Resolve conflicts, Fix failed checks or another process beside a stage stops, the
  stage keeps its gate or its question. While the cause is open and no run of the stage
  works, the work item's page shows why the process stopped in place of them, or "Paused: a
  problem in Qory, not in this work item.", with the button that runs the process again.
  With the second text, the Work items list reads Paused too, and no other act but closing
  the work item goes on. Before, the stage could lose its gate for good, or wait with no
  word of why.
- **Start a run** on a comment of a linked change request starts its process again after a
  run of it that died or was refused.
- "Resolve conflicts again" starts Resolve conflicts where it had stopped before. New failed
  checks or a new conflict start a stopped process again too, until it stopped as many times
  as its `round_limit`; then only the button does. Before, nothing started.
- A process beside a stage whose run ends with no result, as on a lost machine, stops and
  shows it. Before, it read as running and never ended. A run that ends before its agent
  starts shows it too, also one that your request for changes, your comment or the “…” menu
  started, and the next run reads your note. Before, nothing showed.
<!-- /feature -->
<!-- feature: factory -->
- Each line under **What Qory changed** shows what changed, such as "AC-3 was already
  met.", and links to the decision, which has the reason. Before, the line showed only the
  reason, such as "The product already does this.".
- A run you started with a comment on a linked pull request, and that is queued again
  because its environment image is missing, works on that pull request and reads your
  comment. Before, it did neither.
- The page of a run that could not start, such as when its harness could not be read, reads
  “The run did not start.” and shows the cause and the fix that its work item shows.
  Before, it showed a code, such as “did not start: harness_unresolved”.
<!-- /feature -->
<!-- feature: factory, workflow_model -->
- A stage's run whose environment image is missing, or whose weekly build of it failed, is
  queued again also when another process, such as Resolve conflicts, ran meanwhile. A run
  that stopped at a usage limit or asked for variables goes on then too. Before, the stage
  waited for a person.
- A process that stopped and runs again goes on in the run that is queued again for its
  missing image, also after a stop at a usage limit. Before, the process stayed on running
  when its event cleared while that run waited.
- A work item's page, its row in the Work items list, the take in dialog and the Runs list
  name a stage as the workspace's process does. The tab of the stage after the first one,
  when a track skips it, says which proposal version the next stages work to under any
  name. Before, these texts said Explore, and that tab had the line for a stage named
  Shape alone. A run's lines in the Thread name the stage that the run ran, also where it
  is a stage of another process or one the process has no more, and the run that starts a
  change request's work item by its workflow.
- A work item at a stage that the process has no more reads "Waits for a person" in the
  Work items list once no run is there, as on its page. Before, the list said "Ready for
  Shape".
- A work item at a later stage whose run is queued reads "Queued" in the Work items list,
  as on its page. Before, the list said "Running".
- "Ready for" in a work item's Thread names the process's next stage that the work
  item's track does not skip, and is left out after the last one. Before, it always said
  "Ready for Shape".
- A work item's title with a tag character, such as U+E0067, or with only U+200C and
  U+200D, is left out of a run's documents. Before, the documents had such a title, which
  the integration contract refuses.
- The questions of a run that a comment or an event started can be answered at every
  stage's gate, also where the stage runs no workflow. The answers start that run's workflow
  again, and the gate waits as before. Before, the page showed such questions as text, with
  no way to answer them.
- A work item in several repositories leaves a stage once the run of each repository has
  its result. Before, where a stage's steps share one run, as in Build and Verify, the
  first run to end moved the stage on: a run still in the queue ended as no longer needed,
  and one at work ended after its current step. A question from one repository's run
  reaches a person once the runs of the other repositories have ended. A run may also send
  `passed` while a blocking finding is open on another repository of the work item; the
  stage's end still checks them all.
- A work item's header and its row in the Work items list say "Resolve conflicts · Running"
  while that run works. Before, they said "Queued" until the run ended.
- A stage's tab says "Build is running again, with your answers." only for a run that
  answers started, and for its retries. Before, each later run of the stage had that heading.
- When a member's approval or accept ends a process that starts another one, the other
  process gets its run at once. Before, it waited until some other run of the work item
  ended.
- On a stage's tab, the link in an output's frame opens the version that the frame shows.
  Before, it opened a newer version when a later stage had made one. On Verify's tab,
  when a pull request changes while the gate waits, the frame has the number of that new
  version, which Approve takes. With several pull requests, it is the last one changed.
- The pull request of a cancelled run that was never sent no longer reads "not delivered
  yet" on Verify's tab. It keeps "cancelled, not counted".
- A step set to `access: read` in `process.yaml` no longer pushes when it shares a run with
  steps that push. This needs a qory version that supports `session_access`: an older one
  stops the run at that step.
- The first run of a process that an event, feedback, or a member starts has the `access` of
  the process's first step. Before, it had the access that the harness gives the workflow.
- `access` on a whole process in `process.yaml` holds for each of its workflows. Before, it
  had no effect.
<!-- /feature -->
- A run's page marks a call or a turn as failed only where the run ended on it. One that the
  run went on from looks as a finished one and opens to its error. Before, a healthy run
  showed such calls in red.
- A run's diagnostics give `instance_admin` as the `fixer` of a build that failed on Qory's
  side (`build_platform_failed` or `environment_image_missing`). Before, they gave
  `workspace_admin`.
- A run's page shows a step that starts or removes a container by the step's name, such as
  "Start the setup container". Before, it said "Start the wall".
- The organisation overview, New workspace and the page of a workspace type open on a new
  installation before the Qory harness is first read. Before, they crashed.
- In a software workspace, four messages about a stage that did not start say "repository"
  where they said "target".
- Answers and a review comment's reply sent right after a long text is typed are saved.
  Before, sending them could end in "Reconnecting." and save nothing.
- **Save** on Workflows and on a workspace type's page works at the first click after
  typing. Before, that click did nothing.
- **Save** with a number out of its range shows the error and saves nothing. Before, it
  saved the other changes with the old number.
- Enter in a stage's name no longer reloads Workflows and loses the unsaved changes.
- A browser tab that fell back to long polling connects by WebSocket again on the next
  page load. Before, one page that took over 2.5 s to connect kept the tab on long polling
  until it was closed. Where a proxy blocks WebSockets with no answer, each full page load
  takes up to 2.5 s longer to connect.
- The server logs one warning when a page is so far behind its events that the browser
  drops it.
- The workflow preview task, `apiary.demo.workflow`, fills a new database again: its
  process versions keep Shape's outputs, which a later stage's condition reads.
- A version a run wrote no longer counts when the run could not push its work: the
  target's branch changed, the target refused the push, or the push was not recorded.
  The run page and the work item's page mark it "not pushed, not counted".
- On a completed run's page, a session that stopped for its model key before the run went
  on in another session reads Stopped, with "usage limit" or "key not valid" beside it.
- The day tooltip of the workspace overview's Activity chart shows whole, with its date.
- A hook's reason with several lines shows its line breaks on the run page.
- A run page shows the checks after a session as their own step, Run the checks, under
  Save the outputs. Failed checks no longer show as a failed preparation.
- A run that went on after a failed check, and ended badly later, no longer shows that
  check as the cause on its page.

<!-- feature: workflow_model -->
- A workflow that ends `passed` before the one that repairs a blocking finding no longer
  gets the refusal `open_blocking_findings`: the verdict is stored and the stage goes on.
  `passed` is refused while the stage owns an open blocking finding and no later entry of
  its sequence would run.
- A work item with no target gets one when a stage after Explore starts: the targets of its
  proposal, else its ticket's. Before, the stage's run ended at once, and running it again
  did not help. A run that ends for its input now has a line in the server's log with the
  input and the rule it breaks.
- **Send** at Explore sends the comments on every output type
  Explore's stage lists, such as the acceptance criteria, not only those on the proposal.
- A run with access `write` merges no red base, whatever started it: a person's note, a
  member's start or a process's `then` too, not only an event. While a `change.base_failed`
  event of its change request's collection is open, its documents and the answer that
  starts each session have `base_held` true.
- The run of a process whose first stage has no workflow, such as Update from base, is a
  run of that process, not of the process that starts on `change.conflicted`: its
  documents name it, with the workflow of that process. Its answer after a clean base
  merge and push handles the event that started it; on a conflict in any folder or a
  failed push the event stays open.
- A run that an adapter's event started, such as Fix failed checks, no longer starts a
  machine for nothing: if the event clears or its change request ends while the run waits,
  the run ends, unless another open event or start of its process is left for it.
<!-- /feature -->

- On the run page, a session's After is in its Save the outputs, and any other step
  that ran after a session's start is in that session. They were in
  the next session, or in a Start session that never started.

<!-- feature: factory -->
- A stage's tab no longer shows a version written by a run a member cancelled as the
  newest version of an output, in the summary of the stage's runs or, on a stage with a
  verification, in its output frames, and a review comment written after it is on the
  proposal before it. Such a version counts for no stage, as the Thread and the Artifacts
  lists showed.
- On the page **Reply**, "Asked as question 4" opens that question on the Questions tab,
  in a new browser tab, so a reply you are writing stays. Before, the link did nothing.
- On a stage's tab, "Follows question 2" opens an answered question 2 on the Questions
  tab, and a decision 2 in the same frame. Before, the first was plain text and the link to
  the second did nothing.
- On the gate card, the run's number in "You can approve or send comments when Run 12
  ends." links to that run. Before, it was plain text.
- On the page **Reply** to a comment on a criterion, "AC-4" opens that criterion on the tab
  that shows the acceptance criteria, in a new browser tab. Before, it was plain text.
- An agent can read all of a work item's questions and review comments after a member's
  answer or comment: Qory Apiary stores both files with line breaks. Before, each file was
  one line, and an agent saw only the start of a long one.
- An agent can again save a work item's questions when an answered or decided question
  was saved before questions had to say what they are about.
  The agent may now add what it is about.
- Where a stage with a verification ran no workflow, its tab lists each input that an
  earlier stage wrote, such as the pull request, not "No artifacts yet.".
- What an agent wrote shows formatted wherever a work item or a run shows it, such as its
  replies to comments, questions, options, criteria and findings: bold, code, and where
  there is room lists and links. Before, it showed the Markdown marks.
<!-- /feature -->

- The runs list's Work item column no longer shrinks to an empty cell beside a long
  target or workflow, with its header over the next one.

<!-- feature: factory, secrets -->
- A run whose model provider refuses its sign-in stops, and the run that continues it
  starts only after the sign-in is renewed. Until then it starts on another free key, or
  reads "Starts when <key> is valid." Before, it started at once with the
  refused sign-in and stopped again.
- A run whose every model key the provider refused reads "Stopped · key not valid", on
  its page, in the lists of runs, on the work item's Explore tab and in the stage's list
  of runs, and counts as stopped, not as ended badly. No run continues it. Before, it
  read Failed with "model key unauthorized". The work item's escalation reads "Not
  valid: <names>.", with each key's label, or
  its provider's name for a key without one, or "Access was refused." with no name to
  show. Before, it read "The run stopped: it ended without a result."
- A queued run that waits for a sign-in whose provider rejected its token reads "Starts
  when <key> is valid." Before, it read "Starts after <key> has a new value."
<!-- /feature -->

<!-- feature: workflow_model -->
- After a return, a later return or **Move back** to the same stage keeps the earlier
  return's `verdict` and `verification` in the next run's `inputs`
  (`"from": "return"`), until the work item leaves the stage. The newest return is
  first, and of the runs of one stage only the run that returned last is listed. Before,
  the newest return replaced every earlier one: after a return from a later stage, a
  `go_back` in the stage's loop removed that stage's findings from the inputs.
<!-- /feature -->

<!-- feature: workflow_model -->
- After a member answers an escalation of a stage, a return key there has its full
  `limit` again: only the returns after the answer count. Before, after **Move back** from
  a return limit, the next run that asked for changes escalated again at once.
- **Run another round** on an escalation in a loop starts the loop again at round 1,
  with its full rounds, also after a run that stopped on a fault in Qory. Before, the
  loop ran one more round and escalated again.
- Answers that resolve an escalation in a loop start the loop at round 1 too, and after
  **Accept as it is** in a loop, a failed output check starts that loop again at round 1.
  Before, both counted on from the rounds the loop had run.
- In a loop, a run of Explore whose take in has a proposal, or that pushes `passed`,
  leaves the loop, as `passed` from any other workflow does. Before, Explore in a loop
  ran every round and then escalated at the round limit.
- When a stage waits for you after an escalation, its accept button shows the name of the
  workflow the accept starts, also when the work item's last run used a trial version. An
  accept changes nothing and shows the card again where the stage or the process version
  changed since the card was drawn.
- In a stage with `shared_run: true`, **Run another round** or answers after a stop at a
  review never start the review alone: they start the workflow before it. Before, the
  review started alone and stopped every time. An accept that would start such a review
  is not offered.
<!-- /feature -->
- The run diagnostics of a paused run match the diagnostics contract, copied at
  integrations bbb853a0, which accepts the state `paused`.
- A run that continues a stopped run is created when it is queued: its `created_at` is the
  time it was queued, not the stopped run's, so its page no longer shows the stopped run's
  wait before it started. It keeps the stopped run's place in the queue.
<!-- feature: factory -->
- A work item's questions are numbered in the order they were asked, the same in every
  frame, and each frame lists them in that order. Before, with no open question,
  decisions were numbered before answered questions, so a question showed another
  number than an option that named it.
- A work item whose change request was sent can be taken in again into another workspace
  of the organisation. Before, the take in again failed with a server error. A reply or
  failure report from the adapter is now stored on the version wherever the work item is,
  also after the target is removed from the workspace; before, it was dropped.
- A work item has one active run at a time. A node pool's claim took the oldest waiting run
  of the workspace without looking at its work item, so moving a work item, acting on an
  escalation or taking a work item in again could start a second run beside a running
  one, and both runs worked on the work item at once (in a software factory, both pushed
  to the same branch). Now a run whose work item already has a run claimed or running
  stays queued, and a claim takes it once that run ends. Nothing is refused or lost, and
  the queue's other runs go ahead. The waiting run's page shows "Waiting for run #14 of this
  work item to end.", with the number of the run it waits for.
- A run that builds its target's environment image gets one registry address for each
  image. The claim computes the addresses once and sends them in the run's documents;
  the run's registry tokens, its path rules and the check of its report read them from
  there. Before, the token route and the path rules computed the environment image's
  registry address again, with the model provider hosts the claim left out, so a build
  with a model key pushed to a registry address its token did not grant, and the build
  failed.
- A run's registry client fetches a new registry token 10 seconds before the registry
  treats the token as expired: the token route answers `expires_in` 110 for a token that
  grants push, whose `exp` stays 120 seconds after its issue, and 890 for any other,
  whose `exp` stays 900 seconds after. Before, a push or pull that sent a token in its
  last second was refused with `401`.
<!-- /feature -->
<!-- feature: observability -->
- On a run's Terminal tab, the page stays in place when the Transcript is longer than the
  window: only the Transcript scrolls. Before, the window scrolled the page up and showed an
  empty area below.
<!-- /feature -->
- On the run page, the input of an agent's SendMessage call no longer shows `content`, a
  50-character copy of `message` that ends in “…”. Claude Code adds that copy to the
  call's input; the whole text is in `message`, as before.
<!-- feature: workflow_model -->
- The dialog of Approve and Confirm, and of Accept as it is where the stage passes on,
  names the workflow that the next stage starts. Before, a note given at the stage, such
  as a comment, counted in the dialog as new feedback for the next stage,
  so the dialog named the workflow of an entry with `feedback: new`, such as
  triage-review. The run that started was the right one: the approval closes the stage's
  notes.
- The dialog before an act names the run the act starts in these cases too:
  - Approve and Confirm read the track the act records: the one the member picked, else
    the proposed one, else the current one, else the gate's first. Before, the dialog
    read the work item's earlier track: with Standard picked over a proposed Fast track,
    it named Build, while the act started Shape.
  - A move back reads the track the work item is on after the move, which withdraws the
    track that a later gate recorded. Before, after Shape's gate recorded Fast track,
    Move back to Shape named Fast track's run, while Shape ran on Standard.
  - Confirm opens its dialog where a newer version of the process requires an output
    that Explore did not make: Confirm, unlike Approve, does not check outputs. Before,
    Confirm started the run at once, with no dialog.
  - A move into a stage that was passed over, such as Move back to Shape on Fast track,
    names that stage's run. Before, the dialog named the run of the stage after it.
  - A move with a note into a stage with the gate none that has nothing to run reads the
    note as closed for the next stage, as the act does. Before, the dialog named the
    next stage's entry with `feedback: new`, such as triage-review. The note of the
    escalation's Move back stays open until the escalation's stage is approved.
- A stage no longer moves on from a run that stopped after its verdict: a verdict other
  than `escalate` counts only from a run that did not end failed, lost or cancelled and
  that no member cancelled. The stage escalates with why the run stopped, or with “The
  run stopped before its verdict.” where it ended without a result.
- The Thread says “Attempt 2 (Run 19) stopped before its agent started, so Build has no
  result” for a run whose agent did not start (“Explore” at Explore).
- In a stage with `shared_run: true`, once a session failed or was cancelled, no session
  of its run counts as passed or as having handled the feedback, not even an earlier one
  that succeeded. The step on that session's report ends the run, so this holds from that
  step on, also before the run exits. The same holds for each session of a run that a
  member cancelled, or that exited failed, lost or cancelled. This changes what Run
  another round runs only for an entry with the condition `changed: true` or `feedback:
  new`: such an entry is no longer passed over for the pass or the handled feedback of
  such a session.
- A track that a run proposed in its verdict is not proposed when a member cancelled the
  run, even before the run ends, when the run stopped after that verdict, or when a
  session of the shared run that pushed it failed or was cancelled.
- `verdict` in `GET work-item` is the newest verdict that counts. Before, a later run
  could fix the points of a run that stopped, or read its `passed` as the stage's pass. A
  verdict from a run that a member cancelled, or that ended before it exited, such as a
  lost run, never counts; any other verdict but `escalate` does not count from a run that
  exited failed, lost or cancelled, or from a shared run once a session of it failed or
  was cancelled.
- On a stage's tab, the row of a session of a shared run that pushed a verdict other than
  `escalate` and then failed or was cancelled reads “failed” or “cancelled” in place of
  the verdict, as does the row of such a session of a run that a member cancelled,
  whatever its verdict. In a run that a member cancelled, the row of a session that
  succeeded reads “ended without a verdict”, and so it does, but for `escalate`, in a run
  that exited failed, lost or cancelled, or in which a session failed or was cancelled.
  The work item's runs no longer show the verdict of a run that a member cancelled, or of
  a run that pushed a verdict other than `escalate` and then exited failed, lost or
  cancelled: one with open questions shows its questions, as a run with no verdict does.
  A run that Qory Apiary marked lost because it got no report from it ended before it
  exited, unlike a run that exited lost: it shows no verdict, `escalate` neither, nor do
  the rows of its sessions. A run undone, closed, released or superseded still shows its
  `escalate` as “did not pass”.
- On Workspace settings › Workflows and Instance settings › Workspace types, the page stays
  in place when the panel beside the canvas is longer than the window: only the canvas and
  the panel scroll. Before, the window scrolled the page up and showed an empty area below.
- A run's version of a custom structured type that the harness defines with a JSON Schema
  is checked against the schema in the run's harness, as a delivered type's is. Before,
  every run was checked against the workspace's type, which Update from harness does not
  change, so a run's version of the new shape was refused. On the Artifact types page
  such a type shows Set by the harness and has no Edit and no Delete. A type made on
  that page is checked against its row and can be edited, as before. Under the table,
  one line covers every type the harness sets, with a link to Harness settings: "Set by
  the harness. To change it, change the harness, then use Update from harness." Before,
  the page showed a line for each such type.
- A version or a verdict that a session of a shared run sent, and that arrived after the
  run's next session started, has the workflow of the session that sent it.
- A failed output check that starts a loop again counts as that loop's next round, so two
  loops that start each other again stop at the round limit. Run another round starts the
  loop at round 1.
<!-- /feature -->
<!-- feature: factory, workflow_model -->
- On a work item's page, each Note field and each list of Move back and an
  escalation has the border and fill of the other fields, where it had none.
- An exported `process.yaml` lists the standard artifact types every workspace has
  (`proposal`, `questions`, `review-comments` and `verdict`), so qory accepts a file whose
  stages output them.
<!-- /feature -->
<!-- feature: factory -->
- On a work item's page, the status words and the links to a running run are blue, and
  amber with the dot once the run is quiet. The dot under the title pulses for a running
  run of any stage, not only of Explore, and is amber once that run is quiet. On the Work
  items list, a running row's dot pulses while the run is alive and is amber and still
  once it is quiet.
<!-- /feature -->
<!-- feature: workflow_model -->
- `GET work-item` of the run API has `stage.slug`: the stage's name as `POST findings`
  takes it, null for a work item in no stage. A name that a run made from `stage.name`
  was refused by `POST findings` when two stages' names gave the same name, or when a
  name had letters outside a to z.
- A stage with two workflows that each return the work item to an earlier stage counts the
  return limit of each workflow apart. Before, a return of one counted against the limit of
  the other, so the stage escalated too early. A capture-demos session whose verdict asks
  for changes reads "did not pass" in the run's rows, in place of what it recorded. A
  process version that moves such a workflow to another place in the sequence keeps its
  count, and another workflow put at its old place counts from 0.
- After a run returns the work item to an earlier stage, the runs of that stage get only
  the verdict and the verification that the returning run made, before or after a pause.
  Before, they got the newest verification of the returning stage, so a run that returned
  with no verification used an earlier round's verification, and Build raised rows it had
  already fixed.
- A track that skips a stage the work item already went through in its take in is no
  longer offered. After a move back, a gate refuses it with the line "Choose another
  track. Fast track skips Shape, which this work item already went through." The track
  picker leaves such a track out and says why, and an approval with no track chosen does
  not take it from the run's verdict. An escalation offers no switch to it. A work item
  taken in again chooses its track afresh.
- At a loop's round limit, each open finding keeps its fix after its text. Before, the
  round limit's point showed the text alone.
- At a gate, a demo script that a run changed after a person's answer, comment or request
  shows its title and steps under its line, as a changed acceptance criterion shows its
  texts. Before, the line showed only the mark, so the person approved a scenario they
  could not see.
<!-- /feature -->
<!-- feature: factory -->
- A listing of a connection, an assign, an unlink, a disconnect, a Backlog switch, a
  choice and an adapter's start now lock the collections they write `FOR NO KEY UPDATE`,
  which a claim's foreign key check on a collection does not wait for. Before, Postgres
  could abort a claim that freed a lapsed prebuild run while one of them wrote the same
  collections (`deadlock_detected`).
- A claim and the sweep of lapsed leases lock the run counters of the runs they put back
  in the queue last, by workspace, so they lock them in the same order. Before, a claim
  of the instance's node pool that queued a prebuild run and the sweep could lock the
  counters of two workspaces in opposite orders when they ran at the same time, and
  Postgres aborted one of them (`deadlock_detected`).
<!-- /feature -->

<!-- feature: factory, secrets -->
- A Codex run that Forager ends `paused` with `model_key_switch`, as its key is out while
  another key of the run is usable, is Paused, where it read as failed. The run that
  continues it resumes the session that paused, once 60 seconds have passed after the
  exit, so that the run's model keys report is recorded first, or at once when that
  report marked a key in `unauthorized`: the continuation then starts on the next key. A
  paused run waits for the
  keys of the provider of the session that paused, and its Paused line shows that
  provider.
<!-- /feature -->

<!-- feature: factory -->
- When an Explore run ends at its time limit, the work item page reads that the time
  limit was reached, where it read that the run was cancelled. The header and the step
  read “Explore's run reached its time limit”, the step has the badge **Time limit**,
  the Explore tab reads “The run reached its time limit.”, and the Thread reads “Attempt
  1 reached its time limit, so Explore has no result”. A run's line reads “Time limit
  reached”, in place of “Cancelled”, and at the run limit the step reads “Attempt 3
  reached its time limit, so Explore has no result. That was attempt 3 of 3, the last
  attempt of this take in.” **Run Explore again** is offered as after a run with no
  result, and “Cancelled” stays for a run that a member cancelled.
<!-- /feature -->
- A question that was reopened after a decision and then answered is no longer refused
  as too large.
- A run's notes on missing session events sit inside or after the run's steps, never
  above them. Each Claude Code session's **Run the agent** has the note about the wall
  or the hooks, and each session on another runtime the note about its runtime. A run
  whose sessions ran no agent has the runtime note after the list.
  Before, such a run showed no runtime note, and a run of Claude Code and another
  runtime lost the note about the wall.
- The page of a prebuild run from before prebuild runs were removed (Removed, above)
  shows **Save the outputs** failed, with a cause line, when the image was not saved:
  its report failed the check that stores it, or the run failed after the build and
  sent no image. “How it ended” shows the first sentence of that
  line. A prebuild lost or cancelled after its build shows **Save the outputs** failed
  too, and “How it ended” shows that sentence only when the run has no other line on how
  it ended. The cause line shows the addresses that differ and what to do. Before, the
  step read “Outputs saved” for an image that was not saved, or had no row, and Build
  the image was green. A long image reference wraps inside the step's column instead of
  covering **Details**.
- Where the run's Terminal is hidden from a reader, the run's events, header and
  Details show no text of the session: no prompt, text, command, argument, tool input or
  output, subagent message, notification message, or error. Each row keeps its kind,
  tool, agent, status, times and counts. Before, the run page showed these texts beside
  the hidden Terminal.
- A run's page shows “No heartbeat for 47 s”, counted from when the workspace first
  heard of the run, for a running run with no heartbeat after one heartbeat interval.
  Before, the page ended in an Internal Server Error for a run with no event either, and
  the count restarted at each event for a run with events.
- A page of a workspace that is open when its test run passes, such as the run's page,
  drops the sidebar's group Set up within a second. Before, the group stayed, with the
  Test run step not done, until the page was opened again.
- The built-in harness uses qory's hello example at a commit that allows extending it.
  With the earlier commit, composing the built-in harness failed, so every test run
  failed.
- Choosing in All agents on a run page, or opening its address with `?lane=`, keeps the
  browser tab working. Before, the tab stopped responding.
- A password change after a sign-in that is no longer recent leads to the log-in page with
  “You must re-authenticate to access this page.”, and changes nothing. Before, it failed
  with a 500 error.
<!-- feature: factory -->
- A person who may not connect an integration gets not found (404) at
  `/<organisation>/settings/integrations/<adapter>/install`. Before, they got 403.
- On a target's page with no registry, an instance admin reads “Set `QORY_REGISTRY` on the
  server to build this target's environment image. Until then, runs start in the pool's
  default image.” Before, the line read “Ask an instance admin to set up a registry to
  build this target's environment image. Until then, runs start in the pool's default
  image.”
<!-- /feature -->
<!-- feature: factory -->
- A read-only run that qory closes shows a line on its run page, such as “read-only run
  with no wall”, in place of its code. Its work item shows the fix, then the cause. On an
  installed pool, “Contact support.” replaces a fix in the machine's forager.yaml.
<!-- /feature -->
<!-- feature: factory -->
- A run that writes (access `write` or `write-no-push`) and that qory closes because it
  has no wall shows “write run with no wall” on its run page, in place of
  `write_needs_wall`. Its work item shows the fix, then the cause. On an installed pool,
  “Contact support.” replaces a fix in the machine's forager.yaml.
<!-- /feature -->
<!-- feature: factory -->
- A run that reaches its time limit shows “Attempt 3 reached its time limit, so Build has
  no result.” on its work item, after “The run stopped:”. Before, it read “The run ended
  without a result.”
<!-- /feature -->
<!-- feature: factory -->
- A run that qory closes with `next_session_failed`, `outputs_invalid` or `run_api_failed`
  shows its cause on its work item, such as “The run stopped: it lost contact with Qory
  Apiary.” Before, it read “The run stopped: it ended without a result.”
<!-- /feature -->
<!-- feature: workflow_model -->
- Explore starts on a work item of a software workspace made before the upgrade that
  added `workspaces.qory_stack`. This covers a work item taken in after this upgrade, and
  one shown as waiting for a workflow when you click **Check again**. Before, runs of such
  a workspace used the Qory harness at the stack `core`, which lists no workflow, so the
  work item stayed waiting for `explore-a-ticket`.
- A workspace made from a template runs Explore with no workflow saved on the Harness
  page. The Workflows page checks each workflow against the stack the workspace's runs use.
- Texts about a workflow the Qory harness does not list, and the quickstart guide, point
  to **Workspace settings › Workflows** and its **Details** tab. Before, they pointed to the
  Workflow page, which the settings menu does not list with this feature on.
- The stage's Runs list shows a run that an undo ended as undone, not as ended without a
  verdict.
- A run of Explore that pushes the verdict `escalate` escalates its stage with the
  verdict's points, as a run of any other workflow does, and the work item page shows no
  **Approve**. Before, such a run read as a run with no verdict, and the work item page
  showed **Approve** on the newest proposal, also one an earlier run wrote.
- Make `qory run verdict passed` the last step of each workflow entry outside a loop. A run
  of such an entry that ends with no verdict and no open question stops the stage with "The
  run stopped before its verdict.", **Run another round** and, where an output has a
  version or no output is required, **Accept as it is**. Before, the stage went on to the
  next entry, and after the last entry to its checks and its gate. **Accept as it is** goes
  on to the next entry. After the last entry the stage reaches its gate. At a gate `none`,
  it enters the next stage, or closes the work item at the last stage. `changes-requested`
  goes on. A test work item's run needs no verdict. Nor does a run of Explore whose take in
  has a proposal, or that left open questions.
- While the stage card at Explore shows **Waits for a person**, whatever the cause, the page
  shows no **Confirm**, and a confirmation from a page opened earlier writes nothing.
  **Confirm** shows again once the stage reaches its gate.
- In a stage with `shared_run: true`, each session that ended `passed` counts as a run of
  its entry for `{input: <type>, changed: true}`. Before, only the run's first session
  counted, so an entry of a later session, such as write-acceptance-checks, ran again
  although its input had not changed.
<!-- /feature -->
<!-- feature: factory -->
- **Take in again** on a Backlog row brings the work item back and opens its page, or
  shows why it cannot. Before, the button did nothing.
- Explore's tab of a work item that you undid, or closed before a run was queued, shows how
  the work item ended. Before, it showed that the run ended with an error.
- A Backlog row whose work item is in another workspace shows **Taken in** with no
  number, and **Take in again** has the title “Brings back the work item from another
  workspace”. Before, both showed “#” with no number.
<!-- /feature -->
- A run's request to the run API that got “Retry in 1 second” (`429`) counts as an attempt,
  not as denied: on Network access, on the Overview and in the Runs list. The row
  Qory Apiary on Network access has a reason only while a path's last attempt was denied.
  Before, these requests counted as denied, and the row had no reason. Runs from before
  this release keep their counts.
- The keyboard shortcuts popover on a run's Steps tab shows each description beside
  its key, inside the popover. Before, each description was outside the popover's right
  edge, one word per line, over the list.
- The Policy page's Keys panel shows its keys and their descriptions as a plain list, as
  wide as the panel. Before, the list had a second box inside the panel, with the border,
  background, shadow and width of the Timeline's keyboard shortcuts popover.
<!-- feature: factory -->
- What enforce would deny leaves out a run's requests to the run API, which the gateway
  handles the same way in observe and enforce. Three places leave them out: the list when
  you pick enforce on a Policy page, the Policy page's count of attempts with no rule, and
  **Enforce would deny N destinations** on the Overview. Before, each of the three
  counted the run API's requests (the host `run-api.qory.invalid`) as a destination
  enforce would deny.
<!-- /feature -->
<!-- feature: factory -->
- With `compose.yaml`, a run gets its GitHub token. Before, the GitHub adapter reported no
  address for Qory Apiary's calls, so each request for a token failed.
<!-- /feature -->

### Security

<!-- feature: secrets -->
- The first log-in link of an account whose address was not confirmed logs out the
  account's computers, as it removes its password and ends its sessions.
<!-- /feature -->
<!-- feature: workflow_model -->
- A person ticks the acceptance criteria that a comment, or the note of Move back or an
  escalation, lets a run change, and the run API sends their ids in `criteria` on those
  notes, until a run of the stage ends with a result and within the take in, so that a
  harness lets the next run change only those criteria and the ones the note asks to
  change. Up to this change, such a note let the run change every criterion. The boxes show only at a stage after the last stage
  whose outputs list `acceptance-criteria`, such as Build in the software factory. At an
  earlier stage, such as Explore or Shape, the note shows none. Move back while a stage
  waits for inputs shows them for the stage picked in its list, and a
  note to a stage where they are hidden keeps no ticks. Where the act's run starts in an
  earlier stage whose criteria are not locked, such as Shape, that run can change any
  criterion; the limit holds from the first stage after it where they are locked, and the
  hint under the boxes names that stage: “From Build on, runs change only the criteria you
  tick or ask to change in your note.” On an escalation the hint follows the stage that
  Move back stands for.
<!-- /feature -->
<!-- feature: factory, secrets -->
- A gateway made in a workspace receives a run's work credential, or a model key of
  either chain, only for runs of that workspace. Up to this change, a gateway made in one
  workspace of an organisation was accepted for the runs of any workspace of it.
<!-- /feature -->
- Each field for a model provider's key has `autocomplete="new-password"`: **Key** on
  **Add key** and **New model provider**, **New value** on **Edit key**, and the key on
  the set-up's **Model** step. A browser then does not fill it with a saved sign-in
  password, which a save would have stored as the key.
<!-- feature: workflow_model -->
- Where a stage lists approvers, only an approver settles the stage's escalation, or runs
  a stage after Explore again from its gate, with **Send**. The escalation
  records the approver who settled it, with a `gate.approve` entry in Activity. Anyone
  else sees “Ask an approver of <stage> to act on it.” and no run starts. Before, any
  member who could answer did both by sending answers, and the escalation recorded no
  one. While a stage's escalation is open, only an approver answers its questions; at
  any other time, every member answers them.
- A comment on Explore's proposal starts no round of a later stage that waits for
  its inputs or its workflow.
- A run cannot withdraw an artifact name when an approval at a gate covers any version of
  it, a member's approval or the automatic approval of a gate `none`. Before, only a
  member's approval of the newest version stopped the withdrawal.
- A gate `none` approves and delivers only versions that a workflow of the stage pushed:
  of each name, the newest such version. Before, it took the newest version whoever
  pushed it, so a session of another stage's workflow could replace an approved build
  plan. Another workflow of the same stage can still push one: in the software factory,
  the harness's push check of `build-plan` refuses a build plan from any workflow but
  plan-the-build before the push reaches Qory Apiary.
<!-- /feature -->
- By default the release starts no Erlang distribution: before, every instance listened for
  other nodes with a cookie that every copy of the image holds, so anything that could reach
  the container's network could connect as a node and run code. With `DNS_CLUSTER_QUERY`,
  `RELEASE_COOKIE` must be set, the same secret on every node, or Qory Apiary stops at
  start. Without `RELEASE_COOKIE`, each start makes a new random cookie, so the cookie in
  the image is never used.
- The image build stops unless `ca-certificates` is 20250419+deb13u1 or later. That version
  removes the emSign ECC Root CA - G3 and Comodo AAA Services roots after eMudhra
  intermediate CA certificates were compromised (Debian DSA-6572-1).
- plug_crypto is updated to 2.2.1, which fixes CVE-2026-105963: a call to `Plug.Crypto` with
  an argument of the wrong type could write the secret key base to the logs.
- Bandit 1.14.1, Ecto 3.14.3, Phoenix.HTML 4.4.0, and JSV 0.26.2 close published
  advisories, among them a WebSocket message that made the server hold about 150 times the
  message size limit in memory.
- Phoenix 1.8.19, Phoenix LiveView 1.2.18, Plug 1.21.0, DBConnection 2.10.3, HPAX 1.1.1,
  Postgrex 0.23.1, Mint 1.12.2, MDEx 0.15.4, idna 8.0.0 and Swoosh 1.32.0 close published
  advisories.
- The log filter replaces an invitation link's token before it looks for `qak_` and an
  enrolment code's prefix. Before, a token that contained one of them could leave up to
  39 of its 43 characters in the log line.
- The log filter replaces a run key, `qrk_`, and its signature, and a diagnostics key's
  enrolment code, `qecd_`. The run page's header and its **Run** list
  show a pool's reason for releasing a machine through the same filter.
- A built environment image is accepted only at the place Qory Apiary sent the run that
  built it, so one organisation's build cannot make another organisation's runs start in
  its image.
<!-- feature: factory -->
- A run that builds its target's environment image has a second registry credential,
  `registry_build`, with `build_only: true`, the user name `<run public id>.build` and a
  separate secret, stored as its SHA-256 in `runs.registry_build_credential_sha256`.
  Only `registry_build` may push, and only until the run has a stored
  `dev.qory.run.built` or `dev.qory.session.started` event; the `registry` credential
  pulls only. The `registry_build` entry stays in the run's configuration for the whole
  run, as Forager refuses a reload whose credentials differ from the run's start. A
  registry token that grants push expires after 120 seconds, any other after 900 seconds;
  the answer's `expires_in` is 10 seconds less, so the client fetches a new token in time.
  The copy of Forager's contract moves to `02a63c0`, whose `build_only` credential may
  share the paths of each of its hosts with one other credential, and whose machine may
  name the image a run starts in when its policy selects none. A run API request
  that no session sent, which Forager's wall refuses with 403 and the rule
  `wall:run-api`, shows on the run's page as any denied request to the run API.
<!-- /feature -->
- **Log out** ends the whole session. While a person stays logged in, a newer token takes
  the place of the session's token, after 7 days and at each new log-in. Before, a log-out
  ended the newest token alone: an older one stayed valid for up to 14 days from when it
  was made, and the pages opened with it stayed open. Logging in as someone else in the
  same browser ends the session before it.

### Upgrading

- The two fonts have a new address, `/qory_ui/fonts/` instead of `/fonts/`. If a proxy in
  front of Qory Apiary passes only certain paths, add it.
- On an instance without the 19 migrations (Migrations, below), such as one on Qory
  Apiary 0.1.0, they run at the first boot after the upgrade, then every organisation
  is adopted, in one transaction that is safe to run again. Each organisation is an
  ordinary organisation, not an operator; the organisation the instance was set up with
  is the instance organisation, so its owners stay the instance admins. Each member is
  added to each workspace of their organisation, so nobody loses a workspace they
  reached. Each organisation's Activity has one entry of the adoption, by the instance.
  Sign-up stays closed until an instance admin opens it or `SIGNUP_ORGANISATIONS` or
  `SIGNUP_OPERATORS` opens it. After the upgrade, a member reaches a new workspace only
  when they are added to it.
- An install that ran the separately licensed image has the 19 migrations and its
  organisations adopted already: no migration of them runs, and the adoption changes
  nothing. Set `APIARY_IMAGE` in `.env` to `ghcr.io/qoryai/apiary`, its default.
- To go back to 0.1.0, restore the dump taken before the upgrade (the Upgrading guide,
  Rolling back).
- Start no new runs and wait until none is active. Then upgrade Qory Apiary, then every
  gateway, then every machine (the Upgrading guide, The order of an upgrade). A newer
  gateway or machine can send an end code of a run that an older Qory Apiary does not know.
  Machines and gateways keep their access keys.
- On a stop, Qory Apiary finishes the open requests for up to 20 seconds in total, then
  the running jobs for up to 15 seconds. Give the container or the service a stop grace
  period of at least 40 seconds. `compose.yaml` sets `stop_grace_period: 40s` for the
  `apiary` service (the Upgrading guide, How the old release stops).
- Qory Apiary needs Postgres 15 or later: the migration 20261206100000 makes unique
  indexes that count a missing value as one (`NULLS NOT DISTINCT`). An install on an
  earlier Postgres stops at that migration; upgrade Postgres first.
- An instance of 0.1.0 whose `QORY_FEATURES` names `secrets` stops at the migration
  20261016090200 while a workspace has an integration. Before the upgrade, write the
  integrations down, back up, and empty the tables `workspace_connections`,
  `connection_targets`, `integration_releases` and `service_definitions`. Add the
  integrations again after it.
- A `DATABASE_URL` with `channel_binding=require` and no `sslmode` no longer connects: add
  `sslmode=require`, or remove `channel_binding`. An empty or unknown `channel_binding`
  stops the start: remove it.
- Replace `compose.yaml` with the release's. With the old file, Qory Apiary does not start:
  it cannot read its keys.
<!-- feature: secrets -->
- A `pattern` in the `settings` of an integration's description is now read as ECMA-262
  reads it. One with a bare `]` outside a class, such as `^\[[A-Z]+]$`, with `(?x)` or
  `(?#…)`, or over 8192 bytes is refused: write `\]`, and write the pattern without the
  option or the comment. For `[[:alpha:]]` write `[A-Za-z]`, and for `[^]]+` write
  `[^\]]+`. `\d`, `\w` and `\b` match ASCII only, so write `\p{L}` or `\p{Nd}` for
  other letters and digits, and `.` no longer matches a carriage return, U+2028 or U+2029.
<!-- /feature -->
<!-- feature: workflow_model -->
- The same goes for a `pattern` in the JSON Schema of an artifact type, except the limit
  of 8192 bytes. Change a stored type with such a pattern: until then, a run's push of
  that type is refused.
<!-- /feature -->
<!-- feature: factory -->
- To turn on the GitHub adapter, set `QORY_GITHUB_PUBLIC_URL` in `.env` to
  `https://github.<host of PUBLIC_URL>`, with no slash at the end: Qory Apiary calls the
  adapter at no other name. Route that name to the adapter in the reverse proxy. If the
  proxy runs on this machine, set `PUBLIC_HOST` in `.env` to the host of `PUBLIC_URL`. The
  comments in `compose.yaml` list the other settings.
<!-- /feature -->

### Migrations

<!-- feature: factory -->
- `nodes` (20270101090300): the nullable columns `connection_secret_names` and `disconnect`,
  empty on every row, and `collections`, true on every row, with a check each. No row is
  rewritten: an adapter's next start stores them. The checks read the table once, which
  takes no writes meanwhile. A rollback drops them.
- `adapter_connection_secrets` (20270101090400): a new table, the keys that an adapter keeps
  for a connection, each encrypted. It starts empty. `adapter_connections` allows one more
  reason of an end, `uninstalled`. A rollback drops the table with the keys, and marks an
  uninstalled connection as reported gone by its adapter.
<!-- /feature -->
- `users_tokens` (20270101090000): a nullable column `session_id`, empty on every row, and a
  partial index on it, built in one pass over the table, which takes no writes meanwhile. No
  row changes. A rollback drops both.
- `connected_applications` and `application_signing_keys` (20270101090100), and
  `application_sign_ins` and `application_assertions` (20270101090200): new tables, of the
  connected applications, the keys that sign what they read, the sign-ins, and the
  assertions already used. They start empty. A rollback drops them.
- `runs` (20261231170000, 20261231170100 and 20261231170200): the nullable columns
  `member_id`, `member_since` and `member_program`, empty on every row, with the check
  `runs_member_check`. The first migration adds them without a scan, the second validates
  the check and the key with a scan that does not block writes, and the third builds an
  index concurrently. A rollback drops them.
<!-- feature: factory -->
- `work_items` (the same three migrations): the nullable columns `member_id` and
  `member_since`, empty on every row, with the check `work_items_member_check` and an
  index, added, validated and built in the same way. A rollback drops them.
- `run_pushed_commits` (20261231170300): a nullable column `commits`, empty on every row. No
  row changes. A rollback drops the column.
- `work_item_facts` (20261231170400): a nullable column `checks`, empty on every row. No row
  changes. A rollback drops the column.
<!-- /feature -->
- `access_keys` (20261231160300 and 20261231160400): the check on how a key arrived
  takes one more value, and the index on the names of keys is replaced. No row changes.
- `adapter_feed` (20261231160100 and 20261231160200): the stored entries of the kind
  `watch` are deleted, and `adapter_feed_kind_check` no longer takes the kind. The first
  migration adds the check without a scan, and the second validates it with a scan that
  does not block writes. Rolled back, the check takes the kind again, and the deleted
  entries stay gone.
<!-- feature: factory -->
- `feedback_drafts` (20261231160000): a new table, the comments a person wrote on a
  stage's outputs and has not sent. A rollback drops it with those comments.
<!-- /feature -->
- `nodes` (20261231150000): a nullable column `links`, the link templates of an adapter's
  description, with the check `nodes_links_check`. No row changes: an adapter's next start
  stores them. A rollback drops the column.
<!-- feature: factory -->
- `run_pushed_commits` (20261231130000), `write_places` (20261231130100) and both
  (20261231130200): the checks on `commit` and `pushed_head` allow any text of 1 to 256
  bytes. In a software workspace the run API still takes only a full commit id. No row
  changes, and the existing rows are checked without blocking writes. A rollback deletes
  the values that are not commit ids.
<!-- /feature -->
<!-- feature: factory -->
- `work_item_facts` (20261231120000): a nullable column `failed_checks`, the failed checks
  of an open event. It rewrites no row. A rollback drops the column.
- `work_items` (20261231110000): a new column `place_name`, the work item's branch after
  `qory/`, and the unique index `work_items_organisation_id_place_name_index`. The migration
  sets it to `public_id` on every row, so each work item there keeps its branch. A rollback
  drops the column.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `model_lists` (20261231100000): a new table of the models that models.dev lists, one row
  per model provider of the catalogue. It starts empty, and Qory Apiary uses the list of its
  release until the first daily read. After the migrations, a list older than the release's
  takes in the release's.
- `model_choices` and `model_choice_fallbacks` (20261231100100): the function
  `model_choice_tiers_valid`, the check on `tiers`, also accepts a tier that chooses a
  family. It changes no row and reads none. A rollback deletes each model choice and each
  fallback with a tier that chooses a family.
<!-- /feature -->
- `run_steps` (20261230110000 and 20261230110100): the check on `kind` also allows `host`.
  The first migration adds the check without a scan, and the second validates it with a
  scan that does not block writes. It changes no row. A rollback sets `kind` to NULL on
  each row of kind `host`.
- `seen_mockup_screens` (20261229100000): a new table of the mockup screens each person
  opened, per mockup version. Deleting the version, the person or the workspace deletes
  its rows. No row changes elsewhere.
<!-- feature: factory -->
- `artifact_versions` (20261229143000): a nullable column `delivery_failed_at`, when the
  adapter first reported the version's delivery failed since it was last delivered, and
  the partial index `artifact_versions_failed_delivery_index` on `delivery_adapter_id` and
  `delivery_collection_ref` where `delivery_failed_at` is set. It changes no row. The
  index is built in one pass over `artifact_versions`, which takes no writes meanwhile.
<!-- /feature -->
- `nodes` (20261228100000, 20261228100100): adds the nullable column `nodes.user_id`, a
  key to `users`, and the node kind `member`, with the public id prefix `mb_`: a person's
  node, which holds their member keys, with no organisation and no workspace. The check
  `nodes_user_check` holds `user_id` to member nodes, and the unique index
  `nodes_member_index` holds each person to one member node in use. No row changes. A
  rollback refuses while a member node is there.
- `secrets` (20261226100100): adds the column `secrets.locked`, false on every row, and
  the check `secrets_locked_is_not_a_targets`. No row changes. Rolling back drops both.
- `secrets` (20261226100000): adds the nullable column `secrets.target_id`, a key to
  `targets` of the secret's workspace, deleted with its target. The unique index
  `secrets_name_index` is made again over the rows without a target, and
  `secrets_target_name_index` keeps a name unique within a target. No row changes. A
  rollback refuses while a target has a secret.
- `dispatch_runs` (20261224160000): adds the nullable column
  `dispatch_runs.waits_for_variables`. No row changes. Rolling back drops it.
- `environments` (20261224150000): drops the column `environments.stale_at`, which only
  Rebuild set. An image a Rebuild marked stale serves runs again; a claim with
  `prebuild_image` builds each image again once anyway (20261224140000). Rolling back
  adds the column back, empty.
- `dispatch_runs` and `environments` (20261224140000): add the nullable columns
  `dispatch_runs.environment_prebuild_image` and `environments.prebuild_image`. No row
  changes. Each environment image is built again once, at the first claim that sends
  `prebuild_image`. Rolling back drops the two columns.
- `findings` (20261224130000): each finding with the severity `needs-approval` becomes
  `non-blocking`, and the check `findings_severity_check` takes only `blocking` and
  `non-blocking`. The new check scans the table as it is added, under a lock that blocks
  reads and writes. Rolling back puts back the check that takes `needs-approval`; the
  findings stay `non-blocking`.
- `run_steps` (20261224120600 and 20261224120700): the check on `kind` also allows `app`.
  The first migration adds the check without a scan, and the second validates it with a
  scan that does not block writes. It changes no row. A rollback sets `kind` to NULL on
  each row of kind `app`.
- `work_items` (20261224120300 and 20261224120500): the first migration adds a nullable
  column `target_adapter_id`, and the second drops it, so the table ends as before. It
  changes no row. Rolling back the second adds the column back empty.
- `dispatch_runs` and `targets` (20261224120400 to 20261224120430): a nullable column
  `dispatch_runs.target_id`, the target a run of the queue runs in, filled in batches of
  1,000 runs; a `targets` row is added where the run's workspace has none. The foreign
  key to `targets` is added `NOT VALID` and validated by the migration after the fill.
  The fill and the concurrent index run without the migration lock. Rolled back, the
  column goes; the added targets stay.
- `work_item_targets` (20261224120200): a new table, the targets a confirmation sets on a
  work item, in order, each with why. A take in again that moves the work item to another
  workspace keeps only the first, made there where that workspace has none. It changes no
  row. Rolling back drops the table.
- `run_credentials` (20261224120100): an entry lists 1 to 250 resources, in place of 1 to
  64. Every row passes the wider check. Rolling back puts back 1 to 64, and fails while a
  row lists more.
- `artifact_types` and `artifacts` (20261224120000): the checks of a type's name and of an
  artifact's type and name take only a name with a letter first. They are added NOT
  VALID: a row written before with a digit first stays, and every row inserted or
  updated is checked. Rolling back puts back the checks that took a digit first.
- `run_steps` (20261224110000 and 20261224110100): the check on `kind` also allows
  `after`. The first migration adds the check without a scan, and the second validates
  it with a scan that does not block writes. It changes no row. A rollback sets `kind` to
  NULL on each row of kind `after`.
- `run_harnesses` (20261224100000): a nullable column `workflow_tiers`, the tier of each
  workflow whose entry in the stack the run's walk read sets one. It changes no row: a
  walk made before this change has none, and its sessions run on `thinking`. Rolling back
  drops the column.
- `runs` (20261230100000): a nullable column `exit_fault_from`, which rewrites no row:
  `qory` or `workspace`, the side of the module that stopped the run, from the run's end.
  Rolled back, it goes.
- `runs` (20261224094000): a nullable column `exit_outputs`, which rewrites no row: the
  outputs that failed qory's check, from the run's end. Rolled back, it goes.
- `work_item_links` (20261224090500): the group of each grouped work item. A new table;
  rolled back, it goes.
- `gate_views` (20261223093700): when each person last saw the gate of a work item's
  process row asking. A new table; rolled back, it goes.
- `work_items` (20261220120000): the place columns go, as the place is in
  `work_item_processes`; rolled back, they come back, filled from those rows.
- `work_item_processes` (20261220090000): a work item's place in each process; the upgrade
  writes one row for each work item in a stage.
- `finding_bases` (20261216110000 and 20261216110100): `finding_bases` gets `name`; every
  stored base becomes the base of the working folder. The column has the default ".",
  which rewrites no row, and a check on its form, added `NOT VALID` and validated by the
  next migration. The unique index of a take in and a target becomes one of a take in, a
  target and a name. Rolled back, all is as before; the roll back fails while a base has
  a name other than ".".
<!-- feature: workflow_model -->
- `dispatch_runs`, `dispatches` and `run_credentials` (20261216090000 to
  20261216090200): a nullable column `dispatch_runs.named_change_request_id`, which
  rewrites no row, with a key to `change_requests`, and the checks of the end cause and
  of the outcome with `change_request_unwritable`. The key and the checks are added
  `NOT VALID` and validated by the next migration; the last one indexes the key
  concurrently, outside a transaction. A run may have more
  than one work and one push entry: the indexes `run_credentials_work_index` and
  `run_credentials_push_index` go. Rolled back, all is as before; the roll back fails
  while a run or a dispatch has the cause, or a run has two entries of one purpose.
<!-- /feature -->
<!-- feature: factory -->
- `dispatch_runs` (20261216100000): a column `held_by_base`, false for every run there
  is, whether a run passed over an adapter's event because the base of its work item's
  change request was red. Adding it rewrites no row. Rolled back, the column is dropped.
<!-- /feature -->
<!-- feature: workflow_model -->
- `shared_run_sessions` (20261209120000): nullable columns `draft_version`, `base` and
  `base_version`, what a run's next-session request says of its change request and its
  base, and `sequence` and `forager_session` may be 0, for the stored answer to the
  request before the first session. It changes no row. Rolled back, the stored answers
  and the rows of runs whose stage has no `shared_run: true` are deleted, and the
  columns are dropped.
- `artifact_versions` (20261209120500): a nullable column `draft_version`, the version
  of the change request that a verdict was given on. It changes no row. Rolled back, the
  column is dropped.
- `dispatch_runs` (20261211120100): a nullable column `harness_record`, what Qory Apiary
  reads of the harness commit a run uses, where the run's process version came from
  another commit. It changes no row.
- `work_items` (20261211120000): the column `process_version_id` is dropped, so each open
  work item is in its workspace's current process version. A nullable column
  `stage_workflow`, the workflow the work item is at in its stage, is filled from the
  version it had. Rolled back, every work item is in the current version.
- `workspaces` and `stacks` (20261212120000): nullable columns `declared_names`, the name
  of each workflow the harness lists, and `workflow_name`, the name of the workflow saved
  on the Harness page. They change no row; each is filled at the next read of the
  harness or save. Rolled back, the columns are dropped.
- `dispatch_runs`, `run_harnesses`, `shared_run_sessions`, `session_records`,
  `work_items`, `artifact_versions`, `stage_skips`, `runs`, `events`, `stacks`,
  `model_choices`, `time_limits`, `workspaces`, `process_versions`,
  `type_template_versions`, `audit_entries` and `work_item_events` (20261212130000):
  the 14 renamed workflows of the software stack get their new ids, for example
  `explore-a-ticket` becomes `analyze-request`, in columns, arrays, JSON keys (also of
  `workspaces.declared_names`) and the `workflow` values of
  process documents. It changes only those ids. Where a place has
  a stack, a model choice or a time limit for both the old and the new id, the row for
  the old id is deleted. Rolled back, the old ids are written back.
<!-- /feature -->
- `model_key_logins` (20261210150000): a nullable column `renewal_asked_at`, when a
  run's gateway first asked to renew the sign-in after its provider returned 401. Nil
  for every sign-in there is. Rolled back, the column is dropped.
<!-- feature: factory -->
- `work_items` (20261215090000 and 20261215090100): a nullable column
  `source_change_request_id`, which rewrites no row, with a key to `change_requests` and
  a unique index, and the check `work_items_test_check` with a case for a work item that
  has one. The check and the key are added `NOT VALID` and validated by the next
  migration. Rolled back, the column goes; the roll back fails while a work item has one.
- `work_items` (20261217090000 and 20261217090100): three nullable columns,
  `source_comment`, `source_comment_author` and `source_comment_at`, which rewrite no row,
  and the check `work_items_source_comment_check`: a work item has all three or none. The
  check is added `NOT VALID` and validated by the next migration. Rolled back, the columns
  go, with the comments in them.
- `work_items` and `stage_skips` (20261217090200 and 20261217090300): two nullable
  columns, `start_stage_id` and `start_reason`, which rewrite no row, the check
  `work_items_start_check` (a reason needs a stage), and the reason `started_later` in
  `stage_skips_condition_check`. The checks are added `NOT VALID` and validated by the
  next migration. Rolled back, the columns go, and so do the skips `started_later`.
- `source_collections` (20261217090400): a nullable column `default_ref`, which rewrites
  no row. Rolled back, the column is dropped.
- `work_item_facts` (20261218090000 and 20261218090100): two nullable columns,
  `acted_by_id`, with a key to `users`, and `acted_at`, which rewrite no row, a partial
  index on `acted_by_id`, and the check `work_item_facts_acted_check`: only a
  `change.review_commented` record has `acted_at`. The key and the check are added
  `NOT VALID` and validated by the next migration. Rolled back, the columns go, with the
  members' marks.
<!-- /feature -->
<!-- feature: workflow_model -->
- `artifact_versions` (20261215090200 and 20261215090300): the check
  `artifact_versions_writer_check` lets a version have the writer `apiary`. It is added
  `NOT VALID` and validated by the next migration. Rolled back, the check is as it was; the
  roll back fails while a version has that writer.
<!-- /feature -->
<!-- feature: factory -->
- `change_requests` (20261213090800): the nullable columns `base_ref`, `author_name`,
  `created_at`, `body` and `body_format`, which rewrite no row. Rolled back, they go.
<!-- /feature -->
<!-- feature: factory -->
- `change_request_listings` and `change_requests` (20261213090600 and 20261213090700): a
  new, empty table `change_request_listings`, and a nullable column
  `change_requests.write_path`, which rewrites no row. Rolled back, both go.
<!-- /feature -->
<!-- feature: factory -->
- `change_requests`, `change_request_links` and `work_item_facts` (20261213090100 to
  20261213090500): `change_requests.work_item_id` and `workspace_id` take NULL, for a
  change request that no run opened, with the nullable columns `title`, `change_kind`,
  `links`, `urls`, `texts` and `seen_at`, and four indexes; a new, empty table
  `change_request_links`; and on `work_item_facts` a nullable column `url`, a
  `workspace_id` that takes NULL, and one partial index. The keys of both tables to
  `workspaces` change from `MATCH FULL` to `MATCH SIMPLE`. No row is rewritten: each
  check and key is added `NOT VALID` and validated by the next migration. Rolled back,
  the table goes, and so does every change request that no run opened, with its records.
<!-- /feature -->
<!-- feature: factory -->
- `nodes` and `work_item_facts` (20261209090300 and 20261209090400): a column
  `nodes.event_kinds`, `[]` on every row, which rewrites no row, and a new, empty table
  `work_item_facts`, the records of adapters' work item events. Rolled back, the table
  and the column go, with every record.
<!-- /feature -->
<!-- feature: factory -->
- `change_requests` and `artifact_versions` (20261209090000, 20261209090100 and
  20261209090200): a new table, `change_requests`, with one row for each change request
  that a run opened, and a nullable column `artifact_versions.change_request_id`, the row
  a version was sent for. Each artifact gets one open row for each adapter and collection that
  its versions were sent to, with the newest url and the newest ref that the adapter's
  replies to those versions have, and the path of the newest one's entry in the adapter's
  feed. Every sent version points to the row of its adapter and collection; a version
  that was never sent points to none. Where two artifacts of one adapter and collection
  have the same ref, the one sent first keeps it, and the other row has no ref and no url. The fill
  writes each sent version once, and `artifact_versions` is locked until the migration
  ends: reads and writes of it wait. The key is validated in a migration of its own,
  which blocks no write. From then on, each version sent to an adapter belongs to a
  change request: a version follows the open change request of its artifact at the
  same adapter and collection, and a version sent after that change request was accepted
  or closed, or sent to another collection, opens another, with no `previous` in its
  entry. A reply's address sets the url and the ref of the change
  request, each where the address has one: a url with no ref keeps the ref. A reply whose
  ref another change request of the adapter and collection has leaves the change request
  with no ref and no url; the reply is stored all the same. An entry's `previous.address`
  is the newest address that the adapter reported for the change request, also when a
  newer reply had no address; before, such a reply left the next entry without one.
  Rolled back, the column goes and every row of `change_requests` is deleted, then the
  table goes.
<!-- /feature -->
<!-- feature: factory -->
- `run_credentials` (20261210090000): in each row, every item of `apply` and of
  `issued_apply` with `push_ref` gets `push_refs`, a list of that one ref, and loses
  `push_ref`. Only the push entries of write runs have such items. The check
  `run_credentials_push_ref_check` is replaced by `run_credentials_push_refs_check`:
  every apply item of a `push` entry has `push_refs`, an array of at least one string,
  none empty. The new check reads every row once, and `run_credentials` is locked until
  the migration ends. Stored composed documents (`composed_run_configurations.document`,
  kept by digest) are left as they are. Rolled back, each list of one ref becomes
  `push_ref` again; the rollback fails while an item has more than one ref.
<!-- /feature -->
- `runs` (20261209130000): a nullable column `qory_version`, the version of qory that
  opened the run. It changes no row, and holds `runs` locked only for the moment it
  takes to add the column.
<!-- feature: factory -->
- `artifact_versions` (20261208200000): a nullable column `delivery_seq`, the number of
  the newest `change_request` entry written for the version, and a column
  `delivery_handed_over`, `NOT NULL` with the default false, the `handed_over` that entry
  carries. A version sent before the migration has no number, and its entry is never
  written again.
<!-- /feature -->
- `machine_types` (20261120095000): in each machine type name with an invisible or
  control character, removes those characters, folds each run of white space to one
  space and trims the ends, so that the check of 20261120100000 holds. A name left blank
  becomes "Machine type". A changed name that matches another, ignoring case, gets its
  key in brackets, such as "Browser tests (browser-2)", and a number after the key if
  that name is taken too, such as "Browser tests (browser-2 2)". Names without such a
  character do not change. Rolling back changes nothing.
- `targets`, `adapter_grants` and `grant_rules` (20261121150000): deletes every target
  with its variables, policy rules, time limits and pins. In each connection with more
  than one live grant, ends all but the newest; each ended grant's live collections end
  and its rule in `grant_rules` is deleted. The migrations after it fail on these rows.
  After the upgrade, set the targets of each workspace again, with their settings.
  Rolling back changes nothing.
<!-- feature: factory -->
- `source_collections`, `source_items`, `work_items` and `run_pushed_commits`
  (20261121150000): the same migration sets the target of each collection, ticket and
  work item to none, and deletes every pushed commit. Deleting a target also deletes its
  model choices, stacks and run configurations: set them again with the targets. A run
  keeps the address of its target. On a database that already has 20261122090000, such
  as one built from a later commit, deleting a target also deletes its findings. Set the
  model settings again too: 20261118120000 and 20261118163000 delete the model choices
  with the tier `fast` and every model fallback.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `secret_package_sources` and `run_secrets` (20261130090000, 20261227100000):
  `secret_package_sources` has one row for each secret with hosts, with its hosts, its
  paths, none for every path, how the value is set, and `reads_only`, and goes with the
  secret. `run_secrets` has the stored secrets a run was claimed with, each with the
  fingerprint of the secret's value and no value, and goes with the run. Rolling back
  20261227100000 drops `run_secrets`, makes `run_package_sources` again, empty, removes
  `reads_only` and deletes the hosts of each secret that has no paths; rolling back
  20261130090000 then drops `secret_package_sources` and `run_package_sources`.
<!-- /feature -->
<!-- feature: workflow_model -->
- `run_harnesses` (20261127120000): a nullable column `non_judging_workflows`, the names
  of the workflows whose entry in the stack the run's walk read, a stack file or a harness
  section without `extends`, has `judges: false`.
  It changes no row: a walk made before this change has none, and its workflows judge.
  Rolling back drops the column.
- `findings` (20261128163800): the check `findings_severity_check` also takes the severity
  `needs-approval`. The new check scans the table as it is added, under a lock that blocks
  reads and writes. It changes no row. Rolling back turns each `needs-approval` finding
  into a `blocking` one, so its stage still waits for a person.
- `work_items` (20261128163700): a column `stage_loop_rounds`, jsonb, `NOT NULL` with the
  default `{}`, the round that each loop of the stage ended with in this pass of the
  stage's sequence. It changes no row: a work item placed before this change has `{}`, and
  a restart of its loop counts from `stage_round`, as before. Rolling back drops the
  column.
- `gate_decisions`, `escalations` (20261128120000): a column `criteria`, an array of
  text, `NOT NULL` with the default `{}`, which fills every existing row. Rolling back
  drops the columns.
- `run_pushed_commits` (20261117150000, 20261128093700): a new table, one row for each
  commit and place that a run reported it pushed, with the column `collection`
  (`NOT NULL`): the collection of the target of the run that reported the commit, as it
  was when the run reported it. The second migration adds `collection` to the table that
  the first one creates. Nothing exists to fill. Rolling back the second drops the
  column, and rolling back the first drops the table.
<!-- /feature -->
<!-- feature: factory -->
- `dispatches` (20261127140000): Adds `dispatches.machine_lifetime_minutes`.
<!-- /feature -->
<!-- feature: workflow_model -->
- `dispatch_runs` (20261128153100): a nullable column `returned_entry`, the place in the
  stage's sequence of the workflow whose run returned the work item to an earlier stage.
  It changes no row. Rolling back drops the column.
- `artifact_versions` (20261126120000): a nullable column `workflow`, the workflow of the
  run's session that pushed the version. It changes no row: a version stored before this
  change has none, and `GET artifacts` returns `workflow: null` for such a version that a
  run wrote. Rolling back drops the column.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `secrets` (20261120090000): a column `last_key_number`, `NOT NULL` with the default 0,
  the number of the last `key-<n>` value ID given to the secret's key. Adding the
  provider sets it to the highest `key-<n>` its keys start with. The migration changes no
  value. Rolling back drops the column.
- `model_key_copies` (20261119090000, 20261119090100, 20261119090400): the nullable columns
  `login_at` (the time of the sign-in or of its last refresh when the run's token was
  sealed), `login_sealed_at` (the database's UTC time at which the run's copy took that
  token) and `marked_at` (the UTC time at which a report of the run marked the key as
  rejected, cleared when a request seals another value for the run). They change no row, and
  a run registered before the change has none, so a report of its keys marks no sign-in.
  Rolling back drops the columns.
- `secret_values` (20261204090000): a nullable column `label`, the name a person gives a
  model provider's key. It changes no row: a key saved before this change has no name.
  Rolling back drops the column with the names.
- `secret_values` (20261119090200): a nullable column `hint`, the last 4 characters of a
  model provider's API key, written when the key has at least 12 characters. It changes no
  row, and a key saved before this change has none until its value is saved again. Rolling
  back drops the column.
- `model_key_logins` (20261119090300): a nullable column `email`, the email of the ChatGPT
  account, read from the sign-in's ID token when a person signs in. It changes no row, and a
  sign-in made before this change has none until the person signs in again. Rolling back
  drops the column.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `model_key_rejections` (20261118160200): a new table, one row for each model key whose
  provider returned 401 to a run's request, by the value's row id, with the time of the
  401, the value's `value_set_at` when the row was written, and the organisation. A row
  goes with its value. Nothing exists to fill. Rolling back drops the table.
- `model_key_logins` (20261118140000): a new table with a row for each model key whose
  provider's API has `oauth_refresh`, by the value's row id, with the account, the time the
  access token expires (empty for a token whose `exp` cannot be read), the sign-in's state,
  with a check that lists the 6 causes of a needed sign-in, the time of the first failure of
  a streak (`failing_since`), and the columns a refresh needs. It holds no token, and its
  rows go with the key's value. Nothing exists to fill. Rolling back drops the table.
- `dispatch_runs` and `dispatches` (20261118162000): the checks on `end_cause` and on
  `dispatch_runs.result_outcome` take the causes `model_choice_missing` and
  `too_many_providers`. Each new check scans its table as it is added, under a lock that
  blocks reads and writes. It changes no row.
- `dispatch_runs` and `dispatches` (20261118162400): the checks on `end_cause` and on
  `dispatch_runs.result_outcome` take the cause `session_key_missing`. Each new check
  scans its table as it is added, under a lock that blocks reads and writes. It changes
  no row.
- `run_model_keys` (20261118162100): a new table, one row for each model key a run's
  claim stored, at most 6 per run, with its foreign keys to `runs`,
  `organisation_connections` and `secrets`, and its indexes and checks. It changes no
  existing table.
- `runs` (20261118162200): the columns `provider_secret_id`, `provider_chain`,
  `provider_api` and `model_keys` and their checks are dropped; `provider_connection_id`
  stays. No run's keys are copied, so a run claimed before the upgrade and still running
  has no key rows: its run configuration no longer has its model keys, and its gateway's
  secrets request is refused `410` `run_configuration_superseded`. Rolled back, the
  columns come back, filled from the key rows of each run's default model provider
  credential's provider.
- `run_model_keys` (20261119161000): the column `start` is renamed `default_credential`,
  and its index `run_model_keys_start_index` is renamed
  `run_model_keys_default_credential_index`. It changes no row.
- `dispatch_runs` (20261118162300): a nullable column `report_wait_until`, the end of the
  report window of a run that continues a run paused with `model_key_switch`. It changes
  no row.
- `runs` (20261118151000): a nullable column `paused_session`, the number of the session
  where a run paused at its keys' limit. It changes no row.
- `model_choices` and `model_choice_fallbacks` (20261118163000): `model_choices` drops
  the column `value_id`, the key a choice chose, with its check; runs take the keys of
  the chosen provider. `model_choice_fallbacks` drops `model_id` and `effort`, with their
  checks, and gains `runtime` and `tiers`, both `NOT NULL`, with a check of each as
  `model_choices` has. The migration deletes every fallback first and moves no data. The
  migration is short. Rolling back adds the dropped columns back empty and drops
  `runtime` and `tiers`.
- `run_model_keys` (20261119100000, 20261119100100): the check on `api` takes `paths`,
  1 to 32 paths that each start with `/`. The check is added `NOT VALID` and validated by
  the second migration, so neither takes a lock that blocks writes while it scans the
  table. It changes no row: a key stored before has no paths. Rolling back removes `paths`
  from every key that has them.
<!-- /feature -->
- `session_records` and `session_key_windows` (20261118161000): two new tables, with their
  foreign keys to `organisations`, `workspaces`, `runs`, `dispatch_runs`, `work_items`,
  `targets` and each other, their indexes and their checks. The migration changes no
  existing table and no row. Each foreign key takes a short lock on the table it points to
  that blocks writes while the key is added, and the new tables are empty, so no table is
  scanned. Rolling back drops both tables with the records in them.
<!-- feature: workflow_model -->
- `shared_run_sessions` (20261118130000): a new table, one row for each session of a run of
  a stage with `shared_run: true`, with its foreign keys to `organisations`, `workspaces`
  and `dispatch_runs`, and its indexes and checks. It changes no existing table.
- `runs` (20261118130100): a nullable column `session_settings`, the settings of each
  workflow entry of a shared run's stage as the claim read them. It changes no row.
- `dispatch_runs` and `dispatches` (20261118130200): the checks on `end_cause` and on
  `dispatch_runs.result_outcome` take the cause `shared_access_differs`. Each new check
  scans its table as it is added, under a lock that blocks reads and writes. It changes no
  row.
<!-- /feature -->
- 19 migrations, versions 20260927100100 to 20261025170000 in
  `priv/repo/migrations`, which run although their versions are older than migrations
  an instance has run already. They only add 15 tables, with their foreign keys to
  `organisations`, `workspaces`, `memberships`, `invitations` and `users`, and change no
  existing table. Among them are `workspace_access`, `feature_grants`,
  `organisation_policies`, `organisation_variables` and `instance_sign_up`.
<!-- feature: factory -->
- `dispatch_runs` (20261118110000): the check on `end_detail` takes the cause
  `variables_invalid`, with a code such as `names_129` or `bytes_70000`, the count or the
  size of the variables a run did not start for. The new check scans the table as it is
  added, under a lock that blocks reads and writes. It changes no row. Rolling back sets
  `end_detail` to NULL on the runs ended `variables_invalid`, and their work items then
  read that one of the run's variables breaks its rule.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `model_choices` and `model_choice_fallbacks` (20261118120000): the function
  `model_choice_tiers_valid`, which the check `model_choices_tiers_check` calls, accepts
  the tier `balanced` in place of `fast`. The migration deletes each model choice whose
  tier map has `fast`, with its fallbacks, and moves no data. The delete scans
  `model_choices`; the function change locks no table. The migration is short. Rolling
  back restores the function with `fast` and deletes each model choice whose tier map
  has `balanced`, with its fallbacks.
<!-- /feature -->
<!-- feature: workflow_model -->
- `stage_skips` (20261118100000): a column `changed`, false by default, true for the record
  of a condition `{input: <type>, changed: true}`. It is not null with a constant default,
  so adding it rewrites no row. Rolling back drops the column and the rows keep their
  `input`.
- `stage_skips` (20261118130300, 20261118130400): the check `stage_skips_condition_check`
  takes the reason `feedback`, for the record of a condition `{feedback: new}`, which has
  no input, track or cause entry. The first migration adds the check NOT VALID, and the
  second validates it in a scan that does not block writes. It changes no row. Rolling
  back deletes the rows with the reason `feedback`.
<!-- /feature -->
- `instance_settings` (20261117170000): a nullable column `prebuilt_image_max_gb`, the
  largest prebuilt image in GB, with a check that a value is from 1 to 10000. The check
  scans the table, which has one row, as it is added, under a lock that blocks reads and
  writes. It changes no row.
<!-- feature: factory -->
- `run_credentials` (20261118090000): the check on its entries takes the purpose `push`,
  with access `write` and the name `push-<n>`; the check on `issued_apply` takes a `push`
  entry; a new check requires a `push_ref` on every apply item of a `push` entry
  (replaced in 20261210090000); a unique index allows one `push` entry per run.
<!-- /feature -->
<!-- feature: factory -->
- `dispatch_runs` and `dispatches` (20261117130000): the checks on `end_cause` and on
  `dispatch_runs.result_outcome` take the cause `write_without_work_item`. Each new check
  scans its table as it is added, under a lock that blocks reads and writes. It changes no
  row.
<!-- /feature -->
<!-- feature: factory -->
- `adapter_feed` (20261117120000 and 20261117120100): the check `adapter_feed_kind_check`
  takes a sixth kind, `watch`, with data up to 4,096 bytes. The first migration adds the
  new check without a scan, and the second validates it with a scan that does not block
  writes. It changes no row.
<!-- /feature -->
<!-- feature: workflow_model -->
- `gate_decisions` and `stage_skips` (20261116120050 and 20261116120100): a nullable
  column `gate_decisions.track`, the track an approval chose, with a check that only an
  approval has one; and, on `stage_skips`, `input` now nullable, a column `track`, a column
  `negated`, false by default, and a check that a row has exactly one of `input` and
  `track`. The columns are nullable or have a constant default, so adding them rewrites no
  row. The first migration adds the checks without a scan, and the second validates them
  with a scan that does not block writes. No stored row breaks them. Rolling back drops
  `gate_decisions.track`, with every track that approvals recorded, and deletes the
  `stage_skips` rows that a track condition wrote, which have no `input`, before it drops
  `track` and `negated` and restores `input` as not null.
- `stage_skips` (20261116120200 and 20261116120300): `workflow` and `stage_entry` now
  nullable, so a row can record a stage passed over whole, with a check that a row has a
  workflow and an entry or neither, and no loop entry without a workflow. Dropping a NOT
  NULL takes no scan; the first migration adds the check without a scan, and the second
  validates it with a scan that does not block writes. It changes no row. Rolling back
  deletes every row with no workflow, each record of a stage passed over whole, and
  restores the two columns as not null.
- `stage_skips` (20261116150000 and 20261116150100): nullable columns `reason` and
  `cause_entry`, so a row can record an entry that a passed first attempt passed over, with
  a check that a row has exactly one of `input`, `track` and `reason`, that `reason` is
  `first_attempt_passed`, and that `cause_entry` is set with it. The columns are nullable,
  so adding them rewrites no row. The first migration replaces the check without a scan, and
  the second validates it with a scan that does not block writes. No stored row breaks it.
  Rolling back deletes the rows with a `reason` and drops the two columns.
- `gate_decisions` (20261116130000): a nullable column `take_in`, the take in of the work
  item that a decision was made in. It has no default, so adding it rewrites no row, and a
  decision stored before has none. Rolling back drops the column, with the take in of every
  decision.
- `work_items` (20261116140000): a nullable column `stage_entered_at`, when the stage
  runner last entered the work item into its stage. It has no default, so adding it
  rewrites no row. Rolling back drops the column, with that time of every work item.
- `gate_decisions` (20261116140100 and 20261116140200): the check on `track` also allows a
  `move`, so a person's move forward records a track. The first migration replaces the
  check and adds it without a scan, and the second validates it with a scan that does not
  block writes. It changes no row. Rolling back sets the track of every move to null, then
  restores the check for an approval alone.
- `dispatch_runs` and `escalations` (20261116180000 and 20261116180100): nullable
  columns `dispatch_runs.returned_to`, the stage a run returned its work item to, with a
  check that it is a stage id, and `dispatch_runs.returned_at`, when it did; and the check
  on `escalations.cause` takes `return_limit`. The columns have no default, so adding them
  rewrites no row. The first migration adds both
  checks without a scan, and the second validates them with scans that do not block
  writes. It changes no row. Rolling back drops the two columns and sets the
  cause of each `return_limit` escalation to `escalate`.
- `escalations` (20261117100000 and 20261117100100): `resolution` may be `switch`, a work
  item switched to another track. The first migration replaces the check
  `escalations_resolution_check` and adds it without a scan, and the second validates it
  with a scan that does not block writes. It changes no row. Rolling back deletes the
  escalations resolved with `switch`; the work items stay where the switch put them, and
  the gate decision of each switch stays with its track and loses its `escalation_id`.
- `gate_decisions` (20261117090000, 20261117090100 and 20261117090200): nullable columns
  `left_stage_entered_at` and `escalation_id` (a foreign key to `escalations`), kept on a
  `move`: when the work item had last entered the stage it left, and the escalation it
  resolves. The stage it moved to is `to_stage_id`, from 20261116170000. The columns have
  no default, so adding them rewrites no row, and a move written before has none. The
  first migration adds the key without a scan. The second indexes `escalation_id` for the
  rows that have one, concurrently, outside a transaction. The third validates the key with
  a scan that does not block writes. Rolling back drops the index, the key and the two
  columns.
<!-- /feature -->
<!-- feature: workflow_model -->
- `gate_decisions` (20261116170000 and 20261116170100): a nullable column
  `to_stage_id`, the stage a move went to, with a check that only a move has one. The
  column has no default, so adding it rewrites no row. The first migration adds the
  check without a scan, and the second validates it with a scan that does not block
  writes. The migration changes no row. A move made before has no `to_stage_id` and
  stays in the notes for the next run. A gate none that passed on before 20261116100000
  recorded no approval, so the notes of its stage stay there until the stage passes its
  gate again. Rolling back drops `to_stage_id`.
- `gate_decisions` (20261116100000 and 20261116100100): a column `automatic`, false by
  default, true for an approval that a gate `none` recorded with no member, with a check
  that such a row is an approval with no `user_id`. The default is a constant, so adding
  the column rewrites no row. The first migration adds the check without a scan, and the
  second validates it with a scan that does not block writes. It changes no row. Rolling
  back drops the column; the approvals a gate `none` recorded stay, with no member.
<!-- /feature -->
<!-- feature: workflow_model -->
- `artifact_types` and `workspaces` (20261116190000): a column `artifact_types.withdrawable`,
  true by default, false for a custom type whose template sets `withdrawable: false`, and a
  column `workspaces.locked_standard_types`, the standard types whose template entry sets
  it, an empty list by default. Each default is a constant, so adding the columns rewrites
  no row, and every type and workspace stored before has the default. Rolling back drops
  both columns, with every `withdrawable: false` and every locked standard type that a
  template set.
<!-- /feature -->
<!-- feature: workflow_model -->
- `run_harnesses` and `workspaces` (20261116160000): the check on `run_harnesses.access_level`
  takes `write-no-push` besides `read` and `write`, and `workspaces` gets a nullable column
  `declared_access`, the access level each workflow of the harness declares at its last
  read. The new check scans `run_harnesses` under a lock that blocks reads and writes, and
  changes no row. Adding the column rewrites no row; a workspace has a value after the
  next read of its harness. Rolling back drops the column and makes each `write-no-push`
  run `read`.
<!-- /feature -->
<!-- feature: workflow_model -->
- `gate_decisions`, `escalations` and `artifact_versions` (20261117140000 and
  20261117140100): a column `public_id` on `gate_decisions` (`gd_…`) and on `escalations`
  (`es_…`), unique, with a check of its shape, and a nullable column
  `artifact_versions.decision_id`, the id of the note that asked for a version, with a
  check of its shape. The default of `public_id` is a function that makes a new id, so
  adding the column sets an id on every stored decision and escalation and rewrites both
  tables under a lock that blocks reads and writes. `decision_id` is nullable, so adding it
  rewrites no row; the first migration adds its check without a scan, and the second
  validates it with a scan that does not block writes. Rolling back drops the three
  columns, with the decision of every version.
<!-- /feature -->
<!-- feature: managed_organisations -->
- `workspace_operators` (20261115120000), a table of the operator of a workspace: at
  most one per workspace, of the kind operator, never of the workspace's organisation.
  No row is written, and no existing table changes. Rolling back drops it.
<!-- /feature -->
<!-- feature: factory, secrets -->
- `stage_skips` (20261116110000): a new table, the workflow entries that the stage runner
  passed over because their `when` condition was not met, with the organisation keys and a
  foreign key to `work_items` and `process_versions`. It changes no existing table.
  Rolling back drops the table, with every record of a passed-over entry.
- `model_key_settings` (20261112100000): a nullable column `use_up_to_percent`, a model
  key's Use up to percentage, with a check that it is from 1 to 99. The column has no
  default, so adding it rewrites no row; the check scans `model_key_settings` under a
  lock that blocks reads and writes, one row per key with settings. It changes no row.
  Rolling back drops `model_key_settings.use_up_to_percent`, with every key's Use up to
  percentage.
- `runs` (20261112110000 and 20261112110100): the check on `provider_api` also allows
  `use_up_to_windows`, the limit windows of the run's model provider at its claim: 1 to
  11 names, each a lower-case letter followed by up to 63 lower-case letters, digits
  and underscores. The bound of 8 KiB stays. The first migration adds the check without a
  scan, and the second validates it with a scan that does not block writes. It changes
  no row. A rollback removes `use_up_to_windows` from each run that has it, and its
  check scans `runs` under a lock that blocks reads and writes.
- `model_key_copies` (20261111220000): a row for each pending or running run and each of
  its model keys, with the key's `value_set_at`, so a run registered before the upgrade
  keeps its keys' reports. Its foreign-key checks lock each `runs` and `secret_values` row
  its new rows refer to until the migration commits. Until then, deleting such a run or
  key, directly or through a cascade, waits; reads do not. Rolling back changes nothing;
  rolling back 20261111190000 drops these rows with the table.
- `secret_values` and `model_key_copies` (20261111190000): a column
  `secret_values.value_set_at`, the time a key's value was last set, which a rename leaves
  as it is, filled from `updated_at`, which rewrites every row of `secret_values`; and a
  new table `model_key_copies`, with a row per run and model key: the `value_set_at` of
  the value last sealed for that run, deleted with the run and with the key. Rolling back
  drops `model_key_copies` and `secret_values.value_set_at`.
- `runs` (20261111170000): a nullable column `resume`, the paused run whose transcript a
  continuation reads, with a check that it is an object of exactly `run_id`,
  `session_id` and `path`, each a string; the check scans `runs` under a lock that
  blocks reads and writes. It changes no row: a continuation registered before it starts
  a new session. Rolling back drops `runs.resume`.
- `session_chunks` and `transcript_paths` (20261111143100): two new tables. The first
  has the chunks of a run's session transcript, with an index on the run, the path and
  the sequence. The second has a row per run and path: the chunks and bytes kept of the
  path, the sequence up to which they were checked for a gap, the offset at which the
  next chunk has to start, and `gap`, whether a checked chunk did not start there. It
  changes no row: the transcript events of a run stored before it become chunks only if
  that run is rebuilt from its events. Rolling back drops both tables, and with them
  every stored session transcript.
- `runs` and `dispatch_runs` (20261111143000): the checks on `runs.state` and
  `runs.exit_state` take `paused`; the first scans `runs` under a lock that blocks reads
  and writes, and the second stays not validated, as it was. Two nullable columns:
  `dispatch_runs.continues_id`, the paused run that a run continues, set to null when
  that run is deleted, with a unique index built inside the migration, so writes to
  `dispatch_runs` wait until the build ends; and `dispatch_runs.paused_until`, the
  earliest end of a cooldown among the keys of a paused run's provider, when every one of
  them was in cooldown as the run ended. It changes no row. Rolling back makes each
  paused run Cancelled, its exit state too, and drops both columns, so no run continues
  another.
- `runs` and `dispatch_runs` (20261111100000): `runs.model_keys`, a run's keys in the
  order of its run configuration, at most 6, in place of `runs.provider_value_id`, which
  is dropped; and `dispatch_runs.model_provider_ids`, the model providers a queued run
  waits for, with a constant default, an empty list, which rewrites no row. Each run with
  a key gets that key under the credential name its run configuration has, the
  provider's public id, with its Pause for (`pause_for_s`), written once: the key's
  setting, else 60 seconds for an API key and 1 hour for a subscription. A run that is
  live during the deploy keeps its key and goes on, and its run configuration gains
  `pause_for_s`. A run whose key was deleted after its claim gets a key id that no key
  has, so a secrets request for that key fails, as before. The migration rewrites each
  run with a key, and its two checks on `runs` scan `runs` under a lock that blocks reads
  and writes. Rolling back keeps only a run's first key, as `provider_value_id`, where
  that key still exists, and drops `runs.model_keys`, with every other key of each run,
  and `dispatch_runs.model_provider_ids`. A run whose first key is gone, or that has no
  key, loses its provider columns. A release from before this migration reads
  `runs.provider_value_id` and does not run on the schema after it: to go back to such a
  release, first take the schema back with
  `Apiary.Release.rollback(Apiary.Repo, 20261110153000)` (Upgrading, Rolling back).
<!-- /feature -->

- `machine_types` and `runs` (20261111090000): drops `machine_types.image`, with its
  check, and `runs.configured_image_from_type` and
  `runs.configured_image_machine_type_id`, with their check and index. Each type's image
  and the mark of which runs started in a type's image are lost; `runs.configured_image`
  and each type's key, name and spec stay. A run claimed with a type's image before the
  upgrade starts in that image only where the image is in the organisation's place in
  the registry, else in the pool's default image. Rolling back adds the columns again,
  with no image on any type and no run marked. A release from before this migration
  reads `machine_types.image` and does not run on the schema after it: to go back to such
  a release, first take the schema back with
  `Apiary.Release.rollback(Apiary.Repo, 20261110153000)` (Upgrading, Rolling back).
<!-- feature: factory, secrets -->
- `model_key_settings` and `model_key_states` (20261110161700): two new tables, keyed by
  a key's row in `secret_values`: a key's Resets and Pause for, and its state in each
  limit window. A unique index on `secret_values` (`id`, `organisation_id`), built inside
  the migration, so writes to `secret_values` wait until the build ends. It changes no
  row. Rolling back drops both tables: every key's Resets, Pause for and state.
- `model_choice_fallbacks` (20261110153000): a new table of the fallbacks of a model
  choice, each a model provider at a position, with an optional model and effort. A
  unique index on `model_choices` (`id`, `organisation_id`), built inside the migration,
  so writes to `model_choices` wait until the build ends. It changes no row. Rolling back
  drops the table, with every fallback of every model choice.
<!-- /feature -->

- `runs` (20261110090000): a column `configured_image_from_type`, false by default, and
  a nullable column `configured_image_machine_type_id`, a foreign key to
  `machine_types`, with a partial index and a check. It changes no row, and
  20261111090000 drops both columns.
- `escalations` (20261109100001): the column `gaps` is dropped, and a column `points`, a
  JSON array that is empty by default, takes its place. Each line of an `escalate`
  escalation's gaps becomes one `run_again` point, up to 20. The gaps of other
  escalations are dropped, and the page shows the point of their cause in their place.
- `runs` (20261109100000): writes a run record for each run of the queue that waits, in
  the order the runs were queued, numbered after the workspace's highest number, and
  raises each workspace's count of runs to match. A run of the queue that ended or was
  taken gets none. It locks the waiting runs of the queue, then `run_counters`, until it
  ends, so no run is claimed or numbered meanwhile. Rolling back deletes these records;
  the counts stay. While a node of the previous release runs beside this one, its claim
  of a run that has a record raises and gets a 503 `unavailable` response; the run stays
  queued, and a claim of this release takes it. The previous release claims the oldest
  waiting run first, so while that run has a record, every claim of the previous release
  for that queue fails until the nodes run this release. The migration takes its locks in
  the order a claim does, with a 5-second `lock_timeout`: a migration that cannot take
  them fails, changes nothing, and can be run again.
- `machine_types` (20261109090000): the column `name` becomes `key`, with its index and
  its check. A column `name` gets each type's key with its first letter in upper case
  and its hyphens as spaces, such as Standard for `standard` and Large gpu for
  `large-gpu`; a nullable column `image` is added, which 20261111090000 drops. A unique
  index on the lower case of `name` follows, and a check of 1 to 100 characters with no
  control character and no line or paragraph separator (U+2028, U+2029). Unless a row
  has the key `browser`, the migration adds the type `browser`, 2 vCPUs, 4 GiB, 30 GiB
  of disk, amd64, named Browser tests, or Browser tests (browser) where another row has
  the name Browser tests in any case. It changes no other table.
- `run_configurations` and `audit_entries`: each workspace with no security policy gets
  version 1, observe with no rules, and its entry in the audit log, by Qory Apiary. No
  migration writes these rows. Qory Apiary writes them when it starts, after the
  migrations and the key check, one workspace per transaction, and `bin/migrate` writes
  them after the migrations. With `MIGRATE_ON_BOOT=false`, only `bin/migrate` writes them.
  A workspace whose version 1 fails is logged and has no version until the next start or
  `bin/migrate`. Going back to the previous release keeps the versions, so its machines
  keep the workspace's policy.
- `workspaces` (20261108140000): a nullable column `keep_process_latest`, the switch
  Keep the process at the latest. Empty means on, and off where the first process version
  is a version of the workspace type that an instance admin saved. The migration sets it
  off for each workspace whose current process version a person saved, and for each
  workspace whose first process version an instance admin saved, and changes no other
  row.
- `dispatches` (20261108130000): a nullable column `late_machine_at`, the last time a
  machine showed up for a claim that takes none. It changes no row.
- `runs` (20261108120100): an index in the order of the run list, `GET /v1/runs`, built
  concurrently, so it does not block writes. It changes no row.
- `machine_types` (20261107110000): a new table of the instance's machine types, with
  the type `standard` as the default: 2 vCPUs, 4096 MiB, 30 GiB of disk, amd64, no
  virtualization.
- `dispatch_runs`, `dispatches` and `nodes` (20261107110100, 20261107110110 and
  20261107110120, one table each): nullable columns `dispatch_runs.machine_spec`,
  `dispatches.machine_type`, `dispatches.machine_spec` and `nodes.offers`. A run queued
  before them has no spec and runs on the default type. They change no row.
- `dispatch_runs` (20261107110200): a column `machine_type_was_default`, false by
  default, true for a run queued on the type that was the default then. It changes no
  row.
- `dispatch_runs` and `run_harnesses` (20261107090000): three nullable columns:
  `dispatch_runs.explore`, whether a queued run is a run of Explore;
  `run_harnesses.ref_kind`, whether the ref of the run's harness is a branch, a tag or a
  commit; and `run_harnesses.read_failed_at`, when a claim's read of the run's harness
  first timed out, found no address or connection, or got `429`, `500`, `502`, `503` or
  `504`. A check on `ref_kind` scans `run_harnesses` under a lock that blocks reads and
  writes. It changes no row.
- `runs` (20261107090010): two nullable columns, `peak_memory_bytes` and `cpu_time_ms`,
  which the projection fills from each run's session events. It changes no row.
- `dispatches` (20261107090050 and 20261107090100): a nullable column,
  `vendor_machine_type`, with a check on its characters. The first migration adds the
  check without a scan, and the second validates it with a scan that does not block
  writes. It changes no row.
- `organisations`: an organisation at the slug `work-items` moves to the first free one of
  `work-items-2`, `work-items-3`, …. A rollback changes no row.
- `source_item_comments` (20261106130000, 20261106130100 and 20261106130200): four
  nullable columns for a comment a member writes on a ticket in Qory Apiary: `author_id`,
  `comment_id` (unique), `post_state` and `post_failure`, with checks on their values and
  combinations. `external_ref` and `url` may be NULL, for a member's comment not posted at
  its source. The checks and the key to `users` are added without a scan, and a second
  migration then validates them with a scan that does not block writes. A third migration
  builds the two indexes concurrently, outside a transaction and without the migration
  lock: do not boot two instances at once for this upgrade (Upgrading guide). It changes
  no existing row. The `down` deletes the members' comments that were never posted at
  their source.
- `nodes` (20261106130300): a nullable column, `comments`, which is true when an
  adapter's source takes the comments members write in Qory Apiary, with a check that
  scans `nodes` under a lock that blocks reads and writes. It changes no row; each
  adapter's next start sets it.
- `adapter_feed` (20261106130400 and 20261106130500): the checks
  `adapter_feed_kind_check` and `adapter_feed_data_check` take a fifth kind, `comment`,
  with data up to 400,000 bytes; every other kind keeps the bound of 4,096 bytes. The
  first migration adds the new checks without a scan, and the second validates them with
  a scan that does not block writes. It changes no row. To roll back past
  20261106130400, delete the feed's `comment` entries first: its `down` fails while one
  exists.
- `run_steps` (20261106151500 and 20261106151600): the check on `kind` also allows
  `machine`. The first migration adds the check without a scan, and the second validates
  it with a scan that does not block writes. It changes no row. A rollback sets `kind` to
  NULL on each row of kind `machine`.
- `run_steps` (20261108090000 and 20261108090100): the check on `kind` also allows
  `copy`. The first migration adds the check without a scan, and the second validates it
  with a scan that does not block writes. It changes no row. A rollback sets `kind` to
  NULL on each row of kind `copy`.
- `run_steps` (20261108090200): a step with no `kind` and the name that qory sends for
  its copy step gets the kind `copy`, so a copy step recorded before the kind existed
  has no row on the run page. A rollback changes no row; the rollback of 20261108090000
  sets `kind` to NULL on each row of kind `copy`.
- `qory_harness_files` and `qory_harness_heads` (20261106190000): two new tables, with
  the files of the Qory harness by repository address, commit and path, and the commit
  each branch or tag was at when it was last read.
- `stacks` (20261106190100): the check `stacks_version_check` takes `branch`, `tag` and
  `commit` under both choices, and no longer takes `latest` or `named`. Each saved Qory
  harness choice at `latest` or `named`, or with no version, becomes the branch `main`,
  and the `ref` in its document becomes `main`. The document of a target's Qory harness
  row at `workspace` gets the same `ref`. The new check scans `stacks` under a lock that
  blocks reads and writes. A rollback turns each Qory harness row at a branch, `main` or
  another, into `latest`, and the documents keep their `ref`. It stops with an error
  while a Qory harness row is at a tag or a commit.
- `runs`: `number` becomes unique per workspace, from a new table `run_counters` with one
  row per workspace that has runs, and the sequence `runs_number_seq` goes. Existing runs
  get new numbers: each workspace's runs are numbered from 1 in the order they were
  created, and each counter also goes past the highest number of the runs of the work
  items now in its workspace. Runs of a work item moved before this migration may repeat a
  number. An old link to `/runs/<number>` may then show another run of the workspace or
  not found; a link with the `rn_` id keeps working. The migration updates every row of
  `runs` in one transaction. Until it ends, reads and writes of `runs` and writes to
  `workspaces` and `organisations` wait: 128 s on 1,000,000 runs with the 23 indexes of
  `runs`, on a machine that was not idle (Upgrading guide). A new trigger,
  `runs_number_from_counter`, takes a number from the counter for an insert with none, so
  the previous release keeps working on this schema. The `down` numbers the runs across
  the server again without restoring the numbers they had. This migration leaves the run
  numbers in stored `questions` and `review-comments` documents (`asked.run`,
  `reopened.run`, `by.run`) as they were, and so does `down`. An open question in such a
  document may then stop matching its run, so a member cannot answer it, or may count as a
  question of a later run. Upgrade before an instance stores these documents.
- `run_steps`: the check on `kind` also allows `build` and `push`. The check is added
  without a scan, and a second migration then validates it with a scan that does not
  block writes. It changes no existing row.
- `workspaces`: a nullable `shown_standard_types` column, `text[]`. It changes no existing
  row, and every workspace keeps every standard type.
- `dispatches`: two nullable columns, `machine_end_state` and `machine_end_at`, with a
  check that scans `dispatches` under a lock that blocks writes. It changes no existing
  row.
- `runs`: a `number` column, `bigint`, NOT NULL. The runs already there are numbered from
  1, and `20261105090000` numbers them per workspace (the `runs` entry on `number` at the
  top of this section).
- `type_template_versions`: three nullable columns, `name`, `summary` and `description`,
  with a check on their lengths (1 to 60, 200 and 1,200 characters) that scans the table
  under a lock that blocks writes. It changes no existing row.
- `stacks`: two nullable columns, `version_kind` and `version_name`, with a check on their
  combinations. Each saved Qory harness choice at the commit `fe3b3ab` becomes **Always
  the latest version**. Other rows keep their pin.
- `instance_settings`: four columns for Instance settings › Configuration,
  `audit_retention_days`, `audit_address_retention_days`, `deletion_grace_days` and
  `invitations_per_day`, all NULL, with checks on their ranges that hold in every edition:
  at least 30, at least 1, 1 to 90, and at least 1. It changes no existing row.
<!-- feature: secrets -->
- A stored secret can now belong to an organisation instead of a workspace, with a data
  key for each organisation.
<!-- /feature -->
- `instance_settings`: a nullable column, `used_setup_code_sha256`. It changes no existing
  row.
- `connections`: a column with a constant default, which rewrites no row, and a check. Its
  unique index is dropped and built again with that column inside the migration, so writes
  to `connections` wait until the build ends.
- `nodes`: nullable columns, checks, two indexes and a trigger. Three of the checks on
  the new columns scan `nodes` under a lock that blocks writes.
- The foreign keys from `dispatches`, `environments`, `dispatch_runs` and `runs` to `nodes`
  are replaced, with a trigger on each table. They are added `NOT VALID` and validated by a
  scan that blocks no write.
- The checks of the end causes on `dispatches` and `dispatch_runs` are replaced, with a
  scan of both tables that blocks writes to them.
- `invitations`: `workspace_id` becomes nullable. Its foreign key to `workspaces` is
  replaced with one on the same columns, still `ON DELETE CASCADE`, that lets a row
  without a workspace pass; adding it scans `invitations` under a lock that blocks writes.
  It changes no row.
- `instance_settings`: a nullable column, `connections_reviewed_at`. `nodes`: a nullable
  column, `source_guide`, with a check that scans `nodes` under a lock that blocks writes.
  They change no row.
- `work_items`, `model_choices` and `run_harnesses`: columns, checks and an index for test
  work items, a model choice's runtime and the built-in harness; `provider_models` is
  dropped. Each of the four tables comes with this release, so on an upgrade from 0.1.0
  all four are empty when these migrations run.
- `nodes`: a nullable column, `title`, with a check that scans `nodes` under a lock that
  blocks writes. It changes no row.
- `run_harnesses`: a nullable column, `failure_adapter_id`, with a foreign key to `nodes`
  and a partial index. It changes no row.
- `nodes`: a nullable column, `targets`, with a check that scans `nodes` under a lock
  that blocks writes. It changes no row.
- `workspaces`: a column `type`, the key of the type a workspace was made from, such as
  `qory.software`. The migration writes it into every row, `qory.software` for each
  workspace of 0.1.0, then sets the column NOT NULL, with a scan of `workspaces` under a
  lock that blocks writes.
- `stacks`: a nullable column, `choice`, the harness choice of a target, a workspace or
  the organisation, with a check on it; the check `stacks_harness_or_workflow` is
  replaced to take a row with a choice alone. `stacks` comes with this release, so on an
  upgrade from 0.1.0 it is empty when these migrations run. They change no row.
- `grant_rules`: a table, with its indexes built inside the migration, and a unique
  index on `adapter_grants` (`id`, `organisation_id`), built inside the migration too.
  `adapter_grants` comes with this release, so on an upgrade from 0.1.0 it is empty when
  this migration runs. It changes no row.
- `runs`: two nullable columns, `start_failure` and `start_failed_at`, with two checks
  on them, and a nullable column `dispatch_id`, with a foreign key to `dispatches`. The
  check `runs_run_settings_check` is replaced to accept run settings on a run whose start
  failed. The three checks scan `runs` under a lock that blocks writes. `dispatches`: a
  nullable column, `release_reason`, with a check of 1 to 200 characters that scans
  `dispatches` under a lock that blocks writes. An index on `runs.dispatch_id`, built
  concurrently. The migrations change no row.
- `instance_settings`: three nullable columns for the last test send of the mail settings,
  `mail_test_sent_at`, `mail_test_result` and `mail_test_reply_code`, with a check on the
  result and one on the reply code. The table has one row. It changes no row.
- `leaked_secrets`: a table, with its checks and indexes, where each secret a run printed
  is found, never the secret. `runs` and `dispatches`: integer columns with a constant
  default, 0, which rewrites no row: `leaked_secrets_omitted`,
  `machine_log_secrets_omitted` and `release_reason_secrets_omitted`.
- `nodes`: five checks replaced to take a diagnostics key, added `NOT VALID` and validated
  by a scan that blocks no write, and a unique index `nodes_diagnostics_index` for kind
  `diagnostics`, built inside the migration, so writes to `nodes` wait until the build
  ends. They change no row.
- `instance_settings`: a nullable column `support_address`, with a check on its length.
  It changes no row.
- `workspaces`: a nullable `qory_stack` column, `text`. An empty value means the stack
  `core`.
- `workspaces` and `stacks`: each workspace of the software domain made before
  `qory_stack` was added, with no `qory_stack`, gets `software`, unless its version 1
  came from a template of a harness repository. A Qory harness row at the stack `core`
  gets `software` too, if it belongs to such a workspace. A row the organisation shares
  gets it if every workspace that reads that row has `software` after the migration;
  otherwise it stays at `core`. A row chosen for a target stays. A rollback changes no
  row.
- `work_items`, `work_item_events` and `escalations`: the migration locks the three
  tables against reads and writes while it runs. It closes every declined work item,
  with the time and the person of the decline as `closed_at` and `closed_by_id`, then
  drops `declined_at`, `declined_by_id` and that column's index. A `declined` event
  becomes `closed`. A `taken_in` event whose earlier state is `declined` gets `closed`, so
  an undo of that take in again goes back to closed. An escalation resolved with
  `decline` becomes `close`. The audit log keeps its entries. A rollback brings back the
  columns and the checks with no declined row: each work item the migration closed stays
  closed.
- `source_items`: a nullable column, `last_closed_at`, with no default, which rewrites no
  row. It is empty on every existing row, a closed ticket's included; a later write that
  moves a ticket from open to closed sets it. The migration closes no work item: a live
  work item whose ticket closed before the upgrade stays open until a person closes it or
  the adapter sends that ticket again as closed.
- `work_item_confirmations`: the column `changes` is dropped, with the edits people made
  to a proposal before they confirmed it. A rollback brings it back, empty.
- `work_item_answers` comes with this release and is dropped by it: answers and review
  comments are kept in the artifacts `questions` and `review-comments`. On an upgrade from
  0.1.0 the table is empty when it is dropped. A rollback creates it again, empty.
- `dispatch_runs`: the check on `result_outcome` is replaced to allow the outcome
  `questions` on a run ended `lost`. It scans `dispatch_runs` under a lock that blocks
  reads and writes, and changes no row. A rollback stops with an error while a run ended
  `lost` has an outcome.
- `work_items`: a partial index on the work items that explore with their stage running,
  built inside the migration, so writes to `work_items` wait until the build ends.
- Three migrations add the saved features to the instance's settings (20261112120000,
  20261112140000) and the features each run started with (20261112120100).
<!-- feature: workflow_model -->
- `artifact_versions` (20261122093000 and 20261122093100): six nullable columns,
  `delivery`, `delivery_reply`, `delivery_failure`, `delivery_detail`,
  `delivery_target_id` and `delivery_at`. They have no default, rewrite no row and are
  empty on every stored version. `delivery_target_id` is a foreign key to `targets` of the
  same workspace, set to NULL when the target is deleted; 20261208210000 replaces
  it with the adapter and the collection. Four checks keep their values.
  The first migration adds them without a scan. The second validates them with a scan that
  does not block writes. Rolling back drops the columns and what they stored.
- `artifact_versions` (20261122120000 and 20261122120100): the check of
  `delivery_failure` also takes `target_removed`. The first migration replaces the check
  without a scan; the second validates it with a scan that does not block writes. They
  rewrite no row. Rolling back puts back the earlier check, NOT VALID, with no scan. A
  version that has `target_removed` keeps it and stays readable, but every write that
  changes that row, whatever column it sets, then fails the check, until the value is
  cleared or the migrations run again.
- `findings`, `finding_events` and `finding_bases` (20261122150000): three new tables.
- `nodes` (20261122160000 and 20261122160100): a nullable column, `change_kinds`, the
  kinds of change request that an adapter's source role lists, with a check that only an
  adapter has it, with 1 to 16 kinds of 1 to 64 lower-case letters, digits and single
  hyphens. The first migration adds them without a scan; the second validates the check
  with a scan that does not block writes. Rolling back drops the column.
- `adapter_feed` (20261122160200 and 20261122160300): `adapter_feed_kind_check` takes a
  seventh kind, `change_request`, and `adapter_feed_data_check` lets its data reach
  1,400,000 bytes as text. The first migration replaces both checks without a scan; the
  second validates them with a scan that does not block writes. They rewrite no row.
  Rolling back puts back the earlier checks and fails while the feed has a
  `change_request` entry.
- `artifact_versions` (20261125120000 and 20261125120100): the check of `decision_id`
  also takes an answer's id (`an_…`) and the id of the comment of Run another round
  (`rc_…`). The first migration replaces the check without a scan; the second validates
  it with a scan that does not block writes. They rewrite no row. Rolling back sets
  `decision_id` to null on each version that has such an id, then puts back the earlier
  check, NOT VALID, with no scan.
- `nodes` (20261202120000 and 20261202120100): a nullable column, `applied_titles`, the
  titles that an adapter's source role gives for each kind of change request, with a
  check that only an adapter has it, as a JSON object. The first migration adds them
  without a scan; the second validates the check with a scan that does not block writes.
  Rolling back drops the column.
- `nodes` (20261209200000 and 20261209200100): a nullable column, `change_nouns`, an
  adapter's words for a change request of each kind, as its source role gives them, with
  a check that only an adapter has it, as a JSON object. The first migration adds them
  without a scan; the second validates the check with a scan that does not block writes.
  Rolling back drops the column.
- `nodes` (20261213090000 and 20261213090050): a column `keys_unique`, false on every
  row, which rewrites no row, with a check that only an adapter has true. The first
  migration adds them without a scan; the second validates the check with a scan that
  does not block writes. An adapter's next start stores the value. Rolling back drops
  the column.
<!-- /feature -->
<!-- feature: factory -->
- `dispatch_runs`, `dispatches`, `environments` and `runs` (20261205100000): ends every run
  of the step `prebuild` that has not ended, `superseded`, with its dispatches not ended,
  a stale one `run_ended`. The run registered for it ends as any run of the queue ended
  `superseded` does:
  a queued one is cancelled by the lost-run check, one registered at its claim is lost at
  its `attach_by`, one that started ends by its exit or its backstop. Replaces
  `dispatch_runs_step_shape_check`, so a run of a work item may have
  `source_collection_id`, `pool_id` and `environment_ref` together, and a run of the step
  `prebuild` must have ended; the check is added `NOT VALID` and validated in the same
  migration, which holds `dispatch_runs` until it commits. Replaces the index
  `dispatch_runs_waiting_prebuild_ref_index` with `dispatch_runs_live_build_index`, one
  run claimed or handed over per collection, pool and `environment_ref`. Adds the
  nullable columns `environments.stale_at` and `runs.registry_build_credential_sha256`,
  with a check of 32 bytes. Rolling back puts back the earlier check and index and drops
  the columns; it fails while a run of a work item has an `environment_ref`, and the
  prebuild runs it ended stay ended.
- `dispatch_runs` and `environments` (20261206100000): adds `dispatch_runs.environment_arch`
  with a check of `amd64`, `arm64` or null, and sets it on each run of a work item with a
  build, from the architecture its claim read: the run's machine spec, else its
  dispatch's, else the default machine type's. Rewrites `dispatch_runs_step_shape_check`
  so a run with no build has no `environment_arch`, added NOT VALID and then validated.
  Where two or more live builds have one workspace, collection, architecture and
  `environment_ref`, the build that started first stays live and the others' builds are
  over. Adds `environments.arch`, with the same check, read from the run that built each
  record, and deletes a record with no such run. Merges the records of each workspace,
  collection and architecture into one: the newest build, a later Rebuild mark, the
  newest failure after that build, and `lost_ref` cleared. Adds a record, in the run's
  workspace, for each live build that has none. Drops `environments.pool_id`, its
  trigger `environments_pool_place_matches` and its indexes, and replaces the unique
  indexes with `environments_source_collection_id_arch_workspace_id_index` and
  `dispatch_runs_live_build_index` per workspace, collection, architecture and
  `environment_ref`, both `NULLS NOT DISTINCT`. The
  migration holds `dispatch_runs` and `environments` until it commits. Rolling back fails
  while an environment record exists or a run of a work item has an `environment_ref`;
  the rows the merge deleted do not come back.
- `environments` (20261206100100): a nullable column `environment_image`, the environment
  image a build reported, with the image check. Rolling back drops the column.
<!-- /feature -->
<!-- feature: workflow_model -->
- `artifact_versions` (20261208210000): two nullable columns, `delivery_adapter_id`, a
  foreign key to the adapter in `nodes`, set to NULL when the adapter is deleted, and
  `delivery_collection_ref`, and a partial index on `delivery_adapter_id` where it is
  set, which serves the deletion of a node. Each version with `delivery_target_id` gets
  both from that target, then `delivery_target_id` is dropped. The migration locks
  `artifact_versions` and `nodes` until it commits, so writes to `nodes` wait. From the
  drop of `delivery_target_id` to the commit, reads and writes of `targets` wait too.
  Rolling back locks `artifact_versions` and `targets`, and from the drop of
  `delivery_adapter_id` to the commit, reads and writes of `nodes` wait. It sets
  `delivery_target_id` again from the target of the version's workspace with the same
  adapter and collection, and drops the columns and the index. A version whose workspace
  has no such target, such as one moved by a take in again, gets none. A migration up
  again then leaves it with no adapter or collection.
<!-- /feature -->
- `20270101090000` adds the column `session_id` to `users_tokens`, and a partial index on
  it: the first token of the session, in each token that takes its place. It rewrites no
  row. A session's tokens from before the upgrade count as one session each.
- `connected_applications` and `application_signing_keys` (20270101090100),
  `application_assertions` and `application_sign_ins` (20270101090200): new tables, empty. A
  rollback drops them.

## [0.1.0] - 2026-10-13

The first release of the open core of Qory Apiary: Qory Apiary Community, complete for
one team, as `EDITIONS.md` at the root of the repository describes it.

### Requirements

- Every machine runs qory 0.13.0 and connects with `qory access-key enrol`: Qory Apiary
  takes only requests signed with a node's access key. On a machine that holds an access
  key, qory runs each run behind a wall, which needs Docker.
- `PUBLIC_URL`, `DATABASE_URL`, `SECRET_KEY_BASE`, `APIARY_ENCRYPTION_SECRET` and
  `APIARY_SIGNING_SECRET` are required. With the `compose.yaml` and `env.example` this
  release attaches, the bundled Postgres gives `DATABASE_URL`, and the service `keys`
  generates the three keys at first start into the volume `keys`: keep a copy apart from
  the database backups.
- Behind a reverse proxy, set `TRUSTED_PROXIES` to the address its connections come from,
  and let the proxy pass the `Content-Security-Policy` header on unchanged. The AWS
  template, `apiary.yaml`, sets `TRUSTED_PROXIES` itself and takes no mail settings: set
  mail in Instance settings › Mail.

### Added

- One organisation and one workspace. The person who sets a new instance up creates the
  instance's organisation, with its workspace Main, and is its owner; everyone after joins
  it by invitation, which `INVITATIONS_PER_DAY` bounds. The release commands
  `Apiary.Release.grant_instance_admin/2` and `revoke_instance_admin/1` set a new instance
  up from a shell and change its admins.
- The set-up link. Until a new instance is set up, every start logs the same line, "Set up
  Qory Apiary at https://…/setup/<code>.", and nobody can sign up. The page at that link
  asks for an email address, a password and its confirmation, and the organisation's
  name; it creates the instance's organisation, its workspace Main and the account as its
  owner, and signs the person in. The code is 32 random bytes, stored in the instance's
  settings until it is used and then gone; any set-up link after says the instance is
  already set up, and a wrong one before is a page that does not exist. On an instance
  that is set up, a restored one included, a start logs no such line.
  `grant_instance_admin/2` on a new instance uses the code too.
- Mail is optional. With `SMTP_RELAY` set, Qory Apiary sends its email through that relay;
  without it, it starts all the same, sends no email, and says so in one line of its log at
  each start: people sign up and log in with a password, and invitations and password
  links are copied by hand. `.env.example` leaves the mail lines empty. `Apiary.Mail` says
  whether mail is set and where from. TLS, STARTTLS or from the start on port 465, checks
  the relay's certificate against the system's certificate authorities and the relay's
  name, TLS 1.2 or 1.3; a relay given as an IP address needs a certificate that names that
  address. The relay is the host connected to, not its MX records (`Apiary.Mail.TLS`).
- Without mail, an invitation is a link to copy. The invite page shows the link once, for
  the person who made it to send themselves, with when it stops working; their account
  need not be confirmed, since no email goes out in their name. A pending invitation's
  **Make a new link** replaces a lost one: the same invitation, seven days again, and the
  old link stops working at once. A link copied, and a new one made, count against
  `INVITATIONS_PER_DAY` as an emailed invitation does. `Apiary.Organisations.invite_member/3`
  and `send_invitation/4` hand the link back, `{:ok, invitation, {:link, url}}`, and
  `renew_invitation/4` (`invitation.renew`) makes a new one. With `action:`, as
  `insert_invitation/3` takes, an edition that asked `Apiary.Access` itself renews it: the
  entry records its action, charged to the allowance the invitation was counted against,
  and the token comes back for `send_invitation/4`, which sends it once the edition's
  transaction has committed.
- Without mail, the sign-up page asks for a password, 12 to 72 characters, and signs the
  person in as soon as the account is made; an invited person keeps the invitation's
  address. `Apiary.Organisations.sign_up_user/3` takes `password` and
  `password_confirmation`: a person's sign-up needs them without mail, and drops them
  with mail, whose address a link confirms first; the sign-up the instance
  makes itself (`actor: :instance`) needs none and keeps one given.
  `ApiaryWeb.CoreComponents.new_password_fields/1` draws the two fields and never writes a
  password back to the page. Account settings do not change the email address without mail.
- Password links, without mail. An instance admin makes one for another member of the
  instance's organisation, never for themselves, from the ⋯ menu of their row on
  **People**, while no mail is set, after a recent sign-in as Account settings ask: a
  one-time link, shown once to copy, that sets the account's password at
  `/users/password/:token` and ends every session of the account. It works for 24 hours,
  and a new one ends the one before; only its hash is stored. Mail turned on, by the test
  link of Instance settings › Mail or a start with `SMTP_RELAY`, ends every such link
  (`Apiary.Mail.end_password_links/0`). Each is an
  `account.password_link` entry in the organisation's activity. The release command
  `Apiary.Release.password_link/1` prints one for an hour, mail or not, and
  `grant_instance_admin/2`'s set-up of a new instance prints one in place of the log-in
  link when no mail is set. `Apiary.Accounts.build_password_link/3` makes them.
- The log-in page follows mail. Without mail it asks for the email address and the
  password only, and says to ask an admin of the instance for a password link when the
  password is forgotten. An expired log-in link's page then leads to the log-in page, and
  an expired link, to log in or to change an address, says only that it has expired, not
  to ask for a new one; Account settings do not call the password optional beside
  log-in links. With mail a log-in link stays the default and a password the other way
  in, whose form's **Email me a link** sends a log-in link to the address typed, counted
  as one asked for.
- An account whose password was set before its address was confirmed loses that password
  at its first log-in link, which confirms the address and ends every other session; the
  page says so. A sign-up whose confirmation email cannot be sent keeps the account made,
  and sends the person to the log-in page for a new link.
- Instance settings › Mail: an instance admin saves the SMTP relay, its port, TLS,
  username and password, and the sender, stored in the database with the password
  encrypted under a key derived from `APIARY_ENCRYPTION_SECRET` for that purpose alone.
  TLS is **Always** with a username, but on port 465, so the password is never sent
  unencrypted. The section, the save and the test link ask for a recent sign-in, as
  Account settings do. Saving sends a test link to that admin; mail is on once they follow
  it, signed in as themselves, and their address is confirmed. The link works once, for 60
  minutes, and does nothing for anyone else. Each save is an `instance.mail_save` entry in
  the activity of the instance's organisation, with the relay, port and TLS, and each link
  followed an `instance.mail_on`. With `SMTP_RELAY` set, the
  environment wins whole and the section is read only. Each node reads the settings again
  when they change. The boot's check of `APIARY_ENCRYPTION_SECRET` covers the stored
  password.
- A workspace is created by `Apiary.Organisations.create_workspace/2`, an owner's
  action, `workspace.create`, asked of the organisation: named, at a slug made from the
  name or given, empty, in observe, counted against the edition's limit of workspaces
  per organisation, which in the core is the one the organisation was made with, and
  told to the edition (`workspace_created/3`). No page of the core offers it. An
  organisation's pages open its oldest workspace where the person has opened none yet.
- A person an edition lets into an organisation without a membership is told they read it
  and change nothing there (`Apiary.Access.reader/1`) only while the role the edition
  gives them holds no action that changes anything, that is, none that leaves an entry in
  the audit trail (`Apiary.Access.reads_only?/1`). One whose role there changes something
  is told what a refusal tells anyone else. In the core no one is let in without a
  membership, so no page says it.
- The organisation's settings list its workspaces under Workspaces for whoever may rename
  or delete one (`workspace.rename`, `workspace.delete`, asked of the organisation,
  `Apiary.Organisations.lists_workspaces?/1`), owners and admins in the core. A
  workspace's Delete…, the deletions waiting to be cancelled and the note on what a
  deletion does are there for whoever may delete one.
- An edition may use different words to say who may take an action
  (`c:ApiaryWeb.Edition.who_may_sentence/2`, asked with the action and the scope, through
  `ApiaryWeb.Access.who_may/3`), where the core's sentence names the levels, such as
  "Only owners and admins add nodes.", and the core's sentence stands where it has none,
  as it does in the core. It is asked for the refusals, and the notices to whoever may not
  act, of the nodes' pages and a node's Access key tab, the workspace overview's Get the
  command, the organisation's and the workspace's settings, People, and the
  pages that say "Only owners and admins change this."; for People's line of what each
  level does; for the refusal to cancel an organisation's deletion on Your organisations;
  for the security policy's refusals (`Apiary.Policy`); and for the policy pages'
  refusals of a click on the mode or a lock. The policy pages' mode row and the workspace
  overview's hint on the mode keep the core's words.
- The record of every run, reported by Forager over the server contract (version 1,
  revision 1: discovery, a run's registration, attach, reload and outcome, events and
  enrolment): the
  session as a timeline, the terminal, every connection with its decision and rule, and
  how the run ended.
- A run's registration. A run opens with a signed `POST /v1/runs`, whose body holds its
  id, its labels, what it is about, the heartbeat interval it uses and when it was sent,
  read strictly, a body it refuses being `400` `invalid_request` with the member at fault
  in `names`; the answer is its run configuration, `{"version":1}` where the workspace
  serves no policy, always with `X-Qory-Run-Configuration`, an `ETag` and
  `X-Qory-Configuration`. The same bytes
  sent again under any active key of the node that registered the run get the same answer;
  the run id from another node, or with other bytes, is `409` `run_id_used`; a run whose events retention pruned is
  `410`; a run configuration that cannot be read is `503`, never no policy. No run is
  stored on any refusal. `GET /v1/runs/<run_id>` reloads a run's configuration for the
  active keys of the node that registered it, by its registration's labels, and is `404`
  for a key of any other node, for a run its batches created, and where the workspace
  serves no policy. Discovery's `run` section is always there, `…/v1/runs`. A batch that
  holds `dev.qory.ping` or `dev.qory.run.registered` is `400` `invalid_request`: a
  Forager that opens its runs with a ping starts none: its machines run Forager 0.7.0,
  which qory 0.13.0 builds on.
- A run's outcome, from its starter. `POST /v1/runs/<run_id>/outcome`, signed by any
  active key of the run's node, says how the run went:
  `{"version":1, "state":"succeeded", "reason":"all_checks_passed", "time":"…"}`. The state
  is `succeeded`, `failed` or `cancelled`, and none is `cancelled` with the reason
  `stopped`; a reason that is not a code, or is one of Forager's reserved codes, is dropped and the
  outcome kept; a `time` more than 300 seconds from the server's clock is `401`. The
  outcome sets the run's state and reason whenever it arrives, before the run's exit or
  after it, and the exit's code, signal and reason stay on record beside it. Each run gets
  one: the same state and reason again, whatever the bytes or the `time`, get the same
  answer, `200` `{"version":1}`, and change nothing; another state or reason is `409`
  `outcome_given`. A run of another node, one the workspace does not hold, and one whose
  events retention pruned are `404` `not_found`. Where the outcome's state differs from
  what the run's exit said, the run page says both, for example "Succeeded, as its starter
  said; the runtime exited 1". A run refused at its start says the outcome's state alone:
  "Succeeded, as its starter said". A run whose starter sent its outcome with no state says no such sentence: it
  reads as any cancelled run, "Cancelled", with "the starter gave no outcome" after it.
- The end of a run, in the answers to its batches. Once a run's starter has given its
  outcome, until the run's `dev.qory.run.exited` arrives, each signed `2xx` to its batches
  carries `end` with the outcome's state and reason, as `application/json`,
  `{"end":{"state":"succeeded","reason":"all_checks_passed"}}`, under the answer's
  signature. Every other `2xx` to a batch has an empty body, as does the `410` of a
  pruned run.
- A run through a gateway. A run's registration resolves its node's choice of gateway as
  the records are then. A node that goes directly registers as above; a node whose
  choice leads to a gateway registers without `forager_version`, `contract_version`,
  `interval_seconds` and `events`, and may ask for an attach window, `attach_seconds`
  (600 seconds unless asked, at most 3600: `config :apiary, Apiary.Runs.Registration`,
  `attach_seconds` and `max_attach_seconds`). Its answer is no run configuration but the
  run's id and a run key, `{"version":1,"run_id":"…","run_key":"qrk_…"}`, with neither
  `X-Qory-Run-Configuration` nor `ETag`. A run key (`Apiary.Runs.RunKey`) is `qrk_`, a
  payload and its Ed25519 signature under the instance's signing key, at most 2048
  characters; the payload names the run, its workspace, the node that registered it, the
  gateway with its `https` address and active public keys, the instance, when it was made
  and the end of its attach window. Before the instance limit, a registration is a signed
  `409`: `gateway_key` from a gateway's key, `node_is_direct` and `node_uses_gateway`
  for a body whose shape does not match the node's choice, `no_default_gateway`,
  `gateway_not_serving` and `gateway_without_key` for a choice that leads nowhere. A
  gateway attaches the run with a signed `POST /v1/runs/<run_id>/attach` under the gateway's
  key, with the run key and what a direct registration announces
  (`Apiary.Runs.Attach`); the answer is the run's run configuration, read under the run's
  workspace, with the registration's `labels` and `about`. Its refusals, in order:
  `409` `not_a_gateway`, `400` `run_key_invalid`, the same gateway node and the same
  instance id attaching the live run again, under any of the node's active keys, is given
  the same answer, `410` for a run that has ended, then `409` `run_key_expired`,
  `wrong_gateway`, `workspace_not_served` and `run_attached`, which another gateway node,
  or another instance of the same one, is given for a live run. The run keeps the instance
  id the attach was signed with (`X-Qory-Instance-Id`), so one instance of the gateway
  takes the run on; a gateway that restarts keeps its instance id, and its run. Once
  attached, the run's batches, heartbeats and reloads are the gateway's alone, under any
  of its active keys, from the instance that attached it, and a batch from any other key,
  or from another instance, is a signed `409` `wrong_gateway`, a reload `404`; a
  gateway's batch never opens a run. Once the run's exit has arrived, it was lost after
  its attach, or its events were pruned, a batch or heartbeat from any instance of the
  gateway is answered as the attaching instance's would be, a resend deduplicated and a
  pruned run `410`; an outcome alone leaves the run to its attaching instance until its
  exit arrives, and reloads stay that instance's. After a loss, only the attaching
  instance's heartbeat makes the run live again: another instance's heartbeat is stored
  and answered, and the run stays lost. A run whose attaching instance is not known yet
  is made live again by any instance's heartbeat. Its outcome stays its node's. The run is held to
  the interval its attach announced, from its attach, and a run its gateway never
  attaches is lost at the end of its window. The console does not show a run's gateway or its attach.
- A run through a gateway belongs to the node that registered it and its instance, never
  to the gateway, and its Host is the machine the runtime ran on.
- Qory Apiary records what a run reports and never ends a run it did not start; it starts
  none today. No run offers Close, on its page or as a lost run on the Overview, and a run
  has no Closed state. The events endpoint answers `410` to a run whose events retention
  has pruned, and `410` `workspace_not_served` to a run whose gateway may no longer serve
  its workspace.
- Six states of a run, in four families: alive (Pending, Running), ended well (Completed),
  cancelled (Cancelled) and ended badly (Failed, Lost). A cancelled run was stopped
  before it said how it went, and counts neither as ended well nor as ended badly: the
  runs list's Ended badly view and the Overview's Ended badly count Failed and Lost, the
  share that ended well leaves cancelled runs out, the Filter menu's State section has a
  Cancelled heading, and the Overview's chart table a Cancelled column. Completed is a
  green check, Cancelled a grey stop, Failed a red x-mark and Lost an amber
  signal-slash.
- How a run ended, by one rule, from its exit's `state` (`succeeded`, `failed` or `cancelled`) and its open `reason`:
  `succeeded` is Completed, `cancelled` Cancelled and `failed` Failed, but a failed exit
  with `session_lost` or `gateway_lost` is Lost, for good, and a failed exit an older
  Forager wrote when it stopped a run itself (`timeout`, `quiet`, `credential_expired`,
  `run_ended_at_issuer`) is Cancelled. An exit without a `state` is read by its reason.
  A run that did not start, `dev.qory.run.refused`, is Failed, "did not start" with the
  refusal's code, and never turns Lost.
- How a run ended, in words, after its state in the run page's header, under State in its
  rail, in its timeline's last item, "Run ended", and in the runs list's preview: "time
  limit reached", "no activity for 30 minutes" (or hours, or seconds), "permission to run
  expired", "stopped, no outcome given", "interrupted" (a session's run stopped from where
  it was started, a Ctrl-C or a signal to `qory run`, which is Cancelled whatever its
  exit), "stopped responding", "end not recorded", "couldn't check whether the run may go
  on: no answer" (or "unreadable answer"), and any other code as the run's starter gave
  it, with spaces for underscores ("no longer needed"). An exit stored under one of Forager's earlier names reads in the words of the
  new one. A session run's Exit in the rail is the runtime's exit as recorded, "not
  recorded" for `-1` without a signal; the page announces a cancelled or lost end in the
  same words ("Run cancelled: time limit reached."); and a run whose exit said it was lost
  lists on the Overview as "Lost, stopped responding" or "Lost, end not recorded".
- Signed requests and signed answers. Every request the gateway makes names a node's
  access key and its instance and is signed with that key, Ed25519
  (`X-Qory-Access-Key-Id`, `X-Qory-Instance-Id`, `X-Qory-Signature-Ed25519`), within 300
  seconds of the server's clock for a GET and a registration's `time`; every answer to a
  verified request is signed with the server's Ed25519 key, which every machine pins
  as `apiary_public_key`, and sent with `Cache-Control: no-store, no-transform`, while
  every `401` goes out unsigned. The refusals come in the contract's order, coded: a
  header sent twice or an instance id absent or malformed is `400` `bad_request` on every
  endpoint. Discovery names the key's node (`node_id`), its workspace (`workspaces`) and
  the server's keys (`apiary_public_key`), so its digest differs by node and workspace.
  The tests replay the contract's fixtures at the commit `.forager-contract-ref` pins,
  4d036d1, Forager's release v0.7.0.
- A workspace's id in the server contract: every workspace has one, `ws_` and 16
  characters, made when it is created. Discovery lists it as `workspaces`, the one
  workspace an access key may name, that of its node or node pool. Only the contract
  names a workspace by it: the console neither shows nor uses it.
- Gateways, a third kind of node beside the node and the node pool: `ng_` and 16
  characters, with an address (`url`: `https://`, a host
  and an optional port, nothing more, at most 2048 characters) and no instance limit. A
  gateway belongs to a workspace and may serve that workspace; it enrols with a code as a
  node does, and the enrolment answer's `node_kind` is `gateway`. Discovery for a
  gateway's key names it (`node_id`, `ng_…`) and lists no workspaces: which workspaces a
  gateway serves follows from the nodes that use it, and Qory Apiary decides at each
  registration and attach whether it may serve the run's workspace. Each node and node
  pool records a choice of gateway: direct, its workspace's default gateway, or a gateway
  it names, one that may serve its workspace, checked when the choice is saved, and
  resolved again at each run's registration (a run through a gateway, above). The choice
  can be changed. A new one given no choice starts on the default when a default
  gateway resolves for its workspace, and on direct otherwise. A workspace's first
  gateway becomes its default, and only a gateway made when no default resolves does so
  by itself, so adding a second one moves no node; a person moves the mark
  (`Apiary.Nodes.make_default_gateway/2`). A gateway is deleted only when no node names
  it, no node on the default resolves to it, and no run through it is
  live (attached and not ended) or waiting for its attach (registered for it, not
  attached, not lost or ended, and within its attach window); the refusal names those
  nodes and runs. A run's registration or attach that meets the gateway's deletion
  waits for it, and is then refused as for a deleted gateway. After a deletion no node
  moves, and when no default resolves for the workspace any more, the oldest gateway left
  becomes the default. Making, changing and deleting a gateway, and moving the mark, are
  `node.create`, `node.edit` and `node.delete` entries, as for any node. `Apiary.Gateways`
  answers whether a gateway may serve a workspace, the workspace's default gateway, where
  a node's choice leads, the workspaces a gateway may serve and the gateways a node may
  name, and `Apiary.Gateways.chosen/1` the gateway a node's choice names now, with a key
  or not. On the console, Nodes lists gateways, with their kind, Gateway, the default's
  mark, Default, and Kind's Gateway in the Filter menu.
  New gateway (`/nodes/new-gateway`) asks a name and a URL, with the URL's errors under
  its field, and opens the gateway's Access key tab as a new node's does. A gateway's
  Overview shows its URL and whether it is the default, with Make default; its Settings
  change its name and URL; its deletion is confirmed in place, and refused while nodes
  point to it or runs go through it: "Nodes use this gateway: …", the first five of the
  workspace by name, then "and N more", which counts the rest and any of other
  workspaces, and "Runs are going through this gateway: …", the first five to
  register, named by run id, then "and N more"; when both hold, one message names both,
  the runs as "Runs are going through it: …".
  New node, New node pool and a node's Settings choose its Gateway once the workspace has
  one: Default gateway, offered only while a default resolves, Direct, or a gateway by
  name; a new one starts on Default gateway when one resolves. A node's About says where
  its choice leads, and its Access key tab, command page, Key for a node and Forager file
  name the gateway its runs go through, with its URL. The command and the Forager file
  point at Qory Apiary through that gateway: the command, on its page and in the
  overview's first-run box, carries `--via` and the gateway's URL, with a line under it
  that a gateway whose certificate a private certificate authority signed needs
  `--via-ca-file`, and the Forager file's lines carry `via` and its `url`
  (`Apiary.AccessKeys.via_lines/1`), each step that points the node or node pool at Qory
  Apiary naming the gateway. A gateway relays the enrolment unchanged, from its address,
  which the enrolment's per-address limit counts for every machine behind it.
  A gateway's key enrols the gateway and registers no
  run, and its Access key tab says so. The audit log calls a
  gateway's creation Gateway. `Apiary.Nodes.count_nodes/1` counts gateways too.
- A gateway's URL has a host that is a DNS name, an IPv4 address or an IPv6 address in
  brackets, and a port of 1 to 65535 written without a leading zero. A DNS name is labels
  of letters, digits and `-`, 1 to 63 characters each, neither starting nor ending with
  `-`, the last not all digits, 253 characters at most, with an optional trailing dot.
  Any other URL is refused with the URL's error, "must be a scheme and a host, with a port
  if needed, and nothing more", or "must start with https://" for another scheme, by
  `Apiary.Nodes.Node.validate_url/1` and by the database (`nodes_url_check`).
- `gateways` is a reserved workspace slug, refused as the names of the organisation's
  pages are; a new workspace named Gateways gets the slug `gateways-2`.
- The organisation slugs `admin`, `api`, `new` and `settings`, and the workspace slugs
  `api` and `new`, are reserved as well: a slug made from a name skips them, to the first
  free one of `-2`, `-3`, …, and a workspace given one is refused.
- A gateway may live at an organisation as well as at a workspace: its row has no
  workspace, and nor have its access keys, enrolment codes and instances. It may serve
  every workspace of its organisation, and those an edition names
  (`c:Apiary.Edition.serving_organisations/1`, `c:Apiary.Edition.served_organisations/1`;
  the core's edition names none). An organisation's gateways have names unique among
  them, and at most one default. A workspace's default gateway is the one it marks;
  without one, its organisation's; without that, one of an organisation that
  serves it. `Apiary.Nodes.create_organisation_gateway/2`,
  `list_organisation_gateways/1` and `list_serving_gateways/1` make and list them, asked
  of the organisation (`node.create`, `node.read`); a gateway's changes, keys and codes
  are asked at its place. A change of an organisation's gateways takes turns with every
  change of a node's choice in a workspace it may serve, on the organisations' rows
  (`Apiary.Gateways.lock/1`, `docs/access.md`). An organisation's gateway's key is checked while its
  organisation is out of use, not marked for deletion, and acts for a run only while the
  run's workspace is in use, the gateway may serve it, and either the gateway's
  organisation is in use or the run is another organisation's. A gateway acts for a run
  only while it may serve the run's workspace, asked again at each batch, heartbeat,
  reload and repeated attach: once it may not, a batch or heartbeat, one accepted before
  and sent again included, is a signed `410` `workspace_not_served` with no digest and
  nothing of it stored, before deduplication and before a pruned run's answer, a reload the same `410` with no
  policy, and a repeated attach a signed `409` `workspace_not_served`; the run goes lost
  by liveness. A workspace's gateway's key is held to its organisation's use as any
  node's is. The console offers an
  organisation's gateways only where an organisation may have more than one workspace
  (`c:Apiary.Edition.limits/0`): with one workspace, as here, Organisation › Gateways, its
  sidebar entry and New gateway in New are not offered, and their paths are not found.
  Where they are offered, Gateways lists them, with their URL, Default and whether each is
  connected; New gateway is a form page; a gateway's page has the tabs a workspace's
  gateway has, says whose nodes can use it and which workspaces' nodes use it now,
  naming only the workspaces the reader reaches and counting the rest, and its deletion
  is confirmed in place. A workspace's Nodes lists its organisation's gateways beside the
  workspace's, each "Set for" the organisation; a node's choice groups the gateways by level; a
  gateway of another organisation is named with its organisation and linked only where
  the reader may open it. `c:ApiaryWeb.Edition.gateway_reach_sentence/2` and
  `c:ApiaryWeb.Edition.nodes_managed_by_sentence/1` let an edition word whose nodes can
  use an organisation's gateways and who manages the nodes.
- A rate limit per access key on each node, `429` `rate_limited` with `Retry-After` past
  it: the events endpoint, and a run's registration and reload, each spend a separate bucket, 50 requests a second and 100 at once, so a gateway flushing a backlog of
  events still registers a new run. Discovery is not limited.
- Limits on signing in, on each node: a log-in with a password, 5 per email address from
  one network a request comes from (an IPv4 /24 or an IPv6 /48) and then 1 a minute, 50
  per email address from all networks and then 10 a minute, and 20 per address a request
  comes from and then 1 every 3 seconds; a log-in link asked for, 3 per email address from
  one network and then 1 every 5 minutes, and 30 from all networks and then 10 every 5
  minutes, so a stranger's network does not lock an address's owner out of theirs; an
  invitation's pages and the set-up page, 20 per address a request comes from and then 1
  every 3 seconds. Every attempt counts before the address is looked up, so past a limit
  an address with an account and one without get the same answer, "Too many attempts.
  Try again in a few minutes." The address a request comes from is the one the audit
  trail records, behind the proxies `TRUSTED_PROXIES` names; an IPv6 one counts with the
  rest of its /64.
- The security policy of a workspace: a baseline and rules per repository, observe or
  enforce, locked rules, a history with a diff, and an export for a machine without a
  server. Its rules are hosts and paths; credentials are not part of it, and the run
  configuration selects none of a machine's. An edition may keep a level above it (`c:Apiary.Edition.above_workspace/1`,
  an `Apiary.Policy.Above`; the core keeps none): its denies hold everywhere, its allows
  reach every workspace and can be narrowed, never widened, it may require enforce
  (then `Apiary.Policy.set_mode/3` refuses with `:fixed`) and may allow only the hosts
  on its list; the pages list its rules first and link to where it is changed
  (`c:ApiaryWeb.Edition.above_policy_link/1`), and a change of it renders every
  workspace again (`Apiary.Policy.rerender_in/3`, an `above_changed` change in each
  workspace's history).
- Nodes and node pools, the places a workspace's runs run: a node is one permanent
  machine that runs one instance at a time, a node pool a fleet of short-lived instances
  up to its instance limit, or any number without one; the kind is fixed when one is
  made. Owners and admins add them, rename them, change a pool's limit and delete them
  (`node.create`, `node.edit`, `node.delete`, each in the audit trail). Setting a pool's
  limit, as it is made or after, is a separate action, `node.set_limit`, held as
  `node.edit` is, so an edition may keep it from some who change the rest: the node's
  Settings then show the limit disabled, and New node pool leaves it out and makes the
  pool with a limit of 1; the entry of the creation or the edit records it. Everyone in the
  workspace reads them (`node.read`). The list is at `/:org/:workspace/nodes`, with New
  node and New node pool, and each node has a page with Overview, Access key and
  Settings; a new node opens on its Access key tab.
- Access keys, one kind: a node's or a node pool's, each with one Ed25519 public key. The
  server never holds a key's secret, only its public half. A key is active from the
  moment it arrives until it is revoked. A node gets its key in one of two ways, both on its Access key tab, which
  asks owners and admins "How do you want to connect build-01?" while it holds no
  active key, with two equal options, each saying when to choose it, what happens and
  the same four facts (Key made, Secret, By hand, Needs), with one button (a node lists
  Connect with a command first, a pool Generate a key in the browser), and under Add a
  key, as two rows, once it holds one, with Configure a machine at the tab's foot for
  everyone: four steps, Qory Apiary's address and public key, the key's ID, and where
  its secret belongs. Connect with a command: Get the command makes, in one click, a
  single-use code valid for 15 minutes, and the page Connect build-01 with a command shows it,
  once, only inside the command `qory access-key enrol <server> <code>`, with
  `--replace` for a node that has or had a key, saying it moves the node to a new key,
  and the time it stops working; the machine makes its key, keeps its secret and posts the
  code with the new public key to `POST /.well-known/qory-enrolment`, which answers
  signed, and qory names the key after the machine's host name. The page turns, live,
  to "build-01 is connected." with the key's fingerprint, and says when the server's
  address is a loopback one that machines can't reach. A command not yet run shows on
  the tab as "A command is waiting to be run on build-01.", with Cancel the command….
  The code is the approval: the key it brings is active at once, and the code is
  refused unless its maker is still an owner or an admin of the workspace when it is
  redeemed. Generate a key in the browser: the browser makes the key (WebCrypto Ed25519, on a page
  served over HTTPS) and sends Qory Apiary its name and its public half alone; the page Key
  for the node then shows four numbered steps: store `QORY_ACCESS_KEY_SECRET` (`qak_`
  and the key's seed), shown once, from the browser's memory; set `QORY_ACCESS_KEY_ID`;
  set `QORY_APIARY_PUBLIC_KEY`; point the node at Qory Apiary, the Forager file's
  `gateway.server.url`. Opened again, it says the secret is gone, and offers nothing of it to
  copy. A key's card shows its
  Key ID with Copy, how it was added ("Connected with a command by …", "Generated in a
  browser by …") and where its secret is. An active key's card opens the page Forager
  file for the key: for a key connected with a command, the Forager file's `server`
  lines under `gateway:` (`url`, `access_key_id`, `apiary_public_key`), each marked as
  Qory Apiary's or this key's; for a generated key, four numbered steps: where its secret belongs, then
  `QORY_ACCESS_KEY_ID`, `QORY_APIARY_PUBLIC_KEY` and `gateway.server.url`. The server's address
  and public key are set once for the instance, the same for every organisation,
  workspace and node. A public key pasted into a node is no way to give it a key.
  Owners and admins get and cancel commands and add and revoke keys, each in the audit
  trail; a node holds at most two keys at a time, and deleting a node revokes its keys
  and cancels its commands. Enrolment is limited per address, 1 a second and 10 at
  once, and answers in the contract's order: before the code is looked at, `413`
  for a body over 8 KiB,
  `415` `unsupported_media_type` for a `Content-Type` absent or not `application/json`,
  `400` `bad_request` for a `Content-Type` or `X-Qory-Contract-Version` sent twice, `429`
  over the address's limit, `400` `unsupported_contract_version` and `400`
  `invalid_request`; then `401` for a code not accepted and `409` `key_invalid` for a key
  the key checks refuse or a proof that does not verify, all unsigned; then, signed under
  `qory-enrol-answer-ed25519-v1`, `429` over the code's limit, `409` `key_invalid`
  for a public key used before, `409` `key_limit` and `201`. Every public key received
  passes the contract's key checks, and a public key serves one access key, ever, on the
  instance. Each key's row carries an integrity code, checked before the key is trusted.
- `Apiary.AccessKeys.active_keys/1` lists a node's active keys, oldest first, and
  `active_key?/1` says whether a node holds one. `Apiary.AccessKeys.place_in_use?/2` asks
  whether a workspace and its organisation are in use, as a key's verification does.
- A node's instances: what Forager, run with the node's access key, reports itself as, a
  claim kept for display, the audit and the instance limit, never for authorisation.
  Forager names its version in `User-Agent: qory-forager/<version>`, and Qory Apiary
  records it as a new run's `forager_version` when the run registers, which its
  `run.started` then replaces, and as the last `forager_version` of the access key and of the instance
  that sent it. An instance runs while it has a run the lost-run check holds alive. The Nodes list says
  each node's state ("Running", "3 of 10 running", "Last seen", "Never seen"; a pool
  whose instances were pruned is last seen when its key was last used), with the
  views All, Running and Not running, Sort by name or last seen, and a pool's running
  instances under it; a node's Overview shows its instance or a pool's running
  instances, the starts refused at the limit, and its recent runs. Owners and admins
  clear an instance that stopped without saying so (`node.clear_instance`, audited): its
  open runs are marked lost and another instance can start at once. The runs list takes
  `node:` and has a Node column from 1300 px, and its Filter menu has Node; the run page
  says a run's node and instance. Every run records its node and the instance that
  started it, and every delivery its instance. A pool's instance limit is enforced: the
  registration of a new run from an instance beyond it is a signed `409` `instance_limit`,
  the run does not start and nothing is stored, and the node counts the starts refused.
- A workspace no run has reached opens on one box, Send your first run: Add a node (a
  node, or a node pool for a fleet that shares one key), Connect it (one command run on
  the machine, or a key generated in the browser for a CI or another system), and See
  runs here, with a panel beside it that explains the two ways, then asks "How do you
  want to connect build-01?" and makes the real command in place, shown once, while it
  waits for the machine.
  The first sign-in lands there. The overview's To review lists a node's active key
  nobody has used for 30 days, with Revoke on the node's Access key tab.
- Members at the levels owner, admin and member, and the suspension of a member. A workspace's settings list who
  reaches it and at what level under People, read there and managed in the
  organisation's People. An edition may refuse a level in an organisation, with a reason
  (`c:Apiary.Edition.level_refusal/4`, `Apiary.Access.level_refusal/4`): an invitation,
  its acceptance, a change of level and the release commands that grant and revoke an
  instance admin each refuse it, asked in the lock order inside their transaction, and
  People offers only the levels it refuses none of (`Apiary.Access.grantable_levels/1`)
  and says a refusal in the edition's words
  (`c:ApiaryWeb.Edition.level_refusal_sentence/2`). An edition locks its rows for a change
  at one point, right after the organisation rows and before any membership
  (`c:Apiary.Edition.lock_rows/1`), in every change of people and every write that must
  stay allowed. Several organisations are locked in one order,
  `Apiary.Organisations.lock_order/1`, which an edition must use whenever it locks the
  rows of more than one, and `Apiary.Organisations.lock_organisations/2`, through which
  every change that locks more than one organisation row takes them, in any mode, so
  what it holds in the end was taken in one statement, and which reads the order again
  and locks once more when Postgres refuses its lock as a deadlock.
  A test may have a stub answer some of the edition's callbacks in the test's
  processes (`Apiary.Edition.put_test_stub/1`).
- The audit trail of every change, Audit log in the organisation's sidebar
  (`/:org/audit-log`); retention of a run's events and log output, set per workspace in
  its settings under Runs (`/settings/retention` sends on there); deletion of a
  workspace or an organisation, marked first and purged after a grace period.
- An edition may add to an audit entry's details as it is written, such as how the actor
  reached the organisation (`c:Apiary.Edition.audit_details/3`), and say who made an entry
  in the Audit log's Who column (`c:ApiaryWeb.Edition.activity_actor/2`); the core adds
  nothing, and its Who column keeps the core's words.
- Retention prunes nothing of a lost run until 7 days after it was lost, however short the
  workspace's settings, so a gateway's record sent after a shorter outage is stored.
- A heartbeat counts by the time it carries, corrected by its run's clock offset, which
  the run's heartbeats alone set, within 300
  seconds and never after its arrival, so a gateway's record sent after an outage revives
  no lost run and holds no instance slot: the run stays lost until its exit arrives,
  which keeps it Lost, for good, when it says `session_lost` or `gateway_lost`, and
  otherwise sets the state it says; and
  the access key's Last heartbeat says when its heartbeats were recorded. A run is held to
  the heartbeat interval its registration stated, and found lost after three of them with
  nothing heard, 90 seconds at Forager's 30. Three limits
  stay: after an outage shorter than about 6½ minutes, a run can still look alive for a
  moment; a session's run whose heartbeats all arrive late, because the outage began
  before its first one, still comes back for a few minutes; and a run whose machine's
  clock ran more than about 6½ minutes ahead and was then set back reads lost until its
  exit arrives.
- The console's shell: a top bar that says where a page is, the organisation first, and
  switches from it (on a phone, from the drawer's head), keeping the page you're on, or
  its list where the page is one item's (the organisation's menu lists the organisations
  beside the workspaces of the one pointed at, an organisation opening in the workspace
  you last used there, and the workspace's menu the organisation's workspaces, each with
  a search), Search or jump to
  (⌘K) for pages, repositories, runs and places, New, which offers a workspace's page a
  new node and an organisation's an invitation, and a sidebar of the page's workspace,
  organisation or account, which folds to icons, with the Qory Apiary menu (docs, the
  changelog with the version, source) at its foot. A workspace's settings, an
  organisation's and yours each have a separate place with separate sections, and
  deleting a workspace, an organisation or your account is the danger
  zone at the end of its General page or Profile.
  Pages start at one left edge and use the width of the screen: lists up to 1680 px, a
  run's page all of it, forms 720 px.
  Each name in the top bar's path is cut short with an ellipsis where it does not fit; on
  a phone the page's name is cut first and its parent keeps up to 8rem, so no name
  runs over a separator or the buttons after it.
- Signing in, and a workspace's link on the organisation's Overview, lead to the first
  page of the workspace the person is shown.
- The workspace Overview's "more" link under To review goes to the page for the first
  item it leaves out: Network access for a denial, the runs for a lost or quiet run, or
  one behind the policy in force, the Policy page for a policy item and the nodes page for
  an idle key, each where the reader may read it.
- The runs list as a record read by filters, not groups: views (All, Alive, Ended badly,
  With denials) with their counts, one filter field that takes qualifiers (`repo:`,
  `state:`, `runtime:`, `host:`, `node:`, `started:>2026-09-01`, `denied:`) and free text
  over a run's id, title and target, one Filter menu, sorting, the repositories beside the
  list with their runs from 1280 px, pages of 25 to 100 with a jump to a date, and from
  1920 px a preview of the run chosen with the end of its log.
- A run can say what it is about, in `about` of its `run.started`: a kind, a title,
  subjects (each a type and a ref, with a url and a title when given) and details. A
  run's title is its `about` title; without one, the run page and its tab say "Run" and
  its short id, the lists show the short id, and the Overview its command line, else its
  short id. The runs list shows its kind and first subjects under the title; the run page
  shows them under its heading, each subject a link that opens in a new tab, and the whole
  of it in an About section of the Details rail. A `task` label is an ordinary label.
- Network access, in the sidebar's Guard beside the Policy (`/:org/:workspace/network`,
  and a tab of each run; a repository's Overview links to it narrowed to the
  repository): every destination the runs reached, what
  decided it, and Allow or Deny from its row, narrowed the same way as the runs. Its
  rows are one line each, the denied number the one red, with Allow and Deny as icons on
  hover, a copy icon by the host, and host suggestions in its query field. The policy's
  host rules are its Network access section, which links back to it. The paths
  `/:org/:workspace/connections` and a run's `…/connections` send on to it.
- A connection the wall refused says so in words on the run page and on Network access:
  "Forager refuses a host that is neither a name nor an address in canonical form, in
  either mode." and "The wall refuses link-local addresses and the machine's addresses,
  in either mode."; in a table, its tooltip says what refused it. The rule form's error
  for an address written with a port, a path or brackets says the wall refuses link-local
  addresses whatever the policy says, and the machine's addresses unless the policy
  allows that host by name.
- A connection whose host is longer than 255 bytes keeps the host's first 252 bytes, cut
  on a character boundary, followed by "…", and no rule can be made from it. It shows so
  on the connection's row, in the run's timeline, on the Overview and in the list of what
  enforce would deny. The Overview and the Policy pages offer no Allow for a destination
  no rule can change, the wall's refusals and a host no rule can name; the row still
  shows, and still counts.
- A connection's host is isolated where a page shows it, so a right-to-left character in
  it reorders nothing around it; a tooltip or a label holds it as plain text.
- The policy's rules on the same list pattern, however long the list grows: views (All,
  Allowed, Denied, Locked) with their counts, "Find a host" with `seen:`, `paths:` and
  `by:` as tokens, one Filter menu and Sort, and pages of 50, every choice in the address;
  Add rule is the one primary button of the Network access section's header. A repository's Policy tab is its effective
  policy on that list, each rule with its source: the repository's rules first, changed there; the
  workspace's read there and changed on the workspace's page, which their menu leads to;
  what is not in force struck through, saying why. Its mode is a card above the tabs:
  the mode in force, a badge that says whose it is, and Change mode, which offers Follow
  with the workspace's name, Observe or Enforce.
- The rules on the Policy pages, and the rule form's words of a rule, name who made each
  rule by their account, as History does, whether or not that person is a member of the
  organisation; "Former member" is for a deleted account.
- A policy page asked to edit the paths of an id that is no rule's stays on its list, with
  "This workspace has no such rule." for an id that could be a rule's.
- A host rule is added and changed on a page, New rule
  (`/:org/:workspace/policy/rules/new`, a repository's `…/-/policy/rules/new`) and Edit
  rule (`…/policy/rules/:id/edit`), from Add rule, a row's Edit and the top bar's New
  (Network access rule). The page asks what runs should do first, Allow or Deny, each
  saying what it does; then Host and Paths, each with its help; and reads the rule back
  under "What this rule does" as it is typed. An error is said under its field with its
  repair as a link, and Add rule, never off, moves to the first field at fault. A pasted
  list of hosts is added one at a time. A save goes back to the list as it was left, the
  new rule marked. A declared host's Allow with paths… opens the page with the host
  filled in. `ApiaryWeb.PolicyComponents.rule_form/1` draws the form; `rule_list/1` takes
  the section's header (`title`, `count`, `add_path`, `edit_path`), and
  `rule_composer/1` and `rule_list/1`'s `composer` slot stay for callers that have not
  moved. On a page with the form, a Remove that `ApiaryWeb.PolicyLive.Common` answers gives
  the focus to Add rule, never to a composer the page does not draw.
- The rule form and its reading also serve a level above the workspace, for an edition
  that keeps one: `rule_form/1` and `ApiaryWeb.PolicyLive.Reading.host_rule/2` take the
  scope `:organisation`, whose button reads Add rule and whose sentences say "for every
  workspace", and `ApiaryWeb.PolicyLive.Common.mount/3` takes `scope` and `may_change`,
  who may change the page's rules. Where only that level allows a host, Network access and
  To review lead to its New rule page with the host filled in (`new_rule_path` of
  `c:ApiaryWeb.Edition.above_policy_link/1`).
- An edition's sentence of who may lock, unlock or change a locked rule
  (`c:ApiaryWeb.Edition.who_may_sentence/2` with `:"security_policy.lock"`) shows after
  the sentence that says what is locked, at each place that says it: a locked rule's lock,
  the rule form, a target's path refusal, the lock's tip in a target's list of what
  enforce would deny, the refusal to change or remove a locked rule, a connection's Allow
  or Deny panel and the workspace overview. The Lock confirm keeps the core's words, and
  the core's edition gives no such sentence.
- Every form answers a field that is wrong under it, in the page's words, and never with
  the browser's built-in bubble: the log-in form says an address cannot be one before it
  sends a link, and still says the same of an address with an account and one without.
- The features an instance has, switched at launch (`QORY_FEATURES`), and the
  documentation every instance serves at `/docs`: the guides and the release notes, and
  the module reference on an instance with every feature. An opt-in feature is on only when
  the list names it: `all`, `all-…`, and a value that is not set or empty leave it off.
- `APIARY_ENCRYPTION_SECRET`, required, 32 bytes: the integrity codes of stored rows are
  keyed from it.
- `APIARY_SIGNING_SECRET`, required, a separate 32 bytes, never derived from
  `APIARY_ENCRYPTION_SECRET`: the seed of the Ed25519 key the server signs its answers
  to gateways with. The boot refuses it when it is missing, of another length, the same
  as `APIARY_ENCRYPTION_SECRET`, one of the contract's published fixture seeds, or the
  development or test seed this repository publishes. Every machine pins its public key, so changing
  or losing it means pinning every machine again.
- The two 32-byte keys, `APIARY_ENCRYPTION_SECRET` and `APIARY_SIGNING_SECRET`, in hex
  too (64 characters, either case), beside base64 (44 characters): both decode to the same
  bytes, and the boot compares the bytes.
- A key variable left blank counts as not set: a blank `SECRET_KEY_BASE` or
  `APIARY_ENCRYPTION_SECRET` stops the boot as missing, unless the keys file holds it.
- The key check at boot. The instance records, at its first boot, a check value of
  `APIARY_ENCRYPTION_SECRET`, which tells nothing of it, and its signing key's
  fingerprint, and a later boot with another of either stops with a message that says
  which, where it served before with no access key verifying or every machine refusing its
  answers. `APIARY_ACCEPT_SIGNING_FINGERPRINT`, set to the fingerprint the refusal names,
  makes a new signing key the instance's on purpose at the next boot; any other value
  changes nothing, and it never accepts another `APIARY_ENCRYPTION_SECRET`.
  `Apiary.Release.accept_signing_key/0` does the same in a one-off container.
- The image, `ghcr.io/qoryai/apiary`, from the `Dockerfile`: CI builds it on every pull
  request and push, for `linux/amd64` and `linux/arm64`, and publishes nothing; only a
  release publishes it, tagged `X.Y.Z`, `X.Y` and `latest`, without the `v`. It carries the
  commit it was built from as the label `org.opencontainers.image.revision`, and
  `GET /health` reports it as `revision`, `null` in an image built without one, beside
  `version`, which its `503` has too. It writes no `erl_crash.dump`
  (`ERL_CRASH_DUMP_BYTES=0`), so a boot that stops leaves no copy of the release's memory,
  secrets included, on the container's disk. Its base is Debian: the release and CI build
  it on qoryai's digest-pinned copies in `ghcr.io/qoryai/ci-images` of
  `public.ecr.aws/docker/library` (Amazon's public copy of Docker's official images) and
  of the Elixir build image, and CI pulls the Postgres, nginx and Docker images it runs
  from the same copies; the end to end job's SMTP sink, Mailpit, comes from `ghcr.io`.
- Pre-release images: `.github/workflows/prerelease.yml`, run by hand only, from the
  Actions tab or by pushing a commit to the branch `prerelease`, never on a push to any
  other branch or a schedule, builds a branch, tag or commit as a release's image is
  built and publishes it to `ghcr.io/qoryai/apiary-prerelease` alone, a private package, as
  `sha-<7>` and, for `next`, as `next`; the Test image field, under For testing only in
  the AWS template's test copy, runs such an image in place of the image the Edition and
  Version pick.
- `compose.yaml`: the published image, as `.env` names it
  in `APIARY_VERSION` (and `APIARY_IMAGE`), Postgres 18 in the profile `postgres`, which
  `.env.example` turns on, and the server, published on `127.0.0.1:4100` alone.
  `.env.example` holds no secret, and no `POSTGRES_PASSWORD`. CI runs it as a person
  does: the install, a restart, the upgrade from the base commit's image, the path from a
  checkout, and an external Postgres over TLS.
- The AWS template, `deploy/aws/apiary.yaml`: Qory Apiary on ECS Fargate behind an
  Application Load Balancer, with RDS for PostgreSQL 18 and its keys in Secrets Manager,
  installed from the AWS console's form and upgraded with its Update, with no command. A
  release attaches its release copy as `apiary.yaml`, with the test parts left out and the
  template's version written in (`scripts/aws-template-release.py --copy release --version
  X.Y.Z`). The stack finds the version to install when it is created or updated: with
  `VersionOverride` empty, the newest release of the edition, the highest `X.Y.Z` tag of
  its image (`ghcr.io/qoryai/apiary` for Qory Apiary Community), never `latest`; with a
  version typed, exactly that one. The task runs that image pinned by its digest, so
  only a stack create or update changes what runs. An update with
  `VersionOverride` empty looks up the newest release again, except one that changes only
  the download key, which is not among the lookup's values; when nothing else changes,
  something new under "Look for a newer release" (`LookForNewerRelease`) makes it look. A
  version older than the one the stack runs is refused, typed or found: within the edition
  by its `X.Y.Z`, and on a change of edition by its `X.Y` alone. So is a release of a
  newer minor than the template: a new minor needs that minor's `apiary.yaml`. The test
  copy, the repository's template or one written with `--copy test`, keeps the Test image
  field, which skips the lookup, and is never published. The form asks for the edition;
  a download key, for an edition that needs one, which the stack keeps as a separate
  secret, deleted with the stack; and the domain, with a Route 53 hosted zone, or without
  one, the stack then making the certificate and waiting for its validation record. Rules
  refuse an edition that needs a download key without one, and an edition built for
  X86_64 alone on ARM64, and, in the test copy, a test image without the download key.
  Under Recovery, `AcceptSigningKey` is passed as `APIARY_ACCEPT_SIGNING_FINGERPRINT`, and
  `DatabaseDeletionProtection` sets the database's deletion protection: a function of the
  stack turns it on once the service is first healthy, so a create that fails
  before then rolls back whole, and an Update with No turns it off before a delete. Under
  Advanced, `ErlangOptions`, empty by default, is passed as `ELIXIR_ERL_OPTIONS` only when
  set: extra options for the Erlang runtime when Qory Apiary starts. The
  stack sets its stack policy itself, refusing any update that would replace or delete the
  database or a key's secret: an EventBridge rule sends this stack's status changes to a
  function of the stack's, which sets the policy once the create completes, and again
  once each update completes or rolls back, as CloudFormation refuses a stack policy while
  the stack is in progress. The four secrets are kept when the stack is
  deleted, each named after the stack and the whole UUID of its stack ID, so they do not
  block a new stack of the same name, which has a different stack ID, and the database leaves
  a final snapshot. The log groups, the task's and those of the stack's three functions,
  are kept too, when the stack is deleted and when a create rolls back, their events for
  30 days, under names made from the stack ID in the same way. The outputs are the
  address, the load balancer's DNS name, the edition, the version the stack runs and its
  image, by its digest, the key secrets' ARNs (their names, on a stack given the keys of a
  deleted one), and links into the console: the logs, the set-up link's line in
  them, the service, the key secrets and the database snapshots. CI lints the template
  with cfn-lint, and the two copies the release script writes, the release copy and the
  test copy; runs the script's tests, and the version lookup's against a stubbed registry;
  checks that the release copy holds no test part and no test wording, comments included,
  and is the test copy without the test parts; checks that the version lookup's role may
  read the download key's secret, describe the stack and write its log group, nothing else,
  and that the task runs the image the lookup found; and checks the stack
  policy and the rule, function, permission and role that set it, and that nothing sets
  it from inside the stack's create or update, that no output is a command, which
  secrets and log groups the stack keeps and that their names use the stack ID's UUID,
  the mappings' keys, that every value compared with the edition is one the form allows,
  and that the template and every copy are ASCII alone, as the AWS console shows any
  other character as "?".
- The keys made at first start: the one-shot service `keys` runs `bin/keys`, which
  generates `SECRET_KEY_BASE`, `APIARY_ENCRYPTION_SECRET`, `APIARY_SIGNING_SECRET` and
  `DATABASE_PASSWORD` into `/var/lib/apiary/keys/apiary.env` in the volume `keys`, keeps
  what the file holds, skips what the environment sets, and prints no value. The release
  reads the file where the environment does not set a name; the environment always wins.
- `DATABASE_URL` takes libpq's `sslmode`, `disable`, `require` or `verify-full`, and
  `sslrootcert`, a file or `system`, as managed Postgres services print them:
  `verify-full` checks the server's certificate and host name, `require` encrypts without
  checking and says so at boot, and any other `sslmode` stops the boot. `DATABASE_PASSWORD`
  is the password when the URL has none.
- A `Content-Security-Policy` on every page of the console, the storybook and the
  documentation: only the console's scripts run, and a script injected into a page,
  inline, in an `on…=` attribute or as a `javascript:` address, is refused by the
  browser. A reverse proxy must pass the header on, neither stripping nor replacing it.
- A feature can have parts, which an edition may hide from a person apart from the rest
  of the feature (`Apiary.Features.parts/0`, `c:Apiary.Edition.hidden/1`), and an action
  may belong to one (`part:`). The first is the run's Terminal (`:"observability.terminal"`),
  which `run.read_log` belongs to: hidden from a person, it hides the run's whole log from
  them, the Terminal tab, `/runs/:run_id/terminal`, the log's address with every stream and
  the download, the ⋯ menu's Raw log and Download log and the runs list's preview of the
  last lines, and the sentences on session events name no terminal. The terminal's size on
  the run's Details asks whether the person may read the log (`run.read_log`), as the
  Terminal tab does.
- Workspace settings leave out the size of the log a retention pass deleted for a reader
  the run's Terminal is hidden from.
- The runs list's preview shows a run's last log lines, and its Full log link, only to a
  reader who may read the log (`run.read_log`), as the run page's Terminal tab does.
- A feature part can belong to no feature; the nodes, node pools, access keys and gateways
  are the part `nodes`, which an edition may hide from a person while nodes keep working.
- What a node is served follows the instance's features alone (`QORY_FEATURES`): a run's
  registration, events, attach, outcome and reload, and its run configuration, whatever a
  level above the workspace shows. Below the instance a feature is shown or hidden, never
  switched off: an edition says what a person is not shown in an organisation
  (`c:Apiary.Edition.hidden/1`, the core's answer: nothing), and a feature is hidden from
  a person when a feature it needs is hidden. A hidden feature's pages, menu entries and
  actions are not found for that person, and still work in full for nodes, rendering and
  the instance's jobs. `Apiary.Features.on?/1` says what is on, and
  `Apiary.Features.visible?/2` what a person is shown.
- An edition may give other words for the invitation's description, a level's hint on
  People (`c:ApiaryWeb.Edition.people_sentence/3`) and the empty Gateways page
  (`c:ApiaryWeb.Edition.gateway_reach_sentence/2`, `:empty`); the core edition keeps
  today's.

[Unreleased]: https://github.com/qoryai/apiary/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/qoryai/apiary/releases/tag/v0.1.0
