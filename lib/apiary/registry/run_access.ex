defmodule Apiary.Registry.RunAccess do
  @moduledoc false

  # What a run may use in the private image registry, with the `registry` feature, which
  # the documentation leaves out: the names its tokens grant (`rights/1`) and what its
  # run configuration gains (`member/1`).
  #
  # **Which runs.** A run through a gateway (`Apiary.Runs.Run.through_gateway?/1`), on an
  # instance with the feature on: only its gateway fetches the credential's value, with
  # the secrets request. Any other run gains nothing, and its tokens grant nothing.
  #
  # **The names.** A run with a target has its target's image name
  # (`Apiary.Registry.Names.target_name/3`): for a run of a workspace's queue, its work
  # item's or its collection's target, by adapter and collection ref; for any other run
  # that registered, the target of its registration's labels; for any other run, the
  # target its row has. A build is a
  # run of a workspace's queue whose claim gave it the build of its target's environment
  # image (`Apiary.Dispatches.DispatchRun.builds?/1`) and whose target has the address
  # of the target of the collection it builds for when the run's names are read
  # (`builds_target?/2`), as a claim matches them (`Apiary.Environments.held/1`): a
  # listing of the collection's adapter can change the collection's target after the
  # claim. A build also has the name of the environment
  # image for its key (`environment_key/4`). A run whose two targets differ, or that
  # lacks either, is no build: it has its target's image name, to pull, and no
  # environment image name. A collection that ended still has its target here, so its
  # build keeps its push rights.
  #
  # **The rights** (`rights/2`), read at every token request. A run that is not a build
  # may pull its target's image name, whichever of its credentials asks. A build has two
  # credentials (`Apiary.Registry.Credential`). With `registry`, it may pull its target's
  # image name, as any run. With `registry_build`, it may push and pull its target's
  # image name, and push and pull the environment image's name while that image does
  # not exist (`environment_exists?/2`), then pull it alone, the image it builds on;
  # this ends once the run has a stored `dev.qory.run.built` or
  # `dev.qory.session.started` event (`build_over?/1`), whichever comes first, and the
  # credential then may pull its target's image name alone. The receiver writes that
  # moment on the run of the queue, `build_over_at`, in the transaction that stores the
  # event (`Apiary.Runs.Ingest`), and the runs held on the build are let go then
  # (`Apiary.Environments.held/1`). Every run may also pull
  # what `Apiary.Registry.Grant` grants every run, under `shared/`.
  #
  # **The environment image exists** when an environment record of the run's
  # organisation (`Apiary.Environments.Record`) has an `image` under the name in the
  # registry, `<QORY_REGISTRY>/<name>@…`. A record keeps only an image at the target
  # image's place its build was sent (`Apiary.Dispatches.Built`), so only a record
  # written before that check can have one; without one, a build may push its
  # environment image.
  #
  # **A build's destinations** (`destinations/1`), which the claim writes into the
  # `build` member of the run's documents (`Apiary.Dispatches.Handover`): `image_destination`,
  # `<QORY_REGISTRY>/<target image name>`; and `environment_destination`,
  # `<QORY_REGISTRY>/<environment image name>`, while the build may push there, else
  # `environment_image`, the image the record has under that name. These are the names
  # its tokens grant, read at the claim; the tokens read them again at each request.
  #
  # **What the run configuration gains** (`member/1`):
  #
  #   * the host credential `registry`, with one `apply` item: `hosts`, the host of the
  #     instance's public URL; `scheme` `basic` with the run's public id as `username`;
  #     `paths`, `/registry/token`. The document has no value: the secrets request seals
  #     it (`Apiary.Registry.Credential`). For a run its claim gave the build, after it,
  #     the host credential `registry_build`, with `build_only: true` and the same item
  #     but for its `username` (`Apiary.Registry.Credential.username/2`): its gateway sets
  #     it on token requests before the run's image switch and leaves it out from the
  #     switch on. The entry stays for the whole run, whatever the run's events or its
  #     target's names, as the gateway refuses a reload whose credentials differ from
  #     the run's start (`credentials/1`); its push ends at `/registry/token`
  #     (`rights/2`);
  #   * path rules for the registry's host, without a credential, in the
  #     `security_policy`'s `egress.paths`, which a gateway matches against the request's
  #     path alone, without its query and whatever its method, each rule whole or up to a
  #     final `*`: `/v2/` and `/v2/shared/*` for every run; for its target's image name
  #     `T`, `/v2/T/manifests/sha256:*`, `/v2/T/blobs/*` and `/v2/T/referrers/*` for a
  #     run that is not a build; for a build, those three and `/v2/T/manifests/<run id>`,
  #     and the same four for its environment image's name `E`, whether it may push there
  #     or only pull. `<run id>` is the run's id as its
  #     node gave it, the tag a build pushes; a push of an image index puts its child
  #     manifests by digest, under `manifests/sha256:`. The token stays the limit: a path
  #     rule cannot tell a push from a pull, so `E`'s rules stay the same when its image
  #     comes to exist, and the run configuration with them;
  #   * the instance's host and the registry's host, in `egress.allow` and
  #     `egress.allow_first`, as a model provider's hosts are, and the path rule
  #     `/registry/token` for the instance's host (`instance_host`), unless its document
  #     allowed the host before (`Apiary.Policy.ComposedConfiguration`). Under enforce, a
  #     gateway already denies each path of that host that matches neither the
  #     credential's path nor the document's rules for the host; under observe, a run
  #     reaches every path of that host, and the gateway sends the registry credential
  #     only with requests to `/registry/token`.

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Features, InstanceConfig, Policy, Registry, Repo}
  alias Apiary.Adapters.Collection
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Environments.Record
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Policy.RunConfiguration
  alias Apiary.Registry.{Credential, Names}
  alias Apiary.Runs.{Event, ProviderCredential, Run, Target}

  # The events after which a build's `registry_build` may push no more.
  @build_over DispatchRun.build_over_events()

  @typedoc "What a run's run configuration gains: its credential, hosts and path rules."
  @type member :: %{
          entries: [Jason.OrderedObject.t()],
          hosts: [String.t()],
          instance_host: String.t(),
          registry_host: String.t(),
          paths: [String.t()]
        }

  @doc false
  # applies?/1 is whether `run` has registry access: the feature is on among the features
  # the run kept when it was claimed, until it has ended
  # (`Apiary.Runs.Run.kept_features/1`), or the instance's for a run that has ended or
  # kept none (`Apiary.Features.on?/2`), and the run goes through a gateway.
  @spec applies?(map | nil) :: boolean
  def applies?(%{public_id: public_id} = run) when is_binary(public_id),
    do: Features.on?(:registry, Run.kept_features(run)) and Run.through_gateway?(run)

  def applies?(_run), do: false

  @doc false
  # member/1 is what `run`'s run configuration gains, nil for a run without registry
  # access.
  @spec member(map | nil) :: member | nil
  def member(run) do
    if applies?(run) do
      names = names(run)

      %{
        entries: entries(run),
        hosts: hosts(),
        instance_host: instance_host(),
        registry_host: Registry.host(),
        paths: paths(run, names)
      }
    end
  end

  @doc false
  # credentials/1 is the kinds of the registry credentials of `run`
  # (`Apiary.Registry.Credential`): `registry`, then `registry_build` for a run its claim
  # gave the build (`claimed_build?/1`); none for a run without registry access. They
  # come from the claim alone, never from the run's events or its target's names, so
  # they stay the same for the whole run: its gateway refuses a reload whose
  # credentials differ from the run's start. The rights of `registry_build` end at the
  # token route (`rights/2`).
  @spec credentials(map | nil) :: [Credential.kind()]
  def credentials(run) do
    cond do
      not applies?(run) -> []
      claimed_build?(run) -> [:registry, :registry_build]
      true -> [:registry]
    end
  end

  # Whether the run of the queue that `run` is was given the build of its target's
  # environment image by its claim (`Apiary.Dispatches.DispatchRun.builds?/1`).
  defp claimed_build?(%{dispatch_run_id: id}) when is_binary(id) do
    Repo.exists?(
      from d in DispatchRun,
        where: d.id == ^id and d.step != ^DispatchRun.prebuild(),
        where: not is_nil(d.environment_ref)
    )
  end

  defp claimed_build?(_run), do: false

  @doc false
  # hosts/0 is the hosts `member/1` gains for a run with registry access: the instance's
  # and the registry's.
  @spec hosts() :: [String.t()]
  def hosts, do: [instance_host(), Registry.host()]

  @doc false
  # workspace_hosts/0 is `hosts/0` as the pages list it, with what each host is: `[]`
  # unless the feature `registry` is on. Only a run through a gateway gains them
  # (`applies?/1`).
  @spec workspace_hosts() :: [%{host: String.t(), kind: :instance | :registry}]
  def workspace_hosts do
    if Features.on?(:registry),
      do: [%{host: instance_host(), kind: :instance}, %{host: Registry.host(), kind: :registry}],
      else: []
  end

  @doc false
  # rights/2 is the exact names `run` has with its credential of `kind`, with their
  # actions (`Apiary.Registry.Grant`): push only for a build's `registry_build`, until
  # its build is over (the moduledoc).
  @spec rights(Run.t(), Credential.kind()) :: %{String.t() => [String.t()]}
  def rights(%Run{} = run, kind) when kind in [:registry, :registry_build] do
    if applies?(run) do
      case names(run) do
        %{target: nil} ->
          %{}

        %{build?: true} = names when kind == :registry_build ->
          if build_over?(run), do: %{names.target => ["pull"]}, else: build_rights(names)

        %{target: target} ->
          %{target => ["pull"]}
      end
    else
      %{}
    end
  end

  defp build_rights(%{target: target, environment: nil}), do: %{target => ["pull", "push"]}

  defp build_rights(%{target: target, environment: environment, push_environment?: push?}),
    do: %{
      target => ["pull", "push"],
      environment => if(push?, do: ["pull", "push"], else: ["pull"])
    }

  # Whether `run` has a stored event that ends its build's push: its report of the image
  # it built, or the start of its first session.
  defp build_over?(%Run{id: id}) do
    Repo.exists?(
      from e in Event,
        where: e.run_id == ^id and e.type in ^@build_over
    )
  end

  @doc false
  # destinations/1 is where the build `run` pushes (the moduledoc): `image_destination`,
  # and `{:destination, place}` or `{:image, image}` for its environment image. Nil for a
  # run that is no build, or that has no environment image name. The caller checks that
  # the instance has a registry (`Apiary.Registry.configured?/0`). `run` may be a run not
  # yet inserted: its organisation, workspace, registration labels and run of the queue
  # are read.
  @spec destinations(map) ::
          %{
            image_destination: String.t(),
            environment: {:destination, String.t()} | {:image, String.t()}
          }
          | nil
  def destinations(run) do
    case names(run) do
      %{build?: true, target: target, environment: environment, existing: existing}
      when is_binary(environment) ->
        %{
          image_destination: "#{Registry.service()}/#{target}",
          environment:
            if(existing,
              do: {:image, existing},
              else: {:destination, "#{Registry.service()}/#{environment}"}
            )
        }

      _no_build ->
        nil
    end
  end

  @doc false
  # token_path/0 is the path of the token route. Under enforce, with the feature alone,
  # it is the one path of the instance's host a run reaches; under observe, a run
  # reaches every path of that host.
  @spec token_path() :: String.t()
  def token_path, do: "/registry/token"

  @doc false
  # instance_host/0 is the host of the instance's public URL, the host the run's
  # credential is set on.
  @spec instance_host() :: String.t()
  def instance_host, do: Apiary.Instance.host()

  # The run's names: its target's image name, nil for a run without a target; whether it
  # is a build; and for a build, its environment image's name and whether it may push
  # there.
  defp names(run) do
    target_id = target_id(run)
    target = target_name(run, target_id)
    build? = is_binary(target) and builds_target?(run, target_id)

    if build? do
      environment = environment_name(run, target_id)
      existing = if is_binary(environment), do: existing_environment(run, environment)

      %{
        target: target,
        build?: true,
        environment: environment,
        existing: existing,
        push_environment?: is_binary(environment) and is_nil(existing)
      }
    else
      %{target: target, build?: false}
    end
  end

  # Whether the run of a workspace's queue that `run` is builds the environment of a
  # collection (`source_collection_id`, `Apiary.Dispatches.DispatchRun.builds?/1`)
  # assigned to the run's workspace whose target has the address of the target row
  # `target_id` when this function runs; whether the collection ended is not read. False
  # for any other run, for a collection without a target, and once a listing moves the
  # collection to another address, so the build of the old one pushes nowhere.
  defp builds_target?(%{dispatch_run_id: id, workspace_id: workspace_id}, target_id)
       when is_binary(id) and is_binary(workspace_id) do
    Repo.exists?(
      from d in DispatchRun,
        join: c in Collection,
        on: c.id == d.source_collection_id,
        join: t in Target,
        on: t.id == ^target_id and t.system == c.target_system and t.path == c.target_path,
        where: d.id == ^id and d.step != ^DispatchRun.prebuild(),
        where: not is_nil(d.environment_ref),
        where: d.workspace_id == ^workspace_id and c.workspace_id == ^workspace_id
    )
  end

  defp builds_target?(_run, _target_id), do: false

  # The run's target, as `Apiary.Policy.Serving` reads it: for a run of a workspace's
  # queue, its work item's or its collection's target, by adapter and collection ref
  # (`Apiary.Runs.Target.dispatched_id/2`); for a run that registered, the one target row
  # at the address as the run's labels contain it, by the workspace's domain
  # (`Apiary.Runs.Target.id_at/3`), whatever its events say, nil where two targets have
  # that address; for any other run, the target its row has. Nil for none.
  defp target_id(%{dispatch_run_id: id, workspace_id: workspace_id})
       when is_binary(id) and is_binary(workspace_id),
       do: Target.dispatched_id(workspace_id, id)

  defp target_id(%{registration_labels: %{} = labels, workspace_id: workspace_id}) do
    with %Workspace{} = workspace <- Repo.get(Workspace, workspace_id),
         {:ok, %{system: system, path: path}} <- Domain.target(workspace, labels) do
      Target.id_at(workspace_id, system, path)
    else
      _none -> nil
    end
  end

  defp target_id(%{target_id: target_id}) when is_binary(target_id), do: target_id
  defp target_id(_run), do: nil

  defp target_name(_run, nil), do: nil

  defp target_name(run, target_id) do
    case Repo.one(from t in Target, where: t.id == ^target_id, select: t.public_id) do
      public_id when is_binary(public_id) ->
        with instance when is_binary(instance) <- InstanceConfig.registry_instance(),
             do: Names.target_name(instance, run.organisation_id, public_id)

      nil ->
        nil
    end
  end

  # The environment image's name of a build: nil where its run of the queue is gone.
  defp environment_name(%{dispatch_run_id: id} = run, target_id) when is_binary(id) do
    case Repo.one(
           from d in DispatchRun,
             join: p in Node,
             on: p.id == d.pool_id,
             where: d.id == ^id,
             select: {d.environment_ref, p.public_id}
         ) do
      {ref, pool} when is_binary(ref) ->
        key = environment_key(run, target_id, ref, pool)

        with instance when is_binary(instance) <- InstanceConfig.registry_instance(),
             do: Names.environment_name(instance, run.organisation_id, key)

      _none ->
        nil
    end
  end

  defp environment_name(_run, _target_id), do: nil

  # `<key>` for `run` (`Apiary.Registry.Names.environment_key/5`): its organisation, the
  # `environment_ref` it builds, the public id of its node pool as its machine kind, and
  # the hosts of the run configuration in force for its target `target_id`: the
  # `egress.allow` and `egress.allow_first` of its `security_policy`, and the hosts of its
  # credentials, the model provider's and the registry credential's.
  defp environment_key(run, target_id, environment_ref, machine) do
    egress =
      case Policy.in_force(run.organisation_id, run.workspace_id, target_id) do
        {:ok, %RunConfiguration{document: document}} -> egress_hosts(document)
        {:error, _unmanaged} -> []
      end

    provider =
      case ProviderCredential.for_run(run) do
        {:ok, %{hosts: hosts}} -> hosts
        _none -> []
      end

    Names.environment_key(
      run.organisation_id,
      environment_ref,
      machine,
      egress ++ provider,
      provider ++ [instance_host()]
    )
  end

  defp egress_hosts(document) do
    case Jason.decode!(document) do
      %{"security_policy" => %{"egress" => egress}} when is_map(egress) ->
        List.wrap(egress["allow"]) ++ List.wrap(egress["allow_first"])

      _none ->
        []
    end
  end

  @doc false
  # environment_exists?/2 is whether an environment record of `run`'s organisation has
  # an image under `name` in the registry.
  @spec environment_exists?(map, String.t()) :: boolean
  def environment_exists?(run, name), do: is_binary(existing_environment(run, name))

  # The image an environment record of `run`'s organisation has under `name` in the
  # registry, the one built last, nil for none. The prefix has no `%` or `_`: a registry
  # address and a name of the layout have neither.
  defp existing_environment(run, name) do
    prefix = "#{Registry.service()}/#{name}@"

    Repo.one(
      from e in Record,
        where: e.organisation_id == ^run.organisation_id and like(e.image, ^"#{prefix}%"),
        order_by: [desc: e.built_at, desc: e.id],
        limit: 1,
        select: e.image
    )
  end

  # The run's registry credentials: `registry`, then, for a build, `registry_build`.
  defp entries(run), do: Enum.map(credentials(run), &entry(run, &1))

  defp entry(run, kind) do
    build_only = if kind == :registry_build, do: [{"build_only", true}], else: []

    Jason.OrderedObject.new(
      [{"name", Credential.name(kind)}] ++
        build_only ++
        [
          {"apply",
           [
             Jason.OrderedObject.new([
               {"hosts", [instance_host()]},
               {"scheme", "basic"},
               {"username", Credential.username(run, kind)},
               {"paths", [token_path()]}
             ])
           ]}
        ]
    )
  end

  defp paths(run, names) do
    base = ["/v2/", "/v2/shared/*"]

    named =
      case names do
        %{target: nil} ->
          []

        %{build?: false, target: target} ->
          [
            "/v2/#{target}/manifests/sha256:*",
            "/v2/#{target}/blobs/*",
            "/v2/#{target}/referrers/*"
          ]

        %{build?: true, target: target, environment: environment} ->
          build_paths(target, run) ++
            if(is_binary(environment), do: build_paths(environment, run), else: [])
      end

    base ++ named
  end

  defp build_paths(name, run),
    do: [
      "/v2/#{name}/manifests/#{run.node_run_id}",
      "/v2/#{name}/manifests/sha256:*",
      "/v2/#{name}/blobs/*",
      "/v2/#{name}/referrers/*"
    ]
end
