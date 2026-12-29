defmodule ApiaryWeb.Contract.MemberRunController do
  @moduledoc false

  # The end of a run that a member has in a program on their computer, with the feature
  # `workflow_model`: `POST /v1/runs/<run_id>/end?session=<n>&time=<seconds>`, whose body
  # is how the run ended (`outcome.schema.json` of the run contract), in place of the
  # event of an exit (`Apiary.Dispatches.RunEnd.member_ended/3`). The other calls of such a
  # run are the run API's (`ApiaryWeb.Contract.RunApi.Controller`).
  #
  # `ApiaryWeb.Contract.SignedRequest` (`:contract_login`) refuses every key but that of a
  # log-in from the terminal, and signs the answer. Then, in this order: a request with no
  # `time` is `400` `invalid_request`, and one more than 300 seconds off, or sent again, an
  # unsigned `401` (`ApiaryWeb.Contract.MemberRequest`); a run that the person does not have
  # is `404` `not_found` (`ApiaryWeb.Contract.RunApi.Run`); a body of another form is `400`,
  # with the member in `names`; the end is `204`, also sent again, and `409` `run_ended`
  # where the run ended in another way. The empty body stands for the end that the run's
  # last next-session request asked for, and is `400` where that request did not get the
  # end as its answer.
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :workflow_model

  require Logger

  alias Apiary.Dispatches
  alias Apiary.Dispatches.RunEnd
  alias ApiaryWeb.Contract.MemberRequest
  alias ApiaryWeb.Contract.RunApi.{Body, Run}

  def end_run(conn, %{"run_id" => run_id}) do
    with :ok <- MemberRequest.accept_query(conn),
         {:ok, %{run: run}} <- Run.fetch(conn.assigns.access_key, run_id, nil),
         {:ok, outcome} <- Body.run_end(conn.assigns.raw_body),
         :ok <- RunEnd.member_ended(run, outcome, Dispatches.now()) do
      send_resp(conn, 204, "")
    else
      :unauthorized -> refuse(conn, 401, "unauthorized")
      :no_time -> refuse(conn, 400, "invalid_request", names: ["time"])
      {:error, :not_found} -> refuse(conn, 404, "not_found")
      {:error, :invalid_request, name} -> refuse(conn, 400, "invalid_request", names: [name])
      {:error, :invalid_request} -> refuse(conn, 400, "invalid_request", names: ["body"])
      {:error, :run_ended} -> refuse(conn, 409, "run_ended")
    end
  rescue
    exception ->
      # The class alone: the message can contain what was sent.
      Logger.error("the end of a member's run failed: #{inspect(exception.__struct__)}")
      refuse(conn, 503, "unavailable")
  end

  defp refuse(conn, status, error, members \\ []),
    do: conn |> put_status(status) |> json(Map.new([{:error, error} | members]))
end
