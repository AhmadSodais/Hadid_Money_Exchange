/// Schema version 11: extra permissions granted to a single user on top of
/// the permissions of their role.
library;

const List<String> schemaV11 = [
  '''
  CREATE TABLE user_permissions (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    permission_code TEXT NOT NULL REFERENCES permissions(code) ON DELETE CASCADE,
    PRIMARY KEY (user_id, permission_code)
  )
  ''',
];
