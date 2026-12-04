"""replies, delete for me / for everyone, last seen

Revision ID: d2f4b6c8e0a1
Revises: c1e3a5b7d9f0
Create Date: 2026-12-04
"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "d2f4b6c8e0a1"
down_revision: Union[str, Sequence[str], None] = "c1e3a5b7d9f0"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column(
        "messages",
        sa.Column("reply_to_id", sa.Uuid(), sa.ForeignKey("messages.id", ondelete="SET NULL"), nullable=True),
    )
    op.add_column("messages", sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column(
        "messages",
        sa.Column("deletion_notified", sa.Boolean(), nullable=False, server_default=sa.false()),
    )
    op.create_table(
        "message_hides",
        sa.Column("user_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("message_id", sa.Uuid(), sa.ForeignKey("messages.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
    )
    op.create_index("ix_message_hides_message_id", "message_hides", ["message_id"])
    op.add_column(
        "users", sa.Column("show_last_seen", sa.Boolean(), nullable=False, server_default=sa.true())
    )
    op.add_column("users", sa.Column("last_seen_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    op.drop_column("users", "last_seen_at")
    op.drop_column("users", "show_last_seen")
    op.drop_index("ix_message_hides_message_id", table_name="message_hides")
    op.drop_table("message_hides")
    op.drop_column("messages", "deletion_notified")
    op.drop_column("messages", "deleted_at")
    op.drop_column("messages", "reply_to_id")
