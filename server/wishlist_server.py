#!/usr/bin/env python3
"""Сервер «Вишлиста» для двоих. Один файл, только стандартная библиотека Python 3.9+.

Отвечает на те же запросы, что приложение шлёт в Supabase: вход, таблицы, функции,
фотографии и живой канал. Поэтому приложению всё равно, куда подключаться: сюда или
в настоящий Supabase со схемой из supabase/schema.sql. Правила здесь те же:

  - данные пары видят и меняют только два её участника;
  - в пару попадают по одноразовому коду, подбор ограничен;
  - сообщение пишется только от своего имени, время и статусы ставит сервер;
  - удалённое не возвращается, а удалённое сообщение стирается по-настоящему.

Запуск:  python3 server/wishlist_server.py
Данные:  server/data/ (база SQLite, фотографии, config.json с ключом приложения)
"""

import asyncio
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import struct
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import parse_qsl, unquote, urlsplit

ROOT = Path(os.environ.get("WISHLIST_DATA", Path(__file__).resolve().parent / "data"))
MEDIA = ROOT / "media"
CONFIG_PATH = ROOT / "config.json"

UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
DAY_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # без похожих 0/O и 1/I
CURRENCIES = {"RUB", "USD", "EUR", "KZT", "BYN"}
EVENT_KINDS = {"anniversary", "birthday", "first_date", "other"}
MAX_BODY = 6 * 1024 * 1024
MAX_IMAGE = 5 * 1024 * 1024
ACCESS_TTL = 3600
PBKDF2_ROUNDS = 310_000


# ───────────────────────────── Настройки и база ─────────────────────────────

def load_config():
    ROOT.mkdir(parents=True, exist_ok=True)
    MEDIA.mkdir(exist_ok=True)
    os.chmod(ROOT, 0o700)
    defaults = {
        "host": "0.0.0.0",
        "port": 8787,
        # Ключ приложения: без него сервер не отвечает вообще. Не секрет уровня пароля,
        # но посторонним сканерам его взять неоткуда.
        "app_key": "wl_" + secrets.token_urlsafe(24),
        # Сколько аккаунтов можно создать. Для пары хватает двух; запас на случай потерянного пароля.
        "max_users": 4,
        "signups_per_hour": 10,
        # Сколько секунд держать запрос свёрнутого приложения, если новостей нет.
        "wait_seconds": 6 * 3600,
    }
    config = dict(defaults)
    if CONFIG_PATH.exists():
        config.update(json.loads(CONFIG_PATH.read_text()))
    if config != (json.loads(CONFIG_PATH.read_text()) if CONFIG_PATH.exists() else None):
        CONFIG_PATH.write_text(json.dumps(config, indent=2, ensure_ascii=False))
        os.chmod(CONFIG_PATH, 0o600)
    config["port"] = int(os.environ.get("WISHLIST_PORT", config["port"]))
    config["host"] = os.environ.get("WISHLIST_HOST", config["host"])
    return config


def open_db():
    db = sqlite3.connect(ROOT / "wishlist.sqlite3", isolation_level=None)
    db.row_factory = sqlite3.Row
    db.executescript("""
        pragma journal_mode = wal;
        pragma synchronous = full;
        pragma foreign_keys = on;

        create table if not exists users (
            id text primary key, email text not null unique, password text not null, created_at text not null
        );
        create table if not exists sessions (
            access_hash text primary key, refresh_hash text not null unique, user_id text not null references users(id) on delete cascade,
            access_expires real not null, refresh_expires real not null
        );
        create table if not exists couples (
            id text primary key, started_on text, photo_id text, updated_at text not null
        );
        create table if not exists members (
            id text primary key, couple_id text not null references couples(id) on delete cascade,
            user_id text unique references users(id) on delete set null,
            name text not null, role text not null check (role in ('teal', 'pink')),
            shares_last_seen integer not null default 1, shares_read_receipts integer not null default 1,
            last_seen_at text, updated_at text not null,
            unique (couple_id, role)
        );
        -- Желания, даты и сообщения: строка целиком лежит в doc, рядом — то, по чему ищем.
        create table if not exists records (
            tbl text not null, id text not null, couple_id text not null references couples(id) on delete cascade,
            updated_at text not null, doc text not null,
            primary key (tbl, id)
        );
        create index if not exists records_sync on records (tbl, couple_id, updated_at);
        create table if not exists invites (
            code text primary key, couple_id text not null unique references couples(id) on delete cascade, expires real not null
        );
        create table if not exists attempts (kind text not null, who text not null, at real not null);
        create index if not exists attempts_who on attempts (kind, who, at);
    """)
    # Базы, созданные раньше: добавляем то, чего в них ещё нет.
    if "avatar_id" not in [row["name"] for row in db.execute("pragma table_info(members)")]:
        db.execute("alter table members add column avatar_id text")
    return db


CONFIG = load_config()
DB = open_db()
_last_stamp = ""


def stamp():
    """Время сервера, строго возрастающее: по нему телефоны забирают новое."""
    global _last_stamp
    now = datetime.now(timezone.utc)
    text = now.strftime("%Y-%m-%dT%H:%M:%S.%f+00:00")
    if text <= _last_stamp:
        previous = datetime.strptime(_last_stamp, "%Y-%m-%dT%H:%M:%S.%f+00:00")
        text = (previous + timedelta(microseconds=1)).strftime("%Y-%m-%dT%H:%M:%S.%f+00:00")
    _last_stamp = text
    return text


def canonical_time(text):
    """Любое время ISO 8601 → тот же вид, в каком его хранит сервер. None, если это не время."""
    try:
        value = datetime.fromisoformat(str(text).replace("Z", "+00:00").replace(" ", "+"))
    except ValueError:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f+00:00")


class Failure(Exception):
    """Отказ с кодом ответа: сервер понял запрос и не выполнил его."""

    def __init__(self, status, code, message, auth=False):
        super().__init__(message)
        self.status, self.code, self.message, self.auth = status, code, message, auth

    def body(self):
        if self.auth:
            return {"code": self.status, "error_code": self.code, "msg": self.message}
        return {"code": self.code, "message": self.message}


def denied(message="Нет доступа"):
    return Failure(403, "42501", message)


def invalid(message):
    return Failure(400, "22023", message)


def is_uuid(value):
    return isinstance(value, str) and bool(UUID_RE.match(value.lower()))


def uuid_of(value, what="id"):
    if not is_uuid(value):
        raise invalid(f"{what}: нужен идентификатор")
    return value.lower()


def limited(kind, who, limit, window):
    """True, если попыток уже слишком много."""
    DB.execute("delete from attempts where at < ?", (time.time() - 86400,))
    count = DB.execute(
        "select count(*) from attempts where kind = ? and who = ? and at > ?", (kind, who, time.time() - window)
    ).fetchone()[0]
    return count >= limit


def note_attempt(kind, who):
    DB.execute("insert into attempts (kind, who, at) values (?, ?, ?)", (kind, who, time.time()))


# ───────────────────────────── Вход ─────────────────────────────

def hash_password(password, salt=None):
    salt = salt or secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, PBKDF2_ROUNDS)
    return f"pbkdf2${PBKDF2_ROUNDS}${salt.hex()}${digest.hex()}"


def check_password(password, stored):
    try:
        _, rounds, salt, digest = stored.split("$")
        actual = hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt), int(rounds))
    except ValueError:
        return False
    return hmac.compare_digest(actual.hex(), digest)


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def issue_session(user):
    access, refresh = secrets.token_urlsafe(32), secrets.token_urlsafe(32)
    now = time.time()
    DB.execute("delete from sessions where refresh_expires < ?", (now,))
    DB.execute(
        "insert into sessions values (?, ?, ?, ?, ?)",
        (token_hash(access), token_hash(refresh), user["id"], now + ACCESS_TTL, now + 90 * 86400),
    )
    return {
        "access_token": access, "refresh_token": refresh, "token_type": "bearer", "expires_in": ACCESS_TTL,
        "user": {"id": user["id"], "email": user["email"]},
    }


def user_for(token):
    if not token:
        return None
    row = DB.execute(
        "select u.* from sessions s join users u on u.id = s.user_id where s.access_hash = ? and s.access_expires > ?",
        (token_hash(token), time.time()),
    ).fetchone()
    return row


def auth_route(method, path, query, body, token, peer):
    if method != "POST":
        raise Failure(404, "not_found", "Нет такого адреса", auth=True)
    email = str(body.get("email", "")).strip().lower()
    password = str(body.get("password", ""))

    if path == "/auth/v1/signup":
        if limited("signup", peer, CONFIG["signups_per_hour"], 3600):
            raise Failure(429, "over_request_rate_limit", "Слишком много попыток", auth=True)
        note_attempt("signup", peer)
        if not re.match(r"^[^@\s]+@[^@\s]+\.[^@\s]+$", email) or len(email) > 200:
            raise Failure(422, "email_address_invalid", "Проверьте адрес почты", auth=True)
        if len(password) < 6 or len(password) > 200:
            raise Failure(422, "weak_password", "Пароль слишком простой", auth=True)
        if DB.execute("select 1 from users where email = ?", (email,)).fetchone():
            raise Failure(422, "user_already_exists", "Аккаунт с такой почтой уже есть", auth=True)
        if DB.execute("select count(*) from users").fetchone()[0] >= CONFIG["max_users"]:
            raise Failure(422, "signup_disabled", "Регистрация закрыта", auth=True)
        user = {"id": secrets.token_hex(16), "email": email}
        user["id"] = "-".join([user["id"][:8], user["id"][8:12], "4" + user["id"][13:16], "a" + user["id"][17:20], user["id"][20:]])
        DB.execute("insert into users values (?, ?, ?, ?)", (user["id"], email, hash_password(password), stamp()))
        return 200, issue_session(user)

    if path == "/auth/v1/token" and query.get("grant_type") == "password":
        # Подбор пароля: не больше 8 неудач за 15 минут на почту и на адрес.
        if limited("login", email, 8, 900) or limited("login", peer, 30, 900):
            raise Failure(429, "over_request_rate_limit", "Слишком много попыток", auth=True)
        row = DB.execute("select * from users where email = ?", (email,)).fetchone()
        if not row or not check_password(password, row["password"]):
            note_attempt("login", email)
            note_attempt("login", peer)
            raise Failure(400, "invalid_credentials", "Неверная почта или пароль", auth=True)
        return 200, issue_session(row)

    if path == "/auth/v1/token" and query.get("grant_type") == "refresh_token":
        row = DB.execute(
            "select u.*, s.access_hash from sessions s join users u on u.id = s.user_id "
            "where s.refresh_hash = ? and s.refresh_expires > ?",
            (token_hash(str(body.get("refresh_token", ""))), time.time()),
        ).fetchone()
        if not row:
            raise Failure(400, "refresh_token_not_found", "Вход устарел", auth=True)
        # Старый вход живёт ещё две минуты: ответ на обновление мог не дойти до телефона.
        DB.execute(
            "update sessions set refresh_expires = ?, access_expires = min(access_expires, ?) where access_hash = ?",
            (time.time() + 120, time.time() + 120, row["access_hash"]),
        )
        return 200, issue_session(row)

    if path == "/auth/v1/logout":
        if token:
            DB.execute("delete from sessions where access_hash = ?", (token_hash(token),))
        return 204, None

    raise Failure(404, "not_found", "Нет такого адреса", auth=True)


# ───────────────────────────── Пара ─────────────────────────────

def member_of(user):
    return DB.execute("select * from members where user_id = ?", (user["id"],)).fetchone()


def member_json(row):
    return {
        "id": row["id"], "couple_id": row["couple_id"], "user_id": row["user_id"], "name": row["name"], "role": row["role"],
        "shares_last_seen": bool(row["shares_last_seen"]), "shares_read_receipts": bool(row["shares_read_receipts"]),
        "last_seen_at": row["last_seen_at"] if row["shares_last_seen"] else None, "updated_at": row["updated_at"],
        "avatar_id": row["avatar_id"],
    }


def space_json(couple_id):
    couple = DB.execute("select * from couples where id = ?", (couple_id,)).fetchone()
    members = DB.execute("select * from members where couple_id = ? order by role desc", (couple_id,)).fetchall()
    return {
        "id": couple["id"], "started_on": couple["started_on"], "photo_id": couple["photo_id"],
        "updated_at": couple["updated_at"], "members": [member_json(m) for m in members],
    }


def clean_name(value):
    name = str(value or "").strip()[:60]
    if not name:
        raise invalid("Имя не может быть пустым")
    return name


def rpc(name, args, user):
    me = member_of(user)
    couple = me["couple_id"] if me else None

    if name == "create_couple":
        new_couple, my_id, partner_id = (uuid_of(args.get(k), k) for k in ("p_couple", "p_me", "p_partner"))
        role = args.get("p_my_role")
        if role not in ("teal", "pink"):
            raise invalid("bad_role")
        if me:
            # Повтор после обрыва связи: пара уже создана этим же запросом.
            if me["id"] == my_id and couple == new_couple:
                return None
            raise Failure(409, "P0001", "already_in_couple")
        started = args.get("p_started_on")
        if started is not None and not DAY_RE.match(str(started)):
            raise invalid("p_started_on")
        now = stamp()
        try:
            DB.execute("begin")
            DB.execute("insert into couples values (?, ?, null, ?)", (new_couple, started, now))
            DB.execute(
                "insert into members (id, couple_id, user_id, name, role, updated_at) values (?, ?, ?, ?, ?, ?)",
                (my_id, new_couple, user["id"], clean_name(args.get("p_my_name")), role, now),
            )
            DB.execute(
                "insert into members (id, couple_id, user_id, name, role, updated_at) values (?, ?, null, ?, ?, ?)",
                (partner_id, new_couple, clean_name(args.get("p_partner_name")), "pink" if role == "teal" else "teal", now),
            )
            DB.execute("commit")
        except (sqlite3.IntegrityError, Failure):
            DB.execute("rollback")
            raise Failure(409, "23505", "Такая пара уже есть")
        return None

    if name == "create_invite":
        if not couple:
            raise Failure(400, "P0001", "no_couple")
        if not DB.execute("select 1 from members where couple_id = ? and user_id is null", (couple,)).fetchone():
            raise Failure(400, "P0001", "couple_is_full")
        DB.execute("delete from invites where couple_id = ? or expires < ?", (couple, time.time()))
        code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(8))
        expires = time.time() + 86400
        DB.execute("insert into invites values (?, ?, ?)", (code, couple, expires))
        return {"code": code, "expires_at": datetime.fromtimestamp(expires, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%f+00:00")}

    if name in ("preview_invite", "join_couple"):
        if name == "join_couple" and me:
            return {"status": "already_in_couple"}
        # Подбор кода: после пяти неудач за час аккаунт ждёт.
        if limited("invite", user["id"], 5, 3600):
            return {"status": "rate_limited"}
        code = re.sub(r"[^A-Za-z0-9]", "", str(args.get("p_code", ""))).upper()
        row = DB.execute(
            "select i.couple_id from invites i where i.code = ? and i.expires > ? "
            "and exists (select 1 from members m where m.couple_id = i.couple_id and m.user_id is null)",
            (code, time.time()),
        ).fetchone()
        if not row:
            note_attempt("invite", user["id"])
            return {"status": "invalid"}
        target = row["couple_id"]
        free = DB.execute("select * from members where couple_id = ? and user_id is null", (target,)).fetchone()
        if name == "preview_invite":
            inviter = DB.execute("select name from members where couple_id = ? and user_id is not null", (target,)).fetchone()
            return {"status": "ok", "inviter_name": inviter["name"] if inviter else "", "your_name": free["name"], "role": free["role"]}
        new_name = str(args.get("p_name") or "").strip()[:60] or free["name"]
        DB.execute("update members set user_id = ?, name = ?, updated_at = ? where id = ?", (user["id"], new_name, stamp(), free["id"]))
        DB.execute("delete from invites where couple_id = ?", (target,))
        DB.execute("delete from attempts where kind = 'invite' and who = ?", (user["id"],))
        notify(target, "members")
        return {"status": "ok"}

    if name == "remove_partner":
        if not couple:
            raise Failure(400, "P0001", "no_couple")
        DB.execute(
            "update members set user_id = null, last_seen_at = null, updated_at = ? "
            "where couple_id = ? and user_id is not null and user_id <> ?",
            (stamp(), couple, user["id"]),
        )
        DB.execute("delete from invites where couple_id = ?", (couple,))
        notify(couple, "members")
        return None

    if name == "leave_couple":
        if not couple:
            return None
        DB.execute("update members set user_id = null, last_seen_at = null, updated_at = ? where id = ?", (stamp(), me["id"]))
        DB.execute("delete from invites where couple_id = ?", (couple,))
        if not DB.execute("select 1 from members where couple_id = ? and user_id is not null", (couple,)).fetchone():
            delete_couple(couple)
        notify(couple, "members")
        return None

    if name == "delete_couple":
        if couple:
            delete_couple(couple)
            notify(couple, "couples")
        return None

    if name in ("mark_delivered", "mark_read"):
        if not me:
            return None
        reads = name == "mark_read" and me["shares_read_receipts"]
        changed = False
        for row in DB.execute("select id, doc from records where tbl = 'messages' and couple_id = ?", (couple,)).fetchall():
            doc = json.loads(row["doc"])
            if doc["sender_id"] == me["id"] or doc.get("deleted_at"):
                continue
            if doc.get("delivered_at") and (not reads or doc.get("read_at")):
                continue
            now = stamp()
            doc["delivered_at"] = doc.get("delivered_at") or now
            if reads:
                doc["read_at"] = now
            doc["updated_at"] = now
            DB.execute("update records set updated_at = ?, doc = ? where tbl = 'messages' and id = ?", (now, json.dumps(doc), row["id"]))
            changed = True
        if changed:
            notify(couple, "messages")
        return None

    if name == "delete_message":
        if not me:
            return None
        row = DB.execute("select doc from records where tbl = 'messages' and id = ? and couple_id = ?", (uuid_of(args.get("p_id"), "p_id"), couple)).fetchone()
        if not row:
            return None
        doc = json.loads(row["doc"])
        if doc["sender_id"] != me["id"] or doc.get("deleted_at"):
            return None
        if doc.get("image_id"):
            remove_file(couple, doc["image_id"])
        now = stamp()
        # Текст и фото стираются по-настоящему, остаётся только отметка.
        doc.update(deleted_at=now, updated_at=now, text="", image_id=None)
        DB.execute("update records set updated_at = ?, doc = ? where tbl = 'messages' and id = ?", (now, json.dumps(doc), doc["id"]))
        notify(couple, "messages")
        return None

    if name in ("edit_message", "react_message"):
        if not me:
            return None
        row = DB.execute("select doc from records where tbl = 'messages' and id = ? and couple_id = ?", (uuid_of(args.get("p_id"), "p_id"), couple)).fetchone()
        doc = json.loads(row["doc"]) if row else None
        if not doc or doc.get("deleted_at"):
            return None
        now = stamp()
        if name == "edit_message":
            # Править можно только свой текст.
            text = text_field(args, "p_text", 4000)
            if doc["sender_id"] != me["id"] or not text or text == doc.get("text"):
                return None
            doc.update(text=text, edited_at=now)
        else:
            # Реакцию ставит тот, кому написали.
            reaction = args.get("p_reaction")
            if doc["sender_id"] == me["id"] or not (reaction is None or (isinstance(reaction, str) and 0 < len(reaction) <= 8)):
                return None
            doc["reaction"] = reaction
        doc["updated_at"] = now
        DB.execute("update records set updated_at = ?, doc = ? where tbl = 'messages' and id = ?", (now, json.dumps(doc, ensure_ascii=False), doc["id"]))
        notify(couple, "messages")
        return None

    raise Failure(404, "PGRST202", "Нет такой функции")


def delete_couple(couple):
    DB.execute("delete from couples where id = ?", (couple,))
    folder = MEDIA / couple
    if folder.is_dir():
        for file in folder.iterdir():
            file.unlink()
        folder.rmdir()


# ───────────────────────────── Желания, даты, сообщения ─────────────────────────────

def text_field(row, key, limit, required=False):
    value = row.get(key, "")
    if not isinstance(value, str) or len(value) > limit or (required and not value.strip()):
        raise invalid(f"{key}: неверное значение")
    return value


def bool_field(row, key, default):
    value = row.get(key, default)
    if not isinstance(value, bool):
        raise invalid(f"{key}: нужно да или нет")
    return value


def optional_uuid(row, key):
    return uuid_of(row[key], key) if row.get(key) is not None else None


def member_in(couple, member_id, key):
    member_id = uuid_of(member_id, key)
    if not DB.execute("select 1 from members where id = ? and couple_id = ?", (member_id, couple)).fetchone():
        raise Failure(409, "23503", f"{key}: нет такого участника пары")
    return member_id


def clean_record(table, row, couple, me, old):
    """Проверяет строку от телефона и возвращает то, что ляжет в базу."""
    now = stamp()
    created = (old or {}).get("created_at") or canonical_time(row.get("created_at")) or now
    deleted = (old or {}).get("deleted_at") or canonical_time(row.get("deleted_at")) if row.get("deleted_at") or (old or {}).get("deleted_at") else None
    base = {"id": uuid_of(row.get("id")), "couple_id": couple, "created_at": created, "updated_at": now, "deleted_at": deleted, "updated_by": me["id"]}

    if table == "wishes":
        price = row.get("price_minor")
        if price is not None and (not isinstance(price, int) or isinstance(price, bool) or price < 0):
            raise invalid("price_minor")
        currency = row.get("price_currency")
        if currency is not None and currency not in CURRENCIES:
            raise invalid("price_currency")
        links = row.get("links", [])
        images = row.get("image_ids", [])
        if not isinstance(links, list) or len(links) > 30 or not all(isinstance(x, str) and len(x) <= 2000 for x in links):
            raise invalid("links")
        if not isinstance(images, list) or len(images) > 30:
            raise invalid("image_ids")
        return dict(
            base, owner_id=member_in(couple, row.get("owner_id"), "owner_id"),
            title=text_field(row, "title", 500, required=True), note=text_field(row, "note", 5000),
            price_minor=price, price_currency=currency, links=links, image_ids=[uuid_of(x, "image_ids") for x in images],
            is_top_wish=bool_field(row, "is_top_wish", False), is_fulfilled=bool_field(row, "is_fulfilled", False),
        )

    if table == "events":
        if row.get("kind") not in EVENT_KINDS:
            raise invalid("kind")
        if not DAY_RE.match(str(row.get("day", ""))):
            raise invalid("day")
        return dict(
            base, kind=row["kind"], title=text_field(row, "title", 200, required=True), note=text_field(row, "note", 5000),
            day=row["day"], repeats_yearly=bool_field(row, "repeats_yearly", True),
            person_id=member_in(couple, row["person_id"], "person_id") if row.get("person_id") is not None else None,
            image_id=optional_uuid(row, "image_id"),
        )

    # Сообщение: только от своего имени. Время и статусы ставит сервер.
    if row.get("sender_id", "").lower() != me["id"]:
        raise denied("Писать можно только от своего имени")
    text = text_field(row, "text", 4000)
    image = optional_uuid(row, "image_id")
    if not text and not image:
        raise invalid("empty_message")
    return dict(
        base, sender_id=me["id"], text=text, image_id=image, reply_to_id=optional_uuid(row, "reply_to_id"),
        created_at=now, deleted_at=None, delivered_at=None, read_at=None, edited_at=None, reaction=None,
    )


def rest_route(method, path, query, body, headers, user):
    parts = path.split("/")[3:]
    table = parts[0] if parts else ""
    me = member_of(user)
    couple = me["couple_id"] if me else None

    if table == "rpc" and method == "POST" and len(parts) == 2:
        result = rpc(parts[1], body if isinstance(body, dict) else {}, user)
        return (204, None) if result is None else (200, result)

    if table == "couples":
        if method == "GET":
            return 200, [space_json(couple)] if couple else []
        if method == "PATCH" and couple:
            fields = {}
            if "started_on" in body:
                if body["started_on"] is not None and not DAY_RE.match(str(body["started_on"])):
                    raise invalid("started_on")
                fields["started_on"] = body["started_on"]
            if "photo_id" in body:
                fields["photo_id"] = optional_uuid(body, "photo_id")
            if fields:
                fields["updated_at"] = stamp()
                DB.execute(f"update couples set {', '.join(k + ' = ?' for k in fields)} where id = ?", (*fields.values(), couple))
                notify(couple, "couples")
            return 204, None

    if table == "members" and method == "PATCH" and couple:
        target = DB.execute(
            "select * from members where id = ? and couple_id = ?", (str(query.get("id", "")).replace("eq.", "").lower(), couple)
        ).fetchone()
        # Менять можно себя и место, которое ещё никто не занял.
        if target and (target["user_id"] == user["id"] or target["user_id"] is None):
            fields = {}
            if "name" in body:
                fields["name"] = clean_name(body["name"])
            for key in ("shares_last_seen", "shares_read_receipts"):
                if key in body:
                    fields[key] = 1 if bool_field(body, key, True) else 0
            # Аватарку ставит только сам человек.
            if "avatar_id" in body and target["user_id"] == user["id"]:
                fields["avatar_id"] = optional_uuid(body, "avatar_id")
            if "last_seen_at" in body and target["user_id"] == user["id"]:
                fields["last_seen_at"] = stamp()
            shares = fields.get("shares_last_seen", target["shares_last_seen"])
            if not shares:
                fields["last_seen_at"] = None  # человек скрыл время в сети: сервер его не хранит
            if fields:
                fields["updated_at"] = stamp()
                DB.execute(f"update members set {', '.join(k + ' = ?' for k in fields)} where id = ?", (*fields.values(), target["id"]))
                notify(couple, "members")
        return 204, None

    if table in ("wishes", "events", "messages"):
        if method == "GET":
            asked = str(query.get("couple_id", "")).replace("eq.", "").lower()
            if not couple or asked != couple:
                return 200, []  # чужую пару не показываем, как будто её нет
            since = canonical_time(str(query.get("updated_at", "")).replace("gte.", "")) if query.get("updated_at") else None
            try:
                limit = max(1, min(1000, int(query.get("limit", 500))))
                offset = max(0, int(query.get("offset", 0)))
            except ValueError:
                raise invalid("limit")
            rows = DB.execute(
                "select doc from records where tbl = ? and couple_id = ? and updated_at >= ? order by updated_at, id limit ? offset ?",
                (table, couple, since or "", limit, offset),
            ).fetchall()
            return 200, [json.loads(r["doc"]) for r in rows]

        if method == "POST":
            if not couple or not isinstance(body, dict):
                raise denied()
            if str(body.get("couple_id", "")).lower() != couple:
                raise denied("Запись принадлежит другой паре")
            record_id = uuid_of(body.get("id"))
            existing = DB.execute("select couple_id, doc from records where tbl = ? and id = ?", (table, record_id)).fetchone()
            if existing and existing["couple_id"] != couple:
                raise denied()
            if existing and (table == "messages" or "ignore-duplicates" in headers.get("prefer", "")):
                return 201, None  # повторная отправка: запись уже есть
            doc = clean_record(table, body, couple, me, json.loads(existing["doc"]) if existing else None)
            DB.execute(
                "insert into records (tbl, id, couple_id, updated_at, doc) values (?, ?, ?, ?, ?) "
                "on conflict (tbl, id) do update set updated_at = excluded.updated_at, doc = excluded.doc",
                (table, record_id, couple, doc["updated_at"], json.dumps(doc, ensure_ascii=False)),
            )
            notify(couple, table)
            if not doc["deleted_at"]:
                wake_partner(couple, me["id"])
            return 201, None

    raise Failure(404, "PGRST205", "Нет такого адреса")


# ───────────────────────────── Фотографии ─────────────────────────────

FILE_RE = re.compile(r"^([0-9a-f-]{36})/([0-9a-f-]{36})\.jpg$")


def file_path(name, couple):
    """Путь к файлу. Только своя папка и только имя вида <пара>/<фото>.jpg."""
    match = FILE_RE.match(name)
    if not match or not is_uuid(match.group(1)) or not is_uuid(match.group(2)) or match.group(1) != couple:
        raise denied()
    return MEDIA / match.group(1) / f"{match.group(2)}.jpg"


def remove_file(couple, image_id):
    try:
        (MEDIA / couple / f"{image_id}.jpg").unlink()
    except OSError:
        pass


def storage_route(method, path, body, raw, user):
    me = member_of(user)
    if not me:
        raise denied()
    couple = me["couple_id"]
    rest = path[len("/storage/v1/object/"):]

    if method == "GET" and rest.startswith("authenticated/couple-media/"):
        target = file_path(rest[len("authenticated/couple-media/"):], couple)
        if not target.is_file():
            raise Failure(404, "not_found", "Файла нет")
        return 200, target.read_bytes()

    if method == "POST" and rest.startswith("list/couple-media"):
        if str(body.get("prefix", "")).strip("/") != couple:
            raise denied()
        folder = MEDIA / couple
        return 200, [{"name": f.name} for f in sorted(folder.iterdir())][:1000] if folder.is_dir() else []

    if method == "POST" and rest.startswith("couple-media/"):
        target = file_path(rest[len("couple-media/"):], couple)
        if len(raw) > MAX_IMAGE or raw[:3] != b"\xff\xd8\xff":
            raise Failure(400, "invalid_mime_type", "Нужна картинка JPEG до 5 МБ")
        if target.exists():
            raise Failure(409, "Duplicate", "Файл уже загружен")
        target.parent.mkdir(exist_ok=True)
        temporary = target.with_suffix(".part")
        temporary.write_bytes(raw)
        temporary.replace(target)
        return 200, {"Key": rest}

    if method == "DELETE" and rest.strip("/") == "couple-media":
        for name in (body.get("prefixes") or [])[:1000]:
            try:
                file_path(str(name), couple).unlink()
            except (OSError, Failure):
                pass
        return 200, []

    raise Failure(404, "not_found", "Нет такого адреса")


# ───────────────────────────── Живой канал ─────────────────────────────

SOCKETS = set()


class Socket:
    """Одно подключение телефона. Темы — как в Supabase Realtime."""

    def __init__(self, writer):
        self.writer = writer
        self.tables = None   # пара, за таблицами которой следит телефон
        self.live = None     # пара, в канале которой ходит «печатает…»
        self.topics = {}

    def send(self, message):
        data = json.dumps(message, ensure_ascii=False).encode()
        header = bytearray([0x81])
        if len(data) < 126:
            header.append(len(data))
        elif len(data) < 65536:
            header += bytes([126]) + struct.pack(">H", len(data))
        else:
            header += bytes([127]) + struct.pack(">Q", len(data))
        try:
            self.writer.write(bytes(header) + data)
        except Exception:
            SOCKETS.discard(self)


def notify(couple, table):
    """Сообщает телефонам пары, что таблица изменилась. Самих данных в сообщении нет:
    телефон забирает их обычным запросом, где действуют правила доступа."""
    for socket in list(SOCKETS):
        if socket.tables == couple:
            socket.send({
                "topic": socket.topics["tables"], "event": "postgres_changes", "ref": None,
                "payload": {"data": {"schema": "public", "table": table, "type": "UPDATE"}, "ids": []},
            })


# Свёрнутые приложения: каждое держит один запрос и ждёт новостей от партнёра.
WAITERS = {}


def wake_partner(couple, author):
    for future, (waiting_couple, member) in list(WAITERS.items()):
        if waiting_couple == couple and member != author and not future.done():
            future.set_result(True)


def has_news(me, since):
    """Есть ли то, чего этот телефон ещё не видел: пока он переподключался, партнёр мог написать."""
    for row in DB.execute("select doc from records where tbl = 'messages' and couple_id = ?", (me["couple_id"],)):
        doc = json.loads(row["doc"])
        if doc["sender_id"] != me["id"] and not doc.get("delivered_at") and not doc.get("deleted_at"):
            return True
    if not since:
        return False
    for row in DB.execute(
        "select doc from records where tbl in ('wishes', 'events') and couple_id = ? and updated_at > ?", (me["couple_id"], since)
    ):
        doc = json.loads(row["doc"])
        if doc.get("updated_by") not in (None, me["id"]) and not doc.get("deleted_at"):
            return True
    return False


async def serve_wait(writer, headers, query, client):
    """Отвечает, когда появились новости. До тех пор раз в минуту шлёт пробел, чтобы соединение не считали мёртвым."""
    bearer = headers.get("authorization", "")
    user = user_for(bearer[7:]) if hmac.compare_digest(headers.get("apikey", ""), CONFIG["app_key"]) else None
    me = member_of(user) if user else None
    if not me:
        writer.write(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        return await writer.drain()
    print(f"{time.strftime('%H:%M:%S')} {client} ждёт новостей", flush=True)
    writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
    await writer.drain()
    future = asyncio.get_running_loop().create_future()
    WAITERS[future] = (me["couple_id"], me["id"])
    try:
        deadline = time.time() + CONFIG["wait_seconds"]
        if not has_news(me, canonical_time(query.get("since", ""))):
            while time.time() < deadline:
                done, _ = await asyncio.wait([future], timeout=min(60, max(0.1, deadline - time.time())))
                if done:
                    break
                if writer.is_closing():
                    return
                writer.write(b"1\r\n \r\n")
                await writer.drain()
        writer.write(b"2\r\nok\r\n0\r\n\r\n")
        await writer.drain()
        print(f"{time.strftime('%H:%M:%S')} {client} разбужен", flush=True)
    finally:
        WAITERS.pop(future, None)


def socket_message(socket, message):
    topic, event, ref = message.get("topic", ""), message.get("event", ""), message.get("ref")
    payload = message.get("payload") or {}

    def reply(status, response=None):
        socket.send({"topic": topic, "event": "phx_reply", "ref": ref, "payload": {"status": status, "response": response or {}}})

    if event == "heartbeat":
        return reply("ok")

    if event == "phx_join":
        user = user_for(payload.get("access_token"))
        me = member_of(user) if user else None
        kind, _, couple = topic[len("realtime:"):].rpartition(":")
        # В канал пары пускаем только её участника.
        if not me or couple != me["couple_id"] or kind not in ("tables", "couple"):
            return reply("error", {"reason": "Unauthorized"})
        if kind == "tables":
            socket.tables = couple
            socket.topics["tables"] = topic
        else:
            socket.live = couple
            socket.topics["live"] = topic
        return reply("ok", {"postgres_changes": []})

    if event == "broadcast" and socket.live and topic == socket.topics.get("live"):
        inner = json.dumps(payload)
        if len(inner) > 2000:
            return
        for other in list(SOCKETS):
            if other is not socket and other.live == socket.live:
                other.send({"topic": other.topics["live"], "event": "broadcast", "ref": None, "payload": payload})
        return

    if event == "phx_leave":
        return reply("ok")


async def serve_socket(reader, writer, key):
    accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
    writer.write(
        f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n".encode()
    )
    await writer.drain()
    socket = Socket(writer)
    SOCKETS.add(socket)
    buffer = b""
    try:
        while True:
            # Телефон шлёт пульс раз в 25 секунд. Молчит две минуты — соединение мёртвое.
            head = await asyncio.wait_for(reader.readexactly(2), timeout=120)
            opcode, length = head[0] & 0x0F, head[1] & 0x7F
            final, masked = head[0] & 0x80, head[1] & 0x80
            if length == 126:
                length = struct.unpack(">H", await reader.readexactly(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", await reader.readexactly(8))[0]
            if length > 256 * 1024 or not masked:
                break
            mask = await reader.readexactly(4)
            data = await reader.readexactly(length)
            data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
            if opcode == 0x8:
                break
            if opcode == 0x9:
                writer.write(bytes([0x8A, len(data)]) + data if len(data) < 126 else b"\x8a\x00")
                continue
            if opcode in (0x1, 0x0):
                buffer += data
                if len(buffer) > 512 * 1024:
                    break
                if final:
                    text, buffer = buffer, b""
                    try:
                        socket_message(socket, json.loads(text))
                    except (ValueError, AttributeError, KeyError):
                        pass
                    await writer.drain()
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, ConnectionError):
        pass
    finally:
        SOCKETS.discard(socket)


# ───────────────────────────── HTTP ─────────────────────────────

REASONS = {200: "OK", 201: "Created", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
           404: "Not Found", 409: "Conflict", 413: "Payload Too Large", 422: "Unprocessable Entity", 429: "Too Many Requests",
           500: "Internal Server Error"}


def handle(method, target, headers, raw, peer):
    """Один запрос → (код, тело). Тело — bytes, объект для JSON или None."""
    url = urlsplit(target)
    path = unquote(url.path)
    query = dict(parse_qsl(url.query))

    if path == "/health":
        return 200, {"status": "ok"}
    # Без ключа приложения сервер ничего не рассказывает даже о том, что он такое.
    if not hmac.compare_digest(headers.get("apikey", ""), CONFIG["app_key"]):
        raise Failure(401, "no_api_key", "Нужен ключ приложения", auth=True)

    is_upload = path.startswith("/storage/v1/object/couple-media/") and method == "POST"
    body = {}
    if raw and not is_upload:
        try:
            body = json.loads(raw)
        except ValueError:
            raise invalid("Тело запроса — не JSON")
        if not isinstance(body, dict):
            raise invalid("Тело запроса — не объект")

    bearer = headers.get("authorization", "")
    token = bearer[7:] if bearer.lower().startswith("bearer ") else ""
    if path.startswith("/auth/v1/"):
        return auth_route(method, path, query, body, token, peer)

    user = user_for(token)
    if not user:
        raise Failure(401, "PGRST301", "Вход устарел")
    if path.startswith("/rest/v1/"):
        return rest_route(method, path, query, body, headers, user)
    if path.startswith("/storage/v1/object/"):
        return storage_route(method, path, body, raw, user)
    raise Failure(404, "not_found", "Нет такого адреса")


async def serve(reader, writer):
    peer = (writer.get_extra_info("peername") or ["?"])[0]
    try:
        while True:
            try:
                head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=75)
            except (asyncio.IncompleteReadError, asyncio.TimeoutError, asyncio.LimitOverrunError, ConnectionError):
                return
            lines = head.decode("latin-1").split("\r\n")
            try:
                method, target, _ = lines[0].split(" ", 2)
            except ValueError:
                return
            headers = {}
            for line in lines[1:]:
                name, _, value = line.partition(":")
                if name:
                    headers[name.strip().lower()] = value.strip()
            # За Cloudflare настоящий адрес телефона приходит в заголовке.
            client = headers.get("cf-connecting-ip") or peer

            if headers.get("upgrade", "").lower() == "websocket":
                query = dict(parse_qsl(urlsplit(target).query))
                if urlsplit(target).path != "/realtime/v1/websocket" or not hmac.compare_digest(query.get("apikey", ""), CONFIG["app_key"]):
                    writer.write(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                    await writer.drain()
                    return
                await serve_socket(reader, writer, headers.get("sec-websocket-key", ""))
                return

            if urlsplit(target).path == "/wishlist/v1/wait":
                return await serve_wait(writer, headers, dict(parse_qsl(urlsplit(target).query)), client)

            try:
                length = int(headers.get("content-length", 0))
            except ValueError:
                return
            if length > MAX_BODY:
                writer.write(b"HTTP/1.1 413 Payload Too Large\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                await writer.drain()
                return
            raw = await asyncio.wait_for(reader.readexactly(length), timeout=120) if length else b""

            try:
                status, result = handle(method.upper(), target, headers, raw, client)
            except Failure as failure:
                status, result = failure.status, failure.body()
            except Exception as error:  # ошибка в сервере не должна ронять его целиком
                print(f"Ошибка: {method} {urlsplit(target).path}: {error!r}", file=sys.stderr, flush=True)
                if DB.in_transaction:
                    DB.execute("rollback")
                status, result = 500, {"code": "XX000", "message": "Ошибка сервера"}

            # Только адрес и код ответа: ни параметров, ни содержимого в журнале нет.
            print(f"{time.strftime('%H:%M:%S')} {client} {method} {urlsplit(target).path} {status}", flush=True)
            if isinstance(result, (bytes, bytearray)):
                payload, kind = bytes(result), "image/jpeg"
            elif result is None or status == 204:
                payload, kind = b"", "application/json"
            else:
                payload, kind = json.dumps(result, ensure_ascii=False).encode(), "application/json; charset=utf-8"
            writer.write(
                f"HTTP/1.1 {status} {REASONS.get(status, 'OK')}\r\nContent-Type: {kind}\r\nContent-Length: {len(payload)}\r\n"
                f"Cache-Control: no-store\r\nConnection: keep-alive\r\n\r\n".encode() + payload
            )
            await writer.drain()
    except (ConnectionError, asyncio.IncompleteReadError, asyncio.TimeoutError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def main():
    # «Все адреса» — это и IPv4, и IPv6: имя ноутбука в домашней сети ведёт на оба.
    host = None if CONFIG["host"] == "0.0.0.0" else CONFIG["host"]
    server = await asyncio.start_server(serve, host, CONFIG["port"], limit=64 * 1024)
    print(f"Сервер «Вишлиста» слушает {CONFIG['host']}:{CONFIG['port']}. Данные: {ROOT}", flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
