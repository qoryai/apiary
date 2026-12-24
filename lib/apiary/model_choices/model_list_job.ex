defmodule Apiary.ModelChoices.ModelListJob do
  # The daily read of models.dev: stores the model lists of the catalogue's providers as
  # models.dev has them now (`Apiary.ModelChoices.ModelsDev`,
  # `Apiary.ModelChoices.ModelList`). A download that fails or is refused changes nothing:
  # it is one line in the log, and the job is tried twice more, then the next day. Oban's
  # cron plugin enqueues it once a day, from the crontab the application starts Oban with;
  # it is the instance's work, and names no organisation. Without the features of model
  # choices, `factory` and `secrets`, it reads nothing.
  @moduledoc false
  use Apiary.Job, scope: :instance, queue: :default, max_attempts: 3

  require Logger

  alias Apiary.Features
  alias Apiary.Kinds.Providers
  alias Apiary.ModelChoices.{ModelList, ModelsDev}

  @impl Apiary.Job
  def perform(_scope, %Oban.Job{}) do
    if Features.on?(:factory) and Features.on?(:secrets), do: refresh(), else: :ok
  end

  defp refresh do
    case ModelsDev.download(Enum.map(Providers.list(), & &1.name)) do
      {:ok, {lists, _left_out}} ->
        ModelList.store(lists, Date.utc_today())

      {:error, message} ->
        Logger.warning("the model list stays as it is: #{message}")
        {:error, :model_list_not_read}
    end
  end
end
