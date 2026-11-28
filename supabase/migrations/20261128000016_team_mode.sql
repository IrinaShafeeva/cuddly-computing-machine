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
