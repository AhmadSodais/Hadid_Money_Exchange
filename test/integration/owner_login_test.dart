import 'package:flutter_test/flutter_test.dart';
import 'package:hadid_exchange/application/security_service.dart';
import 'package:hadid_exchange/domain/errors/domain_errors.dart';

import '../support/harness.dart';

void main() {
  late Harness h;

  setUp(() async => h = await Harness.create());
  tearDown(() => h.dispose());

  test('the owner signs in with the seeded credentials', () async {
    await h.app.security.ensureOwnerCredentials(username: 'admin', password: 'secret-123');

    final actor = await h.app.security.login('admin', 'secret-123');
    expect(actor.userId, SecurityService.ownerUserId);
  });

  test('a wrong password or unknown user is rejected', () async {
    await h.app.security.ensureOwnerCredentials(username: 'admin', password: 'secret-123');

    await expectLater(h.app.security.login('admin', 'wrong'), throwsA(isA<AuthorizationError>()));
    await expectLater(h.app.security.login('nobody', 'secret-123'), throwsA(isA<AuthorizationError>()));
  });

  test('seeding never overwrites an existing owner password', () async {
    await h.app.security.ensureOwnerCredentials(username: 'admin', password: 'secret-123');
    await h.app.security.ensureOwnerCredentials(username: 'other', password: 'changed-456');

    expect((await h.app.security.login('admin', 'secret-123')).userId, SecurityService.ownerUserId);
    await expectLater(h.app.security.login('other', 'changed-456'), throwsA(isA<AuthorizationError>()));
  });
}
