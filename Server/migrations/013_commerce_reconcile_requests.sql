ALTER TABLE commerce_accounts ADD COLUMN reconcile_request_id uuid;

ALTER TABLE commerce_purchase_origins ADD COLUMN reconcile_request_id uuid;
ALTER TABLE commerce_purchase_origins ADD COLUMN reconcile_result text
    CHECK (reconcile_result IN ('pending', 'retrying', 'verified'));
ALTER TABLE commerce_purchase_origins ADD CHECK ((reconcile_request_id IS NULL) = (reconcile_result IS NULL));
