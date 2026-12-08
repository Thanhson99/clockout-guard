import type { CalendarDiagnostic, PunchDiagnostic } from '../../shared/calendar-diagnostics';
import { dayKey, type Punch, type Reading, type Row } from '../../shared/protocol';
import { baseDivCalendar } from './div-calendar';
import { normalize, visible, visibleText } from './dom';

export interface PunchLabels { inLabel: string; outLabel?: string }
export interface CalendarCell { day: string; labels: PunchLabels[] }
interface CalendarDiagnostics {
  calendarDiagnostic?: CalendarDiagnostic;
  punchDiagnostic?: PunchDiagnostic;
}
type CalendarStatus = ({ issue: 'unsupportedDOM' | 'invalidData' } | { loading: true }) & CalendarDiagnostics;
export interface CalendarAdapter {
  read(document: Document): CalendarCell[] | CalendarStatus | 'loading' | 'invalidData' | undefined;
}
export type CalendarReading = (Reading | { loading: true }) & CalendarDiagnostics;

function explicitDays(value: string): string[] {
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) return [value];
  return [...value.matchAll(/(?<!\d)(\d{1,2})\/(\d{1,2})\/(\d{4})(?!\d)/g)].map(match =>
    `${match[3]}-${match[2].padStart(2, '0')}-${match[1].padStart(2, '0')}`);
}

function clock(value: string): number | undefined {
  const match = /^([01]?\d|2[0-3]):([0-5]\d)$/.exec(value);
  return match ? Number(match[1]) * 60 + Number(match[2]) : undefined;
}

function absent(value: string): boolean { return !value || /^[-–—]+$/.test(value); }

/**
 * Reads standard DOM semantics only. The production Base markup still needs
 * verification. Ambiguous cells never contribute an attendance record.
 */
export const semanticCalendar: CalendarAdapter = {
  read(document) {
    const candidates = document.querySelectorAll<HTMLElement>('[role="gridcell"], td');
    const result: CalendarCell[] = [];
    for (let index = 0; index < Math.min(candidates.length, 100); index++) {
      const cell = candidates[index];
      if (!visible(cell)) continue;
      const dates = new Set(explicitDays(normalize(cell.getAttribute('aria-label') ?? '')));
      for (const node of cell.querySelectorAll<HTMLElement>('time[datetime]')) {
        if (!visible(node)) continue;
        const date = node.getAttribute('datetime') ?? '';
        if (/^\d{4}-\d{2}-\d{2}$/.test(date)) dates.add(date);
      }
      if (dates.size !== 1) continue;
      const day = [...dates][0];
      if (cell.closest('[aria-busy="true"]')) return 'loading';
      const text = visibleText(cell);
      if (text.length > 1500) continue;
      const matches = [...text.matchAll(/(?:^|[^\p{L}])(VÀO|RA)(?=\s|:|$)\s*:?\s*/giu)];
      if (!matches.length) continue;
      const values = matches.map((match, index) =>
        normalize(text.slice(match.index + match[0].length, matches[index + 1]?.index)));
      const labels: PunchLabels[] = [];
      for (let index = 0; index < matches.length; index++) {
        const value = values[index] || '—';
        if (matches[index][1].toUpperCase() === 'RA') return 'invalidData';
        const checkout = matches[index + 1]?.[1].toUpperCase() === 'RA' ? index + 1 : undefined;
        if (checkout === undefined && absent(value)) return 'invalidData';
        labels.push({ inLabel: value, outLabel: checkout === undefined ? '—' : values[checkout] || '—' });
        if (checkout !== undefined) index = checkout;
      }
      result.push({ day, labels });
    }
    return result.length ? result : undefined;
  },
};

export function parseCalendar(document: Document, adapter?: CalendarAdapter): CalendarReading {
  const semantic = adapter ? undefined : semanticCalendar.read(document);
  const fromDiv = !adapter && semantic === undefined;
  const cells = adapter ? adapter.read(document) : semantic ?? baseDivCalendar.read(document);
  if (cells === 'loading') return { loading: true };
  if (cells === 'invalidData') return { issue: 'invalidData' };
  if (!cells) return { issue: 'unsupportedDOM' };
  if (!Array.isArray(cells)) return cells;
  if (!cells.length) return { issue: 'unsupportedDOM' };
  const invalidRecord = () => ({ issue: 'invalidData' as const,
    ...(fromDiv ? { calendarDiagnostic: 'attendance_record_invalid' as const } : {}),
  });
  if (cells.length > 62) return invalidRecord();
  const rows: Row[] = [];
  const seen = new Set<string>();
  for (const cell of cells) {
    if (!dayKey(cell.day) || seen.has(cell.day) || cell.labels.length > 12) {
      return invalidRecord();
    }
    const punches: Punch[] = [];
    for (const labels of cell.labels) {
      const { inLabel, outLabel = '' } = labels;
      if (absent(inLabel) && absent(outLabel)) continue;
      const inMinute = clock(inLabel);
      const overnight = /^(.*?)\s*\(\+1\)$/.exec(outLabel);
      const outClock = clock(overnight?.[1] ?? outLabel);
      const outMinute = outClock === undefined ? undefined : outClock + (overnight ? 1440 : 0);
      if (inMinute === undefined || (outMinute === undefined && !absent(outLabel))) return invalidRecord();
      if (outMinute !== undefined && (outMinute < inMinute || outMinute >= inMinute + 1440)) {
        return invalidRecord();
      }
      const previous = punches.at(-1);
      if (previous && (previous.outMinute === undefined || inMinute < previous.outMinute || inMinute === previous.inMinute)) {
        return invalidRecord();
      }
      punches.push(outMinute === undefined ? { inMinute } : { inMinute, outMinute });
    }
    seen.add(cell.day);
    rows.push({ day: cell.day, punches });
  }
  return { rows: rows.sort((left, right) => left.day.localeCompare(right.day)) };
}
