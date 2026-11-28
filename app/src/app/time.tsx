import { useState } from 'react'
import { Alert, Pressable, RefreshControl, ScrollView, View } from 'react-native'
import { router } from 'expo-router'
import { supabase } from '@/lib/supabase'
import { useSession } from '@/lib/session'
import { useHouseData } from '@/lib/useHouseData'
import { ago } from '@/lib/heat'
import { fmtMin, startOfToday } from '@/lib/time'
import { colors } from '@/lib/theme'
import { useMode } from '@/lib/mode'
import { Avatar, Body, Button, Chip, Pixel, SectionTitle } from '@/components/ui'

// Время на дом: кто сколько часов сегодня / за неделю. Невидимый труд — в цифрах
export default function TimeScreen() {
  const { session, household, members, member } = useSession()
  const me = session?.user.id
  const d = useHouseData()
  const { team } = useMode()
  const [range, setRange] = useState<'day' | 'week'>('day')
  const people = members.filter((m) => m.role !== 'guest' && !m.is_placeholder)
  const mins = range === 'day' ? d.minToday : d.minWeek
  const rows = people.map((m) => ({ m, v: mins[m.id] ?? 0 })).sort((a, b) => b.v - a.v)
  const max = Math.max(1, ...rows.map((r) => r.v))
  const total = rows.reduce((a, r) => a + r.v, 0)
  const gap = rows.length > 1 ? rows[0].v - rows[rows.length - 1].v : 0
  const today = startOfToday()
  const list = d.timeWeek.filter((e) => range === 'week' || new Date(e.created_at) >= today)

  const adult = member(me)?.role === 'adult'
  const tone = d.settings.evening_tone === 'sharp' ? 'sharp' : 'soft'
  const setTone = async (t: 'soft' | 'sharp') => {
    const { error } = await supabase.from('households').update({ settings: { ...d.settings, evening_tone: t } }).eq('id', household!.id)
    if (error) Alert.alert('Не получилось', error.message); else d.reload()
  }

  const remove = (id: string, title: string) => Alert.alert('Убрать запись?', title, [
    { text: 'Отмена', style: 'cancel' },
    { text: 'Убрать', style: 'destructive', onPress: async () => {
      const { error } = await supabase.rpc('delete_time_entry', { p_id: id })
      if (error) Alert.alert('Не получилось', error.message); else d.reload()
    } },
  ])

  return (
    <ScrollView style={{ backgroundColor: colors.bg }} contentContainerStyle={{ padding: 16, paddingBottom: 60 }}
      refreshControl={<RefreshControl refreshing={false} onRefresh={d.reload} tintColor={colors.green} />}>
      <View style={{ flexDirection: 'row' }}>
        <Chip label="Сегодня" active={range === 'day'} onPress={() => setRange('day')} />
        <Chip label="С понедельника" active={range === 'week'} onPress={() => setRange('week')} />
      </View>

      <SectionTitle>{team ? 'КТО СКОЛЬКО НА ДЕЛА' : 'КТО СКОЛЬКО НА ДОМ'}</SectionTitle>
      {rows.map(({ m, v }) => (
        <View key={m.id} style={{ marginBottom: 14 }}>
          <View style={{ flexDirection: 'row', alignItems: 'center', gap: 10 }}>
            <Avatar name={m.display_name} color={m.color} />
            <Body weight="bold" style={{ flex: 1 }}>{m.display_name}{m.id === me ? ' (я)' : ''}</Body>
            <Pixel size={11} color={m.color}>{fmtMin(v)}</Pixel>
          </View>
          <View style={{ height: 10, backgroundColor: colors.card2, marginTop: 8 }}>
            <View style={{ width: `${Math.max(v ? 3 : 0, (v / max) * 100)}%`, height: 10, backgroundColor: m.color }} />
          </View>
          {total > 0 && <Body size={11} color={colors.dim} style={{ marginTop: 4 }}>{Math.round((v / total) * 100)}% всего времени</Body>}
        </View>
      ))}
      {d.shift && range === 'day' && (
        <View style={{ borderWidth: 2, borderColor: tone === 'sharp' ? colors.red : colors.yellow, padding: 12, marginTop: 4 }}>
          <Pixel size={8} color={tone === 'sharp' ? colors.red : colors.yellow}>🔥 ВТОРАЯ СМЕНА · РАЗНИЦА {fmtMin(gap).toUpperCase()}</Pixel>
          <Body size={14} weight="medium" style={{ marginTop: 8 }}>{d.shift}</Body>
        </View>
      )}
      {!d.shift && gap >= 60 && (
        <Body size={13} color={colors.dim} style={{ marginTop: 4 }}>Разница — {fmtMin(gap)}</Body>
      )}
      {adult && !team && <>
        <Body size={12} color={colors.dim} style={{ marginTop: 14, marginBottom: 4 }}>Как говорить про перекос (в 21:00 и здесь):</Body>
        <View style={{ flexDirection: 'row' }}>
          <Chip label="🙂 Мягко" active={tone !== 'sharp'} onPress={() => setTone('soft')} />
          <Chip label="🔥 Жёстко" active={tone === 'sharp'} onPress={() => setTone('sharp')} />
        </View>
      </>}
      {total === 0 && <Body color={colors.dim}>Пока ничего. Отметь сделанное дело или запиши время кнопкой ниже.</Body>}

      <Button title="🎙 ИТОГИ ДНЯ ГОЛОСОМ" onPress={() => router.push('/day')} style={{ marginTop: 18 }} />
      <Button variant="ghost" title="⏱ ЗАПИСАТЬ ВРЕМЯ" onPress={() => router.push('/log-time')} style={{ marginTop: 10 }} />
      <Body size={12} color={colors.dim} style={{ marginTop: 6 }}>
        {team ? 'Звонки, уборка, закупки, документы — всё, на что ушло время, даже если дела не было. В 21:00 придут итоги дня.'
          : 'Готовка, уборка, звонки врачу, сборы в школу — всё, на что ушло время, даже если дела не было. В 21:00 придут итоги дня.'}
      </Body>

      <SectionTitle>ЗАПИСИ</SectionTitle>
      {list.map((e) => {
        const m = member(e.user_id)
        const mineRow = e.user_id === me
        return (
          <Pressable key={e.id} disabled={!mineRow} onLongPress={() => remove(e.id, e.title)}
            style={{ flexDirection: 'row', alignItems: 'center', gap: 8, paddingVertical: 9, borderBottomWidth: 1, borderColor: colors.border }}>
            <Body size={18}>{e.icon ?? (e.occurrence_id ? '✅' : '⏱')}</Body>
            <View style={{ flex: 1 }}>
              <Body size={14}>{e.title}</Body>
              <Body size={11} color={colors.dimmer}>
                <Body size={11} color={m?.color ?? colors.dim}>{m?.display_name ?? ''}</Body> · {ago(e.created_at, d.now)}
              </Body>
            </View>
            <Body weight="bold">{fmtMin(e.minutes)}</Body>
          </Pressable>
        )
      })}
      {list.some((e) => e.user_id === me) && <Body size={11} color={colors.dimmer} style={{ marginTop: 6 }}>Свою запись можно убрать: подержи её пальцем.</Body>}
    </ScrollView>
  )
}
