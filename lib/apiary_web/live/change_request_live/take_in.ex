defmodule ApiaryWeb.ChangeRequestLive.TakeIn do
  # Take in of a change request that no run opened, by its public id (`cr_…`): a page for
  # a person who may take an item in (`work_item.take_in`), and not found for anyone else.
  # Take in on a row of the Change requests page leads to it. Take in calls
  # `Apiary.WorkItems.take_in_change_request/3`, and leads to the work item it made or
  # brought back.
  #
  # **The change request** is a row that the Change requests page lists
  # (`Apiary.ChangeRequests.Page.get_take_in/2`): any other id leads back to that page,
  # and one already taken in leads to its work item.
  # One that a run cannot write to can't be taken in, and the page says so in place of the
  # form. The page shows the change request and the newest comment on it as they were when
  # it opened.
  #
  # **Where the work starts.** The workflow of the process for a start run
  # (`Apiary.Stages.start_entry/1`) picks the stage. With no such process the person does,
  # in Start at. Both name the stages the work can start at
  # (`Apiary.Stages.start_stages/1`), and Start at has the last of them chosen. With no
  # such stage nothing can be taken in, and the page leads back to the Change requests
  # page.
  #
  # **A refused take in** writes nothing, and the page says why under the form: the
  # change request is no longer open, or taken in already, the person may no longer take
  # it in, or no stage is left to start at. One that a run cannot write to shows as one
  # found so on load. Where the process of a start run came meanwhile, the take in starts
  # its run and the stage the person chose is not used; where it went, or the chosen stage
  # can no longer start the work, the form is drawn again. The sentences the Backlog has
  # for a refused take in name the change request with its integration's word, else
  # "change request".
  #
  # `:form` has what the person typed and chose, `instructions` and `stage`, the stage's
  # id.
  #
  # The module reference leaves out this module of the `workflow_model` feature.
  @moduledoc false

  use ApiaryWeb, :live_view
  use ApiaryWeb.Features, :workflow_model
  on_mount {ApiaryWeb.Access, :"work_item.read"}

  alias Apiary.{Access, Processes, Stages, WorkItems}
  alias Apiary.ChangeRequests.Page
  alias Apiary.WorkItems.WorkItem

  alias ApiaryWeb.{
    BacklogComponents,
    ChangeRequestComponents,
    ChangeRequestListComponents,
    SourceComponents,
    SpendDialog,
    WorkItemComponents
  }

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      memberships={@memberships}
      counts={@nav_counts}
      nav={:change_requests}
      width="read"
    >
      <:crumb navigate={list_path(@current_scope)}>{gettext("Change requests")}</:crumb>
      <:crumb>{gettext("Take in %{ref}", ref: @ref)}</:crumb>

      <.page_header title={@page_title} />

      <div id="take-in" class="q-crl-take-in flex min-w-0 flex-col gap-5">
        <ChangeRequestListComponents.change_request_box
          id="take-in-change-request"
          take_in={@take_in}
          workspace={@current_scope.workspace}
          now={@now}
        />
        <%= if @take_in.row.unwritable do %>
          <div
            id="take-in-refused"
            role="note"
            class="alert alert-soft items-start bg-primary-soft text-primary-soft-content"
          >
            <.icon name="hero-no-symbol-micro" class="mt-px size-4" />
            <div class="min-w-0">
              <p class="font-semibold">{gettext("Can't take in")}</p>
              <p>{gettext("Qory can't change this %{noun}.", noun: @noun)}</p>
            </div>
          </div>
          <div>
            <.button id="take-in-back" navigate={list_path(@current_scope)}>
              {gettext("Back to change requests")}
            </.button>
          </div>
        <% else %>
          <section
            :if={@take_in.row.comment}
            aria-labelledby="take-in-comment-title"
            class="flex flex-col gap-1.5"
          >
            <h2 id="take-in-comment-title" class="text-sm font-semibold">
              {gettext("Comment on %{integration}", integration: @take_in.integration)}
            </h2>
            <ChangeRequestListComponents.comment
              id="take-in-comment"
              comment={@take_in.row.comment}
              now={@now}
            />
          </section>
          <.form
            for={@form}
            id="take-in-form"
            class="flex flex-col gap-5"
            phx-change="change"
            phx-submit="take_in"
            novalidate
          >
            <.input
              field={@form[:instructions]}
              type="textarea"
              label={gettext("Instructions")}
              optional
              rows="3"
              maxlength={instructions_units()}
              debounce="300"
            />
            <.input
              :if={!@workflow}
              field={@form[:stage]}
              type="radio"
              label={gettext("Start at")}
              options={Enum.map(@stages, &{&1["name"], &1["id"]})}
            />
            <p :if={@workflow} id="take-in-start" class="text-sm">
              <.rich text={start_line(@workflow, @stages)} />
            </p>
            <p :if={@line} id="take-in-line" class="text-[13px] text-muted">
              <.rich text={@line} />
            </p>
            <p :if={@refused} id="take-in-note" role="alert" class="text-sm text-error">
              {@refused}
            </p>
            <div class="flex gap-2">
              <.button id="take-in-submit" type="submit" variant="primary">
                {gettext("Take in")}
              </.button>
              <.button id="take-in-cancel" navigate={list_path(@current_scope)}>
                {gettext("Cancel")}
              </.button>
            </div>
          </.form>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"change_request_id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    if !Access.can?(scope, :"work_item.take_in", scope.workspace), do: raise(ApiaryWeb.NotFound)

    case {Page.get_take_in(scope, id), stages(scope.workspace)} do
      {{:taken_in, number}, _stages} ->
        {:ok, push_navigate(socket, to: work_item_path(scope, number))}

      {%{} = take_in, [_ | _] = stages} ->
        {:ok, put(socket, take_in, stages)}

      _not_taken_in ->
        {:ok, push_navigate(socket, to: list_path(scope))}
    end
  end

  defp put(socket, %{row: row} = take_in, stages, params \\ %{}) do
    workspace = socket.assigns.current_scope.workspace
    noun = SourceComponents.change_request(row.noun)
    ref = ChangeRequestComponents.ref(row.line.ref, row.noun)
    workflow = workflow(workspace)

    assign(socket,
      page_title: gettext("Take in %{noun} %{ref}", noun: noun, ref: ref),
      take_in: take_in,
      noun: noun,
      ref: ref,
      now: DateTime.utc_now(),
      workflow: workflow,
      stages: stages,
      line: line(workspace),
      form: form(params, stages),
      refused: nil
    )
  end

  # What the person typed and chose, so a page drawn again keeps it.
  @impl true
  def handle_event("change", %{"take_in" => %{} = params}, socket),
    do: {:noreply, assign(socket, :form, form(params, socket.assigns.stages))}

  def handle_event("take_in", %{"take_in" => %{} = params}, socket) do
    scope = socket.assigns.current_scope
    form = form(params, socket.assigns.stages)

    attrs = %{
      first_instruction: form.params["instructions"],
      stage: if(!socket.assigns.workflow, do: form.params["stage"])
    }

    case WorkItems.take_in_change_request(scope, socket.assigns.take_in.row.id, attrs) do
      {:ok, work_item} ->
        {:noreply, push_navigate(socket, to: work_item_path(scope, work_item.number))}

      {:error, refusal} ->
        {:noreply, refused(socket, refusal, form)}
    end
  end

  # Enter on a stage submits the form with no params left to read.
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # What the page shows of a refused take in (the moduledoc).
  defp refused(socket, :unwritable, _form),
    do: update(socket, :take_in, &put_in(&1, [:row, :unwritable], true))

  defp refused(socket, :not_start_stage, form) do
    scope = socket.assigns.current_scope

    case stages(scope.workspace) do
      [] -> refused(socket, :no_start_stage, form)
      stages -> put(socket, socket.assigns.take_in, stages, form.params)
    end
  end

  defp refused(socket, %Ecto.Changeset{} = changeset, form) do
    case changeset.errors[:first_instruction] do
      nil ->
        assign(socket, :refused, refusal_text(socket, changeset))

      error ->
        assign(socket, :form, to_form(form.params, as: :take_in, errors: [instructions: error]))
    end
  end

  defp refused(socket, refusal, form),
    do: assign(socket, refused: refusal_text(socket, refusal), form: form)

  defp refusal_text(socket, refusal) do
    noun = socket.assigns.noun

    case refusal do
      :forbidden ->
        gettext("You can't take this in.")

      :no_start_stage ->
        gettext("The process has no stage to take this into.")

      :not_open ->
        gettext("This %{noun} is no longer open.", noun: noun)

      {:taken, number} when is_integer(number) ->
        gettext("Already taken in as work item #%{number}.", number: number)

      {:taken, nil} ->
        gettext("Already taken in.")

      :store_unavailable ->
        WorkItemComponents.store_error()

      other ->
        BacklogComponents.take_in_refused(other, socket.assigns.current_scope, %{
          integration: socket.assigns.take_in.integration,
          item_noun: %{one: SourceComponents.change_request(socket.assigns.take_in.row.noun)}
        })
    end
  end

  defp form(params, stages) do
    ids = Enum.map(stages, & &1["id"])
    instructions = params["instructions"]
    stage = params["stage"]

    to_form(
      %{
        "instructions" => if(is_binary(instructions), do: instructions, else: ""),
        "stage" => if(stage in ids, do: stage, else: List.last(ids))
      },
      as: :take_in
    )
  end

  # The name of the workflow that picks the stage (`Apiary.Stages.workflow_name/2`), nil
  # where the person does.
  defp workflow(workspace) do
    with %{"workflow" => workflow} when is_binary(workflow) <- Stages.start_entry(workspace),
         do: Stages.workflow_name(Stages.workflow_names(workspace), workflow)
  end

  # What Take in starts: a run, on a machine, as a ticket's take in says it.
  defp line(workspace),
    do:
      SpendDialog.take_in_line(BacklogComponents.take_in_action(:take_in), {:run, nil}, workspace)

  # The stages that the work can start at, of the workspace's current process version;
  # none where it has no version yet: the read writes nothing.
  defp stages(workspace) do
    case Processes.current_or_nil(workspace) do
      nil -> []
      version -> for id <- Stages.start_stages(version), do: Processes.stage(version, id)
    end
  end

  defp start_line(workflow, stages) do
    rich_gettext("%{workflow} picks the start: %{stages}.",
      workflow: workflow,
      stages: stages |> Enum.map(& &1["name"]) |> SourceComponents.joined(:or)
    )
  end

  # The textarea's `maxlength`, in UTF-16 units: twice the most code points the
  # instructions may have.
  defp instructions_units, do: 2 * WorkItem.max_instruction()

  defp work_item_path(scope, number),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/work/#{number}"

  defp list_path(scope), do: ~p"/#{scope.organisation}/#{scope.workspace}/change-requests"
end
