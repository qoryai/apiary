defmodule ApiaryWeb.StagesLive.EditorTest do
  # The workflow a new entry gets where the page offers none
  # (`ApiaryWeb.StagesLive.Editor`): the first of the type's template in the Qory harness.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Lingo.Domain.Example
  alias Apiary.Processes
  alias ApiaryWeb.StagesLive.{Draft, Editor}

  # The first stage's last workflow after Add workflow, on a page with `assigns`.
  defp added(assigns) do
    draft = "software" |> Processes.default_document() |> Draft.as_v2(Ecto.UUID.generate())

    socket = %Phoenix.LiveView.Socket{
      assigns:
        Map.merge(
          %{
            __changed__: %{},
            draft: draft,
            selected: hd(Draft.stages(draft))["id"],
            declared: [],
            notice: nil,
            save_errors: [],
            stage_errors: %{},
            rounds_errors: %{},
            workflow_errors: %{}
          },
          assigns
        )
    }

    socket = Editor.edit_event("add_entry", %{}, socket, & &1)
    List.last(hd(Draft.stages(socket.assigns.draft))["sequence"])["workflow"]
  end

  test "is of the template of the page's type, or of the workspace's type" do
    # A module the Qory harness does not have, so it lists no workflow.
    :ok = Example.put_template("no-such-module")
    %{scope: scope} = sign_up_fixture()

    assert added(%{type: "qory.software"}) == "explore-a-ticket"
    assert added(%{type: "qory.example"}) == nil

    assert added(%{current_scope: scope}) == "explore-a-ticket"
    example = %{scope | workspace: %{scope.workspace | domain: "example"}}
    assert added(%{current_scope: example}) == nil
  end
end
