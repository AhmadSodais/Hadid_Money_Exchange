/// Schema version 12: a day's cash difference must be acknowledged by an
/// authorized user before the day can close. The acknowledgement stores the
/// amount that was accepted, who accepted it, when and why, so any later
/// change to the difference (for example after a recount) reopens it.
library;

const List<String> schemaV12 = [
  'ALTER TABLE reconciliation_records ADD COLUMN acknowledged_minor INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE reconciliation_records ADD COLUMN acknowledged_by INTEGER REFERENCES users(id)',
  'ALTER TABLE reconciliation_records ADD COLUMN acknowledged_at TEXT',
  'ALTER TABLE reconciliation_records ADD COLUMN acknowledgement_reason TEXT',
];
