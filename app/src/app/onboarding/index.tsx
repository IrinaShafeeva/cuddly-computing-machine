import { useState } from 'react'
import { Alert, Pressable, View } from 'react-native'
import { router } from 'expo-router'
import { supabase } from '@/lib/supabase'
import { useSession } from '@/lib/session'
import { colors } from '@/lib/theme'
import { Step } from '@/components/Step'
import { Body, Button, Input, SectionTitle } from '@/components/ui'

// Шаг 1: создать дом или войти по приглашению
export default function Start() {
  const { me, reload, signOut } = useSession()
  const [name, setName] = useState('')
  const [code, setCode] = useState('')
  const [busy, setBusy] = useState<'create' | 'join' | null>(null)
  const [mode, setMode] = useState<'family' | 'team'>('family')
  const team = mode === 'team'

  const create = async () => {
    if (!name.trim()) return Alert.alert(team ? 'Как назовём команду?' : 'Как назовём дом?')
    setBusy('create')
    const tz = Intl.DateTimeFormat().resolvedOptions().timeZone
    const { data, error } = await supabase.rpc('create_household', { p_name: name.trim(), p_timezone: tz })
    if (error) { setBusy(null); return Alert.alert('Ошибка', error.message) }
    const hhId = (Array.isArray(data) ? data[0] : data)?.id
    if (team && hhId) await supabase.rpc('set_household_mode', { p_household: hhId, p_mode: 'team' })
    await reload()
    setBusy(null)
    router.push('/onboarding/people')
  }

  // Личная ссылка — длинный токен; общий код дома — 8 символов
  const join = async () => {
    const c = code.trim().replace(/^.*invite\//, '')
    if (!c) return Alert.alert('Введи код приглашения')
    setBusy('join')
    const { error } = c.length > 12
      ? await supabase.rpc('accept_invite', { p_token: c })
      : await supabase.rpc('join_household', { p_code: c, p_role: 'adult' })
    setBusy(null)
    if (error) return Alert.alert('Не нашли', 'Проверь код приглашения')
    await reload()
    // По общему коду: если в доме есть «заготовки», спросим «Кто ты?», чтобы не появился двойник
    if (c.length <= 12) {
      const { data: hm } = await supabase.from('household_members').select('household_id').eq('user_id', me!.id).maybeSingle()
      const { count } = await supabase.from('household_members').select('profiles!inner(is_placeholder)', { count: 'exact', head: true })
        .eq('household_id', hm?.household_id ?? '').eq('profiles.is_placeholder', true)
      if (count) return router.replace('/onboarding/whoami')
    }
    router.replace('/onboarding/welcome')
  }

  return (
    <Step n={1} title={`ПРИВЕТ, ${me?.display_name?.toUpperCase() ?? ''}!`}
      subtitle="Пинок делает невидимую работу видимой. И помогает честно её разделить."
      footer={<Button variant="ghost" small title="ВЫЙТИ" onPress={signOut} style={{ borderColor: colors.dimmer }} />}>
      <SectionTitle>ДЛЯ КОГО ПИНОК?</SectionTitle>
      <View style={{ flexDirection: 'row', gap: 8, marginBottom: 14 }}>
        {(['family', 'team'] as const).map((m) => (
          <Pressable key={m} onPress={() => setMode(m)} style={{ flex: 1, padding: 14, borderWidth: 2, alignItems: 'center',
            borderColor: mode === m ? colors.green : colors.border, backgroundColor: mode === m ? colors.greenMid : colors.card }}>
            <Body size={30}>{m === 'team' ? '👥' : '👨‍👩‍👧'}</Body>
            <Body weight="bold" color={mode === m ? colors.green : colors.text} style={{ marginTop: 6 }}>{m === 'team' ? 'Команда' : 'Семья'}</Body>
            <Body size={11} color={colors.dim} style={{ marginTop: 4, textAlign: 'center' }}>
              {m === 'team' ? 'офис, соседи, проект — нейтрально' : 'дом, быт, с юмором и подколами'}
            </Body>
          </Pressable>
        ))}
      </View>
      <Input value={name} onChangeText={setName} placeholder={team ? 'Например: Офис на Ленина' : 'Например: Ивановы'} />
      <Button title={team ? 'СОЗДАТЬ КОМАНДУ' : 'СОЗДАТЬ ДОМ'} onPress={create} loading={busy === 'create'} />

      <SectionTitle>МЕНЯ ПРИГЛАСИЛИ</SectionTitle>
      <Body size={13} color={colors.dim} style={{ marginBottom: 10 }}>Вставь код или ссылку из приглашения</Body>
      <Input value={code} onChangeText={setCode} placeholder="код из сообщения" autoCapitalize="none" />
      <Button variant="ghost" title="ВОЙТИ ПО КОДУ" onPress={join} loading={busy === 'join'} />
    </Step>
  )
}
