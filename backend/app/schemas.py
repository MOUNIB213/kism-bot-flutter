"""Pydantic v2 request/response schemas with validation."""

from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class _Base(BaseModel):
    model_config = ConfigDict(from_attributes=True)


# ---------------------------------------------------------------- users
class UserCreate(_Base):
    email: str | None = Field(default=None, max_length=255)
    real_name: str = Field(default="", max_length=255)
    username: str | None = Field(default=None, max_length=100)
    stream: str | None = Field(default=None, max_length=100)
    subject: str | None = Field(default=None, max_length=100)
    role: str = Field(default="student", pattern="^(admin|teacher|student)$")


class UserUpdate(_Base):
    # populate_by_name: the Flutter app sends camelCase (realName) on
    # PATCH /users/me; the bot/admin paths send snake_case. Both work.
    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    real_name: str | None = Field(default=None, max_length=255, alias="realName")
    stream: str | None = Field(default=None, max_length=100)
    subject: str | None = Field(default=None, max_length=100)
    # "rejected" is a real status in the app (admin setUserStatus
    # allows ok / banned / rejected); the old pattern dropped it.
    status: str | None = Field(default=None, pattern="^(pending|ok|banned|rejected)$")


class TelegramProfileCreate(_Base):
    """POST /users/me/telegram-profile — links the caller's Telegram
    identity. Field names are the Flutter client's (camelCase)."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    real_name: str = Field(default="", max_length=255, alias="realName")
    role: str = Field(default="student", pattern="^(admin|teacher|student)$")
    stream: str | None = Field(default=None, max_length=100)
    subject: str | None = Field(default=None, max_length=100)
    telegram_id: int | None = Field(default=None, alias="telegramId")


class BotUserUpsert(_Base):
    """PUT /users/{telegram_id} — the bot mirrors its SQLite user row.
    Every field is optional except the path id; only provided fields
    are applied (the bot sends partial mirrors, e.g. only is_banned)."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    telegram_id: int | None = None
    username: str | None = Field(default=None, max_length=100)
    real_name: str | None = Field(default=None, max_length=255, alias="realName")
    role: str | None = Field(default=None, pattern="^(admin|teacher|student)$")
    stream: str | None = Field(default=None, max_length=100)
    subject: str | None = Field(default=None, max_length=100)
    is_banned: bool | None = Field(default=None, alias="isBanned")


class UserOut(_Base):
    id: int
    email: str | None
    real_name: str
    username: str | None
    stream: str | None
    subject: str | None
    status: str
    roles: list[str] = []
    created_at: datetime

    @field_validator("roles", mode="before")
    @classmethod
    def _roles(cls, v):
        if v is None:
            return []
        if isinstance(v, list) and v and hasattr(v[0], "role"):
            return [r.role for r in v]
        return v


class RoleAssign(_Base):
    role: str = Field(pattern="^(admin|teacher|student)$")


# ---------------------------------------------------------------- students / teachers
class StudentCreate(_Base):
    user_id: int
    stream: str | None = Field(default=None, max_length=100)
    class_id: int | None = None


class StudentOut(_Base):
    id: int
    user_id: int
    stream: str | None
    class_id: int | None
    created_at: datetime


class TeacherCreate(_Base):
    user_id: int
    subject: str | None = Field(default=None, max_length=100)
    bio: str | None = None


class TeacherSync(_Base):
    """POST /teachers/sync — the app sends a teacher by name, not by
    user id (the admin may have added them by Telegram id first).
    Upsert key is name + subject (+ stream). Field names are the
    Flutter client's (camelCase telegramId)."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    name: str = Field(min_length=1, max_length=255)
    subject: str = Field(min_length=1, max_length=100)
    stream: str | None = Field(default=None, max_length=100)
    telegram_id: int | None = Field(default=None, alias="telegramId")


class TeacherOut(_Base):
    id: int
    user_id: int
    subject: str | None
    bio: str | None
    created_at: datetime


# ---------------------------------------------------------------- config
class ChannelsConfig(_Base):
    """POST /config/channels — the four channel fields the Flutter app
    saves (camelCase, exactly as the client sends them). All optional
    so a partial save merges into the stored value."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    public_title: str | None = Field(default=None, alias="publicTitle")
    public_invite: str | None = Field(default=None, alias="publicInvite")
    teachers_title: str | None = Field(default=None, alias="teachersTitle")
    teachers_invite: str | None = Field(default=None, alias="teachersInvite")


# ---------------------------------------------------------------- streams
class StreamSubjectCreate(_Base):
    subject: str = Field(min_length=1, max_length=255)


# ---------------------------------------------------------------- chats
class ChatCreate(_Base):
    """POST /chats — the app opens a chat with a teacher by Firebase
    uid (the backend resolves it via the firebase user identity)."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    teacher_uid: str = Field(min_length=1, alias="teacherUid")
    teacher_name: str | None = Field(default=None, max_length=255, alias="teacherName")


class ChatMessageCreate(_Base):
    """POST /chats/{id}/messages — the app sends ``text``; the
    conversations route sends ``body``. Accept both."""

    text: str | None = Field(default=None, max_length=5000)
    body: str | None = Field(default=None, max_length=5000)


class ChatOut(_Base):
    id: int
    chat_id: int
    title: str | None
    is_group: bool
    created_by_id: int | None
    participant_ids: list[int] = []
    created_at: datetime


# ---------------------------------------------------------------- admin
class ApproveUser(_Base):
    """POST /admin/users/{uid}/approve — optional role/stream/subject
    applied together with the approval (the Flutter client's shape)."""

    role: str | None = Field(default=None, pattern="^(admin|teacher|student)$")
    stream: str | None = Field(default=None, max_length=100)
    subject: str | None = Field(default=None, max_length=100)


class AdminUserPatch(_Base):
    """PATCH /admin/users/{uid} — same update logic as PATCH
    /users/{uid}, plus role assignment (admin-only)."""

    role: str | None = Field(default=None, pattern="^(admin|teacher|student)$")
    subject: str | None = Field(default=None, max_length=100)
    stream: str | None = Field(default=None, max_length=100)
    status: str | None = Field(default=None, pattern="^(pending|ok|banned|rejected)$")


# ---------------------------------------------------------------- classes / subjects
class ClassCreate(_Base):
    name: str = Field(min_length=1, max_length=255)
    stream: str | None = Field(default=None, max_length=100)
    year: int | None = Field(default=None, ge=1900, le=2100)


class ClassOut(_Base):
    id: int
    name: str
    stream: str | None
    year: int | None
    created_at: datetime


class SubjectCreate(_Base):
    name: str = Field(min_length=1, max_length=255)
    stream: str | None = Field(default=None, max_length=100)


class SubjectOut(_Base):
    id: int
    name: str
    stream: str | None
    created_at: datetime


# ---------------------------------------------------------------- grades
class GradeCreate(_Base):
    """POST /grades — the Flutter client identifies the student by
    whichever id it has (see the gap-1 fix): the backend User PK
    (``studentUserId`` — the ``users`` projection doc id), the
    Firebase uid (``studentUid``), or the internal Student PK
    (``student_id``, kept for the bot mirror). At least one is
    required; the router resolves it to a Student row, creating the
    profile when the user has none (nothing in the app creates
    Student rows, so requiring one would fail every grade)."""

    model_config = ConfigDict(from_attributes=True, populate_by_name=True)

    student_id: int | None = None
    student_user_id: int | None = Field(default=None, alias="studentUserId")
    student_uid: str | None = Field(default=None, max_length=255, alias="studentUid")
    subject: str = Field(min_length=1, max_length=100)
    exam_title: str = Field(min_length=1, max_length=255)
    score: float = Field(ge=0)
    max_score: float = Field(default=20.0, gt=0)
    subject_id: int | None = None
    correction_file_id: str | None = Field(default=None, max_length=255)
    correction_title: str | None = Field(default=None, max_length=255)
    # Service-principal assertion only (bot mirror): the Telegram id of
    # the teacher the grade is posted for. Honoured ONLY when the caller
    # authenticated with the backend service token (CurrentUser
    # .is_service); a human caller cannot assert another teacher.
    teacher_telegram_id: int | None = None

    @model_validator(mode="after")
    def _needs_student(self):
        if (
            self.student_id is None
            and self.student_user_id is None
            and self.student_uid is None
        ):
            raise ValueError(
                "one of student_id, student_user_id or student_uid is required"
            )
        return self

    @field_validator("score")
    @classmethod
    def _score_le_max(cls, v, info):
        max_score = info.data.get("max_score", 20.0)
        if v > max_score:
            raise ValueError("score must not exceed max_score")
        return v


class GradeUpdate(_Base):
    score: float | None = Field(default=None, ge=0)
    exam_title: str | None = Field(default=None, max_length=255)
    correction_file_id: str | None = Field(default=None, max_length=255)
    correction_title: str | None = Field(default=None, max_length=255)


class GradeOut(_Base):
    id: int
    student_id: int
    teacher_id: int | None
    subject_id: int | None
    subject: str
    exam_title: str
    score: float
    max_score: float
    correction_file_id: str | None
    correction_title: str | None
    created_at: datetime


# ---------------------------------------------------------------- lessons
class LessonCreate(_Base):
    title: str = Field(min_length=1, max_length=255)
    body: str | None = None
    subject_id: int | None = None
    stream: str | None = Field(default=None, max_length=100)


class LessonOut(_Base):
    id: int
    teacher_id: int | None
    subject_id: int | None
    title: str
    body: str | None
    stream: str | None
    created_at: datetime


# ---------------------------------------------------------------- announcements
class AnnouncementCreate(_Base):
    title: str = Field(min_length=1, max_length=255)
    body: str = Field(min_length=1)
    target_type: str = Field(default="all", pattern="^(all|stream|class|users)$")
    target_ids: list[int] = Field(default_factory=list)
    # Flutter client shape (AnnouncementsService.postAnnouncement):
    # ``target`` is 'all' or a stream NAME, ``stream`` the stream
    # name when the target is a stream. The router resolves the name
    # to a class id (target_type='stream', target_ids=[id]); the
    # canonical target_type/target_ids above win when ``target`` is
    # absent (bot / direct API callers).
    target: str | None = Field(default=None, max_length=255)
    stream: str | None = Field(default=None, max_length=100)
    # Service-principal assertion only (bot mirror) — see GradeCreate.
    teacher_telegram_id: int | None = None


class AnnouncementOut(_Base):
    id: int
    teacher_id: int | None
    title: str
    body: str
    target_type: str
    target_ids: list[int]
    created_at: datetime


# ---------------------------------------------------------------- files
class FileCreate(_Base):
    subject: str = Field(min_length=1, max_length=100)
    title: str = Field(min_length=1, max_length=255)
    file_id: str = Field(min_length=1, max_length=255)
    storage_msg_id: int = 0
    file_name: str = Field(default="", max_length=255)
    category: str = Field(default="shared", pattern="^(shared|lesson|correction|other)$")
    mime_type: str | None = Field(default=None, max_length=100)
    size_bytes: int | None = Field(default=None, ge=0)


class FileOut(_Base):
    id: int
    uploader_id: int | None
    firebase_uid: str | None
    subject: str
    title: str
    file_id: str
    storage_msg_id: int
    file_name: str
    category: str
    mime_type: str | None
    size_bytes: int | None
    created_at: datetime


# ---------------------------------------------------------------- conversations / messages
class ConversationCreate(_Base):
    title: str | None = Field(default=None, max_length=255)
    is_group: bool = False
    participant_ids: list[int] = Field(default_factory=list, min_length=1)


class ConversationOut(_Base):
    id: int
    title: str | None
    is_group: bool
    created_by_id: int | None
    created_at: datetime


class MessageCreate(_Base):
    body: str = Field(min_length=1, max_length=5000)


class MessageOut(_Base):
    id: int
    conversation_id: int
    sender_id: int | None
    body: str
    created_at: datetime


# ---------------------------------------------------------------- notifications
class NotificationCreate(_Base):
    user_id: int
    title: str = Field(min_length=1, max_length=255)
    body: str | None = None
    kind: str = Field(default="info", max_length=50)
    payload: dict | None = None


class NotificationOut(_Base):
    id: int
    user_id: int
    title: str
    body: str | None
    kind: str
    # Gap-1 fix: the client sends a payload (e.g. the file id a
    # file notification refers to); the response must carry it back
    # or the sender cannot confirm what was stored.
    payload: dict | None = None
    read_at: datetime | None
    created_at: datetime


# ---------------------------------------------------------------- auth
class TelegramInitData(_Base):
    init_data: str = Field(min_length=1)


class AuthSessionCreate(_Base):
    telegram_id: int
    code: str = Field(min_length=4, max_length=16)


class TokenOut(_Base):
    access_token: str
    token_type: str = "bearer"
    user_id: int
    roles: list[str]


class HealthOut(_Base):
    status: str
    app_env: str
    firebase_configured: bool
    database: str
