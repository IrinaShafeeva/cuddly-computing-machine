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
