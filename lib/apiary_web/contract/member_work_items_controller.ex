defmodule ApiaryWeb.Contract.MemberWorkItemsController do
  @moduledoc false

  # A member's calls about a work item from the terminal, with the feature
  # `workflow_model`, in the shape of the member contract (`contracts/member/v1`):
  # `POST /v1/work-items/take` (`Apiary.MemberSessions.take/3`);
  # `GET /v1/work-items/<work_item_id>/artifacts/<version_id>/files/<filename>`, a file of
  # the work item as a run reads one (`ApiaryWeb.Contract.RunApi.FileAnswer`);
  # `POST /v1/work-items/<work_item_id>/decide`, an act of the decision that the take gave
  # (`ApiaryWeb.WorkItemLive.Decision`); and
  # `POST /v1/work-items/<work_item_id>/hand-back` (`Apiary.MemberSessions.hand_back/2`),
  # also where nobody has the work item. The last two answer `204`.
  #
  # `ApiaryWeb.Contract.SignedRequest` (`:contract_login`) refuses every key but that of a
  # log-in from the terminal, and signs the answer. Then, for a request with a body, in this
  # order:
  #
  #   1. the body is read strictly, a member twice refused at any depth, with its `time`:
  #      `400` `invalid_request`;
  #   2. a `time` more than 300 seconds off, or a request that was accepted before, is an
  #      unsigned `401` (`ApiaryWeb.Contract.MemberRequest`);
  #   3. the other members: `400` `invalid_request`;
  #   4. the call, as the key's person: `404` `not_found`, `403` `forbidden`, a `409` with
  #      what the person may do instead, or `503` `unavailable`.
  #
  # Nothing here logs the body.
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :workflow_model

  require Logger

  alias Apiary.Accounts.{Scope, User}
  alias Apiary.Adapters.Wire
  alias Apiary.MemberSessions
  alias Apiary.Repo
  alias ApiaryWeb.Contract.{MemberRequest, TakeAnswer}
  alias ApiaryWeb.Contract.RunApi.FileAnswer
  alias ApiaryWeb.WorkItemLive.Decision

  @max_number 9_223_372_036_854_775_807
  @slug "[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?"
  @workspace Regex.compile!("\\A#{@slug}/#{@slug}\\z")
  @max_ticket 2048
  @run_id ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  @runtime ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @mark ~r/\A[^\x00-\x1f\x7f]+\z/u
  @question ~r/\A[a-z0-9-]{1,32}\z/
  @max_mark 128
  @max_option 200
  @max_note 2000
  @max_comment 4000

  def take(conn, _params) do
    with {:ok, body} <- body(conn),
         {:ok, asked} <- asked(body),
         {:ok, taken} <- MemberSessions.take(scope(conn), conn.assigns.access_key, asked) do
      json(conn, TakeAnswer.body(taken))
    else
      refused -> refuse(conn, refused)
    end
  rescue
    exception ->
      # The class alone: the message can contain what was sent.
      Logger.error("a member's take failed: #{inspect(exception.__struct__)}")
      refuse(conn, {:error, :unavailable})
  end

  def hand_back(conn, %{"work_item_id" => work_item_id}) do
    with {:ok, _body} <- body(conn),
         :ok <- MemberSessions.hand_back(scope(conn), work_item_id) do
      send_resp(conn, 204, "")
    else
      refused -> refuse(conn, refused)
    end
  rescue
    exception ->
      Logger.error("a member's hand back failed: #{inspect(exception.__struct__)}")
      refuse(conn, {:error, :unavailable})
  end

  def file(conn, %{"work_item_id" => id, "version_id" => version_id, "filename" => filename}) do
    with {:ok, work_item} <- MemberSessions.readable(scope(conn), id),
         %Plug.Conn{} = answered <- FileAnswer.serve(conn, work_item, version_id, filename) do
      answered
    else
      {:error, :unreadable} -> refuse(conn, {:error, :unavailable})
      refused -> refuse(conn, refused)
    end
  rescue
    exception ->
      Logger.error("a member's read of a file failed: #{inspect(exception.__struct__)}")

      # An answer that began cannot become another: the connection ends.
      receive do
        {:plug_conn, :sent} = sent ->
          send(self(), sent)
          reraise exception, __STACKTRACE__
      after
        0 -> refuse(conn, {:error, :unavailable})
      end
  end

  def decide(conn, %{"work_item_id" => work_item_id}) do
    with {:ok, body} <- body(conn),
         {:ok, runtime, asked} <- decided(body),
         :ok <-
           conn
           |> scope(runtime)
           |> MemberSessions.decide(work_item_id, &Decision.decide(&1, &2, &3, asked)) do
      send_resp(conn, 204, "")
    else
      refused -> refuse(conn, refused)
    end
  rescue
    exception ->
      Logger.error("a member's decision failed: #{inspect(exception.__struct__)}")
      refuse(conn, {:error, :unavailable})
  end

  # The person's scope, with the program they decide in, which each entry of the audit
  # trail keeps.
  defp scope(conn, program) do
    %Scope{origin: origin} = scope = scope(conn)
    Scope.put_origin(scope, Map.put(origin, :program, program))
  end

  defp scope(conn) do
    conn.assigns.access_key.created_by
    |> Scope.for_user()
    |> Scope.put_origin(ApiaryWeb.Origin.from_conn(conn))
  end

  # The body, once its request is accepted.
  defp body(conn) do
    with {:ok, body} <- Wire.decode(conn.assigns.raw_body),
         {:ok, time} <- Wire.time(body["time"]),
         :ok <- MemberRequest.accept(conn, DateTime.to_unix(time)) do
      if body["version"] == 1, do: {:ok, body}, else: :error
    end
  end

  # What a take asks (`take.schema.json`); a member it does not define is ignored.
  defp asked(body) do
    with {:ok, work_item} <- work_item(body),
         {:ok, workspace} <- optional(body, "workspace", &matches(&1, @workspace)),
         {:ok, address} <- address(body),
         {:ok, runtime} <- matches(body["runtime"], @runtime),
         {:ok, cancel_run} <- optional(body, "cancel_run", &matches(&1, @run_id)) do
      {:ok,
       %{
         work_item: work_item,
         workspace: workspace,
         address: address,
         runtime: runtime,
         cancel_run: cancel_run
       }}
    end
  end

  # What a decide asks (`decide.schema.json`).
  defp decided(body) do
    with {:ok, runtime} <- matches(body["runtime"], @runtime),
         {:ok, seen} <- opaque(body["seen"]),
         {:ok, act} <- opaque(body["act"]),
         {:ok, answers} <- optional(body, "answers", &answers/1),
         {:ok, comment} <- optional(body, "comment", &written(&1, @max_comment)) do
      {:ok, runtime, %{seen: seen, act: act, answers: answers || [], comment: comment}}
    end
  end

  defp opaque(value) do
    with {:ok, value} <- matches(value, @mark),
         do: if(String.length(value) <= @max_mark, do: {:ok, value}, else: :error)
  end

  # At least one answer, and one at most for each question.
  defp answers([_ | _] = answers) do
    answers = Enum.map(answers, &answer/1)
    ids = for %{"id" => id} <- answers, do: id

    if :error in answers or Enum.uniq(ids) != ids, do: :error, else: {:ok, answers}
  end

  defp answers(_answers), do: :error

  # An option's title, or null with a note.
  defp answer(%{"id" => id, "option" => option} = answer) do
    with {:ok, id} <- matches(id, @question),
         {:ok, note} <- optional(answer, "note", &written(&1, @max_note)),
         true <- if(is_nil(option), do: note != nil, else: Wire.text?(option, 1, @max_option)) do
      %{"id" => id, "option" => option, "note" => note}
    else
      _invalid -> :error
    end
  end

  defp answer(_answer), do: :error

  # A blank text says nothing.
  defp written(value, max) do
    if Wire.text?(value, 1, max) and String.trim(value) != "", do: {:ok, value}, else: :error
  end

  # Exactly one of `work_item_number` and `ticket`.
  defp work_item(%{"work_item_number" => _number, "ticket" => _ticket}), do: :error

  defp work_item(%{"work_item_number" => number})
       when is_integer(number) and number in 1..@max_number,
       do: {:ok, {:number, number}}

  defp work_item(%{"ticket" => text}) do
    if Wire.text?(text, 1, @max_ticket),
      do: {:ok, {:ticket, text}},
      else: :error
  end

  defp work_item(_body), do: :error

  defp address(body) do
    with {:ok, %{system: system} = address} <- Wire.address(body),
         do: {:ok, if(system, do: address)}
  end

  defp optional(body, name, read) do
    case body do
      %{^name => value} -> read.(value)
      %{} -> {:ok, nil}
    end
  end

  defp matches(value, form) when is_binary(value),
    do: if(Regex.match?(form, value), do: {:ok, value}, else: :error)

  defp matches(_value, _form), do: :error

  defp refuse(conn, :error), do: refuse(conn, 400, "invalid_request")
  defp refuse(conn, :unauthorized), do: refuse(conn, 401, "unauthorized")
  defp refuse(conn, {:error, :not_found}), do: refuse(conn, 404, "not_found")
  defp refuse(conn, {:error, :forbidden}), do: refuse(conn, 403, "forbidden")
  defp refuse(conn, {:error, :unavailable}), do: refuse(conn, 503, "unavailable")
  defp refuse(conn, {:error, :work_item_closed}), do: refuse(conn, 409, "work_item_closed")
  defp refuse(conn, {:error, :not_taken}), do: refuse(conn, 409, "not_taken")
  defp refuse(conn, {:error, :changed}), do: refuse(conn, 409, "changed")
  defp refuse(conn, {:error, :invalid}), do: refuse(conn, 400, "invalid_request")

  defp refuse(conn, {:error, {:several_workspaces, workspaces}}),
    do: refuse(conn, 409, "several_workspaces", workspaces: workspaces)

  defp refuse(conn, {:error, {:several_tickets, urls}}),
    do: refuse(conn, 409, "several_tickets", tickets: urls)

  defp refuse(conn, {:error, {:cannot_take_in, reason}}),
    do: refuse(conn, 409, "cannot_take_in", reason: Atom.to_string(reason))

  defp refuse(conn, {:error, {:enforced, :workspace}}),
    do: refuse(conn, 409, "enforced", scope: "workspace")

  defp refuse(conn, {:error, {:enforced, {:target, name}}}),
    do: refuse(conn, 409, "enforced", scope: "target", target: name)

  defp refuse(conn, {:error, {:run_active, run_id, workspace}}),
    do: refuse(conn, 409, "run_active", run_id: run_id, workspace: workspace)

  defp refuse(conn, {:error, {:work_item_taken, work_item}}) do
    %{member: %User{email: email}, member_since: since} = Repo.preload(work_item, :member)

    refuse(conn, 409, "work_item_taken",
      member: User.short_name(email),
      since: TakeAnswer.time(since)
    )
  end

  defp refuse(conn, status, error, members \\ []),
    do: conn |> put_status(status) |> json(Map.new([{:error, error} | members]))
end
