defmodule ApiaryWeb.DocsControllerTest do
  # Not async: it points the application at a documentation directory of its own.
  use ApiaryWeb.ConnCase, async: false

  import Phoenix.LiveViewTest, only: [live: 2]

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    Application.put_env(:apiary, :docs_root, tmp_dir)
    on_exit(fn -> Application.delete_env(:apiary, :docs_root) end)
    :ok
  end

  # A tree per set of features, as `mix docs` builds them, each page saying which it is.
  # The security tree is `observability+security`: every feature is more, the core's
  # `secrets` among them.
  @every "all"

  defp security_tree, do: ApiaryWeb.DocsController.tree_name([:observability, :security])

  # The features listed with `docs: false`: the documentation does not differ by them.
  @undocumented Apiary.Features.all() -- Apiary.Features.documented()
  defp trees, do: Enum.uniq(["observability", security_tree(), @every])

  defp build(tmp_dir, trees) do
    for tree <- trees do
      File.mkdir_p!(Path.join(tmp_dir, tree))
      File.write!(Path.join([tmp_dir, tree, "index.html"]), "<html><body>#{tree}</body></html>")
    end

    :ok
  end

  describe "when the documentation is built" do
    setup %{tmp_dir: tmp_dir}, do: build(tmp_dir, trees())

    test "/docs goes to its first page, signed in or not", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/docs")) == "/docs/index.html"
    end

    test "a page that does not exist is not found", %{conn: conn} do
      conn = get(conn, "/docs/no-such-page.html")
      assert html_response(conn, 404) =~ "Not Found"
    end

    @tag with_features: Apiary.Features.all()
    test "an instance with every feature is served the tree of every feature", %{conn: conn} do
      assert served(conn, "/docs/index.html") == @every
    end

    @tag with_features: [:observability, :security]
    test "an instance with security is served the security tree", %{conn: conn} do
      assert served(conn, "/docs/index.html") == security_tree()
    end

    # Every feature the documentation differs by, without the ones it does not differ by.
    @tag with_features: Apiary.Features.documented()
    test "a feature the documentation does not differ by, off, leaves the tree of every feature",
         %{conn: conn} do
      assert served(conn, "/docs/index.html") == @every
    end

    # The features the documentation does not differ by that need no more than security:
    # `factory` is left out, as it needs `secrets`, which the documentation differs by.
    @tag with_features: Apiary.Features.closed([:observability, :security | @undocumented])
    test "a feature the documentation does not differ by, on, adds no tree", %{conn: conn} do
      assert Enum.any?(@undocumented, &Apiary.Features.on?/1)
      assert served(conn, "/docs/index.html") == security_tree()
    end

    @tag with_features: [:observability]
    test "an instance without security is served the tree without it", %{conn: conn} do
      assert served(conn, "/docs/index.html") == "observability"
    end

    # Every feature but security, and what needs it, whichever the edition adds: of the
    # trees built, only observability's is among them.
    @tag with_features: Apiary.Features.closed(Apiary.Features.all() -- [:security])
    test "the tree is the richest the instance's features cover", %{conn: conn} do
      assert served(conn, "/docs/index.html") == "observability"
    end

    @tag with_features: [:observability]
    test "another tree is not reachable by its directory", %{conn: conn} do
      conn = get(conn, "/docs/#{security_tree()}/index.html")
      assert html_response(conn, 404) =~ "Not Found"
    end
  end

  describe "when only some trees are built" do
    # Every tree but the one of every feature.
    setup %{tmp_dir: tmp_dir} do
      some = trees() -- [@every]
      build(tmp_dir, some)
      %{richest: List.last(some)}
    end

    @tag with_features: Apiary.Features.all()
    test "every feature is served the richest tree there is", %{conn: conn, richest: richest} do
      assert served(conn, "/docs/index.html") == richest
    end
  end

  describe "when it is not" do
    test "/docs says so, and how to build it", %{conn: conn} do
      html = conn |> get(~p"/docs") |> html_response(404)
      assert html =~ "The documentation is not built"

      doc = LazyHTML.from_document(html)
      words = &(doc |> LazyHTML.query(&1) |> LazyHTML.text() |> String.split() |> Enum.join(" "))

      assert words.("#docs-not-built-run") ==
               "A release image builds it and serves it here. In a checkout, run:"

      assert words.("#docs-not-built-command-text") == "mix docs"

      assert doc
             |> LazyHTML.query("#docs-not-built-command-copy")
             |> LazyHTML.attribute("data-copy") ==
               ["mix docs"]

      assert words.("#docs-not-built-reload") ==
               "Then reload this page. The guides are also in the guides directory of the repository, as Markdown."
    end

    test "so does every path below it", %{conn: conn} do
      html = conn |> get("/docs/no-such-page.html") |> html_response(404)
      assert html =~ "The documentation is not built"
    end

    @tag :feature_sets
    test "/docs/admin leads an instance admin to /docs, which says so", %{conn: conn} do
      {conn, _scope} = admin_conn(conn)
      assert redirected_to(get(conn, "/docs/admin")) == "/docs"

      html = conn |> get(~p"/docs") |> html_response(404)
      assert html =~ "The documentation is not built"
    end

    @tag with_features: [:observability]
    test "so does a tree built for other features only", %{conn: conn, tmp_dir: tmp_dir} do
      build(tmp_dir, [security_tree()])
      html = conn |> get(~p"/docs") |> html_response(404)
      assert html =~ "The documentation is not built"
    end
  end

  describe "the built documentation in the application" do
    # Under priv/static/docs itself, where `mix docs` builds: a tree is never served by
    # the endpoint's static files at its own path, only through /docs for the instance.
    setup do
      Application.delete_env(:apiary, :docs_root)
      dir = Application.app_dir(:apiary, "priv/static/docs/#{security_tree()}")
      name = "served-in-test-#{System.unique_integer([:positive])}.html"
      created? = not File.dir?(dir)
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, name), "<html><body>served</body></html>")

      on_exit(fn ->
        File.rm(Path.join(dir, name))
        if created?, do: File.rm_rf(dir)
      end)

      %{name: name}
    end

    @tag with_features: [:observability, :security]
    test "is served under /docs from the instance's tree", %{conn: conn, name: name} do
      conn = get(conn, "/docs/#{name}")
      assert conn.status == 200
      assert conn.resp_body =~ "served"
      assert get_resp_header(conn, "content-type") == ["text/html"]
    end

    @tag with_features: [:observability]
    test "is not served to an instance without the tree's features", %{conn: conn, name: name} do
      assert conn |> get("/docs/#{name}") |> html_response(404)
      assert conn |> get("/docs/#{security_tree()}/#{name}") |> html_response(404)
    end
  end

  describe "the guides for instance admins" do
    @describetag :feature_sets

    # A public tree and an admins' tree for the instance's features, as `mix docs` builds
    # them: the admins' tree alone has install.html.
    setup %{tmp_dir: tmp_dir} do
      tree = ApiaryWeb.DocsController.tree_name(Apiary.Features.enabled())

      for {dir, pages} <- [
            {Path.join(tmp_dir, tree), ["index.html", "quickstart.html"]},
            {Path.join([tmp_dir, "admin", tree]),
             ["index.html", "quickstart.html", "install.html"]}
          ],
          page <- pages do
        File.mkdir_p!(dir)

        File.write!(
          Path.join(dir, page),
          "<html><body>#{Path.relative_to(dir, tmp_dir)}/#{page}</body></html>"
        )
      end

      %{tree: tree}
    end

    defp admin_conn(conn) do
      Apiary.EditionKit.hide_instance_organisation()
      %{conn: conn, scope: scope} = register_and_log_in_user(%{conn: conn})
      assert Apiary.Access.instance_admin?(scope)
      {conn, scope}
    end

    test "are the core's four and the edition's, which extends and never replaces them" do
      assert ApiaryWeb.DocsController.admin_guides() ==
               ["install.md", "github.md", "webhook-proxy.md", "hosting-checklist.md", "admin.md"]

      :ok = Apiary.Edition.put_test_stub(Apiary.EditionStubs.AdminGuide)

      assert ApiaryWeb.DocsController.admin_guides() ==
               ["install.md", "github.md", "webhook-proxy.md", "hosting-checklist.md", "admin.md"]
    end

    test "an instance admin is led to the admins' tree and served its guides, privately",
         %{conn: conn, tree: tree} do
      {conn, _scope} = admin_conn(conn)

      assert redirected_to(get(conn, ~p"/docs")) == "/docs/admin/index.html"
      assert redirected_to(get(conn, "/docs/admin")) == "/docs/admin/index.html"

      served = get(conn, "/docs/admin/install.html")
      assert response(served, 200) =~ "admin/#{tree}/install.html"
      assert get_resp_header(served, "content-type") == ["text/html"]
      assert get_resp_header(served, "cache-control") == ["private"]

      assert conn |> get("/docs/admin/quickstart.html") |> response(200) =~ "quickstart.html"
      assert conn |> get("/docs/admin/no-such-page.html") |> html_response(404) =~ "Not Found"
    end

    test "the public tree has no admin guide, for an instance admin either", %{conn: conn} do
      {conn, _scope} = admin_conn(conn)
      assert conn |> get("/docs/install.html") |> html_response(404) =~ "Not Found"
    end

    test "a member of the instance's organisation is not found there, and led to the public tree",
         %{conn: conn} do
      {_admin_conn, scope} = admin_conn(conn)
      member = Apiary.OrganisationsFixtures.member_fixture(scope)
      refute Apiary.Access.instance_admin?(member.scope)
      conn = log_in_user(build_conn(), member.user)

      assert redirected_to(get(conn, ~p"/docs")) == "/docs/index.html"
      assert conn |> get("/docs/admin") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/admin/install.html") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/admin/index.html") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/install.html") |> html_response(404) =~ "Not Found"
    end

    test "the owner of another organisation is not found there", %{conn: conn} do
      %{conn: conn, scope: scope} = register_and_log_in_user(%{conn: conn})
      refute Apiary.Access.instance_admin?(scope)

      assert conn |> get("/docs/admin/install.html") |> html_response(404) =~ "Not Found"
    end

    test "the 404 there is the usual page, as for any path under /docs", %{conn: conn} do
      public = conn |> get("/docs/install.html") |> html_response(404)
      admin = conn |> get("/docs/admin/install.html") |> html_response(404)
      title = &Regex.run(~r{<title[^>]*>(.*?)</title>}s, &1, capture: :all_but_first)

      assert [_title] = title.(admin)
      assert title.(admin) == title.(public)
      assert admin =~ ~s(<link) and admin =~ "Not Found"
    end

    test "a visitor who is not signed in is not found there", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/docs")) == "/docs/index.html"
      assert conn |> get("/docs/admin") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/admin/install.html") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/install.html") |> html_response(404) =~ "Not Found"
      assert conn |> get("/docs/quickstart.html") |> response(200) =~ "quickstart.html"
    end
  end

  describe "the guides for instance admins, with only the public tree built" do
    setup %{tmp_dir: tmp_dir}, do: build(tmp_dir, trees())

    test "an instance admin is led to the public tree", %{conn: conn} do
      Apiary.EditionKit.hide_instance_organisation()
      %{conn: conn} = register_and_log_in_user(%{conn: conn})
      assert redirected_to(get(conn, ~p"/docs")) == "/docs/index.html"
    end
  end

  describe "tree_name/1" do
    test "names a tree by the features the documentation differs by alone" do
      assert Apiary.Features.documented() != Apiary.Features.all()
      assert ApiaryWeb.DocsController.tree_name(Apiary.Features.all()) == @every
      assert ApiaryWeb.DocsController.tree_name(Apiary.Features.documented()) == @every

      for features <- [[:observability], [:observability, :security]] do
        assert ApiaryWeb.DocsController.tree_name(features ++ @undocumented) ==
                 ApiaryWeb.DocsController.tree_name(features)
      end

      assert security_tree() == "observability+security"
    end
  end

  defp served(conn, path) do
    body = conn |> get(path) |> response(200)
    [_, tree] = Regex.run(~r{<body>(.*)</body>}, body)
    tree
  end

  test "the user menu links to it", %{conn: conn} do
    %{conn: conn, scope: scope} = register_and_log_in_user(%{conn: conn})
    {:ok, _lv, html} = live(conn, ~p"/#{scope.organisation}/#{scope.workspace}/settings")
    assert html =~ ~s(href="/docs")
  end
end
