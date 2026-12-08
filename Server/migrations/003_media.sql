CREATE TABLE media_assets (
    account_id uuid NOT NULL REFERENCES accounts(id),
    media_id uuid NOT NULL,
    attempt_id uuid NOT NULL,
    object_id uuid UNIQUE NOT NULL,
    content_type text NOT NULL CHECK (content_type IN ('audio/mp4','audio/m4a','audio/wav','audio/mpeg')),
    byte_count bigint NOT NULL CHECK (byte_count > 0),
    sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
    status text NOT NULL CHECK (status IN ('uploadPending','uploadedUnverified','ready','deleting','deleted')),
    generation integer NOT NULL DEFAULT 1 CHECK (generation > 0),
    upload_expires_at timestamptz NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    cleanup_at timestamptz,
    cleanup_attempts integer NOT NULL DEFAULT 0 CHECK (cleanup_attempts >= 0),
    PRIMARY KEY (account_id, media_id)
);
CREATE INDEX media_assets_attempt ON media_assets(account_id, attempt_id);
CREATE INDEX media_assets_cleanup ON media_assets(status, cleanup_at);
