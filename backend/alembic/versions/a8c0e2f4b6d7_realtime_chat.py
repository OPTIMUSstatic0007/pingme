"""realtime chat: client ids, delivered/read ticks, history index

Revision ID: a8c0e2f4b6d7
Revises: f7b9c1d3e5a6
Create Date: 2026-12-03
"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = "a8c0e2f4b6d7"
down_revision: Union[str, Sequence[str], None] = "f7b9c1d3e5a6"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column("messages", sa.Column("client_id", sa.String(length=64), nullable=True))
    op.add_column("messages", sa.Column("delivered_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("messages", sa.Column("read_at", sa.DateTime(timezone=True), nullable=True))
    # Messages already marked read count as delivered and read at send time.
    op.execute(
        "UPDATE messages SET read_at = created_at, delivered_at = created_at WHERE is_read"
    )
    op.create_unique_constraint(
        "uq_messages_sender_client_id", "messages", ["sender_id", "client_id"]
    )
    op.create_index(
        "ix_messages_conversation_created", "messages", ["conversation_id", "created_at"]
    )


def downgrade() -> None:
    op.drop_index("ix_messages_conversation_created", table_name="messages")
    op.drop_constraint("uq_messages_sender_client_id", "messages", type_="unique")
    op.drop_column("messages", "read_at")
    op.drop_column("messages", "delivered_at")
    op.drop_column("messages", "client_id")
