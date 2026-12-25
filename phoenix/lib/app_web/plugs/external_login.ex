defmodule AppWeb.Plugs.ExternalLogin do
  @moduledoc """
  Sign-in with Google and through the organisation's own service (OpenID
  Connect) as options (`App.Settings.google_login?/0`, `oidc_login?/0`).
  While one is off its addresses lead back to the sign-in page;
  `App.Accounts.Changes.ExternalSignIn` refuses as well.
  """
  use AppWeb, :verified_routes
  use Gettext, backend: AppWeb.Gettext

  import Phoenix.Controller, only: [put_flash: 3, redirect: 2]
  import Plug.Conn

  def init(opts), do: opts

  def call(%{path_info: ["auth", "user", "google" | _]} = conn, _opts),
    do: check(conn, App.Settings.google_login?())

  def call(%{path_info: ["auth", "user", "oidc" | _]} = conn, _opts),
    do: check(conn, App.Settings.oidc_login?())

  def call(conn, _opts), do: conn

  defp check(conn, true), do: conn

  defp check(conn, false) do
    conn
    |> put_flash(:error, gettext("This way to sign in is switched off."))
    |> redirect(to: ~p"/sign-in")
    |> halt()
  end
end
