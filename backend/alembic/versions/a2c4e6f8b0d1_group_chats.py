"""Group chats: conversation kind/title and the members table.

Revision ID: a2c4e6f8b0d1
Revises: f1a3c5e7b9d2
Create Date: 2026-12-04 22:30:00
"""

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "a2c4e6f8b0d1"
down_revision = "f1a3c5e7b9d2"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column(
        "conversations",
        sa.Column("kind", sa.String(10), nullable=False, server_default="direct"),
    )
    op.add_column("conversations", sa.Column("title", sa.String(60), nullable=True))
    op.add_column(
        "conversations",
        sa.Column(
            "created_by_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("users.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )
    op.alter_column("conversations", "participant_1_id", nullable=True)
    op.alter_column("conversations", "participant_2_id", nullable=True)
    op.create_check_constraint(
        "ck_conversations_kind",
        "conversations",
        "(kind = 'direct' AND participant_1_id IS NOT NULL AND participant_2_id IS NOT NULL)"
        " OR (kind = 'group' AND participant_1_id IS NULL AND participant_2_id IS NULL"
        " AND title IS NOT NULL)",
    )
    op.create_table(
        "conversation_members",
        sa.Column(
            "conversation_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("conversations.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column(
            "user_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("role", sa.String(10), nullable=False, server_default="member"),
        sa.Column("joined_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("delivered_up_to", sa.DateTime(timezone=True), nullable=True),
        sa.Column("read_up_to", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index("ix_conversation_members_user_id", "conversation_members", ["user_id"])


def downgrade() -> None:
    op.drop_index("ix_conversation_members_user_id", table_name="conversation_members")
    op.drop_table("conversation_members")
    op.execute("DELETE FROM conversations WHERE kind = 'group'")
    op.drop_constraint("ck_conversations_kind", "conversations", type_="check")
    op.alter_column("conversations", "participant_2_id", nullable=False)
    op.alter_column("conversations", "participant_1_id", nullable=False)
    op.drop_column("conversations", "created_by_id")
    op.drop_column("conversations", "title")
    op.drop_column("conversations", "kind")
