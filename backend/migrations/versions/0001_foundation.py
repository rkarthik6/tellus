from alembic import op
revision = '0001_foundation'
down_revision = None
branch_labels = None
depends_on = None
def upgrade():
    op.execute('CREATE EXTENSION IF NOT EXISTS postgis')
def downgrade():
    # Extension may be shared; never remove it automatically.
    pass
