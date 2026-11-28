-- =============================================================
--  Пинок v2 — ПОЛНАЯ ПЕРЕУСТАНОВКА БАЗЫ
--  Вставить целиком в Supabase → SQL Editor → Run.
--
--  ⚠️ Удаляет ВСЕ таблицы старого Telegram-бота и (если запускается
--  повторно) все таблицы Пинка v2 вместе с данными. Отменить нельзя.
--
--  Файл собран из supabase/migrations/*.sql — правь миграции, не этот файл.
-- =============================================================

-- ── 1. Старый Telegram-бот ──
drop table if exists task_discussions, reminders_log, task_completions,
                     sessions, tasks, users, families cascade;

-- ── 2. Пинок v2 (при повторном запуске) ──
drop view  if exists star_balances cascade;
drop table if exists day_nudge_sent, time_entries, praises, medals, evening_sent, guide_photos,
                     invisible_cards, diagnoses, invites, activity, rewards, quiz_attempts, guides, penalties, bucket_items,
                     stock_events, location_pins, flags, stock_items, star_ledger, kicks,
                     task_occurrences, tasks, appliance_events, appliances, objects,
                     locations, devices, household_members, profiles, households cascade;
drop function if exists is_member(uuid), is_adult(uuid),
  _add_stars(uuid, uuid, int, text, text, uuid), _log(uuid, uuid, text, text, uuid, jsonb, int),
  appliance_template(text), create_household(text, text), join_household(text, text),
  create_task(uuid, text, uuid, jsonb, timestamptz, time, jsonb, text, text, uuid),
  complete_occurrence(uuid), snooze_occurrence(uuid, int), send_kick(uuid, uuid, text),
  respond_kick(uuid, text), raise_flag(uuid, text, text, timestamptz), claim_flag(uuid),
  create_appliance(uuid, text, text, text), set_appliance_state(uuid, text), say_thanks(uuid),
  handle_new_user(), recurs_on(jsonb, date, date), ensure_today(uuid),
  add_person(uuid, text, text), _merge_profile(uuid, uuid), accept_invite(text),
  diagnosis_stats(jsonb), save_diagnosis(uuid, jsonb, text),
  house_report(uuid, timestamptz, timestamptz), cards_for(uuid),
  add_stock_items(uuid, jsonb), check_stock(uuid, text), bought_stock(uuid), delete_stock_item(uuid),
  register_device(text, text), unregister_device(text), _push(uuid[], text, text, jsonb, boolean),
  kick_phrase(int), kick_level_name(int), on_kick_push(), on_flag_push(), on_task_push(),
  _ensure_today(uuid), ensure_today_all(), _hm(text), _rule_fires(jsonb, int, timestamptz, timestamptz),
  run_auto_kicks(timestamptz),
  update_task(uuid, text, uuid, jsonb, timestamptz, time, jsonb, text, text),
  update_task(uuid, text, uuid, jsonb, timestamptz, time, jsonb, text, text, boolean), delete_task(uuid),
  create_drafts(uuid, jsonb),
  update_person(uuid, uuid, text, text), merge_person(uuid, uuid, uuid), remove_person(uuid, uuid),
  _photo_member(text), set_task_extras(uuid, text, boolean, boolean, uuid), complete_occurrence(uuid, text),
  review_occurrence(uuid, boolean, text), save_guide(uuid, uuid, text, text, text, jsonb), delete_guide(uuid),
  add_guide_photo(uuid, text, text), ask_to_buy(uuid, uuid[], text),
  _own_photos(uuid, text[]), set_task_photos(uuid, text[]), complete_occurrence(uuid, text, text[]),
  complete_occurrence(uuid, text, text[], int), set_task_minutes(uuid, int), log_time(uuid, int, text, text),
  set_spent_minutes(uuid, int), delete_time_entry(uuid), set_gender(uuid, uuid, text), praise_phrase(text, boolean),
  praise(uuid), medal_name(text, text, boolean), _award(uuid, uuid, text, text, int), check_medals(uuid),
  medals_seen(uuid), _fmt_minutes(int), run_evening_summary(timestamptz),
  _day_minutes(uuid, date), evening_message(uuid, date, uuid), close_day(uuid, jsonb), run_day_nudge(timestamptz),
  medal_name(text, text, boolean, boolean), _team(uuid), set_household_mode(uuid, text), praise_phrase_team() cascade;
drop trigger if exists on_auth_user_created on auth.users;

-- ── 3. Новая схема ──
-- =============================================================
--  Пинок v2 — начальная схема (существующий проект Supabase)
--  Описание продукта: docs/PRODUCT.md
--
--  Этап 1 (MVP): семьи, участники, дела + пинки, флаги, приборы, звёзды, лента.
--  Таблицы следующих этапов заведены сразу, чтобы не ломать схему потом.
-- =============================================================

create extension if not exists pgcrypto;

-- ─────────────────────────────────────────────
--  Люди и семьи
-- ─────────────────────────────────────────────

create table households (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  invite_code   text unique not null default upper(encode(gen_random_bytes(4), 'hex')),
  timezone      text not null default 'UTC',
  plan          text not null default 'free' check (plan in ('free', 'family', 'family_plus')),
  trial_ends_at timestamptz default now() + interval '30 days',
  -- Общие правила семьи: наказания, звёзды, цель недели и т.п.
  settings      jsonb not null default '{
    "penalty": { "misses_allowed": 1, "kind": "bucket" },
    "weekly_goal": null
  }',
  created_at    timestamptz not null default now()
);

-- Профиль = пользователь Supabase Auth
create table profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  display_name  text not null,
  avatar        text,                       -- эмодзи или url
  locale        text not null default 'en',
  quiet_from    time not null default '23:00',
  quiet_to      time not null default '07:00',
  sound_on      boolean not null default true,
  created_at    timestamptz not null default now()
);

create table household_members (
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id) on delete cascade,
  role          text not null default 'adult' check (role in ('adult', 'child', 'guest')),
  color         text,                       -- цвет человека в интерфейсе
  joined_at     timestamptz not null default now(),
  primary key (household_id, user_id)
);
create index on household_members (user_id);

-- Push-токены устройств (Expo Push)
create table devices (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references profiles(id) on delete cascade,
  push_token    text unique not null,
  platform      text not null check (platform in ('ios', 'android')),
  updated_at    timestamptz not null default now()
);

-- ─────────────────────────────────────────────
--  Гид: места хранения (этап 2/4, но нужны запасам и приборам)
-- ─────────────────────────────────────────────

create table locations (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  parent_id     uuid references locations(id) on delete cascade,
  name          text not null,
  kind          text not null default 'room' check (kind in ('room', 'storage')),
  photo_url     text,
  sort          int not null default 0,
  created_at    timestamptz not null default now()
);

-- Метки на фото места: «порошок тут»
create table location_pins (
  id            uuid primary key default gen_random_uuid(),
  location_id   uuid not null references locations(id) on delete cascade,
  label         text not null,
  x             real not null check (x between 0 and 1),
  y             real not null check (y between 0 and 1),
  stock_item_id uuid                        -- FK добавляется ниже
);

-- ─────────────────────────────────────────────
--  Объекты (этап 5) и приборы (этап 1)
-- ─────────────────────────────────────────────

create table objects (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  kind          text not null check (kind in ('car', 'garden', 'pet', 'child', 'home', 'other')),
  name          text not null,
  icon          text,
  data          jsonb not null default '{}',  -- пробег, порода, дата рождения…
  created_at    timestamptz not null default now()
);

-- Прибор со статусами. states — упорядоченный цикл:
-- [{"key":"idle","label":"Свободна","heat":"green"},
--  {"key":"done","label":"Готово, разобрать","heat":"red","flag":"Стирка готова — кто разберёт?"}, …]
create table appliances (
  id                uuid primary key default gen_random_uuid(),
  household_id      uuid not null references households(id) on delete cascade,
  name              text not null,
  kind              text not null default 'custom'
                    check (kind in ('washer', 'dryer', 'dishwasher', 'vacuum', 'custom')),
  icon              text,
  states            jsonb not null,
  state             text not null,
  state_changed_at  timestamptz not null default now(),
  state_changed_by  uuid references profiles(id),
  location_id       uuid references locations(id) on delete set null,
  created_at        timestamptz not null default now()
);

create table appliance_events (
  id            uuid primary key default gen_random_uuid(),
  appliance_id  uuid not null references appliances(id) on delete cascade,
  from_state    text,
  to_state      text not null,
  by_user       uuid references profiles(id),
  at            timestamptz not null default now()
);

-- ─────────────────────────────────────────────
--  Дела
-- ─────────────────────────────────────────────

-- Шаблон дела. recurrence:
--   {"type":"once"}
--   {"type":"daily"}
--   {"type":"weekly","days":[1,3,5]}        -- 0=вс … 6=сб
--   {"type":"every_n_days","n":3}
--   {"type":"monthly","day":25}
-- due_time — к какому времени дня надо сделать (для повторяющихся).
-- kick_plan — см. docs/PRODUCT.md §3.2
create table tasks (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  title         text not null,
  notes         text,
  icon          text,
  created_by    uuid not null references profiles(id),
  assignee_id   uuid not null references profiles(id),
  recurrence    jsonb not null default '{"type":"once"}',
  due_at        timestamptz,                -- для разовых
  due_time      time,                       -- для повторяющихся
  kick_plan     jsonb not null default '{"base":{"type":"times","times":["09:00"]},"escalation":[],"overdue":"keep_kicking","wake_up":false}',
  object_id     uuid references objects(id) on delete set null,
  appliance_id  uuid references appliances(id) on delete set null,
  source        text not null default 'manual' check (source in ('manual', 'flag', 'penalty', 'object')),
  status        text not null default 'active' check (status in ('active', 'paused', 'archived')),
  created_at    timestamptz not null default now()
);
create index on tasks (household_id, status);
create index on tasks (assignee_id, status);

-- Конкретный «раз» дела: сегодняшний мусор, завтрашний мусор…
-- Огонь, пинки, звёзды и наказания считаются по экземплярам.
create table task_occurrences (
  id            uuid primary key default gen_random_uuid(),
  task_id       uuid not null references tasks(id) on delete cascade,
  household_id  uuid not null references households(id) on delete cascade,
  assignee_id   uuid not null references profiles(id),
  due_at        timestamptz not null,
  status        text not null default 'open' check (status in ('open', 'done', 'skipped', 'missed')),
  done_by       uuid references profiles(id),
  done_at       timestamptz,
  snoozed_until timestamptz,
  created_at    timestamptz not null default now(),
  unique (task_id, due_at)
);
create index on task_occurrences (household_id, status, due_at);
create index on task_occurrences (assignee_id, status, due_at);

-- ─────────────────────────────────────────────
--  Флаги
-- ─────────────────────────────────────────────

create table flags (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  title         text not null,
  kind          text not null default 'notice' check (kind in ('notice', 'request')),
  created_by    uuid references profiles(id),        -- null = создан прибором/системой
  due_at        timestamptz,                         -- для просьб со сроком
  appliance_id  uuid references appliances(id) on delete set null,
  stock_item_id uuid,                                -- FK ниже
  status        text not null default 'open' check (status in ('open', 'claimed', 'done', 'cancelled')),
  claimed_by    uuid references profiles(id),
  claimed_at    timestamptz,
  task_id       uuid references tasks(id) on delete set null,  -- дело, в которое превратился флаг
  done_at       timestamptz,
  created_at    timestamptz not null default now()
);
create index on flags (household_id, status);

-- ─────────────────────────────────────────────
--  Пинки
-- ─────────────────────────────────────────────

create table kicks (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  occurrence_id uuid references task_occurrences(id) on delete cascade,
  flag_id       uuid references flags(id) on delete cascade,
  from_user     uuid references profiles(id),        -- null = автоматический пинок
  to_user       uuid not null references profiles(id),
  level         int not null default 1 check (level between 1 and 4),  -- 1 лёгкий … 4 космический
  combo         int not null default 1,
  phrase        text,
  sent_at       timestamptz not null default now(),
  response      text check (response in ('on_my_way', 'in_10', 'leave_me')),
  responded_at  timestamptz,
  check (occurrence_id is not null or flag_id is not null)
);
create index on kicks (to_user, sent_at desc);
create index on kicks (occurrence_id, sent_at desc);

-- ─────────────────────────────────────────────
--  Звёзды ⭐ (журнал, баланс = сумма)
-- ─────────────────────────────────────────────

create table star_ledger (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id),
  amount        int not null,
  reason        text not null,      -- 'task_done', 'task_done_for_other', 'flag_claimed', 'flag_raised',
                                    -- 'appliance_step', 'stock_check', 'fast_reaction', 'thanks', 'penalty' …
  ref_type      text,
  ref_id        uuid,
  created_at    timestamptz not null default now()
);
create index on star_ledger (household_id, user_id, created_at desc);
create index on star_ledger (ref_type, ref_id);

create view star_balances with (security_invoker = true) as
  select household_id, user_id, sum(amount)::int as stars
  from star_ledger group by household_id, user_id;

-- ─────────────────────────────────────────────
--  Запасы (этап 2)
-- ─────────────────────────────────────────────

create table stock_items (
  id              uuid primary key default gen_random_uuid(),
  household_id    uuid not null references households(id) on delete cascade,
  name            text not null,
  icon            text,
  unit            text,                      -- шт, кг, л; null = режим «много/мало/нет»
  qty             numeric,
  level           text check (level in ('plenty', 'low', 'out')),
  warn_at         numeric,
  red_at          numeric,
  location_id     uuid references locations(id) on delete set null,
  on_shopping_list boolean not null default false,
  last_checked_at timestamptz,
  last_checked_by uuid references profiles(id),
  created_at      timestamptz not null default now()
);

create table stock_events (
  id            uuid primary key default gen_random_uuid(),
  stock_item_id uuid not null references stock_items(id) on delete cascade,
  kind          text not null check (kind in ('check', 'bought', 'used')),
  qty           numeric,
  level         text,
  by_user       uuid references profiles(id),
  at            timestamptz not null default now()
);

alter table location_pins add foreign key (stock_item_id) references stock_items(id) on delete set null;
alter table flags         add foreign key (stock_item_id) references stock_items(id) on delete set null;

-- ─────────────────────────────────────────────
--  Наказания (этап 3)
-- ─────────────────────────────────────────────

-- Ведро хаоса: нелюбимые дела человека
create table bucket_items (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  owner_id      uuid not null references profiles(id) on delete cascade,
  title         text not null,
  added_by      uuid not null references profiles(id),
  approved      boolean not null default false,  -- владелец подтвердил
  created_at    timestamptz not null default now()
);

create table penalties (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id),
  occurrence_id uuid references task_occurrences(id) on delete set null,
  kind          text not null check (kind in ('bucket', 'stars', 'money', 'study')),
  bucket_item_id uuid references bucket_items(id) on delete set null,
  task_id       uuid references tasks(id) on delete set null,   -- дело-наказание в плане
  amount        numeric,                                         -- звёзды или деньги
  status        text not null default 'active'
                check (status in ('active', 'done', 'disputed', 'forgiven', 'amnesty')),
  dispute_reason text,
  created_at    timestamptz not null default now(),
  resolved_at   timestamptz
);

-- ─────────────────────────────────────────────
--  Гид: инструкции и викторины (этап 4)
-- ─────────────────────────────────────────────

-- steps: [{"text":"Режим 40°","photo_url":null}, …]
create table guides (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  title         text not null,
  steps         jsonb not null default '[]',
  appliance_id  uuid references appliances(id) on delete set null,
  location_id   uuid references locations(id) on delete set null,
  created_by    uuid references profiles(id),
  created_at    timestamptz not null default now()
);

create table quiz_attempts (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id),
  score         int not null,
  total         int not null,
  penalty_id    uuid references penalties(id) on delete set null,
  at            timestamptz not null default now()
);

-- ─────────────────────────────────────────────
--  Награды и цели (этап 6)
-- ─────────────────────────────────────────────

create table rewards (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  title         text not null,
  cost          int not null check (cost > 0),
  for_role      text check (for_role in ('adult', 'child')),
  created_by    uuid references profiles(id),
  created_at    timestamptz not null default now()
);

-- ─────────────────────────────────────────────
--  Лента событий
-- ─────────────────────────────────────────────

create table activity (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  actor_id      uuid references profiles(id),
  verb          text not null,    -- 'task_done', 'flag_raised', 'flag_claimed', 'kick', 'appliance_state', …
  ref_type      text,
  ref_id        uuid,
  data          jsonb not null default '{}',
  stars         int,
  created_at    timestamptz not null default now()
);
create index on activity (household_id, created_at desc);

-- =============================================================
--  Доступ (RLS): человек видит только свою семью
-- =============================================================

create function is_member(hh uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from household_members where household_id = hh and user_id = auth.uid())
$$;

create function is_adult(hh uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from household_members
                 where household_id = hh and user_id = auth.uid() and role = 'adult')
$$;

alter table households        enable row level security;
alter table profiles          enable row level security;
alter table household_members enable row level security;
alter table devices           enable row level security;
alter table locations         enable row level security;
alter table location_pins     enable row level security;
alter table objects           enable row level security;
alter table appliances        enable row level security;
alter table appliance_events  enable row level security;
alter table tasks             enable row level security;
alter table task_occurrences  enable row level security;
alter table flags             enable row level security;
alter table kicks             enable row level security;
alter table star_ledger       enable row level security;
alter table stock_items       enable row level security;
alter table stock_events      enable row level security;
alter table bucket_items      enable row level security;
alter table penalties         enable row level security;
alter table guides            enable row level security;
alter table quiz_attempts     enable row level security;
alter table rewards           enable row level security;
alter table activity          enable row level security;

-- Семья
create policy hh_read   on households for select using (is_member(id));
create policy hh_update on households for update using (is_adult(id));

-- Профили: свой + люди из своих семей
create policy pr_read on profiles for select using (
  id = auth.uid() or exists (
    select 1 from household_members a join household_members b using (household_id)
    where a.user_id = auth.uid() and b.user_id = profiles.id));
create policy pr_insert on profiles for insert with check (id = auth.uid());
create policy pr_update on profiles for update using (id = auth.uid());

-- Участники: видно своих; вступление/выход — через RPC
create policy hm_read on household_members for select using (is_member(household_id));

-- Устройства: только свои
create policy dev_all on devices for all using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Только чтение для членов семьи; изменения идут через RPC (там же звёзды)
create policy r on appliance_events for select using (
  exists (select 1 from appliances a where a.id = appliance_id and is_member(a.household_id)));
create policy r on task_occurrences for select using (is_member(household_id));
create policy r on kicks            for select using (is_member(household_id));
create policy r on star_ledger      for select using (is_member(household_id));
create policy r on activity         for select using (is_member(household_id));
create policy r on penalties        for select using (is_member(household_id));
create policy r on quiz_attempts    for select using (is_member(household_id));
create policy r on stock_events     for select using (
  exists (select 1 from stock_items s where s.id = stock_item_id and is_member(s.household_id)));

-- Справочники семьи: читают все, правят взрослые
create policy r on locations   for select using (is_member(household_id));
create policy w on locations   for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on location_pins for select using (
  exists (select 1 from locations l where l.id = location_id and is_member(l.household_id)));
create policy w on location_pins for all using (
  exists (select 1 from locations l where l.id = location_id and is_adult(l.household_id)));
create policy r on objects     for select using (is_member(household_id));
create policy w on objects     for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on appliances  for select using (is_member(household_id));
create policy w on appliances  for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on stock_items for select using (is_member(household_id));
create policy w on stock_items for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on guides      for select using (is_member(household_id));
create policy w on guides      for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on rewards     for select using (is_member(household_id));
create policy w on rewards     for all    using (is_adult(household_id)) with check (is_adult(household_id));
create policy r on bucket_items for select using (is_member(household_id));
create policy w on bucket_items for insert with check (is_member(household_id) and added_by = auth.uid());
create policy u on bucket_items for update using (owner_id = auth.uid());
create policy d on bucket_items for delete using (owner_id = auth.uid());

-- Дела и флаги: читают все, создают/правят через RPC или напрямую (без звёзд)
create policy r on tasks for select using (is_member(household_id));
create policy u on tasks for update using (
  is_member(household_id) and (created_by = auth.uid() or assignee_id = auth.uid()));
create policy r on flags for select using (is_member(household_id));

-- =============================================================
--  Действия (RPC). Всё, что даёт звёзды, — только здесь.
-- =============================================================

create function _add_stars(hh uuid, who uuid, amt int, why text, rtype text, rid uuid)
returns void language sql security definer set search_path = public as $$
  insert into star_ledger (household_id, user_id, amount, reason, ref_type, ref_id)
  values (hh, who, amt, why, rtype, rid);
$$;

create function _log(hh uuid, actor uuid, v text, rtype text, rid uuid, d jsonb, st int)
returns void language sql security definer set search_path = public as $$
  insert into activity (household_id, actor_id, verb, ref_type, ref_id, data, stars)
  values (hh, actor, v, rtype, rid, coalesce(d, '{}'), st);
$$;

-- Шаблоны приборов
create function appliance_template(k text) returns jsonb language sql immutable as $$
  select case k
    when 'washer' then '[
      {"key":"idle","label":"Свободна","heat":"green"},
      {"key":"running","label":"Стирается","heat":"green"},
      {"key":"done","label":"Готово, разобрать","heat":"red","flag":"Стирка готова — кто разберёт?"},
      {"key":"drying","label":"Сушится","heat":"green"},
      {"key":"fold","label":"Сложить","heat":"yellow","flag":"Бельё высохло — кто сложит?"}]'::jsonb
    when 'dishwasher' then '[
      {"key":"dirty","label":"Загружается","heat":"green"},
      {"key":"running","label":"Моет","heat":"green"},
      {"key":"done","label":"Разгрузить","heat":"red","flag":"Посудомойка готова — кто разгрузит?"}]'::jsonb
    when 'dryer' then '[
      {"key":"idle","label":"Свободна","heat":"green"},
      {"key":"running","label":"Сушит","heat":"green"},
      {"key":"done","label":"Достать и сложить","heat":"red","flag":"Сушилка готова — кто достанет?"}]'::jsonb
    else '[
      {"key":"ok","label":"Всё хорошо","heat":"green"},
      {"key":"needs","label":"Нужно внимание","heat":"red"}]'::jsonb
  end
$$;

-- Создать семью (создатель — взрослый)
create function create_household(p_name text, p_timezone text default 'UTC')
returns households language plpgsql security definer set search_path = public as $$
declare h households;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  insert into households (name, timezone) values (p_name, p_timezone) returning * into h;
  insert into household_members (household_id, user_id, role) values (h.id, auth.uid(), 'adult');
  perform _log(h.id, auth.uid(), 'household_created', 'household', h.id, null, null);
  return h;
end $$;

-- Вступить по коду
create function join_household(p_code text, p_role text default 'adult')
returns households language plpgsql security definer set search_path = public as $$
declare h households;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_role not in ('adult', 'child', 'guest') then raise exception 'bad role'; end if;
  select * into h from households where invite_code = upper(trim(p_code));
  if h.id is null then raise exception 'household not found'; end if;
  insert into household_members (household_id, user_id, role)
  values (h.id, auth.uid(), p_role) on conflict do nothing;
  perform _log(h.id, auth.uid(), 'member_joined', 'household', h.id, null, null);
  return h;
end $$;

-- Создать дело (+ первый экземпляр для разового)
create function create_task(
  p_household uuid, p_title text, p_assignee uuid,
  p_recurrence jsonb default '{"type":"once"}', p_due_at timestamptz default null,
  p_due_time time default null, p_kick_plan jsonb default null, p_icon text default null,
  p_notes text default null, p_appliance uuid default null
) returns tasks language plpgsql security definer set search_path = public as $$
declare t tasks;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  if not exists (select 1 from household_members where household_id = p_household and user_id = p_assignee)
    then raise exception 'assignee not in household'; end if;
  if p_recurrence->>'type' = 'once' and p_due_at is null then raise exception 'due_at required'; end if;

  insert into tasks (household_id, title, notes, icon, created_by, assignee_id,
                     recurrence, due_at, due_time, kick_plan, appliance_id)
  values (p_household, p_title, p_notes, p_icon, auth.uid(), p_assignee,
          p_recurrence, p_due_at, p_due_time,
          coalesce(p_kick_plan, '{"base":{"type":"times","times":["09:00"]},"escalation":[],"overdue":"keep_kicking","wake_up":false}'),
          p_appliance)
  returning * into t;

  if p_recurrence->>'type' = 'once' then
    insert into task_occurrences (task_id, household_id, assignee_id, due_at)
    values (t.id, p_household, p_assignee, p_due_at);
  end if;
  -- Экземпляры повторяющихся дел создаёт сервер-планировщик

  perform _log(p_household, auth.uid(), 'task_created', 'task', t.id,
               jsonb_build_object('title', p_title, 'assignee', p_assignee), null);
  return t;
end $$;

-- Отметить экземпляр дела сделанным
create function complete_occurrence(p_occurrence uuid)
returns int language plpgsql security definer set search_path = public as $$
declare
  o task_occurrences; t tasks; me uuid := auth.uid();
  stars int; last_kick timestamptz;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status not in ('open', 'missed') then return 0; end if;
  select * into t from tasks where id = o.task_id;

  update task_occurrences set status = 'done', done_by = me, done_at = now() where id = o.id;

  stars := case when o.assignee_id = me then 3 else 5 end;
  perform _add_stars(o.household_id, me, stars,
    case when o.assignee_id = me then 'task_done' else 'task_done_for_other' end, 'occurrence', o.id);

  -- Быстрая реакция: сделал ≤15 мин после пинка
  select max(sent_at) into last_kick from kicks where occurrence_id = o.id and to_user = me;
  if last_kick is not null and now() - last_kick <= interval '15 minutes' then
    perform _add_stars(o.household_id, me, 2, 'fast_reaction', 'occurrence', o.id);
    stars := stars + 2;
  end if;

  if t.recurrence->>'type' = 'once' then
    update tasks set status = 'archived' where id = t.id;
  end if;
  -- Дело из флага → закрыть флаг
  update flags set status = 'done', done_at = now() where task_id = t.id and status = 'claimed';

  perform _log(o.household_id, me, 'task_done', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'for', o.assignee_id), stars);
  return stars;
end $$;

-- «Отстань на час»
create function snooze_occurrence(p_occurrence uuid, p_minutes int default 60)
returns void language plpgsql security definer set search_path = public as $$
begin
  update task_occurrences set snoozed_until = now() + make_interval(mins => p_minutes)
  where id = p_occurrence and assignee_id = auth.uid() and status = 'open';
end $$;

-- Ручной пинок с комбо. Возвращает уровень (1–4) или 0, если пауза.
create function send_kick(p_occurrence uuid default null, p_flag uuid default null, p_phrase text default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid(); hh uuid; target uuid; recent int; lvl int;
begin
  if p_occurrence is not null then
    select household_id, assignee_id into hh, target from task_occurrences
    where id = p_occurrence and status = 'open';
  elsif p_flag is not null then
    select household_id, claimed_by into hh, target from flags
    where id = p_flag and status = 'claimed';
  end if;
  if hh is null or not is_member(hh) then raise exception 'forbidden'; end if;
  if target = me then raise exception 'cannot kick yourself'; end if;

  -- Серия: пинки от меня по этому же делу за последние 10 минут
  select count(*) into recent from kicks
  where from_user = me
    and (occurrence_id = p_occurrence or flag_id = p_flag)
    and sent_at > now() - interval '10 minutes';
  if recent >= 5 then return 0; end if;   -- «Кажется, он уже понял 😅»

  lvl := least(recent + 1, 4);
  insert into kicks (household_id, occurrence_id, flag_id, from_user, to_user, level, combo, phrase)
  values (hh, p_occurrence, p_flag, me, target, lvl, recent + 1, p_phrase);
  perform _log(hh, me, 'kick', coalesce(case when p_occurrence is not null then 'occurrence' end, 'flag'),
               coalesce(p_occurrence, p_flag), jsonb_build_object('to', target, 'level', lvl), null);
  return lvl;
end $$;

create function respond_kick(p_kick uuid, p_response text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update kicks set response = p_response, responded_at = now()
  where id = p_kick and to_user = auth.uid() and response is null;
end $$;

-- Кинуть флаг
create function raise_flag(p_household uuid, p_title text, p_kind text default 'notice',
                           p_due_at timestamptz default null)
returns flags language plpgsql security definer set search_path = public as $$
declare f flags;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  insert into flags (household_id, title, kind, created_by, due_at)
  values (p_household, p_title, p_kind, auth.uid(), p_due_at) returning * into f;
  -- Звёзды за флаг начисляются, когда его возьмёт кто-то другой (защита от накрутки)
  perform _log(p_household, auth.uid(), 'flag_raised', 'flag', f.id,
               jsonb_build_object('title', p_title), null);
  return f;
end $$;

-- «Беру!» — флаг становится делом взявшего
create function claim_flag(p_flag uuid)
returns int language plpgsql security definer set search_path = public as $$
declare
  f flags; t tasks; me uuid := auth.uid(); age interval; stars int;
begin
  select * into f from flags where id = p_flag for update;
  if f.id is null or not is_member(f.household_id) then raise exception 'forbidden'; end if;
  if f.status <> 'open' then raise exception 'already taken'; end if;

  insert into tasks (household_id, title, created_by, assignee_id, recurrence, due_at,
                     appliance_id, source, kick_plan)
  values (f.household_id, f.title, coalesce(f.created_by, me), me, '{"type":"once"}',
          coalesce(f.due_at, now() + interval '2 hours'), f.appliance_id, 'flag',
          '{"base":{"type":"every","minutes":60,"between":["08:00","22:00"]},"escalation":[],"overdue":"keep_kicking","wake_up":false}')
  returning * into t;
  insert into task_occurrences (task_id, household_id, assignee_id, due_at)
  values (t.id, f.household_id, me, t.due_at);

  update flags set status = 'claimed', claimed_by = me, claimed_at = now(), task_id = t.id where id = f.id;

  -- Чем дольше горел — тем больше звёзд: 3 + 1 за каждый час, максимум 10
  age := now() - f.created_at;
  stars := least(3 + floor(extract(epoch from age) / 3600)::int, 10);
  perform _add_stars(f.household_id, me, stars, 'flag_claimed', 'flag', f.id);
  if f.created_by is not null and f.created_by <> me then
    perform _add_stars(f.household_id, f.created_by, 2, 'flag_raised', 'flag', f.id);
  end if;

  perform _log(f.household_id, me, 'flag_claimed', 'flag', f.id,
               jsonb_build_object('title', f.title), stars);
  return stars;
end $$;

-- Создать прибор по шаблону
create function create_appliance(p_household uuid, p_name text, p_kind text, p_icon text default null)
returns appliances language plpgsql security definer set search_path = public as $$
declare a appliances; st jsonb := appliance_template(p_kind);
begin
  if not is_adult(p_household) then raise exception 'forbidden'; end if;
  insert into appliances (household_id, name, kind, icon, states, state)
  values (p_household, p_name, p_kind, p_icon, st, st->0->>'key') returning * into a;
  return a;
end $$;

-- Переключить статус прибора (обычно — следующий по циклу)
create function set_appliance_state(p_appliance uuid, p_state text default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  a appliances; me uuid := auth.uid(); idx int; n int; next_key text; next_state jsonb;
  cur_state jsonb; stars int := 0; red_for interval;
begin
  select * into a from appliances where id = p_appliance for update;
  if a.id is null or not is_member(a.household_id) then raise exception 'forbidden'; end if;

  n := jsonb_array_length(a.states);
  select i - 1 into idx from jsonb_array_elements(a.states) with ordinality as e(s, i)
  where s->>'key' = a.state;
  cur_state := a.states->idx;
  next_key := coalesce(p_state, a.states->((idx + 1) % n)->>'key');
  select s into next_state from jsonb_array_elements(a.states) s where s->>'key' = next_key;
  if next_state is null then raise exception 'unknown state'; end if;
  if next_key = a.state then return 0; end if;

  update appliances set state = next_key, state_changed_at = now(), state_changed_by = me
  where id = a.id;
  insert into appliance_events (appliance_id, from_state, to_state, by_user)
  values (a.id, a.state, next_key, me);

  -- Звёзды: +2 за шаг; если закрыл красный статус — +1 за каждые полчаса ожидания (до +6)
  -- Повторное переключение тем же человеком за 2 минуты — без звёзд
  if not exists (select 1 from appliance_events
                 where appliance_id = a.id and by_user = me
                   and at > now() - interval '2 minutes' and to_state <> next_key) then
    stars := 2;
    if cur_state->>'heat' in ('red', 'yellow') then
      red_for := now() - a.state_changed_at;
      stars := stars + least(floor(extract(epoch from red_for) / 1800)::int, 6);
    end if;
    perform _add_stars(a.household_id, me, stars, 'appliance_step', 'appliance', a.id);
  end if;

  -- Закрыть открытый флаг прибора, если ушли из «красного» статуса
  update flags set status = 'done', done_at = now()
  where appliance_id = a.id and status in ('open', 'claimed') and created_by is null;
  -- Новый статус требует внимания → автоматический флаг
  if next_state ? 'flag' then
    insert into flags (household_id, title, kind, appliance_id)
    values (a.household_id, next_state->>'flag', 'notice', a.id);
  end if;

  perform _log(a.household_id, me, 'appliance_state', 'appliance', a.id,
               jsonb_build_object('name', a.name, 'from', a.state, 'to', next_key,
                                  'label', next_state->>'label'), stars);
  return stars;
end $$;

-- «Спасибо» за событие в ленте: +1 звезда автору
create function say_thanks(p_activity uuid)
returns void language plpgsql security definer set search_path = public as $$
declare ev activity;
begin
  select * into ev from activity where id = p_activity;
  if ev.id is null or not is_member(ev.household_id) then raise exception 'forbidden'; end if;
  if ev.actor_id is null or ev.actor_id = auth.uid() then return; end if;
  if exists (select 1 from star_ledger where reason = 'thanks' and ref_id = ev.id
             and user_id = ev.actor_id and created_at > now() - interval '1 day'
             and ref_type = 'activity:' || auth.uid()) then return; end if;
  perform _add_stars(ev.household_id, ev.actor_id, 1, 'thanks', 'activity:' || auth.uid(), ev.id);
end $$;

-- Внутренние функции — не для клиента
revoke execute on function _add_stars(uuid, uuid, int, text, text, uuid) from public, anon, authenticated;
revoke execute on function _log(uuid, uuid, text, text, uuid, jsonb, int) from public, anon, authenticated;
-- =============================================================
--  Пинок v2 — поддержка приложения
--  * профиль создаётся автоматически при регистрации
--  * экземпляры повторяющихся дел на сегодня (пока нет сервера-планировщика)
--  * realtime для пинков, ленты, флагов, приборов
-- =============================================================

-- Профиль из метаданных регистрации (display_name)
create function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, display_name)
  values (new.id, coalesce(nullif(new.raw_user_meta_data->>'display_name', ''),
                           split_part(coalesce(new.email, 'Я'), '@', 1)))
  on conflict (id) do nothing;
  return new;
end $$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function handle_new_user();

-- Нужно ли делать повторяющееся дело в этот день
create function recurs_on(r jsonb, d date, start_d date) returns boolean
language sql immutable as $$
  select case r->>'type'
    when 'daily'        then true
    when 'weekly'       then r->'days' @> to_jsonb(extract(dow from d)::int)
    when 'every_n_days' then (d - start_d) % greatest((r->>'n')::int, 1) = 0
    when 'monthly'      then extract(day from d)::int = least((r->>'day')::int,
                               extract(day from (date_trunc('month', d) + interval '1 month - 1 day'))::int)
    else false
  end
$$;

-- Создать сегодняшние экземпляры повторяющихся дел семьи.
-- Вчерашние несделанные помечаются «пропущено». Можно вызывать сколько угодно раз.
create function ensure_today(p_household uuid)
returns int language plpgsql security definer set search_path = public as $$
declare
  tz text; today date; t tasks; due timestamptz; n int := 0;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  select timezone into tz from households where id = p_household;
  today := (now() at time zone tz)::date;

  for t in select * from tasks
           where household_id = p_household and status = 'active'
             and recurrence->>'type' <> 'once'
  loop
    if recurs_on(t.recurrence, today, (t.created_at at time zone tz)::date) then
      due := (today + coalesce(t.due_time, '21:00'::time)) at time zone tz;
      insert into task_occurrences (task_id, household_id, assignee_id, due_at)
      values (t.id, p_household, t.assignee_id, due)
      on conflict (task_id, due_at) do nothing;
      if found then n := n + 1; end if;
    end if;
    update task_occurrences set status = 'missed'
    where task_id = t.id and status = 'open'
      and (due_at at time zone tz)::date < today;
  end loop;
  return n;
end $$;

-- Realtime (в Supabase публикация уже есть; локально её может не быть)
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table kicks, activity, flags, appliances, task_occurrences;
  end if;
end $$;
-- =============================================================
--  Пинок v2 — онбординг и невидимый труд (docs/PRODUCT.md §7.3, §8)
--  * люди-заготовки: человек есть в доме до установки приложения
--  * личные приглашения
--  * диагностика «кто что делает» (видит только автор, поделиться — по желанию)
--  * звёзды за «спланировала» и «напомнила»
--  * отчёт по дому
-- =============================================================

-- ── Люди-заготовки ──
-- Профиль-заготовка не связан с auth.users. Когда человек принимает приглашение,
-- заготовка «вливается» в его настоящий профиль (merge_profile).
alter table profiles drop constraint profiles_id_fkey;
alter table profiles add column is_placeholder boolean not null default false;
alter table profiles add column created_by uuid;

create table invites (
  token          text primary key default encode(gen_random_bytes(12), 'hex'),
  household_id   uuid not null references households(id) on delete cascade,
  placeholder_id uuid references profiles(id) on delete cascade,   -- null = общее приглашение
  role           text not null default 'adult' check (role in ('adult', 'child', 'guest')),
  created_by     uuid not null references profiles(id),
  used_by        uuid references profiles(id),
  used_at        timestamptz,
  created_at     timestamptz not null default now()
);
alter table invites enable row level security;
create policy r on invites for select using (is_member(household_id));

-- Добавить человека, которого ещё нет в приложении
create function add_person(p_household uuid, p_name text, p_role text default 'adult')
returns jsonb language plpgsql security definer set search_path = public as $$
declare pid uuid := gen_random_uuid(); tok text;
begin
  if not is_adult(p_household) then raise exception 'forbidden'; end if;
  if p_role not in ('adult', 'child', 'guest') then raise exception 'bad role'; end if;
  insert into profiles (id, display_name, is_placeholder, created_by)
  values (pid, p_name, true, auth.uid());
  insert into household_members (household_id, user_id, role) values (p_household, pid, p_role);
  insert into invites (household_id, placeholder_id, role, created_by)
  values (p_household, pid, p_role, auth.uid()) returning token into tok;
  perform _log(p_household, auth.uid(), 'person_added', 'profile', pid,
               jsonb_build_object('name', p_name), null);
  return jsonb_build_object('profile_id', pid, 'token', tok);
end $$;

-- Перенести всё с профиля-заготовки на настоящий профиль.
-- Обходит все внешние ключи, ссылающиеся на profiles(id) — новые таблицы подхватятся сами.
create function _merge_profile(p_from uuid, p_to uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  -- Членство: если человек уже в этой семье — заготовочное членство просто удаляем
  delete from household_members hm
  where hm.user_id = p_from
    and exists (select 1 from household_members x where x.household_id = hm.household_id and x.user_id = p_to);

  for r in
    select c.conrelid::regclass as tbl, a.attname as col
    from pg_constraint c
    join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
    where c.contype = 'f' and c.confrelid = 'public.profiles'::regclass
  loop
    execute format('update %s set %I = $1 where %I = $2', r.tbl, r.col, r.col) using p_to, p_from;
  end loop;
  delete from profiles where id = p_from and is_placeholder;
end $$;
revoke execute on function _merge_profile(uuid, uuid) from public, anon, authenticated;

-- Принять приглашение (личное или общее код дома)
create function accept_invite(p_token text)
returns households language plpgsql security definer set search_path = public as $$
declare inv invites; h households; me uuid := auth.uid();
begin
  if me is null then raise exception 'not authenticated'; end if;
  select * into inv from invites where token = p_token for update;
  if inv.token is null then raise exception 'invite not found'; end if;
  if inv.used_by is not null and inv.placeholder_id is not null then raise exception 'invite already used'; end if;

  if inv.placeholder_id is not null then
    perform _merge_profile(inv.placeholder_id, me);
  end if;
  insert into household_members (household_id, user_id, role)
  values (inv.household_id, me, inv.role) on conflict do nothing;
  update invites set used_by = me, used_at = now() where token = inv.token;

  select * into h from households where id = inv.household_id;
  perform _log(h.id, me, 'member_joined', 'household', h.id, null, null);
  return h;
end $$;

-- Профили-заготовки видны семье (политика pr_read уже покрывает через household_members)

-- ── Диагностика ──
-- items: [{"title":"Проверить рюкзак","who":"<profile_id>|null","freq":"daily|weekly|…",
--          "per_week":7,"invisible":true,"source":"voice|card"}]
create table diagnoses (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id) on delete cascade,
  transcript    text,
  items         jsonb not null default '[]',
  stats         jsonb not null default '{}',   -- {"<profile_id>": {"total":34,"invisible":21,"share":0.78}}
  shared        boolean not null default false,
  created_at    timestamptz not null default now()
);
alter table diagnoses enable row level security;
create policy r on diagnoses for select using (user_id = auth.uid() or (shared and is_member(household_id)));
create policy w on diagnoses for insert with check (user_id = auth.uid() and is_member(household_id));
create policy u on diagnoses for update using (user_id = auth.uid());

-- Пересчитать доли по пунктам диагностики (вызывается после сохранения items)
create function diagnosis_stats(p_items jsonb)
returns jsonb language sql immutable as $$
  with x as (
    select i->>'who' as who,
           coalesce((i->>'per_week')::numeric, 1) as w,
           coalesce((i->>'invisible')::boolean, false) as inv
    from jsonb_array_elements(p_items) i
    where i->>'who' is not null
  ), tot as (select sum(w) t from x)
  select coalesce(jsonb_object_agg(who, jsonb_build_object(
           'total', round(s, 1), 'invisible', round(coalesce(si, 0), 1),
           'share', case when (select t from tot) > 0 then round(s / (select t from tot), 2) else 0 end)), '{}')
  from (select who, sum(w) s, sum(w) filter (where inv) si from x group by who) g
$$;

create function save_diagnosis(p_household uuid, p_items jsonb, p_transcript text default null)
returns diagnoses language plpgsql security definer set search_path = public as $$
declare d diagnoses;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  insert into diagnoses (household_id, user_id, transcript, items, stats)
  values (p_household, auth.uid(), p_transcript, p_items, diagnosis_stats(p_items))
  returning * into d;
  return d;
end $$;

-- ── Звёзды за невидимый труд ──
-- complete_occurrence: + «спланировал» автору дела, + «напомнил» тому, чей пинок сработал
create or replace function complete_occurrence(p_occurrence uuid)
returns int language plpgsql security definer set search_path = public as $$
declare
  o task_occurrences; t tasks; me uuid := auth.uid();
  stars int; k kicks;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status not in ('open', 'missed') then return 0; end if;
  select * into t from tasks where id = o.task_id;

  update task_occurrences set status = 'done', done_by = me, done_at = now() where id = o.id;

  stars := case when o.assignee_id = me then 3 else 5 end;
  perform _add_stars(o.household_id, me, stars,
    case when o.assignee_id = me then 'task_done' else 'task_done_for_other' end, 'occurrence', o.id);

  -- Последний пинок исполнителю по этому делу
  select * into k from kicks where occurrence_id = o.id and to_user = o.assignee_id
  order by sent_at desc limit 1;
  -- Быстрая реакция: сделал ≤15 мин после пинка
  if k.id is not null and o.assignee_id = me and now() - k.sent_at <= interval '15 minutes' then
    perform _add_stars(o.household_id, me, 2, 'fast_reaction', 'occurrence', o.id);
    stars := stars + 2;
  end if;
  -- 👻 Напомнил: ручной пинок сработал в течение часа
  if k.id is not null and k.from_user is not null and k.from_user <> me
     and now() - k.sent_at <= interval '1 hour' then
    perform _add_stars(o.household_id, k.from_user, 1, 'kick_worked', 'occurrence', o.id);
  end if;
  -- 👻 Спланировал: автор дела, если делал не он
  if t.created_by <> me and t.source in ('manual', 'event') then
    perform _add_stars(o.household_id, t.created_by, 1, 'task_planned', 'occurrence', o.id);
  end if;

  if t.recurrence->>'type' = 'once' then
    update tasks set status = 'archived' where id = t.id;
  end if;
  update flags set status = 'done', done_at = now() where task_id = t.id and status = 'claimed';

  perform _log(o.household_id, me, 'task_done', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'for', o.assignee_id), stars);
  return stars;
end $$;

alter table tasks drop constraint tasks_source_check;
alter table tasks add constraint tasks_source_check
  check (source in ('manual', 'flag', 'penalty', 'object', 'event', 'onboarding'));

-- ── Отчёт по дому ──
-- Четыре вида труда: сделал (видимый) · заметил · спланировал · напомнил (невидимый)
create function house_report(p_household uuid, p_from timestamptz default now() - interval '7 days',
                             p_to timestamptz default now())
returns table (user_id uuid, done int, noticed int, planned int, reminded int, total int, share numeric)
language sql stable security definer set search_path = public as $$
  with m as (select user_id from household_members where household_id = p_household and is_member(p_household)),
  a as (
    select actor_id, verb, data from activity
    where household_id = p_household and created_at >= p_from and created_at < p_to
  ),
  c as (
    select m.user_id,
      (select count(*) from a where a.actor_id = m.user_id and a.verb = 'task_done')::int as done,
      ((select count(*) from a where a.actor_id = m.user_id and a.verb in ('flag_raised', 'stock_check'))
       + (select count(*) from a where a.actor_id = m.user_id and a.verb = 'appliance_state'
            and a.data->>'to' in (select s->>'key' from appliances ap, jsonb_array_elements(ap.states) s
                                  where ap.household_id = p_household and s->>'heat' <> 'green')))::int as noticed,
      (select count(*) from a where a.actor_id = m.user_id and a.verb in ('task_created', 'event_created')
         and coalesce(a.data->>'assignee', '') <> m.user_id::text)::int as planned,
      (select count(*) from kicks k where k.household_id = p_household and k.from_user = m.user_id
         and k.sent_at >= p_from and k.sent_at < p_to)::int as reminded
    from m
  )
  select user_id, done, noticed, planned, reminded,
         done + noticed + planned + reminded as total,
         case when sum(done + noticed + planned + reminded) over () > 0
              then round((done + noticed + planned + reminded)::numeric
                         / sum(done + noticed + planned + reminded) over (), 2)
              else 0 end as share
  from c
$$;
-- =============================================================
--  Пинок v2 — карточки «Это тоже ты?» в базе (раньше были в коде)
--  Редактируются в Supabase → Table Editor → invisible_cards.
--  requires: показывать, только если на шаге «Что есть дома» отмечено это (kids, pets, car…)
-- =============================================================

create table invisible_cards (
  key       text primary key,
  emoji     text not null,
  title     text not null,
  per_week  numeric not null default 1,      -- сколько раз в неделю (для процентов)
  requires  text,                            -- null = показывать всем
  sort      int not null default 0,
  active    boolean not null default true
);

alter table invisible_cards enable row level security;
create policy r on invisible_cards for select using (auth.uid() is not null);

insert into invisible_cards (key, emoji, title, per_week, requires, sort) values
  ('birthdays',         '🎂', 'Помнить про дни рождения и покупать подарки', 0.5,  null,   10),
  ('doctors',           '💉', 'Следить за врачами и прививками',              0.5,  null,   20),
  ('running_out',       '🧻', 'Замечать, что кончается еда и бытовое',        5,    null,   30),
  ('shopping_list',     '🛒', 'Составлять список покупок',                    2,    null,   40),
  ('menu',              '🍲', 'Решать, что готовить',                         7,    null,   50),
  ('kids_clothes',      '👕', 'Знать, что ребёнок вырос из одежды',           0.25, 'kids', 60),
  ('school_docs',       '📝', 'Документы, оплаты и чаты школы/садика',        2,    'kids', 70),
  ('kids_schedule',     '🗓', 'Помнить расписание кружков и секций',          3,    'kids', 80),
  ('bills',             '💸', 'Помнить про счета и платежи',                  0.5,  null,   90),
  ('where_things',      '🔎', 'Знать, где что лежит, и отвечать «где…?»',     7,    null,  100),
  ('reminding',         '📣', 'Напоминать другим про их дела',                7,    null,  110),
  ('gifts_family',      '🎁', 'Подарки учителям, родне, на праздники',        0.25, null,  120),
  ('household_repairs', '🔧', 'Замечать, что сломалось, и вызывать мастера',  0.25, null,  130),
  ('weekend_plans',     '🎈', 'Планировать выходные и досуг семьи',           1,    null,  140),
  ('pets',              '🐾', 'Ветеринар, корм, прививки питомца',            0.5,  'pets', 150),
  ('car_service',       '🚗', 'Помнить про ТО, страховку и шины',             0.25, 'car',  160),
  ('garden',            '🌳', 'Следить за садом: полив, стрижка, сезонные работы', 1, 'garden', 170);

-- Карточки для конкретной семьи: активные и подходящие под «что есть дома»
create function cards_for(p_household uuid)
returns setof invisible_cards language sql stable security definer set search_path = public as $$
  select c.* from invisible_cards c, households h
  where h.id = p_household and is_member(p_household) and c.active
    and (c.requires is null
         or not (h.settings ? 'has')                      -- шаг пропустили — показываем всё
         or h.settings->'has' ? c.requires)
  order by c.sort
$$;
-- =============================================================
--  Пинок v2 — «Наш холодильник»: запасы (docs/PRODUCT.md §10)
--  Отметил «мало/нет» → у всех пожелтело/покраснело, попало в список покупок,
--  отметившему звёзды (это «заметил» — невидимый труд). Купил → снова зелёное, звёзды.
-- =============================================================

alter table stock_items add column zone text not null default 'fridge'
  check (zone in ('fridge', 'pantry', 'bathroom', 'chemicals', 'kids', 'other'));
alter table stock_items add column sort int not null default 0;
alter table stock_items add column last_level_by uuid references profiles(id);

-- Любой член семьи может добавить продукт (раньше — только взрослые)
drop policy w on stock_items;

-- Добавить продукты пачкой: [{"name":"Помидоры","icon":"🍅","zone":"fridge"}, …]. Повторы по имени пропускаются
create function add_stock_items(p_household uuid, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare i jsonb; n int := 0;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  for i in select * from jsonb_array_elements(p_items) loop
    if coalesce(trim(i->>'name'), '') = '' then continue; end if;
    if exists (select 1 from stock_items where household_id = p_household
               and lower(name) = lower(trim(i->>'name'))) then continue; end if;
    insert into stock_items (household_id, name, icon, zone, level, sort)
    values (p_household, trim(i->>'name'), nullif(i->>'icon', ''),
            coalesce(nullif(i->>'zone', ''), 'other'), 'plenty', n);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Отметить уровень: plenty / low / out. Возвращает звёзды
create function check_stock(p_item uuid, p_level text)
returns int language plpgsql security definer set search_path = public as $$
declare
  s stock_items; me uuid := auth.uid(); stars int := 0; prev_check stock_events;
begin
  if p_level not in ('plenty', 'low', 'out') then raise exception 'bad level'; end if;
  select * into s from stock_items where id = p_item for update;
  if s.id is null or not is_member(s.household_id) then raise exception 'forbidden'; end if;

  -- Халтура: кто-то другой час назад сказал «много», а теперь «нет» — его звезда сгорает
  if p_level = 'out' then
    select * into prev_check from stock_events
    where stock_item_id = s.id and kind = 'check' and level = 'plenty'
      and by_user is distinct from me and at > now() - interval '1 hour'
    order by at desc limit 1;
    if prev_check.id is not null then
      perform _add_stars(s.household_id, prev_check.by_user, -1, 'stock_check_wrong', 'stock', s.id);
    end if;
  end if;

  -- Звёзды: +1 за проверку, +1 если давно никто не проверял (3 дня). Повтор тем же человеком за 30 мин — 0
  if not exists (select 1 from stock_events where stock_item_id = s.id and by_user = me
                 and kind = 'check' and at > now() - interval '30 minutes') then
    stars := 1 + case when s.last_checked_at is null or s.last_checked_at < now() - interval '3 days' then 1 else 0 end;
    perform _add_stars(s.household_id, me, stars, 'stock_check', 'stock', s.id);
  end if;

  update stock_items set level = p_level, last_checked_at = now(), last_checked_by = me,
    last_level_by = me, on_shopping_list = (p_level <> 'plenty')
  where id = s.id;
  insert into stock_events (stock_item_id, kind, level, by_user) values (s.id, 'check', p_level, me);

  perform _log(s.household_id, me, 'stock_check', 'stock', s.id,
               jsonb_build_object('name', s.name, 'icon', s.icon, 'level', p_level), nullif(stars, 0));
  return stars;
end $$;

-- Купил → снова «много», убрать из списка покупок
create function bought_stock(p_item uuid)
returns int language plpgsql security definer set search_path = public as $$
declare s stock_items; me uuid := auth.uid();
begin
  select * into s from stock_items where id = p_item for update;
  if s.id is null or not is_member(s.household_id) then raise exception 'forbidden'; end if;
  if not s.on_shopping_list then return 0; end if;
  update stock_items set level = 'plenty', on_shopping_list = false,
    last_checked_at = now(), last_checked_by = me, last_level_by = me
  where id = s.id;
  insert into stock_events (stock_item_id, kind, level, by_user) values (s.id, 'bought', 'plenty', me);
  perform _add_stars(s.household_id, me, 2, 'stock_bought', 'stock', s.id);
  perform _log(s.household_id, me, 'stock_bought', 'stock', s.id,
               jsonb_build_object('name', s.name, 'icon', s.icon), 2);
  return 2;
end $$;

create function delete_stock_item(p_item uuid)
returns void language plpgsql security definer set search_path = public as $$
declare hh uuid;
begin
  select household_id into hh from stock_items where id = p_item;
  if hh is null or not is_member(hh) then raise exception 'forbidden'; end if;
  delete from stock_items where id = p_item;
end $$;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table stock_items;
  end if;
end $$;
-- =============================================================
--  Пинок v2 — автоматические пинки по расписанию + push (docs/PRODUCT.md §3.2, §4)
--  Всё внутри Supabase:
--   * pg_cron раз в минуту вызывает run_auto_kicks() — кого пора пнуть по kick_plan
--   * каждый новый пинок / флаг / дело → push через Expo Push API (pg_net), без ключей
-- =============================================================

create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;

-- ── Устройства ──
-- Один токен — один пользователь: при входе в другой аккаунт на том же телефоне токен переезжает
create function register_device(p_token text, p_platform text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  delete from devices where push_token = p_token and user_id <> auth.uid();
  insert into devices (user_id, push_token, platform) values (auth.uid(), p_token, p_platform)
  on conflict (push_token) do update set updated_at = now();
end $$;

create function unregister_device(p_token text)
returns void language sql security definer set search_path = public as $$
  delete from devices where push_token = p_token and user_id = auth.uid();
$$;

-- ── Отправка push через Expo ──
create function _push(p_users uuid[], p_title text, p_body text, p_data jsonb default '{}', p_urgent boolean default false)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare msgs jsonb;
begin
  select jsonb_agg(jsonb_build_object(
           'to', d.push_token, 'title', p_title, 'body', p_body, 'data', p_data,
           'sound', 'default', 'priority', 'high',
           'interruptionLevel', case when p_urgent then 'time-sensitive' else 'active' end))
  into msgs
  from devices d where d.user_id = any (p_users);
  if msgs is null then return; end if;
  perform net.http_post(
    url := 'https://exp.host/--/api/v2/push/send',
    body := msgs,
    headers := '{"Content-Type": "application/json", "Accept": "application/json"}'::jsonb);
end $$;
revoke execute on function _push(uuid[], text, text, jsonb, boolean) from public, anon, authenticated;

-- Фразы пинков по уровню (те же, что в app/src/lib/kicks.ts)
create function kick_phrase(p_level int) returns text language sql volatile as $$
  select (case p_level
    when 1 then array['Эй, тут дело есть 👀', 'Напоминаю по-дружески', 'Тук-тук, это дело']
    when 2 then array['Оно само себя не сделает', 'Ну давай, давай!', 'Дело скучает без тебя']
    when 3 then array['Это уже серьёзно', 'Вся семья смотрит на тебя', 'Дом начинает нервничать']
    else array['ХЬЮСТОН, У НАС ПРОБЛЕМА', 'Ты в открытом космосе без дела', 'Последнее предупреждение с орбиты']
  end)[1 + floor(random() * 3)::int]
$$;

create function kick_level_name(p_level int) returns text language sql immutable as $$
  select case p_level when 1 then 'Лёгкий пинок' when 2 then 'Пинок с разбега'
                      when 3 then 'Пинок с вертушки' else 'КОСМИЧЕСКИЙ ПИНОК' end
$$;

-- ── Push на события ──
create function on_kick_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text; what text;
begin
  select display_name into who from profiles where id = new.from_user;
  if new.occurrence_id is not null then
    select t.title into what from task_occurrences o join tasks t on t.id = o.task_id where o.id = new.occurrence_id;
  else
    select title into what from flags where id = new.flag_id;
  end if;
  perform _push(array[new.to_user],
    '🦶 ' || coalesce(who || ': ', '') || kick_level_name(new.level),
    coalesce(what, 'Дело') || ' — ' || coalesce(new.phrase, kick_phrase(new.level)),
    jsonb_build_object('type', 'kick', 'kick_id', new.id),
    new.level >= 3);
  return new;
end $$;
create trigger kick_push after insert on kicks for each row execute function on_kick_push();

create function on_flag_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare users uuid[];
begin
  select array_agg(m.user_id) into users from household_members m
  where m.household_id = new.household_id and m.role <> 'guest'
    and m.user_id is distinct from new.created_by;
  perform _push(users, '🚩 Кто возьмёт?', new.title, jsonb_build_object('type', 'flag', 'flag_id', new.id));
  return new;
end $$;
create trigger flag_push after insert on flags for each row execute function on_flag_push();

create function on_task_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text;
begin
  if new.assignee_id = new.created_by or new.source = 'flag' then return new; end if;
  select display_name into who from profiles where id = new.created_by;
  perform _push(array[new.assignee_id], '✅ ' || coalesce(who, 'Тебе') || ' дал(а) тебе дело',
                coalesce(new.icon || ' ', '') || new.title, jsonb_build_object('type', 'task', 'task_id', new.id));
  return new;
end $$;
create trigger task_push after insert on tasks for each row execute function on_task_push();

-- ── Сегодняшние экземпляры дел для всех семей (раньше — только при открытии приложения) ──
alter function ensure_today(uuid) rename to _ensure_today_checked;
create function _ensure_today(p_household uuid)
returns int language plpgsql security definer set search_path = public as $$
declare tz text; today date; t tasks; due timestamptz; n int := 0;
begin
  select timezone into tz from households where id = p_household;
  today := (now() at time zone tz)::date;
  for t in select * from tasks
           where household_id = p_household and status = 'active' and recurrence->>'type' <> 'once'
  loop
    if recurs_on(t.recurrence, today, (t.created_at at time zone tz)::date) then
      due := (today + coalesce(t.due_time, '21:00'::time)) at time zone tz;
      insert into task_occurrences (task_id, household_id, assignee_id, due_at)
      values (t.id, p_household, t.assignee_id, due)
      on conflict (task_id, due_at) do nothing;
      if found then n := n + 1; end if;
    end if;
    update task_occurrences set status = 'missed'
    where task_id = t.id and status = 'open' and (due_at at time zone tz)::date < today;
  end loop;
  return n;
end $$;
revoke execute on function _ensure_today(uuid) from public, anon, authenticated;

create function ensure_today(p_household uuid)
returns int language plpgsql security definer set search_path = public as $$
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  return _ensure_today(p_household);
end $$;
drop function _ensure_today_checked(uuid);

create function ensure_today_all() returns void language plpgsql security definer set search_path = public as $$
declare h uuid;
begin
  for h in select id from households loop perform _ensure_today(h); end loop;
end $$;
revoke execute on function ensure_today_all() from public, anon, authenticated;

-- ── Автоматические пинки ──
alter table kicks add column slot timestamptz;   -- минута, за которую послан авто-пинок (защита от дублей)
create unique index kicks_auto_slot on kicks (occurrence_id, slot) where slot is not null;

create function _hm(t text) returns int language sql immutable as $$
  select split_part(t, ':', 1)::int * 60 + split_part(t, ':', 2)::int
$$;

-- Сработало ли правило в эту минуту дня (mod — минута от полуночи по времени семьи)
create function _rule_fires(r jsonb, mod int, p_now timestamptz, p_due timestamptz) returns boolean
language sql immutable as $$
  select case r->>'type'
    when 'times' then exists (select 1 from jsonb_array_elements_text(r->'times') x where _hm(x) = mod)
    when 'every' then mod between _hm(r->'between'->>0) and _hm(r->'between'->>1)
                      and (mod - _hm(r->'between'->>0)) % greatest((r->>'minutes')::int, 1) = 0
    when 'before' then date_trunc('minute', p_now) = date_trunc('minute', p_due - make_interval(mins => (r->>'minutes')::int))
    else false
  end
$$;

-- Раз в минуту: кого пора пнуть. p_now — для тестов
create function run_auto_kicks(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare
  o record; plan jsonb; rule jsonb; e jsonb; best interval; local timestamp; mod int;
  t time; quiet boolean; lvl int; n int := 0; slot timestamptz := date_trunc('minute', p_now);
begin
  for o in
    select oc.id, oc.household_id, oc.assignee_id, oc.due_at, oc.snoozed_until,
           tk.kick_plan, h.timezone, p.quiet_from, p.quiet_to
    from task_occurrences oc
    join tasks tk on tk.id = oc.task_id and tk.status = 'active'
    join households h on h.id = oc.household_id
    join profiles p on p.id = oc.assignee_id and not p.is_placeholder
    where oc.status = 'open'
      and (oc.snoozed_until is null or oc.snoozed_until <= p_now)
  loop
    plan := o.kick_plan;
    local := p_now at time zone o.timezone;
    t := local::time;
    mod := extract(hour from local)::int * 60 + extract(minute from local)::int;

    -- После срока: продолжать пинать или нет
    if p_now > o.due_at and coalesce(plan->>'overdue', 'keep_kicking') <> 'keep_kicking' then continue; end if;

    -- Тихие часы человека (если автор не включил «будить»)
    quiet := case when o.quiet_from > o.quiet_to then t >= o.quiet_from or t < o.quiet_to
                  else t >= o.quiet_from and t < o.quiet_to end;
    if quiet and not coalesce((plan->>'wake_up')::boolean, false) then continue; end if;

    -- Активное правило: самое «близкое к сроку» нарастание, которое уже началось, иначе база
    rule := plan->'base'; best := null;
    for e in select * from jsonb_array_elements(coalesce(plan->'escalation', '[]')) loop
      if p_now >= o.due_at - (e->>'before')::interval
         and (best is null or (e->>'before')::interval < best) then
        rule := e; best := (e->>'before')::interval;
      end if;
    end loop;
    if not _rule_fires(rule, mod, p_now, o.due_at) then continue; end if;

    -- Уровень по огню: до срока 1 · срок < 3 ч 2 · просрочено 3 · просрочено > 3 ч 4
    lvl := case when p_now > o.due_at + interval '3 hours' then 4
                when p_now > o.due_at then 3
                when o.due_at - p_now < interval '3 hours' then 2
                else 1 end;
    insert into kicks (household_id, occurrence_id, from_user, to_user, level, combo, phrase, slot)
    values (o.household_id, o.id, null, o.assignee_id, lvl, 1, kick_phrase(lvl), slot)
    on conflict do nothing;
    if found then n := n + 1; end if;
  end loop;
  return n;
end $$;
revoke execute on function run_auto_kicks(timestamptz) from public, anon, authenticated;

-- ── Расписание (в Supabase; локально pg_cron может не быть) ──
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('pinok-auto-kicks', '* * * * *', 'select public.run_auto_kicks()');
    perform cron.schedule('pinok-ensure-today', '*/15 * * * *', 'select public.ensure_today_all()');
  end if;
end $$;
-- Журнал cron пишет строку на каждый запуск (1440 в сутки) — чистим старше 3 дней
select cron.schedule('pinok-cron-cleanup', '0 3 * * *', $$delete from cron.job_run_details where end_time < now() - interval '3 days'$$);
-- Голосовые записи диагностики: приватный бакет voice, у каждого своя папка voice/<user_id>/…
insert into storage.buckets (id, name, public, file_size_limit)
values ('voice', 'voice', false, 26214400)
on conflict (id) do nothing;

drop policy if exists "voice: own read" on storage.objects;
drop policy if exists "voice: own insert" on storage.objects;
drop policy if exists "voice: own update" on storage.objects;
drop policy if exists "voice: own delete" on storage.objects;

create policy "voice: own read" on storage.objects for select to authenticated
  using (bucket_id = 'voice' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "voice: own insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'voice' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "voice: own update" on storage.objects for update to authenticated
  using (bucket_id = 'voice' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "voice: own delete" on storage.objects for delete to authenticated
  using (bucket_id = 'voice' and (storage.foldername(name))[1] = auth.uid()::text);
-- 1) Флаг от прибора (created_by пустой) не присылать тому, кто сам переключил прибор
create or replace function on_flag_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare users uuid[];
begin
  select array_agg(m.user_id) into users from household_members m
  where m.household_id = new.household_id and m.role <> 'guest'
    and m.user_id is distinct from new.created_by
    and m.user_id is distinct from auth.uid();
  perform _push(users, '🚩 Кто возьмёт?', new.title, jsonb_build_object('type', 'flag', 'flag_id', new.id));
  return new;
end $$;

-- 2) Один телефон — один токен: при входе в новую версию (TestFlight после Expo Go)
--    старые токены этого человека на той же платформе удаляются, иначе пуш приходит дважды
create or replace function register_device(p_token text, p_platform text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  delete from devices where push_token = p_token and user_id <> auth.uid();
  delete from devices where user_id = auth.uid() and platform = p_platform and push_token <> p_token;
  insert into devices (user_id, push_token, platform) values (auth.uid(), p_token, p_platform)
  on conflict (push_token) do update set updated_at = now();
end $$;

-- Почистить уже накопившиеся дубли: оставить самый свежий токен
delete from devices d using devices n
where n.user_id = d.user_id and n.platform = d.platform and n.updated_at > d.updated_at;
-- Редактирование и удаление дел.
-- Править может взрослый, автор дела или исполнитель.
create or replace function _can_edit_task(t tasks) returns boolean language sql stable security definer set search_path = public as $$
  select is_member(t.household_id)
     and (is_adult(t.household_id) or t.created_by = auth.uid() or t.assignee_id = auth.uid())
$$;

create or replace function update_task(
  p_task uuid, p_title text, p_assignee uuid, p_recurrence jsonb,
  p_due_at timestamptz default null, p_due_time time default null,
  p_kick_plan jsonb default null, p_icon text default null, p_notes text default null
) returns tasks language plpgsql security definer set search_path = public as $$
declare t tasks; tz text;
begin
  select * into t from tasks where id = p_task;
  if t.id is null or not _can_edit_task(t) then raise exception 'forbidden'; end if;
  if not exists (select 1 from household_members where household_id = t.household_id and user_id = p_assignee)
    then raise exception 'assignee not in household'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'empty title'; end if;
  select timezone into tz from households where id = t.household_id;

  update tasks set title = trim(p_title), assignee_id = p_assignee, recurrence = p_recurrence,
    due_at = case when p_recurrence->>'type' = 'once' then p_due_at end,
    due_time = case when p_recurrence->>'type' = 'once' then null else p_due_time end,
    kick_plan = coalesce(p_kick_plan, kick_plan), icon = p_icon, notes = nullif(trim(p_notes), '')
  where id = p_task returning * into t;

  -- Открытые «разы» дела подстраиваем под новые настройки
  if p_recurrence->>'type' = 'once' then
    update task_occurrences set assignee_id = p_assignee, due_at = coalesce(p_due_at, due_at)
    where task_id = p_task and status in ('open', 'missed');
    if p_due_at is not null then
      update task_occurrences set status = 'open' where task_id = p_task and status = 'missed' and p_due_at > now();
    end if;
  else
    -- просроченные вчерашние больше не висят
    update task_occurrences set status = 'skipped' where task_id = p_task and status = 'missed';
    -- сегодняшний: если по новому расписанию сегодня не нужно — убираем, иначе переносим время
    update task_occurrences set status = 'skipped'
    where task_id = p_task and status = 'open'
      and not recurs_on(p_recurrence, (due_at at time zone tz)::date, (t.created_at at time zone tz)::date);
    update task_occurrences
    set assignee_id = p_assignee,
        due_at = ((due_at at time zone tz)::date + coalesce(p_due_time, '21:00'::time)) at time zone tz
    where task_id = p_task and status = 'open';
    perform _ensure_today(t.household_id);
  end if;
  return t;
end $$;

create or replace function delete_task(p_task uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t tasks;
begin
  select * into t from tasks where id = p_task;
  if t.id is null or not _can_edit_task(t) then raise exception 'forbidden'; end if;
  update tasks set status = 'archived' where id = p_task;
  update task_occurrences set status = 'skipped' where task_id = p_task and status in ('open', 'missed');
end $$;
-- Черновики дел: после голосового разбора дела не создаются сразу, а лежат серыми
-- черновиками у автора. Нажал → поправил → «В дела». Планировщик и пуши черновики не видят.
alter table tasks drop constraint tasks_status_check;
alter table tasks add constraint tasks_status_check check (status in ('draft', 'active', 'paused', 'archived'));

-- Пуш «тебе дали дело» — только для настоящих дел
create or replace function on_task_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text;
begin
  if new.status <> 'active' or new.assignee_id = new.created_by or new.source = 'flag' then return new; end if;
  select display_name into who from profiles where id = new.created_by;
  perform _push(array[new.assignee_id], '✅ ' || coalesce(who, 'Тебе') || ' дал(а) тебе дело',
                coalesce(new.icon || ' ', '') || new.title, jsonb_build_object('type', 'task', 'task_id', new.id));
  return new;
end $$;

-- Пачка черновиков: [{title, icon, assignee, recurrence, due_time, kick_plan, notes}]
create or replace function create_drafts(p_household uuid, p_items jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare it jsonb; n int := 0;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if coalesce(trim(it->>'title'), '') = '' then continue; end if;
    if not exists (select 1 from household_members where household_id = p_household and user_id = (it->>'assignee')::uuid)
      then continue; end if;
    insert into tasks (household_id, title, icon, notes, created_by, assignee_id, recurrence, due_time, kick_plan, source, status)
    values (p_household, left(trim(it->>'title'), 80), nullif(it->>'icon', ''), nullif(it->>'notes', ''), auth.uid(),
            (it->>'assignee')::uuid, coalesce(it->'recurrence', '{"type":"daily"}'),
            coalesce((it->>'due_time')::time, '21:00'),
            coalesce(it->'kick_plan', '{"base":{"type":"times","times":["09:00"]},"escalation":[],"overdue":"keep_kicking","wake_up":false}'),
            'onboarding', 'draft');
    n := n + 1;
  end loop;
  return n;
end $$;

-- update_task + p_publish: черновик → настоящее дело
drop function if exists update_task(uuid, text, uuid, jsonb, timestamptz, time, jsonb, text, text);
create or replace function update_task(
  p_task uuid, p_title text, p_assignee uuid, p_recurrence jsonb,
  p_due_at timestamptz default null, p_due_time time default null,
  p_kick_plan jsonb default null, p_icon text default null, p_notes text default null,
  p_publish boolean default false
) returns tasks language plpgsql security definer set search_path = public as $$
declare t tasks; tz text; was_draft boolean; who text;
begin
  select * into t from tasks where id = p_task;
  if t.id is null or not _can_edit_task(t) then raise exception 'forbidden'; end if;
  if not exists (select 1 from household_members where household_id = t.household_id and user_id = p_assignee)
    then raise exception 'assignee not in household'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'empty title'; end if;
  was_draft := t.status = 'draft';
  if (not was_draft or p_publish) and p_recurrence->>'type' = 'once' and p_due_at is null
    then raise exception 'due_at required'; end if;
  select timezone into tz from households where id = t.household_id;

  update tasks set title = trim(p_title), assignee_id = p_assignee, recurrence = p_recurrence,
    due_at = case when p_recurrence->>'type' = 'once' then p_due_at end,
    due_time = case when p_recurrence->>'type' = 'once' then null else p_due_time end,
    kick_plan = coalesce(p_kick_plan, kick_plan), icon = p_icon, notes = nullif(trim(p_notes), ''),
    status = case when was_draft and p_publish then 'active' else status end
  where id = p_task returning * into t;

  if was_draft and not p_publish then return t; end if;

  if was_draft then
    -- Родилось настоящее дело
    if p_recurrence->>'type' = 'once' then
      insert into task_occurrences (task_id, household_id, assignee_id, due_at)
      values (t.id, t.household_id, p_assignee, p_due_at);
    else
      perform _ensure_today(t.household_id);
    end if;
    perform _log(t.household_id, auth.uid(), 'task_created', 'task', t.id,
                 jsonb_build_object('title', t.title, 'assignee', p_assignee), null);
    if p_assignee <> auth.uid() then
      select display_name into who from profiles where id = auth.uid();
      perform _push(array[p_assignee], '✅ ' || coalesce(who, 'Тебе') || ' дал(а) тебе дело',
                    coalesce(t.icon || ' ', '') || t.title, jsonb_build_object('type', 'task', 'task_id', t.id));
    end if;
    return t;
  end if;

  -- Открытые «разы» дела подстраиваем под новые настройки
  if p_recurrence->>'type' = 'once' then
    update task_occurrences set assignee_id = p_assignee, due_at = coalesce(p_due_at, due_at)
    where task_id = p_task and status in ('open', 'missed');
    if p_due_at is not null then
      update task_occurrences set status = 'open' where task_id = p_task and status = 'missed' and p_due_at > now();
    end if;
  else
    update task_occurrences set status = 'skipped' where task_id = p_task and status = 'missed';
    update task_occurrences set status = 'skipped'
    where task_id = p_task and status = 'open'
      and not recurs_on(p_recurrence, (due_at at time zone tz)::date, (t.created_at at time zone tz)::date);
    update task_occurrences
    set assignee_id = p_assignee,
        due_at = ((due_at at time zone tz)::date + coalesce(p_due_time, '21:00'::time)) at time zone tz
    where task_id = p_task and status = 'open';
    perform _ensure_today(t.household_id);
  end if;
  return t;
end $$;
-- =============================================================
--  Редактирование семьи
--  * переименовать человека, поменять взрослый/ребёнок
--  * «это один и тот же человек»: заготовку (добавили при создании дома) слить
--    с настоящим профилем (человек зашёл по общему коду и появился второй раз)
--  * убрать человека из дома
-- =============================================================

-- Переименовать / сменить роль
create or replace function update_person(p_household uuid, p_user uuid, p_name text default null, p_role text default null)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if not exists (select 1 from household_members where household_id = p_household and user_id = p_user)
    then raise exception 'not in household'; end if;
  if p_user <> me and not is_adult(p_household) then raise exception 'forbidden'; end if;
  if nullif(trim(p_name), '') is not null then
    update profiles set display_name = left(trim(p_name), 40) where id = p_user;
  end if;
  if p_role is not null then
    if not is_adult(p_household) then raise exception 'forbidden'; end if;
    if p_role not in ('adult', 'child', 'guest') then raise exception 'bad role'; end if;
    -- последнего взрослого в ребёнка не превращаем
    if p_role <> 'adult' and not exists (select 1 from household_members
        where household_id = p_household and role = 'adult' and user_id <> p_user)
      then raise exception 'В доме должен остаться хотя бы один взрослый'; end if;
    update household_members set role = p_role where household_id = p_household and user_id = p_user;
  end if;
end $$;

-- Слить заготовку с настоящим человеком: все дела, звёзды, история переходят к нему
create or replace function merge_person(p_household uuid, p_placeholder uuid, p_into uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); target uuid := coalesce(p_into, auth.uid());
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  -- себя может «узнать» любой член семьи, других — только взрослый
  if target <> me and not is_adult(p_household) then raise exception 'forbidden'; end if;
  if not exists (select 1 from profiles p join household_members m on m.user_id = p.id
                 where p.id = p_placeholder and p.is_placeholder and m.household_id = p_household)
    then raise exception 'Это не заготовка'; end if;
  if not exists (select 1 from profiles p join household_members m on m.user_id = p.id
                 where p.id = target and not p.is_placeholder and m.household_id = p_household)
    then raise exception 'Человека нет в доме'; end if;
  -- личные приглашения заготовки больше не нужны
  delete from invites where placeholder_id = p_placeholder;
  perform _merge_profile(p_placeholder, target);
  perform _log(p_household, me, 'person_merged', 'profile', target, null, null);
end $$;

-- Убрать человека из дома. Его активные дела уходят в архив.
create or replace function remove_person(p_household uuid, p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_adult(p_household) then raise exception 'forbidden'; end if;
  if p_user = auth.uid() then raise exception 'Себя убрать нельзя'; end if;
  update task_occurrences o set status = 'skipped'
  from tasks t where o.task_id = t.id and t.household_id = p_household
    and t.assignee_id = p_user and o.status in ('open', 'missed');
  update tasks set status = 'archived'
  where household_id = p_household and assignee_id = p_user and status in ('active', 'draft', 'paused');
  delete from invites where placeholder_id = p_user;
  delete from household_members where household_id = p_household and user_id = p_user;
end $$;

-- ── Пинок теперь — боксёрская перчатка 🥊; космический — с молниями ──
create or replace function on_kick_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text; what text;
begin
  select display_name into who from profiles where id = new.from_user;
  if new.occurrence_id is not null then
    select t.title into what from task_occurrences o join tasks t on t.id = o.task_id where o.id = new.occurrence_id;
  else
    select title into what from flags where id = new.flag_id;
  end if;
  perform _push(array[new.to_user],
    case new.level when 1 then '🥊 ' when 2 then '🥊💨 ' when 3 then '🌀🥊 ' else '⚡🥊⚡ ' end
      || coalesce(who || ': ', '') || kick_level_name(new.level),
    coalesce(what, 'Дело') || ' — ' || coalesce(new.phrase, kick_phrase(new.level)),
    jsonb_build_object('type', 'kick', 'kick_id', new.id),
    new.level >= 3);
  return new;
end $$;
-- =============================================================
--  Фото, проверка сделанного и Гид с живыми фото
--  * бакет photos: <household_id>/… — видят и загружают все члены семьи
--  * у дела: фото «как должно быть», «нужен фото-отчёт», «я проверяю», связь с гидом
--  * сделал → (фото) → автор принимает ✅ или возвращает ↩ (звёзды забираются)
--  * Гид: инструкция + фото вещи + фото «где лежит» + шаги; история фото
-- =============================================================

-- ── Хранилище фото ──
insert into storage.buckets (id, name, public, file_size_limit)
values ('photos', 'photos', false, 10485760)
on conflict (id) do nothing;

create or replace function _photo_member(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select case when split_part(p_name, '/', 1) ~ '^[0-9a-f-]{36}$'
              then is_member(split_part(p_name, '/', 1)::uuid) else false end
$$;
grant execute on function _photo_member(text) to authenticated;

drop policy if exists "photos: family read" on storage.objects;
drop policy if exists "photos: family insert" on storage.objects;
drop policy if exists "photos: family delete" on storage.objects;
create policy "photos: family read" on storage.objects for select to authenticated
  using (bucket_id = 'photos' and _photo_member(name));
create policy "photos: family insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and _photo_member(name));
create policy "photos: family delete" on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and _photo_member(name));

-- ── Гид ──
alter table guides add column if not exists icon text;
alter table guides add column if not exists place text;          -- «под раковиной, слева»
alter table guides add column if not exists updated_at timestamptz not null default now();

create table if not exists guide_photos (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  guide_id      uuid not null references guides(id) on delete cascade,
  kind          text not null check (kind in ('item', 'place')),
  path          text not null,
  by_user       uuid references profiles(id),
  created_at    timestamptz not null default now()
);
create index if not exists guide_photos_guide on guide_photos (guide_id, kind, created_at desc);
alter table guide_photos enable row level security;
drop policy if exists r on guide_photos;
create policy r on guide_photos for select using (is_member(household_id));

-- ── Дела: фото и проверка ──
alter table tasks add column if not exists photo_path text;
alter table tasks add column if not exists proof_photo boolean not null default false;
alter table tasks add column if not exists needs_review boolean not null default false;
alter table tasks add column if not exists guide_id uuid references guides(id) on delete set null;

alter table task_occurrences add column if not exists proof_path text;
alter table task_occurrences add column if not exists review text check (review in ('pending', 'approved', 'rejected'));
alter table task_occurrences add column if not exists reviewed_by uuid references profiles(id);
alter table task_occurrences add column if not exists reviewed_at timestamptz;
alter table task_occurrences add column if not exists review_note text;

-- Фото/проверка/гид у дела — отдельно от update_task, чтобы не трогать его подпись
create or replace function set_task_extras(p_task uuid, p_photo text, p_proof boolean, p_review boolean, p_guide uuid)
returns void language plpgsql security definer set search_path = public as $$
declare t tasks;
begin
  select * into t from tasks where id = p_task;
  if t.id is null or not _can_edit_task(t) then raise exception 'forbidden'; end if;
  if p_photo is not null and split_part(p_photo, '/', 1) <> t.household_id::text then raise exception 'bad photo'; end if;
  if p_guide is not null and not exists (select 1 from guides where id = p_guide and household_id = t.household_id)
    then raise exception 'bad guide'; end if;
  update tasks set photo_path = p_photo, proof_photo = coalesce(p_proof, false),
    needs_review = coalesce(p_review, false), guide_id = p_guide
  where id = p_task;
end $$;

-- Сделал: + фото-отчёт; если автор проверяет — ждём его решения
drop function if exists complete_occurrence(uuid);
create or replace function complete_occurrence(p_occurrence uuid, p_proof text default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  o task_occurrences; t tasks; me uuid := auth.uid();
  stars int; k kicks; who text; pending boolean;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status not in ('open', 'missed') then return 0; end if;
  select * into t from tasks where id = o.task_id;
  if p_proof is not null and split_part(p_proof, '/', 1) <> o.household_id::text then raise exception 'bad photo'; end if;
  if t.proof_photo and p_proof is null then raise exception 'Нужно фото: сфоткай, что сделано'; end if;
  pending := t.needs_review and t.created_by <> me;

  update task_occurrences set status = 'done', done_by = me, done_at = now(), proof_path = p_proof,
    review = case when pending then 'pending' end, reviewed_by = null, reviewed_at = null, review_note = null
  where id = o.id;

  stars := case when o.assignee_id = me then 3 else 5 end;
  perform _add_stars(o.household_id, me, stars,
    case when o.assignee_id = me then 'task_done' else 'task_done_for_other' end, 'occurrence', o.id);

  select * into k from kicks where occurrence_id = o.id and to_user = o.assignee_id
  order by sent_at desc limit 1;
  if k.id is not null and o.assignee_id = me and now() - k.sent_at <= interval '15 minutes' then
    perform _add_stars(o.household_id, me, 2, 'fast_reaction', 'occurrence', o.id);
    stars := stars + 2;
  end if;
  if k.id is not null and k.from_user is not null and k.from_user <> me
     and now() - k.sent_at <= interval '1 hour' then
    perform _add_stars(o.household_id, k.from_user, 1, 'kick_worked', 'occurrence', o.id);
  end if;
  if t.created_by <> me and t.source in ('manual', 'event', 'onboarding') then
    perform _add_stars(o.household_id, t.created_by, 1, 'task_planned', 'occurrence', o.id);
  end if;

  if t.recurrence->>'type' = 'once' then
    update tasks set status = 'archived' where id = t.id;
  end if;
  update flags set status = 'done', done_at = now() where task_id = t.id and status = 'claimed';

  perform _log(o.household_id, me, 'task_done', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'for', o.assignee_id, 'photo', p_proof is not null), stars);
  if pending then
    select display_name into who from profiles where id = me;
    perform _push(array[t.created_by], '👀 ' || coalesce(who, 'Кто-то') || ' говорит: сделано',
                  coalesce(t.icon || ' ', '') || t.title || case when p_proof is not null then ' · есть фото' else '' end || ' — проверь',
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  end if;
  return stars;
end $$;

-- Проверка: принять или вернуть. Вернул — дело снова открыто, звёзды за него забираются.
create or replace function review_occurrence(p_occurrence uuid, p_ok boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks; me uuid := auth.uid(); who text;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  select * into t from tasks where id = o.task_id;
  if o.status <> 'done' then raise exception 'Дело ещё не сделано'; end if;
  if o.done_by = me then raise exception 'Себя проверить нельзя 🙂'; end if;
  if me <> t.created_by and not is_adult(o.household_id) then raise exception 'forbidden'; end if;
  select display_name into who from profiles where id = me;

  if p_ok then
    update task_occurrences set review = 'approved', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    perform _log(o.household_id, me, 'task_approved', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by), null);
    perform _push(array[o.done_by], '✅ ' || coalesce(who, '') || ' приняла(принял) работу', t.title,
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  else
    -- забрать все звёзды, начисленные за этот раз дела
    insert into star_ledger (household_id, user_id, amount, reason, ref_type, ref_id)
    select household_id, user_id, -sum(amount), 'rejected', 'occurrence', o.id
    from star_ledger where ref_type = 'occurrence' and ref_id = o.id
    group by household_id, user_id having sum(amount) <> 0;
    update task_occurrences set status = 'open', done_by = null, done_at = null,
      review = 'rejected', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    if t.recurrence->>'type' = 'once' and t.status = 'archived' then
      update tasks set status = 'active' where id = t.id;
    end if;
    perform _log(o.household_id, me, 'task_rejected', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by, 'note', nullif(trim(p_note), '')), null);
    perform _push(array[o.done_by], '↩️ ' || coalesce(who, '') || ': не принято',
                  t.title || coalesce(' — ' || nullif(trim(p_note), ''), ' — надо доделать'),
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id), true);
  end if;
end $$;

-- ── Гид: создать / поправить (любой член семьи) ──
create or replace function save_guide(p_household uuid, p_id uuid, p_title text, p_icon text, p_place text, p_steps jsonb)
returns guides language plpgsql security definer set search_path = public as $$
declare g guides;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  if coalesce(trim(p_title), '') = '' then raise exception 'Как называется?'; end if;
  if p_id is null then
    insert into guides (household_id, title, icon, place, steps, created_by)
    values (p_household, trim(p_title), p_icon, nullif(trim(p_place), ''), coalesce(p_steps, '[]'), auth.uid())
    returning * into g;
    perform _log(p_household, auth.uid(), 'guide_created', 'guide', g.id, jsonb_build_object('title', g.title), null);
  else
    update guides set title = trim(p_title), icon = p_icon, place = nullif(trim(p_place), ''),
      steps = coalesce(p_steps, '[]'), updated_at = now()
    where id = p_id and household_id = p_household returning * into g;
    if g.id is null then raise exception 'not found'; end if;
  end if;
  return g;
end $$;

create or replace function delete_guide(p_guide uuid)
returns void language plpgsql security definer set search_path = public as $$
declare g guides;
begin
  select * into g from guides where id = p_guide;
  if g.id is null or not (is_adult(g.household_id) or g.created_by = auth.uid()) then raise exception 'forbidden'; end if;
  delete from guides where id = p_guide;
end $$;

-- Новое фото в гиде: остальным приходит push «Ира обновила фото: Губка»
create or replace function add_guide_photo(p_guide uuid, p_kind text, p_path text)
returns int language plpgsql security definer set search_path = public as $$
declare g guides; me uuid := auth.uid(); users uuid[]; who text; first boolean;
begin
  select * into g from guides where id = p_guide;
  if g.id is null or not is_member(g.household_id) then raise exception 'forbidden'; end if;
  if split_part(p_path, '/', 1) <> g.household_id::text then raise exception 'bad photo'; end if;
  first := not exists (select 1 from guide_photos where guide_id = g.id and kind = p_kind);
  insert into guide_photos (household_id, guide_id, kind, path, by_user) values (g.household_id, g.id, p_kind, p_path, me);
  update guides set updated_at = now() where id = g.id;
  perform _add_stars(g.household_id, me, 1, 'guide_photo', 'guide', g.id);
  perform _log(g.household_id, me, 'guide_photo', 'guide', g.id,
               jsonb_build_object('title', g.title, 'kind', p_kind), 1);
  if not first then
    select display_name into who from profiles where id = me;
    select array_agg(user_id) into users from household_members
    where household_id = g.household_id and user_id <> me and role <> 'guest';
    perform _push(users, '📸 ' || coalesce(who, '') || ' обновил(а) фото',
                  coalesce(g.icon || ' ', '') || g.title || case when p_kind = 'place' then ' — новое место' else ' — теперь выглядит так' end,
                  jsonb_build_object('type', 'guide', 'guide_id', g.id));
  end if;
  return 1;
end $$;

-- ── Список покупок → push выбранным людям в семье ──
create or replace function ask_to_buy(p_household uuid, p_to uuid[], p_text text)
returns int language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); users uuid[]; who text;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  select array_agg(user_id) into users from household_members
  where household_id = p_household and user_id = any (p_to) and user_id <> me;
  if users is null then return 0; end if;
  select display_name into who from profiles where id = me;
  perform _push(users, '🛒 ' || coalesce(who, '') || ' просит купить', left(p_text, 230),
                jsonb_build_object('type', 'shopping'));
  perform _log(p_household, me, 'shopping_asked', 'household', p_household,
               jsonb_build_object('to', to_jsonb(users)), null);
  return array_length(users, 1);
end $$;
-- =============================================================
--  Несколько фото и «кто дал дело — тот и проверяет»
--  * у дела до 5 фото «как должно быть», в отчёте до 5 фото «вот, сделано»
--  * проверяет автор дела (взрослый — только если автора больше нет в доме)
--  * проверка включена по умолчанию, когда дело дают другому
-- =============================================================

alter table tasks add column if not exists photo_paths text[] not null default '{}';
alter table task_occurrences add column if not exists proof_paths text[] not null default '{}';
update tasks set photo_paths = array[photo_path] where photo_path is not null and photo_paths = '{}';
update task_occurrences set proof_paths = array[proof_path] where proof_path is not null and proof_paths = '{}';

-- Проверка по умолчанию: новое дело другому человеку — автор проверяет
alter table tasks alter column needs_review set default true;
update tasks set needs_review = true
where assignee_id is distinct from created_by and created_by is not null and status in ('active', 'draft', 'paused');

create or replace function _own_photos(p_household uuid, p_paths text[]) returns boolean
language sql immutable as $$
  select coalesce(bool_and(split_part(p, '/', 1) = p_household::text), true) from unnest(p_paths) p
$$;

-- Фото «как должно быть»: весь список целиком (порядок = порядок показа)
create or replace function set_task_photos(p_task uuid, p_photos text[])
returns void language plpgsql security definer set search_path = public as $$
declare t tasks; ps text[] := coalesce(p_photos, '{}');
begin
  select * into t from tasks where id = p_task;
  if t.id is null or not _can_edit_task(t) then raise exception 'forbidden'; end if;
  if cardinality(ps) > 5 then raise exception 'Не больше 5 фото'; end if;
  if not _own_photos(t.household_id, ps) then raise exception 'bad photo'; end if;
  update tasks set photo_paths = ps, photo_path = ps[1] where id = p_task;
end $$;

-- Сделал: + несколько фото-отчётов
drop function if exists complete_occurrence(uuid, text);
create or replace function complete_occurrence(p_occurrence uuid, p_proof text default null, p_proofs text[] default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  o task_occurrences; t tasks; me uuid := auth.uid();
  stars int; k kicks; who text; pending boolean;
  proofs text[] := coalesce(p_proofs, case when p_proof is not null then array[p_proof] else '{}'::text[] end);
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status not in ('open', 'missed') then return 0; end if;
  select * into t from tasks where id = o.task_id;
  if cardinality(proofs) > 5 then raise exception 'Не больше 5 фото'; end if;
  if not _own_photos(o.household_id, proofs) then raise exception 'bad photo'; end if;
  if t.proof_photo and cardinality(proofs) = 0 then raise exception 'Нужно фото: сфоткай, что сделано'; end if;
  pending := t.needs_review and t.created_by is not null and t.created_by <> me;

  update task_occurrences set status = 'done', done_by = me, done_at = now(),
    proof_path = proofs[1], proof_paths = proofs,
    review = case when pending then 'pending' end, reviewed_by = null, reviewed_at = null, review_note = null
  where id = o.id;

  stars := case when o.assignee_id = me then 3 else 5 end;
  perform _add_stars(o.household_id, me, stars,
    case when o.assignee_id = me then 'task_done' else 'task_done_for_other' end, 'occurrence', o.id);

  select * into k from kicks where occurrence_id = o.id and to_user = o.assignee_id
  order by sent_at desc limit 1;
  if k.id is not null and o.assignee_id = me and now() - k.sent_at <= interval '15 minutes' then
    perform _add_stars(o.household_id, me, 2, 'fast_reaction', 'occurrence', o.id);
    stars := stars + 2;
  end if;
  if k.id is not null and k.from_user is not null and k.from_user <> me
     and now() - k.sent_at <= interval '1 hour' then
    perform _add_stars(o.household_id, k.from_user, 1, 'kick_worked', 'occurrence', o.id);
  end if;
  if t.created_by <> me and t.source in ('manual', 'event', 'onboarding') then
    perform _add_stars(o.household_id, t.created_by, 1, 'task_planned', 'occurrence', o.id);
  end if;

  if t.recurrence->>'type' = 'once' then
    update tasks set status = 'archived' where id = t.id;
  end if;
  update flags set status = 'done', done_at = now() where task_id = t.id and status = 'claimed';

  perform _log(o.household_id, me, 'task_done', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'for', o.assignee_id, 'photo', cardinality(proofs) > 0), stars);
  if pending then
    select display_name into who from profiles where id = me;
    perform _push(array[t.created_by], '👀 ' || coalesce(who, 'Кто-то') || ' говорит: сделано',
                  coalesce(t.icon || ' ', '') || t.title
                    || case when cardinality(proofs) > 0 then ' · фото: ' || cardinality(proofs) else '' end || ' — проверь',
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  end if;
  return stars;
end $$;

-- Проверяет тот, кто дал дело. Взрослый — только если автора уже нет в доме.
create or replace function review_occurrence(p_occurrence uuid, p_ok boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks; me uuid := auth.uid(); who text;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  select * into t from tasks where id = o.task_id;
  if o.status <> 'done' then raise exception 'Дело ещё не сделано'; end if;
  if o.done_by = me then raise exception 'Себя проверить нельзя 🙂'; end if;
  if me is distinct from t.created_by and not (is_adult(o.household_id) and not exists
      (select 1 from household_members where household_id = o.household_id and user_id = t.created_by))
    then raise exception 'Проверяет тот, кто дал дело'; end if;
  select display_name into who from profiles where id = me;

  if p_ok then
    update task_occurrences set review = 'approved', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    perform _log(o.household_id, me, 'task_approved', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by), null);
    perform _push(array[o.done_by], '✅ ' || coalesce(who, '') || ' приняла(принял) работу', t.title,
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  else
    insert into star_ledger (household_id, user_id, amount, reason, ref_type, ref_id)
    select household_id, user_id, -sum(amount), 'rejected', 'occurrence', o.id
    from star_ledger where ref_type = 'occurrence' and ref_id = o.id
    group by household_id, user_id having sum(amount) <> 0;
    update task_occurrences set status = 'open', done_by = null, done_at = null,
      review = 'rejected', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    if t.recurrence->>'type' = 'once' and t.status = 'archived' then
      update tasks set status = 'active' where id = t.id;
    end if;
    perform _log(o.household_id, me, 'task_rejected', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by, 'note', nullif(trim(p_note), '')), null);
    perform _push(array[o.done_by], '↩️ ' || coalesce(who, '') || ': не принято',
                  t.title || coalesce(' — ' || nullif(trim(p_note), ''), ' — надо доделать'),
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id), true);
  end if;
end $$;

-- обновить список функций для приложения сразу
notify pgrst, 'reload schema';
-- =============================================================
--  Время, медали, «Муж недели», похвала, вечерние итоги
--  * у дела — «сколько примерно» (ставит тот, кто дал), при «сделано» — сколько ушло на самом деле
--  * можно записать время без дела: «готовила 2 часа»
--  * вечером в 21:00 (по времени дома) — пуш «Итоги дня»: кто сколько часов
--  * медали выдаются сами (+звёзды), «Муж/Жена недели» — лучший по звёздам за прошлую неделю
--  * ❤️ похвала: исполнителю приходит смешная/тёплая фраза (+2 ⭐)
-- =============================================================

alter table tasks add column if not exists est_minutes int check (est_minutes between 1 and 1440);
alter table task_occurrences add column if not exists spent_minutes int check (spent_minutes between 0 and 1440);
alter table profiles add column if not exists gender text check (gender in ('m', 'f'));

-- ── Время ──
create table if not exists time_entries (
  id            uuid primary key default gen_random_uuid(),
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id) on delete cascade,
  minutes       int not null check (minutes between 1 and 1440),
  title         text not null,
  icon          text,
  occurrence_id uuid references task_occurrences(id) on delete set null,
  created_at    timestamptz not null default now()
);
create index if not exists time_entries_hh on time_entries (household_id, created_at desc);
create unique index if not exists time_entries_occ on time_entries (occurrence_id) where occurrence_id is not null;
alter table time_entries enable row level security;
drop policy if exists r on time_entries;
create policy r on time_entries for select using (is_member(household_id));

-- «Сколько примерно» у дела
create or replace function set_task_minutes(p_task uuid, p_minutes int)
returns void language plpgsql security definer set search_path = public as $$
declare t tasks;
begin
  select * into t from tasks where id = p_task;
  -- ставит тот, кто дал дело (взрослый — если автора уже нет в доме)
  if t.id is null or not is_member(t.household_id) then raise exception 'forbidden'; end if;
  if auth.uid() is distinct from t.created_by and not (is_adult(t.household_id) and not exists
      (select 1 from household_members where household_id = t.household_id and user_id = t.created_by))
    then raise exception 'Время ставит тот, кто дал дело'; end if;
  update tasks set est_minutes = nullif(p_minutes, 0) where id = p_task;
end $$;

-- Записать время без дела («готовила 2 часа»)
create or replace function log_time(p_household uuid, p_minutes int, p_title text, p_icon text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); nid uuid;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  if coalesce(p_minutes, 0) < 1 or p_minutes > 1440 then raise exception 'Сколько минут?'; end if;
  if nullif(trim(p_title), '') is null then raise exception 'Что делала?'; end if;
  insert into time_entries (household_id, user_id, minutes, title, icon)
  values (p_household, me, p_minutes, left(trim(p_title), 80), p_icon) returning id into nid;
  perform _log(p_household, me, 'time_logged', 'time', nid,
               jsonb_build_object('title', trim(p_title), 'icon', p_icon, 'minutes', p_minutes), null);
  return nid;
end $$;

-- Поправить время за сделанное дело (забыла указать / ошиблась)
create or replace function set_spent_minutes(p_occurrence uuid, p_minutes int)
returns void language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks;
begin
  select * into o from task_occurrences where id = p_occurrence;
  if o.id is null or o.done_by is distinct from auth.uid() or o.status <> 'done' then raise exception 'forbidden'; end if;
  select * into t from tasks where id = o.task_id;
  update task_occurrences set spent_minutes = nullif(p_minutes, 0) where id = o.id;
  delete from time_entries where occurrence_id = o.id;
  if coalesce(p_minutes, 0) > 0 then
    insert into time_entries (household_id, user_id, minutes, title, icon, occurrence_id, created_at)
    values (o.household_id, o.done_by, least(p_minutes, 1440), t.title, t.icon, o.id, coalesce(o.done_at, now()));
  end if;
end $$;

create or replace function delete_time_entry(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare e time_entries;
begin
  select * into e from time_entries where id = p_id;
  if e.id is null or e.user_id <> auth.uid() then raise exception 'forbidden'; end if;
  if e.occurrence_id is not null then
    update task_occurrences set spent_minutes = null where id = e.occurrence_id;
  end if;
  delete from time_entries where id = p_id;
end $$;

-- ── Сделал: + сколько ушло времени ──
drop function if exists complete_occurrence(uuid, text, text[]);
create or replace function complete_occurrence(p_occurrence uuid, p_proof text default null, p_proofs text[] default null,
                                               p_minutes int default null)
returns int language plpgsql security definer set search_path = public as $$
declare
  o task_occurrences; t tasks; me uuid := auth.uid();
  stars int; k kicks; who text; pending boolean;
  proofs text[] := coalesce(p_proofs, case when p_proof is not null then array[p_proof] else '{}'::text[] end);
  mins int := case when p_minutes between 1 and 1440 then p_minutes end;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status not in ('open', 'missed') then return 0; end if;
  select * into t from tasks where id = o.task_id;
  if cardinality(proofs) > 5 then raise exception 'Не больше 5 фото'; end if;
  if not _own_photos(o.household_id, proofs) then raise exception 'bad photo'; end if;
  if t.proof_photo and cardinality(proofs) = 0 then raise exception 'Нужно фото: сфоткай, что сделано'; end if;
  pending := t.needs_review and t.created_by is not null and t.created_by <> me;

  update task_occurrences set status = 'done', done_by = me, done_at = now(),
    proof_path = proofs[1], proof_paths = proofs, spent_minutes = mins,
    review = case when pending then 'pending' end, reviewed_by = null, reviewed_at = null, review_note = null
  where id = o.id;
  if mins is not null then
    delete from time_entries where occurrence_id = o.id;
    insert into time_entries (household_id, user_id, minutes, title, icon, occurrence_id)
    values (o.household_id, me, mins, t.title, t.icon, o.id);
  end if;

  stars := case when o.assignee_id = me then 3 else 5 end;
  perform _add_stars(o.household_id, me, stars,
    case when o.assignee_id = me then 'task_done' else 'task_done_for_other' end, 'occurrence', o.id);

  select * into k from kicks where occurrence_id = o.id and to_user = o.assignee_id
  order by sent_at desc limit 1;
  if k.id is not null and o.assignee_id = me and now() - k.sent_at <= interval '15 minutes' then
    perform _add_stars(o.household_id, me, 2, 'fast_reaction', 'occurrence', o.id);
    stars := stars + 2;
  end if;
  if k.id is not null and k.from_user is not null and k.from_user <> me
     and now() - k.sent_at <= interval '1 hour' then
    perform _add_stars(o.household_id, k.from_user, 1, 'kick_worked', 'occurrence', o.id);
  end if;
  if t.created_by <> me and t.source in ('manual', 'event', 'onboarding') then
    perform _add_stars(o.household_id, t.created_by, 1, 'task_planned', 'occurrence', o.id);
  end if;

  if t.recurrence->>'type' = 'once' then
    update tasks set status = 'archived' where id = t.id;
  end if;
  update flags set status = 'done', done_at = now() where task_id = t.id and status = 'claimed';

  perform _log(o.household_id, me, 'task_done', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'for', o.assignee_id, 'photo', cardinality(proofs) > 0, 'minutes', mins), stars);
  if pending then
    select display_name into who from profiles where id = me;
    perform _push(array[t.created_by], '👀 ' || coalesce(who, 'Кто-то') || ' говорит: сделано',
                  coalesce(t.icon || ' ', '') || t.title
                    || case when cardinality(proofs) > 0 then ' · фото: ' || cardinality(proofs) else '' end
                    || case when mins is not null then ' · ⏱ ' || mins || ' мин' else '' end || ' — проверь',
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  end if;
  return stars;
end $$;

-- Вернули дело — время за него тоже не считается
create or replace function review_occurrence(p_occurrence uuid, p_ok boolean, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks; me uuid := auth.uid(); who text;
begin
  select * into o from task_occurrences where id = p_occurrence for update;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  select * into t from tasks where id = o.task_id;
  if o.status <> 'done' then raise exception 'Дело ещё не сделано'; end if;
  if o.done_by = me then raise exception 'Себя проверить нельзя 🙂'; end if;
  if me is distinct from t.created_by and not (is_adult(o.household_id) and not exists
      (select 1 from household_members where household_id = o.household_id and user_id = t.created_by))
    then raise exception 'Проверяет тот, кто дал дело'; end if;
  select display_name into who from profiles where id = me;

  if p_ok then
    update task_occurrences set review = 'approved', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    perform _log(o.household_id, me, 'task_approved', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by), null);
    perform _push(array[o.done_by], '✅ ' || coalesce(who, '') || ' приняла(принял) работу', t.title,
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id));
  else
    insert into star_ledger (household_id, user_id, amount, reason, ref_type, ref_id)
    select household_id, user_id, -sum(amount), 'rejected', 'occurrence', o.id
    from star_ledger where ref_type = 'occurrence' and ref_id = o.id
    group by household_id, user_id having sum(amount) <> 0;
    delete from time_entries where occurrence_id = o.id;
    update task_occurrences set status = 'open', done_by = null, done_at = null, spent_minutes = null,
      review = 'rejected', reviewed_by = me, reviewed_at = now(), review_note = nullif(trim(p_note), '')
    where id = o.id;
    if t.recurrence->>'type' = 'once' and t.status = 'archived' then
      update tasks set status = 'active' where id = t.id;
    end if;
    perform _log(o.household_id, me, 'task_rejected', 'occurrence', o.id,
                 jsonb_build_object('title', t.title, 'doer', o.done_by, 'note', nullif(trim(p_note), '')), null);
    perform _push(array[o.done_by], '↩️ ' || coalesce(who, '') || ': не принято',
                  t.title || coalesce(' — ' || nullif(trim(p_note), ''), ' — надо доделать'),
                  jsonb_build_object('type', 'review', 'occurrence_id', o.id), true);
  end if;
end $$;

-- ── Он / она (для «Муж недели» / «Жена недели» и фраз похвалы) ──
create or replace function set_gender(p_household uuid, p_user uuid, p_gender text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from household_members where household_id = p_household and user_id = p_user)
     or not (p_user = auth.uid() or is_adult(p_household)) then raise exception 'forbidden'; end if;
  update profiles set gender = case when p_gender in ('m', 'f') then p_gender end where id = p_user;
end $$;

-- ── ❤️ Похвала ──
create table if not exists praises (
  occurrence_id uuid not null references task_occurrences(id) on delete cascade,
  from_user     uuid not null references profiles(id) on delete cascade,
  to_user       uuid not null references profiles(id) on delete cascade,
  household_id  uuid not null references households(id) on delete cascade,
  phrase        text not null,
  created_at    timestamptz not null default now(),
  primary key (occurrence_id, from_user)
);
alter table praises enable row level security;
drop policy if exists r on praises;
create policy r on praises for select using (is_member(household_id));

create or replace function praise_phrase(p_gender text, p_child boolean) returns text language sql volatile as $$
  select a[1 + floor(random() * cardinality(a))::int] from (select case
    when p_child then array['Ты супер! 🦸', 'Вот это помощник! 🌟', 'Горжусь тобой 💪', 'Лучший помощник в доме 🏆',
                            'Дай пять! ✋', 'Без тебя дом бы не справился 🏠']
    when p_gender = 'm' then array[
      'Мужчина, который моет посуду, — это очень сексуально 🔥',
      'Официально: лучший муж района 🏆',
      'Вот за это я тебя и люблю 😘',
      'Сделал — и стал ещё привлекательнее. Так работает наука 😏',
      'Хозяйственный мужчина — мой любимый вид мужчин 💋',
      'Ты сегодня на высоте. Вечером продолжим хвалить 🔥',
      'Жена довольна. А довольная жена — это ну очень выгодно 😉',
      'Сильный, красивый и ещё и пылесосит. Где таких делают? 😍']
    when p_gender = 'f' then array[
      'Женщина, которая всё успевает, — это суперсила 💪',
      'Официально: лучшая жена района 🏆',
      'Вот за это я тебя и люблю 😘',
      'Сделала — и стала ещё красивее. Так работает наука 😏',
      'Ты сегодня на высоте. Вечером продолжим хвалить 🔥',
      'Умная, красивая и дом сияет. Мне повезло 😍']
    else array['Вот за это я тебя и люблю 😘', 'Ты сегодня на высоте 🔥', 'Лучший партнёр по быту 🏆',
               'Сделано — и сделано красиво 💋', 'Где таких делают? 😍']
  end a) x
$$;

create or replace function praise(p_occurrence uuid)
returns text language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks; me uuid := auth.uid(); doer profiles; who text; ph text; child boolean;
begin
  select * into o from task_occurrences where id = p_occurrence;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status <> 'done' or o.done_by is null then raise exception 'Дело ещё не сделано'; end if;
  if o.done_by = me then raise exception 'Себя хвалить приятно, но нельзя 😄'; end if;
  if exists (select 1 from praises where occurrence_id = o.id and from_user = me) then return null; end if;
  select * into t from tasks where id = o.task_id;
  select * into doer from profiles where id = o.done_by;
  select role = 'child' into child from household_members where household_id = o.household_id and user_id = o.done_by;
  ph := praise_phrase(doer.gender, coalesce(child, false));
  insert into praises (occurrence_id, from_user, to_user, household_id, phrase) values (o.id, me, o.done_by, o.household_id, ph);
  perform _add_stars(o.household_id, o.done_by, 2, 'praise', 'occurrence', o.id);
  perform _log(o.household_id, me, 'praised', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'to', o.done_by, 'phrase', ph), null);
  select display_name into who from profiles where id = me;
  perform _push(array[o.done_by], '❤️ ' || coalesce(who, '') || ' хвалит', ph || ' · ' || t.title,
                jsonb_build_object('type', 'praise', 'occurrence_id', o.id));
  return ph;
end $$;

-- ── Медали ──
create table if not exists medals (
  household_id  uuid not null references households(id) on delete cascade,
  user_id       uuid not null references profiles(id) on delete cascade,
  code          text not null,
  period        text not null default '',   -- для «недели»: '2026-47'
  awarded_at    timestamptz not null default now(),
  seen          boolean not null default false,
  primary key (household_id, user_id, code, period)
);
alter table medals enable row level security;
drop policy if exists r on medals;
create policy r on medals for select using (is_member(household_id));

create or replace function medal_name(p_code text, p_gender text, p_child boolean) returns text language sql immutable as $$
  select case p_code
    when 'first_blood' then '🩸 Первая кровь'
    when 'done_10'     then '💪 Разогрелся'
    when 'done_50'     then '🦾 Машина'
    when 'done_100'    then '🏆 Легенда быта'
    when 'streak_7'    then '🔥 Не бытовой инвалид'
    when 'ninja_5'     then '⚡ Реакция ниндзя'
    when 'self_3'      then '🧠 Сам догадался'
    when 'laundry_10'  then '🧺 Повелитель стиралки'
    when 'helper_5'    then '🤝 Подставил плечо'
    when 'hours_10'    then '⏱ Невидимый герой'
    when 'marathon'    then '🏃 Марафонец быта'
    when 'praised_10'  then '😍 Любимчик'
    when 'week_hero'   then case when p_child then '👑 Звезда недели' when p_gender = 'm' then '👑 Муж недели'
                                 when p_gender = 'f' then '👑 Жена недели' else '👑 Герой недели' end
    else p_code end
$$;

create or replace function _award(p_household uuid, p_user uuid, p_code text, p_period text, p_stars int)
returns void language plpgsql security definer set search_path = public as $$
declare g text; child boolean; nm text; who text; others uuid[];
begin
  insert into medals (household_id, user_id, code, period) values (p_household, p_user, p_code, coalesce(p_period, ''))
  on conflict do nothing;
  if not found then return; end if;
  perform _add_stars(p_household, p_user, p_stars, 'medal', 'medal', null);
  select gender, display_name into g, who from profiles where id = p_user;
  select role = 'child' into child from household_members where household_id = p_household and user_id = p_user;
  nm := medal_name(p_code, g, coalesce(child, false));
  perform _log(p_household, p_user, 'medal', 'medal', null, jsonb_build_object('code', p_code, 'name', nm), p_stars);
  perform _push(array[p_user], '🏅 Новая медаль!', nm || ' · +' || p_stars || ' ⭐', jsonb_build_object('type', 'medal'));
  if p_code = 'week_hero' then
    select array_agg(user_id) into others from household_members where household_id = p_household and user_id <> p_user;
    perform _push(others, nm || ': ' || coalesce(who, ''), 'Больше всех звёзд за прошлую неделю. Поздравь! 🎉',
                  jsonb_build_object('type', 'medal'));
  end if;
end $$;
revoke execute on function _award(uuid, uuid, text, text, int) from public, anon, authenticated;

-- Проверить медали всей семьи; вернуть мои новые (ещё не показанные)
create or replace function check_medals(p_household uuid)
returns table (code text, period text, name text) language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid(); tz text; m record; n int; wk timestamptz; wstart timestamptz; wend timestamptz;
  top int; per text;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  select timezone into tz from households where id = p_household;

  for m in select hm.user_id from household_members hm where hm.household_id = p_household loop
    select count(*) into n from activity a where a.household_id = p_household and a.actor_id = m.user_id and a.verb = 'task_done';
    if n >= 1 then perform _award(p_household, m.user_id, 'first_blood', '', 5); end if;
    if n >= 10 then perform _award(p_household, m.user_id, 'done_10', '', 10); end if;
    if n >= 50 then perform _award(p_household, m.user_id, 'done_50', '', 25); end if;
    if n >= 100 then perform _award(p_household, m.user_id, 'done_100', '', 50); end if;

    select count(distinct (a.created_at at time zone tz)::date) into n from activity a
    where a.household_id = p_household and a.actor_id = m.user_id and a.verb = 'task_done'
      and (a.created_at at time zone tz)::date > (now() at time zone tz)::date - 7;
    if n >= 7 then perform _award(p_household, m.user_id, 'streak_7', '', 15); end if;

    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'fast_reaction';
    if n >= 5 then perform _award(p_household, m.user_id, 'ninja_5', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'flag_claimed';
    if n >= 3 then perform _award(p_household, m.user_id, 'self_3', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'appliance_step';
    if n >= 10 then perform _award(p_household, m.user_id, 'laundry_10', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'task_done_for_other';
    if n >= 5 then perform _award(p_household, m.user_id, 'helper_5', '', 10); end if;
    select coalesce(sum(minutes), 0) into n from time_entries e where e.household_id = p_household and e.user_id = m.user_id;
    if n >= 600 then perform _award(p_household, m.user_id, 'hours_10', '', 15); end if;
    select coalesce(max(s), 0) into n from (select sum(minutes) s from time_entries e
      where e.household_id = p_household and e.user_id = m.user_id group by (e.created_at at time zone tz)::date) d;
    if n >= 180 then perform _award(p_household, m.user_id, 'marathon', '', 10); end if;
    select count(*) into n from praises p where p.household_id = p_household and p.to_user = m.user_id;
    if n >= 10 then perform _award(p_household, m.user_id, 'praised_10', '', 10); end if;
  end loop;

  -- «Муж недели»: больше всех звёзд за прошлую неделю (пн–вс по времени дома)
  wk := date_trunc('week', now() at time zone tz);
  wstart := (wk - interval '7 days') at time zone tz;
  wend := wk at time zone tz;
  per := to_char(wk - interval '7 days', 'IYYY-IW');
  select max(s) into top from (select sum(amount) s from star_ledger
    where household_id = p_household and created_at >= wstart and created_at < wend and reason <> 'medal'
    group by user_id) x;
  if coalesce(top, 0) > 0 then
    for m in select user_id from star_ledger
      where household_id = p_household and created_at >= wstart and created_at < wend and reason <> 'medal'
      group by user_id having sum(amount) = top loop
      perform _award(p_household, m.user_id, 'week_hero', per, 20);
    end loop;
  end if;

  return query
    select md.code, md.period, medal_name(md.code, p.gender, hm.role = 'child')
    from medals md join profiles p on p.id = md.user_id
    join household_members hm on hm.household_id = md.household_id and hm.user_id = md.user_id
    where md.household_id = p_household and md.user_id = me and not md.seen
    order by md.awarded_at;
end $$;

create or replace function medals_seen(p_household uuid)
returns void language sql security definer set search_path = public as $$
  update medals set seen = true where household_id = p_household and user_id = auth.uid() and not seen;
$$;

-- ── Вечерние итоги: 21:00 по времени дома ──
create table if not exists evening_sent (
  household_id uuid not null references households(id) on delete cascade,
  day date not null,
  primary key (household_id, day)
);
alter table evening_sent enable row level security;

create or replace function _fmt_minutes(p int) returns text language sql immutable as $$
  select case when p < 60 then p || ' мин'
              when p % 60 = 0 then (p / 60) || ' ч'
              else (p / 60) || ' ч ' || (p % 60) || ' мин' end
$$;

-- Минуты на дом за день по взрослым (кто в приложении)
create or replace function _day_minutes(p_household uuid, p_day date)
returns table (user_id uuid, nm text, g text, m int) language sql stable security definer set search_path = public as $$
  select hm.user_id, p.display_name, p.gender, coalesce(sum(e.minutes), 0)::int
  from household_members hm join profiles p on p.id = hm.user_id
  join households h on h.id = hm.household_id
  left join time_entries e on e.user_id = hm.user_id and e.household_id = hm.household_id
       and (e.created_at at time zone h.timezone)::date = p_day
  where hm.household_id = p_household and hm.role = 'adult' and coalesce(p.is_placeholder, false) = false
  group by 1, 2, 3
$$;
revoke execute on function _day_minutes(uuid, date) from public, anon, authenticated;

-- «Вторая смена»: что сказать человеку вечером, если перекос большой. null — если всё честно.
-- Тон семьи: settings.evening_tone = 'sharp' (жёстко) | 'soft' (мягко, по умолчанию)
create or replace function evening_message(p_household uuid, p_day date default null, p_for uuid default null)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  tz text; tone text; d date; me uuid := coalesce(p_for, auth.uid());
  hi record; lo record; cnt int; gap int; lvl text; arr text[]; ph text;
begin
  if auth.uid() is not null and not is_member(p_household) then raise exception 'forbidden'; end if;
  if auth.uid() is not null then me := auth.uid(); end if;
  select timezone, coalesce(settings->>'evening_tone', 'soft') into tz, tone from households where id = p_household;
  d := coalesce(p_day, (now() at time zone tz)::date);
  select count(*) into cnt from _day_minutes(p_household, d);
  if cnt < 2 then return null; end if;
  select * into hi from _day_minutes(p_household, d) order by m desc limit 1;
  select * into lo from _day_minutes(p_household, d) order by m asc limit 1;
  gap := hi.m - lo.m;
  if gap < 60 or hi.m < lo.m * 1.5 then return null; end if;
  lvl := case when gap >= 180 or (gap >= 120 and hi.m >= greatest(lo.m, 1) * 5) then 'hard'
              when gap >= 120 then 'medium' else 'mild' end;

  if me = lo.user_id then
    arr := case
      when tone <> 'sharp' and hi.g = 'f' then array[
        '{hi} сегодня потратила на дом {hi_t}, ты — {lo_t}. Может, завтра возьмёшь часть на себя? 🙂',
        'Разница {gap}. Завтра отличный день, чтобы её сократить 💪',
        '{hi} сегодня отработала вторую смену. Завтра можно поделить её пополам 🤝']
      when tone <> 'sharp' then array[
        '{hi} сегодня потратил(а) на дом {hi_t}, ты — {lo_t}. Завтра поменяетесь? 🙂',
        'Разница {gap}. Завтра отличный день, чтобы её сократить 💪']
      when hi.g = 'f' and lvl = 'mild' then array[
        '{hi} сегодня отработала вторую смену: {hi_t} на дом. У тебя — {lo_t}. Завтра поменяетесь?',
        'Разница {gap}. Это не «помогать по дому» — это её работа, которую никто не оплачивает.',
        'Вторая смена — это когда после работы начинается ещё одна. Сегодня её отработала {hi}. Одна.']
      when hi.g = 'f' and lvl = 'medium' then array[
        'Пока {hi} {hi_t} была на кухне и с тряпкой, её бизнес стоял. Ты хочешь жену-предпринимателя или домработницу без зарплаты?',
        'Вторая смена: {hi} — {hi_t}, ты — {lo_t}. Кто будет оплачивать ей сверхурочные?',
        'Ты правда хочешь, чтобы {hi} развивалась? Тогда почему сегодня {gap} её жизни ушли на быт, а не на её дело?',
        'Женщины в среднем делают по дому в 2–3 раза больше. Сегодня вы подтвердили статистику. Гордиться нечем.']
      when hi.g = 'f' then array[
        '{hi_t} против {lo_t}. Это не партнёрство — это бесплатная прислуга с обручальным кольцом.',
        'Ещё пару таких дней — и {hi} похоронит свой бизнес на кухне. Лопату ей подал ты.',
        '{lo}, это уже не разница, это эксплуатация. Завтра — твоя смена, без вариантов.',
        'Сегодня {hi} отдала дому {hi_t}. Ты — {lo_t}. Мечты жены не должны умирать у плиты.',
        '{hi} строит бизнес, а ты строишь ей вторую смену. {gap} разницы. Серьёзно?']
      when lvl = 'hard' then array[
        '{hi_t} против {lo_t}. Это не партнёрство, а бесплатная прислуга. Завтра — твоя смена.',
        '{lo}, это уже не разница, это эксплуатация. Забирай завтра половину.']
      else array[
        '{hi} сегодня отработал(а) вторую смену: {hi_t}. У тебя — {lo_t}. Это перекос.',
        'Разница {gap}. Кто будет оплачивать {hi} сверхурочные?']
    end;
  elsif me = hi.user_id then
    arr := case when hi.g = 'f' then array[
        'Ты сегодня отработала вторую смену: {hi_t}. Это работа, и теперь её видно. Завтра пусть {lo} возьмёт часть на себя.',
        'Твои {hi_t} на дом сегодня — это не «само сделалось». Это твоё время, и оно стоит дорого.',
        '{hi_t} на дом. Ты не обязана тащить всё одна — цифры теперь на твоей стороне 💪']
      else array[
        'Ты сегодня отработал(а) вторую смену: {hi_t}. Это работа, и теперь её видно. Завтра пусть {lo} возьмёт часть на себя.',
        'Твои {hi_t} на дом сегодня — это не «само сделалось». Это твоё время.']
      end;
  else
    return null;
  end if;

  ph := arr[1 + abs(hashtext(d::text || me::text)) % cardinality(arr)];
  return replace(replace(replace(replace(replace(ph,
    '{hi_t}', _fmt_minutes(hi.m)), '{lo_t}', _fmt_minutes(lo.m)), '{gap}', _fmt_minutes(gap)),
    '{hi}', hi.nm), '{lo}', lo.nm);
end $$;

create or replace function run_evening_summary(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare h record; u record; line text; d date; msg text; n int := 0; total int;
begin
  for h in select id, timezone from households
    where (p_now at time zone timezone)::time between '21:00' and '21:14' loop
    d := (p_now at time zone h.timezone)::date;
    insert into evening_sent (household_id, day) values (h.id, d) on conflict do nothing;
    if not found then continue; end if;
    select string_agg(p.display_name || ' ' || _fmt_minutes(coalesce(t.m, 0)), ' · ' order by coalesce(t.m, 0) desc),
           sum(coalesce(t.m, 0))
      into line, total
    from household_members hm join profiles p on p.id = hm.user_id
    left join (select user_id, sum(minutes)::int m from time_entries
               where household_id = h.id and (created_at at time zone h.timezone)::date = d
               group by user_id) t on t.user_id = hm.user_id
    where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false;
    if coalesce(total, 0) = 0 then continue; end if;
    -- каждому своё: тому, кто меньше, — про вторую смену; тому, кто больше, — поддержка
    for u in select hm.user_id from household_members hm join profiles p on p.id = hm.user_id
             where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false loop
      msg := evening_message(h.id, d, u.user_id);
      perform _push(array[u.user_id], '🌙 Итоги дня: время на дом',
                    line || coalesce(E'\n' || msg, ''), jsonb_build_object('type', 'time'));
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function run_evening_summary(timestamptz) from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('pinok-evening', '*/5 * * * *', 'select public.run_evening_summary()');
  end if;
end $$;

-- обновить список функций для приложения сразу
notify pgrst, 'reload schema';
-- =============================================================
--  «Итоги дня голосом»
--  * вечером рассказала: «полтора часа готовила, час уборка, полчаса игрушки» —
--    дела закрываются пачкой, время записывается (close_day)
--  * время без дела теперь тоже даёт звёзды: ⭐ за каждые 30 минут (не больше 16 ⭐ в день)
--  * в 20:30 — напоминание «расскажи, что сделала», только тем, кто за день ничего не записал
--  Можно запускать повторно. Нужен файл 014 (время, медали) — сначала он.
-- =============================================================

-- Время без дела: + ⭐ за каждые 30 минут
create or replace function log_time(p_household uuid, p_minutes int, p_title text, p_icon text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); nid uuid; tz text; today int; st int;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  if coalesce(p_minutes, 0) < 1 or p_minutes > 1440 then raise exception 'Сколько минут?'; end if;
  if nullif(trim(p_title), '') is null then raise exception 'Что делала?'; end if;
  insert into time_entries (household_id, user_id, minutes, title, icon)
  values (p_household, me, p_minutes, left(trim(p_title), 80), p_icon) returning id into nid;

  select timezone into tz from households where id = p_household;
  select coalesce(sum(amount), 0) into today from star_ledger
  where household_id = p_household and user_id = me and reason = 'time_logged'
    and (created_at at time zone tz)::date = (now() at time zone tz)::date;
  st := greatest(0, least(p_minutes / 30, 16 - today));
  if st > 0 then perform _add_stars(p_household, me, st, 'time_logged', 'time', nid); end if;

  perform _log(p_household, me, 'time_logged', 'time', nid,
               jsonb_build_object('title', trim(p_title), 'icon', p_icon, 'minutes', p_minutes), nullif(st, 0));
  return nid;
end $$;

-- Удалила запись — звёзды за неё тоже уходят
create or replace function delete_time_entry(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare e time_entries;
begin
  select * into e from time_entries where id = p_id;
  if e.id is null or e.user_id <> auth.uid() then raise exception 'forbidden'; end if;
  if e.occurrence_id is not null then
    update task_occurrences set spent_minutes = null where id = e.occurrence_id;
  end if;
  delete from star_ledger where reason = 'time_logged' and ref_type = 'time' and ref_id = p_id;
  delete from time_entries where id = p_id;
end $$;

-- Закрыть день пачкой.
-- p_items: [{"occurrence_id": "…", "minutes": 30}, {"title": "Игрушки с пола", "icon": "🧸", "minutes": 30}]
-- Ответ: {"closed": 3, "logged": 1, "stars": 17, "skipped": ["Полить цветы: Нужно фото…"]}
create or replace function close_day(p_household uuid, p_items jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid(); it jsonb; o task_occurrences; t tasks; mins int;
  closed int := 0; logged int := 0; st0 int; st1 int; skipped text[] := '{}';
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Нечего записывать'; end if;
  if jsonb_array_length(p_items) > 40 then raise exception 'Слишком много пунктов'; end if;
  select coalesce(sum(amount), 0) into st0 from star_ledger where household_id = p_household and user_id = me;

  for it in select value from jsonb_array_elements(p_items) loop
    mins := case when (it->>'minutes') ~ '^\d{1,4}$' and (it->>'minutes')::int between 1 and 1440
                 then (it->>'minutes')::int end;
    if nullif(it->>'occurrence_id', '') is not null then
      select * into o from task_occurrences where id = (it->>'occurrence_id')::uuid;
      if o.id is null or o.household_id <> p_household then continue; end if;
      select * into t from tasks where id = o.task_id;
      begin
        if o.status in ('open', 'missed') then
          perform complete_occurrence(o.id, null, null, mins);
          closed := closed + 1;
        elsif o.status = 'done' and o.done_by = me and mins is not null then
          perform set_spent_minutes(o.id, mins);   -- уже отмечено днём — просто время
          closed := closed + 1;
        end if;
      exception when others then
        skipped := skipped || (coalesce(t.title, 'Дело') || ': ' || sqlerrm);
      end;
    elsif mins is not null and nullif(trim(it->>'title'), '') is not null then
      perform log_time(p_household, mins, it->>'title', nullif(it->>'icon', ''));
      logged := logged + 1;
    end if;
  end loop;

  select coalesce(sum(amount), 0) into st1 from star_ledger where household_id = p_household and user_id = me;
  return jsonb_build_object('closed', closed, 'logged', logged, 'stars', st1 - st0, 'skipped', to_jsonb(skipped));
end $$;

-- ── 20:30: «Расскажи, что сделала за день» ──
create table if not exists day_nudge_sent (
  household_id uuid not null references households(id) on delete cascade,
  day date not null,
  primary key (household_id, day)
);
alter table day_nudge_sent enable row level security;

create or replace function run_day_nudge(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare h record; u record; d date; n int := 0;
begin
  for h in select id, timezone from households
    where (p_now at time zone timezone)::time between '20:30' and '20:44' loop
    d := (p_now at time zone h.timezone)::date;
    insert into day_nudge_sent (household_id, day) values (h.id, d) on conflict do nothing;
    if not found then continue; end if;
    -- только тем, у кого за сегодня нет ни одной записи времени
    for u in select hm.user_id, p.gender from household_members hm join profiles p on p.id = hm.user_id
             where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false
               and not exists (select 1 from time_entries e where e.household_id = h.id and e.user_id = hm.user_id
                               and (e.created_at at time zone h.timezone)::date = d) loop
      perform _push(array[u.user_id],
        case u.gender when 'm' then '🎙 Что сегодня сделал по дому?' when 'f' then '🎙 Что сегодня сделала по дому?'
                      else '🎙 Что сегодня сделано по дому?' end,
        'Расскажи голосом за 30 секунд — дела закроются сами, часы посчитаются. В 21:00 — итоги дня.',
        jsonb_build_object('type', 'day'));
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;
revoke execute on function run_day_nudge(timestamptz) from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('pinok-day-nudge', '*/5 * * * *', 'select public.run_day_nudge()');
  end if;
end $$;

notify pgrst, 'reload schema';
-- =============================================================
--  Режим «Семья» / «Команда»
--  settings.mode = 'team' — всё то же самое, только нейтрально:
--  без «второй смены», без флирта в похвале, «Герой недели» вместо «Муж недели»
--  Можно запускать повторно. Нужны 014 и 015.
-- =============================================================

create or replace function _team(p_household uuid) returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select settings->>'mode' = 'team' from households where id = p_household), false)
$$;

-- Поменять режим (взрослый / админ)
create or replace function set_household_mode(p_household uuid, p_mode text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_adult(p_household) then raise exception 'forbidden'; end if;
  if p_mode not in ('family', 'team') then raise exception 'bad mode'; end if;
  update households set settings = coalesce(settings, '{}'::jsonb) || jsonb_build_object('mode', p_mode) where id = p_household;
end $$;

-- Пинки: фразы без «семьи»
create or replace function kick_phrase(p_level int) returns text language sql volatile as $$
  select (case p_level
    when 1 then array['Эй, тут дело есть 👀', 'Напоминаю по-дружески', 'Тук-тук, это дело']
    when 2 then array['Оно само себя не сделает', 'Ну давай, давай!', 'Дело скучает без тебя']
    when 3 then array['Это уже серьёзно', 'Все смотрят на тебя', 'Дело начинает нервничать']
    else array['ХЬЮСТОН, У НАС ПРОБЛЕМА', 'Ты в открытом космосе без дела', 'Последнее предупреждение с орбиты']
  end)[1 + floor(random() * 3)::int]
$$;

-- Похвала для команды
create or replace function praise_phrase_team() returns text language sql volatile as $$
  select a[1 + floor(random() * cardinality(a))::int] from (select array[
    '🔥 Огонь работа', 'Спасибо, выручил(а)! 🙌', 'Красота, так держать 💪', 'Чётко и вовремя 👌',
    'Вот это скорость ⚡', 'Команда тобой гордится 🏆', 'Респект 🤝', 'Без тебя бы не справились 🚀'] a) x
$$;


-- ❤️ Похвала: в команде — без подтекста
create or replace function praise(p_occurrence uuid)
returns text language plpgsql security definer set search_path = public as $$
declare o task_occurrences; t tasks; me uuid := auth.uid(); doer profiles; who text; ph text; child boolean;
begin
  select * into o from task_occurrences where id = p_occurrence;
  if o.id is null or not is_member(o.household_id) then raise exception 'forbidden'; end if;
  if o.status <> 'done' or o.done_by is null then raise exception 'Дело ещё не сделано'; end if;
  if o.done_by = me then raise exception 'Себя хвалить приятно, но нельзя 😄'; end if;
  if exists (select 1 from praises where occurrence_id = o.id and from_user = me) then return null; end if;
  select * into t from tasks where id = o.task_id;
  select * into doer from profiles where id = o.done_by;
  select role = 'child' into child from household_members where household_id = o.household_id and user_id = o.done_by;
  ph := case when _team(o.household_id) then praise_phrase_team() else praise_phrase(doer.gender, coalesce(child, false)) end;
  insert into praises (occurrence_id, from_user, to_user, household_id, phrase) values (o.id, me, o.done_by, o.household_id, ph);
  perform _add_stars(o.household_id, o.done_by, 2, 'praise', 'occurrence', o.id);
  perform _log(o.household_id, me, 'praised', 'occurrence', o.id,
               jsonb_build_object('title', t.title, 'to', o.done_by, 'phrase', ph), null);
  select display_name into who from profiles where id = me;
  perform _push(array[o.done_by], '❤️ ' || coalesce(who, '') || ' хвалит', ph || ' · ' || t.title,
                jsonb_build_object('type', 'praise', 'occurrence_id', o.id));
  return ph;
end $$;

-- Медали: в команде — нейтральные названия
drop function if exists medal_name(text, text, boolean);
create or replace function medal_name(p_code text, p_gender text, p_child boolean, p_team boolean default false) returns text language sql immutable as $$
  select case p_code
    when 'first_blood' then '🩸 Первая кровь'
    when 'done_10'     then '💪 Разогрелся'
    when 'done_50'     then '🦾 Машина'
    when 'done_100'    then case when p_team then '🏆 Легенда' else '🏆 Легенда быта' end
    when 'streak_7'    then case when p_team then '🔥 Неделя без пропусков' else '🔥 Не бытовой инвалид' end
    when 'ninja_5'     then '⚡ Реакция ниндзя'
    when 'self_3'      then '🧠 Сам догадался'
    when 'laundry_10'  then case when p_team then '🔌 Повелитель техники' else '🧺 Повелитель стиралки' end
    when 'helper_5'    then '🤝 Подставил плечо'
    when 'hours_10'    then '⏱ Невидимый герой'
    when 'marathon'    then case when p_team then '🏃 Марафонец' else '🏃 Марафонец быта' end
    when 'praised_10'  then '😍 Любимчик'
    when 'week_hero'   then case when p_team then '👑 Герой недели' when p_child then '👑 Звезда недели' when p_gender = 'm' then '👑 Муж недели'
                                 when p_gender = 'f' then '👑 Жена недели' else '👑 Герой недели' end
    else p_code end
$$;

create or replace function _award(p_household uuid, p_user uuid, p_code text, p_period text, p_stars int)
returns void language plpgsql security definer set search_path = public as $$
declare g text; child boolean; nm text; who text; others uuid[];
begin
  insert into medals (household_id, user_id, code, period) values (p_household, p_user, p_code, coalesce(p_period, ''))
  on conflict do nothing;
  if not found then return; end if;
  perform _add_stars(p_household, p_user, p_stars, 'medal', 'medal', null);
  select gender, display_name into g, who from profiles where id = p_user;
  select role = 'child' into child from household_members where household_id = p_household and user_id = p_user;
  nm := medal_name(p_code, g, coalesce(child, false), _team(p_household));
  perform _log(p_household, p_user, 'medal', 'medal', null, jsonb_build_object('code', p_code, 'name', nm), p_stars);
  perform _push(array[p_user], '🏅 Новая медаль!', nm || ' · +' || p_stars || ' ⭐', jsonb_build_object('type', 'medal'));
  if p_code = 'week_hero' then
    select array_agg(user_id) into others from household_members where household_id = p_household and user_id <> p_user;
    perform _push(others, nm || ': ' || coalesce(who, ''), 'Больше всех звёзд за прошлую неделю. Поздравь! 🎉',
                  jsonb_build_object('type', 'medal'));
  end if;
end $$;
revoke execute on function _award(uuid, uuid, text, text, int) from public, anon, authenticated;

create or replace function check_medals(p_household uuid)
returns table (code text, period text, name text) language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid(); tz text; m record; n int; wk timestamptz; wstart timestamptz; wend timestamptz;
  top int; per text;
begin
  if not is_member(p_household) then raise exception 'forbidden'; end if;
  select timezone into tz from households where id = p_household;

  for m in select hm.user_id from household_members hm where hm.household_id = p_household loop
    select count(*) into n from activity a where a.household_id = p_household and a.actor_id = m.user_id and a.verb = 'task_done';
    if n >= 1 then perform _award(p_household, m.user_id, 'first_blood', '', 5); end if;
    if n >= 10 then perform _award(p_household, m.user_id, 'done_10', '', 10); end if;
    if n >= 50 then perform _award(p_household, m.user_id, 'done_50', '', 25); end if;
    if n >= 100 then perform _award(p_household, m.user_id, 'done_100', '', 50); end if;

    select count(distinct (a.created_at at time zone tz)::date) into n from activity a
    where a.household_id = p_household and a.actor_id = m.user_id and a.verb = 'task_done'
      and (a.created_at at time zone tz)::date > (now() at time zone tz)::date - 7;
    if n >= 7 then perform _award(p_household, m.user_id, 'streak_7', '', 15); end if;

    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'fast_reaction';
    if n >= 5 then perform _award(p_household, m.user_id, 'ninja_5', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'flag_claimed';
    if n >= 3 then perform _award(p_household, m.user_id, 'self_3', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'appliance_step';
    if n >= 10 then perform _award(p_household, m.user_id, 'laundry_10', '', 10); end if;
    select count(*) into n from star_ledger s where s.household_id = p_household and s.user_id = m.user_id and s.reason = 'task_done_for_other';
    if n >= 5 then perform _award(p_household, m.user_id, 'helper_5', '', 10); end if;
    select coalesce(sum(minutes), 0) into n from time_entries e where e.household_id = p_household and e.user_id = m.user_id;
    if n >= 600 then perform _award(p_household, m.user_id, 'hours_10', '', 15); end if;
    select coalesce(max(s), 0) into n from (select sum(minutes) s from time_entries e
      where e.household_id = p_household and e.user_id = m.user_id group by (e.created_at at time zone tz)::date) d;
    if n >= 180 then perform _award(p_household, m.user_id, 'marathon', '', 10); end if;
    select count(*) into n from praises p where p.household_id = p_household and p.to_user = m.user_id;
    if n >= 10 then perform _award(p_household, m.user_id, 'praised_10', '', 10); end if;
  end loop;

  -- «Муж недели»: больше всех звёзд за прошлую неделю (пн–вс по времени дома)
  wk := date_trunc('week', now() at time zone tz);
  wstart := (wk - interval '7 days') at time zone tz;
  wend := wk at time zone tz;
  per := to_char(wk - interval '7 days', 'IYYY-IW');
  select max(s) into top from (select sum(amount) s from star_ledger
    where household_id = p_household and created_at >= wstart and created_at < wend and reason <> 'medal'
    group by user_id) x;
  if coalesce(top, 0) > 0 then
    for m in select user_id from star_ledger
      where household_id = p_household and created_at >= wstart and created_at < wend and reason <> 'medal'
      group by user_id having sum(amount) = top loop
      perform _award(p_household, m.user_id, 'week_hero', per, 20);
    end loop;
  end if;

  return query
    select md.code, md.period, medal_name(md.code, p.gender, hm.role = 'child', _team(p_household))
    from medals md join profiles p on p.id = md.user_id
    join household_members hm on hm.household_id = md.household_id and hm.user_id = md.user_id
    where md.household_id = p_household and md.user_id = me and not md.seen
    order by md.awarded_at;
end $$;

-- «Вторая смена» — только для семьи
create or replace function evening_message(p_household uuid, p_day date default null, p_for uuid default null)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  tz text; tone text; d date; me uuid := coalesce(p_for, auth.uid());
  hi record; lo record; cnt int; gap int; lvl text; arr text[]; ph text;
begin
  if auth.uid() is not null and not is_member(p_household) then raise exception 'forbidden'; end if;
  if auth.uid() is not null then me := auth.uid(); end if;
  if _team(p_household) then return null; end if;   -- в команде просто цифры
  select timezone, coalesce(settings->>'evening_tone', 'soft') into tz, tone from households where id = p_household;
  d := coalesce(p_day, (now() at time zone tz)::date);
  select count(*) into cnt from _day_minutes(p_household, d);
  if cnt < 2 then return null; end if;
  select * into hi from _day_minutes(p_household, d) order by m desc limit 1;
  select * into lo from _day_minutes(p_household, d) order by m asc limit 1;
  gap := hi.m - lo.m;
  if gap < 60 or hi.m < lo.m * 1.5 then return null; end if;
  lvl := case when gap >= 180 or (gap >= 120 and hi.m >= greatest(lo.m, 1) * 5) then 'hard'
              when gap >= 120 then 'medium' else 'mild' end;

  if me = lo.user_id then
    arr := case
      when tone <> 'sharp' and hi.g = 'f' then array[
        '{hi} сегодня потратила на дом {hi_t}, ты — {lo_t}. Может, завтра возьмёшь часть на себя? 🙂',
        'Разница {gap}. Завтра отличный день, чтобы её сократить 💪',
        '{hi} сегодня отработала вторую смену. Завтра можно поделить её пополам 🤝']
      when tone <> 'sharp' then array[
        '{hi} сегодня потратил(а) на дом {hi_t}, ты — {lo_t}. Завтра поменяетесь? 🙂',
        'Разница {gap}. Завтра отличный день, чтобы её сократить 💪']
      when hi.g = 'f' and lvl = 'mild' then array[
        '{hi} сегодня отработала вторую смену: {hi_t} на дом. У тебя — {lo_t}. Завтра поменяетесь?',
        'Разница {gap}. Это не «помогать по дому» — это её работа, которую никто не оплачивает.',
        'Вторая смена — это когда после работы начинается ещё одна. Сегодня её отработала {hi}. Одна.']
      when hi.g = 'f' and lvl = 'medium' then array[
        'Пока {hi} {hi_t} была на кухне и с тряпкой, её бизнес стоял. Ты хочешь жену-предпринимателя или домработницу без зарплаты?',
        'Вторая смена: {hi} — {hi_t}, ты — {lo_t}. Кто будет оплачивать ей сверхурочные?',
        'Ты правда хочешь, чтобы {hi} развивалась? Тогда почему сегодня {gap} её жизни ушли на быт, а не на её дело?',
        'Женщины в среднем делают по дому в 2–3 раза больше. Сегодня вы подтвердили статистику. Гордиться нечем.']
      when hi.g = 'f' then array[
        '{hi_t} против {lo_t}. Это не партнёрство — это бесплатная прислуга с обручальным кольцом.',
        'Ещё пару таких дней — и {hi} похоронит свой бизнес на кухне. Лопату ей подал ты.',
        '{lo}, это уже не разница, это эксплуатация. Завтра — твоя смена, без вариантов.',
        'Сегодня {hi} отдала дому {hi_t}. Ты — {lo_t}. Мечты жены не должны умирать у плиты.',
        '{hi} строит бизнес, а ты строишь ей вторую смену. {gap} разницы. Серьёзно?']
      when lvl = 'hard' then array[
        '{hi_t} против {lo_t}. Это не партнёрство, а бесплатная прислуга. Завтра — твоя смена.',
        '{lo}, это уже не разница, это эксплуатация. Забирай завтра половину.']
      else array[
        '{hi} сегодня отработал(а) вторую смену: {hi_t}. У тебя — {lo_t}. Это перекос.',
        'Разница {gap}. Кто будет оплачивать {hi} сверхурочные?']
    end;
  elsif me = hi.user_id then
    arr := case when hi.g = 'f' then array[
        'Ты сегодня отработала вторую смену: {hi_t}. Это работа, и теперь её видно. Завтра пусть {lo} возьмёт часть на себя.',
        'Твои {hi_t} на дом сегодня — это не «само сделалось». Это твоё время, и оно стоит дорого.',
        '{hi_t} на дом. Ты не обязана тащить всё одна — цифры теперь на твоей стороне 💪']
      else array[
        'Ты сегодня отработал(а) вторую смену: {hi_t}. Это работа, и теперь её видно. Завтра пусть {lo} возьмёт часть на себя.',
        'Твои {hi_t} на дом сегодня — это не «само сделалось». Это твоё время.']
      end;
  else
    return null;
  end if;

  ph := arr[1 + abs(hashtext(d::text || me::text)) % cardinality(arr)];
  return replace(replace(replace(replace(replace(ph,
    '{hi_t}', _fmt_minutes(hi.m)), '{lo_t}', _fmt_minutes(lo.m)), '{gap}', _fmt_minutes(gap)),
    '{hi}', hi.nm), '{lo}', lo.nm);
end $$;

create or replace function run_evening_summary(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare h record; u record; line text; d date; msg text; n int := 0; total int;
begin
  for h in select id, timezone from households
    where (p_now at time zone timezone)::time between '21:00' and '21:14' loop
    d := (p_now at time zone h.timezone)::date;
    insert into evening_sent (household_id, day) values (h.id, d) on conflict do nothing;
    if not found then continue; end if;
    select string_agg(p.display_name || ' ' || _fmt_minutes(coalesce(t.m, 0)), ' · ' order by coalesce(t.m, 0) desc),
           sum(coalesce(t.m, 0))
      into line, total
    from household_members hm join profiles p on p.id = hm.user_id
    left join (select user_id, sum(minutes)::int m from time_entries
               where household_id = h.id and (created_at at time zone h.timezone)::date = d
               group by user_id) t on t.user_id = hm.user_id
    where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false;
    if coalesce(total, 0) = 0 then continue; end if;
    -- каждому своё: тому, кто меньше, — про вторую смену; тому, кто больше, — поддержка
    for u in select hm.user_id from household_members hm join profiles p on p.id = hm.user_id
             where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false loop
      msg := evening_message(h.id, d, u.user_id);
      perform _push(array[u.user_id], case when _team(h.id) then '🌙 Итоги дня: кто сколько сделал' else '🌙 Итоги дня: время на дом' end,
                    line || coalesce(E'\n' || msg, ''), jsonb_build_object('type', 'time'));
    end loop;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function run_evening_summary(timestamptz) from public, anon, authenticated;

create or replace function run_day_nudge(p_now timestamptz default now())
returns int language plpgsql security definer set search_path = public as $$
declare h record; u record; d date; n int := 0;
begin
  for h in select id, timezone from households
    where (p_now at time zone timezone)::time between '20:30' and '20:44' loop
    d := (p_now at time zone h.timezone)::date;
    insert into day_nudge_sent (household_id, day) values (h.id, d) on conflict do nothing;
    if not found then continue; end if;
    -- только тем, у кого за сегодня нет ни одной записи времени
    for u in select hm.user_id, p.gender from household_members hm join profiles p on p.id = hm.user_id
             where hm.household_id = h.id and hm.role <> 'guest' and coalesce(p.is_placeholder, false) = false
               and not exists (select 1 from time_entries e where e.household_id = h.id and e.user_id = hm.user_id
                               and (e.created_at at time zone h.timezone)::date = d) loop
      perform _push(array[u.user_id],
        case when _team(h.id) then '🎙 Что сегодня сделано?' else case u.gender when 'm' then '🎙 Что сегодня сделал по дому?' when 'f' then '🎙 Что сегодня сделала по дому?'
                      else '🎙 Что сегодня сделано по дому?' end end,
        'Расскажи голосом за 30 секунд — дела закроются сами, часы посчитаются. В 21:00 — итоги дня.',
        jsonb_build_object('type', 'day'));
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;
revoke execute on function run_day_nudge(timestamptz) from public, anon, authenticated;

notify pgrst, 'reload schema';
