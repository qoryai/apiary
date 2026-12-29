defmodule Apiary.Runs.WaitingTest do
  # Why a queued run waits (`Apiary.Runs.Waiting.reason/3`), the first reason that applies: its
  # harness walk, no pool ready, no pool for its machine type, another run claimed or handed
  # over that holds its place, its target's environment image, every pool at its limit, runs
  # queued before it, else the pool that has not taken it yet. And the waits on its model
  # keys that the rows of a list read for many runs at once (`starts_all/3`). Not async: a machine type
  # and the instance's pool are the instance's.
  use Apiary.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Apiary.AccessKeysFixtures
  import Apiary.DispatchedRunsFixtures, only: [walked_claim: 2, workspace_gateway!: 1]
  import Apiary.MachineTypesFixtures
  import Apiary.MemberRunsFixtures
  import Apiary.ModelKeysFixtures
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Dispatches
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Harnesses.RunHarness
  alias Apiary.Runs.Waiting

  @moduletag needs: :factory

  setup do
    %{scope: scope} = sign_up_fixture()
    %{scope: scope}
  end

  # A workspace pool with an enrolled key, through the workspace's gateway.
  defp ready_pool!(scope, attrs \\ %{}) do
    workspace_gateway!(scope)
    pool = pool_fixture(scope, attrs)
    %{access_key: key} = enrolled_key_fixture(scope, pool)
    {pool, key}
  end

  defp queue!(scope, attrs \\ %{}) do
    work_item = work_item_fixture(scope, attrs)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    # With the workflow model a run waits for its harness walk, which no adapter reads here.
    :ok = Apiary.DispatchedRunsFixtures.walks_resolved!()
    run
  end

  defp reason(%DispatchRun{id: id}), do: Waiting.reason(Repo.get!(DispatchRun, id))

  # A work item whose first take in has a run claimed under `key`, and whose second take in
  # has a run waiting, both of which write its place: `{active, waiting}`.
  defp active_run!(scope, key) do
    work_item = work_item_fixture(scope)
    active = writer!(work_item, 1)
    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(key, Dispatches.now())
    assert id == active.id
    {active, writer!(work_item, 2)}
  end

  # A run of take in `take_in` of the work item whose walk resolved with access `write`.
  defp writer!(work_item, take_in) do
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, take_in) end)
    Apiary.DispatchedRunsFixtures.walk_resolved!(run, access_level: :write)
    run
  end

  # A run queued on the type `large`, whose spec no offer of `pool` fits.
  defp no_fit!(scope, pool) do
    run = queue!(scope)

    Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
      set: [machine_type: "large", machine_spec: spec(), machine_type_was_default: false]
    )

    with_offers(pool, [spec(%{arch: "arm64"})])
    run
  end

  test "with nothing else in its way, the pool that has not taken it yet", %{scope: scope} do
    {pool, _key} = ready_pool!(scope, %{name: "build-pool"})
    run = queue!(scope)
    assert reason(run) == {:pool, pool.name}
  end

  test "with runs of the workspace queued before it, how many", %{scope: scope} do
    ready_pool!(scope)
    first = queue!(scope)
    second = queue!(scope)
    third = queue!(scope)

    assert {:pool, _name} = reason(first)
    assert reason(second) == {:behind, 1}
    assert reason(third) == {:behind, 2}
  end

  test "a run that waits for variables is not counted before it", %{scope: scope} do
    ready_pool!(scope)
    first = queue!(scope)
    second = queue!(scope)
    assert reason(second) == {:behind, 1}

    Repo.update_all(from(r in DispatchRun, where: r.id == ^first.id),
      set: [waits_for_variables: ["SITE_URL"]]
    )

    assert {:pool, _name} = reason(second)
  end

  test "while its harness walk is not resolved, the harness, before any other reason",
       %{scope: scope} do
    run = queue!(scope)

    Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
      set: [state: :pending, origin: nil]
    )

    assert reason(run) == :harness

    Repo.update_all(from(h in RunHarness, where: h.dispatch_run_id == ^run.id),
      set: [state: :resolved, origin: :none]
    )

    assert reason(run) == :no_pool
  end

  test "while a member has its work item, the member, before any other reason", %{
    scope: scope
  } do
    work_item = work_item_fixture(scope)
    {:ok, run} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
    other = queue!(scope)
    {pool, _key} = ready_pool!(scope)
    name = Apiary.Accounts.User.short_name(scope.user.email)
    held = with_member!(work_item, scope.user)

    assert reason(run) == {:member, %{name: name, you: false}}

    # Whether the member reads it.
    now = DateTime.utc_now()

    for {reader, you?} <- [
          {nil, false},
          {Apiary.AccountsFixtures.user_fixture(), false},
          {scope.user, true}
        ] do
      member = {:member, %{name: name, you: you?}}
      assert Waiting.reason(Repo.get!(DispatchRun, run.id), now, reader) == member
      assert Waiting.starts_all([run.id, other.id], now, reader) == %{run.id => member}
    end

    # A work item that ended counts no member, nor does one whose member's account is gone.
    Repo.update!(Ecto.Changeset.change(held, state: :undone))
    refute match?({:member, _member}, reason(run))
    held |> Repo.reload!() |> Ecto.Changeset.change(state: :exploring) |> Repo.update!()
    Repo.update!(Ecto.Changeset.change(held, member_id: nil))
    assert reason(run) == {:pool, pool.name}
  end

  test "while a member has its work item, no machine type is unserved", %{scope: scope} do
    {pool, _key} = ready_pool!(scope)
    run = no_fit!(scope, pool)
    work_item = Repo.get!(Apiary.WorkItems.WorkItem, run.work_item_id)

    assert Apiary.MachineTypes.unserved(scope.workspace, work_item.id) == "large"
    with_member!(work_item, scope.user)
    assert Apiary.MachineTypes.unserved(scope.workspace, work_item.id) == nil
  end

  test "with no pool ready, no pool", %{scope: scope} do
    run = queue!(scope)
    assert reason(run) == :no_pool
  end

  test "with no ready pool that starts its machine type, the type's key and the first pool",
       %{scope: scope} do
    {pool, _key} = ready_pool!(scope)

    machine_type_fixture(%{
      name: "large",
      vcpus: 4,
      memory_mib: 16_384,
      disk_gib: 60,
      arch: "amd64"
    })

    run = queue!(scope)

    Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
      set: [machine_type: "large", machine_spec: spec(), machine_type_was_default: false]
    )

    with_offers(pool, [spec(%{arch: "arm64"})])
    assert reason(run) == {:no_fit, "large", pool.name}
  end

  test "with no pool that starts its machine type, a workspace's pool named Qory Pool by its name",
       %{scope: scope} do
    {pool, _key} = ready_pool!(scope, %{name: "Qory Pool"})
    machine_type_fixture(%{name: "large"})
    run = no_fit!(scope, pool)
    assert reason(run) == {:no_fit, "large", "Qory Pool"}
  end

  # An environment image is built and stored through the registry.
  @tag needs: [:factory, :registry]
  test "held on the run that builds its target's environment image, with that run; with none live, not held",
       %{scope: scope} do
    {pool, key} = ready_pool!(scope)
    collection = collection_fixture(scope)
    target = %{target_system: collection.target_system, target_path: collection.target_path}

    # No run builds the image yet: the first run is not held, and the claim gives it the
    # build.
    first = queue!(scope, target)
    assert reason(first) == {:pool, pool.name}

    assert {:ok, %{run: %DispatchRun{id: id}, registered: registered}} =
             walked_claim(key, Dispatches.now())

    assert id == first.id
    assert DispatchRun.builds?(Repo.get!(DispatchRun, id))

    # The next run of the target waits on it.
    second = queue!(scope, target)
    number = registered.number
    public_id = registered.public_id

    assert {:image, path, {:running, %{number: ^number, public_id: ^public_id}}} =
             reason(second)

    assert path == collection.target_path

    # A work item whose targets are its target rows has empty target columns: the run
    # waits on the build of the target it runs in.
    target_in_rows!(Repo.get!(Apiary.WorkItems.WorkItem, second.work_item_id))
    assert {:image, ^path, {:running, %{number: ^number}}} = reason(second)
  end

  @tag needs: [:factory, :registry]
  test "held on a build under a new prebuild image while an image under the old one is stored",
       %{scope: scope} do
    {_pool, key} = ready_pool!(scope)
    collection = collection_fixture(scope)
    target = %{target_system: collection.target_system, target_path: collection.target_path}
    _first = queue!(scope, target)
    assert {:ok, %{registered: registered}} = walked_claim(key, Dispatches.now())

    # The record keeps an image of the collection's ref built under another prebuild
    # image, which serves no claim of the pool that builds now.
    now = DateTime.utc_now()

    {1, _rows} =
      Repo.update_all(
        from(e in Apiary.Environments.Record, where: e.source_collection_id == ^collection.id),
        set: [
          image:
            Apiary.DispatchedRunsFixtures.registry_image(
              scope.organisation.id,
              String.duplicate("7", 64)
            ),
          size: 1_048_576,
          commit: "4b7d0a3f",
          built_at: now,
          reported_ref: collection.environment_ref,
          built_ref: collection.environment_ref,
          built_target_system: collection.target_system,
          built_target_path: collection.target_path,
          prebuild_image:
            "registry.example.com/prebuild/base@sha256:" <> String.duplicate("9", 64)
        ]
      )

    second = queue!(scope, target)
    number = registered.number
    assert {:image, _path, {:running, %{number: ^number}}} = reason(second)
  end

  test "while another run that writes its place is claimed, that run by its number; once it ends, not",
       %{scope: scope} do
    {pool, key} = ready_pool!(scope)
    {active, waiting} = active_run!(scope, key)
    assert reason(waiting) == {:place_run, registered(active)}

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^active.id),
        set: [state: :ended, end_cause: :run_ended]
      )

    assert reason(waiting) == {:pool, pool.name}
  end

  # The claimed run uses the pool's one machine: a free machine does not start the run
  # while that run is active, so that run comes before the pool's limit.
  test "while another run that writes its place is active, that run before every pool at its limit",
       %{scope: scope} do
    {_pool, key} = ready_pool!(scope, %{instance_limit: 1})
    {active, waiting} = active_run!(scope, key)
    assert reason(waiting) == {:place_run, registered(active)}
  end

  test "a run that reads waits for no run that holds its place", %{scope: scope} do
    {pool, key} = ready_pool!(scope)
    {_active, waiting} = active_run!(scope, key)
    Apiary.DispatchedRunsFixtures.walk_resolved!(waiting, access_level: :read)
    assert reason(waiting) == {:pool, pool.name}
  end

  # The work item's claimed run builds its target's environment image: the waiting run of
  # the work item, which writes its place, waits for that run, not for the image.
  @tag needs: [:factory, :registry]
  test "while another run that writes its place builds the image, that run before the image",
       %{scope: scope} do
    {_pool, key} = ready_pool!(scope)
    collection = collection_fixture(scope)

    work_item =
      work_item_fixture(scope, %{
        target_system: collection.target_system,
        target_path: collection.target_path
      })

    active = writer!(work_item, 1)
    assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(key, Dispatches.now())
    assert id == active.id
    assert DispatchRun.builds?(Repo.get!(DispatchRun, id))

    waiting = writer!(work_item, 2)
    assert reason(waiting) == {:place_run, registered(active)}
  end

  # A run of another work item queued after a run that waits for the run that holds its
  # place: that run is not one the pool would take first, so it is not counted before it.
  test "runs that wait for a run that holds their place are not counted as queued before it",
       %{scope: scope} do
    {pool, key} = ready_pool!(scope)
    {_active, _waiting} = active_run!(scope, key)
    later = queue!(scope)
    assert reason(later) == {:pool, pool.name}
  end

  # The number and public id of the run registered for the run of the queue `dispatch_run`.
  defp registered(%DispatchRun{id: id}) do
    %Apiary.Runs.Run{number: number, public_id: public_id} =
      Repo.get_by!(Apiary.Runs.Run, dispatch_run_id: id)

    assert is_integer(number)
    %{number: number, public_id: public_id}
  end

  test "with every pool at its limit, the pool, its machines in use and its limit",
       %{scope: scope} do
    {pool, key} = ready_pool!(scope, %{instance_limit: 1})
    queue!(scope)
    assert {:ok, %{run: %DispatchRun{}}} = walked_claim(key, Dispatches.now())

    run = queue!(scope)
    assert reason(run) == {:busy, pool.name, 1, 1}
  end

  @tag needs: [:factory, :secrets]
  test "while every key of its model providers is in cooldown, the provider and the first end",
       %{scope: scope} do
    {_pool, _key} = ready_pool!(scope)

    {:ok, main} =
      Apiary.Connections.create_provider(scope, %{
        provider: "anthropic",
        name: "Team keys",
        keys: [
          %{value_id: "main", value: "sk-ant-waiting-main"},
          %{value_id: "spare", value: "sk-ant-waiting-spare"}
        ]
      })

    {:ok, fallback} =
      Apiary.Connections.create_provider(scope, %{
        provider: "anthropic",
        name: "Spare keys",
        keys: [%{value_id: "main", value: "sk-ant-waiting-fallback"}]
      })

    {:ok, _choice} =
      Apiary.ModelChoicesFixtures.put_choice(scope, :workspace, %{
        provider: main.public_id,
        fallbacks: [Apiary.ModelChoicesFixtures.fallback_attrs(fallback)]
      })

    run = queue!(scope)
    cooling!(main, in_seconds(3600))

    # The fallback has a free key: the run does not wait for a key.
    assert {:pool, _name} = reason(run)

    # The fallback's key leaves its cooldown first: the reason has its provider and end.
    first = in_seconds(1800)
    cooling!(fallback, first)
    assert {:cooldown, "Spare keys", until} = reason(run)
    assert DateTime.compare(until, first) == :eq
  end

  test "while it waits for the report of the run it continues, until the wait's end",
       %{scope: scope} do
    {pool, _key} = ready_pool!(scope)
    run = queue!(scope)
    until = in_seconds(600)

    Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
      set: [report_wait_until: until]
    )

    assert {:report_wait, at} = reason(run)
    assert DateTime.compare(at, until) == :eq

    Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
      set: [report_wait_until: in_seconds(-1)]
    )

    assert reason(run) == {:pool, pool.name}
  end

  # A provider of another organisation than the run's, left from when an operator
  # managed whole organisations.
  @tag needs: [:factory, :secrets]
  test "while every key of another organisation's provider is in cooldown, the first end alone",
       %{scope: scope} do
    {_pool, _key} = ready_pool!(scope)
    %{scope: other} = sign_up_fixture()

    {:ok, theirs} =
      Apiary.Connections.create_provider(other, %{
        provider: "anthropic",
        name: "Other keys",
        keys: [%{value_id: "main", value: "sk-ant-waiting-other"}]
      })

    run = queue!(scope)

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run.id),
        set: [model_provider_ids: [theirs.id]]
      )

    first = in_seconds(1800)
    cooling!(theirs, first)
    assert {:cooldown, nil, until} = reason(run)
    assert DateTime.compare(until, first) == :eq
  end

  describe "the instance's pool" do
    setup do
      gateway = instance_gateway_fixture()
      installed_key_fixture(gateway)
      pool = instance_pool_fixture(%{instance_limit: 1})
      %{access_key: key} = installed_key_fixture(pool)
      %{key: key, pool: pool}
    end

    test "with no offer that fits the machine type, the instance's pool by its place",
         %{scope: scope, pool: pool} do
      machine_type_fixture(%{name: "large"})
      run = no_fit!(scope, pool)
      assert reason(run) == {:no_fit, "large", :instance}
    end

    test "is Qory Pool, and at its limit has no numbers", %{scope: scope, key: key} do
      first = queue!(scope)
      assert reason(first) == {:pool, "Qory Pool"}

      assert {:ok, %{run: %DispatchRun{}}} = walked_claim(key, Dispatches.now())
      run = queue!(scope)
      assert reason(run) == {:busy, :instance}
    end
  end

  describe "needs_person?/1" do
    test "is whether no pool is ready or fits the run, whoever has the work item",
         %{scope: scope} do
      run = queue!(scope)
      assert Waiting.needs_person?(run)

      {pool, _key} = ready_pool!(scope)
      refute Waiting.needs_person?(run)

      run = no_fit!(scope, pool)
      with_member!(Repo.get!(Apiary.WorkItems.WorkItem, run.work_item_id), scope.user)
      assert Waiting.needs_person?(Repo.get!(DispatchRun, run.id))
    end

    @tag needs: [:factory, :secrets]
    test "is whether each model key needs a new value, not a wait for one", %{scope: scope} do
      ready_pool!(scope)
      provider = provider!(scope, "Team keys", [%{value_id: "main", value: "sk-ant-starts-new"}])
      run = queue!(scope) |> waits_on!([provider.id])
      run = Repo.get!(DispatchRun, run.id)
      refute Waiting.needs_person?(run)

      cooling!(provider, in_seconds(3600))
      refute Waiting.needs_person?(run)

      key = run_key!(scope, key_value!(provider, "main"))
      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)
      assert Waiting.needs_person?(run)
    end
  end

  describe "starts_all/3" do
    # The queued run waits on the providers `ids`.
    defp waits_on!(run, ids) do
      {1, _rows} =
        Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
          set: [model_provider_ids: ids]
        )

      run
    end

    defp provider!(scope, name, keys) do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{provider: "anthropic", name: name, keys: keys})

      provider
    end

    # The queries `fun` sends to the database from this process.
    defp queries(fun) do
      parent = self()
      handler = "waiting-queries-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:apiary, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == parent, do: send(parent, {:query, meta.query})
        end,
        nil
      )

      try do
        fun.()
      after
        :telemetry.detach(handler)
      end

      Stream.repeatedly(fn -> receive(do: ({:query, q} -> q), after: (0 -> nil)) end)
      |> Enum.take_while(& &1)
    end

    test "of no runs is empty, and reads nothing" do
      assert queries(fn -> assert Waiting.starts_all([]) == %{} end) == []
    end

    test "a run that waits for the report of the run it continues waits until its end, then not",
         %{scope: scope} do
      run = queue!(scope)
      until = in_seconds(600)

      Repo.update_all(from(d in DispatchRun, where: d.id == ^run.id),
        set: [report_wait_until: until]
      )

      assert %{} = starts = Waiting.starts_all([run.id])
      assert {:report_wait, at} = starts[run.id]
      assert DateTime.compare(at, until) == :eq

      # Past its end, it no longer waits for the report.
      assert Waiting.starts_all([run.id], DateTime.add(until, 1)) == %{}
    end

    @tag needs: [:factory, :secrets]
    test "runs on the same model providers have the first end of their cooldown, read once",
         %{scope: scope} do
      provider = provider!(scope, "Team keys", [%{value_id: "main", value: "sk-ant-starts-main"}])
      first = queue!(scope) |> waits_on!([provider.id])
      second = queue!(scope) |> waits_on!([provider.id])
      until = in_seconds(3600)
      cooling!(provider, until)

      one = queries(fn -> Waiting.starts_all([first.id]) end)
      both = queries(fn -> Waiting.starts_all([first.id, second.id]) end)
      assert length(both) == length(one)

      starts = Waiting.starts_all([first.id, second.id])
      assert {:cooldown, "Team keys", at} = starts[first.id]
      assert DateTime.compare(at, until) == :eq
      assert starts[second.id] == starts[first.id]

      # Past the cooldown's end, the runs no longer wait on their keys.
      assert Waiting.starts_all([first.id, second.id], DateTime.add(until, 1)) == %{}
    end

    @tag needs: [:factory, :secrets]
    test "a run whose keys were all rejected waits for a new value of one",
         %{scope: scope} do
      provider = provider!(scope, "Team keys", [%{value_id: "main", value: "sk-ant-starts-new"}])
      value = key_value!(provider, "main")
      key = run_key!(scope, value)
      run = queue!(scope) |> waits_on!([provider.id])
      now = DateTime.utc_now()
      :ok = Apiary.ModelKeys.reject([key], [%{credential: "model-1", at: now}], now)

      assert %{} = starts = Waiting.starts_all([run.id])
      assert {:new_key, provider_id, %{id: id}} = starts[run.id]
      assert provider_id == provider.public_id
      assert id == value.id
    end

    @tag needs: [:factory, :secrets]
    test "a run whose sign-in must be signed in again waits for it", %{scope: scope} do
      {:ok, provider} =
        Apiary.Connections.create_provider(scope, %{
          provider: "openai-subscription",
          name: "Team sign-ins",
          keys: [
            %{
              value_id: "main",
              value: device_login(tokens: login_tokens(tag: "starts", expires_in: 3600))
            }
          ]
        })

      value = key_value!(provider, "main")
      run = queue!(scope) |> waits_on!([provider.id])

      Repo.update_all(
        from(l in Apiary.ModelKeys.Login, where: l.secret_value_id == ^value.id),
        set: [state: "sign_in_needed", sign_in_cause: "refresh_token_expired"]
      )

      assert %{} = starts = Waiting.starts_all([run.id])
      assert {:sign_in, provider_id, %{id: id}} = starts[run.id]
      assert provider_id == provider.public_id
      assert id == value.id
    end

    @tag needs: [:factory, :secrets]
    test "a run with a free key, a run with no model provider and a run no longer waiting are not in it",
         %{scope: scope} do
      {_pool, key} = ready_pool!(scope)
      provider = provider!(scope, "Team keys", [%{value_id: "main", value: "sk-ant-starts-free"}])
      claimed = queue!(scope) |> waits_on!([provider.id])
      assert {:ok, %{run: %DispatchRun{id: id}}} = walked_claim(key, Dispatches.now())
      assert id == claimed.id

      free = queue!(scope) |> waits_on!([provider.id])
      none = queue!(scope) |> waits_on!([])

      assert Waiting.starts_all([claimed.id, free.id, none.id]) == %{}
    end
  end
end
