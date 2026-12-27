defmodule ApiaryWeb.ArtifactMockupControllerTest do
  # A screen of a mockup of pages (`ApiaryWeb.ArtifactMockupController`): its page with
  # the frame's headers for a token the version page signed, with no cookie; for
  # anything else, a cookie with no token included, a 404 page of one line under the same
  # headers.
  # Not async: the store's root is the application's setting.
  use ApiaryWeb.ConnCase, async: false

  import Apiary.OrganisationsFixtures
  import Apiary.WorkItemsFixtures
  import ExUnit.CaptureLog

  alias Apiary.{Accounts, Artifacts}
  alias ApiaryWeb.ArtifactMockupController

  @moduletag :tmp_dir
  @moduletag needs: :workflow_model

  @policy "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; " <>
            "base-uri 'none'; form-action 'none'; frame-ancestors 'self'; sandbox"
  @line "Reload the whole page to try again. This screen cannot be shown."
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, "IHDR">>

  @home ~s(<!doctype html><html><head><meta charset="utf-8"><title>Home</title></head>) <>
          ~s(<body><a href="cart.html">Cart</a></body></html>)
  @cart ~s(<!doctype html><html><head><meta charset="utf-8"><title>Cart</title></head>) <>
          ~s(<body><a href="home.html">Home</a></body></html>)

  @index Jason.encode!(%{
           "start" => "home",
           "screens" => [
             %{
               "id" => "home",
               "title" => "Home",
               "file" => "home.html",
               "criteria" => [],
               "links" => [%{"to" => "cart", "label" => "Cart"}]
             },
             %{
               "id" => "cart",
               "title" => "Cart",
               "file" => "cart.html",
               "criteria" => [],
               "links" => [%{"to" => "home", "label" => "Home"}]
             }
           ]
         })

  defp pages(run, work_item, name \\ "main", home \\ @home) do
    {:ok, version} =
      Artifacts.push(
        {:run, run},
        work_item,
        "mockup",
        [
          %{filename: "screens.json", binary: @index},
          %{filename: "home.html", binary: home},
          %{filename: "cart.html", binary: @cart}
        ],
        name: name
      )

    version
  end

  setup %{tmp_dir: tmp_dir} = context do
    previous = Application.get_env(:apiary, :artifacts_dir)
    Application.put_env(:apiary, :artifacts_dir, Path.join(tmp_dir, "store"))
    on_exit(fn -> Application.put_env(:apiary, :artifacts_dir, previous) end)

    %{user: user, scope: scope} = sign_up_fixture()
    work_item = work_item_fixture(scope)
    %{dispatch_run: run} = explore_run_fixture(work_item, state: :handed_over)
    version = pages(run, work_item)

    {:ok, pictures} =
      Artifacts.push({:run, run}, work_item, "mockup", [%{filename: "form.png", binary: @png}],
        name: "pictures"
      )

    Map.merge(context, %{
      user: user,
      scope: scope,
      run: run,
      work_item: work_item,
      version: version,
      pictures: pictures
    })
  end

  # A session of `user`, as signing in makes one: its token and its record's id.
  defp session(user) do
    token = Accounts.generate_user_session_token(user)
    {token, Accounts.session_token_id(token)}
  end

  defp token(ctx, opts \\ []) do
    user = Keyword.get(opts, :user, ctx.user)

    data = %{
      version: Keyword.get(opts, :version, ctx.version.public_id),
      work_item: Keyword.get(opts, :work_item, ctx.work_item.id),
      user: user.id,
      session: Keyword.get_lazy(opts, :session, fn -> user |> session() |> elem(1) end),
      areas: Keyword.get(opts, :areas, false),
      window: Keyword.get(opts, :window),
      comments: Keyword.get(opts, :comments, false),
      pins: Keyword.get(opts, :pins, %{})
    }

    ArtifactMockupController.token(ApiaryWeb.Endpoint, data, Keyword.take(opts, [:signed_at]))
  end

  defp frame_path(ctx, token, page, opts \\ []) do
    scope = Keyword.get(opts, :scope, ctx.scope)
    number = Keyword.get(opts, :number, ctx.work_item.number)
    version_id = Keyword.get(opts, :version_id, ctx.version.public_id)

    "/#{scope.organisation.slug}/#{scope.workspace.slug}/work/#{number}/artifacts/" <>
      "#{version_id}/mockup/#{token}/#{page}"
  end

  defp assert_headers(conn) do
    assert get_resp_header(conn, "content-type") == ["text/html; charset=utf-8"]
    assert get_resp_header(conn, "content-security-policy") == [@policy]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    assert get_resp_header(conn, "content-disposition") == []
    assert get_resp_header(conn, "x-frame-options") == []
    assert get_resp_header(conn, "set-cookie") == []
  end

  defp assert_not_found(conn) do
    assert conn.status == 404
    assert_headers(conn)
    assert conn.resp_body =~ "<p>#{@line}</p>"
    refute conn.resp_body =~ "<script"
  end

  test "serves a screen's page with no cookie for a token that verifies", ctx do
    token = token(ctx)

    for {page, body} <- [{"home.html", @home}, {"cart.html", @cart}] do
      conn = get(build_conn(), frame_path(ctx, token, page))
      assert conn.status == 200
      assert conn.resp_body == body
      assert_headers(conn)
    end

    assert ArtifactMockupController.policy() == @policy
  end

  test "marks each screen it serves seen for the token's person, who hears of it", ctx do
    alias Apiary.Artifacts.SeenScreens

    :ok = SeenScreens.subscribe(ctx.scope, ctx.version)
    token = token(ctx, window: "window")
    assert get(build_conn(), frame_path(ctx, token, "cart.html")).status == 200

    assert SeenScreens.seen(ctx.scope, ctx.version) == MapSet.new(["cart"])
    version_id = ctx.version.public_id
    assert_received {:mockup_screen_opened, ^version_id, "cart", "window"}

    # A screen not served is not marked.
    assert_not_found(get(build_conn(), frame_path(ctx, token, "checkout.html")))
    assert SeenScreens.seen(ctx.scope, ctx.version) == MapSet.new(["cart"])
  end

  test "with the clickable areas shown, adds a style that rings every link", ctx do
    conn = get(build_conn(), frame_path(ctx, token(ctx, areas: true), "home.html"))
    assert conn.status == 200
    assert_headers(conn)

    assert String.starts_with?(conn.resp_body, @home)
    assert [_all, style] = Regex.run(~r/\A.*<\/html>(<style>.*<\/style>)\z/s, conn.resp_body)
    assert style == ArtifactMockupController.areas("")

    # The colour is the console's `--q-ring`, light, and dark under the dark scheme.
    assert style =~ ":root{--q-clickable:#{Apiary.Highlight.light()}}"

    assert style =~
             "@media (prefers-color-scheme: dark){:root{--q-clickable:#{Apiary.Highlight.dark()}}}"

    # The ring is on a link and on the element in a link that has no box, as the Qory
    # harness writes one around a button. It is a light and a dark line and a wave, and wins
    # over the page's `!important` rules.
    clickable = ~S|:is(a[href],a[href][style*="display:contents"]>*):not(#q#q)|
    # Both lines lie inside the edge too, where a parent that clips leaves them.
    assert style =~
             "}#{clickable}{box-shadow:inset 0 0 0 1px #1a1a1a," <>
               "inset 0 0 0 calc(3px - var(--q-wave) / 9) #fff,"

    assert style =~
             "0 0 0 1px #fff,0 0 0 3px #1a1a1a,0 0 0 var(--q-wave) var(--q-wave-ink) !important;"

    assert style =~ "animation:q-clickable 2s ease-out infinite !important}"
    assert style =~ ~S|@property --q-wave{syntax:"<length>"|
    assert style =~ ~S|@property --q-wave-ink{syntax:"<color>"|
    # Small corners for a link with none of its own: any rule of the page wins over it.
    assert style =~ ":where(a[href]){border-radius:4px}"
    # No pulse with reduced motion: a still ring.
    assert style =~
             "@media (prefers-reduced-motion: reduce){#{clickable}{animation:none !important;" <>
               "--q-wave:7px;"

    refute style =~ "<script"

    # Without them, the page as it is.
    conn = get(build_conn(), frame_path(ctx, token(ctx, areas: false), "home.html"))
    assert conn.resp_body == @home
  end

  test "is the frame's 404 with a cookie and no token", ctx do
    conn = log_in_user(build_conn(), ctx.user)

    # A segment that is no token in the token's place, and the session's cookie.
    assert_not_found(get(conn, frame_path(ctx, "home.html", "home.html")))

    # With no token segment, the path is no route: not found, and no screen.
    no_token = frame_path(ctx, "", "home.html")
    conn = get(conn, no_token)
    assert conn.status == 404
    refute conn.resp_body =~ "Cart"
  end

  test "is the frame's 404 for an expired or a tampered token", ctx do
    expired = token(ctx, signed_at: System.system_time(:second) - 3601)
    assert_not_found(get(build_conn(), frame_path(ctx, expired, "home.html")))

    almost = token(ctx, signed_at: System.system_time(:second) - 3500)
    assert get(build_conn(), frame_path(ctx, almost, "home.html")).status == 200

    [protected, payload, signature] = String.split(token(ctx), ".")
    flipped = if String.first(signature) == "A", do: "B", else: "A"
    tampered = Enum.join([protected, payload, flipped <> String.slice(signature, 1..-1//1)], ".")
    assert_not_found(get(build_conn(), frame_path(ctx, tampered, "home.html")))

    other_salt =
      Phoenix.Token.sign(ApiaryWeb.Endpoint, "user auth", %{
        v: ctx.version.public_id,
        w: ctx.work_item.id,
        u: ctx.user.id
      })

    assert_not_found(get(build_conn(), frame_path(ctx, other_salt, "home.html")))

    # A token signed before the switch was in it, with no `a`, is refused: the page is
    # reloaded for a new one.
    {:ok, %{} = data} = ArtifactMockupController.verify(ApiaryWeb.Endpoint, token(ctx))
    no_areas = Phoenix.Token.sign(ApiaryWeb.Endpoint, "mockup frame", Map.delete(data, :a))
    assert ArtifactMockupController.verify(ApiaryWeb.Endpoint, no_areas) == :error
    assert_not_found(get(build_conn(), frame_path(ctx, no_areas, "home.html")))
  end

  test "is the frame's 404 for a token of another version, work item or organisation", ctx do
    other_item = work_item_fixture(ctx.scope)
    %{dispatch_run: other_run} = explore_run_fixture(other_item, state: :handed_over)
    other_version = pages(other_run, other_item)
    second = pages(ctx.run, ctx.work_item, "second")

    # A token of the version, at another version's path, the same work item's or not.
    token = token(ctx)

    assert_not_found(
      get(build_conn(), frame_path(ctx, token, "home.html", version_id: second.public_id))
    )

    assert_not_found(
      get(
        build_conn(),
        frame_path(ctx, token, "home.html",
          number: other_item.number,
          version_id: other_version.public_id
        )
      )
    )

    # A token whose work item is another, at the version's path.
    assert_not_found(
      get(build_conn(), frame_path(ctx, token(ctx, work_item: other_item.id), "home.html"))
    )

    # A token of another organisation's person and version, at this one's path.
    %{user: stranger, scope: elsewhere} = sign_up_fixture()
    foreign = work_item_fixture(elsewhere)
    %{dispatch_run: foreign_run} = explore_run_fixture(foreign, state: :handed_over)
    foreign_version = pages(foreign_run, foreign)

    foreign_token =
      token(ctx, version: foreign_version.public_id, work_item: foreign.id, user: stranger)

    assert get(
             build_conn(),
             frame_path(ctx, foreign_token, "home.html",
               scope: elsewhere,
               number: foreign.number,
               version_id: foreign_version.public_id
             )
           ).status == 200

    assert_not_found(
      get(
        build_conn(),
        frame_path(ctx, foreign_token, "home.html", version_id: foreign_version.public_id)
      )
    )

    # This organisation's token for a person who is no member of it.
    assert_not_found(get(build_conn(), frame_path(ctx, token(ctx, user: stranger), "home.html")))
  end

  test "is the frame's 404 once the person signed in the token leaves the workspace", ctx do
    %{user: member, membership: membership} = member_fixture(ctx.scope, :member)
    token = token(ctx, user: member)
    assert get(build_conn(), frame_path(ctx, token, "home.html")).status == 200

    assert {:ok, _removed} = Apiary.Organisations.remove_member(ctx.scope, membership.id)

    assert_not_found(get(build_conn(), frame_path(ctx, token, "home.html")))
  end

  test "is the frame's 404 for a page that is no screen, or a version of pictures", ctx do
    token = token(ctx)

    for page <- ["gone.html", "home", "screens.json", "home.html.html", ".html"] do
      assert_not_found(get(build_conn(), frame_path(ctx, token, page)))
    end

    pictures = token(ctx, version: ctx.pictures.public_id)

    assert_not_found(
      get(
        build_conn(),
        frame_path(ctx, pictures, "form.html", version_id: ctx.pictures.public_id)
      )
    )
  end

  test "is the frame's 404 once the person signs out, or changes the password", ctx do
    {session_token, session_id} = session(ctx.user)
    token = token(ctx, session: session_id)
    assert get(build_conn(), frame_path(ctx, token, "home.html")).status == 200

    :ok = Accounts.delete_user_session_token(session_token)
    assert_not_found(get(build_conn(), frame_path(ctx, token, "home.html")))

    {_session_token, session_id} = session(ctx.user)
    token = token(ctx, session: session_id)
    assert get(build_conn(), frame_path(ctx, token, "home.html")).status == 200

    {:ok, _changed} =
      Accounts.update_user_password(ctx.user, %{password: "another valid password 42"})

    assert_not_found(get(build_conn(), frame_path(ctx, token, "home.html")))
  end

  test "is the frame's 404 for a token of no session, or another person's session", ctx do
    assert_not_found(get(build_conn(), frame_path(ctx, token(ctx, session: nil), "home.html")))

    %{user: member} = member_fixture(ctx.scope, :member)
    {_token, other} = session(member)
    assert_not_found(get(build_conn(), frame_path(ctx, token(ctx, session: other), "home.html")))
  end

  # The edition narrows the rights of a member: the role does not read work items.
  defmodule NoWorkItemRead do
    def check(_scope, :"work_item.read", _subject), do: {:error, :forbidden}
    def check(scope, action, subject), do: Apiary.Edition.module().check(scope, action, subject)
  end

  test "is the frame's 404 for a person who may not read the work item", ctx do
    token = token(ctx)
    assert get(build_conn(), frame_path(ctx, token, "home.html")).status == 200

    :ok = Apiary.Edition.put_test_stub(NoWorkItemRead)
    assert_not_found(get(build_conn(), frame_path(ctx, token, "home.html")))
  end

  describe "on a page that takes comments" do
    alias Apiary.Artifacts.SeenScreens

    # The page in `window` that shows the version, as the viewer subscribes it.
    defp listen(ctx, window \\ nil, user \\ nil) do
      user = user || ctx.user
      topic = ArtifactMockupController.spots(user.id, ctx.version.id, window)
      :ok = Phoenix.PubSub.subscribe(Apiary.PubSub, topic)
    end

    test "the screen has a link over each element, under the same headers", ctx do
      token = token(ctx, comments: true, areas: true)
      conn = get(build_conn(), frame_path(ctx, token, "home.html"))
      assert conn.status == 200
      assert_headers(conn)
      assert conn.resp_body =~ ~s(<a href="cart.html">Cart</a>)
      assert conn.resp_body =~ ~s(href="~1~home.html"><img ismap)
      assert conn.resp_body =~ ~s(href="~0~home.html"><img ismap)
      refute conn.resp_body =~ "<script"
    end

    test "the screen is in the mode of the token, or the comments' where the address says so",
         ctx do
      comment = ":where(:root:not(:has(:is(#q-mk-areas,#q-mk-plain):target))){"
      areas = ":where(:root:not(:has(:is(#q-mk-comment,#q-mk-plain):target))){"
      :ok = SeenScreens.subscribe(ctx.scope, ctx.version)

      for {areas?, page, mode, on} <- [
            {true, "home.html", :areas, areas},
            {true, "home.html?mode=comment", :comment, comment},
            {false, "home.html?mode=comment", :comment, comment},
            {false, "home.html?mode=x", :plain, nil}
          ] do
        token = token(ctx, comments: true, areas: areas?, window: "window")
        path = frame_path(ctx, token, page)
        body = get(build_conn(), path).resp_body
        assert for(rule <- [areas, comment], body =~ rule, do: rule) == List.wrap(on)

        # The page is told of the address, to change its fragment.
        assert_received {:mockup_screen_opened, _version, "home", frame}
        assert %{window: "window", address: ^path, mode: ^mode, load: load} = frame
        assert is_integer(load)
      end
    end

    test "a click is 204, tells the person's page of it, and writes nothing", ctx do
      listen(ctx, "window")
      token = token(ctx, comments: true, window: "window")

      {conn, writes} =
        writes(fn -> get(build_conn(), frame_path(ctx, token, "~1~home.html?12,340")) end)

      assert conn.status == 204
      assert conn.resp_body == ""
      assert_headers(conn)
      assert writes == []
      assert SeenScreens.seen(ctx.scope, ctx.version) == MapSet.new()

      # The screen itself is marked seen, which is a write.
      {_conn, writes} = writes(fn -> get(build_conn(), frame_path(ctx, token, "home.html")) end)
      assert [_seen] = writes

      version_id = ctx.version.public_id
      assert_received {:mockup_spot, ^version_id, spot}

      assert spot == %{
               screen: "home",
               element: %{words: "Cart", selector: "body>:nth-child(1)"},
               x: 12,
               y: 340
             }

      # Beside every element: on the screen.
      assert get(build_conn(), frame_path(ctx, token, "~0~home.html?0,0")).status == 204
      assert_received {:mockup_spot, ^version_id, %{element: nil, x: 0, y: 0}}

      # In an element that hides the place of the click.
      assert get(build_conn(), frame_path(ctx, token, "~1~home.html?-")).status == 204

      assert_received {:mockup_spot, ^version_id, %{element: %{words: "Cart"}, x: nil, y: nil}}
    end

    test "a click is told to the page in the frame's window of that person alone", ctx do
      %{user: member} = member_fixture(ctx.scope, :member)
      listen(ctx, "other")
      listen(ctx, nil)
      listen(ctx, "window", member)
      token = token(ctx, comments: true, window: "window")
      assert get(build_conn(), frame_path(ctx, token, "~1~home.html?1,2")).status == 204
      refute_received {:mockup_spot, _version, _spot}
    end

    test "a link opened with the keyboard is a 303 to the screen with the element", ctx do
      listen(ctx)
      token = token(ctx, comments: true)
      conn = get(build_conn(), frame_path(ctx, token, "~1~home.html"))
      assert conn.status == 303
      assert_headers(conn)
      assert [address] = get_resp_header(conn, "location")
      assert address =~ ~r/\Ahome\.html\?at=1&y=200&n=\d+&mode=comment#q-mk-at\z/

      assert_received {:mockup_spot, _version, %{element: %{words: "Cart"}, x: nil, y: 200}}

      conn = get(build_conn(), frame_path(ctx, token, address))
      assert conn.status == 200
      assert_headers(conn)
      assert conn.resp_body =~ ~s(<a href="cart.html" id="q-mk-at">Cart</a>)
      assert conn.resp_body =~ "body>:nth-child(1){scroll-margin-top:200px !important}"

      # The screen as a whole has no place to go to.
      assert get(build_conn(), frame_path(ctx, token, "~0~home.html")).status == 204
      assert_received {:mockup_spot, _version, %{element: nil, x: nil, y: nil}}
    end

    test "a click is the frame's 404 for what is not there or not allowed", ctx do
      listen(ctx)
      token = token(ctx, comments: true)

      for page <- [
            "~2~home.html?1,2",
            "~1.1~home.html?1,2",
            "~x~home.html?1,2",
            "~~home.html?1,2",
            "~1~gone.html?1,2",
            "~1~home?1,2",
            "~1?1,2",
            "~1~home.html?1",
            "~1~home.html?-1,2",
            "~1~home.html?a=b",
            "~2~home.html",
            "home.html?to=2&y=1",
            "home.html?to=x",
            "home.html?to[]=1",
            "gone.html?to=1"
          ] do
        assert_not_found(get(build_conn(), frame_path(ctx, token, page)))
      end

      click = "~1~home.html?1,2"
      # On a page that takes no comments there is no click.
      assert_not_found(get(build_conn(), frame_path(ctx, token(ctx), click)))

      %{user: stranger} = sign_up_fixture()
      %{user: member} = member_fixture(ctx.scope, :member)
      {_session_token, other} = session(member)

      for opts <- [
            [user: stranger],
            [session: other],
            [session: nil],
            [version: ctx.pictures.public_id],
            [work_item: Ecto.UUID.generate()],
            [signed_at: System.system_time(:second) - 3601]
          ] do
        token = token(ctx, [comments: true] ++ opts)
        assert_not_found(get(build_conn(), frame_path(ctx, token, click)))
      end

      :ok = Apiary.Edition.put_test_stub(NoWorkItemRead)
      assert_not_found(get(build_conn(), frame_path(ctx, token, click)))
      refute_received {:mockup_spot, _version, _spot}
    end

    test "a screen over the layer's limit is as the run pushed it, and has no click", ctx do
      deep = String.duplicate("<div>", 69) <> String.duplicate("</div>", 69)
      around = Enum.map_join(1..5, ",", fn _selector -> String.duplicate("div ", 12) end)
      css = "#{around}{#{String.duplicate("&{overflow:auto}", 100)}}"
      text = ~s(<p id="a">#{String.duplicate("\u00AD", 400_000)}</p>)
      named = ~s(<i aria-labelledby="#{String.duplicate("a ", 10)}"></i>)

      home =
        ~s(<!doctype html><html><head><meta charset="utf-8"><title>Home</title>) <>
          "<style>#{css}</style></head><body>" <>
          ~s(<a href="cart.html">Cart</a>#{text}#{named}) <>
          String.duplicate(deep, 140) <> "</body></html>"

      ctx = %{ctx | version: pages(ctx.run, ctx.work_item, "heavy", home)}
      listen(ctx)

      token = token(ctx, comments: true)
      conn = get(build_conn(), frame_path(ctx, token, "home.html"))
      assert conn.status == 200
      assert conn.resp_body == home
      assert_headers(conn)

      token = token(ctx, comments: true, areas: true)
      conn = get(build_conn(), frame_path(ctx, token, "home.html?at=1&y=1"))
      assert conn.resp_body == ArtifactMockupController.areas(home)

      assert_not_found(get(build_conn(), frame_path(ctx, token, "~3~home.html?1,2")))
      refute_received {:mockup_spot, _version, _spot}
    end

    test "a crash of the layer shows the screen without it, and is one line in the log", ctx do
      # A place that is no text, which no page signs.
      token = token(ctx, comments: true, pins: %{"home" => [{1, 1}]})

      log =
        capture_log(fn ->
          conn = get(build_conn(), frame_path(ctx, token, "home.html"))
          assert conn.status == 200
          assert conn.resp_body == @home
        end)

      assert log =~
               "the comment layer failed at a screen of the mockup #{ctx.version.public_id}: " <>
                 "FunctionClauseError"

      refute log =~ "Cart"
      assert length(String.split(log, "[error]")) == 2
    end

    test "a place that does not exist opens the screen at its top", ctx do
      token = token(ctx, comments: true)

      for query <- ["at=9&y=1", "at[]=1", "at=1&y=x", "at=0"] do
        conn = get(build_conn(), frame_path(ctx, token, "home.html?" <> query))
        assert conn.status == 200
        refute conn.resp_body =~ "scroll-margin-top:1"
      end
    end
  end

  test "shows the pins of the screen, on a page that takes comments or none", ctx do
    pins = %{"home" => [{1, "1"}, {3, "0"}], "cart" => [{2, "1"}]}

    for comments <- [true, false] do
      token = token(ctx, comments: comments, pins: pins)
      home = get(build_conn(), frame_path(ctx, token, "home.html"))
      assert_headers(home)
      assert home.resp_body =~ ">1</i>"
      assert home.resp_body =~ ">3</i>"
      refute home.resp_body =~ ">2</i>"
      assert get(build_conn(), frame_path(ctx, token, "cart.html")).resp_body =~ ">2</i>"
    end

    # With the clickable areas too.
    token = token(ctx, areas: true, pins: pins)
    page = get(build_conn(), frame_path(ctx, token, "home.html")).resp_body
    assert page =~ "q-clickable"
    assert page =~ ">1</i>"
  end

  test "opens an address of an element at it", ctx do
    conn = get(build_conn(), frame_path(ctx, token(ctx), "home.html?to=1&y=30&n=5"))
    assert conn.status == 303
    assert_headers(conn)
    assert [address] = get_resp_header(conn, "location")
    assert address =~ ~r/\Ahome\.html\?at=1&y=30&n=\d+#q-mk-at\z/

    conn = get(build_conn(), frame_path(ctx, token(ctx), "home.html?to=1&y=30&mode=comment"))
    assert [address] = get_resp_header(conn, "location")
    assert address =~ ~r/&mode=comment#q-mk-at\z/
  end

  # What `fun` returns, and the statements that change the database it ran.
  defp writes(fun) do
    test = self()
    handler = "writes-#{System.unique_integer()}"

    :telemetry.attach(
      handler,
      [:apiary, :repo, :query],
      fn _event, _measures, %{query: query}, _config ->
        if query =~ ~r/\A\s*(insert|update|delete|with)/i, do: send(test, {handler, query})
      end,
      nil
    )

    result = fun.()
    :telemetry.detach(handler)
    {result, collect(handler, [])}
  end

  defp collect(handler, queries) do
    receive do
      {^handler, query} -> collect(handler, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  describe "with workflow_model off" do
    @describetag with_features: Apiary.Features.all() -- [:workflow_model]

    test "the route is the router's not found, under the console's policy", ctx do
      conn = get(build_conn(), frame_path(ctx, token(ctx), "home.html"))
      assert conn.status == 404
      refute conn.resp_body =~ "Home"
      assert [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "frame-ancestors 'none'"
      refute policy =~ "sandbox"
    end
  end
end
