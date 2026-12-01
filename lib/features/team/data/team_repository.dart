import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../../../core/database/app_database.dart';
import '../../business/data/branch_repository.dart';
import '../../../core/services/supabase_service.dart';
import '../../business/data/business_repository.dart';
import '../../business/models/business.dart';
import '../models/business_member.dart';
import 'activity_repository.dart';
import '../../../core/permissions/permissions.dart';
import '../../services/data/services_repository.dart';
import '../../services/models/work_schedule.dart';
import '../../../core/utils/business_clock.dart';

String _roleLabel(String role) => Permissions.labelOf(role).toLowerCase();

class TeamRepository {
  static final TeamRepository instance = TeamRepository._internal();
  TeamRepository._internal();

  final AppDatabase _dbProvider = AppDatabase.instance;

  /// Obtiene los miembros y empleados de una empresa con sus nombres resueltos
  Future<List<BusinessMember>> getMembers(String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.rawQuery('''
      SELECT bm.*, 
        CASE 
          WHEN u.name IS NOT NULL AND TRIM(u.name) != '' THEN u.name
          WHEN bm.name IS NOT NULL AND TRIM(bm.name) != '' THEN bm.name
          ELSE bm.email
        END as resolved_name
      FROM business_members bm
      LEFT JOIN users u ON (bm.user_id = u.id OR LOWER(bm.email) = LOWER(u.email))
      WHERE bm.business_id = ?
      ORDER BY bm.created_at ASC
    ''', [businessId]);

    final seenIds = <String>{};
    final seenEmails = <String>{};
    final List<BusinessMember> result = [];

    for (final m in maps) {
      final data = Map<String, dynamic>.from(m);
      final id = data['id'] as String? ?? '';
      final email = (data['email'] as String? ?? '').trim().toLowerCase();

      if (id.isNotEmpty && seenIds.contains(id)) continue;
      if (email.isNotEmpty && seenEmails.contains(email)) continue;

      if (id.isNotEmpty) seenIds.add(id);
      if (email.isNotEmpty) seenEmails.add(email);

      final resolved = data['resolved_name'] as String?;
      if (resolved != null && resolved.trim().isNotEmpty) {
        data['name'] = resolved.trim();
      }
      result.add(BusinessMember.fromMap(data));
    }

    return result;
  }

  /// Añade un empleado por su correo electrónico con un rol asignado
  Future<BusinessMember> addMember({
    required String businessId,
    required String email,
    required String role,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isEmpty || !cleanEmail.contains('@')) {
      throw Exception('Ingresa un correo electrónico válido.');
    }

    final db = await _dbProvider.database;

    // Verificar si ya está en el equipo de este negocio localmente
    final existing = await db.query(
      'business_members',
      where: 'business_id = ? AND LOWER(email) = ?',
      whereArgs: [businessId, cleanEmail],
      limit: 1,
    );

    if (existing.isNotEmpty) {
      throw Exception('Este usuario ya forma parte del equipo de este negocio.');
    }

    // 1. Verificar si el usuario ya está registrado en la app localmente
    final userQuery = await db.query(
      'users',
      where: 'LOWER(email) = ?',
      whereArgs: [cleanEmail],
      limit: 1,
    );
    String? linkedUserId = userQuery.isNotEmpty ? userQuery.first['id'] as String : null;
    String? linkedUserName = userQuery.isNotEmpty ? userQuery.first['name'] as String? : null;

    // 2. Si no está en SQLite local, consultar si ya está registrado en Supabase Cloud
    if (linkedUserId == null) {
      try {
        final client = SupabaseService.instance.client;
        if (client != null) {
          final List<dynamic> found = await client.rpc(
            'find_user_by_email',
            params: {'p_email': cleanEmail},
          );
          final cloudUser = found.isNotEmpty ? found.first as Map<String, dynamic> : null;
          if (cloudUser != null) {
            linkedUserId = cloudUser['id'] as String?;
            linkedUserName = cloudUser['name'] as String?;
          }
        }
      } catch (e) {
        debugPrint('No se pudo buscar el usuario invitado en la nube: $e');
      }
    }

    // 0.18.4: la nube no deja entrar por invitación a un correo sin verificar
    if (await _emailUnverified(cleanEmail)) throw Exception(unverifiedInviteMessage);

    final memberName = linkedUserName ?? cleanEmail.split('@').first;
    final member = BusinessMember(
      id: const Uuid().v4(),
      businessId: businessId,
      userId: linkedUserId,
      email: cleanEmail,
      name: memberName,
      role: role,
      status: 'ACTIVE',
      createdAt: appNow(),
    );

    await db.insert('business_members', member.toMap());

    // 3. Sincronizar en tiempo real a Supabase Cloud
    SupabaseService.instance.upsertBusinessMemberToCloud(member.toMap());
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.memberAdd,
      summary: 'Agregó a $memberName ($cleanEmail) como ${_roleLabel(role)}',
      data: {'member_id': member.id},
    );

    return member;
  }

  static const unverifiedInviteMessage =
      'Esa persona debe verificar su correo en Stockealo antes de entrar a tu negocio. '
      'Pídele que abra la app y toque «Verificar» en Inicio o en Ajustes.';

  /// Sin conexión no se sabe: la nube lo vuelve a revisar al subir el cambio
  Future<bool> _emailUnverified(String email) async {
    try {
      final result = await SupabaseService.instance.client?.rpc('member_email_unverified', params: {'p_email': email});
      return result == true;
    } catch (e) {
      debugPrint('No se pudo revisar si el correo está verificado: $e');
      return false;
    }
  }

  /// Cambia el rol de un miembro
  Future<void> updateRole(String memberId, String newRole) async {
    final db = await _dbProvider.database;
    final before = await db.query('business_members', where: 'id = ?', whereArgs: [memberId], limit: 1);
    await db.update(
      'business_members',
      {'role': newRole},
      where: 'id = ?',
      whereArgs: [memberId],
    );

    // Sincronizar actualización de rol en Supabase en tiempo real
    final updated = await db.query(
      'business_members',
      where: 'id = ?',
      whereArgs: [memberId],
      limit: 1,
    );
    if (updated.isNotEmpty) {
      SupabaseService.instance.upsertBusinessMemberToCloud(updated.first);
    }
    if (before.isNotEmpty) {
      final m = before.first;
      ActivityRepository.instance.log(
        businessId: m['business_id'] as String,
        action: ActivityAction.roleChange,
        summary: 'Cambió el rol de ${m['name'] ?? m['email']}: '
            '${_roleLabel((m['role'] as String?) ?? '')} → ${_roleLabel(newRole)}',
        data: {'member_id': memberId},
      );
    }
  }

  /// Horario de acceso de una persona (0.15.0); null = sin horario
  /// Sede donde trabaja la persona (0.18.0; null = Principal). Si también hace
  /// servicios (0.18.13), su ficha de Servicios pasa con ella: un solo traslado.
  /// Lanza [StateError] si está haciendo un servicio.
  Future<void> setMemberBranch(BusinessMember member, String? branchId) async {
    final working = await ServicesRepository.instance.linkedStaffWorking(member.businessId, member.email);
    if (working != null) {
      throw StateError('$working está haciendo un servicio: termínalo o pásaselo a otra persona primero.');
    }
    // La persona de Servicios vinculada y esta cuenta se mueven juntas (una transacción)
    // (si ya estaba allá, abajo igual queda la cuenta en esa sede)
    await ServicesRepository.instance.transferLinkedStaff(member.businessId, member.email, branchId);
    final db = await _dbProvider.database;
    await db.update('business_members', {'branch_id': branchId}, where: 'id = ?', whereArgs: [member.id]);
    SupabaseService.instance.setMemberBranchInCloud(member.id, branchId);
    ActivityRepository.instance.log(
      businessId: member.businessId,
      action: ActivityAction.roleChange,
      summary: 'Pasó a ${member.displayName} a la sede ${BranchRepository.instance.nameOf(branchId)}',
      data: {'member_id': member.id, 'branch_id': branchId},
    );
  }

  Future<void> setAccessSchedule(BusinessMember member, WorkSchedule? schedule) async {
    final db = await _dbProvider.database;
    final value = schedule == null || schedule.isEmpty ? null : schedule.encode();
    await db.update('business_members', {'access_schedule': value}, where: 'id = ?', whereArgs: [member.id]);
    final rows = await db.query('business_members', where: 'id = ?', whereArgs: [member.id], limit: 1);
    if (rows.isNotEmpty) SupabaseService.instance.upsertBusinessMemberToCloud(rows.first);
    ActivityRepository.instance.log(
      businessId: member.businessId,
      action: ActivityAction.roleChange,
      summary: value == null
          ? 'Quitó el horario de acceso de ${member.displayName}'
          : 'Puso horario de acceso a ${member.displayName}: ${schedule!.describe()}',
      data: {'member_id': member.id},
    );
  }

  /// El horario de acceso de quien usa la app en este negocio; null = sin horario.
  /// El Dueño nunca tiene horario.
  Future<WorkSchedule?> myAccessSchedule({required String businessId, required String userId, required String userEmail}) async {
    final db = await _dbProvider.database;
    final rows = await db.query(
      'business_members',
      columns: ['role', 'access_schedule'],
      where: 'business_id = ? AND (user_id = ? OR LOWER(email) = ?)',
      whereArgs: [businessId, userId, userEmail.trim().toLowerCase()],
      limit: 1,
    );
    if (rows.isEmpty || rows.first['role'] == 'OWNER') return null;
    final schedule = WorkSchedule.decode(rows.first['access_schedule'] as String?);
    return schedule == null || schedule.isEmpty ? null : schedule;
  }

  /// Elimina un miembro del equipo de la empresa
  Future<void> removeMember(String memberId) async {
    final db = await _dbProvider.database;
    final before = await db.query('business_members', where: 'id = ?', whereArgs: [memberId], limit: 1);
    await db.delete(
      'business_members',
      where: 'id = ?',
      whereArgs: [memberId],
    );

    // Eliminar de Supabase en tiempo real
    SupabaseService.instance.deleteBusinessMemberFromCloud(memberId);
    if (before.isNotEmpty) {
      final m = before.first;
      ActivityRepository.instance.log(
        businessId: m['business_id'] as String,
        action: ActivityAction.memberRemove,
        summary: 'Retiró del equipo a ${m['name'] ?? m['email']}',
        data: {'member_id': memberId},
      );
    }
  }

  /// Determina el rol del usuario en la empresa actual
  Future<String> getUserRoleInBusiness({
    required String businessId,
    required String userId,
    required String userEmail,
  }) async {
    final db = await _dbProvider.database;
    final cleanEmail = userEmail.trim().toLowerCase();

    // 1. Consultar primero en la tabla de miembros (fuente de verdad del equipo)
    final memberQuery = await db.query(
      'business_members',
      where: 'business_id = ? AND (user_id = ? OR LOWER(email) = ?)',
      whereArgs: [businessId, userId, cleanEmail],
      limit: 1,
    );

    if (memberQuery.isNotEmpty) {
      final m = memberQuery.first;
      // Rol propio (0.15.0): si existe, manda; si se borró, queda su rol de siempre
      final roleId = m['role_id'] as String?;
      if (roleId != null && m['role'] != 'OWNER') {
        final exists = await db.query('business_roles', columns: ['id'], where: 'id = ?', whereArgs: [roleId], limit: 1);
        if (exists.isNotEmpty) return Permissions.customRole(roleId);
      }
      return m['role'] as String;
    }

    // 2. Si no tiene registro explícito localmente, consultar Supabase si está disponible
    if (SupabaseService.instance.client != null) {
      try {
        final cloudMember = await SupabaseService.instance.client!
            .from('business_members')
            .select()
            .eq('business_id', businessId)
            .or('user_id.eq.$userId,user_email.ilike.$cleanEmail')
            .maybeSingle();
        if (cloudMember != null) {
          final cloudRole = (cloudMember['role'] as String?) ?? 'CASHIER';
          await db.insert(
            'business_members',
            {
              'id': cloudMember['id'],
              'business_id': businessId,
              'user_id': userId,
              'email': cleanEmail,
              'name': cloudMember['user_name'] ?? cleanEmail.split('@').first,
              'role': cloudRole,
              'status': 'ACTIVE',
              'created_at': cloudMember['created_at'] ?? appNow().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          return cloudRole;
        }
      } catch (e) {
        debugPrint('No se pudo consultar el rol en la nube: $e');
      }
    }

    // 3. Verificar si existe algún dueño ya registrado en miembros para evitar usurpación accidental
    final existingOwnerQuery = await db.query(
      'business_members',
      // El valor va como parámetro: el SQLite de la web no acepta texto entre comillas
      // dobles (lo toma como columna y fallaba al entrar a un negocio nuevo, 0.16.3)
      where: 'business_id = ? AND role = ?',
      whereArgs: [businessId, 'OWNER'],
      limit: 1,
    );
    if (existingOwnerQuery.isNotEmpty) {
      final actualOwnerUserId = existingOwnerQuery.first['user_id'] as String?;
      final actualOwnerEmail = (existingOwnerQuery.first['email'] as String?)?.toLowerCase();
      if (actualOwnerUserId != userId && actualOwnerEmail != cleanEmail) {
        return 'CASHIER';
      }
      return 'OWNER';
    }

    // 4. Si no hay registros de miembros, verificar si coincide con el creador del negocio local
    final bizQuery = await db.query(
      'businesses',
      where: 'id = ? AND user_id = ?',
      whereArgs: [businessId, userId],
      limit: 1,
    );

    if (bizQuery.isNotEmpty) {
      return 'OWNER';
    }

    // Por defecto, rol restringido
    return 'CASHIER';
  }

  /// Une a un usuario a un negocio existente mediante código de invitación o escaneo QR
  Future<Business> joinBusinessByCode({
    required String codeOrId,
    required String userId,
    required String userEmail,
    String? userName,
  }) async {
    String cleanInput = codeOrId.trim();

    // Si viene de un QR con formato URL/Deep link: stockealo://join?biz=UUID o code=CODE
    if (cleanInput.contains('biz=')) {
      final uri = Uri.tryParse(cleanInput);
      if (uri != null && uri.queryParameters.containsKey('biz')) {
        cleanInput = uri.queryParameters['biz']!;
      } else {
        final match = RegExp(r'biz=([a-zA-Z0-9\-]+)').firstMatch(cleanInput);
        if (match != null) {
          cleanInput = match.group(1)!;
        }
      }
    } else if (cleanInput.contains('code=')) {
      final uri = Uri.tryParse(cleanInput);
      if (uri != null && uri.queryParameters.containsKey('code')) {
        cleanInput = uri.queryParameters['code']!;
      }
    }

    cleanInput = cleanInput.replaceAll('-', '').replaceAll(' ', '').trim().toLowerCase();
    if (cleanInput.isEmpty) {
      throw Exception('Ingresa un código de invitación válido.');
    }

    if (!SupabaseService.instance.isInitialized) {
      await SupabaseService.instance.initialize();
    }
    final client = SupabaseService.instance.client;
    if (client == null) {
      throw Exception('No hay conexión con la nube. Verifica tu conexión a internet.');
    }

    // 1. El servidor busca la empresa por código y registra la membresía
    //    (las cuentas no pueden leer la lista completa de empresas)
    final Map<String, dynamic> joined;
    try {
      final result = await client.rpc('join_business_by_code', params: {'p_code': cleanInput});
      joined = Map<String, dynamic>.from(result as Map);
    } on PostgrestException catch (e) {
      if (e.message.contains('code_not_found') || e.message.contains('invalid_code')) {
        throw Exception('Código no encontrado. Verifica con el dueño o administrador del negocio.');
      }
      throw Exception('No se pudo unir al negocio. Inténtalo de nuevo.');
    }

    final cloudBiz = Map<String, dynamic>.from(joined['business'] as Map);
    final cloudMember = Map<String, dynamic>.from(joined['member'] as Map);
    final bizId = cloudBiz['id'] as String;

    final db = await _dbProvider.database;

    // 2. Guardar o actualizar la empresa en la base local SQLite
    // Al unirse a una empresa existente, el creador NO es el usuario que se une
    final business = Business(
      id: bizId,
      userId: (joined['owner_user_id'] as String?) ?? 'remote_owner',
      name: cloudBiz['name'] as String,
      currency: (cloudBiz['currency'] as String?) ?? 'COP',
      createdAt: DateTime.tryParse((cloudBiz['created_at'] as String?) ?? '') ?? appNow(),
    );
    await db.insert('businesses', business.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);

    // 3. Guardar localmente la misma membresía que creó el servidor (mismo id)
    final cleanEmail = userEmail.trim().toLowerCase();
    await db.delete(
      'business_members',
      where: 'business_id = ? AND (user_id = ? OR LOWER(email) = ?) AND id != ?',
      whereArgs: [bizId, userId, cleanEmail, cloudMember['id']],
    );
    final member = BusinessMember(
      id: cloudMember['id'] as String,
      businessId: bizId,
      userId: cloudMember['user_id'] as String?,
      email: cleanEmail,
      name: (cloudMember['user_name'] as String?) ?? userName ?? cleanEmail.split('@').first,
      role: (cloudMember['role'] as String?) ?? 'CASHIER',
      status: 'ACTIVE',
      createdAt: DateTime.tryParse((cloudMember['created_at'] as String?) ?? '') ?? appNow(),
    );
    await db.insert('business_members', member.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);

    // 4. Activar obligatoriamente la sincronización en la nube para colaboradores
    await SupabaseService.instance.setCloudSyncEnabled(true);

    // 5. Descargar todos los productos y datos de la empresa desde la nube
    await SupabaseService.instance.syncFromCloud(userId, userEmail);

    // 6. Establecer empresa como activa
    BusinessRepository.instance.setActiveBusiness(business);
    ActivityRepository.instance.log(
      businessId: bizId,
      action: ActivityAction.memberJoin,
      summary: 'Se unió al equipo como ${_roleLabel(member.role)}',
      data: {'member_id': member.id},
    );

    return business;
  }
}
