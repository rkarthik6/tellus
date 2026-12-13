-- 0015 performance and security hardening (docs/architecture-review.md, Phase 0).
-- Administrative migration.

-- 1. Sessions: revocation is one-way and activity never moves backwards (S8).
-- The runtime role holds UPDATE(revoked_at, last_active_at); without this guard a bug or
-- injected statement could un-revoke a session. Re-revoking an already revoked session is a
-- no-op (keeps the original time) so two concurrent sign-outs do not fail.
-- Superusers (administrative maintenance, which can disable triggers anyway) are exempt.
CREATE FUNCTION iam.guard_session_update() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog AS $$ BEGIN
 IF (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) THEN RETURN NEW; END IF;
 IF OLD.revoked_at IS NOT NULL THEN
  IF NEW.revoked_at IS NULL THEN RAISE EXCEPTION 'revoked session cannot be restored' USING ERRCODE='42501'; END IF;
  NEW.revoked_at := OLD.revoked_at;
 END IF;
 IF NEW.last_active_at < OLD.last_active_at THEN NEW.last_active_at := OLD.last_active_at; END IF;
 IF NEW.id<>OLD.id OR NEW.user_id<>OLD.user_id OR NEW.token_digest<>OLD.token_digest OR NEW.kind<>OLD.kind
    OR NEW.created_at<>OLD.created_at OR NEW.expires_at>OLD.expires_at THEN
  RAISE EXCEPTION 'session identity is immutable' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER session_update_guard BEFORE UPDATE ON iam.sessions FOR EACH ROW EXECUTE FUNCTION iam.guard_session_update();
REVOKE ALL ON FUNCTION iam.guard_session_update() FROM PUBLIC;

-- 2. Missing indexes (P6, P7).
-- release_rights() deletes participation rights by booking on every cancel/move/expiry.
CREATE INDEX ix_participation_rights_booking ON reservation.participation_rights(organization_id, booking_id);
-- Admin profile "password changed at" and forgot-password rate count look up audit rows by target.
CREATE INDEX ix_audit_logs_target ON operations.audit_logs(target_id, action, occurred_at) WHERE target_id IS NOT NULL;
-- Admin profile "last login" lookup.
CREATE INDEX ix_login_events_admin_success ON iam.login_events(user_id, occurred_at) WHERE channel='ADMIN_WEB' AND outcome='SUCCESS';
-- Outbox relay polls unpublished events in order.
CREATE INDEX ix_outbox_events_unpublished ON operations.outbox_events(created_at) WHERE published_at IS NULL;

-- 3. Duplicate indexes (P8): extra write cost, no read benefit.
DROP INDEX IF EXISTS operations.ix_audit_logs_occurred;  -- same as ix_audit_logs_occurred_at
DROP INDEX IF EXISTS operations.ix_audit_logs_fk0;       -- covered by ix_audit_logs_actor(actor_id, occurred_at)
