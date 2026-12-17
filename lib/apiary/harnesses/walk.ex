defmodule Apiary.Harnesses.Walk do
  # The harness walk of an explore run (`Apiary.Harnesses.WalkJob`): which harness the run
  # composes, the version of its target, each remote source's version, and the links the
  # run reads its harness sources through. It reads through the adapters' calls
  # (`Apiary.Adapters.Calls`: `resolve` and `read`), and a public repository from its
  # host with no adapter (`Apiary.Harnesses.PublicGit`), and writes nothing; the job
  # stores what `run/2` returns (`Apiary.Harnesses`). A test work item's run is not
  # walked: it gets the built-in harness when it is queued (`Apiary.Harnesses.Builtin`).
  # The walk has no case for that harness's source: in any document it walks, the source
  # is looked up as any other.
  #
  # ## Which harness applies
  #
  # The walk takes the first of these:
  #
  #   1. the target's harness file, where it applies (below), under every choice;
  #   2. a stack chosen for the run's target (`Apiary.Stacks.chosen_for/4`): its
  #      document, as the choice's document below;
  #   3. the workspace's choice, else the harness the organisation shares with every
  #      workspace: its document, the same way;
  #   4. else the Qory harness, the base of the workspace's type's definition
  #      (`Apiary.Lingo.Domain.definition/1`) at its default branch, `main`, as a document
  #      that only extends it, origin `:setting`, with no stacks row
  #      (`stack_id` nil) and no owner. It is never hidden.
  #
  # Where the target's harness file is read and does not apply, the run keeps the
  # `target_version` that read returned.
  #
  # `pin_base/3` checks and resolves a harness repository's base, its root or a stack of
  # it by `path` or `stack`, as a run's walk does, for its save, and returns its pin: the
  # version of the repository that the walk records for it, a full commit id, else
  # `invalid`. A `ref` that is itself a full commit id, on a source that rules 1 to 4 of
  # the sources do not take, such as a linked repository whose grant has lapsed, takes
  # rule 5: it is not read, and that `ref` is the pin.
  #
  # ## The target's harness file
  #
  # In a workspace whose domain has harness files (`Apiary.Lingo.Domain.harness_file?/1`),
  # for a run with a target that a live collection of the workspace has, whose connection
  # is connected: the collection's address is resolved at its adapter, under a grant of a
  # connection of the run's organisation, else the walk fails `not_covered`. Then
  # `harness.yaml` is read at the target's head (`HEAD`), and `qory.yaml` at the version
  # that read returned, which is the run's `target_version`. Both found fail `invalid`.
  # A file whose harness section has `extends` applies, origin `:file`. A file whose
  # section has no `extends` and has `hooks` that are not empty fails `invalid` with the
  # rule `hooks_without_extends` and the file's name, whether it lists modules or not:
  # qory composes hooks only on a base stack. A file with no `extends` that lists modules
  # applies. Any other case, a file with no harness section, one with the machine harness
  # settings alone, one whose section has neither `extends` nor modules, or no file, takes
  # the next step of the order. A target no collection has, or a domain
  # without harness files, is not read and has no `target_version`.
  #
  # ## The choice's document
  #
  # The document of the choice's row, origin `:setting`, with the row's id and owner. It
  # is read once and checked again by the save rules (`Apiary.Stacks.Document.check/1`),
  # else `invalid`. A row with a version has its base's `ref` replaced by the `ref` of
  # that version (`Apiary.Stacks.version_ref/3`), which the run's document then has. The
  # `ref` is checked as any source's below. The walk reads no document of a row with a
  # workflow. With the workflow model off, Workspace settings › Harness sets the runs'
  # workflow there (`Apiary.Stacks.workflow/2`). With it or without, the row records the
  # access level of the runs of its workflow (`Apiary.Stacks.recorded_access/3`).
  #
  # ## The sources, two levels
  #
  # Level 1 is the document's `extends` and its modules' sources. Level 2 is the git
  # sources of the modules the base lists. Nothing is followed further: a base never
  # extends another, and a module lists no sources. A section without `extends` has
  # level 1 alone, its modules' sources. Before any call, each remote source
  # (one with `git`) is checked, in this order: the form `<user>@<host>:<path>` fails
  # `scp_form`; an address with a user name fails `credential_in_address`; then
  # `invalid` for the save rules of a source (`Apiary.Stacks.Document.source_error/2`),
  # among them its `ref`, linked or public (`Apiary.Stacks.Document.ref_error/1`: a
  # `ref` under `refs/` that is no branch or tag, a short name in one of the other
  # namespaces it lists, such as `pull/1/head`, or a `ref` with an empty part or a part
  # that starts with `.`), a host with a percent-encoding, an address longer than a call
  # takes, a `ref` that is no version a read takes, a host that is an IP address in any
  # notation or a local name (`localhost`, `*.localhost`, each also with final dots), and
  # a `path` that is absolute, leads out of its source with `..`, or has a `\` or a `%`,
  # which could spell `..` another way. Every other `path` the walk reads is checked the
  # same way: a local path of the target's file, an export's stack file, and a local
  # module of a level-2 base's `qory-stack.yaml`, which is read from the stack file's
  # folder, so only a path that leaves the base's repository from there fails. A file's
  # base given by name alone, `{stack: <name>}`, fails `invalid` with the save rule's
  # words.
  #
  # Each level's addresses are resolved at every adapter with a `call_url`, in the order
  # of their names. A covered result counts under a live grant of a connected connection:
  # its owner is that connection's organisation. Each source takes the first of these, in
  # this order:
  #
  #   1. a result under a grant of the run's organisation: the source's link;
  #   2. a result under another grant the rule allows (`Apiary.Harnesses.allowed?/3`),
  #      such as a grant of the instance's organisation with an assignment: the link;
  #   3. a repository its host serves to anyone: an anonymous HTTPS read of its ref
  #      advertisement succeeds, with no adapter (`Apiary.Harnesses.PublicGit`): the
  #      source is public;
  #   4. a source a grant of the instance's organisation covers fails `not_allowed`;
  #   5. a `ref` that is a full commit id (40 or 64 lower-case hex digits): no link, and
  #      the source is not read; once the walk has no public request left, such a source
  #      passes here with no probe of rule 3. A module that rule 3 passed is then pinned
  #      at its `ref`, with no read; a base that rule 3 passed has to be read for its
  #      stack, so it fails `invalid` with the rule `calls`;
  #   6. any other source fails, one no grant covers or one only other organisations'
  #      grants cover: `not_covered` where the host of rule 3 answered `401`, `403` or
  #      `404`, a repository that is private or missing; else by why the read of rule 3
  #      failed: `host_not_allowed` for a host that resolves to an address that is not
  #      public, `source_unreachable` for one not reached in time, tried again as an
  #      adapter that does not answer is, `rate_limited` for a host that answered `429`,
  #      not tried again, `too_large`, and `fetch_failed` for a host that did not serve
  #      a git repository.
  #
  # The run learns nothing of another organisation's grants; only a grant of the
  # instance's organisation shows, as `not_allowed`. A source with a full commit id and no
  # link has its `ref` as its pin, so its host is in the run's `stack_hosts`, and qory
  # fetches it with no credential: a private one fails when qory composes the harness.
  # Such a base's `qory-stack.yaml` is not followed, so its modules' sources are not
  # checked, pinned or linked.
  #
  # A public source is read from its host, with no credential and no adapter
  # (`Apiary.Harnesses.PublicGit`), by the rules of a linked source: its version pinned,
  # its base's `qory-stack.yaml` followed, its modules' sources checked, and the level its
  # workflows declare read. A later read of it that fails fails as rule 6 has it. It is no
  # link: it counts toward no limit of links, and the run gets no credential for it. Its
  # pin puts its host in the run's `stack_hosts`, and qory fetches it with no credential.
  #
  # Then the base is read through its link, or as public, at its `ref`:
  # `<path>/qory-stack.yaml` for a `path`; the root's harness file's `exports` and the
  # export's `qory-stack.yaml` for a `stack`; and for the root, its `qory-stack.yaml`. As
  # qory reads a base, a folder without `qory-stack.yaml` fails `invalid`: the harness
  # section of the root's harness file is no stack. A base of the target's file with
  # `path` and no `git` is read the same way in the target, at `target_version`. Every
  # other remote source's repository has its root `harness.yaml` read once, at its `ref`,
  # for its version. Each later read of a repository is at the version the first
  # returned, its pin.
  #
  # The links: one per grant, with the resources the walk resolved under it, read only,
  # each resource's `path` where the adapter's result has one, and the sources the walk
  # reads through each resource (`git`, `ref`, `path`, `stack`, `module`), and whether the
  # link is through an assignment: a grant of another organisation than the run's. Each
  # link is one harness credential entry of the run, and a link through an assignment one
  # per resource (`entries/1`, `Apiary.Runs.RunCredentials.form_harness/2`). More than
  # `max_links/0` (5) entries fail `too_many`. A run's 6 model keys, its registry, work and
  # push credentials and 5 entries are 14 of the 16 credentials of a run configuration.
  #
  # Three more checks of a linked source:
  #
  #   * in a run's walk (`run/2`), not a save's (`pin_base/3`): under an assignment whose
  #     adapter's credential does not reach only the resources of a call (a
  #     `credential_scope` other than `resource`: `grant`, or none said since the adapter
  #     started), the run gets no read token: a source its host serves to anyone is read
  #     as public, and any other fails `assigned_without_token`;
  #   * where the adapter's result has a `path`, the paths of its credential items for
  #     the address's host, filled with that path, must cover the requests qory sends to
  #     fetch the address as written; the run's proxy sets the token only on those,
  #     matched with case. A source whose requests those paths cover only with another
  #     letter case fails `source_case`, and one they do not cover at all, such as a
  #     repository renamed or moved since the address was written, fails `source_moved`,
  #     each with the address the token would cover;
  #   * in a run's walk, not a save's, once its pins are complete: a run's harness entry
  #     keeps only the items whose hosts are all in the run's `stack_hosts`, the hosts of
  #     its pins, so a source that only a dropped item covers fails `integration_hosts`,
  #     with its host (`kept_items!/0`).
  #
  # A public source, read with no token, has none of the last two checks.
  #
  # ## The access level
  #
  # What the run may do on its target: `:read`, `:write_no_push` (a writable checkout that
  # has no push credential) or `:write`, with `:read` < `:write_no_push` < `:write`. The
  # walk never raises a level. Whichever harness applies, it is the lower of two levels:
  #
  #   * declared: `workflows.<workflow>.access`, read for the run's workflow
  #     (`Apiary.Harnesses.Reader.workflow_access/2`), of the base's `qory-stack.yaml`
  #     for a section with `extends`, and of the section's `workflows` for one without.
  #     A value other than `write` and `write-no-push`, an absent key, an absent
  #     `workflows` entry, and a base that is not read, one with no link that is not
  #     public, declare `:read`. A public base has no link, is read, and its value counts;
  #   * recorded: the access level of the stack row with the run's workflow
  #     (`Apiary.Stacks.recorded_access/3`). Nil lowers nothing.
  #
  # The walk also records the level that the same stack file declares for each workflow
  # it lists, `workflow_levels`, by the same rule and unlowered by the recorded level. A
  # run of a stage whose workflows share one run takes the level of its other workflows
  # from it (`Apiary.Stages.run_access/3`). A base that is not read records none.
  #
  # ## The workflows that do not judge
  #
  # The names of the workflows whose entry has `judges: false` in the same `workflows`,
  # of the base's `qory-stack.yaml` or of a section without `extends`, `non_judging`
  # (`Apiary.Harnesses.Reader.non_judging/1`): `[]` where none sets it, nil for a section
  # whose base is not read. A run or session of such a workflow outside a loop that
  # pushes no verdict goes on to the stage's next entry, where a later entry runs
  # (`Apiary.Stages.Runner`).
  #
  # ## The plan type
  #
  # `workflows.<workflow>.plan` of the same stack file, read beside the declared level
  # (`Apiary.Harnesses.Reader.workflow_plan/2`): the artifact type of the run's plan, nil
  # for none, for an invalid value and for a section whose base is not read. The output
  # list (`Apiary.OutputVersions`) takes the text of each change from the plan of that type.
  #
  # ## The tiers
  #
  # `workflows.<name>.tier` of each workflow of the same stack file, `workflow_tiers`
  # (`Apiary.Harnesses.Reader.workflow_tiers/1`): `%{}` where none sets one and for a
  # section whose base is not read. A claim runs each session on its workflow's tier
  # (`Apiary.Dispatches.RunSettings`).
  #
  # ## Limits
  #
  # At most 60 seconds, 24 calls to adapters and 24 requests to public repositories'
  # hosts per walk, counted apart, so a harness's public sources do not take the calls of
  # its links; a request has at most 10 seconds. A call that times out or reaches no one,
  # or a walk out of time, is `{:retry, failure}`, for the job to try again. A refusal is
  # final: `grant_unknown`, `resource_not_covered` and `resource_not_public` fail
  # `not_covered`; `version_not_found` and `document_not_text` fail `invalid`; any other
  # failure of a call fails `adapter_failed`, with the call's failure.
  #
  # ## What a failure shows
  #
  # The source as `Apiary.Stacks.Document.shown/1` writes it, with no user name, password
  # or query; nil for the choice's document and for every source of a hidden harness.
  # The target's address shows for a failure of the target's file. The rule of a hidden
  # harness has no path, ref or stack name.
  #
  # The module reference leaves out this module of the `factory` feature.
  @moduledoc false

  use Gettext, backend: ApiaryWeb.Gettext

  import Ecto.Query

  alias Apiary.{Edition, Harnesses, Repo, Stacks}
  alias Apiary.Adapters.{CallFailure, Calls, CallWire, Collection, Connection, Grant, Grants}
  alias Apiary.Harnesses.{PublicGit, Reader}
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.{Organisation, Workspace}
  alias Apiary.Runs.RunCredentials
  alias Apiary.Stacks.{Document, Resolution}

  @time_limit 60_000
  @max_calls 24
  # The most bytes of a document as stored (`run_harnesses_document_check`).
  @max_document 65_536
  @max_links 5
  @call_total 10_000
  @head "HEAD"
  @stack_file "qory-stack.yaml"
  @failures [
    # Nothing fails `no_harness`: the Qory harness applies last. Stored rows of earlier
    # walks have the code, and the run's page shows it.
    :no_harness,
    :invalid,
    :not_covered,
    :not_allowed,
    :scp_form,
    :credential_in_address,
    :too_many,
    # An assigned private source whose adapter's credential does not reach only the
    # resources of a call (a `credential_scope` other than `resource`): a run gets no
    # read token for it.
    :assigned_without_token,
    # A linked source whose address differs from the path its adapter resolved only in
    # letter case.
    :source_case,
    # A linked source whose address differs from the path its adapter resolved otherwise:
    # the resource's current path on its system.
    :source_moved,
    # Only a run's walk fails this one, once its pins are complete: a linked source that
    # only a credential item the run's harness entry drops would let the run fetch.
    :integration_hosts,
    :adapter_unavailable,
    :adapter_failed,
    :walk_error,
    :too_large,
    :source_unreachable,
    :host_not_allowed,
    :rate_limited,
    :fetch_failed,
    # Only a claim fails these two, for the Qory harness or the built-in one, whose `ref`
    # it reads live (`Apiary.Dispatches.Handover`): a ref the repository does not have,
    # and a read that failed.
    :ref_missing,
    :harness_unreadable,
    # Only a claim fails these two (`Apiary.Dispatches.Handover`): a source assigned to the
    # run's organisation on a gateway that Qory Apiary does not provide, and harness
    # entries that do not fit the run configuration (`Apiary.Runs.RunCredentials`).
    :assigned_gateway,
    :harness_entries,
    # Only the queue fails these four, for a run with no workflow
    # (`Apiary.Harnesses.WalkJob.queue/2`, `Apiary.Stacks.workflow_or_cause/2`).
    :many_stacks,
    :no_stage_run,
    :no_process,
    :no_first_workflow
  ]

  # The form `<user>@<host>:<path>`: no scheme, a user, a host, a colon.
  @scp ~r/\A[^\/:@\s]+@[^\/:@\s]+:/
  @commit ~r/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/

  @typedoc """
  What a walk reads: the run's organisation, workspace, target and workflow, its work
  item, whose ticket's collection is the target's first (absent or nil for none), and
  `stage_run?`, true where the workflow is the one of the run's stage entry. Absent is
  false.
  """
  @type input :: %{
          required(:organisation) => Organisation.t(),
          required(:workspace) => Workspace.t(),
          required(:target) => Apiary.Lingo.Domain.target() | nil,
          required(:workflow) => String.t(),
          optional(:work_item) => Apiary.WorkItems.WorkItem.t() | nil,
          optional(:stage_run?) => boolean
        }

  @typedoc """
  A walk that resolved. A walk of a choice's row has `ref_kind`: whether the `ref` of the
  document's base is a branch, a tag or a commit (`Apiary.Stacks.Resolution`).
  """
  @type walked :: %{
          optional(:ref_kind) => :branch | :tag | :commit | nil,
          required(:origin) => :file | :setting,
          required(:access_level) => :read | :write_no_push | :write,
          required(:target_version) => String.t() | nil,
          required(:document) => map | nil,
          required(:stack_id) => Ecto.UUID.t() | nil,
          required(:owner_organisation_id) => Ecto.UUID.t() | nil,
          required(:harness_hidden) => boolean,
          required(:plan_type) => String.t() | nil,
          required(:workflow_levels) => %{String.t() => :read | :write_no_push | :write},
          required(:workflow_tiers) => %{String.t() => String.t()},
          required(:non_judging) => [String.t()] | nil,
          required(:pins) => [map],
          required(:harness_links) => [map]
        }

  @typedoc """
  A walk that failed: the code, the source as shown (nil for none or hidden), the rule an
  `invalid` source breaks, the adapter's name and id for a call, and the call's failure.
  An `adapter_unavailable` or `source_unreachable` failure has no call failure, so a run
  records none, and has `call_cause`: `:timeout` or `:unreachable`, the call's cause, or
  `:late` for a walk out of time. A failed read of a public repository (`too_large`,
  `source_unreachable`, `host_not_allowed`, `rate_limited` and `fetch_failed`) has the
  rule `fetch`, with the host and port of the hop that failed, a redirect's target where
  one led there, and, for `source_unreachable`, the seconds it had.
  """
  @type failure :: %{
          required(:failure) => atom,
          required(:source) => String.t() | nil,
          required(:rule) => map | nil,
          required(:adapter) => String.t() | nil,
          required(:adapter_id) => Ecto.UUID.t() | nil,
          required(:call_failure) => CallFailure.t() | nil,
          optional(:call_cause) => :timeout | :unreachable | :late
        }

  @doc false
  # failures/0 is the codes a walk fails with.
  @spec failures() :: [atom]
  def failures, do: @failures

  @doc false
  # max_links/0 is the most links a run reads its harness sources through.
  @spec max_links() :: pos_integer
  def max_links, do: @max_links

  @doc false
  # max_calls/0 is the most calls to adapters one walk makes, and the most requests to
  # public repositories' hosts.
  @spec max_calls() :: pos_integer
  def max_calls, do: @max_calls

  @doc false
  # run/2 walks `input`'s harness (the moduledoc). `opts`: `time_limit`, `max_calls`,
  # `max_public_calls`, and `call_opts`, merged into each call's options. `{:ok, walked}`,
  # `{:failed, failure}`, or `{:retry, failure}` for a call that timed out or reached no
  # one.
  @spec run(input, keyword) :: {:ok, walked} | {:failed, failure} | {:retry, failure}
  def run(%{} = input, opts \\ []),
    do: within(Keyword.put(opts, :run, true), input.workflow, fn -> walk(input) end)

  @doc false
  # pin_base/3 is the commit `base`, a harness source `%{"git", "ref"}`, with `path` or
  # `stack` for a stack of it, is at for `organisation`: its sources walked as a run's
  # walk walks a choice's document that extends it (the moduledoc), with the same `opts`.
  # The commit is the version of the repository the walk records in the run's pins.
  # `{:ok, commit}`, `{:failed, failure}`, or `{:retry, failure}` for a call that timed
  # out or reached no one. A version that is no full commit id fails `invalid`.
  @spec pin_base(Organisation.t(), map, keyword) ::
          {:ok, String.t()} | {:failed, failure} | {:retry, failure}
  def pin_base(%Organisation{} = organisation, %{"git" => git, "ref" => ref} = base, opts \\ []) do
    within(opts, "", fn ->
      sources(%{"extends" => base}, organisation, nil)

      at = Map.get(get(:pins), {git, ref})
      if commit?(at), do: at, else: fail(:invalid, Document.shown(git), rule("version", ref: ref))
    end)
  end

  @doc false
  # base_commit/3 is the commit the branch of `base`, a harness source `%{"git", "ref"}`,
  # is at for `organisation`, read as `pin_base/3` reads it, with the same `opts` and
  # results, and none of the base's files checked.
  @spec base_commit(Organisation.t(), map, keyword) ::
          {:ok, String.t()} | {:failed, failure} | {:retry, failure}
  def base_commit(
        %Organisation{} = organisation,
        %{"git" => git, "ref" => ref} = base,
        opts \\ []
      ) do
    within(opts, "", fn ->
      [{source, location} | _] = base |> remote(:base, nil) |> authorise(organisation)
      pin(source, location)

      at = Map.get(get(:pins), {git, ref})
      if commit?(at), do: at, else: fail(:invalid, Document.shown(git), rule("version", ref: ref))
    end)
  end

  # `fun` with the walk's state, for a run of `workflow`: `{:ok, result}`, or the failure
  # it threw.
  defp within(opts, workflow, fun) do
    time_limit = Keyword.get(opts, :time_limit, @time_limit)

    Process.put(__MODULE__, %{
      deadline: now() + time_limit,
      time_limit: time_limit,
      calls: Keyword.get(opts, :max_calls, @max_calls),
      public_calls: Keyword.get(opts, :max_public_calls, @max_calls),
      call_opts: Keyword.get(opts, :call_opts, []),
      run: Keyword.get(opts, :run, false),
      hidden: false,
      label: nil,
      workflow: workflow,
      declared: :read,
      levels: %{},
      tiers: %{},
      non_judging: nil,
      plan_type: nil,
      pins: %{},
      links: %{}
    })

    try do
      {:ok, PublicGit.session(&public_budget/0, fun)}
    catch
      {__MODULE__, :retry, failure} -> {:retry, failure}
      {__MODULE__, :failed, failure} -> {:failed, failure}
    after
      Process.delete(__MODULE__)
    end
  end

  # The target's harness file first, under every choice; else the choice, read after it.
  defp walk(input) do
    by_target(input, fn version ->
      case Stacks.chosen_for(input.organisation, input.workspace, input.target, input.workflow) do
        {:chosen, %Resolution{} = resolution} -> document(input, resolution, version)
        :none -> qory(input, version)
      end
    end)
  end

  # The target's harness file, else `otherwise` with the version the read of the target
  # returned, nil for none.
  defp by_target(input, otherwise) do
    case target(input) do
      {version, {:file, section, target}} ->
        sources(section, input.organisation, target)

        walked(%{
          origin: :file,
          access_level: access_level(input),
          target_version: version,
          document: nil,
          stack_id: nil,
          owner_organisation_id: input.organisation.id
        })

      {version, :absent} ->
        put(:label, nil)
        otherwise.(version)
    end
  end

  defp walked(fields) do
    if get(:run), do: kept_items!()
    state = Process.get(__MODULE__)

    Map.merge(fields, %{
      harness_hidden: state.hidden,
      plan_type: state.plan_type,
      workflow_levels: state.levels,
      workflow_tiers: state.tiers,
      non_judging: state.non_judging,
      pins:
        state.pins
        |> Enum.sort()
        |> Enum.map(fn {{git, ref}, at} -> %{"git" => git, "ref" => ref, "at" => at} end),
      harness_links: state.links |> Map.values() |> Enum.sort_by(& &1["grant_id"])
    })
  end

  # A run's walk, once its pins are complete: a linked source fails `integration_hosts`,
  # with its host unless the harness is hidden, where the adapter's credential items for
  # its host cover its fetch requests (`same_path!/4`), but the items a run's harness entry
  # keeps, those whose hosts are all in the run's `stack_hosts`
  # (`Apiary.Runs.RunCredentials.harness_items/2`), do not: the run would get no token for
  # it. A save's walk has no run's stack hosts, so it has no such check.
  defp kept_items! do
    stack_hosts =
      :pins
      |> get()
      |> Enum.map(fn {{git, _ref}, _at} -> %{"git" => git} end)
      |> Apiary.Policy.ComposedConfiguration.stack_hosts()

    for link <- Map.values(get(:links)),
        %Node{source_apply: [_ | _] = items} <- [Repo.get(Node, link["adapter_id"])],
        {ref, sources} <- link["sources"] || %{},
        %{"git" => git} <- sources do
      host = Apiary.Policy.ComposedConfiguration.source_host(git)
      path = (link["paths"] || %{})[ref]
      for_host = Enum.filter(items, &(host in &1["hosts"]))
      kept = Enum.filter(RunCredentials.harness_items(items, stack_hosts), &(&1 in for_host))

      if for_host != [] and fetchable?(for_host, path, git) and not fetchable?(kept, path, git) do
        values = if get(:hidden), do: [], else: [host: host]
        fail(:integration_hosts, Document.shown(git), rule("integration_hosts", values))
      end
    end

    :ok
  end

  # Whether the credential items `items` of one host, for a resource at `path`, nil for
  # none, give a token for the fetch requests of the address `git`: an item with no paths,
  # a resource with no path or a path the templates refuse covers the whole host
  # (`covered_paths/2`).
  defp fetchable?([], _path, _git), do: false
  defp fetchable?(_items, nil, _git), do: true

  defp fetchable?(items, path, git) do
    written = "/" <> String.trim(URI.parse(git).path || "", "/")

    case covered_paths(items, path) do
      nil ->
        true

      {patterns, _templates} ->
        covers?(patterns, [written <> "/info/refs", written <> "/git-upload-pack"], & &1)
    end
  end

  # The document of the choice's row that `resolution` has.
  defp document(input, %Resolution{} = resolution, version) do
    put(:hidden, resolution.harness_hidden)

    # One read: a second read of a document near the reader's budget could refuse what
    # the first took.
    section =
      case Document.check(resolution.harness) do
        {:ok, section} -> section |> at_version(resolution.ref) |> at_qory(resolution.qory)
        {:error, {message, values}} -> fail(:invalid, nil, message(message, values))
      end

    if stored_bytes(section) > @max_document,
      do: fail(:invalid, nil, rule("size", n: @max_document))

    sources(section, input.organisation, nil)

    walked(%{
      origin: :setting,
      access_level: access_level(input),
      target_version: version,
      document: section,
      stack_id: resolution.stack_id,
      ref_kind: resolution.ref_kind,
      owner_organisation_id: resolution.owner
    })
  end

  # `section` with its base's `ref` replaced by the row's version's `ref`; as it is for
  # none, or for a section whose base has no `git`.
  defp at_version(section, nil), do: section

  defp at_version(%{"extends" => %{"git" => _git} = base} = section, ref) when is_binary(ref),
    do: %{section | "extends" => %{base | "ref" => ref}}

  defp at_version(section, _ref), do: section

  # `section` of a row of the Qory harness's choice with its base at the address the
  # instance sets now (`Apiary.Harnesses.Qory.git/0`), whatever address the row was saved
  # with; any other section as it is.
  defp at_qory(%{"extends" => %{"git" => _git} = base} = section, true),
    do: %{section | "extends" => %{base | "git" => Apiary.Harnesses.Qory.git()}}

  defp at_qory(section, _qory), do: section

  # The Qory harness of the workspace's type at the workspace's stack
  # (`Apiary.Organisations.Workspace.qory_stack/1`), for a run with no choice, after the
  # target's harness file read at `version`, nil for none.
  defp qory(input, version) do
    definition = input.workspace |> Domain.for_workspace() |> Domain.definition()
    base = Map.put(definition.harness, "stack", Workspace.qory_stack(input.workspace))
    section = %{"extends" => base}
    sources(section, input.organisation, nil)

    walked(%{
      origin: :setting,
      access_level: access_level(input),
      target_version: version,
      document: section,
      stack_id: nil,
      owner_organisation_id: nil
    })
  end

  # The run's access level, once the sources are walked (the moduledoc).
  defp access_level(input) do
    recorded = Stacks.recorded_access(input.workspace, input.target, recorded_for(input))
    lower(get(:declared), recorded)
  end

  # The run, as `Apiary.Stacks.recorded_access/3` takes it.
  defp recorded_for(%{stage_run?: true, workflow: workflow}), do: {:stage, workflow}
  defp recorded_for(%{workflow: workflow}), do: workflow

  # The lower of the declared level and the recorded one, nil for none recorded. The
  # recorded level is `:read` or `:write` (`Apiary.Stacks.Stack`).
  defp lower(declared, nil), do: declared
  defp lower(:read, _recorded), do: :read
  defp lower(_declared, :read), do: :read
  defp lower(declared, _write), do: declared

  # The bytes of `section` as the row stores it, JSON in Postgres' text form, which has
  # more spaces than the YAML it came from may have.
  defp stored_bytes(section) do
    %{rows: [[bytes]]} = Repo.query!("SELECT octet_length($1::jsonb::text)", [section])
    bytes
  end

  ## The target

  # `{target_version, :absent | {:file, section, location}}`.
  defp target(%{workspace: workspace, organisation: organisation, target: %{} = target} = input) do
    with true <- Domain.harness_file?(workspace),
         {%Collection{} = collection, %Node{} = adapter} <- collection(input, target) do
      location = target_location(organisation, collection, adapter)
      {version, found} = harness_file(location, @head)

      case found do
        nil ->
          {version, :absent}

        {file, content} ->
          case Reader.harness(content) do
            {:ok, %{"extends" => _base} = section} ->
              {version, {:file, section, Map.put(location, :version, version)}}

            # Hooks run only in a harness file that extends a stack, so a section with hooks
            # and no base fails, also one that lists modules.
            {:ok, %{"hooks" => hooks}} when hooks not in [nil, [], %{}] ->
              fail(:invalid, {:shown, location.label}, rule("hooks_without_extends", file: file))

            # A section that defines a stack, with no base.
            {:ok, %{"modules" => [_ | _]} = section} ->
              {version, {:file, section, Map.put(location, :version, version)}}

            {:ok, _no_base} ->
              {version, :absent}

            :none ->
              {version, :absent}

            {:error, reason} ->
              fail(:invalid, {:shown, location.label}, yaml(file, reason))
          end
      end
    else
      _none -> {nil, :absent}
    end
  end

  defp target(_input), do: {nil, :absent}

  # The collection of `workspace` that the run's work entry takes for `target`
  # (`Apiary.Runs.RunCredentials.target_collection/4`), with the work item's ticket's
  # collection first, and its adapter; nil for none, for one that ended, whose
  # connection is not connected or whose adapter has no `call_url`, from which no file
  # can be read, and for a target without an address, which has no file to read.
  defp collection(_input, %{system: nil, path: nil}), do: nil

  defp collection(%{workspace: %Workspace{} = workspace} = input, target) do
    work_item = Map.get(input, :work_item)

    case RunCredentials.target_collection(
           workspace.organisation_id,
           workspace.id,
           work_item,
           target
         ) do
      {%Collection{ended_at: nil} = collection, %Connection{state: :connected},
       %Node{call_url: url} = adapter}
      when is_binary(url) ->
        {collection, adapter}

      _none ->
        nil
    end
  end

  # The target's resource under a grant of the run's organisation, else `not_covered`.
  defp target_location(organisation, collection, adapter) do
    label = Document.shown(collection.url)
    shown = {:shown, label}
    put(:label, shown)

    unless CallWire.address?(collection.url), do: fail(:not_covered, shown)

    case resolve_at(adapter, [collection.url]) do
      [%{grant_ref: grant_ref, resource_ref: resource_ref}] ->
        if Grants.live_for_organisation(adapter.id, grant_ref, organisation.id),
          do: location(adapter, grant_ref, resource_ref, label, [], shown),
          else: fail(:not_covered, shown)

      _not_covered ->
        fail(:not_covered, shown)
    end
  end

  defp location(adapter, grant_ref, resource_ref, label, prefix, source) do
    %{
      adapter: adapter,
      grant_ref: grant_ref,
      resource_ref: resource_ref,
      label: label,
      prefix: prefix,
      source: source
    }
  end

  ## The sources

  # Level 1, the section's base and its modules' sources, then level 2, the git sources
  # of the modules the base lists. `target` is the target's location for a file's
  # section, nil for a setting's. A section without `extends` defines a stack: it
  # declares the run's level in its `workflows`, and has no level 2.
  defp sources(section, organisation, target) do
    base = Map.get(section, "extends")
    modules = module_sources(section)

    based =
      case Map.fetch(section, "extends") do
        {:ok, base} ->
          remote(base, :base, target)

        :error ->
          workflows = section_workflows(section)
          put(:declared, Reader.workflow_access(workflows, get(:workflow)))
          put(:levels, Reader.workflow_levels(workflows))
          put(:tiers, Reader.workflow_tiers(workflows))
          put(:non_judging, Reader.non_judging(workflows))
          put(:plan_type, Reader.workflow_plan(workflows, get(:workflow)))
          []
      end

    remote = based ++ Enum.flat_map(modules, &remote(&1, :module, target))
    allowed = authorise(remote, organisation)

    {{listed, folder}, listed_by} =
      case {base, allowed} do
        # A base with no link that is not public is pinned at its commit and not read:
        # the walk does not follow its `qory-stack.yaml`, so its modules are neither
        # checked nor pinned. A public base is read below, from its host.
        {%{"git" => _git}, [{_source, %{adapter: nil}} | _]} ->
          put_pin(base["git"], base["ref"], base["ref"])
          {{[], []}, nil}

        {%{"git" => _git}, [{_source, base_location} | _]} ->
          {base_modules(base, base_location, base["ref"]), base_location.source}

        {%{"path" => path} = base, _allowed} when is_binary(path) ->
          location = %{target | prefix: inside!(path, target)}
          {base_modules(base, location, target_version(target)), location.source}

        _none ->
          {{[], []}, nil}
      end

    for {source, location} <- tl_or_all(base, allowed), do: pin(source, location)

    # A local module of the base's stack is read from the stack file's folder, so only a
    # path that leaves the base's repository from there is refused.
    for %{"path" => path} = module <- listed, is_binary(path), not is_map_key(module, "git") do
      if refusal = path_refusal(path, folder), do: fail(:invalid, listed_by, refusal)
    end

    second = Enum.flat_map(listed, &remote(&1, :module, nil))
    for {source, location} <- authorise(second, organisation), do: pin(source, location)
  end

  defp module_sources(section) do
    case Map.get(section, "modules") do
      modules when is_list(modules) -> for %{"source" => %{} = source} <- modules, do: source
      _none -> []
    end
  end

  defp section_workflows(%{"workflows" => %{} = workflows}), do: workflows
  defp section_workflows(_section), do: %{}

  # The allowed sources other than a remote base, which `base_modules/3` read and pinned.
  defp tl_or_all(%{"git" => _git}, [_base | rest]), do: rest
  defp tl_or_all(_base, allowed), do: allowed

  defp target_version(%{version: version}), do: version

  # `[source]` for a remote source, checked; `[]` for a local one, checked where it is a
  # file's, or a module's source that is neither; `invalid` for a base that is neither.
  defp remote(%{"git" => _git} = source, kind, _target) do
    check!(source, kind)
    [source]
  end

  defp remote(%{"stack" => name} = base, :base, target)
       when is_binary(name) and not is_map_key(base, "path") do
    fail(
      :invalid,
      label(target),
      message(Document.rule_message(:base_export), name: name)
    )
  end

  defp remote(%{"path" => path}, _kind, %{} = target) when is_binary(path) do
    inside!(path, target)
    []
  end

  defp remote(base, :base, target) when is_map(base) do
    case Document.source_error(base, :base) do
      {message, values} -> fail(:invalid, label(target), message(message, values))
      nil -> []
    end
  end

  defp remote(_base, :base, target), do: fail(:invalid, label(target), rule("extends"))

  defp remote(_source, :module, _target), do: []

  defp label(nil), do: nil
  defp label(%{label: label}), do: {:shown, label}

  # The checks of a remote source before any call (the moduledoc).
  defp check!(%{"git" => git} = source, kind) do
    shown = if is_binary(git), do: Document.shown(git), else: nil

    cond do
      is_binary(git) and Regex.match?(@scp, git) and not String.contains?(git, "://") ->
        fail(:scp_form, shown)

      is_binary(git) and Document.user_information?(git) ->
        fail(:credential_in_address, shown)

      error = Document.source_error(source, kind) ->
        {message, values} = error
        fail(:invalid, shown, message(message, values))

      is_binary(git) and String.contains?(host(git), "%") ->
        fail(:invalid, shown, rule("host_encoded"))

      not CallWire.address?(git) ->
        fail(
          :invalid,
          shown,
          message(Document.rule_message(:address_form), source: shown)
        )

      not CallWire.version_ref?(source["ref"]) ->
        fail(:invalid, shown, rule("ref", ref: source["ref"]))

      local_host?(git) ->
        fail(:invalid, shown, rule("host"))

      refusal = is_binary(source["path"]) && path_refusal(source["path"]) ->
        fail(:invalid, shown, refusal)

      true ->
        :ok
    end
  end

  # The host of `git` as written, percent-encodings kept; "" for none.
  defp host(git), do: git |> URI.parse() |> Map.get(:host) |> to_string()

  # A host that is an IP address in any notation, such as `[::1]`, `127.0.0.1`, `127.1`
  # or `0x7f.1`, or a local name, with or without final dots, such as `localhost.`.
  # A host with a percent-encoding never gets here: decoded, a fullwidth letter or digit
  # can map to `localhost` or `127.0.0.1`.
  defp local_host?(git) do
    host = git |> host() |> String.downcase() |> String.trim_trailing(".")
    bare = host |> String.trim_leading("[") |> String.trim_trailing("]")

    match?({:ok, _address}, :inet.parse_address(String.to_charlist(bare))) or
      Regex.match?(~r/\A(?:0x[0-9a-f]*|[0-9]+)(?:\.(?:0x[0-9a-f]*|[0-9]+))*\.?\z/, host) or
      host == "localhost" or String.ends_with?(host, ".localhost") or host == ""
  end

  # The parts of `path` inside its source, `..` taken back; `:form` for a path with a
  # `\` or a `%`, and `:leaves` for one that is absolute or leads out with `..`.
  defp parts(path) when is_binary(path) do
    cond do
      String.contains?(path, ["\\", "%"]) -> :form
      String.starts_with?(path, "/") -> :leaves
      true -> inside(path)
    end
  end

  defp inside(path) do
    path
    |> String.split("/")
    |> Enum.reduce_while([], fn
      part, parts when part in ["", "."] -> {:cont, parts}
      "..", [] -> {:halt, :leaves}
      "..", [_part | parts] -> {:cont, parts}
      part, parts -> {:cont, [part | parts]}
    end)
    |> case do
      :leaves -> :leaves
      parts -> Enum.reverse(parts)
    end
  end

  # The rule `path` breaks, read from the folder `folder` of its source, nil for a path
  # that stays inside its source.
  defp path_refusal(path, folder \\ []) do
    refused =
      case parts(path) do
        # `..` that leaves the folder may stay in the repository; an absolute path never.
        :leaves when folder != [] ->
          if String.starts_with?(path, "/"),
            do: :leaves,
            else: inside(Enum.join(folder ++ [path], "/"))

        parts ->
          parts
      end

    case refused do
      :form -> rule("path_form", path: path)
      :leaves -> rule("path", path: path)
      _parts -> nil
    end
  end

  # The parts of a local `path` of the target's file, which must stay in the target.
  defp inside!(path, target) do
    case parts(path) do
      parts when is_list(parts) -> parts
      _refused -> fail(:invalid, label(target), path_refusal(path))
    end
  end

  ## Resolving and the rule

  # Each source with its link, by the rule (the moduledoc), in order.
  defp authorise([], _organisation), do: []

  defp authorise(sources, %Organisation{id: organisation_id}) do
    covered = resolve(sources |> Enum.map(& &1["git"]) |> Enum.uniq())
    instance = Edition.instance_organisation_id()

    allowed =
      Enum.map(sources, fn source ->
        candidates = Map.get(covered, source["git"], [])
        shown = Document.shown(source["git"])

        case allowed(candidates, organisation_id, source) do
          {adapter, grant, resource_ref, path} = candidate ->
            if without_token?(adapter, grant, organisation_id) do
              without_token(source, shown)
            else
              same_path!(source, adapter, path, shown)
              link(candidate, source, grant.organisation_id != organisation_id)
              {source, location(adapter, grant.grant_ref, resource_ref, shown, [], shown)}
            end

          nil ->
            # With no public request left, a source at a full commit id passes by rule 5
            # unprobed.
            public = PublicGit.public(source["git"])

            cond do
              # Read from its host with no adapter and no grant, so with no link; the
              # location's resource is the address.
              public == :ok ->
                {source, location(:public, nil, source["git"], shown, [], shown)}

              Enum.any?(candidates, fn {_a, grant, _r, _p} ->
                grant.organisation_id == instance
              end) ->
                fail(:not_allowed, shown)

              # No grant, or only other organisations' grants: one result for both.
              commit?(source["ref"]) ->
                {source, location(nil, nil, nil, shown, [], shown)}

              true ->
                {:error, cause, hop} = public
                public_failed(cause, hop, shown, source["ref"])
            end
        end
      end)

    if entries(get(:links)) > @max_links, do: fail(:too_many)
    allowed
  end

  @doc false
  # entries/1 is the number of harness credential entries a run gets for `links`, as the
  # walk stores them: one for a link of the run's organisation, and one for each resource
  # of a link through an assignment (`Apiary.Harnesses.entries/1`). A link stored before
  # links had `assigned` counts one.
  @spec entries(map | [map]) :: non_neg_integer
  def entries(links) when is_map(links), do: links |> Map.values() |> entries()

  def entries(links) when is_list(links) do
    Enum.reduce(links, 0, fn
      %{"assigned" => true, "resources" => resources}, n -> n + length(resources)
      _link, n -> n + 1
    end)
  end

  # The first candidate under a grant of the run's organisation, else the first under a
  # grant the rule allows; nil for none.
  defp allowed(candidates, organisation_id, source) do
    Enum.find(candidates, fn {_adapter, grant, _ref, _path} ->
      grant.organisation_id == organisation_id
    end) ||
      Enum.find(candidates, fn {_adapter, grant, _ref, _path} ->
        Harnesses.allowed?(organisation_id, grant.organisation_id, source)
      end)
  end

  # Whether a run's link through an assignment gives it no read token: the adapter's
  # credential does not reach only the resources of a call (`credential_scope` `grant`,
  # or none said since the adapter started), and the contract sends no run-credential
  # call for an assignment then. A save's walk (`pin_base/3`) gets no token, so the rule
  # is the run's alone.
  defp without_token?(%Node{credential_scope: scope}, grant, organisation_id),
    do: get(:run) and scope != :resource and grant.organisation_id != organisation_id

  # An assigned source that gives a run no read token: a repository its host serves to
  # anyone is read from its host, as a public source; any other fails
  # `assigned_without_token`, at the walk, so a run that could not fetch it never starts.
  defp without_token(source, shown) do
    case PublicGit.public(source["git"]) do
      :ok -> {source, location(:public, nil, source["git"], shown, [], shown)}
      {:error, :not_found, _hop} -> fail(:assigned_without_token, shown)
      {:error, cause, hop} -> public_failed(cause, hop, shown, source["ref"])
    end
  end

  # A linked source whose address qory could not fetch with the run's token fails. The
  # walk counts the paths of every credential item of the adapter for the address's host,
  # each `{target.path}` filled with `path`, the resource's path as the adapter resolved
  # it, current at the call; a run's walk then checks the items a run's harness entry
  # keeps (`kept_items!/0`). The run's proxy matches the paths
  # with case, and qory fetches the address as written, at `<path>/info/refs` and
  # `<path>/git-upload-pack`. Where the paths cover both requests only with another
  # letter case, `source_case`, with the address in the case of the path that covers
  # `<path>/info/refs`; where they do not cover them, `source_moved`, as for a repository
  # renamed or moved since the address was written, with the address a template makes
  # with the resource's path (`moved_path/3`). Either address keeps the written scheme,
  # host and port (`canonical`); a hidden harness's rule has none. A source passes with
  # no `path`, with no item for its host, with an item for its host that has no paths,
  # with a path the templates refuse, which the claim refuses (`harness_entries`), and
  # where no template makes an address that the paths cover.
  defp same_path!(%{"git" => git}, %Node{source_apply: [_ | _] = items}, path, shown)
       when is_binary(path) do
    host = Apiary.Policy.ComposedConfiguration.source_host(git)
    %URI{path: written} = uri = URI.parse(git)
    written = "/" <> String.trim(written || "", "/")
    requests = [written <> "/info/refs", written <> "/git-upload-pack"]

    with {patterns, templates} <-
           covered_paths(Enum.filter(items, &(host in &1["hosts"])), path),
         false <- covers?(patterns, requests, & &1) do
      lower = &String.downcase/1

      cond do
        covers?(patterns, requests, lower) ->
          refs = lower.(hd(requests))
          pattern = Enum.find(patterns, &RunCredentials.paths_meet?(lower.(&1), refs))
          path_failed(:source_case, uri, cased(written, pattern), shown)

        moved = moved_path(templates, patterns, {path, written}) ->
          path_failed(:source_moved, uri, moved, shown)

        true ->
          :ok
      end
    else
      _passes -> :ok
    end
  end

  defp same_path!(_source, _adapter, _path, _shown), do: :ok

  defp path_failed(code, uri, path, shown) do
    canonical = shown(URI.to_string(%{uri | path: path}))
    values = if get(:hidden), do: [], else: [canonical: canonical]
    fail(code, shown, rule(Atom.to_string(code), values))
  end

  # The paths that the credential items `items` of one host cover for a resource at
  # `path`, `{patterns, templates}`: every path filled, and the templates, unfilled, with
  # `{target.path}`; nil where they cover the whole host (no items, or one with no paths)
  # or the templates refuse `path`.
  defp covered_paths([], _path), do: nil

  defp covered_paths(items, path) do
    paths = Enum.map(items, &(&1["paths"] || []))

    cond do
      Enum.any?(paths, &(&1 == [])) ->
        nil

      match?({:error, _}, Apiary.Integrations.ApplyTemplates.fill(items, path)) ->
        nil

      true ->
        all = List.flatten(paths)
        templates = Enum.filter(all, &String.contains?(&1, "{target.path}"))
        {Enum.map(all, &fill(&1, path)), templates}
    end
  end

  defp fill(template, path), do: String.replace(template, "{target.path}", path)

  # Whether `patterns` cover each of `requests`, both through `case_of`.
  defp covers?(patterns, requests, case_of) do
    Enum.all?(requests, fn request ->
      Enum.any?(patterns, &RunCredentials.paths_meet?(case_of.(&1), case_of.(request)))
    end)
  end

  # `written`, each segment in the letter case of the same segment of `pattern`, which
  # covers it in another case.
  defp cased(written, pattern) do
    theirs = pattern |> String.trim_trailing("*") |> String.split("/")

    written
    |> String.split("/")
    |> Enum.with_index()
    |> Enum.map_join("/", fn {segment, i} ->
      case Enum.at(theirs, i) do
        "{}" -> segment
        other when is_binary(other) -> if(lower_eq?(other, segment), do: other, else: segment)
        nil -> segment
      end
    end)
  end

  defp lower_eq?(a, b), do: String.downcase(a) == String.downcase(b)

  # The path a template makes with the resource's path, as an address writes it: the
  # template up to the end of its `{target.path}` segment, filled with `path`, such as
  # `/acme/harness.git` from `/{target.path}.git/info/refs`. A path counts only where
  # `patterns` cover both of its fetch requests; of those, one that ends `.git` where
  # `written` does, and one that does not where it does not, if there is one. Nil for
  # none.
  defp moved_path(templates, patterns, {path, written}) do
    candidates =
      for template <- templates,
          [before, rest] = String.split(template, "{target.path}", parts: 2),
          [segment_rest | _] = String.split(rest, "/", parts: 2),
          candidate = before <> path <> segment_rest,
          not String.contains?(candidate, ["*", "{}"]),
          covers?(patterns, [candidate <> "/info/refs", candidate <> "/git-upload-pack"], & &1),
          uniq: true,
          do: candidate

    git? = String.ends_with?(written, ".git")
    Enum.find(candidates, &(String.ends_with?(&1, ".git") == git?)) || List.first(candidates)
  end

  # A full commit id, as `Apiary.Dispatches.Built` takes one: 40 lower-case hex digits
  # for SHA-1, 64 for SHA-256. A branch, a tag or a short id is none.
  defp commit?(ref), do: is_binary(ref) and Regex.match?(@commit, ref)

  # The results of `addresses` at every adapter with a `call_url` covered under a live
  # grant of a connected connection, by address: `{adapter, grant, resource_ref}`. A
  # result's `public` and `public_ref` are not read: a public repository is read from
  # its host (`Apiary.Harnesses.PublicGit`).
  defp resolve(addresses) do
    adapters =
      Repo.all(
        from a in Node,
          where: a.kind == :adapter and is_nil(a.deleted_at) and not is_nil(a.call_url),
          order_by: [asc: a.name, asc: a.id]
      )

    for adapter <- adapters,
        chunk <- Enum.chunk_every(addresses, 64),
        result <- resolve_at(adapter, chunk),
        reduce: %{} do
      covered -> covered(covered, adapter, result)
    end
  end

  defp covered(covered, adapter, %{grant_ref: grant_ref, resource_ref: resource_ref} = result) do
    case live_grant(adapter, grant_ref) do
      %Grant{} = grant ->
        candidate = {adapter, grant, resource_ref, Map.get(result, :path)}
        Map.update(covered, result.address, [candidate], &(&1 ++ [candidate]))

      nil ->
        covered
    end
  end

  defp covered(covered, _adapter, _result), do: covered

  defp resolve_at(adapter, addresses) do
    case call(adapter, &Calls.resolve(&1, addresses, &2)) do
      {:ok, results} -> results
      {:error, %CallFailure{} = failure} -> call_failed(failure, nil, nil)
    end
  end

  # The live grant of `adapter` with `grant_ref`, of a connected connection, whatever its
  # organisation; nil for none.
  defp live_grant(adapter, grant_ref) do
    Repo.one(
      from g in Grant,
        join: c in Connection,
        on: c.id == g.connection_id,
        where: g.adapter_id == ^adapter.id and g.grant_ref == ^grant_ref,
        where: is_nil(g.ended_at) and c.state == :connected
    )
  end

  # The link of `grant`, with `resource_ref` among its resources: beside each resource,
  # its path as the adapter resolved it, where it has one (`paths`), and the sources the
  # run reads through it (`sources`); `assigned`, whether the run uses the grant through
  # an assignment.
  defp link({adapter, %Grant{} = grant, resource_ref, path}, source, assigned) do
    source = Map.take(source, ~w(git ref path stack module))

    modify(:links, fn links ->
      entry =
        Map.get(links, grant.id, %{
          "grant_id" => grant.id,
          "adapter_id" => adapter.id,
          "grant_ref" => grant.grant_ref,
          "assigned" => assigned,
          "resources" => [],
          "paths" => %{},
          "sources" => %{}
        })

      entry = %{
        entry
        | "resources" => Enum.uniq(entry["resources"] ++ [resource_ref]),
          "paths" =>
            if(is_binary(path),
              do: Map.put(entry["paths"], resource_ref, path),
              else: entry["paths"]
            ),
          "sources" =>
            Map.update(entry["sources"], resource_ref, [source], &Enum.uniq(&1 ++ [source]))
      }

      Map.put(links, grant.id, entry)
    end)
  end

  ## Reading

  # The version of a remote source's repository: its pin, or its root `harness.yaml`
  # read once at its `ref`, through its link or from its host; for a source with no link
  # that is not public, its `ref`, a full commit id. So too for a public source at a full
  # commit id once the walk has no public request left (rule 5).
  defp pin(%{"git" => git, "ref" => ref}, %{adapter: nil}), do: put_pin(git, ref, ref)

  defp pin(%{"git" => git, "ref" => ref}, %{adapter: :public} = location) do
    unless Map.has_key?(get(:pins), {git, ref}) do
      case public_read(location, ["harness.yaml"], ref) do
        {:ok, _content, version} ->
          put_pin(git, ref, version)

        {:error, cause, hop} ->
          if cause == :no_calls and commit?(ref),
            do: put_pin(git, ref, ref),
            else: public_failed(cause, hop, location.source, ref)
      end
    end

    :ok
  end

  defp pin(%{"git" => git, "ref" => ref}, location) do
    unless Map.has_key?(get(:pins), {git, ref}) do
      {_content, version} = read(location, ["harness.yaml"], ref)
      put_pin(git, ref, version)
    end

    :ok
  end

  defp put_pin(git, ref, version),
    do: modify(:pins, &Map.put_new(&1, {git, ref}, version))

  # The modules the base lists, read at `location` from `at`, its source's version, and
  # the folder of the file that lists them, as parts of the path from the repository's
  # root.
  defp base_modules(base, location, at) do
    {version, modules, folder} =
      cond do
        is_binary(base["stack"]) ->
          exported(location, base["stack"], at)

        is_binary(base["path"]) and is_map_key(base, "git") ->
          stack_at(location, inside!(base["path"], nil), at)

        # A base of the target's file by `path`, read from its `path` in the target, or
        # the root of a remote source.
        true ->
          stack_at(location, [], at)
      end

    if is_binary(base["git"]), do: put_pin(base["git"], base["ref"], version)

    {for(%{"source" => %{} = source} <- modules, do: source), folder}
  end

  # The modules of the stack `name` the source at `location` exports.
  defp exported(location, name, at) do
    {version, found} = harness_file(location, at)

    exports =
      case found do
        nil ->
          fail(:invalid, location.source, rule("no_export", name: name))

        {file, content} ->
          case Reader.exports(content) do
            {:ok, exports} -> exports
            :none -> fail(:invalid, location.source, rule("no_export", name: name))
            {:error, reason} -> fail(:invalid, location.source, yaml(file, reason))
          end
      end

    unless name in exports.stacks,
      do: fail(:invalid, location.source, rule("no_export", name: name))

    path = Reader.stack_file(exports, name)

    case parts(path) do
      parts when is_list(parts) ->
        {_version, modules, folder} = stack_at(location, Enum.drop(parts, -1), version)
        {version, modules, folder}

      _refused ->
        fail(:invalid, location.source, path_refusal(path))
    end
  end

  # The modules of the `qory-stack.yaml` in the folder `parts` at `location`, and that
  # folder from the repository's root.
  defp stack_at(location, parts, at) do
    case read(location, parts ++ [@stack_file], at) do
      {nil, _version} ->
        path = Enum.join(location.prefix ++ parts ++ [@stack_file], "/")
        fail(:invalid, location.source, rule("no_stack_file", path: path))

      {content, version} ->
        {version, stack_modules(location, content), location.prefix ++ parts}
    end
  end

  # The modules of the base's stack file, and the level it declares for the run's
  # workflow.
  defp stack_modules(location, content) do
    case Reader.stack(content) do
      {:ok, %{modules: modules, workflows: workflows}} ->
        put(:declared, Reader.workflow_access(workflows, get(:workflow)))
        put(:levels, Reader.workflow_levels(workflows))
        put(:tiers, Reader.workflow_tiers(workflows))
        put(:non_judging, Reader.non_judging(workflows))
        put(:plan_type, Reader.workflow_plan(workflows, get(:workflow)))
        modules

      {:error, reason} ->
        fail(:invalid, location.source, yaml(@stack_file, reason))
    end
  end

  # `harness.yaml` at `at`, then `qory.yaml` at the version that read returned:
  # `{version, nil | {file, content}}`; both found fail `invalid`.
  defp harness_file(location, at) do
    {harness, version} = read(location, ["harness.yaml"], at)
    {qory, _version} = read(location, ["qory.yaml"], version)

    case {harness, qory} do
      {nil, nil} -> {version, nil}
      {content, nil} -> {version, {"harness.yaml", content}}
      {nil, content} -> {version, {"qory.yaml", content}}
      _both -> fail(:invalid, location.source, rule("both_files"))
    end
  end

  # The document at `parts` under the location's folder, at `at`: `{content | nil,
  # resolved_at}`. A public source's location is read from its host
  # (`Apiary.Harnesses.PublicGit`), with its address as its resource.
  defp read(%{adapter: :public} = location, parts, at) do
    case public_read(location, parts, at) do
      {:ok, content, version} -> {content, version}
      {:error, cause, hop} -> public_failed(cause, hop, location.source, at)
    end
  end

  defp read(location, parts, at) do
    path = Enum.join(location.prefix ++ parts, "/")

    request = %{
      grant_ref: location.grant_ref,
      resource_ref: location.resource_ref,
      path: path,
      at: at
    }

    case call(location.adapter, &Calls.read_document(&1, request, &2)) do
      {:ok, %{found: true, content: content, resolved_at: version}} -> {content, version}
      {:ok, %{found: false, resolved_at: version}} -> {nil, version}
      {:error, %CallFailure{} = failure} -> call_failed(failure, location, at)
    end
  end

  defp public_read(location, parts, at),
    do: PublicGit.read(location.resource_ref, at, Enum.join(location.prefix ++ parts, "/"))

  ## Calls and time

  # A call within the walk's time and calls: one more than `max_calls/0` fails `invalid`
  # with the harness's label, the target's address while its file is read or applies and
  # none for a choice's document or the Qory harness; a walk out of time is
  # `{:retry, failure}`.
  defp call(adapter, fun) do
    state = Process.get(__MODULE__)
    left = state.deadline - now()

    cond do
      state.calls <= 0 ->
        fail(:invalid, state.label, rule("calls", n: @max_calls))

      left <= 0 ->
        retry(adapter, :late)

      true ->
        put(:calls, state.calls - 1)
        total = min(left, Keyword.get(state.call_opts, :total, @call_total))
        fun.(adapter, Keyword.put(state.call_opts, :total, total))
    end
  end

  defp call_failed(%CallFailure{cause: cause} = failure, _location, _at)
       when cause in [:timeout, :unreachable],
       do: retry(%{id: failure.adapter_id, name: failure.adapter_name}, cause)

  defp call_failed(%CallFailure{cause: :refused, code: code}, %{} = location, _at)
       when code in ["grant_unknown", "resource_not_covered", "resource_not_public"],
       do: fail(:not_covered, location.source)

  # The version a read did not find is the ref it read at, `at`.
  defp call_failed(%CallFailure{cause: :refused, code: "version_not_found"}, %{} = location, at),
    do: fail(:invalid, location.source, rule("version", ref: at))

  defp call_failed(%CallFailure{cause: :refused, code: "document_not_text"}, %{} = location, _at),
    do: fail(:invalid, location.source, rule("not_text"))

  defp call_failed(%CallFailure{} = failure, location, _at) do
    throw(
      {__MODULE__, :failed,
       %{
         failure: :adapter_failed,
         source: shown(location && location.source),
         rule: nil,
         adapter: failure.adapter_name,
         adapter_id: failure.adapter_id,
         call_failure: failure
       }}
    )
  end

  # The time of a request to a public repository's host (`Apiary.Harnesses.PublicGit`),
  # counted apart from the adapters' calls: `{:error, :no_calls}` after `max_calls/0` of
  # them, `{:error, :late}` for a walk out of time.
  defp public_budget do
    state = Process.get(__MODULE__)
    left = state.deadline - now()

    cond do
      state.public_calls <= 0 ->
        {:error, :no_calls}

      left <= 0 ->
        {:error, :late}

      true ->
        put(:public_calls, state.public_calls - 1)
        {:ok, min(left, Keyword.get(state.call_opts, :total, @call_total))}
    end
  end

  # A read of a public repository, shown as `source`, that failed at the version `at`,
  # `hop` the host and port it failed at: a ref the host does not list and a file that is
  # not text break the walk's rules, as does a read with no public request left, under
  # the harness's label; a repository its host serves to no one is not covered; a host
  # not reached in time, or a walk out of time, is tried again; a host's rate limit
  # (`429`) and any other cause fail with the host and port.
  defp public_failed(:no_calls, _hop, _source, _at),
    do: fail(:invalid, get(:label), rule("calls", n: @max_calls))

  defp public_failed(:version_not_found, _hop, source, at),
    do: fail(:invalid, source, rule("version", ref: at))

  defp public_failed(:not_text, _hop, source, _at), do: fail(:invalid, source, rule("not_text"))
  defp public_failed(:not_found, _hop, source, _at), do: fail(:not_covered, source)

  defp public_failed(:late, hop, source, _at),
    do: public_retry(hop, source, :late, div(get(:time_limit), 1000))

  defp public_failed({:unreachable, seconds}, hop, source, _at),
    do: public_retry(hop, source, :unreachable, seconds)

  defp public_failed(cause, hop, source, _at) do
    code =
      case cause do
        :not_allowed -> :host_not_allowed
        :rate_limited -> :rate_limited
        :too_large -> :too_large
        _failed -> :fetch_failed
      end

    fail(code, source, fetch_rule(hop, nil))
  end

  defp public_retry(hop, source, cause, seconds) do
    throw(
      {__MODULE__, :retry,
       %{
         failure: :source_unreachable,
         source: shown(source),
         rule: fetch_rule(hop, seconds),
         adapter: nil,
         adapter_id: nil,
         call_failure: nil,
         call_cause: cause
       }}
    )
  end

  @doc false
  # fetch_rule/2 is the rule of a failed read of a public repository: the host and port
  # it failed at (`t:Apiary.Harnesses.PublicGit.hop/0`), and `seconds`, the time a request
  # had, where it got no answer. `Apiary.Stacks.Sources` reports such a read with it.
  @spec fetch_rule(PublicGit.hop(), pos_integer | nil) :: map
  def fetch_rule({host, port}, seconds) do
    values = %{"host" => host, "port" => port}
    values = if seconds, do: Map.put(values, "seconds", seconds), else: values
    %{"rule" => "fetch", "values" => values}
  end

  defp retry(%{id: id, name: name}, cause) do
    throw(
      {__MODULE__, :retry,
       %{
         failure: :adapter_unavailable,
         source: nil,
         rule: nil,
         adapter: name,
         adapter_id: id,
         call_failure: nil,
         call_cause: cause
       }}
    )
  end

  ## Failures

  defp fail(code), do: fail(code, nil, nil)
  defp fail(code, source), do: fail(code, source, nil)

  defp fail(code, source, rule) do
    throw(
      {__MODULE__, :failed,
       %{
         failure: code,
         source: shown(source),
         rule: rule,
         adapter: nil,
         adapter_id: nil,
         call_failure: nil
       }}
    )
  end

  # The source a failure shows: the target's address always, any other source only
  # while the harness is not hidden; at most 512 code points, as the row's check counts.
  defp shown({:shown, label}) when is_binary(label), do: cut(label)
  defp shown(label) when is_binary(label), do: unless(get(:hidden), do: cut(label))
  defp shown(_none), do: nil

  defp cut(label), do: label |> String.to_charlist() |> Enum.take(512) |> List.to_string()

  # A rule of the walk, by its name, which the run's page words. A hidden harness's rule
  # has no path, ref or stack name in its values.
  defp rule(name, values \\ []) do
    values = if get(:hidden), do: Keyword.drop(values, [:path, :ref, :name]), else: values
    %{"rule" => name, "values" => Map.new(values, fn {k, v} -> {to_string(k), v} end)}
  end

  # A rule of the save check, in its words. A hidden harness shows no source in it, and
  # no name, key, place or schema rule (`hidden/2`).
  defp message(message, values) do
    {message, values} = hidden(message, values)

    values =
      Map.new(values, fn
        {:source, _source} -> {"source", if(get(:hidden), do: nil, else: values[:source])}
        {key, value} -> {to_string(key), to_string(value)}
      end)

    %{"message" => message, "values" => values}
  end

  # A save check's message with a value that is part of a hidden harness, the base's
  # stack name, a key, a source's ref, or the place in the document and the rule there:
  # in words without the value, for a hidden harness.
  @hidden_values [:name, :key, :place, :rule, :ref]
  @hidden_messages %{
    Document.rule_message(:base_export) =>
      dgettext_noop(
        "errors",
        "give the base as a git source and an export: " <>
          "extends: {git: <https address>, ref: <ref>, stack: <name>}"
      ),
    Document.rule_message(:unknown_key) =>
      dgettext_noop(
        "errors",
        "may not contain one of its keys: a harness document takes name, description, " <>
          "extends, modules, bind, extensions and workflows"
      ),
    elem(Document.unreadable({:repeated_key, ""}), 0) => dgettext_noop("errors", "repeats a key"),
    elem(Document.ref_error("refs/pull/1/head"), 0) =>
      dgettext_noop(
        "errors",
        "write the ref as HEAD, a version name, refs/heads/<name>, refs/tags/<name> " <>
          "or a full version id"
      )
  }
  # The words of any other such message, the schema's among them.
  @hidden_message dgettext_noop("errors", "has a value the harness format does not take")

  defp hidden(message, values) do
    if get(:hidden) and Enum.any?(@hidden_values, &Keyword.has_key?(values, &1)),
      do:
        {Map.get(@hidden_messages, message, @hidden_message),
         Keyword.drop(values, @hidden_values)},
      else: {message, values}
  end

  # A file that the reader refuses: its name, and the save check's words for why, with a
  # hidden harness's values left out (`hidden/2`).
  defp yaml(file, reason) do
    {message, values} = Document.unreadable(reason)
    {message, values} = hidden(message, values)
    yaml_rule(file, message, values)
  end

  @doc false
  # yaml_rule/2 is the walk's `yaml` rule for `file`, which the reader refuses for
  # `reason`: the file's name, and the save check's words for why
  # (`Apiary.Stacks.Document.unreadable/1`). `Apiary.Stacks.Sources` reports a file it
  # cannot read with it.
  @spec yaml_rule(String.t(), Reader.reason()) :: map
  def yaml_rule(file, reason) do
    {message, values} = Document.unreadable(reason)
    yaml_rule(file, message, values)
  end

  defp yaml_rule(file, message, values),
    do: %{
      "rule" => "yaml",
      "values" => %{"file" => file},
      "message" => message,
      "message_values" => Map.new(values, fn {k, v} -> {to_string(k), to_string(v)} end)
    }

  defp get(key), do: Map.fetch!(Process.get(__MODULE__), key)
  defp put(key, value), do: Process.put(__MODULE__, Map.put(Process.get(__MODULE__), key, value))
  defp modify(key, fun), do: put(key, fun.(get(key)))

  defp now, do: System.monotonic_time(:millisecond)
end
