defmodule QoryUI.Gettext do
  @moduledoc """
  The package's texts, in the domain `qory_ui`. They are English: the package has no
  catalogue, so a text is the same in each locale of the application.
  """
  use Gettext.Backend, otp_app: :qory_ui, default_domain: "qory_ui"
end
