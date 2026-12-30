defmodule ApiaryWeb.ActivityConnectionSecretsTest do
  # The Activity lines of the keys of a connection, stored, sent and deleted, and of an
  # integration uninstalled: their labels, offered in the filter, and their sentences,
  # which name the integration and no value.
  use Apiary.DataCase, async: true

  import Apiary.OrganisationsFixtures

  alias Apiary.Audit.Entry
  alias ApiaryWeb.Activity.Describer
  alias ApiaryWeb.Activity.Describer.Core

  @details %{
    "integration" => "Webshop",
    "public_id" => "na_0123456789abcdef",
    "connection_id" => "ac_0123456789abcdef",
    "names" => ["api-key"]
  }

  for {action, label, sentence} <- [
        {:"adapter.connection_secrets_set", "Integration keys stored",
         "Stored the keys of Webshop"},
        {:"adapter.connection_secrets_seal", "Integration keys sent",
         "Sent an adapter the keys of an organisation, sealed to its access key"},
        {:"adapter.connection_secrets_delete", "Integration keys deleted",
         "Deleted the keys of Webshop"},
        {:"adapter.uninstall", "Integration uninstalled", "Uninstalled Webshop"}
      ] do
    test "#{action}" do
      %{scope: scope} = sign_up_fixture()
      action = unquote(action)
      entry = %Entry{action: "#{action}", actor_kind: :access_key, details: @details}

      assert Core.label(action) == unquote(label)
      assert Core.offered?(scope, action)

      assert Enum.find_value(Describer.describers(), & &1.sentence(action, entry, %{})) ==
               unquote(sentence)
    end
  end
end
