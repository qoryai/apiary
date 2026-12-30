defmodule Apiary.ConnectedApplications.SignInTest do
  @moduledoc """
  A sign-in to a connected application (`Apiary.ConnectedApplications.authorize/3`,
  `exchange/3`, `refresh/2`, `log_out/2`): what each token is taken for, what the
  application reads of the person, and what ends it.
  """
  # Not async: connecting an application writes in the instance's organisation, which every
  # test shares.
  use Apiary.DataCase, async: false
  use Oban.Testing, repo: Apiary.Repo

  import Apiary.AccountsFixtures, only: [offset_user_token: 3]
  import Apiary.ConnectedApplicationsFixtures
  import Apiary.OrganisationsFixtures
  import ExUnit.CaptureLog

  alias Apiary.{Accounts, ConnectedApplications, Organisations}
  alias Apiary.Accounts.UserToken
  alias Apiary.Adapters.SeenRequestsPurge
  alias Apiary.ConnectedApplications.{Jwt, SignIn}

  setup do
    fixture = sign_up_fixture()
    application = application_fixture()
    session = session_fixture(fixture.user)
    Map.merge(fixture, %{application: application, session: session})
  end

  defp code(ctx, attrs \\ %{}),
    do:
      ConnectedApplications.authorize(
        ctx.application,
        ctx.session.session_id,
        sign_in_request(attrs)
      )

  defp exchange(ctx, code, changes \\ %{}) do
    request = %{
      return_address: ctx.application.return_address,
      code_verifier: code_verifier()
    }

    ConnectedApplications.exchange(ctx.application, code, Map.merge(request, changes))
  end

  defp signed_in(ctx, attrs \\ %{}) do
    {:ok, answer} = exchange(ctx, code(ctx, attrs))
    answer
  end

  defp claims(%{id_token: token}) do
    {:ok, claims} = Jwt.claims(token)
    claims
  end

  defp count, do: Repo.aggregate(SignIn, :count)

  # Each refusal leaves a line in the log, which names no token.
  defp refused(fun, why) do
    {result, log} = with_log(fun)
    assert result == {:error, :refused}
    assert log =~ why
    refute log =~ "qas_"
  end

  defp put!(changes), do: Repo.update_all(SignIn, set: changes)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)

  describe "a code" do
    test "gives the token about the person, once", ctx do
      code = code(ctx)
      assert {:ok, answer} = exchange(ctx, code)

      assert answer.scopes == ~w(openid email organisations)
      claims = claims(answer)

      assert %{
               "iss" => issuer,
               "sub" => sub,
               "aud" => aud,
               "nonce" => "a nonce",
               "email" => email,
               "email_verified" => true,
               "organisations" => [organisation]
             } = claims

      assert issuer == ApiaryWeb.Endpoint.url()
      assert {sub, aud, email} == {ctx.user.id, ctx.application.address, ctx.user.email}
      assert claims["exp"] - claims["iat"] == 300

      assert organisation == %{
               "id" => ctx.organisation.id,
               "slug" => ctx.organisation.slug,
               "name" => ctx.organisation.name,
               "level" => "owner",
               "url" => "#{issuer}/#{ctx.organisation.slug}"
             }

      # Used again, it ends the sign-in it made.
      refused(fn -> exchange(ctx, code) end, "used before")

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, answer.refresh_token) end,
        "no sign-in"
      )
    end

    test "gives what the scopes ask, and no more", ctx do
      claims = ctx |> signed_in(%{scopes: ["openid"]}) |> claims()
      assert claims |> Map.keys() |> Enum.sort() == ~w(aud exp iat iss nonce sub)
    end

    test "is refused late, with another return address and without its code_verifier, and is gone",
         ctx do
      for {changes, why} <- [
            {%{return_address: ctx.application.return_address <> "/"}, "return address"},
            {%{return_address: nil}, "return address"},
            {%{code_verifier: "another"}, "code_verifier"},
            {%{code_verifier: nil}, "code_verifier"}
          ] do
        code = code(ctx)
        refused(fn -> exchange(ctx, code, changes) end, why)
        refused(fn -> exchange(ctx, code) end, "no sign-in")
      end

      code = code(ctx)
      put!(code_expires_at: ago(1))
      refused(fn -> exchange(ctx, code) end, "too old")
      assert count() == 0
    end

    test "is another application's nothing, and stays its own application's", ctx do
      code = code(ctx)
      other = application_fixture()
      request = %{return_address: other.return_address, code_verifier: code_verifier()}

      refused(fn -> ConnectedApplications.exchange(other, code, request) end, "no sign-in")
      assert {:ok, %{refresh_token: refresh_token}} = exchange(ctx, code)

      refused(fn -> ConnectedApplications.refresh(other, refresh_token) end, "no sign-in")
      assert {:ok, _answer} = ConnectedApplications.refresh(ctx.application, refresh_token)
    end

    test "is no refresh token", ctx do
      code = code(ctx)
      refused(fn -> ConnectedApplications.refresh(ctx.application, code) end, "used again")
      assert count() == 0

      for token <- [nil, "", "qas_", "qas_!", ["a"], String.replace(code, "qas_", "")],
          do: refused(fn -> exchange(ctx, token) end, "no sign-in")
    end
  end

  describe "a refresh token" do
    test "gives a new token about the person, and the next refresh token", ctx do
      first = signed_in(ctx)
      assert {:ok, second} = ConnectedApplications.refresh(ctx.application, first.refresh_token)
      refute is_map_key(claims(second), "nonce")
      assert second.refresh_token != first.refresh_token
      assert {:ok, _third} = ConnectedApplications.refresh(ctx.application, second.refresh_token)
    end

    test "sent by two pages at once, answers the second without a next one", ctx do
      first = signed_in(ctx)
      {:ok, second} = ConnectedApplications.refresh(ctx.application, first.refresh_token)

      assert {:ok, %{refresh_token: nil} = late} =
               ConnectedApplications.refresh(ctx.application, first.refresh_token)

      assert claims(late)["sub"] == ctx.user.id
      assert {:ok, _third} = ConnectedApplications.refresh(ctx.application, second.refresh_token)
    end

    test "ends the sign-in when it was replaced more than 30 seconds ago, or twice", ctx do
      first = signed_in(ctx)
      {:ok, second} = ConnectedApplications.refresh(ctx.application, first.refresh_token)
      put!(refreshed_at: ago(31))

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, first.refresh_token) end,
        "used again"
      )

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, second.refresh_token) end,
        "no sign-in"
      )

      first = signed_in(ctx)
      {:ok, second} = ConnectedApplications.refresh(ctx.application, first.refresh_token)
      {:ok, _third} = ConnectedApplications.refresh(ctx.application, second.refresh_token)

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, first.refresh_token) end,
        "used again"
      )

      assert count() == 0
    end
  end

  describe "the organisations" do
    test "are the memberships in use, the one used last first", ctx do
      %{scope: second} = sign_up_fixture()
      %{scope: third} = sign_up_fixture()
      %{membership: suspended} = join_fixture(second, ctx.user)
      join_fixture(third, ctx.user)

      ids = fn answer -> Enum.map(claims(answer)["organisations"], & &1["id"]) end

      [first_id, second_id, third_id] = [
        ctx.organisation.id,
        second.organisation.id,
        third.organisation.id
      ]

      Repo.delete_all("last_workspaces")

      answer = signed_in(ctx)
      assert ids.(answer) == [first_id, second_id, third_id]

      for workspace <- [ctx.workspace, third.workspace, second.workspace, third.workspace],
          do: Organisations.remember_workspace(workspace_scope(ctx.user, workspace))

      {:ok, answer} = ConnectedApplications.refresh(ctx.application, answer.refresh_token)
      assert ids.(answer) == [third_id, second_id, first_id]

      assert {:ok, _suspended} = Organisations.suspend_member(second, suspended.id)
      {:ok, answer} = ConnectedApplications.refresh(ctx.application, answer.refresh_token)
      assert ids.(answer) == [third_id, first_id]

      assert Enum.map(claims(answer)["organisations"], & &1["level"]) == ~w(member owner)
    end
  end

  describe "a sign-in ends" do
    test "with the person's session, also after its token was replaced", ctx do
      answer = signed_in(ctx)
      code = code(ctx)
      replaced = Accounts.generate_user_session_token(ctx.user, ctx.session.token)

      # The first token is gone, as when its 14 days are over: the session lasts.
      Repo.delete_all(from t in UserToken, where: t.token == ^ctx.session.token)
      assert {:ok, answer} = ConnectedApplications.refresh(ctx.application, answer.refresh_token)

      Accounts.end_session(replaced)

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, answer.refresh_token) end,
        "session has ended"
      )

      refused(fn -> exchange(ctx, code) end, "session has ended")
      assert count() == 0
    end

    test "once the session's token is too old, and the clean-up takes the rest", ctx do
      answer = signed_in(ctx)
      _another = signed_in(ctx)
      offset_user_token(ctx.session.token, -15, :day)

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, answer.refresh_token) end,
        "session has ended"
      )

      assert count() == 1
      assert ConnectedApplications.purge(DateTime.utc_now()) == 1
      assert count() == 0
    end

    test "not with another session of the person", ctx do
      answer = signed_in(ctx)
      Accounts.end_session(session_fixture(ctx.user).token)
      assert {:ok, _answer} = ConnectedApplications.refresh(ctx.application, answer.refresh_token)
    end

    test "with the account", ctx do
      answer = signed_in(ctx)

      Repo.update_all(from(u in Accounts.User, where: u.id == ^ctx.user.id),
        set: [deleted_at: DateTime.utc_now(:second)]
      )

      refused(
        fn -> ConnectedApplications.refresh(ctx.application, answer.refresh_token) end,
        "session has ended"
      )
    end

    test "with a changed address of the application, not with a changed name, and with its removal",
         ctx do
      admin = instance_admin_scope()
      answer = signed_in(ctx)
      {:ok, application} = ConnectedApplications.update(admin, ctx.application, %{name: "Ledger"})
      assert {:ok, answer} = ConnectedApplications.refresh(application, answer.refresh_token)

      {:ok, application} =
        ConnectedApplications.update(admin, application, %{address: "https://new.example.com"})

      refused(
        fn -> ConnectedApplications.refresh(application, answer.refresh_token) end,
        "no sign-in"
      )

      ctx = %{ctx | application: application}
      assert claims(signed_in(ctx))["aud"] == "https://new.example.com"
      assert {:ok, _deleted} = ConnectedApplications.delete(admin, application)
      assert count() == 0
    end
  end

  describe "log_out/2" do
    defp log_out(application, token) do
      for %{token: token} <- ConnectedApplications.log_out(application, token), do: token
    end

    defp live?(session), do: Accounts.get_session_user(session.session_id) != nil

    test "ends the whole session, and so the sign-ins to every application", ctx do
      answer = signed_in(ctx)
      other = %{ctx | application: application_fixture()}
      other_answer = signed_in(other)
      replaced = Accounts.generate_user_session_token(ctx.user, ctx.session.token)
      elsewhere = session_fixture(ctx.user)

      assert Enum.sort(log_out(ctx.application, answer.refresh_token)) ==
               Enum.sort([ctx.session.token, replaced])

      refute live?(ctx.session)
      assert live?(elsewhere)

      for {application, token} <- [
            {ctx.application, answer.refresh_token},
            {other.application, other_answer.refresh_token}
          ],
          do:
            refused(
              fn -> ConnectedApplications.refresh(application, token) end,
              "session has ended"
            )

      # Asked again, there is nothing left to end.
      assert log_out(ctx.application, answer.refresh_token) == []
    end

    test "takes the token before the newest at any time, and none before that one", ctx do
      first = signed_in(ctx)
      {:ok, second} = ConnectedApplications.refresh(ctx.application, first.refresh_token)
      {:ok, _third} = ConnectedApplications.refresh(ctx.application, second.refresh_token)
      put!(refreshed_at: ago(3600))

      assert log_out(ctx.application, first.refresh_token) == []
      assert live?(ctx.session)
      assert log_out(ctx.application, second.refresh_token) == [ctx.session.token]
    end

    test "ends nothing for another application's token, a code and what is no token", ctx do
      code = code(ctx)
      answer = signed_in(ctx)
      unknown = "qas_" <> Base.url_encode64(:crypto.strong_rand_bytes(48), padding: false)

      assert log_out(application_fixture(), answer.refresh_token) == []

      for token <- [code, unknown, "qas_", "", nil],
          do: assert(log_out(ctx.application, token) == [])

      assert live?(ctx.session)
      assert {:ok, _answer} = ConnectedApplications.refresh(ctx.application, answer.refresh_token)
      assert {:ok, _answer} = exchange(ctx, code)
    end
  end

  test "the job that cleans up every ten minutes deletes what is over", ctx do
    _over = signed_in(ctx)
    Accounts.end_session(ctx.session.token)
    assert count() == 1
    assert :ok = perform_job(SeenRequestsPurge, %{})
    assert count() == 0
  end

  test "purge/1 deletes what is over, and keeps the rest", ctx do
    kept = signed_in(ctx)
    waiting = code(ctx)
    ended = session_fixture(ctx.user)
    _over = signed_in(%{ctx | session: ended})
    Accounts.end_session(ended.token)
    assert count() == 3

    assert ConnectedApplications.purge(DateTime.utc_now()) == 1
    assert {:ok, _answer} = exchange(ctx, waiting)

    _unused = code(ctx)
    assert ConnectedApplications.purge(DateTime.add(DateTime.utc_now(), 61)) == 1
    assert {:ok, _answer} = ConnectedApplications.refresh(ctx.application, kept.refresh_token)
  end
end
