defmodule ApiaryWeb.WorkspaceTypePreviewTest do
  # The preview of the stages a new workspace starts with
  # (`ApiaryWeb.WorkspaceComponents.process_preview/1`), for an edition's form: its line
  # with and without the workspace's name. The kind cards show no preview: each leads to
  # its type's page (`ApiaryWeb.WorkspaceTypeLiveTest`).
  # Not async: each test sets the instance's features.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Apiary.AccountsFixtures

  alias Apiary.Organisations
  alias Apiary.Processes.TypeTemplates
  alias ApiaryWeb.WorkspaceComponents

  @moduletag with_features: Apiary.Features.all()

  @line "The workspace starts with these stages. After you create it, owners and admins can change them in Workspace settings › Workflows."

  setup do
    {:ok, %{user: user, organisation: organisation}} =
      Organisations.sign_up_user(
        %{email: unique_user_email(), organisation_name: "Acme"},
        nil,
        open: true,
        workspace: false
      )

    %{user: user, organisation: organisation}
  end

  test "with the workspace's name, the line starts with it" do
    html =
      render_component(&WorkspaceComponents.process_preview/1, %{
        id: "preview",
        document: TypeTemplates.newest("qory.software").document,
        workspace: "Web shop"
      })

    assert html =~
             "Web shop starts with these stages. After you create it, owners and admins can change them in Workspace settings › Workflows."

    html =
      render_component(&WorkspaceComponents.process_preview/1, %{
        id: "preview",
        document: TypeTemplates.newest("qory.software").document
      })

    assert html =~ @line
  end

  test "a qory.process/v2 document shows its lanes under the line, read only" do
    v1 = TypeTemplates.newest("qory.software").document

    document = %{
      "schema" => "qory.process/v2",
      "processes" => [
        %{
          "id" => "pr_7whv0xsbsg",
          "name" => "Deliver",
          "start" => %{"take_in" => true},
          "stages" => v1["stages"]
        },
        %{
          "id" => "pr_mk63qn1fdz",
          "name" => "Update from base",
          "start" => %{"event" => "change.out_of_date"},
          "stages" => [%{"id" => "st_2p9202s6j9", "name" => "Update from base", "sequence" => []}]
        }
      ]
    }

    html =
      render_component(&WorkspaceComponents.process_preview/1, %{
        id: "preview",
        document: document
      })

    [json] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#preview-canvas")
      |> LazyHTML.attribute("data-view")

    view = Jason.decode!(json)
    assert view["process_mode"] == "read"
    assert Enum.map(view["processes"], & &1["name"]) == ["Deliver", "Update from base"]
    refute Map.has_key?(view, "add_process")
    assert length(view["stages"]) == length(v1["stages"])
  end

  test "the kind cards show no preview: the type's page shows the stages", %{
    conn: conn,
    user: user,
    organisation: organisation
  } do
    conn = log_in_user(conn, user)

    for path <- [~p"/#{organisation}/workspaces/new", ~p"/#{organisation}"] do
      {:ok, view, html} = live(conn, path)
      assert has_element?(view, "#set-up-cards")
      refute has_element?(view, "[data-canvas]")
      refute html =~ "starts with these stages"
    end
  end
end
