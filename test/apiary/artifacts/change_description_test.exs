defmodule Apiary.Artifacts.ChangeDescriptionTest do
  # The change description of a work item taken in from a change request: what its file
  # has, and who may write one.
  # Not async: the store's root is the application's setting.
  use Apiary.DataCase, async: false

  import Apiary.DeliveryFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures

  alias Apiary.Artifacts
  alias Apiary.Artifacts.{ChangeDescription, Version}
  alias Apiary.Audit.Entry
  alias Apiary.ChangeRequests.ChangeRequest
  alias Apiary.Organisations.Workspace
  alias Apiary.WorkItems.WorkItem

  @moduletag :tmp_dir
  @moduletag needs: [:workflow_model, :factory]

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    %{scope: scope} = sign_up_fixture()
    %{scope: scope, connection: ticket_connection_fixture(scope)}
  end

  defp taken_in!(ctx, attrs) do
    row =
      seen_change_request_fixture(
        ctx.scope.organisation.id,
        [adapter_id: ctx.connection.adapter_id] ++ attrs
      )

    source_work_item_fixture(ctx.scope, row)
  end

  # The text of the one file of `version`.
  defp text(%Version{files: [file]}) do
    {:ok, path} = Artifacts.open_file(file)
    File.read!(path)
  end

  defp stored!(work_item) do
    {:ok, version, true} = ChangeDescription.store(work_item)
    version
  end

  defp file, do: %{filename: "change-description.md", content_type: "text/markdown", binary: "#"}

  test "is version 1, one file with the title and the text, by Qory Apiary", ctx do
    work_item = taken_in!(ctx, title: "Keep the price", body: "It keeps it.\r\n\r\n# Not a title")
    audited = Repo.aggregate(Entry, :count)
    version = stored!(work_item)

    assert %{number: 1, stage_id: nil, note: nil} = version
    assert %{type: "change-description", name: "main"} = version.artifact
    assert [%{filename: "change-description.md"} = file] = version.files
    assert file.content_type == "text/markdown; charset=utf-8"
    assert text(version) == "# Keep the price\n\nIt keeps it.\r\n\r\n# Not a title"

    stored = Repo.get!(Version, version.id)
    assert {stored.writer, stored.run_id, stored.user_id} == {:apiary, nil, nil}
    assert ApiaryWeb.ArtifactComponents.writer(version) == "Qory Apiary"

    # The take in, its caller's act, has the entry.
    assert Repo.aggregate(Entry, :count) == audited
  end

  test "is the title alone for a change request with no text", ctx do
    assert ctx |> taken_in!(title: "Keep the price") |> stored!() |> text() ==
             "# Keep the price\n"
  end

  test "has its title on one line", ctx do
    title = " Keep\r\n# the\u{2028}price\u0085now\t"
    version = ctx |> taken_in!(title: title) |> stored!()
    assert text(version) == "# Keep # the price now\n"
  end

  test "is cut at the type's size limit, between two characters", ctx do
    # 4 bytes each, so the limit, 5 bytes after the first, is inside one.
    body = String.duplicate("🐝", 65_536)
    text = ctx |> taken_in!(title: "a", body: body) |> stored!() |> text()

    assert byte_size(text) in (262_144 - 3)..262_143
    assert String.valid?(text)
    assert String.starts_with?("# a\n\n" <> body, text)
  end

  test "a transaction that its caller rolls back after the store keeps no version", ctx do
    work_item = taken_in!(ctx, title: "Keep the price", body: "It keeps it.")
    Phoenix.PubSub.subscribe(Apiary.PubSub, Artifacts.topic(work_item))

    assert {:error, :refused} =
             Repo.transaction(fn ->
               {:ok, _version, true} = ChangeDescription.store(work_item)
               Repo.rollback(:refused)
             end)

    assert Artifacts.newest(work_item, "change-description") == nil
    refute_received {:artifact_pushed, _work_item, _version}
  end

  test "is stored again only where the file differs from the newest version's, telling no page",
       ctx do
    work_item = taken_in!(ctx, title: "Keep the price", body: "It keeps it.")
    Phoenix.PubSub.subscribe(Apiary.PubSub, Artifacts.topic(work_item))
    %{public_id: first} = stored!(work_item)
    assert {:ok, %{public_id: ^first, number: 1}, false} = ChangeDescription.store(work_item)

    # Its caller tells the pages, once its transaction commits.
    refute_received {:artifact_pushed, _work_item, _version}

    retitle = fn title ->
      Repo.update_all(
        from(c in ChangeRequest, where: c.id == ^work_item.source_change_request_id),
        set: [title: title]
      )
    end

    retitle.("Keep the total")
    assert %{number: 2} = stored!(work_item)
    # As version 1, and not as the newest.
    retitle.("Keep the price")
    assert %{number: 3} = stored!(work_item)
  end

  test "is stored whatever types the workspace shows", ctx do
    Repo.update_all(Workspace, set: [shown_standard_types: []])
    assert %{number: 1} = ctx |> taken_in!([]) |> stored!()
  end

  test "no run and no member writes or withdraws one, and Qory Apiary writes no other", ctx do
    work_item = work_item_fixture(ctx.scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)
    push = &Artifacts.push(&1, work_item, &2, [file()])

    assert push.({:run, run}, "change-description") == {:error, {:invalid, :type}}
    assert push.({:member_action, ctx.scope}, "change-description") == {:error, :forbidden}
    assert push.(:apiary, "walkthrough") == {:error, :forbidden}

    assert Artifacts.withdraw({:run, run}, work_item, "change-description") ==
             {:error, {:invalid, :type}}

    assert Artifacts.withdraw(:apiary, work_item, "change-description") ==
             {:error, :not_found}

    assert Artifacts.list(Apiary.Stages.at_row(Repo.get!(WorkItem, work_item.id))) == []
  end

  test "the database holds Qory Apiary's version to no run and no account", ctx do
    version = ctx |> taken_in!([]) |> stored!()

    error =
      catch_error(
        Repo.update_all(from(v in Version, where: v.id == ^version.id),
          set: [user_id: ctx.scope.user.id]
        )
      )

    assert %Postgrex.Error{postgres: %{constraint: "artifact_versions_writer_check"}} = error
  end
end
