"""Contract fix: app_config table + conversation read receipts.

Revision ID: 0002_contract_fix
Revises: 0001_initial
Create Date: 2026-12-05

- ``app_config``: key-value store behind POST /config/channels and
  PUT /channels/{key} (projected to the Firestore ``config`` collection).
- ``conversation_participants.last_read_message_id`` /
  ``last_read_at``: persisted read receipts for POST /chats/{id}/read.
"""

from __future__ import annotations

from alembic import op
import sqlalchemy as sa

revision = "0002_contract_fix"
down_revision = "0001_initial"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "app_config",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("key", sa.String(100), nullable=False, unique=True),
        sa.Column("value", sa.JSON(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )
    # Batch mode: SQLite cannot ALTER a table to add a column carrying
    # a foreign key (last_read_message_id -> messages.id); batch mode
    # recreates the table instead. Works on PostgreSQL too. The FK
    # needs an explicit name in batch mode.
    with op.batch_alter_table("conversation_participants", recreate="always") as batch_op:
        batch_op.add_column(
            sa.Column("last_read_message_id", sa.Integer(), nullable=True),
        )
        batch_op.add_column(
            sa.Column("last_read_at", sa.DateTime(timezone=True), nullable=True),
        )
        batch_op.create_foreign_key(
            "fk_participant_last_read_message", "messages",
            ["last_read_message_id"], ["id"], ondelete="SET NULL",
        )


def downgrade() -> None:
    with op.batch_alter_table("conversation_participants", recreate="always") as batch_op:
        batch_op.drop_constraint("fk_participant_last_read_message", type_="foreignkey")
        batch_op.drop_column("last_read_at")
        batch_op.drop_column("last_read_message_id")
    op.drop_table("app_config")
