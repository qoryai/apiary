defmodule ApiaryWeb.ArtifactMockupController do
  # One screen of a mockup of pages (`Apiary.Artifacts.Mockup`), the page the version
  # page shows in its frame. Not a page of the console: the frame loads it, and its links
  # load the other screens.
  #
  #     GET /:org/:workspace/work/:number/artifacts/:version_id/mockup/:token/:page
  #
  # The frame is sandboxed with no token, so its page has an opaque origin, and a browser
  # sends no session cookie with a request from a link inside it (`SameSite=Lax`). So the
  # route reads no session and no cookie. `:token` (`token/3`) is signed by the version
  # page when it shows the viewer; its data are the version, the work item, the person,
  # the id of the person's session, whether the viewer shows the clickable areas, the
  # browser window the frame is in (`ApiaryWeb.ArtifactLive.MockupViewer`), whether the
  # page takes comments, and the pins of each screen.
  # `:page` is a screen's `<id>.html`, the address a page's relative link resolves to.
  #
  # Every request is checked again: the token verifies, at most `@max_age` seconds old;
  # its version and work item are the path's, the work item the one at the path's
  # organisation, workspace and number; the session in it still lasts, so signing out
  # and a password change end the token; the person still reaches that workspace and
  # may read the work item (`work_item.read`, `Apiary.Access`), so access removed after
  # the token was signed counts at once; the version is a mockup of pages, and `<id>` the
  # id of one of its screens. Anything else is `404` with a page of one line, "Reload the
  # whole page to try again. This screen cannot be shown." With the feature `workflow_model`
  # hidden from the person, it is that `404` too. With the feature off for the instance,
  # the route does not exist: a request gets the router's not found page, under the
  # console's policy (`ApiaryWeb.Features.Routes`).
  #
  # A screen served is marked seen for the person (`Apiary.Artifacts.SeenScreens`). With
  # the clickable areas shown, the page has a `<style>` added at its end (`areas/1`): every
  # `a[href]`, the only links a page may have (each to a screen), has a ring of a light and
  # a dark line, which shows on any colour, and a wave in Qory Apiary's highlight colour
  # (`Apiary.Highlight`) that spreads from it and fades: the light theme's value, or the
  # dark theme's when the system's colour scheme is dark (`prefers-color-scheme: dark`),
  # whatever theme the person chose in Qory Apiary. Under `prefers-reduced-motion: reduce`
  # the wave stands still. The Qory harness puts an `<a style="display:contents">` around a
  # button that leads to a screen; that link has no box to draw on, so the ring is on the
  # element in it. The ring is a box-shadow, so it moves nothing and takes no click; it
  # replaces the element's box-shadow and animation, also ones the page sets as
  # `!important` in its styles. A dark, a light and a highlight line lie inside the edge too
  # and pulse with the wave, for an element whose parent clips the outside. The wave animates
  # registered properties, since an animation cannot change an `!important` box-shadow. The
  # frame runs no script, so a style is the one way to draw it.
  #
  # With pins on the screen, or where the page takes comments, the screen has the comment
  # layer (`ApiaryWeb.ArtifactLive.MockupLayer`). A page that takes comments turns its
  # switches with no request, by the fragment of the frame's address. The mode a screen is
  # served in is that of the token, or `:comment` with `?mode=comment`. The page is told of
  # each screen with its address, so that it can change the fragment alone. And there:
  #
  #   * `~<place>~<id>.html?<x>,<y>` is a click on the element at that place of the screen,
  #     at `x` and `y` in the frame's window. The answer is `204`, so the frame stays as it
  #     is, and the page the frame is in gets the message `t:spot/0` on `spots/3`.
  #   * The same address without `x` and `y` is a link opened with the keyboard. The page
  #     gets the message with `x` nil and `y` 200, and the answer is a `303` to the screen
  #     with the element there.
  #   * With `?-`, the link is in an element that hides the place of a click: a `204`, and
  #     the message with `x` and `y` nil.
  #
  # None of these is a visit of the screen, and none writes to the database. An address with an
  # element the screen does not have, or a token of a page that takes no comments, is the
  # `404`.
  #
  # The layer's work has a limit. A screen over it is served without the layer, and a click
  # over it is the `404`. The layer relies on the check of a push for the links of the page,
  # which this route does not check again.
  #
  # `<id>.html?to=<place>&y=<y>&n=<n>` is a `303` to the screen with the element at that
  # place `y` below the top of the window: the address `ApiaryWeb.ArtifactLive.MockupViewer`
  # opens the frame at. `n` differs each time, so that the browser loads the page again. A
  # `mode` stays.
  #
  # The token is a bearer of the person's read of one version for an hour, so the log
  # keeps it out: the request log writes the path with `:token` in its place
  # (`Apiary.SecretLogFilter.redact_path/1`), and every other log line has it replaced
  # the same way. A response sends no referrer.
  #
  # Every answer has:
  #
  #   * `content-security-policy: default-src 'none'; style-src 'unsafe-inline';
  #     img-src data:; font-src data:; base-uri 'none'; form-action 'none';
  #     frame-ancestors 'self'; sandbox`, in place of the console's policy: no script,
  #     no load from any address but a `data:` image or font, no form, an opaque origin,
  #     and only a page of the console may frame it;
  #   * `content-type: text/html; charset=utf-8`, not as an attachment;
  #   * `x-content-type-options: nosniff`, `cache-control: private, no-store` and
  #     `referrer-policy: no-referrer`.
  #
  # The module reference leaves out this module of the `workflow_model` feature.
  @moduledoc false

  use ApiaryWeb, :controller

  require Logger

  alias Apiary.Accounts
  alias Apiary.Accounts.{Scope, User}
  alias Apiary.{Access, Features, Highlight, Organisations}
  alias Apiary.Artifacts.SeenScreens
  alias ApiaryWeb.ArtifactLive.{Load, MockupLayer}

  @policy "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; " <>
            "base-uri 'none'; form-action 'none'; frame-ancestors 'self'; sandbox"

  @salt "mockup frame"
  @max_age 3600

  @clickable ~s|:is(a[href],a[href][style*="display:contents"]>*):not(#q#q)|

  @ring "inset 0 0 0 1px #1a1a1a,inset 0 0 0 calc(3px - var(--q-wave) / 9) #fff," <>
          "inset 0 0 0 calc(4.5px - var(--q-wave) / 9) var(--q-clickable)," <>
          "0 0 0 1px #fff,0 0 0 3px #1a1a1a," <>
          "0 0 0 var(--q-wave) var(--q-wave-ink)"

  @areas_names "<style>:root{--q-clickable:#{Highlight.light()}}" <>
                 "@media (prefers-color-scheme: dark){:root{--q-clickable:#{Highlight.dark()}}}" <>
                 ~s|@property --q-wave{syntax:"<length>";inherits:false;initial-value:3px}| <>
                 ~s|@property --q-wave-ink{syntax:"<color>";inherits:false;initial-value:transparent}| <>
                 "@keyframes q-clickable{0%{--q-wave:3px;--q-wave-ink:var(--q-clickable)}" <>
                 "80%,100%{--q-wave:15px;--q-wave-ink:transparent}}"

  @areas_rules ":where(a[href]){border-radius:4px}" <>
                 "#{@clickable}{box-shadow:#{@ring} !important;" <>
                 "animation:q-clickable 2s ease-out infinite !important}" <>
                 "@media (prefers-reduced-motion: reduce){#{@clickable}{animation:none !important;" <>
                 "--q-wave:7px;--q-wave-ink:var(--q-clickable)}}"

  @areas @areas_names <> @areas_rules <> "</style>"

  # Where an element opened with the keyboard is put, from the top of the window.
  @opened_at 200

  @typedoc """
  The message of a click: the version's public id (`av_…`), and the screen's id, the element
  clicked, nil for the screen as a whole, and the place of the click in the frame's window, nil
  where it is not known.
  """
  @type spot ::
          {:mockup_spot, String.t(),
           %{
             screen: String.t(),
             element: %{words: String.t(), selector: String.t()} | nil,
             x: non_neg_integer | nil,
             y: non_neg_integer | nil
           }}

  # Before the feature's gate, whose `404` is the console's error page: a person not shown
  # the feature gets this route's `404`.
  plug :place
  use ApiaryWeb.Features, :workflow_model

  # policy/0 is the `content-security-policy` of every answer of this route.
  @doc false
  @spec policy() :: String.t()
  def policy, do: @policy

  # token/3 is the token of the frame's address for the version `version` (`av_…`) of
  # the work item `work_item`, for the person `user` in the session `session` (the id
  # of its record, `Apiary.Accounts.session_token_id/1`), with the clickable areas shown
  # where `areas` is true (false where it is left out), in the browser window `window`
  # (nil where it is left out), with the links of the comment layer where `comments` is
  # true, and with `pins`, `%{screen => [{number, place}]}`
  # (`t:ApiaryWeb.ArtifactLive.MockupLayer.place/0`), signed with the endpoint's secret:
  # `context` is a `Plug.Conn`, a socket or the endpoint.
  @doc false
  @spec token(
          term,
          %{
            required(:version) => String.t(),
            required(:work_item) => Ecto.UUID.t(),
            required(:user) => Ecto.UUID.t(),
            required(:session) => Ecto.UUID.t() | nil,
            optional(:areas) => boolean,
            optional(:comments) => boolean,
            optional(:pins) => %{String.t() => [{pos_integer, MockupLayer.place()}]},
            optional(:window) => String.t() | nil
          },
          keyword
        ) :: String.t()
  def token(context, %{version: v, work_item: w, user: u, session: s} = data, opts \\ []) do
    a = Map.get(data, :areas, false) == true
    c = Map.get(data, :comments, false) == true
    p = Map.get(data, :pins, %{})
    data = %{v: v, w: w, u: u, s: s, a: a, b: Map.get(data, :window), c: c, p: p}
    Phoenix.Token.sign(context, @salt, data, opts)
  end

  # verify/2 is the token's data when it verifies within `@max_age` seconds, else
  # `:error`.
  @doc false
  @spec verify(term, String.t()) :: {:ok, map} | :error
  def verify(context, token) do
    case Phoenix.Token.verify(context, @salt, token, max_age: @max_age) do
      {:ok, %{v: _version, w: _work_item, u: _user, s: _session, a: a} = data}
      when is_boolean(a) ->
        {:ok, data}

      _invalid ->
        :error
    end
  end

  # areas/1 is a screen's page with the clickable areas' style added at its end, where an
  # HTML parser puts it into the body.
  @doc false
  @spec areas(binary) :: binary
  def areas(bytes) when is_binary(bytes), do: bytes <> @areas

  # The style of the clickable areas for a page in its mode `:areas` alone, served in `mode`.
  defp areas_in(mode) do
    within = MockupLayer.within(:areas, mode)
    IO.iodata_to_binary([@areas_names, within, "{", @areas_rules, "}</style>"])
  end

  # spots/3 is the PubSub topic of the clicks in the frame of one version that the page in the
  # browser window `window` of the person `user_id` shows, by the version's internal id.
  @doc false
  @spec spots(Ecto.UUID.t(), Ecto.UUID.t(), String.t() | nil) :: String.t()
  def spots(user_id, version_id, window), do: "mockup_spots:#{user_id}:#{version_id}:#{window}"

  def show(conn, %{"page" => "~" <> address} = params) do
    %{scope: scope, token: token} = conn.assigns.mockup_frame

    with true <- token[:c] == true,
         [place, page] <- String.split(address, "~", parts: 2),
         {:ok, at} <- at(conn.query_string),
         {:ok, _work_item, version, screen, bytes} <- read(scope, token, params, page),
         {:ok, element} <- bytes |> MockupLayer.element(place) |> logged("a click", version),
         at = if(element, do: at, else: at || {nil, nil}) do
      {x, y} = at || {nil, @opened_at}
      spot = %{screen: screen, element: element, x: x, y: y}
      topic = spots(scope.user.id, version.id, token[:b])
      Phoenix.PubSub.broadcast(Apiary.PubSub, topic, {:mockup_spot, version.public_id, spot})

      if at,
        do: conn |> headers() |> send_resp(204, ""),
        else: open_at(conn, version, bytes, screen, place, y, mode: "comment")
    else
      _not_found -> not_found(conn)
    end
  end

  def show(conn, %{"page" => page, "to" => place} = params) do
    %{scope: scope, token: token} = conn.assigns.mockup_frame

    case read(scope, token, params, page) do
      {:ok, _work_item, version, screen, bytes} ->
        open_at(conn, version, bytes, screen, place, number(params["y"]) || 0, mode(params))

      _not_found ->
        not_found(conn)
    end
  end

  def show(conn, %{"page" => page} = params) do
    %{scope: scope, token: token} = conn.assigns.mockup_frame

    comments? = token[:c] == true
    mode = if token.a, do: :areas, else: :plain
    mode = if comments? and mode(params) != [], do: :comment, else: mode
    frame = if comments?, do: frame(conn, token[:b], mode), else: token[:b]

    with {:ok, work_item, version, screen, bytes} <- read(scope, token, params, page),
         :ok <- SeenScreens.record(scope, work_item, version, screen, frame) do
      shown = if token.a, do: areas(bytes), else: bytes
      # With comments, the areas are a mode of the layer.
      under = if comments?, do: bytes, else: shown

      layer = [
        screen: screen,
        comments: comments?,
        mode: mode,
        areas: if(comments?, do: areas_in(mode), else: ""),
        pins: Map.get(token[:p] || %{}, screen, []),
        at: params["at"],
        y: number(params["y"])
      ]

      page =
        case under |> MockupLayer.page(layer) |> logged("a screen", version) do
          {:ok, page} -> page
          # Over the layer's limit, or a crash: the screen without it.
          _none -> shown
        end

      conn |> headers() |> send_resp(200, page)
    else
      _not_found -> not_found(conn)
    end
  end

  # A crash of the comment layer in the log, with nothing of the mockup but the version's id.
  defp logged({:error, {:crashed, what}} = crash, work, version) do
    Logger.error(
      "the comment layer failed at #{work} of the mockup #{version.public_id}: #{inspect(what)}"
    )

    crash
  end

  defp logged(result, _work, _version), do: result

  # What a page that takes comments is told of a screen its frame shows
  # (`ApiaryWeb.ArtifactLive.MockupViewer.opened/3`): the address, whose token can be an
  # earlier one than the page's, the mode, and a number of this load, since a screen can load
  # again at its address.
  defp frame(conn, window, mode) do
    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
    load = System.unique_integer([:positive])
    %{window: window, address: conn.request_path <> query, mode: mode, load: load}
  end

  defp mode(%{"mode" => "comment"}), do: [mode: "comment"]
  defp mode(_params), do: []

  # The screen of the address `page` in the token's version, for a person who may read the
  # work item.
  defp read(scope, token, %{"number" => number, "version_id" => version_id}, page) do
    with true <- token.v == version_id,
         %{} = work_item <- Load.work_item(scope, number),
         true <- work_item.id == token.w,
         :ok <- Access.authorize(scope, :"work_item.read", work_item),
         %{} = version <- Load.version(work_item, version_id),
         type = Load.type(work_item, version.artifact.type),
         {:ok, index} <- Load.mockup(type, version),
         {:ok, screen} <- screen(page),
         {:ok, bytes} <- Load.mockup_page(version, index, screen) do
      {:ok, work_item, version, screen, bytes}
    end
  end

  # The place of a click, `x,y`; `{nil, nil}` where it is not known, and nil for a link opened
  # with the keyboard.
  defp at(""), do: {:ok, nil}
  defp at("-"), do: {:ok, {nil, nil}}

  defp at(query) do
    case Regex.run(~r/\A([0-9]{1,5}),([0-9]{1,5})\z/, query) do
      [_all, x, y] -> {:ok, {String.to_integer(x), String.to_integer(y)}}
      nil -> :error
    end
  end

  defp number(text) when is_binary(text) do
    case Integer.parse(text) do
      {number, ""} when number in 0..99_999 -> number
      _other -> nil
    end
  end

  defp number(_none), do: nil

  # To the screen with the element at `place` in view. The address ends in the element's id,
  # which this answer alone can name: a frame's page scrolls to it, inner containers
  # included, with no script. It is relative, so the token is not in it.
  defp open_at(conn, version, bytes, screen, place, y, mode) do
    case bytes |> MockupLayer.target(place) |> logged("an address", version) do
      {:ok, id} ->
        query = [at: place, y: y, n: System.unique_integer([:positive])] ++ mode
        query = URI.encode_query(query)
        address = "#{screen}.html?#{query}##{URI.encode(id, &URI.char_unreserved?/1)}"
        conn |> headers() |> put_resp_header("location", address) |> send_resp(303, "")

      _none ->
        not_found(conn)
    end
  end

  # `<id>.html`: the screen's id.
  defp screen(page) do
    case String.split(page, ".html") do
      [id, ""] when id != "" -> {:ok, id}
      _other -> :error
    end
  end

  # The token verified, the person in it reaching the path's organisation and workspace,
  # and the feature shown to that person; else this route's `404`.
  defp place(conn, _opts) do
    %{"org" => organisation, "workspace" => workspace, "token" => token} = conn.path_params

    with {:ok, data} <- verify(conn, token),
         {%User{id: user_id} = user, _since} <- Accounts.get_user_by_session_token_id(data.s),
         true <- user_id == data.u,
         {:ok, scope} <-
           Organisations.resolve_scope(Scope.for_user(user), organisation, workspace),
         true <- Features.visible?(scope, :workflow_model) do
      ApiaryWeb.Lingo.put_locale(scope)

      conn
      |> assign(:current_scope, scope)
      |> assign(:mockup_frame, %{scope: scope, token: data})
    else
      _unreached -> conn |> not_found() |> halt()
    end
  end

  defp not_found(conn) do
    text = gettext("Reload the whole page to try again. This screen cannot be shown.")
    line = text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

    body =
      ~s(<!doctype html><html><head><meta charset="utf-8"><title></title></head><body><p>) <>
        line <> "</p></body></html>"

    conn |> headers() |> send_resp(404, body)
  end

  defp headers(conn) do
    conn
    |> put_resp_header("content-type", "text/html; charset=utf-8")
    |> put_resp_header("content-security-policy", @policy)
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end
end
