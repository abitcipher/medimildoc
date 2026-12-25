defmodule App.Accounts.ExternalSignInTest do
  @moduledoc "Sign-in with Google and through the organisation's service: existing accounts only."
  # Sets the service's client in the application environment.
  use App.DataCase, async: false

  import App.Fixtures

  alias App.Accounts.User
  alias AshAuthentication.{Info, Strategy}

  setup do
    values = [
      oidc_base_url: "https://id.example.org/oauth2/openid/app",
      oidc_client_id: "app",
      oidc_client_secret: "secret"
    ]

    previous = for {key, _} <- values, do: {key, Application.get_env(:app, key)}
    for {key, value} <- values, do: Application.put_env(:app, key, value)
    on_exit(fn -> for {key, value} <- previous, do: Application.put_env(:app, key, value) end)

    admin = user_fixture(:admin)
    :ok = App.Settings.put("auth.oidc", true, admin)
    %{admin: admin}
  end

  defp sign_in(sub, email, extra \\ %{}, strategy \\ :oidc) do
    info =
      Map.merge(
        %{"sub" => sub, "email" => email, "email_verified" => true, "name" => "From the service"},
        extra
      )

    Strategy.action(Info.strategy!(User, strategy), :register, %{
      "user_info" => info,
      "oauth_tokens" => %{"access_token" => "t", "token_type" => "Bearer"}
    })
  end

  defp account(email), do: Ash.Seed.seed!(User, %{email: email, name: "Set here", role: :hr})

  test "both are off by default", %{admin: admin} do
    account("hr@example.org")
    assert {:error, _} = sign_in("g", "hr@example.org", %{}, :google)

    :ok = App.Settings.put("auth.oidc", false, admin)
    assert {:error, _} = sign_in("k", "hr@example.org")
  end

  test "an existing account signs in; its name and access stay", %{admin: admin} do
    :ok = App.Settings.put("auth.google", true, admin)
    hr = account("hr@example.org")

    for strategy <- [:oidc, :google] do
      assert {:ok, user} = sign_in("k", "HR@Example.org", %{}, strategy)
      assert {user.id, user.role, user.name} == {hr.id, :hr, "Set here"}
      assert user.__metadata__.token
    end

    assert %{oidc?: true, google?: true} = Ash.load!(hr, [:oidc?, :google?], authorize?: false)
  end

  test "an unknown person is refused and gets no account" do
    assert {:error, _} = sign_in("s", "stranger@example.org")
    refute User.by_email("stranger@example.org")
  end

  test "once linked, the service's identifier counts, not the address" do
    hr = account("hr@example.org")
    other = account("other@example.org")
    assert {:ok, _} = sign_in("k", "hr@example.org")

    # The address changed in the service, even to somebody else's here.
    assert {:ok, %{id: id}} = sign_in("k", "other@example.org")
    assert id == hr.id
    # Another person of the service who got that address does not take the account over.
    assert {:error, _} = sign_in("k2", "hr@example.org")
    assert {:ok, %{id: id}} = sign_in("o", "other@example.org")
    assert id == other.id
  end

  test "an unverified address or none does not link" do
    account("hr@example.org")
    assert {:error, _} = sign_in("k", "hr@example.org", %{"email_verified" => false})
    assert {:error, _} = sign_in("k", "hr@example.org", %{"email_verified" => nil})
    assert {:error, _} = sign_in("k", nil)
  end
end
