defmodule ApiaryWeb.StepOutputControllerTest do
  use ApiaryWeb.ConnCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.Runs.Projector

  # A run whose step 1 wrote `chunks`, one log event each, and whose step 2 wrote nothing.
  defp run_with_steps(scope, chunks) do
    run = run_fixture(scope)

    logs =
      for {bytes, n} <- Enum.with_index(chunks, 3), do: {n, "run.log", step_log_data(1, bytes)}

    last = length(chunks) + 3

    events_fixture(
      run,
      [
        {1, "run.started", started_data()},
        {2, "run.step_started", %{"step" => 1, "name" => "setup", "kind" => "setup"}}
      ] ++
        logs ++
        [
          {last, "run.step_exited",
           %{"step" => 1, "state" => "succeeded", "exit_code" => 0, "duration_ms" => 1}},
          {last + 1, "run.step_started", %{"step" => 2, "name" => "compose", "kind" => "compose"}}
        ]
    )

    {:ok, run} = Projector.project(run)
    run
  end

  defp output_path(scope, run, step),
    do: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run}/steps/#{step}/output"

  describe "GET /:org/:workspace/runs/:run_id/steps/:step/output" do
    setup :register_and_log_in_user

    test "is the step's output as plain text, terminal codes removed as on the run page", %{
      conn: conn,
      scope: scope
    } do
      run =
        run_with_steps(scope, [
          "\e[32mready\e[0m  \n",
          "50%\r100%\n\npar",
          "t two\n\n\n"
        ])

      conn = get(conn, output_path(scope, run, 1))

      assert conn.status == 200
      assert conn.state == :chunked
      assert conn.resp_body == "ready\n100%\n\npart two\n"
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "content-disposition") == []
    end

    test "a long output is sent whole, over many pages of chunks", %{conn: conn, scope: scope} do
      # 3,000 lines of about 100 bytes, each with a colour, in 1,200 chunks: past the
      # page's 64 KiB, and more than two pages of 500 chunks.
      lines = for n <- 1..3_000, do: "\e[1;31m#{n}\e[0m " <> String.duplicate("x", 90) <> "\n"
      chunks = lines |> IO.iodata_to_binary() |> chunk_every(250)
      run = run_with_steps(scope, chunks)

      body = conn |> get(output_path(scope, run, 1)) |> response(200)

      assert body ==
               Enum.map_join(1..3_000, &("#{&1} " <> String.duplicate("x", 90) <> "\n"))
    end

    test "the run's rn_ address sends on to its number", %{conn: conn, scope: scope} do
      run = run_with_steps(scope, ["ready\n"])

      conn =
        get(
          conn,
          ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.public_id}/steps/1/output"
        )

      assert redirected_to(conn) == output_path(scope, run, 1)
    end

    test "a step with no output is empty", %{conn: conn, scope: scope} do
      run = run_with_steps(scope, ["ready\n"])
      assert conn |> get(output_path(scope, run, 2)) |> response(200) == ""
    end

    test "a step the run does not have is not found", %{conn: conn, scope: scope} do
      run = run_with_steps(scope, ["ready\n"])

      for step <- ["3", "0", "-1", "x", "1x", "99999999999"] do
        conn = get(conn, output_path(scope, run, step))
        assert conn.status == 404, step
        assert conn.resp_body == "not found"
      end
    end

    test "a run of another workspace is not found", %{conn: conn, scope: scope} do
      theirs = run_with_steps(scope_fixture(), ["secret\n"])

      conn = get(conn, output_path(scope, theirs, 1))

      assert conn.status == 404
      refute conn.resp_body =~ "secret"
    end

    test "a run of another organisation is not found by its address", %{conn: conn} do
      theirs = scope_fixture()
      run = run_with_steps(theirs, ["secret\n"])

      conn = get(conn, output_path(theirs, run, 1))

      assert conn.status == 404
      refute conn.resp_body =~ "secret"
    end

    test "a reader the run's log is hidden from is not found", %{conn: conn, scope: scope} do
      run = run_with_steps(scope, ["ready\n"])
      assert conn |> get(output_path(scope, run, 1)) |> response(200) == "ready\n"

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)

      for hidden <- [[:"observability.terminal"], [:observability]] do
        :ok = Apiary.EditionStubs.HidesNamed.put(hidden)
        conn = get(conn, output_path(scope, run, 1))

        assert conn.status == 404, inspect(hidden)
        refute conn.resp_body =~ "ready"
      end
    end
  end

  test "signed out, the output redirects to the log-in page", %{conn: conn} do
    scope = scope_fixture()
    run = run_with_steps(scope, ["ready\n"])

    conn = get(conn, output_path(scope, run, 1))

    assert redirected_to(conn) == ~p"/users/log-in"
  end

  defp chunk_every(bytes, size) when byte_size(bytes) <= size, do: [bytes]

  defp chunk_every(bytes, size) do
    <<chunk::binary-size(^size), rest::binary>> = bytes
    [chunk | chunk_every(rest, size)]
  end
end
