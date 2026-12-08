import { dayKey } from '../../shared/protocol';
import type { CalendarDiagnostic, PunchDiagnostic } from '../../shared/calendar-diagnostics';
import type { CalendarAdapter, CalendarCell, PunchLabels } from './adapter';
import { normalize, visible, visibleText } from './dom';

interface CalendarDate { day: number; month: number }
interface Month { month: number; year: number }
interface DayCell {
  inner: HTMLElement;
  element: HTMLElement;
  dateLabel: HTMLElement;
  monthMarker?: MonthMarker;
}
const monthMarkers = ['-past-month', '-current-month', '-next-month'] as const;
type MonthMarker = typeof monthMarkers[number];

function monthHeading(text: string): Month | undefined {
  const iso = /^(\d{4})-(0[1-9]|1[0-2])$/.exec(text);
  const local = /^(?:tháng\s*)?(0?[1-9]|1[0-2])(?:\s*[/,]\s*|\s+(?:năm\s+)?)(\d{4})$/iu.exec(text);
  const match = iso ? { year: Number(iso[1]), month: Number(iso[2]) }
    : local ? { year: Number(local[2]), month: Number(local[1]) } : undefined;
  return match && match.year >= 1900 ? match : undefined;
}

function calendarDate(text: string): CalendarDate | undefined {
  const match = /^(0?[1-9]|[12]\d|3[01])\s*\/\s*(0?[1-9]|1[0-2])$/.exec(text);
  if (match) return { day: Number(match[1]), month: Number(match[2]) };
}

function directElements(parent: Element, selector: string): HTMLElement[] {
  return [...parent.children].filter((child): child is HTMLElement => child.matches(selector));
}

/** Checks every rendered label against every possible start column of the displayed month. */
function resolveDates(labels: CalendarDate[], displayed: Month): { keys: string[]; offset: number } | undefined {
  const candidates: { keys: string[]; offset: number }[] = [];
  for (let offset = 0; offset < 7; offset++) {
    const keys: string[] = [];
    for (let index = 0; index < labels.length; index++) {
      const date = new Date(Date.UTC(displayed.year, displayed.month - 1, 1 - offset + index));
      const month = date.getUTCMonth() + 1;
      const label = labels[index];
      if (label.day !== date.getUTCDate() || label.month !== month) break;
      const key = dayKey(date.toISOString().slice(0, 10));
      if (!key) break;
      keys.push(key);
    }
    if (keys.length === labels.length) candidates.push({ keys, offset });
  }
  return candidates.length === 1 ? candidates[0] : undefined;
}

function punchField(element: HTMLElement, label: 'from' | 'to'): string {
  const text = visibleText(element);
  return label === 'from' ? text.replace(/^vào\s*:\s*/iu, '') : text.replace(/^ra\s*:\s*/iu, '');
}

type PunchFailure = { rule: PunchDiagnostic['rule']; loading: boolean };

function readPunches(cell: DayCell): PunchLabels[] | PunchFailure | 'punch_structure_invalid' | 'punch_time_invalid' {
  const { element, inner } = cell;
  const blocks = directElements(inner, '.checkin-info');
  const placeholders = directElements(inner, 'span.none');
  if (element.matches('[aria-busy="true"]') || inner.matches('[aria-busy="true"]')
      || [...inner.querySelectorAll<HTMLElement>('[aria-busy="true"]')].some(visible)) {
    return { rule: 'cell_busy', loading: true };
  }
  if (!blocks.length) {
    // At this point the calendar has a complete, validated date grid.
    const otherBranches = directElements(inner, ':not(.date-label, span.none)');
    const looseText = [...inner.childNodes].some(node => node.nodeType === 3 && normalize(node.textContent ?? ''));
    if (looseText || otherBranches.some(visible)) return { rule: 'unexpected_empty_cell_markup', loading: false };
    return [];
  }
  const groups = blocks.filter(visible);
  if (!groups.length) {
    return placeholders.some(visible) ? [] : { rule: 'checkin_block_hidden', loading: false };
  }
  if (groups.length !== 1) return 'punch_structure_invalid';
  const entries = directElements(groups[0], '.ccell').filter(visible);
  if (!entries.length) return { rule: 'visible_entries_missing', loading: false };
  if (placeholders.some(visible) || entries.length > 12) return 'punch_structure_invalid';

  const time = /^(?:[01]?\d|2[0-3]):[0-5]\d$/;
  const pairs: PunchLabels[] = [];
  for (const entry of entries) {
    const contents = directElements(entry, '.inner').filter(visible);
    if (contents.length !== 1) return 'punch_structure_invalid';
    const inputs = directElements(contents[0], '.from').filter(visible);
    const outputs = directElements(contents[0], '.to').filter(visible);
    if (inputs.length !== 1 || outputs.length > 1) return 'punch_structure_invalid';
    const inLabel = punchField(inputs[0], 'from');
    const outLabel = outputs[0] ? punchField(outputs[0], 'to') : undefined;
    if (!time.test(inLabel) || (outLabel && !time.test(outLabel))) return 'punch_time_invalid';
    pairs.push({ inLabel, outLabel });
  }
  return pairs;
}

function punchDetails(cell: DayCell, cellIndex: number, failure: PunchFailure): PunchDiagnostic {
  const { inner } = cell;
  const outputs = [...inner.querySelectorAll<HTMLElement>('.to')];
  return {
    rule: failure.rule,
    cellIndex,
    hasCheckinInfo: Boolean(inner.querySelector('.checkin-info')),
    hasFrom: Boolean(inner.querySelector('.from')),
    checkout: !outputs.length ? 'missing' : outputs.some(output => Boolean(punchField(output, 'to'))) ? 'present' : 'empty',
    hasNone: Boolean(inner.querySelector('span.none')),
    hasLoadingMarker: failure.loading,
  };
}

const unsupported = (calendarDiagnostic: CalendarDiagnostic) => ({ issue: 'unsupportedDOM' as const, calendarDiagnostic });
const invalid = (calendarDiagnostic: CalendarDiagnostic) => ({ issue: 'invalidData' as const, calendarDiagnostic });
const loading = (calendarDiagnostic: CalendarDiagnostic) => ({ loading: true as const, calendarDiagnostic });

export const baseDivCalendar: CalendarAdapter = {
  read(document) {
    const roots = [...document.querySelectorAll<HTMLElement>('#summary > .calendar')].filter(visible);
    if (!roots.length) return unsupported('calendar_not_found');
    if (roots.length !== 1) return invalid('calendar_ambiguous');
    const root = roots[0];

    if (root.closest('[aria-busy="true"]') || root.querySelector('.body[aria-busy="true"], .week[aria-busy="true"]')) {
      return loading('calendar_busy');
    }

    const bodies = directElements(root, '.body');
    if (!bodies.length) return unsupported('calendar_grid_not_found');
    if (bodies.length !== 1) return invalid('week_grid_invalid');
    const weeks = directElements(bodies[0], '.week').map(week => directElements(week, '.cdate'));
    if (weeks.length > 6 || weeks.some(week => week.length > 7)) return invalid('week_grid_invalid');
    if (weeks.length < 4 || weeks.some(week => week.length < 7)) return loading('week_grid_incomplete');

    // The production header is independent of #summary. Require one visible candidate.
    const headings = [...document.querySelectorAll<HTMLElement>('div.main > div.time-frame > div > b')].filter(visible);
    if (!headings.length) return unsupported('month_header_missing');
    if (headings.length !== 1) return invalid('month_header_ambiguous');
    const displayed = monthHeading(visibleText(headings[0]));
    if (!displayed) return invalid('month_header_invalid');

    const cells: DayCell[] = [];
    for (const element of weeks.flat()) {
      const contents = directElements(element, '.inner');
      if (!contents.length) return loading('day_label_missing');
      if (contents.length !== 1) return invalid('day_label_ambiguous');
      const inner = contents[0];
      const dateLabels = directElements(inner, '.date-label');
      if (!dateLabels.length) return loading('day_label_missing');
      if (dateLabels.length !== 1) return invalid('day_label_ambiguous');
      if (!visible(dateLabels[0])) return loading('day_label_missing');
      const markers = monthMarkers.filter(marker => element.classList.contains(marker));
      if (markers.length > 1) return invalid('month_marker_conflict');
      cells.push({ inner, element, dateLabel: dateLabels[0], monthMarker: markers[0] });
    }
    const texts = cells.map(cell => visibleText(cell.dateLabel));
    if (texts.some(text => !text)) return loading('day_label_missing');
    const labels = texts.map(calendarDate);
    if (!labels.every((label): label is CalendarDate => label !== undefined)) return invalid('day_label_invalid');
    const resolved = resolveDates(labels, displayed);
    if (!resolved) return invalid('date_sequence_invalid');
    const daysInMonth = new Date(Date.UTC(displayed.year, displayed.month, 0)).getUTCDate();
    const firstAdjacentIndex = resolved.offset + daysInMonth;
    if (firstAdjacentIndex > cells.length) return loading('displayed_month_incomplete');
    for (const [index, cell] of cells.entries()) {
      const expected = index < resolved.offset ? '-past-month' : index >= firstAdjacentIndex ? '-next-month' : '-current-month';
      if (cell.monthMarker && cell.monthMarker !== expected) return invalid('month_marker_conflict');
    }

    const result: CalendarCell[] = [];
    for (const [index, cell] of cells.entries()) {
      const punches = readPunches(cell);
      if (typeof punches === 'string') return invalid(punches);
      if (!Array.isArray(punches)) {
        const status = punches.loading ? loading('punch_data_loading') : invalid('punch_structure_invalid');
        return { ...status, punchDiagnostic: punchDetails(cell, index, punches) };
      }
      result.push({ day: resolved.keys[index], labels: punches });
    }
    return result;
  },
};
