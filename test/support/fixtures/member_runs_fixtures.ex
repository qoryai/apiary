defmodule Apiary.MemberRunsFixtures do
  @moduledoc """
  A work item that a member has in a program on their computer, and the run that they
  have (`Apiary.Runs.Run.member?/1`), written straight to the database.
  """

  import Ecto.Query, only: [from: 2]

  alias Apiary.{Dispatches, Repo}
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Dispatches.DispatchRun
  alias Apiary.Runs.Run
  alias Apiary.WorkItems.WorkItem

  @doc "Gives `work_item` to the person `user`, since `since`; returns it as stored."
  def with_member!(%WorkItem{id: id}, %User{} = user, since \\ DateTime.utc_now()) do
    WorkItem
    |> Repo.get!(id)
    |> Ecto.Changeset.change(member_id: user.id, member_since: since)
    |> Repo.update!()
  end

  @doc """
  The run that the scope's person has in the program `claude`, of a fresh work item of the
  scope's workspace, or of `work_item:`: its run of the queue, or `queued:`, handed over
  with no dispatch, and the run running since a minute ago, of the features of now.
  `run_attrs` change the run. Returns `%{work_item: work_item, dispatch_run: run_of_queue,
  run: run}`, each as stored.
  """
  def member_run_fixture(%Scope{user: %User{} = user} = scope, opts \\ [], run_attrs \\ %{}) do
    work_item =
      Keyword.get_lazy(opts, :work_item, fn ->
        Apiary.WorkItemsFixtures.work_item_fixture(scope)
      end)

    queued =
      Keyword.get_lazy(opts, :queued, fn ->
        {:ok, queued} = Repo.transact(fn -> Dispatches.queue(work_item, 1) end)
        queued
      end)

    at = DateTime.add(DateTime.utc_now(), -60, :second)
    work_item = with_member!(work_item, user, at)

    {1, _rows} =
      Repo.update_all(from(d in DispatchRun, where: d.id == ^queued.id),
        set: [state: :handed_over]
      )

    run =
      Repo.get_by!(Run, dispatch_run_id: queued.id)
      |> Ecto.Changeset.change(
        state: "running",
        started_at: at,
        member_id: user.id,
        member_since: at,
        member_program: "claude",
        features: Apiary.Features.recorded()
      )
      |> Ecto.Changeset.change(Map.new(run_attrs))
      |> Repo.update!()

    %{work_item: work_item, dispatch_run: Repo.get!(DispatchRun, queued.id), run: run}
  end
end
