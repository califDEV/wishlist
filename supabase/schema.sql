-- Вишлист для двоих: база данных Supabase.
--
-- Как применить: Supabase → SQL Editor → вставить файл целиком → Run.
-- Повторный запуск безопасен: данные не трогает, только обновляет функции и правила.
--
-- Главное правило: всё, что принадлежит паре, видят и меняют только два её участника.
-- Оно записано в базе (row level security), поэтому его нельзя обойти из приложения
-- или запросом с публичным ключом.

create schema if not exists private;
revoke all on schema private from anon, authenticated;

-- ───────────────────────────── Таблицы ─────────────────────────────

create table if not exists public.couples (
  id          uuid primary key,
  started_on  date,                                   -- день начала отношений
  photo_id    uuid,                                   -- общая фотография
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- Два места в паре. Место существует и до того, как человек подключился:
-- желания принадлежат месту, поэтому отвязка и повторное подключение их не теряют.
create table if not exists public.members (
  id                    uuid primary key,
  couple_id             uuid not null references public.couples (id) on delete cascade,
  user_id               uuid unique references auth.users (id) on delete set null,  -- один аккаунт — одна пара
  name                  text not null check (char_length(name) between 1 and 60),
  role                  text not null check (role in ('teal', 'pink')),
  shares_last_seen      boolean not null default true,
  shares_read_receipts  boolean not null default true,
  last_seen_at          timestamptz,
  updated_at            timestamptz not null default now(),
  avatar_id             uuid,                           -- фото профиля
  unique (couple_id, role),                           -- мест ровно два
  unique (id, couple_id)
);

create table if not exists public.wishes (
  id              uuid primary key,
  couple_id       uuid not null references public.couples (id) on delete cascade,
  owner_id        uuid not null,
  title           text not null check (char_length(title) between 1 and 500),
  note            text not null default '' check (char_length(note) <= 5000),
  price_minor     bigint check (price_minor >= 0),    -- цена в копейках
  price_currency  text check (price_currency in ('RUB', 'USD', 'EUR', 'KZT', 'BYN')),
  links           text[] not null default '{}',
  image_ids       uuid[] not null default '{}',
  is_top_wish     boolean not null default false,
  is_fulfilled    boolean not null default false,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz,                        -- отметка об удалении
  foreign key (owner_id, couple_id) references public.members (id, couple_id) on delete cascade
);
create index if not exists wishes_sync on public.wishes (couple_id, updated_at);

create table if not exists public.events (
  id              uuid primary key,
  couple_id       uuid not null references public.couples (id) on delete cascade,
  kind            text not null check (kind in ('anniversary', 'birthday', 'first_date', 'other')),
  title           text not null check (char_length(title) between 1 and 200),
  note            text not null default '' check (char_length(note) <= 5000),
  day             date not null,
  repeats_yearly  boolean not null default true,
  person_id       uuid,
  image_id        uuid,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz,
  foreign key (person_id, couple_id) references public.members (id, couple_id) on delete cascade
);
create index if not exists events_sync on public.events (couple_id, updated_at);

create table if not exists public.messages (
  id            uuid primary key,
  couple_id     uuid not null references public.couples (id) on delete cascade,
  sender_id     uuid not null,
  text          text not null default '' check (char_length(text) <= 4000),
  image_id      uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  delivered_at  timestamptz,
  read_at       timestamptz,
  deleted_at    timestamptz,
  foreign key (sender_id, couple_id) references public.members (id, couple_id) on delete cascade
);
create index if not exists messages_sync on public.messages (couple_id, updated_at);

-- Базы, созданные раньше: добавляем то, чего в них ещё нет.
alter table public.members  add column if not exists avatar_id   uuid;
alter table public.messages add column if not exists reply_to_id uuid;          -- на какое сообщение это ответ
alter table public.messages add column if not exists edited_at   timestamptz;
alter table public.messages add column if not exists reaction    text check (char_length(reaction) between 1 and 8);  -- ставит получатель

-- Служебное: коды приглашений и счётчик неудачных попыток. Снаружи недоступны.
create table if not exists private.invites (
  code        text primary key,
  couple_id   uuid not null unique references public.couples (id) on delete cascade,
  created_by  uuid not null,
  expires_at  timestamptz not null
);

create table if not exists private.join_attempts (
  user_id       uuid not null,
  attempted_at  timestamptz not null default now()
);
create index if not exists join_attempts_user on private.join_attempts (user_id, attempted_at);

-- ───────────────────────────── Кто я ─────────────────────────────

create or replace function public.my_couple_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select couple_id from public.members where user_id = auth.uid()
$$;

create or replace function public.my_member_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.members where user_id = auth.uid()
$$;

-- ───────────────────────────── Триггеры ─────────────────────────────

-- Время изменения ставит сервер: по нему телефоны забирают новое.
create or replace function private.touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create or replace function private.touch_member() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  -- Человек скрыл время в сети: сервер его не хранит.
  if not new.shares_last_seen then new.last_seen_at := null; end if;
  return new;
end $$;

-- Желания и даты: удалённое не возвращается, даже если со второго телефона придёт старая правка.
create or replace function private.touch_record() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  if tg_op = 'UPDATE' then
    new.created_at := old.created_at;
    if old.deleted_at is not null then new.deleted_at := old.deleted_at; end if;
  end if;
  return new;
end $$;

-- Сообщение: время и статусы ставит сервер, отправитель их подделать не может.
create or replace function private.stamp_message() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.created_at := now();
  new.updated_at := now();
  new.delivered_at := null;
  new.read_at := null;
  new.deleted_at := null;
  if new.text = '' and new.image_id is null then
    raise exception 'empty_message';
  end if;
  return new;
end $$;

drop trigger if exists touch on public.couples;
create trigger touch before insert or update on public.couples for each row execute function private.touch();
drop trigger if exists touch on public.members;
create trigger touch before insert or update on public.members for each row execute function private.touch_member();
drop trigger if exists touch on public.wishes;
create trigger touch before insert or update on public.wishes for each row execute function private.touch_record();
drop trigger if exists touch on public.events;
create trigger touch before insert or update on public.events for each row execute function private.touch_record();
drop trigger if exists stamp on public.messages;
create trigger stamp before insert on public.messages for each row execute function private.stamp_message();
drop trigger if exists touch on public.messages;
create trigger touch before update on public.messages for each row execute function private.touch();

-- ───────────────────────────── Правила доступа ─────────────────────────────

alter table public.couples  enable row level security;
alter table public.members  enable row level security;
alter table public.wishes   enable row level security;
alter table public.events   enable row level security;
alter table public.messages enable row level security;
alter table private.invites enable row level security;
alter table private.join_attempts enable row level security;

-- Без входа в аккаунт нельзя ничего. Вошедшему — только перечисленное ниже.
revoke all on public.couples, public.members, public.wishes, public.events, public.messages from anon, authenticated;

grant select on public.couples to authenticated;
grant update (started_on, photo_id) on public.couples to authenticated;

grant select on public.members to authenticated;
grant update (name, shares_last_seen, shares_read_receipts, last_seen_at, avatar_id) on public.members to authenticated;

-- Строки не удаляются, а помечаются удалёнными: иначе второй телефон об этом не узнает.
grant select, insert, update on public.wishes to authenticated;
grant select, insert, update on public.events to authenticated;

-- Сообщения только добавляются. Прочтение и удаление идут через функции ниже.
grant select, insert on public.messages to authenticated;

drop policy if exists "своя пара: чтение" on public.couples;
create policy "своя пара: чтение" on public.couples for select to authenticated
  using (id = (select public.my_couple_id()));
drop policy if exists "своя пара: настройки" on public.couples;
create policy "своя пара: настройки" on public.couples for update to authenticated
  using (id = (select public.my_couple_id()))
  with check (id = (select public.my_couple_id()));

drop policy if exists "участники своей пары" on public.members;
create policy "участники своей пары" on public.members for select to authenticated
  using (couple_id = (select public.my_couple_id()));
-- Менять можно себя и место, которое ещё никто не занял (имя для того, кого пригласят).
drop policy if exists "свой профиль" on public.members;
create policy "свой профиль" on public.members for update to authenticated
  using (couple_id = (select public.my_couple_id()) and (user_id = (select auth.uid()) or user_id is null))
  with check (couple_id = (select public.my_couple_id()));

drop policy if exists "желания своей пары" on public.wishes;
create policy "желания своей пары" on public.wishes for all to authenticated
  using (couple_id = (select public.my_couple_id()))
  with check (couple_id = (select public.my_couple_id()));

drop policy if exists "даты своей пары" on public.events;
create policy "даты своей пары" on public.events for all to authenticated
  using (couple_id = (select public.my_couple_id()))
  with check (couple_id = (select public.my_couple_id()));

drop policy if exists "переписка своей пары" on public.messages;
create policy "переписка своей пары" on public.messages for select to authenticated
  using (couple_id = (select public.my_couple_id()));
drop policy if exists "пишу только от своего имени" on public.messages;
create policy "пишу только от своего имени" on public.messages for insert to authenticated
  with check (couple_id = (select public.my_couple_id()) and sender_id = (select public.my_member_id()));

-- ───────────────────────────── Создание пары и приглашение ─────────────────────────────

-- Идентификаторы придумывает телефон: повторный вызов после обрыва связи ничего не дублирует.
create or replace function public.create_couple(
  p_couple uuid, p_me uuid, p_partner uuid,
  p_my_name text, p_partner_name text, p_my_role text,
  p_started_on date default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_existing public.members;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if p_my_role not in ('teal', 'pink') then raise exception 'bad_role'; end if;

  select * into v_existing from public.members where user_id = auth.uid();
  if found then
    if v_existing.id = p_me and v_existing.couple_id = p_couple then return; end if;
    raise exception 'already_in_couple';
  end if;

  insert into public.couples (id, started_on) values (p_couple, p_started_on);
  insert into public.members (id, couple_id, user_id, name, role) values
    (p_me, p_couple, auth.uid(), p_my_name, p_my_role),
    (p_partner, p_couple, null, p_partner_name, case p_my_role when 'teal' then 'pink' else 'teal' end);
end $$;

-- Восемь случайных символов без похожих друг на друга (нет 0/O, 1/I): 32^8 вариантов.
create or replace function private.random_code() returns text
language sql volatile set search_path = '' as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + get_byte(uuid_send(gen_random_uuid()), 0) % 32, 1), '')
  from generate_series(1, 8)
$$;

-- Новый код приглашения. Прежний перестаёт действовать. Код живёт сутки и срабатывает один раз.
create or replace function public.create_invite() returns json
language plpgsql security definer set search_path = '' as $$
declare
  v_couple uuid := public.my_couple_id();
  v_code text;
  v_expires timestamptz := now() + interval '24 hours';
begin
  if v_couple is null then raise exception 'no_couple'; end if;
  if not exists (select 1 from public.members where couple_id = v_couple and user_id is null) then
    raise exception 'couple_is_full';
  end if;

  delete from private.invites where couple_id = v_couple or expires_at < now();
  for attempt in 1..5 loop
    v_code := private.random_code();
    begin
      insert into private.invites (code, couple_id, created_by, expires_at) values (v_code, v_couple, auth.uid(), v_expires);
      return json_build_object('code', v_code, 'expires_at', v_expires);
    exception when unique_violation then
      null;  -- такой код уже есть у другой пары: берём следующий
    end;
  end loop;
  raise exception 'invite_failed';
end $$;

-- Ищет пару по коду. Неудачные попытки считаются: после пяти за час подбор останавливается.
create or replace function private.find_invite(p_code text, out status text, out couple uuid)
language plpgsql security definer set search_path = '' as $$
declare
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;

  if (select count(*) from private.join_attempts
      where user_id = auth.uid() and attempted_at > now() - interval '1 hour') >= 5 then
    status := 'rate_limited';
    return;
  end if;

  select i.couple_id into couple from private.invites i
  where i.code = v_code and i.expires_at > now()
    and exists (select 1 from public.members m where m.couple_id = i.couple_id and m.user_id is null);

  if couple is null then
    insert into private.join_attempts (user_id) values (auth.uid());
    status := 'invalid';
  else
    status := 'ok';
  end if;
end $$;

-- К кому ведёт код: показывается перед подтверждением.
create or replace function public.preview_invite(p_code text) returns json
language plpgsql security definer set search_path = '' as $$
declare
  v record;
begin
  select * into v from private.find_invite(p_code);
  if v.status <> 'ok' then return json_build_object('status', v.status); end if;
  return (
    select json_build_object(
      'status', 'ok',
      'inviter_name', (select name from public.members where couple_id = v.couple and user_id is not null limit 1),
      'your_name', m.name,
      'role', m.role)
    from public.members m where m.couple_id = v.couple and m.user_id is null limit 1
  );
end $$;

-- Занимает свободное место в паре.
create or replace function public.join_couple(p_code text, p_name text default null) returns json
language plpgsql security definer set search_path = '' as $$
declare
  v record;
  v_member uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if public.my_couple_id() is not null then return json_build_object('status', 'already_in_couple'); end if;

  select * into v from private.find_invite(p_code);
  if v.status <> 'ok' then return json_build_object('status', v.status); end if;

  update public.members
  set user_id = auth.uid(),
      name = coalesce(nullif(left(btrim(p_name), 60), ''), name)
  where id = (select id from public.members where couple_id = v.couple and user_id is null limit 1 for update)
  returning id into v_member;
  if v_member is null then return json_build_object('status', 'invalid'); end if;

  delete from private.invites where couple_id = v.couple;
  delete from private.join_attempts where user_id = auth.uid();
  return json_build_object('status', 'ok');
end $$;

-- ───────────────────────────── Отвязка и удаление ─────────────────────────────

-- Отключить партнёра: он теряет доступ сразу, данные пары остаются.
create or replace function public.remove_partner() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_couple uuid := public.my_couple_id();
begin
  if v_couple is null then raise exception 'no_couple'; end if;
  update public.members set user_id = null, last_seen_at = null
  where couple_id = v_couple and user_id is distinct from auth.uid() and user_id is not null;
  delete from private.invites where couple_id = v_couple;
end $$;

-- Выйти самому. Если в паре никого не осталось, она удаляется вместе с данными.
create or replace function public.leave_couple() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_couple uuid := public.my_couple_id();
begin
  if v_couple is null then return; end if;
  update public.members set user_id = null, last_seen_at = null where user_id = auth.uid();
  delete from private.invites where couple_id = v_couple;
  if not exists (select 1 from public.members where couple_id = v_couple and user_id is not null) then
    delete from public.couples where id = v_couple;
  end if;
end $$;

-- Удалить пару целиком: желания, даты и переписку. Файлы приложение удаляет перед этим.
create or replace function public.delete_couple() returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.couples where id = public.my_couple_id();
end $$;

-- ───────────────────────────── Чат ─────────────────────────────

-- Сообщения дошли до моего телефона.
create or replace function public.mark_delivered() returns void
language sql security definer set search_path = '' as $$
  update public.messages set delivered_at = now()
  where couple_id = public.my_couple_id() and sender_id <> public.my_member_id() and delivered_at is null
$$;

-- Я открыл чат. «Прочитано» партнёр увидит, только если я не скрыл отчёты о прочтении.
create or replace function public.mark_read() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_me public.members;
begin
  select * into v_me from public.members where user_id = auth.uid();
  if not found then return; end if;

  update public.messages
  set delivered_at = coalesce(delivered_at, now()),
      read_at = case when v_me.shares_read_receipts then now() else read_at end
  where couple_id = v_me.couple_id and sender_id <> v_me.id and deleted_at is null
    and (delivered_at is null or (v_me.shares_read_receipts and read_at is null));
end $$;

-- Удалить своё сообщение у обоих: текст и ссылка на фото стираются и на сервере.
create or replace function public.delete_message(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update public.messages set deleted_at = now(), text = '', image_id = null
  where id = p_id and sender_id = public.my_member_id() and deleted_at is null
$$;

-- Исправить текст своего сообщения.
create or replace function public.edit_message(p_id uuid, p_text text) returns void
language sql security definer set search_path = '' as $$
  update public.messages set text = left(btrim(p_text), 4000), edited_at = now()
  where id = p_id and sender_id = public.my_member_id() and deleted_at is null
    and btrim(p_text) <> '' and btrim(p_text) <> text
$$;

-- Реакция на сообщение партнёра. null убирает её.
create or replace function public.react_message(p_id uuid, p_reaction text) returns void
language sql security definer set search_path = '' as $$
  update public.messages set reaction = p_reaction
  where id = p_id and couple_id = public.my_couple_id() and sender_id <> public.my_member_id() and deleted_at is null
$$;

-- Функции доступны только вошедшим.
do $$
declare
  f text;
begin
  foreach f in array array[
    'public.my_couple_id()', 'public.my_member_id()',
    'public.create_couple(uuid, uuid, uuid, text, text, text, date)',
    'public.create_invite()', 'public.preview_invite(text)', 'public.join_couple(text, text)',
    'public.remove_partner()', 'public.leave_couple()', 'public.delete_couple()',
    'public.mark_delivered()', 'public.mark_read()', 'public.delete_message(uuid)',
    'public.edit_message(uuid, text)', 'public.react_message(uuid, text)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- ───────────────────────────── Фотографии ─────────────────────────────

-- Закрытое хранилище. Файл лежит в папке пары: couple-media/<id пары>/<id фото>.jpg
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('couple-media', 'couple-media', false, 5242880, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "фото своей пары: чтение" on storage.objects;
create policy "фото своей пары: чтение" on storage.objects for select to authenticated
  using (bucket_id = 'couple-media' and (storage.foldername(name))[1] = (select public.my_couple_id())::text);
drop policy if exists "фото своей пары: загрузка" on storage.objects;
create policy "фото своей пары: загрузка" on storage.objects for insert to authenticated
  with check (bucket_id = 'couple-media' and (storage.foldername(name))[1] = (select public.my_couple_id())::text);
drop policy if exists "фото своей пары: удаление" on storage.objects;
create policy "фото своей пары: удаление" on storage.objects for delete to authenticated
  using (bucket_id = 'couple-media' and (storage.foldername(name))[1] = (select public.my_couple_id())::text);

-- ───────────────────────────── Обновления в реальном времени ─────────────────────────────

-- Изменения этих таблиц сразу приходят на телефоны. Чужие строки Realtime не отдаёт: действуют те же правила доступа.
do $$
declare
  t text;
begin
  foreach t in array array['couples', 'members', 'wishes', 'events', 'messages'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then
      null;  -- таблица уже добавлена
    end;
  end loop;
end $$;

-- Закрытый канал пары (по нему ходит «печатает…»): войти могут только двое.
do $$
begin
  drop policy if exists "канал своей пары: слушать" on realtime.messages;
  create policy "канал своей пары: слушать" on realtime.messages for select to authenticated
    using (realtime.topic() = 'couple:' || (select public.my_couple_id())::text);
  drop policy if exists "канал своей пары: писать" on realtime.messages;
  create policy "канал своей пары: писать" on realtime.messages for insert to authenticated
    with check (realtime.topic() = 'couple:' || (select public.my_couple_id())::text);
exception when others then
  raise notice 'Канал «печатает…» не настроен: %. Остальное работает.', sqlerrm;
end $$;
