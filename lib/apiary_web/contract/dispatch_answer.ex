defmodule ApiaryWeb.Contract.DispatchAnswer do
  @moduledoc false

  # The parts of the answers of the provisioner contract: a run's documents, with its
  # target and its subject, as `definitions.schema.json` has them, what a run may do on
  # its target, present together with the target or left out with it, and the run's
  # harness members (`Apiary.Harnesses.WalkJob`); and a time in UTC to the whole second.

  alias Apiary.Adapters.Collection
  alias Apiary.Dispatches.WritableChanges
  alias Apiary.WorkItems

  # The characters a prose line of the integration contract refuses
  # (`description.schema.json`, `$defs.line`).
  @not_in_line ~r/[\x{0}-\x{1F}\x{7F}-\x{9F}\x{AD}\x{61C}\x{180E}\x{200B}\x{200E}\x{200F}\x{2028}\x{2029}\x{202A}-\x{202E}\x{2060}-\x{2064}\x{2066}-\x{2069}\x{FEFF}\x{FFF9}-\x{FFFB}]/u
  # A title of spaces alone, or empty, which `draft_title` refuses.
  @blank ~r/\A[\x{20}\x{A0}\x{1680}\x{2000}-\x{200A}\x{202F}\x{205F}\x{3000}]*\z/u

  @typedoc """
  The harness members of an explore run's documents, from its harness walk: the target's
  version, nil for none; the workflow and `harness_hidden`; the access level the walk
  resolved, lowered by the run's stage entry; and the harness document the walk took, nil
  where the target's harness file applies.
  """
  @type harness :: %{
          required(:target_version) => String.t() | nil,
          required(:workflow) => String.t(),
          required(:harness_hidden) => boolean,
          required(:access) => :read | :write_no_push | :write,
          required(:harness) => map | nil
        }

  # documents/1 is a run's documents (the run contract's `documents.schema.json`), in
  # this order: the run's `step`, the workspace's `domain`, the run's `access` and
  # `target` (none for a run without a target), its `read_targets` (`read_targets/2`), its
  # `target_version`, its `subject`, the
  # run's work item (none for a run with no work item), its `trigger` (`trigger/1`), its
  # `process` and its `write_place` (`process/1`, `write_place/1`), its
  # `run_settings` (a `Jason.OrderedObject`; every run of the step workflow has them,
  # `Apiary.Dispatches.RunSettings`), the members about its first session,
  # `time_limit_minutes`, `shared_run`, `base_held`, `session_access` and `type_settings`,
  # each where present (`:session`, `{name, value}` members), its `workflow`,
  # `harness_hidden` and `harness` (`harness/1`), its `change_requests`
  # (`change_requests/1`), its `deliver` (`deliver/1`), the `build` of a run that builds its
  # target's environment image (`:build`, a `Jason.OrderedObject`, none for any other
  # run), `must_understand` listing `/build`, `/base_held`, `/session_access`,
  # `/change_requests`, the `base_ref` of each change request and `/write_place` where they
  # are there, so a machine that cannot build, that merges the base all the same, that
  # would let the first session push at the run's level, that does not know the
  # change requests, or that does not know where to write, refuses the run rather than
  # start it without its image, on a merge, or where it cannot write, and its `inputs`. The claim
  # measures them (`Apiary.Dispatches.Handover`).
  @doc false
  @spec documents(%{
          required(:step) => String.t(),
          required(:domain) => String.t(),
          required(:target) => Apiary.Lingo.Domain.target() | nil,
          required(:work_item) => Apiary.WorkItems.WorkItem.t() | nil,
          required(:run_settings) => Jason.OrderedObject.t() | nil,
          required(:harness) => harness | nil,
          required(:inputs) => Jason.OrderedObject.t(),
          optional(:session) => [{String.t(), pos_integer | boolean | String.t() | map}],
          optional(:deliver) => [Jason.OrderedObject.t()],
          optional(:build) => Jason.OrderedObject.t() | nil,
          optional(:change_requests) => [WritableChanges.change()],
          optional(:write_place) => %{collection: String.t(), kind: String.t(), ref: String.t()},
          optional(:process) => %{id: String.t(), stage: String.t()},
          optional(:read_targets) => [Apiary.Lingo.Domain.target()],
          optional(atom) => term
        }) :: Jason.OrderedObject.t()
  def documents(%{step: step} = run) do
    subject = if run.work_item, do: [{"subject", subject(run.work_item)}], else: []
    run_settings = if run.run_settings, do: [{"run_settings", run.run_settings}], else: []
    session = Map.get(run, :session, [])
    build = build(Map.get(run, :build))
    changes = Map.get(run, :change_requests, [])
    place = write_place(Map.get(run, :write_place))

    Jason.OrderedObject.new(
      [{"step", step}, {"domain", run.domain}] ++
        reach(run.harness, run.target) ++
        read_targets(changes, Map.get(run, :read_targets, [])) ++
        target_version(run.harness) ++
        subject ++
        trigger(run) ++
        process(Map.get(run, :process)) ++
        place ++
        run_settings ++
        session ++
        harness(run.harness) ++
        change_requests(changes) ++
        deliver(run) ++
        build ++
        must_understand(build ++ session ++ place, changes) ++ [{"inputs", run.inputs}]
    )
  end

  # The `change_requests` of a run's documents, the change requests that the run may write
  # to (`Apiary.Dispatches.WritableChanges`), with no `ref` for a grouped work item's place
  # with none, and with `adapter`, the public id of its adapter, for a grouped work item's;
  # no member for none.
  defp change_requests([]), do: []

  defp change_requests(changes) do
    items =
      for change <- changes do
        ref = if change.ref, do: [{"ref", change.ref}], else: []
        base = if change.base_ref, do: [{"base_ref", change.base_ref}], else: []
        adapter = if change[:adapter], do: [{"adapter", change.adapter}], else: []

        Jason.OrderedObject.new(
          [{"collection", change.collection}] ++
            ref ++
            [{"write_path", change.write_path}] ++
            base ++ [{"why", Atom.to_string(change.why)}] ++ adapter
        )
      end

    [{"change_requests", items}]
  end

  # The `read_targets` of a run's documents: the places of its change requests that are
  # not its target, as qory finds a change request's place among the target and these,
  # then `further`, the targets of the further repositories of the run's target; each
  # collection once; no member for none.
  defp read_targets(changes, further) do
    places =
      for(
        %{place: {collection, _connection, _adapter}} <- changes,
        do: Collection.target(collection)
      )
      |> Enum.concat(further)
      |> Enum.uniq_by(& &1.collection_external_ref)

    if places == [],
      do: [],
      else: [{"read_targets", Enum.map(places, &Apiary.Runs.Target.document/1)}]
  end

  # The `process` of a run's documents: the process's id and the stage's id; none for a run
  # with no stage.
  defp process(nil), do: []

  defp process(%{id: id, stage: stage}),
    do: [{"process", Jason.OrderedObject.new([{"id", id}, {"stage", stage}])}]

  # The `write_place` of a run's documents, the place that the run writes; none for a run
  # with no work item or no target. Qory Apiary never reads `ref`.
  defp write_place(nil), do: []

  defp write_place(%{collection: collection, kind: kind, ref: ref}),
    do: [
      {"write_place",
       Jason.OrderedObject.new([{"collection", collection}, {"kind", kind}, {"ref", ref}])}
    ]

  defp build(nil), do: []
  defp build(build), do: [{"build", build}]

  # What the run's qory must know, or it refuses the documents: the build, a base held
  # back, the level of the first session, the change requests, with the base of each that
  # has one, and the place written.
  defp must_understand(members, changes) do
    pointers = for {name, _value} <- members, do: "/" <> name
    first = Enum.filter(pointers, &(&1 in ~w(/build /base_held /session_access)))
    listed = if changes == [], do: [], else: ["/change_requests"]

    bases =
      for {%{base_ref: base}, n} <- Enum.with_index(changes),
          base,
          do: "/change_requests/#{n}/base_ref"

    place = Enum.filter(pointers, &(&1 == "/write_place"))

    case first ++ listed ++ bases ++ place do
      [] -> []
      pointers -> [{"must_understand", pointers}]
    end
  end

  defp target_version(%{target_version: version}) when is_binary(version),
    do: [{"target_version", version}]

  defp target_version(_harness), do: []

  # The `workflow` and `harness_hidden` of a run's documents, both or neither, and its
  # `harness`, `{"harness": document}`, where the walk took a document other than the
  # target's harness file: a stack chosen for the target, the workspace's or the
  # organisation's harness choice, or the Qory harness. The machine composes the
  # target's file at `target_version` where `harness` is absent.
  defp harness(nil), do: []

  defp harness(%{workflow: workflow, harness_hidden: hidden, harness: document}) do
    harness = if document, do: [{"harness", %{"harness" => document}}], else: []
    [{"workflow", workflow}, {"harness_hidden", hidden}] ++ harness
  end

  # The run's `deliver` entries (`:deliver`), where it has any, on a run of the step
  # workflow with a target and the access `write` alone, as the contract allows them.
  # shortcut: the contract takes at most 16 entries, and the check of a process's types
  # bounds no count of delivered types, so a process that delivers 17 gets documents that
  # the schema does not accept; replace when that check bounds the delivered types.
  defp deliver(%{
         step: "workflow",
         harness: %{} = harness,
         target: target,
         deliver: [_ | _] = entries
       })
       when not is_nil(target) do
    if access(harness) == "write", do: [{"deliver", entries}], else: []
  end

  defp deliver(_run), do: []

  # reach/2 is the `access` of a run with the harness members `harness` (`access/1`) and
  # its `target`, both present for a run with a target and both left out for one
  # without, as the contract requires them together: `{name, value}` members, in order.
  # The target is `{collection, address?}` (`Apiary.Runs.Target.document/1`).
  @doc false
  @spec reach(harness | nil, Apiary.Lingo.Domain.target() | nil) ::
          [{String.t(), String.t() | Jason.OrderedObject.t()}]
  def reach(_harness, nil), do: []

  def reach(harness, target),
    do: [{"access", access(harness)}, {"target", Apiary.Runs.Target.document(target)}]

  # subject/1 is a run's subject, its work item: the kind `work_item`, its public id, its
  # address and its title. A title that the contract's `draft_title` refuses is left out.
  @doc false
  @spec subject(Apiary.WorkItems.WorkItem.t()) :: Jason.OrderedObject.t()
  def subject(work_item) do
    title = if draft_title?(work_item.title), do: [{"title", work_item.title}], else: []

    Jason.OrderedObject.new(
      [
        {"kind", "work_item"},
        {"id", work_item.public_id},
        {"url", WorkItems.stable_url(work_item)}
      ] ++ title
    )
  end

  # Whether `title` fits the integration contract's `draft_title`: 1 to 256 characters on
  # one line, none of them a character that a prose line refuses, and one not a space.
  defp draft_title?(title) when is_binary(title) do
    length(String.codepoints(title)) <= 256 and not Regex.match?(@not_in_line, title) and
      not Regex.match?(@blank, title)
  end

  defp draft_title?(_title), do: false

  # The trigger of the run that a take in starts: `take_in`, on each of its attempts
  # (`Apiary.Dispatches.take_in_run?/1`): its first, and each requeue of it after a missing
  # image or a pause. Any other run has the trigger its queue recorded, with its
  # `started_by` (`Apiary.Dispatches.DispatchRun`): the event's kind for `event`, the run
  # and process for `process`, none for `feedback` and `member`. A later round, a retry and
  # a return to the first stage have none.
  defp trigger(%{dispatch_run: %{explore: true} = dispatch_run, work_item: %{}} = run) do
    if Apiary.Dispatches.take_in_run?(dispatch_run),
      do: [{"trigger", "take_in"}],
      else: recorded_trigger(run)
  end

  defp trigger(run), do: recorded_trigger(run)

  defp recorded_trigger(%{dispatch_run: %{trigger: trigger, started_by: started_by}})
       when is_atom(trigger) and not is_nil(trigger),
       do: [{"trigger", Atom.to_string(trigger)}] ++ started_by(started_by)

  defp recorded_trigger(_run), do: []

  defp started_by(%{"event" => kind}),
    do: [{"started_by", Jason.OrderedObject.new([{"event", kind}])}]

  defp started_by(%{"run" => run_id, "process" => id}),
    do: [{"started_by", Jason.OrderedObject.new([{"run", run_id}, {"process", id}])}]

  defp started_by(_none), do: []

  # access/1 is what a run with the harness members `harness` may do on its target: the
  # level its harness walk resolved, lowered by its stage entry: `read`, `write-no-push`
  # (a writable checkout that has no push credential) or `write`. A run with no harness
  # members, as an explore run with no workflow, reads. The work credential of
  # a `write-no-push` run has read access (`Apiary.Runs.RunCredentials`).
  @doc false
  @spec access(harness | nil) :: String.t()
  def access(%{access: :write_no_push}), do: "write-no-push"
  def access(%{access: level}) when level in [:read, :write], do: Atom.to_string(level)
  def access(_none), do: "read"

  # time/1 is `at` in UTC to the whole second.
  @doc false
  @spec time(DateTime.t()) :: String.t()
  def time(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
