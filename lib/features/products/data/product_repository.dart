import 'package:flutter/foundation.dart' show debugPrint;
import '../presentation/category_icons.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import '../../../core/database/app_database.dart';
import '../../business/data/branch_repository.dart';
import '../../../core/utils/image_helper.dart';
import '../../../core/services/data_events.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../team/data/activity_repository.dart';
import '../models/category.dart';
import '../models/product.dart';
import '../models/product_variant.dart';
import '../../../core/utils/business_clock.dart';
import 'lots_repository.dart';
import 'stock_alerts.dart';

class ProductRepository {
  static final ProductRepository instance = ProductRepository();
  final AppDatabase _dbProvider = AppDatabase.instance;

  /// Obtiene todos los productos activos de la empresa especificada
  Future<List<Product>> getAllProducts(String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'products',
      columns: StockAlerts.productColumns,
      where: 'business_id = ? AND is_active = 1',
      whereArgs: [businessId],
      orderBy: 'name ASC',
    );
    final products = maps.map((map) => Product.fromMap(map)).toList();
    if (BranchRepository.active == null) return products;
    // Sede extra (0.18.0): el stock de esa sede; las variantes hacen falta para sumarlo
    final variants = await _variantsFor(products.where((p) => p.hasVariants).map((p) => p.id).toList());
    return BranchRepository.withBranchStock(
      [for (final p in products) p.hasVariants ? p.copyWith(variants: variants[p.id] ?? const []) : p],
      BranchRepository.active,
    );
  }

  /// Solo para mirar (0.18.14): con «Todas las sedes», el stock sumado de todas; si no,
  /// el de la sede elegida. Nunca para escribir: un conteo o una entrada guardaría la
  /// suma en una sola sede. La lista de Productos y su resumen usan esta.
  Future<List<Product>> productsForView(String businessId, {String query = '', String? category}) async {
    final here = await _search(query, category: category, businessId: businessId, branchId: null);
    if (!(BranchRepository.instance.viewAll.value && BranchRepository.instance.hasBranches)) {
      return BranchRepository.withBranchStock(here, BranchRepository.active);
    }
    return BranchRepository.withAllBranchStock(here);
  }

  /// Búsqueda predictiva aislada por empresa (con soporte de variantes)
  Future<List<Product>> searchProducts(
    String query, {
    String? category,
    required String businessId,
  }) =>
      _search(query, category: category, businessId: businessId, branchId: BranchRepository.active);

  /// Los productos con el stock de una sede cualquiera (null = Principal), no solo de
  /// la elegida: traslados entre sedes (0.18.5)
  Future<List<Product>> productsAt(String businessId, String? branchId) =>
      _search('', businessId: businessId, branchId: branchId);

  Future<List<Product>> _search(
    String query, {
    String? category,
    required String businessId,
    required String? branchId,
  }) async {
    final db = await _dbProvider.database;
    String whereClause = 'business_id = ? AND is_active = 1';
    List<dynamic> whereArgs = [businessId];

    if (query.isNotEmpty) {
      whereClause += ' AND (name LIKE ? OR code LIKE ?)';
      whereArgs.addAll(['%$query%', '%$query%']);
    }

    if (category != null && category.isNotEmpty && category != 'Todos') {
      whereClause += ' AND category = ?';
      whereArgs.add(category);
    }

    final List<Map<String, dynamic>> maps = await db.query(
      'products',
      columns: StockAlerts.productColumns,
      where: whereClause,
      whereArgs: whereArgs,
      orderBy: 'name ASC',
    );

    final products = maps.map(Product.fromMap).toList();
    final variantsByProduct = await _variantsFor(
      products.where((p) => p.hasVariants).map((p) => p.id).toList(),
    );
    return BranchRepository.withBranchStock([
      for (final p in products)
        p.hasVariants ? p.copyWith(variants: variantsByProduct[p.id] ?? const []) : p,
    ], branchId);
  }

  /// Variantes de varios productos en una sola consulta (evita una consulta por producto)
  Future<Map<String, List<ProductVariant>>> _variantsFor(List<String> productIds) async {
    if (productIds.isEmpty) return {};
    final db = await _dbProvider.database;
    final byProduct = <String, List<ProductVariant>>{};
    // SQLite limita la cantidad de parámetros por consulta; se consulta por lotes
    const batchSize = 500;
    for (var i = 0; i < productIds.length; i += batchSize) {
      final batch = productIds.sublist(i, (i + batchSize).clamp(0, productIds.length));
      final rows = await db.query(
        'product_variants',
        where: 'product_id IN (${List.filled(batch.length, '?').join(', ')})',
        whereArgs: batch,
        orderBy: ProductVariant.orderBy,
      );
      for (final row in rows) {
        final variant = ProductVariant.fromMap(row);
        byProduct.putIfAbsent(variant.productId, () => []).add(variant);
      }
    }
    return byProduct;
  }

  /// Obtener variantes asociadas a un producto
  Future<List<ProductVariant>> getVariantsForProduct(String productId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'product_variants',
      where: 'product_id = ?',
      whereArgs: [productId],
      orderBy: ProductVariant.orderBy,
    );
    return maps.map((m) => ProductVariant.fromMap(m)).toList();
  }

  /// Guardar o reemplazar lista de variantes de un producto
  Future<void> saveVariants(String productId, String businessId, List<ProductVariant> variants) async {
    final db = await _dbProvider.database;
    await db.transaction((txn) async {
      await txn.delete('product_variants', where: 'product_id = ?', whereArgs: [productId]);
      for (final v in variants) {
        await txn.insert('product_variants', v.toMap());
      }
    });
  }

  /// Obtener producto por ID dentro de la empresa (con variantes cargadas si existen)
  Future<Product?> getProductById(String id, String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'products',
      columns: StockAlerts.productColumns,
      where: 'id = ? AND business_id = ? AND is_active = 1',
      whereArgs: [id, businessId],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    var product = Product.fromMap(maps.first);
    if (product.hasVariants) {
      final variants = await getVariantsForProduct(product.id);
      product = product.copyWith(variants: variants);
    }
    return (await BranchRepository.withBranchStock([product], BranchRepository.active)).first;
  }

  /// El producto con el stock de la sede Principal (lo de siempre), aunque haya otra
  /// sede elegida: para escribir sin pisar el stock de la Principal
  Future<Product?> getMainProductById(String id, String businessId) async {
    final db = await _dbProvider.database;
    final maps = await db.query('products', columns: StockAlerts.productColumns, where: 'id = ? AND business_id = ?', whereArgs: [id, businessId], limit: 1);
    if (maps.isEmpty) return null;
    final product = Product.fromMap(maps.first);
    return product.hasVariants ? product.copyWith(variants: await getVariantsForProduct(product.id)) : product;
  }

  /// Buscar por código de barras / QR dentro de la empresa (busca en producto y en códigos de variante)
  Future<Product?> getProductByCode(String code, String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'products',
      columns: StockAlerts.productColumns,
      where: 'code = ? AND business_id = ? AND is_active = 1',
      whereArgs: [code, businessId],
      limit: 1,
    );
    if (maps.isNotEmpty) {
      var product = Product.fromMap(maps.first);
      if (product.hasVariants) {
        final variants = await getVariantsForProduct(product.id);
        product = product.copyWith(variants: variants);
      }
      return (await BranchRepository.withBranchStock([product], BranchRepository.active)).first;
    }

    // Código del paquete (0.18.37)
    final pack = await db.query(
      'products',
      columns: ['id'],
      where: 'pack_code = ? AND business_id = ? AND is_active = 1',
      whereArgs: [code, businessId],
      limit: 1,
    );
    if (pack.isNotEmpty) return getProductById(pack.first['id'] as String, businessId);

    // Si no coincide con código de producto, buscar en códigos de variantes
    final List<Map<String, dynamic>> variantMaps = await db.query(
      'product_variants',
      where: 'sku_or_barcode = ? AND business_id = ?',
      whereArgs: [code, businessId],
      limit: 1,
    );
    if (variantMaps.isNotEmpty) {
      final parentId = variantMaps.first['product_id'] as String;
      return getProductById(parentId, businessId);
    }

    return null;
  }

  /// Insertar nuevo producto asignado a su empresa (con sus variantes si aplica)
  Future<void> insertProduct(Product product) async {
    final db = await _dbProvider.database;
    final branch = BranchRepository.active;
    if (branch != null) {
      final initial = product;
      product = product.copyWith(stock: 0, variants: [for (final v in product.variants) v.copyWith(stock: 0)]);
      await _insertMain(db, product);
      await _setBranchStockFrom(initial, branch, 'Inventario inicial de creación');
      return;
    }
    await _insertMain(db, product);
  }

  Future<void> _insertMain(Database db, Product product) async {
    await db.transaction((txn) async {
      await txn.insert(
        'products',
        product.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      if (product.hasVariants && product.variants.isNotEmpty) {
        for (final v in product.variants) {
          await txn.insert('product_variants', v.toMap());
        }
      }

      // Registrar movimiento inicial de stock en la empresa
      if (product.stock > 0) {
        await txn.insert('stock_movements', {
          'id': const Uuid().v4(),
          'business_id': product.businessId,
          'product_id': product.id,
          'type': 'ENTRADA_COMPRA',
          'quantity': product.stock,
          'resulting_stock': product.stock,
          'reason': 'Inventario inicial de creación',
          'date': appNow().toIso8601String(),
        });
      }
    });

    // Sincronizar en tiempo real a Supabase (el producto primero: las variantes lo referencian)
    SupabaseService.instance.upsertProductToCloud(product.toMap());
    if (product.hasVariants && product.variants.isNotEmpty) {
      SupabaseService.instance.replaceVariantsInCloud(
        product.id,
        product.businessId,
        [for (final v in product.variants) v.toMap()],
      );
    }
    ActivityRepository.instance.log(
      businessId: product.businessId,
      action: ActivityAction.productCreate,
      summary: 'Creó ${product.name}: ${CurrencyFormatter.format(product.salePrice)}, ${product.stock} en stock',
      data: {'product_id': product.id},
    );
    DataEvents.instance.productsChanged();
  }

  /// Actualizar producto (y sincronizar variantes)
  Future<void> updateProduct(Product product) async {
    final db = await _dbProvider.database;
    final branch = BranchRepository.active;
    if (branch != null) {
      // El formulario trae el stock y el mínimo de la sede: a la Principal se le dejan los suyos
      final main = await getMainProductById(product.id, product.businessId);
      if (main != null) {
        final branchMin = product.minStock;
        product = product.copyWith(
          stock: main.stock,
          minStock: main.minStock,
          variants: [
            for (final v in product.variants)
              v.copyWith(stock: main.variants.where((m) => m.id == v.id).firstOrNull?.stock ?? 0),
          ],
        );
        await BranchRepository.setStockMin(db, businessId: product.businessId, branchId: branch, productId: product.id, minStock: branchMin);
      }
    }
    final previous = await db.query(
      'products',
      columns: ['stock', 'sale_price', 'purchase_price'],
      where: 'id = ?',
      whereArgs: [product.id],
    );
    final previousStock = previous.isNotEmpty ? previous.first['stock'] as int : null;
    final previousPrice = previous.isNotEmpty ? (previous.first['sale_price'] as num?)?.toDouble() : null;
    final previousCost = previous.isNotEmpty ? (previous.first['purchase_price'] as num?)?.toDouble() : null;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        product.toMap(),
        where: 'id = ? AND business_id = ?',
        whereArgs: [product.id, product.businessId],
      );

      // Sin variantes se borran las que tuviera: si no, reaparecerían al volver a activarlas
      await txn.delete('product_variants', where: 'product_id = ?', whereArgs: [product.id]);
      if (product.hasVariants) {
        for (final v in product.variants) {
          await txn.insert('product_variants', v.toMap());
        }
      }
    });

    // Sincronizar a Supabase. Editar el producto no envía el stock; si el usuario lo
    // cambió en el formulario, se fija aparte como un ajuste manual.
    SupabaseService.instance.upsertProductToCloud(product.toMap());
    SupabaseService.instance.replaceVariantsInCloud(
      product.id,
      product.businessId,
      product.hasVariants ? [for (final v in product.variants) v.toMap()] : const [],
    );
    if (previousStock != null && previousStock != product.stock) {
      SupabaseService.instance.updateProductStockInCloud(product.id, product.stock);
    }

    // Registro: el cambio de precio se anota aparte porque es lo que más interesa al dueño
    final changes = <String>[
      if (previousPrice != null && previousPrice != product.salePrice)
        'precio ${CurrencyFormatter.format(previousPrice)} → ${CurrencyFormatter.format(product.salePrice)}',
      if (previousCost != null && previousCost != product.purchasePrice)
        'costo ${CurrencyFormatter.format(previousCost)} → ${CurrencyFormatter.format(product.purchasePrice)}',
      if (previousStock != null && previousStock != product.stock) 'stock $previousStock → ${product.stock}',
    ];
    final priceChanged = previousPrice != null && previousPrice != product.salePrice;
    ActivityRepository.instance.log(
      businessId: product.businessId,
      action: priceChanged ? ActivityAction.priceChange : ActivityAction.productUpdate,
      summary: changes.isEmpty ? 'Editó ${product.name}' : 'Cambió ${product.name}: ${changes.join(', ')}',
      data: {'product_id': product.id},
    );
    DataEvents.instance.productsChanged();
  }

  /// Eliminar producto
  Future<void> deleteProduct(String id, String businessId) async {
    final db = await _dbProvider.database;
    final product = await getProductById(id, businessId);
    if (product != null) {
      if (product.photoPath != null) {
        await ImageHelper.deleteImage(product.photoPath);
      }
      await db.update(
        'products',
        {
          'is_active': 0,
          'updated_at': appNow().toIso8601String(),
        },
        where: 'id = ? AND business_id = ?',
        whereArgs: [id, businessId],
      );

      // Eliminar también de Supabase en tiempo real
      await SupabaseService.instance.deleteProductFromCloud(id, businessId: businessId);
      ActivityRepository.instance.log(
        businessId: businessId,
        action: ActivityAction.productDelete,
        summary: 'Eliminó ${product.name} (tenía ${product.stock} en stock)',
        data: {'product_id': id},
      );
      DataEvents.instance.productsChanged();
    }
  }

  /// Sede extra (0.18.0): fija el stock de [product] (y sus variantes) en [branchId],
  /// con el movimiento en el historial, la nube y la actividad. La Principal no se toca.
  Future<void> _setBranchStockFrom(Product product, String branchId, String reason, {Product? before}) async {
    final db = await _dbProvider.database;
    final withVariants = product.hasVariants && product.variants.isNotEmpty;
    final total = withVariants ? product.variants.fold<int>(0, (s, v) => s + v.stock) : product.stock;
    final diff = total - (before?.stock ?? 0);
    final now = appNow().toIso8601String();
    await db.transaction((txn) async {
      if (withVariants) {
        for (final v in product.variants) {
          await BranchRepository.setStock(txn,
              businessId: product.businessId, branchId: branchId, productId: product.id, variantId: v.id, stock: v.stock);
        }
      } else {
        await BranchRepository.setStock(txn, businessId: product.businessId, branchId: branchId, productId: product.id, stock: product.stock);
      }
      if (diff != 0) {
        await txn.insert('stock_movements', {
          'id': const Uuid().v4(),
          'business_id': product.businessId,
          'product_id': product.id,
          'type': diff >= 0 ? 'AJUSTE' : 'MERMA',
          'quantity': diff.abs(),
          'resulting_stock': total,
          'reason': reason,
          'date': now,
          'branch_id': branchId,
        });
      }
    });
    if (withVariants) {
      for (final v in product.variants) {
        SupabaseService.instance.setBranchStockInCloud(branchId, product.id, v.id, v.stock);
      }
    } else {
      SupabaseService.instance.setBranchStockInCloud(branchId, product.id, null, product.stock);
    }
    if (diff != 0) {
      final why = reason.trim().isEmpty ? '' : ' · ${reason.trim()}';
      final where = BranchRepository.instance.nameOf(branchId);
      ActivityRepository.instance.log(
        businessId: product.businessId,
        action: diff < 0 ? ActivityAction.shrinkage : ActivityAction.stockAdjust,
        summary: '${diff < 0 ? 'Dio de baja ${diff.abs()}' : 'Agregó $diff'} × ${product.name} en $where (queda $total)$why',
        data: {'product_id': product.id, 'diff': diff, 'branch_id': branchId},
      );
    }
    DataEvents.instance.productsChanged();
  }

  /// Ajustar stock directamente con auditoría
  Future<void> adjustStock(String productId, String businessId, int newStock, String reason) async {
    final db = await _dbProvider.database;
    final product = await getProductById(productId, businessId);
    if (product == null) return;
    final branch = BranchRepository.active;
    if (branch != null) {
      await _setBranchStockFrom(product.copyWith(stock: newStock), branch, reason, before: product);
      return;
    }

    final diff = newStock - product.stock;
    final type = diff >= 0 ? 'AJUSTE' : 'MERMA';

    await db.transaction((txn) async {
      await txn.update(
        'products',
        {
          'stock': newStock,
          'updated_at': appNow().toIso8601String(),
        },
        where: 'id = ? AND business_id = ?',
        whereArgs: [productId, businessId],
      );

      await txn.insert('stock_movements', {
        'id': const Uuid().v4(),
        'business_id': businessId,
        'product_id': productId,
        'type': type,
        'quantity': diff.abs(),
        'resulting_stock': newStock,
        'reason': reason,
        'date': appNow().toIso8601String(),
      });
    });

    // Actualizar stock en Supabase en tiempo real
    SupabaseService.instance.updateProductStockInCloud(productId, newStock);
    final why = reason.trim().isEmpty ? '' : ' · ${reason.trim()}';
    ActivityRepository.instance.log(
      businessId: businessId,
      action: diff < 0 ? ActivityAction.shrinkage : ActivityAction.stockAdjust,
      summary: diff < 0
          ? 'Dio de baja ${diff.abs()} × ${product.name} (queda $newStock)$why'
          : 'Agregó $diff × ${product.name} al stock (queda $newStock)$why',
      data: {'product_id': productId, 'diff': diff},
    );
    DataEvents.instance.productsChanged();
  }

  /// «Abrí otro» o «Abrí un paquete» de un insumo (0.18.37): resta [units] de la sede
  /// elegida y queda como INSUMO en el historial (no es merma ni venta). Devuelve lo que
  /// queda, o null si no alcanza: nunca se abre lo que no hay.
  Future<int?> openSupply(String productId, String businessId, int units, {String? variantId}) async {
    if (units <= 0) return null;
    final db = await _dbProvider.database;
    final product = await getProductById(productId, businessId);
    if (product == null || !product.isSupply) return null;
    final variant = product.hasVariants ? product.variants.where((v) => v.id == variantId).firstOrNull : null;
    if (product.hasVariants && variant == null) return null;
    final branch = BranchRepository.active;
    final now = appNow().toIso8601String();
    final left = await db.transaction<int?>((txn) async {
      if (branch == null) {
        // La condición va en la misma escritura: dos toques seguidos no dejan negativos
        if (variant != null) {
          final n = await txn.rawUpdate('UPDATE product_variants SET stock = stock - ? WHERE id = ? AND stock >= ?', [units, variant.id, units]);
          if (n == 0) return null;
        }
        final n = await txn.rawUpdate(
            'UPDATE products SET stock = stock - ?, updated_at = ? WHERE id = ? AND business_id = ? AND stock >= ?',
            [units, now, productId, businessId, units]);
        if (n == 0) return null;
      } else {
        final rows = await txn.query('branch_stock',
            columns: ['stock'],
            where: 'branch_id = ? AND product_id = ? AND variant_key = ?',
            whereArgs: [branch, productId, variant?.id ?? ''],
            limit: 1);
        if (((rows.firstOrNull?['stock'] as num?) ?? 0) < units) return null;
        await BranchRepository.addStock(txn,
            businessId: businessId, branchId: branch, productId: productId, variantId: variant?.id, delta: -units);
      }
      final rows = branch == null
          ? await txn.query('products', columns: ['stock'], where: 'id = ?', whereArgs: [productId])
          : await txn.rawQuery(
              "SELECT COALESCE(SUM(stock), 0) AS stock FROM branch_stock WHERE branch_id = ? AND product_id = ? AND ${variant == null ? "variant_key = ''" : "variant_key <> ''"}",
              [branch, productId]);
      final rest = (rows.first['stock'] as num).toInt();
      await txn.insert('stock_movements', {
        'id': const Uuid().v4(),
        'business_id': businessId,
        'product_id': productId,
        'type': 'INSUMO',
        'quantity': units,
        'unit_cost': product.purchasePrice,
        'resulting_stock': rest,
        'reason': variant == null ? 'Se abrió para usar' : 'Se abrió para usar (${variant.label})',
        'date': now,
        'branch_id': branch,
      });
      return rest;
    });
    if (left == null) return null;
    if (branch != null) {
      SupabaseService.instance.adjustBranchStockInCloud(branch, productId, variant?.id, -units);
    } else {
      if (variant != null) SupabaseService.instance.adjustVariantStockInCloud(variant.id, -units);
      SupabaseService.instance.adjustProductStockInCloud(productId, -units);
    }
    final where = branch == null ? '' : ' en ${BranchRepository.instance.nameOf(branch)}';
    ActivityRepository.instance.log(
      businessId: businessId,
      action: ActivityAction.stockAdjust,
      summary: 'Abrió $units × ${product.name}${variant == null ? '' : ' (${variant.label})'}$where para usar (queda $left)',
      data: {'product_id': productId, 'diff': -units, if (branch != null) 'branch_id': branch},
    );
    if (product.tracksExpiry) await LotsRepository.instance.reconcile(businessId);
    DataEvents.instance.productsChanged();
    return left;
  }

  /// El problema con los códigos de [product], o null (0.18.37): ni su código ni el del
  /// paquete pueden estar en otro producto, paquete o variante, ni ser el mismo entre sí
  Future<String?> codeProblem(Product product) async {
    final own = product.code.trim(), pack = product.packCode?.trim() ?? '';
    if (pack.isNotEmpty && pack == own) return 'El paquete no puede tener el mismo código de la unidad.';
    final other = own.isEmpty ? null : await getProductByCode(own, product.businessId);
    if (other != null && other.id != product.id) return 'Ese código ya lo tiene «${other.name}». Usa otro o genera uno nuevo.';
    if (pack.isEmpty) return null;
    final db = await _dbProvider.database;
    // La búsqueda de siempre mira primero la unidad: aquí interesa cualquiera que no sea este
    final taken = await getProductByCode(pack, product.businessId) ??
        await db.query('products', where: 'pack_code = ? AND business_id = ? AND is_active = 1 AND id <> ?', whereArgs: [
          pack,
          product.businessId,
          product.id,
        ]).then((r) => r.isEmpty ? null : Product.fromMap(r.first));
    return taken == null || taken.id == product.id ? null : 'El código del paquete ya lo tiene «${taken.name}».';
  }

  /// Ajuste manual de un producto con tallas y colores: fija la cantidad de cada
  /// variante y el total del producto queda como la suma de todas.
  Future<void> adjustVariantStocks(Product product, Map<String, int> newStockByVariant, String reason) async {
    final db = await _dbProvider.database;
    final branch = BranchRepository.active;
    if (branch != null) {
      final current = await getProductById(product.id, product.businessId) ?? product;
      final updated = current.copyWith(variants: [
        for (final v in current.variants) v.copyWith(stock: newStockByVariant[v.id] ?? v.stock),
      ]);
      await _setBranchStockFrom(updated, branch, reason, before: current);
      return;
    }
    final variants = await getVariantsForProduct(product.id);
    if (variants.isEmpty) return;
    final now = appNow().toIso8601String();
    final updated = [
      for (final v in variants) v.copyWith(stock: newStockByVariant[v.id] ?? v.stock),
    ];
    final newTotal = updated.fold<int>(0, (s, v) => s + v.stock);
    final changed = <String>[
      for (var i = 0; i < variants.length; i++)
        if (variants[i].stock != updated[i].stock) '${variants[i].label}: ${variants[i].stock} → ${updated[i].stock}',
    ];
    if (changed.isEmpty && newTotal == product.stock) return;
    final diff = newTotal - product.stock;

    await db.transaction((txn) async {
      for (final v in updated) {
        await txn.update('product_variants', {'stock': v.stock},
            where: 'id = ? AND product_id = ?', whereArgs: [v.id, product.id]);
      }
      await txn.update('products', {'stock': newTotal, 'updated_at': now},
          where: 'id = ? AND business_id = ?', whereArgs: [product.id, product.businessId]);
      await txn.insert('stock_movements', {
        'id': const Uuid().v4(),
        'business_id': product.businessId,
        'product_id': product.id,
        'type': diff >= 0 ? 'AJUSTE' : 'MERMA',
        'quantity': diff.abs(),
        'resulting_stock': newTotal,
        'reason': changed.isEmpty ? reason : '$reason (${changed.join(', ')})',
        'date': now,
      });
    });

    SupabaseService.instance.replaceVariantsInCloud(
      product.id,
      product.businessId,
      [for (final v in updated) v.toMap()],
    );
    SupabaseService.instance.updateProductStockInCloud(product.id, newTotal);
    final why = reason.trim().isEmpty ? '' : ' · ${reason.trim()}';
    ActivityRepository.instance.log(
      businessId: product.businessId,
      action: diff < 0 ? ActivityAction.shrinkage : ActivityAction.stockAdjust,
      summary: 'Ajustó ${product.name}: ${changed.join(', ')} (queda $newTotal)$why',
      data: {'product_id': product.id, 'diff': diff},
    );
    DataEvents.instance.productsChanged();
  }

  /// Obtener categorías de la empresa
  Future<List<Category>> getCategories(String businessId) async {
    final db = await _dbProvider.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'categories',
      where: 'business_id = ?',
      whereArgs: [businessId],
      orderBy: 'name ASC',
    );
    final list = maps.map((map) => Category.fromMap(map)).toList();
    // Las de antes de la 0.16.8 reciben su ícono sugerido una vez (si alguno coincide)
    for (var i = 0; i < list.length; i++) {
      final c = list[i];
      if ((c.icon ?? '').isNotEmpty) continue;
      final suggested = CategoryIcon.suggest(c.name);
      if (suggested == null) continue;
      list[i] = Category(id: c.id, businessId: c.businessId, name: c.name, colorHex: c.colorHex, icon: suggested, stockAlert: c.stockAlert);
      await db.update('categories', {'icon': suggested}, where: 'id = ?', whereArgs: [c.id]);
      SupabaseService.instance.upsertCategoryToCloud(list[i].toMap());
    }
    return list;
  }

  /// Cambia el ícono de una categoría (0.16.8, #28)
  Future<void> setCategoryIcon(Category category, String icon) async {
    final db = await _dbProvider.database;
    await db.update('categories', {'icon': icon}, where: 'id = ? AND business_id = ?', whereArgs: [category.id, category.businessId]);
    SupabaseService.instance.upsertCategoryToCloud(
        Category(id: category.id, businessId: category.businessId, name: category.name, colorHex: category.colorHex, icon: icon, stockAlert: category.stockAlert)
            .toMap());
    DataEvents.instance.productsChanged();
  }

  /// «Avisar cuando quede poco» de toda una categoría (0.18.12)
  Future<void> setCategoryStockAlert(Category category, bool on) async {
    final db = await _dbProvider.database;
    await db.update('categories', {'stock_alert': on ? 1 : 0},
        where: 'id = ? AND business_id = ?', whereArgs: [category.id, category.businessId]);
    SupabaseService.instance.upsertCategoryToCloud(Category(
      id: category.id,
      businessId: category.businessId,
      name: category.name,
      colorHex: category.colorHex,
      icon: category.icon,
      stockAlert: on,
    ).toMap());
    DataEvents.instance.productsChanged();
  }

  /// «Avisar cuando quede poco» de un producto (0.18.12). «No lo voy a reponer» lo apaga
  Future<void> setProductStockAlert(String productId, String businessId, bool on) async {
    final db = await _dbProvider.database;
    final now = appNow().toIso8601String();
    await db.update('products', {'stock_alert': on ? 1 : 0, 'updated_at': now, 'is_synced': 0},
        where: 'id = ? AND business_id = ?', whereArgs: [productId, businessId]);
    final rows = await db.query('products', where: 'id = ?', whereArgs: [productId], limit: 1);
    if (rows.isNotEmpty) SupabaseService.instance.upsertProductToCloud(rows.first);
    DataEvents.instance.productsChanged();
  }

  /// Crear categoría al vuelo para la empresa
  Future<Category> addCategory(String name, String businessId) async {
    final db = await _dbProvider.database;
    final category = Category(
      id: const Uuid().v4(),
      businessId: businessId,
      name: name.trim(),
      colorHex: '0xFF059669',
      // El ícono se sugiere por el nombre; se cambia en Gestionar categorías
      icon: CategoryIcon.suggest(name),
    );
    await db.insert(
      'categories',
      category.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );

    // Sincronizar en tiempo real a Supabase
    SupabaseService.instance.upsertCategoryToCloud(category.toMap());
    DataEvents.instance.productsChanged();

    return category;
  }

  /// Actualizar / renombrar categoría existente (actualiza también los productos asociados)
  Future<void> updateCategory({
    required String id,
    required String businessId,
    required String oldName,
    required String newName,
  }) async {
    final db = await _dbProvider.database;
    final cleanNewName = newName.trim();

    await db.transaction((txn) async {
      // 1. Actualizar la tabla categories
      await txn.update(
        'categories',
        {'name': cleanNewName},
        where: 'id = ? AND business_id = ?',
        whereArgs: [id, businessId],
      );

      // 2. Actualizar todos los productos que tenían la categoría anterior
      await txn.update(
        'products',
        {'category': cleanNewName},
        where: 'business_id = ? AND category = ?',
        whereArgs: [businessId, oldName],
      );
    });

    // 3. Sincronizar a Supabase (con su ícono: renombrar no lo borra)
    final row = await db.query('categories', columns: ['icon', 'stock_alert'], where: 'id = ?', whereArgs: [id], limit: 1);
    SupabaseService.instance.upsertCategoryToCloud({
      'id': id,
      'business_id': businessId,
      'name': cleanNewName,
      'color_hex': '0xFF059669',
      'icon': row.isEmpty ? null : row.first['icon'],
      if (row.isNotEmpty) 'stock_alert': row.first['stock_alert'],
    });
    try {
      await SupabaseService.instance.client
          ?.from('products')
          .update({'category': cleanNewName})
          .eq('business_id', businessId)
          .eq('category', oldName);
    } catch (e) {
      debugPrint('No se pudo renombrar la categoría en los productos de la nube: $e');
    }
    DataEvents.instance.productsChanged();
  }

  /// Eliminar categoría y reasignar productos a 'General'
  Future<void> deleteCategory({
    required String id,
    required String businessId,
    required String categoryName,
  }) async {
    final db = await _dbProvider.database;

    await db.transaction((txn) async {
      // 1. Eliminar de la tabla categories
      await txn.delete(
        'categories',
        where: 'id = ? AND business_id = ?',
        whereArgs: [id, businessId],
      );

      // 2. Reasignar productos de esta categoría a 'General'
      await txn.update(
        'products',
        {'category': 'General'},
        where: 'business_id = ? AND category = ?',
        whereArgs: [businessId, categoryName],
      );
    });

    // 3. Eliminar de Supabase
    await SupabaseService.instance.deleteCategoryFromCloud(id);
    try {
      await SupabaseService.instance.client
          ?.from('products')
          .update({'category': 'General'})
          .eq('business_id', businessId)
          .eq('category', categoryName);
    } catch (e) {
      debugPrint('No se pudo mover los productos a "General" en la nube: $e');
    }
    DataEvents.instance.productsChanged();
  }

  /// Contar cuántos productos pertenecen a una categoría
  Future<int> countProductsInCategory(String categoryName, String businessId) async {
    final db = await _dbProvider.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM products WHERE business_id = ? AND category = ? AND is_active = 1',
      [businessId, categoryName],
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }

  /// Resumen estadístico del inventario de la empresa
  Future<Map<String, dynamic>> getInventoryStats(String businessId) async {
    final products = await productsForView(businessId);
    int totalCount = products.length;
    int outOfStock = 0;
    int lowStock = 0;
    // Por reponer (0.18.12): sin los que tienen el aviso apagado
    int toRestock = 0;
    double totalInventoryCost = 0.0;
    double totalInventorySaleValue = 0.0;
    // Lo invertido en insumos: es costo, no se vende (0.18.37)
    double suppliesCost = 0.0;

    for (final p in products) {
      if (p.isOutOfStock) {
        outOfStock++;
      } else if (p.isLowStock) {
        lowStock++;
      }
      if (p.needsRestock) toRestock++;
      totalInventoryCost += (p.purchasePrice * p.stock);
      if (p.isSupply) {
        suppliesCost += p.purchasePrice * p.stock;
      } else {
        totalInventorySaleValue += (p.salePrice * p.stock);
      }
    }

    return {
      'totalProducts': totalCount,
      // El interruptor general del negocio (0.18.37)
      'alertsOn': products.isEmpty || products.first.businessAlert,
      'outOfStock': outOfStock,
      'lowStock': lowStock,
      'toRestock': toRestock,
      'healthyStock': totalCount - outOfStock - lowStock,
      'totalCost': totalInventoryCost,
      'totalValue': totalInventorySaleValue,
      'estimatedProfit': totalInventorySaleValue - (totalInventoryCost - suppliesCost),
    };
  }

  /// Obtiene los productos con stock bajo o agotado para reposición
  Future<List<Product>> getRestockProducts(String businessId) async {
    final products = await getAllProducts(businessId);
    return products.where((p) => p.needsRestock).toList();
  }
}
