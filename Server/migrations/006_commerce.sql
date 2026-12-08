CREATE TABLE commerce_accounts (
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    account_id uuid NOT NULL,
    app_account_token uuid NOT NULL,
    next_period_at timestamptz,
    reconcile_requested_at timestamptz,
    PRIMARY KEY (environment, account_id),
    UNIQUE (environment, app_account_token),
    UNIQUE (environment, account_id, app_account_token)
);

CREATE TABLE commerce_purchase_origins (
    environment text NOT NULL,
    original_transaction_id text NOT NULL,
    account_id uuid NOT NULL,
    app_account_token uuid NOT NULL,
    kind text NOT NULL CHECK (kind IN ('subscription', 'purchase')),
    subscription_group text,
    renewal_signed_at timestamptz,
    will_auto_renew boolean,
    billing_retry boolean,
    next_reconcile_at timestamptz NOT NULL,
    last_verified_at timestamptz,
    reconcile_failure boolean NOT NULL DEFAULT false,
    reconcile_lease uuid,
    PRIMARY KEY (environment, original_transaction_id),
    UNIQUE (environment, original_transaction_id, account_id),
    FOREIGN KEY (environment, account_id, app_account_token)
        REFERENCES commerce_accounts (environment, account_id, app_account_token),
    CHECK ((kind = 'subscription') = (subscription_group IS NOT NULL))
);

CREATE INDEX commerce_origins_reconcile ON commerce_purchase_origins (environment, next_reconcile_at);
CREATE INDEX commerce_origins_account ON commerce_purchase_origins (environment, account_id);

CREATE TABLE commerce_transactions (
    environment text NOT NULL,
    transaction_id text NOT NULL,
    original_transaction_id text NOT NULL,
    account_id uuid NOT NULL,
    product_id text NOT NULL,
    kind text NOT NULL CHECK (kind IN ('subscription', 'purchase')),
    plan text NOT NULL CHECK (plan IN ('monthly', 'annual', 'credits')),
    subscription_group text,
    policy_version integer NOT NULL CHECK (policy_version > 0),
    credit_units integer NOT NULL CHECK (credit_units > 0),
    purchased_at timestamptz NOT NULL,
    expires_at timestamptz,
    observed_at timestamptz NOT NULL,
    observation_rank integer NOT NULL,
    state text NOT NULL CHECK (state IN ('purchased', 'refunded', 'revoked', 'upgraded')),
    state_revision integer NOT NULL CHECK (state_revision > 0),
    last_reversal_at timestamptz,
    delivery_receipt uuid NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (environment, transaction_id),
    UNIQUE (environment, transaction_id, account_id),
    FOREIGN KEY (environment, original_transaction_id, account_id)
        REFERENCES commerce_purchase_origins (environment, original_transaction_id, account_id),
    CHECK ((kind = 'subscription') = (expires_at IS NOT NULL)),
    CHECK ((kind = 'subscription') = (subscription_group IS NOT NULL)),
    CHECK (expires_at IS NULL OR expires_at > purchased_at)
);

CREATE INDEX commerce_transactions_account ON commerce_transactions (environment, account_id, purchased_at DESC);
CREATE INDEX commerce_transactions_origin ON commerce_transactions (environment, original_transaction_id);

CREATE TABLE commerce_transaction_requests (
    environment text NOT NULL,
    account_id uuid NOT NULL,
    request_key text NOT NULL,
    request_digest text NOT NULL,
    transaction_id text NOT NULL,
    PRIMARY KEY (environment, account_id, request_key),
    FOREIGN KEY (environment, transaction_id, account_id)
        REFERENCES commerce_transactions (environment, transaction_id, account_id)
);

CREATE TABLE commerce_service_periods (
    id uuid PRIMARY KEY,
    environment text NOT NULL,
    account_id uuid NOT NULL,
    subscription_group text NOT NULL,
    service_kind text NOT NULL,
    source_window_start timestamptz NOT NULL,
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    source_transaction_id text NOT NULL,
    policy_version integer NOT NULL CHECK (policy_version > 0),
    credit_units integer NOT NULL CHECK (credit_units > 0),
    closed boolean NOT NULL DEFAULT false,
    UNIQUE (environment, account_id, subscription_group, starts_at, service_kind),
    UNIQUE (environment, source_transaction_id, source_window_start, service_kind),
    FOREIGN KEY (environment, source_transaction_id, account_id)
        REFERENCES commerce_transactions (environment, transaction_id, account_id),
    CHECK (ends_at > starts_at)
);

CREATE INDEX commerce_periods_schedule ON commerce_accounts (environment, next_period_at)
    WHERE next_period_at IS NOT NULL;
CREATE INDEX commerce_periods_source ON commerce_service_periods (environment, source_transaction_id);

CREATE TABLE commerce_notification_inbox (
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    notification_id uuid NOT NULL,
    event jsonb NOT NULL,
    status text NOT NULL CHECK (status IN ('pending', 'processed', 'rejected')),
    received_at timestamptz NOT NULL DEFAULT now(),
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    error_code text,
    processed_at timestamptz,
    PRIMARY KEY (environment, notification_id)
);

CREATE INDEX commerce_notifications_pending ON commerce_notification_inbox (environment, next_attempt_at)
    WHERE status = 'pending';
