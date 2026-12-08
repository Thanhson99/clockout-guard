import { parseCalendar } from './providers/base/adapter';

export function read(document: Document) {
  return parseCalendar(document);
}
