defmodule ApiaryWeb.Contract.MemberController do
  @moduledoc false
  # `GET /v1/member`, with the feature `member_sessions`: the person whose member key signed
  # the request, by the name the pages show, and the key's name, in the shape of the member
  # contract (member.schema.json). `qory` calls it to learn whether its key works, and the
  # name the key has. `ApiaryWeb.Contract.SignedRequest` (`:contract_login`) refuses every key
  # but that of a log-in from the terminal, records the key's use and signs the answer.
  use ApiaryWeb, :controller
  use ApiaryWeb.Features, :member_sessions

  alias Apiary.Accounts.User

  def show(conn, _params) do
    key = conn.assigns.access_key

    json(conn, %{
      version: 1,
      member: User.short_name(key.created_by.email),
      computer: key.label
    })
  end
end
