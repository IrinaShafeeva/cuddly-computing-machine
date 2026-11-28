import { useState } from 'react'
import { Alert, KeyboardAvoidingView, Platform, Modal, Pressable, RefreshControl, ScrollView, StyleSheet, View } from 'react-native'
import { SafeAreaView } from 'react-native-safe-area-context'
import { router } from 'expo-router'
import * as Haptics from 'expo-haptics'
import { useSession } from '@/lib/session'
import { useHouseData } from '@/lib/useHouseData'
import { applianceHeat, flagHeat, heatRank, occurrenceHeat } from '@/lib/heat'
import { colors } from '@/lib/theme'
import { ApplianceTile, FlagCard, OccurrenceCard, ReviewCard } from '@/components/cards'
import { Body, Button, Chip, Empty, Input, Pixel, SectionTitle } from '@/components/ui'
import { supabase } from '@/lib/supabase'
import { fmtMin } from '@/lib/time'
import { medalDef, medalHint, weekHeroName } from '@/lib/medals'
import { useMode } from '@/lib/mode'

const PRIZES = ['🍕 Пицца-вечер', '🎬 Кино дома', '🍦 Мороженое всем', '🛌 Лентяйский день', '💆 Массаж от семьи']
const TEAM_PRIZES = ['🍕 Пицца в пятницу', '🍰 Торт для всех', '🎳 Командный выход', '🏖 Уйти пораньше в пятницу', '☕ Кофе за счёт лидера']

export default function Home() {
  const { session, household, members } = useSession()
  const me = session?.user.id
  const { team, t, v } = useMode()
  const adult = members.find((m) => m.id === me)?.role === 'adult'
  const [goalEdit, setGoalEdit] = useState(false)
  const d = useHouseData()
  const [menu, setMenu] = useState(false)

  const open = d.occurrences.filter((o) => o.status !== 'done')
  const byHeat = <T,>(list: T[], heat: (x: T) => keyof typeof heatRank) =>
    [...list].sort((a, b) => heatRank[heat(a)] - heatRank[heat(b)])

  const mine = byHeat(open.filter((o) => o.assignee_id === me), (o) => occurrenceHeat(o, d.now))
  const others = byHeat(open.filter((o) => o.assignee_id !== me), (o) => occurrenceHeat(o, d.now))
  const doneToday = d.occurrences.filter((o) => o.status === 'done')
  const flags = byHeat(d.flags.filter((f) => f.status === 'open'), (f) => flagHeat(f, d.now))
  const appliances = byHeat(d.appliances, (a) => applianceHeat(a, d.now))

  const burning =
    open.filter((o) => ['red', 'fire'].includes(occurrenceHeat(o, d.now))).length +
    flags.filter((f) => ['red', 'fire'].includes(flagHeat(f, d.now))).length +
    d.appliances.filter((a) => ['red', 'fire'].includes(applianceHeat(a, d.now))).length

  const familyWeek = Object.values(d.weekStars).reduce((a, b) => a + b, 0)
  const pct = d.goal ? Math.min(100, Math.round((familyWeek / d.goal.stars) * 100)) : 0

  const timePeople = members.filter((m) => m.role !== 'guest' && !m.is_placeholder)
    .map((m) => ({ m, v: d.minToday[m.id] ?? 0 })).sort((a, b) => b.v - a.v)
  const timeMax = Math.max(1, ...timePeople.map((x) => x.v))
  const lastHero = [...d.medals].reverse().find((x) => x.code === 'week_hero')
  const weekHero = lastHero && Date.now() - new Date(lastHero.awarded_at).getTime() < 8 * 86400_000
    ? members.find((m) => m.id === lastHero.user_id) : undefined
  // показанные в этот раз — чтобы салют не повторялся, пока сервер не узнал, что видела
  const [dismissed, setDismissed] = useState<string[]>([])
  const fresh = d.newMedals.filter((m) => !dismissed.includes(m.code + m.period))
  const celebrate = fresh.length > 0

    const go = (path: '/new-task' | '/new-flag' | '/new-appliance' | '/log-time' | '/day') => { setMenu(false); router.push(path) }

  return (
    <SafeAreaView style={{ flex: 1, backgroundColor: colors.bg }} edges={['top']}>
      <ScrollView contentContainerStyle={{ padding: 16, paddingBottom: 110 }}
        refreshControl={<RefreshControl refreshing={false} onRefresh={d.reload} tintColor={colors.green} />}>
        <View style={s.header}>
          <Pixel size={18} color="#fff" glow style={{ textShadowColor: colors.green }}>ПИНОК</Pixel>
          <Pixel size={11} color={colors.gold}>⭐ {d.stars[me ?? ''] ?? 0}</Pixel>
        </View>
        <Body size={13} color={colors.dim} style={{ marginTop: 4 }}>{household?.name}</Body>

        {/* Статус дома: считается сам — горит, если что-то просрочено */}
        <Pressable onPress={() => Alert.alert(burning ? '🔥 Что-то горит' : t('🟢 Дом в порядке', '🟢 Всё в порядке'),
          'Это считается само. Зелёный — ничего не просрочено: дела в срок, флаги взяты, ' + t('стирка не залежалась.', 'техника не простаивает.') + '\n\n'
          + 'Если дело просрочено или прибор ждёт слишком долго — загорится 🔥 и число: сколько всего горит. Карточки, которые горят, — красные.')}
          style={[s.status, { borderColor: burning ? colors.red : colors.green }]}>
          <Pixel size={9} color={burning ? colors.red : colors.green} glow>
            {burning ? `🔥 ГОРИТ: ${burning}` : t('🟢 ДОМ В ПОРЯДКЕ', '🟢 ВСЁ В ПОРЯДКЕ')}
          </Pixel>
          <Body size={11} color={colors.dim} style={{ marginTop: 6 }}>
            {burning ? 'просрочено — нажми, чтобы понять' : 'ничего не просрочено · что это?'}
          </Body>
        </Pressable>

        {/* Цель недели: семья копит звёзды на общую награду. Ставит взрослый */}
        {d.goal ? (
          <Pressable disabled={!adult} onPress={() => setGoalEdit(true)}>
            <Pixel size={7} color={pct >= 100 ? colors.gold : colors.dim} style={{ textAlign: 'center', marginTop: 16, letterSpacing: 2 }}>
              {pct >= 100 ? `🎉 ЦЕЛЬ ВЗЯТА! → ${d.goal.prize.toUpperCase()}` : `ЦЕЛЬ НЕДЕЛИ · ${familyWeek}/${d.goal.stars} ⭐ → ${d.goal.prize.toUpperCase()}`}
            </Pixel>
            <View style={s.xpOuter}>
              <View style={[s.xpInner, { width: `${Math.max(pct, 2)}%` }]} />
              <Pixel size={8} color="#fff" style={s.xpPct}>{pct}%</Pixel>
            </View>
            <Body size={11} color={colors.dimmer} style={{ textAlign: 'center', marginTop: 4 }}>
              звёзды {t('всей семьи', 'всей команды')} за 7 дней{adult ? ' · нажми, чтобы поменять' : ''}
            </Body>
          </Pressable>
        ) : adult ? (
          <Pressable onPress={() => setGoalEdit(true)}
            style={{ borderWidth: 1, borderStyle: 'dashed', borderColor: colors.dimmer, padding: 12, marginTop: 16 }}>
            <Body weight="medium">🎯 Поставить цель недели</Body>
            <Body size={12} color={colors.dim} style={{ marginTop: 4 }}>
              {t('Вся семья копит звёзды за дела — и вместе получает награду: пицца, кино, что придумаешь.', 'Вся команда копит звёзды за дела — и вместе получает награду: пицца, торт, что придумаете.')}
            </Body>
          </Pressable>
        ) : null}

        {/* Итоги дня голосом: вечером рассказала — дела закрылись, время записалось */}
        <Pressable onPress={() => router.push('/day')} style={[s.timeCard, { flexDirection: 'row', alignItems: 'center', gap: 12,
          borderColor: new Date().getHours() >= 18 ? colors.green : colors.border }]}>
          <Body size={26}>🎙</Body>
          <View style={{ flex: 1 }}>
            <Pixel size={8} color={colors.green}>ИТОГИ ДНЯ</Pixel>
            <Body size={13} color={colors.dim} style={{ marginTop: 4 }}>
              Расскажи, что {v('сделала', 'сделал')} и сколько ушло, — дела закроются сами
            </Body>
          </View>
        </Pressable>

        {/* Время на дом сегодня — невидимый труд в часах */}
        <Pressable onPress={() => router.push('/time')} style={s.timeCard}>
          <View style={{ flexDirection: 'row', justifyContent: 'space-between' }}>
            <Pixel size={8} color={colors.green}>{t('⏱ ВРЕМЯ НА ДОМ · СЕГОДНЯ', '⏱ ВРЕМЯ НА ДЕЛА · СЕГОДНЯ')}</Pixel>
            <Body size={12} color={colors.dim}>подробнее →</Body>
          </View>
          {timePeople.map(({ m, v }) => (
            <View key={m.id} style={{ flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 10 }}>
              <Body size={13} weight="medium" style={{ width: 70 }} numberOfLines={1}>{m.display_name}</Body>
              <View style={{ flex: 1, height: 8, backgroundColor: colors.card2 }}>
                <View style={{ width: `${Math.max(v ? 3 : 0, (v / timeMax) * 100)}%`, height: 8, backgroundColor: m.color }} />
              </View>
              <Body size={13} weight="bold" style={{ width: 78, textAlign: 'right' }}>{v ? fmtMin(v) : '—'}</Body>
            </View>
          ))}
          {d.shift && (
            <Body size={13} weight="medium" color={d.settings.evening_tone === 'sharp' ? colors.red : colors.yellow} style={{ marginTop: 10 }}>
              🔥 {d.shift}
            </Body>
          )}
          {weekHero && (
            <Body size={12} color={colors.gold} style={{ marginTop: 10 }}>
              👑 {weekHeroName(weekHero, team)} прошлой недели — {weekHero.display_name}
            </Body>
          )}
        </Pressable>

        {d.reviews.length > 0 && <>
          <SectionTitle>👀 НА ПРОВЕРКУ · {d.reviews.length}</SectionTitle>
          {d.reviews.map((o) => <ReviewCard key={o.id} o={o} onDone={d.reload} />)}
        </>}

        <SectionTitle>ПРИБОРЫ</SectionTitle>
        {appliances.length
          ? <View style={{ flexDirection: 'row', flexWrap: 'wrap', gap: 8 }}>
              {appliances.map((a) => <ApplianceTile key={a.id} a={a} now={d.now} onChanged={d.reload} />)}
            </View>
          : <Empty icon="🧺" text="Добавь стиралку через «+»" />}

        <SectionTitle>ФЛАГИ · КТО ВОЗЬМЁТ?</SectionTitle>
        {flags.length
          ? flags.map((f) => <FlagCard key={f.id} f={f} now={d.now} />)
          : <Empty icon="🏳️" text="Никто ничего не просит. Подозрительно." />}

        {d.drafts.length > 0 && (
          <Pressable onPress={() => router.push('/tasks')}
            style={{ borderWidth: 1, borderStyle: 'dashed', borderColor: colors.dimmer, padding: 12, marginTop: 16 }}>
            <Body color={colors.dim}>📝 Черновиков: {d.drafts.length} — разбери, когда будет минутка →</Body>
          </Pressable>
        )}

        <SectionTitle>МОИ ДЕЛА</SectionTitle>
        {mine.length
          ? mine.map((o) => <OccurrenceCard key={o.id} o={o} now={d.now} />)
          : <Empty icon="😎" text="У тебя всё сделано" />}

        {others.length > 0 && <>
          <SectionTitle>{t('ДЕЛА СЕМЬИ', 'ДЕЛА КОМАНДЫ')} · МОЖНО ПНУТЬ</SectionTitle>
          {others.map((o) => <OccurrenceCard key={o.id} o={o} now={d.now} />)}
        </>}

        {doneToday.length > 0 && <>
          <SectionTitle>СДЕЛАНО СЕГОДНЯ</SectionTitle>
          {doneToday.map((o) => <OccurrenceCard key={o.id} o={o} now={d.now} />)}
        </>}
      </ScrollView>

      {/* Центральная «+» */}
      <Pressable style={s.fab} onPress={() => { Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium); setMenu(true) }}>
        <Pixel size={22} color="#000">+</Pixel>
      </Pressable>

      <Modal transparent visible={menu} animationType="fade" onRequestClose={() => setMenu(false)}>
        <Pressable style={s.backdrop} onPress={() => setMenu(false)}>
          <View style={s.sheet}>
            {([
              ['✅', 'ДЕЛО', 'кому-то конкретному, с пинками', '/new-task'],
              ['🚩', 'ФЛАГ', 'кто возьмёт? / нужно к сроку', '/new-flag'],
              ['🎙', 'ИТОГИ ДНЯ', `расскажи, что ${v('сделала', 'сделал')}, — дела закроются сами`, '/day'],
              ['⏱', 'ВРЕМЯ', t('записать одно: готовка, уборка — сколько ушло', 'записать одно: звонки, уборка — сколько ушло'), '/log-time'],
              ['🧺', 'ПРИБОР', t('стиралка, посудомойка…', 'посудомойка, кофемашина…'), '/new-appliance'],
            ] as const).map(([e, t, sub, path]) => (
              <Pressable key={path} style={s.sheetRow} onPress={() => go(path)}>
                <Body size={26}>{e}</Body>
                <View>
                  <Pixel size={11} color={colors.green}>{t}</Pixel>
                  <Body size={13} color={colors.dim} style={{ marginTop: 4 }}>{sub}</Body>
                </View>
              </Pressable>
            ))}
          </View>
        </Pressable>
      </Modal>

      {/* Салют: новая медаль! */}
      <Modal transparent visible={celebrate} animationType="fade" onRequestClose={() => setDismissed([...dismissed, ...fresh.map((m) => m.code + m.period)])}>
        <Pressable style={[s.backdrop, { justifyContent: 'center', padding: 24 }]} onPress={async () => {
          setDismissed([...dismissed, ...fresh.map((m) => m.code + m.period)])
          await supabase.rpc('medals_seen', { p_household: household!.id })
        }}>
          <View style={{ backgroundColor: colors.card, borderWidth: 2, borderColor: colors.gold, padding: 24, alignItems: 'center' }}>
            <Pixel size={10} color={colors.gold} glow>🎉 НОВАЯ МЕДАЛЬ!</Pixel>
            {fresh.map((m) => {
              const def = medalDef(m.code)
              return (
                <View key={m.code + m.period} style={{ alignItems: 'center', marginTop: 18 }}>
                  <Body size={56}>{m.name.split(' ')[0]}</Body>
                  <Body size={18} weight="bold" style={{ marginTop: 6, textAlign: 'center' }}>{m.name.split(' ').slice(1).join(' ')}</Body>
                  {def && <Body size={13} color={colors.dim} style={{ marginTop: 4, textAlign: 'center' }}>{medalHint(def, team)}</Body>}
                </View>
              )
            })}
            <Body size={12} color={colors.dimmer} style={{ marginTop: 20 }}>нажми, чтобы продолжить</Body>
          </View>
        </Pressable>
      </Modal>

      {goalEdit && <GoalSheet team={team} goal={d.goal} settings={d.settings} householdId={household!.id}
        onClose={(changed) => { setGoalEdit(false); if (changed) d.reload() }} />}
    </SafeAreaView>
  )
}

// Цель недели: сколько звёзд и какая награда. Хранится в настройках семьи
function GoalSheet({ team, goal, settings, householdId, onClose }: {
  team: boolean
  goal: { stars: number; prize: string } | null; settings: Record<string, any>; householdId: string
  onClose: (changed: boolean) => void
}) {
  const [stars, setStars] = useState(String(goal?.stars ?? 150))
  const prizes = team ? TEAM_PRIZES : PRIZES
  const [prize, setPrize] = useState(goal?.prize ?? prizes[0])
  const [busy, setBusy] = useState(false)
  const save = async (value: { stars: number; prize: string } | null) => {
    setBusy(true)
    const { error } = await supabase.from('households').update({ settings: { ...settings, weekly_goal: value } }).eq('id', householdId)
    setBusy(false)
    if (error) return Alert.alert('Не получилось', error.message)
    onClose(true)
  }
  const n = parseInt(stars, 10)
  return (
    <Modal transparent visible animationType="slide" onRequestClose={() => onClose(false)}>
      <KeyboardAvoidingView behavior={Platform.OS === 'ios' ? 'padding' : undefined} style={{ flex: 1 }}>
        <Pressable style={s.backdrop} onPress={() => onClose(false)}>
          <Pressable style={s.sheet} onPress={() => {}}>
            <Pixel size={11} color={colors.green}>🎯 ЦЕЛЬ НЕДЕЛИ</Pixel>
            <Body size={13} color={colors.dim} style={{ marginTop: 8 }}>
              За каждое дело — звёзды (3–5 ⭐). Набрали {team ? 'всей командой' : 'всей семьёй'} за 7 дней — награда. Для двоих 100–150 ⭐ — реально, но надо постараться.
            </Body>
            <SectionTitle>СКОЛЬКО ЗВЁЗД</SectionTitle>
            <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
              {[80, 150, 250, 400].map((v) => <Chip key={v} label={`${v} ⭐`} active={n === v} onPress={() => setStars(String(v))} />)}
            </View>
            <Input value={stars} onChangeText={setStars} keyboardType="number-pad" placeholder="150" />
            <SectionTitle>НАГРАДА</SectionTitle>
            <View style={{ flexDirection: 'row', flexWrap: 'wrap' }}>
              {prizes.map((p) => <Chip key={p} label={p} active={prize === p} onPress={() => setPrize(p)} />)}
            </View>
            <Input value={prize} onChangeText={setPrize} placeholder="Своё: поход в аквапарк" />
            <Button title="СОХРАНИТЬ" loading={busy} style={{ marginTop: 16 }}
              onPress={() => (n > 0 && prize.trim() ? save({ stars: n, prize: prize.trim() }) : Alert.alert('Сколько звёзд и какая награда?'))} />
            {goal && <Button variant="ghost" title="УБРАТЬ ЦЕЛЬ" style={{ marginTop: 10 }} onPress={() => save(null)} />}
          </Pressable>
        </Pressable>
      </KeyboardAvoidingView>
    </Modal>
  )
}

const s = StyleSheet.create({
  header: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginTop: 8 },
  status: { borderWidth: 2, padding: 12, alignItems: 'center', marginTop: 16 },
  xpOuter: { borderWidth: 2, borderColor: colors.green, backgroundColor: colors.greenDark, height: 28, padding: 3, marginTop: 8, justifyContent: 'center' },
  xpInner: { height: '100%', backgroundColor: colors.green },
  xpPct: { position: 'absolute', right: 10 },
  timeCard: { borderWidth: 1, borderColor: colors.border, backgroundColor: colors.card, padding: 12, marginTop: 16 },
  fab: {
    position: 'absolute', bottom: 20, alignSelf: 'center', width: 62, height: 62, backgroundColor: colors.green,
    alignItems: 'center', justifyContent: 'center', borderWidth: 3, borderColor: '#000',
    shadowColor: colors.green, shadowOpacity: 0.7, shadowRadius: 14, shadowOffset: { width: 0, height: 0 }, elevation: 8,
  },
  backdrop: { flex: 1, backgroundColor: 'rgba(0,0,0,0.7)', justifyContent: 'flex-end' },
  sheet: { backgroundColor: colors.card, borderTopWidth: 2, borderColor: colors.green, padding: 16, paddingBottom: 40 },
  sheetRow: { flexDirection: 'row', alignItems: 'center', gap: 16, paddingVertical: 14, borderBottomWidth: 1, borderColor: colors.border },
})
