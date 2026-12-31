defmodule ApiaryWeb.WorkItemLive.Show do
  # One work item, by its number in the workspace: its Ticket tab (`:ticket`), one tab for
  # each stage that runs a workflow and has a run or is the current stage (`:stage`,
  # `/work/:number/stages/:stage_id`, `ApiaryWeb.WorkItemLive.StageTab`), its Questions
  # tab (`:questions`, once a question exists) and its Thread (`:thread`). The tabs are live
  # actions of this one LiveView, so a tab is a patch and the header stays. The address with
  # no tab (`:open`) shows the tab the work item opens on
  # (`home/4`), once, when the address loads: the tab of the stage that waits, while the
  # work item needs answers. A stage's id in the address is stable, so a
  # stage renamed by an owner keeps its address.
  #
  # **`/explore`** (`:explore`) is Explore's tab with no stage card. With one, it patches to
  # the tab of the first stage with a `proposal` output, with its query, or to the work
  # item's address for none; a first draw shows that tab, so an old link loads as a tab.
  #
  # **The frame.** The header (`ApiaryWeb.WorkItemComponents.work_item_header/1`, with
  # its stages), the notices under it (the integration's uninstall, the Close question,
  # how it ended), the rail (the step card and Details) and the tabs.
  #
  # **What it reads.** The work item by its number (`Apiary.WorkItems.get_by_number/2`),
  # where Explore stands (`explore/3`), its ticket (`ticket/3`), the names of its ticket
  # (`ticket_names/2`) and whether the Backlog can take it in again (`backlog_off/2`),
  # each with the page's scope; the Thread's events and comments only on the Thread
  # (`thread_entries/3`, the one place they are read). The proposal of an earlier run is
  # read where the reader opens its fold (`"open_fold"`), once, and stored in `texts`.
  # `ApiaryWeb.WorkItemLive.View` turns them into what the components draw. A number that
  # names no work item the reader may read is not found.
  #
  # **A member's comment** on the ticket shows on the Ticket tab with how far its post at
  # the source is (`ApiaryWeb.BacklogComponents.post_state/1`, `post_failure/1`). One not
  # posted has Post again (`"post_again"`, `Apiary.Sources.post_again/2`) for whoever may
  # take the workspace's tickets in; the page reads everything again after it. Post again
  # starts no run, so it opens no dialog.
  #
  # **A test work item** has no ticket and no integration: no Ticket tab (its address
  # patches to the tab of its current stage), no ticket in the header, Details or the Thread, and no
  # Take in again. Its parts call the line it was made from "the line", where they call
  # a ticket "the ticket".
  #
  # **Live.** The page listens on its workspace's work items
  # (`Apiary.WorkItems.subscribe/1`) and reads everything again when a message names its
  # work item; a work item that moved to another workspace is then not found here. While
  # the latest run, of any stage, is running, it also listens on that run
  # (`Apiary.Runs.subscribe/2`), and only the dot of that run and the colour of the links
  # to it change (`follow_run/1`).
  # While the latest run waits in the queue and no pool can take it (`no_pool/3`), the
  # header shows that at any stage, and so do Explore's tab and, where the page has it,
  # the step card for a run of Explore. A later stage's run has no block that shows a
  # queued run, so it has the header's words alone. While pools serve the workspace's runs
  # and none can start the queued run's machine type (`no_fit/3`), the header has the
  # type's name, or the run's key where no type has that key. The page reads everything
  # again when a machine enrols a key on a pool that serves the workspace's runs, or on the
  # gateway such a pool's choice leads to (`listen_to_pools/1`).
  #
  # **What a reader does.** Undo, Close, Run Explore again, Send, Confirm,
  # and a reply to a review comment on its form page (`?reply=<id>`), each
  # sent with the work item the page last read and the attempt of its latest run, so an
  # action from a page that read an earlier state fails (`Apiary.WorkItems.Moves`). A
  # member answers the questions in the frame Open questions of the current stage's tab,
  # or of the Questions tab: both forms read and write the page's one draft (`answers`,
  # `drafts/2`), so an answer picked on one tab shows on the other until the page loads again.
  # The person's comments on the outputs (`ApiaryWeb.WorkItemLive.Feedback`) are kept by
  # `Apiary.WorkItems.Feedback`, so they survive a reload. Send, in the column of the stage's
  # card in the rail, sends the answers given, the changed decisions and the comments in one
  # move (`Apiary.WorkItems.Feedback.send_all/5`), which at a gate does what Request changes
  # does and elsewhere starts one run; the page shows what it sends, and whether it can, by
  # `Apiary.WorkItems.Feedback.plan/5` (`feedback/1`). Undo, Close, Run
  # Explore again and Confirm show no words when they fail: the page reads the work item
  # again and draws where it stands now. A Confirm that an open blocking finding stops shows
  # the finding's line above Approve. A click of Send, or a reply, that writes nothing shows
  # why, Send above its button and a reply under its form, with the drafts kept
  # (`ApiaryWeb.WorkItemComponents.send_error/1`): the artifact store out of
  # reach, a run of the page's attempt that started first, a work item that changed after
  # the page showed it, which the page reads again, the reader's access or the work item
  # changed, or any other error. Where the card then has no buttons, the line is a flash.
  # At the run limit the page reads the work item again and shows no line. A form whose
  # fields are wrong shows why under its fields, as does the form page of a reader who is
  # not an approver of the stage. A form page stays open with its draft while a run that
  # started after it opened runs, with that run's line under the field. The questions
  # form's draft is kept as the reader writes (`"answer_draft"`): each question's option and
  # note, and the text of "Comment on <stage>"; so is a form page's text (`"page_draft"`). An
  # event with another number than the page's does nothing.
  #
  # **A spend is confirmed first.** A click that starts a run opens the spend's dialog
  # (`ApiaryWeb.SpendDialog`, `spend/3`) and does nothing else; its Confirm acts, checked
  # again as a click is. Run Explore again and the stage card's Run <stage> again open
  # it on every click; Send opens it where it sends something that a run reads. Confirm,
  # Approve, Send at a gate, Accept as it is, Move back and Check the harness again open it
  # only where the stage runner finds
  # that they start a run (`Apiary.Stages.starts_in/4`), and act at once otherwise.
  #
  # **Change requests** are in Details, where a member links one by its address and removes
  # a link (`ApiaryWeb.WorkItemLive.ChangeLinks`).
  #
  # **People's comments** (`ApiaryWeb.WorkItemLive.Comments`) are in the Thread, in the
  # order they were written among its events, with the composer under it for a reader
  # who may comment; their count (`Apiary.WorkItems.count_comments/2`) is beside the
  # Thread's tab on every tab. The page keeps the work item it read as `:work_item` and
  # the comments' assigns, and passes their events to that module; Cancel closes the
  # question showing, the page's or a comment's.
  #
  # **The workflow model.** Where the reader is shown the feature `workflow_model`
  # (`ApiaryWeb.WorkItemLive.Workflow`), the header shows the stages of the work item's
  # process version, the rail the stage card in place of the step card, and the body
  # the stage's notes above the tabs (`ApiaryWeb.WorkItemLive.StageComponents`). At a stage
  # after Explore the runs and the artifacts are in one record block at the foot of the
  # Ticket tab and the Thread, closed when the page opens (`foot/3`), and of a stage's tab,
  # with that stage's only (`ApiaryWeb.WorkItemLive.StageTab.record?/3`). At Explore the
  # runs and the artifacts are in the history fold, and the block above the tabs shows
  # only while a note of a gate decision, an escalation or a check exists. A work item at
  # Explore's stage whose status is none of Explore's, moved back or ended, has the
  # artifacts above the tabs (`lists_above?/1`), with every note, and the Runs list there
  # only while a run is in no tab's runs fold (`runs_above?/4`). A work item moved back to
  # Explore has the Runs list there too while a later stage's run is in no tab's fold.
  # The page reads them again on `{:stage_changed, id}` and `{:artifact_pushed, …, …}` on the
  # work item's topics (`ApiaryWeb.WorkItemLive.Workflow.subscribe/2`), and does
  # Approve, the escalation actions and Move back through
  # `Apiary.Stages`, each refused without words as the other actions are. The head's
  # status follows the stage and its state, as Explore's words do at Explore; a work item
  # that ended keeps its words and the stage track, and has no stage card. Without the
  # feature the page is as before it.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :factory
  on_mount {ApiaryWeb.Access, :"work_item.read"}

  import ApiaryWeb.WorkItemComponents

  alias Apiary.{Access, AccessKeys, Artifacts, ChangeRequests, Edition, Findings, Gateways}
  alias Apiary.{Processes, Runs}
  alias Apiary.{OutputVersions, Stages, WorkItems, WorkspaceSetup}
  alias Apiary.Artifacts.{ChangeOutcome, Verification}
  alias Apiary.ChangeRequests.Links
  alias Apiary.Runs.Run
  alias Apiary.Stages.NoteCriteria
  alias Apiary.WorkItems.{ExploreView, Group, Proposal, WorkItem}

  alias ApiaryWeb.{
    ArtifactComponents,
    ChangeRequestComponents,
    HarnessComponents,
    MemberComponents,
    RunPaths,
    SettingsComponents,
    SourceComponents,
    SpendDialog
  }

  alias ApiaryWeb.ArtifactLive.{Load, Markdown, MockupViewer}
  alias ApiaryWeb.UserAuth
  alias ApiaryWeb.WorkItemLive.ChangeLinks
  alias ApiaryWeb.WorkItemLive.{Comments, Executions, Feedback, GateChanges, StageComponents}
  alias ApiaryWeb.WorkItemLive.GateReading
  alias ApiaryWeb.WorkItemLive.StageTab
  alias ApiaryWeb.WorkItemLive.VerifyTab
  alias ApiaryWeb.WorkItemLive.{View, Workflow}

  @comment_events Comments.events() -- ["cancel_question"]
  @feedback_events Feedback.events()
  @link_events ChangeLinks.events()
  # As on the run's page (`ApiaryWeb.RunLive.Show`).
  @quiet_tick_ms 5_000

  # What the note of Move back, or of an escalation, holds before anything is typed or
  # ticked.
  @empty_draft %{note: nil, ticked: []}

  # The stage's state and Explore's status under which the step card is the one card.
  @one_card [
    {:running, :queued},
    {:running, :running},
    {:waiting_answers, :questions},
    {:at_gate, :confirm}
  ]

  @actions ~w(undo ask_move_back ask_close close explore_again answer_draft send confirm reply page_draft open_fold open_frame comment_round named_round side_start)
  # The statuses where no run runs, so the page shows Reply and its form page
  # (`can_review?/3`).
  # The statuses of a run that gave no result: Run Explore again follows.
  @no_result [:no_result, :lost, :time_limit, :cancelled]
  @no_run [:questions, :confirm, :no_result, :lost, :time_limit, :cancelled, :used_up]
  # The statuses of today's Explore (`Apiary.WorkItems.explore/3`) while the work item is
  # at Explore, its gate included.
  @explore_statuses [
    :queued,
    :running,
    :questions,
    :used_up,
    :no_result,
    :lost,
    :time_limit,
    :cancelled,
    :confirm
  ]

  @stage_events ~w(stage_approve stage_resolve stage_move stage_check)
  # The key of the click's params under which the spend dialog of an accept keeps what it
  # shows that the accept starts (`stage_spend/3`): an atom, which no click sends.
  @dialog_start :dialog_start
  @resolutions %{
    "accept" => :accept,
    "another_round" => :another_round
  }

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :column, shown_column(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:work_items}
      width={if @page, do: "read", else: "work"}
    >
      <:crumb navigate={~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/work"}>
        {gettext("Work items")}
      </:crumb>
      <:crumb patch={
        (@page && tab_path(@current_scope, @number, @tab, @flow)) ||
          (@tab != @home && tab_path(@current_scope, @number, @home, @flow))
      }>
        {gettext("Work item #%{number}", number: @number)}
      </:crumb>

      <:crumb :if={@page}>{page_title(@page)}</:crumb>

      <.review_page
        :if={@page}
        number={@number}
        comment={page_comment(@page)}
        value={@page_value}
        error={@page_error}
        submits={@page_submits}
        cancel={tab_path(@current_scope, @number, @tab, @flow)}
        explore_path={tab_path(@current_scope, @number, :questions)}
        question_numbers={tab_numbers(@questions, @flow)}
      />
      <.work_item_frame :if={!@page} label={gettext("Work item #%{number}", number: @number)}>
        <:header>
          <.work_item_header
            work_item={@item}
            integration={@source.integration}
            link={
              url(~p"/#{@current_scope.organisation}/#{@current_scope.workspace}/work/#{@number}")
            }
            can_close={@can.close}
            can_move_back={Workflow.gate_move?(@flow)}
            can_act={@can.act}
            starts={@side_starts}
            processes={@processes}
            seen={@flow && @flow.stage && @flow.stage.id}
            stage_status={
              if @start,
                do: start_status(@item, @no_pool),
                else: head_status(@flow, @item, @no_pool, @no_fit)
            }
          >
            <:track :if={@flow || @start}>
              <StageComponents.process_track id="work-item-head-stages" page={@flow || @start} />
            </:track>
          </.work_item_header>
          <.uninstalled_notice
            :if={@source.uninstalled}
            integration={@source.integration}
            at={@source.uninstalled_at}
            ticket={!@item.from_change_request}
            item_noun={@source.item_noun}
            now={@now}
          />
          <.close_question
            :if={@asking == :close and @can.close}
            number={@number}
            test={@item.test}
            uninstalled={@source.uninstalled}
            backlog_off={@backlog_off}
          />
          <.end_notice
            work_item={@item}
            integration={@source.integration}
            uninstalled={@source.uninstalled}
            backlog_off={@backlog_off or is_nil(@again_path)}
            again_path={@again_path}
            item_noun={@source.item_noun}
            now={@now}
          />
        </:header>
        <:rail>
          <StageComponents.stage_card
            :if={@flow && !@flow.ended && !one_card?(@flow, @item)}
            page={@flow}
            plain={confirming?(assigns)}
            number={@number}
            look={look_link(assigns)}
            answers_path={answers_path(@current_scope, @number, @flow)}
            column={if !step_card?(@flow, @item), do: @column}
            check={@stage_check}
            notice={if !form_shown?(@flow, @asking, @tab), do: @stage_notice}
            needs_path={needs_path(@flow, @tab, @current_scope, @number)}
            change_noun={@source.change_noun}
            workspace={@current_scope.workspace}
            run_path={&run_page(@current_scope, &1)}
            with_member={@with_member}
            now={@now}
          />
          <StageComponents.start_card
            :if={@start}
            start={@start}
            with_member={@with_member}
            now={@now}
            run={@start.run}
            status={status(@item)}
            error={@start_error}
          />
          <.step_card
            :if={!@start && step_card?(@flow, @item)}
            work_item={@item}
            plain={confirming?(assigns)}
            integration={@source.integration}
            uninstalled={@source.uninstalled}
            backlog_off={@backlog_off}
            can_undo={@can.undo}
            can_act={@can.act}
            can_close={@can.close}
            previous={@previous}
            explore_path={if @tab != :explore, do: tab_path(@current_scope, @number, :explore, @flow)}
            item_noun={@source.item_noun}
            now={@now}
            stage_name={if one_card?(@flow, @item), do: @flow.stage.name}
            no_pool={@no_pool}
            picks_track={track_offer(assigns) != nil}
            track_offer={if @tab == :explore, do: track_offer(assigns)}
            points={waiting_points(@flow)}
            needs_path={needs_path(@flow, @tab, @current_scope, @number)}
            changed={changed_decisions(assigns) != []}
            pick_first={pick_first?(assigns)}
            on_answers={@flow && @flow.on_answers && if(approve_off?(assigns), do: :off, else: :on)}
            error={@confirm_error}
            column={@column}
            with_member={if !@flow || one_card?(@flow, @item), do: @with_member}
          >
            <:badge :if={one_card?(@flow, @item)}>
              <StageComponents.stage_badge page={@flow} quiet={@item[:run][:liveness] == :quiet} />
            </:badge>
          </.step_card>
          <section :if={@kept != []} id="work-item-feedback-kept" class="q-wi-step q-fb-kept">
            <Feedback.comments
              id="work-item-feedback-kept-list"
              comments={@kept}
              heading={gettext("Comments not sent")}
              stage={kept_stage(@tab, @flow)}
            />
          </section>
          <.work_item_details
            work_item={@item}
            ticket={@source.ticket}
            change_request={@source.change_request}
            integration={@source.integration}
            uninstalled={@source.uninstalled}
            item_noun={@source.item_noun}
            collection_noun={@source.collection_noun}
            change_requests={@change_requests}
            change_noun={@source.change_noun}
            change_links={
              %{
                may_act: @can.link_change,
                linkable: @change_linkable,
                open: @change_link,
                unlinked: @change_unlinked,
                focus: @change_focus
              }
            }
            workspace={@current_scope.workspace}
            queued={if !@with_member, do: queued_run(@flow, @item)}
            track={@flow && @flow.track && @flow.offers == [] && @flow.track.name}
            fold={@view.review_comments != []}
            now={@now}
            group={@group}
            members={@members}
            add_path={@add_member_path}
          />
          <.review_comments
            :if={@view.review_comments != []}
            id="work-item-review"
            class="q-rc-rail"
            comments={@view.review_comments}
            reply_path={
              !running?(@item) && acts?(list_tab(@tab, @flow), @flow, @item) && @can_review &&
                (&reply_path(@current_scope, @number, list_tab(@tab, @flow), @flow, &1))
            }
            reading={reading(@item, @tab, @flow)}
            explore_path={tab_path(@current_scope, @number, :questions)}
            question_numbers={tab_numbers(@questions, @flow)}
            level="h2"
            tip="tooltip-right"
          />
        </:rail>
        <:body>
          <div
            :if={
              @flow &&
                (lists_above?(@flow) or stage_notes(@flow) != [] or
                   runs_above?(@flow, @item, @earlier_runs, @artifacts) or
                   (!@flow.explore and needs?(@flow)) or
                   (reading_above?(assigns) and GateReading.any?(@reading)) or
                   move_form?(@flow, @asking))
            }
            id="work-item-flow"
            class="q-wi-flow flex flex-col gap-3"
          >
            <StageComponents.move_block
              :if={move_form?(@flow, @asking)}
              page={@flow}
              number={@number}
              note_criteria={move_criteria(@flow, @live_criteria, @stage_pick)}
              pick={@stage_pick}
              draft={@note_draft}
              cancel={@asking == :move_back}
              notice={@stage_notice}
            />
            <StageComponents.needs_block
              :if={!@flow.explore and needs?(@flow)}
              page={@flow}
              number={@number}
              plain={confirming?(assigns)}
              questions={@questions}
              question_path={if @tab != :questions, do: tab_path(@current_scope, @number, :questions)}
              note_criteria={@note_criteria}
              note_draft={@note_draft}
              locked_from={@note_locked_from}
              pick={@stage_pick}
              notice={@stage_notice}
              class="mb-3"
            />
            <.look
              :if={reading_above?(assigns)}
              {look(assigns)}
            />
            <StageComponents.stage_runs
              :if={runs_above?(@flow, @item, @earlier_runs, @artifacts)}
              runs={@flow.runs}
            />
            <StageComponents.stage_notes notes={stage_notes(@flow)} />
            <.artifacts_section
              :if={lists_above?(@flow)}
              flow={@flow}
              artifacts={@artifacts}
              scope={@current_scope}
              number={@number}
              delivered={@delivered_types}
            />
          </div>
          <.work_item_tabs
            number={@number}
            current={@tab}
            ticket_path={tab_path(@current_scope, @number, :ticket)}
            explore_path={tab_path(@current_scope, @number, :explore)}
            stages={if @start, do: [], else: stage_tabs(@current_scope, @number, @flow)}
            executions_path={(@flow || @start) && tab_path(@current_scope, @number, :executions)}
            questions_path={asked?(@questions) && tab_path(@current_scope, @number, :questions)}
            open_questions={Enum.count(@questions, &(&1.state == :open))}
            thread_path={tab_path(@current_scope, @number, :thread)}
            comment_count={@comment_count}
            item_noun={@source.item_noun}
            ticket={!@item.test}
          />
          <.source_tab
            :if={@tab == :ticket and @source.change_request != nil}
            work_item={@item}
            change_request={@source.change_request}
            text={@source_text}
            integration={@source.integration}
            workspace={@current_scope.workspace}
            item_noun={@source.item_noun}
            now={@now}
          />
          <.ticket_tab
            :if={@tab == :ticket and @source.ticket != nil}
            work_item={@item}
            ticket={@source.ticket}
            comments={@source.comments}
            integration={@source.integration}
            uninstalled={@source.uninstalled}
            item_noun={@source.item_noun}
            now={@now}
            post_again={@may_post_again && "post_again"}
          />
          <.explore_tab
            :if={@tab == :explore}
            work_item={@item}
            earlier_runs={@earlier_runs}
            earlier_take_ins={@view.take_ins}
            proposal={@proposal}
            questions={@view.questions}
            waiting={@view.waiting}
            questions_path={tab_path(@current_scope, @number, :questions)}
            question_numbers={tab_numbers(@questions, @flow)}
            review_comments={@view.review_comments}
            can_act={@can.act and acts?(@tab, @flow, @item)}
            approve={!step_card?(@flow, @item)}
            filled={not tab_filled?(assigns) and not confirming?(assigns)}
            can_change={@can.change and @column != nil and acts?(@tab, @flow, @item)}
            reply_path={
              acts?(@tab, @flow, @item) && @can_review &&
                (&reply_path(@current_scope, @number, :explore, @flow, &1))
            }
            backlog_off={@backlog_off}
            answers={@answers}
            errors={@errors}
            submits={@submits}
            move_error={@confirm_error}
            feedback={@marks}
            proposal_id={
              @proposal && Feedback.version_id(@spot_artifacts, "proposal", "main", @proposal.version)
            }
            item_noun={@source.item_noun}
            now={@now}
            foot={@view.foot}
            sent_back={@view.sent_back}
            verdicts={(@flow && @flow.runs) || []}
            no_pool={@no_pool}
            track_offer={track_offer(assigns)}
            cancel={@cancel}
            outputs={@frames}
            output_lists={@output_lists}
          >
            <:bar :let={output}>
              <.output_bar output={output} viewers={@mockup_viewers} feedback={@marks} />
            </:bar>
            <:row :let={output}>
              <.output_row
                output={output}
                view={@view}
                row={@row}
                artifacts={@artifacts}
                questions={@questions}
                flow={@flow}
                scope={@current_scope}
                number={@number}
                delivered={@delivered_types}
                viewers={@mockup_viewers}
                feedback={@marks}
                changes={changes_of(assigns, output)}
              />
            </:row>
            <:open_questions>
              <.tab_questions
                id="work-item-explore-questions"
                number={@number}
                questions_path={tab_path(@current_scope, @number, :questions)}
                questions={@questions}
                flow={@flow}
                tab={@tab}
                can={@can}
                item={@item}
                form={@column != nil}
                answers={@answers}
                errors={@errors}
                submits={@submits}
                now={@now}
              />
            </:open_questions>
            <:needs :if={@flow && @flow.explore && needs?(@flow)}>
              <StageComponents.needs_block
                page={@flow}
                number={@number}
                plain={confirming?(assigns)}
                questions={@questions}
                question_path={tab_path(@current_scope, @number, :questions)}
                note_criteria={@note_criteria}
                note_draft={@note_draft}
                locked_from={@note_locked_from}
                pick={@stage_pick}
                notice={@stage_notice}
              />
            </:needs>
            <:look :if={reading_here?(assigns)}><.look {look(assigns)} /></:look>
            <:artifacts :if={@flow && (@flow.explore or !@flow.at_explore)}>
              <.artifacts_section
                flow={@flow}
                artifacts={@view.artifacts}
                index={@view.index}
                scope={@current_scope}
                number={@number}
                round={!@flow.explore}
                delivered={@delivered_types}
              />
            </:artifacts>
          </.explore_tab>
          <.stage_tab
            :if={is_binary(@tab) and @view.stage != nil}
            stage={@view.stage}
            work_item={@item}
            runs={@view.runs}
            sessions={@view.sessions}
            sequences={@view.sequences}
            recorded={@view.recorded}
            passed_over={@view.passed_over}
            proposal_version={@view.proposal_version}
            gate_passed={@view.gate_passed}
            sent_back={@view.sent_back}
            sent_to={
              with %{id: id} = to <- @view.sent_to do
                key = StageTab.key(@flow, id)
                %{name: to.name, path: tab_path(@current_scope, @number, key, @flow)}
              end
            }
            track_line={StageTab.track_line(@flow)}
            stage_names={Map.new(@flow.stages, &{&1.id, &1.name})}
            take_ins={@view.take_ins}
            outputs={@frames}
            runs_on_track={StageTab.runs_on_track?(@flow, @view.stage)}
            findings={@findings}
            wrote={@view.wrote}
            output_lists={@output_lists}
            questions={@view.questions}
            waiting={@view.waiting}
            questions_path={tab_path(@current_scope, @number, :questions)}
            question_numbers={tab_numbers(@questions, @flow)}
            review_comments={@view.review_comments}
            current={StageTab.current(@flow) == @tab}
            can_act={@can.act and acts?(@tab, @flow, @item)}
            can_change={@can.change and @column != nil and acts?(@tab, @flow, @item)}
            round_gate={later_gate?(@flow)}
            filled={not tab_filled?(assigns) and not confirming?(assigns)}
            answers={@answers}
            errors={@errors}
            submits={@submits}
            reply_path={
              acts?(@tab, @flow, @item) && @can_review &&
                (&reply_path(@current_scope, @number, @tab, @flow, &1))
            }
            move_error={@confirm_error}
            feedback={@marks}
            record={StageTab.record?(@view.runs, @view.artifacts)}
            verdicts={@flow.runs}
            item_noun={@source.item_noun}
            now={@now}
            cancel={@cancel}
          >
            <:open_questions>
              <.tab_questions
                id="work-item-tab-questions"
                number={@number}
                questions_path={tab_path(@current_scope, @number, :questions)}
                questions={@questions}
                flow={@flow}
                tab={@tab}
                can={@can}
                item={@item}
                form={@column != nil}
                answers={@answers}
                errors={@errors}
                submits={@submits}
                now={@now}
              />
            </:open_questions>
            <:look :if={reading_here?(assigns)}><.look {look(assigns)} /></:look>
            <:artifacts :if={!lists_above?(@flow)}>
              <.artifacts_section
                flow={@flow}
                artifacts={@view.artifacts}
                index={@view.index}
                scope={@current_scope}
                number={@number}
                delivered={@delivered_types}
              />
            </:artifacts>
            <:bar :let={output}>
              <.output_bar output={output} viewers={@mockup_viewers} feedback={@marks} />
            </:bar>
            <:row :let={output}>
              <.output_row
                output={output}
                view={@view}
                row={@row}
                artifacts={@artifacts}
                questions={@questions}
                flow={@flow}
                scope={@current_scope}
                number={@number}
                delivered={@delivered_types}
                viewers={@mockup_viewers}
                feedback={@marks}
                linked={@linked_criterion}
                linked_target={@linked_target}
                opening={@opening}
                changes={changes_of(assigns, output)}
              />
            </:row>
          </.stage_tab>
          <Executions.executions_tab
            :if={@tab == :executions and @executions != nil}
            flow={@flow || @start}
            view={@executions}
          />
          <.questions_tab
            :if={@tab == :questions}
            number={@number}
            questions={@view.questions}
            stages={question_stages(@flow)}
            fallback={question_fallback(@flow)}
            stage_id={stage_id_now(@flow)}
            form={@column != nil and answering?(@can, @item)}
            answers={@answers}
            errors={@errors}
            submits={@submits}
            change={@can.change}
            now={@now}
          />
          <.thread :if={@tab == :thread}>
            <%= for {event, i} <- Enum.with_index(@thread, 1) do %>
              <Comments.comment_line
                :if={event.kind == :comment}
                entry={event}
                scope={@current_scope}
                person={&View.person(@people, &1)}
                deleting={@deleting_comment}
                now={@now}
              />
              <Comments.outside_line
                :if={event.kind == :outside_comment}
                entry={event}
                person={&View.person(@people, &1)}
                offer={offer_for(@comment_offer, event, @asked_comments)}
                reader={@comment_reader}
                named_offers={@named_offers}
                scope={@current_scope}
                integration={@source.integration}
                seen={stage_id_now(@flow)}
                stage={stage_now(@flow)}
                number={@number}
                run_path={&run_page(@current_scope, &1)}
                workflow_names={@comment_workflows}
                now={@now}
              />
              <.thread_event
                :if={event.kind not in [:comment, :outside_comment]}
                id={"work-item-thread-ev-#{i}"}
                integration={@source.integration}
                change_request={@source.change_request}
                workspace={@current_scope.workspace}
                questions_path={tab_path(@current_scope, @number, :questions)}
                numbers={tab_numbers(@questions, @flow)}
                now={@now}
                {event}
              />
            <% end %>
          </.thread>
          <Comments.composer
            :if={@tab == :thread}
            can_comment={@can_comment}
            key={@composer_key}
            value={@composer_value}
            error={@composer_error}
            number={@number}
            workspace={@current_scope.workspace.name}
            reader={View.person(@people, @current_scope.user.id).name}
            item_noun={@source.item_noun}
            filled={not stage_filled?(assigns) and not confirming?(assigns)}
          />
          <.foot_record
            :if={@tab in [:ticket, :thread] and foot(@flow, @item, @earlier_runs) != nil}
            foot={foot(@flow, @item, @earlier_runs)}
            verdicts={@flow.runs}
            number={@number}
            item_noun={@source.item_noun}
            now={@now}
          >
            <.artifacts_section
              flow={@flow}
              artifacts={@artifacts}
              scope={@current_scope}
              number={@number}
              delivered={@delivered_types}
            />
          </.foot_record>
        </:body>
      </.work_item_frame>
      <SpendDialog.dialog :if={@spend} spend={@spend} />
      <MemberComponents.leave_dialog
        :if={@leaving}
        leaving={@leaving}
        return_to="work-item-leave"
      />
    </Layouts.app>
    """
  end

  attr :flow, :map, required: true
  attr :artifacts, :list, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true
  attr :round, :boolean, default: true, doc: "whether a run's writer shows its round"
  attr :index, :list, default: nil, doc: "the approval marks; nil for all of `flow`'s"

  attr :delivered, :list,
    default: [],
    doc: "the delivered types of the work item's process version (`output_label/2`)"

  # The work item's artifacts, with their approval marks.
  defp artifacts_section(assigns) do
    ~H"""
    <section id="work-item-artifacts" class="q-xp-sec" aria-labelledby="work-item-artifacts-h">
      <h3 id="work-item-artifacts-h" class="q-xp-sec-t">{gettext("Artifacts")}</h3>
      <StageComponents.approval_marks index={@index || @flow.index} />
      <ArtifactComponents.list
        id="work-item-artifact-list"
        artifacts={@artifacts}
        scope={@scope}
        number={@number}
        round={@round}
        label={output_label(@delivered)}
      />
    </section>
    """
  end

  attr :output, :map, required: true
  attr :viewers, :map, required: true
  attr :feedback, :map, required: true, doc: "the page's `marks` (`Feedback`)"

  # The controls in the header of an output frame that shows a mockup, with the button that
  # comments on all of it: a click in the frame comments on a place in a screen.
  defp output_bar(assigns) do
    ~H"""
    <ArtifactComponents.mockup_controls
      :if={@viewers[@output.mockup]}
      id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-mockup"}
      version_id={@output.mockup}
      areas={@viewers[@output.mockup].areas}
      commenting={@viewers[@output.mockup].commenting}
    />
    <Feedback.comment_button
      id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-comment"}
      kind="output"
      feedback={@feedback}
      version={@output[:version_id]}
      frame={"work-item-tab-output-#{StageComponents.frame_key(@output)}"}
      words={@output.words}
    />
    """
  end

  attr :output, :map, required: true
  attr :view, :map, required: true
  attr :row, :map, required: true
  attr :artifacts, :list, required: true
  attr :questions, :list, required: true
  attr :flow, :map, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true
  attr :delivered, :list, required: true
  attr :viewers, :map, required: true
  attr :linked, :string, default: nil, doc: "the criterion of the address, `?criterion=<id>`"
  attr :linked_target, :string, default: nil, doc: "its target, `?target=<id>`"
  attr :opening, :boolean, default: false, doc: "whether the page now opens the address"
  attr :feedback, :map, required: true, doc: "the page's `marks` (`Feedback`)"
  attr :changes, :list, required: true, doc: "`changes_of/2`"

  # The body of an output frame with no text, on Explore's tab and on a stage's: the
  # criteria, the verification, the mockup, the changes or the artifact rows.
  defp output_row(assigns) do
    assigns =
      assign(assigns, :frame, "work-item-tab-output-#{StageComponents.frame_key(assigns.output)}")

    ~H"""
    <VerifyTab.criteria_body
      :if={@output.kind == :criteria}
      id={"work-item-tab-output-#{@output.type}-parts"}
      criteria={elem(@output.read, 1)}
      feedback={Feedback.criteria_marks(@feedback, @output[:version_id])}
      version={@output[:version_id]}
      frame={@frame}
      changes={@changes}
    />
    <VerifyTab.verification_body
      :if={@output.kind == :verification}
      id={"work-item-tab-output-#{@output.type}-parts"}
      verifications={elem(@output.read, 1)}
      scope={@scope}
      number={@number}
      answers={matrix_answers(@questions, elem(@output.read, 1), @scope, @number, @flow)}
      accepted={@output[:accepted]}
      linked={@linked}
      linked_target={@linked_target}
      opening={@opening}
      feedback={@feedback}
      criteria_version={Feedback.criteria_version(@artifacts)}
      frame={@frame}
      changes={@changes}
    />
    <ArtifactComponents.view
      :if={@output[:mockup] && @viewers[@output.mockup]}
      id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-mockup"}
      type={%Apiary.Artifacts.Type{name: "mockup", base_view: :mockup}}
      version={%Apiary.Artifacts.Version{public_id: @output.mockup}}
      mockup={@viewers[@output.mockup].index}
      areas={@viewers[@output.mockup].areas}
      commenting={@viewers[@output.mockup].commenting}
      frame_shown={@viewers[@output.mockup].shown}
      seen={@viewers[@output.mockup].seen}
      current={@viewers[@output.mockup].current}
      path={fn _file -> nil end}
      screen_path={
        &ArtifactComponents.mockup_path(
          @scope,
          @number,
          @output.mockup,
          @viewers[@output.mockup].token,
          &1
        )
      }
    >
      <:spot
        :if={spot_here?(@feedback.writing, @output.mockup)}
        id={"work-item-feedback-spot-#{@feedback.writing.n}"}
        x={@feedback.writing.x}
        y={@feedback.writing.y}
      >
        <Feedback.new_comment writing={@feedback.writing} />
      </:spot>
    </ArtifactComponents.view>
    <ul
      :if={@output[:changes]}
      id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-changes"}
      class="grid gap-2 text-[13px]/5"
    >
      <li
        :for={change <- @output.changes}
        id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-change-#{change.id}"}
      >
        <StageComponents.change_title
          id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-title-#{change.id}"}
          title={change.title}
          url={change.url}
          standing={change.standing}
        />
        <span :if={change.mark} class="mt-0.5 block text-[12.5px]/5 text-muted">
          {change.mark}
        </span>
      </li>
    </ul>
    <ArtifactComponents.list
      :if={
        @output.kind not in [:verification, :criteria] and !@output[:changes] and
          !(@output[:mockup] && @viewers[@output.mockup])
      }
      id={"work-item-tab-output-#{StageComponents.frame_key(@output)}-row"}
      artifacts={@artifacts |> row_artifacts(@output, @view, @row) |> at_version(@output, @delivered)}
      scope={@scope}
      number={@number}
      label={output_label(@delivered, standing: StageTab.verify?(@view.stage))}
      source={false}
    />
    """
  end

  attr :read, :map, required: true
  attr :rows, :map, required: true
  attr :scope, :any, required: true
  attr :number, :integer, required: true

  # What to read before an approval (`GateReading.reading/1`), with `look/1`.
  defp look(%{scope: _scope} = assigns) do
    ~H"""
    <GateReading.reading
      read={@read}
      rows={@rows}
      version_path={&ArtifactComponents.version_path(@scope, @number, &1)}
    />
    """
  end

  defp look(%{reading: read} = assigns) do
    %{
      read: read,
      rows: GateReading.rows(assigns.frames, Feedback.criteria_version(assigns.artifacts)),
      scope: assigns.current_scope,
      number: assigns.number
    }
  end

  # Whether the page's tab is that of the stage that waits for an approval.
  defp reading_here?(%{reading: nil}), do: false
  defp reading_here?(%{tab: tab, flow: flow}), do: StageTab.current(flow) == tab

  # Whether what to read before an approval stands above the tabs: the stage that waits has
  # no tab.
  defp reading_above?(%{reading: nil}), do: false
  defp reading_above?(%{flow: flow}), do: StageTab.current(flow) == nil

  # The card's link to what to read before an approval, from another tab, with the heading of
  # its first part; nil where there is nothing to read, or no tab for it.
  defp look_link(%{reading: read, flow: flow, tab: tab} = assigns) do
    heading = GateReading.heading(read)
    key = heading && StageTab.current(flow)

    if key && key != tab do
      path = tab_path(assigns.current_scope, assigns.number, key, flow)
      %{words: heading, path: "#{path}##{GateReading.dom_id()}"}
    end
  end

  # The changes of the acceptance criteria whose rows the frame `output` shows, on the tab of
  # the stage that waits for an approval.
  defp changes_of(assigns, output) do
    shown =
      if output.kind == :verification,
        do: Feedback.criteria_version(assigns.artifacts),
        else: output[:version_id]

    if reading_here?(assigns),
      do:
        Enum.find_value(assigns.reading.compared, [], fn {_name, compared} ->
          compared.version_id == shown && compared.changes
        end),
      else: []
  end

  # Whether the comment being written is on a place in the mockup `version`.
  defp spot_here?(%{frame: nil, version: version}, version), do: true
  defp spot_here?(_writing, _version), do: false

  ## Lifecycle

  @impl true
  def mount(%{"number" => number}, session, socket) do
    scope = socket.assigns.current_scope

    case WorkItems.get_by_number(scope, number) do
      nil ->
        raise ApiaryWeb.NotFound

      row ->
        if connected?(socket) do
          WorkItems.subscribe(scope)
          Apiary.WorkItems.Feedback.subscribe(scope, row)
          if Workflow.on?(scope), do: Workflow.subscribe(scope, row)
        end

        {:ok,
         socket
         |> Comments.mount()
         |> ChangeLinks.mount()
         |> Feedback.mount()
         |> assign(
           row: row,
           work_item: row,
           number: row.number,
           tab: :ticket,
           home: :ticket,
           asking: nil,
           all_comments: false,
           comment_count: 0,
           comment_offer: nil,
           asked_comments: [],
           comment_reader: nil,
           named_offers: %{},
           comment_workflows: %{},
           side_starts: [],
           processes: [],
           answers: %{},
           comment: "",
           track: nil,
           errors: %{},
           form_error: nil,
           submits: 0,
           page: nil,
           asked_page: nil,
           page_value: "",
           page_error: nil,
           page_submits: 0,
           proposal: nil,
           texts: %{},
           questions: [],
           questions_version: nil,
           review_comments: [],
           can_review: false,
           cancel: nil,
           flow: nil,
           start: nil,
           start_error: nil,
           executions: nil,
           gate_recorded: [],
           gate_note: [],
           gate_compared: %{},
           reading: nil,
           artifacts: [],
           view: nil,
           frames: [],
           harness: {nil, nil},
           output_frames: false,
           findings: [],
           output_lists: [],
           output_reads: %{},
           delivered_types: [],
           frame_texts: %{},
           stored_reads: %{},
           live_criteria: [],
           note_criteria: [],
           note_locked_from: nil,
           opened_frames: MapSet.new(),
           mockup_viewers: %{},
           frame_session: MockupViewer.session(socket, session),
           linked_frame: nil,
           linked_criterion: nil,
           linked_target: nil,
           opening: false,
           rejoined: rejoined?(socket),
           errors_kept: false,
           stage_check: nil,
           stage_notice: nil,
           stage_pick: nil,
           note_draft: @empty_draft,
           move_error: nil,
           confirm_error: nil,
           followed_run: nil,
           quiet_timer: nil,
           stop_timer: nil,
           no_pool: nil,
           no_fit: nil,
           pool_listened: MapSet.new(),
           spend: nil,
           with_member: nil,
           leaving: nil,
           may_post_again: Access.can?(scope, :"work_item.take_in", scope.workspace)
         )}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    action = socket.assigns.live_action

    {:noreply,
     socket
     |> assign(
       tab: if(action == :stage, do: params["stage_id"], else: action),
       linked_frame: if(is_binary(params["open"]), do: params["open"]),
       linked_criterion:
         if(action == :stage and is_binary(params["criterion"]), do: params["criterion"]),
       linked_target: if(is_binary(params["target"]), do: params["target"]),
       opening: not socket.assigns.rejoined,
       rejoined: false
     )
     |> then(fn socket ->
       if socket.assigns.errors_kept,
         do: assign(socket, :errors_kept, false),
         else: assign(socket, move_error: nil, confirm_error: nil, form_error: nil, errors: %{})
     end)
     |> ask_page(asked_page(action, params))
     |> read_page()
     |> addressed(params)
     |> opened()
     |> ticketed()
     |> go()}
  end

  # Whether the browser had this page open before the connection was lost: its address is
  # then no newly opened one.
  defp rejoined?(socket), do: match?(%{"_mounts" => n} when n > 0, get_connect_params(socket))

  # The form page of an address on a stage's tab: `?reply=<id>` for Reply to that review
  # comment; nil for none.
  defp asked_page(tab, %{"reply" => id}) when tab in [:explore, :stage] and is_binary(id),
    do: {:reply, id}

  defp asked_page(_tab, _params), do: nil

  # An address that is not the tab it shows. `/explore` under the workflow model patches to
  # the tab of the first stage with a `proposal` output, with its query, or to the work
  # item's address for none; on a first draw it shows that tab, so a link to it loads
  # (`current_tab/1`). A stage with no tab here, and `/questions` of a work item with no
  # question, patch to the work item's address.
  defp addressed(%{redirected: redirected} = socket, _params) when not is_nil(redirected),
    do: socket

  defp addressed(%{assigns: %{live_action: :explore, flow: %{} = flow}} = socket, params) do
    case StageTab.proposal(flow) do
      nil ->
        push_patch(socket, to: tab_path(scope(socket), socket.assigns.number, :open))

      key ->
        if connected?(socket),
          do:
            push_patch(socket,
              to: with_query(tab_path(scope(socket), socket.assigns.number, key, flow), params)
            ),
          else: socket
    end
  end

  # A work item in no stage at the start of its take in has no Explore.
  defp addressed(%{assigns: %{live_action: :explore, start: %{}}} = socket, _params),
    do: push_patch(socket, to: tab_path(scope(socket), socket.assigns.number, :open))

  defp addressed(%{assigns: %{live_action: :questions, questions: questions}} = socket, _params) do
    if asked?(questions),
      do: socket,
      else: push_patch(socket, to: tab_path(scope(socket), socket.assigns.number, :open))
  end

  defp addressed(
         %{assigns: %{live_action: :executions, flow: nil, start: nil}} = socket,
         _params
       ),
       do: push_patch(socket, to: tab_path(scope(socket), socket.assigns.number, :open))

  defp addressed(%{assigns: %{live_action: :stage, flow: flow, tab: tab}} = socket, _params) do
    if flow && StageTab.tab(flow, tab),
      do: socket,
      else: push_patch(socket, to: tab_path(scope(socket), socket.assigns.number, :open))
  end

  defp addressed(socket, _params), do: socket

  # Only a text value is kept: `?reply[]=x` has a list, which no form page reads.
  defp with_query(path, params) do
    case for({"reply", id} <- params, is_binary(id), into: %{}, do: {"reply", id}) do
      query when query == %{} -> path
      query -> path <> "?" <> URI.encode_query(query)
    end
  end

  # Another form page than the one shown before starts with an empty field and no error.
  defp ask_page(%{assigns: %{asked_page: page}} = socket, page), do: socket

  defp ask_page(socket, page),
    do:
      assign(socket,
        asked_page: page,
        page: nil,
        page_value: "",
        page_error: nil,
        page_submits: 0
      )

  # The form page as the work item stands: one the reader may use now, else none, and
  # the address patches back to the tab of the address (`back/1`). A form page already
  # open stays open with its draft for a reader who may still write: while a run of the
  # tab's stage runs, with the line that the run started first under the field
  # (`{:running, run}`). After a confirm, a close or an undo, it stays open with the line
  # that nothing can be sent (`:changed`). Once the reader can send again, that line goes.
  # A reader who loses the right while the work item stays where no run runs, or at the
  # gate of the tab's stage after Explore's, goes back to the tab with no line.
  defp form_page(%{assigns: %{asked_page: nil}} = socket), do: assign(socket, :page, nil)

  # The run that runs is the run of the tab's stage (`reading/3`), whatever the status.
  defp form_page(%{assigns: %{can_review: false, page: {_kind, _comment}}} = socket) do
    %{item: item, row: row, tab: tab, flow: flow} = socket.assigns

    case {reading(item, tab, flow), item} do
      {%{attempt: _attempt} = run, _item} ->
        if Access.can?(scope(socket), :"work_item.review_comment", row),
          do: socket |> assign(:page_error, running(socket, run)) |> open_page(),
          else: back(socket)

      # `can_review` is false at these places only where the reader lost the right: the
      # statuses with no run, and the gate of the tab's stage after Explore's
      # (`can_review?/4`).
      {_none, %{status: status}} ->
        if status in @no_run or lost_at_gate?(tab, flow, item),
          do: back(socket),
          else: assign(socket, :page_error, :changed)
    end
  end

  defp form_page(%{assigns: %{can_review: false}} = socket), do: back(socket)

  defp form_page(%{assigns: %{page_error: {:running, _run}}} = socket),
    do: socket |> assign(:page_error, nil) |> open_page()

  defp form_page(%{assigns: %{page_error: :changed}} = socket),
    do: socket |> assign(:page_error, nil) |> open_page()

  defp form_page(socket), do: open_page(socket)

  # Whether the work item still waits at the gate of the tab's stage, a stage after
  # Explore's. A confirm or an approval moves the work item on, where the next stage may
  # list other approvers, so the reader's right at that stage does not decide the line.
  defp lost_at_gate?(tab, flow, item), do: later_gate?(flow) and acts?(tab, flow, item)

  defp open_page(%{assigns: %{asked_page: {:reply, id}} = assigns} = socket) do
    case acts?(assigns.tab, assigns.flow, assigns.item) &&
           Enum.find(assigns.view.review_comments, &(&1.id == id)) do
      %{} = comment ->
        {path, reads} = criterion_path(comment.on, assigns)
        page = {:reply, Map.put(comment, :words_path, path)}
        assign(socket, page: page, stored_reads: reads)

      _none ->
        back(socket)
    end
  end

  # The address of the row of the criterion that a comment is on, with the frame of the
  # acceptance criteria open: on the tab of the stage that wrote the newest criteria, else
  # of the last stage whose outputs list them, as a later stage's run may write them too.
  # Nil for a comment on no criterion of the criteria `main`, and where neither tab shows
  # it. With `stored_reads`, which has the criteria once read.
  defp criterion_path(
         %{"artifact" => "acceptance-criteria", "criterion" => criterion} = on,
         %{flow: %{} = flow} = assigns
       )
       when not is_map_key(on, "name") do
    {_criteria, version, reads} =
      VerifyTab.newest_criteria(assigns.spot_artifacts, assigns.stored_reads)

    lists = flow.stages |> Enum.reverse() |> Enum.find(&("acceptance-criteria" in &1.outputs))
    stages = [version && (version.stage_id || flow.explore_id), lists && lists.id]

    for id <- Enum.uniq(stages), is_binary(id), reduce: {nil, reads} do
      {nil, reads} -> criterion_path(assigns, id, criterion, reads)
      found -> found
    end
  end

  defp criterion_path(_on, assigns), do: {nil, assigns.stored_reads}

  # `criterion_path/2` on the tab of the stage `id`, whose frame may show an older version
  # than the newest (`recorded/2`).
  defp criterion_path(%{flow: flow, row: row} = assigns, id, criterion, reads) do
    with frame when is_binary(frame) <-
           criteria_frame(flow, id, assigns.current_scope, row.number),
         %{version: version} <-
           Enum.find(
             recorded(assigns, id),
             &match?(%{type: "acceptance-criteria", name: "main"}, &1)
           ) do
      reads = VerifyTab.stored_json(reads, version.public_id, version)
      criteria = Verification.criteria(reads[{:json, version.public_id}])
      {Verification.criterion_text(criteria, criterion) && "#{frame}-parts-#{criterion}", reads}
    else
      _none -> {nil, reads}
    end
  end

  # Back to the tab of the address; `/explore` with no stage card keeps its address.
  defp back(%{assigns: %{tab: tab, flow: flow, number: number}} = socket) do
    socket
    |> assign(page: nil, asked_page: nil)
    |> push_patch(to: tab_path(scope(socket), number, tab, flow))
  end

  defp page_title({:reply, _comment}), do: gettext("Reply")

  defp page_comment({:reply, comment}), do: comment
  defp page_comment(_page), do: nil

  # The address with no tab shows the tab the work item opens on. A later read leaves the
  # tab as it is, so a work item that leaves Explore does not move the reader.
  # `load/1` drew no tab for the address with none, so the tab it opens on is drawn here.
  defp opened(%{assigns: %{tab: :open, home: home}} = socket),
    do: socket |> assign(:tab, home) |> viewed()

  defp opened(socket), do: socket

  # A test work item has no Ticket tab: its address is the tab it opens on.
  defp ticketed(%{assigns: %{row: %{test: true}, live_action: action} = assigns} = socket)
       when action in [:open, :ticket],
       do:
         push_patch(socket,
           to: tab_path(scope(socket), assigns.number, assigns.home, assigns.flow)
         )

  defp ticketed(socket), do: socket

  # The tab the work item opens on. The tab of the stage that waits, with its Open questions
  # frame, while the work item needs answers: its stage waits for them (`flow.state`) and a
  # question is open, or, with no stage card, Explore waits for them. Else, with a stage
  # card: the tab of its current stage while it
  # is live, whatever Explore's status, because a moved-back work item has a confirmation and
  # a stopped run stops at its stage; else the Ticket tab. A test work item has no ticket, so
  # it opens on that tab even after it ended, else on the Thread. With none, Explore's for a
  # test work item and for an open work item with no stage, which is at Explore too
  # (`at_explore?/2`), by its status; else the Ticket tab.
  defp home(row, status, flow, questions) do
    if open?(questions) and waits_for_answers?(status, flow),
      do: if(flow, do: StageTab.current(flow) || :questions, else: :explore),
      else: home(row, status, flow)
  end

  defp waits_for_answers?(status, nil), do: status == :questions
  defp waits_for_answers?(_status, flow), do: flow.state == :waiting_answers and not flow.ended

  defp home(%{test: true}, _status, nil), do: :explore
  defp home(%{test: true}, _status, flow), do: StageTab.current(flow) || :thread

  # A work item taken in from a change request with no stage is not at Explore.
  defp home(%{source_change_request_id: id}, _status, nil) when is_binary(id), do: :ticket

  defp home(_row, status, %{} = flow) do
    if status in [:closed, :undone], do: :ticket, else: StageTab.current(flow) || :ticket
  end

  defp home(row, status, nil) do
    if status in @explore_statuses and at_explore?(row, nil), do: :explore, else: :ticket
  end

  ## What a reader does

  @impl true
  # Start at, on a work item whose start run ended with no stage picked
  # (`Apiary.Stages.start_at/3`). A refusal writes nothing, and says why
  # (`ApiaryWeb.WorkItemComponents.send_error/1`): under the card's Start at, or, where
  # the page read again has no such card, as the page's error. The store out of reach
  # keeps the page as it is; a work item that changed is read again; changed access reads
  # the scope again.
  def handle_event("start_at", %{"start" => %{"stage" => stage_id}}, socket)
      when is_binary(stage_id) do
    case Apiary.Stages.start_at(scope(socket), socket.assigns.row, stage_id) do
      {:ok, _work_item} ->
        {:noreply, socket |> assign(:start_error, nil) |> load()}

      {:error, reason} ->
        {:noreply, start_refused(socket, reason)}
    end
  end

  def handle_event("start_at", _params, socket), do: {:noreply, socket}

  # Cancel of a question: a comment's delete, Move back… or Close work item….
  def handle_event("cancel_question", _params, socket) do
    {:noreply, assign(socket, asking: nil, deleting_comment: nil)}
  end

  # A comment's delete question, once open, closes Close's question and Cancel run's: one
  # red confirmation at a time (`confirming?/1`).
  def handle_event("ask_delete_comment" = event, params, socket) do
    {:noreply, socket} = Comments.handle_event(event, params, socket)

    if socket.assigns.deleting_comment,
      do: {:noreply, socket |> assign(asking: nil, change_link: nil) |> keep_running()},
      else: {:noreply, socket}
  end

  def handle_event(event, params, socket) when event in @comment_events,
    do: Comments.handle_event(event, params, socket)

  # Link a change request's form and Remove link's confirmation, once open, close the
  # page's other questions, as a comment's delete question does.
  def handle_event(event, params, socket) when event in @link_events do
    case ChangeLinks.handle_event(event, params, socket) do
      {:open, socket} ->
        {:noreply, socket |> assign(asking: nil, deleting_comment: nil) |> keep_running()}

      {:ok, socket} ->
        {:noreply, socket}

      {:read, socket} ->
        {:noreply, refresh(socket)}
    end
  end

  # A draft starts no run, so it skips the read of every process version that `asked/3`
  # makes: a person who types sends many.
  def handle_event(event, %{"number" => _number} = params, socket)
      when event in ["answer_draft", "page_draft"],
      do: action(event, params, socket, :act)

  def handle_event(event, %{"number" => _number} = params, socket) when event in @actions,
    do: action(event, params, socket, :ask)

  def handle_event(event, %{"number" => _number} = params, socket) when event in @stage_events,
    do: stage_action(event, params, socket, :ask)

  # Confirm in the spend's dialog: the action of the click that opened it, checked again
  # as a click is (`ApiaryWeb.SpendDialog`).
  # A confirm that sends another process version than the dialog shows acts in none: the
  # dialog shows that version's instead (`SpendDialog.shown?/2`).
  def handle_event("spend_confirm", params, socket) do
    %{spend: spend} = socket.assigns

    if spend && not SpendDialog.shown?(spend, params),
      do:
        {:noreply, assign(socket, :spend, SpendDialog.version(spend, params["process_version"]))},
      else: confirmed(spend, params, socket)
  end

  def handle_event("spend_cancel", _params, socket), do: {:noreply, assign(socket, :spend, nil)}

  # A caption of Verify's film for the line under it, which the `VerifyFilm` hook writes:
  # its words without Markdown marks.
  def handle_event("film_line", %{"text" => text}, socket) when is_binary(text),
    do: {:reply, %{text: text |> Markdown.inline() |> plain_text()}, socket}

  # The switch Show clickable areas of a mockup's frame on a stage's tab.
  def handle_event("mockup-areas", %{"id" => id}, socket) do
    case socket.assigns.mockup_viewers do
      %{^id => viewer} ->
        {:noreply,
         update(socket, :mockup_viewers, &Map.put(&1, id, MockupViewer.toggle(socket, viewer)))}

      _none ->
        {:noreply, socket}
    end
  end

  # The switch Comment of a mockup.
  def handle_event("mockup-comment", %{"id" => id}, socket) do
    case socket.assigns.mockup_viewers do
      %{^id => viewer} ->
        {:noreply,
         update(socket, :mockup_viewers, &Map.put(&1, id, MockupViewer.comment(socket, viewer)))}

      _none ->
        {:noreply, socket}
    end
  end

  # A comment on an output, before it is sent (`Feedback`).
  def handle_event("feedback_go", %{"id" => id}, socket),
    do: {:noreply, socket |> assign(:going, id) |> go()}

  # The form of a comment that was open as the connection was lost: its output's frame opens
  # first, as the page has no text of a fold.
  def handle_event("feedback_recover", params, socket) do
    at = Feedback.recovered(params)
    frame = Enum.find(socket.assigns.frames, &frame_at?(&1, at))

    socket =
      if frame,
        do:
          socket
          |> update(:opened_frames, &MapSet.put(&1, {frame.type, frame[:name] || "main"}))
          |> viewed(),
        else: socket

    {:noreply, "feedback_recover" |> Feedback.handle_event(params, socket) |> feedback()}
  end

  def handle_event(event, params, socket) when event in @feedback_events,
    do:
      {:noreply,
       event
       |> Feedback.handle_event(params, socket)
       |> feedback(if(event == "feedback_draft", do: :typed, else: :read))}

  # The form of "Comment on <stage>" as it was when the connection was lost, with what its text
  # is on.
  def handle_event("answer_recover", params, socket),
    do:
      handle_event(
        "answer_draft",
        params,
        Feedback.handle_event("feedback_about", params, socket)
      )

  # The screen a mockup's frame shows, from the page itself after it was not connected.
  def handle_event("mockup-shown", %{"id" => id, "screen" => screen}, socket) do
    case socket.assigns.mockup_viewers do
      %{^id => viewer} ->
        {:noreply,
         update(socket, :mockup_viewers, &Map.put(&1, id, MockupViewer.shown(viewer, screen)))}

      _none ->
        {:noreply, socket}
    end
  end

  # A change of the form of the block "Your decision on <stage>": the stage that Move back
  # stands for, which the hint under the boxes follows (`escalation_locked_from/3`),
  # and the note and the ticks, which the page renders again as they were. A change sent
  # for another stage, or before the escalation ended, is not kept (`form_now?/3`).
  def handle_event("stage_escalation_change", params, socket) do
    if form_now?(socket, params, :escalated) do
      %{flow: flow, note_criteria: criteria, note_draft: draft} = socket.assigns
      pick = if is_binary(params["stage"]), do: params["stage"], else: socket.assigns.stage_pick

      {:noreply,
       assign(socket,
         stage_pick: pick,
         note_draft: drafted(params, draft),
         note_locked_from: escalation_locked_from(flow, pick, criteria)
       )}
    else
      {:noreply, socket}
    end
  end

  # A change of Move back's form, while the stage waits for inputs or open at the gate: the
  # criteria under the note follow the stage picked in the list, and the page renders the
  # note and the ticks again as they were. A change sent for another stage, or before the
  # wait or the gate ended, is not kept.
  def handle_event("stage_move_change", %{"stage" => stage} = params, socket)
      when is_binary(stage) do
    %{flow: flow, live_criteria: live, note_draft: draft} = socket.assigns

    if form_now?(socket, params, :waiting_inputs) or form_now?(socket, params, :at_gate) do
      {:noreply,
       assign(socket,
         stage_pick: stage,
         note_criteria: note_criteria(flow, live, stage),
         note_draft: drafted(params, draft)
       )}
    else
      {:noreply, socket}
    end
  end

  # The process version picked in the spend's dialog, which changes the run that starts.
  def handle_event("spend_version", params, %{assigns: %{spend: %{} = spend}} = socket),
    do: {:noreply, assign(socket, :spend, SpendDialog.version(spend, params["process_version"]))}

  def handle_event("spend_version", _params, socket), do: {:noreply, socket}

  def handle_event("show_earlier_comments", _params, socket),
    do: {:noreply, socket |> assign(:all_comments, true) |> load()}

  # Post again on a member's comment not posted: the page read again; for a person who may
  # not take tickets in, who may, in a flash. A comment posted or gone meanwhile shows as
  # it is.
  def handle_event("post_again", %{"comment" => comment_id}, socket)
      when is_binary(comment_id) do
    scope = scope(socket)

    case Apiary.Sources.post_again(scope, comment_id) do
      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(:error, ApiaryWeb.BacklogComponents.take_in_who_may(scope))
         |> load()}

      _posting_or_not ->
        {:noreply, load(socket)}
    end
  end

  # Cancel run on the line of a running run, or of a lost run that may still attach again:
  # its inline confirm opens, and Don't cancel closes it. The cancel, then the page read
  # again; a refusal closes the confirm too, and the run's line shows why there is nothing
  # to cancel.
  def handle_event("ask_cancel_run", %{"run" => id}, socket) when is_binary(id) do
    scope = scope(socket)

    case running_run(scope, id) do
      %Run{} = run ->
        write = Apiary.Runs.Cancel.write_run?(scope.workspace, run)

        # One red confirmation at a time: Close's question and a comment's delete close.
        {:noreply,
         socket
         |> update(:cancel, &%{&1 | confirm: id, write: write})
         |> assign(asking: nil, deleting_comment: nil, change_link: nil)}

      nil ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("keep_running", _params, socket), do: {:noreply, keep_running(socket)}

  def handle_event("cancel_run", %{"run" => id}, socket) when is_binary(id) do
    scope = scope(socket)
    if run = running_run(scope, id), do: Runs.cancel(scope, run)

    {:noreply, socket |> update(:cancel, &%{&1 | confirm: nil, write: false}) |> load()}
  end

  # Free work item, or Hand back for the member who has it: its dialog
  # (`ApiaryWeb.MemberComponents`).
  def handle_event("ask_leave", _params, socket) do
    socket = MemberComponents.ask(socket, socket.assigns.number)
    {:noreply, if(socket.assigns.leaving, do: socket, else: load(socket))}
  end

  def handle_event("keep_with_member", _params, socket),
    do: {:noreply, assign(socket, :leaving, nil)}

  def handle_event("leave_member", _params, socket),
    do: {:noreply, socket |> MemberComponents.leave(socket.assigns.number) |> load()}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Cancel run's inline confirm closed, where the page has one.
  defp keep_running(%{assigns: %{cancel: %{}}} = socket),
    do: update(socket, :cancel, &%{&1 | confirm: nil, write: false})

  defp keep_running(socket), do: socket

  # The run `public_id` of the reader's workspace; nil too for the run of a member, which
  # is left with its work item (`ApiaryWeb.MemberComponents`).
  defp running_run(scope, public_id) do
    run =
      Apiary.Repo.get_by(Run,
        public_id: public_id,
        organisation_id: scope.organisation.id,
        workspace_id: scope.workspace.id
      )

    if not Run.member?(run), do: run
  end

  # The tabs' `cancel` (`ApiaryWeb.WorkItemComponents.explore_tab/1`): whether the reader
  # may cancel a run, and the confirm open, which a reload keeps while its run may still
  # be cancelled (`Apiary.Runs.Cancel.cancellable?/1`). Once the run ends, its line has no
  # confirm, so the confirm closes and the page's filled button comes back
  # (`confirming?/1`).
  defp cancel(scope, open) do
    confirm = open && open.confirm && still_cancellable(scope, open.confirm)

    %{
      can: Access.can?(scope, :"run.cancel", scope.workspace),
      workspace_id: scope.workspace.id,
      confirm: confirm,
      write: (confirm && open.write) || false
    }
  end

  defp still_cancellable(scope, id) do
    case running_run(scope, id) do
      %Run{} = run -> if Apiary.Runs.Cancel.cancellable?(run), do: id
      nil -> nil
    end
  end

  # An action of the page, with `:ask` from a click: where it starts a run, the spend's
  # dialog opens and nothing else happens (`spend/3`); with `:act`, from the dialog's
  # Confirm, it acts.
  defp action(event, %{"number" => number} = params, socket, mode) do
    # While the stage runner holds an escalation, the block's Run Explore again runs Explore
    # again.
    held? =
      event == "explore_again" and
        escalated?(socket.assigns[:flow], status(socket.assigns[:item]))

    if number == Integer.to_string(socket.assigns.number) and not held?,
      do:
        ask_or(mode, event, params, assign(socket, move_error: nil, confirm_error: nil), &act/3),
      else: {:noreply, socket}
  end

  defp action(_event, _params, socket, _mode), do: {:noreply, socket}

  defp stage_action(event, %{"number" => number} = params, socket, mode) do
    if number == Integer.to_string(socket.assigns.number) and socket.assigns.flow,
      do: ask_or(mode, event, params, socket, &stage_act/3),
      else: {:noreply, socket}
  end

  defp stage_action(_event, _params, socket, _mode), do: {:noreply, socket}

  defp ask_or(:act, event, params, socket, act), do: act.(event, params, socket)

  defp ask_or(:ask, event, params, socket, act) do
    if spend = asked(event, params, socket) do
      {:noreply, assign(socket, :spend, spend)}
    else
      in_version(socket, event, params, fn ->
        case runless(event, params, socket) do
          nil -> act.(event, params, socket)
          spend -> {:noreply, assign(socket, :spend, spend)}
        end
      end)
    end
  end

  # The dialog of an act that starts no run and has an effect the page says nowhere else: a
  # switch to a track the page offers, and the accept of a review whose verdict has a kind
  # Qory Apiary does not know (`accept_effect/1`); nil for any other act, which acts at
  # once, and for a click on a stage the work item has left.
  defp runless("stage_resolve", params, socket) do
    seen = text(params["seen"])

    if seen == current_stage(socket) and Stages.at_stage?(socket.assigns.row, seen),
      do: runless_spend(params, socket)
  end

  defp runless(_event, _params, _socket), do: nil

  defp runless_spend(%{"switch" => id} = params, socket) when is_binary(id) do
    if track = Enum.find(socket.assigns.flow.switch, &(&1.id == id)),
      do: SpendDialog.ask("stage_resolve", params, [line: nil] ++ switch_words(track))
  end

  defp runless_spend(%{"how" => "accept"} = params, %{assigns: %{flow: flow}} = socket) do
    if accept_effect(flow) && flow.can_decide && flow.escalation.accept,
      do: accept_spend(params, socket, Stages.accept_starts(socket.assigns.row), nil)
  end

  defp runless_spend(_params, _socket), do: nil

  # `fun`, a member's act, in the trial picked in the dialog (`"process_version"` of
  # `params`, `Apiary.Stages.pick/2`), else in the workspace's current version, or where
  # only a trial has the work item's stage, in that trial, if the member may pick it.
  defp in_version(socket, event, params, fun) do
    case picked_version(scope(socket), params) || only_trial(socket, event) do
      nil ->
        fun.()

      {:ok, version} ->
        Stages.in_version(version, fun)

      {:error, :not_a_trial} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("That version is no longer a trial."))
         |> refresh()}

      {:error, _reason} ->
        {:noreply, refresh(socket)}
    end
  end

  # A move leaves the stage for one of the current version.
  defp only_trial(_socket, "stage_move"), do: nil

  defp only_trial(%{assigns: %{flow: %{only_trial: true, version: number}}} = socket, _event) do
    with {:error, _reason} <- Stages.pick(scope(socket), number), do: nil
  end

  defp only_trial(_socket, _event), do: nil

  defp picked_version(scope, params) do
    with number when is_binary(number) <- params["process_version"],
         {number, ""} <- Integer.parse(number) do
      Stages.pick(scope, number)
    else
      _current -> nil
    end
  end

  ## The spends

  # Confirm in the spend's dialog: the action of the click that opened it, checked again
  # as a click is (`ApiaryWeb.SpendDialog`).
  defp confirmed(spend, params, socket) do
    case SpendDialog.take(spend, params) do
      nil ->
        {:noreply, socket}

      {event, params} ->
        socket = assign(socket, :spend, nil)

        in_version(socket, event, params, fn ->
          if event in @actions,
            do: action(event, params, socket, :act),
            else: stage_action(event, params, socket, :act)
        end)
    end
  end

  # The dialog of `spend/3`, with the field Process version while the workspace has a trial
  # and the reader may pick one (`Apiary.Stages.pick/2`): the current version and each trial
  # in which the act starts a run. Where it starts none in the current version, that
  # version's dialog has no line; it is left out where it has no such stage.
  defp asked(event, params, socket) do
    case trials(socket) do
      [] ->
        spend(event, params, socket)

      trials ->
        current = Processes.current(scope(socket).workspace)

        trials =
          for trial <- trials,
              spend = spend_in(trial, event, params, socket),
              do: {trial.number, spend}

        SpendDialog.choose(
          spend_in(current, event, params, socket) ||
            no_run(current, event, params, trials, socket),
          trials
        )
    end
  end

  # The dialog of an act that starts a run in a trial and none in `current`.
  defp no_run(_current, _event, _params, [], _socket), do: nil

  defp no_run(current, event, params, [{_number, spend} | _trials], socket) do
    stage_id =
      if event == "stage_move", do: params["stage"], else: stage_id_now(socket.assigns.flow)

    cond do
      is_binary(stage_id) and is_nil(Processes.stage(current, stage_id)) ->
        nil

      # The trial's start is not what this accept starts: the dialog shows and keeps the
      # current version's.
      params["how"] == "accept" ->
        start =
          current
          |> Stages.in_version(fn -> Stages.accept_starts(socket.assigns.row) end)
          |> dialog_start(socket)

        entry = start.entry && Stages.workflow_name(page_names(socket), start.entry)

        SpendDialog.without_run(%{
          spend
          | title: StageComponents.accept_title(entry),
            action: StageComponents.accept_label(entry),
            params: Map.put(spend.params, @dialog_start, start)
        })

      true ->
        SpendDialog.without_run(spend)
    end
  end

  defp trials(socket) do
    %{workspace: workspace} = scope = scope(socket)

    if Stages.on?() and Access.can?(scope, :"process.edit", workspace),
      do: Processes.trials(workspace),
      else: []
  end

  # An act that runs the stage again starts none in a version without the stage.
  defp spend_in(version, event, params, socket) do
    stage_id = stage_id_now(socket.assigns.flow)

    again? =
      event == "explore_again" or params["how"] == "another_round" or
        (event == "send" and match?(%{act: :next_run}, socket.assigns.plan))

    if is_nil(stage_id) or not again? or Processes.stage(version, stage_id),
      do: Stages.in_version(version, fn -> spend(event, params, socket) end)
  end

  # The dialog a click of `event` opens before it acts, or nil where the click starts no
  # run. Run Explore again and the stage card's Run <stage> again start one on every
  # click, and Send where it sends something,
  # but for a question of a process that starts besides at take in whose answer starts
  # none (`no_run?/3`).
  # Confirm, Approve, Send at a gate, Accept as it is, Move back and Check the harness
  # again start one where the stage they enter or run again starts a run, as the stage runner finds
  # it at the click (`Apiary.Stages.starts_in/4`): a stage with no workflow starts none. A
  # click that acts on nothing, as Send with an error in an answer, opens none.
  defp spend("explore_again", params, socket) do
    SpendDialog.ask("explore_again", params,
      title: rerun_title(explore_name(socket.assigns.flow)),
      action: rerun_label(explore_name(socket.assigns.flow)),
      line: run_line(socket, :next_run),
      return_to: "work-item-step-again"
    )
  end

  defp spend("send", params, socket) do
    seen? = text(params["seen"]) == socket.assigns.row.stage_id

    with true <- seen?,
         {:ok, _answers} <- draft_answers(socket),
         # Read again: the page's is of the first letter typed (`plan/2`).
         %{possible: :ok, starts: starts} = plan <- plan(socket, :read),
         # One line for each run, on the row of the process that it runs.
         [_ | _] = lines <-
           for({row, act, noted} <- starts, do: send_line(assign(socket, :row, row), act, noted))
           |> Enum.flat_map(&if(&1 == :none, do: [], else: [elem(&1, 1)])) do
      words = Feedback.send_words(plan)

      SpendDialog.ask("send", params,
        title: gettext("%{send}?", send: words),
        action: words,
        # No line while a member has the work item (`run_words/2`).
        line: if(Enum.all?(lines), do: Enum.intersperse(lines, " ")),
        return_to: "work-item-feedback-send"
      )
    else
      _none -> nil
    end
  end

  defp spend("confirm", params, socket) do
    if not approve_waits?(socket.assigns) do
      answers = approve_answers(socket.assigns)

      ask_if_run("confirm", params, socket, if(answers == [], do: :confirm, else: :approve),
        read: Keyword.merge([track: picked_track(socket), attempt: run_attempt(socket)], answers),
        title: gettext("Approve the proposal?"),
        action: gettext("Approve"),
        return_to: approve_button(socket.assigns)
      )
    end
  end

  # Run <stage> again on a comment from outside, where it starts a run
  # (`Apiary.Stages.comment_starts/1`), with the comment as its note. A click on a stage the work item has left opens
  # none, as at the stage card: the act shows the notice.
  defp spend("comment_round", %{"fact" => fact} = params, socket) when is_binary(fact) do
    seen = text(params["seen"])

    with true <- seen == current_stage(socket) and Stages.at_stage?(socket.assigns.row, seen),
         {:run, _workflow, _stage} = run <- Stages.comment_starts(socket.assigns.row) do
      SpendDialog.ask("comment_round", params,
        title: gettext("Run %{stage} again?", stage: stage_now(socket.assigns.flow)),
        action: gettext("Run %{stage} again", stage: stage_now(socket.assigns.flow)),
        line: workflow_line(socket, run),
        return_to: "work-item-thread-oc-#{fact}-round"
      )
    else
      _none -> nil
    end
  end

  # A start of a process from the header's More, where it queues a run
  # (`Apiary.Stages.member_start_queues?/1`); while a run of the work item goes on, the
  # click opens none, and the start joins its process's run or gets its own. A click on a
  # stage the work item has left, or on an entry the page does not offer, opens none: the
  # act refreshes the page.
  defp spend("side_start", %{"entry" => entry} = params, socket) when is_binary(entry) do
    with true <- text(params["seen"]) == current_stage(socket),
         %{name: name, open: nil} <- Enum.find(socket.assigns.side_starts, &(&1.id == entry)),
         true <- Stages.member_start_queues?(socket.assigns.row) do
      SpendDialog.ask("side_start", params,
        title: gettext("Run %{process}?", process: name),
        action: gettext("Run %{process}", process: name),
        line: nil,
        return_to: "work-item-head-more-button"
      )
    else
      _none -> nil
    end
  end

  # Start a run on a comment of a change request linked to the work item, where the page
  # offers it (`named_offers/3`): the run of its entry, as the line of a process that
  # starts besides at take in. A click on a stage the work item has left opens none: the
  # act shows the notice.
  defp spend("named_round", %{"fact" => fact} = params, socket) when is_binary(fact) do
    seen = text(params["seen"])

    with true <- seen == current_stage(socket) and Stages.at_stage?(socket.assigns.row, seen),
         {:ok, workflow} <- socket.assigns.named_offers[fact],
         %{comment: %{change: %{line: line, noun: noun}}} <- outside_entry(socket, fact) do
      ref = ChangeRequestComponents.ref(line.ref, noun)

      SpendDialog.ask("named_round", params,
        title: gettext("Start a run on %{ref}?", ref: ref),
        action: gettext("Start a run on %{ref}", ref: ref),
        line: workflow_line(socket, {:run, workflow, nil}),
        return_to: "work-item-thread-oc-#{fact}-start"
      )
    else
      _none -> nil
    end
  end

  # A click on a stage the work item has left opens none: the act shows the notice.
  defp spend(event, params, socket) when event in @stage_events do
    seen = text(params["seen"])

    if seen == current_stage(socket) and Stages.at_stage?(socket.assigns.row, seen),
      do: stage_spend(event, params, socket)
  end

  defp spend(_event, _params, _socket), do: nil

  # The line of the run that Send starts; `:none` where it starts none.
  defp send_line(socket, :next_run, noted),
    do:
      if(no_run?(socket, :next_run, noted),
        do: :none,
        else: {:ok, run_line(socket, :next_run, noted)}
      )

  defp send_line(socket, :request_changes, noted) do
    case Stages.starts_in(socket.assigns.row, :request_changes, noted) do
      {:run, _workflow, _stage} = run -> {:ok, workflow_line(socket, run)}
      :none -> :none
    end
  end

  # The params of a Move back menu item (`move_back`) as the Move back button sends them.
  defp moved_back(params, stage),
    do: params |> Map.delete("move_back") |> Map.merge(%{"how" => "move_back", "stage" => stage})

  # Approve at Confirm: on the step card, or under the proposal where the page shows none.
  defp approve_button(%{flow: flow, item: item}) do
    if step_card?(flow, item), do: "work-item-step-go", else: "work-item-explore-gate-go"
  end

  # The refusal of a send because `run` started first, with the name of the stage it runs,
  # which the line shows (`WorkItemComponents.send_error/1`).
  defp running(socket, run),
    do: {:running, Map.put(run || %{}, :stage_name, stage_now(socket.assigns.flow))}

  # The refusal of Send: the run that started first is the stage's, or one of another
  # process that the send would run (`Apiary.Stages.running_beside/2`).
  defp send_running(%{assigns: %{row: row, item: item}} = socket) do
    rows =
      for {at, _act, _noted} <- Map.get(plan(socket, :read), :starts, []),
          do: Stages.process_row(at)

    case Stages.running_beside(row, rows) do
      nil -> running(socket, item.run)
      stage -> {:running, %{stage_name: stage}}
    end
  end

  # Approve while it is off (`stage_act/3`) opens none.
  defp stage_spend("stage_approve", params, socket) do
    if approve_off?(socket.assigns), do: nil, else: approve_spend(params, socket)
  end

  # The title, the button and the line come from one step of the stage runner at the
  # click (`Apiary.Stages.accept_starts/1`): the entry's name, else Accept as it is
  # (`StageComponents.accept_label/1`), and the run's workflow. The dialog keeps what it
  # shows that the accept starts (`@dialog_start`), which the accept checks.
  defp stage_spend("stage_resolve", %{"how" => "accept"} = params, socket) do
    case Stages.accept_starts(socket.assigns.row) do
      %{run: {:run, _workflow, _stage} = run} = starts ->
        accept_spend(params, socket, starts, workflow_line(socket, run))

      %{run: :none} ->
        nil
    end
  end

  # The button and the title name the workflow that the another round starts with the note
  # of the click, or with none (`again_label/2`, `again_title/2`). A paused escalation's
  # Run <stage> again carries no note (`paused?/1`).
  defp stage_spend("stage_resolve", %{"how" => "another_round"} = params, socket) do
    run = again_run(socket, note(params) != nil and not paused?(socket.assigns.flow))

    # A question of a process that starts besides at take in that starts no run acts at
    # once, as `no_run?/3` says.
    if not (run == :none and Stages.list_question?(socket.assigns.row)) do
      SpendDialog.ask("stage_resolve", params,
        title: again_title(socket, run),
        action: again_label(socket, run),
        line: run_words(socket, run),
        return_to: "work-item-stage-escalation-another"
      )
    end
  end

  defp stage_spend("stage_resolve", %{"switch" => id} = params, socket) when is_binary(id) do
    track = Enum.find(socket.assigns.flow.switch, %{id: id, name: id}, &(&1.id == id))
    ask_if_run("stage_resolve", params, socket, {:switch, id}, switch_words(track))
  end

  # A Move back menu item sends its stage as `move_back`, read as the button's `how` and
  # `stage`.
  defp stage_spend("stage_resolve", %{"move_back" => stage} = params, socket)
       when is_binary(stage),
       do: stage_spend("stage_resolve", moved_back(params, stage), socket)

  # A Move back to a stage that the block's list does not offer opens none: the act refuses
  # it (`Workflow.decide/5`).
  defp stage_spend("stage_resolve", %{"how" => "move_back", "stage" => stage} = params, socket)
       when is_binary(stage) do
    flow = socket.assigns.flow

    if Workflow.back?(flow, stage) do
      {title, action} =
        if stage == flow.stage.id,
          do:
            {gettext("Restart %{stage}?", stage: flow.stage.name),
             StageComponents.restart_label(flow.stage.name)},
          else: {move_title(flow, stage), gettext("Move back")}

      ask_if_run("stage_resolve", params, socket, {:move_back, stage},
        title: title,
        action: action,
        return_to: "work-item-stage-escalation-move"
      )
    end
  end

  defp stage_spend("stage_move", %{"stage" => stage} = params, socket) when is_binary(stage) do
    flow = socket.assigns.flow

    if Workflow.earlier?(flow, stage) do
      ask_if_run("stage_move", params, socket, {:move, stage},
        title: if(flow.removed, do: gettext("Move?"), else: move_title(flow, stage)),
        action: if(flow.removed, do: gettext("Move"), else: gettext("Move back")),
        return_to: "work-item-stage-move-go"
      )
    end
  end

  defp stage_spend("stage_check", params, socket) do
    ask_if_run("stage_check", params, socket, :found,
      title: gettext("Check the harness again?"),
      action: gettext("Check the harness again"),
      return_to: "work-item-stage-check-go"
    )
  end

  defp stage_spend(_event, _params, _socket), do: nil

  # The dialog of an accept that starts `starts` (`Apiary.Stages.accept_starts/1`), with
  # `line`, nil where it starts no run.
  defp accept_spend(params, socket, %{entry: entry} = starts, line) do
    entry = entry && Stages.workflow_name(page_names(socket), entry)

    SpendDialog.ask(
      "stage_resolve",
      Map.put(params, @dialog_start, dialog_start(starts, socket)),
      title: StageComponents.accept_title(entry),
      action: StageComponents.accept_label(entry),
      line: line,
      effect: accept_effect(socket.assigns.flow),
      return_to: "work-item-stage-escalation-accept"
    )
  end

  # What an accept of a review whose verdict has a kind Qory Apiary does not know leaves
  # (`StageComponents.review?/1`); nil for any other accept.
  defp accept_effect(flow) do
    if StageComponents.review?(flow) do
      count = length(flow.escalation.points)

      ngettext(
        "%{stage} counts as passed, and this problem stays open.",
        "%{stage} counts as passed, and these %{number} problems stay open.",
        count,
        number: Format.number(count),
        stage: flow.stage.name
      )
    end
  end

  # The words of a switch's dialog, for ask/3 of `ApiaryWeb.SpendDialog`.
  defp switch_words(track) do
    [
      title: gettext("Switch to %{track}?", track: track.name),
      action: StageComponents.switch_label(track),
      effect:
        track[:gate] && gettext("Approvals after %{gate} no longer count.", gate: track.gate),
      return_to: "work-item-stage-escalation-switch-#{track.id}"
    ]
  end

  defp approve_spend(params, socket) do
    ask_if_run("stage_approve", params, socket, :approve,
      read: [track: text(params["track"])] ++ approve_answers(socket.assigns),
      title: gettext("Approve this stage?"),
      action: gettext("Approve"),
      return_to: "work-item-stage-gate-approve-go"
    )
  end

  defp move_title(%{earlier: earlier}, id) do
    %{name: name} = Enum.find(earlier, &(&1.id == id))
    gettext("Move back to %{stage}?", stage: name)
  end

  # The dialog of `event` where `act` starts a run, named by the stage the run starts in
  # (`Apiary.Stages.starts_in/4`); else nil. With the note of the click (`params["note"]`)
  # or none, as the act stores it: a note is feedback where a stage has `{feedback: new}`,
  # so whether the act starts a run can differ. `read` in `opts` is what the act takes
  # beside its note, such as the track Approve records.
  defp ask_if_run(event, params, socket, act, opts) do
    {read, opts} = Keyword.pop(opts, :read, [])

    case Stages.starts_in(socket.assigns.row, act, note(params) != nil, read) do
      {:run, _workflow, _stage} = run ->
        SpendDialog.ask(event, params, [line: workflow_line(socket, run)] ++ opts)

      :none ->
        nil
    end
  end

  # The line of a run of `workflow` in the stage named `stage`, nil for a run of a process
  # that starts besides at take in, at a gate; nil while a member has the work item, whose
  # runs wait for the member.
  defp workflow_line(%{assigns: %{with_member: %{}}}, _run), do: nil

  defp workflow_line(socket, {:run, workflow, nil}),
    do: SpendDialog.process_line(workflow, page_names(socket))

  defp workflow_line(socket, {:run, workflow, stage}),
    do: SpendDialog.run_line({:workflow, workflow, stage}, scope(socket).workspace)

  # Whether `act`, with a note or a comment for `noted`, answers a question of a run of a
  # process that starts besides at take in and starts no run.
  defp no_run?(socket, act, noted) do
    row = socket.assigns.row
    Stages.starts_in(row, act, noted) == :none and Stages.list_question?(row)
  end

  # What `act` starts, with a note or a comment for `noted` (`Apiary.Stages.starts_in/4`):
  # a run of its workflow in its stage where the stage runner finds it, else the next run
  # of the work item's stage, or of Explore with no stage.
  defp run_line(socket, act, noted \\ false),
    do: run_words(socket, Stages.starts_in(socket.assigns.row, act, noted))

  # The line of `run`, what an act starts (`Apiary.Stages.starts_in/4`); nil while a member
  # has the work item, as `workflow_line/2`.
  defp run_words(%{assigns: %{with_member: %{}}}, _run), do: nil

  defp run_words(socket, run) do
    what =
      case run do
        {:run, workflow, stage} -> {:workflow, workflow, stage}
        :none -> {:stage, stage_now(socket.assigns.flow)}
      end

    SpendDialog.run_line(what, scope(socket).workspace)
  end

  # What Run another round starts, with a note for `noted`: as the card read it, where it
  # did (`runs` of the escalation's `again`, `ApiaryWeb.WorkItemLive.Workflow`), else read
  # now (`Apiary.Stages.starts_in/4`).
  defp again_run(socket, noted) do
    case socket.assigns.flow do
      %{escalation: %{again: %{runs: %{^noted => run}}}} -> run
      flow -> Stages.starts_in(socket.assigns.row, Workflow.again_act(flow), noted)
    end
  end

  # The label of Run another round and the title of its dialog, for `run`, what it starts
  # (`again_run/2`): the workflow, as the card's button names it.
  defp again_label(socket, run),
    do: StageComponents.again_label(again_workflow(socket, run), stage_now(socket.assigns.flow))

  defp again_title(socket, run),
    do: StageComponents.again_title(again_workflow(socket, run), stage_now(socket.assigns.flow))

  defp again_workflow(socket, {:run, workflow, _stage}),
    do: Stages.workflow_name(page_names(socket), workflow)

  defp again_workflow(_socket, :none), do: nil

  # The workflow names the page read with its flow (`Apiary.Stages.workflow_names/1`).
  defp page_names(socket), do: Map.get(socket.assigns.flow || %{}, :workflow_names, %{})

  defp stage_now(%{stage: %{name: name}}) when is_binary(name), do: name
  defp stage_now(_flow), do: gettext("Explore")

  # The name of the stage that a take in enters; Explore for a work item in no process.
  defp explore_name(flow), do: stage_name(flow, flow && flow.explore_id) || stage_now(nil)

  # The page's work item and its runs with that name (`explore_name`), which their lines show.
  defp named(page, flow) do
    named = &Map.put(&1, :explore_name, explore_name(flow))

    %{
      page
      | work_item: named.(page.work_item),
        earlier_runs: Enum.map(page.earlier_runs, named),
        earlier_take_ins: Enum.map(page.earlier_take_ins, &%{&1 | runs: Enum.map(&1.runs, named)})
    }
  end

  # The id of the stage that waits, nil with no stage card.
  defp stage_id_now(%{stage: %{id: id}}), do: id
  defp stage_id_now(_flow), do: nil

  # The answers in the page's draft, by `answers/4`.
  defp draft_answers(%{assigns: assigns} = socket, draft \\ nil) do
    answers(
      draft || assigns.answers,
      assigns.questions,
      round_status(socket),
      assigns.can.change
    )
  end

  # Where Send reads the drafts: Explore's status, and at the gate of a stage after
  # Explore's (`later_gate?/1`) `:confirm`, as at Explore's gate; `:questions` wherever the
  # reader may answer (`answering?/2`).
  defp round_status(%{assigns: %{item: item, flow: flow, can: can}}) do
    status = status(item)

    cond do
      answering?(can, item) -> :questions
      status not in [:questions, :confirm] and later_gate?(flow) -> :confirm
      true -> status
    end
  end

  @doc false
  # answers/4 is the answers the page sends for `draft`, the draft of the questions form
  # (`answer_list/2`). It reads the draft for these questions: the open questions, only
  # where the questions wait (`status` `:questions`), and the decided questions, where
  # the questions or the proposal wait (`:confirm`), for a reader who may change them
  # (`can_change`, `can/4`). `answer_list/2` keeps a decided question only where the
  # draft changes it.
  @spec answers(map, [map], atom, boolean) ::
          {:ok, [%{String.t() => String.t() | nil}]} | {:error, %{String.t() => term}}
  def answers(draft, questions, status, can_change) do
    open = if status == :questions, do: Enum.filter(questions, &(&1.state == :open)), else: []

    decided =
      if status in [:questions, :confirm] and can_change,
        do: Enum.filter(questions, &decided?/1),
        else: []

    answer_list(draft, open ++ decided)
  end

  # Move back's form at the gate, from the header's More, opens empty and closes the page's
  # other questions.
  defp act("ask_move_back", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(
         asking: :move_back,
         deleting_comment: nil,
         change_link: nil,
         stage_pick: nil,
         stage_notice: nil,
         note_draft: @empty_draft
       )
       |> keep_running()}

  # Close's question closes a comment's delete question and Cancel run's confirm: one red
  # confirmation at a time.
  defp act("ask_close", _params, socket),
    do:
      {:noreply,
       socket
       |> assign(asking: :close, deleting_comment: nil, change_link: nil)
       |> keep_running()}

  defp act("undo", _params, socket),
    do: done(socket, WorkItems.undo(scope(socket), socket.assigns.row))

  defp act("close", _params, socket),
    do: done(socket, WorkItems.close(scope(socket), socket.assigns.row))

  defp act("explore_again", _params, socket) do
    with_attempt(socket, fn attempt ->
      done(socket, WorkItems.explore_again(scope(socket), socket.assigns.row, attempt))
    end)
  end

  # The questions form, or the text of "Comment on <stage>", as the reader changes it.
  defp act("answer_draft", params, socket),
    do: {:noreply, socket |> drafts(params) |> feedback(:typed)}

  # Send, for the stage the page showed (`seen`): the answers given, each question with an
  # option, Give your own option, or a note, the changed decisions, and the person's comments
  # of the stage, those typed and not added among them, in one move
  # (`Apiary.WorkItems.Feedback.send_all/5`). A question with neither stays open.
  defp act("send", params, socket) do
    %{row: row, comment: comment} = socket.assigns

    case draft_answers(socket) do
      {:error, errors} ->
        {:noreply, refused_answers(socket, errors)}

      {:ok, answers} ->
        case WorkItems.Feedback.send_all(
               scope(socket),
               row,
               run_attempt(socket),
               Map.merge(Feedback.typed(socket), %{answers: answers, text: comment}),
               expect_stage: text(params["seen"])
             ) do
          {:ok, _work_item} ->
            {:noreply,
             socket
             |> assign(answers: %{}, comment: "", about: nil, track: nil)
             |> assign(errors: %{}, form_error: nil)
             |> update(:stage_key, &(&1 + 1))
             |> Feedback.sent()
             |> load()}

          # The comments typed stay, as they were not sent.
          {:ok, _work_item, :comments_left} ->
            {:noreply, socket |> assign(answers: %{}, errors: %{}, form_error: nil) |> load()}

          {:error, reason} ->
            {:noreply, send_refused(socket, reason, answers, params)}
        end
    end
  end

  # A click of Approve while it is disabled (`approve_waits?/1`) does nothing, and opens no
  # spend dialog (`spend/3`). The track it records is the page's draft
  # (`socket.assigns.track`) where the gate offers it, else none: the value in the click is
  # not read, so a click that outruns the last change of the radios records what the page
  # shows.
  defp act("confirm", _params, socket) do
    if approve_waits?(socket.assigns),
      do: {:noreply, socket},
      else: confirm(socket, picked_track(socket))
  end

  # A reply goes to the review comment of the open Reply page; a `"reply"` with the id of
  # any other review comment, or with no Reply page open, changes nothing.
  defp act("reply", %{"comment" => id} = params, socket) when is_binary(id) do
    case socket.assigns.page do
      {:reply, %{id: ^id}} ->
        text = text_of(params)

        with_attempt(socket, fn attempt ->
          written(
            socket,
            text,
            WorkItems.reply(scope(socket), socket.assigns.row, attempt, id, text)
          )
        end)

      _other ->
        {:noreply, socket}
    end
  end

  # Run another round on a comment from outside, for the stage the page showed (`seen`).
  # A refusal reads the page again, whose box under the comment then says why, or shows
  # where the comment went.
  defp act("comment_round", %{"fact" => id} = params, socket) when is_binary(id) do
    fresh(socket, params, fn socket, {_flow, stage_id} = seen ->
      case WorkItems.round_on_comment(scope(socket), socket.assigns.row, id,
             expect_stage: stage_id
           ) do
        {:ok, _work_item} ->
          {:noreply, load(socket)}

        {:error, :stage_changed} ->
          socket = refresh(socket)

          if socket.redirected,
            do: {:noreply, socket},
            else: {:noreply, assign(socket, :stage_notice, moved(seen, socket.assigns.flow))}

        {:error, _refused} ->
          {:noreply, refresh(socket)}
      end
    end)
  end

  # A start of a process from the header's More, for the stage the page showed
  # (`seen`). A refusal reads the page again, whose menu then shows the entry's state.
  defp act("side_start", %{"entry" => entry} = params, socket) when is_binary(entry) do
    fresh(socket, params, fn socket, {_flow, stage_id} = seen ->
      case Stages.member_start(scope(socket), socket.assigns.row, entry, expect_stage: stage_id) do
        {:ok, _work_item} ->
          {:noreply, load(socket)}

        {:error, :stage_changed} ->
          socket = refresh(socket)

          if socket.redirected,
            do: {:noreply, socket},
            else: {:noreply, assign(socket, :stage_notice, moved(seen, socket.assigns.flow))}

        {:error, _refused} ->
          {:noreply, refresh(socket)}
      end
    end)
  end

  # Start a run on a comment of a change request linked to the work item, for the stage
  # the page showed (`seen`). A refusal reads the page again, whose box under the comment
  # then says why, or shows the click.
  defp act("named_round", %{"fact" => id} = params, socket) when is_binary(id) do
    fresh(socket, params, fn socket, {_flow, stage_id} = seen ->
      case WorkItems.named_round(scope(socket), socket.assigns.row, id, expect_stage: stage_id) do
        {:ok, _work_item} ->
          {:noreply, load(socket)}

        {:error, :stage_changed} ->
          socket = refresh(socket)

          if socket.redirected,
            do: {:noreply, socket},
            else: {:noreply, assign(socket, :stage_notice, moved(seen, socket.assigns.flow))}

        {:error, _refused} ->
          {:noreply, refresh(socket)}
      end
    end)
  end

  # A fold opened whose proposal the page has not read: an earlier run's in the fold of
  # the runs (`version`), or the runs' of an earlier take in (`take_in`, its place from
  # 1). For a reader who may still read the work item (`work_item.read`), the page reads
  # each such version (`Apiary.WorkItems.ExploreView.proposals/2`), stores what it read in
  # `texts`, and draws the runs again from the Explore it read last (`folds/1`), with no
  # other read; a version whose read found no text (nil in `texts`) is read again at the
  # next open. A fold with none unread does nothing. A reader who may not read the work
  # item is sent away, as when the page reads it again (`gone/1`).
  defp act("open_fold", params, socket) do
    %{row: row, texts: texts} = socket.assigns

    case Enum.reject(unread(socket.assigns, params), &is_map(texts[&1])) do
      [] ->
        {:noreply, socket}

      versions ->
        if Access.authorize(scope(socket), :"work_item.read", row) == :ok do
          read = ExploreView.proposals(row, versions)
          {:noreply, socket |> assign(:texts, Map.merge(texts, read)) |> folds()}
        else
          {:noreply, gone(socket)}
        end
    end
  end

  # A folded output's frame opened: its text is read once, for a reader who may still read
  # the work item, as for `"open_fold"`. The frame is its artifact's type and name.
  defp act("open_frame", %{"type" => type} = params, socket) when is_binary(type) do
    name = Map.get(params, "name", "main")

    if Access.authorize(scope(socket), :"work_item.read", socket.assigns.row) == :ok do
      {:noreply, socket |> update(:opened_frames, &MapSet.put(&1, {type, name})) |> viewed()}
    else
      {:noreply, gone(socket)}
    end
  end

  # A reply as the reader writes it, on its form page.
  defp act("page_draft", params, socket),
    do: {:noreply, assign(socket, :page_value, text_of(params))}

  defp act(_event, _params, socket), do: {:noreply, socket}

  # While Explore waits for answers, the approval of its gate saves them and confirms.
  defp confirm(%{assigns: %{row: row, flow: flow}} = socket, track) do
    with_attempt(socket, fn attempt ->
      answers = approve_answers(socket.assigns)

      confirmed =
        if answers == [],
          do: WorkItems.confirm(scope(socket), row, attempt, track: track),
          else: Workflow.decide(scope(socket), row, flow, {:approve, nil, track}, [], answers)

      case confirmed do
        {:error, {:open_blocking_findings, refusal}} = refused ->
          {:noreply, socket} = done(socket, refused)
          {:noreply, assign(socket, :confirm_error, open_findings(refusal))}

        # Nothing was written: why, at the Approve that was clicked.
        {:error, reason} = refused when reason in [:store_unavailable, :not_placed] ->
          {:noreply, socket} = done(socket, refused)
          {:noreply, assign(socket, :confirm_error, refused(reason, socket.assigns.flow))}

        {:ok, _work_item} = result when answers != [] ->
          done(assign(socket, answers: %{}, form_error: nil), result)

        result ->
          done(socket, result)
      end
    end)
  end

  # Whether Approve of the proposal is disabled: while it is off (`approve_off?/1`), and on
  # another tab than Explore's while the gate offers tracks and the reader picked none.
  defp approve_waits?(assigns), do: approve_off?(assigns) or pick_first?(assigns)

  # The decisions the reader changed and has not sent.
  defp changed_decisions(%{can: can, questions: questions, answers: answers}) do
    if can.change, do: Enum.filter(questions, &decision_changed?(&1, answers[&1.id])), else: []
  end

  # Whether Approve at the foot of the stage's card is off: for a changed decision, and while
  # the stage waits for answers (`on_answers` of the flow), until the reader gave those that
  # approve it and nothing else that Send would send.
  defp approve_off?(%{flow: %{on_answers: %{} = answers}, plan: %{} = plan} = assigns) do
    given = for a <- approve_answers(assigns)[:answers], into: %{}, do: {a["id"], a}
    wanted = Map.new(answers, fn {id, option} -> {id, answer(id, option, nil)} end)

    given != wanted or plan.possible != :ok or
      plan.decisions + plan.comments + plan.reopened > 0
  end

  defp approve_off?(%{flow: %{on_answers: %{}}}), do: true
  defp approve_off?(assigns), do: changed_decisions(assigns) != []

  # What Approve saves first, while the stage waits for answers: the answers of the page's
  # draft, none where one has an error, and the run they answer.
  defp approve_answers(%{flow: %{on_answers: %{}}} = assigns) do
    socket = %{assigns: assigns}

    answers =
      case draft_answers(socket) do
        {:ok, answers} -> answers
        {:error, _errors} -> []
      end

    [answers: answers, attempt: run_attempt(socket)]
  end

  defp approve_answers(_assigns), do: []

  # Whether Approve waits for a pick: the gate offers tracks, the reader picked none, and the
  # page shows another tab than Explore's, which has the tracks.
  defp pick_first?(%{tab: tab} = assigns),
    do: tab != :explore and match?(%{picked: nil}, track_offer(assigns))

  # The workflow model's actions. Each form sends the stage the reader saw (`seen`); the
  # page reads the work item again and acts only while it is still in that stage, asked
  # again on the server (`ApiaryWeb.WorkItemLive.Workflow.decide/4`) with the page as it
  # is now.
  # A click of Approve while it is off (`approve_off?/1`) does nothing. The answers are those
  # of the page the reader saw, not of the page read again.
  defp stage_act("stage_approve", params, socket) do
    if approve_off?(socket.assigns) do
      {:noreply, socket}
    else
      act = {:approve, note(params), text(params["track"])}
      answers = approve_answers(socket.assigns)
      fresh(socket, params, &decided(&1, &2, act, [], answers))
    end
  end

  defp stage_act("stage_resolve", %{"move_back" => stage} = params, socket)
       when is_binary(stage),
       do: stage_act("stage_resolve", moved_back(params, stage), socket)

  defp stage_act("stage_resolve", %{"how" => "move_back"} = params, socket) do
    case text(params["stage"]) do
      nil ->
        {:noreply, socket}

      stage ->
        fresh(
          socket,
          params,
          &decided(&1, &2, {:resolve, {:move_back, stage}, note(params)}, criteria(params))
        )
    end
  end

  defp stage_act("stage_resolve", %{"switch" => track} = params, socket)
       when is_binary(track) do
    fresh(
      socket,
      params,
      &decided(&1, &2, {:resolve, {:switch, track}, note(params)}, criteria(params))
    )
  end

  # Run <stage> again on a paused escalation carries no note and no ticks (`paused?/1`),
  # whatever the request sent.
  defp stage_act("stage_resolve", params, socket) do
    case Map.fetch(@resolutions, params["how"]) do
      {:ok, how} ->
        fresh(socket, params, fn socket, seen ->
          cond do
            how == :another_round and paused?(socket.assigns.flow) ->
              decided(socket, seen, {:resolve, how, nil})

            how == :accept ->
              decided(socket, seen, {:resolve, how, note(params)}, criteria(params),
                start: shown_start(params, seen)
              )

            true ->
              decided(socket, seen, {:resolve, how, note(params)}, criteria(params))
          end
        end)

      :error ->
        {:noreply, socket}
    end
  end

  defp stage_act("stage_move", params, socket) do
    case text(params["stage"]) do
      nil ->
        {:noreply, socket}

      stage ->
        fresh(socket, params, &decided(&1, &2, {:move, stage, note(params)}, criteria(params)))
    end
  end

  # Check the harness again, while the stage waits for a workflow: the read of the harness calls its
  # adapter, so it runs outside the page's process (`handle_async/3`). The stage runner
  # checks under the work item's lock that it has not ended (`:not_live`).
  defp stage_act("stage_check", params, socket) do
    fresh(socket, params, fn socket, _seen ->
      row = socket.assigns.row
      scope = scope(socket)
      version = picked_version(scope, params) || only_trial(socket, "stage_check")

      {:noreply,
       socket
       |> assign(:stage_check, :checking)
       |> start_async(:stage_check, fn ->
         check = fn -> Workflow.check(scope, row) end

         case version do
           nil -> check.()
           {:ok, version} -> Stages.in_version(version, check)
           {:error, _reason} -> {:error, :not_found}
         end
       end)}
    end)
  end

  # Reads the page again, then calls `fun` with the socket and the stage the reader saw,
  # where the work item is still in it; otherwise shows where it moved.
  defp fresh(socket, params, fun) do
    seen = {socket.assigns.flow, text(params["seen"])}
    socket = refresh(socket)

    cond do
      socket.redirected != nil or is_nil(socket.assigns.row) ->
        {:noreply, socket}

      is_nil(elem(seen, 1)) ->
        {:noreply, socket}

      current_stage(socket) == elem(seen, 1) ->
        fun.(assign(socket, :stage_notice, nil), seen)

      true ->
        {:noreply, assign(socket, :stage_notice, moved(seen, socket.assigns.flow))}
    end
  end

  defp stage_key(%{stage: %{id: id}}), do: id
  defp stage_key(_flow), do: nil

  defp state_of(%{held_state: state}) when state != nil, do: state
  defp state_of(%{state: state}), do: state
  defp state_of(_flow), do: nil

  # Whether a change of a stage card's form was sent for the page as it is now: for the
  # stage in `seen`, while it is in `state`. A change still on its way when the stage or
  # its state changed would otherwise fill the emptied form again.
  defp form_now?(socket, params, state) do
    case socket.assigns.flow do
      %{stage: %{id: id}, state: ^state} -> id == params["seen"]
      _other -> false
    end
  end

  # The note and the ticks as a change of the form sent them. The ticks count only where
  # the form showed the boxes (`criteria_shown`, `StageComponents.note_criteria/1`); else
  # the ticks kept before stay.
  defp drafted(params, draft) do
    ticked =
      if Map.has_key?(params, "criteria_shown"),
        do: for(id <- List.wrap(params["criteria"]), is_binary(id), do: id),
        else: draft.ticked

    note = if is_binary(params["note"]), do: params["note"], else: draft.note
    %{note: note, ticked: ticked}
  end

  defp current_stage(%{assigns: %{flow: %{stage: %{id: id}}}}), do: id
  defp current_stage(_socket), do: nil

  # What the person was shown that an accept starts: the spend dialog's
  # (`stage_spend/3`), else the card's on the page as it was before `fresh/3` read it
  # again.
  defp shown_start(params, {seen_flow, _stage}) do
    case params[@dialog_start] do
      %{} = start -> start
      _none -> Workflow.shown_start(seen_flow || %{})
    end
  end

  # What the spend dialog shows that an accept starts (`starts`), with the findings that the
  # card on the page lists: the dialog lists none.
  defp dialog_start(starts, socket) do
    %{returned: returned} = Workflow.shown_start(socket.assigns.flow || %{})
    starts |> Map.take([:version, :entry, :run]) |> Map.put(:returned, returned)
  end

  # `criteria` is the ids of the acceptance criteria the reader ticked under the note.
  # `opts` goes to `Workflow.decide/6`; `answers` in it, once saved, leave the draft.
  defp decided(socket, seen, action, criteria \\ [], opts \\ []) do
    %{row: row, flow: flow} = socket.assigns

    case Workflow.decide(scope(socket), row, flow, action, criteria, opts) do
      {:ok, _result} ->
        socket =
          if opts[:answers], do: assign(socket, answers: %{}, form_error: nil), else: socket

        {:noreply, load(socket)}

      {:error, reason} when reason in [:stage_changed, :not_at_gate, :not_escalated] ->
        socket = refresh(socket)

        if socket.redirected,
          do: {:noreply, socket},
          else: {:noreply, assign(socket, :stage_notice, moved(seen, socket.assigns.flow))}

      # A run goes on: the gate card read again says so, with the typed note kept.
      {:error, {:run_active, _run}} ->
        {:noreply, refresh(socket)}

      # A work item that ended has no stage card, and a paused one its pause line, so the
      # page read again is the answer.
      {:error, reason}
      when reason in [:forbidden, :confirm_gate, :invalid, :not_live, :paused] ->
        {:noreply, refresh(socket)}

      {:error, reason} ->
        socket = refresh(socket)

        if socket.redirected,
          do: {:noreply, socket},
          else: {:noreply, assign(socket, :stage_notice, refused(reason, flow, scope(socket)))}
    end
  end

  # refused/3 is refused/2, with the reader's `scope` for a refusal whose fix depends on
  # what the reader may do: a stage with no workflow gets one in Workspace settings ›
  # Workflows, where a reader with `process.edit` edits, as that page checks.
  @doc false
  def refused({:outputs_missing, types}, _flow, scope) do
    outputs = StageComponents.outputs_words(types)
    workflows = SettingsComponents.workflows_label()

    if Access.can?(scope, :"process.edit", scope.workspace) do
      gettext(
        "In Workspace settings › %{workflows}, give this stage a workflow that writes %{outputs}. Approve needs %{outputs}.",
        outputs: outputs,
        workflows: workflows
      )
    else
      gettext(
        "Ask an admin to give this stage a workflow in Workspace settings › %{workflows}. Approve needs %{outputs}.",
        outputs: outputs,
        workflows: workflows
      )
    end
  end

  def refused(reason, flow, _scope), do: refused(reason, flow)

  # Why the stage runner did not act, each with its fix first.
  @doc false
  def refused(:not_earlier, flow), do: not_earlier(flow)

  def refused({:outputs_not_written, types, to}, _flow) do
    gettext("Write a comment and click Send to go back to %{to}. Approve needs %{outputs}.",
      to: to,
      outputs: StageComponents.outputs_words(types)
    )
  end

  def refused({:outputs_not_written, types}, _flow) do
    gettext("Write a comment and click Send. Approve needs %{outputs}.",
      outputs: StageComponents.outputs_words(types)
    )
  end

  # A switch names the gate that recorded the work item's track, not the stage it is in.
  def refused({:track_not_offered, track, gate}, _flow) do
    gettext("Choose a track that the gate of %{stage} offers. It does not offer %{track}.",
      stage: gate,
      track: track
    )
  end

  def refused({:already_on, track}, _flow),
    do: gettext("The work item is already on %{track}.", track: track)

  def refused({:track_not_offered, track}, flow) do
    gettext("Choose a track that the gate of %{stage} offers. It does not offer %{track}.",
      stage: flow.stage.name,
      track: track
    )
  end

  def refused({:track_skips_entered, track, stage}, _flow) do
    gettext(
      "Choose another track. %{track} skips %{stage}, which this work item already went through.",
      track: track,
      stage: stage
    )
  end

  def refused({:open_blocking_findings, refusal}, _flow), do: open_findings(refusal)

  def refused(:store_unavailable, _flow), do: store_error()

  def refused(:not_approver, flow),
    do: gettext("Ask an approver of %{stage} to act on it.", stage: flow.stage.name)

  def refused(:unknown_stage, _flow),
    do: gettext("Choose a stage from the list.")

  def refused(:not_placed, %{only_trial: true}),
    do: gettext("This stage is only in a trial. Ask an owner or an admin.")

  def refused(:not_placed, _flow),
    do: gettext("Reload the page. The work item is not in a stage.")

  def refused(:not_found, _flow),
    do: gettext("Reload the page. The work item is not in this workspace any more.")

  def refused({:invalid, :note}, _flow),
    do: gettext("Shorten the note to 4,000 characters or fewer.")

  def refused(:note_missing, _flow), do: gettext("Add a note that says what to change.")

  def refused(_reason, _flow),
    do:
      gettext(
        "Reload the page and act again, and %{contact_support} if it fails again. Qory Apiary could not act on the stage.",
        contact_support: ApiaryWeb.Support.plain(mid_sentence: true)
      )

  # The lines of a pass that open blocking findings stop, the action the page offers first.
  defp open_findings(%{count: count, stage: stage}),
    do: count |> Findings.refusal_lines(stage) |> Enum.join(" ")

  # Where the work item moved since the reader saw it, by the names of the stages.
  defp moved({seen_flow, seen_id}, flow) do
    stage = stage_name(seen_flow, seen_id) || stage_name(flow, seen_id) || seen_id

    case flow do
      %{stage: %{id: ^seen_id, name: current}} ->
        gettext("Check the stage and act again. %{stage} changed before your click.",
          stage: current
        )

      %{stage: %{name: current}} when is_binary(current) ->
        gettext(
          "Check the new stage and act again. The work item moved from %{stage} to %{current} before your click.",
          stage: stage,
          current: current
        )

      _none ->
        gettext(
          "Check the work item's stage and act again. It moved from %{stage} before your click.",
          stage: stage
        )
    end
  end

  defp not_earlier(flow),
    do:
      gettext("Choose a stage before %{current} to move back to.",
        current: (flow && flow.stage.name) || ""
      )

  defp stage_name(%{stages: stages}, id), do: Enum.find_value(stages, &(&1.id == id && &1.name))
  defp stage_name(_flow, _id), do: nil

  @impl true
  def handle_async(:stage_check, {:ok, result}, socket) do
    case result do
      {:ok, _work_item} ->
        {:noreply, socket |> assign(:stage_check, nil) |> load()}

      {:error, :still_missing} ->
        socket = load(assign(socket, :stage_check, nil))

        workflow =
          (socket.assigns.flow && List.first(socket.assigns.flow.missing_workflows)) || ""

        {:noreply, assign(socket, :stage_check, {:still_missing, workflow})}

      {:error, reason} when reason in [:forbidden, :not_found, :not_approver] ->
        {:noreply, socket |> assign(:stage_check, nil) |> refresh()}

      {:error, reason} ->
        {:noreply, assign(socket, :stage_check, {:failed, check_words(socket, reason)})}
    end
  end

  def handle_async(:stage_check, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :stage_check, {:failed, check_words(socket, :exited)})}

  # Why Check the harness again did not start the stage, each with its fix first: the work item is not
  # live or not in a stage, or the harness was not read (`Apiary.Stacks.Sources.read/2`).
  defp check_words(_socket, :not_live),
    do: gettext("Reload the page. The work item is closed, so it has no stage to check.")

  defp check_words(_socket, :not_placed),
    do: gettext("Reload the page. The work item is not in a stage, so there is nothing to check.")

  defp check_words(_socket, :exited),
    do:
      rich_gettext(
        "Try again, and %{contact_support} if it fails again. The check of the harness stopped with an error in Qory Apiary.",
        contact_support: ApiaryWeb.Support.rich(mid_sentence: true)
      )

  defp check_words(socket, reason) do
    scope = scope(socket)

    chosen = Apiary.Stacks.Sources.chosen(scope.workspace)
    source = Map.put(chosen, :label, chosen.git || "")
    HarnessComponents.read_words(reason, source, scope.organisation.name)
  end

  # A note as the Stages functions take it: its text, or nil where it is blank.
  defp note(params), do: text(params["note"])

  # The ids of the acceptance criteria ticked under a note (`StageComponents.note_criteria/1`),
  # [] for none. Any other value than a list goes on as it came, and the act refuses it
  # (`Apiary.Stages.NoteCriteria.checked/2`).
  defp criteria(params), do: params["criteria"] || []

  # The live criteria of the work item's newest acceptance criteria, which a note to the
  # next run can tick (`Apiary.Stages.NoteCriteria`), read once per version in `reads`;
  # [] where the stage has no form with a note, or the reader may not decide on it.
  defp live_criteria(%{can_decide: true, state: state}, artifacts, reads)
       when state in [:at_gate, :escalated, :waiting_inputs] do
    case VerifyTab.newest_criteria(artifacts, reads) do
      {_criteria, %{public_id: id}, reads} -> {NoteCriteria.live(reads[{:json, id}]), reads}
      {_criteria, nil, reads} -> {[], reads}
    end
  end

  defp live_criteria(_flow, _artifacts, reads), do: {[], reads}

  # The criteria the stage's form with a note shows: `live` where the criteria are locked
  # at the stage whose run reads the note (`NoteCriteria.locked?/2`), else []. That stage
  # is the target picked in Move back while the stage waits for inputs (`move_criteria/3`),
  # and the current stage for an escalation's note, also with its Move back.
  defp note_criteria(nil, _live, _pick), do: []

  defp note_criteria(%{state: :waiting_inputs, earlier: [_ | _]} = flow, live, pick),
    do: move_criteria(flow, live, pick)

  defp note_criteria(flow, live, _pick), do: criteria_at(flow, live, flow.stage.id)

  # The criteria Move back's form shows: of the stage picked in its list (`pick`), else of
  # the nearest earlier stage, which the list opens on.
  defp move_criteria(%{earlier: earlier} = flow, live, pick) do
    target = if Enum.any?(earlier, &(&1.id == pick)), do: pick, else: List.last(earlier).id
    criteria_at(flow, live, target)
  end

  defp criteria_at(flow, live, stage_id),
    do: if(NoteCriteria.locked?(flow.document, stage_id), do: live, else: [])

  # The stage the hint under the boxes names (`locked_from` of
  # `StageComponents.note_criteria/1`) for a note whose act starts its run in the stage
  # with the id `start`: where `start` is not locked, that run changes any criterion, and
  # the ticks limit the runs from the first locked stage after it on
  # (`NoteCriteria.locked_from/2`); nil where `start` is locked, or none.
  defp locked_from(flow, start) when is_binary(start) do
    if NoteCriteria.locked?(flow.document, start),
      do: nil,
      else: NoteCriteria.locked_from(flow.document, start)
  end

  defp locked_from(_flow, _start), do: nil

  # `locked_from/2` for the escalation's note, which serves each of its acts: for the
  # stage Move back stands for (`Workflow.move_back_target/2`), which a Move back enters as
  # a person's move and runs; read only where the boxes show (`criteria`). Run <stage>
  # again and Accept as it is start their run in the escalated stage, where the boxes show
  # only if it is locked, or in a later one, so the runs from the stage the hint names on
  # read the ticks for them too.
  defp escalation_locked_from(_flow, _pick, []), do: nil

  defp escalation_locked_from(flow, pick, _criteria) do
    case Workflow.move_back_target(flow, pick) do
      {_picked, %{id: id}} -> locked_from(flow, id)
      {_picked, nil} -> nil
    end
  end

  # The hint under the boxes of the escalation's note, nil while the stage is not
  # escalated; `criteria` is the boxes shown.
  defp note_locked_from(%{state: :escalated} = flow, criteria, pick),
    do: escalation_locked_from(flow, pick, criteria)

  defp note_locked_from(_flow, _criteria, _pick), do: nil

  defp text(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp text(_value), do: nil

  # The attempt of the latest run as the page read it; with none, nothing to do.
  defp with_attempt(socket, fun) do
    case run_attempt(socket) do
      nil -> {:noreply, socket}
      attempt -> fun.(attempt)
    end
  end

  # The attempt of the run the page shows, which Confirm confirms (`confirm/2`); nil for
  # none. A member's move names the latest run of the taken-in process, which a run of
  # another process after it leaves as it is (`answer_attempt`).
  defp run_attempt(socket) do
    case socket.assigns.item do
      %{answer_attempt: attempt} when is_integer(attempt) -> attempt
      %{run: %{attempt: attempt}} when is_integer(attempt) -> attempt
      _none -> nil
    end
  end

  # After an action: no question showing, and the work item read again; after a refusal,
  # with the scope read again first.
  # The track draft ends with the action, as the comment's does.
  # Why Start at was refused (`handle_event/3`, "start_at").
  defp start_refused(socket, :store_unavailable),
    do: assign(socket, :start_error, send_error(:store_unavailable))

  defp start_refused(socket, reason) do
    {socket, words} =
      if reason in [:forbidden, :not_found, :not_live],
        do: {UserAuth.reload_scope(socket), send_error(reason)},
        else: {socket, send_error(:stale)}

    socket = load(socket)

    if socket.assigns[:start],
      do: assign(socket, :start_error, words),
      else: put_flash(socket, :error, words)
  end

  defp done(socket, {:error, _refused}),
    do: {:noreply, socket |> assign(asking: nil, track: nil) |> refresh()}

  defp done(socket, _result), do: {:noreply, socket |> assign(asking: nil, track: nil) |> load()}

  # A Send that wrote nothing, for `reason`, with the drafts kept. Nothing to send is a second
  # click of a Send that was made: the page read again shows it. A refused answer has its
  # line under its question, and every other refusal the line above Send (`move_error`), or a
  # flash where the page read again has no Send.
  defp send_refused(socket, :nothing_to_send, _answers, _params), do: refresh(socket)

  # A run goes on, or the work item is paused: the page read again says so.
  defp send_refused(socket, {:run_active, _run}, _answers, _params), do: refresh(socket)
  defp send_refused(socket, :paused, _answers, _params), do: refresh(socket)

  defp send_refused(socket, reason, _answers, params)
       when reason in [:stage_changed, :not_at_gate] do
    seen = {socket.assigns.flow, text(params["seen"])}

    refresh(socket, &assign(&1, :stage_notice, moved(seen, &1.assigns.flow)))
  end

  defp send_refused(socket, {:form, id, reason}, _answers, _params),
    do: socket |> Feedback.refused(id, reason) |> feedback()

  defp send_refused(socket, {:invalid, %{text: _error}} = reason, _answers, _params),
    do: socket |> assign(:move_error, Feedback.error(reason)) |> feedback()

  # What the text of "Comment on <stage>" is on is not there now.
  defp send_refused(socket, {:invalid, place} = reason, _answers, _params)
       when place in [:spot, :version],
       do: above_send(socket, Feedback.error(reason))

  # A comment that lets a run change its criterion, while the questions wait: such a run
  # reads no ticks.
  defp send_refused(socket, {:invalid, :criteria}, _answers, _params) do
    ticked = Feedback.ticked(socket)

    line =
      if ticked,
        do:
          gettext(
            "Take the tick off the comment on %{criterion}, then send again. This run cannot change a criterion.",
            criterion: ticked
          ),
        else: send_error(:stale)

    socket |> assign(:move_error, line) |> feedback()
  end

  defp send_refused(socket, {:invalid, %{} = errors}, _answers, _params),
    do: refused_by_id(socket, errors)

  # Where the page counted the reader as an approver (`can/4`) and the send's `Apiary.Access`
  # check does not, as when the approver list or the reader's role changed after the page
  # read the work item.
  defp send_refused(socket, :not_approver, _answers, _params) do
    socket = refresh(socket)

    case {socket.redirected, socket.assigns.flow} do
      {nil, %{stage: %{name: name}} = flow} when is_binary(name) ->
        above_send(socket, refused(:not_approver, flow))

      _redirected_or_none ->
        socket
    end
  end

  defp send_refused(socket, reason, [_ | _], _params)
       when reason in [{:invalid, :form}, :stale, :not_waiting],
       do: socket |> assign(:form_error, :stale) |> refresh()

  defp send_refused(socket, reason, _answers, _params) do
    case reason do
      :used_up ->
        refresh(socket)

      reason when reason in [:stale, :not_waiting] ->
        refresh(socket, &above_send(&1, send_error(reason)))

      reason when reason in [:forbidden, :not_found, :not_live] ->
        refresh(socket, &above_send(&1, send_error(reason)))

      # The page keeps what it drew: it reads the run's start on its next change.
      :running ->
        above_send(socket, send_error(send_running(socket)))

      # Reading the work item again would need the artifact store.
      reason ->
        above_send(socket, send_error(reason))
    end
  end

  defp above_send(socket, line) do
    if socket.assigns.column,
      do: socket |> assign(:move_error, line) |> feedback(),
      else: put_flash(socket, :error, line)
  end

  # The drafts of the questions form and of "Comment on <stage>", as the reader changes them:
  # a form sends the fields it has.
  defp drafts(socket, params) do
    comment = params["comment"]

    socket
    |> update(:answers, &Map.merge(&1, drafted_answers(socket, params)))
    |> update(:comment, &if(is_binary(comment), do: comment, else: &1))
    |> assign(:track, track_draft(params, socket.assigns.track))
  end

  # The draft of `params`. Where the wording that a run proposes, a criterion's new wording
  # or a new entry's, is edited and no option is picked, the option with that wording
  # (`change_option/1`) is picked, so the edit counts when the round runs. A wording that is
  # the proposal's is not kept, so the field shows the new proposal when a run rewords it,
  # and the old one never counts as an edit.
  defp drafted_answers(socket, params) do
    for question <- socket.assigns.questions,
        %{place: place, proposal: proposal} <- [change_option(question)],
        reduce: drafted(params) do
      draft ->
        case draft[question.id] do
          %{"wording" => wording} = given ->
            if line_feeds(wording) == line_feeds(proposal),
              do: %{draft | question.id => Map.delete(given, "wording")},
              else: %{draft | question.id => Map.put_new(given, "option", "#{place}")}

          _no_wording ->
            draft
        end
    end
  end

  # The track draft after a change of the gate's form: the radio's value where the reader
  # changed the radios (`_target` is `["track"]`), else the draft as it was. A change of the
  # comment sends the selected radio too, which is no pick.
  defp track_draft(%{"_target" => ["track"], "track" => track}, _draft) when is_binary(track),
    do: track

  defp track_draft(_params, draft), do: draft

  # The track Approve records: the draft where the gate offers it, nil else, for the
  # default of `Apiary.Stages.approve/4`.
  defp picked_track(socket) do
    case track_offer(socket.assigns) do
      %{picked: picked} -> picked
      nil -> nil
    end
  end

  # The track picker of Explore's gate: the tracks the gate offers, the one selected and the
  # one Explore proposed, `%{tracks:, skipped:, selected:, proposed:, reason:, stage:}`, with
  # the tracks left out because they skip a stage the work item went through (`skipped`);
  # nil where the gate offers none, or the work item is not at Confirm and its answers do not
  # approve the proposal (`approve_off?/1`).
  defp track_offer(%{flow: %{explore: true, offers: [_ | _] = offers} = flow} = assigns) do
    draft = assigns.track

    if flow.confirm_gate or (flow.on_answers != nil and not approve_off?(assigns)),
      do: track_offer(flow, offers, draft)
  end

  defp track_offer(_assigns), do: nil

  defp track_offer(flow, offers, draft) do
    %{
      tracks: offers,
      skipped: flow.skipped_offers,
      selected: Workflow.picked(flow, draft),
      # What the reader chose, which Approve sends; with no choice Approve records the default.
      picked: if(draft in Enum.map(offers, & &1.id), do: draft),
      proposed: flow.proposed,
      reason: flow.proposed_reason,
      stage: flow.stage.name
    }
  end

  # A reply written: back to its tab. Otherwise the draft stays in the field, with
  # why under it: a text that fails the check (`:reply_blank` for an empty one), a reader
  # who is not an approver of the stage, and the refusals of `send_refused/4`, read again
  # as there. At the run limit (`:used_up`) no line shows.
  defp written(socket, _text, {:ok, _work_item}) do
    socket = assign(socket, page_value: "", page_error: nil, asked_page: nil, page: nil)
    %{number: number, tab: tab, flow: flow} = socket.assigns
    {:noreply, push_patch(socket, to: tab_path(scope(socket), number, tab, flow))}
  end

  defp written(socket, text, {:error, {:invalid, %{comment: error}}}),
    do: {:noreply, page_refused(socket, text, if(error == :blank, do: :reply_blank, else: error))}

  # On a form page kept after a confirm (`:changed`), the Copy line stays: at that status
  # an approver's send is refused too. No read again here: at a status in `@no_run` it
  # would go back to the tab and lose the text.
  defp written(%{assigns: %{page_error: :changed}} = socket, text, {:error, :not_approver}),
    do: {:noreply, page_refused(socket, text, :changed)}

  defp written(socket, text, {:error, :not_approver}),
    do: {:noreply, page_refused(socket, text, :not_approver)}

  defp written(socket, text, {:error, :store_unavailable}),
    do: {:noreply, page_refused(socket, text, :store_unavailable)}

  defp written(socket, text, {:error, :running}),
    do: {:noreply, page_refused(socket, text, running(socket, socket.assigns.item.run))}

  defp written(socket, text, {:error, :used_up}),
    do: {:noreply, socket |> assign(page_value: text, page_error: nil) |> refresh()}

  defp written(socket, text, {:error, reason}) when reason in [:stale, :not_waiting],
    do: {:noreply, socket |> page_refused(text, :stale) |> refresh()}

  # The page reads the work item again, so the open form page has the line that nothing
  # can be sent, which a reload would lose with the text.
  defp written(socket, text, {:error, :not_live}) do
    {:noreply, socket |> UserAuth.reload_scope() |> page_refused(text, :not_live) |> refresh()}
  end

  defp written(socket, text, {:error, reason}) when reason in [:forbidden, :not_found],
    do: {:noreply, socket |> UserAuth.reload_scope() |> page_refused(text, reason)}

  defp written(socket, text, {:error, _refused}),
    do: {:noreply, page_refused(socket, text, :not_saved)}

  defp page_refused(socket, text, error) do
    socket
    |> assign(page_value: text, page_error: error)
    |> update(:page_submits, &(&1 + 1))
  end

  defp text_of(%{"text" => text}) when is_binary(text), do: text
  defp text_of(_params), do: ""

  # The refusals of `Apiary.WorkItems.answer/4` by question id. A refusal of a field
  # (`:note_required`, `{:too_long, max}`, `:characters`) shows under its question. A
  # question answered or withdrawn since the page drew it, an id or an option it no
  # longer has, is not the reader's error: the page reads the questions again, with the
  # draft kept, and shows above Send that no answer was sent (`:stale`).
  defp refused_by_id(socket, errors) do
    fields =
      for {id, error} <- errors, field_error?(error), into: %{}, do: {id, error}

    if map_size(fields) == map_size(errors),
      do: refused_answers(socket, fields),
      else: socket |> assign(errors: fields, form_error: :stale) |> refresh()
  end

  defp field_error?(error),
    do: error in [:note_required, :characters] or match?({:too_long, _max}, error)

  # The errors under their questions. On a tab without the questions' form the page goes to
  # the tab that has it.
  defp refused_answers(socket, errors) do
    %{tab: tab, flow: flow, item: item, number: number, questions: questions} = socket.assigns
    socket = socket |> assign(errors: errors, form_error: nil) |> update(:submits, &(&1 + 1))

    if tab == :questions or acts?(tab, flow, item) do
      feedback(socket)
    else
      n = Enum.find_value(questions, &(is_map_key(errors, &1.id) && &1.number))
      [path | _place] = scope(socket) |> question_path(number, flow, n) |> String.split("#")
      socket |> assign(:errors_kept, true) |> push_patch(to: path)
    end
  end

  # The versions of the proposals the page left unread in the fold of `params`, as the
  # page drew it: an earlier run's (`"version"`), or those of an earlier take in's runs
  # (`"take_in"`, its place from 1). A version the page does not show is left out.
  defp unread(assigns, %{"version" => version}) do
    with {number, ""} <- Integer.parse(version),
         true <- Enum.any?(assigns.earlier_runs, &(unread_of(&1[:wrote_proposal]) == number)) do
      [number]
    else
      _none -> []
    end
  end

  defp unread(assigns, %{"take_in" => place}) do
    with {n, ""} when n >= 1 <- Integer.parse(place),
         %{runs: runs} <- Enum.at(assigns.earlier_take_ins, n - 1) do
      runs |> Enum.map(&unread_of(&1[:proposal])) |> Enum.filter(&is_integer/1) |> Enum.uniq()
    else
      _none -> []
    end
  end

  defp unread(_assigns, _params), do: []

  defp unread_of(%{unread: number}), do: number
  defp unread_of(_proposal), do: nil

  # The questions form's draft: by question id, each `%{"option" => choice, "note" =>
  # text}` with only text in it, and `"wording"`, the text of the field of the option that
  # changes a criterion (`ApiaryWeb.WorkItemComponents.change_option/1`), where it has one.
  defp drafted(params) do
    case params["answers"] do
      %{} = given ->
        for {id, %{} = value} <- given, is_binary(id), into: %{} do
          {id,
           for(
             {field, text} <- value,
             field in ["option", "note", "wording"],
             is_binary(text),
             into: %{},
             do: {field, text}
           )}
        end

      _none ->
        %{}
    end
  end

  @doc false
  # answer_list/2 is the answers in the form's draft `draft` to the open questions
  # `open` (each with `:id` and `:options`), in their order, as
  # `Apiary.WorkItems.answer/4` takes them: `{:ok, [%{"id" => id, "option" => title or
  # nil, "note" => text or nil}]}`. An option picked is its title, with the note where
  # one is written; Give your own option (`"own"`) is a nil option and needs a note; a
  # note alone is a nil option with it. A question with nothing picked and an empty field
  # is left out, and stays open. A decided question (with a `:decision`) is left out
  # where the draft does not change it: the run's option, or nothing, picked, and an
  # empty field (`ApiaryWeb.WorkItemComponents.decision_changed?/2`). `{:error, errors}`
  # by question id, `:note_required` for Give your own option with an empty field.
  #
  # The option that changes a question's criterion
  # (`ApiaryWeb.WorkItemComponents.change_option/1`), picked with a wording other than the
  # agent's, keeps its title, and the note starts with the option's label and that
  # wording, "Change AC-4: <wording>", a blank line before the note written. With the
  # agent's wording, the answer is the option as for any other. A
  # wording that would make the note longer than `Proposal.max_answer/0` characters, that
  # has a character the note refuses, or an empty field, is the error `{:wording, error}`
  # of its question (`ApiaryWeb.WorkItemComponents.wording_error/1`).
  @spec answer_list(map, [map]) ::
          {:ok, [%{String.t() => String.t() | nil}]} | {:error, %{String.t() => term}}
  def answer_list(draft, open) when is_map(draft) and is_list(open) do
    checked =
      for %{id: id, options: options} = question <- open,
          not decided?(question) or decision_changed?(question, draft[id]) do
        given = Map.get(draft, id, %{})
        note = if blank?(given["note"]), do: nil, else: given["note"]
        {note, wording_error} = with_wording(note, given, change_option(question))

        case {picked(given["option"], options), note} do
          _any when wording_error != nil -> {:error, id, {:wording, wording_error}}
          {:own, nil} -> {:error, id, :note_required}
          {:own, note} -> {:ok, answer(id, nil, note)}
          {nil, nil} -> :none
          {nil, note} -> {:ok, answer(id, nil, note)}
          {title, note} -> {:ok, answer(id, title, note)}
        end
      end

    case for({:error, id, error} <- checked, into: %{}, do: {id, error}) do
      errors when errors == %{} -> {:ok, for({:ok, answer} <- checked, do: answer)}
      errors -> {:error, errors}
    end
  end

  defp answer(id, option, note), do: %{"id" => id, "option" => option, "note" => note}

  defp decided?(question), do: question[:state] == :decided and question[:decision] != nil

  # The note of an answer that picks the option changing a criterion (`change`), with the
  # member's wording where it differs from the agent's, line breaks compared as line feeds,
  # and nil; or the note as given and the wording's error: `{:too_long, count}` where the
  # note would pass `Proposal.max_answer/0` characters, `count` what the wording may take
  # beside the label and the note, `:characters` for a character the note refuses, or
  # `{:blank, criterion}` for an empty field, `criterion` such as "AC-4", nil for the
  # wording of a new entry: the answer then sends nothing, not the agent's wording.
  defp with_wording(note, %{"option" => option, "wording" => wording}, %{} = change)
       when is_binary(wording) do
    edited = line_feeds(wording)

    cond do
      option != Integer.to_string(change.place) or edited == line_feeds(change.proposal) ->
        {note, nil}

      edited == "" ->
        {note, {:blank, change.criterion}}

      not Proposal.text?(edited) ->
        {note, :characters}

      true ->
        changed = change.label <> " " <> edited
        composed = if note, do: changed <> "\n\n" <> note, else: changed
        max = Proposal.max_answer()

        if length(String.codepoints(composed)) > max and
             (is_nil(note) or length(String.codepoints(line_feeds(note))) <= max) do
          rest = max - length(String.codepoints(composed)) + length(String.codepoints(edited))
          {note, {:too_long, max(rest, 0)}}
        else
          {composed, nil}
        end
    end
  end

  defp with_wording(note, _given, _change), do: {note, nil}

  defp line_feeds(text), do: text |> String.replace(~r/\r\n?/, "\n") |> String.trim()

  # The option of a choice: `:own`, an option's title by its place from 1, or nil.
  defp picked("own", _options), do: :own

  defp picked(choice, options) when is_binary(choice) do
    case Integer.parse(choice) do
      {n, ""} when n >= 1 -> options |> Enum.at(n - 1) |> then(&(&1 && &1.title))
      _other -> nil
    end
  end

  defp picked(_choice, _options), do: nil

  defp blank?(text) when is_binary(text), do: String.trim(text) == ""
  defp blank?(_text), do: true

  ## Live

  @impl true
  def handle_info({:work_items_changed, ids}, %{assigns: %{row: %{public_id: id}}} = socket) do
    if is_list(ids) and id in ids,
      do: {:noreply, changed(socket)},
      else: {:noreply, socket}
  end

  def handle_info({:stage_changed, id}, %{assigns: %{row: %{} = row}} = socket) do
    if socket.assigns.flow && id in [row.id, row.public_id],
      do: {:noreply, changed(socket)},
      else: {:noreply, socket}
  end

  # A version that is not there was taken back with the send that wrote it, whose line stays.
  def handle_info({:artifact_pushed, _work_item_id, id}, %{assigns: assigns} = socket) do
    if assigns.flow do
      socket = changed(socket)
      versions = Enum.flat_map(socket.assigns.spot_artifacts, & &1.versions)

      if assigns.move_error && not Enum.any?(versions, &(&1.public_id == id)),
        do: {:noreply, socket |> assign(:move_error, assigns.move_error) |> feedback()},
        else: {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  # A machine enrolled a key on a pool that serves the workspace's runs, or on its
  # gateway, while no pool could take the queued run.
  def handle_info({:key_enrolled, %{node_id: _node_id}}, socket) do
    if socket.assigns.no_pool,
      do: {:noreply, changed(socket)},
      else: {:noreply, socket}
  end

  # A member's run tells no page of its next session, which an open dialog reads.
  def handle_info(:quiet_tick, socket) do
    socket = socket |> show_liveness() |> MemberComponents.again(socket.assigns.number)
    {:noreply, quiet_timer(socket)}
  end

  # Whether a run of the queue goes on without a person changes with a model key and with
  # the pools, which tell no page of a work item: the page reads it, and draws itself again
  # where it changed.
  def handle_info(:stop_tick, %{assigns: %{row: %{} = row, flow: %{} = flow}} = socket) do
    if Workflow.stop_waits?(flow) and Workflow.stop_changed?(flow, row),
      do: {:noreply, changed(socket)},
      else: {:noreply, stop_timer(socket)}
  end

  def handle_info(
        {:run_changed, %Run{id: id} = run},
        %{assigns: %{followed_run: %{id: id}}} = socket
      ),
      do: {:noreply, heard_from(socket, run)}

  def handle_info(
        {:run_projected, %Run{id: id} = run, _first, _last},
        %{assigns: %{followed_run: %{id: id}}} = socket
      ),
      do: {:noreply, heard_from(socket, run)}

  # The reader's comments changed, here or in another window of theirs.
  def handle_info({:feedback_changed, id}, %{assigns: %{row: %{public_id: id}}} = socket),
    do: {:noreply, socket |> Feedback.load() |> feedback()}

  # A click on a place in a mockup's screen, while the reader comments on it.
  def handle_info({:mockup_spot, version_id, spot}, socket),
    do: {:noreply, socket |> Feedback.spot(version_id, spot) |> feedback()}

  # The reader opened a screen of a mockup in a frame (`Apiary.Artifacts.SeenScreens`).
  def handle_info({:mockup_screen_opened, id, screen, window}, socket) do
    case socket.assigns.mockup_viewers do
      %{^id => viewer} ->
        viewer = MockupViewer.opened(viewer, screen, window)
        {:noreply, update(socket, :mockup_viewers, &Map.put(&1, id, viewer))}

      _none ->
        {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # The page read again after the work item changed elsewhere, without the line of the
  # last move that was not made (`move_error`): that line is about the page before. The
  # errors under the questions form (`form_error`, `errors`) are cleared only where the
  # read changed the form's questions or run (`form_of/1`). After a read that left them
  # as they were, the page shows a refused send's error again: the line that no answer
  # was sent, where the message of the other member's answer comes after the send, and
  # a field error, after a Thread comment. The form's draft stays.
  defp changed(socket) do
    before = form_of(socket)
    socket = socket |> assign(move_error: nil, confirm_error: nil) |> refresh()

    if socket.redirected in [nil, false] and form_of(socket) != before,
      do: assign(socket, form_error: nil, errors: %{}),
      else: socket
  end

  # What the questions form belongs to: the newest questions' version, and the take in
  # and attempt of the latest run.
  defp form_of(%{assigns: assigns}) do
    {assigns[:questions_version], assigns[:row] && assigns.row.take_in,
     get_in(assigns, [:item, :answer_attempt]) || get_in(assigns, [:item, :run, :attempt])}
  end

  ## Reads

  # The scope read again before the work item, as the node pages do once a membership may
  # have changed elsewhere or an action was refused (`ApiaryWeb.UserAuth.reload_scope/1`):
  # a reader who may no longer be here is sent away; any other reads the page again, then
  # `next`.
  defp refresh(socket, next \\ & &1) do
    socket = UserAuth.reload_scope(socket)
    if socket.redirected, do: socket, else: socket |> load() |> next.()
  end

  # One timer at most, and none but where a run of the queue may come to hide the stop that
  # the page shows, or hide it no more (`Workflow.stop_waits?/1`).
  defp stop_timer(socket) do
    if timer = socket.assigns.stop_timer, do: Process.cancel_timer(timer)

    timer =
      if connected?(socket) and Workflow.stop_waits?(socket.assigns.flow),
        do: Process.send_after(self(), :stop_tick, @quiet_tick_ms)

    assign(socket, :stop_timer, timer)
  end

  # Everything the page draws, read again with its scope: the address was opened before
  # (`opening`), so what is new does not play or scroll. A reader on the Questions tab
  # whose read leaves no question to show lands on the work item's address, as an address
  # with no question does (`addressed/2`).
  defp load(socket) do
    case socket |> assign(:opening, false) |> read_page() do
      %{assigns: %{live_action: :questions}} = read -> addressed(read, %{})
      read -> read
    end
  end

  # Everything the page draws, read again with its scope. A work item no longer readable
  # here: the page's tab loads again, and is then not found.
  defp read_page(socket) do
    scope = scope(socket)
    now = DateTime.utc_now()
    comments = if socket.assigns.all_comments, do: :all, else: :latest

    with %{} = row <- WorkItems.get_by_number(scope, socket.assigns.number),
         row = with_version(row, scope),
         %{} = read <- WorkItems.explore(scope, row, now),
         explore = ExploreView.with_proposals(read, socket.assigns.texts),
         harness = harness(socket.assigns.harness, row.process_version),
         %{} = source <- WorkItems.ticket(scope, row, comments, elem(harness, 1)) do
      names = Map.get(WorkItems.ticket_names(scope, [row]), row.id, %{})
      thread = if socket.assigns.tab == :thread, do: thread_entries(scope, row, now), else: []
      seen = seen_mark(socket, scope, row)
      # Explore runs as before the workflow model: while the work item is at Explore,
      # the step card has Undo, the answers and Confirm, beside the stage card, or as the
      # stage's one card in the states of `@one_card`. Its Confirm approves Explore's gate
      # (`Apiary.WorkItems.confirm/4`), so the stage card offers no second Approve there.
      # A proposal can still wait after the work item left Explore (a gate `none` passes
      # on), so the Confirm gate and the step card are Explore's.
      flow =
        if Workflow.on?(scope),
          do: Workflow.page(scope, row, proposal: explore.status == :confirm, seen: seen)

      {flow, reads} = with_lines(flow, socket.assigns.stored_reads)
      {flow, reads} = with_scenarios(flow, reads)

      flow =
        flow &&
          %{
            flow
            | confirm_gate: flow.at_explore and explore.status == :confirm,
              explore: flow.at_explore and explore.status in @explore_statuses,
              ended: explore.status in [:closed, :undone],
              tabs: StageTab.tabs(flow, every_run(explore))
          }

      page = scope |> View.page(row, explore, thread, names) |> named(flow)
      offer = comment_offer(row, flow, thread)
      named_offers = named_offers(row, flow, thread)
      confirmers = confirmers(scope, row, flow)

      waits_at_confirm =
        explore.status == :confirm and at_explore?(row, flow) and
          not escalated?(flow, :confirm)

      # The check of another stage goes when the stage changes.
      socket =
        if stage_key(socket.assigns[:flow]) == stage_key(flow),
          do: socket,
          else: assign(socket, :stage_check, nil)

      # The stage picked in Move back's list, and the note and the ticks typed, last while
      # the stage stays escalated or at its gate, or keeps waiting for inputs: a change of
      # the stage or of its state ends them, so a later escalation or wait opens on the
      # nearest stage, or the return stage, with an empty note. Move back's form at the gate
      # closes with them. A process beside the stage that holds it changes nothing of them.
      socket =
        if stage_key(socket.assigns[:flow]) == stage_key(flow) and
             state_of(socket.assigns[:flow]) == state_of(flow) and
             state_of(flow) in [:escalated, :waiting_inputs, :at_gate],
           do: socket,
           else:
             socket
             |> update(:asking, &if(&1 == :move_back, do: nil, else: &1))
             |> assign(stage_pick: nil, note_draft: @empty_draft)

      # The track picked at a gate ends with the stage and with the take in.
      socket =
        if stage_key(socket.assigns[:flow]) == stage_key(flow) and
             (socket.assigns[:row] && socket.assigns.row.take_in) == row.take_in,
           do: socket,
           else: assign(socket, :track, nil)

      # Take in again is reached from the Backlog only while it shows the ticket: its
      # record is live, its adapter is not removed, and its Backlog takes it in.
      backlog_off =
        is_nil(names[:ticket_id]) or source.adapter_removed or
          MapSet.member?(WorkItems.backlog_off(scope, [row]), row.id)

      artifacts = if flow, do: shown_artifacts(row), else: []
      {flow, reads} = with_look_at(flow, artifacts, row.take_in, reads)

      {questions, reads} =
        with_abouts(page.questions, artifacts, words(row, source), scope, row, flow, reads)

      {live_criteria, reads} = live_criteria(flow, artifacts, reads)
      note_criteria = note_criteria(flow, live_criteria, socket.assigns.stage_pick)
      recorded = gate_recorded(row, flow)
      {compared, reads} = compared(row, flow, questions, recorded, artifacts, reads)
      {told, reads} = told(flow, questions, artifacts, reads)
      gate_note = gate_note(row, flow, told, compared, scope)

      flow =
        flow &&
          Map.put(
            flow,
            :criteria_path,
            criteria_path(flow, note_criteria, artifacts, reads, scope, row)
          )

      can = can(scope, row, explore.status, flow)
      change_requests = ChangeRequests.for_details(row)
      group = Group.group_of(row)

      socket
      |> ChangeLinks.still_open(change_requests, can.link_change)
      |> assign(
        row: row,
        harness: harness,
        home: home(row, explore.status, flow, page.questions),
        now: now,
        page_title: gettext("Work item #%{number}", number: row.number),
        source: words(row, source),
        change_requests: change_requests,
        group: group && Map.put(group, :path, tab_path(scope, group.number, :open)),
        members:
          for(
            member <- Group.members(row),
            do: Map.put(member, :path, tab_path(scope, member.number, :open))
          ),
        add_member_path:
          if(can.group and is_nil(group),
            do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{row.number}/add-work-item"
          ),
        change_linkable:
          can.link_change and change_requests == [] and Links.linkable?(row.workspace_id),
        backlog_off: backlog_off,
        again_path:
          if (explore.status in [:closed, :undone] and names[:ticket_id]) &&
               WorkItems.take_in_again?(row) do
            ~p"/#{scope.organisation}/#{scope.workspace}/backlog?#{[ticket: names[:ticket_id]]}"
          end,
        previous: explore.previous,
        explore: read,
        names: names,
        item:
          page.work_item
          |> with_confirmers(confirmers)
          |> Map.update!(:run, &with_reader(&1, flow))
          |> Map.put(
            :taken_in_comment,
            explore.status == :queued and WorkItems.taken_in_comment?(scope, row)
          ),
        work_item: row,
        earlier_runs: page.earlier_runs,
        earlier_take_ins: page.earlier_take_ins,
        proposal: page.proposal,
        questions: questions,
        questions_version: page.questions_version,
        review_comments: page.review_comments,
        can_review: can_review?(scope, row, explore.status, flow),
        thread:
          page.thread
          |> thread_lines(waits_at_confirm, confirmers)
          |> staged(flow, Workflow.on?(scope)),
        people: page.people,
        comment_count: WorkItems.count_comments(scope, row),
        comment_offer: offer,
        asked_comments: asked_comments(row, offer),
        comment_reader: comment_reader(row, offer),
        named_offers: named_offers,
        comment_workflows: comment_workflows(scope, offer, thread),
        side_starts: side_starts(row, flow),
        processes: processes(scope, row),
        can_comment: Comments.can_comment?(scope, row),
        deleting_comment: Comments.still_asking(socket.assigns.deleting_comment, thread),
        can: can,
        cancel: cancel(scope, socket.assigns.cancel),
        with_member: MemberComponents.of(scope, row),
        flow: flow,
        # A work item in no stage at the start of its take in (`Workflow.start/2`).
        start: start(scope, flow, row, page.work_item),
        gate_recorded: recorded,
        gate_seen: gate_seen(socket, flow, seen),
        gate_note: gate_note,
        gate_compared: compared,
        stored_reads: reads,
        live_criteria: live_criteria,
        note_criteria: note_criteria,
        note_locked_from: note_locked_from(flow, note_criteria, socket.assigns.stage_pick),
        artifacts: artifacts,
        spot_artifacts: if(flow, do: artifacts, else: shown_artifacts(row)),
        no_pool: no_pool(scope, row, page.work_item),
        no_fit: no_fit(scope, row, page.work_item)
      )
      |> then(&Feedback.offer(&1, run_attempt(&1)))
      |> Feedback.placed()
      |> Feedback.load()
      |> current_tab()
      |> viewed()
      |> executions()
      |> form_page()
      |> follow_run()
      |> stop_timer()
      |> listen_to_pools()
      |> MemberComponents.again(row.number)
    else
      _gone -> gone(socket)
    end
  end

  # When the reader last saw the stage's card ask for an approval
  # (`Apiary.Stages.gate_mark/2`), which the card lists the changes since: read when it
  # starts asking and kept while it asks (`gate_seen/3`), so a refresh keeps them.
  defp seen_mark(%{assigns: %{gate_seen: {mark, _marked}}}, _scope, _row), do: mark

  defp seen_mark(_socket, _scope, %{stage_state: state})
       when state not in [:at_gate, :waiting_answers],
       do: nil

  defp seen_mark(_socket, scope, row), do: Stages.gate_mark(row, scope.user.id)

  # `{mark, marked}` while the stage card asks for an approval (`Workflow.asks_approval?/1`),
  # nil while it does not, and at Explore's Confirm gate, whose card shows no changes.
  # `marked` is whether this page marked that the reader sees it (`mark_seen/1`).
  defp gate_seen(socket, %{hold: nil, confirm_gate: false} = flow, mark) do
    if Workflow.asks_approval?(flow) and not (flow.explore and flow.on_answers != nil),
      do: socket.assigns[:gate_seen] || {mark, false}
  end

  defp gate_seen(_socket, _flow, _mark), do: nil

  # Marks that the reader sees the gate asking (`Apiary.Stages.mark_gate/2`), once, as the
  # connected page first shows what to read before the approval: on the tab of the stage, or
  # above the tabs where the stage has none. On another tab the reader has not seen it.
  defp mark_seen(%{assigns: %{gate_seen: {mark, false}} = assigns} = socket) do
    if connected?(socket) and (reading_here?(assigns) or reading_above?(assigns)) do
      Stages.mark_gate(assigns.row, scope(socket).user.id)
      assign(socket, :gate_seen, {mark, true})
    else
      socket
    end
  end

  defp mark_seen(socket), do: socket

  # The harness record of the version the work item is in, `{version_id, record}`
  # (`Processes.harness_template/1`): read once for each version, as a version that a
  # person saved reads it from the version it was based on.
  defp harness({id, _record} = kept, %Processes.Version{id: id}), do: kept

  defp harness(_kept, %Processes.Version{id: id} = version),
    do: {id, Processes.harness_template(version)}

  defp harness(_kept, _no_version), do: {nil, nil}

  # The tab of the address, by its key: `/explore` under the workflow model is the tab of the
  # first stage with a `proposal` output; the id of the stage that runs Explore's workflow is
  # Explore's tab (`:explore`).
  defp current_tab(%{assigns: %{live_action: :explore, flow: %{} = flow}} = socket) do
    assign(socket, :tab, StageTab.proposal(flow) || :explore)
  end

  defp current_tab(%{assigns: %{tab: tab, flow: %{} = flow}} = socket) when is_binary(tab),
    do: assign(socket, :tab, StageTab.key(flow, tab))

  defp current_tab(socket), do: socket

  # What the page's tab lists (`view`), and the output frames of a stage's tab or of
  # Explore's (`frames`), with the text of the first and of each that was opened, read once
  # for its version.
  defp viewed(%{assigns: %{tab: :open}} = socket), do: feedback(socket)

  defp viewed(%{assigns: assigns} = socket) do
    view =
      StageTab.view(assigns.tab, assigns.flow, %{
        item: assigns.item,
        earlier_runs: assigns.earlier_runs,
        earlier_take_ins: assigns.earlier_take_ins,
        questions: assigns.questions,
        questions_version: assigns.questions_version,
        review_comments: assigns.review_comments,
        artifacts: assigns.artifacts
      })

    {sessions, sequences} = sessions_of(view, Map.get(assigns.flow || %{}, :workflow_names, %{}))

    view =
      Map.merge(
        %{
          view
          | passed_over: passed_over_by(socket, view.passed_over),
            sessions: sessions,
            sequences: sequences
        },
        %{
          gate_passed:
            view.stage != nil and StageTab.gate_passed?(assigns.flow, view.stage, assigns.row),
          sent_back: Workflow.sent_back(assigns.flow, view.stage, assigns.row, view.runs),
          sent_to: Workflow.sent_to(assigns.flow, view.stage, assigns.row)
        }
      )

    # The delivered types read once per process version, kept with the output lists' reads;
    # none, and no read of a process version, where the reader is not shown the workflow
    # model.
    {delivered, reads} =
      if Workflow.on?(scope(socket)),
        do: OutputVersions.types_cached(assigns.row, assigns.output_reads),
        else: {[], assigns.output_reads}

    socket
    |> assign(view: view, delivered_types: delivered, output_reads: reads)
    |> source_text()
    |> reading()
    |> mark_seen()
    |> framed()
    |> marked()
    |> gated()
    |> placed()
    |> feedback()
  end

  # What to read before an approval of the current stage (`GateReading.read/2`), nil where its
  # card asks for none.
  defp reading(%{assigns: assigns} = socket) do
    assign(
      socket,
      :reading,
      GateReading.read(assigns.flow, %{
        compared: assigns.gate_compared,
        note: assigns.gate_note,
        recorded: assigns.gate_recorded
      })
    )
  end

  # The frames of the tab of the stage that waits for an approval, each output's with how its
  # check went and its approval mark (`StageComponents.gate_outputs/1`), as `gate`, but for a
  # stage with a `verification` output, whose frames show the results, and Explore's proposal;
  # and a changed demo script's with its title and steps, as `scenario`. The findings left
  # unfixed of the stages before are then in one list with the stage's.
  defp gated(%{assigns: %{flow: flow, frames: frames, findings: findings} = assigns} = socket) do
    if reading_here?(assigns) do
      outputs =
        if StageTab.verify?(flow.stage) or flow.explore,
          do: %{},
          else: StageComponents.gate_outputs(flow)

      frames =
        Enum.map(frames, fn frame ->
          Map.merge(frame, %{
            gate: outputs[{frame.type, frame[:name] || "main"}],
            scenario: get_in(flow.changes, [frame[:version_id], :scenario])
          })
        end)

      assign(socket,
        frames: frames,
        findings: [],
        reading: Map.update!(assigns.reading, :unfixed, &(&1 ++ findings))
      )
    else
      socket
    end
  end

  # The review comments that the tab and the Thread show, each with its place in words.
  defp placed(%{assigns: %{view: view, thread: thread}} = socket) do
    ons =
      for(comment <- view.review_comments, do: comment.on) ++
        for(%{comments: comments} <- thread, comment <- comments, do: comment.on)

    socket = Feedback.titled(socket, ons)
    %{spot_artifacts: artifacts, titles: titles, flow: flow} = socket.assigns

    words = fn comment ->
      Map.merge(comment, %{
        words:
          Feedback.words(comment.on, artifacts, titles) ||
            stage_name(flow, comment.stage_id) || stage_now(nil),
        headed: Feedback.headed?(socket.assigns, comment.on)
      })
    end

    assign(socket,
      view: %{view | review_comments: Enum.map(view.review_comments, words)},
      thread:
        Enum.map(thread, fn
          %{comments: comments} = event -> %{event | comments: Enum.map(comments, words)}
          event -> event
        end)
    )
  end

  # What the page shows of the reader's comments that are not sent (`Feedback`), from what it
  # read and what they typed: the marks of the tab, the column of the stage's card, and the
  # comments of the tab's stage that the column does not have. `:typed` is after a change of
  # the typed text alone (`plan/2`).
  defp feedback(%{assigns: assigns} = socket, after_change \\ :read) do
    %{row: row, offer: offer} = assigns
    stage_id = tab_stage(assigns)
    here = Feedback.listed(assigns, stage_id)
    on = commenting?(assigns)
    criteria = if(not on, do: criteria_marks(assigns))
    column? = column?(assigns)
    socket = assign(socket, :plan, column? && plan(socket, after_change))

    socket
    |> assign(
      marks: %{
        on: on,
        comments: here,
        writing: (on or criteria != nil) && assigns.writing,
        criteria: criteria
      },
      kept:
        if(stage_tab?(assigns.tab) and not (column? and stage_id == row.stage_id),
          do: here,
          else: []
        ),
      column:
        if(column?,
          do: %{
            stage: stage_now(assigns.flow),
            seen: row.stage_id,
            questions: column_questions(assigns),
            answered: answered(assigns),
            decisions: decision_places(assigns),
            comments: Feedback.listed(assigns, row.stage_id),
            on: offer,
            text: assigns.comment,
            key: assigns.stage_key,
            places: assigns.places,
            about: Feedback.about(assigns),
            changing: assigns.changing,
            writing: assigns.writing != nil,
            send: %{
              words: Feedback.send_words(socket.assigns.plan),
              disabled: nothing?(socket.assigns.plan) or send_waits?(socket.assigns.plan.possible)
            },
            unread: left_unread(socket.assigns)
          }
        )
    )
    |> Feedback.pinned(here)
  end

  # How many comments Approve leaves unread, for the line under it: none while the gate
  # waits for a run that reads them (`Apiary.Stages.gate_hold/1`).
  defp left_unread(%{flow: %{hold: %{workflow: workflow}}}) when is_binary(workflow), do: 0
  defp left_unread(%{plan: plan}), do: plan.comments + plan.open

  defp nothing?(plan), do: plan.answers + plan.decisions + plan.comments + plan.reopened == 0

  # Whether Send waits: for a run that goes on, or for a comment, where the stage takes
  # nothing else.
  defp send_waits?(possible),
    do:
      possible in [{:error, :running}, {:error, :not_waiting}] or
        match?({:error, {:run_active, _run}}, possible)

  # What Send sends now, as `Apiary.WorkItems.Feedback.plan/5` counts it. An answer with an
  # error counts too, and where the drafts cannot be read or are refused, what the page shows
  # counts: the click says why. While the reader types (`:typed`), the plan is read again only
  # where they answered another question, gave the first comment, or took an answer or the
  # last comment away: another letter changes no more than the counts.
  defp plan(socket, after_change) do
    %{comment: comment, answers: draft} = socket.assigns

    {answers, wrong} =
      case draft_answers(socket) do
        {:ok, answers} ->
          {answers, []}

        {:error, errors} ->
          wrong = Map.keys(errors)
          {:ok, answers} = draft_answers(socket, Map.drop(draft, wrong))
          {answers, wrong}
      end

    answered = Enum.sort(wrong ++ Enum.map(answers, & &1["id"]))

    given =
      socket
      |> counted(answered)
      |> Map.put(:comments, commented(socket))

    ticks = for {id, %{change: true}} <- socket.assigns.changing, do: id

    typed =
      {typed?(comment), new_comment?(socket), match?(%{change: true}, socket.assigns.writing)}

    kind = {Map.new(given, fn {what, n} -> {what, n > 0} end), answered, typed, ticks}

    with %{kind: ^kind} = plan when after_change == :typed <- socket.assigns[:plan] do
      # The comments that wait for the stage's gate stay out (`t:Feedback.plan/0`).
      Map.merge(plan, if(plan.comments == 0, do: Map.delete(given, :comments), else: given))
    else
      _read -> socket |> read_plan(answers, given) |> Map.put(:kind, kind)
    end
  end

  defp read_plan(%{assigns: %{row: row, comment: comment}} = socket, answers, given) do
    case WorkItems.Feedback.plan(
           scope(socket),
           row,
           run_attempt(socket),
           Map.merge(Feedback.typed(socket), %{answers: answers, text: comment}),
           expect_stage: row.stage_id
         ) do
      {:ok, plan} ->
        Map.merge(plan, Map.take(given, [:answers, :decisions]))

      {:error, reason} ->
        # The text typed can be the reason, so the open comments stay.
        open = if plan = socket.assigns[:plan], do: plan.open, else: 0
        refused = %{act: :next_run, noted: true, possible: {:error, reason}}
        given |> Map.merge(%{reopened: 0, open: open}) |> Map.merge(refused)
    end
  end

  # The comments that Send would send: those of the stage, and those typed and not added.
  defp commented(%{assigns: %{drafts: drafts, row: row, comment: comment}} = socket) do
    Enum.count(drafts, &(&1.stage_id == row.stage_id)) +
      Enum.count([typed?(comment), new_comment?(socket)], & &1)
  end

  defp new_comment?(socket) do
    %{new: new} = Feedback.typed(socket)
    new != nil and typed?(new.text)
  end

  defp typed?(text), do: String.trim(text) != ""

  # How many of the questions `ids` are open, `answers`, and how many a run decided.
  defp counted(%{assigns: %{questions: questions}}, ids) do
    {decisions, answers} =
      questions |> Enum.filter(&(&1.id in ids)) |> Enum.split_with(&decided?/1)

    %{answers: length(answers), decisions: length(decisions)}
  end

  # Whether the reader can comment on the outputs of the page's tab now.
  defp commenting?(%{offer: offer, tab: tab, flow: flow, item: item}),
    do: offer and acts?(tab, flow, item)

  # The marks of the rows of the newest acceptance criteria on another stage's tab, while the
  # work item is at a gate whose comments can let a run change a criterion: the comments
  # there are the current stage's. nil where the reader cannot write one.
  defp criteria_marks(%{offer: true, note_criteria: [_ | _], flow: flow} = assigns) do
    if stage_tab?(assigns.tab) and later_gate?(flow) do
      %{
        on: true,
        version: Feedback.criteria_version(assigns.spot_artifacts),
        comments: Feedback.listed(assigns, assigns.row.stage_id),
        writing: nil
      }
    end
  end

  defp criteria_marks(_assigns), do: nil

  # The id of the stage whose comments the tab marks: the current one's where the tab takes
  # a reader's moves, else the tab's; nil with no stage card.
  defp tab_stage(%{tab: tab, flow: flow, item: item, row: row}) do
    cond do
      acts?(tab, flow, item) or not stage_tab?(tab) -> row.stage_id
      tab == :explore -> flow && flow.explore_id
      true -> tab
    end
  end

  defp stage_tab?(tab), do: tab == :explore or is_binary(tab)

  # Whether a card in the rail has the column: the questions, the proposal or the gate waits,
  # and the reader can comment, or, where they may not, answer or change a decision. Where a
  # stage that stopped takes no Send, none of it is offered but the questions of another
  # process (`beside` of `can/4`), which the reader can answer wherever the stage waits. A
  # paused work item has no column: what waits comes back with it, and with the drafts.
  defp column?(%{start: start, flow: flow, item: item, can: can, offer: offer} = assigns) do
    waits? =
      if step_card?(flow, item),
        do: status(item) in [:questions, :confirm],
        else:
          not flow.ended and
            (status(item) in [:questions, :confirm] or
               flow.state in [:at_gate, :waiting_answers])

    is_nil(start) and not paused?(flow) and
      (can.beside or
         (waits? and not held?(flow) and
            (offer or (not can.send and (answering?(can, item) or changeable?(assigns))))))
  end

  # Whether the page shows a stopped process beside the stage in place of what the stage asks
  # (`held_state` of `Workflow.page/3`).
  defp held?(%{held_state: state}) when state != nil, do: true
  defp held?(_flow), do: false

  # Whether a run of the stage whose outputs wait decided a question that the reader may
  # change.
  defp changeable?(%{can: can, questions: questions, row: row, flow: flow}) do
    explore_id = flow && flow.explore_id

    can.change and
      Enum.any?(
        questions,
        &(decided?(&1) and (flow == nil or (&1[:stage_id] || explore_id) == row.stage_id))
      )
  end

  # The open questions as the column lists them.
  defp column_questions(assigns) do
    for %{state: :open} = question <- assigns.questions,
        not decision?(question),
        do: place(assigns, question, "question", drafted_answer?(assigns.answers[question.id]))
  end

  defp answered(assigns) do
    if answering?(assigns.can, assigns.item),
      do: assigns |> column_questions() |> Enum.count(& &1.answered)
  end

  # The changed decisions, each at its row: in the Open questions frame while a question is
  # open, else in the Decisions frame.
  defp decision_places(assigns) do
    row = if open?(assigns.questions), do: "open-decision", else: "decisions-decision"
    for question <- changed_decisions(assigns), do: place(assigns, question, row, false)
  end

  # The place of a question on this tab where the tab draws it, else on the tab with the
  # questions' form (`question_path/4`).
  defp place(assigns, question, row, answered) do
    %{tab: tab, flow: flow, item: item, number: number, current_scope: scope} = assigns
    n = question.number

    prefix =
      cond do
        tab == :questions and row != "decisions-decision" -> "work-item-questions"
        not acts?(tab, flow, item) -> nil
        tab == :explore -> "work-item-explore"
        true -> "work-item-tab"
      end

    prefix =
      if prefix in ["work-item-explore", "work-item-tab"] and row != "decisions-decision",
        do: prefix <> "-questions",
        else: prefix

    %{
      number: n,
      text: question.text,
      answered: answered,
      here: prefix != nil,
      path: if(prefix, do: "##{prefix}-#{row}-#{n}", else: question_path(scope, number, flow, n))
    }
  end

  # The column with what the whole page decides: its filled button (`:field` for the form of
  # a comment, which is open, `:stage` for a text typed under the menu, `:send`, `:approve` or
  # nil), whether Approve is off (`approve_off?/1`), and why the last Send was not made. While
  # the stage waits for answers, Approve that is on takes the place of Send, and one that is
  # off leaves no comment unread.
  defp shown_column(%{column: nil}), do: nil

  defp shown_column(%{column: column} = assigns) do
    off? = approve_off?(assigns)

    column =
      case {assigns.flow, off?} do
        {%{on_answers: %{}}, false} -> %{column | send: nil}
        {%{on_answers: %{}}, true} -> %{column | unread: 0}
        _at_gate -> column
      end

    approve? =
      if step_card?(assigns.flow, assigns.item),
        do:
          (status(assigns.item) == :confirm or match?(%{on_answers: %{}}, assigns.flow)) and
            assigns.can.act and not approve_waits?(assigns),
        else: :approve in StageComponents.gate_controls(assigns.flow, nil) and not off?

    filled =
      cond do
        assigns.writing != nil or assigns.changing != %{} -> :field
        confirming?(assigns) or not frame_filled?(assigns.flow, assigns.tab) -> nil
        Feedback.menu?(column) and typed?(column.text) -> :stage
        column.send && not column.send.disabled -> :send
        approve? -> :approve
        true -> nil
      end

    column
    |> Map.merge(%{filled: filled, approve_off: off?})
    |> Map.put(:error, assigns.move_error || answer_error(assigns.form_error))
  end

  # The name of the stage whose comments the tab lists after its stage ended.
  defp kept_stage(tab, flow),
    do: (is_binary(tab) && stage_name(flow, tab)) || explore_name(flow)

  # The place of the comment `going` in view: on its stage's tab, or for a criterion with no
  # row there on the tab of the stage that made it, in its output's frame, which opens, at
  # its sentence, its criterion's row or its screen; a film or a picture in the verification's.
  defp go(%{assigns: %{going: nil}} = socket), do: socket
  defp go(%{redirected: redirected} = socket) when redirected != nil, do: socket

  defp go(%{assigns: %{going: id} = assigns} = socket) do
    with %{version: %{} = version} = draft <- Feedback.find(socket, id),
         tab when tab != nil <- place_tab(assigns, draft, version) do
      if tab == assigns.tab,
        do: socket |> assign(:going, nil) |> go(draft, version),
        else: push_patch(socket, to: tab_path(scope(socket), assigns.number, tab, assigns.flow))
    else
      _none -> assign(socket, :going, nil)
    end
  end

  # The key of the tab with the place of `draft`; nil where the stage has no tab.
  defp place_tab(%{flow: nil}, _draft, _version), do: :explore

  defp place_tab(%{flow: flow, tab: shown} = assigns, draft, version) do
    here? = stage_tab?(shown) and tab_stage(assigns) == draft.stage_id
    tab = if here?, do: shown, else: tab_key(flow, draft.stage_id)
    made = draft.spot["criterion"] && tab_key(flow, version.stage_id || flow.explore_id)

    cond do
      made == nil or made == shown -> made || tab
      tab in [nil, shown] and place_frame(assigns.frames, version.artifact) == nil -> made
      true -> tab
    end
  end

  defp tab_key(flow, stage_id) do
    with %{key: key} <- StageTab.tab(flow, StageTab.key(flow, stage_id)), do: key
  end

  # Whether a comment at the place `at` (`Feedback.recovered/1`) is over the frame: a mockup's
  # has the version alone.
  defp frame_at?(frame, %{"frame" => id}) when is_binary(id),
    do: id == "work-item-tab-output-#{StageComponents.frame_key(frame)}"

  defp frame_at?(%{version_id: id}, %{"version" => id}) when is_binary(id), do: true
  defp frame_at?(_frame, _at), do: false

  # The frame with the places of an output, the verification's for the criteria's.
  defp place_frame(frames, %{type: type, name: name}) do
    Enum.find(frames, &(&1.type == type and (&1[:name] || "main") == name)) ||
      if(type == "acceptance-criteria", do: Enum.find(frames, &(&1.type == "verification")))
  end

  defp go(socket, draft, %{artifact: %{type: type} = artifact} = version) do
    frames = socket.assigns.frames
    shown = Feedback.at(socket.assigns.titles, draft)
    verification = shown && Enum.find(frames, &(&1.type == "verification"))
    frame = verification || place_frame(frames, artifact)

    cond do
      frame ->
        id = "work-item-tab-output-#{StageComponents.frame_key(frame)}"

        socket =
          socket
          |> update(:opened_frames, &MapSet.put(&1, {frame.type, frame[:name] || "main"}))
          |> viewed()

        same? = frame[:version_id] == version.public_id
        viewer = socket.assigns.mockup_viewers[version.public_id]

        case draft.spot do
          _spot when verification != nil ->
            Feedback.show(socket, id, "#{id}-#{shown}")

          %{"screen" => screen} = spot when viewer != nil ->
            socket
            |> Feedback.open(viewer, screen, {get_in(spot, ["element", "selector"]), nil})
            |> Feedback.show(id)

          %{"quote" => sentence} when same? ->
            Feedback.show(socket, id, nil, sentence)

          %{"criterion" => criterion} ->
            # A verification has the criteria's rows in its matrix.
            row = if frame.type == "verification", do: "matrix-#{criterion}", else: criterion
            Feedback.show(socket, id, "#{id}-parts-#{row}")

          _spot ->
            Feedback.show(socket, id)
        end

      type == "proposal" and socket.assigns.proposal != nil ->
        same? = version.number == socket.assigns.proposal.version
        Feedback.show(socket, "work-item-explore-proposal", nil, same? && draft.spot["quote"])

      true ->
        socket
    end
  end

  # The text of the change request that the work item was taken in from, read only while
  # its tab shows, as it can be long.
  defp source_text(%{assigns: %{tab: :ticket, row: row}} = socket),
    do: assign(socket, :source_text, WorkItems.source_text(scope(socket), row))

  defp source_text(socket), do: assign(socket, :source_text, nil)

  # A work item in no stage at the start of its take in (`Workflow.start/2`), with its
  # start run as the page shows it, linked where the reader may read runs.
  defp start(scope, nil, row, item) do
    with true <- Workflow.on?(scope),
         %{} = start <- Workflow.start(scope, row) do
      Map.put(start, :run, start_run(scope, item[:run]))
    else
      _none -> nil
    end
  end

  defp start(_scope, _flow, _row, _item), do: nil

  defp start_run(_scope, nil), do: nil

  defp start_run(scope, run) do
    ctx = %{scope: scope, readable: RunPaths.readable(scope, [run.workspace_id])}
    Map.put(run, :path, RunPaths.run_path(ctx, run))
  end

  # The Executions tab's canvas (`Executions.view/4`), read on each read of the page while
  # the tab shows; nil on any other tab. The canvas follows the view in its `data-view`,
  # which the page sends again only when the view changed, also after a reconnect. The
  # names of the members the gates list are read once, and again only when the gates
  # list other members (`Executions.people_key/1`). A work item at the start of its take
  # in draws the stages of its process version, none reached yet (`Workflow.start/2`).
  defp executions(%{assigns: %{tab: :executions, flow: nil, start: %{} = start}} = socket),
    do: executions(socket, start)

  defp executions(%{assigns: %{tab: :executions, flow: %{} = flow}} = socket),
    do: executions(socket, flow)

  defp executions(socket), do: assign(socket, :executions, nil)

  defp executions(%{assigns: assigns} = socket, flow) do
    key = Executions.people_key(flow.document)

    people =
      case assigns[:executions_people] do
        {^key, people} -> people
        _other -> Executions.people(scope(socket), flow.document)
      end

    socket
    |> assign(:executions_people, {key, people})
    |> assign(:executions, Executions.view(scope(socket), assigns.row, flow, people))
  end

  # The frames, each whose version is a change no person's approval lists yet
  # (`flow.changes`, `Workflow.page/2`) with `changed`, its mark for the reader
  # (`GateChanges.mark/2`), which the frame's caption shows after the version.
  defp marked(%{assigns: %{frames: [_ | _] = frames, flow: %{changes: changes}}} = socket)
       when changes != %{} do
    marks =
      Map.new(changes, fn {_id, change} ->
        {{change.type, change.name, change.version.number},
         GateChanges.mark(change.of, change.whose)}
      end)

    frames =
      Enum.map(frames, fn frame ->
        case marks[{frame.type, frame[:name] || "main", frame.version}] do
          nil -> frame
          mark -> Map.put(frame, :changed, mark)
        end
      end)

    assign(socket, :frames, frames)
  end

  defp marked(socket), do: socket

  # The sessions of the stage tab's runs whose stage has `shared_run: true` in the run's
  # process version, and that stage's sequence there, each by the run's public id
  # (`Apiary.Stages.shared_sequences/1`, `Apiary.Stages.run_sessions/1`), each session
  # with its workflow's name in `names` (`workflow_name`); none on another tab.
  defp sessions_of(%{stage: %{}, runs: runs}, names) do
    case for(%{id: id} when is_binary(id) <- runs, do: id) do
      [] ->
        {%{}, %{}}

      ids ->
        sequences = Stages.shared_sequences(ids)
        shared = Enum.filter(ids, &Map.has_key?(sequences, &1))

        sessions =
          Map.new(Stages.run_sessions(shared), fn {id, rows} ->
            {id, Enum.map(rows, &Map.put(&1, :workflow_name, session_name(names, &1)))}
          end)

        {sessions, sequences}
    end
  end

  defp sessions_of(_view, _names), do: {%{}, %{}}

  defp session_name(names, %{workflow: workflow}) when is_binary(workflow),
    do: Apiary.Stages.workflow_name(names, workflow)

  defp session_name(_names, _session), do: nil

  # The person of the approval that put the work item on the track that passed the stage over
  # (`Apiary.Stages.stage_skips/1`), as the components show a person, Former member for one
  # whose account is gone.
  defp passed_over_by(socket, %{approved: %{user_id: id} = approved} = skip) do
    person = socket |> scope() |> View.people(List.wrap(id)) |> View.person(id)
    %{skip | approved: Map.put(approved, :by, person)}
  end

  defp passed_over_by(_socket, skip), do: skip

  # Explore's tab has its frames under the proposal, so none while it shows no proposal,
  # such as after Take in again until a run writes one.
  defp framed(%{assigns: %{view: %{stage: %{} = stage}} = assigns} = socket)
       when assigns.tab != :explore or not is_nil(assigns.proposal) do
    outputs = output_frames(assigns, stage)

    {_version_id, record} = assigns.harness

    # Explore's tab has no input frames, and its first output is the proposal, which has
    # its approval in the frame that `explore_tab/1` draws.
    {inputs, index} =
      if assigns.tab == :explore,
        do: {[], []},
        else:
          {StageTab.input_frames(
             assigns.flow,
             stage,
             assigns.artifacts,
             record,
             Stages.gate_delivered(assigns.row, assigns.row.process_version, assigns.artifacts)
           ), assigns.flow.index}

    # A link to a place in a frame, such as an About line's link to a criterion's row,
    # opens the frame of its type (`?open=<type>`), so the row is read and shown. So is
    # the frame of a change that an approval would cover (`changed_frame?/2`).
    frames =
      outputs
      |> StageTab.with_inputs(inputs, Processes.agent_types(record))
      |> StageTab.approved(stage, index)
      |> Enum.map(&approver(socket, &1))
      |> Enum.map(
        &if(&1.type == assigns.linked_frame or changed_frame?(assigns, &1),
          do: %{&1 | open: true},
          else: &1
        )
      )

    # The verification is read whatever the frame's fold for a link to a criterion
    # (`?criterion=<id>`), whose frame opens where it has the criterion. A frame of the kind
    # `:row` shows no text, so none is read for it.
    wanted =
      for %{type: type, name: name, open: open} = frame <- frames,
          frame.kind != :row,
          open or MapSet.member?(assigns.opened_frames, {type, name}) or
            (type == "verification" and assigns.linked_criterion != nil),
          do: read_key(frame, assigns)

    {texts, reads} =
      Enum.reduce(wanted, {assigns.frame_texts, assigns.stored_reads}, fn key, {texts, reads} ->
        if Map.has_key?(texts, key) do
          {texts, reads}
        else
          {read, reads} = read_output(socket, key, reads)
          {Map.put(texts, key, read), reads}
        end
      end)

    texts = View.shown_outputs(scope(socket), assigns.number, texts)

    {frames, reads} =
      Enum.map_reduce(frames, reads, fn
        %{kind: :row} = frame, reads ->
          {Map.put(frame, :read, nil), reads}

        frame, reads ->
          frame
          |> Map.put(:read, Map.get(texts, read_key(frame, assigns), :unread))
          |> verify_frame(socket, reads)
      end)

    {frames, reads} = Enum.map_reduce(frames, reads, &with_changes(&1, assigns, &2))
    {output_lists, output_reads} = output_lists(socket, frames)

    frames =
      for frame <- frames do
        id =
          frame[:version_id] ||
            Feedback.version_id(
              assigns.artifacts,
              frame.type,
              frame[:name] || "main",
              frame.version
            )

        Map.put(frame, :version_id, id)
      end

    {frames, socket} = Enum.map_reduce(frames, socket, &Feedback.worded/2)
    {frames, viewers} = with_viewers(socket, frames)

    # A viewer made again has no pins yet.
    kept = Map.filter(assigns.pinned, fn {id, _} -> viewers[id] == assigns.mockup_viewers[id] end)

    assign(socket,
      frames: frames,
      mockup_viewers: viewers,
      pinned: kept,
      output_frames: outputs != [],
      findings: unfixed(socket, stage),
      frame_texts: texts,
      stored_reads: reads,
      output_lists: output_lists,
      output_reads: output_reads
    )
  end

  defp framed(socket),
    do:
      assign(socket,
        frames: [],
        mockup_viewers: %{},
        output_frames: false,
        findings: [],
        output_lists: []
      )

  # Whether the frame shows what an approval of the stage would accept as changed: the
  # criteria, or a demo script's title and steps.
  defp changed_frame?(assigns, %{version_id: id}) do
    reading_here?(assigns) and
      (assigns.flow.changes[id][:scenario] != nil or
         Enum.any?(assigns.reading.compared, fn {_name, compared} -> compared.version_id == id end))
  end

  defp changed_frame?(_assigns, _frame), do: false

  # The frames, each read frame of a mockup of pages with `mockup`, the public id of its
  # version, and the viewers of those versions (`ApiaryWeb.ArtifactLive.MockupViewer`),
  # by that id: a viewer the page has kept stays as it is, so its switch, its seen screens
  # and its current screen hold across page builds. A frame that is not read yet (folded)
  # has no viewer, so its frame loads no screen.
  defp with_viewers(%{assigns: assigns} = socket, frames) do
    Enum.map_reduce(frames, %{}, fn
      %{type: "mockup", read: nil} = frame, viewers ->
        case viewer(socket, frame, Map.merge(assigns.mockup_viewers, viewers)) do
          nil ->
            {frame, viewers}

          viewer ->
            {Map.put(frame, :mockup, viewer.version), Map.put(viewers, viewer.version, viewer)}
        end

      frame, viewers ->
        {frame, viewers}
    end)
  end

  defp viewer(%{assigns: assigns} = socket, frame, kept) do
    name = Map.get(frame, :name, "main")

    version =
      Enum.find_value(assigns.artifacts, fn artifact ->
        if artifact.type == "mockup" and artifact.name == name,
          do: Enum.find(artifact.versions, &(&1.number == frame.version))
      end)

    cond do
      is_nil(version) ->
        nil

      Map.has_key?(kept, version.public_id) and
          kept[version.public_id].commenting != nil == commenting?(assigns) ->
        kept[version.public_id]

      true ->
        with {:ok, index} <- Load.mockup(Load.type(assigns.row, "mockup"), version) do
          socket
          |> MockupViewer.new(
            scope(socket),
            assigns.frame_session,
            assigns.row,
            version,
            index,
            comments: commenting?(assigns)
          )
          |> Map.merge(Map.take(kept[version.public_id] || %{}, [:areas, :current]))
        end
    end
  end

  # The findings left unfixed of the stages before `stage` in the current take in
  # (`Apiary.Findings.unfixed/2`), for the frame Findings left unfixed on its tab: the open
  # ones of the stages the work item has left, and those a person accepted, so a stage
  # not reached yet does not list the open findings of the stage the work item is in. Read
  # on each page build, as a run of another process can raise or close one while the work
  # item stays where it is.
  defp unfixed(%{assigns: %{flow: %{stages: stages}, row: row}} = socket, stage) do
    earlier = Enum.take_while(stages, &(&1.id != stage.id))
    left = for s <- Enum.take_while(earlier, &(&1.id != row.stage_id)), do: s.id

    Workflow.unfixed(
      scope(socket),
      row
      |> Findings.unfixed(Enum.map(earlier, & &1.id))
      |> Enum.filter(&(&1.accepted != nil or &1.stage_id in left)),
      Map.new(earlier, &{&1.id, &1.name})
    )
  end

  defp unfixed(_socket, _stage), do: []

  # The output list of each delivered type that the stage outputs and the tab has a frame
  # of, in place of the frames of the type, in the order of the harness record:
  # `%{type:, rows:, names:, titles:, qory:, stage_names:}`. `[]` on any other tab, and no
  # list for a type with no version to list. The rows have the address of their run's page
  # where the reader may read runs (`Apiary.OutputVersions.list/4`). `stage_names` are the
  # names of every stage of the work item's process version, by id, so a row stored at a
  # stage of another process has its stage's name.
  defp output_lists(%{assigns: %{view: %{stage: stage}, row: row} = assigns} = socket, frames) do
    reads = assigns.output_reads

    if frames == [] do
      {[], reads}
    else
      {types, reads} = OutputVersions.types_cached(row, reads)

      types =
        Enum.filter(types, &(&1 in stage.outputs and Enum.any?(frames, fn f -> f.type == &1 end)))

      # Each type reads from the cache kept so far, and the cache returned keeps what any of
      # them used.
      types_read = Map.filter(reads, &match?({{:types, _id}, _types}, &1))

      Enum.flat_map_reduce(types, types_read, fn type, used ->
        case OutputVersions.list_cached(row, type, assigns.artifacts, nil, reads) do
          {[], kept} -> {[], Map.merge(used, kept)}
          {rows, kept} -> {[output_list(socket, type, rows)], Map.merge(used, kept)}
        end
      end)
    end
  end

  defp output_list(%{assigns: assigns} = socket, type, rows) do
    scope = scope(socket)

    ctx = %{
      scope: scope,
      readable: RunPaths.readable(scope, Enum.map(rows, & &1.workspace_id))
    }

    rows =
      Enum.map(rows, fn row ->
        path = RunPaths.run_path(ctx, %{number: row.run, workspace_id: row.workspace_id})
        Map.put(row, :path, path)
      end)

    # The harness is read only where a row failed as `invalid`, the one row whose next step
    # depends on it.
    qory =
      Enum.any?(rows, &match?(%{delivery: {:failed, :invalid, _}}, &1)) and
        OutputVersions.qory_harness?(assigns.row)

    %{
      type: type,
      rows: rows,
      names: OutputVersions.names(assigns.row, rows),
      titles: OutputVersions.applied_titles(rows),
      qory: qory,
      stage_names:
        Map.new(Processes.stages(Processes.version_for(assigns.row)), &{&1["id"], &1["name"]})
    }
  end

  # The output frames of the tab of `stage`: on a tab whose stage has a `verification`
  # output (`StageTab.verify?/1`), the verification and the row frames of the newest
  # versions the take in's runs wrote (`StageTab.verify_frames/2`); on any
  # other tab, one frame for each version an approval of the stage records
  # (`StageTab.frames/1`), on Explore's without the proposal, which that tab draws
  # (`StageTab.beside_proposal/1`).
  defp output_frames(assigns, stage) do
    if StageTab.verify?(stage) do
      # `assigns.view.artifacts` has only the versions made at the tab's stage
      # (`StageTab.artifacts/3`), so `StageTab.newest/3`, which filters by take in, sees
      # only this stage's versions: a stage that started no run has no output frame.
      newest =
        assigns.row
        |> ExploreView.newest_outputs(stage.id, stage.outputs)
        |> StageTab.newest(assigns.view.artifacts, assigns.row.take_in)

      StageTab.verify_frames(stage, newest)
    else
      recorded = recorded(assigns, stage.id)

      if assigns.tab == :explore,
        do: recorded |> StageTab.beside_proposal() |> StageTab.frames(),
        else: StageTab.frames(recorded)
    end
  end

  # An input frame of a delivered type on Verify's tab (`StageTab.verify?/1`), with
  # `changes`: for each artifact the frame lists (`row_artifacts/4`), one for each target,
  # the change its newest version makes, `%{id:, title:, url:, standing:, mark:}`
  # (`OutputVersions.gate_line/3`, `ArtifactComponents.uncounted_mark/1`), which the frame
  # shows in place of its rows. With no `changes` where a version has no
  # title or failed as `invalid` (`StageComponents.titled?/1`), as its gate line does, so
  # the frame keeps its rows. Each JSON document is read once (`VerifyTab.stored_json/3`).
  defp with_changes(%{input: true, type: type} = frame, assigns, reads) do
    %{artifacts: artifacts, view: view, row: row, delivered_types: delivered} = assigns

    with true <- StageTab.verify?(view.stage) and type in delivered,
         [_ | _] = listed <- row_artifacts(artifacts, frame, view, row) do
      {changes, reads} =
        Enum.map_reduce(listed, reads, &frame_change(&1, type, &2))

      if Enum.all?(changes), do: {Map.put(frame, :changes, changes), reads}, else: {frame, reads}
    else
      _none -> {frame, reads}
    end
  end

  defp with_changes(frame, _assigns, reads), do: {frame, reads}

  # The change of the version of `artifact` that the frame's row shows, as the list does
  # (`Artifacts.newest_counted/1`, else the newest); nil for none and for no title.
  defp frame_change(artifact, type, reads) do
    case Artifacts.newest_counted(artifact) || List.first(artifact.versions) do
      nil ->
        {nil, reads}

      version ->
        reads = VerifyTab.stored_json(reads, version.public_id, version)
        line = OutputVersions.gate_line(version, type, reads[{:json, version.public_id}])
        mark = ArtifactComponents.uncounted_mark(version)

        change =
          if StageComponents.titled?(line),
            do: %{
              id: artifact.public_id,
              title: line.title,
              url: line.url,
              # A version that does not count and was not sent is never delivered.
              standing: if(mark && is_nil(version.delivery), do: :none, else: line.standing),
              mark: mark
            }

        {change, reads}
    end
  end

  # The member of a frame's approval (`StageTab.approved/3`) as the components show a
  # person (`View.person/2`), Former member for one whose account is gone: read for that
  # frame alone, as they may be in no other part of the page.
  defp approver(socket, %{approval: %{automatic: false, by: id} = approval} = frame) do
    person = socket |> scope() |> View.people(List.wrap(id)) |> View.person(id)
    %{frame | approval: %{approval | by: person}}
  end

  defp approver(_socket, frame), do: frame

  # A frame's key among the texts the page read: its type, name and version. A
  # verification's key has each version its frame shows (`verified/2`) and the newest
  # acceptance criteria's version too, whose texts its rows show, so a new version of the
  # criteria reads it again.
  defp read_key(
         %{type: "verification", name: "main", version: version},
         %{artifacts: artifacts} = assigns
       ) do
    criteria =
      case Enum.find(artifacts, &(&1.type == "acceptance-criteria" and &1.name == "main")) do
        nil -> nil
        artifact -> artifact |> Artifacts.newest_counted() |> then(&(&1 && &1.public_id))
      end

    {"verification", "main", version, Enum.map(verified(version, assigns), & &1.number), criteria}
  end

  defp read_key(%{type: type, name: name, version: version}, _assigns),
    do: {type, name, version}

  # The versions of the verification `main` that the frame of its version `number` shows:
  # the newest of each target at the stage that made it (`ChangeOutcome.to_approve/3`), as
  # the runs of each target write their results; for a version not among those, such as an
  # older one, that version alone.
  defp verified(number, %{artifacts: artifacts, row: row}) do
    for %{type: "verification", name: "main"} = artifact <- artifacts,
        %{number: ^number} = version <- artifact.versions,
        newest = ChangeOutcome.to_approve(artifacts, version.stage_id, row.take_in),
        shown <- if(Enum.any?(newest, &(&1.number == number)), do: newest, else: [version]),
        do: shown
  end

  # A verification is read as its parts (`Verification.verification/1`), those of each
  # target (`verified/2`) by the target's name, with the newest acceptance criteria; and the
  # acceptance criteria as their table (`Verification.criteria/1`), each from its JSON
  # document; else, as any other output, as Markdown. `reads` is what the page read from
  # the store before (`stored_reads`), by version: a version never changes, so each is
  # read once. Each clause returns the read and `reads`.
  defp read_output(socket, {"verification", "main", number, _numbers, _criteria}, reads) do
    %{artifacts: artifacts} = assigns = socket.assigns

    {read, reads} =
      VerifyTab.verifications(artifacts, verified(number, assigns), scope(socket), reads)

    if Enum.any?(read, &(&1.version.number == number)) do
      {criteria, _version, reads} = VerifyTab.newest_criteria(artifacts, reads)

      {{:verification, Enum.map(read, &Map.put(&1, :criteria, criteria))}, reads}
    else
      {shown_output(socket, {"verification", "main", number}), reads}
    end
  end

  defp read_output(socket, {"acceptance-criteria", "main", number} = key, reads) do
    version =
      for %{type: "acceptance-criteria", name: "main"} = artifact <- socket.assigns.artifacts,
          %{number: ^number} = version <- artifact.versions,
          reduce: nil,
          do: (_found -> version)

    with %{public_id: id} <- version,
         reads = VerifyTab.stored_json(reads, id, version),
         %{} = criteria <- Verification.criteria(reads[{:json, id}]) do
      {{:criteria, criteria}, reads}
    else
      _none -> {shown_output(socket, key), reads}
    end
  end

  defp read_output(socket, key, reads), do: {shown_output(socket, key), reads}

  # The output's Markdown as read, which `View.shown_outputs/3` renders.
  defp shown_output(%{assigns: %{row: row}}, {type, name, version}),
    do: ExploreView.output(row, type, version, name)

  # The flow with a line for each newest delivered version that has a target
  # (`OutputVersions.gate_line/3`), its JSON document read once per version
  # (`VerifyTab.stored_json/3`), and `reads`.
  # shortcut: each version is read again (`get_version!/1`, 6 queries) and its schema read
  # with `gate_line/3` on each page build, as its delivery can change, read them from the
  # artifact list of `Workflow.page/3` when a page build is slow
  defp with_lines(%{delivered: [_ | _] = delivered} = flow, reads) do
    {lines, reads} =
      Enum.flat_map_reduce(delivered, reads, fn %{id: id} = indexed, reads ->
        reads = VerifyTab.stored_json(reads, id, indexed)
        version = Artifacts.get_version!(id)
        line = OutputVersions.gate_line(version, version.artifact.type, reads[{:json, id}])

        if is_binary(line.target),
          do: {[Map.put(line, :type, version.artifact.type)], reads},
          else: {[], reads}
      end)

    {%{flow | lines: lines}, reads}
  end

  defp with_lines(flow, reads), do: {flow, reads}

  @doc false
  # The flow on a stage with a `verification` output (`StageTab.verify?/1`) with `look_at`,
  # the lines of each verification that an approval would cover
  # (`ChangeOutcome.to_approve/3`, `look_at/1`), which the stage's tab shows and the
  # change request then gets where the verification has criteria; and `reads`.
  @spec with_look_at(map | nil, [map], integer | nil, map) :: {map | nil, map}
  def with_look_at(%{stage: %{} = stage} = flow, artifacts, take_in, reads) do
    if StageTab.verify?(stage) do
      versions = ChangeOutcome.to_approve(artifacts, stage.id, take_in)
      reads = Enum.reduce(versions, reads, &VerifyTab.stored_json(&2, &1.public_id, &1))
      lines = Enum.flat_map(versions, &ChangeOutcome.look_at(reads[{:json, &1.public_id}]))
      {%{flow | look_at: Enum.uniq(lines)}, reads}
    else
      {flow, reads}
    end
  end

  def with_look_at(flow, _artifacts, _take_in, reads), do: {flow, reads}

  # The flow where the card asks for an approval (`Workflow.asks_approval?/1`) with the title
  # and steps of each changed demo script (`flow.changes`, `VerifyTab.script_scenario/2`), as
  # its `scenario`, nil where its document could not be read. Each JSON document is read once
  # per version (`VerifyTab.stored_json/3`). Returns the flow and `reads`.
  defp with_scenarios(%{changes: changes} = flow, reads) when changes != %{} do
    if Workflow.asks_approval?(flow), do: scenarios(flow, reads), else: {flow, reads}
  end

  defp with_scenarios(flow, reads), do: {flow, reads}

  defp scenarios(flow, reads) do
    {changes, reads} =
      Enum.map_reduce(flow.changes, reads, fn
        {id, %{type: "demo-script"} = change}, reads ->
          reads = VerifyTab.stored_json(reads, id, change.version)

          scenario =
            case reads[{:json, id}] do
              %{} = data -> VerifyTab.script_scenario(change.name, data)
              nil -> nil
            end

          {{id, Map.put(change, :scenario, scenario)}, reads}

        entry, reads ->
          {entry, reads}
      end)

    {%{flow | changes: Map.new(changes)}, reads}
  end

  # A frame as the tab draws it, once read: a verification, read as its parts or shown as
  # its Markdown, with the member who accepted the stage's escalation (`accepted/3`); one
  # of several targets has no version, as each target has its version. Returns the frame
  # and `reads`.
  defp verify_frame(%{read: {:criteria, _criteria}} = frame, _socket, reads),
    do: {%{frame | kind: :criteria}, reads}

  defp verify_frame(%{read: {:verification, verifications}} = frame, socket, reads) do
    %{artifacts: artifacts, row: row} = assigns = socket.assigns

    verifications =
      for %{version: %{number: number}} = verification <- verifications,
          do: Verification.with_proof(verification, artifacts, row.take_in, number)

    linked = VerifyTab.linked(verifications, assigns.linked_criterion, assigns.linked_target)

    frame
    |> Map.merge(%{
      kind: :verification,
      read: {:verification, verifications},
      open: frame.open or linked != nil,
      versions?: length(verifications) > 1
    })
    |> accepted(socket, reads)
  end

  defp verify_frame(%{type: "verification", read: read} = frame, socket, reads)
       when is_map(read),
       do: accepted(frame, socket, reads)

  defp verify_frame(frame, _socket, reads), do: {frame, reads}

  # The member who accepted as it is the newest escalation of the stage after the run
  # pushed the frame's verification (`Apiary.Stages.accepted/2`), by name, as the page
  # shows a person (`View.person/2`); nil for none. It is read again only when the stage's
  # place changes (stage, state, round or entry), as an accept changes the state: `reads`
  # keeps the one answer of the newest place.
  defp accepted(%{version: number} = frame, %{assigns: assigns} = socket, reads) do
    %{row: row, view: %{stage: stage}} = assigns

    key =
      {:accepted, stage.id, number,
       {row.stage_id, row.stage_state, row.stage_round, row.stage_entry}}

    case reads do
      %{^key => name} ->
        {Map.put(frame, :accepted, name), reads}

      _unread ->
        name = accepted_name(frame, socket)

        reads =
          reads
          |> Map.reject(fn {read, _name} -> match?({:accepted, _, _, _}, read) end)
          |> Map.put(key, name)

        {Map.put(frame, :accepted, name), reads}
    end
  end

  defp accepted_name(%{type: type, version: number}, %{assigns: assigns} = socket) do
    pushed =
      for %{type: ^type, name: "main"} = artifact <- assigns.view.artifacts,
          %{number: ^number, inserted_at: at} <- artifact.versions,
          do: at

    with [at] <- pushed,
         %{by: id, at: accepted} <- Stages.accepted(assigns.row, assigns.view.stage.id),
         false <- DateTime.before?(accepted, at) do
      socket |> scope() |> View.people(List.wrap(id)) |> View.person(id) |> Map.get(:name)
    else
      _none -> nil
    end
  end

  # The artifacts of the frame's type that a frame of the tab lists, `main` first and then
  # by name (`Apiary.Artifacts.name_order/1`): `main`, and each other name with a version
  # that a run of the take in wrote (`Artifacts.of_take_in/2`), so an earlier take in's
  # names stay off the tab. An output frame counts the versions written at the stage; an
  # input frame (`StageTab.input_frames/5`, `input: true`) counts those of every stage, as
  # an earlier stage wrote its input, such as a pull request named after its target.
  defp named(artifacts, frame, view, row) do
    written = if frame[:input], do: artifacts, else: view.artifacts

    taken =
      for artifact <- Artifacts.of_take_in(written, row.take_in),
          into: MapSet.new(),
          do: {artifact.type, artifact.name}

    artifacts
    |> Enum.filter(
      &(&1.type == frame.type and (&1.name == "main" or {frame.type, &1.name} in taken))
    )
    |> Enum.sort_by(&Artifacts.name_order(&1.name))
  end

  # The artifacts a frame's row lists: on the tab of a stage with a `verification` output,
  # those of the frame's type (`named/4`); elsewhere, the artifact of the frame's type and
  # name.
  defp row_artifacts(artifacts, output, view, row) do
    if StageTab.verify?(view.stage),
      do: named(artifacts, output, view, row),
      else: Enum.filter(artifacts, &(&1.type == output.type and &1.name == output.name))
  end

  # The artifacts of a frame's rows, the one that has the frame's version (`version_id`)
  # with that version alone, so its row links the version of the caption. An input frame of
  # a delivered type keeps the newest, which an approval covers; the stage that outputs the
  # type has its output list instead of rows (`output_lists/2`).
  defp at_version(artifacts, %{version_id: id, type: type}, delivered) do
    for artifact <- artifacts do
      case Enum.filter(artifact.versions, &(&1.public_id == id and type not in delivered)) do
        [] -> artifact
        framed -> %{artifact | versions: framed}
      end
    end
  end

  defp at_version(artifacts, _frame, _delivered), do: artifacts

  # The label of the artifact rows on every tab: a version of a type in `delivered`, the
  # delivered types of the work item's process version, reads the type in words and the
  # number, "pull request v2", not the name of its target; any other row reads as
  # `ArtifactComponents.title/2`. With `standing: true`, for the row of Verify's gate,
  # where its delivery stands follows (`delivered_label/2`).
  defp output_label(delivered, opts \\ [])
  defp output_label([], _opts), do: nil

  defp output_label(delivered, opts) do
    fn artifact, version ->
      cond do
        artifact.type in delivered and opts[:standing] ->
          delivered_label(artifact.type, version)

        artifact.type in delivered ->
          gettext("%{type} v%{number}",
            type: StageComponents.type_words(artifact.type),
            number: ApiaryWeb.Format.number(version.number)
          )

        true ->
          ArtifactComponents.title(artifact, version)
      end
    end
  end

  # A delivered version's words, then where its delivery stands, as its title rows say it
  # (`StageComponents.standing_words/1`): "pull request v2 · not delivered yet".
  defp delivered_label(type, version) do
    words =
      gettext("%{type} v%{number}",
        type: StageComponents.type_words(type),
        number: ApiaryWeb.Format.number(version.number)
      )

    standing = Apiary.Artifacts.Delivery.standing(version, DateTime.utc_now())

    case StageComponents.standing_words(standing) do
      nil -> words
      standing -> words <> " · " <> standing
    end
  end

  # Every run the page read, of any take in, for which stages have a tab.
  defp every_run(explore) do
    latest = if explore.run[:workspace_id], do: explore.run

    List.wrap(latest) ++
      explore.earlier_runs ++ Enum.flat_map(explore.earlier_take_ins, & &1.runs)
  end

  # The dot of the page's latest run, of any stage, by the way of the run's page: its row
  # arrives with each message of the run's topic, heartbeats included, and quiet is
  # recomputed from that row on a timer. A tick runs no query. A run with a `pending` row
  # is followed for the message that it started, with no timer and no read. Any other run
  # is not followed, and neither is a run of another workspace, because the scope has no
  # topic for it.
  defp follow_run(socket) do
    old = socket.assigns.followed_run
    new = if connected?(socket), do: followable(socket)
    socket = assign(socket, :followed_run, new)

    if old && (is_nil(new) || old.id != new.id), do: Runs.unsubscribe(scope(socket), run_of(old))

    if new && (is_nil(old) || old.id != new.id),
      do: subscribed_to(socket, new),
      else: quiet_timer(socket)
  end

  defp followable(socket) do
    heard = View.live_heard(socket.assigns.item[:run])
    if heard && heard.workspace_id == scope(socket).workspace.id, do: heard
  end

  # Subscribed before the read, so a heartbeat after `load/1` read the row is not missed.
  defp subscribed_to(socket, heard) do
    scope = scope(socket)
    Runs.subscribe(scope, run_of(heard))

    if heard.state == "running",
      do: heard_from(socket, Runs.get_run!(scope, heard.id)),
      else: quiet_timer(socket)
  end

  defp run_of(heard), do: %Run{id: heard.id, workspace_id: heard.workspace_id}

  defp heard_from(socket, %Run{} = run) do
    socket
    |> assign(:followed_run, ExploreView.heard(run))
    |> show_liveness()
    |> quiet_timer()
  end

  # The item changes only when the dot does, so a heartbeat or a tick draws nothing else
  # than the dot and the colour of the links to the run.
  defp show_liveness(%{assigns: %{followed_run: %{} = heard, item: %{run: run} = item}} = socket) do
    liveness = View.liveness_of(heard)

    if liveness == run.liveness,
      do: socket,
      else: assign(socket, :item, %{item | run: %{run | heard: heard, liveness: liveness}})
  end

  defp show_liveness(socket), do: socket

  # One timer at most, and none unless the followed run is running.
  defp quiet_timer(socket) do
    if timer = socket.assigns.quiet_timer, do: Process.cancel_timer(timer)

    timer =
      if match?(%{state: "running"}, socket.assigns.followed_run),
        do: Process.send_after(self(), :quiet_tick, @quiet_tick_ms)

    assign(socket, :quiet_timer, timer)
  end

  # A work item no longer readable here: the page's tab loads again, and is then not
  # found.
  defp gone(socket) do
    socket
    |> assign(:row, nil)
    |> push_navigate(
      to: tab_path(scope(socket), socket.assigns.number, socket.assigns.tab, socket.assigns.flow)
    )
  end

  # The runs of the Explore tab drawn again with the proposals of `texts`, from the
  # Explore that `load/1` read last (`explore`): no store read and no read of Explore.
  # `ApiaryWeb.WorkItemLive.View.page/5` reads the people and the workspaces of the runs.
  defp folds(socket) do
    %{explore: read, texts: texts, row: row, names: names} = socket.assigns

    page =
      scope(socket)
      |> View.page(row, ExploreView.with_proposals(read, texts), [], names)
      |> named(socket.assigns.flow)

    socket
    |> assign(earlier_runs: page.earlier_runs, earlier_take_ins: page.earlier_take_ins)
    |> viewed()
  end

  # The questions, each with its About line (`:about_line`, nil for a question with no
  # `about`): `%{words:, path:, item:, quote:}`. `words` is "the ticket", in the word of
  # the work item's source, for the work item, else the output's words, its type with a
  # space for each "-" and its name where it is not `main`; `path` is the Ticket tab for the
  # work item, Explore's tab for the proposal, for a criterion its row in the table on the
  # tab of the stage that wrote the newest acceptance criteria, with that frame open
  # (`?open=acceptance-criteria`), where that tab shows them as a table (among its
  # outputs, and no `verification`), else the page of the output's newest version, nil for
  # an output the work item no longer has; `item` is the item, a criterion's id in upper
  # case; `quote` is the criterion's text in the newest acceptance criteria, nil for any
  # other item. The criteria are read once per version in `reads`. Returns the questions
  # and `reads`.
  defp with_abouts(questions, artifacts, source, scope, row, flow, reads) do
    outputs? = Enum.any?(questions, &match?(%{about: %{"type" => _type}}, &1))

    artifacts =
      if outputs? and is_nil(flow), do: shown_artifacts(row), else: artifacts

    {criteria, criteria_version, reads} =
      if outputs?, do: VerifyTab.newest_criteria(artifacts, reads), else: {nil, nil, reads}

    ctx = %{
      artifacts: artifacts,
      source: source,
      scope: scope,
      number: row.number,
      flow: flow,
      criteria: criteria,
      criteria_version: criteria_version
    }

    {Enum.map(questions, &Map.put(&1, :about_line, question_about_line(&1[:about], ctx))), reads}
  end

  defp question_about_line(%{"work_item" => true}, ctx) do
    %{
      words: gettext("the %{item}", item: SourceComponents.item(ctx.source.item_noun)),
      path: tab_path(ctx.scope, ctx.number, :ticket),
      item: nil,
      quote: nil
    }
  end

  defp question_about_line(%{"type" => type, "name" => name} = about, ctx)
       when is_binary(type) and is_binary(name) do
    words =
      if name == "main",
        do: StageComponents.type_words(type),
        else: "#{StageComponents.type_words(type)} #{name}"

    newest =
      with %{} = artifact <- Enum.find(ctx.artifacts, &(&1.type == type and &1.name == name)),
           %{withdrawn: false} = version <- Artifacts.newest_counted(artifact),
           do: version,
           else: (_none -> nil)

    item = about["item"]
    criterion? = type == "acceptance-criteria" and name == "main" and is_binary(item)

    %{
      words: words,
      path: about_path(type, newest, criterion? && item, ctx),
      item: if(criterion?, do: VerifyTab.shown_id(item), else: item),
      quote: criterion? && Verification.criterion_text(ctx.criteria, item)
    }
  end

  defp question_about_line(_about, _ctx), do: nil

  defp about_path(_type, nil, _item, _ctx), do: nil

  defp about_path("proposal", _version, _item, ctx),
    do: tab_path(ctx.scope, ctx.number, :explore, ctx.flow)

  defp about_path(type, %{stage_id: stage_id} = version, item, ctx)
       when is_binary(item) and is_binary(stage_id) do
    case criteria_frame(ctx.flow, stage_id, ctx.scope, ctx.number) do
      nil -> about_path(type, version, nil, ctx)
      path -> path <> "-parts-#{item}"
    end
  end

  defp about_path(_type, version, _item, ctx),
    do: ArtifactComponents.version_path(ctx.scope, ctx.number, version.public_id)

  # The address of the acceptance criteria's frame, open, on the tab of the stage `stage_id`
  # that wrote them, where that tab shows them as a table; nil elsewhere.
  defp criteria_frame(flow, stage_id, scope, number) do
    key = flow && StageTab.key(flow, stage_id)

    with %{types: types} when is_list(types) <- key && StageTab.tab(flow, key),
         # A tab with a verification shows its other outputs as rows, with no table.
         true <- "acceptance-criteria" in types and "verification" not in types do
      tab_path(scope, number, key, flow) <>
        "?open=acceptance-criteria#work-item-tab-output-acceptance-criteria"
    else
      _none -> nil
    end
  end

  # The address of the locked acceptance criteria (`criteria`, `note_criteria/3`) for the
  # card of a gate whose tab does not show their rows; nil elsewhere.
  defp criteria_path(flow, [_ | _], artifacts, reads, scope, row) do
    read = if StageComponents.started_no_run?(flow), do: flow.inputs, else: []

    rows? =
      Enum.any?(
        flow.outputs ++ read,
        &(&1.type in ["verification", "acceptance-criteria"] and
            (&1.version != nil or Map.get(&1, :names, []) != []))
      )

    with true <- later_gate?(flow) and not rows?,
         {_criteria, %{stage_id: id}, _reads} <- VerifyTab.newest_criteria(artifacts, reads),
         do: criteria_frame(flow, id || flow.explore_id, scope, row.number),
         else: (_none -> nil)
  end

  defp criteria_path(_flow, _criteria, _artifacts, _reads, _scope, _row), do: nil

  # A test work item's parts call its line "the line", where they call a ticket "the
  # ticket".
  defp words(%{test: true}, source) do
    %{
      source
      | item_noun: %{
          one: pgettext("the line a test work item was made from", "line"),
          other: pgettext("the line a test work item was made from", "lines")
        }
    }
  end

  # Those of one taken in from a change request call it what its integration does.
  defp words(%{source_change_request_id: id}, source) when is_binary(id),
    do: %{source | item_noun: %{one: SourceComponents.change_request(source.source_noun)}}

  defp words(_row, source), do: source

  # The Thread: what happened at Explore, people's comments and the comments from outside,
  # the one place the page reads them.
  defp thread_entries(scope, row, now), do: WorkItems.thread(scope, row, now)

  # What Run another round on a comment from outside does now, for a reader who may decide
  # at the stage (`Apiary.Stages.comment_offer/1`), read only where the Thread has a comment
  # that a member may still act on; nil otherwise.
  defp comment_offer(row, %{can_decide: true}, thread) do
    if Enum.any?(
         thread,
         &match?(
           %{
             kind: :outside_comment,
             comment: %{open: true, went: nil, reading: nil, read_in: nil, change: nil}
           },
           &1
         )
       ),
       do: Apiary.Stages.comment_offer(row)
  end

  defp comment_offer(_row, _flow, _thread), do: nil

  # The comments that a run read whose question waits for an answer
  # (`Apiary.Stages.asked_comments/1`): on them the act waits for the answer
  # (`offer_for/3`). Read only where the page offers the act.
  defp asked_comments(row, {:ok, _workflow}), do: Apiary.Stages.asked_comments(row)
  defp asked_comments(_row, _offer), do: []

  defp offer_for({:ok, _workflow} = offer, %{comment: %{id: id}}, asked),
    do: if(id in asked, do: {:error, :waits_for_person}, else: offer)

  defp offer_for(offer, _event, _asked), do: offer

  # The name of the stage or process whose next run reads an unread comment
  # (`Apiary.Stages.feedback_reader/1`), read only where the page offers its act, or where
  # the act waits as the stage runs, or as a run goes on beside it that takes no note.
  defp comment_reader(row, {:ok, _workflow}), do: Apiary.Stages.feedback_reader(row)

  defp comment_reader(%{stage_state: :running} = row, {:error, {:run_active, _number}}),
    do: Apiary.Stages.feedback_reader(row)

  defp comment_reader(row, {:error, :not_waiting}),
    do: if(Apiary.Stages.run_goes_on?(row), do: Apiary.Stages.feedback_reader(row))

  defp comment_reader(_row, _offer), do: nil

  # What Start a run does now on each comment of a change request linked to the work item
  # that a member may still click, by the comment's id, for a reader who may decide at the
  # stage (`Apiary.Stages.named_offer/2`, read once for each change request); none for a
  # change request that another work item's runs start for.
  defp named_offers(row, %{can_decide: true}, thread) do
    comments =
      for %{kind: :outside_comment, comment: %{change: %{other: false} = change} = comment} <-
            thread,
          comment.open and is_nil(comment.named),
          do: {comment.id, change.row}

    offers =
      comments
      |> Enum.uniq_by(fn {_id, change_request} -> change_request.id end)
      |> Map.new(fn {_id, change_request} ->
        {change_request.id, Apiary.Stages.named_offer(row, change_request)}
      end)

    Map.new(comments, fn {id, change_request} -> {id, offers[change_request.id]} end)
  end

  defp named_offers(_row, _flow, _thread), do: %{}

  # The Thread's entry of the comment from outside `id`, nil for none.
  defp outside_entry(socket, id),
    do:
      Enum.find(
        socket.assigns.thread,
        &match?(%{kind: :outside_comment, comment: %{id: ^id}}, &1)
      )

  # The processes that a reader who may decide at the stage may start from the header's
  # More (`Apiary.Stages.member_starts/1`), each `%{id:, name:, open:}`.
  defp side_starts(row, %{can_decide: true}), do: Stages.member_starts(row)
  defp side_starts(_row, _flow), do: []

  # The work item's other processes that run, a line each in the header, under the
  # workflow model (`Workflow.row_processes/2`).
  defp processes(scope, row) do
    if Workflow.on?(scope),
      do: Map.get(Workflow.row_processes(scope, [row.public_id]), row.public_id, []),
      else: []
  end

  # The name a person reads for each workflow that the boxes under the comments from
  # outside name, read once for the page (`Apiary.Stages.workflow_name/2`).
  defp comment_workflows(scope, offer, thread) do
    offered = with {:ok, workflow} <- offer, do: workflow, else: (_none -> nil)

    went =
      for %{kind: :outside_comment, comment: %{went: {_kind, _run, workflow}}} <- thread,
          do: workflow

    names = Stages.workflow_names(scope.workspace)

    for workflow <- Enum.uniq([offered | went]),
        is_binary(workflow),
        into: %{},
        do: {workflow, Stages.workflow_name(names, workflow)}
  end

  # The page of the run `number` of the workspace, where the reader may read its runs
  # (`ApiaryWeb.RunPaths`); nil otherwise.
  defp run_page(scope, number) do
    if Access.can?(scope, :"run.read", scope.workspace),
      do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{number}"
  end

  # What the reader may do here: undo, close, and act at the step it stands at. While the
  # stage runner holds an escalation, its card offers Run <stage> again in place of the
  # step card's Run Explore again and Close work item…; Close work item… stays in More.
  # The head's status: while no pool can take the queued run, that, at Explore and at a
  # later stage alike; while pools serve the workspace's runs and none of them can start
  # the run's machine type, that type. Else, under the workflow model: nil keeps the
  # words of the work item's status, for one that ended, and at Explore while a run, its questions or its
  # gate are what the stage is at; anywhere else, the stage and its state.
  defp head_status(_flow, _item, %{}, _no_fit), do: no_pool_status()

  defp head_status(_flow, _item, nil, name) when is_binary(name),
    do: %{
      words: gettext("Waiting: no pool can start machine type %{name}", name: name),
      mark: :err
    }

  defp head_status(nil, _item, nil, nil), do: nil
  defp head_status(%{ended: true}, _item, nil, nil), do: nil

  defp head_status(
         %{at_explore: true, state: state, held_state: nil},
         %{status: status},
         nil,
         nil
       )
       when state in [:running, :waiting_answers, :at_gate] and status in @explore_statuses,
       do: nil

  defp head_status(flow, item, nil, nil),
    do: flow |> StageComponents.head_status() |> head_run_link(flow, item[:run])

  # A work item at the start of its take in has no Explore (`Workflow.start/2`).
  defp start_status(_item, %{}), do: no_pool_status()
  defp start_status(item, nil), do: StageComponents.start_status(status(item))

  # While the stage runs, the header's status links the run it is about, where that run
  # has a path: only Explore's runs do, at Explore (`Workflow.page/2`). The Work items list
  # uses the same words with no link, because its whole row is a link. Where that run is
  # the page's run, the link has the colours of the dot beside it (`head_ref/2`).
  defp head_run_link(status, %{state: :running, runs: runs, stage: %{id: stage_id}}, page_run) do
    run = Enum.find(runs, &(&1.shows in [:running, :queued] and &1.stage_id == stage_id))
    %{status | words: head_ref(with_liveness(run, page_run), status.words)}
  end

  defp head_run_link(status, _flow, _page_run), do: status

  defp with_liveness(%{id: id} = run, %{id: id} = page_run) when is_binary(id),
    do: Map.merge(run, Map.take(page_run, [:state, :liveness]))

  defp with_liveness(run, _page_run), do: run

  defp can(scope, row, status, flow) do
    live? = status not in [:closed, :undone]
    # Explore's proposal waits, but a gate `none` moved the work item on: its decisions stay.
    passed? = status == :confirm and flow != nil and not flow.at_explore
    links? = live? and Access.can?(scope, :"work_item.link_change", row)
    # A paused work item takes no act but Run <stage> again and Close.
    open? = live? and not paused?(flow)

    action =
      case status do
        :questions -> :"work_item.answer"
        :confirm -> :"work_item.confirm"
        status when status in @no_result -> :"work_item.explore_again"
        :used_up -> :"work_item.close"
        _other -> nil
      end

    %{
      undo: live? and Access.can?(scope, :"work_item.undo", row),
      close: live? and Access.can?(scope, :"work_item.close", row),
      link_change: links? and not row.test,
      group: links?,
      send:
        open? and (status in [:questions, :confirm] or later_gate?(flow)) and
          Access.can?(scope, :"work_item.review_comment", row),
      change:
        open? and not passed? and (status in [:questions, :confirm] or later_gate?(flow)) and
          Access.can?(scope, :"work_item.answer", row),
      act:
        open? and not is_nil(action) and not escalated?(flow, status) and
          Access.can?(scope, action, row),
      # A question of another process, whatever the stage waits for.
      beside:
        open? and flow != nil and state_of(flow) != :running and
          Access.can?(scope, :"work_item.answer", row) and Stages.asks_beside?(row)
    }
  end

  # With the workflow model on, puts the workspace's current process version on the work
  # item, so the `Apiary.Access` checks of the page read no version
  # (`Apiary.Stages.Approvers`). With it off, those checks read none.
  defp with_version(row, scope) do
    if Apiary.Features.on?(:workflow_model),
      do: %{row | process_version: Processes.current(scope.workspace)},
      else: row
  end

  # Who confirms next where the stage lists approvers: `:you` where the reader may confirm,
  # else the approvers by name, in the gate's order; nil keeps the owner rule. A listed
  # reader who may not confirm stays in the list; the components leave their name out.
  defp confirmers(scope, row, flow) do
    case gate_approvers(scope, row, flow) do
      [_ | _] = ids ->
        if Access.can?(scope, :"work_item.confirm", row) do
          :you
        else
          people = View.people(scope, ids)
          Enum.map(ids, &View.person(people, &1))
        end

      _members_or_none ->
        nil
    end
  end

  defp gate_approvers(_scope, _row, %{gate_approvers: ids}), do: ids

  defp gate_approvers(scope, row, nil) do
    with true <- Apiary.Features.on?(:workflow_model),
         %{gate: %{approvers: ids}} <- Apiary.Stages.status(row, scope) do
      ids
    else
      _off_or_not_placed -> nil
    end
  end

  # Who confirms next on the Thread's proposals, which wait at Explore's gate:
  # `confirmers/3`'s answer while the work item is at Explore's stage; nil at any later
  # stage, whose approvers do not confirm a proposal, so the owner rule stays.
  # A work item with no stage has only Explore's Confirm.
  defp at_explore?(_row, %{at_explore: at_explore}), do: at_explore
  defp at_explore?(%{stage_id: nil}, nil), do: true
  defp at_explore?(row, nil), do: row.stage_id == Apiary.Stages.explore_stage_id(row)

  # The Thread's proposal lines: only the proposal that waits at Confirm, the newest with
  # an owner, shows who confirms next. Every other line has no owner, so it shows only how
  # long the run took.
  defp thread_lines(thread, false, _confirmers), do: Enum.map(thread, &without_next/1)

  defp thread_lines(thread, true, confirmers) do
    waiting =
      thread
      |> Enum.filter(&match?(%{kind: :proposed, owner: %{}}, &1))
      |> Enum.max_by(& &1.at, DateTime, fn -> nil end)

    Enum.map(thread, fn
      ^waiting -> with_confirmers(waiting, confirmers)
      event -> without_next(event)
    end)
  end

  defp without_next(%{kind: :proposed} = event), do: %{event | owner: nil}
  defp without_next(event), do: event

  # The Thread's events with the name of their stage (`:stage`): that of the event's run,
  # else that of the stage that a take in enters. An approval of the proposal has the name
  # of the next stage of the process that the work item's track does not skip
  # (`:next_stage`), nil for none.
  # None where the reader is not shown the workflow model, and the run's alone with no flow.
  defp staged(thread, _flow, false), do: thread

  defp staged(thread, nil, true) do
    Enum.map(thread, fn
      %{run: %{stage_name: name}} = event -> Map.put(event, :stage, name)
      event -> event
    end)
  end

  defp staged(thread, flow, true) do
    explore = explore_name(flow)

    next = StageTab.next_stage_run(flow)

    Enum.map(thread, fn
      %{kind: kind} = event when kind in [:comment, :outside_comment] ->
        event

      %{kind: :confirmed} = event ->
        Map.merge(event, %{stage: explore, next_stage: next && next.name})

      %{run: %{stage_name: name}} = event ->
        Map.put(event, :stage, name || explore)

      event ->
        Map.put(event, :stage, explore)
    end)
  end

  # Puts `confirmers/3`'s answer on the work item, whose header and step card show it at
  # Explore's gate, and on the Thread proposal that waits at Confirm; the components show
  # its words in place of the owner's.
  defp with_confirmers(map, nil), do: map

  defp with_confirmers(%{kind: :proposed, owner: %{}} = event, confirmers),
    do: Map.put(event, :confirmers, confirmers)

  defp with_confirmers(%{kind: _other} = event, _confirmers), do: event
  defp with_confirmers(work_item, confirmers), do: Map.put(work_item, :confirmers, confirmers)

  # The work item's artifacts that its page lists: every one but a name whose newest
  # version is a withdrawal (`Apiary.Artifacts.withdrawn?/1`), with the sessions of each
  # version's run, for the outputs list's round (`Apiary.Artifacts.with_sessions/1`).
  defp shown_artifacts(row),
    do:
      row |> Artifacts.list() |> Enum.reject(&Artifacts.withdrawn?/1) |> Artifacts.with_sessions()

  # The versions an approval of the current stage would record
  # (`Apiary.Stages.gate_frames/3`, the set `Apiary.Stages.approve/4` records); [] while its
  # card asks for none (`Workflow.asks_approval?/1`).
  defp gate_recorded(row, flow) do
    if Workflow.asks_approval?(flow),
      do: Stages.gate_frames(row, row.process_version, flow.stage.id),
      else: []
  end

  # What runs changed since the last approval by a member at any gate of the take in
  # (`Apiary.Stages.runs_since_approval/1`), as the lines of What Qory changed
  # (`GateChanges.note_lines/4`), of `told`, the questions of `told/4`, each linked to its
  # decision's row (`decision_path/4`), a criterion's with its change in `compared`
  # (`compared/6`). [] while the card asks for no approval (`Workflow.asks_approval?/1`).
  defp gate_note(row, flow, told, compared, scope) do
    case told do
      [] ->
        []

      changed ->
        runs = Stages.runs_since_approval(row)
        path = &decision_path(&1, flow, scope, row.number)
        changes = Map.new(compared, fn {name, %{changes: changes}} -> {name, changes} end)
        GateChanges.note_lines(changed, runs, changes, path)
    end
  end

  # The questions whose decision records a change, while the card asks for an approval.
  defp noted(flow, questions) do
    asks? = Workflow.asks_approval?(flow)
    for %{decision: %{changed: kind}} = q when kind != nil <- questions, asks?, do: q
  end

  @doc false
  # told/4 is the questions of `noted/2` that What Qory changed has a line for: without a
  # decision about a criterion that is removed now, where it came before the removal, the
  # oldest of the newest versions that all have the criterion removed. The decision of the
  # run that removed it stays, and so does one whose time or criterion cannot be read.
  # Returns the questions and `reads`.
  @spec told(map | nil, [map], [map], map) :: {[map], map}
  def told(flow, questions, artifacts, reads) do
    Enum.flat_map_reduce(noted(flow, questions), reads, fn question, reads ->
      {removal, reads} = removal(question[:about], artifacts, reads)
      {if(before?(question.decision, removal), do: [], else: [question]), reads}
    end)
  end

  defp before?(%{at: %DateTime{} = at, run: run}, %{inserted_at: removed_at} = removal),
    do: not match?(%{run: %{run: %{number: ^run}}}, removal) and DateTime.before?(at, removed_at)

  defp before?(_decision, _removal), do: false

  # The version that removed the criterion `about` names; nil where the newest has it live.
  defp removal(
         %{"type" => "acceptance-criteria" = type, "name" => name, "item" => item},
         artifacts,
         reads
       )
       when is_binary(item) do
    versions =
      case Enum.find(artifacts, &(&1.type == type and &1.name == name)) do
        nil ->
          []

        %{versions: versions} ->
          Enum.reject(versions, &(&1.withdrawn or Artifacts.cancelled?(&1)))
      end

    Enum.reduce_while(versions, {nil, reads}, fn %{public_id: id} = version, {removal, reads} ->
      reads = VerifyTab.stored_json(reads, id, version)
      %{criteria: criteria} = Verification.criteria(reads[{:json, id}]) || %{criteria: []}

      if Enum.any?(criteria, &(&1.id == item and &1.removed != nil)),
        do: {:cont, {version, reads}},
        else: {:halt, {removal, reads}}
    end)
  end

  defp removal(_about, _artifacts, reads), do: {nil, reads}

  @doc false
  # The changes of each acceptance criteria artifact that an approval would cover, by its
  # name: `%{version_id:, earlier:, changes:}`, the version that the approval records, else
  # the newest, the version it is compared with, and `GateChanges.marked/1` of the versions
  # from the one a person approved last (`Apiary.Stages.approved_and_newest/2`) to it. The mark of each follows from the note
  # that the version links, and not from what the note ticked. The artifacts are those that the approval records
  # (`recorded`) with a version that a person asked for (`flow.changes`), and those that the
  # `about` of a decision of `noted/2` is of. An artifact with no change to show has no entry. Each
  # document is read once (`VerifyTab.stored_json/3`). Returns the changes and `reads`.
  @spec compared(map, map | nil, [map], [map], [map], map) ::
          {%{String.t() => %{version_id: String.t(), earlier: map, changes: [map]}}, map}
  def compared(row, flow, questions, recorded, artifacts, reads) do
    changed =
      for {_id, change} <- Map.get(flow || %{}, :changes, %{}), do: {change.type, change.name}

    asked =
      for %{type: "acceptance-criteria" = type, name: name} <- recorded,
          {type, name} in changed,
          do: name

    covered =
      for %{type: "acceptance-criteria"} = one <- recorded, into: %{}, do: {one.name, one.version}

    named =
      for %{about: %{"type" => "acceptance-criteria", "name" => name}} <- noted(flow, questions),
          is_binary(name),
          do: name

    Enum.reduce(Enum.uniq(asked ++ named), {%{}, reads}, fn name, {compared, reads} ->
      artifact = Enum.find(artifacts, &(&1.type == "acceptance-criteria" and &1.name == name))

      with %{} <- artifact,
           {%{} = approved, %{withdrawn: false} = newest} <-
             Stages.approved_and_newest(row, artifact) do
        newest = Map.get(covered, name, newest)
        versions = between(artifact, approved, newest)
        reads = Enum.reduce(versions, reads, &VerifyTab.stored_json(&2, &1.public_id, &1))

        versions
        |> Enum.map(fn %{public_id: id} ->
          {Verification.criteria(reads[{:json, id}]), criteria_mark(flow.changes[id])}
        end)
        |> GateChanges.marked()
        |> case do
          [] ->
            {compared, reads}

          changes ->
            id = newest.public_id
            changes = Enum.map(changes, &Map.put(&1, :version_id, id))
            shown = %{version_id: id, earlier: approved, changes: changes}
            {Map.put(compared, name, shown), reads}
        end
      else
        _none -> {compared, reads}
      end
    end)
  end

  # The versions of `artifact` from `approved` to `newest`, oldest first, without one that a
  # cancelled run wrote.
  defp between(artifact, approved, newest) do
    artifact.versions
    |> Enum.filter(
      &(&1.number >= approved.number and &1.number <= newest.number and not &1.withdrawn and
          not Artifacts.cancelled?(&1))
    )
    |> Enum.sort_by(& &1.number)
  end

  # The mark of what a version of the acceptance criteria changed: who asked for it, or Qory
  # where no person did.
  defp criteria_mark(nil), do: GateChanges.by_qory()
  defp criteria_mark(change), do: GateChanges.mark(change.of, change.whose)

  # The address of the row of `question`'s decision in the Decisions frame on the tab of
  # the stage whose run made it; a stage the process no longer has, or none, is Explore's,
  # as the tabs group the questions (`StageTab`). nil where that stage has no tab.
  defp decision_path(question, flow, scope, number) do
    known = MapSet.new(flow.stages, & &1.id)

    stage =
      if MapSet.member?(known, question[:stage_id]), do: question.stage_id, else: flow.explore_id

    key = StageTab.key(flow, stage)
    frame = if key == :explore, do: "work-item-explore", else: "work-item-tab"

    if StageTab.tab(flow, key),
      do: tab_path(scope, number, key, flow) <> "##{frame}-decisions-decision-#{question.number}"
  end

  # The versions the tab of the stage `stage_id` frames (`Apiary.Stages.gate_frames/3`):
  # where the current stage's card asks for an approval, the set `load/1` read for it
  # (`gate_recorded/2`), so a load reads it once.
  defp recorded(%{flow: flow} = assigns, stage_id) do
    if Workflow.asks_approval?(flow) and flow.stage.id == stage_id,
      do: assigns.gate_recorded,
      else: Stages.gate_frames(assigns.row, assigns.row.process_version, stage_id)
  end

  # While the work item's latest run waits in the queue, before a pool claims it (no state
  # yet), whatever Explore's status (a run after a move back to Explore, or a later
  # stage's run, follows a confirmation), and no pool that serves the workspace's runs is
  # ready by the Machines set-up step's rule (`c:Apiary.Edition.machines_ready/1`): the
  # step's lines of those pools (`Apiary.WorkspaceSetup.pools/1`), each with the reason it
  # is not ready, the workspace's name, and its Machines page for a reader who may open it
  # (`node.read`). Else nil. The take in's first run before it is queued (`workspace_id`
  # nil) is not in the queue, and the run of a work item that a member has waits for no pool.
  defp no_pool(scope, row, %{run: %{place: :queued, state: nil, workspace_id: id}})
       when is_binary(id) do
    workspace = scope.workspace

    if not WorkItem.with_member?(row) and is_nil(Edition.machines_ready(workspace)) do
      %{
        pools: WorkspaceSetup.pools(workspace),
        workspace: workspace.name,
        path:
          if(Access.can?(scope, :"node.read", workspace),
            do: ~p"/#{scope.organisation}/#{workspace}/machines"
          )
      }
    end
  end

  defp no_pool(_scope, _row, _item), do: nil

  # While the work item's latest run waits in the queue, and no pool that serves the
  # workspace's runs can start its machine type, the type's name, or the key where no type
  # has it (`Apiary.MachineTypes.unserved/2`).
  defp no_fit(scope, %{id: id}, %{run: %{place: :queued, state: nil, workspace_id: ws}})
       when is_binary(ws) do
    with key when is_binary(key) <- Apiary.MachineTypes.unserved(scope.workspace, id) do
      case Apiary.MachineTypes.get(key) do
        %{name: name} -> name
        nil -> key
      end
    end
  end

  defp no_fit(_scope, _row, _item), do: nil

  # While no pool can take the queued run, the page listens to the access keys of each
  # pool that serves the workspace's runs and of the gateway its choice leads to
  # (`Apiary.Gateways.chosen/1`), once per node (`Apiary.AccessKeys.subscribe/2`), as the
  # Machines set-up step listens to its pools, and reads everything again when a machine
  # enrols a key on one. A topic the scope may not read is not listened to: the instance's
  # pool's and gateway's for anyone but an instance admin, and a node of another
  # organisation. No other change of a pool or a gateway sends a message. Before the
  # browser connects, the page reads no gateway and listens to nothing.
  defp listen_to_pools(%{assigns: %{no_pool: %{pools: lines}}} = socket) do
    if connected?(socket), do: listen_to(socket, lines), else: socket
  end

  defp listen_to_pools(socket), do: socket

  defp listen_to(socket, lines) do
    scope = scope(socket)
    nodes = for %{pool: %{} = pool} <- lines, node <- [pool, Gateways.chosen(pool)], do: node

    listened =
      for %{id: id} = node <- nodes,
          id not in socket.assigns.pool_listened,
          listenable?(scope, node),
          reduce: socket.assigns.pool_listened do
        acc ->
          case AccessKeys.subscribe(scope, node) do
            :ok -> MapSet.put(acc, id)
            {:error, _refused} -> acc
          end
      end

    assign(socket, :pool_listened, listened)
  end

  # The nodes whose topic `Apiary.AccessKeys.subscribe/2` has a clause for: of the
  # scope's workspace, a gateway of its organisation, or a node of the instance.
  defp listenable?(%{workspace: %{id: id}}, %{workspace_id: id}), do: true

  defp listenable?(%{organisation: %{id: id}}, %{workspace_id: nil, organisation_id: id}),
    do: true

  defp listenable?(_scope, %{workspace_id: nil, organisation_id: nil}), do: true
  defp listenable?(_scope, _node), do: false

  # Details' Runs under the workflow model, while the newest run waits for a machine and
  # none has started: that the stage waits for a machine, in place of None yet; nil for a
  # run without its attempt.
  defp queued_run(%{runs: [%{shows: :queued} | _]} = flow, %{run: %{attempt: attempt}})
       when is_integer(attempt),
       do: gettext("%{stage} waits for a machine.", stage: stage_now(flow))

  defp queued_run(_flow, _item), do: nil

  # At Explore, while its run runs, its questions wait or its gate waits, the step card is
  # the stage's one card, with the stage's state: the stage card is not shown. Explore's
  # status must match too: after a run that ended without a result, while the stage
  # still runs, both cards show, so the step card shows what happened.
  defp one_card?(%{explore: true, state: state, held_state: nil}, item),
    do: {state, status(item)} in @one_card

  defp one_card?(_flow, _item), do: false

  # Today's step card, beside the stage card at Explore. While the stage is escalated after
  # a run with no result, the block "Your decision on <stage>" says what happened and offers
  # Run Explore again: there the step card is not shown. Nor is it at a proposal whose stage
  # escalated. Confirm shows again once the stage reaches its gate.
  defp step_card?(nil, _item), do: true
  defp step_card?(%{explore: false}, _item), do: false
  defp step_card?(flow, item), do: not escalated?(flow, status(item))

  # Whether the stage is escalated after a fault in Qory
  # (`Apiary.Stages.StopCause.paused_stage?/2`): the block "Your decision on <stage>" shows a
  # pause line and Run <stage> again alone.
  defp paused?(%{state: :escalated, escalation: %{paused: true}}), do: true
  defp paused?(_flow), do: false

  # Whether the page shows Move back's form (`StageComponents.move_block/1`) to a reader who
  # may decide: while the live work item waits for inputs with an earlier stage to go to, and
  # at the gate once the header's More opened it (`asking`).
  defp move_form?(
         %{state: :waiting_inputs, ended: false, can_decide: true, earlier: [_ | _]},
         _asking
       ),
       do: true

  defp move_form?(flow, asking), do: asking == :move_back and Workflow.gate_move?(flow)

  # Whether the page shows the block "Your decision on <stage>": while the live work
  # item's stage is escalated, with an escalation row or none, and while it waits for
  # answers with an escalation that has points.
  defp needs?(%{removed: true}), do: false
  defp needs?(%{ended: false, state: :escalated}), do: true
  defp needs?(%{ended: false, escalation: %{points: [_ | _]}}), do: true

  defp needs?(_flow), do: false

  # Whether the tab shows the form of a block "Your decision on <stage>", which then has the
  # notice (`StageComponents.needs_block/1`, `StageComponents.move_block/1`).
  defp form_shown?(flow, asking, tab) do
    move_form?(flow, asking) or
      (needs?(flow) and flow.state == :escalated and flow.can_decide and
         (not flow.explore or tab == :explore))
  end

  # The points of an escalation kept while the stage waits for answers, for the line
  # "Waits for you" on the step card; 0 otherwise.
  defp waiting_points(%{state: :waiting_answers, escalation: %{points: points}}),
    do: length(points)

  defp waiting_points(_flow), do: 0

  # Where the block "Your decision on <stage>" is: on this page, or, at Explore, on the
  # Explore tab when the page shows another tab.
  defp needs_path(%{explore: true}, tab, scope, number) when tab != :explore,
    do: tab_path(scope, number, :explore) <> "#work-item-needs"

  defp needs_path(_flow, _tab, _scope, _number), do: "#work-item-needs"

  defp status(%{status: status}), do: status
  defp status(_item), do: nil

  # The notes above the tabs. At Explore, only the notes that Explore's screen shows
  # nowhere else: a gate decision, a resolved escalation or a failed check. The answers
  # are in the Questions frame, the review comments and replies are cards, and the Runs
  # list and the artifacts are in the history fold.
  defp stage_notes(%{explore: true, notes: notes}),
    do:
      Enum.filter(
        notes,
        &(!&1.comment and &1.kind in [:request_changes, :move, :escalation, :check])
      )

  # A stage after Explore with a tab has the same notes: its answers are in its Questions
  # frame, and its review comments and replies are cards. Explore moved back, ended or at
  # none of its statuses has every note, as before the stage tabs.
  defp stage_notes(%{notes: notes} = flow) do
    if not flow.at_explore and StageTab.current(flow),
      do:
        Enum.filter(
          notes,
          &(!&1.comment and &1.kind in [:request_changes, :move, :escalation, :check])
        ),
      else: notes
  end

  # Whether the artifacts are above the tabs: at Explore's stage, while the status is none
  # of Explore's, moved back or ended, so Explore's fold lists no artifact. The Runs list is
  # there too while a run of the take in is in no tab's runs fold (`runs_above?/4`).
  defp lists_above?(flow), do: flow.at_explore and not flow.explore

  # Whether the Runs list is above the tabs: at Explore's stage, only while a run of the
  # take in is in no tab's runs fold (`StageTab.folded?/4`), such as a later stage's only
  # run, still queued or running, at a stage with no version of an output, whose tab has no
  # record block. Moved back or ended, it is there with the artifacts (`lists_above?/1`).
  # Moved back to Explore, which withdraws the confirmation, the status is one of Explore's
  # again and the artifacts stay in Explore's fold; the list is there while a run of the
  # take in is not Explore's, and also lists Explore's runs, which Explore's fold lists too.
  defp runs_above?(flow, item, earlier_runs, artifacts),
    do:
      flow.at_explore and (not flow.explore or later_run?(flow)) and
        not StageTab.folded?(flow, item[:run], earlier_runs, artifacts)

  # Whether a run of the take in is of a stage after Explore's.
  defp later_run?(flow),
    do: Enum.any?(flow.runs, &((Map.get(&1, :stage_id) || flow.explore_id) != flow.explore_id))

  # The record block of a stage after Explore (`foot_record/1`), which the Ticket tab and
  # the Thread have at their foot: the runs Details counts (`ApiaryWeb.WorkItemLive.View`),
  # and the current stage's output versions on its summary. Nil at Explore's stage, and
  # for a work item with no stage card. `load/1` reads these on every tab, so the block
  # adds no read.
  defp foot(%{at_explore: false} = flow, %{run: run}, earlier_runs) do
    latest = if run[:workspace_id], do: run

    %{
      runs: earlier_runs ++ List.wrap(latest),
      latest: latest,
      pieces: StageComponents.output_versions(flow)
    }
  end

  defp foot(_flow, _item, _earlier_runs), do: nil

  defp escalated?(%{held_state: state}, _status) when state != nil, do: true

  defp escalated?(%{state: :escalated, escalation: %{}}, status)
       when status in [:no_result, :lost, :time_limit, :cancelled, :used_up, :confirm],
       do: true

  defp escalated?(_flow, _status), do: false

  defp scope(socket), do: socket.assigns.current_scope

  # Whether the page shows Reply and its form page: while no run runs, to a reader
  # `Apiary.Access` allows `work_item.review_comment`, which only the stage's approvers
  # have where it lists them. The move (`Apiary.WorkItems.Moves.reply/5`) checks the
  # same action, so a page read before the reader lost it shows
  # `{:error, :not_approver}` on the send.
  defp can_review?(scope, row, status, flow) do
    (status in @no_run or later_gate?(flow)) and
      status not in [:closed, :undone] and
      Access.can?(scope, :"work_item.review_comment", row)
  end

  # Whether the work item waits at the gate of a stage after Explore's, where no run runs.
  defp later_gate?(%{state: :at_gate, at_explore: false}), do: true
  defp later_gate?(_flow), do: false

  # Whether the tab `tab` takes a reader's moves on its stage: the current stage's tab, or
  # Explore's while its proposal waits at Confirm, which a gate `none` can leave behind. Any
  # other tab is a record. Moves come only from a stage tab, or from Explore's with no stage
  # card; Approve at Confirm also comes from the step card, on any tab.
  defp acts?(:explore, nil, _item), do: true

  defp acts?(tab, %{} = flow, item) when tab == :explore or is_binary(tab),
    do: StageTab.current(flow) == tab or (tab == :explore and status(item) == :confirm)

  defp acts?(_tab, _flow, _item), do: false

  # The tab whose review comments the rail lists: the page's stage tab; on the Ticket tab and
  # the Thread, the current stage's, else Explore's for a work item with no stage card.
  defp list_tab(tab, _flow) when tab == :explore or is_binary(tab), do: tab
  defp list_tab(_tab, nil), do: :explore
  defp list_tab(_tab, flow), do: StageTab.current(flow) || :explore

  # The latest run where it reads the review comments the page lists: a running run of their
  # stage.
  defp reading(item, tab, flow) do
    if running?(item) and run_of_tab?(item.run, list_tab(tab, flow), flow), do: item.run
  end

  # The latest run with the name of the process it runs alone (`process`), nil for a run of
  # its stage, and the name of what reads the stage's comments in it (`reader`), false for
  # nothing: at a gate, what the hold names (`Apiary.Stages.gate_hold/1`).
  defp with_reader(%{process: workflow} = run, %{} = flow) when is_binary(workflow) do
    process = Stages.workflow_name(flow.workflow_names, workflow)
    reader = if flow.hold, do: flow.hold.workflow || false, else: process
    Map.merge(run, %{process: process, reader: reader})
  end

  defp with_reader(run, flow) when is_map(run) and is_map(flow),
    do: Map.put(run, :reader, stage_name(flow, run[:stage_id] || flow.explore_id))

  defp with_reader(run, _flow), do: run

  defp run_of_tab?(run, _tab, nil), do: !run[:other_stage]

  defp run_of_tab?(run, tab, flow),
    do: StageTab.key(flow, run[:stage_id] || flow.explore_id) == tab

  # Whether the work item has a question the Questions tab shows: a run's decision that no
  # member answered is not one, it is in the Decisions frame of its stage's tab, unless a
  # question is open.
  defp asked?(questions), do: Enum.any?(questions, &(not decision?(&1)))

  defp open?(questions), do: Enum.any?(questions, &(not decision?(&1) and &1.state == :open))

  # Whether the reader may answer the open questions now: the work item, or another process
  # of it, waits for answers.
  attr :id, :string, required: true
  attr :number, :integer, required: true
  attr :questions_path, :string, required: true
  attr :questions, :list, required: true
  attr :flow, :map, default: nil
  attr :tab, :any, required: true
  attr :can, :map, required: true
  attr :item, :map, required: true
  attr :form, :boolean, required: true, doc: "whether the page has the column, which sends"
  attr :answers, :map, required: true
  attr :errors, :map, required: true
  attr :submits, :integer, required: true
  attr :now, :any, required: true

  # The frame Open questions of the tab `tab`, Explore's or a stage's
  # (`ApiaryWeb.WorkItemComponents.open_questions/1`), from the page's assigns.
  defp tab_questions(assigns) do
    ~H"""
    <.open_questions
      id={@id}
      number={@number}
      questions_path={@questions_path}
      questions={@questions}
      stages={question_stages(@flow)}
      fallback={question_fallback(@flow)}
      stage_id={stage_id_now(@flow)}
      only={tab_only(@tab, @flow)}
      form={@form and answering?(@can, @item) and is_nil(tab_only(@tab, @flow))}
      answers={@answers}
      errors={@errors}
      submits={@submits}
      change={@can.change}
      now={@now}
    />
    """
  end

  defp answering?(can, item), do: (can.act and item.status == :questions) or can.beside

  # Whether the column's button is the filled button. While the
  # stage is escalated, the block "Your decision on <stage>" may have it
  # (`StageComponents.block_filled?/1`), and the column's is then plain, but for a tab
  # without the block: at Explore, whose block is on the Explore tab only, any other tab.
  defp frame_filled?(%{state: :escalated, ended: false} = flow, tab),
    do: (flow.explore and tab != :explore) or not StageComponents.block_filled?(flow)

  defp frame_filled?(_flow, _tab), do: true

  # Whether a stage action beside or above the tabs is a filled button, so that the Thread
  # tab's Comment is a plain one: the column's Send, Add or Save, the gate card's Approve,
  # the step card's Run Explore again or Confirm, or the next step of the block "Your
  # decision on <stage>" above the tabs. The Thread tab
  # shows neither the frame Open questions nor Explore's block, which is on Explore's tab
  # (`tab_filled?/1`).
  defp stage_filled?(assigns) do
    %{flow: flow, item: item, can: can, column: column} = assigns

    stage_card? = flow != nil and not flow.ended and not one_card?(flow, item)

    (stage_card? and StageComponents.card_filled?(flow, column)) or
      (column != nil and column.filled != nil) or
      (step_card?(flow, item) and step_filled?(item, can.act)) or
      (flow != nil and not flow.explore and needs?(flow) and
         StageComponents.block_filled?(flow))
  end

  # Whether a red confirmation is open on the page: Close work item's, Delete comment's on
  # the Thread tab, Cancel run's on the line of a run, which Explore's tab and a stage's
  # tab show, or Remove link's in Details; or the form of Link a change request there. Its
  # red button, or the form's Link, is then the page's one filled button: every other
  # button that would be filled is plain, and the fills come back when it closes.
  defp confirming?(%{asking: asking, can: can, tab: tab, deleting_comment: deleting} = assigns),
    do:
      (asking == :close and can.close) or assigns.change_link != nil or
        (tab == :thread and not is_nil(deleting)) or
        ((tab == :explore or is_binary(tab)) and
           match?(%{confirm: id} when is_binary(id), assigns[:cancel]))

  # Whether a stage action on Explore's tab or a stage's tab is a filled button, so that
  # the gate under the proposal or the outputs has plain buttons: a stage action of
  # `stage_filled?/1`, or the next step of Explore's block on Explore's tab.
  defp tab_filled?(%{flow: flow, tab: tab} = assigns) do
    stage_filled?(assigns) or
      (flow != nil and flow.explore and tab == :explore and needs?(flow) and
         StageComponents.block_filled?(flow))
  end

  # The stages of the Questions tab's answered questions, in the process order: the stages
  # of the process, or Explore alone with no stage card, whose questions have no stage.
  defp question_stages(nil), do: [%{id: nil, name: gettext("Explore")}]
  defp question_stages(flow), do: Enum.map(flow.stages, &%{id: &1.id, name: &1.name})

  # The stage whose group holds a question of a stage that the process no longer has,
  # as a run with no stage belongs to Explore's.
  defp question_fallback(nil), do: nil
  defp question_fallback(flow), do: flow.explore_id

  # The numbers of the questions that the Questions tab draws, as
  # `ApiaryWeb.WorkItemComponents.tab_numbers/4` reads them.
  defp tab_numbers(questions, flow),
    do: tab_numbers(questions, question_stages(flow), question_fallback(flow), stage_id_now(flow))

  # The open question about each criterion of the acceptance criteria `main`, by the public
  # id of a version of `verifications` and the criterion's id (`about.item`): the first one
  # that a run of that version's target asked, with the path to it (`question_path/4`). A
  # matrix row of the verification links to it.
  defp matrix_answers(questions, verifications, scope, number, flow) do
    for %{state: :open, number: n, about: %{"type" => "acceptance-criteria", "name" => "main"}} =
          question <- Enum.reverse(questions),
        is_integer(n),
        %{version: %{run: %{target_id: target_id}} = version} <- verifications,
        target_id == question.run_target_id,
        into: %{},
        do:
          {{version.public_id, question.about["item"]},
           {n, question_path(scope, number, flow, n)}}
  end

  # The place of question `n` in the Open questions frame of the current stage's tab, or of
  # Explore's with no stage card; on the Questions tab where the current stage has no tab.
  defp question_path(scope, number, nil, n),
    do: tab_path(scope, number, :explore) <> "#work-item-explore-questions-question-#{n}"

  defp question_path(scope, number, flow, n) do
    case StageTab.current(flow) do
      nil ->
        tab_path(scope, number, :questions) <> "#work-item-questions-question-#{n}"

      :explore ->
        tab_path(scope, number, :explore, flow) <> "#work-item-explore-questions-question-#{n}"

      tab ->
        tab_path(scope, number, tab, flow) <> "#work-item-tab-questions-question-#{n}"
    end
  end

  # Where Answer the questions leads: the Open questions frame of the current stage's tab;
  # the Questions tab where the current stage has no tab.
  defp answers_path(scope, number, flow) do
    case StageTab.current(flow) do
      nil ->
        tab_path(scope, number, :questions)

      :explore ->
        tab_path(scope, number, :explore, flow) <> "#work-item-explore-questions-open"

      tab ->
        tab_path(scope, number, tab, flow) <> "#work-item-tab-questions-open"
    end
  end

  # The open questions the Open questions frame of a stage's tab, or of Explore's, shows
  # (`ApiaryWeb.WorkItemComponents.open_questions/1`): every one on the current stage's
  # tab (`tab_only/2` nil); on another stage's tab, the questions asked in that stage.
  defp tab_only(_tab, nil), do: nil

  defp tab_only(tab, flow) do
    cond do
      StageTab.current(flow) == tab -> nil
      tab == :explore -> flow.explore_id
      is_binary(tab) -> tab
      true -> nil
    end
  end

  # The stage tabs `work_item_tabs/1` draws; nil with no stage card, for Explore's alone.
  defp stage_tabs(_scope, _number, nil), do: nil

  defp stage_tabs(scope, number, flow) do
    for %{key: key, name: name} <- flow.tabs do
      %{key: key, name: name, path: tab_path(scope, number, key, flow)}
    end
  end

  # Whether the latest run is queued or runs, by the run's place: after a confirmation the
  # status stays `:shape` while a later stage's run runs.
  defp running?(%{run: %{place: place}}) when place in [:queued, :running], do: true
  defp running?(%{status: status}), do: status in [:queued, :running]
  defp running?(_item), do: false

  defp reply_path(scope, number, tab, flow, id),
    do: tab_path(scope, number, tab, flow) <> "?" <> URI.encode_query(reply: id)

  # A tab's address: under the workflow model, a stage's by its id, Explore's included; with
  # no stage card, `/explore`.
  defp tab_path(scope, number, :explore, %{explore_id: id} = flow) when is_binary(id) do
    if StageTab.tab(flow, :explore),
      do: stage_path(scope, number, id),
      else: tab_path(scope, number, :explore)
  end

  defp tab_path(scope, number, tab, _flow) when is_binary(tab),
    do: stage_path(scope, number, tab)

  defp tab_path(scope, number, tab, _flow), do: tab_path(scope, number, tab)

  defp tab_path(scope, number, :open),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  defp tab_path(scope, number, :ticket),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/ticket"

  defp tab_path(scope, number, :explore),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/explore"

  defp tab_path(scope, number, :questions),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/questions"

  defp tab_path(scope, number, :thread),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/thread"

  defp tab_path(scope, number, :executions),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/executions"

  defp stage_path(scope, number, id),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}/stages/#{id}"
end
