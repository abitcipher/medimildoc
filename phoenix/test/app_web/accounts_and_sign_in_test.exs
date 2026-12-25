defmodule AppWeb.AccountsAndSignInTest do
  @moduledoc "Accounts made by administrators, password links, and the sign-in services' switches."
  # Sets the service's client and the brand in the application environment.
  use AppWeb.ConnCase, async: false

  import App.Fixtures
  import Phoenix.LiveViewTest

  alias App.Accounts.{PersonLogin, Throttle, User}

  @password "correct horse battery"

  setup do
    Throttle.clear()

    values = [
      oidc_base_url: "http://127.0.0.1:9/oauth2/openid/app",
      oidc_client_id: "app",
      oidc_client_secret: "secret"
    ]

    previous = for {key, _} <- values, do: {key, Application.get_env(:app, key)}
    for {key, value} <- values, do: Application.put_env(:app, key, value)
    on_exit(fn -> for {key, value} <- previous, do: Application.put_env(:app, key, value) end)
    %{admin: user_fixture(:admin)}
  end

  defp set_password(token) do
    post(build_conn(), "/auth/user/password/reset", %{
      "user" => %{
        "reset_token" => token,
        "password" => @password,
        "password_confirmation" => @password
      }
    })
  end

  defp sign_in(login_id) do
    post(build_conn(), "/auth/user/password/sign_in", %{
      "user" => %{"login_id" => login_id, "password" => @password}
    })
  end

  defp token(url),
    do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("token")

  defp shown_link(view) do
    [url] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#password-link")
      |> LazyHTML.attribute("value")

    url
  end

  test "an administrator makes an account; its owner sets the password once and signs in", %{
    conn: conn,
    admin: admin
  } do
    {:ok, view, _} = conn |> authenticated_conn(admin) |> live(~p"/users")
    view |> element("#new-account") |> render_click()

    view
    |> form("#new-account-form", %{
      "account" => %{"email" => "New.Person@example.org", "name" => "New", "role" => "hr"}
    })
    |> render_submit()

    token = view |> shown_link() |> token()
    assert %User{role: :hr, name: "New"} = user = User.by_email("new.person@example.org")

    assert redirected_to(set_password(token)) == ~p"/"
    assert redirected_to(set_password(token)) == ~p"/sign-in/person/request"

    assert redirected_to(sign_in(" new.person@EXAMPLE.org ")) == ~p"/"
    assert redirected_to(sign_in("someone@example.org")) == ~p"/sign-in/person"

    # Linked to a person later, the PersonID works, and the address still does.
    person = person_fixture()
    record_fixture(person, :contact_info, %{"contactType" => "email", "value" => "x@demo.test"})

    user
    |> Ash.Changeset.for_update(:update_access, %{person_id: person.id})
    |> Ash.update!(authorize?: false)

    PersonLogin.request(person.person_id, "203.0.113.5")
    assert redirected_to(sign_in(person.person_id)) == ~p"/"
    assert redirected_to(sign_in("new.person@example.org")) == ~p"/"
  end

  test "an address that is taken or no address is refused", %{conn: conn, admin: admin} do
    {:ok, view, _} = conn |> authenticated_conn(admin) |> live(~p"/users")
    view |> element("#new-account") |> render_click()

    for email <- [to_string(admin.email), "nonsense"] do
      view
      |> form("#new-account-form", %{"account" => %{"email" => email, "role" => "viewer"}})
      |> render_submit()

      assert has_element?(view, "#new-account-form")
      refute has_element?(view, "#password-link")
    end
  end

  test "only those who manage users make accounts" do
    assert {:error, %Ash.Error.Forbidden{}} =
             Ash.create(User, %{email: "a@example.org", role: :admin},
               action: :create_account,
               actor: user_fixture(:hr)
             )
  end

  test "with second approval on, no administrator alone makes or takes over another", %{
    conn: conn,
    admin: admin
  } do
    Application.put_env(:app, :require_second_approval, true)
    on_exit(fn -> Application.delete_env(:app, :require_second_approval) end)
    other = user_fixture(:admin)

    {:ok, view, _} = conn |> authenticated_conn(admin) |> live(~p"/users")
    render_async(view, 2_000)
    refute has_element?(view, ~s(button[phx-click="password_link"][phx-value-id="#{other.id}"]))
    render_click(view, "password_link", %{"id" => other.id})
    refute has_element?(view, "#password-link")

    view |> element("#new-account") |> render_click()

    view
    |> form("#new-account-form", %{
      "account" => %{"email" => "second@example.org", "role" => "admin"}
    })
    |> render_submit()

    assert User.by_email("second@example.org").role == :viewer
    assert has_element?(view, "#access-requests", "second@example.org")
  end

  test "off (the default): no buttons, and the services' addresses lead back", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/sign-in")
    refute has_element?(view, "#sign-in-google")
    refute has_element?(view, "#sign-in-oidc")
    assert has_element?(view, "#person-sign-in-form")

    for service <- ["google", "oidc"], path <- ["", "/callback?code=x&state=y"] do
      conn = get(build_conn(), "/auth/user/#{service}#{path}")
      assert redirected_to(conn) == ~p"/sign-in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "switched off"
    end
  end

  test "the administrator switches them on; a silent service is said to be silent", %{
    conn: conn,
    admin: admin
  } do
    {:ok, view, _} = conn |> authenticated_conn(admin) |> live(~p"/settings")
    view |> element("#oidc-toggle") |> render_click()
    view |> element("#google-toggle") |> render_click()
    view |> form("#oidc-label-form", %{"oidc_label" => "Kanidm"}) |> render_change()

    {:ok, view, _} = live(build_conn(), ~p"/sign-in")
    assert has_element?(view, "#sign-in-google")
    assert has_element?(view, "#sign-in-oidc", "Sign in with Kanidm")

    {conn, log} = ExUnit.CaptureLog.with_log(fn -> get(build_conn(), "/auth/user/oidc") end)
    assert redirected_to(conn) == ~p"/sign-in"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "does not answer"
    refute log =~ "secret"
  end

  test "the installation's name and logo", %{conn: conn} do
    assert response(get(conn, ~p"/brand/logo"), 404)
    file = Path.join(System.tmp_dir!(), "brand-#{System.unique_integer([:positive])}.png")
    File.write!(file, "png")
    Application.put_env(:app, AppWeb.Brand, name: "CENTR", logo_file: file)

    on_exit(fn ->
      Application.delete_env(:app, AppWeb.Brand)
      File.rm(file)
    end)

    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ "CENTR"
    assert html =~ AppWeb.Brand.logo_path()
    assert response(get(build_conn(), AppWeb.Brand.logo_path()), 200) == "png"
  end

  test "bin/create_admin: an administrator with a link, for a new and for an existing account" do
    viewer = user_fixture(:viewer)

    for email <- ["first@example.org", to_string(viewer.email)] do
      System.put_env("ADMIN_EMAIL", email)
      output = ExUnit.CaptureIO.capture_io(fn -> App.Release.create_admin() end)
      System.delete_env("ADMIN_EMAIL")

      assert User.by_email(email).role == :admin
      [url] = Regex.run(~r{http\S+}, output)
      assert redirected_to(set_password(token(url))) == ~p"/"
    end
  end
end
