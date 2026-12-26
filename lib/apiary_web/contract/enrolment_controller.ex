defmodule ApiaryWeb.Contract.EnrolmentController do
  @moduledoc """
  Enrolment, `POST /.well-known/qory-enrolment`: a machine enrols a new access key with an
  enrolment code an owner or an admin made on a node (the Forager contract's "Enrolment",
  `enrolment.schema.json`). The code and the proof authenticate it, so it goes through no
  `ApiaryWeb.Contract.SignedRequest`; a run code's also needs the signature of the
  gateway's relay, below. Its body is read raw (`ApiaryWeb.Contract.RawBody`)
  and strictly (`Apiary.Contract.Enrolment`); the code is redeemed by
  `Apiary.AccessKeys.enrol/2`.

  **The answers, in order** (the contract's "Enrolment"): unsigned until the code is
  accepted, the key passes the checks and the proof verifies under it; signed after.

    1. `413`, unsigned, for a body over 8 KiB (`ApiaryWeb.Contract.RawBody`);
    2. `415` `{"error":"unsupported_media_type"}`, unsigned, unless `Content-Type` is
       `application/json`, whatever its case and whatever parameters follow, in each
       value sent;
    3. `400` `bad_request`, unsigned, for a header the enrolment reads sent twice:
       `Content-Type` or `X-Qory-Contract-Version`;
    4. `429` `rate_limited`, unsigned, with `Retry-After`, past the limit of the address
       the request came from (`ApiaryWeb.Origin`): `rate` enrolments a second and `burst`
       at once, 1 and 10 unless `config :apiary, #{inspect(__MODULE__)}` says otherwise,
       counted by `Apiary.Runs.RateLimit`; a request refused at an earlier step spends
       nothing;
    5. `400` `unsupported_contract_version`, unsigned, for an `X-Qory-Contract-Version`
       that names no revision served (`ApiaryWeb.Contract.ContractVersion`);
    6. `400` `invalid_request`, unsigned, for a body the schema refuses, naming the
       members at fault;
    7. `401` `{"error":"unauthorized"}`, unsigned, when the code is not accepted: used,
       expired, cancelled, never made, made for another kind of node than its prefix
       names, carrying another fingerprint than the instance's key's, or made by someone
       who is no longer an owner or an admin of its workspace; or when the timestamp is
       more than 300 seconds from the server's clock;
    8. `409` `{"error":"key_invalid"}`, **unsigned**, for a public key the key checks
       refuse (`Apiary.Contract.Ed25519.decode_public_key/1`), checked first, or a proof
       that does not verify under it: nothing is signed for a proof no checked key made;
    9. `429` `rate_limited`, signed, with `Retry-After`, past the code's limit:
       `code_rate` requests a second and `code_burst` at once, 1 and 5 unless the same
       configuration says otherwise;
    10. `409` `key_invalid`, signed, for a public key the ledger holds: another access
        key's, or a revoked one's;
    11. `409` `key_limit`, signed, for a node that holds two keys;
    12. `201`, signed, with the access key id, its node and its kind, `stored_secrets`
        and the instance's keys: the key is active.

  An enrolment a gateway relays arrives from the gateway's address, its body unchanged,
  and is answered as any other: step 4 counts the gateway's address, one limit for every
  machine behind it, not raised for a gateway (`docs/contract-assumptions.md`).

  **A run code's relay.** The relay signs every enrolment it forwards as a POST under the
  gateway's access key: `X-Qory-Access-Key-Id`, `X-Qory-Instance-Id` and
  `X-Qory-Signature-Ed25519` over the request string
  (`Apiary.Contract.SignedMessage.request/5`) of the key id, the instance id, `POST`, the
  target as sent and the raw body byte for byte. For a run code (`qecr_`), those three
  headers are required, each once, the instance id of the contract's form, and the
  signature must verify as a signed request's does
  (`ApiaryWeb.Contract.SignedRequest.relayed/1`) under a live key of the gateway the claim
  bound the code to; any key of that node passes, so the key in use and the one that
  replaces it both do. A missing header, a signature that does not verify, or a key of
  another node is the `401` of step 7, the same status and body, and nothing is written.
  The body's timestamp window, the single use and the retry are as for any run code. For
  any other code the three headers are not read.

  The order of 8 to 12 is `Apiary.AccessKeys.enrol/2`'s. A signed answer is signed by
  `ApiaryWeb.Contract.SignedAnswer.put_enrolment/3`: `X-Qory-Signature-Ed25519`, the
  instance's signature of the enrolment answer string
  (`Apiary.Contract.SignedMessage.enrolment_answer/3`), under the enrolment answers'
  domain line `qory-enrol-answer-ed25519-v1`, whose line 3 is the request's `proof`
  exactly as sent, and `Cache-Control: no-store, no-transform`. Each signed body lists
  `apiary_public_key`, the instance's keys (`Apiary.SigningKey.apiary_public_key/0`); an
  unsigned one lists none.

  Nothing here logs the code, the proof or a key; the body is never in the parameters the
  request log sees.
  """
  use ApiaryWeb, :controller

  alias Apiary.{AccessKeys, SigningKey}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode}
  alias Apiary.Contract.Enrolment
  alias Apiary.Runs.{RateLimit, RunCode}
  alias ApiaryWeb.Contract.{ContractVersion, SignedAnswer, SignedRequest}

  @content_type "application/json"
  # The headers the enrolment reads, each refused when sent more than once.
  @once ["content-type", "x-qory-contract-version"]

  def create(conn, _params) do
    origin = ApiaryWeb.Origin.from_conn(conn)

    with :ok <- content_type(conn),
         :ok <- sent_once(conn),
         :ok <- within_rate(origin),
         {:ok, _version} <- version(conn),
         {:ok, request} <- Enrolment.decode(conn.assigns[:raw_body]) do
      case redeem(request, origin, conn) do
        {:ok, %{run_key: run_key} = redeemed} ->
          signed(conn, request, 201, run_answer(redeemed, run_key))

        {:ok, key} ->
          signed(conn, request, 201, answer(key))

        {:error, :unauthorized} ->
          unauthorized(conn)

        {:error, :key_unproven} ->
          conn
          |> put_status(409)
          |> json(%{error: "key_invalid"})

        {:error, {:rate_limited, seconds}} ->
          conn
          |> put_resp_header("retry-after", Integer.to_string(seconds))
          |> signed(request, 429, refusal(:rate_limited))

        {:error, :key_invalid} ->
          signed(conn, request, 409, refusal(:key_invalid))

        {:error, :key_limit} ->
          signed(conn, request, 409, refusal(:key_limit))
      end
    else
      {:refuse, status, code} ->
        conn
        |> put_status(status)
        |> json(%{error: code})

      {:error, {:rate_limited, seconds}} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(seconds))
        |> put_status(429)
        |> json(%{error: "rate_limited"})

      {:error, names} when is_list(names) ->
        conn
        |> put_status(400)
        |> json(%{error: "invalid_request", names: names})

      :unsupported_version ->
        ContractVersion.refuse(conn)
    end
  end

  # The media type, whatever its case and whatever parameters follow, in every value sent:
  # a request with none is refused, and one with two is left to `sent_once/1`.
  defp content_type(conn) do
    case get_req_header(conn, "content-type") do
      [] ->
        {:refuse, 415, "unsupported_media_type"}

      values ->
        if Enum.all?(values, &json?/1),
          do: :ok,
          else: {:refuse, 415, "unsupported_media_type"}
    end
  end

  defp json?(value) do
    [media_type | _parameters] = String.split(value, ";", parts: 2)
    String.downcase(String.trim(media_type)) == @content_type
  end

  defp sent_once(conn) do
    if Enum.any?(@once, &match?([_, _ | _], get_req_header(conn, &1))),
      do: {:refuse, 400, "bad_request"},
      else: :ok
  end

  # Counted by the address the request came from, once its content type and headers pass
  # and before the version or the body is looked at.
  defp within_rate(%{remote_ip: address}) do
    opts = Keyword.take(Application.get_env(:apiary, __MODULE__, []), [:rate, :burst])
    opts = Keyword.merge([rate: 1, burst: 10], opts)

    case RateLimit.check({:enrolment, address}, opts) do
      :ok -> :ok
      {:error, seconds} -> {:error, {:rate_limited, seconds}}
    end
  end

  # A run code (`qecr_`) is a run's, redeemed for its run key by `Apiary.Runs.RunCode`; any
  # other code a node's. A run code is answered in the order above, and steps 10 and 11
  # never apply to it: its `401` is also a code at or past its 15 minutes, a code of a run
  # that has ended, and a code redeemed before by another public key; its `201` has the
  # run's id, its run key and the instance's keys (`Apiary.Contract.Enrolment`,
  # `run_answer_body/1`), and makes no access key. The same public key is answered the
  # same run id and run key again while the code's 15 minutes last, with the server's keys
  # as they are at that moment. A run code is redeemed only as the gateway the claim bound
  # it to relays it (the moduledoc); the relay's headers are read for a run code alone. A
  # member key's code (`qecm_`) is a person's, redeemed by `Apiary.AccessKeys.enrol_member/2`
  # and answered as any other key's.
  defp redeem(%Enrolment{code_head: head} = request, origin, conn) do
    cond do
      EnrolmentCode.run_code?(head) ->
        RunCode.redeem(request, code_limit: code_limit(), relayed_by: relayed_by(conn))

      EnrolmentCode.of_kind?(head, :member) ->
        AccessKeys.enrol_member(request, origin: origin, code_limit: code_limit())

      true ->
        AccessKeys.enrol(request, origin: origin, code_limit: code_limit())
    end
  end

  # The id of the node whose live access key signed the request as a relay, or nil.
  defp relayed_by(conn) do
    case SignedRequest.relayed(conn) do
      {:ok, %AccessKey{node_id: node_id}} -> node_id
      :unauthorized -> nil
    end
  end

  # The code's limit, which `Apiary.AccessKeys.enrol/2` and `Apiary.Runs.RunCode.redeem/2`
  # count once the key is proven.
  defp code_limit do
    config = Application.get_env(:apiary, __MODULE__, [])
    [rate: Keyword.get(config, :code_rate, 1), burst: Keyword.get(config, :code_burst, 5)]
  end

  defp version(conn) do
    case ContractVersion.fetch(conn) do
      {:ok, version} -> {:ok, version}
      :error -> :unsupported_version
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_status(401)
    |> json(%{error: "unauthorized"})
  end

  defp answer(%AccessKey{node: node} = key) do
    Enrolment.answer_body(%{
      access_key_id: key.key_id,
      node_id: node.public_id,
      node_kind: node.kind,
      stored_secrets: node.kind == :gateway,
      apiary_public_key: SigningKey.apiary_public_key()
    })
  end

  defp run_answer(%{run_id: run_id} = redeemed, run_key) do
    Enrolment.run_answer_body(%{
      run_id: run_id,
      run_key: run_key,
      documents: redeemed[:documents],
      apiary_public_key: SigningKey.apiary_public_key()
    })
  end

  defp refusal(error), do: Enrolment.refusal_body(error, SigningKey.apiary_public_key())

  # Under the enrolment answers' own domain line; line 3 of the answer string is the
  # request's proof, exactly as sent.
  defp signed(conn, %Enrolment{proof: proof}, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> resp(status, body)
    |> SignedAnswer.put_enrolment(proof)
    |> send_resp()
  end
end
