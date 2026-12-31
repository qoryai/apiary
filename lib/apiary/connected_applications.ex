defmodule Apiary.ConnectedApplications do
  @moduledoc """
  The applications connected to this instance: each opens with a person's account here, by
  the part of OpenID Connect that docs/contract/sign-in.md describes. They are the
  instance's, so a connected application is open to the people of every organisation, and
  learns the organisations of each person who signs in.

  **Changes** are an instance admin's, after a recent sign-in (`create/2`, `update/3`,
  `delete/2`), under the instance actions `connected_application.create`,
  `connected_application.edit` and `connected_application.delete`. Each is an entry of the
  same name in the trail of the instance's organisation, about the organisation, with the
  application's id and name in `details`, and its name, addresses and the fingerprint of
  its key before and after.

  **The keys.** An application proves itself with its key, whose public half alone is kept
  (`Apiary.ConnectedApplications.PublicKey`). What it reads of a person is signed with
  `Apiary.ConnectedApplications.SigningKey`, made with the first application.

  **A sign-in** is one row (`Apiary.ConnectedApplications.SignIn`). `authorize/3` makes it,
  with a code of 60 seconds that works once; `exchange/3` takes the code, and `refresh/2`
  each refresh token after it, and both answer with a new
  `Apiary.ConnectedApplications.IdToken`. The row is read under a lock and by the
  application that proved itself, so one application's token means nothing to another. A
  sign-in ends, and its row goes, when

    * the person's session here ends, by logging out, here or in an application
      (`log_out/2`), by its age, by a password change or by an account out of use. A
      suspended membership ends nothing: the organisation is no longer in the next token;
    * a code is refused, or used again;
    * a refresh token comes that is neither the newest nor the one before it. That one is
      taken for 30 seconds after it was replaced, for two pages of the application that
      refresh at once; it answers with a new token about the person, and no refresh token;
    * the application is removed, or its address changes.

  `purge/1`, run every ten minutes, deletes the rows of sign-ins that ended unseen, the
  unused codes and the assertions past their time.
  """
  import Ecto.Query

  alias Apiary.{Access, Accounts, Audit, Organisations, Repo}
  alias Apiary.Accounts.{Scope, User, UserToken}

  alias Apiary.ConnectedApplications.{
    Application,
    Assertion,
    IdToken,
    PublicKey,
    SigningKey,
    SignIn
  }

  alias Apiary.Organisations.Organisation

  require Logger

  @code_seconds 60
  # How long the refresh token before the newest is taken after it was replaced.
  @overlap_seconds 30

  # The fields an entry of the audit trail has before and after a change.
  @recorded [:name, :address, :return_address, :public_key]

  @typedoc "Why a change is refused."
  @type refusal :: :sudo | :not_found | :forbidden

  @typedoc """
  What an application gets for a code or a refresh token: the signed token about the person,
  the scopes it was made with, and the next refresh token, nil where the application keeps
  the one it has.
  """
  @type answer :: %{
          id_token: String.t(),
          refresh_token: String.t() | nil,
          scopes: [String.t()]
        }

  ## The applications

  @doc "list/0 is every connected application, by name."
  @spec list() :: [Application.t()]
  def list, do: Repo.all(from a in Application, order_by: [asc: a.name, asc: a.id])

  @doc """
  list_for/2 is the applications that `user` opens in `organisation`: every one where what
  an application reads of the user has the organisation
  (`Apiary.Organisations.active_member?/2`), and none elsewhere, such as in a suspended
  organisation or in one the user is no member of.
  """
  @spec list_for(%User{}, %Organisation{} | nil) :: [Application.t()]
  def list_for(_user, nil), do: []

  def list_for(%User{} = user, %Organisation{} = organisation) do
    with [_ | _] = applications <- list() do
      if Organisations.active_member?(user, organisation), do: applications, else: []
    end
  end

  @doc "get/1 is the application with the id `id`, nil for none."
  @spec get(term) :: Application.t() | nil
  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Application, id)
      :error -> nil
    end
  end

  @doc "any?/0 is whether an application is connected."
  @spec any?() :: boolean
  def any?, do: Repo.exists?(Application)

  @doc """
  link/2 is the address that opens `application` in `organisation`. It gives no right: it
  only says which organisation to open.
  """
  @spec link(Application.t(), %Organisation{}) :: String.t()
  def link(%Application{address: address}, %Organisation{id: id}),
    do: address <> "?organisation=" <> id

  ## Changes

  @doc """
  create/2 connects an application with `attrs`: `name`, `address`, `return_address` and
  `public_key` (`Apiary.ConnectedApplications.Application.changeset/2`). The first one
  makes the signing key. `{:ok, application}`; `{:error, changeset}`; `{:error, :sudo}` for
  an instance admin who did not sign in recently; `{:error, :not_found}` for anyone outside
  the instance's organisation; or `{:error, :forbidden}` for anyone else there but an
  instance admin.
  """
  @spec create(Scope.t() | nil, map) ::
          {:ok, Application.t()} | {:error, Ecto.Changeset.t() | refusal}
  def create(scope, attrs) do
    change(scope, :"connected_application.create", fn instance ->
      with {:ok, application} <- %Application{} |> Application.changeset(attrs) |> Repo.insert(),
           _key = SigningKey.current(),
           :ok <- record(instance, :"connected_application.create", nil, application),
           do: {:ok, application}
    end)
  end

  @doc """
  update/3 changes the name, the addresses and the public key of `application` to `attrs`;
  one that is left out is kept. The results of `create/2`, with `{:error, :not_found}` for
  an application removed since. A changed address ends every sign-in to the application. A
  save that changes nothing leaves no entry.
  """
  @spec update(Scope.t() | nil, Application.t(), map) ::
          {:ok, Application.t()} | {:error, Ecto.Changeset.t() | refusal}
  def update(scope, %Application{} = application, attrs) do
    change(scope, :"connected_application.edit", fn instance ->
      with {:ok, current} <- locked(application),
           {:ok, updated} <- current |> Application.changeset(attrs) |> Repo.update(),
           :ok <- signed_out(current, updated),
           :ok <- record(instance, :"connected_application.edit", current, updated),
           do: {:ok, updated}
    end)
  end

  @doc "delete/2 removes `application`. The refusals of `update/3`."
  @spec delete(Scope.t() | nil, Application.t()) :: {:ok, Application.t()} | {:error, refusal}
  def delete(scope, %Application{} = application) do
    change(scope, :"connected_application.delete", fn instance ->
      with {:ok, current} <- locked(application),
           {:ok, deleted} <- Repo.delete(current),
           :ok <- record(instance, :"connected_application.delete", current, nil),
           do: {:ok, deleted}
    end)
  end

  # `fun` in one transaction, of the scope in the instance's organisation, once its person
  # may take `action` there and signed in recently.
  defp change(scope, action, fun) do
    instance = Access.in_instance(scope)

    with :ok <- Access.authorize(instance, action, Access.instance_organisation()),
         true <- Accounts.sudo_mode?(instance.user) || {:error, :sudo},
         do: Repo.transact(fn -> fun.(instance) end)
  end

  defp locked(%Application{id: id}) do
    case Repo.one(from a in Application, where: a.id == ^id, lock: "FOR UPDATE") do
      nil -> {:error, :not_found}
      application -> {:ok, application}
    end
  end

  # Its people signed in to the application under its old name.
  defp signed_out(%Application{address: address}, %Application{address: address}), do: :ok

  defp signed_out(%Application{id: id}, _renamed) do
    Repo.delete_all(from s in SignIn, where: s.application_id == ^id)
    :ok
  end

  defp record(instance, action, before, after_) do
    application = after_ || before
    details = %{application_id: application.id, application_name: application.name}

    case Audit.changed(recorded(before), recorded(after_), @recorded) do
      nil ->
        :ok

      changes ->
        data = Map.put(changes, :details, details)

        with {:ok, _entry} <- Audit.record(Repo, instance, action, instance.organisation, data),
             do: :ok
    end
  end

  defp recorded(nil), do: %{}

  defp recorded(%Application{} = application) do
    %{
      name: application.name,
      address: application.address,
      return_address: application.return_address,
      public_key: PublicKey.fingerprint(application.public_key)
    }
  end

  ## Signing in

  @doc """
  authorize/3 starts a sign-in of the person of the session `session_id`
  (`Apiary.Accounts.get_session/1`) to `application`, and is its code. `request` is what the
  application sent: `scopes`, `nonce` and `code_challenge`.
  """
  @spec authorize(Application.t(), Ecto.UUID.t(), %{
          scopes: [String.t()],
          nonce: String.t(),
          code_challenge: String.t()
        }) :: String.t()
  def authorize(%Application{id: application_id}, session_id, request) do
    id = Ecto.UUID.generate()
    {code, code_hash} = SignIn.new_token(id)

    Repo.insert!(%SignIn{
      id: id,
      application_id: application_id,
      session_id: session_id,
      scopes: request.scopes,
      nonce: request.nonce,
      code_challenge: request.code_challenge,
      code_hash: code_hash,
      code_expires_at: DateTime.add(DateTime.utc_now(), @code_seconds)
    })

    code
  end

  @doc """
  exchange/3 is the answer to `code` from the application that proved itself, with the
  `return_address` and the `code_verifier` it sent. Any refusal ends the sign-in.
  """
  @spec exchange(Application.t(), term, %{return_address: term, code_verifier: term}) ::
          {:ok, answer} | {:error, :refused}
  def exchange(%Application{} = application, code, request) do
    with_sign_in(application, code, fn sign_in, hash ->
      cond do
        not SignIn.same?(sign_in.code_hash, hash) ->
          {:end, "its code was used before"}

        past?(sign_in.code_expires_at) ->
          {:end, "its code is too old"}

        request.return_address != application.return_address ->
          {:end, "its code came with another return address"}

        not SignIn.same?(sign_in.code_challenge, challenge(request.code_verifier)) ->
          {:end, "its code came with a wrong code_verifier"}

        true ->
          {:ok, sign_in.nonce,
           code_hash: nil, code_expires_at: nil, code_challenge: nil, nonce: nil}
      end
    end)
  end

  @doc """
  refresh/2 is the answer to a refresh token from the application that proved itself. A token
  replaced more than 30 seconds ago, or before the one replaced last, ends the sign-in.
  """
  @spec refresh(Application.t(), term) :: {:ok, answer} | {:error, :refused}
  def refresh(%Application{} = application, token) do
    with_sign_in(application, token, fn sign_in, hash ->
      cond do
        SignIn.same?(sign_in.refresh_hash, hash) ->
          {:ok, nil, previous_refresh_hash: hash}

        SignIn.same?(sign_in.previous_refresh_hash, hash) and
            not past?(DateTime.add(sign_in.refreshed_at, @overlap_seconds)) ->
          :keep

        true ->
          {:end, "a refresh token was used again"}
      end
    end)
  end

  @doc """
  log_out/2 ends the whole session of the person whose sign-in to `application`, the one
  that proved itself, has the refresh token `token`, and so their sign-in to every
  application. The token before the newest is taken too, however long ago it was replaced:
  the application may not have read the answer to its last refresh. Any other token ends
  nothing. The result is `Apiary.Accounts.end_session/1`'s: the tokens whose open pages the
  caller disconnects.
  """
  @spec log_out(Application.t(), term) :: [%UserToken{}]
  def log_out(%Application{id: application_id}, token) do
    with {:ok, id, hash} <- SignIn.read_token(token),
         %SignIn{} = sign_in <- Repo.get_by(SignIn, id: id, application_id: application_id),
         true <-
           SignIn.same?(sign_in.refresh_hash, hash) or
             SignIn.same?(sign_in.previous_refresh_hash, hash) do
      Accounts.end_session_by_id(sign_in.session_id)
    else
      _none -> []
    end
  end

  @doc """
  purge/1 deletes, at `now`, the sign-ins whose code was never used in time and those whose
  session has ended, and the assertions past their time: how many rows.
  """
  @spec purge(DateTime.t()) :: non_neg_integer
  def purge(%DateTime{} = now) do
    {count, _rows} =
      Repo.delete_all(
        from s in SignIn,
          where:
            (not is_nil(s.code_hash) and s.code_expires_at < ^now) or
              s.session_id not in subquery(UserToken.live_session_ids_query())
      )

    count + Assertion.purge(now)
  end

  # The answer to a code or a refresh token of `application`, once `check` took it: `{:ok,
  # nonce, changes}` for a new refresh token, `:keep` for none, `{:end, why}` to end the
  # sign-in. The row is locked until the answer is made, and what ends it is committed.
  defp with_sign_in(application, token, check) do
    {:ok, result} =
      Repo.transact(fn ->
        with {:ok, id, hash} <- SignIn.read_token(token),
             %SignIn{} = sign_in <- locked_sign_in(id, application) do
          {:ok, answered(application, sign_in, check.(sign_in, hash))}
        else
          _none -> {:ok, refused(application, "no sign-in has the token")}
        end
      end)

    result
  end

  defp locked_sign_in(id, %Application{id: application_id}) do
    Repo.one(
      from s in SignIn,
        where: s.id == ^id and s.application_id == ^application_id,
        lock: "FOR UPDATE"
    )
  end

  defp answered(application, sign_in, {:end, why}) do
    Repo.delete!(sign_in)
    refused(application, why)
  end

  defp answered(application, sign_in, taken) do
    case Accounts.get_session_user(sign_in.session_id) do
      nil -> answered(application, sign_in, {:end, "the person's session has ended"})
      user -> {:ok, answer(application, user, sign_in, taken)}
    end
  end

  defp answer(application, user, sign_in, :keep) do
    %{
      id_token: IdToken.issue(application, user, sign_in.scopes, nil),
      refresh_token: nil,
      scopes: sign_in.scopes
    }
  end

  defp answer(application, user, sign_in, {:ok, nonce, changes}) do
    {refresh_token, refresh_hash} = SignIn.new_token(sign_in.id)

    sign_in
    |> Ecto.Changeset.change(changes)
    |> Ecto.Changeset.change(refresh_hash: refresh_hash, refreshed_at: DateTime.utc_now())
    |> Repo.update!()

    %{
      id_token: IdToken.issue(application, user, sign_in.scopes, nonce),
      refresh_token: refresh_token,
      scopes: sign_in.scopes
    }
  end

  defp refused(application, why) do
    Logger.warning(
      "a sign-in to a connected application is refused: #{why}, application=#{application.id}"
    )

    {:error, :refused}
  end

  defp past?(time), do: DateTime.after?(DateTime.utc_now(), time)

  defp challenge(verifier) when is_binary(verifier),
    do: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

  defp challenge(_none), do: ""
end
