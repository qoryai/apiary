defmodule ApiaryWeb.Contract.LoginControllerTest do
  # The log-in from the terminal, `POST /v1/login/code`, `POST /v1/login` and
  # `GET /v1/member` (`ApiaryWeb.Contract.LoginController`, `MemberController`), up to the
  # enrolment that makes the key. The bodies are those of the member contract's fixtures.
  # Not async: the instance's features and the limits are the node's, and some tests change
  # the tables.
  use ApiaryWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog
  import Apiary.AccessKeysFixtures
  import Apiary.AccountsFixtures
  import Apiary.ContractFixtures
  import Apiary.OrganisationsFixtures

  alias Apiary.{AccessKeys, Accounts, Repo, SigningKey}
  alias Apiary.AccessKeys.{AccessKey, EnrolmentCode}
  alias Apiary.Accounts.{User, UserToken}
  alias Apiary.Audit.Entry
  alias ApiaryWeb.AttemptLimits
  alias ApiaryWeb.Contract.SignedRequest

  @moduletag with_features: Apiary.Features.all(), unreleased: true

  @password "example-password"
  @attempt "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
  @unauthorized ~s({"error":"unauthorized"})

  setup do
    # A code asked for is looked up and emailed after the answer: that is done, before the
    # test's connection goes.
    on_exit(&await_tasks/0)

    email = "dana-#{System.unique_integer([:positive])}@example.com"
    %{scope: scope} = sign_up_fixture(%{email: email})

    {:ok, {user, _tokens}} =
      Accounts.update_user_password(scope.user, %{
        password: @password,
        password_confirmation: @password
      })

    flush_emails()
    %{email: email, user: user, scope: %{scope | user: user}}
  end

  # Those of the sign-ups.
  defp flush_emails do
    receive do
      {:email, _email} -> flush_emails()
    after
      0 -> :ok
    end
  end

  defp await_tasks do
    for pid <- Task.Supervisor.children(Apiary.Runs.TaskSupervisor) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
    end
  end

  defp send_json(path, body, opts \\ []) do
    body = if is_binary(body), do: body, else: Jason.encode!(body)

    build_conn()
    |> Map.put(:remote_ip, Keyword.get(opts, :remote_ip, {127, 0, 0, 1}))
    |> put_req_header("content-type", Keyword.get(opts, :content_type, "application/json"))
    |> post(path, body)
  end

  defp ask(email, opts \\ []),
    do: send_json("/v1/login/code", %{version: 1, email: email}, opts)

  defp log_in(email, proof, opts \\ []) do
    body = Map.merge(%{version: 1, email: email, computer: "dana-macbook"}, proof)
    send_json("/v1/login", body, opts)
  end

  defp by_password(email, password \\ @password), do: log_in(email, %{password: password})

  defp by_code(email, attempt, code), do: log_in(email, %{attempt: attempt, code: code})

  # The attempt and the code of a request for one: the code as the email has it.
  defp emailed(email) do
    %{"version" => 1, "attempt" => attempt} = json_response(ask(email), 200)
    assert_receive {:email, %Swoosh.Email{to: [{_name, ^email}]} = message}
    [code] = Regex.run(~r/^[0-9A-Z]{4}-[0-9A-Z]{4}$/m, message.text_body)
    {attempt, code}
  end

  defp enrolment_code(conn) do
    assert %{"version" => 1, "enrolment_code" => issued} = json_response(conn, 201)
    [code, fingerprint] = String.split(issued, ".")
    assert fingerprint == SigningKey.fingerprint()
    code
  end

  defp enrol(code) do
    {request, pair} = member_enrolment(code)
    with {:ok, key} <- AccessKeys.enrol_member(request), do: {:ok, key, pair.secret}
  end

  defp assert_unauthorized(conn) do
    assert conn.status == 401
    assert conn.resp_body == @unauthorized
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "retry-after") == []
    conn
  end

  defp change_password(user, password \\ "another pass phrase") do
    {:ok, _changed} =
      Accounts.update_user_password(Repo.get!(User, user.id), %{
        password: password,
        password_confirmation: password
      })
  end

  # Runs `fun` once, right after the first query on `table` of this process: between two
  # steps of a request.
  defp after_first_query(table, fun) do
    id = {__MODULE__, make_ref()}
    test = self()

    handler = fn _event, _measurements, metadata, _config ->
      if self() == test and metadata.source == table do
        :telemetry.detach(id)
        fun.()
      end
    end

    :ok = :telemetry.attach(id, [:apiary, :repo, :query], handler, nil)
    on_exit(fn -> :telemetry.detach(id) end)
  end

  # From now on, each query on an account or its tokens is a message to the test.
  defp report_lookups do
    test = self()
    id = {__MODULE__, make_ref()}

    handler = fn _event, _measurements, metadata, _config ->
      if metadata.source in ["users", "users_tokens"], do: send(test, {:looked_up, self()})
    end

    :ok = :telemetry.attach(id, [:apiary, :repo, :query], handler, nil)
    on_exit(fn -> :telemetry.detach(id) end)
  end

  describe "with the password" do
    test "gives a code that enrols a key named after the computer", ctx do
      conn = by_password(ctx.email)
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert json_response(conn, 201)["member"] == Accounts.User.short_name(ctx.email)

      assert {:ok, %AccessKey{arrived_by: :login, label: "dana-macbook"} = key, seed} =
               conn |> enrolment_code() |> enrol()

      assert key.created_by_id == ctx.user.id

      conn = signed_get(build_conn(), key.key_id, seed, "/v1/member")

      assert json_response(conn, 200) == %{
               "version" => 1,
               "member" => Accounts.User.short_name(ctx.email),
               "computer" => "dana-macbook"
             }

      assert signed_answer?(conn)
      assert Repo.get!(AccessKey, key.id).last_used_at
    end

    test "after two wrong ones, and again when the answer was lost", ctx do
      assert_unauthorized(by_password(ctx.email, "wrong-1"))
      assert_unauthorized(by_password(ctx.email, "wrong-2"))
      lost = enrolment_code(by_password(ctx.email))
      again = enrolment_code(by_password(ctx.email))
      refute lost == again
      assert {:ok, %AccessKey{label: "dana-macbook"}, _seed} = enrol(again)
    end

    test "a second key of the same name has a number, which GET /v1/member returns", ctx do
      {:ok, _key, _seed} = ctx.email |> by_password() |> enrolment_code() |> enrol()
      {:ok, key, seed} = ctx.email |> by_password() |> enrolment_code() |> enrol()

      conn = signed_get(build_conn(), key.key_id, seed, "/v1/member")
      assert json_response(conn, 200)["computer"] == "dana-macbook-2"
    end

    test "every refusal is one answer, after one password check", ctx do
      %{scope: %{user: without_password}} = sign_up_fixture()
      %{scope: %{user: deleted}} = sign_up_fixture()
      set_password(deleted)

      Repo.update_all(from(u in User, where: u.id == ^deleted.id),
        set: [deleted_at: DateTime.utc_now()]
      )

      for {email, password} <- [
            {ctx.email, "wrong"},
            {ctx.email, "with a\0 character"},
            {unique_user_email(), @password},
            {"dana", @password},
            {"dana\0@example.com", @password},
            {without_password.email, @password},
            {deleted.email, valid_user_password()}
          ] do
        {conn, checks} = counting_checks(fn -> by_password(email, password) end)
        assert_unauthorized(conn)
        assert checks == 1, inspect(email)
      end

      assert Repo.all(from c in EnrolmentCode, where: c.created_by_id == ^ctx.user.id) == []
    end

    # The password checks of this process while `fun` runs, a check of nothing included:
    # both do the same work.
    defp counting_checks(fun) do
      test = self()

      {tracer, monitor} =
        spawn_monitor(fn ->
          count = fn count, n ->
            receive do
              {:trace, ^test, :call, _call} -> count.(count, n + 1)
              {^test, :done} -> exit({:checks, n})
            end
          end

          count.(count, 0)
        end)

      checks = [{Bcrypt, :verify_pass, 2}, {Bcrypt, :no_user_verify, 1}]
      {:module, Bcrypt} = Code.ensure_loaded(Bcrypt)
      for check <- checks, do: assert(:erlang.trace_pattern(check, true, [:local]) == 1)
      :erlang.trace(test, true, [:call, {:tracer, tracer}])
      result = fun.()
      :erlang.trace(test, false, [:call])
      for check <- checks, do: :erlang.trace_pattern(check, false, [:local])
      delivered = :erlang.trace_delivered(test)
      assert_receive {:trace_delivered, ^test, ^delivered}
      send(tracer, {test, :done})
      assert_receive {:DOWN, ^monitor, :process, ^tracer, {:checks, n}}
      {result, n}
    end

    test "a password changed while it is checked refuses the log-in", ctx do
      after_first_query("users", fn -> change_password(ctx.user) end)
      assert_unauthorized(by_password(ctx.email))
      assert Repo.all(from c in EnrolmentCode, where: c.created_by_id == ^ctx.user.id) == []
    end

    test "a password changed after the log-in ends its code", ctx do
      code = enrolment_code(by_password(ctx.email))
      change_password(ctx.user)
      assert {:error, _refused} = enrol(code)
    end

    test "leaves no entry in the trail until the key is made", ctx do
      entries = fn -> Repo.aggregate(Entry, :count) end
      before = entries.()
      assert_unauthorized(by_password(ctx.email, "wrong"))
      code = enrolment_code(by_password(ctx.email))
      assert entries.() == before
      {:ok, _key, _seed} = enrol(code)
      assert entries.() == before + 1
    end
  end

  describe "asking for a code" do
    test "emails it, once the terminal has its answer", ctx do
      conn = ask(ctx.email)
      assert %{"version" => 1, "attempt" => attempt} = answer = json_response(conn, 200)
      assert map_size(answer) == 2
      assert attempt =~ ~r/\A[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]\z/
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert_receive {:email, email}
      assert email.subject == "Your Qory Apiary log-in code"

      assert [
               "Hi " <> _,
               "Type this code in your terminal:",
               code,
               "The code works once, for 10 minutes. If you did not ask for it, ignore this email and give the code to nobody."
             ] =
               email.text_body
               |> String.replace(~r/=+/, "")
               |> String.trim()
               |> String.split("\n\n")

      # Neither the code nor the attempt is stored.
      [row] = Repo.all_by(UserToken, user_id: ctx.user.id, context: "login-code")
      bare = String.replace(code, "-", "")
      {:ok, bytes} = Base.url_decode64(attempt, padding: false)
      refute row.token in [bytes, :crypto.hash(:sha256, bare), :crypto.hash(:sha256, bytes)]
      assert row.token == :crypto.hash(:sha256, bytes <> bare)
    end

    test "is answered alike for an address with no account, which gets no email", ctx do
      known = ask(ctx.email)
      assert_receive {:email, _email}

      for email <- [unique_user_email(), "dana", "dana\0@example.com"] do
        conn = ask(email)
        assert conn.status == 200
        assert Map.keys(json_response(conn, 200)) == Map.keys(json_response(known, 200))
        assert byte_size(conn.resp_body) == byte_size(known.resp_body)
        names = fn conn -> conn.resp_headers |> Enum.map(&elem(&1, 0)) |> Enum.sort() end
        assert names.(conn) == names.(known)
      end

      refute_receive {:email, _email}, 200
    end

    test "is answered before anything is looked up", ctx do
      test = self()
      report_lookups()

      # Held back, the task that looks the address up has not run, and the answer is there.
      supervisor = Process.whereis(Apiary.Runs.TaskSupervisor)
      :ok = :sys.suspend(supervisor)
      on_exit(fn -> :sys.resume(supervisor) end)

      asked =
        Task.async(fn ->
          Process.put(:"$callers", [test])
          conn = ask(ctx.email)
          conn.status
        end)

      asker = asked.pid
      assert eventually(fn -> {:plug_conn, :sent} in messages(asker) end)
      refute_received {:looked_up, _pid}
      :ok = :sys.resume(supervisor)
      assert Task.await(asked) == 200

      assert_receive {:looked_up, looker} when looker != asker
      assert_receive {:email, _email}
      refute_received {:looked_up, ^asker}
    end

    defp messages(pid), do: pid |> Process.info(:messages) |> elem(1)

    # Within two seconds.
    defp eventually(check, tries \\ 200) do
      check.() or (tries > 0 and Process.sleep(10) == :ok and eventually(check, tries - 1))
    end

    test "with no mail set is 409, whatever the address, and spends nothing", ctx do
      Apiary.Mail.put_test_source(:none)
      limits([])

      for email <- [ctx.email, unique_user_email()], _n <- 1..4 do
        assert json_response(ask(email), 409) == %{"error" => "no_mail"}
      end
    end
  end

  describe "with the emailed code" do
    test "gives a code that enrols a key, once", ctx do
      {attempt, code} = emailed(ctx.email)
      conn = by_code(ctx.email, attempt, code)
      assert json_response(conn, 201)["member"] == Accounts.User.short_name(ctx.email)
      assert {:ok, %AccessKey{arrived_by: :login}, _seed} = conn |> enrolment_code() |> enrol()

      assert_unauthorized(by_code(ctx.email, attempt, code))
    end

    test "is read in either case and without the hyphen", ctx do
      {attempt, code} = emailed(ctx.email)
      typed = code |> String.replace("-", "") |> String.downcase()
      typed = typed |> String.replace("1", "l") |> String.replace("0", "o")
      assert json_response(by_code(String.upcase(ctx.email), attempt, typed), 201)
    end

    test "is refused for another attempt, another address, or late", ctx do
      {attempt, code} = emailed(ctx.email)
      %{scope: %{user: other}} = sign_up_fixture()

      assert_unauthorized(by_code(ctx.email, @attempt, code))
      assert_unauthorized(by_code(other.email, attempt, code))
      assert_unauthorized(by_code("dana", attempt, code))
      assert_unauthorized(by_code("dana\0@example.com", attempt, code))

      Repo.update_all(from(t in UserToken, where: t.user_id == ^ctx.user.id),
        set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -10 * 60)]
      )

      assert_unauthorized(by_code(ctx.email, attempt, code))
    end

    test "is refused after 5 tries of its attempt, a text that is no code among them", ctx do
      {attempt, code} = emailed(ctx.email)

      for typed <- ["K7QM 2XV", "0", "ZZZZ-ZZZZ", "K7QM-2XVD-", "ü"],
          do: assert_unauthorized(by_code(ctx.email, attempt, typed))

      assert_unauthorized(by_code(ctx.email, attempt, code))

      # Of that attempt alone.
      {attempt, code} = emailed(ctx.email)
      for _n <- 1..4, do: assert_unauthorized(by_code(ctx.email, attempt, "ZZZZ-ZZZZ"))
      assert json_response(by_code(ctx.email, attempt, code), 201)
    end

    test "ends with a change of the password, before, during and after the log-in", ctx do
      {attempt, code} = emailed(ctx.email)
      change_password(ctx.user)
      assert_unauthorized(by_code(ctx.email, attempt, code))

      {attempt, code} = emailed(ctx.email)
      after_first_query("users_tokens", fn -> change_password(ctx.user) end)
      assert_unauthorized(by_code(ctx.email, attempt, code))

      {attempt, code} = emailed(ctx.email)
      enrolment = enrolment_code(by_code(ctx.email, attempt, code))
      change_password(ctx.user)
      assert {:error, _refused} = enrol(enrolment)
    end

    test "ends with the account's deletion, between any two steps", ctx do
      {attempt, code} = emailed(ctx.email)
      delete = fn -> set_deleted(ctx.user) end

      after_first_query("users_tokens", delete)
      assert_unauthorized(by_code(ctx.email, attempt, code))
      assert_unauthorized(by_code(ctx.email, attempt, code))
    end

    defp set_deleted(user) do
      Repo.update_all(from(u in User, where: u.id == ^user.id),
        set: [deleted_at: DateTime.utc_now()]
      )
    end

    # Whoever signed up with the address and set a password keeps no way in.
    test "confirms an address as the emailed link does", ctx do
      %{access_key: key} = login_key_fixture(ctx.scope, "someone-elses")
      session = Accounts.generate_user_session_token(ctx.user)
      Repo.update_all(from(u in User, where: u.id == ^ctx.user.id), set: [confirmed_at: nil])
      topic = "users_sessions:#{Base.url_encode64(session)}"
      ApiaryWeb.Endpoint.subscribe(topic)

      {attempt, code} = emailed(ctx.email)
      code = enrolment_code(by_code(ctx.email, attempt, code))

      assert %User{confirmed_at: %DateTime{}, hashed_password: nil} =
               Repo.get!(User, ctx.user.id)

      refute Accounts.get_user_by_session_token(session)
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}
      assert %AccessKey{revoked_at: %DateTime{}} = Repo.get!(AccessKey, key.id)
      assert {:ok, %AccessKey{revoked_at: nil}, _seed} = enrol(code)
    end
  end

  describe "the form of a request" do
    test "a member the contract does not define is ignored; a member given twice is 400", ctx do
      assert json_response(log_in(ctx.email, %{password: @password, later: %{a: 1}}), 201)

      twice =
        ~s({"version":1,"email":"#{ctx.email}","computer":"dana-macbook",) <>
          ~s("password":"wrong","password":"#{@password}"})

      assert invalid?(send_json("/v1/login", twice))

      assert invalid?(send_json("/v1/login/code", ~s({"version":1,"email":"a","email":"a"})))
    end

    test "is 400 for a member missing, of another type, empty or too long", ctx do
      login = %{version: 1, email: ctx.email, computer: "dana-macbook"}
      password = Map.put(login, :password, @password)
      code = Map.merge(login, %{attempt: @attempt, code: "K7QM-2XVD"})

      for body <-
            [
              login,
              Map.delete(code, :attempt),
              Map.delete(code, :code),
              Map.put(password, :attempt, @attempt),
              Map.put(password, :code, "K7QM-2XVD"),
              Map.merge(password, code),
              %{password | version: 2},
              %{password | version: "1"},
              Map.delete(password, :version),
              Map.delete(password, :email),
              Map.delete(password, :computer),
              %{password | password: ""},
              %{password | password: 1},
              %{password | password: nil},
              %{password | password: String.duplicate("p", 1025)},
              %{password | email: ""},
              %{password | email: ["a"]},
              %{password | email: String.duplicate("d", 161)},
              %{password | computer: "dana macbook"},
              %{password | computer: "dana-macbook\n"},
              %{password | computer: String.duplicate("d", 65)},
              %{password | computer: 1},
              %{code | code: ""},
              %{code | code: 12_345_678},
              %{code | code: String.duplicate("K", 65)},
              %{code | attempt: String.slice(@attempt, 0, 42)},
              # The same bytes, written another way.
              %{code | attempt: String.slice(@attempt, 0, 42) <> "9"},
              %{code | attempt: 1}
            ] do
        assert invalid?(send_json("/v1/login", body)), inspect(body)
      end

      for body <- [
            %{version: 1},
            %{version: 2, email: ctx.email},
            %{version: 1, email: ""},
            %{version: 1, email: 1},
            %{version: 1, email: String.duplicate("d", 161)},
            [],
            "",
            "dana",
            "\"dana\""
          ] do
        assert invalid?(send_json("/v1/login/code", body)), inspect(body)
      end
    end

    # The bounds count characters, whatever their bytes: past them the text is only wrong.
    test "is 401 for what a person typed wrong, up to the bounds", ctx do
      assert_unauthorized(by_password(ctx.email, String.duplicate("ü", 1024)))
      assert_unauthorized(by_password(String.duplicate("ü", 160)))
      assert_unauthorized(by_code(ctx.email, @attempt, String.duplicate("ü", 64)))
      assert json_response(ask(String.duplicate("ü", 160)), 200)
    end

    test "is 415 for another content type, 413 over 8 KiB", ctx do
      for path <- ["/v1/login", "/v1/login/code"] do
        body = %{version: 1, email: ctx.email, computer: "dana-macbook", password: @password}

        for type <- ["text/plain", "application/x-www-form-urlencoded", "application/jsonx"] do
          conn = send_json(path, body, content_type: type)
          assert json_response(conn, 415) == %{"error" => "unsupported_media_type"}
        end

        conn = send_json(path, body, content_type: "Application/JSON; charset=utf-8")
        assert conn.status in [200, 201]

        pad = fn size -> size - byte_size(Jason.encode!(Map.put(body, :pad, ""))) end
        fits = Map.put(body, :pad, String.duplicate("p", pad.(8192)))
        assert send_json(path, fits).status in [200, 201]
        over = Map.put(body, :pad, String.duplicate("p", pad.(8193)))
        assert json_response(send_json(path, over), 413) == %{"error" => "payload_too_large"}
      end
    end

    defp invalid?(conn), do: json_response(conn, 400) == %{"error" => "invalid_request"}
  end

  # The limits as the module has them, not the test configuration's.
  defp limits(config) do
    previous = Application.get_env(:apiary, AttemptLimits)
    Application.put_env(:apiary, AttemptLimits, config)
    on_exit(fn -> Application.put_env(:apiary, AttemptLimits, previous) end)
  end

  describe "the limits" do
    setup do
      limits([])
      # A network no other test comes from.
      n = System.unique_integer([:positive])
      %{remote_ip: {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}}
    end

    defp limited(conn) do
      assert json_response(conn, 429) == %{"error" => "rate_limited"}
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert [seconds] = get_resp_header(conn, "retry-after")
      String.to_integer(seconds)
    end

    test "of a log-in are the log-in page's, counted before anything is looked up", ctx do
      opts = [remote_ip: ctx.remote_ip]
      client = ctx.remote_ip |> :inet.ntoa() |> List.to_string()

      # Two of the browser's, and three from the terminal.
      for _n <- 1..2, do: assert(AttemptLimits.password_log_in(ctx.email, client) == :ok)
      for _n <- 1..3, do: log_in(ctx.email, %{password: "wrong"}, opts)
      assert AttemptLimits.password_log_in(ctx.email, client) == :limited

      report_lookups()
      assert limited(log_in(ctx.email, %{password: @password}, opts)) in 1..60
      refute_received {:looked_up, _pid}

      # The same for an address with no account.
      unknown = unique_user_email()
      for _n <- 1..5, do: log_in(unknown, %{password: "wrong"}, opts)
      assert limited(log_in(unknown, %{password: "wrong"}, opts)) in 1..60
    end

    test "of a request for a code are the log-in link's, alike for every address", ctx do
      opts = [remote_ip: ctx.remote_ip]
      client = ctx.remote_ip |> :inet.ntoa() |> List.to_string()

      assert AttemptLimits.link_request(ctx.email, client) == :ok
      for _n <- 1..2, do: assert(ask(ctx.email, opts).status == 200)
      assert AttemptLimits.link_request(ctx.email, client) == :limited
      assert limited(ask(ctx.email, opts)) in 1..300

      unknown = unique_user_email()
      for _n <- 1..3, do: assert(ask(unknown, opts).status == 200)
      assert limited(ask(unknown, opts)) in 1..300
    end

    test "of the address's passwords, used up, let the emailed code in", ctx do
      opts = [remote_ip: ctx.remote_ip]
      {attempt, code} = emailed(ctx.email)

      for _n <- 1..5, do: log_in(ctx.email, %{password: "wrong"}, opts)
      assert limited(log_in(ctx.email, %{password: @password}, opts)) in 1..60

      proof = %{attempt: attempt, code: code}
      assert json_response(log_in(ctx.email, proof, opts), 201)
    end

    test "of the client hold for a code, whatever the address", ctx do
      opts = [remote_ip: ctx.remote_ip]
      proof = %{attempt: @attempt, code: "K7QM-2XVD"}

      for _n <- 1..20,
          do: assert_unauthorized(log_in(unique_user_email(), proof, opts))

      assert limited(log_in(ctx.email, proof, opts)) in 1..3
      assert limited(ask(ctx.email, opts)) in 1..3
    end

    test "of the client hold for requests for a code to many addresses", ctx do
      opts = [remote_ip: ctx.remote_ip]
      for _n <- 1..20, do: assert(ask(unique_user_email(), opts).status == 200)
      await_tasks()

      report_lookups()
      assert limited(ask(ctx.email, opts)) in 1..3
      assert limited(ask(unique_user_email(), opts)) in 1..3
      await_tasks()
      refute_received {:looked_up, _pid}
    end

    test "are not spent by a request of the wrong form", ctx do
      opts = [remote_ip: ctx.remote_ip]
      for _n <- 1..6, do: send_json("/v1/login", %{version: 1, email: ctx.email}, opts)
      assert json_response(log_in(ctx.email, %{password: @password}, opts), 201)
    end
  end

  describe "the log" do
    setup do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)
    end

    test "has no password, no code and no attempt, also when the log-in fails", ctx do
      secrets = fn -> Process.get(:secrets, []) end
      keep = fn new -> Process.put(:secrets, new ++ secrets.()) end

      log =
        capture_log([level: :debug], fn ->
          keep.([@password, "wrong-password", "ZZZZ-ZZZZ"])
          by_password(ctx.email, "wrong-password")
          keep.([enrolment_code(by_password(ctx.email))])

          {attempt, code} = emailed(ctx.email)
          keep.([attempt, code, String.replace(code, "-", "")])
          by_code(ctx.email, attempt, "ZZZZ-ZZZZ")
          keep.([enrolment_code(by_code(ctx.email, attempt, code))])

          # The code's row, then the account's address, cannot be read.
          {attempt, code} = emailed(ctx.email)
          keep.([attempt, code, String.replace(code, "-", "")])
          Repo.query!("ALTER TABLE users_tokens RENAME TO users_tokens_away")
          conn = by_code(ctx.email, attempt, code)
          assert json_response(conn, 503) == %{"error" => "unavailable"}
          asked = json_response(ask(ctx.email), 200)
          keep.([asked["attempt"]])
          await_tasks()

          Repo.query!("ALTER TABLE users RENAME TO users_away")
          conn = by_password(ctx.email)
          assert json_response(conn, 503) == %{"error" => "unavailable"}
        end)

      # It is the log of these requests, their queries included.
      assert log =~ "SELECT"
      assert log =~ "/v1/login"
      assert log =~ "a log-in from the terminal failed: Postgrex.Error"

      assert length(secrets.()) > 8

      for secret <- secrets.() do
        refute log =~ secret
        # Nor as the bytes a query's parameters show.
        refute log =~ inspect(secret, binaries: :as_binaries)
      end
    end

    test "has none of them when the task that sends the code fails", ctx do
      log =
        capture_log([level: :debug], fn ->
          Repo.query!("ALTER TABLE users_tokens RENAME TO users_tokens_away")
          %{"attempt" => attempt} = json_response(ask(ctx.email), 200)
          Process.put(:attempt, attempt)
          await_tasks()
        end)

      assert log =~ "a log-in from the terminal failed: Postgrex.Error"
      refute log =~ "Task"
      refute log =~ Process.get(:attempt)
    end
  end

  describe "GET /v1/member" do
    test "is refused, unsigned, for every key but that of a log-in", ctx do
      %{access_key: revoked, secret: revoked_seed} = login_key_fixture(ctx.scope)
      {:ok, _key} = AccessKeys.revoke_member_key(ctx.scope, revoked)

      features = Application.get_env(:apiary, :features)
      Application.put_env(:apiary, :features, features -- [:member_sessions])
      %{access_key: page, secret: page_seed} = member_key_fixture(ctx.scope)
      Application.put_env(:apiary, :features, features)

      for {key, seed} <- [{revoked, revoked_seed}, {page, page_seed}] do
        conn = signed_get(build_conn(), key.key_id, seed, "/v1/member")
        assert conn.status == 401
        assert conn.resp_body == @unauthorized
        assert unsigned_answer?(conn)
      end
    end

    test "without a signature tells that the log-in exists here, by its 401" do
      conn = get(build_conn(), "/v1/member")
      assert conn.status == 401
      assert conn.resp_body == @unauthorized
      assert unsigned_answer?(conn)
    end

    test "its pipeline takes the key of a log-in alone, whatever the feature says", ctx do
      features = Application.get_env(:apiary, :features)
      Application.put_env(:apiary, :features, features -- [:member_sessions])
      %{access_key: key, secret: seed} = member_key_fixture(ctx.scope)

      verified = fn opts ->
        timestamp = Integer.to_string(SignedRequest.now())
        target = "/v1/member"
        signature = sign_request(seed, key.key_id, instance_id(), "GET", target, timestamp)

        build_conn(:get, target)
        |> put_req_header("x-qory-access-key-id", key.key_id)
        |> put_req_header("x-qory-instance-id", instance_id())
        |> put_req_header("x-qory-timestamp", timestamp)
        |> put_req_header("x-qory-signature-ed25519", signature)
        |> put_req_header("x-qory-contract-version", "1")
        |> SignedRequest.call(SignedRequest.init([kinds: [:member]] ++ opts))
      end

      refute verified.([]).halted
      assert verified.(login: true).status == 401
      assert_raise ArgumentError, fn -> SignedRequest.init(login: true) end
    end
  end

  describe "with the feature off" do
    test "each call is answered as an unknown path, signed or not", ctx do
      %{access_key: key, secret: seed} = login_key_fixture(ctx.scope)
      features = Application.get_env(:apiary, :features)
      Application.put_env(:apiary, :features, features -- [:member_sessions])

      not_found = fn fun ->
        %{status: 404} = conn = fun.()
        # Each answer has a request id and a nonce of its policy.
        varying = ["x-request-id", "content-security-policy"]
        {Enum.reject(conn.resp_headers, &(elem(&1, 0) in varying)), conn.resp_body}
      end

      unknown = not_found.(fn -> send_json("/v1/no-such-path", %{version: 1}) end)

      assert not_found.(fn -> by_password(ctx.email) end) == unknown
      assert not_found.(fn -> ask(ctx.email) end) == unknown

      unknown_get = not_found.(fn -> get(build_conn(), "/v1/no-such-path") end)

      assert not_found.(fn ->
               signed_get(build_conn(), key.key_id, seed, "/v1/member")
             end) == unknown_get

      # Without a signature, as `qory` asks whether the log-in exists here.
      assert not_found.(fn -> get(build_conn(), "/v1/member") end) == unknown_get

      # Nor is a long body read here: the 413 of a path that exists is not given away.
      long = %{pad: String.duplicate("p", 9000)}
      assert not_found.(fn -> send_json("/v1/login", long) end) == unknown
    end
  end
end
