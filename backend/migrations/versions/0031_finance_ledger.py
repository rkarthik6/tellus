"""Finance Checkpoint 3 ledger (finance_r15.sql), re-chained onto main. Was 0028_finance_ledger on the finance branch;
main had already merged that branch's 0023/0024 as 0025_finance_integrity."""
from pathlib import Path

from alembic import context, op

revision = "0031_finance_ledger"
down_revision = "0030_admin_platform"
branch_labels = None
depends_on = None


def upgrade():
    sql = (Path(__file__).resolve().parents[2] / "database" / "finance_r15.sql").read_text(encoding="utf-8")
    if context.is_offline_mode():
        context.get_context().impl.static_output(sql)
    else:
        op.get_bind().exec_driver_sql(sql, execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a verified backup to reverse this migration")

