import { parseCalendar } from '../src/providers/base/adapter';

const tags = new Set([
  'body', 'main', 'div', 'span', 'td', 'th', 'tr', 'table', 'tbody', 'thead', 'time',
  'section', 'article', 'header', 'li', 'ul', 'ol', 'p', 'b', 'i', 'em', 'small', 'a', 'strong', 'label',
  'button', 'select', 'option', 'h1', 'h2', 'h3', 'h4',
]);
const attributes = [
  'role', 'aria-label', 'aria-busy', 'datetime', 'data-date', 'data-day', 'data-month', 'data-year', 'title',
];
const roles = new Set(['grid', 'row', 'gridcell', 'table', 'cell', 'list', 'listitem', 'heading', 'status']);
const layoutWords = new Set(`
  app attendance base block body box cal calendar caption card cell check checkin checkout col column
  container content current custom d date day days empty end fc flex footer frame full fullcalendar
  grid group head header heading holder holiday in inner item js label layout list loading main month
  monthly muted nav next off other out outer panel placeholder prev previous punch record row scroll
  section selected skeleton start table time title today toolbar ui value view week weekday weekend
  weekly work workday wrap wrapper x year is has active disabled
`.trim().split(/\s+/));

type Marker = 'in' | 'out' | 'fullDate' | 'partialDate' | 'dayNumber' | 'monthYear' | 'month' | 'year' | 'weekday' | 'clock';
type MarkerCounts = Partial<Record<Marker, number>>;
type HeadingFormat = 'viMonthYear' | 'monthSlashYear' | 'isoMonth' | 'enMonthYear' | 'viMonth' | 'year';

const dateMarkers: Marker[] = ['fullDate', 'partialDate', 'dayNumber'];
const evidenceMarkers: Marker[] = [...dateMarkers, 'in', 'out', 'clock'];

function headingFormat(text: string): HeadingFormat | undefined {
  if (/^tháng\s*\d{1,2}[\s,/-]+(?:năm\s*)?\d{4}$/iu.test(text)) return 'viMonthYear';
  if (/^\d{1,2}\s*\/\s*\d{4}$/.test(text)) return 'monthSlashYear';
  if (/^\d{4}-\d{2}$/.test(text)) return 'isoMonth';
  if (/^(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\s+\d{4}$/iu.test(text)) return 'enMonthYear';
  if (/^tháng\s*\d{1,2}$/iu.test(text)) return 'viMonth';
  if (/^(?:năm\s*)?(?:19|20)\d\d$/iu.test(text)) return 'year';
}

function markerFor(text: string): Marker | undefined {
  if (/^VÀO(?=\s|:|$)/iu.test(text)) return 'in';
  if (/^RA(?=\s|:|$)/iu.test(text)) return 'out';
  if (/^(?:\d{4}-\d{2}-\d{2}|\d{1,2}[/.\-]\d{1,2}[/.\-]\d{4})$/.test(text)) return 'fullDate';
  if (/^(?:0?[1-9]|[12]\d|3[01])[/.\-](?:0?[1-9]|1[0-2])$/.test(text)) return 'partialDate';
  if (/^(?:0?[1-9]|[12]\d|3[01])$/.test(text)) return 'dayNumber';
  if (/^\d{1,2}:\d{2}(?:\s*\(\+1\))?$/.test(text)) return 'clock';
  const heading = headingFormat(text);
  if (heading) return heading === 'viMonth' ? 'month' : heading === 'year' ? 'year' : 'monthYear';
  if (weekday(text) !== undefined) return 'weekday';
}

function weekday(text: string): number | undefined {
  const label = text.toLowerCase().replace(/[\s.]/g, '');
  const index = [
    /^(?:cn|chủnhật|sun(?:day)?)$/u,
    /^(?:t2|thứ2|thứhai|mon(?:day)?)$/u,
    /^(?:t3|thứ3|thứba|tue(?:sday)?)$/u,
    /^(?:t4|thứ4|thứtư|wed(?:nesday)?)$/u,
    /^(?:t5|thứ5|thứnăm|thu(?:rsday)?)$/u,
    /^(?:t6|thứ6|thứsáu|fri(?:day)?)$/u,
    /^(?:t7|thứ7|thứbảy|sat(?:urday)?)$/u,
  ].findIndex(pattern => pattern.test(label));
  return index >= 0 ? index : undefined;
}

function bounded(count: number): number { return Math.min(count, 100); }

function describe(element: Element) {
  const name = element.localName;
  const role = element.getAttribute('role') ?? '';
  const classes = Array.from(element.classList).slice(0, 20).filter(value => {
    const words = value.replace(/([a-z])([A-Z])/g, '$1-$2').toLowerCase().split(/[-_]+/).filter(Boolean);
    return /^[A-Za-z_-]{1,60}$/.test(value) && words.length > 0 && words.every(word => layoutWords.has(word));
  });
  const siblings = element.parentElement?.children;
  let index = 0;
  for (let sibling = element.previousElementSibling; sibling && index < 100; sibling = sibling.previousElementSibling) index++;
  return {
    tag: tags.has(name) ? name : 'other',
    ...(roles.has(role) ? { role } : {}),
    ...(classes.length ? { classes: classes.slice(0, 6) } : {}),
    attributes: attributes.filter(attribute => element.hasAttribute(attribute)),
    children: bounded(element.childElementCount),
    siblingCount: bounded((siblings?.length ?? 1) - 1),
    siblingIndex: index,
  };
}

function scanStructure(page: Document) {
  const counts = new Map<Element, MarkerCounts>();
  const locations = new Map<Marker, Element[]>();
  const weekdayNodes = new Map<Element, number>();
  const headingFormats = new Map<Element, Set<HeadingFormat>>();
  const walker = page.createTreeWalker(page.body ?? page.documentElement, 4);
  for (let index = 0; index < 16_000; index++) {
    const node = walker.nextNode();
    if (!node) break;
    const element = node.parentElement;
    const text = node.nodeValue ?? '';
    if (!element || text.length > 100
        || element.closest('script, style, template, [hidden], [aria-hidden="true"]')) continue;
    const label = text.normalize('NFC').trim();
    const marker = markerFor(label);
    if (!marker) continue;
    if (marker === 'weekday') {
      const day = weekday(label);
      if (day !== undefined) weekdayNodes.set(element, day);
    }
    if (marker === 'month' || marker === 'year' || marker === 'monthYear') {
      const format = headingFormat(label);
      if (format) {
        const formats = headingFormats.get(element) ?? new Set();
        formats.add(format);
        headingFormats.set(element, formats);
      }
    }
    const samples = locations.get(marker) ?? [];
    if (samples.length < 12 && !samples.includes(element)) samples.push(element);
    locations.set(marker, samples);
    for (let parent: Element | null = element, depth = 0; parent && depth < 12; parent = parent.parentElement, depth++) {
      const counter = counts.get(parent) ?? {};
      counter[marker] = bounded((counter[marker] ?? 0) + 1);
      counts.set(parent, counter);
    }
  }
  const markers = (element: Element) => counts.get(element) ?? {};
  const dates = (element: Element) => dateMarkers.reduce((sum, marker) => sum + (markers(element)[marker] ?? 0), 0);
  const elements = (element: Element) => Array.from(element.children).slice(0, 64);
  const shape = (element: Element, relevant: Marker[]) => elements(element)
    .map((child, index) => ({ index, kinds: relevant.filter(marker => markers(child)[marker]), child }))
    .filter(branch => branch.kinds.length)
    .slice(0, 8)
    .map(({ child, ...rest }) => ({ ...describe(child), ...rest }));
  const path = (element: Element, limit = 8) => {
    const chain = [];
    for (let ancestor: Element | null = element; ancestor && chain.length < limit; ancestor = ancestor.parentElement) {
      chain.push(describe(ancestor));
    }
    return chain;
  };

  const punchNodes = [...(locations.get('in') ?? []), ...(locations.get('out') ?? [])];
  const scoped = new Set<Element>();
  for (const node of punchNodes) {
    for (let ancestor: Element | null = node, depth = 0; ancestor && depth < 9; ancestor = ancestor.parentElement, depth++) {
      if (ancestor === page.body || ancestor === page.documentElement) break;
      scoped.add(ancestor);
    }
  }

  const possibleDayCells = [...scoped].filter(element => {
    const tally = markers(element);
    return dates(element) === 1 && !!(tally.in || tally.out)
      && elements(element).some(child => dates(child) === 1);
  });
  const dayCells = possibleDayCells.filter(element => !possibleDayCells.some(child =>
    child !== element && element.contains(child)
      && (markers(child).in ?? 0) === (markers(element).in ?? 0)
      && (markers(child).out ?? 0) === (markers(element).out ?? 0)));

  function weekdayOrder(element: Element): number[] | undefined {
    const order = [...weekdayNodes].filter(([node]) => element.contains(node)).map(([, value]) => value);
    return order.length === 7 && new Set(order).size === 7 ? order : undefined;
  }

  const weekRows = [...scoped].filter(element => element.childElementCount === 7
    && elements(element).filter(child => dates(child) === 1).length >= 6);
  const calendars = [...scoped].filter(element => {
    const children = elements(element);
    return children.filter(child => dates(child) === 1).length >= 21
      || children.filter(child => child.childElementCount === 7
        && elements(child).filter(day => dates(day) === 1).length >= 6).length >= 4
      || (dates(element) >= 21 && children.some(child => weekdayOrder(child)));
  });
  const monthYear = [...(locations.get('monthYear') ?? []), ...(locations.get('month') ?? []),
    ...(locations.get('year') ?? [])];
  const headers = [...new Set(monthYear)].slice(0, 8).map(node => ({
    path: path(node, 4),
    kinds: (['monthYear', 'month', 'year'] as const).filter(kind => markers(node)[kind]),
    formats: [...(headingFormats.get(node) ?? [])],
    ...(node.parentElement ? { siblingBranches: shape(node.parentElement, ['monthYear', 'month', 'year']) } : {}),
  }));

  function layout(element: Element) {
    const style = page.defaultView?.getComputedStyle(element);
    const display = style?.display;
    if (display !== 'grid' && display !== 'inline-grid' && display !== 'flex' && display !== 'inline-flex') return {};
    const columns = style?.gridTemplateColumns.trim() ?? '';
    const resolvedColumns = /^(?:\d+(?:\.\d+)?px\s*)+$/.test(columns) ? columns.split(/\s+/).length : 0;
    return { display, ...(resolvedColumns ? { resolvedColumns: bounded(resolvedColumns) } : {}) };
  }

  return {
    labelPaths: {
      in: (locations.get('in') ?? []).slice(0, 2).map(node => path(node)),
      out: (locations.get('out') ?? []).slice(0, 2).map(node => path(node)),
    },
    dayCellCandidates: dayCells.slice(0, 3).map(node => ({
      path: path(node, 4),
      branches: shape(node, evidenceMarkers),
      dateHeaderPaths: [...counts.keys()].filter(element => element !== node && node.contains(element)
          && dates(element) > 0 && elements(element).every(child => dates(child) === 0))
        .slice(0, 2).map(element => path(element, 4)),
      separatePunchElements: (locations.get('in') ?? []).some(input => node.contains(input)
        && (locations.get('out') ?? []).some(output => node.contains(output) && output !== input)),
    })),
    weekRowCandidates: weekRows.slice(0, 3).map(node => ({
      path: path(node, 3),
      datedChildren: elements(node).filter(child => dates(child) === 1).length,
      ...layout(node),
    })),
    calendarCandidates: calendars.slice(0, 4).map(node => ({
      path: path(node, 3),
      markerCounts: markers(node),
      datedChildren: elements(node).filter(child => dates(child) === 1).length,
      ...layout(node),
      ...(weekdayOrder(node) ? { weekdayOrder: weekdayOrder(node) } : {}),
    })),
    monthYearCandidates: headers,
  };
}

/** Only fixed marker names, layout-class allowlists and bounded structure leave this probe. */
function observedDivStructure(page: Document) {
  const shape = (element: Element) => (element.textContent ?? '').trim().slice(0, 50)
    .replace(/[^\d\s/.,:+()-]|\d/gu, character => /\d/.test(character) ? 'D' : '?');
  const headers = [...page.querySelectorAll('div.main > div.time-frame > div > b')].slice(0, 4).map(header => ({
    format: headingFormat((header.textContent ?? '').trim()) ?? 'unknown',
    shape: shape(header),
    insideCalendar: Boolean(header.closest('div.calendar')),
    siblingOfCalendar: Boolean(header.closest('div.time-frame')?.parentElement?.querySelector(':scope > div.calendar')),
  }));
  return [...page.querySelectorAll('#summary > .calendar')].slice(0, 3).map(root => {
    const weeks = [...root.querySelectorAll(':scope > .body > .week')].slice(0, 7);
    const cells = weeks.flatMap(week => [...week.querySelectorAll(':scope > .cdate')].slice(0, 8));
    const dateSamples = [0, cells.findIndex(cell => cell.classList.contains('-current-month')), cells.length - 1]
      .filter((index, position, list) => index >= 0 && list.indexOf(index) === position)
      .map(index => {
        const label = cells[index].querySelector('div.inner > div.date-label');
        return { index, format: label ? markerFor((label.textContent ?? '').trim()) ?? 'unknown' : 'missing',
          shape: label ? shape(label) : '' };
      });
    const punchSamples = [...root.querySelectorAll('.checkin-info em')]
      .filter(label => /^(?:VÀO|RA)(?=\s|:|$)/iu.test((label.textContent ?? '').trim())).slice(0, 6)
      .map(label => ({ label: markerFor((label.textContent ?? '').trim()),
        leaf: shape(label), parent: label.parentElement ? shape(label.parentElement) : '',
        nextElement: label.nextElementSibling
          ? tags.has(label.nextElementSibling.localName) ? label.nextElementSibling.localName : 'other'
          : null }));
    return { headers, weekSizes: weeks.map(week => week.querySelectorAll(':scope > .cdate').length),
      markedCells: cells.filter(cell => cell.classList.contains('-current-month')).length, dateSamples, punchSamples };
  });
}

export function inspectBase(page: Document = document) {
  const location = new URL(page.URL);
  if (location.origin !== 'https://checkin.base.vn' || !/^\/me\/?$/.test(location.pathname)) {
    return { result: 'wrongPage' } as const;
  }

  const reading = parseCalendar(page);
  const rows = 'rows' in reading ? reading.rows : [];
  return {
    result: 'loading' in reading ? 'loading' : 'issue' in reading ? reading.issue : 'parsed',
    ...(reading.calendarDiagnostic ? { calendarDiagnostic: reading.calendarDiagnostic } : {}),
    ...(reading.punchDiagnostic ? { punchDiagnostic: reading.punchDiagnostic } : {}),
    parsedDayCount: rows.length,
    parsedAttendanceDayCount: rows.filter(row => row.punches.length > 0).length,
    calendarCells: bounded(page.querySelectorAll('[role="gridcell"], td').length),
    hasDateTime: Boolean(page.querySelector('time[datetime]')),
    hasAriaLabel: Boolean(page.querySelector('[role="gridcell"][aria-label], td[aria-label]')),
    observedDivCalendars: observedDivStructure(page),
    ...scanStructure(page),
  } as const;
}
