defmodule QoryUI.Field do
  @moduledoc """
  The label, hint and errors of `QoryUI.Form.input/1`, for a field an application draws
  itself. Import it in the module that draws the field, not in the helpers of every page:
  `label`, `hint` and `error` are names a page's module may use too.
  """
  use Phoenix.Component
  use Gettext, backend: QoryUI.Gettext

  import QoryUI.Core

  @doc "A field's label; with `optional`, it says so after the words."
  attr :for, :string, default: nil
  attr :optional, :boolean, default: false
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <label for={@for} class="text-[13px]/[18px] font-medium">
      {render_slot(@inner_block)}
      <span :if={@optional} class="font-normal text-faint">{gettext("(optional)")}</span>
    </label>
    """
  end

  @doc "The muted line under a field, which its `aria-describedby` names by `id`."
  attr :id, :string, default: nil
  slot :inner_block, required: true

  def hint(assigns) do
    ~H"""
    <p id={@id} class="text-[12.5px]/[18px] text-muted">{render_slot(@inner_block)}</p>
    """
  end

  @doc "One error of a field, with an icon, under it."
  attr :id, :string, default: nil
  slot :inner_block, required: true

  def error(assigns) do
    ~H"""
    <p id={@id} class="flex items-center gap-1.5 text-[12.5px]/[18px] text-error">
      <.icon name="hero-exclamation-circle-micro" class="size-4 flex-none" />
      {render_slot(@inner_block)}
    </p>
    """
  end
end
