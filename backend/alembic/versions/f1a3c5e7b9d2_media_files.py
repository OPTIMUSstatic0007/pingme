"""photos and PDFs in chats

Revision ID: f1a3c5e7b9d2
Revises: e8a0c2d4f6b8
Create Date: 2026-12-04
"""

import sqlalchemy as sa
from alembic import op
from sqlalchemy.dialects import postgresql

revision = "f1a3c5e7b9d2"
down_revision = "e8a0c2d4f6b8"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "media_files",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column(
            "uploader_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column(
            "conversation_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("conversations.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("kind", sa.String(length=16), nullable=False),
        sa.Column("content_type", sa.String(length=32), nullable=False),
        sa.Column("size", sa.BigInteger(), nullable=False),
        sa.Column("name", sa.String(length=200), nullable=True),
        sa.Column("sha256", sa.String(length=64), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("removed_at", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index("ix_media_files_expires_at", "media_files", ["expires_at"])
    op.create_index("ix_media_files_conversation_id", "media_files", ["conversation_id"])
    op.add_column(
        "messages",
        sa.Column(
            "media_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("media_files.id", ondelete="SET NULL"),
            nullable=True,
        ),
    )
    op.create_unique_constraint("uq_messages_media_id", "messages", ["media_id"])


def downgrade() -> None:
    op.drop_constraint("uq_messages_media_id", "messages", type_="unique")
    op.drop_column("messages", "media_id")
    op.drop_index("ix_media_files_conversation_id", table_name="media_files")
    op.drop_index("ix_media_files_expires_at", table_name="media_files")
    op.drop_table("media_files")
