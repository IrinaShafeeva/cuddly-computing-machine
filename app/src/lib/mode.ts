import { useSession } from './session'

// «Семья» или «Команда» (settings.mode). В команде всё то же самое, только нейтрально.
export function useMode() {
  const { household, members, session } = useSession()
  const team = household?.settings?.mode === 'team'
  const g = members.find((m) => m.id === session?.user.id)?.gender
  // t('Дом в порядке', 'Всё в порядке') — текст для семьи / для команды
  const t = (family: string, teamText: string) => (team ? teamText : family)
  // v('сделала', 'сделал') — по роду; в семье по умолчанию «сделала», в команде — «сделал(а)»
  const v = (f: string, m: string) => (g === 'm' ? m : g === 'f' ? f : team ? `${m}(а)` : f)
  return { team, t, v }
}
