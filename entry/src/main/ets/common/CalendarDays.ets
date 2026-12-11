export function shiftDate(date: string, days: number): string {
  const cursor = new Date(date + 'T00:00:00Z');
  cursor.setUTCDate(cursor.getUTCDate() + days);
  return cursor.toISOString().slice(0, 10);
}

export function mondayOf(date: string): string {
  const weekday = new Date(date + 'T00:00:00Z').getUTCDay();
  return shiftDate(date, -((weekday + 6) % 7));
}

export function isoWeek(date: string): number {
  const monday = mondayOf(date);
  const thursday = shiftDate(monday, 3);
  const first = mondayOf(thursday.slice(0, 4) + '-01-04');
  return 1 + Math.round((Date.parse(monday) - Date.parse(first)) / 604800000);
}
