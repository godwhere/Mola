ALTER TABLE media_assets
    ALTER COLUMN attempt_id DROP NOT NULL,
    ADD COLUMN resource_id uuid,
    ADD COLUMN resource_part text,
    ADD COLUMN source_filename text,
    DROP CONSTRAINT media_assets_content_type_check;

ALTER TABLE media_assets
    ADD CONSTRAINT media_assets_content_type_check
        CHECK (content_type IN ('audio/mp4','audio/m4a','audio/wav','audio/mpeg','text/plain','application/json')),
    ADD CONSTRAINT media_assets_source_check CHECK (
        (attempt_id IS NOT NULL AND resource_id IS NULL AND resource_part IS NULL AND source_filename IS NULL
            AND content_type IN ('audio/mp4','audio/m4a','audio/wav','audio/mpeg'))
        OR (attempt_id IS NULL AND resource_id IS NOT NULL AND resource_part IS NOT NULL
            AND resource_part IN ('original','transcript') AND source_filename IS NOT NULL
            AND source_filename IN ('original.m4a','original.mp3','original.wav','original.txt','original.json','transcript.txt'))
    );

CREATE INDEX media_assets_resource ON media_assets(account_id, resource_id);
CREATE UNIQUE INDEX media_active_resource_part
    ON media_assets(account_id, resource_id, resource_part)
    WHERE resource_id IS NOT NULL AND status IN ('uploadPending','uploadedUnverified','ready');
