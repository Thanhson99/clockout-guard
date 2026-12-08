// These codes are local to the extension and the DOM probe.
export const calendarDiagnosticCodes = [
  'calendar_not_found', 'calendar_grid_not_found', 'calendar_ambiguous',
  'month_header_missing', 'month_header_ambiguous', 'month_header_invalid',
  'calendar_busy', 'week_grid_incomplete', 'week_grid_invalid',
  'day_label_missing', 'day_label_ambiguous', 'day_label_invalid', 'date_sequence_invalid',
  'displayed_month_incomplete', 'month_marker_conflict', 'punch_structure_invalid', 'punch_time_invalid', 'punch_data_loading',
  'attendance_record_invalid', 'calendar_loading_timeout',
] as const;
export type CalendarDiagnostic = typeof calendarDiagnosticCodes[number];

const punchRules = [
  'cell_busy', 'unexpected_empty_cell_markup', 'checkin_block_hidden', 'visible_entries_missing',
] as const;

export interface PunchDiagnostic {
  rule: typeof punchRules[number];
  cellIndex: number;
  hasCheckinInfo: boolean;
  hasFrom: boolean;
  checkout: 'missing' | 'empty' | 'present';
  hasNone: boolean;
  hasLoadingMarker: boolean;
}

/** Keeps only the allowlisted cell index, rule and DOM flags. */
export function sanitizePunchDiagnostic(value: unknown): PunchDiagnostic | undefined {
  if (typeof value !== 'object' || value === null) return;
  const { rule, cellIndex, hasCheckinInfo, hasFrom, checkout, hasNone, hasLoadingMarker } = value as PunchDiagnostic;
  if (!punchRules.includes(rule) || !Number.isInteger(cellIndex) || cellIndex < 0 || cellIndex >= 42
      || typeof hasCheckinInfo !== 'boolean' || typeof hasFrom !== 'boolean'
      || !['missing', 'empty', 'present'].includes(checkout)
      || typeof hasNone !== 'boolean' || typeof hasLoadingMarker !== 'boolean') return;
  return { rule, cellIndex, hasCheckinInfo, hasFrom, checkout, hasNone, hasLoadingMarker };
}
