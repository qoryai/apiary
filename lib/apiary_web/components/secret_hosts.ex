defmodule ApiaryWeb.SecretHosts do
  @moduledoc """
  The hosts part of the secret form, at every level: the organisation's page, a
  workspace's Secrets page and a target's (`Apiary.Secrets.PackageSource`). With hosts, the
  run's gateway sets the secret's one value on requests to them, and the run's sessions
  get a placeholder of the secret's name; without, a run's sessions get the value under
  the secret's name (`run_secrets`).

  The part is Hosts, then, once Hosts has text, Paths, Sign-in with User name or Header
  name as the sign-in takes it, and Reads only. The browser alone shows and hides them,
  with no event: Hosts has a placeholder of one space, so `:placeholder-shown` says it is
  empty, and the `group-has-*` classes read it, by a class with no `_`, which Tailwind
  would read as a space, and the chosen sign-in. A field out of
  sight is sent all the same, and the page reads the part only when Hosts has a line
  (`attrs/1`). Shown with the features `factory` and `secrets`.
  """
  use ApiaryWeb, :html

  alias Apiary.Secrets.PackageSource

  attr :hosts, :map, required: true, doc: "the part's fields as the person left them (`fields/1`)"
  attr :errors, :map, required: true, doc: "the messages of a refused save, by field"

  def hosts_part(assigns) do
    ~H"""
    <div id="secret-hosts" class="group/hosts grid gap-4">
      <.input
        type="textarea"
        id="secret_hosts"
        name="secret[hosts]"
        value={@hosts.hosts}
        label={gettext("Hosts")}
        optional
        hint={gettext("One host per line, such as api.example.com. At most 16.")}
        errors={Map.get(@errors, :package_source, []) ++ Map.get(@errors, :hosts, [])}
        rows="3"
        placeholder=" "
        autocomplete="off"
        spellcheck="false"
        class="secret-hosts-lines font-mono"
      />
      <div
        id="secret-hosts-fields"
        class="grid gap-4 group-has-[.secret-hosts-lines:placeholder-shown]/hosts:hidden"
      >
        <.input
          type="textarea"
          id="secret_paths"
          name="secret[paths]"
          value={@hosts.paths}
          label={gettext("Paths")}
          optional
          errors={Map.get(@errors, :paths, [])}
          rows="3"
          autocomplete="off"
          spellcheck="false"
          class="font-mono"
        />
        <.input
          type="select"
          id="secret_scheme"
          name="secret[scheme]"
          value={@hosts.scheme}
          label={gettext("Sign-in")}
          options={[
            [key: gettext("Bearer token"), value: "bearer"],
            [key: gettext("User name and password"), value: "basic", class: "sign-in-basic"],
            [key: gettext("Header"), value: "header", class: "sign-in-header"]
          ]}
          errors={Map.get(@errors, :scheme, [])}
        />
        <div
          id="secret-hosts-username"
          class="hidden group-has-[.sign-in-basic:checked]/hosts:block"
        >
          <.input
            id="secret_username"
            name="secret[username]"
            value={@hosts.username}
            label={gettext("User name")}
            errors={Map.get(@errors, :username, [])}
            autocomplete="off"
            spellcheck="false"
            class="font-mono"
          />
        </div>
        <div id="secret-hosts-header" class="hidden group-has-[.sign-in-header:checked]/hosts:block">
          <.input
            id="secret_header"
            name="secret[header]"
            value={@hosts.header}
            label={gettext("Header name")}
            hint={gettext("Such as X-Api-Key.")}
            errors={Map.get(@errors, :header, [])}
            autocomplete="off"
            spellcheck="false"
            class="font-mono"
          />
        </div>
        <.input
          type="checkbox"
          id="secret_reads_only"
          name="secret[reads_only]"
          checked={@hosts.reads_only}
          label={gettext("Reads only")}
          errors={Map.get(@errors, :reads_only, [])}
        />
      </div>
    </div>
    """
  end

  @doc """
  attrs/1 is the part's fields of the form's `params` as `Apiary.Secrets` takes a
  secret's hosts: the hosts and the paths one per line, nil where Hosts has no line.
  """
  @spec attrs(map) :: map | nil
  def attrs(params) do
    case lines(params["hosts"]) do
      [] ->
        nil

      hosts ->
        %{
          "hosts" => hosts,
          "paths" => lines(params["paths"]),
          "scheme" => params["scheme"],
          "username" => params["username"],
          "header" => params["header"],
          "reads_only" => params["reads_only"] == "true"
        }
    end
  end

  defp lines(text) when is_binary(text), do: String.split(text, ["\r\n", "\n", "\r"], trim: true)
  defp lines(_text), do: []

  @doc """
  fields/1 is the part as the form shows it: of a secret's hosts, or empty, with the first
  sign-in chosen.
  """
  @spec fields(PackageSource.t() | nil) :: map
  def fields(%PackageSource{} = source) do
    %{
      hosts: Enum.join(source.hosts, "\n"),
      paths: Enum.join(source.paths || [], "\n"),
      scheme: Atom.to_string(source.scheme),
      username: source.username || "",
      header: source.header || "",
      reads_only: source.reads_only
    }
  end

  def fields(_none),
    do: %{hosts: "", paths: "", scheme: "bearer", username: "", header: "", reads_only: false}

  @doc """
  refused/2 is the part after a refused save, as the person left it, none of it a secret,
  and the messages of `changeset` under their fields: `{fields, errors}`.
  """
  @spec refused(map, Ecto.Changeset.t()) :: {map, map}
  def refused(params, %Ecto.Changeset{} = changeset) do
    text = fn name -> if is_binary(params[name]), do: params[name], else: "" end

    {%{
       hosts: text.("hosts"),
       paths: text.("paths"),
       scheme: if(params["scheme"] in ~w(basic header), do: params["scheme"], else: "bearer"),
       username: text.("username"),
       header: text.("header"),
       reads_only: params["reads_only"] == "true"
     },
     Map.new(
       [:package_source | PackageSource.fields()],
       &{&1, translate_errors(changeset.errors, &1)}
     )}
  end
end
