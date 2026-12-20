defmodule EhosDesign.Components do
  @moduledoc """
  The design system's application components, as function components for Phoenix LiveView
  (eh-os D-86). Their look is the design system's: each renders the classes of a stylesheet
  copied from its source into `priv/css/components/`, which `priv/css/ehos_design.css` imports.
  Their behaviour is here.

  ## The listbox

  Two controls choose one item from a list, each item a title and an optional subtitle:

    * `picker/1`, a button that opens the list of what is offered, the WAI-ARIA Authoring
      Practices' *select-only combobox*;
    * `combobox/1`, a text field whose list shows what the host found for what is typed, their
      *editable combobox with list autocomplete*.

  Both keep the focus on the control and name the option the keyboard is on with
  `aria-activedescendant`. The keys follow the Authoring Practices, except that Tab closes the
  list without choosing, and there is no type-ahead:

  | Key | Picker | Combobox |
  | --- | --- | --- |
  | ↓ / ↑ | Opens the list; then the next or previous option | The same |
  | Home / End | The first or last option | Left to the text field |
  | Enter | Opens the list; then chooses | Chooses, and never submits the form |
  | Space | Opens the list; then chooses | Left to the text field |
  | Escape | Closes the list | Closes the list; when closed, clears the field |
  | Tab | Closes the list | The same |

  A choice sets a hidden input, `name`, to the option's value, and dispatches `input` on it, so
  the host learns of it through its form's `phx-change`, as of any other field. The host keeps
  the state: what is offered, what is chosen, what was searched for. It passes back what its form
  holds, as it does for any input, or the next render undoes the choice.

  ## The outcome

  `outcome/1` says how something ended, in a card with a mark, a title, one sentence and a hint:
  what a page shows when it has nothing else to show.

  ## The badge

  `badge/1` labels a state in a few uppercase mono letters: `:live`, with a lime dot, for what is
  in force, `:neutral` for meta, `:error` for what failed. `inline` makes it fit a line of text.
  Its look is in `ehos_design.css`, which gives daisyUI's `.badge` the same one.

  ## The frame of an object's page

  A page that shows one object, such as one store of a shop or one order, opens with the same
  frame: `object_header/1`, the path to it, its title and its actions, and `object_tabs/1`, the
  one row of tabs that splits what the object holds. A level under a tab, such as one branch of
  the store, keeps that frame and adds `level_header/1` under the tabs. A list on such a page is a `table_card/1`: a
  title, one sentence, the actions on the title's line, the table, and a sentence when it is
  empty. They render the layer's utilities and its `.eh-card-head`, so the host's Tailwind reads
  this package's templates (its `@source`, which the README gives).

  ## Using them

  Import the module where the host's components are available, such as `html_helpers` in
  `lib/my_app_web.ex`, and add the hook to the host's `LiveSocket` in `assets/js/app.js`:

  ```js
  import {hooks as designHooks} from "phoenix-colocated/ehos_design"

  const liveSocket = new LiveSocket("/live", Socket, {
    hooks: {...colocatedHooks, ...designHooks},
    // …
  })
  ```

  An option is a map with `:value` and `:title`, and optionally `:subtitle` and `:disabled`. A
  list of options may be grouped instead, as `[{"Group label", [option, …]}, …]`. Every option is
  rendered and diffed on each change, so a host that searches keeps its results to a page, such
  as the first twenty people whose names match.

  Errors are the host's to translate, as `<.input>`'s are: pass them as `errors`, such as
  `errors={Enum.map(@form[:role].errors, &translate_error/1)}`.
  """

  use Phoenix.Component

  @typedoc "An item to choose."
  @type option :: %{
          required(:value) => String.t(),
          required(:title) => String.t(),
          optional(:subtitle) => String.t() | nil,
          optional(:disabled) => boolean()
        }

  @doc """
  A button that opens a list to choose one option from: the select-only combobox.

  The chosen option is shown in the button, its title over its subtitle, and sent as `name`. A
  `value` that none of the options holds is shown, and sent, as nothing chosen. It returns the
  rendered markup, as any function component does, and raises `ArgumentError` when it is given
  neither `field` nor both `id` and `name`.

  ## Example

      <.picker
        id="role"
        name="binding[role]"
        label="Role"
        value={@role}
        options={[{"Platform", [%{value: "operator", title: "Operator", subtitle: "Runs it"}]}]}
      />
  """
  attr :id, :string, doc: "the component's id; the field's when `field` is given"
  attr :name, :string, doc: "the hidden input's name; the field's when `field` is given"
  attr :value, :any, default: nil, doc: "the chosen option's value"

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field, for its id, name and value, as `<.input>` takes one"

  attr :label, :string, required: true
  attr :options, :list, required: true, doc: "options, or `{label, options}` groups"
  attr :placeholder, :string, default: "Choose"
  attr :disabled, :boolean, default: false
  attr :errors, :list, default: [], doc: "what is wrong with the choice, translated"
  attr :class, :any, default: "fieldset mb-2", doc: "the wrapper's classes"

  @spec picker(map()) :: Phoenix.LiveView.Rendered.t()
  def picker(assigns) do
    assigns = assigns |> from_field() |> assign_groups()
    assigns = assign(assigns, :chosen, chosen(assigns.groups, assigns.value))

    ~H"""
    <div id={@id} class={@class} phx-hook=".Listbox" data-kind="picker">
      <span id={"#{@id}-label"} class="label mb-1">{@label}</span>
      <div class="eh-listbox-anchor">
        <button
          type="button"
          id={"#{@id}-control"}
          class="eh-picker"
          role="combobox"
          aria-haspopup="listbox"
          aria-expanded="false"
          aria-controls={"#{@id}-listbox"}
          aria-labelledby={"#{@id}-label #{@id}-control"}
          aria-invalid={@errors != [] && "true"}
          aria-describedby={@errors != [] && "#{@id}-errors"}
          disabled={@disabled}
        >
          <%= if @chosen do %>
            <span class="eh-picker-value">{@chosen.title}</span>
            <span :if={@chosen[:subtitle]} class="eh-picker-detail">{@chosen.subtitle}</span>
          <% else %>
            <span class="eh-picker-placeholder">{@placeholder}</span>
          <% end %>
        </button>
        <.listbox id={@id} groups={@groups} value={@value} />
      </div>
      <%!-- Only what is offered is sent: a value the options no longer hold is shown as nothing chosen, and sent as nothing. --%>
      <input
        type="hidden"
        id={"#{@id}-value"}
        name={@name}
        value={@chosen && @chosen.value}
        data-value
      />
      <.errors id={@id} errors={@errors} />
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Listbox">
      // eh-os D-86: one hook for both controls, after the WAI-ARIA Authoring Practices'
      // combobox patterns. The focus stays on the control; the option the keyboard is on is
      // marked `data-active` and named by `aria-activedescendant`. A render from the server
      // resets what this hook set, so `updated` sets it again.
      export default {
        mounted() {
          this.kind = this.el.dataset.kind
          this.isOpen = false
          this.activeValue = null

          this.el.addEventListener("keydown", (e) => {
            if (e.target === this.control()) this.keydown(e)
          })
          this.el.addEventListener("click", (e) => this.click(e))
          // A press anywhere in the list keeps the focus on the control.
          this.el.addEventListener("mousedown", (e) => {
            if (e.target.closest("[data-popup]")) e.preventDefault()
          })
          this.el.addEventListener("input", (e) => {
            if (this.kind === "combobox" && e.target === this.control()) this.typed()
          })
          this.el.addEventListener("focusin", (e) => {
            if (this.kind === "combobox" && e.target === this.control()) this.open()
          })
          this.el.addEventListener("focusout", (e) => {
            if (!this.el.contains(e.relatedTarget)) this.close()
          })
          this.outside = (e) => {
            if (!this.el.contains(e.target)) this.close()
          }
          document.addEventListener("click", this.outside)
        },

        updated() {
          const active = this.find(this.activeValue)
          this.activeValue = active ? this.activeValue : null
          if (this.isOpen) this.open()
          this.mark(active)
        },

        destroyed() {
          document.removeEventListener("click", this.outside)
        },

        control() { return this.el.querySelector("[role=combobox]") },
        hidden() { return this.el.querySelector("input[data-value]") },
        popups() { return [...this.el.querySelectorAll("[data-popup]")] },
        options() {
          return [...this.el.querySelectorAll("[role=option]")]
            .filter((o) => o.getAttribute("aria-disabled") !== "true")
        },
        find(value) {
          if (value === null) return null
          return this.options().find((o) => o.dataset.value === value) || null
        },

        open() {
          const shown = this.popups().filter((p) => p.dataset.popup === "message" ||
            p.querySelector("[role=option]"))
          this.popups().forEach((p) => { p.hidden = !shown.includes(p) })
          this.isOpen = true
          // Expanded names the listbox: a message alone is a status, not a list.
          const listbox = shown.find((p) => p.dataset.popup === "listbox")
          this.control().setAttribute("aria-expanded", String(Boolean(listbox)))
        },

        close() {
          this.popups().forEach((p) => { p.hidden = true })
          this.isOpen = false
          this.control().setAttribute("aria-expanded", "false")
          this.mark(null)
        },

        mark(option) {
          this.el.querySelectorAll("[role=option][data-active]")
            .forEach((o) => o.removeAttribute("data-active"))
          this.activeValue = option ? option.dataset.value : null
          if (option && this.isOpen) {
            option.setAttribute("data-active", "")
            this.control().setAttribute("aria-activedescendant", option.id)
            option.scrollIntoView({block: "nearest"})
          } else {
            this.control().removeAttribute("aria-activedescendant")
          }
        },

        // Opens the list, on the chosen option or else the first or last one.
        openOn(edge) {
          this.open()
          const options = this.options()
          const chosen = this.find(this.hidden().value)
          this.mark(chosen || (edge === "last" ? options[options.length - 1] : options[0]) || null)
        },

        move(step) {
          const options = this.options()
          if (options.length === 0) return
          const at = options.findIndex((o) => o.dataset.value === this.activeValue)
          const next = at === -1 ? (step > 0 ? 0 : options.length - 1)
            : Math.min(Math.max(at + step, 0), options.length - 1)
          this.mark(options[next])
        },

        keydown(e) {
          // A key that ends an input method's composition belongs to the composition. Safari
          // ends the composition first, and marks the key with keyCode 229 instead.
          if (e.isComposing || e.keyCode === 229) return
          // Open is what shows: a list opened over nothing to show is closed to the keys.
          const open = this.isOpen && this.popups().some((p) => !p.hidden)
          const picker = this.kind === "picker"

          switch (e.key) {
            case "ArrowDown":
            case "ArrowUp":
              e.preventDefault()
              if (!open) {
                if (e.altKey) this.open()
                else this.openOn(e.key === "ArrowUp" && !picker ? "last" : "first")
              } else if (e.altKey && e.key === "ArrowUp") {
                this.close()
              } else {
                this.move(e.key === "ArrowDown" ? 1 : -1)
              }
              return
            case "Home":
            case "End": {
              if (!picker) return
              e.preventDefault()
              if (!open) this.open()
              const options = this.options()
              this.mark(e.key === "Home" ? options[0] : options[options.length - 1])
              return
            }
            case "Enter":
            case " ":
              if (e.key === " " && !picker) return
              // A combobox's field is a search, never a value of the form: Enter never submits.
              e.preventDefault()
              if (open && this.activeValue !== null) this.choose(this.find(this.activeValue))
              else if (picker) this.openOn("first")
              return
            case "Escape":
              if (open) {
                e.preventDefault()
                this.close()
              } else if (!picker && this.control().value !== "") {
                e.preventDefault()
                this.control().value = ""
                this.control().dispatchEvent(new Event("input", {bubbles: true}))
                // Clearing is not searching: the list stays closed.
                this.close()
              }
              return
            case "Tab":
              this.close()
              return
          }
        },

        click(e) {
          const option = e.target.closest("[role=option]")
          if (option) {
            if (option.getAttribute("aria-disabled") !== "true") this.choose(option)
            return
          }
          // A click a key made (`detail` 0) is handled by `keydown`.
          if (this.kind === "picker" && e.target.closest("[role=combobox]") && e.detail > 0) {
            // Safari, and Firefox on macOS, do not focus a button that is clicked.
            this.control().focus()
            this.isOpen ? this.close() : this.openOn("first")
          }
        },

        // Typing again is looking for something else: the choice so far is dropped.
        typed() {
          this.hidden().value = ""
          this.el.querySelectorAll("[role=option]")
            .forEach((o) => o.setAttribute("aria-selected", "false"))
          this.open()
          this.mark(null)
        },

        choose(option) {
          if (!option) return
          const hidden = this.hidden()
          hidden.value = option.dataset.value
          this.el.querySelectorAll("[role=option]")
            .forEach((o) => o.setAttribute("aria-selected", String(o === option)))
          this.show(option)
          this.close()
          hidden.dispatchEvent(new Event("input", {bubbles: true}))
        },

        // What the control shows until the server renders it.
        show(option) {
          const title = option.querySelector(".eh-option-title")
          const subtitle = option.querySelector(".eh-option-subtitle")
          if (this.kind === "combobox") {
            this.control().value = title ? title.textContent : ""
            return
          }
          const control = this.control()
          control.replaceChildren()
          for (const [source, name] of [[title, "eh-picker-value"], [subtitle, "eh-picker-detail"]]) {
            if (!source) continue
            const span = document.createElement("span")
            span.className = name
            span.textContent = source.textContent
            control.append(span)
          }
        },
      }
    </script>
    """
  end

  @doc """
  A text field whose list shows what the host found for what is typed: the editable combobox
  with list autocomplete.

  The field is a search, sent as `query_name` with the form's `phx-change`, and never a value
  of the form: the chosen option is sent as `name`, and Enter never submits. Typing again drops
  the choice. When the list is empty, `message` says why, in the error colour when
  `message_kind` is `:error`. It returns the rendered markup, as any function component does,
  and raises `ArgumentError` when it is given neither `field` nor both `id` and `name`.

  ## Example

      <.combobox
        id="person"
        name="f[employee]"
        query_name="people[employee]"
        label="Person"
        query={@picker.q}
        value={@picker.selected}
        options={for {name, id} <- @picker.options, do: %{value: id, title: name}}
        message={@picker.message}
      />
  """
  attr :id, :string, doc: "the component's id; the field's when `field` is given"
  attr :name, :string, doc: "the hidden input's name; the field's when `field` is given"
  attr :value, :any, default: nil, doc: "the chosen option's value"

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field, for its id, name and value, as `<.input>` takes one"

  attr :label, :string, required: true
  attr :query_name, :string, required: true, doc: "the text field's name"
  attr :query, :string, default: "", doc: "what the text field holds"
  attr :options, :list, required: true, doc: "what was found, or `{label, options}` groups"
  attr :message, :string, default: nil, doc: "why the list is empty, shown in its place"
  attr :message_kind, :atom, values: [:info, :error], default: :info
  attr :placeholder, :string, default: nil
  attr :debounce, :string, default: "300", doc: "the text field's `phx-debounce`"
  attr :disabled, :boolean, default: false
  attr :errors, :list, default: [], doc: "what is wrong with the choice, translated"
  attr :class, :any, default: "fieldset mb-2", doc: "the wrapper's classes"

  @spec combobox(map()) :: Phoenix.LiveView.Rendered.t()
  def combobox(assigns) do
    assigns = assigns |> from_field() |> assign_groups()

    ~H"""
    <div id={@id} class={@class} phx-hook=".Listbox" data-kind="combobox">
      <label id={"#{@id}-label"} for={"#{@id}-control"} class="label mb-1">{@label}</label>
      <div class="eh-listbox-anchor">
        <input
          type="text"
          id={"#{@id}-control"}
          class="eh-combobox"
          role="combobox"
          aria-autocomplete="list"
          aria-expanded="false"
          aria-controls={"#{@id}-listbox"}
          autocomplete="off"
          name={@query_name}
          value={@query}
          placeholder={@placeholder}
          disabled={@disabled}
          phx-debounce={@debounce}
          aria-invalid={@errors != [] && "true"}
          aria-describedby={@errors != [] && "#{@id}-errors"}
        />
        <.listbox id={@id} groups={@groups} value={@value} />
        <div
          :if={@groups == [] and @message}
          id={"#{@id}-message"}
          class="eh-listbox"
          data-popup="message"
          hidden
        >
          <div class="eh-listbox-message" data-kind={@message_kind} role="status">{@message}</div>
        </div>
      </div>
      <input type="hidden" id={"#{@id}-value"} name={@name} value={@value} data-value />
      <.errors id={@id} errors={@errors} />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :errors, :list, required: true

  defp errors(assigns) do
    ~H"""
    <div :if={@errors != []} id={"#{@id}-errors"}>
      <p :for={error <- @errors} class="mt-1.5 text-sm text-error-ink">{error}</p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :groups, :list, required: true
  attr :value, :any, required: true

  defp listbox(assigns) do
    ~H"""
    <div
      id={"#{@id}-listbox"}
      class="eh-listbox"
      role="listbox"
      aria-labelledby={"#{@id}-label"}
      data-popup="listbox"
      hidden
    >
      <%= for {{label, options}, g} <- Enum.with_index(@groups) do %>
        <%= if label do %>
          <div class="eh-listbox-group" role="group" aria-labelledby={"#{@id}-group-#{g}"}>
            <span id={"#{@id}-group-#{g}"} class="eh-listbox-group-label">{label}</span>
            <.option
              :for={{option, o} <- Enum.with_index(options)}
              id={"#{@id}-option-#{g}-#{o}"}
              option={option}
              value={@value}
            />
          </div>
        <% else %>
          <.option
            :for={{option, o} <- Enum.with_index(options)}
            id={"#{@id}-option-#{g}-#{o}"}
            option={option}
            value={@value}
          />
        <% end %>
      <% end %>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :option, :map, required: true
  attr :value, :any, required: true

  defp option(assigns) do
    ~H"""
    <div
      id={@id}
      class="eh-option"
      role="option"
      data-value={@option.value}
      aria-selected={to_string(chosen?(@option, @value))}
      aria-disabled={@option[:disabled] && "true"}
    >
      <span class="eh-option-title">{@option.title}</span>
      <span :if={@option[:subtitle]} class="eh-option-subtitle" title={@option.subtitle}>
        {@option.subtitle}
      </span>
    </div>
    """
  end

  defp from_field(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    assigns
    |> assign_new(:id, fn -> field.id end)
    |> assign_new(:name, fn -> field.name end)
    |> assign(:value, assigns[:value] || field.value)
  end

  defp from_field(%{id: _id, name: _name} = assigns), do: assigns

  defp from_field(_assigns) do
    raise ArgumentError, "a picker or a combobox needs either `field`, or both `id` and `name`"
  end

  # Options as groups, each `{label, options}`, the label `nil` for options not in a group.
  defp assign_groups(assigns) do
    groups =
      assigns.options
      |> Enum.chunk_by(&match?({_label, _options}, &1))
      |> Enum.flat_map(fn
        [{_label, _options} | _] = groups -> groups
        options -> [{nil, options}]
      end)
      |> Enum.reject(fn {_label, options} -> options == [] end)

    assign(assigns, :groups, groups)
  end

  defp chosen(groups, value) do
    Enum.find_value(groups, fn {_label, options} ->
      Enum.find(options, &chosen?(&1, value))
    end)
  end

  defp chosen?(_option, value) when value in [nil, ""], do: false
  defp chosen?(option, value), do: to_string(option.value) == to_string(value)

  @doc """
  How something ended, said once: a card with a mark (a lime check, or a coral cross for
  `kind={:error}`), a title, one sentence and an optional hint on what to do next. It is what a
  page shows when it has nothing else to show, such as a link that was used or an action that is
  done. Its look is `components/outcome.css`. It returns the rendered markup, as any function
  component does.

  ## Example

      <.outcome title="Link used" hint="You can close this tab.">
        You are signed in to the console.
      </.outcome>
  """
  attr :kind, :atom, values: [:ok, :error], default: :ok
  attr :title, :string, required: true
  attr :hint, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true, doc: "the sentence"

  @spec outcome(map()) :: Phoenix.LiveView.Rendered.t()
  def outcome(assigns) do
    ~H"""
    <div class="eh-outcome" data-kind={@kind == :error && "error"} role="status" {@rest}>
      <span class="eh-outcome-mark" aria-hidden="true"></span>
      <h2 class="eh-outcome-title">{@title}</h2>
      <p class="eh-outcome-text">{render_slot(@inner_block)}</p>
      <p :if={@hint} class="eh-outcome-hint">{@hint}</p>
    </div>
    """
  end

  @doc """
  A short label for a state, in the design system's badge: `:live`, with its lime dot, for what
  is in force, `:neutral` for meta, `:error` for what failed. Its look is the `.eh-badge` classes
  of `ehos_design.css`. The dot is decoration; the text says the state. It returns the rendered
  markup, as any function component does.

  A badge alone, such as in a table cell, is 22px high. Set `inline` for a badge inside a line of
  text: it is 18px high and centred on the capitals of the text. In text of 13px to 14px, it is 8px
  from the text on each side, with one space on each side of the badge, as the HEEx formatter
  writes it.

  ## Examples

      <.badge variant={:live}>Open</.badge>

      <p>The order is <.badge variant={:live} inline>Paid</.badge> since Monday</p>
  """
  attr :variant, :atom, values: [:live, :neutral, :error], default: :neutral

  attr :inline, :boolean,
    default: false,
    doc: "a badge inside a line of text: smaller, centred on the text, 8px from it"

  attr :class, :any, default: nil, doc: "classes beside the badge's own, such as a margin"
  attr :rest, :global
  slot :inner_block, required: true, doc: "the label"

  @spec badge(map()) :: Phoenix.LiveView.Rendered.t()
  def badge(assigns) do
    ~H"""
    <span class={["eh-badge", "eh-badge-#{@variant}", @inline && "eh-badge-inline", @class]} {@rest}>
      <span :if={@variant == :live} class="eh-badge-dot" aria-hidden="true"></span>
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  The head of an object's page: the path to it above, its title, and its actions at the right.
  `object_tabs/1` goes under it. It returns the rendered markup, as any function component does.

  `path` is a list of `{label, to}`, from the outermost page. `switcher` makes the title a menu to
  the object's siblings, such as the other branches of a store on the page of one branch:

    * `sections`: a list of `{label, items}`; each item is a map with `:id`, `:label`, `:to`, and
      optionally `:state` and `:variant`, shown as a `badge/1` on its row;
    * `current`: the id of the item this page shows;
    * `all`: optionally, `{label, to}`, the last row, to the full list.

  The menu is a `<details>`, so it opens from the keyboard and without a script. A click outside
  it closes it, and an update of the connected page keeps it open. Every item is in the page, so give it the
  object's nearest siblings, and the full list through `all`.

  The ids are `object-header`, `object-path`, `object-switcher` and `object-switcher-<item id>`,
  with `object-switcher-all` for the last row, so a page has one header.

  ## Examples

      <.object_header title={@store.name} path={[{"Stores", ~p"/stores"}]}>
        <:actions><.button id="close-store">Close the store</.button></:actions>
      </.object_header>
      <.object_tabs tabs={@tabs} active="orders" />

  The page of one branch, whose siblings are the other branches of its store:

      <.object_header
        title={@branch.name}
        path={[{"Stores", ~p"/stores"}, {@store.name, ~p"/stores/north"}]}
        switcher={%{
          sections: [
            {"Open", [%{id: "harbour", label: "Harbour", to: ~p"/branches/harbour", state: "Open", variant: :live}]},
            {"Closed", [%{id: "airport", label: "Airport", to: ~p"/branches/airport", state: "Closed"}]}
          ],
          current: @branch.id,
          all: {"All branches", ~p"/branches"}
        }}
      />
  """
  attr :title, :string, required: true
  attr :path, :list, default: [], doc: "the pages above this one, as `{label, to}`"

  attr :switcher, :map,
    default: nil,
    doc: "the title's siblings: `%{sections: [{label, items}], current: id, all: {label, to}}`"

  slot :actions, doc: "the actions of the object, at the right of the title"

  @spec object_header(map()) :: Phoenix.LiveView.Rendered.t()
  def object_header(assigns) do
    ~H"""
    <header id="object-header" class="space-y-1.5">
      <nav :if={@path != []} id="object-path" aria-label="Path" class="text-[12.5px] text-fg-tertiary">
        <%= for {{label, to}, index} <- Enum.with_index(@path) do %>
          <span :if={index > 0} aria-hidden="true" class="px-1">›</span>
          <.link navigate={to} class="hover:text-fg">{label}</.link>
        <% end %>
      </nav>
      <%!-- At least 36 px, a little more than a button (the layer's field size, 35 px), so that the
           tabs under it stay in place whether or not a page has actions. If the button grows past
           it, change this too. A title too long to sit beside the actions puts them on the next line, and breaks
           where it must, as a long address does on a narrow screen. --%>
      <div class="flex min-h-9 flex-wrap items-start justify-between gap-x-6 gap-y-3">
        <h1 class="min-w-0 text-[21px] font-medium leading-tight tracking-[-0.018em] text-fg [overflow-wrap:anywhere]">
          <%= if @switcher do %>
            <.object_switcher title={@title} switcher={@switcher} />
          <% else %>
            {@title}
          <% end %>
        </h1>
        <div :if={@actions != []} class="ml-auto flex flex-none items-center gap-2">
          {render_slot(@actions)}
        </div>
      </div>
    </header>
    """
  end

  @doc """
  The line of a level under a tab, such as one branch under the tab Branches of a store. It goes
  under `object_tabs/1`, and the object's header and tabs above it stay as they are on the tab's
  list, so a person keeps their place. It returns the rendered markup, as any function component
  does.

  `back` is `{label, to}`: the page above the level, such as the tab's list. Set `patch` when the
  same LiveView shows that page, so that the link patches rather than mounts again, as a tab's
  `:patch` does in `object_tabs/1`. `title` names the
  level, as a heading under the object's. `switcher` makes the title a menu of the level's
  siblings, with the keys of `object_header/1`'s; leave it out for a level with no siblings.
  `actions` are the level's own, at the right of its title. The title is an `h2`, as the title of
  a `table_card/1` is, so the cards under the line sit beside it in the outline, not under it.

  The ids are `level-header`, `level-back`, `level-switcher` and `level-switcher-<item id>`, with
  `level-switcher-all` for the last row, so a page can give a switcher to both headers.

  ## Examples

      <.object_header title={@store.name} path={[{"Stores", ~p"/stores"}]} />
      <.object_tabs tabs={@tabs} active="branches" />
      <.level_header
        title={@branch.name}
        back={{"All branches", ~p"/stores/north/branches"}}
        switcher={%{
          sections: [{"Open", [%{id: "harbour", label: "Harbour", to: ~p"/stores/north/branches/harbour"}]}],
          current: @branch.id,
          all: {"All branches", ~p"/stores/north/branches"}
        }}
      >
        <:actions><.button id="close-branch">Close the branch</.button></:actions>
      </.level_header>
  """
  attr :title, :string, required: true
  attr :back, :any, required: true, doc: "the page above the level, as `{label, to}`"
  attr :patch, :boolean, default: false, doc: "whether the link back patches the same LiveView"

  attr :switcher, :map,
    default: nil,
    doc: "the level's siblings, as `object_header/1` takes them"

  slot :actions, doc: "the actions of the level, at the right of its title"

  @spec level_header(map()) :: Phoenix.LiveView.Rendered.t()
  def level_header(assigns) do
    ~H"""
    <header id="level-header" class="space-y-1.5">
      <div class="text-[12.5px] text-fg-tertiary">
        <.link :if={@patch} id="level-back" patch={elem(@back, 1)} class="hover:text-fg">
          <span aria-hidden="true">←</span> {elem(@back, 0)}
        </.link>
        <.link :if={!@patch} id="level-back" navigate={elem(@back, 1)} class="hover:text-fg">
          <span aria-hidden="true">←</span> {elem(@back, 0)}
        </.link>
      </div>
      <%!-- At least 36 px, as the object's title line, so that what follows stays in place
           whether or not the level has actions. --%>
      <div class="flex min-h-9 flex-wrap items-start justify-between gap-x-6 gap-y-3">
        <h2 class="min-w-0 text-[17px] font-medium leading-tight tracking-[-0.012em] text-fg [overflow-wrap:anywhere]">
          <%= if @switcher do %>
            <.object_switcher id="level-switcher" title={@title} switcher={@switcher} />
          <% else %>
            {@title}
          <% end %>
        </h2>
        <div :if={@actions != []} class="ml-auto flex flex-none items-center gap-2">
          {render_slot(@actions)}
        </div>
      </div>
    </header>
    """
  end

  attr :id, :string, default: "object-switcher", doc: "the menu's id, and the prefix of its rows'"
  attr :title, :string, required: true
  attr :switcher, :map, required: true

  defp object_switcher(assigns) do
    ~H"""
    <details
      id={@id}
      class="group relative inline-block"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
      phx-click-away={Phoenix.LiveView.JS.remove_attribute("open", to: "##{@id}")}
    >
      <summary class="inline-flex cursor-pointer list-none items-center gap-1.5 [&::-webkit-details-marker]:hidden">
        {@title}
        <%!-- Heroicons' chevron-up-down, outline, 24 px (MIT), drawn here so the package needs no
             icon set of its host's. --%>
        <svg
          xmlns="http://www.w3.org/2000/svg"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="1.5"
          aria-hidden="true"
          class="size-4 text-fg-tertiary"
        >
          <path
            stroke-linecap="round"
            stroke-linejoin="round"
            d="M8.25 15 12 18.75 15.75 15m-7.5-6L12 5.25 15.75 9"
          />
        </svg>
      </summary>
      <div class="absolute top-[calc(100%+6px)] left-0 z-40 w-72 rounded-md border border-line-soft bg-surface-2 p-1.25 text-[13px] font-normal tracking-normal">
        <div :for={{label, items} <- @switcher.sections} data-section={label} class="py-1">
          <div class="px-2.25 pt-1 pb-1.5 font-mono text-[10px] uppercase tracking-[0.08em] text-fg-tertiary">
            {label}
          </div>
          <.link
            :for={item <- items}
            id={"#{@id}-#{item.id}"}
            navigate={item.to}
            aria-current={item.id == @switcher.current && "page"}
            class={[
              "flex items-center justify-between gap-3 rounded-sm px-2.25 py-2 text-fg-secondary transition-colors duration-200 hover:bg-surface-3 hover:text-fg",
              item.id == @switcher.current && "bg-surface-3 text-fg"
            ]}
          >
            <span class="min-w-0 truncate">{item.label}</span>
            <.badge :if={Map.get(item, :state)} variant={Map.get(item, :variant, :neutral)} inline>
              {item.state}
            </.badge>
          </.link>
        </div>
        <.link
          :if={@switcher[:all]}
          id={"#{@id}-all"}
          navigate={elem(@switcher.all, 1)}
          class="mt-1 flex border-t border-line-faint px-2.25 pt-2.5 pb-2 text-fg-secondary hover:text-fg"
        >
          {elem(@switcher.all, 0)}
        </.link>
      </div>
    </details>
    """
  end

  @doc """
  The one row of tabs of an object, under `object_header/1`; on a phone the row scrolls. It
  returns the rendered markup, as any function component does.

  `tabs` is a list of maps with `:id`, `:label` and `:to`. A tab that the same LiveView shows may
  set `:patch` to `true`, so that it patches rather than mounts again. `active` is the id of the
  tab this page shows, marked with `aria-current="page"`. The row's id is `object-tabs`, so a page
  has one row, and each tab's id is `object-tab-<id>`.

  The row's line runs under the whole row. To run it to the edges of a page with padding, give
  the row the page's padding as negative margins and as its own padding in `class`, such as
  `-mx-6 px-6`.

  ## Examples

      <.object_tabs
        tabs={[
          %{id: "orders", label: "Orders", to: ~p"/stores/north/orders"},
          %{id: "staff", label: "Staff", to: ~p"/stores/north/staff"}
        ]}
        active="orders"
        class="-mx-6 px-6"
      />
  """
  attr :tabs, :list, required: true
  attr :active, :string, default: nil, doc: "the id of the tab this page shows"
  attr :class, :any, default: nil, doc: "classes beside the row's own, such as a page's bleed"

  @spec object_tabs(map()) :: Phoenix.LiveView.Rendered.t()
  def object_tabs(assigns) do
    ~H"""
    <nav
      id="object-tabs"
      aria-label="Tabs"
      class={["flex gap-1 overflow-x-auto border-b border-line-faint", @class]}
    >
      <%= for tab <- @tabs do %>
        <.link
          :if={Map.get(tab, :patch, false)}
          id={"object-tab-#{tab.id}"}
          patch={tab.to}
          aria-current={tab.id == @active && "page"}
          class={object_tab_class(tab.id == @active)}
        >
          {tab.label}
        </.link>
        <.link
          :if={!Map.get(tab, :patch, false)}
          id={"object-tab-#{tab.id}"}
          navigate={tab.to}
          aria-current={tab.id == @active && "page"}
          class={object_tab_class(tab.id == @active)}
        >
          {tab.label}
        </.link>
      <% end %>
    </nav>
    """
  end

  defp object_tab_class(active?) do
    [
      "-mb-px shrink-0 whitespace-nowrap border-b-2 px-2.5 py-2.5 text-[13.5px] transition-colors duration-200",
      if(active?,
        do: "border-accent-ink font-medium text-fg",
        else: "border-transparent text-fg-secondary hover:text-fg"
      )
    ]
  end

  @doc """
  A list as a card: a head with the title, one sentence, a search and the actions, then the
  table, or a sentence when the list is empty. It returns the rendered markup, as any function
  component does.

  The head is the layer's `.eh-card-head`: the actions stay on the title's line in a card of 28rem
  or more. Under the head come `:notice`, for what holds for the whole card, and `:form`, such as
  the form that adds a row or the filters of the list. A `:form` whose only child is `hidden`, as
  a form a button opens starts, hides its band too. Then the body, the table, or `:empty` when
  `count` is 0, and `:foot`, such as a link to the whole list.

  `count` is the number of rows. Past 8, and when `search` names an event, the head has a search
  form, `<id>-search`, beside the actions, whose field is named `query`. It sends that event with the text as `query`, on each
  change and on submit; `query` holds what it shows. The field stays while a query narrows the
  rows to 8 or fewer, so it is not gone under the text typed. In a card narrower than 56rem the
  field takes the last line of the head, so that the sentence keeps about 40 characters on a line
  and the actions keep their place beside the title. In a card narrower than 28rem the actions
  take a line of their own under the sentence too, and so do actions too wide to leave the
  sentence 20rem beside them. The card's width decides, not the window's.

  A table in the body that wraps itself in a panel (a `<div>` with a border, a radius and a
  background, as Phoenix's generated `<.table>` does) loses that panel: the card is its panel.

  The ids are `id`, `<id>-title`, `<id>-explained` for the sentence, `<id>-search` for the search
  form, `<id>-empty` and `<id>-foot`.

  ## Examples

      <.table_card id="orders" title="Orders" count={length(@orders)} search="search" query={@query}>
        <:description>The orders of this store, the newest first.</:description>
        <:actions><.button id="new-order">New order</.button></:actions>
        <:empty>No orders yet. An order shows here when a customer places one.</:empty>
        <.table id="orders-table" rows={@orders}>...</.table>
      </.table_card>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :count, :integer, required: true, doc: "the number of rows the card lists"
  attr :search, :string, default: nil, doc: "the event a search past 8 rows sends"
  attr :query, :string, default: "", doc: "what the search field holds"

  slot :description, required: true
  slot :actions
  slot :notice
  slot :form
  slot :empty, required: true
  slot :foot
  slot :inner_block, required: true

  @spec table_card(map()) :: Phoenix.LiveView.Rendered.t()
  def table_card(assigns) do
    ~H"""
    <div
      id={@id}
      role="region"
      aria-labelledby={"#{@id}-title"}
      class="@container rounded-lg border border-line-faint bg-surface-1"
    >
      <%!-- Beside a field of 14rem and the actions, the sentence would get a column of a few
           words: in a card narrower than 56rem the field takes a line of its own, and in one
           narrower than 28rem the actions do too. Actions wider than the card leaves beside
           20rem of sentence, such as 2 filters, take a line of their own under the sentence. --%>
      <div class="eh-card-head @max-4xl:flex-wrap">
        <div class="eh-card-head-text @max-4xl:min-w-[min(100%,20rem)] @max-4xl:basis-0">
          <h2 id={"#{@id}-title"} class="text-base font-medium tracking-[-0.012em] text-fg">
            {@title}
          </h2>
          <p id={"#{@id}-explained"} class="mt-0.5 text-sm text-fg-secondary">
            {render_slot(@description)}
          </p>
        </div>
        <form
          :if={searchable?(@search, @count, @query)}
          id={"#{@id}-search"}
          phx-change={@search}
          phx-submit={@search}
          role="search"
          class="@max-4xl:order-last @max-4xl:basis-full @4xl:ml-auto"
        >
          <input
            type="search"
            name="query"
            value={@query}
            aria-label={"Search #{String.downcase(@title)}"}
            phx-debounce="300"
            class="input input-sm w-full @4xl:w-56"
          />
        </form>
        <div :if={@actions != []} class="eh-card-head-actions @max-md:basis-full">
          {render_slot(@actions)}
        </div>
      </div>
      <div :if={@notice != []} class="border-t border-line-faint px-4 py-3">
        {render_slot(@notice)}
      </div>
      <div :if={@form != []} class="border-t border-line-faint px-4 py-3 has-[>.hidden]:hidden">
        {render_slot(@form)}
      </div>
      <div
        :if={@count > 0}
        class="border-t border-line-faint [&>div]:rounded-none [&>div]:border-0 [&>div]:bg-transparent"
      >
        {render_slot(@inner_block)}
      </div>
      <p
        :if={@count == 0}
        id={"#{@id}-empty"}
        class="border-t border-line-faint px-4 py-3.5 text-sm text-fg-secondary"
      >
        {render_slot(@empty)}
      </p>
      <div :if={@foot != []} id={"#{@id}-foot"} class="border-t border-line-faint px-4 py-3 text-sm">
        {render_slot(@foot)}
      </div>
    </div>
    """
  end

  # The fields, not `assigns`, so LiveView tracks the call. A `nil` query is an empty one.
  defp searchable?(search, count, query),
    do: is_binary(search) and (count > 8 or query not in [nil, ""])
end
