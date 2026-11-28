import { Alert } from 'react-native'

// «1 ч 20 мин»
export function fmtMin(m: number) {
  m = Math.round(m)
  if (m < 60) return `${m} мин`
  const h = Math.floor(m / 60), r = m % 60
  return r ? `${h} ч ${r} мин` : `${h} ч`
}

export const startOfToday = () => { const d = new Date(); d.setHours(0, 0, 0, 0); return d }
export const startOfWeek = () => {   // понедельник
  const d = startOfToday(); const wd = (d.getDay() + 6) % 7; d.setDate(d.getDate() - wd); return d
}

export type TimeEntry = {
  id: string; user_id: string; minutes: number; title: string; icon: string | null
  occurrence_id: string | null; created_at: string
}

export const MINUTE_CHIPS = [5, 15, 30, 60, 90, 120, 180]

// «Сколько ушло?» — кнопками; null = не считать
export function askMinutes(title: string, est?: number | null): Promise<number | null> {
  return new Promise((resolve) => {
    const custom = () => Alert.prompt('Сколько минут?', 'Например: 40 или 90', [
      { text: 'Отмена', style: 'cancel', onPress: () => resolve(null) },
      { text: 'Готово', onPress: (v?: string) => { const n = parseInt(v ?? '', 10); resolve(n > 0 ? Math.min(n, 1440) : null) } },
    ], 'plain-text', '', 'number-pad')
    const opts = [15, 30, 60, 120].filter((m) => m !== est)
    Alert.alert('⏱ Сколько ушло времени?', `${title}\nЧасы считаем — вечером будут итоги дня.`, [
      ...(est ? [{ text: `≈ ${fmtMin(est)}, как планировали`, onPress: () => resolve(est) }] : []),
      ...opts.map((m) => ({ text: fmtMin(m), onPress: () => resolve(m) })),
      { text: 'Другое время…', onPress: custom },
      { text: 'Не считать', style: 'cancel' as const, onPress: () => resolve(null) },
    ], { cancelable: true, onDismiss: () => resolve(null) })
  })
}
