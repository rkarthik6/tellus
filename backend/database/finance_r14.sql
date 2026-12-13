-- Block writes while checking existing posted journals and replacing their guards.
LOCK TABLE finance.journals, finance.journal_lines IN SHARE ROW EXCLUSIVE MODE;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM finance.journals AS j
        LEFT JOIN finance.journal_lines AS l
          ON (l.organization_id, l.journal_id) = (j.organization_id, j.id)
        WHERE j.posted
        GROUP BY j.organization_id, j.id
        HAVING count(l.id) < 2 OR coalesce(sum(l.signed_minor), 0) <> 0
    ) THEN
        RAISE EXCEPTION 'unbalanced posted journals require reconciliation before migration';
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION finance.guard_line() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
DECLARE
    org_id uuid;
    parent_id uuid;
BEGIN
    IF TG_OP = 'DELETE' THEN
        org_id := OLD.organization_id;
        parent_id := OLD.journal_id;
    ELSE
        org_id := NEW.organization_id;
        parent_id := NEW.journal_id;
    END IF;

    IF TG_OP = 'UPDATE' AND
        (NEW.organization_id, NEW.journal_id) IS DISTINCT FROM (OLD.organization_id, OLD.journal_id)
    THEN
        RAISE EXCEPTION 'journal identity immutable';
    END IF;

    -- Write a new tuple version so posting from an older repeatable-read snapshot
    -- fails with a serialization error even when the line edit has already committed.
    UPDATE finance.journals
    SET posted = false
    WHERE organization_id = org_id AND id = parent_id AND NOT posted;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'journal unavailable or posted';
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END
$$;

CREATE FUNCTION finance.prevent_journal_truncate() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $$
BEGIN
    RAISE EXCEPTION 'journal tables cannot be truncated';
END
$$;

REVOKE ALL ON FUNCTION finance.prevent_journal_truncate() FROM PUBLIC;

CREATE TRIGGER prevent_journal_truncate
BEFORE TRUNCATE ON finance.journals
FOR EACH STATEMENT EXECUTE FUNCTION finance.prevent_journal_truncate();

CREATE TRIGGER prevent_journal_line_truncate
BEFORE TRUNCATE ON finance.journal_lines
FOR EACH STATEMENT EXECUTE FUNCTION finance.prevent_journal_truncate();

