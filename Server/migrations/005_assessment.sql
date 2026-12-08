CREATE TABLE assessment_consents (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    idempotency_key text NOT NULL,
    request_fingerprint text NOT NULL,
    attempt_id uuid NOT NULL,
    task_kind text NOT NULL CHECK (task_kind IN ('writing', 'speaking')),
    input_hash text NOT NULL,
    policy_version integer NOT NULL CHECK (policy_version > 0),
    routing_fingerprint text NOT NULL,
    recipient_id text NOT NULL,
    purpose text NOT NULL,
    fields jsonb NOT NULL,
    media_ids jsonb NOT NULL,
    granted_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL,
    revoked_at timestamptz,
    UNIQUE (account_id, environment, idempotency_key)
);

CREATE TABLE assessment_inputs (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    consent_id uuid NOT NULL UNIQUE REFERENCES assessment_consents(id),
    idempotency_key text NOT NULL,
    request_fingerprint text NOT NULL,
    attempt_id uuid NOT NULL,
    task_kind text NOT NULL CHECK (task_kind IN ('writing', 'speaking')),
    input_hash text NOT NULL,
    policy_version integer NOT NULL CHECK (policy_version > 0),
    content_id text NOT NULL,
    content_version integer NOT NULL CHECK (content_version > 0),
    revision_id uuid,
    prompt text,
    response_text text,
    created_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL,
    purged_at timestamptz,
    UNIQUE (account_id, environment, idempotency_key),
    CHECK ((prompt IS NULL) = (purged_at IS NOT NULL)),
    CHECK ((response_text IS NULL) = (purged_at IS NOT NULL))
);

CREATE INDEX assessment_inputs_expiration
    ON assessment_inputs (expires_at, id) WHERE purged_at IS NULL;

CREATE TABLE assessment_jobs (
    id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    idempotency_key text NOT NULL,
    request_fingerprint text NOT NULL,
    input_id uuid NOT NULL UNIQUE REFERENCES assessment_inputs(id),
    consent_id uuid NOT NULL UNIQUE REFERENCES assessment_consents(id),
    attempt_id uuid NOT NULL,
    input_hash text NOT NULL,
    task_kind text NOT NULL CHECK (task_kind IN ('writing', 'speaking')),
    service_kind text NOT NULL,
    units integer NOT NULL CHECK (units > 0),
    policy_version integer NOT NULL CHECK (policy_version > 0),
    content_version integer NOT NULL CHECK (content_version > 0),
    rubric_version integer NOT NULL CHECK (rubric_version > 0),
    prompt_version integer NOT NULL CHECK (prompt_version > 0),
    routing_fingerprint text NOT NULL,
    recipient_id text NOT NULL,
    provider_model text NOT NULL,
    execution_state text NOT NULL CHECK (
        execution_state IN ('queued', 'dispatching', 'running', 'succeeded', 'failed', 'cancelled', 'outcomeUnknown', 'expired')
    ),
    metering_state text NOT NULL CHECK (metering_state IN ('reserved', 'settled', 'released', 'held')),
    created_at timestamptz NOT NULL,
    updated_at timestamptz NOT NULL,
    queue_deadline timestamptz NOT NULL,
    lease_epoch integer NOT NULL DEFAULT 0 CHECK (lease_epoch >= 0),
    lease_expires_at timestamptz,
    next_review_at timestamptz,
    resolution_deadline timestamptz,
    error_code text,
    report jsonb,
    UNIQUE (account_id, environment, idempotency_key),
    CHECK (
          (execution_state IN ('queued', 'dispatching', 'running') AND metering_state = 'reserved')
       OR (execution_state = 'outcomeUnknown' AND metering_state = 'held'
            AND next_review_at IS NOT NULL AND resolution_deadline IS NOT NULL)
       OR (execution_state = 'succeeded' AND metering_state = 'settled')
       OR (execution_state IN ('failed', 'cancelled', 'expired') AND metering_state = 'released')
    ),
    CHECK (report IS NULL OR execution_state = 'succeeded')
);

CREATE UNIQUE INDEX assessment_one_active_job
    ON assessment_jobs (account_id, environment)
    WHERE execution_state IN ('queued', 'dispatching', 'running', 'outcomeUnknown');
CREATE INDEX assessment_job_owner_order
    ON assessment_jobs (account_id, environment, created_at DESC, id);
CREATE INDEX assessment_job_claim
    ON assessment_jobs (environment, created_at, id) WHERE execution_state = 'queued';
CREATE INDEX assessment_job_lease
    ON assessment_jobs (environment, lease_expires_at, id)
    WHERE execution_state IN ('dispatching', 'running');
CREATE INDEX assessment_job_resolution
    ON assessment_jobs (environment, resolution_deadline, id) WHERE execution_state = 'outcomeUnknown';

CREATE TABLE assessment_provider_attempts (
    id uuid PRIMARY KEY,
    job_id uuid NOT NULL UNIQUE REFERENCES assessment_jobs(id) ON DELETE CASCADE,
    recipient_id text NOT NULL,
    model text NOT NULL,
    input_hash text NOT NULL,
    upstream_key text NOT NULL UNIQUE,
    provider_request_id text,
    state text NOT NULL CHECK (
        state IN ('dispatching', 'running', 'succeeded', 'failed', 'cancelled', 'outcomeUnknown', 'expired')
    ),
    created_at timestamptz NOT NULL,
    updated_at timestamptz NOT NULL,
    input_tokens integer CHECK (input_tokens >= 0),
    output_tokens integer CHECK (output_tokens >= 0),
    error_code text,
    elapsed_ms integer CHECK (elapsed_ms >= 0)
);

CREATE TABLE assessment_daily_admissions (
    environment text NOT NULL CHECK (environment IN ('sandbox', 'production')),
    utc_day date NOT NULL,
    admitted integer NOT NULL CHECK (admitted > 0),
    PRIMARY KEY (environment, utc_day)
);

ALTER TABLE usage_reservations
    ADD FOREIGN KEY (job_id) REFERENCES assessment_jobs(id) ON DELETE CASCADE;
ALTER TABLE usage_entries
    ADD FOREIGN KEY (job_id) REFERENCES assessment_jobs(id) ON DELETE CASCADE;
