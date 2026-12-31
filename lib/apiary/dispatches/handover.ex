defmodule Apiary.Dispatches.Handover do
  @moduledoc false

  # A node pool's starter on a dispatch its pool claimed (the provisioner contract,
  # `contracts/provisioner/v1`), and the run a claim registers. `Apiary.Dispatches` calls
  # `register/2` inside its claim's transaction for the run the claim took, and delegates
  # `dispatched/3`, the starter started the machine for the dispatch
  # (`dispatched.schema.json`), here.
  #
  # ## What `dispatched/3` and a release ask first
  #
  # A `dispatch_id` not of a dispatch's shape is `{:error, :forbidden}`, looked up nowhere.
  # Then, in one transaction:
  #
  #   1. the key read again as a request's verification reads it
  #      (`Apiary.Dispatches.current_key/1`): revoked, of a pool deleted, or of a place out
  #      of use since, `{:error, :unauthorized}`;
  #   2. the dispatch by its public id, read without a lock, and the action,
  #      `dispatch.dispatched` or `dispatch.release`, asked of it (`Apiary.Access`): an
  #      unknown dispatch, one another pool claimed and any refusal of the key are one
  #      answer, `{:error, :forbidden}`, so nobody learns whether an id exists;
  #   3. the slots due freed for the dispatch's run (`Apiary.Dispatches.Slots.free/2`), so
  #      a lease that lapsed and was not yet swept lapses now, before anything is judged:
  #      its run waits again;
  #   4. the run of the queue locked `FOR UPDATE` (`Apiary.Dispatches.RunEnd.lock/1`), then
  #      the dispatch, and the clock read once both are held;
  #   5. a dispatch that ended, or of a run that ended, is `{:error, :gone}`.
  #
  # The release asks the same, in the same transaction (`transact/5`), and holds one row
  # between steps 2 and 3: its run's work item
  # (`Apiary.Dispatches.Release`).
  #
  # ## `dispatched/3`
  #
  # Then a dispatch handed over is `:ok`: the first `dispatched` sets `dispatched_at`, the
  # job's `external_*` and `vendor_machine_type`, the vendor's type of the machine, when
  # the body has them, and a later one changes nothing, whatever the clock. A dispatch
  # not handed over whose lease lapsed, `stale_at` set or the clock at or past
  # `lease_until`, is `{:error, :lease_expired}`. Else the `dispatched` sets
  # `dispatched_at`, the job's `external_*` and `vendor_machine_type`, and hands the
  # dispatch over: `handed_over_at` the clock, the run of the queue `handed_over`. From
  # then on the dispatch keeps no lease: it never goes stale, and its slot stays held
  # until its run ends (`Apiary.Dispatches.RunEnd`) and the starter reports its machine
  # `gone` (`Apiary.Dispatches.Slots`). A `dispatched` refused, `gone` or
  # `lease_expired`, shows that a machine was started all the same: its time is kept in
  # `late_machine_at`, and the slot is taken back until that report
  # (`Apiary.Dispatches.Slots.late_machine/2`).
  # The run counts toward its pool's
  # limit by its dispatch, never as an instance (`Apiary.Nodes.instances_in_use/2`). Once
  # the first `dispatched` commits, the run the claim registered is broadcast as changed
  # (`Apiary.Runs.broadcast_changed/1`).
  #
  # ## At the claim: `register/2`
  #
  # For the run of the queue the claim took and its dispatch, the first of these that
  # applies:
  #
  #   1. what the run is formed from, which the claim cannot form: the run of the queue
  #      and its dispatch end, in the claim's transaction, with a cause the run of the
  #      queue keeps, a stale dispatch of it `run_ended`, and the slot the dispatch took is
  #      freed once (`end_claimed/3`); the claim then takes the next waiting run. Run
  #      variables of the target, and of the further paths its runs also read where the
  #      workspace's domain has a label for them (`Apiary.Targets.further_repositories/1`),
  #      that break the domain's rules (`Apiary.Lingo.Domain.run_variables/3`), or a
  #      further path that is not one of the collections of the target's adapter
  #      (`Apiary.Targets.further_collections/2`), end it `variables_invalid`. So do the
  #      variables of the run from its workspace and target
  #      (`Apiary.Variables.for_run_with_secrets/2`), when its chain sets more than 63 variables and
  #      secrets, or they take more than 64 KiB, with the count or the size kept as `end_detail`; an explore run whose
  #      work item's ticket is no longer kept, `ticket_gone`; one whose input cannot be
  #      formed (`Apiary.Dispatches.Inputs`), or
  #      whose work item has no target in a domain that requires one
  #      (`Apiary.Lingo.Domain.target_required?/1`), is no test work item and is not
  #      at Explore, `inputs_invalid`, with the input and the rule it breaks in the log
  #      (`inputs_ended/4`); a run of a stage whose workflows share one run, whose
  #      workflows would run with access levels that one run cannot have, with the levels
  #      their harness declares now (`Apiary.Stages.shared_access/1`),
  #      `shared_access_differs`; a run
  #      of such a stage whose workflows' model choices no longer fit one run
  #      (`Apiary.Stages.shared_models/1`), `too_many_providers`,
  #      `model_choice_missing` or `session_key_missing`; an
  #      explore run of the Qory harness or of the built-in one,
  #      whose read of the harness for the claim failed (`at_claim/4`),
  #      `harness_unresolved`; an explore run whose model choice cannot be formed
  #      (`Apiary.Dispatches.RunSettings`):
  #      `provider_gone`, `runtime_unserved`, `key_gone` or `model_gone`; and, checked
  #      last, with the features `factory` and `secrets` on, an explore run whose model
  #      choice has a provider whose key may not be sealed for the gateway
  #      (`Apiary.Runs.ProviderCredential.sealable_to?/3`): `secrets_not_allowed`, as such
  #      a gateway never receives the run's model key, and the run never starts on a model
  #      nobody chose. Before that check, a run whose work entry comes from a collection
  #      of an adapter that declares apply items, while the collection ended, its
  #      connection is not connected, or the target path is one the apply items refuse,
  #      ends `target_access_gone` (`Apiary.Runs.RunCredentials.form_work/4`, which picks
  #      that collection: one that can change the run's target). The
  #      same check ends a run with write access and no work item `write_without_work_item`,
  #      as it has no branch to limit its push credential to. A run whose change request
  #      it may not write to ends `change_request_unwritable`
  #      (`Apiary.Dispatches.WritableChanges`,
  #      `Apiary.Runs.RunCredentials.change_request_entries/6`). A run
  #      with a work credential entry also ends `secrets_not_allowed` when the gateway may
  #      not receive its secrets (`Apiary.Gateways.receives_secrets?/2`), whatever the
  #      features and its model choice, and so does a run that receives a stored secret
  #      (`Apiary.Runs.RunSecrets.form/2`), with the features `factory` and `secrets` on.
  #      A run whose secrets with hosts take more of the 16 credentials than the run has
  #      left ends `variables_invalid`, `hosts_<count>_<room>`;
  #   2. the run key cannot be made for the gateway's address
  #      (`Apiary.Runs.Registration.issue_grant/3`), the run settings take more than 64
  #      KiB, the input does not fit 1 MiB with every comment left out, the run's model
  #      choices changed while the claim read them, or anything else fails:
  #      `{:error, :unavailable}`, and the claim's transaction rolls back. Where the check
  #      of its model provider's settings ran out of time or crashed
  #      (`Apiary.Connections.provider/1`), the claim leaves the run waiting, as for keys
  #      in cooldown, with its `model_provider_ids` as they were, logs it, and takes the
  #      next run.
  #
  # Else the run is registered, as a registration through the gateway by the pool, on the
  # run record written when it was queued, which keeps its id, its number and its queue
  # time (`Apiary.Dispatches.Queued`): `pending`, its `node_run_id` the run's `run_id`, on
  # the pool, its instance the run's `run_id` too, under the pool's key, its labels the
  # target's (`Apiary.Lingo.Domain.target_labels/1`) and, where the domain has one and
  # gives the run variables, the label of its paths (`Apiary.Lingo.Domain.paths_label/1`)
  # with its QORY_RUN_REPOSITORIES as the value, `about` the step and, for an explore run,
  # its work item, its run variables (`registration_variables`: the domain's, and the
  # variables of its workspace and target as they are at the claim, `Apiary.Variables.for_run/2`; none where there are none), for a
  # continuation of a paused run its `resume` (`Apiary.Runs.Transcript.resume_at_claim/2`,
  # none where the run's runtime is not that of the session that paused), its registration
  # digest the SHA-256 of the claim's body, with no heartbeat interval, no answer digest
  # and no contract version until its attach; with the gateway and a run code in place of
  # a run key (`Apiary.Runs.RunCode`): the code's SHA-256, its expiry 15 minutes after the
  # claim, the grant its run key will be made from at the code's redemption,
  # `run_key_issued_at` the claim and `attach_by` the code's expiry. A run key of the
  # grant is made all the same, and given to nobody, so a grant no run key can be made for
  # refuses the claim as step 2 says. The run key's instance id is the run's id. A run
  # with a work credential entry has it stored with the run
  # (`Apiary.Runs.RunCredentials.insert!/2`). With the features `factory` and `secrets`
  # on, a run has one row stored with it for each stored secret it receives
  # (`Apiary.Runs.RunSecrets.insert_all!/2`). The dispatch stays
  # claimed, and so does the run of the queue.
  #
  # The documents of a run the claim gave the build of its target's environment image
  # (`Apiary.Dispatches.DispatchRun.builds?/1`) have `build`: the `environment_ref` it
  # builds, its destinations in the registry, `image_destination`, and
  # `environment_destination` or `environment_image`
  # (`Apiary.Registry.RunAccess.destinations/1`), and `largest_prebuilt_image_bytes` where
  # the instance has a largest prebuilt image; and `must_understand` lists `/build`
  # (`ApiaryWeb.Contract.DispatchAnswer`). Its target is made in its workspace where the
  # workspace has no row of it. Its registered run is given no image
  # (`configured_image` nil), and its run configuration names none
  # (`Apiary.Policy.ComposedConfiguration`).
  #
  # An explore run has `run_settings` (`Apiary.Dispatches.RunSettings`), and keeps them on
  # its registered run, with, where it is given its provider's key, the provider's row id,
  # its keys' secret's row id, its model keys in their order, the provider's chain and the
  # API of the provider the run uses; later reads take those,
  # never the choices. Where every key of the choice's provider, of the default step
  # under a workflow's override, and of each fallback that forms is in cooldown, the
  # claim registers nothing once the checks of step 1 pass: `register/2` returns
  # `{:wait, provider_ids}`, and the run waits again for those providers and each later
  # step whose settings check ran out of time or crashed
  # (`Apiary.Dispatches`). Where the check of the settings of the choice's provider ran
  # out of time or crashed, `register/2` returns `{:wait, provider_ids}` with the run's
  # `model_provider_ids` as they were, and the run waits again too. After `run_settings`,
  # its documents have the members about its first session (`session_members/3`):
  # `time_limit_minutes`, its workflow's time limit, `shared_run`, `base_held` and
  # `unfinished_held` where true, `session_access` where the run's entry in a shared stage
  # sets `access`, and `type_settings`, the type settings of the workspace's domain, where
  # the domain has type settings. For a run of a stage with `shared_run: true`, the claim keeps the settings
  # of each entry of the stage on the run it registers and writes the run's first session
  # (`Apiary.Stages.claim_sessions!/5`), which each later session reads; for a run of any
  # other stage whose documents have `shared_run` true, as its work item has a change
  # request, it keeps the same of the run's one entry. For a run of a process that starts
  # besides at take in, it keeps them for the process's workflow where it can have its
  # model and key in the run, whose keys and time the claim counts, and records it
  # where it did not keep it (`RunSettings.build/2`, `list`).
  # Its input is
  # formed with the name of the workspace's domain (`Apiary.Lingo.Domain.name/1`) and the
  # run's target, or none for an explore run whose work item has none, and takes what the
  # rest of the run's documents leave of their limit: it leaves out its oldest comments
  # first (`comments_omitted`). The documents' limit is what the 201 to the code's
  # redemption leaves them within 1 MiB, the rest of that 201 measured with a run key of
  # the run's grant, less 1,024 bytes. The claim encodes the documents once and keeps the
  # bytes on the registered run (`runs.run_documents`); the answer to every redemption
  # contains those bytes as they are.
  #
  # An explore run of the Qory harness (`Apiary.Harnesses.Qory`), or of the built-in one,
  # has in its documents the harness at the commit its `ref` is at when the claim reads it,
  # with one live read of the repository before the claim's transaction
  # (`Apiary.Dispatches.HarnessReads`), never from the commits Qory Apiary keeps; its
  # walk's pin records that commit. A run of a harness repository has in its documents the
  # commit its walk's pin records, which is the newest one of a branch when the claim
  # reads it.
  #
  # The documents of a run of the step workflow with access `write` have `deliver`: the
  # types that the run's harness delivers (`delivered/1`). The claim checks the
  # documents with `ApiaryWeb.Contract.DocumentsCheck.check/1` before it keeps them
  # (`checked/1`).
  #
  # **The registered run lives as long as the claim.** While its run of the queue is
  # claimed, a registered run has neither attached nor had its code redeemed. When the run
  # of the queue leaves `claimed` other than by its handover, in the same transaction:
  #
  #   - its lease lapsed (`Apiary.Dispatches.Slots`) or its starter released it
  #     (`Apiary.Dispatches.Release`): the registered run ends failed, `lease_lapsed` or
  #     `machine_not_made`, and leaves the run of the queue (`fail_start/3`);
  #   - its work item was closed (`Apiary.Dispatches.cancel_for_close/2`): the registered
  #     run ends cancelled, `closed`, and keeps its number (`Apiary.Dispatches.Queued`).
  #
  # Either way the code redeems no more. A run that waits again has a new run record, with
  # the next number (`Apiary.Dispatches.Queued.requeue!/2`), which the claim that takes it
  # next registers, with a new code. A dispatch is handed over at its
  # first `dispatched`, or at the first redemption of its run code
  # (`Apiary.Runs.RunCode.redeem/2`), whichever comes first.
  #
  # A refusal of `dispatched/3` commits what the lapse of step 3 wrote. Once the
  # transaction commits, the workspaces whose queue or slots changed are told. An
  # exception in the transaction rolls it back, is logged by its module alone, never the
  # key or the body, and is `{:error, :unavailable}`. The telling, after the commit, never
  # changes the answer: a failure of it is logged by its module, or its kind, alone.
  #
  # Locks of `register/2`, after those the claim holds (`Apiary.Dispatches`: the pool's
  # row, the gateway's row `FOR SHARE`, the records a lapse needs, the run of the queue it
  # took, and the dispatch it wrote): the rows of the model providers an explore run's
  # choices name `FOR SHARE`, then the rows of their keys' secrets `FOR SHARE`
  # (`Apiary.Dispatches.RunSettings`), then the rows of the stored secrets the run
  # receives `FOR SHARE`, by id (`Apiary.Secrets.run_secrets/3`), then the run record
  # `FOR UPDATE`, updated, then the run's key rows inserted (`run_model_keys`), whose
  # foreign keys take the provider and secret rows `FOR KEY SHARE`, already held, and its
  # stored secrets (`run_secrets`), whose foreign keys take those secrets' rows `FOR KEY SHARE`,
  # already held. A write of a secret takes the secret's row alone of all these rows, so
  # it and a claim take turns at that row. A change of a provider or of its keys
  # locks nothing of the queue, so it and a claim take turns at the provider's row alone.
  # A provider's deletion (`Apiary.Connections.delete_provider/2`) takes the organisation
  # `FOR SHARE` and the integrations lock, neither of which a claim takes, then the
  # provider `FOR UPDATE`; both take the provider's row before its secret's. The one
  # existing `runs` row a claim locks is its queued run, which has no key until the claim
  # writes them, and the deletion's set-null writes touch only rows of ended runs, as a
  # live run fails the deletion: so no deadlock, and only the deletion waits, at the
  # provider's row. The check of a continuation's report window reads key states without
  # a lock and writes nothing. Nothing else is locked: not the pool's connection, its
  # collection, the work item or the workspace.

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Apiary.{
    Access,
    AccessKeys,
    Dispatches,
    Features,
    Gateways,
    InstanceConfig,
    Nodes,
    Repo,
    Runs,
    Targets,
    Variables
  }

  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Accounts.Scope
  alias Apiary.Adapters.Grant

  alias Apiary.Dispatches.{
    Dispatch,
    DispatchRun,
    Inputs,
    Queued,
    RunEnd,
    RunSettings,
    Settle,
    Slots,
    WritableChanges
  }

  alias Apiary.Harnesses.{Qory, RunHarness}
  alias Apiary.Lingo.Domain
  alias Apiary.Nodes.Node
  alias Apiary.Organisations.Workspace
  alias Apiary.Registry.RunAccess

  alias Apiary.Runs.{
    About,
    ModelKey,
    ProviderCredential,
    Registration,
    Run,
    RunCode,
    RunCredential,
    RunCredentials,
    RunSecrets,
    RunVariables,
    Target,
    WorkCredential
  }

  alias Apiary.Stacks.Document
  alias Apiary.WorkItems.WorkItem
  alias ApiaryWeb.Contract.{DispatchAnswer, DocumentsCheck}

  # The causes a claimed run ends for when the claim cannot form what it is made from.
  @unformed [:variables_invalid, :ticket_gone, :inputs_invalid] ++
              RunSettings.causes() ++
              [
                :secrets_not_allowed,
                :target_access_gone,
                :write_without_work_item,
                :shared_access_differs,
                :change_request_unwritable
              ]
  # What the log says when an action's transaction fails.
  @failed %{
    "dispatch.dispatched": "a dispatched could not be recorded",
    "dispatch.release": "a release could not be made"
  }
  # The attach window of the run key made, and given to nobody, at the claim, in seconds.
  @attach_seconds 600
  # The most credentials a run configuration takes (`run-configuration.schema.json`).
  @credentials_max 16
  # The most bytes the 201 to the run code's redemption takes, encoded: 1 MiB, what the
  # gateway's relay passes back.
  @answer_bytes 1_048_576
  # The bytes kept free in that 201 beside what the claim measures: a second key of the
  # server's, should it rotate before the redemption, and the digits of the run key's times.
  @answer_margin 1_024

  @typedoc """
  A run registered at its claim: the registered run, its run code, the address of the
  gateway the claim resolved to, what the run's documents are made from
  (`ApiaryWeb.Contract.DispatchAnswer.documents/1`), and the minutes its machine may live,
  kept on the dispatch.
  """
  @type registered :: %{
          run: Run.t(),
          run_code: String.t(),
          gateway_url: String.t(),
          documents: map,
          machine_lifetime_minutes: pos_integer
        }

  @type refusal ::
          :unauthorized
          | :forbidden
          | :gone
          | :lease_expired
          | :unavailable

  # unformed/0 is every cause a claimed run ends for when the claim cannot form what it
  # is made from, each with the outcome `error`.
  @doc false
  @spec unformed() :: [atom]
  def unformed, do: @unformed

  # dispatched/3 records that the starter started the machine for the dispatch
  # `dispatch_id` of the pool of `access_key`, with the job's `external` and the vendor's
  # `machine_type` (nil for none): the moduledoc.
  @doc false
  @spec dispatched(AccessKey.t(), term, %{
          :external => map | nil,
          optional(:machine_type) => String.t() | nil
        }) ::
          :ok | {:error, refusal}
  def dispatched(%AccessKey{key_id: key_id}, dispatch_id, %{} = meta) do
    if Dispatch.public_id?(dispatch_id) do
      key_id
      |> transact(dispatch_id, :"dispatch.dispatched", nil, fn locked ->
        with :ok <- not_ended(locked),
             {:done, _value, _changed} = done <- record_dispatched(locked, meta) do
          done
        else
          {:refused, _reason} = refused ->
            # A machine was started for a dispatch that takes none: its slot is held
            # again until the machine is reported gone (`Slots.late_machine/2`).
            _held = Slots.late_machine(locked.dispatch, locked.now)
            refused
        end
      end)
      |> answered()
      |> broadcast_dispatched()
    else
      {:error, :forbidden}
    end
  end

  # register/2 registers the run of the queue `claimed.run`, which the claim took, with a
  # run code, through the gateway `claimed.gateway`, inside the claim's transaction:
  # `{:ok, registered}`, `{:ended, workspace_ids}` when the run could not be formed and
  # ended, `{:wait, provider_ids}` when every key of its model choice's provider, of the
  # default step under a workflow's override, and of each fallback that forms is in
  # cooldown (`Apiary.Dispatches.RunSettings`), with those providers and each later step
  # whose settings check ran out of time or crashed, and no
  # run registered, or with the run's `model_provider_ids` when the check of its
  # provider's settings ran out of time or crashed, or `{:error, :unavailable}` (the
  # moduledoc). `claimed` has the key, the dispatch, the run of the queue, the gateway and
  # its workspace, the gateway's active keys, at most two, the clock and the claim's body.
  @doc false
  @spec register(map, DateTime.t()) ::
          {:ok, registered}
          | {:ended, [Ecto.UUID.t()]}
          | {:wait, [Ecto.UUID.t()]}
          | {:error, :unavailable}
  def register(%{run: %DispatchRun{} = dispatch_run} = claimed, %DateTime{} = now) do
    case RunSettings.hold(dispatch_run) do
      :unstable ->
        Logger.error(
          "a claim could not be made: the run's model choices changed while the claim read them"
        )

        {:error, :unavailable}

      held ->
        claimed
        |> Map.merge(%{held: held, now: now})
        |> register_held()
    end
  end

  # The instance's pool's run is in the run's workspace, read here for its grant, its
  # documents and its seal.
  defp register_held(%{gateway: {gateway, nil}, run: %DispatchRun{workspace_id: id}} = locked),
    do: register_held(%{locked | gateway: {gateway, Repo.get!(Workspace, id)}})

  defp register_held(%{gateway: {gateway, workspace}, keys: keys} = locked) do
    pool = locked.key.node

    grant =
      Registration.through_grant(gateway, keys, %{
        run_id: locked.run.run_id,
        workspace: workspace.public_id,
        node_id: pool.public_id,
        instance_id: locked.run.run_id
      })

    # The run key of the grant, given to nobody: the 201 to the code's redemption carries
    # a run key of this grant, as long, and the documents take what the rest leaves.
    issued = Registration.issue_grant(grant, locked.now, @attach_seconds)
    locked = Map.put(locked, :documents_limit, documents_limit(locked.run, issued))

    case locked
         |> formed(workspace)
         |> with_work()
         |> with_secrets(locked.run)
         |> sealable(gateway, locked.run) do
      {:end, cause} ->
        {:ended, end_claimed(locked.run, cause, locked.now)}

      :unavailable ->
        Logger.error("a claim could not be made: the run's documents do not fit their limit")
        {:error, :unavailable}

      :no_destination ->
        Logger.error(
          "a claim could not be made: the run that builds its environment image has no " <>
            "destination in the registry: the instance's registry name could not be made, " <>
            "or the target's collections changed during the claim; the pool claims again"
        )

        {:error, :unavailable}

      :unstable ->
        Logger.error(
          "a claim could not be made: the run's model choices changed while the claim read them"
        )

        {:error, :unavailable}

      {:unchecked, provider} ->
        Logger.warning(
          "a claim skipped the run #{locked.run.run_id}, which waits for a later claim: " <>
            "the check of the settings of its model provider #{provider.public_id} " <>
            "(#{provider.provider_kind}) ran out of time or crashed " <>
            "reason=provider_unchecked"
        )

        {:wait, locked.run.model_provider_ids}

      {:ok, %{cooling: [_ | _] = provider_ids}} ->
        {:wait, provider_ids}

      {:ok, formed} ->
        documents = formed.answer |> DispatchAnswer.documents() |> Jason.encode!()

        with {:ok, _given_to_nobody} <- issued,
             :ok <- checked(documents),
             :ok <- within(documents, locked.documents_limit) do
          %{code: code, through: through} = RunCode.issue(grant, locked.now)

          run =
            insert_run(
              locked,
              formed,
              through |> Map.put(:gateway_id, gateway.id) |> Map.put(:run_documents, documents)
            )

          insert_keys!(run, formed.settings)

          if formed.work, do: RunCredentials.insert!(formed.work, run)
          if formed.push, do: RunCredentials.insert!(formed.push, run)

          for entry <- formed.others ++ Map.get(formed, :harness, []),
              do: RunCredentials.insert!(entry, run)

          :ok = RunSecrets.insert_all!(formed.secrets, run)

          :ok =
            Apiary.Stages.claim_sessions!(
              locked.run,
              time_limits(locked),
              session_models(formed),
              first_session(formed),
              list(formed)
            )

          lifetime = keep_lifetime(locked, kept_list(formed.settings))

          {:ok,
           %{
             run: run,
             run_code: code,
             gateway_url: grant.gateway_url,
             documents: formed.answer,
             machine_lifetime_minutes: lifetime
           }}
        end
    end
  end

  # member_documents/4 forms the documents of `dispatch_run`, a waiting run of the queue
  # that a member takes in the program `runtime` on their computer, inside the caller's
  # transaction, which holds its work item and then the run. They are those of a claim,
  # with the harness `read` (`Apiary.Dispatches.HarnessReads.at_claim/3`), the checks of
  # its target, its access, its harness, its change requests and its input, and the limit
  # of the answer. What only a machine's run has is not formed, so nothing about it ends
  # the run: no model choice, model key or time limit, no variable or secret, no build and
  # no credential. `run_settings` has the runtime alone.
  #
  # `{:ok, formed}` with the encoded documents, the `run_settings` to keep, and `first` and
  # `list` as `Apiary.Stages.claim_sessions!/5` takes them; `{:end, cause}` where a claim
  # ends the run (`end_claimed/3`), or `{:error, :unavailable}`.
  @doc false
  @spec member_documents(DispatchRun.t(), String.t(), HarnessReads.read(), DateTime.t()) ::
          {:ok, %{documents: String.t(), run_settings: map, first: map | nil, list: map}}
          | {:end, atom | {:harness_unresolved, atom}}
          | {:error, :unavailable}
  def member_documents(%DispatchRun{} = dispatch_run, runtime, read, %DateTime{} = now) do
    workspace = Repo.get!(Workspace, dispatch_run.workspace_id)
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    target = Target.dispatched(dispatch_run.id)
    entries = Apiary.Stages.list_entries(dispatch_run)

    with false <- untargeted?(dispatch_run, work_item, target, workspace),
         :ok <- shared_access(dispatch_run),
         {:ok, harness} <- harness(dispatch_run, target, read, now),
         collection = RunCredentials.work_collection(dispatch_run, work_item, target),
         level = RunCredentials.run_access(dispatch_run, entries),
         {:ok, changes} <- WritableChanges.form(dispatch_run, target, collection, level),
         {:further, {:ok, _paths, read_targets}} <-
           {:further, further_repositories(workspace, target)} do
      session = session_members(dispatch_run, nil, level)

      dispatch_run
      |> run_members(workspace, work_item, target)
      |> Map.merge(%{
        dispatch_run: dispatch_run,
        step: dispatch_run.step,
        documents_limit: answer_limit(),
        domain: Domain.name(workspace),
        target: target,
        read_targets: read_targets,
        work_item: work_item,
        run_settings: Jason.OrderedObject.new([{"runtime", runtime}]),
        session: session,
        harness: with_level(harness, level),
        deliver: delivered(dispatch_run),
        change_requests: changes
      })
      |> with_input()
      |> case do
        {:ok, answer} ->
          documents = answer |> DispatchAnswer.documents() |> Jason.encode!()

          with :ok <- checked(documents), :ok <- within(documents, answer_limit()) do
            shared? = List.keymember?(session, "shared_run", 0)

            {:ok,
             %{
               documents: documents,
               run_settings: %{"runtime" => runtime},
               first: if(shared?, do: %{}),
               list: %{entries: entries, not_kept: %{}}
             }}
          end

        not_formed ->
          not_formed
      end
    else
      true -> inputs_ended(dispatch_run, work_item, "target", "required")
      {:end, _cause} = ended -> ended
      {:further, {:error, rule}} -> variables_ended(dispatch_run, work_item, target, rule)
    end
  end

  # What `member_documents/4` forms the documents from, with the run's input.
  defp with_input(%{dispatch_run: dispatch_run, work_item: work_item} = answer) do
    run = %{
      domain: answer.domain,
      target: answer.target,
      destinations: Apiary.Targets.destinations(work_item.workspace_id),
      track: Apiary.Stages.input_track(dispatch_run, work_item)
    }

    case Inputs.explore(work_item, dispatch_run, run, budget(answer)) do
      {:ok, inputs} ->
        {:ok, Map.put(answer, :inputs, inputs)}

      {:error, {:inputs_invalid, input, rule}} ->
        inputs_ended(dispatch_run, work_item, input, rule)

      {:error, :ticket_gone} ->
        {:end, :ticket_gone}

      {:error, :answer_too_large} ->
        Logger.error("a take could not be made: the run's documents do not fit their limit")
        {:error, :unavailable}
    end
  end

  # The lifetime of the claim's machine, from the time limits the claim read for the run,
  # with the time of the build for a run that builds (`RunEnd.lifetime_minutes/3`), kept
  # on its dispatch, which the claim answer gives.
  defp keep_lifetime(
         %{run: %DispatchRun{step: step} = run, dispatch: %Dispatch{id: id}} = locked,
         list
       ) do
    seconds =
      case locked.held do
        %{time_limit: limit, time_limits: limits} ->
          Apiary.Stages.session_seconds(run, limit, limits, list)

        nil ->
          nil
      end

    lifetime = RunEnd.lifetime_minutes(step, seconds, DispatchRun.builds?(run))

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^id),
        set: [machine_lifetime_minutes: lifetime]
      )

    lifetime
  end

  # The most bytes the run's documents take, encoded: what the 201 to the code's
  # redemption leaves them, measured with the run key `issued` and the server's keys as
  # they are now, less `@answer_margin`. A run key that cannot be made measures nothing:
  # the claim is refused after the run is formed.
  defp documents_limit(%DispatchRun{run_id: run_id}, {:ok, %{run_key: run_key}}) do
    rest =
      Apiary.Contract.Enrolment.run_answer_body(%{
        run_id: run_id,
        run_key: run_key,
        documents: "{}",
        apiary_public_key: Apiary.SigningKey.apiary_public_key()
      })

    answer_limit() - (byte_size(rest) - 2) - @answer_margin
  end

  defp documents_limit(_dispatch_run, _not_issued), do: answer_limit() - @answer_margin

  # The encoded run documents pass `DocumentsCheck.check/1`, or the claim is refused as
  # for documents over their limit (`within/2`). A process that lists a type twice fails
  # the check of its types (`Apiary.Artifacts.TemplateTypes.check/2`); the claim lists a
  # change request once, and in `read_targets` its collection alone, which is not the
  # target's (`Apiary.Dispatches.WritableChanges`); and it writes no `destinations`. So
  # documents that fail are a defect of this writer.
  defp checked(documents) do
    case documents |> Jason.decode!() |> DocumentsCheck.check() do
      :ok ->
        :ok

      {:error, message} ->
        Logger.error(
          "a claim could not be made: the run's documents fail their check: #{message}"
        )

        {:error, :unavailable}
    end
  end

  defp within(documents, limit) when byte_size(documents) <= limit, do: :ok

  defp within(_documents, _limit) do
    Logger.error("a claim could not be made: the run's documents do not fit their limit")
    {:error, :unavailable}
  end

  # fail_start/3 ends failed, at `now`, the runs registered for the runs of the queue of
  # `attempts`, `{dispatch_run_id, dispatch_id}` pairs, that never attached and whose run
  # code was never redeemed, inside the caller's transaction, which holds those runs of
  # the queue and dispatches: what a run of the queue leaving `claimed` by a release
  # (`machine_not_made`) or by the lapse of its lease (`lease_lapsed`) does (the
  # moduledoc). Each such run keeps its id and its page:
  #
  #   - `start_failure` the cause and `start_failed_at` `now`, so it reads as failed with
  #     the cause as its reason (`Apiary.Runs.Fold.settle/1`), and `dispatch_id` the
  #     dispatch whose claim registered it;
  #   - no run of the queue (`dispatch_run_id` nil), so the run of the queue, waiting
  #     again, gets a new run record with the next number, which its next claim registers,
  #     and nothing that reads a run of the queue's registered run reads this one;
  #   - a fresh `node_run_id`, its instance id the same, as the next claim registers its
  #     run under the run of the queue's `run_id`. No claim answer, starter or machine has
  #     the old one: only a redemption of the run code answers it;
  #   - no documents (`run_documents`): its code redeems no more, as the run ended.
  #
  # The ids of the runs that failed.
  @doc false
  @spec fail_start([{Ecto.UUID.t(), Ecto.UUID.t()}], String.t(), DateTime.t()) ::
          [Ecto.UUID.t()]
  def fail_start(attempts, cause, %DateTime{} = now)
      when is_list(attempts) and cause in ["machine_not_made", "lease_lapsed"] do
    Enum.flat_map(attempts, fn {dispatch_run_id, dispatch_id} ->
      run_id = Ecto.UUID.generate()

      {_count, ids} =
        Repo.update_all(
          from(r in Run,
            where: r.dispatch_run_id == ^dispatch_run_id,
            where: is_nil(r.attached_at) and is_nil(r.run_code_public_key),
            select: r.id
          ),
          set: [
            state: "failed",
            reason: cause,
            lost_at: nil,
            start_failure: cause,
            start_failed_at: now,
            dispatch_id: dispatch_id,
            dispatch_run_id: nil,
            node_run_id: run_id,
            node_instance_id: run_id,
            run_documents: nil,
            updated_at: now
          ]
        )

      ids
    end)
  end

  # hand_over/2 hands the claimed dispatch `dispatch` of the run of the queue
  # `dispatch_run` over at `now`, inside the caller's transaction, which holds both: at
  # its first `dispatched`, or at the first redemption of its run's code
  # (`Apiary.Runs.RunCode`).
  @doc false
  @spec hand_over(DispatchRun.t(), Dispatch.t(), DateTime.t()) :: :ok
  def hand_over(%DispatchRun{id: run_id}, %Dispatch{id: id}, %DateTime{} = now) do
    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^id),
        set: [handed_over_at: now, updated_at: now]
      )

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^run_id),
        set: [state: :handed_over, updated_at: now]
      )

    :ok
  end

  ## What dispatched and a release ask first

  # transact/5 is the transaction of the moduledoc's five first steps, then `fun` on what
  # they hold, for the action `action` of the key `key_id` on the dispatch `dispatch_id`;
  # the release shares it (`Apiary.Dispatches.Release`). `hold`, when given, is called
  # once the action was asked and before the slots due are freed, on the dispatch's run of
  # the queue read without a lock, for its columns that never change (its step, its work
  # item, its take in, its collection and its pool): what it locks comes first, and what
  # it answers is `held` in what `fun` is given. `fun` answers `{:done, value, changed}`,
  # committed; `{:refused, reason}` or `{:ended, changed}`, committed, as a refusal; or
  # `{:error, :unavailable}`, rolled back. An exception rolls it back and is
  # `{:error, :unavailable}`: only a failure here is answered so, as what follows the
  # commit never fails the answer.
  @doc false
  @spec transact(String.t(), String.t(), atom, (DispatchRun.t() -> term) | nil, (map -> term)) ::
          {:ok, {:done, term, [Ecto.UUID.t()]} | {:refused, refusal, [Ecto.UUID.t()]}}
          | {:error, refusal}
  def transact(key_id, dispatch_id, action, hold, fun) do
    Repo.transact(fn ->
      with {:ok, key} <- Dispatches.current_key(key_id),
           {:ok, dispatch} <- dispatch_of(key, dispatch_id, action) do
        held = hold(hold, dispatch)
        freed = Slots.free({:runs, [dispatch.dispatch_run_id]}, Dispatches.now())
        dispatch_run = RunEnd.lock(dispatch.dispatch_run_id)

        dispatch =
          Repo.one!(from d in Dispatch, where: d.id == ^dispatch.id, lock: "FOR UPDATE")

        locked = %{
          key: key,
          dispatch: dispatch,
          run: dispatch_run,
          held: held,
          now: Dispatches.now()
        }

        case fun.(locked) do
          {:done, value, changed} -> {:ok, {:done, value, freed ++ changed}}
          {:ended, changed} -> {:ok, {:refused, :gone, freed ++ changed}}
          {:refused, reason} -> {:ok, {:refused, reason, freed}}
          {:error, :unavailable} = error -> error
        end
      end
    end)
  rescue
    exception -> unavailable(@failed[action], exception)
  end

  # What `hold` locks, on the dispatch's run of the queue read without a lock: only the
  # columns that are fixed from the handover on, its work item and the build its claim
  # set, are read from it.
  defp hold(nil, _dispatch), do: nil

  defp hold(hold, %Dispatch{dispatch_run_id: id}) do
    hold.(
      Repo.one!(
        from r in DispatchRun,
          where: r.id == ^id,
          select:
            struct(r, [
              :id,
              :workspace_id,
              :step,
              :work_item_id,
              :take_in,
              :source_collection_id,
              :pool_id
            ])
      )
    )
  end

  # answered/1 is what a transaction of `transact/5` answers, once committed: the value,
  # or the refusal; the workspaces whose queue or slots changed are told first.
  @doc false
  @spec answered({:ok, tuple} | {:error, refusal}) :: term
  def answered({:ok, {:done, value, changed}}) do
    broadcast(changed)
    value
  end

  def answered({:ok, {:refused, reason, changed}}) do
    broadcast(changed)
    {:error, reason}
  end

  def answered({:error, _reason} = error), do: error

  # The dispatch by its public id, unlocked, when the key may take `action` on it: one
  # answer for an unknown one, another pool's and a refusal.
  defp dispatch_of(key, dispatch_id, action) do
    scope = Scope.for_access_key(key)

    with %Dispatch{} = dispatch <- Repo.get_by(Dispatch, public_id: dispatch_id),
         :ok <- Access.authorize(scope, action, dispatch) do
      {:ok, dispatch}
    else
      _unknown_or_refused -> {:error, :forbidden}
    end
  end

  # not_ended/1: a dispatch that ended, or of a run that ended, is gone.
  @doc false
  @spec not_ended(map) :: :ok | {:refused, :gone}
  def not_ended(%{dispatch: %Dispatch{ended_at: %DateTime{}}}), do: {:refused, :gone}
  def not_ended(%{run: %DispatchRun{state: :ended}}), do: {:refused, :gone}
  def not_ended(_locked), do: :ok

  # lease_held/1: stale, or past its lease and not yet swept, is lapsed either way.
  @doc false
  @spec lease_held(map) :: :ok | {:refused, :lease_expired}
  def lease_held(%{dispatch: %Dispatch{stale_at: %DateTime{}}}), do: {:refused, :lease_expired}

  def lease_held(%{dispatch: %Dispatch{lease_until: lease_until}, now: now}) do
    if DateTime.compare(now, lease_until) == :lt, do: :ok, else: {:refused, :lease_expired}
  end

  ## Dispatched

  # A dispatch handed over keeps no lease: its first `dispatched` is recorded, and a
  # later one changes nothing, whatever the clock. The value is `{:dispatched, id}`, the
  # id of the dispatch's run of the queue, when the dispatch changed, else `:ok`.
  defp record_dispatched(%{dispatch: %Dispatch{handed_over_at: %DateTime{}}} = locked, meta) do
    if is_nil(locked.dispatch.dispatched_at) do
      set_dispatched(locked, meta)
      {:done, {:dispatched, locked.run.id}, []}
    else
      {:done, :ok, []}
    end
  end

  # The first `dispatched` of a claimed dispatch, within its lease, hands it over, and
  # tells its work item too, whose page shows the run's process as Running.
  defp record_dispatched(locked, meta) do
    with :ok <- lease_held(locked) do
      set_dispatched(locked, meta)
      :ok = hand_over(locked.run, locked.dispatch, locked.now)

      {:done, {:dispatched, locked.run.id},
       [locked.dispatch.workspace_id | Settle.told(locked.run.work_item_id)]}
    end
  end

  # Once the first `dispatched` committed, the run its claim registered is broadcast as
  # changed, so its page shows Machine started at once (`broadcast_run/1`). A run of the
  # queue with no registered run has nothing to broadcast. The answer is `:ok` either way.
  defp broadcast_dispatched({:dispatched, dispatch_run_id}) do
    run = Repo.one(from r in Run, where: r.dispatch_run_id == ^dispatch_run_id)
    if run, do: broadcast_run({:ok, %{run: run}})
    :ok
  rescue
    exception ->
      not_told(exception)
      :ok
  catch
    kind, _reason ->
      not_told(kind)
      :ok
  end

  defp broadcast_dispatched(answer), do: answer

  defp set_dispatched(%{dispatch: dispatch, now: now}, meta) do
    external =
      case meta[:external] do
        %{type: type, ref: ref, url: url} ->
          [external_type: type, external_ref: ref, external_url: url]

        nil ->
          []
      end

    {1, _rows} =
      Repo.update_all(from(d in Dispatch, where: d.id == ^dispatch.id),
        set:
          [dispatched_at: now, updated_at: now, vendor_machine_type: meta[:machine_type]] ++
            external
      )
  end

  ## At the claim

  # gateway/1 is the gateway the choice of `pool`, the claiming key's node pool, resolves
  # to now (`Apiary.Gateways.resolve/1`), read `FOR SHARE` as its deletion holds it
  # `FOR UPDATE`, with its workspace and its active keys, at most two, oldest first; or
  # `{:error, :no_gateway}`: the choice is direct, no default gateway resolves, a named
  # gateway may not serve the workspace, or the gateway has no active key. The instance's
  # pool has no workspace: its gateway is the instance's, which serves every workspace,
  # and the workspace is nil until `register/2` reads the run's. Inside the claim's
  # transaction.
  @doc false
  @spec gateway(Node.t()) ::
          {:ok, {Node.t(), Workspace.t() | nil}, [AccessKey.t()]} | {:error, :no_gateway}
  def gateway(%Node{} = pool) do
    workspace = pool.workspace_id && Repo.get!(Workspace, pool.workspace_id)

    with {:gateway, %Node{id: id}} <- Gateways.resolve(%{pool | workspace: workspace}),
         %Node{} = gateway <- Repo.one(from n in Node, where: n.id == ^id, lock: "FOR SHARE"),
         true <- serves?(gateway, workspace),
         [_ | _] = keys <- AccessKeys.active_keys(gateway) do
      {:ok, {gateway, workspace}, Enum.take(keys, 2)}
    else
      _direct_or_none -> {:error, :no_gateway}
    end
  end

  # serves?/2 says whether `gateway`, as `gateway/1` read it `FOR SHARE`, may serve the
  # claim's workspace: for the instance's pool, whose workspace is nil until
  # `register/2`, only the instance's gateway not deleted.
  @doc false
  @spec serves?(Node.t(), Workspace.t() | nil) :: boolean
  def serves?(gateway, workspace), do: Access.may_serve?(gateway, workspace)

  @doc false
  # sealable/3 is `formed`, or `{:end, :secrets_not_allowed}` for a run formed with a work
  # credential entry, a harness credential entry or a stored secret when `gateway` may not
  # receive the run's secrets (`Apiary.Gateways.receives_secrets?/2`), and for one formed
  # with a model key that may not be sealed for it (`model_sealable/3`). `run` is the run of
  # the queue, read under lock at the claim.
  @spec sealable(term, Node.t(), DispatchRun.t()) :: term
  def sealable({:ok, formed} = ok, gateway, run) do
    stored? =
      match?(%{work: %RunCredential{}}, formed) or Map.get(formed, :harness, []) != [] or
        Map.get(formed, :secrets, []) != []

    if stored? and not Gateways.receives_secrets?(gateway, run),
      do: {:end, :secrets_not_allowed},
      else: model_sealable(ok, gateway, run)
  end

  def sealable(formed, gateway, run), do: model_sealable(formed, gateway, run)

  @doc false
  # model_sealable/3 is `formed` when every model key of the run, of each of its
  # providers, may be sealed for `gateway`, else `{:end, :secrets_not_allowed}`. It passes
  # with the features off under which a run is given its keys
  # (`Apiary.Runs.ProviderCredential.applies?/0`). The seal is checked for the organisation
  # and the workspace of `run`, the run of the queue read under lock at the claim, not for
  # the workspace of the claiming pool.
  @spec model_sealable(term, Node.t(), DispatchRun.t()) :: term
  def model_sealable({:ok, %{settings: settings}} = ok, %Node{} = gateway, %DispatchRun{} = run) do
    chains = model_chains(settings)

    cond do
      # A run formed with no model key: nothing to seal.
      chains == [] -> ok
      not ProviderCredential.applies?() -> ok
      Enum.all?(chains, &ProviderCredential.sealable_to?(&1, gateway, run)) -> ok
      true -> {:end, :secrets_not_allowed}
    end
  end

  # A run not formed: nothing to seal. Any gateway or run of
  # the queue of another shape raises `FunctionClauseError`, so the seal is not skipped.
  def model_sealable(formed, %Node{}, %DispatchRun{}), do: formed

  # The chains of the run's keys; for a run whose keys are all in cooldown, which waits
  # for them, the chain of its choice's provider, so that such a run ends before it waits.
  defp model_chains(%{keys: [_ | _] = model_keys}),
    do: model_keys |> Enum.map(& &1.chain) |> Enum.uniq()

  defp model_chains(%{columns: %{provider_chain: chain}}) when is_binary(chain), do: [chain]
  defp model_chains(_settings), do: []

  # The run's work credential entry, formed from what the run is formed from, with the
  # access level its documents have (`Apiary.Runs.RunCredentials.work_from/5`): nil for
  # none, or the cause its run of the queue ends for. A run that pushes, one with access
  # `write` other than a start run (`Apiary.Stages.start_run?/1`), which pushes nothing
  # before a stage starts, has a push entry beside it, which may write the paths of the
  # run's `write_place` (`Apiary.Runs.RunCredentials.push_from/3`), and the change requests
  # it lists add to them (`change_request_entries/7`): their refs to push only for a run
  # that pushes.
  # A run's entry
  # comes from the collection the claim read once (`work_collection/3`), which
  # `with_collection/2` puts in the formed run. A run of Explore has, in its place, a read
  # entry over the workspace's destinations of each connection
  # (`Apiary.Runs.RunCredentials.form_destinations/1`), the first `work-1`; a push entry
  # still comes from its target's collection.
  defp with_work({:ok, %{answer: answer, work_collection: collection} = formed}) do
    level = Map.get(answer, :access, :read)
    place = answer.write_place
    paths = place && Domain.write_paths(formed.workspace, place.ref)
    explore? = Apiary.Stages.explore_run?(answer.dispatch_run)
    pushes? = level == :write and not Apiary.Stages.start_run?(answer.dispatch_run)

    target_work = fn ->
      RunCredentials.work_from(
        answer.dispatch_run,
        answer.work_item,
        collection,
        answer.target,
        level
      )
    end

    works =
      if explore? do
        case RunCredentials.form_destinations(answer.dispatch_run) do
          {:end, _cause} = ended -> ended
          entries -> {:ok, entries}
        end
      else
        with {:ok, work} <- target_work.(), do: {:ok, List.wrap(work)}
      end

    with {:ok, works} <- works,
         {:ok, pushed} <-
           if(explore? and pushes?, do: target_work.(), else: {:ok, List.first(works)}),
         push = if(pushes?, do: RunCredentials.push_from(pushed, level, paths)),
         {:ok, push, others} <-
           RunCredentials.change_request_entries(
             answer.dispatch_run,
             formed.workspace,
             place,
             works,
             push,
             answer.change_requests,
             pushes?
           ) do
      work = List.first(works)
      {:ok, Map.merge(formed, %{work: work, push: push, others: Enum.drop(works, 1) ++ others})}
    end
  end

  defp with_work(not_formed), do: not_formed

  # The run's stored secrets, one per secret in force for its target
  # (`Apiary.Runs.RunSecrets.form/2`), with the features under which a run is given a
  # stored secret (`Apiary.Runs.ProviderCredential.applies?/0`); none without them. The
  # secrets' rows stay locked until the claim's transaction ends. A run whose secrets with
  # hosts are more than the room the 16 credentials leave ends `variables_invalid`,
  # `hosts_<count>_<room>`.
  defp with_secrets({:ok, formed}, %DispatchRun{} = dispatch_run) do
    {in_force, formed} = Map.pop(formed, :in_force)
    in_force = in_force || %{secrets: [], place: nil}

    secrets =
      if ProviderCredential.applies?() and in_force.secrets != [],
        do: RunSecrets.form(in_force.place, in_force.secrets),
        else: []

    hosts = length(RunSecrets.credentials(secrets))
    room = max(@credentials_max - credentials_taken(formed, dispatch_run), 0)

    if hosts > 0 and hosts > room,
      do: resolved_ended(dispatch_run, formed.answer.work_item, {:too_many_hosts, hosts, room}),
      else: {:ok, Map.put(formed, :secrets, secrets)}
  end

  defp with_secrets(not_formed, _dispatch_run), do: not_formed

  # The credentials of the run's run configuration but its stored secrets: its model keys,
  # its registry credentials, its work, push and other entries and its harness entries.
  defp credentials_taken(formed, dispatch_run) do
    keys = if formed.settings, do: length(Map.get(formed.settings, :keys) || []), else: 0

    registry =
      cond do
        not Features.on?(:registry) -> 0
        DispatchRun.builds?(dispatch_run) -> 2
        true -> 1
      end

    keys + registry + if(formed[:work], do: 1, else: 0) + if(formed[:push], do: 1, else: 0) +
      length(formed[:others] || []) + length(formed[:harness] || [])
  end

  # A run has the target it runs in (`Target.dispatched/1`), nil for none; a
  # run of a work item without one in a domain that requires a target ends `inputs_invalid` (`untargeted?/4`), except
  # a run of Explore, which reads the workspace's destinations, and a run of a test work
  # item (`Apiary.WorkItems.WorkItem.test_changeset/2`). Those have no target in any
  # domain and so no run variables, labels, prebuilt image or work credential of one. Its harness members
  # come from its harness walk (`harness/4`). Its run settings come next
  # (`Apiary.Dispatches.RunSettings`), which can end it with one of the causes
  # `RunSettings.causes/0` lists, or refuse the claim. The run's documents and the input
  # get the same target and the same domain, and the input the bytes of the documents'
  # limit that the rest of the documents leave. The input of a run of a stage other than
  # Explore's has the work item's track (`Apiary.Stages.input_track/2`).
  defp formed(%{run: %DispatchRun{} = dispatch_run, held: held} = locked, workspace) do
    work_item = Apiary.Stages.at_row(Repo.get!(WorkItem, dispatch_run.work_item_id))
    target = Target.dispatched(dispatch_run.id)

    with false <- untargeted?(dispatch_run, work_item, target, workspace),
         :ok <- shared_access(dispatch_run),
         :ok <- shared_models(dispatch_run),
         {:ok, harness} <- harness(dispatch_run, target, locked.harness_read, locked.now),
         {:ok, entries} <- harness_entries(dispatch_run, locked),
         collection = RunCredentials.work_collection(dispatch_run, work_item, target),
         {:ok, build} <- build(dispatch_run, target),
         {:ok, settings, cooling} <- cooling(RunSettings.build(held, locked.now)),
         # The level reads what the run settings kept, so it comes after.
         level = RunCredentials.run_access(dispatch_run, kept_list(settings)),
         {:ok, changes} <- WritableChanges.form(dispatch_run, target, collection, level) do
      harness = with_level(harness, level)
      session = session_members(dispatch_run, held, level)
      members = run_members(dispatch_run, workspace, work_item, target)

      dispatch_run
      |> formed(workspace, target, work_item, {settings, session}, harness, fn domain, read ->
        rest =
          Map.merge(members, %{
            dispatch_run: dispatch_run,
            documents_limit: locked.documents_limit,
            domain: domain,
            target: target,
            read_targets: read,
            work_item: work_item,
            run_settings: settings && settings.wire,
            session: session,
            harness: harness,
            deliver: delivered(dispatch_run),
            build: build,
            change_requests: changes
          })

        run = %{
          domain: domain,
          target: target,
          destinations: Apiary.Targets.destinations(work_item.workspace_id),
          track: Apiary.Stages.input_track(dispatch_run, work_item)
        }

        Inputs.explore(work_item, dispatch_run, run, budget(rest))
      end)
      |> answer_level(level)
      |> with_members(members)
      |> with_change_requests(changes)
      |> with_build(build)
      |> with_cooling(cooling)
      |> with_collection(collection)
      |> with_harness(entries)
    else
      true -> inputs_ended(dispatch_run, work_item, "target", "required")
      {:end, _cause} = ended -> ended
      :no_destination -> :no_destination
      :unavailable -> :unavailable
      :unstable -> :unstable
      {:unchecked, _provider} = unchecked -> unchecked
    end
  end

  # The members of a run's documents about its process and its place
  # (`ApiaryWeb.Contract.DispatchAnswer.documents/1`):
  #
  #   * `write_place`, the place that the run writes, for a run of a work item with a
  #     target, at any access: the target's collection, and the kind and ref that the
  #     workspace type makes from the name of the work item's place
  #     (`Apiary.Lingo.Domain.write_place/3`); nil for any other run;
  #   * `process`, the process and the stage the run is for, for a run with a stage
  #     (`Apiary.Stages.run_stage_id/2`): for a run of a process of a `qory.process/v2`
  #     file that a start runs (`Apiary.Processes.start_entries/1`), that process and its
  #     first stage; nil for any other run, as a start run, which has no stage.
  defp run_members(dispatch_run, workspace, work_item, target) do
    place =
      if target && is_binary(work_item.place_name),
        do: Domain.write_place(workspace, work_item.place_name, target.collection_external_ref)

    stage_id = Apiary.Stages.run_stage_id(dispatch_run, work_item)
    version = if is_binary(stage_id), do: run_version(dispatch_run, work_item)

    process =
      if is_binary(stage_id),
        do:
          started_process(version, dispatch_run) ||
            %{id: Apiary.Processes.process_id(version, stage_id), stage: stage_id}

    %{write_place: place, process: process}
  end

  # The version of `dispatch_run`, else the one of `work_item`.
  defp run_version(%DispatchRun{process_version_id: id}, work_item),
    do:
      if(id, do: Apiary.Processes.get_version!(id), else: Apiary.Processes.version_for(work_item))

  # The process of a start entry that the run of the list `dispatch_run` was queued for.
  defp started_process(version, %DispatchRun{list_entry_id: id}) when is_binary(id) do
    case Enum.find(Apiary.Processes.start_entries(version) || [], &(&1["id"] == id)) do
      %{"stage" => stage} -> %{id: id, stage: stage}
      nil -> nil
    end
  end

  defp started_process(_version, _dispatch_run), do: nil

  defp with_members({:ok, formed}, members),
    do: {:ok, Map.update!(formed, :answer, &Map.merge(&1, members))}

  defp with_members(not_formed, _members), do: not_formed

  # The change requests that the run may write to, for its documents and its credentials.
  defp with_change_requests({:ok, formed}, changes),
    do: {:ok, put_in(formed, [:answer, :change_requests], changes)}

  defp with_change_requests(not_formed, _changes), do: not_formed

  # A run of a stage whose workflows share one run, whose workflows would run with access
  # levels that one run cannot have, ends `shared_access_differs`
  # (`Apiary.Stages.shared_access/1`).
  defp shared_access(dispatch_run) do
    case Apiary.Stages.shared_access(dispatch_run) do
      :ok -> :ok
      {:error, _differs} -> {:end, :shared_access_differs}
    end
  end

  # A run of a stage whose workflows share one run, whose model choices no longer fit the
  # one run, ends before its keys are stored (`Apiary.Stages.shared_models/1`): with more
  # than 6 model providers, `too_many_providers`; with a workflow with no model choice
  # whose runtime cannot use the provider the run starts on, `model_choice_missing`; with
  # a workflow whose session would have no key in the run, `session_key_missing`.
  defp shared_models(dispatch_run) do
    case Apiary.Stages.shared_models(dispatch_run) do
      :ok -> :ok
      {:error, %{detail: detail}} -> {:end, elem(detail, 0)}
    end
  end

  # The members of an explore run's documents about its first session, after
  # `run_settings`: `time_limit_minutes`, the time limit of the run's workflow as
  # `RunSettings.hold/1` read it, where the run has a workflow and run settings; then
  # `shared_run`, `base_held` and `unfinished_held`, only where each is true,
  # `session_access`, only where the run's entry in a shared stage sets `access`, and
  # `type_settings`, only where the workspace's domain has type settings, for the run's
  # access level `level`
  # (`Apiary.Stages.session_flags/2`). `{name, value}` members, in order.
  defp session_members(dispatch_run, held, level) do
    flags = Apiary.Stages.session_flags(dispatch_run, level)

    [
      {"time_limit_minutes", held && held.time_limit},
      {"shared_run", flags.shared_run || nil},
      {"base_held", flags.base_held || nil},
      {"unfinished_held", flags.unfinished_held || nil},
      {"session_access", flags.session_access},
      {"type_settings", flags.type_settings}
    ]
    |> Enum.reject(fn {_name, value} -> is_nil(value) end)
  end

  # The time limits the claim read for the run's workflows (`RunSettings.hold/1`), none
  # for a run with no run settings.
  defp time_limits(%{held: %{time_limits: limits}}), do: limits
  defp time_limits(_locked), do: %{}

  # What the documents the claim formed give the run's first session, where they have
  # `shared_run` true (`session_members/3`): the `model_choice` of their `run_settings`,
  # no member for documents with none; nil for documents with no `shared_run`.
  defp first_session(%{answer: answer} = formed) do
    if List.keymember?(Map.get(answer, :session, []), "shared_run", 0) do
      case formed do
        %{settings: %{stored: %{} = run_settings}} -> %{"model_choice" => run_settings}
        _none -> %{}
      end
    end
  end

  # The runtimes and models of the later sessions of a shared run as the claim formed
  # them (`RunSettings.build/2`): every shared run has them; none for a run with no run
  # settings.
  defp session_models(%{settings: %{sessions: sessions}}), do: sessions
  defp session_models(_formed), do: %{}

  # The process that the run settings kept for a run of a process that starts besides at
  # take in, and those they did not, with why (`RunSettings.build/2`, `list`); nil and
  # none for a run with no run settings.
  defp list(%{settings: %{list: list}}), do: list
  defp list(_formed), do: nil

  defp kept_list(%{list: %{entries: entries}}), do: entries
  defp kept_list(_settings), do: []

  # The run settings, and the providers whose keys are all in cooldown, nil where the run
  # has keys: a run whose keys are all in cooldown is formed with the choice's settings,
  # so that every check that ends a run runs before the claim leaves it waiting.
  defp cooling({:ok, settings}), do: {:ok, settings, nil}
  defp cooling({:cooling, settings, provider_ids}), do: {:ok, settings, provider_ids}
  defp cooling(other), do: other

  defp with_cooling({:ok, formed}, cooling), do: {:ok, Map.put(formed, :cooling, cooling)}
  defp with_cooling(not_formed, _cooling), do: not_formed

  # The collection the run's work entry comes from, as the claim read it once, so
  # `with_work/1` forms the entry from it.
  defp with_collection({:ok, formed}, collection),
    do: {:ok, Map.put(formed, :work_collection, collection)}

  defp with_collection(not_formed, _collection), do: not_formed

  defp with_harness({:ok, formed}, entries), do: {:ok, Map.put(formed, :harness, entries)}
  defp with_harness(not_formed, _entries), do: not_formed

  # The harness entries of an explore run (`Apiary.Runs.RunCredentials.form_harness/2`),
  # from its resolved walk, for the claim's gateway: `{:ok, entries}`, `[]` for a run
  # with no resolved walk, or the walk failed at the claim, the first point where the
  # gateway is known, so the run ends `harness_unresolved` before it fetches anything:
  #
  #   * `assigned_gateway`, for a link through an assignment, a grant of another
  #     organisation than the run's, on a machine that Qory Apiary does not provide: a
  #     gateway that is not the instance's (`Apiary.Gateways.level/1`), or a claiming
  #     pool of an organisation or a workspace (`WorkCredential.assigned_machine?/2`).
  #     The run's machine reaches the gateway's stack proxy with the run key, so the read
  #     token of a source assigned from another organisation goes only to machines that
  #     Qory Apiary provides;
  #   * `harness_entries`, for entries the run configuration cannot take, with the
  #     reason in the rule's values: `path_refused`, a path the templates refuse, with
  #     the source as the failed source; `too_many_paths`, an item with more than 32
  #     paths; `overlap`, the paths of the entries of two links that claim one host
  #     overlap; `nested_sources`, the paths of two resources of one assigned link
  #     overlap, with the address of each one's first source as `first` and `second`; or
  #     `integration_overlap`, the adapter's items overlap. The last four have the host
  #     in the values. A hidden harness shows neither a source nor the host.
  defp harness_entries(%DispatchRun{id: id} = dispatch_run, locked) do
    %{gateway: {gateway, _workspace}, key: %{node: pool}, now: now} = locked

    case Repo.one(from h in RunHarness, where: h.dispatch_run_id == ^id and h.state == :resolved) do
      %RunHarness{} = walk ->
        with :ok <- assigned_gateway(walk, dispatch_run, {gateway, pool}, now) do
          case RunCredentials.form_harness(
                 dispatch_run,
                 Apiary.Policy.ComposedConfiguration.stack_hosts(walk.pins)
               ) do
            {:ok, entries} ->
              {:ok, entries}

            {:error, reason, at} ->
              {source, values} =
                case at do
                  {:source, git} when is_binary(git) and walk.harness_hidden != true ->
                    {Document.shown(git), %{}}

                  {:host, host} when walk.harness_hidden != true ->
                    {nil, %{"host" => host}}

                  {:nested, host, first, second} when walk.harness_hidden != true ->
                    {nil,
                     for(
                       {key, git} <- [{"first", first}, {"second", second}],
                       is_binary(git),
                       into: %{"host" => host},
                       do: {key, git |> Document.shown() |> cut()}
                     )}

                  _hidden ->
                    {nil, %{}}
                end

              values = Map.put(values, "reason", Atom.to_string(reason))
              walk_failed(walk, :harness_entries, source, values, now)
          end
        end

      nil ->
        {:ok, []}
    end
  end

  defp assigned_gateway(walk, dispatch_run, {gateway, pool}, now) do
    assigned =
      Enum.filter(walk.harness_links, fn link ->
        case Repo.get(Grant, link["grant_id"]) do
          %{organisation_id: id} -> id != dispatch_run.organisation_id
          nil -> link["assigned"] == true
        end
      end)

    if assigned == [] or WorkCredential.assigned_machine?(gateway, pool) do
      :ok
    else
      source =
        assigned
        |> Enum.flat_map(fn link -> link |> Map.get("sources", %{}) |> Map.values() end)
        |> List.flatten()
        |> Enum.find_value(fn
          %{"git" => git} when is_binary(git) -> git
          _source -> nil
        end)

      shown = if source && not walk.harness_hidden, do: Document.shown(source)
      walk_failed(walk, :assigned_gateway, shown, nil, now)
    end
  end

  # The walk failed at the claim with `code`: the run ends `harness_unresolved` with that
  # code (`end_claimed/3`), and the run's page shows `source`, at most 512 code points as
  # the row's check counts them (`Apiary.Harnesses.Walk`, `cut/1`), and the rule's values.
  defp walk_failed(walk, code, source, values, now) do
    Logger.warning(
      "a claim ended a run before it started end_cause=harness_unresolved failure=#{code}"
    )

    {:ok, _walk} =
      walk
      |> Ecto.Changeset.change(
        state: :failed,
        origin: nil,
        document: nil,
        failure: Atom.to_string(code),
        failed_source: source && cut(source),
        failure_rule: values && %{"rule" => Atom.to_string(code), "values" => values},
        updated_at: now
      )
      |> Repo.update()

    {:end, {:harness_unresolved, code}}
  end

  # A source address the run's page shows: at most 512 code points.
  defp cut(source), do: source |> String.to_charlist() |> Enum.take(512) |> List.to_string()

  # The `deliver` entries of a run's documents, `{type, send}` objects: the types that the
  # run's harness delivers (`Apiary.Processes.run_record/1`, `delivered_entries/1`), in the order
  # of its record. `DispatchAnswer.documents/1` writes them only on a run with access
  # `write`.
  defp delivered(%DispatchRun{} = run) do
    for entry <- run |> Apiary.Processes.run_record() |> Apiary.Processes.delivered_entries(),
        do: Jason.OrderedObject.new([{"type", entry["name"]}, {"send", entry["deliver"]["send"]}])
  end

  # The bytes of the documents' limit that the rest of the run's documents leave its
  # input: the limit less the documents encoded with an empty input.
  defp budget(%{dispatch_run: dispatch_run, documents_limit: limit} = rest) do
    empty =
      rest
      |> Map.merge(%{step: dispatch_run.step, inputs: Jason.OrderedObject.new([])})
      |> DispatchAnswer.documents()
      |> Jason.encode!()

    max(limit - (byte_size(empty) - 2), 1)
  end

  # answer_limit/0 is the most bytes the 201 to a run code's redemption takes, encoded:
  # 1 MiB. A test sets `config :apiary, Apiary.Dispatches.Handover, answer_limit: bytes`
  # (`Application.put_env/3`, in a module that is not async), to see the input cut.
  defp answer_limit do
    :apiary
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:answer_limit, @answer_bytes)
  end

  # The harness members of an explore run's documents, from its harness walk, which a
  # claim takes only once resolved (`Apiary.Harnesses.WalkJob`): `target_version`, the
  # version at which the walk read the target's harness file, while the run has its
  # target; `workflow` and `harness_hidden`; `access`, the level the walk resolved; and
  # `harness`, the document of a harness choice or of the Qory harness, for a walk of the
  # origin `:setting`, or the built-in one of a test work item's run (`:builtin`), at the
  # commit the claim read (`at_claim/4`). `{:ok, nil}` for a run with no workflow, queued
  # before such a run ended at its queue (`Apiary.Harnesses.WalkJob.queue/2`), and for a
  # run with no walk, queued before walks were kept: such a run reads
  # (`ApiaryWeb.Contract.DispatchAnswer.access/1`). `{:end, cause}` where the claim's
  # read failed. `read` is that read (`Apiary.Dispatches.HarnessReads.at_claim/3`).
  defp harness(%DispatchRun{id: id}, target, read, now) do
    case Repo.one(from h in RunHarness, where: h.dispatch_run_id == ^id) do
      %RunHarness{state: :resolved, origin: origin} = walk
      when origin in [:file, :setting, :builtin] ->
        with {:ok, document} <- at_claim(walk, origin, read, now) do
          {:ok,
           %{
             target_version: if(target, do: walk.target_version),
             workflow: walk.workflow,
             harness_hidden: walk.harness_hidden,
             access: walk.access_level,
             harness: document
           }}
        end

      _none ->
        {:ok, nil}
    end
  end

  # The document the machine composes, nil for a walk of the target's harness file. The
  # Qory harness (`Apiary.Harnesses.Qory.git/0`) and the built-in harness are read live
  # for the claim, never from a stored commit (`Apiary.Dispatches.HarnessReads`): with
  # `read` `{:ok, commit}`, the document's `ref`, a branch, a tag or a commit, `main` for
  # none, becomes that commit, and the walk's pin of that source records the same commit.
  # The walk at the queue read it too, as an early check. A read that failed fails the
  # walk (`claim_failed/5`). Any other document's base is at the commit of its pin
  # (`pinned/2`).
  defp at_claim(%RunHarness{document: document}, :setting, _read, _now)
       when not is_map_key(document, "extends"),
       do: {:ok, document}

  defp at_claim(%RunHarness{document: document} = walk, origin, read, now)
       when origin in [:setting, :builtin] do
    base = document["extends"]
    git = base["git"]
    ref = base["ref"] || Qory.default_branch()

    case read do
      {:ok, commit} ->
        pins =
          Enum.map(walk.pins, fn
            %{"git" => ^git, "ref" => ^ref} = pin -> %{pin | "at" => commit}
            pin -> pin
          end)

        {:ok, _walk} = walk |> Ecto.Changeset.change(pins: pins) |> Repo.update()
        {:ok, %{document | "extends" => Map.put(base, "ref", commit)}}

      {:error, failure} ->
        claim_failed(walk, git, ref, failure, now)

      :none ->
        {:ok, pinned(document, walk.pins)}
    end
  end

  defp at_claim(_walk, :file, _read, _now), do: {:ok, nil}

  # A harness repository's document at the commit the walk's pin of its base records, in
  # place of a branch or a tag, so the machine composes the commit the run's record has,
  # whatever the branch moved to since. A base already at a commit, or with no pin at a
  # commit, is as the walk resolved it.
  defp pinned(%{"extends" => %{"git" => git, "ref" => ref} = base} = document, pins) do
    at =
      Enum.find_value(pins, fn
        %{"git" => ^git, "ref" => ^ref, "at" => at} -> at
        _pin -> nil
      end)

    if Qory.commit?(at) and not Qory.commit?(ref),
      do: %{document | "extends" => %{base | "ref" => at}},
      else: document
  end

  defp pinned(document, _pins), do: document

  # The claim's read of the harness failed: the walk failed, with the code `ref_missing`
  # for a ref the repository does not have, else `harness_unreadable`, and the rule
  # `claim`, with the address, the ref, `builtin` for the built-in harness, and the cause
  # and hop of a failed read; the run ends `harness_unresolved` with that code
  # (`end_claimed/3`).
  defp claim_failed(walk, git, ref, failure, now) do
    {code, values} =
      case failure do
        {:ref_missing, _ref} ->
          {:ref_missing, %{}}

        {:unreadable, cause, hop} ->
          {host, port} = hop || {nil, nil}

          {:harness_unreadable,
           %{"cause" => Qory.cause_value(cause), "host" => host, "port" => port}}
      end

    Logger.warning(
      "a claim could not read a run's harness, so the run ended before it started " <>
        "end_cause=harness_unresolved failure=#{code} git=#{git} ref=#{ref} " <>
        "cause=#{inspect(failure)}"
    )

    values = if walk.origin == :builtin, do: Map.put(values, "builtin", true), else: values

    {:ok, _walk} =
      walk
      |> Ecto.Changeset.change(
        state: :failed,
        origin: nil,
        document: nil,
        failure: Atom.to_string(code),
        failed_source: Document.shown(git),
        failure_rule: %{
          "rule" => "claim",
          "values" => Map.merge(%{"url" => git, "ref" => ref}, values)
        },
        updated_at: now
      )
      |> Repo.update()

    {:end, {:harness_unresolved, code}}
  end

  # Hand-over: the run's documents and its work entry get one access level, read once
  # (`Apiary.Runs.RunCredentials.run_access/1`): the lower of the level its harness walk
  # resolved and its stage entry's, `read` for a run of a stage with no entry for its
  # workflow. A run of a stage that shares one run gets the highest level of the stage's
  # entries, each no higher than its workflow resolves, for every session, and `write`
  # where that is `write-no-push` and its harness gives no workflow of the stage `write`
  # (`Apiary.Stages.run_access/3`). A run with no
  # harness members has no level in its documents (read).
  defp with_level(nil, _level), do: nil
  defp with_level(harness, level), do: %{harness | access: level}

  defp answer_level({:ok, formed}, level), do: {:ok, put_in(formed, [:answer, :access], level)}
  defp answer_level(not_formed, _level), do: not_formed

  # `target` is nil for a run without one: no run variables, labels or further paths.
  # `inputs` is given the name of the workspace's domain and the targets of the further
  # paths, which the documents' `read_targets` list. `session` is the members of the
  # documents about the run's first session (`session_members/3`).
  defp formed(dispatch_run, workspace, target, work_item, {settings, session}, harness, inputs) do
    domain = Domain.name(workspace)

    with {:further, {:ok, picked, read}} <- {:further, further_repositories(workspace, target)},
         {:variables, {:ok, own}} <-
           {:variables, Domain.run_variables(workspace, target, picked)},
         {:resolved, {:ok, variables, in_force}} <-
           {:resolved, resolved(dispatch_run, workspace, target, own)},
         {:inputs, {:ok, inputs}} <- {:inputs, inputs.(domain, read)} do
      about = about(dispatch_run, harness, work_item)
      :ok = About.validate(about)

      {:ok,
       %{
         labels: labels(workspace, target, picked),
         about: about,
         variables: variables,
         in_force: in_force,
         workspace: workspace,
         settings: settings,
         answer: %{
           dispatch_run: dispatch_run,
           step: dispatch_run.step,
           domain: domain,
           target: target,
           read_targets: read,
           work_item: work_item,
           run_settings: settings && settings.wire,
           session: session,
           harness: harness,
           deliver: delivered(dispatch_run),
           inputs: inputs
         }
       }}
    else
      {:further, {:error, rule}} ->
        variables_ended(dispatch_run, work_item, target, rule)

      {:variables, {:error, rule}} ->
        variables_ended(dispatch_run, work_item, target, rule)

      {:resolved, {:error, refusal}} ->
        resolved_ended(dispatch_run, work_item, refusal)

      {:inputs, {:error, :answer_too_large}} ->
        :unavailable

      {:inputs, {:error, {:inputs_invalid, input, rule}}} ->
        inputs_ended(dispatch_run, work_item, input, rule)

      {:inputs, {:error, :ticket_gone}} ->
        {:end, :ticket_gone}
    end
  end

  # The run's variables: `own`, its two names (nil without a target or in a domain that
  # sets none), and what its workspace and target resolve to
  # (`Apiary.Variables.for_run_with_secrets/2`), read now and kept with the run, within the
  # contract's limits; with the stored secrets in force and the place they are read in,
  # for `with_secrets/2`.
  defp resolved(_dispatch_run, workspace, target, own) do
    row = target && target_row(workspace, target)

    %{variables: resolved, secrets: secrets, count: count} =
      Variables.for_run_with_secrets(workspace, row)

    place = %{
      organisation_id: workspace.organisation_id,
      workspace_id: workspace.id,
      target_id: row && row.id
    }

    with {:ok, variables} <- RunVariables.with_resolved(own, resolved, count),
         do: {:ok, variables, %{secrets: secrets, place: place}}
  end

  # A run whose resolved variables are too many, too large, or break the contract's rule
  # for a variable ends `variables_invalid`, and so does a run whose stored secrets are
  # over a limit. Its `end_detail` is `names_<count>`, `bytes_<bytes>` or
  # `hosts_<count>_<room>`, which the stop cause and the work item's words read; a broken
  # rule has none, and the log names the variable, never its value.
  defp resolved_ended(dispatch_run, work_item, refusal) do
    {detail, found} =
      case refusal do
        {:too_many_names, count} ->
          {"names_#{count}", "names=#{count}"}

        {:too_large, bytes} ->
          {"bytes_#{bytes}", "bytes=#{bytes}"}

        {:too_many_hosts, count, room} ->
          {"hosts_#{count}_#{room}", "hosts=#{count} room=#{room}"}

        {:invalid, name} ->
          {nil, "variable=#{name}"}
      end

    Logger.warning(
      "a claim ended a run before it started, because its variables break a limit " <>
        "end_cause=variables_invalid run_id=#{dispatch_run.run_id} " <>
        "work_item=#{work_item && work_item.public_id} #{found}"
    )

    {:end, if(detail, do: {:variables_invalid, detail}, else: :variables_invalid)}
  end

  # A run whose run variables break a rule ends `variables_invalid`, with one line in the
  # instance's log: the run, its work item, the variable, the rule and the target path,
  # which is a value of QORY_RUN_REPOSITORIES and of no secret. A text of why the run
  # stopped points the instance admin to that line (`Apiary.Stages.StopCause`).
  defp variables_ended(dispatch_run, work_item, target, rule) do
    variable =
      if rule == :system_invalid, do: "QORY_RUN_SYSTEM", else: "QORY_RUN_REPOSITORIES"

    Logger.warning(
      "a claim ended a run before it started, because a run variable breaks its rule " <>
        "end_cause=variables_invalid run_id=#{dispatch_run.run_id} " <>
        "work_item=#{work_item && work_item.public_id} variable=#{variable} rule=#{rule} " <>
        "target_path=#{target && target.path}"
    )

    {:end, :variables_invalid}
  end

  # A run whose input breaks a rule (`Apiary.Dispatches.Inputs`), or whose work item has no
  # target where it needs one (`untargeted?/4`: the input `target`, the rule `required`),
  # ends `inputs_invalid`, with one line in the instance's log: the run, its work item, the
  # input and the rule, never the value.
  defp inputs_ended(dispatch_run, work_item, input, rule) do
    Logger.warning(
      "a claim ended a run before it started, because its input breaks a rule " <>
        "end_cause=inputs_invalid run_id=#{dispatch_run.run_id} " <>
        "work_item=#{work_item.public_id} input=#{input} rule=#{rule}"
    )

    {:end, :inputs_invalid}
  end

  # The `build` member of the documents of a run that builds its target's environment
  # image (`Apiary.Dispatches.DispatchRun.builds?/1`), `{:ok, nil}` for any other run:
  # the `environment_ref` it builds; its destinations in the registry, `image_destination`
  # and then `environment_destination` or `environment_image`, the names its tokens
  # grant, read for its target row (`Apiary.Registry.RunAccess.destinations/1`); and
  # `largest_prebuilt_image_bytes` (`largest_prebuilt_image/0`). The target image's name
  # is made from the target's public id. A run of a work item runs in a target row its
  # queue made (`dispatch_runs.target_id`); a prebuild's target is made in the workspace
  # first where the workspace has no row of it (`Apiary.Runs.Target.id_of/3`). The
  # instance's registry name is made here where it is not yet
  # (`Apiary.InstanceConfig.registry_instance/0`). Where it cannot be, on a schema whose
  # migration of it has not run, or where the run builds no image for its target as the
  # rights read it, `:no_destination`, and the claim is refused, rolled back. The
  # registered run keeps the documents (`runs.run_documents`). The destinations are
  # computed here once: the run's registry tokens and path rules read them from the
  # documents (`Apiary.Registry.RunAccess`), and the run's report of what it built is
  # checked against them (`Apiary.Dispatches.Built`).
  defp build(%DispatchRun{} = dispatch_run, target) do
    if DispatchRun.builds?(dispatch_run) and is_map(target) do
      run = %Run{
        organisation_id: dispatch_run.organisation_id,
        workspace_id: dispatch_run.workspace_id,
        dispatch_run_id: dispatch_run.id,
        target_id: Target.id_of(dispatch_run.organisation_id, dispatch_run.workspace_id, target)
      }

      case RunAccess.destinations(run) do
        %{image_destination: image, environment: environment} ->
          environment =
            case environment do
              {:destination, place} -> {"environment_destination", place}
              {:image, existing} -> {"environment_image", existing}
            end

          {:ok,
           Jason.OrderedObject.new(
             [
               {"environment_ref", dispatch_run.environment_ref},
               {"image_destination", image},
               environment
             ] ++ largest_prebuilt_image()
           )}

        nil ->
          :no_destination
      end
    else
      {:ok, nil}
    end
  end

  defp with_build({:ok, formed}, build), do: {:ok, put_in(formed, [:answer, :build], build)}
  defp with_build(not_formed, _build), do: not_formed

  # The largest image a build may keep, in bytes, as the instance has it at the claim
  # (`Apiary.InstanceConfig`, saved in GB, a GB being 1,000,000,000 bytes); none for no
  # limit.
  defp largest_prebuilt_image do
    case InstanceConfig.value(:prebuilt_image_max_gb) do
      nil -> []
      gb -> [{"largest_prebuilt_image_bytes", gb * 1_000_000_000}]
    end
  end

  # Whether the work item is a test work item: `test` set and no connection, as the
  # database holds them together (`work_items_test_check`).
  # Whether the run of the queue `dispatch_run` needs a target its work item lacks: a
  # run of a stage after Explore in a domain that requires one, of a work item that is no
  # test work item.
  defp untargeted?(dispatch_run, work_item, target, workspace),
    do:
      is_nil(target) and not test?(work_item) and Domain.target_required?(workspace) and
        not Apiary.Stages.explore_run?(dispatch_run)

  defp test?(%WorkItem{test: true, connection_id: nil}), do: true
  defp test?(%WorkItem{}), do: false

  # The run's labels: the target's address (`Apiary.Lingo.Domain.target_labels/1`) and,
  # where the domain has one, the label of the run's paths
  # (`Apiary.Lingo.Domain.paths_label/1`): the target's path, then `picked`, the further
  # paths, joined with commas. None without a target, nor for a target without an address.
  defp labels(_workspace, nil, _picked), do: %{}
  defp labels(_workspace, %{system: nil, path: nil}, _picked), do: %{}

  defp labels(workspace, target, picked) do
    labels = Map.new(Enum.zip(Domain.target_labels(workspace), [target.system, target.path]))

    case Domain.paths_label(workspace) do
      nil -> labels
      key -> Map.put(labels, key, Enum.join([target.path | picked], ","))
    end
  end

  # The further paths the run's target's runs also read, in order
  # (`Apiary.Targets.further_repositories/1`), with the target of each
  # (`Apiary.Targets.further_targets/2`), read without a lock: none where the
  # workspace has no row of the target yet, where the run has no target, or where the
  # workspace's domain has no label for them (`Apiary.Lingo.Domain.paths_label/1`).
  # `{:error, :not_a_collection}` where one of them is no longer one of the collections of
  # the target's adapter, `{:error, :itself}` where one is the target's collection
  # (`Apiary.Targets.further_collections/2`): the rule is logged.
  defp further_repositories(_workspace, nil), do: {:ok, [], []}

  defp further_repositories(workspace, %{} = target) do
    found = target_row(workspace, target)

    with %Target{} <- found,
         label when is_binary(label) <- Domain.paths_label(workspace),
         paths = Targets.further_repositories(found),
         :ok <- Targets.further_collections(found, paths) do
      {:ok, paths, Targets.further_targets(found, paths)}
    else
      {:error, {rule, _n}} -> {:error, rule}
      _none -> {:ok, [], []}
    end
  end

  # The workspace's row of the run's target, by its adapter and collection ref, nil where
  # it has none yet: read without a lock.
  defp target_row(%Workspace{id: workspace_id, organisation_id: organisation_id}, target) do
    Repo.one(
      from t in Target.by_key(workspace_id, target),
        where: t.organisation_id == ^organisation_id
    )
  end

  # The run's kind, and for a run of a work item its work item by its public id: nothing
  # of its ticket's text. The kind is the workflow the run runs, the one its documents
  # have (`harness`, else its stage entry's), and the run keeps it when a later workflow
  # starts, which the run page then shows (`Apiary.Runs.workflow/2`); for a run with no
  # workflow, its step (`about_kind/2`).
  defp about(%DispatchRun{} = dispatch_run, harness, nil),
    do: %{"kind" => about_kind(dispatch_run, harness)}

  defp about(%DispatchRun{} = dispatch_run, harness, %WorkItem{public_id: public_id}),
    do: %{
      "kind" => about_kind(dispatch_run, harness),
      "subjects" => [%{"type" => "work_item", "ref" => public_id}]
    }

  defp about_kind(_dispatch_run, %{workflow: workflow}) when is_binary(workflow), do: workflow

  defp about_kind(%DispatchRun{workflow: workflow}, _harness) when is_binary(workflow),
    do: workflow

  defp about_kind(%DispatchRun{step: step}, _harness), do: step

  # end_claimed/3 ends the run of the queue, claimed, and its dispatch with `cause`; a
  # stale dispatch of it `run_ended`; the slot freed once. A run ended because the claim could not form it, gave an error, stored in the same
  # write (`Apiary.Dispatches.Settle`). The workspaces whose queue or slots changed.
  # Inside the transaction that holds the run of the queue.
  @doc false
  @spec end_claimed(
          DispatchRun.t(),
          atom | {:harness_unresolved, atom} | {:variables_invalid, String.t()},
          DateTime.t()
        ) ::
          [Ecto.UUID.t()]
  def end_claimed(%DispatchRun{id: id, workspace_id: workspace_id} = run, cause, now) do
    {cause, ended} =
      case cause do
        # A harness the claim could not read (`claim_failed/5`): the walk's code is the
        # end's detail, and the run gave an error.
        {:harness_unresolved, code} ->
          {:harness_unresolved, [end_detail: Atom.to_string(code), result_outcome: :error]}

        # Variables of a run beyond a limit (`resolved_ended/3`): the count or the size is
        # the end's detail.
        {:variables_invalid, detail} ->
          {:variables_invalid, [end_detail: detail] ++ gave(run, :variables_invalid)}

        cause ->
          {cause, gave(run, cause)}
      end

    {1, _rows} =
      Repo.update_all(from(r in DispatchRun, where: r.id == ^id),
        set: [state: :ended, end_cause: cause, updated_at: now] ++ ended
      )

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^id,
          where: is_nil(d.ended_at) and is_nil(d.stale_at) and is_nil(d.handed_over_at)
        ),
        set: [ended_at: now, end_cause: cause, updated_at: now]
      )

    {_count, _rows} =
      Repo.update_all(
        from(d in Dispatch,
          where: d.dispatch_run_id == ^id,
          where: is_nil(d.ended_at) and not is_nil(d.stale_at)
        ),
        set: [ended_at: now, end_cause: :run_ended, updated_at: now]
      )

    _ended = Queued.ended([id], now)
    [workspace_id | Slots.free({:runs, [id]}, now)]
  end

  defp gave(%DispatchRun{}, cause) when cause in @unformed, do: [result_outcome: :error]

  defp gave(%DispatchRun{}, _cause), do: []

  # The registered run, pending, with its run code, and, for an explore run, the image the
  # claim read for it (`Apiary.Environments.claim_image/4`), nil for the pool's default.
  # The run's record written when it was queued (`Apiary.Dispatches.Queued`) is updated,
  # locked `FOR UPDATE`, and keeps its id, its number and when it was queued.
  defp insert_run(%{run: dispatch_run} = locked, formed, through) do
    queued =
      Repo.one!(
        from r in Run,
          where: r.dispatch_run_id == ^dispatch_run.id,
          lock: "FOR UPDATE"
      )

    fields = registered(locked, formed, through)

    queued
    |> Ecto.Changeset.change(Map.drop(fields, [:inserted_at]))
    |> Repo.update!()
  end

  # The run's model keys as the claim formed them (`Apiary.Dispatches.RunSettings.build/2`),
  # one `run_model_keys` row each, after the run's row, which the claim has locked
  # `FOR UPDATE`. Their foreign keys take the provider and secret rows `FOR KEY SHARE`,
  # which `Apiary.Dispatches.RunSettings.hold/1` has already locked `FOR SHARE`, so the insert
  # waits for no lock that a provider's deletion takes first (`Apiary.Connections`). None
  # for a run with no key.
  defp insert_keys!(%Run{id: run_id}, %{keys: [_ | _] = keys}) do
    rows = Enum.map(keys, &Map.put(Map.take(&1, ModelKey.fields()), :run_id, run_id))
    {count, _rows} = Repo.insert_all(ModelKey, rows)
    ^count = length(rows)
    :ok
  end

  defp insert_keys!(_run, _settings), do: :ok

  # What the claim sets on the run it registers.
  defp registered(%{key: key, run: dispatch_run, now: now, body: body} = locked, formed, through) do
    %{
      organisation_id: dispatch_run.organisation_id,
      workspace_id: dispatch_run.workspace_id,
      node_run_id: dispatch_run.run_id,
      access_key_id: key.id,
      state: "pending",
      registered_at: now,
      registration_labels: formed.labels,
      registration_about: formed.about,
      registration_digest: :crypto.hash(:sha256, body),
      registration_variables: formed.variables,
      resume:
        Apiary.Runs.Transcript.resume_at_claim(
          dispatch_run,
          formed.settings && formed.settings.stored["runtime"]
        ),
      run_settings: formed.settings && formed.settings.stored,
      projected_sequence: Run.projected_from(%{registered_at: now}),
      dispatch_run_id: dispatch_run.id,
      configured_image: Map.get(locked, :image),
      features: Apiary.Features.recorded(),
      inserted_at: now,
      updated_at: now
    }
    |> Map.merge(Nodes.placement(key.node, dispatch_run.run_id))
    |> Map.merge(through)
    |> Map.merge((formed.settings && formed.settings.columns) || %{})
  end

  defp unavailable(what, exception) do
    Logger.error("#{what}: #{inspect(exception.__struct__)}")
    {:error, :unavailable}
  end

  # Bookkeeping after the commit: it never fails the answer. A failure is logged by its
  # module, or its kind, alone.
  defp broadcast(workspace_ids) do
    Dispatches.broadcast(workspace_ids)
  rescue
    exception -> not_told(exception)
  catch
    kind, _reason -> not_told(kind)
  end

  # broadcast_run/1 broadcasts the run an answer carries as changed: bookkeeping after
  # the commit, which never fails the answer. A failure is logged by its module, or its
  # kind, alone. An answer with no run is given back as it is.
  @doc false
  @spec broadcast_run(term) :: term
  def broadcast_run({:ok, %{run: %Run{} = run}} = handed_over) do
    Runs.broadcast_changed(run)
    handed_over
  rescue
    exception ->
      not_told(exception)
      handed_over
  catch
    kind, _reason ->
      not_told(kind)
      handed_over
  end

  def broadcast_run(refused), do: refused

  defp not_told(%{__struct__: module}), do: not_told(module)
  defp not_told(what), do: Logger.error("a change could not be told: #{inspect(what)}")
end
