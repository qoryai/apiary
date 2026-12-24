defmodule ApiaryWeb.WorkItemLive.Comments do
  # People's comments on the work item page's Thread (`ApiaryWeb.WorkItemLive.Show`): the
  # composer, a comment's More and its delete question, and what the page keeps for them;
  # and a comment from outside, with Run <stage> again under it (`outside_line/1`), whose
  # click Show handles. Show calls it; it reads and writes through `Apiary.WorkItems`
  # alone.
  #
  # Show keeps the work item it shows as `:work_item` (an `Apiary.WorkItems.WorkItem`) and
  # the reader's scope as `:current_scope`, and reads the Thread once
  # (`Apiary.WorkItems.thread/3`) and the count beside its tab
  # (`Apiary.WorkItems.count_comments/2`) whenever it hears that its work item changed
  # (`{:work_items_changed, ids}`): a comment and its deletion tell it so once they commit,
  # including those written on this page. What this module keeps:
  #
  #   * `:deleting_comment` - the public id (`cm_…`) of the comment whose delete question
  #     shows, or nil;
  #   * `:composer_key` - a number in the composer's DOM id, counted up once a comment is
  #     written, so the composer draws again empty;
  #   * `:composer_value`, `:composer_error` - a draft the server refused, and what was
  #     wrong with it (`Apiary.WorkItems.Comment.error/1`), or nil.
  #
  # The events it handles (`events/0`): `"comment"`, `"ask_delete_comment"`,
  # `"delete_comment"`; and `"cancel_question"`, which Show shares, closes the delete
  # question. A refused action has no words; the scope is read again
  # (`ApiaryWeb.UserAuth.reload_scope/1`), which sends away a reader who may no longer be
  # here.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use ApiaryWeb, :html

  alias Apiary.Access
  alias Apiary.ExternalText
  alias Apiary.WorkItems
  alias Apiary.WorkItems.Comment
  alias ApiaryWeb.{BacklogComponents, ChangeRequestComponents, Format, SourceComponents, UserAuth}
  alias ApiaryWeb.WorkItemComponents

  @events ["comment", "ask_delete_comment", "delete_comment", "cancel_question"]

  @doc false
  # events/0 is the events this module handles for Show.
  @spec events() :: [String.t()]
  def events, do: @events

  @doc false
  # mount/1 puts what this module keeps, as a page shows it first.
  @spec mount(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def mount(socket) do
    Phoenix.Component.assign(socket,
      deleting_comment: nil,
      composer_key: 0,
      composer_value: nil,
      composer_error: nil
    )
  end

  @doc false
  # handle_event/3 handles one of `events/0`: `{:noreply, socket}`.
  @spec handle_event(String.t(), map, Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def handle_event("comment", %{"body" => body}, socket) when is_binary(body) do
    %{current_scope: scope, work_item: work_item} = socket.assigns

    case WorkItems.comment(scope, work_item, body) do
      {:ok, _comment} ->
        {:noreply,
         Phoenix.Component.assign(socket,
           composer_key: socket.assigns.composer_key + 1,
           composer_value: nil,
           composer_error: nil
         )}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, refused_draft(socket, body, Comment.error(changeset))}

      {:error, _refusal} ->
        {:noreply, UserAuth.reload_scope(socket)}
    end
  end

  # The question opens only on a comment of this work item, not deleted, that the reader
  # may delete; on any other, nothing happens.
  def handle_event("ask_delete_comment", %{"comment" => id}, socket) when is_binary(id) do
    %{current_scope: scope, work_item: work_item} = socket.assigns

    deletable? =
      Apiary.PublicId.valid?(Comment.prefix(), id) and
        Enum.any?(
          WorkItems.list_comments(scope, work_item),
          &(&1.public_id == id and is_nil(&1.deleted_at) and
              Access.can?(scope, :"work_item.comment_delete", &1))
        )

    if deletable?,
      do: {:noreply, Phoenix.Component.assign(socket, :deleting_comment, id)},
      else: {:noreply, socket}
  end

  def handle_event("delete_comment", %{"comment" => id}, socket) when is_binary(id) do
    socket = Phoenix.Component.assign(socket, :deleting_comment, nil)

    case WorkItems.delete_comment(socket.assigns.current_scope, id) do
      {:error, _refusal} -> {:noreply, UserAuth.reload_scope(socket)}
      _deleted -> {:noreply, socket}
    end
  end

  def handle_event("cancel_question", _params, socket),
    do: {:noreply, Phoenix.Component.assign(socket, :deleting_comment, nil)}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # A blank text keeps no draft and has no words; any other refusal keeps the draft, with
  # what was wrong with it.
  defp refused_draft(socket, _body, :blank),
    do: Phoenix.Component.assign(socket, composer_value: nil, composer_error: nil)

  defp refused_draft(socket, body, error),
    do: Phoenix.Component.assign(socket, composer_value: body, composer_error: error)

  @doc false
  # can_comment?/2 is whether the reader may comment on `work_item`: whether the page
  # draws the composer.
  @spec can_comment?(Apiary.Accounts.Scope.t(), WorkItems.WorkItem.t()) :: boolean
  def can_comment?(scope, work_item), do: Access.can?(scope, :"work_item.comment", work_item)

  @doc false
  # people_ids/1 is the ids of the people the comments of `thread` name, their authors and
  # who deleted them, and who ran another round on a comment from outside, for the page's
  # one look-up of people.
  @spec people_ids([map]) :: [Ecto.UUID.t()]
  def people_ids(thread) do
    for entry <- thread,
        id <- ids(entry),
        is_binary(id),
        uniq: true,
        do: id
  end

  defp ids(%{kind: :comment, comment: %Comment{} = comment}),
    do: [comment.author_id, comment.deleted_by_id]

  defp ids(%{kind: :outside_comment, comment: comment}), do: [comment.acted_by_id]
  defp ids(_entry), do: []

  @doc false
  # still_asking/2 is the comment whose delete question shows, once the page read
  # `thread` again: nil when it is no longer a comment there that is not deleted.
  @spec still_asking(String.t() | nil, [map]) :: String.t() | nil
  def still_asking(nil, _thread), do: nil

  def still_asking(id, thread) do
    if Enum.any?(
         thread,
         &match?(%{kind: :comment, comment: %{public_id: ^id, deleted_at: nil}}, &1)
       ),
       do: id
  end

  @doc false
  # comment_line/1 is one comment of the Thread, an entry of `Apiary.WorkItems.thread/3`
  # (`%{kind: :comment, comment: comment}`), as `WorkItemComponents.thread_comment/1`
  # draws it: shown, asking whether to delete it (`deleting`, its public id), or deleted.
  # `person` names a person by id, nil among them, as the page names people (a former
  # member for an account that is gone, or for none); More shows where the reader may
  # delete it.
  attr :entry, :map, required: true, doc: "the Thread's entry of the comment"
  attr :scope, :any, required: true, doc: "the reader's scope"
  attr :person, :any, required: true, doc: "a function of an id, or nil, to a person"
  attr :deleting, :string, default: nil, doc: "the comment whose delete question shows"
  attr :now, :any, default: nil

  def comment_line(%{entry: %{comment: %Comment{} = comment}} = assigns) do
    assigns =
      assign(assigns,
        id: "work-item-thread-#{comment.public_id}",
        comment: %{
          public_id: comment.public_id,
          author: assigns.person.(comment.author_id),
          at: comment.inserted_at,
          body: comment.body
        },
        state: state(comment, assigns.deleting),
        can_delete:
          is_nil(comment.deleted_at) and
            Access.can?(assigns.scope, :"work_item.comment_delete", comment),
        deleted_by: comment.deleted_at && assigns.person.(comment.deleted_by_id),
        deleted_at: comment.deleted_at
      )

    ~H"""
    <WorkItemComponents.thread_comment
      id={@id}
      comment={@comment}
      state={@state}
      can_delete={@can_delete}
      deleted_by={@deleted_by}
      deleted_at={@deleted_at}
      now={@now}
    />
    """
  end

  @doc false
  # outside_line/1 is one comment from outside of the Thread, an entry of
  # `Apiary.WorkItems.thread/3` (`%{kind: :outside_comment, comment: comment}`): who wrote
  # it on which integration, when, its link out, and its text. Under it, once a member ran
  # another round on it, where the comment went (`Apiary.Facts.Comments.went/2`), for
  # every reader; where a run read it with no such act, that run, for every reader; before
  # that, for a member who may act (`offer` not nil), Run another
  # round and what reads the comment without it (`reader`), else what the act does
  # (`Apiary.Stages.comment_offer/1`), off with the reason where
  # the stage waits for answers or a run that reads no note goes on. In any other state of
  # the stage, and on a comment that is no longer open or has no text, nothing shows.
  #
  # A comment on a change request linked to the work item (`comment.change`) names that
  # change request in its head, and under it has Start a run on it, for a member who may
  # act (`named_offers`), or the reason Qory can't change it, or the line about the
  # questions that wait. After the click: who started which run, and when, with Take in
  # once that run ended wanting changes, for a reader who may take in; or who asked for a
  # run, and what it waits for. A run of another workspace is no link.
  attr :entry, :map, required: true, doc: "the Thread's entry of the comment from outside"
  attr :person, :any, required: true, doc: "a function of an id, or nil, to a person"

  attr :offer, :any,
    default: nil,
    doc: "`Apiary.Stages.comment_offer/1`'s answer for a member who may act; nil for none"

  attr :reader, :string,
    default: nil,
    doc: "the name of what reads an unread comment next (`Apiary.Stages.feedback_reader/1`)"

  attr :integration, :string,
    default: nil,
    doc: "the name of the work item's integration, for a comment whose integration is gone"

  attr :named_offers, :map,
    default: %{},
    doc: "`Apiary.Stages.named_offer/2`'s answer by comment id, for a member who may act"

  attr :scope, :any, default: nil, doc: "the page's scope, for a comment's change request"
  attr :seen, :string, default: nil, doc: "the id of the stage the page shows"
  attr :stage, :string, required: true, doc: "the name of that stage, for Run <stage> again"
  attr :number, :integer, required: true, doc: "the work item's number"
  attr :run_path, :any, required: true, doc: "a function of a run's number to its path, or nil"

  attr :workflow_names, :map,
    default: %{},
    doc: "the name a person reads for each workflow's id (`Apiary.Stages.workflow_name/2`)"

  attr :now, :any, default: nil

  def outside_line(%{entry: %{comment: comment}} = assigns) do
    url = comment.url
    integration = comment.integration || assigns.integration
    {line, button} = foot(comment, assigns)
    {start, take_in} = named_foot(comment, assigns)

    assigns =
      assign(assigns,
        id: "work-item-thread-oc-#{comment.id}",
        comment: comment,
        head:
          rich_gettext("%{name} commented on %{integration}",
            name: {:b, {:bdi, ExternalText.sent(comment.author) || ExternalText.marked(nil)}},
            integration: {:part, :integration}
          ),
        at_words:
          time_tag(comment.at, Format.relative(comment.at, assigns.now || DateTime.utc_now())),
        href: if(url && Apiary.Sources.Body.https?(url), do: url),
        integration: integration,
        text: ExternalText.lines(comment.text),
        line: line,
        button: button,
        change: comment.change,
        start_ref: with({:button, ref} <- start, do: ref, else: (_none -> nil)),
        start_line: with({:line, line} <- start, do: line, else: (_none -> nil)),
        take_in: take_in
      )

    ~H"""
    <li id={@id} class="q-wi-cm">
      <.avatar name={ExternalText.line(@comment.author)} size="sm" />
      <div class="q-wi-box">
        <div class="q-wi-box-h">
          <span>
            <.rich text={@head}>
              <:part name={:integration}>
                <span :if={is_nil(@change)} class="q-wi-ev-ref">
                  <BacklogComponents.integration_tile :if={@integration} name={@integration} />
                  <span aria-hidden="true">{@integration}</span>
                </span>
                <span :if={@change} class="q-wi-ev-ref">
                  <span :if={@change.collection} class="q-mono">
                    <.external_text text={@change.collection} />
                  </span>{" "}<ChangeRequestComponents.change_request_ref
                    line={@change.line}
                    noun={@change.noun}
                    workspace={@scope && @scope.workspace}
                  />
                </span>
              </:part>
            </.rich>
          </span>
          <span class="q-faint">{@at_words}</span>
          <.external_link :if={@href} id={"#{@id}-out"} href={@href} class="q-wi-out">
            {gettext("Open on %{integration}", integration: @integration)}
          </.external_link>
        </div>
        <div id={"#{@id}-body"} class="q-wi-box-b" phx-no-format>{@text}</div>
        <div :if={@line} id={"#{@id}-act"} class="q-wi-box-f">
          <.button
            :if={@button}
            id={"#{@id}-round"}
            type="button"
            size="sm"
            disabled={@button == :off}
            phx-click="comment_round"
            phx-value-number={@number}
            phx-value-fact={@comment.id}
            phx-value-seen={@seen}
          >
            {gettext("Run %{stage} again", stage: @stage)}
          </.button>
          <p id={"#{@id}-line"}><.rich text={@line} /></p>
        </div>
        <div :if={@start_ref || @start_line} id={"#{@id}-act"} class="q-wi-box-f">
          <.button
            :if={@start_ref}
            id={"#{@id}-start"}
            type="button"
            size="sm"
            phx-click="named_round"
            phx-value-number={@number}
            phx-value-fact={@comment.id}
            phx-value-seen={@seen}
          >
            {gettext("Start a run on %{ref}", ref: @start_ref)}
          </.button>
          <p :if={@start_line} id={"#{@id}-line"}><.rich text={@start_line} /></p>
          <.button
            :if={@take_in}
            id={"#{@id}-take-in"}
            size="sm"
            navigate={elem(@take_in, 0)}
          >
            {gettext("Take in %{ref}", ref: elem(@take_in, 1))}
          </.button>
        </div>
      </div>
    </li>
    """
  end

  # Under a comment of a linked change request (`outside_line/1`): `{start, take_in}`,
  # `start` the button `{:button, ref}` or a line `{:line, text}`, nil for none; `take_in`
  # Take in's path and ref, nil for none.
  defp named_foot(%{change: nil}, _assigns), do: {nil, nil}

  defp named_foot(%{change: change, named: {:started, run, number}} = comment, assigns) do
    line =
      rich_gettext("%{member} started %{run} %{ago}.",
        member: member(comment, assigns),
        run: named_run(run, number, assigns),
        ago: ago(comment, assigns)
      )

    {{:line, line}, if(comment.here, do: take_in(change, run, assigns))}
  end

  # A click on another work item's page, whose start waits on that work item: what it
  # waits for is that work item's.
  defp named_foot(%{named: {:waiting, _work_item, _wait}, here: false} = comment, assigns) do
    line =
      rich_gettext("%{member} asked for a run %{ago}.",
        member: member(comment, assigns),
        ago: ago(comment, assigns)
      )

    {{:line, line}, nil}
  end

  defp named_foot(%{named: {:waiting, work_item, wait}} = comment, assigns) do
    line =
      case wait do
        {:run, number} ->
          rich_gettext("%{member} asked for a run %{ago}. It starts when %{run} ends.",
            member: member(comment, assigns),
            ago: ago(comment, assigns),
            run: named_run(work_item, number, assigns)
          )

        # A start that joins a run of its process that names the change request
        # (`Apiary.Stages.named_wait/2`).
        {:joins, number} ->
          rich_gettext("%{member} asked for a run %{ago}. It joins %{run}.",
            member: member(comment, assigns),
            ago: ago(comment, assigns),
            run: named_run(work_item, number, assigns)
          )

        {:process, process} ->
          rich_gettext("%{member} asked for a run %{ago}. It starts once %{process} is answered.",
            member: member(comment, assigns),
            ago: ago(comment, assigns),
            process: process
          )

        nil ->
          nil
      end

    {line && {:line, line}, nil}
  end

  defp named_foot(%{open: true, text: text, id: id, change: change}, assigns) do
    if String.trim(text || "") == "",
      do: {nil, nil},
      else: {offer_start(assigns.named_offers[id], change, assigns.stage), nil}
  end

  defp named_foot(_comment, _assigns), do: {nil, nil}

  defp offer_start({:ok, _workflow}, change, _stage),
    do: {:button, ChangeRequestComponents.ref(change.line.ref, change.noun)}

  defp offer_start({:error, :change_request_unwritable}, change, _stage) do
    {:line,
     gettext("Qory can't change this %{noun}.",
       noun: SourceComponents.change_request(change.noun)
     )}
  end

  defp offer_start({:error, :waits_for_person}, _change, stage),
    do:
      {:line,
       gettext("You can run %{stage} again when the questions are answered.", stage: stage)}

  # An escalation that is open, a work item in no stage or ended, and no entry for the
  # run: no Start a run (`Apiary.Stages.named_round/4` refuses it too).
  defp offer_start(_none, _change, _stage), do: nil

  defp member(%{acted_by_id: by}, assigns) do
    person = assigns.person.(by)
    if person[:you], do: gettext("You"), else: {:bdi, person.name}
  end

  # When the member clicked, in the form for a time that follows other words.
  defp ago(%{acted_at: at}, assigns),
    do: time_tag(at, Format.time_ago(at, assigns.now || DateTime.utc_now(), case: :inline))

  # "Run 72", a link to its page where it is a run of the page's workspace, `of` a run or
  # a work item of it, and the reader may read it.
  defp named_run(of, number, assigns) do
    words = gettext("Run %{run}", run: number)

    path =
      number && assigns.scope && of.workspace_id == assigns.scope.workspace.id &&
        assigns.run_path.(number)

    if path, do: {:link, path, words, "text-accent"}, else: words
  end

  # Take in for the change request of `change`, once the run `run` that named it ended
  # wanting changes, for a reader who may take in; nil otherwise.
  defp take_in(change, run, %{scope: scope}) do
    if (scope && change.row.state == :open) and not change.other and
         Access.can?(scope, :"work_item.take_in", scope.workspace) and
         Apiary.Stages.named_changes_requested?(run) do
      {~p"/#{scope.organisation}/#{scope.workspace}/change-requests/#{change.row.public_id}/take-in",
       ChangeRequestComponents.ref(change.line.ref, change.noun)}
    end
  end

  # The line under the comment, and Run <stage> again: `:on`, `:off`, or nil for none.
  # The line of an act names the stage that the run it went to ran in, else the current
  # stage.
  defp foot(%{went: went, acted_by_id: by} = comment, assigns) when not is_nil(went) do
    person = assigns.person.(by)
    who = if person[:you], do: gettext("You"), else: {:bdi, person.name}
    stage = Map.get(comment, :went_stage) || assigns.stage
    {went_line(went, who, %{assigns | stage: stage}), nil}
  end

  defp foot(%{read_in: number}, assigns) when not is_nil(number) do
    {rich_gettext("Run %{number} read this comment.", number: run(number, assigns.run_path)), nil}
  end

  defp foot(%{reading: number}, assigns) when not is_nil(number) do
    {rich_gettext("Run %{number} reads this comment.", number: run(number, assigns.run_path)),
     nil}
  end

  defp foot(%{open: true, text: text, change: nil} = comment, %{offer: offer} = assigns)
       when not is_nil(offer) do
    cond do
      String.trim(text || "") == "" -> {nil, nil}
      not comment.unread or is_nil(assigns.reader) -> offer_foot(offer, assigns)
      match?({:ok, _workflow}, offer) -> {next_line(assigns), :on}
      offer == {:error, :waits_for_person} -> offer_foot(offer, assigns)
      # A run goes on that does not read the comment.
      true -> {next_line(assigns), nil}
    end
  end

  defp foot(_comment, _assigns), do: {nil, nil}

  defp next_line(assigns),
    do: gettext("The next %{stage} run reads this comment.", stage: assigns.reader)

  defp offer_foot({:ok, nil}, assigns) do
    {gettext(
       "Nothing runs for this comment until a member clicks Run %{stage} again. That works like Request changes, with this comment as the note.",
       stage: assigns.stage
     ), :on}
  end

  defp offer_foot({:ok, workflow}, assigns) do
    {gettext(
       "Nothing runs for this comment until a member clicks Run %{stage} again. Then %{workflow} reads the comment.",
       stage: assigns.stage,
       workflow: Map.get(assigns.workflow_names, workflow, workflow)
     ), :on}
  end

  defp offer_foot({:error, {:run_active, number}}, assigns) do
    {rich_gettext("You can run %{stage} again when Run %{run} ends.",
       stage: assigns.stage,
       run: run(number, assigns.run_path)
     ), :off}
  end

  defp offer_foot({:error, :waits_for_person}, assigns),
    do:
      {gettext("You can run %{stage} again when the questions are answered.",
         stage: assigns.stage
       ), :off}

  # A stage that is not at its gate, nor done, with no run going on, an ended work item,
  # and one in no stage: the act is not offered (`Apiary.Stages.comment_round/4` refuses
  # it too).
  defp offer_foot({:error, _refused}, _assigns), do: {nil, nil}

  defp went_line({:session, number, workflow}, who, assigns) do
    rich_gettext(
      "%{person} clicked Run %{stage} again. %{workflow} reads this comment in Run %{run} after its current session.",
      person: who,
      stage: assigns.stage,
      workflow: workflow && Map.get(assigns.workflow_names, workflow, workflow),
      run: run(number, assigns.run_path)
    )
  end

  defp went_line({:run, number, workflow}, who, assigns) do
    rich_gettext(
      "%{person} clicked Run %{stage} again. %{workflow} reads this comment in Run %{run}.",
      person: who,
      stage: assigns.stage,
      workflow: workflow && Map.get(assigns.workflow_names, workflow, workflow),
      run: run(number, assigns.run_path)
    )
  end

  defp went_line(:stage, who, assigns) do
    rich_gettext(
      "%{person} clicked Run %{stage} again. This comment went to the work item like a Request changes note.",
      person: who,
      stage: assigns.stage
    )
  end

  # The run's number, a link to its page where the reader may read it.
  defp run(number, run_path) do
    case number && run_path.(number) do
      nil -> number
      path -> {:link, path, to_string(number), "text-accent"}
    end
  end

  defp time_tag(at, words) do
    assigns = %{at: at, words: words}

    ~H"""
    <time datetime={DateTime.to_iso8601(@at)} title={Format.datetime(@at, zone: true)}>{@words}</time>
    """
  end

  defp state(%Comment{deleted_at: %DateTime{}}, _deleting), do: :deleted
  defp state(%Comment{public_id: id}, id), do: :asking
  defp state(%Comment{}, _deleting), do: :shown

  @doc false
  # composer/1 is the Thread's composer for the reader, where they may comment
  # (`can_comment`), with the draft the server refused and what was wrong with it, its DOM
  # id counted up once a comment is written.
  attr :can_comment, :boolean, required: true
  attr :key, :integer, required: true, doc: "`:composer_key`"
  attr :value, :string, default: nil, doc: "`:composer_value`"
  attr :error, :any, default: nil, doc: "`:composer_error`"
  attr :number, :integer, required: true, doc: "the work item's number"
  attr :workspace, :string, required: true, doc: "the workspace's name"
  attr :reader, :string, required: true, doc: "the reader's name"
  attr :item_noun, :map, default: nil
  attr :filled, :boolean, default: true, doc: "whether Comment is the filled button"

  def composer(assigns) do
    ~H"""
    <WorkItemComponents.composer
      :if={@can_comment}
      id={"work-item-composer-#{@key}"}
      number={@number}
      workspace={@workspace}
      reader={@reader}
      value={@value}
      error={@error}
      item_noun={@item_noun}
      filled={@filled}
    />
    """
  end
end
