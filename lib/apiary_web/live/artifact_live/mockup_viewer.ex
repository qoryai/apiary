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
  @moduledoc false

  import Phoenix.LiveView, only: [connected?: 1, get_connect_params: 1]

  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{SeenScreens, Version}
  alias ApiaryWeb.ArtifactMockupController

  @doc false
  @spec new(Phoenix.LiveView.Socket.t(), Scope.t(), map, map, Version.t(), map) ::
          map
  def new(socket, %Scope{} = scope, session, work_item, %Version{} = version, index) do
    if connected?(socket), do: SeenScreens.subscribe(scope, version)

    sign(socket, %{
      index: index,
      version: version.public_id,
      work_item: work_item.id,
      user: scope.user.id,
      session: session.id,
      window: session.window,
      areas: true,
      seen: SeenScreens.seen(scope, version),
      current: index.start,
      token: nil
    })
  end

  # toggle/2 is `viewer` with the clickable areas turned and the frame's token signed again.
  @doc false
  @spec toggle(Phoenix.LiveView.Socket.t(), map) :: map
  def toggle(socket, viewer), do: sign(socket, %{viewer | areas: not viewer.areas})

  # opened/3 is `viewer` with `screen`, a screen of its version that the frame in the
  # browser window `window` opened, seen, and current where that is the viewer's window; a
  # screen it does not list changes nothing.
  @doc false
  @spec opened(map, String.t(), String.t() | nil) :: map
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
          window: viewer.window
        },
        signed_at: div(System.system_time(:second), 60) * 60
      )

    %{viewer | token: token}
  end
end
