import { useMemo, useState } from 'react'
import { Alert, Pressable, ScrollView, View } from 'react-native'
import { router } from 'expo-router'
import * as Haptics from 'expo-haptics'
import { supabase } from '@/lib/supabase'
import { api } from '@/lib/api'
import { useSession } from '@/lib/session'
import { useHouseData } from '@/lib/useHouseData'
import { askMinutes, fmtMin, startOfToday } from '@/lib/time'
import { colors } from '@/lib/theme'
import { useMode } from '@/lib/mode'
import type { Occurrence } from '@/lib/types'
import { Body, Button, Chip, Input, Pixel, SectionTitle } from '@/components/ui'
import { VoiceDayButton, type DayItem, type VoiceDay } from '@/components/VoiceTask'

type Row = DayItem & { key: string }
let seq = 0
const key = () => `r${++seq}`

// Итоги дня: вечером рассказала, что сделала, — дела закрылись, время записалось
export default function DaySummary() {
  const { session, household, members } = useSession()
  const me = session?.user.id
  const d = useHouseData()
  const { v } = useMode()
  const [rows, setRows] = useState<Row[]>([])
  const [said, setSaid] = useState<string[]>([])
  const [text, setText] = useState('')
  const [parsing, setParsing] = useState(false)
  const [busy, setBusy] = useState(false)
  const [more, setMore] = useState(false)

  // дела, которые можно закрыть: на сегодня и просроченные + мои сегодняшние без времени
  const candidates = useMemo(() => {
    const end = startOfToday(); end.setDate(end.getDate() + 1)
    return d.occurrences.filter((o) =>
      ((o.status === 'open' || o.status === 'missed') && new Date(o.due_at) < end)
      || (o.status === 'done' && o.done_by === me && o.spent_minutes == null))
  }, [d.occurrences, me])
  const occ = useMemo(() => new Map(candidates.map((o) => [o.id, o])), [candidates])
  const name = (id: string) => members.find((m) => m.id === id)?.display_name ?? 'кто-то'
  const forFunction = candidates.map((o) => ({ id: o.id, title: o.task.title, who: name(o.assignee_id) }))

  const add = (r: VoiceDay) => {
    r = { transcript: r.transcript ?? '', items: Array.isArray(r.items) ? r.items : [] }   // старая функция — без items
    if (r.transcript) setSaid((s) => [...s, r.transcript])
    setRows((prev) => {
      const have = new Set(prev.map((x) => x.occurrence_id).filter(Boolean))
      const fresh = r.items.filter((it) => !it.occurrence_id || (occ.has(it.occurrence_id) && !have.has(it.occurrence_id)))
        .map((it) => {
          const o = it.occurrence_id ? occ.get(it.occurrence_id) : undefined
          return { ...it, key: key(), icon: o?.task.icon ?? it.icon, minutes: it.minutes ?? o?.task.est_minutes ?? null }
        })
      return [...prev, ...fresh]
    })
    if (!r.items.length) Alert.alert('Ничего не нашла', `Скажи, что ${v('делала', 'делал')} и сколько примерно времени ушло.`)
  }

  const parseText = async () => {
    if (!text.trim()) return
    setParsing(true)
    try {
      add(await api<VoiceDay>('task-parse', { household_id: household!.id, text: text.trim(), mode: 'day', tasks: forFunction }))
      setText('')
    } catch (e: any) {
      Alert.alert('Не получилось разобрать', e.message)
    } finally { setParsing(false) }
  }

  const editMinutes = async (r: Row) => {
    const o = r.occurrence_id ? occ.get(r.occurrence_id) : undefined
    const m = await askMinutes(r.title, r.minutes ?? o?.task.est_minutes)
    if (m == null && !r.occurrence_id) return
    setRows((p) => p.map((x) => (x.key === r.key ? { ...x, minutes: m } : x)))
  }

  const addTask = (o: Occurrence) => setRows((p) => [...p,
    { key: key(), occurrence_id: o.id, title: o.task.title, icon: o.task.icon, minutes: o.task.est_minutes ?? null }])

  const total = rows.reduce((s, r) => s + (r.minutes ?? 0), 0)
  const left = candidates.filter((o) => !rows.some((r) => r.occurrence_id === o.id))

  const commit = async () => {
    const noTime = rows.find((r) => !r.occurrence_id && !r.minutes)
    if (noTime) return Alert.alert('Сколько времени?', `Укажи время для «${noTime.title}» — или убери строчку.`)
    setBusy(true)
    const { data, error } = await supabase.rpc('close_day', {
      p_household: household!.id,
      p_items: rows.map((r) => (r.occurrence_id
        ? { occurrence_id: r.occurrence_id, minutes: r.minutes }
        : { title: r.title, icon: r.icon, minutes: r.minutes })),
    })
    setBusy(false)
    if (error) return Alert.alert('Не получилось', error.message)
    Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success)
    const res = data as { closed: number; logged: number; stars: number; skipped: string[] }
    const lines = [
      res.closed ? `✅ Закрыто дел: ${res.closed}` : null,
      res.logged ? `⏱ Записано без дела: ${res.logged}` : null,
      total ? `Всего: ${fmtMin(total)}` : null,
      res.stars ? `+${res.stars} ⭐` : null,
      res.skipped.length ? `\nНе закрылось:\n${res.skipped.join('\n')}\n(отметь их на карточке)` : null,
    ].filter(Boolean)
    await new Promise<void>((ok) => Alert.alert(v('Записала! 🎉', 'Записал! 🎉'), lines.join('\n'), [{ text: 'Ок', onPress: () => ok() }]))
    if (!(await suggestRoutine())) router.back()
  }

  // одно и то же без дела третий раз за неделю → «сделать постоянным?»
  const suggestRoutine = async (): Promise<boolean> => {
    const since = new Date(Date.now() - 7 * 86400_000).toISOString()
    const [{ data: ent }, { data: tasks }] = await Promise.all([
      supabase.from('time_entries').select('title, icon, minutes, created_at').eq('household_id', household!.id)
        .eq('user_id', me!).is('occurrence_id', null).gte('created_at', since),
      supabase.from('tasks').select('title').eq('household_id', household!.id).eq('status', 'active'),
    ])
    const existing = new Set((tasks ?? []).map((t) => t.title.trim().toLowerCase()))
    for (const r of rows.filter((x) => !x.occurrence_id)) {
      const t = r.title.trim().toLowerCase()
      if (existing.has(t)) continue
      const same = (ent ?? []).filter((e) => e.title.trim().toLowerCase() === t)
      const days = new Set(same.map((e) => new Date(e.created_at).toDateString()))
      if (days.size !== 3) continue
      const avg = Math.round(same.reduce((s, e) => s + e.minutes, 0) / same.length)
      const yes = await new Promise<boolean>((ok) => Alert.alert(`${r.icon ?? '🔁'} «${r.title}» — уже 3 раза за неделю`,
        'Сделать постоянным делом на каждый день? Тогда оно будет в списке, и можно будет давать его другим.',
        [{ text: 'Не надо', style: 'cancel', onPress: () => ok(false) }, { text: 'Да, каждый день', onPress: () => ok(true) }]))
      if (!yes) return false
      router.replace({ pathname: '/new-task', params: { title: r.title, icon: r.icon ?? '', est: String(avg), daily: '1' } })
      return true
    }
    return false
  }

  const label = (r: Row) => {
    const o = r.occurrence_id ? occ.get(r.occurrence_id) : undefined
    if (!o) return { t: `➕ время без дела · ⭐ за каждые 30 мин`, c: colors.yellow }
    if (o.status === 'done') return { t: '⏱ уже отмечено — добавить время', c: colors.dim }
    if (o.assignee_id !== me) return { t: `🤝 ${v('сделала', 'сделал')} за: ${name(o.assignee_id)} · больше ⭐`, c: colors.gold }
    return { t: o.status === 'missed' ? '✅ закрыть (просрочено)' : '✅ закрыть дело', c: colors.green }
  }

  return (
    <ScrollView style={{ backgroundColor: colors.bg }} contentContainerStyle={{ padding: 16, paddingBottom: 60 }}
      keyboardShouldPersistTaps="handled">
      <Body color={colors.dim} style={{ marginBottom: 12 }}>
        Расскажи, что {v('сделала', 'сделал')} за день и сколько примерно ушло времени. Дела закроются сами, часы посчитаются.
        Ничего не сохранится, пока не нажмёшь кнопку внизу.
      </Body>
      <VoiceDayButton tasks={forFunction} label={rows.length ? 'ДОБАВИТЬ ЕЩЁ ГОЛОСОМ' : 'РАССКАЖИ ГОЛОСОМ'} onParsed={add} />

      <View style={{ marginTop: 12 }}>
        <Input value={text} onChangeText={setText} multiline placeholder="Или напиши: готовка 1,5 ч, уборка час, игрушки 30 мин"
          style={{ minHeight: 60 }} />
        {!!text.trim() && <Button small variant="ghost" title="РАЗОБРАТЬ ТЕКСТ" onPress={parseText} loading={parsing} />}
      </View>

      {said.length > 0 && (
        <Body size={12} color={colors.dimmer} style={{ marginTop: 6 }}>«{said.join(' … ')}»</Body>
      )}

      {rows.length > 0 && <>
        <SectionTitle>ВОТ ЧТО Я ПОНЯЛА</SectionTitle>
        {rows.map((r) => {
          const l = label(r)
          return (
            <View key={r.key} style={{ flexDirection: 'row', alignItems: 'center', gap: 10, backgroundColor: colors.card,
              borderLeftWidth: 3, borderLeftColor: l.c, padding: 12, marginBottom: 8 }}>
              <Body size={22}>{r.icon ?? '•'}</Body>
              <View style={{ flex: 1 }}>
                <Body weight="medium" numberOfLines={2}>{r.title}</Body>
                <Body size={11} color={l.c} style={{ marginTop: 3 }}>{l.t}</Body>
              </View>
              <Pressable onPress={() => editMinutes(r)} hitSlop={6}
                style={{ borderWidth: 1, borderColor: r.minutes ? colors.green : colors.red, paddingHorizontal: 8, paddingVertical: 6 }}>
                <Body size={13} weight="bold" color={r.minutes ? colors.text : colors.red}>⏱ {r.minutes ? fmtMin(r.minutes) : '?'}</Body>
              </Pressable>
              <Pressable onPress={() => setRows((p) => p.filter((x) => x.key !== r.key))} hitSlop={10}>
                <Body size={18} color={colors.dim}>✕</Body>
              </Pressable>
            </View>
          )
        })}
        <Body size={12} color={colors.dim}>Нажми на время, чтобы поправить. ✕ — убрать строчку.</Body>
      </>}

      {left.length > 0 && <>
        <Pressable onPress={() => setMore(!more)}>
          <SectionTitle right={<Body size={12} color={colors.dim}>{more ? 'скрыть' : 'показать'}</Body>}>
            {rows.length ? 'ЕЩЁ ДЕЛА НА СЕГОДНЯ' : 'ДЕЛА НА СЕГОДНЯ'} · {left.length}
          </SectionTitle>
        </Pressable>
        {more && <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
          {left.map((o) => (
            <Chip key={o.id} label={`${o.task.icon ?? '•'} ${o.task.title}${o.assignee_id !== me ? ' · ' + name(o.assignee_id) : ''}`}
              onPress={() => addTask(o)} />
          ))}
        </View>}
      </>}

      {rows.length > 0 && (
        <Button title={`ЗАКРЫТЬ И ЗАПИСАТЬ${total ? ' · ' + fmtMin(total).toUpperCase() : ''}`} onPress={commit} loading={busy}
          style={{ marginTop: 20 }} />
      )}
      {rows.length === 0 && (
        <View style={{ marginTop: 18, padding: 12, borderWidth: 1, borderStyle: 'dashed', borderColor: colors.dimmer }}>
          <Pixel size={7} color={colors.dim}>КАК ГОВОРИТЬ</Pixel>
          <Body size={13} color={colors.dim} style={{ marginTop: 8 }}>
            «Полтора часа готовила ужин, час уборка, полчаса собирала игрушки, помыла посуду, погладила рубашки».{'\n\n'}
            Время можно не называть — возьму «примерно» из дела. Дела других — запишутся как «{v('сделала', 'сделал')} за них».
            То, чего не было в списке, — просто запишется время.
          </Body>
        </View>
      )}
    </ScrollView>
  )
}
