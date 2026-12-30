defmodule Apiary.ConnectedApplications.Assertion do
  @moduledoc """
  How a connected application proves itself (`private_key_jwt`, RFC 7523): a token that it
  signs with its key for one request (`Apiary.ConnectedApplications.Jwt`), with the claims

    * `iss` and `sub`: the application's address;
    * `aud`: this instance's address, as text or as a list of one;
    * `exp`: not past, and at most 5 minutes ahead;
    * `iat` and `nbf`, where it has them: not ahead;
    * `jti`: at most 255 bytes, never sent before.

  The clocks may differ by 60 seconds. The `jti` is recorded last, as its SHA-256, in the
  table `application_assertions`, whose primary key is the application and the hash, so an
  assertion works once, on every node of a cluster.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.ConnectedApplications.{Application, Jwt}
  alias Apiary.Repo

  @lifetime 300
  @leeway 60

  @typedoc "Why an assertion is refused."
  @type refusal ::
          :no_assertion
          | :unknown_application
          | :signature
          | :audience
          | :times
          | :jti
          | :replayed

  @doc """
  prove/3 is the application that `assertion` proves at `now`, for the instance of the
  address `issuer`; or, for the log, why it is refused and the application it names, nil
  for none that is connected.
  """
  @spec prove(term, String.t(), DateTime.t()) ::
          {:ok, Application.t()} | {:error, refusal, Application.t() | nil}
  def prove(assertion, issuer, %DateTime{} = now) do
    with {:ok, %{"sub" => client_id}} <- unproven(assertion),
         {:ok, application} <- application(client_id) do
      with {:ok, claims} <- verified(assertion, application),
           :ok <- issued_by(claims, application),
           :ok <- audience(claims, issuer),
           :ok <- times(claims, DateTime.to_unix(now)),
           :ok <- once(claims, application) do
        {:ok, application}
      else
        {:error, reason} -> {:error, reason, application}
      end
    else
      {:error, reason} -> {:error, reason, nil}
    end
  end

  @doc "purge/1 deletes what is kept of the assertions past their time at `now`."
  @spec purge(DateTime.t()) :: non_neg_integer
  def purge(%DateTime{} = now) do
    {count, _rows} =
      Repo.delete_all(from a in "application_assertions", where: a.expires_at < ^now)

    count
  end

  defp unproven(assertion) do
    case Jwt.claims(assertion) do
      {:ok, %{"sub" => _client_id} = claims} -> {:ok, claims}
      _other -> {:error, :no_assertion}
    end
  end

  defp application(client_id) do
    case Application.by_client_id(client_id) do
      nil -> {:error, :unknown_application}
      application -> {:ok, application}
    end
  end

  defp verified(assertion, application) do
    with :error <- Jwt.verify(assertion, application.public_key), do: {:error, :signature}
  end

  defp issued_by(claims, application) do
    if claims["iss"] == Application.client_id(application),
      do: :ok,
      else: {:error, :unknown_application}
  end

  defp audience(claims, issuer),
    do: if(claims["aud"] in [issuer, [issuer]], do: :ok, else: {:error, :audience})

  defp times(%{"exp" => exp} = claims, now) when is_integer(exp) do
    if exp > now - @leeway and exp <= now + @lifetime + @leeway and
         Enum.all?(["iat", "nbf"], &not_ahead?(claims[&1], now)),
       do: :ok,
       else: {:error, :times}
  end

  defp times(_claims, _now), do: {:error, :times}

  defp not_ahead?(nil, _now), do: true
  defp not_ahead?(time, now), do: is_integer(time) and time <= now + @leeway

  # Kept for twice the leeway after `exp`: the clocks of the nodes may differ too.
  defp once(%{"jti" => jti, "exp" => exp}, %Application{id: id})
       when is_binary(jti) and byte_size(jti) in 1..255 do
    row = %{
      application_id: Ecto.UUID.dump!(id),
      jti_hash: :crypto.hash(:sha256, jti),
      expires_at: DateTime.from_unix!((exp + 2 * @leeway) * 1_000_000, :microsecond)
    }

    case Repo.insert_all("application_assertions", [row], on_conflict: :nothing) do
      {1, _rows} -> :ok
      {0, _rows} -> {:error, :replayed}
    end
  end

  defp once(_claims, _application), do: {:error, :jti}
end
