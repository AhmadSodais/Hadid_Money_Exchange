/// Schema version 10: in-app user and role management.
///
/// Registers the `users.manage` permission and grants it to the
/// administrator role, which holds every permission.
library;

const List<String> schemaV10 = [
  '''
  INSERT OR IGNORE INTO permissions (code, description_fa)
  VALUES ('users.manage', 'مدیریت کاربران و نقش‌ها')
  ''',
  '''
  INSERT OR IGNORE INTO role_permissions (role_id, permission_code)
  SELECT id, 'users.manage' FROM roles WHERE code = 'admin'
  ''',
];
