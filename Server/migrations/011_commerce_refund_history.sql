CREATE TABLE commerce_refund_recovery (
    environment text PRIMARY KEY CHECK (environment IN ('sandbox', 'production')),
    checked_through timestamptz,
    window_start timestamptz,
    window_end timestamptz,
    pagination_token text,
    next_poll_at timestamptz NOT NULL,
    lease uuid,
    last_error text,
    CHECK ((window_start IS NULL) = (window_end IS NULL)),
    CHECK (window_start < window_end),
    CHECK (pagination_token IS NULL OR window_end IS NOT NULL)
);
