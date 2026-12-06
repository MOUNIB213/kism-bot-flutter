"""Chats router — the Flutter app's view of conversations.

The app calls ``/chats`` (not ``/conversations``) with its own shapes:
``POST /chats {teacherUid, teacherName}`` (teacher resolved by Firebase
uid via the ``firebase`` user identity), ``POST /chats/{id}/messages
{text}``, ``POST /chats/{id}/read``. The underlying storage is the
same Conversation / Message / ConversationParticipant tables as the
``/conversations`` router (shared cores in
conversations_notifications.py); only the request/response mapping
differs. ``POST /chats`` is get-or-create: a 1:1 chat between the
caller and the teacher is reused when it already exists.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import Conversation, ConversationParticipant, Message, UserIdentity
from ..outbox import publish
from ..schemas import ChatCreate, ChatMessageCreate, ChatOut, ConversationOut, MessageOut
from .conversations_notifications import (
    _is_participant,
    create_conversation_core,
    send_message_core,
)

router = APIRouter(prefix="/chats", tags=["chats"])


def _to_chat_out(conv: Conversation, db: Session) -> ChatOut:
    participant_ids = [
        p.user_id
        for p in db.query(ConversationParticipant)
        .filter_by(conversation_id=conv.id)
        .all()
    ]
    return ChatOut(
        id=conv.id,
        chat_id=conv.id,
        title=conv.title,
        is_group=conv.is_group,
        created_by_id=conv.created_by_id,
        participant_ids=participant_ids,
        created_at=conv.created_at,
    )


@router.get("", response_model=list[ConversationOut])
def list_chats(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    ids = [
        p.conversation_id
        for p in db.query(ConversationParticipant).filter_by(user_id=current.id).all()
    ]
    return db.query(Conversation).filter(Conversation.id.in_(ids)).all()


@router.post("", response_model=ChatOut, status_code=201)
def create_chat(body: ChatCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    """Open (or reuse) a 1:1 chat with a teacher.

    ``teacherUid`` is the teacher's Firebase uid, resolved through
    their ``firebase`` user identity. 404 when the teacher has no
    linked Firebase identity; 400 when the caller tries to chat with
    themself.
    """
    identity = (
        db.query(UserIdentity)
        .filter_by(provider="firebase", provider_user_id=body.teacher_uid)
        .first()
    )
    if identity is None:
        raise HTTPException(status_code=404, detail="Teacher not found (no linked Firebase identity)")
    teacher = identity.user
    if teacher.id == current.id:
        raise HTTPException(status_code=400, detail="Cannot message yourself")
    # Get-or-create: reuse an existing non-group chat with exactly
    # these two participants.
    mine = {
        p.conversation_id
        for p in db.query(ConversationParticipant).filter_by(user_id=current.id).all()
    }
    theirs = {
        p.conversation_id
        for p in db.query(ConversationParticipant).filter_by(user_id=teacher.id).all()
    }
    for conv_id in mine & theirs:
        conv = db.get(Conversation, conv_id)
        if conv is not None and not conv.is_group:
            participants = {
                p.user_id
                for p in db.query(ConversationParticipant).filter_by(conversation_id=conv.id).all()
            }
            if participants == {current.id, teacher.id}:
                return _to_chat_out(conv, db)
    conv = create_conversation_core(
        db, creator_id=current.id, title=body.teacher_name,
        is_group=False, participant_ids=[teacher.id],
    )
    return _to_chat_out(conv, db)


@router.get("/{chat_id}/messages", response_model=list[MessageOut])
def list_chat_messages(chat_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    if not _is_participant(db, chat_id, current.id) and not current.has_role("admin"):
        raise HTTPException(status_code=403, detail="Not a participant of this conversation")
    return (
        db.query(Message)
        .filter(Message.conversation_id == chat_id, Message.deleted_at.is_(None))
        .order_by(Message.created_at.asc())
        .all()
    )


@router.post("/{chat_id}/messages", response_model=MessageOut, status_code=201)
def send_chat_message(chat_id: int, body: ChatMessageCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    if not _is_participant(db, chat_id, current.id):
        raise HTTPException(status_code=403, detail="Not a participant of this conversation")
    text = (body.text or body.body or "").strip()
    if not text:
        raise HTTPException(status_code=422, detail="Message text is required")
    return send_message_core(db, conversation_id=chat_id, sender_id=current.id, body=text)


@router.post("/{chat_id}/read")
def mark_chat_read(chat_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    """Persisted read receipt: records the newest message in the chat
    as read by the current user (``last_read_message_id`` /
    ``last_read_at`` on their participant row) and publishes a
    ``conversation.read`` outbox event so the projection carries it."""
    conv = db.get(Conversation, chat_id)
    if conv is None:
        raise HTTPException(status_code=404, detail="Chat not found")
    participant = (
        db.query(ConversationParticipant)
        .filter_by(conversation_id=chat_id, user_id=current.id)
        .first()
    )
    if participant is None:
        raise HTTPException(status_code=403, detail="Not a participant of this conversation")
    last_message = (
        db.query(Message)
        .filter(Message.conversation_id == chat_id, Message.deleted_at.is_(None))
        .order_by(Message.id.desc())
        .first()
    )
    now = datetime.now(timezone.utc)
    participant.last_read_message_id = last_message.id if last_message else None
    participant.last_read_at = now
    publish(
        db, aggregate_type="conversation", aggregate_id=conv.id,
        event_type="conversation.read",
        # Distinct key per read state: the default key
        # (conversation:{id}:conversation.read:v1) would swallow every
        # read after the first as a "duplicate" and the projection
        # would keep the oldest read state.
        idempotency_key=(
            f"conversation:{conv.id}:read:{current.id}:"
            f"{participant.last_read_message_id}"
        ),
        payload={"id": conv.id, "user_id": current.id,
                 "last_read_message_id": participant.last_read_message_id,
                 "last_read_at": now.isoformat()},
    )
    db.commit()
    return {
        "id": conv.id,
        "chat_id": conv.id,
        "last_read_message_id": participant.last_read_message_id,
        "last_read_at": now.isoformat(),
    }
