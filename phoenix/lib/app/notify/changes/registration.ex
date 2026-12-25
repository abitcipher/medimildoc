defmodule App.Notify.Changes.Registration do
  @moduledoc """
  The registration confirmation (user, 2026-09-30): the making of
  a new account sends `:registration` to it — in the app and to its
  sign-in e-mail — without any subscription — and writes the event
  `hrda.accounts.user.created`.
  """
  use Ash.Resource.Change

  alias App.Notify.Emitter

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.after_action(changeset, fn _changeset, user ->
      Emitter.emit(:registration, [user.id])

      # docs/design/events-and-person-login.md: a new account is an event.
      App.EventLog.emit("hrda.accounts.user.created", %{method: "administrator", role: user.role},
        actor: context.actor,
        subject: "user/#{user.id}"
      )

      {:ok, user}
    end)
  end
end
