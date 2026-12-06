"""Authorization tests: roles are enforced server-side."""

from __future__ import annotations

from tests.conftest import auth_as, make_student, make_teacher, make_user


def test_student_cannot_self_promote_to_admin(client, db):
    student = make_user(db, role="student")
    auth_as(client, student, ["student"])
    r = client.post(f"/api/v1/users/{student.id}/roles", json={"role": "admin"})
    assert r.status_code == 403


def test_student_cannot_list_users(client, db):
    student = make_user(db, role="student")
    auth_as(client, student, ["student"])
    assert client.get("/api/v1/users").status_code == 403


def test_admin_can_assign_role(client, db):
    admin = make_user(db, role="admin", email="admin@test.local")
    target = make_user(db, role="student", email="s@test.local")
    auth_as(client, admin, ["admin"])
    r = client.post(f"/api/v1/users/{target.id}/roles", json={"role": "teacher"})
    assert r.status_code == 200
    assert "teacher" in r.json()["roles"]


def test_student_cannot_edit_another_students_grade(client, db):
    teacher = make_user(db, role="teacher", email="t@test.local")
    make_teacher(db, teacher)
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)
    s2 = make_user(db, role="student", email="s2@test.local")
    make_student(db, s2)

    auth_as(client, teacher, ["teacher"])
    r = client.post("/api/v1/grades", json={
        "student_id": st1.id, "subject": "رياضيات",
        "exam_title": "فرض 1", "score": 15, "max_score": 20,
    })
    assert r.status_code == 201, r.text
    grade_id = r.json()["id"]

    # s2 (a different student) tries to edit s1's grade
    auth_as(client, s2, ["student"])
    r = client.patch(f"/api/v1/grades/{grade_id}", json={"score": 20})
    assert r.status_code in (401, 403)


def test_teacher_cannot_edit_another_teachers_grade(client, db):
    t1 = make_user(db, role="teacher", email="t1@test.local")
    make_teacher(db, t1)
    t2 = make_user(db, role="teacher", email="t2@test.local")
    make_teacher(db, t2)
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)

    auth_as(client, t1, ["teacher"])
    r = client.post("/api/v1/grades", json={
        "student_id": st1.id, "subject": "رياضيات",
        "exam_title": "فرض 1", "score": 12, "max_score": 20,
    })
    grade_id = r.json()["id"]

    auth_as(client, t2, ["teacher"])
    r = client.patch(f"/api/v1/grades/{grade_id}", json={"score": 19})
    assert r.status_code == 403


def test_student_cannot_create_grade(client, db):
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)
    auth_as(client, s1, ["student"])
    r = client.post("/api/v1/grades", json={
        "student_id": st1.id, "subject": "رياضيات",
        "exam_title": "فرض 1", "score": 12, "max_score": 20,
    })
    assert r.status_code == 403


def test_student_sees_only_own_grades(client, db):
    teacher = make_user(db, role="teacher", email="t@test.local")
    make_teacher(db, teacher)
    s1 = make_user(db, role="student", email="s1@test.local")
    st1 = make_student(db, s1)
    s2 = make_user(db, role="student", email="s2@test.local")
    st2 = make_student(db, s2)

    auth_as(client, teacher, ["teacher"])
    for st in (st1, st2):
        client.post("/api/v1/grades", json={
            "student_id": st.id, "subject": "رياضيات",
            "exam_title": "فرض 1", "score": 10, "max_score": 20,
        })

    auth_as(client, s1, ["student"])
    r = client.get("/api/v1/grades/mine")
    assert r.status_code == 200
    assert len(r.json()) == 1
    assert r.json()[0]["student_id"] == st1.id


def test_user_cannot_change_own_status(client, db):
    s1 = make_user(db, role="student", email="s1@test.local")
    auth_as(client, s1, ["student"])
    r = client.patch(f"/api/v1/users/{s1.id}", json={"status": "ok"})
    assert r.status_code == 403
