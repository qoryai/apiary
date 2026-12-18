defmodule ApiaryWeb.Gettext.InterpolationTest do
  use ExUnit.Case, async: true

  alias ApiaryWeb.Gettext.Interpolation
  alias Gettext.Interpolation.Default

  # A backend with translated plurals, the fixtures of test/support/gettext_fallback, so
  # the compiled interpolation is tested too.
  defmodule Translated do
    @moduledoc false
    use Gettext.Backend,
      otp_app: :apiary,
      priv: Path.expand("../../support/gettext_fallback", __DIR__),
      plural_forms: ApiaryWeb.Gettext.Plural,
      interpolation: ApiaryWeb.Gettext.Interpolation
  end

  test "a message without format_count reads as Gettext's default interpolation has it" do
    for {message, bindings} <- [
          {"should be at most %{count} byte(s)", %{count: 4096}},
          {"%{name} has %{count} runs", %{name: "Build", count: 1234}},
          {"No binding", %{count: 4096}},
          {"%{count} runs", %{count: 4096, format_count: false}}
        ] do
      assert Interpolation.runtime_interpolate(message, bindings) ==
               Default.runtime_interpolate(message, bindings)
    end

    assert Interpolation.runtime_interpolate("%{count} runs", %{count: 4096}) ==
             {:ok, "4096 runs"}
  end

  test "a missing binding is reported as before" do
    assert Interpolation.runtime_interpolate("Hello %{name}", %{format_count: true, count: 2}) ==
             {:missing_bindings, "Hello %{name}", [:name]}

    assert Interpolation.runtime_interpolate("Hello %{name}", %{}) ==
             Default.runtime_interpolate("Hello %{name}", %{})
  end

  test "with format_count, the count has the language's separators" do
    assert Interpolation.runtime_interpolate("should be at most %{count} byte(s)", %{
             count: 4096,
             format_count: true
           }) == {:ok, "should be at most 4,096 byte(s)"}

    assert Gettext.dngettext(
             ApiaryWeb.Gettext,
             "errors",
             "should be at most %{count} byte(s)",
             "should be at most %{count} byte(s)",
             4096,
             format_count: true
           ) ==
             "should be at most 4,096 byte(s)"
  end

  test "a translated plural is compiled with the same interpolation" do
    Gettext.with_locale(Translated, "de@software", fn ->
      assert Gettext.dngettext(Translated, "default", "%{count} target", "%{count} targets", 4096) ==
               "4096 Repositorys"

      assert Gettext.dngettext(Translated, "default", "%{count} target", "%{count} targets", 4096,
               format_count: true
             ) == "4,096 Repositorys"
    end)
  end
end
