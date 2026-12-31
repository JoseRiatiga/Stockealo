import '../../../business/data/branch_repository.dart';
import '../../../reports/presentation/screens/guided_import_screen.dart';
import '../../../suppliers/presentation/widgets/visit_today_banner.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/design/app_pagination.dart';
import '../../../../core/design/primary_action_button.dart';
import '../../../../core/design/quick_access_row.dart';
import '../../../../core/design/skeleton.dart';
import '../../../../core/theme/app_tokens.dart';
import '../../../../core/design/status_pill.dart';
import '../widgets/restock_order_modal.dart';
import '../widgets/quick_stock_dialog.dart';
import '../widgets/product_sort_filter_sheet.dart';
import '../../../business/presentation/active_business_scope.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../data/product_repository.dart';
import '../../models/category.dart';
import '../../models/product.dart';
import '../widgets/category_filter_bar.dart';
import '../widgets/manage_categories_modal.dart';
import '../widgets/product_card.dart';
import '../widgets/stock_row.dart';
import 'product_detail_screen.dart';
import 'product_form_screen.dart';
import '../../../business/data/business_repository.dart';
import '../../../business/models/business.dart';
import '../../../auth/data/auth_repository.dart';
import '../widgets/catalog_generator_modal.dart';
import '../../../team/data/team_repository.dart';
import '../../../../core/services/data_events.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/services/supabase_service.dart';
import '../../../../core/widgets/stocky_empty_state.dart';
import '../../../../core/codes/code_reader.dart';
import '../../../../core/design/stat_card.dart';
import '../../../sales/presentation/screens/promotions_screen.dart';
import '../../../../core/permissions/permissions.dart';
import '../widgets/product_template_sheet.dart';
import '../widgets/lots_widgets.dart';
import '../widgets/idle_products_alert.dart';
import '../../../home/navigation/app_pane.dart';
import 'stock_count_screen.dart';
import '../../../business/presentation/widgets/transfers_entry.dart';

/// Productos (el catálogo) y, en [ProductsListMode.stock], el lugar Stock: la
/// misma lista ordenada con lo agotado y lo bajo arriba, el aviso del proveedor que pasa
/// hoy y «Pedir al proveedor». Cada cosa tiene un solo lugar (re-diseño 0.13.0).
enum ProductsListMode { catalog, stock }

class ProductsListScreen extends StatefulWidget {
  final String userId;
  final String? userRole;
  final VoidCallback? onLogout;
  final ProductsListMode mode;

  /// Productos: «N por reponer · Ver en Stock» lleva al lugar Stock
  final VoidCallback? onOpenStock;

  const ProductsListScreen({
    super.key,
    required this.userId,
    this.userRole,
    this.onLogout,
    this.mode = ProductsListMode.catalog,
    this.onOpenStock,
  });

  @override
  State<ProductsListScreen> createState() => _ProductsListScreenState();
}

class _ProductsListScreenState extends State<ProductsListScreen> with ActiveBusinessAware {
  @override
  void onActiveBusinessChanged() => _onBusinessChanged();

  final _repository = ProductRepository();
  final _businessRepo = BusinessRepository.instance;
  final _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  Business? _activeBusiness;
  List<Product> _products = [];
  List<Category> _categories = [];
  String _selectedCategory = 'Todos';
  String _sortOption = 'name_asc';
  // Stock arranca con todo: lo agotado y lo bajo ya van arriba (0.16.7, E2)
  String _stockFilterOption = 'all';

  /// Lugar Stock: lo que falta y lo que llega
  bool get _stockMode => widget.mode == ProductsListMode.stock;

  /// Marca dónde empieza la lista, para bajar hasta ella al filtrar desde el resumen
  final _listStartKey = GlobalKey();
  Map<String, dynamic> _stats = {};
  Map<String, String> _elsewhere = const {};
  bool _isLoading = true;
  String _effectiveRole = 'OWNER';

  bool get canEditProducts => Permissions.can(_effectiveRole, Perm.productsEdit);
  bool get canViewCosts => Permissions.can(_effectiveRole, Perm.costs);

  int _currentPage = 1;
  static const int _pageSize = 12;

  /// Lista o cuadrícula; se recuerda en este dispositivo
  ProductLayout _layout = ProductLayout.list;
  static const _layoutKey = 'inventory_layout';

  List<Product> get _pagedProducts {
    if (_products.isEmpty) return [];
    // Stock (0.16.7, E2): lo agotado y lo bajo arriba
    final list = _stockMode ? StockRow.sorted(_products) : _products;
    final startIndex = (_currentPage - 1) * _pageSize;
    if (startIndex >= list.length) return list.take(_pageSize).toList();
    return list.sublist(startIndex, math.min(startIndex + _pageSize, list.length));
  }

  @override
  void initState() {
    super.initState();
    AppDatabase.instance.getSetting(_layoutKey).then((value) {
      if (mounted && value == ProductLayout.grid.name) setState(() => _layout = ProductLayout.grid);
    });
    _loadData();
    _syncSilently();
    DataEvents.instance.salesVersion.addListener(_onSalesChanged);
    DataEvents.instance.productsVersion.addListener(_onSalesChanged);
    NotificationService.instance.remoteSalesVersion.addListener(_onSalesChanged);
  }

  /// Una venta (aquí, en otra pestaña o en otro teléfono) cambió el stock
  void _onSalesChanged() {
    if (mounted) _loadData(silent: true);
  }

  void _onBusinessChanged() {
    if (mounted) {
      _loadData();
      _syncSilently();
    }
  }

  Future<void> _syncSilently() async {
    try {
      if (await SupabaseService.instance.isCloudSyncEnabled()) {
        final currentUser = AuthRepository.instance.currentUser;
        await SupabaseService.instance.syncFromCloud(widget.userId, currentUser?.email);
        if (mounted) {
          _loadData();
        }
      }
    } catch (_) {}
  }

  Future<void> _handleRefresh() async {
    try {
      if (await SupabaseService.instance.isCloudSyncEnabled()) {
        final currentUser = AuthRepository.instance.currentUser;
        await SupabaseService.instance.syncFromCloud(widget.userId, currentUser?.email);
      }
    } catch (e) {
      debugPrint('Error sincronizando productos: $e');
    }
    await _loadData();
  }

  @override
  void dispose() {
    DataEvents.instance.salesVersion.removeListener(_onSalesChanged);
    DataEvents.instance.productsVersion.removeListener(_onSalesChanged);
    NotificationService.instance.remoteSalesVersion.removeListener(_onSalesChanged);
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// [silent] recarga sin mostrar el indicador de carga, para no mover la lista
  Future<void> _loadData({bool silent = false}) async {
    if (!silent) setState(() => _isLoading = true);
    _activeBusiness = await _businessRepo.getActiveBusiness(widget.userId);

    if (_activeBusiness == null) {
      if (mounted) {
        setState(() {
          _products = [];
          _categories = [];
          _stats = {};
          _isLoading = false;
        });
      }
      return;
    }

    final businessId = _activeBusiness!.id;

    final categories = await _repository.getCategories(businessId);
    if (_selectedCategory != 'Todos' && !categories.any((c) => c.name == _selectedCategory)) {
      _selectedCategory = 'Todos';
    }

    // Con «Todas las sedes», el stock sumado (0.18.14); antes salía el de la última sede
    final rawProducts = await _repository.productsForView(
      businessId,
      query: _searchController.text.trim(),
      category: _selectedCategory,
    );
    final stats = await _repository.getInventoryStats(businessId);
    // Lo que hay en las otras sedes, en letra pequeña (0.18.1)
    final elsewhere = await BranchRepository.instance.stockElsewhere(businessId);

    var filteredProducts = List<Product>.from(rawProducts);

    // Filtro por estado de stock
    if (_stockFilterOption == 'low_stock') {
      filteredProducts = filteredProducts.where((p) => p.isLowStock && !p.isOutOfStock).toList();
    } else if (_stockFilterOption == 'out_of_stock') {
      filteredProducts = filteredProducts.where((p) => p.isOutOfStock).toList();
    } else if (_stockFilterOption == 'to_restock') {
      filteredProducts = filteredProducts.where((p) => p.needsRestock).toList();
    }

    // Criterio de ordenamiento (Predeterminado: A a la Z)
    switch (_sortOption) {
      case 'stock_desc':
        filteredProducts.sort((a, b) => b.stock.compareTo(a.stock));
        break;
      case 'stock_asc':
        filteredProducts.sort((a, b) => a.stock.compareTo(b.stock));
        break;
      case 'price_desc':
        filteredProducts.sort((a, b) => b.salePrice.compareTo(a.salePrice));
        break;
      case 'price_asc':
        filteredProducts.sort((a, b) => a.salePrice.compareTo(b.salePrice));
        break;
      case 'margin_desc':
        filteredProducts.sort((a, b) =>
            (b.salePrice - b.purchasePrice).compareTo(a.salePrice - a.purchasePrice));
        break;
      case 'name_desc':
        filteredProducts.sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
        break;
      case 'default':
      case 'name_asc':
      default:
        filteredProducts.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        break;
    }

    // Resolver rol efectivo del usuario para control de acceso
    String role = widget.userRole ?? 'OWNER';
    final user = AuthRepository.instance.currentUser;
    if (user != null) {
      role = await TeamRepository.instance.getUserRoleInBusiness(
        businessId: businessId,
        userId: user.id,
        userEmail: user.email,
      );
    }

    if (mounted) {
      setState(() {
        _products = filteredProducts;
        _categories = categories;
        _stats = stats;
        _elsewhere = elsewhere;
        _effectiveRole = role;
        _isLoading = false;
      });
    }
  }

  Future<void> _scanToSearch() async {
    if (_activeBusiness == null) return;
    final code = await CodeReader.scan(context, title: 'Buscar por código');
    if (code != null && code.isNotEmpty) {
      _searchController.text = code;
      _loadData();

      // Si hay coincidencia exacta de producto, abrir directamente el detalle
      final exactMatch = await _repository.getProductByCode(code, _activeBusiness!.id);
      if (exactMatch != null && mounted) {
        await AppPane.push(
          context,
          MaterialPageRoute(
            builder: (_) => ProductDetailScreen(product: exactMatch),
          ),
        );
        _loadData();
      }
    }
  }

  Future<void> _openManageCategories() async {
    if (_activeBusiness == null) return;
    final changed = await ManageCategoriesModal.show(context, _activeBusiness!.id);
    if (changed == true || mounted) {
      _loadData();
    }
  }

  /// Productos › Importar desde Excel
  Future<void> _openExcelImport() async {
    if (_activeBusiness == null) return;
    final imported = await GuidedImportScreen.open(context, businessId: _activeBusiness!.id);
    if (imported == true) _loadData();
  }



  void _openCatalogModal() {
    if (_activeBusiness == null) return;
    CatalogGeneratorModal.show(
      context: context,
      business: _activeBusiness!,
    );
  }

  Future<void> _openSortFilterModal() async {
    final selection = await ProductSortFilterSheet.show(
      context,
      sort: _sortOption,
      stockFilter: _stockFilterOption,
    );
    if (selection != null) {
      setState(() {
        _sortOption = selection.sort;
        _stockFilterOption = selection.stockFilter;
      });
      _loadData();
    }
  }

  Future<void> _openNewProduct() async {
    if (_activeBusiness == null) return;
    final created = await AppPane.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => ProductFormScreen(businessId: _activeBusiness!.id)),
    );
    if (created == true) _loadData();
  }

  Future<void> _openProduct(Product product) async {
    await AppPane.open(context, (_) => ProductDetailScreen(product: product));
    _loadData();
  }

  void _goToPage(int page) {
    setState(() => _currentPage = page);
    if (_scrollController.hasClients) {
      _scrollController.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  Future<void> _setLayout(ProductLayout layout) async {
    setState(() => _layout = layout);
    await AppDatabase.instance.setSetting(_layoutKey, layout.name);
  }

  /// «Ver cuáles» del resumen: filtra lo que hay que reponer y baja hasta la lista.
  /// Antes filtraba sin moverse y la lista quedaba fuera de la vista.
  Future<void> _showToRestock() async {
    setState(() {
      _stockFilterOption = 'to_restock';
      _currentPage = 1;
    });
    await _loadData(silent: true);
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _listStartKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
      }
    });
  }

  static const _stockFilterLabels = {
    'low_stock': 'stock bajo',
    'out_of_stock': 'agotados',
    'to_restock': 'por reponer',
  };

  bool get _hasActiveFilters => _sortOption != 'name_asc' || _stockFilterOption != 'all';

  ProductCard _card(Product product) => ProductCard(
        product: product,
        layout: _layout,
        showMargin: canViewCosts,
        canAdjustStock: canEditProducts && Permissions.mine(Perm.stockAdjust),
        onTap: () => _openProduct(product),
        onAdjustStock: canEditProducts ? () => QuickStockDialog.show(context, product: product, onSaved: _loadData) : null,
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isDesktop = MediaQuery.of(context).size.width >= 850;
    return Scaffold(
      // Sin barra propia: el encabezado único lo pone el marco de la app
      body: RefreshIndicator(
        onRefresh: _handleRefresh,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final double hPadding = math.max(AppSpace.lg, (constraints.maxWidth - 1200) / 2);
            final pagedList = _pagedProducts;
            final totalPages = (_products.length / _pageSize).ceil();
            final columns = _layout == ProductLayout.grid
                ? (constraints.maxWidth >= 1100 ? 4 : (constraints.maxWidth >= 700 ? 3 : 2))
                : (constraints.maxWidth >= 900 ? 2 : 1);

            return CustomScrollView(
              controller: _scrollController,
              slivers: [
                // «Todas las sedes» (0.18.15): the list shows the business prices, a branch may have its own
                SliverToBoxAdapter(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: BranchRepository.instance.viewAll,
                    builder: (context, all, _) => all
                        ? Padding(
                            padding: EdgeInsets.fromLTRB(hPadding, AppSpace.lg, hPadding, 0),
                            child: const AllBranchesPricesNote(),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                // También en el celular (0.18.14): flotante tapaba las categorías y «Editar»
                if (canEditProducts && !_stockMode)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.lg, hPadding, 0),
                      child: Align(
                        alignment: isDesktop ? Alignment.centerRight : Alignment.centerLeft,
                        child: PrimaryActionButton(label: 'Nuevo producto', onPressed: _openNewProduct),
                      ),
                    ),
                  ),

                // Resumen del inventario
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                    child: _buildStatsHeader(),
                  ),
                ),

                // Accesos del catálogo (Tienda y Proveedores tienen su propio lugar en el menú)
                if (!_stockMode)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                    child: QuickAccessRow(
                      items: [
                        QuickAccessItem(
                          icon: Icons.menu_book_outlined,
                          label: 'Catálogo',
                          caption: 'PDF e historias',
                          onTap: _openCatalogModal,
                        ),
                        if (canEditProducts && _activeBusiness != null)
                          QuickAccessItem(
                            icon: Icons.local_offer_outlined,
                            label: 'Promociones',
                            caption: '% y 2×1 con fechas',
                            onTap: () => PromotionsScreen.open(context, business: _activeBusiness!),
                          ),
                        if (canEditProducts)
                          QuickAccessItem(
                            icon: Icons.upload_file_outlined,
                            label: 'Importar desde Excel',
                            caption: 'Trae tus productos',
                            onTap: _openExcelImport,
                          ),
                      ],
                    ),
                  ),
                ),

                // Plantilla de productos por tipo de negocio (0.16.0, fase 2a)
                if (!_stockMode && canEditProducts && _activeBusiness != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                      child: ProductTemplateCard(
                        key: ValueKey('template-${_activeBusiness!.id}'),
                        business: _activeBusiness!,
                        onApplied: () => _loadData(silent: true),
                      ),
                    ),
                  ),

                // Vencimientos (0.16.0, fase 2b)
                if (_stockMode && canEditProducts && _activeBusiness != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                      child: Column(
                        children: [
                          ExpiryAlert(key: ValueKey('expiry-${_activeBusiness!.id}'), business: _activeBusiness!),
                          // Productos quietos (0.16.0, fase 5)
                          IdleProductsAlert(key: ValueKey('idle-${_activeBusiness!.id}'), business: _activeBusiness!),
                        ],
                      ),
                    ),
                  ),

                // Traslados entre sedes (0.18.5): lo ve todo el equipo (el cajero recibe)
                if (_stockMode && _activeBusiness != null)
                  SliverToBoxAdapter(
                    child: TransfersEntry(
                      key: ValueKey('transfers-${_activeBusiness!.id}'),
                      business: _activeBusiness!,
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                      onChanged: () => _loadData(silent: true),
                    ),
                  ),

                // Hoy pasa un proveedor: recordatorio con el pedido a un toque
                if (_stockMode && canEditProducts && _activeBusiness != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                      child: Wrap(
                        spacing: AppSpace.sm,
                        runSpacing: AppSpace.sm,
                        children: [
                          FilledButton.icon(
                            onPressed: () => RestockOrderModal.show(
                              context,
                              business: _activeBusiness!,
                              userName: AuthRepository.instance.currentUser?.displayName,
                            ),
                            icon: const Icon(Icons.local_shipping_outlined, size: 18),
                            label: const Text('Pedir al proveedor'),
                          ),
                          // Conteo de inventario (0.17.0, bloque C)
                          if (Permissions.mine(Perm.stockAdjust))
                            OutlinedButton.icon(
                              onPressed: () async {
                                await AppPane.open(context, (_) => StockCountScreen(business: _activeBusiness!));
                                if (mounted) _loadData(silent: true);
                              },
                              icon: const Icon(Icons.fact_check_outlined, size: 18),
                              label: const Text('Contar inventario'),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (_stockMode && canEditProducts && _activeBusiness != null)
                  SliverToBoxAdapter(
                    child: VisitTodayBanner(
                      key: ValueKey('visit-${_activeBusiness!.id}'),
                      business: _activeBusiness!,
                      userName: AuthRepository.instance.currentUser?.displayName,
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.lg, hPadding, 0),
                    ),
                  ),

                // Buscador a todo el ancho
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.lg, hPadding, 0),
                    child: TextField(
                      controller: _searchController,
                      onChanged: (_) {
                        _currentPage = 1;
                        _loadData();
                      },
                      decoration: InputDecoration(
                        hintText: 'Buscar por nombre o código',
                        prefixIcon: const Icon(Icons.search_outlined),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_searchController.text.isNotEmpty)
                              IconButton(
                                icon: const Icon(Icons.close_outlined, size: 20),
                                tooltip: 'Borrar búsqueda',
                                onPressed: () {
                                  _searchController.clear();
                                  _currentPage = 1;
                                  _loadData();
                                },
                              ),
                            IconButton(
                              icon: const Icon(Icons.qr_code_scanner_outlined),
                              tooltip: 'Escanear código',
                              onPressed: _scanToSearch,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                // Orden y filtros (un solo botón) + vista lista o cuadrícula
                SliverToBoxAdapter(
                  key: _listStartKey,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.sm, hPadding, 0),
                    child: Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: _openSortFilterModal,
                          icon: Icon(Icons.tune_outlined, size: 18, color: _hasActiveFilters ? c.accent : c.inkMuted),
                          label: Text(
                            _hasActiveFilters ? 'Orden: ${_getSortLabel(_sortOption)} · Filtros' : 'Orden: ${_getSortLabel(_sortOption)}',
                            style: TextStyle(fontSize: AppText.sizeSmall, color: _hasActiveFilters ? c.accent : c.ink),
                          ),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: 10),
                            side: BorderSide(color: _hasActiveFilters ? c.accent : c.line),
                          ),
                        ),
                        const Spacer(),
                        SegmentedButton<ProductLayout>(
                          showSelectedIcon: false,
                          style: SegmentedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            selectedBackgroundColor: c.surfaceMuted,
                            side: BorderSide(color: c.line),
                          ),
                          segments: const [
                            ButtonSegment(value: ProductLayout.list, icon: Icon(Icons.view_list_outlined), tooltip: 'Ver en lista'),
                            ButtonSegment(value: ProductLayout.grid, icon: Icon(Icons.grid_view_outlined), tooltip: 'Ver en cuadrícula'),
                          ],
                          selected: {_layout},
                          onSelectionChanged: (s) => _setLayout(s.first),
                        ),
                      ],
                    ),
                  ),
                ),

                // Filtro de stock activo, a la vista y fácil de quitar
                if (_stockFilterLabels[_stockFilterOption] != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding, AppSpace.sm, hPadding, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InputChip(
                          avatar: Icon(Icons.filter_alt_outlined, size: 16, color: c.accent),
                          label: Text('Mostrando: ${_stockFilterLabels[_stockFilterOption]} (${_products.length})'),
                          deleteButtonTooltipMessage: 'Quitar filtro',
                          onDeleted: () {
                            setState(() {
                              _stockFilterOption = 'all';
                              _currentPage = 1;
                            });
                            _loadData(silent: true);
                          },
                        ),
                      ),
                    ),
                  ),

                // Categorías, con "Editar" al final (antes había un segundo botón de filtros)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.sm, hPadding, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: CategoryFilterBar(
                            categories: _categories,
                            selectedCategory: _selectedCategory,
                            onCategorySelected: (cat) {
                              setState(() {
                                _selectedCategory = cat;
                                _currentPage = 1;
                              });
                              _loadData();
                            },
                          ),
                        ),
                        if (canEditProducts)
                          TextButton.icon(
                            onPressed: _openManageCategories,
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: const Text('Editar'),
                          ),
                      ],
                    ),
                  ),
                ),

                // Encabezado de la lista con la paginación compacta
                if (!_isLoading && _products.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(hPadding + AppSpace.xs, AppSpace.md, hPadding, AppSpace.xs),
                      child: Row(
                        children: [
                          Text('Productos', style: TextStyle(fontSize: AppText.sizeTitle, fontWeight: FontWeight.w700, color: c.ink)),
                          const SizedBox(width: AppSpace.sm),
                          Text('${_products.length}', style: AppText.amount(context, size: 14, weight: FontWeight.w500, color: c.inkMuted)),
                          const Spacer(),
                          AppPagination(currentPage: _currentPage, totalPages: totalPages, onPageChanged: _goToPage, compact: true),
                        ],
                      ),
                    ),
                  ),

                if (_isLoading)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, 0),
                    sliver: SliverList.separated(
                      itemCount: 5,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
                      itemBuilder: (_, __) => const SkeletonListTile(),
                    ),
                  )
                else if (_products.isEmpty)
                  SliverFillRemaining(hasScrollBody: false, child: _buildEmptyState())
                else if (_stockMode)
                  // Stock como lista: cantidad, mínimo y «Ajustar» (0.16.7, decisión E2)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: hPadding),
                    sliver: SliverList.separated(
                      itemCount: pagedList.length,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
                      itemBuilder: (_, i) => StockRow(
                        product: pagedList[i],
                        onTap: () => _openProduct(pagedList[i]),
                        elsewhere: _elsewhere[pagedList[i].id],
                        onAdjust: canEditProducts && Permissions.mine(Perm.stockAdjust)
                            ? () => QuickStockDialog.show(context, product: pagedList[i], onSaved: _loadData)
                            : null,
                      ),
                    ),
                  )
                else if (columns == 1)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: hPadding),
                    sliver: SliverList.separated(
                      itemCount: pagedList.length,
                      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
                      itemBuilder: (_, i) => _card(pagedList[i]),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: hPadding),
                    sliver: SliverGrid(
                      gridDelegate: _layout == ProductLayout.grid
                          ? SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns,
                              crossAxisSpacing: AppSpace.sm,
                              mainAxisSpacing: AppSpace.sm,
                              // Alto justo: la foto (ancho / 1,25) y el texto debajo, sin el
                              // espacio vacío de antes en columnas anchas (0.16.7, hallazgo 16)
                              mainAxisExtent: (constraints.maxWidth - 2 * hPadding - AppSpace.sm * (columns - 1)) / columns / 1.25 +
                                  ProductCard.gridTextHeight,
                            )
                          : SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns,
                              crossAxisSpacing: AppSpace.sm,
                              mainAxisSpacing: AppSpace.sm,
                              mainAxisExtent: 88,
                            ),
                      delegate: SliverChildBuilderDelegate((_, i) => _card(pagedList[i]), childCount: pagedList.length),
                    ),
                  ),

                // Paginación completa abajo; espacio para el botón principal y Stocky
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPadding, AppSpace.md, hPadding, MediaQuery.of(context).padding.bottom + 150),
                    child: _isLoading
                        ? const SizedBox.shrink()
                        : AppPagination(currentPage: _currentPage, totalPages: totalPages, onPageChanged: _goToPage),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStatsHeader() {
    final c = context.colors;
    final total = _stats['totalProducts'] ?? 0;
    final outOfStock = _stats['outOfStock'] ?? 0;
    final lowStock = _stats['lowStock'] ?? 0;
    // Por reponer sin los que tienen el aviso apagado (0.18.12)
    final toRestock = _stats['toRestock'] ?? 0;
    final alertsOn = _stats['alertsOn'] != false;
    // A precio de costo, como dice la tarjeta (0.18.1; antes sumaba el precio de venta)
    final totalValue = _stats['totalCost'] ?? 0.0;

    // Stock no repite las tarjetas de Productos (0.16.7, hallazgo 36): una línea
    if (_stockMode) {
      final parts = [
        if (outOfStock > 0) '$outOfStock ${outOfStock == 1 ? 'agotado' : 'agotados'}',
        if (lowStock > 0) '$lowStock con stock bajo',
      ];
      return Text(
        [
          if (parts.isNotEmpty) '${parts.join(' · ')}. Están arriba en la lista.',
          if (!alertsOn)
            'Avisos de stock apagados en todo el negocio.'
          else if (parts.isEmpty)
            'Nada por reponer.',
        ].join(' '),
        style: AppText.body(context, weight: FontWeight.w600, color: !alertsOn && parts.isEmpty ? c.inkMuted : (parts.isEmpty ? c.success : c.ink)),
      );
    }

    // Re-diseño 0.13.4 (segunda pasada): las cifras en tarjetas, como en Inicio y Clientes
    final openStock = (lowStock > 0 || outOfStock > 0) ? (widget.onOpenStock ?? _showToRestock) : null;
    final cards = <Widget>[
      StatCard(title: 'Productos', value: '$total', detail: _stockMode ? 'En tu inventario' : 'En tu catálogo', compact: true),
      StatCard(
        title: 'Stock bajo',
        value: '$lowStock',
        detail: lowStock > 0 ? 'Quedan pocas unidades' : 'Todo bien',
        onTap: lowStock > 0 ? openStock : null,
        compact: true,
      ),
      StatCard(
        title: 'Agotados',
        value: '$outOfStock',
        detail: outOfStock > 0 ? 'Sin unidades' : 'Ninguno',
        onTap: outOfStock > 0 ? openStock : null,
        compact: true,
      ),
      if (canViewCosts && totalValue > 0)
        StatCard(title: 'Valor del inventario', value: CurrencyFormatter.format(totalValue), detail: 'A precio de costo', compact: true),
    ];

    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(builder: (context, box) {
            final perRow = box.maxWidth >= 760 ? cards.length : 2;
            final w = (box.maxWidth - AppSpace.sm * (perRow - 1)) / perRow;
            return Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [for (final card in cards) SizedBox(width: w, child: card)],
            );
          }),
          if (toRestock > 0 && !_stockMode) ...[
            const SizedBox(height: AppSpace.md),
            // Fila blanca con el puntito de aviso (0.16.3): más sobria que la franja amarilla
            Material(
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.control),
                side: BorderSide(color: c.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                // Lo que falta vive en Stock (si no hay marco, se filtra aquí mismo)
                onTap: widget.onOpenStock ?? _showToRestock,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: 10),
                  child: Row(
                    children: [
                      Icon(Icons.local_shipping_outlined, size: 18, color: c.inkMuted),
                      const SizedBox(width: AppSpace.sm),
                      Container(width: 7, height: 7, decoration: BoxDecoration(color: c.warning, shape: BoxShape.circle)),
                      const SizedBox(width: AppSpace.sm),
                      Expanded(
                        child: Text(
                          '$toRestock por reponer',
                          style: AppText.small(context, weight: FontWeight.w600, color: c.ink),
                        ),
                      ),
                      Text(
                        widget.onOpenStock != null ? 'Ver en Stock' : 'Ver cuáles',
                        style: AppText.small(context, weight: FontWeight.w600, color: c.accent),
                      ),
                      Icon(Icons.chevron_right_outlined, size: 20, color: c.accent),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
    );
  }

  Widget _buildEmptyState() {
    final hasSearch = _searchController.text.isNotEmpty;
    final canCreate = Permissions.can(widget.userRole ?? Permissions.owner, Perm.productsEdit);

    return StockyEmptyState(
      title: hasSearch ? 'No se encontraron productos' : 'Catálogo de Inventario Vacío',
      message: hasSearch
          ? 'Intenta con otro término de búsqueda o limpia los filtros activos.'
          : (canCreate
              ? 'Toca el botón "+ Nuevo Producto" para comenzar a registrar tu catálogo y stock.'
              : 'Aún no se han registrado productos en este negocio.'),
      actionLabel: hasSearch
          ? 'Limpiar Búsqueda'
          : (canCreate ? '+ Nuevo Producto' : null),
      onAction: hasSearch
          ? () {
              _searchController.clear();
              _currentPage = 1;
              _loadData();
            }
          : (canCreate
              ? () async {
                  if (_activeBusiness == null) return;
                  final created = await AppPane.push<bool>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ProductFormScreen(businessId: _activeBusiness!.id),
                    ),
                  );
                  if (created == true) {
                    _loadData();
                  }
                }
              : null),
    );
  }

  String _getSortLabel(String option) {
    switch (option) {
      case 'name_desc':
        return 'Z - A';
      case 'stock_desc':
        return 'Stock ↑';
      case 'stock_asc':
        return 'Stock ↓';
      case 'price_desc':
        return 'Precio ↑';
      case 'price_asc':
        return 'Precio ↓';
      case 'margin_desc':
        return 'Margen ↑';
      case 'name_asc':
      case 'default':
      default:
        return 'A - Z';
    }
  }
}

/// Short note for Productos with «Todas las sedes» (0.18.15): the prices on screen are
/// the business ones; a branch can have its own, shown in the product detail.
class AllBranchesPricesNote extends StatelessWidget {
  const AllBranchesPricesNote({super.key});

  static const text = 'Estás viendo todas las sedes: los precios son los del negocio. '
      'Una sede puede tener su propio precio; lo ves al abrir el producto.';

  @override
  Widget build(BuildContext context) {
    final t = ToneColors.of(context, AppTone.info);
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(color: t.soft, borderRadius: BorderRadius.circular(AppRadius.control)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.sell_outlined, color: t.strong, size: 20),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: Text(text, style: AppText.small(context, color: context.colors.ink))),
        ],
      ),
    );
  }
}
