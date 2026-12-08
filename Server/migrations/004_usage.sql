CREATE TABLE usage_grants (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    service_kind text NOT NULL,
    source_kind text NOT NULL CHECK (source_kind IN ('subscription', 'purchase', 'starter', 'compensation')),
    source_id text NOT NULL,
    policy_version integer NOT NULL CHECK (policy_version > 0),
    valid_from timestamptz NOT NULL,
    expires_at timestamptz,
    units integer NOT NULL CHECK (units > 0),
    reserved integer NOT NULL DEFAULT 0 CHECK (reserved >= 0),
    settled integer NOT NULL DEFAULT 0 CHECK (settled >= 0),
    revoked_at timestamptz,
    revoked_units integer NOT NULL DEFAULT 0 CHECK (revoked_units >= 0),
    created_at timestamptz NOT NULL,
    UNIQUE (account_id, environment, service_kind, source_kind, source_id),
    CHECK (settled + reserved + revoked_units <= units),
    CHECK (revoked_at IS NOT NULL OR revoked_units = 0),
    CHECK (expires_at IS NULL OR expires_at > valid_from),
    CHECK (source_kind <> 'purchase' OR expires_at IS NULL),
    CHECK (source_kind <> 'subscription' OR expires_at IS NOT NULL)
);

CREATE UNIQUE INDEX usage_purchase_source_once
    ON usage_grants (environment, service_kind, source_id) WHERE source_kind = 'purchase';
CREATE INDEX usage_grants_owner_lookup
    ON usage_grants (account_id, environment, service_kind);

CREATE TABLE usage_reservations (
    id uuid PRIMARY KEY,
    job_id uuid NOT NULL,
    grant_id uuid NOT NULL REFERENCES usage_grants(id) ON DELETE CASCADE,
    units integer NOT NULL CHECK (units > 0),
    created_at timestamptz NOT NULL,
    final_state text CHECK (final_state IN ('settled', 'released')),
    finalized_at timestamptz,
    UNIQUE (job_id, grant_id),
    CHECK ((final_state IS NULL) = (finalized_at IS NULL))
);

CREATE INDEX usage_active_reservations_by_grant
    ON usage_reservations (grant_id, job_id) WHERE final_state IS NULL;

CREATE TABLE usage_entries (
    id uuid PRIMARY KEY,
    grant_id uuid NOT NULL REFERENCES usage_grants(id) ON DELETE CASCADE,
    job_id uuid,
    reservation_id uuid REFERENCES usage_reservations(id) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('grant', 'reserve', 'settle', 'release', 'revoke', 'restore', 'periodBoundary')),
    units integer NOT NULL CHECK (units >= 0),
    effect_key text NOT NULL,
    created_at timestamptz NOT NULL,
    UNIQUE (grant_id, effect_key),
    CHECK ((reservation_id IS NOT NULL) = (kind IN ('reserve', 'settle', 'release')))
);

CREATE UNIQUE INDEX usage_one_terminal_entry
    ON usage_entries (reservation_id) WHERE kind IN ('settle', 'release');
CREATE INDEX usage_entries_grant_order ON usage_entries (grant_id, created_at DESC, id);
