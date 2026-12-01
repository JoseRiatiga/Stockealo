import 'dart:math';
import 'package:uuid/uuid.dart';
import '../../../core/database/app_database.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/countries.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../team/data/activity_repository.dart';
import '../models/customer.dart';
import '../models/customer_payment.dart';
import '../../sales/models/payment_method.dart';
import '../../sales/models/transfer_info.dart';
import '../../business/data/branch_repository.dart';
import 'branch_debts.dart';
import '../../../core/utils/business_clock.dart';

/// Ver [CustomerRepository.recordPayment]: «la sede donde se está»
const String hereBranch = '__aqui__';

class PaymentResult {
  final Customer customer;
  final CustomerPayment payment;
  final double previousDebt;
  final double remainingDebt;

  const PaymentResult({
    required this.customer,
    required this.payment,
    required this.previousDebt,
    required this.remainingDebt,
  });
}

class CustomerRepository {
  static final CustomerRepository instance = CustomerRepository._internal();
  CustomerRepository._internal();

  final AppDatabase _dbProvider = AppDatabase.instance;

  /// Obtiene todos los clientes de una empresa ordenados por saldo deudor descendente
  Future<List<Customer>> getCustomers(String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'customers',
      where: 'business_id = ?',
      whereArgs: [businessId],
      orderBy: 'debt_balance DESC, name ASC',
    );
    return maps.map((m) => Customer.fromMap(m)).toList();
  }

  /// Obtiene un cliente por su ID
  /// El cliente con ese nombre (sin importar mayúsculas), o null
  Future<Customer?> findByName(String businessId, String name) async {
    final db = await _dbProvider.database;
    final rows = await db.query('customers',
        where: 'business_id = ? AND LOWER(name) = ?', whereArgs: [businessId, name.trim().toLowerCase()], limit: 1);
    return rows.isEmpty ? null : Customer.fromMap(rows.first);
  }

  Future<Customer?> getCustomerById(String id) async {
    final db = await _dbProvider.database;
    final maps = await db.query('customers', where: 'id = ?', whereArgs: [id], limit: 1);
    if (maps.isNotEmpty) return Customer.fromMap(maps.first);
    return null;
  }

  /// Teléfono con prefijo internacional; un número sin prefijo es del país del negocio
  Future<String?> _phoneWithPrefix(String? phone, String businessId) async {
    if (phone == null || phone.trim().isEmpty) return null;
    final db = await _dbProvider.database;
    final rows = await db.query('businesses', columns: ['country'], where: 'id = ?', whereArgs: [businessId], limit: 1);
    final country = countryByCode(rows.isEmpty ? null : rows.first['country'] as String?);
    return PhoneNumbers.toE164(phone, country: country) ?? phone.trim();
  }

  /// Crea un nuevo cliente
  Future<Customer> createCustomer({
    required String businessId,
    required String name,
    String? phone,
    String? address,
    double initialDebt = 0.0,
  }) async {
    final db = await _dbProvider.database;
    final customer = Customer(
      id: const Uuid().v4(),
      businessId: businessId,
      name: name.trim(),
      phone: await _phoneWithPrefix(phone, businessId),
      address: address?.trim().isNotEmpty == true ? address!.trim() : null,
      debtBalance: max(0.0, initialDebt),
      createdAt: appNow(),
    );

    final map = customer.toMap();
    await db.insert('customers', map);

    // Sincronizar en tiempo real si la nube está activa
    SupabaseService.instance.upsertCustomerToCloud(map);

    return customer;
  }

  /// Actualiza datos del cliente
  Future<void> updateCustomer({
    required String id,
    required String name,
    String? phone,
    String? address,
  }) async {
    final db = await _dbProvider.database;
    final current = await getCustomerById(id);
    await db.update(
      'customers',
      {
        'name': name.trim(),
        'phone': current == null ? phone?.trim() : await _phoneWithPrefix(phone, current.businessId),
        'address': address?.trim().isNotEmpty == true ? address!.trim() : null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );

    final updated = await getCustomerById(id);
    if (updated != null) {
      SupabaseService.instance.upsertCustomerToCloud(updated.toMap());
    }
  }

  /// Obtiene el historial de abonos de un cliente
  Future<List<CustomerPayment>> getCustomerPayments(String customerId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'customer_payments',
      where: 'customer_id = ?',
      whereArgs: [customerId],
      orderBy: 'date DESC',
    );
    return maps.map((m) => CustomerPayment.fromMap(m)).toList();
  }

  /// Registra un abono a la deuda del cliente y descuenta el saldo pendiente
  Future<PaymentResult> recordPayment({
    required String customerId,
    required String businessId,
    required double amount,
    required String paymentMethod, // 'EFECTIVO' | 'TRANSFERENCIA'
    String? notes,

    /// Transferencia (0.18.12): banco y referencia, opcionales
    TransferInfo? transfer,

    /// Fiados por sede (0.18.12): la deuda de qué sede se paga. Por defecto la sede
    /// donde se está; null = Principal. La plata entra a la caja de la sede donde se está.
    String? debtBranchId = hereBranch,
  }) async {
    if (amount <= 0) {
      throw Exception('El monto del abono debe ser mayor a cero.');
    }

    final db = await _dbProvider.database;
    final customer = await getCustomerById(customerId);
    if (customer == null) {
      throw Exception('Cliente no encontrado.');
    }

    final previousDebt = customer.debtBalance;
    if (previousDebt <= 0) {
      throw Exception('El cliente ya se encuentra al día y no tiene deudas pendientes.');
    }

    // Fiados por sede (0.18.12): el abono paga la deuda de una sede. Sin sedes extra,
    // todo es de la Principal y funciona como siempre
    final receivedAt = BranchRepository.active;
    final target = debtBranchId == hereBranch ? receivedAt : debtBranchId;
    final byBranch = await BranchDebts.ofCustomer(customerId, previousDebt);
    final owedThere = BranchDebts.inBranch(byBranch, target);
    if (amount > owedThere + 0.5) {
      final where = BranchRepository.instance.nameOf(target);
      throw Exception(owedThere <= 0
          ? '${customer.name} no debe nada en $where.'
          : 'En $where debe ${CurrencyFormatter.format(owedThere)}: el abono no puede pasar de ahí.');
    }

    final remainingDebt = max(0.0, previousDebt - amount);
    final now = appNow();
    final otherBranch = target != receivedAt ? 'Deuda de ${BranchRepository.instance.nameOf(target)}' : null;
    final cleanNotes = [
      if (notes?.trim().isNotEmpty == true) notes!.trim(),
      if (otherBranch != null) otherBranch,
    ].join(' · ');

    final payment = CustomerPayment(
      id: const Uuid().v4(),
      businessId: businessId,
      customerId: customerId,
      amount: amount,
      paymentMethod: paymentMethod,
      date: now,
      notes: cleanNotes.isEmpty ? null : cleanNotes,
      branchId: receivedAt,
      transferBank: paymentMethod == PaymentMethod.transfer ? transfer?.bank : null,
      transferRef: paymentMethod == PaymentMethod.transfer ? transfer?.ref : null,
    );

    await db.transaction((txn) async {
      // 1. Guardar registro de abono
      await txn.insert('customer_payments', payment.toMap());

      // 2. Actualizar saldo en la tabla de clientes
      await txn.update(
        'customers',
        {
          'debt_balance': remainingDebt,
        },
        where: 'id = ?',
        whereArgs: [customerId],
      );
      await BranchDebts.add(txn, businessId: businessId, customerId: customerId, branchId: target, delta: -amount);
    });

    final updatedCustomer = customer.copyWith(debtBalance: remainingDebt);

    // Restar el abono en la nube por diferencia: no pisa fiados de otros dispositivos
    SupabaseService.instance.adjustCustomerDebtInCloud(customerId, -(previousDebt - remainingDebt), branchId: target);
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.debtPayment,
      summary: 'Recibió un abono de ${CurrencyFormatter.format(amount)} de ${customer.name} '
          '(${PaymentMethod.label(paymentMethod).toLowerCase()}; ${remainingDebt > 0 ? 'debe ${CurrencyFormatter.format(remainingDebt)}' : 'quedó al día'})',
      data: {'customer_id': customerId, 'amount': amount},
    );
    // La caja suma el abono y las deudas cambian (0.16.4: antes había que recargar)
    DataEvents.instance.cashChanged();
    DataEvents.instance.customersChanged();

    return PaymentResult(
      customer: updatedCustomer,
      payment: payment,
      previousDebt: previousDebt,
      remainingDebt: remainingDebt,
    );
  }

  /// Elimina un cliente
  Future<void> deleteCustomer(String id) async {
    final db = await _dbProvider.database;
    final customer = await getCustomerById(id);
    await db.delete('customers', where: 'id = ?', whereArgs: [id]);
    if (customer != null) {
      ActivityRepository.instance.log(
        businessId: customer.businessId,
        action: ActivityAction.customerDelete,
        summary: customer.debtBalance > 0
            ? 'Eliminó al cliente ${customer.name}, que debía ${CurrencyFormatter.format(customer.debtBalance)}'
            : 'Eliminó al cliente ${customer.name}',
        data: {'customer_id': id},
      );
    }
  }
}
