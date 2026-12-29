defmodule Apiary.WorkItems.Moves do
  # Moves holds what a person does to a workspace's work items, each in one transaction
  # with its event, its run of the queue, its feed entry and its entry in the audit trail:
  # taking a ticket in, taking it in again, undoing a take in and closing; what
  # a member gives Explore: answering a run's questions, confirming a run's proposal,
  # changed or not, and running Explore again; and people's comments on the Thread,
  # writing one and deleting one.
  # `Apiary.WorkItems` names each function and what it answers; this module says how.
  #
  # ## Who may
  #
  # Each asks `Apiary.Access.authorize/3` first, inside its transaction: a take in and a
  # take in again `work_item.take_in` of the scope's workspace, where the work item will
  # be; an undo and a close `work_item.undo` and `work_item.close` of the work item, which
  # must be in the scope's workspace; an answer, a review comment, a reply to one and a
  # send of the review comments, a confirmation and a run of Explore again
  # `work_item.answer`, `work_item.review_comment` (the three of the review comments),
  # `work_item.confirm` and `work_item.explore_again` of the work item, likewise, asked
  # of the work item before its lock and again once it is locked; a comment
  # `work_item.comment` of
  # the work item, and a comment's deletion `work_item.comment_delete` of the comment, which
  # its author may take too while they may still comment (`Apiary.Access`). Each
  # writes its entry in the trail with the change (`Apiary.Audit.record/6`), about the work
  # item: a take in again with `details` `again: true`.
  #
  # ## What a take in reads
  #
  # A take in, a take in again and a test's take in hold the table of machine types
  # (`Apiary.MachineTypes.hold/0`) before they lock a row, as a save of a process does
  # (`Apiary.Processes.save/4`): a key change takes the table first, so a take in waits for
  # it and then reads the current version after it, and places its work item and run on
  # the key after. Neither waits on a row the other holds while it waits.
  #
  # The ticket is named by the id Qory Apiary gives its record (`tk_…`). It is taken in
  # only while it is in the Backlog of the scope's workspace: its connection connected,
  # its collection live and assigned to that workspace, the record not disconnected; else
  # `:not_found`. A collection assigned there that is not linked, its Backlog switch off or
  # with no items, it or its adapter (`Apiary.Adapters.Collection.linked?/1`), is
  # `:not_linked`. A ticket closed at its source is `:ticket_closed`. The take in starts
  # Explore, which reads every destination of the workspace, so the work item has no
  # target; confirming its proposal sets its targets
  # (`Apiary.WorkItems.WorkItemTarget.confirmed/2`). Its owner is the person the page names, the one taking it in
  # unless named, who must act in the workspace
  # (`Apiary.Organisations.list_workspace_members/1`), else `:owner`. With the workflow
  # model, a take in where the first stage of the current process version has no workflow
  # is `{:no_workflow, stage_name}` (`Apiary.Stages.take_in_version/1`). The take in
  # enters the version that check read.
  # The page gives the owner and the first instruction under atom keys or their strings.
  # Its first instruction is the one the page gives, empty for none, within the bounds of
  # `Apiary.WorkItems.WorkItem.take_in_changeset/2`, else the changeset.
  #
  # ## A comment at take in
  #
  # A take in and a take in again may have a comment, `comment`, under its atom key or
  # its string. Its line breaks become line feeds and it is trimmed; none, or a blank
  # one, is no comment. A comment with a character a text of several lines may not have
  # (`Apiary.Names.validate_characters/3`) is a changeset with the error on `:comment`;
  # one of more than 65,000 characters (`Apiary.Sources.Comment.max_member_body/0`) is
  # `:comment_too_long`. Both are checked after every other refusal, and before anything
  # is written. The comment is a comment on the ticket's record
  # (`Apiary.Sources.Comment.member_changeset/3`), written in the take in's transaction
  # after its feed entry: by the person, under the name members see for them, in the
  # state `Apiary.Sources.Comment.first_state/1` returns for the source: `:posting` for a
  # source that takes comments, `:kept` for any other. The ticket's comments show it, and
  # Explore's input has it. A comment `:posting` gets a `comment` entry in the adapter's
  # feed right after it is written, after the take in's `taken_in` entry, for the adapter
  # to post it on the item (`Apiary.Adapters.Feed`).
  #
  # ## The order of the locks
  #
  # Every move takes its locks in the order the core keeps for everything that holds more
  # than one of them (`Apiary.Adapters.Collections` names it in full): the ticket's
  # connection `FOR SHARE`, so no listing's part, item or end of it runs meanwhile; the
  # ticket's collection `FOR SHARE`, so no assign, move, Backlog switch or end changes its
  # link meanwhile, its adapter's `items` read after it; then the work item `FOR UPDATE`;
  # then, only right after the work item, the workspace's counter of numbers
  # (`Apiary.WorkItems.Number`), for a new work item or one that moves; then, for a new one
  # alone, the lock on its number in the organisation, under which its place is named
  # (`Apiary.WorkItems.PlaceName`); then the runs of the queue (`Apiary.Dispatches`); then
  # the adapter's feed counter (`Apiary.Adapters.Feed`); then, last, the target's counter
  # of run numbers: raised for a work item that moves (`Apiary.Runs.Number.raise_past/2`),
  # then taken by the take in's first run, which a take in queues as its last step, as its
  # run record takes the next number (`Apiary.Dispatches.Queued`). A comment at take in,
  # written after the feed counter, locks the ticket's record `FOR KEY SHARE` through its
  # key; a write of the record's comments (`Apiary.Sources.Ingest`) locks the record `FOR
  # UPDATE` and waits on none of the locks above. An undo and a close take no
  # connection or collection: the work item, then its runs. An answer, a confirmation and
  # a run of Explore again take the work item alone, then queue through
  # `Apiary.Dispatches.queue_next/3`, which takes the work item again, in the same
  # transaction, before it reads the runs; they lock no run, as a run that ended stays
  # ended and a new run is only written under the work item's lock. A comment takes the
  # work item alone; a comment's deletion the work item, then the comment, `FOR UPDATE`,
  # right after it. No workspace row is locked: an assign holds
  # its workspace `FOR SHARE` before the collections, and a move must never wait on it
  # holding a collection. No collection or target is locked after a work item.
  #
  # ## Take in
  #
  # A first take in finds no work item of the ticket in the organisation, by its adapter
  # and its ref, live or not. It makes one, `:exploring`, numbered next in the workspace,
  # take in 1, taken in by the person now, with its `:taken_in` event (`data`
  # `{"take_in": 1, "before": null}`), queues its first run (`Apiary.Dispatches.queue/3`),
  # and tells the adapter `taken_in` (`Apiary.Adapters.Feed`). A work item of the ticket
  # that exists, in any workspace and any state, is `{:error, {:taken, work_item}}`; so is
  # a take in that loses the race to another: the unique index on (`organisation_id`,
  # `adapter_id`, `external_ref`) refuses the second, which rolls back, and the winner is
  # read once it has. The work item comes as the person sees it
  # (`Apiary.WorkItems.as_seen/2`): one of another workspace by its state alone, as the
  # Backlog shows it; a take in again's `{:taken, work_item}` too.
  #
  # ## Take in a test
  #
  # A take in of a test (`take_in_test/2`) is asked as a take in is, `work_item.take_in` of
  # the scope's workspace, and reads no ticket, connection, collection or target. It makes
  # a test work item of the line the person typed
  # (`Apiary.WorkItems.WorkItem.test_changeset/2`), `:exploring`, owned by the person,
  # numbered next in the workspace, take in 1, with its `:taken_in` event, as a first take
  # in has, its first run queued (`Apiary.Dispatches.queue/3`), and its entry in the trail,
  # `details` `test: true`. No adapter is told, as none is behind it. A line the changeset
  # refuses is the changeset. With the workflow model, a first stage with no workflow is
  # refused before anything is written, `{:no_workflow, stage_name}`, as for a take in.
  #
  # A workspace has one live test work item at most, and a run's end leaves it live. So a
  # take in of a test first holds the live one, if there is one, `FOR UPDATE`, then its
  # runs `FOR UPDATE`, by id: while one of them is claimed or is handed over, a machine
  # holds it, and it is `:test_running`; otherwise it closes that one, as the person,
  # through the one close (`Apiary.WorkItems.close_locked/3`), which ends the runs that
  # still wait (`end_cause: :closed`), with its entry in the trail, as a close writes it,
  # then makes the new one: a test whose run no machine took is tried again at once. A
  # take in of a test that commits meanwhile is refused by the index on live test work
  # items, `:test_running` too. It locks the workspace's counter of numbers right after
  # the new work item, then the runs of the queue. An undo and a close work on
  # a test work item as on any other, and tell no adapter and no Backlog, as it has no
  # ticket.
  #
  # ## Take in again
  #
  # A take in again finds the work item of the ticket by that key: none is `:not_taken`,
  # a live one `{:error, {:taken, work_item}}`, and so is a finished one whose ticket has
  # not reopened (`Apiary.WorkItems.Finished`), which stays taken in. Any other ended one,
  # closed or undone, becomes `:exploring` again, its take in counted one more, pointed at
  # the ticket's
  # current record and its connection, with the ticket's title and address and its
  # collection's title as they are now, and the owner, the first instruction, who took it
  # in and when of this take in. It keeps its targets from its last confirmation, except
  # on a move to another workspace, which drops them, and refuses no ticket for its
  # target. A work item of another workspace moves to the
  # scope's, numbered next there; its old number is never given again, and its runs stay
  # in the workspace they were queued in. Its `:taken_in` event keeps how it had ended,
  # `before` (its state, when and by whom it ended, who had taken it in and when, its
  # owner and its target), for an undo. Its first run is queued, run 1 of the new count.
  # The adapter is told `taken_in` only for one that had ended undone, whose label came
  # off; a closed one kept its label, and nothing is sent.
  #
  # ## Take in a change request
  #
  # A take in of a change request (`take_in_change_request/3`) is asked as a take in is,
  # `work_item.take_in` of the scope's workspace. The change request is named by its
  # public id (`cr_…`): a row that an adapter saw and no run opened, of the scope's
  # organisation. It is refused before anything is written:
  #
  #   * `:not_open`: the row is gone, closed or accepted, has no address, or is no longer
  #     in the workspace's list (`Apiary.ChangeRequests.open_in_workspace_query/1`), or
  #     its collection has no live record on a connected connection;
  #   * `{:taken, number}`: a work item was taken in from it, live, or done with its last
  #     stage (`Apiary.WorkItems.Finished.finished?/1`), `number` its number; nil for one
  #     of another workspace, in any state;
  #   * `:unwritable`: it has no `write_path`, or its `write_path` is its collection's
  #     default ref (`Apiary.Dispatches.WritableChanges.writes_default_ref?/1`);
  #   * `:no_target`, `:target_invalid`: the collection's target, as the workspace's
  #     domain checks it (`Apiary.Lingo.Domain.check_target/2`);
  #   * `:no_start_stage`: the workflow model is off, or no stage of the current process
  #     version after the first has a workflow (`Apiary.Stages.start_stages/1`);
  #     `:not_start_stage`: there is no process for a start run
  #     (`Apiary.Stages.start_entry/1`), and the page's `stage` is not one of those
  #     stages.
  #
  # The page's first instruction is checked as a take in's. Nothing else the page sends is
  # read: the title, the address, the text and the comment come from the row.
  #
  # It makes a work item of the change request (`source_change_request_id`), `:exploring`,
  # numbered next, take in 1; or a work item of the workspace taken in from it that a
  # member closed, or whose take in was undone, comes back, its take in counted one more,
  # its event keeping how it had ended, `before`, for an undo, and its earlier start
  # cleared. The newest open comment on the change request goes with it
  # (`source_comment`, `source_comment_author`, `source_comment_at`), and the comment's
  # record counts as handled (`handled_at`). Then its `:taken_in` event, its entry in the
  # trail, its change description (`Apiary.Artifacts.ChangeDescription.store/1`), and,
  # last, its start: the start run of its process (`Apiary.Stages.start_run/3`),
  # else the stage the person picked (`Apiary.Stages.start_at/4`). No adapter is told.
  #
  # Locks: the connection and the collection `FOR SHARE`; the row is read in the
  # workspace's list with no lock, so a row of another workspace's list holds nothing of
  # that workspace; then a work item taken in from the row `FOR UPDATE`, then the row `FOR
  # UPDATE`, as `Apiary.ChangeRequests` orders a work item before a seen row; with no work
  # item, the row, then the new work item, the counter of numbers and the runs. Two take
  # ins of one row: the second waits on the row or on its work item, then finds the work
  # item taken in. The unique index on the source is the backstop. Once it commits, the
  # workspaces of the row and of the work item are told
  # (`Apiary.ChangeRequests.broadcast/1`), the workspace's queue, and the work item's
  # pages of a new change description: a refusal after the push rolls it back, and no page
  # hears of it. The file it kept in the store stays, under its content's key: the store
  # has no way to drop a kept file, and the same content at the next take in uses it.
  #
  # ## Undo
  #
  # An undo works on a live work item while no claim holds a run of its take in
  # (`Apiary.Dispatches.cancel_for_undo/1`, `{:error, :claimed}` otherwise), and ends its
  # waiting runs. A first take in becomes `:undone`, and the adapter is told `undone`. A
  # take in again goes back to how it had ended, from its event's `before`: closed with
  # when and by whom, and its owner, its target, who had taken it in and its place in
  # its process (version, stage, state, round and entries), and
  # nothing is sent, as the label stayed; one that had ended undone becomes `:undone`
  # again, and the adapter is told `undone`, as its take in again put the label back on.
  # The links of a work item that becomes undone, to change requests, are removed
  # (`Apiary.ChangeRequests.Matching.unlink/1`).
  # A work item moved by its take in again stays in the workspace it moved to, with its
  # new number, and gets no place in a process: the place it had is of the old one. An
  # event written before the place was kept leaves the place as it is. The first instruction stays the one of the take in undone: it is given to
  # no run until a take in again gives a new one.
  #
  # ## Close
  #
  # A close works on a live work item, whatever its runs (`Apiary.WorkItems.close_locked/3`).
  # Its event records the stage Explore was at (`"stage"`, `"explore"`, `"confirm"` or
  # `"shape"`, `Apiary.WorkItems.Explore.stage/1`), and nothing is sent, as the label stays.
  #
  # ## What a member gives Explore
  #
  # Each works on a live work item whose take in is still the one the page read
  # (`take_in` of the work item it is given), and on the latest run of that take in, by
  # its `attempt`, which the page names: another take in or another latest run is
  # `:stale`. Where Explore stands is read under the work item's lock
  # (`Apiary.WorkItems.Explore.current/2`): a run not ended, or one that reads as running,
  # is `:running`; at the run limit, `:used_up`; anywhere else than the step's place,
  # `:not_waiting`. A newest version of the questions or the review comments whose file
  # cannot be read, or a store that cannot keep the member's version, is
  # `:store_unavailable`, and nothing is written. Each writes its event and its entry in
  # the trail, and marks the work item changed (`updated_at`); none sends a feed entry, as
  # the label stays.
  #
  #   * An answer (`answer/4`) works where the latest run's questions wait. It answers one
  #     or more open questions of the work item's newest questions, and only questions
  #     that a run of the take in asked at the stage the work item is in, by the run's
  #     `stage_id` (`Apiary.Explore.Questions.open_in_take_in/2`). The answers come by
  #     position (`Apiary.WorkItems.Proposal.check_answers/2`, else `{:invalid, errors}`,
  #     by position, or `{:invalid, :form}`). A form may give the answers by question id
  #     instead, a list (`Apiary.WorkItems.Proposal.check_answers_by_id/2`, else
  #     `{:invalid, errors}`, by id, or `{:invalid, :form}`), where an answer may have an
  #     option and a note together. An answer by id to a question left open in an earlier
  #     take in, or to an open or decided question of another stage's runs, returns
  #     `{:invalid, %{id => :not_open}}`, as for a question that is not open. It writes a
  #     new version of the questions, by the member, with those answers
  #     (`Apiary.Explore.Questions.answer/4`): an option's title as the answer's
  #     `option`, the member's text as its `note` with `option` null; the others
  #     stay open. It queues the take in's next run at any count of runs: at the run limit
  #     the next run's `attempt` and `of` are one more each
  #     (`Apiary.Dispatches.queue_next/3`). Its event, `:answered`, has the take in, the
  #     attempt answered, the count, the ids of the questions answered (`"questions"`) and
  #     the number of the version of the questions it wrote (`"questions_version"`).
  #   * `review_comment/4` writes one review comment and queues no run. No page calls
  #     it: Explore's tab writes a comment with `another_round/4`, and tests call it to
  #     set up a work item. It works wherever no run is running and the take in has a
  #     proposal: where its questions wait, where its proposal waits, and after a run
  #     that gave no result, was lost, reached its time limit or was cancelled. It asks
  #     `work_item.review_comment` (`Apiary.Access`, else `:not_approver`), which only
  #     the approvers of the stage the work item is in have, where the stage lists them,
  #     and checks the text (`Apiary.WorkItems.Proposal.check_comment/1`, else
  #     `{:invalid, %{comment: error}}`, or `{:invalid, :form}`). It writes a new version
  #     of the review comments, by the scope's person, with the review comment, open, on
  #     the newest version of the take in's proposal
  #     (`Apiary.WorkItems.Explore.proposal_version/3`,
  #     `Apiary.Explore.ReviewComments.comment/5`); with none, `:not_waiting`. Its event,
  #     `:answered`, has the take in, the attempt of the latest run, the count, 1,
  #     `"comment"` true and the review comment's id (`"review_comment"`).
  #   * A reply and a send work at the gate of a stage after Explore's too
  #     (`Apiary.WorkItems.Explore.member_view/2`). An answer and a send work wherever the
  #     stage waits for answers, after a confirmation too.
  #   * A reply to a review comment (`reply/5`) works under the same rule: it adds the
  #     member's reply to the review comment, which opens it again
  #     (`Apiary.Explore.ReviewComments.reply/5`). An id the review comments do not have,
  #     or the id of a review comment of another stage or of an earlier take in, is
  #     `:not_found`: a reply goes only to a review comment on a version that a run of the
  #     take in at the stage of Run another round pushed
  #     (`Apiary.WorkItems.Explore.versions/3`), or on the round of such a run, open or
  #     closed. It queues no run. Its event,
  #     `:answered`, has what a review comment's has, and `"reply"`, the reply's position
  #     among the review comment's replies, from 1.
  #   * The open review comments go to the next run with the answers (`answer/4`), which
  #     queues it, or with `send_review_comments/3`. No page calls
  #     `send_review_comments/3`: Explore's tab sends them with `another_round/4`, and
  #     tests call it to set up a work item. Where the latest run's questions or its
  #     proposal wait, for a scope among the stage's approvers, with at least one review
  #     comment open on a version of the take in (else `:not_waiting`; one left open in
  #     an earlier take in does not count), it queues the take in's next run as an
  #     answer does, at any count of runs. It writes
  #     nothing to the questions, whose open questions stay open. Its event, `:answered`,
  #     has the take in, the attempt, the count and the ids of the open review comments
  #     (`"review_comments"`).
  #   * Run another round (`another_round/4`) sends, in one move, what a member drafted
  #     where the latest run's questions or its proposal wait: the answers
  #     to the open questions (only where the questions wait) and to the decided questions
  #     of the take in, as an answer by question id gives them, and comments, each on its
  #     place in an output or on the whole round, written as review comments are, open, in
  #     one version of them. It queues the take in's next run, once, at any count of runs; that
  #     run reads the answers, the comments and every other open review comment, as it
  #     reads them after an answer. It asks `work_item.answer` where answers are given,
  #     and `work_item.review_comment` for a comment, or where nothing else is given, for
  #     the open review comments alone (else `:not_approver`). With the workflow model
  #     on, an answer, a send of the review comments, Run another round and Explore
  #     again ask `gate.approve` too where the round resolves an open escalation, or runs
  #     a stage after Explore's again from its gate, and are `:not_waiting` from
  #     Explore's proposal while a later stage waits for its inputs or its workflow
  #     (`Apiary.Stages.member_round/4`, called by `Apiary.WorkItems`). A round with no answer
  #     left, once the answers that repeat a decision's option are dropped, counts as a
  #     round with no answers. With no answer, no comment and no review comment open on a
  #     proposal of the take in, it is `:not_waiting`. An answer to a decided question
  #     changes the run's decision: the question becomes answered and keeps its
  #     `decision`. An answer that is the decision's option again, with no note, changes
  #     nothing and is not written (`Apiary.Explore.Questions.same_as_decision?/3`);
  #     `answer/4` with only such answers is `:not_waiting`. Its event, `:answered`, has
  #     the take in, the attempt and the count, and: with answers, the ids of the
  #     questions answered (`"questions"`) and the number of the version of the questions it
  #     wrote (`"questions_version"`); with comments, their ids (`"round_comments"`), each a
  #     note with an id, and the stage they are on (`"stage_id"`); and without answers, what a
  #     send of the review comments has, the comments among them. Unanswered questions stay
  #     open. An event of before has one comment on the whole round, `"review_comment"`, with
  #     `"round_comment"` true (`Apiary.Explore.Given`).
  #   * Send (`Apiary.WorkItems.Feedback.send_all/5`) runs another round. At the gate of a
  #     stage after Explore's it is Request changes that starts the run, and `with_changes/6`
  #     writes the answers, the comments, the event and the entry in the trail.
  #   * Run another round works at the stage the work item is in. It reads where that
  #     stage stands (`Apiary.WorkItems.Explore.member_view/2`), and opens where Explore's
  #     opens: the stage waits for answers, its proposal waits, or a stage after Explore's
  #     waits at its gate. An escalated stage takes the escalation's Run another round
  #     (`Apiary.Stages`), at Explore as at any other stage. The answers, the decided
  #     questions and the open review comments are those of the runs of the take in at
  #     that stage, by the run's `stage_id`, Explore's where its proposal waits. An answer
  #     to another stage's question returns `{:error, {:invalid, %{id => :not_open}}}`, as
  #     for a question that is not open. At Explore the open review comments are those on
  #     a proposal or on a version of another type that Explore lists as an output. A
  #     comment on the whole round has `on: {"run": N}`, N the number of the newest run of the take in at that stage, at
  #     Explore as at a later stage; a review comment on one output keeps `on` an artifact
  #     version. A round comment left
  #     open goes with the next round at the stage of its run. The run it queues is the
  #     stage's next run (`Apiary.Stages.next_run/2`), with that stage and its workflow.
  #   * Today's form for a comment on the proposal (`answer/4` with a text, where the
  #     latest run's proposal waits) writes the review comment and sends the review
  #     comments, in one move: one event, as a review comment's, and the next run queued.
  #     It asks `work_item.answer`, then `work_item.review_comment` once it finds the
  #     proposal waiting.
  #   * A confirmation (`confirm/4`) works where the latest run's proposal waits, for a
  #     member among the approvers of the stage the work item is in, where the stage lists
  #     them (`work_item.confirm`, `Apiary.Access`, else `:not_approver`), and, with the
  #     workflow model on, while the stage is not escalated (else `:not_waiting`). It
  #     keeps the proposal's version (`Apiary.WorkItems.Confirmation`); the work item is
  #     then ready for Shape. Its event, `:confirmed`, has the take in and the attempt.
  #   * A run of Explore again (`explore_again/3`) works after a run that gave no result,
  #     was lost, reached its time limit or was cancelled, while a run is left: it queues
  #     the take in's next run.
  #     Its event, `:explore_again`, has the take in and the attempt of the new run.
  #
  # ## People's comments
  #
  # A comment (`comment/3`) is written on a work item in any state, live or ended, by the
  # scope's person, now, with its body as `Apiary.WorkItems.Comment.changeset/2` holds it,
  # else the changeset. It marks the work item changed (`updated_at`). Its entry in the
  # trail names the comment by its public id (`details` `comment_id`), never its text.
  #
  # A comment's deletion (`delete_comment/2`) names the comment by its public id (`cm_…`),
  # of the scope's workspace, whatever the state of its work item; else `:not_found`. One
  # already deleted is `:deleted`. Its body goes, and it keeps who deleted it and when, so
  # the Thread keeps a line in its place. The work item is not marked changed. Its entry
  # names the comment and its author (`details` `comment_id`, `author_id`).
  #
  # Neither writes an event of the work item or a feed entry: the comment is a line of the
  # Thread by itself.
  #
  # ## What is told
  #
  # Once the transaction commits, each workspace whose Backlog shows the ticket is sent
  # `{:tickets_changed, ids}` on the Backlog's topic (`Apiary.Sources.Topic`), and the
  # workspace the work item is in, and the one it moved from, `{:work_items_changed, ids}`
  # on its work items' topic (`Apiary.WorkItems.topic/1`): public ids only. A close also
  # tells the workspaces whose queue changed (`Apiary.Dispatches.broadcast/1`). A comment
  # and its deletion tell the work items' topic alone: the Backlog shows no comment. A
  # move that `Apiary.WorkItems` runs inside the stage runner's transaction
  # (`Apiary.Stages.member_round/4`) is told again once that transaction commits
  # (`tell/1`).
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  import Ecto.Query, warn: false

  alias Apiary.{Access, Audit, Dispatches, MachineTypes, Names, Organisations, PublicId}
  alias Apiary.{Processes, Repo, Stages, WorkItems}
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.{Collection, Connection, Feed}
  alias Apiary.ChangeRequests
  alias Apiary.ChangeRequests.Matching
  alias Apiary.Artifacts.ChangeDescription
  alias Apiary.Dispatches.WritableChanges
  alias Apiary.Facts.Fact
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.Number, as: RunNumber
  alias Apiary.Runs.{Run, Target}
  alias Apiary.Sources.{Item, Topic}
  alias Apiary.Sources.Comment, as: SourceComment
  alias Apiary.Explore.{Questions, ReviewComments}
  alias Apiary.WorkItems.{Comment, Confirmation, Explore, Finished, Number, PlaceName, Proposal}
  alias Apiary.WorkItems.{State, WorkItem, WorkItemTarget}
  alias Apiary.WorkItems.WorkItemEvent

  @typedoc "Why a take in, or a take in again, is refused."
  @type take_in_refusal ::
          :not_found
          | :forbidden
          | :not_linked
          | :ticket_closed
          | :no_target
          | :target_invalid
          | :owner
          | :not_taken
          | :comment_too_long
          | :store_unavailable
          | {:no_workflow, String.t()}
          | {:taken, WorkItem.t()}
          | Ecto.Changeset.t()

  @typedoc """
  What the page sends with a take in: the owner, the first instruction and a comment on the
  ticket, under atom keys or their strings.
  """
  @type take_in_attrs :: %{
          optional(:owner_id | String.t()) => Ecto.UUID.t(),
          optional(:first_instruction | String.t()) => String.t(),
          optional(:comment | String.t()) => String.t()
        }

  ## Take in

  # What a caller does in the take in's transaction: `before`, before it locks anything,
  # and `made`, with the new work item, once its first run is queued. A refusal of either
  # is the take in's, and nothing is written.
  @typedoc false
  @type take_in_steps :: %{
          before: (-> :ok | {:error, term}),
          made: (WorkItem.t() -> {:ok, WorkItem.t()} | {:error, term})
        }

  @no_steps %{before: &__MODULE__.nothing_before/0, made: &__MODULE__.as_made/1}

  @doc false
  @spec nothing_before() :: :ok
  def nothing_before, do: :ok

  @doc false
  @spec as_made(WorkItem.t()) :: {:ok, WorkItem.t()}
  def as_made(%WorkItem{} = work_item), do: {:ok, work_item}

  @doc false
  @spec take_in(Scope.t(), String.t(), take_in_attrs, take_in_steps) ::
          {:ok, WorkItem.t()} | {:error, take_in_refusal | term}
  def take_in(%Scope{} = scope, item_id, attrs, steps \\ @no_steps) when is_map(attrs) do
    result =
      Repo.transact(fn ->
        with :ok <- steps.before.(),
             {:ok, workspace} <- workspace(scope),
             :ok <- Access.authorize(scope, :"work_item.take_in", workspace),
             :ok <- MachineTypes.hold(),
             {:ok, ticket} <- hold_ticket(scope, workspace, item_id),
             :ok <- none_yet(scope, ticket),
             :ok <- open(ticket),
             {:ok, version} <- Apiary.Stages.take_in_version(workspace),
             {:ok, owner_id} <- owner(scope, attrs),
             {:ok, comment} <- take_in_comment(attrs),
             {:ok, {work_item, told}} <-
               make(scope, workspace, ticket, owner_id, attrs, comment, version),
             {:ok, work_item} <- steps.made.(work_item) do
          {:ok, {work_item, told}}
        end
      end)

    case result do
      {:ok, {work_item, told}} ->
        tell_told(told)
        :ok = Matching.after_take_in(work_item)
        {:ok, work_item}

      {:error, {:raced, ticket}} ->
        {:error, {:taken, WorkItems.as_seen(scope, by_key(ticket, false))}}

      {:error, _refusal} = refused ->
        refused
    end
  end

  # A new work item of the ticket, its event, its first run, its feed entry and its entry
  # in the trail.
  defp make(scope, workspace, ticket, owner_id, attrs, comment, version) do
    %{item: item, collection: collection, adapter: adapter} = ticket
    now = DateTime.utc_now()

    changeset =
      %WorkItem{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        state: :exploring,
        taken_in_by_id: scope.user.id,
        taken_in_at: now
      }
      |> WorkItem.take_in_changeset(%{
        connection_id: collection.connection_id,
        adapter_id: collection.adapter_id,
        item_id: item.id,
        external_ref: item.external_ref,
        url: item.url,
        title: item.title,
        collection_title: collection.title,
        owner_id: owner_id,
        first_instruction: instruction(attrs)
      })

    with {:ok, changeset} <- valid(changeset),
         {:ok, work_item} <- insert(changeset, workspace, ticket),
         :ok <- event(work_item, :taken_in, scope, now, %{"take_in" => 1, "before" => nil}),
         {:ok, _seq} <- feed(adapter, work_item, "taken_in"),
         :ok <- write_comment(scope, ticket, comment, now),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.take_in", work_item, %{
             after: %{state: :exploring},
             details: %{"take_in" => 1}
           }),
         {:ok, _run} <- Dispatches.queue(work_item, 1, version) do
      {:ok,
       {work_item,
        %{
          work_items: [{work_item.workspace_id, work_item.public_id}],
          tickets: [{collection.workspace_id, item.public_id}],
          queues: [work_item.workspace_id]
        }}}
    end
  end

  # The number is taken once the changeset holds, right after the work item it numbers:
  # one refused gives none back, as none was taken.
  defp insert(changeset, workspace, ticket) do
    changeset
    |> numbered(workspace)
    |> PublicId.Insert.insert()
    |> case do
      {:ok, work_item} ->
        {:ok, work_item}

      {:error, %Ecto.Changeset{errors: errors} = refused} ->
        case errors[:external_ref] do
          {_message, opts} when is_list(opts) ->
            if opts[:constraint] == :unique,
              do: {:error, {:raced, ticket}},
              else: {:error, refused}

          nil ->
            {:error, refused}
        end
    end
  end

  # The new work item's number, then the name of its place, which has the number and the
  # title (`Apiary.WorkItems.PlaceName`).
  defp numbered(changeset, workspace) do
    number = Number.next(workspace)
    title = Ecto.Changeset.get_field(changeset, :title)

    Ecto.Changeset.change(changeset,
      number: number,
      place_name: PlaceName.next(workspace, number, title)
    )
  end

  ## Take in a test

  @doc false
  @spec take_in_test(Scope.t(), term) ::
          {:ok, WorkItem.t()}
          | {:error,
             :not_found
             | :forbidden
             | :test_running
             | {:no_workflow, String.t()}
             | Ecto.Changeset.t()}
  def take_in_test(%Scope{} = scope, line) do
    result =
      Repo.transact(fn ->
        with {:ok, workspace} <- workspace(scope),
             :ok <- Access.authorize(scope, :"work_item.take_in", workspace),
             :ok <- MachineTypes.hold(),
             {:ok, version} <- Apiary.Stages.take_in_version(workspace),
             {:ok, closed} <- close_last_test(scope, workspace),
             {:ok, {work_item, told}} <- make_test(scope, workspace, line, version) do
          {:ok, {work_item, with_closed(told, closed)}}
        end
      end)

    finish(result)
  end

  # A new test work item of the line, its event, its first run and its entry in the trail.
  defp make_test(scope, workspace, line, version) do
    now = DateTime.utc_now()

    changeset =
      %WorkItem{
        organisation_id: workspace.organisation_id,
        workspace_id: workspace.id,
        state: :exploring,
        taken_in_by_id: scope.user.id,
        taken_in_at: now
      }
      |> WorkItem.test_changeset(%{title: line, owner_id: scope.user.id})

    with {:ok, changeset} <- valid(changeset),
         {:ok, work_item} <- insert_test(changeset, workspace),
         :ok <- event(work_item, :taken_in, scope, now, %{"take_in" => 1, "before" => nil}),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.take_in", work_item, %{
             after: %{state: :exploring},
             details: %{"take_in" => 1, "test" => true}
           }),
         {:ok, _run} <- Dispatches.queue(work_item, 1, version) do
      {:ok,
       {work_item,
        %{
          work_items: [{work_item.workspace_id, work_item.public_id}],
          tickets: [],
          queues: [work_item.workspace_id]
        }}}
    end
  end

  # The workspace's live test work item, held `FOR UPDATE`, closed by the person once no
  # machine holds a run of it, which ends the runs that still wait (`end_cause: :closed`,
  # `WorkItems.close_locked/3`): `{:ok, {closed, workspace_ids}}`, the workspaces whose
  # queue changed, or `{:ok, nil}` for none; `:test_running` while a run of it is claimed
  # or handed over.
  defp close_last_test(scope, %Workspace{id: workspace_id, organisation_id: organisation_id}) do
    live =
      Repo.one(
        from w in WorkItem,
          where: w.organisation_id == ^organisation_id and w.workspace_id == ^workspace_id,
          where: w.test and w.state == :exploring,
          lock: "FOR UPDATE"
      )

    case live do
      nil ->
        {:ok, nil}

      %WorkItem{} = held ->
        with :ok <- test_ended(held),
             :ok <- Access.authorize(scope, :"work_item.close", held),
             {:ok, workspace_ids} <-
               WorkItems.close_locked([held], {:person, scope.user.id}, DateTime.utc_now()),
             closed = Stages.at_row(Repo.get!(WorkItem, held.id)),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.close", closed, %{
                 before: %{state: held.state},
                 after: %{state: closed.state}
               }) do
          {:ok, {closed, workspace_ids}}
        end
    end
  end

  # No run of the test work item's take in is claimed or handed over. Its runs that wait,
  # are claimed or are handed over are held `FOR UPDATE`, by id, as `no_run/1` holds them,
  # and their state is read under that lock: a claim that took one first is seen claimed,
  # and a claim after skips the held ones (`FOR UPDATE SKIP LOCKED`), then finds them
  # ended by the close.
  defp test_ended(%WorkItem{id: id, take_in: take_in}) do
    states =
      Repo.all(
        from r in DispatchRun,
          where: r.work_item_id == ^id and r.take_in == ^take_in,
          where: fragment("? IN ('waiting', 'claimed', 'handed_over')", r.state),
          order_by: r.id,
          lock: "FOR UPDATE",
          select: r.state
      )

    if Enum.all?(states, &(&1 == :waiting)), do: :ok, else: {:error, :test_running}
  end

  defp with_closed(told, nil), do: told

  defp with_closed(told, {closed, workspace_ids}) do
    told
    |> Map.update!(:work_items, &[{closed.workspace_id, closed.public_id} | &1])
    |> Map.put(:queues, workspace_ids)
  end

  # The number is taken once the changeset holds, as for a first take in.
  defp insert_test(changeset, workspace) do
    changeset
    |> numbered(workspace)
    |> PublicId.Insert.insert()
    |> case do
      {:ok, work_item} ->
        {:ok, work_item}

      {:error, %Ecto.Changeset{errors: errors} = refused} ->
        case errors[:test] do
          {_message, opts} when is_list(opts) ->
            if opts[:constraint] == :unique,
              do: {:error, :test_running},
              else: {:error, refused}

          nil ->
            {:error, refused}
        end
    end
  end

  ## Take in again

  @doc false
  @spec take_in_again(Scope.t(), String.t(), take_in_attrs) ::
          {:ok, WorkItem.t()} | {:error, take_in_refusal}
  def take_in_again(%Scope{} = scope, item_id, attrs) when is_map(attrs) do
    result =
      Repo.transact(fn ->
        with {:ok, workspace} <- workspace(scope),
             :ok <- Access.authorize(scope, :"work_item.take_in", workspace),
             :ok <- MachineTypes.hold(),
             {:ok, ticket} <- hold_ticket(scope, workspace, item_id),
             {:ok, ended} <- ended(scope, ticket),
             :ok <- open(ticket),
             :ok <- not_finished(scope, ended, ticket),
             {:ok, version} <- Apiary.Stages.take_in_version(workspace),
             {:ok, owner_id} <- owner(scope, attrs),
             {:ok, comment} <- take_in_comment(attrs) do
          again(scope, workspace, ended, ticket, owner_id, attrs, comment, version)
        end
      end)

    case result do
      {:ok, {work_item, told}} ->
        tell_told(told)
        :ok = Matching.after_take_in(work_item)
        {:ok, work_item}

      {:error, _refusal} = refused ->
        refused
    end
  end

  # The ended work item of the ticket, held `FOR UPDATE`: `:not_taken` for none, and
  # `{:taken, work_item}` for a live one, as the person sees it (`Apiary.WorkItems.as_seen/2`).
  defp ended(scope, ticket) do
    case by_key(ticket, true) do
      nil ->
        {:error, :not_taken}

      %WorkItem{state: state} = work_item ->
        if State.next(state, :take_in_again) == {:ok, :exploring},
          do: {:ok, work_item},
          else: {:error, {:taken, WorkItems.as_seen(scope, work_item)}}
    end
  end

  # A finished work item stays taken in until its ticket reopens, as the person sees it
  # (`Apiary.WorkItems.as_seen/2`).
  defp not_finished(scope, ended, %{item: item}) do
    if Finished.finished?(ended, item),
      do: {:error, {:taken, WorkItems.as_seen(scope, ended)}},
      else: :ok
  end

  defp again(scope, workspace, ended, ticket, owner_id, attrs, comment, version) do
    %{item: item, collection: collection, adapter: adapter} = ticket
    now = DateTime.utc_now()
    take_in = ended.take_in + 1

    changeset =
      ended
      |> WorkItem.take_in_again_changeset(%{
        connection_id: collection.connection_id,
        item_id: item.id,
        url: item.url,
        title: item.title,
        collection_title: collection.title,
        owner_id: owner_id,
        first_instruction: instruction(attrs)
      })
      |> Ecto.Changeset.change(
        state: :exploring,
        closed_at: nil,
        closed_by_id: nil,
        taken_in_by_id: scope.user.id,
        taken_in_at: now
      )

    with {:ok, changeset} <- valid(changeset),
         {:ok, first} <- drop_targets(ended, workspace),
         {:ok, work_item} <- changeset |> move(ended, workspace) |> Repo.update(),
         :ok <- keep_target(work_item, first),
         :ok <- left_process(ended, work_item),
         :ok <-
           event(work_item, :taken_in, scope, now, %{
             "take_in" => take_in,
             "before" => before(ended)
           }),
         {:ok, _seq} <- feed_if(ended.state == :undone, adapter, work_item, "taken_in"),
         :ok <- write_comment(scope, ticket, comment, now),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.take_in", work_item, %{
             before: %{state: ended.state},
             after: %{state: :exploring},
             details: %{"again" => true, "take_in" => take_in}
           }),
         :ok <- raise_run_numbers(ended, workspace),
         {:ok, _run} <- Dispatches.queue(work_item, take_in, version) do
      {:ok,
       {work_item,
        %{
          work_items:
            Enum.uniq([
              {work_item.workspace_id, work_item.public_id},
              {ended.workspace_id, work_item.public_id}
            ]),
          tickets: [{collection.workspace_id, item.public_id}],
          queues: [work_item.workspace_id]
        }}}
    end
  end

  # A work item of another workspace moves to the scope's, numbered next there, right
  # after the work item is held. It leaves its place in the other workspace's process:
  # it runs under the current version of the scope's workspace
  # (`Apiary.Processes.version_for/1`).
  defp move(changeset, %WorkItem{workspace_id: workspace_id}, %Workspace{id: workspace_id}),
    do: changeset

  defp move(changeset, _ended, %Workspace{} = workspace),
    do:
      Ecto.Changeset.change(changeset,
        workspace_id: workspace.id,
        number: Number.next(workspace),
        stage_id: nil,
        stage_state: nil,
        stage_round: nil,
        stage_entry: nil,
        loop_entry: nil,
        stage_workflow: nil
      )

  # A work item that moves to another workspace leaves its targets, which are targets of
  # the workspace it leaves (`Apiary.WorkItems.WorkItemTarget`): `{:ok, first}`, its first
  # target with why, nil for none, which it keeps in the workspace it moves to
  # (`keep_target/2`). Its target columns stay as they are.
  defp drop_targets(%WorkItem{workspace_id: workspace_id}, %Workspace{id: workspace_id}),
    do: {:ok, nil}

  defp drop_targets(%WorkItem{id: id}, %Workspace{}) do
    first =
      Repo.one(
        from w in WorkItemTarget,
          join: t in Target,
          on: t.id == w.target_id,
          where: w.work_item_id == ^id,
          order_by: w.position,
          limit: 1,
          select: {t, w.why}
      )

    {_count, _rows} = Repo.delete_all(from t in WorkItemTarget, where: t.work_item_id == ^id)
    {:ok, first}
  end

  # The first target of a work item that moved is its one target in its new workspace,
  # made there where that workspace has none (`Apiary.Runs.Target.id_of/3`), so its runs
  # there run in it.
  defp keep_target(_work_item, nil), do: :ok

  defp keep_target(%WorkItem{} = work_item, {%Target{} = target, why}) do
    id =
      Target.id_of(
        work_item.organisation_id,
        work_item.workspace_id,
        Map.take(target, [:adapter_id, :collection_external_ref, :system, :path])
      )

    {:ok, _work_item} = WorkItemTarget.set(work_item, [{%Target{id: id}, why}])
    :ok
  end

  # A work item that moved to another workspace is in no process of it until its take in
  # enters one (`Apiary.Stages.process_row!/2`).
  defp left_process(%WorkItem{workspace_id: workspace_id}, %WorkItem{workspace_id: workspace_id}),
    do: :ok

  defp left_process(_ended, %WorkItem{} = work_item),
    do: Stages.process_row!(work_item.id, nil)

  # The last step of a move: the next run of the work item takes a number above each run
  # it has in other workspaces (`Apiary.Runs.Number.raise_past/2`).
  defp raise_run_numbers(%WorkItem{workspace_id: workspace_id}, %Workspace{id: workspace_id}),
    do: :ok

  defp raise_run_numbers(%WorkItem{id: id}, %Workspace{} = workspace),
    do: RunNumber.raise_past(workspace, id)

  # How `work_item` had ended, for the undo of the take in again that leaves it: its
  # place in its workspace's process among the rest.
  defp before(%WorkItem{} = work_item) do
    {at, by_id} =
      case work_item.state do
        :closed -> {work_item.closed_at, work_item.closed_by_id}
        :undone -> {nil, nil}
      end

    %{
      "state" => Atom.to_string(work_item.state),
      "at" => at && DateTime.to_iso8601(at),
      "by_id" => by_id,
      "taken_in_by_id" => work_item.taken_in_by_id,
      "taken_in_at" => DateTime.to_iso8601(work_item.taken_in_at),
      "owner_id" => work_item.owner_id,
      "target_collection_external_ref" => work_item.target_collection_external_ref,
      "target_system" => work_item.target_system,
      "target_path" => work_item.target_path,
      "workspace_id" => work_item.workspace_id,
      "stage_id" => work_item.stage_id,
      "stage_state" => work_item.stage_state && Atom.to_string(work_item.stage_state),
      "stage_round" => work_item.stage_round,
      "stage_entry" => work_item.stage_entry,
      "loop_entry" => work_item.loop_entry,
      "stage_workflow" => work_item.stage_workflow
    }
  end

  ## Take in a change request

  @typedoc """
  Why a take in of a change request is refused: the person may not take one in; the
  change request is no longer open in the workspace's list; it is taken in already, as
  the work item with that number in the scope's workspace, nil for one of another
  workspace; a run could not write to it; the process has no stage to start at, or the
  stage given is not one; its target; the artifact store; or the changeset.
  """
  @type change_request_refusal ::
          :forbidden
          | :not_open
          | {:taken, pos_integer | nil}
          | :unwritable
          | :no_start_stage
          | :not_start_stage
          | :no_target
          | :target_invalid
          | :store_unavailable
          | Ecto.Changeset.t()

  @typedoc """
  What the Take in page sends: the first instruction and the stage to start at, its id,
  under atom keys or their strings.
  """
  @type change_request_attrs :: %{
          optional(:first_instruction | String.t()) => String.t(),
          optional(:stage | String.t()) => String.t()
        }

  @doc false
  @spec take_in_change_request(Scope.t(), String.t(), change_request_attrs) ::
          {:ok, WorkItem.t()} | {:error, change_request_refusal}
  def take_in_change_request(%Scope{} = scope, id, attrs) when is_binary(id) and is_map(attrs) do
    result =
      Repo.transact(fn ->
        with true <- Apiary.Stages.on?() || {:error, :no_start_stage},
             {:ok, workspace} <- workspace(scope),
             :ok <- Access.authorize(scope, :"work_item.take_in", workspace),
             :ok <- MachineTypes.hold(),
             {:ok, place} <- hold_place(scope, id),
             :ok <- listed(workspace, place.row),
             {:ok, ended} <- source_item(workspace, place.row),
             {:ok, row} <- hold_row(workspace, place.row),
             {:ok, ended} <- source_item_again(workspace, row, ended),
             :ok <- writable(row),
             {:ok, target} <- source_target(workspace, place.collection),
             {:ok, version, start} <- start(workspace, attrs),
             {:ok, comment} <- source_comment(row) do
          source_take_in(scope, workspace, ended, place, row, target, attrs, comment)
          |> started(version, start)
        end
      end)

    case result do
      {:ok, {work_item, row, pushed}} ->
        :ok = ChangeRequests.broadcast(row)
        Dispatches.broadcast([work_item.workspace_id])
        if pushed, do: :ok = Apiary.Artifacts.broadcast_pushed(work_item, pushed)
        {:ok, work_item}

      {:error, {:raced, row}} ->
        case source_of(row) do
          %WorkItem{} = work_item -> {:error, taken(work_item, scope.workspace)}
          nil -> {:error, {:taken, nil}}
        end

      {:error, _refusal} = refused ->
        refused
    end
  end

  # The seen change request `id` of the scope's organisation, read with no lock, and the
  # live collection of its place, on a connected connection: the connection, then the
  # collection, held `FOR SHARE` (the moduledoc). `:not_open` for none.
  defp hold_place(%Scope{organisation: %Organisation{id: organisation_id}}, id) do
    with true <- PublicId.valid?(ChangeRequests.ChangeRequest.prefix(), id),
         %ChangeRequests.ChangeRequest{} = row <-
           Repo.one(
             from c in ChangeRequests.ChangeRequest,
               where: c.public_id == ^id and c.organisation_id == ^organisation_id,
               where: c.origin == :seen
           ),
         %Collection{} = found <-
           Repo.one(
             from s in Collection,
               where: s.organisation_id == ^organisation_id and s.adapter_id == ^row.adapter_id,
               where: s.external_ref == ^row.collection and is_nil(s.ended_at)
           ),
         %Connection{} <-
           Repo.one(
             from k in Connection,
               where: k.id == ^found.connection_id and k.state == :connected,
               where: is_nil(k.ended_at),
               lock: "FOR SHARE"
           ),
         %Collection{ended_at: nil} = collection <-
           Repo.one(from s in Collection, where: s.id == ^found.id, lock: "FOR SHARE") do
      {:ok, %{row: row, collection: collection}}
    else
      _gone -> {:error, :not_open}
    end
  end

  # The work item taken in from `row`, held `FOR UPDATE` before the row: `{:ok, nil}` for
  # none, `{:ok, work_item}` for one of the workspace that a take in again brings back,
  # closed or undone and not finished, else `{:taken, number}` (`taken/2`).
  defp source_item(workspace, row) do
    case source_of(row, true) do
      nil ->
        {:ok, nil}

      %WorkItem{} = work_item ->
        if again?(work_item, workspace),
          do: {:ok, work_item},
          else: {:error, taken(work_item, workspace)}
    end
  end

  # Once the row is held, a take in that found no work item reads again: one that another
  # take in made meanwhile, which held the row first, is taken.
  defp source_item_again(workspace, row, nil) do
    case source_of(row, false) do
      nil -> {:ok, nil}
      %WorkItem{} = work_item -> {:error, taken(work_item, workspace)}
    end
  end

  defp source_item_again(_workspace, _row, %WorkItem{} = ended), do: {:ok, ended}

  defp source_of(row, lock? \\ false) do
    query = from w in WorkItem, where: w.source_change_request_id == ^row.id
    Stages.at_row(Repo.one(if lock?, do: lock(query, "FOR UPDATE"), else: query))
  end

  # A take in again brings back a work item of the workspace that a member closed, or
  # whose take in was undone; one whose last stage is done stays taken in
  # (`Apiary.WorkItems.Finished.finished?/1`).
  defp again?(%WorkItem{workspace_id: workspace_id, state: state} = work_item, %Workspace{
         id: workspace_id
       }),
       do:
         State.next(state, :take_in_again) == {:ok, :exploring} and
           not Finished.finished?(work_item)

  defp again?(_work_item, _workspace), do: false

  defp taken(%WorkItem{workspace_id: id, number: number}, %Workspace{id: id}),
    do: {:taken, number}

  defp taken(_elsewhere, _workspace), do: {:taken, nil}

  # The row held `FOR UPDATE`, read again under its lock: open, with an address, and still
  # in the workspace's list (`Apiary.ChangeRequests.open_in_workspace_query/1`); else
  # `:not_open`.
  defp hold_row(workspace, %ChangeRequests.ChangeRequest{id: id}) do
    held =
      Repo.one(
        from c in ChangeRequests.ChangeRequest,
          where: c.id == ^id,
          lock: "FOR UPDATE",
          select_merge: %{body: c.body}
      )

    if held && listed(workspace, held) == :ok, do: {:ok, held}, else: {:error, :not_open}
  end

  # Whether the row is open, with an address, in the workspace's list
  # (`Apiary.ChangeRequests.open_in_workspace_query/1`): read with no lock before the work
  # item taken in from it is held, so a row of another workspace's list is `:not_open`,
  # and that workspace's work item is not held; read again under the row's lock.
  defp listed(workspace, %ChangeRequests.ChangeRequest{id: id}) do
    listed? =
      Repo.exists?(
        from c in ChangeRequests.open_in_workspace_query(workspace.id),
          where: c.id == ^id and c.origin == :seen and not is_nil(c.url)
      )

    if listed?, do: :ok, else: {:error, :not_open}
  end

  # A run of the work item pushes to the change request's `write_path`, never to its
  # collection's default ref (`Apiary.Dispatches.WritableChanges.writes_default_ref?/1`).
  defp writable(%ChangeRequests.ChangeRequest{write_path: nil}), do: {:error, :unwritable}

  defp writable(row),
    do: if(WritableChanges.writes_default_ref?(row), do: {:error, :unwritable}, else: :ok)

  # The work item's target: its collection's, as the workspace's domain allows it.
  defp source_target(workspace, %Collection{} = collection) do
    target =
      if is_binary(collection.target_collection_external_ref),
        do: target_of(collection, collection)

    with :ok <- Domain.check_target(workspace, target), do: {:ok, target}
  end

  # Where the work starts, read before anything is written: the process of a start run
  # (`Apiary.Stages.start_entry/1`), else the stage the person picked, one of
  # `Apiary.Stages.start_stages/1`.
  defp start(workspace, attrs) do
    version = Apiary.Stages.start_version(workspace)
    stages = Apiary.Stages.start_stages(version)
    stage = attr(attrs, :stage)

    cond do
      stages == [] -> {:error, :no_start_stage}
      Apiary.Stages.start_entry(workspace) -> {:ok, version, :run}
      is_binary(stage) and stage in stages -> {:ok, version, {:at, stage}}
      true -> {:error, :not_start_stage}
    end
  end

  # The newest open comment on the change request, which goes with the work item as its
  # comment, nil for none. Its record then counts as handled.
  defp source_comment(row) do
    {:ok,
     Repo.one(
       from f in Fact,
         where: f.change_request_id == ^row.id and f.state == :open,
         where: f.kind == "change.review_commented" and not is_nil(f.comment_text),
         order_by: [desc: f.reported_at, desc: f.id],
         limit: 1
     )}
  end

  # A new work item of the change request, or the ended one back, with its event, its
  # comment, its entry in the trail and its change description.
  defp source_take_in(scope, workspace, ended, place, row, target, attrs, comment) do
    now = DateTime.utc_now()
    take_in = if ended, do: ended.take_in + 1, else: 1

    fields = %{
      connection_id: place.collection.connection_id,
      adapter_id: row.adapter_id,
      source_change_request_id: row.id,
      url: row.url,
      title: row.title,
      collection_title: row.path || place.collection.title || row.collection,
      target_collection_external_ref: target && target.collection_external_ref,
      target_system: target && target.system,
      target_path: target && target.path,
      owner_id: scope.user.id,
      first_instruction: instruction(attrs)
    }

    taken_in = [
      state: :exploring,
      taken_in_by_id: scope.user.id,
      taken_in_at: now,
      source_comment: comment && comment.comment_text,
      source_comment_author: comment && comment.comment_author_name,
      source_comment_at: comment && comment.reported_at
    ]

    with {:ok, work_item} <- write_source_item(ended, workspace, fields, taken_in, row),
         :ok <-
           event(work_item, :taken_in, scope, now, %{
             "take_in" => take_in,
             "before" => ended && before(ended)
           }),
         :ok <- handled(comment, now),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.take_in", work_item, audited(ended, take_in)),
         {:ok, version, new} <- ChangeDescription.store(work_item) do
      {:ok, {work_item, row, if(new, do: version)}}
    end
  end

  defp write_source_item(nil, workspace, fields, taken_in, row) do
    %WorkItem{organisation_id: workspace.organisation_id, workspace_id: workspace.id}
    |> WorkItem.source_change_request_changeset(fields)
    |> Ecto.Changeset.change(taken_in)
    |> valid()
    |> case do
      {:ok, changeset} -> insert_source(changeset, workspace, row)
      refused -> refused
    end
  end

  # The take in again clears the stage that the take in before it started at.
  defp write_source_item(%WorkItem{} = ended, _workspace, fields, taken_in, _row) do
    ended
    |> WorkItem.take_in_again_changeset(fields)
    |> Ecto.Changeset.change(
      taken_in ++
        [closed_at: nil, closed_by_id: nil, start_stage_id: nil, start_reason: nil]
    )
    |> valid()
    |> case do
      {:ok, changeset} -> Repo.update(changeset)
      refused -> refused
    end
  end

  # The number is taken once the changeset holds. The row's lock keeps a second take in
  # out; the unique index on the source is the backstop.
  defp insert_source(changeset, workspace, row) do
    changeset
    |> numbered(workspace)
    |> PublicId.Insert.insert()
    |> case do
      {:ok, work_item} ->
        {:ok, work_item}

      {:error, %Ecto.Changeset{errors: errors} = refused} ->
        case errors[:source_change_request_id] do
          {_message, opts} when is_list(opts) ->
            if opts[:constraint] == :unique,
              do: {:error, {:raced, row}},
              else: {:error, refused}

          nil ->
            {:error, refused}
        end
    end
  end

  defp handled(nil, _now), do: :ok

  defp handled(%Fact{id: id}, now) do
    {1, _rows} = Repo.update_all(from(f in Fact, where: f.id == ^id), set: [handled_at: now])
    :ok
  end

  defp audited(nil, 1), do: %{after: %{state: :exploring}, details: %{"take_in" => 1}}

  defp audited(%WorkItem{state: state}, take_in),
    do: %{
      before: %{state: state},
      after: %{state: :exploring},
      details: %{"again" => true, "take_in" => take_in}
    }

  # The start, last: the start run of its process, or the stage the person picked
  # (`Apiary.Stages.start_run/3`, `Apiary.Stages.start_at/4`).
  defp started({:ok, {work_item, row, pushed}}, version, :run) do
    case Apiary.Stages.start_run(work_item.id, work_item.take_in, version) do
      {:ok, _run} -> {:ok, {Stages.at_row(Repo.get!(WorkItem, work_item.id)), row, pushed}}
      {:error, :no_entry} -> {:error, :not_start_stage}
      {:error, _refusal} = refused -> refused
    end
  end

  defp started({:ok, {work_item, row, pushed}}, version, {:at, stage_id}) do
    with {:ok, _started} <-
           Apiary.Stages.start_at(work_item.id, work_item.take_in, version, stage_id),
         do: {:ok, {Stages.at_row(Repo.get!(WorkItem, work_item.id)), row, pushed}}
  end

  defp started({:error, _refusal} = refused, _version, _start), do: refused

  ## Undo

  @doc false
  @spec undo(Scope.t(), WorkItem.t()) ::
          {:ok, WorkItem.t()} | {:error, :not_found | :forbidden | :not_live | :claimed}
  def undo(%Scope{} = scope, %WorkItem{} = work_item) do
    result =
      Repo.transact(fn ->
        with {:ok, held} <- hold(scope, :"work_item.undo", work_item),
             :ok <- live(held),
             :ok <- Dispatches.cancel_for_undo(held) do
          undone(scope, held)
        end
      end)

    # The runs the undo ended while they waited have run records (`Apiary.Dispatches.Queued`):
    # the workspace's queue is told once the undo commits, so the Runs list reads them again.
    with {:ok, work_item} <- finish(result) do
      Dispatches.broadcast([work_item.workspace_id])
      {:ok, work_item}
    end
  end

  defp undone(scope, held) do
    now = DateTime.utc_now()
    before = before_of(held)
    {:ok, state} = State.next(:exploring, :undo, before && before.state)

    # The undone take in's start at a later stage goes with it (`Apiary.Stages.start_at/4`).
    unpicked = [start_stage_id: nil, start_reason: nil]

    changes =
      unpicked ++
        case before do
          %{state: :closed} ->
            [state: state, closed_at: before.at, closed_by_id: before.by_id] ++
              taken_in_fields(before) ++ stage_fields(before, held)

          %{state: :undone} ->
            [state: state] ++ taken_in_fields(before) ++ stage_fields(before, held)

          nil ->
            [state: state]
        end

    # A test work item has no adapter to tell, and the take in of one from a change request
    # told its adapter nothing.
    tell_undone? =
      not held.test and is_nil(held.source_change_request_id) and
        (is_nil(before) or before.state == :undone)

    with {:ok, work_item} <- held |> Ecto.Changeset.change(changes) |> Repo.update(),
         # The rows of its processes follow the place the undo puts back.
         :ok <-
           Stages.process_row!(
             work_item,
             work_item.stage_id && Processes.version_for(work_item)
           ),
         # A member's start of a process on the take in ends with it.
         :ok <- Apiary.Facts.MemberStart.close([held.id], now),
         unlinked = if(state == :undone, do: Matching.unlink(work_item), else: []),
         :ok <- Apiary.Artifacts.Handover.sync(work_item),
         :ok <- event(work_item, :undone, scope, now, %{"take_in" => work_item.take_in}),
         {:ok, _seq} <- feed_if(tell_undone?, work_item, "undone"),
         :ok <- WorkItems.delete_leftovers_later([held, work_item]),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.undo", work_item, %{
             before: %{state: :exploring},
             after: %{state: state},
             details: %{"take_in" => work_item.take_in}
           }) do
      {:ok, {work_item, work_item |> told() |> Map.put(:unlinked, {unlinked, [work_item.id]})}}
    end
  end

  # How the latest take in of `work_item` found it, from its `:taken_in` event: nil for a
  # first take in.
  defp before_of(%WorkItem{id: id, take_in: take_in}) do
    data =
      Repo.one(
        from e in WorkItemEvent,
          where: e.work_item_id == ^id and e.kind == :taken_in,
          where: fragment("?->>'take_in' = ?", e.data, ^Integer.to_string(take_in)),
          order_by: [desc: e.at, desc: e.id],
          limit: 1,
          select: e.data
      )

    case data do
      %{"before" => %{"state" => state} = before}
      when state in ["closed", "undone"] ->
        %{
          state: String.to_existing_atom(state),
          at: time(before["at"]),
          by_id: before["by_id"],
          taken_in_by_id: before["taken_in_by_id"],
          taken_in_at: time(before["taken_in_at"]),
          owner_id: before["owner_id"],
          target_collection_external_ref: before["target_collection_external_ref"],
          target_system: before["target_system"],
          target_path: before["target_path"],
          stage: stage_before(before)
        }

      _first ->
        nil
    end
  end

  # The work item's place in its process as its take in again found it, and the
  # workspace it was in; nil for an event written before the place was kept.
  defp stage_before(%{"stage_id" => _id, "workspace_id" => workspace_id} = before) do
    %{
      workspace_id: workspace_id,
      stage_id: before["stage_id"],
      stage_state: before["stage_state"] && String.to_existing_atom(before["stage_state"]),
      stage_round: before["stage_round"],
      stage_entry: before["stage_entry"],
      loop_entry: before["loop_entry"],
      stage_workflow: before["stage_workflow"]
    }
  end

  defp stage_before(_before), do: nil

  # The place an undo puts back. An event without it changes nothing. A work item its take
  # in again moved to another workspace gets no place, as the place is of the old process.
  defp stage_fields(%{stage: %{workspace_id: workspace_id} = stage}, %WorkItem{
         workspace_id: workspace_id
       }),
       do: stage |> Map.delete(:workspace_id) |> Map.to_list()

  defp stage_fields(%{stage: %{} = stage}, _held),
    do: for({field, _value} <- Map.delete(stage, :workspace_id), do: {field, nil})

  defp stage_fields(_before, _held), do: []

  defp time(nil), do: nil

  defp time(text) when is_binary(text) do
    {:ok, at} = Ecto.Type.cast(:utc_datetime_usec, text)
    at
  end

  defp taken_in_fields(before) do
    [
      taken_in_by_id: before.taken_in_by_id,
      taken_in_at: before.taken_in_at,
      owner_id: before.owner_id,
      target_collection_external_ref: before.target_collection_external_ref,
      target_system: before.target_system,
      target_path: before.target_path
    ]
  end

  ## Close

  # close/2 is a person's Close work item…: in one transaction, it resolves the open
  # escalation of a stage that waits for a person (`Apiary.Stages.close_escalation/2`),
  # then closes the work item.
  @doc false
  @spec close(Scope.t(), WorkItem.t()) ::
          {:ok, WorkItem.t()} | {:error, :not_found | :forbidden | :not_live}
  def close(%Scope{} = scope, %WorkItem{} = work_item) do
    result =
      Repo.transact(fn ->
        with {:ok, held} <- hold(scope, :"work_item.close", work_item),
             :ok <- Stages.close_escalation(scope, held),
             {:ok, workspace_ids} <-
               WorkItems.close_locked([held], {:person, scope.user.id}, DateTime.utc_now()),
             closed = Stages.at_row(Repo.get!(WorkItem, held.id)),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.close", closed, %{
                 before: %{state: held.state},
                 after: %{state: closed.state}
               }) do
          {:ok, {closed, Map.put(told(closed), :queues, workspace_ids)}}
        end
      end)

    finish(result)
  end

  ## What a member gives Explore

  @typedoc "Why an answer, a comment, a confirmation or a run of Explore again is refused."
  @type step_refusal ::
          :not_found
          | :forbidden
          | :not_live
          | :stale
          | :running
          | :used_up
          | :not_waiting
          | :paused
          | :no_run
          | :not_approver
          | :store_unavailable
          | {:invalid, map | :form}
          | Ecto.Changeset.t()

  @typedoc "An answer by question id (`Apiary.WorkItems.Proposal.check_answers_by_id/2`)."
  @type answer_by_id :: %{required(String.t()) => String.t() | nil}

  # The places where no run is running, so a member may write review comments.
  @no_run [:questions, :confirm, :no_result, :lost, :time_limit, :cancelled, :used_up]
  # The same on a reply: the gate of a stage after Explore's too
  # (`Apiary.WorkItems.Explore.member_view/2`).
  @no_run_at_stage [:gate | @no_run]

  # A member's name in the questions and the review comments: at most 160 characters.
  # Each run of white space, and of characters that `Apiary.Names.refused?/1` refuses,
  # becomes one space. `Apiary.Names.refused?/1` refuses exactly the code points that
  # `$defs/line` refuses in `priv/schemas/artifacts/questions.schema.json`; U+200C and
  # U+200D stay.
  @member_name 160
  # A member's name in the questions and the review comments when nothing of it is left
  # for one line (`person_name/1`).
  @unnamed_member "unnamed member"
  @spaces ~r/\s+/u

  # answer/4 gives the answers to the open questions, or, with a text where the latest
  # run's proposal waits, a review comment sent at once (the moduledoc).
  @doc false
  @spec answer(Scope.t(), WorkItem.t(), pos_integer, map | String.t() | [answer_by_id]) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def answer(%Scope{} = scope, %WorkItem{} = work_item, attempt, answers) do
    step(scope, :"work_item.answer", work_item, fn held, current, now ->
      current = Explore.member_view(current, held)

      with {:ok, current} <- answer_waiting(held, current, attempt),
           {:ok, count, given} when count > 0 <- keep_given(held, scope, current, answers, now) do
        {:ok, Map.merge(answered(held, attempt, count), given), {:rows, answer_rows(held, given)}}
      else
        # Each answer was the option of a run's decision again: nothing to send.
        {:ok, 0, _given} -> {:error, :not_waiting}
        refused -> refused
      end
    end)
  end

  # review_comment/4 writes the scope's member's review comment `text` on the newest
  # proposal of the work item's take in, whose latest run is `attempt`, and queues no run
  # (the moduledoc).
  @doc false
  @spec review_comment(Scope.t(), WorkItem.t(), pos_integer, term) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def review_comment(%Scope{} = scope, %WorkItem{} = work_item, attempt, text) do
    step(scope, :"work_item.review_comment", work_item, fn held, current, now ->
      with :ok <- waiting(current, @no_run, attempt),
           {:ok, text} <- comment_text(text),
           {:ok, id} <- keep_comment(held, scope, current, "proposal", text, now),
           do: {:ok, comment_data(held, attempt, id), false}
    end)
  end

  # reply/5 adds the scope's member's reply `text` to the review comment `id`, which opens
  # it again, and queues no run (the moduledoc).
  @doc false
  @spec reply(Scope.t(), WorkItem.t(), pos_integer, String.t(), term) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def reply(%Scope{} = scope, %WorkItem{} = work_item, attempt, id, text) when is_binary(id) do
    step(scope, :"work_item.review_comment", work_item, fn held, current, now ->
      current = Explore.member_view(current, held)

      with :ok <- waiting(current, @no_run_at_stage, attempt),
           {:ok, text} <- comment_text(text),
           {:ok, position} <- keep_reply(held, scope, round_stage(held, current), id, text, now),
           do: {:ok, Map.put(comment_data(held, attempt, id), "reply", position), false}
    end)
  end

  # send_review_comments/3 queues the take in's next run, which reads the open review
  # comments, where the questions or the proposal of the latest run, `attempt`, wait, or
  # at the gate of a stage after Explore's (the moduledoc).
  @doc false
  @spec send_review_comments(Scope.t(), WorkItem.t(), pos_integer) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def send_review_comments(%Scope{} = scope, %WorkItem{} = work_item, attempt) do
    step(scope, :"work_item.review_comment", work_item, fn held, current, _now ->
      with :ok <-
             waiting(Explore.member_view(current, held), [:gate, :questions, :confirm], attempt),
           {:ok, [_ | _] = ids} <- open_review_comments(held) do
        data =
          held
          |> answered(attempt, length(ids))
          |> Map.put("review_comments", ids)

        {:ok, data, true}
      else
        {:ok, []} -> {:error, :not_waiting}
        refused -> refused
      end
    end)
  end

  @typedoc """
  What Run another round sends: the answers by question id, and `comments`, a function that
  is given the work item under its lock and returns comments, each on its place
  (`t:placed_comment/0`).
  """
  @type round :: %{
          optional(:answers) => [answer_by_id],
          optional(:comments) => (WorkItem.t() -> {:ok, [placed_comment]} | {:error, term})
        }

  @typedoc """
  A comment of `Apiary.WorkItems.Feedback`: `text`, checked already, and `on`, as a review
  comment has it, nil for the whole round.
  """
  @type placed_comment :: %{on: map | nil, text: String.t()}

  # another_round/4 queues the take in's next run with the answers and the comments of
  # `round`, and the open review comments, in one move (the moduledoc).
  @doc false
  @spec another_round(Scope.t(), WorkItem.t(), pos_integer, round) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def another_round(%Scope{} = scope, %WorkItem{} = work_item, attempt, %{} = round) do
    answers = Map.get(round, :answers) || []
    action = if answers == [], do: :"work_item.review_comment", else: :"work_item.answer"

    step(scope, action, work_item, fn held, current, now ->
      current = Explore.member_view(current, held)
      stage = round_stage(held, current)

      with :ok <- waiting(current, [:questions, :confirm, :gate], attempt),
           {:ok, placed} <- Map.get(round, :comments, fn _held -> {:ok, []} end).(held),
           {:ok, count, given} <- round_answers(held, scope, current, stage, answers, now),
           :ok <- no_answer_left(scope, held, count),
           {:ok, ids} <- placed_comments(held, scope, stage, placed, now),
           {:ok, data} <- placed_data(held, attempt, count, given, ids, stage) do
        {:ok, data, count == 0 or {:rows, round_rows(held, given["questions"], ids != [])}}
      end
    end)
  end

  # with_changes/6 writes what goes with Request changes at the gate of a stage after
  # Explore's, `work_item` as `Apiary.Stages.request_changes/5` holds it: the changed
  # decisions `answers`, stored as answers, then the comments `placed` in one version of the
  # review comments, and one event and one entry in the trail for all of them, as a round
  # writes them. It queues no run. With `answers`, `attempt` is the take in's latest run, and
  # it has ended, as for a round; comments alone may be written while a run is going. With
  # neither it writes nothing. An approval that saves answers writes them so too
  # (`Apiary.Stages.approve/4`), at the time `now`.
  @doc false
  @spec with_changes(
          Scope.t(),
          WorkItem.t(),
          pos_integer | nil,
          [answer_by_id],
          [placed_comment],
          DateTime.t()
        ) :: :ok | {:error, step_refusal}
  def with_changes(scope, work_item, attempt, answers, placed, now \\ DateTime.utc_now())

  def with_changes(%Scope{}, %WorkItem{}, _attempt, [], [], _now), do: :ok

  def with_changes(%Scope{} = scope, %WorkItem{} = work_item, attempt, answers, placed, now) do
    current = work_item |> Explore.current(now) |> Explore.member_view(work_item)
    stage = {work_item.stage_id, work_item.stage_id == Stages.explore_stage_id(work_item)}

    with :ok <- changes_wait(scope, work_item, current, attempt, answers),
         {:ok, count, given} <- round_answers(work_item, scope, current, stage, answers, now),
         {:ok, ids} <- placed_comments(work_item, scope, stage, placed, now),
         attempt = current.step && current.step.attempt,
         {:ok, data} <- placed_data(work_item, attempt, count, given, ids, stage),
         :ok <- event(work_item, :answered, scope, now, data),
         {:ok, _entry} <-
           Audit.record(Repo, scope, :"work_item.answer", work_item, %{details: data}),
         do: :ok
  end

  defp changes_wait(_scope, _held, _current, _attempt, []), do: :ok

  defp changes_wait(scope, held, current, attempt, _answers) do
    with :ok <- Access.authorize(scope, :"work_item.answer", held),
         do: waiting(current, [:questions, :confirm, :gate], attempt)
  end

  # round_possible/3 is whether a round of `work_item`, whose latest run is `attempt`, could
  # start now, else the refusal, for the page: with `whole?`, one with a comment on the whole
  # round, which needs a run to be on.
  @doc false
  @spec round_possible(WorkItem.t(), pos_integer | nil, boolean) :: :ok | {:error, step_refusal}
  def round_possible(%WorkItem{} = work_item, attempt, whole?) do
    current = work_item |> Explore.current(DateTime.utc_now()) |> Explore.member_view(work_item)

    stage = round_stage(work_item, current)

    with :ok <- waiting(current, [:questions, :confirm, :gate], attempt),
         :ok <- if(passed?(work_item, current), do: {:error, :not_waiting}, else: :ok),
         do: if(whole? and is_nil(newest_run(work_item, stage)), do: {:error, :no_run}, else: :ok)
  end

  # Whether the proposal still waits though a gate `none` moved the work item on from
  # Explore's stage: a round runs the stage it is in, so none writes the proposal again.
  defp passed?(%WorkItem{stage_id: nil}, _current), do: false

  defp passed?(work_item, %{status: :confirm}),
    do: work_item.stage_id != Stages.explore_stage_id(work_item)

  defp passed?(_work_item, _current), do: false

  # ran?/1 is whether a run of the take in ran in the stage of `work_item`, so that a comment
  # on the whole stage has a run to be on.
  @doc false
  @spec ran?(WorkItem.t()) :: boolean
  def ran?(%WorkItem{stage_id: stage_id} = work_item),
    do: newest_run(work_item, {stage_id, stage_id == Stages.explore_stage_id(work_item)}) != nil

  # open_comments/1 is how many review comments a round at the stage of `work_item` carries,
  # `open`, and how many of them a person's reply opened again, `reopened`: those with a
  # reply of a run.
  @doc false
  @spec open_comments(WorkItem.t()) ::
          {:ok, %{open: non_neg_integer, reopened: non_neg_integer}}
          | {:error, :store_unavailable}
  def open_comments(%WorkItem{} = work_item) do
    with {:ok, open} <- round_comments(work_item, stage_now(work_item)),
         {:ok, document} <- review_comments(work_item) do
      by_run? = &match?(%{"by" => %{"run" => _run}}, &1)

      reopened =
        Enum.count(
          ReviewComments.entries(document),
          &(&1["id"] in open and Enum.any?(&1["replies"] || [], by_run?))
        )

      {:ok, %{open: length(open), reopened: reopened}}
    end
  end

  # answer_counts/2 is what `answers`, answers by question id, would write on `work_item`:
  # how many answer an open question, `answers`, and how many change a run's decision,
  # `decisions`, and the ids of all of these, `questions`. An answer that is a decision's
  # option again counts in none.
  @doc false
  @spec answer_counts(WorkItem.t(), [answer_by_id]) ::
          {:ok, %{answers: non_neg_integer, decisions: non_neg_integer, questions: [String.t()]}}
          | {:error, step_refusal}
  def answer_counts(%WorkItem{}, []), do: {:ok, %{answers: 0, decisions: 0, questions: []}}

  def answer_counts(%WorkItem{} = work_item, answers) do
    runs = answer_runs(work_item, stage_now(work_item))

    with {:ok, document, given} <- given_by_id(work_item, answers, runs) do
      decided = fn {id, _option, _note} -> Questions.entry(document, id)["state"] == "decided" end
      decisions = Enum.count(given, decided)
      ids = Enum.map(given, &elem(&1, 0))
      {:ok, %{answers: length(given) - decisions, decisions: decisions, questions: ids}}
    end
  end

  # answers_beside/2 is `answers`, answers by question id, in two parts: those to the
  # questions that a row of another process waits on while the taken-in row, whose place
  # `work_item` carries, waits on none, each row as `{work item at that row, answers}`
  # (`Stages.at_row/2`), and the others. `answer/4` takes each part at its row, whatever
  # the taken-in row waits for. While the taken-in row waits for answers too, one round
  # takes them all (`answer_rows/2`), so every answer is among the others.
  @doc false
  @spec answers_beside(WorkItem.t(), [answer_by_id]) ::
          {[{WorkItem.t(), [answer_by_id]}], [answer_by_id]}
  def answers_beside(%WorkItem{stage_state: state}, answers)
      when state == :waiting_answers or answers == [],
      do: {[], answers}

  def answers_beside(%WorkItem{} = work_item, answers) do
    owners = Stages.question_rows(work_item, Enum.map(answers, & &1["id"]))

    asking =
      for id <- owners |> Map.values() |> Enum.uniq(),
          is_binary(id),
          %{stage_state: :waiting_answers} = at <- [Stages.at_row(work_item, id)],
          into: %{},
          do: {id, at}

    {beside, others} = Enum.split_with(answers, &is_map_key(asking, owners[&1["id"]]))
    by_row = Enum.group_by(beside, &owners[&1["id"]])
    {for({id, answers} <- by_row, do: {asking[id], answers}), others}
  end

  # answer_beside/3 is `answer/5` of `Apiary.WorkItems` for one part of
  # `answers_beside/2`, at the latest run of its row.
  @doc false
  @spec answer_beside(Scope.t(), WorkItem.t(), [answer_by_id]) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def answer_beside(%Scope{} = scope, %WorkItem{} = at, answers),
    do: WorkItems.answer(scope, at, row_attempt(at, Stages.process_row(at)), answers)

  # The stage a round is at now (`round_stage/2`).
  defp stage_now(work_item) do
    current = work_item |> Explore.current(DateTime.utc_now()) |> Explore.member_view(work_item)
    round_stage(work_item, current)
  end

  # The stage a round is at, `{stage_id, explore?}`: Explore's where its proposal waits,
  # wherever a gate `none` left the work item, else the work item's stage, and whether it
  # is Explore's. A run with no stage is Explore's. The stage is nil for a work item with
  # no stage, or with no Explore stage in its process: every run of the take in counts.
  defp round_stage(%WorkItem{stage_id: nil}, _current), do: {nil, true}

  defp round_stage(held, %{status: :confirm}),
    do: {Apiary.Stages.explore_stage_id(held), true}

  defp round_stage(held, _current),
    do: {held.stage_id, held.stage_id == Apiary.Stages.explore_stage_id(held)}

  defp round_answers(_held, _scope, _current, _stage, [], _now), do: {:ok, 0, %{}}

  # Where the proposal or a stage's outputs wait, the answers change the decisions of the
  # runs of the round's stage: a decided question does not hold the stage back.
  defp round_answers(held, scope, %{status: status}, stage, answers, now)
       when status in [:questions, :confirm, :gate] and is_list(answers),
       do: keep_by_id(held, scope, answers, now, answer_runs(held, stage))

  defp round_answers(_held, _scope, _current, _stage, _answers, _now),
    do: {:error, :not_waiting}

  # round_rows/3 is the process rows whose next round a round at `held` runs, nil for the
  # taken-in row, which is first: with answers to the questions `ids`, the row of each
  # (`answer_rows/2`) and, with a comment (`comment?`), the row the move is on; without
  # answers, the row the move is on. It writes nothing: `Apiary.WorkItems.Feedback.plan/5`
  # asks it too.
  @doc false
  @spec round_rows(WorkItem.t(), [String.t()], boolean) :: [Ecto.UUID.t() | nil]
  def round_rows(%WorkItem{} = held, ids, comment?) do
    rows = answer_rows(held, %{"questions" => ids})
    rows = if comment?, do: Enum.uniq([Stages.process_row(held) | rows]), else: rows
    Enum.sort_by(rows, &is_binary/1)
  end

  # The numbers of the registered runs of the take in at the round's stage `stage`, but
  # those a member cancelled.
  defp round_runs(held, {stage_id, explore?}) do
    Repo.all(
      from r in Run,
        join: d in DispatchRun,
        as: :dispatch,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^held.id and d.take_in == ^held.take_in,
        where: is_nil(r.cancel_requested_at),
        where: ^Explore.at_stage(stage_id, explore?),
        select: r.number
    )
    |> MapSet.new()
  end

  # A round with no answer left, such as one whose answers were all a decision's option
  # again, is a round with no answers: it sends the comment or the open review comments,
  # so it asks `work_item.review_comment`, as `step/4` asks it of a round with none.
  defp no_answer_left(scope, held, 0),
    do: Access.authorize(scope, :"work_item.review_comment", held)

  defp no_answer_left(_scope, _held, _count), do: :ok

  # The comments `placed` written in one version of the review comments, in order: their
  # ids. One on no output is on the newest run of the take in at `stage`; with no run there, there is nothing that it can be on.
  defp placed_comments(_held, _scope, _stage, [], _now), do: {:ok, []}

  defp placed_comments(held, scope, stage, placed, now) do
    with :ok <- Access.authorize(scope, :"work_item.review_comment", held),
         {:ok, round} <- placed_round(held, stage, placed),
         {:ok, earlier} <- review_comments(held) do
      by = person_name(scope)

      {ids, document} =
        Enum.map_reduce(placed, earlier, fn %{on: on, text: text}, document ->
          ReviewComments.comment(document, on || round, text, by, now)
        end)

      with {:ok, _version} <-
             push(held, scope, ReviewComments.type_name(), ReviewComments.file(document)),
           do: {:ok, ids}
    end
  end

  defp placed_round(held, stage, placed) do
    if Enum.any?(placed, &is_nil(&1.on)) do
      case newest_run(held, stage) do
        nil -> {:error, :no_run}
        number -> {:ok, %{"run" => number}}
      end
    else
      {:ok, nil}
    end
  end

  # The event's data of a move with the comments `ids` of `placed_comments/5`; with none,
  # `round_data/5`. It has `"round_comments"`, their ids, each a note with an id
  # (`Apiary.Explore.Given`), and `"stage_id"`, the stage they are on. With no answer it
  # also has `"review_comments"`, as a send of the open review comments does, those the next
  # run finds open, and their count.
  defp placed_data(held, attempt, count, given, [], stage) do
    with {:ok, data, true} <- round_data(held, attempt, count, given, stage),
         do: {:ok, data}
  end

  defp placed_data(held, attempt, count, given, ids, {stage_id, _explore?} = stage) do
    data =
      held
      |> answered(attempt, count)
      |> Map.merge(given)
      |> Map.merge(%{"round_comments" => ids, "stage_id" => stage_id})

    if count > 0 do
      {:ok, data}
    else
      with {:ok, open} <- round_comments(held, stage) do
        carried = Enum.uniq(open ++ ids)
        {:ok, Map.merge(data, %{"review_comments" => carried, "count" => length(carried)})}
      end
    end
  end

  # The number of the newest registered run of the take in at the round's stage `stage`,
  # nil for none.
  defp newest_run(held, {stage_id, explore?}) do
    Repo.one(
      from r in Run,
        join: d in DispatchRun,
        as: :dispatch,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^held.id and d.take_in == ^held.take_in,
        where: ^Explore.at_stage(stage_id, explore?),
        order_by: [desc: d.attempt],
        limit: 1,
        select: r.number
    )
  end

  # The event's data of a round with no comment, and the next run queued: with no answer, the
  # open review comments, as a send of them.
  defp round_data(held, attempt, 0, _given, stage) do
    case round_comments(held, stage) do
      {:ok, [_ | _] = ids} ->
        {:ok, Map.put(answered(held, attempt, length(ids)), "review_comments", ids), true}

      {:ok, []} ->
        {:error, :not_waiting}

      refused ->
        refused
    end
  end

  defp round_data(held, attempt, count, given, _stage),
    do: {:ok, Map.merge(answered(held, attempt, count), given), true}

  # The ids of the open review comments a round carries, in order: those on a version
  # that a run of the take in at the round's stage `stage` pushed, at Explore's only those
  # of the proposal or another output type of Explore (`explore_outputs/2`), those on the
  # round of a run of the take in at that stage, and those sent from that stage, whichever
  # stage made the version they are on (`placed_at/2`).
  defp round_comments(held, {_stage_id, explore?} = stage) do
    versions = Explore.versions(held.id, held.take_in, stage)

    versions =
      if explore? do
        types = explore_outputs(held, stage)
        MapSet.filter(versions, &(elem(&1, 0) in types))
      else
        versions
      end

    open_on(held, versions, round_runs(held, stage), placed_at(held, stage))
  end

  # The ids of the review comments that the moves of the take in at the stage `stage` wrote
  # on their places (`placed_comments/5`).
  defp placed_at(held, {stage_id, _explore?}) do
    for %{kind: :answered, data: %{"round_comments" => ids, "stage_id" => ^stage_id} = data} <-
          Explore.events(held.id),
        data["take_in"] == held.take_in,
        id <- ids,
        into: MapSet.new(),
        do: id
  end

  # The proposal, Explore's result, and the output types that Explore's stage `stage_id`
  # lists in the work item's process version; a work item with no stage has no list. The
  # questions are never among them: a member answers them, and a round sends the answers.
  defp explore_outputs(_held, {nil, true}), do: ["proposal"]

  defp explore_outputs(held, {stage_id, true}) do
    case Processes.stage(Processes.version_for(held), stage_id) do
      %{} = stage ->
        questions = Questions.type_name()
        ["proposal" | for(%{"type" => t} <- stage["outputs"] || [], t != questions, do: t)]

      nil ->
        ["proposal"]
    end
  end

  defp queued(_held, false), do: {:ok, nil}
  defp queued(held, true), do: next_run(held, true)
  defp queued(held, {:rows, rows}), do: queue_rows(held, rows)

  # One move of what a member gives Explore, in one transaction under the work item's
  # lock, asked `action` (`hold_step/4`): `give` checks and writes, and returns the
  # event's data and whether the take in's next run is queued. Every move writes the entry
  # `work_item.answer` in the trail, whichever action it asks.
  defp step(scope, action, work_item, give) do
    result =
      Repo.transact(fn ->
        now = DateTime.utc_now()

        with {:ok, held, current} <- hold_step(scope, action, work_item, now),
             {:ok, data, queue?} <- give.(held, current, now),
             :ok <- event(held, :answered, scope, now, data),
             {:ok, _run} <- queued(held, queue?),
             {:ok, work_item} <- touch(held, now),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.answer", work_item, %{details: data}) do
          {:ok, {work_item, told(work_item)}}
        end
      end)

    finish(result)
  end

  # Where an answer may be given: on the taken-in row, where its latest run, `attempt`,
  # waits for answers or Confirm; on the row of another process (`Stages.process_row/1`),
  # where its latest run (`row_attempt/2`) is `attempt` and the row waits for answers,
  # whatever runs on the taken-in row.
  defp answer_waiting(held, current, attempt) do
    row = Stages.process_row(held)

    cond do
      is_nil(row) ->
        with :ok <- waiting(current, [:questions, :confirm], attempt), do: {:ok, current}

      row_attempt(held, row) != attempt ->
        {:error, :stale}

      held.stage_state == :waiting_answers ->
        {:ok, %{current | status: :questions}}

      true ->
        {:error, :not_waiting}
    end
  end

  # The attempt of the latest run of the process row `row` in the take in, else of the run
  # whose session started it.
  defp row_attempt(held, row) do
    Repo.one(
      from d in DispatchRun,
        where: d.work_item_id == ^held.id and d.take_in == ^held.take_in,
        where: d.work_item_process_id == ^row,
        select: max(d.attempt)
    ) ||
      Repo.one(
        from p in Apiary.WorkItems.WorkItemProcess,
          join: d in DispatchRun,
          on: d.id == p.start_run_id,
          where: p.id == ^row,
          select: d.attempt
      )
  end

  # The process rows whose next round an answer runs: the row of each question it answered
  # (`Stages.question_rows/2`, nil for the taken-in row), else the row the move is on.
  defp answer_rows(held, %{"questions" => [_ | _] = ids}),
    do: held |> Stages.question_rows(ids) |> Map.values() |> Enum.uniq()

  defp answer_rows(held, _given), do: [Stages.process_row(held)]

  # The next round of each row of `rows` (`next_run/2`), the taken-in row's first.
  defp queue_rows(held, rows) do
    taken_in = Stages.at_row(%{held | process_row_id: held.taken_in_work_item_process_id})

    rows
    |> Enum.sort_by(&is_binary/1)
    |> Enum.reduce_while({:ok, nil}, fn row, _acc ->
      at = if row, do: Stages.at_row(taken_in, row), else: taken_in

      case next_run(at, true) do
        {:ok, _run} = queued -> {:cont, queued}
        refused -> {:halt, refused}
      end
    end)
  end

  # The data of an `:answered` event, and of its entry in the trail.
  defp answered(held, attempt, count),
    do: %{"take_in" => held.take_in, "attempt" => attempt, "count" => count}

  defp comment_data(held, attempt, id),
    do: Map.merge(answered(held, attempt, 1), %{"comment" => true, "review_comment" => id})

  # What the member gave, kept: the answers to the open questions, or a review comment on
  # the proposal. `{:ok, count, data}`, `data` what the event adds: the ids of the
  # questions answered and the number of the version of the questions written, or the
  # review comment's id and `"comment"` true.
  # The answers are checked against the open questions that the runs of `answer_runs/2`
  # asked: so an answer at a later stage leaves Explore's questions as they are, and one
  # on the taken-in row's card may answer another process's questions too.
  defp keep_given(held, scope, %{status: :questions} = current, answers, now)
       when is_list(answers),
       do: keep_by_id(held, scope, answers, now, answer_runs(held, round_stage(held, current)))

  defp keep_given(held, scope, %{status: :questions} = current, answers, now) do
    with {:ok, document} <- questions(held),
         open = open_at_stage(held, document, answer_runs(held, round_stage(held, current))),
         questions = Enum.map(open, &Proposal.question/1),
         {:ok, checked} <- invalid(Proposal.check_answers(questions, answers)),
         given = Enum.map(checked, &option_note(&1, open)),
         {:ok, document} <-
           noted(Questions.answer(document, given, person_name(scope), now), open),
         {:ok, version} <- push(held, scope, Questions.type_name(), Questions.file(document)) do
      {:ok, length(given), answered_data(given, version)}
    end
  end

  defp keep_given(held, scope, %{status: :confirm} = current, text, now) do
    with :ok <- Access.authorize(scope, :"work_item.review_comment", held),
         {:ok, text} <- comment_text(text),
         {:ok, id} <- keep_comment(held, scope, current, "proposal", text, now),
         do: {:ok, 1, %{"comment" => true, "review_comment" => id}}
  end

  # The answers by question id, kept, to the open and the decided questions of the runs
  # `runs`, the numbers of registered runs. An answer that is the option of a run's
  # decision again, with no note, changes nothing and is not written
  # (`Apiary.Explore.Questions.same_as_decision?/3`); with no answer left, nothing is
  # written and the count is 0.
  defp keep_by_id(held, scope, answers, now, runs) do
    with {:ok, document, given} <- given_by_id(held, answers, runs),
         do: write_by_id(held, scope, document, given, now)
  end

  # The questions document and the answers that `keep_by_id/5` writes to it.
  defp given_by_id(held, answers, runs) do
    with {:ok, document} <- questions(held),
         {:ok, checked} <-
           invalid(Proposal.check_answers_by_id(answerable(held, document, runs), answers)) do
      {:ok, document,
       Enum.reject(checked, fn {id, option, note} ->
         Questions.same_as_decision?(Questions.entry(document, id), option, note)
       end)}
    end
  end

  defp write_by_id(_held, _scope, _document, [], _now), do: {:ok, 0, %{}}

  defp write_by_id(held, scope, document, given, now) do
    with {:ok, document} <-
           noted_by_id(Questions.answer(document, given, person_name(scope), now)),
         {:ok, version} <- push(held, scope, Questions.type_name(), Questions.file(document)) do
      {:ok, length(given), answered_data(given, version)}
    end
  end

  # What the event of a move with answers adds: the ids of the questions answered and the
  # number of the version of the questions the move wrote, whose wording the member
  # answered (`Apiary.Explore.Given`).
  defp answered_data(given, version),
    do: %{"questions" => Enum.map(given, &elem(&1, 0)), "questions_version" => version.number}

  # A new version of the review comments with the member's review comment on the newest
  # version of `type` of the take in: `{:ok, id}`.
  defp keep_comment(held, scope, current, type, text, now) do
    with version when is_integer(version) <-
           Explore.version(held.id, held.take_in, current.step.attempt, type) ||
             {:error, :not_waiting},
         do:
           write_review_comment(
             held,
             scope,
             %{"artifact" => type, "version" => version},
             text,
             now
           )
  end

  # A new version of the review comments with the member's review comment on `on`, one
  # output or the round of a run: `{:ok, id}`.
  defp write_review_comment(held, scope, on, text, now) do
    with {:ok, earlier} <- review_comments(held),
         {id, document} = ReviewComments.comment(earlier, on, text, person_name(scope), now),
         {:ok, _version} <-
           push(held, scope, ReviewComments.type_name(), ReviewComments.file(document)) do
      {:ok, id}
    end
  end

  # The open questions of the newest questions that the runs `runs` asked, in order
  # (`Apiary.Explore.Questions.open_in_take_in/2`): the questions a member may answer.
  # One left open in an earlier take in is not among them.
  defp open_at_stage(held, document, runs),
    do: row_only(held, Questions.open_in_take_in(document, runs))

  # The numbers of the registered runs whose questions an answer may answer, Answer's and
  # Run another round's alike: on the taken-in row, those of the take in at the round's
  # stage `stage` (`round_stage/2`) and every run of another process's row; on another
  # process's row, every run of the take in, of which `row_only/2` keeps that row's
  # questions. A run a member cancelled is none of them.
  defp answer_runs(held, stage) do
    if Stages.process_row(held) do
      Questions.counted_take_in_runs(held.id, held.take_in)
    else
      MapSet.union(round_runs(held, stage), side_runs(held))
    end
  end

  # The numbers of the registered runs of the take in on the row of a process other than
  # the taken-in one, but those a member cancelled.
  defp side_runs(held) do
    Repo.all(
      from r in Run,
        join: d in DispatchRun,
        on: d.id == r.dispatch_run_id,
        where: d.work_item_id == ^held.id and d.take_in == ^held.take_in,
        where: not is_nil(d.work_item_process_id) and is_nil(r.cancel_requested_at),
        select: r.number
    )
    |> MapSet.new()
  end

  # `questions`, or on the row of another process only that row's.
  defp row_only(held, questions) do
    if Stages.process_row(held), do: Stages.row_questions(held, questions), else: questions
  end

  # The questions an answer by id is checked against: the questions of the document, with
  # each open or decided question that no run of `runs` asked, one of an earlier take in
  # or of another stage's runs, as one that is not open. An answer to such a question
  # returns `{:error, {:invalid, %{id => :not_open}}}`, as for a question that is not open.
  defp answerable(held, document, runs) do
    ids =
      held
      |> row_only(Questions.answerable_in_take_in(document, runs))
      |> MapSet.new(& &1["id"])

    Enum.map(document["questions"], fn
      %{"state" => state, "id" => id} = question when state in ["open", "decided"] ->
        if MapSet.member?(ids, id), do: question, else: Map.put(question, "state", "earlier")

      question ->
        question
    end)
  end

  # Today's form gives each answer as an option's title or the member's text
  # (`Apiary.WorkItems.Proposal.check_answers/2`): a title is the answer's `option`, with
  # no note; the member's text is its `note`, with `option` null.
  defp option_note({position, _question, text, false}, open),
    do: {Enum.at(open, position - 1)["id"], text, nil}

  defp option_note({position, _question, text, true}, open),
    do: {Enum.at(open, position - 1)["id"], nil, text}

  # An answer with no option and no note, by its position on the form.
  defp noted({:ok, document}, _open), do: {:ok, document}

  defp noted({:error, {:note_required, id}}, open) do
    position = Enum.find_index(open, &(&1["id"] == id)) + 1
    {:error, {:invalid, %{Integer.to_string(position) => :blank}}}
  end

  defp noted_by_id({:ok, document}), do: {:ok, document}

  defp noted_by_id({:error, {:note_required, id}}),
    do: {:error, {:invalid, %{id => :note_required}}}

  # The newest questions: none is `:not_waiting`, and a version that cannot be read
  # `:store_unavailable`.
  defp questions(held) do
    case Questions.current(held) do
      {:ok, {_version, document}} -> {:ok, document}
      {:ok, nil} -> {:error, :not_waiting}
      {:error, :store_unavailable} = error -> error
    end
  end

  # A new version of the review comments with the member's reply: `{:ok, position}`, the
  # reply's position among the review comment's replies.
  defp keep_reply(held, scope, stage, id, text, now) do
    with {:ok, earlier} <- review_comments(held),
         :ok <- of_stage(held, stage, earlier, id),
         {:ok, document} <-
           found(ReviewComments.reply(earlier, id, text, person_name(scope), now)),
         {:ok, _version} <-
           push(held, scope, ReviewComments.type_name(), ReviewComments.file(document)) do
      entry = Enum.find(ReviewComments.entries(document), &(&1["id"] == id))
      {:ok, length(entry["replies"])}
    end
  end

  # `:ok` where the review comment `id`, open or closed, is on a version that a run of the
  # work item's take in at the round's stage `stage` pushed, or on the round of such a
  # run, or was sent from that stage (`placed_at/2`); else `:not_found`, as for an id the
  # review comments do not have.
  defp of_stage(held, stage, document, id) do
    of_stage? =
      case Enum.find(ReviewComments.entries(document), &(&1["id"] == id)) do
        %{"on" => %{"run" => run}} ->
          MapSet.member?(round_runs(held, stage), run)

        %{"on" => on} ->
          MapSet.member?(
            Explore.versions(held.id, held.take_in, stage),
            ReviewComments.output(on)
          ) or MapSet.member?(placed_at(held, stage), id)

        _none ->
          false
      end

    if of_stage?, do: :ok, else: {:error, :not_found}
  end

  defp found(:error), do: {:error, :not_found}
  defp found(ok), do: ok

  # The newest review comments, `{:ok, nil}` for none; a version that cannot be read is
  # `:store_unavailable`, so a member's write never starts from no review comments and
  # drops the others.
  defp review_comments(held) do
    case ReviewComments.current(held) do
      {:ok, {_version, document}} -> {:ok, document}
      {:ok, nil} -> {:ok, nil}
      {:error, :store_unavailable} = error -> error
    end
  end

  # The ids of the open review comments of the newest version that are on a version of
  # the work item's take in, in order. A review comment left open in an earlier take in
  # is on a version of that take in, and does not count.
  defp open_review_comments(held),
    do: open_on(held, Explore.versions(held.id, held.take_in), MapSet.new(), MapSet.new())

  # The ids of the open review comments of the newest version that are on one of
  # `versions` (`Apiary.WorkItems.Explore.versions/2`), or on the round of one of `runs`, run numbers, or
  # one of `placed`, ids of review comments, in order.
  defp open_on(held, versions, runs, placed) do
    with {:ok, document} <- review_comments(held) do
      {:ok,
       for(
         %{"state" => "open", "id" => id, "on" => on} <- ReviewComments.entries(document),
         on_one_of?(on, versions, runs) or MapSet.member?(placed, id),
         do: id
       )}
    end
  end

  defp on_one_of?(%{"run" => run}, _versions, runs), do: MapSet.member?(runs, run)

  defp on_one_of?(on, versions, _runs),
    do: MapSet.member?(versions, ReviewComments.output(on))

  # A new version of the work item's artifact of `type`, written by the member in the
  # work item's stage, inside the move's transaction: a member action
  # (`Apiary.Artifacts.push/5`), the one way a person writes the questions or the review
  # comments.
  defp push(held, scope, type, file) do
    case Apiary.Artifacts.push({:member_action, scope}, held, type, [file],
           stage_id: held.stage_id
         ) do
      {:ok, version} -> {:ok, version}
      {:error, :not_found} -> {:error, :not_found}
      {:error, :forbidden} -> {:error, :forbidden}
      {:error, :not_approver} -> {:error, :not_approver}
      {:error, :store_unavailable} -> {:error, :store_unavailable}
      {:error, _refused} -> {:error, :not_waiting}
    end
  end

  # The member as the explore input names a member (`Apiary.Dispatches.Inputs`), as the
  # questions and the review comments formats take a member's name: one line of 1 to 160
  # characters (`member.name`). Each run of white space, and of the characters a line
  # refuses, is one space; the ends are trimmed; the name is cut to 160 characters (code
  # points). A name that is then empty is `unnamed member`. So a member's write never
  # fails the format check for the name.
  defp person_name(%Scope{user: %{id: id}}),
    do: id |> Apiary.Dispatches.Inputs.person_name() |> line_name()

  # line_name/1 is the name `name` as one line, as person_name/1 makes it.
  @doc false
  @spec line_name(String.t()) :: String.t()
  def line_name(name) when is_binary(name) do
    name =
      name
      |> String.codepoints()
      |> Enum.map_join(&if(Names.refused?(&1), do: " ", else: &1))
      |> String.replace(@spaces, " ")
      |> String.trim()
      |> String.codepoints()
      |> Enum.take(@member_name)
      |> Enum.join()
      |> String.trim()

    if name == "", do: @unnamed_member, else: name
  end

  defp comment_text(text) do
    case Proposal.check_comment(text) do
      {:ok, text} -> {:ok, text}
      {:error, :invalid} -> {:error, {:invalid, :form}}
      {:error, error} -> {:error, {:invalid, %{comment: error}}}
    end
  end

  # confirm/4 confirms the proposal of the run `attempt`. `answered_at` is the time of the
  # answers to that run's questions that the caller saved in this transaction, nil for none:
  # the confirmation is later (`Apiary.Stages.approved_at/2`).
  @doc false
  @spec confirm(Scope.t(), WorkItem.t(), pos_integer, DateTime.t() | nil) ::
          {:ok, WorkItem.t()} | {:error, step_refusal | Apiary.Findings.refusal()}
  def confirm(%Scope{} = scope, %WorkItem{} = work_item, attempt, answered_at \\ nil) do
    result =
      Repo.transact(fn ->
        now = Stages.approved_at(answered_at, DateTime.utc_now())
        waits = if answered_at, do: :questions, else: :confirm

        with {:ok, held, current} <- hold_step(scope, :"work_item.confirm", work_item, now),
             :ok <- waiting(current, [waits], attempt),
             :ok <- not_escalated(held),
             :ok <- Apiary.Stages.confirmable(held, attempt),
             :ok <- keep_confirmation(held, scope, current.step, now),
             {:ok, held} <- Apiary.WorkItems.WorkItemTarget.confirmed(held, attempt),
             data = %{"take_in" => held.take_in, "attempt" => attempt},
             :ok <- event(held, :confirmed, scope, now, data),
             {:ok, work_item} <- touch(held, now),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.confirm", work_item, %{details: data}) do
          {:ok, {work_item, told(work_item)}}
        end
      end)

    finish(result)
  end

  @doc false
  @spec explore_again(Scope.t(), WorkItem.t(), pos_integer) ::
          {:ok, WorkItem.t()} | {:error, step_refusal}
  def explore_again(%Scope{} = scope, %WorkItem{} = work_item, attempt) do
    result =
      Repo.transact(fn ->
        now = DateTime.utc_now()

        with {:ok, held, current} <- hold_step(scope, :"work_item.explore_again", work_item, now),
             :ok <- waiting(current, [:no_result, :lost, :time_limit, :cancelled], attempt),
             {:ok, %DispatchRun{} = run} <- explore_run(held),
             data = %{"take_in" => held.take_in, "attempt" => run.attempt},
             :ok <- event(held, :explore_again, scope, now, data),
             {:ok, work_item} <- touch(held, now),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.explore_again", work_item, %{details: data}) do
          {:ok, {work_item, told(work_item)}}
        end
      end)

    finish(result)
  end

  ## People's comments

  @doc false
  @spec comment(Scope.t(), WorkItem.t(), term) ::
          {:ok, Comment.t()} | {:error, :not_found | :forbidden | Ecto.Changeset.t()}
  def comment(%Scope{} = scope, %WorkItem{} = work_item, body) do
    result =
      Repo.transact(fn ->
        now = DateTime.utc_now()

        with {:ok, held} <- hold(scope, :"work_item.comment", work_item),
             {:ok, comment} <- insert_comment(held, scope, body, now),
             {:ok, work_item} <- touch(held, now),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.comment", work_item, %{
                 details: %{"comment_id" => comment.public_id}
               }) do
          {:ok, {comment, comment_told(work_item)}}
        end
      end)

    finish(result)
  end

  defp insert_comment(held, scope, body, now) do
    %Comment{
      organisation_id: held.organisation_id,
      workspace_id: held.workspace_id,
      work_item_id: held.id,
      author_id: scope.user.id,
      inserted_at: now
    }
    |> Comment.changeset(%{body: body})
    |> PublicId.Insert.insert()
  end

  @doc false
  @spec delete_comment(Scope.t(), term) ::
          {:ok, Comment.t()} | {:error, :not_found | :forbidden | :deleted}
  def delete_comment(%Scope{} = scope, comment_id) do
    result =
      Repo.transact(fn ->
        with {:ok, workspace} <- workspace(scope),
             %Comment{} = found <- comment_in(workspace, comment_id),
             :ok <- Access.authorize(scope, :"work_item.comment_delete", found),
             %WorkItem{} = held <- in_workspace(workspace, found.work_item_id, true),
             %Comment{} = comment <- held_comment(held, found.id),
             :ok <- not_deleted(comment),
             {:ok, deleted} <-
               comment
               |> Ecto.Changeset.change(
                 body: nil,
                 deleted_at: DateTime.utc_now(),
                 deleted_by_id: scope.user.id
               )
               |> Repo.update(),
             {:ok, _entry} <-
               Audit.record(Repo, scope, :"work_item.comment_delete", held, %{
                 details: %{"comment_id" => comment.public_id, "author_id" => comment.author_id}
               }) do
          {:ok, {deleted, comment_told(held)}}
        else
          nil -> {:error, :not_found}
          {:error, _refusal} = refused -> refused
        end
      end)

    finish(result)
  end

  # The comment `id` names, of `workspace`, read with no lock; nil for an id that is not a
  # comment's public id, and for a comment of another workspace.
  defp comment_in(%Workspace{id: workspace_id, organisation_id: organisation_id}, id) do
    if Apiary.PublicId.valid?(Comment.prefix(), id) do
      Repo.one(
        from c in Comment,
          where:
            c.public_id == ^id and c.organisation_id == ^organisation_id and
              c.workspace_id == ^workspace_id
      )
    end
  end

  # The comment `id` of the work item `held`, held `FOR UPDATE` right after it: nil once
  # it moved with its work item to another workspace, or went.
  defp held_comment(%WorkItem{id: work_item_id, workspace_id: workspace_id}, id) do
    Repo.one(
      from c in Comment,
        where:
          c.id == ^id and c.work_item_id == ^work_item_id and c.workspace_id == ^workspace_id,
        lock: "FOR UPDATE"
    )
  end

  defp not_deleted(%Comment{deleted_at: nil}), do: :ok
  defp not_deleted(%Comment{}), do: {:error, :deleted}

  # The one workspace to tell of a comment: the one its work item is in.
  defp comment_told(%WorkItem{} = work_item),
    do: %{work_items: [{work_item.workspace_id, work_item.public_id}], tickets: []}

  # `work_item` held as `hold/3` holds it, live, of the take in the page read, with where
  # Explore stands for it at `now`, read under its lock. A `work_item` at the row of a
  # process other than the taken-in one is held at that row (`Stages.process_row/1`).
  defp hold_step(scope, action, %WorkItem{take_in: take_in} = work_item, now) do
    with {:ok, held} <- hold(scope, action, work_item),
         held = Stages.at_row(held, Stages.process_row(work_item)),
         :ok <- live(held) do
      if held.take_in == take_in,
        do: {:ok, held, Explore.current(held, now)},
        else: {:error, :stale}
    end
  end

  # The latest run of the take in is the one the page named, and Explore stands at one of
  # `places`.
  defp waiting(%{step: %{attempt: attempt}, status: status}, places, attempt) do
    cond do
      status in places -> :ok
      status in [:queued, :running] -> {:error, :running}
      status == :used_up -> {:error, :used_up}
      true -> {:error, :not_waiting}
    end
  end

  defp waiting(_current, _places, _attempt), do: {:error, :stale}

  # With the workflow model off, no stage runner reads the row, and the check does not apply
  # to an escalated stage left on it.
  defp not_escalated(%WorkItem{stage_state: :escalated}),
    do: if(Apiary.Stages.on?(), do: {:error, :not_waiting}, else: :ok)

  defp not_escalated(%WorkItem{}), do: :ok

  defp invalid({:ok, _checked} = ok), do: ok
  defp invalid({:error, :invalid}), do: {:error, {:invalid, :form}}
  defp invalid({:error, errors}) when is_map(errors), do: {:error, {:invalid, errors}}

  # Explore again needs a run: a stage that waits for a workflow instead
  # (`Apiary.Stages.next_run/2`, `{:ok, nil}`) is `:not_waiting`.
  defp explore_run(held) do
    case next_run(held, false) do
      {:ok, nil} -> {:error, :not_waiting}
      result -> result
    end
  end

  # The take in's next run (`Apiary.Dispatches.queue_next/3`), one run more at the run
  # limit when `extend?`: a take in with no run yet does not wait for a member. `{:ok, nil}`
  # where feedback starts the stage again and the stage waits for a workflow.
  defp next_run(held, extend?) do
    case Dispatches.queue_next(held, held.take_in, extend: extend?) do
      {:ok, run} -> {:ok, run}
      {:error, :no_run} -> {:error, :not_waiting}
      {:error, _refusal} = refused -> refused
    end
  end

  defp keep_confirmation(held, scope, step, now) do
    %Confirmation{
      id: Ecto.UUID.generate(),
      organisation_id: held.organisation_id,
      workspace_id: held.workspace_id,
      work_item_id: held.id,
      take_in: held.take_in,
      attempt: step.attempt,
      result: %{
        "proposal_version" => Explore.proposal_version(held.id, held.take_in, step.attempt)
      },
      confirmed_by_id: scope.user.id,
      confirmed_at: now
    }
    |> Ecto.Changeset.change()
    |> Repo.insert()
    |> case do
      {:ok, _confirmation} -> :ok
      {:error, _changeset} = refused -> refused
    end
  end

  # The work item, marked changed at `now`.
  defp touch(held, now), do: held |> Ecto.Changeset.change(updated_at: now) |> Repo.update()

  ## Reading and holding

  # The scope's workspace, of its organisation.
  defp workspace(%Scope{
         organisation: %Organisation{id: organisation_id},
         workspace: %Workspace{organisation_id: organisation_id} = workspace,
         user: %{id: user_id}
       })
       when is_binary(user_id),
       do: {:ok, workspace}

  defp workspace(%Scope{}), do: {:error, :not_found}

  # The ticket `item_id` while it is in the Backlog of `workspace`, its connection held
  # `FOR SHARE`, then its collection, read again under its lock (the moduledoc): the item,
  # its collection and its adapter; `:not_linked` for a collection assigned there that is
  # not linked.
  defp hold_ticket(
         %Scope{organisation: %Organisation{id: organisation_id}},
         %Workspace{id: workspace_id},
         item_id
       ) do
    with true <- Item.public_id?(item_id),
         %{} = found <-
           Repo.one(
             from i in Item,
               join: c in Collection,
               on: c.id == i.collection_id and c.organisation_id == i.organisation_id,
               where: i.public_id == ^item_id and i.organisation_id == ^organisation_id,
               select: %{id: i.id, collection_id: c.id, connection_id: c.connection_id}
           ),
         %Connection{} <-
           Repo.one(
             from k in Connection,
               where: k.id == ^found.connection_id and k.state == :connected,
               where: is_nil(k.ended_at),
               lock: "FOR SHARE"
           ),
         %Collection{ended_at: nil, workspace_id: ^workspace_id} = collection <-
           Repo.one(from c in Collection, where: c.id == ^found.collection_id, lock: "FOR SHARE"),
         %Item{disconnected_at: nil} = item <- Repo.get(Item, found.id) do
      collection = Repo.preload(collection, :adapter, force: true)

      if Collection.linked?(collection),
        do: {:ok, %{item: item, collection: collection, adapter: collection.adapter}},
        else: {:error, :not_linked}
    else
      _not_in_the_backlog -> {:error, :not_found}
    end
  end

  # The work item of the ticket, by its organisation, its adapter and its ref, the key
  # that makes it one per ticket; held `FOR UPDATE` when `lock?`.
  defp by_key(%{item: %Item{} = item}, lock?) do
    query =
      from w in WorkItem,
        where:
          w.organisation_id == ^item.organisation_id and w.adapter_id == ^item.adapter_id and
            w.external_ref == ^item.external_ref

    query = if lock?, do: lock(query, "FOR UPDATE"), else: query
    Stages.at_row(Repo.one(query))
  end

  # No work item of the ticket yet; else `{:taken, work_item}`, as the person sees it
  # (`Apiary.WorkItems.as_seen/2`): one of another workspace by its state alone.
  defp none_yet(scope, ticket) do
    case by_key(ticket, true) do
      nil -> :ok
      %WorkItem{} = work_item -> {:error, {:taken, WorkItems.as_seen(scope, work_item)}}
    end
  end

  defp open(%{item: %Item{state: :open}}), do: :ok
  defp open(_ticket), do: {:error, :ticket_closed}

  # The target of `collection`'s adapter that the target columns of `row` name.
  defp target_of(collection, row) do
    %{
      adapter_id: collection.adapter_id,
      collection_external_ref: row.target_collection_external_ref,
      system: row.target_system,
      path: row.target_path
    }
  end

  # The owner the page names, else the person taking it in, who acts in the workspace.
  defp owner(%Scope{user: %{id: user_id}} = scope, attrs) do
    case attr(attrs, :owner_id) do
      nil ->
        {:ok, user_id}

      ^user_id ->
        {:ok, user_id}

      owner_id when is_binary(owner_id) ->
        if Enum.any?(Organisations.list_workspace_members(scope), &(&1.user_id == owner_id)),
          do: {:ok, owner_id},
          else: {:error, :owner}

      _other ->
        {:error, :owner}
    end
  end

  defp instruction(attrs) do
    case attr(attrs, :first_instruction) do
      nil -> ""
      text -> text
    end
  end

  # The comment the page sends, its line breaks line feeds, trimmed: `{:ok, nil}` for none
  # or a blank one, `:comment_too_long` for one past the limit, and a changeset with the
  # error on `:comment` for one with a character a text of several lines may not have. A
  # text of more than four bytes for each character it may have is too long before it is
  # read any further.
  defp take_in_comment(attrs) do
    max = SourceComment.max_member_body()

    case attr(attrs, :comment) do
      nil ->
        {:ok, nil}

      text when is_binary(text) and byte_size(text) > 4 * max ->
        {:error, :comment_too_long}

      text when is_binary(text) ->
        text = if String.valid?(text), do: normal(text), else: text

        changeset =
          {%{}, %{comment: :string}}
          |> Ecto.Changeset.change(comment: text)
          |> Names.validate_characters(:comment, lines: true)

        cond do
          not changeset.valid? -> {:error, %{changeset | action: :insert}}
          text == "" -> {:ok, nil}
          length(String.codepoints(text)) > max -> {:error, :comment_too_long}
          true -> {:ok, text}
        end

      _other ->
        {:error,
         {%{}, %{comment: :string}}
         |> Ecto.Changeset.change()
         |> Ecto.Changeset.add_error(:comment, "is invalid", validation: :cast)
         |> Map.put(:action, :insert)}
    end
  end

  # A text as a form returns it: its line breaks line feeds, trimmed.
  defp normal(text), do: text |> String.replace(["\r\n", "\r"], "\n") |> String.trim()

  # What the page gives under `key`, an atom, or its string, as a form's params name it.
  defp attr(attrs, key), do: Map.get(attrs, key, Map.get(attrs, Atom.to_string(key)))

  defp valid(%Ecto.Changeset{valid?: true} = changeset), do: {:ok, changeset}
  defp valid(%Ecto.Changeset{} = changeset), do: {:error, changeset}

  # `work_item`, of the scope's workspace, asked `action` of, then held `FOR UPDATE`, read
  # again and asked again: one that moved meanwhile is not found, as is one whose id is
  # no UUID. The first answer, before the lock, keeps a person whom Access refuses from
  # holding the row; the second, of the locked row, reads the stage the work item is in
  # under its lock, for an action of a stage's approvers (`Apiary.Access`). The cost is a
  # second read of the scope.
  defp hold(scope, action, %WorkItem{id: id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, workspace} <- workspace(scope),
         %WorkItem{} = found <- in_workspace(workspace, id, false),
         :ok <- Access.authorize(scope, action, found),
         %WorkItem{} = held <- in_workspace(workspace, id, true),
         :ok <- Access.authorize(scope, action, held) do
      {:ok, held}
    else
      :error -> {:error, :not_found}
      nil -> {:error, :not_found}
      {:error, _reason} = refused -> refused
    end
  end

  defp in_workspace(%Workspace{id: workspace_id, organisation_id: organisation_id}, id, lock?) do
    query =
      from w in WorkItem,
        where:
          w.id == ^id and w.organisation_id == ^organisation_id and
            w.workspace_id == ^workspace_id

    query = if lock?, do: lock(query, "FOR UPDATE"), else: query
    Stages.at_row(Repo.one(query))
  end

  defp live(%WorkItem{state: state}),
    do: if(State.live?(state), do: :ok, else: {:error, :not_live})

  defp adapter_of(%WorkItem{adapter_id: adapter_id}), do: Repo.get!(Node, adapter_id)

  ## Writing

  defp event(work_item, kind, %Scope{user: %{id: user_id}}, now, data) do
    %WorkItemEvent{
      organisation_id: work_item.organisation_id,
      workspace_id: work_item.workspace_id,
      work_item_id: work_item.id
    }
    |> WorkItemEvent.changeset(%{
      kind: kind,
      actor_kind: :person,
      actor_id: user_id,
      at: now,
      data: data
    })
    |> Repo.insert()
    |> case do
      {:ok, _event} -> :ok
      {:error, _changeset} = refused -> refused
    end
  end

  defp feed(%Node{} = adapter, work_item, status) do
    Feed.append(adapter, %{
      kind: "work_item",
      work_item_id: work_item.public_id,
      ref: work_item.external_ref,
      status: status,
      url: WorkItems.stable_url(work_item)
    })
  end

  # The person's comment on the ticket's record, written after the take in's feed entry:
  # none for none.
  defp write_comment(_scope, _ticket, nil, _now), do: :ok

  defp write_comment(%Scope{user: user}, %{item: item, adapter: adapter}, body, now) do
    %SourceComment{organisation_id: item.organisation_id, item_id: item.id, author_id: user.id}
    |> SourceComment.member_changeset(
      %{
        body: body,
        author_name: SourceComment.member_name(user.email),
        post_state: SourceComment.first_state(takes_comments(adapter))
      },
      now
    )
    |> Repo.insert()
    |> case do
      {:ok, %SourceComment{post_state: :posting} = comment} ->
        with {:ok, _seq} <- comment_entry(adapter, item, comment), do: :ok

      {:ok, %SourceComment{post_state: :kept}} ->
        :ok

      {:error, _changeset} = refused ->
        refused
    end
  end

  # The `comment` entry for the adapter to post the comment on the item.
  defp comment_entry(%Node{} = adapter, %Item{} = item, %SourceComment{} = comment) do
    Feed.append(adapter, %{
      kind: "comment",
      comment_id: comment.comment_id,
      ref: item.external_ref,
      author_name: comment.author_name,
      body: comment.body
    })
  end

  # Whether the adapter's source takes comments: the `comments` flag, set from its latest
  # start's description (`Apiary.Nodes.Node`), nil before its first start.
  defp takes_comments(%Node{comments: comments}), do: comments

  defp feed_if(true, adapter, work_item, status), do: feed(adapter, work_item, status)
  defp feed_if(false, _adapter, _work_item, _status), do: {:ok, nil}

  # The adapter of `work_item` is read only when it is told.
  defp feed_if(true, work_item, status), do: feed(adapter_of(work_item), work_item, status)
  defp feed_if(false, _work_item, _status), do: {:ok, nil}

  ## Telling

  # The workspaces to tell of a change to `work_item`: the one it is in, and each whose
  # Backlog shows its ticket's live record. A test work item has no ticket, nor has one
  # taken in from a change request.
  defp told(%WorkItem{external_ref: nil} = work_item),
    do: %{work_items: [{work_item.workspace_id, work_item.public_id}], tickets: []}

  defp told(%WorkItem{} = work_item) do
    tickets =
      Repo.all(
        from i in Item,
          join: c in Collection,
          on: c.id == i.collection_id and c.organisation_id == i.organisation_id,
          where:
            i.organisation_id == ^work_item.organisation_id and
              i.adapter_id == ^work_item.adapter_id and
              i.external_ref == ^work_item.external_ref,
          where: is_nil(i.disconnected_at) and is_nil(c.ended_at) and not is_nil(c.workspace_id),
          select: {c.workspace_id, i.public_id}
      )

    %{work_items: [{work_item.workspace_id, work_item.public_id}], tickets: tickets}
  end

  # tell/1 tells what a move of `work_item` changed (`told/1`) on the work items' and the
  # Backlog's topics, for a move that ran inside a caller's transaction: the caller calls
  # it once that transaction commits.
  @doc false
  @spec tell(WorkItem.t()) :: :ok
  def tell(%WorkItem{} = work_item) do
    work_item |> told() |> tell_told()
    :ok
  end

  defp finish({:ok, {work_item, told}}) do
    tell_told(told)
    {:ok, work_item}
  end

  defp finish({:error, _refusal} = refused), do: refused

  # Sent once the change commits: ids only, grouped by workspace.
  defp tell_told(told) do
    for {workspace_id, ids} <- group(told.work_items) do
      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        WorkItems.topic(workspace_id),
        {:work_items_changed, ids}
      )
    end

    for {workspace_id, ids} <- group(told.tickets) do
      Phoenix.PubSub.broadcast(Apiary.PubSub, Topic.topic(workspace_id), {:tickets_changed, ids})
    end

    with %{unlinked: {[_ | _] = rows, work_item_ids}} <- told,
         do: ChangeRequests.broadcast(rows, work_item_ids)

    Dispatches.broadcast(Map.get(told, :queues, []))
  end

  defp group(pairs) do
    pairs
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end
end
