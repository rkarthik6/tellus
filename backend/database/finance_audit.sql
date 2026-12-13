-- Read-only administrative audit. Run only on an isolated database with full visibility.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT organization_id,refund_id,count(*) FROM finance.refund_events GROUP BY 1,2 HAVING count(*)>1;
SELECT p.organization_id,p.id,p.refunded_minor,coalesce(sum(r.amount_minor),0) AS reserved_minor
FROM finance.payments p LEFT JOIN finance.refunds r ON (r.organization_id,r.payment_id)=(p.organization_id,p.id)
GROUP BY p.organization_id,p.id,p.refunded_minor HAVING p.refunded_minor<>coalesce(sum(r.amount_minor),0);
SELECT j.organization_id,j.id,count(l.id),coalesce(sum(l.signed_minor),0) FROM finance.journals j LEFT JOIN finance.journal_lines l ON (l.organization_id,l.journal_id)=(j.organization_id,j.id) WHERE j.posted GROUP BY j.organization_id,j.id HAVING count(l.id)<2 OR coalesce(sum(l.signed_minor),0)<>0;
SELECT s.organization_id,s.id,s.amount_minor,coalesce(sum(l.amount_minor),0) FROM finance.settlements s LEFT JOIN finance.settlement_lines l ON (l.organization_id,l.settlement_id)=(s.organization_id,s.id) GROUP BY s.organization_id,s.id,s.amount_minor HAVING s.amount_minor<>coalesce(sum(l.amount_minor),0);
SELECT n.nspname,c.relname,c.relrowsecurity,c.relforcerowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname IN ('finance','reservation','organization','venue') AND c.relkind='r' AND NOT (c.relrowsecurity AND c.relforcerowsecurity);
ROLLBACK;
