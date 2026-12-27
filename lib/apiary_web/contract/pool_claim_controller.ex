defmodule ApiaryWeb.Contract.PoolClaimController do
  @moduledoc false

  # `POST /v1/pools/claim`, with which a node pool's starter claims a run waiting in its
  # workspace's queue (the provisioner contract's `claim.schema.json`). Reached only
  # through `ApiaryWeb.Contract.AdapterRequest` with `kind: :pool`, which verifies the
  # request under the pool's access key, refuses what comes before the body, and signs the
  # answer but a `401`. The body is read raw, up to 1 MiB (`ApiaryWeb.Contract.RawBody`).
  #
  # Then, in order:
  #
  #   1. a body the contract refuses is `400` `invalid_request`
  #      (`Apiary.Dispatches.Wire.claim/1`);
  #   2. a `time` more than 300 seconds from the clock, either way, or a request whose
  #      signature was accepted before, is `401`, unsigned
  #      (`ApiaryWeb.Contract.AdapterRequest.accept/2`), before anything is looked up;
  #   3. a `pool_id` other than the key's node pool is `403` `forbidden`, the same answer
  #      as any refusal of `Apiary.Access`: the pool, the workspace and the organisation
  #      are the key's alone, never the body's;
  #   4. the claim (`Apiary.Dispatches.claim/5`): the key read again, revoked or of an
  #      organisation out of use since, `401`, unsigned; `dispatch.claim` refused, `403`
  #      `forbidden`; the pool's choice of gateway leading to none, direct among them,
  #      `409` `no_gateway`; a run that could not be registered, or anything else Qory
  #      could not do, `503` `unavailable`, after which nothing was written;
  #   5. a run claimed is `200`, signed, with `Cache-Control: no-store, no-transform`:
  #      the contract's `claim-answer.schema.json`, its `revision` the request's, inside
  #      the signed body. The answer is the machine request: `dispatch_id`, `pool_id`
  #      (the key's node pool), `lease_until`, `run_code`, `gateway_url` and
  #      `max_lifetime_minutes`, and nothing of the run, its id, its step, its target or
  #      its work item. To a claim with `offers`, the answer adds `machine` and
  #      `machine_spec`, the run's machine type and its spec; to a claim without them, it
  #      has neither, and the starter starts its default machine (`Apiary.Dispatches.claim/5`).
  #      A claim with `prebuild_image` may be given a run that builds its target's
  #      environment image; a claim without it never is (`Apiary.Dispatches.claim/5`).
  #      `run_code` is the code the machine redeems for the run's key
  #      (`Apiary.Runs.RunCode`), given once, in this answer, and logged nowhere;
  #      `gateway_url` is the address of the gateway the pool's choice resolved to at the
  #      claim, the run key's `gateway_url`, which the run key is made only for when it
  #      passes `Apiary.Contract.GatewayUrl.valid?/1`, else the claim is `503`
  #      `unavailable`; `max_lifetime_minutes`, the minutes the starter lets the machine
  #      live, is the lifetime the claim kept on its dispatch: the most the run's sessions
  #      can take, from their time limits, up to the most the contract allows; 1480 for a
  #      run with no time limit; and 75 minutes more for a run that builds its target's
  #      environment image (`Apiary.Dispatches.RunEnd.lifetime_minutes/3`).
  #
  # **The hold.** While the pool can claim nothing, its workspace's queue empty or the
  # pool at its instance limit, the request is held, up to its `wait_seconds`: it listens
  # on its workspace's topic (`Apiary.Dispatches.subscribe/1`), or, for the instance's
  # node pool, on the instance's topic, where a change of any workspace is told, and
  # tries again each time it is told of a change there, and at each poll besides, then
  # answers `204`, signed, with no body, at the end of the hold. Every try reads the key
  # again and asks `dispatch.claim` again, so a key revoked, or an organisation out of
  # use, while the request waits is refused before a dispatch is handed out.
  # `wait_seconds` 0 tries once. A key holds at most `holds_per_key/0` requests at once,
  # 2, as a key reading its change feed does (`ApiaryWeb.Contract.ChangesController`): a
  # request that would be a third hold of its key is answered at once as a hold that
  # ended, `204`. A request that claims a run at its first try is no hold. Each hold takes
  # a slot of the key, `{key id, n}`, in the unique `Registry` `Holds`: the hold's process
  # gives it back when the hold ends, however it ends, and the registry frees it when the
  # process exits.
  #
  # **The stop.** Once the endpoint is stopping (`ApiaryWeb.EndpointDeadline`), a hold ends
  # at once, as one that ended, and a claim is answered `204` with no try, so no run is
  # handed out. The answer closes the connection.
  #
  # How long a hold lasts at most and how often it tries again besides are `hold` and
  # `poll`, in milliseconds, of `config :apiary, ApiaryWeb.Contract.PoolClaimController`,
  # 25,000 and 1,000 unless set. Nothing here logs a header, the body or a signature.

  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :factory

  alias Apiary.AccessKeys.AccessKey
  alias Apiary.Dispatches
  alias Apiary.Dispatches.Wire
  alias ApiaryWeb.Contract.{AdapterRequest, DispatchAnswer}
  alias ApiaryWeb.{Endpoint, EndpointDeadline}

  @hold 25_000
  @poll 1_000
  @holds_per_key 2
  @holds __MODULE__.Holds

  @doc false
  def create(conn, _params) do
    with {:ok, body} <- Wire.decode(conn.assigns.raw_body),
         {:ok, claim} <- Wire.claim(body),
         {:ok, conn} <- AdapterRequest.accept(conn, claim.time) do
      accepted(conn, claim)
    else
      :error -> refuse(conn, 400, "invalid_request")
      :unauthorized -> refuse(conn, 401, "unauthorized")
    end
  end

  # The claim of a request accepted: `conn` is the one `accept/2` marked.
  defp accepted(conn, claim) do
    key = conn.assigns.access_key

    with :ok <- same_pool(claim.pool_id, key),
         {:ok, %{} = claimed} <-
           claim(
             key,
             {conn.assigns.raw_body, claim.offers, claim.prebuild_image},
             claim.wait_seconds
           ) do
      answer(conn, claimed)
    else
      {:ok, :none} -> conn |> EndpointDeadline.close_if_stopping(Endpoint) |> send_resp(204, "")
      {:error, :unauthorized} -> refuse(conn, 401, "unauthorized")
      {:error, :forbidden} -> refuse(conn, 403, "forbidden")
      {:error, :no_gateway} -> refuse(conn, 409, "no_gateway")
      {:error, :unavailable} -> refuse(conn, 503, "unavailable")
    end
  end

  # How many requests a key holds at once.
  @doc false
  @spec holds_per_key() :: pos_integer
  def holds_per_key, do: @holds_per_key

  # No `pool_id`, or the key's node pool's; any other is refused as an unknown one is.
  defp same_pool(nil, _key), do: :ok

  defp same_pool(pool_id, %AccessKey{node: %{public_id: public_id}})
       when is_binary(public_id) and pool_id == public_id,
       do: :ok

  defp same_pool(_pool_id, _key), do: {:error, :forbidden}

  # `request` is the claim's raw body, its offers and its prebuild image.
  defp claim(key, request, 0), do: try_claim(key, request)

  defp claim(%AccessKey{} = key, request, wait_seconds) do
    topic = topic(key)
    settings = Application.get_env(:apiary, __MODULE__) || []
    hold = min(wait_seconds * 1_000, Keyword.get(settings, :hold, @hold))
    poll = Keyword.get(settings, :poll, @poll)

    # Listening before the first try, so no change or stop told between the try and the wait
    # is missed; and no longer once the request is answered, as the process may serve the
    # connection's next request.
    :ok = Dispatches.subscribe(topic)
    :ok = EndpointDeadline.subscribe(Endpoint)

    try do
      case try_claim(key, request) do
        {:ok, :none} = none -> hold(key, request, none, now() + hold, poll)
        other -> other
      end
    after
      EndpointDeadline.unsubscribe(Endpoint)
      Dispatches.unsubscribe(topic)
      flush()
    end
  end

  # The topic a hold listens on: the key's workspace, or the instance's for the key of
  # the instance's node pool, which has none.
  defp topic(%AccessKey{workspace_id: nil}), do: :instance
  defp topic(%AccessKey{workspace_id: workspace_id}), do: workspace_id

  # Holds while a slot of the key is free; a key with none answers at once.
  defp hold(%AccessKey{id: key_id} = key, request, none, deadline, poll) do
    case take_slot(key_id) do
      nil ->
        none

      slot ->
        try do
          wait(key, request, deadline, poll)
        after
          Registry.unregister(@holds, slot)
        end
    end
  end

  # The first free slot of the key, taken by this process, or nil when every one is held.
  defp take_slot(key_id) do
    Enum.find_value(1..@holds_per_key, fn n ->
      case Registry.register(@holds, {key_id, n}, nil) do
        {:ok, _owner} -> {key_id, n}
        {:error, {:already_registered, _pid}} -> nil
      end
    end)
  end

  # Waits for a change told, or the poll, then tries again, until a try claims a run or
  # is refused, the deadline passes, or the endpoint is stopping.
  defp wait(key, request, deadline, poll) do
    left = deadline - now()

    if left > 0 and not EndpointDeadline.stopping?(Endpoint) do
      receive do
        {Dispatches, :changed} -> flush()
        {EndpointDeadline, :stopping} -> :ok
      after
        min(poll, left) -> :ok
      end

      case try_claim(key, request) do
        {:ok, :none} -> wait(key, request, deadline, poll)
        other -> other
      end
    else
      {:ok, :none}
    end
  end

  # While the endpoint is stopping, no run is handed out.
  defp try_claim(key, {body, offers, prebuild_image}) do
    if EndpointDeadline.stopping?(Endpoint),
      do: {:ok, :none},
      else: Dispatches.claim(key, Dispatches.now(), body, offers, prebuild_image)
  end

  # The changes told meanwhile, which one try covers.
  defp flush do
    receive do
      {Dispatches, :changed} -> flush()
    after
      0 -> :ok
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp answer(conn, %{dispatch: dispatch, pool: pool} = claimed) do
    body =
      Jason.encode!(
        Jason.OrderedObject.new(
          [
            {"version", 1},
            {"revision", conn.assigns.contract_version},
            {"dispatch_id", dispatch.public_id},
            {"pool_id", pool.public_id},
            {"lease_until", DispatchAnswer.time(dispatch.lease_until)}
          ] ++
            machine(dispatch) ++
            [
              {"run_code", claimed.run_code},
              {"gateway_url", claimed.gateway_url},
              {"max_lifetime_minutes", dispatch.machine_lifetime_minutes}
            ]
        )
      )

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, body)
  end

  # The run's machine type and its spec, for a claim with offers alone
  # (`Apiary.Dispatches.claim/5`).
  defp machine(%{machine_type: key, machine_spec: %{} = spec}) when is_binary(key) do
    [
      {"machine", key},
      {"machine_spec",
       Jason.OrderedObject.new(
         for member <- ~w(vcpus memory_mib disk_gib arch virtualization),
             do: {member, spec[member]}
       )}
    ]
  end

  defp machine(_dispatch), do: []

  defp refuse(conn, status, code), do: conn |> put_status(status) |> json(%{error: code})
end
