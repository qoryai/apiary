defmodule ApiaryWeb.ContentSecurityPolicyTest do
  @moduledoc """
  The content security policy (`ApiaryWeb.ContentSecurityPolicy`) held to every page: each
  GET route of the core's router, its parameters filled from one owner's records, is
  requested as that owner and signed out, and the answer must carry the policy, exactly,
  with a fresh nonce; and its HTML, the dead render and a LiveView's connected one, must
  hold nothing the policy refuses: a script without the nonce or from elsewhere, an
  `on…=` attribute, a `javascript:` address, a `<base>`, a plug-in, a stylesheet, image,
  frame or form target on another origin. The storybook's stories and the development
  tools are among the routes (`config/test.exs` compiles them in test).

  A new route is covered as soon as its parameters are ones this test fills; a route with
  a parameter it does not know fails the test until it is filled here or skipped with a
  reason.

  What no test without a browser sees: a script or style a bundle creates while it runs
  (xterm.js's `<style>` elements, for which the policy allows inline styles), an `eval` in
  a bundle (none is there today; the bundles were checked when the policy was written),
  and a header a reverse proxy strips or replaces.
  """
  # Not async: the owner is the instance's admin, which hides the instance's organisation,
  # a row every test shares, inside this test's sandbox (`Apiary.EditionKit`).
  use ApiaryWeb.ConnCase, async: false

  # The storybook warns of its stylesheet, which a test checkout has not built.
  @moduletag :capture_log
  # The documentation is served from an empty directory of the test's own, built or not.
  @moduletag :tmp_dir
  @moduletag :feature_sets

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  import Apiary.AccessKeysFixtures
  import Apiary.AccountsFixtures, only: [extract_user_token: 1]
  import Apiary.ConnectionsFixtures
  import Apiary.DescriptionFixtures, only: [github_description: 0]
  import Apiary.NodesFixtures
  import Apiary.OrganisationsFixtures
  import Apiary.RunEventsFixtures

  alias Apiary.{AccessKeys, Accounts, Connections, Features, Integrations, Policy}
  alias Apiary.{Secrets, Variables}
  alias Apiary.Runs.Projector

  # Routes no request can load, each with the reason.
  @skipped %{
    "/dev/storybook/assets/*asset" =>
      "the storybook's static files are served before it; the route raises for the rest",
    "/integrations/:connection_id" =>
      "a redirect or a line of text, never a page: it leads a person of the connection's " <>
        "organisation to the integration's page, and raises not found for anyone else " <>
        "(`test/apiary_web/controllers/adapter_redirect_controller_test.exs` holds it)",
    "/work-items/:work_item_id" =>
      "a redirect, never a page: it leads a person who may read the work item to its " <>
        "page, and raises not found for anyone else " <>
        "(`test/apiary_web/controllers/work_item_redirect_controller_test.exs` tests it)",
    "/docs/admin" =>
      "for an instance admin alone (`test/apiary_web/controllers/docs_controller_test.exs` " <>
        "holds it)",
    "/docs/admin/*path" =>
      "for an instance admin alone (`test/apiary_web/controllers/docs_controller_test.exs` " <>
        "holds it)",
    "/:org/:workspace/work/:number/artifacts/:version_id/files/:filename" =>
      "a file of an artifact, never a page: served as an attachment under a sandbox " <>
        "policy instead of the console's " <>
        "(`test/apiary_web/controllers/artifact_file_controller_test.exs` holds it)",
    "/:org/:workspace/work/:number/artifacts/:version_id/mockup/:token/:page" =>
      "a screen of a mockup, never a page of the console: served for a frame under " <>
        "the frame's policy instead of the console's " <>
        "(`test/apiary_web/controllers/artifact_mockup_controller_test.exs` tests it)"
  }

  # Routes that answer 404 to anyone here, each with the reason.
  @not_found %{
    "/docs" => "the documentation's directory is the test's own, and empty",
    "/docs/*path" => "a path under /docs that has no file"
  }

  # The pages of the feature `factory`, not built yet: where the feature is on, each raises
  # not found as it mounts, which the endpoint renders as a path that does not exist and
  # a test's request raises again (`test/apiary_web/factory_shell_test.exs` holds them).
  @not_built "the page is not built yet: it raises not found as it mounts"

  @skipped Map.merge(
             @skipped,
             Map.new(
               [
                 "/instance/adapters/new/:entry",
                 "/:org/:workspace/backlog/:item_id"
               ],
               &{&1, @not_built}
             )
           )

  # The query a route's page needs to draw.
  @query %{"/dev/storybook/visual_tests" => "?start=a&end=z"}

  setup %{tmp_dir: tmp_dir} do
    Application.put_env(:apiary, :docs_root, tmp_dir)
    on_exit(fn -> Application.delete_env(:apiary, :docs_root) end)
    Apiary.EditionKit.hide_instance_organisation()
    # Organisations of many workspaces, so the organisation's gateways have pages.
    Apiary.Edition.put_test_stub(Apiary.EditionStubs.ManyWorkspaces)
    :ok
  end

  setup :register_and_log_in_user

  setup %{scope: scope, user: user} do
    {:ok, params: params(scope, user)}
  end

  test "every page carries the policy and holds nothing it refuses",
       %{conn: conn, params: params} do
    {covered, unknown} =
      for route <- routes(), reduce: {[], []} do
        {covered, unknown} ->
          case urls(route, params) do
            {:ok, urls} ->
              {[{route, urls} | covered], unknown}

            {:unknown, names} ->
              {covered, ["#{route.path} (#{Enum.join(names, ", ")})" | unknown]}
          end
      end

    assert unknown == [],
           "routes with parameters this test does not fill; fill them in params/2 and " <>
             "value/3, or skip the route with a reason:\n" <> Enum.join(unknown, "\n")

    answers =
      for {route, urls} <- covered,
          url <- urls,
          {who, asker} <- [{"the owner", conn}, {"signed out", build_conn()}] do
        check(route, url, who, asker)
      end

    problems = Enum.flat_map(answers, &elem(&1, 1))
    assert problems == [], "pages the policy would break:\n" <> Enum.join(problems, "\n")

    # A nonce is never used twice.
    nonces = Enum.map(answers, &elem(&1, 0))
    assert length(Enum.uniq(nonces)) == length(nonces)
    # The storybook's stories, the console's pages and the development tools were loaded.
    assert length(covered) > 100
  end

  test "a path the router does not know is answered under the policy", %{conn: conn} do
    conn = get(conn, "/no-such-page/at-all/here")
    assert conn.status == 404
    nonce = conn.assigns.csp_nonce
    assert get_resp_header(conn, "content-security-policy") == [policy(nonce, "/no-such")]
  end

  test "the markup check refuses a fetched link or an address on another origin" do
    origin = ApiaryWeb.Endpoint.struct_url()
    other_port = "#{origin.scheme}://#{origin.host}:#{origin.port + 1}"
    other_scheme = "#{if origin.scheme == "https", do: "http", else: "https"}://#{origin.host}"

    for markup <- [
          ~s(<link rel="alternate icon" href="https://cdn.example.com/a.svg">),
          ~s(<link rel="Shortcut Icon" href="https://cdn.example.com/a.ico">),
          ~s(<link rel="modulepreload" href="https://cdn.example.com/a.js">),
          ~s(<link rel="prefetch" href="//cdn.example.com/a.js">),
          ~s(<link rel="manifest" href="https://cdn.example.com/m.json">),
          ~s(<script src="#{other_port}/assets/app.js"></script>),
          ~s(<img src="#{other_scheme}/a.png">),
          ~s(<form action="https://shop.example.com/x"></form>)
        ] do
      assert [_violation] = violations(LazyHTML.from_fragment(markup), "n"), markup
    end

    for markup <- [
          ~s(<link rel="alternate icon" href="/favicon.svg">),
          ~s(<link rel="alternate" href="https://example.com/feed">),
          ~s(<script src="#{origin.scheme}://#{origin.host}:#{origin.port}/assets/app.js"></script>),
          ~s(<img src="data:image/png;base64,AA==">)
        ] do
      assert violations(LazyHTML.from_fragment(markup), "n") == [], markup
    end
  end

  test "the documentation's policy allows ExDoc's inline script by its hash" do
    hash =
      :sha256
      |> :crypto.hash(ExDoc.Formatter.HTML.Assets.inline_js_source())
      |> Base.encode64()

    assert ApiaryWeb.ContentSecurityPolicy.ex_doc_script() == "sha256-" <> hash

    conn = get(build_conn(), "/docs/quickstart.html")
    [header] = get_resp_header(conn, "content-security-policy")
    assert header == policy(conn.assigns.csp_nonce, "/docs/quickstart.html")
    assert header =~ "'sha256-#{hash}'"
  end

  # Requests `url` as `who`, and returns the answer's nonce and what is wrong with it.
  defp check(route, url, who, conn) do
    conn = get(conn, url)
    where = "#{url} (#{route.path}), #{who}"
    nonce = conn.assigns[:csp_nonce]

    assert is_binary(nonce), "#{where}: no nonce"
    assert byte_size(Base.decode64!(nonce)) >= 16, "#{where}: a nonce of under 128 bits"

    header =
      if get_resp_header(conn, "content-security-policy") == [policy(nonce, url)],
        do: [],
        else: [
          "#{where}: not the policy: #{inspect(get_resp_header(conn, "content-security-policy"))}"
        ]

    status = if who == "the owner", do: answered(route, conn, where), else: []

    page =
      if html?(conn) do
        dead = violations(LazyHTML.from_document(conn.resp_body), nonce)

        connected =
          if conn.status == 200 and live?(route), do: connected_violations(conn, nonce), else: []

        Enum.map(dead, &"#{where}: #{&1}") ++ Enum.map(connected, &"#{where}, connected: #{&1}")
      else
        []
      end

    {nonce, header ++ status ++ page}
  end

  # The owner reaches every page: one that is not found for them was not loaded, and the
  # test would pass without having looked at it.
  defp answered(route, conn, where) do
    expected =
      cond do
        Map.has_key?(@not_found, route.path) -> [404]
        not feature_on?(route) -> [404]
        true -> [200, 301, 302, 303, 401]
      end

    if conn.status in expected, do: [], else: ["#{where}: answered #{conn.status}"]
  end

  # A LiveView's connected render: what the socket sends after the page loaded.
  defp connected_violations(conn, nonce) do
    case live(conn, nil, on_error: [duplicate_id: :ignore]) do
      {:ok, view, _html} -> violations(LazyHTML.from_fragment(render(view)), nonce)
      {:error, {_redirect, _to}} -> []
    end
  end

  defp html?(conn) do
    case get_resp_header(conn, "content-type") do
      ["text/html" <> _] -> true
      _ -> false
    end
  end

  defp live?(%{metadata: %{phoenix_live_view: _}}), do: true
  defp live?(_route), do: false

  defp feature_on?(%{metadata: %{feature: feature}}), do: Features.on?(feature)

  defp feature_on?(%{metadata: %{phoenix_live_view: {module, _, _, _}}}), do: module_on?(module)
  defp feature_on?(%{plug: plug}), do: module_on?(plug)

  defp module_on?(module) do
    gate = ApiaryWeb.Features.gate(module)
    is_nil(gate) or ApiaryWeb.Features.on?(gate)
  end

  # The policy as it must read, written out here so that a change to it is a change to
  # this test too.
  defp policy(nonce, url) do
    script =
      if String.starts_with?(url, "/docs"),
        do:
          "script-src 'self' 'nonce-#{nonce}' '#{ApiaryWeb.ContentSecurityPolicy.ex_doc_script()}'",
        else: "script-src 'self' 'nonce-#{nonce}'"

    frames =
      if String.starts_with?(url, "/dev/") and
           not String.starts_with?(url, "/dev/storybook/assets"),
         do: "'self'",
         else: "'none'"

    "default-src 'self'; #{script}; style-src 'self' 'unsafe-inline'; img-src 'self' data:; " <>
      "font-src 'self'; connect-src 'self' #{socket_origin()}; object-src 'none'; " <>
      "base-uri 'self'; form-action 'self'; frame-ancestors #{frames}"
  end

  defp socket_origin do
    %URI{host: host, port: port} = ApiaryWeb.Endpoint.struct_url()
    "ws://#{host}:#{port}"
  end

  ## What a page may not hold

  @handler ~r/^on[a-z]+$/i
  # Attributes that hold an address the browser follows or loads.
  @addresses ~w(href src action formaction xlink:href data poster)

  # A link the browser fetches: by any of its `rel` tokens, in any case ("alternate icon",
  # "alternate stylesheet", "shortcut icon" among them).
  @fetched_rels ~w(stylesheet preload modulepreload prefetch icon manifest)

  # What in `html` the policy refuses, one line each.
  defp violations(%LazyHTML{} = html, nonce) do
    html
    |> LazyHTML.to_tree()
    |> Enum.flat_map(&violations_in(&1, nonce))
  end

  defp violations_in({tag, attrs, children}, nonce) do
    attrs = Map.new(attrs, fn {name, value} -> {String.downcase(name), value} end)

    own =
      element_violations(tag, attrs, nonce) ++
        for {name, value} <- attrs, Regex.match?(@handler, name), do: "#{tag}[#{name}=#{value}]"

    srcdoc =
      case attrs do
        %{"srcdoc" => doc} -> violations(LazyHTML.from_document(doc), nonce)
        _ -> []
      end

    own ++ srcdoc ++ Enum.flat_map(children, &violations_in(&1, nonce))
  end

  defp violations_in(_text_or_comment, _nonce), do: []

  defp element_violations(tag, attrs, nonce) do
    javascript =
      for name <- @addresses,
          value = attrs[name],
          value |> String.trim() |> String.downcase() |> String.starts_with?("javascript:"),
          do: "#{tag}[#{name}=#{value}]"

    javascript ++ tag_violations(tag, attrs, nonce)
  end

  defp tag_violations("script", %{"src" => src}, _nonce),
    do: if(own?(src), do: [], else: ["script[src=#{src}]"])

  defp tag_violations("script", attrs, nonce),
    do: if(attrs["nonce"] == nonce, do: [], else: ["an inline script without the nonce"])

  defp tag_violations("base", _attrs, _nonce), do: ["base"]
  defp tag_violations(tag, _attrs, _nonce) when tag in ~w(object embed applet), do: [tag]

  defp tag_violations("link", %{"href" => href} = attrs, _nonce) do
    rels = (attrs["rel"] || "") |> String.downcase() |> String.split()

    if own?(href) or not Enum.any?(rels, &(&1 in @fetched_rels)),
      do: [],
      else: ["link[href=#{href}]"]
  end

  defp tag_violations("img", %{"src" => src}, _nonce),
    do: if(own?(src) or String.starts_with?(src, "data:"), do: [], else: ["img[src=#{src}]"])

  defp tag_violations(tag, %{"src" => src}, _nonce)
       when tag in ~w(iframe frame source video audio track),
       do: if(own?(src), do: [], else: ["#{tag}[src=#{src}]"])

  defp tag_violations("form", %{"action" => action}, _nonce),
    do: if(own?(action), do: [], else: ["form[action=#{action}]"])

  defp tag_violations(_tag, _attrs, _nonce), do: []

  # An address on the page's own origin: a path, or a full address of the endpoint's
  # scheme, host and port (one without a scheme, `//host/…`, takes the page's).
  defp own?(address) do
    origin = ApiaryWeb.Endpoint.struct_url()

    case URI.parse(address) do
      %URI{scheme: nil, host: nil} ->
        true

      %URI{} = uri ->
        scheme = String.downcase(uri.scheme || origin.scheme)
        port = uri.port || URI.default_port(scheme)
        host = uri.host && String.downcase(uri.host)
        {scheme, host, port} == {origin.scheme, String.downcase(origin.host), origin.port}
    end
  end

  ## The routes and their parameters

  # Every route a GET reaches: GETs, and the forwards, which take every method.
  defp routes do
    for %{verb: verb} = route <- ApiaryWeb.Router.__routes__(),
        verb in [:get, :*],
        not Map.has_key?(@skipped, route.path),
        not hidden_tab?(route),
        do: route
  end

  # A target's Policy tab and its paths belong to the `security` feature, on a page of
  # `observability`: where `security` is off, the page raises not found as it mounts, which
  # the endpoint renders as a path that does not exist and a test's request raises again
  # (`test/apiary_web/live/target_live/show_test.exs` holds it).
  defp hidden_tab?(%{path: "/:org/:workspace/targets/:target_id/" <> _}),
    do: not Features.on?(:security)

  defp hidden_tab?(_route), do: false

  # The addresses of `route`, its parameters filled; `{:unknown, names}` for parameters
  # this test does not fill.
  defp urls(%{path: path}, params) do
    segments = String.split(path, "/", trim: true)

    filled =
      for segment <- segments do
        case segment do
          ":" <> name -> value(name, path, params)
          "*" <> name -> value(name, path, params)
          literal -> {:ok, [literal]}
        end
      end

    case for({:unknown, name} <- filled, do: name) do
      [] ->
        urls =
          Enum.reduce(filled, [""], fn {:ok, values}, acc ->
            for prefix <- acc, value <- values, do: prefix <> "/" <> value
          end)

        query = query(path, params)
        {:ok, Enum.map(urls, &(if(&1 == "", do: "/", else: &1) <> query))}

      names ->
        {:unknown, names}
    end
  end

  # The query of `path`: a chooser's opens the owner's grant in Work sources.
  defp query("/:org/:workspace/set-up/:step/choose", p),
    do: "?" <> URI.encode_query(grant: p.grant_id)

  defp query("/:org/:workspace/settings/choose", p),
    do: "?" <> URI.encode_query(step: "sources", grant: p.grant_id)

  # The sign-in that a connected application asks for.
  defp query("/oauth/authorize", p), do: "?" <> URI.encode_query(p.sign_in_request)

  defp query(path, _p), do: Map.get(@query, path, "")

  # A parameter's values: most mean one thing wherever they are; `:id`, `:token`,
  # `:target_id` and the globs by the route they are in.
  defp value(name, path, params) do
    case value_of(name, path, params) do
      nil -> {:unknown, name}
      values when is_list(values) -> {:ok, values}
      value -> {:ok, [to_string(value)]}
    end
  end

  defp value_of("org", _path, p), do: p.org
  defp value_of("workspace", _path, p), do: p.workspace
  defp value_of("workspace_id", _path, p), do: p.second_workspace_id
  # An organisation's gateway's pages, and its key's and code's.
  defp value_of("node_id", "/:org/gateways/" <> _, p), do: p.gateway_id
  defp value_of("key_id", "/:org/gateways/" <> _, p), do: p.gateway_key_id
  defp value_of("code_id", "/:org/gateways/" <> _, p), do: p.gateway_code_id
  # The instance's pool's pages, and its key's.
  defp value_of("node_id", "/instance/qory-pool-and-gateway/" <> _, p), do: p.instance_node_id
  defp value_of("key_id", "/instance/qory-pool-and-gateway/" <> _, p), do: p.instance_key_id
  defp value_of("node_id", _path, p), do: p.node_id
  # An adapter's key and waiting code, on its Access key tab.
  defp value_of("key_id", "/instance/adapters/" <> _, p), do: p.adapter_key_id
  defp value_of("code_id", "/instance/adapters/" <> _, p), do: p.adapter_code_id
  defp value_of("instance", _path, p), do: p.instance
  defp value_of("type", "/instance/workspace-types/" <> _, p), do: p.workspace_type
  defp value_of("key", "/instance/machine-types/" <> _, _p), do: "standard"
  defp value_of("application_id", "/instance/applications/" <> _, p), do: p.application_id
  # A workspace type's page, where a kind card leads.
  defp value_of("type", "/:org/workspaces/new/:type", p), do: p.workspace_type
  defp value_of("code_id", _path, p), do: p.code_id
  defp value_of("run_id", _path, p), do: p.run_id
  # The run API's file request: a version and a filename that no run has.
  defp value_of("version_id", "/v1/runs/" <> _, _p), do: "av_0000000000000000"
  defp value_of("filename", "/v1/runs/" <> _, _p), do: "screenshot.png"
  defp value_of("version_id", "/v1/work-items/" <> _, _p), do: "av_0000000000000000"
  defp value_of("filename", "/v1/work-items/" <> _, _p), do: "screenshot.png"
  defp value_of("work_item_id", "/v1/work-items/" <> _, _p), do: "wi_0000000000000000"
  defp value_of("connection_id", "/v1/connections/" <> _, _p), do: "ac_0000000000000000"
  defp value_of("version_id", _path, p), do: p.version_id
  defp value_of("type_id", "/:org/:workspace/settings/artifact-types/" <> _, p), do: p.type_id
  defp value_of("number", _path, p), do: p.work_item_number
  defp value_of("change_request_id", _path, p), do: p.change_request_id
  # The stage of the default process that runs Explore's workflow.
  defp value_of("stage_id", _path, _p), do: "st_r79kph11eg"
  defp value_of("n", _path, _p), do: 1
  defp value_of("adapter_id", _path, p), do: p.adapter_id
  defp value_of("provider_id", _path, p), do: p.provider_id
  defp value_of("release_id", _path, p), do: p.release_id
  # A model provider's key, by its row id, which `provider/1` gives.
  defp value_of("key_id", _path, p), do: p.key_id
  defp value_of("value_id", _path, p), do: p.value_id
  defp value_of("section", _path, _p), do: "runs"
  # Each step of a workspace's set-up; the chooser opens the owner's grant in Work sources.
  defp value_of("step", "/:org/:workspace/set-up/:step/choose", _p), do: "sources"
  # The Connect page of Work sources. Work sources and Destinations, the steps with a
  # Connect page, are steps of the feature `factory`: without it, no step has one.
  defp value_of("step", "/:org/:workspace/set-up/:step/connect", _p),
    do: if(Features.on?(:factory), do: "sources", else: [])

  # Name, the step every workspace has, whatever the features.
  defp value_of("step", "/:org/:workspace/set-up/:step", _p), do: "name"
  # A run's first step, whose output is plain text.
  defp value_of("step", "/:org/:workspace/runs/:run_id/steps/:step/output", _p), do: "1"

  defp value_of("path", "/docs/*path", _p), do: "no-such-page.html"
  defp value_of("page", "/dev/dashboard" <> _, _p), do: "home"
  defp value_of("node", "/dev/dashboard" <> _, _p), do: Atom.to_string(node())
  # The visual tests and the iframe draw component stories only.
  defp value_of("story", "/dev/storybook/iframe/" <> _, p), do: hd(p.component_stories)
  defp value_of("story", "/dev/storybook/visual_tests/" <> _, p), do: p.component_stories
  defp value_of("story", "/dev/storybook/" <> _, p), do: p.stories

  defp value_of("key_id", _path, p), do: p.key_id
  # The owner set the instance up: any code opens the page that says so.
  defp value_of("code", "/setup/:code", _p), do: "used-code"

  defp value_of("target_id", path, p) do
    cond do
      # A connection's list names a workspace, by its id.
      String.contains?(path, "/settings/integrations/") -> p.workspace_id
      String.contains?(path, "/policy/targets/") -> p.target_id
      # A target's page names it by its public id.
      String.contains?(path, "/targets/:target_id") -> p.target_public_id
      true -> nil
    end
  end

  defp value_of("token", path, p) do
    cond do
      String.starts_with?(path, "/users/log-in/") -> p.login_token
      String.starts_with?(path, "/users/settings/confirm-email/") -> p.login_token
      String.starts_with?(path, "/invitations/") -> p.invitation_token
      String.starts_with?(path, "/users/password/") -> p.password_token
      # Not the test link's: it leads to the page, and changes nothing.
      String.starts_with?(path, "/instance/mail/confirm/") -> p.login_token
      true -> nil
    end
  end

  defp value_of("rest", path, p) do
    cond do
      String.starts_with?(path, "/:org/members/") -> "invite"
      path == "/:org/:workspace/nodes/*rest" -> p.node_id
      path == "/instance/nodes/*rest" -> p.instance_node_id
      String.contains?(path, "/policy/targets/") -> "history"
      true -> nil
    end
  end

  defp value_of("id", path, p) do
    cond do
      String.contains?(path, "/settings/people/") -> p.membership_id
      String.ends_with?(path, "/settings/secrets/:id/change-value") -> p.single_secret_id
      String.contains?(path, "/settings/secrets/") -> p.secret_id
      String.ends_with?(path, "/settings/variables/:id/unlock") -> p.locked_variable_id
      String.contains?(path, "/settings/variables/") -> p.variable_id
      String.contains?(path, "/targets/:target_id/variables/") -> p.target_variable_id
      String.ends_with?(path, "/secrets/:id/change-value") -> p.target_single_secret_id
      String.contains?(path, "/targets/:target_id/secrets/") -> p.target_secret_id
      String.contains?(path, "/settings/integrations/definitions/") -> p.definition_id
      String.ends_with?(path, "/settings/integrations/:id/version") -> p.integration_id
      String.contains?(path, "/settings/integrations/") -> p.runtime_id
      String.ends_with?(path, "/policy/rules/:id/edit") -> p.rule_id
      true -> nil
    end
  end

  defp value_of(_name, _path, _p), do: nil

  # One owner's records, one of each kind a page is about, in the states the pages that
  # act on them open in.
  defp params(scope, user) do
    second = workspace_fixture(scope.organisation, "Platform")
    %{membership: membership} = member_fixture(scope, :member)

    node = node_fixture(scope)
    instance_fixture(node, instance_id: "i_1", name: "build-01.example.com")
    # Made in a browser by the owner, so that its variables' page (`…/generated`) renders
    # for them, as well as its Forager file and its revocation.
    %{access_key: key} = browser_key_fixture(scope, node)
    {:ok, code, _code} = AccessKeys.create_enrolment_code(scope, node, %{})

    gateway = organisation_gateway_fixture(scope)
    %{access_key: gateway_key} = browser_key_fixture(scope, gateway)
    {:ok, gateway_code, _code} = AccessKeys.create_enrolment_code(scope, gateway, %{})

    run = run_fixture(scope)
    events_fixture(run, record())
    {:ok, run} = Projector.project(run)

    target = target!(scope, "acme/storefront")
    %{token: invitation} = invitation_fixture(scope, %{"email" => "dana@example.com"})

    login_token =
      extract_user_token(fn url -> Accounts.deliver_login_instructions(user, url) end)

    # A password link's, as `Apiary.Accounts.build_password_link/3` stores it.
    {password_token, password_row} =
      Apiary.Accounts.UserToken.build_password_link_token(user, "password")

    Apiary.Repo.insert!(password_row)

    {stories, component_stories} = stories()

    # Instance settings › Applications: a connected application.
    application = Apiary.ConnectedApplicationsFixtures.application_fixture()

    base = %{
      org: scope.organisation.slug,
      workspace: scope.workspace.slug,
      second_workspace_id: second.id,
      membership_id: membership.id,
      node_id: node.public_id,
      gateway_id: gateway.public_id,
      gateway_key_id: gateway_key.key_id,
      gateway_code_id: gateway_code.id,
      instance: "i_1",
      # Instance settings › Workspace types: the software type's stages.
      workspace_type: "qory.software",
      application_id: application.id,
      sign_in_request: %{
        client_id: application.address,
        redirect_uri: application.return_address,
        response_type: "code",
        scope: "openid",
        state: "a state",
        nonce: "a nonce",
        code_challenge: Apiary.ConnectedApplicationsFixtures.sign_in_request().code_challenge,
        code_challenge_method: "S256"
      },
      key_id: key.key_id,
      code_id: code.id,
      run_id: run.public_id,
      target_id: target.id,
      workspace_id: scope.workspace.id,
      target_public_id: target.public_id,
      invitation_token: invitation,
      login_token: login_token,
      password_token: password_token,
      stories: stories,
      component_stories: component_stories
    }

    factory = factory_params(scope)

    base
    |> Map.merge(security_params(scope))
    |> Map.merge(factory)
    |> Map.merge(secrets_params(scope, target))
    |> Map.merge(workflow_params(scope, factory.work_item_number))
  end

  # A custom artifact type, and a version of an artifact on the work item, for their
  # pages, with the `workflow_model` feature. The version's file is kept in a store under
  # the system's temporary folder, set for the test and removed after it.
  defp workflow_params(scope, number) do
    if Features.on?(:workflow_model) do
      {:ok, type} =
        Apiary.Artifacts.create_type(scope, scope.workspace, %{
          "name" => "demo-findings",
          "base_view" => "document"
        })

      work_item = Apiary.WorkItems.get_by_number(scope, number)

      %{dispatch_run: run} =
        Apiary.WorkItemsFixtures.explore_run_fixture(work_item, state: :handed_over)

      dir =
        Path.join(
          System.tmp_dir!(),
          "apiary-csp-#{System.pid()}-#{System.unique_integer([:positive])}"
        )

      previous = Application.get_env(:apiary, :artifacts_dir)
      Application.put_env(:apiary, :artifacts_dir, dir)

      on_exit(fn ->
        Application.put_env(:apiary, :artifacts_dir, previous)
        File.rm_rf!(dir)
      end)

      {:ok, version} =
        Apiary.Artifacts.push({:run, run}, work_item, "walkthrough", [
          %{filename: "notes.md", binary: "# Notes\n\n```mermaid\nflowchart LR\n  A --> B\n```\n"}
        ])

      %{type_id: type.public_id, version_id: version.public_id}
    else
      %{type_id: "at_0000000000000000", version_id: "av_0000000000000000"}
    end
  end

  # The storybook's stories, and those of them that are a component's. The storybook is
  # compiled in the core's checkout alone (storybook_test.exs): an edition that runs this
  # test has neither the stories nor their routes.
  if Code.ensure_loaded?(ApiaryWeb.Storybook) do
    defp stories do
      stories =
        for entry <- ApiaryWeb.Storybook.leaves(), do: String.trim_leading(entry.path, "/")

      component_stories =
        for path <- stories,
            {:ok, story} = ApiaryWeb.Storybook.load_story(path),
            story.storybook_type() == :component,
            do: path

      {stories, component_stories}
    end
  else
    defp stories, do: {[], []}
  end

  # The records of the `factory` feature: an adapter with a key and a waiting code, so its
  # Access key tab and the pages that revoke them are there, a work item whose proposal
  # waits at Confirm, so its page draws every part and its edit page is there, a
  # connected adapter's grant, whose chooser opens, and a change request that can be
  # taken in; or
  # placeholders where the instance has not got it, whose pages answer as paths that do
  # not exist.
  defp factory_params(scope) do
    if Features.on?(:factory) do
      work_item = Apiary.WorkItemsFixtures.work_item_fixture(scope)
      Apiary.WorkItemsFixtures.explore_run_fixture(work_item, result: understood_result())

      admin = instance_admin_scope()
      adapter = adapter_fixture(%{name: "Acme tracker"})
      %{access_key: adapter_key} = enrolled_key_fixture(admin, adapter)
      {:ok, adapter_code, _code} = Apiary.Adapters.create_code(admin, adapter)

      # The instance's pool, with a key, for Instance settings › Qory Pool and Qory Gateway.
      pool = instance_pool_fixture(%{installed_as: "pool"})
      %{access_key: pool_key} = installed_key_fixture(pool)

      # A connected adapter's grant, for the chooser's pages.
      %{adapter: connected} = connectable_adapter_fixture()
      {connection, _nonce} = connection_fixture(scope, connected, :connected)
      grant_ref = listing_grant(connection)
      grant = Apiary.Repo.get_by!(Apiary.Adapters.Grant, grant_ref: grant_ref)

      tracker = Apiary.WorkItemsFixtures.ticket_connection_fixture(scope)

      collection =
        Apiary.WorkItemsFixtures.source_collection_fixture(scope, tracker, %{
          external_ref: "R_shop"
        })

      change_request =
        Apiary.DeliveryFixtures.seen_change_request_fixture(scope.organisation.id,
          adapter_id: tracker.adapter_id,
          collection: collection.external_ref,
          write_path: "fix"
        )

      provider = provider(scope)

      %{
        change_request_id: change_request.public_id,
        grant_id: grant.public_id,
        provider_id: provider.provider_id,
        key_id: provider.key_id,
        adapter_id: adapter.public_id,
        adapter_key_id: adapter_key.key_id,
        adapter_code_id: adapter_code.id,
        instance_node_id: pool.public_id,
        instance_key_id: pool_key.key_id,
        work_item_number: work_item.number
      }
    else
      %{
        change_request_id: "cr_0000000000000000",
        provider_id: "con_none",
        key_id: Ecto.UUID.generate(),
        adapter_id: "na_x",
        adapter_key_id: "x1",
        adapter_code_id: Ecto.UUID.generate(),
        instance_node_id: "np_x",
        instance_key_id: "x1",
        grant_id: "ag_0000000000000000",
        work_item_number: 1
      }
    end
  end

  # A model provider, for its page, which needs `secrets` too.
  defp provider(scope) do
    if Features.on?(:secrets) do
      {:ok, provider} =
        Connections.create_provider(scope, %{
          provider: hd(Apiary.Kinds.Providers.list()).name,
          keys: [%{value: "x"}]
        })

      key_id =
        Apiary.Repo.one!(
          from v in Apiary.Secrets.Value, where: v.secret_id == ^provider.secret_id, select: v.id
        )

      %{provider_id: provider.public_id, key_id: key_id}
    else
      %{provider_id: "con_none", key_id: Ecto.UUID.generate()}
    end
  end

  defp understood_result, do: Apiary.WorkItemsFixtures.understood_result()

  # The records of the `security` feature; placeholders where the instance has not got
  # it, whose pages answer as paths that do not exist.
  defp security_params(scope) do
    if Features.on?(:security) do
      {:ok, rule} = Policy.allow(scope, nil, %{host: "registry.example"})
      %{rule_id: rule.id}
    else
      %{rule_id: Ecto.UUID.generate()}
    end
  end

  # The records of the `secrets` feature, as `security_params/1` has the policy's.
  defp secrets_params(scope, target) do
    if Features.on?(:secrets) do
      {:ok, secret} =
        Secrets.create_secret(scope, %{name: "FORGE_TOKEN", value: "x", value_id: "main-app"})

      {:ok, _value} = Secrets.add_value(scope, secret, %{value_id: "bot-app", value: "y"})
      {:ok, single} = Secrets.create_secret(scope, %{name: "DEPLOY_TOKEN", value: "x"})

      {:ok, variable} =
        Variables.create_variable(scope, :workspace, %{name: "NODE_ENV", value: "production"})

      {:ok, locked} =
        Variables.create_variable(scope, :workspace, %{name: "LOG_LEVEL", value: "info"})

      {:ok, _locked} = Variables.lock_variable(scope, locked)

      {:ok, target_variable} =
        Variables.create_variable(scope, target, %{name: "SITE_URL", value: "https://example.com"})

      {:ok, target_secret} =
        Secrets.create_secret(
          scope,
          %{name: "SITE_TOKEN", value: "x", value_id: "main-app"},
          target
        )

      {:ok, _value} = Secrets.add_value(scope, target_secret, %{value_id: "bot-app", value: "y"})
      {:ok, target_single} = Secrets.create_secret(scope, %{name: "SITE_KEY", value: "x"}, target)

      {:ok, definition} =
        Connections.create_service_definition(scope, %{
          "version" => 1,
          "key" => "status-api",
          "title" => "Status API",
          "hosts" => ["status.example.com"],
          "auth" => %{"scheme" => "bearer", "secret" => "key"},
          "declares" => [%{"id" => "key", "title" => "API key", "name" => "STATUS_API_KEY"}]
        })

      {:ok, runtime} =
        Connections.create_runtime(scope, %{
          runtime: "claude",
          applies_to: "selected",
          workspace_ids: [scope.workspace.id]
        })

      release = ready_release!(scope, github_description())
      {:ok, integration} = Connections.create_integration(scope, release.id, %{})

      {:ok, requested} =
        Integrations.request_release(scope, %{
          source: "codeberg.org/acme/shop-hooks",
          version: "1.4.0"
        })

      %{
        secret_id: secret.public_id,
        single_secret_id: single.public_id,
        value_id: "bot-app",
        variable_id: variable.id,
        locked_variable_id: locked.id,
        target_variable_id: target_variable.id,
        target_secret_id: target_secret.public_id,
        target_single_secret_id: target_single.public_id,
        definition_id: definition.public_id,
        runtime_id: runtime.public_id,
        integration_id: integration.public_id,
        release_id: requested.id
      }
    else
      %{
        secret_id: "sec_none",
        single_secret_id: "sec_none",
        value_id: "none",
        variable_id: Ecto.UUID.generate(),
        locked_variable_id: Ecto.UUID.generate(),
        target_variable_id: Ecto.UUID.generate(),
        target_secret_id: "sec_none",
        target_single_secret_id: "sec_none",
        definition_id: "svc_none",
        runtime_id: "con_none",
        integration_id: "con_none",
        release_id: Ecto.UUID.generate()
      }
    end
  end
end
