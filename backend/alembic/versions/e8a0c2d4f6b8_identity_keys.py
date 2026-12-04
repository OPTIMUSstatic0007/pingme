"""identity keys and message signatures

Revision ID: e8a0c2d4f6b8
Revises: d2f4b6c8e0a1
Create Date: 2026-12-04
"""

import sqlalchemy as sa
from alembic import op

revision = "e8a0c2d4f6b8"
down_revision = "d2f4b6c8e0a1"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("users", sa.Column("identity_key", sa.String(length=64), nullable=True))
    op.add_column(
        "users", sa.Column("identity_key_updated_at", sa.DateTime(timezone=True), nullable=True)
    )
    op.add_column("messages", sa.Column("signature", sa.String(length=100), nullable=True))


def downgrade() -> None:
    op.drop_column("messages", "signature")
    op.drop_column("users", "identity_key_updated_at")
    op.drop_column("users", "identity_key")
