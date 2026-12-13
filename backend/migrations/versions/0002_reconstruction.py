from pathlib import Path

from alembic import context, op

revision = "0002_reconstruction"
down_revision = "0001_foundation"
branch_labels = None
depends_on = None


def upgrade():
    sql_path = Path(__file__).resolve().parents[2] / "database" / "core.sql"
    sql = sql_path.read_text(encoding="utf-8")
    if context.is_offline_mode():
        context.get_context().impl.static_output(sql)
    else:
        op.get_bind().exec_driver_sql(sql, execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a verified backup to reverse this migration")
