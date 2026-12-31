import '../../services/data/commissions_repository.dart';
import '../../services/models/service_models.dart';
import '../../services/models/commission_models.dart';
import '../../services/data/service_cloud.dart';
import '../../services/data/services_repository.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../../../core/database/app_database.dart';
import '../../business/data/branch_repository.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../auth/data/auth_repository.dart';
import '../../team/data/activity_repository.dart';
import '../../products/models/pack.dart';
import '../../products/models/product.dart';
import '../../products/models/product_variant.dart';
import '../../cash/data/cash_register_repository.dart';
import '../models/sale.dart';
import '../models/cart_item.dart';
import '../models/quotation.dart';
import '../../sales/models/payment_method.dart';
import '../../sales/models/transfer_info.dart';
import '../../store/data/store_orders_repository.dart';
import '../../customers/data/branch_debts.dart';
import '../../../core/utils/business_clock.dart';

/// Un pedido de la tienda con más de una venta
typedef TwiceSoldOrder = ({String code, List<List<Sale>> sales});

/// Un cambio de talla (0.18.29): la que volvió, la que se llevó y la diferencia (positiva:
/// la paga el cliente; negativa: se le devuelve). [handBack] es lo que hay que entregarle a
/// mano porque su deuda ya no alcanza para descontarlo.
typedef SaleExchange = ({Sale back, Sale taken, double difference, double handBack});

class SalesRepository {
  static final SalesRepository instance = SalesRepository();

  /// Qué junta las filas de una misma venta: cada fila de `sales` es una línea de
  /// producto y todas las de una venta comparten comprobante. Para contar ventas se
  /// usa [salesCountSql], nunca `COUNT(*)` (eso cuenta líneas).
  static const saleKey = 'COALESCE(invoice_number, id)';

  /// Cuántas ventas hay. Una devolución no es una venta (0.18.22): un día con solo una
  /// devolución decía «1 venta»
  static const salesCountSql = 'COUNT(DISTINCT CASE WHEN return_of IS NULL THEN $saleKey END)';
  final AppDatabase _dbProvider = AppDatabase.instance;

  /// Registra una venta aislada por empresa y descuenta stock
  Future<Sale> recordSale({
    required Product product,
    required int quantity,
    required String paymentMethod, // 'EFECTIVO' | 'TRANSFERENCIA' | 'FIADO'
    String? customerName,
    String? notes,
  }) async {
    final db = await _dbProvider.database;

    // 1. Validación estricta de stock
    if (product.stock <= 0) {
      throw Exception('El producto "${product.name}" está agotado.');
    }
    if (quantity > product.stock) {
      throw Exception('Stock insuficiente. Solo quedan ${product.stock} unidades.');
    }
    if (quantity <= 0) {
      throw Exception('La cantidad debe ser mayor a 0.');
    }

    final total = product.salePrice * quantity;
    final totalCost = product.purchasePrice * quantity;
    final netProfit = total - totalCost;
    final newStock = product.stock - quantity;
    final now = appNow();
    final saleId = const Uuid().v4();
    final businessId = product.businessId;

    final currentUser = AuthRepository.instance.currentUser;
    final seller = (currentUser?.name != null && currentUser!.name!.trim().isNotEmpty)
        ? currentUser.name!
        : (currentUser?.email.split('@').first ?? 'Vendedor');

    String? customerId;
    var customerIsNew = false;

    await db.transaction((txn) async {
      // 2. Descontar stock del producto dentro de la empresa
      await txn.update(
        'products',
        {
          'stock': newStock,
          'updated_at': now.toIso8601String(),
        },
        where: 'id = ? AND business_id = ?',
        whereArgs: [product.id, businessId],
      );

      // 3. Registrar salida en Kardex (stock_movements)
      await txn.insert('stock_movements', {
        'id': const Uuid().v4(),
        'business_id': businessId,
        'product_id': product.id,
        'type': 'SALIDA_VENTA',
        'quantity': quantity,
        'resulting_stock': newStock,
        'reason': 'Venta rápida ($paymentMethod)',
        'date': now.toIso8601String(),
      });

      // 4. Si es FIADO, registrar o actualizar deuda del cliente para esta empresa
      if (paymentMethod == 'FIADO' && customerName != null && customerName.trim().isNotEmpty) {
        final cleanName = customerName.trim();
        final List<Map<String, dynamic>> existingCustomer = await txn.query(
          'customers',
          where: 'business_id = ? AND LOWER(name) = ?',
          whereArgs: [businessId, cleanName.toLowerCase()],
          limit: 1,
        );

        if (existingCustomer.isNotEmpty) {
          customerId = existingCustomer.first['id'] as String;
          final currentDebt = (existingCustomer.first['debt_balance'] as num).toDouble();
          await txn.update(
            'customers',
            {
              'debt_balance': currentDebt + total,
            },
            where: 'id = ? AND business_id = ?',
            whereArgs: [customerId, businessId],
          );
        } else {
          customerId = const Uuid().v4();
          customerIsNew = true;
          await txn.insert('customers', {
            'id': customerId,
            'business_id': businessId,
            'name': cleanName,
            'debt_balance': total,
            'created_at': now.toIso8601String(),
            'is_synced': 0,
          });
        }
      }

      // 5. Registrar la Venta en la empresa
      await txn.insert('sales', {
        'id': saleId,
        'business_id': businessId,
        'product_id': product.id,
        'product_name': product.name,
        'product_photo_path': product.photoPath,
        'quantity': quantity,
        'customer_id': customerId,
        'customer_name': customerName?.trim().isNotEmpty == true ? customerName!.trim() : null,
        'seller_name': seller,
        'date': now.toIso8601String(),
        'total': total,
        'total_cost': totalCost,
        'net_profit': netProfit,
        'payment_method': paymentMethod,
        'payment_status': paymentMethod == 'FIADO' ? 'PENDIENTE' : 'PAGADO',
        'notes': notes,
        'created_at': now.toIso8601String(),
        'is_synced': 0,
      });
    });

    final sale = Sale(
      id: saleId,
      businessId: businessId,
      productId: product.id,
      productName: product.name,
      productPhotoPath: product.photoPath,
      quantity: quantity,
      unitPrice: product.salePrice,
      unitCost: product.purchasePrice,
      totalAmount: total,
      netProfit: netProfit,
      paymentMethod: paymentMethod,
      customerName: customerName,
      sellerName: seller,
      date: now,
    );

    // Sincronizar cliente (deuda del fiado), venta y stock a Supabase.
    // El stock se envía como diferencia para no pisar ventas de otros dispositivos.
    await _queueCustomer(db, customerId, customerIsNew, total);
    SupabaseService.instance.insertSaleToCloud(sale.toMap());
    SupabaseService.instance.adjustProductStockInCloud(product.id, -quantity);

    final who = customerName?.trim().isNotEmpty == true ? ' a ${customerName!.trim()}' : '';
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.sale,
      summary: 'Vendió $quantity × ${product.name} por ${CurrencyFormatter.format(total)} '
          '(${PaymentMethod.label(paymentMethod).toLowerCase()}$who)',
      data: {'sale_id': saleId, 'total': total},
    );

    DataEvents.instance.salesChanged();
    return sale;
  }

  /// Registra una venta multi-producto (carrito) con descuento mayorista y factura unificada
  /// Cuánto le toca a cada línea: su parte del descuento a toda la venta (según lo
  /// que pesa la línea), lo que se cobra por ella y, con pago mixto, su parte de cada
  /// medio (para que la caja sepa cuánto fue en efectivo).
  static List<({double discount, double total, String? split})> lineAmounts(
    List<CartItem> items, {
    double discount = 0,
    Map<String, double>? paymentSplit,
  }) {
    final double subtotal = items.fold(0.0, (sum, i) => sum + i.netSubtotal);
    final double total = (subtotal - discount).clamp(0.0, double.infinity);
    return [
      for (final item in items)
        () {
          final share = subtotal > 0 ? item.netSubtotal / subtotal : 1.0 / items.length;
          final d = discount * share;
          final t = (item.netSubtotal - d).clamp(0.0, double.infinity).toDouble();
          final split = paymentSplit != null && total > 0
              ? PaymentMethod.encodeSplit({for (final e in paymentSplit.entries) e.key: e.value * t / total})
              : null;
          return (discount: d, total: t, split: split);
        }(),
    ];
  }

  /// Venta de práctica (0.17.0, bloque A): el mismo recibo de una venta, sin guardar
  /// nada: no descuenta stock, no toca la caja, no sube a la nube ni cuenta en Reportes.
  static List<Sale> practiceSale({
    required String businessId,
    required List<CartItem> items,
    required String paymentMethod,
    String? customerName,
    double discountAmount = 0,
    Map<String, double>? paymentSplit,
    TransferInfo? transfer,
    DateTime? now,
  }) {
    final at = now ?? appNow();
    final tx = TransferInfo.appliesTo(paymentMethod, paymentSplit) ? transfer : null;
    final amounts = lineAmounts(items,
        discount: discountAmount, paymentSplit: paymentMethod == PaymentMethod.mixed ? paymentSplit : null);
    return [
      for (var i = 0; i < items.length; i++)
        Sale(
          id: 'practica-$i',
          businessId: businessId,
          productId: items[i].product.id,
          productName: items[i].displayName,
          productPhotoPath: items[i].product.photoPath,
          quantity: items[i].quantity,
          unitPrice: items[i].unitPrice,
          unitCost: items[i].unitCost,
          totalAmount: amounts[i].total,
          netProfit: amounts[i].total - items[i].totalCost,
          paymentMethod: paymentMethod,
          customerName: (customerName ?? '').trim().isEmpty ? null : customerName!.trim(),
          date: at,
          variantId: items[i].variant?.id,
          variantName: items[i].variant?.label,
          packUnits: items[i].packUnits,
          invoiceNumber: '#PRACTICA',
          paymentSplit: amounts[i].split,
          promotionId: items[i].promoDiscount > 0 ? items[i].promotion?.id : null,
          promotionName: items[i].promoDiscount > 0 ? items[i].promotion?.name : null,
          promotionDiscount: items[i].promoDiscount,
          lineDiscount: items[i].lineDiscount,
          transferBank: tx?.bank,
          transferRef: tx?.ref,
        ),
    ];
  }

  Future<List<Sale>> recordMultiProductSale({
    /// Autorización usada (0.15.0): la nube la exige si la venta pasa el límite del rol
    String? authRequestId,
    required String businessId,
    required List<CartItem> items,
    required String paymentMethod,
    String? customerName,
    double discountAmount = 0.0,
    double discountPercent = 0.0,
    String? notes,

    /// Solo con pago mixto: cuánto entró por cada medio (debe sumar el total)
    Map<String, double>? paymentSplit,

    /// «Por entregar» (pedidos): [Sale.toDeliver] y cómo se entrega (recoge o dirección)
    String? deliveryStatus,
    String? deliveryNote,

    /// Costo del domicilio (0.18.22): es del domiciliario; se guarda en la primera línea
    /// y no suma en la venta
    double deliveryFee = 0,

    /// Transferencia (0.18.12): banco y referencia, opcionales
    TransferInfo? transfer,

    /// Pedido o cotización que se vende (0.18.25): queda vendido en el mismo paso que la
    /// venta. Si ya no está por vender, no se guarda nada.
    String? quotationId,

    /// Productos cobrados con un servicio (0.18.29): el trabajo al que pertenecen
    String? workOrderId,

    /// La hora de la venta; por defecto, ahora. Lo cobrado con un servicio lleva la suya:
    /// así la misma autorización sirve para los dos (0.18.30)
    DateTime? now,
  }) async {
    final tx = TransferInfo.appliesTo(paymentMethod, paymentSplit) && !(transfer?.isEmpty ?? true) ? transfer : null;
    if (items.isEmpty) {
      throw Exception('El carrito está vacío. Agrega al menos un producto.');
    }
    if (paymentMethod == PaymentMethod.onDelivery && deliveryStatus != Sale.toDeliver) {
      throw Exception('«Paga al recibir» es solo para pedidos que se entregan después.');
    }

    final db = await _dbProvider.database;
    await CashRegisterRepository.instance.requireOpen(businessId);
    // Sede de la venta (0.18.0): null = Principal, que sigue exactamente como antes
    final branch = BranchRepository.active;
    if (!BranchRepository.instance.activeUsable) {
      throw Exception('Esta sede no está disponible para vender. Revisa tu plan en Stockealo Pro.');
    }

    // 1. Validar stock de todos los productos y variantes antes de iniciar. Las sueltas y
    // los paquetes del mismo producto son dos líneas de un solo stock (0.18.37)
    final asked = <String, int>{};
    for (final item in items) {
      if (item.product.isSupply) throw Exception('"${item.displayName}" es un insumo: no se vende.');
      final available = item.availableStock;
      final key = '${item.product.id}|${item.variant?.id ?? ''}';
      asked[key] = (asked[key] ?? 0) + item.quantity;
      if (available <= 0) {
        throw Exception('El producto "${item.displayName}" está agotado.');
      }
      if (asked[key]! > available) {
        throw Exception('Stock insuficiente para "${item.displayName}". Quedan $available unidades.');
      }
      if (item.quantity <= 0) {
        throw Exception('La cantidad de "${item.displayName}" debe ser mayor a 0.');
      }
    }

    // Con promoción: cada línea ya trae su descuento; el descuento a toda la venta se
    // reparte sobre lo que queda (0.13.4)
    final double totalSubtotal = items.fold(0.0, (sum, i) => sum + i.netSubtotal);
    final double finalDiscount = discountAmount > 0
        ? discountAmount
        : (discountPercent > 0 ? (totalSubtotal * (discountPercent / 100.0)) : 0.0);
    final double finalTotal = (totalSubtotal - finalDiscount).clamp(0.0, double.infinity);

    // Pago mixto: los medios tienen que sumar el total; una parte puede quedar fiada (0.16.8)
    final mixed = paymentMethod == PaymentMethod.mixed;
    if (mixed) {
      final split = paymentSplit ?? const {};
      final paid = split.values.fold<double>(0, (a, b) => a + b);
      if (split.keys.any((k) => !PaymentMethod.forMixedSale.contains(k))) {
        throw Exception('El pago mixto solo combina efectivo, Nequi, otro banco, tarjeta y fiado.');
      }
      if ((paid - finalTotal).abs() > 0.5) {
        throw Exception('Las partes del pago mixto suman ${CurrencyFormatter.format(paid)} y el total es ${CurrencyFormatter.format(finalTotal)}.');
      }
    }
    // Lo que queda debiendo el cliente: todo si es fiado, la parte fiada si es mixto
    final double creditTotal = paymentMethod == PaymentMethod.credit
        ? finalTotal
        : (mixed ? (paymentSplit?[PaymentMethod.credit] ?? 0) : 0);
    if (creditTotal > 0 && (customerName ?? '').trim().isEmpty) {
      throw Exception('Para fiar escribe el nombre del cliente.');
    }

    final at = now ?? appNow();
    final invoiceNumber = '#INV-${appNow().millisecondsSinceEpoch.toString().substring(5)}';

    final currentUser = AuthRepository.instance.currentUser;
    final seller = (currentUser?.name != null && currentUser!.name!.trim().isNotEmpty)
        ? currentUser.name!
        : (currentUser?.email.split('@').first ?? 'Vendedor');

    final List<Sale> createdSales = [];
    final Map<String, int> stockDeltas = {};
    final Map<String, int> variantDeltas = {};
    // Sede extra: «producto|variante» -> diferencia
    final Map<String, int> branchDeltas = {};
    // Lo que lleva esta venta de cada producto: dos tallas del mismo son dos líneas (0.18.36)
    final Map<String, int> soldOf = {};
    String? customerId;
    var customerIsNew = false;

    await db.transaction((txn) async {
      if (quotationId != null) {
        final billed = await txn.update('quotations', {'status': 'FACTURADA'},
            where: "id = ? AND business_id = ? AND status <> 'FACTURADA'", whereArgs: [quotationId, businessId]);
        if (billed == 0) throw Exception('Este pedido ya no está por vender.');
      }
      // Registrar o actualizar deuda de fiado si corresponde
      if (creditTotal > 0 && customerName != null && customerName.trim().isNotEmpty) {
        final cleanName = customerName.trim();
        final List<Map<String, dynamic>> existingCustomer = await txn.query(
          'customers',
          where: 'business_id = ? AND LOWER(name) = ?',
          whereArgs: [businessId, cleanName.toLowerCase()],
          limit: 1,
        );

        if (existingCustomer.isNotEmpty) {
          customerId = existingCustomer.first['id'] as String;
          final currentDebt = (existingCustomer.first['debt_balance'] as num).toDouble();
          await txn.update(
            'customers',
            {'debt_balance': currentDebt + creditTotal},
            where: 'id = ? AND business_id = ?',
            whereArgs: [customerId, businessId],
          );
        } else {
          customerId = const Uuid().v4();
          customerIsNew = true;
          await txn.insert('customers', {
            'id': customerId,
            'business_id': businessId,
            'name': cleanName,
            'debt_balance': creditTotal,
            'created_at': at.toIso8601String(),
            'is_synced': 0,
          });
        }
        // Fiados por sede (0.18.12): en una sede extra, la deuda queda en esa sede
        await BranchDebts.add(txn, businessId: businessId, customerId: customerId!, branchId: branch, delta: creditTotal);
      }

      final amounts = lineAmounts(items, discount: finalDiscount, paymentSplit: mixed ? paymentSplit : null);
      for (var li = 0; li < items.length; li++) {
        final item = items[li];
        final product = item.product;
        final sold = soldOf[product.id] = (soldOf[product.id] ?? 0) + item.quantity;
        final newStock = product.stock - sold;
        final saleId = const Uuid().v4();

        final double itemDiscount = amounts[li].discount;
        final double itemTotal = amounts[li].total;
        final promo = item.promoDiscount > 0 ? item.promotion : null;
        final double itemProfit = itemTotal - item.totalCost;
        final String? itemSplit = amounts[li].split;

        if (branch != null) {
          // Sede extra: sale de su stock; la Principal no se toca
          await BranchRepository.addStock(txn,
              businessId: businessId, branchId: branch, productId: product.id, variantId: item.variant?.id, delta: -item.quantity);
          final key = '${product.id}|${item.variant?.id ?? ''}';
          branchDeltas[key] = (branchDeltas[key] ?? 0) - item.quantity;
        } else {
        // Descontar stock específico de la variante si aplica. Por diferencia: la
        // variante del carrito puede traer existencias de hace rato
        if (item.variant != null) {
          await txn.rawUpdate(
            'UPDATE product_variants SET stock = stock - ?, updated_at = ? WHERE id = ?',
            [item.quantity, at.toIso8601String(), item.variant!.id],
          );
          variantDeltas[item.variant!.id] = (variantDeltas[item.variant!.id] ?? 0) - item.quantity;
        }

        // Descontar stock general en products
        await txn.update(
          'products',
          {
            'stock': newStock,
            'updated_at': at.toIso8601String(),
          },
          where: 'id = ? AND business_id = ?',
          whereArgs: [product.id, businessId],
        );
        }

        // Movimiento en Kardex
        await txn.insert('stock_movements', {
          'id': const Uuid().v4(),
          'business_id': businessId,
          'product_id': product.id,
          'type': 'SALIDA_VENTA',
          'quantity': item.quantity,
          'resulting_stock': newStock,
          'reason': item.variant != null
              ? 'Venta POS $invoiceNumber - ${item.variant!.label} ($paymentMethod)'
              : 'Venta POS $invoiceNumber ($paymentMethod)',
          'date': at.toIso8601String(),
          'branch_id': branch,
        });

        // Insertar en sales
        await txn.insert('sales', {
          'id': saleId,
          'business_id': businessId,
          'product_id': product.id,
          'product_name': item.displayName,
          'product_photo_path': product.photoPath,
          'quantity': item.quantity,
          'customer_id': customerId,
          'customer_name': customerName?.trim().isNotEmpty == true ? customerName!.trim() : null,
          'seller_name': seller,
          'date': at.toIso8601String(),
          'total': itemTotal,
          'total_cost': item.totalCost,
          'net_profit': itemProfit,
          'payment_method': paymentMethod,
          'payment_status': creditTotal > 0 || paymentMethod == PaymentMethod.onDelivery ? 'PENDIENTE' : 'PAGADO',
          'notes': notes,
          'invoice_number': invoiceNumber,
          'discount_amount': itemDiscount + item.lineDiscount + (promo == null ? 0 : item.promoDiscount),
          'variant_id': item.variant?.id,
          'variant_name': item.variant?.label,
          'pack_units': item.packUnits,
          'payment_split': itemSplit,
          'promotion_id': promo?.id,
          'promotion_name': promo?.name,
          'promotion_discount': promo == null ? 0.0 : item.promoDiscount,
          'line_discount': item.lineDiscount,
          'delivery_status': deliveryStatus,
          'delivery_note': deliveryNote,
          'delivery_fee': li == 0 ? deliveryFee : 0.0,
          'work_order_id': workOrderId,
          'created_at': at.toIso8601String(),
          'branch_id': branch,
          if (tx != null) ...tx.columns,
          'is_synced': 0,
        });

        // Insertar en sale_items
        await txn.insert('sale_items', {
          'id': const Uuid().v4(),
          'sale_id': saleId,
          'product_id': product.id,
          'quantity': item.quantity,
          'unit_price': item.unitPrice,
          'unit_cost': item.unitCost,
          'subtotal': itemTotal,
        });

        final sale = Sale(
          id: saleId,
          businessId: businessId,
          productId: product.id,
          productName: item.displayName,
          productPhotoPath: product.photoPath,
          quantity: item.quantity,
          unitPrice: item.unitPrice,
          unitCost: item.unitCost,
          totalAmount: itemTotal,
          netProfit: itemProfit,
          paymentMethod: paymentMethod,
          customerName: customerName,
          sellerName: seller,
          date: at,
          variantId: item.variant?.id,
          variantName: item.variant?.label,
          packUnits: item.packUnits,
          invoiceNumber: invoiceNumber,
          paymentSplit: itemSplit,
          promotionId: promo?.id,
          promotionName: promo?.name,
          promotionDiscount: promo == null ? 0 : item.promoDiscount,
          lineDiscount: item.lineDiscount,
          deliveryStatus: deliveryStatus,
          deliveryNote: deliveryNote,
          deliveryFee: li == 0 ? deliveryFee : 0,
          workOrderId: workOrderId,
          branchId: branch,
          transferBank: tx?.bank,
          transferRef: tx?.ref,
        );

        createdSales.add(sale);
        if (branch == null) stockDeltas[product.id] = (stockDeltas[product.id] ?? 0) - item.quantity;
      }
    });

    // Sincronización a la nube fuera de la transacción: cliente, ventas y stock final
    if (quotationId != null) {
      unawaited(SupabaseService.instance.track(_tellStoreOrder(db, quotationId, 'CONFIRMADO')
          .catchError((Object e) => debugPrint('No se pudo avisar que el pedido se vendió: $e'))));
    }
    await _queueCustomer(db, customerId, customerIsNew, creditTotal, authRequestId: authRequestId, branchId: branch);
    for (final sale in createdSales) {
      SupabaseService.instance
          .insertSaleToCloud({...sale.toMap(), 'notes': notes, if (authRequestId != null) 'auth_request_id': authRequestId});
    }
    stockDeltas.forEach(SupabaseService.instance.adjustProductStockInCloud);
    variantDeltas.forEach(SupabaseService.instance.adjustVariantStockInCloud);
    branchDeltas.forEach((key, delta) {
      final parts = key.split('|');
      SupabaseService.instance.adjustBranchStockInCloud(branch!, parts[0], parts[1].isEmpty ? null : parts[1], delta);
    });

    final units = items.fold<int>(0, (sum, i) => sum + i.quantity);
    final who = customerName?.trim().isNotEmpty == true ? ' a ${customerName!.trim()}' : '';
    final first = items.first;
    final what = items.length > 1
        ? '$units productos'
        : first.isPack
            ? '${Pack.packsText(first.packCount)} de ${first.packUnits} × ${first.displayName}'
            : '${first.quantity} × ${first.displayName}';
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.sale,
      summary: 'Vendió $what por ${CurrencyFormatter.format(finalTotal)} '
          '(${PaymentMethod.label(paymentMethod).toLowerCase()}${tx?.bank != null ? ' desde ${tx!.bank}' : ''}$who)'
          '${finalDiscount > 0 ? ' con ${CurrencyFormatter.format(finalDiscount)} de descuento' : ''}',
      data: {'invoice': invoiceNumber, 'total': finalTotal, 'discount': finalDiscount},
    );
    // «Precio en esta venta» (0.18.11): queda anotado quién lo cambió y de cuánto a cuánto
    for (final item in items) {
      final manual = item.manualPrice;
      if (manual == null) continue;
      final list = item.autoPrice ? item.basePrice : item.fixedPrice;
      ActivityRepository.instance.log(
        businessId: businessId,
        action: ActivityAction.salePrice,
        summary: 'Vendió ${item.displayName} a ${CurrencyFormatter.format(item.perStep(manual))} ${item.isPack ? 'el paquete' : 'c/u'} '
            '(precio normal ${CurrencyFormatter.format(item.perStep(list))}) en $invoiceNumber',
        data: {'invoice': invoiceNumber, 'product_id': item.product.id, 'from': list, 'to': manual, 'quantity': item.quantity},
      );
    }

    DataEvents.instance.salesChanged();
    return createdSales;
  }

  /// Cobra los servicios de una orden del tablero. Cada servicio queda como una
  /// línea de venta sin producto (no toca el inventario), con la placa y quién lo
  /// hizo en la nota. El descuento se reparte en proporción al precio.
  /// La propina no es venta del negocio: se guarda en la orden para el empleado.
  Future<List<Sale>> recordServiceSale({
    /// Autorización usada (0.15.0): la nube la exige si el fiado pasa el límite del rol
    String? authRequestId,
    required WorkOrder order,
    required String paymentMethod, // 'EFECTIVO' | 'TRANSFERENCIA' | 'FIADO'
    String? customerName,
    double discountAmount = 0,
    Map<String, String> staffNames = const {},

    /// Propina para quienes atendieron (se reparte en partes iguales)
    double tipAmount = 0,
    DateTime? now,

    /// Pago mixto (0.14.0): cuánto entró por cada medio; debe sumar el total
    Map<String, double>? paymentSplit,

    /// Transferencia (0.18.12): banco y referencia, opcionales
    TransferInfo? transfer,
  }) async {
    final tx = TransferInfo.appliesTo(paymentMethod, paymentSplit) && !(transfer?.isEmpty ?? true) ? transfer : null;
    final lines = order.lines;
    if (lines.isEmpty) throw Exception('La orden no tiene servicios para cobrar.');
    if (paymentMethod == 'FIADO' && (customerName ?? '').trim().isEmpty) {
      throw Exception('Para fiar escribe el nombre del cliente.');
    }
    final db = await _dbProvider.database;
    await CashRegisterRepository.instance.requireOpen(order.businessId);
    final businessId = order.businessId;
    final subtotal = lines.fold(0.0, (s, l) => s + l.price);
    final discount = discountAmount.clamp(0.0, subtotal).toDouble();
    final finalTotal = subtotal - discount;
    final at = now ?? appNow();
    final invoiceNumber = '#INV-${at.millisecondsSinceEpoch.toString().substring(5)}';
    final currentUser = AuthRepository.instance.currentUser;
    final seller = (currentUser?.name ?? '').trim().isNotEmpty
        ? currentUser!.name!
        : (currentUser?.email.split('@').first ?? 'Vendedor');
    final cleanCustomer = (customerName ?? '').trim().isEmpty ? null : customerName!.trim();
    // Servicios por sede (0.18.13): la venta, el fiado y la caja son de la sede del trabajo
    final branch = order.branchId;

    final created = <Sale>[];
    final charged = <ChargedLine>[];
    var commissions = const <Commission>[];
    WorkOrder? paid;
    String? customerId;
    var customerIsNew = false;
    // Quien alquila la silla se queda con todo: para él el costo es el 100 % (0.18.21)
    final renters = await CommissionsRepository.rentersOf(businessId);

    // Con internet, otro equipo no lo puede cobrar al mismo tiempo (0.18.34)
    final claimed = (await _liveServiceLines(db, order.id)).isEmpty;
    if (claimed) await ServiceCloud.instance.claimCharge(order);

    try {
      await db.transaction((txn) async {
        // Un trabajo se cobra una sola vez (0.18.30). Lo anulado no cuenta, y los productos
        // que se cobraron con él tampoco
        if ((await _liveServiceLines(txn, order.id)).isNotEmpty) {
          throw Exception('Este trabajo ya se cobró. Míralo en el historial.');
        }
        await _refuseIfChargedElsewhere(txn, order.id);
        if (paymentMethod == 'FIADO' && cleanCustomer != null) {
          final existing = await txn.query(
            'customers',
            where: 'business_id = ? AND LOWER(name) = ?',
            whereArgs: [businessId, cleanCustomer.toLowerCase()],
            limit: 1,
          );
          if (existing.isNotEmpty) {
            customerId = existing.first['id'] as String;
            await txn.rawUpdate(
              'UPDATE customers SET debt_balance = debt_balance + ? WHERE id = ?',
              [finalTotal, customerId],
            );
          } else {
            customerId = const Uuid().v4();
            customerIsNew = true;
            await txn.insert('customers', {
              'id': customerId,
              'business_id': businessId,
              'name': cleanCustomer,
              'phone': order.customerPhone,
              'debt_balance': finalTotal,
              'created_at': at.toIso8601String(),
              'is_synced': 0,
            });
          }
          await BranchDebts.add(txn, businessId: businessId, customerId: customerId!, branchId: branch, delta: finalTotal);
        }

        for (final line in lines) {
          final share = subtotal > 0 ? line.price / subtotal : 1 / lines.length;
          final lineDiscount = discount * share;
          final lineTotal = (line.price - lineDiscount).clamp(0.0, double.infinity).toDouble();
          final who = [for (final id in line.staffIds) staffNames[id] ?? 'Empleado'].join(', ');
          final note = [
            if ((order.plate ?? '').isNotEmpty) 'Placa ${order.plate}',
            if (who.isNotEmpty) 'Atendió: $who',
          ].join(' · ');
          final saleId = const Uuid().v4();
          final staffJson = jsonEncode(line.staffIds);
          // La comisión de quienes lo hicieron es el costo del servicio
          final commission = CommissionsRepository.commissionOf(lineTotal, line.commissionPct, line.staffIds, renters: renters);
          charged.add((saleId: saleId, total: lineTotal, line: line));
          await txn.insert('sales', {
            'id': saleId,
            'business_id': businessId,
            'product_id': null,
            'product_name': line.name,
            'quantity': 1,
            'customer_id': customerId,
            'customer_name': cleanCustomer,
            'seller_name': seller,
            'date': at.toIso8601String(),
            'total': lineTotal,
            'total_cost': commission,
            'net_profit': lineTotal - commission,
            'payment_method': paymentMethod,
            'payment_status': paymentMethod == 'FIADO' ? 'PENDIENTE' : 'PAGADO',
            'notes': note.isEmpty ? null : note,
            'invoice_number': invoiceNumber,
            'discount_amount': lineDiscount,
            // Pago mixto: cada línea guarda su parte de cada medio (la caja cuenta el efectivo)
            'payment_split': paymentSplit == null || finalTotal <= 0
                ? null
                : PaymentMethod.encodeSplit({for (final e in paymentSplit.entries) e.key: e.value * lineTotal / finalTotal}),
            'service_id': line.serviceId,
            'work_order_id': order.id,
            'staff_ids': staffJson,
            'branch_id': branch,
            'created_at': at.toIso8601String(),
            if (tx != null) ...tx.columns,
            'is_synced': 0,
          });
          created.add(Sale(
            id: saleId,
            businessId: businessId,
            productId: '',
            productName: line.name,
            quantity: 1,
            unitPrice: lineTotal,
            unitCost: commission,
            totalAmount: lineTotal,
            netProfit: lineTotal - commission,
            paymentMethod: paymentMethod,
            customerName: cleanCustomer,
            sellerName: seller,
            date: at,
            // Con su número sube a la nube: en otro equipo sigue siendo un solo cobro (0.18.30)
            invoiceNumber: invoiceNumber,
            serviceId: line.serviceId,
            workOrderId: order.id,
            staffIds: staffJson,
            paymentSplit: paymentSplit == null || finalTotal <= 0
                ? null
                : PaymentMethod.encodeSplit({for (final e in paymentSplit.entries) e.key: e.value * lineTotal / finalTotal}),
            transferBank: tx?.bank,
            transferRef: tx?.ref,
            branchId: branch,
          ));
        }
        // Las comisiones y el trabajo pagado van en la misma operación: si la app se cierra
        // enseguida, no queda cobrado a medias (0.18.30)
        commissions = CommissionsRepository.forOrder(order: order, charged: charged, tip: tipAmount, renters: renters, at: at);
        for (final c in commissions) {
          await txn.insert('commissions', c.toMap());
        }
        final done = ServicesRepository.paidOrder(order,
            saleIds: [for (final s in created) s.id], paymentMethod: paymentMethod, total: finalTotal, discount: discount, tip: tipAmount, at: at);
        final row = done.toMap();
        if (await txn.update('work_orders', row, where: 'id = ?', whereArgs: [order.id]) > 0) paid = done;
      });
    } catch (_) {
      // Si falló porque otro intento de aquí mismo ya lo cobró, sigue apartado hasta que suba
      if (claimed && (await _liveServiceLines(db, order.id)).isEmpty) ServiceCloud.instance.releaseCharge(order);
      rethrow;
    }

    await _queueCustomer(db, customerId, customerIsNew, finalTotal, authRequestId: authRequestId, branchId: branch);
    for (final (i, sale) in created.indexed) {
      SupabaseService.instance.insertSaleToCloud({
        ...sale.toMap(),
        'notes': null,
        // El precio del servicio antes del descuento, como en Vender (0.18.33)
        'unit_price': lines[i].price,
        if (authRequestId != null) 'auth_request_id': authRequestId,
      });
    }
    CommissionsRepository.upload(commissions);
    if (paid != null) SupabaseService.instance.upsertWorkOrderToCloud(paid!.toMap());
    final what = lines.length == 1 ? lines.first.name : '${lines.length} servicios';
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.serviceSale,
      summary: 'Cobró $what${(order.plate ?? '').isNotEmpty ? ' (${order.plate})' : ''} por '
          '${CurrencyFormatter.format(finalTotal)} (${PaymentMethod.label(paymentMethod).toLowerCase()})'
          '${discount > 0 ? ' con ${CurrencyFormatter.format(discount)} de descuento' : ''}',
      data: {'work_order_id': order.id, 'total': finalTotal},
    );
    DataEvents.instance.salesChanged();
    return created;
  }

  /// Las líneas de servicio de un trabajo que siguen cobradas (sin anular)
  static Future<List<Map<String, Object?>>> _liveServiceLines(DatabaseExecutor db, String workOrderId) => db.query('sales',
      where: "work_order_id = ? AND COALESCE(product_id, '') = '' AND return_of IS NULL AND voided_at IS NULL",
      whereArgs: [workOrderId],
      orderBy: 'rowid');

  /// Trabajos de esta sede con dos cobros vigentes (0.18.34): dos equipos lo cobraron sin
  /// internet. Cada cobro con sus servicios; la app no anula nada sola
  Future<List<TwiceSoldOrder>> servicesChargedTwice(String businessId) async {
    final rows = await (await _dbProvider.database).rawQuery(
        'SELECT s.*, w.plate AS order_plate, w.number AS order_number FROM sales s LEFT JOIN work_orders w ON w.id = s.work_order_id '
        "WHERE s.business_id = ? AND s.date >= ? AND s.work_order_id IS NOT NULL AND COALESCE(s.product_id, '') = '' "
        "AND s.return_of IS NULL AND s.voided_at IS NULL${BranchRepository.scope('s.branch_id')} ORDER BY s.date, s.rowid",
        [businessId, appNow().subtract(const Duration(days: 90)).toIso8601String(), ...BranchRepository.scopeArgs()]);
    final orders = <String, Map<String, List<Sale>>>{};
    final names = <String, String>{};
    for (final r in rows) {
      final order = r['work_order_id'] as String;
      final invoice = (r['invoice_number'] as String?) ?? '';
      // Los cobros viejos no guardaban el número: sus líneas comparten la hora
      final charge = invoice.isEmpty ? r['date'] as String : invoice;
      orders.putIfAbsent(order, () => {}).putIfAbsent(charge, () => []).add(saleFromRow(r));
      final plate = (r['order_plate'] as String?) ?? '', number = (r['order_number'] as String?) ?? '';
      names[order] = plate.isNotEmpty ? plate : (number.isEmpty ? 'un trabajo' : 'el trabajo $number');
    }
    return [
      for (final MapEntry(:key, value: charges) in orders.entries)
        if (charges.length > 1) (code: names[key]!, sales: charges.values.toList()),
    ];
  }

  /// El trabajo ya quedó pagado en otro equipo y su venta todavía no ha bajado (0.18.33)
  static Future<void> _refuseIfChargedElsewhere(DatabaseExecutor txn, String workOrderId) async {
    final rows = await txn.query('work_orders', columns: ['status', 'sale_ids'], where: 'id = ?', whereArgs: [workOrderId], limit: 1);
    if (rows.isEmpty || rows.first['status'] != WorkOrder.delivered) return;
    final ids = [for (final id in jsonDecode(rows.first['sale_ids'] as String? ?? '[]') as List) '$id'];
    if (ids.isEmpty) return;
    final here = await txn.query('sales', columns: ['id'], where: 'id IN (${List.filled(ids.length, '?').join(',')})', whereArgs: ids, limit: 1);
    if (here.isEmpty) throw Exception('Este trabajo ya se cobró en otro equipo.');
  }

  /// El cobro vigente de los servicios de un trabajo; vacío si no se ha cobrado (0.18.30)
  Future<List<Sale>> serviceSalesOf(String workOrderId) async =>
      [for (final r in await _liveServiceLines(await _dbProvider.database, workOrderId)) saleFromRow(r)];

  /// Los productos que se cobraron con un trabajo y siguen vendidos (sin anular ni devolver)
  Future<List<Sale>> productSalesOf(String workOrderId) async {
    final rows = await (await _dbProvider.database).rawQuery(
        'SELECT s.*, r.returned_quantity FROM sales s $_returnedJoin '
        "WHERE s.work_order_id = ? AND COALESCE(s.product_id, '') <> '' AND s.return_of IS NULL AND s.voided_at IS NULL ORDER BY s.rowid",
        [workOrderId]);
    return [for (final r in rows) saleFromRow(r)].where((s) => !s.fullyReturned).toList();
  }

  /// Productos cobrados con [order] antes de la 0.18.29, que no guardaban el trabajo: se
  /// reconocen por la nota y la hora. Se anulan aparte, en Ventas.
  Future<List<Sale>> looseProductSalesOf(WorkOrder order) async {
    final charged = await serviceSalesOf(order.id);
    if (charged.isEmpty) return const [];
    final from = charged.first.date;
    final rows = await (await _dbProvider.database).query('sales',
        where: 'business_id = ? AND notes = ? AND work_order_id IS NULL AND voided_at IS NULL AND date >= ? AND date < ?',
        whereArgs: [
          order.businessId,
          'Con la orden ${order.title}',
          from.toIso8601String(),
          from.add(const Duration(minutes: 5)).toIso8601String(),
        ]);
    return [for (final r in rows) saleFromRow(r)];
  }

  /// El cliente de una venta. Las que llegan de otro equipo traen el nombre y no siempre su
  /// enlace: se busca por nombre, como al anular (0.18.30)
  static Future<String?> _customerOf(DatabaseExecutor db, Map<String, Object?> sale) async {
    if (sale['customer_id'] case final String id) return id;
    final name = (sale['customer_name'] as String?)?.trim().toLowerCase() ?? '';
    if (name.isEmpty) return null;
    final rows = await db.query('customers',
        columns: ['id'], where: 'business_id = ? AND LOWER(name) = ?', whereArgs: [sale['business_id'], name], limit: 1);
    return rows.firstOrNull?['id'] as String?;
  }

  /// Lleva a la nube el fiado: un cliente nuevo se crea con su deuda; a uno
  /// existente se le suma la diferencia, para no pisar abonos de otros dispositivos.
  /// No espera a que suba: lo anota de primero y la venta se anota enseguida. Si se
  /// esperara, al cerrar la app a mitad la venta no quedaría anotada (0.18.30)
  Future<void> _queueCustomer(Database db, String? customerId, bool isNew, double amount,
      {String? authRequestId, String? branchId}) async {
    if (customerId == null) return;
    final cloud = SupabaseService.instance;
    if (!isNew) {
      unawaited(cloud.adjustCustomerDebtInCloud(customerId, amount, authRequestId: authRequestId, branchId: branchId));
      return;
    }
    final rows = await db.query('customers', where: 'id = ?', whereArgs: [customerId], limit: 1);
    if (rows.isEmpty) return;
    if (branchId == null || amount <= 0) {
      unawaited(cloud.upsertCustomerToCloud(rows.first));
      return;
    }
    // Cliente nuevo fiado en una sede extra (0.18.12): se crea sin deuda y la deuda
    // entra por la función de la nube, que la anota también en su sede
    unawaited(cloud.upsertCustomerToCloud({...rows.first, 'debt_balance': 0.0}));
    unawaited(cloud.adjustCustomerDebtInCloud(customerId, amount, authRequestId: authRequestId, branchId: branchId));
  }

  /// Guarda una cotización formal (proforma) sin descontar inventario
  Future<Quotation> recordQuotation({
    required String businessId,
    required List<CartItem> items,
    String? customerName,
    String? customerPhone,
    double discountAmount = 0.0,
    int validDays = 7,
    String? notes,

    /// De dónde vino: en el local o por WhatsApp (los de la tienda llegan solos)
    String source = Quotation.sourceLocal,
  }) async {
    if (items.isEmpty) {
      throw Exception('Agrega al menos un producto para generar una cotización.');
    }

    final db = await _dbProvider.database;
    final now = appNow();
    final quotationId = const Uuid().v4();
    final quotationNumber = 'COT-${now.millisecondsSinceEpoch.toString().substring(6)}';
    final validUntil = now.add(Duration(days: validDays));

    final totalSubtotal = items.fold(0.0, (sum, i) => sum + (i.manualPrice == null ? i.subtotal : Pack.money(i.manualPrice! * i.quantity)));
    final totalAmount = (totalSubtotal - discountAmount).clamp(0.0, double.infinity);

    final currentUser = AuthRepository.instance.currentUser;
    final seller = (currentUser?.name != null && currentUser!.name!.trim().isNotEmpty)
        ? currentUser.name!
        : (currentUser?.email.split('@').first ?? 'Vendedor');

    final List<QuotationItem> quotationItems = [];

    await db.transaction((txn) async {
      await txn.insert('quotations', {
        'id': quotationId,
        'business_id': businessId,
        'quotation_number': quotationNumber,
        'customer_name': customerName?.trim().isNotEmpty == true ? customerName!.trim() : null,
        'customer_phone': customerPhone?.trim().isNotEmpty == true ? customerPhone!.trim() : null,
        'total_amount': totalAmount,
        'discount_amount': discountAmount,
        'notes': notes,
        'status': 'PENDIENTE',
        'valid_until': validUntil.toIso8601String(),
        'source': source,
        'created_at': now.toIso8601String(),
        'seller_name': seller,
      });

      for (final item in items) {
        final itemId = const Uuid().v4();
        final qItem = QuotationItem(
          id: itemId,
          quotationId: quotationId,
          productId: item.product.id,
          productName: item.displayName,
          quantity: item.quantity,
          // «Precio en esta venta» (0.18.11): la cotización lleva el precio pedido
          unitPrice: item.manualPrice ?? item.unitPrice,
          subtotal: item.manualPrice == null ? item.subtotal : Pack.money(item.manualPrice! * item.quantity),
          variantId: item.variant?.id,
          variantName: item.variant?.label,
          packUnits: item.packUnits,
        );
        quotationItems.add(qItem);

        await txn.insert('quotation_items', qItem.toMap());
      }
    });

    return Quotation(
      id: quotationId,
      businessId: businessId,
      quotationNumber: quotationNumber,
      customerName: customerName,
      customerPhone: customerPhone,
      totalAmount: totalAmount,
      discountAmount: discountAmount,
      notes: notes,
      status: 'PENDIENTE',
      validUntil: validUntil,
      createdAt: now,
      sellerName: seller,
      items: quotationItems,
    );
  }

  /// Obtiene cotizaciones de la empresa
  Future<List<Quotation>> getQuotations({required String businessId}) async {
    final db = await _dbProvider.database;
    final rows = await db.query(
      'quotations',
      where: 'business_id = ?',
      whereArgs: [businessId],
      orderBy: 'created_at DESC',
    );

    // Todos los ítems de las cotizaciones del negocio en una sola consulta
    final itemRows = await db.rawQuery('''
      SELECT qi.* FROM quotation_items qi
      JOIN quotations q ON q.id = qi.quotation_id
      WHERE q.business_id = ?
    ''', [businessId]);
    final itemsByQuotation = <String, List<QuotationItem>>{};
    for (final m in itemRows) {
      itemsByQuotation.putIfAbsent(m['quotation_id'] as String, () => []).add(QuotationItem.fromMap(m));
    }

    return [
      for (final row in rows) Quotation.fromMap(row, itemsByQuotation[row['id'] as String] ?? []),
    ];
  }

  /// Cuánto se ha devuelto de cada línea, para leerlo junto con las ventas `s` (0.18.23)
  static const _returnedJoin = 'LEFT JOIN (SELECT return_of AS returned_line, SUM(-quantity) AS returned_quantity FROM sales '
      'WHERE return_of IS NOT NULL AND voided_at IS NULL GROUP BY return_of) r ON r.returned_line = s.id';

  /// Ventas por entregar, agrupadas por número de venta (las más viejas primero). Sin las
  /// que se devolvieron completas; si queda algo por llevar, la venta va con todas sus líneas
  Future<List<List<Sale>>> pendingDeliveries(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.rawQuery(
        'SELECT s.*, r.returned_quantity FROM sales s $_returnedJoin '
        // Lo que falta cobrar al recibir no sale de la lista, aunque una versión vieja de
        // la app lo haya marcado entregado sin preguntar cómo pagó (0.18.22)
        'WHERE s.business_id = ? AND (s.delivery_status = ? OR (s.payment_method = ? AND s.return_of IS NULL)) '
        "AND s.voided_at IS NULL${BranchRepository.scope('s.branch_id')} ORDER BY s.date ASC",
        [businessId, Sale.toDeliver, PaymentMethod.onDelivery, ...BranchRepository.scopeArgs()]);
    final groups = <String, List<Sale>>{};
    for (final r in rows) {
      final s = saleFromRow(r);
      groups.putIfAbsent(s.invoiceNumber ?? s.id, () => []).add(s);
    }
    return groups.values.where((g) => !g.every((s) => s.fullyReturned)).toList();
  }

  /// Lo que hay que cobrar al entregar un «Paga al recibir» (0.18.22): los productos, sin
  /// lo que ya se devolvió, más el domicilio. 0 si ya está pagado
  Future<double> amountToCollect(List<Sale> lines) async {
    final db = await _dbProvider.database;
    var total = 0.0;
    for (final s in lines.where((s) => s.paymentMethod == PaymentMethod.onDelivery)) {
      final rows = await db.rawQuery(
          'SELECT COALESCE(SUM(total), 0) AS t FROM sales WHERE (id = ? OR return_of = ?) AND voided_at IS NULL', [s.id, s.id]);
      total += (rows.first['t'] as num).toDouble() + s.deliveryFee;
    }
    return total;
  }

  /// «Entregado»: guarda la fecha y lo sube a la nube. Si era «Paga al recibir»
  /// (0.18.22), hay que decir cómo pagó: la plata entra ahora, al turno de caja abierto
  Future<void> markDelivered(List<Sale> lines, {String? paymentMethod, TransferInfo? transfer}) async {
    final db = await _dbProvider.database;
    final toCollect = lines.any((s) => s.paymentMethod == PaymentMethod.onDelivery);
    if (toCollect) {
      if (!PaymentMethod.forOrders.contains(paymentMethod)) throw StateError('Elige cómo pagó el cliente.');
      await CashRegisterRepository.instance.requireOpen(lines.first.businessId);
    }
    final now = appNow().toIso8601String();
    final changed = <String, Map<String, Object?>>{};
    var collected = 0.0;
    await db.transaction((txn) async {
      for (final s in lines) {
        // Se lee de nuevo: dos toques casi a la vez no cobran dos veces. Una devolución
        // hecha antes de cobrar se cobra junto con su venta
        final rows = await txn.query('sales',
            columns: ['id', 'payment_method', 'total', 'return_of'],
            where: '(id = ? OR return_of = ?) AND voided_at IS NULL',
            whereArgs: [s.id, s.id]);
        for (final r in rows) {
          final pending = r['payment_method'] == PaymentMethod.onDelivery;
          final fields = <String, Object?>{
            if (r['return_of'] == null) ...{'delivery_status': Sale.delivered, 'delivered_at': now},
            if (pending) ...{
              'payment_method': paymentMethod,
              'paid_at': now,
              if (paymentMethod == PaymentMethod.transfer && transfer != null) ...transfer.columns,
            },
          };
          if (fields.isEmpty) continue;
          if (pending) collected += (r['total'] as num).toDouble();
          final id = r['id'] as String;
          await txn.update('sales', {...fields, if (pending) 'payment_status': 'PAGADO'}, where: 'id = ?', whereArgs: [id]);
          changed[id] = fields;
        }
      }
    });
    for (final e in changed.entries) {
      SupabaseService.instance.updateSaleDeliveryInCloud(e.key, e.value);
    }
    if (toCollect && changed.values.any((f) => f.containsKey('paid_at'))) {
      ActivityRepository.instance.log(
        businessId: lines.first.businessId,
        action: ActivityAction.sale,
        summary: 'Cobró al entregar ${CurrencyFormatter.format(collected)} (${PaymentMethod.label(paymentMethod).toLowerCase()})'
            '${lines.first.customerName?.isNotEmpty == true ? ' a ${lines.first.customerName}' : ''}',
        data: {'invoice': lines.first.invoiceNumber, 'total': collected},
      );
      DataEvents.instance.cashChanged();
    }
    DataEvents.instance.salesChanged();
  }

  /// Elimina una cotización con sus productos. Un pedido de la tienda ya vendido no se
  /// elimina (0.18.22): la nube lo marcaba «Rechazado» aunque ya era una venta
  Future<void> deleteQuotation(String quotationId) async {
    final db = await _dbProvider.database;
    final sold = await db.query('quotations',
        columns: ['id'],
        where: "id = ? AND source = ? AND status = 'FACTURADA'",
        whereArgs: [quotationId, Quotation.sourceStore],
        limit: 1);
    if (sold.isNotEmpty) throw StateError('Este pedido ya se vendió y no se puede eliminar.');
    final order = await db.query('quotations',
        columns: ['business_id'], where: 'id = ? AND source = ?', whereArgs: [quotationId, Quotation.sourceStore], limit: 1);
    if (order.isNotEmpty) {
      final businessId = order.first['business_id'] as String;
      switch (await StoreOrdersRepository.instance.reject(quotationId, businessId)) {
        case OrderClaim.sold:
          throw StateError('Otra persona del equipo ya vendió este pedido.');
        case OrderClaim.held:
          throw StateError(await StoreOrdersRepository.instance.heldMessage(quotationId, businessId));
        default:
      }
    }
    await db.transaction((txn) async {
      await txn.delete('quotation_items', where: 'quotation_id = ?', whereArgs: [quotationId]);
      await txn.delete('quotations', where: 'id = ?', whereArgs: [quotationId]);
    });
  }

  /// Si era un pedido de la tienda, la nube sabe que se confirmó
  Future<void> _tellStoreOrder(Database db, String quotationId, String status) async {
    final row = await db.query('quotations', columns: ['source'], where: 'id = ?', whereArgs: [quotationId], limit: 1);
    if (row.isNotEmpty && row.first['source'] == Quotation.sourceStore) {
      await SupabaseService.instance.updateStoreOrderInCloud(quotationId, status);
    }
  }

  /// Obtener ventas filtradas exclusivamente por la empresa con resolución de foto de producto
  Future<List<Sale>> getSales({
    required String businessId,
    String? dateFilter,
  }) async {
    final db = await _dbProvider.database;
    String sql = '''
      SELECT s.*, COALESCE(s.product_photo_path, p.photo_path) AS resolved_photo, p.name AS current_name, w.plate AS order_plate,
             r.returned_quantity
      FROM sales s
      LEFT JOIN products p ON s.product_id = p.id
      LEFT JOIN work_orders w ON w.id = s.work_order_id
      $_returnedJoin
      WHERE s.business_id = ?${BranchRepository.scope('s.branch_id')}
    ''';
    // Sede elegida (0.18.0)
    final List<dynamic> args = [businessId, ...BranchRepository.scopeArgs()];

    if (dateFilter != null && dateFilter.isNotEmpty) {
      sql += ' AND s.date LIKE ?';
      args.add('$dateFilter%');
    }
    sql += ' ORDER BY s.date DESC';

    final List<Map<String, dynamic>> maps = await db.rawQuery(sql, args);

    return maps.map((map) => saleFromRow(map, businessId: businessId)).toList();
  }

  /// Una venta por su id (para anular el cobro de un servicio); null si no existe
  /// Todas las líneas de la misma venta (mismo número), en el orden en que se vendieron
  Future<List<Sale>> linesOf(Sale sale) async {
    if ((sale.invoiceNumber ?? '').isEmpty) return [sale];
    final db = await _dbProvider.database;
    // Con el nombre de hoy de cada producto, para la lista (0.16.8, D1)
    final rows = await db.rawQuery(
        'SELECT s.*, p.name AS current_name, w.plate AS order_plate, r.returned_quantity FROM sales s LEFT JOIN products p ON p.id = s.product_id '
        'LEFT JOIN work_orders w ON w.id = s.work_order_id $_returnedJoin '
        'WHERE s.business_id = ? AND s.invoice_number = ? ORDER BY s.rowid',
        [sale.businessId, sale.invoiceNumber]);
    return rows.isEmpty ? [sale] : [for (final r in rows) saleFromRow(r)];
  }

  /// La nota de la venta de un pedido de la tienda: dice de qué pedido salió
  static String storeNote(String code) => 'Pedido $code de la tienda';

  /// Los pedidos de la tienda que tienen más de una venta sin anular ni devolver, cada
  /// una con sus líneas (0.18.27). De cualquier sede: el pedido es uno solo. Mira los
  /// últimos 90 días: se consulta cada vez que se buscan pedidos.
  Future<List<TwiceSoldOrder>> ordersSoldTwice(String businessId) async {
    final db = await _dbProvider.database;
    final rows = await db.rawQuery(
        'SELECT DISTINCT notes, $saleKey AS sale_key FROM sales '
        'WHERE business_id = ? AND date >= ? AND voided_at IS NULL AND return_of IS NULL AND notes LIKE ?',
        [businessId, appNow().subtract(const Duration(days: 90)).toIso8601String(), storeNote('%')]);
    final keys = <String, List<String>>{};
    for (final r in rows) {
      keys.putIfAbsent(r['notes'] as String, () => []).add(r['sale_key'] as String);
    }
    final out = <TwiceSoldOrder>[];
    for (final MapEntry(key: note, value: found) in keys.entries) {
      if (found.length < 2) continue;
      final alive = <List<Sale>>[];
      for (final key in found) {
        final lines = await db.query('sales',
            where: 'business_id = ? AND $saleKey = ? AND voided_at IS NULL', whereArgs: [businessId, key], orderBy: 'rowid');
        // Devuelta entera ya no cuenta como venta: las devoluciones restan
        if (lines.fold<int>(0, (n, l) => n + (l['quantity'] as num).toInt()) <= 0) continue;
        alive.add([
          for (final l in lines)
            if (l['return_of'] == null) saleFromRow(l),
        ]);
      }
      if (alive.length < 2) continue;
      alive.sort((a, b) => a.first.date.compareTo(b.first.date));
      final [before, after] = storeNote('%').split('%');
      out.add((code: note.substring(before.length, note.length - after.length), sales: alive));
    }
    return out;
  }

  Future<Sale?> getSaleById(String id) async {
    final db = await _dbProvider.database;
    final rows = await db.query('sales', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : saleFromRow(rows.first);
  }

  /// Fila de la tabla sales -> Sale (la tabla guarda total y total_cost, no precios unitarios)
  static Sale saleFromRow(Map<String, dynamic> map, {String? businessId}) {
    final photoPath = map['resolved_photo'] as String? ?? map['product_photo_path'] as String?;
    return Sale(
      id: map['id'] as String,
      businessId: map['business_id'] as String? ?? businessId ?? 'default_business',
      productId: map['product_id'] as String? ?? '',
      productName: map['product_name'] as String,
      productPhotoPath: photoPath,
      quantity: (map['quantity'] as num).toInt(),
      // Una devolución lleva la cantidad en negativo: el precio por unidad es el mismo
      unitPrice: (map['quantity'] as num).toInt() != 0
          ? ((map['total'] as num).toDouble()) / ((map['quantity'] as num).toInt())
          : 0.0,
      unitCost: (map['quantity'] as num).toInt() != 0
          ? ((map['total_cost'] as num).toDouble()) / ((map['quantity'] as num).toInt())
          : 0.0,
      totalAmount: (map['total'] as num).toDouble(),
      netProfit: (map['net_profit'] as num).toDouble(),
      paymentMethod: map['payment_method'] as String,
      customerName: map['customer_name'] as String?,
      sellerName: map['seller_name'] as String?,
      date: BusinessClock.parseWall(map['date'])!,
      isSynced: (map['is_synced'] as int?) == 1,
      // Sin la talla, anular la venta no le devolvía la unidad a la variante
      variantId: map['variant_id'] as String?,
      variantName: map['variant_name'] as String?,
      packUnits: (map['pack_units'] as num?)?.toInt(),
      serviceId: map['service_id'] as String?,
      workOrderId: map['work_order_id'] as String?,
      staffIds: map['staff_ids'] as String?,
      invoiceNumber: map['invoice_number'] as String?,
      voidedAt: BusinessClock.parseWall(map['voided_at']),
      voidReason: map['void_reason'] as String?,
      voidedBy: map['voided_by'] as String?,
      paymentSplit: map['payment_split'] as String?,
      // 0.13.4: promoción y «Por entregar»
      promotionId: map['promotion_id'] as String?,
      promotionName: map['promotion_name'] as String?,
      promotionDiscount: (map['promotion_discount'] as num?)?.toDouble() ?? 0,
      deliveryStatus: map['delivery_status'] as String?,
      deliveryNote: map['delivery_note'] as String?,
      deliveredAt: BusinessClock.parseWall(map['delivered_at']),
      deliveryFee: (map['delivery_fee'] as num?)?.toDouble() ?? 0,
      paidAt: BusinessClock.parseWall(map['paid_at']),
      returnOf: map['return_of'] as String?,
      branchId: map['branch_id'] as String?,
      transferBank: map['transfer_bank'] as String?,
      transferRef: map['transfer_ref'] as String?,
      currentName: map['current_name'] as String?,
      plate: map['order_plate'] as String?,
      returned: (map['returned_quantity'] as num?)?.toInt() ?? 0,
      exchangeOf: _exchangeNote.firstMatch(map['notes'] as String? ?? '')?.group(1),
    );
  }

  /// Cuántas unidades ya se devolvieron de una línea de venta (0.15.0)
  Future<int> returnedQuantity(String saleId) async => _returnedIn(await _dbProvider.database, saleId);

  static Future<int> _returnedIn(DatabaseExecutor db, String saleId) async {
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(-quantity), 0) AS q FROM sales WHERE return_of = ? AND voided_at IS NULL',
      [saleId],
    );
    return (rows.first['q'] as num?)?.toInt() ?? 0;
  }

  /// Devolución parcial (0.15.0, decisiones del dueño del 15 nov): una venta en negativo
  /// con el mismo medio de pago, así la caja, los reportes y los totales por medio se
  /// ajustan solos (efectivo: la caja espera menos; fiado: baja la deuda). Si [restock],
  /// las unidades vuelven al inventario; si no (llegó dañado), queda anotado como baja.
  ///
  /// Venta mixta (0.16.4): se devuelve por un solo medio, [refundMethod] (por
  /// defecto, efectivo si se pagó parte en efectivo). Antes quedaba «Mixto» en
  /// negativo y la caja no bajaba.
  Future<Sale> returnSale(
    Sale line, {
    required int quantity,
    required bool restock,
    String? reason,
    String? refundMethod,
    DateTime? now,

    /// Lo que hay que entregarle al cliente: había abonado más de lo que queda debiendo (0.18.38)
    void Function(double amount)? onHandBack,
  }) async {
    if (line.isVoided || line.isReturn || line.isService) throw StateError('Esa venta no se puede devolver.');
    final method = refundMethodFor(line, refundMethod);
    final left = line.quantity - await returnedQuantity(line.id);
    if (quantity < 1 || quantity > left) throw StateError('Solo quedan $left por devolver.');
    final db = await _dbProvider.database;
    final at = now ?? appNow();
    final user = AuthRepository.instance.currentUser;
    final by = (user?.name ?? '').trim().isNotEmpty ? user!.name!.trim() : (user?.email.split('@').first ?? 'Alguien');
    final amount = _round(line.totalAmount / line.quantity * quantity);
    final cost = _round(line.unitCost * quantity);
    final cleanReason = (reason ?? '').trim();
    final id = const Uuid().v4();
    final original = (await db.query('sales', where: 'id = ?', whereArgs: [line.id], limit: 1)).first;
    final customerId = await _customerOf(db, original);
    var handBack = 0.0;

    await db.transaction((txn) async {
      await txn.insert('sales', {
        'id': id,
        'business_id': line.businessId,
        'product_id': line.productId,
        'product_name': line.productName,
        'quantity': -quantity,
        'customer_id': customerId,
        'customer_name': line.customerName,
        'seller_name': by,
        'date': at.toIso8601String(),
        'total': -amount,
        'total_cost': -cost,
        'net_profit': -(amount - cost),
        'payment_method': method,
        'payment_status': 'PAGADO',
        'notes': 'Devolución${cleanReason.isEmpty ? '' : ': $cleanReason'}${restock ? '' : ' (no volvió al inventario)'}',
        'invoice_number': line.invoiceNumber,
        'variant_id': line.variantId,
        'variant_name': line.variantName,
        'return_of': line.id,
        'created_at': at.toIso8601String(),
        // La devolución queda en la sede de la venta (0.18.0)
        'branch_id': line.branchId,
        // Y en el mismo banco (0.18.12): el cierre por banco se ajusta solo
        if (method == PaymentMethod.transfer) 'transfer_bank': line.transferBank,
        'is_synced': 0,
      });
      if (restock) await _moveStock(txn, line, delta: quantity, at: at, reason: 'Devolución ${line.invoiceNumber ?? ''}'.trim());
      // Fiado: lo devuelto baja la deuda (en la sede de la venta, 0.18.12)
      if (method == PaymentMethod.credit && customerId != null) {
        final c = await txn.query('customers', columns: ['debt_balance'], where: 'id = ?', whereArgs: [customerId], limit: 1);
        if (c.isNotEmpty) handBack = _overpaid(c.first, amount);
        await txn.rawUpdate('UPDATE customers SET debt_balance = MAX(0, debt_balance - ?) WHERE id = ?', [amount, customerId]);
        await BranchDebts.add(txn, businessId: line.businessId, customerId: customerId, branchId: line.branchId, delta: -amount);
      }
    });
    if (handBack > 0) onHandBack?.call(handBack);

    final sale = Sale(
      id: id,
      businessId: line.businessId,
      productId: line.productId,
      productName: line.productName,
      quantity: -quantity,
      unitPrice: line.unitPrice,
      unitCost: line.unitCost,
      totalAmount: -amount,
      netProfit: -(amount - cost),
      paymentMethod: method,
      customerName: line.customerName,
      sellerName: by,
      date: at,
      variantId: line.variantId,
      variantName: line.variantName,
      invoiceNumber: line.invoiceNumber,
      returnOf: line.id,
      branchId: line.branchId,
      transferBank: method == PaymentMethod.transfer ? line.transferBank : null,
    );
    final cloud = SupabaseService.instance;
    // Todos los pasos se anotan de una, como en el cambio de talla (0.18.30)
    await Future.wait([
      cloud.insertSaleToCloud({...sale.toMap(), 'customer_id': customerId, 'notes': null}),
      if (restock) _moveStockInCloud(line, quantity),
      if (method == PaymentMethod.credit && customerId != null)
        cloud.adjustCustomerDebtInCloud(customerId, -amount, branchId: line.branchId),
    ]);
    ActivityRepository.instance.log(
      businessId: line.businessId,
      action: ActivityAction.saleCancel,
      summary: 'Devolvió $quantity × ${line.productName} por ${CurrencyFormatter.format(amount)}'
          '${restock ? '' : ' (no volvió al inventario)'}${cleanReason.isEmpty ? '' : ' ($cleanReason)'}',
      data: {'sale_id': line.id, 'return_id': id},
    );
    DataEvents.instance.salesChanged();
    return sale;
  }

  /// Lo que sobra al bajarle [credit] a la deuda de [customer]: ya lo había abonado y la deuda
  /// no baja de cero (0.18.38). Lo que deba de otras compras se descuenta primero.
  static double _overpaid(Map<String, Object?> customer, double credit) {
    final extra = _round(credit - (customer['debt_balance'] as num).toDouble());
    return extra > 0 ? extra : 0;
  }

  /// Suma o resta unidades de una línea en el inventario de su sede y deja el movimiento
  static Future<void> _moveStock(DatabaseExecutor txn, Sale line,
      {required int delta, required DateTime at, required String reason, String type = 'AJUSTE'}) async {
    if (line.productId.isEmpty) return;
    var resulting = 0;
    if (line.branchId != null) {
      // Sede extra: el stock es el de la sede de la venta
      await BranchRepository.addStock(txn,
          businessId: line.businessId, branchId: line.branchId!, productId: line.productId, variantId: line.variantId, delta: delta);
    } else {
      await txn.rawUpdate('UPDATE products SET stock = stock + ? WHERE id = ? AND business_id = ?', [delta, line.productId, line.businessId]);
      if (line.variantId != null) {
        await txn.rawUpdate('UPDATE product_variants SET stock = stock + ?, updated_at = ? WHERE id = ?',
            [delta, at.toIso8601String(), line.variantId]);
      }
      final p = await txn.query('products', columns: ['stock'], where: 'id = ?', whereArgs: [line.productId], limit: 1);
      if (p.isNotEmpty) resulting = p.first['stock'] as int;
    }
    await txn.insert('stock_movements', {
      'id': const Uuid().v4(),
      'business_id': line.businessId,
      'product_id': line.productId,
      'type': type,
      'quantity': delta.abs(),
      'resulting_stock': resulting,
      'reason': reason,
      'date': at.toIso8601String(),
      if (line.branchId != null) 'branch_id': line.branchId,
    });
  }

  static Future<void> _moveStockInCloud(Sale line, int delta) async {
    if (line.productId.isEmpty) return;
    final cloud = SupabaseService.instance;
    if (line.branchId != null) {
      await cloud.adjustBranchStockInCloud(line.branchId!, line.productId, line.variantId, delta);
      return;
    }
    await Future.wait([
      cloud.adjustProductStockInCloud(line.productId, delta),
      if (line.variantId != null) cloud.adjustVariantStockInCloud(line.variantId!, delta),
    ]);
  }

  // ---------------------------------------------------------------------------
  // Cambiar por otra talla (0.18.29)
  // ---------------------------------------------------------------------------

  /// La nota de las dos líneas de un cambio: dice de qué venta salió. Sube a la nube.
  static String exchangeNote(String invoice) => 'Cambio de la venta $invoice';
  static final _exchangeNote = RegExp(r'^Cambio de la venta (\S+)$');

  static String _numberOf(Sale sale) => (sale.invoiceNumber ?? '').isEmpty ? sale.id : sale.invoiceNumber!;

  /// Por qué esta línea no se puede cambiar por otra talla; null si se puede
  String? exchangeBlock(Sale line) {
    if (line.isVoided || line.isReturn || line.isService) return 'Esa venta no se puede cambiar.';
    if (line.variantId == null) return 'Este producto no tiene tallas.';
    if (line.paymentMethod.toUpperCase() == PaymentMethod.mixed) {
      return 'Una venta de pago mixto no se puede cambiar. Usa «Devolver» y vende la otra talla.';
    }
    if (line.deliveryStatus == Sale.toDeliver) return 'Aún no se la has entregado. Usa «Devolver» y vende la otra talla.';
    final branches = BranchRepository.instance;
    if (branches.viewAll.value || line.branchId != BranchRepository.active) {
      return 'Esta venta es de la sede ${branches.nameOf(line.branchId)}. Cámbiate a esa sede para hacer el cambio.';
    }
    if (!branches.activeUsable) return 'Esta sede no está disponible para vender. Revisa tu plan en Stockealo Pro.';
    return null;
  }

  /// Lo que vale el cambio: lo que pagó por esas unidades y la diferencia, que es solo la
  /// del valor adicional entre las dos tallas. Así se respeta la promoción o el descuento.
  static ({double paid, double difference}) exchangeAmounts(Sale line, {ProductVariant? from, required ProductVariant to, required int quantity}) {
    final paid = _round(line.totalAmount / line.quantity * quantity);
    // Si la talla que trajo ya no existe no se sabe cuánto valía de más: vale lo mismo
    final difference = from == null ? 0.0 : _round((to.additionalPrice - from.additionalPrice) * quantity);
    return (paid: paid, difference: difference < -paid ? -paid : difference);
  }

  /// La que se llevó en un cambio de esta venta, si sigue vigente (sin anular ni devolver).
  /// Si esa también se cambió, la última que se llevó.
  Future<Sale?> liveExchangeOf(Sale sale) async => _liveExchange(await _dbProvider.database, sale);

  static Future<Sale?> _liveExchange(DatabaseExecutor db, Sale sale) async {
    final rows = await db.rawQuery(
        'SELECT s.*, r.returned_quantity FROM sales s $_returnedJoin '
        'WHERE s.business_id = ? AND s.notes = ? AND s.return_of IS NULL AND s.voided_at IS NULL ORDER BY s.date DESC',
        [sale.businessId, exchangeNote(_numberOf(sale))]);
    for (final taken in [for (final r in rows) saleFromRow(r)]) {
      final live = taken.fullyReturned ? await _liveExchange(db, taken) : taken;
      if (live != null) return live;
    }
    return null;
  }

  /// Las dos líneas del cambio al que pertenece [line] (la que volvió o la que se llevó),
  /// para su recibo; null si alguna no está en este equipo
  Future<({Sale back, Sale taken})?> exchangePair(Sale line) async {
    if (!line.isExchange) return null;
    final db = await _dbProvider.database;
    final rows = await db.query('sales',
        where: 'business_id = ? AND notes = ?', whereArgs: [line.businessId, exchangeNote(line.exchangeOf!)]);
    // Las dos se guardan con la misma hora: así no se mezclan dos cambios de la misma venta
    final lines = [for (final r in rows) saleFromRow(r)].where((s) => s.date.isAtSameMomentAs(line.date));
    final back = lines.where((s) => s.isReturn).firstOrNull;
    final taken = lines.where((s) => !s.isReturn).firstOrNull;
    return back == null || taken == null ? null : (back: back, taken: taken);
  }

  /// Cambia [quantity] unidades de [line] por la talla [to]. Guarda la devolución y la venta
  /// nueva en la misma operación: o quedan las dos o ninguna. La plata, la deuda y la caja
  /// solo cambian en la diferencia; si el cliente paga de más, [extraMethod] dice cómo.
  Future<SaleExchange> exchangeSale(
    Sale line, {
    required ProductVariant to,
    required int quantity,
    required bool restock,
    String? reason,
    String? extraMethod,
    TransferInfo? extraTransfer,
    String? authRequestId,
    DateTime? now,
  }) async {
    if (exchangeBlock(line) case final why?) throw StateError(why);
    if (to.id == line.variantId || to.productId != line.productId) throw StateError('Escoge otra talla del mismo producto.');
    final db = await _dbProvider.database;
    await CashRegisterRepository.instance.requireOpen(line.businessId);
    final at = now ?? appNow();
    final user = AuthRepository.instance.currentUser;
    final by = (user?.name ?? '').trim().isNotEmpty ? user!.name!.trim() : (user?.email.split('@').first ?? 'Vendedor');
    final method = line.paymentMethod.toUpperCase();
    final isCredit = method == PaymentMethod.credit;
    final note = exchangeNote(_numberOf(line));
    final invoice = '#INV-${at.millisecondsSinceEpoch.toString().substring(5)}';
    final branch = line.branchId;

    late Sale back, taken;
    late double difference;
    String? customerId;
    var debtDelta = 0.0, handBack = 0.0;

    await db.transaction((txn) async {
      // Todo se lee adentro: dos toques casi a la vez no cambian dos veces lo mismo
      final original = (await txn.query('sales', where: 'id = ? AND voided_at IS NULL', whereArgs: [line.id], limit: 1)).firstOrNull;
      if (original == null) throw StateError('Esa venta ya no se puede cambiar.');
      final left = line.quantity - await _returnedIn(txn, line.id);
      if (quantity < 1 || quantity > left) throw StateError(left <= 0 ? 'Ya se cambió o se devolvió todo lo de esta venta.' : 'Solo quedan $left por cambiar.');
      final product = (await txn.query('products', where: 'id = ?', whereArgs: [line.productId], limit: 1)).firstOrNull;
      final variants = {
        for (final r in await txn.query('product_variants', where: 'product_id = ?', whereArgs: [line.productId]))
          r['id'] as String: ProductVariant.fromMap(r),
      };
      final target = variants[to.id];
      if (product == null || target == null) throw StateError('Esa talla ya no está en el inventario.');
      final available = branch == null
          ? target.stock
          : ((await txn.query('branch_stock',
                      columns: ['stock'], where: 'branch_id = ? AND product_id = ? AND variant_key = ?', whereArgs: [branch, line.productId, to.id]))
                  .firstOrNull?['stock'] as int? ??
              0);
      if (available < quantity) throw StateError(available <= 0 ? 'La ${target.label} está agotada.' : 'De la ${target.label} solo quedan $available.');

      final amounts = exchangeAmounts(line, from: variants[line.variantId], to: target, quantity: quantity);
      difference = amounts.difference;
      final paid = amounts.paid;
      final total = _round(paid + difference);
      customerId = await _customerOf(txn, original);

      // Con qué queda pagada la nueva: igual que la original y, si paga de más por otro
      // medio, un pago mixto
      var takenMethod = method;
      String? split;
      if (difference > 0 && !isCredit) {
        final extra = extraMethod?.toUpperCase();
        if (extra == null || !PaymentMethod.forMixed.contains(extra)) throw StateError('Escoge cómo paga la diferencia.');
        if (paid <= 0) {
          takenMethod = extra;
        } else if (extra != method) {
          takenMethod = PaymentMethod.mixed;
          split = PaymentMethod.encodeSplit({method: paid, extra: difference});
        }
      }
      final bank = method == PaymentMethod.transfer ? line.transferBank : null;
      final tx = method == PaymentMethod.transfer
          ? TransferInfo.of(line.transferBank, line.transferRef)
          : (extraMethod?.toUpperCase() == PaymentMethod.transfer && difference > 0 ? extraTransfer : null);

      // El costo nuevo es el mayor entre el de ese día y el de hoy, como lo pone la nube
      final costNow = (product['purchase_price'] as num?)?.toDouble() ?? 0;
      final takenCost = costNow > line.unitCost ? costNow : line.unitCost;
      back = Sale(
        id: const Uuid().v4(),
        businessId: line.businessId,
        productId: line.productId,
        productName: line.productName,
        productPhotoPath: line.productPhotoPath,
        quantity: -quantity,
        unitPrice: line.unitPrice,
        unitCost: line.unitCost,
        totalAmount: -paid,
        netProfit: -(paid - _round(line.unitCost * quantity)),
        paymentMethod: method,
        customerName: line.customerName,
        sellerName: by,
        date: at,
        variantId: line.variantId,
        variantName: line.variantName,
        invoiceNumber: line.invoiceNumber,
        returnOf: line.id,
        branchId: branch,
        transferBank: bank,
        exchangeOf: _numberOf(line),
      );
      taken = Sale(
        id: const Uuid().v4(),
        businessId: line.businessId,
        productId: line.productId,
        productName: '${product['name']} (${target.label})',
        productPhotoPath: line.productPhotoPath,
        quantity: quantity,
        unitPrice: total / quantity,
        unitCost: takenCost,
        totalAmount: total,
        netProfit: total - _round(takenCost * quantity),
        paymentMethod: takenMethod,
        paymentSplit: split,
        customerName: line.customerName,
        sellerName: by,
        date: at,
        variantId: target.id,
        variantName: target.label,
        invoiceNumber: invoice,
        branchId: branch,
        transferBank: tx?.bank,
        transferRef: tx?.ref,
        exchangeOf: _numberOf(line),
      );
      for (final s in [back, taken]) {
        await txn.insert('sales', {
          'id': s.id,
          'business_id': s.businessId,
          'product_id': s.productId,
          'product_name': s.productName,
          'product_photo_path': s.productPhotoPath,
          'quantity': s.quantity,
          'customer_id': customerId,
          'customer_name': s.customerName,
          'seller_name': by,
          'date': at.toIso8601String(),
          'total': s.totalAmount,
          'total_cost': s.totalAmount - s.netProfit,
          'net_profit': s.netProfit,
          'payment_method': s.paymentMethod,
          // Un fiado sigue pendiente en la venta original: aquí se contaría dos veces
          'payment_status': 'PAGADO',
          'payment_split': s.paymentSplit,
          'notes': note,
          'invoice_number': s.invoiceNumber,
          'variant_id': s.variantId,
          'variant_name': s.variantName,
          'return_of': s.returnOf,
          'created_at': at.toIso8601String(),
          'branch_id': branch,
          'transfer_bank': s.transferBank,
          'transfer_ref': s.transferRef,
          'is_synced': 0,
        });
      }
      final from = line.variantName ?? '';
      if (restock) await _moveStock(txn, back, delta: quantity, at: at, reason: 'Cambio: volvió la $from');
      await _moveStock(txn, taken, delta: -quantity, at: at, reason: 'Cambio: se llevó la ${target.label}', type: 'SALIDA_VENTA');

      // Fiado: la deuda cambia solo en la diferencia y no baja de cero
      if (isCredit && customerId != null && difference != 0) {
        final owes = ((await txn.query('customers', columns: ['debt_balance'], where: 'id = ?', whereArgs: [customerId], limit: 1))
                    .firstOrNull?['debt_balance'] as num?)
                ?.toDouble() ??
            0;
        final extras = {
          for (final r in await txn.query('customer_branch_debts', where: 'customer_id = ? AND balance > 0', whereArgs: [customerId]))
            r['branch_id'] as String: (r['balance'] as num).toDouble(),
        };
        final here = BranchDebts.inBranch(BranchDebts.split(owes, extras), branch);
        debtDelta = difference < -here ? -here : difference;
        handBack = _round(debtDelta - difference);
        await txn.rawUpdate('UPDATE customers SET debt_balance = MAX(0, debt_balance + ?) WHERE id = ?', [debtDelta, customerId]);
        await BranchDebts.add(txn, businessId: line.businessId, customerId: customerId!, branchId: branch, delta: debtDelta);
      }
    });

    final cloud = SupabaseService.instance;
    // Todos los pasos se anotan de una, en este orden: si se esperara a que suba uno para
    // anotar el siguiente, al cerrar la app a mitad quedaría la venta sin su inventario
    await Future.wait([
      for (final s in [back, taken])
        cloud.insertSaleToCloud({
          ...s.toMap(),
          'customer_id': customerId,
          'notes': note,
          if (authRequestId != null && !s.isReturn) 'auth_request_id': authRequestId,
        }),
      if (restock) _moveStockInCloud(back, quantity),
      _moveStockInCloud(taken, -quantity),
      if (debtDelta != 0) cloud.adjustCustomerDebtInCloud(customerId!, debtDelta, authRequestId: authRequestId, branchId: branch),
    ]);

    final why = (reason ?? '').trim();
    ActivityRepository.instance.log(
      businessId: line.businessId,
      action: ActivityAction.saleCancel,
      summary: 'Cambió $quantity × ${line.productName} por ${taken.productName}'
          '${difference == 0 ? '' : difference > 0 ? ' y cobró ${CurrencyFormatter.format(difference)}' : ' y devolvió ${CurrencyFormatter.format(-difference)}'}'
          '${restock ? '' : ' (la que trajo no volvió al inventario)'}${why.isEmpty ? '' : ' ($why)'}',
      data: {'sale_id': line.id, 'return_id': back.id, 'new_sale_id': taken.id},
    );
    DataEvents.instance.salesChanged();
    return (back: back, taken: taken, difference: difference, handBack: handBack);
  }

  /// Medios por los que se puede devolver una línea: el suyo, o los del pago mixto
  static List<String> refundMethods(Sale line) {
    if (line.paymentMethod.toUpperCase() != PaymentMethod.mixed) return [line.paymentMethod];
    final parts = PaymentMethod.decodeSplit(line.paymentSplit).keys.toList();
    return parts.isEmpty ? [PaymentMethod.cash] : [for (final m in PaymentMethod.forMixedSale) if (parts.contains(m)) m];
  }

  /// El medio de la devolución: el pedido si es válido; si no, efectivo o el primero
  static String refundMethodFor(Sale line, String? wanted) {
    final options = refundMethods(line);
    if (wanted != null && options.contains(wanted)) return wanted;
    return options.contains(PaymentMethod.cash) ? PaymentMethod.cash : options.first;
  }

  static double _round(double v) => (v * 100).roundToDouble() / 100;

  /// Abonos de fiados por forma de pago y banco; [where] filtra `customer_payments`.
  /// Lo usan la caja y «Ventas de hoy» (0.18.21), para que den lo mismo
  static Future<List<({String method, Object? bank, double amount})>> paymentsBy(
      DatabaseExecutor db, String where, List<Object?> args) async {
    final rows = await db.rawQuery('''
      SELECT payment_method AS method, transfer_bank, COALESCE(SUM(amount), 0) AS amount FROM customer_payments
      WHERE $where GROUP BY payment_method, transfer_bank
    ''', args);
    return [
      for (final r in rows)
        (method: '${r['method'] ?? 'OTRO'}'.toUpperCase(), bank: r['transfer_bank'], amount: (r['amount'] as num).toDouble()),
    ];
  }

  /// Propinas de los trabajos de servicios entregados, por forma de pago; [where]
  /// filtra `work_orders`. Son de quien atendió: no son venta (0.18.21)
  static Future<Map<String, double>> tipsBy(DatabaseExecutor db, String where, List<Object?> args) async {
    try {
      final rows = await db.rawQuery('''
        SELECT payment_method AS method, COALESCE(SUM(tip), 0) AS amount FROM work_orders
        WHERE status = 'ENTREGADA' AND tip > 0 AND $where GROUP BY payment_method
      ''', args);
      final out = <String, double>{};
      for (final r in rows) {
        final method = '${r['method'] ?? 'OTRO'}'.toUpperCase();
        out[method] = (out[method] ?? 0) + (r['amount'] as num).toDouble();
      }
      return out;
    } on DatabaseException {
      return {};
    }
  }

  /// Obtiene el resumen de ventas del día actual de la empresa
  Future<Map<String, dynamic>> getTodaySummary(String businessId) {
    final now = appNow();
    final today = DateTime(now.year, now.month, now.day);
    return getSalesSummary(businessId, from: today, to: today.add(const Duration(days: 1)));
  }

  /// Resumen de ventas entre [from] (incluido) y [to] (excluido), en hora local
  Future<Map<String, dynamic>> getSalesSummary(
    String businessId, {
    required DateTime from,
    required DateTime to,
  }) async {
    // Las anuladas se ven en el historial, pero no suman
    final sales = (await getSales(businessId: businessId))
        .where((s) => !s.isVoided && !s.date.isBefore(from) && s.date.isBefore(to))
        .toList();

    double totalAmount = 0.0;
    double netProfit = 0.0;
    int totalUnits = 0;
    // Vendido y devuelto por separado (0.18.21): la devolución ya resta del total, pero
    // se dice, para que «Ventas $70.000 · Devoluciones −$35.000» se entienda
    double sold = 0.0, returned = 0.0;
    final byMethod = <String, double>{};
    final invoices = <String>{};

    for (final s in sales) {
      totalAmount += s.totalAmount;
      if (s.isReturn) {
        returned -= s.totalAmount;
      } else {
        sold += s.totalAmount;
        invoices.add(s.invoiceNumber ?? s.id);
      }
      netProfit += s.netProfit;
      totalUnits += s.quantity;
      for (final e in PaymentMethod.amounts(s.paymentMethod, s.totalAmount, s.paymentSplit).entries) {
        byMethod[e.key] = (byMethod[e.key] ?? 0) + e.value;
      }
    }

    // Abonos de fiados y propinas del periodo, aparte: no son ventas de hoy (0.18.21)
    final db = await _dbProvider.database;
    final range = [from.toIso8601String(), to.toIso8601String()];
    final paymentsByMethod = <String, double>{};
    for (final p in await paymentsBy(db, 'business_id = ? AND date >= ? AND date < ?${BranchRepository.scope()}',
        [businessId, ...range, ...BranchRepository.scopeArgs()])) {
      paymentsByMethod[p.method] = (paymentsByMethod[p.method] ?? 0) + p.amount;
    }
    final tipsByMethod = await tipsBy(db, 'business_id = ? AND updated_at >= ? AND updated_at < ?${BranchRepository.scope()}',
        [businessId, ...range, ...BranchRepository.scopeArgs()]);

    return {
      'count': invoices.length,
      'totalAmount': totalAmount,
      'sold': sold,
      'returned': returned,
      'paymentsByMethod': paymentsByMethod,
      'tipsByMethod': tipsByMethod,
      'netProfit': netProfit,
      'totalUnits': totalUnits,
      'byMethod': byMethod,
      'byEfectivo': byMethod[PaymentMethod.cash] ?? 0.0,
      'byTransferencia': byMethod[PaymentMethod.transfer] ?? 0.0,
      'byFiado': byMethod[PaymentMethod.credit] ?? 0.0,
    };
  }

  /// Anula una venta SIN borrarla: queda en Ventas como «Anulada» (con el motivo y
  /// quién la anuló) y deja de contar en totales, caja, reportes y fiados.
  /// Anula todas las líneas de la misma venta (mismo número) y devuelve su stock.
  /// Si ya estaba anulada no hace nada.
  ///
  /// [onlyThisLine] (0.14.0): anula solo esa línea (por ejemplo, un servicio cobrado por
  /// error) y deja cobrado lo demás de la venta, incluida la propina.
  /// Con [waitForCloud] en false no espera a que suba (queda anotado): lo usa «Anular
  /// cobro», que anula varias ventas y después devuelve el trabajo al tablero (0.18.30)
  /// [onHandBack] recibe lo que hay que entregarle al cliente si ya había abonado (0.18.38)
  Future<void> voidSale(Sale sale, {String? reason, bool onlyThisLine = false, String? voidAuthRequestId, bool waitForCloud = true, void Function(double amount)? onHandBack}) async {
    // Una devolución sola no: no se sabe si volvió al inventario (0.16.6)
    if (sale.isReturn) throw StateError('Una devolución se anula junto con su venta.');
    final db = await _dbProvider.database;
    final user = AuthRepository.instance.currentUser;
    final by = (user?.name ?? '').trim().isNotEmpty ? user!.name!.trim() : (user?.email.split('@').first ?? 'Alguien');
    final cleanReason = (reason ?? '').trim().isEmpty ? null : reason!.trim();
    final now = appNow().toIso8601String();

    final invoice = onlyThisLine || (sale.invoiceNumber ?? '').isEmpty ? null : sale.invoiceNumber;
    final stock = <String, int>{};
    final variants = <String, int>{};
    final debts = <String, double>{};
    var handBack = 0.0;
    var lines = <Sale>[];
    final businessOf = <String, String>{};

    final missing = <String>{};
    String? voidBranch;
    final branchBack = <String, int>{};
    await db.transaction((txn) async {
      // Se leen dentro de la transacción (0.16.6): dos toques casi a la vez no anulan
      // dos veces lo mismo ni reponen el stock dos veces
      final rows = await txn.query(
        'sales',
        // Una sola línea (o venta sin comprobante): con sus devoluciones (0.16.6)
        where: invoice == null
            ? '(id = ? OR return_of = ?) AND business_id = ? AND voided_at IS NULL'
            : 'invoice_number = ? AND business_id = ? AND voided_at IS NULL',
        whereArgs: invoice == null ? [sale.id, sale.id, sale.businessId] : [invoice, sale.businessId],
      );
      if (rows.isEmpty) return;
      // Con un cambio vigente no se anula la vieja (0.18.29): la caja de hoy esperaría una
      // plata que entró otro día. Se anula o se devuelve la que se llevó
      if (await _liveExchange(txn, sale) != null) {
        throw StateError('Esta venta tiene un cambio. Para devolver la plata, hazlo desde la que se llevó.');
      }
      lines = [for (final r in rows) saleFromRow(r)];

      // Se suma todo el comprobante antes de tocar nada (0.16.6, hallazgo 63): una
      // devolución ya hecha comparte el comprobante y resta. Así el stock y la deuda
      // cambian una sola vez y no dependen del orden de las filas (con el tope de deuda
      // en 0, anular la venta antes que su devolución dejaba al cliente debiendo).
      // Sede de la venta (0.18.0): en una sede extra el stock vuelve a esa sede
      voidBranch = lines.firstOrNull?.branchId;
      if (voidBranch != null) {
        for (final line in lines) {
          if (line.productId.isEmpty || line.quantity == 0) continue;
          await BranchRepository.addStock(txn,
              businessId: line.businessId, branchId: voidBranch!, productId: line.productId, variantId: line.variantId, delta: line.quantity);
          final key = '${line.productId}|${line.variantId ?? ''}';
          branchBack[key] = (branchBack[key] ?? 0) + line.quantity;
        }
      }
      for (final line in lines) {
        if (line.productId.isNotEmpty && voidBranch == null) {
          stock[line.productId] = (stock[line.productId] ?? 0) + line.quantity;
          if (line.variantId != null) variants[line.variantId!] = (variants[line.variantId!] ?? 0) + line.quantity;
        }
      }
      businessOf.addAll({for (final l in lines) l.productId: l.businessId});

      for (final e in stock.entries) {
        final rows = await txn.rawUpdate(
          'UPDATE products SET stock = stock + ? WHERE id = ? AND business_id = ?',
          [e.value, e.key, businessOf[e.key]],
        );
        // Producto que ya no está en este equipo: tampoco se ajusta en la nube (como antes)
        if (rows == 0) missing.add(e.key);
        if (rows == 0 || e.value == 0) continue;
        final p = await txn.query('products', columns: ['stock'], where: 'id = ?', whereArgs: [e.key], limit: 1);
        // Un solo movimiento claro: «Venta anulada #A1: vuelven 2»
        await txn.insert('stock_movements', {
          'id': const Uuid().v4(),
          'business_id': businessOf[e.key],
          'product_id': e.key,
          'type': 'AJUSTE',
          'quantity': e.value,
          'resulting_stock': p.first['stock'] as int,
          'reason': 'Venta anulada${invoice == null ? '' : ' $invoice'}: '
              '${e.value > 0 ? 'vuelven ${e.value}' : 'salen ${-e.value}'}${cleanReason == null ? '' : ' ($cleanReason)'}',
          'date': now,
        });
      }
      for (final e in variants.entries) {
        if (e.value == 0) continue;
        await txn.rawUpdate('UPDATE product_variants SET stock = stock + ?, updated_at = ? WHERE id = ?', [e.value, now, e.key]);
      }

      // Fiado: la deuda baja lo que se había fiado, neto de lo ya devuelto
      final owed = <String, double>{};
      for (final line in lines) {
        // También la parte fiada de un pago mixto (0.16.8)
        final credit = PaymentMethod.creditPart(line.paymentMethod, line.totalAmount, line.paymentSplit);
        if (credit != 0 && line.customerName != null) {
          final key = line.customerName!.toLowerCase();
          owed[key] = (owed[key] ?? 0) + credit;
        }
      }
      for (final e in owed.entries) {
        final c = await txn.query(
          'customers',
          where: 'business_id = ? AND LOWER(name) = ?',
          whereArgs: [sale.businessId, e.key],
          limit: 1,
        );
        if (c.isEmpty || e.value == 0) continue;
        final id = c.first['id'] as String;
        handBack += _overpaid(c.first, e.value);
        await txn.rawUpdate('UPDATE customers SET debt_balance = MAX(0, debt_balance - ?) WHERE id = ?', [e.value, id]);
        await BranchDebts.add(txn, businessId: sale.businessId, customerId: id, branchId: voidBranch, delta: -e.value);
        debts[id] = (debts[id] ?? 0) + e.value;
      }

      for (final line in lines) {
        await txn.update(
          'sales',
          {'voided_at': now, 'void_reason': cleanReason, 'voided_by': by, 'is_synced': 0},
          where: 'id = ?',
          whereArgs: [line.id],
        );
      }
    });

    if (lines.isEmpty) return;
    if (handBack > 0) onHandBack?.call(handBack);
    // En la nube la venta queda marcada como anulada (no se borra). Todos los pasos se
    // anotan de una: si se esperara a que suba uno para anotar el siguiente, al cerrar la
    // app a mitad faltarían el inventario o la deuda (0.18.30)
    final cloud = SupabaseService.instance;
    final updated = await db.query('sales', where: 'id IN (${List.filled(lines.length, '?').join(',')})', whereArgs: [for (final l in lines) l.id]);
    final uploads = Future.wait([
      for (final r in updated)
        cloud.insertSaleToCloud({
          ...saleFromRow(r).toMap(),
          'notes': r['notes'],
          'customer_id': r['customer_id'],
          if (voidAuthRequestId != null) 'void_auth_request_id': voidAuthRequestId,
        }),
      for (final e in stock.entries)
        if (e.value != 0 && !missing.contains(e.key)) cloud.adjustProductStockInCloud(e.key, e.value),
      for (final e in variants.entries)
        if (e.value != 0) cloud.adjustVariantStockInCloud(e.key, e.value),
      for (final e in branchBack.entries)
        if (e.value != 0)
          if (e.key.split('|') case [final product, final variant])
            cloud.adjustBranchStockInCloud(voidBranch!, product, variant.isEmpty ? null : variant, e.value),
      for (final e in debts.entries) cloud.adjustCustomerDebtInCloud(e.key, -e.value, branchId: voidBranch),
    ]);
    DataEvents.instance.salesChanged();
    for (final line in lines) {
      // Un servicio anulado no deja comisión (si ya se pagó, queda un ajuste)
      if (line.serviceId != null) await CommissionsRepository.instance.onSaleCancelled(line.id);
    }
    final total = lines.fold<double>(0, (s, l) => s + l.totalAmount);
    final what = lines.length == 1 ? '${lines.first.quantity} × ${lines.first.productName}' : '${lines.length} ${lines.every((l) => l.workOrderId != null && l.isService) ? 'servicios' : 'productos'}';
    ActivityRepository.instance.log(
      businessId: sale.businessId,
      action: ActivityAction.saleCancel,
      summary: 'Anuló la venta de $what por ${CurrencyFormatter.format(total)}${cleanReason == null ? '' : ' ($cleanReason)'}',
      data: {'sale_id': sale.id, 'invoice': invoice, 'total': total},
    );

    waitForCloud ? await uploads : unawaited(uploads);
  }
}
