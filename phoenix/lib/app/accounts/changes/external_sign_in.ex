defmodule App.Accounts.Changes.ExternalSignIn do
  @moduledoc """
  Who may sign in with Google (`strategy: :google`) or through the
  organisation's own service (`strategy: :oidc`), once an administrator has
  switched it on (`App.Settings`; both off by default): only people who
  already have an account here. The service proves who somebody is; the
  account, its name and access stay as set here, and none is ever created.

  The first sign-in finds the account by the verified e-mail address and
  links the two; from then on the service's own identifier (`sub`) counts,
  whatever happens to the address there.
  """
  use Ash.Resource.Change

  alias App.Accounts.User
  alias AshAuthentication.Info
  alias AshAuthentication.Strategy.OAuth2.UserResolver

  @impl true
  def change(changeset, opts, _context) do
    info = Ash.Changeset.get_argument(changeset, :user_info) || %{}

    case decide(opts[:strategy], info) do
      {:ok, user} ->
        Ash.Changeset.change_attributes(changeset, %{
          email: user.email,
          name: user.name,
          role: user.role,
          profiles: user.profiles
        })

      {:error, message} ->
        Ash.Changeset.add_error(changeset, field: :email, message: message)
    end
  end

  # The switch also stops a sign-in begun before it was switched off.
  defp decide(strategy, info) do
    if on?(strategy),
      do: linked(strategy, info["sub"]) || by_email(info),
      else: {:error, "this sign-in is switched off"}
  end

  defp on?(:google), do: App.Settings.google_login?()
  defp on?(:oidc), do: App.Settings.oidc_login?()

  defp linked(strategy, sub) when is_binary(sub) and sub != "" do
    case UserResolver.fetch_identity(Info.strategy!(User, strategy), sub) do
      {:ok, identity} -> {:ok, Ash.get!(User, identity.user_id, authorize?: false)}
      :error -> nil
    end
  end

  defp linked(_strategy, _sub), do: nil

  defp by_email(%{"email" => email, "email_verified" => verified})
       when is_binary(email) and verified in [true, "true"] do
    case User.by_email(email) do
      nil -> {:error, "there is no account for this address; ask an administrator"}
      user -> {:ok, user}
    end
  end

  defp by_email(_info), do: {:error, "the service has not verified this e-mail address"}
end
