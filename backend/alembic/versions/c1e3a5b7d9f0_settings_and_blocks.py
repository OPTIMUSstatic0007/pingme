"""settings (read receipts, photo visibility, message notifications) and blocks

Revision ID: c1e3a5b7d9f0
Revises: b9d1f3a5c7e8
Create Date: 2026-12-03
"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "c1e3a5b7d9f0"
down_revision: Union[str, Sequence[str], None] = "b9d1f3a5c7e8"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column("users", sa.Column("read_receipts", sa.Boolean(), nullable=False, server_default=sa.true()))
    op.add_column(
        "users",
        sa.Column("photo_visibility", sa.String(length=16), nullable=False, server_default="everyone"),
    )
    op.add_column("users", sa.Column("notify_messages", sa.Boolean(), nullable=False, server_default=sa.true()))
    op.create_table(
        "blocks",
        sa.Column("blocker_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("blocked_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
    )
    op.create_index("ix_blocks_blocked_id", "blocks", ["blocked_id"])


def downgrade() -> None:
    op.drop_index("ix_blocks_blocked_id", table_name="blocks")
    op.drop_table("blocks")
    op.drop_column("users", "notify_messages")
    op.drop_column("users", "photo_visibility")
    op.drop_column("users", "read_receipts")
