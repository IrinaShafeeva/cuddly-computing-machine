// Медали: коды выдаёт сервер (check_medals), тут — как они выглядят
export type MedalDef = { code: string; icon: string; name: string; hint: string; team?: string; teamHint?: string }

export const MEDALS: MedalDef[] = [
  { code: 'week_hero', icon: '👑', name: 'Муж недели', hint: 'больше всех звёзд за неделю · +20 ⭐' },
  { code: 'first_blood', icon: '🩸', name: 'Первая кровь', hint: 'первое сделанное дело' },
  { code: 'done_10', icon: '💪', name: 'Разогрелся', hint: '10 дел' },
  { code: 'done_50', icon: '🦾', name: 'Машина', hint: '50 дел' },
  { code: 'done_100', icon: '🏆', name: 'Легенда быта', hint: '100 дел', team: 'Легенда' },
  { code: 'streak_7', icon: '🔥', name: 'Не бытовой инвалид', hint: '7 дней подряд хоть одно дело', team: 'Неделя без пропусков' },
  { code: 'ninja_5', icon: '⚡', name: 'Реакция ниндзя', hint: '5 раз сделал за 15 минут после пинка' },
  { code: 'self_3', icon: '🧠', name: 'Сам догадался', hint: 'взял 3 флага, никто не назначал' },
  { code: 'laundry_10', icon: '🧺', name: 'Повелитель стиралки', hint: '10 раз переключил прибор', team: 'Повелитель техники' },
  { code: 'helper_5', icon: '🤝', name: 'Подставил плечо', hint: '5 дел за других' },
  { code: 'hours_10', icon: '⏱', name: 'Невидимый герой', hint: '10 часов на дом', teamHint: '10 часов на дела' },
  { code: 'marathon', icon: '🏃', name: 'Марафонец быта', hint: '3 часа на дом за один день', team: 'Марафонец', teamHint: '3 часа на дела за один день' },
  { code: 'praised_10', icon: '😍', name: 'Любимчик', hint: '10 похвал ❤️' },
]

export const medalDef = (code: string) => MEDALS.find((m) => m.code === code)
export const medalTitle = (d: MedalDef, team: boolean) => (team ? d.team ?? d.name : d.name)
export const medalHint = (d: MedalDef, team: boolean) => (team ? d.teamHint ?? d.hint : d.hint)

// «Муж недели» / «Жена недели» / «Звезда недели» — по тому, кто получил
export function weekHeroName(m?: { gender?: 'm' | 'f' | null; role?: string }, team = false) {
  if (team) return 'Герой недели'
  if (m?.role === 'child') return 'Звезда недели'
  if (m?.gender === 'm') return 'Муж недели'
  if (m?.gender === 'f') return 'Жена недели'
  return 'Герой недели'
}

export type MedalRow = { user_id: string; code: string; period: string; awarded_at: string }
