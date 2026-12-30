defmodule Apiary.ConnectedApplications.RacesTest do
  @moduledoc """
  Two refreshes at once of a sign-in to a connected application, each on a connection of
  its own (`Apiary.Races`): the second waits for the first, and does not end the sign-in.
  """
  use ExUnit.Case, async: false

  import Apiary.ConnectedApplicationsFixtures
  import Apiary.Races

  alias Apiary.{ConnectedApplications, Repo}
  alias Apiary.ConnectedApplications.{Application, SigningKey}

  setup_all :clean_up_leftovers
  setup :setup_races

  # The instance's tables, which no organisation takes with it.
  setup_all do: remove()

  setup do: on_exit(&remove/0)

  defp remove do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      for table <- [Application, SigningKey], do: Repo.delete_all(table)
    end)

    :ok
  end

  test "both get a token about the person, and one gets the next refresh token" do
    %{user: user} = sign_up()
    session = session_fixture(user)

    application =
      %Application{} |> Application.changeset(application_attrs()) |> Repo.insert!()

    code = ConnectedApplications.authorize(application, session.session_id, sign_in_request())

    {:ok, %{refresh_token: token}} =
      ConnectedApplications.exchange(application, code, %{
        return_address: application.return_address,
        code_verifier: code_verifier()
      })

    {first, first_pid} = hold(fn -> ConnectedApplications.refresh(application, token) end)
    assert {:ok, %{refresh_token: "qas_" <> _next = next}} = first.result

    second = start(fn -> ConnectedApplications.refresh(application, token) end)
    await_blocked(second.backend, first_pid)
    commit(first)

    assert {:ok, %{refresh_token: nil, id_token: _token}} = Task.await(second.task)
    assert {:ok, _answer} = ConnectedApplications.refresh(application, next)
  end
end
