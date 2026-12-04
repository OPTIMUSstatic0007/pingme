"""unique conversation per pair of users

1. Store participants in a fixed order (smaller UUID first).
2. Merge duplicate conversations for the same pair: messages move to the
   oldest conversation, then the empty duplicates are deleted. No messages
   are lost.
3. Add a unique constraint and a check constraint (also blocks a
   conversation with yourself).

Revision ID: c3e5f7a9b1d2
Revises: b2d4e8f1a3c5
Create Date: 2026-12-03
"""
from typing import Sequence, Union

from alembic import op

revision: str = "c3e5f7a9b1d2"
down_revision: Union[str, Sequence[str], None] = "b2d4e8f1a3c5"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute(
        """
        UPDATE conversations
        SET participant_1_id = participant_2_id,
            participant_2_id = participant_1_id
        WHERE participant_1_id > participant_2_id
        """
    )
    op.execute(
        """
        WITH ranked AS (
            SELECT id,
                   first_value(id) OVER (
                       PARTITION BY participant_1_id, participant_2_id
                       ORDER BY created_at, id
                   ) AS keep_id
            FROM conversations
        )
        UPDATE messages m
        SET conversation_id = r.keep_id
        FROM ranked r
        WHERE m.conversation_id = r.id AND r.id <> r.keep_id
        """
    )
    op.execute(
        """
        WITH ranked AS (
            SELECT id,
                   first_value(id) OVER (
                       PARTITION BY participant_1_id, participant_2_id
                       ORDER BY created_at, id
                   ) AS keep_id
            FROM conversations
        )
        DELETE FROM conversations c
        USING ranked r
        WHERE c.id = r.id AND r.id <> r.keep_id
        """
    )
    op.create_unique_constraint(
        "uq_conversations_participants",
        "conversations",
        ["participant_1_id", "participant_2_id"],
    )
    op.create_check_constraint(
        "ck_conversations_participant_order",
        "conversations",
        "participant_1_id < participant_2_id",
    )


def downgrade() -> None:
    op.drop_constraint("ck_conversations_participant_order", "conversations", type_="check")
    op.drop_constraint("uq_conversations_participants", "conversations", type_="unique")
