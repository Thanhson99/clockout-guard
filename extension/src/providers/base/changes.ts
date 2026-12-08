import type { Issue, Reading } from '../../shared/protocol';

/** Tracks acknowledged observations for the lifetime of one page document. */
export class CalendarChanges {
  private readonly fingerprints = new Map<string, string>();
  private lastIssue: Issue | undefined;

  pending(reading: Reading): Reading | undefined {
    if ('issue' in reading) return reading.issue === this.lastIssue ? undefined : reading;
    const rows = reading.rows.filter(row => this.fingerprints.get(row.day) !== JSON.stringify(row.punches));
    return rows.length || this.lastIssue !== undefined ? { rows } : undefined;
  }

  acknowledge(reading: Reading): void {
    if ('issue' in reading) {
      this.lastIssue = reading.issue;
      return;
    }
    this.lastIssue = undefined;
    for (const row of reading.rows) this.fingerprints.set(row.day, JSON.stringify(row.punches));
  }
}
