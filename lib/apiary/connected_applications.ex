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
  """
  import Ecto.Query

  alias Apiary.{Access, Accounts, Audit, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.ConnectedApplications.{Application, PublicKey, SigningKey}
  alias Apiary.Organisations.Organisation

  # The fields an entry of the audit trail has before and after a change.
  @recorded [:name, :address, :return_address, :public_key]

  @typedoc "Why a change is refused."
  @type refusal :: :sudo | :not_found | :forbidden

  ## The applications

  @doc "list/0 is every connected application, by name."
  @spec list() :: [Application.t()]
  def list, do: Repo.all(from a in Application, order_by: [asc: a.name, asc: a.id])

  @doc "get/1 is the application with the id `id`, nil for none."
  @spec get(term) :: Application.t() | nil
  def get(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get(Application, id)
      :error -> nil
    end
  end

  @doc """
  link/2 is the address that opens `application` in `organisation`. It gives no right: it
  only says which organisation to open.
  """
  @spec link(Application.t(), Organisation.t()) :: String.t()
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
  an application removed since. A save that changes nothing leaves no entry.
  """
  @spec update(Scope.t() | nil, Application.t(), map) ::
          {:ok, Application.t()} | {:error, Ecto.Changeset.t() | refusal}
  def update(scope, %Application{} = application, attrs) do
    change(scope, :"connected_application.edit", fn instance ->
      with {:ok, current} <- locked(application),
           {:ok, updated} <- current |> Application.changeset(attrs) |> Repo.update(),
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
end
