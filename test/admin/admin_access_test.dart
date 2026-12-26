import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stockealo/admin/admin_access.dart';
import 'package:stockealo/core/theme/app_theme.dart';
import 'package:stockealo/features/pro/data/pro_admin_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Una sesión vencida no es «no es administradora» (0.18.29)
void main() {
  test('la sesión vencida, el fallo de internet y el fallo de la nube se distinguen', () {
    expect(ProAdminService.accessOnError(const PostgrestException(message: 'permission denied', code: '42501')), AdminAccess.expired);
    expect(ProAdminService.accessOnError(const PostgrestException(message: 'JWT expired', code: 'PGRST301')), AdminAccess.expired);
    expect(ProAdminService.accessOnError(const PostgrestException(message: 'JWT expired', code: 'PGRST303')), AdminAccess.expired);
    expect(ProAdminService.accessOnError(const AuthException('Refresh Token Not Found')), AdminAccess.expired);
    expect(ProAdminService.accessOnError(AuthRetryableFetchException()), AdminAccess.failed);
    expect(ProAdminService.accessOnError(Exception('sin internet')), AdminAccess.failed);
  });

  test('al entrar otra vez con la misma cuenta se vuelve a preguntar', () async {
    final answers = [AdminAccess.expired, AdminAccess.granted];
    var asked = 0;
    final cache = AdminAccessCache(() async => answers[asked++]);
    expect(await cache.of('u1', 't1'), AdminAccess.expired);
    expect(await cache.of('u1', 't1'), AdminAccess.expired);
    expect(asked, 1, reason: 'la misma sesión no pregunta en bucle');
    expect(await cache.of('u1', 't2'), AdminAccess.granted);
    expect(await cache.of('u1', 't3'), AdminAccess.granted);
    expect(asked, 2, reason: 'renovar la sesión no vuelve a preguntar');
  });

  test('otra cuenta pregunta de nuevo', () async {
    var asked = 0;
    final cache = AdminAccessCache(() async => ++asked == 1 ? AdminAccess.granted : AdminAccess.denied);
    expect(await cache.of('u1', 't1'), AdminAccess.granted);
    expect(await cache.of('u2', 't2'), AdminAccess.denied);
  });

  testWidgets('cada caso dice qué pasó y qué hacer', (tester) async {
    var out = 0, retry = 0;
    Future<void> show(AdminAccess a) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: AdminAccessMessage(access: a, email: 'ana@x.com', onSignOut: () => out++, onRetry: () => retry++),
        ));
    await show(AdminAccess.expired);
    expect(find.textContaining('no es administradora'), findsNothing);
    expect(find.text('Tu sesión se venció.'), findsOneWidget);
    await tester.tap(find.text('Entrar otra vez'));
    await show(AdminAccess.failed);
    await tester.tap(find.text('Intentar de nuevo'));
    await show(AdminAccess.denied);
    expect(find.text('La cuenta ana@x.com no es administradora.'), findsOneWidget);
    await tester.tap(find.text('Cerrar sesión'));
    expect((out, retry), (2, 1));
  });
}
