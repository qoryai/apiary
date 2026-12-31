defmodule ApiaryWeb.RunDiagnosticsControllerTest do
  # Copy diagnostics on the run page reads `GET /:org/:workspace/runs/:run_id/diagnostics`
  # (`ApiaryWeb.RunDiagnosticsController`): the run's diagnostics document, valid under the
  # vendored contract, built for the reader: never the machine logs for a reader who is no
  # instance admin; not found for a reader without the run's Terminal, and for a run of
  # another workspace.
  use ApiaryWeb.ConnCase, async: true

  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{DiagnosticsSchema, Repo}
  alias Apiary.Runs.{LogChunk, Run}

  # The document's schema refers to Forager's (`Apiary.DiagnosticsSchema`).
  @moduletag :contract

  setup :register_and_log_in_user

  setup %{scope: scope} do
    run = run_fixture(scope, %{public_id: Run.new_public_id()})

    events_fixture(run, [
      {1, "run.started", %{"note" => "qak_AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA"}}
    ])

    Repo.insert!(%LogChunk{
      organisation_id: run.organisation_id,
      workspace_id: run.workspace_id,
      run_id: run.id,
      sequence: 2,
      stream: "terminal",
      bytes: "hello\n"
    })

    %{
      run: run,
      path: ~p"/#{scope.organisation}/#{scope.workspace}/runs/#{run.number}/diagnostics"
    }
  end

  defp document(conn) do
    assert [<<"application/json", _::binary>>] = get_resp_header(conn, "content-type")
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    document = Jason.decode!(conn.resp_body)
    assert DiagnosticsSchema.validate(DiagnosticsSchema.root(), document) == :ok
    document
  end

  test "answers the run's document, as stored, with its log and no machine log", %{
    conn: conn,
    run: run,
    path: path
  } do
    conn = get(conn, path)
    assert conn.status == 200
    document = document(conn)

    assert document["run"]["id"] == run.public_id
    assert document["log"] == %{"text" => "hello\n", "truncated" => false}
    assert [%{"data" => %{"note" => "qak_" <> _}}] = document["events"]
    refute Map.has_key?(document, "machine_logs")
  end

  test "answers the request the run page's Copy diagnostics sends", %{conn: conn, path: path} do
    # fetch sends `accept: */*` unless told otherwise, and the hook sends no accept header:
    # the browser pipeline refuses `application/json`.
    hook = File.read!(Path.expand("../../../ui/priv/js/hooks/copy_to_clipboard.js", __DIR__))
    refute hook =~ ~r/headers:\s*\{[^}]*accept/i

    conn = conn |> put_req_header("accept", "*/*") |> get(path)
    assert conn.status == 200
    assert document(conn)["version"] == 1
  end

  test "is not found for a reader from whom the run's Terminal is hidden", %{
    conn: conn,
    path: path
  } do
    :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.HidesNamed)
    :ok = Apiary.EditionStubs.HidesNamed.put([:"observability.terminal"])

    conn = get(conn, path)
    assert conn.status == 404
    assert conn.resp_body == "not found"
  end

  test "a run of another workspace, or no run, is not found", %{conn: conn, scope: scope} do
    # Their second run: this workspace has one run, so it has no run with that number.
    other = scope_fixture()
    run_fixture(other, %{public_id: Run.new_public_id()})
    theirs = run_fixture(other, %{public_id: Run.new_public_id()})
    assert theirs.number == 2
    base = ~p"/#{scope.organisation}/#{scope.workspace}/runs"

    for id <- [
          Integer.to_string(theirs.number),
          theirs.public_id,
          Run.new_public_id(),
          "not-a-run",
          theirs.id
        ] do
      conn = get(conn, "#{base}/#{id}/diagnostics")
      assert conn.status == 404, id
      assert conn.resp_body == "not found"
    end
  end

  test "one number in two workspaces: each address has the run of its workspace", %{
    conn: conn,
    run: run,
    path: path
  } do
    other = scope_fixture()
    theirs = run_fixture(other, %{public_id: Run.new_public_id()})
    assert theirs.number == run.number

    assert document(get(conn, path))["run"]["id"] == run.public_id

    theirs_conn = log_in_user(build_conn(), other.user)
    their_path = ~p"/#{other.organisation}/#{other.workspace}/runs/#{theirs.number}/diagnostics"
    assert document(get(theirs_conn, their_path))["run"]["id"] == theirs.public_id
  end

  test "the run's rn_ address sends on to its number, percent-encoded too", %{
    conn: conn,
    scope: scope,
    run: run
  } do
    base = ~p"/#{scope.organisation}/#{scope.workspace}/runs"

    for id <- [run.public_id, String.replace(run.public_id, "_", "%5F")] do
      assert redirected_to(get(conn, "#{base}/#{id}/diagnostics")) ==
               "#{base}/#{run.number}/diagnostics",
             id
    end
  end

  test "signed out, it redirects to the log-in page", %{path: path} do
    conn = get(build_conn(), path)
    assert redirected_to(conn) =~ "/users/log-in"
  end
end
