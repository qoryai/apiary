defmodule ApiaryWeb.ArtifactLive.MockupViewer do
  # MockupViewer is what a page keeps of a mockup of pages that it shows in a frame
  # (`ApiaryWeb.ArtifactComponents.view/1`): the version page and a stage's tab. It is a
  # map of the screens (`index`, `ApiaryWeb.ArtifactLive.Load.mockup/2`); the frame's
  # token (`ApiaryWeb.ArtifactMockupController.token/3`) for the reader in the session the
  # page was opened in; `areas`, whether the frame shows the clickable areas, true when
  # the page opens; `seen`, the reader's seen screens of the version
  # (`Apiary.Artifacts.SeenScreens`); `window`, the browser window the page is in; and
  # `current`, the screen its frame opened last.
  #
  # A connected page listens for the screens the reader opens in the version's frame
  # (`Apiary.Artifacts.SeenScreens.subscribe/2`), before it reads the seen screens, so no
  # screen opened in between is missed; `opened/3` marks one. A screen that another window
  # of the reader opened is seen here too, and not current.
  #
  # The window is a digest of the CSRF token of the page's load: each load has another, and
  # the page sends the same one each time it connects, so the frame that a dropped
  # connection leaves on the page still belongs to the page. A screen opened while the page
  # is not connected reaches no page here: the page sends the last one it knows
  # (`mockup-shown`, `assets/js/hooks/mockup_full_screen.js`).
  #
  # ## Comments
  #
  # On such a page neither switch loads the frame again, so the person keeps their place in
  # the screen: the page changes the fragment of the frame's address alone
  # (`assets/js/hooks/mockup_full_screen.js`). `shown` is that address, the mode the screen
  # was served in and the number of the load, as the frame's route tells them, nil before the
  # first.
  #
  # ## The spots and the pins
  #
  # A page that takes comments on the mockup makes the viewer with `comments: true`, and shows
  # the switch Comment (`ApiaryWeb.ArtifactComponents.mockup_controls/1`), off when the page
  # opens: `commenting` is false, and nil on a page that takes none. `comment/2` turns it.
  # While it is on, the frame has the comment layer (`ApiaryWeb.ArtifactLive.MockupLayer`) in
  # place of the clickable areas, and a click in it sends the page
  # `t:ApiaryWeb.ArtifactMockupController.spot/0`:
  #
  #     {:mockup_spot, version_public_id,
  #      %{screen: id, element: %{words: words, selector: selector}, x: x, y: y}}
  #
  # `element` is nil for a click beside every element, on the screen as a whole. `x` and
  # `y` are the place of the click in the frame's window. An element opened with the keyboard
  # has no `x`, and the frame opens it at `y`. Both are nil where the place is not known: in an
  # element of the screen with a `transform`, and for the screen as a whole with the keyboard.
  # Only the page in the browser window the frame is in gets the message.
  #
  # `pins/3` gives the viewer the comments' pins, a list per screen:
  #
  #     %{"home" => [{1, "body>:nth-child(2)"}, {3, nil}]}
  #
  # each a comment's number and the `selector` of its element, nil for the screen as a whole.
  # The frame shows them whether the switch is on or off, on each screen it loads from then on,
  # so a page gives them as it makes the viewer, before its first render. After a comment is
  # added, changed or deleted, `pins/3` and then `open/5` loads the frame again, with the
  # element in its place.
  @moduledoc false

  import Phoenix.LiveView, only: [connected?: 1, get_connect_params: 1, push_event: 3]

  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{SeenScreens, Version}
  alias ApiaryWeb.ArtifactLive.MockupLayer
  alias ApiaryWeb.ArtifactMockupController

  # shortcut: the pins are in the frame's address, which a web server limits to about
  # 10,000 bytes, so those over this size, more than 100 comments, have no pin. Replace it when
  # the frame's route reads the comments.
  @max_pins_bytes 4_000

  # How far under the top of the window an element opens with no click.
  @opened_at 200

  @doc false
  @spec new(Phoenix.LiveView.Socket.t(), Scope.t(), map, map, Version.t(), map, keyword) ::
          map
  def new(socket, %Scope{} = scope, session, work_item, %Version{} = version, index, opts \\ []) do
    if connected?(socket) do
      SeenScreens.subscribe(scope, version)
      spots = ArtifactMockupController.spots(scope.user.id, version.id, session.window)
      :ok = Phoenix.PubSub.unsubscribe(Apiary.PubSub, spots)
      :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, spots)
    end

    sign(socket, %{
      index: index,
      version: version.public_id,
      work_item: work_item.id,
      user: scope.user.id,
      session: session.id,
      window: session.window,
      areas: true,
      commenting: if(opts[:comments], do: false),
      pins: %{},
      shown: nil,
      seen: SeenScreens.seen(scope, version),
      current: index.start,
      token: nil
    })
  end

  # toggle/2 is `viewer` with the clickable areas turned and the frame's token signed again.
  # They do not show while the person comments, so to turn them on turns that off.
  @doc false
  @spec toggle(Phoenix.LiveView.Socket.t(), map) :: map
  def toggle(socket, %{commenting: true} = viewer),
    do: sign(socket, %{viewer | areas: true, commenting: false})

  def toggle(socket, viewer), do: sign(socket, %{viewer | areas: not viewer.areas})

  # comment/2 is `viewer` with commenting turned, unchanged on a page that takes no comments.
  # `areas` stays, and shows again after.
  @doc false
  @spec comment(Phoenix.LiveView.Socket.t(), map) :: map
  def comment(_socket, %{commenting: nil} = viewer), do: viewer
  def comment(socket, viewer), do: sign(socket, %{viewer | commenting: not viewer.commenting})

  # pins/3 is `viewer` with `pins`, by screen the comments' pins, in place of those it had.
  @doc false
  @spec pins(Phoenix.LiveView.Socket.t(), map, %{String.t() => [MockupLayer.pin()]}) :: map
  def pins(socket, viewer, pins) do
    placed =
      for {screen, pins} <- pins, {number, selector} <- pins do
        with {:ok, place} <- MockupLayer.place(selector), do: {screen, number, place}
      end

    {kept, _bytes} =
      placed
      |> Enum.filter(&is_tuple/1)
      |> Enum.sort_by(fn {_screen, number, _place} -> number end)
      |> Enum.flat_map_reduce(0, fn {screen, number, place}, bytes ->
        bytes = bytes + byte_size(place) + 10
        {if(bytes <= @max_pins_bytes, do: [{screen, {number, place}}], else: []), bytes}
      end)

    sign(socket, %{viewer | pins: Enum.group_by(kept, &elem(&1, 0), &elem(&1, 1))})
  end

  # open/5 loads `screen` in the viewer's frame, also where the frame shows it: with the
  # element `selector` about `y` below the top of the window, or at its top for nil.
  # `path` is the function from a screen's id to its address
  # (`ApiaryWeb.ArtifactComponents.mockup_path/5`), with the token of `viewer`. After a click
  # `y` is the click's, or nil where it has none; the top of its element is not known, so it
  # goes a little above.
  @doc false
  @spec open(
          Phoenix.LiveView.Socket.t(),
          map,
          (String.t() -> String.t()),
          String.t(),
          {String.t() | nil, non_neg_integer | nil} | nil
        ) :: Phoenix.LiveView.Socket.t()
  def open(socket, viewer, path, screen, at \\ nil) do
    # A number that differs each time: a browser does not load the address it shows again.
    query = [n: System.unique_integer([:positive])]
    query = if viewer.commenting, do: query ++ [mode: "comment"], else: query

    query =
      with {selector, y} when is_binary(selector) <- at,
           {:ok, place} <- MockupLayer.place(selector) do
        [to: place, y: max((y || @opened_at) - 12, 0)] ++ query
      else
        _none -> query
      end

    url = path.(screen) <> "?" <> URI.encode_query(query)
    push_event(socket, "mockup:open", %{version: viewer.version, url: url})
  end

  # opened/3 is `viewer` with `screen`, a screen of its version that the frame in the
  # browser window `window` opened, seen, and current where that is the viewer's window; a
  # screen it does not list changes nothing. From the frame of a page that takes comments,
  # `window` is a map with the window, and what `shown` keeps.
  @doc false
  @spec opened(
          map,
          String.t(),
          %{
            window: String.t() | nil,
            address: String.t(),
            mode: MockupLayer.mode(),
            load: pos_integer
          }
          | String.t()
          | nil
        ) :: map
  def opened(viewer, screen, %{window: window} = frame) do
    viewer = opened(viewer, screen, window)

    if window == viewer.window and listed?(viewer, screen),
      do: %{viewer | shown: Map.delete(frame, :window)},
      else: viewer
  end

  def opened(viewer, screen, window) do
    if listed?(viewer, screen) do
      viewer = %{viewer | seen: MapSet.put(viewer.seen, screen)}
      if window == viewer.window, do: shown(viewer, screen), else: viewer
    else
      viewer
    end
  end

  # shown/2 is `viewer` with `screen` current, as the page says its frame shows it; whether
  # it was seen is only what the frame's route recorded.
  @doc false
  @spec shown(map, String.t()) :: map
  def shown(viewer, screen),
    do: if(listed?(viewer, screen), do: %{viewer | current: screen}, else: viewer)

  defp listed?(viewer, screen), do: Enum.any?(viewer.index.screens, &(&1.id == screen))

  # session/2 is what a viewer keeps of the page, read as the page mounts: `id`, the id of
  # the record of the session the page was opened in, from the page's session, so that
  # signing out ends the token, nil for none; and `window`, the browser window, nil for
  # none.
  @doc false
  @spec session(Phoenix.LiveView.Socket.t(), map) :: %{
          id: Ecto.UUID.t() | nil,
          window: String.t() | nil
        }
  def session(socket, session) do
    id =
      with token when is_binary(token) <- session["user_token"],
           do: Apiary.Accounts.session_token_id(token)

    csrf =
      if connected?(socket),
        do: get_connect_params(socket)["_csrf_token"],
        else: Plug.CSRFProtection.get_csrf_token()

    %{id: id, window: if(is_binary(csrf), do: digest(csrf))}
  end

  defp digest(csrf),
    do: :sha256 |> :crypto.hash(csrf) |> binary_part(0, 12) |> Base.url_encode64()

  # Signed at the minute, so the page's first render and its connected one have the same
  # token and the frame loads once.
  defp sign(socket, viewer) do
    token =
      ArtifactMockupController.token(
        socket,
        %{
          version: viewer.version,
          work_item: viewer.work_item,
          user: viewer.user,
          session: viewer.session,
          areas: viewer.areas,
          comments: viewer.commenting != nil,
          pins: viewer.pins,
          window: viewer.window
        },
        signed_at: div(System.system_time(:second), 60) * 60
      )

    %{viewer | token: token}
  end
end
