defmodule Mix.Tasks.Docs.All do
  @shortdoc "Builds the documentation once for each set of features it differs by"

  @moduledoc """
  Builds the documentation an instance serves at `/docs` as one tree per set of features
  the documentation differs by, all into the one image.

  A feature that is off is absent, and that includes the documentation: its guides, its
  modules and the passages about it are not in the pages, the sidebar or the search index
  of an instance without it. ExDoc's sidebar and search list every page, so hiding a file
  at request time is not enough; each tree is built without what it leaves out, and
  `ApiaryWeb.DocsController.dir/0` picks the one the instance's features cover.

      mix docs.all                          # every tree, under the docs `:output`
      mix docs.all --warnings-as-errors     # the check CI and `mix precommit` run

  `mix docs` is an alias of this task in `mix.exs`, so every way the documentation was
  built before builds all the trees now. The arguments go to ExDoc's `mix docs`, once per
  tree.

  ## What needs a feature

  - **An extra or a module**, in the `:features` of the docs configuration in `mix.exs`:
    `security: [extras: [...], modules: [...]]`, a module given by name or by a regex on
    it. The key `all` is every feature the documentation differs by
    (`Apiary.Features.documented/0`). The module reference, but for the tasks the guides
    name, is listed under `secrets`: the prose of a shared module mentions features too, and
    ExDoc reads it from the compiled docs, where no marker reaches, so every tree with
    `secrets` has that prose whole. A module of `factory` alone is listed under `factory`.
    An extra listed under no feature, such as the release notes, is in every tree.
  - **A module that declares its feature** with `use ApiaryWeb.Features`, without anything
    in `mix.exs`; one that declares several with `any:` is in a tree that has one of them.
  - **A passage of a guide**, between marker lines that stand alone:

        <!-- feature: security -->
        A paragraph about the policy.
        <!-- /feature -->

    `feature: a, b` needs both. Markers do not nest. The marker lines are removed from every
    tree, and the passage from each tree without the feature. The guides are copied with
    the markers resolved to `_build/<env>/docs/<tree>/` and ExDoc reads the copies.

  ## The trees

  A tree is named by its features in the order of `Apiary.Features.all/0`, joined with
  `+`, or `all` for every feature (`ApiaryWeb.DocsController.tree_name/1`), and holds what
  those features need. The trees are built over the features the documentation differs
  by (`Apiary.Features.documented/0`): a feature listed with `docs: false` names no tree
  and is in none, and an instance is served the same tree with it on or off. The core
  builds `observability` (nothing that needs a feature), `observability+security`,
  `observability+security+secrets`, which has the module reference without the modules of
  `factory` alone, and `all`, which has it whole; an edition's features add the trees
  between them. There is one tree for each different
  content an instance can be owed, so adding markers for a feature that had none adds the
  trees it needs and nothing else.
  A link from a guide into a page a tree leaves out is a warning, which
  `--warnings-as-errors` makes a failure: a passage that needs a feature and is not marked
  is found by the build.

  ## The guides for instance admins

  Each tree is built twice. The public tree, `<output>/<tree>`, leaves out the guides only
  instance admins read (`ApiaryWeb.DocsController.admin_guides/0`: the core's `install.md`,
  `github.md`, `webhook-proxy.md` and `hosting-checklist.md`, and an edition's), so its
  pages, sidebar and search never list them; a link to one from another guide becomes the
  link's words there (`unlink/2`). The admins' tree, `<output>/admin/<tree>`, has every
  guide, and `ApiaryWeb.DocsController.admin/2` serves it only to a signed-in instance
  admin. A guide is matched by its file name, wherever its path is, so an edition's
  `mix.exs` lists the core's guides by their paths in the core as before.

  ## Another application's modules

  ExDoc documents the project's application. `source_apps: [:app]` in the docs
  configuration adds the modules of those applications, the project's dependencies, to
  the same module reference, linked as the project's modules are and left out of a tree as
  theirs are: a project built on another documents both in one tree.
  """

  use Mix.Task

  @open ~r/^\s*<!--\s*feature:\s*(.*?)\s*-->\s*$/
  @close ~r/^\s*<!--\s*\/feature\s*-->\s*$/

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("compile", [])

    config = Mix.Project.config()
    {owned, docs} = Keyword.pop(docs(config), :features, [])
    {source_apps, docs} = Keyword.pop(docs, :source_apps, [])
    apps = [config[:app] | source_apps]
    output = Keyword.fetch!(docs, :output)
    sources = Path.join(Mix.Project.build_path(), "docs")

    extras = Enum.map(Keyword.get(docs, :extras, []), &extra_path/1)
    passages = Map.new(extras, &{&1, split!(File.read!(&1), &1)})
    extra_needs = extra_needs(owned)
    module_needs = module_needs(owned)
    admin_guides = ApiaryWeb.DocsController.admin_guides()

    needs =
      Map.values(extra_needs) ++
        Enum.map(module_needs, &elem(&1, 1)) ++
        for({_, segments} <- passages, {need, _} <- segments, need, do: need) ++
        declared_needs(apps)

    File.rm_rf!(output)
    File.rm_rf!(sources)

    builds =
      for tree <- trees(needs), audience <- [:public, :admin] do
        fn ->
          name = tree_dir(audience, ApiaryWeb.DocsController.tree_name(tree))
          Mix.shell().info("Documentation for #{name}")

          copies =
            for extra <- extras,
                covered?(Map.get(extra_needs, extra, []), tree),
                audience == :admin or not admin_guide?(extra, admin_guides),
                into: %{} do
              copy = Path.join([sources, name, extra])
              File.mkdir_p!(Path.dirname(copy))
              text = join(passages[extra], tree)

              File.write!(
                copy,
                if(audience == :admin, do: text, else: unlink(text, admin_guides))
              )

              {extra, copy}
            end

          tree_docs =
            docs
            |> Keyword.put(:output, Path.join(output, name))
            |> Keyword.update(:extras, [], &rename_extras(&1, copies))
            |> Keyword.update(:groups_for_extras, [], &rename_groups(&1, copies))
            |> Keyword.put(:filter_modules, filter_modules(docs, module_needs, tree))
            |> Keyword.update(
              :api_reference,
              false,
              &(&1 and any_module?(apps, module_needs, tree))
            )
            |> Keyword.put(:skip_code_autolink_to, skip_autolink(docs, module_needs, tree))

          # ExDoc's task with the tree's configuration in place of the project's.
          Mix.Tasks.Docs.run(args, Keyword.put(config, :docs, tree_docs), generator(source_apps))
        end
      end

    # The trees are built side by side, one for each scheduler. ExDoc keeps whether it
    # warned in one flag for the whole VM, which each build clears as it starts, so a tree
    # built beside others can lose its warning: with --warnings-as-errors the trees are
    # built one after another.
    if "--warnings-as-errors" in args do
      Enum.each(builds, & &1.())
    else
      builds |> Task.async_stream(& &1.(), timeout: :infinity) |> Stream.run()
    end

    :ok
  end

  # The public tree is at the root of the output; the admins' tree for the same features
  # under `admin/` (`ApiaryWeb.DocsController.admin_dir/1`).
  defp tree_dir(:public, name), do: name
  defp tree_dir(:admin, name), do: Path.join("admin", name)

  defp admin_guide?(extra, admin_guides), do: Path.basename(extra) in admin_guides

  @doc """
  The text of a guide for the public tree: each Markdown link to a guide for instance
  admins (`admin_guides`, by file name), with or without an anchor, replaced by the link's
  words, since the public tree has no such page.

      iex> Mix.Tasks.Docs.All.unlink(
      ...>   "See [Install and configure](install.md#mail) and [Nodes](nodes.md).",
      ...>   ["install.md"]
      ...> )
      "See Install and configure and [Nodes](nodes.md)."
  """
  @spec unlink(String.t(), [String.t()]) :: String.t()
  def unlink(text, admin_guides) do
    Regex.replace(~r/\[([^\]]+)\]\(([^)\s#]+)(#[^)\s]*)?\)/, text, fn link,
                                                                      words,
                                                                      target,
                                                                      _anchor ->
      if not String.contains?(target, ":") and Path.basename(target) in admin_guides,
        do: words,
        else: link
    end)
  end

  defp docs(config) do
    case config[:docs] do
      docs when is_function(docs, 0) -> docs.()
      docs when is_list(docs) -> docs
    end
  end

  defp extra_path({path, _opts}), do: to_string(path)
  defp extra_path(path), do: to_string(path)

  defp rename_extras(extras, copies) do
    for extra <- extras, Map.has_key?(copies, extra_path(extra)) do
      case extra do
        {path, opts} -> {copies[to_string(path)], opts}
        path -> copies[to_string(path)]
      end
    end
  end

  defp rename_groups(groups, copies) do
    for {group, entries} <- groups do
      {group, entries |> Enum.map(&rename_entry(&1, copies)) |> Enum.reject(&is_nil/1)}
    end
  end

  defp rename_entry(path, copies) when is_binary(path), do: copies[path]
  defp rename_entry(other, _copies), do: other

  ## What needs which features

  defp needs_of(:all), do: Apiary.Features.documented()
  defp needs_of(feature), do: [check!(feature)]

  defp extra_needs(owned) do
    for {key, owns} <- owned, extra <- Keyword.get(owns, :extras, []), into: %{} do
      {to_string(extra), needs_of(key)}
    end
  end

  defp module_needs(owned) do
    for {key, owns} <- owned, pattern <- Keyword.get(owns, :modules, []) do
      {pattern, needs_of(key)}
    end
  end

  # The modules that say which feature they belong to (`ApiaryWeb.Features`). A module of
  # several, with `any:`, differs by each of them.
  defp declared_needs(apps) do
    for module <- app_modules(apps),
        gate = ApiaryWeb.Features.gate(module),
        feature <- ApiaryWeb.Features.features(gate),
        do: [feature]
  end

  # The modules of the project's application and of the `:source_apps` it documents too.
  defp app_modules(apps) do
    for app <- apps,
        _ = Application.load(app),
        {:ok, modules} <- [:application.get_key(app, :modules)],
        module <- modules,
        do: module
  end

  # ExDoc's task documents the project's application; the `:source_apps` are added to the
  # beams it reads and to the applications whose modules it links as its own.
  defp generator([]), do: &ExDoc.generate/4

  defp generator(source_apps) do
    fn project, version, source_beams, options ->
      beams = source_beams ++ Enum.map(source_apps, &Application.app_dir(&1, "ebin"))
      options = Keyword.update(options, :apps, source_apps, &(&1 ++ source_apps))
      ExDoc.generate(project, version, beams, options)
    end
  end

  # What a module needs: every feature `mix.exs` lists it under, and the one it declares
  # (`ApiaryWeb.Features`) or, for one that declares several with `any:`, `{:any, features}`.
  defp needs_of_module(module, module_needs) do
    owned =
      for {pattern, needs} <- module_needs, matches?(pattern, module), need <- needs, do: need

    case ApiaryWeb.Features.gate(module) do
      nil -> owned
      gate -> [gate | owned]
    end
  end

  defp matches?(%Regex{} = regex, module), do: Regex.match?(regex, inspect(module))
  defp matches?(name, module), do: name == module

  defp filter_modules(docs, module_needs, tree) do
    filter =
      case Keyword.get(docs, :filter_modules) do
        nil -> fn _module, _metadata -> true end
        %Regex{} = regex -> fn module, _ -> Regex.match?(regex, inspect(module)) end
        fun when is_function(fun, 2) -> fun
      end

    fn module, metadata ->
      filter.(module, metadata) and covered?(needs_of_module(module, module_needs), tree)
    end
  end

  # A module the tree leaves out is still named, in backticks, in the docs of modules it
  # keeps. The name stays code and is not linked: a link would lead nowhere, and ExDoc
  # warns of each.
  defp skip_autolink(docs, module_needs, tree) do
    skip =
      case Keyword.get(docs, :skip_code_autolink_to) do
        nil -> fn _term -> false end
        terms when is_list(terms) -> &(&1 in terms)
        fun when is_function(fun, 1) -> fun
      end

    fn term -> skip.(term) or left_out?(term, module_needs, tree) end
  end

  # `mix apiary.rebuild` links to the task's module, as a module name does.
  defp left_out?("mix " <> task, module_needs, tree) do
    case Mix.Task.get(task |> String.split(" ") |> hd()) do
      nil -> false
      module -> not covered?(needs_of_module(module, module_needs), tree)
    end
  end

  defp left_out?(term, module_needs, tree) do
    case Regex.run(~r/^(?:[mtc]:)?([A-Z][\w.]*?)(?:\.[a-z_]\w*[?!]?\/\d+)?$/, term) do
      [_, name] ->
        module = Module.concat([name])

        Code.ensure_loaded?(module) and
          not covered?(needs_of_module(module, module_needs), tree)

      nil ->
        false
    end
  end

  defp covered?(needs, tree), do: Enum.all?(needs, &covers?(tree, &1))

  defp covers?(tree, {:any, features}), do: Enum.any?(features, &(&1 in tree))
  defp covers?(tree, feature), do: feature in tree

  # A tree that keeps no module has no module reference page either, rather than an empty one.
  defp any_module?(apps, module_needs, tree),
    do: Enum.any?(app_modules(apps), &covered?(needs_of_module(&1, module_needs), tree))

  defp check!(feature) do
    if feature in Apiary.Features.documented() do
      feature
    else
      Mix.raise(
        "docs: #{inspect(feature)} is not a feature the documentation differs by; they are " <>
          inspect(Apiary.Features.documented())
      )
    end
  end

  @doc """
  The trees to build for the given needs, each a list of features in the order of
  `Apiary.Features.all/0`: for every set of features an instance can be launched with,
  the features among `needs` it covers, plus `observability`, which every instance has,
  of the features the documentation differs by (`Apiary.Features.documented/0`). Sets
  that come to the same tree are built once.

      iex> Mix.Tasks.Docs.All.trees([[:security]])
      [[:observability], [:observability, :security]]
  """
  @spec trees([[Apiary.Features.feature()]]) :: [[Apiary.Features.feature()]]
  def trees(needs) do
    documented = Apiary.Features.documented()

    for instance <- subsets(Apiary.Features.all()),
        {:ok, ^instance} <- [Apiary.Features.parse(Enum.map_join(instance, ",", &to_string/1))],
        uniq: true do
      covered = for need <- needs, covered?(need, instance), feature <- need, do: feature
      Enum.filter(documented, &(&1 == :observability or &1 in covered))
    end
    |> Enum.sort_by(&length/1)
  end

  defp subsets([]), do: [[]]

  defp subsets([feature | rest]) do
    rest = subsets(rest)
    Enum.map(rest, &[feature | &1]) ++ rest
  end

  ## The markers

  @doc """
  Splits a guide into its passages: `{nil, lines}` for every tree, `{features, lines}` for
  a tree with all of `features`. `file` is for the error, which names the line.
  """
  @spec split!(String.t(), String.t()) :: [{[Apiary.Features.feature()] | nil, [String.t()]}]
  def split!(text, file) do
    {segments, open} =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce({[], nil}, fn {line, number}, {segments, open} ->
        cond do
          match = Regex.run(@open, line) ->
            if open, do: marker!(file, number, "a feature marker inside another")
            {segments, {features!(Enum.at(match, 1), file, number), [], number}}

          Regex.match?(@close, line) ->
            case open do
              nil -> marker!(file, number, "<!-- /feature --> without a marker to close")
              {features, lines, _} -> {[{features, Enum.reverse(lines)} | segments], nil}
            end

          open ->
            {features, lines, from} = open
            {segments, {features, [line | lines], from}}

          true ->
            {[{nil, [line]} | segments], nil}
        end
      end)

    case open do
      nil -> Enum.reverse(segments)
      {_, _, from} -> marker!(file, from, "a feature marker never closed")
    end
  end

  defp features!(list, file, number) do
    features = list |> String.split(",") |> Enum.map(&String.trim/1)
    known = Map.new(Apiary.Features.documented(), &{Atom.to_string(&1), &1})

    for feature <- features do
      Map.get(known, feature) ||
        marker!(file, number, "#{inspect(feature)} is not a feature the documentation differs by")
    end
  end

  defp marker!(file, line, message), do: Mix.raise("#{file}:#{line}: #{message}")

  @doc "The text of a split guide for a tree with `features`: the marker lines removed."
  @spec join([{[Apiary.Features.feature()] | nil, [String.t()]}], [Apiary.Features.feature()]) ::
          String.t()
  def join(segments, features) do
    segments
    |> Enum.flat_map(fn
      {nil, lines} -> lines
      {needs, lines} -> if covered?(needs, features), do: lines, else: []
    end)
    |> Enum.join("\n")
  end
end
