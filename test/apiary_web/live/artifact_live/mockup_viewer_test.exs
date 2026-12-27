defmodule ApiaryWeb.ArtifactLive.MockupViewerTest do
  # What a page keeps of a mockup it takes comments on (`ApiaryWeb.ArtifactLive.MockupViewer`),
  # and the mockup's view with it (`ApiaryWeb.ArtifactComponents`): the switch Comment, the
  # pins, the address the frame opens again, and the field over the frame. The version page's
  # tests have the rest of the viewer.
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]

  alias Apiary.Artifacts.{Type, Version}
  alias ApiaryWeb.{ArtifactComponents, ArtifactMockupController}
  alias ApiaryWeb.ArtifactLive.MockupViewer

  @socket %Phoenix.LiveView.Socket{endpoint: ApiaryWeb.Endpoint}

  defp viewer do
    %{
      index: %{start: "home", screens: [%{id: "home", title: "Home", file: "home.html"}]},
      version: "av_1",
      work_item: "w",
      user: "u",
      session: "s",
      window: "window",
      areas: true,
      commenting: false,
      pins: %{},
      shown: nil,
      seen: MapSet.new(),
      current: "home",
      token: nil
    }
  end

  defp signed(viewer) do
    {:ok, data} = ArtifactMockupController.verify(ApiaryWeb.Endpoint, viewer.token)
    data
  end

  test "comment/2 turns commenting, and the clickable areas show again after" do
    on = MockupViewer.comment(@socket, viewer())
    assert %{commenting: true, areas: true} = on
    assert signed(on).c

    assert %{commenting: false, areas: true} = off = MockupViewer.comment(@socket, on)
    # The page takes comments still: its frame has the links from the start.
    assert signed(off).c

    plain = MockupViewer.toggle(@socket, viewer())
    assert %{areas: false} = plain
    on = MockupViewer.comment(@socket, plain)
    assert %{commenting: false, areas: false} = MockupViewer.comment(@socket, on)
  end

  test "a page that takes no comments has no commenting to turn" do
    viewer = %{viewer() | commenting: nil}
    assert MockupViewer.comment(@socket, viewer) == viewer
    refute signed(MockupViewer.toggle(@socket, viewer)).c
  end

  test "opened/3 keeps the address of the frame in the page's window" do
    frame = %{window: "window", address: "/mockup/token/home.html?at=1", mode: :comment, load: 7}
    shown = Map.delete(frame, :window)
    assert MockupViewer.opened(viewer(), "home", frame).shown == shown

    for {screen, window} <- [{"home", "another"}, {"nowhere", "window"}] do
      assert MockupViewer.opened(viewer(), screen, %{frame | window: window}).shown == nil
    end

    assert "home" in MockupViewer.opened(viewer(), "home", %{frame | window: "another"}).seen
  end

  test "toggle/2 while the person comments shows the areas and turns commenting off" do
    for viewer <- [viewer(), %{viewer() | areas: false}] do
      on = MockupViewer.comment(@socket, viewer)
      assert %{commenting: false, areas: true} = MockupViewer.toggle(@socket, on)
    end
  end

  test "pins/3 keeps a pin for each selector of the layer's form, by screen" do
    pins = %{
      "home" => [{3, "body>:nth-child(2)>:nth-child(1)"}, {1, nil}],
      "cart" => [{2, "body>:nth-child(4)"}, {4, "body p"}]
    }

    viewer = MockupViewer.pins(@socket, viewer(), pins)
    assert viewer.pins == %{"home" => [{1, "0"}, {3, "2.1"}], "cart" => [{2, "4"}]}
    assert signed(viewer).p == viewer.pins
    assert MockupViewer.pins(@socket, viewer, %{}).pins == %{}
  end

  test "pins/3 keeps the frame's address short enough for a web server" do
    selector = "body" <> String.duplicate(">:nth-child(12)", 10)
    pins = %{"home" => for(n <- 1..500, do: {n, selector})}
    viewer = MockupViewer.pins(@socket, viewer(), pins)
    assert length(viewer.pins["home"]) == 102
    assert byte_size(viewer.token) < 8_000
  end

  test "open/5 sends the page the screen's address, another one each time" do
    path = &"/mockup/token/#{&1}.html"
    at = {"body>:nth-child(2)>:nth-child(1)", 340}

    urls =
      for _time <- 1..2 do
        socket = MockupViewer.open(@socket, viewer(), path, "home", at)
        assert [["mockup:open", %{version: "av_1", url: url}]] = pushed(socket)
        assert url =~ ~r"\A/mockup/token/home\.html\?to=2\.1&y=328&n=\d+\z"
        url
      end

    assert urls == Enum.uniq(urls)

    socket = MockupViewer.open(@socket, %{viewer() | commenting: true}, path, "home", at)
    assert [["mockup:open", %{url: url}]] = pushed(socket)
    assert url =~ ~r"\?to=2\.1&y=328&n=\d+&mode=comment\z"

    for at <- [nil, {nil, 40}, {"p", 40}] do
      socket = MockupViewer.open(@socket, viewer(), path, "home", at)
      assert [["mockup:open", %{url: url}]] = pushed(socket)
      assert url =~ ~r"\A/mockup/token/home\.html\?n=\d+\z"
    end
  end

  defp pushed(socket), do: socket.private.live_temp.push_events

  describe "the view" do
    defp view(viewer, spots \\ []) do
      assigns = %{
        viewer: viewer,
        spots: spots,
        type: %Type{name: "mockup", base_view: :mockup},
        version: %Version{public_id: "av_1"}
      }

      ~H"""
      <ArtifactComponents.mockup_controls
        id="m"
        version_id="av_1"
        areas={@viewer.areas}
        commenting={@viewer[:commenting]}
      />
      <ArtifactComponents.view
        id="m"
        type={@type}
        version={@version}
        path={& &1}
        mockup={@viewer.index}
        screen_path={&"/#{&1}.html"}
        areas={@viewer.areas}
        commenting={@viewer[:commenting]}
        frame_shown={@viewer[:shown]}
      >
        <:spot :for={spot <- @spots} id={spot.id} x={spot.x} y={spot.y}>
          <textarea id="text"></textarea>
        </:spot>
      </ArtifactComponents.view>
      """
      |> rendered_to_string()
      |> LazyHTML.from_fragment()
    end

    defp count(view, selector), do: view |> LazyHTML.query(selector) |> Enum.count()

    test "has the switch Comment, off, beside a mockup that takes comments" do
      view = view(viewer())

      for id <- ["m-comment", "m-full-comment"] do
        assert count(view, "##{id}[aria-checked='false'][phx-click='mockup-comment']") == 1
      end

      assert count(view, "iframe#m-frame-av_1-comments[sandbox='']") == 1

      # None on a page that takes no comments.
      view = view(%{viewer() | commenting: nil})
      assert count(view, "#m-comment, #m-full-comment, [data-mode]") == 0
      assert count(view, "iframe#m-frame-av_1[sandbox='']") == 1
    end

    test "shows the clickable areas off while Comment is on, in the same frame" do
      view = view(%{viewer() | commenting: true})
      assert count(view, "#m-comment[aria-checked='true']") == 1
      assert count(view, "#m-areas[aria-checked='false']") == 1
      assert count(view, "#m-full-areas[aria-checked='false']") == 1
      # The frame of the same id does not load again; one that is new starts in the mode.
      assert count(view, "iframe#m-frame-av_1-comments[src='/home.html?mode=comment']") == 1
      assert count(view, "li a[href='/home.html?mode=comment']") == 1
    end

    test "tells the hook the mode, and the address and the mode of the screen in the frame" do
      assert count(view(viewer()), "figure[data-mode='areas']:not([data-shown])") == 1
      assert count(view(%{viewer() | areas: false}), "figure[data-mode='plain']") == 1

      shown = %{address: "/mockup/token/home.html?at=1", mode: :areas, load: 7}
      view = view(%{viewer() | commenting: true, shown: shown})

      assert count(
               view,
               "figure[data-mode='comment'][data-shown='#{shown.address}'][data-shown-mode='areas'][data-shown-load='7']"
             ) == 1
    end

    test "has the comment's field over the frame, with a dot where there is a click" do
      viewer = %{viewer() | commenting: true}
      view = view(viewer, [%{id: "spot-1", x: 12, y: 340}])

      assert count(view, "iframe + #spot-1[data-x='12'][data-y='340'][phx-hook='MockupSpot']") ==
               1

      assert count(view, "#spot-1 .q-mockup-field > textarea") == 1
      assert count(view, "#spot-1 .q-mockup-dot") == 1

      view = view(viewer, [%{id: "spot-1", x: nil, y: 200}])
      assert count(view, "#spot-1[data-x]") == 0
      assert count(view, "#spot-1 .q-mockup-dot") == 0
      assert count(view(viewer), ".q-mockup-spot") == 0
    end
  end
end
