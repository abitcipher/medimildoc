defmodule AppWeb.SettingsLive do
  @moduledoc """
  System settings (`App.Settings`; `settings.manage`). First setting: FSDC
  on or off (docs/design/data-consistency.md).
  """
  use AppWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: gettext("Settings"),
       fsdc: App.Settings.fsdc?(),
       max_away: App.Settings.get("leave.max_away_percent"),
       step_days: App.Settings.get("documents.step_days")
     )
     |> assign_sign_in()}
  end

  defp assign_sign_in(socket) do
    assign(socket,
      oidc: App.Settings.get("auth.oidc") == true,
      oidc_configured: App.Settings.oidc_configured?(),
      oidc_label: App.Settings.get("auth.oidc_label"),
      google: App.Settings.get("auth.google") == true,
      google_configured: App.Settings.google_configured?(),
      person_login: App.Settings.get("auth.person_login") == true
    )
  end

  @impl true
  def handle_event("toggle_fsdc", _params, socket) do
    case App.Settings.put("fsdc.enabled", not socket.assigns.fsdc, socket.assigns.current_user) do
      :ok ->
        fsdc = App.Settings.fsdc?()

        {:noreply,
         socket
         |> assign(fsdc: fsdc)
         |> put_flash(
           :info,
           if(fsdc,
             do: gettext("Data consistency checks are on"),
             else: gettext("Data consistency checks are off")
           )
         )}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, App.AshErrors.summarize(error))}
    end
  end

  def handle_event("toggle_sign_in", %{"key" => key}, socket)
      when key in ["auth.oidc", "auth.google", "auth.person_login"] do
    save_sign_in(socket, key, App.Settings.get(key) != true)
  end

  def handle_event("set_oidc_label", %{"oidc_label" => label}, socket),
    do: save_sign_in(socket, "auth.oidc_label", label |> String.trim() |> String.slice(0, 40))

  # docs/design/leave-calendar.md: the share of a unit that may be away.
  def handle_event("set_max_away", %{"max_away" => value}, socket) do
    case Integer.parse(value || "") do
      {percent, ""} when percent in 1..100 ->
        :ok = App.Settings.put("leave.max_away_percent", percent, socket.assigns.current_user)

        {:noreply,
         socket
         |> assign(max_away: percent)
         |> put_flash(:info, gettext("Saved"))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Enter a whole number from 1 to 100."))}
    end
  end

  # docs/design/inbox-first.md: days a step may wait before it is overdue.
  def handle_event("set_step_days", %{"step_days" => value}, socket) do
    case Integer.parse(value || "") do
      {days, ""} when days in 1..60 ->
        :ok = App.Settings.put("documents.step_days", days, socket.assigns.current_user)

        {:noreply,
         socket
         |> assign(step_days: days)
         |> put_flash(:info, gettext("Saved"))}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("Enter a whole number from 1 to 60."))}
    end
  end

  defp save_sign_in(socket, key, value) do
    case App.Settings.put(key, value, socket.assigns.current_user) do
      :ok -> {:noreply, socket |> assign_sign_in() |> put_flash(:info, gettext("Saved"))}
      {:error, error} -> {:noreply, put_flash(socket, :error, App.AshErrors.summarize(error))}
    end
  end

  attr :id, :string, required: true
  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :help, :string, required: true
  attr :on, :boolean, required: true
  attr :missing, :string, default: nil

  defp sign_in_switch(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-4">
      <div class="min-w-0">
        <p class="flex items-center gap-2">
          {@label} <.field_description description={@help} />
        </p>
        <p :if={@missing} id={"#{@id}-missing"} class="text-xs opacity-70">{@missing}</p>
      </div>
      <input
        id={@id}
        type="checkbox"
        class="toggle toggle-primary"
        checked={@on}
        phx-click="toggle_sign_in"
        phx-value-key={@key}
        aria-label={@label}
      />
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <div class="mx-auto flex max-w-3xl flex-col gap-4 p-4">
        <h1 class="text-xl font-semibold">{gettext("Settings")}</h1>
        <section class="flex items-center justify-between gap-4 rounded-box border border-base-300 p-4">
          <div class="min-w-0">
            <p class="flex items-center gap-2 font-medium">
              {gettext("Data consistency checks (FSDC)")}
              <.field_description description={
                gettext(
                  "When on, the rules on the Rules page are checked whenever records are saved and documents are sent or signed; violations become incidents."
                )
              } />
            </p>
          </div>
          <input
            id="fsdc-toggle"
            type="checkbox"
            class="toggle toggle-primary"
            checked={@fsdc}
            phx-click="toggle_fsdc"
            aria-label={gettext("Data consistency checks (FSDC)")}
          />
        </section>
        <section class="flex flex-wrap items-center justify-between gap-4">
          <div class="min-w-0">
            <p class="flex items-center gap-2 font-medium">
              {gettext("Most of a unit away at once")}
              <.field_description description={
                gettext(
                  "On the leave calendar and on leave requests: more people away on a day than this share of the unit is a conflict. One person may always be away."
                )
              } />
            </p>
          </div>
          <form id="max-away-form" phx-change="set_max_away" class="flex items-center gap-2">
            <input
              id="max-away"
              type="number"
              name="max_away"
              min="1"
              max="100"
              value={@max_away}
              phx-debounce="600"
              class="input input-sm w-20"
              aria-label={gettext("Most of a unit away at once")}
            />
            <span>%</span>
          </form>
        </section>
        <section
          id="sign-in-settings"
          class="flex flex-col gap-3 rounded-box border border-base-300 p-4"
        >
          <h2 class="font-medium">{gettext("Signing in")}</h2>
          <.sign_in_switch
            id="oidc-toggle"
            key="auth.oidc"
            label={gettext("The company's sign-in service")}
            help={
              gettext(
                "A button on the sign-in page for people who already have an account here with the same e-mail address. Names and access stay as set here."
              )
            }
            on={@oidc}
            missing={
              if !@oidc_configured,
                do:
                  gettext("Not set up on this server: %{names}.",
                    names: "OIDC_ISSUER, OIDC_CLIENT_ID, OIDC_CLIENT_SECRET"
                  )
            }
          />
          <form
            :if={@oidc}
            id="oidc-label-form"
            phx-change="set_oidc_label"
            phx-submit="set_oidc_label"
            class="flex flex-wrap items-center justify-between gap-2 pl-4 text-sm"
          >
            <label for="oidc-label">{gettext("Its name on the button")}</label>
            <input
              id="oidc-label"
              type="text"
              name="oidc_label"
              value={@oidc_label}
              maxlength="40"
              phx-debounce="600"
              class="input input-sm w-48"
            />
          </form>
          <.sign_in_switch
            id="google-toggle"
            key="auth.google"
            label="Google"
            help={
              gettext(
                "The same with Google accounts: only for people who already have an account here."
              )
            }
            on={@google}
            missing={
              if !@google_configured,
                do:
                  gettext("Not set up on this server: %{names}.",
                    names: "GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET"
                  )
            }
          />
          <.sign_in_switch
            id="person-login-toggle"
            key="auth.person_login"
            label={gettext("Password links by request")}
            help={
              gettext(
                "People ask for a link to set their password on the sign-in page, with their PersonID or e-mail; it goes to their contact address. When off, only administrators give links."
              )
            }
            on={@person_login}
          />
        </section>
        <section class="flex flex-wrap items-center justify-between gap-4">
          <div class="min-w-0">
            <p class="flex items-center gap-2 font-medium">
              {gettext("Days to approve or sign")}
              <.field_description description={
                gettext(
                  "A document waiting for someone to approve or sign it is overdue after this many days; it is then marked in their tasks and on the start page."
                )
              } />
            </p>
          </div>
          <form id="step-days-form" phx-change="set_step_days" class="flex items-center gap-2">
            <input
              id="step-days"
              type="number"
              name="step_days"
              min="1"
              max="60"
              value={@step_days}
              phx-debounce="600"
              class="input input-sm w-20"
              aria-label={gettext("Days to approve or sign")}
            />
          </form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
