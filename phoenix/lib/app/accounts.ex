defmodule App.Accounts do
  @moduledoc """
  Ash domain for authentication  — who can sign into the
  standalone forms UI. See `App.Accounts.User`'s moduledoc for how this
  relates to (and is deliberately separate from) `App.SheetsToken`'s
  embedded-`/sheets`-session auth .
  """
  use Ash.Domain,
    otp_app: :app

  resources do
    resource App.Accounts.AccessRequest
    resource App.Accounts.Token
    resource App.Accounts.User
    resource App.Accounts.UserIdentity
  end

  @doc """
  A link with which the account's owner sets the password, for the
  administrator (`actor`; nil on the server itself) to pass on: works once,
  for 24 hours (`AppWeb.SignInLive`, `:password`). An account without a
  sign-in name gets its e-mail address as one.
  """
  @spec password_link(Ash.Resource.Record.t(), Ash.Resource.Record.t() | nil) :: String.t()
  def password_link(user, actor) do
    user = sign_in_name(user)

    App.EventLog.emit("hrda.auth.password_link.created", %{},
      actor: actor,
      subject: "user/#{user.id}"
    )

    {:ok, token, _claims} =
      AshAuthentication.Jwt.token_for_user(user, %{"act" => "password_reset_with_password"},
        token_lifetime: {24, :hours}
      )

    AppWeb.Endpoint.url() <> "/sign-in/person/password?token=" <> URI.encode_www_form(token)
  end

  defp sign_in_name(%{login_id: nil} = user) do
    user
    |> Ash.Changeset.for_update(:set_login_id, %{login_id: user.email})
    |> Ash.update!(authorize?: false)
  end

  defp sign_in_name(user), do: user
end
