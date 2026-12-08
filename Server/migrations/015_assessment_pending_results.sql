ALTER TABLE assessment_jobs ADD COLUMN pending_result jsonb;

ALTER TABLE assessment_jobs ADD CONSTRAINT assessment_pending_result_for_running_job CHECK (
    pending_result IS NULL OR (execution_state = 'running' AND jsonb_typeof(pending_result) = 'object')
);

CREATE INDEX assessment_pending_result_order ON assessment_jobs (environment, updated_at, id)
    WHERE pending_result IS NOT NULL;
