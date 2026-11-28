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
