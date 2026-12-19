defmodule ApiaryWeb.ArtifactLive.MockupViewer do
  # MockupViewer is what a page keeps of a mockup of pages that it shows in a frame
  # (`ApiaryWeb.ArtifactComponents.view/1`): the version page and a stage's tab. It is a
  # map of the screens (`index`, `ApiaryWeb.ArtifactLive.Load.mockup/2`); the frame's
  # token (`ApiaryWeb.ArtifactMockupController.token/3`) for the reader in the session the
  # page was opened in; `areas`, whether the frame shows the clickable areas, true when
  # the page opens; `seen`, the reader's seen screens of the version
  # (`Apiary.Artifacts.SeenScreens`); and `current`, the screen the frame opened last.
  #
  # A connected page listens for the screens the reader opens in the version's frame
  # (`Apiary.Artifacts.SeenScreens.subscribe/2`), before it reads the seen screens, so no
  # screen opened in between is missed; `opened/2` marks one.
  @moduledoc false

  import Phoenix.LiveView, only: [connected?: 1]

  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.{SeenScreens, Version}
  alias ApiaryWeb.ArtifactMockupController

  @doc false
  @spec new(Phoenix.LiveView.Socket.t(), Scope.t(), Ecto.UUID.t() | nil, map, Version.t(), map) ::
          map
  def new(socket, %Scope{} = scope, session_id, work_item, %Version{} = version, index) do
    if connected?(socket), do: SeenScreens.subscribe(scope, version)

    sign(socket, %{
      index: index,
      version: version.public_id,
      work_item: work_item.id,
      user: scope.user.id,
      session: session_id,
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

  # opened/2 is `viewer` with `screen`, a screen of its version, seen and current; a
  # screen it does not list changes nothing.
  @doc false
  @spec opened(map, String.t()) :: map
  def opened(viewer, screen) do
    if Enum.any?(viewer.index.screens, &(&1.id == screen)),
      do: %{viewer | seen: MapSet.put(viewer.seen, screen), current: screen},
      else: viewer
  end

  # session_id/1 is the id of the record of the session the page was opened in, from the
  # page's session, so that signing out ends the token; nil for none.
  @doc false
  @spec session_id(map) :: Ecto.UUID.t() | nil
  def session_id(session) do
    with token when is_binary(token) <- session["user_token"],
         do: Apiary.Accounts.session_token_id(token)
  end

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
          areas: viewer.areas
        },
        signed_at: div(System.system_time(:second), 60) * 60
      )

    %{viewer | token: token}
  end
end
