defmodule App.Secrets do
  @moduledoc """
  Resolves `App.Accounts.User`'s authentication secrets (JWT signing key,
  Google and OpenID Connect client credentials) from application env at runtime — see
  `config/runtime.exs` for where those env vars are required in prod, and
  `config/dev.exs`/`test.exs` for their dev/test placeholder values.
  """
  use AshAuthentication.Secret

  def secret_for([:authentication, :tokens, :signing_secret], App.Accounts.User, _opts, _context) do
    Application.fetch_env(:app, :token_signing_secret)
  end

  @names %{
    {:google, :client_id} => :google_client_id,
    {:google, :client_secret} => :google_client_secret,
    {:google, :redirect_uri} => :google_redirect_uri,
    {:oidc, :base_url} => :oidc_base_url,
    {:oidc, :client_id} => :oidc_client_id,
    {:oidc, :client_secret} => :oidc_client_secret,
    {:oidc, :redirect_uri} => :oidc_redirect_uri
  }

  def secret_for([:authentication, :strategies, strategy, name], App.Accounts.User, _opts, _ctx)
      when is_map_key(@names, {strategy, name}),
      do: Application.fetch_env(:app, @names[{strategy, name}])
end
