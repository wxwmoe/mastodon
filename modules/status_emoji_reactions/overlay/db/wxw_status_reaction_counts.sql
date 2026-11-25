-- Updates for a replacement call this function in bytewise name order.
CREATE OR REPLACE FUNCTION wxw_adjust_reaction_count(post bigint, emoji text, amount integer)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
  total bigint;
BEGIN
  IF amount = 1 THEN
    INSERT INTO wxw_status_reaction_counts AS c (status_id, name, count)
    VALUES (post, emoji, 1)
    ON CONFLICT (status_id, name) DO UPDATE SET count = c.count + 1
    RETURNING count INTO total;
  ELSE
    UPDATE wxw_status_reaction_counts SET count = count - 1
    WHERE status_id = post AND name = emoji RETURNING count INTO total;
    IF total = 0 THEN
      DELETE FROM wxw_status_reaction_counts WHERE status_id = post AND name = emoji;
    END IF;
  END IF;
  RETURN COALESCE(total, 0);
END;
$$;

-- Native bulk deletions bypass Rails callbacks. Explicit retirements clear
-- status_id themselves and update the counts after the native favourite stats.
CREATE OR REPLACE FUNCTION wxw_retire_deleted_reaction() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    PERFORM wxw_adjust_reaction_count(OLD.status_id, COALESCE(OLD.name, '❤'), -1);
    RETURN OLD;
  END IF;
  PERFORM wxw_adjust_reaction_count(OLD.status_id, COALESCE(OLD.name, '❤'), -1);
  NEW.status_id := NULL;
  NEW.reacted_at := NULL;
  NEW.custom_emoji_id := NULL;
  NEW.name := NULL;
  NEW.payload := NULL;
  NEW.inboxes := '[]'::jsonb;
  NEW.expires_at := CURRENT_TIMESTAMP + interval '7 days';
  RETURN NEW;
END;
$$;
CREATE TRIGGER wxw_dropped_favourite BEFORE UPDATE OF favourite_id ON wxw_status_reactions
FOR EACH ROW WHEN (OLD.favourite_id IS NOT NULL AND NEW.favourite_id IS NULL AND NEW.status_id IS NOT NULL)
EXECUTE FUNCTION wxw_retire_deleted_reaction();
CREATE TRIGGER wxw_dropped_reaction BEFORE DELETE ON wxw_status_reactions
FOR EACH ROW WHEN (OLD.favourite_id IS NOT NULL AND OLD.status_id IS NOT NULL)
EXECUTE FUNCTION wxw_retire_deleted_reaction();
