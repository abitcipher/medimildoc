defmodule AppWeb.AuthController do
  @moduledoc """
  Handles the outcome of every `AshAuthentication.Phoenix` auth route
  (`/auth/user/google`, `/auth/user/oidc`, `/auth/user/password/...`,
  `/sign-out`) —
  installer-generated, extended for docs/design/events-and-person-login.md:

  - every sign-in, failure and sign-out is an access event
    (`App.EventLog`), with the client address (`AppWeb.ClientIp`);
  - PersonID + password: five failures for one PersonID in 15
    minutes, or 30 from one address, lock it for 15 minutes
    (`App.Accounts.Throttle`); while locked even the right password does
    not sign in, and the answer is the same as for a wrong one;
  - setting the password through the e-mailed link signs the person in
    (`{:password, :reset}`, event `hrda.auth.password.set`);
  - the session remembers when it signed in (`:signed_in_at`), which tells
    a fresh sign-in for confirming an action.
  """
  use AppWeb, :controller
  use AshAuthentication.Phoenix.Controller

  alias App.Accounts.{PersonLogin, Throttle}
  alias App.Search.Digest

  require Logger

  @login_limit 5
  @ip_limit 30
  @window_s 15 * 60

  def success(conn, {:password, :sign_in} = activity, user, token) do
    ip = AppWeb.ClientIp.of(conn)
    digest = login_digest(conn)

    if Throttle.locked_until({:login, digest}) || Throttle.locked_until({:ip, ip}) do
      App.EventLog.emit("hrda.auth.sign_in.failed", %{
        method: "person_id",
        reason: "locked",
        ip: ip,
        login_digest: digest
      })

      locked(conn)
    else
      Throttle.reset({:login, digest})
      sign_in(conn, activity, user, token)
    end
  end

  def success(conn, {:password, :reset} = activity, user, token) do
    App.EventLog.emit("hrda.auth.password.set", %{ip: AppWeb.ClientIp.of(conn)},
      actor: user,
      subject: "user/#{user.id}"
    )

    sign_in(conn, activity, user, token)
  end

  def success(conn, activity, user, token), do: sign_in(conn, activity, user, token)

  defp sign_in(conn, activity, user, _token) do
    return_to = get_session(conn, :return_to) || ~p"/"

    message =
      case activity do
        {:password, :reset} -> gettext("Your password is set. You are signed in.")
        _ -> gettext("You are now signed in")
      end

    App.EventLog.emit(
      "hrda.auth.session.started",
      %{method: method(activity), ip: AppWeb.ClientIp.of(conn)},
      actor: user,
      subject: "user/#{user.id}"
    )

    user
    |> Ash.Changeset.for_update(:signed_in, %{})
    |> Ash.update(authorize?: false)

    conn
    |> delete_session(:return_to)
    |> put_session(:signed_in_at, System.system_time(:second))
    |> store_in_session(user)
    |> assign(:current_user, user)
    |> put_flash(:info, message)
    |> redirect(to: return_to)
  end

  def failure(conn, {:password, :sign_in}, _reason) do
    ip = AppWeb.ClientIp.of(conn)
    digest = login_digest(conn)

    App.EventLog.emit("hrda.auth.sign_in.failed", %{
      method: "person_id",
      reason: "bad_credentials",
      ip: ip,
      login_digest: digest
    })

    login = Throttle.fail({:login, digest}, @login_limit, @window_s)
    address = Throttle.fail({:ip, ip}, @ip_limit, @window_s)

    for {scope, {:locked, until}} <- [login: login, ip: address] do
      App.EventLog.emit("hrda.auth.sign_in.locked", %{
        scope: to_string(scope),
        ip: ip,
        login_digest: digest,
        until: DateTime.to_iso8601(until)
      })
    end

    if login != :ok or address != :ok do
      locked(conn)
    else
      conn
      |> put_flash(:error, gettext("Wrong sign-in name or password."))
      |> redirect(to: ~p"/sign-in/person")
    end
  end

  # The set-password link: expired, used already, or the password refused.
  def failure(conn, {:password, :reset}, _reason) do
    App.EventLog.emit("hrda.auth.sign_in.failed", %{
      method: "person_id",
      reason: "bad_link",
      ip: AppWeb.ClientIp.of(conn)
    })

    conn
    |> put_flash(
      :error,
      gettext("The link has expired or was used already. Ask for a new one.")
    )
    |> redirect(to: ~p"/sign-in/person/request")
  end

  def failure(conn, activity, reason) do
    # Why it failed is for the server's log only.
    Logger.warning("sign-in with #{method(activity)} refused: #{explain(reason)}")
    silent? = silent?(reason)

    App.EventLog.emit("hrda.auth.sign_in.failed", %{
      method: method(activity),
      reason: if(silent?, do: "provider_silent", else: "provider_error"),
      ip: AppWeb.ClientIp.of(conn)
    })

    message =
      if silent? do
        gettext(
          "The sign-in service does not answer. Try again in a minute, or sign in with your password here."
        )
      else
        # The same answer whatever failed, so it does not tell which accounts exist.
        gettext(
          "You could not be signed in. Ask an administrator whether you have an account here."
        )
      end

    conn |> put_flash(:error, message) |> redirect(to: ~p"/sign-in")
  end

  # The service is down or restarting, so the person's account is not the question.
  defp silent?(%Assent.ServerUnreachableError{}), do: true
  defp silent?(%{response: %{status: status}}) when status >= 500, do: true
  defp silent?(%{caused_by: cause}), do: silent?(cause)
  defp silent?(%{error: error}), do: silent?(error)
  defp silent?(%{errors: errors}) when is_list(errors), do: Enum.any?(errors, &silent?/1)
  defp silent?(_reason), do: false

  # Without the values: a refused sign-in's error may carry tokens.
  defp explain(%{caused_by: %{} = cause}) when not is_struct(cause),
    do: explain(cause[:error] || cause[:message] || cause)

  defp explain(%{errors: [_ | _] = errors}), do: Enum.map_join(errors, "; ", &explain/1)
  defp explain(%{message: message}) when is_binary(message), do: message
  defp explain(message) when is_binary(message), do: message
  defp explain(%struct{}), do: inspect(struct)
  defp explain(_reason), do: "no reason given"

  def sign_out(conn, _params) do
    return_to = get_session(conn, :return_to) || ~p"/"

    if user = conn.assigns[:current_user] do
      App.EventLog.emit("hrda.auth.session.ended", %{ip: AppWeb.ClientIp.of(conn)},
        actor: user,
        subject: "user/#{user.id}"
      )
    end

    conn
    |> clear_session(:app)
    |> put_flash(:info, gettext("You are now signed out"))
    |> redirect(to: return_to)
  end

  defp locked(conn) do
    conn
    |> put_flash(
      :error,
      gettext("Too many failed attempts. Try again in 15 minutes.")
    )
    |> redirect(to: ~p"/sign-in/person")
  end

  # The attempted PersonID, as its digest (never stored as typed).
  defp login_digest(conn) do
    conn.params
    |> get_in(["user", "login_id"])
    |> PersonLogin.login_id()
    |> Digest.digest()
  end

  # The sign-in method in access events: google, oidc (the organisation's
  # service), or a password (PersonID or e-mail).
  defp method({:password, _phase}), do: "person_id"
  defp method({strategy, _phase}), do: to_string(strategy)
  defp method(_activity), do: "unknown"
end
