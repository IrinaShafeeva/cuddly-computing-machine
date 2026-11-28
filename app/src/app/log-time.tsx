import { useState } from 'react'
import { Alert, ScrollView, View } from 'react-native'
import { router } from 'expo-router'
import * as Haptics from 'expo-haptics'
import { supabase } from '@/lib/supabase'
import { useSession } from '@/lib/session'
import { fmtMin, MINUTE_CHIPS } from '@/lib/time'
import { colors } from '@/lib/theme'
import { useMode } from '@/lib/mode'
import { Body, Button, Chip, Input, SectionTitle } from '@/components/ui'

const WHAT = [
  ['🍳', 'Готовка'], ['🧹', 'Уборка'], ['🍽', 'Посуда'], ['🧺', 'Стирка'], ['🛒', 'Покупки'],
  ['👶', 'Дети'], ['📋', 'Организация: звонки, записи, оплаты'], ['🚗', 'Отвезти / забрать'], ['🐕', 'Питомцы'],
] as const
const TEAM_WHAT = [
  ['📞', 'Звонки и переписка'], ['📋', 'Организация: встречи, записи, оплаты'], ['🧹', 'Уборка'], ['🛒', 'Закупка'],
  ['📦', 'Доставка / забрать'], ['📄', 'Документы'], ['☕', 'Кухня и кофе'], ['🔧', 'Починить / настроить'], ['🤝', 'Помощь коллеге'],
] as const

// Записать время без дела: «готовила 2 часа»
export default function LogTime() {
  const { household } = useSession()
  const { team, v } = useMode()
  const what = team ? TEAM_WHAT : WHAT
  const [icon, setIcon] = useState<string | null>(null)
  const [title, setTitle] = useState('')
  const [min, setMin] = useState<number | null>(null)
  const [custom, setCustom] = useState('')
  const [busy, setBusy] = useState(false)
  const minutes = min ?? (parseInt(custom, 10) || 0)

  const save = async () => {
    if (!title.trim()) return Alert.alert(`Что ${v('делала', 'делал')}?`, 'Выбери или напиши')
    if (minutes < 1) return Alert.alert('Сколько времени?')
    setBusy(true)
    const { error } = await supabase.rpc('log_time', { p_household: household!.id, p_minutes: minutes, p_title: title.trim(), p_icon: icon })
    setBusy(false)
    if (error) return Alert.alert('Не получилось', error.message)
    Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success)
    router.back()
  }

  return (
    <ScrollView style={{ backgroundColor: colors.bg }} contentContainerStyle={{ padding: 16, paddingBottom: 60 }}
      keyboardShouldPersistTaps="handled">
      <SectionTitle>ЧТО {v('ДЕЛАЛА', 'ДЕЛАЛ')}</SectionTitle>
      <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
        {what.map(([e, t]) => (
          <Chip key={t} label={`${e} ${t}`} active={title === t} onPress={() => { setIcon(e); setTitle(t) }} />
        ))}
      </View>
      <Input value={title} onChangeText={(v) => { setTitle(v); if (!what.some(([, x]) => x === v)) setIcon('⏱') }}
        placeholder={team ? 'Своё: разбирал(а) склад' : 'Своё: разбирала шкаф с зимними вещами'} />

      <SectionTitle>СКОЛЬКО ВРЕМЕНИ</SectionTitle>
      <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
        {[...MINUTE_CHIPS, 240, 300].map((m) => (
          <Chip key={m} label={fmtMin(m)} active={min === m} onPress={() => { setMin(m); setCustom('') }} />
        ))}
      </View>
      <Input value={custom} onChangeText={(v) => { setCustom(v.replace(/\D/g, '')); setMin(null) }}
        keyboardType="number-pad" placeholder="Или минут: 45" />

      <Button title={minutes ? `ЗАПИСАТЬ · ${fmtMin(minutes)}` : 'ЗАПИСАТЬ'} onPress={save} loading={busy} style={{ marginTop: 12 }} />
      <Body size={12} color={colors.dim} style={{ marginTop: 8 }}>Запишется на сегодня. Видно {team ? 'всей команде' : 'всей семье'} — в итогах дня. ⭐ за каждые 30 минут.</Body>
    </ScrollView>
  )
}
