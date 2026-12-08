ALTER TABLE assessment_provider_attempts
    ADD COLUMN started_at timestamptz,
    ADD COLUMN observed_at timestamptz,
    ADD COLUMN provider_outcome text CHECK (provider_outcome IN ('succeeded', 'failed', 'outcomeUnknown')),
    ADD COLUMN provider_error_code text,
    ADD COLUMN cached_input_tokens integer CHECK (
        cached_input_tokens IS NULL OR (input_tokens IS NOT NULL AND cached_input_tokens BETWEEN 0 AND input_tokens)
    );

CREATE INDEX assessment_job_metrics_window ON assessment_jobs (environment, created_at);
