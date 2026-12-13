defmodule EhosDesign.Browser.TextLive do
  @moduledoc false
  # Badges and a card's head as a host lays them out, on the layer as it ships, so that a test
  # can measure them: a badge inside lines of text at two sizes, a badge alone, and a card's head
  # whose sentence is too long for one line. The text around a badge is laid out as the formatter
  # writes it, with a space on each side.

  use Phoenix.LiveView

  import EhosDesign.Components

  @impl true
  def render(assigns) do
    ~H"""
    <p
      :for={size <- [13, 14]}
      id={"line-#{size}"}
      style={"font-size: #{size}px; line-height: 1.6; color: var(--text-secondary)"}
    >
      <span id={"before-#{size}"}>The order is</span>
      <.badge id={"inline-#{size}"} variant={:live} inline>Paid</.badge>
      <span id={"after-#{size}"}>since Monday</span><span
        id={"baseline-#{size}"}
        style="display: inline-block; width: 0; height: 0"
      ></span>
    </p>
    <table>
      <tbody>
        <tr>
          <td>
            <.badge id="alone">Version 1.1</.badge>
          </td>
        </tr>
      </tbody>
    </table>
    <div id="card" style="border: 1px solid var(--border-faint); background: var(--surface-1)">
      <div id="head" class="eh-card-head">
        <div id="head-text" class="eh-card-head-text">
          <h2 id="head-title" style="margin: 0; font-size: 16px; font-weight: 500">
            Invoices<span class="baseline" style="display: inline-block; width: 0; height: 0"></span>
          </h2>
          <p id="head-sentence" style="margin: 2px 0 0; font-size: 13px; line-height: 1.5">
            Every invoice the team sent this year, with its customer, its amount, the date it
            is due and whether the customer paid it.
          </p>
        </div>
        <div id="head-actions" class="eh-card-head-actions">
          <button style="height: 32px">Export<span
            class="baseline"
            style="display: inline-block; width: 0; height: 0"
          ></span></button>
          <button style="height: 32px">Send an invoice</button>
        </div>
      </div>
    </div>
    """
  end
end
