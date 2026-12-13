"""Finance Increment 4: commission agreements, GST, booking financial snapshots, specimen invoices,
credit/debit notes and their ledger postings (finance_r16.sql). Engines ship switched off."""
from pathlib import Path

from alembic import context, op

revision = "0032_finance_tax_invoice"
down_revision = "0031_finance_ledger"
branch_labels = None
depends_on = None


def upgrade():
    sql = (Path(__file__).resolve().parents[2] / "database" / "finance_r16.sql").read_text(encoding="utf-8")
    if context.is_offline_mode():
        context.get_context().impl.static_output(sql)
    else:
        op.get_bind().exec_driver_sql(sql, execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a verified backup to reverse this migration")
