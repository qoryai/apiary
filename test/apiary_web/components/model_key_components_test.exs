defmodule ApiaryWeb.ModelKeyComponentsTest do
  # The device sign-in of a key takes its words from the provider's description: the
  # vendor, the product the person signs in with, and the setting that allows the sign-in.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Apiary.Kinds.Providers
  alias ApiaryWeb.ModelKeyComponents

  # The OpenAI subscription as another vendor would describe it: `product` and the
  # `oauth_device` `setting` as given, or left out for nil.
  defp describe_as!(product, setting) do
    providers =
      for provider <- Providers.list() do
        if provider.name == "openai-subscription" do
          apis =
            for api <- provider.apis do
              case api do
                %{"oauth_device" => device} when is_nil(setting) ->
                  %{api | "oauth_device" => Map.delete(device, "setting")}

                %{"oauth_device" => device} ->
                  %{api | "oauth_device" => Map.put(device, "setting", setting)}

                api ->
                  api
              end
            end

          %{provider | vendor: "Acme", product: product, apis: apis}
        else
          provider
        end
      end

    :ok = Providers.put_test_list(providers)
  end

  defp sign_in(state) do
    device = %{
      kind: "openai-subscription",
      state: state,
      pid: nil,
      ref: nil,
      user_code: nil,
      verification_url: nil,
      expires_at: nil,
      cause: nil
    }

    render_component(&ModelKeyComponents.sign_in_with_chatgpt/1, id: "sign-in", device: device)
  end

  test "names the description's vendor, product and setting" do
    describe_as!("Acme Chat", "Allow device sign-in")

    assert sign_in(:idle) =~ "Sign in with Acme Chat"
    assert sign_in(:idle) =~ "You enter a code on Acme&#39;s page"

    off = sign_in(:off)

    assert off =~
             ~r{Turn on <b[^>]*>Allow device sign-in</b> in Acme Chat&#39;s security settings}

    assert off =~ "Acme returned no code"
  end

  test "names the vendor for a description with no product, and no setting it has none of" do
    describe_as!(nil, nil)

    assert sign_in(:idle) =~ "Sign in with Acme"
    refute sign_in(:off) =~ "Turn on"
  end
end
