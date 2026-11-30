import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../application/firebase_sync.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/app_calendar.dart';
import '../../core/utils/provider_masking.dart';
import '../../core/widgets/gf_status_badge.dart';
import 'exchange_ui.dart';

class SyncCenter extends StatefulWidget {
  const SyncCenter({super.key});

  @override
  State<SyncCenter> createState() => _SyncCenterState();
}

class _SyncCenterState extends State<SyncCenter> {
  static const _filters = [
    null,
    CloudStatus.pending,
    CloudStatus.synced,
    CloudStatus.failed,
    CloudStatus.conflict,
  ];
  CloudStatus? _filter;

  static String _label(CloudStatus status) => switch (status) {
    CloudStatus.pending => 'در انتظار',
    CloudStatus.synced => 'همگام‌شده',
    CloudStatus.failed => 'ناموفق',
    CloudStatus.conflict => 'تداخل',
    CloudStatus.idle => 'در انتظار اتصال',
  };

  static Color _color(CloudStatus status) => switch (status) {
    CloudStatus.pending => AppColors.warning,
    CloudStatus.synced => AppColors.success,
    CloudStatus.failed => AppColors.error,
    CloudStatus.conflict => AppColors.warning,
    CloudStatus.idle => AppColors.textMuted,
  };

  static String _operation(CloudOperation operation) => switch (operation) {
    CloudOperation.sync => 'همگام‌سازی',
    CloudOperation.replace => 'جایگزینی نسخهٔ ابری',
    CloudOperation.restore => 'بازیابی',
    CloudOperation.clear => 'پاک کردن سرور',
  };

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<FirebaseSync>();
    final all = [
      if (sync.pending)
        const (
          id: '—',
          date: '—',
          reference: '—',
          operation: 'ارسال نسخهٔ محلی',
          status: CloudStatus.pending,
          detail: null as String?,
        ),
      for (final entry in sync.activity)
        (
          id: '${entry.id}',
          date: AppCalendar.formatDate(entry.time),
          reference: _revision(entry.revision),
          operation: _operation(entry.operation),
          status: entry.status,
          detail: entry.message == null ? null : hideProviderName(entry.message!),
        ),
    ];
    final rows = all
        .where((row) => _filter == null || row.status == _filter)
        .toList();
    return DefaultTabController(
      length: _filters.length,
      child: LedgerTable(
        key: ValueKey(_filter),
        title: 'تاریخچه همگام‌سازی',
        subtitle: sync.signedIn
            ? null
            : 'برای همگام‌سازی، ابتدا با اینترنت وارد شوید.',
        itemLabel: 'رکورد',
        pageSize: 9,
        minWidth: 620,
        rowNumberLabel: (index) => rows[index].id,
        emptyText: _filter == null
            ? 'هنوز سابقهٔ همگام‌سازی ثبت نشده است.'
            : 'رکوردی با این وضعیت وجود ندارد.',
        tabs: TabBar(
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          labelColor: AppColors.primary,
          unselectedLabelColor: AppColors.textSecondary,
          indicatorColor: AppColors.primary,
          dividerColor: Colors.transparent,
          onTap: (index) => setState(() => _filter = _filters[index]),
          tabs: [
            for (final status in _filters)
              Tab(
                text:
                    '${status == null ? 'همه' : _label(status)} '
                    '(${status == null ? all.length : all.where((row) => row.status == status).length})',
              ),
          ],
        ),
        columns: const [
          LedgerColumn.date(),
          LedgerColumn.text('نوع'),
          LedgerColumn.reference('رکورد'),
          LedgerColumn.text('عملیات'),
          LedgerColumn.status(),
        ],
        rows: [
          for (final row in rows)
            [
              Text(row.date),
              const Text('دفتر صرافی'),
              Text(row.reference, textDirection: TextDirection.ltr),
              Text(row.operation),
              Tooltip(
                message: row.detail ?? _label(row.status),
                child: GfStatusBadge(
                  label: _label(row.status),
                  color: _color(row.status),
                  compact: true,
                ),
              ),
            ],
        ],
      ),
    );
  }

  static String _revision(String? value) {
    if (value == null) return '—';
    return value.length <= 8 ? value : value.substring(0, 8);
  }
}
