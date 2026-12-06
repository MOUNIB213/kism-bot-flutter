"""Conversations / messages and notifications routers."""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import CurrentUser, get_current_user
from ..database import get_db
from ..models import Conversation, ConversationParticipant, Message, Notification
from ..outbox import publish
from ..rbac import require_admin
from ..schemas import (
    ConversationCreate,
    ConversationOut,
    MessageCreate,
    MessageOut,
    NotificationCreate,
    NotificationOut,
)

conversations_router = APIRouter(prefix="/conversations", tags=["conversations"])
notifications_router = APIRouter(prefix="/notifications", tags=["notifications"])


def _is_participant(db: Session, conversation_id: int, user_id: int) -> bool:
    return (
        db.query(ConversationParticipant)
        .filter_by(conversation_id=conversation_id, user_id=user_id)
        .first()
        is not None
    )


def create_conversation_core(
    db: Session, *, creator_id: int, title: str | None, is_group: bool, participant_ids: list[int]
) -> Conversation:
    """Shared create logic for /conversations and /chats: creates the
    conversation + participants and publishes a ``conversation.created``
    outbox event (projected to the Firestore ``chats`` collection)."""
    from ..models import User

    conv = Conversation(title=title, is_group=is_group, created_by_id=creator_id)
    db.add(conv)
    db.flush()
    participant_ids = set(participant_ids) | {creator_id}
    for uid in participant_ids:
        if db.get(User, uid) is None:
            raise HTTPException(status_code=404, detail=f"User {uid} not found")
        db.add(ConversationParticipant(conversation_id=conv.id, user_id=uid))
    publish(
        db, aggregate_type="conversation", aggregate_id=conv.id,
        event_type="conversation.created",
        payload={"id": conv.id, "title": title, "is_group": is_group,
                 "created_by_id": creator_id, "participant_ids": sorted(participant_ids)},
    )
    db.commit()
    db.refresh(conv)
    return conv


def send_message_core(db: Session, *, conversation_id: int, sender_id: int, body: str) -> Message:
    """Shared send logic for /conversations and /chats: persists the
    message and publishes a ``message.created`` outbox event."""
    msg = Message(conversation_id=conversation_id, sender_id=sender_id, body=body)
    db.add(msg)
    db.flush()
    publish(db, aggregate_type="message", aggregate_id=msg.id, event_type="message.created",
            payload={"id": msg.id, "conversation_id": conversation_id, "sender_id": sender_id})
    db.commit()
    db.refresh(msg)
    return msg


@conversations_router.get("", response_model=list[ConversationOut])
def list_conversations(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    ids = [
        p.conversation_id
        for p in db.query(ConversationParticipant).filter_by(user_id=current.id).all()
    ]
    return db.query(Conversation).filter(Conversation.id.in_(ids)).all()


@conversations_router.post("", response_model=ConversationOut, status_code=201)
def create_conversation(body: ConversationCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    return create_conversation_core(
        db, creator_id=current.id, title=body.title,
        is_group=body.is_group, participant_ids=list(body.participant_ids),
    )


@conversations_router.get("/{conversation_id}/messages", response_model=list[MessageOut])
def list_messages(conversation_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    if not _is_participant(db, conversation_id, current.id) and not current.has_role("admin"):
        raise HTTPException(status_code=403, detail="Not a participant of this conversation")
    return (
        db.query(Message)
        .filter(Message.conversation_id == conversation_id, Message.deleted_at.is_(None))
        .order_by(Message.created_at.asc())
        .all()
    )


@conversations_router.post("/{conversation_id}/messages", response_model=MessageOut, status_code=201)
def send_message(conversation_id: int, body: MessageCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    if not _is_participant(db, conversation_id, current.id):
        raise HTTPException(status_code=403, detail="Not a participant of this conversation")
    return send_message_core(db, conversation_id=conversation_id, sender_id=current.id, body=body.body)


@notifications_router.get("", response_model=list[NotificationOut])
def list_notifications(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    return (
        db.query(Notification)
        .filter_by(user_id=current.id)
        .order_by(Notification.created_at.desc())
        .all()
    )


@notifications_router.post("", response_model=NotificationOut, status_code=201)
def create_notification(body: NotificationCreate, db: Session = Depends(get_db), current: CurrentUser = Depends(require_admin)):
    notif = Notification(
        user_id=body.user_id, title=body.title, body=body.body,
        kind=body.kind, payload=body.payload,
    )
    db.add(notif)
    db.flush()
    # Gap fix: notifications were created without an outbox event, so
    # the worker never projected them to Firestore. Publish in the
    # same transaction as the row, like every other domain write.
    publish(db, aggregate_type="notification", aggregate_id=notif.id,
            event_type="notification.created",
            payload={"id": notif.id, "user_id": notif.user_id,
                     "title": notif.title, "body": notif.body,
                     "kind": notif.kind, "payload": notif.payload})
    db.commit()
    db.refresh(notif)
    return notif


@notifications_router.post("/{notification_id}/read", response_model=NotificationOut)
def mark_read(notification_id: int, db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    from datetime import datetime, timezone

    notif = db.query(Notification).filter_by(id=notification_id, user_id=current.id).first()
    if notif is None:
        raise HTTPException(status_code=404, detail="Notification not found")
    notif.read_at = datetime.now(timezone.utc)
    # The admin screen reads the Firestore fileNotifications doc, so the
    # read must project too — otherwise the unread count never clears.
    publish(db, aggregate_type="notification", aggregate_id=notif.id,
            event_type="notification.updated", payload={"id": notif.id, "read": True})
    db.commit()
    db.refresh(notif)
    return notif


@notifications_router.post("/read-all")
def mark_all_read(db: Session = Depends(get_db), current: CurrentUser = Depends(get_current_user)):
    """POST /notifications/read-all (Flutter markAllRead): marks every
    unread notification of the current user as read."""
    from datetime import datetime, timezone

    now = datetime.now(timezone.utc)
    unread_ids = [
        row.id for row in db.query(Notification.id).filter(
            Notification.user_id == current.id, Notification.read_at.is_(None)
        ).all()
    ]
    updated = (
        db.query(Notification)
        .filter(Notification.user_id == current.id, Notification.read_at.is_(None))
        .update({"read_at": now}, synchronize_session=False)
    )
    # Publish one read event per notification so the worker clears the
    # read flag on every projected fileNotifications doc.
    for nid in unread_ids:
        publish(db, aggregate_type="notification", aggregate_id=nid,
                event_type="notification.updated", payload={"id": nid, "read": True})
    db.commit()
    return {"updated": updated}
