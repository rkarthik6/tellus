from pathlib import Path

from alembic import context, op

revision = "0035_admin_booking_ops"
down_revision = "0034_whatsapp_notifications"
branch_labels = None
depends_on = None


def upgrade():
    sql_path = Path(__file__).resolve().parents[2] / "database" / "admin_booking_ops.sql"
    sql = sql_path.read_text(encoding="utf-8")
    if context.is_offline_mode():
        context.get_context().impl.static_output(sql)
    else:
        op.get_bind().exec_driver_sql(sql, execution_options={"no_parameters": True})


def downgrade():
    raise RuntimeError("Restore a verified backup to reverse this migration")
