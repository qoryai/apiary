defmodule Apiary.Runs.Registration do
  @moduledoc """
  A run's registration: how a run starts on the server, and the run configuration it is
  given then and on a reload.

  `parse/1` reads the registration's body, decoded, in one of two shapes. Both have
  `version`, `run_id` and `time`, required, and `labels` and `about`, which may be left
  out. The **direct** shape adds the four members the run announces, `forager_version`,
  `contract_version`, `interval_seconds` and `events`, all required. The shape **through a
  gateway** has none of the four, which the gateway sends when it attaches the run
  (`Apiary.Runs.Attach`), and may ask for an attach window, `attach_seconds`. A body with
  any of the four is read as the direct shape, so it needs all four and no
  `attach_seconds`. Every name of the body is read here and nowhere else. A body that breaks a rule is
  `{:error, :invalid_request, detail}`, where `detail` names the member and never repeats
  a value; a member the contract does not name is refused as `"body"`:

    * `version` is 1;
    * `run_id` is a UUID as the contract writes one (`Apiary.Runs.Batch.uuid?/1`);
    * `labels`, when sent, is an object of at most 16 labels, each key 1 to 64 of `a-z`,
      `0-9`, `_`, `.` and `-`, each value a string of at most 256 bytes of UTF-8 with no
      NUL, which nothing could store; left out, the run has none;
    * `about`, when sent, keeps every rule of `about` (`Apiary.Runs.About.validate/1`);
      left out, it says nothing;
    * `time` is a date and time in UTC to the whole second, `2026-10-10T12:00:00Z`, which
      is a real one (`Apiary.Runs.Batch.time/1`); whether it is within
      `max_skew_seconds/0` of the server's clock is the caller's to ask (`fresh?/2`);
    * `forager_version` is a string that is not empty and holds no NUL, `contract_version`
      an integer from 1, `interval_seconds` an integer from 1 to 300, and `events` a list
      of strings that are not empty;
    * `attach_seconds`, in the shape through a gateway alone, is an integer from 1, which
      `attach_window/1` bounds.

  The labels never name anything but the run's target, by the workspace's domain
  (`Apiary.Lingo.Domain`); `about` never selects a policy. `interval_seconds` is kept on
  the run, which is held to it, its heartbeats' interval notwithstanding
  (`Apiary.Runs.Liveness`).

  `register/3` stores the run. First, under any key and before anything that depends on
  the key, a run id the instance gave a run itself is `{:error, :run_id_used}`: such a run
  is never registered here. Then a key `Apiary.Access` does not let post
  (`run.post_events`) is `{:error, :not_found}`. Then, when several answers apply, the
  first of these is given:

    1. a repeat: a run of this id that registered with the same bytes, under any active
       key of the node or node pool that registered it (`Apiary.Runs.Sender`), so a key
       replaced while the run waits is answered too, is given the answer it was given
       (`registration_answer_digest`, or the same run key), nothing stored or admitted
       again. Once that configuration is no longer stored (its target was deleted), the
       repeat is given the configuration in force now for its labels;
    2. a run of this id whose events retention has pruned is `{:error, :gone}`;
    3. where the run goes, by the key's node's choice of gateway as it resolves now
       (`Apiary.Gateways.resolve/1`), never by the body: a gateway's key is
       `{:error, :gateway_key}`; the shape through a gateway from a node that goes
       directly is `{:error, :node_is_direct}`, and the direct shape from a node whose
       choice is not direct `{:error, :node_uses_gateway}`; a choice that leads nowhere is
       `{:error, :no_default_gateway}`, `{:error, :gateway_not_serving}` or
       `{:error, :gateway_without_key}`;
    4. an instance beyond its node's limit (`Apiary.Nodes.admit/4`) is
       `{:error, :instance_limit}`, the refusal counted on the node;
    5. any other run of this id, registered with other bytes or by another node, or
       created by its events without a registration, is `{:error, :run_id_used}`;
    6. a managed workspace whose run configuration cannot be read
       (`Apiary.Policy.Serving.fetch/3`), or a run key that cannot be made for the
       gateway's address, is `{:error, :unavailable}`: never a run without its policy;
    7. else the run is created, `pending`, under the key, on its node and the instance the
       request claimed (`Apiary.Nodes.placement/2`), with its registration, in the
       transaction of the instance limit; a run through a gateway with the gateway, its
       run key's payload, when it was made and the end of its attach window.

  A run through a gateway is stored with the gateway's row read `FOR SHARE` first, in the
  same transaction, the way a gateway's deletion holds it (`Apiary.Gateways`): a gateway
  deleted since the choice resolved, or that may no longer serve the workspace, is
  `{:error, :gateway_not_serving}` then, and no run is stored. So a deletion either finds
  the run, or the run is refused.

  No run is stored on any refusal. Once the run is stored, the key's use is recorded and
  the run is broadcast as changed. A later event of the run is stored on the same row
  (`Apiary.Runs.Ingest`), and its `run.started` moves it to `running`; the projector never
  writes the registration's fields.

  The answer to a direct registration is the run configuration in force for the target
  the labels name: for a managed workspace the stored bytes and their digest, exactly what
  `Apiary.Policy.Serving.fetch/3` reads; for a workspace that serves none, the document of
  no policy (`Apiary.Policy.Render.no_policy_document/0`) and its digest. The digest is
  kept on the run, so a repeat is given the same answer. The answer to a registration
  through a gateway is the run key (`Apiary.Runs.RunKey`), which names the gateway, with
  its active keys, at most two, and the attach window granted; the run configuration is
  given to the gateway at the attach, never to the node that registered the run. A
  run that builds its environment image, of a workspace that serves none, is given, at
  its attach and on its reloads,
  the workspace's default policy composed for it (`Apiary.Policy.default_document/1`),
  never the document of no policy: its document has a `security_policy`.

  `fetch/3` is the reload: the run configuration in force for a run, read by its
  registration's labels, for the active keys of the node that registered it alone, or of
  the gateway that attached it and its attaching instance for a run through a gateway
  (`Apiary.Runs.Sender`). A run Qory set run variables for (`Apiary.Runs.Run`,
  `registration_variables`) is given them after the document's last member, as its
  attach was: the document is composed for the run with them
  (`Apiary.Policy.ComposedConfiguration`), and its digest is the SHA-256 of the bytes
  sent. A run whose attach composed its
  configuration (`Apiary.Policy.ComposedConfiguration`: a run given an image, kept in
  `configured_image`, or a run of a workspace whose policy sets an image) is given the
  configuration in force now composed the same way, under the composed document's
  digest, so every reload names the image the run started in; a workspace that serves no
  configuration gives `{"version":1,"image":…}` to such a run that was given no policy at
  its attach, while the workspace has never stored a run configuration, and not found to
  every other. A run that attached is reloaded with what it started in
  (`started_image_from`): the start's image at the top level for a run given it there,
  and the policy's `image` left out for every run. The rest of the policy applies at
  once.

  The run is projected from sequence 1, which its registration stands for
  (`Apiary.Runs.Run.projected_from/1`).
  """

  import Ecto.Query, warn: false

  require Logger

  alias Apiary.{Access, AccessKeys, Gateways, Nodes, PublicId, Repo, Runs}
  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Policy.{ComposedConfiguration, Render, RunConfiguration, Serving}
  alias Apiary.Organisations.Workspace
  alias Apiary.Runs.{About, Batch, Number, Run, RunKey, Sender}

  # The body's members, by the names the contract gives them.
  @version "version"
  @run_id "run_id"
  @labels "labels"
  @about "about"
  @time "time"
  @forager_version "forager_version"
  @contract_version "contract_version"
  @interval_seconds "interval_seconds"
  @events "events"
  @attach_seconds "attach_seconds"
  # The members of the direct shape alone, which a registration through a gateway leaves
  # to the attach.
  @direct [@forager_version, @contract_version, @interval_seconds, @events]
  @members [@version, @run_id, @labels, @about, @time, @attach_seconds | @direct]

  @document_version 1
  @max_labels 16
  @label_key ~r/\A[a-z0-9_.-]{1,64}\z/
  @label_value 256
  @int4 2_147_483_647
  @max_skew_seconds 300
  @whole_seconds ~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z/

  @typedoc """
  A registration's body, as `parse/1` read it: its `shape`, `:direct` or `:gateway`; the
  four members of the direct shape, nil in the gateway shape; and the attach window the
  gateway shape asked for, `attach_seconds`, nil when it asked for none.
  """
  @type t :: %__MODULE__{
          shape: :direct | :gateway,
          run_id: Ecto.UUID.t(),
          labels: %{optional(String.t()) => String.t()},
          about: map,
          time: DateTime.t(),
          forager_version: String.t() | nil,
          contract_version: pos_integer | nil,
          interval_seconds: pos_integer | nil,
          events: [String.t()] | nil,
          attach_seconds: pos_integer | nil
        }

  @enforce_keys [:run_id, :labels, :about, :time]
  defstruct [
    :run_id,
    :labels,
    :about,
    :time,
    :forager_version,
    :contract_version,
    :interval_seconds,
    :events,
    :attach_seconds,
    shape: :direct
  ]

  @typedoc """
  What the request said beside its body: `body`, its exact bytes, whose SHA-256 tells a
  repeat from another registration; `contract_version`, the revision of
  `X-Qory-Contract-Version`, which the endpoint has checked; `instance_id`, the instance
  the request claimed, as it verified it; `forager_version`, as the request's headers
  named it, nil when they did not.
  """
  @type meta :: %{
          required(:body) => binary,
          required(:contract_version) => pos_integer,
          optional(:instance_id) => String.t() | nil,
          optional(:forager_version) => String.t() | nil
        }

  @typedoc """
  The run configuration a run is given: `settings`, the document's bytes; `digest`, theirs
  (`Apiary.Policy.Render.digest/1`), for `X-Qory-Run-Configuration`; `etag`, the same
  string quoted, for `ETag`; `managed`, whether the workspace serves a run configuration,
  not the document of no policy.
  """
  @type settings :: %{settings: binary, digest: String.t(), etag: String.t(), managed: boolean}

  @doc "The most seconds a registration's `time` may be from the server's clock."
  def max_skew_seconds, do: @max_skew_seconds

  @doc "Reads a registration's decoded body: see the moduledoc for the rules."
  @spec parse(term) :: {:ok, t} | {:error, :invalid_request, String.t()}
  def parse(%{} = body) do
    with :ok <- check(Enum.all?(Map.keys(body), &(&1 in @members)), "body"),
         :ok <- check(body[@version] == @document_version, @version),
         {:ok, run_id} <- run_id(body[@run_id]),
         {:ok, labels} <- labels(body),
         {:ok, about} <- about(body),
         {:ok, time} <- time(body[@time]) do
      registration = %__MODULE__{run_id: run_id, labels: labels, about: about, time: time}

      # The shape is the holder's: any member of the direct shape makes it the direct one.
      if Enum.any?(@direct, &Map.has_key?(body, &1)),
        do: direct(registration, body),
        else: through_gateway(registration, body)
    end
  end

  def parse(_body), do: invalid("body")

  defp direct(registration, body) do
    with {:ok, forager_version} <- forager_version(body[@forager_version]),
         {:ok, contract_version} <- contract_version(body[@contract_version]),
         {:ok, interval_seconds} <- interval_seconds(body[@interval_seconds]),
         {:ok, events} <- events(body[@events]),
         :ok <- check(not Map.has_key?(body, @attach_seconds), @attach_seconds) do
      {:ok,
       %{
         registration
         | forager_version: forager_version,
           contract_version: contract_version,
           interval_seconds: interval_seconds,
           events: events
       }}
    end
  end

  defp through_gateway(registration, body) do
    case body do
      %{@attach_seconds => seconds} when is_integer(seconds) and seconds >= 1 ->
        {:ok, %{registration | shape: :gateway, attach_seconds: seconds}}

      %{@attach_seconds => _seconds} ->
        invalid(@attach_seconds)

      _without ->
        {:ok, %{registration | shape: :gateway}}
    end
  end

  @doc """
  The attach window a registration through a gateway is granted, in seconds, for the
  window it asked for (nil for none): the default, `attach_seconds` of
  `config :apiary, Apiary.Runs.Registration` (600 unless set), when it asked for none;
  the ceiling, `max_attach_seconds` (3600 unless set), when it asked for more; what it
  asked for otherwise.
  """
  @spec attach_window(pos_integer | nil) :: pos_integer
  def attach_window(requested) do
    config = Application.get_env(:apiary, __MODULE__, [])
    ceiling = Keyword.get(config, :max_attach_seconds, 3600)

    case requested do
      nil -> min(Keyword.get(config, :attach_seconds, 600), ceiling)
      seconds when is_integer(seconds) -> min(seconds, ceiling)
    end
  end

  @doc """
  Whether the registration's `time` is within `max_skew_seconds/0` of `now`, either side.
  """
  @spec fresh?(t, DateTime.t()) :: boolean
  def fresh?(%__MODULE__{time: time}, %DateTime{} = now \\ DateTime.utc_now()),
    do: abs(DateTime.diff(time, now, :microsecond)) <= @max_skew_seconds * 1_000_000

  defp check(true, _member), do: :ok
  defp check(_false, member), do: invalid(member)

  defp invalid(detail), do: {:error, :invalid_request, detail}

  defp run_id(value),
    do: if(Batch.uuid?(value), do: {:ok, value}, else: invalid(@run_id))

  defp labels(%{@labels => %{} = labels}) when map_size(labels) <= @max_labels do
    valid? =
      Enum.all?(labels, fn {key, value} ->
        Regex.match?(@label_key, key) and is_binary(value) and
          byte_size(value) <= @label_value and storable?(value)
      end)

    if valid?, do: {:ok, labels}, else: invalid(@labels)
  end

  defp labels(%{@labels => _labels}), do: invalid(@labels)
  defp labels(_body), do: {:ok, %{}}

  # Valid UTF-8 with no NUL: Postgres holds none in text or in jsonb.
  defp storable?(value), do: String.valid?(value) and not String.contains?(value, <<0>>)

  # Absent, it says nothing, as an empty `about` does.
  defp about(%{@about => about}) do
    case About.validate(about) do
      :ok -> {:ok, about}
      {:error, detail} -> invalid(detail)
    end
  end

  defp about(_body), do: {:ok, %{}}

  defp time(value) do
    with true <- is_binary(value) and Regex.match?(@whole_seconds, value),
         {:ok, time} <- Batch.time(value) do
      {:ok, time}
    else
      _ -> invalid(@time)
    end
  end

  defp forager_version(value) when is_binary(value) and value != "" do
    if storable?(value), do: {:ok, value}, else: invalid(@forager_version)
  end

  defp forager_version(_value), do: invalid(@forager_version)

  defp contract_version(value) when is_integer(value) and value in 1..@int4, do: {:ok, value}
  defp contract_version(_value), do: invalid(@contract_version)

  defp interval_seconds(value) when is_integer(value) do
    if value in 1..Batch.max_interval_seconds(),
      do: {:ok, value},
      else: invalid(@interval_seconds)
  end

  defp interval_seconds(_value), do: invalid(@interval_seconds)

  defp events(values) when is_list(values) do
    if Enum.all?(values, &(is_binary(&1) and &1 != "")),
      do: {:ok, values},
      else: invalid(@events)
  end

  defp events(_values), do: invalid(@events)

  @doc """
  Registers the run of `registration` for the key (an access key, or its scope), in the
  order the moduledoc gives. `{:ok, answer}` with `run`, the run's row, `repeated`, whether
  it had registered with the same bytes under a key of the same node before, and the run
  configuration it is given (`t:settings/0`). `{:error, reason}` with `:not_found`,
  `:gone`, `:instance_limit`, `:run_id_used` or `:unavailable`.
  """
  @spec register(AccessKey.t() | Scope.t(), t, meta) ::
          {:ok,
           %{required(:run) => Run.t(), required(:repeated) => boolean, optional(atom) => term}}
          | {:error, :not_found | :gone | :instance_limit | :run_id_used | :unavailable}
  def register(%Scope{access_key: %AccessKey{} = access_key}, registration, meta),
    do: register(access_key, registration, meta)

  # The moduledoc's first step, "a run id the instance gave a run itself", which names no
  # queue, as the queue is left out of the documentation at `/docs`
  # (`Apiary.Dispatches.DispatchRun`): a run id that names a run of a workspace's queue,
  # on the whole instance and in any of its states (waiting, claimed, handed over or
  # ended), is `{:error, :run_id_used}`, under any key, a node's, a node pool's or a
  # gateway's alike, and whatever the key may do.
  # The provisioner contract has it so: such a run is registered only by its claim,
  # never at the run endpoint, and its id is refused
  # there first, before the stored answer to a repeat and before the instance limit; the
  # Forager contract gives the other causes and their order. Asked before `may_post/1`
  # too, so that every key is given the one answer for such an id, and the answer never
  # depends on the key's kind or rights. The parse (`400 invalid_request`) and the `time`
  # (`401`) come before, in the controller, as every check after the body does: nothing
  # is looked up for a request that is not fresh. A run of the queue is given its id, a
  # fresh UUID, when it is queued, before anyone outside the instance learns it, and the
  # id never changes, so no registration can come between the queue and this lookup.
  # The refusal stores nothing beyond what every verified request leaves (the endpoint's
  # rate and the instance's sighting): no run, no count of the instance limit, no use
  # recorded on the key. A lookup the database cannot answer is `{:error, :unavailable}`.
  def register(
        %AccessKey{} = access_key,
        %__MODULE__{} = registration,
        %{body: body, contract_version: _} = meta
      )
      when is_binary(body) do
    now = DateTime.utc_now()
    digest = :crypto.hash(:sha256, body)
    # A verified key carries its workspace and node; one that does not is given them here.
    access_key = Repo.preload(access_key, [:workspace, :node])

    with :ok <- not_queued(registration.run_id),
         :ok <-
           access_key
           |> Scope.for_access_key()
           |> Scope.for_run(Sender.recorded(access_key, registration.run_id))
           |> may_post(),
         {:ok, held} <- held(access_key, registration, digest) do
      case held do
        {:repeat, run} ->
          repeat(access_key, run)

        held ->
          with {:ok, route} <- route(access_key.node, registration),
               do: admit(held, route, access_key, registration, meta, digest, now)
      end
    end
  end

  # A run id no run of a workspace's queue has, on the whole instance (`dispatch_runs`,
  # whose `run_id` is unique on the instance): `:ok`; one that a run of the queue has, in
  # any state, is used.
  defp not_queued(run_id) do
    if Repo.exists?(from d in DispatchRun, where: d.run_id == ^run_id),
      do: {:error, :run_id_used},
      else: :ok
  rescue
    exception -> unavailable(exception)
  end

  # Where the run goes, by the node's recorded choice as it resolves now
  # (`Apiary.Gateways.resolve/1`), never by the body: the resolution's refusals, in the
  # contract's order. A gateway's own key registers no run; then the body's shape against
  # the choice; then a choice that leads nowhere. The gateway's active keys are read here,
  # for the run key.
  defp route(nil, %__MODULE__{shape: :direct}), do: {:ok, :direct}
  defp route(nil, %__MODULE__{shape: :gateway}), do: {:error, :node_is_direct}

  defp route(%Nodes.Node{} = node, %__MODULE__{shape: shape}) do
    cond do
      node.kind == :gateway -> {:error, :gateway_key}
      node.gateway_choice == :direct and shape == :gateway -> {:error, :node_is_direct}
      node.gateway_choice != :direct and shape == :direct -> {:error, :node_uses_gateway}
      true -> resolved(Gateways.resolve(node))
    end
  rescue
    exception -> unavailable(exception)
  end

  defp resolved(:direct), do: {:ok, :direct}

  defp resolved({:gateway, gateway}) do
    case AccessKeys.active_keys(gateway) do
      [] -> {:error, :gateway_without_key}
      keys -> {:ok, {:gateway, gateway, Enum.take(keys, 2)}}
    end
  end

  defp resolved({:error, reason}), do: {:error, reason}

  # A key's scope is never refused a role here; what can refuse it is a feature the instance
  # does not have.
  defp may_post(scope) do
    case Access.authorize(scope, :"run.post_events", Scope.key_place(scope)) do
      :ok -> :ok
      {:error, _reason} -> {:error, :not_found}
    end
  end

  # The run of this id the workspace holds already, as it decides the answer: none, a
  # repeat, or a run whose id is used.
  # A key with no workspace, an organisation-level gateway's, holds no run of its own: its
  # registration is refused as a gateway's key's (`route/2`).
  defp held(%AccessKey{workspace_id: nil}, _registration, _digest), do: {:ok, nil}

  defp held(access_key, registration, digest) do
    run =
      Repo.one(
        from r in Run,
          where:
            r.workspace_id == ^access_key.workspace_id and r.node_run_id == ^registration.run_id
      )

    case run do
      nil ->
        {:ok, nil}

      %Run{} = run ->
        if repeat?(run, access_key, digest), do: {:ok, {:repeat, run}}, else: held(run)
    end
  rescue
    exception -> unavailable(exception)
  end

  defp held(%Run{events_pruned_at: %DateTime{}}), do: {:error, :gone}
  defp held(%Run{} = run), do: {:ok, {:used, run}}

  # The same bytes under a key of the node that registered the run: the holder's retry of
  # the registration it sent, under the key it holds now. A run registered with a run code
  # is given its run key at the code's redemption alone (`Apiary.Runs.RunCode`), so it has
  # no repeat here.
  defp repeat?(%Run{} = run, access_key, digest),
    do:
      run.registration_digest == digest and is_nil(run.run_code_sha256) and
        Sender.registered_by?(run, access_key)

  # A repeat is given the answer the registration was given, nothing stored or admitted: the
  # same run key, signed again, for a run through a gateway; the run configuration, as
  # `answered/2` reads it, for a direct one.
  defp repeat(access_key, run) do
    if Run.through_gateway?(run) do
      {:ok, %{run: run, repeated: true, run_key: given_run_key(run)}}
    else
      with {:ok, settings} <- answered(access_key, run),
           do: {:ok, Map.merge(settings, %{run: run, repeated: true})}
    end
  end

  @doc """
  The run configuration in force for a run of the key's workspace whose registration's
  labels are `labels` (`t:settings/0`): the stored bytes of a managed workspace, the
  document of no policy for one that serves none. `{:error, :unavailable}` when a managed
  workspace's cannot be read: never no policy, or the run would start without its policy.
  A direct registration and an attach are given it.
  """
  @spec configuration(AccessKey.t(), term) :: {:ok, settings} | {:error, :unavailable}
  def configuration(access_key, labels), do: settings(access_key, labels)

  @doc """
  The run configuration an attach gives a run of the key's workspace whose registration's
  labels are `labels`, composed for it (`Apiary.Policy.ComposedConfiguration.shape/5`):
  `opts` say the `image` the run is given (a string, nil, or a function that reads it,
  asked only when the image is used), whether it builds its environment image
  (`builds`, a boolean, or a function that reads it), and whether the image is `fixed` for the run, as after its
  attach (false unless given). `{:ok, settings, image}`, with the image the document names at
  its top level, nil for none, which the run keeps; a run given no image, of a workspace
  whose policy names none, is given `configuration/2`'s, the same bytes and digest.
  `{:error, :unavailable}` as `configuration/2`.

  `opts` also take `run`, the run whose document it is, nil unless given: its document is
  composed with the run variables Qory set for it (`Apiary.Policy.ComposedConfiguration`),
  and is `{:error, :unavailable}` when what it is composed with cannot be read, or when
  its `egress.allow_first` would have more than the 64 entries the contract takes.
  """
  @spec configuration(AccessKey.t(), term, keyword) ::
          {:ok, settings, String.t() | nil} | {:error, :unavailable}
  def configuration(access_key, labels, opts) do
    with {:ok, members} <- ComposedConfiguration.members(opts[:run]) do
      configured(access_key, labels, opts, members)
    end
  rescue
    _exception -> {:error, :unavailable}
  end

  defp configured(access_key, labels, opts, members) do
    case composed(
           access_key,
           labels,
           dispatch_run_id(opts[:run]),
           opts[:image],
           Keyword.get(opts, :builds, false),
           Keyword.get(opts, :fixed, false),
           true,
           members
         ) do
      {:ok, settings, image} ->
        {:ok, settings, image}

      :unmanaged ->
        document = Render.no_policy_document()
        {:ok, settings(document, Render.digest(document), false), nil}

      {:error, _reason} ->
        {:error, :unavailable}
    end
  end

  # The run of the queue that `run` is, nil for none and for no run.
  defp dispatch_run_id(%Run{dispatch_run_id: id}), do: id
  defp dispatch_run_id(nil), do: nil

  # The run configuration in force for the run's target, composed with the image for a run
  # (`Apiary.Policy.ComposedConfiguration.serve/7`), the composed document kept: `{:ok,
  # settings, image}`; `:unmanaged` where the workspace serves none and nothing is
  # composed; `{:error, reason}` where the configuration cannot be read or the document
  # cannot be composed. The target is the one of the run of the queue `dispatch_run_id`,
  # or for nil the one the labels name (`Apiary.Policy.Serving.fetch/3`). Where it serves
  # none, a document is composed from no policy only when `from_no_policy?` is true (a
  # boolean, or a function that reads it). `members` are the run's
  # (`Apiary.Policy.ComposedConfiguration.members/1`), nil for none.
  defp composed(
         access_key,
         labels,
         dispatch_run_id,
         image,
         builds?,
         fixed?,
         from_no_policy?,
         members
       ) do
    %AccessKey{organisation_id: organisation_id, workspace_id: workspace_id} = access_key

    case Serving.fetch(access_key, labels, dispatch_run_id) do
      {:ok, %RunConfiguration{} = configuration} ->
        case ComposedConfiguration.serve(
               organisation_id,
               workspace_id,
               configuration,
               image,
               builds?,
               fixed?,
               members
             ) do
          :as_is ->
            {:ok, settings(configuration.document, configuration.digest, true), nil}

          {:ok, composed} ->
            {:ok, settings(composed.document, composed.digest, true), composed.image}

          {:error, reason} ->
            {:error, reason}
        end

      {:error, :unmanaged} ->
        with true <- asked(from_no_policy?),
             {:ok, composed} <-
               from_no_policy(access_key, image, builds?, fixed?, members) do
          {:ok, settings(composed.document, composed.digest, false), composed.image}
        else
          {:error, reason} -> {:error, reason}
          _none -> :unmanaged
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp asked(fun) when is_function(fun, 0), do: fun.()
  defp asked(value), do: value

  # The document composed for a run of a workspace that serves no run configuration. A
  # run that builds its environment image is composed from the workspace's default policy
  # (`Apiary.Policy.default_document/1`), so it always has a `security_policy`: with the
  # registry's path rules, and in place of the machine's local policy. Any other run's is
  # composed from no policy, `{"version":1}`. Such a run whose default policy cannot be
  # rendered is given none (`{:error, :unavailable}`).
  defp from_no_policy(access_key, image, builds?, fixed?, members) do
    %AccessKey{organisation_id: organisation_id, workspace_id: workspace_id} = access_key

    if asked(builds?) do
      case Apiary.Policy.default_document(workspace_id) do
        {:ok, document} ->
          ComposedConfiguration.serve_default(
            organisation_id,
            workspace_id,
            document,
            image,
            fixed?,
            members
          )

        {:error, _error} ->
          {:error, :unavailable}
      end
    else
      ComposedConfiguration.serve(
        organisation_id,
        workspace_id,
        nil,
        image,
        builds?,
        fixed?,
        members
      )
    end
  end

  # A direct run's answer: the run configuration in force for the labels, composed as its
  # reloads are (`composed/7`), so a policy that sets an image is given without it, else
  # the document of no policy.
  defp settings(access_key, labels) do
    case composed(access_key, labels, nil, nil, false, false, false, nil) do
      {:ok, settings, _image} ->
        {:ok, settings}

      :unmanaged ->
        document = Render.no_policy_document()
        {:ok, settings(document, Render.digest(document), false)}

      {:error, _reason} ->
        {:error, :unavailable}
    end
  rescue
    _exception -> {:error, :unavailable}
  end

  # The headers the answer carries come from here: `X-Qory-Run-Configuration` is the
  # digest, and the `ETag` the same string, quoted.
  defp settings(document, digest, managed),
    do: %{settings: document, digest: digest, etag: ~s("#{digest}"), managed: managed}

  # The answer the run's registration was given, by its digest.
  defp answered(access_key, %Run{registration_answer_digest: digest} = run),
    do: answered(access_key, run, digest)

  @doc """
  The run configuration a run was given under `digest`, for the key its place is read under
  (`Apiary.Runs.Sender.place_key/2`): the document of no policy, the stored configuration
  of the run's workspace with that digest, or the document composed for a run with that
  digest (`Apiary.Policy.ComposedConfiguration`). One no longer stored is read again, as
  the run's registration's labels name it, composed with what the run started in
  (`Apiary.Policy.ComposedConfiguration.started/1`). A registration's repeat and an
  attach's are given it.
  """
  @spec answered(AccessKey.t(), Run.t(), String.t()) :: {:ok, settings} | {:error, :unavailable}
  def answered(access_key, %Run{} = run, digest) when is_binary(digest) do
    no_policy = Render.no_policy_document()

    stored =
      if digest == Render.digest(no_policy),
        do: {no_policy, false},
        else: stored(run.workspace_id, digest)

    case stored do
      nil ->
        with {:ok, settings, _image} <-
               configuration(access_key, run.registration_labels,
                 image: ComposedConfiguration.started(run),
                 builds: fn -> ComposedConfiguration.builds?(run) end,
                 fixed: true,
                 run: run
               ),
             do: {:ok, settings}

      {document, managed} ->
        {:ok, settings(document, digest, managed)}
    end
  rescue
    exception -> unavailable(exception)
  end

  # The document of the workspace with that digest, stored or composed, and whether it is
  # a run configuration the workspace serves; nil when neither holds it.
  defp stored(workspace_id, digest) do
    document =
      Repo.one(
        from c in RunConfiguration,
          where: c.workspace_id == ^workspace_id and c.digest == ^digest,
          limit: 1,
          select: c.document
      )

    cond do
      is_binary(document) ->
        {document, true}

      composed = ComposedConfiguration.fetch(workspace_id, digest) ->
        {composed.document, not is_nil(composed.run_configuration_id)}

      true ->
        nil
    end
  end

  # The refusals left, in the contract's order: the instance limit, then a run id that is
  # used, then the server's own (the configuration could not be read, or no run key could
  # be made). The answer is made before the transaction, outside the node's lock; the limit
  # is checked inside it, first, so a request every one of them refuses is refused by the
  # limit. No run is stored on any refusal.
  defp admit(held, route, access_key, registration, meta, digest, now) do
    answer = if held, do: :used, else: answer(route, access_key, registration, meta, now)

    store = fn ->
      case answer do
        :used ->
          {:error, :run_id_used}

        {:error, :unavailable} ->
          {:error, :unavailable}

        {:ok, answer} ->
          with :ok <- serving(answer, access_key),
               do: insert(access_key, registration, meta, digest, answer, now)
      end
    end

    result =
      if held_to_limit?(access_key, meta),
        do: Nodes.admit(access_key.node, meta.instance_id, store, now),
        else: Repo.transact(store)

    case result do
      {:ok, {:repeat, run}} ->
        repeat(access_key, run)

      {:ok, %{run: run}} = stored ->
        registered(access_key, run, meta, now)
        stored

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    exception -> unavailable(exception)
  end

  # The gateway a run through a gateway is stored with, read `FOR SHARE` in the store's
  # transaction, as a deletion holds it `FOR UPDATE`: it still serves the workspace, or the
  # run is refused as a choice that leads to it would be now. A key with no workspace, an
  # instance pool's, serves no workspace here: `Apiary.Access.may_serve?/2` takes a nil
  # place only for a claim of that pool.
  defp serving(%{through: %{}}, %AccessKey{workspace: nil}), do: {:error, :gateway_not_serving}

  defp serving(%{through: %{gateway_id: gateway_id}}, %AccessKey{workspace: workspace}) do
    gateway = Repo.one(from n in Nodes.Node, where: n.id == ^gateway_id, lock: "FOR SHARE")

    if gateway && Access.may_serve?(gateway, workspace),
      do: :ok,
      else: {:error, :gateway_not_serving}
  end

  defp serving(_answer, _access_key), do: :ok

  # A direct run is answered its run configuration; a run through a gateway its run key,
  # which names the gateway, with the attach window granted.
  defp answer(:direct, access_key, registration, _meta, _now),
    do: settings(access_key, registration.labels)

  defp answer({:gateway, gateway, keys}, access_key, registration, meta, now) do
    issue_through(
      gateway,
      keys,
      %{
        run_id: registration.run_id,
        workspace: access_key.workspace.public_id,
        node_id: access_key.node.public_id,
        instance_id: meta[:instance_id]
      },
      now,
      registration.attach_seconds
    )
  end

  # issue_through/5 is the run key of a run registered through `gateway`, whose active
  # keys are `keys`, at most two: the run's `run_id`, `workspace` and `node_id`, by their
  # public ids, and `instance_id` from `grant`; issued at `now` in whole seconds, its attach
  # window `attach_window(attach_seconds)` from then. `{:ok, %{run_key: run_key, through:
  # fields}}`, the run's fields of a run through a gateway, or `{:error, :unavailable}`,
  # logged, when no run key can be made for the gateway's address. A claim of a run of the
  # queue checks that a run key can be made here too (`Apiary.Dispatches.Handover`).
  @doc false
  @spec issue_through(Nodes.Node.t(), [AccessKey.t()], map, DateTime.t(), pos_integer | nil) ::
          {:ok, %{run_key: String.t(), through: map}} | {:error, :unavailable}
  def issue_through(%Nodes.Node{} = gateway, keys, %{} = grant, %DateTime{} = now, attach_seconds) do
    with {:ok, issued} <- issue_grant(through_grant(gateway, keys, grant), now, attach_seconds) do
      {:ok, %{issued | through: Map.put(issued.through, :gateway_id, gateway.id)}}
    end
  end

  # through_grant/3 is what the run key of a run through `gateway`, whose active keys are
  # `keys`, grants, but its two times: the gateway by its public id, its address and its
  # keys' public keys, and the run's `run_id`, `workspace`, `node_id` and `instance_id`
  # from `grant`. A claim keeps it with the run code until the code is redeemed
  # (`Apiary.Runs.RunCode`).
  @doc false
  @spec through_grant(Nodes.Node.t(), [AccessKey.t()], map) :: map
  def through_grant(%Nodes.Node{} = gateway, keys, %{} = grant) do
    %{
      run_id: grant.run_id,
      workspace: grant.workspace,
      node_id: grant.node_id,
      gateway: gateway.public_id,
      gateway_url: gateway.url,
      gateway_public_keys: Enum.map(keys, & &1.public_key),
      instance_id: grant.instance_id
    }
  end

  # issue_grant/3 is the run key of `grant` (`through_grant/3`), issued at `now` in whole
  # seconds, its attach window `attach_window(attach_seconds)` from then: `{:ok, %{run_key:
  # run_key, through: fields}}`, the run key's fields of the run, its gateway's row aside,
  # or `{:error, :unavailable}`, logged, when no run key can be made for the gateway's
  # address.
  @doc false
  @spec issue_grant(map, DateTime.t(), pos_integer | nil) ::
          {:ok, %{run_key: String.t(), through: map}} | {:error, :unavailable}
  def issue_grant(%{} = grant, %DateTime{} = now, attach_seconds) do
    issued = DateTime.truncate(now, :second)
    attach_by = DateTime.add(issued, attach_window(attach_seconds), :second)

    case RunKey.issue(Map.merge(grant, %{issued: issued, attach_by: attach_by})) do
      {:ok, run_key, payload} ->
        {:ok,
         %{
           run_key: run_key,
           through: %{
             run_key_payload: payload,
             run_key_signature: run_key |> RunKey.parts() |> elem(1),
             run_key_issued_at: usec(issued),
             attach_by: usec(attach_by)
           }
         }}

      {:error, reason} ->
        # A guard: a gateway's address is https, but a very long one makes a run key
        # longer than a run key may be.
        Logger.error("no run key could be made for a run through a gateway: #{reason}")
        {:error, :unavailable}
    end
  end

  # The run key the run was given, byte for byte, from its payload and its signature. A run
  # stored before its signature was kept is signed again under the instance's key.
  defp given_run_key(%Run{
         run_key_payload: payload,
         run_key_signature: <<_::binary-size(64)>> = signature
       }),
       do: RunKey.assemble(payload, signature)

  defp given_run_key(%Run{run_key_payload: payload}), do: RunKey.encode(payload)

  # A time to the second, as the column keeps microseconds.
  defp usec(%DateTime{} = time), do: %{time | microsecond: {0, 6}}

  # Whatever the database refuses or cannot do is `{:error, :unavailable}`, never an
  # exception into the request. The log line names the exception's module and nothing else.
  defp unavailable(exception) do
    Logger.error("a registration could not be stored: #{inspect(exception.__struct__)}")
    {:error, :unavailable}
  end

  # The instance limit holds a run an instance of the key's node claims.
  defp held_to_limit?(%AccessKey{node: %Nodes.Node{}}, meta), do: is_binary(meta[:instance_id])
  defp held_to_limit?(_access_key, _meta), do: false

  # Two registrations of one run may arrive at once: the insert that loses waits for the
  # one that wins and inserts nothing, and the read after it sees the row, locked for the
  # rest of the transaction. The loser is a repeat when its bytes and node are the
  # winner's, and the run id is used otherwise, which rolls back. An insert that loses to
  # a run of another workspace through the same gateway, under the same id, finds no row
  # here: the run id is used.
  #
  # The insert does nothing on any conflict, a collision of the new public id too. It
  # then finds no row and the public id taken by another run: that try is a collision, and
  # the insert runs again with a new id (`Apiary.PublicId.Insert`). When every try finds
  # the id taken, the registration is unavailable, as one the database fails.
  #
  # The run's number comes first, which locks the workspace's counter until the transaction
  # ends. An insert that does nothing returns its number to the counter, so a repeat leaves no gap.
  defp insert(access_key, registration, meta, digest, answer, now) do
    workspace = %Workspace{
      id: access_key.workspace_id,
      organisation_id: access_key.organisation_id
    }

    result =
      PublicId.Insert.run(Run, fn _try ->
        public_id = Run.new_public_id()
        number = Number.next(workspace, access_key.node)

        {inserted, _rows} =
          insert_row(public_id, number, access_key, registration, meta, digest, answer, now)

        if inserted == 0, do: Number.give_back(workspace)

        run =
          Repo.one(
            from r in Run,
              where:
                r.workspace_id == ^access_key.workspace_id and
                  r.node_run_id == ^registration.run_id,
              lock: "FOR UPDATE"
          )

        if is_nil(run) and Repo.exists?(from r in Run, where: r.public_id == ^public_id),
          do: {:error, :public_id_taken},
          else: {inserted, run}
      end)

    case result do
      {:error, :public_id_taken} ->
        Logger.error(
          "a registration could not be stored: its public id was taken #{PublicId.Insert.max_tries()} times"
        )

        {:error, :unavailable}

      {inserted, run} ->
        stored(inserted, run, access_key, answer, digest)
    end
  end

  defp insert_row(public_id, number, access_key, registration, meta, digest, answer, now) do
    Repo.insert_all(
      Run,
      [
        %{
          id: Ecto.UUID.generate(),
          public_id: public_id,
          number: number,
          organisation_id: access_key.organisation_id,
          workspace_id: access_key.workspace_id,
          node_run_id: registration.run_id,
          access_key_id: access_key.id,
          state: "pending",
          features: Apiary.Features.recorded(),
          forager_version: forager_version(registration, meta),
          contract_version: meta.contract_version,
          registered_at: now,
          registration_labels: registration.labels,
          registration_about: registration.about,
          registration_digest: digest,
          registration_interval_seconds: registration.interval_seconds,
          registration_answer_digest: answer[:digest],
          # The registration stands for the record's sequence 1, never posted.
          projected_sequence: Run.projected_from(%{registered_at: now}),
          inserted_at: now,
          updated_at: now
        }
        |> Map.merge(Nodes.placement(access_key.node, meta[:instance_id]))
        |> Map.merge(answer[:through] || %{})
      ],
      on_conflict: :nothing
    )
  end

  defp stored(inserted, run, access_key, answer, digest) do
    cond do
      is_nil(run) ->
        {:error, :run_id_used}

      inserted == 1 ->
        {:ok, answer |> Map.delete(:through) |> Map.merge(%{run: run, repeated: false})}

      repeat?(run, access_key, digest) ->
        {:ok, {:repeat, run}}

      true ->
        {:error, :run_id_used}
    end
  end

  # As the fold keeps Forager's version: at most 255 bytes, cut on a character boundary.
  # A registration through a gateway names none in its body: its attach does.
  defp forager_version(registration, meta) do
    case meta[:forager_version] || registration.forager_version do
      nil ->
        nil

      version when byte_size(version) <= 255 ->
        version

      version ->
        version |> binary_part(0, 255) |> String.chunk(:valid) |> List.first("")
    end
  end

  # Bookkeeping after the commit: it never fails the registration.
  defp registered(access_key, run, meta, now) do
    AccessKeys.touch_delivery(access_key, %{
      last_used_at: now,
      last_forager_version: meta[:forager_version],
      last_contract_version: meta.contract_version
    })

    Runs.broadcast_changed(run)
  rescue
    _exception -> :ok
  catch
    _kind, _reason -> :ok
  end

  @doc """
  The reload: the run configuration in force for the run `run_id`, for the key (an access
  key, or its scope) and the instance id the request was signed with. `{:ok, settings}`
  (`t:settings/0`), read by the labels the run registered with.

  `{:error, :not_found}` for a run id the key's workspace does not hold, a run another
  node registered, a run through a gateway that another instance of the gateway attached
  (`Apiary.Runs.Sender`), a run that never registered (its batches created it), and a
  workspace that serves no run configuration: it has no row yet, the instance
  does not have the `security` feature, or `Apiary.Access` refuses
  `run_configuration.fetch`. That last is never the document of no policy, which would
  take the policy in force off a run that started under it: a policy removed mid-run
  never loosens a run already started, one given an image included. Only a run whose
  attach answer was composed from no policy, where the workspace served no run
  configuration at its attach (`{"version":1,"image":…}` for a run given an image, or the
  document of no policy with the run variables Qory set for it), receives that again
  there, and only while the workspace has never stored a run configuration: such a run
  started under no policy of the workspace and cannot have taken one on a reload since.
  `{:error, :workspace_not_served}` for a run through a gateway that may no longer serve
  the run's workspace (`Apiary.Runs.Sender.serves?/2`).
  `{:error, :unavailable}` when the configuration cannot be read.
  """
  @spec fetch(AccessKey.t() | Scope.t(), term, String.t() | nil) ::
          {:ok, settings} | {:error, :not_found | :workspace_not_served | :unavailable}
  def fetch(key, run_id, instance_id \\ nil)

  def fetch(%Scope{access_key: %AccessKey{} = access_key}, run_id, instance_id),
    do: fetch(access_key, run_id, instance_id)

  def fetch(%AccessKey{} = access_key, run_id, instance_id) do
    access_key = Repo.preload(access_key, [:workspace, :node])

    with true <- Batch.uuid?(run_id),
         %Run{} = run <- Repo.one(Sender.run_query(access_key, run_id)),
         true <- reload_allowed?(access_key, run, instance_id),
         true <- Sender.serves?(run, access_key) || :not_served do
      with {:ok, members} <- ComposedConfiguration.members(run) do
        case composed(
               Sender.place_key(run, access_key),
               run.registration_labels,
               run.dispatch_run_id,
               ComposedConfiguration.started(run),
               fn -> ComposedConfiguration.builds?(run) end,
               true,
               fn -> given_no_policy?(run) end,
               members
             ) do
          {:ok, settings, _image} ->
            {:ok, settings}

          :unmanaged ->
            without_run_configuration()

          {:error, _reason} ->
            {:error, :unavailable}
        end
      end
    else
      :not_served -> {:error, :workspace_not_served}
      _not_found -> {:error, :not_found}
    end
  rescue
    _exception -> {:error, :unavailable}
  end

  # Whether the run can never have been given a policy: its attach answer was a document
  # composed from none, with its image or its members alone, and the workspace has never
  # stored a run configuration since, so no reload can have returned one for the run.
  # Only such a run is reloaded from no policy; any other is reloaded with none,
  # `not_found`, so a workspace that stops serving its policy mid-run never loosens a run,
  # one that took the policy on a reload included.
  defp given_no_policy?(%Run{workspace_id: workspace_id, attach_answer_digest: digest}),
    do:
      ComposedConfiguration.from_no_policy?(workspace_id, digest) and
        not Apiary.Policy.managed_workspace?(workspace_id)

  # reload_allowed?/3 is whether `access_key`, from the instance `instance_id`, may reload
  # `run`, as the reload and the secrets request (`Apiary.Runs.SecretsRequest`) check it:
  # an active key of the node that registered it, and no other; for a run through a
  # gateway, the instance of the gateway that attached it. A run whose attaching instance
  # is not known yet is reloaded by none, nor is a run its batches created, which never
  # registered, nor a run whose node is gone.
  @doc false
  @spec reload_allowed?(AccessKey.t(), Run.t(), String.t() | nil) :: boolean
  def reload_allowed?(access_key, %Run{registered_at: %DateTime{}} = run, instance_id),
    do: Sender.may_send?(run, access_key, instance_id) and place_in_use?(run)

  def reload_allowed?(_access_key, _run, _instance_id), do: false

  # A run through a gateway is held to its own place, which may not be the gateway key's:
  # out of use, it is reloaded by none.
  defp place_in_use?(run),
    do:
      not Run.through_gateway?(run) or
        AccessKeys.place_in_use?(run.organisation_id, run.workspace_id)

  # A reload where the workspace serves no run configuration (it has no row yet,
  # the instance does not have the `security` feature, or `Apiary.Access` refuses
  # `run_configuration.fetch`) is not found, never the document of no policy: that answer
  # would take the policy in force off a run that started under it. A policy removed
  # mid-run never loosens a run already started.
  defp without_run_configuration, do: {:error, :not_found}
end
