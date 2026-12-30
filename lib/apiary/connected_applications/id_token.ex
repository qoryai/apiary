defmodule Apiary.ConnectedApplications.IdToken do
  @moduledoc """
  What a connected application reads of a person: a token signed with
  `Apiary.ConnectedApplications.SigningKey`, valid for 5 minutes, whose claims
  docs/contract/sign-in.md lists. It has the person's id; with the scope `email`, their
  email address; and with the scope `organisations`, the organisations they are a member of
  (`Apiary.Organisations.list_active_memberships/1`), the one they used last first. An
  organisation out of use is left out: Qory Apiary still shows it, read-only, which an
  application cannot know.
  """

  alias Apiary.Accounts.User
  alias Apiary.ConnectedApplications.{Application, Jwt, SigningKey}
  alias Apiary.Organisations

  @lifetime 300

  @doc "lifetime/0 is how long a token is valid, in seconds."
  @spec lifetime() :: pos_integer
  def lifetime, do: @lifetime

  @doc """
  issue/4 is the token about `user` for `application`, with `scopes`, issued now. `nonce` is
  the application's, in the first token of a sign-in alone; nil leaves it out.
  """
  @spec issue(Application.t(), %User{}, [String.t()], String.t() | nil) :: String.t()
  def issue(%Application{} = application, %User{} = user, scopes, nonce) do
    now = System.os_time(:second)

    claims =
      [
        {"iss", ApiaryWeb.Endpoint.url()},
        {"sub", user.id},
        {"aud", Application.client_id(application)},
        {"iat", now},
        {"exp", now + @lifetime}
      ] ++
        if(nonce, do: [{"nonce", nonce}], else: []) ++
        if("email" in scopes, do: email(user), else: []) ++
        if("organisations" in scopes, do: [{"organisations", organisations(user)}], else: [])

    claims |> Jason.OrderedObject.new() |> Jwt.sign(SigningKey.current())
  end

  defp email(user),
    do: [{"email", user.email}, {"email_verified", user.confirmed_at != nil}]

  defp organisations(user) do
    last_used = Organisations.last_used(user)

    user
    |> Organisations.list_active_memberships()
    |> Enum.sort_by(
      &Map.get(last_used, &1.organisation_id, DateTime.from_unix!(0)),
      {:desc, DateTime}
    )
    |> Enum.map(fn %{organisation: organisation, level: level} ->
      Jason.OrderedObject.new([
        {"id", organisation.id},
        {"slug", organisation.slug},
        {"name", organisation.name},
        {"level", level},
        {"url", ApiaryWeb.Endpoint.url() <> "/" <> organisation.slug}
      ])
    end)
  end
end
