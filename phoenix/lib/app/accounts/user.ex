defmodule App.Accounts.User do
  @moduledoc """
  A user of the standalone forms UI (`/people`, `/organizations`,
  `/positions`): signs in with a password (PersonID or e-mail), and, where
  switched on, through the organisation's service or Google; three-tier
  `role` (`:admin`/`:hr`/`:viewer`). Unrelated to `App.SheetsToken`:
  that HMAC token authenticates the *embedded* `/sheets` LiveView
  session inside the Google Sheets sidebar, a completely different trust
  boundary with no login screen at all (identity comes from
  `Session.getActiveUser()` inside the Apps Script sandbox). This resource
  is the one that actually logs a human into a browser session.

  Sessions are JWTs (`authentication.tokens`, via `AshAuthentication`/
  `Joken`), not Phoenix's default cookie-session mechanism — a deliberate
  choice, not just AshAuthentication's default: the user wants a future
  path to an external gateway (Envoy + OPA or similar) fronting
  authentication/authorization as its own service, and a self-contained,
  independently-verifiable JWT is what makes that swap possible later
  without restructuring this app. `AppWeb.LiveUserAuth` (installer-generated
  `on_mount` hooks, wired into the router's `:authenticated_routes`
  live_session) is the single seam where that swap would happen — it's the
  only place that decides how `current_user` gets into `socket.assigns`,
  so pointing it at a gateway-issued JWT later touches no LiveView code.
  """
  use Ash.Resource,
    otp_app: :app,
    domain: App.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshAuthentication]

  require Ash.Query

  alias App.Accounts.UiPreferences

  postgres do
    table "users"
    repo App.Repo

    references do
      # Deleting a person unlinks their account rather than deleting it.
      reference :person, on_delete: :nilify
    end
  end

  policies do
    bypass AshAuthentication.Checks.AshAuthenticationInteraction do
      authorize_if always()
    end

    # Any signed-in user can read the user list (needed to render e.g. a
    # manager's name next to a Person) — but only an admin can change
    # anyone's role. The sign-in strategies' own creates are handled
    # entirely by the bypass above (no actor exists yet), so they are never
    # subject to this block.
    policy action_type(:read) do
      authorize_if actor_present()
    end

    policy action([:create_account, :update_access]) do
      authorize_if {App.Access.Checks.HasPermission, permission: "users.manage"}
    end

    # Interface settings: each user only their own.
    policy action(:update_preferences) do
      authorize_if expr(id == ^actor(:id))
    end
  end

  authentication do
    add_ons do
      log_out_everywhere do
        apply_on_password_change? true
      end
    end

    tokens do
      enabled? true
      token_resource App.Accounts.Token
      signing_secret App.Secrets
      store_all_tokens? true
      require_token_presence_for_authentication? true
    end

    strategies do
      google do
        client_id App.Secrets
        client_secret App.Secrets
        redirect_uri App.Secrets
        identity_resource App.Accounts.UserIdentity
        trust_email_verified? true
        registration_enabled? true
      end

      # The organisation's own sign-in service (OpenID Connect; Kanidm signs
      # with ES256). Its administrators set the addresses: a verified one
      # links to the account here (App.Accounts.Changes.ExternalSignIn).
      oidc do
        client_id App.Secrets
        client_secret App.Secrets
        base_url App.Secrets
        redirect_uri App.Secrets
        authorization_params scope: "email profile"
        code_verifier true
        id_token_signed_response_alg "ES256"
        identity_resource App.Accounts.UserIdentity
        trust_email_verified? true
        registration_enabled? true
      end

      # docs/design/events-and-person-login.md: PersonID + password. No
      # self-registration — the account comes from App.Accounts.PersonLogin,
      # the password from the e-mailed single-use link (the reset flow).
      password :password do
        identity_field :login_id
        hashed_password_field :hashed_password
        registration_enabled? false

        resettable do
          sender App.Accounts.SetPasswordSender
          token_lifetime {30, :minutes}
          request_password_reset_action_name :request_password_reset_token
          password_reset_action_name :password_reset_with_password
        end
      end
    end
  end

  attributes do
    # See App.People.Assignment for why uuid_v7 (project-wide convention).
    uuid_v7_primary_key :id

    attribute :email, :ci_string do
      allow_nil? false
      public? true
    end

    attribute :name, :string do
      allow_nil? true
      public? true
    end

    # three tiers, uniform across the whole People domain
    # (no per-kind exceptions yet, e.g. PersonRecord's :medical_condition —
    # deferred until a real need shows up, same call as AC/35-D/2000).
    # Defaults to :viewer (least privilege) — the first real admin has to be
    # promoted by hand once, via remote console, which
    # is deliberate: no auto-promote-first-user heuristic baked into this
    # action (explicit over implicit), since that would
    # silently hand admin to whoever happens to sign in first, including by
    # accident during testing.
    attribute :role, :atom do
      allow_nil? false
      public? true
      default :viewer
      constraints one_of: App.Access.roles()
    end

    # Access profiles on top of the base role (docs/design/access-control-
    # phase1.md): each adds a bundle of permissions declared in
    # priv/access_profiles.json. Empty by default.
    attribute :profiles, {:array, :atom} do
      allow_nil? false
      public? true
      default []
      constraints items: [one_of: App.Access.profiles()]
    end

    # docs/design/events-and-person-login.md: the sign-in name for a
    # password — the linked person's PersonID (App.Accounts.PersonLogin), or
    # the e-mail address of an account an administrator made. The address
    # is accepted at sign-in either way (PersonLogin.login_id/1).
    attribute :login_id, :ci_string do
      allow_nil? true
      public? true
    end

    attribute :hashed_password, :string do
      allow_nil? true
      sensitive? true
    end

    # When the account last signed in (any method), for the users list.
    attribute :last_sign_in_at, :utc_datetime_usec do
      allow_nil? true
      public? true
    end

    # Interface settings (App.Accounts.UiPreferences): how forms are shown
    # on narrow and wide screens. The user's own, changed only through
    # :update_preferences.
    attribute :ui_preferences, :map do
      allow_nil? false
      public? true
      default %{}
    end
  end

  relationships do
    has_many :identities, App.Accounts.UserIdentity

    # The Person this account belongs to (docs/design/access-control-phase2.md
    # Set explicitly by users.manage; a user's unit and clearance come
    # from it.
    belongs_to :person, App.People.Person do
      allow_nil? true
      public? true
    end
  end

  actions do
    defaults [:read]

    read :get_by_subject do
      description "Get a user by the subject claim in a JWT"
      argument :subject, :string, allow_nil?: false
      get? true
      prepare AshAuthentication.Preparations.FilterBySubject
    end

    # Sign-in with Google and through the organisation's service: an upsert
    # on the e-mail only because the strategies need one — the change lets
    # existing accounts through, unchanged. `user_info`/`oauth_tokens` come
    # from the strategy, not from the client.
    create :register_with_google do
      argument :user_info, :map, allow_nil?: false, sensitive?: true
      argument :oauth_tokens, :map, allow_nil?: false, sensitive?: true
      upsert? true
      upsert_identity :unique_email
      upsert_fields [:name]

      change {App.Accounts.Changes.ExternalSignIn, strategy: :google}
      change AshAuthentication.GenerateTokenChange
      # Persists the provider's iss/sub identity claims (App.Accounts.UserIdentity).
      change AshAuthentication.Strategy.OAuth2.IdentityChange
    end

    create :register_with_oidc do
      argument :user_info, :map, allow_nil?: false, sensitive?: true
      argument :oauth_tokens, :map, allow_nil?: false, sensitive?: true
      upsert? true
      upsert_identity :unique_email
      upsert_fields [:name]

      change {App.Accounts.Changes.ExternalSignIn, strategy: :oidc}
      change AshAuthentication.GenerateTokenChange
      change AshAuthentication.Strategy.OAuth2.IdentityChange
    end

    # An account made by an administrator (users.manage) or on the server
    # (App.Release.create_admin). It signs in with its e-mail address; the
    # password is set through App.Accounts.password_link/1.
    create :create_account do
      accept [:email, :name, :role]

      validate match(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/),
        message: "must be an e-mail address"

      change fn changeset, _context ->
        Ash.Changeset.change_attribute(
          changeset,
          :login_id,
          Ash.Changeset.get_attribute(changeset, :email)
        )
      end

      # The confirmation to the new account (App.Notify), and the event.
      change App.Notify.Changes.Registration
    end

    # users.manage only (see policies above) — the one seam for changing
    # anyone's access. `role` and `profiles` are deliberately excluded from
    # every other action (there's no generic :update here at all) so they
    # can never change as a side effect of some other operation.
    update :update_access do
      # The access event needs the changed attributes.
      require_atomic? false
      accept [:role, :profiles, :person_id]

      # docs/design/events-and-person-login.md: who changed whose access.
      change after_action(fn changeset, user, context ->
               if Ash.Changeset.changing_attribute?(changeset, :role) or
                    Ash.Changeset.changing_attribute?(changeset, :profiles) do
                 App.EventLog.emit(
                   "hrda.accounts.access.changed",
                   %{role: user.role, profiles: user.profiles},
                   actor: context.actor,
                   subject: "user/#{user.id}"
                 )
               end

               {:ok, user}
             end)
    end

    # The password set through the e-mailed link: at least 12
    # characters, typed twice; the link works once (the strategy revokes
    # it). Mirrors the action the strategy would build, with a longer
    # minimum.
    update :password_reset_with_password do
      require_atomic? false
      argument :reset_token, :string, allow_nil?: false, sensitive?: true

      argument :password, :string do
        allow_nil? false
        sensitive? true
        constraints min_length: 12, max_length: 200
      end

      argument :password_confirmation, :string, allow_nil?: false, sensitive?: true

      validate AshAuthentication.Strategy.Password.ResetTokenValidation
      validate AshAuthentication.Strategy.Password.PasswordConfirmationValidation
      change AshAuthentication.Strategy.Password.HashPasswordChange
      change AshAuthentication.GenerateTokenChange
      metadata :token, :string, allow_nil?: false
    end

    # An account for a person asking to sign in with their PersonID
    # (App.Accounts.PersonLogin, run as the system): the minimal role.
    create :create_for_person do
      accept [:email, :login_id, :person_id]
      change set_attribute(:role, :person)
    end

    # The PersonID of an existing linked account (App.Accounts.PersonLogin).
    update :set_login_id do
      accept [:login_id]
    end

    update :signed_in do
      accept []
      change set_attribute(:last_sign_in_at, &DateTime.utc_now/0)
    end

    # The user's own interface settings; unknown keys and values are dropped.
    update :update_preferences do
      require_atomic? false
      accept [:ui_preferences]

      change fn changeset, _context ->
        prefs = Ash.Changeset.get_attribute(changeset, :ui_preferences)

        Ash.Changeset.force_change_attribute(
          changeset,
          :ui_preferences,
          UiPreferences.normalize(prefs)
        )
      end
    end
  end

  identities do
    identity :unique_email, [:email]
    # One account per person.
    identity :unique_person, [:person_id]
    identity :unique_login_id, [:login_id]
  end

  aggregates do
    # Signed in at least once with Google, or through the organisation's service.
    exists :google?, :identities do
      public? true
      filter expr(strategy == "google")
    end

    exists :oidc?, :identities do
      public? true
      filter expr(strategy == "oidc")
    end
  end

  calculations do
    # Whether a password is set (the hash itself never leaves the resource).
    calculate :password_set?, :boolean, expr(not is_nil(hashed_password)) do
      public? true
    end
  end

  @doc "The account with this e-mail address, or nil (asked as the system)."
  @spec by_email(String.t()) :: Ash.Resource.Record.t() | nil
  def by_email(email) do
    __MODULE__
    |> Ash.Query.filter(email == ^String.trim(email))
    |> Ash.read_one!(authorize?: false)
  end
end
