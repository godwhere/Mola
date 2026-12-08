UPDATE sync_changes AS c
SET kind = 'delete', payload = jsonb_build_object('deletedAt', deleted.deleted_at)
FROM entity_graveyard AS deleted
WHERE c.account_id = deleted.account_id AND c.entity_type = deleted.entity_type
  AND c.entity_id = deleted.entity_id AND c.kind = 'upsert';

UPDATE sync_snapshot_items AS i
SET item = i.item || jsonb_build_object('kind', 'delete', 'payload', jsonb_build_object('deletedAt', deleted.deleted_at))
FROM entity_graveyard AS deleted
WHERE i.account_id = deleted.account_id AND i.item->>'entityType' = deleted.entity_type
  AND i.item->>'entityID' = deleted.entity_id::text AND i.item->>'kind' = 'upsert';
