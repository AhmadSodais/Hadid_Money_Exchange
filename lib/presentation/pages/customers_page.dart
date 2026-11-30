import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../application/customer_service.dart';
import '../../application/read_models.dart';
import '../../core/constants/app_routes.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/widgets.dart';
import '../../domain/security/permissions.dart';
import '../session/app_session.dart';
import '../widgets/app_shell.dart';
import '../widgets/exchange_ui.dart';

class CustomersPage extends StatefulWidget {
  const CustomersPage({super.key});

  @override
  State<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends State<CustomersPage> with RevisionReload {
  final _search = TextEditingController();
  bool _includeInactive = false;
  bool _loading = true;
  List<CustomerRecord> _customers = const [];
  Map<int, Map<String, int>> _positions = const {};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Future<void> reload() async {
    final s = session.services;
    final list = await s.customers
        .search(_search.text, includeInactive: _includeInactive, includeWalkIn: true, limit: 500);
    final positions = await s.queries.allCustomerPositions();
    if (!mounted) return;
    setState(() {
      _customers = list;
      _positions = positions;
      _loading = false;
    });
  }

  /// Row number shown in the `#` column: the walk-in (miscellaneous)
  /// customer is not part of the sequence and shows `#` itself; every other
  /// customer is numbered sequentially from 1 in list order (newest first).
  String _rowNumberLabel(int index) {
    if (index < 0 || index >= _customers.length) return '${index + 1}';
    if (_customers[index].isWalkIn) return '#';
    return '${_customers.take(index + 1).where((c) => !c.isWalkIn).length}';
  }

  void _openStatement(CustomerRecord c) => context.go('${AppRoutes.customerStatement}?id=${c.id}');

  Future<void> _onAction(String action, CustomerRecord c) async {
    final s = context.read<AppSession>();
    switch (action) {
      case 'statement':
        _openStatement(c);
      case 'edit':
        await CustomerEditDialog.show(context, existing: c);
      case 'toggle':
        if (c.isActive) {
          final ok = await GfConfirmDialog.show(
            context,
            title: 'غیرفعال کردن مشتری',
            message: '«${c.name}» غیرفعال می‌شود و در جستجوی معاملات نمایش داده نمی‌شود. '
                'حساب‌ها و سوابق او حفظ می‌شوند.',
            confirmLabel: 'غیرفعال کردن',
            cancelLabel: 'انصراف',
            danger: true,
          );
          if (!ok || !mounted) return;
        }
        if (!mounted) return;
        await runAction(
          context,
          () => s.services.customers.setActive(c.id, !c.isActive, s.actor),
          success: c.isActive ? 'مشتری غیرفعال شد.' : 'مشتری فعال شد.',
        );
    }
  }

  /// Plain status text and colour for a customer row, describing the
  /// relationship with the customer in simple words (no amounts shown).
  (String, Color) _statusOf(CustomerRecord c) {
    if (c.isWalkIn) return ('بدون حساب', AppColors.textSecondary);
    if (!c.isActive) {
      return (c.status == 'anonymized' ? 'اطلاعات حذف شده' : 'غیرفعال', AppColors.textMuted);
    }
    final values = (_positions[c.id] ?? const <String, int>{}).values;
    if (values.any((v) => v < 0)) return ('او به ما بدهکار است', AppColors.warning);
    if (values.any((v) => v > 0)) return ('ما به او بدهکاریم', AppColors.success);
    return ('حساب صاف است', AppColors.textSecondary);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSession>();
    final canManage = s.can(Permissions.customersManage);
    return PageScaffold(
      title: 'مشتریان',
      searchController: _search,
      searchHint: 'جستجوی مشتریان…',
      onSearch: (_) => reload(),
      actions: [
        if (canManage)
          GfPrimaryButton(
            label: 'افزودن مشتری',
            icon: Icons.add,
            onPressed: () => CustomerEditDialog.show(context),
          ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LedgerTable(
              title: 'کل مشتریان: ${_customers.length}',
              isLoading: _loading,
              minWidth: 900,
              itemLabel: 'رکورد',
              emptyText: 'مشتری یافت نشد.',
              emptyHint: canManage ? 'برای شروع، «افزودن مشتری» را بزنید.' : null,
              rowNumberLabel: _rowNumberLabel,
              actions: [
                GfMenuFilter<bool>(
                  value: _includeInactive,
                  width: 190,
                  options: const [
                    GfMenuFilterOption(
                      value: false,
                      label: 'مشتریان فعال',
                      icon: Icons.person_outline,
                      subtitle: 'فقط مشتریان فعال',
                    ),
                    GfMenuFilterOption(
                      value: true,
                      label: 'همه مشتریان',
                      icon: Icons.groups_outlined,
                      subtitle: 'همراه با غیرفعال‌ها',
                    ),
                  ],
                  onChanged: (v) {
                    setState(() => _includeInactive = v);
                    reload();
                  },
                ),
              ],
              columns: const [
                LedgerColumn.code(),
                LedgerColumn.primary('نام'),
                LedgerColumn.text('تلفن'),
                LedgerColumn.description('آدرس'),
                LedgerColumn.status(),
                LedgerColumn.actions(),
              ],
              rows: [
                for (final c in _customers)
                  [
                    Text(c.code, style: AppTypography.caption),
                    Text(c.name, style: AppTypography.bodyMedium),
                    _mutedText(c.phone, ltr: true),
                    _mutedText(c.address),
                    _statusText(_statusOf(c)),
                    LedgerRowMenu(
                      onSelected: (a) => _onAction(a, c),
                      items: [
                        gfPopupMenuItem(value: 'statement', label: 'صورت‌حساب'),
                        if (canManage && !c.isWalkIn && c.status != 'anonymized') ...[
                          gfPopupMenuItem(value: 'edit', label: 'ویرایش'),
                          gfPopupMenuItem(
                            value: 'toggle',
                            label: c.isActive ? 'غیرفعال کردن' : 'فعال کردن',
                            danger: c.isActive,
                          ),
                        ],
                      ],
                    ),
                  ],
              ],
              onTapRow: (i) => _openStatement(_customers[i]),
            ),
          ),
        ],
      ),
    );
  }
}

/// Plain table text; a missing value shows a muted dash.
Widget _mutedText(String? value, {bool ltr = false}) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return Text('—', style: AppTypography.body.copyWith(color: AppColors.textMuted));
  return Text(text, textDirection: ltr ? TextDirection.ltr : null, style: AppTypography.body);
}

/// Coloured status label (text only, as in the reference design).
Widget _statusText((String, Color) status) => Text(
      status.$1,
      style: AppTypography.caption.copyWith(
        color: status.$2,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
    );

class CustomerEditDialog extends StatefulWidget {
  const CustomerEditDialog({super.key, this.existing});

  final CustomerRecord? existing;

  static Future<void> show(BuildContext context, {CustomerRecord? existing}) {
    return showDialog<void>(
      context: context,
      builder: (_) => ChangeNotifierProvider.value(
        value: context.read<AppSession>(),
        child: CustomerEditDialog(existing: existing),
      ),
    );
  }

  @override
  State<CustomerEditDialog> createState() => _CustomerEditDialogState();
}

class _CustomerEditDialogState extends State<CustomerEditDialog> {
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _phone = TextEditingController(text: widget.existing?.phone);
  late final _idDoc = TextEditingController(text: widget.existing?.idDocument);
  late final _address = TextEditingController(text: widget.existing?.address);
  late final _notes = TextEditingController(text: widget.existing?.notes);
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _phone, _idDoc, _address, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final s = context.read<AppSession>();
    final input = CustomerInput(
      name: _name.text,
      phone: _phone.text,
      idDocument: _idDoc.text,
      address: _address.text,
      notes: _notes.text,
    );
    setState(() => _saving = true);
    final existing = widget.existing;
    final result = await runAction<Object>(
      context,
      () async => existing == null
          ? await s.services.customers.create(input, s.actor)
          : await s.services.customers.update(existing.id, input, s.actor),
      success: existing == null ? 'مشتری ثبت شد.' : 'مشخصات مشتری ذخیره شد.',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (result != null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    return GfDialogShell(
      icon: existing == null ? Icons.person_add_alt : Icons.edit_outlined,
      iconColor: AppColors.primary,
      title: existing == null ? 'مشتری جدید' : 'ویرایش مشتری',
      subtitle: existing == null
          ? 'برای مشتری در هر ارز حساب جداگانه ساخته می‌شود.'
          : 'کد مشتری: ${existing.code}',
      cancelLabel: 'انصراف',
      onCancel: () => Navigator.of(context).pop(),
      primaryLabel: 'ذخیره',
      primaryIcon: Icons.save_outlined,
      onPrimary: _save,
      saving: _saving,
      maxWidth: 480,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GfTextField(label: 'نام کامل', controller: _name, required: true, autofocus: true),
          const SizedBox(height: 14),
          DialogResponsiveRow(
            children: [
              GfTextField(label: 'شماره تماس', controller: _phone, keyboardType: TextInputType.phone),
              GfTextField(label: 'شماره تذکره / پاسپورت', controller: _idDoc),
            ],
          ),
          const SizedBox(height: 14),
          GfTextField(label: 'آدرس', controller: _address),
          const SizedBox(height: 14),
          GfTextField(label: 'یادداشت', controller: _notes, minLines: 2, maxLines: 3),
        ],
      ),
    );
  }
}
