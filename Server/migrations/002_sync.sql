CREATE TABLE sync_heads (
    account_id uuid PRIMARY KEY REFERENCES accounts(id),
    sync_epoch bigint NOT NULL DEFAULT 1 CHECK (sync_epoch > 0),
    committed_seq bigint NOT NULL DEFAULT 0 CHECK (committed_seq >= 0),
    retention_floor bigint NOT NULL DEFAULT 0 CHECK (retention_floor >= 0 AND retention_floor <= committed_seq)
);

CREATE TABLE sync_records (
    account_id uuid NOT NULL REFERENCES accounts(id),
    entity_type text NOT NULL,
    entity_id uuid NOT NULL,
    schema_version integer NOT NULL CHECK (schema_version > 0),
    server_revision bigint NOT NULL CHECK (server_revision > 0),
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    payload_hash bytea NOT NULL CHECK (octet_length(payload_hash) = 32),
    last_seq bigint NOT NULL CHECK (last_seq > 0),
    PRIMARY KEY (account_id, entity_type, entity_id)
);

CREATE TABLE draft_revisions (
    account_id uuid NOT NULL REFERENCES accounts(id),
    entity_type text NOT NULL CHECK (entity_type IN ('writingDraft','transcriptRevision')),
    entity_id uuid NOT NULL,
    revision_id uuid NOT NULL,
    parent_revision_id uuid,
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    payload_hash bytea NOT NULL CHECK (octet_length(payload_hash) = 32),
    was_branch boolean NOT NULL,
    server_revision bigint NOT NULL CHECK (server_revision > 0),
    PRIMARY KEY (account_id, entity_type, entity_id, revision_id),
    FOREIGN KEY (account_id, entity_type, entity_id, parent_revision_id)
        REFERENCES draft_revisions(account_id, entity_type, entity_id, revision_id)
);

CREATE TABLE entity_graveyard (
    account_id uuid NOT NULL REFERENCES accounts(id),
    entity_type text NOT NULL,
    entity_id uuid NOT NULL,
    schema_version integer NOT NULL CHECK (schema_version > 0),
    server_revision bigint NOT NULL CHECK (server_revision > 0),
    last_seq bigint NOT NULL CHECK (last_seq > 0),
    deleted_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, entity_type, entity_id)
);

CREATE TABLE sync_changes (
    account_id uuid NOT NULL REFERENCES accounts(id),
    sync_epoch bigint NOT NULL CHECK (sync_epoch > 0),
    seq bigint NOT NULL CHECK (seq > 0),
    entity_type text NOT NULL,
    entity_id uuid NOT NULL,
    schema_version integer NOT NULL CHECK (schema_version > 0),
    server_revision bigint NOT NULL CHECK (server_revision > 0),
    kind text NOT NULL CHECK (kind IN ('upsert','delete')),
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    PRIMARY KEY (account_id, sync_epoch, seq)
);

CREATE TABLE mutation_receipts (
    account_id uuid NOT NULL REFERENCES accounts(id),
    op_id uuid NOT NULL,
    request_hash bytea NOT NULL CHECK (octet_length(request_hash) = 32),
    result jsonb NOT NULL CHECK (jsonb_typeof(result) = 'object'),
    PRIMARY KEY (account_id, op_id)
);

CREATE TABLE client_states (
    account_id uuid NOT NULL REFERENCES accounts(id),
    client_instance_id uuid NOT NULL,
    last_seen_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, client_instance_id)
);

CREATE TABLE sync_snapshots (
    account_id uuid NOT NULL REFERENCES accounts(id),
    id uuid NOT NULL,
    sync_epoch bigint NOT NULL CHECK (sync_epoch > 0),
    high_watermark bigint NOT NULL CHECK (high_watermark >= 0),
    expires_at timestamptz NOT NULL,
    item_count integer NOT NULL CHECK (item_count >= 0),
    PRIMARY KEY (account_id, id)
);
CREATE INDEX sync_snapshots_expiry ON sync_snapshots(expires_at);

CREATE TABLE sync_snapshot_items (
    account_id uuid NOT NULL,
    snapshot_id uuid NOT NULL,
    position integer NOT NULL CHECK (position >= 0),
    item jsonb NOT NULL CHECK (jsonb_typeof(item) = 'object'),
    PRIMARY KEY (account_id, snapshot_id, position),
    FOREIGN KEY (account_id, snapshot_id) REFERENCES sync_snapshots(account_id, id) ON DELETE CASCADE
);

CREATE TABLE profile_imports (
    account_id uuid NOT NULL REFERENCES accounts(id),
    id uuid NOT NULL,
    source_profile_id uuid NOT NULL,
    local_sequence bigint NOT NULL CHECK (local_sequence >= 0),
    manifest_hash bytea NOT NULL CHECK (octet_length(manifest_hash) = 32),
    chunk_hashes text[] NOT NULL CHECK (cardinality(chunk_hashes) BETWEEN 1 AND 128),
    include_recordings boolean NOT NULL,
    include_private_resources boolean NOT NULL,
    status text NOT NULL CHECK (status IN ('prepared','uploading','committed')),
    receipt jsonb,
    started_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, id)
);

CREATE TABLE import_chunks (
    account_id uuid NOT NULL,
    import_id uuid NOT NULL,
    number integer NOT NULL CHECK (number BETWEEN 0 AND 127),
    sha256 text NOT NULL CHECK (length(sha256) = 64),
    operations jsonb NOT NULL CHECK (jsonb_typeof(operations) = 'array'),
    PRIMARY KEY (account_id, import_id, number),
    FOREIGN KEY (account_id, import_id) REFERENCES profile_imports(account_id, id) ON DELETE CASCADE
);

CREATE TABLE review_schedule_projections (
    account_id uuid NOT NULL REFERENCES accounts(id),
    card_id uuid NOT NULL,
    review_count integer NOT NULL CHECK (review_count > 0),
    due_at timestamptz NOT NULL,
    PRIMARY KEY (account_id, card_id)
);
