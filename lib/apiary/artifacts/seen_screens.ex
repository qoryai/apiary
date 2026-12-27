defmodule Apiary.Artifacts.SeenScreens do
  # SeenScreens keeps the screens of a mockup of pages (`Apiary.Artifacts.Mockup`) that a
  # person opened in the version page's frame: one row per person, version and screen, in
  # `seen_mockup_screens`. The marks are per version, so a new version starts with every
  # screen unseen.
  #
  # `record/5` marks a screen seen when the frame's route serves it to the person
  # (`ApiaryWeb.ArtifactMockupController`), for a person who may read the work item
  # (`work_item.read`), and then tells the person's pages that show the version: on
  # `topic/2`, `{:mockup_screen_opened, version_id, screen, window}`, with the version's
  # public id (`av_…`), the screen's id and the browser window whose frame opened it
  # (`ApiaryWeb.ArtifactLive.MockupViewer`), nil for none. Of a page that takes comments,
  # `window` is a map with the window, the address and the mode of its frame. `seen/2` is the person's seen
  # screens of a version.
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Access, Repo}
  alias Apiary.Accounts.Scope
  alias Apiary.Artifacts.Version
  alias Apiary.WorkItems.WorkItem

  @table "seen_mockup_screens"

  @doc false
  @spec record(Scope.t(), WorkItem.t(), Version.t(), String.t(), String.t() | map | nil) ::
          :ok | {:error, term}
  def record(scope, work_item, version, screen, window \\ nil)

  def record(%Scope{} = scope, %WorkItem{} = work_item, %Version{} = version, screen, window)
      when is_binary(screen) do
    with :ok <- Access.authorize(scope, :"work_item.read", work_item) do
      Repo.insert_all(
        @table,
        [
          %{
            id: Ecto.UUID.bingenerate(),
            organisation_id: Ecto.UUID.dump!(scope.organisation.id),
            workspace_id: Ecto.UUID.dump!(scope.workspace.id),
            version_id: Ecto.UUID.dump!(version.id),
            user_id: Ecto.UUID.dump!(scope.user.id),
            screen: screen,
            inserted_at: DateTime.utc_now()
          }
        ],
        on_conflict: :nothing,
        conflict_target: [:version_id, :user_id, :screen]
      )

      Phoenix.PubSub.broadcast(
        Apiary.PubSub,
        topic(scope.user.id, version.id),
        {:mockup_screen_opened, version.public_id, screen, window}
      )
    end
  end

  @doc false
  @spec seen(Scope.t(), Version.t()) :: MapSet.t(String.t())
  def seen(%Scope{} = scope, %Version{id: version_id}) do
    Repo.all(
      from s in @table,
        where:
          s.organisation_id == type(^scope.organisation.id, Ecto.UUID) and
            s.workspace_id == type(^scope.workspace.id, Ecto.UUID) and
            s.version_id == type(^version_id, Ecto.UUID) and
            s.user_id == type(^scope.user.id, Ecto.UUID),
        select: s.screen
    )
    |> MapSet.new()
  end

  # topic/2 is the PubSub topic of a person's opened screens of one version, by the
  # account's id and the version's internal id.
  @doc false
  @spec topic(Ecto.UUID.t(), Ecto.UUID.t()) :: String.t()
  def topic(user_id, version_id), do: "seen_mockup_screens:#{user_id}:#{version_id}"

  # subscribe/2 subscribes the caller to the reader's opened screens of `version`
  # (`topic/2`), once: a page that builds a version's viewer again, such as a frame that
  # folds and opens, subscribes again without hearing each screen twice.
  @doc false
  @spec subscribe(Scope.t(), Version.t()) :: :ok | {:error, term}
  def subscribe(%Scope{user: %{id: user_id}}, %Version{id: version_id}) do
    topic = topic(user_id, version_id)
    :ok = Phoenix.PubSub.unsubscribe(Apiary.PubSub, topic)
    Phoenix.PubSub.subscribe(Apiary.PubSub, topic)
  end
end
