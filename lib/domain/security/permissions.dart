/// Permission codes enforced by application services.
///
/// Every sensitive operation is checked against these codes. Roles bundle
/// permissions and each staff user has exactly one role; both are managed
/// in the app by users holding [usersManage].
abstract final class Permissions {
  static const transactionsPost = 'transactions.post';
  static const transactionsReverse = 'transactions.reverse';
  static const adjustmentsPost = 'adjustments.post';
  static const openingBalancesPost = 'opening_balances.post';
  static const customersManage = 'customers.manage';
  static const ratesManage = 'rates.manage';
  static const reconciliationPerform = 'reconciliation.perform';
  static const reconciliationReopen = 'reconciliation.reopen';
  static const reportsView = 'reports.view';
  static const auditView = 'audit.view';
  static const backupCreate = 'backup.create';
  static const backupRestore = 'backup.restore';
  static const settingsManage = 'settings.manage';
  static const usersManage = 'users.manage';

  static const all = <String, String>{
    transactionsPost: 'ثبت معاملات',
    transactionsReverse: 'برگشت معاملات',
    adjustmentsPost: 'ثبت اصلاحات مالی',
    openingBalancesPost: 'ثبت بیلانس افتتاحیه',
    customersManage: 'مدیریت مشتریان',
    ratesManage: 'مدیریت نرخ‌ها',
    reconciliationPerform: 'اخذ بیلانس روزانه',
    reconciliationReopen: 'بازگشایی روز بسته‌شده',
    reportsView: 'مشاهده گزارش‌ها',
    auditView: 'مشاهده سوابق ممیزی',
    backupCreate: 'تهیه پشتیبان',
    backupRestore: 'بازیابی پشتیبان',
    settingsManage: 'تنظیمات سیستم',
    usersManage: 'مدیریت کاربران و نقش‌ها',
  };

  /// What each permission unlocks in the app, shown next to its checkbox.
  static const hints = <String, String>{
    transactionsPost: 'خرید و فروش ارز، رسید و برد، و ثبت مصارف',
    transactionsReverse: 'ویرایش و حذف (برگشت) اسناد ثبت‌شده',
    adjustmentsPost: 'اصلاح کسر و اضافه صندوق و حساب مشتری',
    openingBalancesPost: 'سرمایه اولیه و بیلانس افتتاحیه مشتریان',
    customersManage: 'افزودن، ویرایش و غیرفعال کردن مشتریان',
    ratesManage: 'ثبت و تغییر نرخ خرید و فروش ارز',
    reconciliationPerform: 'شمارش صندوق و بستن روز',
    reconciliationReopen: 'باز کردن دوباره روزی که بسته شده است',
    reportsView: 'روزنامچه معاملات و گزارش‌ها',
    auditView: 'سوابق ممیزی و بررسی صحت دفاتر',
    backupCreate: 'تهیه پشتیبان و خروجی اکسل',
    backupRestore: 'بازیابی پشتیبان، ورود اکسل و پاک کردن داده‌ها',
    settingsManage: 'اطلاعات صرافی، ارزها، صندوق و تنظیمات خودکار',
    usersManage: 'ساختن کاربر، تعیین نقش، رمز و دسترسی‌ها',
  };

  /// Permissions grouped for display, in display order.
  static const groups = <String, List<String>>{
    'معاملات': [transactionsPost, transactionsReverse, adjustmentsPost, openingBalancesPost],
    'مشتریان و نرخ‌ها': [customersManage, ratesManage],
    'بیلانس روزانه': [reconciliationPerform, reconciliationReopen],
    'گزارش‌ها و ممیزی': [reportsView, auditView],
    'داده‌ها و سیستم': [backupCreate, backupRestore, settingsManage, usersManage],
  };

  /// Code of the seeded administrator role. It always holds every permission.
  static const adminRole = 'admin';

  /// Default permission sets per seeded role code.
  static const roleDefaults = <String, List<String>>{
    adminRole: [
      transactionsPost, transactionsReverse, adjustmentsPost,
      openingBalancesPost, customersManage, ratesManage,
      reconciliationPerform, reconciliationReopen, reportsView, auditView,
      backupCreate, backupRestore, settingsManage, usersManage,
    ],
    'cashier': [
      transactionsPost, customersManage, reconciliationPerform, reportsView,
    ],
    'accountant': [
      transactionsPost, transactionsReverse, adjustmentsPost,
      openingBalancesPost, customersManage, ratesManage,
      reconciliationPerform, reportsView, backupCreate,
    ],
    'auditor': [reportsView, auditView],
  };
}

/// The user on whose behalf an operation runs.
final class Actor {
  const Actor({
    required this.userId,
    required this.displayName,
    required this.permissions,
    this.roleName = '',
  });

  final int userId;
  final String displayName;
  final Set<String> permissions;
  final String roleName;

  bool can(String permission) => permissions.contains(permission);
}
