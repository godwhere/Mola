CREATE TABLE accounts (
    id uuid PRIMARY KEY,
    status text NOT NULL CHECK (status IN ('active','deleting','deleted')),
    auth_epoch integer NOT NULL DEFAULT 1 CHECK (auth_epoch > 0),
    created_at timestamptz NOT NULL DEFAULT now(),
    deleted_at timestamptz
);

CREATE TABLE external_identities (
    provider text NOT NULL CHECK (provider IN ('apple','local')),
    issuer text NOT NULL,
    client_namespace text NOT NULL,
    subject_hash bytea NOT NULL CHECK (octet_length(subject_hash) = 32),
    account_id uuid NOT NULL REFERENCES accounts(id),
    encrypted_grant bytea,
    last_verified_at timestamptz NOT NULL DEFAULT now(),
    retired_at timestamptz,
    PRIMARY KEY (provider, issuer, client_namespace, subject_hash)
);
CREATE INDEX external_identities_account ON external_identities(account_id);

CREATE TABLE auth_challenges (
    id uuid PRIMARY KEY,
    purpose text NOT NULL CHECK (purpose IN ('signIn','reauthenticate','link')),
    client_id text NOT NULL,
    account_id uuid REFERENCES accounts(id),
    session_id uuid,
    nonce_hash bytea NOT NULL CHECK (octet_length(nonce_hash) = 32),
    state_hash bytea NOT NULL CHECK (octet_length(state_hash) = 32),
    expires_at timestamptz NOT NULL,
    consumed_at timestamptz,
    CHECK ((purpose = 'signIn') = (account_id IS NULL AND session_id IS NULL))
);
CREATE INDEX auth_challenges_expiry ON auth_challenges(expires_at);

CREATE TABLE apple_code_uses (
    code_hash bytea PRIMARY KEY CHECK (octet_length(code_hash) = 32),
    expires_at timestamptz NOT NULL
);

CREATE TABLE apple_notification_receipts (
    jti_hash bytea PRIMARY KEY CHECK (octet_length(jti_hash) = 32),
    recorded_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE sessions (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id),
    auth_epoch integer NOT NULL CHECK (auth_epoch > 0),
    generation integer NOT NULL DEFAULT 1 CHECK (generation > 0),
    authenticated_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL,
    revoked_at timestamptz,
    UNIQUE (account_id, id)
);
CREATE INDEX sessions_account ON sessions(account_id);

CREATE TABLE session_tokens (
    token_hash bytea PRIMARY KEY CHECK (octet_length(token_hash) = 32),
    session_id uuid NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('access','refresh')),
    generation integer NOT NULL CHECK (generation > 0),
    expires_at timestamptz NOT NULL,
    consumed_at timestamptz,
    UNIQUE (session_id, kind, generation)
);

CREATE TABLE deletion_jobs (
    id uuid PRIMARY KEY,
    account_id uuid UNIQUE NOT NULL REFERENCES accounts(id),
    idempotency_key uuid NOT NULL,
    requested_at timestamptz NOT NULL DEFAULT now(),
    receipt_expires_at timestamptz NOT NULL,
    status text NOT NULL CHECK (status IN ('pending','completed')),
    retry_at timestamptz NOT NULL DEFAULT now(),
    lease_until timestamptz,
    lease_token uuid,
    failure_count integer NOT NULL DEFAULT 0 CHECK (failure_count >= 0),
    completed_at timestamptz
);
CREATE INDEX deletion_jobs_schedule ON deletion_jobs(retry_at);
