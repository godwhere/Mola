ALTER TABLE commerce_refund_recovery
    ADD COLUMN notification_type text NOT NULL DEFAULT 'REFUND_REVERSED'
        CHECK (notification_type IN ('REFUND', 'REFUND_REVERSED')),
    DROP CONSTRAINT commerce_refund_recovery_pkey,
    ADD PRIMARY KEY (environment, notification_type);

ALTER TABLE commerce_refund_recovery ALTER COLUMN notification_type DROP DEFAULT;
