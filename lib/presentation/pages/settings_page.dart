import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../application/audit_writer.dart';
import '../../application/catalog_service.dart';
import '../../application/firebase_sync.dart';
import '../../application/ledger_queries.dart';
import '../../application/posting_service.dart';
import '../../application/read_models.dart';
import '../../core/constants/app_constants.dart';
import '../../core/constants/app_font.dart';
import '../../core/security/app_offline_mode.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_typography.dart';
import '../../core/utils/app_calendar.dart';
import '../../core/utils/provider_masking.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/money/currency.dart';
import '../../domain/money/currency_catalog.dart';
import '../../domain/money/decimal.dart';
import '../../domain/security/permissions.dart';
import '../../domain/shared/business_date.dart';
import '../../domain/transactions/financial_command.dart';
import '../../infrastructure/backup/backup_service.dart';
import '../format/money_format.dart';
import '../providers/app_settings_provider.dart';
import '../session/app_session.dart';
import '../session/sign_out.dart';
import '../widgets/app_lock_settings_card.dart';
import '../widgets/app_motion.dart';
import '../widgets/app_update_card.dart';
import '../widgets/app_shell.dart';
import '../widgets/exchange_ui.dart';
import '../widgets/firebase_sync_card.dart';
import '../widgets/legacy_import_card.dart';
import '../widgets/order_detail_info_card.dart';
import '../widgets/settings_kit.dart';
import '../widgets/sync_center.dart';
import '../widgets/transaction_actions.dart';
import '../widgets/transaction_detail_dialog.dart';
import '../widgets/user_dialogs.dart';
import '../widgets/user_management_tables.dart';

part 'settings_about_section.dart';

enum _Section {
  exchangeInfo,
  openingCash,
  currencies,
  users,
  appLock,
  backup,
  data,
  system,
  syncCenter,
  legacyImport,
  audit,
  appearance,
  updates,
  about,
  account,
}

/// Kept in code but not offered in the settings navigation.
Set<_Section> get _hiddenSections => {
      _Section.legacyImport,
      _Section.audit,
      _Section.backup,
      _Section.account,
      // Local-only mode: hide cloud sync UI until it is turned back on.
      if (AppOfflineMode.enabled) ...{
        _Section.syncCenter,
        _Section.system,
      },
    };

/// SHA-256 of the password that opens the «سیستم» section.
const _systemPasswordHash = '5dff5208d3135172fdbef2dd19e90fe305e736f79d047bcd012dcc1acf2724e1';

Future<void> _openPath(String path) async {
  try {
    if (Platform.isWindows) {
      await Process.start('explorer', [path]);
    } else {
      await Process.start('xdg-open', [path]);
    }
  } catch (_) {}
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// Most-used first; «سیستم» (protected) last. Hidden sections stay at the end.
  static const _nav = <SettingsNavEntry<_Section>>[
    SettingsNavEntry(_Section.exchangeInfo, Icons.storefront_outlined, 'اطلاعات صرافی'),
    SettingsNavEntry(_Section.currencies, Icons.currency_exchange, 'ارز و صندوق'),
    SettingsNavEntry(_Section.openingCash, Icons.account_balance_wallet_outlined, 'سرمایه اولیه'),
    SettingsNavEntry(_Section.users, Icons.admin_panel_settings_outlined, 'کاربران و نقش‌ها'),
    SettingsNavEntry(_Section.appLock, Icons.lock_outline, 'امنیت برنامه'),
    SettingsNavEntry(_Section.data, Icons.table_view_outlined, 'ورودی و خروجی'),
    SettingsNavEntry(_Section.syncCenter, Icons.cloud_sync_outlined, 'مرکز همگام‌سازی'),
    SettingsNavEntry(_Section.appearance, Icons.palette_outlined, 'ظاهر'),
    SettingsNavEntry(_Section.updates, Icons.system_update_alt_outlined, 'به‌روزرسانی برنامه'),
    SettingsNavEntry(_Section.about, Icons.info_outline, 'درباره برنامه'),
    SettingsNavEntry(_Section.system, Icons.dns_outlined, 'سیستم'),
    SettingsNavEntry(_Section.backup, Icons.folder_outlined, 'پشتیبان‌گیری و بازیابی'),
    SettingsNavEntry(_Section.legacyImport, Icons.move_down, 'انتقال از برنامه قبلی'),
    SettingsNavEntry(_Section.audit, Icons.fact_check_outlined, 'سوابق ممیزی و صحت دفاتر'),
  ];

  final _search = TextEditingController();
  _Section? _selected;
  String _query = '';
  bool _systemUnlocked = false;

  /// Leaving «سیستم» locks it again. Entering it asks for the password in a
  /// dialog; cancelling keeps the current section.
  Future<void> _select(_Section section) async {
    if (section == _Section.system && !_systemUnlocked) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => const _SystemPasswordDialog(),
      );
      if (ok != true || !mounted) return;
      setState(() {
        _systemUnlocked = true;
        _selected = section;
      });
      return;
    }
    setState(() {
      if (section != _Section.system) _systemUnlocked = false;
      _selected = section;
    });
  }
  List<SettingsNavEntry<_Section>> _items = _nav;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _visible(AppSession s, _Section section) => switch (section) {
        _ when _hiddenSections.contains(section) => false,
        _Section.exchangeInfo => s.can(Permissions.settingsManage),
        _Section.data => s.can(Permissions.backupCreate) || s.can(Permissions.backupRestore),
        _Section.system || _Section.syncCenter => s.can(Permissions.settingsManage),
        _Section.openingCash => s.can(Permissions.openingBalancesPost),
        _Section.legacyImport => s.can(Permissions.openingBalancesPost) && s.can(Permissions.backupRestore),
        _Section.audit => s.can(Permissions.auditView),
        _Section.users => s.can(Permissions.usersManage),
        _ => true,
      };

  bool _matches(SettingsNavEntry<_Section> item) =>
      _query.isEmpty || item.label.toLowerCase().contains(_query.toLowerCase());

  void _onSearch(String value) {
    setState(() => _query = value.trim());
    final current = _items.where((n) => n.section == _selected);
    if (_query.isNotEmpty && (current.isEmpty || !_matches(current.first))) {
      for (final item in _items) {
        if (item.section == _Section.system && !_systemUnlocked) continue;
        if (_matches(item)) {
          _select(item.section);
          break;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    _items = _nav.where((n) => _visible(s, n.section)).toList();
    final selected = _items.any((n) => n.section == _selected) ? _selected! : _items.first.section;
    final sync = selected == _Section.syncCenter ? context.watch<FirebaseSync>() : null;

    return PageScaffold(
      title: 'تنظیمات',
      searchController: _search,
      searchHint: 'جستجو در تنظیمات...',
      onSearch: _onSearch,
      actions: [
        if (sync != null && s.can(Permissions.backupCreate)) ...[
          if (sync.status == CloudStatus.conflict &&
              s.can(Permissions.backupRestore))
            GfSecondaryButton(
              label: 'ارسال نسخهٔ محلی',
              icon: Icons.upload_outlined,
              isLoading: sync.busy,
              onPressed: !sync.signedIn || sync.busy
                  ? null
                  : () => runAction(
                        context,
                        () => sync.syncNow(s.actor, keepLocal: true),
                        success: 'نسخهٔ محلی روی سرور ارسال شد.',
                      ),
            ),
          GfPrimaryButton(
            label: 'همگام‌سازی اکنون',
            icon: Icons.cloud_upload_outlined,
            isLoading: sync.busy,
            onPressed: !sync.signedIn || sync.busy
                ? null
                : () => runAction(context, () => sync.syncNow(s.actor),
                    success: 'همگام‌سازی انجام شد.'),
          ),
        ],
      ],
      body: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = SettingsMetrics.of(constraints.maxWidth);
          final nav = SettingsNav<_Section>(
            title: 'بخش‌های تنظیمات',
            items: _items,
            selected: selected,
            query: _query,
            onSelected: _select,
          );
          final content = _SectionReveal(
            // A new key replays the entrance on every section change.
            key: ValueKey(selected),
            child: selected == _Section.syncCenter
              ? const SyncCenter()
              : _SettingsContent(
                  selected: selected,
                  metrics: metrics,
                  systemUnlocked: _systemUnlocked,
                ),
          );
          if (metrics.stackNav) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 160, child: nav),
                SizedBox(height: metrics.gap),
                Expanded(child: content),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: metrics.navWidth, child: nav),
              SizedBox(width: metrics.gap),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }
}

/// Entrance of a settings section, in the same spirit as the app's own
/// entrance after sign-in: the content glides down a little while it fades in
/// and settles to full size.
class _SectionReveal extends StatelessWidget {
  const _SectionReveal({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 560),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, t, child) {
        // The fade ends before the motion so the glide stays visible.
        final opacity = Curves.easeOut.transform((t * 1.6).clamp(0.0, 1.0));
        return Opacity(
          opacity: opacity,
          child: FractionalTranslation(
            translation: Offset(0, -0.05 * (1 - t)),
            child: Transform.scale(
              scale: 0.98 + 0.02 * t,
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

class _SettingsContent extends StatelessWidget {
  const _SettingsContent({
    required this.selected,
    required this.metrics,
    required this.systemUnlocked,
  });

  final _Section selected;
  final SettingsMetrics metrics;
  final bool systemUnlocked;
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    switch (selected) {
      case _Section.openingCash:
        return _CapitalSection(key: ValueKey(selected), metrics: metrics);
      case _Section.currencies:
        return const _CurrenciesTable();
      case _Section.system:
        return systemUnlocked
            ? ListView(children: [FirebaseSyncCard(metrics: metrics)])
            : const SizedBox.shrink();
      case _Section.data:
        return LayoutBuilder(
          builder: (context, constraints) {
            final cards = <Widget>[
              _DataTransferCard(metrics: metrics),
              if (s.can(Permissions.settingsManage)) _AutoExcelExportCard(metrics: metrics),
            ];
            if (constraints.maxHeight < 700) {
              return ListView(
                children: [
                  for (final c in cards) ...[c, SizedBox(height: metrics.gap)],
                  const SizedBox(height: 360, child: _AutoExcelExportHistoryTable()),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final c in cards) ...[c, SizedBox(height: metrics.gap)],
                const Expanded(child: _AutoExcelExportHistoryTable()),
              ],
            );
          },
        );
      case _Section.users:
        return const UsersTableCard();
      default:
        break;
    }
    final sections = switch (selected) {
      _Section.exchangeInfo => [_ExchangeInfoCard(metrics: metrics)],
      _Section.openingCash => [_CapitalSection(metrics: metrics)],
      _Section.currencies => [const SizedBox(height: 520, child: _CurrenciesTable())],
      _Section.users => const [SizedBox(height: 520, child: UsersTableCard())],
      _Section.appLock => [AppLockSettingsCard(padding: metrics.cardPadding)],
      _Section.backup => [
          _BackupCard(metrics: metrics),
          if (s.can(Permissions.settingsManage)) _AutoBackupCard(metrics: metrics),
          const SizedBox(height: 460, child: _BackupHistoryTable()),
          const SizedBox(height: 460, child: _ExcelFileLogTable()),
        ],
      _Section.data => [
          _DataTransferCard(metrics: metrics),
          if (s.can(Permissions.settingsManage)) _AutoExcelExportCard(metrics: metrics),
          const SizedBox(height: 460, child: _AutoExcelExportHistoryTable()),
        ],
      _Section.system => const <Widget>[],
      _Section.syncCenter => const <Widget>[],
      _Section.legacyImport => [LegacyImportCard(metrics: metrics)],
      _Section.audit => [
          _IntegrityCard(metrics: metrics),
          const SizedBox(height: 560, child: _AuditTable()),
        ],
      _Section.appearance => [_AppearanceCard(metrics: metrics)],
      _Section.updates => [AppUpdateCard(padding: metrics.cardPadding)],
      _Section.about => [_AboutCard(metrics: metrics)],
      _Section.account => [_SignOutCard(metrics: metrics), _ChangePasswordCard(metrics: metrics)],
    };

    return ListView.separated(
      key: ValueKey(selected),
      itemCount: sections.length,
      separatorBuilder: (_, _) => SizedBox(height: metrics.gap),
      itemBuilder: (context, i) => sections[i],
    );
  }
}

// ----------------------------------------------------------------- system

/// Password dialog in front of the «سیستم» section. Only the hash of the
/// password lives in the app. Pops `true` when the password is right.
class _SystemPasswordDialog extends StatefulWidget {
  const _SystemPasswordDialog();

  @override
  State<_SystemPasswordDialog> createState() => _SystemPasswordDialogState();
}

class _SystemPasswordDialogState extends State<_SystemPasswordDialog> {
  final _password = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    final raw = _password.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = 'رمز دسترسی را وارد کنید.');
      return;
    }
    final hash = sha256.convert(utf8.encode(raw)).toString();
    if (hash == _systemPasswordHash) {
      Navigator.of(context).pop(true);
      return;
    }
    _password.clear();
    setState(() => _error = 'رمز نادرست است.');
  }

  @override
  Widget build(BuildContext context) {
    return GfDialogShell(
      icon: Icons.lock_outline,
      iconColor: AppColors.primary,
      title: 'سیستم',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(false),
      primaryLabel: 'ورود',
      primaryIcon: Icons.lock_open_outlined,
      onPrimary: _submit,
      maxWidth: 400,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PasswordField(
            controller: _password,
            label: 'رمز دسترسی',
            autofocus: true,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: AppTypography.caption.copyWith(color: AppColors.error)),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------- exchange info

class _ExchangeInfoCard extends StatefulWidget {
  const _ExchangeInfoCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_ExchangeInfoCard> createState() => _ExchangeInfoCardState();
}

class _ExchangeInfoCardState extends State<_ExchangeInfoCard> with RevisionReload {
  final _name = TextEditingController();
  final _city = TextEditingController();
  final _address = TextEditingController();
  final _userName = TextEditingController();
  final _phone = TextEditingController();
  bool _loaded = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _city.dispose();
    _address.dispose();
    _userName.dispose();
    _phone.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final services = session.services;
    final c = services.catalog;
    final name = await c.setting('business.name');
    final city = await c.setting('business.city');
    final address = await c.setting('business.address');
    final profile = await services.security.profile(session.actor.userId);
    if (!mounted) return;
    setState(() {
      _name.text = name ?? '';
      _city.text = city ?? '';
      _address.text = address ?? '';
      _userName.text = profile.displayName;
      _phone.text = profile.phone ?? '';
      _loaded = true;
    });
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      GfToast.error(context, 'نام صرافی را وارد کنید.');
      return;
    }
    if (_userName.text.trim().isEmpty) {
      GfToast.error(context, 'نام کاربری را وارد کنید.');
      return;
    }
    final s = context.read<AppSession>();
    final c = s.services.catalog;
    setState(() => _saving = true);
    await runAction(context, () async {
      await s.services.security.updateProfile(
        s.actor.userId,
        displayName: _userName.text,
        phone: _phone.text,
        actor: s.actor,
      );
      await c.putSetting('business.name', _name.text.trim(), s.actor);
      await c.putSetting('business.city', _city.text.trim(), s.actor);
      await c.putSetting('business.address', _address.text.trim(), s.actor);
    }, success: 'اطلاعات صرافی ذخیره شد.');
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    return SettingsSectionCard(
      icon: Icons.storefront_outlined,
      title: 'اطلاعات صرافی',
      padding: m.cardPadding,
      actions: [
        GfSecondaryButton(label: 'انصراف', icon: Icons.close, onPressed: _saving ? null : reload),
        GfPrimaryButton(
          label: 'ذخیره تغییرات',
          icon: Icons.save_outlined,
          isLoading: _saving,
          onPressed: _loaded && !_saving ? _save : null,
        ),
      ],
      child: !_loaded
          ? const SizedBox(height: 120, child: GfPageLoader())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsTransferGroup(
                  title: 'مشخصات صرافی',
                  children: [
                    SettingsFormRow(
                      gap: m.fieldGap,
                      left: GfTextField(
                        label: 'نام صرافی',
                        prefixIcon: Icons.storefront_outlined,
                        controller: _name,
                        required: true,
                      ),
                      right: GfTextField(
                        label: 'ولایت / شهر',
                        hint: 'مثلاً کابل',
                        prefixIcon: Icons.location_city_outlined,
                        controller: _city,
                      ),
                    ),
                    SizedBox(height: m.fieldGap),
                    GfTextField(
                      label: 'آدرس صرافی',
                      hint: 'ناحیه، سرک، مارکیت، منزل و شماره دکان',
                      prefixIcon: Icons.place_outlined,
                      controller: _address,
                      minLines: 2,
                      maxLines: 3,
                    ),
                  ],
                ),
                SizedBox(height: m.fieldGap * 1.5),
                SettingsTransferGroup(
                  title: 'مشخصات کاربر',
                  children: [
                    SettingsFormRow(
                      gap: m.fieldGap,
                      left: GfTextField(
                        label: 'نام کاربری',
                        prefixIcon: Icons.person_outline,
                        controller: _userName,
                        required: true,
                      ),
                      right: GfTextField(
                        label: 'شماره تماس',
                        hint: 'مثلاً 0700123456',
                        prefixIcon: Icons.phone_outlined,
                        controller: _phone,
                        keyboardType: TextInputType.phone,
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

// ----------------------------------------------------------------- capital

/// One active capital posting. The earliest per drawer and currency is the
/// initial capital; every later one is a capital injection.
class _CapitalEntry {
  const _CapitalEntry(this.tx, {required this.initial});

  final PostedTransaction tx;
  final bool initial;

  int get drawerId => tx.drawerId ?? 0;
  String get currency => tx.sourceCurrency ?? '';
  int get amountMinor => tx.sourceAmountMinor ?? 0;
}

class _CapitalTotal {
  int initialMinor = 0;
  int injectedMinor = 0;
  int injections = 0;

  int get totalMinor => initialMinor + injectedMinor;
}

enum _CapitalAction { details, edit, delete }

/// Capital page: current balance per currency, a single "add capital" action
/// (the form lives in a dialog) and the list of capital documents.
class _CapitalSection extends StatefulWidget {
  const _CapitalSection({super.key, required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_CapitalSection> createState() => _CapitalSectionState();
}

class _CapitalSectionState extends State<_CapitalSection> with RevisionReload {
  bool _loading = true;

  /// Newest first.
  List<_CapitalEntry> _entries = const [];

  @override
  Future<void> reload() async {
    final rows = await session.services.queries.journal(
      const JournalFilter(types: {TransactionType.openingCash}, activeOnly: true),
      limit: 100000,
      newestFirst: false,
    );
    final seen = <(int?, String?)>{};
    final entries = [
      for (final t in rows) _CapitalEntry(t, initial: seen.add((t.drawerId, t.sourceCurrency))),
    ];
    if (!mounted) return;
    setState(() {
      _entries = entries.reversed.toList();
      _loading = false;
    });
  }

  /// Capital per currency, summed over every drawer.
  Map<String, _CapitalTotal> get _totals {
    final totals = <String, _CapitalTotal>{};
    for (final e in _entries) {
      final t = totals.putIfAbsent(e.currency, _CapitalTotal.new);
      if (e.initial) {
        t.initialMinor += e.amountMinor;
      } else {
        t.injectedMinor += e.amountMinor;
        t.injections++;
      }
    }
    return totals;
  }

  Future<void> _run(_CapitalAction action, PostedTransaction t) async {
    switch (action) {
      case _CapitalAction.details:
        await TransactionDetailDialog.show(context, t.id);
      case _CapitalAction.edit:
        await TransactionActions.edit(context, t);
      case _CapitalAction.delete:
        await TransactionActions.delete(context, t);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final m = widget.metrics;
    final totals = _totals;
    final isEmpty = !_loading && _entries.isEmpty;
    void add([Currency? currency]) => _CapitalDialog.show(context, totals: totals, currency: currency);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isEmpty)
          _EmptyCapital(onAdd: add)
        else ...[
          if (totals.isNotEmpty) ...[
            _balances(s, totals, m.gap, add),
            SizedBox(height: m.gap),
          ],
          Expanded(child: _historyTable(s, add)),
        ],
      ],
    );
  }

  Widget _balances(AppSession s, Map<String, _CapitalTotal> totals, double gap, void Function(Currency?) onAdd) {
    final codes = totals.keys.toList()
      ..sort((a, b) => (s.currency(a)?.sortOrder ?? 99).compareTo(s.currency(b)?.sortOrder ?? 99));
    return LayoutBuilder(
      builder: (context, constraints) {
        final itemWidth = constraints.maxWidth < 260 ? constraints.maxWidth : 260.0;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final code in codes)
              SizedBox(
                width: itemWidth,
                child: _BalanceCard(
                  code: code,
                  currency: s.currency(code),
                  total: totals[code]!,
                  onAdd: s.currency(code) == null ? null : () => onAdd(s.currency(code)),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _historyTable(AppSession s, VoidCallback onAdd) {
    return LedgerTable(
      title: 'سوابق سرمایه',
      stackActions: false,
      actions: [
        GfPrimaryButton(label: 'افزودن سرمایه', icon: Icons.add, compact: true, onPressed: onAdd),
      ],
      itemLabel: 'سند',
      minWidth: 720,
      isLoading: _loading,
      emptyText: 'هنوز سرمایه‌ای ثبت نشده است.',
      columns: const [
        LedgerColumn('تاریخ'),
        LedgerColumn('نوع'),
        LedgerColumn('شرح'),
        LedgerColumn('مبلغ', numeric: true),
        LedgerColumn.actions(),
      ],
      rows: [
        for (final e in _entries)
          [
            Text(DateFormatFa.business(e.tx.effectiveDate), style: AppTypography.body),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GfStatusBadge(
                label: e.initial ? 'سرمایه اولیه' : 'افزایش سرمایه',
                color: e.initial ? AppColors.primary : AppColors.success,
                compact: true,
              ),
            ),
            Tooltip(
              message: e.tx.description ?? '',
              child: Text(e.tx.description ?? '—', style: AppTypography.body),
            ),
            AmountText(e.amountMinor, s.currency(e.currency), showName: true),
            LedgerRowMenu(
              onSelected: (v) => _run(_CapitalAction.values.byName(v), e.tx),
              items: [
                gfPopupMenuItem(value: _CapitalAction.details.name, label: 'مشاهده جزئیات'),
                if (TransactionActions.canEdit(e.tx, s))
                  gfPopupMenuItem(value: _CapitalAction.edit.name, label: 'ویرایش'),
                if (TransactionActions.canDelete(e.tx, s))
                  gfPopupMenuItem(value: _CapitalAction.delete.name, label: 'حذف', danger: true),
              ],
            ),
          ],
      ],
      onTapRow: (i) => TransactionDetailDialog.show(context, _entries[i].tx.id),
    );
  }
}

/// One currency: current capital in a compact tile.
class _BalanceCard extends StatelessWidget {
  const _BalanceCard({required this.code, required this.currency, required this.total, required this.onAdd});

  final String code;
  final Currency? currency;
  final _CapitalTotal total;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final symbol = (currency?.symbol.trim().isNotEmpty ?? false) ? currency!.symbol.trim() : code;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: AppRadius.input),
            child: Text(
              symbol,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.ltr,
              style: AppTypography.bodySemiBold.copyWith(
                color: AppColors.primary,
                fontSize: symbol.length > 2 ? 11 : 16,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  currency?.nameFa ?? code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    MoneyFormat.amount(total.totalMinor, currency),
                    textDirection: TextDirection.ltr,
                    style: AppTypography.sectionTitle.copyWith(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (onAdd != null) ...[
            const SizedBox(width: 8),
            GfIconButton(icon: Icons.add, tooltip: 'افزودن سرمایه', size: 32, iconSize: 18, onPressed: onAdd),
          ],
        ],
      ),
    );
  }
}

class _EmptyCapital extends StatelessWidget {
  const _EmptyCapital({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: AppColors.primarySoft, shape: BoxShape.circle),
            child: Icon(Icons.account_balance_wallet_outlined, size: 30, color: AppColors.primary),
          ),
          const SizedBox(height: 16),
          Text('هنوز سرمایه‌ای ثبت نشده', style: AppTypography.sectionTitle),
          const SizedBox(height: 4),
          Text(
            'برای شروع، سرمایه اولیه صرافی را ثبت کنید.',
            style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 20),
          GfPrimaryButton(label: 'ثبت سرمایه اولیه', icon: Icons.add, onPressed: onAdd),
        ],
      ),
    );
  }
}

/// Add capital: pick a currency, type the amount. The first amount of a
/// currency is its initial capital, every later one is an increase.
class _CapitalDialog extends StatefulWidget {
  const _CapitalDialog({required this.totals, this.currency});

  final Map<String, _CapitalTotal> totals;
  final Currency? currency;

  static Future<void> show(
    BuildContext context, {
    required Map<String, _CapitalTotal> totals,
    Currency? currency,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: _CapitalDialog(totals: totals, currency: currency),
      ),
    );
  }

  @override
  State<_CapitalDialog> createState() => _CapitalDialogState();
}

class _CapitalDialogState extends State<_CapitalDialog> {
  final _amount = TextEditingController();
  final _description = TextEditingController();
  final String _key = PostingService.newIdempotencyKey();
  late Currency? _currency = widget.currency ?? context.read<AppSession>().activeCurrencies.firstOrNull;
  BusinessDate _date = BusinessDate.today();
  bool _saving = false;

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    super.dispose();
  }

  _CapitalTotal? get _current => _currency == null ? null : widget.totals[_currency!.code];

  /// Typed amount in minor units, or null while empty / invalid.
  int? get _typedMinor {
    final c = _currency;
    if (c == null) return null;
    final minor = MoneyFormat.tryParse(_amount.text, c);
    return minor != null && minor > 0 ? minor : null;
  }

  Future<void> _save() async {
    final s = context.read<AppSession>();
    final c = _currency;
    final drawer = s.activeDrawers.firstOrNull?.id;
    if (drawer == null || c == null) {
      GfToast.error(context, 'ارز را انتخاب کنید.');
      return;
    }
    final minor = _typedMinor;
    if (minor == null) {
      GfToast.error(context, 'مبلغ معتبر نیست.');
      return;
    }
    final kind = _current != null ? 'افزایش سرمایه' : 'سرمایه اولیه';
    final note = _description.text.trim();
    setState(() => _saving = true);
    final posted = await runAction(
      context,
      () => s.services.posting.post(
        OpeningCashCommand(
          idempotencyKey: _key,
          effectiveDate: _date,
          drawerId: drawer,
          currency: c.code,
          amountMinor: minor,
          description: note.isEmpty ? '$kind ${c.nameFa}' : note,
        ),
        s.actor,
      ),
      success: '$kind ${MoneyFormat.withName(minor, c)} ثبت شد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (posted != null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = _currency;
    final current = _current;
    final injecting = current != null;
    return GfDialogShell(
      icon: injecting ? Icons.add_card_outlined : Icons.account_balance_wallet_outlined,
      iconColor: AppColors.primary,
      title: injecting ? 'افزودن سرمایه' : 'ثبت سرمایه اولیه',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: injecting ? 'افزودن' : 'ثبت',
      primaryIcon: Icons.check,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 440,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CurrencyPicker(value: c, onChanged: (v) => setState(() => _currency = v)),
          const SizedBox(height: 14),
          AmountField(
            controller: _amount,
            label: 'مبلغ ${c?.nameFa ?? ''}'.trim(),
            onChanged: (_) => setState(() {}),
          ),
          if (current != null) ...[
            const SizedBox(height: 12),
            _balanceChange(c, current),
          ],
          const SizedBox(height: 14),
          BusinessDateField(value: _date, onChanged: (d) => setState(() => _date = d)),
          const SizedBox(height: 14),
          GfTextField(label: 'توضیح (اختیاری)', controller: _description),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  /// "Current -> after this deposit" strip, shown once the currency has capital.
  Widget _balanceChange(Currency? c, _CapitalTotal current) {
    final typed = _typedMinor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: AppRadius.input,
      ),
      child: Row(
        children: [
          Icon(Icons.trending_up_rounded, size: 20, color: AppColors.primary),
          const SizedBox(width: 10),
          Text('سرمایه', style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
          const Spacer(),
          Text(
            MoneyFormat.amount(current.totalMinor, c),
            textDirection: TextDirection.ltr,
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
          ),
          if (typed != null) ...[
            const SizedBox(width: 8),
            Icon(Icons.arrow_back_rounded, size: 16, color: AppColors.textMuted),
            const SizedBox(width: 8),
            Text(
              MoneyFormat.amount(current.totalMinor + typed, c),
              textDirection: TextDirection.ltr,
              style: AppTypography.bodySemiBold.copyWith(color: AppColors.success),
            ),
          ],
        ],
      ),
    );
  }
}

// -------------------------------------------------------------- currencies

/// Single-digit settings and a one-word badge; the default flex/status widths
/// leave the headers truncated or the badge floating in empty space.
const double _currencyDigitsWidth = 96;
const double _currencyStatusWidth = 96;

class _CurrenciesTable extends StatelessWidget {
  const _CurrenciesTable();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final canManage = s.can(Permissions.settingsManage);
    final list = s.currencies.values.toList()..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return LedgerTable(
      title: 'ارزها',
      stackActions: false,
      itemLabel: 'ارز',
      minWidth: 680,
      showRowNumbers: false,
      emptyText: 'ارزی تعریف نشده است.',
      actions: [
        if (canManage)
          GfPrimaryButton(label: 'ارز جدید', icon: Icons.add, onPressed: () => _CurrencyDialog.show(context)),
      ],
      columns: [
        const LedgerColumn.code(),
        const LedgerColumn.primary('ارز'),
        const LedgerColumn.text('روش گرد کردن'),
        const LedgerColumn('اعشار مبلغ', numeric: true, width: _currencyDigitsWidth),
        const LedgerColumn('اعشار نرخ', numeric: true, width: _currencyDigitsWidth),
        const LedgerColumn('وضعیت', width: _currencyStatusWidth),
        if (canManage) const LedgerColumn.actions(),
      ],
      rows: [
        for (final c in list)
          () {
            final muted = c.isActive ? null : AppColors.textMuted;
            return [
              Text(
                c.code,
                style: AppTypography.bodySemiBold.copyWith(color: muted),
                textDirection: TextDirection.ltr,
              ),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: c.nameFa, style: AppTypography.bodyMedium.copyWith(color: muted)),
                    if (c.symbol.trim().isNotEmpty)
                      TextSpan(
                        text: '  ${c.symbol.trim()}',
                        style: AppTypography.caption.copyWith(color: AppColors.textMuted),
                      ),
                  ],
                ),
              ),
              Text(_roundingLabel(c.rounding), style: AppTypography.body.copyWith(color: muted ?? AppColors.textSecondary)),
              Text('${c.precision}', style: AppTypography.bodyMedium.copyWith(color: muted)),
              Text('${c.rateScale}', style: AppTypography.bodyMedium.copyWith(color: muted)),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: GfStatusBadge(
                  label: c.isActive ? 'فعال' : 'غیرفعال',
                  color: c.isActive ? AppColors.success : AppColors.textMuted,
                  compact: true,
                ),
              ),
              if (canManage)
                LedgerRowMenu(
                  onSelected: (_) => _CurrencyDialog.show(context, existing: c),
                  items: [gfPopupMenuItem(value: 'edit', label: 'ویرایش')],
                ),
            ];
          }(),
      ],
      onTapRow: canManage ? (i) => _CurrencyDialog.show(context, existing: list[i]) : null,
    );
  }
}

// ----------------------------------------------------------------- drawers

class _DrawersTable extends StatefulWidget {
  const _DrawersTable();

  @override
  State<_DrawersTable> createState() => _DrawersTableState();
}

class _DrawersTableState extends State<_DrawersTable> with RevisionReload {
  Map<int, Map<String, int>> _balances = const {};

  @override
  Future<void> reload() async {
    final queries = session.services.queries;
    final balances = <int, Map<String, int>>{
      for (final d in session.drawers) d.id: await queries.cashBalances(drawerId: d.id),
    };
    if (!mounted) return;
    setState(() => _balances = balances);
  }

  Future<void> _toggle(CashDrawer d) async {
    final s = context.read<AppSession>();
    await runAction(
      context,
      () => s.services.catalog.updateDrawer(d.id, name: d.nameFa, isActive: !d.isActive, actor: s.actor),
      success: d.isActive ? 'صندوق «${d.nameFa}» غیرفعال شد.' : 'صندوق «${d.nameFa}» فعال شد.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final canManage = s.can(Permissions.settingsManage);
    final list = s.drawers;
    return LedgerTable(
      shrinkWrap: true,
      title: 'صندوق اصلی مشترک',
      itemLabel: 'صندوق',
      minWidth: 680,
      showRowNumbers: false,
      emptyText: 'صندوقی تعریف نشده است.',
      actions: const [],
      rowHeightOf: (i) {
        final lines = (_balances[list[i].id] ?? const {}).values.where((v) => v != 0).length;
        return lines <= 1 ? null : 16.0 + lines * 28;
      },
      columns: [
        const LedgerColumn.code(),
        const LedgerColumn.primary('صندوق'),
        const LedgerColumn.description('موجودی'),
        const LedgerColumn('وضعیت', width: _currencyStatusWidth),
        if (canManage) const LedgerColumn.actions(),
      ],
      rows: [
        for (final d in list)
          () {
            final muted = d.isActive ? null : AppColors.textMuted;
            final balances = (_balances[d.id] ?? const {}).entries.where((e) => e.value != 0).toList()
              ..sort((a, b) => (s.currency(a.key)?.sortOrder ?? 99).compareTo(s.currency(b.key)?.sortOrder ?? 99));
            final lines = [
              for (final e in balances)
                (MoneyFormat.amount(e.value, s.currency(e.key)), s.currency(e.key)?.nameFa ?? e.key),
            ];
            return [
              Text(d.code, style: AppTypography.caption.copyWith(color: muted), textDirection: TextDirection.ltr),
              Text(d.nameFa, style: AppTypography.bodyMedium.copyWith(color: muted)),
              lines.isEmpty
                  ? Text('بدون موجودی', style: AppTypography.body.copyWith(color: AppColors.textMuted))
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final l in lines)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(text: l.$1, style: AppTypography.bodySemiBold.copyWith(color: muted)),
                                  TextSpan(
                                    text: '  ${l.$2}',
                                    style: AppTypography.body.copyWith(color: muted ?? AppColors.textSecondary),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: GfStatusBadge(
                  label: d.isActive ? 'فعال' : 'غیرفعال',
                  color: d.isActive ? AppColors.success : AppColors.textMuted,
                  compact: true,
                ),
              ),
              if (canManage)
                LedgerRowMenu(
                  onSelected: (action) {
                    if (action == 'edit') _DrawerDialog.show(context, existing: d);
                    if (action == 'toggle') _toggle(d);
                  },
                  items: [
                    gfPopupMenuItem(value: 'edit', label: 'ویرایش نام'),
                    gfPopupMenuItem(
                      value: 'toggle',
                      label: d.isActive ? 'غیرفعال کردن' : 'فعال کردن',
                      danger: d.isActive,
                    ),
                  ],
                ),
            ];
          }(),
      ],
      onTapRow: canManage ? (i) => _DrawerDialog.show(context, existing: list[i]) : null,
    );
  }
}

class _DrawerDialog extends StatefulWidget {
  const _DrawerDialog({this.existing});

  final CashDrawer? existing;

  static Future<void> show(BuildContext context, {CashDrawer? existing}) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: _DrawerDialog(existing: existing),
      ),
    );
  }

  @override
  State<_DrawerDialog> createState() => _DrawerDialogState();
}

class _DrawerDialogState extends State<_DrawerDialog> {
  late final _name = TextEditingController(text: widget.existing?.nameFa);
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      GfToast.error(context, 'نام صندوق را وارد کنید.');
      return;
    }
    final s = context.read<AppSession>();
    final existing = widget.existing;
    setState(() => _saving = true);
    final ok = await runAction(context, () async {
      if (existing == null) {
        await s.services.catalog.addDrawer(_name.text, s.actor);
      } else {
        await s.services.catalog.updateDrawer(existing.id, name: _name.text, isActive: existing.isActive, actor: s.actor);
      }
      return true;
    }, success: existing == null ? 'صندوق جدید اضافه شد.' : 'نام صندوق ذخیره شد.');
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return GfDialogShell(
      icon: existing == null ? Icons.add_business_outlined : Icons.edit_outlined,
      iconColor: AppColors.primary,
      title: existing == null ? 'صندوق جدید' : 'ویرایش صندوق',
      subtitle: existing == null ? null : 'کد صندوق: ${existing.code}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: 'ذخیره',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 440,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GfTextField(label: 'نام صندوق', controller: _name, required: true, autofocus: true),
        ],
      ),
    );
  }
}

String _roundingLabel(RoundingMode m) => switch (m) {
      RoundingMode.halfUp => 'نیم به بالا',
      RoundingMode.halfEven => 'نیم به زوج (بانکی)',
      RoundingMode.down => 'به سمت صفر',
      RoundingMode.up => 'دور از صفر',
    };

class _CurrencyDialog extends StatefulWidget {
  const _CurrencyDialog({this.existing});

  final Currency? existing;

  static Future<void> show(BuildContext context, {Currency? existing}) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: _CurrencyDialog(existing: existing),
      ),
    );
  }

  @override
  State<_CurrencyDialog> createState() => _CurrencyDialogState();
}

class _CurrencyDialogState extends State<_CurrencyDialog> {
  /// Add mode: the currency picked from the ready-made catalog.
  Currency? _picked;

  /// Edit mode: the display name and the settings that drive calculations.
  late final _name = TextEditingController(text: widget.existing?.nameFa);
  late final _rateScale = TextEditingController(text: '${widget.existing?.rateScale ?? 6}');
  late RoundingMode _rounding = widget.existing?.rounding ?? RoundingMode.halfUp;
  late bool _active = widget.existing?.isActive ?? true;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _rateScale.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final existing = widget.existing;
    final s = context.read<AppSession>();
    final Currency currency;
    if (existing == null) {
      final picked = _picked;
      if (picked == null) {
        GfToast.error(context, 'ارز را از فهرست انتخاب کنید.');
        return;
      }
      final nextOrder = s.currencies.values.fold<int>(0, (m, c) => c.sortOrder > m ? c.sortOrder : m) + 1;
      currency = Currency(
        code: picked.code,
        nameFa: picked.nameFa,
        symbol: picked.symbol,
        precision: picked.precision,
        rateScale: picked.rateScale,
        rounding: picked.rounding,
        sortOrder: nextOrder,
      );
    } else {
      final name = _name.text.trim();
      if (name.isEmpty) {
        GfToast.error(context, 'نام ارز را وارد کنید.');
        return;
      }
      final rateScale = int.tryParse(Decimal.normalizeDigits(_rateScale.text.trim()));
      if (rateScale == null || rateScale < 0 || rateScale > 12) {
        GfToast.error(context, 'اعشار نرخ باید عددی بین ۰ تا ۱۲ باشد.');
        return;
      }
      currency = Currency(
        code: existing.code,
        nameFa: name,
        symbol: existing.symbol,
        // Amounts are stored in minor units; changing this would corrupt them.
        precision: existing.precision,
        rateScale: rateScale,
        rounding: _rounding,
        isActive: _active,
        sortOrder: existing.sortOrder,
      );
    }
    setState(() => _saving = true);
    final ok = await runAction(context, () async {
      if (existing == null) {
        await s.services.catalog.addCurrency(currency, s.actor);
      } else {
        await s.services.catalog.updateCurrency(currency, s.actor);
      }
      return true;
    }, success: 'ارز ذخیره شد.');
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok == true) Navigator.of(context).pop();
  }

  Widget _pill(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.input,
        borderRadius: AppRadius.input,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: AppTypography.caption.copyWith(color: AppColors.textSecondary)),
          const SizedBox(width: 8),
          Text(value, style: AppTypography.bodySemiBold, textDirection: TextDirection.ltr),
        ],
      ),
    );
  }

  Widget _addBody(AppSession s) {
    final available = [
      for (final c in CurrencyCatalog.all)
        if (!s.currencies.containsKey(c.code)) c,
    ];
    final picked = _picked;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GfDropdown<Currency>(
          label: 'ارز',
          hint: 'یک ارز انتخاب کنید',
          prefixIcon: Icons.currency_exchange,
          items: available,
          value: picked,
          searchable: true,
          searchHint: 'جستجوی ارز',
          emptyMessage: 'همه ارزهای فهرست اضافه شده‌اند.',
          labelBuilder: (c) => '${c.nameFa}  (${c.code})',
          onChanged: (c) => setState(() => _picked = c),
        ),
        if (picked != null) ...[
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _pill('کد', picked.code),
              if (picked.symbol.trim().isNotEmpty) _pill('نماد', picked.symbol),
              _pill('اعشار مبلغ', '${picked.precision}'),
              _pill('اعشار نرخ', '${picked.rateScale}'),
            ],
          ),
        ],
      ],
    );
  }

  Widget _editBody(Currency c) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _pill('کد', c.code),
            _pill('اعشار مبلغ', '${c.precision}'),
          ],
        ),
        const SizedBox(height: 16),
        GfTextField(
          label: 'نام ارز',
          controller: _name,
          required: true,
        ),
        const SizedBox(height: 14),
        GfTextField(
          label: 'اعشار نرخ',
          controller: _rateScale,
          required: true,
          autofocus: true,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: 14),
        GfDropdown<RoundingMode>(
          label: 'روش گرد کردن مبلغ محاسبه‌شده',
          items: RoundingMode.values,
          value: _rounding,
          labelBuilder: _roundingLabel,
          onChanged: (m) {
            if (m != null) setState(() => _rounding = m);
          },
        ),
        const SizedBox(height: 14),
        GfToggleCard(
          label: 'فعال',
          value: _active,
          onChanged: (v) => setState(() => _active = v),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final s = context.watch<AppSession>();
    return GfDialogShell(
      icon: existing == null ? Icons.add_card_outlined : Icons.edit_outlined,
      iconColor: AppColors.primary,
      title: existing == null ? 'ارز جدید' : 'ویرایش ارز',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: 'ذخیره',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 440,
      body: existing == null ? _addBody(s) : _editBody(existing),
    );
  }
}

// ------------------------------------------------------------------ backup

class _BackupCard extends StatefulWidget {
  const _BackupCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> with RevisionReload {
  DateTime? _lastBackup;
  bool _busy = false;

  @override
  Future<void> reload() async {
    final history = await session.services.backups.history();
    if (!mounted) return;
    setState(() {
      _lastBackup = history.isEmpty ? null : DateTime.parse(history.first['created_at'] as String);
    });
  }

  Future<void> _create() async {
    setState(() => _busy = true);
    final s = context.read<AppSession>();
    final result = await runAction(context, () => s.services.backups.create(actor: s.actor));
    if (!mounted) return;
    setState(() => _busy = false);
    if (result != null) {
      GfToast.success(context, 'پشتیبان تهیه و تأیید شد: ${p.basename(result.databaseFile.path)}');
      reload();
    }
  }

  Future<String?> _pickBackup() async {
    final s = context.read<AppSession>();
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'انتخاب فایل پشتیبان',
      initialDirectory: s.services.backupDirectory,
      type: FileType.custom,
      allowedExtensions: const ['db'],
      lockParentWindow: true,
    );
    return picked?.files.single.path;
  }

  Future<void> _verify() async {
    final path = await _pickBackup();
    if (path == null || !mounted) return;
    final s = context.read<AppSession>();
    final check = await runAction(context, () => s.services.backups.verify(path));
    if (check == null || !mounted) return;
    await _showVerification(check);
  }

  Future<void> _showVerification(BackupVerification check) {
    final manifest = check.manifest;
    return showDialog<void>(
      context: context,
      builder: (ctx) => GfDialogShell(
        icon: check.isValid ? Icons.verified_outlined : Icons.gpp_bad_outlined,
        iconColor: check.isValid ? AppColors.success : AppColors.error,
        title: check.isValid ? 'پشتیبان معتبر است' : 'پشتیبان معتبر نیست',
        subtitle: p.basename(check.path),
        onCancel: () => Navigator.of(ctx).pop(),
        cancelLabel: 'بستن',
        maxWidth: 480,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (manifest != null)
              OrderDetailSummaryCard(
                rows: [
                  OrderDetailSummaryRow(label: 'زمان تهیه', value: DateFormatFa.dateTime(manifest.createdAt)),
                  OrderDetailSummaryRow(label: 'نوع', value: _kindLabel(manifest.kind)),
                  OrderDetailSummaryRow(label: 'نسخه ساختار', value: '${manifest.schemaVersion}'),
                  OrderDetailSummaryRow(
                    label: 'تعداد معاملات',
                    value: '${manifest.fingerprint['transactions']}',
                    highlight: true,
                  ),
                ],
              ),
            for (final problem in check.problems) ...[
              const SizedBox(height: 10),
              DialogInfoBanner(message: problem, tone: DialogBannerTone.error),
            ],
            if (check.isValid) ...[
              const SizedBox(height: 14),
              const DialogInfoBanner(
                message: 'کنترل صحت فایل و مشخصات آن با موفقیت انجام شد.',
                tone: DialogBannerTone.success,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _restore() async {
    final path = await _pickBackup();
    if (path == null || !mounted) return;
    final s = context.read<AppSession>();
    final check = await runAction(context, () => s.services.backups.verify(path));
    if (check == null || !mounted) return;
    if (!check.isValid) {
      await _showVerification(check);
      return;
    }
    final confirmation = await askReason(
      context,
      title: 'بازیابی پشتیبان',
      message: 'پایگاه داده فعلی با «${p.basename(path)}» '
          '(${DateFormatFa.dateTime(check.manifest!.createdAt)}) جایگزین می‌شود. '
          'پیش از آن یک پشتیبان ایمنی از وضعیت فعلی تهیه می‌شود. '
          'برای ادامه، کلمه «بازیابی» را بنویسید.',
      confirmLabel: 'بازیابی',
    );
    if (confirmation == null || !mounted) return;
    if (confirmation.trim() != 'بازیابی') {
      GfToast.warning(context, 'کلمه تأیید درست نیست؛ بازیابی انجام نشد.');
      return;
    }
    setState(() => _busy = true);
    final ok = await runAction(context, () async {
      await s.services.backups.restore(path, s.actor);
      return true;
    }, success: 'بازیابی انجام شد. پشتیبان ایمنی وضعیت قبلی نگهداری شده است.');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok == true) reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final m = widget.metrics;
    final dir = s.services.backupDirectory;
    final last = _lastBackup;
    final fresh = last != null && DateTime.now().toUtc().difference(last.toUtc()) < const Duration(hours: 24);

    final actions = <Widget>[
      if (s.can(Permissions.backupCreate))
        SettingsTransferAction(
          icon: Icons.backup_outlined,
          title: 'تهیه پشتیبان',
          hint: 'یک نسخه سازگار از کل پایگاه داده همراه با فایل مشخصات و کنترل صحت ساخته می‌شود.',
          buttonLabel: _busy ? 'در حال انجام…' : 'تهیه پشتیبان',
          busy: _busy,
          onPressed: _busy ? null : _create,
        ),
      SettingsTransferAction(
        icon: Icons.verified_outlined,
        title: 'بررسی فایل پشتیبان',
        hint: 'صحت فایل پشتیبان و مشخصات آن بدون تغییر داده‌های فعلی بررسی می‌شود.',
        buttonLabel: 'بررسی فایل پشتیبان',
        onPressed: _busy ? null : _verify,
      ),
      if (s.can(Permissions.backupRestore))
        SettingsTransferAction(
          icon: Icons.restore,
          title: 'بازیابی از پشتیبان',
          hint: 'پایگاه داده فعلی جایگزین می‌شود؛ پیش از آن پشتیبان ایمنی گرفته می‌شود.',
          buttonLabel: 'بازیابی از پشتیبان',
          danger: true,
          onPressed: _busy ? null : _restore,
        ),
    ];

    return SettingsSectionCard(
      icon: Icons.folder_outlined,
      title: 'پشتیبان‌گیری و بازیابی',
      padding: m.cardPadding,
      footer: const SettingsFooterNote(
        'پشتیبان‌ها را مرتب روی حافظه جداگانه (فلش یا دیسک بیرونی) نیز کپی کنید. '
        'اگر کامپیوتر خراب شود، فقط نسخه بیرونی قابل استفاده است.',
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsFormRow(
            gap: m.fieldGap,
            left: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('محل پشتیبان‌ها', style: AppTypography.label),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: GfTextField(
                        key: ValueKey(dir),
                        initialValue: dir,
                        readOnly: true,
                        prefixIcon: Icons.folder_open_outlined,
                      ),
                    ),
                    const SizedBox(width: 8),
                    GfIconButton(
                      icon: Icons.open_in_new,
                      tooltip: 'باز کردن پوشه',
                      size: 48,
                      onPressed: () => _openPath(dir),
                    ),
                  ],
                ),
              ],
            ),
            right: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('آخرین پشتیبان', style: AppTypography.label),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Icon(
                      last != null ? Icons.check_circle : Icons.schedule_outlined,
                      size: 18,
                      color: fresh ? AppColors.success : AppColors.textMuted,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            last == null ? 'هنوز پشتیبانی تهیه نشده است' : DateFormatFa.dateTime(last),
                            style: AppTypography.bodyMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            fresh ? 'پشتیبان به‌روز است' : 'پشتیبان جدید تهیه کنید',
                            style: AppTypography.caption.copyWith(
                              color: fresh ? AppColors.success : AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(height: m.gap),
          SettingsTransferGroup(
            title: 'عملیات پشتیبان',
            children: [DialogResponsiveRow(gap: m.fieldGap, breakpoint: 760, children: actions)],
          ),
          SizedBox(height: m.fieldGap),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: GfSecondaryButton(
              label: 'باز کردن پوشه پشتیبان‌ها',
              icon: Icons.folder_open_outlined,
              onPressed: () => _openPath(dir),
            ),
          ),
        ],
      ),
    );
  }
}

String _kindLabel(String kind) => switch (kind) {
      'manual' => 'دستی',
      'auto' => 'خودکار',
      'pre_restore' => 'ایمنی (قبل از جایگزینی داده‌ها)',
      _ => kind,
    };

class _AutoBackupCard extends StatefulWidget {
  const _AutoBackupCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_AutoBackupCard> createState() => _AutoBackupCardState();
}

class _AutoBackupCardState extends State<_AutoBackupCard> with RevisionReload {
  bool _autoEnabled = true;
  final _interval = TextEditingController();
  final _retention = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _interval.dispose();
    _retention.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final c = session.services.catalog;
    final auto = await c.setting('backup.auto_enabled');
    final interval = await c.setting('backup.auto_interval_hours');
    final retention = await c.setting('backup.retention_count');
    if (!mounted) return;
    setState(() {
      _autoEnabled = auto != '0';
      _interval.text = interval ?? '24';
      _retention.text = retention ?? '30';
    });
  }

  Future<void> _save() async {
    final interval = int.tryParse(Decimal.normalizeDigits(_interval.text.trim()));
    final retention = int.tryParse(Decimal.normalizeDigits(_retention.text.trim()));
    if (interval == null || interval < 1 || retention == null || retention < 1) {
      GfToast.error(context, 'فاصله (ساعت) و تعداد نگهداری باید عدد مثبت باشد.');
      return;
    }
    final s = context.read<AppSession>();
    setState(() => _saving = true);
    await runAction(context, () async {
      await s.services.catalog.putSetting('backup.auto_enabled', _autoEnabled ? '1' : '0', s.actor);
      await s.services.catalog.putSetting('backup.auto_interval_hours', '$interval', s.actor);
      await s.services.catalog.putSetting('backup.retention_count', '$retention', s.actor);
    }, success: 'تنظیمات پشتیبان ذخیره شد.');
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    return SettingsSectionCard(
      icon: Icons.schedule_outlined,
      title: 'پشتیبان خودکار',
      padding: m.cardPadding,
      actions: [
        GfSecondaryButton(label: 'انصراف', icon: Icons.close, onPressed: _saving ? null : reload),
        GfPrimaryButton(
          label: 'ذخیره تغییرات',
          icon: Icons.save_outlined,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GfToggleCard(
            label: 'پشتیبان خودکار',
            subtitle: 'هنگام باز بودن برنامه، در فاصله تعیین‌شده پشتیبان تهیه و نسخه‌های قدیمی خودکار حذف می‌شود.',
            value: _autoEnabled,
            onChanged: (v) => setState(() => _autoEnabled = v),
          ),
          SizedBox(height: m.fieldGap),
          SettingsFormRow(
            gap: m.fieldGap,
            left: GfTextField(
              label: 'هر چند ساعت',
              prefixIcon: Icons.timer_outlined,
              controller: _interval,
              keyboardType: TextInputType.number,
            ),
            right: GfTextField(
              label: 'تعداد نگهداری',
              prefixIcon: Icons.layers_outlined,
              controller: _retention,
              keyboardType: TextInputType.number,
            ),
          ),
        ],
      ),
    );
  }
}

class _BackupHistoryTable extends StatefulWidget {
  const _BackupHistoryTable();

  @override
  State<_BackupHistoryTable> createState() => _BackupHistoryTableState();
}

class _BackupHistoryTableState extends State<_BackupHistoryTable> with RevisionReload {
  List<Map<String, Object?>> _history = const [];
  bool _loading = true;

  @override
  Future<void> reload() async {
    final history = await session.services.backups.history();
    if (!mounted) return;
    setState(() {
      _history = history;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LedgerTable(
      title: 'سوابق پشتیبان',
      subtitle: '۱۰۰ پشتیبان آخر',
      itemLabel: 'پشتیبان',
      isLoading: _loading,
      emptyText: 'هنوز پشتیبانی تهیه نشده است.',
      columns: const [
        LedgerColumn.dateTime(),
        LedgerColumn.text('نوع'),
        LedgerColumn.description('فایل'),
        LedgerColumn.number('حجم'),
      ],
      rows: [
        for (final h in _history)
          [
            Text(DateFormatFa.dateTime(DateTime.parse(h['created_at'] as String))),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GfStatusBadge(
                label: _kindLabel(h['kind'] as String),
                color: switch (h['kind']) {
                  'auto' => AppColors.info,
                  'pre_restore' => AppColors.warning,
                  _ => AppColors.primary,
                },
                compact: true,
              ),
            ),
            Text(p.basename(h['file_path'] as String), style: AppTypography.caption, textDirection: TextDirection.ltr),
            Text('${((h['size_bytes'] as int) / 1024).ceil()} KB', textDirection: TextDirection.ltr),
          ],
      ],
    );
  }
}

String _excelActionLabel(String action) => switch (action) {
      'data.export' => 'خروجی اکسل',
      'data.import' => 'ورودی اکسل',
      'data.clear' => 'پاک کردن داده‌ها',
      _ => action,
    };

class _ExcelFileLogTable extends StatefulWidget {
  const _ExcelFileLogTable();

  @override
  State<_ExcelFileLogTable> createState() => _ExcelFileLogTableState();
}

class _ExcelFileLogTableState extends State<_ExcelFileLogTable> with RevisionReload {
  List<AuditEntry> _entries = const [];
  bool _loading = true;

  @override
  Future<void> reload() async {
    final entries = await session.services.transfer.fileLog();
    if (!mounted) return;
    setState(() {
      _entries = entries;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LedgerTable(
      title: 'سوابق فایل‌های اکسل',
      subtitle: 'خروجی، ورودی و پاک کردن داده‌ها',
      itemLabel: 'عملیات',
      isLoading: _loading,
      emptyText: 'هنوز فایل اکسلی ثبت نشده است.',
      columns: const [
        LedgerColumn('زمان', flex: 2),
        LedgerColumn('عملیات', flex: 2),
        LedgerColumn('فایل', flex: 4),
        LedgerColumn('نتیجه', flex: 1),
      ],
      rows: [
        for (final e in _entries)
          [
            Text(DateFormatFa.dateTime(e.occurredAt)),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GfStatusBadge(
                label: _excelActionLabel(e.action),
                color: switch (e.action) {
                  'data.import' => AppColors.warning,
                  'data.clear' => AppColors.error,
                  _ => AppColors.primary,
                },
                compact: true,
              ),
            ),
            Text(
              e.action == 'data.clear' ? '—' : (e.entityId ?? '—'),
              style: AppTypography.caption,
              textDirection: e.action == 'data.clear' ? null : TextDirection.ltr,
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GfStatusBadge(
                label: e.outcome == 'success' ? 'موفق' : 'ناموفق',
                color: e.outcome == 'success' ? AppColors.success : AppColors.error,
                compact: true,
              ),
            ),
          ],
      ],
    );
  }
}

// ----------------------------------------------------------------- account

class _ChangePasswordCard extends StatefulWidget {
  const _ChangePasswordCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_ChangePasswordCard> createState() => _ChangePasswordCardState();
}

class _ChangePasswordCardState extends State<_ChangePasswordCard> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _repeat = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  void _clear() {
    _current.clear();
    _next.clear();
    _repeat.clear();
  }

  Future<void> _save() async {
    if (_current.text.isEmpty) {
      GfToast.error(context, 'رمز عبور فعلی را وارد کنید.');
      return;
    }
    final problem = passwordProblem(_next.text, _repeat.text);
    if (problem != null) {
      GfToast.error(context, problem);
      return;
    }
    final s = context.read<AppSession>();
    setState(() => _saving = true);
    final done = await runAction<bool>(
      context,
      () async {
        await s.services.security.changeOwnPassword(s.actor, current: _current.text, next: _next.text);
        return true;
      },
      success: 'رمز عبور شما تغییر کرد. دفعه بعد با رمز جدید وارد شوید.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (done == true) _clear();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    return SettingsSectionCard(
      icon: Icons.password_rounded,
      title: 'تغییر رمز عبور',
      padding: m.cardPadding,
      actions: [
        GfSecondaryButton(label: 'پاک کردن', icon: Icons.close, onPressed: _saving ? null : _clear),
        GfPrimaryButton(
          label: 'تغییر رمز',
          icon: Icons.save_outlined,
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PasswordField(controller: _current, label: 'رمز عبور فعلی'),
          SizedBox(height: m.fieldGap),
          SettingsFormRow(
            gap: m.fieldGap,
            left: PasswordField(controller: _next, label: 'رمز جدید', hint: 'حداقل ۶ کاراکتر'),
            right: PasswordField(controller: _repeat, label: 'تکرار رمز جدید', onSubmitted: (_) => _save()),
          ),
        ],
      ),
    );
  }
}

class _SignOutCard extends StatefulWidget {
  const _SignOutCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_SignOutCard> createState() => _SignOutCardState();
}

class _SignOutCardState extends State<_SignOutCard> {
  bool _busy = false;

  Future<void> _run(SessionAction action) async {
    setState(() => _busy = true);
    await runSessionAction(context, action);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    final actor = context.watch<AppSession>().actor;
    return SettingsSectionCard(
      icon: Icons.switch_account_outlined,
      title: 'خروج و تغییر کاربر',
      padding: m.cardPadding,
      actions: [
        GfSecondaryButton(
          label: 'ورود با کاربر دیگر',
          icon: Icons.switch_account_outlined,
          onPressed: _busy ? null : () => _run(SessionAction.switchUser),
        ),
        GfDangerButton(
          label: 'خروج از حساب',
          icon: Icons.logout_rounded,
          isLoading: _busy,
          onPressed: _busy ? null : () => _run(SessionAction.logout),
        ),
      ],
      child: SettingsStatusLine(
        icon: Icons.account_circle_outlined,
        label: 'وارد شده با حساب',
        value: actor.roleName.isEmpty ? actor.displayName : '${actor.displayName} — ${actor.roleName}',
        ok: true,
      ),
    );
  }
}

// ------------------------------------------------------------------- audit

class _IntegrityCard extends StatefulWidget {
  const _IntegrityCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_IntegrityCard> createState() => _IntegrityCardState();
}

class _IntegrityCardState extends State<_IntegrityCard> {
  List<String>? _problems;
  bool _checking = false;

  Future<void> _check() async {
    setState(() => _checking = true);
    final problems = await context.read<AppSession>().services.queries.integrityProblems();
    if (mounted) {
      setState(() {
        _problems = problems;
        _checking = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    final problems = _problems;
    return SettingsSectionCard(
      icon: Icons.fact_check_outlined,
      title: 'سوابق ممیزی و صحت دفاتر',
      padding: m.cardPadding,
      trailing: problems == null
          ? null
          : GfStatusBadge(
              label: problems.isEmpty ? 'دفاتر سالم' : '${problems.length} مشکل',
              color: problems.isEmpty ? AppColors.success : AppColors.error,
            ),
      actions: [
        GfPrimaryButton(
          label: 'بررسی صحت دفاتر',
          icon: Icons.fact_check_outlined,
          isLoading: _checking,
          onPressed: _checking ? null : _check,
        ),
      ],
      footer: const SettingsFooterNote(
        'سوابق ممیزی فقط افزودنی است و قابل ویرایش یا حذف نیست.',
        warning: false,
      ),
      child: problems == null
          ? Text(
              'بررسی می‌کند که هر سند در هر ارز تراز باشد، هر معامله سند داشته باشد و ارجاعات برگشت معتبر باشند.',
              style: AppTypography.subtitle,
            )
          : problems.isEmpty
              ? const InfoBanner(
                  'همه اسناد تراز هستند، هر معامله سند دارد و ارجاعات معتبرند.',
                  tone: BannerTone.success,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < problems.length; i++) ...[
                      if (i > 0) const SizedBox(height: 6),
                      InfoBanner(problems[i], tone: BannerTone.error),
                    ],
                  ],
                ),
    );
  }
}

class _AuditTable extends StatefulWidget {
  const _AuditTable();

  @override
  State<_AuditTable> createState() => _AuditTableState();
}

class _AuditTableState extends State<_AuditTable> with RevisionReload {
  List<AuditEntry> _entries = const [];
  int _total = 0;
  int _page = 1;
  int _pageSize = 20;
  bool _loading = true;

  @override
  Future<void> reload() async {
    final db = session.services.db;
    final total = await AuditWriter.count(db);
    final entries = await AuditWriter.list(db, limit: _pageSize, offset: (_page - 1) * _pageSize);
    if (!mounted) return;
    setState(() {
      _total = total;
      _entries = entries;
      _loading = false;
    });
  }

  void _goTo(int page) {
    setState(() {
      _page = page;
      _loading = true;
    });
    reload();
  }

  @override
  Widget build(BuildContext context) {
    return LedgerTable(
      title: 'سوابق ممیزی',
      subtitle: 'همه عملیات مهم با کاربر، زمان و نتیجه ثبت می‌شود.',
      itemLabel: 'رویداد',
      isLoading: _loading,
      minWidth: 1100,
      page: _page,
      pageSize: _pageSize,
      total: _total,
      onPageChanged: _goTo,
      onPageSizeChanged: (size) {
        if (size == _pageSize) return;
        _pageSize = size;
        _goTo(1);
      },
      emptyText: 'رویدادی ثبت نشده است.',
      columns: const [
        LedgerColumn.dateTime(),
        LedgerColumn.text('عملیات'),
        LedgerColumn.text('کاربر'),
        LedgerColumn.text('موضوع'),
        LedgerColumn.description('توضیح'),
        LedgerColumn.status('نتیجه'),
      ],
      rows: [
        for (final e in _entries)
          [
            Text(DateFormatFa.dateTime(e.occurredAt)),
            Text(hideProviderName(e.action), textDirection: TextDirection.ltr),
            Text(e.actorName ?? '—'),
            Text('${e.entityType} ${e.entityId ?? ''}', textDirection: TextDirection.ltr),
            Tooltip(
              message: e.reason ?? e.message ?? '',
              child: Text(e.reason ?? e.message ?? ''),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: GfStatusBadge(
                label: e.outcome == 'success' ? 'موفق' : 'ناموفق',
                color: e.outcome == 'success' ? AppColors.success : AppColors.error,
                compact: true,
              ),
            ),
          ],
      ],
    );
  }
}

// -------------------------------------------------------------- appearance

class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppSettingsProvider>();
    return SettingsSectionCard(
      icon: Icons.palette_outlined,
      title: 'ظاهر',
      padding: metrics.cardPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final options = [
                for (final variant in AppThemeVariant.values)
                  SettingsThemeOptionTile(
                    variant: variant,
                    selected: app.themeVariant == variant,
                    onSelected: () => app.setThemeVariant(variant),
                  ),
              ];
              if (constraints.maxWidth < 620) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < options.length; i++) ...[
                      if (i > 0) SizedBox(height: metrics.fieldGap),
                      options[i],
                    ],
                  ],
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < options.length; i++) ...[
                      if (i > 0) SizedBox(width: metrics.fieldGap),
                      Expanded(child: options[i]),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------- excel data

class _DataTransferCard extends StatefulWidget {
  const _DataTransferCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_DataTransferCard> createState() => _DataTransferCardState();
}

class _DataTransferCardState extends State<_DataTransferCard> {
  bool _busy = false;

  Future<T?> _run<T>(Future<T> Function() action, {String? success}) async {
    setState(() => _busy = true);
    final result = await runAction(context, action, success: success);
    if (mounted) setState(() => _busy = false);
    return result;
  }

  Future<bool> _confirmWord(String title, String message, String word, String confirmLabel) async {
    final typed = await askReason(
      context,
      title: title,
      message: '$message برای ادامه، کلمه «$word» را بنویسید.',
      confirmLabel: confirmLabel,
    );
    if (typed == null || !mounted) return false;
    if (typed.trim() != word) {
      GfToast.warning(context, 'کلمه تأیید درست نیست؛ عملیات انجام نشد.');
      return false;
    }
    return true;
  }

  Future<void> _export() async {
    final s = context.read<AppSession>();
    final stamp = AppCalendar.formatDate(DateTime.now()).replaceAll('/', '-');
    final picked = await FilePicker.platform.saveFile(
      dialogTitle: 'خروجی اکسل همه داده‌ها',
      fileName: 'hadid_data_$stamp.xlsx',
      type: FileType.custom,
      allowedExtensions: const ['xlsx'],
      lockParentWindow: true,
    );
    if (picked == null || !mounted) return;
    final path = picked.toLowerCase().endsWith('.xlsx') ? picked : '$picked.xlsx';
    final summary = await _run(() => s.services.transfer.exportTo(path, s.actor));
    if (summary == null || !mounted) return;
    GfToast.success(
      context,
      'خروجی اکسل ذخیره شد (${summary['transactions'] ?? 0} معامله، '
      '${summary['customers'] ?? 0} مشتری): ${p.basename(path)}',
    );
  }

  Future<void> _import() async {
    final s = context.read<AppSession>();
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'انتخاب فایل اکسل برای ورود داده‌ها',
      type: FileType.custom,
      allowedExtensions: const ['xlsx'],
      lockParentWindow: true,
    );
    final path = picked?.files.single.path;
    if (path == null || !mounted) return;
    final ok = await _confirmWord(
      'ورودی اکسل',
      'همه داده‌های فعلی برنامه با محتوای «${p.basename(path)}» جایگزین می‌شود. '
          'فایل پیش از جایگزینی کامل بررسی می‌شود و یک پشتیبان ایمنی از وضعیت فعلی گرفته می‌شود.',
      'جایگزینی',
      'ورود داده‌ها',
    );
    if (!ok) return;
    await _run(
      () => s.services.transfer.importFrom(path, s.actor),
      success: 'داده‌ها از فایل اکسل وارد شد. پشتیبان ایمنی وضعیت قبلی نگهداری شده است.',
    );
  }

  Future<void> _clear() async {
    final s = context.read<AppSession>();
    final ok = await _confirmWord(
      'پاک کردن همه داده‌ها',
      'مشتریان، معاملات، نرخ‌ها و سوابق حذف می‌شوند. تنظیمات و ارزها باقی می‌مانند.',
      'پاک کردن',
      'پاک کردن همه داده‌ها',
    );
    if (!ok) return;
    await _run(
      () => s.services.transfer.clearAll(s.actor),
      success: 'همه داده‌ها پاک شد. پشتیبان ایمنی داده‌های قبلی نگهداری شده است.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final canRestore = s.can(Permissions.backupRestore);
    final tiles = <Widget>[
      if (s.can(Permissions.backupCreate))
        _DataActionTile(icon: Icons.file_download_outlined, label: 'خروجی اکسل', busy: _busy, onTap: _busy ? null : _export),
      if (canRestore)
        _DataActionTile(icon: Icons.file_upload_outlined, label: 'ورودی اکسل', danger: true, onTap: _busy ? null : _import),
      if (canRestore)
        _DataActionTile(
          icon: Icons.delete_forever_outlined,
          label: 'پاک کردن همه داده‌ها',
          danger: true,
          onTap: _busy ? null : _clear,
        ),
    ];
    const gap = 12.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tiles.length; i++) ...[if (i > 0) const SizedBox(height: gap), tiles[i]],
            ],
          );
        }
        return Row(
          children: [
            for (var i = 0; i < tiles.length; i++) ...[if (i > 0) const SizedBox(width: gap), Expanded(child: tiles[i])],
          ],
        );
      },
    );
  }
}

/// One-tap data action: icon, label, nothing else.
class _DataActionTile extends StatelessWidget {
  const _DataActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool danger;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.error : AppColors.primary;
    return Opacity(
      opacity: onTap == null && !busy ? 0.55 : 1,
      child: Material(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadius.card,
          hoverColor: color.withValues(alpha: 0.06),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
            decoration: BoxDecoration(
              borderRadius: AppRadius.card,
              border: Border.all(color: danger ? AppColors.dangerZoneBorder : AppColors.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    shape: BoxShape.circle,
                  ),
                  child: busy
                      ? Padding(
                          padding: const EdgeInsets.all(13),
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: color),
                        )
                      : Icon(icon, size: 24, color: color),
                ),
                const SizedBox(height: 10),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodySemiBold.copyWith(color: danger ? AppColors.error : null),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AutoExcelExportCard extends StatefulWidget {
  const _AutoExcelExportCard({required this.metrics});

  final SettingsMetrics metrics;

  @override
  State<_AutoExcelExportCard> createState() => _AutoExcelExportCardState();
}

class _AutoExcelExportCardState extends State<_AutoExcelExportCard> with RevisionReload {
  bool _enabled = false;
  final _interval = TextEditingController();
  final _retention = TextEditingController();

  /// Empty means the default folder.
  String _folder = '';
  bool _saving = false;
  bool _running = false;

  @override
  void dispose() {
    _interval.dispose();
    _retention.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final c = session.services.catalog;
    final enabled = await c.setting('excel.auto_enabled');
    final interval = await c.setting('excel.auto_interval_hours');
    final retention = await c.setting('excel.auto_retention_count');
    final folder = await c.setting('excel.auto_directory');
    if (!mounted) return;
    setState(() {
      _enabled = enabled == '1';
      _interval.text = interval ?? '24';
      _retention.text = retention ?? '30';
      _folder = folder?.trim() ?? '';
    });
  }

  String get _effectiveFolder => _folder.isEmpty ? session.services.excelExportDirectory : _folder;

  Future<void> _pickFolder() async {
    final picked = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'انتخاب پوشه خروجی خودکار اکسل',
      initialDirectory: _effectiveFolder,
      lockParentWindow: true,
    );
    if (picked != null && mounted) setState(() => _folder = picked);
  }

  Future<void> _save() async {
    final interval = int.tryParse(Decimal.normalizeDigits(_interval.text.trim()));
    final retention = int.tryParse(Decimal.normalizeDigits(_retention.text.trim()));
    if (interval == null || interval < 1 || retention == null || retention < 1) {
      GfToast.error(context, 'فاصله (ساعت) و تعداد نگهداری باید عدد مثبت باشد.');
      return;
    }
    final s = context.read<AppSession>();
    setState(() => _saving = true);
    await runAction(context, () async {
      await s.services.catalog.putSetting('excel.auto_enabled', _enabled ? '1' : '0', s.actor);
      await s.services.catalog.putSetting('excel.auto_interval_hours', '$interval', s.actor);
      await s.services.catalog.putSetting('excel.auto_retention_count', '$retention', s.actor);
      await s.services.catalog.putSetting('excel.auto_directory', _folder, s.actor);
    }, success: 'تنظیمات خروجی خودکار اکسل ذخیره شد.');
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _runNow() async {
    final s = context.read<AppSession>();
    setState(() => _running = true);
    final row = await runAction(context, () => s.services.transfer.runAutoExport(actor: s.actor));
    if (!mounted) return;
    setState(() => _running = false);
    if (row == null) return;
    if (row['outcome'] == 'success') {
      GfToast.success(context, 'خروجی اکسل ذخیره شد: ${row['file_path']}');
    } else {
      GfToast.error(context, 'خروجی خودکار اکسل ناکام شد: ${row['message']}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final m = widget.metrics;
    final folder = _effectiveFolder;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(m.cardPadding),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: AppRadius.card,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: AppRadius.input),
                child: Icon(Icons.schedule_outlined, size: 20, color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'خروجی خودکار اکسل',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.sectionTitle,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                _enabled ? 'فعال' : 'غیرفعال',
                style: AppTypography.caption.copyWith(
                  color: _enabled ? AppColors.primary : AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
                activeThumbColor: AppColors.primaryDarkText,
                activeTrackColor: AppColors.primary,
                inactiveThumbColor: AppColors.textSecondary,
                inactiveTrackColor: AppColors.input,
              ),
            ],
          ),
          SizedBox(height: m.fieldGap + 4),
          SettingsFormRow(
            gap: m.fieldGap,
            left: GfTextField(
              label: 'تکرار',
              prefixIcon: Icons.timer_outlined,
              suffix: Text('ساعت', style: AppTypography.caption),
              controller: _interval,
              keyboardType: TextInputType.number,
              enabled: _enabled,
            ),
            right: GfTextField(
              label: 'نگهداری',
              prefixIcon: Icons.layers_outlined,
              suffix: Text('فایل', style: AppTypography.caption),
              controller: _retention,
              keyboardType: TextInputType.number,
              enabled: _enabled,
            ),
          ),
          SizedBox(height: m.fieldGap),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 2, bottom: 6),
            child: Text(
              'پوشه ذخیره فایل‌ها',
              style: AppTypography.caption.copyWith(color: AppColors.textSecondary),
            ),
          ),
          Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: AppColors.input,
              borderRadius: AppRadius.input,
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Icon(Icons.folder_open_outlined, size: 20, color: AppColors.textSecondary),
                const SizedBox(width: 12),
                Expanded(
                  child: Tooltip(
                    message: folder,
                    child: Text(
                      folder,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.right,
                      style: AppTypography.caption.copyWith(
                        color: _folder.isEmpty ? AppColors.textSecondary : AppColors.textPrimary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 20),
                Container(width: 1, height: 24, color: AppColors.border),
                const SizedBox(width: 8),
                _PlainIconAction(icon: Icons.drive_folder_upload_outlined, tooltip: 'تغییر پوشه', onTap: _pickFolder),
                _PlainIconAction(
                  icon: Icons.restart_alt,
                  tooltip: 'بازگشت به پوشه پیش‌فرض',
                  onTap: _folder.isEmpty ? null : () => setState(() => _folder = ''),
                ),
                _PlainIconAction(icon: Icons.open_in_new, tooltip: 'باز کردن پوشه', onTap: () => _openPath(folder)),
              ],
            ),
          ),
          SizedBox(height: m.fieldGap + 6),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (s.can(Permissions.backupCreate))
                  GfSecondaryButton(
                    label: 'اجرای اکنون',
                    icon: Icons.play_arrow_outlined,
                    compact: true,
                    isLoading: _running,
                    onPressed: _running ? null : _runNow,
                  ),
                GfPrimaryButton(
                  label: 'ذخیره',
                  icon: Icons.save_outlined,
                  compact: true,
                  isLoading: _saving,
                  onPressed: _saving ? null : _save,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Borderless small icon action used inside a field-like container.
class _PlainIconAction extends StatelessWidget {
  const _PlainIconAction({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 20,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            icon,
            size: 20,
            color: onTap == null ? AppColors.textMuted : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _AutoExcelExportHistoryTable extends StatefulWidget {
  const _AutoExcelExportHistoryTable();

  @override
  State<_AutoExcelExportHistoryTable> createState() => _AutoExcelExportHistoryTableState();
}

class _AutoExcelExportHistoryTableState extends State<_AutoExcelExportHistoryTable> with RevisionReload {
  List<Map<String, Object?>> _history = const [];
  Set<String> _missing = const {};
  bool _loading = true;

  @override
  Future<void> reload() async {
    final history = await session.services.transfer.autoExportHistory();
    final missing = <String>{
      for (final h in history)
        if (h['outcome'] == 'success' && !await File(h['file_path'] as String).exists()) h['file_path'] as String,
    };
    if (!mounted) return;
    setState(() {
      _history = history;
      _missing = missing;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LedgerTable(
      title: 'سوابق خروجی خودکار اکسل',
      itemLabel: 'خروجی',
      isLoading: _loading,
      minWidth: 720,
      emptyText: 'هنوز خروجی خودکاری انجام نشده است.',
      columns: const [
        LedgerColumn('تاریخ', flex: 2),
        LedgerColumn('وضعیت', flex: 2),
        LedgerColumn('مسیر فایل', flex: 6),
        LedgerColumn('معاملات', flex: 1, numeric: true),
        LedgerColumn('حجم', flex: 1, numeric: true),
        LedgerColumn('', width: LedgerRowMenu.width),
      ],
      rows: [
        for (final h in _history)
          () {
            final path = h['file_path'] as String;
            final ok = h['outcome'] == 'success';
            final missing = _missing.contains(path);
            final size = h['size_bytes'] as int?;
            return [
              Text(DateFormatFa.date(DateTime.parse(h['created_at'] as String))),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Tooltip(
                  message: (h['message'] as String?) ?? '',
                  child: GfStatusBadge(
                    label: !ok ? 'ناموفق' : (missing ? 'حذف شده' : 'موفق'),
                    color: !ok ? AppColors.error : (missing ? AppColors.textMuted : AppColors.success),
                    compact: true,
                  ),
                ),
              ),
              Tooltip(
                message: path,
                child: SelectableText(
                  path,
                  style: AppTypography.caption,
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                ),
              ),
              Text(ok ? '${h['transactions'] ?? 0}' : '—'),
              Text(size == null ? '—' : '${(size / 1024).ceil()} KB', textDirection: TextDirection.ltr),
              LedgerRowMenu(
                onSelected: (value) {
                  if (value == 'folder') _openPath(p.dirname(path));
                  if (value == 'copy') {
                    Clipboard.setData(ClipboardData(text: path));
                    GfToast.success(context, 'مسیر فایل کپی شد.');
                  }
                },
                items: [
                  gfPopupMenuItem(value: 'folder', label: 'باز کردن پوشه'),
                  gfPopupMenuItem(value: 'copy', label: 'کپی مسیر فایل'),
                ],
              ),
            ];
          }(),
      ],
    );
  }
}
