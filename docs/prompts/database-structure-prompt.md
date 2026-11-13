# Prompt: Hadid Money Exchange — database structure (tables, rules, migrations, issues)

Copy and follow this when you change the schema, write queries, add a migration, or debug data. It describes **every place the app stores data** as the code builds it today (SQLite schema v9): the main SQLite database, SharedPreferences, the files on disk (backups, manifests, Excel exports, staging files), and the three legacy databases the importer reads.

Source of truth in code:
- Preferences / app lock: `lib/core/constants/app_constants.dart`, `lib/presentation/providers/app_settings_provider.dart`, `lib/presentation/providers/app_lock_provider.dart`
- Legacy source files: `lib/infrastructure/legacy/legacy_reader.dart`, `lib/application/legacy_migration_service.dart`, `test/integration/legacy_migration_test.dart`
- Folders: `lib/main.dart`, `lib/application/app_services.dart`
- Open / migrate / seed: `lib/infrastructure/database/exchange_database.dart`
- Schema: `lib/infrastructure/database/schema_v1.dart` … `schema_v9.dart`
- Identifiers: `lib/domain/shared/ids.dart`; transaction types: `lib/domain/transactions/financial_command.dart`
- Permissions / roles: `lib/domain/security/permissions.dart`; seed currencies: `lib/domain/money/currency.dart`
- Write path: `lib/application/posting_service.dart`; read path: `lib/application/ledger_queries.dart`
- Backup / Excel transfer: `lib/infrastructure/backup/backup_service.dart`, `lib/infrastructure/transfer/data_transfer_service.dart`
- Accounting rules: `docs/05-accounting.md`

---

```
You are working on the database of Hadid Money Exchange — a Flutter Windows desktop
money-exchange app with a per-currency double-entry ledger. Treat the ledger as an
accounting system: correctness and immutability matter more than convenience.

═══════════════════════════════════════════════════════════════
0. ALL DATA STORES (overview)
═══════════════════════════════════════════════════════════════
  Store                         What lives there                          Section
  ----------------------------  ----------------------------------------  -------
  data/hadid_exchange.db        ALL financial + business data (SQLite)     1–10
  shared_preferences.json       UI prefs + app-lock hashes (no money)      11
  backups/*.db + .manifest.json VACUUM INTO snapshots + verification JSON  12
  excel_exports/*.xlsx          automatic full-data Excel exports          12
  *.restore-/import-/clear-     temporary staging DBs during swaps         12
    staging, *.pre-restore-*
  customers.db / balance.db /   legacy app's databases (read-only import  13
    removed_data.db               source, never modified)
  app-archive.json (GitHub)     update manifest — not app data, see
                                docs/prompts/release-update-prompt.md

Base folder = getApplicationSupportDirectory() (on Windows:
%APPDATA%\<company>\<product>\). Sub-folders from AppConstants:
  data/           → hadid_exchange.db (+ -wal, -shm)
  backups/        → hadid_backup_<jalaliYYYYMMDD>_<HHMMSS>_<kind>[_n].db + .manifest.json
  excel_exports/  → hadid_auto_<shamsi stamp>[_n].xlsx (default; overridable by
                    application_settings excel.auto_directory)

═══════════════════════════════════════════════════════════════
1. ENGINE AND FILE
═══════════════════════════════════════════════════════════════
- SQLite through sqflite_common_ffi (desktop FFI). One file: hadid_exchange.db
- Location: <getApplicationSupportDirectory()>/data/hadid_exchange.db
- Pragmas on every open (onConfigure):
    foreign_keys = ON
    journal_mode = WAL        (not when read-only)
    synchronous = FULL        (not when read-only)
    busy_timeout = 5000
- singleInstance: false. Read-only opens skip migration.
- Replaces the legacy 3-file layout (customers.db, balance.db, removed_data.db).

═══════════════════════════════════════════════════════════════
2. STORAGE CONVENTIONS (never break these)
═══════════════════════════════════════════════════════════════
- Money: *_minor INTEGER in minor units of that row's currency.
  Never REAL, never formatted text. Precision comes from currencies.precision.
- Rates: canonical decimal TEXT, e.g. "70.5". Convention: 1 base = rate × quote
  (BASE_TO_QUOTE). quote = base × rate, rounded with the quote currency's precision
  and rounding mode.
- Business dates: ISO "YYYY-MM-DD" (transactions.effective_date has a GLOB check).
- Timestamps (*_at): UTC ISO-8601 TEXT.
- Booleans: INTEGER 0/1 with CHECK (x IN (0,1)).
- Foreign keys are integer ids (currencies use code TEXT as key). Names are never keys.
- Balances are NEVER stored. Cash, customer positions, exchange position, trial
  balance are always SUM(journal_lines). Do not add balance columns or cache tables.
- Posted ledger rows are never updated or deleted; corrections are new rows
  (reversal / correction / adjustment).

═══════════════════════════════════════════════════════════════
3. MIGRATIONS
═══════════════════════════════════════════════════════════════
Tracking table (created with IF NOT EXISTS before migrating):
  schema_migrations(version INTEGER PK, name TEXT NOT NULL, applied_at TEXT NOT NULL)
Current version = MAX(version). If the file is newer than the app → StateError
(refuse to open). Each pending migration runs inside ONE transaction, together with
its schema_migrations insert.

  v1 initial_exchange_schema   all core tables, indexes, triggers + seed (if seed=true)
  v2 transaction_corrections   edit = reversal + replacement link table (immutable)
  v3 excel_export_history      log of automatic Excel exports
  v4 user_phone                ALTER TABLE users ADD COLUMN phone TEXT
  v5 short_identifiers         rewrite codes to PREFIX-NNNN, 36-char UUIDs → 12-char
                               keys, relabel references in descriptions (idempotent)
  v6 document_numbers          transactions.document_no + index; replacement of an
                               edit inherits the original's document_no
  v7 capital_injections        drop ux_opening_cash; non-unique ix_opening_cash
                               (cash capital can be injected many times per currency)
  v8 initial_capital_account   rename 3100 to «سرمایه اولیه صرافی» (cosmetic)
  v9 single_main_cashbox       move every extra drawer's balance into drawer 1 with
                               dated cashAdjustment transactions (CBX-NNNN), then
                               deactivate the extra drawers and their cash accounts

Rules for a NEW migration (v10+):
- Add schema_v10.dart + SchemaMigration(10, 'snake_name', ...) at the END of the list.
- Never edit an already-shipped migration; old databases have already run it.
- If you must rewrite a guarded column, drop the trigger, rewrite, and recreate it
  INSIDE the same transaction (see v5 / v6), and extend trg_transactions_only_reverse
  whenever you add a column to transactions.
- Respect the `seed` flag (false = empty target that will be filled by Excel import).
- Make data migrations idempotent (safe to re-run after an Excel import from an
  older version).
- Update DataTransferService.tables if the new table is business data, and keep
  insert order parents-first.
- Backups record schema_version; restoring a newer-schema backup is refused.

═══════════════════════════════════════════════════════════════
4. TABLES (v9) — COLUMNS AND CONSTRAINTS
═══════════════════════════════════════════════════════════════

── REFERENCE ──
currencies
  code TEXT PK            3–8 chars, must be uppercase
  name_fa TEXT NN | symbol TEXT NN
  precision INT NN 0..6   (cannot change once journal_lines use it — trigger)
  rate_scale INT NN 0..12
  rounding TEXT NN default 'halfUp'  IN (halfUp, halfEven, down, up)
  is_active INT 0/1 default 1 | sort_order INT default 0
  created_at, updated_at TEXT NN

application_settings
  key TEXT PK | value TEXT NN | updated_at TEXT NN
  Known keys: business.name, business.city, business.address,
  posting.max_backdate_days, posting.allow_negative_cash (legacy, no longer lifts
  the cashbox limit), posting.lock_reconciled_days, reporting.currency,
  backup.auto_enabled, backup.auto_interval_hours, backup.retention_count,
  excel.auto_enabled, excel.auto_interval_hours, excel.auto_retention_count,
  excel.auto_directory (empty = default folder)

sequences
  name TEXT PK | value INT NN default 0 CHECK >= 0
  Transaction numbers use name 'tx.<type>' (e.g. tx.receipt), incremented with
  INSERT OR IGNORE + UPDATE value = value + 1 inside the posting transaction.

── SECURITY ──
roles            id PK AI | code TEXT NN UNIQUE | name_fa TEXT NN | is_system 0/1
permissions      code TEXT PK | description_fa TEXT NN
role_permissions role_id → roles ON DELETE CASCADE,
                 permission_code → permissions ON DELETE CASCADE, PK(role_id, permission_code)
users
  id PK AI | username TEXT NN UNIQUE COLLATE NOCASE | display_name TEXT NN
  role_id → roles NN
  password_hash, password_salt TEXT, password_iterations INT  (nullable; PBKDF2-
    HMAC-SHA256, 120 000 iterations when set)
  is_active 0/1 | failed_attempts INT default 0 | locked_until TEXT
  phone TEXT (v4) | created_at, updated_at TEXT NN

── PARTIES ──
customers
  id PK AI | code TEXT NN UNIQUE (C-NNNN) | name TEXT NN (trim not empty)
  phone, id_document, address, notes TEXT
  status TEXT NN default 'active' IN (active, inactive, anonymized)
  is_walk_in 0/1 — exactly one row can be 1 (partial unique ux_customers_walk_in)
  legacy_id TEXT UNIQUE | created_at, updated_at TEXT NN
  Indexes: ix_customers_name (NOCASE), ix_customers_phone
  No DELETE (trigger) — deactivate or anonymize.

cash_drawers
  id PK AI | code TEXT NN UNIQUE (D-NNNN) | name_fa TEXT NN | is_active 0/1 | created_at
  Business rule (app-level, since v9): only drawer id 1 «صندوق اصلی» is used.
  Creating another drawer → cashbox.single; posting to another → cashbox.nonMainDrawer.

── CHART OF ACCOUNTS ──
accounts
  id PK AI | code TEXT NN UNIQUE | name_fa TEXT NN
  type IN (asset, liability, equity, revenue, expense, clearing)
  normal_side IN (debit, credit)
  role IN (control, cash, customer, openingEquity, exchangePosition, feeRevenue,
           spreadRevenue, operatingExpense, cashOverShort, adjustment)
  currency_code → currencies (optional; accounts are multi-currency in practice)
  parent_id → accounts | customer_id UNIQUE → customers | drawer_id UNIQUE → cash_drawers
  is_active 0/1 | is_system 0/1 | created_at
  CHECK (role = 'customer') = (customer_id IS NOT NULL)
  CHECK (role = 'cash')     = (drawer_id IS NOT NULL)
  ux_accounts_singleton_role: one account per role except control/cash/customer
  Triggers: no DELETE; identity (code, role, type, normal_side, customer_id,
  drawer_id) cannot change.

Seeded chart:
  1000 دارایی‌ها asset/debit control
    1100 صندوق‌ها asset/debit control
      1100-0001 صندوق اصلی asset/debit cash (drawer 1)
  2000 بدهی‌ها liability/credit control
    2100 حسابات مشتریان liability/credit control
      2100-NNNN one per customer (role customer), 2100-0001 = walk-in
  3000 سرمایه equity/credit control
    3100 سرمایه اولیه صرافی openingEquity
    3200 اصلاحات مالی مجاز adjustment
    3300 موقعیت ارزی (حساب تبادله) clearing/credit exchangePosition
  4000 عواید revenue/credit control
    4100 کمیشن و فیس تبادله feeRevenue
    4200 عواید تفاوت نرخ (رزرو) spreadRevenue (unused)
  5000 مصارف expense/debit control
    5100 مصارف عملیاتی operatingExpense
    5200 کسر و اضافه صندوق cashOverShort

── RATES ──
exchange_rates (history, append style)
  id PK AI | base_currency, quote_currency → currencies NN, CHECK base <> quote
  buy_rate, sell_rate TEXT NN | convention TEXT default 'BASE_TO_QUOTE'
  effective_at TEXT NN | created_by → users | created_at
  ix_rates_pair (base, quote, effective_at DESC, id DESC) — latest rate = first row

── TRANSACTIONS (business header) ──
transactions
  id PK AI | uuid TEXT NN UNIQUE (12-char Crockford base32 key)
  reference_no TEXT NN UNIQUE (PREFIX-NNNN, per type)
  document_no TEXT (v6, indexed) — number the deal is known by; an edit's
    replacement inherits it
  type IN (receipt, payment, buy, sell, openingCash, openingCustomer,
           cashAdjustment, customerAdjustment, expense, reversal)
  status IN (posted, reversed)
  customer_id → customers | drawer_id → cash_drawers
  effective_date TEXT NN (GLOB YYYY-MM-DD)
  created_at, posted_at TEXT NN | created_by → users NN | description TEXT
  source_currency → currencies, source_amount_minor INT > 0
  dest_currency → currencies,   dest_amount_minor INT > 0
  rate TEXT, rate_convention TEXT
  source_settlement, dest_settlement, fee_settlement IN (cash, customer)
  fee_currency → currencies, fee_amount_minor INT > 0
  signed_amount_minor INT
  reverses_transaction_id UNIQUE → transactions
  reversed_by_transaction_id UNIQUE → transactions
  reason TEXT | idempotency_key TEXT NN UNIQUE
  CHECK (type = 'reversal') = (reverses_transaction_id IS NOT NULL)
  CHECK buy/sell need rate + source + dest currencies, source <> dest
  Indexes: ix_tx_effective(effective_date,id), ix_tx_customer(customer_id,
  effective_date), ix_tx_type(type,effective_date), ix_tx_status(status)

Reference prefixes:
  receipt RCP | payment PAY | buy BUY | sell SEL | openingCash OPC |
  openingCustomer OPA | cashAdjustment ADC | customerAdjustment ADA |
  expense EXP | reversal REV | v9 consolidation CBX
Idempotency key forms: random 12-char key; edit reversal '<key>-R';
  reconciliation 'REC-<recordId>-<attempt>'; legacy import 'LEG-<fp8>-...';
  v9 'cashbox-v9-<drawerId>-<currency>'.

── LEDGER ──
journal_entries   id PK AI | transaction_id UNIQUE NN → transactions
                  effective_date, posted_at TEXT NN | description
                  Exactly one entry per transaction. Immutable (no UPDATE/DELETE).
journal_lines
  id PK AI | journal_entry_id → journal_entries NN | line_no INT NN
  account_id → accounts NN | currency_code → currencies NN
  debit_minor, credit_minor INT NN default 0, both >= 0
  CHECK exactly one side > 0 | UNIQUE (journal_entry_id, line_no)
  effective_date TEXT NN | memo TEXT
  Indexes: ix_lines_account(account_id, currency_code, effective_date),
           ix_lines_currency(currency_code, effective_date), ix_lines_entry
  Immutable (no UPDATE/DELETE).
  Per-currency balance (Σdebit = Σcredit per entry per currency) is enforced by
  PostingRules before insert — NOT by the database.

── OPENINGS / CORRECTIONS / RECONCILIATION ──
opening_balances
  id PK AI | kind IN (cash, customer) | drawer_id → cash_drawers | customer_id → customers
  currency_code NN | signed_amount_minor INT NN <> 0
  transaction_id UNIQUE NN → transactions | is_active 0/1 | created_at
  CHECK kind='cash' ⇔ drawer_id set; kind='customer' ⇔ customer_id set
  ux_opening_customer: one active opening per customer + currency
  ix_opening_cash (v7, non-unique): many capital injections per drawer + currency
  Reversing an opening sets is_active = 0 so it can be entered again.

transaction_corrections (v2)
  id PK AI | original_transaction_id, reversal_transaction_id,
  replacement_transaction_id — each UNIQUE NN → transactions
  reason TEXT NN (trim not empty) | created_by → users NN | created_at
  Immutable (no UPDATE/DELETE). One edit = reverse original + post replacement,
  atomically.

reconciliation_records
  id PK AI | drawer_id NN | currency_code NN | business_date TEXT NN
  opening_minor, inflow_minor (>=0), outflow_minor (>=0), expected_minor,
  counted_minor, difference_minor INT NN
  CHECK expected = opening + inflow − outflow
  CHECK difference = counted − expected
  status IN (open, closed, void) | adjustment_transaction_id → transactions
  notes | created_by NN, created_at | closed_by, closed_at
  ux_reconciliation_scope: one non-void record per (drawer, currency, date)
  Trigger: a closed record can only go back to open, with the same counted and
  expected values. A closed day locks postings dated on/before it for that
  drawer + currency (when posting.lock_reconciled_days = 1).

── AUDIT / OPERATIONS ──
audit_logs (append-only, no UPDATE/DELETE)
  id PK AI | occurred_at NN | actor_user_id → users | action NN (e.g.
  transaction.post, customer.update, setting.update, backup.restore)
  entity_type NN | entity_id TEXT | transaction_id → transactions
  outcome IN (success, failure) | reason | before_json | after_json | message
  Never store passwords, passcodes, or hashes.
  Indexes: ix_audit_time, ix_audit_entity(entity_type, entity_id)

backup_history
  id | kind IN (manual, auto, pre_restore, pre_migration) | file_path NN
  created_at NN | schema_version INT NN | size_bytes INT NN | sha256 TEXT NN

excel_export_history (v3)
  id | file_path NN | created_at NN | outcome IN (success, failure)
  size_bytes | transactions INT | message | index on created_at

legacy_import_runs
  id | source_fingerprint NN | started_at NN | finished_at
  status IN (running, verified, failed, rolled_back) | summary_json
  ux_legacy_verified_run: a fingerprint can be verified only once
migration_issues
  id | run_id → legacy_import_runs NN | severity IN (info, warning, error)
  code NN | source NN | source_ref | message NN | raw_json | created_at NN

schema_migrations (version PK, name, applied_at)

═══════════════════════════════════════════════════════════════
5. RELATIONSHIPS (ERD SUMMARY)
═══════════════════════════════════════════════════════════════
currencies 1─* accounts(optional), exchange_rates(base/quote), journal_lines,
  transactions(source/dest/fee), opening_balances, reconciliation_records
roles 1─* users; roles *─* permissions via role_permissions
customers 1─1 accounts (role customer); cash_drawers 1─1 accounts (role cash)
accounts 1─* accounts (parent)
users 1─* transactions.created_by, exchange_rates.created_by, audit_logs,
  reconciliation_records.created_by/closed_by, transaction_corrections.created_by
transactions 1─1 journal_entries 1─* journal_lines *─1 accounts
transactions 1─0..1 transactions (reverses / reversed_by)
transactions 1─0..1 opening_balances; 0..1 reconciliation adjustment
transaction_corrections links 3 transactions (original, reversal, replacement)
legacy_import_runs 1─* migration_issues

═══════════════════════════════════════════════════════════════
6. TRIGGERS (database-level guards)
═══════════════════════════════════════════════════════════════
trg_journal_lines_no_update / _no_delete     ledger lines immutable
trg_journal_entries_no_update / _no_delete   entries immutable
trg_transactions_no_delete                   no deletion
trg_transactions_only_reverse                only posted → reversed, setting
                                             reversed_by once (v6 version also
                                             guards document_no)
trg_corrections_no_update / _no_delete       corrections immutable (v2)
trg_audit_no_update / _no_delete             audit append-only
trg_customers_no_delete, trg_accounts_no_delete
trg_accounts_identity                        account identity immutable
trg_currency_precision                       precision frozen once used
trg_reconciliation_closed                    closed → only reopen

Who may change what (mutability matrix — DB guard + the only service that writes):
  Table                    INSERT by                        UPDATE allowed                         DELETE
  currencies               seed, CatalogService             name/symbol/active/order (precision    no code path
                                                            frozen once used)
  application_settings     seed, CatalogService.setSetting  value, updated_at                      no
  sequences                PostingService                   value + 1 only                         no
  roles/permissions/       seed (+ permissions re-added     no code path                           cascade only
    role_permissions         on Excel import)
  users                    seed (owner id 1)                display_name, phone, failed_attempts,  no
                                                            locked_until, password_* (Security)
  customers                CustomerService (id = MAX+1)     profile fields, status; anonymize      trigger blocks
                                                            wipes PII (only when all positions 0)
  cash_drawers             seed (create → cashbox.single)   name_fa, is_active                     no
  accounts                 seed, CustomerService            name_fa, is_active only (identity      trigger blocks
                                                            trigger)
  exchange_rates           RateService                      none (history)                         no
  transactions             PostingService, v9               posted → reversed once (trigger)       trigger blocks
  journal_entries/lines    PostingService, v9               never (trigger)                        trigger blocks
  opening_balances         PostingService                   is_active 1 → 0 on reversal            no
  transaction_corrections  PostingService (edit)            never (trigger)                        trigger blocks
  reconciliation_records   ReconciliationService            while open: recount overwrites the     no (void
                                                            figures + clears adjustment link;     instead)
                                                            link adjustment; open→closed→open;
                                                            open→void
  audit_logs               AuditWriter                      never (trigger)                        trigger blocks
  backup_history           BackupService                    never                                  no (replaced
  excel_export_history     DataTransferService              never                                  on swap)
  legacy_import_runs       LegacyMigrationService           status/finished_at/summary_json        no
  migration_issues         LegacyMigrationService           never                                  no

═══════════════════════════════════════════════════════════════
7. WRITE PATH (how rows are created)
═══════════════════════════════════════════════════════════════
UI builds a command with an idempotency key → PostingService.post(command, actor):
 1. Check permission (Permissions codes below).
 2. Existing idempotency_key → return that transaction (no duplicate).
 3. Validate date: no future, within posting.max_backdate_days, not in a closed
    reconciled day.
 4. PostingRules builds the journal and checks per-currency balance + walk-in rules.
 5. ONE SQLite transaction: resolve accounts, cashbox check (cash.insufficient —
    no withdrawal may exceed the pooled cashbox balance, no settings override),
    next reference from sequences, insert transactions → journal_entries →
    journal_lines → opening_balances (if opening) → audit_logs.
 6. After commit → LedgerEvents → AppSession.revision++ → pages reload.
Reversal: new 'reversal' row mirroring every line, then UPDATE original to reversed.
Edit: transaction_corrections + reversal + replacement in one transaction.
Widgets never write financial rows directly.

Permissions: transactions.post, transactions.reverse, adjustments.post,
opening_balances.post, customers.manage, rates.manage, reconciliation.perform,
reconciliation.reopen, reports.view, audit.view, backup.create, backup.restore,
settings.manage. Seeded roles: admin (all), cashier, accountant, auditor.

═══════════════════════════════════════════════════════════════
8. READ PATH / KEY QUERIES
═══════════════════════════════════════════════════════════════
All from journal_lines (LedgerQueries), always per currency, never summed across
currencies:
- Cashbox balance (cur) = Σ(debit − credit) on the cash account (1100-0001)
- Customer position (cur) = Σ(credit − debit) on 2100-<id>;
  positive = exchange owes customer (طلب), negative = customer owes (بدهی)
- Exchange position = balance of 3300 per currency
- Trial balance, general ledger (running balance), income/expense (4xxx/5xxx),
  exchange activity (count, volumes, min/max rate — no invented profit)
Integrity check (integrityProblems): unbalanced entry per currency, transaction
without journal entry, status vs reversed_by mismatch, PRAGMA foreign_key_check.
Ledger fingerprint: counts of transactions / journal_lines / customers + Σdebit
and Σcredit per currency — used to verify backup restore and Excel import.

Reference SQL (match these shapes when writing new queries):
  -- cashbox balance per currency
  SELECT l.currency_code, SUM(l.debit_minor - l.credit_minor) AS cash
  FROM journal_lines l JOIN accounts a ON a.id = l.account_id
  WHERE a.role = 'cash' AND a.drawer_id = 1 AND l.effective_date <= :asOf
  GROUP BY l.currency_code;

  -- customer position per currency (+ = exchange owes customer)
  SELECT l.currency_code, SUM(l.credit_minor - l.debit_minor) AS pos
  FROM journal_lines l JOIN accounts a ON a.id = l.account_id
  WHERE a.customer_id = :customerId GROUP BY l.currency_code;

  -- unbalanced entries (must return nothing)
  SELECT e.transaction_id, l.currency_code,
         SUM(l.debit_minor) - SUM(l.credit_minor) AS diff
  FROM journal_lines l JOIN journal_entries e ON e.id = l.journal_entry_id
  GROUP BY e.id, l.currency_code HAVING diff <> 0;

  -- latest rate for a pair
  SELECT * FROM exchange_rates WHERE base_currency = :b AND quote_currency = :q
  ORDER BY effective_at DESC, id DESC LIMIT 1;

═══════════════════════════════════════════════════════════════
9. SEED DATA (fresh database, v1 with seed=true)
═══════════════════════════════════════════════════════════════
Currencies: AFN افغانی ؋ (2, scale 6), USD دالر $ (2, 6), EUR یورو € (2, 6),
  IRT تومان T (0, 8), PKR کالدار ₨ (2, 6); all halfUp, sort 1–5.
Permissions (13) + roles admin مدیر, cashier صندوقدار, accountant محاسب, auditor ممیز.
User id 1 'owner' «مالک», admin role, no password (device protected by app lock).
Drawer id 1 D-0001 «صندوق اصلی». Walk-in customer id 1 C-0001 «مشتری متفرقه».
Chart of accounts in section 4.
Settings: business.name «صرافی حدید», posting.lock_reconciled_days 1,
  posting.max_backdate_days 31, posting.allow_negative_cash 0, reporting.currency AFN,
  backup.auto_enabled 1 / interval 24 / retention 30,
  excel.auto_enabled 0 / interval 24 / retention 30.

═══════════════════════════════════════════════════════════════
10. BACKUP, RESTORE, EXCEL TRANSFER, CLEAR
═══════════════════════════════════════════════════════════════
- Backup: VACUUM INTO a snapshot file + manifest (schema_version, size, sha256),
  logged in backup_history. Restore: stage, verify, take a pre_restore safety
  backup, swap the live file, roll back on failure; newer schema refused.
- Excel export: one sheet per table in DataTransferService.tables order:
  currencies, application_settings, sequences, roles, permissions,
  role_permissions, users, customers, cash_drawers, accounts, exchange_rates,
  transactions, journal_entries, journal_lines, opening_balances,
  reconciliation_records, transaction_corrections, audit_logs
  + 'info' sheet (app, format_version 1, schema_version, exported_at, fingerprint).
  Excluded: users.password_hash/salt/iterations/failed_attempts/locked_until.
  Dates written in Solar Hijri (Shamsi); converted back on import.
  Not exported: backup_history, excel_export_history, legacy_import_runs,
  migration_issues, schema_migrations.
- Excel import: never merges. Builds a separate staging DB (seed=false), checks
  required sheets and ledger invariants + fingerprint, re-runs identifier /
  document-number normalization, then swaps through BackupService.replaceLive.
- Clear: swaps in a freshly seeded DB, keeping exchange info, posting policies,
  and currency definitions.

═══════════════════════════════════════════════════════════════
11. SHARED PREFERENCES (second store — UI + app lock only)
═══════════════════════════════════════════════════════════════
Windows SharedPreferences file (shared_preferences.json in the app support folder).
Nothing financial is stored here. NOT included in backups, Excel export, or clear.
  Key                        Type    Values / meaning
  sidebar_collapsed          bool    rail collapsed
  theme_mode                 string  light | dark
  dark_palette               string  dark (lime) | hadid
  selected_drawer_id         int     last chosen drawer (legacy, single cashbox now)
  reduced_motion             —       key defined, not read (always false)
  calendar_type              —       key defined, not read (always solar)
  app_lock_enabled           bool
  app_lock_method            string  passcode | pattern (pattern = "1-5-9-…")
  app_lock_length            int     digits / dots (lock disabled if < 4)
  app_lock_salt, app_lock_hash                 salted hash of "lock:<secret>"
  app_lock_recovery_salt, app_lock_recovery_hash  hash of "recovery:<normalized code>"
  app_lock_biometric         bool    Windows Hello unlock
  locale                     —       removed on every start (fa only)
App lock hashing via AppLockCrypto.hash in an isolate; constant-time compare;
5 wrong tries → 20 s cooldown (in memory only). Idle lock after 10 minutes.
The lock is DISABLED on read if any of salt/hash/recovery salt/recovery hash is
missing. Disable removes all app_lock_* keys.

═══════════════════════════════════════════════════════════════
12. FILES ON DISK
═══════════════════════════════════════════════════════════════
Backup snapshot   backups/hadid_backup_<jalali yyyymmdd>_<hhmmss>_<kind>[_n].db
                  kind = manual | auto | pre_restore | pre_migration
Backup manifest   same name, .manifest.json:
                  { format_version: 1, app: "hadid_money_exchange",
                    schema_version, created_at (UTC ISO), kind, sha256,
                    size_bytes, fingerprint: { transactions, journal_lines,
                    customers, totals: { CUR: { debit, credit } } } }
Verification      SQLite header, manifest app + format, sha256, PRAGMA
                  integrity_check, schema_version (0 = not ours, > latest =
                  refused), integrityProblems, fingerprint == manifest.
Retention         only *_auto[_n].db beyond backup.retention_count are deleted
                  (newest kept by modified time), with their manifests.
Excel export      excel_exports/hadid_auto_<shamsi stamp>[_n].xlsx (auto) or a
                  user-chosen path (manual). Sheets: info + one per table, RTL,
                  column width 22, first row = column names. Auto retention
                  deletes only successful files recorded in excel_export_history
                  beyond excel.auto_retention_count.
Staging / swap    <db>.restore-staging, <db>.import-staging, <db>.clear-staging
                  (deleted afterwards, incl. -wal/-shm/-journal);
                  <db>.pre-restore-<epoch ms> = previous live file, deleted on
                  success, renamed back on failure. replaceLive refuses a staging
                  file that still has -wal/-shm (not closed cleanly).
                  Import / clear keep backup_history + excel_export_history rows.
Legacy temp       %TEMP%/hadid_legacy_*/ copies of legacy files, deleted after read.

═══════════════════════════════════════════════════════════════
13. LEGACY SOURCE DATABASES (old app, import only)
═══════════════════════════════════════════════════════════════
Read by LegacyReader: each file (+ -wal/-shm) is copied to a temp folder and
opened read-only; originals are never touched. Fingerprint = SHA-256 over
(basename + bytes) of every source file.
customers.db (required)
  customers(id TEXT PK, name TEXT, phone TEXT, customersdata TEXT, date TEXT, time TEXT)
  customersdata = JSON list of entries:
    income / currence_income, withdrawa / currence_withdrawa (amount text +
    Persian currency name), dealType (رسید | برد), dealType2 (buy/sell pairing),
    idData (pair id), updatedDate (edited flag), date (Jalali "1405/7/1"), …
  Balance per currency = Σ income − Σ withdrawa (old-app behavior reproduced).
balance.db (optional)
  balance(date, time, currency, systemInventory, fundInventory, calculatedBalance,
          balanceDifference, withdrawal, previousBalanceUpdated, description) — all TEXT
  Latest fundInventory per currency = physical cash count.
removed_data.db (optional)
  removed_data(rowid INTEGER PK AI, id INTEGER, name, idData, dealType, dealType2,
               dealModel, details, date, time, currence_income, income,
               currence_withdrawa, withdrawa, feePrice) — archived only
Currency names: افغانی→AFN, دالر→USD, یورو→EUR, تومان→IRT, کالدار→PKR.
Result in the new DB: customers (legacy_id), openingCash + openingCustomer
transactions (LEG-<fp8>-… keys), legacy_import_runs row, migration_issues
(including every raw row). Empty ledger only; a pre_migration backup first;
rolled back automatically on failure. See docs/07-legacy-migration.md.

═══════════════════════════════════════════════════════════════
14. KNOWN ISSUES / GAPS (fix or keep in mind)
═══════════════════════════════════════════════════════════════
[DOCS OUT OF DATE]
- docs/04-database.md says migrations use PRAGMA user_version and latestVersion = 4.
  Code uses the schema_migrations table and is at v9 (v5–v9 not documented there).
- Docs say walk-in code 'WALK-IN'; v5 renamed it to C-0001.
- Docs list business.city / business.address as defaults; the seed does not insert
  them, and it inserts reporting.currency, which the docs do not list.

[IMMUTABILITY TRIGGER HOLES]
- trg_transactions_only_reverse does not compare rate_convention, source_settlement,
  dest_settlement, fee_settlement, or reason. A raw UPDATE could change those on a
  posted transaction together with the reverse flip. Extend the guard in a new
  migration (and remember the v6 version is the live one).
- trg_reconciliation_closed only compares counted and expected; opening, inflow,
  outflow, notes, and adjustment_transaction_id are not pinned on reopen.

[INVARIANTS ONLY IN APPLICATION CODE]
- Per-currency journal balance is not enforced by SQLite; only PostingRules and
  the integrity check catch an unbalanced entry.
- The single-cashbox rule (only drawer 1) is app-level; cash_drawers still allows
  many rows, and drawer_id columns stay in transactions / opening_balances /
  reconciliation_records.
- journal_lines.effective_date and journal_entries.effective_date duplicate
  transactions.effective_date with no check that they match.
- exchange_rates.buy_rate / sell_rate are TEXT with no numeric or positivity check.
- Timestamps (*_at) have no format CHECK (only effective_date has a GLOB).

[CONVENTION DRIFT]
- v9 consolidation rows use reference CBX-NNNN with type cashAdjustment (normal
  prefix is ADC), signed_amount_minor 0, an idempotency key outside the Ids
  conventions, and no audit_logs row.
- accounts.currency_code exists but accounts are multi-currency; it is effectively
  unused.
- Account 4200 spreadRevenue is seeded but reserved (no postings).
- users.password_* nullable: owner has no password; staff logins are not active yet.

[MISSING INDEXES (check before large data)]
- No index on transactions.drawer_id, audit_logs.transaction_id,
  reconciliation_records.adjustment_transaction_id, or exchange_rates.created_by.
  (reverses / reversed_by and opening_balances.transaction_id are covered by their
  UNIQUE indexes.)

[OUTSIDE-SQLITE GAPS]
- App-lock secrets and UI prefs live only in shared_preferences.json. Restoring a
  backup or importing Excel on another PC does not bring the app lock along, and
  deleting that file silently turns the lock off.
- selected_drawer_id is still stored although only the main cashbox is allowed;
  reduced_motion and calendar_type keys are defined but never read.
- Backup .db files and Excel exports are not encrypted; they contain all customer
  PII and the full ledger. Protect the backups / excel_exports folders.
- A backup without its .manifest.json fails verification (cannot be restored).

[MUTABLE ROWS WITHOUT A DB GUARD]
- reconciliation_records can be fully overwritten while open (recount), and the
  adjustment link can be set later by a separate UPDATE outside the posting
  transaction (re-linked on retry via the REC-<id>- key prefix).
- customers.id is assigned as MAX(id) + 1 inside the transaction (not the
  AUTOINCREMENT sequence), so the code C-NNNN always equals the row id.
- legacy_import_runs is updated in place (status, finished_at, summary_json).

═══════════════════════════════════════════════════════════════
15. HARD RULES WHEN CHANGING THE DATABASE
═══════════════════════════════════════════════════════════════
1. New schema change = new migration file + new SchemaMigration entry. Never edit
   v1–v9.
2. Money stays INTEGER minor units; rates stay decimal TEXT; no REAL columns.
3. Never store a derived balance. Compute from journal_lines.
4. Never UPDATE/DELETE posted transactions, journal rows, corrections, or audit
   rows. Fix by reversal, correction, or adjustment.
5. Every financial write goes through PostingService in one SQLite transaction
   with an audit row and an idempotency key.
6. Keep per-currency separation in every query; never add AFN to USD.
7. Adding a column to transactions → also add it to trg_transactions_only_reverse.
8. Adding a business table → add it to DataTransferService.tables (parents first),
   decide whether it is exported, and check backup / restore / clear still work.
9. Never put passwords, passcodes, or hashes into audit_logs or Excel exports.
10. Run test/integration/* (real SQLite in temp folders), including
    end_to_end_scenario_test.dart, after any schema or posting change.
11. Never put financial data in SharedPreferences; it is outside backups and the
    ledger. Never open or modify the legacy source files in place.
12. A new file-based artifact must go under the app support folder, be cleaned up
    on failure, and (if it is data) be covered by backup / Excel export.

If the user only says "fix the database" without a target:
- Start with: update docs/04-database.md to v9, extend
  trg_transactions_only_reverse to the unguarded columns (new migration v10), and
  add the missing indexes. Ask before changing accounting behavior.
```
