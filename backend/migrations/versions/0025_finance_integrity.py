from pathlib import Path

from alembic import context, op

revision = "0025_finance_integrity"
down_revision = "0024_admin_access"
branch_labels = None
depends_on = None


def upgrade():
    database = Path(__file__).resolve().parents[2] / "database"
    sql = "\n".join((database / name).read_text(encoding="utf-8") for name in ("finance_r13.sql", "finance_r14.sql"))
    if context.is_offline_mode():
        context.get_context().impl.static_output(sql)
    else:
        op.get_bind().exec_driver_sql(sql, execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a verified backup to reverse this migration")

